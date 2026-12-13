import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 4, credentials stream) The Accounts section driven through its real controls: type a key, press Save,
/// two-press Remove, local model address, a full browser sign-in from the button.
extension AgentSettingsE2ETests {
    private struct AccountsHarness {
        var window: NSWindow
        var section: AccountsBothPartsView
    }

    private func openAccountsSection() -> AccountsHarness {
        let width = AereSettingsTabsView.pageWidth
        let section = AccountsBothPartsView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        let height = section.height(forWidth: width)
        section.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: section.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = section
        window.orderBack(nil)
        section.layoutSubtreeIfNeeded()
        return AccountsHarness(window: window, section: section)
    }

    private func statusValue(_ id: String, in window: NSWindow) -> String? {
        driver.findView(identifier: "aere.settings.agents.account.\(id).status", in: window)?.accessibilityHelp()
    }

    private func statusText(_ id: String, in window: NSWindow) -> String? {
        (driver.findView(identifier: "aere.settings.agents.account.\(id).status", in: window) as? NSTextField)?.stringValue
    }

    private func setField(_ id: String, _ text: String, in window: NSWindow) throws {
        let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.\(id).field", in: window) as? NSTextField, id)
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    @discardableResult
    private func press(_ id: String, _ part: String, in window: NSWindow) -> Bool {
        driver.pressElement(identifier: "aere.settings.agents.account.\(id).\(part)", in: window)
    }

    /// Every string a screen reader or a snapshot could get from the section's views.
    private func exposedStrings(in view: NSView) -> [String] {
        var strings: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, !(field is NSSecureTextField) { strings.append(field.stringValue) }
            if let button = view as? NSButton { strings.append(button.title) }
            strings += [view.accessibilityLabel(), view.accessibilityHelp(), view.toolTip, view.accessibilityIdentifier()].compactMap { $0 }
            if let value = view.accessibilityValue() as? String { strings.append(value) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return strings
    }

    func testAccountsSectionSavesRemovesAndSignsInThroughRealControls() async throws {
        let fixture = AgentOAuthFixture(server: fixtureServer)
        fixture.install()
        AgentCredentials.shared.resetForTests()
        AgentCredentials.shared.chatGPTConfig = fixture.chatGPTConfig
        let target = try XCTUnwrap(AgentCredentials.shared.target(), "the test session's window has a profile")
        let credentials = AgentCredentials.shared
        let harness = openAccountsSection()
        let window = harness.window
        // Each refresh asks (the fake) Codex again, not at most every 5 s.
        AgentAccountsSectionView.codexRefreshInterval = 0
        defer { window.close(); AgentAccountsSectionView.codexRefreshInterval = 5 }

        let loaded = await waitUntil(timeout: 5) { self.statusText("anthropic", in: window) == "Not connected" }
        XCTAssertTrue(loaded)

        try scenario("the caption names the profile; Claude has a note and no sign-in button") {
            let caption = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.accounts.caption", in: window) as? NSTextField)
            XCTAssertTrue(caption.stringValue.contains(target.name), caption.stringValue)
            XCTAssertEqual(caption.accessibilityHelp(), target.name)
            let note = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.accounts.claudeNote", in: window) as? NSTextField)
            XCTAssertTrue(note.stringValue.contains("installed Claude Code"))
            XCTAssertNotNil(driver.findView(identifier: "aere.settings.agents.accounts.copilotNote", in: window))
            for suffix in ["connect", "claude.connect"] {
                XCTAssertNil(driver.findView(identifier: "aere.settings.agents.account.\(suffix)", in: window))
            }
            XCTAssertNil(AgentAccountCatalog.options.first { $0.title.contains("Sign in with Claude") })
        }

        try await scenario("a bad key is explained and not saved") {
            try setField("anthropic", "abc", in: window)
            XCTAssertTrue(press("anthropic", "save", in: window))
            let shown = await waitUntil(timeout: 5) {
                (self.driver.findView(identifier: "aere.settings.agents.account.anthropic.problem", in: window) as? NSTextField)?.stringValue.isEmpty == false
            }
            XCTAssertTrue(shown)
            let stored = await credentials.accounts(profileID: target.id)
            XCTAssertTrue(stored.isEmpty)
        }

        let key = "sk-ant-test-0123456789abcdef"
        try await scenario("a good key is saved, masked, cleared from the field, and never exposed") {
            try setField("anthropic", key, in: window)
            let problemGone = await waitUntil(timeout: 2) {
                (self.driver.findView(identifier: "aere.settings.agents.account.anthropic.problem", in: window) as? NSTextField)?.stringValue.isEmpty != false
            }
            XCTAssertTrue(problemGone, "typing clears the old problem")
            XCTAssertTrue(press("anthropic", "save", in: window))
            let connected = await waitUntil(timeout: 5) { self.statusValue("anthropic", in: window) == "connected" }
            XCTAssertTrue(connected)
            XCTAssertEqual(statusText("anthropic", in: window), "Key ••••cdef")
            let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.anthropic.field", in: window) as? NSTextField)
            XCTAssertEqual(field.stringValue, "", "the key is cleared once saved")
            let saved = await credentials.store.credential(provider: .anthropic, account: "default", profileID: target.id)
            XCTAssertEqual(saved?.secret, key)
            XCTAssertEqual(saved?.metadata["hint"], "cdef")
            for text in exposedStrings(in: harness.section) {
                XCTAssertFalse(text.contains(key), "a view exposes the key")
                XCTAssertFalse(text.contains("0123456789abcdef"), "a view exposes part of the key")
            }
            XCTAssertNil(statusValue("openai", in: window).flatMap { $0 == "connected" ? $0 : nil })
        }

        try await scenario("Remove takes two presses") {
            let remove = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.anthropic.remove", in: window) as? NSButton)
            XCTAssertFalse(remove.isHidden)
            XCTAssertTrue(press("anthropic", "remove", in: window))
            XCTAssertEqual(remove.accessibilityValue() as? String, "armed")
            let still = await credentials.accounts(profileID: target.id)
            XCTAssertEqual(still.count, 1, "one press only arms it")
            XCTAssertTrue(press("anthropic", "remove", in: window))
            let removed = await waitUntil(timeout: 5) { self.statusValue("anthropic", in: window) == "notConnected" }
            XCTAssertTrue(removed)
            let left = await credentials.accounts(profileID: target.id)
            XCTAssertTrue(left.isEmpty)
            XCTAssertTrue(remove.isHidden)
        }

        try await scenario("the armed state wears off") {
            AgentAccountsSectionView.armSeconds = 0.3
            try setField("openai", "sk-openai-test-0123456789", in: window)
            XCTAssertTrue(press("openai", "save", in: window))
            let connected = await waitUntil(timeout: 5) { self.statusValue("openai", in: window) == "connected" }
            XCTAssertTrue(connected)
            XCTAssertTrue(press("openai", "remove", in: window))
            let remove = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.openai.remove", in: window) as? NSButton)
            XCTAssertEqual(remove.accessibilityValue() as? String, "armed")
            let disarmed = await waitUntil(timeout: 3) { (remove.accessibilityValue() as? String) == "" }
            XCTAssertTrue(disarmed)
            let kept = await credentials.accounts(profileID: target.id)
            XCTAssertEqual(kept.count, 1)
            AgentAccountsSectionView.armSeconds = 4
        }

        try await scenario("the OpenRouter key row is its own account, apart from Connect OpenRouter") {
            try setField("openrouterKey", "sk-or-v1-handmade-0123456789", in: window)
            XCTAssertTrue(press("openrouterKey", "save", in: window))
            let connected = await waitUntil(timeout: 5) { self.statusValue("openrouterKey", in: window) == "connected" }
            XCTAssertTrue(connected)
            XCTAssertEqual(statusValue("openrouter", in: window), "notConnected")
            let accounts = await credentials.accounts(profileID: target.id)
            XCTAssertTrue(accounts.contains { $0.provider == .openrouter && $0.account == "key" })
        }

        try await scenario("a local model needs an http(s) address; presets fill it in") {
            try setField("local", "ftp://nope", in: window)
            XCTAssertTrue(press("local", "save", in: window))
            let problem = await waitUntil(timeout: 5) {
                (self.driver.findView(identifier: "aere.settings.agents.account.local.problem", in: window) as? NSTextField)?.stringValue.isEmpty == false
            }
            XCTAssertTrue(problem)
            XCTAssertTrue(press("local", "preset.ollama", in: window))
            let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.local.field", in: window) as? NSTextField)
            XCTAssertEqual(field.stringValue, "http://127.0.0.1:11434")
            XCTAssertTrue(press("local", "save", in: window))
            let connected = await waitUntil(timeout: 5) { self.statusValue("local", in: window) == "connected" }
            XCTAssertTrue(connected)
            XCTAssertEqual(statusText("local", in: window), "http://127.0.0.1:11434")
            let saved = await credentials.store.credential(provider: .localModel, account: "default", profileID: target.id)
            XCTAssertEqual(saved?.metadata["baseURL"], "http://127.0.0.1:11434")
            XCTAssertEqual(saved?.secret, "")
        }

        try await scenario("Sign in with ChatGPT from the button runs Codex's own sign-in; Sign Out signs Codex out") {
            let file = try useFakeCodexAccount()
            harness.section.refresh()
            let ready = await waitUntil(timeout: 10) { self.statusValue("chatgpt", in: window) == "notConnected" }
            XCTAssertTrue(ready)
            XCTAssertEqual(statusText("chatgpt", in: window), "Not signed in")
            credentials.openURL = { url in
                let session = URLSession(configuration: .ephemeral)
                Task.detached { _ = try? await session.data(from: url) }
            }
            XCTAssertTrue(press("chatgpt", "connect", in: window))
            let signedIn = await waitUntil(timeout: 10) { self.statusValue("chatgpt", in: window) == "connected" }
            XCTAssertTrue(signedIn)
            XCTAssertEqual(statusText("chatgpt", in: window), "Signed in as fixture@example.test")
            XCTAssertEqual(credentials.openedURLs.last?.query, Self.fakeCodexAuthQuery)
            let saved = await credentials.store.credential(provider: .chatgpt, account: "default", profileID: target.id)
            XCTAssertNil(saved, "nothing goes into Aere's Keychain")
            let connect = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.chatgpt.connect", in: window) as? NSButton)
            XCTAssertTrue(connect.isHidden, "Sign Out takes Sign In's place")
            let signOut = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.chatgpt.remove", in: window) as? NSButton)
            XCTAssertFalse(signOut.isHidden)
            XCTAssertEqual(signOut.title, "Sign Out")
            XCTAssertTrue(press("chatgpt", "remove", in: window))
            XCTAssertEqual(signOut.title, "Press again to sign out")
            XCTAssertTrue(press("chatgpt", "remove", in: window))
            let out = await waitUntil(timeout: 10) { self.statusValue("chatgpt", in: window) == "notConnected" }
            XCTAssertTrue(out)
            XCTAssertNil(fakeCodexAccount(file))
            XCTAssertFalse(connect.isHidden)
        }

        try await scenario("a sign-in the user walks away from can be cancelled with the same button") {
            credentials.openURL = { _ in }
            let before = credentials.openedURLs.count
            XCTAssertTrue(press("chatgpt", "connect", in: window))
            let waiting = await waitUntil(timeout: 5) { self.statusValue("chatgpt", in: window) == "waiting" }
            XCTAssertTrue(waiting)
            let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.chatgpt.connect", in: window) as? NSButton)
            XCTAssertEqual(button.title, "Cancel")
            let opened = await waitUntil(timeout: 10) { credentials.openedURLs.count == before + 1 }
            XCTAssertTrue(opened)
            XCTAssertTrue(press("chatgpt", "connect", in: window))
            let back = await waitUntil(timeout: 10) { self.statusValue("chatgpt", in: window) == "notConnected" }
            XCTAssertTrue(back)
            XCTAssertEqual(button.title, "Sign In")
        }

        try await scenario("Codex not set up: the line says so and Sign In waits") {
            credentials.codexLaunch = { nil }
            harness.section.refresh()
            let shown = await waitUntil(timeout: 5) { self.statusValue("chatgpt", in: window) == "notInstalled" }
            XCTAssertTrue(shown)
            XCTAssertEqual(statusText("chatgpt", in: window), "Set up Codex first")
            let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.chatgpt.connect", in: window) as? NSButton)
            XCTAssertFalse(button.isEnabled)
        }

        await scenario("deleting the profile removes its accounts") {
            credentials.profileWasDeleted(target.id)
            let gone = await waitUntil(timeout: 5) {
                harness.section.refresh()
                return self.statusValue("openai", in: window) == "notConnected"
            }
            XCTAssertTrue(gone)
            let accounts = await credentials.accounts(profileID: target.id)
            XCTAssertTrue(accounts.isEmpty)
        }
        harness.section.onNeedsRelayout = nil
    }
}

/// (Polish 2026-12-13) Settings showed "ChatGPT plan · Checking…" forever when the check never finished (finding Codex
/// reads the login shell; Codex itself can hang). Story: the check gives up after its timeout with "Couldn't check your
/// plan" and Try Again; a late answer doesn't flip the line back; Try Again asks again (it never starts a sign-in) and
/// then shows the account; a Codex that can't start ends the same way at once.
extension AgentSettingsE2ETests {
    func testChatGPTPlanCheckGivesUpWithTryAgainInsteadOfCheckingForever() async throws {
        AgentCredentials.shared.resetForTests()
        let credentials = AgentCredentials.shared
        AgentAccountsSectionView.codexRefreshInterval = 0
        AgentAccountsSectionView.codexCheckTimeout = 1
        // A checker that hangs for 6 s and ignores cancellation (like a login shell that never returns).
        credentials.codexLaunch = {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 6) { continuation.resume() }
            }
            return nil
        }
        let started = Date()
        let harness = openAccountsSection()
        let window = harness.window
        defer {
            window.close()
            AgentAccountsSectionView.codexRefreshInterval = 5
            AgentAccountsSectionView.codexCheckTimeout = 10
            credentials.resetForTests()
        }

        try await scenario("the line shows Checking… and then gives up after the timeout") {
            XCTAssertEqual(statusValue("chatgpt", in: window), "checking", "the check starts when the line is shown")
            let gaveUp = await waitUntil(timeout: 5) { self.statusValue("chatgpt", in: window) == "unknown" }
            XCTAssertTrue(gaveUp)
            XCTAssertLessThan(Date().timeIntervalSince(started), 4.5, "ended by the timeout, not by the slow answer")
            XCTAssertEqual(statusText("chatgpt", in: window), "Couldn't check your plan")
            let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.chatgpt.connect", in: window) as? NSButton)
            XCTAssertFalse(button.isHidden)
            XCTAssertTrue(button.isEnabled)
            XCTAssertEqual(button.title, "Try Again")
            XCTAssertEqual(button.accessibilityValue() as? String, "retry")
            for text in exposedStrings(in: harness.section) {
                XCTAssertFalse(text.contains("Checking"), "no line keeps saying Checking…: \(text)")
            }
        }

        try await scenario("the slow answer arriving late doesn't change the line") {
            try await Task.sleep(for: .seconds(5.5))
            XCTAssertEqual(statusValue("chatgpt", in: window), "unknown")
            XCTAssertEqual(statusText("chatgpt", in: window), "Couldn't check your plan")
        }

        try await scenario("Try Again asks again (no sign-in) and shows the account") {
            try useFakeCodexAccount(signedIn: true)
            AgentAccountsSectionView.codexCheckTimeout = 15
            XCTAssertTrue(press("chatgpt", "connect", in: window))
            let signedIn = await waitUntil(timeout: 15) { self.statusValue("chatgpt", in: window) == "connected" }
            XCTAssertTrue(signedIn, "\(String(describing: statusValue("chatgpt", in: window)))")
            XCTAssertEqual(statusText("chatgpt", in: window), "Signed in as fixture@example.test")
            XCTAssertTrue(credentials.openedURLs.isEmpty, "Try Again never opens a sign-in page")
        }

        try await scenario("a Codex that can't start ends at once with the same plain line") {
            let broken = AgentChatLaunch(protocolKind: .codexAppServer, executable: URL(fileURLWithPath: "/nonexistent/codex"),
                                         arguments: ["app-server"], environment: [:], workingDirectory: nil)
            credentials.codexLaunch = { broken }
            harness.section.refresh()
            let failed = await waitUntil(timeout: 10) { self.statusValue("chatgpt", in: window) == "unknown" }
            XCTAssertTrue(failed)
            XCTAssertEqual(statusText("chatgpt", in: window), "Couldn't check your plan")
        }
    }
}
