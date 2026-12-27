@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class (beta 54): the move into the app group container loses or doubles data, whatever stops it, or whatever an older Aere
/// wrote since. Real files, links and databases in a folder of the test's own; the container is an ordinary folder here.
final class ProtectedStorageUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protected-storage-\(UUID().uuidString)", isDirectory: true)
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private let profile = UUID().uuidString
    private let tab = UUID()
    private var made = 0

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    // MARK: Folders as Aere leaves them

    private func empty() -> ProtectedStorage {
        made += 1
        let home = folder.appendingPathComponent("\(made)", isDirectory: true)
        return ProtectedStorage(storageRoot: home.appendingPathComponent("Application Support/Aere Browser", isDirectory: true),
                                webKitFolder: home.appendingPathComponent("WebKit/com.example.aere", isDirectory: true),
                                container: home.appendingPathComponent("Group Containers/TEAM.com.example.aere", isDirectory: true))
    }

    private func write(_ text: String, to file: URL, at date: Date? = nil) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
    }

    private func read(_ file: URL) -> String? { (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } }

    /// A database whose last visit is only in its `-wal`, as after Aere was killed.
    private func makeDatabase(_ visits: [String], at file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let live = folder.appendingPathComponent("live-\(UUID().uuidString).sqlite")
        let connection = try SQLiteConnection(url: live)
        try connection.execute("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE history(url TEXT);")
        for visit in visits.dropLast() { try connection.run("INSERT INTO history VALUES (?)", [.text(visit)]) }
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        if let last = visits.last { try connection.run("INSERT INTO history VALUES (?)", [.text(last)]) }
        for sidecar in ["", "-wal"] { try FileManager.default.copyItem(atPath: live.path + sidecar, toPath: file.path + sidecar) }
        connection.close()
    }

    private func name(_ tabs: [UUID: String], in root: URL, byThePerson: Bool = true) {
        TabTitleFile.write(root: root, profile: UUID(uuidString: profile)!,
                           entries: tabs.mapValues { .init(title: $0, source: "page", named: byThePerson ? true : nil) })
    }

    private func names(in root: URL) -> [UUID: String] { TabTitleFile.read(root: root, profile: UUID(uuidString: profile)!).mapValues(\.title) }

    private func visits(in file: URL) throws -> [String] {
        let connection = try SQLiteConnection(url: file)
        defer { connection.close() }
        return try connection.rows("SELECT url FROM history") { $0.string(0) }
    }

    /// What beta 53 leaves.
    private func fill(_ storage: ProtectedStorage) throws {
        try makeDatabase(["one", "two"], at: storage.storageRoot.appendingPathComponent("aere.sqlite"))
        try write("backup", to: storage.storageRoot.appendingPathComponent("Backups/2026-12-26-190000/aere.sqlite"))
        name([tab: "title"], in: storage.storageRoot)
        try write("icon", to: storage.storageRoot.appendingPathComponent("Favicons/a.png"))
        try write("paused", to: storage.storageRoot.appendingPathComponent("Paused Downloads.json"))
        try write("damaged", to: storage.storageRoot.appendingPathComponent("aere.sqlite.corrupt-20261201-101010"))
        try write("picture", to: storage.storageRoot.appendingPathComponent("EaselImages/a.png"))
        try write("cookies", to: storage.webKitFolder.appendingPathComponent("WebsiteDataStore/\(profile)/Cookies/Cookies.binarycookies"))
        try write("extension", to: storage.webKitFolder.appendingPathComponent("WebExtensions/b/storage.db"))
    }

    /// Everything of `fill` is there once, where this launch and WebKit look.
    private func checkAll(_ storage: ProtectedStorage, root: URL, _ when: String) throws {
        XCTAssertEqual(try visits(in: root.appendingPathComponent("aere.sqlite")), ["one", "two"], when)
        XCTAssertEqual(read(storage.storageRoot.appendingPathComponent("EaselImages/a.png")), "picture", when)
        XCTAssertEqual(read(storage.webKitFolder.appendingPathComponent("WebsiteDataStore/\(profile)/Cookies/Cookies.binarycookies")), "cookies", when)
        XCTAssertEqual(read(storage.webKitFolder.appendingPathComponent("WebExtensions/b/storage.db")), "extension", when)
        XCTAssertEqual(ProtectedStorage.kind(of: storage.setAsideRoot), .nothing, "\(when): nothing had to make way")
    }

    private func checkItems(root: URL, _ when: String) {
        for (name, text) in ["Backups/2026-12-26-190000/aere.sqlite": "backup", "Favicons/a.png": "icon", "Paused Downloads.json": "paused"] {
            XCTAssertEqual(read(root.appendingPathComponent(name)), text, "\(when): \(name)")
        }
        XCTAssertEqual(names(in: root), [tab: "title"], when)
    }

    private func checkMoved(_ storage: ProtectedStorage, root: URL, _ when: String) throws {
        XCTAssertEqual(root, storage.protectedRoot, when)
        try checkAll(storage, root: root, when)
        checkItems(root: root, when)
        XCTAssertEqual(read(root.appendingPathComponent("aere.sqlite.corrupt-20261201-101010")), "damaged", when)
        // Outside the container there are what other programs read and two links.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.storageRoot.path).sorted(), ["EaselImages", "aere.sqlite"], when)
        for link in [storage.storageRoot.appendingPathComponent("aere.sqlite"), storage.webKitFolder] { XCTAssertEqual(ProtectedStorage.kind(of: link), .link, when) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.webKitFolder.deletingLastPathComponent().path), [storage.webKitFolder.lastPathComponent], when)
    }

    /// Stands for the disk: every change on it, or one, fails.
    private nonisolated final class Steps: @unchecked Sendable {
        private(set) var taken = 0
        private let failing: Int, andAfter: Bool
        init(failing: Int, andAfter: Bool) { (self.failing, self.andAfter) = (failing, andAfter) }
        var reached: Bool { taken >= failing }
        func take() throws {
            taken += 1
            if taken == failing || andAfter && taken > failing { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    // MARK: The move

    func testEverythingMovesOnceAndTheOldPlacesLeadThere() throws {
        let storage = empty()
        try fill(storage)
        let root = storage.settle(now: now)
        try checkMoved(storage, root: root, "first start")
        // Beta 53 finds its database in the old place, and WebKit's folder (`checkAll` looks there).
        XCTAssertEqual(try visits(in: storage.storageRoot.appendingPathComponent("aere.sqlite")), ["one", "two"])
        try checkMoved(storage, root: storage.settle(now: now), "second start")
    }

    /// From some step on nothing works any more, as when the power goes, or one step fails; then the next launch comes.
    func testStoppedAtAnyStepNothingIsLost() throws {
        for crash in [true, false] {
            var step = 0, stopped = true
            while stopped {
                step += 1
                var storage = empty()
                try fill(storage)
                let steps = Steps(failing: step, andAfter: crash)
                storage.beforeStep = { _ in try steps.take() }
                let root = storage.settle(now: now)
                stopped = steps.reached
                let when = "\(crash ? "stopped at" : "failed only at") step \(step)"
                XCTAssertEqual(try visits(in: root.appendingPathComponent("aere.sqlite")), ["one", "two"], "\(when): this launch's database")
                if !crash {
                    try checkAll(storage, root: root, "\(when), this launch")
                    checkItems(root: root, "\(when), this launch")
                }
                storage.beforeStep = { _ in }
                try checkMoved(storage, root: storage.settle(now: now), when)
            }
            XCTAssertGreaterThan(step, 8, "every item takes a step")
        }
    }

    /// A launch that couldn't move everything goes on and writes: next time that and what was there before are put together.
    func testWhatALaunchWroteThatCouldNotMoveComesAlong() throws {
        let later = UUID()
        for step in 1...30 {
            var storage = empty()
            try fill(storage)
            let steps = Steps(failing: step, andAfter: true)
            storage.beforeStep = { _ in try steps.take() }
            let root = storage.settle(now: now)
            name(names(in: root).merging([later: "later"]) { $1 }, in: root)
            try write("later", to: root.appendingPathComponent("Backups/2026-12-27-190000/aere.sqlite"))
            storage.beforeStep = { _ in }
            XCTAssertEqual(storage.settle(now: now), storage.protectedRoot, "step \(step)")
            XCTAssertEqual(names(in: storage.protectedRoot), [tab: "title", later: "later"], "step \(step)")
            XCTAssertEqual(["26", "27"].map { read(storage.protectedRoot.appendingPathComponent("Backups/2026-12-\($0)-190000/aere.sqlite")) },
                           ["backup", "later"], "step \(step)")
        }
    }

    func testAnAereWithoutDataStartsInTheContainer() throws {
        let storage = empty()
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(ProtectedStorage.kind(of: storage.webKitFolder), .link)
        // What WebKit then makes is in the container.
        try write("new", to: storage.webKitFolder.appendingPathComponent("WebsiteDataStore/a"))
        XCTAssertEqual(read(storage.protectedWebKit.appendingPathComponent("WebsiteDataStore/a")), "new")
        // Whichever Aere starts the database, there is one.
        let older = try SQLiteConnection(url: storage.storageRoot.appendingPathComponent("aere.sqlite"))
        try older.execute("PRAGMA journal_mode=WAL; CREATE TABLE history(url TEXT); INSERT INTO history VALUES ('first');")
        older.close()
        XCTAssertEqual(ProtectedStorage.kind(of: storage.protectedRoot.appendingPathComponent("aere.sqlite")), .item)
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(try visits(in: storage.protectedRoot.appendingPathComponent("aere.sqlite")), ["first"])
        // Somebody empties the container: WebKit's link must not lead nowhere.
        try FileManager.default.removeItem(at: storage.container)
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertNoThrow(try write("again", to: storage.webKitFolder.appendingPathComponent("WebsiteDataStore/a")))
    }

    func testWithoutAContainerEverythingStays() throws {
        let storage = empty()
        try fill(storage)
        try write("in the way", to: storage.container)
        XCTAssertEqual(storage.settle(now: now), storage.storageRoot)
        try checkAll(storage, root: storage.storageRoot, "no container")
    }

    /// Another Aere has the data open, or this one runs from its disk image.
    func testTheRootWhenNothingMayMove() throws {
        let storage = empty()
        XCTAssertEqual(storage.rootAsItIs, storage.storageRoot)
        try fill(storage)
        XCTAssertEqual(storage.rootAsItIs, storage.storageRoot)
        _ = storage.settle(now: now)
        XCTAssertEqual(storage.rootAsItIs, storage.protectedRoot)
    }

    func testADatabaseSomebodyReadsStaysWithTheRest() throws {
        let storage = empty()
        try fill(storage)
        let file = storage.storageRoot.appendingPathComponent("aere.sqlite")
        let reader = try SQLiteConnection(url: file)
        defer { reader.close() }
        try reader.execute("BEGIN; SELECT count(*) FROM history;")
        XCTAssertEqual(storage.settle(now: now), storage.storageRoot)
        XCTAssertEqual(ProtectedStorage.kind(of: file), .item)
        XCTAssertEqual(ProtectedStorage.kind(of: storage.storageRoot.appendingPathComponent("TabTitles")), .item)
        checkItems(root: storage.storageRoot, "this launch")
        try reader.execute("COMMIT;")
        reader.close()
        try checkMoved(storage, root: storage.settle(now: now), "nobody reads it any more")
    }

    // MARK: In both places

    /// Beta 53 restores a backup: it moves what it takes for the database, which is the link, into `Replaced-…`.
    func testARestoreInAnOlderAereIsKeptWithWhatItReplaced() throws {
        let storage = empty()
        try fill(storage)
        _ = storage.settle(now: now)
        let old = storage.storageRoot, replaced = old.appendingPathComponent("Backups/Replaced-2027-01-02-190000/aere.sqlite")
        try FileManager.default.createDirectory(at: replaced.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertEqual(rename(old.appendingPathComponent("aere.sqlite").path, replaced.path), 0)
        try makeDatabase(["restored", "seen last"], at: old.appendingPathComponent("aere.sqlite"))
        let since = UUID()
        name([since: "since"], in: old)
        try write("paused later", to: old.appendingPathComponent("Paused Downloads.json"))
        try write("later backup", to: old.appendingPathComponent("Backups/2027-01-02-200000/aere.sqlite"))
        let root = storage.settle(now: now)
        XCTAssertEqual(root, storage.protectedRoot)
        XCTAssertEqual(try visits(in: root.appendingPathComponent("aere.sqlite")), ["restored", "seen last"])
        let before = root.appendingPathComponent("Backups/Replaced-2027-01-02-190000/aere.sqlite")
        XCTAssertEqual(ProtectedStorage.kind(of: before), .item)
        XCTAssertEqual(try visits(in: before), ["one", "two"])
        XCTAssertEqual(names(in: root), [tab: "title", since: "since"])
        // `DownloadCenter` reads both.
        XCTAssertEqual(["", ".next"].map { read(root.appendingPathComponent("Paused Downloads.json" + $0)) }, ["paused", "paused later"])
        XCTAssertEqual(["2026-12-26-190000", "2027-01-02-200000"].map { read(root.appendingPathComponent("Backups/\($0)/aere.sqlite")) }, ["backup", "later backup"])
    }

    /// Beta 53 finds the database damaged: it moves the link aside and starts an empty one. The damaged file is kept, with its log.
    func testADatabaseAnOlderAereFoundDamagedIsKept() throws {
        let storage = empty()
        try makeDatabase(["one"], at: storage.storageRoot.appendingPathComponent("aere.sqlite"))
        let root = storage.settle(now: now), old = storage.storageRoot, aside = "aere.sqlite.corrupt-20270102-190000"
        try write("not a database", to: root.appendingPathComponent("aere.sqlite"))
        try write("its log", to: root.appendingPathComponent("aere.sqlite-wal"))
        XCTAssertEqual(rename(old.appendingPathComponent("aere.sqlite").path, old.appendingPathComponent(aside).path), 0)
        try makeDatabase(["new"], at: old.appendingPathComponent("aere.sqlite"))
        XCTAssertEqual(storage.settle(now: now), root)
        XCTAssertEqual(try visits(in: root.appendingPathComponent("aere.sqlite")), ["new"])
        XCTAssertEqual(read(root.appendingPathComponent(aside)), "not a database")
        XCTAssertEqual(read(root.appendingPathComponent(aside + "-wal")), "its log")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: old.path), ["aere.sqlite"])
    }

    /// The link was gone when an older Aere ran, so it started an empty one: what was there is beside the backups.
    func testADatabaseThatMakesWayIsBesideTheBackups() throws {
        let storage = empty()
        try fill(storage)
        let root = storage.settle(now: now)
        try FileManager.default.removeItem(at: storage.storageRoot.appendingPathComponent("aere.sqlite"))
        try makeDatabase(["new"], at: storage.storageRoot.appendingPathComponent("aere.sqlite"))
        XCTAssertEqual(storage.settle(now: now), root)
        XCTAssertEqual(try visits(in: root.appendingPathComponent("aere.sqlite")), ["new"])
        XCTAssertEqual(try visits(in: root.appendingPathComponent("Backups/Replaced-\(BackupFiles.timestampName(now))/aere.sqlite")), ["one", "two"])
    }

    /// Stopped at any step, and then beta 53 comes first: it finds its data, or none of it has moved. Never an empty place.
    func testStoppedAtAnyStepAnOlderAereFindsItsData() throws {
        var step = 0, stopped = true
        while stopped {
            step += 1
            var storage = empty()
            try fill(storage)
            let steps = Steps(failing: step, andAfter: true)
            storage.beforeStep = { _ in try steps.take() }
            _ = storage.settle(now: now)
            stopped = steps.reached
            try checkAll(storage, root: storage.storageRoot, "stopped at step \(step)")
        }
    }

    /// The account was renamed, or its home folder came to another Mac: the links name a folder that isn't there.
    func testLinksFollowTheHomeFolder() throws {
        let storage = empty()
        try fill(storage)
        _ = storage.settle(now: now)
        let home = storage.container.deletingLastPathComponent().deletingLastPathComponent(), moved = folder.appendingPathComponent("New Name", isDirectory: true)
        try FileManager.default.moveItem(at: home, to: moved)
        func there(_ url: URL) -> URL { URL(fileURLWithPath: url.path.replacingOccurrences(of: home.path, with: moved.path), isDirectory: true) }
        let same = ProtectedStorage(storageRoot: there(storage.storageRoot), webKitFolder: there(storage.webKitFolder), container: there(storage.container))
        try checkMoved(same, root: same.settle(now: now), "after the home folder moved")
        // Without the container: a new Aere, which can save.
        try FileManager.default.removeItem(at: same.container)
        try FileManager.default.moveItem(at: moved, to: home)
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertNoThrow(try write("new", to: storage.webKitFolder.appendingPathComponent("WebsiteDataStore/a")))
        XCTAssertNoThrow(try makeDatabase(["new"], at: storage.protectedRoot.appendingPathComponent("aere.sqlite")))
    }

    func testTabNamesOfBothPlacesComeTogether() throws {
        let storage = empty(), named = UUID(), tidied = UUID()
        name([named: "given", tidied: "given before"], in: storage.protectedRoot)
        name([named: "shortened"], in: storage.storageRoot, byThePerson: false)
        name([named: "given", tidied: "given"], in: storage.protectedRoot)
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(names(in: storage.protectedRoot), [named: "given", tidied: "given"], "a name goes before a shortened title")
        name([named: "given later"], in: storage.storageRoot)
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(names(in: storage.protectedRoot), [named: "given later", tidied: "given"])
        // They can't be written: the older ones stay where they are.
        let file = TabTitleFile.url(root: storage.protectedRoot, profile: UUID(uuidString: profile)!)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        name([named: "kept"], in: storage.storageRoot)
        _ = storage.settle(now: now)
        XCTAssertEqual(names(in: storage.storageRoot), [named: "kept"])
    }

    func testListsOfDownloadsOfBothPlacesComeTogether() throws {
        let storage = empty(), list = "Paused Downloads.json"
        func ids(_ file: URL) throws -> [Int] {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Int]]).compactMap { $0["id"] }
        }
        for (root, name, id) in [(storage.protectedRoot, list, 1), (storage.protectedRoot, list + ".next", 2), (storage.storageRoot, list, 3), (storage.storageRoot, list + ".next", 4)] {
            try write("[{\"id\":\(id)}]", to: root.appendingPathComponent(name))
        }
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(try ids(storage.protectedRoot.appendingPathComponent(list)), [1])
        XCTAssertEqual(try ids(storage.protectedRoot.appendingPathComponent(list + ".next")), [2, 3, 4])
    }

    /// A log that was left without its database isn't read into the one that comes.
    func testALogWithoutItsDatabaseMakesWay() throws {
        let storage = empty()
        try makeDatabase(["stranger", "its last"], at: storage.protectedRoot.appendingPathComponent("aere.sqlite"))
        try FileManager.default.removeItem(at: storage.protectedRoot.appendingPathComponent("aere.sqlite"))
        try fill(storage)
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(try visits(in: storage.protectedRoot.appendingPathComponent("aere.sqlite")), ["one", "two"])
    }

    func testWhatWasSetAsideGoesAfterThirtyDays() throws {
        let storage = empty()
        try write("container", to: storage.protectedRoot.appendingPathComponent("Favicons/a.png"))
        try write("older Aere", to: storage.storageRoot.appendingPathComponent("Favicons/a.png"))
        _ = storage.settle(now: now)
        XCTAssertEqual(read(storage.protectedRoot.appendingPathComponent("Favicons/a.png")), "container")
        func aside() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: storage.setAsideRoot.path) }
        _ = storage.settle(now: now.addingTimeInterval(29 * 86_400))
        XCTAssertEqual(try aside().count, 1)
        _ = storage.settle(now: now.addingTimeInterval(31 * 86_400))
        XCTAssertEqual(try aside(), [])
    }

    func testStoppedWhileBothPlacesComeTogetherTheLastWrittenStays() throws {
        let cookies = "WebsiteDataStore/\(profile)/Cookies/Cookies.binarycookies", other = "WebsiteDataStore/other/Cookies/Cookies.binarycookies"
        let third = "WebsiteDataStore/third/Cookies/Cookies.binarycookies"
        for crash in [true, false] {
            var step = 0, stopped = true
            while stopped {
                step += 1
                var storage = empty()
                try makeDatabase(["old"], at: storage.protectedRoot.appendingPathComponent("aere.sqlite"))
                try makeDatabase(["seen last"], at: storage.storageRoot.appendingPathComponent("aere.sqlite"))
                try write("signed out", to: storage.protectedWebKit.appendingPathComponent(cookies), at: now.addingTimeInterval(-60))
                try write("signed in", to: storage.webKitFolder.appendingPathComponent(cookies), at: now)
                try write("only here", to: storage.webKitFolder.appendingPathComponent(other), at: now)
                try write("only there", to: storage.protectedWebKit.appendingPathComponent(third), at: now)
                try write("a", to: storage.protectedRoot.appendingPathComponent("Backups/a/aere.sqlite"))
                try write("b", to: storage.storageRoot.appendingPathComponent("Backups/b/aere.sqlite"))
                let steps = Steps(failing: step, andAfter: crash), when = "\(crash ? "stopped at" : "failed only at") step \(step)"
                storage.beforeStep = { _ in try steps.take() }
                let root = storage.settle(now: now)
                stopped = steps.reached
                XCTAssertEqual(try visits(in: root.appendingPathComponent("aere.sqlite")), ["seen last"], "\(when), this launch")
                func signIns() -> [String?] { [cookies, other, third].map { read(storage.webKitFolder.appendingPathComponent($0)) } }
                func backups(_ root: URL) -> [String?] { ["a", "b"].map { read(root.appendingPathComponent("Backups/\($0)/aere.sqlite")) } }
                if !crash {
                    XCTAssertEqual(signIns(), ["signed in", "only here", "only there"], "\(when), this launch")
                    XCTAssertEqual(backups(root), ["a", "b"], "\(when), this launch")
                }
                storage.beforeStep = { _ in }
                XCTAssertEqual(storage.settle(now: now), storage.protectedRoot, when)
                XCTAssertEqual(try visits(in: storage.protectedRoot.appendingPathComponent("aere.sqlite")), ["seen last"], when)
                XCTAssertEqual(signIns(), ["signed in", "only here", "only there"], when)
                XCTAssertEqual(backups(storage.protectedRoot), ["a", "b"], when)
            }
            XCTAssertGreaterThan(step, 10)
        }
    }

    /// Per profile, the cookies that were written last.
    func testWebKitsFoldersComeTogetherPerProfile() throws {
        let storage = empty(), stores = "WebsiteDataStore", cookies = "Cookies/Cookies.binarycookies"
        func file(_ root: URL, _ store: String) -> URL { root.appendingPathComponent("\(stores)/\(store)/\(cookies)") }
        try write("newer in the container", to: file(storage.protectedWebKit, "A"), at: now)
        try write("older", to: file(storage.webKitFolder, "A"), at: now.addingTimeInterval(-60))
        try write("older", to: file(storage.protectedWebKit, "B"), at: now.addingTimeInterval(-60))
        try write("newer in the old place", to: file(storage.webKitFolder, "B"), at: now)
        try write("only in the old place", to: file(storage.webKitFolder, "C"))
        try write("only in the container", to: file(storage.protectedWebKit, "D"))
        try write("rules", to: storage.webKitFolder.appendingPathComponent("ContentRuleLists/a"))
        _ = storage.settle(now: now)
        XCTAssertEqual(ProtectedStorage.kind(of: storage.webKitFolder), .link)
        XCTAssertEqual(["A", "B", "C", "D"].map { read(file(storage.webKitFolder, $0)) },
                       ["newer in the container", "newer in the old place", "only in the old place", "only in the container"])
        XCTAssertEqual(read(storage.webKitFolder.appendingPathComponent("ContentRuleLists/a")), "rules")
    }

    /// A person may keep Aere's folder on another disk behind a link of their own.
    func testAPersonsOwnLinkStillLeadsToTheirFolder() throws {
        let storage = empty()
        try fill(storage)
        let elsewhere = folder.appendingPathComponent("Other Disk", isDirectory: true)
        try FileManager.default.moveItem(at: storage.webKitFolder, to: elsewhere)
        try FileManager.default.createSymbolicLink(atPath: storage.webKitFolder.path, withDestinationPath: elsewhere.path)
        for start in ["first", "second"] {
            let root = storage.settle(now: now)
            try checkAll(storage, root: root, start)
            XCTAssertEqual(root, storage.protectedRoot)
        }
        XCTAssertEqual(ProtectedStorage.kind(of: elsewhere), .item)
        // One to a disk that isn't there stays as it is.
        let away = empty()
        try FileManager.default.createDirectory(at: away.webKitFolder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: away.webKitFolder.path, withDestinationPath: "/Volumes/Not There/WebKit")
        _ = away.settle(now: now)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: away.webKitFolder.path), "/Volumes/Not There/WebKit")
    }
}
