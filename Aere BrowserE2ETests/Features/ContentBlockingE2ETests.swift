@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest
import os

/// Content blocking, filter lists and Boosts (M6, M9): the starter list and per-site / per-Space switches, custom rules, ABP conversion, opt-in lists with conditional updates and sharding (fixture routes only, never a real list), Boosts and Zap.
@MainActor
final class ContentBlockingE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// Starter list and the site switch, custom rules and the malformed-JSON banner, Space switch / Peek / Little Arc.
    ///
    /// Merged from: ContentBlockingSmokeE2ETests.testStarterListBlocksAndTheSiteSwitchTurnsItOffAndOn, ContentBlockingSmokeE2ETests.testCustomRulesAddToTheListAndMalformedJSONShowsABanner, ContentBlockingSmokeE2ETests.testSpaceSwitchPeekAndLittleArc.
    /// Guards lessons: #51.
    func testStarterListCustomRulesAndPerSpaceBlocking() async throws {
        try await scenario("ContentBlockingSmokeE2ETests.testStarterListBlocksAndTheSiteSwitchTurnsItOffAndOn") {
            try await self.cb_StarterListBlocksAndTheSiteSwitchTurnsItOffAndOn()
        }
        try await scenario("ContentBlockingSmokeE2ETests.testCustomRulesAddToTheListAndMalformedJSONShowsABanner") {
            try self.resetScenarioState()
            try await self.cb_CustomRulesAddToTheListAndMalformedJSONShowsABanner()
        }
        try await scenario("ContentBlockingSmokeE2ETests.testSpaceSwitchPeekAndLittleArc (#51)") {
            try self.resetScenarioState()
            try await self.cb_SpaceSwitchPeekAndLittleArc()
        }
    }

    /// ABP to WebKit conversion table, opt-in fetch / convert / block / switch off, onboarding offer.
    ///
    /// Merged from: BlockListsSmokeE2ETests.testConversionTableSkipsWhatWebKitCantExpressAndEverythingCompiles, BlockListsSmokeE2ETests.testOptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything, BlockListsSmokeE2ETests.testOnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn.
    func testFilterListConversionOptInAndOnboardingOffer() async throws {
        try await scenario("BlockListsSmokeE2ETests.testConversionTableSkipsWhatWebKitCantExpressAndEverythingCompiles") {
            try self.resetBlockListServers()
            try await self.bl_ConversionTableSkipsWhatWebKitCantExpressAndEverythingCompiles()
        }
        try await scenario("BlockListsSmokeE2ETests.testOptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything") {
            try self.resetScenarioState()
            try self.resetBlockListServers()
            try await self.bl_OptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything()
        }
        try await scenario("BlockListsSmokeE2ETests.testOnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn") {
            try self.resetScenarioState()
            try self.resetBlockListServers()
            try await self.bl_OnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn()
        }
    }

    /// Weekly conditional updates, Update Now, 150,000-rule sharding with the app responsive.
    ///
    /// Merged from: BlockListsSmokeE2ETests.testWeeklyUpdatesUseETagAndLastModifiedAndSwapAtomically, BlockListsSmokeE2ETests.testUpdateNowButtonAsksAgainWithConditionalRequests, BlockListsSmokeE2ETests.testA150000FilterListIsShardedUnderWebKitsLimitAndTheAppStaysResponsive.
    func testFilterListUpdatesAndAHugeListIsSharded() async throws {
        try await scenario("BlockListsSmokeE2ETests.testWeeklyUpdatesUseETagAndLastModifiedAndSwapAtomically") {
            try self.resetBlockListServers()
            try await self.bl_WeeklyUpdatesUseETagAndLastModifiedAndSwapAtomically()
        }
        try await scenario("BlockListsSmokeE2ETests.testUpdateNowButtonAsksAgainWithConditionalRequests") {
            try self.resetScenarioState()
            try self.resetBlockListServers()
            try await self.bl_UpdateNowButtonAsksAgainWithConditionalRequests()
        }
        try await scenario("BlockListsSmokeE2ETests.testA150000FilterListIsShardedUnderWebKitsLimitAndTheAppStaysResponsive") {
            try self.resetScenarioState()
            try self.resetBlockListServers()
            try await self.bl_A150000FilterListIsShardedUnderWebKitsLimitAndTheAppStaysResponsive()
        }
    }

    /// Boosts live and on reload in their own world, per origin, malformed JS, Zap, megabyte boosts.
    ///
    /// Merged from: BoostsSmokeE2ETests.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff, BoostsSmokeE2ETests.testBoostsStayOnTheirOriginDeleteCleanlyAndSurviveMalformedJS, BoostsSmokeE2ETests.testZapHidesTheClickedElementForGood, AdversarialLimitsE2ETests.testMegabyteBoostsApplyAndPersist.
    /// Guards lessons: #48, #49, #55.
    func testBoostsApplyStayOnTheirOriginZapAndMegabyteBoostsPersist() async throws {
        try await scenario("BoostsSmokeE2ETests.testBoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff") {
            try await self.bst_BoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff()
        }
        try await scenario("BoostsSmokeE2ETests.testBoostsStayOnTheirOriginDeleteCleanlyAndSurviveMalformedJS") {
            try self.resetScenarioState()
            try await self.bst_BoostsStayOnTheirOriginDeleteCleanlyAndSurviveMalformedJS()
        }
        try await scenario("BoostsSmokeE2ETests.testZapHidesTheClickedElementForGood") {
            try self.resetScenarioState()
            try await self.bst_ZapHidesTheClickedElementForGood()
        }
        try await scenario("AdversarialLimitsE2ETests.testMegabyteBoostsApplyAndPersist") {
            try self.resetScenarioState()
            try self.makeLimitsScratchFolder()
            defer { try? self.removeLimitsScratchFolder() }
            try await self.lim_MegabyteBoostsApplyAndPersist()
        }
    }

    /// Runs every old class's teardown once more: a failed assertion aborts the test before the scenario's `defer`.
    override func tearDownWithError() throws {
        try? removeLimitsScratchFolder()
        try super.tearDownWithError()
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    func resetBlockListServers() throws {
        // Each part starts with fresh list servers (counters and validators of an earlier part would leak).
        list1.withLock { $0 = ListServe() }
        list2.withLock { $0 = ListServe() }
    }

    private func makeLimitsScratchFolder() throws {
        scratch = try makeScratchDirectory("limits")
    }

    private func removeLimitsScratchFolder() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: - From ContentBlockingSmokeE2ETests

    // M6 / F4.2 content blocking: the built-in starter list blocks the fixture's /ads/, /trackers/ and
    // /analytics/ requests and hides the cosmetic ad slot (proved with request counts and computed style); the
    // per-site switch and the per-Space switch turn it off and back on; custom rules add to it, malformed ones
    // show a banner while the built-in list keeps working; Peek and Little Arc are covered too.

    func services() throws -> WebContentServices {
        try XCTUnwrap(app.contentServices)
    }

    private func waitForBlocker() async throws {
        let services = try services()
        let ready = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(ready, "Rule lists compile")
    }

    private func count(_ path: String, _ origin: LocalHTTPFixtureServer.Origin = .primary) -> Int {
        fixtureServer.requestCount(matchingPath: path, origin: origin)
    }

    /// Waits for the page's "Done" report (after a reload: a new load token) and returns (report, display).
    private func pageReport(_ tab: BrowserTabHandle, after token: String? = nil) async throws -> (String?, String?) {
        let done = await waitUntilAsync(timeout: 10) {
            guard tab.state.title == "Ad Tracker Page Done", !tab.state.isLoading else { return false }
            guard let token else { return true }
            return (try? await self.loadToken(of: tab)) != token
        }
        XCTAssertTrue(done, "The page reports")
        return (try await text("#block-report", in: tab), try await text("#cosmetic-check", in: tab))
    }

    private func reloadAndReport(_ tab: BrowserTabHandle) async throws -> (String?, String?) {
        let token = try await loadToken(of: tab)
        tab.reload()
        return try await pageReport(tab, after: token)
    }

    private func cb_StarterListBlocksAndTheSiteSwitchTurnsItOffAndOn() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        try await waitForBlocker()
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)

        let tab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        var (report, display) = try await pageReport(tab)
        XCTAssertEqual(report, "first,custom", "The ad script didn't run")
        XCTAssertEqual(display, "none", "The cosmetic rule hides the ad slot")
        XCTAssertEqual(count("/firstparty/app.js"), 1)
        XCTAssertEqual(count("/ads/banner.js"), 0)
        XCTAssertEqual(count("/trackers/pixel.gif"), 0)
        XCTAssertEqual(count("/analytics/collect"), 0)

        // Per-site switch off → the page reloads with nothing blocked.
        browser.showSiteSettings()
        XCTAssertTrue(try toggle("aere.contentBlockerToggle", in: window).isOn)
        saveSnapshot(window: window, "m6-content-blocking-site-switch")
        let token = try await loadToken(of: tab)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerToggle", in: window))
        (report, display) = try await pageReport(tab, after: token)
        XCTAssertEqual(report, "first,ad,custom")
        XCTAssertEqual(display, "block")
        XCTAssertEqual(count("/ads/banner.js"), 1)
        XCTAssertEqual(count("/trackers/pixel.gif"), 1)
        let beacon = await waitUntil { self.count("/analytics/collect") == 1 }
        XCTAssertTrue(beacon)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let profileID = browser.currentSpace.profileID
        XCTAssertFalse(workspace.isContentBlockingEnabled(origin: origin, profileID: profileID))
        let store = try XCTUnwrap(app.store)
        let stored = await store.storedSiteSettings()
        XCTAssertEqual(stored.first { $0.origin == origin }?.contentBlockingDisabled, true, "Remembered in site_settings")

        // Other sites are still blocked.
        let other = browser.openTab(url: fixtureURL("/ad-tracker-page", secondary: true))
        (report, _) = try await pageReport(other)
        XCTAssertEqual(report, "first,custom")
        XCTAssertEqual(count("/ads/banner.js", .secondary), 0)

        // Re-enabling blocks again.
        browser.selectTab(id: tab.id)
        browser.showSiteSettings()
        XCTAssertFalse(try toggle("aere.contentBlockerToggle", in: window).isOn)
        let token2 = try await loadToken(of: tab)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerToggle", in: window))
        (report, display) = try await pageReport(tab, after: token2)
        XCTAssertEqual(report, "first,custom")
        XCTAssertEqual(display, "none")
        XCTAssertEqual(count("/ads/banner.js"), 1, "No new ad request after re-enabling")
        XCTAssertEqual(count("/trackers/pixel.gif"), 1)
        XCTAssertTrue(workspace.isContentBlockingEnabled(origin: origin, profileID: profileID))
    }

    private func cb_CustomRulesAddToTheListAndMalformedJSONShowsABanner() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        try await waitForBlocker()
        let services = try services()
        let browser = try browser
        let window = try mainWindow(of: browser)

        try runCommand("content blocking", in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.contentBlockingCard", in: window))
        let input = try textField("aere.contentBlockerCustomInput", in: window)
        driver.typeText(#"[{"trigger": {"url-filter": "/custom/"}, "action": {"type": "block"}}]"#, into: input)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerSaveButton", in: window))
        let rebuilt = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(rebuilt)
        XCTAssertNil(bannerMessage("aere.contentBlockerErrorBanner", in: window))
        browser.dismissOverlay()

        let tab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        var (report, _) = try await pageReport(tab)
        XCTAssertEqual(report, "first", "The custom rule blocks /custom/ too")
        XCTAssertEqual(count("/custom/extra.js"), 0)
        XCTAssertEqual(count("/ads/banner.js"), 0)

        // Compiled lists are cached by content hash: rebuilding the same rules compiles nothing new.
        let compiles = services.blocker.compileCount
        services.rebuildBlocking()
        let settled = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(settled)
        XCTAssertEqual(services.blocker.compileCount, compiles)

        // Malformed JSON: banner, the custom rules drop out, the built-in list keeps blocking.
        try runCommand("content blocking", in: browser)
        driver.typeText(#"[{"trigger": {"url-filter": "/custom/"}"#, into: try textField("aere.contentBlockerCustomInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerSaveButton", in: window))
        let banner = await waitUntil(timeout: 10) {
            services.isBlockingReady && self.bannerMessage("aere.contentBlockerErrorBanner", in: window) != nil
        }
        XCTAssertTrue(banner, "Malformed JSON shows the banner")
        let message = bannerMessage("aere.contentBlockerErrorBanner", in: window) ?? ""
        XCTAssertTrue(message.contains("valid JSON"), message)
        saveSnapshot(window: window, "m6-content-blocking-malformed")
        browser.dismissOverlay()
        (report, _) = try await reloadAndReport(tab)
        XCTAssertEqual(report, "first,custom", "Built-in rules still apply; the broken custom ones don't")
        XCTAssertEqual(count("/ads/banner.js"), 0)
        XCTAssertEqual(count("/custom/extra.js"), 1)

        // A rule WebKit can't compile (valid JSON, unknown action) is reported the same way.
        try runCommand("content blocking", in: browser)
        driver.typeText(#"[{"trigger": {"url-filter": "/custom/"}, "action": {"type": "explode"}}]"#,
                        into: try textField("aere.contentBlockerCustomInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerSaveButton", in: window))
        let rejected = await waitUntil(timeout: 10) {
            services.isBlockingReady && (self.bannerMessage("aere.contentBlockerErrorBanner", in: window) ?? "").contains("WebKit")
        }
        XCTAssertTrue(rejected, bannerMessage("aere.contentBlockerErrorBanner", in: window) ?? "no banner")
        browser.dismissOverlay()
        (report, _) = try await reloadAndReport(tab)
        XCTAssertEqual(report, "first,custom")
        XCTAssertEqual(count("/ads/banner.js"), 0)
    }

    private func cb_SpaceSwitchPeekAndLittleArc() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        try await waitForBlocker()
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let home = browser.currentSpace

        // Peek: blocked like any tab.
        browser.showPeek(fixtureURL("/ad-tracker-page"))
        let peek = try XCTUnwrap(browser.peek)
        var (report, display) = try await pageReport(peek.tab)
        XCTAssertEqual(report, "first,custom")
        XCTAssertEqual(display, "none")
        XCTAssertEqual(count("/ads/banner.js"), 0)
        browser.dismissOverlay()

        // Little Arc (cross-origin resources from localhost): blocked too.
        driver.openExternalURL(fixtureURL("/ad-tracker-cross-origin"))
        let littleArc = try XCTUnwrap(app.littleArcControllers.first)
        (report, _) = try await pageReport(littleArc.tab)
        XCTAssertEqual(report, "first,custom")
        XCTAssertEqual(count("/ads/banner.js", .secondary), 0)
        XCTAssertEqual(count("/trackers/pixel.gif", .secondary), 0)
        littleArc.window?.close()

        // Space switch off: tabs of this Space load everything; another Space still blocks.
        try runCommand("content blocking", in: browser)
        XCTAssertTrue(try toggle("aere.contentBlockerSpaceToggle", in: window).isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerSpaceToggle", in: window))
        XCTAssertFalse(workspace.contentBlocking.isEnabled(inSpace: home.id))
        saveSnapshot(window: window, "m6-content-blocking-card")
        browser.dismissOverlay()
        let open = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        (report, display) = try await pageReport(open)
        XCTAssertEqual(report, "first,ad,custom")
        XCTAssertEqual(display, "block")
        XCTAssertEqual(count("/ads/banner.js"), 1)

        let other = try workspace.createSpace(name: "Other", theme: .green)
        browser.switchToSpace(other.id)
        let otherTab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        (report, _) = try await pageReport(otherTab)
        XCTAssertEqual(report, "first,custom", "Blocking is per Space")
        XCTAssertEqual(count("/ads/banner.js"), 1)

        // Moving the tab into the unblocked Space re-applies the lists (next load is unblocked).
        workspace.moveToSpace(otherTab.id, spaceID: home.id)
        (report, _) = try await reloadAndReport(otherTab)
        XCTAssertEqual(report, "first,ad,custom")
        XCTAssertEqual(count("/ads/banner.js"), 2)

        // Re-enable the Space: blocked again after a reload.
        browser.switchToSpace(home.id)
        try runCommand("content blocking", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerSpaceToggle", in: window))
        let services = try services()
        let settled = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(settled)
        browser.dismissOverlay()
        (report, display) = try await reloadAndReport(open)
        XCTAssertEqual(report, "first,custom")
        XCTAssertEqual(display, "none")
        XCTAssertEqual(count("/ads/banner.js"), 2, "No new ad request once blocking is back on")
    }

    // MARK: - From BlockListsSmokeE2ETests

    // M9 / F9.5: real block lists. EasyList & EasyPrivacy are opt-in: nothing is fetched until the switch is on, and
    // tests never reach easylist.to — `--blocklist-urls=` points the manager at fake ABP lists on the fixture server.
    // Covers the ABP → WebKit conversion (supported syntax, skipped syntax counted), blocking and hiding on real
    // pages, per-site exceptions, ETag / Last-Modified conditional updates on the weekly schedule, atomic swaps
    // (the old rules stay active while new ones compile, and when an update fails), switching off, and a generated
    // 150 000-filter list sharded under WebKit's limit while the main thread stays responsive.

    /// What the fake list endpoints serve (changed by the tests while the app runs).
    nonisolated struct ListServe: Sendable {
        var body = Data()
        var etag: String?
        var lastModified: String?
        var status = 200
        var ifNoneMatch: [String] = []
        var ifModifiedSince: [String] = []
        var requests = 0
    }

    let list1 = OSAllocatedUnfairLock(initialState: ListServe())

    let list2 = OSAllocatedUnfairLock(initialState: ListServe())

    static let easyListV1 = """
    [Adblock Plus 2.0]
    ! Title: Fixture EasyList
    ! Supported
    /bl/block-image.png
    @@/bl/block-image.png?allowed
    /bl/typed-$script
    /bl/sep^
    ||localhost^$third-party
    /bl/domain-only.png$domain=localhost
    ##.abp-generic-ad
    127.0.0.1##.abp-scoped-ad
    ##.abp-unhidden
    #@#.abp-unhidden
    localhost#@#.abp-generic-ad
    ! Unsupported (skipped and counted)
    /^regex-rule/
    example.com#?#div:-abp-has(.x)
    ##div:has-text(x)
    ||csp.example^$csp=script-src 'none'
    ##+js(set-constant, x, 1)
    ||ünïcode.example^
    example.com$$script[tag-content="x"]
    ||mixed.example^$domain=a.com|~b.a.com
    """

    static let easyPrivacy = """
    [Adblock Plus 2.0]
    ! Title: Fixture EasyPrivacy
    /bl/privacy-pixel.png
    """

    // MARK: Fixture

    func serve(_ lock: OSAllocatedUnfairLock<ListServe>, _ text: String, etag: String?, lastModified: String?) {
        lock.withLock {
            $0.body = Data(text.utf8)
            $0.etag = etag
            $0.lastModified = lastModified
            $0.status = 200
        }
    }

    func registerLists() {
        for (path, lock) in [("/abp/easylist.txt", list1), ("/abp/easyprivacy.txt", list2)] {
            fixtureServer.registerRoute(path) { request in
                lock.withLock { serve in
                    serve.requests += 1
                    let header = { (name: String) in
                        request.headers.first { $0.key.lowercased() == name }?.value
                    }
                    if let value = header("if-none-match") { serve.ifNoneMatch.append(value) }
                    if let value = header("if-modified-since") { serve.ifModifiedSince.append(value) }
                    var headers: [String: String] = [:]
                    if let etag = serve.etag { headers["ETag"] = etag }
                    if let modified = serve.lastModified { headers["Last-Modified"] = modified }
                    if serve.status == 200 {
                        if let etag = serve.etag, header("if-none-match") == etag {
                            return .init(statusCode: 304, statusText: "Not Modified", contentType: "text/plain",
                                         headers: headers, body: Data())
                        }
                        if serve.etag == nil, let modified = serve.lastModified, header("if-modified-since") == modified {
                            return .init(statusCode: 304, statusText: "Not Modified", contentType: "text/plain",
                                         headers: headers, body: Data())
                        }
                    }
                    return .init(statusCode: serve.status, statusText: serve.status == 200 ? "OK" : "Error",
                                 contentType: "text/plain; charset=utf-8", headers: headers, body: serve.body)
                }
            }
        }
    }

    private func registerPage() {
        let png = IconBytes.png(side: 4, color: .systemGreen)
        for path in ["/bl/block-image.png", "/bl/typed-b.png", "/bl/sep/x.png", "/bl/sepx.png", "/bl/tp.png",
                     "/bl/domain-only.png", "/bl/v2-only.png", "/bl/huge-last.png", "/bl/control.png",
                     "/bl/privacy-pixel.png"] {
            fixtureServer.registerRoute(path) { _ in .init(contentType: "image/png", body: png) }
        }
        fixtureServer.registerRoute("/bl/typed-a.js") { _ in
            .init(contentType: "text/javascript", body: Data("window.typedA = 1;".utf8))
        }
        let primary = fixtureURL("").absoluteString
        let secondary = fixtureURL("", secondary: true).absoluteString
        fixtureServer.registerRoute("/bl/page") { request in
            let other = request.origin == .primary ? secondary : primary
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Filter Page</title></head>
            <body>
              <div class="abp-generic-ad">generic</div>
              <div class="abp-scoped-ad">scoped</div>
              <div class="abp-unhidden">unhidden</div>
              <div id="results">PENDING</div>
              <div id="load-token"></div>
              <script>
                document.getElementById('load-token').textContent = String(Date.now()) + Math.random();
                const bust = 't=' + Date.now() + Math.random();
                const checks = [
                  ['image', 'img', '/bl/block-image.png'],
                  ['imageAllowed', 'img', '/bl/block-image.png?allowed'],
                  ['typedScript', 'script', '/bl/typed-a.js'],
                  ['typedImage', 'img', '/bl/typed-b.png'],
                  ['sepBlocked', 'img', '/bl/sep/x.png'],
                  ['sepAllowed', 'img', '/bl/sepx.png'],
                  ['thirdParty', 'img', '\(other)/bl/tp.png'],
                  ['firstParty', 'img', '/bl/tp.png'],
                  ['domainOnly', 'img', '/bl/domain-only.png'],
                  ['privacy', 'img', '/bl/privacy-pixel.png'],
                  ['v2', 'img', '/bl/v2-only.png'],
                  ['huge', 'img', '/bl/huge-last.png'],
                  ['control', 'img', '/bl/control.png'],
                ];
                const results = {};
                Promise.all(checks.map(([name, tag, url]) => new Promise((resolve) => {
                  const el = document.createElement(tag);
                  el.onload = () => { results[name] = 'loaded'; resolve(); };
                  el.onerror = () => { results[name] = 'blocked'; resolve(); };
                  el.src = url + (url.includes('?') ? '&' : '?') + bust;
                  document.body.appendChild(el);
                }))).then(() => {
                  setTimeout(() => {
                    for (const cls of ['abp-generic-ad', 'abp-scoped-ad', 'abp-unhidden']) {
                      results[cls] = getComputedStyle(document.querySelector('.' + cls)).display;
                    }
                    document.getElementById('results').textContent = JSON.stringify(results);
                    document.title = 'Filter Page Done';
                  }, 50);
                });
              </script>
            </body></html>
            """)
        }
    }

    func launch(extra: [String] = []) -> NSWindow {
        let urls = [fixtureURL("/abp/easylist.txt"), fixtureURL("/abp/easyprivacy.txt")].map(\.absoluteString)
        return relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light",
                                                           "--blocklist-urls=" + urls.joined(separator: ",")] + extra)
    }

    /// Waits until the manager's newest plan is compiled and active.
    func waitForActiveLists(_ services: WebContentServices, timeout: TimeInterval = 20) async -> Bool {
        let manager = services.filterLists
        return await waitUntil(timeout: timeout) {
            manager.plan != nil && services.activeFilterPlanVersion == manager.planVersion && manager.phase == .ready
                && services.isBlockingReady
        }
    }

    /// Opens (or reloads) the filter page and returns its results.
    private func results(of tab: BrowserTabHandle, reload: Bool = false) async throws -> [String: String] {
        if reload {
            let token = try await loadToken(of: tab)
            tab.reload()
            let reloaded = await waitUntilAsync(timeout: 10) { (try? await self.loadToken(of: tab)) != token }
            XCTAssertTrue(reloaded)
        }
        let done = await waitUntil(timeout: 10) { tab.state.title == "Filter Page Done" && !tab.state.isLoading }
        if !done {
            let diagnostic = try? await js("document.title + ' | ' + document.getElementById('results')?.textContent + ' | ' + document.body?.innerHTML.slice(0, 300)", in: tab)
            XCTFail("The filter page reports (title \(tab.state.title), loading \(tab.state.isLoading), url \(String(describing: tab.state.url)), page \(String(describing: diagnostic)))")
        }
        let text = try await self.text("#results", in: tab) ?? "{}"
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: String] ?? [:]
    }

    // MARK: Conversion

    private func bl_ConversionTableSkipsWhatWebKitCantExpressAndEverythingCompiles() async throws {
        _ = launch()
        let output = FilterListConverter.convert(Self.easyListV1)
        XCTAssertEqual(output.converted, 16, "SafariConverterLib converts network/cosmetic/regex/punycode + extracts advanced rules")
        XCTAssertEqual(output.skippedTotal, 3, "Only $csp, $$ html, and mixed-domains are skipped")
        XCTAssertEqual(output.extendedCss.count, 2, "ExtendedCss rules extracted")
        XCTAssertEqual(output.scriptlets.count, 1, "Vetted scriptlet extracted")

        func filter(_ line: String) -> String? {
            guard case .success(let rules) = FilterListConverter.networkRule(line), let rule = rules.first,
                  let object = try? JSONSerialization.jsonObject(with: Data(rule.utf8)) as? [String: Any],
                  let trigger = object["trigger"] as? [String: Any] else { return nil }
            return trigger["url-filter"] as? String
        }
        XCTAssertEqual(filter("||ads.example.com^"), #"^[^:]+://+([^:/]+\.)?ads\.example\.com[/:]"#)
        XCTAssertEqual(filter("||ads.example.com/banner"), #"^[^:]+://+([^:/]+\.)?ads\.example\.com\/banner"#)
        XCTAssertEqual(filter("|https://x.com/a*b|"), #"^https:\/\/x\.com\/a.*b$"#)
        XCTAssertEqual(filter("/ad^banner"), #"\/ad[/:&?]banner"#)
        XCTAssertEqual(filter("*/pixel.gif?id=*"), #".*\/pixel\.gif\?id=.*"#)

        func trigger(_ line: String) -> [String: Any] {
            guard case .success(let rules) = FilterListConverter.networkRule(line), let rule = rules.first,
                  let object = try? JSONSerialization.jsonObject(with: Data(rule.utf8)) as? [String: Any] else { return [:] }
            return object["trigger"] as? [String: Any] ?? [:]
        }
        XCTAssertEqual(trigger("/ad$third-party")["load-type"] as? [String], ["third-party"])
        XCTAssertEqual(trigger("/ad$~third-party")["load-type"] as? [String], ["first-party"])
        XCTAssertEqual(trigger("/ad$script,image")["resource-type"] as? [String], ["image", "script"])
        XCTAssertEqual(trigger("/ad$stylesheet,font,media")["resource-type"] as? [String], ["style-sheet", "media", "font"])
        XCTAssertEqual(trigger("/ad$xmlhttprequest")["resource-type"] as? [String], ["fetch"])
        XCTAssertEqual(trigger("/ad$subdocument")["load-context"] as? [String], ["child-frame"])
        XCTAssertEqual(trigger("/ad$domain=a.com|b.org")["if-domain"] as? [String], ["*a.com", "*b.org"])
        XCTAssertEqual(trigger("/ad$domain=~a.com")["unless-domain"] as? [String], ["*a.com"])
        XCTAssertNil(trigger("/ad$~script")["resource-type"].flatMap { ($0 as? [String])?.contains("script") == true ? 1 : nil })
        if case .success(let rules) = FilterListConverter.networkRule("@@||good.example^") {
            XCTAssertTrue(rules.first?.contains("ignore-previous-rules") == true, "@@ is an exception")
        } else {
            XCTFail("@@ converts")
        }
        for unsupported in ["/x$redirect=noop.js", "/x$document", "/x$elemhide", "*"] {
            if case .success = FilterListConverter.networkRule(unsupported) { XCTFail("\(unsupported) is skipped") }
        }
        XCTAssertFalse(FilterListConverter.isAcceptableSelector("div:-abp-has(.x)"))
        XCTAssertFalse(FilterListConverter.isAcceptableSelector("a::before"))
        XCTAssertFalse(FilterListConverter.isAcceptableSelector("div[class=\"x\""))
        XCTAssertFalse(FilterListConverter.isAcceptableSelector("div { color: red }"))
        XCTAssertTrue(FilterListConverter.isAcceptableSelector("div.ad:not(.keep) > a[href^=\"http\"], #banner"))

        // Shards: never more rules than the limit, every exception in every network shard.
        var big = FilterListConverter.Output()
        big.blocking = (0..<120).map { "{\"trigger\":{\"url-filter\":\"b\($0)\"},\"action\":{\"type\":\"block\"}}" }
        big.exceptions = ["{\"trigger\":{\"url-filter\":\"ok\"},\"action\":{\"type\":\"ignore-previous-rules\"}}"]
        big.cosmetic = ["{\"trigger\":{\"url-filter\":\".*\"},\"action\":{\"type\":\"css-display-none\",\"selector\":\".a\"}}"]
        let plan = FilterListConverter.plan(big, maxRules: 50)
        XCTAssertEqual(plan.shards.count, 4, "3 network shards of ≤ 48 block rules + the exception, 1 cosmetic")
        XCTAssertTrue(plan.shards.allSatisfy { $0.count < 50 }, "Room for each profile's trailing rule")
        XCTAssertTrue(plan.shards.prefix(3).allSatisfy { $0.last == big.exceptions[0] })

        // Every rule the fixture list produced compiles in WebKit (as one shard, with a per-site trailer).
        let services = try services()
        let fixturePlan = FilterListConverter.plan(output)
        let trailer = WebContentServices.filterTrailer(disabledOrigins: ["http://127.0.0.1:8080"])
        for (index, shard) in fixturePlan.shards.enumerated() {
            _ = try await services.blocker.filterShard(rules: shard, trailer: trailer, hash: "ftest\(index)")
        }
        XCTAssertEqual(services.blocker.rejectedFilterRules, 0, "Nothing needed bisection")

        // A rule WebKit refuses is isolated by bisection, the rest still compiles.
        let bad = "{\"trigger\":{\"url-filter\":\"a|b\"},\"action\":{\"type\":\"block\"}}"
        let mixed = Array(big.blocking.prefix(20)) + [bad] + Array(big.blocking.suffix(20))
        _ = try await services.blocker.filterShard(rules: mixed, trailer: nil, hash: "fbisect")
        XCTAssertEqual(services.blocker.rejectedFilterRules, 1)
        XCTAssertGreaterThan(services.blocker.probeCompiles, 0)
    }

    // MARK: Opt-in, blocking, exceptions, switching off

    private func bl_OptInFetchesConvertsBlocksHidesAndSwitchingOffRemovesEverything() async throws {
        let window = launch()
        registerLists()
        registerPage()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: nil, lastModified: "Tue, 01 Dec 2026 10:00:00 GMT")
        let services = try services()
        let browser = try browser
        let workspace = try workspace
        let manager = services.filterLists

        // Off by default: nothing downloaded, the page loads everything.
        XCTAssertFalse(workspace.contentBlocking.filterListsEnabled)
        let tab = browser.openTab(url: fixtureURL("/bl/page"))
        var results = try await self.results(of: tab)
        XCTAssertEqual(results["image"], "loaded")
        XCTAssertEqual(results["privacy"], "loaded")
        XCTAssertEqual(list1.withLock(\.requests) + list2.withLock(\.requests), 0, "Nothing is fetched before opting in")

        // Switch it on in the content-blocking card.
        try runCommand("content blocking", in: browser)
        let filterToggle = try toggle("aere.contentBlockerFilterListsToggle", in: window)
        XCTAssertFalse(filterToggle.isOn)
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerFilterListsToggle", in: window))
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active, "Lists download, convert and compile (phase \(manager.phase), errors \(manager.errors))")
        XCTAssertTrue(workspace.contentBlocking.filterListsEnabled)
        XCTAssertEqual(list1.withLock(\.requests), 1)
        XCTAssertEqual(list2.withLock(\.requests), 1)
        let plan = try XCTUnwrap(manager.plan)
        XCTAssertEqual(plan.filters, 17, "16 EasyList filters + 1 EasyPrivacy")
        XCTAssertEqual(plan.skipped, 3)
        XCTAssertNotNil(manager.lastUpdated)
        let status = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerFilterListsStatus", in: window) as? NSTextField)
        let shown = await waitUntil { status.stringValue.contains("rules from 17 filters") }
        XCTAssertTrue(shown, "The card shows the rule count: \(status.stringValue)")
        XCTAssertTrue(status.stringValue.contains("updated"), status.stringValue)
        XCTAssertTrue(status.stringValue.contains("3 skipped"), status.stringValue)
        XCTAssertNil(bannerMessage("aere.contentBlockerFilterListsBanner", in: window))
        saveSnapshot(window: window, "m9-blocklists-card")
        browser.dismissOverlay()

        // On 127.0.0.1.
        results = try await self.results(of: tab, reload: true)
        XCTAssertEqual(results["image"], "blocked", "Plain substring filter")
        XCTAssertEqual(results["imageAllowed"], "loaded", "@@ exception")
        XCTAssertEqual(results["typedScript"], "blocked", "$script blocks the script…")
        XCTAssertEqual(results["typedImage"], "loaded", "…and nothing else")
        XCTAssertEqual(results["sepBlocked"], "blocked", "^ matches a separator")
        XCTAssertEqual(results["sepAllowed"], "loaded", "^ doesn't match a letter")
        XCTAssertEqual(results["thirdParty"], "blocked", "||localhost^$third-party from another site")
        XCTAssertEqual(results["domainOnly"], "loaded", "$domain=localhost doesn't apply here")
        XCTAssertEqual(results["privacy"], "blocked", "The second list (EasyPrivacy) is active too")
        XCTAssertEqual(results["control"], "loaded")
        XCTAssertEqual(results["abp-generic-ad"], "none", "Generic ## hides")
        XCTAssertEqual(results["abp-scoped-ad"], "none", "Domain-scoped ## hides on its domain")
        XCTAssertEqual(results["abp-unhidden"], "block", "#@# undoes a generic hide")
        await saveComposedSnapshot(window: window, "m9-blocklists-page")

        // On localhost.
        let local = browser.openTab(url: fixtureURL("/bl/page", secondary: true))
        results = try await self.results(of: local)
        XCTAssertEqual(results["firstParty"], "loaded", "$third-party leaves first-party loads alone")
        XCTAssertEqual(results["domainOnly"], "blocked", "$domain=localhost applies here")
        XCTAssertEqual(results["abp-scoped-ad"], "block", "Scoped to 127.0.0.1 only")
        XCTAssertEqual(results["abp-generic-ad"], "block", "localhost#@# excepts the generic hide here")

        // (2026-12-09) Generic hiding: off by default in the app (it slowed Speedometer ~57 → 48), on under the test
        // host. Switched off in the card, generic ## rules stop hiding; domain-scoped hiding and network rules stay.
        XCTAssertFalse(ContentBlockingSettings(meta: [:], store: nil, isXCTestHost: false).genericHidingEnabled,
                       "The app's default leaves generic hiding out")
        XCTAssertTrue(workspace.contentBlocking.genericHidingEnabled, "On under the test host unless a test switches it off")
        browser.selectTab(id: tab.id)
        try runCommand("content blocking", in: browser)
        let genericToggle = try toggle("aere.contentBlockerGenericHidingToggle", in: window)
        XCTAssertTrue(genericToggle.isOn)
        let rulesWithGeneric = try XCTUnwrap(manager.plan).ruleCount
        XCTAssertTrue(driver.pressElement(identifier: "aere.contentBlockerGenericHidingToggle", in: window))
        XCTAssertFalse(workspace.contentBlocking.genericHidingEnabled)
        let rebuilt = await waitUntil(timeout: 15) {
            (manager.plan?.genericHidingOmitted ?? 0) > 0 && services.isBlockingReady && manager.phase == .ready
        }
        XCTAssertTrue(rebuilt, "The plan is rebuilt without generic hiding (phase \(manager.phase))")
        let withoutGeneric = try XCTUnwrap(manager.plan)
        XCTAssertLessThan(withoutGeneric.ruleCount, rulesWithGeneric)
        XCTAssertEqual(withoutGeneric.filters, 17, "Generic hiding left out isn't counted as skipped filters")
        XCTAssertEqual(withoutGeneric.skipped, 3)
        browser.dismissOverlay()
        _ = await waitForActiveLists(services)
        results = try await self.results(of: tab, reload: true)
        XCTAssertEqual(results["abp-generic-ad"], "block", "Generic ## no longer hides")
        XCTAssertEqual(results["abp-scoped-ad"], "none", "Domain-scoped ## still hides on its domain")
        XCTAssertEqual(results["image"], "blocked", "Network rules still block")
        XCTAssertEqual(results["privacy"], "blocked")
        workspace.contentBlocking.setGenericHidingEnabled(true)
        let restored = await waitUntil(timeout: 15) {
            manager.plan?.genericHidingOmitted == 0 && services.isBlockingReady && manager.phase == .ready
        }
        XCTAssertTrue(restored)
        results = try await self.results(of: tab, reload: true)
        XCTAssertEqual(results["abp-generic-ad"], "none", "Switched back on, generic ## hides again")

        // The per-site switch also turns the lists off for that site.
        browser.selectTab(id: tab.id)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.setContentBlocking(false, origin: origin, profileID: browser.currentSpace.profileID)
        let excepted = await waitForActiveLists(services)
        XCTAssertTrue(excepted)
        results = try await self.results(of: tab, reload: true)
        XCTAssertEqual(results["image"], "loaded", "Blocking off for the site: the filter lists don't apply")
        XCTAssertEqual(results["privacy"], "loaded")
        XCTAssertEqual(results["abp-generic-ad"], "block")
        workspace.setContentBlocking(true, origin: origin, profileID: browser.currentSpace.profileID)
        _ = await waitForActiveLists(services)

        // Settings shows the same switch; switching off there removes the rules and the downloaded files.
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        XCTAssertTrue(pane.filterListsToggle.isOn)
        let folder = manager.directory
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        pane.filterListsToggle.performClick(nil)
        XCTAssertFalse(workspace.contentBlocking.filterListsEnabled)
        let removed = await waitUntil(timeout: 10) { services.activeFilterShardCount == 0 && services.isBlockingReady }
        XCTAssertTrue(removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "Switching off deletes the lists")
        results = try await self.results(of: tab, reload: true)
        XCTAssertEqual(results["image"], "loaded")
        XCTAssertEqual(results["abp-generic-ad"], "block")
    }

    // MARK: Onboarding

    private func bl_OnboardingOffersTheListsOffByDefaultAndOnlyWithBlockingOn() async throws {
        registerLists()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        let urls = [fixtureURL("/abp/easylist.txt"), fixtureURL("/abp/easyprivacy.txt")].map(\.absoluteString)
        let controller = try launchOnboarding(scene: "customize",
                                              extraArguments: ["--blocklist-urls=" + urls.joined(separator: ",")])
        let window = try onboardingWindow(controller)
        settle(controller)
        let workspace = try XCTUnwrap(app.workspace)
        let services = try services()
        let toggle = try toggle("aere.onboarding.filterListsToggle", in: window)
        XCTAssertFalse(toggle.isOn, "Off by default")
        XCTAssertTrue(toggle.isEnabled)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(list1.withLock(\.requests) + list2.withLock(\.requests), 0)

        press("aere.onboarding.filterListsToggle", in: window)
        XCTAssertTrue(workspace.contentBlocking.filterListsEnabled)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active, "Chosen in onboarding: downloaded and active")
        XCTAssertTrue(toggle.isOn)
        saveSnapshot(window: window, "m9-onboarding-filter-lists")

        // Blocking off turns the lists off too, and their switch can't be used.
        press("aere.onboarding.contentBlockingToggle", in: window)
        XCTAssertFalse(workspace.contentBlocking.filterListsEnabled)
        XCTAssertFalse(toggle.isOn)
        XCTAssertFalse(toggle.isEnabled)
        let removed = await waitUntil(timeout: 10) { services.activeFilterShardCount == 0 }
        XCTAssertTrue(removed)
    }

    // MARK: Updates

    private func bl_WeeklyUpdatesUseETagAndLastModifiedAndSwapAtomically() async throws {
        _ = launch(extra: ["--blocklist-update-interval-seconds=1"])
        registerLists()
        registerPage()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: nil, lastModified: "Tue, 01 Dec 2026 10:00:00 GMT")
        let services = try services()
        let browser = try browser
        let manager = services.filterLists
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        let firstVersion = services.activeFilterPlanVersion
        let compiles = services.blocker.compileCount
        let conversions = manager.conversionCount

        // The schedule asks again once the lists are older than the interval: conditional requests, 304s.
        let conditional = await waitUntil(timeout: 10) {
            self.list1.withLock { !$0.ifNoneMatch.isEmpty } && self.list2.withLock { !$0.ifModifiedSince.isEmpty }
        }
        XCTAssertTrue(conditional, "Scheduled checks happen")
        XCTAssertEqual(list1.withLock(\.ifNoneMatch).first, "\"v1\"", "If-None-Match carries the ETag")
        XCTAssertEqual(list2.withLock(\.ifModifiedSince).first, "Tue, 01 Dec 2026 10:00:00 GMT", "If-Modified-Since")
        let settled = await waitUntil { manager.phase == .ready }
        XCTAssertTrue(settled)
        XCTAssertEqual(manager.conversionCount, conversions, "304: nothing converted")
        XCTAssertEqual(services.blocker.compileCount, compiles, "304: nothing compiled")
        XCTAssertEqual(services.activeFilterPlanVersion, firstVersion)

        // A failing update (HTTP 500) and a garbage one keep the current rules.
        list1.withLock { $0.status = 500 }
        let failed = await waitUntil(timeout: 10) { manager.errors.contains { $0.contains("HTTP 500") } }
        XCTAssertTrue(failed, "The error is reported: \(manager.errors)")
        list1.withLock {
            $0.status = 200
            $0.etag = "\"garbage\""
            $0.body = Data([0x5B, 0x00, 0xFF, 0x00, 0x41])
        }
        let rejected = await waitUntil(timeout: 10) { manager.errors.contains { $0.contains("not text") } }
        XCTAssertTrue(rejected, "Binary data is refused: \(manager.errors)")
        XCTAssertEqual(services.activeFilterPlanVersion, firstVersion, "The previous rules stay active")
        let tab = browser.openTab(url: fixtureURL("/bl/page"))
        var results = try await self.results(of: tab)
        XCTAssertEqual(results["image"], "blocked")

        // A new version (new ETag) replaces the rules.
        let v2 = Self.easyListV1.replacingOccurrences(of: "/bl/block-image.png\n@@", with: "/bl/v2-only.png\n@@")
        serve(list1, v2, etag: "\"v2\"", lastModified: nil)
        let updated = await waitUntil(timeout: 20) {
            services.activeFilterPlanVersion > firstVersion && manager.phase == .ready && manager.errors.isEmpty
        }
        XCTAssertTrue(updated, "The new list is compiled and active (errors \(manager.errors))")
        results = try await self.results(of: tab, reload: true)
        XCTAssertEqual(results["v2"], "blocked", "The new rule applies")
        XCTAssertEqual(results["image"], "loaded", "The removed rule is gone")
        // Old shards are removed from the rule store once the new ones are in (the persistent profile has no
        // site exceptions, so it shares the incognito shards' hashes).
        let store = WKContentRuleListStore(url: app.launchOptions.isolatedStorageRoot.appendingPathComponent("ContentRules"))
        var identifiers: [String] = []
        let cleaned = await waitUntilAsync(timeout: 10) {
            identifiers = (await store?.availableIdentifiers() ?? []).filter { $0.hasPrefix("aere-f") }
            return identifiers.count == services.activeFilterShardCount
        }
        XCTAssertTrue(cleaned, "Only the active shards stay compiled on disk: \(identifiers)")
    }

    /// (M10) The card's "Update Now" asks both sources again at once (conditional requests), and its note and
    /// status read sensibly; the Settings pane's switch (by identifier) mirrors the card's.
    private func bl_UpdateNowButtonAsksAgainWithConditionalRequests() async throws {
        let window = launch()
        registerLists()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        let services = try services()
        let browser = try browser
        browser.showContentBlocking()
        let note = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerFilterListsNote", in: window) as? NSTextField)
        // (Bundle fixes 2026-12-13) Where lists come from, in plain words: no server or publisher names.
        XCTAssertTrue(note.stringValue.contains("from the public lists' publishers"), "Where lists come from: \(note.stringValue)")
        for jargon in ["uAssetsCDN", "easylist.to", "AdGuard", "Peter Lowe"] {
            XCTAssertFalse(note.stringValue.contains(jargon), "No \(jargon) in the note: \(note.stringValue)")
        }
        press("aere.contentBlockerFilterListsToggle", in: window)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        XCTAssertEqual(list1.withLock(\.requests), 1)
        XCTAssertEqual(list2.withLock(\.requests), 1)

        // The update button: is there (re-layout after the switch) and asks again with the ETags.
        browser.dismissOverlay()
        browser.showContentBlocking()
        window.contentView?.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerFilterListsUpdateButton", in: window)
                                   as? NSButton)
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(button.isEnabled)
        press("aere.contentBlockerFilterListsUpdateButton", in: window)
        let asked = await waitUntil(timeout: 10) {
            self.list1.withLock(\.requests) == 2 && self.list2.withLock(\.requests) == 2
        }
        XCTAssertTrue(asked, "Update Now asks both sources again")
        XCTAssertEqual(list1.withLock(\.ifNoneMatch), ["\"v1\""], "…conditionally")
        XCTAssertEqual(list2.withLock(\.ifNoneMatch), ["\"p1\""])
        let settled = await waitUntil { services.filterLists.phase == .ready }
        XCTAssertTrue(settled)
        browser.dismissOverlay()

        // Settings shows the same switch, on.
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let settings = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.animationBehavior = .none
        settings.contentView = pane
        settings.orderBack(nil)
        defer { settings.orderOut(nil) }
        XCTAssertTrue(try toggle("aere.settings.filterListsToggle", in: settings).isOn)
    }

    // MARK: 150 000 filters

    private func bl_A150000FilterListIsShardedUnderWebKitsLimitAndTheAppStaysResponsive() async throws {
        let window = launch()
        registerLists()
        registerPage()
        serve(list1, Self.easyListV1, etag: "\"v1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        let services = try services()
        let browser = try browser
        let manager = services.filterLists
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        let tab = browser.openTab(url: fixtureURL("/bl/page"))
        var results = try await self.results(of: tab)
        XCTAssertEqual(results["image"], "blocked")

        // 149 000 network filters of three shapes, 1 000 cosmetic ones, and one rule the page can see.
        var lines = ["[Adblock Plus 2.0]", "! Title: Generated"]
        lines.reserveCapacity(150_010)
        for index in 0..<149_000 {
            switch index % 3 {
            case 0: lines.append("||h\(index).example^")
            case 1: lines.append("/p\(index)/ad.js$script,third-party")
            default: lines.append("/q\(index)_banner.gif$image,domain=s\(index).com")
            }
        }
        for index in 0..<1_000 { lines.append("##.generated-ad-\(index)") }
        lines.append("/bl/huge-last.png")
        serve(list1, lines.joined(separator: "\n"), etag: "\"huge\"", lastModified: nil)

        // Measure the main thread while the update downloads, converts and compiles.
        let heartbeat = Heartbeat()
        heartbeat.start()
        let start = Date()
        manager.checkForUpdates(force: true)
        let compiling = await waitUntil(timeout: 30) { manager.phase == .compiling }
        XCTAssertTrue(compiling)
        // Atomic: while the new shards compile, the old rules still block.
        results = try await self.results(of: tab, reload: true)
        let stillCompiling = manager.phase == .compiling
        print("BLOCKLIST-ATOMIC: page loaded while the new shards compiled = \(stillCompiling)")
        if stillCompiling {
            XCTAssertEqual(results["image"], "blocked", "The old rules stay active while the new ones compile")
            XCTAssertEqual(results["huge"], "loaded")
        }
        let done = await waitForActiveLists(services, timeout: 120)
        let elapsed = Date().timeIntervalSince(start)
        heartbeat.stop()
        XCTAssertTrue(done, "The 150 000-filter list compiles (errors \(manager.errors), \(services.filterListsError ?? "-"))")
        let plan = try XCTUnwrap(manager.plan)
        XCTAssertEqual(plan.filters, 150_002, "150 001 generated + 1 EasyPrivacy")
        XCTAssertTrue(plan.shards.allSatisfy { $0.count < FilterListConverter.maxRulesPerShard })
        XCTAssertGreaterThanOrEqual(plan.shards.count, 4, "149 000 network rules need 3 shards, plus cosmetic")
        print("BLOCKLIST-150K: filters \(plan.filters), rules \(plan.ruleCount), shards \(plan.shards.count), "
              + "convert \(String(format: "%.2f", manager.lastConversionSeconds)) s, compile "
              + "\(String(format: "%.2f", services.lastFilterCompileSeconds)) s, total \(String(format: "%.2f", elapsed)) s, "
              + "max main-thread gap \(String(format: "%.3f", heartbeat.maxGap)) s")
        XCTAssertLessThan(heartbeat.maxGap, 0.5, "The main thread never stalls for long")

        results = try await self.results(of: tab, reload: true)
        XCTAssertEqual(results["huge"], "blocked", "A rule in the last shard applies")
        XCTAssertEqual(results["image"], "loaded", "The replaced list's rules are gone")
        XCTAssertEqual(results["privacy"], "blocked")
        try runCommand("content blocking", in: browser)
        let status = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerFilterListsStatus", in: window) as? NSTextField)
        XCTAssertTrue(status.stringValue.contains("150,002 filters"), status.stringValue)
        saveSnapshot(window: window, "m9-blocklists-150k")
    }

    // MARK: - From BoostsSmokeE2ETests

    // M6 / F4.3 Boosts: per-origin CSS + JS saved from the in-window editor apply live and again on reload, run in
    // the `aere-boosts` world (the page can't see Boost globals, the Boost can't see page globals), stay on their
    // origin (127.0.0.1 vs localhost), switch off/on and delete cleanly, survive malformed JS, and Zap hides a
    // clicked element for good. Aere's own page script survives every user-script rebuild.

    private let boostCSS = "#computed-bg { background-color: rgb(1, 2, 3); }"

    private let boostJS = """
    const marker = document.getElementById('boost-marker');
    marker.dataset.boosted = 'yes';
    marker.textContent = 'Boosted Text';
    document.getElementById('secret-out').textContent = typeof window.pageSecret;
    window.boostOnly = 1;
    """

    // MARK: Helpers

    /// XCTAssertEqual's arguments are autoclosures, which can't `await`; these take plain values.
    private func assertEqual<T: Equatable>(_ value: T?, _ expected: T?, _ message: String = "",
                                           file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(value, expected, message, file: file, line: line)
    }

    private func assertNotEqual<T: Equatable>(_ value: T?, _ other: T?, _ message: String = "",
                                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotEqual(value, other, message, file: file, line: line)
    }

    private func pageValue(_ script: String, in tab: BrowserTabHandle) async throws -> Any? {
        try await driver.evaluateJavaScript(script, in: webView(of: tab))
    }

    private func boostWorldValue(_ script: String, in tab: BrowserTabHandle) async throws -> Any? {
        try await webView(of: tab).evaluateJavaScript(script, in: nil, contentWorld: BoostScripts.world)
    }

    private func background(of tab: BrowserTabHandle) async throws -> String? {
        try await pageValue("getComputedStyle(document.getElementById('computed-bg')).backgroundColor", in: tab) as? String
    }

    private func marker(of tab: BrowserTabHandle) async throws -> String? {
        try await pageValue("document.getElementById('boost-marker').dataset.boosted", in: tab) as? String
    }

    private func openTarget(secondary: Bool = false) async throws -> BrowserTabHandle {
        let tab = try browser.openTab(url: fixtureURL("/boost-target", secondary: secondary))
        let loaded = await waitForLoad(of: tab, title: "Touch-up Target")
        XCTAssertTrue(loaded)
        return tab
    }

    private func reloadAndWait(_ tab: BrowserTabHandle) async throws {
        let token = try await loadToken(of: tab)
        tab.reload()
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard !tab.state.isLoading, let now = try? await self.loadToken(of: tab) else { return false }
            guard now != token else { return false }
            return (try? await self.text("#page-script-ran", in: tab)) == "yes"
        }
        XCTAssertTrue(reloaded, "The page reloads")
    }

    /// Opens the editor from the page's right-click "Boost This Site…" (2026-12-09: the bolt left the address pill).
    private func openEditor(in window: NSWindow) throws {
        XCTAssertNil(driver.findView(identifier: "aere.boostsButton", in: window), "The bolt left the pill")
        let browser = try browser
        let tab = try XCTUnwrap(browser.selectedTab)
        try choosePageMenuItem("aere.menu.boostSite", for: tab, in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.boostsEditor", in: window), "The Touch-up editor opens")
    }

    private func saveBoost(css: String, js: String, in window: NSWindow) throws {
        try openEditor(in: window)
        driver.typeText(css, into: try textField("aere.boostsCSSInput", in: window))
        driver.typeText(js, into: try textField("aere.boostsJSInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsSaveButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.boostsEditor", in: window), "Save closes the editor")
    }

    // MARK: Tests

    private func bst_BoostAppliesLiveAndOnReloadInItsOwnWorldAndTogglesOff() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let services = try XCTUnwrap(app.contentServices)
        let tab = try await openTarget()
        assertEqual(try await marker(of: tab), "no")

        // Write the Boost in the editor (snapshot with both fields filled), then save.
        try openEditor(in: window)
        driver.typeText(boostCSS, into: try textField("aere.boostsCSSInput", in: window))
        driver.typeText(boostJS, into: try textField("aere.boostsJSInput", in: window))
        XCTAssertTrue(try toggle("aere.boostsToggle", in: window).isOn)
        XCTAssertTrue(try XCTUnwrap(driver.findView(identifier: "aere.boostsDeleteButton", in: window)).isHidden,
                      "Nothing to delete yet")
        saveSnapshot(window: window, "m6-boosts-editor")
        let rebuilds = services.userScriptRebuilds
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsSaveButton", in: window))

        // Live: no reload needed.
        let live = await waitUntilAsync(timeout: 5) {
            let marker = try? await self.marker(of: tab)
            let background = try? await self.background(of: tab)
            return marker == "yes" && background == "rgb(1, 2, 3)"
        }
        XCTAssertTrue(live, "The Touch-up applies to the open page")
        XCTAssertGreaterThan(services.userScriptRebuilds, rebuilds, "The user scripts were rebuilt")

        // World isolation, both ways.
        assertEqual(try await text("#secret-out", in: tab), "undefined", "A Touch-up can't see page globals")
        assertEqual(try await pageValue("typeof window.boostOnly", in: tab) as? String, "undefined",
                       "The page can't see Touch-up globals")
        assertEqual(try await boostWorldValue("typeof window.boostOnly", in: tab) as? String, "number")

        // Reload: the user scripts do it again (CSS at document start, JS at document end).
        try await reloadAndWait(tab)
        assertEqual(try await marker(of: tab), "yes")
        assertEqual(try await background(of: tab), "rgb(1, 2, 3)")
        assertEqual(try await text("#secret-out", in: tab), "undefined")
        assertEqual(try await text("#page-script-ran", in: tab), "yes", "The page's own script still runs")
        // Aere's own page script (rebuilt alongside the Boosts) still runs in the "aere" world.
        var installed: Any?
        (tab as? WebKitTab)?.callInAereWorld("return window.__aereInstalled === true") { installed = $0 }
        let answered = await waitUntil { installed != nil }
        XCTAssertTrue(answered)
        XCTAssertEqual(installed as? Bool, true, "AerePageScript survives the rebuild")

        // Stored.
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let store = try XCTUnwrap(app.store)
        let storedSaved = await waitUntilAsync {
            await store.storedBoosts().contains { $0.origin == origin && $0.css == self.boostCSS && $0.isEnabled }
        }
        XCTAssertTrue(storedSaved, "Saved to the boosts table")

        // Toggle off in the editor: the style goes away live, and a reload runs nothing.
        try openEditor(in: window)
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.boostsDeleteButton", in: window)).isHidden)
        XCTAssertEqual(try textField("aere.boostsCSSInput", in: window).stringValue, boostCSS, "The editor shows the Touch-up")
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsToggle", in: window))
        XCTAssertFalse(try toggle("aere.boostsToggle", in: window).isOn)
        let styleGone = await waitUntilAsync { (try? await self.background(of: tab)) != "rgb(1, 2, 3)" }
        XCTAssertTrue(styleGone, "Switching off removes the CSS live")
        browser.dismissOverlay()
        try await reloadAndWait(tab)
        assertEqual(try await marker(of: tab), "no", "Off: the JS no longer runs")
        assertNotEqual(try await background(of: tab), "rgb(1, 2, 3)")
        let storedOff = await waitUntilAsync { await store.storedBoosts().first { $0.origin == origin }?.isEnabled == false }
        XCTAssertTrue(storedOff)

        // And back on.
        try openEditor(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsToggle", in: window))
        browser.dismissOverlay()
        try await reloadAndWait(tab)
        assertEqual(try await marker(of: tab), "yes")
        assertEqual(try await background(of: tab), "rgb(1, 2, 3)")
    }

    private func bst_BoostsStayOnTheirOriginDeleteCleanlyAndSurviveMalformedJS() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let window = try mainWindow(of: browser)
        let primary = try await openTarget()
        try saveBoost(css: boostCSS, js: boostJS, in: window)
        let applied = await waitUntilAsync { (try? await self.marker(of: primary)) == "yes" }
        XCTAssertTrue(applied)

        // localhost is a different origin from 127.0.0.1: nothing runs there.
        let secondary = try await openTarget(secondary: true)
        assertEqual(try await marker(of: secondary), "no", "127.0.0.1's Touch-up doesn't run on localhost")
        assertNotEqual(try await background(of: secondary), "rgb(1, 2, 3)")

        // A second Boost, for localhost: CSS only.
        try saveBoost(css: "#computed-bg { background-color: rgb(4, 5, 6); }", js: "", in: window)
        let secondApplied = await waitUntilAsync { (try? await self.background(of: secondary)) == "rgb(4, 5, 6)" }
        XCTAssertTrue(secondApplied)
        assertEqual(try await marker(of: secondary), "no")
        let profileID = browser.currentSpace.profileID
        XCTAssertEqual(workspace.boosts.boosts(for: profileID).count, 2)

        // Delete the 127.0.0.1 Boost: gone there (live and on reload), localhost's stays.
        browser.selectTab(id: primary.id)
        try openEditor(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsDeleteButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.boostsEditor", in: window))
        let removedLive = await waitUntilAsync { (try? await self.background(of: primary)) != "rgb(1, 2, 3)" }
        XCTAssertTrue(removedLive)
        try await reloadAndWait(primary)
        assertEqual(try await marker(of: primary), "no")
        XCTAssertEqual(workspace.boosts.boosts(for: profileID).map(\.origin),
                       [try XCTUnwrap(Workspace.origin(of: fixtureURL("/", secondary: true)))])
        try await reloadAndWait(secondary)
        assertEqual(try await background(of: secondary), "rgb(4, 5, 6)", "The other Touch-up is untouched")
        let store = try XCTUnwrap(app.store)
        let storedOne = await waitUntilAsync { await store.storedBoosts().count == 1 }
        XCTAssertTrue(storedOne, "Deleted from the boosts table")

        // Malformed JS (a syntax error): the page still loads and runs its own script, the CSS still applies.
        browser.selectTab(id: primary.id)
        try saveBoost(css: boostCSS, js: "this is not javascript {{{", in: window)
        try await reloadAndWait(primary)
        XCTAssertEqual(primary.state.title, "Touch-up Target")
        assertEqual(try await text("#page-script-ran", in: primary), "yes")
        assertEqual(try await background(of: primary), "rgb(1, 2, 3)", "The CSS is a separate script")
        assertEqual(try await marker(of: primary), "no")

        // A runtime error is caught after the lines before it ran.
        try saveBoost(css: boostCSS, js: "document.getElementById('boost-marker').dataset.boosted = 'yes';\nnull.boom();",
                      in: window)
        try await reloadAndWait(primary)
        assertEqual(try await marker(of: primary), "yes")
        assertEqual(try await text("#page-script-ran", in: primary), "yes")
    }

    private func bst_ZapHidesTheClickedElementForGood() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        let tab = try await openTarget()
        let webView = try webView(of: tab)

        try openEditor(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.boostsZapButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.boostsEditor", in: window), "Zap closes the editor")
        // The picker is listening once its highlight style is in the page.
        let picking = await waitUntilAsync {
            (try? await self.pageValue(
                "Array.from(document.querySelectorAll('style')).some(s => s.textContent.includes('aere-zap-hover'))",
                in: tab)) as? Bool == true
        }
        XCTAssertTrue(picking, "The picker starts")

        let center = try await pageValue("""
            (() => { const r = document.getElementById('zap-me').getBoundingClientRect();
                     return [r.left + r.width / 2, r.top + r.height / 2]; })()
            """, in: tab) as? [Double]
        let point = try XCTUnwrap(center)
        driver.clickDirectly(webView, at: webView.convert(NSPoint(x: point[0], y: point[1]), to: nil))

        let hidden = await waitUntilAsync {
            (try? await self.pageValue("getComputedStyle(document.getElementById('zap-me')).display", in: tab)) as? String
                == "none"
        }
        XCTAssertTrue(hidden, "The zapped element is hidden live")
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let workspace = try XCTUnwrap(app.workspace)
        let boost = try XCTUnwrap(workspace.boosts.boost(origin: origin, profileID: browser.currentSpace.profileID))
        XCTAssertTrue(boost.css.contains("#zap-me { display: none !important; }"), "Zap writes a CSS rule: \(boost.css)")
        assertEqual(try await text("#page-script-ran", in: tab), "yes")
        saveSnapshot(window: window, "m6-boosts-zapped")

        try await reloadAndWait(tab)
        let display = try await pageValue("getComputedStyle(document.getElementById('zap-me')).display", in: tab) as? String
        XCTAssertEqual(display, "none", "Still hidden after a reload")
        assertEqual(try await text("#boost-heading", in: tab), "Touch-up Target", "Only the clicked element went")
    }

    // MARK: - From AdversarialLimitsE2ETests

    // M7 Tier 5: size limits. 1 MB Boosts, 10 000 Air Traffic Control rules, catastrophic-backtracking regexes, and
    // extension archives built to hurt: `../` and absolute entry names, symbolic links, zip bombs and entries that
    // lie about their size. Times are measured and printed as `M7-METRIC` lines.

    private var scratch: URL!

    // MARK: Boosts

    private func lim_MegabyteBoostsApplyAndPersist() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID)
        let browser = try browser
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let profileID = browser.currentSpace.profileID
        var css = ""
        for i in 0..<40_000 { css += ".unused-\(i) { color: red; }\n" }
        css += "#computed-bg { background-color: rgb(1, 2, 3); }"
        let js = "/*" + String(repeating: "p", count: 1_048_576) + "*/\n"
            + "document.getElementById('boost-marker').dataset.boosted = 'yes';"
        XCTAssertGreaterThan(css.utf8.count, 1_000_000)
        XCTAssertGreaterThan(js.utf8.count, 1_048_576)

        let start = Date()
        browser.workspace.boosts.save(origin: origin, profileID: profileID, css: css, js: js)
        let saveTime = Date().timeIntervalSince(start)
        let tab = browser.openTab(url: fixtureURL("/boost-target"))
        let loaded = await waitForLoad(of: tab, title: "Touch-up Target")
        XCTAssertTrue(loaded)
        let loadTime = Date().timeIntervalSince(start) - saveTime
        print("M7-METRIC boost1MB save=\(String(format: "%.3f", saveTime))s load=\(String(format: "%.3f", loadTime))s")
        XCTAssertLessThan(saveTime, 0.5, "Saving doesn't stall the main thread")
        let applied = await waitUntilAsync {
            (try? await self.driver.evaluateJavaScript("document.getElementById('boost-marker').dataset.boosted",
                                                        in: self.webView(of: tab))) as? String == "yes"
        }
        XCTAssertTrue(applied, "The 1 MB script ran")
        let background = try await driver.evaluateJavaScript(
            "getComputedStyle(document.getElementById('computed-bg')).backgroundColor", in: webView(of: tab)) as? String
        XCTAssertEqual(background, "rgb(1, 2, 3)", "The 1 MB style sheet applied")

        // Saved whole.
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID)
        let saved = try XCTUnwrap(try self.browser.workspace.boosts.boost(origin: origin, profileID: profileID))
        XCTAssertEqual(saved.css.utf8.count, css.utf8.count)
        XCTAssertEqual(saved.js.utf8.count, js.utf8.count)
    }

}

/// Records the longest gap between main-thread timer ticks (a stalled main thread delays them).
@MainActor
final class Heartbeat {
    private var timer: Timer?
    private var last = Date()
    private(set) var maxGap: TimeInterval = 0

    func start() {
        last = Date()
        let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                self.maxGap = max(self.maxGap, now.timeIntervalSince(self.last))
                self.last = now
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

private extension WKContentRuleListStore {
    func availableIdentifiers() async -> [String] {
        await withCheckedContinuation { continuation in
            getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0 ?? []) }
        }
    }
}
