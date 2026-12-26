//
//  ReadingList.swift
//  Aere Browser
//
//  (2026-12-10 round 2) Safari's Reading List in Aere: "Add to Reading List" keeps a page to read later, with an
//  excerpt and a saved copy for offline reading. The Library lists them (Reading List).
//
//  Entry points:
//    • the page's right-click menu, "Add to Reading List" (`aere.menu.addToReadingList`), added by chaining
//      `WebKitTab.pageMenuDecorator` (`ReadingListFeature.install()`);
//    • `ReadingList.perform(in:)` for the Command Bar and menus (the Peek page when a Peek is open, else the focused
//      tab), `ReadingList.add(tabID:in:)` for a sidebar row's menu;
//    • `open`, `setRead`, `showSavedCopy` and `BrowserWindowController.removeFromReadingList` (`remove`: Undo, then `delete`) from
//      the Library's Reading List.
//
//  What an add keeps (per profile, `reading_list`, schema v25): the page's address (http(s) only; user name and
//  password removed; fragment and query kept as the page shows them), a one-line title, the first ~200 characters of
//  the page's reader text (`extractAIPageText`, run in the "aere" world) and, when the page has finished loading, a
//  web archive of it (`ReadingListArchiveStore`; ≤ `maxItemBytes` per item, ≤ `maxTotalBytes` in all, the oldest
//  copies dropped first). Adding a page already in the list moves it to the top, unread, with a fresh copy. Private
//  windows never keep anything (a quiet notice says so).
//
//  Reading: opening an item marks it read (Safari's rule) and opens the live page in a new tab, or selects a tab of
//  the Space already showing it. If that load fails for a network reason, the saved copy is shown in
//  `ReadingListViewerCard` (scripts off, no cookies). With "Remove items after reading" on
//  (`aere.readingList.removeAfterReading`, default off) an opened item is removed when its tab goes to another page or
//  closes.
//
//  Profiles: rows cascade with their profile; a deleted profile's folder is removed when the workspace announces the
//  change (`ReadingListWorkspaceWatcher`) and, as a backstop, any folder of a profile that no longer exists is removed
//  the first time the list is used in a launch.
//

import AppKit
import WebKit

extension AereSettings {
    static let readingListRemoveAfterReadingKey = "aere.readingList.removeAfterReading"

    /// Settings ▸ Tabs & Spaces "Remove Reading List items after reading" (default off).
    var readingListRemovesAfterReading: Bool {
        defaults.object(forKey: Self.readingListRemoveAfterReadingKey) as? Bool ?? false
    }

