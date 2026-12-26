//
//  PhoneShelf.swift
//  AereBrowserKit
//
//  (iPhone browser) What the person keeps beside their tabs: the Reading List, highlights and notes, the same as on the Mac (`SyncShelf`). Never anything
//  from a private tab.
//

import Foundation

public nonisolated struct PhoneShelf: Codable, Equatable, Sendable {
    public internal(set) var pages: [ShelfPage] = []
    public internal(set) var marks: [ShelfMark] = []
    public internal(set) var notes: [ShelfNote] = []

    public init() {}

    // MARK: Reading List

    /// What isn't read yet first, each part from the newest.
    public func pages(of profile: UUID) -> [ShelfPage] {
        pages.filter { $0.profile == profile }.sorted { ($0.read == nil ? 0 : 1, -$0.added.timeIntervalSince1970, $0.id.uuidString) < ($1.read == nil ? 0 : 1, -$1.added.timeIntervalSince1970, $1.id.uuidString) }
    }

    public func page(at url: URL?, of profile: UUID) -> ShelfPage? { Self.address(url).flatMap { url in pages.first { $0.profile == profile && $0.url == url } } }

    private static func address(_ url: URL?) -> URL? { url.flatMap { SyncShelf.address(URLDisplay.withoutCredentials($0).absoluteString, limit: 8_192) } }

    /// To the top, not read, also one that was in the list already. False: not a web page.
    @discardableResult
    public mutating func readLater(_ url: URL?, title: String, excerpt: String = "", profile: UUID, now: Date = Date()) -> Bool {
        guard let url = Self.address(url) else { return false }
        let title = SharedSpaceText.line(title, limit: 300)
        var page = page(at: url, of: profile) ?? ShelfPage(profile: profile, url: url, title: "")
        page.title = title.isEmpty ? url.host() ?? url.absoluteString : title
        if !excerpt.isEmpty { page.excerpt = SharedSpaceText.line(excerpt, limit: 200) }
        (page.added, page.read) = (now, nil)
        put(page)
        return true
    }

    public mutating func setRead(_ isRead: Bool, _ page: UUID, now: Date = Date()) {
        guard let index = pages.firstIndex(where: { $0.id == page }), (pages[index].read != nil) != isRead else { return }
        pages[index].read = isRead ? now : nil
    }

    // MARK: Highlights

    public nonisolated static let colors = HighlightColor.allCases.map(\.rawValue)
    public nonisolated static let longestMark = HighlightLimits.maxTextLength

    /// What tells a page from another here: its address without what doesn't change it. Nil: nothing can be marked there.
    public nonisolated static func key(_ url: URL?) -> String? { url.flatMap(HighlightPageKey.key(for:)) }

    /// On this page, in the order they were made.
    public func marks(on url: URL?, of profile: UUID) -> [ShelfMark] {
        guard let key = Self.key(url) else { return [] }
        return marks.filter { $0.profile == profile && Self.key($0.url) == key }.sorted { ($0.made, $0.id.uuidString) < ($1.made, $1.id.uuidString) }
    }

    public nonisolated struct MarkedPage: Equatable, Identifiable, Sendable {
        public let id: String
        public let url: URL
        public let title: String
        public let marks: [ShelfMark]
    }

    /// The page marked last first.
    public func markedPages(of profile: UUID) -> [MarkedPage] {
        Dictionary(grouping: marks.filter { $0.profile == profile }) { Self.key($0.url) ?? $0.url.absoluteString }.map { key, marks in
            let sorted = marks.sorted { ($0.made, $0.id.uuidString) < ($1.made, $1.id.uuidString) }, last = sorted[sorted.count - 1]
            return MarkedPage(id: key, url: last.url, title: last.title.isEmpty ? URLDisplay.host(of: last.url) : last.title, marks: sorted)
        }
        .sorted { ($0.marks.last!.made, $0.id) > ($1.marks.last!.made, $1.id) }
    }

    public nonisolated enum Refusal: Error, Equatable, Sendable { case notHere, tooLong, tooMany }

    /// The words as the page has them (`PhoneMarkScript`). The same words again are the same highlight.
    public mutating func mark(_ text: String, before: String, after: String, color: String = "yellow", on url: URL, title: String, profile: UUID, now: Date = Date()) -> Result<ShelfMark, Refusal> {
        let text = SyncShelf.folded(text), url = URLDisplay.withoutCredentials(url)
        guard !text.isEmpty, Self.key(url) != nil, SyncShelf.address(url.absoluteString, limit: HighlightLimits.maxURLLength) != nil else { return .failure(.notHere) }
        guard text.count <= HighlightLimits.maxTextLength else { return .failure(.tooLong) }
        let before = String(before.suffix(HighlightLimits.maxContextLength)), after = String(after.prefix(HighlightLimits.maxContextLength)), here = marks(on: url, of: profile)
        if let same = here.first(where: { $0.text == text && $0.before == before && $0.after == after }) { return .success(same) }
        guard here.count < HighlightLimits.maxPerPage else { return .failure(.tooMany) }
        let mark = ShelfMark(profile: profile, url: url, title: SharedSpaceText.line(title, limit: 300), text: text, before: before, after: after, color: HighlightColor.parse(color).rawValue, made: now)
        marks.append(mark)
        return .success(mark)
    }

    public mutating func change(_ mark: UUID, color: String? = nil, note: String? = nil) {
        guard let index = marks.firstIndex(where: { $0.id == mark }) else { return }
        if let color { marks[index].color = HighlightColor.parse(color).rawValue }
        if let note { marks[index].note = SyncShelf.cleaned(note) }
    }

    // MARK: Notes

    /// The one written last first.
    public func notes(of profile: UUID) -> [ShelfNote] { notes.filter { $0.profile == profile }.sorted { ($0.changed, $0.id.uuidString) > ($1.changed, $1.id.uuidString) } }

    /// Writes a note, a new one too. The same text again changes nothing.
    public mutating func write(_ body: Data, to note: UUID, profile: UUID, now: Date = Date()) {
        if let index = notes.firstIndex(where: { $0.id == note }) {
            guard !SyncShelf.isSame(notes[index].body, body) else { return }
            (notes[index].body, notes[index].changed) = (body, now)
        } else {
            notes.append(ShelfNote(id: note, profile: profile, body: body, made: now, changed: now))
        }
    }

    // MARK: All three

    public mutating func remove(_ ids: Set<UUID>) {
        pages.removeAll { ids.contains($0.id) }
        marks.removeAll { ids.contains($0.id) }
        notes.removeAll { ids.contains($0.id) }
    }

    /// Undo of `remove`.
    public mutating func putBack(_ ids: Set<UUID>, from old: PhoneShelf) {
        for page in old.pages where ids.contains(page.id) && self.page(at: page.url, of: page.profile) == nil { put(page) }
        for mark in old.marks where ids.contains(mark.id) { put(mark) }
        for note in old.notes where ids.contains(note.id) { put(note) }
    }

    mutating func put(_ page: ShelfPage) { if let index = pages.firstIndex(where: { $0.id == page.id }) { pages[index] = page } else { pages.append(page) } }
    mutating func put(_ mark: ShelfMark) { if let index = marks.firstIndex(where: { $0.id == mark.id }) { marks[index] = mark } else { marks.append(mark) } }
    mutating func put(_ note: ShelfNote) { if let index = notes.firstIndex(where: { $0.id == note.id }) { notes[index] = note } else { notes.append(note) } }

    /// The person deleted a profile: what was kept in it goes with it.
    mutating func keepOnly(_ profiles: Set<UUID>) {
        pages.removeAll { !profiles.contains($0.profile) }
        marks.removeAll { !profiles.contains($0.profile) }
        notes.removeAll { !profiles.contains($0.profile) }
    }

    /// The profile it was in made room for iCloud's.
    mutating func moveIn(to profile: UUID, unlessIn profiles: Set<UUID>) {
        for index in pages.indices where !profiles.contains(pages[index].profile) { pages[index].profile = profile }
        for index in marks.indices where !profiles.contains(marks[index].profile) { marks[index].profile = profile }
        for index in notes.indices where !profiles.contains(notes[index].profile) { notes[index].profile = profile }
    }

    // MARK: Sync

    func syncEntities() -> [SyncEntity] { pages.map(\.entity) + marks.map(\.entity) + notes.map(\.entity) }

    mutating func apply(_ plan: SyncPlan) {
        let changed = Set((plan.removals.filter { $0.kind == .note }.map(\.id) + plan.puts.filter { $0.kind == .note }.map(\.id)).compactMap(UUID.init(uuidString:)))
        // The others never saw a note that got too long for them: what they do to the short one they know doesn't take it away.
        for note in notes where changed.contains(note.id) && note.entity.isSilent { put(ShelfNote(profile: note.profile, body: note.body, made: note.made, changed: note.changed)) }
        // (First what goes: a page that takes the place of the same one.)
        remove(Set(plan.removals.filter { SyncShelf.kinds.contains($0.kind) }.compactMap { UUID(uuidString: $0.id) }))
        for put in plan.puts {
            switch put.kind {
            case .page: if let page = ShelfPage(put) { self.put(page) }
            case .mark: if let mark = ShelfMark(put) { self.put(mark) }
            // (One without its text says nothing: what is here stays.)
            case .note: if let note = ShelfNote(put) { self.put(note) }
            default: break
            }
        }
    }
}

extension ShelfPage {
    public nonisolated var host: String { URLDisplay.host(of: url) }
}

extension ShelfNote {
    private nonisolated var document: NoteDocument? { NoteDocument.decode(body) }
    /// Its first line.
    public nonisolated var title: String { document?.title ?? NoteDocument.untitled }
    /// Its first line, and what stands after it.
    public nonisolated var lines: (title: String, rest: String) {
        guard let document else { return (NoteDocument.untitled, "") }
        var lines = document.blocks.map { SharedSpaceText.line($0.text) }.filter { !$0.isEmpty }
        if !lines.isEmpty { lines.removeFirst() }
        return (document.title, SharedSpaceText.line(lines.prefix(4).joined(separator: ", "), limit: 200))
    }
    /// Nobody wrote anything in it.
    public nonisolated var isEmpty: Bool { document?.isEmpty ?? false }
}
