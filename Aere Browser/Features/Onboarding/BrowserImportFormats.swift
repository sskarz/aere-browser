//
//  BrowserImportFormats.swift
//  Aere Browser
//
//  (M8) Parsers for other browsers' bookmark, history and sidebar files. Pure functions of their input (a
//  `Data` blob, or the path of a private *copy* of a SQLite database); no main actor, no UI. Every parser is
//  defensive: unknown keys are ignored, odd values are skipped, and anything that isn't an http(s) link is
//  dropped later by `BrowserImporter.capped`.
//

import Foundation

nonisolated enum BrowserImportFormats {
    struct FormatError: Error {}

    /// History read from a browser: the entries brought over, and how many web pages the window or limit left out.
    struct HistoryRead {
        var entries: [ImportedHistoryEntry]
        var leftOut: Int
    }

    /// SQL that keeps only web addresses in column `column` (LIKE is case-insensitive for ASCII).
    static func webURLFilter(_ column: String = "url") -> String {
        "(\(column) LIKE 'http://%' OR \(column) LIKE 'https://%')"
    }

    /// How many of `total` web pages a read didn't bring over.
    private static func leftOut(total: Int, read: Int) -> Int { max(0, total - read) }

    // MARK: Chromium

    /// Chrome-style `Bookmarks` JSON: `roots.bookmark_bar` → top level, `roots.other` → "Other Bookmarks",
    /// `roots.synced` → "Mobile Bookmarks". Nodes are `{type: "url"|"folder", name, url, children}`.
    static func chromiumBookmarks(_ data: Data) throws -> [ImportedBookmark] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else { throw FormatError() }
        func node(_ value: Any) -> ImportedBookmark? {
            guard let dict = value as? [String: Any] else { return nil }
            let name = dict["name"] as? String ?? ""
            if (dict["type"] as? String) == "url" {
                guard let url = (dict["url"] as? String).flatMap(URL.init(string:)) else { return nil }
                return ImportedBookmark(title: name, url: url)
            }
            let children = (dict["children"] as? [Any] ?? []).compactMap(node)
            return .folder(name, children)
        }
        func children(_ key: String) -> [ImportedBookmark] {
            ((roots[key] as? [String: Any])?["children"] as? [Any] ?? []).compactMap(node)
        }
        var result = children("bookmark_bar")
        let other = children("other")
        if !other.isEmpty { result.append(.folder("Other Bookmarks", other)) }
        let synced = children("synced")
        if !synced.isEmpty { result.append(.folder("Mobile Bookmarks", synced)) }
        return result
    }

    /// Microseconds between 1601-01-01 (Chromium's epoch, also used by Windows FILETIME) and 1970-01-01.
    static let chromiumEpochOffset: Int64 = 11_644_473_600 * 1_000_000

    static func chromiumTime(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1_000_000) + chromiumEpochOffset
    }

    static func date(chromium value: Int64) -> Date {
        Date(timeIntervalSince1970: Double(value - chromiumEpochOffset) / 1_000_000)
    }

    /// Chromium `History` (`urls` table), visited since `since`, most recent first.
    static func chromiumHistory(_ database: URL, since: Date, limit: Int) throws -> [ImportedHistoryEntry] {
        try chromiumHistoryCounting(database, since: since, limit: limit).entries
    }

    /// `chromiumHistory`, plus how many web pages it left behind (older than `since` or past `limit`).
    static func chromiumHistoryCounting(_ database: URL, since: Date, limit: Int) throws -> HistoryRead {
        let db = try SQLiteConnection(url: database)
        defer { db.close() }
        var total = 0
        // The count and the read share one filter, so `leftOut` is exactly what the limit kept back.
        try db.query("SELECT COUNT(*) FROM urls WHERE hidden = 0 AND last_visit_time >= ? AND \(webURLFilter())",
                     [.integer(chromiumTime(since))]) { total = $0.int(0) }
        var entries: [ImportedHistoryEntry] = []
        let sql = """
            SELECT url, title, visit_count, last_visit_time FROM urls
            WHERE hidden = 0 AND last_visit_time >= ? AND \(webURLFilter()) ORDER BY last_visit_time DESC LIMIT ?
            """
        try db.query(sql, [.integer(chromiumTime(since)), .int(limit)]) { row in
            guard let url = row.string(0).flatMap(URL.init(string:)), isWeb(url) else { return }
            entries.append(ImportedHistoryEntry(url: url, title: row.string(1) ?? "", visitCount: max(1, row.int(2)),
                                                lastVisit: date(chromium: row.int64(3))))
        }
        return HistoryRead(entries: entries, leftOut: leftOut(total: total, read: entries.count))
    }

    /// The default search engine from Chromium's `Preferences` (`default_search_provider_data`).
    static func chromiumSearchEngine(_ data: Data) -> SearchEngine? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let provider = json["default_search_provider_data"] as? [String: Any],
              let template = provider["template_url_data"] as? [String: Any] else { return nil }
        if let url = (template["url"] as? String)?.replacingOccurrences(of: "{searchTerms}", with: "x"),
           let engine = SearchEngine.matching(host: URLComponents(string: url)?.host) {
            return engine
        }
        return SearchEngine.matching(host: template["keyword"] as? String)
    }

    // MARK: Firefox

    /// Firefox `places.sqlite`: the toolbar's contents at the top level, then "Bookmarks Menu", "Other
    /// Bookmarks" and "Mobile Bookmarks" folders. Tags and separators are skipped.
    static func firefoxBookmarks(_ database: URL) throws -> [ImportedBookmark] {
        let db = try SQLiteConnection(url: database)
        defer { db.close() }
        struct Row {
            var id: Int; var type: Int; var parent: Int; var position: Int; var title: String; var url: String?; var guid: String
            var place: Int
        }
        var rows: [Row] = []
        try db.query("""
            SELECT b.id, b.type, b.parent, b.position, COALESCE(b.title, ''), p.url, COALESCE(b.guid, ''), COALESCE(b.fk, 0)
            FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk
            """) { row in
            rows.append(Row(id: row.int(0), type: row.int(1), parent: row.int(2), position: row.int(3),
                            title: row.string(4) ?? "", url: row.string(5), guid: row.string(6) ?? "", place: row.int(7)))
        }
        // Pages with a keyword (`moz_keywords`): their "%s" is a search placeholder. An old profile may lack the table.
        var keywordPlaces = Set<Int>()
        try? db.query("SELECT place_id FROM moz_keywords") { _ = keywordPlaces.insert($0.int(0)) }
        var children: [Int: [Row]] = [:]
        for row in rows { children[row.parent, default: []].append(row) }
        func build(_ parent: Int, depth: Int) -> [ImportedBookmark] {
            guard depth < 32 else { return [] }
            return (children[parent] ?? []).sorted { $0.position < $1.position }.compactMap { row in
                switch row.type {
                case 1:
                    let isKeyword = keywordPlaces.contains(row.place)
                    guard let url = row.url.flatMap({ isKeyword ? keywordSearchURL($0) : URL(string: $0) }) else { return nil }
                    return ImportedBookmark(title: row.title, url: url)
                case 2:
                    return .folder(row.title, build(row.id, depth: depth + 1))
                default:
                    return nil
                }
            }
        }
        func root(_ guid: String) -> Row? { rows.first { $0.guid == guid } }
        var result: [ImportedBookmark] = []
        if let toolbar = root("toolbar_____") { result += build(toolbar.id, depth: 1) }
        for (guid, name) in [("menu________", "Bookmarks Menu"), ("unfiled_____", "Other Bookmarks"),
                             ("mobile______", "Mobile Bookmarks")] {
            if let folder = root(guid) {
                let items = build(folder.id, depth: 1)
                if !items.isEmpty { result.append(.folder(name, items)) }
            }
        }
        return result
    }

    /// Firefox `moz_places` visited since `since` (`last_visit_date` is microseconds since 1970).
    static func firefoxHistory(_ database: URL, since: Date, limit: Int) throws -> [ImportedHistoryEntry] {
        try firefoxHistoryCounting(database, since: since, limit: limit).entries
    }

    /// `firefoxHistory`, plus how many visited web pages it left behind (older than `since` or past `limit`).
    static func firefoxHistoryCounting(_ database: URL, since: Date, limit: Int) throws -> HistoryRead {
        let db = try SQLiteConnection(url: database)
        defer { db.close() }
        var total = 0
        try db.query("""
            SELECT COUNT(*) FROM moz_places
            WHERE hidden = 0 AND visit_count > 0 AND last_visit_date >= ? AND \(webURLFilter())
            """, [.integer(Int64(since.timeIntervalSince1970 * 1_000_000))]) { total = $0.int(0) }
        var entries: [ImportedHistoryEntry] = []
        try db.query("""
            SELECT url, COALESCE(title, ''), visit_count, last_visit_date FROM moz_places
            WHERE hidden = 0 AND visit_count > 0 AND last_visit_date >= ? AND \(webURLFilter())
            ORDER BY last_visit_date DESC LIMIT ?
            """, [.integer(Int64(since.timeIntervalSince1970 * 1_000_000)), .int(limit)]) { row in
            guard let url = row.string(0).flatMap(URL.init(string:)), isWeb(url) else { return }
            entries.append(ImportedHistoryEntry(url: url, title: row.string(1) ?? "", visitCount: max(1, row.int(2)),
                                                lastVisit: Date(timeIntervalSince1970: Double(row.int64(3)) / 1_000_000)))
        }
        return HistoryRead(entries: entries, leftOut: leftOut(total: total, read: entries.count))
    }

    /// Largest number of tabs read from a Firefox session file.
    static let maxFirefoxTabs = 2_000

    /// (Import test 2026-12-19) Firefox's `sessionstore.jsonlz4` / `recovery.jsonlz4`: `windows[*].tabs[*]`, each with
    /// `entries` (`url`, `title`), a 1-based `index` of the entry it shows, `pinned` and `hidden`. Returns the pinned
    /// tabs and the other open tabs, web addresses only, each address once. Closed windows and tabs are not read.
    /// Container tabs (`userContextId`) come over as plain tabs: Aere has no containers.
    static func firefoxTabs(_ data: Data) throws -> (pinned: [ImportedBookmark], open: [ImportedBookmark]) {
        let json = try JSONSerialization.jsonObject(with: try mozLz4Decompress(data))
        guard let root = json as? [String: Any], let windows = root["windows"] as? [Any] else { throw FormatError() }
        var pinned: [ImportedBookmark] = []
        var open: [ImportedBookmark] = []
        var seen = Set<String>()
        var read = 0
        for case let window as [String: Any] in windows.prefix(64) {
            for case let tab as [String: Any] in window["tabs"] as? [Any] ?? [] {
                guard read < maxFirefoxTabs else { break }
                read += 1
                guard (tab["hidden"] as? Bool) != true else { continue }
                let entries = (tab["entries"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
                guard !entries.isEmpty else { continue }
                let index = (tab["index"] as? Int) ?? entries.count
                let entry = entries[min(max(index, 1), entries.count) - 1]
                guard let raw = entry["url"] as? String, raw.count <= 8_192, let url = URL(string: raw), isWeb(url),
                      seen.insert(url.absoluteString).inserted else { continue }
                let title = PageText.singleLine((entry["title"] as? String) ?? "", limit: 200)
                let link = ImportedBookmark(title: title.isEmpty ? (url.host() ?? raw) : title, url: url)
                if (tab["pinned"] as? Bool) == true { pinned.append(link) } else { open.append(link) }
            }
        }
        return (pinned, open)
    }

    /// (Import test 2026-12-19) The default search engine in Firefox's `search.json.mozlz4`: `metaData.defaultEngineId`
    /// (older files: `metaData.current`, the engine's name) names one of `engines` (`id`, `_name`, `_urls[*].template`).
    /// The engine's address picks the matching Aere engine; an engine stored without addresses (Firefox's built-in
    /// ones) is matched by its id or name. Nil when the file names no default or no engine Aere offers.
    static func firefoxSearchEngine(_ data: Data) -> SearchEngine? {
        guard let raw = try? mozLz4Decompress(data),
              let root = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        let meta = root["metaData"] as? [String: Any] ?? [:]
        let defaultID = (meta["defaultEngineId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let currentName = (meta["current"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard defaultID != nil || currentName != nil else { return nil }
        let engines = (root["engines"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let engine = engines.first { engine in
            if let defaultID { return (engine["id"] as? String) == defaultID }
            return (engine["_name"] as? String) == currentName
        }
        if let engine {
            let links = engine["_urls"] as? [Any] ?? []
            for case let link as [String: Any] in links {
                guard let template = (link["template"] as? String)?.replacingOccurrences(of: "{searchTerms}", with: "x"),
                      let host = URLComponents(string: template)?.host else { continue }
                if let match = SearchEngine.matching(host: host) { return match }
            }
            // An engine with its own addresses that match none of Aere's is someone else's ("Google via Startpage").
            if !links.isEmpty { return nil }
            if let name = engine["_name"] as? String, let match = searchEngine(named: name) { return match }
        }
        return (defaultID ?? currentName).flatMap(searchEngine(named:))
    }

    /// An Aere engine for a Firefox engine id or name ("ddg", "DuckDuckGo", "google", "Bing", …).
    static func searchEngine(named name: String) -> SearchEngine? {
        let key = name.lowercased()
        if key == "ddg" || key.hasPrefix("ddg@") || key.contains("duckduckgo") { return .duckDuckGo }
        if key.contains("brave") { return .brave }
        if key.contains("bing") { return .bing }
        if key.contains("kagi") { return .kagi }
        if key.contains("ecosia") { return .ecosia }
        if key.contains("google") { return .google }
        return nil
    }

    /// A keyword search bookmark's address. (Import test 2026-12-19) Its "%s" (or "%S") is the search placeholder,
    /// not a valid escape, so URL(string:) turned it into "%25s", a link that searched for "%s"; the placeholder is
    /// dropped instead, which leaves the search page. Only for bookmarks that have a keyword.
    static func keywordSearchURL(_ raw: String) -> URL? {
        URL(string: raw.replacingOccurrences(of: "%s", with: "").replacingOccurrences(of: "%S", with: ""))
    }

    // MARK: Zen

    /// Largest session file Aere will unpack (a real one is a few MB; the owner's was 3 MB unpacked).
    static let maxZenSessionSize = 64 * 1024 * 1024
    static let maxZenSpaces = 32
    static let maxZenTabs = 20_000

    /// Firefox's `mozLz4` container: the 8-byte magic `mozLz40\0`, a 4-byte little-endian size, then one raw
    /// LZ4 block. Written by hand (bounds-checked, output never larger than `maxZenSessionSize` or the
    /// declared size) so a damaged or hostile file can only fail, not crash or balloon.
    static func mozLz4Decompress(_ data: Data) throws -> Data {
        let magic: [UInt8] = Array("mozLz40".utf8) + [0]
        guard data.count > 12, Array(data.prefix(8)) == magic else { throw FormatError() }
        let declared = Int(data[8]) | Int(data[9]) << 8 | Int(data[10]) << 16 | Int(data[11]) << 24
        guard declared >= 0, declared <= maxZenSessionSize else { throw FormatError() }
        let source = [UInt8](data.dropFirst(12))
        var out = [UInt8]()
        out.reserveCapacity(declared)
        var i = 0
        let n = source.count
        func length(_ initial: Int) throws -> Int {
            var value = initial
            if initial == 15 {
                while true {
                    guard i < n else { throw FormatError() }
                    let byte = Int(source[i]); i += 1
                    value += byte
                    if value > declared { throw FormatError() }
                    if byte != 255 { break }
                }
            }
            return value
        }
        while i < n {
            let token = Int(source[i]); i += 1
            let literals = try length(token >> 4)
            guard i + literals <= n, out.count + literals <= declared else { throw FormatError() }
            out.append(contentsOf: source[i..<(i + literals)])
            i += literals
            if i >= n { break }
            guard i + 2 <= n else { throw FormatError() }
            let offset = Int(source[i]) | Int(source[i + 1]) << 8
            i += 2
            guard offset > 0, offset <= out.count else { throw FormatError() }
            let match = try length(token & 15) + 4
            guard out.count + match <= declared else { throw FormatError() }
            var from = out.count - offset
            for _ in 0..<match { out.append(out[from]); from += 1 }
        }
        guard out.count == declared else { throw FormatError() }
        return Data(out)
    }

    /// Zen's `zen-sessions.jsonlz4`: `spaces` (workspaces: `uuid`, `name`) and `tabs`. A pinned tab
    /// (`pinned`, not `zenEssential`) belongs to the workspace in `zenWorkspace`; `groupId` puts it in a pinned
    /// folder from `groups` (`id`, `name`). A pinned tab's address is its remembered home
    /// (`_zenPinnedInitialState.entry.url`), else the entry it shows. Essentials (`zenEssential`, shared by
    /// every workspace in Zen) go into an "Essentials" folder in the first Space. Open tabs that aren't pinned
    /// are not imported (as with Arc).
    static func zenSpaces(_ data: Data) throws -> [ImportedSpace] {
        let json = try JSONSerialization.jsonObject(with: try mozLz4Decompress(data))
        guard let root = json as? [String: Any], let rawSpaces = root["spaces"] as? [Any] else { throw FormatError() }
        var spaces: [(uuid: String, name: String)] = []
        for case let space as [String: Any] in rawSpaces.prefix(maxZenSpaces) {
            guard let uuid = space["uuid"] as? String, !spaces.contains(where: { $0.uuid == uuid }) else { continue }
            let name = (space["name"] as? String).map { PageText.singleLine($0, limit: 60) }.flatMap { $0.isEmpty ? nil : $0 }
            spaces.append((uuid, name ?? "Zen Space \(spaces.count + 1)"))
        }
        guard !spaces.isEmpty else { throw FormatError() }
        var groupNames: [String: String] = [:]
        for case let group as [String: Any] in root["groups"] as? [Any] ?? [] {
            if let id = group["id"] as? String, (group["splitView"] as? Bool) != true {
                groupNames[id] = (group["name"] as? String) ?? ""
            }
        }

        final class Builder {
            var items: [ImportedBookmark] = []
            var folderIndex: [String: Int] = [:]
        }
        var builders: [String: Builder] = [:]
        for space in spaces { builders[space.uuid] = Builder() }
        let essentials = Builder()

        func address(_ tab: [String: Any]) -> (URL, String)? {
            let entries = tab["entries"] as? [[String: Any]] ?? []
            var entry = (tab["_zenPinnedInitialState"] as? [String: Any])?["entry"] as? [String: Any]
            if entry?["url"] as? String == nil {
                let index = (tab["index"] as? Int) ?? entries.count
                entry = entries.isEmpty ? nil : entries[min(max(index, 1), entries.count) - 1]
            }
            guard let entry, let text = entry["url"] as? String, let url = URL(string: text) else { return nil }
            return (url, (entry["title"] as? String) ?? "")
        }
        for case let tab as [String: Any] in (root["tabs"] as? [Any] ?? []).prefix(maxZenTabs) {
            guard (tab["pinned"] as? Bool) == true, (tab["hidden"] as? Bool) != true,
                  (tab["zenIsEmpty"] as? Bool) != true, let (url, title) = address(tab) else { continue }
            let link = ImportedBookmark(title: title, url: url)
            if (tab["zenEssential"] as? Bool) == true {
                essentials.items.append(link)
                continue
            }
            guard let workspace = tab["zenWorkspace"] as? String, let builder = builders[workspace] else { continue }
            if let group = tab["groupId"] as? String, let name = groupNames[group] {
                if let index = builder.folderIndex[group] {
                    builder.items[index].children.append(link)
                } else {
                    builder.folderIndex[group] = builder.items.count
                    builder.items.append(.folder(name, [link]))
                }
            } else {
                builder.items.append(link)
            }
        }
        var result: [ImportedSpace] = []
        for (index, space) in spaces.enumerated() {
            var pinned = builders[space.uuid]?.items ?? []
            if index == 0, !essentials.items.isEmpty { pinned.insert(.folder("Essentials", essentials.items), at: 0) }
            result.append(ImportedSpace(name: space.name, pinned: pinned))
        }
        return result
    }

    // MARK: Safari

    /// Safari `Bookmarks.plist`: the Favourites bar ("BookmarksBar") at the top level, the Bookmarks Menu and
    /// other lists as folders. The Reading List and History proxy are skipped.
    static func safariBookmarks(_ data: Data) throws -> [ImportedBookmark] {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw FormatError()
        }
        func node(_ value: Any, depth: Int) -> ImportedBookmark? {
            guard depth < 32, let dict = value as? [String: Any] else { return nil }
            switch dict["WebBookmarkType"] as? String {
            case "WebBookmarkTypeLeaf":
                guard let url = (dict["URLString"] as? String).flatMap(URL.init(string:)) else { return nil }
                let title = (dict["URIDictionary"] as? [String: Any])?["title"] as? String ?? url.host() ?? ""
                return ImportedBookmark(title: title, url: url)
            case "WebBookmarkTypeList":
                let children = (dict["Children"] as? [Any] ?? []).compactMap { node($0, depth: depth + 1) }
                return .folder(dict["Title"] as? String ?? "Folder", children)
            default:
                return nil
            }
        }
        var result: [ImportedBookmark] = []
        for child in root["Children"] as? [Any] ?? [] {
            guard let dict = child as? [String: Any] else { continue }
            let title = dict["Title"] as? String ?? ""
            switch title {
            case "BookmarksBar":
                result += (dict["Children"] as? [Any] ?? []).compactMap { node($0, depth: 1) }
            case "com.apple.ReadingList", "History":
                continue
            case "BookmarksMenu":
                let items = (dict["Children"] as? [Any] ?? []).compactMap { node($0, depth: 1) }
                if !items.isEmpty { result.append(.folder("Bookmarks Menu", items)) }
            default:
                if let item = node(child, depth: 0) { result.append(item) }
            }
        }
        return result
    }

    /// Safari `History.db`: `history_items` with their latest `history_visits` row (`visit_time` is seconds
    /// since 2001-01-01).
    static func safariHistory(_ database: URL, since: Date, limit: Int) throws -> [ImportedHistoryEntry] {
        try safariHistoryCounting(database, since: since, limit: limit).entries
    }

    /// `safariHistory`, plus how many visited web pages it left behind (older than `since` or past `limit`).
    static func safariHistoryCounting(_ database: URL, since: Date, limit: Int) throws -> HistoryRead {
        let db = try SQLiteConnection(url: database)
        defer { db.close() }
        var total = 0
        try db.query("""
            SELECT COUNT(*) FROM (
                SELECT MAX(v.visit_time) AS last_visit FROM history_items i JOIN history_visits v ON v.history_item = i.id
                WHERE \(webURLFilter("i.url")) GROUP BY i.id HAVING last_visit >= ?)
            """, [.real(since.timeIntervalSinceReferenceDate)]) { total = $0.int(0) }
        var entries: [ImportedHistoryEntry] = []
        try db.query("""
            SELECT i.url,
                   (SELECT COALESCE(v2.title, '') FROM history_visits v2 WHERE v2.history_item = i.id
                    ORDER BY v2.visit_time DESC LIMIT 1),
                   i.visit_count, MAX(v.visit_time) AS last_visit
            FROM history_items i JOIN history_visits v ON v.history_item = i.id
            WHERE \(webURLFilter("i.url"))
            GROUP BY i.id HAVING last_visit >= ? ORDER BY last_visit DESC LIMIT ?
            """, [.real(since.timeIntervalSinceReferenceDate), .int(limit)]) { row in
            guard let url = row.string(0).flatMap(URL.init(string:)), isWeb(url) else { return }
            entries.append(ImportedHistoryEntry(url: url, title: row.string(1) ?? "", visitCount: max(1, row.int(2)),
                                                lastVisit: Date(timeIntervalSinceReferenceDate: row.double(3))))
        }
        return HistoryRead(entries: entries, leftOut: leftOut(total: total, read: entries.count))
    }

    // MARK: Arc

    /// Arc's `StorableSidebar.json`: `sidebar.containers[*]` hold `spaces` and `items` arrays (ids and objects
    /// interleaved). Each Space's `containerIDs` alternates a kind and an id ("pinned", "<id>", "unpinned",
    /// "<id>"); the pinned container's `childrenIds` are tabs (`data.tab.savedURL`) and folders (`data.list`).
    static func arcSpaces(_ data: Data) throws -> [ImportedSpace] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FormatError() }
        let sidebar = json["sidebar"] as? [String: Any] ?? json
        let containers = sidebar["containers"] as? [Any] ?? []
        var spaces: [[String: Any]] = []
        var items: [String: [String: Any]] = [:]
        for case let container as [String: Any] in containers {
            for case let space as [String: Any] in container["spaces"] as? [Any] ?? [] { spaces.append(space) }
            for case let item as [String: Any] in container["items"] as? [Any] ?? [] {
                if let id = item["id"] as? String { items[id] = item }
            }
        }
        guard !spaces.isEmpty else { throw FormatError() }

        func bookmark(_ id: String, depth: Int) -> ImportedBookmark? {
            guard depth < 32, let item = items[id] else { return nil }
            let data = item["data"] as? [String: Any] ?? [:]
            let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let tab = data["tab"] as? [String: Any] {
                guard let url = (tab["savedURL"] as? String).flatMap(URL.init(string:)) else { return nil }
                return ImportedBookmark(title: title ?? tab["savedTitle"] as? String ?? url.host() ?? "", url: url)
            }
            let children = (item["childrenIds"] as? [Any] ?? []).compactMap { ($0 as? String).flatMap { bookmark($0, depth: depth + 1) } }
            return children.isEmpty ? nil : .folder(title ?? "Folder", children)
        }

        var result: [ImportedSpace] = []
        for space in spaces {
            let ids = space["containerIDs"] as? [Any] ?? []
            var pinnedID: String?
            for (index, value) in ids.enumerated() where (value as? String) == "pinned" && index + 1 < ids.count {
                pinnedID = ids[index + 1] as? String
            }
            let name = (space["title"] as? String).map { PageText.singleLine($0, limit: 60) }.flatMap { $0.isEmpty ? nil : $0 }
                ?? "Arc Space \(result.count + 1)"
            let pinned = pinnedID.flatMap { id in items[id] }.map { container in
                (container["childrenIds"] as? [Any] ?? []).compactMap { ($0 as? String).flatMap { bookmark($0, depth: 0) } }
            } ?? []
            result.append(ImportedSpace(name: name, pinned: pinned))
        }
        return result
    }

    // MARK: Dia

    /// Dia's own `StorableProfileContainers.json` (#1224): `containers[*].tabs[*].contents[*].variant.webContent._0`
    /// holds `{title, url}` for each tab Dia has open. Dia keeps no Spaces or pinned list in a readable plain file
    /// (its sidebar state is in the app's own store), so these open tabs are the only Dia-specific data; they are
    /// returned as one list of links, web addresses only, each address once. Every shape problem skips that entry.
    static func diaOpenTabs(_ data: Data) throws -> [ImportedBookmark] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let containers = json["containers"] as? [Any] else { throw FormatError() }
        var seen = Set<String>()
        var result: [ImportedBookmark] = []
        for case let container as [String: Any] in containers.prefix(64) {
            for case let tab as [String: Any] in (container["tabs"] as? [Any] ?? []).prefix(2_000) {
                for case let content as [String: Any] in (tab["contents"] as? [Any] ?? []).prefix(16) {
                    let variant = content["variant"] as? [String: Any]
                    guard let web = (variant?["webContent"] as? [String: Any])?["_0"] as? [String: Any],
                          let raw = web["url"] as? String, raw.count <= 8_192,
                          let url = URL(string: raw), isWeb(url), seen.insert(url.absoluteString).inserted else { continue }
                    let title = PageText.singleLine((web["title"] as? String) ?? "", limit: 200)
                    result.append(ImportedBookmark(title: title.isEmpty ? (url.host() ?? raw) : title, url: url))
                }
            }
        }
        return result
    }

    // MARK: Netscape bookmarks HTML

    /// The `<!DOCTYPE NETSCAPE-Bookmark-file-1>` format: `<DT><H3>Folder</H3><DL><p> … </DL>` and
    /// `<DT><A HREF="…">Title</A>`. A small tolerant scanner, not an HTML parser: tags are matched
    /// case-insensitively and anything else is ignored.
    static func netscapeBookmarks(_ html: String) -> [ImportedBookmark] {
        final class Folder {
            var title: String
            var children: [ImportedBookmark] = []
            init(_ title: String) { self.title = title }
        }
        var stack: [Folder] = [Folder("")]
        var pendingFolder: String?
        let text = html as NSString
        let length = text.length
        var index = 0
        func lowerTag(at location: Int) -> String {
            let end = min(length, location + 8)
            return text.substring(with: NSRange(location: location, length: end - location)).lowercased()
        }
        func indexOf(_ needle: String, from start: Int) -> Int? {
            guard start < length else { return nil }
            let range = text.range(of: needle, options: .caseInsensitive, range: NSRange(location: start, length: length - start))
            return range.location == NSNotFound ? nil : range.location
        }
        while index < length, let open = indexOf("<", from: index) {
            let tag = lowerTag(at: open)
            guard let close = indexOf(">", from: open) else { break }
            if tag.hasPrefix("<h3") {
                let end = indexOf("</h3", from: close) ?? length
                pendingFolder = decodeEntities(text.substring(with: NSRange(location: close + 1, length: end - close - 1)))
                index = end
            } else if tag.hasPrefix("<dl") {
                stack.append(Folder(pendingFolder ?? ""))
                pendingFolder = nil
                index = close + 1
            } else if tag.hasPrefix("</dl") {
                if stack.count > 1 {
                    let done = stack.removeLast()
                    if stack.count == 1 && done.title.isEmpty {
                        stack[0].children += done.children
                    } else {
                        stack[stack.count - 1].children.append(.folder(done.title, done.children))
                    }
                }
                index = close + 1
            } else if tag.hasPrefix("<a ") || tag.hasPrefix("<a\t") || tag.hasPrefix("<a\n") {
                let attributes = text.substring(with: NSRange(location: open, length: close - open))
                let end = indexOf("</a", from: close) ?? length
                let title = decodeEntities(text.substring(with: NSRange(location: close + 1, length: end - close - 1)))
                // A keyword bookmark (Firefox's export writes SHORTCUTURL) has a search placeholder in its address.
                let isKeyword = attribute("shortcuturl", in: attributes) != nil
                if let href = attribute("href", in: attributes).map(decodeEntities),
                   let url = isKeyword ? keywordSearchURL(href) : URL(string: href) {
                    stack[stack.count - 1].children.append(ImportedBookmark(title: title, url: url))
                }
                index = end
            } else {
                index = close + 1
            }
        }
        // Unclosed lists (a truncated file) are folded back up.
        while stack.count > 1 {
            let done = stack.removeLast()
            if stack.count == 1 && done.title.isEmpty {
                stack[0].children += done.children
            } else {
                stack[stack.count - 1].children.append(.folder(done.title, done.children))
            }
        }
        return stack[0].children
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let lower = tag.lowercased()
        guard let range = lower.range(of: name + "=") else { return nil }
        var rest = tag[range.upperBound...]
        if let quote = rest.first, quote == "\"" || quote == "'" {
            rest = rest.dropFirst()
            return rest.firstIndex(of: quote).map { String(rest[..<$0]) }
        }
        return String(rest.prefix { !$0.isWhitespace && $0 != ">" })
    }

    static func decodeEntities(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.contains("&") else { return result }
        for (entity, value) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                                ("&nbsp;", " ")] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
