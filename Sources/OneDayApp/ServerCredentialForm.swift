import OneDayCore
import OneDayDesign
import SwiftUI

/// Keep the user's original draft while editing. ServerConfig supplies
/// the default scheme only when the form is submitted.
struct ServerAddressInput: View {
    @Binding var text: String

    static func label(for text: String) -> String {
        text.contains("://") ? L10n.string("服务器地址") : L10n.string("服务器地址（默认 HTTPS）")
    }

    var body: some View {
        TextField(L10n.string("域名或 IP，可带端口"), text: $text)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(Self.label(for: text))
    }
}

struct ServerAddressFieldRow: View {
    @Binding var text: String
    var errorMessage: String? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        FieldRow(label: ServerAddressInput.label(for: text), isActive: isFocused, errorMessage: errorMessage) {
            HStack(spacing: OneDayMetrics.spacingXS) {
                ServerAddressInput(text: $text)
                    .accessibilityIdentifier("server.address")
                    .focused($isFocused)
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(DesignTokens.calloutText)
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空服务器地址")
                }
            }
        }
    }
}

/// 服务器账号字段行：普通 TextField（明文），无
/// SecureField／无显隐钮。账号不是秘密，大厂连接
/// 表单一律明文；清空钮与地址行同口径。
struct ServerUsernameFieldRow: View {
    @Binding var text: String
    var placeholder: String = "面板登录账号"

    @FocusState private var isFocused: Bool

    var body: some View {
        FieldRow(label: L10n.string("账号"), isActive: isFocused) {
            HStack(spacing: OneDayMetrics.spacingXS) {
                TextField(L10n.string(placeholder), text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .focused($isFocused)
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(DesignTokens.calloutText)
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空账号")
                }
            }
        }
    }
}

/// 服务器秘密字段行（台账 198 收敛 S3）：密码/网关
/// 密钥共用——FieldRow＋SecureField＋行尾显隐切换
/// （眼睛钮，minTapTarget 热区）。收编前两页各有一
/// 套：连接页 secretField（页级 revealSecret＋eye
/// 钮）与详情页密钥行（showAPIKey＋文字钮「显示/
/// 隐藏」），显隐状态与切换形态各行其是；自此显隐
/// 归本件自持、切换统一 eye 钮、两页同口径。
/// demoObscured：演示模式下秘密不落真值——切换钮
/// 隐藏、框内只显等长圆点占位（原连接页演示口径：
/// 程序化给 SecureField 赋的值在模拟器里不渲染圆
/// 点且行高异常，0.1.3 截图实证，收编保留）。
struct ServerSecretFieldRow: View {
    let label: String
    @Binding var text: String
    var placeholder: String
    var demoObscured = false
    var fieldIdentifier: String? = nil
    var onFocusChange: ((Bool) -> Void)?

    @State private var isRevealed = false
    @FocusState private var isFocused: Bool

    var body: some View {
        FieldRow(label: L10n.string(label), isActive: isFocused) {
            if demoObscured {
                Text(String(repeating: "•", count: 12))
            } else {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Group {
                        if isRevealed {
                            TextField(L10n.string(placeholder), text: $text)
                        } else {
                            SecureField(L10n.string(placeholder), text: $text)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier(fieldIdentifier ?? "", isEnabled: fieldIdentifier != nil)
                    .focused($isFocused)
                    .onChange(of: isFocused) { _, focused in onFocusChange?(focused) }
                    Button {
                        isRevealed.toggle()
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                            .font(.system(size: FrameworkIcon.actionGlyphSize))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .frame(
                                width: OneDayMetrics.minTapTarget,
                                height: OneDayMetrics.minTapTarget
                            )
                    }
                    .accessibilityLabel(L10n.string(isRevealed ? "隐藏" : "显示"))
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
