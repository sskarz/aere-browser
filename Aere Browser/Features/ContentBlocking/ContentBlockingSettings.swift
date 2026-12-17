//
//  ContentBlockingSettings.swift
//  Aere Browser
//
//  The user's content-blocking choices (M6, F4.2), owned by the Workspace: the custom rules JSON (app-wide)
//  and the Spaces blocking is switched off in. Both live in `meta`; the per-site switch is a site setting
//  (`site_settings.content_blocking`, v5) handled by the Workspace itself. Every change calls `onChange`,
//  which WebContentServices uses to recompile the rule lists and re-apply them to open web views.
//

import Foundation

@MainActor
final class ContentBlockingSettings {
    static let customRulesKey = "content_blocking_custom_rules"
    static let disabledSpacesKey = "content_blocking_off_spaces"
    /// (Play-test 2026-12-13) "1" = blocking was switched off everywhere (Settings or Onboarding): Spaces made
    /// afterwards start with it off too. A Space's own switch doesn't touch it.
    static let newSpacesOffKey = "content_blocking_new_spaces_off"
    /// Runtime filter lists (enabled by default in the app, off by default under XCTest host).
    static let filterListsKey = "content_blocking_filter_lists"
    static let listOverridesKey = "content_blocking_list_overrides"
    static let customListURLsKey = "content_blocking_custom_list_urls"
    /// (2026-12-09) Generic element hiding from the filter lists ("##.ad" rules that apply on every site). Off by default
    /// in the app (owner's decision 2026-12-09): WebKit matches every generic hiding selector against every page, which
    /// cost Speedometer 3.1 about 48 → 52.6 of the 57.4 a list-free build scores; network blocking, site-specific hiding,
    /// scriptlets and extended CSS stay. uBlock Origin Lite's default "Optimal" mode leaves generic hiding out too.
    /// On by default under the XCTest host, like the lists themselves differ there; tests of the default set it off.
    static let genericHidingKey = "content_blocking_generic_hiding"
    static let maxCustomLists = 20
    static let maxCustomListURLLength = 2048

    enum CustomListURLError: LocalizedError, Equatable {
        case empty
        case tooLong
        case invalidURL
        case unsupportedScheme
        case missingHost
        case embeddedCredentials
        case duplicate
        case limitReached(Int)

        var errorDescription: String? {
            switch self {
            case .empty: "Enter a filter list URL."
            case .tooLong: "Filter list URL is too long (maximum \(maxCustomListURLLength) characters)."
            case .invalidURL: "That doesn't look like a valid URL."
            case .unsupportedScheme: "Only HTTPS filter list URLs are allowed."
            case .missingHost: "Filter list URL must include a host."
            case .embeddedCredentials: "Filter list URLs cannot contain embedded usernames or passwords."
            case .duplicate: "That filter list is already added."
            case .limitReached(let max): "You can add at most \(max) custom filter lists."
            }
        }
    }

    /// User rules in WebKit content-blocker JSON (an array). Empty = none.
    private(set) var customRulesJSON: String
    private(set) var disabledSpaceIDs: Set<UUID>
    /// Whether a new Space starts with blocking off (see `newSpacesOffKey`).
    private(set) var newSpacesStartOff: Bool
    /// Runtime filter lists, fetched over HTTPS only when enabled.
    private(set) var filterListsEnabled: Bool
    private(set) var listOverrides: [String: Bool]
    private(set) var customFilterListURLs: [String]
    /// Generic element hiding rules from the filter lists are compiled (see `genericHidingKey`).
    private(set) var genericHidingEnabled: Bool
    private let store: AereStore?
    var onChange: (() -> Void)?
    /// The filter-list switch changed (WebContentServices starts or stops the FilterListManager).
    var onFilterListsChange: ((Bool) -> Void)?
    /// Per-list toggles or custom subscription URLs changed.
    var onFilterListConfigChange: (() -> Void)?

