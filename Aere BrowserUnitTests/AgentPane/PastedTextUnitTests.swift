@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-17, Sanskar's bugs) A screenshot pasted into the chat box did nothing (Edit ▸ Paste was off for a picture),
/// and a long pasted terminal output filled the box and the chat instead of folding like Claude Code's
/// `[Pasted text #1 +42 lines]`.
@MainActor
final class PastedTextUnitTests: AereUnitTestCase {
    private func lines(_ n: Int, prefix: String = "line") -> String {
        (1...n).map { "\(prefix) \($0)" }.joined(separator: "\n")
    }

    func testOnlyLongTextFolds() {
        XCTAssertFalse(AgentPastedText.folds("a short note", into: ""))
        XCTAssertFalse(AgentPastedText.folds(lines(AgentPastedText.foldLines), into: ""), "ten lines stay text")
        XCTAssertTrue(AgentPastedText.folds(lines(AgentPastedText.foldLines + 1), into: ""))
        XCTAssertTrue(AgentPastedText.folds(String(repeating: "x", count: AgentPastedText.foldCharacters + 1), into: ""),
                      "one very long line folds")
        XCTAssertFalse(AgentPastedText.folds(String(repeating: "x", count: AgentPastedText.foldCharacters), into: ""))
        // A long slash command pasted into an empty box stays a command.
        let command = "/review " + String(repeating: "x", count: 900)
        XCTAssertFalse(AgentPastedText.folds(command, into: ""))
        XCTAssertTrue(AgentPastedText.folds(command, into: "look at this: "))
        XCTAssertFalse(AgentPastedText.folds(String(repeating: " ", count: 900), into: ""), "blanks never fold")
        XCTAssertFalse(AgentPastedText.folds(String(repeating: "é", count: 500), into: ""), "500 characters is short, whatever their bytes")
    }

    func testLineCount() {
        XCTAssertEqual(AgentPastedText.lineCount(""), 0)
        XCTAssertEqual(AgentPastedText.lineCount("one"), 1)
        XCTAssertEqual(AgentPastedText.lineCount("one\ntwo\n"), 2, "a trailing newline isn't a line")
        XCTAssertEqual(AgentPastedText.lineCount("one\r\ntwo\r\nthree"), 3)
        XCTAssertEqual(AgentPastedText.lineCount("\n\none\n\nthree\n\n"), 3, "blank lines inside count, around don't")
        XCTAssertEqual(AgentPastedText.lineCount("  \n"), 1)
    }

    func testPastedTextGoesIntoTheMessageAndFilesStayFiles() throws {
        let store = AgentPaneAttachmentStore()
        addTeardownBlock { MainActor.assumeIsolated { store.removeAll() } }
        let output = lines(40, prefix: "FAIL: test")
        let pasted = try store.addPastedText(output + "\n")
        XCTAssertTrue(pasted.isPastedText)
        XCTAssertEqual(pasted.pastedLines, 40)
        XCTAssertEqual(pasted.chipTitle, "Pasted text")
        XCTAssertEqual(try store.addPastedText(output).chipTitle, "Pasted text 2", "a second paste is told apart")
        store.remove(store.pending[1].id)
        XCTAssertTrue(pasted.chipDetail.hasPrefix("40 lines"), pasted.chipDetail)
        let png = try store.add(data: Data([0x89, 0x50, 0x4E, 0x47]), name: "Pasted image.png", mimeType: "image/png")

        let both = AgentPastedText.inline("help, please investigate", files: store.takePending())
        XCTAssertEqual(both.text, "help, please investigate\n\n" + output, "typed words first, then every pasted word")
        XCTAssertEqual(both.files.map(\.id), [png.id], "the picture still goes as a file")
        XCTAssertEqual(both.typed, "help, please investigate", "(SEC-G3) what was typed is known apart from the paste")

        // Only pasted text: the paste is the message.
        try store.addPastedText(output)
        let alone = AgentPastedText.inline("", files: store.takePending())
        XCTAssertEqual(alone.text, output)
        XCTAssertEqual(alone.typed, "", "nothing was typed")
        XCTAssertTrue(alone.files.isEmpty)
    }

    func testAPasteTooBigToSendInlineGoesAsAFile() throws {
        let store = AgentPaneAttachmentStore()
        addTeardownBlock { MainActor.assumeIsolated { store.removeAll() } }
        let huge = String(repeating: "0123456789abcdef\n", count: AgentPastedText.maxInlineBytes / 16 + 10)
        let file = try store.addPastedText(huge)
        let sent = AgentPastedText.inline("see the log", files: store.takePending())
        XCTAssertEqual(sent.text, "see the log")
        XCTAssertNil(sent.typed, "nothing pasted joined the words")
        XCTAssertEqual(sent.files.map(\.id), [file.id])
    }

