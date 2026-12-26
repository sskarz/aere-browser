//
//  SyncShelf.swift
//  Aere Browser
//
//  (Sync, docs/features/sync-design.md) What the person keeps beside the sidebar, as sync sees it: pages of the Reading List,
//  highlights and notes. The Mac and the iPhone share this file, so both write the same records and check what comes in alike.
//
//  Only what a page or a highlight says goes to iCloud, never the Reading List's saved copies. A note's text is cut into parts,
//  because a field has a limit, and all its parts are always written together (`SyncLedger.observeFields`): two versions of a
//  note are never mixed.
//

import Foundation

/// A page to read later.
public nonisolated struct ShelfPage: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var profile: UUID
    public var url: URL
    public var title: String
    public var excerpt: String
    public var added: Date
    /// Nil: not read yet.
    public var read: Date?

    public init(id: UUID = UUID(), profile: UUID, url: URL, title: String, excerpt: String = "", added: Date = Date(), read: Date? = nil) {
        (self.id, self.profile, self.url, self.title, self.excerpt, self.added, self.read) = (id, profile, url, title, excerpt, added, read)
    }

    var entity: SyncEntity {
        SyncEntity(kind: .page, id: id.uuidString, fields: ["profile": profile.uuidString, "url": url.absoluteString, "title": SyncShelf.cut(title, 300), "excerpt": SyncShelf.cut(excerpt, 400),
                                                            "added": SyncShelf.text(added), "read": read.map(SyncShelf.text)])
    }

    /// Nil for what Aere wouldn't keep itself.
    init?(_ entity: SyncEntity) {
        guard entity.kind == .page, let id = UUID(uuidString: entity.id), let profile = entity["profile"].flatMap(UUID.init(uuidString:)),
              let url = SyncShelf.address(entity["url"], limit: 8_192) else { return nil }
        let title = SharedSpaceText.line(entity["title"] ?? "", limit: 300)
        self.init(id: id, profile: profile, url: url, title: title.isEmpty ? url.host() ?? url.absoluteString : title, excerpt: SharedSpaceText.line(entity["excerpt"] ?? "", limit: 400),
                  added: SyncShelf.date(entity["added"]) ?? .distantPast, read: SyncShelf.date(entity["read"]))
    }
}

/// Marked words on a page.
public nonisolated struct ShelfMark: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var profile: UUID
    public var url: URL
    public var title: String
    public var text: String
    /// What stands around it, to find it again.
    public var before: String
    public var after: String
    /// "yellow", "green", "blue" or "pink".
    public var color: String
    public var note: String
    public var made: Date

    public init(id: UUID = UUID(), profile: UUID, url: URL, title: String, text: String, before: String, after: String, color: String = "yellow", note: String = "", made: Date = Date()) {
        (self.id, self.profile, self.url, self.title, self.text) = (id, profile, url, title, text)
        (self.before, self.after, self.color, self.note, self.made) = (before, after, color, note, made)
    }

    /// One whose words or remark don't fit into a field stays on this device.
    var entity: SyncEntity {
        var entity = SyncEntity(kind: .mark, id: id.uuidString, fields: ["profile": profile.uuidString, "url": url.absoluteString, "title": SyncShelf.cut(title, 300), "text": text, "before": before, "after": after,
                                                                         "color": color, "note": note, "made": SyncShelf.text(made)])
        entity.isSilent = max(text.utf8.count, note.utf8.count, before.utf8.count, after.utf8.count) > SyncPayload.maxValueLength
        return entity
    }

    init?(_ entity: SyncEntity) {
        guard entity.kind == .mark, let id = UUID(uuidString: entity.id), let profile = entity["profile"].flatMap(UUID.init(uuidString:)),
              let url = SyncShelf.address(entity["url"], limit: 4_096), let text = entity["text"].map(SyncShelf.folded), !text.isEmpty, text.count <= 5_000 else { return nil }
        self.init(id: id, profile: profile, url: url, title: SharedSpaceText.line(entity["title"] ?? "", limit: 300), text: text,
                  before: String((entity["before"] ?? "").suffix(64)), after: String((entity["after"] ?? "").prefix(64)),
                  color: entity["color"] ?? "yellow", note: SyncShelf.cleaned(entity["note"] ?? ""), made: SyncShelf.date(entity["made"]) ?? .distantPast)
    }
}

