//
//  AereSettings.swift
//  Aere Browser
//
//  (M8) App-wide preferences that are not workspace data: whether onboarding has been finished, the search
//  engine, "always reduce motion", (M12b) "ask where to save each download" and (M12d) the translation target
//  language and the "always translate" languages. They live in UserDefaults — under `--ui-testing` that is the
//  isolated `<bundle id>.uitest.<id>` suite, so tests never touch the user's real preferences.
//  Workspace data chosen during onboarding (Space name and colour, profile name, content blocking) goes
//  through `Workspace` and the SQLite store like every other workspace change.
//
//  Every change posts `didChangeNotification`; the Settings pane and open Command Bars read the new value.
//

import AppKit
import Foundation

/// The search engines a user can choose during onboarding or in Settings.
nonisolated enum SearchEngine: String, CaseIterable, Codable, Sendable, Identifiable {
    case google, duckDuckGo, bing, kagi, ecosia, brave

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .bing: "Bing"
        case .kagi: "Kagi"
        case .ecosia: "Ecosia"
        case .brave: "Brave Search"
        }
    }

    /// The search URL with `%s` where the (encoded) query goes.
    var template: String {
        switch self {
        case .google: "https://www.google.com/search?q=%s"
        case .duckDuckGo: "https://duckduckgo.com/?q=%s"
        case .bing: "https://www.bing.com/search?q=%s"
        case .kagi: "https://kagi.com/search?q=%s"
        case .ecosia: "https://www.ecosia.org/search?q=%s"
        case .brave: "https://search.brave.com/search?q=%s"
        }
    }

    /// The engine a search URL or host belongs to (used when importing another browser's default engine).
    static func matching(host: String?) -> SearchEngine? {
        guard let host = host?.lowercased() else { return nil }
        if host.hasSuffix("duckduckgo.com") { return .duckDuckGo }
        if host == "search.brave.com" { return .brave }
        if host.hasSuffix("bing.com") { return .bing }
        if host.hasSuffix("kagi.com") { return .kagi }
        if host.hasSuffix("ecosia.org") { return .ecosia }
        if host.hasSuffix("google.com") || host.contains("google.") { return .google }
        return nil
    }
}

@MainActor
final class AereSettings {
    static let didChangeNotification = Notification.Name("AereSettingsDidChange")

    static let onboardingCompletedKey = "aere.onboarding.completed"
    static let onboardingPendingKey = "aere.onboarding.pending"
    /// (First Ink) Set once the first-launch overlay has played, so it never plays twice.
    static let firstInkShownKey = "aere.firstInk.shown"
    static let searchEngineKey = "aere.searchEngine"
    static let alwaysReduceMotionKey = "aere.reduceMotion.always"
    /// (M12b) "Ask where to save each download".
    static let askWhereToSaveDownloadsKey = "aere.downloads.askWhereToSave"
    /// (M12d) The language pages are translated into (unset: the user's preferred language).
    static let translationTargetKey = "aere.translation.target"
    /// (M12d) Languages whose pages are translated as soon as they load ("Always translate French").
    static let alwaysTranslateKey = "aere.translation.alwaysTranslate"
    /// (M12e) "Allow websites to ask to send notifications" (absent = on).
    static let allowNotificationRequestsKey = "aere.notifications.allowRequests"
    /// (M12f) "Offer to save and fill addresses" (absent = on).
    static let offerAddressesKey = "aere.addresses.offer"
    /// (M13b) "Picture in picture when you switch away from a playing video" (absent = on, except under the XCTest
    /// host, where absent = off so older media tests keep their manual PiP; the auto-PiP tests turn it on).
    static let autoPictureInPictureKey = "aere.media.autoPictureInPicture"
    /// (M17 pass 2) "Match the display's refresh rate (up to 120 Hz)" (absent = on): pages render at the display's
    /// full rate instead of WebKit's default of about 60 fps.
    static let matchDisplayRefreshRateKey = "aere.rendering.matchDisplayRefreshRate"
    /// "Show New Easel button in the sidebar" (absent = on). Off hides the glyph beside Today; New Easel stays in the
    /// Command Bar and the menus.
    static let showEaselButtonKey = "aere.sidebar.showEaselButton"

    /// The Settings window's selected tab (`AereSettingsTabsView.pages` ids); absent or unknown = General.
    static let selectedSettingsTabKey = "aere.settings.selectedTab"

    /// The settings of the current launch (or test session). Rebuilt by `reload(for:)` whenever a test session
    /// starts with a different isolated defaults suite.
    private(set) static var shared = AereSettings(options: AereLaunchOptions.current)

    static func reload(for options: AereLaunchOptions) {
        shared = AereSettings(options: options)
        // (M13b) The menu bar shows this launch's (or test session's) key bindings.
        ShortcutMenuModel.shared.bindingsDidChange()
    }

