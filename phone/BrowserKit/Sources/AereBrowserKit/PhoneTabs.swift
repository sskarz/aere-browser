//
//  PhoneTabs.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-26) What the Mac's menus also do with a tab, a folder or a Space, and which page may go to the person's other devices.
//

import Foundation

extension PhoneSidebar {
    /// Where a tab can be moved to. Private tabs keep to themselves, and what a feed brought stays with it.
    public nonisolated func otherSpaces(for item: PhoneItem) -> [PhoneSpace] {
        guard item.kind == .tab, item.entry == nil, !isPrivate(item) else { return [] }
        return keptSpaces.filter { $0.id != (item.section == .favorite ? current : item.space) }
    }

    /// As on the Mac: a pinned tab is pinned there too, on top. Any other is on top of Today, a Favorite as well.
    public mutating func move(_ id: UUID, toSpace space: UUID, now: Date = Date()) {
        guard var item = self[id], let target = otherSpaces(for: item).first(where: { $0.id == space }) else { return }
        for index in spaces.indices where spaces[index].selected == id { spaces[index].selected = nil }
        if item.section == .favorite { unpin(id, now: now) }
        item = self[id] ?? item
        item.space = target.id
        item.parent = nil
        items.removeAll { $0.id == id }
        items.insert(item, at: items.firstIndex { $0.section == item.section && $0.space == target.id && (item.section == .today || $0.parent == nil) } ?? items.count)
        removeEmptyFolders()
    }

    /// The same page once more: right behind it in Today, or on top of Today for one that is pinned.
    @discardableResult
    public mutating func duplicate(_ id: UUID, now: Date = Date()) -> UUID? {
        guard let item = self[id], item.kind == .tab, let space = home(of: item), let url = item.address else { return nil }
        let copy = open(url, title: item.pageTitle ?? item.title, in: space.id, behind: true, now: now)
        if item.section == .today, var new = self[copy] {
            new.parent = item.parent
            items.removeAll { $0.id == copy }
            items.insert(new, at: items.firstIndex { $0.id == id }.map { $0 + 1 } ?? items.count)
        }
        show(copy, now: now)
        return copy
    }

    /// A pinned folder in a pinned folder. (In Today there are none in one another, and what is in a feed's comes from it.)
    public nonisolated func canHoldFolder(_ item: PhoneItem) -> Bool { item.kind == .folder && item.section == .pinned && item.feed == nil }

    @discardableResult
    public mutating func makeFolder(_ name: String = "Folder", inside parent: UUID) -> UUID? {
        guard let outer = self[parent], canHoldFolder(outer), let space = outer.space else { return nil }
        var folder = Self.folder(name, .pinned, in: space)
        folder.parent = parent
        items.append(folder)
        expand(parent, true)
        return folder.id
    }

    // MARK: Profiles

    /// Those a new Space can have the sign-ins of.
    public nonisolated var keptProfiles: [PhoneProfile] { profiles.filter { $0.id != hidden?.profile } }

    /// A new Space with sign-ins of its own. The profile is called as the Space until it gets its name (`nameProfile`).
    @discardableResult
    public mutating func makeSpaceWithProfile(now: Date = Date()) -> UUID {
        let profile = UUID(), space = makeSpace(now: now)
        putProfile(profile, name: self.space(space)?.name)
        if let index = spaces.firstIndex(where: { $0.id == space }) { spaces[index].profile = profile }
        return space
    }

    /// After its Space got its first name.
    public mutating func nameProfile(asSpace id: UUID) {
        guard let space = space(id), onlyProfile(of: id) != nil else { return }
        putProfile(space.profile, name: space.name)
    }
}

/// Handoff: the page that is read here is offered by the person's other devices.
public nonisolated enum PhoneHandoff {
    /// The address as it may leave this phone: none of a page that is only in the person's own network, and never with a password in it.
    public static func address(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        (parts.user, parts.password) = (nil, nil)
        return parts.url.flatMap { PhoneIcons.isPublic($0) ? $0 : nil }
    }

    public static func title(_ title: String) -> String { PageText.singleLine(title, limit: 120) }
}
