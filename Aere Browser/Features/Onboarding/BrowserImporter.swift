//
//  BrowserImporter.swift
//  Aere Browser
//
//  (M8) Finds other browsers' data on this Mac and reads their bookmarks, history, Arc sidebar and default
//  search engine. Everything here is `nonisolated` and runs in a detached task: browsers keep their SQLite
//  files locked, so databases are copied to a private temporary folder first and read from the copy.
//
//  What is read, per family (paths are relative to `ImportSources.home`, the user's home by default):
//    • Chromium (Chrome, Brave, Edge, Vivaldi, Opera, Chromium, Arc's "User Data"): `Local State` (profiles),
//      `<profile>/Bookmarks` (JSON), `<profile>/History` (SQLite `urls`), `<profile>/Preferences` (search).
//    • Firefox: `profiles.ini`, `<profile>/places.sqlite` (`moz_bookmarks` + `moz_places`), the open and pinned tabs
//      from its session file (`sessionstore.jsonlz4`, or `sessionstore-backups/recovery.jsonlz4` while it runs) and
//      the default search engine from `search.json.mozlz4`.
//    • Zen (Firefox-based): the same, plus `<profile>/zen-sessions.jsonlz4` (mozLz4 JSON) for its workspaces
//      (Spaces) and pinned tabs / pinned folders / essentials.
//    • Safari: `Library/Safari/Bookmarks.plist`, `Library/Safari/History.db` (Full Disk Access required).
//    • Arc: `Library/Application Support/Arc/StorableSidebar.json` (Spaces, pinned tabs, Favorites) and its Chromium
//      history.
//  Never read: passwords, cookies, credit cards, autofill, sessions. Those files are not opened at all.
//

import Foundation

// MARK: - Sources

/// Where the importer looks. Tests point `home` at a temporary folder of generated browser profiles; the app
/// uses the real home folder. `appLocator` finds an installed app (NSWorkspace in the app).
/// `requiresInstalledApp`: only offer a browser whose app is on this Mac. On in the app, so a data folder left
/// behind by an uninstalled browser (or written by some other app) never shows a browser the user doesn't have. Arc is the
/// exception while its sidebar file is there (`BrowserKind.offeredWithoutApp`).
/// Off by default so fixture homes in tests can list every browser without simulating installs.
nonisolated struct ImportSources: Sendable {
    var home: URL
    var appLocator: @Sendable (String) -> URL?
    var requiresInstalledApp = false

    static func live(home: URL? = nil, appLocator: @escaping @Sendable (String) -> URL?) -> ImportSources {
        ImportSources(home: home ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), appLocator: appLocator,
                      requiresInstalledApp: true)
    }
}

nonisolated enum BrowserFamily: Sendable {
    case chromium, firefox, safari, arc, zen, dia
}

/// The browsers Aere can import from.
nonisolated enum BrowserKind: String, CaseIterable, Sendable, Identifiable {
    case safari, chrome, arc, dia, brave, edge, firefox, zen, vivaldi, opera, chromium

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .safari: "Safari"
        case .chrome: "Chrome"
        case .arc: "Arc"
        case .dia: "Dia"
        case .brave: "Brave"
        case .edge: "Edge"
        case .firefox: "Firefox"
        case .zen: "Zen"
        case .vivaldi: "Vivaldi"
        case .opera: "Opera"
        case .chromium: "Chromium"
        }
    }

    /// The main bundle identifier (the stable channel).
    var bundleIdentifier: String { bundleIdentifiers[0] }

    /// Every bundle identifier an installed copy of this browser may have: the stable app first, then its
    /// other channels (Beta, Dev, Canary, Nightly, Developer Edition, GX). The app's icon is looked up under
    /// each in turn (`BrowserImporter.locateApp`).
    var bundleIdentifiers: [String] {
        switch self {
        case .safari: ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
        case .chrome: ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"]
        case .arc: ["company.thebrowser.Browser"]
        // Dia (The Browser Company, Chromium-based; company.thebrowser.dia confirmed on Dia 1.62.2, 2026-12-21).
        case .dia: ["company.thebrowser.dia", "company.thebrowser.dia.beta"]
        case .brave: ["com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.dev", "com.brave.Browser.nightly"]
        case .edge: ["com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev",
                     "com.microsoft.edgemac.Canary"]
        case .firefox: ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]
        case .zen: ["app.zen-browser.zen", "app.zen-browser.twilight"]
        case .vivaldi: ["com.vivaldi.Vivaldi", "com.vivaldi.Vivaldi.snapshot"]
        case .opera: ["com.operasoftware.Opera", "com.operasoftware.OperaNext", "com.operasoftware.OperaDeveloper",
                      "com.operasoftware.OperaGX"]
        case .chromium: ["org.chromium.Chromium"]
        }
    }

    var family: BrowserFamily {
        switch self {
        case .safari: .safari
        case .firefox: .firefox
        case .zen: .zen
        case .arc: .arc
        case .dia: .dia
        default: .chromium
        }
    }

    /// (Arc import 2026-12-24) A file in the data folder that gets the browser offered even when its app is gone. Arc shut
    /// down on 2026-12-22: people delete the app and still want their Spaces from what it left behind. Only Arc itself
    /// writes this file, so a folder another app made (a password manager's helper) doesn't count.
    var offeredWithoutApp: String? { self == .arc ? "StorableSidebar.json" : nil }

    /// The browser's data folder, relative to the home folder.
    var dataPath: String {
        switch self {
        case .safari: "Library/Safari"
        case .chrome: "Library/Application Support/Google/Chrome"
        case .arc: "Library/Application Support/Arc"
        case .dia: "Library/Application Support/Dia"
        case .brave: "Library/Application Support/BraveSoftware/Brave-Browser"
        case .edge: "Library/Application Support/Microsoft Edge"
        case .firefox: "Library/Application Support/Firefox"
        case .zen: "Library/Application Support/zen"
        case .vivaldi: "Library/Application Support/Vivaldi"
        case .opera: "Library/Application Support/com.operasoftware.Opera"
        case .chromium: "Library/Application Support/Chromium"
        }
    }
}

