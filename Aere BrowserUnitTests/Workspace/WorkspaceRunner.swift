@testable import Aere_Browser
import Foundation

/// A rule the tabs and Spaces broke.
struct BrokenRule: Error, Equatable {
    /// Which rule (the shrinker keeps only action lists that still break the same one).
    var rule: String
    var detail: String
}

/// Drives one real `Workspace`, on a real database in its own temporary folder and a fake engine, through a list of
/// actions, and checks after each that it did what it should and nothing else.
final class WorkspaceRunner {
    /// What an action is meant to change. Everything not named here must be the same afterwards.
    struct Expected {
        /// Rows that may move or change.
        var aimed: Set<UUID> = []
        /// Rows that must be gone.
        var removed: Set<UUID> = []
        /// Rows that may be gone.
        var mayGo: Set<UUID> = []
        /// How many rows appear.
        var added: ClosedRange<Int> = 0...0
        /// The section an aimed row must be in afterwards (not listed: the one it was in, so a pinned tab stays pinned).
        var sections: [UUID: SidebarSection] = [:]
        /// Rows whose Split View may change, besides the aimed ones.
        var splitAimed: Set<UUID> = []
        var splitsAdded: ClosedRange<Int> = 0...0
        var spacesAimed: Set<UUID> = []
        var spacesRemoved: Set<UUID> = []
        var spacesAdded = 0
        var profilesAimed: Set<UUID> = []
        var profilesRemoved: Set<UUID> = []
        var profilesAdded = 0
        var titlesMayFollow = false
        /// More that must hold, with the state after.
        var then: ((WorkspaceState) throws -> Void)?
    }

    struct Archived: Equatable {
        var kind: String
        var profileID: UUID
    }

    /// A mistake put in on purpose, to prove the checks notice (see `WorkspaceRandomUnitTests`).
    enum PlantedBug { case moveToSpaceUnpins, closeTakesANeighbour }
    var plantedBug: PlantedBug?
    /// How long the archive may take to match. Only a failing run waits this long; the shrinker, which fails many times, sets less.
    var patience: Duration = .seconds(10)

    private let folder: URL
    private var databaseURL: URL { folder.appendingPathComponent("aere.sqlite") }
    private(set) var store: AereStore
    private(set) var engine: FakeTabEngine
    private(set) var workspace: Workspace
    private(set) var window: FakeWindow
    /// What was done, in words.
    private(set) var log: [String] = []

    /// What should be in the archive and in the notes, kept by the runner itself.
    private var archive: [UUID: Archived] = [:] {
        didSet { for id in archive.keys where oldValue[id] == nil { archivedAtStep[id] = stepCount } }
    }
    private var archivedAtStep: [UUID: Int] = [:]
    private var notes: [UUID: String] = [:]
    private var drawings: [UUID: String] = [:]

    private struct ClosedTab { var url: URL; var spot: ClosedTabSpot?; var history: Data?; var profileID: UUID }
    private var closedTabs: [ClosedTab] = []
    private var deletedFolders: [(folder: DeletedFolder, step: Int)] = []
    private var tidied: (record: TidyUndoRecord, order: [WorkspaceState.Container: [UUID]], step: Int)?
    private var stepCount = 0

    private var names: [UUID: String] = [:]
    private var counts: [String: Int] = [:]
    private var pageCount = 0

    private static let maxItems = 40, maxSpaces = 6, maxProfiles = 3
    private static let archiveThreshold: TimeInterval = 12 * 60 * 60

    /// An empty database to copy, so each run doesn't repeat every migration.
    static func makeTemplate(in folder: URL) async throws -> URL {
        let url = folder.appendingPathComponent("template.sqlite")
        let (store, _) = try await AereStore.open(at: url)
        store.close()
        return url
    }

