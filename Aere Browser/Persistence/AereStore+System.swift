//
//  AereStore+System.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, system area) Store methods of the system-integration features. Space suggestions keep what
//  they learned per profile as one bounded JSON value in `meta` (key `space_suggest.<profile uuid>`), so no schema change
//  is needed.
//

import Foundation

extension AereStore {
    nonisolated static let spaceSuggestKeyPrefix = "space_suggest."

    static func spaceSuggestKey(_ profileID: UUID) -> String { spaceSuggestKeyPrefix + profileID.uuidString }

    /// One profile's Space-suggestion memory as stored (nil: nothing learned yet).
    func spaceSuggestMemoryJSON(profileID: UUID) async -> String? {
        await storedMeta(Self.spaceSuggestKey(profileID))
    }

    func saveSpaceSuggestMemoryJSON(_ json: String?, profileID: UUID) {
        setMeta(Self.spaceSuggestKey(profileID), json)
    }

    /// (#1237) A deleted profile takes what was learned about its Spaces with it: every memory whose profile isn't in
    /// `profileIDs` is removed (run when the workspace opens and whenever a memory is saved).
    func pruneSpaceSuggestMemory(keeping profileIDs: Set<UUID>) {
        let keep = Set(profileIDs.map { Self.spaceSuggestKey($0) })
        write("pruneSpaceSuggestMemory") { db in
            var stale: [String] = []
            try db.query("SELECT key FROM meta WHERE key LIKE ?", [.text(Self.spaceSuggestKeyPrefix + "%")]) { row in
                if let key = row.string(0), !keep.contains(key) { stale.append(key) }
            }
            for key in stale { try db.run("DELETE FROM meta WHERE key = ?", [.text(key)]) }
        }
    }
}
