//
//  SyncTurn.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md) Macs join one after the other. Two that are turned on right after each other would each
//  find an iCloud that is empty or half full, and send everything: every Space and tab twice. So a Mac that joins first writes
//  into one record that it is its turn. iCloud takes that from one Mac only. Then it reads iCloud again, matches what is there
//  with its own things (`SyncJoin`), sends the rest, and lets the next one in.
//

import Foundation

/// How far a Mac is that was just turned on. Kept with the rest, for a relaunch. Nil once everything it had is in iCloud.
nonisolated enum SyncArrival: String, Sendable {
    /// Wants its turn. Nothing of its own goes out, and what comes in isn't shown yet.
    case waiting
    /// It has the turn, and sends.
    case sending
}

/// The record that says whose turn it is.
nonisolated enum SyncTurn {
    /// Not a kind of its own: an Aere that doesn't know it leaves it alone.
    static let name = "turn"
    /// The Mac that sends (none: it's free), what it is called, and when it last said so (ms).
    static let mac = "mac", macName = "name", at = "at"

    /// A Mac that sends says so again after this long.
    static let saysAgainAfter: TimeInterval = 45
    /// Nothing was heard of it for this long, by the clock of the Mac that waits: it was switched off or lost its connection.
    /// The next one goes ahead, and the first starts over when it is back.
    static let isLostAfter: TimeInterval = 150

    /// Who is sending, for someone who only looks. Nil when that was too long ago to be true still.
    @MainActor static func sender(_ records: [SyncCloudRecord], besides mac: String, now: Date) -> String? {
        guard let payload = records.first(where: { $0.name == name })?.payload, let holder = payload[Self.mac], holder != mac,
              let at = payload[Self.at].flatMap(Double.init), abs(now.timeIntervalSince1970 - at / 1000) < 600 else { return nil }
        let called = SharedSpaceText.line(payload[macName] ?? "", limit: 60)
        return called.isEmpty ? "other Mac" : called
    }
}
