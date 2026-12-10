@testable import Aere_Browser
import AppKit
import CryptoKit
import Foundation
import SQLite3
import WebKit
import XCTest

/// Air Traffic Control (M6, M15b): rules route links first match wins, invalid regex, deleted target, optional routing of links clicked inside Aere, odd links ignored, 10,000 rules and backtracking regexes.
@MainActor
final class AirTrafficControlE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// Rules route links (first match wins, persisted), invalid regex banner, deleted target Space falls back.
    ///
    /// Merged from: AirTrafficControlSmokeE2ETests.testRulesRouteLinksFirstMatchWinsAndPersist, AirTrafficControlSmokeE2ETests.testInvalidRegexShowsBannerAndAddsNothing, AirTrafficControlSmokeE2ETests.testDeletedTargetSpaceFallsBackSafely.
    func testRulesRouteInvalidRegexAndDeletedTargetSpace() async throws {
        try await scenario("AirTrafficControlSmokeE2ETests.testRulesRouteLinksFirstMatchWinsAndPersist") {
            try await self.atc_RulesRouteLinksFirstMatchWinsAndPersist()
        }
        try scenario("AirTrafficControlSmokeE2ETests.testInvalidRegexShowsBannerAndAddsNothing") {
            try self.resetScenarioState()
            try self.atc_InvalidRegexShowsBannerAndAddsNothing()
        }
        try scenario("AirTrafficControlSmokeE2ETests.testDeletedTargetSpaceFallsBackSafely") {
            try self.resetScenarioState()
            try self.atc_DeletedTargetSpaceFallsBackSafely()
        }
    }

    /// Routing of links clicked inside Aere: only when switched on; non-web links, script popups, lookalikes, home rules, deleted Spaces.
    ///
    /// Merged from: ATCInAppLinksSmokeE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOn, AdversarialM15bE2ETests.testInAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces, M15FollowUpsE2ETests.testInAppRoutingLeavesRelOpenerLinksWithTheirOpener.
    /// Guards lessons: #344, #360, #363 (a link whose new page keeps `window.opener` is never routed).
    func testInAppLinksFollowRulesOnlyWhenSwitchedOnAndIgnoreOddLinks() async throws {
        try await scenario("ATCInAppLinksSmokeE2ETests.testInAppLinksFollowRulesOnlyWhenSwitchedOn") {
            try await self.app_InAppLinksFollowRulesOnlyWhenSwitchedOn()
        }
        try await scenario("AdversarialM15bE2ETests.testInAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces (#360)") {
            try self.resetScenarioState()
            try self.makeM15bScratchFolder()
            defer { try? self.removeM15bScratchAndRestoreKnobs() }
            try await self.m15b_InAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces()
        }
        try await scenario("M15FollowUpsE2ETests.testInAppRoutingLeavesRelOpenerLinksWithTheirOpener (#363)") {
            try await self.followUps_InAppRoutingLeavesRelOpenerLinksWithTheirOpener()
        }
    }

    /// 10,000 rules route quickly and the card stays responsive; backtracking regexes refused, long URLs bounded.
    ///
    /// Merged from: AdversarialLimitsE2ETests.testTenThousandRulesRouteQuicklyAndTheCardStaysResponsive, AdversarialLimitsE2ETests.testBacktrackingRegexesAreRefusedAndLongURLsAreBounded.
    func testTenThousandRulesAndBacktrackingRegexes() async throws {
        try await scenario("AdversarialLimitsE2ETests.testTenThousandRulesRouteQuicklyAndTheCardStaysResponsive") {
            try self.makeLimitsScratchFolder()
            defer { try? self.removeLimitsScratchFolder() }
            try await self.lim_TenThousandRulesRouteQuicklyAndTheCardStaysResponsive()
        }
        try scenario("AdversarialLimitsE2ETests.testBacktrackingRegexesAreRefusedAndLongURLsAreBounded") {
            try self.resetScenarioState()
            try self.makeLimitsScratchFolder()
            defer { try? self.removeLimitsScratchFolder() }
            try self.lim_BacktrackingRegexesAreRefusedAndLongURLsAreBounded()
        }
    }

    /// Runs every old class's teardown once more: a failed assertion aborts the test before the scenario's `defer`.
    override func tearDownWithError() throws {
        try? removeM15bScratchAndRestoreKnobs()
        try? removeLimitsScratchFolder()
        try super.tearDownWithError()
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    private func makeM15bScratchFolder() throws {
        scratch = try makeScratchDirectory("m15b-qa")
    }

    private func removeM15bScratchAndRestoreKnobs() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        ExtensionSiteAccessCard.answerDelay = 0.5
        ExtensionManager.siteAccessCooldown = 30
        ExtensionManager.allowOnceDuration = 60
        ExtensionStoreDownload.maxBytes = 64 * 1_048_576
        ExtensionStoreDownload.requestTimeout = 30
    }

    private func makeLimitsScratchFolder() throws {
        scratch = try makeScratchDirectory("limits")
    }

    private func removeLimitsScratchFolder() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - From AirTrafficControlSmokeE2ETests

    // M6 / F4.1 Air Traffic Control: ordered rules send links from other apps to a Space (and its profile) or
    // Little Arc; the first enabled match wins, unmatched links go to the fallback, a deleted target Space
    // falls back safely, and a bad regex is refused with a banner.

    private var app: AereAppController { AereAppController.shared }

    /// Opens the editor through the Command Bar and returns the browser window.
    private func openEditor(_ browser: BrowserWindowController) throws -> NSWindow {
        let window = try mainWindow(of: browser)
        try runCommand("air traffic", in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.atcRulesCard", in: window), "The ATC card opens from the Command Bar")
        return window
    }

    private func addRule(_ pattern: String, kind: ATCMatchKind, target: String, in window: NSWindow) throws {
        try choose("aere.atcKind.\(kind.rawValue)", inPicker: "aere.atcMatchKindPicker", in: window)
        try choose("aere.atcTarget.\(target)", inPicker: "aere.atcTargetPicker", in: window)
        driver.typeText(pattern, into: try textField("aere.atcPatternInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.atcAddButton", in: window))
    }

    private func closeLittleArcs() {
        for controller in app.littleArcControllers { controller.window?.close() }
    }

    private func atc_RulesRouteLinksFirstMatchWinsAndPersist() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let workProfile = try workspace.createProfile(name: "Work")
        let work = try workspace.createSpace(name: "Work", theme: .blue, profileID: workProfile.id)
        let window = try openEditor(browser)

        // Rule 0: host localhost → Work. Rule 1: prefix 127.0.0.1:<port>/docs → Little Arc.
        // Rule 2: regex ticket-\d+ → Home.
        try addRule("localhost", kind: .host, target: "Work", in: window)
        let port = try XCTUnwrap(fixtureURL("/").port)
        try addRule("http://127.0.0.1:\(port)/docs", kind: .prefix, target: "littleArc", in: window)
        try addRule("ticket-\\d+$", kind: .regex, target: "Home", in: window)
        XCTAssertNil(bannerMessage("aere.atcErrorBanner", in: window))
        for index in 0..<3 { XCTAssertNotNil(driver.findView(identifier: "aere.atcRuleRow.\(index)", in: window)) }
        XCTAssertEqual(workspace.airTraffic.rules.map(\.pattern), ["localhost", "127.0.0.1:\(port)/docs", "ticket-\\d+$"])
        saveSnapshot(window: window, "m6-atc-rules")
        browser.dismissOverlay()

        // localhost link → a Today tab in Work, on Work's profile, and the window switches there.
        driver.openExternalURL(fixtureURL("/atc/work", secondary: true))
        XCTAssertTrue(app.littleArcControllers.isEmpty, "A matched Space rule doesn't open Little Arc")
        XCTAssertEqual(browser.currentSpaceID, work.id)
        let workTab = try XCTUnwrap(browser.selectedTab)
        let workLoaded = await waitForLoad(of: workTab, title: "ATC Work")
        XCTAssertTrue(workLoaded)
        XCTAssertEqual(workTab.profile, workProfile.tabProfile, "The tab uses the target Space's profile")
        XCTAssertEqual(workspace.items[workTab.id]?.spaceID, work.id)

        // Prefix rule → Little Arc.
        driver.openExternalURL(fixtureURL("/docs/guide?from=mail"))
        XCTAssertEqual(app.littleArcControllers.count, 1)
        closeLittleArcs()

        // Regex rule → Home.
        driver.openExternalURL(fixtureURL("/ticket-4291"))
        XCTAssertEqual(browser.currentSpaceID, home.id)
        let ticket = try XCTUnwrap(browser.selectedTab)
        let ticketLoaded = await waitForLoad(of: ticket, title: "Ticket 4291")
        XCTAssertTrue(ticketLoaded)

        // Unmatched → the fallback: Little Arc, then Home once picked.
        driver.openExternalURL(fixtureURL("/atc/unmatched"))
        XCTAssertEqual(app.littleArcControllers.count, 1, "Unmatched links go to Little Arc by default")
        closeLittleArcs()
        _ = try openEditor(browser)
        try choose("aere.atcFallback.Home", inPicker: "aere.atcFallbackPicker", in: window)
        XCTAssertEqual(workspace.airTraffic.fallbackSpaceID, home.id)
        driver.openExternalURL(fixtureURL("/atc/unmatched"))
        XCTAssertTrue(app.littleArcControllers.isEmpty)
        let fallbackTab = try XCTUnwrap(browser.selectedTab)
        let fallbackLoaded = await waitForLoad(of: fallbackTab, title: "ATC Default")
        XCTAssertTrue(fallbackLoaded)
        XCTAssertEqual(workspace.items[fallbackTab.id]?.spaceID, home.id)

        // First match wins: a regex for /atc/ → Home added last loses to the localhost rule …
        _ = try openEditor(browser)
        try addRule("/atc/", kind: .regex, target: "Home", in: window)
        XCTAssertEqual(workspace.airTraffic.route(fixtureURL("/atc/personal", secondary: true)), .space(work.id))
        // … until it is moved to the top (3 presses of ↑) …
        for index in stride(from: 3, through: 1, by: -1) {
            XCTAssertTrue(driver.pressElement(identifier: "aere.atcRuleMoveUp.\(index)", in: window))
        }
        XCTAssertEqual(workspace.airTraffic.rules.first?.pattern, "/atc/")
        browser.dismissOverlay()
        driver.openExternalURL(fixtureURL("/atc/personal", secondary: true))
        XCTAssertEqual(browser.currentSpaceID, home.id, "The rule moved to the top wins")
        let personal = try XCTUnwrap(browser.selectedTab)
        let personalLoaded = await waitForLoad(of: personal, title: "ATC Personal")
        XCTAssertTrue(personalLoaded)

        // … and a disabled rule is skipped.
        _ = try openEditor(browser)
        let topToggle = try toggle("aere.atcRuleToggle.0", in: window)
        XCTAssertTrue(topToggle.isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.atcRuleToggle.0", in: window))
        XCTAssertEqual(workspace.airTraffic.rules.first?.isEnabled, false)
        XCTAssertEqual(try toggle("aere.atcRuleToggle.0", in: window).accessibilityValue() as? String, "off")
        browser.dismissOverlay()
        driver.openExternalURL(fixtureURL("/atc/personal", secondary: true))
        XCTAssertEqual(browser.currentSpaceID, work.id, "Disabled rules don't match")

        // Stored in atc_rules (order, enabled flag) and the fallback in meta; back after a relaunch.
        let store = try XCTUnwrap(app.store)
        let stored = await store.storedATCRules()
        XCTAssertEqual(stored.map(\.pattern), ["/atc/", "localhost", "127.0.0.1:\(port)/docs", "ticket-\\d+$"])
        XCTAssertEqual(stored.map(\.isEnabled), [false, true, true, true])
        XCTAssertEqual(stored.map(\.kind), [.regex, .host, .prefix, .regex])

        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let reloaded = try XCTUnwrap(app.workspace)
        XCTAssertEqual(reloaded.airTraffic.rules.map(\.pattern), ["/atc/", "localhost", "127.0.0.1:\(port)/docs", "ticket-\\d+$"])
        XCTAssertEqual(reloaded.airTraffic.rules.map(\.isEnabled), [false, true, true, true])
        XCTAssertEqual(reloaded.airTraffic.fallbackSpaceID, home.id)
        XCTAssertEqual(reloaded.airTraffic.route(fixtureURL("/atc/work", secondary: true)), .space(work.id))
    }

    private func atc_InvalidRegexShowsBannerAndAddsNothing() throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try openEditor(browser)
        try addRule("([unclosed", kind: .regex, target: "littleArc", in: window)
        let message = try XCTUnwrap(bannerMessage("aere.atcErrorBanner", in: window), "An invalid regex shows the banner")
        XCTAssertTrue(message.contains("regular expression"), message)
        XCTAssertTrue(try workspace.airTraffic.rules.isEmpty == true, "Nothing is added")
        XCTAssertNil(driver.findView(identifier: "aere.atcRuleRow.0", in: window))
        XCTAssertEqual(try textField("aere.atcPatternInput", in: window).stringValue, "([unclosed", "The pattern stays for fixing")
        saveSnapshot(window: window, "m6-atc-invalid-regex")

        // Fixing it clears the banner.
        driver.typeText("(closed)", into: try textField("aere.atcPatternInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.atcAddButton", in: window))
        XCTAssertNil(bannerMessage("aere.atcErrorBanner", in: window))
        XCTAssertEqual(try workspace.airTraffic.rules.map(\.pattern), ["(closed)"])

        // An empty pattern is refused too.
        XCTAssertTrue(driver.pressElement(identifier: "aere.atcAddButton", in: window))
        XCTAssertNotNil(bannerMessage("aere.atcErrorBanner", in: window))
        XCTAssertEqual(try workspace.airTraffic.rules.count, 1)
    }

    private func atc_DeletedTargetSpaceFallsBackSafely() throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let temp = try workspace.createSpace(name: "Temp", theme: .green)
        let window = try openEditor(browser)
        try addRule("localhost", kind: .host, target: "Temp", in: window)
        try choose("aere.atcFallback.Temp", inPicker: "aere.atcFallbackPicker", in: window)
        browser.dismissOverlay()
        XCTAssertEqual(workspace.airTraffic.route(fixtureURL("/atc/work", secondary: true)), .space(temp.id))

        try workspace.deleteSpace(temp.id)
        XCTAssertNil(workspace.airTraffic.fallbackSpaceID, "A deleted fallback Space reverts to Little Arc")
        XCTAssertEqual(workspace.airTraffic.route(fixtureURL("/atc/work", secondary: true)), .littleArc(spaceID: nil))
        driver.openExternalURL(fixtureURL("/atc/work", secondary: true))
        XCTAssertEqual(app.littleArcControllers.count, 1, "The link still opens — in Little Arc")
        closeLittleArcs()

        // The orphaned rule is shown as such and can be deleted.
        _ = try openEditor(browser)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.atcRuleRow.0", in: window))
        XCTAssertTrue((row.accessibilityLabel() ?? "").contains("Space deleted"), row.accessibilityLabel() ?? "")
        XCTAssertFalse(pickerItems("aere.atcTargetPicker", in: window).contains("aere.atcTarget.Temp"))
        XCTAssertTrue(driver.pressElement(identifier: "aere.atcRuleDelete.0", in: window))
        XCTAssertTrue(workspace.airTraffic.rules.isEmpty)
        XCTAssertNil(driver.findView(identifier: "aere.atcRuleRow.0", in: window))
    }

    // MARK: - From ATCInAppLinksSmokeE2ETests

    // M15b Air Traffic Control for links clicked inside Aere: off by default (a target=_blank link opens next to
    // its page as before); switched on in the ATC card, a new-tab link (target=_blank, ⌘-click) to another site that
    // an enabled rule matches opens in the rule's Space or Little Arc. Same-site links, rules pointing at the link's
    // own Space, plain (same-tab) clicks and incognito windows are never routed; the switch survives a relaunch.

    /// A page on 127.0.0.1 with a cross-site target=_blank link (to localhost), a cross-site plain link and a
    /// same-site target=_blank link.
    private func registerSource() {
        let crossSite = fixtureURL("/atc/work", secondary: true).absoluteString
        let plain = fixtureURL("/atc/personal", secondary: true).absoluteString
        fixtureServer.registerRoute("/atc-inapp/source") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>ATC Source</title>
            <style>a { display: block; font: 24px sans-serif; margin: 20px; }</style></head>
            <body>
              <a id="blank" target="_blank" href="\(crossSite)">Cross-site, new tab</a>
              <a id="plain" href="\(plain)">Cross-site, same tab</a>
              <a id="same" target="_blank" href="/docs/guide">Same site, new tab</a>
            </body></html>
            """)
        }
    }

    private func openSource(in browser: BrowserWindowController) async throws -> BrowserTabHandle {
        let tab = browser.openTab(url: fixtureURL("/atc-inapp/source"))
        let loaded = await waitForLoad(of: tab, title: "ATC Source")
        XCTAssertTrue(loaded)
        return tab
    }

    private func click(_ selector: String, in tab: BrowserTabHandle, modifiers: NSEvent.ModifierFlags = []) async throws {
        let clicked = try await clickElement(selector, in: webView(of: tab), modifiers: modifiers)
        XCTAssertTrue(clicked, "Clicked \(selector)")
    }

    private func todayURLs(in space: Space) throws -> [String] {
        try workspace.todayItems(in: space).compactMap { ($0.tab?.state.url ?? $0.url)?.path() }
    }

    private func app_InAppLinksFollowRulesOnlyWhenSwitchedOn() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        registerSource()
        let browser = try browser
        let window = try mainWindow(of: browser)
        let workspace = try workspace
        let home = browser.currentSpace
        let reading = try workspace.createSpace(name: "Reading", theme: .green, profileID: home.profileID)
        try workspace.airTraffic.addRule(kind: .host, pattern: "localhost", targetSpaceID: reading.id)
        // A rule that would catch the same-site link if same-site links were routed.
        try workspace.airTraffic.addRule(kind: .host, pattern: "127.0.0.1", targetSpaceID: nil)
        XCTAssertFalse(workspace.airTraffic.routesInAppLinks, "Off by default")

        // Off: the target=_blank link opens next to its page, in Home, like before M15b.
        let source = try await openSource(in: browser)
        try await click("#blank", in: source)
        let openedHere = await waitUntil(timeout: 5) { (try? self.todayURLs(in: home).contains("/atc/work")) == true }
        XCTAssertTrue(openedHere, "With the switch off the link opens in the same Space")
        XCTAssertEqual(browser.currentSpaceID, home.id)
        XCTAssertTrue(app.routedInAppLinks.isEmpty)

        // The switch in the ATC card.
        try runCommand("air traffic", in: browser)
        let toggle = try self.toggle("aere.atcInAppLinksToggle", in: window)
        XCTAssertFalse(toggle.isOn)
        saveSnapshot(window: window, "m15b-atc-in-app-toggle")
        XCTAssertTrue(driver.pressElement(identifier: "aere.atcInAppLinksToggle", in: window))
        XCTAssertTrue(workspace.airTraffic.routesInAppLinks)
        browser.dismissOverlay()

        // On: the cross-site target=_blank link goes to Reading (the rule's Space), and the window follows.
        browser.selectTab(id: source.id)
        try await click("#blank", in: source)
        let routed = await waitUntil(timeout: 5) { self.app.routedInAppLinks.count == 1 }
        XCTAssertTrue(routed, "The link went through Air Traffic Control")
        XCTAssertEqual(app.routedInAppLinks.first?.path(), "/atc/work")
        XCTAssertEqual(browser.currentSpaceID, reading.id)
        let workTab = try XCTUnwrap(browser.selectedTab)
        let workLoaded = await waitForLoad(of: workTab, title: "ATC Work")
        XCTAssertTrue(workLoaded)
        XCTAssertEqual(workspace.items[workTab.id]?.spaceID, reading.id)
        XCTAssertTrue(app.littleArcControllers.isEmpty)

        // ⌘-click on a cross-site plain link is a new-tab link too.
        browser.switchToSpace(home.id)
        browser.selectTab(id: source.id)
        try await click("#plain", in: source, modifiers: .command)
        let routedAgain = await waitUntil(timeout: 5) { self.app.routedInAppLinks.count == 2 }
        XCTAssertTrue(routedAgain, "⌘-click is routed")
        XCTAssertEqual(browser.currentSpaceID, reading.id)

        // A plain click stays in the tab (never routed).
        browser.switchToSpace(home.id)
        browser.selectTab(id: source.id)
        try await click("#plain", in: source)
        let navigated = await waitForLoad(of: source, title: "ATC Personal")
        XCTAssertTrue(navigated)
        XCTAssertEqual(app.routedInAppLinks.count, 2)
        XCTAssertEqual(browser.currentSpaceID, home.id)

        // Same site (127.0.0.1 → 127.0.0.1) isn't routed even though the 127.0.0.1 rule matches it.
        let second = try await openSource(in: browser)
        try await click("#same", in: second)
        let sameSite = await waitUntil(timeout: 5) { (try? self.todayURLs(in: home).contains("/docs/guide")) == true }
        XCTAssertTrue(sameSite, "A same-site link opens next to its page")
        XCTAssertEqual(app.routedInAppLinks.count, 2)
        XCTAssertTrue(app.littleArcControllers.isEmpty)

        // A rule pointing at the link's own Space changes nothing: from Reading, a localhost link stays in Reading.
        browser.switchToSpace(reading.id)
        let inReading = try await openSource(in: browser)
        try await click("#blank", in: inReading)
        let stayed = await waitUntil(timeout: 5) {
            (try? self.todayURLs(in: reading).filter { $0 == "/atc/work" }.count) == 2
        }
        XCTAssertTrue(stayed, "Opened next to its page in Reading")
        XCTAssertEqual(app.routedInAppLinks.count, 2)

        // Incognito never routes (it would carry a private link into a persistent Space).
        let incognito = app.openIncognitoWindow()
        let privateSource = incognito.openTab(url: fixtureURL("/atc-inapp/source"))
        let privateLoaded = await waitForLoad(of: privateSource, title: "ATC Source")
        XCTAssertTrue(privateLoaded)
        try await click("#blank", in: privateSource)
        let privateOpened = await waitUntil(timeout: 5) {
            incognito.workspace.todayItems(in: incognito.currentSpace).contains { $0.tab?.state.url?.path() == "/atc/work" }
        }
        XCTAssertTrue(privateOpened, "Incognito opens the link in its own window")
        XCTAssertEqual(app.routedInAppLinks.count, 2)
        incognito.window?.close()

        // Stored: the switch is back on after a relaunch.
        let store = try XCTUnwrap(app.store)
        let saved = await waitUntilAsync { await store.storedMeta(AirTrafficControl.inAppLinksKey) == "1" }
        XCTAssertTrue(saved)
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertTrue(try self.workspace.airTraffic.routesInAppLinks)
    }

    // MARK: - From AdversarialM15bE2ETests

    // (M15b QA) Trying to break M15b: CRX3 headers cut at every byte, oversized and malformed protobuf, proofs that
    // lie, signed archives that try to write outside the extension folder; Chrome Web Store addresses that look right
    // but aren't, and downloads that redirect, stall, lie about their size or loop; extensions that ask for site access
    // many times at once, again right after the user waved the card away, from a private window, or under the pointer;
    // badge and title text in every awkward shape, huge / missing / SVG icons and more extensions than one toolbar row
    // holds; tab-event storms, incognito tabs and closing a second window; in-app ATC with non-web links, script
    // popups (OAuth), lookalike hosts and rules that point home or at a deleted Space; Easels with hostile names and
    // picture paths, huge documents, two windows editing one Easel, and a Space or profile deleted under an open Easel;
    // databases at v13, hand-downgraded to v14, with damaged pictures and documents, and opened twice.
    //
    // Fixture server only (127.0.0.1, localhost and [::1]); keys exist only in memory; the real Chrome Web Store is
    // never contacted.

    private var scratch: URL!

    private func text(_ files: [String: String]) -> [String: Data] { files.mapValues { Data($0.utf8) } }

    // MARK: 6. ATC in-app links

    private func m15b_InAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces() async throws {
        // The rule logic on its own.
        let spaceA = UUID(), spaceB = UUID()
        var live: Set<UUID> = [spaceA, spaceB]
        let atc = AirTrafficControl(rules: [], fallbackSpaceID: spaceA, routesInAppLinks: true, store: nil) { live.contains($0) }
        try atc.addRule(kind: .regex, pattern: ".*", targetSpaceID: spaceB)
        let source = URL(string: "https://example.com/start")
        func route(_ link: String, from: URL? = source, space: UUID? = spaceA) -> ExternalURLRoute? {
            atc.inAppRoute(for: URL(string: link)!, from: from, sourceSpaceID: space)
        }
        for link in ["javascript:alert(1)", "data:text/html,hi", "blob:https://other.test/1234", "about:blank", "mailto:a@b.test",
                     "file:///etc/passwd", "ftp://other.test/", "x-apple.systempreferences:", "http:///nohost"] {
            XCTAssertNil(route(link), link)
        }
        XCTAssertNil(route("https://docs.example.com/"), "Subdomain: same site")
        XCTAssertNil(route("https://EXAMPLE.com./x"), "Case and trailing dot: same site")
        XCTAssertNil(route("http://example.com:8080/"), "Another port: same site")
        XCTAssertEqual(route("https://example.com.evil.net/"), .space(spaceB), "Lookalike: another site")
        XCTAssertEqual(route("https://evil-example.com/"), .space(spaceB))
        XCTAssertEqual(route("https://exampIe.com/"), .space(spaceB))
        XCTAssertEqual(route("http://localhost/", from: URL(string: "http://127.0.0.1/")), .space(spaceB), "IP vs name: different sites")
        XCTAssertEqual(route("http://[::1]/", from: URL(string: "http://127.0.0.1/")), .space(spaceB))
        XCTAssertEqual(route("https://other.test/", from: nil), .space(spaceB), "A page without a URL")
        XCTAssertNil(route("https://other.test/", space: spaceB), "The rule's Space is the link's own: no loop")
        live.remove(spaceB)
        XCTAssertNil(route("https://other.test/"), "A rule whose Space is gone doesn't route (and the fallback is never used)")
        live.insert(spaceB)
        atc.setRoutesInAppLinks(false)
        XCTAssertNil(route("https://other.test/"), "Switched off")

        // In the app: non-web target=_blank links and a script popup (OAuth) are never routed; the popup keeps opener.
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let reading = try workspace.createSpace(name: "Reading", theme: .green, profileID: home.profileID)
        try workspace.airTraffic.addRule(kind: .regex, pattern: ".*", targetSpaceID: reading.id)
        workspace.airTraffic.setRoutesInAppLinks(true)
        let crossSite = fixtureURL("/atc/work", secondary: true).absoluteString
        fixtureServer.registerRoute("/atcq/source") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>ATCQ Source</title>
            <style>a, button { display: block; font: 18px sans-serif; margin: 8px; }</style></head><body>
              <a id="js" target="_blank" href="javascript:void(0)">javascript</a>
              <a id="data" target="_blank" href="data:text/html,<title>D</title>">data</a>
              <a id="about" target="_blank" href="about:blank">about</a>
              <a id="mail" target="_blank" href="mailto:someone@example.invalid">mailto</a>
              <a id="blob" target="_blank" href="#">blob</a>
              <button id="oauth" onclick="window.__popup = window.open('\(crossSite)', 'oauth', 'width=400,height=400')">Sign in</button>
              <script>
                const blob = new Blob(['<title>B</title>'], { type: 'text/html' });
                document.getElementById('blob').href = URL.createObjectURL(blob);
              </script>
            </body></html>
            """)
        }
        let page = try await openTabAndWait(fixtureURL("/atcq/source"))
        let pageTab = page as? WebKitTab
        // (#360) A target=_blank click opens (and selects) its tab when WebKit's createWebViewWith arrives, which can be
        // after this test already selected the page again: wait until no more new tabs come, then until the page is
        // back in the window, before the next click (a click on a web view outside the window is never delivered).
        func reshowPage() async -> Bool {
            var last = -1
            _ = await waitUntil(timeout: 3) {
                defer { last = pageTab?.popupRequestCount ?? 0 }
                return last == (pageTab?.popupRequestCount ?? 0)
            }
            try? await Task.sleep(for: .milliseconds(250))
            browser.selectTab(id: page.id)
            return await waitUntil(timeout: 5) {
                browser.selectedTabID == page.id && (try? self.webView(of: page).window) != nil
            }
        }
        for selector in ["#js", "#data", "#about", "#mail", "#blob"] {
            let clicked = try await clickElement(selector, in: webView(of: page))
            XCTAssertTrue(clicked, selector)
            let shown = await reshowPage()
            XCTAssertTrue(shown, "The page is shown again after \(selector)")
        }
        // Past the popup rate limit's window (4 per 2 s), so only routing decides what happens to the sign-in popup.
        try await Task.sleep(for: .seconds(WebKitTab.popupBurstInterval + 0.1))
        let reshown = await reshowPage()
        XCTAssertTrue(reshown)
        let clickedOAuth = try await clickElement("#oauth", in: webView(of: page))
        XCTAssertTrue(clickedOAuth)
        var popupItem: SidebarItem?
        let popupOpened = await waitUntil(timeout: 5) {
            popupItem = workspace.todayItems(in: home).first { $0.tab?.state.url?.path() == "/atc/work" }
            return popupItem != nil
        }
        XCTAssertTrue(popupOpened, "The script popup opens next to its page, in the same Space (popups asked "
                      + "\(pageTab?.popupRequestCount ?? -1), blocked \(pageTab?.blockedPopupCount ?? -1))")
        XCTAssertTrue(app.routedInAppLinks.isEmpty, "Nothing routed: \(app.routedInAppLinks)")
        XCTAssertEqual(browser.currentSpaceID, home.id)
        if let tab = popupItem?.tab {
            let loaded = await waitForLoad(of: tab, title: "ATC Work")
            XCTAssertTrue(loaded)
            let hasOpener = try await driver.evaluateJavaScript("window.opener !== null", in: webView(of: tab)) as? Bool
            XCTAssertEqual(hasOpener, true, "The sign-in popup can still talk to its opener")
        }
        XCTAssertTrue(app.littleArcControllers.isEmpty)
    }

    // MARK: - From AdversarialLimitsE2ETests

    // M7 Tier 5: size limits. 1 MB Boosts, 10 000 Air Traffic Control rules, catastrophic-backtracking regexes, and
    // extension archives built to hurt: `../` and absolute entry names, symbolic links, zip bombs and entries that
    // lie about their size. Times are measured and printed as `M7-METRIC` lines.

    // MARK: Air Traffic Control

    private func lim_TenThousandRulesRouteQuicklyAndTheCardStaysResponsive() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID)
        let spaceID = try browser.currentSpace.id
        var rules: [ATCRuleRecord] = []
        for i in 0..<10_000 {
            let kind: ATCMatchKind = [.host, .prefix, .regex][i % 3]
            let pattern = switch kind {
            case .host: "host-\(i).example"
            case .prefix: "prefix-\(i).example/path"
            case .regex: "^https://regex-\(i)\\.example/[a-z]+$"
            }
            rules.append(ATCRuleRecord(id: UUID(), sortOrder: i, kind: kind, pattern: pattern, targetSpaceID: spaceID,
                                       isEnabled: true, createdAt: Date()))
        }
        let store = try XCTUnwrap(AereAppController.shared.store)
        store.saveATCRules(rules)
        store.flush()

        let launchStart = Date()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let launchTime = Date().timeIntervalSince(launchStart)
        let atc = try browser.workspace.airTraffic!
        XCTAssertEqual(atc.rules.count, 10_000)

        // Worst case: nothing matches, every rule is tried.
        let miss = try XCTUnwrap(URL(string: "https://nowhere.example/a/b?c=d"))
        var start = Date()
        for _ in 0..<10 { _ = atc.route(miss) }
        let missTime = Date().timeIntervalSince(start) / 10
        start = Date()
        let last = atc.route(try XCTUnwrap(URL(string: "https://regex-9998.example/abc")))
        let lastTime = Date().timeIntervalSince(start)
        XCTAssertEqual(last, .space(spaceID))
        print("M7-METRIC atc10k launch=\(String(format: "%.3f", launchTime))s routeMiss=\(String(format: "%.4f", missTime))s routeLast=\(String(format: "%.4f", lastTime))s")
        XCTAssertLessThan(missTime, 0.25, "Routing a link through 10 000 rules is quick")

        // The editor opens without building 10 000 rows.
        start = Date()
        try runCommand("air traffic", in: browser)
        let cardTime = Date().timeIntervalSince(start)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.atcRulesCard", in: window) as? AirTrafficCard)
        print("M7-METRIC atc10k cardOpen=\(String(format: "%.3f", cardTime))s rows=\(card.rows.count)")
        XCTAssertLessThan(cardTime, 1.0)
        XCTAssertLessThanOrEqual(card.rows.count, AirTrafficCard.maxVisibleRows)
        XCTAssertNotNil(driver.findView(identifier: "aere.atcMoreRules", in: window), "The card says how many are hidden")
        saveSnapshot(window: window, "m7-atc-10k")
        try browser.dismissOverlay()
    }

    private func lim_BacktrackingRegexesAreRefusedAndLongURLsAreBounded() throws {
        for pattern in ["(a+)+$", "(a*)*b", "((ab)+)+", "(\\d+)*x", "(.*a){2,}(x+)+", "([a-z]+)*@"] {
            XCTAssertThrowsError(try AirTrafficControl.validated(pattern, kind: .regex), pattern) { error in
                XCTAssertEqual(error as? ATCError, .slowRegex, pattern)
            }
        }
        for pattern in ["^https?://.*/atc/little/.*$", "a+b+", "(ab)+", "[(a+)+]", "\\(a+\\)+", "docs\\.(foo|bar)\\.com"] {
            XCTAssertNoThrow(try AirTrafficControl.validated(pattern, kind: .regex), pattern)
        }
        XCTAssertThrowsError(try AirTrafficControl.validated(String(repeating: "a", count: 600), kind: .regex))

        // A pattern that is slow on long input only sees the first 2 048 characters of a URL.
        let atc = try browser.workspace.airTraffic!
        let rule = try atc.addRule(kind: .regex, pattern: "^https://long\\.example/x*y$", targetSpaceID: nil)
        let long = try XCTUnwrap(URL(string: "https://long.example/" + String(repeating: "x", count: 200_000)))
        let start = Date()
        _ = atc.route(long)
        let elapsed = Date().timeIntervalSince(start)
        print("M7-METRIC atcLongURL route=\(String(format: "%.4f", elapsed))s")
        XCTAssertLessThan(elapsed, 0.25)
        atc.deleteRule(rule.id)
    }

    // MARK: - From M15FollowUpsE2ETests (rel="opener" links keep their opener, #363)

    /// Waits until `tab`'s web view is in a window again (a new tab that was selected after a click is reselected
    /// away from asynchronously), so the next real click reaches it.
    private func waitUntilShown(_ tab: BrowserTabHandle, in browser: BrowserWindowController) async -> Bool {
        await waitUntil(timeout: 5) {
            browser.selectedTabID == tab.id && (try? self.webView(of: tab).window) != nil
        }
    }

    /// Was M15FollowUpsE2ETests.testInAppRoutingLeavesRelOpenerLinksWithTheirOpener (#363).
    private func followUps_InAppRoutingLeavesRelOpenerLinksWithTheirOpener() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let reading = try workspace.createSpace(name: "Reading", theme: .green, profileID: home.profileID)
        try workspace.airTraffic.addRule(kind: .regex, pattern: ".*", targetSpaceID: reading.id)
        workspace.airTraffic.setRoutesInAppLinks(true)
        fixtureServer.registerRoute("/m15f/opened") { _ in
            .html("<!doctype html><title>M15F Opened</title><p>opened</p>")
        }
        let withOpener = fixtureURL("/m15f/opened", secondary: true).absoluteString + "?with-opener"
        let plain = fixtureURL("/m15f/opened", secondary: true).absoluteString + "?plain"
        fixtureServer.registerRoute("/m15f/links") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>M15F Links</title>
            <style>a { display: block; font: 18px sans-serif; margin: 12px; }</style></head><body>
              <a id="opener" target="_blank" rel="opener" href="\(withOpener)">with opener</a>
              <a id="plain" target="_blank" href="\(plain)">plain</a>
            </body></html>
            """)
        }
        let page = try await openTabAndWait(fixtureURL("/m15f/links"))
        let pageTab = try XCTUnwrap(page as? WebKitTab)

        // rel="opener": tied to its page, so it opens next to it in the same Space and keeps window.opener.
        let clickedOpener = try await clickElement("#opener", in: webView(of: page))
        XCTAssertTrue(clickedOpener)
        var openerItem: SidebarItem?
        let opened = await waitUntil(timeout: 5) {
            openerItem = workspace.todayItems(in: home).first { $0.tab?.state.url?.query() == "with-opener" }
            return openerItem != nil
        }
        XCTAssertTrue(opened, "Opened in the page's own Space (popups asked: \(pageTab.popupRequestCount))")
        XCTAssertEqual(pageTab.lastPopupKeptOpener, true, "WebKit says the new page keeps its opener")
        XCTAssertTrue(app.routedInAppLinks.isEmpty, "Not routed: \(app.routedInAppLinks)")
        if let tab = openerItem?.tab {
            let loaded = await waitForLoad(of: tab, title: "M15F Opened")
            XCTAssertTrue(loaded)
            let hasOpener = try await driver.evaluateJavaScript("window.opener !== null", in: webView(of: tab)) as? Bool
            XCTAssertEqual(hasOpener, true)
        }

        // A plain target=_blank link (no opener) is still routed by the rule.
        browser.selectTab(id: page.id)
        let shown = await waitUntilShown(page, in: browser)
        XCTAssertTrue(shown)
        let clickedPlain = try await clickElement("#plain", in: webView(of: page))
        XCTAssertTrue(clickedPlain)
        let routed = await waitUntil(timeout: 5) { self.app.routedInAppLinks.map(\.absoluteString) == [plain] }
        XCTAssertTrue(routed, "\(app.routedInAppLinks)")
        XCTAssertEqual(pageTab.lastPopupKeptOpener, false, "WebKit says a plain target=_blank link has no opener")
    }
}
