import ActivityKit
import Foundation
import OneDayCore
import UIKit

/// 实时活动中心（总表 163，DESIGN §385.3）：聊天一
/// 轮运行的进行态上锁屏与灵动岛——只做 App 内发起
/// 形态（本地 request/update/end），不做 APNs 远程
/// 更新（付费账号搁置在案）。单点管理、全程尽力而
/// 为：开关关／系统未开实时活动／系统拒收，全部静
/// 默跳过，绝不挡运行本体。可用性只读
/// ActivityAuthorizationInfo 同步状态，本中心不发
/// 任何权限请求。
/// 形态口径（Swift 6 区域隔离）：Activity 非
/// Sendable，存属性取出即断开区域、异步调用报
/// 「sending risks data races」——本中心只存活动
/// id（String），update/end 时从 Activity.activities
/// 现查现调（现取的值在本区域内、直调合法，已实测）。
@MainActor
final class RunLiveActivityCenter {

    static let shared = RunLiveActivityCenter()

    /// 设置页总开关键（与 NotificationSettingsView
    /// 的 @AppStorage 同键）
    static let enabledKey = "notify.liveActivity.enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey)
            as? Bool ?? true
    }

    /// 任务名截断口径：锁屏一行放不下长标题，40 字封顶
    static let taskNameLimit = 40

    private var currentActivityID: String?
    private var currentTaskName: String?
    private var currentPhase: RunLiveActivityAttributes.Phase?
    private var currentStatusPhrase: String = ""
    private(set) var currentStartedAt: Date?
    private(set) var currentSessionID: String?
    /// 终态留置窗：finish 后短暂停留给用户看收尾，
    /// 窗内 defer 的 end() 不许立刻掐掉
    private var terminalUntil: Date?
    private var permissionTask: Task<Void, Never>?

    private init() {}

    private func currentActivity()
        -> Activity<RunLiveActivityAttributes>? {
        guard let currentActivityID else { return nil }
        return Activity<RunLiveActivityAttributes>.activities
            .first { $0.id == currentActivityID }
    }

    /// 起跑沿：一轮开始时调用。已有同名活动在跑则
    /// 只校阶段；异名活动先收旧再起新；本进程未跟
    /// 踪的存量活动（上次进程被杀留置）一并收掉，
    /// 不许双活动并存
    func begin(
        taskName rawTaskName: String, sessionID: String? = nil,
        initialPhrase: String = L10n.string("处理中")
    ) async {
        // 情境化权限：一轮真跑起来 20 秒还没结束，
        // 才在此时请求通知授权（只请求一次、只认
        // 未决定态；冷启动与短轮次不弹）
        scheduleContextualPermissionRequest()
        guard Self.isEnabled else {
            currentStartedAt = Date()
            currentSessionID = sessionID
            currentTaskName = Self.clippedTaskName(rawTaskName)
            return
        }
        guard ActivityAuthorizationInfo()
            .areActivitiesEnabled else {
            currentStartedAt = Date()
            currentSessionID = sessionID
            currentTaskName = Self.clippedTaskName(rawTaskName)
            return
        }
        let taskName = Self.clippedTaskName(rawTaskName)
        if currentActivity() != nil,
           currentTaskName == taskName,
           currentPhase?.isTerminal != true {
            currentSessionID = sessionID ?? currentSessionID
            await update(phase: .preparing, statusPhrase: initialPhrase)
            return
        }
        terminalUntil = nil
        await endImmediately()
        for stale in Activity<RunLiveActivityAttributes>
            .activities {
            await stale.end(nil, dismissalPolicy: .immediate)
        }
        let startedAt = Date()
        let state = RunLiveActivityAttributes.ContentState(
            phase: .preparing,
            phaseStartedAt: startedAt,
            statusPhrase: initialPhrase,
            startedAt: startedAt
        )
        do {
            let created = try Activity.request(
                attributes: RunLiveActivityAttributes(
                    taskName: taskName
                ),
                content: ActivityContent(
                    state: state,
                    staleDate: Date().addingTimeInterval(600)
                ),
                pushType: nil
            )
            currentActivityID = created.id
            currentTaskName = taskName
            currentPhase = .preparing
            currentStatusPhrase = initialPhrase
            currentStartedAt = startedAt
            currentSessionID = sessionID
        } catch {
            currentActivityID = nil
            currentTaskName = taskName
            currentPhase = nil
            currentStatusPhrase = ""
            currentStartedAt = startedAt
            currentSessionID = sessionID
        }
    }

    /// 阶段／短状态推进：与聊天胶囊同词（P0-3）。
    /// 阶段与短语都未变则不重发。
    func update(
        phase: RunLiveActivityAttributes.Phase? = nil,
        statusPhrase: String? = nil
    ) async {
        guard currentActivityID != nil else { return }
        let nextPhase = phase ?? currentPhase ?? .generating
        let nextPhrase = statusPhrase ?? currentStatusPhrase
        let phaseChanged = nextPhase != currentPhase
        let phraseChanged = nextPhrase != currentStatusPhrase
        guard phaseChanged || phraseChanged else { return }
        for activity in Activity<RunLiveActivityAttributes>
            .activities where activity.id == currentActivityID {
            currentPhase = nextPhase
            currentStatusPhrase = nextPhrase
            let state = RunLiveActivityAttributes.ContentState(
                phase: nextPhase,
                phaseStartedAt: phaseChanged ? Date() : (activity.content.state.phaseStartedAt),
                statusPhrase: nextPhrase,
                startedAt: currentStartedAt
                    ?? activity.content.state.startedAt
            )
            await activity.update(
                ActivityContent(
                    state: state,
                    staleDate: Date().addingTimeInterval(600)
                )
            )
            return
        }
    }

    /// 终态收尾：先切完成/失败态留置数秒再由系统
    /// 收起——用户切走时回来能看到结果，不无声消失
    func finish(failed: Bool) async {
        let phase: RunLiveActivityAttributes.Phase =
            failed ? .failed : .completed
        let phrase = failed ? "没能完成" : "已完成"
        guard let closingID = currentActivityID else {
            clearTracking()
            return
        }
        terminalUntil = Date().addingTimeInterval(8)
        currentPhase = phase
        currentStatusPhrase = phrase
        for activity in Activity<RunLiveActivityAttributes>
            .activities where activity.id == closingID {
            let state = RunLiveActivityAttributes.ContentState(
                phase: phase,
                phaseStartedAt: Date(),
                statusPhrase: phrase,
                startedAt: currentStartedAt
                    ?? activity.content.state.startedAt
            )
            // 先 update 终态（岛上可见收尾），再延时
            // end：直接 end(.after) 岛面会立刻消失、
            // 只留锁屏，用户切走回来什么都看不到
            await activity.update(
                ActivityContent(
                    state: state,
                    staleDate: Date().addingTimeInterval(60)
                )
            )
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(6))
                guard currentActivityID == closingID,
                      currentPhase?.isTerminal == true
                else { return }
                await endImmediately()
            }
            return
        }
    }

    /// 退出沿：取消/异常出口立即收；终态留置窗内
    /// 的 defer end 不掐收尾态
    func end() async {
        if let terminalUntil, terminalUntil > Date(),
           currentPhase?.isTerminal == true {
            return
        }
        await endImmediately()
    }

    private func scheduleContextualPermissionRequest() {
        let key = "notify.contextualPermissionAsked"
        guard !UserDefaults.standard.bool(forKey: key),
              permissionTask == nil else { return }
        permissionTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            permissionTask = nil
            guard !Task.isCancelled,
                  currentStartedAt != nil,
                  currentPhase?.isTerminal != true,
                  // 只在前台弹：后台请求会被系统挂起
                  // 甚至错位弹出；不在前台就留到下一轮
                  UIApplication.shared.applicationState == .active
            else { return }
            let state = await NotificationPermissionGate
                .currentState()
            guard state == .notDetermined else {
                UserDefaults.standard.set(true, forKey: key)
                return
            }
            UserDefaults.standard.set(true, forKey: key)
            _ = await NotificationPermissionGate.requestAccess()
        }
    }

    private func clearTracking() {
        currentActivityID = nil
        currentTaskName = nil
        currentPhase = nil
        currentStatusPhrase = ""
        currentStartedAt = nil
        currentSessionID = nil
        terminalUntil = nil
    }

    private func endImmediately() async {
        let closingID = currentActivityID
        clearTracking()
        guard let closingID else { return }
        for activity in Activity<RunLiveActivityAttributes>
            .activities where activity.id == closingID {
            await activity.end(nil, dismissalPolicy: .immediate)
            return
        }
    }

    static func clippedTaskName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmed.isEmpty else {
            return L10n.string("对话")
        }
        if trimmed.count <= taskNameLimit { return trimmed }
        let end = trimmed.index(
            trimmed.startIndex, offsetBy: taskNameLimit - 1
        )
        return String(trimmed[..<end]) + "…"
    }
}
