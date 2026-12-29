import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Own keys, 2026-12-29) An API key of the person's own for Claude Code, Codex or Antigravity: added where one signs in to the agent, or in
/// "Your own keys", and taken away again. The keys go to `AgentServiceCheckFixture`, Codex is the fake `codex app-server`, and the store is
/// the session's in-memory one.
extension AgentSettingsE2ETests {
    private func ownKeysPage(dark: Bool = false) throws -> (NSWindow, AgentsSettingsPageView, AgentServiceCheckFixture, codex: URL) {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
        AgentCredentials.shared.resetForTests()
        AgentSignInSheetController.resetForTests()
        let checks = AgentServiceCheckFixture(server: fixtureServer)
        checks.install(ollamaRunning: false)
        let account = try useFakeCodexAccount(signedIn: true)
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map { AgentConnectTargetStatus(target: $0, isInstalled: false, isConnected: false) }
        AgentServices.shared.connectors = connector
        let launcher = FakePaneLauncher()
        launcher.choiceList = [AgentPaneAgentKind.claude, .codex, .antigravity].map {
            AgentPaneAgentChoice(kind: $0, displayName: AereAgent(kind: $0).displayName, isAvailable: true, unavailableReason: nil, models: [])
        }
        let folder = try makeScratchDirectory("own-keys")
        let script = try XCTUnwrap(Bundle(for: AgentSettingsE2ETests.self).url(forResource: "AgentSignInFakeAgent", withExtension: "py"))
        launcher.signInRoutes[.claude] = .acp(AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                                              arguments: [script.path, "--acp", "--state", folder.path],
                                                              environment: ["PATH": "/usr/bin:/bin", "HOME": folder.path, "LANG": "en_US.UTF-8"],
                                                              workingDirectory: folder))
        let saved = AgentPaneServices.launcher
        AgentPaneServices.launcher = launcher
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSignInSheetController.current?.finish(signedIn: false)
                AgentPaneServices.launcher = saved
                AgentPaneSignInMemory.clear()
                AgentCredentials.shared.resetForTests()
            }
            try? FileManager.default.removeItem(at: folder)
        }
        AgentPaneSignInMemory.set(.claude, needsSignIn: true)
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings(dark: dark)
        return (window, try page(in: window), checks, account)
    }

    private func ownKeySheet(_ stage: String) async throws -> NSWindow {
        let reached = await waitUntil(timeout: 10) { (AgentSignInSheetController.current?.view.accessibilityValue() as? String) == stage }
        let controller = try XCTUnwrap(AgentSignInSheetController.current, "no sign-in sheet is open")
        XCTAssertTrue(reached, "\(controller.stage), wanted \(stage)")
        let panel = try XCTUnwrap(controller.view.window)
        panel.layoutIfNeeded()
        return panel
    }

    private func ownKeyID(_ part: String) -> String { "aere.settings.agents.keys.\(part)" }

    private func typeOwnKey(_ key: String, in window: NSWindow) throws {
        let field = try XCTUnwrap(driver.findView(identifier: ownKeyID("field"), in: window) as? NSTextField)
        field.stringValue = key
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertTrue(driver.pressElement(identifier: ownKeyID("cardAdd"), in: window))
    }

    func testClaudeCodeIsUsedWithAnAPIKeyFromItsSignInSheet() async throws {
        let (window, page, checks, _) = try ownKeysPage()
        let shown = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.claudeCode", in: window) == "signedOut" }
        XCTAssertTrue(shown)

        press("aere.settings.agents.connect.claudeCode", in: window)
        var panel = try await ownKeySheet("choose")
        let titles = AgentSignInSheetController.current?.view.methodButtons.map(\.title) ?? []
        XCTAssertEqual(titles.last, "Use an API key")
        press("aere.agentSignIn.method.\(titles.count - 1)", in: panel)
        panel = try await ownKeySheet("key")
        XCTAssertEqual(agentText("aere.agentSignIn.message", in: panel),
                       "Anthropic charges you for each use. The key stays in your Keychain, and Claude Code’s own sign-in waits until you remove it.")
        let field = try XCTUnwrap(driver.findView(identifier: "aere.agentSignIn.key", in: panel) as? NSSecureTextField)

        // A refused one isn't kept.
        field.stringValue = AgentServiceCheckFixture.badAnthropicKey
        press("aere.agentSignIn.addKey", in: panel)
        let refused = await waitUntil(timeout: 5) { self.agentText("aere.agentSignIn.hint", in: panel)?.contains("refused") == true && field.isEnabled }
        XCTAssertTrue(refused, agentText("aere.agentSignIn.hint", in: panel) ?? "nil")
        XCTAssertFalse(isShown("aere.agentSignIn.saveKeyAnyway", in: panel))
        saveSnapshot(window: panel, "agent-own-key-refused")
        let none = await AgentCredentials.shared.ownKeyInfo(of: .claude)
        XCTAssertNil(none)

        // One whose service can't say may be kept anyway.
        checks.forcedStatus = 503
        field.stringValue = AgentServiceCheckFixture.anthropicKey
        press("aere.agentSignIn.addKey", in: panel)
        let unsure = await waitUntil(timeout: 5) { self.isShown("aere.agentSignIn.saveKeyAnyway", in: panel) }
        XCTAssertTrue(unsure)
        checks.forcedStatus = nil

        press("aere.agentSignIn.addKey", in: panel)
        _ = try await ownKeySheet("done")
        XCTAssertEqual(field.stringValue, "", "the field is cleared once it is taken")
        XCTAssertEqual(agentText("aere.agentSignIn.account", in: panel), "With your API key")
        press("aere.agentSignIn.done", in: panel)
        let row = await waitUntil(timeout: 5) { self.isShown(self.ownKeyID("row.claude"), in: window) && page.connect.readyLine(.claudeCode) == "✓ Ready · your API key" }
        XCTAssertTrue(row, page.connect.readyLine(.claudeCode))
        XCTAssertEqual(agentText(ownKeyID("usedBy.claude"), in: window), "Claude Code")
        XCTAssertEqual(agentText(ownKeyID("value.claude"), in: window), "sk-ant-…6789")
        XCTAssertFalse(AgentPaneSignInMemory.signedOutInSettings.contains(.claude))
        let key = await AgentCredentials.shared.ownKey(of: .claude)
        XCTAssertEqual(key, AgentServiceCheckFixture.anthropicKey)
        saveSnapshot(window: window, "agent-own-key-row")

        // Signed in with an account after all: that one is to pay.
        var isSignedIn: Bool?
        AgentSignInSheetController.present(.claude, in: window) { isSignedIn = $0 }
        panel = try await ownKeySheet("choose")
        XCTAssertTrue(agentText("aere.agentSignIn.message", in: panel)?.contains("uses your API key") == true)
        press("aere.agentSignIn.method.0", in: panel)
        _ = try await ownKeySheet("done")
        press("aere.agentSignIn.done", in: panel)
        let gone = await AgentCredentials.shared.ownKeyInfo(of: .claude)
        XCTAssertNil(gone)
        XCTAssertEqual(isSignedIn, true)
    }

    func testAKeyForOneAgentIsAddedAndRemovedInTheTable() async throws {
        let (window, page, _, account) = try ownKeysPage(dark: true)
        let loaded = await waitUntil(timeout: 10) { self.isShown(self.ownKeyID("empty"), in: window) }
        XCTAssertTrue(loaded)

        // Antigravity's and OpenCode's Gemini keys are two rows.
        try choose(ownKeyID("add.antigravity"), inPicker: ownKeyID("add"), in: window)
        try typeOwnKey(AgentServiceCheckFixture.geminiKey, in: window)
        let first = await waitUntil(timeout: 5) { self.isShown(self.ownKeyID("row.antigravity"), in: window) }
        XCTAssertTrue(first, agentText(ownKeyID("cardProblem"), in: window) ?? "nil")
        try choose(ownKeyID("add.gemini"), inPicker: ownKeyID("add"), in: window)
        try typeOwnKey(AgentServiceCheckFixture.geminiKey, in: window)
        let second = await waitUntil(timeout: 5) { self.isShown(self.ownKeyID("row.gemini"), in: window) }
        XCTAssertTrue(second)
        XCTAssertEqual(agentText(ownKeyID("usedBy.antigravity"), in: window), "Antigravity")
        XCTAssertEqual(agentText(ownKeyID("usedBy.gemini"), in: window), "OpenCode")
        XCTAssertFalse(pickerItems(ownKeyID("add"), in: window).contains(ownKeyID("add.antigravity")))

        // Codex keeps its own and leaves ChatGPT, which the card says before.
        XCTAssertEqual(fakeCodexAccount(account)?["type"] as? String, "chatgpt")
        try choose(ownKeyID("add.codex"), inPicker: ownKeyID("add"), in: window)
        XCTAssertTrue(agentText(ownKeyID("cardBody"), in: window)?.contains("signs out of ChatGPT") == true, agentText(ownKeyID("cardBody"), in: window) ?? "nil")
        saveSnapshot(window: window, "agent-own-key-codex-card-dark")
        try typeOwnKey(AgentServiceCheckFixture.openAIKey, in: window)
        let codex = await waitUntil(timeout: 10) { self.isShown(self.ownKeyID("row.codex"), in: window) }
        XCTAssertTrue(codex, agentText(ownKeyID("cardProblem"), in: window) ?? "nil")
        XCTAssertEqual(fakeCodexAccount(account)?["type"] as? String, "apiKey")
        XCTAssertEqual(agentText(ownKeyID("value.codex"), in: window), "Kept by Codex")
        XCTAssertFalse(pickerItems(ownKeyID("menu.codex"), in: window).contains(ownKeyID("recheck.codex")), "it gives the key to nobody")
        let stored = await AgentCredentials.shared.accounts(profileID: AgentAccountCatalog.thisMac)
        XCTAssertEqual(stored.map(\.account), [AgentAccountCatalog.account(ofAgent: "antigravity")], "nothing of Codex's key is in Aere")
        saveSnapshot(window: window, "agent-own-keys-rows-dark")

        // Removing asks, and takes only that one.
        for kind in ["codex", "antigravity"] {
            try choose(ownKeyID("remove.\(kind)"), inPicker: ownKeyID("menu.\(kind)"), in: window)
            try XCTUnwrap(ItemDeleteConfirm.last).confirm()
            let gone = await waitUntil(timeout: 10) { !self.isShown(self.ownKeyID("row.\(kind)"), in: window) }
            XCTAssertTrue(gone, kind)
        }
        XCTAssertNil(fakeCodexAccount(account))
        XCTAssertTrue(isShown(ownKeyID("row.gemini"), in: window), "OpenCode keeps its own")
        XCTAssertEqual(page.keys.keyRows?.map(\.id), ["gemini"])
    }
}
