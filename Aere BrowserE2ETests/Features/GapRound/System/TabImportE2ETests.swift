@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Tab import 2026-12-19) Sanskar: tab import must be "battle tested". Open tabs, pinned tabs, tab groups and several
/// windows come over from Firefox (its session file) and from Chrome, Brave, Edge, Vivaldi, Opera and Chromium (their
/// "SNSS" session command log, replayed the way Chromium's own session restore does). These tests pin every case the
/// browsers write: tabs that went back a page, pruned history, closed tabs and windows, pop-ups, pinned tabs, groups with
/// and without names, a tab taken out of its group, a file cut off mid-write, an encrypted file, garbage, and the newest
/// of several session files.
@MainActor
final class TabImportE2ETests: AereE2ETestCase {
    private var homes: [FakeBrowserHome] = []

    override func tearDownWithError() throws {
        homes.forEach { $0.remove() }
        homes = []
        try super.tearDownWithError()
    }

    private func makeHome() throws -> FakeBrowserHome {
        let home = try FakeBrowserHome.make()
        homes.append(home)
        return home
    }

    private func urls(_ nodes: [ImportedBookmark]) -> [String] { nodes.compactMap(\.url?.absoluteString) }

    private let trip: (high: UInt64, low: UInt64) = (0x1234_5678_9ABC_DEF0, 42)
    private let reading: (high: UInt64, low: UInt64) = (7, 0xFFFF_FFFF_FFFF_FFFF)

    /// What a Chrome window looks like after a while: a pinned tab, a tab that went back a page, a tab group "Trip" with
    /// two tabs (written out of order), an unnamed group, a new-tab page, a closed tab; a pop-up window, a closed window
    /// and a second normal window.
    private var chromeSession: ChromiumSessionFixture {
        var s = ChromiumSessionFixture()
        s.setWindowType(window: 1)
        // Tab 10, pinned.
        s.setTabWindow(window: 1, tab: 10)
        s.setTabIndex(tab: 10, index: 0)
        s.navigation(tab: 10, index: 0, url: "https://mail.wombat.example/", title: "Wombat Mail")
        s.selectNavigation(tab: 10, index: 0)
        s.setPinned(tab: 10)
        // Tab 11 visited three pages and went back to the second.
        s.setTabWindow(window: 1, tab: 11)
        s.setTabIndex(tab: 11, index: 1)
        for (i, page) in ["a", "b", "c"].enumerated() {
            s.navigation(tab: 11, index: Int32(i), url: "https://kangaroo.example/\(page)", title: "Kangaroo \(page)")
        }
        s.selectNavigation(tab: 11, index: 1)
        // Tabs 13 and 12 in "Trip" (13 is written first but sits after 12).
        for (tab, index, url) in [(Int32(13), Int32(3), "https://quokka.example/"), (12, 2, "https://koala.example/")] {
            s.setTabWindow(window: 1, tab: tab)
            s.setTabIndex(tab: tab, index: index)
            s.navigation(tab: tab, index: 0, url: url, title: "")
            s.setGroup(tab: tab, group: trip)
        }
        s.groupTitle(trip, "Trip ✈️")
        // Tab 14 in a group with no name; tab 15 was in it and was taken out.
        s.setTabWindow(window: 1, tab: 14)
        s.setTabIndex(tab: 14, index: 4)
        s.navigation(tab: 14, index: 0, url: "https://bilby.example/", title: "Bilby")
        s.setGroup(tab: 14, group: reading)
        s.setTabWindow(window: 1, tab: 15)
        s.setTabIndex(tab: 15, index: 5)
        s.navigation(tab: 15, index: 0, url: "https://numbat.example/", title: "Numbat")
        s.setGroup(tab: 15, group: reading)
        s.setGroup(tab: 15, group: nil)
        // Tab 16 is a new-tab page, tab 17 was closed.
        s.setTabWindow(window: 1, tab: 16)
        s.setTabIndex(tab: 16, index: 6)
        s.navigation(tab: 16, index: 0, url: "chrome://newtab/", title: "New Tab")
        s.setTabWindow(window: 1, tab: 17)
        s.setTabIndex(tab: 17, index: 7)
        s.navigation(tab: 17, index: 0, url: "https://closed.example/", title: "Closed")
        s.tabClosed(tab: 17)
        // A pop-up window, a window closed later, a tab whose window never got a type.
        s.setWindowType(window: 2, type: 1)
        s.setTabWindow(window: 2, tab: 20)
        s.navigation(tab: 20, index: 0, url: "https://popup.example/", title: "Pop-up")
        s.window(3, tabs: [(30, "https://closed-window.example/", "Closed window")])
        s.windowClosed(window: 3)
        s.setTabWindow(window: 5, tab: 50)
        s.navigation(tab: 50, index: 0, url: "https://no-window.example/", title: "No window")
        // A second normal window.
        s.window(4, tabs: [(40, "https://lyrebird.example/", "Lyrebird"), (41, "https://mail.wombat.example/", "Wombat Mail")])
        return s
    }

