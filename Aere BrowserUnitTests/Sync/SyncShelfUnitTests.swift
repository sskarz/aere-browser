@testable import Aere_Browser
import Foundation
import XCTest

/// The Reading List, highlights and notes of whole Macs. The rules both devices share are tested in phone/BrowserKit (`ShelfTests`).
final class SyncShelfUnitTests: SyncMacsTestCase {
    private func note(_ text: String) -> NoteDocument { NoteDocument.fromPlainText(text) }

    @discardableResult
    private func write(_ text: String, on mac: SyncMac) throws -> UUID {
        let item = try XCTUnwrap(mac.workspace.newNote(in: mac.home))
        mac.workspace.updateNote(item.id, document: note(text))
        return item.id
    }

    private func readLater(_ page: String, on mac: SyncMac) -> ReadingListRecord {
        let record = ReadingListRecord(id: UUID(), profileID: mac.home.profileID, url: "https://\(page).example/", title: page, excerpt: "About \(page)", addedAt: Date(), readAt: nil,
                                       archivePath: "ReadingList/copy.webarchive")
        mac.store.saveReadingListItem(record)
        return record
    }

    private func highlight(_ text: String, on mac: SyncMac) throws -> HighlightRecord {
        let url = try XCTUnwrap(URL(string: "https://paper.example/one")), key = try XCTUnwrap(HighlightPageKey.key(for: url))
        let record = HighlightRecord(id: UUID(), profileID: mac.home.profileID, pageKey: key, url: url.absoluteString, pageTitle: "Paper", text: text, prefix: "before ", suffix: " after",
                                     color: .green, note: "mine", createdAt: Date())
        mac.store.saveHighlight(record)
        return record
    }

    private func pages(_ mac: SyncMac) async -> [ReadingListRecord] { await mac.store.readingListItems(profileID: mac.home.profileID) }
    private func notes(_ mac: SyncMac) async -> [String] { await mac.store.storedNotes().map(\.title).sorted() }

    func testWhatIsKeptOnOneMacIsOnTheOther() async throws {
        let (a, b) = try await pair()
        let page = readLater("bread", on: a), mark = try highlight("so it goes", on: a), id = try write("Lisbon\nPassport", on: a)
        await allRounds()

        let there = await pages(b)
        XCTAssertEqual(there.map(\.title), ["bread"])
        XCTAssertEqual(there.first?.excerpt, "About bread")
        XCTAssertNil(there.first?.archivePath, "the saved copy stays on its Mac")
        let marks = await b.store.highlights(profileID: b.home.profileID, pageKey: mark.pageKey)
        XCTAssertEqual(marks.map(\.text), ["so it goes"])
        XCTAssertEqual(marks.first?.color, .green)
        XCTAssertEqual(marks.first?.note, "mine")
        // The note is in the Library there, and opens from it.
        XCTAssertNil(b.workspace.items[id])
        let putAway = await b.store.archivedTabs(profileID: b.home.profileID)
        XCTAssertEqual(putAway.map(\.id), [id])
        XCTAssertEqual(putAway.first?.isFromSync, true)
        let opened = await b.workspace.restoreArchived(id, into: b.home)
        XCTAssertEqual(opened?.title, "Lisbon")
        XCTAssertEqual(b.workspace.noteDocument(id).plainText, note("Lisbon\nPassport").plainText)

        // Changed there: here it is in the sidebar, and its page keeps its saved copy.
        b.workspace.updateNote(id, document: note("Porto\nPassport"))
        b.store.setReadingListReadAt(Date(), id: page.id)
        b.store.updateHighlight(id: mark.id, color: .pink, note: "")
        await allRounds()
        XCTAssertEqual(a.workspace.items[id]?.title, "Porto")
        XCTAssertEqual(a.workspace.noteDocument(id).title, "Porto")
        let here = await pages(a)
        XCTAssertNotNil(here.first?.readAt)
        XCTAssertEqual(here.first?.archivePath, "ReadingList/copy.webarchive")
        let changed = await a.store.highlights(profileID: a.home.profileID)
        XCTAssertEqual(changed.map(\.color), [.pink])

        // Deleted there: gone here, also from the sidebar.
        b.store.deleteReadingListItem(id: page.id)
        b.store.deleteHighlight(id: mark.id)
        XCTAssertNotNil(b.workspace.delete(id))
        b.store.deleteArchivedItems([id])
        await allRounds()
        XCTAssertNil(a.workspace.items[id])
        let leftNotes = await notes(a), leftPages = await pages(a), leftMarks = await a.store.highlightCount(profileID: a.home.profileID)
        XCTAssertEqual(leftNotes, [])
        XCTAssertTrue(leftPages.isEmpty)
        XCTAssertEqual(leftMarks, 0)
        let archived = await a.store.archivedTabs(profileID: a.home.profileID)
        XCTAssertTrue(archived.isEmpty)
        XCTAssertEqual(a.center.waitingCount, 0)
    }

