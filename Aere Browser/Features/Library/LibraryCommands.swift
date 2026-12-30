//
//  LibraryCommands.swift
//  Aere Browser
//
//  (M14 Library; 2026-12-14 the drawer) The Library in a browser window: ⇧⌘L (a rebindable
//  `BrowserShortcut.showLibrary`), Window ▸ Library, the Command Bar's "Library" and the last row of the recent downloads
//  open the drawer, which moves the sidebar and the page aside; asked again while it is open, it closes. The + card's and the
//  Command Bar's Downloads and Archived Tabs open it on Downloads, and on History's "Tabs put away". The sidebar's shelf
//  button and the "Saved to Downloads" note open the recent downloads instead (`shelfPressed`, `RecentDownloadsCard`).
//
//  What it lists (everything of the current Space's profile; no schema change, it reads what is already stored):
//  - Downloads: this window's `DownloadCenter` items, newest first.
//  - History: the archive (tabs, Sketchbooks and Notes put away, newest first) and the profile's visited pages
//    (`historyEntries`, the newest `historyLimit`).
//  - Reading List and Highlights: the profile's, every page (`readingListItems`, `highlights(profileID:)`).
//  - Sketchbooks: every Easel of the profile in Today or Pinned (in memory) and the archived ones (the archive table).
//  - Notes: the same for Notes, with the start of their text (one read over `notes`).
//  - Captures: `CaptureStore.list` (decoded thumbnails come later, off the main actor).
//
//  - Artifacts: the profile's (`AereArtifacts.list`, in memory); the drawer follows `AereArtifacts.changed`.
//
//  The drawer opens at once with what is in memory (downloads, the live Easels and Notes by title) and fills in the
//  stored lists when the store answers (`library.loadCount`); each answer replaces the drawer's content, minus anything
//  the drawer already deleted. Nothing is read again until it is opened again or an action changes a list.
//
//  (Managing things) Removing is at once, with Undo. What goes when:
//  - notes, Sketchbooks, tabs put away, captures, Reading List pages, downloads: off every list now, gone for good when the
//    Undo is over, the window closes or Aere quits (`ItemDeletions`). After a crash they are back, or (a download) off
//    the list with its file untouched.
//  - pages in History, highlights: gone from the store now; Undo writes them again (`deletePages`, `removeHighlight`).
//
//  Incognito windows open the same drawer with only Downloads (this window's own).
//

import AppKit
import Foundation

/// A window's Library bookkeeping (timings and recorded Finder reveals for tests).
@MainActor
final class LibraryWindowState {
    /// Times the card was opened.
    var openCount = 0
    /// Seconds from the request to the card on screen with its first (in-memory) content and rows built.
    var lastOpenSeconds: TimeInterval = 0
    /// Seconds from the request until the stored lists were merged in; `loadCount` counts those merges.
    var lastLoadSeconds: TimeInterval = 0
    var loadCount = 0
    /// Bumped for each open and each reload; an older answer is dropped.
    var generation = 0
    /// Under tests "Show in Finder" is recorded here instead of switching to Finder.
    var revealedFiles: [URL] = []
    /// What the open card's Easel / Note / Space lists were built from (ids, titles, places, Space names); a change in
    /// the workspace that alters it re-reads the stored lists (QA, #597).
    var listSignature = ""
    /// The change of the highlights the open card's list has (`HighlightsController.revision`), and who tells about new ones.
    var highlightsRevision = 0
    var highlightsObserver: UUID?
}

extension BrowserWindowController {
    /// The open Library card, if any.
    var libraryCard: LibraryCard? { rootView.overlay?.card as? LibraryCard }

    /// The downloads this window lists (like the Downloads card), newest first.
    private func libraryDownloads() -> [DownloadItem] {
        return engine.downloads.items.filter { listsDownload($0) }.sorted { $0.startedAt > $1.startedAt }
    }

    /// (Agent experience PR C) The profile's artifacts with their projects' names, newest change first (none in a
    /// private window).
    private func libraryArtifacts(profileID: UUID) -> [LibraryArtifactEntry] {
        guard !isIncognito else { return [] }
        let live = Set(ProjectSpaces.allChats.map(\.projectKey))
        return AereArtifacts.list(profileID: profileID).map { artifact in
            LibraryArtifactEntry(id: artifact.id, number: artifact.number, title: artifact.title, kind: artifact.kind,
                                 version: artifact.latestVersion, maker: ArtifactLook.maker(artifact, liveChats: live),
                                 projectID: artifact.projectID, projectName: AereProjects.project(artifact.projectID)?.name ?? "Project",
                                 updatedAt: artifact.updatedAt, thumbnail: ArtifactLook.thumbnailStamp(artifact))
        }
    }

    // MARK: Opening

    /// The footer's shelf button (owner's pick 2026-12-27, "One button"): the newest downloads, with the way to the Library
    /// below them. While the Library is open it closes that, and pressed again it closes the menu.
    func shelfPressed() {
        if libraryCard != nil || downloadsMenu != nil { dismissOverlay() } else { showDownloadsMenu() }
    }

    /// The open recent downloads menu, if any.
    var downloadsMenu: RecentDownloadsCard? { rootView.overlay?.card as? RecentDownloadsCard }

