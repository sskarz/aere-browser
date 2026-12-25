@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Per-site auto-play (privacy round 2026-12-10), the way a user meets it.
///
/// User story: open a page whose video starts by itself with sound. By default (Safari's "Stop Media with Sound")
/// it doesn't start, a muted one does. The user opens Site Settings, picks "Allow All Auto-Play": the page reloads and
/// plays. They quit and reopen: still allowed. "Never Auto-Play" holds back even the muted video. A private window's
/// answer is not saved and another profile's page keeps the default.
@MainActor
final class SiteAutoplayE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AereSettings.shared.autoplayDefault = .allow
        try super.tearDownWithError()
    }

    private func registerPages() {
        let page = """
        <!doctype html><html><head><meta charset="utf-8"><title>Autoplay</title></head><body>
        <video id="audible" src="/media/sample.mp4" autoplay loop playsinline width="160" height="120"></video>
        <video id="muted" src="/media/sample.mp4" autoplay muted loop playsinline width="160" height="120"></video>
        <div id="load-token"></div><script>document.getElementById('load-token').textContent = String(Math.random());</script>
        </body></html>
        """
        fixtureServer.registerRoute("/sm/autoplay") { _ in .html(page) }
    }

    /// `[audible paused, muted paused]` once both videos have metadata and had time to start.
    private func pausedStates(of tab: BrowserTabHandle, settle: Duration = .milliseconds(1500), line: UInt = #line) async throws -> [Bool] {
        let ready = await waitUntilAsync(timeout: 10) {
            let value = try? await self.js("[...document.querySelectorAll('video')].every(v => v.readyState >= 2)", in: tab)
            return value as? Bool == true
        }
        XCTAssertTrue(ready, "Both videos loaded (called from line \(line))")
        try await Task.sleep(for: settle)
        let result = try await js("[...document.querySelectorAll('video')].map(v => v.paused)", in: tab) as? [Bool]
        return try XCTUnwrap(result)
    }

    private func openSiteSettings(of controller: BrowserWindowController) async throws -> NSWindow {
        let window = try XCTUnwrap(controller.window)
        controller.showSiteSettings()
        let shown = await waitUntil { self.driver.findView(identifier: "aere.sitePrivacy.autoplay", in: window) != nil }
        XCTAssertTrue(shown, "The Site Settings card shows the auto-play picker")
        return window
    }

    /// Picks a policy in the card the way a user does and waits for the page's reload.
    private func pick(_ policy: AutoplayPolicy, in controller: BrowserWindowController, tab: BrowserTabHandle) async throws {
        let token = try await loadToken(of: tab)
        let window = try await openSiteSettings(of: controller)
        try choose("aere.sitePrivacy.autoplay.\(policy.rawValue)", inPicker: "aere.sitePrivacy.autoplay", in: window)
        controller.dismissOverlay()
        let reloaded = await waitUntilAsync(timeout: 10) {
            guard !tab.state.isLoading, let now = try? await self.loadToken(of: tab) else { return false }
            return now != token
        }
        XCTAssertTrue(reloaded, "Changing the auto-play answer reloads the page, as Safari does")
    }

    func testAutoplayFollowsTheSiteAnswerReloadsAndSurvivesARelaunch() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        AereSettings.shared.autoplayDefault = .blockAudio
        XCTAssertTrue(AutoplayApplier.isPrivateAPIAvailable, "WebKit's per-navigation auto-play policy is there")
        let url = fixtureURL("/sm/autoplay")
        let otherSite = fixtureURL("/sm/autoplay", secondary: true)

        // Default "Stop Media with Sound": the muted video plays, the one with sound waits.
        var tab = try await openTabAndWait(url)
        var states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [true, false], "Sound waits for the user, the muted video plays")

        // Allow All, from the card: the page reloads and both play; the other site keeps the default.
        try await pick(.allow, in: try browser, tab: tab)
        states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [false, false], "Allow All Auto-Play: the video with sound starts")
        let other = try await openTabAndWait(otherSite)
        let otherStates = try await pausedStates(of: other)
        XCTAssertEqual(otherStates, [true, false], "Another site (another origin) keeps the default")
        let card = try await openSiteSettings(of: try browser)
        XCTAssertEqual(driver.findView(identifier: "aere.sitePrivacy.autoplay", in: card)?.accessibilityValue() as? String, "blockAudio")
        try browser.dismissOverlay()

        // Relaunch: the answer is kept.
        try XCTUnwrap(try workspace.store).flush()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        AereSettings.shared.autoplayDefault = .blockAudio
        tab = try await openTabAndWait(url)
        states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [false, false], "Allow All survives a relaunch")

        // Never Auto-Play holds back even the muted video; choosing the default again forgets the answer.
        try await pick(.block, in: try browser, tab: tab)
        states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [true, true], "Never Auto-Play")
        try await pick(.blockAudio, in: try browser, tab: tab)
        states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [true, false])
        let site = try XCTUnwrap(PrivacySiteSettings.siteKey(for: url))
        let profileID = tab.profile.id
        let remembered = try XCTUnwrap(PrivacySiteSettings.current).sites(with: .autoplay, profileID: profileID)
        XCTAssertNil(remembered[site], "The default isn't stored as an answer")

        // Global "Allow All" lets a site without an answer play with sound, "Never" stops everything.
        AereSettings.shared.autoplayDefault = .allow
        let globalAllow = try await openTabAndWait(url)
        let globalStates = try await pausedStates(of: globalAllow)
        XCTAssertEqual(globalStates, [false, false])
        AereSettings.shared.autoplayDefault = .block
        try browser.selectTab(id: tab.id)
        tab.reload()
        _ = await waitForLoad(of: tab)
        let neverStates = try await pausedStates(of: tab)
        XCTAssertEqual(neverStates, [true, true], "The default \"Never\" applies to a site without an answer")
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
    }

    /// A private window's answer isn't stored and doesn't reach the normal window; another profile keeps the default.
    func testPrivateAnswersAreNotStoredAndProfilesAreSeparate() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPages()
        AereSettings.shared.autoplayDefault = .blockAudio
        let url = fixtureURL("/sm/autoplay")
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let site = try XCTUnwrap(PrivacySiteSettings.siteKey(for: url))

        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateTab = incognito.openTab(url: url)
        _ = await waitForLoad(of: privateTab, title: "Autoplay")
        try await pick(.allow, in: incognito, tab: privateTab)
        let privateStates = try await pausedStates(of: privateTab)
        XCTAssertEqual(privateStates, [false, false], "Allowed in the private window")
        let privateProfile = privateTab.profile.id
        XCTAssertEqual(settings.sites(with: .autoplay, profileID: privateProfile)[site], .text("allow"))
        let store = try XCTUnwrap(try workspace.store)
        store.flush()
        let stored = await store.storedPrivacySiteSettings()
        XCTAssertFalse(stored.contains { $0.profileID == privateProfile }, "An incognito answer never reaches the database")
        incognito.window?.close()

        // The normal window's page for the same site still follows the default.
        let normal = try await openTabAndWait(url)
        let normalStates = try await pausedStates(of: normal)
        XCTAssertEqual(normalStates, [true, false], "The normal profile is unaffected")

        // Another profile has its own answers: allow here, the Work profile's page still waits.
        let browser = try self.browser
        let (work, workSpace) = try makeWorkSpace(in: browser)
        try await pick(.allow, in: browser, tab: normal)
        browser.switchToSpace(workSpace.id)
        let workTab = browser.openTab(url: url)
        _ = await waitForLoad(of: workTab, title: "Autoplay")
        XCTAssertEqual(workTab.profile.id, work.id)
        let workStates = try await pausedStates(of: workTab)
        XCTAssertEqual(workStates, [true, false], "Another profile keeps the default")
    }

    // MARK: Adversarial (QA)

    private func registerHostilePages() {
        registerPages()
        // A page that calls play() from script on load, with no user gesture, and again from a real click.
        let script = """
        <!doctype html><html><head><meta charset="utf-8"><title>ScriptPlay</title></head><body>
        <video id="audible" src="/media/sample.mp4" loop playsinline width="160" height="120"></video>
        <video id="muted" src="/media/sample.mp4" muted loop playsinline width="160" height="120"></video>
        <button id="go" style="width:120px;height:40px" onclick="document.getElementById('audible').play().then(function(){window.clicked='played'}, function(e){window.clicked=e.name})">go</button>
        <div id="load-token"></div><script>document.getElementById('load-token').textContent = String(Math.random());
        window.results = {};
        addEventListener('load', function () { ['audible', 'muted'].forEach(function (id) {
          document.getElementById(id).play().then(function () { results[id] = 'played'; }, function (e) { results[id] = e.name; }); }); });
        </script></body></html>
        """
        fixtureServer.registerRoute("/sm/script-play") { _ in .html(script) }
        // A top page with a cross-origin iframe holding the autoplaying videos; the frame reports to its parent.
        let frame = """
        <!doctype html><html><body>
        <video id="audible" src="/media/sample.mp4" autoplay loop playsinline width="120" height="90"></video>
        <video id="muted" src="/media/sample.mp4" autoplay muted loop playsinline width="120" height="90"></video>
        <script>
        // Counted from when both videos have loaded, as `pausedStates` does: on a busy Mac that can take over 2 s.
        (function report() {
          var videos = [...document.querySelectorAll('video')];
          if (!videos.every(function (v) { return v.readyState >= 2; })) { setTimeout(report, 50); return; }
          setTimeout(function () { parent.postMessage(JSON.stringify(videos.map(function (v) { return v.paused; })), '*'); }, 2000);
        })();
        </script>
        </body></html>
        """
        fixtureServer.registerRoute("/sm/frame-inner") { _ in .html(frame) }
        let inner = fixtureURL("/sm/frame-inner", secondary: true).absoluteString
        let host = """
        <!doctype html><html><head><meta charset="utf-8"><title>FrameHost</title></head><body>
        <iframe src="\(inner)" width="300" height="200"></iframe><div id="load-token"></div>
        <script>document.getElementById('load-token').textContent = String(Math.random());
        window.frameResult = null; addEventListener('message', function (e) { window.frameResult = e.data; });</script></body></html>
        """
        fixtureServer.registerRoute("/sm/frame-host") { _ in .html(host) }
    }

    /// A page's own script calling `play()` with no gesture is held back like the attribute; a real click lets it.
    func testScriptPlayWithoutAGestureIsBlockedAndAClickAllowsIt() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        AereSettings.shared.autoplayDefault = .blockAudio
        let tab = try await openTabAndWait(fixtureURL("/sm/script-play"))
        let settled = await waitUntilAsync(timeout: 10) {
            ((try? await self.js("Object.keys(results).length", in: tab)) as? Int) == 2
        }
        XCTAssertTrue(settled, "Both play() calls settled")
        var results = try await js("JSON.stringify(results)", in: tab) as? String
        let parsed = try JSONSerialization.jsonObject(with: Data((results ?? "{}").utf8)) as? [String: String]
        XCTAssertEqual(parsed?["audible"], "NotAllowedError", "Script play() with sound and no gesture is refused: \(results ?? "")")
        XCTAssertEqual(parsed?["muted"], "played", "A muted video may play")

        // A real click on the page is a gesture: the same call works.
        _ = await waitUntil { (try? self.webView(of: tab).window) != nil }
        let clicked = try await clickElement("#go", in: try webView(of: tab))
        XCTAssertTrue(clicked)
        let played = await waitUntilAsync(timeout: 5) { ((try? await self.js("window.clicked", in: tab)) as? String) == "played" }
        results = try await js("String(window.clicked)", in: tab) as? String
        XCTAssertTrue(played, "After a click play() works under Stop Media with Sound (got \(results ?? "nil"))")

        // Never Auto-Play: even the muted script play() is refused, the click still works.
        AereSettings.shared.autoplayDefault = .block
        tab.reload()
        _ = await waitForLoad(of: tab)
        let again = await waitUntilAsync(timeout: 10) { ((try? await self.js("Object.keys(results).length", in: tab)) as? Int) == 2 }
        XCTAssertTrue(again)
        let never = try await js("JSON.stringify(results)", in: tab) as? String
        let neverParsed = try JSONSerialization.jsonObject(with: Data((never ?? "{}").utf8)) as? [String: String]
        XCTAssertEqual(neverParsed?["muted"], "NotAllowedError", "Never Auto-Play refuses the muted one too: \(never ?? "")")
        let clickedAgain = try await clickElement("#go", in: try webView(of: tab))
        XCTAssertTrue(clickedAgain)
        let playedAgain = await waitUntilAsync(timeout: 5) { ((try? await self.js("window.clicked", in: tab)) as? String) == "played" }
        XCTAssertTrue(playedAgain, "A click still plays under Never Auto-Play")
    }

    /// A cross-origin iframe follows the TOP site's answer, not its own origin's.
    func testCrossOriginFrameFollowsTheTopSite() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        AereSettings.shared.autoplayDefault = .blockAudio
        let hostURL = fixtureURL("/sm/frame-host")
        let frameURL = fixtureURL("/sm/frame-inner", secondary: true)
        let tab = try await openTabAndWait(hostURL)
        func frameStates() async throws -> String? {
            let got = await waitUntilAsync(timeout: 12) { ((try? await self.js("String(window.frameResult)", in: tab)) as? String) != "null" }
            XCTAssertTrue(got, "The frame reported")
            return try await js("String(window.frameResult)", in: tab) as? String
        }
        var states = try await frameStates()
        XCTAssertEqual(states, "[true,false]", "Top site on the default: the frame's sound waits")

        // The frame's own site allows everything: the top site decides, so nothing changes (and no reload).
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let token = try await loadToken(of: tab)
        settings.setAutoplay(.allow, profile: tab.profile, url: frameURL)
        try await Task.sleep(for: .milliseconds(400))
        let sameToken = try await loadToken(of: tab)
        XCTAssertEqual(sameToken, token, "An answer for the frame's site doesn't reload the top page")
        tab.reload()
        _ = await waitForLoad(of: tab, title: "FrameHost")
        states = try await frameStates()
        XCTAssertEqual(states, "[true,false]", "The frame's own site answer is not used")

        // The top site allows: the frame plays with sound; the top site never: nothing plays.
        settings.setAutoplay(.allow, profile: tab.profile, url: hostURL)
        _ = await waitForLoad(of: tab, title: "FrameHost")
        states = try await frameStates()
        XCTAssertEqual(states, "[false,false]", "The top site's Allow reaches the frame")
        settings.setAutoplay(.block, profile: tab.profile, url: hostURL)
        _ = await waitForLoad(of: tab, title: "FrameHost")
        states = try await frameStates()
        XCTAssertEqual(states, "[true,true]")
    }

    /// The policy follows the destination on every navigation, back / forward and a woken tab; rapid changes reload
    /// only the tabs of that site and profile, once per real change.
    func testNavigationBackForwardHibernationAndRapidChanges() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerHostilePages()
        AereSettings.shared.autoplayDefault = .blockAudio
        let urlA = fixtureURL("/sm/autoplay")
        let urlB = fixtureURL("/sm/autoplay", secondary: true)
        let settings = try XCTUnwrap(PrivacySiteSettings.current)
        let tab = try await openTabAndWait(urlA)
        let browser = try self.browser
        settings.setAutoplay(.allow, profile: tab.profile, url: urlA)
        settings.setAutoplay(.block, profile: tab.profile, url: urlB)
        _ = await waitForLoad(of: tab)
        var states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [false, false], "Allow site")

        // Allow site → Never site in the same tab → back → forward: the policy follows the destination each time.
        _ = try await js("location.href = '\(urlB.absoluteString)'; 0", in: tab)
        let atB = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        XCTAssertTrue(atB)
        states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [true, true], "Never site")
        tab.goBack()
        let backAtA = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        XCTAssertTrue(backAtA)
        let backStates = try await pausedStates(of: tab)
        XCTAssertEqual(backStates, [false, false], "Back to the Allow site plays again")
        tab.goForward()
        let fwdAtB = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlB.host && !tab.state.isLoading }
        XCTAssertTrue(fwdAtB)
        let fwdStates = try await pausedStates(of: tab)
        XCTAssertEqual(fwdStates, [true, true], "Forward to the Never site holds everything back")

        // A hibernated tab wakes with its site's answer.
        tab.goBack()
        _ = await waitUntilAsync(timeout: 10) { tab.state.url?.host == urlA.host && !tab.state.isLoading }
        let web = try XCTUnwrap(tab as? WebKitTab)
        web.hibernate()
        XCTAssertNil(web.webView)
        web.wake()
        _ = await waitForLoad(of: tab)
        let wokeStates = try await pausedStates(of: tab)
        XCTAssertEqual(wokeStates, [false, false], "A woken tab uses its site's answer")

        // Rapid changes: 4 real changes, 1 repeat. Only this site's tab reloads; another origin and another profile don't.
        let other = try await openTabAndWait(urlB)
        let (work, workSpace) = try makeWorkSpace(in: browser)
        let firstSpace = browser.currentSpace.id
        browser.switchToSpace(workSpace.id)
        let workTab = browser.openTab(url: urlA)
        _ = await waitForLoad(of: workTab, title: "Autoplay")
        XCTAssertEqual(workTab.profile.id, work.id)
        let otherToken = try await loadToken(of: other)
        let workToken = try await loadToken(of: workTab)
        let before = SiteMediaCoordinator.shared.autoplayReloads
        browser.switchToSpace(firstSpace)
        browser.selectTab(id: tab.id)
        for policy: AutoplayPolicy? in [.block, .blockAudio, .allow, nil, nil] {
            settings.setAutoplay(policy, profile: tab.profile, url: urlA)
        }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(SiteMediaCoordinator.shared.autoplayReloads - before, 4, "One reload per real change, none for a repeat")
        let otherAfter = try await loadToken(of: other)
        let workAfter = try await loadToken(of: workTab)
        XCTAssertEqual(otherAfter, otherToken, "Another site isn't reloaded")
        XCTAssertEqual(workAfter, workToken, "Another profile's tab on the same address isn't reloaded")
        try await Task.sleep(for: .milliseconds(500))
        _ = await waitUntil { !tab.state.isLoading }
        states = try await pausedStates(of: tab)
        XCTAssertEqual(states, [true, false], "The last answer (none: the default) wins")
    }
}