    init(meta: [String: String], store: AereStore?, isXCTestHost: Bool = AereLaunchOptions.current.isXCTestHost) {
        customRulesJSON = meta[Self.customRulesKey] ?? ""
        disabledSpaceIDs = Set((meta[Self.disabledSpacesKey] ?? "").split(separator: ",")
            .compactMap { UUID(uuidString: String($0)) })
        newSpacesStartOff = meta[Self.newSpacesOffKey] == "1"
        switch meta[Self.filterListsKey] {
        case "1": filterListsEnabled = true
        case "0": filterListsEnabled = false
        default: filterListsEnabled = !isXCTestHost
        }
        func decoded<T: Decodable>(_ key: String, as type: T.Type) -> T? {
            meta[key].flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        switch meta[Self.genericHidingKey] {
        case "1": genericHidingEnabled = true
        case "0": genericHidingEnabled = false
        default: genericHidingEnabled = isXCTestHost
        }
        listOverrides = decoded(Self.listOverridesKey, as: [String: Bool].self) ?? [:]
        // Stored addresses are validated again, as when they were added.
        let builtInURLs = isXCTestHost ? [] : FilterListManager.defaultSources.map(\.url)
        var validatedURLs: [URL] = []
        for raw in decoded(Self.customListURLsKey, as: [String].self) ?? [] {
            guard validatedURLs.count < Self.maxCustomLists else { break }
            if case .success(let url) = Self.validateCustomListURL(raw, existingURLs: builtInURLs + validatedURLs,
                                                                   allowLoopbackHTTP: isXCTestHost) {
                validatedURLs.append(url)
            }
        }
        customFilterListURLs = validatedURLs.map(\.absoluteString)
        self.store = store
    }

    func setFilterListsEnabled(_ enabled: Bool) {
        guard enabled != filterListsEnabled else { return }
        filterListsEnabled = enabled
        store?.setMeta(Self.filterListsKey, enabled ? "1" : "0")
        onFilterListsChange?(enabled)
    }

    func setGenericHidingEnabled(_ enabled: Bool) {
        guard enabled != genericHidingEnabled else { return }
        genericHidingEnabled = enabled
        store?.setMeta(Self.genericHidingKey, enabled ? "1" : "0")
        onFilterListConfigChange?()
    }

    func isSourceEnabled(_ source: FilterListManager.Source) -> Bool {
        listOverrides[source.id] ?? source.enabledByDefault
    }

    func setSourceEnabled(_ enabled: Bool, id: String) {
        guard listOverrides[id] != enabled else { return }
        listOverrides[id] = enabled
        persistListOverrides()
        onFilterListConfigChange?()
    }

    nonisolated static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower == "[::1]"
    }

