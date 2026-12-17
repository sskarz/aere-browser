//
//  LibraryCard.swift
//  Aere Browser
//
//  (2026-12-14, Library drawer; owner-approved design) The Library as a drawer over the sidebar's column
//  (`aere.libraryCard`, ⇧⌘L, Window ▸ Library, the Command Bar's "Library", the footer's Library button). It replaced
//  the floating M14 Library card. A paper panel about 470 pt wide, 8 pt from the window's edges, 2.5 pt ink border and
//  the checker shadow of every Aere card:
//  - LEFT an 84 pt icon rail (a slightly darker paper, a hairline on its right): the six sections stacked and centred
//    (`aere.library.section.<name>`: Downloads, History, Notes, Sketchbooks, Captures, Artifacts), each a 22 pt Scribble glyph
//    over a small label; a red hand-drawn loop round the chosen one; the back arrow at the bottom closes
//    (`aere.library.close`).
//  - RIGHT the pane: a big title (21 pt heavy) with a short red ink wave under it, a one-line subtitle, History's filter
//    (Everything / Tabs put away / Pages visited, `aere.library.historyFilter.<raw>`), a search field
//    ("Search <Section>…", `aere.librarySearchField`, filters the section), the list (`aere.libraryList`: rows
//    `aere.libraryRow.<section>.<id>`, headings `aere.library.header.<slug>`), the Captures detail pane
//    (`aere.libraryCaptureDetail`) and a footer line (`aere.libraryNotice`; Downloads: "Click to open · drag a file
//    anywhere", Open folder `aere.library.openDownloadsFolder`, Clear `aere.library.clearDownloads`).
//
//  Sections:
//  - Downloads: a file-type tag, the name, "size · Done · time", grouped Today / Earlier. A click on a finished row opens
//    the file with its default app (like Chrome); the folder button shows it in Finder; a running row keeps Pause /
//    Cancel and a red progress line and isn't clickable; right-click: Open, Show in Finder, Copy Download Link, Remove
//    from List; a finished row drags out to Finder as the file.
//  - History: the archive merged in (owner's call 2026-12-14): "Tabs you put away · kept 30 days" first (favicon with a
//    tiny archive box, the Space on the right, a Restore pill while pointed at), then the pages visited by day, the
//    time on the right; a click opens the page in a new tab.
//  - Notes: cards (bold title, first line, "Space · date"); Sketchbooks: two columns of tiles with the drawing;
//    Captures: three columns of thumbnails with the detail pane's Copy, Add to Sketchbook, Show in Finder, Open Page,
//    Delete.
//  - Artifacts (agent experience PR C): what agents made, by project (the chats outside projects last); a click opens
//    the artifact's tab; right-click: Open, Open in Tab, Delete artifact…
//  Incognito windows list Downloads only (their own).
//
//  The drawer never reads a store or deletes anything itself: `LibraryCommands.swift` hands it content and runs the
//  actions it asks for. It builds only the rows in view (`LibraryListView`), decodes pictures off the main actor, and
//  ticks nothing while idle. Motion is in `LibraryDrawerMotion.swift`.
//
//  Create (2026-12-15, owner: "why can i not make a new sketchbook here"): Notes, Sketchbooks and Captures have a small
//  pill on the title row, right-aligned ("＋ New Note", "＋ New Sketchbook", "＋ New Capture"; `aere.library.new.<section>`).
//  When the section has nothing at all the same pill sits centred under the empty line instead ("No notes yet."), once
//  the stored lists have arrived (`hasStoredContent`): until then it keeps its place on the title row with no line. A
//  search that matches nothing keeps it on the title row. The window makes the item in the current Space and closes the
//  drawer (New Capture closes it and starts Capture Region). Downloads and History have none; neither has a private
//  window (it lists Downloads only).
//
//  Delete (Sketchbooks, Notes, Captures) takes two presses on the same button: the first arms it (the row says "Delete
//  “name”? Press × again", the value is "armed"), the second deletes. Anything else disarms it.
//

import AppKit
import Foundation
import SwiftUI

/// What the Library asks of its window. Each closure is optional so a test drawer can run without a window.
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
    /// (2026-12-14) Copy Download Link, Open folder, Clear (the finished, cancelled and failed ones).
    var copyDownloadLink: (DownloadItem) -> Void = { _ in }
    var openDownloadsFolder: () -> Void = {}
    var clearDownloads: () -> Void = {}
    /// Finished downloads the drawer showed (the footer button's red dot goes).
    var markDownloadsSeen: ([UUID]) -> Void = { _ in }
    /// (2026-12-14) History: restore a tab put away to its Space, open a visited page, clear the archive.
    var restoreArchived: (LibraryArchivedEntry) -> Void = { _ in }
    var openVisit: (LibraryVisitEntry) -> Void = { _ in }
    var clearArchive: () -> Void = {}
    /// A page's icon if it is known (memory only).
    var favicon: (URL?) -> NSImage? = { _ in nil }
    var openEasel: (LibraryEaselEntry) -> Void = { _ in }
    var deleteEasel: (LibraryEaselEntry) -> Void = { _ in }
    var openNote: (LibraryNoteEntry) -> Void = { _ in }
    /// (2026-12-15) The create pill: a new Note / Sketchbook in the current Space, or Capture Region.
    var create: (LibrarySection) -> Void = { _ in }
    var deleteNote: (LibraryNoteEntry) -> Void = { _ in }
    var copyCapture: (CaptureRecord) -> Void = { _ in }
    var addCaptureToEasel: (CaptureRecord) -> Void = { _ in }
    var revealCapture: (CaptureRecord) -> Void = { _ in }
    var openCapturePage: (CaptureRecord) -> Void = { _ in }
    var deleteCapture: (CaptureRecord) -> Void = { _ in }
    /// (Agent experience PR C) Open an artifact, its right-click menu, its thumbnail.
    var openArtifact: (LibraryArtifactEntry) -> Void = { _ in }
    var artifactMenu: (LibraryArtifactEntry) -> NSMenu? = { _ in nil }
    var artifactPicture: (LibraryArtifactEntry) -> NSImage? = { _ in nil }
    /// The picture file of a capture.
    var captureFile: (CaptureRecord) -> URL = { _ in URL(fileURLWithPath: "/dev/null") }
    /// An Easel's saved document (a live Easel's from memory, an archived one's from the store).
    var easelDocument: (LibraryEaselEntry) async -> EaselDocument? = { _ in nil }
    /// A live Easel's document at once (nil: not in memory, read it with `easelDocument`).
    var liveEaselDocument: (LibraryEaselEntry) -> EaselDocument? = { _ in nil }
}

