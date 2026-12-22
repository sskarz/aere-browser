//
//  TipMoments.swift
//  Aere Browser
//
//  (Tips from Cue, docs/features/tips.md) Notices the moment a tip would help, from what happens in one window. All of it is
//  in memory, for the last minutes only, and none of it is ever stored.
//

import Foundation

nonisolated struct TipMoments {
    // MARK: Two tabs, back and forth

    private var switches: [(id: UUID, at: Date)] = []

    /// A tab was selected. The other tab, when the person has gone from one to the other and back again within a minute.
    mutating func selected(_ id: UUID, at now: Date) -> UUID? {
        guard switches.last?.id != id else { return nil }
        switches = switches.suffix(3) + [(id, now)]
        guard switches.count == 4, switches[0].id == switches[2].id, switches[1].id == switches[3].id,
              now.timeIntervalSince(switches[0].at) <= 60 else { return nil }
        let other = switches[2].id
        switches = []
        return other
    }

    // MARK: Hunting through a pile

    static let pile = 10
    private var visits: [(id: UUID, at: Date)] = []
    private var pileSize = 0
    private var scrolling: (from: Date, down: Double, up: Double, place: Double)?

    /// Four different tabs of a pile of `loose` ones looked at within 12 s: the person is looking for one. A pile that changed
    /// starts over: closing one tab after the other, or opening new ones, selects others too.
    mutating func looked(at id: UUID, loose: Int, at now: Date) -> Bool {
        if loose != pileSize { visits = [] }
        pileSize = loose
        visits = visits.filter { now.timeIntervalSince($0.at) <= 12 && $0.id != id } + [(id, now)]
        guard loose >= Self.pile, visits.count >= 4 else { return false }
        visits = []
        return true
    }

    /// The list of tabs was scrolled to `place`; it shows `height` of it. More than one and a half times that within 8 s, half
    /// of it each way at least, is looking for something; down to the end (and the bounce there) is not.
    mutating func scrolled(to place: Double, height: Double, loose: @autoclosure () -> Int, at now: Date) -> Bool {
        guard let last = scrolling, now.timeIntervalSince(last.from) <= 8 else {
            scrolling = (now, 0, 0, place)
            return false
        }
        let down = last.down + max(0, place - last.place), up = last.up + max(0, last.place - place)
        guard height > 0, down + up > height * 1.5, min(down, up) >= height / 2 else {
            scrolling = (last.from, down, up, place)
            return false
        }
        scrolling = nil
        return loose() >= Self.pile
    }

    // MARK: A link opened, and straight back

    private struct Page {
        var address: String
        var since: Date
        var before: String?
        /// Quick looks away from each page.
        var looks: [String: [Date]] = [:]
    }
    private var pages: [UUID: Page] = [:]

    /// `tab` shows `address` now; `isBack`: there is a page to go forward to. The link that was looked at, the second time
    /// one was opened from this page and left again at once.
    mutating func showed(_ address: String, in tab: UUID, isBack: Bool, at now: Date) -> String? {
        guard var page = pages[tab] else {
            if pages.count > 60 { pages = [:] }
            pages[tab] = Page(address: address, since: now)
            return nil
        }
        guard address != page.address else { return nil }
        var found: String?
        if isBack, address == page.before, now.timeIntervalSince(page.since) <= 20 {
            let looks = (page.looks[address] ?? []).filter { now.timeIntervalSince($0) <= 600 } + [now]
            page.looks = [address: looks]
            if looks.count >= 2 {
                page.looks = [:]
                found = page.address
            }
        }
        (page.before, page.address, page.since) = (page.address, address, now)
        pages[tab] = page
        return found
    }

    // MARK: Larger, larger, larger

    private var zooms: (tab: UUID, count: Int, at: Date)?

    /// ⌘+ (1), ⌘− (−1) or ⌘0 (0) in `tab`. True at the third step larger in a row.
    mutating func zoomed(_ direction: Int, in tab: UUID, at now: Date) -> Bool {
        guard direction > 0 else {
            zooms = nil
            return false
        }
        let goesOn = zooms.map { $0.tab == tab && now.timeIntervalSince($0.at) <= 60 } ?? false
        let count = goesOn ? (zooms?.count ?? 0) + 1 : 1
        zooms = (tab, count, now)
        return count == 3
    }

    // MARK: A tab that was closed a moment ago

    private var closed: (words: [String], at: Date)?

    mutating func closedTab(title: String, host: String?, at now: Date) {
        closed = (Self.words(title) + Self.words(host ?? "").filter { !["www", "com", "org", "net"].contains($0) }, now)
    }

    /// Whether `text`, typed in the Command Bar, looks for the tab that was closed within the last minute.
    mutating func typed(_ text: String, at now: Date) -> Bool {
        guard let closed, now.timeIntervalSince(closed.at) <= 60 else { return false }
        let typed = Self.words(text).filter { !["www", "com", "org", "net", "http", "https"].contains($0) }
        guard typed.contains(where: { $0.count >= 3 }),
              typed.allSatisfy({ word in closed.words.contains { $0.hasPrefix(word) } }) else { return false }
        self.closed = nil
        return true
    }

    /// The tab came back: there is nothing to look for.
    mutating func reopened() { closed = nil }

    private static func words(_ string: String) -> [String] {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: The same site, day after day

    /// Whether someone who opened these pages of one site keeps coming back to it: on four different days, today included, or
    /// ten times to the same page (History has one line per page, with its last day only).
    static func comesBack(_ pages: [(visits: Int, last: Date)], at now: Date, calendar: Calendar = .current) -> Bool {
        let recent = pages.filter { $0.last > now.addingTimeInterval(-10 * 86400) }
        return days(recent.map(\.last) + [now], calendar: calendar) >= 4 || recent.contains { $0.visits >= 10 }
    }

    /// On how many different days the pages of `visits` were opened, today included.
    static func days(_ visits: [Date], calendar: Calendar = .current) -> Int {
        Set(visits.map { calendar.startOfDay(for: $0) }).count
    }

    /// What to call a site on a button: the part of its title that is its name ("Inbox – Example Mail" → "Example Mail"), else its
    /// address.
    static func siteName(title: String, host: String) -> String {
        let address = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let plain = words(address).joined()
        let parts = title.split { "-–—|·•:".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
        let name = parts.reversed().first { part in
            let squeezed = words(part).joined()
            return part.count <= 18 && squeezed.count >= 3 && plain.contains(squeezed)
        }
        return name ?? address
    }
}
