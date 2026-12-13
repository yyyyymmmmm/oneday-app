import OneDayCore
import UIKit
import XCTest
import simd
@testable import OneDayApp

@MainActor
final class FirstMeetingTransitionTests: XCTestCase {
    private let source = CGRect(x: 132, y: 180, width: 138, height: 138)
    private let header = CGRect(x: 177, y: 58, width: 48, height: 48)

    private func assertIdle(_ transition: FirstMeetingTransition, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(transition.request, file: file, line: line)
        XCTAssertNil(transition.destination, file: file, line: line)
        XCTAssertFalse(transition.chatReady, file: file, line: line)
        XCTAssertFalse(transition.hidesHeaderAvatar, file: file, line: line)
    }

    func testRepeatedStartAndLandingCanOnlyGreetOnce() throws {
        let transition = FirstMeetingTransition()
        let owner = UUID()
        transition.begin(owner: owner, greet: true, source: source)
        let id = try XCTUnwrap(transition.request?.id)
        transition.begin(owner: owner, greet: false, source: nil)
        XCTAssertEqual(transition.request?.id, id)
        XCTAssertEqual(transition.request?.source, source)
        XCTAssertTrue(transition.hidesHeaderAvatar)
        XCTAssertFalse(transition.chatReady)

        transition.reportDestination(header, id: id)
        XCTAssertTrue(transition.chatReady)
        XCTAssertEqual(transition.destination, header)
        XCTAssertTrue(transition.hidesHeaderAvatar)
        XCTAssertTrue(transition.finish(id: id, owner: owner))
        transition.reportDestination(header, id: id)
        transition.chatAppeared()
        XCTAssertFalse(transition.finish(id: id, owner: owner))
        assertIdle(transition)
    }

    func testCallbacksFromCancelledRequestCannotRevealOrConsumeRetry() throws {
        let transition = FirstMeetingTransition()
        let owner = UUID()
        transition.begin(owner: owner, greet: true, source: source)
        let oldID = try XCTUnwrap(transition.request?.id)
        transition.reportDestination(header, id: oldID)
        transition.reset()
        assertIdle(transition)

        transition.begin(owner: owner, greet: true, source: source)
        let newID = try XCTUnwrap(transition.request?.id)
        XCTAssertNotEqual(oldID, newID)
        transition.revealHeader(id: oldID)
        transition.reportDestination(header, id: oldID)
        XCTAssertTrue(transition.hidesHeaderAvatar)
        XCTAssertFalse(transition.chatReady)
        XCTAssertNil(transition.destination)
        transition.reportDestination(header, id: newID)
        XCTAssertFalse(transition.finish(id: oldID, owner: owner))
        XCTAssertTrue(transition.finish(id: newID, owner: owner))
        assertIdle(transition)
    }

    func testAccountChangeAndRouterResetDropPreviousGreeting() throws {
        let router = AppRouter()
        let transition = router.firstMeeting
        let owner = UUID()
        transition.begin(owner: owner, greet: true, source: source)
        let first = try XCTUnwrap(transition.request?.id)
        transition.reportDestination(header, id: first)
        XCTAssertFalse(transition.finish(id: first, owner: UUID()))
        assertIdle(transition)

        transition.begin(owner: owner, greet: true, source: source)
        let second = try XCTUnwrap(transition.request?.id)
        transition.reportDestination(header, id: second)
        router.pendingFirstWowOnboarding = true
        router.resetForServerSwitch()
        XCTAssertFalse(router.pendingFirstWowOnboarding)
        XCTAssertFalse(transition.finish(id: second, owner: owner))
        assertIdle(transition)
    }

    func testSkippedModelSetupOrChatNotReadySuppressesGreeting() throws {
        let transition = FirstMeetingTransition()
        let owner = UUID()
        transition.begin(owner: owner, greet: false, source: source)
        let skipped = try XCTUnwrap(transition.request?.id)
        transition.reportDestination(header, id: skipped)
        XCTAssertFalse(transition.finish(id: skipped, owner: owner))
        assertIdle(transition)

        transition.begin(owner: owner, greet: true, source: source)
        let early = try XCTUnwrap(transition.request?.id)
        XCTAssertFalse(transition.finish(id: early, owner: owner))
        assertIdle(transition)
    }