    func testALongMessageShowsFolded() throws {
        XCTAssertNil(AgentPastedText.folded("short"))
        XCTAssertNil(AgentPastedText.folded(lines(AgentPastedText.foldedLines + 2)), "a little over isn't worth a fold")
        let long = "help, I got an error\n\n" + lines(80)
        let fold = try XCTUnwrap(AgentPastedText.folded(long))
        XCTAssertTrue(fold.shown.hasPrefix("help, I got an error"))
        XCTAssertTrue(fold.shown.hasSuffix("\n…"), "between lines, the … stands on its own line")
        XCTAssertLessThanOrEqual(fold.shown.components(separatedBy: "\n").count, AgentPastedText.foldedLines + 1)
        XCTAssertEqual(fold.hiddenLines, 82 - AgentPastedText.foldedLines)
        XCTAssertGreaterThan(fold.hiddenLines, 60)
        // One huge line (minified JSON) is cut too.
        let oneLine = String(repeating: "word ", count: 2000)
        let cut = try XCTUnwrap(AgentPastedText.folded(oneLine))
        XCTAssertLessThanOrEqual(cut.shown.count, AgentPastedText.foldedCharacters + 1)
        XCTAssertFalse(cut.shown.hasSuffix("\n…"), "a cut line ends with …")
    }

    func testTheRowFoldsAndOpens() throws {
        let long = "help\n" + lines(60)
        let row = AgentPaneUserRow(entry: AgentPaneEntry(id: 7, kind: .user(text: long, context: nil)))
        let memory = AgentPaneExpansionMemory()
        row.memory = memory
        XCTAssertTrue(row.isFolded)
        XCTAssertFalse(row.moreButton.isHidden)
        XCTAssertEqual(row.moreButton.title, "Show 49 more lines", "61 lines, 12 shown")
        XCTAssertEqual(row.accessibilityValue() as? String, long, "VoiceOver reads the whole message")
        let folded = row.height(forWidth: 400)
        row.moreButton.performClick(nil)
        XCTAssertFalse(row.isFolded)
        XCTAssertEqual(row.moreButton.title, "Show less")
        XCTAssertTrue(memory.openMessages.contains(7), "a row made again stays open")
        XCTAssertGreaterThan(row.height(forWidth: 400), folded * 2)
        let again = AgentPaneUserRow(entry: AgentPaneEntry(id: 7, kind: .user(text: long, context: nil)))
        again.memory = memory
        XCTAssertFalse(again.isFolded)

        let short = AgentPaneUserRow(entry: AgentPaneEntry(id: 8, kind: .user(text: "hi", context: nil)))
        XCTAssertTrue(short.moreButton.isHidden)
        XCTAssertFalse(short.isFolded)
    }

    func testPasteIsOnForAPictureOrFilesAlone() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("aere.test.pasteMenu.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let field = AgentPaneComposerTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        field.isRichText = false
        field.pasteboardOverride = board
        field.onPasteFiles = { _ in true }
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let plain = NSMenuItem(title: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "V")
        board.clearContents()
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        image.unlockFocus()
        board.setData(try XCTUnwrap(image.tiffRepresentation), forType: .tiff)
        XCTAssertTrue(field.validateMenuItem(paste), "a screenshot alone on the clipboard can be pasted")
        XCTAssertTrue(field.validateMenuItem(plain))
        XCTAssertTrue(field.pasteAttaches(#selector(NSText.paste(_:))))
        field.onPasteFiles = nil
        XCTAssertFalse(field.pasteAttaches(#selector(NSText.paste(_:))), "a field that can't attach doesn't claim it")
        field.onPasteFiles = { _ in true }
        field.isEditable = false
        XCTAssertFalse(field.pasteAttaches(#selector(NSText.paste(_:))))
    }

    func testLongTextPastesAsAChipAndShortTextAsText() {
        let board = NSPasteboard(name: NSPasteboard.Name("aere.test.pasteText.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let field = AgentPaneComposerTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        field.isRichText = false
        field.pasteboardOverride = board
        var folded: [String] = []
        field.onPasteFiles = { _ in false }
        field.onPasteLongText = { folded.append($0); return true }
        board.clearContents()
        board.setString(lines(30), forType: .string)
        field.paste(nil)
        XCTAssertEqual(folded, [lines(30)])
        XCTAssertEqual(field.string, "", "the box stays short")
        board.clearContents()
        board.setString("two words", forType: .string)
        field.paste(nil)
        XCTAssertEqual(field.string, "two words")
        XCTAssertEqual(folded.count, 1)
        // A chat that can't take it (closed, full): the text pastes as text.
        field.onPasteLongText = { _ in false }
        field.string = ""
        board.clearContents()
        board.setString(lines(30), forType: .string)
        field.paste(nil)
        XCTAssertEqual(field.string, lines(30))
    }
}
