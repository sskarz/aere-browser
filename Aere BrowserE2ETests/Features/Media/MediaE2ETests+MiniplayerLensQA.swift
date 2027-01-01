@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Fix round 2026-12-08, QA of the redesign, lessons #920–#929) Adversarial tests of the "crop the live web view"
/// miniplayer: every exit, rapid repeats and interruptions, the real tab-blend path with a held clock, odd video
/// geometry, and the HUD acting on the right element. The page under test watches itself (`__fx`: a
/// MutationObserver, resize / scroll / visibility counters, presented-frame counts); nothing Aere does may show up
/// there.
extension MediaE2ETests {
    // MARK: - Setup helpers

    struct QAEnv {
        let window: NSWindow
        let browser: BrowserWindowController
        let auto: AutoPictureInPicture
    }

    func qaStart() throws -> QAEnv {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLensFixtureRoutes()
        registerLensQARoutes()
        forceMiniplayerFallback()
        // The 40 s clips are made on first use; make them before a page waits for one (a load timeout, not a bug).
        _ = Self.lensClipMP4
        _ = Self.lensSilentClipMP4
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        let browser = try browser
        return QAEnv(window: window, browser: browser, auto: browser.autoPictureInPicture)
    }

    func qaFinish() {
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(false)
    }

    /// Nothing the page didn't do itself happened to it: no mutation, resize, scroll or hidden state.
    func qaAssertUntouched(_ wv: WKWebView, _ label: String, resizes: Int = 0, allowHidden: Bool = false,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let fx = try await lensJSON(
            "JSON.stringify({ m: __fx.mutations, r: __fx.resizes, s: __fx.scrolls, v: __fx.vis, w: __fx.widths, now: document.visibilityState })", in: wv)
        XCTAssertEqual(fx["m"] as? [String] ?? ["unreadable"], [], "\(label): Aere changed the page's DOM", file: file, line: line)
        XCTAssertEqual(fx["r"] as? Int, resizes, "\(label): resize events (sizes \(fx["w"] ?? []))", file: file, line: line)
        XCTAssertEqual(fx["s"] as? Int, 0, "\(label): scroll events", file: file, line: line)
        if !allowHidden {
            XCTAssertFalse((fx["v"] as? [String] ?? []).contains("hidden"), "\(label): the page went hidden: \(fx["v"] ?? []), now \(fx["now"] ?? "?"), window \(wv.window.map { "\(type(of: $0))" } ?? "none"), superview \(wv.superview.map { "\(type(of: $0))" } ?? "none")",
                           file: file, line: line)
        }
    }

