//
//  LibraryCommands.swift
//  Aere Browser
//
//  (M14 Library) The Library in a browser window: ⇧⌘L (a rebindable `BrowserShortcut.showLibrary`), Window ▸ Library,
//  the Command Bar's "Library". Asked again while it is open, it closes.
//
//  What it lists (everything of the current Space's profile; no schema change, it reads what is already stored):
//  - Downloads: this window's `DownloadCenter` items (the same ones the Downloads card lists), newest first.
//  - Reading List (2026-12-10 round 2): the profile's `reading_list` rows, newest first, each with whether its saved
//    copy is on disk (checked off the main actor).
//  - Easels: every Easel of the profile in Today or Pinned (in memory) and the archived ones (the archive table).
//  - Notes: the same for Notes, with the start of their text (one read over `notes`).
//  - Captures: `CaptureStore.list` (decoded thumbnails come later, off the main actor).
//  - Spaces: the profile's Spaces with their pinned and Today counts.
//
//  The card opens at once with what is in memory (downloads, the live Easels and Notes by title, Spaces) and fills in
//  the stored lists when the store answers (`library.loadCount`); each answer replaces the card's content, minus
//  anything the card already deleted. Nothing is read again until it is opened again or an action changes a list.
//
//  Incognito windows open the same card with only Downloads (this window's own): no Easels, Notes, Captures or Spaces
//  are listed there, because a private window keeps none of them.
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
    var spacesSignature = ""
}

extension BrowserWindowController {
    /// The open Library card, if any.
    var libraryCard: LibraryCard? { rootView.overlay?.card as? LibraryCard }

    /// The downloads this window lists (like the Downloads card), newest first.
    private func libraryDownloads() -> [DownloadItem] {
        return engine.downloads.items.filter { listsDownload($0) }.sorted { $0.startedAt > $1.startedAt }
    }

    // MARK: Opening

    /// ⇧⌘L, Window ▸ Library, "Library": the card over the window (closed again by asking again).
    func showLibrary() {
        commandBar.dismiss()
        if let card = libraryCard {
            _ = card
            dismissOverlay()
            return
        }
        let started = CFAbsoluteTimeGetCurrent()
        let profileID = currentSpace.profileID
        let remembered = AereSettings.shared.librarySection.flatMap(LibrarySection.init(rawValue:)) ?? .downloads
        let card = LibraryCard(isPrivate: isIncognito, section: remembered)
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
        library.generation += 1
        let generation = library.generation
        let live = libraryLiveContent(profileID: profileID)
        library.listSignature = Self.librarySignature(of: live)
        library.spacesSignature = Self.librarySpacesSignature(of: live)
        card.setContent(live)
        card.followDownloads { [weak self] in self?.libraryDownloads() ?? [] }
        presentCard(card, .centered, identifier: "aere.libraryOverlay")
        card.layoutSubtreeIfNeeded()
        library.openCount += 1
        library.lastOpenSeconds = CFAbsoluteTimeGetCurrent() - started
        loadLibraryStored(into: card, profileID: profileID, generation: generation, started: started)
    }

    /// Reads the stored lists (archived Easels and Notes, note text, captures) and merges them into the card.
    private func loadLibraryStored(into card: LibraryCard, profileID: UUID, generation: Int, started: CFAbsoluteTime) {
        guard !isIncognito, let store = workspace.store else { return }
        let captureStore = workspace.captures
        Task { [weak self, weak card] in
            guard let self else { return }
            async let archived = self.workspace.archivedTabs(for: profileID, limit: 100_000)
            async let summaries = store.noteSummaries(profileID: profileID)
            async let captures: [CaptureRecord] = Task.detached(priority: .userInitiated) {
                captureStore?.list(profileID: profileID) ?? []
            }.value
            async let reading = Self.libraryReadingList(profileID: profileID)
            async let highlights = HighlightsController.shared.allRecords(profileID: profileID)
            let (archivedRecords, noteSummaries, captureRecords, highlightRecords) = await (archived, summaries, captures, highlights)
            let readingEntries = await reading
            guard let card, self.library.generation == generation, self.libraryCard === card else { return }
            card.updateContent { content in
                var next = self.libraryLiveContent(profileID: profileID)
                self.mergeLibraryStored(into: &next, archived: archivedRecords, summaries: noteSummaries, captures: captureRecords,
                                        removed: card.removedIDs)
                next.readingList = readingEntries.filter { !card.removedIDs.contains($0.id) }
                next.highlights = Self.libraryHighlights(highlightRecords, removed: card.removedIDs)
                content = next
            }
            self.library.lastLoadSeconds = CFAbsoluteTimeGetCurrent() - started
            self.library.loadCount += 1
        }
    }

