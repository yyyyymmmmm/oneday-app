import Foundation
import OneDayCore

/// 中枢「电脑」段当前选中的主机：设置页与中枢共用同一键。
/// 默认内置「Hermes 宿主机」（原生 `/api/display/ws` + `/api/fs/*` + `/api/pty`，零 Box 密钥开箱即用），
/// 同时支持切换用户登记的托管云电脑（Simular Box）或 VPS/Tailscale SSH 主机。
enum HubActiveComputer {
    static let storageKey = "hub.activeCloudComputerID"
    static let nativeHostID = "__hermes_native_host__"

    static func isNativeHost(_ preferredID: String) -> Bool {
        preferredID.isEmpty || preferredID == nativeHostID
    }

    /// 从已登记列表里解析当前外部主机（若显式选中内置宿主机则返回 nil）
    static func resolve(
        preferredID: String,
        from computers: [ComputerConnection]
    ) -> ComputerConnection? {
        guard !isNativeHost(preferredID), !computers.isEmpty else { return nil }
        if let match = computers.first(where: { $0.id == preferredID }) {
            return match
        }
        return nil
    }

    static func supportsDesktopTakeover(_ computer: ComputerConnection) -> Bool {
        computer.provider == "simular_box"
    }
}
