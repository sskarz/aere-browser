//
//  WebKitTabEngine.swift
//  Aere Browser
//
//  System WebKit implementation of TabEngine: the configuration recipe (Safari user agent, preferences),
//  one WKWebsiteDataStore per profile, tab creation, external-scheme hand-off, the file-upload panel and
//  downloads.
//
//  Profiles → data stores:
//    • persistent profile  → WKWebsiteDataStore(forIdentifier: profile.dataStoreID) (non-zero UUID)
//    • incognito profile   → WKWebsiteDataStore.nonPersistent(), one per incognito window
//  Stores are cached per profile so every tab of a profile shares one store object, and so deleting a
//  profile can drop the last reference before WKWebsiteDataStore.remove(forIdentifier:).
//

import AppKit
import Darwin
import Foundation
import WebKit

@MainActor
final class WebKitTabEngine: TabEngine {
    let downloads: DownloadCenter
    /// True under the E2E test host: never launches other apps or shows system panels.
    let isTesting: Bool

    private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    /// The single "aere" script message handler (see AerePageScript).
    private let scriptRouter = ScriptMessageRouter()
    /// (M12e) The single page-world handler of the `Notification` shim (see NotificationPageScript).
    private let notificationRouter = NotificationMessageRouter()

    /// URLs handed to other apps (mailto:, facetime:, …). Under tests they are recorded instead of opened.
    private(set) var externallyOpenedURLs: [URL] = []

    /// Tabs that asked for Web Inspector under tests (the private show call is skipped there).
    var inspectorRequests: [UUID] = []

    /// Test hook: answers `<input type=file>` instead of an NSOpenPanel.
    var openPanelResponder: ((WKOpenPanelParameters) -> [URL]?)?

    /// (M12b) Test hook: answers save panels (Export as PDF, Save Page As, "Ask where to save" downloads) instead
    /// of an NSSavePanel; nil = cancelled. Without it the test host cancels every save panel.
    var savePanelResponder: ((SavePanelRequest) -> URL?)?
    /// (M12b QA) Test hook: like `savePanelResponder`, but the test answers later through the completion (a save
    /// panel the user hasn't answered yet). Takes precedence over `savePanelResponder`.
    var savePanelDeferredResponder: ((SavePanelRequest, @escaping @MainActor (URL?) -> Void) -> Void)?
    /// (M12b) Every save panel asked for, in order.
    var savePanelRequests: [SavePanelRequest] = []
    /// (M12b) Test hook: where a print job is saved as a PDF (no print or progress panel). Without it the test
    /// host only records the job; nothing ever reaches a printer.
    var printResponder: ((PrintJobRequest) -> URL?)?
    /// (M12b) Every print job asked for, in order.
    var printRequests: [PrintJobRequest] = []

    /// (M12c) Saving and filling passwords (nil: never offered).
    weak var passwords: PasswordManager?
    /// (M12f) Saving and filling addresses (nil: never offered).
    weak var addresses: AddressManager?
    /// (M12d) Page language detection and on-device translation (one per engine, so per session).
    var translation: PageTranslationManager?
    /// (M12e) Website notifications (one per engine, so per session; nil: no shim, no notifications).
    var notifications: NotificationManager? {
        didSet { notifications?.engine = self }
    }

    /// (M6) Adds content-blocking rule lists, Boost scripts and the profile's web extension controller to
    /// every new web view configuration (see WebContentServices).
    weak var contentConfigurator: WebContentConfigurator?
    /// Every tab this engine made that isn't closed (weak), so settings changes can reach live web views.
    private let liveTabs = NSHashTable<WebKitTab>.weakObjects()

    var openTabs: [WebKitTab] { liveTabs.allObjects.filter { !$0.isClosed } }

    func register(_ tab: WebKitTab) { liveTabs.add(tab) }

    func favicon(for url: URL?, profile: TabProfile) -> NSImage? { favicons.image(for: url, profile: profile) }

