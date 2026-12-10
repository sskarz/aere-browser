//
//  PopupSiteSettings.swift
//  Aere Browser
//
//  (2026-12-10 round 2, security area) Safari's "Pop-up Windows" per website: Block and Notify (the default), Block,
//  Allow. Pages may always open a window from the user's own click or key press; these answers decide what happens
//  to a window a page opens on its own (a timer, a load handler, an ad script).
//
//  • Keyed by profile + site; the site key is `PrivacySiteSettings.siteKey(for:)` (`https://<host>[:port]` for http and
//    https pages alike), so the answer is stored in the same `site_settings` row as the site's other answers.
//  • Persistent profiles: `site_settings.popups` (v24) through `AereStore+Security.swift`, read once per store (the
//    store a session opens; a relaunch opens a new one). Incognito profiles: memory only, dropped with the window.
//  • Forget This Site / a deleted profile drop the answers (`PrivacyHousekeeping`). Clear Browsing Data keeps them
//    (Safari keeps its per-website settings when history is cleared).
//

import Foundation

@MainActor
final class PopupSiteSettings {
    /// What the user chose for a site.
    enum Answer: String, Sendable, CaseIterable {
        /// No answer: block, and show the "Pop-up blocked" notice (Safari's "Block and Notify").
        case blockAndNotify
        /// Block without a notice (Safari's "Block").
        case block
        /// Allow every window the site opens (Safari's "Allow").
        case allow

        var label: String {
            switch self {
            case .blockAndNotify: "Block and Notify"
            case .block: "Block"
            case .allow: "Allow"
            }
        }

        /// The stored value (`popups` column): nil for the default.
        var stored: Bool? {
            switch self {
            case .blockAndNotify: nil
            case .block: false
            case .allow: true
            }
        }

        init(stored: Bool?) {
            switch stored {
            case nil: self = .blockAndNotify
            case false?: self = .block
            case true?: self = .allow
            }
        }
    }

    private struct Key: Hashable {
        var profileID: UUID
        var site: String
    }

    private static var instance: PopupSiteSettings?

    /// The answers of the session's store (a new session — a relaunch — opens a new store and starts over).
    static var current: PopupSiteSettings {
        let store = AereAppController.shared.store
        if let instance, instance.store === store { return instance }
        let created = PopupSiteSettings(store: store)
        instance = created
        return created
    }

    /// Reads the answers early (the first web view of a session), so the first pop-up decision finds them loaded.
    static func prepare() { _ = current }

    private let store: AereStore?
    private var values: [Key: Bool] = [:]
    private var memoryOnlyProfiles: Set<UUID> = []
    /// Answers set before the stored ones arrived win over them.
    private var setBeforeLoad: Set<Key> = []
    private var loadTask: Task<Void, Never>?
    private(set) var isLoaded = false

    private init(store: AereStore?) {
        self.store = store
        guard let store else {
            isLoaded = true
            return
        }
        loadTask = Task { [weak self] in
            let records = await store.storedPopupAnswers()
            self?.apply(records)
        }
    }

    private func apply(_ records: [PopupSiteRecord]) {
        for record in records {
            let key = Key(profileID: record.profileID, site: record.site)
            if setBeforeLoad.contains(key) { continue }
            values[key] = record.allow
        }
        isLoaded = true
    }

    /// Waits for the stored answers (tests, and anything that must not decide before they are known).
    func whenLoaded() async { await loadTask?.value }

    // MARK: Reading

    func answer(profileID: UUID, site: String) -> Answer {
        Answer(stored: values[Key(profileID: profileID, site: site)])
    }

    func answer(profile: TabProfile, url: URL?) -> Answer {
        guard let site = PrivacySiteSettings.siteKey(for: url) else { return .blockAndNotify }
        return answer(profileID: profile.id, site: site)
    }

    /// Sites of a profile with an answer (tests, lists).
    func sites(profileID: UUID) -> [String: Answer] {
        var result: [String: Answer] = [:]
        for (key, value) in values where key.profileID == profileID { result[key.site] = Answer(stored: value) }
        return result
    }

    // MARK: Writing

    func set(_ answer: Answer, profileID: UUID, site: String, isIncognito: Bool) {
        let key = Key(profileID: profileID, site: site)
        if !isLoaded { setBeforeLoad.insert(key) }
        guard !isLoaded || values[key] != answer.stored else { return }
        values[key] = answer.stored
        if isIncognito {
            memoryOnlyProfiles.insert(profileID)
        } else {
            store?.savePopupAnswer(answer.stored, profileID: profileID, site: site)
        }
    }

    /// Sets the answer for the site of `url` (an http or https page); false when the page has no site.
    @discardableResult
    func set(_ answer: Answer, profile: TabProfile, url: URL?) -> Bool {
        guard let site = PrivacySiteSettings.siteKey(for: url) else { return false }
        set(answer, profileID: profile.id, site: site, isIncognito: profile.isIncognito)
        return true
    }

    /// Forget This Site: the answers of `site` (a registrable domain) and its subdomains in one profile.
    func forgetSite(_ site: String, profileID: UUID) {
        let site = site.lowercased()
        for key in values.keys where key.profileID == profileID {
            guard let host = PasswordPolicy.host(ofOrigin: key.site)?.lowercased(),
                  host == site || host.hasSuffix("." + site) else { continue }
            values[key] = nil
            if !memoryOnlyProfiles.contains(profileID) { store?.savePopupAnswer(nil, profileID: profileID, site: key.site) }
        }
    }

    /// A deleted profile (its stored rows go with it by the foreign key) or an ended incognito profile.
    func forgetProfile(_ profileID: UUID) {
        values = values.filter { $0.key.profileID != profileID }
        memoryOnlyProfiles.remove(profileID)
    }
}
