//
//  PrivacySiteSettings.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) The per-site answers of the privacy and media features (HTTPS upgrade, tracking-
//  parameter stripping, cookie-banner rejection, auto-play, forced dark), with their global defaults.
//
//  • Keyed by profile + site. The site key is scheme-less on purpose: `https://<host>[:port]` for both http and
//    https pages (`siteKey(for:)`), so turning HTTPS upgrade off while on the http page is found again, and a
//    site's answers don't split between its http and https origins (Safari keys these per website, too).
//  • Persistent profiles: loaded from `site_settings` at launch (`AereStore+Privacy.swift`), written through.
//    Incognito profiles: memory only, gone with the window's profile (never stored).
//  • `effectiveFlag` / `effectiveAutoplay` = the site's answer, else the global default from `AereSettings`.
//  • Listeners (`addObserver`) run on every change so open tabs can re-apply (reload notices, dark look, …).
//

import Foundation

/// Safari's three auto-play answers (Settings for This Website ▸ Auto-Play).
nonisolated enum AutoplayPolicy: String, Sendable, CaseIterable {
    /// Allow All Auto-Play.
    case allow
    /// Stop Media with Sound (Safari's default): muted media may auto-play, audible media waits for the user.
    case blockAudio
    /// Never Auto-Play.
    case block

    var label: String {
        switch self {
        case .allow: "Allow All Auto-Play"
        case .blockAudio: "Stop Media with Sound"
        case .block: "Never Auto-Play"
        }
    }
}

// MARK: - Global switches

extension AereSettings {
    static let httpsUpgradeKey = "aere.privacy.httpsUpgrade"
    static let linkCleaningKey = "aere.privacy.linkCleaning"
    static let cookieBannersKey = "aere.privacy.cookieBanners"
    static let autoplayDefaultKey = "aere.media.autoplayDefault"

    /// Upgrade http to https first (HTTPS-First). Default on.
    var httpsUpgradeEnabled: Bool {
        get { defaults.object(forKey: Self.httpsUpgradeKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.httpsUpgradeKey); PrivacySiteSettings.globalDidChange() }
    }

    /// Remove known tracking parameters from links and Copy URL. Default on.
    var linkCleaningEnabled: Bool {
        get { defaults.object(forKey: Self.linkCleaningKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.linkCleaningKey); PrivacySiteSettings.globalDidChange() }
    }

    /// Reject cookie banners of the known consent platforms. Default on.
    var cookieBannerRejectionEnabled: Bool {
        get { defaults.object(forKey: Self.cookieBannersKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.cookieBannersKey); PrivacySiteSettings.globalDidChange() }
    }

    /// The auto-play answer for sites without one. Default "Stop Media with Sound" (Safari's); under the XCTest
    /// host "Allow All" unless a test sets it, so media tests written before this round keep their behaviour.
    var autoplayDefault: AutoplayPolicy {
        get {
            if let raw = defaults.string(forKey: Self.autoplayDefaultKey), let policy = AutoplayPolicy(rawValue: raw) {
                return policy
            }
            return AereLaunchOptions.current.isXCTestHost ? .allow : .blockAudio
        }
        set { defaults.set(newValue.rawValue, forKey: Self.autoplayDefaultKey); PrivacySiteSettings.globalDidChange() }
    }
}

// MARK: - Per-site answers

@MainActor
final class PrivacySiteSettings {
    /// The instance of the running session (set by `WebContentServices`); nil before launch finishes.
    private(set) static weak var current: PrivacySiteSettings?

    private struct Key: Hashable {
        var profileID: UUID
        var site: String
    }

    private let store: AereStore?
    private var values: [Key: [PrivacySiteColumn: PrivacySiteValue]] = [:]
    /// Profiles whose answers are never written (incognito).
    private var memoryOnlyProfiles: Set<UUID> = []
    private var observers: [UUID: (PrivacySiteColumn?, UUID?, String?) -> Void] = [:]
    private var loadTask: Task<Void, Never>?
    private var changes = 0
    private(set) var isLoaded = false

    init(store: AereStore?) {
        self.store = store
        Self.current = self
        loadTask = Task { [weak self] in await self?.reload() }
    }

    /// Re-reads every stored answer (also after "Forget This Site" / Clear Browsing Data, which delete rows).
    /// Incognito answers stay.
    func reload() async {
        guard let store else { isLoaded = true; return }
        // An answer changed during the read is newer than what was read: read again, or it would be undone here.
        var records: [PrivacySiteRecord], seen: Int
        repeat {
            seen = changes
            records = await store.storedPrivacySiteSettings()
        } while seen != changes
        values = values.filter { memoryOnlyProfiles.contains($0.key.profileID) }
        for record in records {
            values[Key(profileID: record.profileID, site: record.origin)] = record.values
        }
        isLoaded = true
        notify(column: nil, profileID: nil, site: nil)
    }

