@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import XCTest

/// (M14) Notes under hostile input: pasted HTML / RTF / text from pages and apps (nothing loads, nothing stays that
/// the model has no place for), a damaged stored note, a big note, an upgrade from the schema before Notes, the menu
/// state, and what the Command Bar and the archive do with notes.
@MainActor
extension NotesE2ETests {
    private var app: AereAppController { AereAppController.shared }

    private func privateBoard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("\(AereBuildIdentity.current.testNamePrefix).test-note.\(UUID().uuidString)"))
        board.clearContents()
        addTeardownBlock { board.releaseGlobally() }
        return board
    }

    // MARK: Hostile paste

    /// [testHostileHTMLPasteLoadsNothingAndKeepsOnlySafeText] 
    /// [testRTFWithAttachmentAndOddCharactersIsReducedToText] 
    /// [testPastingAPictureOrFileDoesNothingAndAHugePasteIsCapped] 
    func testPastedHTMLRTFPicturesAndHugeTextAreReducedToSafeText() async throws {
        try await scenario("AdversarialNotesE2ETests.testHostileHTMLPasteLoadsNothingAndKeepsOnlySafeText") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            let textView = editor.textView
            let base = fixtureURL("/").absoluteString
            let board = privateBoard()
            textView.pasteboardOverride = board
            let html = """
                <html><head><style>@import url(\(base)hostile-style.css); body{background:url(\(base)hostile-bg.png)}</style>
                <link rel="stylesheet" href="\(base)hostile-link.css"><script src="\(base)hostile-script.js"></script></head>
                <body onload="fetch('\(base)hostile-onload')">
                <h1 style="color:red;font-family:Comic Sans MS">Big title</h1>
                <p>Text with <img src="\(base)hostile-img.png"> picture and <b style="background:url(\(base)hostile-inline.png)">bold</b>
                and <a href="javascript:alert(1)">bad link</a> and <a href="\(base)page-a">good link</a>
                and <a href="file:///etc/passwd">file link</a> and <a href="data:text/html,hi">data link</a>.</p>
                <iframe src="\(base)hostile-frame.html"></iframe><object data="\(base)hostile-object"></object>
                <video src="\(base)hostile-video.mp4" poster="\(base)hostile-poster.png"></video>
                <ul><li>one</li><li>two <u>under</u></li></ul>
                <svg onload="fetch('\(base)hostile-svg')"><image href="\(base)hostile-svgimg.png"/></svg>
                </body></html>
                """
            board.setString(html, forType: .html)
            board.setString("plain fallback", forType: .string)
            textView.paste(nil)

            let document = textView.currentDocument()
            let text = document.plainText
            XCTAssertTrue(text.contains("Big title"))
            XCTAssertTrue(text.contains("good link"))
            XCTAssertTrue(text.contains("bad link"), "The words stay, the link goes")
            XCTAssertFalse(text.contains("alert"), "No script text")
            XCTAssertFalse(text.contains("@import"), "No style text")
            XCTAssertFalse(text.contains("hostile"), "No addresses leak in as text")
            XCTAssertEqual(document.blocks.first?.kind, .h1)
            XCTAssertTrue(document.blocks.contains { $0.kind == .bullet })
            let links = document.blocks.flatMap(\.runs).compactMap(\.link)
            XCTAssertEqual(links, ["\(base)page-a"], "Only the http link survives (found: \(links))")

            // Nothing but text attributes in the storage: no attachments, colours from outside, backgrounds.
            let storage = try XCTUnwrap(textView.textStorage)
            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length), options: []) { attrs, _, _ in
                XCTAssertNil(attrs[.attachment])
                XCTAssertNil(attrs[.backgroundColor])
                XCTAssertNotNil(attrs[.noteKind])
                if let color = attrs[.foregroundColor] as? NSColor {
                    func rgb(_ c: NSColor) -> [CGFloat] {
                        var out: [CGFloat] = []
                        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                            let s = c.usingColorSpace(.sRGB) ?? c
                            out = [s.redComponent, s.greenComponent, s.blueComponent]
                        }
                        return out
                    }
                    XCTAssertTrue(rgb(color) == rgb(NoteStyle.ink) || rgb(color) == rgb(NoteStyle.faded), "Colours come from the theme only")
                }
            }
            // Wait a moment for anything that would load, then count.
            try await Task.sleep(nanoseconds: 1_200_000_000)
            let paths = ["/hostile-style.css", "/hostile-bg.png", "/hostile-link.css", "/hostile-script.js", "/hostile-onload",
                         "/hostile-img.png", "/hostile-inline.png", "/hostile-frame.html", "/hostile-object", "/hostile-video.mp4",
                         "/hostile-poster.png", "/hostile-svg", "/hostile-svgimg.png"]
            for path in paths {
                XCTAssertEqual(fixtureServer.requestCount(matchingPath: path), 0, "\(path) must never be requested")
            }
            // Saved and reloaded: still nothing.
            browser.flushNoteEdits()
            let loaded = NoteText.attributed(document)
            XCTAssertEqual(loaded.string, storage.string)
        }

        try await scenario("AdversarialNotesE2ETests.testRTFWithAttachmentAndOddCharactersIsReducedToText") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            let textView = browser.noteEditor(for: id).textView
            let board = privateBoard()
            textView.pasteboardOverride = board

            let rich = NSMutableAttributedString(string: "Colourful ", attributes: [.foregroundColor: NSColor.red,
                                                                                      .backgroundColor: NSColor.yellow,
                                                                                      .font: NSFont(name: "Courier", size: 40) as Any])
            let attachment = NSTextAttachment()
            attachment.image = NSImage(size: NSSize(width: 20, height: 20))
            rich.append(NSAttributedString(attachment: attachment))
            rich.append(NSAttributedString(string: " end \u{202E}rtl\u{0007}\u{0000}done"))
            let data = try rich.data(from: NSRange(location: 0, length: rich.length),
                                     documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            board.setData(data, forType: .rtf)
            textView.paste(nil)
            let storage = try XCTUnwrap(textView.textStorage)
            XCTAssertTrue(storage.string.contains("Colourful"))
            XCTAssertFalse(storage.string.unicodeScalars.contains { $0.value == 0x202E || $0.value == 7 || $0.value == 0 || $0.value == 0xFFFC },
                           "No bidi override, control or attachment character")
            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length), options: []) { attrs, _, _ in
                XCTAssertNil(attrs[.attachment])
                XCTAssertNil(attrs[.backgroundColor])
                if let font = attrs[.font] as? NSFont { XCTAssertLessThan(font.pointSize, 30, "No size from outside") }
            }
        }

        try await scenario("AdversarialNotesE2ETests.testPastingAPictureOrFileDoesNothingAndAHugePasteIsCapped") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            let textView = browser.noteEditor(for: id).textView
            let board = privateBoard()
            textView.pasteboardOverride = board

            let png = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
                .representation(using: .png, properties: [:]))
            board.setData(png, forType: .png)
            board.setString("file:///etc/hosts", forType: .fileURL)
            textView.paste(nil)
            XCTAssertEqual(textView.string, "", "A picture or a file reference adds nothing")

            board.clearContents()
            board.setString(String(repeating: "x", count: 1_500_000), forType: .string)
            textView.paste(nil)
            XCTAssertLessThanOrEqual((textView.string as NSString).length, NoteTextView.maxCharacters)
            // Still alive: typing works.
            textView.selectAll(nil)
            textView.deleteBackward(nil)
            textView.insertText("ok", replacementRange: textView.selectedRange())
            XCTAssertEqual(textView.string, "ok")
        }

    }

    // MARK: Damaged and big notes

    /// [testADamagedStoredNoteOpensEmptyWithANoticeAndKeepsItsBytes] 
    /// [testABigNoteOpensAndTypesWithoutStalls] 
    /// Lessons guarded: #552.
    func testADamagedNoteAndABigNote() async throws {
        try await scenario("AdversarialNotesE2ETests.testADamagedStoredNoteOpensEmptyWithANoticeAndKeepsItsBytes (#552)") {
            let storageID = UUID()
            _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            var browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            browser.flushNoteEdits()
            let store = try XCTUnwrap(app.store)
            let profileID = browser.currentSpace.profileID
            let garbage = Data("{not json at all \u{1F4A5}".utf8)
            store.saveNote(NoteRecord(id: id, profileID: profileID, title: "Broken", body: garbage, plainText: "Broken",
                                      createdAt: Date(), updatedAt: Date()))
            _ = await store.storedNote(id)   // the store's queue is serial: the write is done once this answers

            _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            browser = try self.browser
            let reopened = try self.workspace
            _ = workspace
            XCTAssertNotNil(reopened.items[id])
            browser.selectTab(id: id)
            let editor = browser.noteEditor(for: id)
            XCTAssertEqual(editor.textView.string, "")
            XCTAssertNotNil(editor.unreadableNotice.message, "The note says it couldn't be read")
            let window = try mainWindow(of: browser)
            XCTAssertNotNil(driver.findView(identifier: "aere.noteUnreadableNotice", in: window))
            let stored = try await XCTUnwrap(app.store).storedNote(id)
            XCTAssertEqual(stored?.body, garbage, "The damaged bytes stay until the first edit")
            // The first edit replaces them.
            editor.focusText()
            driver.typeKeys("fresh", in: window)
            browser.flushNoteEdits()
            let replaced = await waitUntilAsync(timeout: 5) { await self.app.store?.storedNote(id)?.body != garbage }
            XCTAssertTrue(replaced)
        }

        try await scenario("AdversarialNotesE2ETests.testABigNoteOpensAndTypesWithoutStalls") {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let note = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
            var blocks: [NoteDocument.Block] = []
            var bytes = 0
            var index = 0
            while bytes < 200 * 1024 {
                let line = "Line \(index) of a long note with some words to wrap around the card and a bit more text after it."
                blocks.append(.init(kind: index % 40 == 0 ? .h2 : index % 7 == 0 ? .bullet : .body, checked: false,
                                    runs: [.init(text: line, bold: index % 5 == 0)]))
                bytes += line.utf8.count
                index += 1
            }
            workspace.updateNote(note.id, document: NoteDocument(blocks: blocks))

            let openStart = CACurrentMediaTime()
            browser.selectTab(id: note.id)
            let editor = browser.noteEditor(for: note.id)
            window.layoutIfNeeded()
            editor.layoutSubtreeIfNeeded()
            let openSeconds = CACurrentMediaTime() - openStart
            XCTAssertGreaterThan((editor.textView.string as NSString).length, 190_000)

            editor.focusText()
            editor.textView.setSelectedRange(NSRange(location: (editor.textView.string as NSString).length / 2, length: 0))
            var worst = 0.0
            var total = 0.0
            let typed = "typing in the middle of a big note"
            for character in typed {
                let start = CACurrentMediaTime()
                driver.typeKeys(String(character), in: window)
                let took = CACurrentMediaTime() - start
                worst = max(worst, took)
                total += took
            }
            // The first line stays the title; the middle edit changes nothing there.
            XCTAssertEqual(workspace.items[note.id]?.title, "Line 0 of a long note with some words to wrap around the card and a bit more text after it.".prefix(NoteDocument.maxTitleLength).description)
            let flushStart = CACurrentMediaTime()
            browser.flushNoteEdits()
            let flushSeconds = CACurrentMediaTime() - flushStart
            print(String(format: "NOTES-METRIC big note %d KB: open %.0f ms, key avg %.1f ms worst %.1f ms, flush %.0f ms",
                         bytes / 1024, openSeconds * 1000, total / Double(typed.count) * 1000, worst * 1000, flushSeconds * 1000))
            XCTAssertLessThan(openSeconds, 2.0, "Opening a 200 KB note")
            XCTAssertLessThan(worst, 0.5, "A key press in a 200 KB note")
            XCTAssertLessThan(flushSeconds, 0.5, "Collecting the text to save")
            let saved = await waitUntilAsync(timeout: 10) { (await self.app.store?.storedNotes().first { $0.id == note.id }?.plainText.contains("typing in the middle")) == true }
            XCTAssertTrue(saved, "The big note was saved")
        }

    }

    // MARK: Upgrade

    /// Lessons guarded: #551.
    func testUpgradeFromTheSchemaBeforeNotesKeepsEverything() async throws {
        let storageID = UUID()
        let root = URL(fileURLWithPath: "/tmp/aere-uitest-\(storageID.uuidString)", isDirectory: true)
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let workspace = try workspace
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let tabID = tab.id
        let easel = workspace.newEasel(in: browser.currentSpace)
        let pinned = try XCTUnwrap(workspace.items[tabID])
        workspace.pin(pinned.id)
        try await Task.sleep(nanoseconds: 400_000_000)
        let spaces = workspace.spaces.count
        teardownSession(removeStorage: false)

        // Put the file back the way the schema before Notes left it.
        let file = root.appendingPathComponent("aere.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        let script = """
            PRAGMA foreign_keys = OFF;
            DROP TABLE IF EXISTS notes_fts;
            DROP TABLE IF EXISTS notes;
            CREATE TABLE sidebar_items_old (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                space_id TEXT REFERENCES spaces(id) ON DELETE CASCADE,
                section TEXT NOT NULL CHECK (section IN ('favorite', 'pinned', 'today')),
                kind TEXT NOT NULL CHECK (kind IN ('tab', 'folder', 'easel')),
                parent_id TEXT REFERENCES sidebar_items_old(id) ON DELETE CASCADE,
                sort_order INTEGER NOT NULL DEFAULT 0,
                url TEXT,
                title TEXT NOT NULL DEFAULT '',
                interaction_state BLOB,
                is_expanded INTEGER NOT NULL DEFAULT 1,
                last_active_at REAL NOT NULL,
                created_at REAL NOT NULL
            );
            INSERT INTO sidebar_items_old SELECT id, profile_id, space_id, section, kind, parent_id, sort_order, url, title,
                interaction_state, is_expanded, last_active_at, created_at FROM sidebar_items WHERE kind != 'note';
            DROP TABLE sidebar_items;
            ALTER TABLE sidebar_items_old RENAME TO sidebar_items;
            CREATE INDEX sidebar_items_space ON sidebar_items(space_id, section, parent_id, sort_order);
            CREATE INDEX sidebar_items_profile ON sidebar_items(profile_id, section);
            PRAGMA user_version = 16;
            """
        var message: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, script, nil, nil, &message)
        XCTAssertEqual(status, SQLITE_OK, message.map { String(cString: $0) } ?? "")
        sqlite3_close(db)

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        let upgraded = try self.workspace
        XCTAssertNil(app.storeIssue, "The old file opens without a store problem")
        XCTAssertEqual(upgraded.spaces.count, spaces)
        XCTAssertEqual(upgraded.items[tabID]?.section, .pinned)
        XCTAssertEqual(upgraded.items[easel.id]?.kind, .easel)
        // Notes work on the migrated file, and survive another launch.
        let id = try XCTUnwrap(browser.newNote())
        driver.typeKeys("after upgrade", in: try mainWindow(of: browser))
        browser.flushNoteEdits()
        let stored = await waitUntilAsync(timeout: 5) { await self.app.store?.storedNote(id)?.title == "after upgrade" }
        XCTAssertTrue(stored)
        var version: Int32 = 0
        var check: OpaquePointer?
        teardownSession(removeStorage: false)
        XCTAssertEqual(sqlite3_open_v2(file.path, &check, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        var statement: OpaquePointer?
        sqlite3_prepare_v2(check, "PRAGMA user_version", -1, &statement, nil)
        if sqlite3_step(statement) == SQLITE_ROW { version = sqlite3_column_int(statement, 0) }
        sqlite3_finalize(statement)
        sqlite3_close(check)
        XCTAssertEqual(Int(version), AereStore.schemaVersion)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Menu state

    /// [testPageMenuItemsFollowTheSelection] 
    /// [testPageCommandsAreQuietNoOpsOnANote] 
    func testPageMenuItemsAndCommandsAreQuietOnANote() async throws {
        try await scenario("AdversarialNotesE2ETests.testPageMenuItemsFollowTheSelection") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let model = NotesMenuModel.shared
            _ = try await openTabAndWait(fixtureURL("/page-a"))
            browser.updateNotesMenu()
            XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
            try runCommand("New Note", in: browser)
            XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled, "Page items are disabled while a note is in front")
            XCTAssertFalse(model.isIncognito)
            browser.selectTab(id: try XCTUnwrap(browser.workspace.todayItems(in: browser.currentSpace).first { $0.kind == .tab }).id)
            XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled, "...and back when a tab is selected")
        }

        try await scenario("AdversarialNotesE2ETests.testPageCommandsAreQuietNoOpsOnANote") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            let before = workspace.items.count
            for command in AppCommand.selectedPageCommands { browser.run(command) }
            XCTAssertEqual(browser.selectedNoteID, id)
            XCTAssertEqual(workspace.items.count, before)
            XCTAssertTrue(driver.findView(identifier: "aere.pageNotice", in: try mainWindow(of: browser))?.isHidden ?? true, "A quiet no-op, no notice")
        }

    }

    // MARK: Command Bar and tab commands

    func testCommandBarKeepsNewNoteSearchableByWholeWordOnly() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        browser.showCommandBar(.newTab)
        try typeInCommandBar("new note")
        let panel = try XCTUnwrap(commandBarPanel())
        let first = try XCTUnwrap(driver.findView(identifier: "aere.commandBarResult.0", in: panel) as? CommandBarRowView)
        XCTAssertEqual(first.suggestion?.action, .command(.newNote))
        browser.commandBar.dismiss()
        // "New Easel" still answers to "easel".
        browser.showCommandBar(.newTab)
        try typeInCommandBar("easel")
        let easel = try XCTUnwrap(driver.findView(identifier: "aere.commandBarResult.0", in: try XCTUnwrap(commandBarPanel())) as? CommandBarRowView)
        XCTAssertEqual(easel.suggestion?.action, .command(.newEasel))
        browser.commandBar.dismiss()
    }
}
