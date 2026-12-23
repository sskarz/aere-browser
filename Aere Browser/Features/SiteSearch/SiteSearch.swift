//
//  SiteSearch.swift
//  Aere Browser
//
//  (M13b) Site search keywords for the Command Bar (Arc's / Chrome's "Tab to search"): type a keyword ("yt",
//  "gh", "w"), press Tab, and the bar becomes "Search YouTube"; Return opens the site's search URL with the query
//  percent-encoded into its `%s`. The list is edited in Settings ▸ Search and stored as JSON in the launch's
//  defaults (`aere.siteSearch.engines`; absent = the defaults below). Nothing is fetched to build a row.
//
//  Rules (`SiteSearchEngine.validated`): keyword 1–20 characters, no spaces or `%`, unique ignoring case; name
//  1–40 characters; URL template ≤ 2048 characters, http or https with a host, containing `%s`, and `%s` not in
//  the host (a query must never choose the site); every other "%" a two-digit escape (M13b QA). At most 64
//  engines; stored lists are re-checked on load, one engine per id.
//

import Foundation

nonisolated struct SiteSearchEngine: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: UUID
    /// Lower case, no spaces.
    var keyword: String
    var name: String
    /// The search URL with `%s` where the encoded query goes.
    var template: String

    static let maxCount = 64
    static let maxKeywordLength = 20
    static let maxNameLength = 40
    static let maxTemplateLength = 2048

    /// The shipped list (real sites; tests only build their URLs, never load them).
    static let defaults: [SiteSearchEngine] = [
        SiteSearchEngine(id: UUID(uuidString: "5A1E5EA0-0000-4000-8000-000000000001")!, keyword: "yt", name: "YouTube",
                         template: "https://www.youtube.com/results?search_query=%s"),
        SiteSearchEngine(id: UUID(uuidString: "5A1E5EA0-0000-4000-8000-000000000002")!, keyword: "gh", name: "GitHub",
                         template: "https://github.com/search?q=%s"),
        SiteSearchEngine(id: UUID(uuidString: "5A1E5EA0-0000-4000-8000-000000000003")!, keyword: "w", name: "Wikipedia",
                         template: "https://en.wikipedia.org/w/index.php?search=%s"),
        SiteSearchEngine(id: UUID(uuidString: "5A1E5EA0-0000-4000-8000-000000000004")!, keyword: "maps",
                         name: "Google Maps", template: "https://www.google.com/maps/search/%s"),
        SiteSearchEngine(id: UUID(uuidString: "5A1E5EA0-0000-4000-8000-000000000005")!, keyword: "ddg",
                         name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s"),
    ]

    /// The URL for `query` (trimmed; nil when empty). Everything but letters, digits and `-._~` is
    /// percent-encoded (a space is `%20`), so a query can't add parameters, a fragment or a path.
    func url(for query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }

    /// Why a keyword / name / template can't be saved.
    enum Problem: Error, Equatable {
        case emptyKeyword, keywordTooLong, keywordHasSpaces, keywordHasPercent, duplicateKeyword(String)
        case emptyName, nameTooLong
        case templateTooLong, templateMissingQuery, templateNotWeb, templateQueryInHost, templateStrayPercent
        case tooMany

        var message: String {
            switch self {
            case .emptyKeyword: "Type a keyword (for example “yt”)."
            case .keywordTooLong: "Keywords are at most \(SiteSearchEngine.maxKeywordLength) characters."
            case .keywordHasSpaces: "Keywords can't contain spaces."
            case .keywordHasPercent: "Keywords can't contain “%”."
            case .duplicateKeyword(let name): "That keyword already searches \(name)."
            case .emptyName: "Give the site a name."
            case .nameTooLong: "Names are at most \(SiteSearchEngine.maxNameLength) characters."
            case .templateTooLong: "That URL is too long."
            case .templateMissingQuery: "Put %s in the URL where the search goes."
            case .templateNotWeb: "The URL must start with http:// or https:// and name a site."
            case .templateQueryInHost: "%s can't be part of the site's name."
            case .templateStrayPercent: "Every % in the URL must be %s or a code like %20."
            case .tooMany: "That's the most site searches Aere keeps (\(SiteSearchEngine.maxCount))."
            }
        }
    }

    /// A cleaned engine from what was typed, or the first problem. `existing` is the current list; `replacing` the
    /// id being edited (its own keyword doesn't count as a duplicate).
    static func validated(keyword rawKeyword: String, name rawName: String, template rawTemplate: String,
                          existing: [SiteSearchEngine], replacing id: UUID? = nil) -> Result<SiteSearchEngine, Problem> {
        let keyword = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let template = rawTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if id == nil, existing.count >= maxCount { return .failure(.tooMany) }
        if keyword.isEmpty { return .failure(.emptyKeyword) }
        if keyword.count > maxKeywordLength { return .failure(.keywordTooLong) }
        if keyword.contains(where: { $0.isWhitespace || $0.isNewline }) { return .failure(.keywordHasSpaces) }
        if keyword.contains("%") { return .failure(.keywordHasPercent) }
        if let other = existing.first(where: { $0.id != id && $0.keyword.lowercased() == keyword }) {
            return .failure(.duplicateKeyword(other.name))
        }
        if name.isEmpty { return .failure(.emptyName) }
        if name.count > maxNameLength { return .failure(.nameTooLong) }
        if template.count > maxTemplateLength { return .failure(.templateTooLong) }
        if !template.contains("%s") { return .failure(.templateMissingQuery) }
        // (M13b QA, #231) Every "%" starts "%s" or a two-digit hex escape. "%%s" would leave a stray "%" in front of
        // the encoded query, so the query's first characters would be read as an escape.
        if !Self.percentSignsAreValid(template) { return .failure(.templateStrayPercent) }
        let probe = template.replacingOccurrences(of: "%s", with: "aereprobe")
        guard let components = URLComponents(string: probe), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty,
              URL(string: probe) != nil else {
            return .failure(.templateNotWeb)
        }
        if host.lowercased().contains("aereprobe") || (components.user ?? "").contains("aereprobe")
            || (components.password ?? "").contains("aereprobe") {
            return .failure(.templateQueryInHost)
        }
        return .success(SiteSearchEngine(id: id ?? UUID(), keyword: keyword, name: name, template: template))
    }

    private static func percentSignsAreValid(_ template: String) -> Bool {
        let scalars = Array(template.unicodeScalars)
        var index = 0
        while index < scalars.count {
            defer { index += 1 }
            guard scalars[index] == "%" else { continue }
            guard index + 1 < scalars.count else { return false }
            if scalars[index + 1] == "s" {
                index += 1
                continue
            }
            guard index + 2 < scalars.count, scalars[index + 1].properties.isASCIIHexDigit,
                  scalars[index + 2].properties.isASCIIHexDigit else { return false }
            index += 2
        }
        return true
    }
}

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
