//
//  BrowserModel.swift
//  Aere Browser (iPhone)
//
//  (2026-12-23) Which page is on screen and which ones are kept ready (docs/features/iphone-browser.md). What the person has,
//  what syncs and what a search offers is in phone/BrowserKit.
//

import AereBrowserKit
import Foundation
import Network
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

@Observable
final class BrowserModel {
    static let shared = BrowserModel()

    /// The search, the menu and what a Space looks like (`editing`) come up over one of the other two (`isLifted`).
    enum Screen: Equatable { case page, tabs, search, menu, space }
    enum Sheet: Hashable, Identifiable {
        case settings, join, feed, library(LibraryPlace)
        /// The newest downloads alone, on a short sheet.
        case downloads
        /// From one place of the Library to another it is the same sheet.
        var id: String {
            switch self {
            case .settings: "settings"
            case .join: "join"
            case .feed: "feed"
            case .library: "library"
            case .downloads: "downloads"
            }
        }
    }

    /// Said at the bottom of the page for a few seconds.
    struct Note: Equatable {
        let id = UUID()
        var text: String
        var detail: String?
        var button: String?
        /// It has to be seen: put away with the app, it comes again.
        var comesAgain = false
        var action: () -> Void = {}
        static func == (one: Note, other: Note) -> Bool { one.id == other.id }
    }

