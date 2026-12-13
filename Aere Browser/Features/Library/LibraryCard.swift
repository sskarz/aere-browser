//
//  LibraryCard.swift
//  Aere Browser
//
//  (M14 Library) Arc's Library, drawn in Scribble: one in-window card (`aere.libraryCard`) over a window's
//  Downloads, Reading List (2026-12-10 round 2), Easels, Notes, Captures and Spaces.
//
//  Layout: a title, a row of section tabs (`aere.library.section.<name>`, each with its number of matches), a search
//  field (`aere.librarySearchField`, filters every section as you type), the chosen section's list (`aere.libraryList`:
//  rows `aere.libraryRow.<section>.<id>`, a grid of thumbnails for Captures) and a line for notices
//  (`aere.libraryNotice`). The Captures section has a detail pane under its grid for the selected capture
//  (`aere.libraryCaptureDetail`) with Copy, Add to Easel, Show in Finder, Open Page and Delete.
//
//  The card never reads a store or deletes anything itself: `LibraryCommands.swift` hands it content and runs the
//  actions it asks for. It builds only the rows in view (`LibraryListView`), decodes pictures off the main actor
//  (`LibraryThumbnails`), and ticks nothing while idle.
//
//  Delete (Reading List, Easels, Notes, Captures) takes two presses on the same button: the first arms it (the row says "Delete
//  “name”? Press × again", the button value is "armed"), the second deletes. Anything else (another row, a search, a
//  section) disarms it.
//

import AppKit
import Foundation

/// What the Library asks of its window. Each closure is optional so a test card can run without a window.
struct LibraryActions {
    var openDownload: (DownloadItem) -> Void = { _ in }
    var revealDownload: (DownloadItem) -> Void = { _ in }
    var removeDownload: (DownloadItem) -> Void = { _ in }
    var cancelDownload: (DownloadItem) -> Void = { _ in }
    /// (Decisions 2026-12-13) Pause / Resume / Try Again.
    var pauseDownload: (DownloadItem) -> Void = { _ in }
    var resumeDownload: (DownloadItem) -> Void = { _ in }
    var retryDownload: (DownloadItem) -> Void = { _ in }
    /// (Tidy Downloads) Puts a renamed download's original file name back.
    var keepOriginalDownloadName: (DownloadItem) -> Void = { _ in }
    /// (2026-12-10 round 2) Reading List: open (marks it read), mark read / unread, delete (with its saved copy).
    var openReadingItem: (LibraryReadingListEntry) -> Void = { _ in }
    var setReadingItemRead: (LibraryReadingListEntry, Bool) -> Void = { _, _ in }
    var deleteReadingItem: (LibraryReadingListEntry) -> Void = { _ in }
    var openEasel: (LibraryEaselEntry) -> Void = { _ in }
    var deleteEasel: (LibraryEaselEntry) -> Void = { _ in }
    var openNote: (LibraryNoteEntry) -> Void = { _ in }
    var deleteNote: (LibraryNoteEntry) -> Void = { _ in }
    var switchToSpace: (LibrarySpaceEntry) -> Void = { _ in }
    /// (Reading round) Opens a highlight's page scrolled to it / deletes it.
    var openHighlight: (HighlightRecord) -> Void = { _ in }
    var deleteHighlight: (HighlightRecord) -> Void = { _ in }
    var copyCapture: (CaptureRecord) -> Void = { _ in }
    var addCaptureToEasel: (CaptureRecord) -> Void = { _ in }
    var revealCapture: (CaptureRecord) -> Void = { _ in }
    var openCapturePage: (CaptureRecord) -> Void = { _ in }
    var deleteCapture: (CaptureRecord) -> Void = { _ in }
    /// The picture file of a capture.
    var captureFile: (CaptureRecord) -> URL = { _ in URL(fileURLWithPath: "/dev/null") }
    /// An Easel's saved document (a live Easel's from memory, an archived one's from the store).
    var easelDocument: (LibraryEaselEntry) async -> EaselDocument? = { _ in nil }
    /// A live Easel's document at once (nil: not in memory, read it with `easelDocument`).
    var liveEaselDocument: (LibraryEaselEntry) -> EaselDocument? = { _ in nil }
}

