import Foundation

/// 忙时三选（二期拆动词）：发送恒 queue intent，
/// steer/redirect/interrupt 是独立 canonical 动词带
/// generation 围栏，不再编码进发送字段。默认 steer
/// （打断太重，不作默认）。
public enum BusyInputMode: String, Codable, CaseIterable, Sendable, Equatable {
    case steer
    case queue
    case interrupt

    public static let `default`: BusyInputMode = .steer
}

/// steer 结果未知停泊对账（派活双跑批）：session.steer
/// 回执丢失时插话可能已被吸收——旧口径落回排队
/// prompt.submit 换路重发，已吸收则同一句跑两遍。
/// 现行：未知停泊，续投前先拿 transcript 对账——
/// · 已吸收：steer 行（display_kind=steer）在册且
///   正文含本条文本（服务端标记包装只许 contains，
///   不许全等）、时刻不早于本条创建前 60 秒（防同
///   文旧插话误认）→ 认账收口，永不重发；
/// · 未吸收：对账拉取成功、无 steer 行、且目标轮
///   已不忙（吸收了必在已终局轮的 transcript 里）
///   → 证明没落上，放行正常提交；
/// · 停泊：拉取失败，或目标轮仍忙且行未现（可能
///   已吸收未 flush）→ 继续停泊等下一轮对账，
///   不许换路 submit 赌一把。
public enum SteerUnknownReconcile {
    public enum Decision: Equatable, Sendable {
        case absorbed
        case notAbsorbed
        case park
    }

    public static func decision(
        messages: [SessionMessage]?,
        text: String,
        entryCreatedAt: Date,
        targetBusy: Bool
    ) -> Decision {
        guard let messages else { return .park }
        let needle = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if !needle.isEmpty {
            let floor = entryCreatedAt.addingTimeInterval(-60)
            let absorbed = messages.contains { message in
                guard SessionHistoryImport.isSteerRow(message),
                      message.content.contains(needle)
                else { return false }
                guard let date = message.date else { return true }
                return date >= floor
            }
            if absorbed { return .absorbed }
        }
        return targetBusy ? .park : .notAbsorbed
    }
}
