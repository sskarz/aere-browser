//
//  ClearedLog.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) Clearing beats Undo. Removing an answer shows Undo for 8 s; when the
//  person then says Forget This Site or Clear Browsing Data, that Undo must not bring the answer back. Whoever offers the Undo
//  keeps `mark` from the moment of the removal and asks with it later. In memory: no Undo outlives the app.
//

import Foundation

nonisolated struct ClearedLog {
    enum What: Equatable {
        /// Forget This Site: everything of the site.
        case site(String)
        /// Clear Browsing Data with cookies and site data: the notifications answers given since then (nil: all).
        case notifications(since: Date?)
        /// Clear Browsing Data with the browsing history: the pages closed since then (nil: all).
        case history(since: Date?)
    }

    private var entries: [(what: What, profileID: UUID)] = []

    var mark: Int { entries.count }

    mutating func note(_ what: What, profileID: UUID) { entries.append((what, profileID)) }

    /// Whether the site of `host` was forgotten after `mark`.
    func hasForgotten(host: String, profileID: UUID, after mark: Int) -> Bool {
        entries.dropFirst(mark).contains { entry in
            guard entry.profileID == profileID, case .site(let site) = entry.what else { return false }
            return SiteIdentity.host(host, isWithin: site)
        }
    }

    /// Whether a page closed on `date` was cleared after `mark`.
    func hasClearedHistory(closed date: Date, profileID: UUID, after mark: Int) -> Bool {
        entries.dropFirst(mark).contains { entry in
            guard entry.profileID == profileID, case .history(let since) = entry.what else { return false }
            return since.map { date >= $0 } ?? true
        }
    }

    /// Whether a notifications answer given on `decided` was cleared after `mark`.
    func hasClearedNotifications(decided: Date?, profileID: UUID, after mark: Int) -> Bool {
        entries.dropFirst(mark).contains { entry in
            guard entry.profileID == profileID, case .notifications(let since) = entry.what else { return false }
            return since.map { (decided ?? .distantPast) >= $0 } ?? true
        }
    }
}