/// One line of a row-style section's list.
enum LibraryListItem {
    case header(title: String, slug: String)
    case download(LibraryDownloadEntry)
    case archived(LibraryArchivedEntry)
    case visit(LibraryVisitEntry)
    case note(LibraryNoteEntry)
    case artifact(LibraryArtifactEntry)

    var height: CGFloat {
        switch self {
        case .header: LibraryHeaderCell.height
        case .download: 58
        case .archived: 52
        case .visit: 48
        case .note: LibraryNoteCardCell.height
        case .artifact: LibraryRowView.height
        }
    }
}

final class LibraryCard: OverlayCardView {
    let searchBox = ScribbleFieldBox(identifier: "aere.librarySearchField", placeholder: "Search Downloads…")
    let rail = LibraryRailView()
    private(set) var tabs: [LibrarySection: LibraryTabButton] = [:]
    let list = LibraryListView(identifier: "aere.libraryList")
    private let subtitleLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary, weight: .medium)
    let wave = InkLayerView()
    private(set) var waveShape: CAShapeLayer!
    let historyFilter = LibraryFilterControl()
    private let emptyLabel = ScribbleLabels.body("", size: 12.5)
    private let noticeLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary, weight: .medium)
    let openFolderLink = LibraryLinkButton(title: "Open folder", identifier: "aere.library.openDownloadsFolder")
    let clearDownloadsLink = LibraryLinkButton(title: "Clear", identifier: "aere.library.clearDownloads")
    let clearArchiveLink = LibraryLinkButton(title: "Clear put-away tabs", identifier: "aere.library.clearArchive")
    /// (2026-12-15) "＋ New Note" / "＋ New Sketchbook" / "＋ New Capture": on the title row, or centred under the empty line.
    private(set) var createButton: ScribbleNSButton!
    /// The section has nothing at all and the create pill sits under the empty line.
    private(set) var showsEmptyCreate = false
    /// The stored lists (captures, archived Notes and Sketchbooks, history) are in `content`, so a section with nothing in
    /// it really is empty. The window sets it just before it merges them; a private window has none to wait for.
    var hasStoredContent: Bool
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

    /// The sections this drawer shows (an incognito window's has only Downloads).
    let sections: [LibrarySection]
    private(set) var section: LibrarySection
    /// History's filter.
    private(set) var filter: LibraryHistoryFilter = .everything
    /// Everything, and what the search leaves.
    private(set) var content = LibraryContent()
    private(set) var shown = LibraryContent()
    /// The chosen section's lines (row-style sections; grids list `shown` directly).
    private(set) var items: [LibraryListItem] = []
    private(set) var searchWords: [String] = []
    private(set) var selectedCaptureID: UUID?
    /// The Delete that is waiting for a second press: "<section>.<id>".
    private(set) var armedKey: String?
    /// The window is private: only its Downloads are listed.
    let isPrivate: Bool
    /// Called with the chosen section when it changes (the window remembers it).
    var onSectionChange: ((LibrarySection) -> Void)?
    /// The archive is kept this long (History's heading says so).
    var archiveRetention: TimeInterval = ArchivePolicy.retention
    private var downloadsProvider: () -> [DownloadItem] = { [] }
    private var downloadsBinding: ObservationLoop?
    private var downloadsSignature = ""
    private var artifactsObserver: (any NSObjectProtocol)?
    private var downloadsStructure = ""
    /// The text of the notice line (tests).
    private(set) var noticeText = ""

    // Motion (LibraryDrawerMotion.swift).
    /// The sidebar's tab list, which turns away like a page while the drawer opens (nil: nothing to lift).
    var pageSource: (() -> NSView?)?
    /// The drawer opens from the window's right edge (a sidebar on the right).
    var opensFromTrailingEdge = false
    var pageLift: LibraryPageLiftView?
    var liftedList: NSView?
    var motionRun: LibraryDrawerRun?
    enum Motion { case none, `in`, out, reducedIn, reducedOut }
    /// The last entrance / exit and how it ran (tests).
    var lastMotion = Motion.none
    var entrancesPlayed = 0
    var exitsPlayed = 0
    var switchesPlayed = 0
    var isMoving: Bool { motionRun != nil }

    static let width: CGFloat = 470
    static let inset: CGFloat = 8
    static let detailHeight: CGFloat = 148

    init(isPrivate: Bool, section: LibrarySection) {
        self.isPrivate = isPrivate
        hasStoredContent = isPrivate
        sections = isPrivate ? [.downloads] : LibrarySection.allCases
        self.section = isPrivate ? .downloads : (LibrarySection.allCases.contains(section) ? section : .downloads)
        detailPicture = LibraryPictureView(seed: AereTheme.seed(for: "aere.libraryCaptureDetail.picture"))
        super.init(identifier: "aere.libraryCard", title: "Library")
        setAccessibilityLabel("Library")
        titleLabel.font = AereTheme.nsBodyFont(size: 21, weight: .heavy)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        ScribbleLabels.identify(titleLabel, "aere.library.title")
        ScribbleLabels.identify(subtitleLabel, "aere.library.subtitle")
        searchBox.field.delegate = self
        var railTabs: [LibraryTabButton] = []
        for section in sections {
            let tab = LibraryTabButton(section: section)
            tab.target = self
            tab.action = #selector(tabPressed(_:))
            tabs[section] = tab
            railTabs.append(tab)
        }
        rail.setTabs(railTabs)
        rail.closeButton.target = self
        rail.closeButton.action = #selector(closePressed)
        waveShape = wave.addShape(.accent, width: AereTheme.marker)
        historyFilter.onChange = { [weak self] filter in self?.setFilter(filter) }
        ScribbleLabels.identify(emptyLabel, "aere.libraryEmptyLabel")
        emptyLabel.setAccessibilityElement(true)
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.cell?.wraps = true
        emptyLabel.isHidden = true
        ScribbleLabels.identify(noticeLabel, "aere.libraryNotice")
        noticeLabel.setAccessibilityElement(true)
        noticeLabel.lineBreakMode = .byTruncatingTail
        openFolderLink.target = self
        openFolderLink.action = #selector(openFolderPressed)
        clearDownloadsLink.target = self
        clearDownloadsLink.action = #selector(clearDownloadsPressed)
        clearArchiveLink.target = self
        clearArchiveLink.action = #selector(clearArchivePressed)
        ScribbleLabels.identify(detailTitle, "aere.libraryCaptureTitle")
        ScribbleLabels.identify(detailInfo, "aere.libraryCaptureInfo")
        ScribbleLabels.identify(detailBox, "aere.libraryCaptureDetail")
        detailInfo.lineBreakMode = .byWordWrapping
        detailInfo.maximumNumberOfLines = 2
        detailBox.setAccessibilityElement(true)
        detailBox.setAccessibilityRole(.group)
        detailBox.isHidden = true
        copyButton = .make("Copy", identifier: "aere.libraryCaptureCopyButton", target: self, action: #selector(copyPressed))
        easelButton = .make("Add to Sketchbook", identifier: "aere.libraryCaptureEaselButton", target: self, action: #selector(easelPressed))
        revealButton = .make("Show in Finder", identifier: "aere.libraryCaptureRevealButton", target: self, action: #selector(revealPressed))
        pageButton = .make("Open Page", identifier: "aere.libraryCapturePageButton", target: self, action: #selector(pagePressed))
        deleteButton = .make("Delete", identifier: "aere.libraryCaptureDeleteButton", target: self, action: #selector(deletePressed))
        for button in [copyButton!, easelButton!, revealButton!, pageButton!, deleteButton!] { button.titleSize = 11.5 }
        createButton = .make("", identifier: "aere.library.new", target: self, action: #selector(createPressed))
        createButton.titleSize = 11.5
        [detailPicture, detailTitle, detailInfo, copyButton, easelButton, revealButton, pageButton, deleteButton].forEach(detailBox.addSubview)
        [rail, wave, subtitleLabel, historyFilter, searchBox, list, emptyLabel, detailBox, noticeLabel, openFolderLink,
         clearDownloadsLink, clearArchiveLink, createButton].forEach(addSubview)
        tabs[self.section]?.isChosen = true
        applySectionChrome()
        onSubmit = { [weak self] in self?.activateFirst() }
        focus(searchBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The rail's sections, top to bottom.
    var railTabs: [LibraryTabButton] { rail.tabs }

    /// Called once when the drawer has started leaving the window.
    var onClosed: (() -> Void)?
    /// Entries deleted from this drawer (a stored list that was already on its way can't bring them back).
    private(set) var removedIDs: Set<UUID> = []

    override func overlayDidDismiss() {
        downloadsBinding?.cancel()
        downloadsBinding = nil
        if let artifactsObserver { NotificationCenter.default.removeObserver(artifactsObserver) }
        artifactsObserver = nil
        onClosed?()
    }

    override var entryScale: CGFloat { 1 }

    /// Takes a deleted (restored, or vanished) entry off the lists.
    func remove(id: UUID) {
        removedIDs.insert(id)
        armedKey = nil
        updateContent { content in
            content.easels.removeAll { $0.id == id }
            content.notes.removeAll { $0.id == id }
            content.captures.removeAll { $0.id == id }
            content.archived.removeAll { $0.id == id }
            content.artifacts.removeAll { $0.id == id }
        }
    }

    /// Undo: it may be listed again (the owner reads the lists again).
    func putBack(id: UUID) {
        guard removedIDs.remove(id) != nil else { return }
        setNotice("")
    }

    @objc private func closePressed() { onCancel?() }

    // MARK: Content

    var searchText: String { searchBox.field.stringValue }

    /// Gives the drawer its content (the whole of it: the search filters it again).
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

    /// Follows the window's downloads while the drawer is open: a new download, progress, a finished one.
    func followDownloads(_ provider: @escaping () -> [DownloadItem]) {
        downloadsProvider = provider
        downloadsBinding = ObservationLoop { [weak self] in self?.downloadsChanged() }
    }

    /// (PR C) Follows the profile's artifacts while the drawer is open: one made, updated, renamed or deleted.
    func followArtifacts(_ provider: @escaping () -> [LibraryArtifactEntry]) {
        artifactsObserver = NotificationCenter.default.addObserver(forName: AereArtifacts.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPrivate else { return }
                let next = provider()
                if next != self.content.artifacts { self.updateContent { $0.artifacts = next } }
            }
        }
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
        // (Review) Progress alone updates the rows in place: rebuilding every cell on each tick lost a click, a drag
        // or a hover on another row. A new, finished or removed download (or another state) rebuilds the list. The
        // rows' shape is noted even before the drawer is in its window (the list it builds then shows this content).
        let structure = items.map { "\($0.id)|\($0.displayName)|\($0.status)|\($0.canPause)\($0.canRetry)|\($0.destination?.path ?? "")" }
            .joined(separator: "\n")
        let sameRows = structure == downloadsStructure
        downloadsStructure = structure
        guard window != nil else { return }
        if section == .downloads {
            if sameRows { updateDownloadRowsInPlace(items) } else { refresh(resetScroll: false) }
        } else if !sameRows {
            shown = content.filtered(by: searchWords)
            for (key, tab) in tabs { tab.setCount(shown.total(key)) }
        }
    }

    private func updateDownloadRowsInPlace(_ items: [DownloadItem]) {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for cell in list.cellsInOrder {
            guard let row = cell as? LibraryRowView, let raw = row.identifier?.rawValue,
                  raw.hasPrefix("aere.libraryRow.downloads."),
                  let id = UUID(uuidString: String(raw.dropFirst("aere.libraryRow.downloads.".count))), let item = byID[id] else { continue }
            row.detailLabel.stringValue = Self.downloadDetail(item)
            if item.status == .inProgress { row.progressLine = max(0, item.progress) }
            row.setAccessibilityValue(LibraryFormat.status(of: item))
        }
    }

    /// (Review) Seeing Downloads clears the footer's red dot, also when the drawer opens on it (the first content
    /// arrives before the drawer is in the window) and in a private window, where nothing refreshes afterwards.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        markShownDownloadsSeen()
    }

    private func markShownDownloadsSeen() {
        guard section == .downloads, window != nil else { return }
        let finished = shown.downloads.filter { $0.item.status == .finished }.map(\.id)
        if !finished.isEmpty { actions.markDownloadsSeen(finished) }
    }

    /// Chooses a section (the window remembers it).
    func select(_ section: LibrarySection) {
        guard sections.contains(section), section != self.section else { return }
        self.section = section
        armedKey = nil
        for (key, tab) in tabs { tab.isChosen = key == section }
        onSectionChange?(section)
        applySectionChrome()
        refresh(resetScroll: true)
        rail.needsLayout = true
        rail.layoutSubtreeIfNeeded()
        playSwitch()
    }

    /// History's filter (the window may open History on "Tabs put away").
    func setFilter(_ filter: LibraryHistoryFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        historyFilter.set(filter)
        armedKey = nil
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
        noticeLabel.stringValue = text.isEmpty ? footerHint : text
        noticeLabel.setAccessibilityValue(text)
        noticeLabel.toolTip = noticeLabel.stringValue
    }

    /// The footer's quiet line when there is no notice.
    private var footerHint: String {
        switch section {
        case .downloads: "Click to open · drag a file anywhere"
        case .history: "Click a page to open it in a new tab"
        case .notes, .easels, .artifacts: "Click to open"
        case .captures: "Click a capture to see it larger"
        }
    }

    /// Title, subtitle, search placeholder, filter and footer for the chosen section.
    private func applySectionChrome() {
        titleLabel.stringValue = section.title
        subtitleLabel.stringValue = isPrivate && section == .downloads ? "Files saved from this private window" : section.subtitle
        let placeholder = "Search \(section.title)…"
        searchBox.field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: AereTheme.nsBodyFont(size: 14), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        searchBox.field.setAccessibilityLabel(placeholder)
        historyFilter.isHidden = section != .history
        openFolderLink.isHidden = section != .downloads
        clearDownloadsLink.isHidden = section != .downloads
        clearArchiveLink.isHidden = section != .history || filter == .visited
        if let create = isPrivate ? nil : section.createTitle {
            let identifier = "aere.library.new.\(section.rawValue)"
            createButton.title = "＋ \(create)"
            createButton.seed = AereTheme.seed(for: identifier)
            ScribbleLabels.identify(createButton, identifier, label: create)
            createButton.toolTip = create
            createButton.isHidden = false
        } else {
            ScribbleLabels.identify(createButton, "aere.library.new", label: "New")
            createButton.isHidden = true
        }
        if noticeText.isEmpty { setNotice("") }
        needsLayout = true
        needsDisplay = true
    }

    private func refresh(resetScroll: Bool) {
        shown = content.filtered(by: searchWords)
        for (key, tab) in tabs { tab.setCount(shown.total(key)) }
        clearArchiveLink.isHidden = section != .history || filter == .visited || !content.archived.contains { $0.record.kind == "tab" }
        clearDownloadsLink.isHidden = section != .downloads || !content.downloads.contains { !$0.item.status.isActive }
        items = Self.items(for: section, shown: shown, filter: filter, retention: archiveRetention)
        needsLayout = true
        updateList(resetScroll: resetScroll)
        updateDetail()
        defer { if window != nil { layoutSubtreeIfNeeded() } }
        let count = shownCount
        emptyLabel.isHidden = count > 0
        showsEmptyCreate = false
        if count == 0 {
            let typed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !searchWords.isEmpty, content.total(section) > 0 {
                emptyLabel.stringValue = "Nothing in \(section.title) matches “\(typed)”."
            } else if section == .history, filter == .away {
                emptyLabel.stringValue = "No tabs put away. Today tabs you leave alone, and closed Sketchbooks and Notes, move here."
            } else {
                emptyLabel.stringValue = section.emptyMessage
                // (Review) Not known to be empty before the stored lists are in: no "No … yet" that a capture then replaces,
                // and the pill doesn't jump from under it to the title row while the drawer opens.
                let isKnownEmpty = hasStoredContent || section == .downloads
                emptyLabel.isHidden = !isKnownEmpty
                showsEmptyCreate = isKnownEmpty && !createButton.isHidden
            }
            emptyLabel.setAccessibilityValue(emptyLabel.stringValue)
        }
        emptyLabel.alignment = showsEmptyCreate ? .center : .natural
        list.isHidden = count == 0
        markShownDownloadsSeen()
    }

    /// The lines a row-style section lists (Downloads grouped Today / Earlier; History's archive then its days).
    static func items(for section: LibrarySection, shown: LibraryContent, filter: LibraryHistoryFilter,
                      retention: TimeInterval, now: Date = Date()) -> [LibraryListItem] {
        var items: [LibraryListItem] = []
        switch section {
        case .downloads:
            let calendar = Calendar.current
            let today = shown.downloads.filter { calendar.isDate($0.item.startedAt, inSameDayAs: now) }
            let earlier = shown.downloads.filter { !calendar.isDate($0.item.startedAt, inSameDayAs: now) }
            if !today.isEmpty { items.append(.header(title: "Today", slug: "today")) }
            items += today.map(LibraryListItem.download)
            if !earlier.isEmpty { items.append(.header(title: "Earlier", slug: "earlier")) }
            items += earlier.map(LibraryListItem.download)
        case .history:
            if filter != .visited, !shown.archived.isEmpty {
                let days = Int((retention / 86_400).rounded())
                items.append(.header(title: "Tabs you put away · kept \(days) days", slug: "away"))
                items += shown.archived.map(LibraryListItem.archived)
            }
            if filter != .away {
                var day = ""
                for visit in shown.visits {
                    let heading = LibraryFormat.day(visit.hit.lastVisitAt, now: now)
                    if heading != day {
                        day = heading
                        items.append(.header(title: heading, slug: "day." + heading.lowercased().replacingOccurrences(of: " ", with: "-")
                            .replacingOccurrences(of: ",", with: "")))
                    }
                    items.append(.visit(visit))
                }
            }
        case .notes:
            items = shown.notes.map(LibraryListItem.note)
        case .artifacts:
            // (PR C) By project, the latest change first; the chats outside projects last.
            for group in LibraryArtifactEntry.grouped(shown.artifacts) {
                items.append(.header(title: group.name, slug: "artifacts." + (group.projectID?.uuidString ?? "chats")))
                items += group.entries.map(LibraryListItem.artifact)
            }
        case .easels, .captures:
            break
        }
        return items
    }

    // MARK: List

    /// Entries the chosen section shows now (headings not counted).
    var shownCount: Int {
        switch section {
        case .easels: shown.easels.count
        case .captures: shown.captures.count
        default: items.filter { if case .header = $0 { false } else { true } }.count
        }
    }

    private func updateList(resetScroll: Bool) {
        let style: LibraryListView.Style
        let count: Int
        switch section {
        case .easels:
            style = .grid(columns: 2, height: LibrarySketchTile.height, spacing: 10)
            count = shown.easels.count
        case .captures:
            style = .grid(columns: 3, height: LibraryCaptureCell.height, spacing: 8)
            count = shown.captures.count
        default:
            style = .rows(heights: items.map(\.height))
            count = items.count
        }
        let chosen = section
        list.makeCell = { [weak self] index in self?.makeCell(chosen, index) ?? NSView() }
        list.reload(count: count, style: style, resetScroll: resetScroll)
    }

    private func makeCell(_ section: LibrarySection, _ index: Int) -> NSView {
        switch section {
        case .easels: return easelTile(shown.easels[index])
        case .captures: return captureCell(shown.captures[index])
        default:
            guard items.indices.contains(index) else { return NSView() }
            switch items[index] {
            case .header(let title, let slug): return LibraryHeaderCell(title: title, identifier: "aere.library.header.\(slug)")
            case .download(let entry): return downloadRow(entry)
            case .archived(let entry): return archivedRow(entry)
            case .visit(let entry): return visitRow(entry)
            case .note(let entry): return noteCard(entry)
            case .artifact(let entry): return artifactRow(entry)
            }
        }
    }

    private func rowID(_ section: LibrarySection, _ id: UUID) -> String { "aere.libraryRow.\(section.rawValue).\(id.uuidString)" }

    /// "1.2 MB · Done · 3:42 PM" (finished), "Downloading 42 % · 3:42 PM" (running).
    static func downloadDetail(_ item: DownloadItem, now: Date = Date()) -> String {
        var parts: [String] = []
        if item.status == .finished, let destination = item.destination,
           let size = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.size] as? NSNumber {
            parts.append(LibraryFormat.size(size.int64Value))
        }
        parts.append(LibraryFormat.state(of: item))
        parts.append(LibraryFormat.time(item.startedAt, now: now))
        return parts.joined(separator: " · ")
    }

    private func downloadRow(_ entry: LibraryDownloadEntry) -> NSView {
        let item = entry.item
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
        let finished = item.status == .finished
        let row = LibraryRowView(identifier: rowID(.downloads, item.id), title: item.displayName, detail: Self.downloadDetail(item),
                                 leading: FileTypeTagView(fileName: item.displayName, seed: AereTheme.seed(for: id)), buttons: buttons,
                                 primaryLabel: finished ? "Open" : "")
        if item.status == .inProgress {
            row.progressLine = max(0, item.progress)
        }
        row.isInert = !finished
        if finished {
            row.onPrimary = { [weak self] in
                self?.disarm()
                self?.actions.openDownload(item)
            }
            row.dragFileURL = item.destination
        }
        row.contextMenu = { [weak self] in self?.downloadMenu(item) }
        // What the row says it is doing: "Finished", "Downloading… 42 %", "Paused — 42 %", "Cancelled", "Failed".
        row.setAccessibilityValue(LibraryFormat.status(of: item))
        return row
    }

    /// Right-click on a download: Open, Show in Finder, Copy Download Link, Remove from List.
    func downloadMenu(_ item: DownloadItem) -> NSMenu {
        let menu = NSMenu()
        let finished = item.status == .finished
        let open = menu.addAction("Open", "aere.library.menu.open") { [weak self] in self?.actions.openDownload(item) }
        open.isEnabled = finished
        let reveal = menu.addAction("Show in Finder", "aere.library.menu.reveal") { [weak self] in self?.actions.revealDownload(item) }
        reveal.isEnabled = finished
        let copy = menu.addAction("Copy Download Link", "aere.library.menu.copyLink") { [weak self] in self?.actions.copyDownloadLink(item) }
        copy.isEnabled = item.sourceURL.map { ["http", "https"].contains($0.scheme?.lowercased() ?? "") } ?? false
        menu.addItem(.separator())
        let remove = menu.addAction("Remove from List", "aere.library.menu.remove") { [weak self] in self?.actions.removeDownload(item) }
        remove.isEnabled = !item.status.isActive
        menu.autoenablesItems = false
        return menu
    }

    private func archivedRow(_ entry: LibraryArchivedEntry) -> NSView {
        let record = entry.record
        let glyph: ScribbleGlyph? = record.kind == "easel" ? .sketchbook : record.kind == "note" ? .note : nil
        let url = record.url.flatMap(URL.init(string:))
        let icon = LibraryFaviconView(image: glyph == nil ? actions.favicon(url) : nil, title: entry.title, glyph: glyph, archived: true,
                                      seed: AereTheme.seed(for: record.id.uuidString))
        var detail = entry.host
        if let left = ArchivePolicy.expiryNote(archivedAt: record.archivedAt, retention: archiveRetention, now: Date()) {
            detail += detail.isEmpty ? left : " · \(left)"
        }
        let row = LibraryRowView(identifier: rowID(.history, record.id), title: entry.title, detail: detail,
                                 accessory: entry.spaceName.isEmpty ? nil : entry.spaceName, leading: icon, buttons: [],
                                 primaryLabel: "Restore")
        row.setPill("Restore", identifier: "aere.library.restore.\(record.id.uuidString)") { [weak self] in
            self?.actions.restoreArchived(entry)
        }
        row.onPrimary = { [weak self] in self?.actions.restoreArchived(entry) }
        row.setAccessibilityValue("put away")
        return row
    }

    private func visitRow(_ entry: LibraryVisitEntry) -> NSView {
        let hit = entry.hit
        let icon = LibraryFaviconView(image: actions.favicon(hit.url), title: hit.title.isEmpty ? (hit.url.host() ?? "") : hit.title,
                                      archived: false, seed: AereTheme.seed(for: hit.url.absoluteString))
        let title = hit.title.isEmpty ? (hit.url.host() ?? hit.url.absoluteString) : hit.title
        let row = LibraryRowView(identifier: "aere.libraryRow.history.visit.\(AereTheme.seed(for: hit.url.absoluteString))", title: title,
                                 detail: hit.url.host() ?? hit.url.absoluteString,
                                 accessory: hit.lastVisitAt.formatted(date: .omitted, time: .shortened), leading: icon, buttons: [],
                                 primaryLabel: "Open in a New Tab")
        row.setAccessibilityValue(hit.url.absoluteString)
        row.onPrimary = { [weak self] in self?.actions.openVisit(entry) }
        return row
    }

    private func meta(space: String, date: Date, place: LibraryPlace) -> String {
        let when = place == .archived ? "Put away \(LibraryFormat.shortDay(date))" : LibraryFormat.shortDay(date)
        return space.isEmpty ? when : "\(space) · \(when)"
    }

    private func noteCard(_ entry: LibraryNoteEntry) -> NSView {
        let key = "notes.\(entry.id.uuidString)"
        let armed = armedKey == key
        let when = "\(entry.place == .archived ? "Archived " : "Edited ")\(LibraryFormat.date(entry.updatedAt))"
        let snippet = armed ? "Delete “\(entry.title)”? Press × again." : (entry.snippet.isEmpty ? " " : entry.snippet)
        let cell = LibraryNoteCardCell(identifier: rowID(.notes, entry.id), title: entry.title, snippet: snippet,
                                       meta: meta(space: entry.spaceName, date: entry.updatedAt, place: entry.place),
                                       deleteIdentifier: "aere.libraryDeleteButton.notes.\(entry.id.uuidString)",
                                       deleteLabel: armed ? "Delete Note — press again" : "Delete Note")
        cell.isArmed = armed
        cell.setAccessibilityValue(armed ? "armed" : when)
        cell.onDelete = { [weak self] in self?.pressDelete(key: key) { self?.actions.deleteNote(entry) } }
        cell.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.openNote(entry)
        }
        return cell
    }

    /// (PR C) An artifact: its picture (or its kind's glyph), the title, "a4 · Page · v2 · by t3" and the last change.
    private func artifactRow(_ entry: LibraryArtifactEntry) -> NSView {
        let seed = AereTheme.seed(for: entry.id.uuidString)
        let leading: NSView
        if let image = actions.artifactPicture(entry) {
            let picture = LibraryPictureView(seed: seed)
            picture.image = image
            picture.frame = NSRect(x: 0, y: 0, width: 56, height: 40)
            leading = picture
        } else {
            leading = LibraryFaviconView(image: nil, title: entry.title, glyph: ArtifactLook.glyph(entry.kind), archived: false, seed: seed)
            leading.frame.size = NSSize(width: 56, height: 28)
        }
        let detail = ["a\(entry.number)", entry.kind.label, "v\(entry.version)", entry.maker].filter { !$0.isEmpty }.joined(separator: " · ")
        let row = LibraryRowView(identifier: rowID(.artifacts, entry.id), title: entry.title, detail: detail,
                                 accessory: LibraryFormat.shortDay(entry.updatedAt), leading: leading, buttons: [], primaryLabel: "Open in a Tab")
        row.setAccessibilityLabel("Artifact \(entry.title)")
        row.onPrimary = { [weak self] in self?.actions.openArtifact(entry) }
        row.contextMenu = { [weak self] in self?.actions.artifactMenu(entry) }
        return row
    }

    private func easelTile(_ entry: LibraryEaselEntry) -> NSView {
        let key = "easels.\(entry.id.uuidString)"
        let armed = armedKey == key
        let meta = armed ? "Delete “\(entry.title)”? Press × again." : meta(space: entry.spaceName, date: entry.updatedAt, place: entry.place)
        let tile = LibrarySketchTile(identifier: rowID(.easels, entry.id), title: entry.title, meta: meta,
                                     seed: AereTheme.seed(for: entry.id.uuidString),
                                     deleteIdentifier: "aere.libraryDeleteButton.easels.\(entry.id.uuidString)",
                                     deleteLabel: armed ? "Delete Sketchbook — press again" : "Delete Sketchbook")
        tile.isArmed = armed
        loadPreview(for: entry, into: tile.thumb)
        tile.onDelete = { [weak self] in self?.pressDelete(key: key) { self?.actions.deleteEasel(entry) } }
        tile.onPrimary = { [weak self] in
            self?.disarm()
            self?.actions.openEasel(entry)
        }
        tile.setAccessibilityHelp(entry.place == .archived ? "Restore" : "Open")
        if armed { tile.setAccessibilityValue("armed") }
        return tile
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

    @objc private func openFolderPressed() { actions.openDownloadsFolder() }
    @objc private func createPressed() {
        guard !isPrivate, section.createTitle != nil else { return }
        disarm()
        actions.create(section)
    }
    @objc private func clearDownloadsPressed() { actions.clearDownloads() }
    @objc private func clearArchivePressed() { actions.clearArchive() }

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
            if let item = shown.downloads.first(where: { $0.item.status == .finished })?.item { actions.openDownload(item) }
        case .history:
            for item in items {
                if case .archived(let entry) = item { return actions.restoreArchived(entry) }
                if case .visit(let entry) = item { return actions.openVisit(entry) }
            }
        case .easels: if let entry = shown.easels.first { actions.openEasel(entry) }
        case .notes: if let entry = shown.notes.first { actions.openNote(entry) }
        case .captures: if let entry = shown.captures.first { selectCapture(entry.id) }
        case .artifacts:
            for item in items { if case .artifact(let entry) = item { return actions.openArtifact(entry) } }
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

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        NSSize(width: min(Self.width, maxWidth), height: 600)
    }

    /// The drawer's face: the whole view less the checker shadow.
    override var faceRect: NSRect {
        let off = AereTheme.shadowOffset
        return NSRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
    }

    /// The pane's column (right of the rail).
    private var paneRect: NSRect {
        let face = faceRect
        let left = face.minX + LibraryRailView.width + 20
        return NSRect(x: left, y: face.minY + 20, width: max(0, face.maxX - 18 - left), height: max(0, face.height - 34))
    }

    override func layout() {
        super.layout()
        let face = faceRect
        rail.frame = NSRect(x: face.minX + 1.5, y: face.minY + 1.5, width: LibraryRailView.width, height: face.height - 3)
        let pane = paneRect
        // The create pill on the title row, right-aligned (the title gives it room); under the empty line when empty.
        let createSize = createButton.intrinsicContentSize
        let createHeight = min(createSize.height, 30)
        let createOnTitleRow = !createButton.isHidden && !showsEmptyCreate
        let titleRoom = createOnTitleRow ? max(0, pane.width - createSize.width - 10) : pane.width
        titleLabel.frame = NSRect(x: pane.minX, y: pane.minY + 4, width: titleRoom, height: 28)
        if createOnTitleRow {
            createButton.frame = NSRect(x: pane.maxX - createSize.width, y: titleLabel.frame.midY - createHeight / 2 + 1,
                                        width: createSize.width, height: createHeight)
        }
        let titleWidth = min(pane.width, ceil(titleLabel.attributedStringValue.size().width))
        let waveRect = NSRect(x: pane.minX - 1, y: titleLabel.frame.maxY - 1, width: max(48, min(96, titleWidth * 0.62)), height: 12)
        wave.frame = waveRect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        waveShape.path = Self.wavePath(in: wave.bounds, seed: AereTheme.seed(for: "aere.library.wave.\(section.rawValue)"))
        CATransaction.commit()
        subtitleLabel.frame = NSRect(x: pane.minX, y: waveRect.maxY + 4, width: pane.width, height: 17)
        var y = subtitleLabel.frame.maxY + 12
        if !historyFilter.isHidden {
            historyFilter.frame = NSRect(x: pane.minX, y: y, width: pane.width, height: 30)
            y += 30 + 10
        }
        searchBox.frame = NSRect(x: pane.minX, y: y, width: pane.width, height: 36)
        y += 36 + 10
        let footerHeight: CGFloat = 20
        let footerY = pane.maxY - footerHeight
        var right = pane.maxX
        for link in [openFolderLink, clearDownloadsLink, clearArchiveLink] where !link.isHidden {
            let size = link.intrinsicContentSize
            link.frame = NSRect(x: right - size.width, y: footerY + (footerHeight - size.height) / 2, width: size.width, height: size.height)
            right = link.frame.minX - 12
        }
        noticeLabel.frame = NSRect(x: pane.minX, y: footerY + 2, width: max(0, right - pane.minX), height: 16)
        let bottom = footerY - 8
        let detailVisible = !detailBox.isHidden
        let detailTop = detailVisible ? bottom - Self.detailHeight : bottom
        list.frame = NSRect(x: pane.minX - 6, y: y, width: pane.width + 12, height: max(0, detailTop - (detailVisible ? 8 : 0) - y))
        // As many lines as the sentence needs (#1925: a fixed box cut the archive's sentence short).
        let emptyHeight = emptyLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: pane.width, height: .greatestFiniteMagnitude)).height ?? 36
        if showsEmptyCreate {
            // The friendly empty state: one line and the create pill, centred a little way down the list's space.
            emptyLabel.frame = NSRect(x: pane.minX, y: y + 48, width: pane.width, height: ceil(emptyHeight) + 2)
            createButton.frame = NSRect(x: pane.midX - createSize.width / 2, y: emptyLabel.frame.maxY + 12,
                                        width: createSize.width, height: createHeight)
        } else {
            emptyLabel.frame = NSRect(x: pane.minX, y: y + 6, width: pane.width, height: ceil(emptyHeight) + 2)
        }
        detailBox.frame = NSRect(x: pane.minX, y: detailTop, width: pane.width, height: detailVisible ? Self.detailHeight : 0)
        if detailVisible { layoutDetail() }
    }

    private func layoutDetail() {
        let w = detailBox.bounds.width
        detailPicture.frame = NSRect(x: 0, y: 4, width: 96, height: 72)
        let left: CGFloat = 96 + 12
        let textWidth = max(0, w - left)
        detailTitle.frame = NSRect(x: left, y: 4, width: textWidth, height: 18)
        detailInfo.frame = NSRect(x: left, y: 24, width: textWidth, height: 30)
        let buttons = [copyButton!, easelButton!, revealButton!, pageButton!, deleteButton!]
        var x: CGFloat = 0
        var y: CGFloat = 82
        for button in buttons {
            let size = button.intrinsicContentSize
            if x + size.width > w, x > 0 {
                x = 0
                y += min(size.height, 30) + 2
            }
            button.frame = NSRect(x: x, y: y, width: size.width, height: min(size.height, 30))
            x += size.width + 4
        }
    }

    /// The title's short red ink wave (the Ink tap stroke, stretched along the title).
    static func wavePath(in rect: CGRect, seed: Int) -> CGPath {
        let path = CGMutablePath()
        let y = rect.midY
        let amplitude = rect.height * 0.3
        let humps = 3
        let step = (rect.width - 4) / CGFloat(humps)
        var x = rect.minX + 2
        path.move(to: CGPoint(x: x, y: y + amplitude * 0.4))
        for i in 0..<humps {
            let j = CGFloat(ScribblePen.jitter(seed, i)) * amplitude * 0.25
            let up = i % 2 == 0 ? -1.0 : 1.0
            path.addCurve(to: CGPoint(x: x + step, y: y + j * 0.3),
                          control1: CGPoint(x: x + step * 0.35, y: y + CGFloat(up) * amplitude * 1.4 + j),
                          control2: CGPoint(x: x + step * 0.65, y: y + CGFloat(up) * amplitude * 1.4 - j))
            x += step
        }
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.libraryCard")
        let face = faceRect
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed, dark: dark, radius: 14, offset: AereTheme.shadowOffset,
                                     face: .paper, lineWidth: 2.5, wobble: 0.5)
        // The rail's darker paper, inside the face's rounded corners.
        ctx.saveGState()
        ctx.addPath(ScribblePen.roughRoundedRect(face.insetBy(dx: 1.5, dy: 1.5), radius: 13, seed: seed, wobble: 0.5, outline: false).cgPath)
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: dark ? 0.24 : 0.2)!)
        ctx.fill(NSRect(x: face.minX, y: face.minY, width: LibraryRailView.width + 1.5, height: face.height))
        ctx.restoreGState()
    }
}
