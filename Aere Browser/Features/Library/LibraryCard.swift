//
//  LibraryCard.swift
//  Aere Browser
//
//  (2026-12-14, Library drawer; owner-approved design. 2026-12-27: it pushes in, docs/features/library-push.md) The Library
//  (`aere.libraryCard`): a drawer at the window's leading edge that moves the sidebar and the page aside as it comes
//  (`LibraryPush`), so nothing is covered and nothing turns. ⇧⌘L, Window ▸ Library, the Command Bar's "Library", and the last
//  row of the recent downloads (`RecentDownloadsCard`), which the sidebar's shelf button opens. While it is open that button closes it.
//  - LEFT an icon rail, a hairline on its right: the sections stacked and centred
//    (`aere.library.section.<name>`: Downloads, History, Reading List, Highlights, Notes, Sketchbooks, Captures,
//    Artifacts), each a 22 pt Scribble glyph
//    over a small label; a red hand-drawn loop round the chosen one; the back arrow at the bottom closes
//    (`aere.library.close`).
//  - RIGHT the pane: a big title (21 pt heavy) with a short red ink wave under it, History's filter
//    (Everything / Tabs put away / Pages visited, `aere.library.historyFilter.<raw>`), a search field
//    ("Search <Section>…", `aere.librarySearchField`, filters the section), the list (`aere.libraryList`: rows
//    `aere.libraryRow.<section>.<id>`, headings `aere.library.header.<slug>`), the Captures detail pane
//    (`aere.libraryCaptureDetail`) and a footer line (`aere.libraryNotice`; Downloads: Open folder `aere.library.openDownloadsFolder`, Clear `aere.library.clearDownloads`).
//
//  Sections:
//  - Downloads: a file-type tag, the name, "size · Done · time", grouped Today / Earlier. A click on a finished row opens
//    the file with its default app (like Chrome); the folder button shows it in Finder; a running row keeps Pause /
//    Cancel and a red progress line and isn't clickable; right-click: Open, Show in Finder, Copy Download Link, Remove
//    from List Only (the file stays), Move to Trash (like × and ⌫: the file too); a finished row drags out to Finder as the file.
//  - History: the archive merged in (owner's call 2026-12-14): "Tabs you put away · kept 30 days" first (favicon with a
//    tiny archive box, the Space on the right, a Restore pill while pointed at), then the pages visited by day, the
//    time on the right; a click opens the page in a new tab.
//  - Reading List: the pages kept to read later, newest first (unread ones say so). Highlights: those of every page,
//    newest first; a click opens the page and scrolls to the words.
//  - Notes: cards (bold title, first line, "Space · date"); Sketchbooks: two columns of tiles with the drawing;
//    Captures: three columns of thumbnails, and the chosen one larger with Add to Sketchbook, ⋯ (its right-click menu) and
//    Copy on it.
//  - Artifacts (agent experience PR C): what agents made, by project (the chats outside projects last); a click opens
//    the artifact's tab; right-click: Open, Open in Tab, Rename…, Delete Artifact (with Undo)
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
//  (Managing things) Every section's entries work the same: the right-click menu (`menu(for:)`) is in the standard order, ↓
//  from the search field goes into the list (`LibraryListKeyboard`), Return opens, ⌫ removes at once with Undo, and the ×
//  on a card does the same. Sketchbooks, captures and artifacts are renamed in their place; a note's name is its first line.
//

import AppKit
import Foundation
import SwiftUI

