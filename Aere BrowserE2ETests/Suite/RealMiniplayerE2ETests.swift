@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Fix round 2026-12-08, #910–#929; PiP build 2026-12-08, #964–#969) The floating miniplayer on real YouTube and
/// Vimeo pages: WebKit's video-only presentation in Aere's panel (the crop lens + style sheet only as the fallback).
/// **Opt-in, read-only.**
///
///     tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/RealMiniplayerE2ETests"
///
/// Without `AERE_REAL_SITES=1` every test skips. Rules (as RealSitesE2ETests): one page load, no sign-in, no consent
/// banner accepted (a consent wall is a skip), the page's audio muted at the WebKit level so nothing is heard, only
/// the player's own play button pressed when autoplay is held back. The test reads the page from the page world
/// (that is the test, not Aere) and prints `MINIPLAYER-REAL` lines.
@MainActor
final class RealMiniplayerE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
    }

    override func tearDownWithError() throws {
        // (#918) The blend run sets the motion hooks; a failed assertion skips its `defer`.
        AereMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AutoPictureInPicture.useNativePiP = false
        try super.tearDownWithError()
    }

    /// A site under test: where its player, video and a control are, and what starts it.
    struct Site {
        var name: String
        var url: String
        var player: String
        var video: String
        var controls: String
        var playButtons: String
        /// Words in the page title / address that mean a wall, not the page (a skip, never accepted or signed in to).
        var wallHints: [String]
    }

    static let youTube = Site(
        name: "youtube", url: "https://www.youtube.com/watch?v=aqz-KE-bpKQ", player: "#movie_player",
        video: "#movie_player video", controls: ".ytp-chrome-bottom", playButtons: ".ytp-large-play-button, .ytp-play-button",
        wallHints: ["consent.", "before you continue"])
    static let vimeo = Site(
        name: "vimeo", url: "https://vimeo.com/76979871", player: "div.player, [data-player], .vp-video-wrapper",
        video: "video", controls: ".vp-controls, .vp-controls-wrapper, [class*=\"controls\"]",
        playButtons: "button[aria-label=\"Play\"], .vp-controls .play, .play-icon, [data-play-button]",
        wallHints: ["log_in", "just a moment", "attention required", "sign in"])

    /// A playing YouTube video pops out into the panel and keeps presenting frames there; the watch page's player
    /// (its box, the video's box, the control bar) is the same after Back to Tab as before the pop-out.
    func testYouTubeVideoPlaysInTheMiniplayerAndThePlayerIsIntactAfterReturn() async throws {
        try await runRealPopOut(Self.youTube, blend: false, hud: false)
    }

    /// The same on Vimeo's public staff-pick page (a different player: its own boxes, controls and churn).
    func testVimeoVideoPlaysInTheMiniplayerAndThePlayerIsIntactAfterReturn() async throws {
        try await runRealPopOut(Self.vimeo, blend: false, hud: false)
    }

    /// The real app's tab switch (a 0.1 s blend with the leaving page in a ghost, running on the real clock) on a
    /// real YouTube page, then the HUD's pause and play on the real player.
    func testYouTubeThroughTheRealTabBlendAndTheHUDPlayPause() async throws {
        try await runRealPopOut(Self.youTube, blend: true, hud: true)
    }

    private func runRealPopOut(_ site: Site, blend: Bool, hud: Bool, suggestions: Bool = false) async throws {
        continueAfterFailure = true // a diagnosis: report every difference, not only the first
        let tag = "\(site.name)\(blend ? "+blend" : "")"
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }
        let browser = try browser
        let auto = browser.autoPictureInPicture
        // A desktop-sized window, as the owner's: YouTube lays the watch page out in two columns from ~1,017 px, and
        // the old miniplayer's 960 px reference resize flipped it to one column (the test host's default pane, 830 px,
        // is one column already).
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            let size = NSSize(width: min(1500, screen.width - 40), height: min(940, screen.height - 40))
            window.setFrame(NSRect(origin: NSPoint(x: screen.minX + 20, y: screen.minY + 20), size: size), display: true)
            window.layoutIfNeeded()
        }
        let url = try XCTUnwrap(URL(string: site.url))
        let tab = browser.openTab(url: url)
        _ = await waitUntil(timeout: 5) { tab.isLoaded }
        (tab as? WebKitTab)?.setAudioMuted(true) // silent on this Mac; the element itself stays audible to WebKit
        let settled = await waitUntil(timeout: 45, pollIntervalMilliseconds: 200) {
            !tab.state.isLoading && !tab.state.title.isEmpty || tab.state.navigationFailure != nil
        }
        if let failure = tab.state.navigationFailure {
            throw XCTSkip("\(site.name) unreachable: \(failure.title) (\(failure.domain) \(failure.code))")
        }
        guard settled else { throw XCTSkip("\(site.name) didn't finish loading") }
        let address = tab.state.url?.absoluteString.lowercased() ?? ""
        let title = tab.state.title.lowercased()
        if let hint = site.wallHints.first(where: { address.contains($0) || title.contains($0) }) {
            throw XCTSkip("\(site.name) put up a wall (\"\(hint)\"; not accepted or signed in to by these tests): \(address)")
        }
        let web = try webView(of: tab)
        var playing = await waitUntil(timeout: 12) { tab.state.media?.isPlaying == true }
        if !playing {
            if (try? await clickElement(site.playButtons, in: web)) != nil {
                playing = await waitUntil(timeout: 15) { tab.state.media?.isPlaying == true }
            }
        }
        guard playing else { throw XCTSkip("The \(site.name) video didn't start (autoplay / consent / not in the main frame): \(tab.state.title)") }
        _ = await waitUntil(timeout: 8) { tab.state.media?.canAutoPictureInPicture == true }
        // "Playing" is the page's claim; a stream that is still buffering has `paused == false` and a clock stuck at 0.
        // Pop out only a video that moves, or the run measures the network, not the miniplayer.
        let moving = await waitUntilAsync(timeout: 30) { (try? await self.playerState(web, site))?.time ?? 0 > 1 }
        guard moving else { throw XCTSkip("The \(site.name) video claims to play but its clock doesn't move (buffering / blocked)") }
        try await Task.sleep(for: .seconds(2))

        var suggestionsOpen = false
        let suggestionsQuery = """
            (() => { const els = Array.from(document.querySelectorAll('.ytSearchboxComponentSuggestionsContainer, .sbdd_b, [role="listbox"]'));
              return els.some((e) => { const r = e.getBoundingClientRect(); return r.width > 50 && r.height > 30
                && getComputedStyle(e).visibility !== 'hidden' && getComputedStyle(e).display !== 'none'; }); })()
            """
        if suggestions {
            // YouTube's own search box: a real click, a generic word typed, never submitted.
            guard (try? await clickElement("input[name=\"search_query\"]", in: web)) == true else {
                throw XCTSkip("No \(site.name) search box found")
            }
            driver.typeKeys("webkit", in: window)
            suggestionsOpen = await waitUntilAsync(timeout: 6) {
                ((try? await self.evaluateJavaScript(suggestionsQuery, in: web)) as? Bool) == true
            }
            print("MINIPLAYER-REAL[\(tag)] suggestions open before the pop-out: \(suggestionsOpen)")
        }

        // Page-world instruments (the test's, not Aere's): presented frames and every attribute write on the video
        // or one of its ancestors, time-stamped, so the pop-out window can be compared with a quiet window of the
        // same length (the site's own churn — autohide classes, progress styles — is expected in both).
        _ = try await evaluateJavaScript("""
            (() => { const v = document.querySelector('\(site.video)'); window.__rt = { frames: 0 };
              if (v && v.requestVideoFrameCallback) { const tick = () => { __rt.frames++; v.requestVideoFrameCallback(tick); };
                v.requestVideoFrameCallback(tick); }
              window.__mo = { times: [], names: [] };
              new MutationObserver((records) => { for (const r of records) {
                if (r.target.nodeType === 1 && v && r.target.contains(v)) { __mo.times.push(performance.now());
                  __mo.names.push((r.target.id || r.target.tagName) + ':' + r.attributeName); } }
              }).observe(document.documentElement, { attributes: true, subtree: true });
              return 0; })()
            """, in: web)
        let paneSize = web.frame.size
        let before = try await playerState(web, site)
        print("MINIPLAYER-REAL[\(tag)] before \(before)")
        let windowLength = 3.5
        try await Task.sleep(for: .seconds(windowLength)) // the quiet window: no pop-out
        let popAt = try await pageClock(web)

        if blend {
            AereMotion.durationOverride = 0.1 // the real blend, on the real clock
        }
        let windowsBefore = MediaE2ETests.ownWindowNumbers()
        let popStarted = ProcessInfo.processInfo.systemUptime
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 10) { auto.miniplayer.isPresented }
        let popLatency = (ProcessInfo.processInfo.systemUptime - popStarted) * 1000
        XCTAssertTrue(presented, "The playing \(site.name) tab pops out (events: \(auto.events.suffix(2)))")
        AereMotion.durationOverride = nil
        let presentation = auto.miniplayer.presentation
        let panelViews = MediaE2ETests.descendants(of: try XCTUnwrap(auto.miniplayer.panel.contentView))
        let mode = try? await evaluateJavaScript("document.querySelector('\(site.video)').webkitPresentationMode", in: web) as? String
        let stillOpen = suggestions ? (((try? await evaluateJavaScript(suggestionsQuery, in: web)) as? Bool) == true) : false
        print("MINIPLAYER-REAL[\(tag)] presentation=\(presentation.rawValue) fallback=\(auto.miniplayer.lastFallbackReason ?? "none") " +
              "popOut=\(String(format: "%.0f", popLatency)) ms mode=\(mode ?? "-") suggestionsOpenInPage=\(stillOpen)")
        XCTAssertEqual(presentation, .videoOnly, "WebKit's video-only presentation (fallback reason: \(auto.miniplayer.lastFallbackReason ?? "none"))")
        try await Task.sleep(for: .seconds(1))
        let a = try await playerState(web, site)
        try await Task.sleep(for: .seconds(2))
        let b = try await playerState(web, site)
        let popEnd = try await pageClock(web)
        let quiet = try await mutationCount(web, from: popAt - windowLength * 1000, to: popAt)
        let popped = try await mutationCount(web, from: popAt, to: popEnd)
        print("MINIPLAYER-REAL[\(tag)] in-panel a=\(a) b=\(b) webViewFrame=\(web.frame.size) pane=\(paneSize) visibleRect=\(web.visibleRect)")
        print("MINIPLAYER-REAL[\(tag)] ancestor attribute writes: quiet window \(quiet.count) in \(windowLength) s, " +
              "pop-out window \(popped.count) in \(String(format: "%.1f", (popEnd - popAt) / 1000)) s; pop-out names \(popped.names.prefix(12))")
        // No inline style is ever written on the player's ancestors. With A Aere writes nothing to the page at all;
        // the site reacts to its video entering picture in picture (YouTube toggles `movie_player`'s classes 3–6
        // times), so the churn bound applies to the lens only.
        XCTAssertFalse(popped.names.contains { $0.hasSuffix(":style") },
                       "No inline style written on the player's ancestors: \(popped.names.prefix(12))")
        if presentation != .videoOnly {
            XCTAssertLessThanOrEqual(popped.count, quiet.count * 2 + 5,
                                     "The pop-out causes no attribute churn beyond the site's own: \(popped.names.prefix(12))")
        }
        XCTAssertEqual(web.frame.size, paneSize, "The page is not resized")
        XCTAssertGreaterThan(b.time, a.time + 1, "currentTime advances in the panel")
        XCTAssertFalse(b.paused, "Playing in the panel")
        XCTAssertEqual(b.innerWidth, before.innerWidth, "innerWidth unchanged while popped out")
        XCTAssertGreaterThan(b.video.width * b.video.height, 10_000, "The video keeps a real box in the page: \(b.video)")
        if presentation == .videoOnly {
            // Only the video: WebKit's container, no web view (nothing of the page, suggestions included, can show).
            XCTAssertFalse(panelViews.contains { $0 is WKWebView }, "No web view in the panel")
            XCTAssertTrue(panelViews.contains { NSStringFromClass(type(of: $0)) == "WebVideoViewContainer" },
                          "WebKit's video container is in the panel")
            XCTAssertEqual(mode, "picture-in-picture")
            XCTAssertFalse(web.window === auto.miniplayer.panel, "The page's web view stays out of the panel")
        } else {
            // The fallback lens: what it shows is the video.
            XCTAssertEqual(b.visibility, "visible")
            XCTAssertGreaterThanOrEqual(b.frames - a.frames, 15, "Frames are presented in the panel")
            let visible = web.visibleRect
            let zoom = web.pageZoom
            let videoPts = CGRect(x: b.video.minX * zoom, y: b.video.minY * zoom, width: b.video.width * zoom,
                                  height: b.video.height * zoom)
            XCTAssertGreaterThan(visible.intersection(videoPts).width * visible.intersection(videoPts).height,
                                 videoPts.width * videoPts.height * 0.9, "What the panel shows is the video: \(visible) vs \(videoPts)")
        }
        let extra = MediaE2ETests.ownWindowNumbers().subtracting(windowsBefore).subtracting([auto.miniplayer.panel.windowNumber])
        MediaE2ETests.describeWindows(MediaE2ETests.onScreen(extra), label: "REAL \(tag)")
        XCTAssertEqual(MediaE2ETests.onScreen(extra), [], "No window other than the panel appeared")
        MediaE2ETests.captureOwnWindowIfAllowed(auto.miniplayer.panel, label: "real-\(tag)")

        if hud {
            XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerPlayPauseButton", in: auto.miniplayer.panel))
            let paused = await waitUntilAsync(timeout: 5) { (try? await self.playerState(web, site))?.paused == true }
            XCTAssertTrue(paused, "HUD pause pauses the real player")
            let heldAt = try await playerState(web, site).time
            try await Task.sleep(for: .seconds(1))
            let held = try await playerState(web, site)
            XCTAssertEqual(held.time, heldAt, accuracy: 0.3, "The paused player stays paused (no resume behind the HUD's back)")
            XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerPlayPauseButton", in: auto.miniplayer.panel))
            let resumed = await waitUntilAsync(timeout: 5) { (try? await self.playerState(web, site))?.paused == false }
            XCTAssertTrue(resumed, "HUD play plays the real player")
            let r1 = try await playerState(web, site)
            try await Task.sleep(for: .seconds(1.5))
            let r2 = try await playerState(web, site)
            XCTAssertGreaterThan(r2.time, r1.time + 0.8, "It plays on after the HUD play")
            print("MINIPLAYER-REAL[\(tag)] HUD pause held at \(String(format: "%.2f", held.time)), resumed \(String(format: "%.2f", r1.time)) → \(String(format: "%.2f", r2.time))")
        }

        let returnStarted = ProcessInfo.processInfo.systemUptime
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: auto.miniplayer.panel))
        let back = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && web.window === window }
        XCTAssertTrue(back)
        let inline = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("document.querySelector('\(site.video)').webkitPresentationMode", in: web)) as? String) == "inline"
        }
        let panelGone = await waitUntil(timeout: 3) { !auto.miniplayer.panel.isVisible }
        let returnLatency = (ProcessInfo.processInfo.systemUptime - returnStarted) * 1000
        XCTAssertTrue(inline, "The video is inline again")
        XCTAssertTrue(panelGone)
        try await Task.sleep(for: .milliseconds(1500))
        let after = try await playerState(web, site)
        print("MINIPLAYER-REAL[\(tag)] return=\(String(format: "%.0f", returnLatency)) ms after \(after)")
        for (name, x, y) in [("player", before.player, after.player), ("video", before.video, after.video),
                             ("controls", before.controls, after.controls)] {
            XCTAssertTrue(Self.near(x, y, 2), "\(name) box changed across the round trip: \(x) → \(y)")
        }
        XCTAssertEqual(after.innerWidth, before.innerWidth)
        XCTAssertEqual(after.scrollY, before.scrollY, accuracy: 2)
        XCTAssertFalse(after.paused, "Still playing after Back to Tab")
        XCTAssertGreaterThan(after.time, b.time, "Time did not jump back")
        XCTAssertEqual(after.visibility, "visible", "The page is visible again")
        browser.closeTab(id: tab.id)
    }

    /// (PiP build, #964–#969) The owner's case on the real watch page: YouTube's own search box focused with its
    /// suggestions open, then the tab is left. The panel holds WebKit's video and no web view (the suggestions can't
    /// show), the video plays there, and the player is intact after Back to Tab. Types a generic word ("webkit") into
    /// YouTube's own search box; never submits.
    func testYouTubeWithSearchSuggestionsOpenShowsOnlyTheVideo() async throws {
        try await runRealPopOut(Self.youTube, blend: false, hud: false, suggestions: true)
    }

    private func pageClock(_ web: WKWebView) async throws -> Double {
        (try await evaluateJavaScript("performance.now()", in: web) as? NSNumber)?.doubleValue ?? 0
    }

    private func mutationCount(_ web: WKWebView, from: Double, to: Double) async throws -> (count: Int, names: [String]) {
        let raw = try await evaluateJavaScript("""
            JSON.stringify(__mo.times.map((t, i) => [t, __mo.names[i]]).filter(([t]) => t >= \(from) && t < \(to)).map(([, n]) => n))
            """, in: web) as? String
        let names = (try? JSONSerialization.jsonObject(with: Data((raw ?? "[]").utf8))) as? [String] ?? []
        return (names.count, names)
    }

    private struct PlayerState: CustomStringConvertible {
        var player: CGRect, video: CGRect, controls: CGRect
        var time: Double, paused: Bool, frames: Int, visibility: String, innerWidth: Double, scrollY: Double
        var description: String {
            "player=\(player) video=\(video) controls=\(controls) t=\(String(format: "%.2f", time)) paused=\(paused) " +
                "frames=\(frames) vis=\(visibility) innerWidth=\(innerWidth) scrollY=\(scrollY)"
        }
    }

    private func playerState(_ web: WKWebView, _ site: Site) async throws -> PlayerState {
        let raw = try await evaluateJavaScript("""
            (() => { const box = (s) => { const e = document.querySelector(s); if (!e) { return [0, 0, 0, 0]; }
                const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; };
              const v = document.querySelector('\(site.video)');
              return JSON.stringify({ player: box('\(site.player)'), video: box('\(site.video)'),
                controls: box('\(site.controls)'), t: v ? v.currentTime : -1, p: v ? v.paused : true,
                f: window.__rt ? __rt.frames : -1, vis: document.visibilityState, w: innerWidth, y: scrollY }); })()
            """, in: web) as? String
        let dict = (try? JSONSerialization.jsonObject(with: Data((raw ?? "{}").utf8))) as? [String: Any] ?? [:]
        func rect(_ key: String) -> CGRect {
            let n = (dict[key] as? [NSNumber])?.map(\.doubleValue) ?? [0, 0, 0, 0]
            return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }
        return PlayerState(player: rect("player"), video: rect("video"), controls: rect("controls"),
                           time: (dict["t"] as? NSNumber)?.doubleValue ?? -1, paused: dict["p"] as? Bool ?? true,
                           frames: dict["f"] as? Int ?? -1, visibility: dict["vis"] as? String ?? "",
                           innerWidth: (dict["w"] as? NSNumber)?.doubleValue ?? -1,
                           scrollY: (dict["y"] as? NSNumber)?.doubleValue ?? -1)
    }

    private static func near(_ a: CGRect, _ b: CGRect, _ slack: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack && abs(a.width - b.width) <= slack
            && abs(a.height - b.height) <= slack
    }
}
