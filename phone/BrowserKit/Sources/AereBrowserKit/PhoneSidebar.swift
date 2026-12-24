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
    var name: String?
    /// Where a pinned tab or Favorite is now, when it is open.
    var page: URL?
    var pageTitle: String?
    /// What was asked for to get there: a pinned address that sends you on is still the pinned page.
    var pageStart: URL?
    public internal(set) var used: Date
    /// A folder that shows what is in it, on this phone.
    public internal(set) var isExpanded = false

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
    /// What it shows, or would show when opened.
    public var address: URL? { page ?? url }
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
    }
}

public nonisolated struct PhoneSidebar: Codable, Equatable, Sendable {
    /// At least one of each, always.
    public private(set) var profiles: [PhoneProfile]
    public private(set) var spaces: [PhoneSpace]
    /// Those of a list are in its order.
    public private(set) var items: [PhoneItem] = []
    public private(set) var current: UUID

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
    public func today(in space: UUID) -> [PhoneItem] { items.filter { $0.section == .today && $0.space == space } }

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
        current = space.id
        select(id, in: space.id)
        change(id) { $0.used = now }
    }

    public mutating func go(to space: UUID) { if self.space(space) != nil { current = space } }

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
    public mutating func close(_ id: UUID) {
        guard let item = self[id], item.kind == .tab else { return }
        let next = self.next(after: item)
        if item.section == .today { items.removeAll { $0.id == id } } else { goHome(id) }
        for index in spaces.indices where spaces[index].selected == id { spaces[index].selected = spaces[index].id == item.space ?? current ? next : nil }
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
    public mutating func clearToday(in space: UUID) -> [PhoneItem] {
        let gone = today(in: space)
        let ids = Set(gone.map(\.id))
        items.removeAll { ids.contains($0.id) }
        for index in spaces.indices where spaces[index].selected.map(ids.contains) == true { spaces[index].selected = nil }
        return gone
    }

    /// Undo: they come back to the top of Today of the Space they were in, or the one that is there now.
    public mutating func putBack(_ gone: [PhoneItem]) {
        let known = Set(items.map(\.id))
        for var item in gone.reversed() where item.section == .today && !known.contains(item.id) {
            if item.space.flatMap(space(_:)) == nil { item.space = current }
            items.insert(item, at: items.firstIndex { $0.section == .today && $0.space == item.space } ?? items.count)
        }
    }

    // MARK: Pinning (the Macs see this)

    /// Pins a tab at the end of its Space's pinned tabs, in the folder when one is given. It is pinned with where it is now.
    public mutating func pin(_ id: UUID, folder: UUID? = nil) {
        guard var item = self[id], item.kind == .tab, let space = home(of: item), folder == nil || isFolder(folder, in: space.id),
              let url = (item.section == .today ? item.url : item.url ?? item.page).flatMap({ SharedSpaceText.address($0.absoluteString) }) else { return }
        item.section = .pinned
        item.space = space.id
        item.profile = nil
        item.parent = folder
        item.url = url
        put(item)
    }

    public mutating func favorite(_ id: UUID) {
        guard var item = self[id], item.kind == .tab, let profile = profile(of: item), let url = item.url.flatMap({ SharedSpaceText.address($0.absoluteString) }) else { return }
        item.section = .favorite
        item.profile = profile.id
        item.space = nil
        item.parent = nil
        item.url = url
        put(item)
    }

    /// Back to Today, where it is now.
    public mutating func unpin(_ id: UUID) {
        guard var item = self[id], item.kind == .tab, item.section != .today, let space = home(of: item) else { return }
        let wasShown = item
        item.section = .today
        item.space = space.id
        item.profile = nil
        item.parent = nil
        item.url = wasShown.address
        item.title = wasShown.pageTitle ?? wasShown.title
        item.page = nil
        item.pageTitle = nil
        item.pageStart = nil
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
        items.removeAll { $0.id == old.id }
        items.insert(item, at: items.firstIndex { $0.id == neighbor }.map { $0 + 1 } ?? 0)
        keepShown(item)
    }

    /// Deletes a tab for good, or a folder: what is in it moves up to where the folder was.
    public mutating func delete(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: index)
        if item.kind == .folder {
            let inside = items.filter { $0.parent == id }.map { child in
                var child = child
                child.parent = item.parent
                return child
            }
            items.removeAll { $0.parent == id }
            items.insert(contentsOf: inside, at: min(index, items.count))
        }
        for index in spaces.indices where spaces[index].selected == id { spaces[index].selected = nil }
    }

    /// Nil or nothing: its own title again.
    public mutating func rename(_ id: UUID, to name: String?) {
        let name = name.map { SharedSpaceText.line($0) }.flatMap { $0.isEmpty ? nil : $0 }
        change(id) { item in
            if item.kind == .tab { item.name = name } else if let name { item.title = name }
        }
    }

    public mutating func expand(_ id: UUID, _ isExpanded: Bool) { change(id) { $0.isExpanded = isExpanded } }

    @discardableResult
    public mutating func makeFolder(_ name: String, in space: UUID) -> UUID? {
        guard self.space(space) != nil else { return nil }
        let title = SharedSpaceText.line(name)
        var folder = PhoneItem(id: UUID(), kind: .folder, section: .pinned, space: space, title: title.isEmpty ? "Folder" : title, used: Date())
        folder.isExpanded = true
        items.append(folder)
        return folder.id
    }

    private func isFolder(_ id: UUID?, in space: UUID) -> Bool { self[id].map { $0.kind == .folder && $0.section == .pinned && $0.space == space } ?? false }

    /// At the end of its new list.
    private mutating func put(_ item: PhoneItem) {
        items.removeAll { $0.id == item.id }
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
        space.name == "Home" && space.theme == "paper" && space.color == nil && space.icon == nil
            && !items.contains { $0.space == space.id && ($0.section != .today) }
    }

    nonisolated static func unique(_ raw: String?, or fallback: String, taken: [String]) -> String {
        let cleaned = String(SharedSpaceText.cleaned(raw ?? "").prefix(maxName))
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
        for item in items where item.space == id && item.section == .pinned && item.kind == .tab { removeItem(item.id) }
        items.removeAll { $0.space == id && $0.section == .pinned }
        spaces.removeAll { $0.id == id }
        let heir = spaces.first { $0.profile == space.profile } ?? spaces[0]
        for index in items.indices where items[index].space == id { items[index].space = heir.id }
        if current == id { current = heir.id }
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
