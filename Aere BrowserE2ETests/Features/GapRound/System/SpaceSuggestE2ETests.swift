//
//  SpaceSuggestE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10, space-suggest; docs/features/system-2026-12-10.md section 4) "Move to <Space>?" for new tabs.
//  The user story: three Spaces (Cooking, Programming, Travel) with a few tabs each, Sam in Cooking, a link about a Swift
//  compiler bug arrives from another app → banner → Move keeps the live web view; Not Now / Never; ambiguous or unrelated
//  pages get no banner; private windows, AI off and the feature off get nothing; the banner follows the tab.
//  The embedder is `FakePageEmbedder` with a small synonym table (the real model has its own opt-in test).
//

import AppKit
import WebKit
import XCTest
@testable import Aere_Browser

@MainActor
final class SpaceSuggestE2ETests: AereE2ETestCase {
    var embedder = FakePageEmbedder()
    var cooking: Space!
    var programming: Space!
    var travel: Space!

    override func tearDownWithError() throws {
        HistoryVectorIndex.embedderOverride = nil
        SpaceSuggestController.embedderOverride = nil
        SpaceSuggestController.movedToastSeconds = 8
        TabNoticeView.answerDelay = 0.5
        AereAppController.shared.externalURLRouter = nil
        try super.tearDownWithError()
    }

    // MARK: - Setup

    func controller() throws -> SpaceSuggestController {
        try XCTUnwrap(SystemServices.spaceSuggestController(for: workspace), "the suggestion controller")
    }

    /// Starts a session with three Spaces of three topics (Sam is in Cooking) and switches the feature on.
    /// `seed: false` reopens the storage the previous session left (same `storageID`).
    @discardableResult
    func startSuggest(storageID: UUID = UUID(), arguments: [String] = [], ai: Bool = true, feature: Bool = true,
                      seed: Bool = true) throws -> NSWindow {
        embedder = FakePageEmbedder()
        embedder.synonyms = [
            "recipe": "cookword", "curry": "cookword", "pasta": "cookword", "dinner": "cookword", "noodle": "cookword",
            "supper": "cookword", "weeknight": "cookword",
            "swift": "codeword", "bug": "codeword", "issue": "codeword", "github": "codeword", "compiler": "codeword",
            "concurrency": "codeword",
            "flight": "tripword", "flights": "tripword", "rome": "tripword", "kyoto": "tripword", "hotel": "tripword",
            "airline": "tripword", "ticket": "tripword", "booking": "tripword",
        ]
        SpaceSuggestController.embedderOverride = embedder  // not the history index's: its own embedding is not what is counted
        TabNoticeView.answerDelay = 1.0  // Slow enough that "pressed too early" is not a race with the test.
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"] + arguments)
        AereAppController.shared.externalURLRouter = { _ in .tab }
        // The app controller made the suggestion controller itself (`SystemServices.workspaceDidOpen`); a stray second
        // call for the same workspace changes nothing.
        let made = try XCTUnwrap(SystemServices.spaceSuggestController(for: try workspace), "made by the app's own hook")
        SystemServices.workspaceDidOpen(AereAppController.shared, arguments: arguments)
        XCTAssertTrue(SystemServices.spaceSuggestController(for: try workspace) === made)
        let ws = try workspace
        if seed {
            let home = ws.spaces[0]
            try ws.updateSpace(home.id, name: "Cooking", theme: home.theme, profileID: home.profileID)
            cooking = home
            programming = try ws.createSpace(name: "Programming", theme: .paper)
            travel = try ws.createSpace(name: "Travel", theme: .paper)
            seedTabs(in: cooking, ["Weeknight curry recipe", "Fresh pasta dinner", "Noodle soup supper"])
            seedTabs(in: programming, ["Swift concurrency bug", "GitHub issue triage", "Compiler bug in swift"])
            seedTabs(in: travel, ["Cheap flights to Rome", "Kyoto hotel booking", "Airline ticket deals"])
        } else {
            cooking = ws.space(named: "Cooking")
            programming = ws.space(named: "Programming")
            travel = ws.space(named: "Travel")
        }
        try browser.switchToSpace(cooking.id)
        if ai { enableAI(true, features: [:]) }
        AereSettings.shared.setSuggestsSpaces(feature)
        return window
    }

    func seedTabs(in space: Space, _ titles: [String]) {
        for (index, title) in titles.enumerated() {
            let item = (try? workspace)!.openTab(url: fixtureURL("/page-a?title=seed\(index)"), in: space, load: false)
            item.title = title
        }
    }