final class LibraryCard: OverlayCardView {
    let searchBox = ScribbleFieldBox(identifier: "aere.librarySearchField", placeholder: "Search the Library")
    private(set) var tabs: [LibrarySection: LibraryTabButton] = [:]
    let list = LibraryListView(identifier: "aere.libraryList")
    private let emptyLabel = ScribbleLabels.body("", size: 12.5)
    private let noticeLabel = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary, weight: .medium)
    let thumbnails = LibraryThumbnails()
    var actions = LibraryActions()

    // Captures detail pane.
    private let detailPicture: LibraryPictureView
    private let detailTitle = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private let detailInfo = ScribbleLabels.body("", size: 11)
    private(set) var copyButton: ScribbleNSButton!
    private(set) var easelButton: ScribbleNSButton!
    private(set) var revealButton: ScribbleNSButton!
    private(set) var pageButton: ScribbleNSButton!
    private(set) var deleteButton: ScribbleNSButton!
    private let detailBox = FlippedView()

    /// The sections this card shows (an incognito window's card has only Downloads).
    let sections: [LibrarySection]
    private(set) var section: LibrarySection
    /// Everything, and what the search leaves.
    private(set) var content = LibraryContent()
    private(set) var shown = LibraryContent()
    private(set) var searchWords: [String] = []
    private(set) var selectedCaptureID: UUID?
    /// The Delete that is waiting for a second press: "<section>.<id>".
    private(set) var armedKey: String?
    /// The window is private: only its Downloads are listed.
    let isPrivate: Bool
    /// Called with the chosen section when it changes (the window remembers it).
    var onSectionChange: ((LibrarySection) -> Void)?
    private var downloadsProvider: () -> [DownloadItem] = { [] }
    private var downloadsBinding: ObservationLoop?
    private var downloadsSignature = ""
    /// The text of the notice line (tests).
    private(set) var noticeText = ""

    static let width: CGFloat = 720
    static let height: CGFloat = 600
    static let detailHeight: CGFloat = 150

    init(isPrivate: Bool, section: LibrarySection) {
        self.isPrivate = isPrivate
        sections = isPrivate ? [.downloads] : LibrarySection.allCases
        self.section = isPrivate ? .downloads : section
        detailPicture = LibraryPictureView(seed: AereTheme.seed(for: "aere.libraryCaptureDetail.picture"))
        super.init(identifier: "aere.libraryCard", title: "Library")
        searchBox.field.delegate = self
        for section in sections {
            let tab = LibraryTabButton(section: section)
            tab.target = self
            tab.action = #selector(tabPressed(_:))
            tabs[section] = tab
            addSubview(tab)
        }
        ScribbleLabels.identify(emptyLabel, "aere.libraryEmptyLabel")
        emptyLabel.setAccessibilityElement(true)
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.isHidden = true
        ScribbleLabels.identify(noticeLabel, "aere.libraryNotice")
        noticeLabel.setAccessibilityElement(true)
        ScribbleLabels.identify(detailTitle, "aere.libraryCaptureTitle")
        ScribbleLabels.identify(detailInfo, "aere.libraryCaptureInfo")
        ScribbleLabels.identify(detailBox, "aere.libraryCaptureDetail")
        detailBox.setAccessibilityElement(true)
        detailBox.setAccessibilityRole(.group)
        detailBox.isHidden = true
        copyButton = .make("Copy", identifier: "aere.libraryCaptureCopyButton", target: self, action: #selector(copyPressed))
        easelButton = .make("Add to Sketchbook", identifier: "aere.libraryCaptureEaselButton", target: self, action: #selector(easelPressed))
        revealButton = .make("Show in Finder", identifier: "aere.libraryCaptureRevealButton", target: self, action: #selector(revealPressed))
        pageButton = .make("Open Page", identifier: "aere.libraryCapturePageButton", target: self, action: #selector(pagePressed))
        deleteButton = .make("Delete", identifier: "aere.libraryCaptureDeleteButton", target: self, action: #selector(deletePressed))
        [detailPicture, detailTitle, detailInfo, copyButton, easelButton, revealButton, pageButton, deleteButton].forEach(detailBox.addSubview)
        [searchBox, list, emptyLabel, noticeLabel, detailBox].forEach(addSubview)
        tabs[self.section]?.isChosen = true
        onSubmit = { [weak self] in self?.activateFirst() }
        focus(searchBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Called once when the card has left the window.
    var onClosed: (() -> Void)?
    /// Entries deleted from this card (a stored list that was already on its way can't bring them back).
    private(set) var removedIDs: Set<UUID> = []

    override func overlayDidDismiss() {
        downloadsBinding?.cancel()
        downloadsBinding = nil
        onClosed?()
    }

    /// Takes a deleted (or vanished) Easel, Note or capture off the lists.
    func remove(id: UUID) {
        removedIDs.insert(id)
        armedKey = nil
        updateContent { content in
            content.easels.removeAll { $0.id == id }
            content.notes.removeAll { $0.id == id }
            content.highlights.removeAll { $0.id == id }
            content.captures.removeAll { $0.id == id }
            content.readingList.removeAll { $0.id == id }
        }
    }

    // MARK: Content

    var searchText: String { searchBox.field.stringValue }

    /// Gives the card its content (the whole of it: the search filters it again).
    func setContent(_ content: LibraryContent) {
        self.content = content
        if let selected = selectedCaptureID, !content.captures.contains(where: { $0.id == selected }) { selectedCaptureID = nil }
        refresh(resetScroll: false)
    }

    /// Changes the content in place (a stored list arrived, an entry was deleted).
    func updateContent(_ change: (inout LibraryContent) -> Void) {
        var next = content
        change(&next)
        setContent(next)
    }

    /// Follows the window's downloads while the card is open: a new download, progress, a finished one.
    func followDownloads(_ provider: @escaping () -> [DownloadItem]) {
        downloadsProvider = provider
        downloadsBinding = ObservationLoop { [weak self] in self?.downloadsChanged() }
    }

    private func downloadsChanged() {
        let items = downloadsProvider()
        // Read what rows show, so the observation re-runs when any of it changes.
        let signature = items.map { "\($0.id)|\($0.displayName)|\(LibraryFormat.status(of: $0))|\($0.canPause)\($0.canRetry)|\($0.destination?.path ?? "")|\($0.originalFilename ?? "")" }
            .joined(separator: "\n")
        guard signature != downloadsSignature else { return }
        downloadsSignature = signature
        var next = content
        next.downloads = items.map(LibraryDownloadEntry.init(item:))
        content = next
        if window != nil { refresh(resetScroll: false) }
    }

    /// Chooses a section (the window remembers it).
    func select(_ section: LibrarySection) {
        guard sections.contains(section), section != self.section else { return }
        self.section = section
        armedKey = nil
        for (key, tab) in tabs { tab.isChosen = key == section }
        onSectionChange?(section)
        refresh(resetScroll: true)
    }

    @objc private func tabPressed(_ sender: LibraryTabButton) { select(sender.section) }

    @objc func controlTextDidChange(_ obj: Notification) {
        searchWords = LibrarySearch.words(searchText)
        armedKey = nil
        refresh(resetScroll: true)
    }

    /// The text typed or set directly (tests; real key events go through the field).
    func setSearch(_ text: String) {
        searchBox.field.stringValue = text
        searchWords = LibrarySearch.words(text)
        armedKey = nil
        refresh(resetScroll: true)
    }

    func setNotice(_ text: String) {
        noticeText = text
        noticeLabel.stringValue = text
        noticeLabel.setAccessibilityValue(text)
        noticeLabel.toolTip = text
    }

    private func refresh(resetScroll: Bool) {
        shown = content.filtered(by: searchWords)
        for (key, tab) in tabs {
            tab.setCount(shown.total(key))
        }
        needsLayout = true
        updateList(resetScroll: resetScroll)
        updateDetail()
        defer { if window != nil { layoutSubtreeIfNeeded() } }
        let count = shown.total(section)
        emptyLabel.isHidden = count > 0
        if count == 0 {
            emptyLabel.stringValue = content.total(section) == 0 || searchWords.isEmpty
                ? section.emptyMessage
                : "Nothing in \(section.title) matches “\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))”."
            emptyLabel.setAccessibilityValue(emptyLabel.stringValue)
        }
        list.isHidden = count == 0
    }

    // MARK: List

    /// Entries the chosen section shows now.
    var shownCount: Int { shown.total(section) }

    private func updateList(resetScroll: Bool) {
        let style: LibraryListView.Style = section == .captures
            ? .grid(cell: LibraryCaptureCell.size, spacing: 8) : .rows(height: LibraryRowView.height)
        let chosen = section
        list.makeCell = { [weak self] index in self?.makeCell(chosen, index) ?? NSView() }
        list.reload(count: shown.total(section), style: style, resetScroll: resetScroll)
    }

    private func makeCell(_ section: LibrarySection, _ index: Int) -> NSView {
        switch section {
        case .downloads: return downloadRow(shown.downloads[index])
        case .readingList: return readingListRow(shown.readingList[index])
        case .easels: return easelRow(shown.easels[index])
        case .notes: return noteRow(shown.notes[index])
        case .highlights: return highlightRow(shown.highlights, index)
        case .captures: return captureCell(shown.captures[index])
        case .spaces: return spaceRow(shown.spaces[index])
        }
    }

    private func rowID(_ section: LibrarySection, _ id: UUID) -> String { "aere.libraryRow.\(section.rawValue).\(id.uuidString)" }

    private func downloadRow(_ entry: LibraryDownloadEntry) -> NSView {
        let item = entry.item
        var parts: [String] = []
        if item.status == .finished, let destination = item.destination,
           let size = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.size] as? NSNumber {
            parts.append(LibraryFormat.size(size.int64Value))
        }
        parts.append(LibraryFormat.date(item.startedAt))
        parts.append(LibraryFormat.status(of: item))
        let id = item.id.uuidString
        var buttons: [LibraryRowView.ButtonSpec] = []
        switch item.status {
        case .inProgress, .paused:
            // (Decisions 2026-12-13) Pause (running) / Resume (paused) beside Cancel.
            if item.canPause {
                buttons.append(.init(glyph: .pause, identifier: "aere.libraryPauseButton.downloads.\(id)", label: "Pause") { [weak self] in
                    self?.actions.pauseDownload(item)
                })
            } else if item.status == .paused {
                buttons.append(.init(glyph: .play, identifier: "aere.libraryResumeButton.downloads.\(id)", label: "Resume") { [weak self] in
                    self?.actions.resumeDownload(item)
                })
            }
            buttons.append(.init(glyph: .close, identifier: "aere.libraryCancelButton.downloads.\(id)", label: "Cancel Download") { [weak self] in
                self?.actions.cancelDownload(item)
            })
        case .finished:
            if item.originalFilename != nil {
                buttons.append(.init(glyph: .undo, identifier: "aere.library.download.keepOriginal.\(id)", label: "Keep Original Name") { [weak self] in
                    self?.actions.keepOriginalDownloadName(item)
                })
            }
            buttons.append(.init(glyph: .folder, identifier: "aere.libraryRevealButton.downloads.\(id)", label: "Show in Finder") { [weak self] in
                self?.actions.revealDownload(item)
            })
            buttons.append(.init(glyph: .close, identifier: "aere.libraryRemoveButton.downloads.\(id)", label: "Remove from List") { [weak self] in
                self?.actions.removeDownload(item)
            })
        default:
            // (Decisions 2026-12-13) A failed download that can be asked for again offers Try Again.
            if item.canRetry {
                buttons.append(.init(glyph: .reload, identifier: "aere.libraryRetryButton.downloads.\(id)", label: "Try Again") { [weak self] in
                    self?.actions.retryDownload(item)
                })
            }
            buttons.append(.init(glyph: .close, identifier: "aere.libraryRemoveButton.downloads.\(id)", label: "Remove from List") { [weak self] in
                self?.actions.removeDownload(item)
            })
        }
        let row = LibraryRowView(identifier: rowID(.downloads, item.id), title: item.displayName, detail: parts.joined(separator: " · "),
                                 leading: LibraryGlyphView(glyph: .download, seed: AereTheme.seed(for: id)), buttons: buttons,
                                 primaryLabel: "Open")
        row.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.openDownload(item)
        }
        return row
    }

    /// (2026-12-10 round 2) A Reading List item: an unread dot, the title, host · excerpt, a "Saved copy" badge, Mark
    /// Read / Mark Unread and a two-press Delete. The row's value: "unread" / "read", "saved copy" / "no saved copy"
    /// (or "armed").
    private func readingListRow(_ entry: LibraryReadingListEntry) -> NSView {
        let record = entry.record
        let key = "readingList.\(record.id.uuidString)"
        let armed = armedKey == key
        let info = [record.host, record.excerpt].filter { !$0.isEmpty }.joined(separator: " · ")
        let detail = armed ? "Delete “\(record.title)”? Press × again." : (info.isEmpty ? LibraryFormat.date(record.addedAt) : info)
        let id = record.id.uuidString
        let toggle = LibraryRowView.ButtonSpec(glyph: .reader, identifier: "aere.libraryReadButton.readingList.\(id)",
                                               label: entry.isUnread ? "Mark Read" : "Mark Unread") { [weak self] in
            self?.disarm()
            self?.actions.setReadingItemRead(entry, entry.isUnread)
        }
        let delete = LibraryRowView.ButtonSpec(glyph: .close, identifier: "aere.libraryDeleteButton.readingList.\(id)",
                                               label: armed ? "Delete — press again" : "Delete from Reading List") { [weak self] in
            self?.pressDelete(key: key) { self?.actions.deleteReadingItem(entry) }
        }
        let row = LibraryRowView(identifier: rowID(.readingList, record.id), title: record.title, detail: detail,
                                 accessory: entry.hasCopy ? "Saved copy" : "No saved copy",
                                 leading: ReadingListRowMark(unread: entry.isUnread, seed: AereTheme.seed(for: id)),
                                 buttons: [toggle, delete], primaryLabel: "Open")
        row.setAccessibilityValue(armed ? "armed"
                                  : "\(entry.isUnread ? "unread" : "read"), \(entry.hasCopy ? "saved copy" : "no saved copy")")
        row.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.openReadingItem(entry)
        }
        return row
    }

    private func easelRow(_ entry: LibraryEaselEntry) -> NSView {
        let key = "easels.\(entry.id.uuidString)"
        let armed = armedKey == key
        let thumb = EaselThumbView(seed: AereTheme.seed(for: entry.id.uuidString))
        loadPreview(for: entry, into: thumb)
        let detail = armed ? "Delete “\(entry.title)”? Press × again." : "\(entry.spaceName.isEmpty ? "" : "\(entry.spaceName) · ")\(entry.place == .archived ? "Archived " : "Edited ")\(LibraryFormat.date(entry.updatedAt))"
        let delete = LibraryRowView.ButtonSpec(glyph: .close, identifier: "aere.libraryDeleteButton.easels.\(entry.id.uuidString)",
                                               label: armed ? "Delete Sketchbook — press again" : "Delete Sketchbook") { [weak self] in
            self?.pressDelete(key: key) { self?.actions.deleteEasel(entry) }
        }
        let row = LibraryRowView(identifier: rowID(.easels, entry.id), title: entry.title, detail: detail, accessory: entry.place.title,
                                 leading: thumb, buttons: [delete], primaryLabel: entry.place == .archived ? "Restore" : "Open")
        thumb.frame.size = NSSize(width: 64, height: 44)
        row.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.openEasel(entry)
        }
        if armed { row.setAccessibilityValue("armed") }
        return row
    }

    private func loadPreview(for entry: LibraryEaselEntry, into thumb: EaselThumbView) {
        if let cached = thumbnails.cachedPreview(id: entry.id, revision: entry.updatedAt) {
            thumb.setPreview(cached)
            return
        }
        if let document = actions.liveEaselDocument(entry) {
            thumb.setPreview(thumbnails.preview(id: entry.id, revision: entry.updatedAt, document: document))
            return
        }
        let id = entry.id, revision = entry.updatedAt
        Task { [weak self, weak thumb] in
            guard let document = await self?.actions.easelDocument(entry) else { return }
            let preview = await Task.detached(priority: .utility) { EaselPreview(document) }.value
            self?.thumbnails.store(preview: preview, id: id, revision: revision)
            thumb?.setPreview(preview)
        }
    }

    private func noteRow(_ entry: LibraryNoteEntry) -> NSView {
        let key = "notes.\(entry.id.uuidString)"
        let armed = armedKey == key
        let when = "\(entry.place == .archived ? "Archived " : "Edited ")\(LibraryFormat.date(entry.updatedAt))"
        let detail = armed ? "Delete “\(entry.title)”? Press × again."
            : (entry.snippet.isEmpty ? when : entry.snippet)
        let delete = LibraryRowView.ButtonSpec(glyph: .close, identifier: "aere.libraryDeleteButton.notes.\(entry.id.uuidString)",
                                               label: armed ? "Delete Note — press again" : "Delete Note") { [weak self] in
            self?.pressDelete(key: key) { self?.actions.deleteNote(entry) }
        }
        let row = LibraryRowView(identifier: rowID(.notes, entry.id), title: entry.title, detail: detail, accessory: entry.place.title,
                                 leading: LibraryGlyphView(glyph: .note, seed: AereTheme.seed(for: entry.id.uuidString)),
                                 buttons: [delete], primaryLabel: entry.place == .archived ? "Restore" : "Open")
        row.setAccessibilityValue(armed ? "armed" : when)
        row.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.openNote(entry)
        }
        return row
    }

    /// A highlight: the quote, its page (title · host, the first row of each page says so), its note.
    private func highlightRow(_ entries: [LibraryHighlightEntry], _ index: Int) -> NSView {
        let record = entries[index].record
        let key = "highlights.\(record.id.uuidString)"
        let armed = armedKey == key
        let page = record.pageTitle.isEmpty ? record.host : "\(record.pageTitle) · \(record.host)"
        let firstOfPage = index == 0 || entries[index - 1].record.pageKey != record.pageKey
        var detail = firstOfPage ? page : "↳ \(record.host)"
        if !record.note.isEmpty { detail += " · \(record.note.split(whereSeparator: \.isNewline).joined(separator: " "))" }
        if armed { detail = "Delete this highlight? Press × again." }
        let delete = LibraryRowView.ButtonSpec(glyph: .close, identifier: "aere.libraryDeleteButton.highlights.\(record.id.uuidString)",
                                               label: armed ? "Delete Highlight — press again" : "Delete Highlight") { [weak self] in
            self?.pressDelete(key: key) { self?.actions.deleteHighlight(record) }
        }
        let row = LibraryRowView(identifier: rowID(.highlights, record.id), title: "“\(record.oneLine)”", detail: detail,
                                 accessory: LibraryFormat.date(record.createdAt), leading: HighlightDotView(color: record.color),
                                 buttons: [delete], primaryLabel: "Open")
        row.setAccessibilityValue(armed ? "armed" : record.pageKey)
        row.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.openHighlight(record)
        }
        return row
    }

    private func spaceRow(_ entry: LibrarySpaceEntry) -> NSView {
        let counts = "\(entry.pinned) pinned · \(entry.today) in Today"
        let row = LibraryRowView(identifier: rowID(.spaces, entry.id), title: entry.name, detail: counts,
                                 accessory: entry.isCurrent ? "Current" : nil,
                                 leading: LibrarySpaceDot(theme: entry.theme, color: entry.color, icon: entry.icon), buttons: [], primaryLabel: "Switch to Space")
        row.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.switchToSpace(entry)
        }
        return row
    }

    private func captureCell(_ entry: LibraryCaptureEntry) -> NSView {
        let record = entry.record
        let cell = LibraryCaptureCell(record: record)
        cell.isSelected = record.id == selectedCaptureID
        let file = actions.captureFile(record)
        if let image = thumbnails.picture(at: file, maxPixel: LibraryThumbnails.thumbnailPixels, completion: { [weak cell] image in
            cell?.picture.image = image
        }) {
            cell.picture.image = image
        }
        cell.onSelect = { [weak self] in self?.selectCapture(record.id) }
        return cell
    }

    // MARK: Actions

    func disarm() {
        guard armedKey != nil else { return }
        armedKey = nil
        list.refreshVisible()
        deleteButton.title = "Delete"
        deleteButton.setAccessibilityValue(nil)
        needsLayout = true
    }

    /// The first press arms, the second (same key) runs `confirm`.
    private func pressDelete(key: String, confirm: () -> Void) {
        if armedKey == key {
            armedKey = nil
            confirm()
        } else {
            armedKey = key
            list.refreshVisible()
        }
    }

    /// Return in the search field: opens the first match of the chosen section (selects the first capture).
    func activateFirst() {
        switch section {
        case .downloads:
            if let item = shown.downloads.first?.item, item.status == .finished { actions.openDownload(item) }
        case .readingList: if let entry = shown.readingList.first { actions.openReadingItem(entry) }
        case .easels: if let entry = shown.easels.first { actions.openEasel(entry) }
        case .notes: if let entry = shown.notes.first { actions.openNote(entry) }
        case .highlights: if let entry = shown.highlights.first { actions.openHighlight(entry.record) }
        case .captures: if let entry = shown.captures.first { selectCapture(entry.id) }
        case .spaces: if let entry = shown.spaces.first { actions.switchToSpace(entry) }
        }
    }

    // MARK: Captures detail

    var selectedCapture: CaptureRecord? {
        let id = selectedCaptureID ?? shown.captures.first?.id
        return shown.captures.first { $0.id == id }?.record
    }

    func selectCapture(_ id: UUID) {
        guard shown.captures.contains(where: { $0.id == id }) else { return }
        guard selectedCaptureID != id else { return }
        selectedCaptureID = id
        armedKey = nil
        list.refreshVisible()
        updateDetail()
    }

    private func updateDetail() {
        guard section == .captures, let record = selectedCapture else {
            detailBox.isHidden = true
            needsLayout = true
            return
        }
        detailBox.isHidden = false
        selectedCaptureID = record.id
        detailTitle.stringValue = record.title.isEmpty ? "Capture" : record.title
        detailTitle.toolTip = detailTitle.stringValue
        let host = record.sourceURL.flatMap(URL.init(string:))?.host() ?? ""
        detailInfo.stringValue = "\(record.pixelWidth) × \(record.pixelHeight) px · \(record.kind == .page ? "Whole page" : "Region") · "
            + "\(LibraryFormat.size(Int64(record.byteCount))) · \(LibraryFormat.date(record.date))\(host.isEmpty ? "" : " · \(host)")"
        detailInfo.toolTip = detailInfo.stringValue
        detailInfo.setAccessibilityValue(detailInfo.stringValue)
        detailBox.setAccessibilityValue(record.id.uuidString)
        pageButton.isEnabled = record.sourceURL.flatMap(URL.init(string:)) != nil
        easelButton.isEnabled = !isPrivate
        let armed = armedKey == "captures.\(record.id.uuidString)"
        deleteButton.title = armed ? "Delete? Press again" : "Delete"
        deleteButton.setAccessibilityValue(armed ? "armed" : nil)
        let file = actions.captureFile(record)
        detailPicture.image = thumbnails.picture(at: file, maxPixel: LibraryThumbnails.detailPixels) { [weak self] image in
            guard self?.selectedCaptureID == record.id else { return }
            self?.detailPicture.image = image
        }
        needsLayout = true
    }

    @objc private func copyPressed() { if let record = selectedCapture { actions.copyCapture(record) } }
    @objc private func easelPressed() { if let record = selectedCapture { actions.addCaptureToEasel(record) } }
    @objc private func revealPressed() { if let record = selectedCapture { actions.revealCapture(record) } }
    @objc private func pagePressed() { if let record = selectedCapture { actions.openCapturePage(record) } }
    @objc private func deletePressed() {
        guard let record = selectedCapture else { return }
        pressDelete(key: "captures.\(record.id.uuidString)") { actions.deleteCapture(record) }
        updateDetail()
    }

    // MARK: Layout

    /// Widths for the section tabs that together fill `available` and never pass it: a tab whose title and count need
    /// more than an equal share gets what it needs, and the others share what is left equally. (A longer title such as
    /// "Sketchbooks" used to widen its own tab and push the last one, Spaces, out of the card.) If even the needed
    /// widths don't fit, every tab gives up the same fraction of its need.
    static func tabWidths(fitted: [CGFloat], available: CGFloat) -> [CGFloat] {
        guard !fitted.isEmpty, available > 0 else { return fitted.map { _ in 0 } }
        let needed = fitted.reduce(0, +)
        if needed >= available { return fitted.map { floor($0 * available / needed) } }
        var widths = fitted
        var flexible = Set(fitted.indices)
        var left = available
        while !flexible.isEmpty {
            let share = left / CGFloat(flexible.count)
            let wide = flexible.filter { fitted[$0] > share }
            if wide.isEmpty {
                for index in flexible { widths[index] = share }
                break
            }
            for index in wide {
                widths[index] = fitted[index]
                left -= fitted[index]
                flexible.remove(index)
            }
        }
        return widths
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        NSSize(width: min(Self.width, maxWidth), height: Self.height)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        // Tabs: equal widths, but never narrower than the title and count need.
        let gap: CGFloat = 4
        let tabList = sections.compactMap { tabs[$0] }
        let fitted = tabList.map(\.preferredWidth)
        let available = r.width - gap * CGFloat(max(0, tabList.count - 1))
        let widths = Self.tabWidths(fitted: fitted, available: available)
        var x = r.minX
        for (tab, width) in zip(tabList, widths) {
            tab.frame = NSRect(x: x, y: r.minY, width: width, height: 38)
            x += width + gap
        }
        var y = r.minY + 38 + 10
        searchBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
        y += 38 + 10
        let noticeHeight: CGFloat = 18
        let detailVisible = !detailBox.isHidden
        let bottom = r.maxY - noticeHeight - 6
        let detailTop = detailVisible ? bottom - Self.detailHeight : bottom
        list.frame = NSRect(x: r.minX - 6, y: y, width: r.width + 12, height: max(0, detailTop - (detailVisible ? 8 : 0) - y))
        emptyLabel.frame = NSRect(x: r.minX, y: y + 6, width: r.width, height: 36)
        detailBox.frame = NSRect(x: r.minX, y: detailTop, width: r.width, height: detailVisible ? Self.detailHeight : 0)
        noticeLabel.frame = NSRect(x: r.minX, y: r.maxY - noticeHeight, width: r.width, height: noticeHeight)
        if detailVisible { layoutDetail() }
    }

    private func layoutDetail() {
        let w = detailBox.bounds.width
        detailPicture.frame = NSRect(x: 0, y: 6, width: 156, height: 108)
        let left: CGFloat = 156 + 14
        let textWidth = max(0, w - left)
        detailTitle.frame = NSRect(x: left, y: 8, width: textWidth, height: 18)
        detailInfo.frame = NSRect(x: left, y: 28, width: textWidth, height: 16)
        let buttons = [copyButton!, easelButton!, revealButton!, pageButton!, deleteButton!]
        var x = left
        var y: CGFloat = 60
        for button in buttons {
            let size = button.intrinsicContentSize
            if x + size.width > w, x > left {
                x = left
                y += size.height + 6
            }
            button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + 8
        }
    }
}
