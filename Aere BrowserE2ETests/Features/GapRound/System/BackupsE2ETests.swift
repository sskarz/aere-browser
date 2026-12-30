@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Gap round 2026-12-10) Local profile backups: Back Up Now, the restore card, the swap at the next launch, refusing
/// damaged backups, rotation and consistency while writes stream in. See `docs/features/system-2026-12-10.md` section 2.
///
/// The app controller makes the `SystemServices` calls itself (`storeWillOpen` before the store opens, `workspaceDidOpen`
/// once the workspace exists, `willClose` at the end of a session): these tests go through that real path and never call
/// the hooks themselves.
@MainActor
final class BackupsE2ETests: AereE2ETestCase {
    private var temporaryFolders: [URL] = []

    override func setUpWithError() throws {
        BackupCenter.shared.resetForTests()   // what an earlier class left; the session below configures it afresh
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        try super.tearDownWithError()
        BackupCenter.shared.resetForTests()
        for folder in temporaryFolders { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Helpers

    private func root(_ id: UUID) -> URL { URL(fileURLWithPath: "/tmp/aere-uitest-\(id.uuidString)", isDirectory: true) }
    private var backupsDirectory: URL { app.launchOptions.isolatedStorageRoot.appendingPathComponent("Backups", isDirectory: true) }

    /// Starts (or restarts, keeping the storage) a session. The app controller applies a pending restore before the
    /// database opens and tells the services when the workspace exists; a second `workspaceDidOpen` (as a stray caller
    /// might make) must change nothing.
    @discardableResult
    private func launch(_ id: UUID, _ arguments: [String] = []) -> NSWindow {
        let preserve = app.launchOptions.storageID == id.uuidString
        teardownSession(removeStorage: !preserve)
        let window = startSession(arguments: arguments + ["--ui-testing-storage-id=\(id.uuidString)"])
        SystemServices.workspaceDidOpen(app, arguments: arguments)   // idempotent per workspace
        return window
    }

    /// The notice the first window shows after a launch-time restore (the app shows it on the turn after the window
    /// appears, #1223).
    private func shownNotice(in window: NSWindow) async -> BackupNoticeCard? {
        _ = await driver.waitForCondition(timeout: 3) { self.notice(in: window) != nil }
        return notice(in: window)
    }

    private func backUp(_ now: Date = Date()) async throws -> BackupListing {
        switch await BackupCenter.shared.performBackup(now: now) {
        case .success(let listing): return listing
        case .failure(let error):
            XCTFail("Backup failed: \(error)")
            throw error
        }
    }

    private func waitForStore(_ condition: @escaping @Sendable (AereStore) async -> Bool) async throws {
        let store = try XCTUnwrap(app.store)
        let done = await waitUntilAsync(timeout: 8) { await condition(store) }
        XCTAssertTrue(done, "The store should have the change")
    }

    private func notice(in window: NSWindow) -> BackupNoticeCard? {
        driver.findView(identifier: "aere.backupNoticeCard", in: window) as? BackupNoticeCard
    }

    private func sleep(_ seconds: TimeInterval) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

    private func writePendingMarker(_ name: String, in folder: URL) throws {
        let json = #"{"backup":"\#(name)","requested":0}"#
        try json.data(using: .utf8)!.write(to: folder.appendingPathComponent(BackupFiles.pendingMarkerName))
    }

    private func editManifest(_ folder: URL, _ edit: (inout BackupManifest) -> Void) throws {
        var manifest = try BackupFiles.readManifest(folder)
        edit(&manifest)
        try BackupManifest.encoder().encode(manifest).write(to: folder.appendingPathComponent(BackupManifest.fileName))
    }

    /// (Security audit DA-1) What a restore set aside goes after 30 days; a younger one stays.
    func testRotationRemovesReplacedFoldersAfterThirtyDays() throws {
        let folder = backupsDirectory
        let base = baseDate()
        let old = folder.appendingPathComponent("Replaced-2026-10-01-000000")
        let young = folder.appendingPathComponent("Replaced-2026-12-07-000000")
        for (url, days) in [(old, 40.0), (young, 2.0)] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
        }
        BackupFiles.rotate(in: folder, protected: [], now: base)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: young.path))
    }

    private func baseDate() -> Date {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 9; parts.hour = 12
        return Calendar(identifier: .iso8601).date(from: parts)!
    }

    // MARK: The user story

    /// Make Spaces / a note / an Easel picture / a setting → Back Up Now → change things → Restore… (guarded press, the
    /// card checks it) → nothing changes yet → relaunch → the backed-up state is back and the replaced data is kept.
    func testBackUpChangeRestoreAndRelaunchShowsTheBackedUpState() async throws {
        let id = UUID()
        var window = launch(id)
        var browser = try browser
        var workspace = try workspace
        let work = try workspace.createSpace(name: "Work", theme: .ink)
        let spacesBefore = workspace.spaces.map(\.name)
        XCTAssertEqual(BackupCenter.shared.statusText, "No backups yet")

        let noteID = try XCTUnwrap(browser.newNote())
        driver.typeKeys("Packing list", in: window)
        browser.flushNoteEdits()
        let easelID = try XCTUnwrap(browser.newEasel())
        let easel = try XCTUnwrap(workspace.items[easelID])
        let picture = Data((0..<4096).map { UInt8($0 % 251) })
        let pictureName = try XCTUnwrap(workspace.easelImages?.write(picture, profileID: easel.profileID, easelID: easelID, clipID: UUID()))
        workspace.easelImages?.drain()
        AereSettings.shared.setShowsEaselButton(false)
        try await waitForStore { store in await store.storedNotes().contains { $0.plainText == "Packing list" } }

        // Back Up Now.
        let listing = try await backUp()
        XCTAssertTrue(BackupCenter.shared.statusText.hasPrefix("Last backup: "), BackupCenter.shared.statusText)
        let manifest = try XCTUnwrap(listing.manifest)
        XCTAssertEqual(manifest.counts, .init(spaces: 2, notes: 1, easels: 1))
        XCTAssertEqual(manifest.schemaVersion, AereStore.schemaVersion)
        XCTAssertEqual(manifest.version, BackupManifest.currentVersion)
        XCTAssertNoThrow(try BackupFiles.verify(listing.url), "Every file matches its size and SHA-256")
        let paths = Set(manifest.files.map(\.path))
        XCTAssertTrue(paths.isSuperset(of: [BackupFiles.databaseName, BackupFiles.settingsName,
                                            "EaselImages/\(easel.profileID.uuidString)/\(easelID.uuidString)/\(pictureName)"]), "\(paths)")
        XCTAssertTrue(paths.allSatisfy(BackupFiles.isSafe(relativePath:)), "Only the five known roots are backed up")
        let exported = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: listing.url.appendingPathComponent(BackupFiles.settingsName)), format: nil) as? [String: Any]
        XCTAssertEqual(exported?[AereSettings.showEaselButtonKey] as? Bool, false, "Settings travel with the backup")
        XCTAssertNil(exported?[AereSettings.backupsAutomaticKey], "The backup switch itself is not restored")
        XCTAssertEqual(BackupFiles.folderNames, [EaselImageStore.folderName, CaptureStore.folderName, TabTitleFile.folderName])

        // Change things: rename, add a Space, more text, delete the Easel (and its pictures), flip the setting.
        try workspace.updateSpace(work.id, name: "Changed", theme: .ink, profileID: work.profileID)
        _ = try workspace.createSpace(name: "Extra", theme: .red)
        browser.selectTab(id: noteID)
        driver.typeKeys(" and more", in: window)
        browser.flushNoteEdits()
        workspace.deleteForGood(easelID)
        AereSettings.shared.setShowsEaselButton(true)
        try await waitForStore { store in
            let notes = await store.storedNotes()
            let easels = await store.storedEasels()
            return notes.contains { $0.plainText == "Packing list and more" } && easels.isEmpty
        }

        // Restore…: the list shows the backup; an early press on Restore is ignored; a later one schedules the swap.
        let presented = await BackupCenter.shared.presentRestoreCard()
        let card = try XCTUnwrap(presented)
        XCTAssertEqual(card.listings.map(\.name), [listing.name])
        XCTAssertTrue(BackupRestoreCard.rowTitle(listing).contains("2 Spaces, 1 note"), BackupRestoreCard.rowTitle(listing))
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupRow.0", in: window))
        XCTAssertEqual((driver.findView(identifier: "aere.backupRow.0", in: window) as? NSButton)?.accessibilityValue() as? String, "selected")
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupRestoreConfirm", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.backupRestoreCard", in: window), "A press inside the first 0.5 s is ignored")
        XCTAssertNil(BackupCenter.pendingRestoreName(in: backupsDirectory))
        await sleep(0.6)
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupRestoreConfirm", in: window))
        let scheduled = await driver.waitForCondition(timeout: 8) { self.notice(in: window) != nil }
        XCTAssertTrue(scheduled, "A card says the restore is scheduled")
        XCTAssertEqual(notice(in: window)?.titleLabel.stringValue, "Restore scheduled")
        XCTAssertEqual(BackupCenter.pendingRestoreName(in: backupsDirectory), listing.name)
        XCTAssertTrue(workspace.spaces.map(\.name).contains("Changed"), "Nothing changes in this session")
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupNoticeOK", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.backupNoticeCard", in: window))

        // Relaunch: the swap happens before the database opens.
        window = launch(id)
        browser = try self.browser
        workspace = try self.workspace
        XCTAssertEqual(workspace.spaces.map(\.name), spacesBefore)
        let restoredNote = workspace.items.values.first { $0.kind == .note }
        XCTAssertEqual(restoredNote?.id, noteID)
        let stored = try XCTUnwrap(app.store)
        let notes = await stored.storedNotes()
        XCTAssertEqual(notes.map(\.plainText), ["Packing list"], "The note is back as it was backed up")
        XCTAssertNotNil(workspace.items[easelID], "The deleted Sketchbook is back")
        let picturePath = root(id).appendingPathComponent("EaselImages/\(easel.profileID.uuidString)/\(easelID.uuidString)/\(pictureName)")
        XCTAssertEqual(try? Data(contentsOf: picturePath), picture, "…with its picture")
        XCTAssertFalse(AereSettings.shared.showsEaselButton, "…and the setting")
        let welcomeCard = await shownNotice(in: try mainWindow(of: browser))
        let welcome = try XCTUnwrap(welcomeCard, "The first window says what happened")
        XCTAssertEqual(welcome.titleLabel.stringValue, "Backup restored")
        XCTAssertTrue(welcome.messageLabel.stringValue.contains("Replaced-"), welcome.messageLabel.stringValue)
        XCTAssertNil(BackupCenter.pendingRestoreName(in: backupsDirectory), "A request is used once")

        // What she had before is kept, not deleted.
        let replaced = try FileManager.default.contentsOfDirectory(atPath: backupsDirectory.path).filter { $0.hasPrefix("Replaced-") }
        XCTAssertEqual(replaced.count, 1)
        let kept = backupsDirectory.appendingPathComponent(replaced[0])
        let oldDatabase = try SQLiteConnection(url: kept.appendingPathComponent(BackupFiles.databaseName))
        defer { oldDatabase.close() }
        let oldNames = try oldDatabase.rows("SELECT name FROM spaces") { $0.string(0) }
        XCTAssertTrue(oldNames.contains("Changed") && oldNames.contains("Extra"), "\(oldNames)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.appendingPathComponent(BackupFiles.settingsName).path))
        XCTAssertEqual(BackupFiles.listBackups(in: backupsDirectory).map(\.name), [listing.name], "The backup itself is still there")
        saveSnapshot(window: window, "backups-restored")
    }

    // MARK: Refusing damaged backups

    func testDamagedPartialAndNewerBackupsAreRefusedAndTheCurrentDataStaysPut() async throws {
        let id = UUID()
        var window = launch(id)
        var workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        let expected = workspace.spaces.map(\.name)
        let good = try await backUp()

        // Six damaged copies, each a valid folder name so they are listed (and could be named by a forged request).
        func copy(_ name: String) throws -> URL {
            let target = backupsDirectory.appendingPathComponent(name)
            try FileManager.default.copyItem(at: good.url, to: target)
            return target
        }
        let flip = try copy("2026-01-01-000001")
        var bytes = try Data(contentsOf: flip.appendingPathComponent(BackupFiles.databaseName))
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: flip.appendingPathComponent(BackupFiles.databaseName))
        let missing = try copy("2026-01-01-000002")
        try FileManager.default.removeItem(at: missing.appendingPathComponent(BackupFiles.settingsName))
        let partial = try copy("2026-01-01-000003")
        try FileManager.default.removeItem(at: partial.appendingPathComponent(BackupManifest.fileName))
        let newer = try copy("2026-01-01-000004")
        try editManifest(newer) { $0.schemaVersion = AereStore.schemaVersion + 5 }
        let traversal = try copy("2026-01-01-000005")
        try editManifest(traversal) { $0.files.append(.init(path: "../escape.txt", size: 1, sha256: "00")) }
        let rotten = try copy("2026-01-01-000006")
        let garbage = Data((0..<8192).map { UInt8(($0 &* 31) % 256) })
        try garbage.write(to: rotten.appendingPathComponent(BackupFiles.databaseName))
        try editManifest(rotten) { manifest in
            let index = manifest.files.firstIndex { $0.path == BackupFiles.databaseName }!
            manifest.files[index].size = Int64(garbage.count)
            manifest.files[index].sha256 = (try? BackupFiles.sha256(of: rotten.appendingPathComponent(BackupFiles.databaseName))) ?? ""
        }

        // The list: the damaged ones are greyed out; a checksum failure is found when Restore is pressed.
        let presented = await BackupCenter.shared.presentRestoreCard()
        let card = try XCTUnwrap(presented)
        func row(_ folder: URL) throws -> Int { try XCTUnwrap(card.listings.firstIndex { $0.name == folder.lastPathComponent }) }
        for folder in [missing, partial, newer, traversal] {
            let index = try row(folder)
            XCTAssertTrue(card.listings[index].isDamaged, folder.lastPathComponent)
            XCTAssertEqual((driver.findView(identifier: "aere.backupRow.\(index)", in: window) as? NSButton)?.accessibilityValue() as? String,
                           "damaged")
            XCTAssertFalse((driver.findView(identifier: "aere.backupRow.\(index)", in: window) as? NSButton)?.isEnabled ?? true)
        }
        XCTAssertFalse(card.listings[try row(flip)].isDamaged, "Same size: only the checksum can tell")
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupRow.\(try row(flip))", in: window))
        await sleep(0.6)
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupRestoreConfirm", in: window))
        let refused = await driver.waitForCondition(timeout: 8) {
            (self.driver.findView(identifier: "aere.backupRestoreStatus", in: window) as? NSTextField)?.stringValue.contains("checksum") == true
        }
        XCTAssertTrue(refused, "The card says the backup is damaged")
        XCTAssertNil(BackupCenter.pendingRestoreName(in: backupsDirectory), "No restore was scheduled")
        XCTAssertNotNil(driver.findView(identifier: "aere.backupRestoreCard", in: window))
        try browser.dismissOverlay()

        // A forged request for each (or a backup that passes the checksum but not the database check) is refused at
        // launch: the current data is untouched, nothing is moved aside, the first window says why.
        let cases: [(URL, String)] = [(flip, "checksum"), (missing, "incomplete"), (partial, "no manifest"), (newer, "newer version"),
                                      (traversal, "outside itself"), (rotten, "failed its check")]
        for (folder, reason) in cases {
            try writePendingMarker(folder.lastPathComponent, in: backupsDirectory)
            window = launch(id)
            workspace = try self.workspace
            let shownCard = await shownNotice(in: window)
            let shown = try XCTUnwrap(shownCard, "\(reason): a notice is shown")
            XCTAssertEqual(shown.titleLabel.stringValue, "Backup not restored")
            XCTAssertTrue(shown.messageLabel.stringValue.contains(reason), "\(reason): \(shown.messageLabel.stringValue)")
            XCTAssertTrue(shown.messageLabel.stringValue.contains("not changed"), shown.messageLabel.stringValue)
            XCTAssertEqual(workspace.spaces.map(\.name), expected, "\(reason): the current data is untouched")
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: backupsDirectory.path)
                .filter { $0.hasPrefix(BackupFiles.replacedPrefix) || $0.hasPrefix(BackupFiles.stagingPrefix) }
            XCTAssertEqual(leftovers, [], "\(reason): nothing was moved aside or left behind")
            XCTAssertNil(BackupCenter.pendingRestoreName(in: backupsDirectory), "\(reason): the request is consumed")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root(id).appendingPathComponent("escape.txt").path))

        // Hostile or stale requests: garbage, a path, a backup that rotation removed.
        for raw in ["not json", #"{"backup":"../../etc","requested":0}"#, #"{"backup":"2020-01-01-000000","requested":0}"#] {
            try raw.data(using: .utf8)!.write(to: backupsDirectory.appendingPathComponent(BackupFiles.pendingMarkerName))
            window = launch(id)
            let refused = await shownNotice(in: window)
            XCTAssertEqual(refused?.titleLabel.stringValue, "Backup not restored", raw)
            XCTAssertEqual(try self.workspace.spaces.map(\.name), expected, raw)
        }
    }

    // MARK: Rotation

    func testRotationKeepsSevenDailyFourWeeklyAndNeverTouchesOtherFolders() async throws {
        let id = UUID()
        launch(id)
        let calendar = Calendar(identifier: .iso8601)
        let base = baseDate()
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: -offset, to: base)! }
        // A folder that is not ours, an earlier Replaced-*, and a pending request: rotation leaves all three alone.
        let folder = backupsDirectory
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Replaced-2026-01-01-000000"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("my-own-notes"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("2020-01-01-000000"), withIntermediateDirectories: true)   // ours, old, no manifest
        try writePendingMarker("2020-01-01-000000", in: folder)

        let offsets = [49, 42, 35, 28, 21, 14, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]
        for offset in offsets { _ = try await backUp(day(offset)) }
        let kept = Set(BackupFiles.listBackups(in: folder).map(\.name))
        let expected = Set([0, 1, 2, 3, 4, 5, 6, 7, 14, 21, 28].map { BackupFiles.timestampName(day($0)) } + ["2020-01-01-000000"])
        XCTAssertEqual(kept, expected, "7 daily (Dec 3–9), the newest of each of the next 4 weeks (Dec 2, Nov 25, 18, 11), and the one a pending restore names")
        for name in ["Replaced-2026-01-01-000000", "my-own-notes", BackupFiles.pendingMarkerName] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name)
        }

        // Two in the same second get their own folders; a second press while one runs is refused, not queued.
        async let first = BackupCenter.shared.performBackup(now: day(0))
        async let second = BackupCenter.shared.performBackup(now: day(0))
        let results = await [first, second]
        let successes = results.compactMap { try? $0.get() }
        XCTAssertEqual(successes.count, 1)
        XCTAssertTrue(results.contains { if case .failure(.alreadyRunning) = $0 { true } else { false } })
        XCTAssertEqual(successes.first?.name, BackupFiles.timestampName(day(0)) + "-2", "The folder name was taken: a suffix, never an overwrite")
        let again = try await backUp(day(0))
        XCTAssertTrue(BackupFiles.listBackups(in: folder).contains { $0.name == again.name }, "Same day: only the newest of the day stays")

        // (Sync) The one made before the first sync says how long it stays, and a newer one of its day leaves it alone.
        let promised = try await BackupCenter.shared.performBackup(now: Date(), keepFor: 3600).get()
        let after = try await backUp()
        XCTAssertTrue(Set(BackupFiles.listBackups(in: folder).map(\.name)).isSuperset(of: [promised.name, after.name]))

        // The size cap drops the oldest first, never the newest, never a protected one.
        let items: [(name: String, date: Date, bytes: Int64)] = (0..<5).map { ("b\($0)", day($0), 100) }
        XCTAssertEqual(BackupFiles.namesToKeep(items, maxBytes: 250), ["b0", "b1"])
        XCTAssertEqual(BackupFiles.namesToKeep(items, protected: ["b4"], maxBytes: 250), ["b0", "b4"])
        XCTAssertEqual(BackupFiles.namesToKeep(items, maxBytes: 1), ["b0"], "The newest is always kept")
        XCTAssertEqual(BackupFiles.namesToKeep([], maxBytes: 1), [])
    }

    // MARK: Consistency while writes stream in

    func testABackupTakenWhileNotesStreamInIsAPointInTime() async throws {
        launch(UUID())
        let store = try XCTUnwrap(app.store)
        let profile = try workspace.profiles[0].id
        let pairs = 300
        let writer = Task { @MainActor in
            for _ in 0..<pairs {
                store.write("test pair") { db in
                    try db.transaction {
                        for _ in 0..<2 {
                            try db.run("INSERT INTO notes(id, profile_id, title, body, plain_text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                                       [.uuid(UUID()), .uuid(profile), .text("n"), .blob(Data("{}".utf8)), .text("n"), .date(Date()), .date(Date())])
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(3))
            }
        }
        try? await Task.sleep(for: .milliseconds(60))
        let base = baseDate()
        var counts: [Int] = []
        for index in 0..<5 {
            let day = Calendar(identifier: .iso8601).date(byAdding: .day, value: index - 5, to: base)!
            let listing = try await backUp(day)
            let database = try SQLiteConnection(url: listing.url.appendingPathComponent(BackupFiles.databaseName))
            defer { database.close() }
            XCTAssertEqual(try database.scalarString("PRAGMA integrity_check"), "ok")
            let notes = try database.scalarInt("SELECT COUNT(*) FROM notes")
            XCTAssertEqual(notes % 2, 0, "Pairs are written in one transaction: a snapshot never holds half of one")
            XCTAssertEqual(try database.scalarInt("SELECT COUNT(*) FROM notes_fts"), notes, "The index matches its table")
            XCTAssertEqual(listing.manifest?.counts.notes, notes, "The manifest describes this very snapshot")
            counts.append(notes)
        }
        XCTAssertEqual(counts, counts.sorted(), "Later backups never hold less")
        XCTAssertGreaterThan(counts[0], 0)
        XCTAssertLessThan(counts[0], pairs * 2, "The first backup was taken while the writer was still going")
        await writer.value
        store.flush()
        let last = try await backUp(Calendar(identifier: .iso8601).date(byAdding: .day, value: 1, to: baseDate())!)
        XCTAssertEqual(last.manifest?.counts.notes, pairs * 2)
    }

    // MARK: Automatic backups

    func testAutomaticBackupsRunOnlyWhenAskedAndStopWhenSwitchedOff() async throws {
        // Under tests nothing runs by itself.
        let id = UUID()
        launch(id)
        await sleep(0.8)
        XCTAssertEqual(BackupCenter.shared.automaticRuns, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupsDirectory.path), "No Backups folder without a flag or a press")

        // With a clock: one backup soon after launch, then the switch in Settings stops it. The flag also moves the folder.
        let elsewhere = URL(fileURLWithPath: "/tmp/aere-backups-test-\(UUID().uuidString)", isDirectory: true)
        temporaryFolders.append(elsewhere)
        launch(id, ["--backup-interval-seconds=1", "--backup-root=\(elsewhere.path)"])
        let ran = await driver.waitForCondition(timeout: 10) { !BackupFiles.listBackups(in: elsewhere).isEmpty }
        XCTAssertTrue(ran, "A backup is made by itself")
        XCTAssertGreaterThanOrEqual(BackupCenter.shared.automaticRuns, 1)
        // (The folder is there a moment before the status says so.)
        let said = await driver.waitForCondition(timeout: 10) { BackupCenter.shared.statusText.hasPrefix("Last backup") }
        XCTAssertTrue(said, BackupCenter.shared.statusText)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupsDirectory.path), "…in the folder the flag names")
        AereSettings.shared.setBackupsAutomatic(false)
        let runs = BackupCenter.shared.automaticRuns
        await sleep(2.5)
        XCTAssertEqual(BackupCenter.shared.automaticRuns, runs, "Switched off: no more")
        AereSettings.shared.setBackupsAutomatic(true)
        let resumed = await driver.waitForCondition(timeout: 6) { BackupCenter.shared.automaticRuns > runs }
        XCTAssertTrue(resumed, "Switched on again: it resumes")
        AereSettings.shared.setBackupsAutomatic(false)
        BackupCenter.shared.resetForTests()
    }

    // MARK: The card and Back Up Now, the way a user presses them

    func testRestoreCardEdgesAndBackUpNowFromSettings() async throws {
        let window = launch(UUID())
        let browser = try browser

        // No backups yet: an honest empty list; Return and Esc do nothing harmful.
        let shownEmpty = await BackupCenter.shared.presentRestoreCard()
        let empty = try XCTUnwrap(shownEmpty)
        XCTAssertTrue(empty.listings.isEmpty)
        XCTAssertFalse((driver.findView(identifier: "aere.backupEmptyLabel", in: window) as? NSTextField)?.isHidden ?? true)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.backupRestoreCard", in: window), "Esc closes the card")
        XCTAssertNil(BackupCenter.pendingRestoreName(in: backupsDirectory))

        // Back Up Now, as Settings calls it.
        XCTAssertEqual(SystemServices.backupStatusText, "No backups yet")
        let pane = AereSettingsPaneView(group: .general)
        let status = try XCTUnwrap(driver.findView(identifier: "aere.settings.backupStatusLabel", under: pane) as? NSTextField)
        XCTAssertEqual(status.stringValue, "No backups yet")
        SystemServices.backUpNow()
        let done = await driver.waitForCondition(timeout: 10) { BackupCenter.shared.lastBackupDate != nil && !BackupCenter.shared.isRunning }
        XCTAssertTrue(done)
        XCTAssertTrue(SystemServices.backupStatusText.hasPrefix("Last backup: "))
        XCTAssertEqual(status.stringValue, SystemServices.backupStatusText, "Settings, open all the while, shows it")
        XCTAssertEqual(BackupFiles.listBackups(in: backupsDirectory).count, 1)

        // Restore without choosing a row says so and schedules nothing; an outside click closes the card.
        let presented = await BackupCenter.shared.presentRestoreCard()
        let card = try XCTUnwrap(presented)
        XCTAssertEqual(card.listings.count, 1)
        await sleep(0.6)
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupRestoreConfirm", in: window))
        XCTAssertEqual((driver.findView(identifier: "aere.backupRestoreStatus", in: window) as? NSTextField)?.stringValue, "Pick a backup first.")
        XCTAssertNil(BackupCenter.pendingRestoreName(in: backupsDirectory))
        browser.dismissOverlay()

        // Private windows keep nothing, so they offer no list.
        let incognito = app.openIncognitoWindow()
        let privateCard = await BackupCenter.shared.presentRestoreCard(in: incognito)
        XCTAssertNil(privateCard)
        incognito.window?.close()
    }

    // MARK: QA round (#1222, #1223): the adversarial user

    private func day(_ offset: Int) -> Date { Calendar(identifier: .iso8601).date(byAdding: .day, value: -offset, to: baseDate())! }

    private func partials(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".partial") }
    }

    private func replacedFolders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backupsDirectory.path)) ?? []).filter { $0.hasPrefix(BackupFiles.replacedPrefix) }
    }

    /// Odd names, symlinks that point outside, a file nobody can read and a folder nobody can write to: a backup is
    /// either complete or absent, never contains what a link pointed at, and the next press works again.
    func testHostileFilesAndFailingDisksNeverLeaveHalfBackups() async throws {
        let id = UUID()
        launch(id)
        let storage = root(id)
        let outside = URL(fileURLWithPath: "/tmp/aere-backups-outside-\(UUID().uuidString)", isDirectory: true)
        temporaryFolders.append(outside)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = Data("TOP-SECRET-OUTSIDE".utf8)
        try secret.write(to: outside.appendingPathComponent("secret.txt"))
        let easelFolder = storage.appendingPathComponent("EaselImages/\(UUID().uuidString)/\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: easelFolder, withIntermediateDirectories: true)
        let oddName = "odd ' \" ü 😀 name.png"
        let oddBytes = Data((0..<500).map { UInt8($0 % 200) })
        try oddBytes.write(to: easelFolder.appendingPathComponent(oddName))
        try Data("x".utf8).write(to: easelFolder.appendingPathComponent(".DS_Store"))
        try fileManager.createSymbolicLink(at: easelFolder.appendingPathComponent("link.png"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try fileManager.createSymbolicLink(at: easelFolder.appendingPathComponent("linkdir"), withDestinationURL: outside)
        let captures = storage.appendingPathComponent("Captures/p", isDirectory: true)
        try fileManager.createDirectory(at: captures, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: captures.appendingPathComponent("ok.png"))

        let good = try await backUp(day(1))
        let relative = easelFolder.path.dropFirst(storage.path.count + 1)
        let paths = try XCTUnwrap(good.manifest).files.map(\.path)
        XCTAssertTrue(paths.contains("\(relative)/\(oddName)"), "A name with quotes, accents and an emoji travels: \(paths)")
        XCTAssertFalse(paths.contains { $0.contains("link") || $0.contains("secret") || $0.contains(".DS_Store") }, "\(paths)")
        for file in BackupFiles.regularFiles(under: good.url) {
            XCTAssertNotEqual(try Data(contentsOf: good.url.appendingPathComponent(file)), secret, "\(file) holds what a link pointed at")
        }
        XCTAssertNoThrow(try BackupFiles.verify(good.url))

        // A file nobody can read: the backup fails as a whole, leaves no .partial, says so, and the next press works.
        let locked = captures.appendingPathComponent("locked.png")
        try Data("nope".utf8).write(to: locked)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        let failed = await BackupCenter.shared.performBackup(now: day(0))
        guard case .failure = failed else { return XCTFail("An unreadable file must fail the backup, not skip it") }
        XCTAssertTrue(BackupCenter.shared.statusText.hasPrefix("Last backup failed"), BackupCenter.shared.statusText)
        XCTAssertEqual(partials(in: backupsDirectory), [])
        XCTAssertEqual(BackupFiles.listBackups(in: backupsDirectory).map(\.name), [good.name])
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)

        // A backup folder nobody can write to.
        try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backupsDirectory.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupsDirectory.path) }
        let refused = await BackupCenter.shared.performBackup(now: day(0))
        guard case .failure(.copyFailed) = refused else { return XCTFail("Expected copyFailed, got \(refused)") }
        XCTAssertFalse(BackupCenter.shared.isRunning)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupsDirectory.path)
        let recovered = try await backUp(day(0))
        XCTAssertTrue(BackupCenter.shared.statusText.hasPrefix("Last backup: "), BackupCenter.shared.statusText)
        XCTAssertEqual(Set(BackupFiles.listBackups(in: backupsDirectory).map(\.name)), [good.name, recovered.name])
    }

    /// Two profiles with pictures, a request made twice, a backup and a size-capped rotation before the relaunch,
    /// relaunching twice, and restoring again: the latest request wins, the request is used once, nothing is
    /// cross-wired between profiles, and every set-aside folder is kept.
    func testRestoreRequestsTwoProfilesRelaunchesAndPiledUpReplacedFolders() async throws {
        let id = UUID()
        var window = launch(id)
        var browser = try browser
        var workspace = try workspace
        let easel1 = try XCTUnwrap(browser.newEasel())
        let profile1 = try XCTUnwrap(workspace.items[easel1]).profileID
        let pic1 = Data(repeating: 0x11, count: 3000)
        let name1 = try XCTUnwrap(workspace.easelImages?.write(pic1, profileID: profile1, easelID: easel1, clipID: UUID()))
        let (profile2, space2) = try workspace.createProfileWithSpace(name: "Second")
        browser.switchToSpace(space2.id)
        let easel2 = try XCTUnwrap(browser.newEasel())
        XCTAssertEqual(workspace.items[easel2]?.profileID, profile2.id)
        let pic2 = Data(repeating: 0x22, count: 5000)
        let name2 = try XCTUnwrap(workspace.easelImages?.write(pic2, profileID: profile2.id, easelID: easel2, clipID: UUID()))
        workspace.easelImages?.drain()
        func picture(_ profile: UUID, _ easel: UUID, _ name: String) -> Data? {
            try? Data(contentsOf: root(id).appendingPathComponent("EaselImages/\(profile.uuidString)/\(easel.uuidString)/\(name)"))
        }
        let a = try await backUp(day(3))

        _ = try workspace.createSpace(name: "Later", theme: .red, profileID: profile2.id)
        let extra = try XCTUnwrap(workspace.easelImages?.write(Data(repeating: 0x33, count: 100), profileID: profile2.id, easelID: easel2, clipID: UUID()))
        workspace.easelImages?.drain()
        let b = try await backUp(day(2))
        _ = try workspace.createSpace(name: "Latest", theme: .blue, profileID: profile2.id)

        // Asked for A, then for B: the latest request wins. A backup made now (C) leaves the pending B alone.
        for listing in [a, b] {
            let result = await BackupCenter.shared.requestRestore(of: listing)
            XCTAssertNoThrow(try result.get())
        }
        XCTAssertEqual(BackupCenter.pendingRestoreName(in: backupsDirectory), b.name)
        let c = try await backUp(day(1))
        XCTAssertEqual(BackupCenter.pendingRestoreName(in: backupsDirectory), b.name, "A backup in between keeps the request")
        try await waitForStore { store in await store.storedEasels().count == 2 }

        window = launch(id)
        browser = try self.browser
        workspace = try self.workspace
        var names = workspace.spaces.map(\.name)
        XCTAssertTrue(names.contains("Later") && !names.contains("Latest"), "B is back: \(names)")
        XCTAssertEqual(Set(workspace.profiles.map(\.id)), [profile1, profile2.id])
        XCTAssertEqual(picture(profile1, easel1, name1), pic1)
        XCTAssertEqual(picture(profile2.id, easel2, name2), pic2, "Each profile keeps its own picture")
        XCTAssertNil(picture(profile1, easel2, name2), "…and nothing is in the other profile's folders")
        XCTAssertEqual(picture(profile2.id, easel2, extra), Data(repeating: 0x33, count: 100))
        let restoredCard = await shownNotice(in: window)
        XCTAssertEqual(restoredCard?.titleLabel.stringValue, "Backup restored")
        XCTAssertEqual(replacedFolders().count, 1)
        XCTAssertNil(BackupCenter.pendingRestoreName(in: backupsDirectory))

        // The request is used once: another relaunch changes nothing and says nothing.
        window = launch(id)
        await sleep(0.5)
        XCTAssertNil(notice(in: window), "No second notice")
        XCTAssertEqual(replacedFolders().count, 1)
        XCTAssertEqual(try self.workspace.spaces.map(\.name), names)

        // Restore A: its pictures only (the extra one is gone), and a second Replaced folder piles up beside the first.
        let againA = await BackupCenter.shared.requestRestore(of: a)
        XCTAssertNoThrow(try againA.get())
        window = launch(id)
        workspace = try self.workspace
        names = workspace.spaces.map(\.name)
        XCTAssertFalse(names.contains("Later"), "A is back: \(names)")
        XCTAssertNil(picture(profile2.id, easel2, extra))
        XCTAssertEqual(picture(profile2.id, easel2, name2), pic2)
        XCTAssertEqual(picture(profile1, easel1, name1), pic1)
        XCTAssertEqual(replacedFolders().count, 2, "Set-aside data is never replaced or deleted")

        // The cap drops A and keeps C and the one a request names; Replaced-* folders don't count and stay.
        let pendingB = await BackupCenter.shared.requestRestore(of: b)
        XCTAssertNoThrow(try pendingB.get())
        BackupFiles.rotate(in: backupsDirectory, protected: [c.name, b.name], maxBytes: 1)
        XCTAssertEqual(Set(BackupFiles.listBackups(in: backupsDirectory).map(\.name)), [b.name, c.name])
        XCTAssertEqual(replacedFolders().count, 2)
        XCTAssertEqual(BackupCenter.pendingRestoreName(in: backupsDirectory), b.name)
    }

    /// A backup whose settings.plist is hostile (wrong types, keys outside aere.*, the backup switch, a big value) and
    /// whose manifest was updated to match is still restored without harm: only `aere.*` keys come in, never `aere.backups.*`.
    func testAHostileSettingsFileCannotChangeAnythingButAereSettings() async throws {
        let id = UUID()
        launch(id)
        let paired = Data("[]".utf8)
        AereSettings.shared.defaults.set(paired, forKey: RemoteHost.devicesKey)
        let good = try await backUp(day(1))
        let kept = try XCTUnwrap(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: good.url.appendingPathComponent(BackupFiles.settingsName)), format: nil) as? [String: Any])
        XCTAssertNil(kept[RemoteHost.devicesKey], "the paired devices don't go into a backup")
        let hostile: [String: Any] = [
            RemoteHost.sharingKey: true, RemoteHost.devicesKey: Data("[{}]".utf8),
            AereSettings.sidebarWidthKey: "wide", AereSettings.aiEnabledKey: [1, 2, 3], AereSettings.backupsAutomaticKey: false,
            "evil.key": 1, "NSGlobalDomain": ["x": 1], "aere.huge": String(repeating: "x", count: 500_000),
            "aere.nested": ["a": [1, 2, ["b": Date()]]], AereSettings.showEaselButtonKey: "yes"]
        let data = try PropertyListSerialization.data(fromPropertyList: hostile, format: .xml, options: 0)
        let plist = good.url.appendingPathComponent(BackupFiles.settingsName)
        try data.write(to: plist)
        let hash = try BackupFiles.sha256(of: plist)
        try editManifest(good.url) { manifest in
            let index = manifest.files.firstIndex { $0.path == BackupFiles.settingsName }!
            manifest.files[index].size = Int64(data.count)
            manifest.files[index].sha256 = hash
        }
        let result = await BackupCenter.shared.requestRestore(of: good)
        XCTAssertNoThrow(try result.get())
        let window = launch(id)
        let restoredCard = await shownNotice(in: window)
        XCTAssertEqual(restoredCard?.titleLabel.stringValue, "Backup restored")
        let defaults = AereSettings.shared.defaults
        XCTAssertNil(defaults.object(forKey: "evil.key"), "Keys outside aere.* are ignored")
        XCTAssertNil(defaults.object(forKey: "NSGlobalDomain"))
        XCTAssertEqual(defaults.data(forKey: RemoteHost.devicesKey), paired, "the paired devices are as they are now")
        XCTAssertFalse(defaults.bool(forKey: RemoteHost.sharingKey))
        XCTAssertTrue(AereSettings.shared.backupsAutomatic, "The backup switch is not something a backup can turn off")
        XCTAssertEqual(AereSettings.shared.sidebarWidth, SidebarWidth.default, "A string where a number belongs reads as the default")
        XCTAssertFalse(AereSettings.shared.aiEnabled, "An array where a switch belongs reads as off")
        _ = try await backUp(day(0))   // the hostile values are exportable again (the plist round-trips)
        XCTAssertNoThrow(try self.workspace.createSpace(name: "Still works", theme: .ink))
    }

    /// Rotation and the "is a backup due" clock against folders a real disk can hold: a damaged folder dated later the
    /// same day, a backup dated in the future (clock set ahead once), a staging folder a crashed restore left; then the
    /// automatic clock really makes a backup, and a relaunch while a backup runs leaves no mess.
    func testDamagedSlotsFutureDatesStaleStagingAndARelaunchDuringABackup() async throws {
        let id = UUID()
        launch(id)
        let fileManager = FileManager.default
        let good = try await backUp(day(0))

        // Damaged, dated later the same day: it must not take the day's slot from the good one, and it is not deleted.
        let damaged = backupsDirectory.appendingPathComponent(BackupFiles.timestampName(day(0).addingTimeInterval(3600)))
        try fileManager.copyItem(at: good.url, to: damaged)
        try fileManager.removeItem(at: damaged.appendingPathComponent(BackupFiles.settingsName))
        try editManifest(damaged) { $0.created = day(0).addingTimeInterval(3600) }
        // A staging folder a crashed restore left (old) and one a restore is using right now (new).
        let oldStaging = backupsDirectory.appendingPathComponent(BackupFiles.stagingPrefix + "old", isDirectory: true)
        let newStaging = backupsDirectory.appendingPathComponent(BackupFiles.stagingPrefix + "new", isDirectory: true)
        for folder in [oldStaging, newStaging] { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }
        try fileManager.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: oldStaging.path)
        BackupFiles.rotate(in: backupsDirectory, protected: [], now: Date())
        XCTAssertTrue(fileManager.fileExists(atPath: good.url.path), "The good backup of the day survives a damaged neighbour")
        XCTAssertTrue(fileManager.fileExists(atPath: damaged.path), "Aere never deletes a folder it can't verify")
        XCTAssertFalse(fileManager.fileExists(atPath: oldStaging.path), "A crashed restore's staging copy is cleaned")
        XCTAssertTrue(fileManager.fileExists(atPath: newStaging.path), "…but not one that may be in use")
        try? fileManager.removeItem(at: newStaging)

        // Dated in the future: it never counts as "the last backup".
        let elsewhere = URL(fileURLWithPath: "/tmp/aere-backups-test-\(UUID().uuidString)", isDirectory: true)
        temporaryFolders.append(elsewhere)
        try fileManager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let future = elsewhere.appendingPathComponent("2099-01-01-000000")
        try fileManager.copyItem(at: good.url, to: future)
        let farAway = Date(timeIntervalSince1970: 4_070_908_800)
        try editManifest(future) { $0.created = farAway }
        let listings = BackupFiles.listBackups(in: elsewhere)
        XCTAssertEqual(listings.first?.created, farAway)
        XCTAssertNil(BackupFiles.newestUsable(listings, now: Date()))
        XCTAssertEqual(BackupFiles.newestUsable(listings, now: farAway), farAway)
        launch(id, ["--backup-interval-seconds=1", "--backup-root=\(elsewhere.path)"])
        let made = await driver.waitForCondition(timeout: 10) { BackupFiles.listBackups(in: elsewhere).contains { $0.created < farAway } }
        XCTAssertTrue(made, "An automatic backup is made although a later-dated one exists")

        // Relaunching while a backup is in flight: no half backups, no stuck "Backing up…", no stale failure.
        BackupCenter.shared.resetForTests()
        launch(id)
        let inFlight = Task { @MainActor in await BackupCenter.shared.performBackup(now: self.day(2)) }
        await sleep(0.01)
        launch(id)
        _ = await inFlight.value
        await sleep(0.4)
        XCTAssertFalse(BackupCenter.shared.isRunning)
        XCTAssertNil(BackupCenter.shared.lastFailure, "An old session's result isn't shown in the new one")
        XCTAssertEqual(partials(in: backupsDirectory), [])
        let after = try await backUp(day(3))
        XCTAssertNoThrow(try BackupFiles.verify(after.url))
    }

    /// A big profile: the main actor stays responsive while the store's queue copies and the files are hashed.
    func testABigDatabaseDoesNotFreezeTheWindow() async throws {
        launch(UUID())
        let store = try XCTUnwrap(app.store)
        let profile = try workspace.profiles[0].id
        let body = Data(repeating: 0x61, count: 6000)
        let text = String(repeating: "word ", count: 1200)
        for _ in 0..<40 {
            store.write("test bulk") { db in
                try db.transaction {
                    for _ in 0..<200 {
                        try db.run("INSERT INTO notes(id, profile_id, title, body, plain_text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                                   [.uuid(UUID()), .uuid(profile), .text("n"), .blob(body), .text(text), .date(Date()), .date(Date())])
                    }
                }
            }
        }
        store.flush()
        let beat = MainActorHeartbeat()
        let started = Date()
        let listing = try await backUp(day(0))
        let longestGap = beat.stop()
        let seconds = Date().timeIntervalSince(started)
        print("BACKUP-METRIC bytes=\(listing.bytes) seconds=\(String(format: "%.2f", seconds)) longestMainActorGap=\(String(format: "%.3f", longestGap))")
        XCTAssertGreaterThan(listing.bytes, 40_000_000)
        XCTAssertEqual(listing.manifest?.counts.notes, 8000)
        XCTAssertLessThan(longestGap, 0.5, "The window kept answering while the backup ran")
    }

    // MARK: Deleting (Managing things)

    /// ⌫ and × take a backup off the list, Undo brings it back, and it goes to the Trash when the Undo is over; one that waits
    /// to be restored stays. The Trash here is a folder of the test.
    func testBackupsMoveToTheTrashWithUndo() async throws {
        let window = launch(UUID())
        let browser = try browser, center = BackupCenter.shared
        let trash = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        temporaryFolders.append(trash)
        let moveToTrash = center.moveToTrash
        defer { center.moveToTrash = moveToTrash }
        center.moveToTrash = { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) }
        let older = try await backUp(Date().addingTimeInterval(-86_400)), newer = try await backUp()
        func names() -> Set<String> { Set(BackupFiles.listBackups(in: backupsDirectory).map(\.name)) }
        func status() -> String { (driver.findView(identifier: "aere.backupRestoreStatus", in: window) as? NSTextField)?.stringValue ?? "" }
        let presented = await center.presentRestoreCard()
        let card = try XCTUnwrap(presented)
        XCTAssertEqual(card.rows.map(\.itemID), [newer.name, older.name])
        let menu = try rightClickMenu(on: card.rows[0])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [], "\(menu.items.map(\.title))")
        saveSnapshot(window: window, "manage-backups")

        XCTAssertTrue(window.makeFirstResponder(card.rows[0]))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        let gone = await waitUntil {
            card.rows.map(\.itemID) == [older.name] && browser.undoToasts.count == 1
                && center.lastBackupDate.map { abs($0.timeIntervalSince(older.created)) < 1 } == true
        }
        XCTAssertTrue(gone, "Settings says when the last one left was made")
        XCTAssertEqual(names(), [newer.name, older.name], "Not in the Trash while the Undo is offered")
        XCTAssertTrue(driver.pressElement(identifier: "aere.undoToast.undo", in: window))
        let isBack = await waitUntil {
            card.rows.map(\.itemID) == [newer.name, older.name] && center.lastBackupDate.map { abs($0.timeIntervalSince(newer.created)) < 1 } == true
        }
        XCTAssertTrue(isBack)
        XCTAssertNoThrow(try BackupFiles.verify(newer.url))

        try writePendingMarker(older.name, in: backupsDirectory)
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupDelete.1", in: window))
        let refused = await waitUntil { status().hasPrefix("This backup wasn’t deleted") }
        XCTAssertTrue(refused)
        XCTAssertEqual(names(), [newer.name, older.name])
        try FileManager.default.removeItem(at: backupsDirectory.appendingPathComponent(BackupFiles.pendingMarkerName))

        // The Trash refuses it: it is listed again, and the list says why.
        struct Refused: LocalizedError { var errorDescription: String? { "the disk is full." } }
        let works = center.moveToTrash
        center.moveToTrash = { _ in throw Refused() }
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupDelete.1", in: window))
        XCTAssertEqual(card.rows.map(\.itemID), [newer.name])
        browser.workspace.deletions.finishAll()
        let isListed = await waitUntil { card.rows.map(\.itemID) == [newer.name, older.name] && status().hasSuffix("the disk is full.") }
        XCTAssertTrue(isListed, status())
        XCTAssertEqual(center.notDeleted, [])

        center.moveToTrash = works
        XCTAssertTrue(driver.pressElement(identifier: "aere.backupDelete.1", in: window))
        browser.workspace.deletions.finishAll()
        XCTAssertEqual(names(), [newer.name])
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent(older.name).path))
    }

    /// (Security audit DA-1) Clear History reaches the backups, also when Aere quits right after it and starts with one of them.
    func testClearedHistoryDoesNotComeBackWithABackup() async throws {
        let id = UUID(), page = URL(string: "https://example.com/secret-plans")!
        launch(id)
        let workspace = try workspace, center = BackupCenter.shared
        let profileID = try XCTUnwrap(workspace.spaces.first?.profileID)
        try XCTUnwrap(app.store).recordVisit(profileID: profileID, url: page, title: "Secret plans")
        let first = try await backUp(Date().addingTimeInterval(-86_400)), second = try await backUp()
        let before = try BackupFiles.readManifest(first.url)

        await workspace.clearBrowsingData(profileID: profileID, since: nil, history: true, siteData: false, cache: false)
        let isDone = await waitUntil(timeout: 20) { !center.isClearing && center.toClear.isEmpty }
        XCTAssertTrue(isDone)
        for backup in [first, second] {
            XCTAssertNoThrow(try BackupFiles.verify(backup.url))
            XCTAssertNil(try Data(contentsOf: backup.url.appendingPathComponent(BackupFiles.databaseName)).range(of: Data("secret-plans".utf8)))
        }
        XCTAssertNotEqual(try BackupFiles.readManifest(first.url).files, before.files)

        // Quit before it was done, with a backup waiting to be swapped in.
        try XCTUnwrap(app.store).recordVisit(profileID: profileID, url: page, title: "Secret plans")
        let third = try await backUp(Date().addingTimeInterval(2))
        let owed = [HistoryClearing(profileID: profileID, pages: .since(nil), date: Date().addingTimeInterval(10))]  // (after `third`)
        AereSettings.shared.defaults.set(try JSONEncoder().encode(owed), forKey: BackupCenter.toClearKey)
        try writePendingMarker(third.name, in: backupsDirectory)
        launch(id)
        let left = await (try XCTUnwrap(app.store)).historyCount()
        XCTAssertEqual(left, 0)
        let isDoneToo = await waitUntil(timeout: 20) { !center.isClearing && center.toClear.isEmpty }
        XCTAssertTrue(isDoneToo)
        XCTAssertNoThrow(try BackupFiles.verify(third.url))
    }

    /// Quitting moves it to the Trash. When that fails it is still there at the next start, and the first window says so.
    func testABackupThatCannotBeDeletedOnQuitIsToldAtTheNextStart() async throws {
        let id = UUID()
        var window = launch(id)
        let backup = try await backUp()
        XCTAssertNotNil(try BackupCenter.shared.takeOff(backup, until: try browser.workspace.deletions, in: window))
        window = launch(id)  // (the real Trash refuses under tests)
        let shown = await shownNotice(in: window)
        XCTAssertNotNil(shown, "Backup not deleted")
        XCTAssertEqual(BackupFiles.listBackups(in: backupsDirectory).map(\.name), [backup.name])
        XCTAssertEqual(BackupCenter.shared.notDeleted, [])
    }
}
