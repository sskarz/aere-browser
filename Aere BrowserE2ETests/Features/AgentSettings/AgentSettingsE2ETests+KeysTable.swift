import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Agents redesign, PR 1) Settings ▸ AI Agents ▸ "Your own keys" through its real controls: the "+ Add a service" menu,
/// the add card, the ⋯ menu of each row. Every check goes to `AgentServiceCheckFixture` on the local fixture server
/// (never a real service); the store is the session's in-memory one.
extension AgentSettingsE2ETests {
    private struct KeysHarness {
        var window: NSWindow
        var section: AgentKeysSectionView
        var target: AgentCredentials.Target
    }

    /// The section alone in a tall window, Agents on, with the check fixture installed.
    private func openKeysSection(ollamaRunning: Bool = true, dark: Bool = false) throws -> (KeysHarness, AgentServiceCheckFixture) {
        AgentCredentials.shared.resetForTests()
        let checks = AgentServiceCheckFixture(server: fixtureServer)
        checks.install(ollamaRunning: ollamaRunning)
        let target = try XCTUnwrap(AgentCredentials.shared.target(), "the test session's window has a profile")
        let width = AereSettingsTabsView.pageWidth - 2 * AgentsLayout.inset
        let section = AgentKeysSectionView()
        section.setAgentsOn(true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let container = KeysContainer(section: section)
        container.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        window.contentView = container
        window.orderBack(nil)
        container.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.contentView = nil
            AgentKeysSectionView.confirmSeconds = 6
            AgentCredentials.shared.resetForTests()
        }
        return (KeysHarness(window: window, section: section, target: target), checks)
    }

    private func keysValue(_ id: String, _ window: NSWindow) -> String? {
        driver.findView(identifier: "aere.settings.agents.keys.\(id)", in: window)?.accessibilityValue() as? String
    }

    private func keysText(_ id: String, _ window: NSWindow) -> String? {
        (driver.findView(identifier: "aere.settings.agents.keys.\(id)", in: window) as? NSTextField)?.stringValue
    }