    // MARK: Chromium session format

    /// Chrome's session: pinned tabs, each window in order, groups as folders at their first tab, the page each tab
    /// shows; closed tabs and windows, pop-ups and new-tab pages left out.
    func testChromiumSessionGivesPinnedTabsWindowsAndGroups() throws {
        let tabs = try BrowserImportFormats.chromiumTabs(chromeSession.data)
        XCTAssertEqual(urls(tabs.pinned), ["https://mail.wombat.example/"])
        XCTAssertEqual(tabs.pinned.first?.title, "Wombat Mail")
        XCTAssertEqual(tabs.windows.count, 2, "the pop-up, closed and untyped windows are left out")
        let first = tabs.windows[0]
        XCTAssertEqual(first.map(\.title), ["Kangaroo b", "Trip ✈️", "Unnamed group", "Numbat"])
        XCTAssertEqual(first[0].url?.absoluteString, "https://kangaroo.example/b", "the page the tab went back to")
        XCTAssertEqual(urls(first[1].children), ["https://koala.example/", "https://quokka.example/"], "tab order, not write order")
        XCTAssertEqual(first[1].children.first?.title, "koala.example", "no title: the host")
        XCTAssertEqual(urls(first[2].children), ["https://bilby.example/"])
        XCTAssertEqual(urls(tabs.windows[1]), ["https://lyrebird.example/", "https://mail.wombat.example/"],
                       "the pinned page open again in another window stays there")
        XCTAssertEqual(tabs.leftOut, 0)

        XCTAssertEqual(tabs.folders.map(\.title), ["Pinned Tabs", "Open Tabs"])
        XCTAssertEqual(tabs.folders[1].children.map(\.title), ["Window 1", "Window 2"])
        var one = tabs
        one.windows.removeLast()
        XCTAssertEqual(one.folders[1].children.map(\.title), ["Kangaroo b", "Trip ✈️", "Unnamed group", "Numbat"],
                       "one window: its tabs sit right in Open Tabs")
    }

    /// A session file written by real Chromium (Chrome for Testing 158, driven by a test extension through the tabs API):
    /// a pinned tab, a tab that went back a page, a named group (emoji and Cyrillic), a group with one tab left after
    /// another was taken out, a closed tab, a second window, a pop-up and a closed window. The live tab list Chromium
    /// reported before quitting is what Aere reads.
    func testRealChromiumSessionFile() throws {
        let url = try XCTUnwrap(Bundle(for: TabImportE2ETests.self).url(forResource: "TabImportChrome158Session", withExtension: "snss"))
        let tabs = try BrowserImportFormats.chromiumTabs(try Data(contentsOf: url))
        XCTAssertEqual(urls(tabs.pinned), ["https://pypi.org/"])
        XCTAssertEqual(tabs.windows.count, 2, "the pop-up and the closed window are left out")
        XCTAssertEqual(tabs.windows[0].map(\.title), ["pip · PyPI", "Trip ✈️ группа", "Unnamed group",
                                                     "The enterprise Linux for open source innovation | Ubuntu"])
        XCTAssertEqual(tabs.windows[0][0].url?.absoluteString, "https://pypi.org/project/pip/", "went back from playwright")
        XCTAssertEqual(urls(tabs.windows[0][1].children), ["https://pypi.org/project/requests/", "https://registry.npmjs.org/"])
        XCTAssertEqual(urls(tabs.windows[0][2].children), ["https://nodejs.org/en"])
        XCTAssertEqual(urls(tabs.windows[1]), ["https://pypi.org/search/?q=aere", "https://github.com/"])
        XCTAssertFalse(tabs.windows.joined().contains { $0.url?.host() == "crates.io" }, "the closed tab")
    }

