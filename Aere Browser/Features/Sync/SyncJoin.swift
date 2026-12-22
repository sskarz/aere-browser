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

    /// Matches this Mac's things with `ledger`, which holds what is in iCloud. Answers what has to go from this Mac.
    static func match(_ entities: [SyncEntity], in ledger: inout SyncLedger, way: Way) -> [SyncPlan.Removal] {
        var free = Dictionary(grouping: ledger.records.values.filter { $0.kind != nil && $0.isAlive && !$0.isHere }.sorted { $0.name < $1.name }, by: { $0.kind! })
        var left: [SyncEntity] = []

        func take(_ entity: SyncEntity, _ isSame: (SyncRecord) -> Bool) -> Bool {
            guard let index = free[entity.kind]?.firstIndex(where: isSame), let record = free[entity.kind]?.remove(at: index) else { return false }
            ledger.match(entity, with: record.name)
            return true
        }
        func shared(_ kind: SyncKind, _ localID: String?) -> String? {
            guard let localID, let record = ledger.record(kind, id: localID), record.isHere else { return nil }
            return record.syncID
        }
        func text(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func address(_ value: String?) -> String? { value.flatMap(URL.init(string:)).map(Workspace.importKey) }

        // The same id: this Mac was here before, or it is a setting.
        for entity in entities {
            if take(entity, { $0.syncID == entity.id }) { continue }
            if let record = ledger.records[entity.kind.recordName(entity.id)], record.payload.isDeleted, entity.kind.part == .choices {
                // Removed on another Mac.
                ledger.match(entity, with: record.name)
                continue
            }
            left.append(entity)
        }
        func each(_ kind: SyncKind, _ isSame: (SyncEntity, SyncRecord) -> Bool) {
            left.removeAll { entity in entity.kind == kind && take(entity) { isSame(entity, $0) } }
        }
        each(.profile) { text($0["name"]) == text($1.payload["name"]) }
        // One person with one profile on each Mac, whatever they called it.
        if entities.filter({ $0.kind == .profile }).count == 1, ledger.records.values.filter({ $0.kind == .profile && $0.isAlive }).count == 1 {
            each(.profile) { _, _ in true }
        }
        each(.space) { text($0["name"]) == text($1.payload["name"]) && shared(.profile, $0["profile"]) == $1.payload["profile"] }
        func isSamePlace(_ entity: SyncEntity, _ record: SyncRecord) -> Bool {
            guard entity["type"] == record.payload["type"], entity["section"] == record.payload["section"] else { return false }
            if entity["section"] == "favorite" { return shared(.profile, entity["profile"]).map { $0 == record.payload["profile"] } ?? false }
            return shared(.space, entity["space"]).map { $0 == record.payload["space"] } ?? false
        }
        func isSameFolder(_ entity: SyncEntity, _ record: SyncRecord) -> Bool {
            entity["parent"] == nil ? record.payload["parent"] == nil : shared(.item, entity["parent"]).map { $0 == record.payload["parent"] } ?? false
        }
        // (A folder comes before what is in it, so its match is known.)
        each(.item) { $0["type"] == "folder" && isSamePlace($0, $1) && isSameFolder($0, $1) && text($0["title"]) == text($1.payload["title"]) }
        let cloudAddresses = (free[.item] ?? []).reduce(into: [String: String]()) { $0[$1.name] = address($1.payload["url"]) }
        for sameFolder in [true, false] {
            each(.item) { entity, record in
                guard entity["type"] == "tab", let there = cloudAddresses[record.name], there == address(entity["url"]) else { return false }
                return isSamePlace(entity, record) && (!sameFolder || isSameFolder(entity, record))
            }
        }
        each(.keyword) { text($0["keyword"]) == text($1.payload["keyword"]) }
        each(.route) { entity, record in
            entity["match"] == record.payload["match"] && entity["pattern"] == record.payload["pattern"] && shared(.space, entity["space"]) == record.payload["space"]
        }

        let cloudHas = Set(ledger.records.values.lazy.filter(\.isAlive).compactMap(\.kind))
        /// Spaces that stay because their profile is only on this Mac.
        let ownSpaces = Set(left.lazy.filter { $0.kind == .space && shared(.profile, $0["profile"]) == nil }.map(\.id))
        func goes(_ entity: SyncEntity) -> Bool {
            switch (entity.kind, way) {
            case (.profile, _), (.choice, _), (.mac, _): false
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
