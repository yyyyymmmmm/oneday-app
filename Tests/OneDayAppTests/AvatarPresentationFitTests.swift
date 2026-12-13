import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

@MainActor
final class AvatarPresentationFitTests: XCTestCase {
    func testAvatarSizeTierTokens() {
        XCTAssertEqual(OneDayMetrics.avatarPageHead, 90)
        XCTAssertEqual(OneDayMetrics.avatarSectionHead, 45)
        XCTAssertEqual(OneDayMetrics.avatarListRow, 44)
    }

    func testTiantianAssetsAreBundledAtMatchingSizes() throws {
        let portrait = try XCTUnwrap(UIImage(named: AgentAvatarPreset.tiantian.assetName))
        let blink = try XCTUnwrap(UIImage(named: "TiantianBlink"))
        XCTAssertGreaterThan(portrait.size.width, 0)
        XCTAssertEqual(portrait.size, blink.size)
        XCTAssertNotEqual(portrait.pngData(), blink.pngData())
    }

    func testTiantianStaticFrameRendersAtHeaderAndListSizes() throws {
        for diameter in [OneDayMetrics.avatarListRow, OneDayMetrics.avatarPageHead] {
            let content = AgentLiveAvatarView(
                presetID: AgentAvatarPreset.defaultID, fallback: Image(systemName: "person"),
                diameter: diameter, motion: .idle
            )
            .environment(\.avatarStaticFrame, true)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            let bitmap = try XCTUnwrap(renderer.uiImage?.cgImage)
            let side = Int(diameter)
            XCTAssertEqual(bitmap.width, side)
            XCTAssertEqual(bitmap.height, side)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(bitmap, in: CGRect(x: 0, y: 0, width: diameter, height: diameter))
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let visible = (0..<(side * side)).filter { bytes[$0] > 16 }.count
            XCTAssertGreaterThan(visible, side * side / 8, "角色图像应清晰可见")
        }
    }
}