    /// (M9) Site icons, per profile and origin (see FaviconStore).
    let favicons: FaviconStore
    /// (M9) Any tab's media state changed (Now Playing follows it across windows, Peek and Little Arc).
    var onMediaChange: ((WebKitTab) -> Void)?

    init(downloadsDirectory: URL, isTesting: Bool, faviconDirectory: URL? = nil) {
        self.downloads = DownloadCenter(directory: downloadsDirectory)
        self.isTesting = isTesting
        favicons = FaviconStore(directory: faviconDirectory)
        downloads.isTesting = isTesting
        favicons.engine = self
        // (M12b) "Ask where to save each download" uses the same save panel (and test hook) as Export as PDF.
        downloads.savePanelPresenter = { [weak self] request, window, completion in
            guard let self else { return completion(nil) }
            self.presentSavePanel(request, for: window, completion: completion)
        }
        // (Decisions 2026-12-13) Try Again / Resume start the download from the profile's own data store.
        downloads.webViewProvider = { [weak self] profile in
            guard let self, let profile else { return nil }
            return self.downloadWebView(for: profile)
        }
    }

    /// (Decisions 2026-12-13) One hidden web view per profile that starts downloads again (Try Again) and carries paused
    /// ones on (Resume): the profile's website data store (its cookies, its private session) and Aere's user agent, no
    /// page ever loaded in it. Dropped with the profile (`releaseProfile`), so it never holds a data store open.
    private var downloadWebViews: [UUID: WKWebView] = [:]

    func downloadWebView(for profile: TabProfile) -> WKWebView {
        if let cached = downloadWebViews[profile.id] { return cached }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore(for: profile)
        configuration.applicationNameForUserAgent = Self.safariApplicationName
        let webView = WKWebView(frame: .zero, configuration: configuration)
        downloadWebViews[profile.id] = webView
        return webView
    }

    // MARK: Data stores

    /// The profile's data store (created on first use).
    func dataStore(for profile: TabProfile) -> WKWebsiteDataStore {
        if let cached = dataStores[profile.id] { return cached }
        let store: WKWebsiteDataStore
        if let identifier = Self.persistentStoreID(of: profile) {
            store = WKWebsiteDataStore(forIdentifier: identifier)
            // (#107) Under tests, every data store opened is also appended to a ledger (`TestDataStoreLedger`). A
            // failing async test makes XCTest exit and relaunch the host, so teardown never removes that run's stores;
            // the next test class removes what the ledger lists. Only ids written there are ever swept.
            if Self.instantiatedDataStoreIDs.insert(identifier).inserted, AereLaunchOptions.current.isUITesting {
                TestDataStoreLedger.record(identifier)
            }
        } else {
            store = .nonPersistent()
        }
        dataStores[profile.id] = store
        return store
    }

    /// `WKWebsiteDataStore(forIdentifier:)` raises an Objective-C exception for the all-zero UUID.
    static let zeroUUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    /// The identifier of `profile`'s on-disk data store; nil for incognito (and a profile without a usable id).
    private static func persistentStoreID(of profile: TabProfile) -> UUID? {
        guard let identifier = profile.dataStoreID, !profile.isIncognito, identifier != zeroUUID else { return nil }
        return identifier
    }

    /// Every persistent data-store identifier this process has opened (across engines/test sessions).
    private(set) static var instantiatedDataStoreIDs: Set<UUID> = []

    /// `WKWebsiteDataStore.remove(forIdentifier:)` crashes (null RunLoop in
    /// `removeDataStoreWithIdentifierImpl`) if it is the first WebKit call in the process: WebKit hasn't
    /// set up its main run loop yet. Creating one web view once initializes WebKit.
    private static var isWebKitInitialized = false
    static func ensureWebKitInitialized() {
        guard !isWebKitInitialized else { return }
        isWebKitInitialized = true
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        _ = WKWebView(frame: .zero, configuration: configuration)
    }

    func releaseProfile(_ profileID: UUID) {
        dataStores[profileID] = nil
        downloadWebViews[profileID] = nil
    }

