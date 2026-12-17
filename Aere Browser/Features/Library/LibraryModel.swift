//
//  LibraryModel.swift
//  Aere Browser
//
//  (M14 Library; 2026-12-14 the drawer) What the Library drawer lists, as plain values: one entry type per section
//  (downloads, tabs put away, visited pages, the Reading List, highlights, Sketchbooks, Notes, captures), the search that
//  filters every section at once, the formats rows use, and the Easel preview the Sketchbooks section draws. Nothing here reads a store or a view:
//  `LibraryCommands.swift` gathers the entries (the live ones at once, the stored ones when the store answers) and
//  `LibraryCard.swift` shows them.
//
//  Search: the text is split into words; an entry matches when every word is found in its search key (title, detail,
//  host, Space name; case and diacritics ignored). The same text filters every section, and each rail item
//  carries its own number of matches, so typing "invoice" tells you which sections have one.
//

import AppKit
import Foundation

/// The Library drawer's sections, top to bottom in its icon rail. The raw value is the stored id
/// (`aere.library.section` default) and the accessibility id suffix (`aere.library.section.<rawValue>`).
/// (2026-12-14, owner: "too many options") Archived tabs are part of History, Spaces are in the footer. (Managing things)
/// The Reading List and the highlights of every page are back: nothing else showed them.
nonisolated enum LibrarySection: String, CaseIterable, Sendable {
    case downloads, history, readingList, highlights, notes, easels, captures
    /// (Agent experience PR C) What agents made, by project.
    case artifacts

    var title: String {
        switch self {
        case .downloads: "Downloads"
        case .history: "History"
        case .readingList: "Reading List"
        case .highlights: "Highlights"
        case .notes: "Notes"
        case .easels: "Sketchbooks"
        case .captures: "Captures"
        case .artifacts: "Artifacts"
        }
    }

    /// The pane's one-line subtitle under its title.
    var subtitle: String {
        switch self {
        case .downloads: "Files you saved from the web"
        case .history: "Pages you visited and tabs you put away"
        case .readingList: "Pages you keep to read later"
        case .highlights: "Words you marked, from every page"
        case .notes: "Everything you jotted down"
        case .easels: "Your boards of ink, clips and notes"
        case .captures: "Parts of pages you kept as pictures"
        case .artifacts: "Pages, docs and pictures agents made"
        }
    }

    /// The rail's glyph.
    var glyph: ScribbleGlyph {
        switch self {
        case .downloads: .download
        case .history: .clock
        case .readingList: .glasses
        case .highlights: .marker
        case .notes: .note
        case .easels: .sketchbook
        case .captures: .captures
        case .artifacts: .agent
        }
    }

    /// What the section says when it has nothing at all.
    var emptyMessage: String {
        switch self {
        case .downloads: "Nothing downloaded yet. Files you download show up here."
        case .history: "No history yet. Pages you visit and tabs you put away show up here."
        case .readingList: "Nothing to read yet. Right-click a page and choose Add to Reading List."
        case .highlights: "No highlights yet. Select text on a page, then right-click ▸ Highlight."
        case .easels: "No Sketchbooks yet."
        case .notes: "No notes yet."
        case .captures: "No captures yet. Capture part of any page."
        case .artifacts: "No artifacts yet. Pages, docs and pictures agents make for you show up here."
        }
    }

    /// (2026-12-15) The create pill's words ("New Note"), for the sections that can make something; nil for the rest.
    var createTitle: String? {
        switch self {
        case .notes: "New Note"
        case .easels: "New Sketchbook"
        case .captures: "New Capture"
        case .downloads, .history, .readingList, .highlights, .artifacts: nil
        }
    }
}

/// (2026-12-14) The History section's filter: everything, only the tabs put away (the archive), or only visited pages.
nonisolated enum LibraryHistoryFilter: String, CaseIterable, Sendable {
    case everything, away, visited

    var title: String {
        switch self {
        case .everything: "Everything"
        case .away: "Tabs put away"
        case .visited: "Pages visited"
        }
    }
}

/// Where an Easel or Note is: in this Space's Today list, pinned, or archived (restored when opened).
nonisolated enum LibraryPlace: String, Sendable {
    case today, pinned, archived

    var title: String {
        switch self {
        case .today: "Today"
        case .pinned: "Pinned"
        case .archived: "Archived"
        }
    }
}

/// Case-, diacritic- and width-insensitive text for matching.
nonisolated enum LibrarySearch {
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The words of a search text, folded (empty for a blank text).
    static func words(_ text: String) -> [String] {
        fold(text).split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }

    static func matches(key: String, words: [String]) -> Bool {
        words.allSatisfy { key.contains($0) }
    }
}