    init(template: URL, folder: URL) async throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: template, to: folder.appendingPathComponent("aere.sqlite"))
        engine = FakeTabEngine()
        let opened = try await AereStore.open(at: folder.appendingPathComponent("aere.sqlite"))
        store = opened.0
        workspace = Self.makeWorkspace(store: opened.0, snapshot: opened.1, engine: engine)
        window = FakeWindow(workspace: workspace)
        workspace.addObserver(window)
    }

    private static func makeWorkspace(store: AereStore, snapshot: WorkspaceSnapshot, engine: FakeTabEngine) -> Workspace {
        Workspace(store: store, snapshot: snapshot, engine: engine, hibernationThreshold: 1800, archiveThreshold: archiveThreshold)
    }

    func tearDown() {
        workspace.shutdown()
        store.close()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Running

    /// Runs `actions`; returns the rule broken first and how many actions it took, or nil.
    func run(_ actions: [WorkspaceAction]) async throws -> (broken: BrokenRule, after: Int)? {
        for (index, action) in actions.enumerated() {
            do { try await step(action) } catch let broken as BrokenRule { return (broken, index + 1) }
        }
        return nil
    }

    private func step(_ action: WorkspaceAction) async throws {
        stepCount += 1
        let before = WorkspaceState(workspace)
        let shownLoaded = Set(window.displayedItemIDs.filter { workspace.items[$0]?.tab?.isLoaded == true })
        guard let expected = try await perform(action, before) else { return }
        engine.finishLoads()
        let after = WorkspaceState(workspace)
        try check(expected, before, after)
        for id in shownLoaded where window.displayedItemIDs.contains(id) && !expected.aimed.contains(id) {
            try require(workspace.items[id]?.tab?.isLoaded == true, "a tab on screen is never put to sleep", name(id))
        }
        try checkSound(after)
        try await checkArchive()
    }

    private func require(_ condition: Bool, _ rule: String, _ detail: @autoclosure () -> String = "") throws {
        if !condition { throw BrokenRule(rule: rule, detail: detail()) }
    }

    // MARK: What must hold after an action

    private func check(_ expected: Expected, _ before: WorkspaceState, _ after: WorkspaceState) throws {
        for (id, old) in before.items {
            if expected.removed.contains(id) {
                try require(after.items[id] == nil, "what was closed or deleted is gone", name(id))
                continue
            }
            guard let new = after.items[id] else {
                // A Today folder goes when the action took the last thing out of it.
                let emptied = old.kind == .folder && old.section == .today && !before.children(of: id).isEmpty
                    && before.children(of: id).allSatisfy { expected.aimed.contains($0) || expected.removed.contains($0) }
                try require(emptied || expected.mayGo.contains(id), "no action deletes something it wasn't aimed at", name(id))
                continue
            }
            let section = expected.sections[id] ?? old.section
            try require(new.section == section, old.section == .pinned && new.section != .pinned
                            ? "a pinned item stays pinned unless the action unpins it" : "an item lands in the right section",
                        "\(name(id)) is in \(new.section), expected \(section)")
            // (Add to Favorites takes the page a pinned tab shows: `keepShownPage`. A drop doesn't, checked in `drop`.)
            if old.kind == .tab, old.section != .today, new.section == old.section {
                try require(new.home == old.home, "a pinned tab keeps its address",
                            "\(name(id)): \(old.home?.absoluteString ?? "none") became \(new.home?.absoluteString ?? "none")")
            }
            if !expected.aimed.contains(id) {
                var new = new, old = old
                // A tab's title follows its page: at a quit, or when a pane wakes with its neighbour.
                if expected.titlesMayFollow || window.displayedItemIDs.contains(id) { new.title = ""; old.title = "" }
                try require(new == old, "no action changes something it wasn't aimed at", "\(name(id)): \(old) became \(new)")
            }
        }
        let added = Set(after.items.keys).subtracting(before.items.keys)
        try require(expected.added.contains(added.count), "the right number of rows appear",
                    "\(added.count) new rows, expected \(expected.added)")
        // The rows an action leaves alone keep their order.
        for (container, old) in before.order {
            let stays = { (id: UUID) in !expected.aimed.contains(id) && before.container(of: id) == container && after.container(of: id) == container }
            try require((after.order[container] ?? []).filter(stays) == old.filter(stays), "the other rows keep their order",
                        "\(old.filter(stays).map(name)) became \((after.order[container] ?? []).filter(stays).map(name))")
        }
        let touched = expected.aimed.union(expected.removed).union(expected.splitAimed)
        for old in before.splits where touched.isDisjoint(with: old.itemIDs)
            && !expected.spacesAimed.contains(old.spaceID) && !expected.spacesRemoved.contains(old.spaceID) {
            try require(after.splits.contains(old), "a Split View the action didn't touch stays as it was", "\(old.itemIDs.map(name))")
        }
        let newSplits = after.splits.filter { new in !before.splits.contains { $0.id == new.id } }
        try require(expected.splitsAdded.contains(newSplits.count), "the right number of Split Views appear", "\(newSplits.count)")

        for old in before.spaces {
            let new = after.spaces.first { $0.id == old.id }
            if expected.spacesRemoved.contains(old.id) {
                try require(new == nil, "a deleted Space is gone", old.name)
            } else if !expected.spacesAimed.contains(old.id) {
                try require(new?.name == old.name && new?.theme == old.theme && new?.profileID == old.profileID,
                            "no action changes a Space it wasn't aimed at", old.name)
            }
        }
        try require(after.spaces.count == before.spaces.count - expected.spacesRemoved.count + expected.spacesAdded,
                    "the right number of Spaces", "\(after.spaces.count)")
        for old in before.profiles {
            let new = after.profiles.first { $0.id == old.id }
            if expected.profilesRemoved.contains(old.id) {
                try require(new == nil, "a deleted profile is gone", old.name)
            } else if !expected.profilesAimed.contains(old.id) {
                try require(new == old, "no action changes a profile it wasn't aimed at", old.name)
            }
        }
        try require(after.profiles.count == before.profiles.count - expected.profilesRemoved.count + expected.profilesAdded,
                    "the right number of profiles", "\(after.profiles.count)")
        try expected.then?(after)
    }

    // MARK: What must always hold

    private func checkSound(_ state: WorkspaceState) throws {
        let spaces = Dictionary(state.spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let profiles = Set(state.profiles.map(\.id))
        try require(spaces.count == state.spaces.count && profiles.count == state.profiles.count, "ids are unique")
        try require(!spaces.isEmpty && !profiles.isEmpty, "there is always a Space and a profile")
        for space in state.spaces {
            try require(profiles.contains(space.profileID), "a Space's profile exists", space.name)
        }
        try require(spaces[window.currentSpaceID] != nil, "the Space in front exists")

        for item in state.items.values {
            try require(profiles.contains(item.profileID), "an item's profile exists", name(item.id))
            if item.section == .favorite {
                try require(item.kind == .tab && item.parentID == nil && item.spaceID == nil,
                            "only tabs are favorites, in no Space and no folder", name(item.id))
            } else {
                guard let space = item.spaceID.flatMap({ spaces[$0] }) else {
                    throw BrokenRule(rule: "an item's Space exists", detail: name(item.id))
                }
                try require(space.profileID == item.profileID, "an item is in the profile of its Space",
                            "\(name(item.id)) in \(space.name)")
            }
            var seen: Set<UUID> = [item.id], parent = item.parentID
            while let id = parent {
                guard let folder = state.items[id] else {
                    throw BrokenRule(rule: "an item's folder exists", detail: name(item.id))
                }
                try require(seen.insert(id).inserted, "no folder is inside itself", name(item.id))
                try require(folder.kind == .folder && folder.section == item.section && folder.spaceID == item.spaceID,
                            "an item sits in a folder of its own section and Space", "\(name(item.id)) in \(name(id))")
                parent = folder.parentID
            }
            if item.kind == .folder, item.section == .today {
                try require(item.parentID == nil, "Today folders are one level deep", name(item.id))
            }
        }

        var panes: Set<UUID> = []
        for split in state.splits {
            let group = split.itemIDs.map(name).description
            try require((2...SplitGroup.maxPanes).contains(split.itemIDs.count), "a Split View has 2 to 4 panes", group)
            try require(split.fractions.count == split.itemIDs.count && split.fractions.allSatisfy { $0 > 0 && $0.isFinite }
                            && abs(split.fractions.reduce(0, +) - 1) < 0.001, "a Split View's panes fill it", "\(split.fractions)")
            guard let space = spaces[split.spaceID] else {
                throw BrokenRule(rule: "a Split View's Space exists", detail: group)
            }
            for id in split.itemIDs {
                try require(panes.insert(id).inserted, "a tab is in one Split View at most", name(id))
                guard let item = state.items[id], item.kind == .tab else {
                    throw BrokenRule(rule: "every pane is a tab that exists", detail: group)
                }
                try require(item.section == .favorite ? item.profileID == space.profileID : item.spaceID == space.id,
                            "every pane is shown in the Split View's Space", name(id))
            }
        }

        // The web side: one open tab per row at most, on the row's own profile, and none left open without a row.
        for tab in engine.openTabs {
            guard let item = workspace.items[tab.id], item.tab === tab else {
                throw BrokenRule(rule: "a closed tab's page is closed too", detail: name(tab.id))
            }
            try require(tab.profile.id == item.profileID, "a page uses its own profile's website data", name(tab.id))
            try require(tab.spaceID == item.spaceID, "a page knows its Space", name(tab.id))
        }
        for item in workspace.items.values {
            try require((item.tab as? FakeTab)?.isClosed != true, "a row never keeps a closed page", name(item.id))
        }
        try require(engine.dataRemovedUnderOpenTabs.isEmpty, "a profile's pages are closed before its data goes")
        for id in state.items.keys where state.items[id]?.kind == .note {
            try require(workspace.noteDocument(id).blocks.map(\.text).joined() == notes[id] ?? "", "a note keeps its text", name(id))
        }
        for id in state.items.keys where state.items[id]?.kind == .easel {
            try require(workspace.easelDocument(id).texts.map(\.text).joined() == drawings[id] ?? "", "a sketchbook keeps its drawing", name(id))
        }
    }

    /// The archive holds exactly what was put away. A few changes to it are made by a task that reads the store first,
    /// so it is read again until it matches or the time is up.
    private func checkArchive() async throws {
        let deadline = ContinuousClock.now + patience
        var found = await readArchive()
        while found != archive, ContinuousClock.now < deadline { found = await readArchive() }
        guard found != archive else { return }
        let lost = archive.filter { found[$0.key] != $0.value }, extra = found.filter { archive[$0.key] != $0.value }
        throw BrokenRule(rule: lost.isEmpty ? "the archive holds only what was put away" : "nothing put away is lost",
                         detail: "missing \(lost.keys.map(name)), unexpected \(extra.keys.map(name))")
    }

    private func readArchive() async -> [UUID: Archived] {
        var found: [UUID: Archived] = [:]
        for profile in workspace.profiles {
            for record in await workspace.archivedTabs(for: profile.id, limit: 10_000) {
                found[record.id] = Archived(kind: record.kind, profileID: record.profileID)
            }
        }
        return found
    }

    // MARK: Names for the report

    func name(_ id: UUID) -> String {
        if let known = names[id] { return known }
        guard let item = workspace.items[id] else { return "an unknown item" }
        let kind = item.kind == .easel ? "sketchbook" : item.kind.rawValue
        counts[kind, default: 0] += 1
        let made = "\(kind) \(counts[kind]!)"
        names[id] = made
        return made
    }

    private func place(_ id: UUID) -> String {
        guard let item = workspace.items[id] else { return name(id) }
        let folder = item.parentID.map { ", in \(name($0))" } ?? ""
        let space = item.spaceID.flatMap { workspace.space($0)?.name }.map { " of \($0)" } ?? ""
        return "\(name(id)) (\(item.section.rawValue)\(space)\(folder))"
    }

    private func note(_ text: String) { log.append(text) }

    // MARK: Picking

    private func pick<T>(_ list: [T], _ n: Int) -> T? { list.isEmpty ? nil : list[n % list.count] }
    private var space: Space { workspace.space(window.currentSpaceID) ?? workspace.defaultSpace }

    /// Every row of the Space in front, folders and what is in them included, top to bottom.
    private func rows() -> [SidebarItem] {
        workspace.favorites(for: space.profileID) + workspace.pinnedTree(in: space, visibleOnly: false).map(\.item)
            + workspace.todayTree(in: space, visibleOnly: false).map(\.item)
    }

    private func pickRow(_ n: Int, where fits: (SidebarItem) -> Bool) -> SidebarItem? { pick(rows().filter(fits), n) }

    /// Something in the archive, oldest name first.
    private func pickArchived(_ n: Int) -> UUID? {
        pick(archive.keys.sorted { (name($0).count, name($0)) < (name($1).count, name($1)) }, n)
    }

    private func newPage() -> URL {
        pageCount += 1
        return URL(string: "https://site\(pageCount % 5).example/\(pageCount)")!
    }

    private var isFull: Bool { workspace.items.count >= Self.maxItems }

    private func entry(_ item: WorkspaceState.Item) -> Archived { Archived(kind: item.kind.rawValue, profileID: item.profileID) }

    // MARK: Doing

    /// Does `action` and says what it should have changed; nil when there is nothing it could act on.
    private func perform(_ action: WorkspaceAction, _ before: WorkspaceState) async throws -> Expected? {
        let (a, b, c) = (action.a, action.b, action.c)
        var expected = Expected()
        window.onCloseRequest = { [unowned self] id in _ = self.close(id, before) }
        switch action.kind {

        // MARK: Tabs
        case .openTab, .openLink:
            guard !isFull else { return nil }
            let opener = action.kind == .openLink ? pickRow(a) { $0.kind == .tab && $0.section == .today } : nil
            if action.kind == .openLink, opener == nil { return nil }
            let item = workspace.openTab(url: newPage(), in: space, after: opener?.id, load: b % 4 != 0)
            note("open \(name(item.id)) in \(space.name)" + (opener.map { " from \(place($0.id))" } ?? ""))
            expected.added = 1...1
            let openerID = opener?.id
            expected.then = { [unowned self] after in
                let list = after.siblings(of: item.id)
                try self.require(after.items[item.id]?.section == .today, "a new tab opens in Today")
                if let openerID {
                    try self.require(list.firstIndex(of: item.id) == list.firstIndex(of: openerID).map { $0 + 1 },
                                     "a link opens right after the tab it came from", "\(list.map(self.name))")
                } else {
                    try self.require(list.first == item.id, "a new tab opens at the top", "\(list.map(self.name))")
                }
            }

        case .duplicate:
            guard !isFull, let item = pickRow(a, where: { $0.kind == .tab }) else { return nil }
            note("duplicate \(place(item.id))")
            let page = before.items[item.id]?.page
            guard let copy = workspace.duplicateTab(item.id, in: space) else {
                throw BrokenRule(rule: "a tab can be duplicated", detail: name(item.id))
            }
            expected.added = 1...1
            expected.then = { [unowned self] after in
                try self.require(after.items[copy.id]?.page == page, "a copy shows the same page", self.name(item.id))
            }

        case .navigate, .goBack:
            guard let item = pickRow(a, where: { $0.tab?.isLoaded == true }), let tab = item.tab else { return nil }
            if action.kind == .goBack {
                guard tab.state.canGoBack else { return nil }
                tab.goBack()
            } else {
                tab.load(newPage())
            }
            note("\(action.kind == .goBack ? "go back" : "follow a link") in \(place(item.id))")
            expected.aimed = [item.id]
            expected.then = { [unowned self] after in
                let old = before.items[item.id], new = after.items[item.id]
                try self.require(new?.home == old?.home, "a pinned tab keeps its address", self.name(item.id))
                try self.require(new?.parentID == old?.parentID && after.siblings(of: item.id) == before.siblings(of: item.id),
                                 "a page that loads doesn't move its tab", self.name(item.id))
            }

        case .popup:
            guard !isFull, let item = pickRow(a, where: { $0.tab?.isLoaded == true }), let tab = item.tab as? FakeTab else { return nil }
            let popup = engine.makePopup(of: tab, url: newPage())
            workspace.tab(tab, didOpen: popup, inBackground: b % 2 == 0)
            note("\(place(item.id)) opens \(name(popup.id))\(b % 2 == 0 ? " behind" : "")")
            expected.added = 1...1

        case .pageCloses:
            guard let item = pickRow(a, where: { $0.tab?.isLoaded == true }), let tab = item.tab else { return nil }
            note("the page of \(place(item.id)) closes itself")
            expected = closing(item.id, before)
            workspace.tabDidRequestClose(tab)

        case .select:
            guard let item = pickRow(a, where: { $0.isSelectable }) else { return nil }
            note("select \(place(item.id))")
            window.select(item.id)
            let id = item.id, spaceID = space.id
            expected.then = { [unowned self] after in
                try self.require(after.spaces.first { $0.id == spaceID }?.selectedItemID == id, "the Space remembers what is selected")
                try self.require(self.workspace.items[id]?.kind != .tab || self.workspace.items[id]?.tab?.isLoaded == true,
                                 "a selected tab is loaded", self.name(id))
            }

        case .close:
            guard let item = pickRow(a, where: { $0.isSelectable }) else { return nil }
            note("close \(place(item.id))")
            return close(item.id, before)

        case .reopen:
            guard !isFull, let index = closedTabs.lastIndex(where: { $0.profileID == space.profileID }) else { return nil }
            let closed = closedTabs.remove(at: index)
            let item = workspace.reopenTab(url: closed.url, at: closed.spot, in: space, interactionState: closed.history)
            note("reopen the closed tab: \(place(item.id))")
            expected.added = 1...2
            let spaceID = space.id
            expected.then = { [unowned self] after in
                try self.require(after.items[item.id]?.page == closed.url, "a reopened tab shows the page it had")
                let added = Set(after.items.keys).subtracting(before.items.keys)
                if let spot = closed.spot, spot.spaceID == spaceID, let folder = before.items[spot.folderID],
                   folder.kind == .folder, folder.section == .today, folder.spaceID == spaceID {
                    try self.require(after.items[item.id]?.parentID == folder.id, "a reopened tab goes back in its folder")
                }
                try self.require(added.count == 1 || added == [item.id, closed.spot?.folderID], "only its own folder comes back with a tab")
            }

        // MARK: The sidebar
        case .pin, .favorite:
            guard let item = pickRow(a, where: { action.kind == .pin ? $0.section == .today && $0.isSelectable
                                                  : $0.section != .favorite && $0.kind == .tab }) else { return nil }
            note("\(action.kind.rawValue) \(place(item.id))")
            let page = before.items[item.id]?.page, id = item.id
            if action.kind == .pin { workspace.pin(id) } else { workspace.addToFavorites(id) }
            expected.aimed = [id]
            expected.sections = [id: action.kind == .pin ? .pinned : .favorite]
            expected.then = { [unowned self] after in
                try self.require(after.siblings(of: id).last == id, "a pinned tab goes last")
                try self.require(after.items[id]?.page == page, "a tab that moves keeps its page", self.name(id))
            }

        case .unpin:
            guard let item = pickRow(a, where: { $0.section != .today && $0.isSelectable }) else { return nil }
            note("unpin \(place(item.id))")
            let page = before.items[item.id]?.page, id = item.id
            workspace.unpin(id, to: space)
            expected.aimed = [id]
            expected.sections = [id: .today]
            expected.then = { [unowned self] after in
                try self.require(after.siblings(of: id).first == id, "an unpinned tab goes to the top of Today")
                try self.require(after.items[id]?.page == page, "a tab that moves keeps its page", self.name(id))
            }

        case .drop:
            return try drop(a, b, c, before)

        case .moveToSpace:
            guard let item = pickRow(a, where: { $0.kind == .tab }),
                  let target = pick(workspace.spaces.filter { $0.id != space.id }, b) else { return nil }
            return try moveToSpace(item, target, before) { self.workspace.moveToSpace(item.id, spaceID: target.id) }

        // MARK: Folders
        case .newPinnedFolder:
            let item = b % 4 == 0 ? nil : pickRow(a) { $0.isSelectable && $0.section != .favorite }
            let parent = c % 3 == 0 ? pickRow(c) { $0.kind == .folder && $0.section == .pinned } : nil
            guard !isFull else { return nil }
            let itemName = item.map { place($0.id) }
            let folder = workspace.newFolder(in: space, parentID: parent?.id, containing: item?.id)
            note("new pinned \(name(folder.id))" + (parent.map { " in \(name($0.id))" } ?? "") + (itemName.map { " around \($0)" } ?? ""))
            expected.added = 1...1
            if let id = item?.id {
                expected.aimed = [id]
                expected.sections = [id: .pinned]
                expected.then = { [unowned self] after in
                    try self.require(after.items[id]?.parentID == folder.id, "a folder made around a tab holds it", self.name(id))
                }
            }

        case .newTodayFolder:
            guard !isFull, let item = pickRow(a, where: { $0.isSelectable && $0.section == .today }) else { return nil }
            let itemName = place(item.id), id = item.id
            let folder = workspace.newTodayFolder(in: space, containing: id)
            note("new Today \(name(folder.id)) around \(itemName)")
            expected.added = 1...1
            expected.aimed = [id]
            expected.then = { [unowned self] after in
                try self.require(after.items[id]?.parentID == folder.id, "a folder made around a tab holds it", self.name(id))
            }

        case .renameFolder:
            guard let folder = pickRow(a, where: { $0.kind == .folder }) else { return nil }
            note("rename \(name(folder.id))")
            try workspace.renameFolder(folder.id, to: "Folder \(b)")
            expected.aimed = [folder.id]
            expected.then = { [unowned self] after in
                try self.require(after.items[folder.id]?.title == "Folder \(b)", "a renamed folder has its new name")
            }

        case .toggleFolder:
            guard let folder = pickRow(a, where: { $0.kind == .folder }) else { return nil }
            note("\(folder.isExpanded ? "collapse" : "expand") \(name(folder.id))")
            workspace.setFolderExpanded(folder.id, !folder.isExpanded)
            expected.aimed = [folder.id]

        case .deleteFolder:
            guard let folder = pickRow(a, where: { $0.kind == .folder }) else { return nil }
            note("delete \(place(folder.id)) and what is in it")
            expected.removed = before.tree(folder.id)
            for id in expected.removed {
                guard let item = before.items[id], item.kind != .folder, item.kind != .tab || item.section != .today else { continue }
                archive[id] = entry(item)
            }
            guard let deleted = workspace.deleteFolder(folder.id) else {
                throw BrokenRule(rule: "a folder can be deleted", detail: name(folder.id))
            }
            deletedFolders.append((deleted, stepCount))

        case .undoDeleteFolder:
            guard !isFull, let (deleted, deletedStep) = deletedFolders.popLast(), let root = deleted.rows.first?.record else { return nil }
            note("undo deleting \(name(root.id))")
            let hasHome = root.spaceID.map { workspace.space($0) != nil } ?? (workspace.profile(root.profileID) != nil)
            var due = deleted.rows.filter { row in
                before.items[row.record.id] == nil && (!row.archived || archive[row.record.id] != nil || row.record.kind == .tab)
            }.map(\.record.id)
            let restored = await workspace.restoreFolder(deleted)
            try require((restored != nil) == hasHome, "a deleted folder comes back while its Space is there", name(root.id))
            guard restored != nil else { return expected }
            // Restored and archived again since: it stays in the archive, unless that was within a second of the deletion.
            due.removeAll { (archivedAtStep[$0] ?? 0) > deletedStep && archive[$0] != nil && workspace.items[$0] == nil }
            for id in due { archive[id] = nil }
            expected.added = due.count...due.count
            expected.then = { [unowned self] after in
                try self.require(due.allSatisfy { after.items[$0] != nil }, "a folder comes back with everything in it",
                                 "\(due.filter { after.items[$0] == nil }.map(self.name))")
                for row in deleted.rows.dropFirst() where due.contains(row.record.id) {
                    try self.require(after.items[row.record.id]?.parentID == row.record.parentID,
                                     "what was in a folder comes back inside it", self.name(row.record.id))
                }
            }

        case .ungroup:
            guard let folder = pickRow(a, where: { $0.kind == .folder }) else { return nil }
            note("remove \(place(folder.id)), keep what is in it")
            let id = folder.id, parentID = folder.parentID
            let inside = before.order[.init(section: folder.section, owner: folder.spaceID, parentID: id)] ?? []
            var row = before.siblings(of: id)
            if let index = row.firstIndex(of: id) { row.replaceSubrange(index...index, with: inside) }
            let expectedRow = row
            workspace.ungroupFolder(id)
            expected.removed = [id]
            expected.aimed = Set(inside)
            expected.then = { [unowned self] after in
                let list = after.order[.init(section: folder.section, owner: folder.spaceID, parentID: parentID)] ?? []
                try self.require(list == expectedRow, "what was in a removed folder takes its place",
                                 "\(list.map(self.name)), expected \(expectedRow.map(self.name))")
            }

        // MARK: Split View
        case .split, .replacePane:
            let tabs = rows().filter { $0.kind == .tab }
            let anchors = action.kind == .split ? tabs : tabs.filter { workspace.splitGroup(containing: $0.id)?.spaceID == space.id }
            guard let anchor = pick(anchors, a), let item = pick(tabs.filter { $0.id != anchor.id }, b) else { return nil }
            let group = workspace.splitGroup(containing: anchor.id).flatMap { $0.spaceID == space.id ? $0 : nil }
            let together = group?.itemIDs.contains(item.id) ?? false
            let shouldWork: Bool
            let made: SplitGroup?
            if action.kind == .split {
                note("split \(place(anchor.id)) with \(place(item.id))")
                shouldWork = !together && (group?.itemIDs.count ?? 0) < SplitGroup.maxPanes
                made = try? workspace.addToSplit(item.id, joining: anchor.id, in: space, at: c % 2 == 0 ? nil : c % 4,
                                                 layout: SplitLayout.allCases[c % SplitLayout.allCases.count])
                expected.splitsAdded = shouldWork && group == nil ? 1...1 : 0...0
            } else {
                note("put \(place(item.id)) in the pane of \(place(anchor.id))")
                shouldWork = !together
                made = try? workspace.replaceInSplit(anchor.id, with: item.id, in: space)
            }
            try require((made != nil) == shouldWork, "a Split View takes a tab that isn't in it, up to 4", name(item.id))
            if shouldWork {
                expected.splitAimed = [anchor.id, item.id]
                let replacing = action.kind == .replacePane, anchorID = anchor.id, itemID = item.id
                expected.then = { [unowned self] after in
                    let panes = after.splits.first { $0.itemIDs.contains(itemID) }?.itemIDs ?? []
                    try self.require(panes.contains(itemID) && panes.contains(anchorID) != replacing,
                                     "a tab joins the Split View it was dropped on", "\(panes.map(self.name))")
                }
            }

        case .leaveSplit:
            guard let item = pickRow(a, where: { workspace.splitGroup(containing: $0.id) != nil }) else { return nil }
            note("take \(name(item.id)) out of its Split View")
            workspace.removeFromSplit(item.id)
            expected.splitAimed = [item.id]
            let id = item.id
            expected.then = { [unowned self] after in
                try self.require(!after.splits.contains { $0.itemIDs.contains(id) }, "a tab taken out of a Split View is out of it")
            }

        case .unsplit, .swapPanes, .resizePanes:
            guard let group = pick(workspace.splitGroups, a) else { return nil }
            note("\(action.kind.rawValue) \(group.itemIDs.map(name))")
            expected.splitAimed = Set(group.itemIDs)
            switch action.kind {
            case .unsplit: workspace.unsplit(group.id)
            case .swapPanes: workspace.swapPanes(group.id, b % group.itemIDs.count, c % group.itemIDs.count)
            default: workspace.setSplitFractions(group.id, group.itemIDs.indices.map { Double((b + $0 * c) % 9 + 1) })
            }

        // MARK: Spaces and profiles
        case .newSpace:
            guard workspace.spaces.count < Self.maxSpaces, let profile = pick(workspace.profiles, a) else { return nil }
            counts["Space", default: 0] += 1
            let made = try workspace.createSpace(name: "Space \(counts["Space"]!)", theme: SpaceTheme.allCases[b % SpaceTheme.allCases.count],
                                                 profileID: profile.id)
            note("new \(made.name) in profile \(profile.name)")
            expected.spacesAdded = 1

        case .switchSpace:
            guard let target = pick(workspace.spaces.filter { $0.id != space.id }, a) else { return nil }
            note("switch to \(target.name)")
            window.currentSpaceID = target.id
            window.selectedItemID = nil
            workspace.setLastSpace(target.id)
            if let id = target.selectedItemID { window.select(id) }

        case .editSpace:
            guard let target = pick(workspace.spaces, a), let profile = pick(workspace.profiles, b) else { return nil }
            note("edit \(target.name): profile \(profile.name)")
            let id = target.id
            if target.profileID != profile.id { expected.aimed = Set(before.items.values.filter { $0.spaceID == id }.map(\.id)) }
            try workspace.updateSpace(id, name: target.name, theme: SpaceTheme.allCases[c % SpaceTheme.allCases.count], profileID: profile.id)
            expected.spacesAimed = [id]
            expected.then = { [unowned self] after in
                for old in before.items.values where old.spaceID == id {
                    let new = after.items[old.id]
                    try self.require(new?.page == old.page && new?.parentID == old.parentID,
                                     "a Space's rows stay as they were when its profile changes", self.name(old.id))
                }
            }

        case .deleteSpace:
            guard let target = pick(workspace.spaces, a) else { return nil }
            note("delete \(target.name)")
            guard workspace.spaces.count > 1 else {
                try require((try? workspace.deleteSpace(target.id)) == nil, "the last Space can't be deleted")
                return expected
            }
            let id = target.id
            try workspace.deleteSpace(id)
            expected.spacesRemoved = [id]
            expected.removed = Set(before.items.values.filter { $0.spaceID == id }.map(\.id))

        case .newProfile:
            guard workspace.profiles.count < Self.maxProfiles else { return nil }
            counts["profile", default: 0] += 1
            let made = try workspace.createProfileWithSpace(name: "Profile \(counts["profile"]!)")
            note("new profile \(made.profile.name) with \(made.space.name)")
            expected.profilesAdded = 1
            expected.spacesAdded = 1

        case .renameProfile:
            guard let profile = pick(workspace.profiles, a) else { return nil }
            counts["profile", default: 0] += 1
            note("rename profile \(profile.name) to Profile \(counts["profile"]!)")
            try workspace.renameProfile(profile.id, to: "Profile \(counts["profile"]!)")
            expected.profilesAimed = [profile.id]

        case .deleteProfile:
            guard workspace.profiles.count > 1, let profile = pick(workspace.profiles, a) else { return nil }
            note("delete profile \(profile.name)")
            let id = profile.id
            expected.profilesRemoved = [id]
            expected.spacesRemoved = Set(before.spaces.filter { $0.profileID == id }.map(\.id))
            expected.spacesAdded = expected.spacesRemoved.count == before.spaces.count ? 1 : 0
            expected.removed = Set(before.items.values.filter { $0.profileID == id }.map(\.id))
            archive = archive.filter { $0.value.profileID != id }
            try workspace.deleteProfile(id)

        // MARK: Notes and Sketchbooks
        case .newNote, .newSketchbook:
            guard !isFull else { return nil }
            guard let item = action.kind == .newNote ? workspace.newNote(in: space) : workspace.newEasel(in: space) else {
                throw BrokenRule(rule: "a note can be made", detail: "")
            }
            note("new \(name(item.id)) in \(space.name)")
            expected.added = 1...1

        case .editNote:
            guard let item = pickRow(a, where: { $0.kind == .note }) else { return nil }
            note("type in \(place(item.id))")
            let text = "Text \(b)"
            notes[item.id] = text
            workspace.updateNote(item.id, document: NoteDocument(blocks: [.init(runs: [.init(text: text)])]))
            expected.aimed = [item.id]

        case .editSketchbook:
            guard let item = pickRow(a, where: { $0.kind == .easel }) else { return nil }
            note("draw in \(place(item.id))")
            drawings[item.id] = "Card \(b)"
            var document = EaselDocument()
            document.texts = [.init(x: 10, y: 10, text: "Card \(b)")]
            workspace.updateEasel(item.id, document: document)
            expected.aimed = [item.id]

        case .deleteNote, .deleteSketchbook:
            let kind: SidebarItemKind = action.kind == .deleteNote ? .note : .easel
            guard let item = pickRow(a, where: { $0.kind == kind }) else { return nil }
            note("delete \(place(item.id)) for good")
            expected.removed = [item.id]
            if kind == .note { workspace.deleteNote(item.id) } else { workspace.deleteEasel(item.id) }

        // MARK: The archive
        case .archive:
            guard let item = pickRow(a, where: { $0.section == .today && $0.isSelectable }), let old = before.items[item.id] else { return nil }
            note("archive \(place(item.id))")
            workspace.archive(item.id)
            archive[item.id] = entry(old)
            expected.removed = [item.id]
            expected.mayGo = emptyTodayFolders(before, spaceID: old.spaceID)

        case .restore:
            guard !isFull, let id = pickArchived(a), let old = archive[id] else { return nil }
            note("restore \(name(id)) into \(space.name)")
            // A note or a Sketchbook only comes back in the profile it was put away in.
            let comesBack = old.kind == "tab" || old.profileID == space.profileID
            let restored = await workspace.restoreArchived(id, into: space)
            try require((restored != nil) == comesBack, "what is in the archive can be restored", "\(name(id)) into \(space.name)")
            if comesBack {
                archive[id] = nil
                expected.added = 1...1
                expected.then = { [unowned self] after in
                    try self.require(after.siblings(of: id).first == id && after.items[id]?.section == .today,
                                     "what is restored goes to the top of Today", self.name(id))
                }
            }

        case .archiveSweep:
            note("a day passes: old Today tabs are archived")
            let shown = Set(window.displayedItemIDs)
            for item in before.items.values where item.section == .today && item.kind != .folder && !shown.contains(item.id) {
                expected.removed.insert(item.id)
                archive[item.id] = entry(item)
                expected.mayGo.formUnion(emptyTodayFolders(before, spaceID: item.spaceID))
            }
            workspace.archiveSweep(now: Date().addingTimeInterval(Self.archiveThreshold * 2))

        case .clearPutAwayTabs, .clearArchive:
            let all = action.kind == .clearArchive, profile = space.profileID
            note(all ? "clear the archive" : "clear put-away tabs")
            // It clears from a task, after reading the store: a marker tab put away first says when that is done.
            let marker = UUID()
            store.archive(ArchivedTabRecord(id: marker, profileID: profile, spaceID: nil, url: nil, title: "", interactionState: nil,
                                            archivedAt: Date(), lastActiveAt: Date()))
            workspace.clearArchive(for: profile, kinds: all ? nil : ["tab"])
            let deadline = ContinuousClock.now + .seconds(10)
            while await readArchive()[marker] != nil {
                try require(ContinuousClock.now < deadline, "clearing the archive clears its tabs")
            }
            archive = archive.filter { $0.value.profileID != profile || (!all && $0.value.kind != "tab") }

        // MARK: Tidy Tabs
        case .tidy:
            let candidates = workspace.tidyCandidates(in: space).map(\.item.id)
            guard candidates.count > 1, !isFull else { return nil }
            var groups: [(name: String, itemIDs: [UUID])] = [("Work", []), ("Reading", [])], loose: [UUID] = []
            for (index, id) in candidates.enumerated() {
                let bucket = (a + index * (b % 5 + 1)) % 3
                if bucket == 2 { loose.append(id) } else { groups[bucket].itemIDs.append(id) }
            }
            groups.removeAll { $0.itemIDs.isEmpty }
            guard !groups.isEmpty else { return nil }
            note("tidy \(space.name): \(groups.map { "\($0.name) \($0.itemIDs.map(name))" }.joined(separator: ", "))")
            let record = try workspace.applyTidy(groups: groups, ungrouped: loose, candidateIDs: Set(candidates), in: space)
            let id = space.id
            tidied = (record, before.order.filter { $0.key.section == .today && $0.key.owner == id }, stepCount)
            expected.aimed = Set(candidates).union(before.items.values.filter { $0.kind == .folder && $0.section == .today && $0.spaceID == id }.map(\.id))
            expected.mayGo = emptyTodayFolders(before, spaceID: id)
            expected.added = 0...groups.count
            expected.then = { [unowned self] after in
                for group in groups {
                    let folders = Set(group.itemIDs.map { after.items[$0]?.parentID })
                    try self.require(folders.count == 1 && folders.first != .some(nil), "a tidied group is in one folder", group.name)
                }
            }

        case .undoTidy:
            guard let (record, order, tidiedStep) = tidied else { return nil }
            tidied = nil
            note("undo the tidy")
            guard workspace.undoTidy(record) else {
                try require(tidiedStep < stepCount - 1, "a tidy can be undone right after it")
                return expected
            }
            let id = record.spaceID
            let rows = Set(before.items.values.filter { $0.section == .today && $0.spaceID == id }.map(\.id))
            expected.aimed = rows
            expected.mayGo = rows.filter { before.items[$0]?.kind == .folder }
            expected.added = 0...Self.maxItems
            expected.then = { [unowned self] after in
                let now = after.order.filter { $0.key.section == .today && $0.key.owner == id }
                try self.require(now == order, "undoing a tidy puts Today back as it was")
            }

        // MARK: Sleep
        case .sleep:
            guard let item = pick(rows().filter { $0.tab?.isLoaded == true }, a), let tab = item.tab as? FakeTab else { return nil }
            tab.isBusy = b % 4 == 0
            note("put \(place(item.id)) to sleep\(tab.isBusy ? " while it plays" : "")")
            let may = !tab.isBusy && !window.displayedItemIDs.contains(item.id)
            var slept = false
            workspace.sleepBackgroundTab(item) { slept = $0 }
            try require(slept == may && tab.isLoaded != may, "a tab sleeps only when it is hidden and quiet", name(item.id))
            tab.isBusy = false

        case .sleepSweep:
            note("an hour passes: hidden tabs go to sleep")
            workspace.hibernationSweep(now: Date().addingTimeInterval(3600))
            let shown = Set(window.displayedItemIDs)
            for item in workspace.items.values where item.kind == .tab && !shown.contains(item.id) {
                try require(item.tab?.isLoaded != true, "hidden tabs go to sleep after a while", name(item.id))
            }

        // MARK: Saving
        case .quitAndReopen, .forceQuitAndReopen:
            try await reopenApp(forced: action.kind == .forceQuitAndReopen, before)
            expected.titlesMayFollow = true
        }
        return expected
    }

    /// Today folders that were empty before: the next close, archive or tidy in their Space removes them.
    private func emptyTodayFolders(_ state: WorkspaceState, spaceID: UUID?) -> Set<UUID> {
        Set(state.items.values.filter { $0.kind == .folder && $0.section == .today && $0.spaceID == spaceID && state.children(of: $0.id).isEmpty }.map(\.id))
    }

    /// What closing `id` should change.
    private func closing(_ id: UUID, _ before: WorkspaceState) -> Expected {
        var expected = Expected()
        guard let item = before.items[id] else { return expected }
        if item.section == .today {
            expected.removed = [id]
            expected.mayGo = emptyTodayFolders(before, spaceID: item.spaceID)
        } else {
            // A pinned tab only unloads: the row stays and goes back to its own address.
            expected.aimed = [id]
            expected.then = { [unowned self] after in
                let new = after.items[id]
                try self.require(new?.home == item.home && new?.parentID == item.parentID
                                     && after.siblings(of: id) == before.siblings(of: id),
                                 "a pinned tab that closes keeps its place and address", self.name(id))
                if item.kind == .tab {
                    try self.require(new?.page == item.home, "a closed pinned tab goes back to its address", self.name(id))
                }
            }
        }
        return expected
    }

    /// ⌘W, as a window does it: what ⇧⌘T needs is noted first.
    private func close(_ id: UUID, _ before: WorkspaceState) -> Expected {
        guard let item = workspace.items[id], let old = before.items[id] else { return Expected() }
        if item.section == .today, item.kind == .tab, let url = old.page {
            closedTabs.append(ClosedTab(url: url, spot: workspace.closedTabSpot(of: item),
                                        history: item.tab?.captureInteractionState() ?? item.interactionState, profileID: item.profileID))
        }
        if item.section == .today, item.kind != .tab { archive[id] = entry(old) }
        if window.selectedItemID == id { window.selectedItemID = nil }
        workspace.closeItem(id)
        if plantedBug == .closeTakesANeighbour, let next = before.siblings(of: id).first(where: { $0 != id }) {
            workspace.closeItem(next)
        }
        return closing(id, before)
    }

    private func moveToSpace(_ item: SidebarItem, _ target: Space, _ before: WorkspaceState, _ move: () -> Void) throws -> Expected {
        note("move \(place(item.id)) to \(target.name)")
        let id = item.id, targetID = target.id, page = before.items[item.id]?.page
        let section: SidebarSection = item.section == .pinned ? .pinned : .today
        move()
        if plantedBug == .moveToSpaceUnpins, section == .pinned { workspace.unpin(id) }
        var expected = Expected()
        expected.aimed = [id]
        expected.sections = [id: section]
        expected.then = { [unowned self] after in
            try self.require(after.items[id]?.spaceID == targetID && after.siblings(of: id).first == id,
                             "a tab moved to a Space is at the top there", self.name(id))
            try self.require(after.items[id]?.page == page, "a tab that moves keeps its page", self.name(id))
        }
        return expected
    }

    private func drop(_ a: Int, _ b: Int, _ c: Int, _ before: WorkspaceState) throws -> Expected? {
        guard let item = pickRow(a, where: { _ in true }) else { return nil }
        let id = item.id
        let anchor = pick(rows(), c), folder = pickRow(c) { $0.kind == .folder }
        let other = pick(workspace.spaces.filter { $0.id != space.id }, c)
        let target: SidebarDropTarget, section: SidebarSection, words: String
        switch b % 7 {
        case 0, 1:
            guard let anchor else { return nil }
            target = b % 7 == 0 ? .before(anchor.id) : .after(anchor.id)
            (section, words) = (anchor.section, "\(b % 7 == 0 ? "before" : "after") \(place(anchor.id))")
        case 2, 3:
            guard let folder else { return nil }
            target = .intoFolder(folder.id, index: b % 7 == 2 ? nil : c % 4)
            (section, words) = (folder.section, "into \(place(folder.id))")
        case 4, 5:
            section = [.favorite, .pinned, .today][c % 3]
            target = .section(section, index: b % 7 == 4 ? nil : c % 5)
            words = "into \(section.rawValue)"
        default:
            guard let other else { return nil }
            target = .space(other.id)
            guard workspace.canDrop(id, on: target, in: space) else {
                note("drop \(place(id)) on \(other.name) (refused)")
                try require(!workspace.drop(id, on: target, in: space), "a refused drop does nothing")
                return Expected()
            }
            return try moveToSpace(item, other, before) { _ = self.workspace.drop(id, on: target, in: self.space) }
        }
        let allowed = workspace.canDrop(id, on: target, in: space)
        note("drop \(place(id)) \(words)\(allowed ? "" : " (refused)")")
        let dropped = workspace.drop(id, on: target, in: space)
        try require(dropped == allowed, "a drop does what its indicator says", name(id))
        guard dropped else { return Expected() }
        var expected = Expected()
        expected.aimed = [id]
        expected.sections = [id: section]
        let page = before.items[id]?.page
        expected.then = { [unowned self] after in
            let list = after.siblings(of: id), at = list.firstIndex(of: id) ?? -1
            switch target {
            case .before(let anchor) where after.items[anchor] == nil, .after(let anchor) where after.items[anchor] == nil:
                break  // next to its own folder, which went because this was the last thing in it
            case .before(let anchor): try self.require(list.firstIndex(of: anchor) == at + 1, "a drop lands where it was shown", self.name(id))
            case .after(let anchor): try self.require(list.firstIndex(of: anchor) == at - 1, "a drop lands where it was shown", self.name(id))
            case .intoFolder(let folder, _): try self.require(after.items[id]?.parentID == folder, "a drop lands in the folder", self.name(id))
            default: try self.require(after.items[id]?.parentID == nil, "a drop lands at the top level", self.name(id))
            }
            try self.require(after.items[id]?.page == page, "a tab that moves keeps its page", self.name(id))
            if let home = before.items[id]?.home, section != .today {
                try self.require(after.items[id]?.home == home, "a pinned tab keeps its address", self.name(id))
            }
        }
        return expected
    }

    /// Quits (or is killed) and starts again from the database: the same tabs and Spaces, in the same order.
    private func reopenApp(forced: Bool, _ before: WorkspaceState) async throws {
        note(forced ? "force quit and open again" : "quit and open again")
        if forced {
            store.flush()
            store.close()  // nothing the old session does from here on is saved
            workspace.shutdown()
        } else {
            workspace.shutdown()
            store.close()
        }
        let (spaceID, selectedID) = (window.currentSpaceID, window.selectedItemID)
        engine = FakeTabEngine()
        let opened = try await AereStore.open(at: databaseURL)
        store = opened.0
        workspace = Self.makeWorkspace(store: opened.0, snapshot: opened.1, engine: engine)
        (closedTabs, deletedFolders, tidied) = ([], [], nil)

        let after = WorkspaceState(workspace)
        try require(after.profiles == before.profiles, "a relaunch keeps the profiles", "\(before.profiles) became \(after.profiles)")
        try require(after.spaces == before.spaces, "a relaunch keeps the Spaces", "\(before.spaces) became \(after.spaces)")
        try require(after.lastSpaceID == before.lastSpaceID, "a relaunch opens the Space that was in front")
        for (id, old) in before.items {
            guard var new = after.items[id] else { throw BrokenRule(rule: "a relaunch keeps every row", detail: name(id)) }
            // A tab's title follows its page when that loads again; here it only has to have one.
            if old.kind == .tab, !new.title.isEmpty || old.title.isEmpty { new.title = old.title }
            try require(new == old, "a relaunch keeps each row as it was", "\(name(id)): \(old) became \(new)")
        }
        try require(after.items.count == before.items.count, "a relaunch brings nothing back that was closed",
                    "\(after.items.keys.filter { before.items[$0] == nil }.count) extra rows")
        try require(after.order == before.order, "a relaunch keeps the order")
        try require(after.splits == before.splits, "a relaunch keeps the Split Views", "\(before.splits) became \(after.splits)")

        window = FakeWindow(workspace: workspace)
        workspace.addObserver(window)
        if workspace.space(spaceID) != nil { window.currentSpaceID = spaceID }
        if let selectedID { window.select(selectedID) }
    }
}