    func setReadingListRemovesAfterReading(_ on: Bool) {
        guard on != readingListRemovesAfterReading else { return }
        defaults.set(on, forKey: Self.readingListRemoveAfterReadingKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

/// The feature's one launch entry point (idempotent).
@MainActor
enum ReadingListFeature {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let previous = WebKitTab.pageMenuDecorator
        WebKitTab.pageMenuDecorator = { tab, menu in
            previous?(tab, menu)
            guard let window = tab.webView?.window,
                  let controller = AereAppController.shared.browserControllers.first(where: { $0.window === window })
            else { return }
            ReadingList.decoratePageMenu(menu, for: tab, in: controller)
        }
    }
}

@MainActor
enum ReadingList {
    static let defaultMaxItemBytes = 20 * 1_024 * 1_024
    static let defaultMaxTotalBytes = 500 * 1_024 * 1_024
    /// A saved copy bigger than this is not kept (the item says "No saved copy"). Tests lower it.
    static var maxItemBytes = defaultMaxItemBytes
    /// All saved copies together (every profile); the oldest go first. Tests lower it.
    static var maxTotalBytes = defaultMaxTotalBytes

    // MARK: Test bookkeeping

    /// Adds still running ("<profile>|<address>"): a second add of the same page while one runs is ignored. Deleting the page
    /// ends the one running, so the next add is its own.
    private(set) static var addsInFlight: [String: UUID] = [:]
    /// Adds that stored a row, and adds refused (private window, not a web page, no page).
    private(set) static var addCount = 0
    private(set) static var refusedCount = 0
    private(set) static var lastAdded: ReadingListRecord?
    /// Times the saved copy was shown because the live page failed.
    private(set) static var viewerShownCount = 0
    /// Items removed by "Remove items after reading".
    private(set) static var removedAfterReading: [UUID] = []

    static func resetForTests() {
        maxItemBytes = defaultMaxItemBytes
        maxTotalBytes = defaultMaxTotalBytes
        for watch in watches.values { watch.cancel() }
        watches = [:]
        addsInFlight = [:]
        addCount = 0
        refusedCount = 0
        lastAdded = nil
        viewerShownCount = 0
        removedAfterReading = []
        for watcher in watchers.values { watcher.workspace?.removeObserver(watcher) }
        watchers = [:]
        sweptRoots = []
        workspaceForTests = nil
        removing = [:]
    }

    // MARK: Store and files

    /// The unit tests' own one.
    static var workspaceForTests: Workspace?
    private static var workspace: Workspace? { workspaceForTests ?? AereAppController.shared.workspace }
    static var store: AereStore? { workspace?.store }

    private static var archiveStore: ReadingListArchiveStore?
    /// The saved copies of this launch (or test session): `<storage root>/ReadingList/`.
    static var archives: ReadingListArchiveStore {
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot
        if let archiveStore, archiveStore.storageRoot == root { return archiveStore }
        let made = ReadingListArchiveStore(storageRoot: root)
        archiveStore = made
        return made
    }

    /// A profile's items, newest first (empty in a store-less session).
    static func items(profileID: UUID) async -> [ReadingListRecord] {
        await store?.readingListItems(profileID: profileID) ?? []
    }

    // MARK: Page menu

    static func decoratePageMenu(_ menu: NSMenu, for tab: WebKitTab, in window: BrowserWindowController) {
        guard !window.isIncognito, !tab.profile.isIncognito,
              ReadingListText.storableURL(Workspace.pageOnScreenURL(of: tab) ?? tab.state.url) != nil,
              menu.item(withIdentifier: "aere.menu.addToReadingList") == nil else { return }
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        menu.addAction("Add to Reading List", "aere.menu.addToReadingList") { [weak window, weak tab] in
            guard let window, let tab else { return }
            Task { await add(tab: tab, in: window) }
        }
    }

    // MARK: Adding

    /// Command Bar / menu entry: the Peek's page when a Peek is open, else the focused tab's.
    static func perform(in window: BrowserWindowController) {
        if window.isIncognito { return refuse("Private windows don't keep a Reading List.", in: window) }
        if window.hasNoPageSelected { return refuse("Add to Reading List works on web pages.", in: window) }
        guard let tab = (window.peek?.tab ?? window.selectedTab) as? WebKitTab else {
            return refuse("There's no page to add.", in: window)
        }
        Task { await add(tab: tab, in: window) }
    }

    /// A sidebar row's "Add to Reading List": a loaded tab is added like the page on screen; a sleeping one with its
    /// address and title only (no excerpt or saved copy, so it is never woken).
    static func add(tabID: UUID, in window: BrowserWindowController) {
        if window.isIncognito { return refuse("Private windows don't keep a Reading List.", in: window) }
        guard let item = window.workspace.items[tabID], item.kind == .tab else { return }
        if let tab = item.tab as? WebKitTab, tab.isLoaded {
            Task { await add(tab: tab, in: window) }
        } else {
            let url = item.url, title = item.title, profileID = item.profileID
            Task { await add(url: url, title: title, profileID: profileID, tab: nil, in: window) }
        }
    }

    /// Adds the page `tab` shows.
    @discardableResult
    static func add(tab: WebKitTab, in window: BrowserWindowController?) async -> ReadingListRecord? {
        if tab.profile.isIncognito || window?.isIncognito == true {
            refuse("Private windows don't keep a Reading List.", in: window)
            return nil
        }
        let url = Workspace.pageOnScreenURL(of: tab) ?? tab.state.url
        return await add(url: url, title: tab.state.title, profileID: tab.profile.id, tab: tab, in: window)
    }

    @discardableResult
    static func add(url: URL?, title: String, profileID: UUID, tab: WebKitTab?, in window: BrowserWindowController?) async -> ReadingListRecord? {
        await add(url: url, title: title, profileID: profileID, in: window) { url in
            guard let tab, isFinished(tab, showing: url) else { return nil }
            let text = await tab.extractAIPageText()
            let title = PageText.singleLine(tab.state.title).isEmpty ? nil : tab.state.title
            return PageCopy(title: title, excerpt: text.map { ReadingListText.excerpt(from: $0.text, title: $0.title) }, archive: await webArchive(of: tab))
        }
    }

    /// What a page that has finished loading adds to its address.
    struct PageCopy {
        var title: String?
        var excerpt: String?
        var archive: Data?
    }

    /// `page`: the copy of the page at the address that is stored, nil when it isn't on screen.
    @discardableResult
    static func add(url rawURL: URL?, title rawTitle: String, profileID: UUID, in window: BrowserWindowController?,
                    page: (URL) async -> PageCopy?) async -> ReadingListRecord? {
        guard let store else { return nil }
        guard let url = ReadingListText.storableURL(rawURL) else {
            refuse("Only web pages can be added to the Reading List.", in: window)
            return nil
        }
        if let workspace = window?.workspace { attach(workspace) }
        let key = key(profileID, url.absoluteString)
        // Removed a moment ago, with its Undo still up: it is wanted again. Before anything waits, or the Undo could end
        // meanwhile and take the page and its saved copy; also when an add of it is still running.
        if let id = removing.removeValue(forKey: key), workspace?.deletions.cancel(id) == true {
            for browser in AereAppController.shared.browserControllers {
                browser.undoToasts.filter { $0.itemID == id }.forEach { $0.removeFromSuperview() }
                browser.libraryCard?.putBack([id])
            }
        }
        // It is wanted whatever becomes of the tab it was opened in ("Remove items after reading"). Offline that tab still shows the
        // saved copy.
        for watch in watches.values where Self.key(watch.record.profileID, watch.record.url) == key { watch.keepsPage = true }
        guard addsInFlight[key] == nil else { return nil }
        let run = UUID()
        addsInFlight[key] = run
        defer { if addsInFlight[key] == run { addsInFlight[key] = nil } }

        let existing = await store.readingListItem(profileID: profileID, url: url.absoluteString)
        let id = existing?.id ?? UUID()
        var title = ReadingListText.title(rawTitle, url: url)
        var excerpt = existing?.excerpt ?? ""
        let copy = await page(url)
        if let text = copy?.excerpt { excerpt = text }
        if let shown = copy?.title { title = ReadingListText.title(shown, url: url) }
        let archive = copy?.archive

        var archivePath = existing?.archivePath
        var tooBig = false
        if let archive {
            // Deleted while the copy was being taken (QA #1368): don't write a file nobody lists, don't bring it back.
            if existing != nil, await store.readingListItem(id: id) == nil { return nil }
            guard addsInFlight[key] == run else { return nil }
            let result = await archives.write(archive, profileID: profileID, id: id, maxItemBytes: maxItemBytes,
                                              maxTotalBytes: maxTotalBytes)
            archivePath = result.kept ? ReadingListArchiveStore.relativePath(profileID: profileID, id: id) : nil
            tooBig = !result.kept
            store.clearReadingListArchives(ids: result.dropped)
        }
        // Deleted during the write: the file just written belongs to no row.
        let isDeleted = if archive != nil, existing != nil { await store.readingListItem(id: id) == nil } else { false }
        guard addsInFlight[key] == run, !isDeleted else {
            if archive != nil { archives.delete(profileID: profileID, id: id) }
            return nil
        }
        let record = ReadingListRecord(id: id, profileID: profileID, url: url.absoluteString, title: title, excerpt: excerpt,
                                       addedAt: Date(), readAt: nil, archivePath: archivePath)
        store.saveReadingListItem(record)
        for watch in watches.values where watch.record.id == id { watch.record = record }
        addCount += 1
        lastAdded = record
        var message = existing == nil ? "Added to Reading List" : "Moved to the top of your Reading List"
        if tooBig { message += " (too big to save a copy)" }
        window?.rootView.pageNotice.show(message, kind: .saved)
        listsDidChange()
        return record
    }

    /// The page has finished loading the address being added (only then is its copy worth keeping).
    private static func isFinished(_ tab: WebKitTab, showing url: URL) -> Bool {
        tab.isLoaded && !tab.isClosed && !tab.state.isLoading && tab.state.navigationFailure == nil && !tab.state.isCrashed
            && ReadingListText.samePage(Workspace.pageOnScreenURL(of: tab), url)
    }

    private static func webArchive(of tab: WebKitTab) async -> Data? {
        guard let webView = tab.webView else { return nil }
        return await withCheckedContinuation { continuation in
            webView.createWebArchiveData { result in continuation.resume(returning: try? result.get()) }
        }
    }

    private static func refuse(_ message: String, in window: BrowserWindowController?) {
        refusedCount += 1
        window?.rootView.pageNotice.show(message, kind: .problem)
    }

    // MARK: Changing items

    static func setRead(_ read: Bool, id: UUID) {
        store?.setReadingListReadAt(read ? Date() : nil, id: id)
        listsDidChange()
    }

    private static func key(_ profileID: UUID, _ address: String) -> String { "\(profileID.uuidString)|\(address)" }

    /// The last removal of each page (`key`), for an add that comes before its Undo is over.
    private static var removing: [String: UUID] = [:]

    /// Off the list, with an Undo in `window` (`workspace.deletions`); deleted when that is over.
    static func remove(_ record: ReadingListRecord, from workspace: Workspace, in window: NSWindow?) {
        let key = key(record.profileID, record.url)
        removing[key] = record.id
        workspace.deletions.begin([record.id], in: window) { _ in
            removing[key] = nil
            delete(record)
        }
    }

    /// Deletes an item and its saved copy.
    static func delete(_ record: ReadingListRecord) {
        workspace?.deletions.cancel(record.id)
        addsInFlight[key(record.profileID, record.url)] = nil
        store?.deleteReadingListItem(id: record.id)
        archives.delete(profileID: record.profileID, id: record.id)
        for (tabID, watch) in watches where watch.record.id == record.id {
            watch.cancel()
            watches[tabID] = nil
        }
        listsDidChange()
    }

    /// (Sync) Deleted on another device: its saved copy goes here too, and an Undo that was still up has nothing to bring back.
    static func wasRemovedElsewhere(_ id: UUID, profileID: UUID) {
        workspace?.deletions.cancel(id)
        archives.delete(profileID: profileID, id: id)
        for (tabID, watch) in watches where watch.record.id == id {
            watch.cancel()
            watches[tabID] = nil
        }
    }

    /// Open Library drawers read the list again.
    static func listsDidChange() {
        for browser in AereAppController.shared.browserControllers { browser.libraryReadingListDidChange() }
    }

    // MARK: Opening

    /// Opens an item: marks it read, selects a tab of the Space showing it or opens a new one, and watches that tab
    /// (saved copy on a network failure, "Remove items after reading").
    static func open(_ record: ReadingListRecord, in window: BrowserWindowController) {
        guard !window.isIncognito, let url = record.pageURL else { return }
        attach(window.workspace)
        var record = record
        if record.isUnread {
            record.readAt = Date()
            store?.setReadingListReadAt(record.readAt, id: record.id)
        }
        let match = window.workspace.visibleTabItems(in: window.currentSpace).first { item in
            guard item.kind == .tab, item.profileID == record.profileID else { return false }
            let shown = item.tab.map { Workspace.pageOnScreenURL(of: $0) ?? $0.state.url } ?? item.url
            return ReadingListText.samePage(shown, url)
        }
        let tab: BrowserTabHandle?
        if let match {
            window.showTabsSide(forOwnTab: match.id)
            window.selectTab(id: match.id)
            tab = window.workspace.tab(for: match)
        } else {
            tab = window.openTab(url: url)
        }
        if let tab { watch(tab, record: record, of: window.workspace, in: window) }
        listsDidChange()
    }

    /// Shows an item's saved copy over the window at once (a reader asking for it; the Library's "Saved Copy").
    static func showSavedCopy(_ record: ReadingListRecord, in window: BrowserWindowController, tab: BrowserTabHandle? = nil) {
        guard let path = record.archivePath, archives.fileURL(forRelativePath: path) != nil else {
            window.rootView.pageNotice.show("There's no saved copy of this page.", kind: .problem)
            return
        }
        let archives = archives
        Task {
            let data = await archives.read(profileID: record.profileID, id: record.id, maxBytes: maxItemBytes)
            guard let data else {
                store?.clearReadingListArchives(ids: [record.id])
                window.rootView.pageNotice.show("The saved copy is gone.", kind: .problem)
                listsDidChange()
                return
            }
            presentViewer(record, data: data, in: window, tab: tab)
        }
    }

    private static func presentViewer(_ record: ReadingListRecord, data: Data, in window: BrowserWindowController,
                                      tab: BrowserTabHandle?) {
        let card = ReadingListViewerCard(record: record, archive: data, savedAt: record.addedAt)
        card.onClose = { [weak window] in window?.dismissOverlay() }
        card.onTryAgain = { [weak window, weak tab] in
            guard let window else { return }
            window.dismissOverlay()
            if let tab, window.workspace.items[tab.id] != nil {
                watches[tab.id]?.viewerShown = false
                tab.reload()
            } else {
                // Shown without a failing tab (or that tab is gone): try the live page in a tab.
                open(record, in: window)
            }
        }
        card.onOpenLink = { [weak window] url in
            guard let window else { return }
            window.dismissOverlay()
            window.openTab(url: url)
        }
        viewerShownCount += 1
        window.presentCard(card, .centered, identifier: "aere.readingListViewerOverlay")
    }

    /// The open saved-copy card of a window, if any.
    static func viewer(in window: BrowserWindowController) -> ReadingListViewerCard? {
        window.rootView.overlay?.card as? ReadingListViewerCard
    }

    // MARK: Watching opened items

    private(set) static var watches: [UUID: ReadingListWatch] = [:]

    static func watch(_ tab: BrowserTabHandle, record: ReadingListRecord, of workspace: Workspace, in window: BrowserWindowController?) {
        watches[tab.id]?.cancel()
        let watch = ReadingListWatch(tab: tab, record: record, workspace: workspace, window: window)
        watches[tab.id] = watch
        watch.start()
    }

    /// A network failure the saved copy stands in for.
    static func isNetworkFailure(_ failure: NavigationFailure) -> Bool {
        guard failure.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed].contains(failure.code)
    }

    fileprivate static func watchFailed(_ watch: ReadingListWatch, tab: BrowserTabHandle) {
        guard let window = watch.window, watch.record.archivePath != nil else { return }
        if viewer(in: window) != nil {
            watch.viewerShown = false  // another copy is showing: this one may still be wanted later (QA #1370)
            return
        }
        // Only over the tab the window shows: a background tab's failure waits until it is selected.
        guard window.selectedTab?.id == tab.id else {
            watch.viewerShown = false
            return
        }
        showSavedCopy(watch.record, in: window, tab: tab)
    }

    fileprivate static func watchEnded(_ watch: ReadingListWatch, read: Bool) {
        watches[watch.tabID] = nil
        watch.cancel()
        guard read, !watch.keepsPage, AereSettings.shared.readingListRemovesAfterReading else { return }
        removedAfterReading.append(watch.record.id)
        delete(watch.record)
    }

    // MARK: Workspace changes (closed tabs, deleted profiles)

    private static var watchers: [ObjectIdentifier: ReadingListWorkspaceWatcher] = [:]
    private static var sweptRoots: Set<URL> = []
    /// A copy younger than this may belong to an add whose row isn't written yet: never swept.
    static let orphanGrace: TimeInterval = 120

    /// Starts following a persistent workspace (once): closed tabs end their watches, deleted profiles lose their
    /// saved copies. The first use in a launch also removes folders of profiles that no longer exist.
    static func attach(_ workspace: Workspace) {
        guard !workspace.isIncognito else { return }
        watchers = watchers.filter { $0.value.workspace != nil }
        let key = ObjectIdentifier(workspace)
        if watchers[key] == nil {
            let watcher = ReadingListWorkspaceWatcher(workspace: workspace)
            watchers[key] = watcher
            workspace.addObserver(watcher)
        }
        let root = archives.storageRoot
        if !sweptRoots.contains(root) {
            sweptRoots.insert(root)
            archives.removeFolders(notIn: Set(workspace.profiles.map(\.id)))
            // Copies no row names (a crash between the file and its row, a row deleted by hand): QA #1369.
            if let store = workspace.store {
                let archives = archives
                Task {
                    let known = Set(await store.readingListArchivePaths().keys)
                    archives.removeUnlisted(keeping: known, olderThan: Date().addingTimeInterval(-orphanGrace))
                }
            }
        }
    }

    fileprivate static func workspaceDidChange(_ workspace: Workspace, watcher: ReadingListWorkspaceWatcher) {
        let profiles = Set(workspace.profiles.map(\.id))
        for removed in watcher.knownProfiles.subtracting(profiles) {
            archives.removeProfile(removed)
        }
        watcher.knownProfiles = profiles
        for watch in Array(watches.values) where workspace.items[watch.tabID] == nil && watch.workspace === workspace {
            watchEnded(watch, read: true)
        }
    }

    /// From `Workspace.deleteProfile`. An add that still runs stores nothing.
    static func profileWasDeleted(_ id: UUID) {
        addsInFlight = addsInFlight.filter { !$0.key.hasPrefix("\(id.uuidString)|") }
        archives.removeProfile(id)
    }
}

/// Follows one tab opened from the Reading List.
@MainActor
final class ReadingListWatch {
    let tabID: UUID
    /// As it was opened, or added again since.
    var record: ReadingListRecord
    /// Added again since: it stays on the list when this ends.
    var keepsPage = false
    weak var window: BrowserWindowController?
    weak var workspace: Workspace?
    private weak var tab: BrowserTabHandle?
    private var loop: ObservationLoop?
    /// The tab showed the item's page (live, or its saved copy after a failure).
    private(set) var reachedPage = false
    var viewerShown = false