// MARK: - Results

/// A bookmark or a bookmark folder.
nonisolated struct ImportedBookmark: Sendable, Equatable {
    var title: String
    var url: URL?
    var children: [ImportedBookmark] = []
    /// (Arc import 2026-12-24) `title` is a name the person gave the tab, not its page's title: the tab keeps it.
    var isNamed = false

    var isFolder: Bool { url == nil }

    static func folder(_ title: String, _ children: [ImportedBookmark]) -> ImportedBookmark {
        ImportedBookmark(title: title, url: nil, children: children)
    }

    /// Number of links (not folders) in this subtree.
    var linkCount: Int { (url == nil ? 0 : 1) + children.reduce(0) { $0 + $1.linkCount } }
}

nonisolated struct ImportedHistoryEntry: Sendable, Equatable {
    var url: URL
    var title: String
    var visitCount: Int
    var lastVisit: Date
}

/// One Arc Space and what is pinned in it.
nonisolated struct ImportedSpace: Sendable, Equatable {
    var name: String
    var pinned: [ImportedBookmark]
}

/// (Tab import 2026-12-19) The tabs another browser has open: pinned tabs, then each window's tabs in order (a tab group
/// is a folder of its tabs), and groups saved and closed (Firefox). `leftOut` counts tabs past `maxTabs`.
nonisolated struct ImportedTabs: Sendable, Equatable {
    var pinned: [ImportedBookmark] = []
    var windows: [[ImportedBookmark]] = []
    var savedGroups: [ImportedBookmark] = []
    var leftOut = 0

    /// "Pinned Tabs", "Open Tabs" (one folder per window when there are several) and "Saved Tab Groups", the empty
    /// ones left out.
    var folders: [ImportedBookmark] {
        var folders: [ImportedBookmark] = []
        if !pinned.isEmpty { folders.append(.folder("Pinned Tabs", pinned)) }
        let open = windows.filter { !$0.isEmpty }
        if open.count == 1 {
            folders.append(.folder("Open Tabs", open[0]))
        } else if open.count > 1 {
            folders.append(.folder("Open Tabs", open.enumerated().map { ImportedBookmark.folder("Window \($0.offset + 1)", $0.element) }))
        }
        if !savedGroups.isEmpty { folders.append(.folder("Saved Tab Groups", savedGroups)) }
        return folders
    }
}

/// A browser profile (Chromium browsers and Firefox can have several).
nonisolated struct BrowserProfile: Sendable, Equatable, Identifiable {
    /// Folder name relative to the browser's data folder (e.g. `Default`, `Profile 1`).
    var id: String
    var name: String
}

/// A browser found on this Mac.
nonisolated struct DetectedBrowser: Sendable, Identifiable {
    var kind: BrowserKind
    var dataURL: URL
    var appURL: URL?
    var profiles: [BrowserProfile]

    var id: String { kind.rawValue }
}

