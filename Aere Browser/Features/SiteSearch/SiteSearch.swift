//
//  SiteSearch.swift
//  Aere Browser
//
//  (M13b) Site search keywords for the Command Bar (Arc's / Chrome's "Tab to search"): type a keyword ("yt",
//  "gh", "w"), press Tab, and the bar becomes "Search YouTube"; Return opens the site's search URL with the query
//  percent-encoded into its `%s`. The list is edited in Settings ▸ Search and stored as JSON in the launch's
//  defaults (`aere.siteSearch.engines`; absent = the defaults below). Nothing is fetched to build a row.
//
//  What an engine may be: `SiteSearchEngine.swift`.
//

import Foundation

/// The saved list. Lives in `AereSettings` (the launch's defaults suite).
@MainActor
final class SiteSearchSettings {
    static let storageKey = "aere.siteSearch.engines"
    static let didChangeNotification = Notification.Name("AereSiteSearchDidChange")

    private let defaults: UserDefaults
    private(set) var engines: [SiteSearchEngine]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([SiteSearchEngine].self, from: data) {
            // Re-validate what was stored (a hand-edited plist can't sneak in a javascript: template).
            var clean: [SiteSearchEngine] = []
            for engine in decoded.prefix(SiteSearchEngine.maxCount) {
                // (M13b QA, #238) One engine per id: two sharing one would edit and delete as one.
                guard !clean.contains(where: { $0.id == engine.id }) else { continue }
                if case .success(let valid) = SiteSearchEngine.validated(keyword: engine.keyword, name: engine.name,
                                                                         template: engine.template, existing: clean,
                                                                         replacing: engine.id) {
                    clean.append(valid)
                }
            }
            engines = clean
        } else {
            engines = SiteSearchEngine.defaults
        }
    }

    /// The engine for exactly `keyword` (ignoring case and surrounding spaces).
    func engine(forKeyword keyword: String) -> SiteSearchEngine? {
        let wanted = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        return engines.first { $0.keyword == wanted }
    }

    func engine(id: UUID) -> SiteSearchEngine? { engines.first { $0.id == id } }

    /// Adds (id nil) or replaces an engine. Returns the problem when it isn't valid.
    @discardableResult
    func save(keyword: String, name: String, template: String, replacing id: UUID? = nil) -> SiteSearchEngine.Problem? {
        switch SiteSearchEngine.validated(keyword: keyword, name: name, template: template, existing: engines, replacing: id) {
        case .failure(let problem):
            return problem
        case .success(let engine):
            if let id, let index = engines.firstIndex(where: { $0.id == id }) {
                engines[index] = engine
            } else {
                engines.append(engine)
            }
            changed()
            return nil
        }
    }

    /// Answers the removed one, for `putBack`.
    @discardableResult
    func remove(id: UUID) -> SiteSearchEngine? {
        guard let index = engines.firstIndex(where: { $0.id == id }) else { return nil }
        places.note(id, in: engines.map(\.id))
        let engine = engines.remove(at: index)
        changed()
        return engine
    }

    private var places = RemovedPlaces<UUID>()

    /// Undo of `remove`: the same one in its old place. False when its keyword belongs to another now, or the list is full.
    func putBack(_ engine: SiteSearchEngine) -> Bool {
        guard self.engine(id: engine.id) == nil, engines.count < SiteSearchEngine.maxCount,
              self.engine(forKeyword: engine.keyword) == nil else { return false }
        engines.insert(engine, at: places.place(of: engine.id, in: engines.map(\.id)))
        changed()
        return true
    }

    /// Answers the list as it was, for `undoRestoreDefaults` (nil: these were the defaults already).
    @discardableResult
    func restoreDefaults() -> [SiteSearchEngine]? {
        guard engines != SiteSearchEngine.defaults else { return nil }
        let old = engines
        engines = SiteSearchEngine.defaults
        changed()
        return old
    }

    /// False, and nothing changes, when the list was changed since.
    func undoRestoreDefaults(_ old: [SiteSearchEngine]) -> Bool {
        guard engines == SiteSearchEngine.defaults else { return false }
        engines = old
        changed()
        return true
    }

    /// (Sync) The keywords as another Mac left them. One that isn't valid here, or whose keyword is taken by one before it, is
    /// left out.
    func replaceAll(_ new: [SiteSearchEngine]) {
        var clean: [SiteSearchEngine] = []
        for engine in new.prefix(SiteSearchEngine.maxCount) where !clean.contains(where: { $0.id == engine.id }) {
            if case .success(let valid) = SiteSearchEngine.validated(keyword: engine.keyword, name: engine.name, template: engine.template,
                                                                     existing: clean, replacing: engine.id) { clean.append(valid) }
        }
        guard clean != engines else { return }
        engines = clean
        changed()
    }

    private func changed() {
        if engines == SiteSearchEngine.defaults {
            defaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(engines) {
            defaults.set(data, forKey: Self.storageKey)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
