@testable import Aere_Browser
import Foundation
import XCTest

/// The base of every unit test: a plain `XCTestCase` (no fixture server, no app test session, no window, no WebKit view,
/// no real input), plus the two helpers moved tests still use. The app is the test host only so its code can be linked
/// in; under XCTest it stays inert (`AereLaunchOptions.isXCTestHost`), so nothing of the browser runs unless a test asks.
/// Tests that need a real window, WebKit or real input belong in `Aere BrowserE2ETests` (docs/features/unit-tier.md).
@MainActor
class AereUnitTestCase: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        // As in the E2E tier: a failed check ends the test, so later checks don't run on a broken state.
        continueAfterFailure = false
        // tools/unit.sh cleans up after this host's session folder and defaults suite (UnitHostLedger).
        UnitHostLedger.recordOnce()
        // Chats don't take turns because this Mac is short of memory; a test of that says so itself (`setPressure`).
        AgentRunSlots.shared.kernelLevelOverride = { .normal }
    }

    /// Polls `condition` on the main actor until it holds or `timeout` passes (the E2E harness's `waitUntil`, without
    /// its window bookkeeping). Returns the last answer.
    func waitUntil(
        timeout: TimeInterval = 5.0,
        pollIntervalMilliseconds: UInt64 = 25,
        condition: @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
        }
        return condition()
    }

    // MARK: Scenarios (consolidated tests)

    /// The old test (and lessons) the running part of a consolidated test came from. Every failure recorded while it is
    /// set is prefixed with it, as in `AereE2ETestCase` (#782).
    nonisolated(unsafe) private(set) var currentScenario: String?

    func scenario(_ name: String, _ body: () async throws -> Void) async rethrows {
        let outer = currentScenario
        currentScenario = outer.map { "\($0) › \(name)" } ?? name
        defer { currentScenario = outer }
        try await body()
    }

    func scenario(_ name: String, _ body: () throws -> Void) rethrows {
        let outer = currentScenario
        currentScenario = outer.map { "\($0) › \(name)" } ?? name
        defer { currentScenario = outer }
        try body()
    }

    nonisolated override func record(_ issue: XCTIssue) {
        guard let name = currentScenario else { return super.record(issue) }
        var named = issue
        named.compactDescription = "[\(name)] \(issue.compactDescription)"
        super.record(named)
    }
}
