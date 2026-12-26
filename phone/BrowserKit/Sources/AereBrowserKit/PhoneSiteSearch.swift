//
//  PhoneSiteSearch.swift
//  AereBrowserKit
//
//  (iPhone browser) "yt sailing" searches YouTube. The words for it are the Mac's: those of its Settings when the phone syncs with one, or else the
//  same five. The phone only reads them.
//

import Foundation

public nonisolated struct PhoneSiteSearch: Equatable, Identifiable, Sendable {
    let engine: SiteSearchEngine
    public var id: UUID { engine.id }
    /// "yt"
    public var keyword: String { engine.keyword }
    public var name: String { engine.name }
    /// The site's first page, for its icon.
    public var page: URL? { engine.url(for: "a").flatMap { URL(string: "/", relativeTo: $0)?.absoluteURL } }
}

extension SiteSearchEngine {
    /// Those in iCloud, in the Mac's order. Nil: no Mac wrote any. (None is an answer too: all were deleted.)
    static func synced(_ records: some Sequence<SyncRecord>) -> [SiteSearchEngine]? {
        let all = records.filter { $0.kind == .keyword }
        guard !all.isEmpty else { return nil }
        var engines: [SiteSearchEngine] = []
        for record in all.filter(\.isAlive).sorted(by: { ($0.payload["order"] ?? "", $0.name) < ($1.payload["order"] ?? "", $1.name) }) where engines.count < maxCount {
            guard let id = UUID(uuidString: record.syncID), let keyword = record.payload["keyword"], let name = record.payload["name"], let template = record.payload["template"] else { continue }
            // (What another device wrote is checked as if it was typed here.)
            if case .success(let engine) = validated(keyword: keyword, name: String(SharedSpaceText.line(name).prefix(maxNameLength)), template: template, existing: engines, replacing: id) { engines.append(engine) }
        }
        return engines
    }
}

nonisolated extension PhoneSearch {
    /// "yt" alone.
    static func site(for text: String, in engines: [SiteSearchEngine]) -> PhoneSiteSearch? {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return word.isEmpty ? nil : engines.first { $0.keyword == word }.map(PhoneSiteSearch.init)
    }

    /// "yt sailing at dusk": the site, and what to search there.
    static func siteSearch(_ text: String, in engines: [SiteSearchEngine]) -> PhoneSearchRow? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.count == 2, let site = site(for: String(parts[0]), in: engines) else { return nil }
        return row(String(parts[1]), in: site)
    }

    private static func row(_ words: String, in site: PhoneSiteSearch) -> PhoneSearchRow? {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return site.engine.url(for: words).map { PhoneSearchRow(kind: .inSite, title: words, detail: site.name, action: .open($0), page: site.page) }
    }

    /// The site was chosen already. Who only wanted to search the web for "w hotels" still can.
    static func rows(for text: String, in site: PhoneSiteSearch, engine: SearchEngine) -> [PhoneSearchRow] {
        guard let first = row(text, in: site) else { return [] }
        let all = "\(site.keyword) \(first.title)"
        return [first] + (AddressResolver.searchURL(for: all, template: engine.template).map { [PhoneSearchRow(kind: .search, title: all, detail: "Search \(engine.displayName)", action: .open($0))] } ?? [])
    }
}
