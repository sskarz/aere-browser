@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Lesson 2333) An agent's ⌘Z / ⇧⌘Z in a rich-text editor: it undoes and redoes in the page, once, and Aere stays up.
extension AgentDriverE2ETests {
    private func openEditor(_ path: String, script: String = "") async throws -> (tab: WebKitTab, editor: AgentRef) {
        serve(path, page("Undo Editor", """
            <div contenteditable="true" aria-label="Body" id="ed" style="min-height:80px">start</div>
            <script>
            window.__keys = [];
            addEventListener('keydown', e => __keys.push((e.metaKey ? 'M+' : '') + (e.shiftKey ? 'S+' : '') + e.key));
            \(script)
            </script>
            """))
        let tab = try await openQA(path, "Undo Editor")
        return (tab, try actRef("\"Body\"", in: try await overview(tab)))
    }

    private func editorText(_ tab: WebKitTab) async throws -> String {
        try await pageString("document.getElementById('ed').textContent", in: tab)
    }

    /// Presses `key` until the editor reads `wanted` (WebKit decides how much typing one undo takes back), at most 6 times.
    private func press(_ key: String, until wanted: String, in tab: WebKitTab) async throws -> String {
        var text = try await editorText(tab)
        for _ in 0..<6 where text != wanted {
            let failure = await agentErrorOf("key \(key)") { try await self.agentDriver.key(self.id(tab), key) }
            XCTAssertNil(failure, "\(key): \(String(describing: failure))")
            text = try await editorText(tab)
        }
        return text
    }

    func testMetaZUndoesAndRedoesInARichTextEditor() async throws {
        let (tab, editor) = try await openEditor("/qa/undo")
        _ = try await agentDriver.type(id(tab), ref: editor, text: "second draft", submit: false)
        let typed = try await editorText(tab)
        XCTAssertEqual(typed, "second draft")

        // "Meta+Z", as agents write it, is undo: the capital letter isn't a Shift.
        let undone = try await press("Meta+Z", until: "start", in: tab)
        XCTAssertEqual(undone, "start")
        let keys = try await pageString("__keys.filter(k => k.startsWith('M+'))[0]", in: tab)
        XCTAssertEqual(keys, "M+z", "the page sees ⌘Z, not ⇧⌘Z")
        let redone = try await press("Meta+Shift+Z", until: "second draft", in: tab)
        XCTAssertEqual(redone, "second draft")

        // Nothing left to redo: a key like any other.
        let nothing = await agentErrorOf("nothing to redo") { try await self.agentDriver.key(self.id(tab), "Meta+Shift+Z") }
        XCTAssertNil(nothing)
        let still = try await editorText(tab)
        XCTAssertEqual(still, "second draft")
        XCTAssertFalse(AgentInputHooks.isDeliveringAgentInput, "the press ended normally")

        // The crash came from the next main-actor timer.
        let fired = expectation(description: "a main-actor timer still runs")
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { _ in MainActor.assumeIsolated { fired.fulfill() } }
        await fulfillment(of: [fired], timeout: 5)
    }

    /// An editor with its own history (ProseMirror, Lexical, …) takes ⌘Z itself: WebKit's undo must not run as well.
    func testMetaZIsNotUndoneTwiceWhenThePageHandlesIt() async throws {
        let (tab, editor) = try await openEditor("/qa/undo-own", script: """
            window.__own = 0;
            document.getElementById('ed').addEventListener('keydown', e => {
              if (e.metaKey && e.key.toLowerCase() === 'z') { e.preventDefault(); __own += 1; }
            });
            """)
        _ = try await agentDriver.type(id(tab), ref: editor, text: "kept", submit: false)
        let before = AgentInput.takenBackCount
        _ = try await agentDriver.key(id(tab), "Meta+Z")
        let handled = try await pageString("String(__own)", in: tab)
        XCTAssertEqual(handled, "1")
        // Keys come back in order: once ⌘A (unused here) has, a stray ⌘Z would have too, and been counted.
        _ = try await agentDriver.key(id(tab), "Meta+A")
        let cameBack = await waitUntil(timeout: 5) { AgentInput.takenBackCount > before }
        XCTAssertTrue(cameBack)
        XCTAssertEqual(AgentInput.takenBackCount, before + 1, "only ⌘A came back")
        let text = try await editorText(tab)
        XCTAssertEqual(text, "kept", "the page used the key, so WebKit's undo stays out of it")
    }

