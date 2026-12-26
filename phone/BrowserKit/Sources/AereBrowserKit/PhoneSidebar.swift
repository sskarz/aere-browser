//
//  PhoneSidebar.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-23) The person's Spaces, pinned tabs and Favorites on the phone, and what is open there. A plain value: every
//  change goes through here, and `PhoneSidebar+Sync` says what of it the Macs see. Today is only the phone's.
//

import Foundation

public nonisolated struct PhoneProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public internal(set) var name: String
    /// Whose cookies and sign-ins its pages use. Made on this phone, never sent anywhere.
    public let website: UUID
}

public nonisolated struct PhoneSpace: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public internal(set) var name: String
    public internal(set) var profile: UUID
    /// `SpaceTheme`, `SpaceColor` and `SpaceIcon` as the Mac keeps them. One this version doesn't know stays as it is.
    var theme = "paper"
    var color: String?
    var icon: String?
    /// What is on screen when the person is in it.
    public internal(set) var selected: UUID?
}

public nonisolated struct PhoneItem: Codable, Equatable, Identifiable, Sendable {
    public nonisolated enum Kind: String, Codable, Sendable { case tab, folder }
    public nonisolated enum Section: String, Codable, Sendable {
        /// The profile's grid at the top, the same in each of its Spaces.
        case favorite
        case pinned, today
    }

    public let id: UUID
    public let kind: Kind
    public internal(set) var section: Section
    /// A Favorite's.
    public internal(set) var profile: UUID?
    /// Any other's.
    public internal(set) var space: UUID?
    /// The folder it is in.
    public internal(set) var parent: UUID?
    /// Of a pinned tab or Favorite: the address it was pinned with. Of a tab in Today: where it is.
    public internal(set) var url: URL?
    var title: String
    /// The name the person gave it.
    public internal(set) var name: String?
    /// Where a pinned tab or Favorite is now, when it is open.
    var page: URL?
    var pageTitle: String?
    /// What was asked for to get there: a pinned address that sends you on is still the pinned page.
    var pageStart: URL?
    public internal(set) var used: Date
    /// A folder that shows what is in it, on this phone.
    public internal(set) var isExpanded = false
    /// A folder that fills itself (`PhoneFeed`), and what came from it. Only on this phone, as on the Mac.
    public internal(set) var feed: PhoneFeed?
    public internal(set) var entry: PhoneFeed.Entry?

    public var shownTitle: String {
        if let name { return name }
        if let pageTitle {
            if !pageTitle.isEmpty { return pageTitle }
            // Never the old page's title for the new one.
            if isAway, let page { return URLDisplay.host(of: page) }
        }
        if !title.isEmpty { return title }
        return kind == .folder ? "Folder" : url.map { URLDisplay.host(of: $0) } ?? "New Tab"
    }
    /// Of a pinned tab or Favorite: what it is called at its own address, wherever it is now.
    var pinnedTitle: String { name ?? (title.isEmpty ? url.map { URLDisplay.host(of: $0) } ?? "" : title) }
    /// What it shows, or would show when opened.
    public var address: URL? { page ?? url }
    /// The same for others to see: without a name and password in it.
    public var plainAddress: URL? { address.map(URLDisplay.withoutCredentials) }
    /// It has gone somewhere else than where it was pinned.
    public var isAway: Bool { section != .today && PinnedHome.isAway(current: page, initial: pageStart, home: url) }
}

extension PhoneItem {
    /// An address that can't be read costs that address, not the whole sidebar.
    public nonisolated init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func url(_ key: CodingKeys) -> URL? { try? box.decodeIfPresent(URL.self, forKey: key) }
        self.init(id: try box.decode(UUID.self, forKey: .id), kind: try box.decode(Kind.self, forKey: .kind), section: try box.decode(Section.self, forKey: .section),
                  profile: try box.decodeIfPresent(UUID.self, forKey: .profile), space: try box.decodeIfPresent(UUID.self, forKey: .space),
                  parent: try box.decodeIfPresent(UUID.self, forKey: .parent), url: url(.url), title: try box.decode(String.self, forKey: .title),
                  name: try box.decodeIfPresent(String.self, forKey: .name), page: url(.page), pageTitle: try box.decodeIfPresent(String.self, forKey: .pageTitle),
                  pageStart: url(.pageStart), used: try box.decode(Date.self, forKey: .used), isExpanded: try box.decode(Bool.self, forKey: .isExpanded))
        // One that can't be read is still a feed: as an ordinary folder it would go to every Mac.
        if box.contains(.feed) { feed = (try? box.decode(PhoneFeed.self, forKey: .feed)) ?? PhoneFeed(address: URL(string: "about:blank")!) }
        if box.contains(.entry) { entry = (try? box.decode(PhoneFeed.Entry.self, forKey: .entry)) ?? PhoneFeed.Entry(key: "", isNew: false) }
    }
}

