@testable import Aere_Browser
import Foundation
import XCTest

/// A Mac of a person who syncs: a real `Workspace`, database and settings with a fake web engine, on a pretend iCloud.
@MainActor
final class SyncMac {
    let name: String
    let cloud: PracticeCloud
    private let folder: URL
    private let options: AereLaunchOptions
    private(set) var store: AereStore!
    private(set) var workspace: Workspace!
    private(set) var settings: AereSettings!
    private(set) var transport: PracticeSyncTransport!
    private(set) var center: SyncCenter!
    private(set) var notices: [SyncCenter.Notice] = []
    private(set) var backups = 0
    /// How many of them were to stay for a month.
    private(set) var keptBackups = 0
    var canBackUp = true
    /// How far this Mac's clock is off.
    var clockError: TimeInterval = 0

    init(_ name: String, _ cloud: PracticeCloud) async throws {
        self.name = name
        self.cloud = cloud
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sync-mac-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        options = AereLaunchOptions.parse(arguments: ["--ui-testing", "--ui-testing-storage-id=\(UUID().uuidString)"], environment: [:], createDirectories: false)
        try await launch()
    }

    private func launch() async throws {
        let opened = try await AereStore.open(at: folder.appendingPathComponent("aere.sqlite"))
        store = opened.0
        workspace = Workspace(store: opened.0, snapshot: opened.1, engine: FakeTabEngine(), hibernationThreshold: 1800, archiveThreshold: 43200)
        try await readNames()
        settings = AereSettings(options: options)
        transport = PracticeSyncTransport(cloud: cloud)
        center = SyncCenter(workspace: workspace, settings: settings, store: store, transport: transport, macName: name, machine: name,
                            now: { [unowned self] in Date().addingTimeInterval(clockError) }) { [unowned self] isOnlyWayBack in
            backups += 1
            if isOnlyWayBack { keptBackups += 1 }
            return canBackUp
        }
        center.isPersonBusy = { false }
        center.isInFront = { true }
        // The tests say when.
        center.changeDelay = .seconds(3600)
        await center.open { [unowned self] in notices.append($0) }
    }

    /// As a window does when it opens: until then nobody knows the names people gave the tabs of a profile.
    func readNames() async throws {
        let titles = TabTitleCenter.center(for: workspace)
        titles.sync()
        // Their files are read one after the other on this queue; each then tells the main actor.
        for _ in 0..<20 where !Set(workspace.visibleProfiles.map(\.id)).isSubset(of: titles.loadedProfiles) {
            await withCheckedContinuation { done in TabTitleIO.queue.async { Task { @MainActor in done.resume() } } }
        }
        XCTAssertTrue(Set(workspace.visibleProfiles.map(\.id)).isSubset(of: titles.loadedProfiles), "the names of the tabs were not read")
    }

    func quit() {
        center.close()
        TabTitleCenter.center(for: workspace).flush()
        workspace.shutdown()
        store.close()
    }

    /// `meanwhile` gets the closed database.
    func relaunch(_ meanwhile: (SQLiteConnection) throws -> Void = { _ in }) async throws {
        quit()
        store.close()
        try meanwhile(try SQLiteConnection(url: folder.appendingPathComponent("aere.sqlite")))
        try await launch()
    }

    func remove() {
        quit()
        if let suite = options.userDefaultsSuiteName { UserDefaults().removePersistentDomain(forName: suite) }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Sync

    func turnOn(_ way: SyncJoin.Way = .keepBoth) async throws {
        _ = await center.look()
        try await center.turnOn(way)
        sync()
    }

    /// What was changed here is noted, then one turn with iCloud.
    func sync() {
        TabTitleCenter.center(for: workspace).sync()  // as a window does after every change
        center.noteChanges()
        transport.exchange()
    }

    /// The same, once the Reading List, highlights and notes were read again.
    func syncAll() async {
        await center.readShelf()
        sync()
        await center.readShelf()
    }

    // MARK: The person

    var home: Space { workspace.visibleSpaces[0] }
    func space(_ name: String) -> Space? { workspace.visibleSpaces.first { $0.name == name } }

    @discardableResult
    func pin(_ page: String, in space: Space? = nil) -> UUID {
        let item = workspace.openTab(url: URL(string: "https://\(page).example/")!, in: space ?? home, after: nil, load: false)
        workspace.pin(item.id)
        return item.id
    }

    func item(_ page: String) -> SidebarItem? { workspace.items.values.first { $0.url?.host == "\(page).example" } }

    /// Everything that should be the same on every Mac, in words. No ids: matched things keep each Mac's own.
    var sidebar: String {
        let entities = workspace.syncEntities()
        let names = Dictionary(entities.map { ($0.id, $0["name"] ?? $0["title"] ?? "") }, uniquingKeysWith: { a, _ in a })
        return entities.map { entity in
            let fields = entity.fields.keys.sorted().compactMap { field -> String? in
                guard let value = entity[field] else { return nil }
                return "\(field)=\(entity.kind.references[field] == nil ? value : names[value] ?? "?")"
            }
            return "\(entity.kind.rawValue) \(fields.joined(separator: " "))"
        }.joined(separator: "\n")
    }
}

class SyncMacsTestCase: AereUnitTestCase {
    let cloud = PracticeCloud()
    private(set) var macs: [SyncMac] = []

    func mac(_ name: String) async throws -> SyncMac {
        let mac = try await SyncMac(name, cloud)
        macs.append(mac)
        return mac
    }

    /// Two Macs that sync, with nothing but what a fresh Aere has.
    func pair() async throws -> (SyncMac, SyncMac) {
        let a = try await mac("MacBook Pro"), b = try await mac("Mac mini")
        try await a.turnOn()
        try await b.turnOn()
        rounds()
        return (a, b)
    }

    func rounds(_ count: Int = 4) { for _ in 0..<count { macs.forEach { $0.sync() } } }

    func allRounds(_ count: Int = 4) async { for _ in 0..<count { for mac in macs { await mac.syncAll() } } }

    func assertSame(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        for mac in macs.dropFirst() { XCTAssertEqual(mac.sidebar, macs[0].sidebar, message, file: file, line: line) }
    }

    // Not the async `tearDown` (see `WorkspaceRandomTestCase`).
    override func tearDownWithError() throws {
        macs.forEach { $0.remove() }
        macs = []
        AereArtifacts.resetForTests()
        try super.tearDownWithError()
    }
}