    func testHiddenAvatarOrInvalidStartFrameNeedsOnlyChatAppearance() throws {
        let transition = FirstMeetingTransition()
        let owner = UUID()
        let frames: [CGRect?] = [nil, .zero, .null, .infinite]
        for frame in frames {
            transition.begin(owner: owner, greet: true, source: frame)
            let request = try XCTUnwrap(transition.request)
            XCTAssertNil(request.source)
            XCTAssertFalse(transition.hidesHeaderAvatar)
            transition.chatAppeared()
            XCTAssertTrue(transition.finish(id: request.id, owner: owner))
            assertIdle(transition)
        }
    }

    func testTimeoutRevealsHeaderWithoutLosingDelayedChatGreeting() throws {
        let transition = FirstMeetingTransition()
        let owner = UUID()
        transition.begin(owner: owner, greet: true, source: source)
        let id = try XCTUnwrap(transition.request?.id)
        for frame in [CGRect.zero, .null, .infinite] {
            transition.reportDestination(frame, id: id)
        }
        XCTAssertNil(transition.destination)
        XCTAssertFalse(transition.chatReady)
        transition.revealHeader(id: id)
        XCTAssertFalse(transition.hidesHeaderAvatar)
        XCTAssertFalse(transition.chatReady)
        transition.chatAppeared()
        XCTAssertTrue(transition.finish(id: id, owner: owner))
        assertIdle(transition)
    }

    func testHostedAnimationAtlasesHaveSquareFramesAndPixelAlignedSampling() throws {
        let actions: [(TiantianAction, Int)] = [(.fly, 24), (.turn, 30)]
        for (action, count) in actions {
            let bitmap = try XCTUnwrap(UIImage(named: action.rawValue)?.cgImage, action.rawValue)
            XCTAssertEqual(action.columns * action.rows, count)
            XCTAssertEqual(bitmap.width, action.columns * 192)
            XCTAssertEqual(bitmap.height, action.rows * 192)
            for index in 0..<count {
                let rect = action.rect(index)
                let label = "\(action.rawValue)[\(index)]"
                XCTAssertEqual(rect.minX * CGFloat(bitmap.width), CGFloat(index % 6 * 192), accuracy: 0.001, label)
                XCTAssertEqual(rect.minY * CGFloat(bitmap.height), CGFloat(index / 6 * 192), accuracy: 0.001, label)
                XCTAssertEqual(rect.width * CGFloat(bitmap.width), 192, accuracy: 0.001, label)
                XCTAssertEqual(rect.height * CGFloat(bitmap.height), 192, accuracy: 0.001, label)
            }
        }
    }

    func testThemeInksPreserveFaceEyesAndBillAndTintBlueFeathersOnly() {
        XCTAssertEqual(Set(ChatThemes.all.map(\.id)).count, 15)
        let face = SIMD3<Float>(0.94, 0.96, 0.99)
        let eye = SIMD3<Float>(0.04, 0.10, 0.23)
        let bill = SIMD3<Float>(1, 0.65, 0.13)
        let feather = SIMD3<Float>(0.40, 0.40, 0.95)
        for theme in ChatThemes.all {
            for dark in [false, true] {
                let ink = TiantianInk(theme: theme, dark: dark)
                let label = "\(theme.id), dark=\(dark)"
                for sample in [face, eye, bill] {
                    XCTAssertEqual(ink.shade(sample), sample, label)
                }
                if theme.id == ChatThemes.defaultID || theme.id == "messageBlue" {
                    XCTAssertNil(ink.color, label)
                    XCTAssertEqual(ink.shade(feather), feather, label)
                    continue
                }
                let color = dark ? theme.brandInks.light : theme.brandInks.base
                XCTAssertEqual(ink.color, color, label)
                let target = SIMD3<Float>(Float(color >> 16), Float(color >> 8 & 255), Float(color & 255)) / 255
                XCTAssertLessThan(simd_distance(ink.shade(feather), target), simd_distance(feather, target), label)
            }
        }
    }
}