    private func keysShown(_ id: String, _ window: NSWindow) -> Bool {
        guard let view = driver.findView(identifier: "aere.settings.agents.keys.\(id)", in: window) else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    /// Types into the card's field (the one it shows) as a person does.
    private func keysType(_ text: String, _ window: NSWindow) throws -> NSTextField {
        let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.keys.field", in: window) as? NSTextField)
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        return field
    }

    /// Presses "Check and add" and waits until the card closed or said why it didn't.
    @discardableResult
    private func keysSubmit(_ window: NSWindow) async -> Bool {
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardAdd", in: window))
        return await waitUntil(timeout: 10) {
            !self.keysShown("card", window) || !(self.keysText("cardProblem", window) ?? "").isEmpty
        }
    }

    private func keysMenu(_ window: NSWindow) -> [String] { pickerItems("aere.settings.agents.keys.add", in: window) }

    /// Every string a screen reader, a tooltip or a snapshot could get from `view`.
    private func keysExposed(_ view: NSView) -> [String] {
        var strings: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, !(field is NSSecureTextField) { strings.append(field.stringValue) }
            if let button = view as? NSButton { strings.append(button.title) }
            strings += [view.accessibilityLabel(), view.accessibilityHelp(), view.toolTip, view.accessibilityIdentifier(),
                        view.accessibilityPlaceholderValue()].compactMap { $0 }
            if let value = view.accessibilityValue() as? String { strings.append(value) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return strings
    }

    // MARK: The story

    /// Add, check, refuse, change, check again and remove, the way a person does it: only what was added has a row, a
    /// refused key is never saved (the card says why), keys are masked and never exposed.
    func testKeysTableAddCheckRefuseAndRemove() async throws {
        let (harness, checks) = try openKeysSection()
        let window = harness.window
        let credentials = AgentCredentials.shared
        let loaded = await waitUntil(timeout: 5) { self.keysShown("empty", window) }
        XCTAssertTrue(loaded)

        try await scenario("empty: one line, no columns, and the menu offers each service plus Ollama found on this Mac") {
            XCTAssertEqual(keysText("empty", window), "Nothing added yet. OpenCode also finds Ollama and LM Studio on this Mac by itself.")
            XCTAssertFalse(keysShown("column.service", window))
            XCTAssertTrue(try XCTUnwrap(keysText("note", window)).contains("Keys stay in your Mac's Keychain"))
            let found = await waitUntil(timeout: 5) { self.keysMenu(window).contains("aere.settings.agents.keys.add.ollama") }
            XCTAssertTrue(found, "\(keysMenu(window))")
            XCTAssertEqual(keysMenu(window), ["openrouter", "anthropic", "openai", "gemini", "ollama", "other"]
                .map { "aere.settings.agents.keys.add.\($0)" }, "LM Studio isn't running, so it isn't offered")
        }

        try await scenario("a key of the wrong shape is explained at once, without asking the service") {
            try choose("aere.settings.agents.keys.add.anthropic", inPicker: "aere.settings.agents.keys.add", in: window)
            XCTAssertTrue(keysShown("card", window))
            XCTAssertEqual(keysText("cardTitle", window), "Add Anthropic")
            XCTAssertTrue(driver.findView(identifier: "aere.settings.agents.keys.field", in: window) is NSSecureTextField)
            let asked = checks.serviceRequests.count
            _ = try keysType("abc", window)
            await keysSubmit(window)
            XCTAssertEqual(keysText("cardProblem", window), "That is too short to be a key.")
            XCTAssertEqual(checks.serviceRequests.count, asked)
        }

        try await scenario("a refused key is not saved, and the card says why") {
            _ = try keysType(AgentServiceCheckFixture.badAnthropicKey, window)
            XCTAssertEqual(keysText("cardProblem", window), "", "typing clears the old problem")
            await keysSubmit(window)
            let problem = try XCTUnwrap(keysText("cardProblem", window))
            XCTAssertTrue(problem.contains("refused this key"), problem)
            XCTAssertFalse(problem.contains("fixture-bad"), "the key is never echoed")
            XCTAssertTrue(keysShown("card", window), "the card stays open to try again")
            XCTAssertEqual(checks.requests.last, "/checks/anthropic/v1/models")
            let stored = await credentials.accounts(profileID: harness.target.id)
            XCTAssertTrue(stored.isEmpty)
            saveSnapshot(window: window, "agents-redesign-pr1-keys-refused-light")
        }

        try await scenario("a working key is saved, masked and checked; the field is cleared; nothing exposes it") {
            let field = try keysType(AgentServiceCheckFixture.anthropicKey, window)
            await keysSubmit(window)
            XCTAssertFalse(keysShown("card", window))
            XCTAssertEqual(field.stringValue, "", "the field is cleared once the card closes")
            let row = await waitUntil(timeout: 5) { self.keysShown("row.anthropic", window) }
            XCTAssertTrue(row)
            XCTAssertEqual(keysText("service.anthropic", window), "Anthropic")
            XCTAssertEqual(keysText("value.anthropic", window), "sk-ant-…6789")
            XCTAssertEqual(keysText("usedBy.anthropic", window), "OpenCode")
            XCTAssertEqual(keysValue("status.anthropic", window), "works")
            XCTAssertEqual(keysText("status.anthropic", window), "✓ Works")
            XCTAssertTrue(keysShown("column.status", window))
            XCTAssertFalse(keysShown("empty", window))
            let saved = await credentials.store.credential(provider: .anthropic, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.secret, AgentServiceCheckFixture.anthropicKey)
            XCTAssertEqual(saved?.metadata["check"], "works")
            for text in keysExposed(harness.section) { XCTAssertFalse(text.contains("fixture-good"), "a view exposes the key: \(text)") }
            XCTAssertFalse(keysMenu(window).contains("aere.settings.agents.keys.add.anthropic"), "one key per service")
        }

        try await scenario("Change key with a refused key keeps the old one") {
            try choose("aere.settings.agents.keys.change.anthropic", inPicker: "aere.settings.agents.keys.menu.anthropic", in: window)
            XCTAssertEqual(keysText("cardTitle", window), "Change your Anthropic key")
            _ = try keysType(AgentServiceCheckFixture.badAnthropicKey, window)
            await keysSubmit(window)
            XCTAssertTrue(try XCTUnwrap(keysText("cardProblem", window)).contains("refused"))
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardCancel", in: window))
            XCTAssertFalse(keysShown("card", window))
            let kept = await credentials.store.credential(provider: .anthropic, account: "default", profileID: harness.target.id)
            XCTAssertEqual(kept?.secret, AgentServiceCheckFixture.anthropicKey)
        }

        try await scenario("Check again asks the service again") {
            let asked = checks.requests.filter { $0 == "/checks/anthropic/v1/models" }.count
            try choose("aere.settings.agents.keys.recheck.anthropic", inPicker: "aere.settings.agents.keys.menu.anthropic", in: window)
            let again = await waitUntil(timeout: 5) {
                checks.requests.filter { $0 == "/checks/anthropic/v1/models" }.count == asked + 1
                    && self.keysValue("status.anthropic", window) == "works"
            }
            XCTAssertTrue(again)
        }

        try await scenario("Gemini's refusal (400 API_KEY_INVALID) reads as refused; a good one works") {
            try choose("aere.settings.agents.keys.add.gemini", inPicker: "aere.settings.agents.keys.add", in: window)
            _ = try keysType("AIzaFixtureWrongGemini0123456789", window)
            await keysSubmit(window)
            XCTAssertTrue(try XCTUnwrap(keysText("cardProblem", window)).contains("refused"))
            _ = try keysType(AgentServiceCheckFixture.geminiKey, window)
            await keysSubmit(window)
            let row = await waitUntil(timeout: 5) { self.keysValue("status.gemini", window) == "works" }
            XCTAssertTrue(row)
            XCTAssertEqual(keysText("value.gemini", window), "…6789")
        }

        try await scenario("Ollama found on this Mac: its address is filled in and its models are counted") {
            try choose("aere.settings.agents.keys.add.ollama", inPicker: "aere.settings.agents.keys.add", in: window)
            XCTAssertEqual(keysText("cardTitle", window), "Add Ollama")
            let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.keys.field", in: window) as? NSTextField)
            XCTAssertFalse(field is NSSecureTextField, "an address isn't a secret")
            XCTAssertEqual(field.stringValue, checks.ollamaAddress)
            await keysSubmit(window)
            let row = await waitUntil(timeout: 5) { self.keysValue("status.local", window) == "models:3" }
            XCTAssertTrue(row, keysValue("status.local", window) ?? "nil")
            XCTAssertEqual(keysText("status.local", window), "✓ 3 models found")
            XCTAssertEqual(keysText("service.local", window), "Ollama")
            XCTAssertEqual(keysText("value.local", window), checks.ollamaAddress)
            let saved = await credentials.store.credential(provider: .localModel, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.metadata["baseURL"], checks.ollamaAddress)
            XCTAssertEqual(saved?.secret, "")
            let menu = keysMenu(window)
            XCTAssertFalse(menu.contains("aere.settings.agents.keys.add.ollama") || menu.contains("aere.settings.agents.keys.add.other"),
                           "one address in all")
            saveSnapshot(window: window, "agents-redesign-pr1-keys-rows-light")
        }

        try await scenario("an address where nothing answers isn't saved; the old one stays") {
            try choose("aere.settings.agents.keys.change.local", inPicker: "aere.settings.agents.keys.menu.local", in: window)
            XCTAssertEqual(keysText("cardTitle", window), "Change the address")
            _ = try keysType(AgentServiceCheckFixture.deadAddress, window)
            await keysSubmit(window)
            XCTAssertEqual(keysText("cardProblem", window), "Nothing answers at that address yet. Start the server, then try again.")
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardCancel", in: window))
            let saved = await credentials.store.credential(provider: .localModel, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.metadata["baseURL"], checks.ollamaAddress)
        }

        try await scenario("an address that stops answering shows Not running when the table loads again") {
            checks.ollamaModels = ["one"]
            harness.section.reload()
            let one = await waitUntil(timeout: 5) { self.keysText("status.local", window) == "✓ 1 model found" }
            XCTAssertTrue(one, "addresses are asked again on each load")
            // The server stopped since it was added (saved as it was, without a check, the way an older Aere left it).
            let stopped = AgentCredential(secret: "", metadata: ["baseURL": AgentServiceCheckFixture.deadAddress, "label": "ollama",
                                                                 "check": "models:3"])
            _ = await credentials.store.save(stopped, provider: .localModel, account: "default", profileID: harness.target.id)
            harness.section.reload()
            let down = await waitUntil(timeout: 8) { self.keysValue("status.local", window) == "notRunning" }
            XCTAssertTrue(down, keysValue("status.local", window) ?? "nil")
            XCTAssertEqual(keysText("status.local", window), "Not running")
        }

        try await scenario("Remove asks first; Keep takes it back; Remove removes only that row") {
            try choose("aere.settings.agents.keys.remove.anthropic", inPicker: "aere.settings.agents.keys.menu.anthropic", in: window)
            XCTAssertTrue(keysShown("confirmRemove.anthropic", window))
            XCTAssertEqual(keysText("status.anthropic", window), "Remove it?")
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.keepRemove.anthropic", in: window))
            XCTAssertFalse(keysShown("confirmRemove.anthropic", window))
            XCTAssertEqual(keysText("status.anthropic", window), "✓ Works")
            try choose("aere.settings.agents.keys.remove.anthropic", inPicker: "aere.settings.agents.keys.menu.anthropic", in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.confirmRemove.anthropic", in: window))
            let gone = await waitUntil(timeout: 5) { !self.keysShown("row.anthropic", window) }
            XCTAssertTrue(gone)
            let left = await credentials.keyRows(profileID: harness.target.id)
            XCTAssertEqual(Set(left.map(\.service)), [.gemini, .local])
            XCTAssertTrue(keysMenu(window).contains("aere.settings.agents.keys.add.anthropic"), "it can be added again")
        }

        try await scenario("a pending Remove wears off by itself") {
            AgentKeysSectionView.confirmSeconds = 0.3
            try choose("aere.settings.agents.keys.remove.gemini", inPicker: "aere.settings.agents.keys.menu.gemini", in: window)
            XCTAssertTrue(keysShown("confirmRemove.gemini", window))
            let off = await waitUntil(timeout: 3) { !self.keysShown("confirmRemove.gemini", window) }
            XCTAssertTrue(off)
            let kept = await credentials.keyRows(profileID: harness.target.id)
            XCTAssertTrue(kept.contains { $0.service == .gemini })
        }

        try await scenario("deleting the profile removes its rows") {
            credentials.profileWasDeleted(harness.target.id)
            let gone = await waitUntil(timeout: 5) {
                harness.section.reload()
                return self.keysShown("empty", window)
            }
            XCTAssertTrue(gone)
        }
    }

    /// OpenRouter connects in the browser; the key it mints is checked before it is kept, and its row says "Connected".
    func testKeysTableConnectsOpenRouterAndChecksTheMintedKey() async throws {
        let oauth = AgentOAuthFixture(server: fixtureServer)
        oauth.install()
        let (harness, checks) = try openKeysSection(ollamaRunning: false)
        let window = harness.window
        let credentials = AgentCredentials.shared
        credentials.openRouterConfig = oauth.openRouterConfig
        credentials.openURL = { url in
            let session = URLSession(configuration: .ephemeral)
            Task.detached { _ = try? await session.data(from: url) }
        }
        _ = await waitUntil(timeout: 5) { self.keysShown("empty", window) }
        XCTAssertFalse(keysMenu(window).contains("aere.settings.agents.keys.add.ollama"), "Ollama isn't running: not offered")
        try choose("aere.settings.agents.keys.add.openrouter", inPicker: "aere.settings.agents.keys.add", in: window)
        XCTAssertEqual(keysText("cardTitle", window), "Connect OpenRouter")
        XCTAssertFalse(keysShown("field", window), "nothing to paste")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardAdd", in: window))
        let row = await waitUntil(timeout: 15) { self.keysValue("status.openrouter", window) == "works" }
        XCTAssertTrue(row, "\(keysText("cardProblem", window) ?? "") \(keysValue("status.openrouter", window) ?? "nil")")
        XCTAssertEqual(keysText("value.openrouter", window), "Connected")
        XCTAssertTrue(checks.requests.contains("/checks/openrouter/api/v1/key"), "the minted key was checked")
        let saved = await credentials.store.credential(provider: .openrouter, account: "default", profileID: harness.target.id)
        XCTAssertEqual(saved?.secret, AgentOAuthFixture.openRouterKey)
        for text in keysExposed(harness.section) { XCTAssertFalse(text.contains("fixture-key-0123456789"), text) }
    }

    /// Hostile and rapid input: wrong shapes of every kind are explained and never saved or echoed; a padded paste is
    /// trimmed; Return adds and Esc cancels; hostile addresses are refused; ten presses make one row.
    func testKeysTableUnderHostileAndRapidInput() async throws {
        let (harness, checks) = try openKeysSection(dark: true)
        let window = harness.window
        let credentials = AgentCredentials.shared
        _ = await waitUntil(timeout: 5) { self.keysShown("empty", window) }

        try await scenario("wrong key shapes are explained, never saved, never echoed back") {
            try choose("aere.settings.agents.keys.add.anthropic", inPicker: "aere.settings.agents.keys.add", in: window)
            let secretish = "sk-ant-SHOULDNOTECHO"
            let cases: [(String, String)] = [
                ("", "empty"), ("   \n\t ", "whitespace"), (String(repeating: "k", count: 100_000), "100k characters"),
                ("sk-ant-0123456789\nabcdef0123", "newline inside"), ("sk-ant-0123456789\u{200B}abcdef", "zero width space"),
                ("sk-ant-0123456789é-abcdef", "non-ASCII"), ("sk-ant-0123456789\0abcdef", "NUL"), ("sk-ant-short", "too short"),
                ("sk-OPENAI-0123456789abcdef", "wrong prefix"), (secretish + " " + secretish, "two keys pasted"),
                ("😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀", "emoji"),
            ]
            for (text, name) in cases {
                _ = try keysType(text, window)
                await keysSubmit(window)
                let problem = keysText("cardProblem", window) ?? ""
                XCTAssertFalse(problem.isEmpty, name)
                XCTAssertFalse(problem.contains("SHOULDNOTECHO"), name)
            }
            XCTAssertTrue(checks.serviceRequests.isEmpty, "no wrong shape reaches the service")
            let stored = await credentials.accounts(profileID: harness.target.id)
            XCTAssertTrue(stored.isEmpty)
            saveSnapshot(window: window, "agents-redesign-pr1-keys-problem-dark")
        }

        try await scenario("Esc cancels and clears the field") {
            let field = try keysType(AgentServiceCheckFixture.anthropicKey, window)
            XCTAssertTrue(field.delegate?.control?(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))) ?? false)
            XCTAssertFalse(keysShown("card", window))
            XCTAssertEqual(field.stringValue, "")
        }

        try await scenario("a padded paste is trimmed; Return adds it") {
            try choose("aere.settings.agents.keys.add.openai", inPicker: "aere.settings.agents.keys.add", in: window)
            let field = try keysType("  \(AgentServiceCheckFixture.openAIKey)\n", window)
            XCTAssertTrue(field.delegate?.control?(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))) ?? false)
            let row = await waitUntil(timeout: 5) { self.keysValue("status.openai", window) == "works" }
            XCTAssertTrue(row)
            let saved = await credentials.store.credential(provider: .openai, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.secret, AgentServiceCheckFixture.openAIKey)
            XCTAssertEqual(keysText("value.openai", window), "sk-…6789")
        }