    /// Removes a persistent profile's data store from disk. WebKit refuses while a WKWebView or the store
    /// object is still alive, and web views are released a moment after their tab closes, so it retries a
    /// few times (every 0.25 s for up to ~5 s) before reporting the error.
    func removeWebsiteData(for profile: TabProfile, completion: @escaping @MainActor (Error?) -> Void) {
        downloads.forgetProfile(profile.id)
        guard let identifier = Self.persistentStoreID(of: profile) else { return completion(nil) }
        releaseProfile(profile.id)
        favicons.removeAll(for: profile.id)
        Self.removeDataStore(identifier, attemptsLeft: 20, completion: completion)
    }

    static func removeDataStore(_ identifier: UUID, attemptsLeft: Int, completion: @escaping @MainActor (Error?) -> Void) {
        ensureWebKitInitialized()
        WKWebsiteDataStore.remove(forIdentifier: identifier) { error in
            MainActor.assumeIsolated {
                if error != nil, attemptsLeft > 1 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        MainActor.assumeIsolated {
                            removeDataStore(identifier, attemptsLeft: attemptsLeft - 1, completion: completion)
                        }
                    }
                } else {
                    completion(error)
                }
            }
        }
    }

    // MARK: Clearing website data (M12a)

    /// The cache types "Cached files" removes.
    static let cacheDataTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                              WKWebsiteDataTypeOfflineWebApplicationCache, WKWebsiteDataTypeFetchCache]

    /// Everything else WebKit keeps for a site ("Cookies and site data"): cookies, local and session storage,
    /// IndexedDB, WebSQL, service workers, file system, media keys, hash salts…
    static var siteDataTypes: Set<String> { WKWebsiteDataStore.allWebsiteDataTypes().subtracting(cacheDataTypes) }

    func clearWebsiteData(for profile: TabProfile, siteData: Bool, cache: Bool, since: Date?) async {
        var types: Set<String> = []
        if siteData { types.formUnion(Self.siteDataTypes) }
        if cache { types.formUnion(Self.cacheDataTypes) }
        guard !types.isEmpty else { return }
        let store = dataStore(for: profile)
        // (M12e) Never a date in the future: WebKit aborts the process for one on a persistent data store
        // (lesson #157). "Since a moment from now" clears nothing, like "since now".
        await store.removeData(ofTypes: types, modifiedSince: min(since ?? .distantPast, Date()))
        // Site icons are cached files too; with no range they all go (the per-origin cache has no dates).
        if cache, since == nil { favicons.removeAll(for: profile.id) }
    }

    @discardableResult
    func forgetWebsiteData(for profile: TabProfile, site: String) async -> [String] {
        let site = site.lowercased()
        guard !site.isEmpty else { return [] }
        let store = dataStore(for: profile)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        let matching = records.filter { SiteIdentity.host($0.displayName, isWithin: site) }
        guard !matching.isEmpty else { return [] }
        await store.removeData(ofTypes: types, for: matching)
        return matching.map(\.displayName)
    }

    func withdraw(_ permission: SitePermission, origin: String, profileID: UUID) {
        for tab in openTabs where tab.profile.id == profileID { tab.withdraw(permission, origin: origin) }
    }

    func pageUses(_ permission: SitePermission, origin: String, profileID: UUID) -> Bool {
        openTabs.contains { $0.profile.id == profileID && $0.isLoaded && $0.grantedOrigins[permission]?.contains(origin) == true }
    }

    func websiteDataSites(for profile: TabProfile) async -> [String] {
        if dataStores[profile.id] == nil {
            guard let identifier = Self.persistentStoreID(of: profile) else { return [] }
            Self.ensureWebKitInitialized()
            guard await WKWebsiteDataStore.allDataStoreIdentifiers.contains(identifier) else { return [] }
        }
        return await dataStore(for: profile).dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).map(\.displayName)
    }

    // MARK: Configuration

    /// "Version/<macOS major.minor> Safari/605.1.15" — appended by WebKit to its standard
    /// "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)" prefix,
    /// which makes the full string identical in shape to Safari's (sites sniff for "Version/… Safari/").
    static var safariApplicationName: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(version.majorVersion).\(version.minorVersion) Safari/605.1.15"
    }

    func makeConfiguration(for tab: WebKitTab, initialURL: URL? = nil) -> WKWebViewConfiguration {
        let targetURL = initialURL ?? tab.state.url
        let profile = tab.profile
        let isExtensionConfig: Bool
        let configuration: WKWebViewConfiguration
        if let targetURL, targetURL.scheme?.lowercased() == "webkit-extension",
           let extConfig = contentConfigurator?.extensionWebViewConfiguration(for: targetURL, profile: profile) {
            configuration = extConfig
            isExtensionConfig = true
        } else {
            configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = dataStore(for: profile)
            // (M17) The first web view after a prewarm (launch, Command Bar) takes the pool that holds the process.
            if let pool = Self.takePrewarmedPool() { configuration.processPool = pool }
            isExtensionConfig = false
        }
        configuration.applicationNameForUserAgent = Self.safariApplicationName
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        // (2026-12-10 round 2) Page web views let WebKit ask for every window a script opens: `createWebViewWith` decides
        // (a gesture opens it, else the site's pop-up answer; `PopupBlocker`), so a blocked one can be shown and a
        // site can be allowed. Extension pages keep WebKit's own gesture rule.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = !isExtensionConfig
        if !isExtensionConfig { PopupSiteSettings.prepare() }
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        AerePageScript.install(in: configuration.userContentController, router: scriptRouter)
        if !isExtensionConfig, let notifications {
            // (M12e) The page-world shim: incognito reads "denied" from the start; other tabs get their bake per page.
            tab.notificationBake = tab.profile.isIncognito ? notifications.bake(for: tab, url: nil) : nil
            NotificationPageScript.installHandler(in: configuration.userContentController, router: notificationRouter)
            NotificationPageScript.addScript(in: configuration.userContentController, bake: tab.notificationBake)
        }
        if !isExtensionConfig {
            ForceDark.addScript(in: configuration.userContentController, for: tab, url: targetURL)
            AutoplayApplier.configureFallback(configuration)
        }
        Self.enablePictureInPicture(configuration.preferences)
        Self.enableHiddenPageTimerBackoff(configuration.preferences)
        let matchesRefreshRate = matchesDisplayRefreshRate()
        appliedMatchesDisplayRefreshRate = matchesRefreshRate
        Self.setMatchesDisplayRefreshRate(matchesRefreshRate, in: configuration.preferences)
        if !isExtensionConfig {
            contentConfigurator?.configure(configuration, for: tab)
        } else {
            contentConfigurator?.installExtensionScriptHandlers(in: configuration.userContentController, for: tab)
        }
        return configuration
    }

    /// Aere's user scripts for `tab` after `removeAllUserScripts()`: the "aere" world script and (M12e) the page-world
    /// `Notification` shim with the tab's bake (Boosts and blocking/extension scripts are added by WebContentServices).
    func addPageScripts(to controller: WKUserContentController, for tab: WebKitTab) {
        AerePageScript.addScripts(in: controller)
        if notifications != nil { NotificationPageScript.addScript(in: controller, bake: tab.notificationBake) }
        ForceDark.addScript(in: controller, for: tab)
    }

    /// Rebuilds `tab`'s user scripts (with its Boosts when content services run).
    func rebuildUserScripts(of tab: WebKitTab, controller: WKUserContentController) {
        if let contentConfigurator {
            contentConfigurator.rebuildUserScripts(of: tab)
        } else {
            controller.removeAllUserScripts()
            addPageScripts(to: controller, for: tab)
        }
    }

    /// Picture in Picture for `<video>` (requestPictureInPicture). On macOS the setting that allows it is only
    /// reachable through WKPreferences' private `_allowsPictureInPictureMediaPlayback` (public only on iOS as
    /// WKWebViewConfiguration.allowsPictureInPictureMediaPlayback); without it every request fails with
    /// NotSupportedError. KVC reaches the `_set…:` setter; skipped if a future WebKit drops it (lesson #41).
    static func enablePictureInPicture(_ preferences: WKPreferences) {
        guard preferences.responds(to: NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")) else { return }
        preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
    }

    /// (M17) Background tabs' timers back off the longer they stay hidden, as in Safari. A tab that isn't in a window
    /// is a hidden page to WebKit, whose DOM timers are then aligned to one second; with WKPreferences' private
    /// `_hiddenPageDOMTimerThrottlingAutoIncreases` (off by default in WKWebView, on in Safari) that alignment keeps
    /// growing while the page stays hidden, so a background dashboard ticking every 250 ms stops waking its process
    /// every second. Pages playing audio are never throttled; a page shown again runs its timers normally at once.
    /// Skipped if a future WebKit drops the setter (like `enablePictureInPicture`).
    static func enableHiddenPageTimerBackoff(_ preferences: WKPreferences) {
        guard preferences.responds(to: NSSelectorFromString("_setHiddenPageDOMTimerThrottlingAutoIncreases:")) else { return }
        preferences.setValue(true, forKey: "hiddenPageDOMTimerThrottlingAutoIncreases")
    }

    /// (M17 pass 2) Whether pages render at the display's full refresh rate (Settings ▸ "Match the display's refresh
    /// rate"); read for every new web view. The app reads `AereSettings`; the default is on.
    var matchesDisplayRefreshRate: () -> Bool = { true }
    /// The value last given to a web view (nil before the first).
    private var appliedMatchesDisplayRefreshRate: Bool?

    /// (M17 pass 2) Applies `matchesDisplayRefreshRate()` to every open tab's web view. WebKit reads it when a page's
    /// display link is set up, i.e. when its web view is next put in a window: an open background tab renders at the
    /// new rate when it is shown, new web views at once; the page on screen keeps its rate until it is hidden and
    /// shown again (a reload alone doesn't change it; measured, docs/features/m17-performance.md).
    func refreshRatePreferenceDidChange() {
        let on = matchesDisplayRefreshRate()
        // Any settings change lands here; only a change of this one touches the web views.
        guard on != appliedMatchesDisplayRefreshRate else { return }
        appliedMatchesDisplayRefreshRate = on
        for tab in openTabs {
            if let preferences = tab.webPreferences { Self.setMatchesDisplayRefreshRate(on, in: preferences) }
        }
    }

    /// WebKit's internal feature "Prefer Page Rendering Updates near 60fps" (on by default in WKWebView and in
    /// Safari): page rendering updates — requestAnimationFrame, CSS and Web Animations, painting — run at the
    /// display's rate divided down to about 60 Hz, so a 120 Hz ProMotion display gets 60 fps pages. Off, they follow
    /// the display of the window (120 Hz on ProMotion, 60 Hz on a 60 Hz display; WebKit picks the window's display).
    nonisolated static let near60FPSFeatureKey = "PreferPageRenderingUpdatesNear60FPSEnabled"

    /// The `_WKFeature` with `key` from WKPreferences' private `_features` list (nil if this WebKit has none).
    static func webKitFeature(_ key: String) -> NSObject? {
        let selector = NSSelectorFromString("_features")
        let cls: AnyObject = WKPreferences.self
        guard cls.responds(to: selector), let features = cls.perform(selector)?.takeUnretainedValue() as? [NSObject]
        else { return nil }
        return features.first { ($0.value(forKey: "key") as? String) == key }
    }

    private static let near60FPSFeature: NSObject? = webKitFeature(near60FPSFeatureKey)

    /// (M17 pass 2) Pages render at the display's full refresh rate (on) or near 60 fps (off, WebKit's default), through
    /// WKPreferences' private `_setEnabled:forFeature:` on the feature above. A no-op if this WebKit lacks either.
    static func setMatchesDisplayRefreshRate(_ on: Bool, in preferences: WKPreferences) {
        let selector = NSSelectorFromString("_setEnabled:forFeature:")
        guard let feature = near60FPSFeature, preferences.responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let setter = unsafeBitCast(preferences.method(for: selector), to: Setter.self)
        setter(preferences, selector, !on, feature)
    }

    /// Whether `preferences` render near 60 fps (WebKit's default) — nil if this WebKit can't say. Tests read it.
    static func prefersNear60FPS(_ preferences: WKPreferences) -> Bool? {
        let selector = NSSelectorFromString("_isEnabledForFeature:")
        guard let feature = near60FPSFeature, preferences.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        let getter = unsafeBitCast(preferences.method(for: selector), to: Getter.self)
        return getter(preferences, selector, feature)
    }

    /// (M17) The process pool holding the web process `prewarmWebProcess()` started, until the first web view takes it.
    /// A fresh WKWebViewConfiguration carries its own WKProcessPool object, and a process prewarmed through one pool
    /// object is not handed to a web view built on another (`_hasPrewarmedWebProcess` reads false there). Only that
    /// first web view shares it: every pool-wide sharing (one pool for all tabs) changed process reuse after crashes
    /// and relaunches under the test suite (lesson #263), so later tabs keep their own pools as before.
    private static var prewarmedPool: WKProcessPool?

    /// (M17) Starts a web content process while the app is still launching (the store opens and the first window is
    /// built meanwhile), so the first page doesn't wait for a process launch. WKProcessPool's private
    /// `_warmInitialProcess` makes the process WebKit hands to the next new web view of that pool; skipped if a future
    /// WebKit drops it. Only for real launches, never under the test host (`applicationWillFinishLaunching` checks).
    static func prewarmWebProcess() {
        let pool = WKProcessPool()
        let selector = NSSelectorFromString("_warmInitialProcess")
        guard pool.responds(to: selector) else { return }
        pool.perform(selector)
        prewarmedPool = pool
    }

    /// (Speed round 2, 2026-12-23) Longest a process started for the Command Bar waits for its page.
    static let newTabProcessLifetime: TimeInterval = 30
    /// Lets go of a process no page took. Only one started for the Command Bar: the launch's waits as before.
    private static var unusedProcess: DispatchWorkItem?

    /// The Command Bar opened for a new tab: the page's web process starts while the address is typed, so Return doesn't
    /// wait for it. Taken by the next web view like the launch's (`prewarmedPool`), else dropped after a while.
    static func prewarmForNewTab() {
        guard !AereLaunchOptions.current.isUITesting,
              AereAppController.shared.memoryPressure.level == .normal else { return }
        if prewarmedPool == nil {
            prewarmWebProcess()
        } else if unusedProcess == nil {
            return
        }
        unusedProcess?.cancel()
        let drop = DispatchWorkItem {
            MainActor.assumeIsolated {
                unusedProcess = nil
                prewarmedPool = nil
            }
        }
        unusedProcess = drop
        DispatchQueue.main.asyncAfter(deadline: .now() + newTabProcessLifetime, execute: drop)
    }

    private static func takePrewarmedPool() -> WKProcessPool? {
        unusedProcess?.cancel()
        unusedProcess = nil
        defer { prewarmedPool = nil }
        return prewarmedPool
    }

    // MARK: Tabs

    func makeTab(id: UUID, profile: TabProfile, spaceID: UUID?, url: URL?, title: String, interactionState: Data?,
                 load: Bool) -> BrowserTabHandle {
        // (Agent experience PR C) An `aere://` address is Aere's own: an artifact's tab, with no WebKit page behind it.
        if let url, ArtifactAddress.isAere(url) {
            let tab = ArtifactTab(id: id, engine: self, profile: profile, spaceID: spaceID, url: url, title: title)
            if load { tab.wake() }
            return tab
        }
        let tab = WebKitTab(id: id, engine: self, profile: profile, url: url, title: title,
                            interactionState: interactionState)
        tab.spaceID = spaceID
        register(tab)
        if load {
            if interactionState != nil {
                tab.wake()
            } else if let url {
                tab.load(url)
            }
        }
        return tab
    }

    /// A tab for WebKit's `createWebViewWith:` — must use the configuration WebKit passes (it carries the
    /// opener relationship and process) and must not be loaded by us; WebKit loads it.
    func makeRelatedTab(configuration: WKWebViewConfiguration, opener: WebKitTab) -> WebKitTab {
        let tab = WebKitTab(id: UUID(), engine: self, profile: opener.profile, spaceID: opener.spaceID,
                            relatedConfiguration: configuration)
        tab.openerID = opener.id
        // (M12e QA, #161) Same configuration, same user content controller: the same baked shim.
        tab.notificationBake = opener.notificationBake
        register(tab)
        return tab
    }

    // MARK: Hand-offs

    /// Opens a non-web URL in the app registered for its scheme. Returns false if nothing handles it.
    /// (EN-1) The name of the app that would open `url` ("Mail", "FaceTime"), nil when none would.
    func externalAppName(for url: URL) -> String? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        let bundle = Bundle(url: app)
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? app.deletingPathExtension().lastPathComponent
    }

    func openExternally(_ url: URL) -> Bool {
        guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return false }
        if isTesting {
            externallyOpenedURLs.append(url)
        } else {
            NSWorkspace.shared.open(url)
        }
        return true
    }

    func presentOpenPanel(_ parameters: WKOpenPanelParameters, for window: NSWindow?,
                          completion: @escaping @MainActor ([URL]?) -> Void) {
        if let openPanelResponder { return completion(openPanelResponder(parameters)) }
        guard !isTesting, let window else { return completion(nil) }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.beginSheetModal(for: window) { response in
            completion(response == .OK ? panel.urls : nil)
        }
    }
}