    /// (Real-browser import check 2026-12-21) Vivaldi 8.3 numbers Chromium's commands from 25 up two higher, after two of its
    /// own, so a tab's group (27 there) was read as a group title, and the replay stopped before the marker: no tabs came
    /// over. Opera 142 writes its own tab data as 255 (Chromium's marker) and ends a rewrite with 252.
    func testVivaldiAndOperaSessionDialects() throws {
        for dialect in [ChromiumSessionFixture.Dialect.vivaldi, .opera] {
            var s = ChromiumSessionFixture(dialect: dialect)
            s.setWindowType(window: 1)
            s.ownData(1, "")
            for (position, tab) in [Int32(10), 11, 12].enumerated() {
                s.ownData(tab, "{}")
                s.setTabIndex(tab: tab, index: Int32(position))
                s.setGroup(tab: tab, group: tab == 11 ? trip : nil)
                s.setTabWindow(window: 1, tab: tab)
                s.navigation(tab: tab, index: 0, url: "https://t\(tab).example/", title: "T\(tab)")
                s.selectNavigation(tab: tab, index: 0)
            }
            s.setPinned(tab: 10)
            s.groupTitle(trip, "Trip ✈️")
            let tabs = try BrowserImportFormats.chromiumTabs(s.data)
            XCTAssertEqual(urls(tabs.pinned), ["https://t10.example/"], "\(dialect)")
            XCTAssertEqual(tabs.windows.map { $0.map(\.title) }, [["Trip ✈️", "T12"]], "\(dialect)")
            XCTAssertEqual(urls(tabs.windows[0][0].children), ["https://t11.example/"], "\(dialect)")

            // Still being rewritten: Opera's own 255 is not the marker.
            var rewriting = ChromiumSessionFixture(marker: false, dialect: dialect)
            rewriting.window(1, tabs: [(1, "https://half-written.example/", "Half written")])
            rewriting.ownData(1, "{}")
            XCTAssertThrowsError(try BrowserImportFormats.chromiumTabs(rewriting.data), "\(dialect)") {
                XCTAssertTrue($0 is BrowserImportFormats.IncompleteSessionError, "\(dialect)")
            }
        }
    }

    /// Which numbering a file uses is told by its first 25 or 27, with or without Vivaldi's own data first. A group command
    /// for a tab whose id is 28 looks alike in both (a 32-byte struct starting with 28 reads as a pickle's size word), so
    /// the next one decides, and with none left the file is read as Chromium's.
    func testSessionNumberingIsToldByTheFirstGroupCommand() throws {
        let cases: [(ChromiumSessionFixture.Dialect, [Int32])] = [
            (.chromium, [10, 11]), (.chromium, [28, 29]), (.chromium, [28]), (.vivaldi, [10, 11]), (.vivaldi, [28, 29]),
        ]
        for (dialect, ids) in cases {
            var s = ChromiumSessionFixture(dialect: dialect)
            s.setWindowType(window: 1)
            for (position, tab) in ids.enumerated() {
                s.setTabIndex(tab: tab, index: Int32(position))
                s.setGroup(tab: tab, group: trip)
                s.setTabWindow(window: 1, tab: tab)
                s.navigation(tab: tab, index: 0, url: "https://t\(tab).example/", title: "T\(tab)")
                s.selectNavigation(tab: tab, index: 0)
            }
            s.groupTitle(trip, "Trip ✈️")
            let tabs = try BrowserImportFormats.chromiumTabs(s.data)
            XCTAssertEqual(tabs.windows.map { $0.map(\.title) }, [["Trip ✈️"]], "\(dialect) \(ids)")
            XCTAssertEqual(urls(tabs.windows.first?.first?.children ?? []), ids.map { "https://t\($0).example/" },
                           "\(dialect) \(ids)")
        }
    }

    /// (Real-browser import check 2026-12-21) Eight imports in one sitting: from the fourth, the earlier summaries ran over
    /// the privacy note and then off the window. The result area now stops above the note; the oldest rows drop off.
    func testManyImportSummariesStayAboveThePrivacyNote() throws {
        // No browsers in a roomy panel; eight browsers (two rows of tiles) in the panel of the smallest onboarding window.
        let none: [DetectedBrowser] = []
        let eight = [BrowserKind.chrome, .brave, .edge, .vivaldi, .opera, .chromium, .firefox, .zen].map {
            DetectedBrowser(kind: $0, dataURL: URL(fileURLWithPath: "/tmp/aere-none"), appURL: nil, profiles: [])
        }
        for (browsers, size) in [(none, NSSize(width: 720, height: 520)), (eight, NSSize(width: 742, height: 408))] {
            let panel = OnboardingImportPanel(frame: NSRect(origin: .zero, size: size))
            panel.setBrowsers(browsers, icons: [:])
            panel.status.state = .done("Imported 16 bookmarks and 22 history entries from Chrome. Left in Chrome: "
                                       + "1 bookmark that isn't a web page.")
            panel.status.earlier = (1...10).map {
                "Imported \($0) bookmarks and 22 history entries from Browser \($0). Already here: 14 history entries. "
                    + "Left in Browser \($0): 1 bookmark that isn't a web page."
            }
            panel.needsLayout = true
            panel.layoutSubtreeIfNeeded()
            let note = try XCTUnwrap(panel.subviews.first { $0.identifier?.rawValue == "aere.onboarding.privacyNote" })
            let status = panel.status
            let layout = status.textLayout(width: status.bounds.width)
            XCTAssertGreaterThan(layout.height, status.bounds.height, "\(size): the test shows more rows than fit")
            // What the status view draws: the newest summary always, earlier rows only where they fit its bounds.
            let lastDrawn = layout.earlier.last { $0.maxY <= status.bounds.height + 0.5 }
            XCTAssertLessThanOrEqual(status.frame.minY + (lastDrawn?.maxY ?? layout.current.maxY), note.frame.minY,
                                     "\(size): a summary is drawn over the privacy note")
            XCTAssertLessThanOrEqual(status.frame.minY + layout.current.maxY, note.frame.minY,
                                     "\(size): the newest summary runs into the privacy note")
            if browsers.isEmpty { XCTAssertNotNil(lastDrawn, "earlier imports still show when there is room") }
        }
    }

