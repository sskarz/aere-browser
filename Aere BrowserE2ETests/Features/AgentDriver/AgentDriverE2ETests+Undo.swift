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
        _ = try await agentDriver.key(id(tab), "Meta+Z")
        let handled = try await pageString("String(__own)", in: tab)
        XCTAssertEqual(handled, "1")
        try await Task.sleep(for: .milliseconds(200))  // an absence: a stray undo would have landed by now
        let text = try await editorText(tab)
        XCTAssertEqual(text, "kept", "the page used the key, so WebKit's undo stays out of it")
    }
}
