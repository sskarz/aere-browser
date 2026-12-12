//
//  TidyTabsE2ETests+Titles.swift
//  Aere BrowserE2ETests
//
//  (AI extras, Tidy Tab Titles; docs/features/m16-ai-extras.md) The rules (a table of real-world and hostile titles), the
//  model's answer checks, the real command through the Command Bar on real loaded pages, the tab's context menu, Undo,
//  fresh page titles winning, saved titles across relaunches (a sleeping tab stays asleep), the model's bad answers, a
//  tab closed or retitled mid-run, refusals (AI off, feature off, private window), and the automatic mode with the
//  battery rule.
//

import AppKit
import WebKit
import XCTest
@testable import Aere_Browser

extension TidyTabsE2ETests {
    // MARK: Helpers

    /// A page at `path` whose `<title>` is `title`. Served on the secondary origin (host "localhost"), so
    /// "… | Localhost" is the page's own site name.
    func titlePage(_ path: String, _ title: String) {
        let escaped = title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        fixtureServer.registerRoute(path) { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data("<!doctype html><meta charset=utf-8><title>\(escaped)</title><body>\(path)</body>".utf8))
        }
    }

    nonisolated func titlesJSON(_ entries: [(String, String)]) -> String {
        let list = entries.map { ["id": $0.0, "title": $0.1] }
        let data = try! JSONSerialization.data(withJSONObject: ["titles": list], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// The fake's answer: for every tab line whose title is a key of `answers`, that answer.
    func scriptTitles(_ answers: [String: String]) {
        fakeAI.respond(to: .tidyTitles) { [self] request in
            let lines = (request.untrusted.first { $0.label == "tabs" }?.text ?? "").split(separator: "\n").map(String.init)
            var entries: [(String, String)] = []
            for line in lines {
                let parts = line.components(separatedBy: " | ")
                if parts.count >= 2, let answer = answers[parts[1]] { entries.append((parts[0], answer)) }
            }
            return .json(titlesJSON(entries))
        }
    }

    func titleRequests() -> [FakeAIEngine.RecordedRequest] { fakeAI.requests.filter { $0.taskID == AITask.tidyTitles.id } }

    func rowLabel(_ id: UUID) throws -> String? {
        driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: try window())?.accessibilityLabel()
    }

    func waitForRow(_ id: UUID, _ expected: String, timeout: TimeInterval = 6) async -> Bool {
        await waitUntil(timeout: timeout) { (try? self.rowLabel(id)) == expected }
    }

    /// `addTodayTabs` sets the item's title after its handle exists; a handle made later (a sleeping tab after a relaunch)
    /// starts with it, so make the state say the same.
    func addTitledTabs(_ specs: [(title: String, url: String)]) throws -> [SidebarItem] {
        let items = try addTodayTabs(specs)
        for item in items { item.tab?.state.title = item.title }
        return items
    }

    func titlesFresh(storageID: UUID? = nil, arguments: [String] = [], features: [AIFeature: Bool] = [:]) {
        resetTidyHooks()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"] + arguments)
        enableAI(features: features)
    }

    func runTidyTitlesCommand() async throws {
        let controller = try browser
        try runCommand("shorten titles", in: controller)
        _ = await waitUntil(timeout: 10) { controller.titles.runs > 0 && !controller.titles.isRunning }
    }

    // MARK: Rules

    func testTitleRulesTable() throws {
        let cases: [(String, String?, String)] = [
            ("How to Build a Birdhouse | The Verge", "www.theverge.com", "How to Build a Birdhouse"),
            ("Inbox (3) - you@x.com - Gmail", "mail.google.com", "Inbox"),
            ("Swift Concurrency Explained - YouTube", "www.youtube.com", "Swift Concurrency Explained"),
            ("owner/repo: A tool for things · GitHub", "github.com", "owner/repo: A tool for things"),
            ("(3) WhatsApp", "web.whatsapp.com", "WhatsApp"),
            ("[12] Dashboard — Acme", "app.acme.io", "Dashboard"),
            ("(99+) Dashboard | Acme", "acme.io", "Dashboard"),
            ("Rome - Wikipedia", "en.wikipedia.org", "Rome"),
            ("Wikipedia - Rome", "en.wikipedia.org", "Rome"),
            ("Amazon.com: Blue Mug", "www.amazon.com", "Blue Mug"),
            ("GitHub: Let's build from here", "github.com", "Let's build from here"),
            ("Election results - BBC News", "www.bbc.co.uk", "Election results"),
            ("Weather » Tokyo", "weather.com", "Tokyo"),
            ("Inbox (12)", "mail.google.com", "Inbox"),
            ("(Draft) Notes | Notion", "www.notion.so", "(Draft) Notes"),
            ("1990–2000 Records – Discogs", "www.discogs.com", "1990–2000 Records"),
            ("C++ - Wikipedia", "wikipedia.org", "C++"),
            ("Build log — Twitter", "x.com", "Build log"),
            ("🎉 Party planning ideas - Pinterest", "pinterest.com", "🎉 Party planning ideas"),
            ("\u{202E}evil\u{202C} | The Verge", "theverge.com", "evil"),
            ("   spaced   out   title  ", "a.com", "spaced out title"),
            ("Tab\nwith\nnewlines | Localhost", "localhost", "Tab with newlines"),
            // Left alone.
            ("Google Docs", "docs.google.com", "Google Docs"),
            ("YouTube", "youtube.com", "YouTube"),
            ("example.com", "example.com", "example.com"),
            ("The Verge", "theverge.com", "The Verge"),
            ("A - B - C", "example.com", "A - B - C"),
            ("Re: hello | there", "x.org", "Re: hello | there"),
            ("Dashboard | Acme Corp", "acme.com", "Dashboard | Acme Corp"),
            ("Router – 192.168.0.1", "192.168.0.1", "Router – 192.168.0.1"),
            ("Foo | Bar", nil, "Foo | Bar"),
            ("---", "a.com", "---"),
            ("| | |", "a.com", "| | |"),
            ("مرحبا بالعالم | موقع", "example.com", "مرحبا بالعالم | موقع"),
            ("Cats", "pets.example", "Cats"),
        ]
        for (title, host, expected) in cases {
            let result = TabTitleTidier.rules(title: title, host: host)
            XCTAssertEqual(result, expected, "rules(\"\(title)\", \(host ?? "nil"))")
            XCTAssertFalse(result.isEmpty, "Never empty: \(title)")
            XCTAssertEqual(TabTitleTidier.rules(title: result, host: host), result, "Idempotent: \(title)")
        }
        // Only separators, empty, whitespace: never empty when there was something.
        XCTAssertEqual(TabTitleTidier.rules(title: "", host: "a.com"), "")
        XCTAssertEqual(TabTitleTidier.rules(title: " \n\t ", host: "a.com"), "")
        // A 2,000-character title keeps its words (the rules never cut) and goes to the model.
        let long = String(repeating: "word ", count: 400) + "| site.com"
        let longResult = TabTitleTidier.rules(title: long, host: "site.com")
        XCTAssertEqual(longResult, String(repeating: "word ", count: 400).trimmingCharacters(in: .whitespaces))
        XCTAssertTrue(TabTitleTidier.needsModel(longResult))
        XCTAssertFalse(TabTitleTidier.needsModel("Short"))
        XCTAssertFalse(TabTitleTidier.needsModel(String(repeating: "x", count: 40)))
        XCTAssertTrue(TabTitleTidier.needsModel(String(repeating: "x", count: 41)))
    }

    func testModelAnswerChecks() throws {
        let original = "How to bake the perfect sourdough bread at home - Localhost"
        let rules = TabTitleTidier.rules(title: original, host: "localhost")
        XCTAssertEqual(rules, "How to bake the perfect sourdough bread at home")
        func accepts(_ answer: String) -> String? { TabTitleTidier.accepts(answer, original: original, afterRules: rules, host: "localhost") }
        XCTAssertEqual(accepts("Bake perfect sourdough bread"), "Bake perfect sourdough bread")
        XCTAssertEqual(accepts("  Bake   perfect\nsourdough bread  "), "Bake perfect sourdough bread", "Collapsed")
        XCTAssertEqual(accepts("BAKE, perfect: sourdough!"), "BAKE, perfect: sourdough!", "Case and punctuation don't matter")
        XCTAssertNil(accepts("Baking perfect sourdough"), "An invented word")
        XCTAssertNil(accepts("Bread sourdough bake"), "Reordered")
        XCTAssertNil(accepts(""), "Empty")
        XCTAssertNil(accepts("   \n "), "Blank")
        XCTAssertNil(accepts("🎉"), "No words")
        XCTAssertNil(accepts("Localhost"), "Only the site's name")
        XCTAssertNil(accepts(rules), "Not shorter")
        XCTAssertNil(accepts("How to bake the perfect sourdough bread at home today now"), "Longer than the rules' result")
        XCTAssertNil(TabTitleTidier.accepts(String(repeating: "bake ", count: 9), original: String(repeating: "bake ", count: 20),
                                            afterRules: String(repeating: "bake ", count: 20), host: nil), "Over 40 characters")
        XCTAssertNil(TabTitleTidier.accepts("Party 🎉", original: "Party planning ideas for everyone at the office", afterRules: "Party planning ideas for everyone at the office", host: nil),
                     "An emoji that isn't in the title")
        XCTAssertEqual(TabTitleTidier.accepts("🎉 Party", original: "🎉 Party planning ideas for everyone at the office",
                                              afterRules: "🎉 Party planning ideas for everyone at the office", host: nil), "🎉 Party")
        XCTAssertEqual(TabTitleTidier.accepts("Café menu", original: "The Cafe menu for the whole family this winter",
                                              afterRules: "The Cafe menu for the whole family this winter", host: nil), "Café menu", "Diacritics fold")
        // The prompt line is one line with the title cut and no pipes.
        let line = TabTitlePrompt.line(id: "t0", title: "A | B\nC " + String(repeating: "x", count: 300), host: "WWW.Example.com")
        XCTAssertFalse(line.contains("\n"))
        XCTAssertEqual(line.components(separatedBy: " | ").count, 3, "id | title | host")
        XCTAssertTrue(line.hasSuffix(" | example.com"))
        XCTAssertLessThanOrEqual(line.count, 200)
        // Decoding: unknown ids and a repeated id are ignored, wrong shapes are nil.
        XCTAssertEqual(TabTitlePrompt.decode(json: #"{"titles":[{"id":"t0","title":"A"},{"id":"t0","title":"B"},{"id":"t9","title":"C"}]}"#, ids: ["t0", "t1"]), ["t0": "A"])
        XCTAssertNil(TabTitlePrompt.decode(json: #"{"titles":"no"}"#, ids: ["t0"]))
        XCTAssertNil(TabTitlePrompt.decode(json: "not json", ids: ["t0"]))
    }

    // MARK: The command on real pages

    func testTidyTitlesOnRealPagesWithUndoMenuAndFreshTitles() async throws {
        titlesFresh()
        titlePage("/tt/birdhouse", "Birdhouse plans - Localhost")
        titlePage("/tt/inbox", "(3) Inbox | Localhost")
        titlePage("/tt/long", "A very long page title about building birdhouses from reclaimed wood in the garden")
        titlePage("/tt/short", "Cats")
        titlePage("/tt/gallery", "Gallery | Localhost")
        titlePage("/tt/other", "Second gallery - Localhost")
        let base = fixtureURL("/", secondary: true).absoluteString.dropLast()
        var tabs: [String: BrowserTabHandle] = [:]
        for name in ["birdhouse", "inbox", "long", "short"] {
            tabs[name] = try await openTabAndWait(URL(string: "\(base)/tt/\(name)")!)
        }
        let longTitle = "A very long page title about building birdhouses from reclaimed wood in the garden"
        scriptTitles([longTitle: "Building birdhouses from reclaimed wood"])
        let controller = try browser

        try await scenario("the Command Bar runs it: rules at once, the model for the long one, only title + host are sent") {
            try runCommand("shorten titles", in: controller)
            let done = await waitUntil(timeout: 10) { controller.titles.runs == 1 && !controller.titles.isRunning }
            XCTAssertTrue(done)
            let birdhouse = try XCTUnwrap(tabs["birdhouse"]), inbox = try XCTUnwrap(tabs["inbox"])
            let long = try XCTUnwrap(tabs["long"]), short = try XCTUnwrap(tabs["short"])
            let rowsOK = await waitForRow(birdhouse.id, "Birdhouse plans")
            XCTAssertTrue(rowsOK)
            XCTAssertEqual(try rowLabel(inbox.id), "Inbox")
            XCTAssertEqual(try rowLabel(long.id), "Building birdhouses from reclaimed wood")
            XCTAssertEqual(try rowLabel(short.id), "Cats", "Short titles are left alone")
            // The page's real title is untouched (history, saved title).
            XCTAssertEqual(birdhouse.state.title, "Birdhouse plans - Localhost")
            XCTAssertEqual(long.state.title, longTitle)
            XCTAssertEqual(try ws.items[birdhouse.id]?.title, "Birdhouse plans - Localhost")
            // One model call, only for the long title; temp ids, title and host only, no address.
            let requests = titleRequests()
            XCTAssertEqual(requests.count, 1)
            let request = try XCTUnwrap(requests.first)
            XCTAssertEqual(request.feature, .tidyTitles)
            XCTAssertEqual(request.kind, .userStarted)
            XCTAssertTrue(request.isGuided)
            XCTAssertEqual(request.untrusted.map(\.label), ["tabs"])
            let block = try XCTUnwrap(request.untrusted.first).text
            XCTAssertEqual(block, "t0 | \(longTitle) | localhost")
            XCTAssertFalse(block.contains("/tt/"))
            let rendered = request.rendered
            let dataEnd = try XCTUnwrap(rendered.range(of: "</data>", options: .backwards))
            let taskStart = try XCTUnwrap(rendered.range(of: "Task (from the browser"))
            XCTAssertLessThanOrEqual(dataEnd.upperBound, taskStart.lowerBound, "The task comes after the data")
            XCTAssertEqual(controller.titles.lastResult, .applied(changed: 3))
            XCTAssertNotNil(controller.tidyTitlesUndoNotice, "The undo notice")
            XCTAssertEqual(controller.tidyTitlesUndoNotice?.message, "Shortened 3 titles")
        }

        try await scenario("a second run with nothing to change leaves the first run's Undo alone") {
            let before = titleRequests().count
            try runCommand("shorten titles", in: controller)
            XCTAssertEqual(controller.titles.lastResult, .nothingToChange)
            XCTAssertEqual(titleRequests().count, before, "Already group tabs aren't sent again")
            XCTAssertNotNil(controller.tidyTitlesUndoNotice, "The first run's notice stays")
            XCTAssertEqual(controller.titles.previous.count, 3)
        }

        try await scenario("a fresh page title wins at once: document.title and a navigation") {
            let birdhouse = try XCTUnwrap(tabs["birdhouse"])
            _ = try await driver.evaluateJavaScript("document.title = 'Birdhouse plans v2 - Localhost'; 0", in: webView(of: birdhouse))
            let retitled = await waitForRow(birdhouse.id, "Birdhouse plans v2 - Localhost")
            XCTAssertTrue(retitled, "The page's new title is shown as it is")
            // A navigation to another page: that page's own title.
            let inbox = try XCTUnwrap(tabs["inbox"])
            inbox.load(URL(string: "\(base)/tt/short")!)
            let navigated = await waitForRow(inbox.id, "Cats")
            XCTAssertTrue(navigated)
            XCTAssertEqual(inbox.state.displayTitle, "Cats")
        }

        try await scenario("Undo restores exactly what each tab had") {
            let long = try XCTUnwrap(tabs["long"])
            let undo = try XCTUnwrap(driver.findView(identifier: "aere.tidyTitlesUndo", in: try window()))
            XCTAssertNotNil(undo)
            controller.undoTidyTitles()
            let restored = await waitForRow(long.id, longTitle)
            XCTAssertTrue(restored)
            XCTAssertEqual(try rowLabel(try XCTUnwrap(tabs["birdhouse"]).id), "Birdhouse plans v2 - Localhost", "Undo doesn't touch what the page retitled")
            XCTAssertNil(long.state.titleOverride)
            XCTAssertNil(controller.tidyTitlesUndoNotice)
            XCTAssertNil(controller.titleCenter.savedOverride(of: long.id))
        }

        try await scenario("the tab's context menu: Shorten Title, then Restore Original Title") {
            for name in ["gallery", "other"] { tabs[name] = try await openTabAndWait(URL(string: "\(base)/tt/\(name)")!) }
            let gallery = try XCTUnwrap(tabs["gallery"])
            let ids = menuIdentifiers(for: .item(gallery.id), in: controller)
            XCTAssertTrue(ids.contains("aere.menu.tidyTitle"))
            XCTAssertFalse(ids.contains("aere.menu.restoreTitle"))
            try chooseMenuItem("aere.menu.tidyTitle", for: .item(gallery.id), in: controller)
            let tidied = await waitForRow(gallery.id, "Gallery")
            XCTAssertTrue(tidied)
            let other = try XCTUnwrap(tabs["other"])
            XCTAssertEqual(try rowLabel(other.id), "Second gallery - Localhost", "Only that tab")
            let after = menuIdentifiers(for: .item(gallery.id), in: controller)
            XCTAssertTrue(after.contains("aere.menu.restoreTitle"))
            XCTAssertFalse(after.contains("aere.menu.tidyTitle"))
            try chooseMenuItem("aere.menu.restoreTitle", for: .item(gallery.id), in: controller)
            let back = await waitForRow(gallery.id, "Gallery | Localhost")
            XCTAssertTrue(back)
            XCTAssertNil(controller.titleCenter.savedOverride(of: gallery.id))
        }
    }

    // MARK: Saved titles across relaunches

    func testSavedTitlesSurviveRelaunchAndSleepingTabsStayAsleep() async throws {
        let storage = UUID()
        titlesFresh(storageID: storage)
        titlePage("/tt/save-a", "Alpha notes - Localhost")
        titlePage("/tt/save-b", "Beta notes | Localhost")
        let base = fixtureURL("/", secondary: true).absoluteString.dropLast()
        let a = try await openTabAndWait(URL(string: "\(base)/tt/save-a")!)
        let b = try await openTabAndWait(URL(string: "\(base)/tt/save-b")!)
        let controller = try browser
        // The model isn't needed (both are short after the rules).
        try await runTidyTitlesCommand()
        let tidied = await waitForRow(a.id, "Alpha notes")
        XCTAssertTrue(tidied)
        XCTAssertEqual(try rowLabel(b.id), "Beta notes")
        XCTAssertEqual(titleRequests().count, 0, "Rules alone: no model request")
        // Saved off the main actor, debounced; flush for the test.
        controller.titleCenter.flush()
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot
        let profile = controller.currentSpace.profileID
        let file = TabTitleFile.url(root: root, profile: profile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let folderAttributes = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual((folderAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let saved = TabTitleFile.read(root: root, profile: profile)
        XCTAssertEqual(saved[a.id]?.title, "Alpha notes")
        XCTAssertEqual(saved[a.id]?.source, "Alpha notes - Localhost")
        let idA = a.id, idB = b.id
        let countA = fixtureServer.requestCount(matchingPath: "/tt/save-a")
        let countB = fixtureServer.requestCount(matchingPath: "/tt/save-b")

        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        enableAI()
        let relaunched = try browser
        let center = relaunched.titleCenter
        let applied = await waitUntil(timeout: 8) { center.loadedProfiles.contains(profile) }
        XCTAssertTrue(applied, "The profile's file is read")
        // Whichever tab isn't the selected one is still asleep: it shows its short title without loading anything.
        let items = [idA, idB].compactMap { relaunched.workspace.items[$0] }
        XCTAssertEqual(items.count, 2, "Both tabs came back")
        let selected = relaunched.selectedItemID
        for item in items {
            let tab = try XCTUnwrap(relaunched.workspace.tab(for: item))
            let expected = item.id == idA ? "Alpha notes" : "Beta notes"
            let shown = await waitUntil(timeout: 8) { tab.state.displayTitle == expected }
            XCTAssertTrue(shown, "Short title restored for \(expected); title is \(tab.state.title)")
            if item.id != selected {
                XCTAssertFalse(tab.isLoaded, "A sleeping tab stays asleep")
                XCTAssertTrue(tab.state.isHibernated)
            }
        }
        try await Task.sleep(for: .milliseconds(900))
        if selected != idA { XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/tt/save-a"), countA, "Never woken for its title") }
        if selected != idB { XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/tt/save-b"), countB, "Never woken for its title") }
        XCTAssertEqual(titleRequests().count, 0)
    }

    func testClosedTabAndDeletedProfileEntriesArePruned() async throws {
        let storage = UUID()
        titlesFresh(storageID: storage)
        let items = try addTitledTabs([("Alpha notes - Localhost", "http://localhost:9/a"), ("Beta notes - Localhost", "http://localhost:9/b")])
        let controller = try browser
        let center = controller.titleCenter
        try runCommand("shorten titles", in: controller)
        _ = await waitUntil(timeout: 8) { controller.titles.runs == 1 && !controller.titles.isRunning }
        XCTAssertEqual(center.stored.count, 2)
        // Closing a tab drops its entry at the next sync; the file follows.
        controller.closeTab(id: items[0].id)
        ws.notify()
        XCTAssertNil(center.savedOverride(of: items[0].id))
        XCTAssertNotNil(center.savedOverride(of: items[1].id))
        center.flush()
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot
        let profile = controller.currentSpace.profileID
        XCTAssertEqual(Array(TabTitleFile.read(root: root, profile: profile).keys), [items[1].id])
        // A file of a profile that doesn't exist is removed on the next launch.
        let ghost = UUID()
        TabTitleFile.write(root: root, profile: ghost, entries: [UUID(): TabTitleFile.Entry(title: "x", source: "y")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: TabTitleFile.url(root: root, profile: ghost).path))
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        enableAI()
        let gone = await waitUntil(timeout: 8) { !FileManager.default.fileExists(atPath: TabTitleFile.url(root: root, profile: ghost).path) }
        XCTAssertTrue(gone, "A deleted profile's file goes away")
        // Hostile files read as empty.
        try Data("{\"version\":1,\"titles\":{\"not-a-uuid\":{\"title\":\"x\",\"source\":\"y\"}}}".utf8)
            .write(to: TabTitleFile.url(root: root, profile: ghost))
        XCTAssertTrue(TabTitleFile.read(root: root, profile: ghost).isEmpty)
        try Data("garbage".utf8).write(to: TabTitleFile.url(root: root, profile: ghost))
        XCTAssertTrue(TabTitleFile.read(root: root, profile: ghost).isEmpty)
        TabTitleFile.remove(root: root, profile: ghost)
    }

    // MARK: The model's answers

    func testBadModelAnswersFallBackToTheRules() async throws {
        titlesFresh()
        let title = "A very long page title about building birdhouses from reclaimed wood in the garden"
        let withSite = title + " - Localhost"
        let items = try addTitledTabs([(withSite, "http://localhost:9/long"), ("Plain short title", "http://localhost:9/short")])
        let controller = try browser
        let center = controller.titleCenter
        let id = items[0].id
        let cases: [(String, FakeAIEngine.Output)] = [
            ("invented word", .json(titlesJSON([("t0", "Building wooden birdhouses")]))),
            ("reordered", .json(titlesJSON([("t0", "Garden birdhouses building")]))),
            ("too long", .json(titlesJSON([("t0", "A very long page title about building birdhouses from")]))),
            ("empty", .json(titlesJSON([("t0", "")]))),
            ("only emoji", .json(titlesJSON([("t0", "🪺")]))),
            ("unknown id", .json(titlesJSON([("t7", "Building birdhouses")]))),
            ("malformed JSON", .json("{\"titles\": [ {\"id\": ")),
            ("wrong shape", .json("{\"titles\":\"no\"}")),
            ("model failure", .failure(.timedOut)),
            ("refused", .failure(.refused)),
        ]
        for (name, output) in cases {
            await scenario("bad answer: \(name)") {
                fakeAI.respond(to: .tidyTitles, with: output)
                controller.titles.undoNoticeSeconds = 30
                let runs = controller.titles.runs
                controller.tidyTitles()
                _ = await waitUntil(timeout: 8) { controller.titles.runs == runs + 1 && !controller.titles.isRunning }
                // The rules' result (site name removed) stands; the model's answer was not used.
                XCTAssertEqual(ws.items[id]?.tab?.state.displayTitle, title, name)
                controller.undoTidyTitles()
                XCTAssertEqual(ws.items[id]?.tab?.state.displayTitle, withSite, "Undo: \(name)")
            }
        }
        XCTAssertGreaterThan(center.rejectedAnswers, 0)
        // A good answer is used.
        fakeAI.respond(to: .tidyTitles, with: .json(titlesJSON([("t0", "Building birdhouses from reclaimed wood")])))
        controller.tidyTitles()
        let used = await waitUntil(timeout: 8) { self.ws.items[id]?.tab?.state.displayTitle == "Building birdhouses from reclaimed wood" }
        XCTAssertTrue(used)
        XCTAssertEqual(ws.items[items[1].id]?.tab?.state.displayTitle, "Plain short title")
        XCTAssertFalse(ws.items[id]?.tab?.isLoaded ?? true, "Nothing was woken")
    }

    func testRunWithDelayRulesFirstThenModelAndStaleTabsAreDiscarded() async throws {
        titlesFresh()
        let longA = "A very long page title about building birdhouses from reclaimed wood in the garden"
        let longB = "Another very long title about the history of garden furniture in early modern Europe"
        let longC = "Third very long title about cooking noodles with seasonal vegetables and fresh herbs"
        let items = try addTitledTabs([("Quick notes - Localhost", "http://localhost:9/q"), (longA, "http://localhost:9/a"),
                                      (longB, "http://localhost:9/b"), (longC, "http://localhost:9/c")])
        scriptTitles([longA: "Building birdhouses from reclaimed wood", longB: "History of garden furniture",
                      longC: "Cooking noodles with seasonal vegetables"])
        fakeAI.setDelay(.milliseconds(500), for: .tidyTitles)
        let controller = try browser
        let center = controller.titleCenter
        controller.tidyTitles()
        // Rules are in at once, the notice is up, the model is still working.
        XCTAssertTrue(controller.titles.isRunning)
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Quick notes")
        XCTAssertEqual(items[1].tab?.state.displayTitle, longA, "Not yet")
        XCTAssertNotNil(controller.tidyTitlesUndoNotice)
        XCTAssertEqual(controller.titles.lastModelJobs, 3)
        // Mid-run: one tab is retitled by its page, one is closed.
        items[1].tab?.state.title = "Retitled while the model worked"
        controller.closeTab(id: items[2].id)
        let finished = await waitUntil(timeout: 8) { !controller.titles.isRunning }
        XCTAssertTrue(finished)
        XCTAssertEqual(items[1].tab?.state.displayTitle, "Retitled while the model worked", "A retitled tab's answer is discarded")
        XCTAssertNil(ws.items[items[2].id], "Closed")
        XCTAssertEqual(items[3].tab?.state.displayTitle, "Cooking noodles with seasonal vegetables")
        XCTAssertGreaterThanOrEqual(center.staleDiscards, 1)
        XCTAssertEqual(controller.titles.lastResult, .applied(changed: 2))
        XCTAssertEqual(controller.tidyTitlesUndoNotice?.message, "Shortened 2 titles")
        // Undo restores; Undo while a run is going cancels it.
        controller.undoTidyTitles()
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Quick notes - Localhost")
        XCTAssertEqual(items[3].tab?.state.displayTitle, longC)
        fakeAI.setDelay(.seconds(2), for: .tidyTitles)
        controller.tidyTitles()
        XCTAssertTrue(controller.titles.isRunning)
        controller.undoTidyTitles()
        XCTAssertFalse(controller.titles.isRunning)
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Quick notes - Localhost")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(items[3].tab?.state.displayTitle, longC, "A cancelled run changes nothing after the fact")
    }

    func testBatchesOfTwentyAndExclusions() async throws {
        titlesFresh()
        var specs: [(title: String, url: String)] = []
        for index in 0..<45 {
            specs.append(("Very long title number \(index) about assorted topics that is surely over forty characters", "http://localhost:9/p\(index)"))
        }
        let items = try addTitledTabs(specs)
        // Not website tabs: a new tab and an about: page are skipped.
        let blank = ws.openTab(url: nil, in: try browser.currentSpace, load: false)
        let about = ws.openTab(url: URL(string: "about:blank"), in: try browser.currentSpace, load: false)
        about.title = "About page that is long enough to exceed the forty character limit"
        blank.title = "Blank page that is long enough to exceed the forty character limit"
        about.tab?.state.title = about.title
        blank.tab?.state.title = blank.title
        fakeAI.respond(to: .tidyTitles) { [self] request in
            let lines = (request.untrusted.first?.text ?? "").split(separator: "\n").map(String.init)
            return .json(titlesJSON(lines.map { line in
                let parts = line.components(separatedBy: " | ")
                return (parts[0], parts[1].components(separatedBy: " ").prefix(5).joined(separator: " "))
            }))
        }
        let controller = try browser
        controller.tidyTitles()
        let finished = await waitUntil(timeout: 15) { !controller.titles.isRunning }
        XCTAssertTrue(finished)
        let requests = titleRequests()
        XCTAssertEqual(requests.count, 5, "45 tabs: 10 x 4 + 5")
        XCTAssertEqual(requests.map { ($0.untrusted.first?.text ?? "").split(separator: "\n").count }, [10, 10, 10, 10, 5])
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Very long title number 0")
        XCTAssertEqual(items[44].tab?.state.displayTitle, "Very long title number 44")
        XCTAssertEqual(blank.tab?.state.displayTitle, blank.tab?.state.title, "No address: skipped")
        XCTAssertNil(about.tab?.state.titleOverride, "about: pages are skipped")
        XCTAssertEqual(controller.titles.lastResult, .applied(changed: 45))
    }

    // MARK: Refusals

    func testRefusalsAiOffFeatureOffAndPrivateWindows() async throws {
        titlesFresh()
        let items = try addTitledTabs([("Quick notes - Localhost", "http://localhost:9/q")])
        let controller = try browser
        let window = try self.window()
        func noticeValue() -> String? { driver.findView(identifier: "aere.aiNotice", in: window)?.accessibilityValue() as? String }

        try await scenario("AI off: the command shows the notice, nothing changes, the menu hides Shorten Title") {
            enableAI(false)
            XCTAssertFalse(menuIdentifiers(for: .item(items[0].id), in: controller).contains("aere.menu.tidyTitle"))
            try runCommand("shorten titles", in: controller)
            XCTAssertEqual(noticeValue(), "unavailable.turnedOff")
            XCTAssertEqual(controller.titles.lastResult, .refused("unavailable.turnedOff"))
            XCTAssertNil(items[0].tab?.state.titleOverride)
            XCTAssertEqual(titleRequests().count, 0)
        }
        try await scenario("feature off") {
            enableAI(true, features: [.tidyTitles: false])
            XCTAssertFalse(menuIdentifiers(for: .item(items[0].id), in: controller).contains("aere.menu.tidyTitle"))
            try runCommand("shorten titles", in: controller)
            XCTAssertEqual(noticeValue(), "unavailable.featureOff")
            XCTAssertNil(items[0].tab?.state.titleOverride)
            enableAI(true, features: [.tidyTitles: true])
            controller.hideTidyTitlesNotices()
        }
        try await scenario("model unavailable: the rules still run, no model request") {
            fakeAI.availability = .unavailable(.appleIntelligenceOff)
            try runCommand("shorten titles", in: controller)
            _ = await waitUntil(timeout: 8) { controller.titles.lastResult == .applied(changed: 1) }
            XCTAssertEqual(items[0].tab?.state.displayTitle, "Quick notes")
            XCTAssertEqual(titleRequests().count, 0)
            controller.undoTidyTitles()
            fakeAI.availability = .available
        }
        try await scenario("a private window: refused with the incognito notice, nothing stored, no menu item") {
            let incognito = AereAppController.shared.openIncognitoWindow()
            let tab = incognito.openTab(url: URL(string: "http://localhost:9/p")!)
            tab.state.title = "Private notes - Localhost"
            incognito.tidyTitles()
            let privateWindow = try XCTUnwrap(incognito.window)
            XCTAssertEqual(driver.findView(identifier: "aere.aiNotice", in: privateWindow)?.accessibilityValue() as? String, "unavailable.incognito")
            XCTAssertNil(tab.state.titleOverride)
            XCTAssertFalse(menuIdentifiers(for: .item(tab.id), in: incognito).contains("aere.menu.tidyTitle"))
            XCTAssertNil(incognito.titleCenter.storageRoot)
            XCTAssertTrue(incognito.titleCenter.stored.isEmpty)
            XCTAssertFalse(incognito.titleCenter.set(tab.id, to: TabTitleOverride(title: "x", source: tab.state.title)),
                           "The centre refuses in incognito")
            XCTAssertEqual(titleRequests().count, 0)
            incognito.window?.close()
        }
    }

    // MARK: Automatic mode

    func testAutomaticModeAppliesRulesAtOnceAndTheModelDebounced() async throws {
        titlesFresh(features: [.tidyTitlesAutomatic: true])
        let longTitle = "A very long page title about building birdhouses from reclaimed wood in the garden"
        titlePage("/tt/auto-rules", "(2) Auto notes - Localhost")
        titlePage("/tt/auto-long", longTitle)
        scriptTitles([longTitle: "Building birdhouses from reclaimed wood"])
        let controller = try browser
        controller.titleCenter.automaticDebounce = 0.3
        controller.titleCenter.syncAutomatic()
        let base = fixtureURL("/", secondary: true).absoluteString.dropLast()
        let rules = controller.openTab(url: URL(string: "\(base)/tt/auto-rules")!)
        let shown = await waitUntil(timeout: 8) { rules.state.displayTitle == "Auto notes" }
        XCTAssertTrue(shown, "Rules apply as the title arrives; title is \(rules.state.title)")
        XCTAssertEqual(rules.state.title, "(2) Auto notes - Localhost")
        XCTAssertEqual(titleRequests().count, 0, "No model request for a title the rules fixed")
        let long = controller.openTab(url: URL(string: "\(base)/tt/auto-long")!)
        // The model is asked after the debounce, as automatic work.
        let modelUsed = await waitUntil(timeout: 8) { long.state.displayTitle == "Building birdhouses from reclaimed wood" }
        XCTAssertTrue(modelUsed)
        let request = try XCTUnwrap(titleRequests().first)
        XCTAssertEqual(request.kind, .automatic)
        XCTAssertEqual(request.feature, .tidyTitlesAutomatic)
        XCTAssertEqual(request.priority, .automatic)
        // A page that changes its title is handled again; a switch turned off stops it.
        _ = try await driver.evaluateJavaScript("document.title = '[7] Changed notes | Localhost'; 0", in: webView(of: rules))
        let changed = await waitUntil(timeout: 8) { rules.state.displayTitle == "Changed notes" }
        XCTAssertTrue(changed)
        enableAI(true, features: [.tidyTitlesAutomatic: false])
        _ = try await driver.evaluateJavaScript("document.title = '[8] Off notes | Localhost'; 0", in: webView(of: rules))
        _ = await waitUntil(timeout: 5) { rules.state.title == "[8] Off notes | Localhost" }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(rules.state.displayTitle, "[8] Off notes | Localhost", "Switched off: titles are left as the page has them")
    }

    func testAutomaticModeOnLowBatteryAppliesRulesButNeverAsksTheModel() async throws {
        titlesFresh(arguments: ["--ai-on-battery", "--ai-battery-percent=20"], features: [.tidyTitlesAutomatic: true])
        let longTitle = "A very long page title about building birdhouses from reclaimed wood in the garden"
        titlePage("/tt/bat-long", longTitle + " - Localhost")
        titlePage("/tt/bat-rules", "(4) Battery notes | Localhost")
        let controller = try browser
        controller.titleCenter.automaticDebounce = 0.2
        controller.titleCenter.syncAutomatic()
        let base = fixtureURL("/", secondary: true).absoluteString.dropLast()
        let rules = controller.openTab(url: URL(string: "\(base)/tt/bat-rules")!)
        let long = controller.openTab(url: URL(string: "\(base)/tt/bat-long")!)
        let ok = await waitUntil(timeout: 8) { rules.state.displayTitle == "Battery notes" }
        XCTAssertTrue(ok, "Rules need no model")
        let skipped = await waitUntil(timeout: 8) { controller.titleCenter.automaticModelSkips >= 1 }
        XCTAssertTrue(skipped, "The battery rule held the model back")
        XCTAssertEqual(titleRequests().count, 0, "No model request on a low battery")
        XCTAssertEqual(long.state.displayTitle, longTitle, "Rules only: the site name is gone, the rest is as it was")
        // On demand still runs on a low battery (the user asked).
        scriptTitles([longTitle: "Building birdhouses from reclaimed wood"])
        controller.tidyTitles()
        let asked = await waitUntil(timeout: 8) { long.state.displayTitle == "Building birdhouses from reclaimed wood" }
        XCTAssertTrue(asked)
        XCTAssertEqual(titleRequests().last?.kind, .userStarted)
    }

    // MARK: QA (adversarial)

    /// QA #855: hostile files (links, huge, wrong shapes, control characters) read as nothing or are skipped, and a linked folder is never written through.
    func testQAHostileTitleFilesAreIgnoredOrBounded() throws {
        let manager = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aere-tt-qa-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: root.appendingPathComponent("TabTitles"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let profile = UUID()
        let file = TabTitleFile.url(root: root, profile: profile)
        let id = UUID().uuidString.lowercased()
        func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
        func entry(_ title: String, _ source: String) -> String {
            let t = String(data: try! JSONEncoder().encode(title), encoding: .utf8)!, s = String(data: try! JSONEncoder().encode(source), encoding: .utf8)!
            return "{\"version\":1,\"titles\":{\"\(id)\":{\"title\":\(t),\"source\":\(s)}}}"
        }
        try write(entry("Short", "Short - Site"))
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profile).count, 1, "A good file reads")
        for (name, text) in [("control characters", entry("Bad\u{7}title", "x")), ("bidi override", entry("Evil\u{202E}gnp", "x")),
                             ("line separator", entry("A\u{2028}B", "x")), ("2,001-character title", entry(String(repeating: "a", count: 2001), "x")),
                             ("2,001-character source", entry("a", String(repeating: "a", count: 2001))), ("empty title", entry("", "x")),
                             ("wrong types", "{\"version\":1,\"titles\":{\"\(id)\":{\"title\":5,\"source\":[]}}}"),
                             ("titles an array", "{\"version\":1,\"titles\":[1,2]}"), ("version 2", entry("a", "b").replacingOccurrences(of: "\"version\":1", with: "\"version\":2")),
                             ("NUL bytes", "{\"version\":1,\"titles\":{\"\(id)\\u0000\":{\"title\":\"a\",\"source\":\"b\"}}}"),
                             ("not JSON", "\u{0}\u{0}\u{0}"), ("empty", "")] {
            try write(text)
            XCTAssertTrue(TabTitleFile.read(root: root, profile: profile).isEmpty, "Ignored: \(name)")
        }
        // Over the byte cap: not even read.
        try Data(repeating: 0x20, count: TabTitleFile.maxFileBytes + 1).write(to: file)
        XCTAssertTrue(TabTitleFile.read(root: root, profile: profile).isEmpty, "Over the size cap")
        // A link where the file should be is not followed.
        let target = root.appendingPathComponent("target.json")
        try Data(entry("Short", "Short - Site").utf8).write(to: target)
        try manager.removeItem(at: file)
        try manager.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertTrue(TabTitleFile.read(root: root, profile: profile).isEmpty, "A symlinked file reads as empty")
        // Writing replaces the link itself and leaves its target alone.
        TabTitleFile.write(root: root, profile: profile, entries: [UUID(): .init(title: "A", source: "A - B")])
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profile).count, 1)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), entry("Short", "Short - Site"), "The link's target is untouched")
        // A linked folder is never written through.
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let root2 = root.appendingPathComponent("r2", isDirectory: true)
        try manager.createDirectory(at: root2, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: TabTitleFile.folder(root: root2), withDestinationURL: elsewhere)
        TabTitleFile.write(root: root2, profile: profile, entries: [UUID(): .init(title: "A", source: "A - B")])
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: elsewhere.path), [], "Nothing written through a linked folder")
        // More than the entry cap: bounded.
        var many = "{\"version\":1,\"titles\":{"
        many += (0..<(TabTitleFile.maxEntries + 50)).map { _ in "\"\(UUID().uuidString)\":{\"title\":\"a\",\"source\":\"b\"}" }.joined(separator: ",")
        many += "}}"
        try manager.removeItem(at: file)
        try write(many)
        XCTAssertLessThanOrEqual(TabTitleFile.read(root: root, profile: profile).count, TabTitleFile.maxEntries)
    }

    /// QA #856: another profile's id in a profile's file is not applied; a tab moved to another profile takes its short title along (file included).
    func testQAForeignProfileEntriesAndMovedTabsKeepTheirTitlesInTheRightFile() async throws {
        let storage = UUID()
        titlesFresh(storageID: storage)
        let controller = try browser
        let (work, workSpace) = try makeWorkSpace(in: controller)
        let items = try addTitledTabs([("Alpha notes - Localhost", "http://localhost:9/a"), ("Beta notes | Localhost", "http://localhost:9/b")])
        let defaultProfile = controller.currentSpace.profileID
        let foreign = ws.openTab(url: URL(string: "http://localhost:9/w"), in: workSpace, load: false)
        foreign.title = "Work notes - Localhost"
        foreign.tab?.state.title = foreign.title
        ws.save(items + [foreign])  // titles set by hand are persisted so the relaunch sees them
        try await runTidyTitlesCommand()
        let center = controller.titleCenter
        XCTAssertEqual(center.stored.count, 2)
        // Move Beta to the Work profile: the entry follows (the handle is rebuilt; its title is the saved page title).
        ws.moveToSpace(items[1].id, spaceID: workSpace.id)
        ws.notify()
        XCTAssertEqual(center.stored[items[1].id]?.profileID, work.id, "Re-homed")
        center.flush()
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot
        XCTAssertEqual(Set(TabTitleFile.read(root: root, profile: defaultProfile).keys), [items[0].id])
        XCTAssertEqual(Set(TabTitleFile.read(root: root, profile: work.id).keys), [items[1].id])
        // Forge: the default profile's file also lists the Work tab (never tidied) with a matching source.
        var forged = TabTitleFile.read(root: root, profile: defaultProfile)
        forged[foreign.id] = .init(title: "Pwned", source: "Work notes - Localhost")
        TabTitleIO.queue.sync { TabTitleFile.write(root: root, profile: defaultProfile, entries: forged) }
        let foreignID = foreign.id, alphaID = items[0].id
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        enableAI()
        let relaunched = try browser
        let loaded = await waitUntil(timeout: 8) { relaunched.titleCenter.loadedProfiles.contains(defaultProfile) }
        XCTAssertTrue(loaded)
        let alpha = try XCTUnwrap(relaunched.workspace.items[alphaID].flatMap { relaunched.workspace.tab(for: $0) })
        let shown = await waitUntil(timeout: 5) { alpha.state.displayTitle == "Alpha notes" }
        XCTAssertTrue(shown, "Its own entry applies")
        let other = try XCTUnwrap(relaunched.workspace.items[foreignID].flatMap { relaunched.workspace.tab(for: $0) })
        XCTAssertEqual(other.state.displayTitle, "Work notes - Localhost", "Another profile's entry in this file is not applied")
        XCTAssertNil(relaunched.titleCenter.savedOverride(of: foreignID))
    }

    /// QA: five quick presses run once; Undo after a second (no-op) run still restores everything; the page keeps its real title.
    func testQARapidRepeatedRunsRunOnceAndUndoStillRestores() async throws {
        titlesFresh()
        let longTitle = "A very long page title about building birdhouses from reclaimed wood in the garden"
        let items = try addTitledTabs([("Alpha - Localhost", "http://localhost:9/a"), (longTitle, "http://localhost:9/l")])
        fakeAI.setDelay(.milliseconds(400), for: .tidyTitles)
        scriptTitles([longTitle: "Building birdhouses from reclaimed wood"])
        let controller = try browser
        for _ in 0..<5 { controller.tidyTitles() }
        XCTAssertEqual(controller.titles.runs, 1, "A press while running is ignored")
        let done = await waitUntil(timeout: 10) { !controller.titles.isRunning }
        XCTAssertTrue(done)
        XCTAssertEqual(titleRequests().count, 1)
        XCTAssertEqual(items[1].tab?.state.displayTitle, "Building birdhouses from reclaimed wood")
        controller.tidyTitles()
        XCTAssertEqual(controller.titles.lastResult, .nothingToChange)
        XCTAssertEqual(titleRequests().count, 1, "Nothing new to ask")
        let undo = try XCTUnwrap(driver.findView(identifier: "aere.tidyTitlesUndo", in: try window()), "The first run's Undo stays")
        controller.undoTidyTitles()
        _ = undo
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Alpha - Localhost")
        XCTAssertEqual(items[1].tab?.state.displayTitle, longTitle)
        XCTAssertTrue(controller.titleCenter.stored.isEmpty)
    }

    /// QA: two windows of one workspace: one closes mid-run (cancelled, late answers dropped), the other's titles and Undo are unaffected.
    func testQATwoWindowsClosingOneMidRunAndUndoInTheOther() async throws {
        titlesFresh()
        let longTitle = "A very long page title about building birdhouses from reclaimed wood in the garden"
        let items = try addTitledTabs([("Alpha - Localhost", "http://localhost:9/a"), (longTitle, "http://localhost:9/l")])
        scriptTitles([longTitle: "Building birdhouses from reclaimed wood"])
        let first = try browser
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        XCTAssertTrue(second.workspace === first.workspace)
        fakeAI.setDelay(.milliseconds(500), for: .tidyTitles)
        second.tidyTitles()
        XCTAssertTrue(second.titles.isRunning)
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Alpha", "Rules are visible in both windows at once")
        second.window?.close()
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertFalse(second.titles.isRunning)
        XCTAssertEqual(items[1].tab?.state.displayTitle, longTitle, "A closed window's late answer is dropped")
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Alpha", "The rules' result stays")
        // The first window runs the model now, then undoes.
        fakeAI.setDelay(.milliseconds(0), for: .tidyTitles)
        first.tidyTitles()
        let ok = await waitUntil(timeout: 8) { items[1].tab?.state.displayTitle == "Building birdhouses from reclaimed wood" }
        XCTAssertTrue(ok)
        first.undoTidyTitles()
        XCTAssertEqual(items[1].tab?.state.displayTitle, longTitle)
        XCTAssertEqual(items[0].tab?.state.displayTitle, "Alpha", "Undo restores only what its own run changed")
    }

    /// QA: the automatic mode's observation loops follow the switches and the tab handles, and nothing leaks.
    func testQAAutomaticLoopsFollowSwitchesAndHandles() async throws {
        titlesFresh(features: [.tidyTitlesAutomatic: true])
        let items = try addTitledTabs((0..<5).map { ("Note \($0) - Localhost", "http://localhost:9/n\($0)") })
        let controller = try browser
        let center = controller.titleCenter
        center.syncAutomatic()
        let base = center.autoLoopCount
        XCTAssertGreaterThanOrEqual(base, 5)
        enableAI(true, features: [.tidyTitlesAutomatic: false])
        XCTAssertEqual(center.autoLoopCount, 0, "Switched off: every loop is gone")
        enableAI(true, features: [.tidyTitlesAutomatic: true])
        center.syncAutomatic()
        XCTAssertEqual(center.autoLoopCount, base)
        // A handle replaced (as a profile move does): one loop per tab still, on the new handle.
        let old = try XCTUnwrap(items[0].tab)
        items[0].tab = nil
        let new = try XCTUnwrap(ws.tab(for: items[0]))
        XCTAssertFalse(old === new)
        center.syncAutomatic()
        XCTAssertEqual(center.autoLoopCount, base)
        new.state.isHibernated = false  // the automatic mode leaves sleeping tabs alone
        new.state.title = "(3) Fresh - Localhost"
        let applied = await waitUntil(timeout: 5) { new.state.displayTitle == "Fresh" }
        XCTAssertTrue(applied, "The new handle is watched")
        // A closed tab's loop goes with it.
        controller.closeTab(id: items[1].id)
        ws.notify()
        XCTAssertEqual(center.autoLoopCount, base - 1)
        // Master switch off also drops them.
        enableAI(false)
        XCTAssertEqual(center.autoLoopCount, 0)
    }

    /// QA: a tab whose title flips while it is tidied shows the page's own title in between; sleeping tabs are never woken; Favorites are skipped.
    func testQAFlippingTitlesSleepingTabsAndFavorites() async throws {
        titlesFresh()
        titlePage("/tt/flip", "(1) Flip notes - Localhost")
        let base = fixtureURL("/", secondary: true).absoluteString.dropLast()
        let tab = try await openTabAndWait(URL(string: "\(base)/tt/flip")!)
        let controller = try browser
        try await runTidyTitlesCommand()
        XCTAssertEqual(tab.state.displayTitle, "Flip notes")
        _ = try await driver.evaluateJavaScript("document.title = 'Other page'; 0", in: webView(of: tab))
        _ = await waitUntil(timeout: 5) { tab.state.title == "Other page" }
        XCTAssertEqual(tab.state.displayTitle, "Other page", "A new page title wins at once")
        ws.notify()
        XCTAssertNil(controller.titleCenter.savedOverride(of: tab.id), "Forgotten at the next sync")
        // A reload with the same title is no change.
        let sameTitle = try await openTabAndWait(URL(string: "\(base)/tt/flip")!)
        try await runTidyTitlesCommand()
        let before = sameTitle.state.displayTitle
        _ = try await driver.evaluateJavaScript("location.reload(); 0", in: webView(of: sameTitle))
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(sameTitle.state.displayTitle, before, "Reload keeps the short title")
        // Hibernate and wake: the override is on the handle, so a sleeping tab shows it and nothing loads it.
        (sameTitle as? WebKitTab)?.hibernate()
        XCTAssertEqual(sameTitle.state.displayTitle, before)
        ws.notify()
        XCTAssertTrue(sameTitle.state.isHibernated, "The feature never wakes a tab")
        XCTAssertEqual(sameTitle.state.displayTitle, before)
    }

    /// QA: sync cost with 1,000 tabs and 200 saved titles: no file I/O and no handle for an unsaved item.
    func testQASyncStaysCheapWithAThousandTabs() throws {
        titlesFresh()
        let specs = (0..<1000).map { ("Tab \($0) - Localhost", "http://localhost:9/p\($0)") }
        let items = try ws.performBatch { try addTitledTabs(specs) }
        let controller = try browser
        let center = controller.titleCenter
        for item in items.prefix(200) { _ = center.set(item.id, to: TabTitleOverride(title: "Tab \(item.title.dropFirst(4).prefix(3))", source: item.title)) }
        let handlesBefore = items.filter { $0.tab != nil }.count
        let written = center.filesWritten
        let start = ContinuousClock.now
        for _ in 0..<20 { center.sync() }
        let millis = Double((ContinuousClock.now - start).components.attoseconds) / 1e18 * 1000 / 20
        print("AIEXTRAS-METRIC titleSyncMs=\(String(format: "%.3f", millis)) tabs=1000 saved=200")
        XCTAssertLessThan(millis, 20, "A sync with 200 saved titles")
        XCTAssertEqual(center.filesWritten, written, "A sync writes nothing")
        XCTAssertEqual(items.filter { $0.tab != nil }.count, handlesBefore, "A sync makes no handles")
    }

    /// QA: typing "tidy" keeps Tidy Today Tabs first; Tidy Tab Titles is reachable by its own words and is in the Tools menu.
    func testQACommandBarOrderAndMenus() async throws {
        titlesFresh()
        let win = try window()
        let rows = try await commandBarRows(for: "tidy", window: win)
        let titles = rows.map(\.title)
        XCTAssertEqual(titles.first, "Group Today Tabs", "Old behaviour: \(titles)")
        XCTAssertTrue(titles.contains("Shorten Tab Titles"), "Reachable: \(titles)")
        try browser.commandBar.dismiss()
        XCTAssertTrue(AppCommand.toolsMenuCommands.contains(.tidyTabTitles))
        XCTAssertEqual(Set(AppCommand.allCases.map(\.title)).count, AppCommand.allCases.count, "Command titles are unique")
    }
}
