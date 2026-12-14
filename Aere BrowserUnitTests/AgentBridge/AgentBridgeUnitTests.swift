@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) The bridge's logic without the socket or the helper: one-click setup's config writers on fixture files in
/// a temp HOME (`+Connect`, `+ConnectQA`) and the untrusted-block nonce (`+Framing`). Moved from `AgentBridgeE2ETests`,
/// whose socket, MCP, consent and command-line tests (the REAL built helper against a running session) stay in E2E.
@MainActor
final class AgentBridgeUnitTests: AereUnitTestCase {
    override func tearDownWithError() throws {
        // Connect registers a key per agent in `AgentClientTokens`; drop them as `AgentBridgeE2ETests` did.
        UnitTestDefaults.remove([AgentClientTokens.storeKey, AgentBridgeConsent.allowedClientsKey])
        try super.tearDownWithError()
    }

    override class func tearDown() {
        MainActor.assumeIsolated { UnitTestDefaults.removeLaunchSuite() }
        super.tearDown()
    }
}