/// What the Library asks of its window. Each closure is optional so a test drawer can run without a window.
struct LibraryActions {
    var openDownload: (DownloadItem) -> Void = { _ in }
    var revealDownload: (DownloadItem) -> Void = { _ in }
    /// Off the list, and its file to the Trash if it is still the one that was saved.
    var removeDownload: (DownloadItem) -> Void = { _ in }
    /// Off the list; the file stays.
    var takeDownloadOffList: (DownloadItem) -> Void = { _ in }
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
    /// (Managing things) One tab (note, Sketchbook) put away; one page in History; every page of its site.
    var deleteArchived: (LibraryArchivedEntry) -> Void = { _ in }
    var deleteVisit: (LibraryVisitEntry) -> Void = { _ in }
    var deleteSite: (LibraryVisitEntry) -> Void = { _ in }
    /// An address on the clipboard.
    var copyLink: (String) -> Void = { _ in }
    /// (Managing things) The Reading List.
    var openReading: (LibraryReadingEntry) -> Void = { _ in }
    var openSavedCopy: (LibraryReadingEntry) -> Void = { _ in }
    var setRead: (LibraryReadingEntry, Bool) -> Void = { _, _ in }
    var removeReading: (LibraryReadingEntry) -> Void = { _ in }
    /// (Managing things) Highlights.
    var openHighlight: (LibraryHighlightEntry) -> Void = { _ in }
    var editHighlight: (LibraryHighlightEntry) -> Void = { _ in }
    var sendHighlightToNote: (LibraryHighlightEntry) -> Void = { _ in }
    var addHighlightToEasel: (LibraryHighlightEntry) -> Void = { _ in }
    var removeHighlight: (LibraryHighlightEntry) -> Void = { _ in }
    /// A page's icon if it is known (memory only).
    var favicon: (URL?) -> NSImage? = { _ in nil }
    var openEasel: (LibraryEaselEntry) -> Void = { _ in }
    var deleteEasel: (LibraryEaselEntry) -> Void = { _ in }
    var renameEasel: (LibraryEaselEntry, String) -> Void = { _, _ in }
    var openNote: (LibraryNoteEntry) -> Void = { _ in }
    /// (2026-12-15) The create pill: a new Note / Sketchbook in the current Space, or Capture Region.
    var create: (LibrarySection) -> Void = { _ in }
    var deleteNote: (LibraryNoteEntry) -> Void = { _ in }
    var copyCapture: (CaptureRecord) -> Void = { _ in }
    var addCaptureToEasel: (CaptureRecord) -> Void = { _ in }
    var revealCapture: (CaptureRecord) -> Void = { _ in }
    var openCapturePage: (CaptureRecord) -> Void = { _ in }
    var deleteCapture: (CaptureRecord) -> Void = { _ in }
    var renameCapture: (CaptureRecord, String) -> Void = { _, _ in }
    /// (Agent experience PR C) Open an artifact, its right-click menu, its thumbnail.
    var openArtifact: (LibraryArtifactEntry) -> Void = { _ in }
    var artifactMenu: (LibraryArtifactEntry, @escaping () -> Void) -> NSMenu? = { _, _ in nil }
    var renameArtifact: (LibraryArtifactEntry, String) -> Void = { _, _ in }
    var deleteArtifact: (LibraryArtifactEntry) -> Void = { _ in }
    var artifactPicture: (LibraryArtifactEntry) -> NSImage? = { _ in nil }
    /// The picture file of a capture.
    var captureFile: (CaptureRecord) -> URL = { _ in URL(fileURLWithPath: "/dev/null") }
    /// An Easel's saved document (a live Easel's from memory, an archived one's from the store).
    var easelDocument: (LibraryEaselEntry) async -> EaselDocument? = { _ in nil }
    /// A live Easel's document at once (nil: not in memory, read it with `easelDocument`).
    var liveEaselDocument: (LibraryEaselEntry) -> EaselDocument? = { _ in nil }
}

/// One entry (or heading) of the chosen section's list.
enum LibraryListItem {
    case header(title: String, slug: String)
    case download(LibraryDownloadEntry)
    case archived(LibraryArchivedEntry)
    case visit(LibraryVisitEntry)
    case reading(LibraryReadingEntry)
    case highlight(LibraryHighlightEntry)
    case note(LibraryNoteEntry)
    case easel(LibraryEaselEntry)
    case capture(LibraryCaptureEntry)
    case artifact(LibraryArtifactEntry)

    var height: CGFloat {
        switch self {
        case .header: LibraryHeaderCell.height
        case .download: DownloadRows.height
        case .archived: 52
        case .visit, .reading, .highlight: 48
        case .note: LibraryNoteCardCell.height
        case .easel: LibrarySketchTile.height
        case .capture: LibraryCaptureCell.height
        case .artifact: LibraryRowView.height
        }
    }

    /// The same after every reload; nil for a heading.
    var entryID: String? {
        switch self {
        case .header: nil
        case .download(let entry): entry.id.uuidString
        case .archived(let entry): entry.id.uuidString
        case .visit(let entry): entry.id
        case .reading(let entry): entry.id.uuidString
        case .highlight(let entry): entry.id.uuidString
        case .note(let entry): entry.id.uuidString
        case .easel(let entry): entry.id.uuidString
        case .capture(let entry): entry.id.uuidString
        case .artifact(let entry): entry.id.uuidString
        }
    }
}

