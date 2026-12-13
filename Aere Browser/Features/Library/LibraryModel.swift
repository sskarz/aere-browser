//
//  LibraryModel.swift
//  Aere Browser
//
//  (M14 Library) What the Library card lists, as plain values: one entry type per section, the search that filters
//  every section at once, and the Easel preview the Easels section draws. Nothing here reads a store or a view:
//  `LibraryCommands.swift` gathers the entries (the live ones at once, the stored ones when the store answers) and
//  `LibraryCard.swift` shows them.
//
//  Search: the text is split into words; an entry matches when every word is found in its search key (title, detail,
//  host, Space name; case and diacritics ignored). The same text filters all five sections, and each section's tab
//  shows its own number of matches, so typing "invoice" tells you which sections have one.
//

import AppKit
import Foundation

/// The Library's sections, in tab order. The raw value is the stored id (`aere.library.section` default) and the
/// accessibility id suffix (`aere.library.section.<rawValue>`).
nonisolated enum LibrarySection: String, CaseIterable, Sendable {
    case downloads, readingList, easels, notes, highlights, captures, spaces

    var title: String {
        switch self {
        case .downloads: "Downloads"
        case .readingList: "Reading List"
        case .easels: "Sketchbooks"
        case .notes: "Notes"
        case .highlights: "Highlights"
        case .captures: "Captures"
        case .spaces: "Spaces"
        }
    }

    /// What the section says when it has nothing at all.
    var emptyMessage: String {
        switch self {
        case .downloads: "Nothing downloaded yet. Files you download show up here."
        case .readingList: "Nothing to read later. Right-click a page and choose Add to Reading List."
        case .easels: "No Sketchbooks yet. A new Sketchbook starts at the top of Today."
        case .notes: "No Notes yet. ⌃⌘N starts one."
        case .highlights: "No highlights yet. Select text on a page, then right-click ▸ Highlight."
        case .captures: "No captures yet. ⇧⌘2 captures part of a page."
        case .spaces: "No Spaces."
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

/// (2026-12-10 round 2) A Reading List item: the stored record and whether its saved copy is on disk.
struct LibraryReadingListEntry: Identifiable {
    var record: ReadingListRecord
    var hasCopy: Bool
    let key: String
    var id: UUID { record.id }
    var isUnread: Bool { record.isUnread }

    init(record: ReadingListRecord, hasCopy: Bool) {
        self.record = record
        self.hasCopy = hasCopy
        key = LibrarySearch.fold("\(record.title) \(record.host) \(record.excerpt)")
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

/// (Reading round 2026-12-10) A stored highlight, listed under its page.
struct LibraryHighlightEntry: Identifiable {
    let record: HighlightRecord
    let key: String
    var id: UUID { record.id }

    init(record: HighlightRecord) {
        self.record = record
        key = LibrarySearch.fold("\(record.text) \(record.note) \(record.pageTitle) \(record.host)")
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

struct LibrarySpaceEntry: Identifiable {
    let id: UUID
    var name: String
    var theme: SpaceTheme
    var color: SpaceColor?
    /// (2026-12-10) The Space's icon (`SpaceIcon`: one emoji or `sf:<name>`), nil = the coloured dot.
    var icon: String?
    var pinned: Int
    var today: Int
    var isCurrent: Bool
    let key: String

    init(id: UUID, name: String, theme: SpaceTheme, color: SpaceColor?, icon: String? = nil, pinned: Int, today: Int, isCurrent: Bool) {
        self.id = id
        self.icon = icon
        self.name = name
        self.theme = theme
        self.color = color
        self.pinned = pinned
        self.today = today
        self.isCurrent = isCurrent
        key = LibrarySearch.fold(name)
    }
}

/// Everything the card can list. The card keeps the full content and filters it by the search text.
struct LibraryContent {
    var downloads: [LibraryDownloadEntry] = []
    var readingList: [LibraryReadingListEntry] = []
    var easels: [LibraryEaselEntry] = []
    var notes: [LibraryNoteEntry] = []
    /// Grouped by page (pages by their newest highlight, newest first; a page's highlights oldest first).
    var highlights: [LibraryHighlightEntry] = []
    var captures: [LibraryCaptureEntry] = []
    var spaces: [LibrarySpaceEntry] = []

    func total(_ section: LibrarySection) -> Int {
        switch section {
        case .downloads: downloads.count
        case .readingList: readingList.count
        case .easels: easels.count
        case .notes: notes.count
        case .highlights: highlights.count
        case .captures: captures.count
        case .spaces: spaces.count
        }
    }

    /// The entries that match every word, in the section's own order.
    func filtered(by words: [String]) -> LibraryContent {
        guard !words.isEmpty else { return self }
        var result = LibraryContent()
        result.downloads = downloads.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.readingList = readingList.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.easels = easels.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.notes = notes.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.highlights = highlights.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.captures = captures.filter { LibrarySearch.matches(key: $0.key, words: words) }
        result.spaces = spaces.filter { LibrarySearch.matches(key: $0.key, words: words) }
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