/// (M6) Adds per-tab content to a web view's configuration before the web view exists: content-blocking
/// rule lists, Boost user scripts and the profile's web extension controller. Implemented by
/// WebContentServices.
@MainActor
protocol WebContentConfigurator: AnyObject {
    func configure(_ configuration: WKWebViewConfiguration, for tab: WebKitTab)
    /// The tab moved to another Space (content blocking can be off per Space).
    func tabDidChangeSpace(_ tab: WebKitTab)
    /// Rebuilds the tab's user scripts: Aere's page scripts (`WebKitTabEngine.addPageScripts`), then its Boosts.
    func rebuildUserScripts(of tab: WebKitTab)
    /// Returns a cleaned URL when navigation query-param stripping (`$removeparam`) applies, or nil if unchanged.
    func cleanedNavigationURL(for url: URL, in tab: WebKitTab) -> URL?
    /// Notified before a main-frame navigation commits so per-site blocking rules and scriptlets can update immediately.
    func tab(_ tab: WebKitTab, willNavigateTo url: URL)
    /// A content rule list blocked a load of `url` on the page `tab` shows (private WebKit callback; counted, never persisted).
    func tab(_ tab: WebKitTab, contentRuleListBlocked url: URL)
    /// The main frame committed a new page (WebKit's `didCommit`; not called for same-document navigation or a navigation that never commits).
    func tabDidCommitMainFrame(_ tab: WebKitTab)
    /// Returns the matching `WKWebExtensionContext.webViewConfiguration` when navigating to `webkit-extension://`.
    func extensionWebViewConfiguration(for url: URL, profile: TabProfile) -> WKWebViewConfiguration?
    /// Whether a web page may open this extension page in a tab (its `web_accessible_resources`).
    func extensionPageIsWebAccessible(_ url: URL, fromPage pageURL: URL?, profile: TabProfile) -> Bool
    /// Returns context-menu items provided by active web extensions for `tab`.
    func extensionMenuItems(for tab: WebKitTab) -> [NSMenuItem]
    /// Installs extension-owned script message handlers (e.g. store one-click installer) on `controller`.
    func installExtensionScriptHandlers(in controller: WKUserContentController, for tab: WebKitTab)
}