    init(tab: BrowserTabHandle, record: ReadingListRecord, workspace: Workspace, window: BrowserWindowController?) {
        tabID = tab.id
        self.record = record
        self.window = window
        self.workspace = workspace
        self.tab = tab
    }

    func start() {
        loop = ObservationLoop { [weak self] in self?.check() }
    }

    func cancel() {
        loop?.cancel()
        loop = nil
    }

    private func check() {
        guard let tab, let url = record.pageURL else { return }
        let state = tab.state
        let failure = state.navigationFailure
        let current = state.currentItemURL
        let loading = state.isLoading
        if let failure, ReadingList.isNetworkFailure(failure),
           failure.failingURL == nil || ReadingListText.samePage(failure.failingURL, url) {
            reachedPage = true
            if !viewerShown {
                viewerShown = true
                ReadingList.watchFailed(self, tab: tab)
            }
            return
        }
        guard failure == nil, let current else { return }
        if ReadingListText.samePage(current, url) {
            reachedPage = true
        } else if reachedPage, !loading {
            ReadingList.watchEnded(self, read: true)
        }
    }
}

/// Hears the workspace's changes for the Reading List. It shows no Space and no tab, so the workspace never picks it
/// as a window for anything.
@MainActor
final class ReadingListWorkspaceWatcher: WorkspaceObserver {
    weak var workspace: Workspace?
    var knownProfiles: Set<UUID>
    /// Never a real Space.
    let currentSpaceID = UUID()
    var selectedItemID: UUID? { nil }
    var displayedItemIDs: [UUID] { [] }
    var neighbourWarmIDs: Set<UUID> { [] }
    var previewedItemIDs: Set<UUID> { [] }

    init(workspace: Workspace) {
        self.workspace = workspace
        knownProfiles = Set(workspace.profiles.map(\.id))
    }

    func workspaceDidChange(_ workspace: Workspace) { ReadingList.workspaceDidChange(workspace, watcher: self) }
    func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) {}
    func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) {}
    func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {}
    func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) {}
}
