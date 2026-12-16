//
//  LibraryCommands.swift
//  Aere Browser
//
//  (M14 Library; 2026-12-14 the drawer) The Library in a browser window: ⇧⌘L (a rebindable
//  `BrowserShortcut.showLibrary`), Window ▸ Library, the Command Bar's "Library" and the sidebar footer's Library button
//  open the drawer over the sidebar's column; asked again while it is open, it closes (with its exit motion). The +
//  card's and the Command Bar's Downloads and Archived Tabs open it on Downloads, and on History's "Tabs put away".
//
//  What it lists (everything of the current Space's profile; no schema change, it reads what is already stored):
//  - Downloads: this window's `DownloadCenter` items, newest first.
//  - History: the archive (tabs, Sketchbooks and Notes put away, newest first) and the profile's visited pages
//    (`historyEntries`, the newest `historyLimit`).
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

    /// The footer's Library button: while downloads have something to show (running, paused, new) it opens on Downloads.
    func showLibraryFromFooter() {
        showLibrary(section: rootView.sidebar.libraryButton.activity == .idle || libraryCard != nil ? nil : .downloads)
    }

    /// How many visited pages History lists.
    static let libraryHistoryLimit = 400

    /// ⇧⌘L, Window ▸ Library, "Library", the footer's Library button: the drawer over the sidebar's column (closed
    /// again by asking again). `section` opens it on that section (Downloads, Archived Tabs); asked with a section
    /// while it is open, it switches to that section instead of closing.
    func showLibrary(section: LibrarySection? = nil, filter: LibraryHistoryFilter? = nil) {
        commandBar.dismiss()
        if let card = libraryCard {
            if let section {
                // (Review) Asked for a section (the download tag, + ▸ Downloads / Archived Tabs): show it, never close.
                if card.sections.contains(section) { card.select(section) }
                if let filter { card.setFilter(filter) }
            } else {
                dismissOverlay()
            }
            return
        }
        // (Review) A drawer still leaving lands at once, so its page and the new one's never overlap.
        for outgoing in rootView.outgoingOverlays where outgoing.card is LibraryCard {
            (outgoing.card as? OverlayChoreography)?.landMotion()
        }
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
        card.onClosed = { [weak self, weak card] in
            guard let self, let card, self.capture.libraryNoticeOwner == ObjectIdentifier(card) else { return }
            self.capture.libraryNotice = nil
            self.capture.libraryNoticeOwner = nil
            if self.capture.card == nil { self.capture.picture = nil }
        }
        capture.libraryNoticeOwner = ObjectIdentifier(card)
        capture.libraryNotice = { [weak self, weak card] text, _, outcome in
            guard let self, let card else { return }
            card.setNotice(text)
            if case .addedToEasel? = outcome { self.reloadLibrary(card, profileID: profileID) }
        }
        // The sidebar's tab list turns away like a page while the drawer opens (not when the sidebar floats hidden).
        card.opensFromTrailingEdge = rootView.isSidebarOnRight
        card.pageSource = { [weak self] in
            guard let self, !self.rootView.floatsSidebar else { return nil }
            return self.rootView.sidebar.scrollView
        }
        library.generation += 1
        let generation = library.generation
        let live = libraryLiveContent(profileID: profileID)
        library.listSignature = Self.librarySignature(of: live) + "\n" + libraryTabSignature(profileID: profileID)
        card.setContent(live)
        card.followArtifacts { [weak self] in self?.libraryArtifacts(profileID: profileID) ?? [] }
        card.followDownloads { [weak self] in self?.libraryDownloads() ?? [] }
        rootView.downloadTag.fold()  // the drawer says it all now
        presentCard(card, .drawer(trailing: rootView.isSidebarOnRight, inset: LibraryCard.inset), identifier: "aere.libraryOverlay")
        card.layoutSubtreeIfNeeded()
        library.openCount += 1
        library.lastOpenSeconds = CFAbsoluteTimeGetCurrent() - started
        loadLibraryStored(into: card, profileID: profileID, generation: generation, started: started)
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
            async let visits = self.workspace.historyEntries(profileID: profileID, limit: Self.libraryHistoryLimit)
            let (archivedRecords, noteSummaries, captureRecords, visitHits) = await (archived, summaries, captures, visits)
            guard let card, self.library.generation == generation, self.libraryCard === card else { return }
            card.hasStoredContent = true
            card.updateContent { content in
                var next = self.libraryLiveContent(profileID: profileID)
                self.mergeLibraryStored(into: &next, archived: archivedRecords, summaries: noteSummaries, captures: captureRecords,
                                        removed: card.removedIDs)
                next.visits = visitHits.map(LibraryVisitEntry.init(hit:))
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
                } + content.notes.filter { $0.place == .archived && !liveIDs.contains($0.id) }
            }
            reloadLibrary(card, profileID: profileID)
        }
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
            content.notes.append(LibraryNoteEntry(id: summary.id, title: title, text: summary.text, place: .archived,
                                                  spaceID: record.spaceID, spaceName: record.spaceID.flatMap { names[$0] } ?? "",
                                                  updatedAt: record.archivedAt))
        }
        content.easels.sort { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        content.notes.sort { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        content.captures = captures.filter { !removed.contains($0.id) }.map(LibraryCaptureEntry.init(record:))
        // History's "Tabs you put away": everything the archive holds (tabs, Sketchbooks, Notes), newest first.
        content.archived = archived.filter { !removed.contains($0.id) }.sorted { $0.archivedAt > $1.archivedAt }
            .map { record in
                var record = record
                if let name = titleCenter.name(of: record.id) { record.title = name }
                return LibraryArchivedEntry(record: record, spaceName: record.spaceID.flatMap { names[$0] } ?? "")
            }
    }

    // MARK: Deleting notes and Sketchbooks

    /// The same delete as in the sidebar: at once, with Undo (`deleteItem`, `ItemDeletions`). (QA, #597) Where the item is
    /// NOW decides how, not where the row saw it when the card opened: an Easel archived elsewhere is in the archive, one
    /// restored elsewhere is live again.
    private func deleteFromLibrary(_ id: UUID, kind: SidebarItemKind, title: String) {
        if workspace.items[id]?.kind == kind {
            deleteItem(id)
        } else {
            workspace.deletions.begin(id, kind: kind, profileID: currentSpace.profileID, in: window)
            let toast = showUndoToast("Deleted “\(title)”") { [weak self] in
                guard let self else { return true }
                let isBack = self.workspace.deletions.cancel(id)
                self.libraryItemIsBack(id)
                return isBack || self.workspace.items[id] != nil
            }
            toast.itemID = id
        }
        libraryCard?.remove(id: id)
        libraryCard?.setNotice("Deleted “\(title)”")
    }

    /// Undo brought back a note or Sketchbook: an open drawer lists it again.
    func libraryItemIsBack(_ id: UUID) {
        guard let card = libraryCard, !isIncognito else { return }
        card.putBack(id: id)
        reloadLibrary(card, profileID: currentSpace.profileID)
    }

    // MARK: Actions

    private func libraryActions(for card: LibraryCard) -> LibraryActions {
        var actions = LibraryActions()
        actions.openDownload = { [weak self] item in self?.engine.downloads.open(item) }
        actions.revealDownload = { [weak self] item in self?.engine.downloads.reveal(item) }
        actions.removeDownload = { [weak self] item in self?.engine.downloads.remove(item) }
        actions.cancelDownload = { [weak self] item in self?.engine.downloads.cancel(item) }
        actions.pauseDownload = { [weak self] item in self?.engine.downloads.pause(item) }
        actions.resumeDownload = { [weak self] item in self?.engine.downloads.resume(item) }
        actions.retryDownload = { [weak self] item in self?.engine.downloads.retry(item) }
        actions.keepOriginalDownloadName = { [weak self] item in self?.engine.downloads.restoreOriginalName(item) }
        actions.copyDownloadLink = { [weak card] item in
            guard let url = item.sourceURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            card?.setNotice("Copied the download link")
        }
        actions.openDownloadsFolder = { [weak self] in self?.engine.downloads.openFolder() }
        actions.clearDownloads = { [weak self] in
            guard let self else { return }
            self.engine.downloads.clearInactive { self.listsDownload($0) }
        }
        actions.markDownloadsSeen = { [weak self] ids in self?.markDownloadsSeen(ids) }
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
                card?.remove(id: entry.id)
                if self.currentSpaceID != space.id, self.workspace.space(space.id) != nil {
                    // (Review) The slide lands on the Space's saved selection: make that the restored tab first, and
                    // put the tab list back at once so the outgoing list doesn't slide out empty.
                    self.workspace.setSelectedItem(item.id, in: space)
                    self.dismissOverlay()
                    card?.landMotion()
                    self.switchToSpace(space.id, animated: true)
                } else {
                    self.dismissOverlay()
                }
                if self.currentSpaceID == space.id { self.selectTab(id: item.id) }
            }
        }
        actions.clearArchive = { [weak self, weak card] in
            guard let self, let card else { return }
            // (LIB-1) Only what the link says: put-away Notes and Sketchbooks stay (they are deleted one at a time).
            self.workspace.clearArchive(for: self.currentSpace.profileID, kinds: ["tab"])
            card.updateContent { content in
                content.archived.removeAll { $0.record.kind == "tab" }
            }
            card.setNotice("Cleared the tabs you put away")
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
            case .downloads, .history, .artifacts:
                break
            }
        }
        actions.openEasel = { [weak self, weak card] entry in self?.openFromLibrary(id: entry.id, card: card) }
        actions.openNote = { [weak self, weak card] entry in self?.openFromLibrary(id: entry.id, card: card) }
        actions.deleteEasel = { [weak self] entry in self?.deleteFromLibrary(entry.id, kind: .easel, title: entry.title) }
        actions.deleteNote = { [weak self] entry in self?.deleteFromLibrary(entry.id, kind: .note, title: entry.title) }
        // (PR C) An artifact opens in its own tab: the Library isn't a project's page, so there may be no chat to open beside.
        actions.openArtifact = { [weak self] entry in
            guard let self else { return }
            self.dismissOverlay()
            self.openArtifactTab(entry.id)
        }
        actions.artifactMenu = { [weak self] entry in self?.artifactCardMenu(entry.id) }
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
            self.workspace.captures?.delete(profileID: record.profileID, id: record.id)
            card.thumbnails.forgetPicture(named: "\(record.id.uuidString).png")
            card.remove(id: record.id)
            card.setNotice("Deleted the capture")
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
                card?.remove(id: id)
                card?.setNotice("That item is gone: it expired or was deleted.")
                return
            }
            self.dismissOverlay()
            if self.currentSpaceID == space.id { self.selectTab(id: item.id) }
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
                card?.remove(id: record.id)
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
