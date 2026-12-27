//
//  SyncJoin.swift
//  Aere Browser
//
//  (Sync) A Mac that has things of its own meets iCloud that has things already. Finds out what is the same on both sides, so
//  nothing shows twice: Spaces with one name, folders with one name in the same place, a page pinned in the same Space. This
//  Mac's things keep their ids, and a matched profile its sign-ins.
//

import Foundation

nonisolated enum SyncJoin {
    enum Way: String, Sendable {
        case keepBoth
        /// This Mac's Spaces, pinned tabs and choices make room for iCloud's. A profile only this Mac has stays, with its Spaces.
        case useCloud
    }

    /// What the card says before anything is changed.
    struct Preview: Equatable, Sendable {
        var tabsInCloud = 0
        var tabsHere = 0
        /// Pinned in the same Space on both sides.
        var tabsOnBoth = 0
        var spacesInCloud: [String] = []
        /// Spaces this Mac has and iCloud doesn't.
        var spacesOnlyHere: [String] = []
        var tabsTogether: Int { tabsInCloud + tabsHere - tabsOnBoth }
        /// This Mac has nothing iCloud hasn't.
        var hasNothingOfItsOwn: Bool { tabsHere == tabsOnBoth && spacesOnlyHere.isEmpty }
    }

    /// Matches this Mac's things with `ledger`, which holds what is in iCloud. Answers what has to go from this Mac. `addingOwn`:
    /// keeping both, a name or icon only this Mac has goes to iCloud (nil: the sidebar isn't synced).
    static func match(_ entities: [SyncEntity], in ledger: inout SyncLedger, way: Way, addingOwn now: Date? = nil) -> [SyncPlan.Removal] {
        var left: [SyncEntity] = []

        func shared(_ kind: SyncKind, _ localID: String?) -> String? {
            guard let localID, let record = ledger.record(kind, id: localID), record.isHere else { return nil }
            return record.syncID
        }
        func text(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func address(_ value: String?) -> String? { value.flatMap(URL.init(string:)).map(PinnedHome.key) }

        // The same id: this Mac was here before, or it is a setting.
        for entity in entities {
            // Matched before (a Mac that joins looks again just before it sends).
            if ledger.record(entity.kind, id: entity.id)?.isHere == true { continue }
            // (A choice that is deleted there was removed on another Mac.)
            if let record = ledger.records[entity.kind.recordName(entity.id)],
               (record.isAlive && !record.isHere) || (record.payload.isDeleted && entity.kind.part == .choices) {
                ledger.match(entity, with: record.name)
            } else {
                left.append(entity)
            }
        }
        var free = Dictionary(grouping: ledger.records.values.filter { $0.kind != nil && $0.isAlive && !$0.isHere }.sorted { $0.name < $1.name }, by: { $0.kind! })
        /// Matches what has the same key on both sides and is the same. Only those with one key are compared: thousands of imported
        /// bookmarks on each side are nothing unusual.
        func each(_ kind: SyncKind, _ key: (SyncEntity) -> String?, _ cloudKey: (SyncRecord) -> String?, _ isSame: (SyncEntity, SyncRecord) -> Bool = { _, _ in true }) {
            var places: [String: [SyncRecord]] = [:]
            for record in free[kind] ?? [] {
                if let theirs = cloudKey(record) { places[theirs, default: []].append(record) }
            }
            guard !places.isEmpty else { return }
            var taken = Set<String>()
            left.removeAll { entity in
                guard entity.kind == kind, let mine = key(entity), let index = places[mine]?.firstIndex(where: { isSame(entity, $0) }),
                      let record = places[mine]?.remove(at: index) else { return false }
                ledger.match(entity, with: record.name, addingOwn: way == .keepBoth ? now : nil)
                taken.insert(record.name)
                return true
            }
            free[kind]?.removeAll { taken.contains($0.name) }
        }
        each(.profile, { text($0["name"]) }, { text($0.payload["name"]) })
        // One person with one profile on each Mac, whatever they called it.
        if entities.filter({ $0.kind == .profile }).count == 1, ledger.records.values.filter({ $0.kind == .profile && $0.isAlive }).count == 1 {
            each(.profile, { _ in "" }, { _ in "" })
        }
        each(.space, { text($0["name"]) }, { text($0.payload["name"]) }) { shared(.profile, $0["profile"]) == $1.payload["profile"] }
        func isSamePlace(_ entity: SyncEntity, _ record: SyncRecord) -> Bool {
            guard entity["type"] == record.payload["type"], entity["section"] == record.payload["section"] else { return false }
            if entity["section"] == "favorite" { return shared(.profile, entity["profile"]).map { $0 == record.payload["profile"] } ?? false }
            return shared(.space, entity["space"]).map { $0 == record.payload["space"] } ?? false
        }
        func isSameFolder(_ entity: SyncEntity, _ record: SyncRecord) -> Bool {
            entity["parent"] == nil ? record.payload["parent"] == nil : shared(.item, entity["parent"]).map { $0 == record.payload["parent"] } ?? false
        }
        // (A folder comes before what is in it, so its match is known.)
        each(.item, { $0["type"] == "folder" ? text($0["title"]) : nil }, { $0.payload["type"] == "folder" ? text($0.payload["title"]) : nil }) {
            isSamePlace($0, $1) && isSameFolder($0, $1)
        }
        // (Two tabs with one address: the one with the same name first.)
        for (sameFolder, sameName) in [(true, true), (true, false), (false, false)] {
            each(.item, { $0["type"] == "tab" ? address($0["url"]) : nil }, { $0.payload["type"] == "tab" ? address($0.payload["url"]) : nil }) {
                isSamePlace($0, $1) && (!sameFolder || isSameFolder($0, $1)) && (!sameName || $0["name"] == $1.payload["name"])
            }
        }
        let twins = ledger.adoptTwins(of: left)
        left.removeAll { twins.contains($0.id) }
        each(.keyword, { text($0["keyword"]) }, { text($0.payload["keyword"]) })
        each(.route, { $0["pattern"] ?? "" }, { $0.payload["pattern"] ?? "" }) { entity, record in
            entity["match"] == record.payload["match"] && entity["pattern"] == record.payload["pattern"] && shared(.space, entity["space"]) == record.payload["space"]
        }

        let cloudHas = Set(ledger.records.values.lazy.filter(\.isAlive).compactMap(\.kind))
        /// Spaces that stay because their profile is only on this Mac.
        let ownSpaces = Set(left.filter { $0.kind == .space && shared(.profile, $0["profile"]) == nil }.map(\.id))
        func goes(_ entity: SyncEntity) -> Bool {
            switch (entity.kind, way) {
            // (Reading List, highlights and notes are put together, whatever was chosen: nothing that was written goes.)
            case (.profile, _), (.choice, _), (.mac, _), (.page, _), (.mark, _), (.note, _): false
            case (.space, .useCloud): cloudHas.contains(.space) && !ownSpaces.contains(entity.id)
            case (.item, .useCloud):
                cloudHas.contains(.space) && (entity["section"] == "favorite" ? shared(.profile, entity["profile"]) != nil : !ownSpaces.contains(entity["space"] ?? ""))
            case (_, .useCloud): cloudHas.contains(entity.kind) || entity.isShipped
            case (.space, .keepBoth), (.keyword, .keepBoth): entity.isShipped && cloudHas.contains(entity.kind)
            case (_, .keepBoth): false
            }
        }
        func depth(_ entity: SyncEntity) -> Int { entity.kind == .space ? 2 : entity["type"] == "folder" ? 1 : 0 }
        return left.filter(goes).sorted { depth($0) < depth($1) }.map { .init(kind: $0.kind, id: $0.id, mac: nil, recordName: nil) }
    }

    static func preview(_ entities: [SyncEntity], _ ledger: SyncLedger) -> Preview {
        var copy = ledger
        var preview = Preview()
        func isTab(_ record: SyncRecord) -> Bool { record.kind == .item && record.isAlive && record.payload["type"] == "tab" }
        preview.tabsInCloud = ledger.records.values.count(where: isTab)
        preview.tabsHere = entities.count { $0.kind == .item && $0["type"] == "tab" }
        let spaces = ledger.records.values.filter { $0.kind == .space && $0.isAlive }
        preview.spacesInCloud = spaces.sorted { ($0.payload["order"] ?? "", $0.name) < ($1.payload["order"] ?? "", $1.name) }.compactMap { $0.payload["name"] }
        _ = match(entities, in: &copy, way: .keepBoth)
        preview.tabsOnBoth = copy.records.values.count { isTab($0) && $0.isHere }
        preview.spacesOnlyHere = entities.filter { $0.kind == .space && !$0.isShipped && copy.record(.space, id: $0.id)?.isHere != true }.compactMap { $0["name"] }
        return preview
    }
}
