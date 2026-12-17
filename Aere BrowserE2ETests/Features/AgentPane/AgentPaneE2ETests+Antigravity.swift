@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Antigravity, beta 21) Gemini CLI is deprecated; Google's Antigravity CLI (`agy`) takes its place in the Agent pane and
/// Settings. Aere said Antigravity "isn't on this Mac" for someone who had it: it only ever looked for `gemini`, and only
/// on the login shell's PATH. Now `agy` is looked for on that PATH and in the folders installers use (`~/.local/bin`,
/// Homebrew's bin), starts as `agy acp`, and when it's missing one press downloads Google's checksum-pinned build into
/// Aere's own folder.
extension AgentPaneE2ETests {
    /// A private adapter folder for this test (never the real one), removed afterwards.
    private func antigravityRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentAdapterInstaller.rootOverride = root
        addTeardownBlock {
            AgentAdapterInstaller.rootOverride = nil
            AgentAntigravityRuntime.sourceOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    /// The pane offers Antigravity (never Gemini CLI), ready when `agy` is found, and starts it as `agy acp` with no key.
    func testPaneOffersAntigravityAndStartsAgyAcp() async throws {
        _ = try antigravityRoot()
        let cli = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli.cleanup() } }
        let localBin = cli.home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        let agy = try cli.install("agy", in: localBin)
        var environment = cli.environment(shell: try cli.shell(path: "/usr/bin:/bin"))
        environment.checksVersions = false
        environment.alsoSearched = [localBin.path]
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSettingsHooks.detectorEnvironment = nil
                AgentPaneLauncher.shared.resetForTests()
            }
        }

        XCTAssertEqual(AgentPaneAgentKind.allCases, [.claude, .codex, .antigravity, .copilot, .opencode])
        XCTAssertEqual(AgentPaneLauncher.displayNames[.antigravity], "Antigravity")
        XCTAssertEqual(AgentsPaneSection.name(of: .antigravity), "Antigravity")
        let choices = await AgentPaneLauncher.shared.choices()
        let choice = try XCTUnwrap(choices.first { $0.kind == .antigravity })
        XCTAssertEqual(choice.displayName, "Antigravity")
        XCTAssertTrue(choice.isAvailable, choice.unavailableReason ?? "")
        XCTAssertFalse(choices.contains { $0.displayName.contains("Gemini") })

        let plan = try XCTUnwrap(AgentPaneLauncher.shared.plan(for: .antigravity))
        XCTAssertEqual(plan.executable.path, agy.path)
        XCTAssertEqual(plan.arguments, ["acp"], "only what starting ACP needs: no flags that change how Antigravity behaves")
        XCTAssertNil(plan.keyVariable, "Antigravity signs in with Google itself: no key")
        XCTAssertEqual(plan.protocolKind, .acp)
        // Signing in asks that same program over ACP (the sign-in sheet), for the person's own copy too: never Terminal.
        guard case .acp(let signIn)? = await AgentPaneLauncher.shared.signInRoute(.antigravity) else {
            return XCTFail("Antigravity signs in over ACP")
        }
        XCTAssertEqual(signIn.executable.path, agy.path)
        XCTAssertEqual(signIn.arguments, plan.arguments)
        XCTAssertEqual(signIn.workingDirectory?.path, NSHomeDirectory())

        // Not found anywhere: one press installs it.
        environment.alsoSearched = []
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        let again = await AgentPaneLauncher.shared.choices()
        let missing = try XCTUnwrap(again.first { $0.kind == .antigravity })
        XCTAssertFalse(missing.isAvailable)
        XCTAssertTrue(missing.needsSetup)
        XCTAssertTrue(missing.setupInstallsAgent)
    }
}