// MARK: - Entries

/// A download this window lists (the live `DownloadItem`: its status and progress keep changing).
struct LibraryDownloadEntry: Identifiable {
    let item: DownloadItem
    let key: String
    var id: UUID { item.id }

    init(item: DownloadItem) {
        self.item = item
        key = LibrarySearch.fold("\(item.displayName) \(item.sourceURL?.host() ?? "")")
    }
}

struct LibraryEaselEntry: Identifiable {
    let id: UUID
    var title: String
    var place: LibraryPlace
    /// The Space it is in (nil for an archived Easel whose Space is gone).
    var spaceID: UUID?
    var spaceName: String
    var updatedAt: Date
    var key: String

    init(id: UUID, title: String, place: LibraryPlace, spaceID: UUID?, spaceName: String, updatedAt: Date) {
        self.id = id
        self.title = title
        self.place = place
        self.spaceID = spaceID
        self.spaceName = spaceName
        self.updatedAt = updatedAt
        key = LibrarySearch.fold("\(title) \(spaceName) \(place.title)")
    }
}

struct LibraryNoteEntry: Identifiable {
    let id: UUID
    var title: String
    /// The text after the title line, one line, at most `snippetLength` characters.
    var snippet: String
    var place: LibraryPlace
    var spaceID: UUID?
    var spaceName: String
    var updatedAt: Date
    var key: String

    static let snippetLength = 140

    init(id: UUID, title: String, text: String, place: LibraryPlace, spaceID: UUID?, spaceName: String, updatedAt: Date) {
        self.id = id
        self.title = title
        snippet = Self.snippet(of: text, title: title)
        self.place = place
        self.spaceID = spaceID
        self.spaceName = spaceName
        self.updatedAt = updatedAt
        key = LibrarySearch.fold("\(title) \(text) \(spaceName)")
    }

    /// Everything after the title's own line, on one line: "Shopping\nmilk\neggs" gives "milk eggs".
    static func snippet(of text: String, title: String) -> String {
        var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let first = lines.first, first == title || title.isEmpty || title == NoteDocument.untitled { lines.removeFirst() }
        let joined = lines.joined(separator: " ")
        return joined.count > snippetLength ? String(joined.prefix(snippetLength)) + "…" : joined
    }
}

struct LibraryCaptureEntry: Identifiable {
    let record: CaptureRecord
    let key: String
    var id: UUID { record.id }

    init(record: CaptureRecord) {
        self.record = record
        let host = record.sourceURL.flatMap(URL.init(string:))?.host() ?? ""
        key = LibrarySearch.fold("\(record.title) \(host) \(record.kind == .page ? "whole page" : "region")")
    }
}

/// (2026-12-14) A tab (or Sketchbook / Note) put away in the archive, as History lists it.
struct LibraryArchivedEntry: Identifiable {
    let record: ArchivedTabRecord
    /// The name of the Space it came from ("" when that Space is gone).
    let spaceName: String
    let key: String
    var id: UUID { record.id }
    var title: String { record.title.isEmpty ? (record.url ?? "Untitled") : record.title }
    var host: String {
        switch record.kind {
        case "easel": "Sketchbook"
        case "note": "Note"
        default: record.url.flatMap(URL.init(string:))?.host() ?? ""
        }
    }

    init(record: ArchivedTabRecord, spaceName: String) {
        self.record = record
        self.spaceName = spaceName
        key = LibrarySearch.fold("\(record.title) \(record.url ?? "") \(spaceName)")
    }
}

/// (Agent experience PR C) An artifact an agent made, in its project (or in a chat outside projects).
struct LibraryArtifactEntry: Identifiable, Equatable {
    let id: UUID
    var number: Int
    var title: String
    var kind: ArtifactKind
    var version: Int
    var maker: String
    /// nil: made in a chat outside projects.
    var projectID: UUID?
    var projectName: String
    var updatedAt: Date
    /// Changes with its thumbnail, so the row is drawn again.
    var thumbnail: Int
    let key: String

    /// The group of the artifacts made in chats outside projects.
    static let chats = "Chats"

    init(id: UUID, number: Int, title: String, kind: ArtifactKind, version: Int = 1, maker: String = "", projectID: UUID?,
         projectName: String, updatedAt: Date, thumbnail: Int = 0) {
        self.id = id
        self.number = number
        self.title = title
        self.kind = kind
        self.version = version
        self.maker = maker
        self.projectID = projectID
        self.projectName = projectID == nil ? Self.chats : projectName
        self.updatedAt = updatedAt
        self.thumbnail = thumbnail
        key = LibrarySearch.fold("a\(number) \(title) \(kind.label) \(self.projectName)")
    }