    let defaults: UserDefaults
    /// `AERE_SEARCH_URL_TEMPLATE` (tests point searches at the fixture server); wins over the chosen engine.
    private let searchTemplateOverride: String?

    private(set) var onboardingCompleted: Bool
    /// First-run onboarding was shown but not finished (the app quit during it): it shows again next launch.
    private(set) var onboardingPending: Bool
    private(set) var searchEngine: SearchEngine
    private(set) var alwaysReduceMotion: Bool
    /// (M12b) Off (the default): downloads go straight to the Downloads folder.
    private(set) var askWhereToSaveDownloads: Bool
    /// (M12d) Nil = the preferred language (`PageTranslationManager.preferredLanguage`).
    private(set) var translationTarget: String?
    /// (M12d) Normalised language codes.
    private(set) var alwaysTranslateLanguages: Set<String>
    /// (M12e) On (the default): sites may ask. Off: every request is denied without asking; sites already allowed
    /// keep their answer.
    private(set) var allowsNotificationRequests: Bool
    /// (M12f) On (the default): address fields get suggestions and submitted addresses are offered for saving.
    /// Off: neither; saved addresses stay and the Addresses card still edits them.
    private(set) var offersAddresses: Bool
    /// (M13b) Auto picture-in-picture (see `autoPictureInPictureKey`).
    private(set) var autoPictureInPicture: Bool
    /// (M17 pass 2) See `matchDisplayRefreshRateKey`.
    private(set) var matchDisplayRefreshRate: Bool
    /// See `showEaselButtonKey`.
    private(set) var showsEaselButton: Bool
    /// The removed compact-mode setting was on when this launch started (its key is removed at once, so only this
    /// launch's windows open collapsed).
    let legacyCompactModeWasOn: Bool
    /// (M13b) Custom keyboard shortcuts (Settings ▸ Shortcuts).
    private(set) lazy var shortcuts = ShortcutBindings(defaults: defaults)
    /// (M13b) Command Bar site search keywords (Settings ▸ Search).
    private(set) lazy var siteSearch = SiteSearchSettings(defaults: defaults)

    init(options: AereLaunchOptions) {
        defaults = options.isolatedUserDefaults
        searchTemplateOverride = options.searchURLTemplate
        onboardingCompleted = defaults.bool(forKey: Self.onboardingCompletedKey)
        onboardingPending = defaults.bool(forKey: Self.onboardingPendingKey)
        searchEngine = defaults.string(forKey: Self.searchEngineKey).flatMap(SearchEngine.init(rawValue:)) ?? .google
        alwaysReduceMotion = defaults.bool(forKey: Self.alwaysReduceMotionKey)
        askWhereToSaveDownloads = defaults.bool(forKey: Self.askWhereToSaveDownloadsKey)
        translationTarget = TranslationLanguage.normalized(defaults.string(forKey: Self.translationTargetKey))
        alwaysTranslateLanguages = Set((defaults.stringArray(forKey: Self.alwaysTranslateKey) ?? [])
            .prefix(64).compactMap(TranslationLanguage.normalized))
        allowsNotificationRequests = defaults.object(forKey: Self.allowNotificationRequestsKey) as? Bool ?? true
        offersAddresses = defaults.object(forKey: Self.offerAddressesKey) as? Bool ?? true
        autoPictureInPicture = defaults.object(forKey: Self.autoPictureInPictureKey) as? Bool ?? !options.isXCTestHost
        matchDisplayRefreshRate = defaults.object(forKey: Self.matchDisplayRefreshRateKey) as? Bool ?? true
        showsEaselButton = defaults.object(forKey: Self.showEaselButtonKey) as? Bool ?? true
        legacyCompactModeWasOn = defaults.bool(forKey: Self.legacyCompactModeKey)
        defaults.removeObject(forKey: Self.legacyCompactModeKey)
    }

    func setShowsEaselButton(_ on: Bool) {
        guard on != showsEaselButton else { return }
        showsEaselButton = on
        defaults.set(on, forKey: Self.showEaselButtonKey)
        changed()
    }

    /// The template the Command Bar and Little Arc search with.
    var searchTemplate: String { searchTemplateOverride ?? searchEngine.template }

    func setOnboardingCompleted(_ completed: Bool) {
        if completed { setOnboardingPending(false) }
        guard completed != onboardingCompleted else { return }
        onboardingCompleted = completed
        defaults.set(completed, forKey: Self.onboardingCompletedKey)
        changed()
    }

    func setOnboardingPending(_ pending: Bool) {
        guard pending != onboardingPending else { return }
        onboardingPending = pending
        defaults.set(pending, forKey: Self.onboardingPendingKey)
    }

    /// (First Ink) Whether the first-launch overlay has already played on this Mac.
    var firstInkShown: Bool { defaults.bool(forKey: Self.firstInkShownKey) }

