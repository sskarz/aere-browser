@testable import Aere_Browser
import AppKit
import Foundation

/// A tab with no web view: it keeps a back/forward list and does what `BrowserTabHandle` promises, so a `Workspace` can
/// be driven without WebKit. Loads finish when the test says so (`FakeTabEngine.finishLoads`), never on a timer.
final class FakeTab: BrowserTabHandle {
    /// The back/forward list, as `captureInteractionState` stores it.
    struct History: Codable, Equatable {
        var urls: [URL]
        var index: Int
        var current: URL? { urls.indices.contains(index) ? urls[index] : nil }

        init(urls: [URL], index: Int) { (self.urls, self.index) = (urls, index) }

        /// In WebKit's wrapping: `SavedTabState` keeps nothing else.
        init?(saved: Data) {
            guard let list = try? PropertyListSerialization.propertyList(from: saved.dropFirst(4), format: nil) as? [String: Data],
                  let history = list["FakeTab"].flatMap({ try? JSONDecoder().decode(History.self, from: $0) }) else { return nil }
            self = history
        }

        var saved: Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let history = try? encoder.encode(self),
                  let list = try? PropertyListSerialization.data(fromPropertyList: ["FakeTab": history], format: .binary, options: 0) else { return nil }
            return Data([0, 0, 0, 2]) + list
        }
    }

    let id: UUID
    let profile: TabProfile
    let state = TabWebState()
    let contentView: NSView? = nil
    let openerID: UUID?
    weak var host: TabHost?
    private(set) var isLoaded = false
    private(set) var isClosed = false
    var pageZoom = 1.0
    var spaceID: UUID?
    /// The page plays sound or holds typed text: it must not be put to sleep.
    var isBusy = false
    private var history: History
    private var pendingURL: URL?
    private var isRestoring = false

    init(id: UUID, profile: TabProfile, spaceID: UUID?, url: URL?, title: String, interactionState: Data?, openerID: UUID?) {
        self.id = id
        self.profile = profile
        self.spaceID = spaceID
        self.openerID = openerID
        let saved = interactionState.flatMap(History.init(saved:))
        history = saved ?? History(urls: [], index: -1)
        isRestoring = saved?.current != nil
        state.url = saved?.current ?? url
        state.title = title
    }

    /// What the page at `url` is called.
    static func title(of url: URL) -> String { "Page \(url.host() ?? "")\(url.path())" }

    func wake() {
        guard !isLoaded, !isClosed else { return }
        isLoaded = true
        state.isHibernated = false
        if let url = history.current ?? state.url { begin(url) }
    }

    func load(_ url: URL) {
        guard !isClosed else { return }
        isLoaded = true
        isRestoring = false
        begin(url)
    }

    private func begin(_ url: URL) {
        pendingURL = url
        state.url = url
        state.isLoading = true
    }

    /// Commits and finishes the load that is under way, telling the host as WebKit does.
    func finishLoad() {
        guard !isClosed, isLoaded, let url = pendingURL else { return }
        pendingURL = nil
        if history.current != url {
            history.urls = Array(history.urls.prefix(history.index + 1)) + [url]
            history.index = history.urls.count - 1
        }
        state.currentItemURL = url
        state.canGoBack = history.index > 0
        state.canGoForward = history.index + 1 < history.urls.count
        host?.tabDidCommitNavigation(self)
        state.title = Self.title(of: url)
        state.isLoading = false
        host?.tabDidFinishNavigation(self)
    }

    /// The page changes its own address (`history.pushState`): nothing loads.
    func moveWithinPage(to url: URL) {
        guard !isClosed, isLoaded else { return }
        history.urls = Array(history.urls.prefix(history.index + 1)) + [url]
        history.index = history.urls.count - 1
        state.url = url
        state.currentItemURL = url
        state.canGoBack = history.index > 0
        state.canGoForward = false
        host?.tabDidMoveWithinPage(self)
    }

    private func go(_ offset: Int) {
        guard isLoaded, history.urls.indices.contains(history.index + offset) else { return }
        history.index += offset
        begin(history.urls[history.index])
    }

    func goBack() { go(-1) }
    func goForward() { go(1) }
    func reload() { if isLoaded, let url = history.current { begin(url) } }
    func stopLoading() { pendingURL = nil; state.isLoading = false }
    func recoverFromCrash() { reload() }
    func setAudioMuted(_ muted: Bool) { state.isAudioMuted = muted }

    func captureInteractionState() -> Data? {
        history.current == nil ? nil : history.saved
    }

    func checkCanHibernate(_ completion: @escaping @MainActor (Bool) -> Void) { completion(!isBusy) }
    func checkCanSleep(_ completion: @escaping @MainActor (Bool) -> Void) { completion(!isBusy) }

    func hibernate() {
        guard isLoaded else { return }
        stopLoading()
        isLoaded = false
        isRestoring = history.current != nil
        state.isHibernated = true
        state.currentItemURL = nil
    }

    func consumeSessionRestoreFlag() -> Bool {
        defer { isRestoring = false }
        return isRestoring
    }

    func close() {
        stopLoading()
        isLoaded = false
        isClosed = true
    }
}

/// Makes `FakeTab`s and remembers every one it made, so a test can tell a closed tab from one that was lost open.
final class FakeTabEngine: TabEngine {
    private(set) var tabs: [FakeTab] = []
    var openTabs: [FakeTab] { tabs.filter { !$0.isClosed } }
    let downloads = DownloadCenter(directory: FileManager.default.temporaryDirectory)
    /// Profiles whose website data was removed while a tab still used it (WebKit refuses to delete such a store).
    private(set) var dataRemovedUnderOpenTabs: [UUID] = []

