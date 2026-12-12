import OneDayCore
import XCTest
@testable import OneDayApp

@MainActor
final class HodieGatewayInventoryTests: XCTestCase {
    private func vaultRequest(_ method: String, id: String = "srq-1") throws -> HermesVaultRequest {
        try XCTUnwrap(HermesVaultRequest(frame: [
            "method": method, "id": id,
            "params": ["session_id": "runtime", "site": "example.org",
                       "origin": "https://example.org", "backend": "local", "display_name": "Vault"]
        ]))
    }

    func testVaultReceiptOnlyFollowsASentResponseOnItsOwnSession() throws {
        for kind in [HermesVaultPrompts.Receipt.Kind.login, .code, .unlock] {
            let vault = HermesVaultPrompts()
            let request = try vaultRequest(kind.rawValue)
            vault.offer(request, storedID: "main")
            let token = try XCTUnwrap(vault.token(storedID: "main"))
            XCTAssertFalse(vault.take(request, storedID: "main", submitting: UUID()))
            XCTAssertTrue(vault.take(request, storedID: "main", submitting: token))
            XCTAssertNil(vault.receipt("main"))
            vault.completeSubmission(token: token, storedID: "other", sent: true)
            vault.completeSubmission(token: UUID(), storedID: "main", sent: true)
            XCTAssertNil(vault.receipt("other"))
            XCTAssertNil(vault.receipt("main"))
            vault.completeSubmission(token: token, storedID: "main", sent: true)
            let receipt = try XCTUnwrap(vault.receipt("main"))
            XCTAssertEqual(receipt.kind, kind)
            XCTAssertEqual(receipt.id, token)
            XCTAssertNil(vault.receipt("other"))
            XCTAssertNil(vault.receipt(nil))
            vault.dismissReceipt(receipt)
            vault.completeSubmission(token: token, storedID: "main", sent: true)
            XCTAssertNil(vault.receipt("main"))
        }
    }

    func testVaultReceiptIgnoresCancelledExpiredFailedAndObsoleteRequests() throws {
        let request = try vaultRequest("vault.save_login")
        for reason in ["declined", "expired", "failed", "cancelled", "gap", "reconnected", "superseded"] {
            let vault = HermesVaultPrompts()
            vault.offer(request, storedID: "main")
            let token = try XCTUnwrap(vault.token(storedID: "main"))
            XCTAssertTrue(vault.take(request, storedID: "main", submitting: reason == "declined" ? nil : token))
            switch reason {
            case "expired":
                vault.completeSubmission(token: token, storedID: "main", sent: true,
                                         now: .now.advanced(by: .seconds(200)))
            case "failed":
                vault.completeSubmission(token: token, storedID: "main", sent: false)
            case "cancelled":
                vault.withdraw(id: request.id, method: request.method, sessionID: request.sessionID)
            case "gap": vault.invalidate(storedID: "main")
            case "reconnected": vault.reset()
            case "superseded":
                let next = try vaultRequest("vault.code", id: "srq-2")
                vault.offer(next, storedID: "main")
                XCTAssertTrue(vault.take(next, storedID: "main"))
            default: break
            }
            vault.completeSubmission(token: token, storedID: "main", sent: true)
            XCTAssertNil(vault.receipt("main"), reason)
        }
    }

    func testVaultReceiptDoesNotBlockNextPromptOrDismissItsSuccessor() throws {
        let vault = HermesVaultPrompts()
        func submit(_ method: String, id: String) throws -> HermesVaultPrompts.Receipt {
            let request = try vaultRequest(method, id: id)
            vault.offer(request, storedID: "main")
            XCTAssertNil(vault.receipt("main"))
            let token = try XCTUnwrap(vault.token(storedID: "main"))
            XCTAssertTrue(vault.take(request, storedID: "main", submitting: token))
            vault.completeSubmission(token: token, storedID: "main", sent: true)
            return try XCTUnwrap(vault.receipt("main"))
        }
        let first = try submit("vault.save_login", id: "srq-1")
        let next = try submit("vault.code", id: "srq-2")
        vault.dismissReceipt(first)
        XCTAssertEqual(vault.receipt("main"), next)
        vault.reset()
        XCTAssertNil(vault.receipt("main"))
    }

