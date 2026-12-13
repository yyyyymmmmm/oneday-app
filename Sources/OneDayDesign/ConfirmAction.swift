import OneDayCore
import SwiftUI

/// Run the original button action before clearing its binding. Some confirmations
/// read the selected item from that binding to decide what to delete or save.
private struct BlurScaleAlertActionStyle: PrimitiveButtonStyle {
    let dismiss: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role) {
            configuration.trigger()
            dismiss()
        } label: {
            configuration.label
        }
        .buttonStyle(BlurScaleAlertButtonStyle())
    }
}

private struct BlurScaleAlertButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(configuration.role == .destructive ? DesignTokens.danger : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 8)
            .background(DesignTokens.cardSurface, in: Capsule())
            .opacity(enabled ? 1 : 0.45)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : BlurScaleMotion.press, value: configuration.isPressed)
    }
}

public extension View {
    func blurScaleAlert<Actions: View, Message: View>(
        _ title: Text,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder message: @escaping () -> Message = { EmptyView() }
    ) -> some View {
        blurScaleModal(isPresented: isPresented, dismissDisabled: true) {
            let dialog = VStack(spacing: 14) {
                title.font(.headline).accessibilityAddTraits(.isHeader)
                message().font(.subheadline).foregroundStyle(.secondary)
                VStack(spacing: 8) { actions() }
                    .textFieldStyle(.roundedBorder)
                    .buttonStyle(BlurScaleAlertActionStyle { isPresented.wrappedValue = false })
            }
            .multilineTextAlignment(.center)
            .padding(20)

            ViewThatFits(in: .vertical) {
                dialog.fixedSize(horizontal: false, vertical: true)
                ScrollView { dialog }
            }
        }
    }

    func confirmAlert(
        isPresented: Binding<Bool>,
        title: String,
        message: String? = nil,
        actionTitle: String,
        isDestructive: Bool = true,
        onConfirm: @escaping () -> Void
    ) -> some View {
        blurScaleAlert(Text(L10n.string(title)), isPresented: isPresented) {
            Button("取消", role: .cancel) {}
            Button(L10n.string(actionTitle), role: isDestructive ? .destructive : nil, action: onConfirm)
        } message: {
            if let message { Text(L10n.string(message)) }
        }
    }
}