    func page(_ title: String, id: String) -> URL {
        let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        return fixtureURL("/page-a?title=\(encoded)&id=\(id)")
    }

    /// Another app hands the browser a link (it opens as a Today tab in the front window's Space and is selected).
    @discardableResult
    func receiveLink(_ title: String, id: String) throws -> UUID {
        let before = try browser.selectedItemID
        AereAppController.shared.handleExternalURLs([page(title, id: id)])
        let opened = try XCTUnwrap(browser.selectedItemID)
        XCTAssertNotEqual(opened, before)
        return opened
    }

    func loaded(_ id: UUID, timeout: TimeInterval = 10) async throws {
        let tab = try XCTUnwrap(workspace.items[id]?.tab)
        let done = await waitUntil(timeout: timeout) { !tab.state.isLoading && !tab.state.title.isEmpty }
        XCTAssertTrue(done, "page loaded")
    }

    func bannerViews(in window: NSWindow) -> [NSView] { driver.findViews(identifier: "aere.spaceSuggestBanner", in: window) }

    func waitForBanner(in window: NSWindow, timeout: TimeInterval = 8) async -> TabNoticeView? {
        _ = await waitUntil(timeout: timeout) { !self.bannerViews(in: window).isEmpty }
        return bannerViews(in: window).first as? TabNoticeView
    }

    func expectBanner(in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws -> TabNoticeView {
        let banner = await waitForBanner(in: window)
        return try XCTUnwrap(banner, "a Move to <Space>? banner appears", file: file, line: line)
    }

    func expectOutcome(_ controller: SpaceSuggestController, after count: Int, _ expected: String,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let outcome = await waitForOutcome(controller, after: count)
        XCTAssertEqual(outcome, expected, "evaluation outcome", file: file, line: line)
    }

    /// Waits for one more evaluation outcome (the evaluation of the tab that just loaded) and returns it.
    @discardableResult
    func waitForOutcome(_ controller: SpaceSuggestController, after count: Int, timeout: TimeInterval = 8) async -> String? {
        _ = await waitUntil(timeout: timeout) { controller.outcomes.count > count }
        return controller.outcomes.count > count ? controller.outcomes[count] : nil
    }

    /// Presses a banner button the way a click would, after its answer guard has passed.
    func pressBanner(_ identifier: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(for: .seconds(TabNoticeView.answerDelay + 0.1))
        let control = try XCTUnwrap(driver.findView(identifier: identifier, in: window) as? ScribbleNSButton, file: file, line: line)
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        let hit = root.hitTest(root.superview?.convert(windowCenter(of: control), from: nil) ?? windowCenter(of: control))
        XCTAssertTrue(hit === control || hit?.isDescendant(of: control) == true, "A click lands on \(identifier)", file: file, line: line)
        control.performClick(nil)
    }

    func space(of id: UUID) throws -> UUID? { try workspace.items[id]?.spaceID }

    // MARK: - The user story

    /// Link arrives in Cooking → banner → an early press does nothing → Move keeps the live web view → toast → Undo.
    func testStoryMoveKeepsTheLivePageThenUndo() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let tabID = try receiveLink("Fixing a Swift compiler bug", id: "swiftbug")
        let tab = try XCTUnwrap(workspace.items[tabID]?.tab)
        XCTAssertEqual(try space(of: tabID), cooking.id, "it landed in the current Space")
        try await loaded(tabID)
        let token = try await loadToken(of: tab)
        XCTAssertNotNil(token)
        let requests = fixtureServer.requestCount(matchingPath: "/page-a")  // (the seeded tab on screen loaded one too)

        try await scenario("the banner names the better Space and offers three answers") {
            let banner = try await expectBanner(in: window)
            XCTAssertEqual(banner.accessibilityValue() as? String, "Programming")
            XCTAssertEqual(banner.accessibilityLabel(), "Move to Programming?")
            for id in ["aere.spaceSuggestMove", "aere.spaceSuggestNotNow", "aere.spaceSuggestNever"] {
                XCTAssertNotNil(driver.findView(identifier: id, in: window), id)
            }
            XCTAssertEqual(bannerViews(in: window).count, 1)
            XCTAssertEqual(try space(of: tabID), cooking.id, "nothing moves without a click")
        }

        try await scenario("a press in the first moments is ignored (a page can't aim a click at it)") {
            let banner = try XCTUnwrap(bannerViews(in: window).first as? TabNoticeView)
            let move = try XCTUnwrap(driver.findView(identifier: "aere.spaceSuggestMove", in: window) as? ScribbleNSButton)
            move.performClick(nil)
            XCTAssertEqual(banner.ignoredEarlyPresses, 1)
            XCTAssertEqual(try space(of: tabID), cooking.id)
            XCTAssertEqual(suggest.movedCount, 0)
        }

        try await scenario("Move: the tab changes Space and keeps its live web view (no reload, no second request)") {
            try await pressBanner("aere.spaceSuggestMove", in: window)
            XCTAssertEqual(try space(of: tabID), programming.id)
            XCTAssertEqual(try workspace.todayItems(in: programming).first?.id, tabID, "first in Programming's Today list")
            XCTAssertTrue(try workspace.items[tabID]?.tab === tab, "the same tab handle")
            let after = try await loadToken(of: tab)
            XCTAssertEqual(after, token, "no reload")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requests, "no second request for the page")
            XCTAssertTrue(bannerViews(in: window).isEmpty, "the banner is gone")
            XCTAssertEqual(try browser.currentSpaceID, cooking.id, "Sam stays where she is")
            XCTAssertNotNil(driver.findView(identifier: "aere.spaceSuggestMoved", in: window), "a toast says where it went")
            let memory = await suggest.memory(for: cooking.profileID)
            XCTAssertEqual(memory.learned(host: "127.0.0.1", spaceID: programming.id), 1, "the answer is learned")
        }

