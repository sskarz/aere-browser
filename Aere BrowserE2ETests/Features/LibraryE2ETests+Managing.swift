@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Managing things, docs/design/managing-things.md) Every section of the Library: the right-click menu follows the rule, ↓
/// goes from the search field to the list, ⌫ removes the marked row and nothing else, Undo brings it back whole, and what the
/// Undo is over for is gone. Files go to a folder of this test's own instead of the Trash.
@MainActor
extension LibraryE2ETests {
    private var keepUndo: Void {
        ItemUndo.seconds = 1000  // (a slow machine must not run out of Undo here)
        addTeardownBlock { MainActor.assumeIsolated { ItemUndo.seconds = ItemUndo.standardSeconds } }
    }

    private func drawer(_ section: LibrarySection, _ browser: BrowserWindowController, in window: NSWindow) async throws -> LibraryCard {
        // (Open already: it only turns to the section, its lists are loaded.)
        let loads = browser.library.loadCount, wasOpen = browser.libraryCard != nil
        browser.showLibrary(section: section, filter: section == .history ? .everything : nil)
        let card = try XCTUnwrap(browser.libraryCard)
        let loaded = await waitUntil { wasOpen || browser.library.loadCount > loads }
        XCTAssertTrue(loaded)
        window.layoutIfNeeded()
        return card
    }

    private func pressBackspace(in window: NSWindow) { driver.pressKey("\u{7F}", keyCode: 51, in: window) }
    private func pressDown(in window: NSWindow) { driver.pressKey("\u{F701}", keyCode: 125, in: window) }

    private func item(_ id: String, in card: LibraryCard) -> LibraryListItem? { card.items.first { $0.entryID == id } }

    private func choose(_ identifier: String, on id: String, in card: LibraryCard) throws {
        let menu = try XCTUnwrap(card.menu(for: try XCTUnwrap(item(id, in: card), id)))
        let entry = try XCTUnwrap(menu.item(withIdentifier: identifier), "\(menu.items.map(\.title))")
        XCTAssertTrue(entry.isEnabled, entry.title)
        menu.performActionForItem(at: menu.index(of: entry))
    }

    private func readingRecord(_ path: String, _ title: String, _ browser: BrowserWindowController) -> ReadingListRecord {
        .init(id: UUID(), profileID: browser.currentSpace.profileID, url: fixtureURL(path).absoluteString, title: title, excerpt: "", addedAt: Date(),
              readAt: nil, archivePath: nil)
    }

    private func highlight(_ text: String, _ browser: BrowserWindowController) -> HighlightRecord {
        let url = fixtureURL("/page-a").absoluteString
        return .init(id: UUID(), profileID: browser.currentSpace.profileID, pageKey: url, url: url, pageTitle: "A page", text: text, prefix: "", suffix: "",
                     color: .yellow, note: "", createdAt: Date())
    }

    // MARK: Every section