    func testANotePutAwayStaysOnTheOtherMac() async throws {
        let (a, b) = try await pair()
        let id = try write("Lisbon", on: a)
        await allRounds()
        a.workspace.archive(id)
        await allRounds()
        let there = await notes(b), here = await notes(a)
        XCTAssertEqual(there, ["Lisbon"])
        XCTAssertEqual(here, ["Lisbon"])
    }

    /// The database is read a moment after something was written. Until then nothing of it may be taken for deleted, or be written over.
    func testWhatWasJustWrittenIsNeitherLostNorOverwritten() async throws {
        let (a, b) = try await pair()
        let id = try write("Plan", on: a)
        await allRounds()
        b.store.saveSyncedNote(ShelfNote(id: id, profile: b.home.profileID, body: note("Plan of B").encoded()), isNew: true)
        await b.syncAll()
        a.workspace.updateNote(id, document: note("Plan of A"))
        // Not read yet when B's arrives.
        a.sync()
        XCTAssertEqual(a.workspace.noteDocument(id).title, "Plan of A")
        let page = readLater("bread", on: a)
        a.sync()
        let kept = await pages(a)
        XCTAssertEqual(kept.map(\.id), [page.id])
        await allRounds()
        for mac in [a, b] {
            let titles = await notes(mac), listed = await pages(mac)
            XCTAssertEqual(titles, ["Plan of A", "Plan of B"], mac.name)
            XCTAssertEqual(listed.map(\.title), ["bread"], mac.name)
        }
    }

    func testNotesPutAwayDontExpireWhileMacsSync() async throws {
        let a = try await mac("MacBook Pro")
        let old = try write("Long ago", on: a), later = Date().addingTimeInterval(400 * 86_400)
        try await a.turnOn()
        await allRounds()
        a.workspace.archive(old)
        _ = await a.store.expireArchive(before: later)
        var left = await notes(a)
        XCTAssertEqual(left, ["Long ago"])
        // Turned off, this Mac keeps everything it has.
        await a.center.turnOff()
        _ = await a.store.expireArchive(before: later)
        left = await notes(a)
        XCTAssertEqual(left, ["Long ago"])
        // One that synced stays also when it is put away after that: turned on again, sync would delete it everywhere.
        try await a.turnOn()
        let known = try write("Known", on: a)
        await allRounds()
        await a.center.turnOff()
        a.workspace.archive(known)
        _ = await a.store.expireArchive(before: later)
        left = await notes(a)
        XCTAssertEqual(left, ["Known", "Long ago"])
        // One that never did goes as it always did.
        a.workspace.archive(try write("Today", on: a))
        _ = await a.store.expireArchive(before: later)
        left = await notes(a)
        XCTAssertEqual(left, ["Known", "Long ago"])
    }

    /// Bug class: what came in and couldn't be written (the disk is full) was taken for something the person deleted, and went from every device.
    func testWhatCannotBeWrittenIsNotTakenForDeleted() async throws {
        let (a, b) = try await pair()
        let tables = ["reading_list", "highlights", "notes"]
        func fill(_ mac: SyncMac) { mac.store.write("test") { db in for table in tables { try db.run("CREATE TRIGGER full_\(table) BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT, 'full'); END") } } }
        func free(_ mac: SyncMac) { mac.store.write("test") { db in for table in tables { try db.run("DROP TRIGGER full_\(table)") } } }
        fill(b)
        _ = readLater("bread", on: a)
        let mark = try highlight("so it goes", on: a)
        try write("Lisbon", on: a)
        await allRounds()
        var there = await notes(b)
        XCTAssertEqual(there, [])
        // Also when the app was quit right after it.
        try await b.relaunch()
        await allRounds()
        let keptPages = await pages(a), keptNotes = await notes(a), keptMarks = await a.store.highlights(profileID: a.home.profileID, pageKey: mark.pageKey)
        XCTAssertEqual(keptPages.map(\.title), ["bread"])
        XCTAssertEqual(keptNotes, ["Lisbon"])
        XCTAssertEqual(keptMarks.count, 1)
        // There is room again: it comes with the next change.
        free(b)
        _ = readLater("news", on: a)
        await allRounds()
        let nowPages = await pages(b), nowMarks = await b.store.highlightCount(profileID: b.home.profileID)
        there = await notes(b)
        XCTAssertEqual(nowPages.map(\.title).sorted(), ["bread", "news"])
        XCTAssertEqual(nowMarks, 1)
        XCTAssertEqual(there, ["Lisbon"])
    }

