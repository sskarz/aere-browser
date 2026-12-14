@testable import Aere_Browser
import Foundation
import XCTest

/// (M18 Phase 3, connect-setup) The default connector under the test host, which needs the running session's storage.
/// The config-writer tests on fixture files moved to the unit tier (`AgentBridgeUnitTests+Connect`).
extension AgentBridgeE2ETests {
    private func connectApply(_ connector: AgentConnector, _ target: AgentConnectTarget) async throws -> AgentConnectPreview {
        let preview = try await connector.preview(target)
        try await connector.apply(preview)
        return preview
    }

    /// Under the test host the default connector lives in the session's storage, with no Claude CLI.
    func testConnectDefaultNeverPointsAtTheRealHome() async throws {
        let connector = AgentConnector.makeDefault()
        let storage = AereAppController.shared.launchOptions.isolatedStorageRoot.standardizedFileURL.path
        XCTAssertTrue(connector.home.standardizedFileURL.path.hasPrefix(storage + "/"), connector.home.path)
        XCTAssertTrue(connector.helperPath.hasSuffix("/Contents/Helpers/aere"))
        XCTAssertNil(connector.environment.claudeRunner)
        XCTAssertNil(connector.environment.claudeExecutable(connector.home))
        let real = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        XCTAssertNotEqual(connector.home.standardizedFileURL.path, real)
        XCTAssertFalse(connector.home.standardizedFileURL.path.hasPrefix(real + "/.claude"))
        // It works end to end inside that folder, then removes it.
        addTeardownBlock { try? FileManager.default.removeItem(at: connector.home) }
        let preview = try await connectApply(connector, .geminiCLI)
        XCTAssertTrue(preview.filePath?.hasPrefix(storage) ?? false)
        let after = try await connector.preview(.geminiCLI)
        XCTAssertTrue(after.isAlreadyConnected)
    }
}
