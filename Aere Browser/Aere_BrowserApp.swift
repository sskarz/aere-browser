//
//  Aere_BrowserApp.swift
//  Aere Browser
//
//  Created by Sanskar Thapa on 12/2/26.
//

import AereAgentKit
import AppKit
import Foundation
import Observation
import os
import SwiftUI
import WebKit

struct AereLaunchOptions: Sendable {
    static var current: AereLaunchOptions = {
        let arguments = ProcessInfo.processInfo.arguments, identity = AereBuildIdentity.current
        var options = AereLaunchOptions.parse(arguments: arguments, environment: ProcessInfo.processInfo.environment,
                                              createDirectories: !AereBuildIdentity.isXCTestHostProcess)
        // (Beta 54) The first thing a real launch does with the disk: nothing has opened the database or a page yet. A Dev build does it
        // only when asked: the play-test tools clear its folders, and macOS would ask whoever sits at the Mac about each of them.
        // (`--version` is the release script's question, on a Mac whose own Aere has its data here.)
        if !options.isUITesting, arguments.dropFirst() != ["--version"], !identity.isDev || arguments.contains("--protected-storage") {
            let another = NSRunningApplication.runningApplications(withBundleIdentifier: identity.bundleIdentifier)
                .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
            // Opened from its disk image it offers to be installed; until then the installed one, maybe an older one, stays in use.
            var isOnDiskImage = false
            if case .diskImage = InstallLocation.current { isOnDiskImage = true }
            // Nor does anything move under another Aere that has the data open.
            options.protectedStorage = .ofThisApp(storageRoot: options.isolatedStorageRoot, bundleIdentifier: identity.bundleIdentifier)
            if let storage = options.protectedStorage { options.protectedRoot = another || isOnDiskImage ? storage.rootAsItIs : storage.settle() }
        }
        return options
    }()

    let isXCTestHost: Bool
    let isUITesting: Bool
    let isNonIntrusiveTesting: Bool
    let reduceMotion: Bool
    let storageID: String
    let explicitStorageID: Bool
    let isolatedStorageRoot: URL
    /// Where what only Aere may read is (`ProtectedStorage`): the database, backups, tab titles, site icons, downloads. The same
    /// folder as `isolatedStorageRoot` under tests, in a Dev build and in one without an app group.
    var protectedRoot: URL
    /// Nil where that is.
    var protectedStorage: ProtectedStorage?
    let downloadsDirectory: URL
    let seedFixture: String
    let interfaceStyle: String?
    let fixtureBaseURL: URL?
    let fixtureSecondaryURL: URL?
    let extensionFixtureDir: URL?
    /// Search URL with `%s` for the query (`AERE_SEARCH_URL_TEMPLATE`; tests point it at the fixture server).
    let searchURLTemplate: String?
    /// Idle time before a background tab's web view is freed (`--hibernation-threshold-seconds=N`).
    let hibernationThreshold: TimeInterval
    /// (Many-tab idle) The background-tab budget and the glance rule: `--background-tab-budget=N`,
    /// `--glance-hibernate-seconds=N`, `--glance-visible-seconds=N`, `--background-tab-delay-seconds=N`. On in the real app,
    /// off under the XCTest host unless a flag is passed. The flags count in the Dev build only.
    let backgroundTabs: BackgroundTabBudget.Configuration
    /// (Dog-ear) `--hibernation-threshold-seconds` was passed: it wins over Settings ▸ Tabs & Spaces ▸ "Put unused tabs to sleep".
    let hasHibernationFlag: Bool
    /// (Dog-ear) Which background-tab flags were passed: each wins over the Settings choice for its own rule.
    let backgroundTabFlags: BackgroundTabBudget.Configuration.Flags
    /// Idle time before a Today tab or Easel is archived (`--archive-threshold-seconds=N`).
    let archiveThreshold: TimeInterval
    /// How long archived tabs and Easels stay restorable (`--archive-retention-seconds=N`, default 30 days).
    let archiveRetention: TimeInterval
    /// (M14) `--live-folder-refresh-seconds=N`: between two automatic Live Folder refreshes (default 30 minutes).
    let liveFolderRefreshInterval: TimeInterval
    /// (M14) `--live-folder-timeout-seconds=N`: how long a feed fetch may take (default 20 seconds).
    let liveFolderFetchTimeout: TimeInterval
    /// (M16d) `--history-dwell-seconds=N`: how long the user must stay on a page before its text may be indexed (default 20).
    let historyDwellSeconds: TimeInterval
    /// (M8) `--show-onboarding` forces the onboarding window; `--skip-onboarding` suppresses it. Under the test
    /// host onboarding only appears with `--show-onboarding`, or with `--onboarding-if-needed` (which applies
    /// the real first-launch rule).
    let showOnboarding: Bool
    let skipOnboarding: Bool
    /// (M17) `--external-links-as-tabs`: links from other apps open as tabs in the front window instead of going
    /// through Air Traffic Control (the benchmark opens its page set this way, as `open -a` does in Safari / Chrome).
    let externalLinksAsTabs: Bool
    let onboardingIfNeeded: Bool
    /// (M8) `--onboarding-scene=<id>` starts onboarding at that scene (`welcome`, `spaces`, … `import`, `done`).
    let onboardingStartScene: String?
    /// (M8) `--onboarding-manual-clock`: onboarding's clock only moves when a test advances it.
    let onboardingManualClock: Bool
    /// (M8) `--import-home=<path>`: where the importer looks for other browsers' data instead of the home folder.
    let importHome: URL?
    /// (Importers) `--import-installed-apps=<bundle id>,<bundle id>`: with `--import-home`, these bundle ids count
    /// as installed apps (`<import home>/Applications/<id>.app`); every other browser is "not installed".
    let importInstalledApps: Set<String>
    /// (M9) `--blocklist-urls=<url>,<url>`: the filter lists to use instead of EasyList and EasyPrivacy (tests
    /// point them at the fixture server; under the XCTest host nothing else is ever fetched).
    let blocklistURLs: [URL]?
    /// (M9) `--blocklist-update-interval-seconds=N`: how old a filter list gets before it's fetched again (a week).
    let blocklistUpdateInterval: TimeInterval
    /// (M12d) `--translation-target=<language>`: the preferred language translation compares pages with (instead
    /// of the system's first preferred language). Under the test host without it: English.
    let translationPreferredLanguage: String?
    /// (M16a) The real on-device model is used only outside tests, or under the XCTest host when `AERE_REAL_AI=1` is in
    /// the environment AND `--ai-engine=apple` is passed (the opt-in `RealAIE2ETests`). Otherwise `FakeAIEngine`.
    let aiUsesRealEngine: Bool
    /// (M16a) The simulated power state under tests: `--ai-battery-percent=N`, `--ai-on-battery`, `--ai-low-power`,
    /// `--ai-thermal=nominal|fair|serious|critical`.
    let aiPower: AIPowerSnapshot
    /// (2026-12-17) Play-tests only (`--ui-testing`): `--ai-model-ready-after=N` starts the fake model as "still
    /// downloading" and makes it ready N seconds later, as macOS does after an update re-downloads Apple Intelligence.
    let aiModelReadyAfter: TimeInterval?

    static let defaultHibernationThreshold: TimeInterval = 30 * 60
    static let defaultArchiveThreshold: TimeInterval = 12 * 60 * 60

    /// The SQLite database: in the app group container (Release, `ProtectedStorage`), in `~/Library/Application Support/Aere Browser
    /// Dev/` (Dev, see `AereBuildIdentity.storageFolderName`), or inside `/tmp/aere-uitest-<id>/` under `--ui-testing`.
    var databaseURL: URL { protectedRoot.appendingPathComponent(AereStore.fileName, isDirectory: false) }

    /// (M18) This launch's (or test session's) agent socket path (`AereBuildIdentity.agentSocketPath(storageRoot:)`).
    var agentSocketPath: String { AereBuildIdentity.current.agentSocketPath(storageRoot: isolatedStorageRoot) }

    var userDefaultsSuiteName: String? {
        isUITesting ? "\(AereBuildIdentity.current.testNamePrefix).uitest.\(storageID)" : nil
    }

    var isolatedUserDefaults: UserDefaults {
        userDefaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    private static func testStorageRoot(_ storageID: String) -> URL {
        URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent("aere-uitest-\(storageID)", isDirectory: true)
    }

    /// (SEC-S1) Makes `/tmp/aere-uitest-<id>` with mode 0700 and says whether it can be used: a real folder (not a
    /// link) owned by this user. A folder of ours that others can reach loses its group and other bits; the owner's
    /// own bits stay, so a folder made read-only stays read-only.
    static func claimTestStorageRoot(_ url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return false }
        if info.st_mode & 0o077 != 0 { return chmod(url.path, info.st_mode & 0o700) == 0 }
        return true
    }

    static func isValidStorageID(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, !candidate.contains(".."), !candidate.contains("/"), !candidate.contains("\\") else {
            return false
        }
        if UUID(uuidString: candidate) != nil { return true }
        return candidate.allSatisfy { char in
            char.isASCII && (char.isLetter || char.isNumber || char == "-" || char == "_")
        }
    }

    static func parse(arguments: [String], environment: [String: String], createDirectories: Bool = true,
                      identity: AereBuildIdentity = .current) -> AereLaunchOptions {
        // Switches that point the app's data or traffic somewhere else (downloads folder, search engine, filter lists,
        // import source) exist for tests and benchmarks. The shipped Release app ignores them, so another program
        // that launches it (`open --args`, `launchctl setenv`) can't redirect a real session (supply-chain audit SC-5).
        // (SEC-S1) The same goes for test mode itself: `--ui-testing`, the XCTest host variable and the storage id
        // only count in the Dev build, so a Release launch never loses updates, the Keychain or its data folder.
        let allowsTestHooks = identity.isDev
        let isXCTestHost = allowsTestHooks && (environment["XCTestConfigurationFilePath"]
            ?? ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"]) != nil
        let isUITesting = allowsTestHooks && (arguments.contains("--ui-testing") || isXCTestHost)
        let explicitID = allowsTestHooks
            ? value(forPrefix: "--ui-testing-storage-id=", in: arguments).flatMap { isValidStorageID($0) ? $0 : nil }
            : nil
        var storageID = explicitID ?? UUID().uuidString

        var isolatedStorageRoot: URL
        if isUITesting {
            isolatedStorageRoot = testStorageRoot(storageID)
            // (SEC-S1) Created 0700 and used only if this user owns it: another account may have made it first.
            if createDirectories, !claimTestStorageRoot(isolatedStorageRoot) {
                storageID = UUID().uuidString
                isolatedStorageRoot = testStorageRoot(storageID)
                _ = claimTestStorageRoot(isolatedStorageRoot)
            }
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            // (#179) Per build identity: Release keeps "Aere Browser", Dev gets "Aere Browser Dev" (never shared).
            isolatedStorageRoot = appSupport.appendingPathComponent(AereBuildIdentity.current.storageFolderName,
                                                                    isDirectory: true)
        }
        if createDirectories {
            try? FileManager.default.createDirectory(at: isolatedStorageRoot, withIntermediateDirectories: true)
        }

        let downloadsDirectory: URL
        if allowsTestHooks, let customDownloads = value(forPrefix: "--ui-testing-downloads-dir=", in: arguments),
           !customDownloads.isEmpty {
            downloadsDirectory = URL(fileURLWithPath: customDownloads, isDirectory: true)
        } else if isUITesting {
            downloadsDirectory = isolatedStorageRoot.appendingPathComponent("Downloads", isDirectory: true)
        } else {
            downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? isolatedStorageRoot.appendingPathComponent("Downloads", isDirectory: true)
        }
        if createDirectories {
            try? FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        }

        func seconds(_ prefix: String, default fallback: TimeInterval) -> TimeInterval {
            guard allowsTestHooks, let raw = value(forPrefix: prefix, in: arguments), let value = TimeInterval(raw), value > 0,
                  value.isFinite else { return fallback }
            return value
        }
        let blocklistURLs = value(forPrefix: "--blocklist-urls=", in: arguments).flatMap { allowsTestHooks ? $0 : nil }.map { raw in
            raw.split(separator: ",").compactMap { URL(string: String($0)) }.filter {
                ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil
            }
        }
        let importHome = value(forPrefix: "--import-home=", in: arguments).flatMap { allowsTestHooks ? $0 : nil }.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        }

        return AereLaunchOptions(
            isXCTestHost: isXCTestHost,
            isUITesting: isUITesting,
            isNonIntrusiveTesting: (allowsTestHooks && arguments.contains("--non-intrusive-testing")) || isUITesting,
            reduceMotion: arguments.contains("--reduce-motion"),
            storageID: storageID,
            explicitStorageID: explicitID != nil && explicitID == storageID,
            isolatedStorageRoot: isolatedStorageRoot,
            protectedRoot: isolatedStorageRoot,
            downloadsDirectory: downloadsDirectory,
            seedFixture: value(forPrefix: "--seed-fixture=", in: arguments).flatMap { allowsTestHooks ? $0 : nil } ?? "empty",
            interfaceStyle: value(forFlag: "-AppleInterfaceStyle", in: arguments),
            fixtureBaseURL: environment["AERE_FIXTURE_BASE_URL"].flatMap { allowsTestHooks ? URL(string: $0) : nil },
            fixtureSecondaryURL: environment["AERE_FIXTURE_SECONDARY_URL"].flatMap { allowsTestHooks ? URL(string: $0) : nil },
            extensionFixtureDir: environment["AERE_EXTENSION_FIXTURE_DIR"].flatMap {
                allowsTestHooks ? URL(fileURLWithPath: $0, isDirectory: true) : nil
            },
            searchURLTemplate: environment["AERE_SEARCH_URL_TEMPLATE"].flatMap { allowsTestHooks && $0.contains("%s") ? $0 : nil },
            hibernationThreshold: seconds("--hibernation-threshold-seconds=", default: defaultHibernationThreshold),
            // (Cleanup review) The budget / glance flags are test hooks like `--hibernation-threshold-seconds`: the
            // shipped app ignores them (Dev builds only).
            backgroundTabs: BackgroundTabBudget.Configuration.parse(arguments: allowsTestHooks ? arguments : [],
                                                                    underTests: isUITesting),
            hasHibernationFlag: seconds("--hibernation-threshold-seconds=", default: -1) > 0,
            backgroundTabFlags: BackgroundTabBudget.Configuration.flags(in: allowsTestHooks ? arguments : []),
            archiveThreshold: seconds("--archive-threshold-seconds=", default: defaultArchiveThreshold),
            archiveRetention: seconds("--archive-retention-seconds=", default: ArchivePolicy.retention),
            liveFolderRefreshInterval: seconds("--live-folder-refresh-seconds=", default: LiveFolderPolicy.refreshInterval),
            liveFolderFetchTimeout: seconds("--live-folder-timeout-seconds=", default: LiveFeedLimits.defaultTimeout),
            historyDwellSeconds: seconds("--history-dwell-seconds=", default: HistoryVectorIndex.defaultDwell),
            showOnboarding: arguments.contains("--show-onboarding"),
            skipOnboarding: arguments.contains("--skip-onboarding"),
            externalLinksAsTabs: arguments.contains("--external-links-as-tabs"),
            onboardingIfNeeded: arguments.contains("--onboarding-if-needed"),
            onboardingStartScene: value(forPrefix: "--onboarding-scene=", in: arguments),
            onboardingManualClock: arguments.contains("--onboarding-manual-clock"),
            importHome: importHome,
            importInstalledApps: Set((value(forPrefix: "--import-installed-apps=", in: arguments) ?? "")
                .split(separator: ",").map(String.init)),
            blocklistURLs: blocklistURLs,
            blocklistUpdateInterval: seconds("--blocklist-update-interval-seconds=",
                                             default: FilterListManager.defaultUpdateInterval),
            translationPreferredLanguage: TranslationLanguage.normalized(value(forPrefix: "--translation-target=", in: arguments))
                ?? (isUITesting ? "en" : nil),
            aiUsesRealEngine: !isUITesting
                || ((environment["AERE_REAL_AI"] ?? ProcessInfo.processInfo.environment["AERE_REAL_AI"]) == "1"
                    && arguments.contains("--ai-engine=apple")),
            aiPower: SimulatedAIPowerSource.snapshot(arguments: arguments),
            aiModelReadyAfter: isUITesting ? value(forPrefix: "--ai-model-ready-after=", in: arguments).flatMap(TimeInterval.init)
                .flatMap { $0 > 0 && $0.isFinite ? $0 : nil } : nil
        )
    }

