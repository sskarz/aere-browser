//
//  SiteSearchEngine.swift
//  Aere Browser
//
//  (M13b) One site search keyword (`SiteSearch.swift`). The iPhone's browser uses this file too.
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

    /// (Sync) A user name and password in an address stay on this device, as those of a pinned tab do.
    static func withoutSignIn(_ template: String) -> String {
        template.replacingOccurrences(of: #"^(https?://)[^/?#]*@"#, with: "$1", options: [.regularExpression, .caseInsensitive])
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
