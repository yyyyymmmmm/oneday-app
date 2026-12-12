import Foundation

/// 客户端等待策略（287 件四收回看门狗处决权后
/// 的口径）：生成归服务端持有，客户端只是窗口
/// ——断开/退后台都不取消生成，只有用户显式点停
/// 止才发 session.interrupt（requestBestEffortStopRun，用户动
/// 作专属，不在本策略内）。本地阈值只剩两个用途：
/// ①会话事件订阅的重订阅窗口；②停止接口的后台重
/// 试。永不判死、永不标失败、永不摘账本。
/// 旧「App 本地判死＋/stop 尽力通知」口径就此作
/// 废：它与对账「回前台先对账」自家注释直接打架，
/// 退后台墙钟照走、回来先判死，误杀的全是服务端
/// 好端端在跑的轮次。原「前台长时间无进度出一次
/// 软提示」已按用户 2026-12-02 亲令删除（提示没
/// 有必要），其两阈值与到点判定一并摘除。
public enum ClientRunHangPolicy: Sendable {
    /// 会话事件订阅的重订阅窗口：到点收起重挂，不带任何判死语义
    public static let followWindowSeconds: TimeInterval = 90
    /// 停止接口后台重试次数（仅用户显式停止路径用）
    public static let stopRetryCount = 3
    public static let stopRetryDelaySeconds: TimeInterval = 1.2
}
