@testable import Aere_Browser
import Foundation
import XCTest

/// Whole Macs that sync through a pretend iCloud (docs/features/sync-design.md).
final class SyncMacsUnitTests: SyncMacsTestCase {
    func testASecondFreshMacShowsWhatTheFirstHas() async throws {
        let a = try await mac("MacBook Pro")
        a.pin("bread")
        let work = try a.workspace.createSpace(name: "Work", theme: SpaceTheme.allCases[2], profileID: a.home.profileID)
        let tab = a.pin("tickets", in: work)
        a.workspace.newFolder(in: work, containing: tab, name: "Now")
        try await a.turnOn()

        let b = try await mac("Mac mini")
        let profile = b.home.profileID
        try await b.turnOn()
        rounds()
        assertSame()
        XCTAssertEqual(b.workspace.visibleSpaces.map(\.name), a.workspace.visibleSpaces.map(\.name))
        XCTAssertEqual(b.item("tickets")?.section, .pinned)
        XCTAssertEqual(b.home.profileID, profile, "its sign-ins belong to the profile it had")
        XCTAssertEqual(b.center.macs.map(\.name), ["Mac mini", "MacBook Pro"])
        XCTAssertEqual(b.center.waitingCount, 0)
    }

    func testTurningOnKeepsBothAndShowsNothingTwice() async throws {
        let a = try await mac("MacBook Pro"), b = try await mac("Mac mini")
        ["bread", "news"].forEach { a.pin($0) }
        ["news", "maps"].forEach { b.pin($0) }
        try await a.turnOn()
        guard case let .join(preview, mac, _) = await b.center.look() else { return XCTFail("nothing found") }
        XCTAssertEqual(mac, "MacBook Pro")
        XCTAssertEqual([preview.tabsInCloud, preview.tabsHere, preview.tabsOnBoth, preview.tabsTogether], [2, 2, 1, 3])
        try await b.turnOn(.keepBoth)
        rounds()
        assertSame()
        XCTAssertEqual(b.workspace.items.values.filter { $0.section == .pinned }.count, 3)
        XCTAssertEqual(b.workspace.visibleSpaces.count, 1)
        XCTAssertEqual([b.backups, b.keptBackups], [1, 1])
    }

    /// Bug class: iCloud's version of a tab both have won as a whole, so a name or icon given on the Mac that joined was gone.
    func testNamesAndIconsOnlyThisMacGaveAreKeptWhenItJoins() async throws {
        let a = try await mac("MacBook Pro"), b = try await mac("Mac mini")
        ["news", "maps"].forEach { a.pin($0) }
        ["news", "maps"].forEach { b.pin($0) }
        TabTitleCenter.center(for: a.workspace).setName("Ways", of: try XCTUnwrap(a.item("maps")).id)
        TabTitleCenter.center(for: b.workspace).setName("Routes", of: try XCTUnwrap(b.item("maps")).id)
        TabTitleCenter.center(for: b.workspace).setName("Morning paper", of: try XCTUnwrap(b.item("news")).id)
        b.workspace.updateSpaceIcon(b.home.id, icon: "sf:star")
        try await a.turnOn()
        try await b.turnOn(.keepBoth)
        rounds()
        assertSame()
        for mac in [a, b] {
            let titles = TabTitleCenter.center(for: mac.workspace)
            XCTAssertEqual(titles.name(of: try XCTUnwrap(mac.item("news")).id), "Morning paper")
            XCTAssertEqual(titles.name(of: try XCTUnwrap(mac.item("maps")).id), "Ways", "both gave it one: iCloud's")
            XCTAssertEqual(mac.home.icon, "sf:star")
        }
    }

    func testUsingWhatIsInICloudReplacesThisMacsThingsAfterABackup() async throws {
        let a = try await mac("MacBook Pro"), b = try await mac("Mac mini")
        a.pin("bread")
        b.pin("maps")
        try await a.turnOn()
        b.canBackUp = false
        _ = await b.center.look()
        do {
            try await b.center.turnOn(.useCloud)
            XCTFail("went on without a backup")
        } catch SyncCenter.TurnOnError.noBackup {}
        XCTAssertFalse(b.center.isOn)
        XCTAssertNotNil(b.item("maps"))
        b.canBackUp = true
        try await b.turnOn(.useCloud)
        rounds()
        assertSame()
        XCTAssertNotNil(a.item("bread"))
        XCTAssertNil(a.item("maps"))
    }

    func testChangesOnBothSidesAreBothKept() async throws {
        let (a, b) = try await pair()
        a.pin("bread")
        rounds()
        try a.workspace.updateSpace(a.home.id, name: "Kitchen", theme: a.home.theme, profileID: a.home.profileID)
        b.pin("maps")
        rounds()
        assertSame()
        XCTAssertEqual(b.home.name, "Kitchen")
        XCTAssertNotNil(a.item("maps"))
        // The same thing on both: the later one.
        try a.workspace.updateSpace(a.home.id, name: "Garden", theme: a.home.theme, profileID: a.home.profileID)
        a.center.noteChanges()
        b.clockError = 60
        try b.workspace.updateSpace(b.home.id, name: "Shed", theme: b.home.theme, profileID: b.home.profileID)
        rounds()
        assertSame()
        XCTAssertEqual(a.home.name, "Shed")
    }

    func testADeletedPinnedTabGoesUnlessItIsOpenOrWanted() async throws {
        let (a, b) = try await pair()
        ["bread", "news", "maps"].forEach { a.pin($0) }
        rounds()
        // Gone.
        _ = a.workspace.delete(try XCTUnwrap(a.item("bread")).id)
        rounds()
        XCTAssertNil(b.item("bread"))
        // Renamed there while it was deleted here: it stays.
        b.transport.isOffline = true
        _ = a.workspace.delete(try XCTUnwrap(a.item("news")).id)
        TabTitleCenter.center(for: b.workspace).setName("Morning paper", of: try XCTUnwrap(b.item("news")).id)
        rounds()
        b.transport.isOffline = false
        rounds()
        assertSame()
        XCTAssertNotNil(a.item("news"))
        // A page someone has open doesn't vanish.
        let maps = try XCTUnwrap(b.item("maps"))
        b.workspace.tab(for: maps)?.wake()
        _ = a.workspace.delete(try XCTUnwrap(a.item("maps")).id)
        rounds()
        XCTAssertEqual(b.item("maps")?.section, .today)
        XCTAssertNil(a.item("maps"))
    }

