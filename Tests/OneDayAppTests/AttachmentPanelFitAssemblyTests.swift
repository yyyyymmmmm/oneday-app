import OneDayCore
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

/// 验证附件面板的贴合高度和覆盖层关闭完成回调。
/// 贴底位置由 HubPresentationProbeTests 在完整聊天界面中验证。
@MainActor
final class AttachmentPanelFitAssemblyTests: XCTestCase {

    private let windowW: CGFloat = 402
    private let windowH: CGFloat = 874

    private var window: UIWindow!

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    // MARK: - 真壳

    private func makeWindow<Root: View>(rootView: Root) {
        // 呈现类断言须场景窗口（iOS 26 起 init
        // (frame:) 已弃用）：有场景挂场景并钉帧，
        // 无场景回落旧式帧窗
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(
                x: 0, y: 0, width: windowW, height: windowH
            )
        } else {
            window = UIWindow(
                frame: CGRect(
                    x: 0, y: 0, width: windowW, height: windowH
                )
            )
        }
        let root = UIHostingController(rootView: rootView)
        window.rootViewController = root
        window.makeKeyAndVisible()
    }

    private func spinRunLoop(seconds: TimeInterval) {
        let exp = expectation(description: "spin \(seconds)s")
        DispatchQueue.main.asyncAfter(
            deadline: .now() + seconds
        ) { exp.fulfill() }
        wait(for: [exp], timeout: seconds + 5)
    }

    private func makePanel(
        bottomInset: CGFloat = 0
    ) -> AttachmentPanelView {
        AttachmentPanelView(
            onCamera: {},
            onConfirmPhotos: { _ in },
            onViewAll: {},
            onAddFile: {},
            onAddVideo: {},
            bottomInset: bottomInset
        )
    }

    // MARK: - ① 本体尺寸契约

    func testPanelSizingMatchesFittedHeight() throws {
        let expectedHeight = AttachmentPanel.fittedSheetHeight(hasSelection: false)
        let probe = UIHostingController(rootView: makePanel())
        let ideal = probe.sizeThatFits(
            in: CGSize(
                width: windowW, height: .greatestFiniteMagnitude
            )
        ).height
        XCTAssertEqual(ideal, expectedHeight, accuracy: 4)
        XCTAssertGreaterThan(
            ideal, 100, "面板高 \(ideal) 进塌陷带"
        )

        // 底部留白自垫：注入 34（指示条机型窗口安
        // 全区）时理想高恰 +34——覆盖层呈现下留白
        // 带由面板自垫、宿主位移按此总高整段滑出
        let probeInset = UIHostingController(
            rootView: makePanel(bottomInset: 34)
        )
        let idealInset = probeInset.sizeThatFits(
            in: CGSize(
                width: windowW, height: .greatestFiniteMagnitude
            )
        ).height
        XCTAssertEqual(idealInset, expectedHeight + 34, accuracy: 4)
        print(
            "ATTACH-FIT-OVERLAY ideal=\(ideal) "
                + "idealInset=\(idealInset)"
        )
    }

    // MARK: - ② 真窗口覆盖层装配

    private final class OverlayHostModel: ObservableObject {
        @Published var presented = false
        @Published var dismissedCount = 0
    }

    func testOverlayDismissesAndCallsBackOnce() {
        let model = OverlayHostModel()
        let ready = expectation(description: "overlay mounted")
        let dismissed = expectation(description: "dismiss animation completed")
        dismissed.assertForOverFulfill = true
        makeWindow(
            rootView: Color.clear.overlay {
                OverlayHost(model: model) { dismissed.fulfill() }
                    .onAppear { ready.fulfill() }
            }
        )
        wait(for: [ready], timeout: 5)

        model.presented = true
        spinRunLoop(seconds: 0.6)
        XCTAssertEqual(model.dismissedCount, 0)
        model.presented = false
        wait(for: [dismissed], timeout: 5)
        XCTAssertEqual(model.dismissedCount, 1)
    }

    private struct OverlayHost: View {
        @ObservedObject var model: OverlayHostModel
        let onDismissed: () -> Void

        var body: some View {
            AttachmentPanelOverlay(
                isPresented: $model.presented,
                onCamera: {},
                onConfirmPhotos: { _ in },
                onViewAll: {},
                onAddFile: {},
                onAddVideo: {},
                onDismissed: {
                    model.dismissedCount += 1
                    onDismissed()
                }
            )
        }
    }

    // MARK: - ③ 高度跟随模式探针

    /// 钉高模式探针：复刻面板本体的高度机制——
    /// frame(height:) 钉高＋顶锚、高度变化经
    /// .animation(呈现弹簧）跟随；弹簧逐值＝
    /// MotionTokens.selectionSpring（response
    /// 0.35／ζ 1.0，2026-12-05 录屏量测拟合值、
    /// 本体经 MotionTokens.resolved 取用，探针无
    /// Reduce Motion 环境故直写同值）
    private final class HeightFollowModel: ObservableObject {
        @Published var hasConfirmRow = false
    }

    private struct HeightFollowProbe: View {
        @ObservedObject var model: HeightFollowModel

        private var fittedHeight: CGFloat {
            AttachmentPanel.fittedSheetHeight(hasSelection: model.hasConfirmRow)
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text("库区占位").font(.body)
                    .frame(minHeight: 152)
                if model.hasConfirmRow {
                    Text("确认按钮")
                        .font(.body)
                        .frame(minHeight: 56)
                }
                Text("动作行占位").font(.body)
                    .frame(minHeight: 105)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: fittedHeight, alignment: .top)
            .animation(
                .spring(response: 0.35, dampingFraction: 1.0),
                value: fittedHeight
            )
        }
    }

    func testHeightFollowProbeTogglesByConfirmRow() throws {
        let model = HeightFollowModel()
        let probe = UIHostingController(
            rootView: HeightFollowProbe(model: model)
        )
        func idealHeight() -> CGFloat {
            probe.sizeThatFits(
                in: CGSize(
                    width: windowW,
                    height: .greatestFiniteMagnitude
                )
            ).height
        }

        let initial = idealHeight()
        XCTAssertEqual(initial, AttachmentPanel.fittedSheetHeight(hasSelection: false), accuracy: 4)

        model.hasConfirmRow = true
        spinRunLoop(seconds: 0.5)
        let withConfirm = idealHeight()
        XCTAssertEqual(
            withConfirm - initial, 72, accuracy: 4,
            "确认行出现，探针高应 +72（56＋16），"
                + "实际 \(withConfirm - initial)"
        )

        model.hasConfirmRow = false
        spinRunLoop(seconds: 0.5)
        let back = idealHeight()
        XCTAssertEqual(
            back, initial, accuracy: 2,
            "确认行消失，探针高应回到 \(initial)，"
                + "实际 \(back)"
        )
        print(
            "ATTACH-HEIGHT-FOLLOW initial=\(initial) "
                + "withConfirm=\(withConfirm) back=\(back)"
        )
    }
}