    func markFirstInkShown() { defaults.set(true, forKey: Self.firstInkShownKey) }

    /// The first-launch rule: onboarding appears when it was never finished and this is a fresh install (no
    /// database yet) or it was interrupted. Existing users (a database from before M8) aren't interrupted;
    /// they can replay it from the Command Bar or Settings.
    func shouldShowOnboarding(databaseExisted: Bool) -> Bool {
        !onboardingCompleted && (!databaseExisted || onboardingPending)
    }

    func setSearchEngine(_ engine: SearchEngine) {
        guard engine != searchEngine else { return }
        searchEngine = engine
        defaults.set(engine.rawValue, forKey: Self.searchEngineKey)
        changed()
    }

    func setAlwaysReduceMotion(_ on: Bool) {
        guard on != alwaysReduceMotion else { return }
        alwaysReduceMotion = on
        defaults.set(on, forKey: Self.alwaysReduceMotionKey)
        changed()
    }

    func setAskWhereToSaveDownloads(_ on: Bool) {
        guard on != askWhereToSaveDownloads else { return }
        askWhereToSaveDownloads = on
        defaults.set(on, forKey: Self.askWhereToSaveDownloadsKey)
        changed()
    }

    /// (M12d) Never called from incognito windows (they record nothing).
    func setTranslationTarget(_ language: String?) {
        let language = TranslationLanguage.normalized(language)
        guard language != translationTarget else { return }
        translationTarget = language
        if let language {
            defaults.set(language, forKey: Self.translationTargetKey)
        } else {
            defaults.removeObject(forKey: Self.translationTargetKey)
        }
        changed()
    }

    /// (M12d) "Always translate <language>" on or off. Never called from incognito windows.
    func setAlwaysTranslate(_ language: String, _ on: Bool) {
        guard let language = TranslationLanguage.normalized(language),
              on != alwaysTranslateLanguages.contains(language) else { return }
        if on { alwaysTranslateLanguages.insert(language) } else { alwaysTranslateLanguages.remove(language) }
        defaults.set(alwaysTranslateLanguages.sorted(), forKey: Self.alwaysTranslateKey)
        changed()
    }

    func setAllowsNotificationRequests(_ on: Bool) {
        guard on != allowsNotificationRequests else { return }
        allowsNotificationRequests = on
        defaults.set(on, forKey: Self.allowNotificationRequestsKey)
        changed()
    }

    func setOffersAddresses(_ on: Bool) {
        guard on != offersAddresses else { return }
        offersAddresses = on
        defaults.set(on, forKey: Self.offerAddressesKey)
        changed()
    }

    func setAutoPictureInPicture(_ on: Bool) {
        guard on != autoPictureInPicture else { return }
        autoPictureInPicture = on
        defaults.set(on, forKey: Self.autoPictureInPictureKey)
        changed()
    }

    func setMatchDisplayRefreshRate(_ on: Bool) {
        guard on != matchDisplayRefreshRate else { return }
        matchDisplayRefreshRate = on
        defaults.set(on, forKey: Self.matchDisplayRefreshRateKey)
        changed()
    }

    /// The section the Settings window opens on: the stored one when it is known, else General.
    var selectedSettingsTab: String {
        guard let stored = defaults.string(forKey: Self.selectedSettingsTabKey) else { return Self.firstSettingsTab }
        // (Settings redesign) Two sections were called something else.
        let id = ["browsing": "tabs", "siteSearch": "search"][stored] ?? stored
        return AereSettingsTabsView.pages.contains { $0.id == id } ? id : Self.firstSettingsTab
    }

    static let firstSettingsTab = "general"

    /// Remembers the tab (unknown ids are ignored). Not announced: the window that changed it already shows it.
    func setSelectedSettingsTab(_ id: String) {
        guard AereSettingsTabsView.pages.contains(where: { $0.id == id }) else { return }
        defaults.set(id, forKey: Self.selectedSettingsTabKey)
    }

    /// The size the person last gave the Settings window (its width and height).
    static let settingsWindowSizeKey = "aere.settings.windowSize"

    var settingsWindowSize: NSSize? {
        guard let sides = defaults.array(forKey: Self.settingsWindowSizeKey) as? [Double], sides.count == 2,
              sides.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        return NSSize(width: sides[0], height: sides[1])
    }

    func setSettingsWindowSize(_ size: NSSize) {
        defaults.set([Double(size.width), Double(size.height)], forKey: Self.settingsWindowSizeKey)
    }

    /// (M14 Library) The section the Library card opens on (`LibrarySection.rawValue`; the card ignores unknown values).
    static let librarySectionKey = "aere.library.section"

    var librarySection: String? { defaults.string(forKey: Self.librarySectionKey) }

    func setLibrarySection(_ id: String) {
        defaults.set(id, forKey: Self.librarySectionKey)
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