    /// Names are kept by profile. A tab another Mac moved to one of another profile's Spaces keeps its name, also when no window
    /// was open here to see it move.
    func testANameSurvivesATabMovedToAnotherProfileAndARelaunch() async throws {
        let (a, b) = try await pair()
        let work = try a.workspace.createProfileWithSpace(name: "Work").space
        let tab = a.pin("bread")
        TabTitleCenter.center(for: a.workspace).setName("Sourdough", of: tab)
        rounds()
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: tab), "Sourdough")
        _ = a.workspace.move(tab, to: .pinned, parentID: nil, index: 0, in: work)
        TabTitleCenter.center(for: a.workspace).sync()
        rounds()
        XCTAssertEqual(b.item("bread")?.spaceID, b.space("Work")?.id)
        try await b.relaunch()
        rounds()
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: tab), "Sourdough")
        XCTAssertEqual(TabTitleCenter.center(for: a.workspace).name(of: tab), "Sourdough")
    }

    /// Bug class (#2412): a file of names that can't be read was taken for "no names", and sync took them away everywhere.
    func testADamagedFileOfNamesIsFilledFromICloud() async throws {
        let (a, b) = try await pair()
        let tab = a.pin("bread")
        TabTitleCenter.center(for: a.workspace).setName("Sourdough", of: tab)
        rounds()
        let there = try XCTUnwrap(b.item("bread")), root = try XCTUnwrap(TabTitleCenter.center(for: b.workspace).storageRoot)
        try await b.relaunch { _ in
            TabTitleIO.queue.sync {}
            try Data("{ not names".utf8).write(to: TabTitleFile.url(root: root, profile: there.profileID))
        }
        rounds()
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: there.id), "Sourdough")
        XCTAssertEqual(TabTitleCenter.center(for: a.workspace).name(of: tab), "Sourdough")
        let kept = TabTitleFile.url(root: root, profile: there.profileID).deletingPathExtension().appendingPathExtension("unreadable")
        XCTAssertEqual(try Data(contentsOf: kept), Data("{ not names".utf8), "the damaged file is kept beside it")
    }

    func testTabTitleLostMarkerPersistsAcrossWriteAndClears() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tab-title-lost-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = UUID(), orphanLost = UUID(), orphanUnreadable = UUID(), tab = UUID(), clearedTab = UUID()

        try FileManager.default.createDirectory(at: TabTitleFile.folder(root: root), withIntermediateDirectories: true)
        try Data("{ corrupt".utf8).write(to: TabTitleFile.url(root: root, profile: profile))

        let first = TabTitleFile.load(root: root, profile: profile)
        XCTAssertTrue(first.isUnreadable)
        XCTAssertTrue(TabTitleFile.hasLostNames(root: root, profile: profile))

        // Persist an explicit clear inside the lost marker and confirm reloading an unreadable file preserves it.
        TabTitleFile.markLostNames(root: root, profile: profile, cleared: [clearedTab])
        let reloadUnreadable = TabTitleFile.load(root: root, profile: profile)
        XCTAssertTrue(reloadUnreadable.isUnreadable)
        XCTAssertEqual(TabTitleFile.loadLostState(root: root, profile: profile).cleared, [clearedTab])

        // Overwriting the JSON with a valid file while Sync is off must NOT erase the lost-names marker or clears.
        XCTAssertTrue(TabTitleFile.write(root: root, profile: profile, entries: [tab: .init(title: "Renamed", source: "", named: true)]))
        let second = TabTitleFile.load(root: root, profile: profile)
        XCTAssertFalse(second.isUnreadable)
        XCTAssertTrue(TabTitleFile.hasLostNames(root: root, profile: profile))
        XCTAssertEqual(TabTitleFile.loadLostState(root: root, profile: profile).cleared, [clearedTab])

        // Orphan discovery must include marker-only and backup-only profile remnants.
        TabTitleFile.markLostNames(root: root, profile: orphanLost)
        try Data("bad".utf8).write(to: TabTitleFile.folder(root: root).appendingPathComponent("\(orphanUnreadable.uuidString.lowercased()).unreadable"))
        let found = Set(TabTitleFile.profilesWithFiles(root: root))
        XCTAssertTrue(found.isSuperset(of: [profile, orphanLost, orphanUnreadable]))

        // Writing through a symlinked folder must refuse and return false.
        let linkRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tab-title-link-\(UUID().uuidString)", isDirectory: true)
        let realTarget = FileManager.default.temporaryDirectory.appendingPathComponent("tab-title-target-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: linkRoot)
            try? FileManager.default.removeItem(at: realTarget)
        }
        try FileManager.default.createDirectory(at: linkRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: TabTitleFile.folder(root: linkRoot), withDestinationURL: realTarget)
        XCTAssertFalse(TabTitleFile.write(root: linkRoot, profile: profile, entries: [tab: .init(title: "Blocked", source: "", named: true)]))

        TabTitleFile.clearLostNames(root: root, profile: profile)
        XCTAssertFalse(TabTitleFile.hasLostNames(root: root, profile: profile))
    }

    func testClearingTabNameDuringRecoverySurvivesRelaunchAndPublishes() async throws {
        let (a, b) = try await pair()
        let bread = a.pin("bread"), coffee = a.pin("coffee")
        TabTitleCenter.center(for: a.workspace).setName("Sourdough", of: bread)
        TabTitleCenter.center(for: a.workspace).setName("Espresso", of: coffee)
        rounds()
        let thereBread = try XCTUnwrap(b.item("bread"))
        let thereCoffee = try XCTUnwrap(b.item("coffee"))
        let root = try XCTUnwrap(TabTitleCenter.center(for: b.workspace).storageRoot)

        // Turn Sync off on B, corrupt title file, relaunch, then explicitly clear Coffee (already nil locally!).
        await b.center.turnOff()
        try await b.relaunch { _ in
            TabTitleIO.queue.sync {}
            try Data("{ not names".utf8).write(to: TabTitleFile.url(root: root, profile: thereBread.profileID))
        }
        XCTAssertTrue(TabTitleCenter.center(for: b.workspace).profilesWithLostNames.contains(thereBread.profileID))
        XCTAssertNil(TabTitleCenter.center(for: b.workspace).name(of: thereCoffee.id))
        TabTitleCenter.center(for: b.workspace).setName(nil, of: thereCoffee.id)
        XCTAssertTrue(TabTitleCenter.center(for: b.workspace).clearedNamesWhileLost.contains(thereCoffee.id))
        TabTitleCenter.center(for: b.workspace).flush()

        // Relaunch again while Sync is still off: the explicit clear must persist in <profile>.lost.
        try await b.relaunch()
        XCTAssertTrue(TabTitleCenter.center(for: b.workspace).profilesWithLostNames.contains(thereBread.profileID))
        XCTAssertTrue(TabTitleCenter.center(for: b.workspace).clearedNamesWhileLost.contains(thereCoffee.id))

        // Reconnecting restores Bread from iCloud while publishing B's explicit clear of Coffee.
        try await b.turnOn()
        rounds()
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: thereBread.id), "Sourdough")
        XCTAssertEqual(TabTitleCenter.center(for: a.workspace).name(of: bread), "Sourdough")
        XCTAssertNil(TabTitleCenter.center(for: b.workspace).name(of: thereCoffee.id))
        XCTAssertNil(TabTitleCenter.center(for: a.workspace).name(of: coffee))
        XCTAssertFalse(TabTitleCenter.center(for: b.workspace).profilesWithLostNames.contains(thereBread.profileID))
        XCTAssertFalse(TabTitleFile.hasLostNames(root: root, profile: thereBread.profileID))
    }

    func testLostNameMarkerStaysWhenTitleFileWriteFails() async throws {
        let (a, _) = try await pair()
        let bread = a.pin("bread")
        let titles = TabTitleCenter.center(for: a.workspace)
        let profile = try XCTUnwrap(a.item("bread")).profileID
        let root = try XCTUnwrap(titles.storageRoot)
        let file = TabTitleFile.url(root: root, profile: profile)
        titles.markLostNames(in: profile)
        titles.setName("Sourdough", of: bread)
        TabTitleIO.queue.sync {}

        // Replace the profile's JSON file path with a directory so writing the recovered JSON fails.
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }

        let failed = titles.lostNamesWereAsked([profile])
        XCTAssertEqual(failed, [profile])
        XCTAssertTrue(titles.profilesWithLostNames.contains(profile))
        XCTAssertTrue(TabTitleFile.hasLostNames(root: root, profile: profile))
    }

    func testCrashBetweenClearMarkerAndJSONWriteHonorsClearOnRelaunch() async throws {
        let (a, b) = try await pair()
        let bread = a.pin("bread"), coffee = a.pin("coffee")
        TabTitleCenter.center(for: a.workspace).setName("Sourdough", of: bread)
        TabTitleCenter.center(for: a.workspace).setName("Espresso", of: coffee)
        rounds()
        let thereBread = try XCTUnwrap(b.item("bread"))
        let thereCoffee = try XCTUnwrap(b.item("coffee"))
        let root = try XCTUnwrap(TabTitleCenter.center(for: b.workspace).storageRoot)
        let profile = thereBread.profileID

        // Simulate a crash while Sync is off after `.lost` recorded the clear for Coffee, while the valid JSON still
        // holds Coffee's stale name ("Espresso").
        await b.center.turnOff()
        try await b.relaunch { _ in
            TabTitleIO.queue.sync {}
            XCTAssertTrue(TabTitleFile.write(root: root, profile: profile, entries: [
                thereCoffee.id: .init(title: "Espresso", source: "", named: true),
            ]))
            TabTitleFile.markLostNames(root: root, profile: profile, cleared: [thereCoffee.id])
        }

        let bTitles = TabTitleCenter.center(for: b.workspace)
        XCTAssertTrue(bTitles.profilesWithLostNames.contains(profile))
        XCTAssertTrue(bTitles.clearedNamesWhileLost.contains(thereCoffee.id))
        XCTAssertNil(bTitles.name(of: thereCoffee.id), "marker clear must win over stale JSON name after crash")

        try await b.turnOn()
        rounds()
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: thereBread.id), "Sourdough")
        XCTAssertEqual(TabTitleCenter.center(for: a.workspace).name(of: bread), "Sourdough")
        XCTAssertNil(TabTitleCenter.center(for: b.workspace).name(of: thereCoffee.id))
        XCTAssertNil(TabTitleCenter.center(for: a.workspace).name(of: coffee))
        XCTAssertNil(TabTitleFile.read(root: root, profile: profile)[thereCoffee.id])
        XCTAssertFalse(TabTitleFile.hasLostNames(root: root, profile: profile))
    }

    func testClearThenRenameCrashWindowNeverResurrectsOldJSONName() async throws {
        let (a, b) = try await pair()
        let coffee = a.pin("coffee")
        TabTitleCenter.center(for: a.workspace).setName("A", of: coffee)
        rounds()
        let thereCoffee = try XCTUnwrap(b.item("coffee"))
        let root = try XCTUnwrap(TabTitleCenter.center(for: b.workspace).storageRoot)
        let profile = thereCoffee.profileID

        // Start with Sync off and the profile recovering while the valid JSON still holds old name "A".
        await b.center.turnOff()
        try await b.relaunch { _ in
            TabTitleIO.queue.sync {}
            XCTAssertTrue(TabTitleFile.write(root: root, profile: profile, entries: [
                thereCoffee.id: .init(title: "A", source: "", named: true),
            ]))
            TabTitleFile.markLostNames(root: root, profile: profile)
        }

        // Clear the name, then rename it to "B", and simulate a crash before the debounced title JSON write runs.
        let bTitles = TabTitleCenter.center(for: b.workspace)
        bTitles.setName(nil, of: thereCoffee.id)
        bTitles.setName("B", of: thereCoffee.id)
        TabTitleIO.queue.sync {}
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profile)[thereCoffee.id]?.title, "A",
                       "precondition: stale JSON still holds A before debounced write")
        XCTAssertEqual(TabTitleFile.loadLostState(root: root, profile: profile).renamed[thereCoffee.id], "B")

        // Relaunch directly from the crashed on-disk pair (stale JSON = "A", `.lost` = renamed {"B"}).
        // (Write JSON = "A" inside relaunch's meanwhile closure because normal quit would flush "B".)
        try await b.relaunch { _ in
            TabTitleIO.queue.sync {}
            XCTAssertTrue(TabTitleFile.write(root: root, profile: profile, entries: [
                thereCoffee.id: .init(title: "A", source: "", named: true),
            ]))
            TabTitleFile.markLostNames(root: root, profile: profile, renamed: [thereCoffee.id: "B"])
        }

        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: thereCoffee.id), "B",
                       "crash after clear-then-rename must keep B and never resurrect A")
        try await b.turnOn()
        rounds()
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: thereCoffee.id), "B")
        XCTAssertEqual(TabTitleCenter.center(for: a.workspace).name(of: coffee), "B")
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profile)[thereCoffee.id]?.title, "B")
        XCTAssertFalse(TabTitleFile.hasLostNames(root: root, profile: profile))
    }

    func testADamagedFileOfNamesWhileSyncIsOffIsRestoredOnReconnect() async throws {
        let (a, b) = try await pair()
        let bread = a.pin("bread"), tea = a.pin("tea")
        TabTitleCenter.center(for: a.workspace).setName("Sourdough", of: bread)
        TabTitleCenter.center(for: a.workspace).setName("Oolong", of: tea)
        rounds()
        let thereBread = try XCTUnwrap(b.item("bread"))
        let thereTea = try XCTUnwrap(b.item("tea"))
        let root = try XCTUnwrap(TabTitleCenter.center(for: b.workspace).storageRoot)

        // Turn Sync off on B, corrupt B's title file, rename only Tea (overwriting JSON), then relaunch again while still off.
        await b.center.turnOff()
        try await b.relaunch { _ in
            TabTitleIO.queue.sync {}
            try Data("{ not names".utf8).write(to: TabTitleFile.url(root: root, profile: thereBread.profileID))
        }
        XCTAssertTrue(TabTitleCenter.center(for: b.workspace).profilesWithLostNames.contains(thereBread.profileID))
        TabTitleCenter.center(for: b.workspace).setName("Green Tea", of: thereTea.id)
        TabTitleCenter.center(for: b.workspace).flush()

        try await b.relaunch()
        XCTAssertTrue(TabTitleCenter.center(for: b.workspace).profilesWithLostNames.contains(thereBread.profileID))
        XCTAssertNil(TabTitleCenter.center(for: b.workspace).name(of: thereBread.id))

        // Reconnecting Sync must restore Bread's name from iCloud (never delete it) while keeping B's explicit rename of Tea.
        try await b.turnOn()
        rounds()
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: thereBread.id), "Sourdough")
        XCTAssertEqual(TabTitleCenter.center(for: a.workspace).name(of: bread), "Sourdough")
        XCTAssertEqual(TabTitleCenter.center(for: b.workspace).name(of: thereTea.id), "Green Tea")
        XCTAssertEqual(TabTitleCenter.center(for: a.workspace).name(of: tea), "Green Tea")
        XCTAssertFalse(TabTitleCenter.center(for: b.workspace).profilesWithLostNames.contains(thereBread.profileID))
    }

    func testADeletedSpaceIsAnnouncedAndCanBePutBack() async throws {
        let (a, b) = try await pair()
        let garden = try a.workspace.createSpace(name: "Garden", theme: SpaceTheme.allCases[1], profileID: a.home.profileID)
        for page in ["roses", "soil"] { a.pin(page, in: garden) }
        rounds()
        XCTAssertNotNil(b.space("Garden"))
        try a.workspace.deleteSpace(garden.id)
        rounds()
        XCTAssertNil(b.space("Garden"))
        XCTAssertEqual(b.notices.map(\.title), ["Garden was deleted on your MacBook Pro"])
        XCTAssertTrue(a.notices.isEmpty)
        b.center.putBack(try XCTUnwrap(b.notices.first?.recordName))
        rounds()
        assertSame()
        XCTAssertNotNil(a.space("Garden"))
        XCTAssertEqual(a.item("soil")?.section, .pinned)
    }

    /// Bug class: notes don't sync, so whoever deletes a Space on one Mac doesn't see that it has some on another. They went to
    /// the Library there, without a word when the Space had no pinned tab.
    func testADeletedSpaceSaysWhatElseWentWithIt() async throws {
        let (a, b) = try await pair()
        let garden = try a.workspace.createSpace(name: "Garden", theme: SpaceTheme.allCases[1], profileID: a.home.profileID)
        rounds()
        let there = try XCTUnwrap(b.space("Garden"))
        XCTAssertNotNil(b.workspace.newNote(in: there))
        _ = b.workspace.newEasel(in: there)
        try a.workspace.deleteSpace(garden.id)
        rounds()
        XCTAssertNil(b.space("Garden"))
        XCTAssertEqual(b.notices.map(\.message), ["That Space had 1 note and 1 Sketchbook here. Aere keeps them for 30 days in the Library."])
        XCTAssertEqual(SyncText.deletedSpace(tabs: 2, notes: 0, sketchbooks: 0, liveFolders: 0), "That Space had 2 pinned tabs here. Aere keeps them for 30 days in the Library.")
        XCTAssertEqual(SyncText.deletedSpace(tabs: 0, notes: 0, sketchbooks: 0, liveFolders: 1), "1 Live Folder went with it.")
        XCTAssertEqual(SyncText.deletedSpace(tabs: 1, notes: 0, goneNotes: 2, sketchbooks: 0, liveFolders: 1),
                       "That Space had 1 pinned tab here. Aere keeps it for 30 days in the Library. 2 notes and 1 Live Folder went with it.")
        XCTAssertNil(SyncText.deletedSpace(tabs: 0, notes: 0, sketchbooks: 0, liveFolders: 0))
    }

    func testALostConnectionAndARelaunchLoseNothing() async throws {
        let (a, b) = try await pair()
        for number in 0..<30 { a.pin("page\(number)") }
        a.center.noteChanges()
        a.transport.send(limit: 7)
        try await a.relaunch()
        XCTAssertTrue(a.center.isOn)
        XCTAssertGreaterThan(a.center.waitingCount, 0)
        b.transport.batchSize = 1
        b.transport.deliver = { $0.shuffled() + $0 }
        rounds()
        assertSame()
        XCTAssertEqual(b.workspace.items.values.filter { $0.section == .pinned }.count, 30)
        // Nothing changed: nothing is sent.
        let tag = cloud.changes(since: 0).tag
        try await b.relaunch()
        rounds()
        XCTAssertEqual(cloud.changes(since: 0).tag, tag)
    }

    func testOnlyWhatShouldLeaveTheMacDoes() async throws {
        let (a, _) = try await pair()
        a.pin("bread")
        // (What is open in Today goes along as a list: `SyncOpenTabsUnitTests`.)
        let today = a.workspace.openTab(url: URL(string: "https://private.example/")!, in: a.home, after: nil, load: false)
        XCTAssertEqual(today.section, .today)
        a.center.setSharesTabs(false)
        rounds()
        a.clockError = 3600
        rounds()
        let records = cloud.changes(since: 0).records
        XCTAssertFalse(records.contains { $0.payload?.fields.values.contains { $0.value?.contains("private.example") == true } ?? true })
        XCTAssertEqual(Set(records.compactMap { SyncKind.parse($0.name)?.kind }).subtracting(SyncKind.allCases), [])
    }

    func testSettingsAndFlightPathsFollow() async throws {
        let (a, b) = try await pair()
        a.settings.setSearchEngine(.duckDuckGo)
        let id = UUID()
        a.settings.siteSearch.replaceAll(a.settings.siteSearch.engines + [SiteSearchEngine(id: id, keyword: "bake", name: "Bakery", template: "https://bread.example/?q=%s")])
        a.workspace.airTraffic.replaceRules([ATCRuleRecord(id: UUID(), sortOrder: 0, kind: .host, pattern: "bread.example", targetSpaceID: a.home.id,
                                                           isEnabled: true, createdAt: Date())])
        rounds()
        XCTAssertEqual(b.settings.searchEngine, .duckDuckGo)
        XCTAssertEqual(b.settings.siteSearch.engines.last?.keyword, "bake")
        XCTAssertEqual(b.workspace.airTraffic.rules.first?.targetSpaceID, b.home.id, "the other Mac's id of the Space")
        // A part that is off stays as it is here.
        b.center.setPart(.choices, false)
        a.settings.setSearchEngine(.google)
        rounds()
        XCTAssertEqual(b.settings.searchEngine, .duckDuckGo)
        b.center.setPart(.choices, true)
        rounds()
        XCTAssertEqual(b.settings.searchEngine, .google)
    }

    func testWhoIsAskedFollows() async throws {
        let (a, b) = try await pair()
        rounds()
        a.settings.setAskProvider(.claude)
        rounds()
        XCTAssertEqual(b.settings.askProvider, .claude)
        a.settings.setAskCustomTemplate("https://me:secret@ai.example/?q=%s")
        a.settings.setAskProvider(.custom)
        rounds()
        XCTAssertEqual(b.settings.askProvider, .custom)
        XCTAssertEqual(b.settings.askCustomTemplate, "https://ai.example/?q=%s", "a password stays where it was written")
        XCTAssertEqual(a.settings.askCustomTemplate, "https://me:secret@ai.example/?q=%s")
        b.settings.setAskProvider(.none)
        rounds()
        XCTAssertEqual(a.settings.askProvider, .none)
    }

    func testTurningOffRemovingAndDeletingKeepEverythingHere() async throws {
        let (a, b) = try await pair()
        a.pin("bread")
        rounds()
        a.center.remove(mac: b.center.macID)
        rounds()
        XCTAssertFalse(b.center.isOn)
        XCTAssertEqual(b.center.offReason, .removedFromAnotherMac)
        XCTAssertNotNil(b.item("bread"))
        // On again, with what changed meanwhile.
        a.pin("news")
        a.sync()
        b.pin("maps")
        try await b.turnOn()
        rounds()
        assertSame()
        XCTAssertNotNil(a.item("maps"))
        await a.center.turnOff()
        XCTAssertFalse(a.center.isOn)
        b.sync()
        XCTAssertEqual(b.center.macs.map(\.name), ["Mac mini"])
        try await a.turnOn()
        let problem = await a.center.deleteCloudCopy()
        XCTAssertNil(problem)
        rounds()
        XCTAssertEqual([a.center.isOn, b.center.isOn], [false, false])
        XCTAssertEqual(b.center.offReason, .copyDeleted)
        XCTAssertTrue(cloud.changes(since: 0).records.isEmpty)
        XCTAssertNotNil(b.item("news"))
    }

    func testAnotherAccountOrARestoredBackupNeverMixesThings() async throws {
        let (a, b) = try await pair()
        a.pin("bread")
        rounds()
        a.transport.accountID = "someone else"
        a.center.transportAccountChanged()
        let paused = await waitUntil { a.center.problem == .otherAccount }
        XCTAssertTrue(paused)
        a.pin("secret")
        rounds()
        XCTAssertNil(b.item("secret"))
        a.transport.accountID = b.transport.accountID
        a.center.transportAccountChanged()
        let resumed = await waitUntil { a.center.problem == nil }
        XCTAssertTrue(resumed)
        rounds()
        XCTAssertNotNil(b.item("secret"))
        b.settings.defaults.set(true, forKey: SyncCenter.restoredKey)
        try await b.relaunch()
        XCTAssertFalse(b.center.isOn)
        XCTAssertEqual(b.center.offReason, .backupRestored)
    }

    // MARK: Found in review

    func testAnotherAccountsCopyIsNeitherTakenNorDeleted() async throws {
        let (a, _) = try await pair()
        a.transport.accountID = "someone else"
        let problem = await a.center.deleteCloudCopy()
        XCTAssertEqual(problem, .otherAccount)
        XCTAssertFalse(cloud.changes(since: 0).records.isEmpty)
        try await a.relaunch()
        // Someone else signs in between the question and the answer.
        let c = try await mac("Third Mac")
        _ = await c.center.look()
        c.transport.accountID = "someone else"
        do {
            try await c.center.turnOn()
            XCTFail("turned on for another account")
        } catch SyncCenter.TurnOnError.accountChanged {}
        XCTAssertFalse(c.center.isOn)
        XCTAssertEqual(c.backups, 0, "nothing was replaced, so no backup has to stay for a month")
    }

    /// Bug class: a Mac that had joined keeps its own ids. The copy it makes anew has the same things under other names, so a
    /// Mac that went on from where it was got every Space and profile twice.
    func testTurningOnAgainAfterTheCopyWasMadeAnewJoinsIt() async throws {
        let (a, b) = try await pair()
        ["bread", "news"].forEach { a.pin($0) }
        rounds()
        await a.center.turnOff()
        try await makeAnew(b, without: "news")
        let backups = a.backups
        try await a.turnOn()
        rounds()
        assertEverythingOnce(a, b)
        XCTAssertEqual(a.backups, backups + 1)
    }

    /// Bug class: the copy was deleted and made again while this Mac wasn't looking, and only its change token is refused.
    func testACopyMadeAnewUnnoticedTurnsSyncOffAndCanBeJoined() async throws {
        let (a, b) = try await pair()
        ["bread", "news"].forEach { a.pin($0) }
        rounds()
        a.transport.onlyTokensRunOut = true
        try await makeAnew(b, without: "news")
        let before = a.sidebar
        a.sync()
        XCTAssertFalse(a.center.isOn)
        XCTAssertEqual(a.center.offReason, .copyDeleted)
        XCTAssertEqual(a.sidebar, before, "nothing of the new copy is taken in unasked")
        try await a.turnOn()
        rounds()
        assertEverythingOnce(a, b)
    }

    private func makeAnew(_ mac: SyncMac, without page: String) async throws {
        let problem = await mac.center.deleteCloudCopy()
        XCTAssertNil(problem)
        _ = mac.workspace.delete(try XCTUnwrap(mac.item(page)).id)
        try await mac.turnOn()
    }

    private func assertEverythingOnce(_ a: SyncMac, _ b: SyncMac, line: UInt = #line) {
        assertSame(line: line)
        for mac in [a, b] {
            XCTAssertTrue(mac.center.isOn, line: line)
            XCTAssertEqual(mac.center.waitingCount, 0, line: line)
            XCTAssertNotNil(mac.item("news"), line: line)
            XCTAssertEqual(mac.workspace.items.values.filter { $0.section == .pinned }.count, 2, line: line)
            XCTAssertEqual(mac.workspace.visibleSpaces.count, 1, line: line)
            XCTAssertEqual(mac.workspace.visibleProfiles.count, 1, line: line)
            XCTAssertEqual(mac.center.macs.count, 2, "a Mac that joined anew is on the list once", line: line)
        }
    }

    // MARK: Turned on one right after the other

    /// Bug class: a Mac matched its things with what iCloud had when the person turned it on. While the other Mac hadn't sent
    /// anything yet that was nothing, and every Space and tab was there twice.
    func testTwoMacsTurnedOnAtOnceShowNothingTwice() async throws {
        let (a, b) = try await twoAlike()
        for mac in [a, b] { _ = await mac.center.look() }
        try await a.center.turnOn()
        try await b.center.turnOn()
        rounds()
        assertAlikeOnce(a, b)
    }

    /// The same at the same moment: both have read iCloud before either writes there.
    func testOnlyOneOfTwoMacsGetsTheTurn() async throws {
        let (a, b) = try await twoAlike()
        for mac in [a, b] { _ = await mac.center.look() }
        for mac in [a, b] { try await mac.center.turnOn() }
        for mac in [a, b] { mac.transport.receive() }
        for mac in [a, b] { mac.transport.send() }
        XCTAssertEqual(cloud.changes(since: 0).records.map(\.name), [SyncTurn.name], "nothing goes out before it is clear who is first")
        for mac in [b, a] { mac.transport.receive() }
        XCTAssertEqual(b.center.macAhead, "MacBook Pro")
        XCTAssertFalse(b.center.isUpToDate)
        XCTAssertTrue(SyncText.status(b.center).contains("MacBook Pro is still sending"))
        XCTAssertEqual(b.center.recordsToSend().map(\.name), [])
        rounds()
        assertAlikeOnce(a, b)
        XCTAssertNil(b.center.macAhead)
        XCTAssertEqual([a.center.arrival, b.center.arrival], [nil, nil])
    }

    func testAMacWaitsForOneThatIsStillSending() async throws {
        let (a, b) = try await twoAlike()
        _ = await b.center.look()
        try await sendHalf(a)
        // Turned on with what it saw before the other one began.
        try await b.center.turnOn()
        let before = b.sidebar
        b.sync()
        XCTAssertEqual(b.sidebar, before, "half of the other Mac's things aren't shown beside this one's")
        // One that asks now hears why it has to wait.
        let c = try await mac("iMac")
        c.center.patience = .zero
        guard case .problem(.failed(let why)) = await c.center.look() else { return XCTFail("offered half of what is there") }
        XCTAssertEqual(why, "Your MacBook Pro is still sending its things to iCloud")
        a.transport.isOffline = false
        a.pin("late")
        rounds()
        XCTAssertNil(b.center.arrival)
        _ = await c.center.look()
        try await c.center.turnOn()
        rounds()
        assertSame()
        XCTAssertEqual(b.workspace.items.values.filter { $0.section == .pinned && $0.kind == .tab }.count, 6, b.sidebar)
        XCTAssertEqual(b.workspace.visibleSpaces.map(\.name).sorted(), ["Home", "Work"])
    }

    /// The first one's lid was closed half way. The next doesn't wait for ever, and the first joins what it finds later.
    func testAMacThatVanishesHalfWayIsPassedAndJoinsLater() async throws {
        let (a, b) = try await twoAlike()
        _ = await b.center.look()
        try await sendHalf(a)
        try await b.center.turnOn()
        b.sync()
        XCTAssertEqual(b.center.macAhead, "MacBook Pro")
        b.clockError = SyncTurn.isLostAfter + 1
        b.sync()
        XCTAssertNil(b.center.arrival)
        // Its next batch was on the way.
        a.transport.isOffline = false
        let sent = cloud.changes(since: 0).tag
        a.transport.send()
        XCTAssertEqual(cloud.changes(since: 0).tag, sent, "sent although another Mac had the turn meanwhile")
        XCTAssertEqual(a.center.arrival, .waiting)
        a.transport.isOffline = true
        // Meanwhile a tab iCloud has went into a Space it doesn't know yet.
        let play = try a.workspace.createSpace(name: "Play", theme: .paper, profileID: a.home.profileID)
        let known = try XCTUnwrap(a.workspace.items.values.first { $0.kind == .tab && a.center.ledger.record(.item, id: $0.id.uuidString)?.server != nil })
        _ = a.workspace.move(known.id, to: .pinned, parentID: nil, index: 0, in: play)
        _ = try b.workspace.createSpace(name: "Play", theme: .paper, profileID: b.home.profileID)
        b.sync()
        try await a.relaunch()
        a.transport.isOffline = false
        rounds()
        assertSame()
        for mac in [a, b] {
            XCTAssertEqual(mac.workspace.visibleSpaces.map(\.name).sorted(), ["Home", "Play", "Work"], mac.sidebar)
            XCTAssertEqual(mac.workspace.items.values.filter { $0.section == .pinned && $0.kind == .tab }.count, 5, mac.sidebar)
            XCTAssertEqual(mac.center.waitingCount, 0)
            XCTAssertNil(mac.center.arrival)
        }
    }

    /// While one joins, a Mac that has synced for long deletes a Space the first keeps tabs in that iCloud doesn't know yet.
    func testASpaceDeletedWhileAMacWaitsStaysForItsTabs() async throws {
        let (a, b) = try await pair()
        let work = try b.workspace.createSpace(name: "Work", theme: .paper, profileID: b.home.profileID)
        let garden = try b.workspace.createSpace(name: "Garden", theme: .paper, profileID: b.home.profileID)
        rounds()
        let c = try await mac("iMac")
        let mine = try c.workspace.createSpace(name: "Work", theme: .paper, profileID: c.home.profileID)
        c.pin("tickets", in: mine)
        XCTAssertNotNil(c.workspace.newNote(in: try c.workspace.createSpace(name: "Garden", theme: .paper, profileID: c.home.profileID)))
        _ = await c.center.look()
        try await c.center.turnOn()
        for space in [work, garden] { try b.workspace.deleteSpace(space.id) }
        b.sync()
        a.sync()
        XCTAssertNil(a.space("Work"))
        rounds()
        assertSame()
        for mac in [a, b, c] {
            XCTAssertEqual(mac.item("tickets")?.spaceID, mac.space("Work")?.id, mac.name)
            XCTAssertNil(mac.space("Garden"), mac.name)
        }
        XCTAssertNotNil(a.item("tickets"))
        XCTAssertEqual(c.notices.map(\.title), ["Garden was deleted on your Mac mini"])
    }

    func testAFullICloudAndTurningOffHalfWayDoubleNothing() async throws {
        let (a, b) = try await twoAlike()
        cloud.isFull = true
        for mac in [a, b] { _ = await mac.center.look() }
        for mac in [a, b] { try await mac.center.turnOn() }
        rounds()
        XCTAssertEqual(a.center.problem, .storageFull)
        cloud.isFull = false
        a.transport.receive()
        a.transport.send()
        a.transport.receive()
        a.transport.send(limit: 3)
        await a.center.turnOff()
        XCTAssertNil(cloud.changes(since: 0).records.first { $0.name == SyncTurn.name }?.payload?[SyncTurn.mac], "the turn is free again")
        rounds()
        XCTAssertNil(b.center.arrival)
        try await a.turnOn()
        rounds()
        assertAlikeOnce(a, b)
    }

    /// What was chosen on the Mac that came first counts, as when the question is asked.
    func testTheSecondMacsChoicesDontReplaceTheFirsts() async throws {
        let (a, b) = try await twoAlike()
        a.settings.setSearchEngine(.duckDuckGo)
        b.settings.setSearchEngine(.google)
        for mac in [a, b] { _ = await mac.center.look() }
        for mac in [a, b] { try await mac.center.turnOn() }
        rounds()
        XCTAssertEqual([a.settings.searchEngine, b.settings.searchEngine], [.duckDuckGo, .duckDuckGo])
        assertAlikeOnce(a, b)
        try await b.relaunch()
        rounds()
        assertAlikeOnce(a, b)
    }

    /// Turned on, with some of its things in iCloud and some not. Then its connection is gone: it would go on by itself while the
    /// test waits for something.
    private func sendHalf(_ mac: SyncMac) async throws {
        _ = await mac.center.look()
        try await mac.center.turnOn()
        mac.transport.receive()
        mac.transport.send()
        mac.transport.receive()
        XCTAssertEqual(mac.center.arrival, .sending)
        // That it has the turn, the profile, two Spaces, the folder and one of the tabs.
        mac.transport.send(limit: 6)
        XCTAssertGreaterThan(mac.center.waitingCount, 0)
        mac.transport.isOffline = true
    }

    /// Two Macs of one person who keeps them alike by hand.
    private func twoAlike() async throws -> (SyncMac, SyncMac) {
        let a = try await mac("MacBook Pro"), b = try await mac("Mac mini")
        for mac in [a, b] {
            let work = try mac.workspace.createSpace(name: "Work", theme: SpaceTheme.allCases[2], profileID: mac.home.profileID)
            ["bread", "news", "maps"].forEach { mac.pin($0) }
            let tab = mac.pin("tickets", in: work)
            mac.workspace.newFolder(in: work, containing: tab, name: "Now")
        }
        b.pin("own")
        return (a, b)
    }

    private func assertAlikeOnce(_ a: SyncMac, _ b: SyncMac, line: UInt = #line) {
        assertSame(line: line)
        for mac in [a, b] {
            XCTAssertEqual(mac.workspace.items.values.filter { $0.section == .pinned && $0.kind == .tab }.count, 5, "\(mac.name)\n\(mac.sidebar)", line: line)
            XCTAssertEqual(mac.workspace.items.values.filter { $0.section == .pinned && $0.kind == .folder }.count, 1, mac.name, line: line)
            XCTAssertEqual(mac.workspace.visibleSpaces.map(\.name).sorted(), ["Home", "Work"], mac.name, line: line)
            XCTAssertEqual(mac.workspace.visibleProfiles.count, 1, mac.name, line: line)
            XCTAssertEqual(mac.center.waitingCount, 0, mac.name, line: line)
            XCTAssertEqual(mac.center.macs.count, 2, mac.name, line: line)
        }
    }

    /// Bug class: a tab's new name waited until the person left Aere.
    func testANameGivenToATabIsNotedByItself() async throws {
        let (a, _) = try await pair()
        let tab = a.pin("bread")
        rounds()
        // What the pin announced still waits its hour here; nothing after it would be looked at.
        try await a.relaunch()
        a.center.changeDelay = .zero
        TabTitleCenter.center(for: a.workspace).setName("Sourdough", of: tab)
        let isWaiting = await waitUntil { a.center.waitingCount > 0 }
        XCTAssertTrue(isWaiting)
    }

    /// Bug class: a database whose version was set back has the tables of the later steps already. Such a step has to pass over
    /// them, or Aere can't open the database at all.
    func testADatabaseWhoseVersionWasSetBackOpensAndKeepsWhatSyncKnows() async throws {
        let (a, b) = try await pair()
        a.pin("bread")
        rounds()
        let known = await a.store.syncRecords().count
        XCTAssertGreaterThan(known, 1)
        try await a.relaunch { try $0.execute("PRAGMA user_version = 32") }  // before sync's step, the 33rd
        let after = await a.store.syncRecords().count
        XCTAssertEqual(after, known)
        XCTAssertTrue(a.center.isOn)
        a.pin("news")
        rounds()
        assertSame()
        XCTAssertNotNil(b.item("news"))
    }

    func testAnAddressKeepsItsSignInHere() async throws {
        let (a, b) = try await pair()
        let item = a.workspace.openTab(url: URL(string: "http://admin:pw@router.example/")!, in: a.home, after: nil, load: false)
        a.workspace.pin(item.id)
        rounds()
        XCTAssertNil(b.item("router")?.url?.password)
        TabTitleCenter.center(for: b.workspace).setName("Router", of: try XCTUnwrap(b.item("router")).id)
        rounds()
        assertSame()
        XCTAssertEqual(a.item("router")?.url?.password, "pw")
    }

    /// Three Macs, a few hundred random changes, connections that come and go: in the end all of them show the same.
    /// `AERE_FIRST_SEED=7 AERE_SEQUENCES=40 tools/unit.sh -only-testing:…` runs others.
    func testRandomChangesEndUpTheSameEverywhere() async throws {
        let environment = ProcessInfo.processInfo.environment
        let first = environment["AERE_FIRST_SEED"].flatMap(UInt64.init) ?? 1, count = environment["AERE_SEQUENCES"].flatMap(UInt64.init) ?? 6
        var compared = 0
        for seed in first..<first + max(count, 1) { compared += try await runRandomChanges(seed: seed) }
        XCTAssertGreaterThan(compared, Int(count) * 3, "hardly anything was left to compare")
    }

    /// Answers how many tabs and folders there were in the end.
    private func runRandomChanges(seed: UInt64) async throws -> Int {
        var random = SyncTestRandom(state: seed)
        let cloud = PracticeCloud()
        var macs: [SyncMac] = []
        for name in ["one", "two", "three"] { macs.append(try await SyncMac(name, cloud)) }
        defer { macs.forEach { $0.remove() } }
        for mac in macs { try await mac.turnOn() }
        for step in 0..<150 {
            let mac = macs.randomElement(using: &random)!, workspace = mac.workspace!
            let space = workspace.visibleSpaces.randomElement(using: &random)!
            let pinned = workspace.items.values.filter { $0.section == .pinned && $0.spaceID == space.id }.sorted { ($0.url?.absoluteString ?? $0.title) < ($1.url?.absoluteString ?? $1.title) }
            let folders = pinned.filter { $0.kind == .folder }
            switch Int.random(in: 0..<19, using: &random) {
            case 0...2: mac.pin("p\(step)", in: space)
            case 3: _ = workspace.newFolder(in: space, containing: pinned.randomElement(using: &random)?.id, name: "F\(step)")
            case 4: if let item = pinned.randomElement(using: &random) { _ = workspace.delete(item.id) }
            case 5, 6:
                if let item = pinned.randomElement(using: &random) {
                    _ = workspace.move(item.id, to: .pinned, parentID: folders.filter { $0.id != item.id }.randomElement(using: &random)?.id,
                                       index: Int.random(in: 0...4, using: &random), in: workspace.visibleSpaces.randomElement(using: &random)!)
                }
            case 7: if workspace.visibleSpaces.count < 5 { _ = try? workspace.createSpace(name: "S\(step % 7)", theme: SpaceTheme.allCases[step % SpaceTheme.allCases.count], profileID: space.profileID) }
            case 8: if workspace.visibleSpaces.count > 2 { try? workspace.deleteSpace(space.id) }
            case 9: try? workspace.updateSpace(space.id, name: "R\(step % 5)", theme: space.theme, profileID: space.profileID)
            case 10: if let folder = folders.randomElement(using: &random) { try? workspace.renameFolder(folder.id, to: "N\(step)") }
            case 11: if let tab = pinned.filter({ $0.kind == .tab }).randomElement(using: &random) { workspace.addToFavorites(tab.id) }
            case 12:
                let favorites = workspace.items.values.filter { $0.section == .favorite && $0.profileID == space.profileID }.sorted { ($0.url?.absoluteString ?? "") < ($1.url?.absoluteString ?? "") }
                if let favorite = favorites.randomElement(using: &random) {
                    if Bool.random(using: &random) { _ = workspace.move(favorite.id, to: .pinned, parentID: nil, index: 0, in: space) } else { workspace.removeFromFavorites(favorite.id, to: space) }
                }
            case 13: if let tab = pinned.filter({ $0.kind == .tab }).randomElement(using: &random) { workspace.unpin(tab.id) }
            case 14: if let tab = pinned.filter({ $0.kind == .tab }).randomElement(using: &random) { TabTitleCenter.center(for: workspace).setName(step % 3 == 0 ? nil : "T\(step)", of: tab.id) }
            case 15: mac.clockError = Double.random(in: -7200...7200, using: &random)
            case 16:
                if workspace.visibleProfiles.count < 3 { _ = try? workspace.createProfileWithSpace(name: "P\(step % 4)") }
                else if let profile = workspace.visibleProfiles.randomElement(using: &random) { try? workspace.updateSpace(space.id, name: space.name, theme: space.theme, profileID: profile.id) }
            case 17: try await mac.relaunch()
            default: mac.transport.isOffline.toggle()
            }
            if Bool.random(using: &random) { mac.sync() } else { mac.center.noteChanges() }
        }
        macs.forEach { $0.transport.isOffline = false }
        for _ in 0..<8 {
            macs.forEach { $0.sync() }
            // The names in a profile another Mac made are read from the disk before they count.
            for mac in macs { try await mac.readNames() }
        }
        for mac in macs {
            XCTAssertEqual(mac.sidebar, macs[0].sidebar, "seed \(seed), Mac \(mac.name)")
            XCTAssertEqual(mac.center.waitingCount, 0, "seed \(seed): they keep correcting each other")
        }
        return macs[0].workspace.items.count
    }
}

private struct SyncTestRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