    func makeTab(id: UUID, profile: TabProfile, spaceID: UUID?, url: URL?, title: String, interactionState: Data?,
                 load: Bool) -> BrowserTabHandle {
        add(FakeTab(id: id, profile: profile, spaceID: spaceID, url: url, title: title,
                    interactionState: interactionState, openerID: nil), load: load)
    }

    /// A tab a page opened (`window.open`, a ⌘-click): it is already loading when the host hears of it.
    func makePopup(of opener: FakeTab, url: URL) -> FakeTab {
        add(FakeTab(id: UUID(), profile: opener.profile, spaceID: opener.spaceID, url: url, title: "",
                    interactionState: nil, openerID: opener.id), load: true)
    }

    private func add(_ tab: FakeTab, load: Bool) -> FakeTab {
        tabs.removeAll(where: \.isClosed)
        tabs.append(tab)
        if load { tab.wake() }
        return tab
    }

    func finishLoads() {
        for tab in openTabs { tab.finishLoad() }
    }

    func releaseProfile(_ profileID: UUID) {}

    func removeWebsiteData(for profile: TabProfile, completion: @escaping @MainActor (Error?) -> Void) {
        if openTabs.contains(where: { $0.profile.id == profile.id }) { dataRemovedUnderOpenTabs.append(profile.id) }
        completion(nil)
    }

    func favicon(for url: URL?, profile: TabProfile) -> NSImage? { nil }
    func clearWebsiteData(for profile: TabProfile, siteData: Bool, cache: Bool, since: Date?) async {}
    /// Sites with data, by profile.
    var dataSites: [UUID: [String]] = [:]
    func forgetWebsiteData(for profile: TabProfile, site: String) async -> [String] {
        let gone = dataSites[profile.id, default: []].filter { SiteIdentity.host($0, isWithin: site) }
        dataSites[profile.id]?.removeAll(where: gone.contains)
        return gone
    }
    /// What was taken back from open pages, and the origins whose open page has the location.
    private(set) var withdrawn: [String] = []
    var usesLocation: Set<String> = []
    func clearWithdrawn() { withdrawn = [] }
    func withdraw(_ permission: SitePermission, origin: String, profileID: UUID) { withdrawn.append("\(permission.rawValue) \(origin)") }
    func pageUses(_ permission: SitePermission, origin: String, profileID: UUID) -> Bool {
        permission == .location && usesLocation.contains(origin)
    }
    func websiteDataSites(for profile: TabProfile) async -> [String] { dataSites[profile.id] ?? [] }
}

/// A browser window without its views: the real `WindowTabs` (its Space, selection and closed items) and the calls
/// `BrowserWindowController` passes on to it.
final class FakeWindow: WorkspaceObserver, WindowTabsHost {
    let tabs: WindowTabs
    /// What ⇧⌘T should bring back in this window, newest last (kept by `WorkspaceRunner`).
    var closed: [WorkspaceRunner.Closed] = []

    init(workspace: Workspace, spaceID: UUID? = nil) {
        tabs = WindowTabs(workspace: workspace, spaceID: spaceID)
        tabs.host = self
        workspace.addObserver(self)
        wakePanes()
    }

    var currentSpaceID: UUID { tabs.currentSpaceID }
    var selectedItemID: UUID? { tabs.selectedItemID }
    var displayedItemIDs: [UUID] {
        guard let selectedItemID else { return [] }
        guard let group = tabs.workspace.splitGroup(containing: selectedItemID), group.spaceID == currentSpaceID else {
            return [selectedItemID]
        }
        return group.itemIDs
    }

    /// The Spaces the window said something was put back in, as they aren't in front.
    private(set) var putBackElsewhere: [UUID] = []
    let neighbourWarmIDs: Set<UUID> = []
    let previewedItemIDs: Set<UUID> = []

    func select(_ id: UUID) {
        tabs.select(id)
        wakePanes()
    }

    func switchToSpace(_ id: UUID) {
        tabs.switchToSpace(id)
        wakePanes()
    }

    func close(_ id: UUID) {
        tabs.close(id)
        wakePanes()
    }

    /// The panes of a Split View are loaded by the window that shows them (`BrowserWindowController.refreshSelection`). A tab
    /// shown alone isn't: loading it is `WindowTabs`' job.
    func wakePanes() {
        guard displayedItemIDs.count > 1 else { return }
        for id in displayedItemIDs { tabs.workspace.items[id].flatMap { tabs.workspace.tab(for: $0) }?.wake() }
    }

    func workspaceDidChange(_ workspace: Workspace) {
        tabs.workspaceDidChange()
        wakePanes()
    }

    func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) { select(itemID) }
    func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) { close(itemID) }
    func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {}
    func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) {}

    func windowTabs(_ tabs: WindowTabs, willLeave itemID: UUID) {}
    func windowTabs(_ tabs: WindowTabs, showReopened itemID: UUID) { select(itemID) }
    func windowTabs(_ tabs: WindowTabs, willRestoreDeleted id: UUID) {}
    func windowTabs(_ tabs: WindowTabs, putBack id: UUID, in space: Space) { putBackElsewhere.append(space.id) }
    func windowTabsClosedItemsDidChange(_ tabs: WindowTabs) {}
}