        try await scenario("Undo puts the tab back and takes the lesson back") {
            let undo = try XCTUnwrap(driver.findView(identifier: "aere.spaceSuggestUndo", in: window) as? ScribbleNSButton)
            undo.performClick(nil)
            XCTAssertEqual(try space(of: tabID), cooking.id)
            XCTAssertEqual(try browser.selectedItemID, tabID, "the tab is selected again")
            XCTAssertTrue(try workspace.items[tabID]?.tab === tab)
            let profile = cooking.profileID, target = programming.id
            let forgotten = await waitUntilAsync { await suggest.memory(for: profile).learned(host: "127.0.0.1", spaceID: target) == 0 }
            XCTAssertTrue(forgotten, "the lesson is taken back")
            XCTAssertNil(driver.findView(identifier: "aere.spaceSuggestMoved", in: window))
        }
    }

    /// Not Now hides it and the same site isn't offered the same Space again this session; Never is for good.
    func testNotNowThenNeverSurvivesRelaunch() async throws {
        let storageID = UUID()
        var window = try startSuggest(storageID: storageID)
        var suggest = try controller()
        let profile = cooking.profileID

        try await scenario("Not Now: the banner goes, the tab stays, the same site isn't offered Cooking → Programming again") {
            let first = try receiveLink("Swift concurrency bug deep dive", id: "nn1")
            _ = try await expectBanner(in: window)
            try await pressBanner("aere.spaceSuggestNotNow", in: window)
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            XCTAssertEqual(try space(of: first), cooking.id)
            XCTAssertEqual(suggest.notNowCount, 1)
            let count = suggest.outcomes.count
            try receiveLink("GitHub issue about a swift bug", id: "nn2")
            try await expectOutcome(suggest, after: count, "notNow")
            XCTAssertTrue(bannerViews(in: window).isEmpty)
        }

        try await scenario("Never for This Site: remembered for the profile, and after a relaunch") {
            // Another Space's page on a different host (loopback name) so Not Now's host doesn't hide it.
            let url = URL(string: fixtureServer.secondaryBaseURL.absoluteString + "/page-a?title=Travel%20flights%20to%20Rome&id=nv1")!
            AereAppController.shared.handleExternalURLs([url])
            _ = try await expectBanner(in: window)
            XCTAssertEqual((bannerViews(in: window).first as? TabNoticeView)?.accessibilityValue() as? String, "Travel")
            try await pressBanner("aere.spaceSuggestNever", in: window)
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            XCTAssertEqual(suggest.neverCount, 1)
            let secondaryHost = SpaceSuggestText.normalizedHost(url) ?? ""
            let flagged = await suggest.isNever(secondaryHost, profileID: profile)
            XCTAssertTrue(flagged)
            let count = suggest.outcomes.count
            AereAppController.shared.handleExternalURLs([URL(string: url.absoluteString + "2")!])
            try await expectOutcome(suggest, after: count, "never")
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            // The store write is queued; reading it back is ordered behind it.
            let store = try XCTUnwrap(AereAppController.shared.store)
            let stored = await store.spaceSuggestMemoryJSON(profileID: profile)
            XCTAssertTrue(stored?.contains(secondaryHost) == true, "saved in the store's meta table")
            XCTAssertLessThan(stored?.utf8.count ?? 0, 4000)

            window = try startSuggest(storageID: storageID, seed: false)
            suggest = try controller()
            let reopened = suggest.outcomes.count
            AereAppController.shared.handleExternalURLs([URL(string: url.absoluteString + "3")!])
            try await expectOutcome(suggest, after: reopened, "never")
            XCTAssertTrue(bannerViews(in: window).isEmpty)
        }
    }

    /// A small margin, an unrelated page, a page that belongs here, a nearly empty current Space: no banner.
    func testNoiseGetsNoBanner() async throws {
        let window = try startSuggest()
        let suggest = try controller()

        for (title, id, why) in [
            ("Swift dinner", "amb", "equally about two Spaces: the win is too small"),
            ("Quarterly gardening notes", "garden", "no Space has anything like it"),
            ("Easy dinner recipe ideas", "mine", "it belongs where it is"),
            ("Swift pasta dinner recipe", "mix", "the current Space is clearly the better match"),
        ] {
            try await scenario("\(title): \(why)") {
                let count = suggest.outcomes.count
                let tabID = try receiveLink(title, id: id)
                try await expectOutcome(suggest, after: count, "stays")
                XCTAssertTrue(bannerViews(in: window).isEmpty)
                XCTAssertEqual(try space(of: tabID), cooking.id)
            }
        }
        XCTAssertEqual(suggest.bannersShown, 0)

        try await scenario("a new Space with fewer than two tabs doesn't count as a target") {
            let ws = try workspace
            let empty = try ws.createSpace(name: "Empty", theme: .paper)
            seedTabs(in: empty, ["Fixing a swift compiler bug"])  // one tab: no centroid
            let count = suggest.outcomes.count
            try receiveLink("Compiler bug swift again", id: "tiny")
            // Programming still wins (two or more tabs); the Space with one tab never does.
            _ = await waitForOutcome(suggest, after: count)
            XCTAssertFalse(suggest.suggestions.values.contains { $0.targetSpaceID == empty.id })
        }
    }

    /// Off in every way it can be off: feature, AI master switch, private window, battery; and live switching.
    func testOffMeansOff() async throws {
        let window = try startSuggest(feature: false)
        let suggest = try controller()

        try await scenario("the feature off (AI on): the page isn't even scored") {
            let tabID = try receiveLink("Fixing a Swift compiler bug", id: "off1")
            try await loaded(tabID)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(suggest.evaluationCount, 0)
            XCTAssertTrue(suggest.outcomes.isEmpty)
            XCTAssertEqual(embedder.embedCount, 0, "no text reached the embedder")
            XCTAssertTrue(bannerViews(in: window).isEmpty)
        }

        try await scenario("switched on live: tabs already open are not new, the next one is") {
            AereSettings.shared.setSuggestsSpaces(true)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertTrue(bannerViews(in: window).isEmpty, "the page open before is not offered")
            try receiveLink("Swift compiler bug number two", id: "off2")
            _ = try await expectBanner(in: window)
        }

        try await scenario("the AI master switch off: the banner and the work go") {
            AereSettings.shared.setAIEnabled(false)
            _ = await waitUntil { self.bannerViews(in: window).isEmpty }
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            let count = suggest.outcomes.count
            let before = embedder.embedCount
            let tabID = try receiveLink("Swift compiler bug number three", id: "off3")
            try await loaded(tabID)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(suggest.outcomes.count, count)
            XCTAssertEqual(embedder.embedCount, before)
        }

        try await scenario("a private window never gets one, its pages are never embedded") {
            AereSettings.shared.setAIEnabled(true)
            let incognito = AereAppController.shared.openIncognitoWindow()
            let incognitoWindow = try XCTUnwrap(incognito.window)
            let before = embedder.embedCount
            let count = suggest.outcomes.count
            let tab = incognito.openTab(url: page("Fixing a Swift compiler bug", id: "priv"))
            _ = await waitUntil { !tab.state.isLoading && !tab.state.title.isEmpty }
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertTrue(driver.findViews(identifier: "aere.spaceSuggestBanner", in: incognitoWindow).isEmpty)
            XCTAssertNil(SystemServices.spaceSuggestController(for: incognito.workspace))
            XCTAssertEqual(embedder.embedCount, before)
            XCTAssertEqual(suggest.outcomes.count, count)
            incognito.window?.close()
        }
    }

    /// Automatic work waits for power: battery under 50 % holds it back, plugging in lets it run.
    func testBatteryHoldsItBack() async throws {
        let window = try startSuggest(arguments: ["--ai-on-battery", "--ai-battery-percent=20"])
        let suggest = try controller()
        let count = suggest.outcomes.count
        try receiveLink("Fixing a Swift compiler bug", id: "bat1")
        try await expectOutcome(suggest, after: count, "held")
        XCTAssertTrue(bannerViews(in: window).isEmpty)
        XCTAssertEqual(embedder.embedCount, 0)

        let power = try XCTUnwrap(AereAppController.shared.aiService.power as? SimulatedAIPowerSource)
        power.snapshot.onACPower = true
        try receiveLink("Swift compiler bug on power", id: "bat2")
        _ = try await expectBanner(in: window)
    }

    /// Another profile's Spaces are never a target or a yardstick.
    func testOtherProfilesAreNotInvolved() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let ws = try workspace
        let other = try ws.createProfileWithSpace(name: "Work")
        seedTabs(in: other.space, ["Swift compiler bug", "GitHub issue swift", "Swift concurrency bug"])
        // Cooking and Travel remain this profile's Spaces; Programming (same profile) is deleted so only Work has code tabs.
        try ws.deleteSpace(programming.id)
        try browser.switchToSpace(cooking.id)

        let count = suggest.outcomes.count
        try receiveLink("Fixing a Swift compiler bug", id: "prof1")
        try await expectOutcome(suggest, after: count, "stays")
        XCTAssertTrue(bannerViews(in: window).isEmpty)
        XCTAssertFalse(suggest.lastScores.contains { $0.spaceID == other.space.id }, "the other profile's Space wasn't scored")
    }

    /// The banner follows the tab: leaving the tab, switching Space, navigating away or closing it ends the offer for good.
    func testBannerFollowsTheTab() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let home = try XCTUnwrap(browser.selectedItemID ?? workspace.todayItems(in: cooking).first?.id)

        try await scenario("selecting another tab removes it and it doesn't come back") {
            let tabID = try receiveLink("Swift bug one", id: "life1")
            _ = try await expectBanner(in: window)
            try browser.selectTab(id: home)
            _ = await waitUntil { self.bannerViews(in: window).isEmpty }
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            try browser.selectTab(id: tabID)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(bannerViews(in: window).isEmpty, "it never comes back for that tab")
            XCTAssertNil(suggest.suggestions[tabID])
        }

        try await scenario("switching Space removes it") {
            let tabID = try receiveLink("Swift bug two", id: "life2")
            _ = try await expectBanner(in: window)
            try browser.switchToSpace(travel.id)
            _ = await waitUntil { self.bannerViews(in: window).isEmpty }
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            try browser.switchToSpace(cooking.id)
            try browser.selectTab(id: tabID)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(bannerViews(in: window).isEmpty)
        }

        try await scenario("navigating to another site removes it") {
            let tabID = try receiveLink("Swift bug three", id: "life3")
            _ = try await expectBanner(in: window)
            let tab = try XCTUnwrap(workspace.items[tabID]?.tab)
            let other = fixtureServer.secondaryBaseURL.absoluteString + "/page-a?title=Elsewhere"
            _ = try await evaluateJavaScript("location.href = '\(other)'; 0", in: webView(of: tab))
            _ = await waitUntil { self.bannerViews(in: window).isEmpty }
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            XCTAssertNil(suggest.suggestions[tabID])
        }

        try await scenario("closing the tab removes it") {
            let tabID = try receiveLink("Swift bug four", id: "life4")
            _ = try await expectBanner(in: window)
            try browser.closeTab(id: tabID)
            _ = await waitUntil { self.bannerViews(in: window).isEmpty }
            XCTAssertTrue(bannerViews(in: window).isEmpty)
            XCTAssertNil(suggest.suggestions[tabID])
        }

        try await scenario("a second link replaces the first: one banner at a time, for the tab on screen") {
            try receiveLink("Swift bug five", id: "life5")
            _ = try await expectBanner(in: window)
            try receiveLink("Hotel booking flights Rome", id: "life6")
            _ = await waitUntil {
                (self.bannerViews(in: window).first as? TabNoticeView)?.accessibilityValue() as? String == "Travel"
            }
            XCTAssertEqual(bannerViews(in: window).count, 1)
            XCTAssertEqual((bannerViews(in: window).first as? TabNoticeView)?.accessibilityValue() as? String, "Travel")
        }
    }

    /// A tab opened in the background is offered only once it is the one on screen; an Easel on screen hides it.
    func testBackgroundTabWaitsToBeSeen() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let current = try XCTUnwrap(browser.selectedItemID)
        let count = suggest.outcomes.count
        let tab = try browser.openTab(url: page("Fixing a Swift compiler bug", id: "bg1"), inBackground: true)
        try await expectOutcome(suggest, after: count, "suggested")
        XCTAssertTrue(bannerViews(in: window).isEmpty, "not shown while another tab is on screen")
        XCTAssertEqual(try browser.selectedItemID, current)

        let easel = try workspace.newEasel(in: cooking)
        try browser.selectTab(id: easel.id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(bannerViews(in: window).isEmpty, "not over a Sketchbook")

        try browser.selectTab(id: tab.id)
        _ = try await expectBanner(in: window)
    }

    /// Two windows on one workspace: only the one showing the tab gets the banner. A target Space deleted while the banner is up
    /// can't be moved to.
    func testTwoWindowsAndAVanishedTarget() async throws {
        let window = try startSuggest()
        let suggest = try controller()
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        try second.switchToSpace(travel.id)
        let first = try browser  // the first window
        XCTAssertTrue(first !== second)

        let tab = try first.openTab(url: page("Fixing a Swift compiler bug", id: "two1"))
        _ = try await expectBanner(in: window)
        XCTAssertTrue(driver.findViews(identifier: "aere.spaceSuggestBanner", in: secondWindow).isEmpty, "the other window shows another Space")
        XCTAssertEqual(bannerViews(in: window).count, 1)

        try await scenario("the target Space is deleted while the banner is up: the offer goes (#1244)") {
            let ws = try workspace
            try ws.deleteSpace(programming.id)
            let gone = await waitUntil { self.bannerViews(in: window).isEmpty }
            XCTAssertTrue(gone, "no Move button for a Space that is gone")
            XCTAssertEqual(try space(of: tab.id), cooking.id, "the tab stays")
            XCTAssertEqual(suggest.movedCount, 0)
        }
        second.window?.close()
    }

    // MARK: - Pure rules and the stored memory

    func testScoringRules() {
        let a = UUID(), b = UUID(), c = UUID()
        let t = SpaceSuggestThresholds.forEmbedder(minimumScore: 0.2)
        func score(_ id: UUID, _ cosine: Float?, _ learned: Int = 0) -> SpaceSuggestScore {
            SpaceSuggestScore(spaceID: id, cosine: cosine, learned: learned)
        }
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.1), score(b, 0.8)], t), b, "a clear win")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.7), score(b, 0.75)], t), "a small win is noise")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.0), score(b, 0.15)], t), "below the bar")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.9), score(b, 0.1)], t), "the current Space is best")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.1), score(b, 0.5), score(c, 0.7)], t), c, "best of several")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, nil), score(b, 0.25)], t),
                     "a current Space that can't be judged is held to the bar plus the margin")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, nil), score(b, 0.5)], t), b)
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.0), score(b, nil, 2)], t), b,
                       "a host moved there twice is evidence on its own, even without an embedding")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.5), score(b, nil, 2)], t),
                     "but not against a Space that matches well")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.0), score(b, nil, 1)], t),
                     "one move alone is not enough")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.05), score(b, 0.3, 3)], t), b, "what was learned adds up")
        let real = SpaceSuggestThresholds.forEmbedder(minimumScore: 0.8)
        XCTAssertEqual(real.minimumScore, 0.91, "the real embedder's own 0.8 is too low a bar for 'belongs there'")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.90), score(b, 0.93)], real), "a lead of 0.03 is noise")
        XCTAssertNil(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.80), score(b, 0.88)], real), "below the bar")
        XCTAssertEqual(SpaceSuggestScoring.choose(current: a, scores: [score(a, 0.88), score(b, 0.94)], real), b)
    }

    func testMemoryIsBoundedAndSafe() {
        var memory = SpaceSuggestMemory()
        let space = UUID()
        for index in 0..<650 { memory.recordMove(host: "host\(index).example", to: space) }
        memory.recordNever("never.example")
        XCTAssertLessThanOrEqual(memory.recent.count, SpaceSuggestMemory.maxHosts)
        XCTAssertEqual(memory.learned(host: "host0.example", spaceID: space), 0, "the oldest hosts are forgotten")
        XCTAssertEqual(memory.learned(host: "host649.example", spaceID: space), 1)
        XCTAssertTrue(memory.isNever("never.example"))
        for _ in 0..<200 { memory.recordMove(host: "busy.example", to: space) }
        XCTAssertEqual(memory.learned(host: "busy.example", spaceID: space), SpaceSuggestMemory.maxCount)
        let round = SpaceSuggestMemory.decode(memory.json)
        XCTAssertEqual(round, memory)
        XCTAssertLessThan(memory.json?.utf8.count ?? .max, SpaceSuggestMemory.maxStoredBytes, "fits the stored-size guard")

        var small = SpaceSuggestMemory()
        let other = UUID()
        small.recordMove(host: "a.example", to: space)
        small.recordMove(host: "a.example", to: other)
        small.drop(spacesNotIn: [space])
        XCTAssertEqual(small.learned(host: "a.example", spaceID: other), 0, "a deleted Space is forgotten")
        small.undoMove(host: "a.example", from: space)
        XCTAssertNil(small.moves["a.example"])

        XCTAssertEqual(SpaceSuggestMemory.decode("not json"), SpaceSuggestMemory())
        XCTAssertEqual(SpaceSuggestMemory.decode(String(repeating: "x", count: 300_000)), SpaceSuggestMemory())
        let hostile = #"{"moves":{"x":{"\#(space.uuidString)":-5,"b":999999}},"never":["y"],"recent":["x"]}"#
        let decoded = SpaceSuggestMemory.decode(hostile)
        XCTAssertEqual(decoded.learned(host: "x", spaceID: space), 0)
        XCTAssertFalse(decoded.isNever("y"), "a host not in the recent list is ignored")
    }

    func testTextNeverCarriesMoreThanTitleAndHostWords() {
        let url = URL(string: "https://www.Example.com/secret/path?token=abc#frag")!
        let host = SpaceSuggestText.normalizedHost(url)
        XCTAssertEqual(host, "example.com")
        XCTAssertEqual(SpaceSuggestText.text(title: "Swift bug", host: host ?? ""), "Swift bug — example")
        XCTAssertEqual(SpaceSuggestText.text(title: "Swift bug", host: "127.0.0.1"), "Swift bug", "an address says nothing")
        XCTAssertNil(SpaceSuggestText.text(title: "", host: "localhost"))
        XCTAssertNil(SpaceSuggestText.normalizedHost(URL(string: "file:///tmp/a")!))
        XCTAssertEqual(SpaceSuggestText.text(title: String(repeating: "a", count: 1000), host: "x.org")?.count, SpaceSuggestText.maxTitleCharacters)
    }

    /// What was learned about a profile goes with the profile: a leftover memory is pruned at the next open.
    func testDeletedProfilesMemoryIsPruned() async throws {
        let storageID = UUID()
        _ = try startSuggest(storageID: storageID)
        let store = try XCTUnwrap(AereAppController.shared.store)
        let ghost = UUID()
        store.saveSpaceSuggestMemoryJSON(#"{"moves":{"a.example":{"x":1}},"never":[],"recent":["a.example"]}"#, profileID: ghost)
        let real = try cooking.profileID
        store.saveSpaceSuggestMemoryJSON(#"{"moves":{},"never":["b.example"],"recent":["b.example"]}"#, profileID: real)
        _ = await store.spaceSuggestMemoryJSON(profileID: ghost)  // ordered behind the writes
        _ = try startSuggest(storageID: storageID, seed: false)
        let store2 = try XCTUnwrap(AereAppController.shared.store)
        let ghostJSON = await store2.spaceSuggestMemoryJSON(profileID: ghost)
        let realJSON = await store2.spaceSuggestMemoryJSON(profileID: real)
        XCTAssertNil(ghostJSON, "the memory of a profile that doesn't exist is deleted")
        XCTAssertNotNil(realJSON, "a live profile keeps its memory")
    }
}