    func testEveryKindOfRowHasItsMenuAndBackspaceWithUndo() async throws {
        keepUndo
        ReadingListFeature.install()
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let workspace = try workspace, profileID = browser.currentSpace.profileID
        let store = try XCTUnwrap(workspace.store)

        // One of each, and a second one that must stay.
        let away = try await openTabAndWait(fixtureURL("/page-a?title=Away"))
        let awayStays = try await openTabAndWait(fixtureURL("/page-a?title=AwayStays"))
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        [away.id, awayStays.id].forEach(workspace.archive)
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let downloads = browser.engine.downloads
        let finished = await waitUntil { downloads.items.first?.status == .finished }
        XCTAssertTrue(finished)
        let file = try XCTUnwrap(downloads.items.first?.destination)
        let reading = readingRecord("/page-c", "To read", browser), readingStays = readingRecord("/page-d", "Stays", browser)
        [reading, readingStays].forEach(store.saveReadingListItem)
        let mark = highlight("the marked words", browser), markStays = highlight("these stay", browser)
        [mark, markStays].forEach(store.saveHighlight)
        let note = try XCTUnwrap(browser.newNote()), noteStays = try XCTUnwrap(browser.newNote())
        browser.flushNoteEdits()
        try workspace.updateNote(note, document: NoteDocument.fromPlainText("Goes\ntext"))
        try workspace.updateNote(noteStays, document: NoteDocument.fromPlainText("Stays\ntext"))
        let easel = workspace.newEasel(in: browser.currentSpace).id, easelStays = workspace.newEasel(in: browser.currentSpace).id
        let captures = try XCTUnwrap(workspace.captures)
        let picture = IconBytes.png(side: 16, color: .blue)
        let capture = captures.save(png: picture, profileID: profileID, sourceURL: "https://a.example/", title: "Goes", pixelWidth: 16, pixelHeight: 16, kind: .region)
        let captureStays = captures.save(png: picture, profileID: profileID, sourceURL: nil, title: "Stays", pixelWidth: 16, pixelHeight: 16, kind: .region)
        let visitSaved = await waitUntilAsync { await store.historyEntries(profileID: profileID).contains { $0.url.path == "/page-b" } }
        XCTAssertTrue(visitSaved)
        let visit = fixtureURL("/page-b").absoluteString

        let cases: [(section: LibrarySection, id: String, needs: Set<ItemMenuRule.Part>)] = [
            (.downloads, try XCTUnwrap(downloads.items.first).id.uuidString, [.delete]),
            (.history, away.id.uuidString, [.delete]),
            (.history, visit, [.delete]),
            (.readingList, reading.id.uuidString, [.delete]),
            (.highlights, mark.id.uuidString, [.delete]),
            (.notes, note.uuidString, [.delete]),
            (.easels, easel.uuidString, [.rename, .delete]),
            (.captures, capture.id.uuidString, [.rename, .delete]),
        ]
        for (section, id, needs) in cases {
            let name = "\(section) \(id)"
            let card = try await drawer(section, browser, in: window)
            let entry = try XCTUnwrap(item(id, in: card), "\(name) is listed: \(card.items.compactMap(\.entryID))")
            let menu = try XCTUnwrap(card.menu(for: entry), name)
            XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: needs), [], "\(name): \(menu.items.map(\.title))")
            let before = card.shownCount

            // ↓ in the search field: the list has the keyboard. The mark goes to the row, ⌫ takes it.
            window.makeFirstResponder(card.searchBox.field)
            pressDown(in: window)
            let keyboard = try XCTUnwrap(card.list.keyboard)
            XCTAssertTrue(keyboard.isFocused, "\(name): ↓ goes to the list")
            let place = try XCTUnwrap(card.list.index(ofEntry: id))
            keyboard.focus(on: place)
            let toast = browser.undoToasts.last, asked = ItemDeleteConfirm.last
            pressBackspace(in: window)
            XCTAssertNil(item(id, in: card), "\(name): gone from the list at once")
            XCTAssertEqual(card.shownCount, before - 1, "\(name): only that one")
            XCTAssertTrue(keyboard.isFocused, "\(name): the keyboard stays in the list")
            XCTAssertTrue(ItemDeleteConfirm.last === asked, "\(name): Undo, not a question")
            // (Not their number: only the newest three stay up.)
            XCTAssertNotNil(browser.undoToasts.last, name)
            XCTAssertFalse(browser.undoToasts.last === toast, "\(name): its own notice")

            // Undo: back in its place.
            try XCTUnwrap(browser.undoToasts.last).onUndo?()
            let isBack = await waitUntil { self.item(id, in: card) != nil }
            XCTAssertTrue(isBack, "\(name): Undo lists it again")
            XCTAssertEqual(card.list.index(ofEntry: id), place, "\(name): in its place")