public nonisolated struct PhoneSidebar: Codable, Equatable, Sendable {
    /// At least one of each, always.
    public internal(set) var profiles: [PhoneProfile]
    public internal(set) var spaces: [PhoneSpace]
    /// Those of a list are in its order.
    public internal(set) var items: [PhoneItem] = []
    public private(set) var current: UUID
    /// What was closed here, or put away (`PhoneClosed`). Never sent anywhere. (Nil in files from before there was such a list.)
    nonisolated var closedList: PhoneClosedList?
    /// Private tabs (`PhonePrivate`). Never written down.
    nonisolated var hidden: PhonePrivate?
    /// What was chosen for all devices. (Nil in files from before that was a part of this.)
    nonisolated var keptChoices: PhoneChoices?
    nonisolated var choices: PhoneChoices {
        get { keptChoices ?? PhoneChoices() }
        set { keptChoices = newValue }
    }

    /// Choices that can't be read (from a newer Aere) cost only themselves: iCloud has them (`PhoneStore.Kept.fillInChoices`).
    public nonisolated init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try box.decode([PhoneProfile].self, forKey: .profiles)
        spaces = try box.decode([PhoneSpace].self, forKey: .spaces)
        items = try box.decode([PhoneItem].self, forKey: .items)
        current = try box.decode(UUID.self, forKey: .current)
        closedList = try box.decodeIfPresent(PhoneClosedList.self, forKey: .closedList)
        hidden = try box.decodeIfPresent(PhonePrivate.self, forKey: .hidden)
        keptChoices = try? box.decodeIfPresent(PhoneChoices.self, forKey: .keptChoices)
    }

    /// As a new Mac starts: one Space, "Home".
    public init(id: UUID = UUID()) {
        let profile = PhoneProfile(id: UUID(), name: "Personal", website: UUID())
        profiles = [profile]
        spaces = [PhoneSpace(id: id, name: "Home", profile: profile.id)]
        current = id
    }

    /// Whether what was read can be used: a file someone changed must not crash the app.
    var isSound: Bool {
        !profiles.isEmpty && spaces.contains { $0.id == current } && Set(items.map(\.id)).count == items.count && Set(spaces.map(\.id)).count == spaces.count
            && Set(profiles.map(\.id)).count == profiles.count && spaces.allSatisfy { space in profiles.contains { $0.id == space.profile } }
    }

    // MARK: Looking

    public subscript(_ id: UUID?) -> PhoneItem? { id.flatMap { id in items.first { $0.id == id } } }
    public func space(_ id: UUID) -> PhoneSpace? { spaces.first { $0.id == id } }
    public var space: PhoneSpace { space(current) ?? spaces[0] }
    public var selected: PhoneItem? { self[space.selected] }
    public func profile(_ id: UUID) -> PhoneProfile? { profiles.first { $0.id == id } }

    public func favorites(of profile: UUID) -> [PhoneItem] { items.filter { $0.section == .favorite && $0.profile == profile } }
    public func pinned(in space: UUID, folder: UUID? = nil) -> [PhoneItem] { items.filter { $0.section == .pinned && $0.space == space && $0.parent == folder } }
    /// What stands in Today, or in one of its folders.
    public func today(in space: UUID, folder: UUID?) -> [PhoneItem] { items.filter { $0.section == .today && $0.space == space && $0.parent == folder } }
    /// The tabs in Today as they are shown, those in a folder where the folder is.
    public func today(in space: UUID) -> [PhoneItem] {
        today(in: space, folder: nil).flatMap { $0.kind == .folder ? today(in: space, folder: $0.id) : [$0] }
    }
    /// The same with the folders.
    func allOfToday(in space: UUID) -> [PhoneItem] { items.filter { $0.section == .today && $0.space == space } }

    /// Whose sign-ins a tab's pages use.
    public func profile(of item: PhoneItem) -> PhoneProfile? {
        (item.profile ?? item.space.flatMap { space($0)?.profile }).flatMap(profile(_:))
    }

    /// The Space to show a tab in: its own, or for a Favorite the one the person is in when it can be.
    public func home(of item: PhoneItem) -> PhoneSpace? {
        if let space = item.space { return self.space(space) }
        return space.profile == item.profile ? space : spaces.first { $0.profile == item.profile }
    }

    // MARK: Tabs

    /// Changes only what the caller says, and only if it is there.
    private mutating func change(_ id: UUID, _ body: (inout PhoneItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        body(&items[index])
    }

    private mutating func select(_ item: UUID?, in space: UUID) {
        guard let index = spaces.firstIndex(where: { $0.id == space }) else { return }
        spaces[index].selected = item
    }

    /// A new tab at the top of Today. `behind`: it isn't shown yet.
    @discardableResult
    public mutating func open(_ url: URL?, title: String = "", in space: UUID? = nil, behind: Bool = false, now: Date = Date()) -> UUID {
        let space = space.flatMap(self.space(_:)) ?? self.space
        let item = PhoneItem(id: UUID(), kind: .tab, section: .today, space: space.id, url: url, title: PageText.singleLine(title), used: now)
        items.insert(item, at: items.firstIndex { $0.section == .today && $0.space == space.id } ?? items.count)
        if !behind { show(item.id, now: now) }
        return item.id
    }

    public mutating func show(_ id: UUID, now: Date = Date()) {
        guard let item = self[id], item.kind == .tab, let space = home(of: item) else { return }
        leave(now: now)
        jump(to: space.id)
        select(id, in: space.id)
        change(id) { $0.used = now; $0.entry?.isNew = false }
        // Its folder in Today opens: what is on screen is in the list too.
        if item.section == .today, let folder = item.parent { expand(folder, true) }
    }

    public nonisolated mutating func go(to space: UUID, now: Date = Date()) {
        guard space != current, self.space(space) != nil else { return }
        leave(now: now)
        jump(to: space)
    }

    nonisolated mutating func jump(to space: UUID) {
        if hidden?.space == space, current != space { hidden?.before = current }
        current = space
    }

    /// What was on screen until now was in use until now. (A moment before what comes next: the list of open tabs has the newest first.)
    private nonisolated mutating func leave(now: Date) {
        guard let shown = self.space.selected, let index = items.firstIndex(where: { $0.id == shown }) else { return }
        items[index].used = max(items[index].used, now.addingTimeInterval(-0.01))
    }

    /// Its page is somewhere now. `title`: empty when it has none. `start`: the address that led there.
    public mutating func moved(_ id: UUID, to url: URL, title: String, from start: URL? = nil) {
        // WebKit takes addresses that Foundation can't read again.
        guard Self.canBeKept(url) else { return }
        change(id) { item in
            guard item.kind == .tab else { return }
            let title = PageText.singleLine(title)
            if item.section == .today {
                item.url = url
                item.title = title
            } else {
                item.page = url
                item.pageTitle = title
                item.pageStart = start.flatMap { Self.canBeKept($0) ? $0 : nil }
            }
        }
    }

    private static func canBeKept(_ url: URL) -> Bool { URL(string: url.absoluteString) != nil }

    /// Closes a tab: one in Today goes, a pinned one or Favorite stays and starts at its own address again next time.
    /// Returns what is gone, for Undo.
    @discardableResult
    public mutating func close(_ id: UUID, now: Date = Date()) -> [PhoneItem] {
        guard let item = self[id], item.kind == .tab else { return [] }
        let next = self.next(after: item), folder = self[item.parent]
        if item.section == .today { items.removeAll { $0.id == id } } else { goHome(id) }
        for index in spaces.indices where spaces[index].selected == id { spaces[index].selected = spaces[index].id == item.space ?? current ? next : nil }
        guard item.section == .today else { return [] }
        if let next, spaces.contains(where: { $0.selected == next }), let folder = self[next]?.parent { expand(folder, true) }
        removeEmptyFolders()
        remember([item], now: now)
        return (folder.map { self[$0.id] == nil ? [$0] : [] } ?? []) + [item]
    }

    /// What lay over a pinned tab goes. That one is on screen again, also in a Space that isn't.
    public mutating func close(_ top: UUID, over under: UUID, now: Date = Date()) {
        for index in spaces.indices where spaces[index].selected == top && self[under] != nil { spaces[index].selected = under }
        close(top, now: now)
    }

    /// A tab and what lies over it are in the same Space, or in one with the Favorite's profile.
    public func isTogether(_ top: PhoneItem, _ under: PhoneItem) -> Bool { under.space.map { $0 == top.space } ?? (under.profile != nil && under.profile == top.space.flatMap(space(_:))?.profile) }

    /// A folder in Today is there for its tabs: it goes with the last one.
    nonisolated mutating func removeEmptyFolders() {
        let used = Set(items.compactMap(\.parent))
        items.removeAll { $0.kind == .folder && $0.section == .today && !used.contains($0.id) }
    }

    /// What is shown when a tab goes: its neighbour in Today.
    private func next(after item: PhoneItem) -> UUID? {
        guard let space = item.space, item.section == .today else { return nil }
        let list = today(in: space)
        guard let index = list.firstIndex(where: { $0.id == item.id }) else { return nil }
        return index + 1 < list.count ? list[index + 1].id : index > 0 ? list[index - 1].id : nil
    }

    /// Back to the address it was pinned with.
    public mutating func goHome(_ id: UUID) {
        change(id) { item in
            guard item.section != .today else { return }
            item.page = nil
            item.pageTitle = nil
            item.pageStart = nil
        }
    }

    /// Closes everything in Today of one Space. Returns what it was, for Undo.
    @discardableResult
    public mutating func clearToday(in space: UUID, now: Date = Date()) -> [PhoneItem] {
        close(all: allOfToday(in: space), now: now)
    }

    /// Closes a folder in Today with its tabs. Returns what it was, for Undo.
    @discardableResult
    public mutating func closeFolder(_ id: UUID, now: Date = Date()) -> [PhoneItem] {
        guard let folder = self[id], folder.kind == .folder, folder.section == .today, let space = folder.space else { return [] }
        return close(all: [folder] + today(in: space, folder: id), now: now)
    }

    mutating func close(all gone: [PhoneItem], now: Date) -> [PhoneItem] {
        let ids = Set(gone.map(\.id))
        items.removeAll { ids.contains($0.id) }
        for index in spaces.indices where spaces[index].selected.map(ids.contains) == true { spaces[index].selected = nil }
        remember(gone, now: now)
        return gone
    }

    /// Undo: they come back to Today of the Space they were in, or the one that is there now. `was`: the list before, for the spot each one had.
    /// Without a neighbor of then it is the top.
    public mutating func putBack(_ gone: [PhoneItem], was: [PhoneItem] = []) {
        let known = Set(items.map(\.id))
        for var item in gone.reversed() where item.section == .today && !known.contains(item.id) {
            if item.space.flatMap(space(_:)) == nil { item.space = current }
            let here = items.indices.filter { items[$0].section == .today && items[$0].space == item.space }
            let spots = Dictionary(uniqueKeysWithValues: here.map { (items[$0].id, $0) })
            let old = was.firstIndex { $0.id == item.id } ?? was.endIndex
            let after = was[old...].compactMap { spots[$0.id] }.first
            let before = was[..<old].compactMap { spots[$0.id] }.last
            items.insert(item, at: after ?? before.map { $0 + 1 } ?? here.first ?? items.count)
        }
        let ids = Set(gone.map(\.id))
        forgetClosed(ids)
        // The folder may be gone meanwhile, or have come back somewhere else.
        for index in items.indices where ids.contains(items[index].id) && items[index].section == .today {
            if !isFolder(items[index].parent, in: items[index].space, .today) { items[index].parent = nil }
        }
        removeEmptyFolders()
    }

    // MARK: Pinning (the Macs see this)

    /// Pins a tab at the end of its Space's pinned tabs, in the folder when one is given. It is pinned with where it is now.
    public mutating func pin(_ id: UUID, folder: UUID? = nil) {
        guard var item = self[id], item.kind == .tab, !isPrivate(item), let space = home(of: item), folder == nil || isFolder(folder, in: space.id) && self[folder]?.feed == nil,
              let url = (item.section == .today ? item.url : item.url ?? item.page).flatMap({ SharedSpaceText.address($0.absoluteString) }) else { return }
        item.section = .pinned
        item.space = space.id
        item.profile = nil
        leaveFeed(&item)
        item.parent = folder
        item.url = url
        put(item)
    }

    public mutating func favorite(_ id: UUID) {
        guard var item = self[id], item.kind == .tab, !isPrivate(item), let profile = profile(of: item), let url = item.url.flatMap({ SharedSpaceText.address($0.absoluteString) }) else { return }
        item.section = .favorite
        item.profile = profile.id
        item.space = nil
        leaveFeed(&item)
        item.parent = nil
        item.url = url
        put(item)
    }

    /// Back to Today, where it is now.
    public mutating func unpin(_ id: UUID, now: Date = Date()) {
        guard var item = self[id], item.kind == .tab, item.section != .today, let space = home(of: item) else { return }
        let wasShown = item
        item.section = .today
        item.space = space.id
        item.profile = nil
        leaveFeed(&item)
        item.parent = nil
        item.url = wasShown.address
        item.title = wasShown.pageTitle ?? wasShown.title
        item.page = nil
        item.pageTitle = nil
        item.pageStart = nil
        // Its time in Today begins now (`unused`).
        item.used = now
        items.removeAll { $0.id == id }
        items.insert(item, at: items.firstIndex { $0.section == .today && $0.space == space.id } ?? items.count)
        keepShown(item)
    }

    /// Undo of `unpin`: pinned again as it was, behind what it was behind. The page it shows stays.
    public mutating func pinAgain(_ old: PhoneItem, after neighbor: UUID?) {
        guard let now = self[old.id], now.section == .today, old.section != .today else { return }
        var item = old
        if item.section == .pinned, item.space.flatMap(space(_:)) == nil { return }
        if item.section == .favorite, item.profile.flatMap(profile(_:)) == nil { return }
        if let parent = item.parent, let space = item.space, !isFolder(parent, in: space) { item.parent = nil }
        (item.page, item.pageTitle, item.pageStart) = (now.url, now.title, nil)
        if let parent = item.parent, let entry = item.entry, self[parent]?.feed != nil { change(parent) { $0.feed?.gone.removeAll { $0 == entry.key } } } else { item.entry = nil }
        items.removeAll { $0.id == old.id }
        removeEmptyFolders()
        items.insert(item, at: items.firstIndex { $0.id == neighbor }.map { $0 + 1 } ?? 0)
        keepShown(item)
    }

    /// Deletes a tab for good, or a folder: what is in it moves up to where the folder was, except what a feed put there.
    public mutating func delete(_ id: UUID) {
        guard var item = self[id] else { return }
        leaveFeed(&item)
        let fed = item.feed == nil ? [] : Set(items.filter { $0.parent == id && $0.entry != nil }.map(\.id))
        items.removeAll { fed.contains($0.id) }
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        if item.kind == .folder {
            let inside = items.filter { $0.parent == id }.map { child in
                var child = child
                child.parent = item.parent
                return child
            }
            let before = items[..<index].count { $0.parent == id }
            items.removeAll { $0.parent == id }
            items.insert(contentsOf: inside, at: index - before)
        }
        for index in spaces.indices where spaces[index].selected.map({ $0 == id || fed.contains($0) }) == true { spaces[index].selected = nil }
        removeEmptyFolders()
    }

    /// Nil or nothing: its own title again.
    public mutating func rename(_ id: UUID, to name: String?) {
        let name = name.map { SharedSpaceText.line($0) }.flatMap { $0.isEmpty ? nil : $0 }
        change(id) { item in
            if item.kind == .tab { item.name = name } else if let name { item.title = name; item.feed?.isNamed = true }
        }
    }

    public mutating func expand(_ id: UUID, _ isExpanded: Bool) { change(id) { $0.isExpanded = isExpanded } }

    @discardableResult
    public mutating func makeFolder(_ name: String, in space: UUID) -> UUID? {
        guard self.space(space) != nil else { return nil }
        let folder = Self.folder(name, .pinned, in: space)
        items.append(folder)
        return folder.id
    }

    static func folder(_ name: String, _ section: PhoneItem.Section, in space: UUID) -> PhoneItem {
        let title = SharedSpaceText.line(name)
        var folder = PhoneItem(id: UUID(), kind: .folder, section: section, space: space, title: title.isEmpty ? "Folder" : title, used: Date())
        folder.isExpanded = true
        return folder
    }

    /// The folders a tab can be moved to: of its own part of its Space, and none that fills itself.
    public func folders(for item: PhoneItem) -> [PhoneItem] {
        items.filter { $0.kind == .folder && $0.section == item.section && $0.space == item.space && $0.id != item.parent && $0.feed == nil }
    }

    /// Into a folder of its own part of the Space, or out of the one it is in.
    public mutating func move(_ id: UUID, to folder: UUID?) {
        guard let item = self[id], item.kind == .tab, let space = item.space else { return }
        if item.section == .pinned { return pin(id, folder: folder) }
        guard item.section == .today, folder == nil || isFolder(folder, in: space, .today) else { return }
        change(id) { $0.parent = folder }
        removeEmptyFolders()
    }

    /// A new folder with this tab in it, where the tab is.
    @discardableResult
    public mutating func moveToNewFolder(_ id: UUID, _ name: String = "Folder") -> UUID? {
        guard let item = self[id], item.kind == .tab, item.section != .favorite, let space = item.space, let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let folder = Self.folder(name, item.section, in: space)
        items.insert(folder, at: item.section == .today ? index : items.count)
        move(id, to: folder.id)
        return folder.id
    }

    nonisolated func isFolder(_ id: UUID?, in space: UUID?, _ section: PhoneItem.Section = .pinned) -> Bool {
        self[id].map { $0.kind == .folder && $0.section == section && $0.space == space } ?? false
    }

    /// A tab the person took out of a feed's folder is theirs, and doesn't come again.
    private mutating func leaveFeed(_ item: inout PhoneItem) {
        guard let entry = item.entry else { return }
        item.entry = nil
        if let folder = item.parent { change(folder) { $0.feed?.leave(out: entry) } }
    }

    /// At the end of its new list.
    private mutating func put(_ item: PhoneItem) {
        items.removeAll { $0.id == item.id }
        removeEmptyFolders()
        items.append(item)
        keepShown(item)
    }

    /// A tab that changed its place is still what its Space shows, but not what another profile's Space does.
    private mutating func keepShown(_ item: PhoneItem) {
        for index in spaces.indices where spaces[index].selected == item.id {
            let isVisible = item.space.map { $0 == spaces[index].id } ?? (item.profile == spaces[index].profile)
            if !isVisible { spaces[index].selected = nil }
        }
    }
}