    private static func value(forPrefix prefix: String, in arguments: [String]) -> String? {
        for argument in arguments where argument.hasPrefix(prefix) && argument.count > prefix.count {
            return String(argument.dropFirst(prefix.count))
        }
        return nil
    }

    private static func value(forFlag flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }
}

/// App-wide coordinator: launch options, the SQLite store, the Workspace (profiles, Spaces, sidebar), the web
/// engine and the browser windows. Under the XCTest host it also runs simulated launches
/// (`startTestSession`) inside this process.
@MainActor
@Observable
final class AereAppController {
    static let shared = AereAppController()

    private(set) var sessionID = UUID()
    private(set) var launchOptions: AereLaunchOptions
    private(set) var receivedExternalURLs: [URL] = []
    /// (M7) External URLs that were not http/https (or had no host) and were dropped.
    @ObservationIgnored private(set) var refusedExternalURLs: [URL] = []
    private(set) var activeMainWindow: NSWindow?
    private(set) var browserControllers: [BrowserWindowController] = []
    private(set) var engine: WebKitTabEngine
    /// (M9) Now Playing + media keys (a recording sink under the XCTest host).
    @ObservationIgnored private(set) var nowPlaying: NowPlayingController
    /// (M17 pass 2) Unloads background tabs while macOS reports memory pressure (a simulated source under the
    /// XCTest host and `--ui-testing`, driven only by tests).
    @ObservationIgnored private(set) var memoryPressure: MemoryPressureUnloader
    /// (Dog-ear) The "Put unused tabs to sleep" pick last applied (nil: none stored).
    @ObservationIgnored private var appliedTabSleepPace: TabSleepPace?
    /// Sparkle auto-update; inert (no network, timers or alerts) in Dev builds, under tests and without a feed + key.
    let updater: AereUpdater
    @ObservationIgnored private var settingsObserver: NSObjectProtocol?
    /// The persistent workspace; nil until the store has opened (the real app opens it asynchronously).
    @ObservationIgnored private(set) var workspace: Workspace?
    @ObservationIgnored private(set) var store: AereStore?
    /// (M7) What went wrong opening the database this session (shown once, in the first window).
    @ObservationIgnored private(set) var storeIssue: AereStore.OpenIssue?
    @ObservationIgnored private var hasShownStoreIssue = false
    /// (M6) Content blocking, Boosts and web extensions for every web view of this session.
    @ObservationIgnored private(set) var contentServices: WebContentServices?
    /// (M12c) Saved passwords: the login keychain in the app, an in-memory store under tests.
    @ObservationIgnored private(set) var passwords: PasswordManager?
    /// (M12f) Saved addresses (SQLite, per profile).
    @ObservationIgnored private(set) var addresses: AddressManager?
    /// (M16a) On-device AI for every feature: queue, policy, engine (the fake under tests), metrics.
    private(set) var aiService: AIService
    /// Data-store identifiers removed when the last test session tore down (and any errors).
    @ObservationIgnored private(set) var lastTeardownDataStoreRemovals: [(id: UUID, error: Error?)] = []

    /// Open Little Arc windows (M5).
    @ObservationIgnored private(set) var littleArcControllers: [LittleArcWindowController] = []
    /// Override for where a link from another app goes. Nil (the default) = the Workspace's Air Traffic
    /// Control rules (M6), which send unmatched links to Little Arc unless a fallback Space is set.
    @ObservationIgnored var externalURLRouter: ((URL) -> ExternalURLRoute)?
    /// (M15b) Links clicked inside Aere that Air Traffic Control sent to another Space or Little Arc (tests read it).
    @ObservationIgnored private(set) var routedInAppLinks: [URL] = []

    /// (M8) The onboarding window while it is up (first run, or replayed from the Command Bar / Settings).
    @ObservationIgnored private(set) var onboarding: OnboardingWindowController?
    /// (First Ink) The first-launch overlay while it plays.
    @ObservationIgnored private var firstInk: FirstInkController?
    /// The Settings window (AppKit-owned; made on first use).
    @ObservationIgnored private(set) var settingsController: AereSettingsWindowController?
    /// (M8) "Make Aere your default browser" requests this session (recorded, not sent, under tests).
    @ObservationIgnored private(set) var defaultBrowserRequestCount = 0