    /// The newest downloads at the shelf button, or out of the note about them where that is.
    func showDownloadsMenu() {
        guard downloadsMenu == nil else { return }
        // (The Library lists them all.)
        guard libraryCard == nil else { return showLibrary(section: .downloads) }
        commandBar.dismiss()
        // A sidebar that slid in stays while the menu is up.
        if rootView.isSidebarRevealed {
            rootView.finishFloatingSlide()
            rootView.floating.holdForOverlay()
        }
        rootView.layoutSubtreeIfNeeded()
        let menu = RecentDownloadsCard(isAtCorner: rootView.downloadTag.tail != .below, note: rootView.takeDownloadNote())
        menu.actions = downloadActions(for: menu)
        let (open, reveal, openFolder) = (menu.actions.openDownload, menu.actions.revealDownload, menu.actions.openDownloadsFolder)
        // What leaves Aere for the file closes it.
        menu.actions.openDownload = { [weak self] item in
            open(item)
            self?.dismissOverlay()
        }
        menu.actions.revealDownload = { [weak self] item in
            reveal(item)
            self?.dismissOverlay()
        }
        menu.onOpenFolder = { [weak self] in
            openFolder()
            self?.dismissOverlay()
        }
        menu.onLibrary = { [weak self] in self?.showLibrary(section: .downloads) }
        menu.follow { [weak self] in self?.libraryDownloads() ?? [] }
        let place: (OverlayCardView) -> Void = { [weak rootView] card in
            if let menu = card as? RecentDownloadsCard { rootView?.placeDownloadsMenu(menu) }
        }
        presentCard(menu, .placed(place), identifier: "aere.downloadsMenuOverlay")
    }

    /// How many visited pages History lists.
    static let libraryHistoryLimit = 400

    /// ⇧⌘L, Window ▸ Library, "Library", the downloads menu's Library: the drawer beside the sidebar (closed
    /// again by asking again). `section` opens it on that section (Downloads, Archived Tabs); asked with a section
    /// while it is open, it switches to that section instead of closing.
    func showLibrary(section: LibrarySection? = nil, filter: LibraryHistoryFilter? = nil) {
        commandBar.dismiss()
        if let card = libraryCard {
            if let section {
                // (Review) Asked for a section (+ ▸ Downloads / Archived Tabs): show it, never close.
                if card.sections.contains(section) { card.select(section) }
                if let filter { card.setFilter(filter) }
            } else {
                dismissOverlay()
            }
            return
        }
        // A drawer on its way out hands over from where it is (`LibraryPush.move`); one that only fades is over.
        if rootView.libraryPush.target == 1 {
            for outgoing in rootView.outgoingOverlays where outgoing.isDrawer { (outgoing.card as? OverlayChoreography)?.landMotion() }
        }
        noteMove(.library)
        let started = CFAbsoluteTimeGetCurrent()
        let profileID = currentSpace.profileID
        let remembered = AereSettings.shared.librarySection.flatMap(LibrarySection.init(rawValue:)) ?? .downloads
        let card = LibraryCard(isPrivate: isIncognito, section: section ?? remembered)
        if let filter { card.setFilter(filter) }
        card.archiveRetention = workspace.archiveRetention
        card.actions = libraryActions(for: card)
        card.onSectionChange = { [weak self] section in
            if self?.isIncognito == false { AereSettings.shared.setLibrarySection(section.rawValue) }
        }
        library.highlightsRevision = HighlightsController.shared.revision
        library.highlightsObserver = HighlightsController.shared.addObserver { [weak self] in self?.libraryHighlightsDidChange() }
        let observer = library.highlightsObserver
        card.onClosed = { [weak self, weak card] in
            HighlightsController.shared.removeObserver(observer)
            guard let self, let card, self.capture.libraryNoticeOwner == ObjectIdentifier(card) else { return }
            self.capture.libraryNotice = nil
            self.capture.libraryNoticeOwner = nil
            if self.capture.card == nil { self.capture.picture = nil }
        }
        capture.libraryNoticeOwner = ObjectIdentifier(card)
        capture.libraryNotice = { [weak self, weak card] text, _, outcome in
            guard let self, let card else { return }
            // (The button that copied says so.)
            if outcome == .copied { card.copyButton.flashDone() }
            card.setNotice(outcome == .copied ? "" : text)
            if case .addedToEasel? = outcome { self.reloadLibrary(card, profileID: profileID) }
        }
        card.isTrailing = rootView.isSidebarOnRight
        card.push = rootView.libraryPush
        // (On the window's paper, a Space's colour included.)
        card.rail.appearance = rootView.sidebar.appearance
        // A sidebar that slid in is pushed aside like a docked one, and stays while the drawer is open. One on its way out goes.
        rootView.finishFloatingSlide()
        if rootView.isSidebarRevealed { rootView.floating.holdForOverlay() }
        library.generation += 1
        let generation = library.generation
        let live = libraryLiveContent(profileID: profileID)
        library.listSignature = Self.librarySignature(of: live) + "\n" + libraryTabSignature(profileID: profileID)
        card.setContent(live)
        card.followArtifacts { [weak self] in self?.libraryArtifacts(profileID: profileID) ?? [] }
        card.followDownloads { [weak self] in self?.libraryDownloads() ?? [] }
        rootView.downloadTag.fold()  // the drawer says it all now
        presentCard(card, .drawer(trailing: rootView.isSidebarOnRight), identifier: "aere.libraryOverlay")
        card.layoutSubtreeIfNeeded()
        library.openCount += 1
        library.lastOpenSeconds = CFAbsoluteTimeGetCurrent() - started
        loadLibraryStored(into: card, profileID: profileID, generation: generation, started: started)
    }

