@testable import Aere_Browser
import AereAgentKit
import Foundation
import os
import XCTest

/// (2026-12-13, OpenCode) Local models (Ollama, LM Studio) and the API keys saved in Settings had no agent to run them.
/// OpenCode is that agent: found on the login PATH or in its installer's folder, started as `opencode acp`, and when it's
/// missing one press downloads its checksum-pinned release into Aere's own folder. Saved keys and a non-default local
/// address reach it only in the variables OpenCode itself reads, and never override the person's own environment.
extension AgentPaneE2ETests {
    /// A private adapter folder for this test (never the real one), removed afterwards.
    private func openCodeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-opencode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentAdapterInstaller.rootOverride = root
        addTeardownBlock {
            AgentAdapterInstaller.rootOverride = nil
            AgentOpenCodeRuntime.sourceOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    /// Found in ~/.opencode/bin (outside the login PATH): ready, started as `opencode acp` with no key and no other flag.
    /// Not found: one press installs it.
    func testPaneOffersOpenCodeAndStartsOpencodeAcp() async throws {
        _ = try openCodeRoot()
        let cli = try AgentFakeCLIs()
        addTeardownBlock { MainActor.assumeIsolated { cli.cleanup() } }
        let installerBin = cli.home.appendingPathComponent(".opencode/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: installerBin, withIntermediateDirectories: true)
        let opencode = try cli.install("opencode", version: "2.5.1", in: installerBin)
        var environment = cli.environment(shell: try cli.shell(path: "/usr/bin:/bin"))
        environment.checksVersions = false
        environment.alsoSearched = AgentOpenCodeRuntime.knownDirectories(home: cli.home.path)
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSettingsHooks.detectorEnvironment = nil
                AgentPaneLauncher.shared.resetForTests()
            }
        }

        let choices = await AgentPaneLauncher.shared.choices()
        let choice = try XCTUnwrap(choices.first { $0.kind == .opencode })
        XCTAssertEqual(choice.displayName, "OpenCode")
        XCTAssertTrue(choice.isAvailable, choice.unavailableReason ?? "")

        let plan = try XCTUnwrap(AgentPaneLauncher.shared.plan(for: .opencode))
        XCTAssertEqual(plan.executable.path, opencode.path)
        XCTAssertEqual(plan.arguments, ["acp"], "only what starting ACP needs: no flags that change how OpenCode behaves")
        XCTAssertNil(plan.keyVariable)
        XCTAssertEqual(plan.protocolKind, .acp)
        // Its provider sign-in is OpenCode's own local sign-in service, from the same program (the sign-in sheet).
        guard case .openCode(let program, _, _)? = await AgentPaneLauncher.shared.signInRoute(.opencode) else {
            return XCTFail("OpenCode signs in through its own service")
        }
        XCTAssertEqual(program.path, opencode.path)

        environment.alsoSearched = []
        AgentSettingsHooks.detectorEnvironment = environment
        AgentPaneLauncher.shared.resetForTests()
        let again = await AgentPaneLauncher.shared.choices()
        let missing = try XCTUnwrap(again.first { $0.kind == .opencode })
        XCTAssertFalse(missing.isAvailable)
        XCTAssertTrue(missing.needsSetup)
        XCTAssertTrue(missing.setupInstallsAgent, "installing it always takes a press (onboarding never installs it)")
        XCTAssertNil(AgentPaneLauncher.shared.plan(for: .opencode))
    }