    /// Opens the lens fixture, starts it playing with sound, arms its watcher.
    func qaOpenPlayingVideo(path: String = "/media/lens/untouched", video: String = "#mp-video") async throws -> (BrowserTabHandle, WKWebView) {
        let tab = try await openTabAndWait(fixtureURL(path))
        let wv = try webView(of: tab)
        try await startLensPlayback(of: tab, play: "document.querySelector('\(video)').play()", video: video)
        _ = try await evaluateJavaScript("window.__fx.arm()", in: wv)
        let armed = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("window.__fx.armed", in: wv)) as? Bool) == true
        }
        XCTAssertTrue(armed)
        return (tab, wv)
    }

    func qaWaitPresented(_ auto: AutoPictureInPicture, crop: Bool = true) async -> Bool {
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        guard presented, crop else { return presented }
        return await waitUntil(timeout: 3) { auto.miniplayer.panel.cropRect != nil }
    }

    /// Waits (≤ `timeout`) until the page's video presents frames at a steady rate: more than 8
    /// `requestVideoFrameCallback`s in a 700 ms window. Returns the last window's count.
    func qaWaitFramesFlowing(_ wv: WKWebView, timeout: TimeInterval) async -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        var delta = 0
        repeat {
            let before = (try? await evaluateJavaScript("window.__fx.frames", in: wv)) as? Int ?? 0
            try? await Task.sleep(for: .milliseconds(700))
            let after = (try? await evaluateJavaScript("window.__fx.frames", in: wv)) as? Int ?? 0
            delta = after - before
        } while delta <= 8 && Date() < deadline
        return delta
    }

    func qaVideoPaused(_ id: String, in wv: WKWebView) async -> Bool? {
        try? await evaluateJavaScript("document.getElementById('\(id)').paused", in: wv) as? Bool
    }

    // MARK: - 1. Every exit leaves the page untouched

    /// HUD play / pause / skip / seek / mute / wheel volume and then every way out of the miniplayer (Back to Tab,
    /// close keeping audio, tab close, navigation away, replacement by another video tab, window teardown): the
    /// page's MutationObserver sees nothing, it gets no resize and no scroll, and the web view always ends where it
    /// should.
    func testMiniplayerQAEveryExitLeavesThePageUntouched() async throws {
        let env = try qaStart()
        defer { qaFinish() }
        let browser = env.browser, auto = env.auto, window = env.window
        let panel = auto.miniplayer.panel
        let other = try await openTabAndWait(fixtureURL("/page-a"))

        try await scenario("HUD actions, then close keeping audio, then the tab again") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            let paneSize = wv.frame.size
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            XCTAssertEqual(wv.frame.size, paneSize)

            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerPlayPauseButton", in: panel))
            let paused = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("mp-video", in: wv) == true }
            XCTAssertTrue(paused, "HUD pause")
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerPlayPauseButton", in: panel))
            let resumed = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("mp-video", in: wv) == false }
            XCTAssertTrue(resumed, "HUD play")
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerSkipForwardButton", in: panel))
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerSkipBackButton", in: panel))
            auto.miniplayer.seek(toFraction: 0.5)
            auto.miniplayer.adjustVolume(delta: -0.3)
            auto.miniplayer.adjustVolume(delta: 0.1)
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerMuteButton", in: panel))
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.miniplayerMuteButton", in: panel))
            // The HUD acts through script calls on this web view (`callInAereWorld`), sent in the order of the actions
            // above and run in that order. Wait for the end state of all of them: the volume at its last step (it
            // starts at 1) and the element unmuted (the first mute press mutes the tab without a script call, the
            // second unmutes it and clears the element's own `muted` with one). Unmuted is also the start state, so alone
            // it proves nothing: this read is sent after the presses on the same web view, so it runs after them.
            _ = await self.waitUntilAsync(timeout: 3) {
                let state = (try? await self.evaluateJavaScript(
                    "(() => { const v = document.getElementById('mp-video'); return [v.volume, v.muted ? 1 : 0]; })()", in: wv)) as? [NSNumber]
                guard let state, state.count == 2 else { return false }
                return abs(state[0].doubleValue - 0.8) < 0.05 && state[1].intValue == 0
            }
            XCTAssertEqual(wv.frame.size, paneSize, "No HUD action resizes the web view")
            let vol = try await self.evaluateJavaScript("document.getElementById('mp-video').volume", in: wv) as? Double ?? -1
            XCTAssertEqual(vol, 0.8, accuracy: 0.05, "Wheel volume steps apply to the element")

            auto.miniplayer.closeKeepingAudio()
            XCTAssertFalse(auto.miniplayer.isPresented)
            XCTAssertTrue(panel.lensView.subviews.isEmpty, "Nothing left in the lens")
            XCTAssertNil(panel.hostedWebView)
            try await Task.sleep(for: .milliseconds(500))
            let stillPlaying = await self.qaVideoPaused("mp-video", in: wv)
            if stillPlaying != false {
                // Seen once in many class runs: what state the paused element is in (muted, ended, stalled, hidden).
                let why = try? await self.evaluateJavaScript("""
                    (() => { const v = document.getElementById('mp-video');
                      return JSON.stringify({ muted: v.muted, volume: v.volume, t: v.currentTime, d: v.duration,
                        ended: v.ended, ready: v.readyState, net: v.networkState, vis: document.visibilityState,
                        err: v.error && v.error.code }); })()
                    """, in: wv)
                print("QA-CLOSE-KEEPS-AUDIO paused after close: \(String(describing: why)) " +
                      "inWindow=\(wv.window != nil) tabMuted=\(video.state.isAudioMuted)")
            }
            XCTAssertEqual(stillPlaying, false, "Close keeps the audio playing")
            browser.selectTab(id: video.id)
            XCTAssertTrue(wv.superview is TabPaneView && wv.window === window, "The tab shows its page again")
            XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero)
            try await Task.sleep(for: .milliseconds(500))
            // Closing keeps the audio but the tab is a background tab again: its page is hidden, as for any tab.
            try await self.qaAssertUntouched(wv, "HUD + close keeping audio", allowHidden: true)
            browser.closeTab(id: video.id)
        }

        try await scenario("tab closed while popped out") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            browser.closeTab(id: video.id)
            let gone = await self.waitUntil(timeout: 4) { !auto.miniplayer.isPresented }
            XCTAssertTrue(gone, "The miniplayer closes with its tab")
            XCTAssertTrue(panel.lensView.subviews.isEmpty)
            XCTAssertNil(auto.miniplayer.hostedTab)
            XCTAssertTrue(auto.poppedOut.isEmpty)
            XCTAssertFalse(panel.isVisible)
            _ = wv
        }

        try await scenario("page navigates away while popped out") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            _ = try await self.evaluateJavaScript("setTimeout(() => { location.href = '/page-b'; }, 0); 0", in: wv)
            let closed = await self.waitUntil(timeout: 8) { !auto.miniplayer.isPresented }
            XCTAssertTrue(closed, "A navigation ends the pop-out")
            XCTAssertTrue(panel.lensView.subviews.isEmpty)
            browser.selectTab(id: video.id)
            XCTAssertTrue(wv.superview is TabPaneView && wv.window === window)
            XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero, "The next page is shown at the pane's size")
            browser.closeTab(id: video.id)
        }

        try await scenario("replacement by another video tab") {
            let (first, firstWV) = try await self.qaOpenPlayingVideo()
            let (second, secondWV) = try await self.qaOpenPlayingVideo()
            let firstUp = await self.waitUntil(timeout: 8) { auto.miniplayer.hostedItemID == first.id }
            XCTAssertTrue(firstUp, "The first video popped out when the second tab opened")
            browser.selectTab(id: other.id)
            let secondUp = await self.waitUntil(timeout: 8) { auto.miniplayer.hostedItemID == second.id }
            XCTAssertTrue(secondUp, "The second video replaces the first")
            XCTAssertTrue(secondWV.superview === panel.lensView)
            XCTAssertFalse(firstWV.superview === panel.lensView, "The first web view left the lens")
            try await self.qaAssertUntouched(firstWV, "replaced video", allowHidden: true)
            browser.selectTab(id: first.id)
            let back = await self.waitUntil(timeout: 4) { firstWV.superview is TabPaneView && firstWV.window === window }
            XCTAssertTrue(back, "The replaced tab shows its page")
            XCTAssertEqual(firstWV.frame, firstWV.superview?.bounds ?? .zero)
            let swapped = await self.waitUntil(timeout: 8) { auto.miniplayer.hostedItemID == second.id }
            XCTAssertTrue(swapped, "The second video is still (again) in the miniplayer")
            try await self.qaAssertUntouched(firstWV, "first video after its tab came back", allowHidden: true)
            try await self.qaAssertUntouched(secondWV, "second video")
            browser.closeTab(id: first.id)
            browser.closeTab(id: second.id)
        }

        try await scenario("window teardown while popped out") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            auto.tearDownAll()
            XCTAssertFalse(auto.miniplayer.isPresented)
            XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(panel.lensView.subviews.isEmpty)
            XCTAssertTrue(auto.poppedOut.isEmpty)
            XCTAssertFalse((video as? WebKitTab)?.isHostedInMiniplayer ?? true)
            try await self.qaAssertUntouched(wv, "window teardown", allowHidden: true)
            browser.selectTab(id: video.id)
            let shown = await self.waitUntil(timeout: 4) { wv.superview is TabPaneView && wv.window === window }
            XCTAssertTrue(shown)
            browser.closeTab(id: video.id)
        }
    }

    // MARK: - 2. Races

    /// The tab is shown again before the probe answers; rapid A→B→A→B; two video tabs swapping; the window
    /// resized while popped out.
    func testMiniplayerQARacesRapidSwitchesAndWindowResize() async throws {
        let env = try qaStart()
        defer { qaFinish() }
        let browser = env.browser, auto = env.auto, window = env.window
        let panel = auto.miniplayer.panel
        let other = try await openTabAndWait(fixtureURL("/page-a"))

        try await scenario("tab shown again before the probe answers") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            for round in 0..<4 {
                browser.selectTab(id: other.id)   // stages the web view into the panel, probe in flight
                browser.selectTab(id: video.id)   // …and the tab is back in the same turn
                XCTAssertTrue(wv.superview is TabPaneView && wv.window === window, "round \(round): back in its pane at once")
                XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero, "round \(round)")
            }
            try await Task.sleep(for: .milliseconds(1500)) // every stale probe answered
            XCTAssertTrue(wv.superview is TabPaneView && wv.window === window, "A late probe answer never takes the shown tab")
            XCTAssertFalse(panel.isVisible)
            XCTAssertNil(auto.miniplayer.hostedTab)
            XCTAssertNil(auto.miniplayer.pendingItemID)
            XCTAssertTrue(auto.poppedOut.isEmpty)
            XCTAssertFalse((video as? WebKitTab)?.isHostedInMiniplayer ?? true)
            XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero)
            let playing = await self.qaVideoPaused("mp-video", in: wv)
            XCTAssertEqual(playing, false, "Still playing")
            try await self.qaAssertUntouched(wv, "re-selected before the probe answered")
            browser.closeTab(id: video.id)
        }

        try await scenario("rapid A→B→A→B ends popped out, once") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            // (#977) `play()` resolving is not frames on screen: WebKit / AVFoundation can take over a second to start
            // a freshly loaded clip (main's code too). The storm starts once the video really plays.
            let presenting = await self.qaWaitFramesFlowing(wv, timeout: 8)
            XCTAssertGreaterThan(presenting, 8, "The video presents frames before the storm")
            for _ in 0..<6 {
                browser.selectTab(id: other.id)
                browser.selectTab(id: video.id)
            }
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up, "The last switch away wins")
            XCTAssertTrue(wv.superview === panel.lensView && wv.window === panel)
            XCTAssertEqual(auto.poppedOut, [video.id])
            XCTAssertEqual(auto.miniplayer.hostedItemID, video.id)
            // The video keeps presenting frames in the panel: a steady rate in the first or second 700 ms window (with
            // the video already playing, 8 of 8 runs had ~21 frames in the first window). (#980) On a loaded machine
            // (full class) a reparented clip can run at ~9 fps for over a second (6 frames per window): up to 3 s for
            // one steady window; a frozen picture still reads 0 and fails.
            let delta = await self.qaWaitFramesFlowing(wv, timeout: 3)
            XCTAssertGreaterThan(delta, 8, "Frames present in the panel after the storm")
            browser.selectTab(id: video.id)
            let back = await self.waitUntil(timeout: 4) { wv.superview is TabPaneView && !auto.miniplayer.isPresented }
            XCTAssertTrue(back)
            try await Task.sleep(for: .milliseconds(400))
            try await self.qaAssertUntouched(wv, "rapid switches")
            browser.closeTab(id: video.id)
        }

        try await scenario("two video tabs swapping") {
            let (v1, wv1) = try await self.qaOpenPlayingVideo()
            let (v2, wv2) = try await self.qaOpenPlayingVideo()
            let first = await self.waitUntil(timeout: 8) { auto.miniplayer.hostedItemID == v1.id }
            XCTAssertTrue(first)
            for _ in 0..<5 {
                browser.selectTab(id: v1.id)
                browser.selectTab(id: v2.id)
            }
            // v2 is shown; v1 must be (or become) the popped one.
            let settled = await self.waitUntil(timeout: 8) {
                auto.miniplayer.hostedItemID == v1.id && wv1.superview === panel.lensView
            }
            XCTAssertTrue(settled, "v1 is in the miniplayer, v2 in its pane")
            XCTAssertTrue(wv2.superview is TabPaneView && wv2.window === window)
            XCTAssertEqual(wv2.frame, wv2.superview?.bounds ?? .zero)
            XCTAssertEqual(auto.poppedOut, [v1.id])
            browser.selectTab(id: v1.id)
            let swapped = await self.waitUntil(timeout: 8) {
                auto.miniplayer.hostedItemID == v2.id && wv2.superview === panel.lensView
                    && wv1.superview is TabPaneView && wv1.window === window
            }
            XCTAssertTrue(swapped, "Swapped: v2 popped out, v1 back in its pane")
            let p1 = await self.qaVideoPaused("mp-video", in: wv1), p2 = await self.qaVideoPaused("mp-video", in: wv2)
            XCTAssertEqual(p1, false)
            XCTAssertEqual(p2, false)
            try await Task.sleep(for: .milliseconds(500))
            try await self.qaAssertUntouched(wv1, "swapping video 1")
            try await self.qaAssertUntouched(wv2, "swapping video 2")
            browser.closeTab(id: v1.id)
            browser.closeTab(id: v2.id)
        }

        try await scenario("window resized while popped out, then back") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            let paneSize = wv.frame.size
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            var frame = window.frame
            frame.size.width += 90
            frame.size.height += 40
            window.setFrame(frame, display: true)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(wv.frame.size, paneSize, "The popped-out page is not resized by the window")
            try await self.qaAssertUntouched(wv, "window resize while popped")
            browser.selectTab(id: video.id)
            let back = await self.waitUntil(timeout: 4) { wv.superview is TabPaneView && wv.window === window }
            XCTAssertTrue(back)
            XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero, "The pane re-fits the returned web view")
            XCTAssertNotEqual(wv.frame.size, paneSize)
            try await Task.sleep(for: .milliseconds(600))
            let fx = try await self.lensJSON(
                "JSON.stringify({ r: __fx.resizes, w: __fx.widths, iw: innerWidth, ih: innerHeight, m: __fx.mutations })", in: wv)
            XCTAssertEqual(fx["m"] as? [String] ?? ["x"], [])
            XCTAssertEqual(fx["r"] as? Int, 1, "Exactly the one resize the window caused (\(fx["w"] ?? []))")
            XCTAssertEqual(fx["iw"] as? Int, Int(wv.frame.width))
            browser.closeTab(id: video.id)
        }
    }

    // MARK: - 3. The real app's tab blend with a held clock

    func testMiniplayerQATabBlendInterruptions() async throws {
        let env = try qaStart()
        defer { qaFinish() }
        let browser = env.browser, auto = env.auto, window = env.window
        let container = browser.rootView.container
        let panel = auto.miniplayer.panel
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let third = try await openTabAndWait(fixtureURL("/page-b"))

        func settleBlend() {
            AereMotion.finishAll()
            XCTAssertNil(container.blendGhostWebView, "Nothing left in the ghost")
            XCTAssertEqual(container.tabBlendsStarted, container.tabBlendsFinished, "Every blend landed")
        }
        func hold() {
            AereMotion.durationOverride = 0.4
            AereMotion.holdsClock = true
        }
        func release() {
            AereMotion.finishAll()
            AereMotion.holdsClock = false
            AereMotion.durationOverride = nil
        }

        try await scenario("return to the tab mid-fade") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            hold()
            browser.selectTab(id: other.id)
            XCTAssertTrue(wv.superview === panel.lensView && wv.window === panel, "Taken from the ghost in the same turn")
            AereMotion.advanceAll(toFraction: 0.5)
            browser.selectTab(id: video.id)
            XCTAssertTrue(wv.superview is TabPaneView && wv.window === window, "Back in its pane in the same turn")
            XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero)
            AereMotion.advanceAll(toFraction: 0.5)
            settleBlend()
            release()
            try await Task.sleep(for: .milliseconds(1200)) // the stale probe answers
            XCTAssertTrue(wv.superview is TabPaneView && wv.window === window)
            XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(auto.poppedOut.isEmpty)
            try await self.qaAssertUntouched(wv, "return mid-fade")
            browser.closeTab(id: video.id)
        }

        try await scenario("a third tab selected mid-fade") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            hold()
            browser.selectTab(id: other.id)
            AereMotion.advanceAll(toFraction: 0.4)
            browser.selectTab(id: third.id)
            AereMotion.advanceAll(toFraction: 0.5)
            settleBlend()
            release()
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up, "The video is still popped out")
            XCTAssertTrue(wv.superview === panel.lensView && wv.window === panel)
            XCTAssertEqual(auto.miniplayer.hostedItemID, video.id)
            XCTAssertEqual(browser.selectedTabID, third.id)
            browser.selectTab(id: video.id)
            let back = await self.waitUntil(timeout: 4) { wv.superview is TabPaneView && wv.window === window }
            XCTAssertTrue(back)
            try await self.qaAssertUntouched(wv, "third tab mid-fade")
            browser.closeTab(id: video.id)
        }

        try await scenario("the popped tab closed mid-fade") {
            let (video, wv) = try await self.qaOpenPlayingVideo()
            hold()
            browser.selectTab(id: other.id)
            AereMotion.advanceAll(toFraction: 0.5)
            browser.closeTab(id: video.id)
            AereMotion.advanceAll(toFraction: 0.5)
            settleBlend()
            release()
            let gone = await self.waitUntil(timeout: 4) { !auto.miniplayer.isPresented }
            XCTAssertTrue(gone)
            XCTAssertTrue(panel.lensView.subviews.isEmpty)
            XCTAssertTrue(auto.poppedOut.isEmpty)
            _ = wv
        }
    }

    // MARK: - 4. The HUD acts on the chosen element, and a play can't resume a page that was paused after it

    /// (#920) `__aereMedia.toggle` picked "the first playing element, else the last one that played": with a muted
    /// hero loop next to the video that is in the miniplayer, HUD play / pause hit the wrong element.
    /// (#921) A play waiting for its 120 ms fallback resumed a video the person paused in between.
    func testMiniplayerQAHUDActsOnTheChosenVideo() async throws {
        let env = try qaStart()
        defer { qaFinish() }
        let browser = env.browser, auto = env.auto
        let other = try await openTabAndWait(fixtureURL("/page-a"))

        for heroFirst in [true, false] {
            try await scenario("muted hero \(heroFirst ? "before" : "after") the chosen video") {
                let tab = try await self.openTabAndWait(self.fixtureURL("/media/lens/multi?hero=\(heroFirst ? "first" : "last")"))
                let wv = try self.webView(of: tab)
                _ = try await self.evaluateJavaScript("document.getElementById('hero').play(); document.getElementById('v').play(); 0", in: wv)
                let playing = await self.waitUntilAsync(timeout: 8) {
                    let both = (try? await self.evaluateJavaScript(
                        "!document.getElementById('hero').paused && !document.getElementById('v').paused", in: wv) as? Bool) == true
                    return both && tab.state.media?.canAutoPictureInPicture == true
                }
                XCTAssertTrue(playing)
                browser.selectTab(id: other.id)
                let up = await self.qaWaitPresented(auto)
                XCTAssertTrue(up)

                auto.miniplayer.togglePlayPause()
                let paused = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("v", in: wv) == true }
                XCTAssertTrue(paused, "HUD pause pauses the video in the miniplayer")
                let heroAfterPause = await self.qaVideoPaused("hero", in: wv)
                XCTAssertEqual(heroAfterPause, false, "…and leaves the muted hero loop alone")
                try await Task.sleep(for: .milliseconds(300))
                auto.miniplayer.togglePlayPause()
                let resumed = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("v", in: wv) == false }
                XCTAssertTrue(resumed, "HUD play resumes the video in the miniplayer, not another element")
                let heroAfterPlay = await self.qaVideoPaused("hero", in: wv)
                XCTAssertEqual(heroAfterPlay, false)
                auto.miniplayer.closeKeepingAudio()
                browser.closeTab(id: tab.id)
            }
        }

    }

    /// (#921) A play waiting for its fallback must not resume a video the person paused in between; a page that
    /// refuses to play gets a handful of attempts at most.
    func testMiniplayerQARapidHUDTogglesKeepTheLastIntent() async throws {
        let env = try qaStart()
        defer { qaFinish() }
        let browser = env.browser, auto = env.auto
        let other = try await openTabAndWait(fixtureURL("/page-a"))

        try await scenario("play then pause within 120 ms stays paused (video without an audio track)") {
            let tab = try await self.openTabAndWait(self.fixtureURL("/media/lens/silent"))
            let wv = try self.webView(of: tab)
            _ = try await self.evaluateJavaScript("document.getElementById('mp-video').play(); 0", in: wv)
            let playing = await self.waitUntilAsync(timeout: 8) { await self.qaVideoPaused("mp-video", in: wv) == false }
            XCTAssertTrue(playing)
            browser.selectTab(id: other.id)
            let entered = expectation(description: "manual enter")
            auto.enterManual(itemID: tab.id, workspace: browser.workspace) { _ in entered.fulfill() }
            await self.fulfillment(of: [entered], timeout: 8)
            XCTAssertTrue(auto.miniplayer.isPresented)

            auto.miniplayer.togglePlayPause() // pause
            let paused = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("mp-video", in: wv) == true }
            XCTAssertTrue(paused)
            for _ in 0..<3 {
                auto.miniplayer.togglePlayPause() // play (a silent video only starts at the 120 ms fallback)
                try await Task.sleep(for: .milliseconds(25))
                auto.miniplayer.togglePlayPause() // pause again, inside the window
                try await Task.sleep(for: .milliseconds(500))
                let still = await self.qaVideoPaused("mp-video", in: wv)
                XCTAssertEqual(still, true, "The last press was pause: the pending play must not resume the video")
                auto.miniplayer.togglePlayPause()
                let resumed = await self.waitUntilAsync(timeout: 1.5) { await self.qaVideoPaused("mp-video", in: wv) == false }
                XCTAssertTrue(resumed, "A single play still works")
                auto.miniplayer.togglePlayPause()
                let again = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("mp-video", in: wv) == true }
                XCTAssertTrue(again)
            }
            auto.miniplayer.closeKeepingAudio()
            browser.closeTab(id: tab.id)
        }

        try await scenario("a page that refuses play: no loop, no fight") {
            let tab = try await self.openTabAndWait(self.fixtureURL("/media/lens/gate"))
            let wv = try self.webView(of: tab)
            _ = try await self.evaluateJavaScript("document.getElementById('mp-video').play(); 0", in: wv)
            let playing = await self.waitUntilAsync(timeout: 8) { await self.qaVideoPaused("mp-video", in: wv) == false }
            XCTAssertTrue(playing)
            browser.selectTab(id: other.id)
            let entered = expectation(description: "manual enter")
            auto.enterManual(itemID: tab.id, workspace: browser.workspace) { _ in entered.fulfill() }
            await self.fulfillment(of: [entered], timeout: 8)
            auto.miniplayer.togglePlayPause()
            let paused = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("mp-video", in: wv) == true }
            XCTAssertTrue(paused)
            // From here the page's gate pauses the video again whenever it plays (an ad gate): count the plays.
            _ = try await self.evaluateJavaScript("window.__gate.on = true; window.__gate.plays = 0; 0", in: wv)
            auto.miniplayer.togglePlayPause()
            // Kept: the attempts are counted over a real interval.
            try await Task.sleep(for: .milliseconds(1500))
            let plays = try await self.evaluateJavaScript("window.__gate.plays", in: wv) as? Int ?? -1
            XCTAssertLessThanOrEqual(plays, 3, "One HUD press makes a handful of play attempts at most, never a loop (\(plays))")
            try await Task.sleep(for: .milliseconds(1500))
            let later = try await self.evaluateJavaScript("window.__gate.plays", in: wv) as? Int ?? -1
            XCTAssertEqual(later, plays, "No attempts after the press settled")
            auto.miniplayer.closeKeepingAudio()
            browser.closeTab(id: tab.id)
        }
    }

    // MARK: - 5. Geometry adversaries

    func testMiniplayerQAGeometryAdversaries() async throws {
        let env = try qaStart()
        defer { qaFinish() }
        let browser = env.browser, auto = env.auto, window = env.window
        let panel = auto.miniplayer.panel
        let other = try await openTabAndWait(fixtureURL("/page-a"))

        /// The page-side truth: the video element's box and viewport, CSS px.
        func box(_ wv: WKWebView) async throws -> (box: CGRect, iw: CGFloat, ih: CGFloat) {
            let d = try await self.lensJSON("""
                (() => { const r = document.getElementById('mp-video').getBoundingClientRect();
                  return JSON.stringify({ b: [r.left, r.top, r.width, r.height], iw: innerWidth, ih: innerHeight }); })()
                """, in: wv)
            let b = (d["b"] as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? [0, 0, 0, 0]
            return (CGRect(x: b[0], y: b[1], width: b[2], height: b[3]),
                    CGFloat((d["iw"] as? NSNumber)?.doubleValue ?? 0), CGFloat((d["ih"] as? NSNumber)?.doubleValue ?? 0))
        }
        /// Where the 160x90 picture lands in `box` for `object-fit`, with `px`/`py` fractions of the free space.
        func picture(in box: CGRect, fit: String, px: CGFloat, py: CGFloat, dx: CGFloat = 0, dy: CGFloat = 0) -> CGRect {
            var w = box.width, h = box.height
            switch fit {
            case "contain": let s = min(box.width / 160, box.height / 90); w = 160 * s; h = 90 * s
            case "cover": let s = max(box.width / 160, box.height / 90); w = 160 * s; h = 90 * s
            default: break
            }
            return CGRect(x: box.minX + (box.width - w) * px + dx, y: box.minY + (box.height - h) * py + dy, width: w, height: h)
        }

        struct Case { let name: String; let fit: String; let pos: String; let px: CGFloat; let py: CGFloat; var dx: CGFloat = 0; var dy: CGFloat = 0 }
        let cases: [Case] = [
            .init(name: "cover 20% 80%", fit: "cover", pos: "20% 80%", px: 0.2, py: 0.8),
            .init(name: "cover left top", fit: "cover", pos: "left top", px: 0, py: 0),
            .init(name: "cover right bottom", fit: "cover", pos: "right bottom", px: 1, py: 1),
            .init(name: "contain 10px 5px", fit: "contain", pos: "10px 5px", px: 0, py: 0, dx: 10, dy: 5),
            .init(name: "contain right", fit: "contain", pos: "right", px: 1, py: 0.5),
            .init(name: "fill", fit: "fill", pos: "50% 50%", px: 0.5, py: 0.5),
        ]
        for c in cases {
            try await scenario("object-fit \(c.name)") {
                let query = "case=fit&fit=\(c.fit)&pos=\(c.pos.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"
                let (tab, wv) = try await self.qaOpenPlayingVideo(path: "/media/lens/qa?\(query)")
                browser.selectTab(id: other.id)
                let up = await self.qaWaitPresented(auto)
                XCTAssertTrue(up)
                let (b, iw, ih) = try await box(wv)
                let pic = picture(in: b, fit: c.fit, px: c.px, py: c.py, dx: c.dx, dy: c.dy)
                let expected = pic.intersection(b).intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
                let shown = await self.waitUntil(timeout: 2) {
                    Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), expected, 2)
                }
                XCTAssertTrue(shown, "The panel shows the picture \(expected) (visible \(Self.cssRect(fromView: wv.visibleRect, of: wv)))")
                browser.selectTab(id: tab.id)
                browser.closeTab(id: tab.id)
            }
        }

        try await scenario("page zoom 1.5 and 0.67") {
            for zoom in [CGFloat(1.5), 0.67] {
                let (tab, wv) = try await self.qaOpenPlayingVideo(path: "/media/lens/qa?case=plain")
                wv.pageZoom = zoom
                let zoomedFrame = await self.nextFrame(in: wv)
                XCTAssertTrue(zoomedFrame, "zoom \(zoom): page rendered a frame")
                guard let armBefore = try await self.evaluateJavaScript("window.__fx.armGeneration", in: wv) as? Int,
                      armBefore >= 1 else {
                    XCTFail("zoom \(zoom): watcher was not initially armed")
                    browser.closeTab(id: tab.id)
                    return
                }
                _ = try await self.evaluateJavaScript("window.__fx.arm()", in: wv)
                let armed = await self.waitUntilAsync(timeout: 5) {
                    let state = (try? await self.evaluateJavaScript(
                        "[window.__fx.armed ? 1 : 0, window.__fx.armGeneration]", in: wv)) as? [NSNumber]
                    guard let state, state.count == 2 else { return false }
                    return state[0].intValue == 1 && state[1].intValue > armBefore
                }
                guard armed else {
                    XCTFail("zoom \(zoom): watcher re-armed after counter reset timed out")
                    browser.closeTab(id: tab.id)
                    return
                }
                let paneSize = wv.frame.size
                browser.selectTab(id: other.id)
                let up = await self.qaWaitPresented(auto)
                XCTAssertTrue(up)
                let (b, iw, ih) = try await box(wv)
                let expected = b.intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
                let shown = await self.waitUntil(timeout: 2) {
                    Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), expected, 2)
                }
                XCTAssertTrue(shown, "zoom \(zoom): visible \(Self.cssRect(fromView: wv.visibleRect, of: wv)) vs video \(expected)")
                XCTAssertEqual(wv.frame.size, paneSize)
                XCTAssertEqual(wv.pageZoom, zoom, "Zoom unchanged")
                self.assertAspectFit(of: wv, video: expected, in: panel)
                browser.selectTab(id: tab.id)
                let back = await self.waitUntil(timeout: 4) { wv.superview is TabPaneView && wv.window === window }
                XCTAssertTrue(back)
                XCTAssertEqual(wv.pageZoom, zoom)
                try await Task.sleep(for: .milliseconds(400))
                try await self.qaAssertUntouched(wv, "zoom \(zoom)")
                browser.closeTab(id: tab.id)
            }
        }

        try await scenario("video larger than the viewport") {
            let (tab, wv) = try await self.qaOpenPlayingVideo(path: "/media/lens/qa?case=huge")
            let paneSize = wv.frame.size
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            let (b, iw, ih) = try await box(wv)
            XCTAssertGreaterThan(b.width, iw)
            let expected = b.intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
            let shown = await self.waitUntil(timeout: 2) { Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), expected, 2) }
            XCTAssertTrue(shown, "The viewport part of the huge video: \(Self.cssRect(fromView: wv.visibleRect, of: wv)) vs \(expected); crop \(String(describing: panel.cropRect)) lens \(panel.lensView.frame) bounds \(panel.lensView.bounds) viewport \(panel.viewportContainer.bounds) wv \(wv.frame) visibleRect \(wv.visibleRect)")
            XCTAssertEqual(wv.frame.size, paneSize)
            browser.selectTab(id: tab.id)
            try await Task.sleep(for: .milliseconds(300))
            try await self.qaAssertUntouched(wv, "huge video")
            browser.closeTab(id: tab.id)
        }

        for (name, query, aspect) in [("32:9", "ultra", 32.0 / 9.0), ("9:16", "tall", 9.0 / 16.0)] {
            try await scenario("extreme aspect \(name)") {
                let (tab, wv) = try await self.qaOpenPlayingVideo(path: "/media/lens/qa?case=\(query)")
                let paneSize = wv.frame.size
                browser.selectTab(id: other.id)
                let up = await self.qaWaitPresented(auto)
                XCTAssertTrue(up)
                let (b, iw, ih) = try await box(wv)
                let expected = b.intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
                let shown = await self.waitUntil(timeout: 2) { Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), expected, 2) }
                XCTAssertTrue(shown, "\(name): visible \(Self.cssRect(fromView: wv.visibleRect, of: wv)) vs \(expected)")
                XCTAssertEqual(wv.frame.size, paneSize)
                let vp = panel.viewportContainer.bounds
                XCTAssertGreaterThan(vp.width, 100)
                XCTAssertGreaterThan(vp.height, 60)
                XCTAssertLessThan(vp.width / vp.height, 3.01)
                XCTAssertGreaterThan(vp.width / vp.height, 0.39)
                _ = aspect
                self.assertAspectFit(of: wv, video: expected, in: panel)
                browser.selectTab(id: tab.id)
                browser.closeTab(id: tab.id)
            }
        }

        try await scenario("display:none, 0×0, and a video removed mid-session") {
            for kind in ["hidden", "zero"] {
                let (tab, wv) = try await self.qaOpenPlayingVideo(path: "/media/lens/qa?case=\(kind)")
                browser.selectTab(id: other.id)
                let up = await self.qaWaitPresented(auto, crop: false)
                XCTAssertTrue(up, "\(kind): the page still pops out (its audio is playing)")
                try await Task.sleep(for: .milliseconds(700))
                XCTAssertNil(panel.cropRect, "\(kind): nothing to crop, a black viewport")
                XCTAssertTrue(auto.miniplayer.isPresented, "\(kind): the panel stays (audio keeps playing)")
                browser.selectTab(id: tab.id)
                try await Task.sleep(for: .milliseconds(300))
                try await self.qaAssertUntouched(wv, kind)
                browser.closeTab(id: tab.id)
            }
            let (tab, wv) = try await self.qaOpenPlayingVideo()
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            _ = try await self.evaluateJavaScript("document.getElementById('mp-video').remove(); 0", in: wv)
            let closed = await self.waitUntil(timeout: 3) { !auto.miniplayer.isPresented }
            XCTAssertTrue(closed, "A video removed from the page closes the miniplayer")
            XCTAssertTrue(panel.lensView.subviews.isEmpty)
            XCTAssertTrue(auto.poppedOut.isEmpty)
            browser.selectTab(id: tab.id)
            let back = await self.waitUntil(timeout: 4) { wv.superview is TabPaneView && wv.window === window }
            XCTAssertTrue(back)
            browser.closeTab(id: tab.id)
        }

        try await scenario("the playing video changes: the panel follows the one that plays with sound") {
            let (tab, wv) = try await self.qaOpenPlayingVideo(path: "/media/lens/qa?case=swap", video: "#a")
            browser.selectTab(id: other.id)
            let up = await self.qaWaitPresented(auto)
            XCTAssertTrue(up)
            func rect(_ id: String) async throws -> CGRect {
                let d = try await self.lensJSON("""
                    (() => { const r = document.getElementById('\(id)').getBoundingClientRect();
                      return JSON.stringify({ b: [r.left, r.top, r.width, r.height] }); })()
                    """, in: wv)
                let n = (d["b"] as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? [0, 0, 0, 0]
                return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
            }
            let a = try await rect("a"), b = try await rect("b")
            let onA = await self.waitUntil(timeout: 2) { Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), a, 2) }
            XCTAssertTrue(onA, "First the video that plays (a)")
            _ = try await self.evaluateJavaScript("document.getElementById('a').pause(); document.getElementById('b').play(); 0", in: wv)
            let onB = await self.waitUntil(timeout: 2) { Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), b, 2) }
            XCTAssertTrue(onB, "Then the one that took over (b): visible \(Self.cssRect(fromView: wv.visibleRect, of: wv)) vs \(b)")
            auto.miniplayer.togglePlayPause()
            let pausedB = await self.waitUntilAsync(timeout: 4) { await self.qaVideoPaused("b", in: wv) == true }
            XCTAssertTrue(pausedB, "The HUD acts on the video that is shown")
            // The person paused it: another, muted, playing video doesn't take the panel over.
            let stays = await self.waitUntil(timeout: 1.0) { !Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), a, 2) }
            XCTAssertTrue(stays)
            browser.selectTab(id: tab.id)
            browser.closeTab(id: tab.id)
        }
    }

    // MARK: - 6. Hidden-page realism, frames, iframes

    func testMiniplayerQASilentVideoFramesIframesAndPageVisibility() async throws {
        let env = try qaStart()
        defer { qaFinish() }
        let browser = env.browser, auto = env.auto, window = env.window
        let panel = auto.miniplayer.panel
        let other = try await openTabAndWait(fixtureURL("/page-a"))

        try await scenario("a muted, silent autoplaying video keeps presenting frames in the panel") {
            let tab = try await self.openTabAndWait(self.fixtureURL("/media/lens/silent-muted"))
            let wv = try self.webView(of: tab)
            let playing = await self.waitUntilAsync(timeout: 8) { await self.qaVideoPaused("mp-video", in: wv) == false }
            XCTAssertTrue(playing, "The muted video autoplays")
            _ = try await self.evaluateJavaScript("window.__fx.arm()", in: wv)
            let armed = await self.waitUntilAsync(timeout: 5) {
                ((try? await self.evaluateJavaScript("window.__fx.armed", in: wv)) as? Bool) == true
            }
            XCTAssertTrue(armed)
            browser.selectTab(id: other.id)
            let entered = expectation(description: "manual enter")
            auto.enterManual(itemID: tab.id, workspace: browser.workspace) { _ in entered.fulfill() }
            await self.fulfillment(of: [entered], timeout: 8)
            XCTAssertTrue(auto.miniplayer.isPresented)
            let cropped = await self.waitUntil(timeout: 3) { panel.cropRect != nil }
            XCTAssertTrue(cropped)
            let f0 = try await self.evaluateJavaScript("window.__fx.frames", in: wv) as? Int ?? 0
            try await Task.sleep(for: .milliseconds(1500))
            let f1 = try await self.evaluateJavaScript("window.__fx.frames", in: wv) as? Int ?? 0
            XCTAssertGreaterThanOrEqual(f1 - f0, 15, "Frames keep coming for a silent muted video in the panel (\(f0) → \(f1))")
            let stillPlaying = await self.qaVideoPaused("mp-video", in: wv)
            XCTAssertEqual(stillPlaying, false)
            let vis = try await self.evaluateJavaScript("document.visibilityState", in: wv) as? String
            XCTAssertEqual(vis, "visible")
            auto.miniplayer.returnToTab()
            let back = await self.waitUntil(timeout: 6) { wv.superview is TabPaneView && wv.window === window }
            XCTAssertTrue(back)
            try await Task.sleep(for: .milliseconds(500))
            try await self.qaAssertUntouched(wv, "silent muted video")
            browser.closeTab(id: tab.id)
        }

        for (name, secondary) in [("same-origin iframe", false), ("cross-origin iframe", true)] {
            try await scenario("video inside a \(name): refused cleanly, page untouched") {
                let frameURL = self.fixtureURL("/media/lens/qa?case=plain", secondary: secondary).absoluteString
                let encoded = frameURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                let tab = try await self.openTabAndWait(self.fixtureURL("/media/lens/qa?case=frame&src=\(encoded)"))
                let wv = try self.webView(of: tab)
                _ = try await self.evaluateJavaScript("window.__fx.arm()", in: wv)
                let started = await self.waitUntilAsync(timeout: 8) {
                    ((try? await self.evaluateJavaScript("window.__fx.frameReady === true", in: wv)) as? Bool) == true
                }
                XCTAssertTrue(started, "The frame loaded")
                let armed = await self.waitUntilAsync(timeout: 5) {
                    ((try? await self.evaluateJavaScript("window.__fx.armed", in: wv)) as? Bool) == true
                }
                XCTAssertTrue(armed, "The watcher counts from before the tab is left")
                // What the page heard so far, and where it was.
                @MainActor func heard(_ step: String, _ expected: [[String]]) async throws -> [String] {
                    let vis = try await self.lensJSON("JSON.stringify({ v: __fx.vis })", in: wv)["v"] as? [String] ?? []
                    XCTAssertTrue(expected.contains(vis), """
                    \(name), \(step): heard \(vis), expected \(expected); window \(wv.window.map { "\(type(of: $0))" } ?? "none"), \
                    superview \(wv.superview.map { "\(type(of: $0))" } ?? "none")
                    """)
                    return vis
                }
                _ = try await heard("before the tab is left", [[]])
                browser.selectTab(id: other.id)
                let left = await self.waitUntilAsync(timeout: 5) {
                    ((try? await self.evaluateJavaScript("document.visibilityState", in: wv)) as? String) == "hidden"
                }
                XCTAssertTrue(left, "\(name): the page hears that it was left before the request")
                // No top-level video: the shell's media state doesn't offer a pop-out, so nothing happens on its own…
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertFalse(auto.miniplayer.isPresented)
                _ = try await heard("the tab left", [["hidden"]])
                // …and a manual request is answered with "no video", the web view not stranded in the panel.
                let answered = expectation(description: "manual enter answered")
                nonisolated(unsafe) var result = ""
                auto.enterManual(itemID: tab.id, workspace: browser.workspace) { r in result = r; answered.fulfill() }
                await self.fulfillment(of: [answered], timeout: 8)
                XCTAssertEqual(result, "no-video")
                XCTAssertFalse(auto.miniplayer.isPresented)
                XCTAssertFalse(panel.isVisible)
                XCTAssertTrue(panel.lensView.subviews.isEmpty)
                XCTAssertFalse((tab as? WebKitTab)?.isHostedInMiniplayer ?? true)
                // Where the web view waits in the panel for the answer, the page is on screen that long; then it is hidden again.
                let hiddenAgain = await self.waitUntilAsync(timeout: 5) {
                    ((try? await self.evaluateJavaScript("document.visibilityState", in: wv)) as? String) == "hidden"
                }
                XCTAssertTrue(hiddenAgain, "\(name): a refused page doesn't go on as if somebody saw it")
                let after = try await heard("the request answered", [["hidden"], ["hidden", "visible", "hidden"]])
                browser.selectTab(id: tab.id)
                let back = await self.waitUntil(timeout: 4) { wv.superview is TabPaneView && wv.window === window }
                XCTAssertTrue(back)
                XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero)
                try await Task.sleep(for: .milliseconds(300))
                try await self.qaAssertUntouched(wv, name, allowHidden: true)
                _ = try await heard("the tab is back", [after + ["visible"]])
                browser.closeTab(id: tab.id)
            }
        }
    }

    // MARK: - Fixtures

    func registerLensQARoutes() {
        fixtureServer.registerRoute("/media/lens/silent") { _ in
            .html(Self.untouchedPage.replacingOccurrences(of: "/media/lens/clip.mp4", with: "/media/lens/clip-silent.mp4"))
        }
        fixtureServer.registerRoute("/media/lens/silent-muted") { _ in
            .html(Self.untouchedPage
                .replacingOccurrences(of: "/media/lens/clip.mp4", with: "/media/lens/clip-silent.mp4")
                .replacingOccurrences(of: "<video id=\"mp-video\"", with: "<video id=\"mp-video\" muted autoplay"))
        }
        fixtureServer.registerRoute("/media/lens/multi") { request in
            .html(Self.multiPage(heroFirst: !request.query.contains("hero=last")))
        }
        fixtureServer.registerRoute("/media/lens/gate") { _ in .html(Self.gatePage) }
        fixtureServer.registerRoute("/media/lens/qa") { request in .html(Self.qaPage(query: request.query)) }
    }

    nonisolated static func qaQueryValue(_ query: String, _ key: String) -> String? {
        for part in query.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2, pair[0] == key { return String(pair[1]).removingPercentEncoding }
        }
        return nil
    }

    /// The watcher `untouchedPage` has, as a script, for pages built here.
    nonisolated static let qaWatcherScript = """
        window.__fx = { mutations: [], resizes: 0, scrolls: 0, vis: [], widths: [], armed: false, armGeneration: 0, frames: 0, frameReady: false };
        new MutationObserver((list) => {
          if (!__fx.armed) { return; }
          for (const m of list) { __fx.mutations.push(m.type + ':' + (m.target.id || m.target.nodeName) + ':' + (m.attributeName || '')); }
        }).observe(document.documentElement, { attributes: true, childList: true, subtree: true, characterData: true });
        addEventListener('resize', () => { if (__fx.armed) { __fx.resizes++; __fx.widths.push(innerWidth + 'x' + innerHeight); } });
        addEventListener('scroll', () => { if (__fx.armed) { __fx.scrolls++; } });
        document.addEventListener('visibilitychange', () => { if (__fx.armed) { __fx.vis.push(document.visibilityState); } });
        __fx.arm = () => {
          __fx.armed = false;
          requestAnimationFrame(() => requestAnimationFrame(() => {
            __fx.mutations = []; __fx.resizes = 0; __fx.scrolls = 0; __fx.vis = []; __fx.widths = []; __fx.armed = true; __fx.armGeneration++;
          }));
          return 0;
        };
        """

    /// A page with a muted hero loop and the video the person plays, in either order.
    nonisolated static func multiPage(heroFirst: Bool) -> String {
        let hero = "<video id=\"hero\" src=\"/media/lens/clip.mp4\" muted loop playsinline width=\"320\" height=\"180\"></video>"
        let main = "<video id=\"v\" src=\"/media/lens/clip.mp4\" loop playsinline width=\"320\" height=\"180\"></video>"
        return """
            <!doctype html><html><head><meta charset="utf-8"><title>Multi Video Fixture</title>
            <style>body { margin: 0; } video { display: block; background: #000; }</style></head>
            <body>\(heroFirst ? hero + main : main + hero)<script>\(qaWatcherScript)</script></body></html>
            """
    }

    /// A video whose page "gates" playback once switched on: it pauses the video again at every `play` (as an ad
    /// gate that refuses to resume), counting the attempts; it registers a `mediaSession` play handler that does
    /// the same.
    nonisolated static let gatePage = """
        <!doctype html><html><head><meta charset="utf-8"><title>Gate Fixture</title>
        <style>body { margin: 0; } video { display: block; width: 320px; height: 180px; background: #000; }</style></head>
        <body><video id="mp-video" src="/media/lens/clip-silent.mp4" loop playsinline></video>
        <script>
          \(qaWatcherScript)
          window.__gate = { on: false, plays: 0 };
          const v = document.getElementById('mp-video');
          v.addEventListener('play', () => { if (__gate.on) { __gate.plays++; setTimeout(() => v.pause(), 30); } });
          try { navigator.mediaSession.setActionHandler('play', () => { if (__gate.on) { __gate.plays++; } }); } catch (e) {}
          const tick = () => { __fx.frames++; v.requestVideoFrameCallback(tick); };
          v.requestVideoFrameCallback(tick);
        </script></body></html>
        """

    nonisolated static func qaPage(query: String) -> String {
        let kind = qaQueryValue(query, "case") ?? "plain"
        var wrap = "width:480px;height:270px;background:#000"
        var video = "width:100%;height:100%"
        var extra = ""
        switch kind {
        case "fit":
            wrap = "width:300px;height:300px;background:#000"
            if qaQueryValue(query, "fit") == "contain" { wrap = "width:500px;height:120px;background:#000" }
            video = "width:100%;height:100%;object-fit:\(qaQueryValue(query, "fit") ?? "fill");object-position:\(qaQueryValue(query, "pos") ?? "50% 50%")"
        case "huge": wrap = "width:3200px;height:1800px;background:#000"
        case "ultra":
            wrap = "width:640px;height:180px;background:#000"
            video = "width:100%;height:100%;object-fit:fill"
        case "tall":
            wrap = "width:200px;height:356px;background:#000"
            video = "width:100%;height:100%;object-fit:fill"
        case "hidden": video = "display:none"
        case "zero": video = "width:0;height:0"
        case "swap":
            return """
                <!doctype html><html><head><meta charset="utf-8"><title>Swap Fixture</title>
                <style>body { margin: 0; } .row { display: flex; gap: 20px; padding: 20px; } video { background: #000; }</style></head>
                <body><div class="row">
                  <video id="a" src="/media/lens/clip.mp4" loop playsinline width="300" height="169"></video>
                  <video id="b" src="/media/lens/clip.mp4" loop playsinline width="240" height="135"></video>
                </div>
                <script>\(qaWatcherScript)
                  const a = document.getElementById('a');
                  const tick = () => { __fx.frames++; a.requestVideoFrameCallback(tick); };
                  a.requestVideoFrameCallback(tick);
                </script></body></html>
                """
        case "frame":
            let src = qaQueryValue(query, "src") ?? "about:blank"
            return """
                <!doctype html><html><head><meta charset="utf-8"><title>Frame Fixture</title>
                <style>body { margin: 0; } iframe { border: 0; width: 520px; height: 300px; }</style></head>
                <body><iframe id="frame" src="\(src)" onload="__fx.frameReady = true"></iframe>
                <script>\(qaWatcherScript)</script></body></html>
                """
        default: break
        }
        extra = ""
        return """
            <!doctype html><html><head><meta charset="utf-8"><title>QA Video Fixture</title>
            <style>
              body { margin: 0; font: 14px sans-serif; }
              #top { height: 40px; background: #eef; }
              #wrap { position: relative; margin: 0 0 0 20px; overflow: visible; \(wrap) }
              #mp-video { display: block; \(video) }
              #ctl { display: block; margin: 8px 20px; width: 120px; height: 32px; }
              .tall { height: 1500px; }
            </style>
            <script>\(qaWatcherScript)</script></head>
            <body>
              <div id="top">Header</div>
              <div id="wrap"><video id="mp-video" src="/media/lens/clip.mp4" loop playsinline></video></div>
              <button id="ctl">Control</button>\(extra)
              <div class="tall"></div>
              <script>
                const v = document.getElementById('mp-video');
                const tick = () => { __fx.frames++; v.requestVideoFrameCallback(tick); };
                v.requestVideoFrameCallback(tick);
              </script>
            </body></html>
            """
    }
}
