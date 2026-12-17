@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: a download that leaves the list with its file, a file that goes to the Trash before its Undo is over, and a list
/// that is empty after a quit. The real `DownloadCenter` and real files; nothing goes to the real Trash.
final class DownloadListUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("downloads-\(UUID().uuidString)", isDirectory: true)
    private let personal = TabProfile(id: UUID(), dataStoreID: UUID(), isIncognito: false)
    private let work = TabProfile(id: UUID(), dataStoreID: UUID(), isIncognito: false)
    private var listURL: URL { folder.appendingPathComponent("Finished Downloads.json") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func file(_ name: String, _ text: String = "text") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func record(_ name: String, profile: TabProfile? = nil, minutesAgo: Double = 1, site: String = "files.example") throws -> DownloadCenter.FinishedRecord {
        let url = try file(name)
        return .init(id: UUID(), sourceURL: URL(string: "https://\(site)/\(name)"), filename: name, originalFilename: nil, destination: url.path,
                     signature: FileSignature(of: url), profileID: (profile ?? personal).id, startedAt: Date().addingTimeInterval(-60 * minutesAgo))
    }

    /// A launch that finds these on the list.
    private func launch(_ records: [DownloadCenter.FinishedRecord]? = nil) throws -> DownloadCenter {
        if let records { try JSONEncoder().encode(records).write(to: listURL) }
        let center = DownloadCenter(directory: folder)
        center.isTesting = true
        center.finishedStoreURL = listURL
        center.moveToTrash = { try FileManager.default.removeItem(at: $0) }
        center.restoreFinishedDownloads { [personal, work] id in [personal, work].first { $0.id == id } }
        return center
    }

    private func names(_ center: DownloadCenter) -> [String] { center.items.map(\.filename) }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }

    func testTheListLastsAcrossAQuit() throws {
        let gone = TabProfile(id: UUID(), dataStoreID: UUID(), isIncognito: false)
        let center = try launch([record("b.pdf", minutesAgo: 1), record("a.pdf", minutesAgo: 5), record("c.pdf", profile: gone)])
        XCTAssertEqual(names(center), ["a.pdf", "b.pdf"], "by time, without those of a profile that is gone")
        let item = try XCTUnwrap(center.items.first)
        XCTAssertEqual(item.status, .finished)
        XCTAssertTrue(item.isFromEarlier)
        XCTAssertTrue(center.fileIsUnchanged(item))
        XCTAssertEqual(names(try launch()), ["a.pdf", "b.pdf"])
        let mode = try FileManager.default.attributesOfItem(atPath: listURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testRemoveFromListKeepsTheFileAndUndoKeepsThePlace() throws {
        let center = try launch([record("a.pdf", minutesAgo: 3), record("b.pdf", minutesAgo: 2), record("c.pdf", minutesAgo: 1)])
        let ids = center.takeOff([center.items[1]])
        XCTAssertEqual(names(center), ["a.pdf", "c.pdf"])
        XCTAssertEqual(names(try launch()), ["a.pdf", "c.pdf"], "a crash now: off the list, the file is there")
        XCTAssertTrue(center.putBack(ids))
        XCTAssertEqual(names(center), ["a.pdf", "b.pdf", "c.pdf"])
        XCTAssertFalse(center.putBack(ids), "once")
        center.letGo(Set(center.takeOff([center.items[1]])))
        XCTAssertTrue(exists("b.pdf"))
        XCTAssertEqual(names(try launch()), ["a.pdf", "c.pdf"])
    }

    func testMoveToTrashWaitsForTheUndo() throws {
        let center = try launch([record("a.pdf")])
        let ids = center.takeOff(center.items, trashing: true)
        XCTAssertTrue(exists("a.pdf"), "not before the Undo is over")
        XCTAssertEqual(names(try launch()), ["a.pdf"], "a crash now: the file is there and still listed")
        XCTAssertTrue(center.letGo(Set(ids)).isEmpty)
        XCTAssertFalse(exists("a.pdf"))
        XCTAssertFalse(center.putBack(ids))
        XCTAssertFalse(FileManager.default.fileExists(atPath: listURL.path), "an empty list leaves no file")
    }

    /// Another file took its name meanwhile, or the Trash refuses it: nothing is lost and the row says so.
    func testWhatCannotGoToTheTrashIsListedAgain() throws {
        let center = try launch([record("a.pdf", minutesAgo: 2), record("b.pdf", minutesAgo: 1)])
        struct Refused: Error {}
        let ids = center.takeOff(center.items, trashing: true)
        _ = try file("a.pdf", "another file, longer")
        center.moveToTrash = { _ in throw Refused() }
        XCTAssertEqual(center.letGo(Set(ids)).count, 2)
        XCTAssertTrue(exists("a.pdf") && exists("b.pdf"))
        XCTAssertEqual(names(center), ["a.pdf", "b.pdf"])
    }

    func testClearedHistoryAndADeletedProfileTakeTheListAlong() throws {
        let records = try [record("old.pdf", minutesAgo: 300), record("new.pdf"), record("site.pdf", site: "a.files.example"), record("work.pdf", profile: work)]
        var center = try launch(records)
        center.forgetFinished(profileID: personal.id, since: Date().addingTimeInterval(-3600))
        XCTAssertEqual(Set(names(center)), ["old.pdf", "work.pdf"])
        center = try launch(records)
        center.forgetFinished(profileID: personal.id) { $0.sourceURL.map { AereStore.host(of: $0, isWithin: "a.files.example") } ?? false }
        XCTAssertEqual(Set(names(center)), ["old.pdf", "new.pdf", "work.pdf"])
        let ids = center.takeOff(center.items.filter { $0.filename == "work.pdf" })
        center.discardItems(ofProfiles: [work.id])
        XCTAssertFalse(center.putBack(ids), "Undo can't bring it back without its profile")
        XCTAssertEqual(Set(names(try launch())), ["old.pdf", "new.pdf"])
        for name in ["old.pdf", "new.pdf", "site.pdf", "work.pdf"] { XCTAssertTrue(exists(name), name) }
    }

    // MARK: Clearing beats Undo

    func testUndoDoesNotListWhatWasClearedMeanwhile() throws {
        let center = try launch([record("old.pdf", minutesAgo: 300), record("new.pdf")])
        let ids = center.takeOff(center.items)
        center.forgetFinished(profileID: personal.id, since: Date().addingTimeInterval(-3600))
        XCTAssertTrue(center.putBack(ids))
        XCTAssertEqual(names(center), ["old.pdf"], "only the one outside what was cleared")
        XCTAssertEqual(names(try launch()), ["old.pdf"])
    }

    /// Cleared while it waits for the Trash: it still goes there, and no way leads back to the list.
    func testAFileOnItsWayToTheTrashStillGoesThereAfterAClear() throws {
        struct Refused: Error {}
        for (isRefused, isUndone) in [(false, false), (true, false), (false, true)] {
            let center = try launch([record("a.pdf")])
            if isRefused { center.moveToTrash = { _ in throw Refused() } }
            let ids = center.takeOff(center.items, trashing: true)
            center.forgetFinished(profileID: personal.id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: listURL.path), "nor in the saved list")
            if isUndone {
                XCTAssertFalse(center.putBack(ids))
                XCTAssertTrue(center.letGo(Set(ids)).isEmpty)
            } else {
                XCTAssertEqual(center.letGo(Set(ids)).count, isRefused ? 1 : 0)
            }
            XCTAssertEqual(exists("a.pdf"), isRefused || isUndone)
            XCTAssertTrue(center.items.isEmpty)
            XCTAssertFalse(center.putBack(ids))
            XCTAssertFalse(FileManager.default.fileExists(atPath: listURL.path))
        }
    }

    // MARK: What is saved

    /// The database couldn't be opened: no profile is known, and the list of the last session must not be taken for one of
    /// profiles that are gone.
    func testASessionWithoutItsDatabaseLeavesTheSavedListAlone() throws {
        _ = try launch([record("a.pdf")])
        let saved = try Data(contentsOf: listURL)
        let center = DownloadCenter(directory: folder)
        center.finishedStoreURL = listURL
        center.leaveSavedListsAlone()
        center.restoreFinishedDownloads { _ in nil }
        center.list(try item("b.pdf", personal))
        center.saveFinishedDownloads()
        center.clearInactive()
        XCTAssertEqual(try Data(contentsOf: listURL), saved)
        XCTAssertEqual(names(try launch()), ["a.pdf"])
    }

    private func item(_ name: String, _ profile: TabProfile) throws -> DownloadItem {
        let item = DownloadItem(sourceURL: URL(string: "https://files.example/\(name)"), profile: profile)
        item.filename = name
        item.destination = try file(name)
        item.finishedSignature = item.destination.flatMap(FileSignature.init(of:))
        item.status = .finished
        return item
    }

    func testAPrivateDownloadIsNeverSaved() throws {
        let center = try launch([record("a.pdf"), record("b.pdf")])
        center.list(try item("secret.pdf", TabProfile(id: UUID(), dataStoreID: nil, isIncognito: true)))
        func check(_ when: String) throws {
            let saved = try String(contentsOf: listURL, encoding: .utf8)
            XCTAssertFalse(saved.contains("secret"), when)
            XCTAssertTrue(saved.contains("a.pdf"), when)
        }
        center.saveFinishedDownloads()
        try check("finished")
        let ids = center.takeOff(center.items.filter { $0.filename != "a.pdf" }, trashing: true)
        try check("on its way to the Trash")
        XCTAssertTrue(center.putBack(ids))
        XCTAssertEqual(center.items.count, 3)
        try check("back")
    }
}