/// Everything read from one browser profile, ready to hand to the Workspace.
nonisolated struct BrowserImportPayload: Sendable {
    var source: String
    /// Top-level bookmark entries (links and folders), as they should appear inside the "From <Browser>" folder.
    var bookmarks: [ImportedBookmark] = []
    var history: [ImportedHistoryEntry] = []
    var spaces: [ImportedSpace] = []
    /// (Arc import 2026-12-24) Arc's Favorites, links only: they become Aere Favorites.
    var favorites: [ImportedBookmark] = []
    var searchEngine: SearchEngine?
    /// Parts that could not be read (shown in the summary, never fatal).
    var problems: [String] = []
    /// (Import test 2026-12-19) What stayed in the other browser, so the summary can say so instead of dropping it
    /// silently: history past `historyLimit` (or older than `historyWindow`), bookmark links that aren't web pages
    /// (bookmarklets, `place:` queries, `file:` links) and bookmarks past `bookmarkLimit`.
    var historyLeftOut = 0
    var nonWebBookmarksLeftOut = 0
    var bookmarksPastLimit = 0
    /// (2026-12-20) Open tabs past what one session file is read for (`BrowserImportFormats.maxTabs`), counted apart from
    /// the bookmarks so the summary names the right thing and the right limit.
    var tabsLeftOut = 0
    /// (Tab import 2026-12-19) The browser keeps its open tabs encrypted with its own key (newer Chromium session
    /// files), so they stayed behind.
    var tabsLocked = false
    /// (Real-browser import check 2026-12-21) The same for bookmarks: Chromium 162 writes only `EncryptedBookmarks2`. With
    /// bookmarks brought over as well, only newer ones are missing (the plain file stopped being written).
    var bookmarksLocked = false
    /// With `bookmarksLocked`: an older plain `Bookmarks` file was read, so only newer bookmarks stayed behind.
    var olderBookmarksRead = false

    var bookmarkCount: Int { bookmarks.reduce(0) { $0 + $1.linkCount } }
    var pinnedCount: Int { spaces.reduce(0) { $0 + $1.pinned.reduce(0) { $0 + $1.linkCount } } }
    var isEmpty: Bool { bookmarks.isEmpty && history.isEmpty && spaces.isEmpty && favorites.isEmpty }

    /// Sets the (capped) bookmarks and counts what the cap left out.
    mutating func setBookmarks(_ tree: [ImportedBookmark]) {
        let result = BrowserImporter.cappedCounting(tree)
        bookmarks = result.nodes
        nonWebBookmarksLeftOut = result.nonWeb
        bookmarksPastLimit = result.pastLimit
    }
}

nonisolated enum BrowserImportError: Error, Equatable, LocalizedError {
    /// macOS refused to let Aere read the files (Safari needs Full Disk Access).
    case permissionDenied(BrowserKind)
    /// Nothing importable was found.
    case nothingFound(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied(let kind): "macOS keeps \(kind.displayName)'s data private until Aere has Full Disk Access."
        case .nothingFound(let source): "Aere found no bookmarks or history in \(source)."
        case .unreadable(let what): "Aere couldn't read \(what)."
        }
    }
}

// MARK: - Importer