    @MainActor func testMountedRouterCompatibilityIsLimitedToTheVerifiedReleasePair() {
        let tools = ["oneday_post_card", "oneday_deliver_file", "oneday_computers", "oneday_device_list", "oneday_idea_save"]
        func status(_ version: String, _ names: [String]) -> HodiePluginStatus {
            HodiePluginStatus(id: "oneday", version: version, ok: true, dashboard_ready: true,
                tool_registry_verified: true, device_protocol: 2, tools: names, registered_tools: names)
        }
        XCTAssertTrue(status("4.3.0", tools).serves(installed: "4.3.1"))
        XCTAssertFalse(status("4.3.0", tools).serves(installed: "4.3.2"))
        XCTAssertFalse(status("4.3.0", []).serves(installed: "4.3.1"))
        XCTAssertFalse(status("4.3.1", tools).serves(installed: "4.3.1"))
        XCTAssertTrue(status("4.3.1", tools + ["oneday_feed_manage", "oneday_idea_manage"]).serves(installed: "4.3.1"))
    }

    private func attachFixture(_ gateway: GatewaySyncClient, id: String, source: String = "gui") async {
        gateway.rpcResponderOverride = { method, params in
            XCTAssertEqual(method, "session.resume")
            XCTAssertEqual(params["session_id"] as? String, id)
            return .result(["session_id": id, "stored_session_id": id,
                            "info": ["source": source, "launch_request": ["source": source]]])
        }
        _ = await gateway.attach(storedSessionID: id)
    }

    func testNoAttachOrCrossSessionGuess() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, _ in XCTFail(method); return .unknown }
        let missing = await gateway.hodieChatTools()
        XCTAssertNil(missing)
        await attachFixture(gateway, id: "api", source: "api_server")
        gateway.rpcResponderOverride = { method, _ in XCTFail(method); return .unknown }
        let wrongSurface = await gateway.hodieChatTools()
        XCTAssertNil(wrongSurface)
        await attachFixture(gateway, id: "main")
        await attachFixture(gateway, id: "side")
        var calls = 0
        gateway.rpcResponderOverride = { method, params in
            calls += 1
            XCTAssertEqual(method, "tools.show")
            XCTAssertEqual(params as? [String: String], ["session_id": "main"])
            return .result(["total": 3, "sections": [
                ["name": "other", "tools": [["name": "oneday_wrong"]]],
                ["name": "oneday", "tools": [["name": "oneday_post_card"], ["name": "oneday_deliver_file"]]]
            ]])
        }
        let ambiguous = await gateway.hodieChatTools()
        let wrong = await gateway.hodieChatTools(storedSessionID: "another")
        XCTAssertNil(ambiguous)
        XCTAssertNil(wrong)
        let tools = await gateway.hodieChatTools(storedSessionID: "main")
        XCTAssertEqual(tools, Set(["oneday_post_card", "oneday_deliver_file"]))
        XCTAssertEqual(calls, 1)
    }

    func testNegativeInventoryIsDistinctFromUnknownAndOldConnection() async {
        let gateway = GatewaySyncClient()
        await attachFixture(gateway, id: "chat")
        gateway.rpcResponderOverride = { _, _ in .result(["sections": [], "total": 0]) }
        let empty = await gateway.hodieChatTools()
        XCTAssertEqual(empty, Set<String>())
        gateway.rpcResponderOverride = { _, _ in .result(["sections": [], "total": 1]) }
        let malformed = await gateway.hodieChatTools()
        XCTAssertNil(malformed)
        gateway.rpcResponderOverride = { [weak gateway] _, _ in
            gateway?.stop()
            return .result(["sections": [], "total": 0])
        }
        let stale = await gateway.hodieChatTools()
        XCTAssertNil(stale)
    }

    func testGatewayPluginCheckDoesNotRequireChatOrClaimItsTools() async {
        let gateway = GatewaySyncClient()
        let plugin: [String: Any] = ["key": "oneday", "name": "oneday", "enabled": true,
                                    "version": "1.2.3", "tools": 2, "error": ""]
        for (platforms, expected) in [(["cli", "desktop"], true), (["api_server", "desktop"], false), ([], true)] {
            gateway.rpcResponderOverride = { method, params in
                XCTAssertEqual(method, "plugins.list")
                XCTAssertTrue(params.isEmpty)
                return .result(["plugins": [plugin],
                                "toolsets": [["key": "oneday", "default_platforms": platforms]]])
            }
            let matched = await gateway.hodieGatewayPluginReady(version: "1.2.3")
            let wrongVersion = await gateway.hodieGatewayPluginReady(version: "1.2.4")
            XCTAssertEqual(matched, expected)
            XCTAssertEqual(wrongVersion, false)
            let tools = await gateway.hodieChatTools()
            XCTAssertNil(tools)
        }
        gateway.rpcResponderOverride = { _, _ in .unknown }
        let unknown = await gateway.hodieGatewayPluginReady(version: "1.2.3")
        XCTAssertNil(unknown)
    }
}

