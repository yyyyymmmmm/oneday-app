import XCTest
@testable import OneDayCore

final class FirstRunModelTargetTests: XCTestCase {
    private let provider = ProviderRegistry.Entry(
        name: "personal", baseURL: "https://models.example/v1",
        keyEnv: nil, models: ["custom-model"]
    )

    func testAssignmentWinsOverRawConfigurationAndOtherProviders() {
        let target = FirstRunModelTarget(
            assignment: .init(owner: .gateway, model: "main"),
            configuredModel: "previous", providers: [provider]
        )
        XCTAssertEqual(target?.model, "main")
        XCTAssertNil(target?.provider)
        XCTAssertEqual(target?.needsAssignment, false)
    }

    func testNamedModelUsesMatchingConnectionForTesting() {
        let target = FirstRunModelTarget(
            assignment: .init(owner: .named(provider.name), model: "custom-model"),
            configuredModel: nil, providers: [provider]
        )
        XCTAssertEqual(target?.provider, provider)
        XCTAssertEqual(target?.needsAssignment, false)
    }

    func testCustomProviderWithoutDefaultRequiresExplicitSelection() {
        let target = FirstRunModelTarget(
            assignment: nil, configuredModel: "  ", providers: [provider]
        )
        XCTAssertEqual(target?.model, "custom-model")
        XCTAssertEqual(target?.provider, provider)
        XCTAssertEqual(target?.needsAssignment, true)
    }

    func testMissingModelNeverLooksLikeAConfiguredConnection() {
        var empty = provider
        empty.models = ["", "  "]
        XCTAssertNil(FirstRunModelTarget(
            assignment: .init(owner: .unknown, model: nil),
            configuredModel: nil, providers: [empty]
        ))
        XCTAssertEqual(FirstRunModelTarget(
            assignment: nil, configuredModel: " fallback ", providers: []
        )?.model, "fallback")
    }
}