    /// Projects first, the one whose artifact changed last on top; the chats outside projects last. Each group's own
    /// entries newest first.
    static func grouped(_ entries: [LibraryArtifactEntry]) -> [(projectID: UUID?, name: String, entries: [LibraryArtifactEntry])] {
        let sorted = entries.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.number > $1.number }
        var order: [UUID?] = []
        var groups: [UUID?: [LibraryArtifactEntry]] = [:]
        for entry in sorted {
            if groups[entry.projectID] == nil { order.append(entry.projectID) }
            groups[entry.projectID, default: []].append(entry)
        }
        return (order.filter { $0 != nil } + order.filter { $0 == nil }).map { id in
            (id, groups[id]?.first?.projectName ?? "", groups[id] ?? [])
        }
    }
}

/// (2026-12-14) A page from the profile's history.
struct LibraryVisitEntry: Identifiable {
    let hit: HistoryHit
    /// Whose History it is in.
    let profileID: UUID
    let key: String
    var id: String { hit.url.absoluteString }

    init(hit: HistoryHit, profileID: UUID) {
        self.hit = hit
        self.profileID = profileID
        key = LibrarySearch.fold("\(hit.title) \(hit.url.host() ?? "") \(hit.url.absoluteString)")
    }
}

/// (Managing things) A page kept to read later.
struct LibraryReadingEntry: Identifiable {
    let record: ReadingListRecord
    let key: String
    var id: UUID { record.id }
    var host: String { record.pageURL?.host() ?? "" }
    var title: String { record.title.isEmpty ? (host.isEmpty ? record.url : host) : record.title }

    init(record: ReadingListRecord) {
        self.record = record
        key = LibrarySearch.fold("\(record.title) \(record.url) \(record.excerpt)")
    }
}

/// (Managing things) A highlight, from whichever page it is on.
struct LibraryHighlightEntry: Identifiable {
    let record: HighlightRecord
    let key: String
    var id: UUID { record.id }

    init(record: HighlightRecord) {
        self.record = record
        key = LibrarySearch.fold("\(record.text) \(record.note) \(record.pageTitle) \(record.host)")
    }
}

/// Everything the drawer can list. The drawer keeps the full content and filters it by the search text.
struct LibraryContent {
    var downloads: [LibraryDownloadEntry] = []
    /// History: the archive (newest first) and the visited pages (newest first).
    var archived: [LibraryArchivedEntry] = []
    var visits: [LibraryVisitEntry] = []
    /// The newest first.
    var readings: [LibraryReadingEntry] = []
    var highlights: [LibraryHighlightEntry] = []
    var easels: [LibraryEaselEntry] = []
    var notes: [LibraryNoteEntry] = []
    var captures: [LibraryCaptureEntry] = []
    var artifacts: [LibraryArtifactEntry] = []

    func total(_ section: LibrarySection) -> Int {
        switch section {
        case .downloads: downloads.count
        case .history: archived.count + visits.count
        case .readingList: readings.count
        case .highlights: highlights.count
        case .easels: easels.count
        case .notes: notes.count
        case .captures: captures.count
        case .artifacts: artifacts.count
        }
    }

    /// The entries that match every word, in the section's own order.
    func filtered(by words: [String]) -> LibraryContent {
        guard !words.isEmpty else { return self }
        var result = LibraryContent()
        result.downloads = downloads.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.archived = archived.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.visits = visits.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.readings = readings.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.highlights = highlights.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.easels = easels.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.notes = notes.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.captures = captures.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.artifacts = artifacts.filter { LibrarySearch.matches(key: $0.key, words: words) }
        return result
    }
}

// MARK: - Formatting