/// A note, its text as `NoteDocument` writes it.
public nonisolated struct ShelfNote: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var profile: UUID
    public var body: Data
    public var made: Date
    public var changed: Date

    public init(id: UUID = UUID(), profile: UUID, body: Data, made: Date = Date(), changed: Date = Date()) {
        (self.id, self.profile, self.body, self.made, self.changed) = (id, profile, body, made, changed)
    }

    /// A note that is too long, or can't be read, stays on this device. If it synced before, the others keep what they have.
    var entity: SyncEntity {
        var fields: [String: String?] = ["profile": profile.uuidString, "made": SyncShelf.text(made)]
        guard let parts = SyncShelf.parts(of: body) else {
            var entity = SyncEntity(kind: .note, id: id.uuidString, fields: fields)
            entity.isSilent = true
            return entity
        }
        fields["changed"] = SyncShelf.text(changed)
        fields[SyncShelf.countField] = String(parts.count)
        for (index, part) in parts.enumerated() { fields[SyncShelf.partFields[index]] = part }
        return SyncEntity(kind: .note, id: id.uuidString, fields: fields)
    }

    init?(_ entity: SyncEntity) {
        guard entity.kind == .note, let id = UUID(uuidString: entity.id), let profile = entity["profile"].flatMap(UUID.init(uuidString:)),
              let body = SyncShelf.body({ entity[$0] }) else { return nil }
        let made = SyncShelf.date(entity["made"]) ?? .distantPast
        self.init(id: id, profile: profile, body: body, made: made, changed: SyncShelf.date(entity["changed"]) ?? made)
    }
}

nonisolated enum SyncShelf {
    static let kinds: Set<SyncKind> = [.page, .mark, .note]

    /// How many parts a note's text has. It is written with every change of the text, so its stamp is the text's.
    static let countField = "count"
    /// Together they stay under what CloudKit takes in one record, also once the quotes in them are escaped.
    static let maxParts = 20, partLength = 24_000
    static let partFields = (0..<maxParts).map { "text\($0)" }
    /// What is written together.
    static func isOfText(_ field: String) -> Bool { field == countField || field == "changed" || partFields.contains(field) }

    /// Nil: too long, or no text at all.
    static func parts(of body: Data) -> [String]? {
        guard !body.isEmpty, body.count <= maxParts * (partLength - 4), String(data: body, encoding: .utf8) != nil else { return nil }
        var parts: [String] = [], start = body.startIndex
        while start < body.endIndex {
            var end = body.index(start, offsetBy: partLength, limitedBy: body.endIndex) ?? body.endIndex
            // Never in the middle of a letter.
            while end < body.endIndex, body[end] & 0xC0 == 0x80 { end -= 1 }
            parts.append(String(decoding: body[start..<end], as: UTF8.self))
            start = end
        }
        return parts
    }

    static func body(_ field: (String) -> String?) -> Data? {
        guard let count = field(countField).flatMap(Int.init), (1...maxParts).contains(count) else { return nil }
        var body = Data()
        for name in partFields.prefix(count) {
            guard let part = field(name) else { return nil }
            body.append(contentsOf: part.utf8)
        }
        return body
    }

    /// Whether two texts say the same, whoever wrote them down.
    static func isSame(_ one: Data, _ other: Data) -> Bool { one == other || NoteDocument.decode(one).map { $0 == NoteDocument.decode(other) } ?? false }

    /// What two devices would both keep when each of them added it by itself: the same page, the same words on it.
    static func twinKey(_ kind: SyncKind, profile: String?, _ field: (String) -> String?) -> String? {
        guard let profile, let url = field("url") else { return nil }
        switch kind {
        case .page: return "\(profile)\n\(url)"
        case .mark: return field("text").map { "\(profile)\n\(url)\n\($0)\n\(field("before") ?? "")\n\(field("after") ?? "")" }
        default: return nil
        }
    }

    static func text(_ date: Date) -> String { String(Int64((min(max(date.timeIntervalSince1970, 0), 1e11) * 1000).rounded())) }
    static func date(_ text: String?) -> Date? { text.flatMap(Int64.init).map { Date(timeIntervalSince1970: Double(min(max($0, 0), 100_000_000_000_000)) / 1000) } }
    static func cut(_ text: String, _ limit: Int) -> String { SharedSpaceText.cut(text, limit, bytes: min(limit * SharedSpaceText.mostBytes, SyncPayload.maxValueLength)) }
    /// A remark: lines stay, what can't be seen goes.
    static func cleaned(_ note: String) -> String {
        let seen = note.unicodeScalars.filter { $0 == "\n" || ![.control, .format].contains($0.properties.generalCategory) || $0.value == 0x200D }
        return cut(String(String.UnicodeScalarView(seen)).trimmingCharacters(in: .whitespacesAndNewlines), 2_000)
    }
    /// iCloud's remark and this device's. Every device that puts the same two together gets the same.
    static func together(_ one: String, _ other: String) -> String { one.contains(other) ? one : other.contains(one) ? other : cleaned(one + "\n" + other) }
    static func folded(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// Web addresses only, without a name and password.
    static func address(_ text: String?, limit: Int) -> URL? {
        guard let text, text.utf8.count <= limit, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}
