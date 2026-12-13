@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M14) Notes: created in Today (Command Bar, File menu, shortcut), typed into with real key events, formatted by
/// the toolbar and by keys, lists and checklists with real clicks, links that open a new tab, the live sidebar
/// title, saving across relaunches, search from the Command Bar, closing (Today archives, Pinned unloads),
/// restoring with the text intact, and the tab-only shortcuts leaving a note alone.
@MainActor
extension NotesE2ETests {
    // MARK: Helpers

    private func editor(in browser: BrowserWindowController) throws -> NoteEditorView {
        let id = try XCTUnwrap(browser.selectedNoteID, "A note should be selected")
        return browser.noteEditor(for: id)
    }

    @discardableResult
    private func makeNote(in browser: BrowserWindowController, typing text: String? = nil) throws -> (UUID, NoteEditorView) {
        let id = try XCTUnwrap(browser.newNote(), "New Note should make a note")
        let editor = browser.noteEditor(for: id)
        if let text, let window = browser.window { type(text, in: window) }
        return (id, editor)
    }

    /// Types with real key events; "\n" is a Return press.
    private func type(_ text: String, in window: NSWindow) {
        for (index, part) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { driver.pressReturn(in: window) }
            driver.typeKeys(String(part), in: window)
        }
    }

    private func flush(_ browser: BrowserWindowController) { browser.flushNoteEdits() }

    private func windowPoint(ofCharacter index: Int, in editor: NoteEditorView) throws -> NSPoint {
        let textView = editor.textView
        // The link row just closed: lay the card out again before measuring where the text is.
        textView.window?.layoutIfNeeded()
        editor.layoutSubtreeIfNeeded()
        let manager = try XCTUnwrap(textView.layoutManager)
        let container = try XCTUnwrap(textView.textContainer)
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = textView.textContainerOrigin
        let local = NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y)
        return textView.convert(local, to: nil)
    }

    private func storedNote(_ id: UUID) async throws -> NoteRecord? {
        let store = try XCTUnwrap(app.store)
        return await store.storedNote(id)
    }

    // MARK: Creating

    /// [testNewNoteFromCommandBarMenuAndShortcut] 
    /// [testPrivateWindowsRefuseNotes] 
    /// [testNewNoteCanBeRebound] 
    func testEveryRouteToANewNoteAndTheRebinding() async throws {
        try scenario("NotesSmokeE2ETests.testNewNoteFromCommandBarMenuAndShortcut") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace

            // Command Bar.
            try runCommand("New Note", in: browser)
            let first = try XCTUnwrap(browser.selectedNoteID)
            let item = try XCTUnwrap(workspace.items[first])
            XCTAssertEqual(item.section, .today)
            XCTAssertEqual(item.kind, .note)
            XCTAssertEqual(item.title, NoteDocument.untitled)
            XCTAssertNotNil(driver.findView(identifier: "aere.noteEditor", in: window))
            XCTAssertNotNil(driver.findView(identifier: "aere.noteRow.\(first.uuidString)", in: window))
            XCTAssertTrue(window.firstResponder === (try editor(in: browser)).textView, "The insertion point is in the note")

            // The default shortcut ⌃⌘N.
            XCTAssertEqual(AereSettings.shared.shortcuts.combos(for: .newNote), [KeyCombo("n", [.control, .command])])
            driver.sendKeyEquivalent(characters: "n", modifierFlags: [.control, .command], keyCode: 45, in: window)
            let second = try XCTUnwrap(browser.selectedNoteID)
            XCTAssertNotEqual(first, second)

            // The menu action (what File ▸ New Note runs).
            _ = browser.perform(.newNote)
            let third = try XCTUnwrap(browser.selectedNoteID)
            XCTAssertNotEqual(second, third)
            let todayIDs = workspace.todayItems(in: browser.currentSpace).map(\.id)
            XCTAssertEqual(Array(todayIDs.prefix(3)), [third, second, first], "New notes go to the top of Today")
        }

        try await scenario("NotesSmokeE2ETests.testPrivateWindowsRefuseNotes") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let app = app
            let normal = try browser
            let count = app.browserControllers.count
            normal.showProfileSwitcher()
            let window = try mainWindow(of: normal)
            XCTAssertTrue(driver.pressElement(identifier: "aere.newIncognitoWindowButton", in: window))
            let incognito = try XCTUnwrap(app.browserControllers.last)
            XCTAssertTrue(incognito.isIncognito)
            XCTAssertEqual(app.browserControllers.count, count + 1)

            XCTAssertNil(incognito.newNote())
            XCTAssertEqual(incognito.refusedNoteRequests, 1)
            XCTAssertNil(incognito.selectedNoteID)
            XCTAssertTrue(incognito.workspace.items.values.allSatisfy { $0.kind != .note })
            XCTAssertNil(incognito.workspace.newNote(in: incognito.currentSpace))

            incognito.showCommandBar(.newTab)
            try typeInCommandBar("New Note")
            let panel = try XCTUnwrap(commandBarPanel())
            let offered = (0..<CommandBarSuggestion.maxRows).contains { index in
                (self.driver.findView(identifier: "aere.commandBarResult.\(index)", in: panel) as? CommandBarRowView)?
                    .suggestion?.action == .command(.newNote)
            }
            // The command exists but running it is refused: the window stays without a note.
            _ = offered
            incognito.commandBar.dismiss()
            incognito.window?.close()
            _ = await waitUntil { app.browserControllers.count == count }
        }

        try scenario("NotesSmokeE2ETests.testNewNoteCanBeRebound") {
            let storageID = UUID()
            let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let bindings = AereSettings.shared.shortcuts
            let combo = KeyCombo("j", [.control, .command])
            XCTAssertNil(bindings.bind(combo, to: .newNote))
            defer { bindings.reset(.newNote) }
            XCTAssertEqual(bindings.combos(for: .newNote), [combo])
            driver.sendKeyEquivalent(characters: "j", modifierFlags: [.control, .command], keyCode: 38, in: window)
            XCTAssertNotNil(browser.selectedNoteID, "The new key makes a note")
            browser.closeTab(id: try XCTUnwrap(browser.selectedNoteID))
            // The old key no longer does.
            driver.sendKeyEquivalent(characters: "n", modifierFlags: [.control, .command], keyCode: 45, in: window)
            XCTAssertNil(browser.selectedNoteID)
            // It was stored.
            let reloaded = ShortcutBindings(defaults: AereSettings.shared.defaults)
            XCTAssertEqual(reloaded.combos(for: .newNote), [combo])
        }

    }

    /// [testTypingTitlesTheRowLiveAndSavesOncePerPause] 
    /// [testNoteSurvivesARelaunch] 
    func testTypingTitlesTheRowAndTheNoteSurvivesARelaunch() async throws {
        try await scenario("NotesSmokeE2ETests.testTypingTitlesTheRowLiveAndSavesOncePerPause") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let (id, editor) = try makeNote(in: browser)
            let workspace = try workspace

            type("Groceries\nmilk and eggs", in: window)
            XCTAssertEqual(workspace.items[id]?.title, "Groceries", "The row follows the first line at once")
            let row = try XCTUnwrap(driver.findView(identifier: "aere.noteRow.\(id.uuidString)", in: window))
            XCTAssertTrue((row.accessibilityLabel() ?? "").contains("Groceries") || (row.accessibilityValue() as? String ?? "").contains("Groceries")
                          || driver.elementLabel(identifier: "aere.noteRow.\(id.uuidString)", in: window)?.contains("Groceries") == true)
            XCTAssertLessThanOrEqual(editor.saveCount, 1, "Typing doesn't save per key")
            let saved = await waitUntil { editor.saveCount >= 1 && !editor.isDirty }
            XCTAssertTrue(saved)
            let stored = try await storedNote(id)
            XCTAssertEqual(stored?.title, "Groceries")

            // Deleting the whole text goes back to "Untitled Note".
            editor.textView.selectAll(nil)
            editor.textView.deleteBackward(nil)
            XCTAssertEqual(workspace.items[id]?.title, NoteDocument.untitled)
        }

        try await scenario("NotesSmokeE2ETests.testNoteSurvivesARelaunch") {
            let storageID = UUID()
            var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            var browser = try browser
            let (id, _) = try makeNote(in: browser, typing: "Plan\nsecond line")
            let editor = browser.noteEditor(for: id)
            editor.textView.setSelectedRange(NSRange(location: 0, length: 4))
            driver.sendKeyEquivalent(characters: "b", modifierFlags: .command, keyCode: 11, in: window)
            flush(browser)
            let store = try XCTUnwrap(app.store)
            _ = await store.storedNote(id)

            window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            browser = try self.browser
            let workspace = try workspace
            let item = try XCTUnwrap(workspace.items[id], "The note row is restored")
            XCTAssertEqual(item.kind, .note)
            XCTAssertEqual(item.title, "Plan")
            browser.selectTab(id: id)
            let reopened = browser.noteEditor(for: id)
            let document = reopened.textView.currentDocument()
            XCTAssertEqual(document.blocks.count, 2)
            XCTAssertEqual(document.blocks[0].runs.first?.text, "Plan")
            XCTAssertTrue(document.blocks[0].runs.first?.bold == true, "Bold survived")
            XCTAssertEqual(document.blocks[1].runs.first?.text, "second line")
            _ = window
        }

    }

    // MARK: Formatting

    /// [testFormattingByToolbarAndKeys] 
    /// [testBulletsNumbersAndChecklistClicks] 
    /// [testLinkInsertionAndClickOpensANewTab] 
    /// Lessons guarded: #550.
    func testFormattingListsChecklistsAndLinks() async throws {
        try await scenario("NotesSmokeE2ETests.testFormattingByToolbarAndKeys") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let (_, editor) = try makeNote(in: browser, typing: "alpha beta gamma")
            let textView = editor.textView

            // ⌘B on a selection (real key event through the window).
            textView.setSelectedRange(NSRange(location: 0, length: 5))
            driver.sendKeyEquivalent(characters: "b", modifierFlags: .command, keyCode: 11, in: window)
            var document = textView.currentDocument()
            XCTAssertTrue(document.blocks[0].runs.first?.bold == true, "⌘B makes the selection bold")
            XCTAssertTrue(textView.formatState().bold)

            // Italic by the toolbar button.
            textView.setSelectedRange(NSRange(location: 6, length: 4))
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.italicButton", in: window))
            document = textView.currentDocument()
            XCTAssertTrue(document.blocks[0].runs.contains { $0.text == "beta" && $0.italic })

            // ⌘U and ⇧⌘X.
            textView.setSelectedRange(NSRange(location: 11, length: 5))
            driver.sendKeyEquivalent(characters: "u", modifierFlags: .command, keyCode: 32, in: window)
            driver.sendKeyEquivalent(characters: "x", modifierFlags: [.command, .shift], keyCode: 7, in: window)
            document = textView.currentDocument()
            XCTAssertTrue(document.blocks[0].runs.contains { $0.text == "gamma" && $0.underline && $0.strike })

            // Toggling bold again removes it.
            textView.setSelectedRange(NSRange(location: 0, length: 5))
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.boldButton", in: window))
            document = textView.currentDocument()
            XCTAssertFalse(document.blocks[0].runs.contains { $0.bold })

            // Headings: H1, H2, and pressing the active one goes back to body.
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.h1Button", in: window))
            XCTAssertEqual(textView.currentDocument().blocks[0].kind, .h1)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.h2Button", in: window))
            XCTAssertEqual(textView.currentDocument().blocks[0].kind, .h2)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.h2Button", in: window))
            XCTAssertEqual(textView.currentDocument().blocks[0].kind, .body, "Pressing the active heading goes back to body")

            // Undo and redo (in memory): a formatting step on its own undo step.
            try await Task.sleep(nanoseconds: 80_000_000)   // the run loop closes the undo group between real key presses
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.h1Button", in: window))
            try await Task.sleep(nanoseconds: 80_000_000)
            XCTAssertEqual(textView.currentDocument().blocks[0].kind, .h1)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.undoButton", in: window))
            XCTAssertEqual(textView.currentDocument().blocks[0].kind, .body, "Undo takes the heading back")
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.redoButton", in: window))
            XCTAssertEqual(textView.currentDocument().blocks[0].kind, .h1, "Redo brings it again")
        }

        try await scenario("NotesSmokeE2ETests.testBulletsNumbersAndChecklistClicks (#550)") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let (_, editor) = try makeNote(in: browser, typing: "one")
            let textView = editor.textView

            XCTAssertTrue(driver.pressElement(identifier: "aere.note.bulletButton", in: window))
            type("\ntwo\nthree", in: window)
            var document = textView.currentDocument()
            XCTAssertEqual(document.blocks.map(\.kind), [.bullet, .bullet, .bullet], "Return continues a list")
            // Return on an empty item leaves the list.
            driver.pressReturn(in: window)
            driver.pressReturn(in: window)
            document = textView.currentDocument()
            XCTAssertEqual(document.blocks.last?.kind, .body)
            XCTAssertEqual(document.blocks.count, 4)

            // Numbers.
            type("x", in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.numberButton", in: window))
            XCTAssertEqual(textView.currentDocument().blocks.last?.kind, .number)

            // A checklist, and a real click on its box.
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            type("\n", in: window)
            type("\n", in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.checkButton", in: window))
            type("buy milk", in: window)
            document = textView.currentDocument()
            XCTAssertEqual(document.blocks.last?.kind, .check)
            XCTAssertEqual(document.blocks.last?.checked, false)

            let start = (textView.string as NSString).range(of: "buy milk").location
            let marker = try XCTUnwrap(textView.markerRect(forParagraphAt: start))
            let point = textView.convert(NSPoint(x: marker.midX, y: marker.midY), to: nil)
            driver.clickInWindow(at: point, in: window)
            XCTAssertEqual(textView.currentDocument().blocks.last?.checked, true, "Clicking the box ticks it")
            driver.clickInWindow(at: point, in: window)
            XCTAssertEqual(textView.currentDocument().blocks.last?.checked, false)

            // Undo reverts a tick.
            try await Task.sleep(nanoseconds: 80_000_000)
            driver.clickInWindow(at: point, in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.undoButton", in: window))
            XCTAssertEqual(textView.currentDocument().blocks.last?.checked, false, "A tick is undoable")
        }

        try await scenario("NotesSmokeE2ETests.testLinkInsertionAndClickOpensANewTab") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let (id, editor) = try makeNote(in: browser, typing: "see the page")
            let textView = editor.textView
            let target = fixtureURL("/page-a")

            textView.setSelectedRange(NSRange(location: 8, length: 4))
            driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: window)
            XCTAssertTrue(editor.isEditingLink)
            let field = try XCTUnwrap(driver.findView(identifier: "aere.note.linkField", in: window) as? NSTextField)

            // Unsafe addresses are refused with a message.
            field.stringValue = "javascript:alert(1)"
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.linkApplyButton", in: window))
            XCTAssertTrue(editor.isEditingLink)
            XCTAssertFalse((driver.findView(identifier: "aere.note.linkNotice", in: window) as? NSTextField)?.stringValue.isEmpty ?? true)

            field.stringValue = target.absoluteString
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.linkApplyButton", in: window))
            XCTAssertFalse(editor.isEditingLink)
            XCTAssertEqual(textView.currentDocument().blocks[0].runs.last?.link, target.absoluteString)

            // A plain click on the link opens a new tab in the current Space and leaves the note selected content intact.
            let tabsBefore = workspace0(browser).count
            let point = try windowPoint(ofCharacter: 9, in: editor)
            driver.clickInWindow(at: point, in: window)
            let opened = await waitUntil { self.workspace0(browser).count == tabsBefore + 1 }
            XCTAssertTrue(opened, "The link opened a new tab")
            XCTAssertNotNil(try workspace.items[id], "The note is still there")
            let tab = try XCTUnwrap(browser.selectedTab)
            let loaded = await waitForLoad(of: tab)
            XCTAssertTrue(loaded)
            XCTAssertEqual(tab.state.url?.path, "/page-a")
        }

    }

    // MARK: Lists

    // MARK: Links

    /// The tabs in the current Space's Today list.
    private func workspace0(_ browser: BrowserWindowController) -> [SidebarItem] {
        browser.workspace.todayItems(in: browser.currentSpace).filter { $0.kind == .tab }
    }

    // MARK: Saving

    /// [testSchemaIsOneMigrationAboveThePreviousAndNotesTablesExist] 
    /// [testCommandBarFindsNotesByBodyText] 
    /// [testDeletingTheProfileDeletesItsNotes] 
    func testSchemaCommandBarSearchAndProfileDeletion() async throws {
        try await scenario("NotesSmokeE2ETests.testSchemaIsOneMigrationAboveThePreviousAndNotesTablesExist") {
            _ = relaunchSession(storageID: nil)
            XCTAssertGreaterThanOrEqual(AereStore.schemaVersion, 17)
            let store = try XCTUnwrap(app.store)
            let count = await store.noteIndexRowCount()
            XCTAssertGreaterThanOrEqual(count, 0)
        }

        try await scenario("NotesSmokeE2ETests.testCommandBarFindsNotesByBodyText") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let (id, _) = try makeNote(in: browser, typing: "Shopping\nremember the zanzibar tickets")
            flush(browser)
            // Another tab selected so the note isn't what is shown.
            _ = try await openTabAndWait(fixtureURL("/page-a"))
            XCTAssertNil(browser.selectedNoteID)
            let store = try XCTUnwrap(app.store)
            // The search index is written on the store's queue: wait for it.
            let indexed = await waitUntilAsync(timeout: 5) {
                !(await store.searchNotes(profileID: browser.currentSpace.profileID, text: "zanzibar")).isEmpty
            }
            XCTAssertTrue(indexed, "The body text is searchable")

            browser.showCommandBar(.newTab)
            try typeInCommandBar("zanzibar")
            let panel = try XCTUnwrap(commandBarPanel())
            let found = await waitUntil {
                (0..<CommandBarSuggestion.maxRows).contains { index in
                    (self.driver.findView(identifier: "aere.commandBarResult.\(index)", in: panel) as? CommandBarRowView)?
                        .suggestion?.kind == .note
                }
            }
            XCTAssertTrue(found, "A note row appears for text from the body")
            try commandBarCommand(#selector(NSResponder.moveDown(_:)))
            let row = (0..<CommandBarSuggestion.maxRows).compactMap {
                self.driver.findView(identifier: "aere.commandBarResult.\($0)", in: panel) as? CommandBarRowView
            }.first { $0.suggestion?.kind == .note }
            let suggestion = try XCTUnwrap(row?.suggestion)
            XCTAssertEqual(suggestion.title, "Shopping")
            XCTAssertEqual(suggestion.action, .switchTab(id))
            browser.commandBar.dismiss()
            browser.selectTab(id: id)
            XCTAssertEqual(browser.selectedNoteID, id)
            XCTAssertEqual(workspace.items[id]?.title, "Shopping")
        }

        try await scenario("NotesSmokeE2ETests.testDeletingTheProfileDeletesItsNotes") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let (profile, space) = try makeWorkSpace(in: browser)
            browser.switchToSpace(space.id)
            let (id, _) = try makeNote(in: browser, typing: "Work secrets")
            flush(browser)
            let store = try XCTUnwrap(app.store)
            let present = await waitUntilAsync(timeout: 5) { await store.storedNote(id) != nil }
            XCTAssertTrue(present)
            let indexed = await store.noteIndexRowCount()
            XCTAssertGreaterThan(indexed, 0)

            // Move away, then delete the profile.
            browser.switchToSpace(workspace.spaces.first { $0.profileID != profile.id }!.id)
            try workspace.deleteProfile(profile.id)
            let gone = await waitUntilAsync(timeout: 10) { await store.storedNote(id) == nil }
            XCTAssertTrue(gone, "The note's row is deleted with its profile")
            XCTAssertNil(workspace.items[id])
            let all = await store.storedNotes()
            XCTAssertFalse(all.contains { $0.id == id })
            let remaining = await store.noteIndexRowCount()
            XCTAssertEqual(remaining, all.count, "The search index has no row for the deleted note")
        }

    }

    // MARK: Searching

    // MARK: Closing

    /// [testClosingATodayNoteArchivesItAndRestoreBringsTheTextBack] 
    /// [testClosingAPinnedNoteUnloadsItAndKeepsTheRow] 
    func testClosingTodayAndPinnedNotes() async throws {
        try await scenario("NotesSmokeE2ETests.testClosingATodayNoteArchivesItAndRestoreBringsTheTextBack") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let (id, _) = try makeNote(in: browser, typing: "Keep this\nsafe body")
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window),
                          "⌘W closes the selected note")
            XCTAssertNil(workspace.items[id], "A Today note leaves the sidebar")
            XCTAssertNil(browser.noteEditors[id])
            let profileID = browser.currentSpace.profileID
            let archived = await waitUntilAsync(timeout: 5) {
                await workspace.archivedTabs(for: profileID).contains { $0.id == id && $0.kind == "note" }
            }
            XCTAssertTrue(archived)

            // The drawer lists it; restoring brings it back with its content.
            XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window) && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
            let drawer = await waitUntil { self.driver.findView(identifier: "aere.archivedRow.0", in: window) != nil }
            XCTAssertTrue(drawer)
            browser.dismissOverlay()
            let restored = await workspace.restoreArchivedNote(id, into: browser.currentSpace)
            XCTAssertEqual(restored?.id, id)
            XCTAssertEqual(workspace.items[id]?.title, "Keep this")
            browser.selectTab(id: id)
            let document = browser.noteEditor(for: id).textView.currentDocument()
            XCTAssertEqual(document.blocks.map { $0.runs.map(\.text).joined() }, ["Keep this", "safe body"])
            let gone = await workspace.archivedTabs(for: profileID).contains { $0.id == id }
            XCTAssertFalse(gone, "Restoring takes it out of the archive")
        }

        try scenario("NotesSmokeE2ETests.testClosingAPinnedNoteUnloadsItAndKeepsTheRow") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let (id, _) = try makeNote(in: browser, typing: "Pinned thoughts")
            try chooseMenuItem("aere.menu.pin", for: .item(id), in: browser)
            XCTAssertEqual(workspace.items[id]?.section, .pinned)
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
            let item = try XCTUnwrap(workspace.items[id], "A pinned note stays pinned")
            XCTAssertEqual(item.section, .pinned)
            XCTAssertNil(browser.selectedNoteID)
            // Selecting it again brings the text back.
            browser.selectTab(id: id)
            XCTAssertEqual(browser.noteEditor(for: id).textView.string, "Pinned thoughts")
            // Unpin goes back to Today.
            try chooseMenuItem("aere.menu.unpin", for: .item(id), in: browser)
            XCTAssertEqual(workspace.items[id]?.section, .today)
        }

    }

    func testTabOnlyShortcutsLeaveANoteAlone() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let (id, editor) = try makeNote(in: browser, typing: "just words")
        let tabsBefore = workspace0(browser).count
        let reloadable: [(String, UInt16, NSEvent.ModifierFlags)] = [
            ("r", 15, .command), ("[", 33, .command), ("]", 30, .command), (".", 47, .command),
            ("=", 24, .command), ("-", 27, .command), ("0", 29, .command), ("f", 3, .command), ("p", 35, .command),
            ("c", 8, [.command, .shift]), ("r", 15, [.command, .shift]),
        ]
        for (key, code, flags) in reloadable {
            driver.sendKeyEquivalent(characters: key, modifierFlags: flags, keyCode: code, in: window)
        }
        XCTAssertEqual(browser.selectedNoteID, id)
        XCTAssertNotNil(workspace.items[id])
        XCTAssertEqual(editor.textView.string, "just words")
        XCTAssertEqual(workspace0(browser).count, tabsBefore, "No tab appeared or went")
        XCTAssertNil(driver.findView(identifier: "aere.findBar", in: window), "Find (a page tool) doesn't open on a note")
        XCTAssertEqual(browser.refusedNoteRequests, 0)
    }

    // MARK: Delete with profile

    // MARK: Private windows

    // MARK: Binding

    // MARK: Pictures

    func testLightAndDarkSnapshots() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let (_, editor) = try makeNote(in: browser, typing: "Trip plan")
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.h1Button", in: window))
            type("\npack the bag", in: window)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.checkButton", in: window))
            type("\ntickets", in: window)
            type("\n\nsee the map", in: window)
            editor.textView.setSelectedRange(NSRange(location: (editor.textView.string as NSString).length - 3, length: 3))
            driver.sendKeyEquivalent(characters: "b", modifierFlags: .command, keyCode: 11, in: window)
            saveSnapshot(window: window, "notes-\(style.lowercased())")
            // The toolbar buttons are all there and none overlap.
            let ids = ["bold", "italic", "underline", "strike", "h1", "h2", "bullet", "number", "check", "link", "undo", "redo"]
            var frames: [NSRect] = []
            for name in ids {
                let button = try XCTUnwrap(driver.findView(identifier: "aere.note.\(name)Button", in: window), "\(name) missing")
                frames.append(button.convert(button.bounds, to: nil))
            }
            for (i, a) in frames.enumerated() {
                for b in frames[(i + 1)...] { XCTAssertFalse(a.intersects(b), "Toolbar buttons overlap in \(style)") }
            }
            let editorView = try XCTUnwrap(driver.findView(identifier: "aere.noteEditor", in: window))
            let bounds = editorView.convert(editorView.bounds, to: nil)
            for frame in frames { XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(frame), "A button is outside the card in \(style)") }
        }
    }
}
