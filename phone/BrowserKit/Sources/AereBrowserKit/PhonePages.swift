//
//  PhonePages.swift
//  AereBrowserKit
//
//  (iPhone browser) More than one page on the screen: a link to another site over the pinned tab it was pressed in (the Mac's rule:
//  docs/features/space-keys-archive-pinned-peek.md, 3), and two pages beside each other on an open iPhone Duo.
//

import Foundation

public nonisolated enum PhoneFold {
    /// Whether a link that was pressed in a pinned tab opens over it. `home`: the address it was pinned with. That one's site is always followed in the tab.
    public static func opens(_ url: URL?, from page: URL?, home: URL?) -> Bool {
        guard let site = PhoneSites.site(of: url), let here = PhoneSites.site(of: page) else { return false }
        return site != here && site != PhoneSites.site(of: home)
    }

    /// Where a sign-in that begins with this link ends: the pinned tab's own site, if the link names that as where to come back. The tab takes over then.
    public static func returns(of link: URL, to pages: [URL?]) -> Set<String> {
        var sites = Set(pages.compactMap(PhoneSites.site(of:)))
        if let own = PhoneSites.site(of: link) { sites.remove(own) }
        let named = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.compactMap { PhoneSites.site(of: $0.value.flatMap(URL.init(string:))) } ?? []
        return sites.intersection(named)
    }

    public static func isReturn(_ url: URL?, to sites: Set<String>) -> Bool { PhoneSites.site(of: url).map(sites.contains) ?? false }
}

public nonisolated struct PhonePair: Equatable, Sendable {
    public private(set) var left: UUID
    public private(set) var right: UUID
    /// How much of the width the left one has.
    public private(set) var cut = 0.5

    /// Nil: a page beside itself.
    public init?(left: UUID, right: UUID) {
        guard left != right else { return nil }
        (self.left, self.right) = (left, right)
    }

    public func has(_ id: UUID) -> Bool { left == id || right == id }
    public func other(than id: UUID) -> UUID { left == id ? right : left }

    /// Another page on one side. One that is on the other side already changes places with what is there.
    public mutating func put(_ id: UUID, onLeft: Bool) {
        if id == (onLeft ? right : left) { (left, right) = (right, left) } else if onLeft { left = id } else { right = id }
    }

    /// The line between them was let go. Nil if one of them has no room left; `stays` is the other one.
    public mutating func letGo(at place: Double) -> UUID? {
        if place < 0.2 { return right }
        if place > 0.8 { return left }
        cut = [0.4, 0.5, 0.6].min { abs($0 - place) < abs($1 - place) } ?? 0.5
        return nil
    }
}

/// Which card of the screen shows which page. A page that stays keeps its card, and so slides and grows instead of being drawn anew.
public nonisolated struct PhoneCards: Equatable, Sendable {
    private var cards: [UUID: Int] = [:]
    /// The one the person is in.
    private var main = 0

    public init() {}

    /// `shown`: the page the person is in, then the one beside it.
    public mutating func arrange(_ shown: [UUID]) {
        guard let first = shown.first else { return cards = [:] }
        let second = shown.dropFirst().first
        let place = cards[first] ?? second.flatMap { cards[$0] }.map { 1 - $0 } ?? main
        main = place
        cards = [first: place]
        if let second { cards[second] = 1 - place }
    }

    public func card(of id: UUID?) -> Int { id.flatMap { cards[$0] } ?? main }
}
