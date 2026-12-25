//
//  PhoneClosed.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-25) Tabs in Today that nobody uses are put away after a while, by the Mac's rule (`TodayArchiveAfter`). They, and
//  the ones the person closed, can be had back for 30 days. The list is a part of the sidebar, so a tab is always in one of the two.
//

import Foundation

public nonisolated struct PhoneClosed: Codable, Equatable, Identifiable, Sendable {
    var item: PhoneItem
    let date: Date
    public var id: UUID { item.id }
    public var title: String { item.shownTitle }
    public var url: URL? { item.address }
}

/// The one closed last first.
nonisolated struct PhoneClosedList: Codable, Equatable, Sendable {
    var tabs: [PhoneClosed] = []

    /// As long as the Mac keeps what it put away.
    static let longest: TimeInterval = 30 * 24 * 3600
    static let most = 200

    init() {}

    /// What can't be read costs only itself, never the sidebar.
    init(from decoder: any Decoder) throws {
        struct Entry: Decodable {
            let tab: PhoneClosed?
            init(from decoder: any Decoder) { tab = try? PhoneClosed(from: decoder) }
        }
        tabs = ((try? decoder.container(keyedBy: CodingKeys.self).decode([Entry].self, forKey: .tabs)) ?? []).compactMap(\.tab)
    }
}

extension PhoneSidebar {
    /// Those with the sign-ins of the Space the person is in.
    public nonisolated var closed: [PhoneClosed] {
        (closedList?.tabs ?? []).filter { isOf(space.profile, $0) }
    }

    private nonisolated func isOf(_ profile: UUID, _ tab: PhoneClosed) -> Bool { spaces.contains { $0.id == tab.item.space && $0.profile == profile } }

    private nonisolated mutating func changeClosed(_ body: (inout [PhoneClosed]) -> Void) {
        var list = closedList ?? PhoneClosedList()
        body(&list.tabs)
        closedList = list.tabs.isEmpty ? nil : list
    }

    /// Only pages: a file or an empty tab is nothing to come back to.
    nonisolated mutating func remember(_ gone: [PhoneItem], now: Date) {
        var pages = Set<String>()
        let new = gone.filter { $0.kind == .tab && $0.section == .today && !isPrivate($0) && ["http", "https"].contains($0.url?.scheme?.lowercased() ?? "") }.compactMap { item -> PhoneClosed? in
            // The same page twice is one row.
            guard pages.insert("\(item.space?.uuidString ?? "") \(item.url?.absoluteString ?? "")").inserted else { return nil }
            var item = item
            item.parent = nil
            return PhoneClosed(item: item, date: now)
        }
        guard !new.isEmpty else { return }
        changeClosed { tabs in
            tabs.removeAll { old in new.contains { $0.id == old.id || $0.item.url == old.item.url && $0.item.space == old.item.space } }
            tabs = Array((new + tabs).prefix(PhoneClosedList.most))
        }
        forgetOldClosed(now: now)
    }

    public nonisolated mutating func forgetOldClosed(now: Date = Date()) {
        guard let tabs = closedList?.tabs, tabs.contains(where: { now.timeIntervalSince($0.date) >= PhoneClosedList.longest }) else { return }
        changeClosed { $0.removeAll { now.timeIntervalSince($0.date) >= PhoneClosedList.longest } }
    }

    /// Back at the top of Today of the Space it was in, and on screen.
    public mutating func reopen(_ id: UUID, now: Date = Date()) {
        guard var item = closedList?.tabs.first(where: { $0.id == id })?.item else { return }
        // (A Mac may have brought it back meanwhile.)
        if self[id] == nil {
            if item.space.flatMap(space(_:)) == nil { item.space = current }
            items.insert(item, at: items.firstIndex { $0.section == .today && $0.space == item.space } ?? items.count)
        }
        forgetClosed([id])
        show(id, now: now)
    }

    public nonisolated mutating func forgetClosed(_ ids: Set<UUID>) {
        guard closedList != nil else { return }
        changeClosed { $0.removeAll { ids.contains($0.id) } }
    }

    /// With History. `urls`: nil is all of it.
    public nonisolated mutating func forgetClosed(of profile: UUID, _ urls: [URL]? = nil) {
        let keys = urls.map { Set($0.map(PhoneStore.key)) }
        forgetClosed(Set((closedList?.tabs ?? []).filter { tab in isOf(profile, tab) && keys.map { keys in tab.url.map { keys.contains(PhoneStore.key($0)) } ?? true } ?? true }.map(\.id)))
    }

    /// The Spaces came from iCloud under other names. What was in one that isn't here any more is forgotten: nothing says whose sign-ins it had.
    nonisolated mutating func bringClosed(of old: PhoneSidebar, to spaces: [UUID: UUID]) {
        let known = Set(items.map(\.id))
        let tabs = (old.closedList?.tabs ?? []).compactMap { tab -> PhoneClosed? in
            guard !known.contains(tab.id), let space = tab.item.space.flatMap({ spaces[$0] }) else { return nil }
            var tab = tab
            tab.item.space = space
            return tab
        }
        changeClosed { $0 = tabs }
    }

    nonisolated mutating func moveClosed(from space: PhoneSpace, to heir: PhoneSpace) {
        guard closedList != nil else { return }
        changeClosed { tabs in
            guard heir.profile == space.profile else { return tabs.removeAll { $0.item.space == space.id } }
            for index in tabs.indices where tabs[index].item.space == space.id { tabs[index].item.space = heir.id }
        }
    }

    // MARK: Putting away

    /// The tabs in Today nobody used for so long. Never the one on screen. `start`: when that time last got shorter (`PhoneBrowser.archiveAfter`).
    public nonisolated func unused(for time: TimeInterval, since start: Date, now: Date = Date()) -> [PhoneItem] {
        let shown = space.selected
        return items.filter { $0.section == .today && $0.kind == .tab && !isPrivate($0) && $0.id != shown && now.timeIntervalSince(max($0.used, start)) >= time }
    }

    @discardableResult
    public mutating func putAway(_ ids: Set<UUID>, now: Date = Date()) -> [PhoneItem] {
        let shown = space.selected, gone = close(all: items.filter { ids.contains($0.id) && $0.id != shown && $0.section == .today && $0.kind == .tab }, now: now)
        removeEmptyFolders()
        return gone
    }

    /// What is on screen is in use, however long ago it was opened. (An hour is near enough: each change is written down.)
    public mutating func stillShown(now: Date = Date()) {
        guard let shown = space.selected, let index = items.firstIndex(where: { $0.id == shown }), now.timeIntervalSince(items[index].used) > 3600 else { return }
        items[index].used = now
    }
}

// MARK: - The choice

extension PhoneBrowser {
    public nonisolated struct ArchiveChoice: Identifiable, Sendable {
        public let id: String
        public let name: String
    }
    /// The Mac's.
    public nonisolated static let archiveChoices = TodayArchiveAfter.allCases.map { ArchiveChoice(id: $0.rawValue, name: $0.label) }

    public nonisolated static let neverArchive = TodayArchiveAfter.never.rawValue

    /// Asks before anything goes: a page may be playing. Nil: never.
    public func unusedTabs(now: Date = Date()) -> [PhoneItem] {
        guard let time = archiveAfter.seconds else { return [] }
        return sidebar.unused(for: time, since: archiveStart, now: now)
    }
}
