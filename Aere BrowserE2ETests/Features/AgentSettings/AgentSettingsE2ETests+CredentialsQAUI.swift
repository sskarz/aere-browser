import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 4, credentials stream QA) The Accounts section through its real controls under rapid and hostile input.
extension AgentSettingsE2ETests {
    private func qaOpenSection() -> (window: NSWindow, section: AccountsBothPartsView) {
        let width = AereSettingsTabsView.pageWidth
        let section = AccountsBothPartsView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        section.frame = NSRect(x: 0, y: 0, width: width, height: section.height(forWidth: width))
        let window = NSWindow(contentRect: section.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = section
        window.orderBack(nil)
        section.layoutSubtreeIfNeeded()
        return (window, section)
    }

    private func qaID(_ id: String, _ part: String) -> String { "aere.settings.agents.account.\(id).\(part)" }

    private func qaStatus(_ id: String, _ window: NSWindow) -> String? { driver.findView(identifier: qaID(id, "status"), in: window)?.accessibilityHelp() }

    private func qaSetField(_ id: String, _ text: String, _ window: NSWindow) throws -> NSTextField {
        let field = try XCTUnwrap(driver.findView(identifier: qaID(id, "field"), in: window) as? NSTextField, id)
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        return field
    }

    private func qaProblem(_ id: String, _ window: NSWindow) -> String {
        (driver.findView(identifier: qaID(id, "problem"), in: window) as? NSTextField)?.stringValue ?? ""
    }

    private func qaAllStrings(_ view: NSView) -> [String] {
        var strings: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField { strings.append(field.stringValue) }
            if let button = view as? NSButton { strings.append(button.title) }
            strings += [view.accessibilityLabel(), view.accessibilityHelp(), view.toolTip, view.accessibilityIdentifier(),
                        view.accessibilityPlaceholderValue()].compactMap { $0 }
            if let value = view.accessibilityValue() as? String { strings.append(value) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return strings
    }

    func testAccountsSectionUnderHostileAndRapidInput() async throws {
        let fixture = AgentOAuthFixture(server: fixtureServer)
        fixture.install()
        AgentCredentials.shared.resetForTests()
        AgentCredentials.shared.chatGPTConfig = fixture.chatGPTConfig
        let credentials = AgentCredentials.shared
        let target = try XCTUnwrap(credentials.target())
        let (window, section) = qaOpenSection()
        defer { section.onNeedsRelayout = nil; window.close() }
        // "notConnected" is also the value while no profile is known: wait for the text of a loaded, enabled row.
        let loaded = await waitUntil(timeout: 5) {
            (self.driver.findView(identifier: self.qaID("anthropic", "status"), in: window) as? NSTextField)?.stringValue == "Not connected"
        }
        XCTAssertTrue(loaded)

        try await scenario("wrong key shapes of every kind are explained, never saved, never echoed back") {
            let secretish = "sk-ant-SHOULDNOTECHO"
            let cases: [(String, String)] = [
                ("", "empty"), ("   \n\t ", "whitespace"), (String(repeating: "k", count: 100_000), "100k characters"),
                ("sk-ant-0123456789\nabcdef0123", "newline inside"), ("sk-ant-0123456789\tabcdef0123", "tab inside"),
                ("sk-ant-0123456789\u{200B}abcdef", "zero width space"), ("sk-ant-0123456789é-abcdef", "non-ASCII"),
                ("sk-ant-\u{7F}0123456789abcdef", "DEL"), ("sk-ant-0123456789\0abcdef", "NUL"), ("sk-ant-short", "too short"),
                ("sk-OPENAI-0123456789abcdef", "wrong prefix"), (secretish + " " + secretish, "two keys pasted"),
                ("😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀", "emoji"),
            ]
            for (text, name) in cases {
                let field = try qaSetField("anthropic", text, window)
                XCTAssertTrue(driver.pressElement(identifier: qaID("anthropic", "save"), in: window), name)
                let shown = await waitUntil(timeout: 3) { !self.qaProblem("anthropic", window).isEmpty }
                XCTAssertTrue(shown, name)
                XCTAssertFalse(qaProblem("anthropic", window).contains("SHOULDNOTECHO"), name)
                XCTAssertEqual(qaStatus("anthropic", window), "notConnected", name)
                field.stringValue = ""
            }
            let stored = await credentials.accounts(profileID: target.id)
            XCTAssertTrue(stored.isEmpty)
        }

        try await scenario("the key field never gives the key to a screen reader, before or after saving; padded pastes are trimmed") {
            let key = "sk-ant-QA-0123456789ABCDEF"
            let field = try qaSetField("anthropic", "  \(key)\n", window)
            XCTAssertTrue(field is NSSecureTextField)
            for text in qaAllStrings(section) + [String(describing: field.accessibilityValue() ?? "")] where !(text == field.stringValue) {
                XCTAssertFalse(text.contains("0123456789ABCDEF"), "exposed before saving")
            }
            XCTAssertTrue(driver.pressElement(identifier: qaID("anthropic", "save"), in: window))
            let saved = await waitUntil(timeout: 5) { self.qaStatus("anthropic", window) == "connected" }
            XCTAssertTrue(saved)
            let stored = await credentials.store.credential(provider: .anthropic, account: "default", profileID: target.id)
            XCTAssertEqual(stored?.secret, key, "whitespace around a pasted key is trimmed")
            for text in qaAllStrings(section) { XCTAssertFalse(text.contains("0123456789ABCDEF")) }
        }

        try await scenario("ten Save presses in a row make one account; a second key replaces the first and the hint follows") {
            for index in 0..<10 {
                _ = try qaSetField("openai", "sk-rapid-key-\(index)-0123456789", window)
                XCTAssertTrue(driver.pressElement(identifier: qaID("openai", "save"), in: window))
            }
            let connected = await waitUntil(timeout: 5) { self.qaStatus("openai", window) == "connected" }
            XCTAssertTrue(connected)
            try await Task.sleep(nanoseconds: 300_000_000)
            let accounts = await credentials.accounts(profileID: target.id).filter { $0.provider == .openai }
            XCTAssertEqual(accounts.count, 1)
            let stored = await credentials.store.credential(provider: .openai, account: "default", profileID: target.id)
            XCTAssertEqual(stored?.metadata["hint"], String((stored?.secret ?? "").suffix(4)), "hint and secret are one write")
            XCTAssertEqual((driver.findView(identifier: qaID("openai", "status"), in: window) as? NSTextField)?.stringValue,
                           "Key ••••" + String((stored?.secret ?? "").suffix(4)))
        }

        try await scenario("saving a new key disarms a pending Remove, so the next press only arms it") {
            AgentAccountsSectionView.armSeconds = 30
            XCTAssertTrue(driver.pressElement(identifier: qaID("openai", "remove"), in: window))
            let remove = try XCTUnwrap(driver.findView(identifier: qaID("openai", "remove"), in: window) as? NSButton)
            XCTAssertEqual(remove.accessibilityValue() as? String, "armed")
            _ = try qaSetField("openai", "sk-replacement-key-0123456789", window)
            XCTAssertTrue(driver.pressElement(identifier: qaID("openai", "save"), in: window))
            let disarmed = await waitUntil(timeout: 5) { (remove.accessibilityValue() as? String) == "" }
            XCTAssertTrue(disarmed)
            XCTAssertTrue(driver.pressElement(identifier: qaID("openai", "remove"), in: window))
            try await Task.sleep(nanoseconds: 300_000_000)
            let still = await credentials.accounts(profileID: target.id).filter { $0.provider == .openai }
            XCTAssertEqual(still.count, 1, "one press after a re-save must not delete the new key")
            AgentAccountsSectionView.armSeconds = 4
        }

        try await scenario("local model addresses: hostile ones are refused, the stored address never carries credentials") {
            let refused = ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "ftp://127.0.0.1", "//127.0.0.1", "http://", "http:///x",
                           "http://user:pw@127.0.0.1:11434", "http://127.0.0.1:11434?token=1", "http://127.0.0.1:11434#frag", "http://127.0.0.1:0",
                           "http://127.0.0.1:99999", "http://127.0.0.1:abc", "http://ho st", "http://[::1", "", "   ", "http://" + String(repeating: "a", count: 600)]
            for raw in refused {
                XCTAssertNil(AgentAccountCatalog.normalizedLocalURL(raw), raw)
                _ = try qaSetField("local", raw, window)
                XCTAssertTrue(driver.pressElement(identifier: qaID("local", "save"), in: window))
                let shown = await waitUntil(timeout: 3) { !self.qaProblem("local", window).isEmpty }
                XCTAssertTrue(shown, raw)
                XCTAssertEqual(qaStatus("local", window), "notConnected", raw)
            }
            let accepted = ["http://127.0.0.1:11434/", "https://[::1]:8080/v1//", "HTTP://LOCALHOST:1234", " http://localhost \n"]
            for raw in accepted {
                let url = try XCTUnwrap(AgentAccountCatalog.normalizedLocalURL(raw), raw)
                XCTAssertNil(url.user); XCTAssertNil(url.query); XCTAssertNil(url.fragment)
                XCTAssertFalse(url.absoluteString.hasSuffix("/"))
            }
        }

        try await scenario("Sign In / Cancel pressed in quick succession ends in a clean state with Codex's sign-in cancelled") {
            let file = try useFakeCodexAccount()
            AgentAccountsSectionView.codexRefreshInterval = 0
            defer { AgentAccountsSectionView.codexRefreshInterval = 5 }
            section.refresh()
            let ready = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(ready)
            credentials.openURL = { _ in }
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let waiting = await waitUntil(timeout: 5) { self.qaStatus("chatgpt", window) == "waiting" }
            XCTAssertTrue(waiting)
            let firstOpened = await waitUntil(timeout: 10) { credentials.openedURLs.count == 1 }
            XCTAssertTrue(firstOpened, "the browser was asked to open the sign-in")
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let back = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(back)
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let again = await waitUntil(timeout: 5) { self.qaStatus("chatgpt", window) == "waiting" }
            XCTAssertTrue(again)
            let opened = await waitUntil(timeout: 10) { credentials.openedURLs.count == 2 }
            XCTAssertTrue(opened)
            // The cancelled sign-in's page is gone (that Codex was ended), so a late visit signs nobody in.
            let first = credentials.openedURLs[0]
            let stale = await Task.detached { RawLoopback.get(port: UInt16(first.port ?? 0), target: "/oauth/authorize?\(first.query ?? "")") }.value
            XCTAssertNil(stale, "the cancelled sign-in's listener is gone")
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let finished = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(finished)
            XCTAssertEqual(qaProblem("chatgpt", window), "", "cancelling is not an error")
            XCTAssertNil(fakeCodexAccount(file))
        }

        try await scenario("a sign-in declined in the browser says so and leaves nobody signed in") {
            let file = try useFakeCodexAccount(login: "fail")
            credentials.openURL = { url in
                let session = URLSession(configuration: .ephemeral)
                Task.detached { _ = try? await session.data(from: url) }
            }
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let shown = await waitUntil(timeout: 10) { !self.qaProblem("chatgpt", window).isEmpty }
            XCTAssertTrue(shown)
            XCTAssertEqual(qaProblem("chatgpt", window), "The sign-in didn't finish: access_denied")
            let settled = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(settled)
            XCTAssertNil(fakeCodexAccount(file))
        }

        scenario("no view shows a token, refresh token or key after all of that") {
            for text in qaAllStrings(section) {
                XCTAssertFalse(text.contains("0123456789ABCDEF"))
                XCTAssertFalse(text.contains("replacement-key"))
                XCTAssertFalse(text.contains("access-1"))
            }
        }
    }
}
