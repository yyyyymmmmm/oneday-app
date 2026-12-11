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
