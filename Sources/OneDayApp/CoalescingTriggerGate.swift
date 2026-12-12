import Foundation

/// 重连/对账触发闸（整层口径）：重复触发不丢、也不
/// 并发跑——运行期新触发合并成一次补跑，当前轮结
/// 束后由原调用方续跑；带键的触发只在成功后记账，
/// 弱网失败不标记已处理，下一次触发照旧重试。
/// 调用方纪律：request 返回 true 者必须逐轮调用
/// finishPass，直到返回 .done，闸才释放。
struct CoalescingTriggerGate: Equatable {
    enum NextPass: Equatable {
        /// 运行期有新触发被合并：补跑一轮（键为最
        /// 近一次触发的键）
        case rerun(key: String?)
        case done
    }

    private(set) var isRunning = false
    private(set) var hasPendingRerun = false
    /// 最近一次成功完成的键（失败不落账）
    private(set) var completedKey: String?
    private var pendingKey: String?

    /// 登记一次触发。true＝调用方开跑并负责补跑环；
    /// false＝已合并进在飞轮次的补跑，或同键已成功
    /// 完成、无需重跑。
    mutating func request(key: String? = nil) -> Bool {
        if isRunning {
            hasPendingRerun = true
            pendingKey = key
            return false
        }
        if let key, completedKey == key { return false }
        isRunning = true
        return true
    }

    /// 一轮结束：成功才记账。运行期合并的触发无条
    /// 件补跑一轮——本轮快照可能早于该触发事件，同
    /// 键成功也不能吞掉它。
    mutating func finishPass(
        success: Bool, key: String? = nil
    ) -> NextPass {
        if success, let key { completedKey = key }
        guard hasPendingRerun else {
            isRunning = false
            return .done
        }
        hasPendingRerun = false
        let nextKey = pendingKey
        pendingKey = nil
        return .rerun(key: nextKey)
    }

    mutating func reset() {
        self = CoalescingTriggerGate()
    }
}