    private nonisolated static func normalizedComparisonKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        return components.string ?? url.absoluteString
    }

    nonisolated static func validateCustomListURL(_ raw: String, existingURLs: [URL] = [],
                                                  allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost)
        -> Result<URL, CustomListURLError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard trimmed.count <= maxCustomListURLLength else { return .failure(.tooLong) }
        guard let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), !scheme.isEmpty else {
            return .failure(.invalidURL)
        }
        if components.user != nil || components.password != nil || url.user != nil || url.password != nil {
            return .failure(.embeddedCredentials)
        }
        guard scheme == "https" || scheme == "http" else { return .failure(.unsupportedScheme) }
        guard let host = components.host, !host.isEmpty else { return .failure(.missingHost) }
        if scheme == "http" && !(allowLoopbackHTTP && isLoopbackHost(host)) {
            return .failure(.unsupportedScheme)
        }
        let candidateKey = normalizedComparisonKey(for: url)
        if existingURLs.contains(where: { normalizedComparisonKey(for: $0) == candidateKey }) {
            return .failure(.duplicate)
        }
        return .success(url)
    }

    @discardableResult
    func addCustomFilterListURL(_ raw: String, existingBuiltInURLs: [URL] = [],
                                allowLoopbackHTTP: Bool = AereLaunchOptions.current.isXCTestHost)
        -> Result<URL, CustomListURLError> {
        let existing = existingBuiltInURLs + customFilterListURLs.compactMap { URL(string: $0) }
        switch Self.validateCustomListURL(raw, existingURLs: existing, allowLoopbackHTTP: allowLoopbackHTTP) {
        case .failure(let error):
            return .failure(error)
        case .success(let url):
            guard customFilterListURLs.count < Self.maxCustomLists else {
                return .failure(.limitReached(Self.maxCustomLists))
            }
            customFilterListURLs.append(url.absoluteString)
            persistCustomListURLs()
            onFilterListConfigChange?()
            return .success(url)
        }
    }

    /// A removed custom list, with whether it was switched on or off by hand.
    struct RemovedList {
        let url: String
        let override: Bool?
    }

    /// Answers the removed list, for `putBack`.
    @discardableResult
    func removeCustomFilterListURL(_ urlString: String) -> RemovedList? {
        guard customFilterListURLs.contains(urlString) else { return nil }
        listPlaces.note(urlString, in: customFilterListURLs)
        customFilterListURLs.removeAll { $0 == urlString }
        let override = listOverrides.removeValue(forKey: urlString)
        if override != nil { persistListOverrides() }
        persistCustomListURLs()
        onFilterListConfigChange?()
        return RemovedList(url: urlString, override: override)
    }

    private var listPlaces = RemovedPlaces<String>()

    /// Undo of `removeCustomFilterListURL`: in its old place, on or off as it was. False when there is no room any more. (One
    /// added again meanwhile stays as it is.)
    func putBack(_ list: RemovedList) -> Bool {
        guard !customFilterListURLs.contains(list.url) else { return true }
        guard customFilterListURLs.count < Self.maxCustomLists else { return false }
        customFilterListURLs.insert(list.url, at: listPlaces.place(of: list.url, in: customFilterListURLs))
        if let override = list.override {
            listOverrides[list.url] = override
            persistListOverrides()
        }
        persistCustomListURLs()
        onFilterListConfigChange?()
        return true
    }

    private func persistListOverrides() { persist(listOverrides, key: Self.listOverridesKey, isEmpty: listOverrides.isEmpty) }
    private func persistCustomListURLs() {
        persist(customFilterListURLs, key: Self.customListURLsKey, isEmpty: customFilterListURLs.isEmpty)
    }

    /// Saves `value` as JSON in `meta` (an empty value removes the key).
    private func persist<T: Encodable>(_ value: T, key: String, isEmpty: Bool) {
        if isEmpty {
            store?.setMeta(key, nil)
        } else if let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) {
            store?.setMeta(key, text)
        }
    }

    private func persistDisabledSpaces() {
        let list = disabledSpaceIDs.map(\.uuidString).sorted().joined(separator: ",")
        store?.setMeta(Self.disabledSpacesKey, list.isEmpty ? nil : list)
    }

    func isEnabled(inSpace spaceID: UUID?) -> Bool {
        spaceID.map { !disabledSpaceIDs.contains($0) } ?? true
    }

    /// (Play-test review) Blocking switched off everywhere before the new-Spaces flag existed: set it once.
    func adoptEverywhereOff(spaces: [UUID]) {
        guard !newSpacesStartOff, !spaces.isEmpty, spaces.allSatisfy({ disabledSpaceIDs.contains($0) }) else { return }
        newSpacesStartOff = true
        store?.setMeta(Self.newSpacesOffKey, "1")
    }

    /// (Play-test 2026-12-13) The everywhere switch (Settings, Onboarding): every given Space, and Spaces made later.
    func setEnabledEverywhere(_ enabled: Bool, spaces: [UUID]) {
        if newSpacesStartOff == enabled {
            newSpacesStartOff = !enabled
            store?.setMeta(Self.newSpacesOffKey, enabled ? nil : "1")
        }
        for id in spaces { setEnabled(enabled, inSpace: id) }
    }

    func setEnabled(_ enabled: Bool, inSpace spaceID: UUID) {
        guard isEnabled(inSpace: spaceID) != enabled else { return }
        if enabled { disabledSpaceIDs.remove(spaceID) } else { disabledSpaceIDs.insert(spaceID) }
        // (Play-test review) Back on in every Space one by one: new Spaces block again, as the Settings switch says.
        if enabled, disabledSpaceIDs.isEmpty, newSpacesStartOff {
            newSpacesStartOff = false
            store?.setMeta(Self.newSpacesOffKey, nil)
        }
        persistDisabledSpaces()
        onChange?()
    }

    /// Saves the custom rules as typed. Whether they compile is reported by WebContentServices (the
    /// built-in list keeps working either way).
    func setCustomRules(_ json: String) {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != customRulesJSON else {
            onChange?()
            return
        }
        customRulesJSON = trimmed
        store?.setMeta(Self.customRulesKey, trimmed.isEmpty ? nil : trimmed)
        onChange?()
    }

    func spaceWasDeleted(_ id: UUID) {
        guard disabledSpaceIDs.remove(id) != nil else { return }
        persistDisabledSpaces()
    }
}