        try await scenario("ten presses while a slow check runs make one check and one row") {
            checks.delay = 0.6
            defer { checks.delay = 0 }
            try choose("aere.settings.agents.keys.change.openai", inPicker: "aere.settings.agents.keys.menu.openai", in: window)
            _ = try keysType(AgentServiceCheckFixture.openAIKey, window)
            let before = checks.serviceRequests.count
            for _ in 0..<10 { driver.pressElement(identifier: "aere.settings.agents.keys.cardAdd", in: window) }
            XCTAssertEqual(keysValue("cardStatus", window), "checking")
            let closed = await waitUntil(timeout: 8) { !self.keysShown("card", window) }
            XCTAssertTrue(closed)
            XCTAssertEqual(checks.serviceRequests.count, before + 1)
            let rows = await credentials.keyRows(profileID: harness.target.id)
            XCTAssertEqual(rows.map(\.service), [.openai])
        }

        try await scenario("hostile addresses are refused before anything is asked") {
            try choose("aere.settings.agents.keys.add.other", inPicker: "aere.settings.agents.keys.add", in: window)
            XCTAssertEqual(keysText("cardTitle", window), "Add an OpenAI-style address")
            let asked = checks.serviceRequests.count
            for raw in ["file:///etc/passwd", "javascript:alert(1)", "ftp://127.0.0.1", "http://user:pw@127.0.0.1:11434",
                        "http://127.0.0.1:11434?token=1", "http://127.0.0.1:99999", "", "http://" + String(repeating: "a", count: 600)] {
                _ = try keysType(raw, window)
                await keysSubmit(window)
                XCTAssertTrue((keysText("cardProblem", window) ?? "").contains("http://"), raw)
            }
            XCTAssertEqual(checks.serviceRequests.count, asked)
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardCancel", in: window))
        }