    /// Waits for the launch load (navigation decisions that run before it finish read the stored answers).
    func whenLoaded() async { await loadTask?.value }

    /// `https://<host>[:port]` for http and https URLs (default ports dropped), nil for anything else.
    nonisolated static func siteKey(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let defaultPort = scheme == "http" ? 80 : 443
        if let port = url.port, port != defaultPort { return "https://\(bracketed):\(port)" }
        return "https://\(bracketed)"
    }

    // MARK: Reading

    func value(_ column: PrivacySiteColumn, profileID: UUID, site: String) -> PrivacySiteValue? {
        values[Key(profileID: profileID, site: site)]?[column]
    }

    func value(_ column: PrivacySiteColumn, profile: TabProfile, url: URL?) -> PrivacySiteValue? {
        guard let site = Self.siteKey(for: url) else { return nil }
        return value(column, profileID: profile.id, site: site)
    }

    /// The global default of a flag column (`forceDark` has none: `PageLook.standard(for:)`).
    func globalFlag(_ column: PrivacySiteColumn) -> Bool {
        switch column {
        case .httpsUpgrade: AereSettings.shared.httpsUpgradeEnabled
        case .linkCleaning: AereSettings.shared.linkCleaningEnabled
        case .cookieBanners: AereSettings.shared.cookieBannerRejectionEnabled
        case .forceDark, .autoplay: false
        }
    }

    /// The site's answer, else the global default.
    func effectiveFlag(_ column: PrivacySiteColumn, profile: TabProfile, url: URL?) -> Bool {
        value(column, profile: profile, url: url)?.flag ?? standardFlag(column, url: url)
    }

    /// What a site without an answer gets.
    private func standardFlag(_ column: PrivacySiteColumn, url: URL?) -> Bool {
        column == .forceDark ? PageLook.standard(for: url) == .dark : globalFlag(column)
    }

    func effectiveAutoplay(profile: TabProfile, url: URL?) -> AutoplayPolicy {
        value(.autoplay, profile: profile, url: url)?.text.flatMap(AutoplayPolicy.init(rawValue:))
            ?? AereSettings.shared.autoplayDefault
    }

    /// Sites of a profile with an answer in `column` (tests, Settings lists).
    func sites(with column: PrivacySiteColumn, profileID: UUID) -> [String: PrivacySiteValue] {
        var result: [String: PrivacySiteValue] = [:]
        for (key, columns) in values where key.profileID == profileID {
            if let value = columns[column] { result[key.site] = value }
        }
        return result
    }

    // MARK: Writing

    /// Sets (nil clears) a site's answer. `isIncognito` keeps it in memory only.
    func set(_ value: PrivacySiteValue?, _ column: PrivacySiteColumn, profileID: UUID, site: String, isIncognito: Bool) {
        let key = Key(profileID: profileID, site: site)
        guard values[key]?[column] != value else { return }
        var columns = values[key] ?? [:]
        columns[column] = value
        values[key] = columns.isEmpty ? nil : columns
        changes += 1
        if isIncognito {
            memoryOnlyProfiles.insert(profileID)
        } else {
            store?.savePrivacySiteValue(value, column: column, profileID: profileID, origin: site)
        }
        notify(column: column, profileID: profileID, site: site)
    }

    /// Sets a flag; an answer equal to the global default is stored as "no answer" (follows the switch later).
    func setFlag(_ on: Bool, _ column: PrivacySiteColumn, profile: TabProfile, url: URL?) {
        guard let site = Self.siteKey(for: url) else { return }
        var isStandard = on == standardFlag(column, url: url)
        // Without a standard the page may be dark by itself, because Aere is: "off" has to say so.
        if column == .forceDark, !on, PageLook.standard(for: url) == nil { isStandard = PageLook.appLook == .light }
        set(isStandard ? nil : .flag(on), column, profileID: profile.id, site: site, isIncognito: profile.isIncognito)
    }

    func setAutoplay(_ policy: AutoplayPolicy?, profile: TabProfile, url: URL?) {
        guard let site = Self.siteKey(for: url) else { return }
        set(policy.map { .text($0.rawValue) }, .autoplay, profileID: profile.id, site: site, isIncognito: profile.isIncognito)
    }

    /// Forgets an incognito profile's answers (its last window closed) or a deleted profile's.
    func forgetProfile(_ profileID: UUID) {
        values = values.filter { $0.key.profileID != profileID }
        memoryOnlyProfiles.remove(profileID)
    }

    // MARK: Observing

    /// `handler(column, profileID, site)`; all nil = everything may have changed (reload, a global switch).
    @discardableResult
    func addObserver(_ handler: @escaping (PrivacySiteColumn?, UUID?, String?) -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    private func notify(column: PrivacySiteColumn?, profileID: UUID?, site: String?) {
        for handler in observers.values { handler(column, profileID, site) }
    }

    /// A global switch changed (`AereSettings` setters above).
    static func globalDidChange() { current?.notify(column: nil, profileID: nil, site: nil) }
}
