//
//  SyncRecord.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md) What Aere keeps in the person's iCloud: one small record per Space, pinned tab,
//  folder, Favorite, keyword… Each field carries when and where it was last changed, so two Macs that changed different
//  things both keep them, and the later change of the same thing wins. Nothing here knows about CloudKit.
//

import Foundation

/// What a record is. The raw value is the start of its name, so it never changes.
nonisolated enum SyncKind: String, CaseIterable, Sendable {
    case profile, space, item
    /// A page of the Reading List, a highlight, a note (`SyncShelf`).
    case page, mark, note
    case choice, keyword, shortcut, route
    /// One of the person's Macs.
    case mac

    /// The fields that name another record, and what kind it is.
    var references: [String: SyncKind] {
        switch self {
        case .space: ["profile": .profile]
        case .item: ["space": .space, "profile": .profile, "parent": .item]
        case .page, .mark, .note: ["profile": .profile]
        case .route, .choice: ["space": .space]
        case .profile, .keyword, .shortcut, .mac: [:]
        }
    }

    /// The fields this Aere knows, without its place in a list. Others come from a newer Aere and are kept as they are.
    var fields: Set<String> {
        switch self {
        case .profile: ["name"]
        case .space: ["name", "profile", "theme", "color", "icon"]
        case .item: ["type", "section", "space", "profile", "parent", "url", "title", "name"]
        case .page: ["profile", "url", "title", "excerpt", "added", "read"]
        case .mark: ["profile", "url", "title", "text", "before", "after", "color", "note", "made"]
        // (The parts of its text are written together with their count.)
        case .note: ["profile", "made", SyncShelf.countField]
        case .choice: ["value", "space"]
        case .keyword: ["keyword", "name", "template"]
        case .shortcut: ["keys"]
        case .route: ["match", "pattern", "space", "on"]
        case .mac: Set(["name", "seen", "removed", SyncTabFields.kind] + SyncTabFields.tabs)
        }
    }

    /// What somebody gave it by hand, which it can do without: a Mac that has one keeps it when iCloud has none.
    var given: [String] {
        switch self {
        case .item: ["name"]
        case .space: ["icon"]
        default: []
        }
    }

    /// Which switch in Settings turns it on.
    var part: SyncPart? {
        switch self {
        case .profile, .space, .item, .page, .mark, .note: .sidebar
        case .choice, .keyword, .shortcut, .route: .choices
        case .mac: nil
        }
    }

    func recordName(_ id: String) -> String { "\(rawValue).\(id)" }

    /// The kind and id in a record's name. Nil for what a newer Aere made.
    static func parse(_ recordName: String) -> (kind: SyncKind, id: String)? {
        guard let dot = recordName.firstIndex(of: "."), let kind = SyncKind(rawValue: String(recordName[..<dot])) else { return nil }
        let id = String(recordName[recordName.index(after: dot)...])
        return id.isEmpty ? nil : (kind, id)
    }
}

/// The two switches on the Sync page.
nonisolated enum SyncPart: String, CaseIterable, Codable, Sendable {
    /// Profiles, Spaces, pinned tabs, folders and Favorites, the Reading List, highlights and notes.
    case sidebar
    /// Search engine, keywords, shortcuts and Flight Paths.
    case choices
}

/// When a field was changed, and by which Mac. Never goes back, whatever the Mac's clock does (`SyncClock`).
nonisolated struct SyncStamp: Codable, Hashable, Comparable, Sendable {
    var ms: Int64
    var mac: String

    static func < (a: SyncStamp, b: SyncStamp) -> Bool { (a.ms, a.mac) < (b.ms, b.mac) }

    static let zero = SyncStamp(ms: 0, mac: "")
    /// Later than any real time, and far from overflowing.
    static let maxMs: Int64 = 1 << 52
}

nonisolated struct SyncField: Codable, Equatable, Sendable {
    /// Nil: it has none (a Space without an icon).
    var value: String?
    var stamp: SyncStamp

    /// Which of two versions of a field stays: the later one. The value decides between two with the same stamp, so every
    /// Mac picks the same.
    static func later(_ a: SyncField, _ b: SyncField) -> SyncField {
        if a.stamp != b.stamp { return a.stamp < b.stamp ? b : a }
        return (a.value ?? "") < (b.value ?? "") ? b : a
    }

    enum CodingKeys: String, CodingKey { case value = "v", ms = "t", mac = "m" }

    init(value: String?, stamp: SyncStamp) {
        self.value = value
        self.stamp = stamp
    }

    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        value = try box.decodeIfPresent(String.self, forKey: .value)
        stamp = SyncStamp(ms: min(max(try box.decode(Int64.self, forKey: .ms), 0), SyncStamp.maxMs),
                          mac: String(try box.decode(String.self, forKey: .mac).prefix(64)))
    }

    func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encodeIfPresent(value, forKey: .value)
        try box.encode(stamp.ms, forKey: .ms)
        try box.encode(stamp.mac, forKey: .mac)
    }
}

