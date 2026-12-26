//
//  PhonePrivate.swift
//  AereBrowserKit
//
//  (iPhone browser, 2026-12-25) Private tabs are a Space of their own, with sign-ins of its own, that goes with its last tab. It is in the sidebar the
//  screens look at, and in no other: what is written down, what sync sees and what other devices are told is `kept`.
//

import Foundation

public nonisolated struct PhonePrivate: Codable, Equatable, Sendable {
    let space: UUID
    let profile: UUID
    /// The Space the person came from, and goes back to.
    var before: UUID
}

extension PhoneSpace {
    nonisolated static let privateTheme = "private"
}

extension PhoneSidebar {
    /// The person is among their private tabs.
    public nonisolated var isPrivate: Bool { hidden?.space == current }
    public nonisolated var hasPrivate: Bool { hidden != nil }
    public nonisolated func isPrivate(_ item: PhoneItem) -> Bool { hidden != nil && item.space == hidden?.space }
    public nonisolated func isPrivate(space: UUID) -> Bool { hidden?.space == space }
    /// A page's cookies and sign-ins.
    public nonisolated func isPrivate(website: UUID) -> Bool { hidden.map { hidden in profiles.contains { $0.id == hidden.profile && $0.website == website } } ?? false }

    /// The Space the person is in, or came from: its History and its sites' icons are what there is to look at.
    public nonisolated var keptSpace: PhoneSpace {
        guard let hidden, hidden.space == current else { return space }
        return space(hidden.before) ?? spaces[0]
    }

    /// Without private tabs. There is always another Space: a private one never comes first.
    nonisolated var kept: PhoneSidebar {
        guard let hidden else { return self }
        var kept = self
        kept.items.removeAll { $0.space == hidden.space }
        kept.spaces.removeAll { $0.id == hidden.space }
        kept.profiles.removeAll { $0.id == hidden.profile }
        kept.hidden = nil
        if current == hidden.space { kept.jump(to: kept.space(hidden.before)?.id ?? kept.spaces[0].id) }
        return kept
    }

    /// What sync or the disk says, with the private tabs that are open.
    nonisolated func withPrivate(of old: PhoneSidebar) -> PhoneSidebar {
        guard hidden == nil, let hidden = old.hidden, let space = old.space(hidden.space), let profile = old.profile(hidden.profile) else { return self }
        var new = self
        new.profiles.append(profile)
        new.spaces.append(space)
        new.items += old.items.filter { $0.space == hidden.space }
        new.hidden = hidden
        if old.current == hidden.space {
            // (Where the person comes back to may be another one by now.)
            new.hidden?.before = current
            new.jump(to: hidden.space)
        }
        return new
    }

    /// To the private tabs. There is one place for them.
    public mutating func openPrivate(now: Date = Date()) {
        if hidden == nil {
            let new = PhonePrivate(space: UUID(), profile: UUID(), before: current)
            profiles.append(PhoneProfile(id: new.profile, name: "Private", website: UUID()))
            spaces.append(PhoneSpace(id: new.space, name: "Private", profile: new.profile, theme: PhoneSpace.privateTheme))
            hidden = new
        }
        if let hidden { go(to: hidden.space, now: now) }
    }

    /// All of them, at once and for good.
    public nonisolated mutating func closePrivate() { self = kept }

    nonisolated var hasPrivateTabs: Bool { hidden.map { hidden in items.contains { $0.space == hidden.space && $0.kind == .tab } } ?? false }

    /// The place goes with its last tab, or when the person leaves it without having opened one. `before`: how it was before this change.
    nonisolated mutating func tidyPrivate(before: PhoneSidebar) {
        guard hidden != nil, !hasPrivateTabs, before.hasPrivateTabs || !isPrivate else { return }
        closePrivate()
    }
}