    @ObservationIgnored private weak var lastActiveBrowser: BrowserWindowController?
    @ObservationIgnored private var pendingURLs: [URL] = []
    @ObservationIgnored private var pendingLittleArcURLs: [URL] = []
    @ObservationIgnored private var isOpeningStore = false
    /// (Install 2026-12-16) The store is opening or open: a link that arrived before launch finished already started it.
    var hasStartedLaunch: Bool { workspace != nil || isOpeningStore }
    @ObservationIgnored private var wantsWindowAfterLaunch = false
    /// (Sign-in Slip) The last session's windows, kept back at a launch macOS made only for an app's sign-in; restored by
    /// the first `openBrowserWindow` (the Dock icon, a link, ⌘N).
    @ObservationIgnored var windowsHeldForSignIn: [WindowRecord]?
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "app")

    private init() {
        WebKitTab.pageMenuDecorator = { tab, menu in
            // The window whose content shows this page (selected tab, Split pane).
            guard let window = tab.webView?.window,
                  let controller = AereAppController.shared.browserControllers.first(where: { $0.window === window })
            else { return }
            controller.decoratePageMenu(menu, for: tab)
        }
        // (2026-12-10 round 2) Listen to Page, Reading List and Highlights: page scripts and page-menu items.
        ReadingFeatures.install()
        // (Ink Nudge) The back / forward swipe's question to every page: did it handle the wheel itself?
        HistorySwipePageFeature.install()
        // YouTube's glow around a video, for much less power.
        VideoGlow.install()
        // (M18) Agents: each area's entry point (nothing runs while Settings ▸ Agents is off).
        AgentsFeature.install()
        let initialOptions = AereLaunchOptions.current
        self.launchOptions = initialOptions
        self.engine = Self.makeEngine(for: initialOptions)
        self.nowPlaying = NowPlayingController(sink: initialOptions.isXCTestHost ? RecordingNowPlayingSink()
                                                                                 : SystemNowPlayingSink())
        let pressureSource: MemoryPressureSource = initialOptions.isUITesting
            ? SimulatedMemoryPressureSource() : SystemMemoryPressureSource()
        self.memoryPressure = MemoryPressureUnloader(source: pressureSource)
        self.updater = AereUpdater(isTesting: initialOptions.isUITesting)
        self.aiService = AIService.make(for: initialOptions)
        connectNowPlaying()
        memoryPressure.workspaces = { [weak self] in self?.openWorkspaces ?? [] }
        memoryPressure.pressureBegan = { [weak self] in
            self?.browserControllers.forEach { $0.rootView.container.dropKeptPage() }
            SleepPictures.shared.dropAll()
        }
        memoryPressure.start()
        BackgroundTabBudget.shared.configuration = initialOptions.backgroundTabs(for: AereSettings.shared.storedTabSleepPace)
        appliedTabSleepPace = AereSettings.shared.storedTabSleepPace
        // (M17 pass 2) Settings changes that open web views follow at once (the refresh rate).
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engine.refreshRatePreferenceDidChange()
                self?.applyTodayArchiveSetting()  // (2026-12-13) Settings ▸ Tabs & Spaces ▸ Archive Today tabs after
                self?.applyTabSleepSetting()  // (Dog-ear) Settings ▸ Tabs & Spaces ▸ Put unused tabs to sleep
            }
        }
    }

    /// (2026-12-13) Gives the workspace the chosen "Archive Today tabs after" (`TodayArchiveSetting.swift`).
    func applyTodayArchiveSetting(to target: Workspace? = nil) {
        guard let workspace = target ?? workspace else { return }
        let settings = AereSettings.shared
        workspace.setArchiveClock(threshold: settings.todayArchiveAfter.threshold(launchDefault: launchOptions.archiveThreshold),
                                  clockStart: settings.todayArchiveClockStart)
    }

    /// (Dog-ear) Applies Settings ▸ Tabs & Spaces ▸ "Put unused tabs to sleep" (`TabSleepSetting.swift`) to the background-tab
    /// rules and to every open workspace's idle sweep. Launch flags win over the choice for the rules they name.
    func applyTabSleepSetting() {
        let pace = AereSettings.shared.storedTabSleepPace
        // Only a new pick changes anything (other settings post the same notice; a test's own configuration stays).
        guard pace != appliedTabSleepPace else { return }
        appliedTabSleepPace = pace
        BackgroundTabBudget.shared.configuration = launchOptions.backgroundTabs(for: pace)
        let threshold = launchOptions.hibernationThreshold(for: pace)
        for workspace in openWorkspaces { workspace.setHibernationThreshold(threshold) }
    }

    /// The persistent workspace and every incognito window's (memory pressure looks at all of them).
    var openWorkspaces: [Workspace] {
        var list: [Workspace] = workspace.map { [$0] } ?? []
        for controller in browserControllers where !list.contains(where: { $0 === controller.workspace }) {
            list.append(controller.workspace)
        }
        return list
    }

    /// Routes every tab's media changes of the current engine to Now Playing.
    private func connectNowPlaying() {
        engine.onMediaChange = { [weak self] tab in self?.nowPlaying.tabMediaDidChange(tab) }
    }

    /// The browser window that menu commands and external URLs go to.
    /// Tests only (the XCTest host): the window to treat as the one in front. Under the non-intrusive test host no
    /// window becomes key or main on request, so a test of "a link arrives while window X is in front" sets this.
    @ObservationIgnored weak var frontBrowserForTests: BrowserWindowController?

    var currentBrowser: BrowserWindowController? {
        let open = openBrowserControllers
        if launchOptions.isXCTestHost, let front = frontBrowserForTests,
           open.contains(where: { $0 === front }) { return front }
        if let key = open.first(where: { $0.window?.isKeyWindow == true }) { return key }
        if let main = open.first(where: { $0.window?.isMainWindow == true }) { return main }
        if let last = lastActiveBrowser, open.contains(where: { $0 === last }) { return last }
        return open.last
    }

    /// (Your Machines, step 3) The windows the person has open: without those put away while their agents work.
    var openBrowserControllers: [BrowserWindowController] { browserControllers.filter { $0.putAway == nil } }

    static func makeEngine(for options: AereLaunchOptions) -> WebKitTabEngine {
        // Each profile gets its own WKWebsiteDataStore (see WebKitTabEngine); tests use throwaway profiles
        // whose stores are removed again in teardownTestSession.
        let engine = WebKitTabEngine(downloadsDirectory: options.downloadsDirectory, isTesting: options.isXCTestHost,
                                     faviconDirectory: options.protectedRoot.appendingPathComponent("Favicons", isDirectory: true))
        // (M12b) Read at each download, so a Settings change applies to the next one.
        engine.downloads.asksWhereToSave = { AereSettings.shared.askWhereToSaveDownloads }
        // (Decisions 2026-12-13) Paused downloads come back after a relaunch (restored once the workspace is open).
        engine.downloads.pausedStoreURL = options.protectedRoot.appendingPathComponent("Paused Downloads.json")
        engine.downloads.finishedStoreURL = options.protectedRoot.appendingPathComponent("Finished Downloads.json")
        // (M17 pass 2) Read for each new web view; open ones follow a change through `settingsObserver`.
        engine.matchesDisplayRefreshRate = { AereSettings.shared.matchDisplayRefreshRate }
        // (M12d) Apple's on-device Translation framework in the app; never under the test host or `--ui-testing`,
        // where a deterministic fake stands in (no model downloads, no system sheets).
        let translator: PageTranslator = options.isUITesting ? FakePageTranslator() : AppleTranslator()
        engine.translation = PageTranslationManager(translator: translator,
                                                    preferredLanguage: options.translationPreferredLanguage
                                                        ?? TranslationLanguage.systemPreferred,
                                                    isTesting: options.isUITesting)
        // (M12e) Website notifications go to Notification Center in the app; under the XCTest host and `--ui-testing`
        // a recording sink stands in and UNUserNotificationCenter is never touched (no prompt, banner or sound).
        let sink: NotificationSink = options.isUITesting ? RecordingNotificationSink() : SystemNotificationSink.shared
        let notifications = NotificationManager(sink: sink)
        notifications.revealTab = { id in AereAppController.shared.revealTab(id) }
        notifications.openURL = { url, profileID in AereAppController.shared.openTab(url, profileID: profileID) }
        engine.notifications = notifications
        return engine
    }

    // MARK: Website notifications (M12e)

    /// A click on a notification: the window showing tab `id` (switching it to the tab's Space) selects it and, in the
    /// app, comes forward. False when no window has that tab in its sidebar (a Peek or Little Arc page).
    func revealTab(_ id: UUID) -> Bool {
        let candidates = (openBrowserControllers + browserControllers.filter { $0.putAway != nil }).filter { $0.workspace.items[id] != nil }
        let visible = candidates.first { controller in
            guard let item = controller.workspace.items[id] else { return false }
            return controller.workspace.isItem(item, visibleIn: controller.currentSpace)
        }
        guard let controller = visible ?? candidates.first, controller.reveal(itemID: id) else { return false }
        bringForward(controller)
        return true
    }

    /// Opens `url` in a new tab of a window on `profileID` (the current window when none is), brought forward.
    func openTab(_ url: URL, profileID: UUID) {
        let open = openBrowserControllers.isEmpty ? browserControllers : openBrowserControllers
        let controller = open.first { $0.currentSpace.profileID == profileID }
            ?? open.first { !$0.isIncognito && $0.workspace.profile(profileID) != nil }
            ?? currentBrowser.flatMap { $0.isIncognito ? nil : $0 }
        guard let controller else {
            openBrowserWindow(urls: [url])
            return
        }
        if controller.currentSpace.profileID != profileID,
           let space = controller.workspace.spaces.first(where: { $0.profileID == profileID }) {
            controller.switchToSpace(space.id)
        }
        controller.openTab(url: url)
        bringForward(controller)
    }

    /// Under tests nothing is activated or ordered front (non-intrusive); in the app the window comes forward.
    private func bringForward(_ controller: BrowserWindowController) {
        KeepWorking.shared.returned(controller)
        guard !launchOptions.isNonIntrusiveTesting, let window = controller.window else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// (M9) EasyList and EasyPrivacy, or `--blocklist-urls=`. Never the real lists under the XCTest host.
    static func filterListSources(for options: AereLaunchOptions) -> [FilterListManager.Source] {
        if let urls = options.blocklistURLs {
            return urls.map { FilterListManager.Source(name: $0.lastPathComponent.isEmpty ? ($0.host ?? "List")
                                                       : $0.lastPathComponent, url: $0) }
        }
        return options.isXCTestHost ? [] : FilterListManager.defaultSources
    }

    private func makeWorkspace(store: AereStore?, snapshot: WorkspaceSnapshot) -> Workspace {
        let workspace = Workspace(store: store, snapshot: snapshot, engine: engine,
                                  hibernationThreshold: launchOptions.hibernationThreshold(for: AereSettings.shared.storedTabSleepPace),
                                  archiveThreshold: launchOptions.archiveThreshold,
                                  archiveRetention: launchOptions.archiveRetention,
                                  liveFolderRefreshInterval: launchOptions.liveFolderRefreshInterval,
                                  liveFolderFetchTimeout: launchOptions.liveFolderFetchTimeout)
        applyTodayArchiveSetting(to: workspace)
        // (M15b) Easel clip pictures as files under the storage root.
        workspace.easelImages = EaselImageStore(storageRoot: launchOptions.isolatedStorageRoot)
        // (M14 Capture) Captures as files (+ a sidecar each) under the storage root.
        workspace.captures = CaptureStore(storageRoot: launchOptions.isolatedStorageRoot)
        // (M12c) One password manager per session, reached by tabs through the engine.
        let manager = PasswordManager(backend: Self.makePasswordStore(for: launchOptions), store: store,
                                      exceptions: snapshot.passwordExceptions, isTesting: launchOptions.isUITesting,
                                      pasteboardName: "\(AereBuildIdentity.current.testNamePrefix).test-passwords.\(launchOptions.storageID)")
        passwords?.shutDown()
        passwords = manager
        engine.passwords = manager
        workspace.passwords = manager
        // (M12f) One address manager per session, like passwords.
        let addressManager = AddressManager(store: store, addresses: snapshot.addresses)
        addresses = addressManager
        engine.addresses = addressManager
        workspace.addresses = addressManager
        // (M12e) Notification permissions live in this workspace's site settings.
        engine.notifications?.workspace = workspace
        workspace.notifications = engine.notifications
        // (M15b) Air Traffic Control for links clicked inside Aere (when switched on in the ATC card).
        workspace.inAppLinkRouter = { [weak self] url, route in
            guard let self else { return }
            self.routedInAppLinks.append(url)
            switch route {
            case .space(let spaceID): self.openTab(url: url, inSpace: spaceID)
            case .littleArc(let spaceID): self.openLittleArc(url: url, spaceID: spaceID)
            case .tab: self.currentBrowser?.openTab(url: url)
            }
        }
        return workspace
    }

    /// (M6) Content blocking, Boosts and extensions for the session's workspace and launch options.
    private func makeContentServices() -> WebContentServices {
        WebContentServices(engine: engine, workspace: workspace, storageRoot: launchOptions.isolatedStorageRoot,
                           isTesting: launchOptions.isUITesting, filterListSources: Self.filterListSources(for: launchOptions),
                           filterListUpdateInterval: launchOptions.blocklistUpdateInterval)
    }

    /// (M12c) The login keychain for the app; never under the XCTest host or `--ui-testing`, where an in-memory
    /// store per test storage id stands in (it survives `relaunchSession(storageID:)` within the test process).
    static func makePasswordStore(for options: AereLaunchOptions) -> PasswordStore {
        if options.isUITesting { return InMemoryPasswordStore.shared(forStorageID: options.storageID) }
        return KeychainPasswordStore()
    }

    // MARK: Launch

    /// Real app launch: opens the database off the main thread, builds the Workspace, then opens a window
    /// (and any URLs that arrived meanwhile). If the database can't be opened the browser still works, with
    /// nothing saved.
    func launch() {
        guard workspace == nil, !isOpeningStore else { return }
        isOpeningStore = true
        wantsWindowAfterLaunch = true
        let url = launchOptions.databaseURL
        // (M8) No database yet = a fresh install: onboarding runs first.
        let databaseExisted = FileManager.default.fileExists(atPath: url.path)
        Task {
            // Never fails: a damaged file is moved aside, a newer or unreadable one leaves this session unsaved
            // (M7), and the first window says so.
            // (2026-12-10) A pending backup restore is applied before the store opens.
            SystemServices.storeWillOpen(self.launchOptions, arguments: ProcessInfo.processInfo.arguments)
            let opened = await AereStore.openRecovering(at: url, picturesRoot: self.launchOptions.isolatedStorageRoot)
            self.storeIssue = opened.issue
            self.store = opened.store
            self.workspace = self.makeWorkspace(store: opened.store, snapshot: opened.snapshot)
            self.restorePausedDownloads()
            self.contentServices = self.makeContentServices()
            SystemServices.workspaceDidOpen(self, arguments: ProcessInfo.processInfo.arguments)
            WebAppCenter.shared.workspaceDidOpen()
            self.isOpeningStore = false
            // (Sign-in Slip) App sign-ins that arrived while the store was opening get their windows last, on top of
            // whatever this launch opens (onboarding, restored windows, links): opened first, they ended up behind.
            defer { AppSignInCenter.shared.workspaceDidOpen() }
            let urls = self.pendingURLs
            self.pendingURLs.removeAll()
            let littleArcURLs = self.pendingLittleArcURLs
            self.pendingLittleArcURLs.removeAll()
            if self.wantsOnboarding(databaseExisted: databaseExisted),
               let onboarding = self.presentOnboarding(replay: false, startAt: self.onboardingStartScene) {
                // Links that launched the app open when onboarding ends (the window offers to skip now).
                self.wantsWindowAfterLaunch = false
                onboarding.queue(urls + littleArcURLs)
                return
            }
            // (Sign-in Slip) Launched only for an app's sign-in: show just the sign-in. The last session's windows come
            // back when the person asks for a window (Dock icon, a link, ⌘N), not now.
            if AppSignInCenter.holdsWindowsAtLaunch(launchedForSignIn: AppSignInCenter.shared.launchedForSignIn,
                                                     links: urls.count + littleArcURLs.count) {
                self.wantsWindowAfterLaunch = false
                self.windowsHeldForSignIn = opened.snapshot.windows
            }
            // (Update from the phone) Nobody asked for a window: the last session's are made, put away, and come with the Dock icon.
            if KeepWorking.shared.comesUpAway, AppSignInCenter.shared.waiting.isEmpty, urls.isEmpty, littleArcURLs.isEmpty, self.wantsWindowAfterLaunch {
                self.wantsWindowAfterLaunch = false
                self.restoreWindows(opened.snapshot.windows, wakesSelections: false, putAway: true)
                KeepWorking.shared.goAway()
            } else {
                KeepWorking.shared.comesUpInSight()
            }
            if self.wantsWindowAfterLaunch || !urls.isEmpty {
                self.wantsWindowAfterLaunch = false
                // (M9) The windows of the last session, else one new window; links open in the front one.
                // (M17) With links to open, the restored windows' selected tabs load only after the links started
                // loading: launching Aere from a link paints that link first (it was ~130 ms later before).
                let restored = self.restoreWindows(opened.snapshot.windows, wakesSelections: urls.isEmpty)
                if let front = restored.first {
                    for url in urls { front.openTab(url: url) }
                    if !urls.isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deferredRestoreWakeDelay) {
                            for controller in restored where controller.window != nil { controller.wakeSelection() }
                        }
                    }
                } else {
                    self.openBrowserWindow(urls: urls)
                }
            }
            self.handleExternalURLs(littleArcURLs, recording: false)
        }
    }

    /// Saves and closes everything (app quit).
    /// (Decisions 2026-12-13) The last session's paused downloads, in the profiles that still exist.
    func restorePausedDownloads() {
        guard let workspace else { return }
        guard store != nil else { return engine.downloads.leaveSavedListsAlone() }
        engine.downloads.restorePausedDownloads { [weak workspace] id in workspace?.profile(id)?.tabProfile }
        engine.downloads.restoreFinishedDownloads { [weak workspace] id in workspace?.profile(id)?.tabProfile }
    }

    func prepareForTermination() {
        QuietUpdate.shared.willQuit()
        // (Sign-in Slip) Windows get no `windowWillClose` on quit: every open app sign-in hears "cancelled" now.
        AppSignInCenter.shared.cancelAll()
        // (Agent experience PR C) Deletes still in their 8 s of Undo are final, before the store closes.
        ArtifactDeletion.finishAllForQuit()
        // (2026-12-16) Deleted chats still in their Undo time are forgotten now; their agents are asked at the next launch.
        AgentChatRemoval.finishAllForQuit()
        AgentMachineWork.shared.endAll()
        RemoteHostWork.shared.endAll()
        RemoteHost.shared.endAll(.quitting)
        RemoteMac.finishSavingStamp()
        RemoteMachines.shared.endAll()
        RemoteDirectCenter.shared.closeAll()
        KeepWorking.shared.takeQuestionsBack()
        ProjectCoordinator.saveCopiesAtQuit()
        endAgentsForTermination()
        AgentChatRemoval.removeFoldersAtQuit()
        // (Agent experience PR B) Deletes still in their 8 s Undo become final before the store closes: after the agents
        // ended (nothing writes in their copies any more), and waited for (their files go on background queues).
        ProjectDeletion.finishAll()
        ProjectChatStore.flushNow()
        ProjectInbox.flushNow()
        EarlierChats.flushNow()
        ChatCopies.flushNow()
        AgentPaneMediaDesk.removeDeletedAtQuit()
        engine.downloads.prepareForTermination()
        // (M14) Notes typed in the last half second are saved before the store closes.
        for controller in browserControllers { controller.flushNoteEdits() }
        ArtifactCommentsController.keepNotes()
        saveWindowSession()
        onboarding?.shutDown()
        for controller in browserControllers where controller.workspace.isIncognito {
            controller.workspace.shutdown()
        }
        workspace?.shutdown()
        // (M12c) A copied password still on the clipboard doesn't outlive the app.
        passwords?.shutDown()
        PrivacyReportRecorder.shared.flush()
        SystemServices.willClose(self)
        store?.close()
    }

    /// (Playtest) Every agent program the pane started (and the tools it runs, its process group) ends with Aere. Windows
    /// get no `windowWillClose` on quit, so their chats never end on their own. Synchronous, at most about half a second.
    func endAgentsForTermination() {
        AgentPaneFeature.endAgentsForQuit()
    }

    // MARK: Windows held at a launch for a sign-in

    /// (Sign-in Slip) Restores the windows kept back at a launch macOS made only for an app's sign-in, once, when the
    /// person first asks for a normal window by any path (⌘N, the Dock icon, a link routed to a Space). Returns the front
    /// one, nil when nothing was held or nothing could be restored.
    @discardableResult
    func restoreWindowsHeldForSignIn() -> BrowserWindowController? {
        guard let held = windowsHeldForSignIn, workspace != nil else { return nil }
        windowsHeldForSignIn = nil
        return restoreWindows(held, wakesSelections: true).first
    }

    // MARK: Window restore (M9)

    /// Saves the open browser windows of the persistent workspace, front to back (see WindowRestore). With
    /// `closing`: that window is about to close — it is dropped if others stay open, and kept alone if it is the
    /// last one (Safari's rule). With nothing open (all closed, then quit) the saved set is left as it is.
    func saveWindowSession(closing: BrowserWindowController? = nil) {
        // (Your Machines, step 3) A window put away earlier goes for good: it counted as closed since then.
        guard let store, let workspace, closing?.putAway == nil else { return }
        // (M18) Windows on a hidden profile (the Agent profile) are never saved: they'd come back as normal windows.
        let open = orderedBrowserControllers.filter {
            !$0.isIncognito && $0.workspace === workspace && !workspace.isProfileHidden($0.currentSpace.profileID)
        }
        let remaining = open.filter { $0 !== closing }
        // (Sign-in Slip) Windows still held back from a launch for a sign-in are part of the session: never dropped.
        let held = windowsHeldForSignIn ?? []
        if !held.isEmpty {
            store.saveWindows(remaining.compactMap { $0.windowRecord() } + held)
        } else if !remaining.isEmpty {
            store.saveWindows(remaining.compactMap { $0.windowRecord() })
        } else if let closing, !closing.isIncognito, closing.workspace === workspace,
                  !workspace.isProfileHidden(closing.currentSpace.profileID), let record = closing.windowRecord() {
            store.saveWindows([record])
        }
    }

    /// (2026-12-09) Settings ▸ Websites & Extensions ▸ Extensions ▸ Manage…: the Extensions card (turn on / off, remove) in the front
    /// non-private browser window, opening one if there is none. Returns the window that shows it.
    @discardableResult
    func showExtensionsManager() -> BrowserWindowController? { showFromSettings { $0.showExtensions() } }

    /// (Managing things) Settings' buttons that open a card: in the front browser window that isn't private, opening one if
    /// there is none.
    @discardableResult
    func showFromSettings(_ show: (BrowserWindowController) -> Void) -> BrowserWindowController? {
        guard let controller = orderedBrowserControllers.first(where: { !$0.isIncognito }) ?? openBrowserWindow() else {
            return nil
        }
        if !AereLaunchOptions.current.isUITesting {
            NSApp.activate()
            controller.window?.makeKeyAndOrderFront(nil)
        }
        show(controller)
        return controller
    }

    /// Browser windows front to back (on-screen order first, then any others).
    var orderedBrowserControllers: [BrowserWindowController] {
        let order = NSApp.orderedWindows
        return openBrowserControllers.enumerated().sorted { a, b in
            let ia = a.element.window.flatMap { order.firstIndex(of: $0) } ?? Int.max
            let ib = b.element.window.flatMap { order.firstIndex(of: $0) } ?? Int.max
            return (ia, a.offset) < (ib, b.offset)
        }.map(\.element)
    }

    /// (#2343) A tab has one web view, so of two windows with the same tab selected only one has its page. When that window
    /// lets go of it (it closed, or shows something else), the front-most other window with the tab in its card takes it
    /// back instead of staying blank. Decided on the next turn: most pages that leave a view go straight into another one.
    func pageMayBeFree(_ tab: WebKitTab) {
        DispatchQueue.main.async { [weak self, weak tab] in
            MainActor.assumeIsolated {
                guard let self, let tab, !tab.isClosed, !tab.isHostedInMiniplayer, let page = tab.webView,
                      page.fullscreenState == .notInFullscreen else { return }
                let waiting = self.browserControllers.filter { !$0.isClosingWindow && $0.isMissingPage(of: tab) }
                let next = waiting.count > 1 ? self.orderedBrowserControllers.first { front in waiting.contains { $0 === front } }
                    : waiting.first
                next?.takeBackPage(of: tab)
            }
        }
    }

    /// Reopens saved windows (front to back in `records`); windows whose Space is gone are skipped. Returns the
    /// controllers, front first.
    /// `wakesSelections: false` (M17, a launch that opens links): the restored windows' selected tabs aren't loaded
    /// yet, so the link's page gets WebKit's prewarmed web process and the CPU; the caller wakes them afterwards.
    @discardableResult
    func restoreWindows(_ records: [WindowRecord], wakesSelections: Bool = true, putAway: Bool = false) -> [BrowserWindowController] {
        guard let workspace else { return [] }
        let screens = WindowRestore.currentScreens
        var restored: [BrowserWindowController] = []
        // (M18) A saved window on a hidden profile's Space (the Agent profile) is not restored.
        let usable = records.prefix(Self.maxRestoredWindows).filter { record in
            guard let space = workspace.space(record.spaceID) else { return false }
            return !workspace.isProfileHidden(space.profileID)
        }
        // Ordering each window to the front goes back to front; ordering each to the back (tests, never in front of
        // the user's apps) goes front to back. Either way the first record ends up in front.
        let nonIntrusive = launchOptions.isNonIntrusiveTesting
        for record in nonIntrusive ? Array(usable) : usable.reversed() {
            let frame = WindowRestore.clamped(record.frame, screens: screens)
            let controller = BrowserWindowController(workspace: workspace, options: launchOptions, spaceID: record.spaceID,
                                                     contentRect: NSRect(origin: .zero, size: frame.size),
                                                     wakesSelection: wakesSelections)
            guard let window = controller.window else { continue }
            window.setFrame(frame, display: false)
            controller.applyRestored(record, wakesSelection: wakesSelections)
            if nonIntrusive {
                window.isRestorable = false
                window.orderBack(nil)
                restored.append(controller)
            } else if putAway {
                controller.returnsFullScreen = record.isFullScreen
                restored.insert(controller, at: 0)
            } else {
                window.makeKeyAndOrderFront(nil)
                if record.isFullScreen { window.toggleFullScreen(nil) }
                restored.insert(controller, at: 0)
            }
        }
        browserControllers.append(contentsOf: restored)
        KeepWorking.shared.windowOpened()
        if let front = restored.first, let window = front.window {
            lastActiveBrowser = front
            activeMainWindow = window
            configureMainWindow(window)
            if !putAway { showStoreIssueOnce(in: front) }
        }
        if launchOptions.isNonIntrusiveTesting, NSApp.isActive { NSApp.deactivate() }
        return restored
    }

    /// (M17) How long a launch that opens links waits before loading the restored windows' selected tabs.
    static let deferredRestoreWakeDelay: TimeInterval = 0.5

    /// A damaged or edited store can't open hundreds of windows.
    static let maxRestoredWindows = 12

    /// (Tests) The next session teardown doesn't save the open windows (a test wrote its own window rows).
    private var skipsWindowSaveAtTeardown = false
    func discardBrowserWindowsForTesting() { skipsWindowSaveAtTeardown = true }

    // MARK: Browser windows

    /// Opens a browser window on the persistent workspace (real app). Cascades from the current window.
    /// Before the store has opened the request is queued and the window appears once it has.
    @discardableResult
    func openBrowserWindow(urls: [URL] = []) -> BrowserWindowController? {
        if let onboarding, !onboarding.isReplay {
            // First-run onboarding is up: the browser window comes when it ends; these links open then.
            onboarding.queue(urls)
            if !launchOptions.isNonIntrusiveTesting { onboarding.window?.makeKeyAndOrderFront(nil) }
            return nil
        }
        guard let workspace else {
            KeepWorking.shared.comesUpInSight()
            pendingURLs.append(contentsOf: urls)
            wantsWindowAfterLaunch = true
            // (Install 2026-12-16) While the install card is up the links wait: the browser starts when it goes.
            if !launchOptions.isXCTestHost, InstallGreeter.current == nil { launch() }
            return nil
        }
        // (Sign-in Slip) The first window asked for after a launch made only for a sign-in: the last session's windows.
        if let front = restoreWindowsHeldForSignIn() {
            for url in urls { front.openTab(url: url) }
            return front
        }
        // (Your Machines, step 3) Aere was closed and its agents worked on: the windows it had come back.
        if let front = KeepWorking.shared.comeBack() {
            for url in urls { front.openTab(url: url) }
            return front
        }
        // (M17) A window opened for links doesn't load the Space's previously selected tab: the first link replaces
        // that selection at once, and loading it too would delay the link's first paint (it stays unloaded until chosen).
        let controller = BrowserWindowController(workspace: workspace, options: launchOptions, wakesSelection: urls.isEmpty)
        // The links' tabs open (and their pages start loading) before the window is ordered in: ordering a window in
        // displays it at once, so the first link's load no longer waits for a whole window display, and the window is
        // drawn once, with the link's row, instead of once before the link and again after it.
        present(controller) {
            for url in urls { controller.openTab(url: url) }
        }
        showStoreIssueOnce(in: controller)
        return controller
    }

    /// (M18) A browser window on `spaceID` for Agents/Sessions that never takes focus: not key, not main, Aere not
    /// activated, ordered behind the user's windows, not restorable, and its Space's selection is not loaded (the
    /// session opens its own tab). It is not the window keyboard commands act on. nil before the store has opened.
    @discardableResult
    func openBackgroundBrowserWindow(spaceID: UUID) -> BrowserWindowController? {
        guard let workspace, workspace.space(spaceID) != nil else { return nil }
        let controller = BrowserWindowController(workspace: workspace, options: launchOptions, spaceID: spaceID,
                                                 wakesSelection: false)
        browserControllers.append(controller)
        guard let window = controller.window else { return controller }
        if let current = currentBrowser?.window, current !== window {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: current.frame.minX, y: current.frame.maxY)))
        } else {
            window.center()
        }
        window.isRestorable = false
        // (Your Machines, step 3) Aere is closed and an agent goes on: its window doesn't come up either.
        if KeepWorking.shared.isAway { controller.putAway = .withAere } else { window.orderBack(nil) }
        return controller
    }

    /// ⇧⌘N: a window with its own throwaway profile (non-persistent data store, no history, nothing saved).
    @discardableResult
    func openIncognitoWindow() -> BrowserWindowController {
        let incognito = Workspace.incognito(engine: engine,
                                            hibernationThreshold: launchOptions.hibernationThreshold(for: AereSettings.shared.storedTabSleepPace))
        let controller = BrowserWindowController(workspace: incognito, options: launchOptions,
                                                 contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720))
        controller.window?.identifier = NSUserInterfaceItemIdentifier("aere.incognitoWindow")
        controller.window?.setAccessibilityIdentifier("aere.incognitoWindow")
        present(controller, becomesMain: false)
        return controller
    }

    /// (Learn Aere) The practice window: a throwaway Space in place of `home` for the five quick moves.
    func openPracticeWindow(over home: BrowserWindowController?) -> BrowserWindowController {
        let practice = Workspace.practice(engine: engine)
        PracticePage.profiles.formUnion(practice.profiles.map(\.id))
        // As large as the window it lies over, but never cramped, and never a full-screen window's twin.
        let front = home?.window.flatMap { $0.styleMask.contains(.fullScreen) || $0.isMiniaturized ? nil : $0 }
        var size = front?.frame.size ?? NSSize(width: 1240, height: 800)
        size = NSSize(width: max(size.width, 980), height: max(size.height, 660))
        let controller = BrowserWindowController(workspace: practice, options: launchOptions, contentRect: NSRect(origin: .zero, size: size))
        browserControllers.append(controller)
        guard let window = controller.window else { return controller }
        window.identifier = NSUserInterfaceItemIdentifier("aere.practiceWindow")
        window.setAccessibilityIdentifier("aere.practiceWindow")
        window.isRestorable = false
        if let front {
            var frame = NSRect(x: front.frame.minX, y: front.frame.maxY - size.height, width: size.width, height: size.height)
            if let screen = front.screen?.visibleFrame {
                frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
                frame.origin.y = max(screen.minY, min(frame.minY, screen.maxY - frame.height))
            }
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        orderIn(window)
        return controller
    }

    /// Orders `window` in: in front in the app; behind everything, not restorable and with the app deactivated under
    /// non-intrusive tests.
    private func orderIn(_ window: NSWindow) {
        if launchOptions.isNonIntrusiveTesting {
            window.isRestorable = false
            window.orderBack(nil)
            if NSApp.isActive { NSApp.deactivate() }
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// (M7) The database's opening problem, said once per session in the first window that can say it.
    func showStoreIssueOnce(in controller: BrowserWindowController) {
        guard let storeIssue, !hasShownStoreIssue else { return }
        hasShownStoreIssue = true
        controller.showStoreIssue(storeIssue)
    }

    /// `beforeOrderingIn` runs once the controller is registered (and, with `becomesMain`, is the current browser),
    /// just before its window is ordered in.
    private func present(_ controller: BrowserWindowController, becomesMain: Bool = true,
                         beforeOrderingIn prepare: () -> Void = {}) {
        browserControllers.append(controller)
        KeepWorking.shared.windowOpened()
        guard let window = controller.window else {
            prepare()
            return
        }
        if let current = currentBrowser?.window, current !== window {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: current.frame.minX, y: current.frame.maxY)))
        } else {
            window.center()
        }
        if becomesMain {
            configureMainWindow(window)
            activeMainWindow = window
            lastActiveBrowser = controller
        }
        prepare()
        orderIn(window)
    }

    /// A browser window on `workspace`, preferring the one in front.
    func browserWindow(for workspace: Workspace) -> BrowserWindowController? {
        if let current = currentBrowser, current.workspace === workspace { return current }
        return openBrowserControllers.last { $0.workspace === workspace } ?? browserControllers.last { $0.workspace === workspace }
    }

    // MARK: Onboarding (M8)

    /// Whether this launch starts with onboarding. The real app: `--show-onboarding`, or never finished and a
    /// fresh install (or interrupted). Under the test host only `--show-onboarding`, or `--onboarding-if-needed`
    /// with the real rule. `--skip-onboarding` always wins.
    private func wantsOnboarding(databaseExisted: Bool) -> Bool {
        let options = launchOptions
        if options.skipOnboarding { return false }
        if options.showOnboarding { return true }
        guard !options.isXCTestHost || options.onboardingIfNeeded else { return false }
        return AereSettings.shared.shouldShowOnboarding(databaseExisted: databaseExisted)
    }

    private var onboardingStartScene: OnboardingScene {
        launchOptions.onboardingStartScene.flatMap(OnboardingScene.init(id:)) ?? .welcome
    }

    /// Shows onboarding: on first run before any browser window; as a replay (Command Bar "Replay Onboarding",
    /// "Import from Another Browser", Settings) over the current browser window, applying to its Space.
    @discardableResult
    func presentOnboarding(replay: Bool, startAt scene: OnboardingScene = .welcome) -> OnboardingWindowController? {
        if let onboarding {
            if !launchOptions.isNonIntrusiveTesting { onboarding.window?.makeKeyAndOrderFront(nil) }
            return onboarding
        }
        guard let workspace else { return nil }
        let clock: OnboardingClock = launchOptions.onboardingManualClock ? ManualOnboardingClock() : SystemOnboardingClock()
        let browser = replay ? currentBrowser : nil
        let controller = OnboardingWindowController(workspace: workspace, store: store, options: launchOptions,
                                                    isReplay: replay, start: scene, clock: clock,
                                                    targetSpaceID: browser?.currentSpaceID)
        controller.onFinish = { [weak self] finished, outcome in self?.onboardingDidFinish(finished, outcome: outcome) }
        onboarding = controller
        if !replay { AereSettings.shared.setOnboardingPending(true) }
        guard let window = controller.window else { return controller }
        if launchOptions.isXCTestHost {
            window.setFrame(NSRect(x: 120, y: 120, width: 1100, height: 720), display: false)
        } else if let browserWindow = browser?.window {
            window.setFrameTopLeftPoint(NSPoint(x: browserWindow.frame.midX - window.frame.width / 2,
                                                y: browserWindow.frame.maxY - 40))
        } else {
            window.center()
        }
        // (First Ink) On the very first launch the overlay plays over every screen and lands on the welcome page.
        if !replay, scene == .welcome,
           FirstInkController.shouldPlay(options: launchOptions, alreadyShown: AereSettings.shared.firstInkShown,
                                         launchedForSignIn: AppSignInCenter.shared.launchedForSignIn),
           let mark = controller.welcomeMarkScreenRect() {
            AereSettings.shared.markFirstInkShown()
            let ink = FirstInkController(windowFrame: window.frame, markRect: mark,
                                         dark: AereTheme.Swatch.isDark(NSApp.effectiveAppearance)) { [weak self, weak controller] skipped in
                guard let self, let controller, let window = controller.window else { return }
                self.firstInk = nil
                controller.beginAfterFirstInk(skipped: skipped)
                self.orderIn(window)
            }
            firstInk = ink
            ink.play()
            return controller
        }
        orderIn(window)
        return controller
    }

    /// Shows the Settings window (App menu ▸ Settings…, ⌘,).
    @discardableResult
    func showSettings() -> AereSettingsWindowController {
        let nonIntrusive = launchOptions.isNonIntrusiveTesting
        let controller = settingsController ?? AereSettingsWindowController(nonIntrusive: nonIntrusive)
        settingsController = controller
        controller.show(nonIntrusive: nonIntrusive)
        return controller
    }

    /// Onboarding ended (finished or skipped): on first run the browser window opens in the onboarding window's
    /// frame, on the Space it customised, with any links that arrived meanwhile.
    private func onboardingDidFinish(_ controller: OnboardingWindowController, outcome: OnboardingWindowController.Outcome) {
        guard onboarding === controller else { return }
        onboarding = nil
        controller.shutDown()
        let frame = controller.window?.frame
        let urls = controller.pendingURLs
        if controller.isReplay {
            if let browser = currentBrowser {
                for url in urls { browser.openTab(url: url) }
                if !launchOptions.isNonIntrusiveTesting { browser.window?.makeKeyAndOrderFront(nil) }
            }
        } else {
            AereSettings.shared.setOnboardingCompleted(true)
            if let workspace {
                let browser = BrowserWindowController(workspace: workspace, options: launchOptions,
                                                      spaceID: controller.targetSpaceID,
                                                      contentRect: NSRect(origin: .zero,
                                                                          size: frame?.size ?? NSSize(width: 1240, height: 800)))
                browserControllers.append(browser)
                lastActiveBrowser = browser
                let window = browser.browserWindow
                if let frame { window.setFrame(frame, display: false) } else { window.center() }
                activeMainWindow = window
                configureMainWindow(window)
                showStoreIssueOnce(in: browser)
                orderIn(window)
                for url in urls { browser.openTab(url: url) }
                // (Sync) A new Mac whose person has Aere on another one.
                SyncSetup.shared.offerOnNewMac(in: browser)
            }
        }
        // (M18) Feature rows of the Customize step (Agents may open Settings ▸ Agents), after the browser window.
        for row in controller.customizePanel.extraRows { row.onboardingDidFinish(completed: outcome == .finished) }
        controller.agentsStep?.onboardingDidFinish(completed: outcome == .finished && controller.includesAgentsStep)
        if controller.wantsFiveMoves { startFiveMoves() }  // (Learn Aere) Cue's card on the last page
        controller.window?.orderOut(nil)
        controller.window?.close()
    }

    /// Asks macOS to make Aere the default browser for http and https; macOS shows its own confirmation. In the
    /// Dev build this makes "Aere Browser Dev" (this bundle) the default, and the buttons say so.
    /// Only ever from a button the user pressed. Recorded, never sent, under tests.
    func requestDefaultBrowser() {
        defaultBrowserRequestCount += 1
        guard !launchOptions.isXCTestHost else { return }
        let app = Bundle.main.bundleURL
        for scheme in ["http", "https"] {
            NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme) { _ in
                // Settings says so once the person agreed.
                Task { @MainActor in NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared) }
            }
        }
    }

    /// This copy of Aere already opens the links of other apps. Never under tests: the answer would be the Mac's.
    var isDefaultBrowser: Bool {
        guard !launchOptions.isXCTestHost, let page = URL(string: "https://example.com") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: page)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    // MARK: Little Arc

    /// Opens a Little Arc window for `url` (nil: empty, address field focused) on `spaceID` or the current
    /// browser's Space. (M15 follow-up, #361) `privateWorkspace` (an incognito window's workspace) makes it a private
    /// Little Arc: that window's non-persistent data store and private extension controller, nothing saved, and
    /// "Open in" only into that incognito window.
    @discardableResult
    func openLittleArc(url: URL?, spaceID: UUID? = nil, privateWorkspace: Workspace? = nil) -> LittleArcWindowController? {
        // (#1401) Never a private Little Arc on a session whose window is locked: a normal one instead.
        if let privateWorkspace, privateWorkspace.isIncognito,
           !browserControllers.contains(where: { $0.workspace === privateWorkspace && $0.privateLock.isLocked }),
           let browser = browserControllers.last(where: { $0.workspace === privateWorkspace }) {
            return presentLittleArc(workspace: privateWorkspace, space: browser.currentSpace, url: url,
                                    relativeTo: browser.window)
        }
        guard let workspace else {
            if let url { pendingLittleArcURLs.append(url) }
            // (Install 2026-12-16) While the install card is up the link waits: the browser starts when it goes.
            if !launchOptions.isXCTestHost, InstallGreeter.current == nil { launch() }
            return nil
        }
        let browser = browserWindow(for: workspace)
        let space = spaceID.flatMap(workspace.space(_:)) ?? browser?.currentSpace ?? workspace.defaultSpace
        return presentLittleArc(workspace: workspace, space: space, url: url, relativeTo: browser?.window)
    }

    private func presentLittleArc(workspace: Workspace, space: Space, url: URL?,
                                  relativeTo window: NSWindow?) -> LittleArcWindowController {
        if !workspace.isIncognito { AereMoveLog.note(.paperPlane) }
        let controller = LittleArcWindowController(workspace: workspace, space: space, url: url, options: launchOptions)
        controller.onClose = { [weak self] closed in self?.littleArcControllers.removeAll { $0 === closed } }
        littleArcControllers.append(controller)
        controller.present(relativeTo: window)
        return controller
    }

    func browserWindowWillClose(_ controller: BrowserWindowController) {
        saveWindowSession(closing: controller)
        browserControllers.removeAll { $0 === controller }
        browserWindowLeft(controller)
        PracticePage.profiles.subtract(controller.workspace.profiles.map(\.id))
        if controller.workspace.isIncognito {
            // (#361) Its private Little Arc windows go with it (they share its data store and can only open into it).
            for littleArc in littleArcControllers where littleArc.workspace === controller.workspace {
                littleArc.window?.close()
            }
            // Incognito: everything goes — tabs, the non-persistent store, the workspace, and its downloads'
            // entries (the files stay).
            engine.downloads.discardItems(ofProfiles: Set(controller.workspace.profiles.map(\.id)))
            controller.workspace.shutdown()
            // (M9) The private session ends with the last incognito window: extensions' private storage goes too.
            if !browserControllers.contains(where: { $0.isIncognito && !$0.workspace.isPractice }) { contentServices?.extensions.endPrivateSession() }
        } else if !openBrowserControllers.contains(where: { $0.workspace === controller.workspace }) {
            // Last window: keep the tabs (they come back next time) but free their web content. Not of an agent whose window is
            // put away (Your Machines, step 3).
            controller.workspace.hibernateAll(exceptAgents: browserControllers.contains { $0.workspace === controller.workspace })
        }
    }

    /// `controller`'s window isn't on screen any more: it closed, or it was put away (`KeepWorking`).
    func browserWindowLeft(_ controller: BrowserWindowController) {
        // (Play-test 2026-12-13) The menu bar follows the window now in front; with none left, the page items
        // (Reload, Print, Copy URL…) are off instead of staying on and doing nothing, and a last private window
        // closing no longer leaves New Note switched off.
        if let next = currentBrowser {
            next.updatePageMenu()
            next.updateNotesMenu()
        } else {
            PageMenuModel.shared.apply(pageActionsEnabled: false)
            RecentPagesMenu.shared.follow(nil)
            if NotesMenuModel.shared.isIncognito { NotesMenuModel.shared.isIncognito = false }
        }
        if activeMainWindow === controller.window {
            activeMainWindow = openBrowserControllers.last { !$0.isIncognito }?.window
        }
    }

    /// (Your Machines, step 3) The windows beside the browser's own, when Aere is quit but stays for its agents.
    func closeSideWindows() {
        for littleArc in littleArcControllers { littleArc.window?.close() }
        WebAppCenter.shared.closeWindows()
        settingsController?.window?.close()
    }

    /// (Pages 2026-12-13) Quitting: every live page with a `beforeunload` handler may ask, one after the other, its tab
    /// shown first; the first Stay cancels the quit. `.terminateNow` when no page can ask, else `.terminateLater` and
    /// `reply` gets the answer.
    func askPagesBeforeQuitting(reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        // A second ⌘Q (or Dock Quit) while the pages are being asked: the first one answers.
        guard !isAskingPagesBeforeQuitting else { return .terminateCancel }
        var seen = Set<UUID>()
        var entries: [(tab: WebKitTab, reveal: () -> Void)] = []
        for browser in browserControllers {
            let tabs = LeavePageGate.tabsThatMayAsk(browser.workspace.items.values.compactMap { $0.tab as? WebKitTab })
            for tab in tabs where seen.insert(tab.id).inserted {
                entries.append((tab, { [weak browser] in
                    browser?.window?.makeKeyAndOrderFront(nil)
                    _ = browser?.reveal(itemID: tab.id)
                }))
            }
        }
        guard !entries.isEmpty else { return .terminateNow }
        isAskingPagesBeforeQuitting = true
        LeavePageGate.ask(entries) { [weak self] allowed in
            self?.isAskingPagesBeforeQuitting = false
            reply(allowed)
        }
        return .terminateLater
    }
    private(set) var isAskingPagesBeforeQuitting = false

    func noteActiveBrowser(_ controller: BrowserWindowController) {
        lastActiveBrowser = controller
        if !launchOptions.isXCTestHost, !controller.isIncognito { activeMainWindow = controller.window }
        AgentSafety.shared?.presenter.placeAgain()
    }

    /// (Play-test 2026-12-13) File ▸ Close Tab (⌘W). With Settings in front it closes Settings; with Onboarding in
    /// front it does nothing. Before, both closed a tab in the browser window behind them (and stayed open).
    /// (Lesson #2223) A Paper Plane and a web app's window answer ⌘W themselves; chosen from the menu with the mouse, Close Tab
    /// closes them here. Other windows (browser, WebKit's full-screen video) keep their own ⌘W.
    func closeTabOrFrontWindow(keyWindow: NSWindow?) {
        if let keyWindow, let settings = settingsController?.window, keyWindow === settings {
            settings.performClose(nil)
            return
        }
        if let keyWindow, let onboarding = onboarding?.window, keyWindow === onboarding { return }
        if let keyWindow, keyWindow is LittleArcPanel || keyWindow is WebAppWindow {
            keyWindow.performClose(nil)
            return
        }
        perform(.closeTab)
    }

    /// View ▸ Zoom In, Zoom Out and Actual Size: what is in the window in front, never a page in one behind it. Browser windows,
    /// Paper Planes and web apps answer their keys themselves; chosen with the mouse, they are zoomed here. Settings, sheets
    /// and the welcome tour have nothing to zoom.
    func zoomFrontWindow(_ shortcut: BrowserShortcut, keyWindow: NSWindow?) {
        guard let direction = shortcut.zoomDirection else { return }
        switch keyWindow {
        case let plane as LittleArcPanel: (plane.windowController as? LittleArcWindowController)?.zoom(direction)
        case let webApp as WebAppWindow: (webApp.windowController as? WebAppWindowController)?.zoom(direction)
        case let signIn as AppSignInPanel: _ = signIn.zoomOwnPage(direction)
        case nil, is BrowserWindow, is CommandBarPanel: perform(shortcut)
        case let other?: if other.identifier?.rawValue == "aere.extensionSidePanel" { _ = other.zoomOwnPage(direction) }
        }
    }

    /// Menu-bar entry point for browser shortcuts (the window handles them first when it is key).
    func perform(_ shortcut: BrowserShortcut) {
        if let browser = currentBrowser {
            _ = browser.perform(shortcut)
        } else if shortcut == .newLittleArc {
            openLittleArc(url: nil)
        } else if shortcut == .newIncognitoWindow {
            openIncognitoWindow()
        } else if shortcut == .newTab || shortcut == .openLocation, !launchOptions.isXCTestHost {
            openBrowserWindow()?.showCommandBar(.newTab)
        } else if shortcut == .openFile, !launchOptions.isXCTestHost {
            _ = openBrowserWindow()?.perform(.openFile)
        } else if shortcut == .reopenClosedTab, !launchOptions.isXCTestHost {
            openBrowserWindow()  // (Basics) the window closed last: its tabs are the Space's
        }
    }

    // MARK: Test sessions

    func startTestSession(arguments: [String], environment: [String: String]) -> NSWindow {
        teardownTestSession(removeStorage: false)

        func drawn(_ window: NSWindow) -> NSWindow {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            if NSApp.isActive { NSApp.deactivate() }
            return window
        }
        return autoreleasepool {
            let parsed = AereLaunchOptions.parse(arguments: arguments, environment: environment, createDirectories: true)
            AereLaunchOptions.current = parsed
            launchOptions = parsed
            // Whatever window and controller work follows, the session ends non-intrusive: the policy is set
            // again on the way out, not only at the start (an earlier test's work may have flipped it back).
            defer {
                if parsed.isNonIntrusiveTesting, NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
            }
            AereSettings.reload(for: parsed)
            let databaseExisted = FileManager.default.fileExists(atPath: parsed.databaseURL.path)
            sessionID = UUID()
            receivedExternalURLs.removeAll()
            routedInAppLinks.removeAll()
            refusedExternalURLs.removeAll()
            storeIssue = nil

            Self.applyAppearance(parsed.interfaceStyle)
            if parsed.isNonIntrusiveTesting {
                NSApp.setActivationPolicy(.accessory)
            }

            engine.notifications?.shutDown()
            engine = Self.makeEngine(for: parsed)
            nowPlaying.reset()
            connectNowPlaying()
            memoryPressure.reset()
            BackgroundTabBudget.shared.reset()
            BackgroundTabBudget.shared.configuration = parsed.backgroundTabs(for: AereSettings.shared.storedTabSleepPace)
            appliedTabSleepPace = AereSettings.shared.storedTabSleepPace
            aiService.shutDown()
            aiService = AIService.make(for: parsed)
            // XCTest's setUp is synchronous and needs the window now, so the simulated launch waits for the
            // store queue (the real app opens it asynchronously in `launch()`).
            SystemServices.storeWillOpen(parsed, arguments: arguments)
            let opened = AereStore.openRecoveringWaiting(at: parsed.databaseURL, picturesRoot: parsed.isolatedStorageRoot)
            storeIssue = opened.issue
            store = opened.store
            workspace = makeWorkspace(store: opened.store, snapshot: opened.snapshot)
            restorePausedDownloads()
            contentServices = makeContentServices()
            SystemServices.workspaceDidOpen(self, arguments: arguments)
            WebAppCenter.shared.workspaceDidOpen()

            if wantsOnboarding(databaseExisted: databaseExisted),
               let onboarding = presentOnboarding(replay: false, startAt: onboardingStartScene),
               let window = onboarding.window {
                return drawn(window)
            }

            // (M9) A session that saved windows gets them back, like a real launch.
            if let front = restoreWindows(opened.snapshot.windows).first, let window = front.window {
                return drawn(window)
            }

            let controller = BrowserWindowController(workspace: workspace!, options: parsed,
                                                     contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720))
            browserControllers.append(controller)
            lastActiveBrowser = controller
            let window = controller.browserWindow
            window.setFrameOrigin(NSPoint(x: 120, y: 120))
            activeMainWindow = window
            configureMainWindow(window)
            if let issue = storeIssue { controller.showStoreIssue(issue) }

            window.orderBack(nil)
            return drawn(window)
        }
    }

    func teardownTestSession(removeStorage: Bool) {
        // (M9) Ending a session is a quit: the open windows are saved for the next relaunch.
        if skipsWindowSaveAtTeardown {
            skipsWindowSaveAtTeardown = false
        } else {
            saveWindowSession()
        }
        let previousRoot = launchOptions.isolatedStorageRoot
        let previousStorageID = launchOptions.storageID
        let previousSuite = launchOptions.userDefaultsSuiteName
        let wasUITesting = launchOptions.isUITesting

        activeMainWindow = nil
        KeepWorking.shared.resetForTests()
        onboarding?.shutDown()
        onboarding?.window?.delegate = nil
        onboarding = nil
        settingsController?.window?.delegate = nil
        settingsController?.tabsView.finishTransition()
        settingsController?.window?.orderOut(nil)
        settingsController = nil
        defaultBrowserRequestCount = 0
        // (M13b) The session's private Copy URL pasteboard goes with it.
        URLCopier.endTestSession()
        CapturePasteboard.endTestSession()
        AskAIPasteboard.endTestSession()
        var workspaces: [Workspace] = workspace.map { [$0] } ?? []
        autoreleasepool {
            for littleArc in littleArcControllers { littleArc.window?.close() }
            littleArcControllers.removeAll()
            for controller in browserControllers {
                controller.commandBar.dismiss()
                controller.rootView.dismissOverlay()
                controller.window?.delegate = nil
                controller.workspace.removeObserver(controller)
                controller.deselectAll()
                if !workspaces.contains(where: { $0 === controller.workspace }) { workspaces.append(controller.workspace) }
            }
            browserControllers.removeAll()
            PracticePage.profiles = []  // (Learn Aere) a practice window that was still open

            let windowsToClose = Set(NSApp.windows)
            for window in windowsToClose {
                window.isReleasedWhenClosed = false
                window.identifier = nil
                window.setAccessibilityIdentifier(nil)
                window.makeFirstResponder(nil)
                window.orderOut(nil)
                if let vc = window.contentViewController {
                    for child in vc.children {
                        child.view.removeFromSuperview()
                        child.removeFromParent()
                    }
                }
                window.contentView?.subviews.forEach { $0.removeFromSuperview() }
                window.contentViewController = nil
                window.contentView = nil
                window.close()
            }
            receivedExternalURLs.removeAll()
            routedInAppLinks.removeAll()
        }

        // Save and close the workspace(s) and the database before anything is deleted (lesson 8: unlinking
        // an open SQLite file corrupts the next session).
        // Only stores WebKit actually opened in this process exist on disk; the rest need no removal.
        let dataStoreIDs = removeStorage && wasUITesting
            ? (workspace?.dataStoreIDs ?? []).filter(WebKitTabEngine.instantiatedDataStoreIDs.contains) : []
        autoreleasepool {
            for workspace in workspaces { workspace.shutdown() }
        }
        workspace = nil
        passwords?.shutDown()
        passwords = nil
        engine.passwords = nil
        addresses = nil
        engine.addresses = nil
        // (M12c) Removing the session's storage removes its test password store too.
        if removeStorage && wasUITesting {
            InMemoryPasswordStore.discard(storageID: previousStorageID)
            PasswordHealthKey.discard(storageID: previousStorageID)
        }
        contentServices?.shutDown()
        contentServices = nil
        aiService.shutDown()
        PrivacyReportRecorder.shared.flush()
        SystemServices.willClose(self)
        store?.close()
        store = nil
        lastTeardownDataStoreRemovals = []
        if wasUITesting { removeTestDataStores(dataStoreIDs) }

        if removeStorage && wasUITesting {
            if let previousSuite {
                if let keys = CFPreferencesCopyKeyList(previousSuite as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] {
                    for key in keys {
                        CFPreferencesSetValue(key as CFString, nil, previousSuite as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                    }
                    CFPreferencesSynchronize(previousSuite as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                }
                if let libraryDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
                    let plistURL = libraryDir
                        .appendingPathComponent("Preferences", isDirectory: true)
                        .appendingPathComponent("\(previousSuite).plist", isDirectory: false)
                    try? FileManager.default.removeItem(at: plistURL)
                }
            }
            let standardizedPath = previousRoot.standardizedFileURL.path
            if standardizedPath.hasPrefix("/tmp/aere-uitest-") {
                try? FileManager.default.removeItem(at: previousRoot)
            }
        }
    }

    /// Test data stores whose removal WebKit refused so far ("Data store is in use": a web view of it was
    /// still being torn down). Every later teardown retries them, and the E2E bundle drains them at the end.
    @ObservationIgnored private(set) var pendingTestDataStoreRemovals: Set<UUID> = []

    /// Deletes the website data stores a test session's profiles created, so tests leave nothing in
    /// ~/Library/WebKit. Only identifiers from the session's own (temporary) database are touched. WebKit
    /// refuses while a web view of the store is alive, so it retries while the run loop turns; whatever is
    /// still refused stays pending for the next teardown.
    func removeTestDataStores(_ identifiers: [UUID], timeout: TimeInterval = 2) {
        let all = pendingTestDataStoreRemovals.union(identifiers)
        guard !all.isEmpty else { return }
        pendingTestDataStoreRemovals = []
        var pending = all.count
        let attempts = max(1, Int(timeout / 0.25))
        for identifier in all {
            WebKitTabEngine.removeDataStore(identifier, attemptsLeft: attempts) { [weak self] error in
                pending -= 1
                self?.lastTeardownDataStoreRemovals.append((identifier, error))
                if let error {
                    self?.pendingTestDataStoreRemovals.insert(identifier)
                    Self.log.error("Test data store \(identifier, privacy: .public) not removed yet: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        let deadline = Date(timeIntervalSinceNow: timeout + 1)
        while pending > 0 && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        if !pendingTestDataStoreRemovals.isEmpty {
            Self.log.error("\(self.pendingTestDataStoreRemovals.count) test data store(s) still in use; retrying later")
        }
    }

    func configureMainWindow(_ window: NSWindow) {
        guard !launchOptions.isXCTestHost || window === activeMainWindow else { return }
        guard (window.windowController as? BrowserWindowController)?.isIncognito != true else { return }

        window.identifier = NSUserInterfaceItemIdentifier("aere.mainWindow")
        window.setAccessibilityIdentifier("aere.mainWindow")

        guard launchOptions.isNonIntrusiveTesting else { return }
        orderIn(window)
    }

    func enforceNonIntrusiveWindowState() {
        guard launchOptions.isNonIntrusiveTesting else { return }
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
        for window in NSApp.windows where window.isVisible && !(window is NSPanel) {
            window.isRestorable = false
            window.orderBack(nil)
        }
        if NSApp.isActive { NSApp.deactivate() }
    }

    /// URLs from Launch Services (default-browser clicks, `open`, Dock drops). Only http/https links with a
    /// host, and (2026-12-11) existing local web documents (`isOpenableLocalFile`, opened as tabs), are accepted
    /// (M7 hardening): they open in Little Arc, or wherever Air Traffic Control sends them.
    /// Everything else — file:, javascript:, data:, blob:, custom schemes, host-less "http:foo" — is refused
    /// and only recorded in `refusedExternalURLs`, so another app can't make Aere open a local file or run
    /// script by handing it a URL.
    func handleExternalURLs(_ urls: [URL], recording: Bool = true) {
        if recording { receivedExternalURLs.append(contentsOf: urls) }
        if let onboarding, !onboarding.isReplay {
            // (M8) During first-run onboarding links wait for it (never lost, never blocking): they open as tabs
            // in the first browser window, and the onboarding window offers to skip straight there.
            let accepted = urls.filter { Self.isAcceptableExternalURL($0) || Self.isOpenableLocalFile($0) }
            refusedExternalURLs.append(contentsOf: urls.filter { !Self.isAcceptableExternalURL($0) && !Self.isOpenableLocalFile($0) })
            onboarding.queue(accepted)
            return
        }
        var openable: [URL] = []
        for url in urls {
            // (#1710, 2026-12-11) A web document opened from Finder ("Open With", double click, `open -a`) opens
            // as a tab in the front window, never Little Arc / Air Traffic Control (they route by host).
            if Self.isOpenableLocalFile(url) {
                openable.append(url)
                continue
            }
            guard Self.isAcceptableExternalURL(url) else {
                refusedExternalURLs.append(url)
                Self.log.info("Refused external URL with scheme \(url.scheme ?? "none", privacy: .public)")
                continue
            }
            switch externalURLRouter?(url) ?? (launchOptions.externalLinksAsTabs ? .tab : nil)
                ?? workspace?.airTraffic.route(url) ?? .littleArc(spaceID: nil) {
            case .littleArc(let spaceID):
                // (#361) A link from another app while an incognito window is in front opens a private Little Arc.
                // (#1401) Not while that window is locked: it would show the locked session's pages and cookies
                // without Touch ID, so the link opens as if no private window were in front.
                if let front = currentBrowser, front.isIncognito, !front.workspace.isPractice, !front.privateLock.isLocked {
                    openLittleArc(url: url, privateWorkspace: front.workspace)
                } else {
                    openLittleArc(url: url, spaceID: spaceID)
                }
            case .space(let spaceID):
                AereMoveLog.note(.flightPaths)
                openTab(url: url, inSpace: spaceID)
            case .tab:
                openable.append(url)
            }
        }
        guard !openable.isEmpty else { return }
        // (#1401) A locked private window never takes a link (it would load, unseen, in the locked session).
        // (Learn Aere) Nor does the practice window.
        let target = currentBrowser.map { $0.privateLock.isLocked || $0.workspace.isPractice ? openBrowserControllers.last(where: { !$0.isIncognito }) : $0 }
        if let browser = target ?? nil {
            for url in openable { browser.openTab(url: url) }
            if !launchOptions.isNonIntrusiveTesting { browser.window?.makeKeyAndOrderFront(nil) }
        } else if !launchOptions.isXCTestHost {
            openBrowserWindow(urls: openable)
        }
    }

    /// http or https with a non-empty host, at most `maxExternalURLLength` characters.
    nonisolated static let maxExternalURLLength = 2_097_152  // Chrome's limit
    nonisolated static func isAcceptableExternalURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost, !host.isEmpty else {
            return false
        }
        return url.absoluteString.utf8.count <= maxExternalURLLength
    }

    /// (2026-12-11) Local files another app may hand Aere: an existing regular file whose extension is one of the
    /// web document types Info.plist declares (`CFBundleDocumentTypes`). Anything else local (`/etc/hosts`, a
    /// folder, an app, a missing file) stays refused, as before (M7 hardening).
    nonisolated static let openableLocalFileExtensions: Set<String> = [
        "html", "htm", "shtml", "xhtml", "xht", "webarchive", "svg",
    ]
    nonisolated static func isOpenableLocalFile(_ url: URL) -> Bool {
        guard url.isFileURL, openableLocalFileExtensions.contains(url.pathExtension.lowercased()) else { return false }
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
        return values?.isRegularFile == true && values?.isReadable == true
    }

    /// Air Traffic Control sent `url` to a Space: a new Today tab there, in the front browser window (which
    /// switches to the Space). A Space that has gone meanwhile falls back to Little Arc.
    func openTab(url: URL, inSpace spaceID: UUID) {
        guard let workspace, workspace.space(spaceID) != nil else {
            openLittleArc(url: url)
            return
        }
        restoreWindowsHeldForSignIn()  // (Sign-in Slip)
        if let browser = browserWindow(for: workspace) {
            if browser.currentSpaceID != spaceID { browser.switchToSpace(spaceID) }
            browser.openTab(url: url)
            if !launchOptions.isNonIntrusiveTesting { browser.window?.makeKeyAndOrderFront(nil) }
        } else if !launchOptions.isXCTestHost {
            let controller = BrowserWindowController(workspace: workspace, options: launchOptions, spaceID: spaceID)
            present(controller)
            controller.openTab(url: url)
        }
    }

    /// `interfaceStyle`: the launch argument, which wins over Settings ▸ Appearance.
    static func applyAppearance(_ interfaceStyle: String?) {
        switch interfaceStyle?.lowercased() ?? AereSettings.shared.look.rawValue {
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        default:
            NSApp.appearance = nil
        }
    }
}

/// Where a link from another app opens (Air Traffic Control decides in M6).
enum ExternalURLRoute: Equatable {
    /// A Little Arc window that promotes into `spaceID` (nil: the current Space).
    case littleArc(spaceID: UUID?)
    /// A new Today tab in that Space (its profile), in the front browser window.
    case space(UUID)
    /// A new tab in the current browser window.
    case tab
}

@MainActor
final class AereAppDelegate: NSObject, NSApplicationDelegate {
    private var observers: [NSObjectProtocol] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        let launchOptions = AereLaunchOptions.current
        // (Sign-in Slip) Before any window is restored: macOS may have launched Aere only for an app's sign-in.
        AppSignInCenter.shared.install(launchOptions: launchOptions)
        WebKitTabEngine.registerPageDefaults()
        if !launchOptions.isUITesting { WebKitTabEngine.prewarmWebProcess() }
        AereAppController.applyAppearance(launchOptions.interfaceStyle)

        guard launchOptions.isNonIntrusiveTesting else { return }

        NSApp.setActivationPolicy(.accessory)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { _ in
            MainActor.assumeIsolated { AereAppController.shared.enforceNonIntrusiveWindowState() }
        })
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                            queue: .main) { notification in
            let window = notification.object as? NSWindow
            MainActor.assumeIsolated {
                // (`configureMainWindow` itself skips other windows under the XCTest host.)
                if let window, !(window is NSPanel) { AereAppController.shared.configureMainWindow(window) }
                AereAppController.shared.enforceNonIntrusiveWindowState()
            }
        })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = AereAppController.shared
        if !controller.launchOptions.isXCTestHost { KeepWorking.shared.decideHowToComeUp() }
        if !controller.launchOptions.isXCTestHost && controller.browserControllers.isEmpty {
            // (Install 2026-12-16) Opened from the disk image, or the first launch after installing: the install card
            // comes first, and the browser starts when it goes. Not when a link that opened Aere already started it.
            let carded = !controller.hasStartedLaunch
                && InstallGreeter.startIfNeeded(options: controller.launchOptions) { controller.launch() }
            if !carded { controller.launch() }
        }
        // (2026-12-16) Chat deletes an agent still owes (Aere quit during the Undo, or the agent couldn't start), a little
        // after launch so they never slow it down.
        if !controller.launchOptions.isXCTestHost {
            ScreenHands.letGoOfLeftovers()
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated {
                AgentChatRemoval.resumeAgentDeletes()
                Task { await AgentPaneLauncher.shared.moveClaudeCodeOn() }
            } }
        }
        #if AERE_DEV
        StateDump.listen { StateDump.json(windows: controller.orderedBrowserControllers, workspace: controller.workspace) }
        VideoStatsLog.start { controller.engine.openTabs }
        #endif
        controller.enforceNonIntrusiveWindowState()
    }

    /// (Sync) Without pushes Sync still works, a few minutes later. The log says why other Macs' changes come late.
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "sync").error("no pushes: \(error.localizedDescription, privacy: .public)")
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "sync").info("pushes are on")
    }

    /// (Pages 2026-12-13) Pages with a `beforeunload` handler may ask before Aere quits ("Leave this page?").
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let controller = AereAppController.shared
        guard !controller.launchOptions.isXCTestHost else {
            // (Decisions 2026-12-13) A test pressing ⌘Q gets the answer AppKit would have; the test host never quits.
            guard let hook = Self.quitAnswersForTests else { return .terminateNow }
            // A second ⌘Q while the first is asking is refused; the first one still answers (no extra answer here).
            switch Self.askToQuit(reply: hook) {
            case .terminateNow: hook(true)
            // (Your Machines, step 3) No page had to be asked, and Aere stayed for its agents.
            case .terminateCancel where KeepWorking.shared.isAway: hook(false)
            default: break
            }
            return .terminateCancel
        }
        return Self.askToQuit { allowed in
            if !allowed { AereUpdateCenter.shared.quitWasRefused() }
            sender.reply(toApplicationShouldTerminate: allowed)
        }
    }

    /// (Your Machines, step 3) With agents at work and the setting on, Aere leaves the screen instead once every page agreed.
    private static func askToQuit(reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        guard !isPuttingWorkAway else { return .terminateCancel }  // a second ⌘Q: the first one answers
        let stays = KeepWorking.shared.staysWhenQuit
        let answer = AereAppController.shared.askPagesBeforeQuitting { allowed in
            if allowed, !stays, putWorkAway(then: { reply(true) }) { return }
            reply(allowed && !stays)
            if allowed, stays { KeepWorking.shared.goAway() }
        }
        guard answer == .terminateNow else { return answer }
        guard stays else { return putWorkAway(then: { reply(true) }) ? .terminateLater : .terminateNow }
        KeepWorking.shared.goAway()
        return .terminateCancel
    }

    /// (Basics) Running downloads are paused before Aere quits (`DownloadCenter.stopForQuit`), and what was changed in a design is saved.
    /// False with neither.
    private static func putWorkAway(then quit: @escaping @MainActor () -> Void) -> Bool {
        var left = 0
        // (Both answer later, never at once.)
        let isDone: @MainActor () -> Void = {
            left -= 1
            guard left == 0 else { return }
            isPuttingWorkAway = false
            quit()
        }
        if AereAppController.shared.engine.downloads.stopForQuit(done: isDone) { left += 1 }
        if ArtifactCanvas.saveAllForQuit(done: isDone) { left += 1 }
        isPuttingWorkAway = left > 0
        return isPuttingWorkAway
    }
    private static var isPuttingWorkAway = false

    /// (Decisions 2026-12-13) Tests only: set, a real ⌘Q under the test host asks the pages as a quit does and hands the
    /// answer here (true: Aere would quit) instead of quitting.
    static var quitAnswersForTests: (@MainActor (Bool) -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        AereAppController.shared.prepareForTermination()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let controller = AereAppController.shared
        // (Install 2026-12-16) The install card is up: the Dock icon brings it forward (the browser starts after it).
        if let card = InstallGreeter.current {
            card.window.makeKeyAndOrderFront(nil)
            return true
        }
        // (Sign-in Slip) A sign-in window open on its own counts as no window: the Dock icon brings the held ones back.
        if controller.windowsHeldForSignIn != nil, controller.browserControllers.isEmpty, !controller.launchOptions.isXCTestHost {
            controller.openBrowserWindow()
            return true
        }
        // (Your Machines, step 3) Its windows were put away while agents worked.
        if !controller.launchOptions.isXCTestHost, controller.onboarding == nil, KeepWorking.shared.comeBack() != nil { return true }
        if !flag && !controller.launchOptions.isXCTestHost {
            if let onboarding = controller.onboarding {
                onboarding.window?.makeKeyAndOrderFront(nil)
            } else if let browser = controller.openBrowserControllers.last {
                browser.window?.makeKeyAndOrderFront(nil)
            } else {
                controller.openBrowserWindow()
            }
        }
        return true
    }

    /// (2026-12-10) Spotlight results (and other activities the system area understands) open here.
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        if let page = HandoffPolicy.page(from: userActivity) {
            AereAppController.shared.handleExternalURLs([page])
            return true
        }
        return SystemServices.continueUserActivity(userActivity)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // (Round 2 2026-12-10) A web app's Dock launcher opens aere-webapp://open?id=<uuid>.
        let rest = urls.filter { !WebAppCenter.shared.handle(url: $0) }
        if !rest.isEmpty { AereAppController.shared.handleExternalURLs(rest) }
        AereAppController.shared.enforceNonIntrusiveWindowState()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        !AereAppController.shared.launchOptions.isNonIntrusiveTesting
    }
}

