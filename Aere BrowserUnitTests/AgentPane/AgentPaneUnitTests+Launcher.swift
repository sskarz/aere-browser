@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (M18 Phase 5, acp-client) The launcher: when detection runs, which command each agent gets, where a key goes, the
/// temporary working folder, and that it holds clients weakly. From `AgentPaneE2ETests+ProtocolLauncher` and
/// `+ProtocolQAKeys`.
extension AgentPaneUnitTests {
    func testNothingIsDetectedBeforeTheChoicesAreAsked() async throws {
        AgentPaneLauncher.shared.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneLauncher.shared.resetForTests() } }
        XCTAssertEqual(AgentPaneLauncher.shared.detectionRuns, 0)
        XCTAssertNil(AgentPaneLauncher.shared.plan(for: .codex), "no plan before detection")
        AgentPaneServices.testChoicesOverride = [AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])]
        let choices = await AgentPaneLauncher.shared.choices()
        XCTAssertEqual(choices.map(\.kind), [.codex])
        XCTAssertEqual(AgentPaneLauncher.shared.detectionRuns, 0, "an override skips the detector")
    }

    func testCommandsPerAgentAndTheKeyOnlyInTheEnvironment() throws {
        func plan(_ kind: AgentPaneAgentKind, _ name: String, _ args: [String], key: String? = nil, protocolKind: AgentChatProtocolKind = .acp) -> AgentPaneLauncher.Plan {
            AgentPaneLauncher.Plan(kind: kind, protocolKind: protocolKind, executable: URL(fileURLWithPath: "/usr/local/bin/\(name)"), arguments: args,
                                   keyVariable: key, loginPath: "/usr/bin:/bin")
        }
        let folder = URL(fileURLWithPath: "/tmp")
        let codex = try AgentPaneLauncher.launch(plan: plan(.codex, "codex", ["app-server"], protocolKind: .codexAppServer), credential: nil, workingDirectory: folder)
        XCTAssertEqual(codex.arguments, ["app-server"])
        XCTAssertEqual(codex.protocolKind, .codexAppServer)

        // A plan that delivers a key (none does today; the mechanism stays) puts it in the environment only.
        let secret = "AIzaSy-test-secret-value"
        let gemini = try AgentPaneLauncher.launch(plan: plan(.antigravity, "keyed-agent", ["--acp"], key: "GEMINI_API_KEY"), credential: secret, workingDirectory: folder)
        XCTAssertEqual(gemini.arguments, ["--acp"])
        XCTAssertEqual(gemini.environment["GEMINI_API_KEY"], secret)
        XCTAssertFalse(gemini.arguments.joined().contains(secret), "never in the arguments")
        XCTAssertEqual(gemini.environment["PATH"], "/usr/bin:/bin")
        XCTAssertNil(gemini.environment["OPENAI_API_KEY"])
        // Nothing else of the user's environment comes along.
        let allowed: Set<String> = ["HOME", "PATH", "TERM", "LANG", "USER", "LOGNAME", "TMPDIR", "SHELL", "GEMINI_API_KEY"]
        XCTAssertTrue(Set(gemini.environment.keys).isSubset(of: allowed), "\(gemini.environment.keys)")

        let own = try AgentPaneLauncher.launch(plan: plan(.claude, "claude-agent-acp", []), credential: nil, workingDirectory: folder)
        XCTAssertNil(own.environment["GEMINI_API_KEY"])
        XCTAssertNil(own.environment["ANTHROPIC_API_KEY"], "Claude uses its own login")
        let copilot = try AgentPaneLauncher.launch(plan: plan(.copilot, "copilot", ["--acp", "--stdio"]), credential: nil, workingDirectory: folder)
        XCTAssertEqual(copilot.arguments, ["--acp", "--stdio"])
        // Antigravity: `agy acp`, its own Google sign-in, no key of any kind.
        let agy = try AgentPaneLauncher.launch(plan: plan(.antigravity, "agy", AgentAntigravityRuntime.acpArguments), credential: nil, workingDirectory: folder)
        XCTAssertEqual(agy.arguments, ["acp"])
        XCTAssertEqual(agy.executable.path, "/usr/local/bin/agy")
        XCTAssertNil(agy.environment["GEMINI_API_KEY"])
    }

    func testTemporaryWorkingFolderIsPrivateAndRemovedOnClose() async throws {
        let (folder, temporary) = try AgentPaneLauncher.workingFolder(nil)
        XCTAssertTrue(temporary)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "empty")
        // The deferred client removes it when it closes.
        let scratch = try makeScratch()
        let launch = try fakeLaunch(scratch: scratch, directory: folder)
        let client = AgentPaneDeferredClient {
            AgentPaneDeferredClient.Resolved(client: ACPClient(launch: launch, projectFolder: nil)) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        _ = try await client.start()
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        await client.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "removed with the chat")

        let project = scratch.folder
        let (chosen, isTemp) = try AgentPaneLauncher.workingFolder(project)
        XCTAssertFalse(isTemp)
        XCTAssertEqual(chosen, project, "a picked folder is used as is and never removed")
    }

    func testMakeClientThrowsWhenNotInstalledAndTheTestLaunchWins() async throws {
        AgentPaneLauncher.shared.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneLauncher.shared.resetForTests() } }
        XCTAssertThrowsError(try AgentPaneLauncher.shared.makeClient(for: .copilot, model: nil, projectFolder: nil, profileID: nil)) { error in
            guard case AgentChatError.launchFailed = error else { return XCTFail("\(error)") }
        }
        // With a test launch the override wins, whatever the kind.
        let scratch = try makeScratch()
        let launch = try fakeLaunch(scratch: scratch)
        AgentPaneServices.testLaunchOverride = { _ in launch }
        let client = try AgentPaneLauncher.shared.makeClient(for: .antigravity, model: nil, projectFolder: nil, profileID: nil)
        let info = try await client.start()
        XCTAssertEqual(info.name, "Fake ACP Agent")
        await client.close()
    }

    func testQAClosedClientsAreNotKeptAliveByTheLauncher() async throws {
        let scratch = try makeScratch()
        let launch = try fakeLaunch(scratch: scratch)
        AgentPaneServices.testLaunchOverride = { _ in launch }
        AgentPaneLauncher.shared.closeAllClients()
        var client: (any AgentChatClient)? = try AgentPaneLauncher.shared.makeClient(for: .claude, model: nil, projectFolder: nil, profileID: nil)
        XCTAssertEqual(AgentPaneLauncher.shared.trackedClientCount, 1)
        client = nil
        XCTAssertEqual(AgentPaneLauncher.shared.trackedClientCount, 0, "the launcher holds clients weakly: the pane owns them")
        _ = client
    }
}
