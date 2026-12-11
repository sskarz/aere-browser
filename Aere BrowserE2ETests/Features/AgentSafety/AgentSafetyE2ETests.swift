@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 2) Agent sessions and safety: sessions and the Agent profile, marking and take over
/// (`AgentSafetyE2ETests+Sessions*.swift`), grants, enforcement, hard blocks and the audit log
/// (`AgentSafetyE2ETests+Grants*.swift` and the other `+Topic` files). One class; topics are extension files.
@MainActor
final class AgentSafetyE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AgentDriveGuard.beforeCheck = nil
        // (Review round, #1696) the sleep tests' budget and hold length
        BackgroundTabBudget.shared.configuration = .off
        BackgroundTabBudget.shared.reset()
        AgentSleepRules.untouchedSeconds = AgentSleepRules.defaultUntouchedSeconds
        AgentSessionsFeature.resetForTests()
        try super.tearDownWithError()
    }

    /// The area's entry point installs without Agents switched on and leaves ordinary tabs alone.
    func testInstallIsCheapWhileAgentsAreOff() throws {
        XCTAssertFalse(AereSettings.shared.agentsEnabled)
        XCTAssertTrue(AgentsFeature.isInstalled)
    }
}
