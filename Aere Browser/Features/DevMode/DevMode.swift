//
//  DevMode.swift
//  Aere Browser
//
//  (2026-12-10) Developer mode, after Arc's Dev Tabs. A page is a "developer page" when its host is a local one
//  (localhost, 127.0.0.1, [::1], *.localhost, *.test: names that only ever mean this machine or a name the person
//  made up for a project), or when the person turned it on for that site. A developer page makes the address pill
//  show where the page really is: host:port and the path and query (never the scheme, credentials or fragment),
//  and a bar under the pill with the port and four quick actions (Web Inspector, Reload Ignoring Cache, Capture,
//  Copy URL). The person can also turn it OFF for a local site, or ON for any other.
//
//  Answers are per profile and per origin (scheme://host:port), kept in the launch's defaults as JSON under
//  `aere.devMode.sites` (only overrides of the automatic rule are stored). Incognito windows follow the same rule
//  but never write their answers anywhere: they live in memory until the window closes (what a private window visited
//  must not be left on disk). The global switch `aere.devMode.enabled` (default on) turns the whole feature off.
//

import AppKit
import Foundation
import WebKit

enum DevMode {
    /// Whether `host` (as `URL.host` gives it, any case, with or without brackets) is a local development name.
    nonisolated static func isAutomaticHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" { return true }
        return host.hasSuffix(".localhost") || host.hasSuffix(".test")
    }

    nonisolated static func isAutomatic(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false) else { return false }
        return isAutomaticHost(host)
    }

    /// `host:port` as the pill's host part (brackets around an IPv6 literal; the port only when the address has one).
    nonisolated static func hostAndPort(of url: URL?) -> String {
        guard let url, let host = url.host(percentEncoded: false), !host.isEmpty else { return "" }
        let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return url.port.map { "\(name):\($0)" } ?? name
    }

    /// What follows the host in the pill: the path and query (the fragment and credentials are never shown). Capped.
    nonisolated static func pathAndQuery(of url: URL?) -> String {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        var text = components.percentEncodedPath
        if let query = components.percentEncodedQuery, !query.isEmpty { text += "?" + query }
        return text == "/" ? "" : String(text.prefix(240))
    }

    /// The explicit port of the address (the badge shows nothing for a default one).
    nonisolated static func port(of url: URL?) -> Int? { url?.port }

    /// The origin key the answers are stored under (`Workspace.origin(of:)`).
    nonisolated static func origin(of url: URL?) -> String? { Workspace.origin(of: url) }

    /// (Follow-up, #1142) Under the XCTest host / `--ui-testing` the automatic rule is off unless a test turns it on
    /// here: the suite's fixture pages are all on 127.0.0.1 / localhost, and older tests read the pill's ordinary
    /// face (host only). The person's answers and the global switch still apply. The real app is unchanged
    /// (automatic for local pages). Reset to false in tearDown.
    nonisolated(unsafe) static var automaticUnderTests = false

    /// Whether the automatic rule applies in this process.
    @MainActor
    static var automaticRuleApplies: Bool {
        let options = AereLaunchOptions.current
        return !(options.isXCTestHost || options.isUITesting) || automaticUnderTests
    }

    /// The automatic rule as it applies now (`isAutomatic`, gated by `automaticRuleApplies`).
    @MainActor
    static func isAutomaticNow(_ url: URL?) -> Bool { automaticRuleApplies && isAutomatic(url) }

    /// Answers kept in memory only: incognito profiles'. Profile id → origin → on / off.
    nonisolated(unsafe) static var sessionAnswers: [UUID: [String: Bool]] = [:]

    /// A closed incognito window's answers go with it (each private window has its own profile id; the table must not
    /// grow with every private window ever opened).
    nonisolated static func forgetSession(profileID: UUID) { sessionAnswers[profileID] = nil }

    /// Whether `url` is a developer page for `profileID`: the global switch, then the person's answer for the
    /// origin, else the automatic rule.
    @MainActor
    static func isActive(url: URL?, profileID: UUID, isIncognito: Bool, settings: AereSettings? = nil) -> Bool {
        let settings = settings ?? AereSettings.shared
        guard settings.devModeEnabled, let origin = origin(of: url) else { return false }
        let answer = isIncognito ? sessionAnswers[profileID]?[origin] : settings.devModeAnswer(profileID: profileID, origin: origin)
        return answer ?? isAutomaticNow(url)
    }

    /// Sets the person's answer so that `url` is (or isn't) a developer page. An answer equal to the automatic rule
    /// is not stored (the entry is removed), so "off" on a local site and "on" later leaves nothing behind.
    @MainActor
    static func set(_ on: Bool, url: URL?, profileID: UUID, isIncognito: Bool, settings: AereSettings? = nil) {
        let settings = settings ?? AereSettings.shared
        guard let origin = origin(of: url) else { return }
        let answer: Bool? = on == isAutomaticNow(url) ? nil : on
        if isIncognito {
            sessionAnswers[profileID, default: [:]][origin] = answer
            if sessionAnswers[profileID]?.isEmpty == true { sessionAnswers[profileID] = nil }
            NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: settings)
        } else {
            settings.setDevModeAnswer(answer, profileID: profileID, origin: origin)
        }
    }
}

extension AereSettings {
    static let devModeEnabledKey = "aere.devMode.enabled"
    static let devModeSitesKey = "aere.devMode.sites"
    /// The most answers kept per profile (a page can't grow the list by visiting).
    static let devModeMaxAnswers = 500

    /// Settings ▸ Websites & Extensions "Show a developer bar on sites running on this Mac" (default on).
    var devModeEnabled: Bool {
        defaults.object(forKey: Self.devModeEnabledKey) as? Bool ?? true
    }