enum LibraryFormat {
    static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "3:42 PM" today, "Yesterday, 3:42 PM", else "Dec 12, 3:42 PM".
    static func time(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let clock = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(clock)"
        }
        return date.formatted(.dateTime.month(.abbreviated).day()) + ", " + clock
    }

    /// A day's heading: "Today", "Yesterday", else "Friday, Dec 12".
    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    /// A short date for cards and tiles: "Today", "Yesterday", "Dec 12".
    static func shortDay(_ date: Date, now: Date = Date()) -> String {
        let heading = day(date, now: now)
        return heading == "Today" || heading == "Yesterday" ? heading : date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// A download's one-word state in its row: "Done", "Downloading 42 %", "Paused — 42 %", "Cancelled", "Failed".
    static func state(of item: DownloadItem) -> String {
        switch item.status {
        case .inProgress: item.progress < 0 ? "Downloading…" : "Downloading \(Int((item.progress * 100).rounded())) %"
        case .finished: "Done"
        case .paused: item.pausedText
        case .cancelled: "Cancelled"
        case .failed: "Failed"
        }
    }

    /// The file's extension, upper-cased and at most four letters, for its tag ("PDF", "ZIP"; "FILE" when none).
    static func fileTag(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.uppercased()
        guard !ext.isEmpty, ext.count <= 4, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { return "FILE" }
        return ext
    }

    /// "Finished", "Downloading… 42 %", "Cancelled", "Failed".
    static func status(of item: DownloadItem) -> String {
        switch item.status {
        case .inProgress: item.progress < 0 ? "Downloading…" : "Downloading… \(Int((item.progress * 100).rounded())) %"
        case .finished: "Finished"
        case .paused: item.pausedText
        case .cancelled: "Cancelled"
        case .failed: "Failed"
        }
    }
}

// MARK: - Easel preview

/// A drawing-sized summary of an Easel's document: its strokes as short polylines and its cards as boxes, in canvas
/// points. At most `maxStrokes` strokes (sampled evenly), `maxPointsPerStroke` points each and `maxBoxes` cards, so
/// a 5,000-item Easel costs the same as a small one to draw. Never a bitmap of the canvas.
nonisolated struct EaselPreview: Sendable, Equatable {
    enum BoxKind: Sendable { case text, clip }

    struct Box: Sendable, Equatable {
        var rect: CGRect
        var kind: BoxKind
    }

    static let maxStrokes = 150
    static let maxPointsPerStroke = 24
    static let maxBoxes = 60

    /// The area the content covers (zero-sized for an empty Easel).
    var bounds: CGRect
    var strokes: [[CGPoint]]
    var boxes: [Box]

    var isEmpty: Bool { strokes.isEmpty && boxes.isEmpty }

    init(_ document: EaselDocument) {
        var union: CGRect?
        func extend(_ rect: CGRect) { union = union.map { $0.union(rect) } ?? rect }

        var strokes: [[CGPoint]] = []
        let strokeStep = max(1, document.strokes.count / Self.maxStrokes)
        for (index, stroke) in document.strokes.enumerated() where index % strokeStep == 0 && strokes.count < Self.maxStrokes {
            let count = stroke.points.count / 2
            guard count >= 1 else { continue }
            let step = max(1, count / Self.maxPointsPerStroke)
            var points: [CGPoint] = []
            var i = 0
            while i < count {
                points.append(CGPoint(x: stroke.points[2 * i], y: stroke.points[2 * i + 1]))
                i += step
            }
            let lastPoint = CGPoint(x: stroke.points[2 * (count - 1)], y: stroke.points[2 * (count - 1) + 1])
            if points.last != lastPoint { points.append(lastPoint) }
            for point in points { extend(CGRect(x: point.x, y: point.y, width: 0, height: 0)) }
            strokes.append(points)
        }

        var boxes: [Box] = []
        let textStep = max(1, (document.texts.count + document.clips.count) / Self.maxBoxes)
        for (index, text) in document.texts.enumerated() where index % textStep == 0 && boxes.count < Self.maxBoxes {
            let rect = CGRect(x: text.x, y: text.y, width: text.width ?? EaselTextCardView.size.width,
                              height: text.height ?? EaselTextCardView.size.height)
            extend(rect)
            boxes.append(Box(rect: rect, kind: .text))
        }
        for (index, clip) in document.clips.enumerated() where index % textStep == 0 && boxes.count < Self.maxBoxes {
            let rect = CGRect(x: clip.x, y: clip.y, width: clip.width ?? EaselClipCardView.size.width,
                              height: clip.height ?? EaselClipCardView.size.height)
            extend(rect)
            boxes.append(Box(rect: rect, kind: .clip))
        }
        bounds = union ?? .zero
        self.strokes = strokes
        self.boxes = boxes
    }

    /// The transform from canvas points into `rect` (aspect fit, centred), flipped-view coordinates.
    func transform(into rect: CGRect) -> (scale: CGFloat, origin: CGPoint) {
        let width = max(bounds.width, 1), height = max(bounds.height, 1)
        let scale = min(rect.width / width, rect.height / height)
        let originX = rect.midX - (bounds.minX + bounds.width / 2) * scale
        let originY = rect.midY - (bounds.minY + bounds.height / 2) * scale
        return (scale, CGPoint(x: originX, y: originY))
    }
}
