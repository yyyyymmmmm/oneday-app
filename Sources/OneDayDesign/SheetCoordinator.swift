import Foundation
import SwiftUI

// MARK: - H5 全局 sheet 协调器（排队＋互斥，一次只弹一个）
//
// 背景：main `.sheet(` 131 处／73 文件，`ChatView.swift` 单文件 16 处，
// 无任何协调（grep ModalCoordinator|SheetCoordinator|modalQueue 0 命中）。
// Apple sheets 规范：同一主界面一次只弹一个 sheet，否则用户关掉一张
// 又回到另一张、迷失位置（sheets.md › Best practices）。
//
// 机制：
// - 请求方不再直接置 `showX = true`，改调
//   `SheetCoordinator.shared.request(.contextMeter) { showContextMeterSheet = true }`；
//   已有在场 sheet 时请求进队（同 id 去重），不抢、不丢。
// - 关闭信号统一走各 sheet 的 `onDismiss`（原生 `.sheet` 任何关闭路径都会调；
//   BlurScale 的拖拽／点遮罩关闭经 `requestDismiss` 调 `onDismiss`）。
//   `onDismiss` 在关闭动画完成后才触发，故下一张可立即激活、无抢帧。
// - 唯一例外：BlurScale 外部置 `showX = false` 的路径不调 `onDismiss`
//   （BlurScaleModalHost 的 onChange 分支明文如此）。这类关闭按钮
//   （如 BlurScale 面里的「完成」按钮）改调
//   `SheetCoordinator.shared.close(sheet) { showFlag = false }`，
//   先清旗再推进，不会漏推、不会重推。
// - 协调器本身不持有任何视图状态，只记 id 与激活闭包；@State 旗仍归各面所有，
//   故旧的 onDismiss 接力原样保留，只在前面先调 dismiss。
// - item 型 sheet（selectionPayload 等）与 fullScreenCover 暂未接线，见交卷清单。

@MainActor
public final class SheetCoordinator: ObservableObject {
    public static let shared = SheetCoordinator()

    public typealias SheetID = String

    /// ChatView 以布尔值控制的面板。
    public enum ChatSheet: String, CaseIterable {
        case pendingApproval
        case contextMeter
        case checkpointHistory
        case sessionExport
        case interactivePreview
    }

    /// 当前在场 sheet 的 id；nil 表示无 sheet 在场。
    @Published public private(set) var activeID: SheetID?

    /// 排队中的 id（按请求顺序），供调试与交卷清单核对。
    public var queuedIDs: [SheetID] { queue.map(\.id) }

    private var queue: [(id: SheetID, activate: () -> Void)] = []

    private init() {}

    // MARK: - 请求

    /// 请求弹一张 sheet：在场为空立即激活，否则排队等前一张关闭。
    public func request(_ id: SheetID, activate: @escaping () -> Void) {
        if activeID == id {
            activate()
            return
        }
        guard !queue.contains(where: { $0.id == id }) else { return }
        if activeID == nil {
            activeID = id
            activate()
        } else {
            queue.append((id: id, activate: activate))
        }
    }

    public func request(_ sheet: ChatSheet, activate: @escaping () -> Void) {
        request(sheet.rawValue, activate: activate)
    }

    // MARK: - 关闭（sheet 真关闭时调，一般挂在 onDismiss 首行）

    /// 当前 sheet 已关闭：清在场位，自动激活队头。
    public func dismiss(_ id: SheetID) {
        guard activeID == id else {
            queue.removeAll(where: { $0.id == id })
            return
        }
        activeID = nil
        advance()
    }

    public func dismiss(_ sheet: ChatSheet) {
        dismiss(sheet.rawValue)
    }

    /// 外部置旗关闭的路径（BlurScale 的「完成」按钮等，不走 onDismiss）：
    /// 先执行清旗闭包，再推进队列。
    public func close(_ sheet: ChatSheet, deactivate: @escaping () -> Void) {
        deactivate()
        dismiss(sheet)
    }

    /// 撤掉一个排队中（尚未激活）的请求。
    public func cancel(_ id: SheetID) {
        queue.removeAll(where: { $0.id == id })
    }

    public func cancel(_ sheet: ChatSheet) {
        cancel(sheet.rawValue)
    }

    // MARK: - 内部

    private func advance() {
        guard activeID == nil, let next = queue.first else { return }
        queue.removeFirst()
        activeID = next.id
        next.activate()
    }
}
