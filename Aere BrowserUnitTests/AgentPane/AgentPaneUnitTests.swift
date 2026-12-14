@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Unit tier) The Agent pane's logic without the pane: the ACP and Codex clients against the fake agent scripts as REAL
/// child processes (`+ACP`, `+Codex`, `+ChatProtocol`, `+QA`), the launcher and the login environment, the agent
/// installers into a temp folder, session parsing and the pane's pure rules. Moved from `AgentPaneE2ETests`, whose pane
/// tests (real clicks and keys in a browser window) stay in the E2E tier. Helpers: `Support/AgentPaneProtocolSupport.swift`.
@MainActor
final class AgentPaneUnitTests: AereUnitTestCase {
    override func tearDownWithError() throws {
        // Overrides a test set on the pane's service slots (test launch, picker rows), as `AgentPaneE2ETests` did.
        AgentPaneServices.resetForTests()
        try super.tearDownWithError()
    }
}
