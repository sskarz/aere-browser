//
//  BrowserModel.swift
//  Aere Browser (iPhone)
//
//  (2026-12-23) Which page is on screen and which ones are kept ready (docs/features/iphone-browser.md). What the person has,
//  what syncs and what a search offers is in phone/BrowserKit.
//

import AereBrowserKit
import Foundation
import Observation
import UIKit
import WebKit

@Observable
final class BrowserModel {
    static let shared = BrowserModel()

    enum Screen: Equatable { case page, tabs, search }
    enum Sheet: String, Identifiable {
        case settings, history, join, feed
        var id: Self { self }
    }

    /// Said at the bottom of the page for a few seconds.
    struct Note: Equatable {
        let id = UUID()
        var text: String
        var detail: String?
        var button: String?
        var action: () -> Void = {}
        static func == (one: Note, other: Note) -> Bool { one.id == other.id }
    }

    let browser: PhoneBrowser
    let isDemo: Bool
    var screen: Screen
    /// During a search only the list beside it opens Settings: the search is over then.
    var sheet: Sheet? { didSet { if sheet == .settings, screen == .search { leaveSearch() } } }
    /// A file that arrived, to be kept or sent on.
    var file: DownloadedFile?
    /// A pinned tab, Favorite or folder, while the person is asked whether it may go from the Macs too.
    var deleting: PhoneItem?
    /// A tab or folder that gets another name. Here, since the list it was pressed in goes when the phone is opened or closed.
    var renaming: PhoneItem?
    private(set) var note: Note?
    /// The tab what is searched opens in. Nil: a new one.
    private(set) var searchesIn: UUID?
    /// Their pages are ready: pressing one shows it as it was left.
    private(set) var pages: [UUID: TabPage] = [:]

    var sidebar: PhoneSidebar { browser.sidebar }
    /// The page on screen. Nil: a new tab that is nowhere yet.
    var page: TabPage? { sidebar.space.selected.flatMap { pages[$0] } }

    /// The Space whose tabs are being sorted.
    private(set) var sorting: UUID?
    @ObservationIgnored private var sorter: Task<Void, Never>?

    @ObservationIgnored let downloads = PageDownloads()
    @ObservationIgnored private(set) var firstRun: BrowserFirstRun?
    /// A page's own box would be seen: it is on screen with nothing before it.
    var canAsk: Bool { screen != .search && !isOnTabs && sheet == nil && file == nil && deleting == nil && renaming == nil }

    /// The tabs stand beside the page: an open iPhone Duo, a large iPhone on its side.
    private(set) var isWide = false
    /// There, the whole width is the page's until the person asks for the tabs.
    private(set) var showsSidebar: Bool { didSet { if !isDemo { UserDefaults.standard.set(showsSidebar, forKey: Self.sidebarKey) } } }
    /// With no page there is nothing to make room for.
    var isBesideTabs: Bool { isWide && (showsSidebar || page == nil) }
    /// The tabs are all there is on screen.
    var isOnTabs: Bool { screen == .tabs && !isWide }
    /// What the button for them does.
    var tabsName: String { !isWide ? "Spaces and Tabs" : showsSidebar ? "Hide Spaces and Tabs" : "Show Spaces and Tabs" }

    /// Where a page was that isn't kept ready any more: how far it was scrolled, and what is behind Back.
    @ObservationIgnored private var resting: [UUID: Any] = [:]
    @ObservationIgnored private var noteTimer: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var extraTime = UIBackgroundTaskIdentifier.invalid

    private static let askedKey = "browser.lookedForSync", sidebarKey = "browser.showsSidebar"
    /// More pages than this at once and iOS starts to end them by itself.
    private static let mostPages = 6