    /// (Real-browser import check 2026-12-21) Chromium 162 no longer writes `Bookmarks`, only `EncryptedBookmarks2`
    /// (Chrome 159 writes both): the bookmarks can't be read, and the summary says so. The history still comes over.
    func testEncryptedBookmarksAreSaid() throws {
        let home = try makeHome()
        let (chrome, profile) = try makeChrome(in: home)
        let plain = profile.appendingPathComponent("Bookmarks"), encrypted = profile.appendingPathComponent("EncryptedBookmarks2")
        func date(_ url: URL, _ offset: TimeInterval) throws {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(offset)], ofItemAtPath: url.path)
        }
        try Data("v11 not readable".utf8).write(to: encrypted)
        try date(plain, 0)
        try date(encrypted, 1)
        let both = try BrowserImporter.load(chrome)
        XCTAssertFalse(both.bookmarksLocked, "written together: the plain file is current")
        XCTAssertEqual(both.bookmarkCount, 4)

        // The plain file stopped being written: what it has still comes over, and the summary says newer ones may be missing.
        try date(encrypted, 3_600)
        let stale = try BrowserImporter.load(chrome)
        XCTAssertTrue(stale.bookmarksLocked)
        XCTAssertEqual(stale.bookmarkCount, 4)
        XCTAssertTrue(OnboardingWindowController.leftOut(stale).contains("newer bookmarks (Chrome keeps them encrypted)"))

        try FileManager.default.removeItem(at: plain)
        let locked = try BrowserImporter.load(chrome)
        XCTAssertTrue(locked.bookmarksLocked)
        XCTAssertEqual(locked.bookmarkCount, 0)
        XCTAssertEqual(locked.history.count, 5)
        XCTAssertEqual(OnboardingWindowController.leftOut(locked), ["the bookmarks (Chrome keeps them encrypted)"])

        // Nothing else to bring: the message names the reason instead of "no bookmarks or history".
        try FileManager.default.removeItem(at: profile.appendingPathComponent("History"))
        XCTAssertThrowsError(try BrowserImporter.load(chrome)) {
            XCTAssertEqual($0 as? BrowserImportError, .unreadable("Chrome's bookmarks, which it keeps encrypted"))
        }
    }

    /// (Real-browser import check 2026-12-21) Opera 142 keeps its profile in `Default`, like Chrome; older ones keep it in the
    /// data folder itself. Aere looked only in the data folder, so a current Opera had "no bookmarks or history".
    func testOperaProfileInDefaultOrInTheDataFolder() throws {
        let home = try makeHome()
        let chrome = try home.addChrome()
        let opera = home.root.appendingPathComponent("Library/Application Support/com.operasoftware.Opera", isDirectory: true)
        func detected() throws -> DetectedBrowser {
            try XCTUnwrap(BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil })).first { $0.kind == .opera })
        }
        try FileManager.default.createDirectory(at: opera, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: chrome.appendingPathComponent("Default"), to: opera.appendingPathComponent("Default"))
        try Data(#"{"profile":{"info_cache":{"Default":{"name":""}}}}"#.utf8).write(to: opera.appendingPathComponent("Local State"))
        XCTAssertEqual(try detected().profiles, [BrowserProfile(id: "Default", name: "Default")])
        XCTAssertEqual(try BrowserImporter.load(detected()).bookmarkCount, 4)

        // The older layout, with an empty "Default" folder beside it.
        try FileManager.default.removeItem(at: opera)
        try FileManager.default.copyItem(at: chrome.appendingPathComponent("Default"), to: opera)
        try FileManager.default.createDirectory(at: opera.appendingPathComponent("Default"), withIntermediateDirectories: true)
        XCTAssertEqual(try detected().profiles, [BrowserProfile(id: "", name: "Default")])
        XCTAssertEqual(try BrowserImporter.load(detected()).bookmarkCount, 4)
    }

    /// History cut down by Chromium (pruned from the back, the front and the middle) still shows the right page.
    func testChromiumPrunedNavigationsShowTheRightPage() throws {
        func shown(_ build: (inout ChromiumSessionFixture) -> Void) throws -> String? {
            var s = ChromiumSessionFixture()
            s.setWindowType(window: 1)
            s.setTabWindow(window: 1, tab: 1)
            for i in 0..<5 { s.navigation(tab: 1, index: Int32(i), url: "https://page.example/\(i)", title: "Page \(i)") }
            build(&s)
            return try BrowserImportFormats.chromiumTabs(s.data).windows.first?.first?.url?.absoluteString
        }
        XCTAssertEqual(try shown { $0.selectNavigation(tab: 1, index: 4) }, "https://page.example/4")
        XCTAssertEqual(try shown { $0.selectNavigation(tab: 1, index: 4); $0.prune(tab: 1, index: 1, count: 2) },
                       "https://page.example/4", "pages 1-2 removed: the shown page moves to index 2")
        XCTAssertEqual(try shown { $0.selectNavigation(tab: 1, index: 2); $0.prune(tab: 1, index: 1, count: 2) },
                       "https://page.example/0", "the shown page itself removed: the one before it")
        XCTAssertEqual(try shown { $0.selectNavigation(tab: 1, index: 3); $0.pruneFromFront(tab: 1, count: 3) },
                       "https://page.example/3")
        XCTAssertEqual(try shown { $0.selectNavigation(tab: 1, index: 1); $0.pruneFromBack(tab: 1, index: 2) },
                       "https://page.example/1", "forward pages dropped after going back and opening a link")
        XCTAssertEqual(try shown { $0.selectNavigation(tab: 1, index: 9) }, "https://page.example/4", "past the end: the last")
        XCTAssertEqual(try shown { _ in }, "https://page.example/0", "never selected: index 0")
    }

    /// The same navigation written twice (the page changed its title) keeps one entry with the newer title; marker and
    /// unknown commands are skipped; a command cut off mid-write ends the read with what came before.
    func testChromiumSessionSurvivesRewritesMarkersAndACutOffEnd() throws {
        var s = ChromiumSessionFixture()
        s.command(255, [])
        s.window(1, tabs: [(1, "https://echidna.example/", "Loading…")])
        s.navigation(tab: 1, index: 0, url: "https://echidna.example/", title: "Echidna spines")
        s.command(200, [1, 2, 3])
        s.command(14, Array(repeating: 0, count: 24))
        s.window(2, tabs: [(2, "https://platypus.example/", "Platypus")])
        var cut = s.bytes
        cut += [200, 0, 6, 1, 2, 3]
        let tabs = try BrowserImportFormats.chromiumTabs(Data(cut))
        XCTAssertEqual(tabs.windows.map { $0.map(\.title) }, [["Echidna spines"], ["Platypus"]])

        // A broken known command stops the replay like Chromium does: earlier tabs stay.
        var broken = ChromiumSessionFixture()
        broken.window(1, tabs: [(1, "https://echidna.example/", "Echidna")])
        broken.command(0, [1, 0])
        broken.window(2, tabs: [(2, "https://after.example/", "After")])
        XCTAssertEqual(try BrowserImportFormats.chromiumTabs(broken.data).windows.map { $0.map(\.title) }, [["Echidna"]])

        // Version 1 files (no markers) read the same.
        var old = ChromiumSessionFixture(version: 1)
        old.window(1, tabs: [(1, "https://old.example/", "Old")])
        XCTAssertEqual(urls(try BrowserImportFormats.chromiumTabs(old.data).windows[0]), ["https://old.example/"])
    }

    /// An encrypted session (format 5, the browser's own Keychain key) is said apart from a damaged one; garbage,
    /// an empty file and an unknown future format are format errors.
    func testChromiumEncryptedAndDamagedSessions() {
        for version: Int32 in [2, 4, 5] {
            var s = ChromiumSessionFixture(version: version)
            s.window(1, tabs: [(1, "https://secret.example/", "Secret")])
            XCTAssertThrowsError(try BrowserImportFormats.chromiumTabs(s.data)) {
                XCTAssertTrue($0 is BrowserImportFormats.EncryptedSessionError, "version \(version)")
            }
        }
        for data in [Data(), Data("SNSS".utf8), Data("not a session file at all".utf8), ChromiumSessionFixture(version: 6).data] {
            XCTAssertThrowsError(try BrowserImportFormats.chromiumTabs(data)) {
                XCTAssertTrue($0 is BrowserImportFormats.FormatError)
            }
        }
        XCTAssertEqual(try BrowserImportFormats.chromiumTabs(ChromiumSessionFixture().data), ImportedTabs(), "no commands: no tabs")
    }

    /// Thousands of tabs: the first `maxTabs` are read, the rest counted.
    func testChromiumSessionCountsTabsPastTheLimit() throws {
        var s = ChromiumSessionFixture()
        let count = BrowserImportFormats.maxTabs + 3
        s.window(1, tabs: (0..<count).map { (id: Int32($0 + 1), url: "https://tab.example/\($0)", title: "Tab \($0)") })
        let tabs = try BrowserImportFormats.chromiumTabs(s.data)
        XCTAssertEqual(tabs.windows[0].count, BrowserImportFormats.maxTabs)
        XCTAssertEqual(tabs.leftOut, 3)
    }

    // MARK: Firefox session format

    /// Firefox's tab groups (window `groups` + tab `groupId`), saved groups and several windows.
    func testFirefoxTabGroupsSavedGroupsAndWindows() throws {
        func tab(_ url: String, group: String? = nil, pinned: Bool = false) -> [String: Any] {
            var tab: [String: Any] = ["entries": [["url": url, "title": "T \(url)"]], "index": 1, "pinned": pinned]
            if let group { tab["groupId"] = group }
            return tab
        }
        let session: [String: Any] = [
            "windows": [
                ["tabs": [tab("https://a.example/", pinned: true), tab("https://b.example/", group: "g1"),
                          tab("https://c.example/"), tab("https://d.example/", group: "g1"),
                          tab("https://e.example/", group: "g-missing"), tab("https://b.example/", group: "g1")],
                 "groups": [["id": "g1", "name": "Research", "color": "blue", "collapsed": true]]],
                ["tabs": [tab("https://c.example/")]],
            ],
            "savedGroups": [
                ["id": "s1", "name": "Holiday", "tabs": [["state": ["entries": [["url": "https://h.example/", "title": "H"]],
                                                                    "index": 1]],
                                                         ["state": ["entries": [["url": "about:blank"]], "index": 1]]]],
                ["id": "s2", "name": "", "tabs": [["state": ["entries": [], "index": 0]]]],
            ],
        ]
        let tabs = try BrowserImportFormats.firefoxTabs(FakeBrowserHome.mozLz4(try JSONSerialization.data(withJSONObject: session)))
        XCTAssertEqual(urls(tabs.pinned), ["https://a.example/"])
        XCTAssertEqual(tabs.windows[0].map(\.title), ["Research", "T https://c.example/", "Unnamed group"])
        XCTAssertEqual(urls(tabs.windows[0][0].children), ["https://b.example/", "https://d.example/"], "b once in its group")
        XCTAssertEqual(urls(tabs.windows[1]), ["https://c.example/"])
        XCTAssertEqual(tabs.savedGroups.map(\.title), ["Holiday"], "an empty saved group is left out")
        XCTAssertEqual(urls(tabs.savedGroups[0].children), ["https://h.example/"])
        XCTAssertEqual(tabs.folders.map(\.title), ["Pinned Tabs", "Open Tabs", "Saved Tab Groups"])
    }

    // MARK: The importer

    /// Writes `session` as a Chromium session file in `profile` and dates it `age` seconds ago.
    @discardableResult
    private func writeSession(_ data: Data, named name: String, in profile: URL, age: TimeInterval = 0) throws -> URL {
        let sessions = profile.appendingPathComponent("Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let url = sessions.appendingPathComponent(name)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func makeChrome(in home: FakeBrowserHome) throws -> (DetectedBrowser, URL) {
        let data = try home.addChrome()
        let browser = try XCTUnwrap(BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil }))
            .first { $0.kind == .chrome })
        return (browser, data.appendingPathComponent("Default", isDirectory: true))
    }

    /// Chrome's tabs come ahead of its bookmarks; the newest session file wins (the one Chrome writes while it runs);
    /// a damaged one is a note and an encrypted one is said in the summary, bookmarks and history coming over either way.
    func testChromeImportBringsTabsFromTheNewestSessionFile() throws {
        let home = try makeHome()
        let (chrome, profile) = try makeChrome(in: home)
        var older = ChromiumSessionFixture()
        older.window(1, tabs: [(1, "https://yesterday.example/", "Yesterday")])
        try writeSession(older.data, named: "Session_13380000000000000", in: profile, age: 86_400)
        try writeSession(chromeSession.data, named: "Session_13380086400000000", in: profile)
        try writeSession(older.data, named: "Tabs_13380086400000000", in: profile, age: -60)

        let payload = try BrowserImporter.load(chrome)
        XCTAssertEqual(Array(payload.bookmarks.prefix(2).map(\.title)), ["Pinned Tabs", "Open Tabs"])
        XCTAssertEqual(payload.bookmarks[1].children.map(\.title), ["Window 1", "Window 2"])
        XCTAssertEqual(payload.bookmarkCount, 4 + 1 + 5 + 2, "4 bookmarks, 1 pinned, 5 + 2 open tabs")
        XCTAssertFalse(payload.tabsLocked)
        XCTAssertTrue(payload.problems.isEmpty, "\(payload.problems)")
        XCTAssertEqual(payload.history.count, 5)

        // Whichever file changed last wins, whatever its name says.
        try writeSession(older.data, named: "Session_13380000000000000", in: profile, age: -60)
        let restarted = try BrowserImporter.load(chrome)
        XCTAssertEqual(urls(try XCTUnwrap(restarted.bookmarks.first { $0.title == "Open Tabs" }).children),
                       ["https://yesterday.example/"])
        XCTAssertFalse(restarted.bookmarks.contains { $0.title == "Pinned Tabs" })

        // Encrypted: said in the summary, everything else still comes over.
        var locked = ChromiumSessionFixture(version: 5)
        locked.window(1, tabs: [(1, "https://secret.example/", "Secret")])
        try writeSession(locked.data, named: "Session_13380000000000000", in: profile, age: -60)
        let encrypted = try BrowserImporter.load(chrome)
        XCTAssertTrue(encrypted.tabsLocked)
        XCTAssertFalse(encrypted.bookmarks.contains { $0.title == "Open Tabs" })
        XCTAssertEqual(encrypted.bookmarkCount, 4)
        XCTAssertTrue(encrypted.problems.isEmpty)
        XCTAssertEqual(OnboardingWindowController.leftOut(encrypted),
                       ["1 bookmark that isn't a web page", "the open tabs (Chrome keeps them encrypted)"])

        // Damaged: a note.
        try writeSession(Data("SNSS garbage".utf8), named: "Session_13380000000000000", in: profile, age: -60)
        let damaged = try BrowserImporter.load(chrome)
        XCTAssertEqual(damaged.problems, ["Chrome's open tabs"])
        XCTAssertEqual(damaged.bookmarkCount, 4)

        // Chrome 158 also writes an encrypted copy in Sessions_Encrypted: alongside a current plain file it changes
        // nothing; once the plain file is more than ten minutes behind (or gone), the tabs are left behind and said.
        try writeSession(chromeSession.data, named: "Session_13380000000000000", in: profile, age: -60)
        let encryptedFolder = profile.appendingPathComponent("Sessions_Encrypted", isDirectory: true)
        try FileManager.default.createDirectory(at: encryptedFolder, withIntermediateDirectories: true)
        let encryptedFile = encryptedFolder.appendingPathComponent("Session_13380000000000001")
        try locked.data.write(to: encryptedFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: encryptedFile.path)
        let both = try BrowserImporter.load(chrome)
        XCTAssertFalse(both.tabsLocked)
        XCTAssertEqual(both.bookmarks.first?.title, "Pinned Tabs")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(3_600)], ofItemAtPath: encryptedFile.path)
        let stale = try BrowserImporter.load(chrome)
        XCTAssertTrue(stale.tabsLocked, "the plain file stopped being written")
        XCTAssertFalse(stale.bookmarks.contains { $0.title == "Open Tabs" })
        try FileManager.default.removeItem(at: profile.appendingPathComponent("Sessions"))
        XCTAssertTrue(try BrowserImporter.load(chrome).tabsLocked, "only the encrypted file")
        try FileManager.default.removeItem(at: encryptedFolder)

        // A newer file Chrome was still rewriting (no marker yet) is passed over for the last complete one.
        var rewriting = ChromiumSessionFixture(marker: false)
        rewriting.window(1, tabs: [(1, "https://half-written.example/", "Half written")])
        try writeSession(rewriting.data, named: "Session_13380000000000009", in: profile, age: -120)
        try writeSession(older.data, named: "Session_13380000000000000", in: profile)
        XCTAssertEqual(urls(try XCTUnwrap(try BrowserImporter.load(chrome).bookmarks.first).children), ["https://yesterday.example/"])
        try FileManager.default.removeItem(at: profile.appendingPathComponent("Sessions"))
        try writeSession(rewriting.data, named: "Session_13380000000000009", in: profile)
        XCTAssertEqual(try BrowserImporter.load(chrome).problems, ["Chrome's open tabs"], "only a half-written file: a note")
        XCTAssertThrowsError(try BrowserImportFormats.chromiumTabs(rewriting.data)) {
            XCTAssertTrue($0 is BrowserImportFormats.IncompleteSessionError)
        }
        try FileManager.default.removeItem(at: profile.appendingPathComponent("Sessions"))

        // A folder or a link named like a session file is not read.
        try writeSession(chromeSession.data, named: "Session_1", in: profile)
        let sessions = profile.appendingPathComponent("Sessions")
        try FileManager.default.createDirectory(at: sessions.appendingPathComponent("Session_9"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sessions.appendingPathComponent("Session_99"),
                                                   withDestinationURL: home.root.appendingPathComponent("elsewhere"))
        XCTAssertEqual(try BrowserImporter.load(chrome).bookmarks.first?.title, "Pinned Tabs")
    }

    /// Browsers from before 2021 keep `Current Session` in the profile (read only when there's no `Sessions` folder, so
    /// a leftover one never comes back); Opera keeps its profile in the data folder itself.
    func testCurrentSessionFileAndOperasFlatProfile() throws {
        let home = try makeHome()
        let (chrome, profile) = try makeChrome(in: home)
        var s = ChromiumSessionFixture(version: 1)
        s.window(1, tabs: [(1, "https://current.example/", "Current")])
        try s.data.write(to: profile.appendingPathComponent("Current Session"))
        XCTAssertEqual(try BrowserImporter.load(chrome).bookmarks.first?.children.compactMap(\.url?.absoluteString),
                       ["https://current.example/"])
        try FileManager.default.createDirectory(at: profile.appendingPathComponent("Sessions"), withIntermediateDirectories: true)
        XCTAssertFalse(try BrowserImporter.load(chrome).bookmarks.contains { $0.title == "Open Tabs" },
                       "a Sessions folder, even empty: the old file is a leftover")
        s = ChromiumSessionFixture()
        s.window(1, tabs: [(1, "https://current.example/", "Current")])

        let opera = home.root.appendingPathComponent("Library/Application Support/com.operasoftware.Opera", isDirectory: true)
        try FileManager.default.createDirectory(at: opera, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["roots": ["bookmark_bar": ["children": [
            ["type": "url", "name": "Opera bookmark", "url": "https://opera-bookmark.example/"]]]]])
            .write(to: opera.appendingPathComponent("Bookmarks"))
        try writeSession(s.data, named: "Session_13380000000000000", in: opera)
        let detected = try XCTUnwrap(BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil }))
            .first { $0.kind == .opera })
        let payload = try BrowserImporter.load(detected)
        XCTAssertEqual(payload.bookmarks.map(\.title), ["Open Tabs", "Opera bookmark"])
    }

    /// The import subtitle names open tabs only when a browser whose open tabs come over is here.
    func testImportSubtitleNamesOpenTabsOnlyWhenTheyComeOver() {
        var art = OnboardingArtState()
        art.importBrowsers = [.zen, .safari]
        XCTAssertEqual(art.importSubtitle, "Bookmarks and history from the browsers on this Mac, plus Spaces from Zen.")
        art.importBrowsers = [.brave]
        XCTAssertEqual(art.importSubtitle, "Bookmarks, history and open tabs from the browsers on this Mac.")
        art.importBrowsers = nil
        XCTAssertEqual(art.importSubtitle, "Bookmarks and history from the browsers on this Mac.")
    }

    /// Arc and Dia keep their tabs their own way: a Chromium session file in their profile isn't read on top.
    func testArcAndDiaDoNotReadChromiumSessions() throws {
        let home = try makeHome()
        try home.addArc()
        var s = ChromiumSessionFixture()
        s.window(1, tabs: [(1, "https://arc-session.example/", "Arc session")])
        let arcProfile = home.root.appendingPathComponent("Library/Application Support/Arc/User Data/Default", isDirectory: true)
        try FileManager.default.createDirectory(at: arcProfile, withIntermediateDirectories: true)
        try writeSession(s.data, named: "Session_13380000000000000", in: arcProfile)
        let arc = try XCTUnwrap(BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil }))
            .first { $0.kind == .arc })
        let payload = try BrowserImporter.load(arc)
        XCTAssertFalse(payload.bookmarks.contains { $0.title == "Open Tabs" })
    }

    // MARK: The onboarding path, as a user does it

    /// User story: someone switching from Chrome with a pinned tab, a tab group and two windows imports in onboarding;
    /// the tabs sit in "From Chrome" as Pinned Tabs and Open Tabs, the group a folder of its tabs.
    func testUserImportsChromeTabsInOnboarding() async throws {
        let home = try makeHome()
        let (_, profile) = try makeChrome(in: home)
        try writeSession(chromeSession.data, named: "Session_13380086400000000", in: profile)
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument],
                                              environment: ["AERE_SEARCH_URL_TEMPLATE": ""])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 12 bookmarks and 5 history entries from Chrome. Left in Chrome: 1 bookmark that isn't a web page.")
        saveSnapshot(window: window, "chrome-tab-import")
        let space = controller.targetSpace
        let from = try XCTUnwrap(pinnedFolder("From Chrome", in: space))
        XCTAssertEqual(Array(pinnedTitles(in: space, parent: from.id).prefix(2)), ["Pinned Tabs", "Open Tabs"])
        let group = try XCTUnwrap(pinnedFolder("Trip ✈️", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: group.id), ["koala.example", "quokka.example"])
        let pinned = try XCTUnwrap(pinnedFolder("Pinned Tabs", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: pinned.id), ["Wombat Mail"])
    }
}