    /// The sidebar beside the open Library opens something on the page: the Library lets it back.
    func leaveLibrary() {
        if libraryCard != nil { dismissOverlay() }
    }

    /// Reads the stored lists (archived Easels and Notes, note text, captures) and merges them into the card.
    private func loadLibraryStored(into card: LibraryCard, profileID: UUID, generation: Int, started: CFAbsoluteTime) {
        guard !isIncognito, let store = workspace.store else {
            // Nothing stored to wait for: what is live is all there is.
            card.hasStoredContent = true
            card.updateContent { _ in }
            return
        }
        let captureStore = workspace.captures
        Task { [weak self, weak card] in
            guard let self else { return }
            async let archived = self.workspace.archivedTabs(for: profileID, limit: 100_000)
            async let summaries = store.noteSummaries(profileID: profileID)
            async let captures: [CaptureRecord] = Task.detached(priority: .userInitiated) {
                captureStore?.list(profileID: profileID) ?? []
            }.value
            async let readings = store.readingListItems(profileID: profileID)
            async let highlights = store.highlights(profileID: profileID)
            async let visits = self.workspace.historyEntries(profileID: profileID, limit: Self.libraryHistoryLimit)
            let (archivedRecords, noteSummaries, captureRecords, visitHits) = await (archived, summaries, captures, visits)
            let (readingRecords, highlightRecords) = await (readings, highlights)
            guard let card, self.library.generation == generation, self.libraryCard === card else { return }
            card.hasStoredContent = true
            card.updateContent { content in
                var next = self.libraryLiveContent(profileID: profileID)
                self.mergeLibraryStored(into: &next, archived: archivedRecords, summaries: noteSummaries, captures: captureRecords,
                                        removed: card.removedIDs)
                // What waits for its Undo to end is still in the store.
                next.readings = readingRecords.filter { !card.removedIDs.contains($0.id) && !self.workspace.deletions.isPending($0.id) }
                    .map(LibraryReadingEntry.init(record:))
                next.highlights = highlightRecords.map(LibraryHighlightEntry.init(record:))
                next.visits = visitHits.map { LibraryVisitEntry(hit: $0, profileID: profileID) }
                content = next
            }
            self.library.lastLoadSeconds = CFAbsoluteTimeGetCurrent() - started
            self.library.loadCount += 1
        }
    }