    private init() {
        var isDemo = false
        #if DEBUG
        isDemo = UserDefaults.standard.bool(forKey: "demo")
        #endif
        self.isDemo = isDemo
        #if DEBUG
        browser = isDemo ? .demo() : Self.own()
        #else
        browser = Self.own()
        #endif
        showsSidebar = !isDemo && UserDefaults.standard.bool(forKey: Self.sidebarKey)
        screen = .tabs
        if sidebar.selected != nil { screen = .page }
        downloads.model = self
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rest(but: 1) }
        }
        showSelected()
        // (Started by iOS before the phone was unlocked, it can't tell what is there.)
        if !isDemo, UIApplication.shared.isProtectedDataAvailable {
            firstRun = BrowserFirstRun(for: self, wasAsked: UserDefaults.standard.bool(forKey: Self.askedKey))
        }
        #if DEBUG
        if isDemo { Task { await showDemo(UserDefaults.standard.string(forKey: "page") ?? "") } }
        #endif
    }

    private static func own() -> PhoneBrowser {
        PhoneBrowser(folder: .applicationSupportDirectory.appending(path: "Aere Browser", directoryHint: .isDirectory), phoneName: UIDevice.current.name,
                     machine: UIDevice.current.identifierForVendor?.uuidString ?? "")
    }

    // MARK: The app comes and goes

    func wake() {
        endExtraTime()
        browser.wake()
        // iOS may have ended the page while the app was away.
        page?.showAgain()
        asking?.cancel()
        asking = Task { [weak self] in
            // As the Mac does: a push that says "something is new" doesn't always come.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled { self?.browser.wake() }
            }
        }
        lookForMacOnce()
    }

    /// What was just changed gets the time to be kept and to go out.
    func leave() {
        asking?.cancel()
        endExtraTime()
        let time = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endExtraTime() }
        extraTime = time
        Task { [weak self] in
            await self?.browser.sleep()
            if self?.extraTime == time { self?.endExtraTime() }
        }
    }

    private func endExtraTime() {
        guard extraTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(extraTime)
        extraTime = .invalid
    }

    /// They were on the first run's page, and the person went on without them. Settings still has them.
    func declineSpaces() { UserDefaults.standard.set(true, forKey: Self.askedKey) }

    /// A Mac put Spaces into iCloud after the first run: offer them, once.
    private func lookForMacOnce() {
        guard !isDemo, firstRun?.run == nil, sheet != .join, !browser.sync.isOn, !UserDefaults.standard.bool(forKey: Self.askedKey) else { return }
        Task { [weak self] in
            guard let self else { return }
            switch await browser.sync.look() {
            case .found:
                UserDefaults.standard.set(true, forKey: Self.askedKey)
                if sheet == nil, !browser.sync.isOn { sheet = .join }
            // No Mac yet, or no answer: asked again the next time.
            case .nothing, .trouble: break
            }
        }
    }

    // MARK: Going somewhere

    /// The phone was opened, closed or turned. The page that was beside the tabs stays when it is closed: that one is being read.
    func resize(isWide: Bool) {
        guard isWide != self.isWide else { return }
        self.isWide = isWide
        guard isWide, screen == .tabs else { return }
        showsSidebar = true
        if page != nil { screen = .page }
    }

    func showTabs() { if isWide { showsSidebar = true } else { screen = .tabs } }

    func pressTabs() {
        Tip.tabs.end()
        if isWide { showsSidebar.toggle() } else { screen = .tabs }
    }

    func perform(_ action: PhoneSearchRow.Action) {
        switch action {
        case .show(let id): show(id)
        case .open(let url): open(url)
        }
    }

    /// In the tab the address was written for, or a new one.
    func open(_ url: URL, behind: Bool = false) {
        switch PhonePageRules.answer(for: url, isMainFrame: true, isTouched: true) {
        case .load: break
        case .refuse: return say("Aere can\u{2019}t open this address")
        case .ask:
            // The person wrote it themselves.
            Task { if await !UIApplication.shared.open(url) { say("No app on this iPhone opens that") } }
            return leaveSearch()
        }
        if screen == .search, let id = searchesIn, let page = pages[id], page === self.page {
            page.load(url)
            screen = .page
            return
        }
        browser.change { _ = $0.open(url, behind: behind) }
        if behind { say("Opened in a new tab") } else { showSelected(); screen = .page }
    }

    func show(_ id: UUID) {
        browser.change { $0.show(id) }
        showSelected()
        screen = .page
    }

    func newTab() {
        searchesIn = nil
        screen = .search
    }

    /// The address in the bar was pressed.
    func search() {
        searchesIn = page?.id
        screen = .search
    }

    func leaveSearch() { screen = page == nil ? .tabs : .page }

    func go(to space: UUID) {
        browser.change { $0.go(to: space) }
        showSelected()
        // Its page is beside the tabs.
        if isWide { screen = page == nil ? .tabs : .page }
    }

    /// Back: in the page, then to the page that opened this one.
    func back() {
        guard let page else { return }
        if page.hasPageBehindProblem { page.leaveProblem() } else if page.canGoBack { page.web.goBack() } else if let opener = page.opener, sidebar[opener] != nil {
            let id = page.id
            show(opener)
            close(id)
        }
    }
    var canGoBack: Bool { page.map { $0.hasPageBehindProblem || $0.canGoBack || $0.opener.map { sidebar[$0] != nil } == true } ?? false }

    func close(_ id: UUID) {
        let wasShown = sidebar.space.selected == id
        let item = sidebar[id]
        forget(id)
        let gone = browser.change { $0.close(id) }
        if wasShown {
            showSelected()
            if sidebar.selected == nil, screen == .page { screen = .tabs }
        }
        if let item, item.section == .today { say("Closed \(item.shownTitle)", button: "Undo") { [weak self] in self?.putBack(gone) } }
    }

    func clearToday() { closed(browser.change { $0.clearToday(in: $0.current) }) }

    /// A folder in Today, with its tabs.
    func closeFolder(_ id: UUID) {
        closed(browser.change { $0.closeFolder(id) })
        if sidebar.selected == nil, screen == .page { screen = .tabs }
    }

    private func closed(_ gone: [PhoneItem]) {
        gone.forEach { forget($0.id) }
        let count = gone.count { $0.kind == .tab }
        guard count > 0 else { return }
        say(count == 1 ? "Closed 1 tab" : "Closed \(count) tabs", button: "Undo") { [weak self] in self?.putBack(gone) }
    }

    // MARK: Sorting

    /// The tabs in Today into folders by topic, by Apple's model on this iPhone. Not offered where it can't run.
    var canSort: Bool { sorting == nil && sidebar.sortable(in: sidebar.current).count >= 3 && (isDemo || PhoneSorter.isOffered) }

    func sortTabs() {
        guard canSort else { return }
        let space = sidebar.current, places = sidebar.places(in: space), tabs = Array(sidebar.sortable(in: space).prefix(PhoneSorter.mostTabs))
        sorting = space
        dismissNote()
        sorter = Task { [weak self] in
            guard let answer = await self?.sorted(tabs), let self, !Task.isCancelled, sorting == space else { return }
            stopSorting()
            switch answer {
            case .cancelled: break
            case .trouble(let words): say(words)
            case .groups(let groups):
                // Something was opened, closed or moved meanwhile: the answer is for a list that is gone.
                guard sidebar.places(in: space) == places else { return say("Your tabs changed meanwhile, nothing was sorted") }
                guard let sort = browser.change({ $0.sort(groups, of: tabs.map(\.id), in: space) }) else { return say("These tabs have no topic in common") }
                say("Sorted \(sort.tabs) tabs into \(sort.folders == 1 ? "a folder" : "\(sort.folders) folders")", button: "Undo") { [weak self] in
                    guard let self else { return }
                    if browser.change({ $0.unsort(sort) }) { dismissNote() } else { say("Your tabs changed since, so they stay as they are") }
                }
            }
        }
    }

    func stopSorting() {
        sorter?.cancel()
        sorter = nil
        sorting = nil
    }

    private func sorted(_ tabs: [PhoneItem]) async -> PhoneSorter.Answer {
        #if DEBUG
        if isDemo, !UserDefaults.standard.bool(forKey: "model") {
            try? await Task.sleep(for: .seconds(1))
            return .groups([.init(name: "Paper & Maps", tabs: tabs.prefix(2).map(\.id)), .init(name: "Kitchen", tabs: tabs.dropFirst(2).prefix(2).map(\.id))])
        }
        #endif
        let sidebar = sidebar
        return await PhoneSorter.sort(tabs) { item in item.parent.flatMap { sidebar[$0]?.shownTitle } }
    }

    // MARK: Folders that fill themselves

    /// What the page on screen offers for one.
    func feedOfPage() async -> String? {
        guard let page else { return nil }
        let found = try? await page.web.callAsyncJavaScript(PhoneFeeds.findScript, arguments: [:], in: nil, contentWorld: .corner)
        return PhoneFeeds.offer(found as? [String] ?? [], page: page.url)
    }

    private func putBack(_ items: [PhoneItem]) {
        browser.change { $0.putBack(items) }
        note = nil
    }

    func goHome(_ id: UUID) {
        browser.change { $0.goHome(id) }
        resting[id] = nil
        if let page = pages[id], let url = sidebar[id]?.url { page.load(url) }
    }

    /// Back to Today, which takes it from the Macs' lists too.
    func unpin(_ id: UUID) {
        guard let old = sidebar[id], old.section != .today else { return }
        let list = old.section == .favorite ? old.profile.map { sidebar.favorites(of: $0) } : old.space.map { sidebar.pinned(in: $0, folder: old.parent) }
        let neighbor = list.flatMap { list in list.firstIndex { $0.id == id }.flatMap { $0 > 0 ? list[$0 - 1].id : nil } }
        browser.change { $0.unpin(id) }
        say("\(old.shownTitle) is in Today now", detail: browser.sync.isOn && old.entry == nil ? "On your Macs it isn\u{2019}t pinned any more" : nil, button: "Undo") { [weak self] in
            self?.browser.change { $0.pinAgain(old, after: neighbor) }
        }
    }

    func arrived(_ file: DownloadedFile) {
        let name = PhonePageRules.title(file.url.lastPathComponent)
        if canAsk, page?.question == nil { dismissNote(); self.file = file; return }
        say("\(name) is here", button: "Show") { [weak self] in self?.file = file }
    }

    /// Deletes for good, on the Macs too.
    func delete(_ id: UUID) {
        forget(id)
        browser.change { $0.delete(id) }
        if sidebar.selected == nil, screen == .page { screen = .tabs }
    }

    // MARK: Pages

    /// The page of what is selected, made when it isn't there.
    func showSelected() {
        guard let item = sidebar.selected, let website = sidebar.profile(of: item)?.website else { return }
        if let page = pages[item.id], page.website == website {
            page.used = Date()
            page.showAgain()
            return
        }
        forget(item.id, keepsPlace: pages[item.id] == nil)
        let page = TabPage(id: item.id, website: website, model: self)
        pages[item.id] = page
        if let state = resting.removeValue(forKey: item.id) { page.restore(state, at: item.address) } else if let url = item.address { page.load(url) }
        rest(but: Self.mostPages)
    }

    /// A page wants a window of its own: WebKit fills it, so it gets the page's own configuration.
    func makePage(for configuration: WKWebViewConfiguration, from opener: TabPage) -> TabPage? {
        guard let item = sidebar[opener.id], sidebar.profile(of: item)?.website == opener.website else { return nil }
        // A Favorite's page can open one while another Space is on screen: it belongs beside its opener.
        let id = browser.change { $0.open(nil, in: $0.home(of: item)?.id) }
        let page = TabPage(id: id, website: opener.website, model: self, configuration: configuration)
        page.opener = opener.id
        pages[id] = page
        screen = .page
        rest(but: Self.mostPages)
        return page
    }

    private func forget(_ id: UUID, keepsPlace: Bool = false) {
        pages.removeValue(forKey: id)?.end()
        if !keepsPlace { resting[id] = nil }
    }

    /// Keeps the newest `count` ready, the one on screen always.
    private func rest(but count: Int) {
        let shown = sidebar.space.selected
        let old = pages.values.filter { $0.id != shown }.sorted { $0.used > $1.used }.dropFirst(max(0, count - 1))
        for page in old {
            // A new window that hasn't loaded anything has no place to come back to.
            if let state = page.web.interactionState { resting[page.id] = state }
            forget(page.id, keepsPlace: true)
        }
    }

    /// What sync took away or moved to another profile.
    func tidyPages() {
        let known = Set(sidebar.items.map(\.id))
        for id in pages.keys where !known.contains(id) { forget(id) }
        resting = resting.filter { known.contains($0.key) }
        showSelected()
        if sidebar.selected == nil, screen == .page { screen = .tabs }
    }

    /// Everything sites kept on this phone for the Space's profile: cookies, sign-ins, caches.
    func clearWebsiteData() async {
        let website = sidebar.profile(sidebar.space.profile)?.website
        guard let website else { return }
        let shown = pages.values.filter { $0.website == website }
        await WKWebsiteDataStore(forIdentifier: website).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        shown.forEach { $0.web.reload() }
    }

    // MARK: A word at the bottom

    func say(_ text: String, detail: String? = nil, button: String? = nil, action: @escaping () -> Void = {}) {
        note = Note(text: text, detail: detail, button: button, action: action)
        noteTimer?.cancel()
        noteTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.note = nil }
        }
        UIAccessibility.post(notification: .announcement, argument: [text, detail].compactMap { $0 }.joined(separator: ". "))
    }

    func dismissNote() { note = nil }

    // MARK: For pictures

    #if DEBUG
    /// `-demo YES -page tabs`: straight to a screen, with a pretend iCloud.
    private func showDemo(_ name: String) async {
        _ = await browser.sync.look()
        if name == "join" { sheet = .join; return }
        _ = await browser.sync.turnOn()
        browser.change {
            for (title, address) in [("Kettle", "https://en.wikipedia.org/wiki/Kettle"), ("Paper", "https://en.wikipedia.org/wiki/Paper"), ("Map making", "https://en.wikipedia.org/wiki/Cartography")] {
                $0.open(URL(string: address), title: title)
            }
        }
        if name == "folders" || name == "sorted" {
            for (title, address) in [("Sourdough", "https://en.wikipedia.org/wiki/Sourdough"), ("Teapot", "https://en.wikipedia.org/wiki/Teapot")] { browser.change { _ = $0.open(URL(string: address), title: title) } }
            _ = await browser.feeds.add("https://news.example/feed.xml", in: sidebar.current)
            if name == "sorted" { sortTabs() }
        }
        if name == "work" { go(to: sidebar.spaces[1].id) }
        showSelected()
        switch name {
        case "tabs", "work", "folders", "sorted": screen = .tabs
        case "feed": screen = .tabs; sheet = .feed
        case "search": screen = .search
        case "settings": screen = .tabs; sheet = .settings
        case "history": screen = .tabs; sheet = .history
        default: screen = .page
        }
    }
    #endif
}
