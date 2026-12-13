import OneDayCore
import SwiftUI

enum BotAvatarMotionState: Equatable, Sendable, Hashable {
    case idle, connecting, working, creating, waiting, milestone
}

/// All built-in identifiers (including migrated ones) resolve to Tiantian.
/// Personal photos are never recolored or given the character animation.
struct AgentLiveAvatarView: View {
    let presetID: String?
    let fallback: Image
    let diameter: CGFloat
    var motion: BotAvatarMotionState = .idle

    var body: some View {
        if presetID != nil {
            TiantianAvatar(diameter: diameter, motion: motion)
        } else {
            fallback.resizable().scaledToFill()
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
        }
    }
}

private struct AvatarStaticFrameKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var avatarStaticFrame: Bool {
        get { self[AvatarStaticFrameKey.self] }
        set { self[AvatarStaticFrameKey.self] = newValue }
    }
}

/// 全 App 身份头像单入口：跟随助手档案和动效偏好。
/// 设置 / 形象页 / 列表行勿再直连 `agentAvatarImage` 静图。
struct AgentPresenceAvatar: View {
    @Environment(AppState.self) private var appState
    @AppStorage(AppearanceStorageKeys.appearanceMode)
    private var appearanceModeRaw = AppearanceMode.system.rawValue
    let diameter: CGFloat
    /// nil＝跟胶囊活动短语；设置页闲时可显式传 `.idle`
    var motion: BotAvatarMotionState? = nil

    var body: some View {
        AgentLiveAvatarView(
            presetID: appState.agentCharacterPresetID,
            fallback: appState.agentAvatarImage,
            diameter: diameter,
            motion: motion
                ?? BotAvatarMotion.state(
                    forActivityPhrase: appState.capsuleActivityPhrase
                )
        )
        // 档案修订后同步刷新设置、身份页和顶栏
        .id(
            "\(appState.agentProfileStore.revision)-"
                + (appState.agentCharacterPresetID ?? "custom")
                + "-\(appearanceModeRaw)"
        )
    }
}

enum BotAvatarMotion {
    /// 与聊天顶栏的当前活动保持一致。
    static func state(forActivityPhrase phrase: String?) -> BotAvatarMotionState {
        guard let phrase, !phrase.isEmpty else { return .idle }
        if phrase.contains("完成")
            || phrase.contains("搞定")
            || phrase.contains("成功") {
            return .milestone
        }
        if phrase.contains("等待")
            || phrase.contains("确认")
            || phrase.contains("选择")
            || phrase.contains("审批") {
            return .waiting
        }
        if phrase.contains("连接")
            || phrase.contains("登录")
            || phrase.contains("同步") {
            return .connecting
        }
        if phrase.contains("写")
            || phrase.contains("生成")
            || phrase.contains("创作")
            || phrase.contains("交付") {
            return .creating
        }
        if phrase.contains("失败") {
            return .idle
        }
        return .working
    }
}