    /// A key the page doesn't use never gets as far as the Edit menu, which acts on whatever the user is typing in.
    func testUnusedCommandKeysStopBeforeTheEditMenu() async throws {
        let (tab, editor) = try await openEditor("/qa/undo-menu")
        _ = try await agentDriver.click(id(tab), ref: editor)
        for key in ["Meta+A", "Meta+Z", "Meta+Shift+Z"] {
            let before = AgentInput.takenBackCount
            _ = try await agentDriver.key(id(tab), key)
            let stopped = await waitUntil(timeout: 5) { AgentInput.takenBackCount == before + 1 }
            XCTAssertTrue(stopped, "\(key) was taken back once")
        }
    }

    /// Two pages edited in turn: ⌘Z in the first undoes the first, though the second was edited last.
    func testMetaZUndoesItsOwnPageNotTheLastEditedOne() async throws {
        let first = try await openEditor("/qa/undo-first")
        let second = try await openEditor("/qa/undo-second")
        // Side by side: real input needs a window, and WebKit forgets a page's undo when it leaves its window.
        try browser.selectTab(id: first.tab.id)
        XCTAssertTrue(try browser.addToSplit(second.tab.id))
        let shown = await waitUntil(timeout: 5) { first.tab.webView?.window != nil && second.tab.webView?.window != nil }
        XCTAssertTrue(shown, "both pages are on screen")
        _ = try await agentDriver.type(id(first.tab), ref: first.editor, text: "first page", submit: false)
        _ = try await agentDriver.type(id(second.tab), ref: second.editor, text: "second page", submit: false)
        let undone = try await press("Meta+Z", until: "start", in: first.tab)
        XCTAssertEqual(undone, "start")
        let other = try await editorText(second.tab)
        XCTAssertEqual(other, "second page", "another page's edit is left alone")
    }

    /// (Lesson 2355) Two fields typed one after the other, with nothing pressed in Aere in between: ⌘Z takes back the last.
    func testMetaZTakesBackOneTypedFieldAtATime() async throws {
        serve("/qa/undo-fields", page("Undo Fields", """
            <input aria-label="Name" id="n"><textarea aria-label="Notes" id="t"></textarea>
            """))
        let tab = try await openQA("/qa/undo-fields", "Undo Fields")
        let lines = try await overview(tab)
        let (name, notes) = (try actRef("\"Name\"", in: lines), try actRef("\"Notes\"", in: lines))
        let fields = "document.getElementById('n').value + '|' + document.getElementById('t').value"
        // `NSApplication.run` ends open undo steps after each event it hands on. A test host's loop only hands them on, so
        // the test ends them, and only when an event came.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            DispatchQueue.main.async { _ = (UndoManager.self as AnyObject).perform(NSSelectorFromString("_endTopLevelGroupings")) }
            return event
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        _ = try await agentDriver.type(id(tab), ref: name, text: "alpha", submit: false)
        _ = try await agentDriver.type(id(tab), ref: notes, text: "beta", submit: false)
        let typed = try await pageString(fields, in: tab)
        XCTAssertEqual(typed, "alpha|beta")

        var seen: [String] = []
        for _ in 0..<6 {
            _ = try await agentDriver.key(id(tab), "Meta+Z")
            let now = try await pageString(fields, in: tab)
            if seen.last != now { seen.append(now) }
            if now == "|" { break }
        }
        XCTAssertTrue(seen.contains("alpha|"), "Notes goes first, on its own: \(seen)")
        XCTAssertEqual(seen.last, "|", "then Name: \(seen)")
    }

    /// The user's Edit ▸ Undo with a page focused goes through the same responder chain and undoes that page.
    func testEditUndoStillUndoesAFocusedPage() async throws {
        let (tab, editor) = try await openEditor("/qa/undo-user")
        _ = try await agentDriver.type(id(tab), ref: editor, text: "typed", submit: false)
        let webView = try XCTUnwrap(tab.webView)
        let item = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "")
        XCTAssertTrue(webView.validateUserInterfaceItem(item), "Edit ▸ Undo is on")
        for _ in 0..<6 {
            guard webView.undoManager?.canUndo == true else { break }
            XCTAssertTrue(webView.tryToPerform(Selector(("undo:")), with: nil))
        }
        let undone = await waitUntilAsync { (try? await self.editorText(tab)) == "start" }
        XCTAssertTrue(undone, "the typing is undone")
        XCTAssertFalse(webView.validateUserInterfaceItem(item), "nothing left to undo")
    }
}