nonisolated enum BrowserImporter {
    /// History older than this is left behind; nil = no age limit. (Import test 2026-12-19) Was 90 days, which
    /// silently dropped a long-time user's older history; now only `historyLimit` applies.
    static let historyWindow: TimeInterval? = nil
    /// At most this many history entries (most recent first). The summary says how many were left out.
    static let historyLimit = 50_000

    /// The earliest visit an import brings over: `historyWindow` back from `now`, never before 1995 (an earlier date is a
    /// damaged row, not a visit).
    static func historySince(_ now: Date) -> Date {
        let floor = Date(timeIntervalSince1970: 788_918_400)  // 1995-01-01
        return max(floor, historyWindow.map { now.addingTimeInterval(-$0) } ?? floor)
    }
    /// At most this many bookmarks per import, and folders at most this deep (deeper ones are flattened).
    static let bookmarkLimit = 5_000
    /// At most this many Favorites come as tiles in one import (Arc allows 12 in a profile): the tiles don't scroll, so
    /// many more would leave a small window no room for its tabs. Favorites the person already has aren't counted.
    static let favoriteLimit = 24
    static let maxFolderDepth = 8
    /// Files larger than this are refused (a bookmarks JSON or plist this big is not a real one).
    static let maxFileSize = 64 * 1024 * 1024

    // MARK: Detection

    /// Browsers with data under `sources.home`, in `BrowserKind` order. A browser counts as found when its data
    /// folder exists (an installed browser that was never used has nothing to import) and, when
    /// `sources.requiresInstalledApp`, its app is installed under any of its bundle identifiers (a data folder alone
    /// is often a leftover from an uninstalled browser, and showing it offers a browser the user doesn't have) or its
    /// `offeredWithoutApp` file is there.
    static func detect(_ sources: ImportSources) -> [DetectedBrowser] {
        let fm = FileManager.default
        return BrowserKind.allCases.compactMap { kind in
            let data = sources.home.appendingPathComponent(kind.dataPath, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: data.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            let app = locateApp(kind, sources.appLocator)
            if sources.requiresInstalledApp, app == nil {
                guard let file = kind.offeredWithoutApp, isRegularFile(data.appendingPathComponent(file)) else { return nil }
            }
            return DetectedBrowser(kind: kind, dataURL: data, appURL: app, profiles: profiles(of: kind, at: data))
        }
    }

    /// The profiles in `kind`'s data folder `data` (none for Safari, or when macOS keeps the folder private).
    static func profiles(of kind: BrowserKind, at data: URL) -> [BrowserProfile] {
        switch kind.family {
        case .chromium: chromiumProfiles(at: data, flat: kind == .opera)
        case .arc, .dia: chromiumProfiles(at: data.appendingPathComponent("User Data", isDirectory: true), flat: false)
        case .firefox, .zen: firefoxProfiles(at: data)
        case .safari: []
        }
    }

    /// The installed app for `kind`: the first bundle identifier (stable channel first) the locator knows.
    static func locateApp(_ kind: BrowserKind, _ locator: @Sendable (String) -> URL?) -> URL? {
        for identifier in kind.bundleIdentifiers {
            if let url = locator(identifier) { return url }
        }
        return nil
    }

    /// Profiles listed in Chromium's `Local State` (`profile.info_cache`), else a `Default` folder. Older Opera versions keep
    /// one profile in the data folder itself (`flat`); Opera 142 has a `Default` folder like the others (real-browser import
    /// check 2026-12-21), told apart by the files in it.
    static func chromiumProfiles(at root: URL, flat: Bool) -> [BrowserProfile] {
        if flat {
            let folder = root.appendingPathComponent("Default", isDirectory: true)
            guard ["Preferences", "History", "Bookmarks"].contains(where: { isRegularFile(folder.appendingPathComponent($0)) })
            else { return [BrowserProfile(id: "", name: "Default")] }
        }
        var profiles: [BrowserProfile] = []
        if let data = readSmallFile(root.appendingPathComponent("Local State")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] {
            for (folder, info) in cache {
                guard isSafePathComponent(folder) else { continue }
                let name = ((info as? [String: Any])?["name"] as? String).map { PageText.singleLine($0, limit: 80) }
                profiles.append(BrowserProfile(id: folder, name: name?.isEmpty == false ? name! : folder))
            }
        }
        if profiles.isEmpty, FileManager.default.fileExists(atPath: root.appendingPathComponent("Default").path) {
            profiles = [BrowserProfile(id: "Default", name: "Default")]
        }
        // Default first, then by name.
        return profiles.sorted { ($0.id == "Default" ? 0 : 1, $0.name) < ($1.id == "Default" ? 0 : 1, $1.name) }
    }

    /// Profiles from Firefox's `profiles.ini` (the default one first).
    static func firefoxProfiles(at root: URL) -> [BrowserProfile] {
        guard let data = readSmallFile(root.appendingPathComponent("profiles.ini")),
              let text = String(data: data, encoding: .utf8) else { return [] }
        var profiles: [BrowserProfile] = []
        var defaultPath: String?
        var section: [String: String] = [:]
        var sectionName = ""
        func flush() {
            if sectionName.hasPrefix("Install"), let path = section["Default"] { defaultPath = path }
            if sectionName.hasPrefix("Profile"), let path = section["Path"] {
                let relative = section["IsRelative"] != "0"
                // Only profiles inside the Firefox folder are read (absolute paths elsewhere are ignored).
                if relative, path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ isSafePathComponent(String($0)) }),
                   !profiles.contains(where: { $0.id == path }) {
                    let name = section["Name"].map { PageText.singleLine($0, limit: 80) }
                    profiles.append(BrowserProfile(id: path, name: name?.isEmpty == false ? name! : path))
                    if section["Default"] == "1", defaultPath == nil { defaultPath = path }
                }
            }
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                flush()
                sectionName = String(line.dropFirst().dropLast())
                section = [:]
            } else if let eq = line.firstIndex(of: "=") {
                section[String(line[..<eq])] = String(line[line.index(after: eq)...])
            }
        }
        flush()
        return profiles.sorted { ($0.id == defaultPath ? 0 : 1, $0.name) < ($1.id == defaultPath ? 0 : 1, $1.name) }
    }

    // MARK: Loading

    /// Reads everything importable from `browser` (`profileID` picks a Chromium/Firefox profile; nil = the
    /// first). Throws `.permissionDenied` when macOS blocks the files and `.nothingFound` when there is
    /// nothing to bring over.
    static func load(_ browser: DetectedBrowser, profileID: String? = nil, now: Date = Date()) throws -> BrowserImportPayload {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        // A data folder macOS keeps private (Chrome, Brave and Edge answer "Operation not permitted" to an app
        // without Full Disk Access) looks empty from outside: say so instead of reporting "nothing found".
        if browser.kind.family != .safari {
            do { _ = try FileManager.default.contentsOfDirectory(atPath: browser.dataURL.path) } catch {
                if isPermissionError(error) { throw BrowserImportError.permissionDenied(browser.kind) }
            }
        }

        // (Import test 2026-12-19) A browser found while macOS kept its folder private has no profiles yet: read them
        // now (the person may have granted Full Disk Access and pressed Try Again), so the import doesn't say "nothing found".
        var browser = browser
        if browser.profiles.isEmpty { browser.profiles = profiles(of: browser.kind, at: browser.dataURL) }

        do {
            return try loadPayload(browser, profileID: profileID, scratch: scratch, now: now)
        } catch BrowserImportError.permissionDenied {
            // The helpers below don't know which browser they read for (they say Safari); the answer names `browser`.
            throw BrowserImportError.permissionDenied(browser.kind)
        }
    }

    private static func loadPayload(_ browser: DetectedBrowser, profileID: String?, scratch: URL,
                                    now: Date) throws -> BrowserImportPayload {
        var payload = BrowserImportPayload(source: browser.kind.displayName)
        let profile = profileID.flatMap { id in browser.profiles.first { $0.id == id } } ?? browser.profiles.first
        switch browser.kind.family {
        case .chromium:
            let folder = profile.map { $0.id.isEmpty ? browser.dataURL : browser.dataURL.appendingPathComponent($0.id) }
                ?? browser.dataURL.appendingPathComponent("Default")
            try loadChromium(folder: folder, into: &payload, scratch: scratch, now: now)
            loadChromiumTabs(folder: folder, into: &payload)
        case .arc:
            try loadArc(browser, profile: profile, into: &payload, scratch: scratch, now: now)
        case .dia:
            try loadDia(browser, profile: profile, into: &payload, scratch: scratch, now: now)
        case .firefox, .zen:
            guard let profile else { throw BrowserImportError.nothingFound(browser.kind.displayName) }
            let folder = browser.dataURL.appendingPathComponent(profile.id, isDirectory: true)
            try loadFirefox(folder: folder, into: &payload, scratch: scratch, now: now)
            loadFirefoxSearchEngine(folder: folder, into: &payload)
            if browser.kind == .zen {
                loadZenSessions(folder: folder, into: &payload)
            } else {
                loadFirefoxTabs(folder: folder, into: &payload)
            }
        case .safari:
            try loadSafari(folder: browser.dataURL, into: &payload, scratch: scratch, now: now)
        }
        if payload.isEmpty {
            if payload.bookmarksLocked {
                throw BrowserImportError.unreadable("\(payload.source)'s bookmarks, which it keeps encrypted")
            }
            if let problem = payload.problems.first { throw BrowserImportError.unreadable(problem) }
            throw BrowserImportError.nothingFound(browser.kind.displayName)
        }
        return payload
    }

    /// A Netscape bookmarks file (what every browser's "Export Bookmarks" writes).
    static func loadBookmarksFile(_ url: URL) throws -> BrowserImportPayload {
        guard let data = try? readFile(url), let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else {
            throw BrowserImportError.unreadable(url.lastPathComponent)
        }
        let bookmarks = BrowserImportFormats.netscapeBookmarks(html)
        guard !bookmarks.isEmpty else { throw BrowserImportError.nothingFound(url.lastPathComponent) }
        var payload = BrowserImportPayload(source: url.lastPathComponent)
        payload.setBookmarks(bookmarks)
        return payload
    }

    private static func loadChromium(folder: URL, into payload: inout BrowserImportPayload, scratch: URL,
                                     now: Date) throws {
        let fm = FileManager.default
        let bookmarksURL = folder.appendingPathComponent("Bookmarks")
        let hasPlain = fm.fileExists(atPath: bookmarksURL.path)
        var readPlain = false
        if hasPlain {
            do {
                let data = try readFile(bookmarksURL)
                payload.setBookmarks(try BrowserImportFormats.chromiumBookmarks(data))
                readPlain = true
            } catch let error as BrowserImportError {
                throw error
            } catch {
                payload.problems.append("bookmarks")
            }
        }
        // Chromium 159 writes the bookmarks twice, plain and encrypted with the browser's Keychain key; 162 only encrypted
        // (seen 2026-12-21). When the plain file is gone or was left behind (over ten minutes older), say so.
        if let encrypted = newestRegularFile(["EncryptedBookmarks2", "EncryptedBookmarks"].map(folder.appendingPathComponent)) {
            payload.bookmarksLocked = !hasPlain || modified(bookmarksURL) < modified(encrypted).addingTimeInterval(-600)
            payload.olderBookmarksRead = payload.bookmarksLocked && readPlain
        }
        let historyURL = folder.appendingPathComponent("History")
        if fm.fileExists(atPath: historyURL.path) {
            do {
                let copy = try copyDatabase(historyURL, to: scratch)
                let read = try BrowserImportFormats.chromiumHistoryCounting(copy, since: historySince(now), limit: historyLimit)
                payload.history = read.entries
                payload.historyLeftOut = read.leftOut
            } catch let error as BrowserImportError {
                throw error
            } catch {
                payload.problems.append("history")
            }
        }
        if let data = readSmallFile(folder.appendingPathComponent("Preferences")) {
            payload.searchEngine = BrowserImportFormats.chromiumSearchEngine(data)
        }
    }

    private static func loadArc(_ browser: DetectedBrowser, profile: BrowserProfile?, into payload: inout BrowserImportPayload,
                                scratch: URL, now: Date) throws {
        let sidebarURL = browser.dataURL.appendingPathComponent("StorableSidebar.json")
        if FileManager.default.fileExists(atPath: sidebarURL.path) {
            do {
                let sidebar = try BrowserImportFormats.arcSidebar(try readFile(sidebarURL))
                payload.spaces = sidebar.spaces.map { ImportedSpace(name: $0.name, pinned: capped($0.pinned)) }
                // A folder keeps the Favorites past the limit, in the first Space (made for it when Arc's couldn't be read).
                let favorites = capped(sidebar.favorites)
                payload.favorites = Array(favorites.prefix(favoriteLimit))
                if favorites.count > favoriteLimit {
                    if payload.spaces.isEmpty { payload.spaces = [ImportedSpace(name: "Arc", pinned: [])] }
                    payload.spaces[0].pinned.append(.folder("More Favorites", Array(favorites.dropFirst(favoriteLimit))))
                }
            } catch BrowserImportError.permissionDenied(let kind) {
                throw BrowserImportError.permissionDenied(kind)
            } catch {
                // The history can still come. The summary says what didn't.
                payload.problems.append("the Arc sidebar")
            }
        }
        let userData = browser.dataURL.appendingPathComponent("User Data", isDirectory: true)
        let folder = userData.appendingPathComponent(profile?.id ?? "Default", isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path) {
            var chromium = BrowserImportPayload(source: payload.source)
            try loadChromium(folder: folder, into: &chromium, scratch: scratch, now: now)
            payload.history = chromium.history
            payload.historyLeftOut = chromium.historyLeftOut
            payload.searchEngine = chromium.searchEngine
            payload.problems += chromium.problems
            // Arc keeps its pinned tabs in the sidebar file; a Bookmarks file there is rarely used but kept.
            payload.bookmarks = chromium.bookmarks
            payload.nonWebBookmarksLeftOut = chromium.nonWebBookmarksLeftOut
            payload.bookmarksPastLimit = chromium.bookmarksPastLimit
            payload.bookmarksLocked = chromium.bookmarksLocked
            payload.olderBookmarksRead = chromium.olderBookmarksRead
        }
    }

    /// Dia: Chromium profile data under `User Data/<profile>` (bookmarks, history, search engine) plus the tabs Dia
    /// has open from its own `StorableProfileContainers.json`, brought over as one Space of pinned links (#1224).
    private static func loadDia(_ browser: DetectedBrowser, profile: BrowserProfile?, into payload: inout BrowserImportPayload,
                                scratch: URL, now: Date) throws {
        let folder = browser.dataURL.appendingPathComponent("User Data", isDirectory: true)
            .appendingPathComponent(profile?.id ?? "Default", isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path) {
            try loadChromium(folder: folder, into: &payload, scratch: scratch, now: now)
        }
        let tabsURL = browser.dataURL.appendingPathComponent("StorableProfileContainers.json")
        // (#1236) Dia's own tab file is read only from inside Dia's data folder: a link to a file elsewhere is not followed.
        let dataRoot = browser.dataURL.resolvingSymlinksInPath().path + "/"
        if FileManager.default.fileExists(atPath: tabsURL.path), tabsURL.resolvingSymlinksInPath().path.hasPrefix(dataRoot) {
            do {
                let tabs = capped(try BrowserImportFormats.diaOpenTabs(try readFile(tabsURL)))
                if !tabs.isEmpty { payload.spaces = [ImportedSpace(name: "Dia tabs", pinned: tabs)] }
            } catch let error as BrowserImportError {
                // (#1236) Only a privacy refusal stops the import; an unreadable or oversized tab file is a note, so the
                // bookmarks and history still come over.
                if case .permissionDenied = error { throw error }
                payload.problems.append("Dia's open tabs")
            } catch {
                payload.problems.append("Dia's open tabs")
            }
        }
    }

    private static func loadFirefox(folder: URL, into payload: inout BrowserImportPayload, scratch: URL,
                                    now: Date) throws {
        let places = folder.appendingPathComponent("places.sqlite")
        guard FileManager.default.fileExists(atPath: places.path) else {
            throw BrowserImportError.nothingFound(payload.source)
        }
        let copy = try copyDatabase(places, to: scratch)
        do {
            payload.setBookmarks(try BrowserImportFormats.firefoxBookmarks(copy))
        } catch {
            payload.problems.append("bookmarks")
        }
        do {
            let read = try BrowserImportFormats.firefoxHistoryCounting(copy, since: historySince(now), limit: historyLimit)
            payload.history = read.entries
            payload.historyLeftOut = read.leftOut
        } catch {
            payload.problems.append("history")
        }
    }

    /// (Import test 2026-12-19) Firefox's open and pinned tabs and tab groups, from its newest session file (while
    /// Firefox runs it writes `recovery.jsonlz4`, at quit `sessionstore.jsonlz4`). A missing file is normal; an
    /// unreadable one is a problem note.
    private static func loadFirefoxTabs(folder: URL, into payload: inout BrowserImportPayload) {
        let candidates = [folder.appendingPathComponent("sessionstore.jsonlz4"),
                          folder.appendingPathComponent("sessionstore-backups/recovery.jsonlz4")]
        guard let newest = newestRegularFile(candidates) else { return }
        do {
            addTabs(try BrowserImportFormats.firefoxTabs(try readFile(newest)), into: &payload)
        } catch let error as BrowserImportError {
            if case .permissionDenied = error { return }
            payload.problems.append("Firefox's open tabs")
        } catch {
            payload.problems.append("Firefox's open tabs")
        }
    }

    /// (Tab import 2026-12-19) A Chromium browser's open and pinned tabs and tab groups, from the newest complete session
    /// file in `<profile>/Sessions` (`Session_<time>`; a browser from before 2021 with no `Sessions` folder keeps
    /// `Current Session` in the profile). The file being written while the browser runs is the newest, so it is what the
    /// person has open now; one the browser was still rewriting (no marker) is passed over for the next newest, as
    /// Chromium's own restore does.
    ///
    /// Observed on Chrome for Testing 158 (2026-12-19): every session is written twice, plain (format 3) in `Sessions` and
    /// encrypted with the browser's Keychain key (format 5) in `Sessions_Encrypted`, within the same second. If only the
    /// encrypted one is kept up to date (no plain file, or a plain one more than ten minutes older), the tabs are left
    /// behind and the summary says so. A missing file is normal; an unreadable one is a problem note.
    private static func loadChromiumTabs(folder: URL, into payload: inout BrowserImportPayload) {
        func sessionFiles(_ name: String) -> [URL] {
            let sessions = folder.appendingPathComponent(name, isDirectory: true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: sessions.path)) ?? []
            return names.filter { $0.hasPrefix("Session_") && isSafePathComponent($0) }.sorted(by: >).prefix(64)
                .map { sessions.appendingPathComponent($0) }
        }
        var plain = regularFilesNewestFirst(sessionFiles("Sessions"))
        if plain.isEmpty, !FileManager.default.fileExists(atPath: folder.appendingPathComponent("Sessions").path) {
            let current = folder.appendingPathComponent("Current Session")
            if isRegularFile(current) { plain = [current] }
        }
        let encrypted = newestRegularFile(sessionFiles("Sessions_Encrypted"))
        if let encrypted, plain.first.map({ modified($0) < modified(encrypted).addingTimeInterval(-600) }) ?? true {
            payload.tabsLocked = true
            return
        }
        for file in plain.prefix(4) {
            do {
                addTabs(try BrowserImportFormats.chromiumTabs(try readFile(file)), into: &payload)
                return
            } catch is BrowserImportFormats.IncompleteSessionError {
                continue
            } catch is BrowserImportFormats.EncryptedSessionError {
                payload.tabsLocked = true
                return
            } catch let error as BrowserImportError {
                if case .permissionDenied = error { return }
                payload.problems.append("\(payload.source)'s open tabs")
                return
            } catch {
                payload.problems.append("\(payload.source)'s open tabs")
                return
            }
        }
        if !plain.isEmpty { payload.problems.append("\(payload.source)'s open tabs") }
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// The most recently changed of `urls` that is a plain file (not a link or a folder).
    static func newestRegularFile(_ urls: [URL]) -> URL? {
        regularFilesNewestFirst(urls).first
    }

    /// The plain files among `urls` (not links or folders), most recently changed first; the same time, the later
    /// name first. One ordering for both, so the newest file and the list's first can't drift apart.
    static func regularFilesNewestFirst(_ urls: [URL]) -> [URL] {
        urls.compactMap { url -> (URL, Date)? in
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }
        .sorted { $0.1 == $1.1 ? $0.0.lastPathComponent > $1.0.lastPathComponent : $0.1 > $1.1 }
        .map { $0.0 }
    }

    /// Puts the tab folders ahead of the bookmarks. Tabs are web addresses only (the parsers check); tabs past the
    /// bookmark limit (`bookmarksPastLimit`), or past what one session file is read for (`tabsLeftOut`), are counted.
    private static func addTabs(_ tabs: ImportedTabs, into payload: inout BrowserImportPayload) {
        payload.tabsLeftOut += tabs.leftOut
        let folders = tabs.folders
        guard !folders.isEmpty else { return }
        let budget = max(0, bookmarkLimit - payload.bookmarkCount)
        let kept = cappedCounting(folders, limit: budget)
        payload.bookmarksPastLimit += kept.pastLimit
        payload.bookmarks = kept.nodes + payload.bookmarks
    }

    /// (Import test 2026-12-19) The default search engine Firefox (or Zen) was set to, from `search.json.mozlz4`.
    private static func loadFirefoxSearchEngine(folder: URL, into payload: inout BrowserImportPayload) {
        let url = folder.appendingPathComponent("search.json.mozlz4")
        guard FileManager.default.fileExists(atPath: url.path), let data = try? readFile(url) else { return }
        payload.searchEngine = BrowserImportFormats.firefoxSearchEngine(data)
    }

    /// Zen's workspaces and pinned tabs from `zen-sessions.jsonlz4`. A missing file is normal (a profile that
    /// never ran Zen's workspaces); an unreadable one is a problem note, never fatal.
    private static func loadZenSessions(folder: URL, into payload: inout BrowserImportPayload) {
        let url = folder.appendingPathComponent("zen-sessions.jsonlz4")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            payload.spaces = try BrowserImportFormats.zenSpaces(try readFile(url)).map { space in
                ImportedSpace(name: space.name, pinned: capped(space.pinned))
            }
        } catch {
            payload.problems.append("Zen's workspaces")
        }
    }

    private static func loadSafari(folder: URL, into payload: inout BrowserImportPayload, scratch: URL,
                                   now: Date) throws {
        let fm = FileManager.default
        let bookmarksURL = folder.appendingPathComponent("Bookmarks.plist")
        let historyURL = folder.appendingPathComponent("History.db")
        // Without Full Disk Access even listing ~/Library/Safari fails, so probe the folder first.
        if (try? fm.contentsOfDirectory(atPath: folder.path)) == nil, fm.fileExists(atPath: folder.path) {
            throw BrowserImportError.permissionDenied(.safari)
        }
        if fm.fileExists(atPath: bookmarksURL.path) {
            do {
                payload.setBookmarks(try BrowserImportFormats.safariBookmarks(try readFile(bookmarksURL)))
            } catch let error as BrowserImportError {
                if case .unreadable = error { payload.problems.append("bookmarks") } else { throw mapSafari(error) }
            } catch {
                if isPermissionError(error) { throw BrowserImportError.permissionDenied(.safari) }
                payload.problems.append("bookmarks")
            }
        }
        if fm.fileExists(atPath: historyURL.path) {
            do {
                let copy = try copyDatabase(historyURL, to: scratch)
                let read = try BrowserImportFormats.safariHistoryCounting(copy, since: historySince(now), limit: historyLimit)
                payload.history = read.entries
                payload.historyLeftOut = read.leftOut
            } catch let error as BrowserImportError {
                throw mapSafari(error)
            } catch {
                payload.problems.append("history")
            }
        }
    }

    private static func mapSafari(_ error: BrowserImportError) -> BrowserImportError {
        if case .permissionDenied = error { return .permissionDenied(.safari) }
        return error
    }

    // MARK: Helpers

    /// Copies a SQLite database and its `-wal` / `-shm` / `-journal` companions (the browser may hold it open
    /// and locked) into `scratch`, and returns the copy's URL.
    static func copyDatabase(_ url: URL, to scratch: URL) throws -> URL {
        let fm = FileManager.default
        let folder = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.copyItem(at: url, to: destination)
        } catch {
            if isPermissionError(error) { throw BrowserImportError.permissionDenied(.safari) }
            throw error
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            let companion = URL(fileURLWithPath: url.path + suffix)
            if fm.fileExists(atPath: companion.path) {
                try? fm.copyItem(at: companion, to: URL(fileURLWithPath: destination.path + suffix))
            }
        }
        return destination
    }

    /// Reads a file of at most `maxFileSize` bytes, turning macOS privacy refusals into `.permissionDenied`.
    static func readFile(_ url: URL) throws -> Data {
        do {
            // Only a regular file (after following links): a link to a device or a pipe would never end.
            let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true, (values?.fileSize ?? 0) <= maxFileSize else {
                if values == nil { return try Data(contentsOf: url, options: .mappedIfSafe) }
                throw BrowserImportError.unreadable(url.lastPathComponent)
            }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch let error as BrowserImportError {
            throw error
        } catch {
            if isPermissionError(error) { throw BrowserImportError.permissionDenied(.safari) }
            throw error
        }
    }

    static func readSmallFile(_ url: URL) -> Data? {
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? 0) <= 8 * 1024 * 1024 else { return nil }
        return try? Data(contentsOf: url)
    }

    /// EPERM / EACCES, or Cocoa's "no permission" — what macOS privacy protection (TCC) returns.
    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EPERM) || ns.code == Int(EACCES) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionError(underlying) }
        return false
    }

    static func isSafePathComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Caps a bookmark tree at `bookmarkLimit` links and `maxFolderDepth` levels (deeper folders are flattened
    /// into their parent at the limit), drops non-web links and empty folders.
    static func capped(_ nodes: [ImportedBookmark]) -> [ImportedBookmark] {
        cappedCounting(nodes).nodes
    }

    /// `capped`, also counting what it left out: links that aren't web pages, and web links past `limit`.
    static func cappedCounting(_ nodes: [ImportedBookmark], limit: Int = bookmarkLimit)
        -> (nodes: [ImportedBookmark], nonWeb: Int, pastLimit: Int) {
        var budget = limit
        var nonWeb = 0
        var pastLimit = 0
        func isWeb(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https"
        }
        /// Firefox's `place:` queries ("Most Visited", "Recent Tags") are smart folders the browser made, not links the
        /// person saved: dropped without being counted.
        func isQuery(_ url: URL) -> Bool { url.scheme?.lowercased() == "place" }
        /// Counts the left-out links of a subtree that is skipped once the budget is spent.
        func countRest(_ nodes: ArraySlice<ImportedBookmark>) {
            for node in nodes {
                if let url = node.url, !isQuery(url) { if isWeb(url) { pastLimit += 1 } else { nonWeb += 1 } }
                countRest(node.children[...])
            }
        }
        func walk(_ nodes: [ImportedBookmark], depth: Int) -> [ImportedBookmark] {
            var result: [ImportedBookmark] = []
            for (index, node) in nodes.enumerated() {
                guard budget > 0 else {
                    countRest(nodes[index...])
                    break
                }
                if let url = node.url {
                    guard isWeb(url) else {
                        if !isQuery(url) { nonWeb += 1 }
                        continue
                    }
                    budget -= 1
                    result.append(ImportedBookmark(title: PageText.singleLine(node.title, limit: 300), url: url,
                                                   isNamed: node.isNamed))
                } else if depth >= maxFolderDepth {
                    result += walk(node.children, depth: depth)
                } else {
                    let children = walk(node.children, depth: depth + 1)
                    if !children.isEmpty {
                        let title = PageText.singleLine(node.title, limit: 120)
                        result.append(.folder(title.isEmpty ? "Folder" : title, children))
                    }
                }
            }
            return result
        }
        let result = walk(nodes, depth: 0)
        return (result, nonWeb, pastLimit)
    }
}
