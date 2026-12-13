import OneDayDesign
import SwiftUI

/// 五个标签页共用系统全屏缩放；来源与呈现挂在同一个页头宿主。
private struct HubCoverModifier<Destination: View>: ViewModifier {
    @Binding var isPresented: Bool
    let namespace: Namespace.ID
    let onDismiss: (() -> Void)?
    let destination: () -> Destination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss) {
            Group {
                if reduceMotion {
                    destination()
                } else {
                    destination().navigationTransition(.zoom(sourceID: "hub.avatar", in: namespace))
                }
            }
            .presentationBackground(DesignTokens.pageBackground)
        }
    }
}

extension View {
    func hubCover<Destination: View>(
        isPresented: Binding<Bool>, namespace: Namespace.ID,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        modifier(HubCoverModifier(
            isPresented: isPresented, namespace: namespace, onDismiss: onDismiss,
            destination: destination
        ))
    }
}
