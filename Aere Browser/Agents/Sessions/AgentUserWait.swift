//
//  AgentUserWait.swift
//  Aere Browser
//
//  (2026-12-18, card waits) How long an agent's calls waited on the person: the time one of its cards (a grant card,
//  `AgentGrantPresenter`; the command line's consent card, `AgentBridgeConsent`) was queued or on screen. A script's
//  time limit leaves that time out (`aere script`'s `--timeout`, `browser_script`'s limit): a person reading a card
//  isn't the script running too long.
//
//  Waits are kept per key: a session ("session:<id>") or a command-line client ("client:<id>", its consent card, asked
//  before its session exists). Several cards of one key at once count once (the key waits while any is up). Only the
//  last few minutes are kept: a script asks about the span of its own calls.
//

import Foundation

@MainActor
final class AgentUserWait {
    static let shared = AgentUserWait()

    /// The most a script's limit is pushed out by card time, seconds (a stuck call can't keep a script forever).
    nonisolated static let maxExtension: TimeInterval = 600
    /// Closed waits older than this are dropped.
    nonisolated static let keepFor: TimeInterval = 30 * 60
    nonisolated static let maxIntervalsPerKey = 64

    nonisolated static func key(session: AgentSessionID) -> String { "session:" + session.rawValue }
    nonisolated static func key(client: String) -> String { "client:" + client }
    /// (2026-12-18, redirects) A card about one tab (its page's own navigation): `navigate` waits on these only.
    nonisolated static func key(tab: UUID) -> String { "tab:" + tab.uuidString }

    private struct Entry {
        var open = 0
        var openSince: Date?
        var closed: [(start: Date, end: Date)] = []
    }

    private var entries: [String: Entry] = [:]
    private var tokens: [UUID: String] = [:]
    private var observers: [UUID: @MainActor () -> Void] = [:]

    /// A card of `key` is queued or shown from `now` on; pass the token to `end` once it is answered (any way).
    func begin(_ key: String, at now: Date = Date()) -> UUID {
        var entry = entries[key] ?? Entry()
        if entry.open == 0 { entry.openSince = now }
        entry.open += 1
        entries[key] = entry
        let token = UUID()
        tokens[token] = key
        notify()
        return token
    }

    /// The card of `token` was answered (a second call does nothing).
    func end(_ token: UUID, at now: Date = Date()) {
        guard let key = tokens.removeValue(forKey: token), var entry = entries[key], entry.open > 0 else { return }
        entry.open -= 1
        if entry.open == 0, let since = entry.openSince {
            entry.closed.append((since, max(since, now)))
            entry.openSince = nil
        }
        if entry.closed.count > Self.maxIntervalsPerKey { entry.closed.removeFirst(entry.closed.count - Self.maxIntervalsPerKey) }
        entries[key] = entry
        // Old waits go, of every key (a session's or a one-off client's key is never used again once it ends).
        for (other, var old) in entries {
            old.closed.removeAll { now.timeIntervalSince($0.end) > Self.keepFor }
            entries[other] = old.open == 0 && old.closed.isEmpty ? nil : old
        }
        notify()
    }

    /// Whether a card of any of `keys` is waiting now.
    func isWaiting(_ keys: [String]) -> Bool {
        keys.contains { (entries[$0]?.open ?? 0) > 0 }
    }

    /// Seconds between `from` and `to` during which a card of any of `keys` waited (overlaps counted once).
    func seconds(_ keys: [String], from: Date, to: Date = Date()) -> TimeInterval {
        guard to > from else { return 0 }
        var spans: [(Date, Date)] = []
        for key in Set(keys) {
            guard let entry = entries[key] else { continue }
            spans += entry.closed.map { ($0.start, $0.end) }
            if let since = entry.openSince { spans.append((since, to)) }
        }
        return Self.union(spans, from: from, to: to)
    }

    /// Calls `change` (on the main actor) whenever a wait begins or ends; returns the token for `stopObserving`.
    func observe(_ change: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        observers[token] = change
        return token
    }

    func stopObserving(_ token: UUID) { observers[token] = nil }

    func resetForTests() {
        entries = [:]
        tokens = [:]
    }

    private func notify() {
        for change in observers.values { change() }
    }

    /// The length of the union of `spans`, each clipped to `from...to`.
    nonisolated static func union(_ spans: [(Date, Date)], from: Date, to: Date) -> TimeInterval {
        let clipped = spans.compactMap { span -> (Date, Date)? in
            let start = max(span.0, from), end = min(span.1, to)
            return end > start ? (start, end) : nil
        }.sorted { $0.0 < $1.0 }
        var total: TimeInterval = 0
        var current: (Date, Date)?
        for span in clipped {
            if let open = current, span.0 <= open.1 {
                current = (open.0, max(open.1, span.1))
            } else {
                if let open = current { total += open.1.timeIntervalSince(open.0) }
                current = span
            }
        }
        if let open = current { total += open.1.timeIntervalSince(open.0) }
        return total
    }
}
