@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (M18 Phase 5, acp-client) The launcher: when detection runs, which command each agent gets, where a key goes, and
/// the temporary working folder.
extension AgentPaneE2ETests {
    /// (Review) The real launcher wraps its client in `AgentPaneDeferredClient`: the wrapper must report the real
    /// client's `.turnEnded` promise once started (ACP and Codex promise it), or the first turn guesses its end.
    func testTheLaunchersClientsPromiseTheTurnEndMarker() async throws {
        let tool = URL(fileURLWithPath: "/usr/bin/true")
        for kind in [AgentChatProtocolKind.acp, .codexAppServer] {
            let client = AgentPaneLauncher.client(for: AgentChatLaunch(protocolKind: kind, executable: tool, arguments: [],
                                                                       environment: [:], workingDirectory: nil),
                                                  projectFolder: nil)
            XCTAssertTrue(client.sendsTurnEnded, "\(kind)")
        }
        let inner = FakePaneChatClient(kind: .claude, sendsTurnEnded: true)
        let deferred = AgentPaneDeferredClient { .init(client: inner, cleanup: {}) }
        XCTAssertFalse(deferred.sendsTurnEnded, "Unknown before the real client is there")
        _ = try await deferred.start()
        XCTAssertTrue(deferred.sendsTurnEnded, "The wrapper passes the real client's promise on")
        await deferred.close()
    }
}