    /// A chat reads the front profile's saved keys and local model from the store (only the keys it needs), and the
    /// launch carries them while keeping the person's own variables.
    func testOpenCodeChatGetsTheSavedKeysAndLocalModel() async throws {
        let store = InMemoryAgentCredentialStore()
        AgentCredentials.shared.resetForTests(store: store)
        let profile = UUID()
        AgentCredentials.shared.targetOverride = .init(id: profile, name: "Test")
        addTeardownBlock { MainActor.assumeIsolated { AgentCredentials.shared.resetForTests() } }
        _ = await store.save(AgentCredential(secret: "sk-ant-saved-0000000000"), provider: .anthropic, account: "default", profileID: profile)
        _ = await store.save(AgentCredential(secret: "sk-saved-00000000000000"), provider: .openai, account: "default", profileID: profile)
        _ = await store.save(AgentCredential(secret: "sk-or-typed-0000000000"), provider: .openrouter, account: "key", profileID: profile)
        _ = await store.save(AgentCredential(secret: "", metadata: ["baseURL": "http://10.0.0.5:11434"]), provider: .localModel,
                             account: "default", profileID: profile)

        let inherited = ["OPENAI_API_KEY": "sk-own", "HOME": "/h"]
        let before = store.secretReads.withLock { $0 }
        let added = await AgentPaneLauncher.openCodeAdditions(inherited: inherited, profileID: profile)
        XCTAssertEqual(added["ANTHROPIC_API_KEY"], "sk-ant-saved-0000000000")
        XCTAssertNil(added["OPENAI_API_KEY"], "the person's own key wins")
        XCTAssertEqual(added["OPENROUTER_API_KEY"], "sk-or-typed-0000000000", "a pasted OpenRouter key counts too")
        XCTAssertNil(added["GEMINI_API_KEY"])
        XCTAssertEqual(added["OPENCODE_CONFIG_CONTENT"], #"{"providers":{"ollama":{"settings":{"baseURL":"http://10.0.0.5:11434/v1"}}}}"#)
        XCTAssertEqual(store.secretReads.withLock { $0 } - before, 2, "only the keys it adds are read (each read asks to confirm)")

        let plan = AgentPaneLauncher.Plan(kind: .opencode, protocolKind: .acp, executable: URL(fileURLWithPath: "/bin/echo"),
                                          arguments: ["acp"], keyVariable: nil, loginPath: nil,
                                          environment: inherited.merging(added) { own, _ in own })
        let launch = try AgentPaneLauncher.launch(plan: plan, credential: nil, workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        XCTAssertEqual(launch.environment["OPENAI_API_KEY"], "sk-own")
        XCTAssertEqual(launch.environment["ANTHROPIC_API_KEY"], "sk-ant-saved-0000000000")
        XCTAssertEqual(launch.arguments, ["acp"], "a key is never an argument")

        // An expired OpenRouter Connect key is skipped (no read) for the pasted one.
        _ = await store.save(AgentCredential(secret: "sk-or-expired-000000", expiresAt: Date(timeIntervalSinceNow: -60)),
                             provider: .openrouter, account: "default", profileID: profile)
        let later = await AgentPaneLauncher.openCodeAdditions(inherited: inherited, profileID: profile)
        XCTAssertEqual(later["OPENROUTER_API_KEY"], "sk-or-typed-0000000000")
    }

    /// (Nightly security review, SEC-A1) A chat gets the saved keys of its own profile, never the front window's; with no
    /// profile it gets none.
    func testOpenCodeKeysComeFromTheChatsProfileNotTheFrontWindow() async throws {
        let store = InMemoryAgentCredentialStore()
        AgentCredentials.shared.resetForTests(store: store)
        let front = UUID()
        let chatProfile = UUID()
        AgentCredentials.shared.targetOverride = .init(id: front, name: "Work")
        addTeardownBlock { MainActor.assumeIsolated { AgentCredentials.shared.resetForTests() } }
        _ = await store.save(AgentCredential(secret: "sk-ant-work-00000000000"), provider: .anthropic, account: "default", profileID: front)
        _ = await store.save(AgentCredential(secret: "sk-ant-home-00000000000"), provider: .anthropic, account: "default", profileID: chatProfile)

        let added = await AgentPaneLauncher.openCodeAdditions(inherited: [:], profileID: chatProfile)
        XCTAssertEqual(added["ANTHROPIC_API_KEY"], "sk-ant-home-00000000000", "the chat's own profile")
        let none = await AgentPaneLauncher.openCodeAdditions(inherited: [:], profileID: nil)
        XCTAssertEqual(none, [:], "no profile: no keys, not the front window's")
    }

    /// (SEC-A1) The pane hands the chat's own profile to the launcher.
    func testPaneChatPassesItsProfileToTheLauncher() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let used = try XCTUnwrap(rig.launcher.profiles.last)
        XCTAssertNotNil(used)
        XCTAssertEqual(used, controller.currentSpace.profileID)
        XCTAssertEqual(controller.agentPaneController.chat?.profileID, used)
    }

    /// Cancelling the Keychain confirmation once stops every other read for that chat (one prompt, not one per key).
    func testOpenCodeStopsReadingKeysWhenTheConfirmationIsCancelled() async throws {
        nonisolated final class Refusing: AgentSecretAuthorizer, @unchecked Sendable {
            let asked = OSAllocatedUnfairLock<Int>(initialState: 0)
            func authorize(reason: String) async -> Bool { asked.withLock { $0 += 1 }; return false }
        }
        let refusing = Refusing()
        let store = InMemoryAgentCredentialStore(authorizer: refusing)
        AgentCredentials.shared.resetForTests(store: store)
        let profile = UUID()
        AgentCredentials.shared.targetOverride = .init(id: profile, name: "Test")
        addTeardownBlock { MainActor.assumeIsolated { AgentCredentials.shared.resetForTests() } }
        _ = await store.save(AgentCredential(secret: "sk-ant-saved-0000000000"), provider: .anthropic, account: "default", profileID: profile)
        _ = await store.save(AgentCredential(secret: "sk-saved-00000000000000"), provider: .openai, account: "default", profileID: profile)
        let added = await AgentPaneLauncher.openCodeAdditions(inherited: [:], profileID: profile)
        XCTAssertEqual(added, [:])
        XCTAssertEqual(refusing.asked.withLock { $0 }, 1, "asked once, not once per key")
    }

    /// macOS' question about a saved key stands on the Mac, and the person may be looking at their phone, which shows this line. A new
    /// chat and one that rested say so while it is up, and what they said before once it is answered.
    func testAChatSaysThatTheMacWaitsForAConfirmation() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        (rig.launcher.asksToConfirm, rig.launcher.holdsStart) = (true, true)
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        let panes = controller.agentPaneController
        func line() -> String? { panes.chat.map { AgentPaneChatStatus.of($0, needsYou: false).line } }

        _ = await waitUntil(timeout: 5) { panes.chat?.startingNote != nil }
        XCTAssertEqual(line(), "Starting \u{00B7} confirm it on your Mac\u{2026}")
        rig.launcher.clients.last?.releaseStart()
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertNil(chat.startingNote)

        rig.launcher.holdsStart = false
        rig.launcher.asksToConfirm = false
        try await paneSend("Look at the README", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { chat.phase == .ready && chat.entries.count >= 2 }
        XCTAssertTrue(chat.rest())
        (rig.launcher.asksToConfirm, rig.launcher.holdsStart, rig.launcher.holdsLoads) = (true, true, true)
        let before = rig.launcher.clients.count
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys("And the licence", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 5) { rig.launcher.clients.count > before && chat.startingNote?.hasPrefix("confirm") == true }
        XCTAssertEqual(line(), "Starting \u{00B7} confirm it on your Mac\u{2026}")
        rig.launcher.clients.last?.releaseStart()
        _ = await waitUntil(timeout: 5) { chat.startingNote?.hasPrefix("confirm") == false }
        XCTAssertEqual(line(), "Starting \u{00B7} picking up where it left off\u{2026}")
        rig.launcher.holdsLoads = false
        _ = await waitUntil(timeout: 5) { chat.phase != .starting }
        XCTAssertNil(chat.startingNote)
    }
}