    /// (QA, #597) The workspace changed while the drawer is open (an Easel or Note created, renamed, archived, restored or
    /// deleted in another window, a Space created, renamed or deleted): the drawer follows. A change to what the lists
    /// show re-reads the stored lists (the answer is merged by generation). Everything else the workspace announces (a
    /// page title, a load) costs one string compare.
    func libraryWorkspaceDidChange() {
        guard let card = libraryCard, !isIncognito else { return }
        let profileID = currentSpace.profileID
        let live = libraryLiveContent(profileID: profileID)
        let list = Self.librarySignature(of: live) + "\n" + libraryTabSignature(profileID: profileID)
        if list != library.listSignature {
            library.listSignature = list
            // At once: the live Easels and Notes (a note keeps its text snippet when only its place did not change).
            card.updateContent { content in
                let oldNotes = Dictionary(content.notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let liveIDs = Set(live.easels.map(\.id) + live.notes.map(\.id))
                content.easels = live.easels + content.easels.filter { $0.place == .archived && !liveIDs.contains($0.id) }
                content.notes = live.notes.map { entry in
                    if let old = oldNotes[entry.id], old.title == entry.title, old.place == entry.place, old.spaceID == entry.spaceID { return old }
                    return entry
                } + content.notes.filter { ($0.place == .archived || $0.place == .elsewhere) && !liveIDs.contains($0.id) }
            }
            reloadLibrary(card, profileID: profileID)
        }
    }

    /// A page was added to the Reading List, read or removed, here or in another window.
    func libraryReadingListDidChange() {
        guard let card = libraryCard, !isIncognito else { return }
        reloadLibrary(card, profileID: currentSpace.profileID)
    }

    /// (Sync) Notes came from another device, or went there.
    func libraryNotesDidChange() {
        guard let card = libraryCard, !isIncognito else { return }
        reloadLibrary(card, profileID: currentSpace.profileID)
    }

    private func libraryHighlightsDidChange() {
        let revision = HighlightsController.shared.revision
        guard revision != library.highlightsRevision, let card = libraryCard, !isIncognito else { return }
        library.highlightsRevision = revision
        reloadLibrary(card, profileID: currentSpace.profileID)
    }

    /// (Review) The profile's live tabs: a tab put away (or restored) while the drawer is open changes it, so History's
    /// "Tabs you put away" reads the archive again.
    private func libraryTabSignature(profileID: UUID) -> String {
        workspace.items.values.filter { $0.profileID == profileID && $0.kind == .tab }.map(\.id.uuidString).sorted()
            .joined(separator: ",")
    }

    private static func librarySignature(of content: LibraryContent) -> String {
        var parts: [String] = []
        for entry in content.easels { parts.append("e|\(entry.id)|\(entry.title)|\(entry.place.rawValue)|\(entry.spaceID?.uuidString ?? "")") }
        for entry in content.notes { parts.append("n|\(entry.id)|\(entry.title)|\(entry.place.rawValue)|\(entry.spaceID?.uuidString ?? "")") }
        for entry in content.archived { parts.append("a|\(entry.id)") }
        return parts.joined(separator: "\n")
    }

    /// Rebuilds the card's lists after an action changed them (a capture added to a new Easel).
    private func reloadLibrary(_ card: LibraryCard, profileID: UUID) {
        library.generation += 1
        loadLibraryStored(into: card, profileID: profileID, generation: library.generation, started: CFAbsoluteTimeGetCurrent())
    }

    // MARK: Content

    /// What is in memory: downloads, the live Easels and Notes (titles only).
    private func libraryLiveContent(profileID: UUID) -> LibraryContent {
        var content = LibraryContent()
        content.downloads = libraryDownloads().map(LibraryDownloadEntry.init(item:))
        guard !isIncognito else { return content }
        content.artifacts = libraryArtifacts(profileID: profileID)
        let spaces = workspace.spaces.filter { $0.profileID == profileID }
        var names: [UUID: String] = [:]
        for space in spaces { names[space.id] = space.name }
        for item in workspace.items.values where item.profileID == profileID {
            guard let spaceID = item.spaceID else { continue }
            let place: LibraryPlace = item.section == .pinned ? .pinned : .today
            switch item.kind {
            case .easel:
                let updated = workspace.easels[item.id]?.updatedAt ?? item.lastActiveAt
                content.easels.append(LibraryEaselEntry(id: item.id, title: item.title, place: place, spaceID: spaceID,
                                                        spaceName: names[spaceID] ?? "", updatedAt: updated))
            case .note:
                content.notes.append(LibraryNoteEntry(id: item.id, title: item.title, text: "", place: place, spaceID: spaceID,
                                                      spaceName: names[spaceID] ?? "", updatedAt: item.lastActiveAt))
            default:
                break
            }
        }
        content.easels.sort { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        content.notes.sort { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        return content
    }

    private func mergeLibraryStored(into content: inout LibraryContent, archived: [ArchivedTabRecord], summaries: [NoteSummary],
                                    captures: [CaptureRecord], removed: Set<UUID>) {
        var names: [UUID: String] = [:]
        for space in workspace.spaces { names[space.id] = space.name }
        let summaryByID = Dictionary(summaries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Live notes: the text after the title and the time of the last save.
        content.notes = content.notes.map { entry in
            guard let summary = summaryByID[entry.id] else { return entry }
            return LibraryNoteEntry(id: entry.id, title: entry.title, text: summary.text, place: entry.place, spaceID: entry.spaceID,
                                    spaceName: entry.spaceName, updatedAt: summary.updatedAt)
        }
        let liveIDs = Set(content.easels.map(\.id) + content.notes.map(\.id))
        let archivedByID = Dictionary(archived.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for record in archived where record.kind == "easel" && !liveIDs.contains(record.id) && !removed.contains(record.id) {
            content.easels.append(LibraryEaselEntry(id: record.id, title: record.title, place: .archived, spaceID: record.spaceID,
                                                    spaceName: record.spaceID.flatMap { names[$0] } ?? "", updatedAt: record.archivedAt))
        }
        for summary in summaries where !summary.isShown && !liveIDs.contains(summary.id) && !removed.contains(summary.id) {
            // Only notes the archive still holds: a stray `notes` row with no sidebar row and no archive row isn't listed.
            guard let record = archivedByID[summary.id], record.kind == "note" else { continue }
            let title = summary.title.isEmpty ? record.title : summary.title
            content.notes.append(LibraryNoteEntry(id: summary.id, title: title, text: summary.text, place: record.isFromSync ? .elsewhere : .archived,
                                                  spaceID: record.spaceID, spaceName: record.spaceID.flatMap { names[$0] } ?? "",
                                                  updatedAt: record.isFromSync ? summary.updatedAt : record.archivedAt))
        }
        content.easels.sort { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        content.notes.sort { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        content.captures = captures.filter { !removed.contains($0.id) && !workspace.deletions.isPending($0.id) }.map(LibraryCaptureEntry.init(record:))
        // History's "Tabs you put away": everything the archive holds (tabs, Sketchbooks, Notes), newest first.
        // (Nobody put away what sync brought: it is under Notes.)
        content.archived = archived.filter { !removed.contains($0.id) && !$0.isFromSync }.sorted { $0.archivedAt > $1.archivedAt }
            .map { record in
                var record = record
                if let name = titleCenter.name(of: record.id) { record.title = name }
                return LibraryArchivedEntry(record: record, spaceName: record.spaceID.flatMap { names[$0] } ?? "")
            }
    }

    // MARK: Deleting

    /// The same delete as in the sidebar: at once, with Undo (`deleteItem`, `ItemDeletions`). (QA, #597) Where the item is
    /// NOW decides how, not where the row saw it when the card opened: an Easel archived elsewhere is in the archive, one
    /// restored elsewhere is live again.
    private func deleteFromLibrary(_ id: UUID, kind: SidebarItemKind, title: String) {
        if workspace.items[id]?.kind == kind {
            deleteItem(id)
        } else {
            let shown = libraryCard?.content.archived.first { $0.id == id }?.record.profileID
            workspace.deletions.begin(id, kind: kind, profileID: shown ?? currentSpace.profileID, in: window)
            offerLibraryUndo([id], message: "Deleted “\(title)”")
            return
        }
        libraryCard?.remove([id])
        libraryCard?.setNotice("Deleted “\(title)”")
    }

    /// `ids` wait in `workspace.deletions`: off the open drawer, with the Undo.
    func offerLibraryUndo(_ ids: [UUID], message: String) {
        let toast = showUndoToast(message) { [weak self] in
            guard let self else { return true }
            let isBack = self.workspace.deletions.cancel(ids)
            self.libraryItemsAreBack(ids)
            return isBack || ids.contains { self.workspace.items[$0] != nil }
        }
        if ids.count == 1 { toast.itemID = ids[0] }
        libraryCard?.remove(Set(ids))
        libraryCard?.setNotice(message)
    }

    /// Undo brought something back: an open drawer lists it again.
    func libraryItemIsBack(_ id: UUID) { libraryItemsAreBack([id]) }

    private func libraryItemsAreBack(_ ids: [UUID]) {
        guard let card = libraryCard, !isIncognito else { return }
        card.putBack(Set(ids))
        reloadLibrary(card, profileID: currentSpace.profileID)
    }

    /// "Remove from Reading List" (the row, and its saved copy when the Undo is over).
    func removeFromReadingList(_ record: ReadingListRecord) {
        ReadingList.remove(record, from: workspace, in: window)
        let title = record.title.isEmpty ? record.host : record.title
        offerLibraryUndo([record.id], message: "Removed “\(title.count > 60 ? "\(title.prefix(60))…" : title)” from Reading List")
    }

    static let historyToastIdentifier = "aere.historyUndo"

    /// Pages leave History now. Undo writes them again with their titles, visit counts and times (and their place in the AI
    /// history index), but not what was cleared meanwhile. `changed` runs each time History is different.
    private func deletePages(_ pages: AereStore.HistoryPages, profileID: UUID, message: String, changed: @escaping () -> Void) {
        let workspace = workspace
        let taken = workspace.takeHistory(profileID: profileID, pages)
        Task {
            await taken.arrive()
            changed()
        }
        showUndoToastAsync(message, identifier: Self.historyToastIdentifier) {
            let isBack = await workspace.putBack(taken)
            if isBack { changed() }
            return isBack
        }
    }

    /// One page, or every page of its site, from the History on screen (`profileID`'s; the window may show another Space by
    /// now). `leave` takes the ones it is asked about off that list.
    func deleteFromHistory(_ hit: HistoryHit, profileID: UUID, wholeSite: Bool,
                           leave: (_ isDeleted: (HistoryHit) -> Bool, _ message: String) -> Void, changed: @escaping () -> Void) {
        let url = hit.url
        let site = Workspace.site(ofHost: url.host() ?? "")
        let isWhole = wholeSite && !site.isEmpty
        let title = hit.title.isEmpty ? (url.host() ?? url.absoluteString) : hit.title
        let message = isWhole ? "Deleted every page of \(site) from History" : "Deleted “\(title.count > 60 ? "\(title.prefix(60))…" : title)” from History"
        leave({ isWhole ? AereStore.host(of: $0.url, isWithin: site) : $0.url == url }, message)
        deletePages(isWhole ? .site(site) : .page(url), profileID: profileID, message: message, changed: changed)
    }

    private func deleteFromHistory(_ entry: LibraryVisitEntry, wholeSite: Bool, card: LibraryCard?) {
        library.generation += 1  // an answer already on its way still has them
        deleteFromHistory(entry.hit, profileID: entry.profileID, wholeSite: wholeSite, leave: { isDeleted, message in
            card?.updateContent { $0.visits.removeAll { isDeleted($0.hit) } }
            card?.setNotice(message)
        }) { [weak self, weak card] in
            guard let self, let card, self.libraryCard === card else { return }
            self.reloadLibrary(card, profileID: self.currentSpace.profileID)
        }
    }

    /// A download leaves the list and its file goes to the Trash, unless it isn't the one that was saved any more: that one
    /// stays. `keepsFile`: it stays anyway.
    private func removeDownload(_ item: DownloadItem, keepsFile: Bool = false, card: (any DownloadListCard)?) {
        let file = DownloadCenter.file(of: item)
        let isTrashing = file == .same && !keepsFile
        // (Its ending says what it is, and the line's end what became of it.)
        let whole = item.displayName, name = whole.count > 40 ? "\(whole.prefix(28))…\(whole.suffix(11))" : whole
        let removed = "Removed “\(name)” from the list"
        let message = switch file {
        case .never: removed
        case .gone: "\(removed). Its file wasn’t found."
        case .same where isTrashing: "Moved “\(name)” to the Trash"
        case .other where !keepsFile: "\(removed). Its file has changed, so it stays."
        case .same, .other: "\(removed). The file stays."
        }
        removeDownloads([item], trashing: isTrashing, message: message, card: card)
    }

    /// Off the list with Undo; `trashing`: the file goes to the Trash when the Undo is over (see `DownloadCenter.letGo`). With
    /// the list cleared meanwhile Undo only saves the file.
    private func removeDownloads(_ items: [DownloadItem], trashing: Bool = false, message: String, card: (any DownloadListCard)?) {
        let downloads = engine.downloads
        let ids = downloads.takeOff(items, trashing: trashing)
        guard !ids.isEmpty else { return }
        workspace.deletions.begin(ids, in: window) { [weak self] ids in
            for item in downloads.letGo(ids) {
                let isListed = downloads.items.contains { $0 === item }
                self?.rootView.pageNotice.show("“\(item.displayName)” couldn’t be moved to the Trash\(isListed ? ", so it’s back on the list" : "").", kind: .problem)
            }
        }
        showUndoToast(message) { [weak self] in
            let wasInTime = self?.workspace.deletions.cancel(ids) == true
            let isBack = downloads.putBack(ids)
            (self?.rootView.overlay?.card as? any DownloadListCard)?.downloadsChanged()
            if wasInTime, trashing, !isBack, let item = items.first {
                self?.rootView.pageNotice.show("“\(item.displayName)” stays where it is. The list was cleared.", kind: .info)
                return true
            }
            return isBack
        }
        card?.downloadsChanged()
        (card as? LibraryCard)?.setNotice(message)
    }

    /// The Library has a line for what was done; the recent downloads menu leaves it to the page's notice.
    private func say(_ text: String, in card: (any DownloadListCard)?) {
        if let library = card as? LibraryCard { library.setNotice(text) } else { rootView.pageNotice.show(text, kind: .info) }
    }

    // MARK: Actions

    /// What can be done with a download, from the Library or the recent downloads menu.
    func downloadActions(for card: any DownloadListCard) -> LibraryActions {
        var actions = LibraryActions()
        actions.openDownload = { [weak self] item in self?.engine.downloads.open(item) }
        actions.revealDownload = { [weak self] item in self?.engine.downloads.reveal(item) }
        actions.removeDownload = { [weak self, weak card] item in
            self?.removeDownload(item, card: card)
        }
        actions.takeDownloadOffList = { [weak self, weak card] item in
            self?.removeDownload(item, keepsFile: true, card: card)
        }
        actions.cancelDownload = { [weak self] item in self?.engine.downloads.cancel(item) }
        actions.pauseDownload = { [weak self] item in self?.engine.downloads.pause(item) }
        actions.resumeDownload = { [weak self] item in self?.engine.downloads.resume(item) }
        actions.retryDownload = { [weak self] item in self?.engine.downloads.retry(item) }
        actions.keepOriginalDownloadName = { [weak self] item in self?.engine.downloads.restoreOriginalName(item) }
        actions.copyDownloadLink = { [weak self, weak card] item in
            guard let url = item.sourceURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            self?.say("Copied the download link", in: card)
        }
        actions.openDownloadsFolder = { [weak self] in self?.engine.downloads.openFolder() }
        actions.markDownloadsSeen = { [weak self] ids in self?.markDownloadsSeen(ids) }
        return actions
    }

    private func libraryActions(for card: LibraryCard) -> LibraryActions {
        var actions = downloadActions(for: card)
        actions.clearDownloads = { [weak self, weak card] in
            guard let self else { return }
            self.removeDownloads(self.engine.downloads.items.filter { self.listsDownload($0) }, message: "Cleared the list. The files stay.",
                                 card: card)
        }
        actions.favicon = { [weak self] url in
            guard let self, let url, let profile = self.currentProfile?.tabProfile else { return nil }
            return self.workspace.engine.favicon(for: url, profile: profile)
        }
        actions.restoreArchived = { [weak self, weak card] entry in
            guard let self else { return }
            // Back to the Space it came from; when that Space is gone or now belongs to another profile, the current
            // Space or another of the record's own profile (review: Sketchbooks and Notes only come back there).
            let profileID = entry.record.profileID
            let space = entry.record.spaceID.flatMap { self.workspace.space($0) }.flatMap { $0.profileID == profileID ? $0 : nil }
                ?? (self.currentSpace.profileID == profileID ? self.currentSpace : nil)
                ?? self.workspace.spaces.first { $0.profileID == profileID }
                ?? self.currentSpace
            Task { [weak self, weak card] in
                guard let self else { return }
                let item = await self.workspace.restoreArchived(entry.id, into: space)
                guard let item else {
                    // Gone (expired, deleted) or kept in the archive: read the archive again rather than guess.
                    card?.setNotice("Couldn’t bring that back here.")
                    if let card { self.reloadLibrary(card, profileID: self.currentSpace.profileID) }
                    return
                }
                card?.remove([entry.id])
                if self.currentSpaceID != space.id, self.workspace.space(space.id) != nil {
                    // (Review) The slide lands on the Space's saved selection: make that the restored tab first, and
                    // (Projects) its side the tabs: or the slide would land on the Space's chats.
                    self.workspace.setSelectedItem(item.id, in: space)
                    ProjectSides.set(.tabs, for: space.id)
                    self.dismissOverlay()
                    self.switchToSpace(space.id, animated: true)
                } else {
                    self.dismissOverlay()
                }
                if self.currentSpaceID == space.id {
                    self.showTabsSide(forOwnTab: item.id)
                    self.selectTab(id: item.id)
                }
            }
        }
        actions.clearArchive = { [weak self, weak card] in
            guard let self, let card else { return }
            // (LIB-1) Only what the link says: put-away Notes and Sketchbooks stay (they are deleted one at a time). All the tabs
            // of the profile the drawer shows, also one put away since it read its lists.
            let profileID = card.content.archived.first?.record.profileID ?? self.currentSpace.profileID
            Task {
                let ids = await self.workspace.clearTabsPutAway(for: profileID, in: self.window) { !self.isClosingWindow }
                if !ids.isEmpty { self.offerLibraryUndo(ids, message: "Cleared the tabs you put away") }
            }
        }
        actions.deleteArchived = { [weak self] entry in
            guard let self else { return }
            switch entry.record.kind {
            case "note": self.deleteFromLibrary(entry.id, kind: .note, title: entry.title)
            case "easel": self.deleteFromLibrary(entry.id, kind: .easel, title: entry.title)
            default:
                self.workspace.deletions.beginTabsPutAway([entry.id], in: self.window)
                self.offerLibraryUndo([entry.id], message: "Deleted “\(entry.title)”")
            }
        }
        actions.deleteVisit = { [weak self, weak card] entry in self?.deleteFromHistory(entry, wholeSite: false, card: card) }
        actions.deleteSite = { [weak self, weak card] entry in self?.deleteFromHistory(entry, wholeSite: true, card: card) }
        actions.copyLink = { [weak card] address in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(address, forType: .string)
            card?.setNotice("Copied the link")
        }
        actions.openReading = { [weak self] entry in
            guard let self else { return }
            self.dismissOverlay()
            ReadingList.open(entry.record, in: self)
        }
        actions.openSavedCopy = { [weak self] entry in
            guard let self else { return }
            self.dismissOverlay()
            ReadingList.showSavedCopy(entry.record, in: self)
        }
        actions.setRead = { entry, isRead in ReadingList.setRead(isRead, id: entry.id) }
        actions.removeReading = { [weak self] entry in self?.removeFromReadingList(entry.record) }
        actions.openHighlight = { [weak self] entry in self?.openHighlight(entry.record) }
        actions.editHighlight = { [weak self] entry in self?.showHighlightEditor(entry.record) }
        actions.sendHighlightToNote = { [weak self, weak card] entry in
            if let title = self?.sendHighlightsToNote([entry.record]) { card?.setNotice("Sent to the note “\(title)” in Today.") }
        }
        actions.addHighlightToEasel = { [weak self, weak card] entry in
            if let title = self?.addHighlightsToEasel([entry.record]) { card?.setNotice("Added to the Sketchbook “\(title)”.") }
        }
        actions.removeHighlight = { [weak self, weak card] entry in
            card?.updateContent { $0.highlights.removeAll { $0.id == entry.id } }
            self?.removeHighlight(entry.record)
        }
        actions.openVisit = { [weak self] entry in
            guard let self else { return }
            self.dismissOverlay()
            _ = self.openTab(url: entry.hit.url)
        }
        // (2026-12-15) The create pill: like File ▸ New Note / New Sketchbook / Capture Region, from the drawer. The drawer
        // closes with its exit motion first, so the new item is selected (and a note has the insertion point) after it.
        actions.create = { [weak self] section in
            guard let self, !self.isIncognito else { return }
            switch section {
            case .notes:
                self.dismissOverlay()
                self.newNote()
            case .easels:
                self.dismissOverlay()
                self.newEasel()
            case .captures:
                self.captureRegion()  // closes the drawer itself before the picker comes up
            case .downloads, .history, .readingList, .highlights, .artifacts:
                break
            }
        }
        actions.openEasel = { [weak self, weak card] entry in self?.openFromLibrary(id: entry.id, card: card) }
        actions.openNote = { [weak self, weak card] entry in self?.openFromLibrary(id: entry.id, card: card) }
        actions.deleteEasel = { [weak self] entry in self?.deleteFromLibrary(entry.id, kind: .easel, title: entry.title) }
        actions.deleteNote = { [weak self] entry in self?.deleteFromLibrary(entry.id, kind: .note, title: entry.title) }
        actions.renameEasel = { [weak self, weak card] entry, name in
            guard let self else { return }
            do { try self.workspace.renameEasel(entry.id, to: name) } catch { return AereSound.beep() }
            // (A live one is told by the workspace; one put away only by the store.)
            if let card, self.workspace.items[entry.id] == nil { self.reloadLibrary(card, profileID: self.currentSpace.profileID) }
        }
        // (PR C) An artifact opens in its own tab: the Library isn't a project's page, so there may be no chat to open beside.
        actions.openArtifact = { [weak self] entry in
            guard let self else { return }
            self.dismissOverlay()
            self.openArtifactTab(entry.id)
        }
        actions.artifactMenu = { [weak self] entry, rename in self?.artifactItemMenu(entry.id, rename: rename)?.build() }
        actions.renameArtifact = { [weak self] entry, name in self?.renameArtifact(entry.id, to: name) }
        actions.deleteArtifact = { [weak self] entry in self?.deleteArtifact(entry.id) }
        actions.artifactPicture = { entry in AereArtifacts.artifact(entry.id).flatMap(ArtifactLook.picture) }
        actions.captureFile = { [weak self] record in
            self?.workspace.captures?.fileURL(profileID: record.profileID, id: record.id) ?? URL(fileURLWithPath: "/dev/null")
        }
        actions.liveEaselDocument = { [weak self] entry in
            entry.place == .archived ? nil : self?.workspace.easels[entry.id]?.document
        }
        actions.easelDocument = { [weak self] entry in
            await self?.workspace.store?.storedEaselDocument(entry.id)
        }
        actions.copyCapture = { [weak self, weak card] record in
            self?.withLibraryPicture(record, card: card) { $0.copyCapture($1) }
        }
        actions.addCaptureToEasel = { [weak self, weak card] record in
            self?.withLibraryPicture(record, card: card) { $0.addCaptureToEasel($1, choice: .lastUsed) }
        }
        actions.revealCapture = { [weak self] record in
            guard let self, let url = self.workspace.captures?.fileURL(profileID: record.profileID, id: record.id) else { return }
            if self.isTesting {
                self.library.revealedFiles.append(url)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        actions.openCapturePage = { [weak self, weak card] record in
            guard let self, let url = record.sourceURL.flatMap(URL.init(string:)),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                card?.setNotice("This capture has no page to open.")
                return
            }
            self.dismissOverlay()
            _ = self.openTab(url: url)
        }
        actions.deleteCapture = { [weak self, weak card] record in
            guard let self, let card else { return }
            // The files stay until the Undo is over.
            self.workspace.deletions.begin([record.id], in: self.window) { [captures = self.workspace.captures, thumbnails = card.thumbnails] _ in
                captures?.delete(profileID: record.profileID, id: record.id)
                thumbnails.forgetPicture(named: "\(record.id.uuidString).png")
            }
            self.offerLibraryUndo([record.id], message: record.title.isEmpty ? "Deleted the capture" : "Deleted “\(record.title)”")
        }
        actions.renameCapture = { [weak self, weak card] record, name in
            let name = PageText.singleLine(name, limit: CaptureStore.maxTitleLength)
            guard let self, let card, !name.isEmpty else { return AereSound.beep() }
            self.workspace.captures?.rename(profileID: record.profileID, id: record.id, to: name)
            self.reloadLibrary(card, profileID: self.currentSpace.profileID)
        }
        return actions
    }

    /// Opens an Easel or Note from the Library: a live one is selected (its Space shown first), an archived one is
    /// restored into the current Space through the same path as the archive drawer.
    private func openFromLibrary(id: UUID, card: LibraryCard?) {
        // (QA, #597) What the item is now decides: an item restored elsewhere is live, one archived elsewhere is restored.
        if workspace.items[id] != nil, reveal(itemID: id) {
            dismissOverlay()
            return
        }
        let space = currentSpace
        Task { [weak self, weak card] in
            guard let self else { return }
            let item = await self.workspace.restoreArchived(id, into: space)
            if item == nil, self.workspace.items[id] != nil, self.reveal(itemID: id) {
                self.dismissOverlay()
                return
            }
            guard let item else {
                card?.remove([id])
                card?.setNotice("That item is gone: it expired or was deleted.")
                return
            }
            self.dismissOverlay()
            guard self.currentSpaceID == space.id else { return }
            self.showTabsSide(forOwnTab: item.id)
            self.selectTab(id: item.id)
        }
    }

    /// Reads a capture's picture file and hands it to the capture destinations (Copy, Add to Easel) that
    /// `CaptureCommands.swift` already has.
    private func withLibraryPicture(_ record: CaptureRecord, card: LibraryCard?,
                                    _ run: @escaping (BrowserWindowController, CapturedPicture) -> Void) {
        guard let url = workspace.captures?.fileURL(profileID: record.profileID, id: record.id) else { return }
        Task { [weak self, weak card] in
            let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
            guard let self else { return }
            guard let data, !data.isEmpty else {
                card?.remove([record.id])
                card?.setNotice("The picture file is gone.")
                return
            }
            let rendered = RenderedCapture(png: data, pixelWidth: record.pixelWidth, pixelHeight: record.pixelHeight, thumbnail: Data())
            let picture = CapturedPicture(rendered: rendered, kind: record.kind, sourceURL: record.sourceURL.flatMap(URL.init(string:)),
                                          title: record.title, cutNote: nil, date: record.date, record: record)
            run(self, picture)
        }
    }
}
