//
//  SyncLedger.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md) What this Mac and iCloud last agreed on. It finds out what the person changed by
//  comparing (nothing that changes a tab or a setting has to tell sync about it, and changes made while offline or before a
//  crash are found the same way), merges what comes in, and says what has to change on this Mac. A plain value without I/O:
//  the tests run whole Macs through it.
//
//  A round is always: `observe` (what changed here) → `merge` (what came in) → `settle` → `plan` → the plan is carried out →
//  `didApply` (how things are here now).
//

import Foundation

/// One thing on this Mac as sync sees it, with this Mac's own ids.
nonisolated struct SyncEntity: Equatable, Sendable {
    var kind: SyncKind
    var id: String
    /// A field that is missing isn't known at the moment (an icon still being read), so it says nothing.
    var fields: [String: String?]
    /// The list it has a place in; the entities of a list come in its order. Nil: it has no place.
    var list: String?
    /// Came with Aere and nobody touched it: not worth keeping when iCloud has things already.
    var isShipped = false
    /// It is here, but what it says can't be told (a note that is too long): nothing is said about it.
    var isSilent = false

    subscript(field: String) -> String? { fields[field] ?? nil }
}

nonisolated struct SyncRecord: Equatable, Sendable {
    /// A field as it is on this Mac: the version it comes from, and this Mac's value (its own ids, a cleaned name).
    nonisolated struct Applied: Codable, Equatable, Sendable {
        var stamp: SyncStamp
        var value: String?
    }

    let name: String
    /// Its id on this Mac. The same as in the name, except for what was matched when this Mac joined.
    var localID: String
    var payload: SyncPayload
    var applied: [String: Applied] = [:]
    /// It exists on this Mac.
    var isHere = false
    /// CloudKit's own fields of the record (its change tag).
    var server: Data?
    var needsUpload = false

    init(name: String, localID: String, payload: SyncPayload) {
        self.name = name
        self.localID = localID
        self.payload = payload
    }

    /// Nil: made by a newer Aere.
    var kind: SyncKind? { SyncKind.parse(name)?.kind }
    var syncID: String { SyncKind.parse(name)?.id ?? name }
    var isAlive: Bool { !payload.isDeleted && !payload.needsNewerAere }
}

/// What has to change on this Mac.
nonisolated struct SyncPlan: Equatable, Sendable {
    nonisolated struct Removal: Equatable, Sendable {
        var kind: SyncKind
        var id: String
        /// Which Mac deleted it (nil: this one takes iCloud's things instead of its own).
        var mac: String?
        var recordName: String?
    }
    /// Made or changed, with every field; a folder comes before what is in it.
    var puts: [SyncEntity] = []
    /// What is in a folder or a Space comes before it.
    var removals: [Removal] = []
    /// The order of each list something was made, changed or moved in.
    var lists: [String: [String]] = [:]

    var isEmpty: Bool { puts.isEmpty && removals.isEmpty && lists.isEmpty }
}

