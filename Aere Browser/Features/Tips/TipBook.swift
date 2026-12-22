//
//  TipBook.swift
//  Aere Browser
//
//  (Tips from Cue, docs/features/tips.md) What Aere remembers about its tips, and the rules that keep them rare: how often
//  each card was shown or refused, how often a button that has a key was clicked. Counts and dates only: never a site, a
//  title or anything that was typed. Pure values, so every rule has a unit test.
//

import Foundation

/// The tips that come at the right moment. The raw value is stored: never change one.
nonisolated enum AereTip: String, CaseIterable, Sendable {
    case split, group, capture, fold, pin, reopen, reader
}

nonisolated struct TipBook: Codable, Equatable, Sendable {
    struct Card: Codable, Equatable, Sendable {
        var shown = 0
        var refused = 0
        var refusedAt: Date?
        /// How often it left before anyone could read it.
        var missed = 0
    }

    /// A key that could have been pressed instead of a click.
    struct Key: Codable, Equatable, Sendable {
        var clicks = 0
        var shown = 0
        var uses = 0
    }

    private(set) var cards: [String: Card] = [:]
    private(set) var keys: [String: Key] = [:]
    /// When tips could first show on this Mac: the first week allows two cards a day.
    private(set) var startedAt: Date?
    /// The cards of the last day.
    private(set) var shownAt: [Date] = []
    private(set) var refusalsInRow = 0
    private(set) var quietUntil: Date?
    /// "Show All Tips Again" was pressed: only what was used since then is known.
    private(set) var isFresh = false
    private(set) var known: Set<String> = []

    static let mostShown = 2
    static let refusalRest: TimeInterval = 14 * 86400
    static let refusalsForQuiet = 3
    static let longQuiet: TimeInterval = 30 * 86400
    static let firstWeek: TimeInterval = 7 * 86400
    static let afterFiveMoves: TimeInterval = 3600

    // MARK: Cards

    /// Whether `tip` may be shown at `now`. `isUsed`: the person has done it before, tip or not.
    func allows(_ tip: AereTip, isUsed: Bool, at now: Date, calendar: Calendar = .current) -> Bool {
        if known.contains(tip.rawValue) || (isUsed && !isFresh) { return false }
        if let quietUntil, now < quietUntil { return false }
        let card = cards[tip.rawValue] ?? Card()
        guard card.shown < Self.mostShown, card.refused < 2 else { return false }
        if let refusedAt = card.refusedAt, now.timeIntervalSince(refusedAt) < Self.refusalRest { return false }
        let isFirstWeek = startedAt.map { now.timeIntervalSince($0) < Self.firstWeek } ?? true
        return shownAt.count { calendar.isDate($0, inSameDayAs: now) } < (isFirstWeek ? 2 : 1)
    }

    mutating func start(at now: Date) { if startedAt == nil { startedAt = now } }

    mutating func noteShown(_ tip: AereTip, at now: Date) {
        start(at: now)
        cards[tip.rawValue, default: Card()].shown += 1
        shownAt = shownAt.filter { abs(now.timeIntervalSince($0)) < 86400 } + [now]
    }

    /// The person went on before the card could be read: that was no showing. Twice at most, or a card could flash up for ever.
    mutating func noteMissed(_ tip: AereTip) {
        guard var card = cards[tip.rawValue], card.shown > 0, card.missed < 2 else { return }
        card.shown -= 1
        card.missed += 1
        cards[tip.rawValue] = card
        if !shownAt.isEmpty { shownAt.removeLast() }
    }

    /// "Not Now": two weeks, the second time for good. Three in a row, whatever they were about: a quiet month.
    mutating func noteRefused(_ tip: AereTip, at now: Date) {
        cards[tip.rawValue, default: Card()].refused += 1
        cards[tip.rawValue]?.refusedAt = now
        refusalsInRow += 1
        guard refusalsInRow >= Self.refusalsForQuiet else { return }
        refusalsInRow = 0
        quietUntil = now.addingTimeInterval(Self.longQuiet)
    }

    /// What the tip is about was done, with its card or without: it is never suggested again.
    mutating func noteUsed(_ tip: AereTip) {
        known.insert(tip.rawValue)
        refusalsInRow = 0
    }

    /// The five quick moves have just ended: nothing more to learn for an hour.
    mutating func rest(until date: Date) { quietUntil = max(quietUntil ?? date, date) }

    /// Whether "Show All Tips Again" would change anything.
    var hasHistory: Bool { !cards.isEmpty || !keys.isEmpty || quietUntil != nil || !known.isEmpty }

    /// "Show All Tips Again".
    mutating func reset(at now: Date) {
        self = TipBook()
        startedAt = now
        isFresh = true
    }

    // MARK: Keys

    /// Something that has a key was clicked. True when its key is worth showing: every third click, three times at most, and
    /// never once the key was pressed twice.
    mutating func noteClick(on key: String) -> Bool {
        var entry = keys[key] ?? Key()
        guard entry.uses < 2, entry.shown < 3 else { return false }
        entry.clicks += 1
        let shows = entry.clicks % 3 == 0
        if shows { entry.shown += 1 }
        keys[key] = entry
        return shows
    }

    mutating func notePress(of key: String) {
        guard (keys[key]?.uses ?? 0) < 2 else { return }
        keys[key, default: Key()].uses += 1
    }
}