// MARK: - What comes from iCloud

extension PhoneSidebar {
    nonisolated static let maxName = 60

    /// What the person never touched isn't worth keeping when iCloud has Spaces.
    nonisolated func isUntouched(_ space: PhoneSpace) -> Bool {
        space.name == "Home" && space.theme == "paper" && (space.color == nil || space.color == PhoneStart.plain && favorites(of: space.profile).isEmpty) && space.icon == nil
            // A feed's folder isn't seen by the Macs, and moves along when the Space goes.
            && !items.contains { $0.space == space.id && $0.section != .today && !isOfFeed($0) }
    }

    /// Nothing pinned, and the profile the person is in with its sign-ins. Its own "Home" goes as soon as iCloud's Spaces are there.
    /// `sharesChoices`: then the words and Flight Paths make room too, or they would go to iCloud.
    nonisolated func startingOver(sharesChoices: Bool) -> PhoneSidebar {
        var new = PhoneSidebar()
        new.keptChoices = sharesChoices ? PhoneChoices(engine: choices.engine) : keptChoices
        guard let profile = profile(space.profile) else { return new }
        new.profiles = [profile]
        new.spaces[0].profile = profile.id
        return new
    }

    /// What only this phone has of `old`: the sign-ins of its profiles, what is open in Today, and the folders that fill themselves. Tabs come to
    /// the Space they were in, or to one with the same sign-ins. `names`: what things are called in iCloud, where that is another name.
    nonisolated mutating func bringLocal(of old: PhoneSidebar, names: [String: String] = [:]) {
        func isSame(_ kind: SyncKind, _ here: UUID, _ was: UUID) -> Bool { here == was || names[was.uuidString] == kind.recordName(here.uuidString) }
        var profile: [UUID: UUID] = [:]
        for was in old.profiles {
            guard let index = profiles.firstIndex(where: { isSame(.profile, $0.id, was.id) }) ?? profiles.firstIndex(where: { $0.name.lowercased() == was.name.lowercased() }),
                  !profile.values.contains(profiles[index].id) else { continue }
            profile[was.id] = profiles[index].id
            if !profiles.contains(where: { $0.website == was.website }) {
                profiles[index] = PhoneProfile(id: profiles[index].id, name: profiles[index].name, website: was.website)
            }
        }
        var space: [UUID: UUID] = [:]
        for was in old.spaces {
            let alike = spaces.filter { $0.profile == profile[was.profile] }
            space[was.id] = (spaces.first { isSame(.space, $0.id, was.id) } ?? alike.first { $0.name.lowercased() == was.name.lowercased() } ?? alike.first)?.id
        }
        let known = Set(items.map(\.id))
        for var item in old.items where (item.section == .today || old.isOfFeed(item)) && !known.contains(item.id) {
            item.space = item.space.flatMap { space[$0] } ?? current
            items.append(item)
        }
        bringClosed(of: old, to: space)
        if let shown = space[old.current] { go(to: shown) }
    }

