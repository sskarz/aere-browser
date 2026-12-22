@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: a deleted backup that can't come back, goes for good while its Undo is still offered, or stays without anyone
/// saying so. The real `BackupCenter`, `BackupFiles` and folders; the Trash is a folder of the test.
final class BackupDeletionUnitTests: WindowTabsTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backups-\(UUID().uuidString)", isDirectory: true)
    private var root: URL { folder.appendingPathComponent("Backups", isDirectory: true) }
    private var trash: URL { folder.appendingPathComponent("Trash", isDirectory: true) }
    private var center: BackupCenter!
    private struct Refused: Error {}

    override func setUp() async throws {
        try await super.setUp()
        ItemUndo.seconds = 1000  // nothing is final before a test says so
        for url in [root, trash] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        center = BackupCenter()
        center.moveToTrash = { [trash] in try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) }
    }

    override func tearDownWithError() throws {
        ItemUndo.seconds = ItemUndo.standardSeconds
        UnitTestDefaults.remove([BackupCenter.notDeletedKey])
        center = nil
        try super.tearDownWithError()
        try? FileManager.default.removeItem(at: folder)
    }

    /// A whole backup, as the list reads it.
    @discardableResult
    private func makeBackup(daysAgo: Int, hour: Int = 12, keepUntil: Date? = nil) throws -> BackupListing {
        let calendar = Calendar(identifier: .iso8601)
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date().addingTimeInterval(-86_400)))!
        let date = day.addingTimeInterval(Double(hour) * 3600), name = BackupFiles.timestampName(date)
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let data = Data("a database".utf8)
        try data.write(to: url.appendingPathComponent(BackupFiles.databaseName))
        let manifest = BackupManifest(version: 1, appVersion: "1", created: date, schemaVersion: 1, counts: .init(spaces: 1, notes: 0, easels: 0),
                                      files: [.init(path: BackupFiles.databaseName, size: Int64(data.count), sha256: "")], keepUntil: keepUntil)
        try BackupManifest.encoder().encode(manifest).write(to: url.appendingPathComponent(BackupManifest.fileName))
        return try XCTUnwrap(BackupFiles.listBackups(in: root).first { $0.name == name })
    }

    private func take(_ listing: BackupListing) throws -> UUID {
        try XCTUnwrap(center.takeOff(listing, until: workspace.deletions, in: nil))
    }

    private func names(in folder: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
    private func listed() async -> [String] { await center.listed(in: root).map(\.name) }

    func testTheFolderGoesToTheTrashOnlyWhenTheUndoIsOver() async throws {
        let older = try makeBackup(daysAgo: 1), newer = try makeBackup(daysAgo: 0)
        let first = try take(newer)
        var list = await listed()
        XCTAssertEqual(list, [older.name], "off the list at once")
        XCTAssertEqual(names(in: root), [older.name, newer.name], "and not in the Trash yet")
        XCTAssertNil(try center.takeOff(newer, until: workspace.deletions, in: nil), "a list in another window")

        XCTAssertTrue(workspace.deletions.cancel(first))
        XCTAssertTrue(center.putBack(first))
        list = await listed()
        XCTAssertEqual(list, [newer.name, older.name])

        let second = try take(newer)
        workspace.deletions.finish(second)
        XCTAssertEqual(names(in: root), [older.name])
        XCTAssertEqual(names(in: trash), [newer.name])
        XCTAssertFalse(center.putBack(second))
    }

    func testQuittingDuringTheUndoMovesItToTheTrash() throws {
        let backup = try makeBackup(daysAgo: 0)
        _ = try take(backup)
        workspace.shutdown()
        XCTAssertEqual(names(in: root), [])
        XCTAssertEqual(names(in: trash), [backup.name])
        XCTAssertEqual(center.notDeleted, [])
    }

    /// After a crash the folder is where it was and nothing remembers the deletion.
    func testACrashDuringTheUndoLeavesItListed() async throws {
        let backup = try makeBackup(daysAgo: 0)
        _ = try take(backup)
        let next = await BackupCenter().listed(in: root)
        XCTAssertEqual(next.map(\.name), [backup.name])
    }

    func testOneTheTrashRefusesIsListedAgainAndThePersonIsTold() async throws {
        let backup = try makeBackup(daysAgo: 0)
        center.moveToTrash = { _ in throw Refused() }
        _ = try take(backup)
        workspace.shutdown()
        let list = await listed()
        XCTAssertEqual(list, [backup.name])
        XCTAssertEqual(center.notDeleted.count, 1, "no window is left to say it in: the next start does")
    }

    /// Two of one day, and more days than are kept: the pruning after a new backup deletes for good what it doesn't keep.
    func testPruningLeavesOneAloneWhoseUndoIsOffered() async throws {
        let morning = try makeBackup(daysAgo: 0, hour: 8), evening = try makeBackup(daysAgo: 0, hour: 20), old = try makeBackup(daysAgo: 400)
        for day in 1...12 { try makeBackup(daysAgo: day * 7) }
        let takenOff = BackupsTakenOff()
        for name in [evening.name, old.name] { takenOff.insert(name) }
        let removed = BackupFiles.rotate(in: root, protected: [], takenOff: takenOff)
        XCTAssertFalse(removed.contains(evening.name) || removed.contains(old.name))
        XCTAssertTrue(names(in: root).isSuperset(of: [evening.name, old.name]), "Undo brings them back")
        XCTAssertTrue(names(in: root).contains(morning.name), "the one deleted doesn't take the day from the one that is left")
        takenOff.removeAll()
        XCTAssertTrue(Set(BackupFiles.rotate(in: root, protected: [])).isSuperset(of: [morning.name, old.name]))
    }

    /// Bug class (play-test 2026-12-21): the card before the first sync promises that this Mac's Spaces can be had back, and the next
    /// backup of that day took the promised one's place.
    func testOneMadeBeforeSyncOutlivesTheNextOnesOfItsDayUntilItsTimeIsUp() throws {
        let until = Date().addingTimeInterval(3600)
        let promised = try makeBackup(daysAgo: 0, hour: 8, keepUntil: until)
        XCTAssertEqual(try XCTUnwrap(promised.manifest?.keepUntil).timeIntervalSince(until), 0, accuracy: 1)
        let ordinary = try makeBackup(daysAgo: 0, hour: 9), newest = try makeBackup(daysAgo: 0, hour: 20)
        XCTAssertEqual(BackupFiles.rotate(in: root, protected: [], maxBytes: 1), [ordinary.name], "nor does it go to make room")
        XCTAssertEqual(names(in: root), [promised.name, newest.name])
        XCTAssertEqual(BackupFiles.rotate(in: root, protected: [], now: until.addingTimeInterval(1)), [promised.name])
    }

    func testOneThatWaitsToBeRestoredIsNotDeleted() async throws {
        let backup = try makeBackup(daysAgo: 0), marker = root.appendingPathComponent(BackupFiles.pendingMarkerName)
        let request = Data(#"{"backup":"\#(backup.name)","requested":0}"#.utf8)
        try request.write(to: marker)
        XCTAssertThrowsError(try center.takeOff(backup, until: workspace.deletions, in: nil)) { XCTAssertEqual($0 as? BackupError, .waitingToRestore) }
        try FileManager.default.removeItem(at: marker)
        // Picked in another window while the Undo was offered here.
        let id = try take(backup)
        try request.write(to: marker)
        workspace.deletions.finish(id)
        XCTAssertTrue(names(in: root).contains(backup.name))
        let list = await listed()
        XCTAssertEqual(list, [backup.name])
    }

    /// A backup that was just deleted can't be restored from a list that still shows it.
    func testOneTakenOffCannotBeRestored() async throws {
        let backup = try makeBackup(daysAgo: 0)
        _ = try take(backup)
        let answer = await center.requestRestore(of: backup)
        guard case .failure(.notFound) = answer else { return XCTFail("\(answer)") }
        XCTAssertNil(BackupCenter.pendingRestoreName(in: root))
    }

    func testOneThatIsGoneAnywayMakesNoTrouble() throws {
        let backup = try makeBackup(daysAgo: 0), id = try take(backup)
        try FileManager.default.removeItem(at: backup.url)
        workspace.deletions.finish(id)
        XCTAssertEqual(center.notDeleted, [])
        XCTAssertThrowsError(try center.takeOff(backup, until: workspace.deletions, in: nil))
    }
}