            // Again from the menu, and this time no Undo.
            let delete = try XCTUnwrap(menu.items.last { !$0.isSeparatorItem })
            menu.performActionForItem(at: menu.index(of: delete))
            XCTAssertNil(item(id, in: card), "\(name): \(delete.title)")
            browser.dismissOverlay()
            AereMotion.finishAll()
        }

        // A relaunch ends every Undo: all of them are gone, what was beside them isn't.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Dark"])
        browser = try self.browser
        for (section, id, _) in cases {
            let card = try await drawer(section, browser, in: window)
            XCTAssertNil(item(id, in: card), "\(section) \(id) is gone for good")
        }
        for (section, id) in [(LibrarySection.history, awayStays.id), (.readingList, readingStays.id), (.highlights, markStays.id), (.notes, noteStays),
                              (.easels, easelStays), (.captures, captureStays.id)] {
            let card = try await drawer(section, browser, in: window)
            XCTAssertNotNil(item(id.uuidString, in: card), "\(section): the other one is still there")
            window.layoutIfNeeded()
            saveSnapshot(window: window, "library-managing-\(section.rawValue)-dark")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "A download takes its file along")
        browser.dismissOverlay()
    }

    /// ⌫ while typing a search takes a letter away; the arrows walk over headings; ↑ on the first row and Tab go back.
    func testKeysAreAboutARowOnlyInTheList() async throws {
        keepUndo
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let notes = try ["One", "Two", "Three"].map { text in
            let id = try XCTUnwrap(browser.newNote())
            browser.flushNoteEdits()
            try workspace.updateNote(id, document: NoteDocument.fromPlainText(text))
            return id
        }
        let card = try await drawer(.notes, browser, in: window)
        XCTAssertEqual(card.shownCount, 3)
        try typeSearch("ox", in: window)
        pressBackspace(in: window)
        XCTAssertEqual(card.searchText, "o")
        XCTAssertTrue(notes.allSatisfy { (try? workspace.items[$0]) != nil }, "No note went")
        pressBackspace(in: window)
        XCTAssertEqual(card.searchText, "")

        let keyboard = try XCTUnwrap(card.list.keyboard)
        pressDown(in: window)
        XCTAssertEqual(keyboard.entryID, card.items.first?.entryID)
        pressDown(in: window)
        XCTAssertEqual(keyboard.entryID, card.items[1].entryID)
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        XCTAssertFalse(keyboard.isFocused, "↑ on the first row goes back to the search field")
        XCTAssertNotNil(card.searchBox.field.currentEditor())

        // Every row deleted: the next ⌫ does nothing. Return opens.
        pressDown(in: window)
        for left in [2, 1, 0] {
            pressBackspace(in: window)
            XCTAssertEqual(card.shownCount, left)
        }
        pressBackspace(in: window)
        XCTAssertEqual(browser.undoToasts.count, 3)
        XCTAssertNotNil(browser.libraryCard, "The drawer stays")
        browser.undoToasts.forEach { $0.onUndo?() }
        let areBack = await waitUntil { card.shownCount == 3 }
        XCTAssertTrue(areBack)
        XCTAssertTrue(keyboard.focus(on: 0))
        let first = try XCTUnwrap(keyboard.entryID)
        driver.pressReturn(in: window)
        let opened = await waitUntil { browser.selectedItemID?.uuidString == first }
        XCTAssertTrue(opened, "Return opens the marked row")
    }

    // MARK: Rename

    func testRenameInPlaceFromTheMenu() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let easel = workspace.newEasel(in: browser.currentSpace).id, away = workspace.newEasel(in: browser.currentSpace).id
        browser.closeTab(id: away)
        let captures = try XCTUnwrap(workspace.captures), profileID = browser.currentSpace.profileID
        let capture = captures.save(png: IconBytes.png(side: 16, color: .blue), profileID: profileID, sourceURL: nil, title: "Old", pixelWidth: 16,
                                    pixelHeight: 16, kind: .region)
        func rename(_ id: UUID, to name: String, in card: LibraryCard, escape: Bool = false) async throws {
            try choose("aere.library.menu.rename", on: id.uuidString, in: card)
            let field = try textField("aere.sidebarRenameField", in: window)
            XCTAssertNotNil(field.currentEditor(), "The name is typed in its place")
            driver.typeKeys(name, in: window)
            if escape { driver.pressKey("\u{1b}", keyCode: 53, in: window) } else { driver.pressReturn(in: window) }
            XCTAssertNil(driver.findView(identifier: "aere.sidebarRenameField", in: window))
            let marked = await waitUntil { card.list.keyboard.isFocused && card.list.keyboard.entryID == id.uuidString }
            XCTAssertTrue(marked, "The keyboard goes to the entry: ⌫ and the arrows work at once")
        }
        var card = try await drawer(.easels, browser, in: window)
        try await rename(easel, to: "Harbour", in: card)
        XCTAssertEqual(workspace.items[easel]?.title, "Harbour")
        try await rename(easel, to: "Nope", in: card, escape: true)
        XCTAssertEqual(workspace.items[easel]?.title, "Harbour", "Escape keeps the old name")
        XCTAssertTrue(browser.libraryCard === card, "…and the drawer")
        try await rename(away, to: "Put away", in: card)
        let renamed = await waitUntilAsync { await workspace.archivedTabs(for: profileID).map(\.title) == ["Put away"] }
        XCTAssertTrue(renamed, "A Sketchbook that is put away too")
        XCTAssertNil(workspace.items[away], "It stays put away")
        card = try await drawer(.captures, browser, in: window)
        try await rename(capture.id, to: "Receipt", in: card)
        XCTAssertEqual(captures.list(profileID: profileID).map(\.title), ["Receipt"])
        let shows = await waitUntil { card.shown.captures.map(\.record.title) == ["Receipt"] }
        XCTAssertTrue(shows)
        browser.dismissOverlay()
    }

    // MARK: Downloads

    func testMoveToTrashClearAndTheListAfterAQuit() async throws {
        keepUndo
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var downloads = browser.engine.downloads
        for count in 1...3 {
            browser.openTab(url: fixtureURL("/download/sample.txt?\(count)"))
            let finished = await waitUntil { downloads.items.count == count && downloads.items.allSatisfy { $0.status == .finished } }
            XCTAssertTrue(finished)
        }
        var trashed: [URL] = []
        downloads.moveToTrash = { trashed.append($0); try FileManager.default.removeItem(at: $0) }
        var card = try await drawer(.downloads, browser, in: window)
        let item = downloads.items[0], file = try XCTUnwrap(item.destination)

        try choose("aere.library.menu.trash", on: item.id.uuidString, in: card)
        XCTAssertNil(self.item(item.id.uuidString, in: card))
        XCTAssertEqual(trashed, [], "The file waits for the Undo")
        XCTAssertEqual(browser.undoToasts.last?.message, "Moved “\(item.displayName)” to the Trash")
        try XCTUnwrap(browser.undoToasts.last).onUndo?()
        XCTAssertNotNil(self.item(item.id.uuidString, in: card))
        // × does the same.
        func pressRemove(_ item: DownloadItem) {
            window.layoutIfNeeded()
            XCTAssertTrue(driver.pressElement(identifier: "aere.libraryRemoveButton.downloads.\(item.id.uuidString)", in: window))
        }
        pressRemove(item)
        XCTAssertEqual(browser.undoToasts.last?.message, "Moved “\(item.displayName)” to the Trash")
        XCTAssertEqual(trashed, [])
        try workspace.deletions.finishAll()
        XCTAssertEqual(trashed, [file])

        // Only off the list; changed since; gone since. Each says so, and the Trash gets none of them.
        let other = downloads.items[0], name = other.displayName, place = try XCTUnwrap(other.destination)
        func undo() throws {
            try XCTUnwrap(browser.undoToasts.last).onUndo?()
            XCTAssertNotNil(self.item(other.id.uuidString, in: card))
            XCTAssertEqual(card.noticeText, "", "The Library's line doesn't go on saying it")
        }
        try choose("aere.library.menu.removeOnly", on: other.id.uuidString, in: card)
        XCTAssertEqual(browser.undoToasts.last?.message, "Removed “\(name)”. The file stays.")
        try undo()
        let saved = place.appendingPathExtension("saved")
        try FileManager.default.moveItem(at: place, to: saved)
        pressRemove(other)
        XCTAssertEqual(browser.undoToasts.last?.message, "Removed “\(name)”. Its file wasn’t found.")
        try Data("somebody else's".utf8).write(to: place)
        try undo()
        try choose("aere.library.menu.remove", on: other.id.uuidString, in: card)
        XCTAssertEqual(browser.undoToasts.last?.message, "Removed “\(name)”. The file stays.")
        try undo()
        // Back in its place while its × says Remove from List: it stays.
        try FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: saved, to: place)
        pressRemove(other)
        XCTAssertEqual(browser.undoToasts.last?.message, "Removed “\(name)”. The file stays.")
        try undo()
        // Changed while its × says Move to Trash.
        try FileManager.default.moveItem(at: place, to: saved)
        try Data("somebody else's".utf8).write(to: place)
        pressRemove(other)
        XCTAssertEqual(browser.undoToasts.last?.message, "Removed “\(name)”. The changed file stays.")
        XCTAssertEqual(try String(contentsOf: place, encoding: .utf8), "somebody else's")
        try FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: saved, to: place)
        try undo()
        XCTAssertEqual(trashed, [file])

        // A quit keeps the list.
        browser.dismissOverlay()
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        downloads = browser.engine.downloads
        XCTAssertEqual(downloads.items.count, 2, "The other two are still on the list")
        let button = try XCTUnwrap(driver.findView(identifier: "aere.sidebar.libraryButton", in: window) as? DownloadsActivityButton)
        XCTAssertEqual(button.activity, .idle, "Nothing new to see")
        card = try await drawer(.downloads, browser, in: window)
        let files = downloads.items.compactMap(\.destination)
        try clickRow(.downloads, downloads.items[0].id, in: window)
        XCTAssertEqual(downloads.openedURLs.last, files[0])

        // Clear, with Undo, files untouched.
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.clearDownloads", in: window))
        XCTAssertEqual(card.shownCount, 0)
        try XCTUnwrap(browser.undoToasts.last).onUndo?()
        XCTAssertEqual(card.shownCount, 2)
        XCTAssertTrue(driver.pressElement(identifier: "aere.library.clearDownloads", in: window))
        try workspace.deletions.finishAll()
        XCTAssertEqual(downloads.items.count, 0)
        for file in files { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "Clear never touches a file") }
        browser.dismissOverlay()
    }

    // MARK: Reading List and Highlights

    func testTheReadingListAndHighlightsOpenFromTheirPlaces() async throws {
        ReadingListFeature.install()
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let store = try XCTUnwrap(try workspace.store)
        let reading = readingRecord("/page-c", "To read", browser), mark = highlight("the marked words", browser)
        store.saveReadingListItem(reading)
        store.saveHighlight(mark)

        for (command, section) in [("my reading list", LibrarySection.readingList), ("all highlights", .highlights)] {
            let loads = browser.library.loadCount
            try runCommand(command, in: browser)
            let card = try XCTUnwrap(browser.libraryCard, command)
            XCTAssertEqual(card.section, section, command)
            let loaded = await waitUntil { browser.library.loadCount > loads && card.shownCount == 1 }
            XCTAssertTrue(loaded, command)
            if section == .readingList {
                try choose("aere.library.menu.setRead", on: reading.id.uuidString, in: card)
                let read = await waitUntil { card.shown.readings.first?.record.isUnread == false }
                XCTAssertTrue(read, "Mark as Read shows at once")
                window.layoutIfNeeded()
                try clickRow(.readingList, reading.id, in: window)
            } else {
                window.layoutIfNeeded()
                try clickRow(.highlights, mark.id, in: window)
            }
            let path = section == .readingList ? "/page-c" : "/page-a"
            let opened = await waitUntil { browser.selectedTab?.state.url?.path == path }
            XCTAssertTrue(opened, "\(command): a click opens its page")
            AereMotion.finishAll()
        }
    }
}