nonisolated struct SyncLedger: Sendable {
    private(set) var records: [String: SyncRecord] = [:]
    /// Record names by this Mac's ids.
    private var names: [SyncKind: [String: String]] = [:]
    /// Records to write to the database.
    private(set) var unsaved: Set<String> = []
    /// Records to take out of the database.
    private(set) var dropped: Set<String> = []
    /// Goes up with every change of a record.
    private(set) var revision = 0
    /// The other version of a note that was changed on two devices at once. It is kept as a note of its own.
    private(set) var spared: [ShelfNote] = []
    var clock: SyncClock
    /// What couldn't be read on this device at the moment: nothing is said about it, and nothing of it changed.
    var unread: Set<SyncKind> = []

    init(mac: String, records: [SyncRecord] = []) {
        clock = SyncClock(mac: mac)
        for var record in records {
            // An older Aere kept what it didn't know under its whole name.
            if record.localID == record.name, record.kind != nil { record.localID = record.syncID }
            put(record, saving: false)
        }
    }

    // MARK: Records

    private mutating func put(_ record: SyncRecord, saving: Bool = true) {
        if saving, records[record.name] == record { return }
        if let kind = record.kind {
            if let old = records[record.name], old.localID != record.localID, names[kind]?[old.localID] == record.name { names[kind]?[old.localID] = nil }
            names[kind, default: [:]][record.localID] = record.name
        }
        records[record.name] = record
        dropped.remove(record.name)
        if saving {
            unsaved.insert(record.name)
            revision += 1
        }
    }

    /// Takes this Mac's id from another record that has it: a Mac whose files were copied from this one sends things under ids
    /// that were matched with something else here.
    private mutating func free(_ kind: SyncKind, _ localID: String, for name: String) {
        guard let holder = names[kind]?[localID], holder != name, var record = records[holder] else { return }
        record.localID = UUID().uuidString
        put(record)
    }

    mutating func takeUnsaved() -> [SyncRecord] {
        defer { unsaved = [] }
        return unsaved.sorted().compactMap { records[$0] }
    }

    mutating func takeDropped() -> Set<String> {
        defer { dropped = [] }
        return dropped
    }

    private mutating func drop(_ record: SyncRecord) {
        if let kind = record.kind, names[kind]?[record.localID] == record.name { names[kind]?[record.localID] = nil }
        records[record.name] = nil
        unsaved.remove(record.name)
        dropped.insert(record.name)
        revision += 1
    }

    func record(_ kind: SyncKind, id: String) -> SyncRecord? { names[kind]?[id].flatMap { records[$0] } }

    private func syncID(_ kind: SyncKind, _ localID: String) -> String { record(kind, id: localID)?.syncID ?? localID }
    private func localID(_ kind: SyncKind, _ syncID: String) -> String { records[kind.recordName(syncID)]?.localID ?? syncID }
    /// A Space's id in iCloud, and on this device: what isn't a record of its own can name one too (`SyncOpenTabs`).
    func syncID(ofSpace id: String) -> String { syncID(.space, id) }
    func localID(ofSpace id: String) -> String { localID(.space, id) }

    /// What still has to go out. What holds others goes first when it is new and last when it is deleted, so another Mac never
    /// sees a tab without its Space, or a deleted Space whose tabs seem to be wanted.
    var waiting: [String] {
        func rank(_ record: SyncRecord) -> Int {
            if record.name == SyncTurn.name { return -1 }
            let depth: Int
            switch record.kind {
            case .profile: depth = 0
            case .space: depth = 1
            case .item: depth = record.payload["type"] == "folder" ? 2 : 3
            default: depth = 4
            }
            return record.payload.isDeleted ? 10 - depth : depth
        }
        return records.values.filter { $0.needsUpload && !$0.payload.needsNewerAere }
            .map { (rank($0), $0.name) }.sorted { $0 < $1 }.map(\.1)
    }

    private func syncs(_ kind: SyncKind, _ parts: Set<SyncPart>) -> Bool { kind.part.map(parts.contains) == true && !unread.contains(kind) }

    // MARK: What changed here

    /// Compares `entities` (everything of `parts` on this Mac) with what was agreed on, and notes the differences as changes
    /// the person made. Returns whether there were any.
    @discardableResult
    mutating func observe(_ entities: [SyncEntity], parts: Set<SyncPart>, now: Date) -> Bool {
        let before = revision
        let profilesInUse = Set(entities.lazy.filter { $0.kind == .space }.compactMap { $0["profile"] })
        var seen = Set<String>()
        var listed: [SyncEntity] = []
        var twins: [SyncKind: [String: String]]?
        func freeTwins() -> [SyncKind: [String: String]] {
            if twins == nil { twins = self.freeTwins() }
            return twins!
        }
        // Records first, so that what names another finds it.
        for entity in entities where syncs(entity.kind, parts) {
            if var record = record(entity.kind, id: entity.id) {
                seen.insert(record.name)
                if !record.isHere {
                    if record.payload.isDeleted {
                        // A profile deleted on another Mac stays here with its sign-ins until it is used again (`plan`).
                        if entity.kind == .profile, !profilesInUse.contains(entity.id) { continue }
                        record.payload.set(SyncPayload.backField, "1", clock.stamp(after: record.payload, now: now))
                        // (#2412) Pinned again after iCloud forgot what it was called and where it goes (`forgetOldWords`): it
                        // says so again. This Mac's values are as they were, so comparing alone wouldn't find that.
                        for field in SyncPayload.words where record.payload.fields[field] != nil && record.payload[field] == nil {
                            guard let value = entity[field] else { continue }
                            let stamp = clock.stamp(after: record.payload, now: now)
                            record.payload.set(field, value, stamp)
                            record.applied[field] = .init(stamp: stamp, value: value)
                        }
                        // (Reading List, highlights, notes) As it is here is how it comes back.
                        if SyncShelf.kinds.contains(entity.kind) {
                            for (field, shared) in record.payload.fields where record.applied[field] == nil {
                                record.applied[field] = .init(stamp: shared.stamp, value: shared.value.map { value in entity.kind.references[field].map { localID($0, value) } ?? value })
                            }
                        }
                        record.needsUpload = true
                    }
                    record.isHere = true
                    put(record)
                }
            } else {
                if entity.isSilent { continue }
                if adoptTwin(of: entity, freeTwins()), let twin = record(entity.kind, id: entity.id) {
                    seen.insert(twin.name)
                    listed.append(entity)
                    continue
                }
                var record = SyncRecord(name: entity.kind.recordName(entity.id), localID: entity.id, payload: SyncPayload())
                if records[record.name] != nil {
                    // Its id is another thing's name in iCloud (that one was matched with something else here).
                    record = SyncRecord(name: entity.kind.recordName(UUID().uuidString), localID: entity.id, payload: SyncPayload())
                }
                record.isHere = true
                record.needsUpload = true
                put(record)
                seen.insert(record.name)
            }
            listed.append(entity)
        }
        for entity in listed { observeFields(of: entity, now: now) }
        observeOrder(listed, now: now)
        for record in records.values where record.isHere && !seen.contains(record.name) {
            guard let kind = record.kind, syncs(kind, parts) else { continue }
            var record = record
            if record.isAlive {
                record.payload.delete(clock.stamp(after: record.payload, now: now))
                record.needsUpload = true
            }
            record.isHere = false
            put(record)
        }
        return revision != before
    }

    private mutating func observeFields(of entity: SyncEntity, now: Date) {
        guard var record = record(entity.kind, id: entity.id), !record.payload.needsNewerAere else { return }
        if entity.kind == .note, !entity.isSilent { observeText(of: entity, &record, now: now) }
        for (field, value) in entity.fields where entity.kind != .note || !SyncShelf.isOfText(field) {
            if let applied = record.applied[field] {
                guard applied.value != value else { continue }
            } else if let shared = record.payload.fields[field], shared.value != nil || value == nil || !entity.kind.given.contains(field) {
                // iCloud has one that never got here: it comes with the next plan.
                record.applied[field] = .init(stamp: .zero, value: value)
                continue
            }
            let stamp = clock.stamp(after: record.payload, now: now)
            // (One that is too long would make the whole record unreadable for every device, this one too.)
            let shared = value.map { value in entity.kind.references[field].map { syncID($0, value) } ?? SharedSpaceText.cut(value, bytes: SyncPayload.maxValueLength) }
            record.payload.set(field, shared, stamp)
            record.applied[field] = .init(stamp: stamp, value: value)
            record.needsUpload = true
        }
        put(record)
    }

    /// A note's text: when any part of it changed, all of it is written, with one stamp. Two versions are never mixed.
    private mutating func observeText(of entity: SyncEntity, _ record: inout SyncRecord, now: Date) {
        let parts = entity.fields.filter { SyncShelf.isOfText($0.key) }
        if record.applied[SyncShelf.countField] == nil, record.payload[SyncShelf.countField] != nil {
            // iCloud's never got here: it comes with the next plan. What this one said, if that is something else, stays as a note of its own.
            if let own = ShelfNote(entity), SyncShelf.body({ record.payload[$0] }).map({ SyncShelf.isSame($0, own.body) }) == false {
                spared.append(ShelfNote(profile: own.profile, body: own.body, made: own.made, changed: own.changed))
            }
            for (field, value) in parts { record.applied[field] = .init(stamp: .zero, value: value) }
            return
        }
        guard parts.contains(where: { $0.key != "changed" && record.applied[$0.key]?.value != $0.value }) else { return }
        let theirs = record.payload, isTheirsHere = record.applied[SyncShelf.countField]?.stamp == theirs.fields[SyncShelf.countField]?.stamp
        let stamp = clock.stamp(after: record.payload, now: now)
        for field in SyncShelf.partFields where parts[field] == nil && record.payload[field] != nil { record.payload.set(field, nil, stamp) }
        for (field, value) in parts {
            record.payload.set(field, value, stamp)
            record.applied[field] = .init(stamp: stamp, value: value)
        }
        // Another device's text had come in and wasn't shown here yet when this one was written: it isn't lost.
        if !isTheirsHere, theirs.fields[SyncShelf.countField]?.stamp.mac != clock.mac { spare(theirs, unless: record.payload) }
        record.needsUpload = true
    }

    // MARK: The same thing twice

    private func twinKey(_ record: SyncRecord) -> String? { record.kind.flatMap { SyncShelf.twinKey($0, profile: record.payload["profile"]) { record.payload[$0] } } }

    /// Pages and highlights iCloud has and this device doesn't, by what they are.
    private func freeTwins() -> [SyncKind: [String: String]] {
        var twins: [SyncKind: [String: String]] = [:]
        for record in records.values where (record.kind == .page || record.kind == .mark) && record.isAlive && !record.isHere {
            if let kind = record.kind, let key = twinKey(record) { twins[kind, default: [:]][key] = min(twins[kind]?[key] ?? record.name, record.name) }
        }
        return twins
    }

    /// The same page or words, added on another device before this one said that it has them too: they are one. iCloud's version wins.
    private mutating func adoptTwin(of entity: SyncEntity, _ twins: [SyncKind: [String: String]]) -> Bool {
        guard let mine = twins[entity.kind], let key = SyncShelf.twinKey(entity.kind, profile: entity["profile"].map({ syncID(.profile, $0) }), { entity[$0] }),
              let name = mine[key], records[name]?.isHere == false else { return false }
        match(entity, with: name)
        return true
    }

    /// (`SyncJoin`) Answers whether iCloud has it.
    mutating func adoptTwins(of entities: [SyncEntity]) -> Set<String> {
        let twins = freeTwins()
        return twins.isEmpty ? [] : Set(entities.filter { adoptTwin(of: $0, twins) }.map(\.id))
    }

    /// Two devices added the same page or marked the same words while neither knew of the other. One stays, the same one everywhere.
    private mutating func joinTwins(now: Date) {
        var found: [String: [SyncRecord]] = [:]
        for record in records.values where (record.kind == .page || record.kind == .mark) && record.isAlive {
            if let key = twinKey(record) { found["\(record.kind!.rawValue)\n\(key)", default: []].append(record) }
        }
        for twins in found.values where twins.count > 1 {
            let sorted = twins.sorted { $0.name < $1.name }
            var stays = sorted[0]
            for var goes in sorted.dropFirst() {
                keepRemark(goes.payload["note"], in: &stays, now: now)
                goes.payload.delete(clock.stamp(after: goes.payload, now: now))
                goes.needsUpload = true
                if goes.isHere, !stays.isHere { takePlace(of: goes, &stays) } else { put(goes) }
            }
            put(stays)
        }
        // Another device joined them already: the one that is deleted there stands here, and with it what only this device has (a saved copy).
        let free = freeTwins()
        for goes in records.values.sorted(by: { $0.name < $1.name }) where (goes.kind == .page || goes.kind == .mark) && goes.payload.isDeleted && goes.isHere && !goes.payload.needsNewerAere {
            guard let kind = goes.kind, let key = twinKey(goes), let name = free[kind]?[key], var stays = records[name], !stays.isHere else { continue }
            takePlace(of: goes, &stays)
            put(stays)
        }
    }

    /// What stands here already is the one that stays.
    private mutating func takePlace(of old: SyncRecord, _ stays: inout SyncRecord) {
        var goes = old
        (goes.localID, goes.isHere) = (UUID().uuidString, false)
        put(goes)
        (stays.localID, stays.isHere) = (old.localID, true)
        stays.applied = old.applied.mapValues { .init(stamp: .zero, value: $0.value) }
    }

    /// Two remarks on the same words: neither is lost.
    private mutating func keepRemark(_ own: String?, in record: inout SyncRecord, now: Date) {
        guard record.kind == .mark, !record.payload.needsNewerAere, let own, !own.isEmpty else { return }
        let old = record.payload["note"] ?? "", both = SyncShelf.together(old, own)
        guard both != old else { return }
        record.payload.set("note", both, clock.stamp(after: record.payload, now: now))
        record.needsUpload = true
    }

    // MARK: Two versions of a note

    /// The version of the text iCloud is known to have.
    private static let seenField = "seen"

    /// Both sides changed the text since they last agreed: the later one counts, and the other isn't lost.
    private mutating func spareText(_ record: inout SyncRecord, _ incoming: SyncPayload) {
        guard record.kind == .note, let theirs = incoming.fields[SyncShelf.countField]?.stamp else { return }
        let seen = record.applied[Self.seenField]?.stamp, mine = record.payload.fields[SyncShelf.countField]?.stamp
        record.applied[Self.seenField] = .init(stamp: theirs, value: nil)
        if record.payload.merged(with: incoming).isDeleted {
            // Who deletes a note takes the text they saw. What this device wrote and never sent isn't that one, and neither is what another one had
            // sent before this device's deleting got there.
            if let mine, let seen, record.isHere, mine != seen, mine != theirs { spare(record.payload, unless: SyncPayload()) }
            if !incoming.isDeleted, record.payload.isDeleted, theirs != seen, theirs.mac != clock.mac { spare(incoming, unless: SyncPayload()) }
            return
        }
        // (This device's own, on its way when the connection was lost: it isn't another version.)
        guard theirs.mac != clock.mac else { return }
        guard let mine, let seen, mine != seen, theirs != seen, mine != theirs, record.isHere, !incoming.isDeleted else { return }
        spare(mine < theirs ? record.payload : incoming, unless: mine < theirs ? incoming : record.payload)
    }

    private mutating func spare(_ old: SyncPayload, unless new: SyncPayload) {
        guard let text = SyncShelf.body({ old[$0] }), SyncShelf.body({ new[$0] }).map({ SyncShelf.isSame(text, $0) }) != true, let profile = (new["profile"] ?? old["profile"]).flatMap({ UUID(uuidString: localID(.profile, $0)) }) else { return }
        spared.append(ShelfNote(profile: profile, body: text, made: SyncShelf.date(old["made"]) ?? .distantPast, changed: SyncShelf.date(old["changed"]) ?? .distantPast))
    }

    mutating func takeSpared() -> [ShelfNote] {
        defer { spared = [] }
        return spared
    }

    private mutating func observeOrder(_ entities: [SyncEntity], now: Date) {
        for (_, list) in Dictionary(grouping: entities.filter { $0.list != nil }, by: { $0.list! }) {
            let mine = list.compactMap { record($0.kind, id: $0.id) }.filter { !$0.payload.needsNewerAere }
            let places = mine.map { $0.applied[SyncPayload.orderField]?.value }
            let agreed = zip(places, mine.map(\.name)).compactMap { place, name in place.map { ($0, name) } }
            if agreed.count == mine.count, zip(agreed, agreed.dropFirst()).allSatisfy({ $0 < $1 }) { continue }
            for (index, place) in SyncOrder.changes(places) {
                var record = mine[index]
                // One that has a place in iCloud already, but hasn't been put there on this Mac: that place counts.
                if places[index] == nil, record.payload[SyncPayload.orderField] != nil { continue }
                let stamp = clock.stamp(after: record.payload, now: now)
                record.payload.set(SyncPayload.orderField, place, stamp)
                record.applied[SyncPayload.orderField] = .init(stamp: stamp, value: place)
                record.needsUpload = true
                put(record)
            }
        }
    }

    // MARK: What came in

    /// A record as iCloud has it now. Returns false when it isn't one of Aere's.
    @discardableResult
    mutating func merge(name: String, payload: SyncPayload?, server: Data?) -> Bool {
        guard name.utf8.count <= 200 else { return false }
        if let (kind, id) = SyncKind.parse(name) {
            switch kind {
            case .profile, .space, .item, .page, .mark, .note, .keyword, .route: guard UUID(uuidString: id)?.uuidString == id else { return false }
            case .choice, .shortcut, .mac: break
            }
        }
        guard let payload else {
            // Something in it can't be read. It stays as it is in iCloud, and this Mac's own copy goes there again.
            if var record = records[name] {
                record.server = server
                record.needsUpload = !record.payload.needsNewerAere
                put(record)
            }
            return false
        }
        var record: SyncRecord
        if let known = records[name] {
            record = known
        } else {
            let own = SyncKind.parse(name)
            let isTaken = own.map { names[$0.kind]?[$0.id] != nil } ?? false
            record = SyncRecord(name: name, localID: isTaken ? UUID().uuidString : own?.id ?? name, payload: SyncPayload(version: payload.version))
        }
        spareText(&record, payload)
        record.payload = record.payload.merged(with: payload)
        record.server = server
        // What was changed here and iCloud doesn't have goes out again.
        record.needsUpload = record.payload != payload && !record.payload.needsNewerAere
        put(record)
        return true
    }

    /// iCloud saved what this Mac sent.
    mutating func didSave(name: String, sent: SyncPayload, server: Data?) {
        guard var record = records[name] else { return }
        record.server = server
        if record.payload == sent { record.needsUpload = false }
        if record.kind == .note, let text = sent.fields[SyncShelf.countField] { record.applied[Self.seenField] = .init(stamp: text.stamp, value: nil) }
        put(record)
    }

    /// iCloud has no such record any more (or never had): it is sent as a new one.
    mutating func forgetServer(name: String) {
        guard var record = records[name], record.server != nil || !record.needsUpload else { return }
        // That it was another Mac's turn is only for that Mac to say.
        if name == SyncTurn.name, record.payload[SyncTurn.mac] != clock.mac { return drop(record) }
        record.server = nil
        record.needsUpload = true
        put(record)
    }

    /// The copy in iCloud is gone, and everything here goes there again.
    mutating func forgetAllServers() { for name in records.keys { forgetServer(name: name) } }

    // MARK: Not sent yet

    /// iCloud never had it: when it has one of this name by now, that one counts (`SyncJoin`: iCloud's version wins).
    mutating func dropIfUnsent(_ name: String) {
        if let record = records[name], record.server == nil, record.kind != .mac { drop(record) }
    }

    /// Lets go of everything iCloud never had, so that it can be matched with what other Macs sent meanwhile. Answers this
    /// Mac's ids of what went, by name.
    mutating func dropUnsent() -> [String: String] {
        var gone: [String: String] = [:]
        for record in records.values where record.server == nil && record.kind != nil && record.kind != .mac {
            gone[record.name] = record.localID
            drop(record)
        }
        return gone
    }

    /// A thing iCloud has may name one that was let go of (a tab moved into a new Space). It names what that was matched with.
    mutating func renameReferences(to gone: [String: String], now: Date) {
        for var record in records.values where record.isHere && record.server != nil && !record.payload.needsNewerAere {
            for (field, target) in record.kind?.references ?? [:] {
                guard let old = record.payload[field], let localID = gone[target.recordName(old)] else { continue }
                let new = syncID(target, localID)
                guard new != old else { continue }
                record.payload.set(field, new, clock.stamp(after: record.payload, now: now))
                record.needsUpload = true
            }
            put(record)
        }
    }

    /// Whose turn it is, as iCloud says: what this Mac wanted to write there is void (`SyncTurn`).
    mutating func takeTurn(_ payload: SyncPayload, server: Data?) {
        var record = SyncRecord(name: SyncTurn.name, localID: SyncTurn.name, payload: payload)
        record.server = server
        put(record)
    }

    mutating func dropTurn() { if let record = records[SyncTurn.name] { drop(record) } }

    // MARK: Agreeing

    /// Decides what every Mac has to decide the same way once both sides' changes are in: a Space someone still put a tab in
    /// isn't deleted, and two Spaces with one name get two.
    mutating func settle(now: Date) {
        // Only what an item really is in counts (`wanted`): a tab that was moved into a folder may still name the Space it was in.
        while true {
            let named = records.values.filter { $0.isAlive && $0.kind == .item && $0.payload["section"] != "favorite" }.compactMap { $0.payload["parent"] }
            var isAnyBack = false
            for id in Set(named) {
                guard let folder = records[SyncKind.item.recordName(id)], folder.payload["type"] == "folder", folder.payload["section"] != "favorite" else { continue }
                if revive(folder.name, now: now) { isAnyBack = true }
            }
            if !isAnyBack { break }
        }
        joinTwins(now: now)
        let folders = aliveFolders
        var spaces = Set<String>(), profiles = Set<String>()
        for record in records.values where record.isAlive && record.kind.map({ SyncShelf.kinds.contains($0) && !unread.contains($0) }) == true {
            if let profile = record.payload["profile"] { profiles.insert(profile) }
        }
        for record in records.values where record.isAlive && record.kind == .item {
            if record.payload["section"] == "favorite" {
                if let profile = record.payload["profile"] { profiles.insert(profile) }
            } else if let space = (holders(record, folders).last ?? record).payload["space"] {
                spaces.insert(space)
            }
        }
        for id in spaces { revive(SyncKind.space.recordName(id), now: now) }
        for record in records.values where record.isAlive && record.kind == .space {
            if let profile = record.payload["profile"] { profiles.insert(profile) }
        }
        for id in profiles { revive(SyncKind.profile.recordName(id), now: now) }
        forgetOldWords(now: now)
        for kind in [SyncKind.profile, .space] {
            let alive = records.values.filter { $0.kind == kind && $0.isAlive }.sorted { $0.name < $1.name }
            var taken = Set(alive.compactMap { $0.payload["name"]?.lowercased() })
            var kept = Set<String>()
            for var record in alive {
                guard let name = record.payload["name"], !kept.insert(name.lowercased()).inserted else { continue }
                var number = 2
                while taken.contains("\(name) \(number)".lowercased()) { number += 1 }
                let new = "\(name) \(number)"
                taken.insert(new.lowercased())
                kept.insert(new.lowercased())
                record.payload.set("name", new, clock.stamp(after: record.payload, now: now))
                record.needsUpload = true
                put(record)
            }
        }
    }

    /// Whether it was deleted and is back.
    @discardableResult
    private mutating func revive(_ name: String, now: Date) -> Bool {
        guard var record = records[name], record.payload.isDeleted, !record.payload.needsNewerAere else { return false }
        record.payload.set(SyncPayload.backField, "1", clock.stamp(after: record.payload, now: now))
        guard !record.payload.isDeleted else { return false }
        record.needsUpload = true
        put(record)
        return true
    }

    /// As long as the Library keeps deleted tabs, Put It Back and a Mac that was away can want them again. Then their addresses
    /// and names go from iCloud. (A profile stays on the Macs that have it.)
    static let keepsDeletedFor: TimeInterval = 30 * 86_400

    private mutating func forgetOldWords(now: Date) {
        let limit = Int64((now.timeIntervalSince1970 - Self.keepsDeletedFor) * 1000)
        for var record in records.values where record.payload.isDeleted && !record.isHere && !record.payload.needsNewerAere && record.kind != .profile {
            guard let gone = record.payload.gone, gone.at.ms < limit, record.payload.hasWords else { continue }
            record.payload.forgetWords(clock.stamp(after: record.payload, now: now))
            record.needsUpload = true
            put(record)
        }
    }

    private var aliveFolders: Set<String> {
        Set(records.values.lazy.filter { $0.isAlive && $0.kind == .item && $0.payload["type"] == "folder" }.map(\.name))
    }

    /// The folders around an item, from the nearest. Two Macs can have put two folders into each other: the chain ends
    /// where it would start over, at the same folder on every Mac.
    private func holders(_ record: SyncRecord, _ folders: Set<String>) -> [SyncRecord] {
        var chain: [SyncRecord] = []
        var names: [String] = [record.name]
        var current = record
        while let parent = current.payload["parent"].map(SyncKind.item.recordName), folders.contains(parent), let next = records[parent],
              next.payload["section"] != "favorite" {
            if let start = names.firstIndex(of: parent) {
                // A ring: its first folder by name is the one at the top.
                let ring = Array(names[start...])
                let top = ring.min()!
                guard let cut = names.firstIndex(of: top) else { break }
                return Array(chain.prefix(cut))
            }
            chain.append(next)
            names.append(parent)
            current = next
        }
        return chain
    }

    /// How things should be on this Mac, with this Mac's ids. Leaves out what can't be shown yet (a tab whose Space hasn't
    /// arrived).
    private func wanted(_ parts: Set<SyncPart>) -> [SyncEntity] {
        let alive = records.values.filter { $0.isAlive && ($0.kind.map { syncs($0, parts) } ?? false) }
        let folders = aliveFolders
        var result: [(entity: SyncEntity, depth: Int, place: String, name: String)] = []
        for record in alive {
            guard let kind = record.kind else { continue }
            var fields: [String: String?] = record.payload.fields.mapValues(\.value)
            fields[SyncPayload.orderField] = nil
            fields[SyncPayload.backField] = nil
            var list: String?
            var depth = 0
            switch kind {
            case .profile, .space, .keyword, .route:
                if kind == .space, !isAlive(.profile, fields["profile"] ?? nil) { continue }
                list = kind.rawValue
            case .item:
                if record.payload["section"] == "favorite" {
                    guard record.payload["type"] == "tab", let profile = record.payload["profile"], isAlive(.profile, profile) else { continue }
                    fields["space"] = .some(nil)
                    fields["parent"] = .some(nil)
                    list = "favorite|\(localID(.profile, profile))"
                } else {
                    let around = holders(record, folders)
                    // What is in a folder is in the folder's Space, wherever another Mac put the folder.
                    guard let space = (around.last ?? record).payload["space"], isAlive(.space, space) else { continue }
                    fields["space"] = space
                    fields["parent"] = .some(around.first?.syncID)
                    fields["profile"] = .some(nil)
                    depth = around.count
                    list = "pinned|\(localID(.space, space))|\(around.first?.localID ?? "")"
                }
            case .page, .mark, .note: guard isAlive(.profile, record.payload["profile"]) else { continue }
            case .choice, .shortcut: break
            case .mac: continue
            }
            for (field, target) in kind.references {
                if let id = fields[field] ?? nil { fields[field] = localID(target, id) }
            }
            result.append((SyncEntity(kind: kind, id: record.localID, fields: fields, list: list), depth,
                           record.payload[SyncPayload.orderField] ?? "", record.name))
        }
        let ranks = Dictionary(uniqueKeysWithValues: SyncKind.allCases.enumerated().map { ($1, $0) })
        return result.sorted { a, b in
            (ranks[a.entity.kind]!, a.depth, a.place, a.name) < (ranks[b.entity.kind]!, b.depth, b.place, b.name)
        }.map(\.entity)
    }

    private func isAlive(_ kind: SyncKind, _ syncID: String?) -> Bool { syncID.flatMap { records[kind.recordName($0)] }?.isAlive ?? false }

    /// What has to change on this Mac so that it is how both sides agreed.
    func plan(_ parts: Set<SyncPart>) -> SyncPlan {
        var plan = SyncPlan()
        let wanted = wanted(parts)
        for entity in wanted {
            guard let record = record(entity.kind, id: entity.id) else { continue }
            let references = entity.kind.references
            let differs = !record.isHere || record.payload.fields.contains { field, value in
                guard entity.kind.fields.contains(field) else { return false }
                guard let applied = record.applied[field] else { return true }
                // What it names may have arrived since, and a name another Space here had may be free now.
                let isSettledHere = references[field] == nil && !(field == "name" && (entity.kind == .space || entity.kind == .profile))
                return applied.stamp != value.stamp || (!isSettledHere && applied.value != entity[field])
            }
            if differs { plan.puts.append(entity) }
            let place = record.payload.fields[SyncPayload.orderField]
            if let list = entity.list, differs || record.applied[SyncPayload.orderField]?.stamp != place?.stamp { plan.lists[list] = [] }
        }
        for entity in wanted { if let list = entity.list, plan.lists[list] != nil { plan.lists[list]!.append(entity.id) } }

        let gone = records.values.filter { record in
            record.isHere && record.payload.isDeleted && !record.payload.needsNewerAere && (record.kind.map { syncs($0, parts) } ?? false)
        }
        func depth(_ record: SyncRecord) -> Int {
            switch record.kind {
            case .item: record.payload["type"] == "folder" ? 1 : 0
            case .space: 2
            case .profile: 3
            default: 0
            }
        }
        plan.removals = gone.sorted { (depth($0), $0.name) < (depth($1), $1.name) }.map {
            .init(kind: $0.kind!, id: $0.localID, mac: $0.payload.gone?.at.mac, recordName: $0.name)
        }
        return plan
    }

    /// The plan was carried out, and `entities` is how things are now. What couldn't be done (a name another Space here has, an
    /// address Aere won't open) is remembered as it turned out, so it isn't taken for something the person changed.
    mutating func didApply(_ entities: [SyncEntity], parts: Set<SyncPart>) {
        let here = Dictionary(entities.map { ($0.kind.recordName($0.id), $0) }, uniquingKeysWith: { a, _ in a })
        for var record in records.values {
            guard let kind = record.kind, syncs(kind, parts), !record.payload.needsNewerAere else { continue }
            guard let entity = here[kind.recordName(record.localID)] else {
                record.isHere = false
                put(record)
                continue
            }
            if record.payload.isDeleted {
                // It couldn't be deleted yet (the last Space): next time. A profile stays for good.
                // A note, page or highlight that wasn't known to be here (this device joins) is wanted: the next `observe` says so.
                record.isHere = kind != .profile && (record.isHere || !SyncShelf.kinds.contains(kind))
            } else {
                record.isHere = true
                for (field, value) in entity.fields {
                    guard let shared = record.payload.fields[field] else { continue }
                    record.applied[field] = .init(stamp: shared.stamp, value: value)
                }
                if let place = record.payload.fields[SyncPayload.orderField] {
                    record.applied[SyncPayload.orderField] = .init(stamp: place.stamp, value: place.value)
                }
            }
            put(record)
        }
    }

    /// What came in couldn't be written down (the disk is full). `entity`: how it still is here, nil when it isn't. That is nothing the person did, and
    /// the next plan tries again.
    mutating func notWritten(_ kind: SyncKind, id: String, stillAs entity: SyncEntity?) {
        guard var record = record(kind, id: id) else { return }
        record.isHere = entity != nil
        record.applied = entity?.fields.mapValues { .init(stamp: .zero, value: $0) } ?? [:]
        if kind == .note, entity != nil, let text = record.payload.fields[SyncShelf.countField] { record.applied[Self.seenField] = .init(stamp: text.stamp, value: nil) }
        put(record)
    }

    /// (#2412) This Mac lost what it had for a field (the file of the tabs' names can't be read): that isn't the person taking it
    /// away. The next plan brings iCloud's value again.
    mutating func lost(_ field: String, of kind: SyncKind, ids: [String]) {
        for id in ids {
            guard var record = record(kind, id: id), record.applied[field]?.value != nil else { continue }
            record.applied[field] = nil
            put(record)
        }
    }

    // MARK: Putting back

    /// What was deleted together with a Space, by the same Mac at about the same time, and the Space.
    func deletedTogether(with spaceName: String) -> [String] {
        guard let space = records[spaceName], space.kind == .space, let gone = space.payload.gone else { return [] }
        // (Nobody but the Mac that deleted it knows which notes were in it.)
        let items = records.values.filter { record in
            guard record.kind == .note || record.kind == .item && record.payload["space"] == space.syncID, record.payload.isDeleted, let own = record.payload.gone else { return false }
            return own.at.mac == gone.at.mac && abs(own.at.ms - gone.at.ms) < 60_000
        }
        return [spaceName] + items.map(\.name).sorted()
    }

    /// Put It Back: they are wanted again, on every Mac.
    mutating func bringBack(_ names: [String], now: Date) {
        for name in names {
            guard var record = records[name], record.payload.isDeleted else { continue }
            record.payload.set(SyncPayload.backField, "1", clock.stamp(after: record.payload, now: now))
            record.needsUpload = true
            put(record)
        }
    }

    // MARK: Joining

    /// `entity` and the record in iCloud are the same thing. iCloud's version wins. `addingOwn`: but a name or icon only this Mac
    /// gave it is kept, on every Mac.
    mutating func match(_ entity: SyncEntity, with name: String, addingOwn now: Date? = nil) {
        guard records[name] != nil else { return }
        free(entity.kind, entity.id, for: name)
        guard var record = records[name] else { return }
        record.localID = entity.id
        record.isHere = true
        record.applied = entity.fields.mapValues { .init(stamp: .zero, value: $0) }
        if entity.kind == .note, let text = record.payload.fields[SyncShelf.countField] {
            // Nobody knows which of the two is the later one: both stay.
            if let own = ShelfNote(entity), let theirs = SyncShelf.body({ record.payload[$0] }), !SyncShelf.isSame(theirs, own.body) {
                spared.append(ShelfNote(profile: own.profile, body: own.body, made: own.made, changed: own.changed))
            }
            record.applied[Self.seenField] = .init(stamp: text.stamp, value: nil)
        }
        // (Its remark may have been written while sync was off.)
        keepRemark(entity["note"], in: &record, now: now ?? Date())
        for field in entity.kind.given where !record.payload.needsNewerAere {
            guard let now, record.payload[field] == nil, let own = entity[field] else { continue }
            record.payload.set(field, own, clock.stamp(after: record.payload, now: now))
            record.needsUpload = true
        }
        put(record)
    }

    /// Changes a record that isn't a thing in the sidebar or a setting: this Mac's own.
    mutating func write(_ name: String, _ fields: [String: String?], now: Date) {
        var record = records[name] ?? SyncRecord(name: name, localID: SyncKind.parse(name)?.id ?? name, payload: SyncPayload())
        for (field, value) in fields where record.payload.fields[field] == nil || record.payload[field] != value {
            record.payload.set(field, value, clock.stamp(after: record.payload, now: now))
            record.needsUpload = true
        }
        put(record)
    }

    mutating func delete(_ name: String, now: Date) {
        guard var record = records[name], !record.payload.isDeleted else { return }
        record.payload.delete(clock.stamp(after: record.payload, now: now))
        record.needsUpload = true
        put(record)
    }
}