/// What one record holds. `merged` gives the same answer in any order and any number of times.
nonisolated struct SyncPayload: Equatable, Sendable {
    /// A field that only says "it is back" (Put It Back, Undo).
    static let backField = "back"
    static let orderField = "order"

    /// Goes up only for a change an older Aere would get wrong. New fields and kinds don't need it.
    nonisolated static let currentVersion = 1
    var version = currentVersion
    var fields: [String: SyncField] = [:]

    /// It was deleted, knowing every change up to `seen`. A change after that brings it back.
    nonisolated struct Gone: Codable, Equatable, Sendable {
        var seen: SyncStamp
        /// When and where it was deleted.
        var at: SyncStamp
    }
    var gone: Gone?

    /// Made by an Aere that keeps things this one doesn't understand.
    var needsNewerAere: Bool { version > Self.currentVersion }

    subscript(field: String) -> String? { fields[field]?.value }

    /// The last change that says someone wants it. Its place in a list doesn't: dragging another tab changes that too.
    private var lastEdit: SyncStamp {
        fields.lazy.filter { $0.key != Self.orderField }.map(\.value.stamp).max() ?? .zero
    }

    var isDeleted: Bool { gone.map { lastEdit <= $0.seen } ?? false }

    var lastStamp: SyncStamp {
        max(fields.values.map(\.stamp).max() ?? .zero, max(gone?.at ?? .zero, gone?.seen ?? .zero))
    }

    mutating func set(_ field: String, _ value: String?, _ stamp: SyncStamp) {
        fields[field] = SyncField(value: value, stamp: stamp)
    }

    mutating func delete(_ stamp: SyncStamp) { gone = Gone(seen: lastStamp, at: stamp) }

    /// What a deleted thing said.
    static let words = ["url", "title", "name", "keyword", "template", "pattern", "excerpt", "text", "before", "after", "note"] + SyncShelf.partFields
    var hasWords: Bool { Self.words.contains { self[$0] != nil } }

    /// Only that it was deleted stays. After this an older change on a Mac that was away doesn't bring it back.
    mutating func forgetWords(_ stamp: SyncStamp) {
        guard let gone else { return }
        for field in Self.words where self[field] != nil { set(field, nil, stamp) }
        self.gone = Gone(seen: max(stamp, gone.seen), at: gone.at)
    }

    func merged(with other: SyncPayload) -> SyncPayload {
        var result = self
        result.version = max(version, other.version)
        result.fields.merge(other.fields, uniquingKeysWith: SyncField.later)
        switch (gone, other.gone) {
        case let (mine?, theirs?): result.gone = (mine.seen, mine.at) < (theirs.seen, theirs.at) ? theirs : mine
        case let (mine, theirs): result.gone = mine ?? theirs
        }
        return result
    }
}

extension SyncPayload: Codable {
    enum CodingKeys: String, CodingKey { case version = "v", fields = "f", gone = "x" }

    /// What a record may hold. More is not something Aere wrote.
    nonisolated static let maxFields = 64, maxValueLength = 32_768

    nonisolated init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        version = try box.decode(Int.self, forKey: .version)
        // Whatever a newer Aere made of the rest, this one leaves the record alone.
        if version > Self.currentVersion {
            gone = try? box.decodeIfPresent(Gone.self, forKey: .gone)
            fields = (try? box.decode([String: SyncField].self, forKey: .fields)) ?? [:]
            return
        }
        gone = try box.decodeIfPresent(Gone.self, forKey: .gone)
        if let stamps = gone, stamps.seen.ms < 0 || stamps.at.ms < 0 || max(stamps.seen.ms, stamps.at.ms) > SyncStamp.maxMs {
            throw DecodingError.dataCorruptedError(forKey: .gone, in: box, debugDescription: "time out of range")
        }
        fields = try box.decode([String: SyncField].self, forKey: .fields)
        guard fields.count <= Self.maxFields,
              fields.allSatisfy({ $0.key.utf8.count <= 64 && ($0.value.value?.utf8.count ?? 0) <= Self.maxValueLength }) else {
            throw DecodingError.dataCorruptedError(forKey: .fields, in: box, debugDescription: "too much")
        }
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(version, forKey: .version)
        try box.encode(fields, forKey: .fields)
        try box.encodeIfPresent(gone, forKey: .gone)
    }

    nonisolated var encoded: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data()
    }

    nonisolated static func decode(_ data: Data) -> SyncPayload? { try? JSONDecoder().decode(SyncPayload.self, from: data) }
}

/// Hands out stamps: the time now, but always after the last one handed out and after what the record already has.
nonisolated struct SyncClock: Sendable {
    let mac: String
    private(set) var last: Int64 = 0

    init(mac: String) { self.mac = mac }

    mutating func stamp(after payload: SyncPayload? = nil, now: Date) -> SyncStamp {
        let time = Int64(min(max(now.timeIntervalSince1970 * 1000, 0), Double(SyncStamp.maxMs)))
        last = min(max(time, last + 1, (payload?.lastStamp.ms ?? 0) + 1), SyncStamp.maxMs)
        return SyncStamp(ms: last, mac: mac)
    }
}
