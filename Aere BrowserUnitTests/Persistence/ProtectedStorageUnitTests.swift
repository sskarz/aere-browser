@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class (beta 54): the move into the app group container loses or doubles data, whatever stops it, or whatever an older Aere
/// wrote since. Real files, links and databases in a folder of the test's own; the container is an ordinary folder here.
final class ProtectedStorageUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("protected-storage-\(UUID().uuidString)", isDirectory: true)
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private let profile = UUID().uuidString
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

    private func visits(in file: URL) throws -> [String] {
        let connection = try SQLiteConnection(url: file)
        defer { connection.close() }
        return try connection.rows("SELECT url FROM history") { $0.string(0) }
    }

    /// What beta 53 leaves.
    private func fill(_ storage: ProtectedStorage) throws {
        try makeDatabase(["one", "two"], at: storage.storageRoot.appendingPathComponent("aere.sqlite"))
        try write("backup", to: storage.storageRoot.appendingPathComponent("Backups/2026-12-26-190000/aere.sqlite"))
        try write("title", to: storage.storageRoot.appendingPathComponent("TabTitles/\(profile).json"))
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

    private func checkMoved(_ storage: ProtectedStorage, root: URL, _ when: String) throws {
        XCTAssertEqual(root, storage.protectedRoot, when)
        try checkAll(storage, root: root, when)
        for (name, text) in ["Backups/2026-12-26-190000/aere.sqlite": "backup", "TabTitles/\(profile).json": "title", "Favicons/a.png": "icon",
                             "Paused Downloads.json": "paused", "aere.sqlite.corrupt-20261201-101010": "damaged"] {
            XCTAssertEqual(read(root.appendingPathComponent(name)), text, "\(when): \(name)")
        }
        // Outside the container there are only links, and what other programs read.
        let left = try FileManager.default.contentsOfDirectory(atPath: storage.storageRoot.path)
        XCTAssertEqual(left.filter { ProtectedStorage.kind(of: storage.storageRoot.appendingPathComponent($0)) == .item }, ["EaselImages"], when)
        XCTAssertFalse(left.contains { $0.hasSuffix(".aere-link") }, when)
        XCTAssertEqual(ProtectedStorage.kind(of: storage.webKitFolder), .link, when)
    }

    // MARK: The move

    func testEverythingMovesOnceAndTheOldPlacesLeadThere() throws {
        let storage = empty()
        try fill(storage)
        let root = storage.settle(now: now)
        try checkMoved(storage, root: root, "first start")
        // Beta 53 finds all of it in its old places.
        XCTAssertEqual(try visits(in: storage.storageRoot.appendingPathComponent("aere.sqlite")), ["one", "two"])
        XCTAssertEqual(read(storage.storageRoot.appendingPathComponent("TabTitles/\(profile).json")), "title")
        try checkMoved(storage, root: storage.settle(now: now), "second start")
    }

    /// From some step on nothing works any more, as when the power goes; then the next launch comes.
    func testStoppedAtAnyStepNothingIsLost() throws {
        final class Steps: @unchecked Sendable { var taken = 0 }
        for crash in [true, false] {
            var step = 0, stopped = true
            while stopped {
                step += 1
                var storage = empty()
                try fill(storage)
                let steps = Steps(), last = step
                storage.beforeStep = { name in
                    steps.taken += 1
                    if crash ? steps.taken >= last : steps.taken == last { throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: name]) }
                }
                let root = storage.settle(now: now)
                stopped = steps.taken >= last
                let when = "\(crash ? "stopped at" : "failed only at") step \(step)"
                XCTAssertEqual(try visits(in: root.appendingPathComponent("aere.sqlite")), ["one", "two"], "\(when): this launch's database")
                if !crash { try checkAll(storage, root: root, "\(when), this launch") }
                storage.beforeStep = { _ in }
                try checkMoved(storage, root: storage.settle(now: now), when)
            }
            XCTAssertGreaterThan(step, 15, "every item takes a few steps")
        }
    }

    func testAnAereWithoutDataStartsInTheContainer() throws {
        let storage = empty()
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(ProtectedStorage.kind(of: storage.webKitFolder), .link)
        // What WebKit then makes is in the container.
        try write("new", to: storage.webKitFolder.appendingPathComponent("WebsiteDataStore/a"))
        XCTAssertEqual(read(storage.protectedWebKit.appendingPathComponent("WebsiteDataStore/a")), "new")
        // Its database gets a link at the next start, for an older Aere.
        try makeDatabase(["first"], at: storage.protectedRoot.appendingPathComponent("aere.sqlite"))
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(try visits(in: storage.storageRoot.appendingPathComponent("aere.sqlite")), ["first"])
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
        try reader.execute("COMMIT;")
        reader.close()
        try checkMoved(storage, root: storage.settle(now: now), "nobody reads it any more")
    }

    // MARK: In both places

    func testWhatAnOlderAereWroteSinceIsKept() throws {
        let storage = empty()
        try fill(storage)
        _ = storage.settle(now: now)
        // It saves its lists as new files, which replaces their links, and restored a backup.
        let old = storage.storageRoot
        for name in ["aere.sqlite", "Paused Downloads.json", "Backups"] { try FileManager.default.removeItem(at: old.appendingPathComponent(name)) }
        try makeDatabase(["restored", "seen last"], at: old.appendingPathComponent("aere.sqlite"))
        try write("paused later", to: old.appendingPathComponent("Paused Downloads.json"), at: Date().addingTimeInterval(60))
        try write("later backup", to: old.appendingPathComponent("Backups/2027-01-02-190000/aere.sqlite"))
        XCTAssertEqual(storage.settle(now: now), storage.protectedRoot)
        XCTAssertEqual(try visits(in: storage.protectedRoot.appendingPathComponent("aere.sqlite")), ["restored", "seen last"])
        XCTAssertEqual(read(storage.protectedRoot.appendingPathComponent("Paused Downloads.json")), "paused later")
        XCTAssertEqual(read(storage.protectedRoot.appendingPathComponent("Backups/2026-12-26-190000/aere.sqlite")), "backup")
        XCTAssertEqual(read(storage.protectedRoot.appendingPathComponent("Backups/2027-01-02-190000/aere.sqlite")), "later backup")
        // The one that made way is whole, and goes after 30 days.
        let aside = try FileManager.default.subpathsOfDirectory(atPath: storage.setAsideRoot.path)
        let kept = try XCTUnwrap(aside.first { $0.hasSuffix("/aere.sqlite") && !$0.contains("Backups") })
        XCTAssertEqual(try visits(in: storage.setAsideRoot.appendingPathComponent(kept)), ["one", "two"])
        _ = storage.settle(now: now.addingTimeInterval(29 * 86_400))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: storage.setAsideRoot.path).isEmpty)
        _ = storage.settle(now: now.addingTimeInterval(31 * 86_400))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.setAsideRoot.path), [])
        XCTAssertEqual(try visits(in: storage.protectedRoot.appendingPathComponent("aere.sqlite")), ["restored", "seen last"])
    }

    func testStoppedWhileBothPlacesComeTogetherTheLastWrittenStays() throws {
        final class Steps: @unchecked Sendable { var taken = 0 }
        let cookies = "WebsiteDataStore/\(profile)/Cookies/Cookies.binarycookies"
        var step = 0, stopped = true
        while stopped {
            step += 1
            var storage = empty()
            try makeDatabase(["old"], at: storage.protectedRoot.appendingPathComponent("aere.sqlite"))
            try makeDatabase(["seen last"], at: storage.storageRoot.appendingPathComponent("aere.sqlite"))
            try write("signed out", to: storage.protectedWebKit.appendingPathComponent(cookies), at: now.addingTimeInterval(-60))
            try write("signed in", to: storage.webKitFolder.appendingPathComponent(cookies), at: now)
            try write("a", to: storage.protectedRoot.appendingPathComponent("Backups/a/aere.sqlite"))
            try write("b", to: storage.storageRoot.appendingPathComponent("Backups/b/aere.sqlite"))
            let steps = Steps(), last = step
            storage.beforeStep = { _ in
                steps.taken += 1
                if steps.taken >= last { throw CocoaError(.fileWriteOutOfSpace) }
            }
            _ = storage.settle(now: now)
            stopped = steps.taken >= last
            storage.beforeStep = { _ in }
            XCTAssertEqual(storage.settle(now: now), storage.protectedRoot, "step \(step)")
            XCTAssertEqual(try visits(in: storage.protectedRoot.appendingPathComponent("aere.sqlite")), ["seen last"], "step \(step)")
            XCTAssertEqual(read(storage.webKitFolder.appendingPathComponent(cookies)), "signed in", "step \(step)")
            XCTAssertEqual(["a", "b"].map { read(storage.protectedRoot.appendingPathComponent("Backups/\($0)/aere.sqlite")) }, ["a", "b"], "step \(step)")
        }
        XCTAssertGreaterThan(step, 10)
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
    }
}
