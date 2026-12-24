@testable import Aere_Browser
import Foundation
import XCTest

/// (M8) A fake home folder holding generated browser profiles in each browser's real on-disk format: Chrome
/// (`Local State`, `Bookmarks` JSON, `History` SQLite, `Preferences`), Firefox (`profiles.ini`,
/// `places.sqlite`), Safari (`Bookmarks.plist`, `History.db`), Arc (`StorableSidebar.json` + `User Data`), and
/// broken ones. Onboarding is pointed at it with `--import-home=<root>`; tests never read the real ~/Library.
nonisolated struct FakeBrowserHome {
    let root: URL
    let now = Date()

    static func make() throws -> FakeBrowserHome {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("aere-import-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return FakeBrowserHome(root: root)
    }

    func remove() {
        // A test may have locked the Safari folder; unlock before deleting.
        let safari = root.appendingPathComponent("Library/Safari")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: safari.path)
        if root.path.hasPrefix("/tmp/aere-import-home-") { try? FileManager.default.removeItem(at: root) }
    }

    var launchArgument: String { "--import-home=\(root.path)" }

    private func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeJSON(_ object: Any, to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]).write(to: url)
    }

    private func database(_ url: URL, _ schema: String, _ fill: (SQLiteConnection) throws -> Void) throws {
        try? FileManager.default.removeItem(at: url)
        let db = try SQLiteConnection(url: url)
        defer { db.close() }
        try db.execute(schema)
        try db.transaction { try fill(db) }
    }

    // MARK: Chromium

    struct Visit {
        var url: String
        var title: String
        var count: Int
        var hoursAgo: Double
    }

    static let chromeVisits = [
        Visit(url: "https://quokka.example/facts", title: "Quokka facts", count: 9, hoursAgo: 2),
        Visit(url: "https://wombat.example/burrows", title: "Wombat burrows", count: 4, hoursAgo: 30),
        Visit(url: "https://numbat.example/", title: "Numbat news", count: 2, hoursAgo: 80),
        // Visited but never bookmarked: only history can find it.
        Visit(url: "https://bandicoot.example/guide", title: "Bandicoot burrow guide", count: 5, hoursAgo: 6),
        // Older than 90 days: imported too (no age limit since the 2026-12-19 import test).
        Visit(url: "https://ancient.example/", title: "Ancient page", count: 12, hoursAgo: 24 * 120),
        // Not a web page: skipped.
        Visit(url: "chrome://settings/", title: "Settings", count: 3, hoursAgo: 1),
    ]

    func chromiumHistory(at url: URL, visits: [Visit]) throws {
        try database(url, """
            CREATE TABLE urls(id INTEGER PRIMARY KEY AUTOINCREMENT, url LONGVARCHAR, title LONGVARCHAR,
                              visit_count INTEGER DEFAULT 0 NOT NULL, typed_count INTEGER DEFAULT 0 NOT NULL,
                              last_visit_time INTEGER NOT NULL, hidden INTEGER DEFAULT 0 NOT NULL);
            CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL);
            """) { db in
            for visit in visits {
                let time = BrowserImportFormats.chromiumTime(now.addingTimeInterval(-visit.hoursAgo * 3600))
                try db.run("INSERT INTO urls(url, title, visit_count, last_visit_time, hidden) VALUES(?, ?, ?, ?, 0)",
                           [.text(visit.url), .text(visit.title), .int(visit.count), .integer(time)])
            }
            try db.run("INSERT INTO urls(url, title, visit_count, last_visit_time, hidden) VALUES(?, ?, 1, ?, 1)",
                       [.text("https://hidden.example/"), .text("Hidden"), .integer(BrowserImportFormats.chromiumTime(now))])
        }
    }

    static let chromeBookmarks: [String: Any] = [
        "version": 1,
        "roots": [
            "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
                ["type": "url", "name": "Aere Field Notes", "url": "https://notes.aere.example/"],
                ["type": "folder", "name": "Marsupials", "children": [
                    ["type": "url", "name": "Quokka facts", "url": "https://quokka.example/facts"],
                    ["type": "url", "name": "Wombat burrows", "url": "https://wombat.example/burrows"],
                    ["type": "url", "name": "Not a web page", "url": "javascript:alert(1)"],
                ]],
            ]],
            "other": ["type": "folder", "name": "Other bookmarks", "children": [
                ["type": "url", "name": "Numbat news", "url": "https://numbat.example/"],
            ]],
            "synced": ["type": "folder", "name": "Mobile bookmarks", "children": []],
        ],
    ]

    /// Chrome with two profiles ("Person 1" = Default, "Work" = Profile 1), DuckDuckGo as its search engine.
    @discardableResult
    func addChrome() throws -> URL {
        let data = try folder("Library/Application Support/Google/Chrome")
        try writeJSON(["profile": ["info_cache": ["Default": ["name": "Person 1"], "Profile 1": ["name": "Work"]]]],
                      to: data.appendingPathComponent("Local State"))
        let standard = try folder("Library/Application Support/Google/Chrome/Default")
        try writeJSON(Self.chromeBookmarks, to: standard.appendingPathComponent("Bookmarks"))
        try chromiumHistory(at: standard.appendingPathComponent("History"), visits: Self.chromeVisits)
        try writeJSON(["default_search_provider_data": ["template_url_data": [
            "keyword": "duckduckgo.com", "url": "https://duckduckgo.com/?q={searchTerms}"]]],
                      to: standard.appendingPathComponent("Preferences"))
        let work = try folder("Library/Application Support/Google/Chrome/Profile 1")
        try writeJSON(["roots": ["bookmark_bar": ["children": [
            ["type": "url", "name": "Work Tracker", "url": "https://tracker.work.example/"],
        ]]]], to: work.appendingPathComponent("Bookmarks"))
        return data
    }

    /// Brave whose files are garbage (a truncated JSON, a "database" that is not one).
    func addMalformedBrave() throws {
        let profile = try folder("Library/Application Support/BraveSoftware/Brave-Browser/Default")
        try Data("{\"roots\": {\"bookmark_bar\": [".utf8).write(to: profile.appendingPathComponent("Bookmarks"))
        try Data("this is not sqlite".utf8).write(to: profile.appendingPathComponent("History"))
    }

    /// Edge with an empty profile folder.
    func addEmptyEdge() throws {
        _ = try folder("Library/Application Support/Microsoft Edge/Default")
    }

    // MARK: Arc

    /// `favorites`: two Arc profiles' Favorites as well (four addresses, one of them in both, and a page of Arc's own).
    func addArc(favorites: Bool = false) throws {
        let data = try folder("Library/Application Support/Arc")
        let topApps: [Any] = [["default": true], "c-f1",
                              ["custom": ["_0": ["directoryBasename": "Profile 1", "machineID": "m"]]], "c-f2"]
        let favoriteItems: [Any] = [
            "c-f1",
            ["id": "c-f1", "childrenIds": ["v-1", "v-2", "f-9"], "data": ["itemContainer": [:]]],
            "v-1",
            ["id": "v-1", "data": ["tab": ["savedURL": "https://wallaby.example/inbox", "savedTitle": "Wallaby Mail"]]],
            "v-2",
            ["id": "v-2", "title": "My calendar", "data": ["tab": ["savedURL": "https://bilby.example/week", "savedTitle": "x"]]],
            "f-9",
            ["id": "f-9", "title": "Music", "childrenIds": ["v-3"], "data": ["list": [:]]],
            "v-3",
            ["id": "v-3", "data": ["tab": ["savedURL": "https://lyrebird.example/", "savedTitle": "Lyrebird"]]],
            "c-f2",
            ["id": "c-f2", "childrenIds": ["v-4", "v-5", "v-6"], "data": ["itemContainer": [:]]],
            "v-4",
            ["id": "v-4", "data": ["tab": ["savedURL": "https://wallaby.example/inbox", "savedTitle": "Wallaby again"]]],
            "v-5",
            ["id": "v-5", "data": ["tab": ["savedURL": "https://numbat.example/", "savedTitle": "Numbat"]]],
            "v-6",
            ["id": "v-6", "data": ["tab": ["savedURL": "arc://boosts", "savedTitle": "Boosts"]]],
        ]
        let spaces: [Any] = [
            "space-1",
            ["id": "space-1", "title": "Research", "containerIDs": ["unpinned", "c-u1", "pinned", "c-p1"]],
            "space-2",
            ["id": "space-2", "title": "Errands", "containerIDs": ["pinned", "c-p2", "unpinned", "c-u2"]],
        ]
        let items: [Any] = [
            "c-p1",
            ["id": "c-p1", "childrenIds": ["t-1", "f-1"], "data": ["itemContainer": [:]]],
            "t-1",
            ["id": "t-1", "title": NSNull(), "data": ["tab": ["savedURL": "https://kangaroo.example/", "savedTitle": "Kangaroo Daily"]]],
            "f-1",
            ["id": "f-1", "title": "Papers", "childrenIds": ["t-2", "t-3"], "data": ["list": [:]]],
            "t-2",
            ["id": "t-2", "title": "Koala Paper", "data": ["tab": ["savedURL": "https://koala.example/paper", "savedTitle": "x"]]],
            "t-3",
            ["id": "t-3", "data": ["tab": ["savedURL": "https://emu.example/paper", "savedTitle": "Emu Paper"]]],
            "c-u1",
            ["id": "c-u1", "childrenIds": ["t-9"]],
            "t-9",
            ["id": "t-9", "data": ["tab": ["savedURL": "https://unpinned.example/", "savedTitle": "Unpinned"]]],
            "c-p2",
            ["id": "c-p2", "childrenIds": ["t-4"]],
            "t-4",
            ["id": "t-4", "data": ["tab": ["savedURL": "https://groceries.example/list", "savedTitle": "Groceries"]]],
        ]
        let content: [String: Any] = ["topAppsContainerIDs": favorites ? topApps : [Any](), "spaces": spaces,
                                      "items": favorites ? items + favoriteItems : items]
        let sidebar: [String: Any] = ["sidebar": ["containers": [["global": [:]], content]]]
        try writeJSON(sidebar, to: data.appendingPathComponent("StorableSidebar.json"))
        let profile = try folder("Library/Application Support/Arc/User Data/Default")
        try chromiumHistory(at: profile.appendingPathComponent("History"), visits: [
            Visit(url: "https://kangaroo.example/", title: "Kangaroo Daily", count: 5, hoursAgo: 3),
            Visit(url: "https://platypus.example/eggs", title: "Platypus eggs", count: 2, hoursAgo: 5),
        ])
    }

    // MARK: Firefox

    @discardableResult
    func addFirefox(support: String = "Firefox") throws -> URL {
        let data = try folder("Library/Application Support/\(support)")
        try Data("""
            [Install4F96D1932A9F858E]
            Default=Profiles/abcd1234.default-release
            Locked=1

            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/abcd1234.default-release

            [Profile1]
            Name=elsewhere
            IsRelative=0
            Path=/etc

            [General]
            StartWithLastProfile=1
            Version=2
            """.utf8).write(to: data.appendingPathComponent("profiles.ini"))
        let profile = try folder("Library/Application Support/\(support)/Profiles/abcd1234.default-release")
        let micro = { (hours: Double) -> Int64 in Int64(now.addingTimeInterval(-hours * 3600).timeIntervalSince1970 * 1_000_000) }
        try database(profile.appendingPathComponent("places.sqlite"), """
            CREATE TABLE moz_places(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0,
                                    hidden INTEGER DEFAULT 0 NOT NULL, last_visit_date INTEGER);
            CREATE TABLE moz_bookmarks(id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER DEFAULT NULL, parent INTEGER,
                                       position INTEGER, title LONGVARCHAR, guid TEXT);
            """) { db in
            let places: [(Int, String, String, Int, Int64?)] = [
                (1, "https://echidna.example/", "Echidna spines", 6, micro(4)),
                (2, "https://bilby.example/ears", "Bilby ears", 2, micro(50)),
                (3, "https://dingo.example/", "Dingo", 0, nil),
                (4, "place:sort=8", "Recent tags", 0, nil),
            ]
            for place in places {
                try db.run("INSERT INTO moz_places(id, url, title, visit_count, last_visit_date) VALUES(?, ?, ?, ?, ?)",
                           [.int(place.0), .text(place.1), .text(place.2), .int(place.3), place.4.map(SQLiteValue.integer) ?? .null])
            }
            let bookmarks: [(Int, Int, Int?, Int, Int, String, String)] = [
                (1, 2, nil, 0, 0, "", "root________"),
                (2, 2, nil, 1, 0, "menu", "menu________"),
                (3, 2, nil, 1, 1, "toolbar", "toolbar_____"),
                (4, 2, nil, 1, 2, "tags", "tags________"),
                (5, 2, nil, 1, 3, "unfiled", "unfiled_____"),
                (6, 1, 1, 3, 0, "Echidna spines", "b1"),
                (7, 2, nil, 3, 1, "Outback", "f1"),
                (8, 1, 2, 7, 0, "Bilby ears", "b2"),
                (9, 1, 3, 2, 0, "Dingo", "b3"),
                (10, 3, nil, 3, 2, "", "sep"),
            ]
            for row in bookmarks {
                try db.run("INSERT INTO moz_bookmarks(id, type, fk, parent, position, title, guid) VALUES(?, ?, ?, ?, ?, ?, ?)",
                           [.int(row.0), .int(row.1), row.2.map(SQLiteValue.int) ?? .null, .int(row.3), .int(row.4),
                            .text(row.5), .text(row.6)])
            }
        }
        return profile
    }

    // MARK: Zen

    /// Zen: Firefox's profile layout (`profiles.ini` with an Install default, `places.sqlite`) under
    /// `Application Support/zen`, plus `zen-sessions.jsonlz4`. Spaces "Research" (a pinned link, a pinned
    /// folder "Papers" with two links, an unpinned and a hidden tab that are skipped) and "Errands" (one pinned
    /// link whose home differs from the page it shows), plus one essential.
    static let zenSession: [String: Any] = {
        func tab(_ url: String, title: String, workspace: String?, pinned: Bool = true, essential: Bool = false,
                 hidden: Bool = false, group: String? = nil, home: String? = nil, index: Int = 1,
                 extraEntries: [String] = []) -> [String: Any] {
            var entries: [[String: Any]] = [["url": url, "title": title]]
            entries += extraEntries.map { ["url": $0, "title": "later"] }
            var t: [String: Any] = ["entries": entries, "index": index, "pinned": pinned, "hidden": hidden,
                                    "zenEssential": essential, "zenIsEmpty": false]
            if let workspace { t["zenWorkspace"] = workspace }
            if let group { t["groupId"] = group }
            if let home { t["_zenPinnedInitialState"] = ["entry": ["url": home, "title": "Home " + title], "image": ""] }
            return t
        }
        return [
            "spaces": [
                ["uuid": "{ws-research}", "name": "Research", "icon": "x", "position": 1],
                ["uuid": "{ws-errands}", "name": "Errands", "position": 2],
            ],
            "groups": [["id": "g-papers", "name": "Papers", "pinned": true, "splitView": false, "essential": false]],
            "tabs": [
                tab("https://quoll.example/", title: "Quoll Quarterly", workspace: "{ws-research}"),
                tab("https://thylacine.example/a", title: "Thylacine A", workspace: "{ws-research}", group: "g-papers"),
                tab("https://thylacine.example/b", title: "Thylacine B", workspace: "{ws-research}", group: "g-papers"),
                tab("https://open.example/", title: "Open tab", workspace: "{ws-research}", pinned: false),
                tab("https://hidden.example/", title: "Hidden", workspace: "{ws-research}", hidden: true),
                tab("about:blank", title: "Blank", workspace: "{ws-research}"),
                tab("https://moved.example/page-two", title: "Moved", workspace: "{ws-errands}",
                    home: "https://moved.example/", index: 2, extraEntries: ["https://moved.example/page-three"]),
                tab("https://stray.example/", title: "Unknown workspace", workspace: "{nope}"),
                tab("https://dugong.example/", title: "Dugong Daily", workspace: nil, essential: true),
            ],
        ]
    }()

    @discardableResult
    func addZen(session: Data? = nil) throws -> URL {
        let profile = try addFirefox(support: "zen")
        let data = try session ?? Self.mozLz4(JSONSerialization.data(withJSONObject: Self.zenSession))
        try data.write(to: profile.appendingPathComponent("zen-sessions.jsonlz4"))
        return profile
    }

    /// A mozLz4 file: magic, little-endian size, one LZ4 block (greedy 4-byte-hash matches, so the decoder's
    /// match copy, including overlapping runs, is exercised).
    static func mozLz4(_ raw: Data) -> Data {
        let src = [UInt8](raw)
        var out = [UInt8]("mozLz40".utf8) + [0]
        let size = src.count
        out += [UInt8(size & 255), UInt8(size >> 8 & 255), UInt8(size >> 16 & 255), UInt8(size >> 24 & 255)]
        func appendLength(_ value: Int) {
            var rest = value - 15
            while rest >= 255 { out.append(255); rest -= 255 }
            out.append(UInt8(rest))
        }
        func emit(literals: ArraySlice<UInt8>, match: (offset: Int, length: Int)?) {
            let l = literals.count
            let m = match.map { $0.length - 4 } ?? 0
            out.append(UInt8((min(l, 15) << 4) | (match == nil ? 0 : min(m, 15))))
            if l >= 15 { appendLength(l) }
            out += literals
            if let match {
                out += [UInt8(match.offset & 255), UInt8(match.offset >> 8)]
                if m >= 15 { appendLength(m) }
            }
        }
        var table: [UInt32: Int] = [:]
        var anchor = 0
        var i = 0
        // The last 5 bytes are always literals, and a match may not start in the last 12 (LZ4 block rules).
        while i + 12 < size {
            let key = UInt32(src[i]) | UInt32(src[i + 1]) << 8 | UInt32(src[i + 2]) << 16 | UInt32(src[i + 3]) << 24
            if let candidate = table[key], i - candidate <= 65535 {
                var length = 4
                while i + length < size - 5, src[candidate + length] == src[i + length] { length += 1 }
                emit(literals: src[anchor..<i], match: (i - candidate, length))
                i += length
                anchor = i
            } else {
                table[key] = i
                i += 1
            }
        }
        emit(literals: src[anchor..<size], match: nil)
        return Data(out)
    }

    // MARK: Safari

    func addSafari() throws {
        let data = try folder("Library/Safari")
        let plist: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeList", "Title": "", "Children": [
            ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History"],
            ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Children": [
                ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://wallaby.example/",
                 "URIDictionary": ["title": "Wallaby Weekly"]],
                ["WebBookmarkType": "WebBookmarkTypeList", "Title": "Birds", "Children": [
                    ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://lyrebird.example/",
                     "URIDictionary": ["title": "Lyrebird songs"]],
                ]],
            ]],
            ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksMenu", "Children": [
                ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://cassowary.example/",
                 "URIDictionary": ["title": "Cassowary"]],
            ]],
            ["WebBookmarkType": "WebBookmarkTypeList", "Title": "com.apple.ReadingList", "Children": [
                ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://reading.example/",
                 "URIDictionary": ["title": "Reading list item"]],
            ]],
        ]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: data.appendingPathComponent("Bookmarks.plist"))
        try database(data.appendingPathComponent("History.db"), """
            CREATE TABLE history_items(id INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL UNIQUE, domain_expansion TEXT,
                                       visit_count INTEGER NOT NULL);
            CREATE TABLE history_visits(id INTEGER PRIMARY KEY AUTOINCREMENT, history_item INTEGER NOT NULL,
                                        visit_time REAL NOT NULL, title TEXT);
            """) { db in
            let items: [(Int, String, Int)] = [(1, "https://wallaby.example/", 3), (2, "https://tasmanian-devil.example/", 1)]
            for item in items {
                try db.run("INSERT INTO history_items(id, url, visit_count) VALUES(?, ?, ?)",
                           [.int(item.0), .text(item.1), .int(item.2)])
            }
            let visits: [(Int, Double, String)] = [(1, 26, "Wallaby (old title)"), (1, 2, "Wallaby Weekly"), (2, 6, "Devils")]
            for visit in visits {
                try db.run("INSERT INTO history_visits(history_item, visit_time, title) VALUES(?, ?, ?)",
                           [.int(visit.0), .real(now.addingTimeInterval(-visit.1 * 3600).timeIntervalSinceReferenceDate),
                            .text(visit.2)])
            }
        }
    }

    /// Makes ~/Library/Safari unreadable, as it is without Full Disk Access.
    func lockSafari() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000],
                                              ofItemAtPath: root.appendingPathComponent("Library/Safari").path)
    }

    func unlockSafari() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: root.appendingPathComponent("Library/Safari").path)
    }

    // MARK: Netscape

    func writeBookmarksHTML() throws -> URL {
        let url = root.appendingPathComponent("exported-bookmarks.html")
        try Data("""
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
            <TITLE>Bookmarks</TITLE>
            <H1>Bookmarks</H1>
            <DL><p>
                <DT><H3 ADD_DATE="1700000000">Trips &amp; Plans</H3>
                <DL><p>
                    <DT><A HREF="https://uluru.example/" ADD_DATE="1700000001">Uluru</A>
                    <DT><A HREF="https://reef.example/?a=1&amp;b=2">Great Barrier Reef</A>
                </DL><p>
                <DT><A HREF="https://possum.example/">Possum &lt;3</A>
                <DT><A HREF="file:///etc/passwd">Local file</A>
            </DL><p>
            """.utf8).write(to: url)
        return url
    }
}