    /// A folder that fills itself, or what is in one.
    nonisolated func isOfFeed(_ item: PhoneItem) -> Bool { item.feed != nil || self[item.parent]?.feed != nil }

    nonisolated static func unique(_ raw: String?, or fallback: String, taken: [String]) -> String {
        let cleaned = SharedSpaceText.line(raw ?? "", limit: maxName)
        let name = cleaned.isEmpty ? fallback : cleaned
        let taken = Set(taken.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var number = 2
        while taken.contains("\(name) \(number)".lowercased()) { number += 1 }
        return "\(name) \(number)"
    }

    nonisolated mutating func putProfile(_ id: UUID, name: String?) {
        let name = Self.unique(name, or: "Profile", taken: profiles.filter { $0.id != id }.map(\.name))
        if let index = profiles.firstIndex(where: { $0.id == id }) { profiles[index].name = name } else { profiles.append(PhoneProfile(id: id, name: name, website: UUID())) }
    }

    /// Only what nothing uses, and never the last one.
    nonisolated mutating func removeProfiles(_ ids: Set<UUID>) {
        for id in ids where profiles.count > 1 && !spaces.contains(where: { $0.profile == id }) && !items.contains(where: { $0.profile == id }) { profiles.removeAll { $0.id == id } }
    }

    nonisolated mutating func putSpace(_ new: PhoneSpace) {
        guard profile(new.profile) != nil else { return }
        var new = new
        new.name = Self.unique(new.name, or: "Space", taken: spaces.filter { $0.id != new.id }.map(\.name))
        guard let index = spaces.firstIndex(where: { $0.id == new.id }) else { return spaces.append(new) }
        let old = spaces[index]
        new.selected = old.selected
        spaces[index] = new
        // A Favorite of the profile it had isn't in it any more.
        if old.profile != new.profile, let shown = self[old.selected], shown.section == .favorite { spaces[index].selected = nil }
    }

    /// Makes or changes a pinned tab, a folder or a Favorite. Where it sits is up to `arrange`.
    nonisolated mutating func putItem(_ new: PhoneItem) {
        switch new.section {
        case .favorite: guard new.kind == .tab, new.profile.flatMap(profile(_:)) != nil else { return }
        case .pinned: guard let space = new.space, self.space(space) != nil, new.parent == nil || isFolder(new.parent, in: space), new.parent != new.id else { return }
        case .today: return
        }
        guard let index = items.firstIndex(where: { $0.id == new.id }) else {
            if new.kind == .folder || new.url != nil { items.append(new) }
            return
        }
        let old = items[index]
        guard old.kind == new.kind else { return }
        var item = new
        item.used = old.used
        item.isExpanded = old.isExpanded
        item.url = new.url ?? old.url
        // The page that is open stays open, unless it was in Today: then it goes on as a pinned tab.
        item.page = old.section == .today ? old.url : old.page
        item.pageTitle = old.section == .today ? old.title : old.pageTitle
        // What is in a folder is in the folder's Space.
        if old.kind == .folder, old.space != new.space { moveContents(of: old.id, to: new.space) }
        items[index] = item
        removeEmptyFolders()
        keepShown(item)
    }

    private nonisolated mutating func moveContents(of folder: UUID, to space: UUID?) {
        for index in items.indices where items[index].parent == folder {
            guard items[index].space != space else { continue }
            items[index].space = space
            keepShown(items[index])
            if items[index].kind == .folder { moveContents(of: items[index].id, to: space) }
        }
    }

    /// Deleted or unpinned on a Mac. What is open here goes to Today instead of closing under the person's hands.
    nonisolated mutating func removeItem(_ id: UUID) {
        guard let item = self[id], item.section != .today else { return }
        if item.kind == .tab, item.page != nil || spaces.contains(where: { $0.selected == id }), home(of: item) != nil { unpin(id) } else { delete(id) }
    }

    /// Deleted on a Mac. The tabs that were open in it here go on in another Space of the same profile, or the first one. The last Space stays.
    nonisolated mutating func removeSpace(_ id: UUID) {
        guard spaces.count > 1, let space = space(id) else { return }
        for item in items where item.space == id && item.section == .pinned && item.kind == .tab && !isOfFeed(item) { removeItem(item.id) }
        // A feed is only on this phone: it goes on in the other Space.
        let feeds = Set(items.filter(isOfFeed).map(\.id))
        items.removeAll { $0.space == id && $0.section == .pinned && !feeds.contains($0.id) }
        spaces.removeAll { $0.id == id }
        let heir = spaces.first { $0.profile == space.profile } ?? spaces[0]
        for index in items.indices where items[index].space == id { items[index].space = heir.id }
        moveClosed(from: space, to: heir)
        guard current == id else { return }
        current = heir.id
        // What the person was reading stays on the screen, unless it would be loaded with other sign-ins.
        if heir.profile == space.profile, let shown = self[space.selected], shown.space == heir.id || shown.section == .favorite,
           let index = spaces.firstIndex(where: { $0.id == heir.id }) { spaces[index].selected = shown.id }
    }

    /// Puts these in this order, each followed by what followed it before and isn't among them.
    nonisolated mutating func arrange(_ ids: [UUID], where isInList: (PhoneItem) -> Bool) {
        let old = items.filter(isInList)
        let order = Self.order(old.map(\.id), following: ids)
        var new = order.compactMap { id in old.first { $0.id == id } }.makeIterator()
        for index in items.indices where isInList(items[index]) { if let item = new.next() { items[index] = item } }
    }

    nonisolated mutating func arrangeSpaces(_ ids: [UUID]) { spaces = Self.order(spaces.map(\.id), following: ids).compactMap(space(_:)) }
    nonisolated mutating func arrangeProfiles(_ ids: [UUID]) { profiles = Self.order(profiles.map(\.id), following: ids).compactMap(profile(_:)) }

    nonisolated static func order(_ old: [UUID], following ids: [UUID]) -> [UUID] {
        let wanted = Set(ids), here = Set(old)
        var first: [UUID] = [], after: [UUID: [UUID]] = [:]
        var last: UUID?
        for id in old {
            if wanted.contains(id) { last = id } else if let last { after[last, default: []].append(id) } else { first.append(id) }
        }
        return first + ids.filter(here.contains).flatMap { [$0] + (after[$0] ?? []) }
    }
}