    /// (QA, #597) The workspace changed while the card is open (an Easel or Note created, renamed, archived, restored or
    /// deleted in another window, a Space created, renamed or deleted): the card follows. A change to what the lists
    /// show re-reads the stored lists (the answer is merged by generation); a change to the Spaces' counts or look only
    /// replaces the Spaces. Everything else the workspace announces (a page title, a load) costs two string compares.
    func libraryWorkspaceDidChange() {
        guard let card = libraryCard, !isIncognito else { return }
        let profileID = currentSpace.profileID
        let live = libraryLiveContent(profileID: profileID)
        let list = Self.librarySignature(of: live)
        let spaces = Self.librarySpacesSignature(of: live)
        if list != library.listSignature {
            library.listSignature = list
            library.spacesSignature = spaces
            // At once: the live Easels and Notes (a note keeps its text snippet when only its place did not change).
            card.updateContent { content in
                let oldNotes = Dictionary(content.notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let liveIDs = Set(live.easels.map(\.id) + live.notes.map(\.id))
                content.easels = live.easels + content.easels.filter { $0.place == .archived && !liveIDs.contains($0.id) }
                content.notes = live.notes.map { entry in
                    if let old = oldNotes[entry.id], old.title == entry.title, old.place == entry.place, old.spaceID == entry.spaceID { return old }
                    return entry
                } + content.notes.filter { $0.place == .archived && !liveIDs.contains($0.id) }
                content.spaces = live.spaces
            }
            reloadLibrary(card, profileID: profileID)
        } else if spaces != library.spacesSignature {
            library.spacesSignature = spaces
            card.updateContent { $0.spaces = live.spaces }
        }
    }

    private static func librarySignature(of content: LibraryContent) -> String {
        var parts: [String] = []
        for entry in content.easels { parts.append("e|\(entry.id)|\(entry.title)|\(entry.place.rawValue)|\(entry.spaceID?.uuidString ?? "")") }
        for entry in content.notes { parts.append("n|\(entry.id)|\(entry.title)|\(entry.place.rawValue)|\(entry.spaceID?.uuidString ?? "")") }
        for space in content.spaces { parts.append("s|\(space.id)|\(space.name)") }
        return parts.joined(separator: "\n")
    }

    private static func librarySpacesSignature(of content: LibraryContent) -> String {
        content.spaces.map { "\($0.id)|\($0.name)|\($0.theme)|\(String(describing: $0.color))|\($0.pinned)|\($0.today)|\($0.isCurrent)" }
            .joined(separator: "\n")
    }

    /// (2026-12-10 round 2) A profile's Reading List with each saved copy checked on disk.
    private static func libraryReadingList(profileID: UUID) async -> [LibraryReadingListEntry] {
        let records = await ReadingList.items(profileID: profileID)
        let withCopy = records.filter { $0.archivePath != nil }.map { (profile: $0.profileID, id: $0.id) }
        let onDisk = withCopy.isEmpty ? [] : await ReadingList.archives.existing(withCopy)
        return records.map { LibraryReadingListEntry(record: $0, hasCopy: onDisk.contains($0.id)) }
    }

    /// (2026-12-10 round 2) The Reading List changed (an add, read / unread, a delete, removed after reading): an open
    /// card of a normal window reads its lists again.
    func libraryReadingListDidChange(removed: UUID? = nil) {
        guard let card = libraryCard, !isIncognito else { return }
        if let removed { card.remove(id: removed) }
        reloadLibrary(card, profileID: currentSpace.profileID)
    }

    /// Rebuilds the card's lists after an action changed them (a capture added to a new Easel).
    private func reloadLibrary(_ card: LibraryCard, profileID: UUID) {
        library.generation += 1
        loadLibraryStored(into: card, profileID: profileID, generation: library.generation, started: CFAbsoluteTimeGetCurrent())
    }

    // MARK: Content

    /// What is in memory: downloads, the live Easels and Notes (titles only), the Spaces with their counts.
    private func libraryLiveContent(profileID: UUID) -> LibraryContent {
        var content = LibraryContent()
        content.downloads = libraryDownloads().map(LibraryDownloadEntry.init(item:))
        guard !isIncognito else { return content }
        let spaces = workspace.spaces.filter { $0.profileID == profileID }
        var names: [UUID: String] = [:]
        for space in spaces { names[space.id] = space.name }
        var counts: [UUID: (pinned: Int, today: Int)] = [:]
        for item in workspace.items.values where item.profileID == profileID {
            guard let spaceID = item.spaceID else { continue }
            switch item.section {
            case .pinned where item.kind != .folder: counts[spaceID, default: (0, 0)].pinned += 1
            case .today where item.kind != .folder: counts[spaceID, default: (0, 0)].today += 1
            default: break
            }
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
        content.spaces = spaces.sorted { $0.sortOrder < $1.sortOrder }.map { space in
            LibrarySpaceEntry(id: space.id, name: space.name, theme: space.theme, color: space.color, icon: space.icon,
                              pinned: counts[space.id]?.pinned ?? 0, today: counts[space.id]?.today ?? 0,
                              isCurrent: space.id == currentSpaceID)
        }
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
    }

    /// (Reading round) Highlights grouped by page: pages by their newest highlight (newest first), a page's highlights
    /// in the order they were made.
    static func libraryHighlights(_ records: [HighlightRecord], removed: Set<UUID>) -> [LibraryHighlightEntry] {
        var pages: [String: [HighlightRecord]] = [:]
        var newest: [String: Date] = [:]
        for record in records where !removed.contains(record.id) {
            pages[record.pageKey, default: []].append(record)
            newest[record.pageKey] = max(newest[record.pageKey] ?? .distantPast, record.createdAt)
        }
        let order = pages.keys.sorted { (newest[$0] ?? .distantPast, $1) > (newest[$1] ?? .distantPast, $0) }
        return order.flatMap { key in
            (pages[key] ?? []).sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id.uuidString < $1.id.uuidString }
                .map(LibraryHighlightEntry.init(record:))
        }
    }

    // MARK: Actions

    private func libraryActions(for card: LibraryCard) -> LibraryActions {
        var actions = LibraryActions()
        actions.openHighlight = { [weak self] record in self?.openHighlight(record) }
        actions.deleteHighlight = { [weak card] record in
            HighlightsController.shared.removeStored(record)
            card?.remove(id: record.id)
            card?.setNotice("Deleted the highlight")
        }
        actions.openDownload = { [weak self] item in self?.engine.downloads.open(item) }
        actions.revealDownload = { [weak self] item in self?.engine.downloads.reveal(item) }
        actions.removeDownload = { [weak self] item in self?.engine.downloads.remove(item) }
        actions.cancelDownload = { [weak self] item in self?.engine.downloads.cancel(item) }
        actions.pauseDownload = { [weak self] item in self?.engine.downloads.pause(item) }
        actions.resumeDownload = { [weak self] item in self?.engine.downloads.resume(item) }
        actions.retryDownload = { [weak self] item in self?.engine.downloads.retry(item) }
        actions.keepOriginalDownloadName = { [weak self] item in self?.engine.downloads.restoreOriginalName(item) }
        actions.openReadingItem = { [weak self] entry in
            guard let self else { return }
            self.dismissOverlay()
            ReadingList.open(entry.record, in: self)
        }
        actions.setReadingItemRead = { [weak card] entry, read in
            card?.updateContent { content in
                guard let index = content.readingList.firstIndex(where: { $0.id == entry.id }) else { return }
                var record = content.readingList[index].record
                record.readAt = read ? Date() : nil
                content.readingList[index] = LibraryReadingListEntry(record: record, hasCopy: content.readingList[index].hasCopy)
            }
            ReadingList.setRead(read, id: entry.id)
        }
        actions.deleteReadingItem = { [weak card] entry in
            guard let card else { return }
            card.remove(id: entry.id)
            ReadingList.delete(entry.record)
            card.setNotice("Deleted “\(entry.record.title)” from the Reading List")
        }
        actions.openEasel = { [weak self, weak card] entry in self?.openFromLibrary(id: entry.id, card: card) }
        actions.openNote = { [weak self, weak card] entry in self?.openFromLibrary(id: entry.id, card: card) }
        // (QA, #597) Where the item is NOW decides how it is deleted, not where the row saw it when the card opened: an
        // Easel archived elsewhere is still in the archive, one restored elsewhere is live again.
        actions.deleteEasel = { [weak self, weak card] entry in
            guard let self, let card else { return }
            if self.workspace.items[entry.id]?.kind == .easel {
                self.deleteEasel(entry.id)
            } else {
                Task { await self.workspace.deleteArchived(entry.id) }
            }
            card.remove(id: entry.id)
            card.setNotice("Deleted “\(entry.title)”")
        }
        actions.deleteNote = { [weak self, weak card] entry in
            guard let self, let card else { return }
            if self.workspace.items[entry.id]?.kind == .note {
                self.deleteNote(entry.id)
            } else {
                Task { await self.workspace.deleteArchived(entry.id) }
            }
            card.remove(id: entry.id)
            card.setNotice("Deleted “\(entry.title)”")
        }
        actions.switchToSpace = { [weak self] entry in
            guard let self else { return }
            self.dismissOverlay()
            if entry.id != self.currentSpaceID, self.workspace.space(entry.id) != nil { self.switchToSpace(entry.id, animated: true) }
        }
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