    func setDevModeEnabled(_ on: Bool) {
        guard on != devModeEnabled else { return }
        defaults.set(on, forKey: Self.devModeEnabledKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private var devModeTable: [String: [String: Bool]] {
        guard let data = defaults.data(forKey: Self.devModeSitesKey),
              let decoded = try? JSONDecoder().decode([String: [String: Bool]].self, from: data) else { return [:] }
        return decoded
    }

    func devModeAnswer(profileID: UUID, origin: String) -> Bool? {
        devModeTable[profileID.uuidString]?[origin]
    }

    /// Every origin the person answered for `profileID` (tests, Settings).
    func devModeAnswers(profileID: UUID) -> [String: Bool] {
        devModeTable[profileID.uuidString] ?? [:]
    }

    /// A deleted profile's answers go with it: they name sites it visited.
    func forgetDevModeAnswers(profileID: UUID) {
        var table = devModeTable
        guard table.removeValue(forKey: profileID.uuidString) != nil else { return }
        storeDevMode(table)
    }

    /// Stores (or, with nil, removes) the answer for `origin`. A full list refuses a new origin.
    func setDevModeAnswer(_ answer: Bool?, profileID: UUID, origin: String) {
        var table = devModeTable
        var sites = table[profileID.uuidString] ?? [:]
        if sites[origin] == answer { return }
        if let answer {
            guard sites[origin] != nil || sites.count < Self.devModeMaxAnswers else { return }
            sites[origin] = answer
        } else {
            sites[origin] = nil
        }
        table[profileID.uuidString] = sites.isEmpty ? nil : sites
        storeDevMode(table)
    }

    private func storeDevMode(_ table: [String: [String: Bool]]) {
        if table.isEmpty {
            defaults.removeObject(forKey: Self.devModeSitesKey)
        } else if let data = try? JSONEncoder().encode(table) {
            defaults.set(data, forKey: Self.devModeSitesKey)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

/// Per-window developer-mode state and counters tests read.
@MainActor
final class DevModeWindowState {
    private(set) var isActive = false
    /// Quick actions pressed, by name ("inspector", "hardReload", "capture", "copyURL").
    var pressed: [String: Int] = [:]
    /// Reloads that skipped the cache (`WKWebView.reloadFromOrigin`).
    var hardReloads = 0
    /// How often the face was re-evaluated (tests prove a page's title churn doesn't cause it).
    private(set) var evaluations = 0
    func noteEvaluation() { evaluations += 1 }
    func setActive(_ on: Bool) { isActive = on }
}

extension BrowserWindowController {
    /// Called once from `init`: the bar's actions, the pill's menu, and following the settings.
    func setUpDevMode() {
        let sidebar = rootView.sidebar
        sidebar.devModeBar.onAction = { [weak self] action in self?.runDevModeAction(action) }
        sidebar.addressPill.menuProvider = { [weak self] in self?.devModeMenu() }
        NotificationCenter.default.addObserver(self, selector: #selector(devModeSettingsDidChange(_:)),
                                               name: AereSettings.didChangeNotification, object: nil)
    }

    @objc private func devModeSettingsDidChange(_ note: Notification) { updateDevMode() }

    /// The page the pill is about: the selected tab's committed address.
    private var devModeURL: URL? {
        guard !hasNoPageSelected else { return nil }
        return selectedTab?.state.url
    }

    /// Whether the page in front is a developer page.
    var isDeveloperPage: Bool {
        DevMode.isActive(url: devModeURL, profileID: currentSpace.profileID, isIncognito: isIncognito)
    }

    /// Shows or hides the pill's developer face and the bar under it (follows the tab, its address and the answers).
    func updateDevMode() {
        devMode.noteEvaluation()
        let url = devModeURL
        let active = DevMode.isActive(url: url, profileID: currentSpace.profileID, isIncognito: isIncognito)
        devMode.setActive(active)
        if active, !AereMoveLog.isUsed(.developer) { noteMove(.developer) }
        rootView.sidebar.setDevMode(active: active, url: url)
    }

    /// The command / pill menu: developer mode on or off for the page's site.
    func toggleDeveloperModeForSite() {
        guard let url = devModeURL, DevMode.origin(of: url) != nil else {
            AereSound.beep()
            return
        }
        DevMode.set(!isDeveloperPage, url: url, profileID: currentSpace.profileID, isIncognito: isIncognito)
        updateDevMode()
    }

    func devModeMenu() -> NSMenu? {
        guard let url = devModeURL, DevMode.origin(of: url) != nil else { return nil }
        let menu = NSMenu()
        menu.addAction("Developer Mode for This Site", "aere.menu.devModeToggle") { [weak self] in
            self?.toggleDeveloperModeForSite()
        }
        menu.items.first?.state = isDeveloperPage ? .on : .off
        return menu
    }

    /// The page from the server again, nothing from the cache.
    func hardReload() {
        guard let tab = selectedTab as? WebKitTab else { return AereSound.beep() }
        if tab.webView == nil { tab.wake() }
        // A page that never came has nothing WebKit could reload.
        guard let webView = tab.webView, webView.url != nil, tab.state.navigationFailure == nil, !tab.state.isCrashed else { return tab.reload() }
        devMode.hardReloads += 1
        webView.reloadFromOrigin()
    }

    func runDevModeAction(_ action: DevModeAction) {
        devMode.pressed[action.rawValue, default: 0] += 1
        switch action {
        case .inspector:
            toggleInspector()
        case .hardReload:
            hardReload()
        case .capture:
            captureRegion()
        case .copyURL:
            copyURL()
        }
    }
}