/// Browser commands in the menu bar. The key BrowserWindow handles the same shortcuts first (so they work
/// while a web page has focus); these make them discoverable and cover the Command Bar panel being key.
struct BrowserCommands: Commands {
    private func perform(_ shortcut: BrowserShortcut) {
        // (Basics) A Paper Plane or a web app has a page of its own in front: what it doesn't do itself (Find, Reader) isn't done
        // to a window behind it.
        if shortcut.actsOnSelectedPage, NSApp.keyWindow is LittleArcPanel || NSApp.keyWindow is WebAppWindow { return AereSound.beep() }
        // (Basics 2) No tab is pinned behind another window.
        if shortcut == .pinTab, let front = NSApp.keyWindow, !(front is BrowserWindow) { return AereSound.beep() }
        AereAppController.shared.perform(shortcut)
    }

    /// (M13b) The menu item's key: the shortcut's current binding (Settings ▸ Shortcuts), none when unbound.
    private func key(_ shortcut: BrowserShortcut) -> KeyboardShortcut? {
        ShortcutMenuModel.shared.keyboardShortcut(for: shortcut)
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            let updater = AereAppController.shared.updater
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.hasSomethingToShow)
                .help(updater.status.reason ?? "Look for a newer version of Aere Browser.")
        }
        // (Report Bug 2026-12-19) Help ▸ Report a Bug… (Aere has no help book: the system's item only searched menus).
        CommandGroup(replacing: .help) {
            Button("Learn Aere") { AereAppController.shared.showLearn() }
            Button("Five Quick Moves") { AereAppController.shared.startFiveMoves() }
            Divider()
            Button("Report a Bug…") { SystemServices.reportBug() }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { AereAppController.shared.showSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { perform(.newTab) }
                .keyboardShortcut(key(.newTab))
            // (M14) Disabled in private windows (notes are saved documents).
            Button("New Note") { perform(.newNote) }
                .keyboardShortcut(key(.newNote))
                .disabled(NotesMenuModel.shared.isIncognito)
            // (M16b) Disabled in private windows (the model never sees private tabs).
            Button("Group Today Tabs") { perform(.tidyTabs) }
                .keyboardShortcut(key(.tidyTabs))
                .disabled(NotesMenuModel.shared.isIncognito)
            Button("New Window") { AereAppController.shared.openBrowserWindow() }
                .keyboardShortcut(key(.newWindow))
            Button("New Private Window") { perform(.newIncognitoWindow) }
                .keyboardShortcut(key(.newIncognitoWindow))
            Button("New Paper Plane Window") { perform(.newLittleArc) }
                .keyboardShortcut(key(.newLittleArc))
            Button("Open Location…") { perform(.openLocation) }
                .keyboardShortcut(key(.openLocation))
            Button("Open File…") { perform(.openFile) }
                .keyboardShortcut(key(.openFile))
            // (Project Spaces, Front door) Pick a folder: a new Space where agents work on it. Not in private windows.
            Button("New Project…") { AereAppController.shared.currentBrowser?.run(.newProject) }
                .disabled(NotesMenuModel.shared.isIncognito)
            Divider()
            Button("Reopen Closed Item") { perform(.reopenClosedTab) }
                .keyboardShortcut(key(.reopenClosedTab))
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { AereAppController.shared.closeTabOrFrontWindow(keyWindow: NSApp.keyWindow) }
                .keyboardShortcut(key(.closeTab))
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut(key(.closeWindow))
            Divider()
            // (M12b)
            Button("Save Page As…") { perform(.savePageAs) }
                .keyboardShortcut(key(.savePageAs))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Export as PDF…") { AereAppController.shared.currentBrowser?.exportPDF() }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            // (Round 2 2026-12-10) Reading List (not in private windows) and web apps.
            Button("Add to Reading List") { AereAppController.shared.currentBrowser?.run(.addToReadingList) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled || NotesMenuModel.shared.isIncognito)
            Button("Add to Dock…") { AereAppController.shared.currentBrowser?.run(.addToDock) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled || NotesMenuModel.shared.isIncognito)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { perform(.print) }
                .keyboardShortcut(key(.print))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
        }
        // (M14 Capture) File ▸ Capture Region (⇧⌘2, rebindable), Capture Whole Page, and a region straight to the
        // clipboard or an Easel (no Easels in incognito windows). (2026-12-14) A region can be captured anywhere in
        // the window, page or not; only Capture Whole Page needs a page.
        CommandGroup(after: .printItem) {
            Divider()
            Button("Capture Region") { perform(.captureRegion) }
                .keyboardShortcut(key(.captureRegion))
            Button("Capture Whole Page") { AereAppController.shared.currentBrowser?.run(.captureWholePage) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Capture Region to Clipboard") { AereAppController.shared.currentBrowser?.run(.captureToClipboard) }
            Button("Capture Region to Sketchbook") { AereAppController.shared.currentBrowser?.run(.captureToEasel) }
                .disabled(NotesMenuModel.shared.isIncognito)
        }
        // (M13b) Edit ▸ Copy URL (a key Little Arc window copies its own page).
        CommandGroup(after: .pasteboard) {
            // (Basics) Without the text's look, as in every browser. The page or the field with the caret takes it.
            Button("Paste and Match Style") {
                if !NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil) { AereSound.beep() }
            }
            .keyboardShortcut("v", modifiers: [.command, .option, .shift])
            Button("Copy URL") { AereAppController.shared.copyCurrentURL() }
                .keyboardShortcut(key(.copyURL))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            // (Basics) Find stands in the Edit menu of every Mac app.
            Divider()
            Button("Find on Page…") { perform(.find) }
                .keyboardShortcut(key(.find))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Find Next") { perform(.findNext) }
                .keyboardShortcut(key(.findNext))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Find Previous") { perform(.findPrevious) }
                .keyboardShortcut(key(.findPrevious))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
        }
        CommandGroup(replacing: .sidebar) {
            Button("Toggle Sidebar") { perform(.toggleSidebar) }
                .keyboardShortcut(key(.toggleSidebar))
            Button("Go to Sidebar") { perform(.goToSidebar) }
                .keyboardShortcut(key(.goToSidebar))
            // (2026-12-13) ⌃1–⌃9 (rebindable): the Nth Space of the window, the last one for 9. A number past the
            // last Space does nothing.
            Menu("Switch to Space") {
                ForEach(1...9, id: \.self) { number in
                    Button(BrowserShortcut.selectSpace(number).menuTitle ?? "") { perform(.selectSpace(number)) }
                        .keyboardShortcut(key(.selectSpace(number)))
                }
            }
            Button("Reload Page") { perform(.reload) }
                .keyboardShortcut(key(.reload))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Reload Ignoring Cache") { perform(.hardReload) }
                .keyboardShortcut(key(.hardReload))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Stop Loading") { perform(.stop) }
                .keyboardShortcut(key(.stop))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Divider()
            // (Never disabled for want of a page: they zoom an agent chat and a Sketchbook too.)
            Button("Actual Size") { AereAppController.shared.zoomFrontWindow(.zoomReset, keyWindow: NSApp.keyWindow) }
                .keyboardShortcut(key(.zoomReset))
            Button("Zoom In") { AereAppController.shared.zoomFrontWindow(.zoomIn, keyWindow: NSApp.keyWindow) }
                .keyboardShortcut(key(.zoomIn))
            Button("Zoom Out") { AereAppController.shared.zoomFrontWindow(.zoomOut, keyWindow: NSApp.keyWindow) }
                .keyboardShortcut(key(.zoomOut))
            Divider()
            // (M12d) No shortcut: no browser has a conventional one. "Show Original" while the page in front is
            // translated.
            Button(TranslationMenuModel.shared.title) { AereAppController.shared.currentBrowser?.toggleTranslation() }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            // (M16c) ⌥⌘S (rebindable). Always listed: with AI off it opens the card that says how to turn it on.
            Button("Summarise Page") { perform(.summarisePage) }
                .keyboardShortcut(key(.summarisePage))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            // (M18 Phase 5) ⇧⌘A (rebindable). With Agents off it opens the pane that says how to turn them on; private
            // windows refuse it with a notice.
            Button("Agent Pane") { perform(.toggleAgentPane) }
                .keyboardShortcut(key(.toggleAgentPane))
            // (Project Spaces "Flip side") ⌘J (rebindable): a project Space's sidebar flips between Tabs and Agents.
            Button("Show Tabs or Agents") { perform(.flipProjectSide) }
                .keyboardShortcut(key(.flipProjectSide))
            // (Agent experience PR A) ⌥⌘P / ⌥⌘F (rebindable): a project page's panel, and its thread search.
            Button("Project Panel") { perform(.toggleProjectPanel) }
                .keyboardShortcut(key(.toggleProjectPanel))
            Button("Search Threads") { perform(.searchThreads) }
                .keyboardShortcut(key(.searchThreads))
            // (Round 2 2026-12-10) Listen to Page (pauses / resumes the page being read) and Highlights.
            Button("Listen to Page") { AereAppController.shared.currentBrowser?.run(.listenToPage) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Highlight Selection") { AereAppController.shared.currentBrowser?.run(.highlightSelection) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Show Highlights…") { AereAppController.shared.currentBrowser?.run(.showHighlights) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            // (M13a) Sidebar and layout. No shortcuts yet (the shortcut system is being rebuilt; see the M13a doc).
            Divider()
            Toggle("Sidebar on the Right", isOn: Binding(get: { LayoutMenuModel.shared.sidebarOnRight },
                                                         set: { AereSettings.shared.setSidebarOnRight($0) }))
            Button("Reset Sidebar Width") { AereSettings.shared.setSidebarWidth(SidebarWidth.default) }
                .disabled(LayoutMenuModel.shared.sidebarWidthIsDefault)
            // (Never disabled for want of a page: a note and a Sketchbook can be pinned too.)
            Button("Pin or Unpin Tab") { perform(.pinTab) }
                .keyboardShortcut(key(.pinTab))
            Button("Back to Pinned URL") { AereAppController.shared.currentBrowser?.backToPinnedURL() }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Mute or Unmute Tab") { AereAppController.shared.currentBrowser?.toggleMute() }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            // (PageLook) Turns this site to the other look, live.
            Button("Dark Appearance for This Site") {
                if let browser = AereAppController.shared.currentBrowser { _ = PageLook.toggle(in: browser) }
            }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            // (M15a) The Split View's layout.
            Divider()
            Button("Split Side by Side") { AereAppController.shared.currentBrowser?.setSplitLayout(.horizontal) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Split Stacked") { AereAppController.shared.currentBrowser?.setSplitLayout(.vertical) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Split Grid") { AereAppController.shared.currentBrowser?.setSplitLayout(.grid) }
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
        }
        CommandMenu("History") {
            Button("Back") { perform(.back) }
                .keyboardShortcut(key(.back))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            Button("Forward") { perform(.forward) }
                .keyboardShortcut(key(.forward))
                .disabled(!PageMenuModel.shared.pageActionsEnabled)
            let recent = RecentPagesMenu.shared
            if !recent.pages.isEmpty {
                Section("Recently Visited") {
                    ForEach(Array(recent.pages.enumerated()), id: \.offset) { index, page in
                        Button { recent.open(index) } label: {
                            Label {
                                Text(verbatim: page.menuTitle)
                            } icon: {
                                if let icon = recent.icon(of: page) { Image(nsImage: icon) } else { Image(systemName: "globe") }
                            }
                            // (macOS 27 hides a menu's pictures otherwise.)
                            .labelStyle(.titleAndIcon)
                        }
                    }
                }
            }
            Divider()
            Button("Show All History") { perform(.showHistory) }
                .keyboardShortcut(key(.showHistory))
            Button("Clear History…") { AereAppController.shared.currentBrowser?.showClearBrowsingData() }
        }
        CommandMenu("Tools") {
            ForEach(AppCommand.toolsMenuCommands, id: \.self) { command in
                Button(command.menuTitle) { AereAppController.shared.currentBrowser?.run(command) }
                    .disabled(!PageMenuModel.shared.pageActionsEnabled && AppCommand.selectedPageCommands.contains(command))
            }
        }
        CommandGroup(before: .windowList) {
            // (M14 Library) Window ▸ Library.
            Button("Library") { perform(.showLibrary) }
                .keyboardShortcut(key(.showLibrary))
            // (Round 2 2026-12-10) Covers every private window until Touch ID or the password unlocks them.
            Button("Lock Private Windows") { PrivateLockController.shared.lockAll(trigger: .command) }
            Divider()
            Button("Next Tab") { perform(.nextTab) }
                .keyboardShortcut(key(.nextTab))
            Button("Previous Tab") { perform(.previousTab) }
                .keyboardShortcut(key(.previousTab))
            Divider()
        }
    }
}

@main
struct Aere_BrowserApp: App {
    @NSApplicationDelegateAdaptor(AereAppDelegate.self) private var appDelegate

    init() {
        // The release script asks the finished app: macOS doesn't start one that isn't signed right. Before any data is opened.
        guard CommandLine.arguments.dropFirst() == ["--version"] else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?", build = info["CFBundleVersion"] as? String ?? "?"
        print("\(version) (\(build))\(CloudKitSyncTransport.isAvailable ? ", with Sync" : "")")
        exit(0)
    }

    var body: some Scene {
        // Browser windows are AppKit (BrowserWindowController), opened by the app delegate. SwiftUI supplies
        // the standard menu bar (App/Edit/Window/Help — Edit is what makes ⌘C/⌘V work in pages and fields)
        // and the Settings window.
        // The Settings window is AppKit-owned (`AereAppController.showSettings`); this scene only satisfies `App`.
        Settings {
            EmptyView()
        }
        .commands {
            BrowserCommands()
        }
    }
}