    let browser: PhoneBrowser
    let isDemo: Bool
    var screen: Screen {
        didSet {
            if screen == .page || screen == .tabs { under = screen }
            if screen != oldValue { picked = nil }
            if screen != oldValue, !(isWide && screen == .tabs) { page?.putDown() }
            // The keyboard goes at once, in one movement: the field is still there while the search fades, and would hold it until then.
            // (Not in `willSet`: SwiftUI draws while the keyboard is let go, and would never hear that this is another screen.)
            if oldValue == .space, screen != .space { keepSpaceName() }
            // (From a new Space's name to its first address it stays.)
            if oldValue == .search && screen != .search || oldValue == .space && screen != .space && screen != .search { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
    }
    /// In the list of tabs, where the arrows of a keyboard are (`HardwareKeys.swift`). Nil: at the tab on screen.
    var picked: UUID?
    /// The page over a pinned tab whose writing Esc ended last (`leaveWords`).
    @ObservationIgnored var wordsLeft: (page: UUID, at: Date)?
    /// What the search or the menu is over, and goes back to.
    private var under = Screen.page
    /// During a search only the list beside it opens Settings: the search is over then.
    var sheet: Sheet? {
        didSet {
            if sheet == .settings, screen == .search || screen == .space { leaveSearch() }
            if case .library(let place) = sheet { library = place }
        }
    }
    /// iOS's own question lies over the sheet.
    var asksInSheet = false
    /// Where the Library was last. It opens there again.
    private(set) var library = LibraryPlace.reading
    /// A file that arrived and is on screen.
    private(set) var file: UUID?
    /// A pinned tab, Favorite or folder, while the person is asked whether it may go from the Macs too.
    var deleting: PhoneItem?
    /// The same with a Space.
    var deletingSpace: PhoneSpace?
    /// A Space or folder from somebody else (`SpaceSharing.swift`).
    var adding: PhoneShare?
    /// One that waits until nothing else is in front.
    @ObservationIgnored var arrived: PhoneShare?
    @ObservationIgnored var isWaitingToAdd = false
    /// The note the Library opens with.
    var wantedNote: UUID?
    /// The Space that gets another name, color or icon. Its name is written down when the person is done.
    private(set) var editing: UUID?
    var editingName = ""
    @ObservationIgnored private var keptName = ""
    /// The Space whose name its new profile gets, while it is edited for the first time.
    @ObservationIgnored private var namesProfile: UUID?
    /// It was just made: the keyboard is there for its name.
    private(set) var isNewSpace = false
    /// A tab or folder that gets another name. Here, since the list it was pressed in goes when the phone is opened or closed.
    var renaming: PhoneItem?
    /// It is a folder that was just made: the box asks for its first name.
    var isNaming = false
    private(set) var note: Note?
    /// The private tabs stay covered until the person shows who they are (`PrivateLock.swift`).
    var isPrivateLocked = false
    /// On, as on the Mac, until the person turns it off.
    var locksPrivate = UserDefaults.standard.object(forKey: BrowserModel.lockKey) as? Bool ?? true
    @ObservationIgnored var asksOnReturn = false
    /// iOS asks.
    @ObservationIgnored var isAsking = false
    let languages = PageLanguages()
    @ObservationIgnored let handoff = PageHandoff()
    let systemSearch = SystemSearch()
    /// The tab what is searched opens in. Nil: a new one.
    private(set) var searchesIn: UUID?
    /// Their pages are ready: pressing one shows it as it was left.
    private(set) var pages: [UUID: TabPage] = [:]

    var sidebar: PhoneSidebar { browser.sidebar }
    /// The page on screen. Nil: a new tab that is nowhere yet.
    var page: TabPage? { sidebar.space.selected.flatMap { pages[$0] } }
    /// Links from pinned tabs that lie over them (`PhoneFold`). Each is a tab in Today that no list shows yet, by its id.
    private(set) var folds: [UUID: Fold] = [:]
    /// The two pages beside each other, for each Space.
    private(set) var pairs: [UUID: PhonePair] = [:]
    private(set) var cards = PhoneCards()

    /// The Space whose tabs are being sorted.
    private(set) var sorting: UUID?
    @ObservationIgnored private var sorter: Task<Void, Never>?

    @ObservationIgnored private(set) var firstRun: BrowserFirstRun?
    @ObservationIgnored let downloads: PageDownloads
    /// Reads a page aloud, whatever tab is on screen.
    let listener = PageListener()
    @ObservationIgnored let textSizes: TextSizes
    @ObservationIgnored let parts: HiddenParts
    @ObservationIgnored private var showing: Task<Void, Never>?
    /// The highlight a page is opened for (`PageMarks.swift`).
    @ObservationIgnored var wantedMark: (id: UUID, since: Date)?
    /// A page's own box would be seen: it is on screen with nothing before it.
    var canAsk: Bool { !isBusy && !isOnTabs }
    /// The person writes, or has something open. (A page's own box: `isFree`.)
    private var isBusy: Bool { screen == .search || screen == .menu || screen == .space || hasBox }
    /// Something with a place of its own is over all of it.
    var hasBox: Bool { sheet != nil || file != nil || deleting != nil || deletingSpace != nil || renaming != nil || adding != nil }
    /// The box that a page on screen has open.
    var asked: UUID? { onScreen.lazy.compactMap { self.pages[$0]?.question?.id }.first }
    /// Something new may come up by itself.
    var isFree: Bool { !isBusy && asked == nil && firstRun?.run == nil }

    /// The tabs stand beside the page: an open iPhone Duo on its side, a large iPhone on its side.
    private(set) var isWide = false
    /// The same for an iPhone Duo that is held upright: too narrow for tabs beside the page (`Panes.leastWidth`), but not for two pages.
    private(set) var isOpen = false
    /// There, the whole width is the page's until the person asks for the tabs.
    private(set) var showsSidebar: Bool { didSet { if !isDemo { UserDefaults.standard.set(showsSidebar, forKey: Self.sidebarKey) } } }
    /// (`EnvironmentValues.isDuo`)
    var isDuo = false
    /// The page was pulled away or back once: its grip needn't move by itself any more.
    private(set) var knowsPull: Bool
    func didPull() {
        guard !knowsPull else { return }
        knowsPull = true
        if !isDemo { UserDefaults.standard.set(true, forKey: Self.pullKey) }
    }
    /// Open, an iPhone Duo is wide enough for the pages that computers get. Folded, sites give the phone's again, from the next page on: nothing is
    /// loaded by folding, or what is written on a page would be gone.
    var wantsDesktop: Bool {
        didSet {
            guard wantsDesktop != oldValue else { return }
            if !isDemo { UserDefaults.standard.set(wantsDesktop, forKey: Self.desktopKey) }
            onScreen.forEach { pages[$0]?.reloadByItself() }
        }
    }
    var canBeDesktop: Bool { isDuo && isOpen }
    var isDesktop: Bool { canBeDesktop && wantsDesktop }
    /// With no page there is nothing to make room for.
    var isBesideTabs: Bool { isWide && (showsSidebar || page == nil) }
    /// The tabs are all there is on screen.
    var isOnTabs: Bool { screen == .tabs && !isWide }
    /// The page is a small card, with the tabs below it: also while something is searched from there.
    var isLifted: Bool { !isWide && under == .tabs && !isNewTab }
    /// The person says where a tab leads that isn't there yet: it is a blank page of its own.
    var isNewTab: Bool { screen == .search && searchesIn == nil }
    /// iOS's box for Find in Page is there: it goes from side to side at the bottom, also under the tabs beside the page.
    var isFinding: Bool { onScreen.contains { pages[$0]?.isFinding == true } }
    /// What the button for them does.
    var tabsName: String { !isWide ? "Spaces and Tabs" : showsSidebar ? "Hide Spaces and Tabs" : "Show Spaces and Tabs" }

    /// The tab whose page opened another one. Kept beside the pages, for a window whose own page isn't ready any more.
    @ObservationIgnored private var openers: [UUID: UUID] = [:]
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var noteTimer: Task<Void, Never>?
    @ObservationIgnored private var privateData: WKWebsiteDataStore?
    @ObservationIgnored var cover: UIWindow?
    /// The windows under the cover: nothing in them is read out until it goes.
    @ObservationIgnored private var unread: [UIWindow] = []
    /// How private tabs were left whose pages aren't ready.
    @ObservationIgnored private var privatePlaces: [UUID: Data] = [:]
    /// For `turnVideos`.
    @ObservationIgnored private var lastShown = Set<UUID>()
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var turning: Task<Void, Never>?
    @ObservationIgnored private var extraTime = UIBackgroundTaskIdentifier.invalid

    private static let askedKey = "browser.lookedForSync", sidebarKey = "browser.showsSidebar", desktopKey = "browser.wantsDesktop", pullKey = "browser.knowsPull", noMacKey = "browser.hasNoMac", putAwayKey = "browser.saidPutAway", smallVideoKey = "browser.smallVideo"
    /// More pages than this at once and iOS starts to end them by itself.
    private static let mostPages = 6

    private init() {
        var isDemo = false
        #if DEBUG
        isDemo = UserDefaults.standard.bool(forKey: "demo")
        #endif
        self.isDemo = isDemo
        let machine = { UIDevice.current.identifierForVendor?.uuidString ?? "" }
        #if DEBUG
        let practice = UserDefaults.standard.string(forKey: "sync-practice-cloud")
        // What is practiced with never meets what the person has.
        let folder = isDemo ? URL.temporaryDirectory.appending(path: "demo", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory.appending(path: practice == nil ? "Aere Browser" : "Aere Browser Practice", directoryHint: .isDirectory)
        browser = if isDemo { .demo() } else if let practice {
            .practice(cloud: URL(filePath: practice, directoryHint: .isDirectory), keptIn: folder, phoneName: UIDevice.current.name, machine: machine)
        } else { PhoneBrowser(folder: folder, phoneName: UIDevice.current.name, machine: machine) }
        #else
        let folder = URL.applicationSupportDirectory.appending(path: "Aere Browser", directoryHint: .isDirectory)
        browser = PhoneBrowser(folder: folder, phoneName: UIDevice.current.name, machine: machine)
        #endif
        textSizes = TextSizes(isDemo: isDemo)
        parts = HiddenParts(isDemo: isDemo)
        downloads = PageDownloads(folder: folder.appending(path: "Arrived", directoryHint: .isDirectory))
        showsSidebar = !isDemo && UserDefaults.standard.bool(forKey: Self.sidebarKey)
        knowsPull = !isDemo && UserDefaults.standard.bool(forKey: Self.pullKey)
        wantsDesktop = !isDemo && UserDefaults.standard.bool(forKey: Self.desktopKey)
        screen = .tabs
        if sidebar.selected != nil { screen = .page }
        under = screen
        downloads.model = self
        listener.isEmpty = { [weak self] in self?.say("There is no text to read here") }
        network.pathUpdateHandler = { [weak self] _ in MainActor.assumeIsolated { self?.networkChanged() } }
        network.start(queue: .main)
        // (Find in Page can also begin with the words the person selected.)
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onScreen.forEach { self?.pages[$0]?.watchFinding() } }
        }
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { Task { self.endWriting() } } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rest(but: 1) }
        }
        // (Not with SwiftUI's own word for it, which may come after iOS took its picture for the app switcher.)
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lockPrivate(); self?.coverPrivate() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameBackToPrivate() }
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

    // MARK: The app comes and goes

    func wake() {
        endExtraTime()
        if asksOnReturn {
            asksOnReturn = false
            // (A page from another device may have come first.)
            if showsPrivate { askWhoItIs() }
        }
        browser.wake()
        downloads.files.readAgain()
        downloads.wake()
        showWaitingFile()
        putAwayOldTabs()
        offerDeletedSpace()
        // iOS may have ended the page while the app was away.
        onScreen.forEach { pages[$0]?.showAgain() }
        loadWaitingPages()
        asking?.cancel()
        asking = Task { [weak self] in
            // As the Mac does: a push that says "something is new" doesn't always come.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled {
                    self?.browser.wake()
                    self?.putAwayOldTabs()
                }
            }
        }
        lookForMacOnce()
    }

    /// What was just changed gets the time to be kept and to go out.
    func leave() {
        asking?.cancel()
        cameForLink = false
        // (Its time would go on while the app sleeps.)
        if note?.comesAgain == true { dismissNote() }
        if screen == .space { keepSpaceName() }
        page?.marking?.keep()
        endExtraTime()
        let time = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endExtraTime() }
        extraTime = time
        // iOS may end the app from here on.
        pages.values.forEach(keepPlace)
        Task { [weak self] in
            await self?.browser.sleep()
            // How far a page was scrolled comes from WebKit a moment after the finger is gone.
            try? await Task.sleep(for: .seconds(2))
            if let self, extraTime == time {
                pages.values.forEach(keepPlace)
                browser.store.finish()
            }
            // As long as iOS lets them, files go on.
            while let self, extraTime == time, downloads.isRunning { try? await Task.sleep(for: .seconds(1)) }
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

    /// A video goes on in iOS's small window when the person goes to another tab, as on the Mac.
    var hasSmallVideo = UserDefaults.standard.object(forKey: BrowserModel.smallVideoKey) as? Bool ?? true { didSet { UserDefaults.standard.set(hasSmallVideo, forKey: Self.smallVideoKey) } }

    /// "I Don't Use a Mac": then nothing on screen speaks of one. Settings does, and Spaces that turn up are still offered once.
    var hasNoMac = UserDefaults.standard.bool(forKey: BrowserModel.noMacKey) { didSet { UserDefaults.standard.set(hasNoMac, forKey: Self.noMacKey) } }

    /// Until the app is left: the person is reading what they pressed in another app.
    @ObservationIgnored var cameForLink = false
    /// Links from other apps that aren't open yet, and whether what is in front of them is just going (`PageHandoff.swift`).
    @ObservationIgnored var arriving: [URL] = []
    @ObservationIgnored var isMakingRoom = false

    func offerSpacesAgain() { UserDefaults.standard.removeObject(forKey: Self.askedKey) }

    /// A Mac put Spaces into iCloud after the first run: offer them, once.
    private func lookForMacOnce() {
        guard !isDemo, firstRun?.run == nil, sheet != .join, !browser.sync.isOn, !UserDefaults.standard.bool(forKey: Self.askedKey) else { return }
        Task { [weak self] in
            guard let self else { return }
            switch await browser.sync.look() {
            case .found:
                // Not over what the person is doing.
                guard isFree, !cameForLink, !Self.isPresenting, !browser.sync.isOn else { return }
                UserDefaults.standard.set(true, forKey: Self.askedKey)
                sheet = .join
            // No Mac yet, or no answer: asked again the next time.
            case .nothing, .trouble: break
            }
        }
    }

    // MARK: Going somewhere

    /// The phone was opened, closed or turned. The page that was beside the tabs stays when it is closed: that one is being read.
    func resize(isOpen: Bool, width: CGFloat) {
        let isWide = isOpen && width >= Panes.leastWidth
        guard isWide != self.isWide || isOpen != self.isOpen else { return }
        let wasWide = self.isWide
        (self.isWide, self.isOpen) = (isWide, isOpen)
        defer { if pairs[sidebar.current] != nil { showSelected() } }
        guard isWide, !wasWide, under == .tabs else { return }
        showsSidebar = true
        guard page != nil else { return }
        if screen == .tabs { screen = .page } else { under = .page }
    }

    /// Something was opened, closed or turned with a box in front that has a field: iOS leaves that box under the keyboard. Without the keyboard it
    /// is in the middle again, with what was written, and a press on the field brings the keyboard back in the right place.
    func turned() {
        let asked = asked
        guard asked != nil || renaming != nil else { return }
        Task { [weak self] in
            // Once everything stands where it belongs.
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, renaming != nil || (asked != nil && self.asked == asked) else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    /// What a tab is called in the list: by its new address when that one didn't open, as in the bar. The old page is still what it comes back to.
    func name(of item: PhoneItem) -> String { failedAddress(of: item).map { PhonePageRules.shownHost($0) } ?? item.shownTitle }
    func address(of item: PhoneItem) -> URL? { failedAddress(of: item) ?? item.address }
    /// (Without a connection its own address doesn't open either: that one keeps its name.)
    private func failedAddress(of item: PhoneItem) -> URL? {
        guard item.name == nil, let page = pages[item.id], page.problem != nil, let url = page.url, !PhonePageRules.isSamePage(url, item.address), !PhonePageRules.shownHost(url).isEmpty else { return nil }
        return url
    }

    // MARK: The first moves

    let coach = Coach()

    /// Right after the first run, in the real thing.
    func teach(hasSpaces: Bool) {
        var moves: [Coach.Move] = []
        if hasSpaces {
            if sidebar.spaces.count > 1 { moves.append(.init(id: "swipe", words: "Swipe sideways to your next Space")) }
            moves.append(.init(id: "open", words: "Tap a tab"))
        } else {
            moves.append(sidebar.favorites(of: sidebar.space.profile).isEmpty ? .init(id: "type", words: "Tap + to go somewhere") : .init(id: "open", words: "Tap one of your sites"))
        }
        if !isWide {
            moves.append(.init(id: "pull", words: "Pull the bar up for your tabs"))
            moves.append(.init(id: "drop", words: "Pull the page back down"))
        } else {
            moves.append(.init(id: "away", words: "Pull the page over your tabs"))
            moves.append(.init(id: "beside", words: "Pull it back"))
        }
        if moves.first?.id != "type" { moves.append(.init(id: "type", words: "Tap the address to search")) }
        coach.run(moves)
    }

    func showTabs() { if isWide { showsSidebar = true } else { screen = .tabs } }

    func pressTabs() {
        if isWide { showsSidebar.toggle() } else { screen = isLifted ? .page : .tabs }
    }

    func perform(_ action: PhoneSearchRow.Action) {
        switch action {
        case .show(let id): show(id)
        case .open(let url): open(url)
        case .ask(let url, let copied):
            open(url)
            if let copied {
                // (From a private tab only here, and not for long.)
                if sidebar.isPrivate { UIPasteboard.general.setItems([[UTType.plainText.identifier: copied]], options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 600)]) } else { UIPasteboard.general.string = copied }
                say("Your question is copied", detail: "Paste it there")
            }
        // (The search page does that itself.)
        case .search: break
        }
    }

    /// In the tab the address was written for, or a new one.
    func open(_ url: URL, behind: Bool = false) {
        switch PhonePageRules.answer(for: url, isTouched: true) {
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
        // (The pinned tab itself was asked for, not what lies over it.)
        for (top, fold) in folds where fold.under == id && !fold.isLeaving { leaveFold(top) }
        browser.change { $0.show(id) }
        showSelected()
        screen = .page
    }

    /// A page another device has open. There it stays as it is.
    func openElsewhere(_ tab: PhoneDevice.Tab, in space: UUID) {
        browser.change { $0.openElsewhere(tab.url, title: tab.title, in: space) }
        showSelected()
        screen = .page
    }

    func newTab() {
        searchesIn = nil
        screen = .search
    }

    /// Private tabs have a Space of their own (`PhonePrivate`).
    func newPrivateTab() {
        browser.change { $0.openPrivate() }
        showSelected()
        newTab()
    }

    /// Over private tabs while the app is away or they are locked, and over whatever is in front of them.
    func coverPrivate() {
        guard cover == nil, showsPrivate, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.overrideUserInterfaceStyle = scene.keyWindow?.overrideUserInterfaceStyle ?? .unspecified
        window.rootViewController = UIHostingController(rootView: PrivateCover(look: sidebar.space.look).environment(self))
        window.isHidden = false
        window.layoutIfNeeded()
        cover = window
        // VoiceOver and Speak Screen would read a page out through a window that lies over it.
        window.accessibilityViewIsModal = true
        unread = scene.windows.filter { $0 !== window && !$0.accessibilityElementsHidden }
        for window in unread { window.accessibilityElementsHidden = true }
        // The keyboard lies over every window: it would write on in the page, and offer its last words.
        endWriting()
    }

    /// (Also when a page's box or a late field asks for the keyboard under the lock.)
    private func endWriting() {
        if isPrivateLocked { cover?.windowScene?.windows.forEach { $0.endEditing(true) } }
    }

    func uncoverPrivate() {
        guard let window = cover else { return }
        cover = nil
        for window in unread { window.accessibilityElementsHidden = false }
        unread = []
        UIView.animate(withDuration: 0.2) { window.alpha = 0 } completion: { _ in window.isHidden = true }
    }

    func closePrivateTabs() {
        downloads.forgetPrivate()
        browser.change { $0.closePrivate() }
        tidyPages()
    }

    /// Cookies and sign-ins of a profile. Private ones are only in memory, and gone with the last private tab.
    func websiteData(for website: UUID) -> WKWebsiteDataStore {
        guard sidebar.isPrivate(website: website) else { return WKWebsiteDataStore(forIdentifier: website) }
        if let privateData { return privateData }
        let new = WKWebsiteDataStore.nonPersistent()
        privateData = new
        return new
    }

    /// The address in the bar was pressed.
    func search() {
        searchesIn = page?.id
        screen = .search
    }

    /// Back to what the search, or the menu, was over.
    func leaveSearch() {
        if screen == .space { spaceDraft = nil }
        let isBack = isNewTab
        screen = page == nil ? .tabs : under
        returns = isBack && isLifted
    }

    /// The tabs are there again after a new tab that led nowhere.
    @ObservationIgnored private var returns = false
    func takeReturn() -> Bool {
        defer { returns = false }
        return returns
    }

    /// The Space is as it should be. In a new one the address comes next: there is nothing else in it.
    /// In-memory draft backing the unified Space editor (`a20` v3 Option A).
    /// Nothing is written to disk, synced, or rebuilt in WebKit until `finishSpace()` commits it.
    var spaceDraft: PhoneSpaceEditorDraft?

    @discardableResult
    func finishSpace() -> PhoneSidebar.SpaceDraftCommitResult {
        guard let draft = spaceDraft else {
            keepSpaceName()
            if isNewSpace, page == nil { newTab() } else { leaveSearch() }
            return .applied
        }
        let result = browser.change { sidebar in
            let status = sidebar.applySpaceDraftCheckingConflicts(draft)
            if status == .applied, namesProfile == draft.spaceID { sidebar.nameProfile(asSpace: draft.spaceID) }
            return status
        }
        guard result == .applied else { return result }
        spaceDraft = nil
        if draft.nameEdited {
            let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                editingName = trimmed
                keptName = trimmed
            }
        }
        if isNewSpace, page == nil { newTab() } else { leaveSearch() }
        return .applied
    }

    func cancelSpaceEdit() {
        let wasNew = isNewSpace
        let spaceID = spaceDraft?.spaceID ?? editing
        spaceDraft = nil
        // Only a brand-new Space created on entry is discarded; existing Spaces are never overwritten on Cancel.
        if wasNew, let spaceID, sidebar.keptSpaces.count > 1 {
            deleteSpace(spaceID)
        }
        leaveSearch()
    }

    /// Reads the page aloud, or ends that.
    func listen() {
        guard let page, let item = sidebar[page.id] else { return }
        if listener.tab == page.id { listener.stop() } else { listener.start(page, title: name(of: item), isPrivate: sidebar.isPrivate(item)) }
    }

    func pressMenu() {
        page?.lookForArticle()
        page?.translation.look()
        screen = screen == .menu ? under : .menu
    }

    func go(to space: UUID) {
        // (They may be there only because no page was. The next Space's page doesn't take them away from under the finger.)
        if isBesideTabs { showsSidebar = true }
        picked = nil
        browser.change { $0.go(to: space) }
        showSelected()
        // Its page is beside the tabs.
        if isWide { screen = page == nil ? .tabs : .page }
    }

    func editSpace(_ id: UUID) { edit(id, isNew: false) }

    /// It is there at once, and the whole phone has its color.
    func newSpace(profile: UUID? = nil) { newSpace { $0.makeSpace(profile: profile) } }

    /// Sign-ins of its own, and a Space for them. It is called as the Space is.
    func newProfile() {
        newSpace { $0.makeSpaceWithProfile() }
        namesProfile = editing
    }

    private func newSpace(_ make: (inout PhoneSidebar) -> UUID) {
        if isBesideTabs { showsSidebar = true }
        let id = browser.change(make)
        showSelected()
        // (It has no page to go back to.)
        screen = .tabs
        edit(id, isNew: true)
    }

    private func edit(_ id: UUID, isNew: Bool) {
        if id != sidebar.current { go(to: id) }
        guard let space = sidebar.space(id) else { return }
        namesProfile = nil
        spaceDraft = PhoneSpaceEditorDraft(space: space, isNew: isNew)
        (editing, editingName, isNewSpace) = (id, isNew ? "" : space.name, isNew)
        keptName = editingName
        screen = .space
    }

    /// Only one the person wrote: a Mac may have given it another one meanwhile.
    private func keepSpaceName() {
        guard let editing, !editingName.isEmpty, editingName != keptName else { return }
        keptName = editingName
        browser.change {
            $0.renameSpace(editing, to: editingName)
            if namesProfile == editing { $0.nameProfile(asSpace: editing) }
        }
    }

    func deleteSpace(_ id: UUID) {
        dismissNote()
        browser.change { $0.deleteSpace(id) }
        tidyPages()
    }

    /// Back: in the page, then to the page that opened this one.
    func back() {
        guard let page else { return }
        if isFolded, !page.canGoBack, !page.hasPageBehindProblem { return closeFold() }
        if page.reader != nil, page.problem == nil { page.closeReader() } else if page.hasPageBehindProblem { page.leaveProblem() } else if page.canGoBack { page.web.goBack() } else if let opener = page.opener, sidebar[opener] != nil {
            let id = page.id
            show(opener)
            close(id)
        }
    }
    var canGoBack: Bool { page.map(canGoBack) ?? false }
    func canGoBack(_ page: TabPage) -> Bool { page.reader != nil && page.problem == nil || page.hasPageBehindProblem || page.canGoBack || page.opener.map { sidebar[$0] != nil } == true }

    func close(_ id: UUID) {
        let item = sidebar[id]
        for (top, fold) in folds where fold.under == id { closeFold(top) }
        // The page beside it has all of the room then.
        if let pair, pair.has(id) { showOne(pair.other(than: id)) }
        closed(item?.section == .today ? "Closed \(item.map { name(of: $0) } ?? "")" : nil) { $0.close(id) }
        // (A pinned tab only goes back to its own address.)
        forget(id)
    }

    /// Only a file came, or the page closed its own window: there is nothing to put back.
    func closeEmpty(_ id: UUID) {
        close(id)
        browser.change { $0.forgetClosed([id]) }
        dismissNote()
    }

    func clearToday() { closed(stays: bases) { $0.clearToday(in: $0.current) } }

    func rename(_ item: PhoneItem) {
        isNaming = false
        renaming = item
    }

    /// The folder gets its name at once: as soon as the menu it was asked for in is gone, or the box wouldn't come up.
    func moveToNewFolder(_ id: UUID) {
        if let folder = browser.change({ $0.moveToNewFolder(id) }) { nameNewFolder(folder) }
    }

    private func nameNewFolder(_ folder: UUID) {
        Task { [weak self] in
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, isFree else { return }
                if !Self.isPresenting {
                    isNaming = true
                    return renaming = sidebar[folder]
                }
            }
        }
    }

    /// A folder in Today, with its tabs.
    func closeFolder(_ id: UUID) { closed(stays: bases) { $0.closeFolder(id) } }

    /// Undo brings all of it back, and what was being read onto the screen again, where it was.
    /// `stays`: what was on screen. Of two pages the other one is still there, and so is a pinned tab when what lay over it is closed.
    private func closed(_ words: String? = nil, stays: [UUID] = [], _ work: (inout PhoneSidebar) -> [PhoneItem]) {
        let read = sidebar.space.selected, opener = read.flatMap { openers[$0] }, was = sidebar.items
        let hidden = Set(was.filter { sidebar.isPrivate($0) }.map(\.id))
        let all = browser.change(work), gone = all.filter { folds[$0.id] == nil }
        all.forEach { if folds[$0.id] != nil { forget($0.id) } }
        stay(stays)
        // How far each was scrolled and what is behind Back: gone with the tab, unless it comes back.
        let places = gone.compactMap { item -> (id: UUID, state: Data, address: URL?, website: UUID)? in
            guard item.kind == .tab, let website = pages[item.id]?.website ?? sidebar.profile(of: item)?.website else { return nil }
            let state = if let page = pages[item.id] { page.place } else { browser.store.place(of: item.id, at: item.address, website: website) }
            return state.map { (item.id, $0, item.address, website) }
        }
        gone.forEach { forget($0.id) }
        if sidebar.space.selected != read || !hidden.isEmpty { showSelected() }
        if sidebar.selected == nil, screen == .page || screen == .menu { screen = .tabs }
        let count = gone.count { $0.kind == .tab }
        guard count > 0 else { return }
        // (A private tab is gone for good.)
        guard !gone.contains(where: { hidden.contains($0.id) }) else { return dismissNote() }
        say(words ?? (count == 1 ? "Closed 1 tab" : "Closed \(count) tabs"), button: "Undo") { [weak self] in
            guard let self else { return }
            browser.change { $0.putBack(gone, was: was) }
            for place in places where sidebar[place.id] != nil { browser.store.keepPlace(of: place.id, place.state, at: place.address, website: place.website) }
            guard let read, sidebar[read] != nil, gone.contains(where: { $0.id == read }) else { return }
            openers[read] = opener
            show(read)
        }
    }

    private func stay(_ shown: [UUID]) {
        guard sidebar.space.selected == nil, let next = shown.first(where: isHere) else { return }
        browser.change { $0.show(next) }
    }

    /// One that was closed, or put away.
    func reopen(_ id: UUID) {
        browser.change { $0.reopen(id) }
        showSelected()
        screen = .page
    }

    /// What nobody used for as long as Settings says (`PhoneClosed`). As on the Mac, a page that plays or listens stays.
    private func putAwayOldTabs() {
        guard !isDemo else { return }
        browser.change {
            $0.stillShown()
            $0.forgetOldClosed()
        }
        let old = browser.unusedTabs()
        guard !old.isEmpty else { return }
        Task { [weak self] in
            var ids = Set<UUID>()
            for item in old {
                let page = self?.pages[item.id]
                if await page?.isBusy != true { ids.insert(item.id) }
            }
            guard let self else { return }
            // (It took a moment: what was used meanwhile stays too.)
            ids.formIntersection(browser.unusedTabs().map(\.id))
            ids.subtract(onScreen.union(folds.keys))
            let gone = browser.change { $0.putAway(ids) }
            gone.forEach { forget($0.id) }
            guard !gone.isEmpty, note == nil, !UserDefaults.standard.bool(forKey: Self.putAwayKey) else { return }
            // Once: from then on the person knows where they are.
            UserDefaults.standard.set(true, forKey: Self.putAwayKey)
            say("Old tabs are put away", detail: "Hold + to get one back")
        }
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

    // MARK: More to do with a tab

    func duplicate(_ id: UUID) {
        let place = pages[id]?.place, address = sidebar[id]?.address, website = sidebar[id].flatMap { sidebar.profile(of: $0) }?.website
        guard let copy = browser.change({ $0.duplicate(id) }) else { return }
        // (With what is behind Back, as on the Mac.)
        if let place, let website { if sidebar[copy].map(sidebar.isPrivate) == true { privatePlaces[copy] = place } else { browser.store.keepPlace(of: copy, place, at: address, website: website) } }
        showSelected()
        screen = .page
    }

    func copyAddress(_ url: URL?) {
        guard let url else { return }
        UIPasteboard.general.url = url
        say("Address copied")
    }

    /// The person goes with it.
    func move(_ id: UUID, toSpace space: UUID) {
        // (Beside or over another page it can't be from there.)
        if let pair, pair.has(id) { showOne(pair.other(than: id)) }
        for (top, fold) in folds where fold.under == id { closeFold(top) }
        // (A Favorite is one in every Space, and on every device: there it goes to Today, as when it is unpinned.)
        if sidebar[id]?.section == .favorite { unpin(id) { $0.move(id, toSpace: space) } } else { browser.change { $0.move(id, toSpace: space) } }
        guard sidebar[id]?.space == space else { return }
        show(id)
    }

    func newFolder(inside parent: UUID) { if let folder = browser.change({ $0.makeFolder(inside: parent) }) { nameNewFolder(folder) } }

    /// A link on a page that opens another tab: a Flight Path can take it to another Space. False: there is none for it.
    func takePath(_ url: URL, from page: TabPage, behind: Bool = false) -> Bool {
        guard let item = sidebar[page.id], let space = sidebar.path(for: url, from: item, on: page.url) else { return false }
        let id = browser.change { $0.open(url, in: space.id, behind: behind) }
        if !behind {
            showSelected()
            screen = .page
        }
        say("Opened in \(space.name)", button: behind ? "Show" : nil) { [weak self] in if self?.sidebar[id] != nil { self?.show(id) } }
        return true
    }

    /// Another device deleted a Space that had pinned tabs here.
    func offerDeletedSpace() {
        guard let gone = browser.sync.deletedSpaces.first, isFree, note == nil, cover == nil, UIApplication.shared.applicationState == .active else { return }
        let had = [(gone.tabs, "pinned tab"), (gone.notes ?? 0, "note")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        say("\(gone.name) was deleted on your \(gone.device)", detail: "It had \(had.joined(separator: " and "))", button: "Put It Back") { [weak self] in
            self?.browser.sync.putBack(gone)
            self?.dismissNote()
        } isSeen: { [weak self] in self?.browser.sync.leave(gone) }
    }

    // MARK: Folders that fill themselves

    /// What the page on screen offers for one.
    func feedOfPage() async -> String? {
        guard let page else { return nil }
        let found = try? await page.web.callAsyncJavaScript(PhoneFeeds.findScript, arguments: [:], in: nil, contentWorld: .corner)
        return PhoneFeeds.offer(found as? [String] ?? [], page: page.url)
    }

    func goHome(_ id: UUID) {
        browser.change { $0.goHome(id) }
        browser.store.forgetPlace(of: id)
        if let page = pages[id], let url = sidebar[id]?.url { page.load(url) }
    }

    /// Back to Today, which takes it from the Macs' lists too.
    func unpin(_ id: UUID) { unpin(id) { $0.unpin(id) } }

    /// A row was let go there (`PhoneSpaces`).
    func drop(_ id: UUID, _ place: PhoneSidebar.Drop) {
        var new = sidebar
        guard new.drop(id, place) else { return }
        if sidebar[id]?.section == .pinned, new[id]?.section == .today { unpin(id) { _ = $0.drop(id, place) } } else { browser.change { _ = $0.drop(id, place) } }
    }

    private func unpin(_ id: UUID, _ how: (inout PhoneSidebar) -> Void) {
        guard let old = sidebar[id], old.section != .today else { return }
        let list = old.section == .favorite ? old.profile.map { sidebar.favorites(of: $0) } : old.space.map { sidebar.pinned(in: $0, folder: old.parent) }
        let neighbor = list.flatMap { list in list.firstIndex { $0.id == id }.flatMap { $0 > 0 ? list[$0 - 1].id : nil } }
        browser.change(how)
        say("\(old.shownTitle) is in Today now", detail: browser.sync.isOn && old.entry == nil ? "On your Macs it isn\u{2019}t pinned any more" : nil, button: "Undo") { [weak self] in
            self?.browser.change { $0.pinAgain(old, after: neighbor) }
        }
    }

    func arrived(_ file: PhoneFile) {
        // (Unlocked, it comes up.)
        if isPrivateLocked, downloads.files.isPrivate(file.id) { return }
        if showsDownloads, !downloads.files.isPrivate(file.id) { return announce("\(PhonePageRules.title(file.name)) is here") }
        showWaitingFile()
        // It comes up by itself, as soon as nothing is in front.
        if isFree { dismissNote() } else {
            say("\(PhonePageRules.title(file.name)) is here", button: "Show") { [weak self] in
                if self?.screen == .search || self?.screen == .menu || self?.screen == .space { self?.leaveSearch() }
            }
        }
    }

    /// Not those of private tabs while they are locked.
    private var waitingFiles: [PhoneFile] { downloads.files.unseen.filter { !isPrivateLocked || !downloads.files.isPrivate($0.id) } }

    /// What has just gone gets the time to leave, and what a page or iOS has open (a site's file picker, Share) isn't in `isFree`.
    func showWaitingFile() {
        guard showing == nil, !waitingFiles.isEmpty else { return }
        showing = Task { [weak self] in
            while let self, isFree, !waitingFiles.isEmpty {
                try? await Task.sleep(for: .milliseconds(700))
                let new = waitingFiles
                guard isFree, !Self.isPresenting, let first = new.first else { continue }
                // One after the other would be a lot to put away. (Private ones are in no list.)
                let listed = new.filter { !self.downloads.files.isPrivate($0.id) }
                if listed.count > 1 {
                    listed.forEach { self.downloads.files.seen($0.id) }
                    say("\(listed.count) files are here", button: "Show") { [weak self] in self?.showDownloads() }
                } else {
                    downloads.files.seen(first.id)
                    // A Space somebody shared: iOS would only show its links.
                    if let url = downloads.files.url(of: first.id), !downloads.files.isPrivate(first.id), PhoneShare.canBe(url), case .success(let share) = await Self.read(url) { offer(share) } else { file = first.id }
                }
            }
            self?.showing = nil
        }
    }

    /// It was put away.
    func closeFile() {
        guard let old = file else { return }
        file = nil
        // (It is still on screen while it goes.)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.downloads.files.closed(old)
        }
    }

    /// The newest ones. All of them are in the Library.
    func showDownloads() {
        if screen == .search || screen == .menu || screen == .space { leaveSearch() }
        sheet = .downloads
    }

    /// The list that is open says what becomes of a file.
    var showsDownloads: Bool { sheet == .downloads || sheet == .library(.downloads) }

    /// Those that stopped by themselves.
    func goOnWithFiles() { if network.currentPath.status == .satisfied, UIApplication.shared.applicationState == .active { downloads.goOnByItself() } }

    /// iOS's own sheet, over the page. (A `ShareLink` would go with the menu it is in.)
    func share(_ url: URL) {
        guard let window = page?.web.window ?? UIApplication.shared.connectedScenes.lazy.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, let root = window.rootViewController else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = root.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: root.view.bounds.midX, y: root.view.bounds.maxY - 60, width: 1, height: 1)
        root.present(sheet, animated: true)
    }

    /// That one, and the one for printing.
    func dismissSystemSheets() {
        guard Self.isPresenting else { return }
        UIPrintInteractionController.shared.dismiss(animated: false)
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] {
                if let sheet = window.rootViewController?.presentedViewController as? UIActivityViewController { sheet.dismiss(animated: false) }
            }
        }
    }

    static var isPresenting: Bool {
        UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene)?.windows.contains { $0.rootViewController?.presentedViewController != nil } == true }
    }

    /// "Aere loads this page when you're back online."
    private func loadWaitingPages() {
        guard network.currentPath.status == .satisfied else { return }
        downloads.goOnByItself()
        browser.icons.askAgain()
        browser.blocking.askAgain()
        for page in pages.values where page.problem?.waitsForInternet == true { page.reload() }
    }

    /// The network says it is there a moment before it is.
    private func networkChanged() {
        goOn()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.goOn()
        }
    }

    private func goOn() {
        loadWaitingPages()
        // (By itself it would try again a minute later.)
        if network.currentPath.status == .satisfied, browser.sync.trouble == .offline, UIApplication.shared.applicationState == .active { browser.sync.wake() }
    }

    /// Deletes for good, on the Macs too.
    func delete(_ id: UUID) {
        let shown = bases
        forget(id)
        browser.change { $0.delete(id) }
        stay(shown)
        showSelected()
        if sidebar.selected == nil, screen == .page || screen == .menu { screen = .tabs }
    }

    // MARK: Pages

    /// The page of what is selected, made when it isn't there.
    func showSelected() {
        leaveFolds()
        cards.arrange(pair.map { pair in base.map { [$0, pair.other(than: $0)] } ?? [] } ?? base.map { [$0] } ?? [])
        turnVideos()
        if !sidebar.hasPrivate, privateData != nil {
            (privateData, privatePlaces) = (nil, [:])
            textSizes.forgetPrivate()
            parts.forgetPrivate()
            downloads.forgetPrivate()
            TabPage.forgetPages()
        }
        if !sidebar.hasPrivate { isPrivateLocked = false }
        showLock()
        for page in pages.values where page.id != sidebar.space.selected { page.putDown() }
        // (What is under or beside it first: the one the person is in was used last.)
        let shown = sidebar.space.selected
        for id in onScreen.filter({ $0 != shown }) + [shown].compactMap(\.self) { if let item = sidebar[id] { ready(item) } }
        rest(but: Self.mostPages)
    }

    private func ready(_ item: PhoneItem) {
        guard let website = sidebar.profile(of: item)?.website else { return }
        if let page = pages[item.id], page.website == website {
            page.used = Date()
            page.showAgain()
            return
        }
        // (Another profile's sign-ins now: what is behind Back was loaded with the old ones.)
        if pages[item.id] != nil { forget(item.id) }
        let page = TabPage(id: item.id, website: website, model: self)
        pages[item.id] = page
        page.opener = openers[item.id]
        page.isFold = folds[item.id].map { !$0.isGrowing } ?? false
        if let place = privatePlaces.removeValue(forKey: item.id) ?? browser.store.place(of: item.id, at: item.address, website: website) { page.restore(place, at: item.address) } else if let url = item.address { page.load(url) }
    }

    // MARK: More than one page on the screen

    struct Fold {
        /// The pinned tab.
        let under: UUID
        /// Where a sign-in that began with the link ends (`PhoneFold.returns`).
        let returns: Set<String>
        /// It is on its way out, and closed once it is gone.
        var isLeaving = false
        /// It is on its way to being a tab like any other.
        var isGrowing = false
    }

    /// The tab whose page the person is in, or has something over.
    var base: UUID? { sidebar.space.selected.map { id in folds[id].flatMap { $0.isLeaving || sidebar[$0.under] == nil ? nil : $0.under } ?? id } }
    /// The person is in what lies over a pinned tab, and the bar is for that.
    var isFolded: Bool { sidebar.space.selected.flatMap { folds[$0] }.map { !$0.isLeaving && !$0.isGrowing && sidebar[$0.under] != nil } ?? false }
    /// One is coming or going: the second press of a quick double one isn't for what stands there now.
    private(set) var isTurning = false
    func turn() {
        isTurning = true
        turning?.cancel()
        turning = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.isTurning = false }
        }
    }
    /// What lies over this tab. (A Favorite can be on screen in another Space too: there it has nothing over it.)
    func fold(over id: UUID) -> (page: TabPage, isGrowing: Bool)? {
        for (top, fold) in folds where fold.under == id && !fold.isLeaving && sidebar[top]?.space == sidebar.current { if let page = pages[top] { return (page, fold.isGrowing) } }
        return nil
    }

    /// The row that stands for what is on screen.
    func row(of space: PhoneSpace) -> UUID? { space.selected.map { id in folds[id].flatMap { $0.isLeaving || $0.isGrowing ? nil : $0.under } ?? id } }

    var canPair: Bool { isDuo && isOpen }
    /// The two that are on screen. Another tab is shown alone, and either of the two brings both back.
    var pair: PhonePair? {
        guard canPair, let base, let pair = pairs[sidebar.current], pair.has(base), isHere(pair.other(than: base)) else { return nil }
        return pair
    }
    /// A tab of the Space on screen.
    private func isHere(_ id: UUID) -> Bool { sidebar[id].map { $0.kind == .tab && sidebar.home(of: $0)?.id == sidebar.current } ?? false }
    /// From the left.
    var bases: [UUID] { pair.map { [$0.left, $0.right] } ?? base.map { [$0] } ?? [] }
    var onScreen: Set<UUID> {
        let bases = bases
        return Set(bases + bases.compactMap { fold(over: $0)?.page.id } + [sidebar.space.selected].compactMap(\.self))
    }
    /// It is there and nothing lies over it: it may ask and say something.
    func isInFront(_ page: TabPage) -> Bool { onScreen.contains(page.id) && fold(over: page.id) == nil }

    /// A finger is on this page.
    func touched(_ page: TabPage) {
        guard screen == .page, page.id != sidebar.space.selected, isInFront(page) else { return }
        browser.change { $0.show(page.id) }
        showSelected()
    }

    /// A link was pressed. False: it is followed in its tab.
    func openFold(_ url: URL, from page: TabPage) -> Bool {
        // (Pressed twice.)
        if fold(over: page.id) != nil { return true }
        // (VoiceOver's press in the other one of two pages is no touch.)
        touched(page)
        guard screen == .page, self.page === page, let item = sidebar[page.id], item.section != .today, PhoneFold.opens(url, from: page.url, home: item.url) else { return false }
        let top = browser.change { $0.open(url) }
        folds[top] = Fold(under: page.id, returns: PhoneFold.returns(of: url, to: [item.url, page.url]))
        openers[top] = page.id
        turn()
        showSelected()
        return true
    }

    /// The page over a pinned tab wants to go to `url`. True: the pinned tab goes there, signed in.
    func takesBack(_ url: URL, from page: TabPage) -> Bool {
        guard let fold = folds[page.id], !fold.isLeaving, !fold.isGrowing, let under = pages[fold.under], PhoneFold.isReturn(url, to: fold.returns) else { return false }
        under.load(url)
        closeFold(page.id)
        return true
    }

    /// The same, after a form led there: that can't be sent again, so the pinned tab loads its own page once more.
    func cameBack(to url: URL, from page: TabPage) {
        guard let fold = folds[page.id], !fold.isLeaving, let under = pages[fold.under], PhoneFold.isReturn(url, to: fold.returns) else { return }
        if let own = under.url { under.load(own) }
        closeFold(page.id)
    }

    func closeFold() { if let top = sidebar.space.selected, folds[top] != nil { closeFold(top) } }

    func closeFold(_ top: UUID) {
        guard let fold = folds[top] else { return }
        leaveFold(top)
        if sidebar.space.selected == top { show(fold.under) }
    }

    /// Holding + brings it back.
    private func leaveFold(_ top: UUID) {
        guard folds[top]?.isLeaving == false else { return }
        folds[top]?.isLeaving = true
        turn()
        Task { [weak self] in
            // (It is still to be seen while it goes.)
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, let under = folds[top]?.under else { return }
            browser.change { $0.close(top, over: under) }
            forget(top)
        }
    }

    /// The person went to another tab of this Space: what lay over the last one goes with it.
    private func leaveFolds() {
        // (Closed, the phone shows one of two pages. What lies over the other one is there again when it is opened.)
        let bases = bases + hiddenHalf
        for (top, fold) in folds where !fold.isLeaving {
            guard let item = sidebar[top], let under = sidebar[fold.under], sidebar.isTogether(item, under), !fold.isGrowing || bases.contains(fold.under) else { freeFold(top); continue }
            if item.space == sidebar.current, !bases.contains(fold.under) { leaveFold(top) }
        }
    }

    private var hiddenHalf: [UUID] {
        guard !canPair, let base, let pair = pairs[sidebar.current], pair.has(base) else { return [] }
        return [pair.other(than: base)]
    }

    /// From here on it is a tab like any other.
    private func freeFold(_ top: UUID) {
        guard folds[top] != nil else { return }
        folds[top] = nil
        pages[top]?.isFold = false
    }

    func foldToTab(isCalm: Bool) {
        guard let top = sidebar.space.selected, isFolded else { return }
        pages[top]?.isFold = false
        folds[top]?.isGrowing = true
        turn()
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(isCalm ? 200 : 480))
            guard let self, let fold = folds[top], fold.isGrowing else { return }
            // It already is where the tab's page will be.
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                // (Of two pages it is the one now that it lay over.)
                if let space = self.sidebar[top]?.space, var pair = self.pairs[space], pair.has(fold.under) {
                    pair.put(top, onLeft: pair.left == fold.under)
                    self.pairs[space] = pair
                }
                self.freeFold(top)
                self.showSelected()
            }
        }
    }

    /// Beside the page that is there, or in the place of one of the two.
    func showBeside(_ id: UUID, onLeft: Bool) {
        guard canPair, let base, isHere(id) else { return }
        if var pair {
            pair.put(id, onLeft: onLeft)
            pairs[sidebar.current] = pair
        } else if let pair = PhonePair(left: onLeft ? id : base, right: onLeft ? base : id) { pairs[sidebar.current] = pair } else { return }
        show(id)
    }

    /// The other one goes. It is still in the list.
    func showOne(_ id: UUID) {
        guard pair?.has(id) == true else { return }
        // (What lies over it stays there.)
        let top = fold(over: id)?.page.id ?? id
        if sidebar.space.selected != top {
            browser.change { $0.show(top) }
            showSelected()
        }
        pairs[sidebar.current] = nil
        showSelected()
    }

    func letGoOfCut(at place: Double) {
        guard var pair else { return }
        if let stays = pair.letGo(at: place) { showOne(stays) } else { pairs[sidebar.current] = pair }
    }

    /// A page wants a window of its own: WebKit fills it, so it gets the page's own configuration.
    func makePage(for configuration: WKWebViewConfiguration, from opener: TabPage) -> TabPage? {
        guard let item = sidebar[opener.id], sidebar.profile(of: item)?.website == opener.website else { return nil }
        // A Favorite's page can open one while another Space is on screen: it belongs beside its opener.
        let id = browser.change { $0.open(nil, in: $0.home(of: item)?.id) }
        let page = TabPage(id: id, website: opener.website, model: self, configuration: configuration)
        page.opener = opener.id
        openers[id] = opener.id
        pages[id] = page
        // (That one is needed now, as the tab it is.)
        freeFold(opener.id)
        cards.arrange([id])
        turnVideos()
        screen = .page
        rest(but: Self.mostPages)
        return page
    }

    /// Another tab is on screen: the video of the one before goes on in iOS's small window, and one that is there comes back into its page.
    private func turnVideos() {
        let shown = onScreen, last = lastShown
        guard shown != last else { return }
        lastShown = shown
        // (Closed: then its video ends with it.)
        if hasSmallVideo { for id in last.subtracting(shown) where sidebar[id] != nil && folds[id]?.isLeaving != true { pages[id]?.shrinkVideo(isLeaving: true) } }
        for id in shown.subtracting(last) { pages[id]?.growVideo() }
    }

    private func forget(_ id: UUID) {
        pages.removeValue(forKey: id)?.end()
        openers[id] = nil
        folds[id] = nil
        privatePlaces[id] = nil
        browser.store.forgetPlace(of: id)
    }

    /// How far it was scrolled, and what is behind Back.
    private func keepPlace(_ page: TabPage) {
        if sidebar.isPrivate(website: page.website) { return privatePlaces[page.id] = page.place }
        browser.store.keepPlace(of: page.id, page.place, at: sidebar[page.id]?.address, website: page.website)
    }

    /// Keeps the newest `count` ready, the one on screen always.
    private func rest(but count: Int) {
        // (With what lies over the page that only the open phone shows.)
        let hidden = hiddenHalf, shown = onScreen.union(folds.filter { !$0.value.isLeaving && hidden.contains($0.value.under) }.keys)
        let old = pages.values.filter { !shown.contains($0.id) }.sorted { $0.used > $1.used }.dropFirst(max(0, count - shown.count))
        var kept = Set(pages.keys).subtracting(old.map(\.id))
        // A window to sign in with tells the page that opened it how it went: that one has to be there.
        for id in Array(kept) {
            var next = openers[id]
            while let opener = next, pages[opener] != nil, kept.insert(opener).inserted { next = openers[opener] }
        }
        for page in old where !kept.contains(page.id) && page.video != .small && listener.tab != page.id {
            keepPlace(page)
            pages.removeValue(forKey: page.id)?.end()
        }
    }

    /// What sync took away or moved to another profile.
    func tidyPages() {
        let known = Set(sidebar.items.map(\.id))
        for id in pages.keys where !known.contains(id) { forget(id) }
        openers = openers.filter { known.contains($0.key) }
        for (space, pair) in pairs where !known.contains(pair.left) || !known.contains(pair.right) || sidebar.space(space) == nil { pairs[space] = nil }
        browser.store.forgetPlaces(but: known)
        browser.icons.forget(but: Set(sidebar.profiles.map(\.id)))
        // (A Mac deleted it meanwhile.)
        if screen == .space, editing.flatMap(sidebar.space) == nil { leaveSearch() }
        browser.blocking.forget(but: Set(sidebar.profiles.map(\.id)))
        showSelected()
        if sidebar.selected == nil, screen == .page || screen == .menu { screen = .tabs }
    }

    // MARK: What sites and History left here, for the Space's profile

    private var profile: PhoneProfile? { sidebar.profile(sidebar.keptSpace.profile) }

    /// Counts up whenever something of it was taken away.
    private(set) var siteDataChanges = 0

    func sitesWithData() async -> [String] {
        guard let profile else { return [] }
        return await PhoneSiteData.sites(of: profile.website)
    }

    /// Cookies, sign-ins, caches and all else of these sites.
    func forgetData(of sites: Set<String>) async {
        guard let profile else { return }
        func isOne(_ url: URL?) -> Bool { sites.contains { PhonePageRules.isHost(url?.host(), within: $0) } }
        dismissNote()
        await PhoneSiteData.forget(sites, of: profile.website)
        siteDataChanges += 1
        textSizes.forget(where: { host in sites.contains { PhonePageRules.isHost(host, within: $0) } })
        parts.forget(where: { host in sites.contains { PhonePageRules.isHost(host, within: $0) } })
        browser.icons.forget(profile: profile.id, sites.compactMap { URL(string: "https://\($0)") }, tabs: tabs(of: profile))
        forgetPlaces(of: profile.website, where: isOne)
        for page in pages.values where page.website == profile.website && isOne(page.url) { page.reloadByItself() }
    }

    func clear(_ range: PhoneSiteData.Range, history: Bool, cookies: Bool, files: Bool) async {
        guard let profile else { return }
        let since = range.since
        if history {
            // (Only those of that time: another day's pages keep their icons.)
            if let since { await forgetHistory(browser.store.pages(since: since, profile: profile.id)) } else { forgetHistory() }
        }
        guard cookies || files else { return }
        dismissNote()
        await PhoneSiteData.clear(cookies: cookies, files: files, since: since, of: profile.website)
        siteDataChanges += 1
        if since == nil { browser.icons.forget(profile: profile.id) }
        if since == nil, cookies {
            textSizes.forget()
            parts.forget()
        }
        guard cookies else { return }
        // (All of it: then what was typed into a page goes too. A tab of last week isn't part of the last hour.)
        if since == nil { forgetPlaces(of: profile.website) }
        for page in pages.values where page.website == profile.website { page.reloadByItself() }
    }

    /// `urls`: nil is all of it. What is behind Back is History too, so it isn't kept: on a page that is ready it stays until that one is put to rest.
    func forgetHistory(_ urls: [URL]? = nil) {
        guard let profile else { return }
        // (Undo of a tab closed a moment ago would bring its Back list with it.)
        dismissNote()
        browser.store.forgetHistory(profile: profile.id, urls)
        browser.change { $0.forgetClosed(of: profile.id, urls) }
        browser.icons.forget(profile: profile.id, urls, tabs: tabs(of: profile))
        // (They are named after sites.)
        if urls == nil {
            textSizes.forget()
            parts.forget()
        }
        forgetPlaces(of: profile.website)
    }

    /// A site the person still has a tab of keeps its icon.
    private func tabs(of profile: PhoneProfile) -> [URL] { sidebar.items.filter { sidebar.profile(of: $0)?.id == profile.id }.flatMap { [$0.url, $0.address] }.compactMap { $0 } }

    // MARK: One site

    func blocksAds(on page: TabPage) -> Bool { profile(of: page).map { browser.blocking.blocksAds(on: page.url, profile: $0) } ?? false }
    func rejectsBanners(on page: TabPage) -> Bool { profile(of: page).map { browser.blocking.rejectsBanners(on: page.url, profile: $0) } ?? false }

    func setBlocksAds(_ blocks: Bool, on page: TabPage) {
        guard let profile = profile(of: page) else { return }
        browser.blocking.setBlocksAds(blocks, on: page.url, profile: profile)
        page.reloadByItself()
    }

    func setRejectsBanners(_ rejects: Bool, on page: TabPage) {
        guard let profile = profile(of: page) else { return }
        browser.blocking.setRejectsBanners(rejects, on: page.url, profile: profile)
        page.reloadByItself()
    }

    /// Whether the app is dark now.
    var isDark: Bool {
        switch browser.look {
        case .system: (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.traitCollection.userInterfaceStyle == .dark
        case .light: false
        case .dark: true
        }
    }

    func look(of url: URL?, on page: TabPage) -> SiteLook { browser.look(of: url, profile: profile(of: page)) }

    /// For the site the page is of.
    func setLook(_ look: AppLook, on page: TabPage) {
        guard let profile = profile(of: page) else { return }
        browser.setLook(look, of: page.url, profile: profile)
        followLook()
    }

    /// Something about it was chosen: the pages that are ready change where they are.
    func followLook() { pages.values.forEach { $0.followLook() } }

    private func profile(of page: TabPage) -> UUID? { sidebar[page.id].flatMap { sidebar.profile(of: $0) }?.id }

    private func forgetPlaces(of website: UUID, where isOne: (URL?) -> Bool = { _ in true }) {
        for item in sidebar.items where sidebar.profile(of: item)?.website == website && isOne(item.address) { browser.store.forgetPlace(of: item.id) }
        for page in pages.values where page.website == website && isOne(page.url) { page.forgetsPlace = true }
    }

    // MARK: A word at the bottom

    /// `action`: what its button does. (First of the two: Swift gives a closure after the brackets to the first there is, so Undo ran when its time was up.)
    /// `isSeen`: it had its time, or was answered. Not when another word took its place.
    func say(_ text: String, detail: String? = nil, button: String? = nil, action: @escaping () -> Void = {}, isSeen: (() -> Void)? = nil) {
        note = Note(text: text, detail: detail, button: button, comesAgain: isSeen != nil, action: action)
        noteTimer?.cancel()
        noteTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, note != nil else { return }
            note = nil
            isSeen?()
        }
        announce([text, detail].compactMap { $0 }.joined(separator: ". "))
    }

    /// For VoiceOver alone.
    func announce(_ text: String) { UIAccessibility.post(notification: .announcement, argument: text) }

    func dismissNote() { note = nil }

    // MARK: For pictures

    #if DEBUG
    private func showShelfDemo() {
        let profile = sidebar.keptSpace.profile, day = 86_400.0, map = URL(string: "https://en.wikipedia.org/wiki/Cartography")!
        browser.changeShelf { shelf in
            for (index, page) in [("Paper", "Paper"), ("Kettle", "Kettle"), ("Sourdough", "Sourdough"), ("Teapot", "Teapot")].enumerated() {
                shelf.readLater(URL(string: "https://en.wikipedia.org/wiki/\(page.0)"), title: page.1, profile: profile, now: Date() - Double(index) * day)
            }
            for page in shelf.pages(of: profile).suffix(2) { shelf.setRead(true, page.id) }
            if case .success(let mark) = shelf.mark("the study and practice of making and using maps", before: "Cartography is ", after: "", on: map, title: "Cartography", profile: profile) { shelf.change(mark.id, note: "For the talk") }
            _ = shelf.mark("Maps have been one of the most important human inventions", before: "", after: "", color: "pink", on: map, title: "Cartography", profile: profile)
            let trip = NoteDocument(blocks: [.init(kind: .h1, runs: [.init(text: "Lisbon in March")]), .init(kind: .check, checked: true, runs: [.init(text: "Passport")]), .init(kind: .check, checked: true, runs: [.init(text: "Window seats")]), .init(kind: .check, runs: [.init(text: "Book the tram tour")]), .init(runs: [.init(text: "Ask Mara about the place with the tiles.")])])
            let talk = NoteDocument(blocks: [.init(kind: .h1, runs: [.init(text: "Talk about maps")]), .init(runs: [.init(text: "Start with the one that is wrong on purpose.")]), .init(kind: .bullet, runs: [.init(text: "What you leave out")]), .init(kind: .bullet, runs: [.init(text: "Who it is for")])])
            for note in [talk, trip] { shelf.write(note.encoded(), to: UUID(), profile: profile) }
        }
    }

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
        if name == "many" {
            browser.change { for number in 1...100 { $0.open(URL(string: "https://example.com/\(number)"), title: number % 10 == 0 ? "\(number) " + String(repeating: "A very long title that goes on. ", count: 8) : number % 10 == 5 ? "\(number) \u{0645}\u{0642}\u{0627}\u{0644} \u{0637}\u{0648}\u{064A}\u{0644}" : "Tab \(number)", behind: true) } }
        }
        // Any page there is: `-open <address>`.
        if let url = UserDefaults.standard.string(forKey: "open").flatMap(URL.init(string:)) { browser.change { _ = $0.open(url) } }
        showSelected()
        switch name {
        case "tabs", "work", "folders", "sorted", "many": screen = .tabs
        case "private": newPrivateTab(); open(URL(string: "https://example.com")!)
        case "space": screen = .tabs; newSpace()
        case "closed": screen = .tabs; clearToday()
        case "feed": screen = .tabs; sheet = .feed
        case "search": screen = .search
        case "settings": screen = .tabs; sheet = .settings
        case "history": screen = .tabs; sheet = .library(.history)
        case "downloads": screen = .tabs; downloads.showDemo(); sheet = .library(.downloads)
        case "newest": screen = .tabs; downloads.showDemo(); showDownloads()
        case "reading", "marks", "notes": screen = .tabs; showShelfDemo(); sheet = .library(LibraryPlace(rawValue: name) ?? .reading)
        case "ask":
            screen = .page
            // (A page that is only on its way ends the questions about the last one.)
            Task { [weak self] in
                while self?.page?.web.isLoading == true { try? await Task.sleep(for: .milliseconds(100)) }
                self?.page?.startAsking()
            }
        case "pair":
            screen = .page
            // (How wide the phone is, it only knows once it is on screen.)
            Task { [weak self] in
                for _ in 0..<30 where self?.canPair == false { try? await Task.sleep(for: .milliseconds(100)) }
                guard let self, let other = sidebar.today(in: sidebar.current).first(where: { $0.id != self.sidebar.space.selected && $0.url != nil }) else { return }
                showBeside(other.id, onLeft: false)
            }
        case "fold":
            screen = .page
            if let page { browser.change { $0.pin(page.id) } }
            if let page { _ = openFold(URL(string: "https://example.com")!, from: page) }
        default: screen = .page
        }
    }
    #endif
}