        scenario("no view shows a key after all of that") {
            for text in keysExposed(harness.section) {
                XCTAssertFalse(text.contains("fixture-good"), text)
                XCTAssertFalse(text.contains("SHOULDNOTECHO"), text)
            }
        }
    }

    /// While Agents are off the table reads nothing and offers nothing.
    func testKeysTableDoesNothingWhileAgentsAreOff() async throws {
        let (harness, checks) = try openKeysSection()
        let window = harness.window
        let added = await AgentCredentials.shared.addKey(AgentServiceCheckFixture.openAIKey, service: .openai, profileID: harness.target.id)
        XCTAssertNil(added)
        // Let the first load finish (it looks for Ollama too), then turn Agents off.
        let looked = await waitUntil(timeout: 5) { self.keysMenu(window).contains("aere.settings.agents.keys.add.ollama") }
        XCTAssertTrue(looked)
        harness.section.setAgentsOn(false)
        harness.section.reload()
        XCTAssertTrue(keysMenu(window).isEmpty, "no menu while off")
        XCTAssertFalse((driver.findView(identifier: "aere.settings.agents.keys.add", in: window) as? NSButton)?.isEnabled ?? true)
        let asked = checks.requests.count
        await pause(0.4)
        XCTAssertEqual(checks.requests.count, asked, "nothing is asked while Agents are off")
    }

    // MARK: Review fixes (PR 91)

    /// A check that couldn't tell (403: a limited key; 503: busy) offers "Save anyway"; a refused key never does. A later
    /// good answer replaces a stale "Key was refused". Closing the card while it checks saves nothing.
    func testKeysTableSaveAnywayStaleChecksAndCancel() async throws {
        let (harness, checks) = try openKeysSection(ollamaRunning: false)
        let window = harness.window
        let credentials = AgentCredentials.shared
        _ = await waitUntil(timeout: 5) { self.keysShown("empty", window) }

        try await scenario("403: the key may be limited; Save anyway keeps it and its row says Couldn't check") {
            checks.forcedStatus = 403
            try choose("aere.settings.agents.keys.add.openai", inPicker: "aere.settings.agents.keys.add", in: window)
            _ = try keysType(AgentServiceCheckFixture.openAIKey, window)
            await keysSubmit(window)
            let problem = try XCTUnwrap(keysText("cardProblem", window))
            XCTAssertTrue(problem.contains("save it anyway"), problem)
            XCTAssertTrue(keysShown("cardSaveAnyway", window))
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardSaveAnyway", in: window))
            let row = await waitUntil(timeout: 5) { self.keysShown("row.openai", window) }
            XCTAssertTrue(row)
            XCTAssertEqual(keysValue("status.openai", window), "problem")
            XCTAssertEqual(keysText("status.openai", window), "Couldn't check")
            checks.forcedStatus = nil
        }

        try await scenario("401 is refused: no Save anyway") {
            try choose("aere.settings.agents.keys.add.anthropic", inPicker: "aere.settings.agents.keys.add", in: window)
            _ = try keysType(AgentServiceCheckFixture.badAnthropicKey, window)
            await keysSubmit(window)
            XCTAssertTrue(try XCTUnwrap(keysText("cardProblem", window)).contains("refused"))
            XCTAssertFalse(keysShown("cardSaveAnyway", window), "a refused key can't be saved anyway")
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardCancel", in: window))
        }

        try await scenario("a stale 'Key was refused' gives way to the next good answer") {
            checks.forcedStatus = 401
            try choose("aere.settings.agents.keys.recheck.openai", inPicker: "aere.settings.agents.keys.menu.openai", in: window)
            let refused = await waitUntil(timeout: 5) { self.keysValue("status.openai", window) == "refused" }
            XCTAssertTrue(refused, keysValue("status.openai", window) ?? "nil")
            XCTAssertEqual(keysText("status.openai", window), "Key was refused")
            checks.forcedStatus = nil
            try choose("aere.settings.agents.keys.change.openai", inPicker: "aere.settings.agents.keys.menu.openai", in: window)
            _ = try keysType(AgentServiceCheckFixture.openAIKey, window)
            await keysSubmit(window)
            let works = await waitUntil(timeout: 5) { self.keysValue("status.openai", window) == "works" }
            XCTAssertTrue(works, keysValue("status.openai", window) ?? "nil")
        }

        try await scenario("closing the card while it checks saves nothing") {
            checks.delay = 1.0
            try choose("aere.settings.agents.keys.add.anthropic", inPicker: "aere.settings.agents.keys.add", in: window)
            _ = try keysType(AgentServiceCheckFixture.anthropicKey, window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardAdd", in: window))
            XCTAssertEqual(keysValue("cardStatus", window), "checking")
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.keys.cardCancel", in: window))
            await pause(1.8)
            checks.delay = 0
            let saved = await credentials.store.credential(provider: .anthropic, account: "default", profileID: harness.target.id)
            XCTAssertNil(saved, "a key whose card was closed is not saved")
            XCTAssertFalse(keysShown("row.anthropic", window))
        }

        try await scenario("the minted OpenRouter key is kept when the check couldn't finish") {
            let oauth = AgentOAuthFixture(server: fixtureServer)
            oauth.install()
            credentials.openRouterConfig = oauth.openRouterConfig
            credentials.openURL = { url in
                let session = URLSession(configuration: .ephemeral)
                Task.detached { _ = try? await session.data(from: url) }
            }
            checks.forcedStatus = 503
            let problem = await credentials.connect(AgentKeyService.openrouter.option, profileID: harness.target.id)
            checks.forcedStatus = nil
            XCTAssertNil(problem, "kept, not dropped while still live on OpenRouter")
            let saved = await credentials.store.credential(provider: .openrouter, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.secret, AgentOAuthFixture.openRouterKey)
            XCTAssertEqual(saved?.metadata["check"], "problem")
        }
    }

    /// Rows, checks and a Remove of one profile never land in another's table.
    func testKeysTableKeepsProfilesApart() async throws {
        let (harness, checks) = try openKeysSection(ollamaRunning: false)
        let window = harness.window
        let credentials = AgentCredentials.shared
        _ = await waitUntil(timeout: 5) { self.keysShown("empty", window) }
        let added = await credentials.addKey(AgentServiceCheckFixture.anthropicKey, service: .anthropic, profileID: harness.target.id)
        XCTAssertNil(added)
        harness.section.reload()
        _ = await waitUntil(timeout: 5) { self.keysShown("row.anthropic", window) }

        // A slow "Check again" of the first profile, then the window switches to another profile.
        checks.forcedStatus = 401
        checks.delay = 1.0
        try choose("aere.settings.agents.keys.recheck.anthropic", inPicker: "aere.settings.agents.keys.menu.anthropic", in: window)
        let other = AgentCredentials.Target(id: UUID(), name: "Work")
        credentials.targetOverride = other
        harness.section.reload()
        await pause(1.8)
        checks.delay = 0
        checks.forcedStatus = nil
        XCTAssertFalse(keysShown("row.anthropic", window), "the first profile's row doesn't come back")
        XCTAssertTrue(keysShown("empty", window), "the other profile has nothing added")
        XCTAssertEqual(harness.section.keyRows?.isEmpty, true)

        // Back to the first profile: its stored row shows; the refused answer it saved is its own.
        credentials.targetOverride = harness.target
        harness.section.reload()
        let back = await waitUntil(timeout: 5) { self.keysShown("row.anthropic", window) }
        XCTAssertTrue(back)
        let stored = await credentials.accounts(profileID: other.id)
        XCTAssertTrue(stored.isEmpty, "nothing was written for the other profile")
    }

    /// An OpenAI-style address may carry a key: sent only over https or to this Mac, kept in the store, given to
    /// OpenCode in its own variable; an address saved without one gives OpenCode exactly what it got before.
    func testKeysTableOtherAddressWithAKey() async throws {
        let (harness, checks) = try openKeysSection(ollamaRunning: false)
        let window = harness.window
        let credentials = AgentCredentials.shared
        _ = await waitUntil(timeout: 5) { self.keysShown("empty", window) }

        try await scenario("without its key, the server's 401 is explained") {
            try choose("aere.settings.agents.keys.add.other", inPicker: "aere.settings.agents.keys.add", in: window)
            XCTAssertTrue(keysShown("addressKey", window), "Other offers an optional key")
            _ = try keysType(checks.keyedServerAddress, window)
            await keysSubmit(window)
            XCTAssertTrue(try XCTUnwrap(keysText("cardProblem", window)).contains("wants a key"))
            XCTAssertEqual(checks.serverAuthorizations.last, "")
        }

        try await scenario("with it, the address is saved; the key is stored, never shown") {
            let keyField = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.keys.addressKey", in: window) as? NSSecureTextField)
            keyField.stringValue = AgentServiceCheckFixture.serverKey
            await keysSubmit(window)
            let row = await waitUntil(timeout: 5) { self.keysValue("status.local", window) == "models:2" }
            XCTAssertTrue(row, "\(keysText("cardProblem", window) ?? "") \(keysValue("status.local", window) ?? "nil")")
            XCTAssertEqual(checks.serverAuthorizations.last, "Bearer \(AgentServiceCheckFixture.serverKey)")
            let saved = await credentials.store.credential(provider: .localModel, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.secret, AgentServiceCheckFixture.serverKey)
            XCTAssertEqual(saved?.metadata["hasKey"], "1")
            for text in keysExposed(harness.section) { XCTAssertFalse(text.contains("fixture-server-key"), text) }
            // A load doesn't read the key (that may ask to confirm): the keyed address isn't asked again by itself.
            let asked = checks.serverAuthorizations.count
            harness.section.reload()
            await pause(0.5)
            XCTAssertEqual(checks.serverAuthorizations.count, asked)
        }

        try await scenario("OpenCode gets the address and its key in its own variable") {
            credentials.targetOverride = harness.target
            let added = await AgentPaneLauncher.openCodeAdditions(inherited: [:], profileID: harness.target.id)
            XCTAssertEqual(added[AgentOpenCodeEnvironment.localKeyVariable], AgentServiceCheckFixture.serverKey)
            let config = try XCTUnwrap(added[AgentOpenCodeEnvironment.inlineConfigVariable])
            XCTAssertTrue(config.contains("\"env\":[\"\(AgentOpenCodeEnvironment.localKeyVariable)\"]"), config)
            XCTAssertFalse(config.contains(AgentServiceCheckFixture.serverKey), "the key is never in the config itself")
            // Without a key (every address saved before this change): exactly what OpenCode got before.
            let url = try XCTUnwrap(URL(string: "http://192.0.2.10:8000"))
            XCTAssertEqual(AgentOpenCodeEnvironment.additions(inherited: [:], keys: [:], localModel: url),
                           [AgentOpenCodeEnvironment.inlineConfigVariable: "{\"providers\":{\"ollama\":{\"settings\":{\"baseURL\":\"http://192.0.2.10:8000/v1\"}}}}"])
        }

        try await scenario("(nightly review) Change address with the key left empty keeps the saved key") {
            try choose("aere.settings.agents.keys.change.local", inPicker: "aere.settings.agents.keys.menu.local", in: window)
            let keyField = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.keys.addressKey", in: window) as? NSSecureTextField)
            XCTAssertEqual(keyField.stringValue, "")
            XCTAssertEqual(keyField.placeholderString, "Saved key kept (type to replace)")
            await keysSubmit(window)
            let kept = await waitUntil(timeout: 5) { !self.keysShown("card", window) }
            XCTAssertTrue(kept, keysText("cardProblem", window) ?? "")
            XCTAssertEqual(checks.serverAuthorizations.last, "Bearer \(AgentServiceCheckFixture.serverKey)", "the saved key was sent")
            let saved = await credentials.store.credential(provider: .localModel, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.secret, AgentServiceCheckFixture.serverKey)
            XCTAssertEqual(saved?.metadata["hasKey"], "1")
            XCTAssertEqual(saved?.metadata["hint"], String(AgentServiceCheckFixture.serverKey.suffix(4)))
        }

        try await scenario("(nightly security review) a very short key is refused; a short key's hint is never stored") {
            let outcome = await credentials.addAddressOutcome(checks.keyedServerAddress, label: "other", profileID: harness.target.id,
                                                              key: "sk-1234")
            guard case .notSaved(let text) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertTrue(text.contains("too short"), text)
            XCTAssertEqual(AgentAccountCatalog.hint(forKey: "sk-1234"), "")
            XCTAssertEqual(AgentAccountCatalog.hint(forKey: "abcdefghijklmno"), "", "15 characters: no hint")
            XCTAssertEqual(AgentAccountCatalog.hint(forKey: String(repeating: "a", count: 20) + "wxyz"), "wxyz")
            let saved = await credentials.store.credential(provider: .localModel, account: "default", profileID: harness.target.id)
            XCTAssertEqual(saved?.secret, AgentServiceCheckFixture.serverKey, "the refused key replaced nothing")
        }

        try await scenario("a key is never sent in the clear to another machine") {
            let outcome = await credentials.addAddressOutcome("http://192.0.2.10:8000", label: "other", profileID: harness.target.id,
                                                              key: "some-key-0123456789")
            guard case .notSaved(let text) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertTrue(text.contains("https"), text)
            XCTAssertTrue(AgentServiceCheck.maySendKey(to: URL(string: "https://llm.example.com/v1")!))
            XCTAssertTrue(AgentServiceCheck.maySendKey(to: URL(string: "http://localhost:8000")!))
            XCTAssertFalse(AgentServiceCheck.maySendKey(to: URL(string: "http://10.0.0.5:8000")!))
        }
    }

    /// Under tests with no fixture, nothing on this Mac is asked (a real Ollama on the build Mac changes no test).
    func testKeysChecksAskNothingOnThisMacWithoutAFixture() async throws {
        AgentCredentials.shared.resetForTests()
        let credentials = AgentCredentials.shared
        let address = await credentials.check(address: URL(string: AgentLocalServer.ollama.address)!)
        XCTAssertEqual(address, .notRunning)
        let found = await credentials.runningLocalServers()
        XCTAssertEqual(found, [])
        let key = await credentials.check(key: AgentServiceCheckFixture.anthropicKey, for: .anthropic)
        if case .problem = key {} else { XCTFail("\(key)") }
    }
}

/// A flipped container that lays the keys section out at its own height (the page does the same).
@MainActor
private final class KeysContainer: NSView {
    let section: AgentKeysSectionView

    init(section: AgentKeysSectionView) {
        self.section = section
        super.init(frame: .zero)
        section.onNeedsRelayout = { [weak self] in self?.needsLayout = true }
        addSubview(section)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        section.frame = NSRect(x: 0, y: 12, width: bounds.width, height: section.height(forWidth: bounds.width))
    }
}
