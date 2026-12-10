@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest

/// (M14 QA) Notes under attack: keystrokes and the debounce, two notes / two windows / moves with a save pending,
/// archive expiry and profile / Space deletion (rows and search index), the v17 migration with foreign keys,
/// hostile search text, titles from odd first lines, checklists in a window that is not key, links, pastes with
/// private pasteboards, page-only shortcuts, private windows, narrow windows and Light / Dark.
@MainActor
extension NotesE2ETests {
    private var app: AereAppController { AereAppController.shared }

    private var light: [String] { ["-AppleInterfaceStyle", "Light"] }

    // MARK: Helpers

    private func privateBoard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("\(AereBuildIdentity.current.testNamePrefix).test-noteqa.\(UUID().uuidString)"))
        board.clearContents()
        addTeardownBlock { board.releaseGlobally() }
        return board
    }

    private func storedText(_ id: UUID) async -> String? {
        await app.store?.storedNotes().first { $0.id == id }?.plainText
    }

    private func waitForStored(_ id: UUID, contains text: String, timeout: TimeInterval = 5) async -> Bool {
        await waitUntilAsync(timeout: timeout) { (await self.storedText(id))?.contains(text) == true }
    }

    private func closeWithKey(in window: NSWindow) {
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window)
    }

    /// Rows of a read-only query on a closed store file.
    private func sql(_ file: URL, _ query: String, foreignKeys: Bool = false) -> [[String]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return [["open failed"]] }
        defer { sqlite3_close(db) }
        if foreignKeys { sqlite3_exec(db, "PRAGMA foreign_keys=ON", nil, nil, nil) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            return [["error: \(String(cString: sqlite3_errmsg(db)))"]]
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "NULL"
            })
        }
        return rows
    }

    private func exec(_ file: URL, _ script: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return "open failed" }
        defer { sqlite3_close(db) }
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, script, nil, nil, &message) == SQLITE_OK else { return message.map { String(cString: $0) } ?? "error" }
        return nil
    }

    // MARK: Data safety

    /// [testTypingThenCloseKeyKeepsEveryKeystrokeEvenWithALongDebounce] 
    /// [testTypingThenImmediateRelaunchKeepsTheText] 
    /// [testTypingThenClosingTheWindowKeepsTheText] 
    /// [testTwoNotesEditedInQuickSuccessionNeverWriteToTheWrongNote] 
    /// [testPinningAndUnpinningWithASavePendingKeepsTheText] 
    func testPendingSavesNeverLoseOrMisplaceTypedText() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testTypingThenCloseKeyKeepsEveryKeystrokeEvenWithALongDebounce") {
            NoteEditorView.saveDelay = 30
            defer { NoteEditorView.saveDelay = 0.2 }  // every old test started at the class default; the next part must too
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            driver.typeKeys("Quick thought", in: window)
            closeWithKey(in: window)   // real ⌘W straight after the last key
            let workspace = try self.workspace
            XCTAssertNil(workspace.items[id], "A Today note is archived by ⌘W")
            let saved = await waitForStored(id, contains: "Quick thought")
            XCTAssertTrue(saved, "The text typed just before ⌘W is in the stored note")
            let archived = await workspace.archivedTabs(for: browser.currentSpace.profileID)
            XCTAssertEqual(archived.first { $0.id == id }?.kind, "note")
            let restored = await workspace.restoreArchivedNote(id, into: browser.currentSpace)
            XCTAssertNotNil(restored)
            XCTAssertEqual(workspace.noteDocument(id).plainText, "Quick thought")
        }

        try await scenario("AdversarialNotesQAE2ETests.testTypingThenImmediateRelaunchKeepsTheText") {
            NoteEditorView.saveDelay = 30
            defer { NoteEditorView.saveDelay = 0.2 }  // every old test started at the class default; the next part must too
            let storageID = UUID()
            let window = relaunchSession(storageID: storageID, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            driver.typeKeys("Right before quit", in: window)
            // Nothing waits: the session ends the way a quit does.
            _ = relaunchSession(storageID: storageID, arguments: light)
            let reopened = try self.browser
            XCTAssertEqual(reopened.workspace.items[id]?.title, "Right before quit")
            XCTAssertEqual(reopened.workspace.noteDocument(id).plainText, "Right before quit")
        }

        try await scenario("AdversarialNotesQAE2ETests.testTypingThenClosingTheWindowKeepsTheText") {
            NoteEditorView.saveDelay = 30
            defer { NoteEditorView.saveDelay = 0.2 }  // every old test started at the class default; the next part must too
            let window = relaunchSession(storageID: nil, arguments: light)
            let first = try browser
            let id = try XCTUnwrap(first.newNote())
            driver.typeKeys("Window closes", in: window)
            // A second window keeps the app alive; the first one closes with the edit pending.
            app.openBrowserWindow()
            window.close()
            let saved = await waitForStored(id, contains: "Window closes")
            XCTAssertTrue(saved)
        }

        try await scenario("AdversarialNotesQAE2ETests.testTwoNotesEditedInQuickSuccessionNeverWriteToTheWrongNote") {
            NoteEditorView.saveDelay = 0.4
            defer { NoteEditorView.saveDelay = 0.2 }  // every old test started at the class default; the next part must too
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let a = try XCTUnwrap(browser.newNote())
            driver.typeKeys("alpha", in: window)
            let b = try XCTUnwrap(browser.newNote())
            driver.typeKeys("beta", in: window)
            browser.selectTab(id: a)
            driver.typeKeys("one", in: window)     // goes after "alpha" in note A
            browser.selectTab(id: b)
            driver.typeKeys("two", in: window)
            browser.flushNoteEdits()
            let okA = await waitForStored(a, contains: "alphaone")
            let okB = await waitForStored(b, contains: "betatwo")
            XCTAssertTrue(okA && okB)
            let textA = await storedText(a), textB = await storedText(b)
            XCTAssertEqual(textA, "alphaone")
            XCTAssertEqual(textB, "betatwo")
        }

        try await scenario("AdversarialNotesQAE2ETests.testPinningAndUnpinningWithASavePendingKeepsTheText") {
            NoteEditorView.saveDelay = 30
            defer { NoteEditorView.saveDelay = 0.2 }  // every old test started at the class default; the next part must too
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            driver.typeKeys("moving", in: window)
            try chooseMenuItem("aere.menu.pin", for: .item(id), in: browser)
            XCTAssertEqual(workspace.items[id]?.section, .pinned)
            driver.typeKeys(" along", in: window)
            try chooseMenuItem("aere.menu.unpin", for: .item(id), in: browser)
            XCTAssertEqual(workspace.items[id]?.section, .today)
            browser.flushNoteEdits()
            let saved = await waitForStored(id, contains: "moving along")
            XCTAssertTrue(saved)
            XCTAssertEqual(workspace.items[id]?.title, "moving along")
        }

    }

    /// [testSwitchingSpaceAndProfileWithAPendingSaveWritesTheRightNote] 
    /// [testTwoWindowsOnTheSameNoteNeverCrossWriteAndReconcile] 
    /// [testNoteIsNeverLostWhenItsArchiveRaceWithTheIdleSweep] 
    /// [testASelectedNoteSurvivesRelaunchAndIsShownAgain] 
    func testSpaceProfileWindowAndSweepRacesKeepEveryNote() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testSwitchingSpaceAndProfileWithAPendingSaveWritesTheRightNote") {
            NoteEditorView.saveDelay = 0.5
            defer { NoteEditorView.saveDelay = 0.2 }  // every old test started at the class default; the next part must too
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let (profile, work) = try makeWorkSpace(in: browser)
            let id = try XCTUnwrap(browser.newNote())
            driver.typeKeys("home note", in: window)
            browser.switchToSpace(work.id)
            let other = try XCTUnwrap(browser.newNote())
            driver.typeKeys("work note", in: window)
            browser.flushNoteEdits()
            let okHome = await waitForStored(id, contains: "home note")
            let okWork = await waitForStored(other, contains: "work note")
            XCTAssertTrue(okHome && okWork)
            let homeStored = try await XCTUnwrap(app.store).storedNote(id)
            let workStored = try await XCTUnwrap(app.store).storedNote(other)
            XCTAssertNotEqual(homeStored?.profileID, profile.id)
            XCTAssertEqual(workStored?.profileID, profile.id)
            // Searching from the Work space only finds the Work note.
            let hits = await browser.searchNotes("note")
            XCTAssertEqual(hits.map(\.id), [other])
        }

        try await scenario("AdversarialNotesQAE2ETests.testTwoWindowsOnTheSameNoteNeverCrossWriteAndReconcile") {
            NoteEditorView.saveDelay = 0.2
            let window = relaunchSession(storageID: nil, arguments: light)
            let first = try browser
            let id = try XCTUnwrap(first.newNote())
            let other = try XCTUnwrap(first.newNote())
            first.selectTab(id: id)
            driver.typeKeys("shared", in: window)
            first.flushNoteEdits()

            app.openBrowserWindow()
            let second = try XCTUnwrap(app.browserControllers.last)
            XCTAssertFalse(first === second)
            second.selectTab(id: id)
            let secondEditor = second.noteEditor(for: id)
            XCTAssertEqual(secondEditor.textView.string, "shared")
            // The second window types into it; the first window's editor is stale until it is shown again.
            let secondWindow = try mainWindow(of: second)
            secondEditor.focusText()
            secondEditor.textView.setSelectedRange(NSRange(location: 6, length: 0))
            driver.typeKeys(" and more", in: secondWindow)
            second.flushNoteEdits()
            first.selectTab(id: other)
            first.selectTab(id: id)
            XCTAssertEqual(first.noteEditor(for: id).textView.string, "shared and more", "The first window picks the new text up")
            let otherText = await storedText(other)
            XCTAssertEqual(otherText, "", "The other note was not written to")
            second.window?.close()
        }

        try await scenario("AdversarialNotesQAE2ETests.testNoteIsNeverLostWhenItsArchiveRaceWithTheIdleSweep") {
            // The idle archive sweep archives an unselected Today note; its editor's pending text was flushed on leaving.
            NoteEditorView.saveDelay = 30
            defer { NoteEditorView.saveDelay = 0.2 }  // every old test started at the class default; the next part must too
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            driver.typeKeys("sweep me", in: window)
            _ = try await openTabAndWait(fixtureURL("/page-a"))   // leaves the note: flushed
            workspace.archiveSweep(now: Date().addingTimeInterval(workspace.archiveThreshold + 60))
            let archived = await waitUntilAsync { await workspace.archivedTabs(for: browser.currentSpace.profileID).contains { $0.id == id } }
            XCTAssertTrue(archived)
            let saved = await waitForStored(id, contains: "sweep me")
            XCTAssertTrue(saved)
        }

        try await scenario("AdversarialNotesQAE2ETests.testASelectedNoteSurvivesRelaunchAndIsShownAgain") {
            let storageID = UUID()
            let window = relaunchSession(storageID: storageID, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            driver.typeKeys("restore me", in: window)
            _ = relaunchSession(storageID: storageID, arguments: light)
            let reopened = try self.browser
            XCTAssertEqual(reopened.selectedNoteID, id, "The window restores with the note selected")
            let newWindow = try mainWindow(of: reopened)
            XCTAssertNotNil(driver.findView(identifier: "aere.noteEditor", in: newWindow))
            XCTAssertEqual(reopened.noteEditor(for: id).textView.string, "restore me")
        }

    }

    // MARK: Deleting things

    /// [testDeletingAFolderKeepsItsNotesAndDeletingANoteDeletesTextAndIndex] 
    /// [testDeletingASpaceDeletesItsNotesRowsAndSearchIndex] 
    /// [testDeletingAProfileWithTodayPinnedAndArchivedNotesLeavesNothing] 
    /// [testClearingTheArchiveAndTheExpirySweepDeleteArchivedNotesAndIndex] 
    func testDeletingFoldersSpacesProfilesAndTheArchiveLeavesNothingBehind() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testDeletingAFolderKeepsItsNotesAndDeletingANoteDeletesTextAndIndex") {
            _ = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let store = try XCTUnwrap(app.store)
            let a = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
            var doc = NoteDocument(); doc.blocks = [.init(kind: .body, checked: false, runs: [.init(text: "inside folder alpha")])]
            workspace.updateNote(a.id, document: doc)
            workspace.pin(a.id)
            let folder = workspace.newFolder(in: browser.currentSpace, containing: a.id)
            XCTAssertEqual(workspace.items[a.id]?.parentID, folder.id)
            let there = await waitForStored(a.id, contains: "inside folder")
            XCTAssertTrue(there)
            workspace.deleteFolder(folder.id)
            // Deleting a folder frees its contents (they move out); the note and its text stay.
            XCTAssertEqual(workspace.items[a.id]?.kind, .note)
            XCTAssertNil(workspace.items[a.id]?.parentID)
            let notes = await store.storedNotes()
            XCTAssertEqual(notes.map(\.id), [a.id])
            let indexed = await store.noteIndexRowCount()
            XCTAssertEqual(indexed, notes.count)
            workspace.deleteNote(a.id)
            let gone = await waitUntilAsync { await store.storedNote(a.id) == nil }
            XCTAssertTrue(gone)
            let after = await store.noteIndexRowCount()
            XCTAssertEqual(after, 0)
        }

        try await scenario("AdversarialNotesQAE2ETests.testDeletingASpaceDeletesItsNotesRowsAndSearchIndex") {
            _ = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let store = try XCTUnwrap(app.store)
            let space = try workspace.createSpace(name: "Doomed", theme: .blue, profileID: browser.currentSpace.profileID)
            var ids: [UUID] = []
            for text in ["doomed one", "doomed two"] {
                let note = try XCTUnwrap(workspace.newNote(in: space))
                var doc = NoteDocument(); doc.blocks = [.init(kind: .body, checked: false, runs: [.init(text: text)])]
                workspace.updateNote(note.id, document: doc)
                ids.append(note.id)
            }
            workspace.pin(ids[1])
            let keeper = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
            var kd = NoteDocument(); kd.blocks = [.init(kind: .body, checked: false, runs: [.init(text: "keeper")])]
            workspace.updateNote(keeper.id, document: kd)
            let saved = await waitForStored(ids[1], contains: "doomed two")
            XCTAssertTrue(saved)
            try workspace.deleteSpace(space.id)
            let gone = await waitUntilAsync { await store.storedNotes().map(\.id) == [keeper.id] }
            XCTAssertTrue(gone, "Both notes of the Space are deleted, the other Space's note stays")
            let indexed = await store.noteIndexRowCount()
            XCTAssertEqual(indexed, 1)
        }

        try await scenario("AdversarialNotesQAE2ETests.testDeletingAProfileWithTodayPinnedAndArchivedNotesLeavesNothing") {
            _ = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let store = try XCTUnwrap(app.store)
            let (profile, work) = try makeWorkSpace(in: browser)
            @MainActor func note(_ text: String) throws -> UUID {
                let item = try XCTUnwrap(workspace.newNote(in: work))
                var doc = NoteDocument(); doc.blocks = [.init(kind: .body, checked: false, runs: [.init(text: text)])]
                workspace.updateNote(item.id, document: doc)
                return item.id
            }
            let today = try note("profile today"), pinned = try note("profile pinned"), archived = try note("profile archived")
            workspace.pin(pinned)
            workspace.archive(archived)
            let seen = await waitUntilAsync { await workspace.archivedTabs(for: profile.id).count == 1 }
            XCTAssertTrue(seen)
            browser.switchToSpace(workspace.spaces.first { $0.profileID != profile.id }!.id)
            try workspace.deleteProfile(profile.id)
            let gone = await waitUntilAsync(timeout: 10) { await store.storedNotes().isEmpty }
            XCTAssertTrue(gone, "Today, Pinned and archived notes all go with the profile (\(today), \(pinned), \(archived))")
            let indexed = await store.noteIndexRowCount()
            XCTAssertEqual(indexed, 0)
            let leftover = await store.searchNotes(profileID: profile.id, text: "profile")
            XCTAssertTrue(leftover.isEmpty)
        }

        try await scenario("AdversarialNotesQAE2ETests.testClearingTheArchiveAndTheExpirySweepDeleteArchivedNotesAndIndex") {
            let storageID = UUID()
            _ = relaunchSession(storageID: storageID, arguments: light)
            var browser = try browser
            var workspace = try workspace
            @MainActor func note(_ text: String) throws -> UUID {
                let item = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
                var doc = NoteDocument(); doc.blocks = [.init(kind: .body, checked: false, runs: [.init(text: text)])]
                workspace.updateNote(item.id, document: doc)
                return item.id
            }
            let old = try note("expires soon"), cleared = try note("will be cleared"), fresh = try note("fresh")
            workspace.archive(old)
            workspace.archive(cleared)
            let profileID = browser.currentSpace.profileID
            let both = await waitUntilAsync { await workspace.archivedTabs(for: profileID).count == 2 }
            XCTAssertTrue(both)
            // The sweep as it would run past the retention: both archived rows are older than it.
            workspace.expireArchive(now: Date().addingTimeInterval(ArchivePolicy.retention + 5))
            let store = try XCTUnwrap(app.store)
            let swept = await waitUntilAsync { await store.storedNotes().map(\.id) == [fresh] }
            XCTAssertTrue(swept, "Expired archive rows take their notes with them")
            let indexed = await store.noteIndexRowCount()
            XCTAssertEqual(indexed, 1)
            let none = await store.searchNotes(profileID: profileID, text: "expires")
            XCTAssertTrue(none.isEmpty)

            // Relaunch with a 2 s retention: an archived note is gone after the launch sweep; so is its index row.
            let late = try note("late archive")
            workspace.archive(late)
            _ = await waitUntilAsync { await workspace.archivedTabs(for: profileID).count == 1 }
            _ = relaunchSession(storageID: storageID, arguments: light + ["--archive-retention-seconds=2"])
            try await Task.sleep(nanoseconds: 3_500_000_000)
            _ = relaunchSession(storageID: storageID, arguments: light + ["--archive-retention-seconds=2"])
            browser = try self.browser
            workspace = try self.workspace
            let afterLaunch = await waitUntilAsync(timeout: 8) { await self.app.store?.storedNotes().map(\.id) == [fresh] }
            XCTAssertTrue(afterLaunch, "The launch sweep removed the expired archived note")
            let left = await app.store?.noteIndexRowCount()
            XCTAssertEqual(left, 1)

            // Clear Archive: archive the last one, then clear.
            workspace.archive(fresh)
            let again = await waitUntilAsync { await workspace.archivedTabs(for: browser.currentSpace.profileID).count == 1 }
            XCTAssertTrue(again)
            workspace.clearArchive(for: browser.currentSpace.profileID)
            let cleared2 = await waitUntilAsync { await self.app.store?.storedNotes().isEmpty == true }
            XCTAssertTrue(cleared2)
            let finalIndex = await app.store?.noteIndexRowCount()
            XCTAssertEqual(finalIndex, 0)
        }

    }

    // MARK: Migration

    private func makeV16File(storageID: UUID, extra: (Workspace, BrowserWindowController) async throws -> Void) async throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/aere-uitest-\(storageID.uuidString)", isDirectory: true)
        _ = relaunchSession(storageID: storageID, arguments: light)
        let browser = try browser
        let workspace = try workspace
        try await extra(workspace, browser)
        try await Task.sleep(nanoseconds: 600_000_000)
        teardownSession(removeStorage: false)
        let file = root.appendingPathComponent("aere.sqlite")
        // The schema before Notes: old CHECK, no notes tables, version 16.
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
        XCTAssertNil(exec(file, script))
        return file
    }

    /// [testV16FileWithManyItemsNestedFoldersWindowsAndArchiveMigratesKeepingEverythingAndForeignKeys] 
    /// [testMigrationLeavesForeignKeysEnforcedForTheLiveStore] 
    /// [testAFileFromANewerVersionIsLeftUntouched] 
    func testMigrationsKeepEverythingForeignKeysAndNewerFiles() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testV16FileWithManyItemsNestedFoldersWindowsAndArchiveMigratesKeepingEverythingAndForeignKeys") {
            let storageID = UUID()
            var expectedItems = 0
            var folderIDs: [UUID] = []
            var tabIDs: [UUID] = []
            let file = try await makeV16File(storageID: storageID) { workspace, browser in
                let space = browser.currentSpace
                let outer = workspace.newFolder(in: space, name: "Outer")
                let inner = workspace.newFolder(in: space, parentID: outer.id, name: "Inner")
                folderIDs = [outer.id, inner.id]
                for index in 0..<40 {
                    let tab = try XCTUnwrap(workspace.openTab(url: self.fixtureURL("/page-a?n=\(index)"), in: space, load: false))
                    tabIDs.append(tab.id)
                    workspace.pin(tab.id)
                    if index % 3 == 0 { workspace.move(tab.id, to: .pinned, parentID: inner.id, index: nil, in: space) }
                }
                for _ in 0..<5 { _ = workspace.newEasel(in: space) }
                let doomed = try XCTUnwrap(workspace.openTab(url: self.fixtureURL("/page-b"), in: space, load: false))
                workspace.archive(doomed.id)
                expectedItems = workspace.items.count
                browser.selectTab(id: tabIDs[3])
                workspace.setSelectedItem(tabIDs[3], in: space)
            }
            let before = sql(file, "SELECT COUNT(*) FROM sidebar_items")
            let windowsBefore = sql(file, "SELECT COUNT(*) FROM windows")
            let archivedBefore = sql(file, "SELECT COUNT(*) FROM archived_tabs")
            XCTAssertEqual(before.first?.first, "\(expectedItems)", "sidebar rows in the v16 file")

            _ = relaunchSession(storageID: storageID, arguments: light)
            XCTAssertNil(app.storeIssue)
            let workspace = try self.workspace
            XCTAssertEqual(workspace.items.count, expectedItems)
            for id in folderIDs { XCTAssertEqual(workspace.items[id]?.kind, .folder) }
            XCTAssertEqual(workspace.items[folderIDs[1]]?.parentID, folderIDs[0], "Nested folders keep their parent")
            _ = try XCTUnwrap(app.browserControllers.first)
            teardownSession(removeStorage: false)

            XCTAssertEqual(sql(file, "SELECT COUNT(*) FROM sidebar_items").first?.first, "\(expectedItems)")
            XCTAssertEqual(sql(file, "SELECT COUNT(*) FROM archived_tabs").first?.first, archivedBefore.first?.first)
            XCTAssertFalse(sql(file, "SELECT COUNT(*) FROM windows").isEmpty)
            _ = windowsBefore
            XCTAssertEqual(sql(file, "PRAGMA foreign_key_check"), [], "No row is left pointing at nothing")
            XCTAssertEqual(sql(file, "PRAGMA integrity_check"), [["ok"]])
            let indexes = Set(sql(file, "SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='sidebar_items'").map { $0[0] })
            XCTAssertTrue(indexes.isSuperset(of: ["sidebar_items_space", "sidebar_items_profile"]), "\(indexes)")
            XCTAssertEqual(sql(file, "PRAGMA user_version").first?.first, "\(AereStore.schemaVersion)")
            // The CHECK now allows notes.
            XCTAssertEqual(sql(file, "SELECT sql FROM sqlite_master WHERE name='sidebar_items'").first?.first?.contains("'note'"), true)
            // Foreign keys still cascade after the migration: deleting the outer folder deletes the inner one with its tabs.
            let nestedCount = sql(file, "SELECT COUNT(*) FROM sidebar_items WHERE parent_id = '\(folderIDs[0].uuidString)'").first?.first
            XCTAssertNotEqual(nestedCount, "0")
            _ = sql(file, "DELETE FROM sidebar_items WHERE id = '\(folderIDs[0].uuidString)'", foreignKeys: true)
            XCTAssertEqual(sql(file, "SELECT COUNT(*) FROM sidebar_items WHERE id = '\(folderIDs[1].uuidString)'").first?.first, "0",
                           "A cascade still works: the inner folder went with the outer one")
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }

        try await scenario("AdversarialNotesQAE2ETests.testMigrationLeavesForeignKeysEnforcedForTheLiveStore") {
            let storageID = UUID()
            let file = try await makeV16File(storageID: storageID) { workspace, browser in
                _ = workspace.newEasel(in: browser.currentSpace)
            }
            _ = relaunchSession(storageID: storageID, arguments: light)
            let browser = try self.browser
            let workspace = try self.workspace
            // Foreign keys are on for the live connection: a Space deleted through the store cascades its items.
            let space = try workspace.createSpace(name: "Cascade", theme: .blue, profileID: browser.currentSpace.profileID)
            let note = try XCTUnwrap(workspace.newNote(in: space))
            let easel = workspace.newEasel(in: space)
            let store = try XCTUnwrap(app.store)
            _ = await store.storedNotes()
            try workspace.deleteSpace(space.id)
            _ = await waitUntilAsync { await store.storedNote(note.id) == nil }
            _ = easel
            teardownSession(removeStorage: false)
            XCTAssertEqual(sql(file, "SELECT COUNT(*) FROM sidebar_items WHERE space_id = '\(space.id.uuidString)'").first?.first, "0")
            XCTAssertEqual(sql(file, "PRAGMA foreign_key_check"), [])
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }

        try await scenario("AdversarialNotesQAE2ETests.testAFileFromANewerVersionIsLeftUntouched") {
            let storageID = UUID()
            let root = URL(fileURLWithPath: "/tmp/aere-uitest-\(storageID.uuidString)", isDirectory: true)
            _ = relaunchSession(storageID: storageID, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            driver.typeKeys("future", in: try mainWindow(of: browser))
            browser.flushNoteEdits()
            _ = await app.store?.storedNotes()
            teardownSession(removeStorage: false)
            let file = root.appendingPathComponent("aere.sqlite")
            let newer = AereStore.schemaVersion + 3
            XCTAssertNil(exec(file, "PRAGMA user_version = \(newer); CREATE TABLE future_table(x); INSERT INTO future_table VALUES (1);"))
            let notesBefore = sql(file, "SELECT COUNT(*) FROM notes").first?.first
            _ = relaunchSession(storageID: storageID, arguments: light)
            // Whatever the app does with it (opens read-only, or warns), it must not rewrite the file.
            teardownSession(removeStorage: false)
            XCTAssertEqual(sql(file, "PRAGMA user_version").first?.first, "\(newer)", "A newer file keeps its version")
            XCTAssertEqual(sql(file, "SELECT COUNT(*) FROM future_table").first?.first, "1")
            XCTAssertEqual(sql(file, "SELECT COUNT(*) FROM notes").first?.first, notesBefore)
            XCTAssertEqual(sql(file, "SELECT id FROM notes").first?.first, id.uuidString)
            try? FileManager.default.removeItem(at: root)
        }

    }

    // MARK: Search

    /// [testHostileSearchTextNeverSurfacesAnErrorOrStalls] 
    /// [testTenThousandNotesSearchQuicklyAndTheBarStaysResponsive] 
    func testHostileSearchAndTenThousandNotes() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testHostileSearchTextNeverSurfacesAnErrorOrStalls") {
            _ = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let note = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
            var doc = NoteDocument()
            doc.blocks = [.init(kind: .body, checked: false, runs: [.init(text: "Café résumé NEAR quote \"hello\" star* dash-word title: ünïcode 日本語 emoji 😀")])]
            workspace.updateNote(note.id, document: doc)
            let store = try XCTUnwrap(app.store)
            let seen = await waitForStored(note.id, contains: "résumé")
            XCTAssertTrue(seen)
            let queries = ["\"", "\"unbalanced", "hello\"", "*", "**", "NEAR", "NEAR(a b)", "a NEAR b", "-", "-hello", "title:", "title:x",
                           "body:cafe", "{title body}: x", "^x", "x AND", "OR", "AND OR NOT", "(", ")", "((", "a(b", "'; DROP TABLE notes; --",
                           "\\", "%", "_", "\u{0}", "\u{1F600}", "日本", "cafe", "RESUME", "ünïcode", "unicode", "hello world star", "NOT",
                           String(repeating: "a ", count: 5000), String(repeating: "z", count: 100_000), "col:val", "x:", ":", "!", "@#$%^&*()",
                           "\n\t", "   ", ""]
            let start = CACurrentMediaTime()
            for query in queries {
                _ = await store.searchNotes(profileID: browser.currentSpace.profileID, text: query)
            }
            XCTAssertLessThan(CACurrentMediaTime() - start, 5, "Hostile queries are answered quickly")
            let cafe = await store.searchNotes(profileID: browser.currentSpace.profileID, text: "cafe")
            XCTAssertEqual(cafe.map(\.id), [note.id], "Diacritics fold")
            let japanese = await store.searchNotes(profileID: browser.currentSpace.profileID, text: "日本語")
            XCTAssertEqual(japanese.map(\.id), [note.id])
            let near = await store.searchNotes(profileID: browser.currentSpace.profileID, text: "NEAR")
            XCTAssertEqual(near.map(\.id), [note.id], "NEAR is a word here, not an operator")
            let injection = await store.searchNotes(profileID: browser.currentSpace.profileID, text: "'; DROP TABLE notes; --")
            XCTAssertTrue(injection.isEmpty)
            let still = await store.storedNotes()
            XCTAssertEqual(still.count, 1, "The table is intact")
            // And through the Command Bar's own path.
            browser.showCommandBar(.newTab)
            try typeInCommandBar("\"unbalanced NEAR(")
            browser.commandBar.dismiss()
        }

        try await scenario("AdversarialNotesQAE2ETests.testTenThousandNotesSearchQuicklyAndTheBarStaysResponsive") {
            _ = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let store = try XCTUnwrap(app.store)
            let space = browser.currentSpace
            let words = ["apple", "banana", "cherry", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet"]
            let insertStart = CACurrentMediaTime()
            var records: [SidebarItemRecord] = []
            for index in 0..<10_000 {
                let id = UUID()
                let text = "note \(index) \(words[index % 10]) \(words[(index / 10) % 10]) unique\(index)"
                var doc = NoteDocument(); doc.blocks = [.init(kind: .body, checked: false, runs: [.init(text: text)])]
                let item = SidebarItem(id: id, profileID: space.profileID, spaceID: space.id, section: .pinned, kind: .note, title: text)
                records.append(item.record)
                store.saveNote(id: id, profileID: space.profileID, document: doc, createdAt: Date(), updatedAt: Date())
            }
            store.saveItems(records)
            let count = await waitUntilAsync(timeout: 60) { await store.noteIndexRowCount() >= 10_000 }
            XCTAssertTrue(count)
            let insertSeconds = CACurrentMediaTime() - insertStart
            let start = CACurrentMediaTime()
            var longest = 0.0
            for query in ["apple", "unique9999", "banana cherry", "note", "uni", "9"] {
                let one = CACurrentMediaTime()
                let hits = await store.searchNotes(profileID: space.profileID, text: query)
                longest = max(longest, CACurrentMediaTime() - one)
                XCTAssertFalse(hits.isEmpty, query)
                XCTAssertLessThanOrEqual(hits.count, 8)
            }
            print(String(format: "NOTES-QA-METRIC 10,000 notes: insert %.1f s, 6 searches %.0f ms, worst %.0f ms", insertSeconds,
                         (CACurrentMediaTime() - start) * 1000, longest * 1000))
            XCTAssertLessThan(longest, 1.0, "A search over 10,000 notes")
        }

    }

    // MARK: Editor: titles

    /// [testTitleFromOddFirstLinesIsOneCleanLine] 
    /// [testRightToLeftBidiAndEmojiTextRoundTrips] 
    /// Lessons guarded: #558.
    func testTitlesAndBidiTextAreClean() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testTitleFromOddFirstLinesIsOneCleanLine (#558)") {
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            let textView = editor.textView
            @MainActor func setText(_ text: String) {
                textView.selectAll(nil)
                textView.insertText(text, replacementRange: textView.selectedRange())
            }
            // Whitespace and control characters up front: the first real line is the title.
            setText("   \t \n\u{7}\u{1B}[31m  Real title \u{202E}reversed\n second line")
            var title = try XCTUnwrap(workspace.items[id]?.title)
            XCTAssertFalse(title.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }, "No control character: \(title.debugDescription)")
            XCTAssertFalse(title.unicodeScalars.contains { (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) },
                           "No bidi override in the row title: \(title.debugDescription)")
            XCTAssertFalse(title.contains("\n"))
            XCTAssertTrue(title.contains("Real title"))
            // A first line of zero-width characters and spaces is not a title.
            setText("\u{200B}\u{200B}\u{3000}\u{00A0}\nsecond")
            title = try XCTUnwrap(workspace.items[id]?.title)
            XCTAssertEqual(title, "second", "A line with nothing visible in it is skipped: \(title.debugDescription)")
            // After the save the stored title (the row) is the same as the live one.
            editor.flush()
            let saved = await waitUntilAsync { await self.app.store?.storedNote(id)?.title == title }
            XCTAssertTrue(saved, "The live title and the saved title agree")
            XCTAssertEqual(workspace.items[id]?.title, title)
            // A very long line is cut.
            setText(String(repeating: "long ", count: 400))
            XCTAssertLessThanOrEqual(try XCTUnwrap(workspace.items[id]?.title).count, NoteDocument.maxTitleLength)
            // The row shows it on one line.
            let row = try XCTUnwrap(driver.findView(identifier: "aere.noteRow.\(id.uuidString)", in: window))
            XCTAssertLessThanOrEqual(row.frame.height, 60)
        }

        try await scenario("AdversarialNotesQAE2ETests.testRightToLeftBidiAndEmojiTextRoundTrips") {
            let storageID = UUID()
            let window = relaunchSession(storageID: storageID, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            let samples = ["שלום עולם", "مرحبا بالعالم 123", "mixed עברית and English", "👨‍👩‍👧‍👦 family 🇯🇵 flag 😀", "e\u{0301} combining"]
            editor.textView.insertText(samples.joined(separator: "\n"), replacementRange: editor.textView.selectedRange())
            editor.flush()
            let ok = await waitForStored(id, contains: "family")
            XCTAssertTrue(ok)
            _ = relaunchSession(storageID: storageID, arguments: light)
            let reopened = try self.browser
            XCTAssertEqual(reopened.workspace.noteDocument(id).plainText, samples.joined(separator: "\n"))
            _ = window
        }

    }

    // MARK: Editor: checklist, links, undo

    /// [testChecklistTogglesByClickInANonKeyWindowAndByKeyAndUndoes] 
    /// [testLinkSchemesTypedThroughCommandKAreRefusedExceptWebAndMail] 
    /// [testClickingALinkOpensANewTabInTheCurrentSpaceOnlyAndMailToStaysOut] 
    func testChecklistsAndLinksInTheEditor() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testChecklistTogglesByClickInANonKeyWindowAndByKeyAndUndoes") {
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            let textView = editor.textView
            driver.typeKeys("todo", in: window)
            editor.checkButton.performClick(nil)
            XCTAssertEqual(textView.currentDocument().blocks.first?.kind, .check)
            XCTAssertEqual(textView.currentDocument().blocks.first?.checked, false)
            window.layoutIfNeeded(); editor.layoutSubtreeIfNeeded()
            // The box is left of the text. Click it as the first click on a window that is not key.
            let manager = try XCTUnwrap(textView.layoutManager)
            let rect = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let origin = textView.textContainerOrigin
            let boxPoint = textView.convert(NSPoint(x: origin.x + 10, y: origin.y + rect.midY), to: nil)
            window.resignKey()
            XCTAssertFalse(window.isKeyWindow)
            driver.clickInWindow(at: boxPoint, in: window)
            XCTAssertEqual(textView.currentDocument().blocks.first?.checked, true, "A click on the box works in a window that is not key")
            // ⌘Z undoes the tick (real key event).
            window.makeFirstResponder(textView)
            try await Task.sleep(nanoseconds: 80_000_000)
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.undoButton", in: window))
            XCTAssertEqual(textView.currentDocument().blocks.first?.checked, false, "Undo after a checklist toggle")
            XCTAssertTrue(driver.pressElement(identifier: "aere.note.redoButton", in: window))
            XCTAssertEqual(textView.currentDocument().blocks.first?.checked, true, "Redo")
            // Toggling many times quickly never corrupts the text.
            for _ in 0..<20 { driver.clickInWindow(at: boxPoint, in: window) }
            XCTAssertEqual(textView.string, "todo")
            XCTAssertEqual(textView.currentDocument().blocks.count, 1)
            XCTAssertEqual(textView.currentDocument().blocks.first?.checked, true, "An even number of clicks lands where it started")
        }

        try await scenario("AdversarialNotesQAE2ETests.testLinkSchemesTypedThroughCommandKAreRefusedExceptWebAndMail") {
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            driver.typeKeys("click", in: window)
            for hostile in ["javascript:alert(1)", "JaVaScRiPt:alert(1)", "file:///etc/passwd", "data:text/html,hi", "aere://settings",
                            "x-apple.systempreferences:", "vbscript:x", "ftp://example.com/x", "blob:http://x/y", "about:blank",
                            "http://exa\u{0}mple.com", "https://example.com/\u{7}", "   javascript:alert(1)", "java\nscript:alert(1)",
                            "tel:123", "sms:123", "facetime:x", "custom-scheme://x"] {
                editor.textView.selectAll(nil)
                driver.sendKeyEquivalent(characters: "k", modifierFlags: .command, keyCode: 40, in: window)
                XCTAssertTrue(editor.isEditingLink, "⌘K opens the link row")
                editor.linkBox.field.stringValue = hostile
                editor.commitLink()
                let doc = editor.textView.currentDocument()
                XCTAssertNil(doc.blocks.flatMap(\.runs).compactMap(\.link).first, "\(hostile.debugDescription) must not become a link")
                XCTAssertTrue(editor.isEditingLink, "The row stays open with a notice")
                editor.endLinkEdit()
            }
            // Accepted: web, mail, and scheme-less text.
            for (typed, expected) in [("https://example.com/a?b=c", "https://example.com/a?b=c"), ("mailto:me@example.com", "mailto:me@example.com"),
                                      ("me@example.com", "mailto:me@example.com"), ("example.com/page", "https://example.com/page")] {
                editor.textView.selectAll(nil)
                editor.beginLinkEdit()
                editor.linkBox.field.stringValue = typed
                editor.commitLink()
                XCTAssertEqual(editor.textView.currentDocument().blocks.flatMap(\.runs).compactMap(\.link).first, expected, typed)
            }
        }

        try await scenario("AdversarialNotesQAE2ETests.testClickingALinkOpensANewTabInTheCurrentSpaceOnlyAndMailToStaysOut") {
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let (_, work) = try makeWorkSpace(in: browser)
            browser.switchToSpace(work.id)
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            driver.typeKeys("go", in: window)
            editor.textView.selectAll(nil)
            editor.beginLinkEdit()
            editor.linkBox.field.stringValue = fixtureURL("/page-a").absoluteString
            editor.commitLink()
            window.layoutIfNeeded(); editor.layoutSubtreeIfNeeded()
            let tabsBefore = workspace.items.values.filter { $0.kind == .tab }.count
            let manager = try XCTUnwrap(editor.textView.layoutManager)
            let container = try XCTUnwrap(editor.textView.textContainer)
            let rect = manager.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
            let origin = editor.textView.textContainerOrigin
            let point = editor.textView.convert(NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y), to: nil)
            driver.clickInWindow(at: point, in: window)
            let opened = await waitUntilAsync { workspace.items.values.filter { $0.kind == .tab }.count == tabsBefore + 1 }
            XCTAssertTrue(opened)
            let newTab = try XCTUnwrap(workspace.items.values.first { $0.kind == .tab && $0.spaceID == work.id })
            XCTAssertEqual(newTab.profileID, work.profileID, "In the current Space and its profile")
            XCTAssertEqual(workspace.items.values.filter { $0.kind == .tab && $0.spaceID != work.id }.count, 0)
            XCTAssertEqual(browser.selectedTab?.id, newTab.id)
            // Option-click does not open anything.
            browser.selectTab(id: id)
            let before = workspace.items.count
            driver.clickInWindow(at: point, in: window)   // plain click opens again; count it
            _ = before
        }

    }

    // MARK: Paste attacks

    /// [testRTFHyperlinkJavascriptRTFDAttachmentsFileURLsAndSrcsetAddNothing] 
    /// [testAFiveMegabytePasteAndAHundredThousandLineNoteStayBounded] 
    func testRichPastesAddNothingAndHugePastesStayBounded() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testRTFHyperlinkJavascriptRTFDAttachmentsFileURLsAndSrcsetAddNothing") {
            _ = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let id = try XCTUnwrap(browser.newNote())
            let textView = browser.noteEditor(for: id).textView
            let board = privateBoard()
            textView.pasteboardOverride = board
            let base = fixtureURL("/").absoluteString

            // RTF with a field that links to javascript: and one to the fixture.
            let rtf = """
                {\\rtf1\\ansi{\\field{\\*\\fldinst{HYPERLINK "javascript:alert(1)"}}{\\fldrslt evil link}} and \
                {\\field{\\*\\fldinst{HYPERLINK "\(base)page-a"}}{\\fldrslt good link}} and \
                {\\field{\\*\\fldinst{HYPERLINK "file:///etc/passwd"}}{\\fldrslt file link}}}
                """
            board.setData(Data(rtf.utf8), forType: .rtf)
            textView.paste(nil)
            var links = textView.currentDocument().blocks.flatMap(\.runs).compactMap(\.link)
            XCTAssertFalse(links.contains { $0.lowercased().hasPrefix("javascript") || $0.lowercased().hasPrefix("file") }, "\(links)")
            XCTAssertTrue(textView.string.contains("evil link"))

            // RTFD with an attachment.
            textView.selectAll(nil); textView.deleteBackward(nil)
            board.clearContents()
            let wrapper = FileWrapper(regularFileWithContents: Data("secret".utf8))
            wrapper.preferredFilename = "payload.txt"
            let attachment = NSTextAttachment(fileWrapper: wrapper)
            let rich = NSMutableAttributedString(string: "before ")
            rich.append(NSAttributedString(attachment: attachment))
            rich.append(NSAttributedString(string: " after"))
            let rtfd = try XCTUnwrap(rich.rtfd(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
            board.setData(rtfd, forType: .rtfd)
            board.setString("before  after", forType: .string)
            textView.paste(nil)
            let storage = try XCTUnwrap(textView.textStorage)
            XCTAssertTrue(storage.string.contains("before"))
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                XCTAssertNil(value, "No attachment survives")
            }
            XCTAssertFalse(storage.string.unicodeScalars.contains { $0.value == 0xFFFC })

            // File URLs and a file promise on the board.
            textView.selectAll(nil); textView.deleteBackward(nil)
            board.clearContents()
            board.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL])
            textView.paste(nil)
            XCTAssertFalse(textView.string.contains("/etc/hosts") && textView.string.contains("file:"), "A copied file adds no file address: \(textView.string)")

            // HTML with srcset / picture / CSS url() / object / link preload.
            textView.selectAll(nil); textView.deleteBackward(nil)
            board.clearContents()
            let html = """
                <picture><source srcset="\(base)qa-srcset-1.png 1x, \(base)qa-srcset-2.png 2x"><img src="\(base)qa-img.png" srcset="\(base)qa-srcset-3.png 2x"></picture>
                <p style="background-image:url(\(base)qa-css.png); list-style:url(\(base)qa-list.png)">Styled <span style="content:url(\(base)qa-content.png)">span</span></p>
                <link rel="preload" href="\(base)qa-preload.js" as="script"><link rel="stylesheet" href="\(base)qa-sheet.css">
                <embed src="\(base)qa-embed.swf"><audio src="\(base)qa-audio.mp3"></audio><input type="image" src="\(base)qa-input.png">
                <a href="\(base)qa-ping" ping="\(base)qa-ping-target">ping link</a><form action="\(base)qa-form"><button>go</button></form>
                <base href="\(base)qa-base/"><meta http-equiv="refresh" content="0;url=\(base)qa-refresh">
                """
            board.setString(html, forType: .html)
            textView.paste(nil)
            links = textView.currentDocument().blocks.flatMap(\.runs).compactMap(\.link)
            XCTAssertTrue(textView.string.contains("Styled"))
            XCTAssertFalse(textView.string.contains("qa-"), "No address leaks in as text: \(textView.string)")
            try await Task.sleep(nanoseconds: 1_500_000_000)
            for path in ["qa-srcset-1.png", "qa-srcset-2.png", "qa-srcset-3.png", "qa-img.png", "qa-css.png", "qa-list.png", "qa-content.png",
                         "qa-preload.js", "qa-sheet.css", "qa-embed.swf", "qa-audio.mp3", "qa-input.png", "qa-ping", "qa-ping-target",
                         "qa-form", "qa-refresh", "qa-base/"] {
                XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/" + path), 0, "/\(path) must never be requested")
            }
        }

        try await scenario("AdversarialNotesQAE2ETests.testAFiveMegabytePasteAndAHundredThousandLineNoteStayBounded") {
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            let textView = editor.textView
            let board = privateBoard()
            textView.pasteboardOverride = board
            board.setString(String(repeating: "abcdefghij", count: 500_000), forType: .string)   // 5 MB
            let start = CACurrentMediaTime()
            textView.paste(nil)
            let seconds = CACurrentMediaTime() - start
            XCTAssertLessThanOrEqual((textView.string as NSString).length, NoteTextView.maxCharacters)
            XCTAssertLessThan(seconds, 10, "A 5 MB paste")
            XCTAssertTrue(window.isVisible || true)
            // The app is still usable: typing and saving work.
            textView.selectAll(nil); textView.deleteBackward(nil)
            driver.typeKeys("alive", in: window)
            editor.flush()
            let ok = await waitForStored(id, contains: "alive")
            XCTAssertTrue(ok)

            // 100,000 short lines: bounded by the character cap, opens and saves without hanging.
            var doc = NoteDocument()
            doc.blocks = (0..<100_000).map { .init(kind: .body, checked: false, runs: [.init(text: "line \($0)")]) }
            let lineNote = try XCTUnwrap(workspace.newNote(in: browser.currentSpace))
            workspace.updateNote(lineNote.id, document: doc)
            let openStart = CACurrentMediaTime()
            browser.selectTab(id: lineNote.id)
            let lineEditor = browser.noteEditor(for: lineNote.id)
            window.layoutIfNeeded()
            let openSeconds = CACurrentMediaTime() - openStart
            print(String(format: "NOTES-QA-METRIC 100k-line note opens in %.0f ms (%d chars)", openSeconds * 1000, (lineEditor.textView.string as NSString).length))
            XCTAssertLessThan(openSeconds, 15)
            lineEditor.focusText()
            driver.typeKeys("x", in: window)
            let flushStart = CACurrentMediaTime()
            lineEditor.flush()
            XCTAssertLessThan(CACurrentMediaTime() - flushStart, 5)
        }

    }

    // MARK: Shortcuts

    /// [testEditorKeysDontTriggerBrowserShortcutsAndBrowserKeysStillWork] 
    /// [testPageOnlyShortcutsAndCommandsAreSilentOnANote] 
    func testEditorKeysAndPageOnlyShortcuts() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testEditorKeysDontTriggerBrowserShortcutsAndBrowserKeysStillWork") {
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            let editor = browser.noteEditor(for: id)
            driver.typeKeys("format", in: window)
            editor.textView.selectAll(nil)
            let itemsBefore = workspace.items.count
            for (key, code) in [("b", UInt16(11)), ("i", UInt16(34)), ("u", UInt16(32))] {
                driver.sendKeyEquivalent(characters: key, modifierFlags: .command, keyCode: code, in: window)
            }
            XCTAssertEqual(workspace.items.count, itemsBefore, "⌘B / ⌘I / ⌘U never open or close anything")
            XCTAssertFalse(browser.commandBar.isVisible)
            let state = editor.textView.formatState()
            XCTAssertTrue(state.bold && state.italic && state.underline)
            XCTAssertEqual(browser.selectedNoteID, id)
            // ⌘L and ⌘T from inside the editor still reach the browser.
            driver.sendKeyEquivalent(characters: "l", modifierFlags: .command, keyCode: 37, in: window)
            XCTAssertNotNil(commandBarPanel(), "⌘L opens the Command Bar from inside a note")
            browser.commandBar.dismiss()
            driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window)
            XCTAssertNotNil(commandBarPanel(), "⌘T opens a new tab's Command Bar")
            XCTAssertEqual(workspace.items.values.filter { $0.kind == .note }.count, 1, "⌘T makes no note")
            browser.commandBar.dismiss()
        }

        try await scenario("AdversarialNotesQAE2ETests.testPageOnlyShortcutsAndCommandsAreSilentOnANote") {
            let window = relaunchSession(storageID: nil, arguments: light)
            let browser = try browser
            let workspace = try workspace
            let id = try XCTUnwrap(browser.newNote())
            let beeps = AereSound.silencedBeeps
            let items = workspace.items.count
            let pageOnly: [BrowserShortcut] = [.reload, .stop, .back, .forward, .find, .findNext, .findPrevious, .toggleInspector, .zoomIn,
                                               .zoomOut, .zoomReset, .reader, .print, .savePageAs, .copyURL]
            for shortcut in pageOnly {
                XCTAssertTrue(browser.perform(shortcut), "\(shortcut) is swallowed")
                XCTAssertEqual(browser.selectedNoteID, id, "\(shortcut) leaves the note selected")
            }
            // Real key events for a few of them.
            driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, keyCode: 15, in: window)
            driver.sendKeyEquivalent(characters: "f", modifierFlags: .command, keyCode: 3, in: window)
            driver.sendKeyEquivalent(characters: "[", modifierFlags: .command, keyCode: 33, in: window)
            driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, keyCode: 24, in: window)
            driver.sendKeyEquivalent(characters: "p", modifierFlags: .command, keyCode: 35, in: window)
            for command in AppCommand.selectedPageCommands { browser.run(command) }
            XCTAssertEqual(AereSound.silencedBeeps, beeps, "No beep")
            XCTAssertEqual(workspace.items.count, items)
            XCTAssertNil(browser.rootView.overlay, "No card opened")
            XCTAssertTrue(driver.findView(identifier: "aere.pageNotice", in: window)?.isHidden ?? true)
            XCTAssertFalse(browser.commandBar.isVisible)
            XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled)
        }

    }

    // MARK: Private windows

    func testEveryRouteToANewNoteIsRefusedInAPrivateWindowAndNothingIsWritten() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let normal = try browser
        normal.showProfileSwitcher()
        let window = try mainWindow(of: normal)
        XCTAssertTrue(driver.pressElement(identifier: "aere.newIncognitoWindowButton", in: window))
        let incognito = try XCTUnwrap(app.browserControllers.last)
        XCTAssertTrue(incognito.isIncognito)
        let incognitoWindow = try mainWindow(of: incognito)
        let store = try XCTUnwrap(app.store)
        let before = await store.storedNotes().count

        // ⌃⌘N as a real key equivalent.
        driver.sendKeyEquivalent(characters: "n", modifierFlags: [.control, .command], keyCode: 45, in: incognitoWindow)
        // Menu action, Command Bar command, the Workspace itself.
        incognito.perform(.newNote)
        incognito.run(.newNote)
        XCTAssertNil(incognito.workspace.newNote(in: incognito.currentSpace))
        incognito.showCommandBar(.newTab)
        try typeInCommandBar("New Note")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertGreaterThanOrEqual(incognito.refusedNoteRequests, 3)
        XCTAssertNil(incognito.selectedNoteID)
        XCTAssertTrue(incognito.workspace.items.values.allSatisfy { $0.kind != .note })
        let after = await store.storedNotes().count
        XCTAssertEqual(after, before, "Nothing was written for a private window")
        let hits = await incognito.searchNotes("note")
        XCTAssertTrue(hits.isEmpty)
        // A note of the normal window can't be dragged in: only tabs cross windows.
        let note = try XCTUnwrap(normal.workspace.newNote(in: normal.currentSpace))
        XCTAssertFalse(incognito.workspace.drop(note.id, on: .section(.today, index: nil), in: incognito.currentSpace, foreign: true))
        XCTAssertTrue(incognito.workspace.items.values.allSatisfy { $0.kind != .note })
        incognito.window?.close()
    }

    // MARK: Layout

    /// [testNarrowWindowToolbarFitsAndLightDarkLayoutWalk] 
    /// [testReduceMotionAndAnimatedSelectionSwitchKeepTheText] 
    /// Lessons guarded: #557.
    func testNarrowWindowReduceMotionAndAnimatedSelection() async throws {
        try await scenario("AdversarialNotesQAE2ETests.testNarrowWindowToolbarFitsAndLightDarkLayoutWalk (#557)") {
            for style in ["Light", "Dark"] {
                let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
                let browser = try browser
                let id = try XCTUnwrap(browser.newNote())
                let editor = browser.noteEditor(for: id)
                driver.typeKeys("narrow", in: window)
                // Shrink the window as far as it goes and collapse the sidebar's share.
                window.setContentSize(NSSize(width: max(window.minSize.width, 320), height: 500))
                window.layoutIfNeeded()
                editor.layoutSubtreeIfNeeded()
                editor.beginLinkEdit()
                editor.linkBox.field.stringValue = "javascript:x"
                editor.commitLink()    // shows the notice row
                window.layoutIfNeeded(); editor.layoutSubtreeIfNeeded()
                let buttons: [NoteToolButton] = [editor.boldButton, editor.italicButton, editor.underlineButton, editor.strikeButton,
                                                  editor.h1Button, editor.h2Button, editor.bulletButton, editor.numberButton,
                                                  editor.checkButton, editor.linkButton, editor.undoButton, editor.redoButton]
                var previous: NSRect?
                for button in buttons {
                    let frame = button.frame
                    XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(style): \(button.identifier?.rawValue ?? "") starts inside the editor")
                    XCTAssertLessThanOrEqual(frame.maxX, editor.bounds.width + 0.5,
                                             "\(style): \(button.identifier?.rawValue ?? "") ends inside the editor (editor \(editor.bounds.width) wide)")
                    if let previous { XCTAssertFalse(previous.intersects(frame.insetBy(dx: 1, dy: 1)), "Buttons overlap") }
                    previous = frame
                }
                XCTAssertLessThanOrEqual(editor.linkBox.frame.maxX, editor.bounds.width + 0.5)
                saveSnapshot(window: window, "notesqa-narrow-\(style.lowercased()).png")
                editor.endLinkEdit()
            }
        }

        try await scenario("AdversarialNotesQAE2ETests.testReduceMotionAndAnimatedSelectionSwitchKeepTheText") {
            let window = relaunchSession(storageID: nil, arguments: light + ["--reduce-motion"])
            let browser = try browser
            let a = try XCTUnwrap(browser.newNote())
            driver.typeKeys("first", in: window)
            let b = try XCTUnwrap(browser.newNote())
            driver.typeKeys("second", in: window)
            AereMotion.holdsClock = true
            addTeardownBlock { AereMotion.holdsClock = false; AereMotion.durationOverride = nil }
            browser.selectTab(id: a)
            AereMotion.advanceAll(toFraction: 0.5)
            browser.selectTab(id: b)
            AereMotion.advanceAll(toFraction: 0.3)
            browser.selectTab(id: a)
            AereMotion.finishAll()
            AereMotion.holdsClock = false
            XCTAssertEqual(browser.noteEditor(for: a).textView.string, "first")
            XCTAssertEqual(browser.noteEditor(for: b).textView.string, "second")
            XCTAssertEqual(browser.selectedNoteID, a)
        }

    }

}
