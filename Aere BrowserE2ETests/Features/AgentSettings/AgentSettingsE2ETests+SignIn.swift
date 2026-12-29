import AereAgentKit
@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import XCTest

/// (Nightly review, 2026-12-14, A1) The Agent pane's "isn't signed in" notice sends people to Settings ▸ AI Agents. That
/// row says the agent is signed out and its button reads "Sign in…".
///
/// (2026-12-16, "Make agent sign-in feel like a normal sign-in") "Sign in…" opens the sign-in sheet, never Terminal: the
/// agent's own ways to sign in as buttons, then "Finish in your browser" (with the agent's one-time code and a box for a
/// code the page gives), then "You're signed in" with the account. Driven against `AgentSignInFakeAgent.py` as a REAL
/// child process, through the in-process driver's presses.
extension AgentSettingsE2ETests {
    /// The fake sign-in agent as an ACP route, keeping its sign-in in `folder` (`--methods` picks which ways it offers).
    private func fakeSignInRoute(_ folder: URL, methods: String? = nil) throws -> AgentSignInRoute {
        let script = try XCTUnwrap(Bundle(for: AgentSettingsE2ETests.self).url(forResource: "AgentSignInFakeAgent", withExtension: "py"),
                                   "the fake sign-in agent is bundled into the E2E target")
        var arguments = [script.path, "--acp", "--state", folder.path]
        if let methods { arguments += ["--methods", methods] }
        return .acp(AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: arguments,
                                    environment: ["PATH": "/usr/bin:/bin", "HOME": folder.path, "LANG": "en_US.UTF-8"],
                                    workingDirectory: folder))
    }

    private func signInFolder() throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp/aere-signin-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock {
            // A failed test must not leave the fake's login program running.
            if let text = try? String(contentsOf: folder.appendingPathComponent("login.pid"), encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(at: folder)
        }
        return folder
    }

    /// The open sign-in sheet once its stage is `stage` (its accessibility value).
    private func signInSheet(_ stage: String, timeout: TimeInterval = 10) async throws -> (AgentSignInSheetController, NSWindow) {
        let reached = await waitUntil(timeout: timeout) {
            (AgentSignInSheetController.current?.view.accessibilityValue() as? String) == stage
        }
        let controller = try XCTUnwrap(AgentSignInSheetController.current, "no sign-in sheet is open")
        XCTAssertTrue(reached, "stage \(controller.view.accessibilityValue() ?? "nil"), wanted \(stage): \(controller.stage)")
        let panel = try XCTUnwrap(controller.view.window)
        panel.layoutIfNeeded()
        return (controller, panel)
    }

    private func sheetText(_ id: String, _ panel: NSWindow) -> String? {
        (driver.findView(identifier: id, in: panel) as? NSTextField)?.stringValue
    }

    private func sheetShows(_ id: String, _ panel: NSWindow) -> Bool {
        guard let view = driver.findView(identifier: id, in: panel) else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    func testSignedOutAgentSignsInFromSettings() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentSignInSheetController.resetForTests()
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode, isConnected: $0 == .claudeCode)
        }
        AgentServices.shared.connectors = connector
        let launcher = FakePaneLauncher()
        launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
        ]
        let claudeFolder = try signInFolder()
        let copilotFolder = try signInFolder()
        launcher.signInRoutes[.claude] = try fakeSignInRoute(claudeFolder)
        launcher.signInRoutes[.copilot] = try fakeSignInRoute(copilotFolder, methods: "key,terminal")
        let saved = AgentPaneServices.launcher
        AgentPaneServices.launcher = launcher
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSignInSheetController.current?.finish(signedIn: false)
                AgentPaneServices.launcher = saved
                AgentPaneSignInMemory.clear()
            }
        }
        // As after the pane's chats with Claude Code and Copilot said they weren't signed in.
        AgentPaneSignInMemory.set(.claude, needsSignIn: true)
        AgentPaneSignInMemory.set(.copilot, needsSignIn: true)
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()

        let id = "aere.settings.agents.connectStatus.claudeCode"
        let shown = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "signedOut" }
        XCTAssertTrue(shown, "value: \(agentValue(id, in: window) ?? "nil")")
        XCTAssertEqual(agentText(id, in: window), "Signed out")
        let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect.claudeCode", in: window) as? NSButton)
        XCTAssertEqual(button.title, "Sign in…")
        XCTAssertTrue(isShown("aere.settings.agents.connect.claudeCode", in: window))
        XCTAssertTrue(AgentPaneSignInMemory.load().isEmpty, "opening Settings offers every agent in the pane again")
        saveSnapshot(window: window, "agent-settings-signed-out")

        try await scenario("An agent that signs in by itself: one press, the browser, done") {
            press("aere.settings.agents.connect.claudeCode", in: window)
            let (controller, panel) = try await signInSheet("choose")
            XCTAssertTrue(window.attachedSheet === panel, "a sheet on the Settings window, not a separate window")
            XCTAssertEqual(Set(launcher.signIns), [.claude])
            XCTAssertEqual(sheetText("aere.agentSignIn.title", panel), "Sign in to Claude Code")
            XCTAssertEqual(controller.view.methodButtons.map(\.title),
                           ["Continue with Fake", "Fake Account · Pro plan", "Sign in with a code instead", "Use an API key"],
                           "the agent's own ways, its own keys left out, paste-a-code last of them, then a key of the person's own")
            XCTAssertTrue(sheetShows("aere.agentSignIn.trust", panel))
            XCTAssertFalse((sheetText("aere.agentSignIn.message", panel) ?? "").lowercased().contains("terminal"))
            saveSnapshot(window: panel, "agent-sign-in-choose")
            XCTAssertEqual(AgentPaneSignInMemory.signedOutInSettings, [.claude, .copilot], "nothing changes until the sign-in finishes")

            press("aere.agentSignIn.method.0", in: panel)
            _ = try await signInSheet("done")
            XCTAssertEqual(sheetText("aere.agentSignIn.title", panel), "You're signed in")
            XCTAssertEqual(sheetText("aere.agentSignIn.account", panel), "Fake Pro · you@example.test", "who the agent says is signed in")
            XCTAssertTrue(FileManager.default.fileExists(atPath: claudeFolder.appendingPathComponent("signed-in").path))
            saveSnapshot(window: panel, "agent-sign-in-done")
            press("aere.agentSignIn.done", in: panel)
            let closed = await waitUntil(timeout: 3) { AgentSignInSheetController.current == nil && window.attachedSheet == nil }
            XCTAssertTrue(closed)
            XCTAssertEqual(agentValue("aere.settings.agents.connectMessage", in: window),
                           "You're signed in to Claude Code. Start a new chat with it.")
            let ready = await waitUntil(timeout: 3) { self.agentValue(id, in: window) == "connected" }
            XCTAssertTrue(ready, "value: \(agentValue(id, in: window) ?? "nil")")
            XCTAssertFalse(AgentPaneSignInMemory.signedOutInSettings.contains(.claude))
            XCTAssertTrue(AgentSignInSheetController.openedURLs.isEmpty, "the agent opened its own page; Aere opened nothing")
        }

        try await scenario("A sign-in with a code: the code shows, a wrong pasted code fails in plain words, Try again works") {
            let copilot = "aere.settings.agents.connectStatus.copilot"
            XCTAssertEqual(agentValue(copilot, in: window), "signedOut")
            press("aere.settings.agents.connect.copilot", in: window)
            let (controller, panel) = try await signInSheet("choose")
            XCTAssertEqual(controller.view.methodButtons.map(\.title), ["Sign in with a code instead"])
            press("aere.agentSignIn.method.0", in: panel)
            _ = try await signInSheet("waiting")
            let filled = await waitUntil(timeout: 5) { self.sheetShows("aere.agentSignIn.code", panel) && self.sheetShows("aere.agentSignIn.openAgain", panel) }
            XCTAssertTrue(filled, "\(controller.stage)")
            XCTAssertEqual(sheetText("aere.agentSignIn.title", panel), "Finish in your browser")
            XCTAssertEqual(sheetText("aere.agentSignIn.code", panel), "ABCD-1234")
            XCTAssertTrue(sheetShows("aere.agentSignIn.paste", panel))
            saveSnapshot(window: panel, "agent-sign-in-waiting-code")
            press("aere.agentSignIn.openAgain", in: panel)
            XCTAssertEqual(AgentSignInSheetController.openedURLs, [URL(string: "https://fake.example.test/oauth/authorize?client_id=fake&state=xyz")!])

            let field = try XCTUnwrap(driver.findView(identifier: "aere.agentSignIn.paste", in: panel) as? NSTextField)
            field.stringValue = "half"
            press("aere.agentSignIn.sendCode", in: panel)
            XCTAssertEqual(sheetText("aere.agentSignIn.hint", panel), "Checking the code…")
            let answered = await waitUntil(timeout: 5) { self.sheetText("aere.agentSignIn.hint", panel) == "That doesn't look like the full code." }
            XCTAssertTrue(answered, "the agent keeps waiting, and the sheet says why: \(controller.stage)")
            XCTAssertTrue(sheetShows("aere.agentSignIn.hint", panel))
            saveSnapshot(window: panel, "agent-sign-in-half-code")
            field.stringValue = "wrong"
            press("aere.agentSignIn.sendCode", in: panel)
            _ = try await signInSheet("failed")
            XCTAssertEqual(sheetText("aere.agentSignIn.message", panel), "The sign-in didn't finish: That code didn't work.")
            XCTAssertEqual((driver.findView(identifier: "aere.agentSignIn.cancel", in: panel) as? NSButton)?.title, "Close")

            press("aere.agentSignIn.tryAgain", in: panel)
            _ = try await signInSheet("choose")
            press("aere.agentSignIn.method.0", in: panel)
            _ = try await signInSheet("waiting")
            let again = try XCTUnwrap(driver.findView(identifier: "aere.agentSignIn.paste", in: panel) as? NSTextField)
            again.stringValue = "  good-code \n"
            press("aere.agentSignIn.sendCode", in: panel)
            _ = try await signInSheet("done")
            XCTAssertEqual(sheetText("aere.agentSignIn.account", panel), "Fake Pro · you@example.test")
            press("aere.agentSignIn.done", in: panel)
            let ready = await waitUntil(timeout: 3) { AgentSignInSheetController.current == nil && self.agentValue(copilot, in: window) != "signedOut" }
            XCTAssertTrue(ready)
            XCTAssertTrue(AgentPaneSignInMemory.signedOutInSettings.isEmpty)
        }

        try await scenario("Cancel while waiting ends the agent's login program; the row stays signed out") {
            try? FileManager.default.removeItem(at: copilotFolder.appendingPathComponent("signed-in"))
            try? FileManager.default.removeItem(at: copilotFolder.appendingPathComponent("login.pid"))
            AgentPaneSignInMemory.set(.copilot, needsSignIn: true)
            var result: Bool?
            AgentSignInSheetController.present(.copilot, in: window) { result = $0 }
            let (_, panel) = try await signInSheet("choose")
            press("aere.agentSignIn.method.0", in: panel)
            _ = try await signInSheet("waiting")
            let started = await waitUntil(timeout: 5) {
                FileManager.default.fileExists(atPath: copilotFolder.appendingPathComponent("login.pid").path)
            }
            XCTAssertTrue(started)
            let text = try String(contentsOf: copilotFolder.appendingPathComponent("login.pid"), encoding: .utf8)
            let pid = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            press("aere.agentSignIn.cancel", in: panel)
            let closed = await waitUntil(timeout: 3) { AgentSignInSheetController.current == nil }
            XCTAssertTrue(closed)
            XCTAssertEqual(result, false)
            let gone = await waitUntil(timeout: 5) { kill(pid, 0) != 0 }
            XCTAssertTrue(gone, "the hidden login program ended with the sheet")
            XCTAssertTrue(AgentPaneSignInMemory.signedOutInSettings.contains(.copilot), "closing early doesn't count as signed in")
        }

        try await scenario("An agent that isn't set up says so in plain words") {
            var result: Bool?
            AgentSignInSheetController.present(.antigravity, in: window) { result = $0 }
            let (_, panel) = try await signInSheet("failed")
            XCTAssertEqual(sheetText("aere.agentSignIn.message", panel),
                           "Antigravity isn't set up on this Mac yet. Set it up first, then sign in.")
            saveSnapshot(window: panel, "agent-sign-in-not-set-up")
            press("aere.agentSignIn.cancel", in: panel)
            let closed = await waitUntil(timeout: 3) { AgentSignInSheetController.current == nil }
            XCTAssertTrue(closed)
            XCTAssertEqual(result, false)
        }
    }

    /// (2026-12-16, real play-test) OpenCode never turns out signed out, so its ready row has "Add account…": its own
    /// providers, though its list starts empty. (2026-12-27) The accounts are under the row, each with Sign Out…, and follow
    /// what another program does. A chat that finds another agent signed out changes that
    /// agent's row in a Settings window that is already open.
    func testOpenCodeAddsAnAccountFromItsReadyRow() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentSignInSheetController.resetForTests()
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map { AgentConnectTargetStatus(target: $0, isInstalled: false, isConnected: false) }
        AgentServices.shared.connectors = connector
        let launcher = FakePaneLauncher()
        launcher.choiceList = [
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true, unavailableReason: nil, models: []),
        ]
        let folder = try signInFolder()
        let script = try XCTUnwrap(Bundle(for: AgentSettingsE2ETests.self).url(forResource: "AgentSignInFakeAgent", withExtension: "py"))
        let program = folder.appendingPathComponent("opencode")
        try "#!/bin/sh\nexec /usr/bin/python3 '\(script.path)' --opencode \"$@\"\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        launcher.signInRoutes[.opencode] = .openCode(program: program, environment: ["PATH": "/usr/bin:/bin", "HOME": folder.path, "OPENCODE_FAKE_OWN": "1"],
                                                     workingDirectory: folder)
        OpenCodeAccountsView.resetForTests()
        let interval = OpenCodeAccountsView.refreshInterval
        let saved = AgentPaneServices.launcher
        AgentPaneServices.launcher = launcher
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSignInSheetController.current?.finish(signedIn: false)
                AgentPaneServices.launcher = saved
                AgentPaneSignInMemory.clear()
                OpenCodeAccountsView.refreshInterval = interval
                OpenCodeAccountsView.resetForTests()
            }
        }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()

        let row = "aere.settings.agents.connect.opencode"
        let status = "aere.settings.agents.connectStatus.opencode"
        let ready = await waitUntil(timeout: 5) { self.agentValue(status, in: window) == "ready" && self.isShown(row, in: window) }
        XCTAssertTrue(ready, "value: \(agentValue(status, in: window) ?? "nil")")
        XCTAssertEqual((driver.findView(identifier: row, in: window) as? NSButton)?.title, "Add account…")
        func accounts() -> [String] {
            (0..<5).compactMap { index in
                let base = "aere.settings.agents.openCodeAccount.\(index)"
                guard isShown(base + ".remove", in: window), let title = agentText(base + ".title", in: window), let whose = agentText(base + ".status", in: window) else { return nil }
                return "\(title): \(whose)"
            }
        }
        let listed = await waitUntil(timeout: 10) { accounts() == ["Already: me"] }
        XCTAssertTrue(listed, "\(accounts())")
        XCTAssertEqual(agentText(status, in: window), "✓ Ready · 1 account")
        XCTAssertFalse(isShown("aere.settings.agents.connect.copilot", in: window), "Copilot says by itself when it is signed out")
        AgentPaneSignInMemory.set(.copilot, needsSignIn: true)
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.copilot", in: window), "signedOut", "the open page follows the chat")
        XCTAssertTrue(isShown("aere.settings.agents.connect.copilot", in: window))
        saveSnapshot(window: window, "agent-settings-opencode-sign-in")

        press(row, in: window)
        let (controller, panel) = try await signInSheet("choose")
        XCTAssertEqual(controller.view.methodButtons.map(\.title),
                       ["OpenCode account", "Already · Sign in ✓", "Code Plan · Device code", "Fake Plan · Sign in with Fake"])
        XCTAssertEqual(controller.view.methodButtons.map(\.keyEquivalent), ["\r", "", "", ""], "OpenCode's own account is the answer")
        saveSnapshot(window: panel, "agent-sign-in-opencode")
        press("aere.agentSignIn.method.3", in: panel)
        _ = try await signInSheet("done")
        XCTAssertEqual(AgentSignInSheetController.openedURLs.map(\.host), ["fake.example.test"])
        press("aere.agentSignIn.done", in: panel)
        let closed = await waitUntil(timeout: 3) { AgentSignInSheetController.current == nil }
        XCTAssertTrue(closed)
        XCTAssertEqual(agentValue("aere.settings.agents.connectMessage", in: window), "You're signed in to OpenCode. Start a new chat with it.")
        XCTAssertEqual(agentValue(status, in: window), "ready")
        let added = await waitUntil(timeout: 10) { accounts() == ["Already: me", "Fake Plan: Signed in"] }
        XCTAssertTrue(added, "the account just added: \(accounts())")
        XCTAssertEqual(agentText(status, in: window), "✓ Ready · 2 accounts")
        saveSnapshot(window: window, "agent-settings-opencode-accounts")

        try await scenario("Sign Out… asks, then signs that one account out") {
            press("aere.settings.agents.openCodeAccount.0.remove", in: window)
            let ask = try XCTUnwrap(ItemDeleteConfirm.last)
            XCTAssertEqual(ask.questionLabel.stringValue, "Sign OpenCode out of Already (me)? You can sign in again in your browser. Its chats stay.")
            ask.confirm()
            let gone = await waitUntil(timeout: 10) { accounts() == ["Fake Plan: Signed in"] }
            XCTAssertTrue(gone, "\(accounts())")
            XCTAssertNotEqual(agentValue("aere.settings.agents.connectMessage", in: window), "", "one is still signed in")
        }

        try await scenario("Signed out and in somewhere else, a terminal say: the row follows when Settings comes to the front") {
            OpenCodeAccountsView.refreshInterval = 0
            let file = folder.appendingPathComponent("accounts.json")
            func comesBack(with accounts: String) throws {
                try accounts.write(to: file, atomically: true, encoding: .utf8)
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            }
            try comesBack(with: "{\"already\": []}")
            let none = await waitUntil(timeout: 10) { accounts().isEmpty && !(self.agentText(status, in: window) ?? "").contains("account") }
            XCTAssertTrue(none, "\(accounts())")
            XCTAssertEqual(agentValue("aere.settings.agents.connectMessage", in: window), "", "it doesn't go on saying \"You're signed in\"")
            try comesBack(with: "{\"already\": [], \"opencode\": [{\"type\": \"credential\", \"id\": \"cred_own\", \"method\": \"oauth\", \"label\": \"you@example.test\"}]}")
            let own = await waitUntil(timeout: 10) { accounts() == ["OpenCode account: you@example.test"] }
            XCTAssertTrue(own, "\(accounts())")
            try comesBack(with: "{\"already\": [{\"type\": \"credential\", \"id\": \"cred_x\", \"method\": \"oauth\", \"label\": \"me\", \"status\": {\"status\": \"needs_auth\"}}]}")
            let ended = await waitUntil(timeout: 10) { accounts() == ["Already: Sign-in ended · me"] }
            XCTAssertTrue(ended, "which one: \(accounts())")
        }
    }

    /// Dark mode: the sheet's card, ink and text follow the appearance.
    func testSignInSheetInDarkMode() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        AgentSignInSheetController.resetForTests()
        let launcher = FakePaneLauncher()
        let folder = try signInFolder()
        launcher.signInRoutes[.antigravity] = try fakeSignInRoute(folder, methods: "agent,terminal")
        let saved = AgentPaneServices.launcher
        AgentPaneServices.launcher = launcher
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSignInSheetController.current?.finish(signedIn: false)
                AgentPaneServices.launcher = saved
            }
        }
        let (window, _) = openAgentsSettings(dark: true)
        AgentSignInSheetController.present(.antigravity, in: window) { _ in }
        let (controller, panel) = try await signInSheet("choose")
        XCTAssertEqual(controller.view.methodButtons.map(\.title), ["Continue with Fake", "Sign in with a code instead", "Use an API key"])
        XCTAssertTrue(controller.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        saveSnapshot(window: panel, "agent-sign-in-choose-dark")
        press("aere.agentSignIn.method.1", in: panel)
        _ = try await signInSheet("waiting")
        _ = await waitUntil(timeout: 5) { self.sheetShows("aere.agentSignIn.code", panel) }
        XCTAssertTrue(sheetShows("aere.agentSignIn.hint", panel), "Antigravity explains Google's usual check")
        saveSnapshot(window: panel, "agent-sign-in-waiting-dark")
        press("aere.agentSignIn.cancel", in: panel)
        let closed = await waitUntil(timeout: 3) { AgentSignInSheetController.current == nil }
        XCTAssertTrue(closed)
    }
}