@MainActor
final class HodieContentRefreshTests: XCTestCase {
    private func snapshot(running: Bool = false, pending: [[String: Any]] = []) -> GatewaySyncClient.RPCOutcome {
        .result(["session_id": "local-worker", "stored_session_id": "local-worker",
                 "running": running, "queue_held": false, "pending": pending,
                 "info": ["source": "local", "launch_request": ["source": "gui"]]])
    }

    private func tools(brief: Bool = true) -> GatewaySyncClient.RPCOutcome {
        var names = ["oneday_ideas_list", "oneday_idea_propose"]
        if brief { names.append("oneday_feed_brief") }
        return .result(["total": names.count,
                        "sections": [["name": "oneday", "tools": names.map { ["name": $0] }]]])
    }

    func testHiddenWorkersRetrySameCreationWithoutAdoptingATitleOrAnotherAccount() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var requests: [String] = []
        for (scope, surface) in [("a", HodieContentRefresh.Surface.ideas), ("a", .ideas), ("a", .feed), ("b", .ideas)] {
            let gateway = GatewaySyncClient()
            gateway.rpcResponderOverride = { method, params in
                XCTAssertEqual(method, "session.create")
                XCTAssertNil(params["title"])
                XCTAssertEqual(params["hidden"] as? Bool, true)
                requests.append(params["request_id"] as? String ?? "")
                return .unknown
            }
            _ = await HodieContentRefresh.generate(surface, gateway: gateway, scope: scope, brief: "音乐",
                                                   defaults: defaults, current: { true })
        }
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(requests.first, requests.dropFirst().first)
        XCTAssertFalse(requests.contains(""))
        XCTAssertEqual(Set(requests).count, 3)
    }

    func testLostSubmitRebindsOnlyMatchingInputAfterRestartAndRefreshesStaleBusySnapshot() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date()
        var submission = ""
        let original = GatewaySyncClient()
        original.rpcResponderOverride = { method, params in
            switch method {
            case "session.create": return self.snapshot()
            case "tools.show": return self.tools()
            case "prompt.submit":
                submission = params["submission_id"] as? String ?? ""
                return .unknown
            default: XCTFail(method); return .unknown
            }
        }
        _ = await HodieContentRefresh.generate(.ideas, gateway: original, scope: "a", brief: nil,
                                               defaults: defaults, now: start, current: { true })
        XCTAssertFalse(submission.isEmpty)
        let gateway = GatewaySyncClient()
        var resumes = 0
        gateway.rpcResponderOverride = { method, params in
            switch method {
            case "session.resume":
                resumes += 1
                guard resumes == 1 else { return self.snapshot() }
                return self.snapshot(running: true, pending: [
                    ["admission_id": "foreign", "input_id": "other"],
                    ["admission_id": "ours", "input_id": submission, "status": "started"]
                ])
            case "prompt.receipt":
                XCTAssertEqual(params["admission_id"] as? String, "ours")
                return .result(["admission_id": "ours", "status": "terminal", "submission_id": submission,
                                "result": ["final_response": "REFRESH_DONE"]])
            case "tools.show": return self.tools(brief: false)
            default: XCTFail("Must not resubmit or create another session: \(method)"); return .unknown
            }
        }
        let done = await HodieContentRefresh.generate(.ideas, gateway: gateway, scope: "a", brief: nil,
                                                      defaults: defaults, now: start, current: { true })
        XCTAssertEqual(done, .recheck(nil))
        let retry = await HodieContentRefresh.generate(.ideas, gateway: gateway, scope: "a", brief: nil,
                                                       defaults: defaults, now: start.addingTimeInterval(31), current: { true })
        XCTAssertEqual(resumes, 2)
        guard case .failed(let error) = retry else { return XCTFail("Missing brief tool") }
        XCTAssertTrue(error.contains("工具"))
    }

    func testLostReceiptSurvivesUnknownAndNeverTreatsMissingResultAsSuccess() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gateway = GatewaySyncClient()
        var submissions = 0
        var receipts = 0
        gateway.rpcResponderOverride = { method, _ in
            switch method {
            case "session.create", "session.resume": return self.snapshot()
            case "tools.show": return self.tools()
            case "prompt.submit":
                submissions += 1
                return .result(["admission_id": "ours", "status": "started"])
            case "prompt.receipt":
                receipts += 1
                return receipts == 1 ? .unknown : .result(["admission_id": "ours", "status": "terminal"])
            default: XCTFail(method); return .unknown
            }
        }
        for delta in [0.0, 60.0] {
            let result = await HodieContentRefresh.generate(.ideas, gateway: gateway, scope: "a", brief: nil,
                                                            defaults: defaults, now: Date().addingTimeInterval(delta),
                                                            current: { true })
            guard case .recheck(.some) = result else { return XCTFail("Unexpected result \(result)") }
        }
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(receipts, 2)
    }

    func testOnlyExplicitlyDeletedSessionCanBeReplacedOnLaterPull() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gateway = GatewaySyncClient()
        var creates = 0
        var snapshots = 0
        gateway.rpcResponderOverride = { method, _ in
            switch method {
            case "session.create": creates += 1; return self.snapshot()
            case "tools.show": return self.tools(brief: false)
            case "session.resume":
                snapshots += 1
                return snapshots == 1 ? .unknown : .refused(.init(code: "not_found", message: "gone"))
            default: XCTFail(method); return .unknown
            }
        }
        for expectedCreates in [1, 1, 1, 2] {
            _ = await HodieContentRefresh.generate(.ideas, gateway: gateway, scope: "a", brief: nil,
                                                   defaults: defaults, current: { true })
            XCTAssertEqual(creates, expectedCreates)
        }
        XCTAssertEqual(snapshots, 2)
    }

    func testMissingReceiptNeedsFreshIdleProofAndANewGesture() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gateway = GatewaySyncClient()
        var submits = 0
        var resumes = 0
        gateway.rpcResponderOverride = { method, _ in
            switch method {
            case "session.create": return self.snapshot()
            case "session.resume":
                resumes += 1
                return self.snapshot(running: resumes == 1)
            case "tools.show": return self.tools()
            case "prompt.submit":
                submits += 1
                return .result(["admission_id": "job-\(submits)", "status": "started"])
            case "prompt.receipt":
                if submits == 1 { return .refused(.init(code: "not_found", message: "expired")) }
                return .result(["admission_id": "job-2", "status": "terminal", "output": "REFRESH_DONE"])
            default: XCTFail(method); return .unknown
            }
        }
        for (index, expected) in [1, 1, 2].enumerated() {
            let result = await HodieContentRefresh.generate(
                .ideas, gateway: gateway, scope: "a", brief: nil, defaults: defaults,
                now: Date().addingTimeInterval(Double(index * 60)), current: { true }
            )
            XCTAssertEqual(submits, expected)
            XCTAssertEqual(result == .recheck(nil), index == 2)
        }
    }

    func testAccountChangeDuringInventoryCannotSubmit() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gateway = GatewaySyncClient()
        var current = true
        gateway.rpcResponderOverride = { method, _ in
            switch method {
            case "session.create": return self.snapshot()
            case "tools.show": current = false; return self.tools()
            default: XCTFail(method); return .unknown
            }
        }
        _ = await HodieContentRefresh.generate(.ideas, gateway: gateway, scope: "a", brief: nil,
                                               defaults: defaults, current: { current })
        XCTAssertFalse(current)
    }
}