    func testTheSamePageOnTwoMacsThatStartToSyncIsThereOnce() async throws {
        let a = try await mac("MacBook Pro"), b = try await mac("Mac mini")
        _ = readLater("bread", on: a)
        _ = readLater("bread", on: b)
        _ = readLater("news", on: b)
        try write("On A", on: a)
        try write("On B", on: b)
        try await a.turnOn()
        await allRounds()
        try await b.turnOn(.useCloud)
        await allRounds()
        for mac in [a, b] {
            let titles = await notes(mac), listed = await pages(mac)
            XCTAssertEqual(titles, ["On A", "On B"], mac.name)
            XCTAssertEqual(listed.map(\.title).sorted(), ["bread", "news"], mac.name)
        }
    }

    func testARelaunchAndADeletedSpaceLoseNoNote() async throws {
        let (a, b) = try await pair()
        let garden = try a.workspace.createSpace(name: "Garden", theme: SpaceTheme.allCases[1], profileID: a.home.profileID)
        await allRounds()
        // Written and quit at once: the next launch finds it.
        let id = try write("Seeds", on: b)
        try await b.relaunch()
        await allRounds()
        let there = await notes(a)
        XCTAssertEqual(there, ["Seeds"])
        let own = try XCTUnwrap(b.workspace.newNote(in: try XCTUnwrap(b.space("Garden"))))
        b.workspace.updateNote(own.id, document: note("Beds"))
        await allRounds()
        try a.workspace.deleteSpace(garden.id)
        await allRounds()
        XCTAssertNil(b.space("Garden"))
        XCTAssertNotNil(b.workspace.items[id])
        for mac in [a, b] {
            let titles = await notes(mac)
            XCTAssertEqual(titles, ["Beds", "Seeds"], mac.name)
        }
    }

    /// Bug class: a read of the database that was under way when Aere quit went on with a sync that was closed.
    func testNothingGoesOnAfterQuitting() async throws {
        let (a, _) = try await pair()
        await allRounds()
        try write("Seeds", on: a)
        let closed = try XCTUnwrap(a.center), reading = Task { await closed.readShelf() }
        await Task.yield()
        try await a.relaunch()
        await reading.value
        XCTAssertFalse(closed.isOn)
        XCTAssertTrue(a.center.isOn)
        await allRounds()
        for mac in macs {
            let titles = await notes(mac)
            XCTAssertEqual(titles, ["Seeds"], mac.name)
        }
    }

    /// Bug class: a note that got too long to sync was written over by what another Mac did to the short version it knows.
    func testANoteThatGotTooLongIsNotLostToAShorterOne() async throws {
        let (a, b) = try await pair()
        let id = try write("Diary", on: a), long = "Diary " + String(repeating: "word ", count: 200_000)
        await allRounds()
        // (Without the limit for pasted text.)
        a.workspace.updateNote(id, document: NoteDocument.fromPlainText(long, limit: .max))
        await allRounds()
        _ = await b.workspace.restoreArchived(id, into: b.home)
        b.workspace.updateNote(id, document: note("Diary of B"))
        await allRounds()
        let here = await a.store.storedNotes().map { NoteDocument.decode($0.body)?.plainText.count ?? 0 }
        XCTAssertEqual(here.count, 2)
        XCTAssertGreaterThan(here.max() ?? 0, 900_000)
        XCTAssertEqual(a.workspace.noteDocument(id).title, "Diary of B")
        let there = await notes(b)
        XCTAssertEqual(there, ["Diary of B"])
    }

    /// Bug class: a Space's own notes go from every device with it, and Put It Back brought only its tabs.
    func testPutItBackBringsTheNotesOfTheSpace() async throws {
        let (a, b) = try await pair()
        let garden = try a.workspace.createSpace(name: "Garden", theme: SpaceTheme.allCases[1], profileID: a.home.profileID)
        let own = try XCTUnwrap(a.workspace.newNote(in: garden))
        a.workspace.updateNote(own.id, document: note("Beds"))
        await allRounds()
        try a.workspace.deleteSpace(garden.id)
        await allRounds()
        var there = await notes(b)
        XCTAssertEqual(there, [])
        let notice = try XCTUnwrap(b.notices.last)
        XCTAssertEqual(notice.message, "1 note went with it.")
        b.center.putBack(try XCTUnwrap(notice.recordName))
        await allRounds()
        for mac in [a, b] {
            there = await notes(mac)
            XCTAssertEqual(there, ["Beds"], mac.name)
            XCTAssertNotNil(mac.space("Garden"), mac.name)
        }
    }
}
