@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// Verifies Markdown block parsing and plain single-line preview stripping for memory notes,
/// handoff summaries, and quiet note lines across iPhone and shared kits.
final class PhoneMarkdownRenderingTests: XCTestCase {
    func testMemoryNoteParsesRichMarkdownBlocks() {
        let note = """
        # Open work and its order

        State: 2027-01-01. See [release notes](https://example.com/releases).

        - **Mac Beta 62 (`v1.0.0-beta.62`, build `2313`)** published on **Internal TestFlight**.
        - **Aere Agents (Rust) `0.0.1` Alpha (`~/staging/`):** PRs 39-45 merged.
        - [x] Verify **passkey** flow

        ```swift
        let build = 2313
        ```
        """

        let blocks = PhoneBlock.read(note)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[0], .heading(level: 1, "Open work and its order"))
        XCTAssertEqual(blocks[1], .paragraph("State: 2027-01-01. See [release notes](https://example.com/releases)."))
        if case .list(let items) = blocks[2] {
            XCTAssertEqual(items.count, 3)
            XCTAssertEqual(items[0].text, "**Mac Beta 62 (`v1.0.0-beta.62`, build `2313`)** published on **Internal TestFlight**.")
            XCTAssertEqual(items[2].isChecked, true)
            XCTAssertEqual(items[2].text, "Verify **passkey** flow")
        } else {
            XCTFail("Expected list block")
        }
        XCTAssertEqual(blocks[3], .code(language: "swift", "let build = 2313"))
    }

    func testPlainPreviewStripsMarkdownSyntaxCleanly() {
        XCTAssertEqual(
            PhoneText.plainPreview("- **Mac Beta 62 (`v1.0.0-beta.62`, build `2313`)** published on **Internal TestFlight**."),
            "Mac Beta 62 (v1.0.0-beta.62, build 2313) published on Internal TestFlight."
        )
        XCTAssertEqual(
            PhoneText.plainPreview("## Release flow\n\nSee [guide](https://example.com) and *notes* with `code`."),
            "Release flow See guide and notes with code."
        )
        XCTAssertEqual(
            PhoneText.plainPreview("1. First **step**\n2. Second ~~old~~ step"),
            "First step Second old step"
        )
        XCTAssertEqual(PhoneText.plainPreview("- > Nested quote"), "Nested quote")
        XCTAssertEqual(PhoneText.plainPreview(""), "")
        XCTAssertEqual(PhoneText.plainPreview("   \n\t  "), "")
        XCTAssertEqual(PhoneText.plainPreview("Write examples in C# at -18 °C"), "Write examples in C# at -18 °C")
        XCTAssertEqual(PhoneText.plainPreview("**a\u{202E}b**"), "a\u{27E8}U+202E\u{27E9}b")
    }

    func testCoordinatorRelayPreviewStripsMarkdown() {
        let handoff = CoordinatorRelay.Handoff(
            id: 1,
            direction: .incoming,
            label: "t1",
            title: "Memory notes",
            detail: "- **Mac Beta 62** (`v1.0.0`) ready — see [PR 581](https://example.com/581)"
        )
        let group = CoordinatorRelay.ThreadGroup(
            id: "grp:t1",
            threadID: nil,
            label: "t1",
            title: "Memory notes",
            count: 1,
            latest: handoff,
            status: .done,
            handoffs: [handoff]
        )
        XCTAssertEqual(group.previewText, "Mac Beta 62 (v1.0.0) ready — see PR 581")
    }

    func testPhoneNoteLineStripsMarkdownInOneLineSummaries() {
        let entry = RemoteEntry(id: 1, kind: "user", text: "**PR 581** (`9ce8fc45`) is [ready](https://example.com)")
        var fromThread = entry
        fromThread.from = "thread t3"
        let rows = PhoneChatRow.rows([fromThread], inCoordinator: true, isWhole: true) { _ in nil }
        guard case .note(let line, _)? = rows.first?.kind else { return XCTFail("Expected note row") }
        XCTAssertEqual(line.spoken, "t3: PR 581 (9ce8fc45) is ready")
    }

    func testStripMarkdownAndFirstPlainLinePreserveFencedCodeLiterally() {
        let diff = """
        ```diff
        + added line
        - removed line
        ```
        """
        XCTAssertEqual(AgentMessageReply.stripMarkdown(diff), "+ added line - removed line")
        XCTAssertEqual(PhoneText.plainPreview(diff), "+ added line - removed line")
        XCTAssertEqual(AgentMessageReply.firstPlainLine(diff), "+ added line")

        let shell = """
        ```sh
        # shell comment
        echo "**literal**"
        ```
        """
        XCTAssertEqual(AgentMessageReply.stripMarkdown(shell), "# shell comment echo \"**literal**\"")
        XCTAssertEqual(AgentMessageReply.firstPlainLine(shell), "# shell comment")

        let nested = """
        ````markdown
        ```diff
        + keep inner fence
        ```
        ````
        """
        XCTAssertEqual(AgentMessageReply.stripMarkdown(nested), "```diff + keep inner fence ```")

        XCTAssertEqual(AgentMessageReply.firstPlainLine("```swift\nlet build = 2321\n```"), "let build = 2321")
        XCTAssertEqual(AgentMessageReply.firstPlainLine("```swift\n```"), "")
        XCTAssertEqual(AgentMessageReply.firstPlainLine("```swift\n```\n**After** fence"), "After fence")

        // iPhone list rows normalize unsaved drafts once (keeping fenced lines literal) and do not double-strip host lines.
        let hostDiffLine = AgentMessageReply.firstPlainLine(diff)
        let hostShellLine = AgentMessageReply.firstPlainLine(shell)
        XCTAssertEqual(PhoneText.noteRowPreview(hostDiffLine), "+ added line")
        XCTAssertEqual(PhoneText.noteRowPreview(hostShellLine), "# shell comment")
        XCTAssertEqual(PhoneText.firstPlainPreview(diff), "+ added line")
        XCTAssertEqual(PhoneText.firstPlainPreview(shell), "# shell comment")
        XCTAssertEqual(PhoneText.noteRowPreview("+ a\u{202E}b"), "+ a\u{27E8}U+202E\u{27E9}b")
    }

    func testPhoneNoteSessionCommitsNewNoteOnDoneExactlyOnceAcrossBackgroundAndBack() {
        let owner = UUID()
        let empty = PhoneNoteDraft(owner: owner)
        var session = PhoneNoteSession(start: empty)
        XCTAssertTrue(session.canEdit)

        // Done on an empty new note submits nothing and leaves editing open.
        XCTAssertEqual(session.finishEditing(draft: empty), .none)
        XCTAssertTrue(session.canEdit)

        // Typing content and tapping Done commits the new note immediately, then backgrounding and Back do not re-submit.
        var written = empty
        written.name = "Release notes"
        written.text = "- **Beta 63** (`2321`)"
        XCTAssertEqual(session.finishEditing(draft: written), .save(written))
        XCTAssertFalse(session.canEdit, "submitted new note waits for its remote file name before re-editing")
        XCTAssertEqual(session.background(draft: written, conflictMine: nil), .none)
        XCTAssertEqual(session.disappear(draft: written, conflictMine: nil), .none)

        // Backgrounding before Done keeps the draft locally, then Done commits once and Back does not duplicate.
        var backgrounded = PhoneNoteSession(start: empty)
        XCTAssertEqual(backgrounded.background(draft: written, conflictMine: nil), .keepLocally(written))
        XCTAssertEqual(backgrounded.finishEditing(draft: written), .save(written))
        XCTAssertEqual(backgrounded.background(draft: written, conflictMine: nil), .none)
        XCTAssertEqual(backgrounded.disappear(draft: written, conflictMine: nil), .none)

        // A recovered KeptNote (file == nil, non-empty start) commits once on Done even without further edits.
        var recovered = PhoneNoteSession(start: written)
        XCTAssertEqual(recovered.finishEditing(draft: written), .save(written))
        XCTAssertEqual(recovered.disappear(draft: written, conflictMine: nil), .none)

        // A failed existing note retries once on Done and does not re-submit on Back.
        var failed = PhoneNoteDraft(owner: owner, file: "notes.md", name: "Notes", text: "Retry me")
        failed.problem = "The connection dropped."
        var failedSession = PhoneNoteSession(start: failed)
        XCTAssertEqual(failedSession.finishEditing(draft: failed), .save(failed))
        XCTAssertEqual(failedSession.disappear(draft: failed, conflictMine: nil), .none)

        // An existing note saves on Done, skips duplicate save on background/Back, and still allows later edits.
        let existingStart = PhoneNoteDraft(owner: owner, file: "units.md", name: "Units")
        var existingSession = PhoneNoteSession(start: existingStart)
        var loaded = existingStart
        loaded.text = "Metric"
        loaded.was = "Metric"
        existingSession.markLoaded(loaded)
        var edited1 = loaded
        edited1.text = "**Metric** only"
        XCTAssertEqual(existingSession.finishEditing(draft: edited1), .save(edited1))
        XCTAssertTrue(existingSession.canEdit)
        XCTAssertEqual(existingSession.background(draft: edited1, conflictMine: nil), .none)
        var edited2 = edited1
        edited2.text = "**Metric** and `SI`"
        XCTAssertEqual(existingSession.finishEditing(draft: edited2), .save(edited2))
        XCTAssertEqual(existingSession.disappear(draft: edited2, conflictMine: nil), .none)

        // A conflict note never auto-saves on Done and holds on Back until resolved.
        var conflict = PhoneNoteDraft(owner: owner, file: "units.md", name: "Units", text: "Mine")
        conflict.problem = RemoteNoteChange.changedMeanwhile
        var conflictSession = PhoneNoteSession(start: conflict)
        XCTAssertEqual(conflictSession.finishEditing(draft: conflict), .none)
        XCTAssertEqual(conflictSession.disappear(draft: conflict, conflictMine: nil), .holdConflict(conflict))
    }
}
