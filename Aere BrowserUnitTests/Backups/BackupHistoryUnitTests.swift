@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class (security audit DA-1): what Clear History took is still in the backups, or a backup is broken, or loses more, by
/// taking it out. Real databases, folders and `ditto`.
final class BackupHistoryUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("backup-history-\(UUID().uuidString)", isDirectory: true)
    private var root: URL { folder.appendingPathComponent("Backups", isDirectory: true) }
    private var storage: URL { folder.appendingPathComponent("Storage", isDirectory: true) }
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private var profile = UUID()
    private let other = UUID()
    private var store: AereStore?

    override func setUp() async throws {
        try await super.setUp()
        for url in [root, storage] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    }

    // (Not the async one: after a failed check it waits for a main thread that is blocked.)
    override func tearDownWithError() throws {
        store?.close()
        store = nil
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    private func day(_ days: Double) -> Date { now.addingTimeInterval(days * 86_400) }

    /// A copy of a database with pages of three sites, of today and of ten days ago, and a row of the Privacy Report.
    private func makeDatabase(at url: URL) async throws -> DatabaseSnapshotInfo {
        if let store { return try await store.snapshot(to: url).get() }
        let (store, snapshot) = try await AereStore.open(at: storage.appendingPathComponent("live.sqlite"))
        self.store = store
        profile = try XCTUnwrap(snapshot.profiles.first?.id)
        for number in 0..<400 {
            store.recordVisit(profileID: profile, url: URL(string: "https://news.quagga.test/marmot/\(number)")!, title: "quagga marmot \(number)", at: day(-10))
        }
        store.recordVisit(profileID: profile, url: URL(string: "https://kept.test/zebra.test")!, title: "Kept", at: day(-10))
        store.recordVisit(profileID: profile, url: URL(string: "https://zebra.test/today")!, title: "zebra today", at: day(-0.1))
        store.addPrivacyReportCounts([.init(profileID: profile, day: PrivacyReportRecorder.dayString(day(-10)), site: "quagga.test", tracker: "ads.test"): 3])
        return try await store.snapshot(to: url).get()
    }

    private func makeBackup(at date: Date) async throws -> BackupListing {
        let name = BackupFiles.timestampName(date), partial = root.appendingPathComponent(name + ".partial", isDirectory: true)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let info = try await makeDatabase(at: partial.appendingPathComponent(BackupFiles.databaseName))
        let names = [profile.uuidString: ["http://jira.quagga": day(-10).timeIntervalSinceReferenceDate, "http://wiki.acme": day(-0.1).timeIntervalSinceReferenceDate],
                     other.uuidString: ["http://jira.quagga": 1.0]]
        let settings = try PropertyListSerialization.data(fromPropertyList: [OpenedNameAddresses.defaultsKey: names, "aere.theme": "ink"], format: .xml, options: 0)
        return try BackupFiles.finishBackup(partial: partial, final: root.appendingPathComponent(name, isDirectory: true), storage: .init(pictures: storage, protected: storage),
                                            settingsPlist: settings, snapshot: info, appVersion: "1", now: date)
    }

    private func pages(in folder: URL) throws -> Set<String> {
        // (A copy: opening it to write would change the file.)
        let copy = storage.appendingPathComponent("\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: folder.appendingPathComponent(BackupFiles.databaseName), to: copy)
        let db = try SQLiteConnection(url: copy)
        defer { db.close() }
        return Set(try db.rows("SELECT url FROM history") { $0.string(0) }.map { URL(string: $0)?.host() ?? "" })
    }

    private func openedNames(in folder: URL) throws -> [String: [String: Double]] {
        let data = try Data(contentsOf: folder.appendingPathComponent(BackupFiles.settingsName))
        let settings = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(settings["aere.theme"] as? String, "ink")
        return settings[OpenedNameAddresses.defaultsKey] as? [String: [String: Double]] ?? [:]
    }

    private func isCompressed(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_flags & UInt32(UF_COMPRESSED) != 0
    }

    private func clear(_ pages: HistoryClearing.Pages, at date: Date? = nil) -> Bool {
        BackupFiles.clear(.init(profileID: profile, pages: pages, date: date ?? now), inAllUnder: root, takenOff: .init())
    }

    func testTheDatabaseTakesLessSpaceAndComesBackAsAPlainFile() async throws {
        let backup = try await makeBackup(at: now), database = backup.url.appendingPathComponent(BackupFiles.databaseName)
        XCTAssertTrue(isCompressed(database))
        var info = stat()
        XCTAssertEqual(stat(database.path, &info), 0)
        XCTAssertLessThan(Int64(info.st_blocks) * 512, info.st_size)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: backup.url.path)),
                       [BackupFiles.databaseName, BackupFiles.settingsName, BackupManifest.fileName])
        XCTAssertNoThrow(try BackupFiles.verify(backup.url))

        // (Pictures and what only Aere reads are in two places.)
        let live = folder.appendingPathComponent("Live", isDirectory: true), pictures = folder.appendingPathComponent("Pictures", isDirectory: true)
        for place in [live, pictures] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        _ = try BackupFiles.restore(backup: backup.url, storage: .init(pictures: pictures, protected: live), backupsRoot: root, now: now)
        XCTAssertFalse(isCompressed(live.appendingPathComponent(BackupFiles.databaseName)))
        XCTAssertEqual(try pages(in: live), ["news.quagga.test", "kept.test", "zebra.test"])
        XCTAssertTrue(isCompressed(database), "the backup is as it was")
    }

    /// Backups made before they were compressed.
    func testAPlainBackupIsStillGoodAndLosesTheHistoryToo() async throws {
        let backup = try await makeBackup(at: now), database = backup.url.appendingPathComponent(BackupFiles.databaseName)
        let plain = try Data(contentsOf: database)
        try FileManager.default.removeItem(at: database)
        try plain.write(to: database)
        XCTAssertFalse(isCompressed(database))
        XCTAssertNoThrow(try BackupFiles.verify(backup.url))
        XCTAssertTrue(clear(.since(nil)))
        XCTAssertNoThrow(try BackupFiles.verify(backup.url))
        XCTAssertEqual(try pages(in: backup.url), [])
    }

    func testClearingEverythingLeavesNoTraceOfIt() async throws {
        let backup = try await makeBackup(at: now)
        XCTAssertTrue(clear(.since(nil)))
        XCTAssertEqual(try pages(in: backup.url), [])
        let bytes = try Data(contentsOf: backup.url.appendingPathComponent(BackupFiles.databaseName))
        for word in ["quagga", "zebra", "marmot"] { XCTAssertNil(bytes.range(of: Data(word.utf8)), "“\(word)” is still in the file") }
        XCTAssertEqual(try openedNames(in: backup.url), [other.uuidString: ["http://jira.quagga": 1]], "another profile's stay")
        let manifest = try BackupFiles.verify(backup.url)
        XCTAssertEqual(manifest.created, backup.manifest?.created)
        XCTAssertEqual(manifest.counts, backup.manifest?.counts)
        XCTAssertEqual(BackupFiles.listBackups(in: root).map(\.name), [backup.name])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [backup.name], "nothing is left beside it")
        XCTAssertTrue(isCompressed(backup.url.appendingPathComponent(BackupFiles.databaseName)))
    }

    func testOnlyTheRangeTheSiteAndTheProfileGo() async throws {
        let backup = try await makeBackup(at: now), older = try await makeBackup(at: day(-5))
        let before = try BackupManifest.encoder().encode(BackupFiles.readManifest(older.url))
        XCTAssertTrue(clear(.since(day(-1))))
        XCTAssertEqual(try pages(in: backup.url), ["news.quagga.test", "kept.test"])
        XCTAssertEqual(Set(try XCTUnwrap(try openedNames(in: backup.url)[profile.uuidString]).keys), ["http://jira.quagga"])
        XCTAssertEqual(try BackupManifest.encoder().encode(BackupFiles.readManifest(older.url)), before, "made before the range")

        XCTAssertTrue(clear(.site("quagga.test")))
        XCTAssertEqual(try pages(in: backup.url), ["kept.test"])
        XCTAssertNoThrow(try BackupFiles.verify(backup.url))
        XCTAssertTrue(BackupFiles.clear(.init(profileID: other, pages: .since(nil), date: now), inAllUnder: root, takenOff: .init()))
        XCTAssertEqual(try pages(in: backup.url), ["kept.test"])
    }

    /// Aere quit before it was done, and a day later it goes on: what was visited or imported since stays, old visits too.
    func testABackupMadeAfterTheClearingStaysAsItIs() async throws {
        let backup = try await makeBackup(at: now)
        XCTAssertTrue(clear(.since(nil), at: day(-1)))
        XCTAssertEqual(try pages(in: backup.url), ["news.quagga.test", "kept.test", "zebra.test"])
        XCTAssertEqual(try BackupFiles.verify(backup.url), backup.manifest)
    }

    /// Otherwise it is tried again at every start.
    func testAFolderSetAsideThatIsNoDatabaseCountsAsDone() throws {
        let replaced = root.appendingPathComponent(BackupFiles.replacedPrefix + BackupFiles.timestampName(day(-2)), isDirectory: true)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
        let junk = Data(repeating: 7, count: 8192), database = replaced.appendingPathComponent(BackupFiles.databaseName)
        try junk.write(to: database)
        XCTAssertTrue(clear(.since(nil)))
        XCTAssertEqual(try Data(contentsOf: database), junk)
    }

    /// (Sync) What is open on the person's other devices is in no backup, and goes from what a restore set aside.
    func testWhatIsOpenOnOtherDevicesIsNotKept() async throws {
        _ = try await makeBackup(at: day(-1))
        let store = try XCTUnwrap(store)
        func record(_ name: String, _ field: String, _ value: String) -> SyncRecord {
            var payload = SyncPayload()
            payload.set(field, value, SyncStamp(ms: 1, mac: "A"))
            return SyncRecord(name: name, localID: "A", payload: payload)
        }
        store.saveSync([record(SyncKind.mac.recordName("A"), SyncTabFields.tabs[0], "https://wombat.test/"), record(SyncKind.space.recordName("B"), "name", "Garden")])
        func holds(_ word: String, _ folder: URL) throws -> Bool {
            try Data(contentsOf: folder.appendingPathComponent(BackupFiles.databaseName)).range(of: Data(word.utf8)) != nil
        }
        let backup = try await makeBackup(at: now)
        XCTAssertFalse(try holds("wombat", backup.url))
        XCTAssertTrue(try holds("Garden", backup.url))
        XCTAssertNoThrow(try BackupFiles.verify(backup.url))
        let kept = await store.syncRecords()
        XCTAssertEqual(kept.count, 2, "only the copy forgets them")

        // As a restore sets it aside: the file Aere worked with.
        let replaced = root.appendingPathComponent(BackupFiles.replacedPrefix + BackupFiles.timestampName(day(-2)), isDirectory: true)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
        let live = try SQLiteConnection(url: storage.appendingPathComponent("live.sqlite"))
        try live.execute("VACUUM INTO '\(replaced.appendingPathComponent(BackupFiles.databaseName).path)'")
        live.close()
        XCTAssertTrue(try holds("wombat", replaced))
        XCTAssertTrue(clear(.site("nowhere.test")))
        XCTAssertFalse(try holds("wombat", replaced))
        XCTAssertTrue(try holds("Garden", replaced))
    }

    /// (2026-12-26) What tabs saved of sent forms before `SavedTabState`: from a backup and from what a restore set aside, once.
    func testWhatTabsSavedOfFormsGoes() async throws {
        let word = "wombat", good = try await makeBackup(at: day(-1))
        let state = Data([0, 0, 0, 2]) + (try PropertyListSerialization.data(fromPropertyList: ["SessionHistory": ["SessionHistoryEntries": [
            ["SessionHistoryEntryURL": "https://kept.test/", "SessionHistoryEntryData": Data(word.utf8)]]]], format: .binary, options: 0))
        let live = try SQLiteConnection(url: storage.appendingPathComponent("live.sqlite"))
        try live.run("INSERT INTO archived_tabs(id, profile_id, url, title, interaction_state, archived_at, last_active_at) VALUES (?, ?, 'https://kept.test/', 'Kept', ?, 1, 1)",
                     [.uuid(UUID()), .uuid(profile), .optionalBlob(state)])
        let backup = try await makeBackup(at: now), replaced = root.appendingPathComponent(BackupFiles.replacedPrefix + BackupFiles.timestampName(day(-2)), isDirectory: true)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
        try live.execute("VACUUM INTO '\(replaced.appendingPathComponent(BackupFiles.databaseName).path)'")
        live.close()
        let folders = [backup.url, replaced]
        func bytes(_ folder: URL) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(BackupFiles.databaseName)) }
        for folder in folders { XCTAssertNotNil(try bytes(folder).range(of: Data(word.utf8))) }

        XCTAssertTrue(BackupFiles.cleanSavedTabs(inAllUnder: root, takenOff: .init(), now: now))
        for folder in folders {
            let kept = try bytes(folder)
            XCTAssertNil(kept.range(of: Data(word.utf8)))
            XCTAssertNotNil(kept.range(of: Data("SessionHistoryEntryURL".utf8)), "the tab keeps its list")
            XCTAssertEqual(try pages(in: folder), ["news.quagga.test", "kept.test", "zebra.test"])
        }
        XCTAssertNoThrow(try BackupFiles.verify(backup.url))
        XCTAssertTrue(isCompressed(backup.url.appendingPathComponent(BackupFiles.databaseName)))
        XCTAssertEqual(try BackupFiles.verify(good.url), good.manifest, "one without such a tab stays as it is")
        let before = try folders.map(bytes)
        XCTAssertTrue(BackupFiles.cleanSavedTabs(inAllUnder: root, takenOff: .init(), now: now))
        XCTAssertEqual(try folders.map(bytes), before, "once")
    }

    /// The next backup must not get the words of cleared pages from the search index.
    func testABackupMadeAfterClearingHasNoneOfItsWords() async throws {
        _ = try await makeBackup(at: day(-1))
        await (try XCTUnwrap(store)).deleteHistory(profileID: profile, since: nil)
        let next = try await makeBackup(at: now)
        let bytes = try Data(contentsOf: next.url.appendingPathComponent(BackupFiles.databaseName))
        XCTAssertNil(bytes.range(of: Data("marmot".utf8)))
    }

    /// What a restore set aside: no manifest, removed 30 days after its date.
    func testWhatARestoreSetAsideLosesItAndKeepsItsDate() async throws {
        let replaced = root.appendingPathComponent(BackupFiles.replacedPrefix + BackupFiles.timestampName(day(-2)), isDirectory: true)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
        _ = try await makeDatabase(at: replaced.appendingPathComponent(BackupFiles.databaseName))
        try FileManager.default.setAttributes([.modificationDate: day(-2)], ofItemAtPath: replaced.path)
        XCTAssertTrue(clear(.since(nil)))
        XCTAssertEqual(try pages(in: replaced), [])
        let date = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: replaced.path)[.modificationDate] as? Date)
        XCTAssertEqual(date.timeIntervalSince(day(-2)), 0, accuracy: 1)
    }

    /// Its name says a time in the zone the Mac was in: hours ahead of now after a flight.
    func testWhatARestoreSetAsideInAnotherTimeZoneLosesItToo() async throws {
        let replaced = root.appendingPathComponent(BackupFiles.replacedPrefix + BackupFiles.timestampName(day(0.6)), isDirectory: true)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
        _ = try await makeDatabase(at: replaced.appendingPathComponent(BackupFiles.databaseName))
        try FileManager.default.setAttributes([.modificationDate: day(-0.01)], ofItemAtPath: replaced.path)
        XCTAssertTrue(clear(.since(nil)))
        XCTAssertEqual(try pages(in: replaced), [])
    }

    /// Aere quit in the middle of a backup: its folder holds the database, and nothing lists it.
    func testABackupThatNeverGotDoneGoesAndOneBeingWrittenStays() throws {
        let old = root.appendingPathComponent(BackupFiles.timestampName(day(-1)) + ".partial", isDirectory: true)
        let new = root.appendingPathComponent(BackupFiles.timestampName(now) + ".partial", isDirectory: true)
        for (folder, date) in [(old, day(-1)), (new, day(0.001))] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // (Written to after the clearing: what counts is when it began.)
            try FileManager.default.setAttributes([.creationDate: date, .modificationDate: day(0.002)], ofItemAtPath: folder.path)
        }
        XCTAssertTrue(clear(.since(nil)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
    }

    /// A new checksum must not make a damaged backup look sound.
    func testADamagedBackupStaysAsItIs() async throws {
        let backup = try await makeBackup(at: now), database = backup.url.appendingPathComponent(BackupFiles.databaseName)
        var bytes = try Data(contentsOf: database)
        bytes[bytes.count - 1] ^= 0xFF
        try FileManager.default.removeItem(at: database)
        try bytes.write(to: database)
        XCTAssertTrue(clear(.since(nil)), "not tried again at every start")
        XCTAssertEqual(try Data(contentsOf: database), bytes)
        XCTAssertThrowsError(try BackupFiles.verify(backup.url))
    }

    func testOneThatWentMeanwhileIsNotPutBack() async throws {
        let backup = try await makeBackup(at: now), other = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: backup.url)
        XCTAssertFalse(BackupsTakenOff().swap(backup.url, with: other))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.url.path))
    }
}
