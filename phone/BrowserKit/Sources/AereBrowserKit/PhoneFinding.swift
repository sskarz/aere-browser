//
//  PhoneFinding.swift
//  AereBrowserKit
//
//  (2026-12-26) What iOS itself knows of the browser: the pinned tabs, Favorites and notes that Spotlight finds, and the Space a Focus shows. As on the Mac
//  (`SpotlightIndexer`, `FocusFilterController`): names and addresses only, never a note's text, and nothing of private tabs.
//

import Foundation

public nonisolated struct PhoneFinding: Codable, Equatable, Identifiable, Sendable {
    public nonisolated enum Kind: String, Codable, Sendable { case favorite, pinned, note }

    /// The same as the Mac's: "aere/<profile>/<kind>/<item>".
    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    /// Nil: a note.
    public let url: URL?

    private init(_ kind: Kind, _ item: UUID, profile: UUID, title: String, detail: String, url: URL?) {
        (id, self.kind, self.title, self.detail, self.url) = ("aere/\(profile.uuidString)/\(kind.rawValue)/\(item.uuidString)", kind, String(title.prefix(200)), detail, url)
    }

    public static func parse(_ id: String) -> (kind: Kind, item: UUID)? {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "aere", UUID(uuidString: parts[1]) != nil, let kind = Kind(rawValue: parts[2]), let item = UUID(uuidString: parts[3]) else { return nil }
        return (kind, item)
    }

    public static func all(of sidebar: PhoneSidebar, _ shelf: PhoneShelf) -> [PhoneFinding] {
        let sidebar = sidebar.kept
        let tabs = sidebar.items.compactMap { item -> PhoneFinding? in
            // (What a feed brought is news, nothing the person put there.)
            guard item.kind == .tab, item.section != .today, !sidebar.isOfFeed(item), let profile = sidebar.profile(of: item), let url = item.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host(), !host.isEmpty else { return nil }
            let place = item.section == .favorite ? "Favorite" : item.space.flatMap(sidebar.space(_:))?.name ?? profile.name
            return PhoneFinding(item.section == .favorite ? .favorite : .pinned, item.id, profile: profile.id, title: item.name ?? (item.title.isEmpty ? URLDisplay.host(of: url) : item.title), detail: "\(URLDisplay.host(of: url)) \u{00B7} \(place)", url: url)
        }
        return tabs + shelf.notes.compactMap { note in sidebar.profile(note.profile).map { PhoneFinding(.note, note.id, profile: $0.id, title: note.title, detail: "Note", url: nil) } }
    }

    /// What has to be told to get from `old` to `new`.
    public static func changes(from old: [String: PhoneFinding], to new: [PhoneFinding]) -> (gone: [String], changed: [PhoneFinding]) {
        let ids = Set(new.map(\.id))
        return (old.keys.filter { !ids.contains($0) }.sorted(), new.filter { old[$0.id] != $0 })
    }
}

// MARK: - A Focus

/// The Space a Focus shows, and where the person was before.
public nonisolated struct PhoneFocus: Codable, Equatable, Sendable {
    public let space: UUID
    let before: UUID
}

extension PhoneSidebar {
    /// A Focus began or changed (`space`), or ended (nil). `last`: what this returned before. Who went somewhere else meanwhile stays there. Private tabs stay on screen:
    /// the Space is the one the person comes back to.
    public nonisolated mutating func follow(focus space: UUID?, after last: PhoneFocus?) -> PhoneFocus? {
        let here = keptSpace.id
        if let space, self.space(space) != nil, !isPrivate(space: space) {
            comeBack(to: space)
            return PhoneFocus(space: space, before: last.flatMap { $0.space == here ? $0.before : nil } ?? here)
        }
        if let last, last.space == here { comeBack(to: last.before) }
        return nil
    }

    private nonisolated mutating func comeBack(to space: UUID) {
        guard self.space(space) != nil else { return }
        if isPrivate { hidden?.before = space } else { go(to: space) }
    }
}
