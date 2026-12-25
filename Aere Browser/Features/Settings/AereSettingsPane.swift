//
//  AereSettingsPane.swift
//  Aere Browser
//
//  (Settings redesign) The pages of Settings that are plain rows: About & Updates, General, Appearance, Tabs & Spaces, Search,
//  Privacy & Security, Passwords & Addresses, Media & Downloads and Websites & Extensions. Each setting is written once in
//  `sections(of:)`, read and written through the same places as before: `AereSettings`, content blocking in the Workspace and
//  the updater. AppKit, so E2E tests can find and press everything. Which setting is where: docs/features/settings-tabs.md.
//

import AppKit
import Foundation

final class AereSettingsPaneView: SettingsFormView {
    /// Which settings a pane shows. `.all` is every setting on one page (tests host it directly); the others are the
    /// Settings window's sections, which together show each setting exactly once.
    enum Group: String, CaseIterable {
        case all, about, general, appearance, tabs, search, privacy, passwords, media, websites

        var title: String {
            switch self {
            case .all: "Settings"
            case .about: "About & Updates"
            case .general: "General"
            case .appearance: "Appearance"
            case .tabs: "Tabs & Spaces"
            case .search: "Search"
            case .privacy: "Privacy & Security"
            case .passwords: "Passwords & Addresses"
            case .media: "Media & Downloads"
            case .websites: "Websites & Extensions"
            }
        }
    }

    /// A group of rows as written down.
    typealias Section = (heading: String?, rows: [SettingsRowSpec])

    let group: Group
    private let rowSet = SettingsRowSet()
    /// What pressing "Make Aere Your Default Browser" just did (nil: not pressed).
    private var defaultBrowserAnswer: String?
    let askTemplate = SettingsAskTemplateView()
    /// The search keywords, on the Search page.
    private(set) var siteSearch: SiteSearchEditorView?
    private var observers: [NSObjectProtocol] = []

