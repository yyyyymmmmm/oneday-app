import Foundation

/// 条目失败记录（380：自动重试政策装置整删，只留记录结构供呈现/手动重发判定）。
///
/// 与 §237 的分工（单一判定源在本策略）：ChatSend-
/// State.mayAutoResume 只述「未落定瞬态可由恢复逻
/// 辑无条件接管」这一状态事实；失败态在 §237 当时
/// 定为只许手点，G-04（大厂差距审计，2026-11-18）
/// 改判为补自动重发——本策略承接改判：失败态可自
/// 动重试，但必须有界（次数上限＋指数退避），耗尽
/// 后回落手点，不许无限敲服务端。
///
/// 发送失败机制包（2026-11-24）再收敛：准入先看
/// 成因（SendFailureKind，记在 record.lastFailure-
/// Kind）——只有传输类成因准自动，明确拒绝/准备
/// 段/运行面失败一律钉死；记账点在自动重投执行完
/// 毕后（App 层泵落点），清账点只在运行轴落定成
/// 功/撤回/编辑重投（受理不清账）。
public struct TurnRetryState: Codable, Equatable, Sendable {
    /// 已执行的自动重试次数（手点重发不计、不清）。
    /// 清账点全集（发送失败机制包·语义 1 收敛）：
    /// ①运行轴落定成功 ②用户撤回/删除 ③用户编辑
    /// 重投——受理、落定失败、进程恢复都不清。旧
    /// 口径把清账挂在「投递成功」且由 App 层在受
    /// 理后按整线程扫非发件箱条目：受理即脱离发
    /// 件箱 → 账在 run 真终态前被清零、退避永不
    /// 生效，即 2026-11-24 录屏死循环的根
    public var attempts: Int
    /// 最近一次自动重试的执行时刻（退避起算点；
    /// 记账点在自动重投执行完毕后，见政策注）
    public var lastAttemptAt: Date?
    /// 人工接管标记：本条只许用户手点，自动链永不
    /// 碰。落点＝「提交段孤儿」（状态 sending 但 run
    /// 账本无此轮——极小窗口内进程身亡，服务端是否
    /// 已受理不可知）：自动重发有重复投递风险，先
    /// 浮现为可见待发、交用户裁决
    public var manualOnly: Bool
    /// 最近一次失败的成因（发送失败机制包·语义
    /// 3）：失败落点必写、与记账同落。政策准入只
    /// 认它——旧政策只看状态不看成因，硬失败（5xx/
    /// 凭据/模型拒）与软失败同进自动重试名单。存
    /// 量旧账无此字段（nil）：按无成因走次数/退避
    /// 老口径，新失败落点起一律有值
    public var lastFailureKind: SendFailureKind?
    /// 本次退避的抖动抽签（0…1，记账点抽一次、
    /// 随账存下）：退避到期点必须「一次抽签、全程
    /// 同值」——提交泵约每秒一轮，若每轮重抽，
    /// 到期点会随抽签翻面（这一轮判 .backoff、下一
    /// 轮判 .autoNow），退避等于失效、点回立即
    /// 重投。存量旧账无此字段（nil）：按 0 走名义
    /// 30/60/120，不加宽
    public var lastBackoffJitterUnit: Double?

    public init(
        attempts: Int = 0,
        lastAttemptAt: Date? = nil,
        manualOnly: Bool = false,
        lastFailureKind: SendFailureKind? = nil,
        lastBackoffJitterUnit: Double? = nil
    ) {
        self.attempts = attempts
        self.lastAttemptAt = lastAttemptAt
        self.manualOnly = manualOnly
        self.lastFailureKind = lastFailureKind
        self.lastBackoffJitterUnit = lastBackoffJitterUnit
    }
}

