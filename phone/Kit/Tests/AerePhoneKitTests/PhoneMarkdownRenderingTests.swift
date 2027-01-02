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
}