    static func versionText(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> String {
        let version = (info["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (info["CFBundleVersion"] as? String) ?? "?"
        return "Version \(version) (\(build))"
    }

    override convenience init(frame frameRect: NSRect) { self.init(frame: frameRect, group: .all) }
    convenience init(group: Group) { self.init(frame: .zero, group: group) }

    init(frame frameRect: NSRect, group: Group) {
        self.group = group
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, group == .all ? "aere.settingsPane" : "aere.settings.page.\(group.rawValue)", label: group.title)
        let sections = group == .all ? Group.allCases.filter { $0 != .all }.flatMap(sections(of:)) : sections(of: group)
        var groups = sections.map { SettingsGroupView($0.heading, $0.rows.map(rowSet.row)) }
        if group == .search {
            let editor = SiteSearchEditorView(frame: .zero)
            siteSearch = editor
            groups.append(SettingsGroupView("Search keywords", accessory: editor.restoreButton, [editor]))
        }
        setGroups(groups)
        rowSet.onChange = { [weak self] in self?.refresh() }
        observers.append(NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The height of the one-page pane (`.all`) at the window's first width.
    static let height: CGFloat = AereSettingsPaneView(group: .all).pageHeight(forWidth: AereSettingsTabsView.pageWidth) ?? 0

    override var intrinsicContentSize: NSSize { NSSize(width: 480, height: pageHeight(forWidth: 480) ?? NSView.noIntrinsicMetric) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// Reads the current values (they may have changed in onboarding or another window).
    override func refresh() {
        rowSet.refresh()
        askTemplate.refresh()
        siteSearch?.refresh()
        settingsHeightChanged()
    }

    // MARK: Controls, for tests

    private func toggle(_ name: String) -> ScribbleToggle! { rowSet.toggles["aere.settings.\(name)"] }
    var contentBlockingToggle: ScribbleToggle! { toggle("contentBlockingToggle") }
    var filterListsToggle: ScribbleToggle! { toggle("filterListsToggle") }
    var reduceMotionToggle: ScribbleToggle! { toggle("reduceMotionToggle") }
    var askDownloadsToggle: ScribbleToggle! { toggle("askDownloadLocationToggle") }
    var notificationRequestsToggle: ScribbleToggle! { toggle("notificationRequestsToggle") }
    var addressesToggle: ScribbleToggle! { toggle("addressesToggle") }
    var sidebarOnRightToggle: ScribbleToggle! { toggle("sidebarOnRightToggle") }
    var autoPiPToggle: ScribbleToggle! { toggle("autoPiPToggle") }
    var refreshRateToggle: ScribbleToggle! { toggle("refreshRateToggle") }
    var showEaselButtonToggle: ScribbleToggle! { toggle("showEaselButtonToggle") }
    var autoUpdateToggle: ScribbleToggle! { toggle("autoUpdateToggle") }
    var autoInstallToggle: ScribbleToggle! { toggle("autoInstallToggle") }
    var searchPicker: ScribbleMenuButton! { rowSet.menus["aere.settings.searchEngine"] }
    var manageExtensionsButton: ScribbleNSButton! { rowSet.buttons["aere.settings.manageExtensionsButton"] }
    var defaultBrowserButton: ScribbleNSButton! { rowSet.buttons["aere.settings.defaultBrowserButton"] }
    var buildLabel: NSTextField! { rowSet.notes["aere.settings.buildLabel"] }
    var versionLabel: NSTextField! { rowSet.notes["aere.settings.versionLabel"] }
    var autoUpdateNote: NSTextField! { rowSet.notes["aere.settings.autoUpdateNote"] }
    var filterListsNote: NSTextField! { rowSet.notes["aere.settings.filterListsNote"] }

    // MARK: The settings

    private static var settings: AereSettings { AereSettings.shared }
    private static var app: AereAppController { AereAppController.shared }
    private static func open(_ show: (BrowserWindowController) -> Void) { app.showFromSettings(show) }

    /// A switch kept in `AereSettings`.
    private func onOff(_ name: String, _ label: String, spoken: String? = nil, _ isOn: @escaping @MainActor () -> Bool,
                       _ set: @escaping @MainActor (Bool) -> Void, notes: [SettingsNote] = [], tutorial: SettingsTutorial? = nil,
                       isIndented: Bool = false, isEnabled: @escaping @MainActor () -> Bool = { true }) -> SettingsRowSpec {
        SettingsRowSpec(label: label, control: .toggle(identifier: "aere.settings.\(name)", label: spoken, isOn: isOn, set: set), notes: notes,
                        tutorial: tutorial, isIndented: isIndented, isEnabled: isEnabled)
    }

    /// A row with one button.
    private func button(_ name: String, _ label: String, _ title: String, notes: [SettingsNote] = [], tutorial: SettingsTutorial? = nil,
                        isEnabled: @escaping @MainActor () -> Bool = { true }, _ action: @escaping @MainActor () -> Void) -> SettingsRowSpec {
        SettingsRowSpec(label: label, control: .buttons([.init(identifier: "aere.settings.\(name)", title: title, isEnabled: isEnabled, action: action)]),
                        notes: notes, tutorial: tutorial)
    }

    private func note(_ name: String, _ text: String) -> SettingsNote { SettingsNote("aere.settings.\(name)") { text } }

    private func sections(of group: Group) -> [Section] {
        switch group {
        case .all: []
        case .about: aboutRows
        case .general: generalRows
        case .appearance: appearanceRows
        case .tabs: tabsRows
        case .search: searchRows
        case .privacy: privacyRows
        case .passwords: passwordsRows
        case .media: mediaRows
        case .websites: websitesRows
        }
    }

    private var aboutRows: [Section] {
        [(nil, [
            button("checkForUpdatesButton", "Aere Browser", "Check for Updates", notes: [
                SettingsNote("aere.settings.versionLabel") { Self.versionText() },
                // Which app this is: "Dev build · <bundle id>" in the Dev build, hidden in Release.
                SettingsNote("aere.settings.buildLabel") {
                    AereBuildIdentity.current.isDev ? "Dev build · \(AereBuildIdentity.current.bundleIdentifier)" : ""
                },
            ], isEnabled: { Self.app.updater.isActive }) { Self.app.updater.checkForUpdates() },
        ]),
        ("Updates", [
            onOff("autoUpdateToggle", "Check for updates automatically", { Self.app.updater.automaticallyChecksForUpdates },
                  { Self.app.updater.automaticallyChecksForUpdates = $0 },
                  // Why it is off, while this copy of Aere can't update itself.
                  notes: [SettingsNote("aere.settings.autoUpdateNote") { Self.app.updater.isActive ? "" : Self.app.updater.status.reason ?? "" }],
                  isEnabled: { Self.app.updater.isActive }),
            onOff("autoInstallToggle", "Download and install updates automatically", { Self.app.updater.automaticallyDownloadsUpdates },
                  { Self.app.updater.automaticallyDownloadsUpdates = $0 }, notes: [SettingsNote { "Installs when you quit Aere." }],
                  isEnabled: { Self.app.updater.isActive && Self.app.updater.automaticallyChecksForUpdates }),
        ]),
        ("Help make Aere better", [
            onOff("offerBugReportsToggle", "Offer to report problems to the Aere team", { Self.settings.offersBugReports },
                  { Self.settings.setOffersBugReports($0) }, notes: [note("bugReportsNote", AereSettings.bugReportsNote)]),
            button("reportBugButton", "Something not working?", "Report a Bug…") { SystemServices.reportBug() },
        ])]
    }

    private var generalRows: [Section] {
        [(nil, [
            button("defaultBrowserButton", "Default browser", "Make \(AereBuildIdentity.current.shortName) Your Default Browser", notes: [
                SettingsNote("aere.settings.defaultBrowserNote") { [weak self] in self?.defaultBrowserAnswer ?? "macOS asks you to confirm." },
            ]) { [weak self] in
                Self.app.requestDefaultBrowser()
                self?.defaultBrowserAnswer = AereBuildIdentity.current.isDev
                    ? "Asked macOS to make Aere Browser Dev the default. Confirm in its dialog."
                    : "Asked macOS to make Aere your default browser. Confirm in its dialog."
            },
            button("importButton", "Import from another browser", "Import…") { Self.app.presentOnboarding(replay: true, startAt: .importData) },
            // (Managing things) Everything a person can make has a plainly named way in from here.
            button("profilesButton", "Profiles", "Manage…", notes: [SettingsNote { "Separate sign-ins, for example for work." }]) {
                Self.open { $0.showProfilesManager() }
            },
            button("replayOnboardingButton", "Welcome tour", "Replay") { Self.app.presentOnboarding(replay: true) },
        ]),
        ("Learning Aere", [
            SettingsRowSpec(label: "Tips from Cue", control: .menu(
                identifier: "aere.settings.tipsMode", choices: TipsMode.allCases.map { ($0.rawValue, $0.label) },
                selected: { Self.settings.tipsMode.rawValue },
                set: { raw in TipsMode(rawValue: raw).map { Self.settings.setTipsMode($0) } }),
                notes: [note("tipsNote", "A card when Aere has an easier way, and a tag that shows a shortcut.")], tutorial: .cueTips),
            button("showTipsAgainButton", "Show all tips again", "Show Again", notes: [SettingsNote { "Also the ones you said Not Now to." }],
                   isEnabled: { AereTips.book.hasHistory }) { AereTips.showAllAgain() },
            button("learnAereButton", "Everything Aere can do", "Learn Aere") { Self.app.showLearn() },
        ]),
        ("Backups", [
            onOff("autoBackupToggle", "Back up Aere every day", { Self.settings.backupsAutomatic }, { Self.settings.setBackupsAutomatic($0) },
                  notes: [SettingsNote("aere.settings.backupStatusLabel") { SystemServices.backupStatusText }]),
            SettingsRowSpec(label: "Your backups", control: .buttons([
                .init(identifier: "aere.settings.backupNowButton", title: "Back Up Now") { SystemServices.backUpNow() },
                .init(identifier: "aere.settings.restoreBackupButton", title: "Show All…") { SystemServices.showRestoreBackups() },
            ])),
        ]),
        ("With your Mac and other devices", [
            onOff("handoffToggle", "Allow Handoff with your other devices", { Self.settings.handoffEnabled }, { Self.settings.setHandoffEnabled($0) },
                  tutorial: .handoff),
            onOff("spotlightToggle", "Show pinned tabs, Favorites and Notes in Spotlight", { Self.settings.spotlightEnabled },
                  { Self.settings.setSpotlightEnabled($0) }, tutorial: .spotlight),
            onOff("spotlightOpenTabsToggle", "Include open tabs", { Self.settings.spotlightIncludesOpenTabs },
                  { Self.settings.setSpotlightIncludesOpenTabs($0) }, isIndented: true, isEnabled: { Self.settings.spotlightEnabled }),
        ])]
    }

    private var appearanceRows: [Section] {
        [("Light and dark", [
            SettingsRowSpec(label: "Look", control: .menu(
                identifier: "aere.settings.look", choices: AereLook.allCases.map { ($0.rawValue, $0.label) },
                selected: { Self.settings.look.rawValue }, set: { raw in AereLook(rawValue: raw).map { Self.settings.look = $0 } })),
            onOff("websitesMatchLookToggle", "Websites match", { Self.settings.websitesMatchLook }, { Self.settings.websitesMatchLook = $0 }),
        ]),
        ("Sidebar", [
            SettingsRowSpec(label: "Position", control: .sides(identifier: "aere.settings.sidebarOnRightToggle", label: "Show the sidebar on the right",
                                                               isOn: { Self.settings.sidebarOnRight }, set: { Self.settings.setSidebarOnRight($0) }),
                            tutorial: .sidebarSide),
            // The same change as View ▸ Reset Sidebar Width.
            button("resetSidebarWidthButton", "Sidebar width", "Reset", notes: [SettingsNote { "Drag the sidebar’s edge to change it." }],
                   isEnabled: { Self.settings.sidebarWidth != SidebarWidth.default }) { Self.settings.setSidebarWidth(SidebarWidth.default) },
            onOff("showEaselButtonToggle", "Show New Sketchbook button in the sidebar", { Self.settings.showsEaselButton },
                  { Self.settings.setShowsEaselButton($0) }),
        ]),
        ("Motion", [
            onOff("reduceMotionToggle", "Always reduce motion", { Self.settings.alwaysReduceMotion }, { Self.settings.setAlwaysReduceMotion($0) },
                  tutorial: .reduceMotion),
            onOff("refreshRateToggle", "Smoother scrolling on 120 Hz displays", spoken: "Match the display's refresh rate (up to 120 Hz)",
                  { Self.settings.matchDisplayRefreshRate }, { Self.settings.setMatchDisplayRefreshRate($0) }, tutorial: .smoothScrolling),
        ])]
    }

    private var tabsRows: [Section] {
        [("Tabs you’re not using", [
            SettingsRowSpec(label: "Archive Today tabs after", control: .menu(
                identifier: "aere.settings.archiveTodayAfter", choices: TodayArchiveAfter.allCases.map { ($0.rawValue, $0.label) },
                selected: { Self.settings.todayArchiveAfter.rawValue },
                set: { raw in TodayArchiveAfter(rawValue: raw).map { Self.settings.setTodayArchiveAfter($0) } }), tutorial: .archive),
            SettingsRowSpec(label: "Put unused tabs to sleep", control: .menu(
                identifier: "aere.settings.tabSleep", choices: TabSleepPace.allCases.map { ($0.rawValue, $0.label) },
                selected: { Self.settings.tabSleepPace.rawValue },
                set: { raw in TabSleepPace(rawValue: raw).map { Self.settings.setTabSleepPace($0) } }),
                notes: [note("tabSleepNote", AereSettings.tabSleepNote), note("tabSleepKeptNote", AereSettings.tabSleepKeptNote)], tutorial: .tabSleep),
        ]),
        ("Links from other apps", [
            button("flightPathsButton", "Flight Paths", "Edit…", notes: [SettingsNote { "Choose which Space each site opens in." }],
                   tutorial: .flightPaths) { Self.open { $0.showAirTrafficControl() } },
        ]),
        ("Reading List", [
            onOff("readingListRemoveAfterReadingToggle", "Remove Reading List items after reading", { Self.settings.readingListRemovesAfterReading },
                  { Self.settings.setReadingListRemovesAfterReading($0) }),
        ])]
    }

    private var searchRows: [Section] {
        [(nil, [
            SettingsRowSpec(label: "Search with", control: .menu(
                identifier: "aere.settings.searchEngine", choices: SearchEngine.allCases.map { ($0.rawValue, $0.displayName) },
                selected: { Self.settings.searchEngine.rawValue },
                set: { raw in SearchEngine(rawValue: raw).map { Self.settings.setSearchEngine($0) } })),
            onOff("searchSuggestionsToggle", "Show search suggestions as you type", { Self.settings.searchSuggestionsEnabled },
                  { Self.settings.setSearchSuggestionsEnabled($0) },
                  notes: [SettingsNote("aere.settings.searchSuggestionsNote") { Self.settings.searchSuggestionsExplanation }], tutorial: .searchSuggestions),
            // (M16d) A website of the person's choice, not on-device AI.
            SettingsRowSpec(label: "Ask AI with", control: .menu(
                identifier: "aere.settings.ai.askProvider", choices: AskProvider.allCases.map { ($0.rawValue, $0.title) },
                selected: { Self.settings.askProvider.rawValue },
                set: { raw in AskProvider(rawValue: raw).map { Self.settings.setAskProvider($0) } }),
                notes: [note("ai.askNote", "Not on-device AI: an “Ask” row in the Command Bar opens this site in a new tab with only the question you typed, when you pick it. Works even when on-device AI is off.")],
                detail: askTemplate),
        ])]
    }

    private var privacyRows: [Section] {
        func blocking() -> ContentBlockingSettings? { Self.app.workspace?.contentBlocking }
        return [("Keep out", [
            onOff("contentBlockingToggle", "Block ads and trackers in every Space", spoken: "Block ads and trackers", {
                guard let workspace = Self.app.workspace, let blocking = workspace.contentBlocking else { return false }
                return workspace.spaces.allSatisfy { blocking.isEnabled(inSpace: $0.id) }
            }, { on in
                guard let workspace = Self.app.workspace else { return }
                workspace.contentBlocking?.setEnabledEverywhere(on, spaces: workspace.spaces.map(\.id))
            }, tutorial: .adBlocking, isEnabled: { blocking() != nil }),
            // (M9) EasyList and EasyPrivacy.
            onOff("filterListsToggle", "Use extra ad and tracker lists", { blocking()?.filterListsEnabled ?? false },
                  { blocking()?.setFilterListsEnabled($0) }, notes: [
                      note("filterListsNote", "Blocks more ads and trackers using well-known public lists, such as EasyList, kept up to date automatically."),
                  ], isIndented: true, isEnabled: { blocking() != nil }),
            onOff("cookieBannersToggle", "Reject cookie banners", { Self.settings.cookieBannerRejectionEnabled },
                  { Self.settings.cookieBannerRejectionEnabled = $0 }, tutorial: .cookieBanners),
            onOff("linkCleaningToggle", "Remove tracking from links", { Self.settings.linkCleaningEnabled },
                  { Self.settings.linkCleaningEnabled = $0 }, tutorial: .cleanLinks),
            button("filterListsButton", "Filter lists", "Manage…") { Self.open { $0.showContentBlocking() } },
        ]),
        ("Stay safe", [
            onOff("httpsUpgradeToggle", "Upgrade connections to HTTPS", { Self.settings.httpsUpgradeEnabled }, { Self.settings.httpsUpgradeEnabled = $0 }),
            onOff("privateLockToggle", AereSettings.privateLockLabel, { Self.settings.privateLockEnabled }, { Self.settings.setPrivateLockEnabled($0) },
                  tutorial: .privateLock),
        ])]
    }

    static let passkeysNote = "Not supported in Aere yet, and neither are security keys. A browser needs Apple’s approval for them, and Aere has "
        + "asked for it. Until then, sign in with your password or another way the site offers."

    private var passwordsRows: [Section] {
        [("Passwords", [
            button("passwordsButton", "Saved passwords", "Open…") { Self.open { $0.showPasswords() } },
            button("neverSavedButton", "Sites that never save", "Show…") { Self.open { $0.showPasswords(atNeverSaved: true) } },
            onOff("passwordsCheckCompromisedToggle", "Check saved passwords against known data breaches", { Self.settings.passwordsCheckCompromised },
                  { Self.settings.passwordsCheckCompromised = $0 }),
            // (2026-12-22, Sanskar's ask) Goes when Apple grants `com.apple.developer.web-browser.public-key-credential` (docs/roadmap.md).
            SettingsRowSpec(label: "Passkeys", control: .none(identifier: "aere.settings.passkeys"), notes: [note("passkeysNote", Self.passkeysNote)]),
        ]),
        ("Addresses", [
            onOff("addressesToggle", "Offer to save and fill addresses", { Self.settings.offersAddresses }, { Self.settings.setOffersAddresses($0) }),
            button("addressesButton", "Saved addresses", "Open…") { Self.open { $0.showAddresses() } },
        ])]
    }

    private var mediaRows: [Section] {
        [("Video and sound", [
            onOff("autoPiPToggle", "Keep a playing video in a floating window when you switch tabs", spoken: "Picture in picture when you leave a playing video",
                  { Self.settings.autoPictureInPicture }, { Self.settings.setAutoPictureInPicture($0) }, tutorial: .floatingVideo),
            SettingsRowSpec(label: "Auto-play", control: .menu(
                identifier: "aere.settings.autoplay", choices: AutoplayPolicy.allCases.map { ($0.rawValue, $0.label) },
                selected: { Self.settings.autoplayDefault.rawValue },
                set: { raw in AutoplayPolicy(rawValue: raw).map { Self.settings.autoplayDefault = $0 } }),
                notes: [note("autoplayNote", "Sites with their own answer keep it.")]),
        ]),
        ("Downloads", [
            onOff("askDownloadLocationToggle", "Ask where to save each download", { Self.settings.askWhereToSaveDownloads },
                  { Self.settings.setAskWhereToSaveDownloads($0) }),
        ])]
    }

    private var websitesRows: [Section] {
        [("Every website", [
            onOff("notificationRequestsToggle", "Allow websites to ask to send notifications", { Self.settings.allowsNotificationRequests },
                  { Self.settings.setAllowsNotificationRequests($0) }),
            button("alwaysTranslateButton", "Always-translated languages", "Edit…") { Self.open { $0.presentCard(AlwaysTranslateCard(), .centered) } },
            onOff("devModeToggle", "Show a developer bar on sites running on this Mac", { Self.settings.devModeEnabled },
                  { Self.settings.setDevModeEnabled($0) },
                  notes: [note("devModeNote", "Sites on this Mac, like localhost, get a bar with quick tools: Web Inspector, Reload, Capture.")],
                  tutorial: .developerBar),
        ]),
        ("Site by site", [
            button("allWebsitesButton", "All websites", "Show All…", notes: [SettingsNote { "What each site may do, and the data it keeps." }]) { [weak self] in
                self?.enclosing(AereSettingsTabsView.self)?.select("websiteList")
            },
        ]),
        ("Add-ons", [
            button("manageExtensionsButton", "Extensions", "Manage…",
                   notes: [note("manageExtensionsNote", "Turn extensions on or off, or remove them.")]) { Self.app.showExtensionsManager() },
            button("manageWebAppsButton", "Web apps", "Manage…") { Self.open { $0.showWebApps() } },
        ])]
    }
}

/// The address of a site of the person's own for "Ask AI with ▸ Custom…", and what is wrong with it. Empty for the others.
final class SettingsAskTemplateView: FlippedDrawnView, SettingsMeasured, NSTextFieldDelegate {
    let box = ScribbleFieldBox(identifier: "aere.settings.ai.askCustomTemplate", placeholder: "https://example.com/chat?q=%s")
    let problemLabel = SettingsText.wrapping(ScribbleLabels.body("", size: 12, swatch: .accent))

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(problemLabel, "aere.settings.ai.askProblem")
        problemLabel.setAccessibilityElement(true)
        box.field.delegate = self
        [box, problemLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func refresh() {
        let settings = AereSettings.shared, isCustom = settings.askProvider == .custom
        box.isHidden = !isCustom
        if box.field.currentEditor() == nil { box.field.stringValue = settings.askCustomTemplate }
        if !isCustom { problemLabel.stringValue = "" }
        problemLabel.isHidden = problemLabel.stringValue.isEmpty
    }

    func controlTextDidEndEditing(_ obj: Notification) { commit() }

    /// Saves the custom address when valid; otherwise says why and keeps the old one.
    func commit() {
        let problem = AereSettings.shared.setAskCustomTemplate(box.field.stringValue)
        problemLabel.stringValue = problem.map { "That address won't work: \($0.message)" } ?? ""
        problemLabel.setAccessibilityValue(problemLabel.stringValue)
        problemLabel.isHidden = problem == nil
        settingsHeightChanged()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !box.isHidden else { return 0 }
        let problem = SettingsText.height(problemLabel, width)
        return 38 + (problem > 0 ? 4 + problem : 0)
    }

    override func layout() {
        super.layout()
        box.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 38)
        problemLabel.frame = NSRect(x: 0, y: 42, width: bounds.width, height: SettingsText.height(problemLabel, bounds.width))
    }
}
