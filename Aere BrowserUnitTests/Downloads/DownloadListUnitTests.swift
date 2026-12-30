@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: a file that goes to the Trash though it isn't the one that was saved, a file that goes to the Trash before its Undo is over, and a list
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

    /// Only the very file that was saved goes along with its row.
    func testWhatIsWhereADownloadWasSaved() throws {
        let center = try launch([record("a.pdf")])
        let item = try XCTUnwrap(center.items.first), place = try XCTUnwrap(item.destination)
        XCTAssertEqual(DownloadCenter.file(of: item), .same)
        let elsewhere = folder.appendingPathComponent("moved.pdf")
        try FileManager.default.moveItem(at: place, to: elsewhere)
        XCTAssertEqual(DownloadCenter.file(of: item), .gone)
        _ = try file("a.pdf")
        XCTAssertEqual(DownloadCenter.file(of: item), .other, "as long, but another file")
        try FileManager.default.removeItem(at: place)
        try FileManager.default.createSymbolicLink(at: place, withDestinationURL: elsewhere)
        XCTAssertEqual(DownloadCenter.file(of: item), .other, "a link to it")
        try FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: elsewhere, to: place)
        XCTAssertEqual(DownloadCenter.file(of: item), .same, "back in its place")
        item.finishedSignature = nil
        XCTAssertEqual(DownloadCenter.file(of: item), .other, "nobody knows what was saved")
        item.status = .cancelled
        XCTAssertEqual(DownloadCenter.file(of: item), .never)
    }

    /// The person took the file away during the Undo: nothing went wrong. With its folder gone, its disk may be back later.
    func testAFileTakenAwayDuringTheUndoIsDone() throws {
        let disk = folder.appendingPathComponent("disk", isDirectory: true)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        let center = try launch([record("a.pdf", minutesAgo: 2), record("disk/b.pdf", minutesAgo: 1)])
        let ids = center.takeOff(center.items, trashing: true)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a.pdf"))
        try FileManager.default.removeItem(at: disk)
        XCTAssertEqual(center.letGo(Set(ids)).map(\.filename), ["disk/b.pdf"])
        XCTAssertEqual(names(center), ["disk/b.pdf"])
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

    private var unreadableURL: URL { listURL.appendingPathExtension("bad") }

    /// A list this version can't read is set aside, owner-only, before the next save takes its place; the last one only.
    func testAListThatCannotBeReadIsSetAside() throws {
        for text in ["[{\"a newer\": \"format\"}]", "half a li"] {
            try Data(text.utf8).write(to: listURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: listURL.path)
            let center = try launch()
            XCTAssertTrue(center.items.isEmpty)
            center.list(try item("new.pdf", personal))
            center.saveFinishedDownloads()
            XCTAssertEqual(try String(contentsOf: unreadableURL, encoding: .utf8), text)
            let mode = try FileManager.default.attributesOfItem(atPath: unreadableURL.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
            XCTAssertEqual(names(try launch()), ["new.pdf"])
        }
        let lists = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("Finished") }
        XCTAssertEqual(Set(lists), [listURL.lastPathComponent, unreadableURL.lastPathComponent])
    }

    /// It says which sites were visited, nobody knows whose: every clearing takes it. A private window's end doesn't.
    func testAClearTakesTheListThatCannotBeRead() throws {
        let ways: [(String, (DownloadCenter) -> Void)] = [
            ("Clear Browsing Data", { $0.forgetFinished(profileID: self.personal.id, since: Date()) }),
            ("Forget This Site", { $0.forgetFinished(profileID: self.personal.id) { _ in false } }),
            ("a deleted profile", { $0.profileWasDeleted(self.work.id) }),
        ]
        for (name, clear) in ways {
            try Data("half a li".utf8).write(to: listURL)
            let center = try launch()
            center.discardItems(ofProfiles: [UUID()])
            XCTAssertTrue(FileManager.default.fileExists(atPath: unreadableURL.path), name)
            clear(center)
            XCTAssertFalse(FileManager.default.fileExists(atPath: unreadableURL.path), name)
        }
    }

    /// The paused ones: the copy too, and the bytes kept for Resume stay until a clearing asks for them.
    func testPausedDownloadsThatCannotBeReadKeepTheirBytesUntilAClear() throws {
        let copyURL = pausedURL.appendingPathExtension("bad")
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        /// The list as it is, cut off before its end.
        func spoil() throws -> Data {
            let half = try Data(contentsOf: pausedURL).dropLast(2)
            try half.write(to: pausedURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: pausedURL.path)
            return half
        }
        let ways: [(String, (DownloadCenter) -> Void)] = [
            ("Clear Browsing Data", { $0.forgetFinished(profileID: self.personal.id, since: Date()) }),
            ("Forget This Site", { $0.forgetFinished(profileID: self.personal.id) { _ in false } }),
            ("a deleted profile", { $0.profileWasDeleted(self.work.id) }),
        ]
        for (index, (name, clear)) in ways.enumerated() {
            let first = try pause("first \"\(index)\".zip", in: launchPaused())
            let spoiled = try spoil()
            var center = launchPaused()
            XCTAssertTrue(center.items.isEmpty, name)
            XCTAssertEqual(try Data(contentsOf: copyURL), spoiled, name)
            let mode = try FileManager.default.attributesOfItem(atPath: copyURL.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600, name)
            let second = try pause("second\(index).zip", in: center)
            XCTAssertTrue(exists(copyURL), "\(name): the next save leaves it")
            _ = try spoil()
            center = launchPaused()
            center.prepareForTermination()
            XCTAssertTrue(exists(first) && exists(second), "\(name): not deleted because a list can't be read")
            let last = try pause("last\(index).zip", in: center)
            let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("Paused") && $0 != pausedURL.lastPathComponent }
            XCTAssertEqual(Set(copies), [copyURL.lastPathComponent, "\(copyURL.lastPathComponent).parts"], name)

            clear(center)
            XCTAssertFalse(exists(copyURL), name)
            XCTAssertFalse(exists(first), "\(name): left behind by the copy that was replaced")
            XCTAssertFalse(exists(second), "\(name): left behind")
            XCTAssertTrue(exists(last), "\(name): one that is still listed keeps its bytes")
            center = launchPaused()
            XCTAssertEqual(names(center), ["last\(index).zip"], name)
            center.items.forEach(center.cancel)
            XCTAssertFalse(exists(pausedURL) || exists(last), name)
        }
    }

    private var pausedURL: URL { folder.appendingPathComponent("Paused Downloads.json") }
    private func launchPaused() -> DownloadCenter {
        let center = DownloadCenter(directory: folder)
        center.isTesting = true
        (center.pausedStoreURL, center.finishedStoreURL) = (pausedURL, listURL)
        let find: (UUID) -> TabProfile? = { [personal, work] id in [personal, work].first { $0.id == id } }
        center.restorePausedDownloads(profile: find)
        center.restoreFinishedDownloads(profile: find)
        return center
    }

    /// Its kept bytes.
    @discardableResult
    private func pause(_ name: String, _ profile: TabProfile? = nil, in center: DownloadCenter) throws -> URL {
        let paused = try item(name, profile ?? personal)
        let bytes = DownloadCenter.partialURL(for: try XCTUnwrap(paused.destination), id: paused.id)
        try Data("half".utf8).write(to: bytes)
        (paused.status, paused.restartURL, paused.validator, paused.partialFile) = (.paused, paused.sourceURL, "v1", bytes)
        center.list(paused)
        center.savePausedDownloads()
        return bytes
    }

    private func lock(_ url: URL, _ isLocked: Bool = true) throws {
        try FileManager.default.setAttributes([.posixPermissions: isLocked ? 0 : 0o600], ofItemAtPath: url.path)
    }

    /// A list that can't be read for a moment may be fine: it isn't moved, nothing is saved over it, and what is new waits beside it.
    func testAListThatCannotBeReadNowIsLeftAlone() throws {
        let first = launchPaused()
        let bytes = try pause("half.zip", in: first)
        first.list(try item("done.pdf", personal))
        first.saveFinishedDownloads()
        let lists = [pausedURL, listURL], saved = try lists.map { try Data(contentsOf: $0) }
        func others() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".json.") }.sorted() }
        try lists.forEach { try lock($0) }
        var newBytes: [URL] = []
        // Two launches in a row.
        for number in 1...2 {
            let center = launchPaused()
            XCTAssertEqual(Set(names(center)), number == 1 ? [] : ["new1.zip", "new1.pdf"])
            center.list(try item("new\(number).pdf", personal))
            center.saveFinishedDownloads()
            newBytes.append(try pause("new\(number).zip", in: center))
            center.prepareForTermination()
            XCTAssertTrue(newBytes.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "what is paused can be resumed")
        }
        XCTAssertEqual(try others(), ["Finished Downloads.json.next", "Paused Downloads.json.next"])
        try lists.forEach { try lock($0, false) }
        XCTAssertEqual(try lists.map { try Data(contentsOf: $0) }, saved)
        let all: Set = ["half.zip", "done.pdf", "new1.zip", "new1.pdf", "new2.zip", "new2.pdf"]
        for _ in 1...2 {
            let center = launchPaused()
            XCTAssertEqual(Set(names(center)), all)
            XCTAssertEqual(center.items.count, all.count, "each once")
            XCTAssertEqual(try others(), [])
        }
        XCTAssertTrue((newBytes + [bytes]).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    /// It is read again at the next save, or at quit. What was taken off the list meanwhile stays off.
    func testAListThatCanBeReadAgainIsSavedAgain() throws {
        for atQuit in [false, true] {
            let name = atQuit ? "at quit" : "at a save"
            let first = launchPaused()
            let bytes = try pause("half.zip", in: first)
            first.list(try item("done.pdf", personal))
            first.saveFinishedDownloads()
            try [pausedURL, listURL].forEach { try lock($0) }
            let center = launchPaused()
            center.list(try item("new.pdf", personal))
            center.list(try item("off.pdf", personal))
            center.saveFinishedDownloads()
            let dropped = try pause("dropped.zip", in: center)
            try [pausedURL, listURL].forEach { try lock($0, false) }
            if atQuit {
                center.prepareForTermination()
            } else {
                center.remove(try XCTUnwrap(center.items.first { $0.filename == "off.pdf" }))
                center.cancel(try XCTUnwrap(center.items.first { $0.filename == "dropped.zip" }))
                XCTAssertFalse(FileManager.default.fileExists(atPath: dropped.path))
            }
            let expected: Set = atQuit ? ["half.zip", "done.pdf", "new.pdf", "off.pdf", "dropped.zip"] : ["half.zip", "done.pdf", "new.pdf"]
            XCTAssertEqual(Set(names(center).filter { atQuit || $0 != "dropped.zip" }), expected, name)
            let next = launchPaused()
            XCTAssertEqual(Set(names(next)), expected, name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: bytes.path), name)
            next.items.forEach(next.cancel)
            next.clearInactive()
        }
    }

    /// No copy can be kept (a full disk): a damaged list waits as it is, and a clearing takes it and the bytes it names.
    func testAClearTakesADamagedListThatCouldNotBeCopied() throws {
        let bytes = try pause("half.zip", in: launchPaused())
        let damaged = try Data(contentsOf: pausedURL).dropLast(4)
        try damaged.write(to: pausedURL)
        // Nothing can be written where the copy and its note go.
        let copyURL = pausedURL.appendingPathExtension("bad")
        for place in [copyURL, copyURL.appendingPathExtension("parts")] {
            try FileManager.default.createDirectory(at: place.appendingPathComponent("full"), withIntermediateDirectories: true)
        }
        let center = launchPaused()
        let newBytes = try pause("new.zip", in: center)
        XCTAssertEqual(try Data(contentsOf: pausedURL), damaged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bytes.path))
        center.forgetFinished(profileID: personal.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bytes.path))
        XCTAssertFalse(String(decoding: try Data(contentsOf: pausedURL), as: UTF8.self).contains("half.zip"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newBytes.path))
        XCTAssertEqual(names(launchPaused()), ["new.zip"], "what is paused now is saved in its place")
    }

    /// Clearing while a list can't be read: read again then, or, if it still can't be, the list of finished ones goes.
    func testAClearReachesAListThatCouldNotBeRead() throws {
        for canBeReadAgain in [true, false] {
            let name = canBeReadAgain ? "read again" : "still not"
            let first = launchPaused()
            let bytes = try pause("half.zip", in: first)
            let workBytes = try pause("work half.zip", work, in: first)
            first.list(try item("mine.pdf", personal))
            first.list(try item("work.pdf", work))
            first.saveFinishedDownloads()
            try [pausedURL, listURL].forEach { try lock($0) }
            let center = launchPaused()
            if canBeReadAgain { try [pausedURL, listURL].forEach { try lock($0, false) } }
            center.forgetFinished(profileID: personal.id)
            XCTAssertEqual(Set(names(center)), canBeReadAgain ? ["half.zip", "work half.zip", "work.pdf"] : [], name)
            XCTAssertEqual(FileManager.default.fileExists(atPath: listURL.path), canBeReadAgain, name)
            center.profileWasDeleted(work.id)
            XCTAssertTrue(FileManager.default.fileExists(atPath: bytes.path), name)
            XCTAssertEqual(FileManager.default.fileExists(atPath: workBytes.path), !canBeReadAgain, name)
            center.list(try item("later.pdf", personal))
            center.saveFinishedDownloads()
            try lock(pausedURL, false)
            let next = launchPaused()
            XCTAssertTrue(names(next).contains("later.pdf"), "\(name): it is saved again")
            XCTAssertTrue(names(next).contains("half.zip"), "\(name): a clearing keeps what is paused")
            next.items.forEach(next.cancel)
            next.clearInactive()
            try? FileManager.default.removeItem(at: workBytes)
        }
    }

    /// The list was cut off inside a text, whose quote stays open: what it named, and what the copy before it named, are still found.
    func testBytesAreFoundAfterACutInsideAText() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Elsewhere"), withIntermediateDirectories: true)
        var bytes: [URL] = []
        for name in ["Elsewhere/first.zip", "second.zip", "third.zip"] {
            bytes.append(try pause(name, in: launchPaused()))
            let saved = try Data(contentsOf: pausedURL)
            XCTAssertTrue(String(decoding: saved, as: UTF8.self).hasSuffix("\"v1\"}]"))
            try saved.dropLast(4).write(to: pausedURL)
        }
        let center = launchPaused()
        XCTAssertTrue(bytes.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        center.forgetFinished(profileID: personal.id)
        XCTAssertFalse(bytes.contains { FileManager.default.fileExists(atPath: $0.path) })
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".bad") }
        XCTAssertEqual(left, [])
    }

    /// The copy has the addresses: it goes, also when it or the note of the kept bytes can't be read. The note waits for the next clear.
    func testAClearTakesACopyItCannotRead() throws {
        let bytes = try pause("half.zip", in: launchPaused())
        try Data(contentsOf: pausedURL).dropLast(4).write(to: pausedURL)
        let center = launchPaused(), copyURL = pausedURL.appendingPathExtension("bad"), partsURL = copyURL.appendingPathExtension("parts")
        let mode = try FileManager.default.attributesOfItem(atPath: partsURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try [copyURL, partsURL].forEach { try lock($0) }
        center.forgetFinished(profileID: personal.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copyURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bytes.path) && FileManager.default.fileExists(atPath: partsURL.path))
        try lock(partsURL, false)
        center.forgetFinished(profileID: personal.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bytes.path) || FileManager.default.fileExists(atPath: partsURL.path))
    }

    /// Only what Aere named, next to a download of the list, is ever deleted.
    func testOnlyKeptBytesAereNamedAreDeleted() throws {
        let outside = folder.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let target = outside.appendingPathComponent("target.zip")
        let others = [folder.appendingPathComponent("mine.zip"), folder.appendingPathComponent(".x.partial"), folder.appendingPathComponent(".x.zip.ABCDEF12.partial"),
                      folder.appendingPathComponent(".x.zip.abcdef1.partial"), folder.appendingPathComponent(".x.zip.abcdef12.rest.partial"),
                      folder.appendingPathComponent(".y.zip.abcdef12.PARTIAL"), folder.appendingPathComponent("x.zip.abcdef12.partial"),
                      outside.appendingPathComponent(".x.zip.abcdef12.partial"), target]
        for other in others { try Data("mine".utf8).write(to: other) }
        let link = folder.appendingPathComponent(".link.zip.abcdef12.partial")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let kept = folder.appendingPathComponent(".kept \u{e9}.zip.abcdef12.partial")
        try Data("half".utf8).write(to: kept)
        let dotted = "\(folder.path)/../\(outside.lastPathComponent)/.x.zip.abcdef12.partial"
        let inOtherCase = "\(folder.path.uppercased())/.kept \u{e9}.zip.abcdef12.partial"
        let paths = others.map(\.path) + [link.path, kept.path, dotted, inOtherCase, ".kept.abcdef12.partial"]
        let list = try paths.map { String(decoding: try JSONEncoder().encode(["destination": "\(folder.path)/x.zip", "partial": $0]), as: UTF8.self) }
        let damaged = Data("[{\"destination\":\"\(list.joined())".utf8)
        XCTAssertEqual(Set(DownloadCenter.keptBytes(namedIn: damaged)), [kept.path, link.path], "a link is found, and left alone when it comes to it")
        XCTAssertFalse([dotted, "\(folder.path)/./.x.zip.abcdef12.partial", ".x.zip.abcdef12.partial"].contains(where: DownloadCenter.isKeptBytesPath))
        try damaged.write(to: pausedURL)
        launchPaused().forgetFinished(profileID: personal.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertTrue(others.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    /// The names Aere gives are all accepted, also one made shorter.
    func testKeptBytesNamesAreRecognised() {
        for name in ["a", "résumé 1.tar.gz", "line\nbreak.zip", "\u{301}accent.zip", String(repeating: "é", count: 127)] {
            let file = DownloadCenter.partialURL(for: folder.appendingPathComponent(name), id: UUID())
            XCTAssertTrue(DownloadCenter.isPartialFileName(file.lastPathComponent), name)
            let rest = DownloadCenter.partialURL(for: folder.appendingPathComponent(name), id: UUID(), kind: "rest").lastPathComponent
            XCTAssertFalse(DownloadCenter.isPartialFileName(rest), name)
            XCTAssertTrue(DownloadCenter.isPartialFileName(rest, orRest: true), name)
        }
    }

    /// Only the beginning of a huge damaged list is looked through.
    func testOnlyTheBeginningOfAHugeDamagedListIsRead() {
        func entry(_ name: String) -> Data { Data("{\"destination\":\"/a/x\",\"partial\":\"/a/.\(name).abcdef12.partial\"}".utf8) }
        let found = DownloadCenter.keptBytes(namedIn: entry("first") + Data(count: DownloadCenter.mostDamagedBytesRead) + entry("last"))
        XCTAssertEqual(found, ["/a/.first.abcdef12.partial"])
    }

    /// A paused download can't be taken off the list (it is cancelled first), so what is saved of it stays as it is.
    func testTakingOthersOffTheListLeavesThePausedOnesSaved() throws {
        let center = try launch([record("a.pdf")])
        center.pausedStoreURL = pausedURL
        let paused = try item("half.zip", personal)
        paused.status = .paused
        paused.restartURL = paused.sourceURL
        center.list(paused)
        center.savePausedDownloads()
        let saved = try Data(contentsOf: pausedURL)
        let ids = center.takeOff(center.items)
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(names(center), ["half.zip"])
        XCTAssertEqual(try Data(contentsOf: pausedURL), saved)
        center.letGo(Set(ids))
        center.forgetFinished(profileID: personal.id)
        XCTAssertEqual(try Data(contentsOf: pausedURL), saved)
        center.cancel(paused)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pausedURL.path), "cancelled: saved at once")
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

    // MARK: A file the page hands over whole (the Save button on an open PDF)

    private func savePDF(_ center: DownloadCenter, _ text: String, name: String = "report.pdf") {
        center.save(Data(text.utf8), suggestedFilename: name, mimeType: "application/pdf", sourceURL: URL(string: "https://files.example/report"),
                    profile: personal, pageURL: URL(string: "https://files.example/"), pageTitle: "Report", over: nil)
    }

    private func settled(_ center: DownloadCenter) async { _ = await waitUntil { !center.items.contains { $0.status == .inProgress } } }

    func testASavedPDFIsADownloadLikeAnyOther() async throws {
        let center = try launch([])
        savePDF(center, "one")
        savePDF(center, "two", name: "report")
        await settled(center)
        XCTAssertEqual(names(center), ["report.pdf", "report (2).pdf"], "the type gives the ending, a taken name a number")
        XCTAssertEqual(center.items.map(\.status), [.finished, .finished])
        XCTAssertEqual(try center.items.map { try String(contentsOf: XCTUnwrap($0.destination), encoding: .utf8) }, ["one", "two"])
        XCTAssertFalse(center.items.contains { $0.canPause || $0.canRetry })
        let marks = try XCTUnwrap(center.items.first?.destination).resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        XCTAssertNotNil(marks, "marked as from the web")
        XCTAssertEqual(names(try launch()), ["report.pdf", "report (2).pdf"], "and still listed after a quit")
    }

    func testASavedPDFGoesWhereThePersonSaysOrNowhere() async throws {
        let center = try launch([])
        center.asksWhereToSave = { true }
        let old = try file("old.pdf", "old")
        var asked: [String] = []
        var answer: URL?
        center.savePanelPresenter = { request, _, choose in asked.append(request.suggestedFilename); choose(answer) }
        savePDF(center, "new")
        XCTAssertTrue(center.items.isEmpty, "Cancel in the panel saves nothing")
        answer = old
        savePDF(center, "new")
        await settled(center)
        XCTAssertEqual(asked, ["report.pdf", "report.pdf"])
        XCTAssertEqual(center.items.map(\.status), [.finished])
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "new", "the person chose to replace it")
    }

    func testAPDFThatCantBeWrittenSaysSoAndACancelledOneLeavesNothing() async throws {
        let center = try launch([])
        center.asksWhereToSave = { true }
        let missing = folder.appendingPathComponent("gone/report.pdf")
        center.savePanelPresenter = { _, _, choose in choose(missing) }
        savePDF(center, "text")
        await settled(center)
        XCTAssertEqual(center.items.first?.status.isFailure, true)
        center.asksWhereToSave = { false }
        savePDF(center, "text")
        let item = try XCTUnwrap(center.items.last)
        center.cancel(item)
        savePDF(center, "again")
        await settled(center)
        XCTAssertEqual(item.status, .cancelled)
        XCTAssertEqual(center.items.last?.status, .finished)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("report.pdf"), encoding: .utf8), "again")
        let alone = await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: self.folder.path))?.contains { $0.hasSuffix(".partial") } == false }
        XCTAssertTrue(alone, "nothing of the cancelled one is left")
    }
}