final class LibraryCard: OverlayCardView, DownloadListCard {
    let searchBox = ScribbleFieldBox(identifier: "aere.librarySearchField", placeholder: "Search Downloads…")
    let rail = LibraryRailView()
    private(set) var tabs: [LibrarySection: LibraryTabButton] = [:]
    let list = LibraryListView(identifier: "aere.libraryList")
    let wave = InkLayerView()
    private(set) var waveShape: CAShapeLayer!
    let historyFilter = LibraryFilterControl()
    let emptyLabel = ScribbleLabels.body("", size: 12.5)
    private let noticeLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary, weight: .medium)
    let openFolderLink = LibraryLinkButton(title: "Open folder", identifier: "aere.library.openDownloadsFolder")
    let clearDownloadsLink = LibraryLinkButton(title: "Clear", identifier: "aere.library.clearDownloads")
    let clearArchiveLink = LibraryLinkButton(title: "Clear put-away tabs", identifier: "aere.library.clearArchive")
    /// (2026-12-15) "＋ New Note" / "＋ New Sketchbook" / "＋ New Capture": on the title row, or centred under the empty line.
    private(set) var createButton: ScribbleNSButton!
    /// The create pill's plus sign and words, which it has where the title leaves room for them (see `settleCreate`).
    private var createWords = ""
    /// How the create pill was last laid out beside the title: for which section, and whether with its words.
    private var laidCreate: (section: LibrarySection, hasWords: Bool)?
    /// The create pill's words come or go.
    var createSettle: InkSettle?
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
    /// Everything else a capture can do: its right-click menu.
    let moreButton = ScribbleMenuButton(identifier: "aere.libraryCaptureMoreButton", title: "")
    let detailDock = ScribbleDockView()
    private let detailBox = FlippedView()

    /// The sections this drawer shows (an incognito window's has only Downloads).
    let sections: [LibrarySection]
    private(set) var section: LibrarySection
    /// History's filter.
    private(set) var filter: LibraryHistoryFilter = .everything
    /// Everything, and what the search leaves.
    private(set) var content = LibraryContent()
    private(set) var shown = LibraryContent()
    /// The chosen section's entries and headings, top to bottom.
    private(set) var items: [LibraryListItem] = []
    private(set) var searchWords: [String] = []
    private(set) var selectedCaptureID: UUID?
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
    /// What the rows of Downloads were built from (nil in another section).
    private var drawnDownloads: [String]?
    /// The text of the notice line (tests).
    private(set) var noticeText = ""

    /// The drawer is at the window's right edge (a sidebar on the right): the rail is at that edge, too.
    var isTrailing = false {
        didSet {
            rail.top = isTrailing ? LibraryRailView.margin : LibraryRailView.belowLights
            needsLayout = true
        }
    }

    // Motion (LibraryDrawerMotion.swift).
    /// What pushes the window's sidebar and page aside for the drawer (nil in a test's own drawer).
    weak var push: LibraryPush?
    var motionRun: LibraryDrawerRun?
    var switchSettle: InkSettle?
    /// What differs between sections beside the list.
    var partsOfSection: [NSView] { [titleLabel, historyFilter, createButton, emptyLabel, detailBox] }
    enum Motion { case none, `in`, out, reducedIn, reducedOut }
    /// The last entrance / exit and how it ran (tests).
    var lastMotion = Motion.none
    var entrancesPlayed = 0
    var exitsPlayed = 0
    var switchesPlayed = 0
    var isMoving: Bool { motionRun != nil || push?.isMoving == true }

    /// The rail, the pane's card and the gap to the sidebar.
    static let width: CGFloat = LibraryRailView.width + 340 + 4
    /// In a small window.
    static let leastWidth: CGFloat = 340
    /// Above and below the pane's card, like the page's.
    static let inset: CGFloat = 8
    /// The chosen capture: its picture, as wide as the pane, with its buttons on it (docs/design/cards-and-buttons.md), and two
    /// lines about it.
    static let detailPictureHeight: CGFloat = 172
    static let detailHeight: CGFloat = 4 + detailPictureHeight + 8 + 18 + 1 + 16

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
        detailBox.setAccessibilityElement(true)
        detailBox.setAccessibilityRole(.group)
        detailBox.isHidden = true
        copyButton = .make("Copy", identifier: "aere.libraryCaptureCopyButton", style: .primary, target: self, action: #selector(copyPressed))
        copyButton.doneTitle = "Copied"
        easelButton = .icon(.sketchbook, label: "Add to Sketchbook", identifier: "aere.libraryCaptureEaselButton", target: self,
                            action: #selector(easelPressed))
        moreButton.button.look = .bare
        moreButton.button.icon = .more
        moreButton.button.setAccessibilityLabel("More")
        moreButton.button.toolTip = "More"
        moreButton.menuProvider = { [weak self] in
            guard let self, let id = selectedCapture?.id, let entry = shown.captures.first(where: { $0.id == id }) else { return NSMenu() }
            return menu(for: .capture(entry)) ?? NSMenu()
        }
        ScribbleLabels.identify(detailDock, "aere.libraryCaptureDock")
        detailDock.setButtons([easelButton, moreButton, copyButton])
        createButton = .make("", identifier: "aere.library.new", target: self, action: #selector(createPressed))
        createButton.titleSize = 11.5
        [detailPicture, detailDock, detailTitle, detailInfo].forEach(detailBox.addSubview)
        [rail, wave, historyFilter, searchBox, list, emptyLabel, detailBox, noticeLabel, openFolderLink,
         clearDownloadsLink, clearArchiveLink, createButton].forEach(addSubview)
        tabs[self.section]?.isChosen = true
        applySectionChrome()
        onSubmit = { [weak self] in self?.activateFirst() }
        list.entryID = { [weak self] index in
            guard let self, self.items.indices.contains(index) else { return nil }
            return self.items[index].entryID
        }
        list.keysForEntry = { [weak self] index in
            guard let self, self.items.indices.contains(index) else { return ItemRowKeys() }
            return self.keys(for: self.items[index])
        }
        list.keyboard.onLeave = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.searchBox.field)
            self.updateListVisibility()
        }
        list.keyboard.onEscape = { [weak self] in self?.onCancel?() }
        list.keyboard.onMove = { [weak self] index in
            guard let self, self.items.indices.contains(index), case .capture(let entry) = self.items[index] else { return }
            self.selectCapture(entry.id)
        }
        focus(searchBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The rail's sections, top to bottom.
    var railTabs: [LibraryTabButton] { rail.tabs }

    /// Called once when the drawer has started leaving the window.
    var onClosed: (() -> Void)?
    /// Entries deleted from this drawer (a stored list that was already on its way can't bring them back).
    private(set) var removedIDs: Set<UUID> = []

    /// ↓ or Tab in the search field goes into the list.
    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === searchBox.field, LibraryListKeyboard.enters(on: commandSelector), list.keyboard.focus() { return true }
        return super.control(control, textView: textView, doCommandBy: commandSelector)
    }

    override func overlayDidDismiss() {
        list.endRename()
        downloadsBinding?.cancel()
        downloadsBinding = nil
        if let artifactsObserver { NotificationCenter.default.removeObserver(artifactsObserver) }
        artifactsObserver = nil
        onClosed?()
    }

    override var entryScale: CGFloat { 1 }

    /// Takes deleted (restored, or vanished) entries off the lists, all at once.
    func remove(_ ids: Set<UUID>) {
        removedIDs.formUnion(ids)
        updateContent { content in
            content.easels.removeAll { ids.contains($0.id) }
            content.notes.removeAll { ids.contains($0.id) }
            content.captures.removeAll { ids.contains($0.id) }
            content.readings.removeAll { ids.contains($0.id) }
            content.highlights.removeAll { ids.contains($0.id) }
            content.archived.removeAll { ids.contains($0.id) }
            content.artifacts.removeAll { ids.contains($0.id) }
        }
    }

    /// Undo: they may be listed again (the owner reads the lists again).
    func putBack(_ ids: Set<UUID>) {
        guard !removedIDs.isDisjoint(with: ids) else { return }
        removedIDs.subtract(ids)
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

    /// Also called when something was just taken off the list or put back, so the next ⌫ is about the row that is there now.
    func downloadsChanged() {
        let items = downloadsProvider()
        let signature = DownloadRows.signature(of: items)
        guard signature != downloadsSignature else { return }
        downloadsSignature = signature
        var next = content
        next.downloads = items.map(LibraryDownloadEntry.init(item:))
        content = next
        // The rows' shape is noted even before the drawer is in its window (the list it builds then shows this content).
        let structure = DownloadRows.structure(of: items)
        let sameRows = structure == downloadsStructure
        downloadsStructure = structure
        guard window != nil else { return }
        if section == .downloads {
            if sameRows { DownloadRows.update(list.cellsInOrder, from: items) } else { refresh(resetScroll: false) }
        } else if !sameRows {
            shown = content.filtered(by: searchWords)
            for (key, tab) in tabs { tab.setCount(shown.total(key)) }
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
        let start = beginSwitch()
        startOver()
        self.section = section
        for (key, tab) in tabs { tab.isChosen = key == section }
        onSectionChange?(section)
        applySectionChrome()
        refresh(resetScroll: true)
        rail.needsLayout = true
        rail.layoutSubtreeIfNeeded()
        playSwitch(from: start)
    }

    /// History's filter (the window may open History on "Tabs put away").
    func setFilter(_ filter: LibraryHistoryFilter) {
        guard filter != self.filter else { return }
        let start = section == .history ? beginSwitch() : nil
        startOver()
        self.filter = filter
        historyFilter.set(filter)
        refresh(resetScroll: true)
        playSwitch(from: start, isSection: false)
    }

    /// Other entries are coming: a name being typed is kept, and no entry is marked.
    private func startOver() {
        list.endRename()
        list.keyboard.forget()
    }

    @objc private func tabPressed(_ sender: LibraryTabButton) { select(sender.section) }

    @objc func controlTextDidChange(_ obj: Notification) {
        startOver()
        searchWords = LibrarySearch.words(searchText)
        refresh(resetScroll: true)
    }

    /// The text typed or set directly (tests; real key events go through the field).
    func setSearch(_ text: String) {
        searchBox.field.stringValue = text
        startOver()
        searchWords = LibrarySearch.words(text)
        refresh(resetScroll: true)
    }

    /// What it said didn't happen, or was undone. A newer line stays.
    func takeBackNotice(_ text: String) { if noticeText == text { setNotice("") } }

    func setNotice(_ text: String) {
        noticeText = text
        noticeLabel.stringValue = noticeLabel.fitted(text)
        noticeLabel.setAccessibilityValue(text)
        noticeLabel.toolTip = text
    }

    /// Title, search placeholder, filter and footer for the chosen section.
    private func applySectionChrome() {
        titleLabel.stringValue = section.title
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
            createWords = "＋ \(create)"
            createButton.seed = AereTheme.seed(for: identifier)
            ScribbleLabels.identify(createButton, identifier, label: create)
            createButton.toolTip = create
            createButton.isHidden = false
        } else {
            ScribbleLabels.identify(createButton, "aere.library.new", label: "New")
            createButton.isHidden = true
        }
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
                emptyLabel.stringValue = "No tabs put away."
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
        updateListVisibility()
        markShownDownloadsSeen()
    }

    /// An empty list makes room for the empty line. It stays while it has the keyboard (its last entry was just deleted): the
    /// next ⌫ then does nothing instead of going to the search field or the page.
    private func updateListVisibility() { list.isHidden = shownCount == 0 && !list.keyboard.isFocused }

    /// What a section lists (Downloads grouped Today / Earlier; History's archive then its days).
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
        case .readingList:
            items = shown.readings.map(LibraryListItem.reading)
        case .highlights:
            items = shown.highlights.map(LibraryListItem.highlight)
        case .easels:
            items = shown.easels.map(LibraryListItem.easel)
        case .captures:
            items = shown.captures.map(LibraryListItem.capture)
        }
        return items
    }

    // MARK: List

    /// Entries the chosen section shows now (headings not counted).
    var shownCount: Int { items.count { $0.entryID != nil } }

    private func updateList(resetScroll: Bool) {
        // (Basics) The stored lists are read again whenever a tab comes or goes, and a tab opened for a download goes by itself:
        // the same downloads keep their rows.
        let downloads = section == .downloads ? items.map { Self.downloadRowKey($0) } : nil
        defer { drawnDownloads = downloads }
        if let downloads, downloads == drawnDownloads, !resetScroll {
            return DownloadRows.update(list.cellsInOrder, from: shown.downloads.map(\.item))
        }
        let style: LibraryListView.Style = switch section {
        case .easels: .grid(columns: 2, height: LibrarySketchTile.height, spacing: 10)
        case .captures: .grid(columns: 3, height: LibraryCaptureCell.height, spacing: 8)
        default: .rows(heights: items.map(\.height))
        }
        list.makeCell = { [weak self] index in self?.makeCell(index) ?? NSView() }
        list.reload(count: items.count, style: style, resetScroll: resetScroll)
    }

    private static func downloadRowKey(_ item: LibraryListItem) -> String {
        switch item {
        case .header(let title, _): title
        // (Its file decides between Move to Trash and Remove from List.)
        case .download(let entry): DownloadRows.structure(of: [entry.item]) + "|\(DownloadCenter.file(of: entry.item))|\(entry.item.originalFilename ?? "")"
        default: ""
        }
    }

    private func makeCell(_ index: Int) -> NSView {
        guard items.indices.contains(index) else { return NSView() }
        switch items[index] {
        case .header(let title, let slug): return LibraryHeaderCell(title: title, identifier: "aere.library.header.\(slug)")
        case .download(let entry): return DownloadRows.row(entry.item, actions: actions)
        case .archived(let entry): return archivedRow(entry)
        case .visit(let entry): return visitRow(entry)
        case .reading(let entry): return readingRow(entry)
        case .highlight(let entry): return highlightRow(entry)
        case .note(let entry): return noteCard(entry)
        case .easel(let entry): return easelTile(entry)
        case .capture(let entry): return captureCell(entry)
        case .artifact(let entry): return artifactRow(entry)
        }
    }

    private func rowID(_ section: LibrarySection, _ id: UUID) -> String { "aere.libraryRow.\(section.rawValue).\(id.uuidString)" }

    private func archivedRow(_ entry: LibraryArchivedEntry) -> NSView {
        let record = entry.record
        let glyph: ScribbleGlyph? = record.kind == "easel" ? .sketchbook : record.kind == "note" ? .note : nil
        let url = record.url.flatMap(URL.init(string:))
        let icon = LibraryFaviconView(image: glyph == nil ? actions.favicon(url) : nil, title: entry.title, glyph: glyph, archived: true,
                                      seed: AereTheme.seed(for: record.id.uuidString))
        var detail = entry.host
        // (While sync is on, notes stay: `AereStore.expireArchive`.)
        let stays = record.kind == "note" && SyncCenter.shared?.isOn == true
        if !stays, let left = ArchivePolicy.expiryNote(archivedAt: record.archivedAt, retention: archiveRetention, now: Date()) {
            detail += detail.isEmpty ? left : " · \(left)"
        }
        let row = LibraryRowView(identifier: rowID(.history, record.id), title: entry.title, detail: detail,
                                 accessory: entry.spaceName.isEmpty ? nil : entry.spaceName, leading: icon, buttons: [],
                                 primaryLabel: "Restore")
        row.setPill("Restore", identifier: "aere.library.restore.\(record.id.uuidString)") { [weak self] in
            self?.actions.restoreArchived(entry)
        }
        row.onPrimary = { [weak self] in self?.actions.restoreArchived(entry) }
        row.contextMenu = { [weak self] in self?.menu(for: .archived(entry)) }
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
        row.contextMenu = { [weak self] in self?.menu(for: .visit(entry)) }
        return row
    }

    /// A page kept to read later: its icon, title, "Unread · site", the day it was added.
    private func readingRow(_ entry: LibraryReadingEntry) -> NSView {
        let record = entry.record
        let icon = LibraryFaviconView(image: actions.favicon(record.pageURL), title: entry.title, archived: false,
                                      seed: AereTheme.seed(for: record.id.uuidString))
        let row = LibraryRowView(identifier: rowID(.readingList, record.id), title: entry.title,
                                 detail: (record.isUnread ? "Unread · " : "") + entry.host,
                                 accessory: LibraryFormat.shortDay(record.addedAt), leading: icon, buttons: [], primaryLabel: "Open")
        row.setAccessibilityValue(record.isUnread ? "unread" : "read")
        row.toolTip = record.excerpt.isEmpty ? entry.title : record.excerpt
        row.onPrimary = { [weak self] in self?.actions.openReading(entry) }
        row.contextMenu = { [weak self] in self?.menu(for: .reading(entry)) }
        return row
    }

    /// A highlight: its colour, its words, its page (and its note), the day it was made.
    private func highlightRow(_ entry: LibraryHighlightEntry) -> NSView {
        let record = entry.record
        let page = record.pageTitle.isEmpty ? record.host : record.pageTitle
        let note = record.note.split(whereSeparator: \.isNewline).joined(separator: " ")
        let row = LibraryRowView(identifier: rowID(.highlights, record.id), title: "“\(record.oneLine)”",
                                 detail: note.isEmpty ? page : "\(page) · \(note)", accessory: LibraryFormat.shortDay(record.createdAt),
                                 leading: HighlightDotView(color: record.color), buttons: [], primaryLabel: "Show on the Page")
        row.setAccessibilityValue(record.url)
        row.onPrimary = { [weak self] in self?.actions.openHighlight(entry) }
        row.contextMenu = { [weak self] in self?.menu(for: .highlight(entry)) }
        return row
    }

    private func meta(space: String, date: Date, place: LibraryPlace) -> String {
        let when = place == .archived ? "Put away \(LibraryFormat.shortDay(date))" : LibraryFormat.shortDay(date)
        return space.isEmpty ? when : "\(space) · \(when)"
    }

    private func noteCard(_ entry: LibraryNoteEntry) -> NSView {
        let when = "\(entry.place == .archived ? "Archived " : "Edited ")\(LibraryFormat.date(entry.updatedAt))"
        let cell = LibraryNoteCardCell(identifier: rowID(.notes, entry.id), title: entry.title,
                                       snippet: entry.snippet.isEmpty ? " " : entry.snippet,
                                       meta: meta(space: entry.spaceName, date: entry.updatedAt, place: entry.place),
                                       deleteIdentifier: "aere.libraryDeleteButton.notes.\(entry.id.uuidString)", deleteLabel: "Delete Note")
        cell.setAccessibilityValue(when)
        cell.onDelete = { [weak self] in self?.actions.deleteNote(entry) }
        cell.onPrimary = { [weak self] in self?.actions.openNote(entry) }
        cell.contextMenu = { [weak self] in self?.menu(for: .note(entry)) }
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
        row.contextMenu = { [weak self] in self?.menu(for: .artifact(entry)) }
        return row
    }

    private func easelTile(_ entry: LibraryEaselEntry) -> NSView {
        let tile = LibrarySketchTile(identifier: rowID(.easels, entry.id), title: entry.title,
                                     meta: meta(space: entry.spaceName, date: entry.updatedAt, place: entry.place),
                                     seed: AereTheme.seed(for: entry.id.uuidString),
                                     deleteIdentifier: "aere.libraryDeleteButton.easels.\(entry.id.uuidString)",
                                     deleteLabel: "Delete Sketchbook")
        loadPreview(for: entry, into: tile.thumb)
        tile.onDelete = { [weak self] in self?.actions.deleteEasel(entry) }
        tile.onPrimary = { [weak self] in self?.actions.openEasel(entry) }
        tile.contextMenu = { [weak self] in self?.menu(for: .easel(entry)) }
        tile.setAccessibilityHelp(entry.place == .archived ? "Restore" : "Open")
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
        // A press only selects it, so the keyboard comes along: ⌫ and Return are about it then.
        cell.onSelect = { [weak self] in
            guard let self else { return }
            self.selectCapture(record.id)
            if let index = self.list.index(ofEntry: record.id.uuidString) { self.list.keyboard.focus(on: index) }
        }
        cell.contextMenu = { [weak self] in self?.menu(for: .capture(entry)) }
        return cell
    }

    // MARK: Menus and keys

    static func isWeb(_ url: URL?) -> Bool { ["http", "https"].contains(url?.scheme?.lowercased() ?? "") }

    /// What Return and ⌫ do on an entry. (Return opens, so renaming is in the menu.)
    func keys(for item: LibraryListItem) -> ItemRowKeys {
        let actions = actions
        switch item {
        case .header:
            return ItemRowKeys()
        case .download(let entry):
            return DownloadRows.keys(entry.item, actions: actions)
        case .archived(let entry):
            return ItemRowKeys(open: { actions.restoreArchived(entry) }, delete: { actions.deleteArchived(entry) })
        case .visit(let entry):
            return ItemRowKeys(open: { actions.openVisit(entry) }, delete: { actions.deleteVisit(entry) })
        case .reading(let entry):
            return ItemRowKeys(open: { actions.openReading(entry) }, delete: { actions.removeReading(entry) })
        case .highlight(let entry):
            return ItemRowKeys(open: { actions.openHighlight(entry) }, delete: { actions.removeHighlight(entry) })
        case .note(let entry):
            return ItemRowKeys(open: { actions.openNote(entry) }, delete: { actions.deleteNote(entry) })
        case .easel(let entry):
            return ItemRowKeys(open: { actions.openEasel(entry) }, delete: { actions.deleteEasel(entry) })
        case .capture(let entry):
            let record = entry.record
            return ItemRowKeys(open: Self.isWeb(record.sourceURL.flatMap(URL.init(string:))) ? { actions.openCapturePage(record) } : nil,
                               delete: { actions.deleteCapture(record) })
        case .artifact(let entry):
            return ItemRowKeys(open: { actions.openArtifact(entry) }, delete: { actions.deleteArtifact(entry) })
        }
    }

    /// The right-click menu of an entry, in the standard order.
    func menu(for item: LibraryListItem) -> NSMenu? {
        let actions = actions
        func id(_ name: String) -> String { "aere.library.menu.\(name)" }
        func copyLink(_ address: String?) -> ItemMenu.Action {
            .init("Copy Link", id("copyLink"), isEnabled: Self.isWeb(address.flatMap(URL.init(string:)))) { if let address { actions.copyLink(address) } }
        }
        switch item {
        case .header:
            return nil
        case .download(let entry):
            return DownloadRows.menu(entry.item, actions: actions)
        case .archived(let entry):
            let noun = entry.record.kind == "note" ? "Note" : entry.record.kind == "easel" ? "Sketchbook" : "Tab"
            return ItemMenu(open: [.init("Restore", id("restore")) { actions.restoreArchived(entry) }],
                            own: entry.record.kind == "tab" ? [.action(copyLink(entry.record.url))] : [],
                            delete: [.init("Delete \(noun)", id("delete")) { actions.deleteArchived(entry) }]).build()
        case .visit(let entry):
            return HistoryCard.menu(for: entry.hit, ids: "aere.library.menu", open: { actions.openVisit(entry) },
                                    copyLink: { actions.copyLink(entry.hit.url.absoluteString) },
                                    deleteSite: { actions.deleteSite(entry) }, delete: { actions.deleteVisit(entry) })
        case .reading(let entry):
            let unread = entry.record.isUnread
            return ItemMenu(open: [.init("Open", id("open")) { actions.openReading(entry) },
                                   .init("Open Saved Copy", id("openSavedCopy"), isEnabled: entry.record.archivePath != nil) { actions.openSavedCopy(entry) }],
                            own: [.action(.init(unread ? "Mark as Read" : "Mark as Unread", id("setRead")) { actions.setRead(entry, unread) }),
                                  .action(copyLink(entry.record.url))],
                            delete: [.init("Remove from Reading List", id("remove")) { actions.removeReading(entry) }]).build()
        case .highlight(let entry):
            return ItemMenu(open: [.init("Open on Its Page", id("open")) { actions.openHighlight(entry) }],
                            own: [.action(.init("Edit Highlight…", id("edit")) { actions.editHighlight(entry) }),
                                  .action(.init("Send to Note", id("sendToNote")) { actions.sendHighlightToNote(entry) }),
                                  .action(.init("Add to Sketchbook", id("addToEasel")) { actions.addHighlightToEasel(entry) }),
                                  .action(copyLink(entry.record.url))],
                            delete: [.init("Remove Highlight", id("remove")) { actions.removeHighlight(entry) }]).build()
        case .note(let entry):
            return ItemMenu(open: [.init(entry.place == .archived ? "Restore" : "Open", id("open")) { actions.openNote(entry) }],
                            delete: [.init("Delete Note", id("delete")) { actions.deleteNote(entry) }]).build()
        case .easel(let entry):
            return ItemMenu(open: [.init(entry.place == .archived ? "Restore" : "Open", id("open")) { actions.openEasel(entry) }],
                            rename: .init("Rename Sketchbook…", id("rename")) { [weak self] in
                                self?.list.beginRename(entry.id.uuidString, name: entry.title) { typed in
                                    if let typed { actions.renameEasel(entry, typed) }
                                }
                            },
                            delete: [.init("Delete Sketchbook", id("delete")) { actions.deleteEasel(entry) }]).build()
        case .capture(let entry):
            let record = entry.record
            let page = record.sourceURL.flatMap(URL.init(string:))
            return ItemMenu(open: [.init("Open Page", id("openPage"), isEnabled: Self.isWeb(page)) { actions.openCapturePage(record) }],
                            own: [.action(.init("Copy", id("copy")) { actions.copyCapture(record) }),
                                  .action(.init("Add to Sketchbook", id("addToEasel"), isEnabled: !isPrivate) { actions.addCaptureToEasel(record) }),
                                  .action(.init("Show in Finder", id("reveal")) { actions.revealCapture(record) })],
                            rename: .init("Rename Capture…", id("rename")) { [weak self] in
                                self?.list.beginRename(record.id.uuidString, name: record.title) { typed in
                                    if let typed { actions.renameCapture(record, typed) }
                                }
                            },
                            delete: [.init("Delete Capture", id("delete")) { actions.deleteCapture(record) }]).build()
        case .artifact(let entry):
            return actions.artifactMenu(entry) { [weak self] in
                self?.list.beginRename(entry.id.uuidString, name: entry.title) { typed in
                    if let typed { actions.renameArtifact(entry, typed) }
                }
            }
        }
    }

    // MARK: Actions

    @objc private func openFolderPressed() { actions.openDownloadsFolder() }
    @objc private func createPressed() {
        guard !isPrivate, section.createTitle != nil else { return }
        actions.create(section)
    }
    @objc private func clearDownloadsPressed() { actions.clearDownloads() }
    @objc private func clearArchivePressed() { actions.clearArchive() }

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
        case .readingList: if let entry = shown.readings.first { actions.openReading(entry) }
        case .highlights: if let entry = shown.highlights.first { actions.openHighlight(entry) }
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
        detailInfo.stringValue = "\(LibraryFormat.date(record.date)) · \(record.pixelWidth) × \(record.pixelHeight)"
            + "\(host.isEmpty ? "" : " · \(host)") · \(LibraryFormat.size(Int64(record.byteCount)))"
        detailInfo.toolTip = detailInfo.stringValue
        detailInfo.setAccessibilityValue(detailInfo.stringValue)
        detailBox.setAccessibilityValue(record.id.uuidString)
        easelButton.isEnabled = !isPrivate
        let file = actions.captureFile(record)
        detailPicture.image = thumbnails.picture(at: file, maxPixel: LibraryThumbnails.detailPixels) { [weak self] image in
            guard self?.selectedCaptureID == record.id else { return }
            self?.detailPicture.image = image
        }
        needsLayout = true
    }

    @objc private func copyPressed() { if let record = selectedCapture { actions.copyCapture(record) } }
    @objc private func easelPressed() { if let record = selectedCapture { actions.addCaptureToEasel(record) } }

    // MARK: Layout

    /// (Said over it where the page has no room for it.)
    override var showsNoticesAbove: Bool { true }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        NSSize(width: min(Self.width, maxWidth), height: 600)
    }

    /// The pane's card, beside the rail. (The rail is on the window's own paper: nothing is drawn under it.)
    override var faceRect: NSRect {
        let width = max(0, bounds.width - LibraryRailView.width - 4)
        return NSRect(x: isTrailing ? 4 : LibraryRailView.width, y: Self.inset, width: width, height: max(0, bounds.height - 2 * Self.inset))
            .insetBy(dx: 1.5, dy: 1.5)
    }

    /// What the pane holds.
    private var paneRect: NSRect {
        let face = faceRect
        return NSRect(x: face.minX + 18, y: face.minY + 16, width: max(0, face.width - 36), height: max(0, face.height - 30))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: AereTheme.seed(for: "aere.libraryCard"),
                                     dark: AereTheme.Swatch.isDark(effectiveAppearance), offset: 0)
    }

    override func layout() {
        super.layout()
        // (Between the window's frame and the pane: its longest names would touch the frame.)
        rail.frame = NSRect(x: isTrailing ? bounds.width - LibraryRailView.width : Self.inset, y: 0, width: LibraryRailView.width - Self.inset, height: bounds.height)
        let pane = paneRect
        // The create pill on the title row, right-aligned (the title gives it room); under the empty line when empty.
        let createOnTitleRow = !createButton.isHidden && !showsEmptyCreate
        let titleWidth = min(pane.width, ceil(titleLabel.attributedStringValue.size().width))
        // (4: what a label keeps free beside its text.)
        let oldCreate = settleCreate(onTitleRow: createOnTitleRow, room: pane.width - titleWidth - 4 - 10)
        let createSize = createButton.intrinsicContentSize
        let createHeight = min(createSize.height, 30)
        let titleRoom = createOnTitleRow ? max(0, pane.width - createSize.width - 10) : pane.width
        titleLabel.frame = NSRect(x: pane.minX, y: pane.minY + 4, width: titleRoom, height: 28)
        if createOnTitleRow {
            createButton.frame = NSRect(x: pane.maxX - createSize.width, y: titleLabel.frame.midY - createHeight / 2 + 1,
                                        width: createSize.width, height: createHeight)
        }
        if let oldCreate { playCreate(from: oldCreate) }
        // (It never goes on past the title.)
        let waveRect = NSRect(x: pane.minX - 1, y: titleLabel.frame.maxY - 1, width: min(titleWidth, max(48, min(96, titleWidth * 0.62))), height: 12)
        wave.frame = waveRect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        waveShape.path = Self.wavePath(in: wave.bounds, seed: AereTheme.seed(for: "aere.library.wave.\(section.rawValue)"))
        CATransaction.commit()
        var y = waveRect.maxY + 14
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
        let shown = noticeLabel.fitted(noticeText)
        if noticeLabel.stringValue != shown { noticeLabel.stringValue = shown }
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

    /// Beside a title that leaves its words no room (`room`), the create pill is only its plus sign. Returns a picture of the
    /// pill as it was, when its words come or go in front of the user.
    private func settleCreate(onTitleRow: Bool, room: CGFloat) -> InkGhostView? {
        guard !createButton.isHidden else {
            laidCreate = nil
            return nil
        }
        let hasWords = !onTitleRow || createButton.solidSize(titled: createWords).width <= room
        let title = hasWords ? createWords : "＋"
        let changes = onTitleRow && laidCreate.map { $0.section == section && $0.hasWords != hasWords } == true && motionPlan != nil
        laidCreate = onTitleRow ? (section, hasWords) : nil
        guard createButton.title != title else { return nil }
        if changes { createSettle?.finish() }
        let picture = changes ? InkPicture(of: createButton)?.ghost(createButton.bounds, frame: createButton.frame) : nil
        createButton.title = title
        createButton.invalidateIntrinsicContentSize()
        createButton.needsDisplay = true
        return picture
    }

    private func layoutDetail() {
        let w = detailBox.bounds.width
        detailPicture.frame = NSRect(x: 0, y: 4, width: w, height: Self.detailPictureHeight)
        detailDock.place(on: detailPicture.frame)
        detailTitle.frame = NSRect(x: 0, y: detailPicture.frame.maxY + 8, width: w, height: 18)
        detailInfo.frame = NSRect(x: 0, y: detailTitle.frame.maxY + 1, width: w, height: 16)
    }

    /// The title's short red ink wave.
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
}