// MARK: - Test data-store ledger (#107, #180)

/// Every persistent `WKWebsiteDataStore` a test session opens, one line per store: `<UUID> <pid>`.
///
/// - One ledger per bundle id (`/tmp/aere-test-datastores-<bundle id>.txt`), because WebKit keeps the stores in
///   `~/Library/WebKit/<bundle id>/WebsiteDataStore/`: a parallel slot (`com.sanskarthapa.Aere-Browser.dev.slot2`)
///   has its own folder and its own ledger, and never sweeps another slot's stores.
/// - The pid says which test host opened a store. A sweep skips stores whose host is still running, so two hosts
///   with the same bundle id (XCTest's parallel workers, or two runs started in the same slot by mistake) never
///   remove each other's live stores.
/// - Every read-modify-write holds an exclusive `flock` on the file.
nonisolated enum TestDataStoreLedger {
    struct Entry: Hashable, Sendable {
        let id: UUID
        /// The test host that opened it; nil for a line written before pids were recorded.
        let pid: pid_t?
    }

    static var url: URL {
        URL(fileURLWithPath: "/tmp/aere-test-datastores-\(AereBuildIdentity.current.bundleIdentifier).txt")
    }

    /// Where WebKit keeps identifier-based data stores for this app (lesson #26): per bundle id.
    static var dataStoreDirectory: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        return library.appendingPathComponent("WebKit/\(AereBuildIdentity.current.bundleIdentifier)/WebsiteDataStore",
                                              isDirectory: true)
    }

    static func isOnDisk(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: dataStoreDirectory.appendingPathComponent(id.uuidString).path)
    }

    /// True while `pid` is a running process (signal 0 only checks; EPERM still means it exists).
    static func isRunning(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func record(_ id: UUID) {
        withLockedFile { fd in
            let line = "\(id.uuidString) \(getpid())\n"
            _ = lseek(fd, 0, SEEK_END)
            _ = line.withCString { write(fd, $0, strlen($0)) }
        }
    }

    static func entries() -> [Entry] {
        withLockedFile { fd in parse(readAll(fd)) } ?? []
    }

    /// Stores to sweep: listed, still on disk, not in `live` (this process's own), and whose test host is gone.
    static func staleIDs(excluding live: Set<UUID>) -> Set<UUID> {
        let me = getpid()
        let all = entries()
        // A store can have several lines: one session opened by two processes (the force-quit test). One running is enough.
        let inUse = Set(all.filter { entry in entry.pid.map { $0 != me && isRunning($0) } == true }.map(\.id))
        return Set(all.filter { entry in
            guard !live.contains(entry.id), !inUse.contains(entry.id), isOnDisk(entry.id) else { return false }
            guard let pid = entry.pid else { return true }
            return pid != me && !isRunning(pid)
        }.map(\.id))
    }

    /// Drops lines whose store is gone from disk, unless another running host owns them (it may not have
    /// written the store yet). Called between test classes, when this process has no live test stores.
    static func compact() {
        withLockedFile { fd in
            let me = getpid()
            let kept = parse(readAll(fd)).filter { entry in
                isOnDisk(entry.id) || entry.pid.map { $0 != me && isRunning($0) } == true
            }
            var seen = Set<Entry>()
            let text = kept.filter { seen.insert($0).inserted }
                .map { "\($0.id.uuidString)\($0.pid.map { " \($0)" } ?? "")\n" }.joined()
            _ = ftruncate(fd, 0)
            _ = lseek(fd, 0, SEEK_SET)
            _ = text.withCString { write(fd, $0, strlen($0)) }
        }
    }

    static func parse(_ text: String) -> [Entry] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: " ")
            guard let first = parts.first, let id = UUID(uuidString: String(first)) else { return nil }
            return Entry(id: id, pid: parts.count > 1 ? pid_t(String(parts[1])) : nil)
        }
    }

    private static func readAll(_ fd: Int32) -> String {
        _ = lseek(fd, 0, SEEK_SET)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private static func withLockedFile<T>(_ body: (Int32) -> T) -> T? {
        let fd = open(url.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return nil }
        defer { _ = flock(fd, LOCK_UN) }
        return body(fd)
    }
}
