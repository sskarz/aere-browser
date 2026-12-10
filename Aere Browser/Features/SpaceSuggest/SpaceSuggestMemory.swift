//
//  SpaceSuggestMemory.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, space-suggest) What "Move to <Space>?" learned in one profile: how often the user moved a host's
//  pages to each Space, and the hosts they said "Never for this site" to. Stored as one bounded JSON value in `meta`
//  (`AereStore.spaceSuggestKey`), so it is deleted with the profile (see `pruneSpaceSuggestMemory`). Never holds a
//  title, a path or anything but host names and Space ids.
//

import Foundation

nonisolated struct SpaceSuggestMemory: Codable, Equatable, Sendable {
    /// host → Space id → how many times the user moved that host's pages there.
    var moves: [String: [String: Int]] = [:]
    var never: [String] = []
    /// Hosts in the order they were last learned about (oldest first): what the cap evicts.
    var recent: [String] = []

    static let maxHosts = 500
    static let maxCount = 99
    /// A stored value larger than this is ignored (damaged or hostile).
    static let maxStoredBytes = 200_000

    func learned(host: String, spaceID: UUID) -> Int { moves[host]?[spaceID.uuidString] ?? 0 }
    func isNever(_ host: String) -> Bool { never.contains(host) }

    mutating func recordMove(host: String, to spaceID: UUID) {
        moves[host, default: [:]][spaceID.uuidString] = min(Self.maxCount, learned(host: host, spaceID: spaceID) + 1)
        touch(host)
    }

    /// "Undo" on the moved toast: the count goes back down (and away at zero).
    mutating func undoMove(host: String, from spaceID: UUID) {
        let count = learned(host: host, spaceID: spaceID) - 1
        if count > 0 {
            moves[host]?[spaceID.uuidString] = count
        } else {
            moves[host]?[spaceID.uuidString] = nil
            if moves[host]?.isEmpty == true { moves[host] = nil }
        }
    }

    mutating func recordNever(_ host: String) {
        if !never.contains(host) { never.append(host) }
        touch(host)
    }

    /// Forget Spaces that no longer exist.
    mutating func drop(spacesNotIn alive: Set<UUID>) {
        let keep = Set(alive.map(\.uuidString))
        for (host, counts) in moves {
            let kept = counts.filter { keep.contains($0.key) }
            moves[host] = kept.isEmpty ? nil : kept
        }
    }

    private mutating func touch(_ host: String) {
        recent.removeAll { $0 == host }
        recent.append(host)
        while recent.count > Self.maxHosts {
            let evicted = recent.removeFirst()
            moves[evicted] = nil
            never.removeAll { $0 == evicted }
        }
    }

    static func decode(_ json: String?) -> SpaceSuggestMemory {
        guard let json, json.utf8.count <= maxStoredBytes, let data = json.data(using: .utf8),
              var memory = try? JSONDecoder().decode(SpaceSuggestMemory.self, from: data) else { return SpaceSuggestMemory() }
        // Stored values are re-validated: only plausible counts and a bounded number of hosts.
        memory.moves = memory.moves.mapValues { $0.mapValues { min(max($0, 0), maxCount) }.filter { $0.value > 0 } }
        memory.moves = memory.moves.filter { !$0.value.isEmpty }
        if memory.recent.count > maxHosts { memory.recent = Array(memory.recent.suffix(maxHosts)) }
        let known = Set(memory.recent)
        memory.moves = memory.moves.filter { known.contains($0.key) }
        memory.never = Array(memory.never.filter { known.contains($0) }.prefix(maxHosts))
        return memory
    }

    var json: String? {
        guard !(moves.isEmpty && never.isEmpty), let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
