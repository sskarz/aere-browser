@testable import Aere_Browser
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Fix round 2026-12-08, lessons #910–#929) The floating miniplayer shows a crop of the LIVE web view and never
/// touches the page: no style / attribute / node writes, no resize, no scroll. These tests drive the real path —
/// real tab switches, the real panel, real video decoding with `requestVideoFrameCallback` — against fixture pages
/// that watch themselves from the page world (a MutationObserver, resize / scroll / visibility counters, and a
/// framework-like player that rewrites its own inline styles whenever its box changes, as YouTube's does).
/// Nothing here depends on how the panel is built: the shown area is measured through AppKit (`visibleRect`,
/// view conversion) and Core Animation (layer conversion), which is what WebKit and the compositor see.
extension MediaE2ETests {
    // MARK: - Untouched page

    /// The page is never written to: zero mutations, zero `resize` / `scroll` events, the same `innerWidth`, the
    /// same scroll position and video box after a pop-out round trip, and the page's own control still takes a
    /// real click at the same place.
    func testMiniplayerNeverTouchesThePageAndReturnsItUnchanged() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLensFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }
        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/lens/untouched"))
        let wv = try webView(of: video)
        _ = try await evaluateJavaScript("window.scrollTo(0, 200); 0", in: wv)
        try await startLensPlayback(of: video, play: "document.getElementById('mp-video').play()", video: "#mp-video")
        let paneSize = wv.frame.size
        let before = try await lensPageGeometry(of: wv, video: "#mp-video", control: "#ctl")
        _ = try await evaluateJavaScript("window.__fx.arm()", in: wv)
        let armed = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("window.__fx.armed", in: wv)) as? Bool) == true
        }
        XCTAssertTrue(armed)

        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented, "Leaving the playing tab opens the miniplayer")
        let framesAtPopOut = try await evaluateJavaScript("window.__fx.frames", in: wv) as? Int ?? 0
        try await Task.sleep(for: .milliseconds(900)) // several 0.25 s polls
        let framesLater = try await evaluateJavaScript("window.__fx.frames", in: wv) as? Int ?? 0
        XCTAssertGreaterThanOrEqual(framesLater - framesAtPopOut, 10, "Frames are presented in the panel")

        XCTAssertEqual(wv.frame.size, paneSize, "The web view keeps its pane size in the panel (no page resize)")
        let during = try await lensPageGeometry(of: wv, video: "#mp-video", control: "#ctl")
        XCTAssertEqual(during.innerWidth, before.innerWidth, "innerWidth never changes while popped out")
        XCTAssertEqual(during.innerHeight, before.innerHeight, "innerHeight never changes while popped out")
        XCTAssertEqual(during.visibility, "visible", "The page stays visible in the panel")
        XCTAssertEqual(during.video, before.video, "The video stays where the page put it")

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: auto.miniplayer.panel))
        let back = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && wv.window === window && wv.superview is TabPaneView
        }
        XCTAssertTrue(back, "Back to Tab puts the web view back in its pane")
        try await Task.sleep(for: .milliseconds(600))

        let fx = try await lensJSON("JSON.stringify({ m: __fx.mutations, r: __fx.resizes, s: __fx.scrolls, v: __fx.vis, w: __fx.widths })", in: wv)
        let mutations = fx["m"] as? [String] ?? ["unreadable"]
        XCTAssertEqual(mutations, [], "Aere changed the page's DOM: \(mutations.prefix(12))")
        XCTAssertEqual(fx["r"] as? Int, 0, "The page got resize events (sizes: \(fx["w"] ?? []))")
        XCTAssertEqual(fx["s"] as? Int, 0, "The page got scroll events")
        XCTAssertFalse((fx["v"] as? [String] ?? []).contains("hidden"),
                       "The page went hidden during the pop-out: \(fx["v"] ?? [])")

        let after = try await lensPageGeometry(of: wv, video: "#mp-video", control: "#ctl")
        XCTAssertEqual(after.video, before.video, "Same video box after return")
        XCTAssertEqual(after.control, before.control, "Same control box after return")
        XCTAssertEqual(after.scrollY, before.scrollY, "Same scroll position after return")
        XCTAssertEqual(after.innerWidth, before.innerWidth)
        XCTAssertEqual(after.hitAtControl, "ctl", "elementFromPoint at the page's control is the control")
        XCTAssertEqual(wv.frame.size, paneSize)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))
        assertNoScaledAncestors(of: wv)

        // A real click on the page's own control still lands on it.
        let centre = NSPoint(x: before.control.midX * wv.pageZoom, y: before.control.midY * wv.pageZoom)
        driver.clickDirectly(wv, at: wv.convert(centre, to: nil))
        let clicked = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("window.__fx.ctlClicks || 0", in: wv)) as? Int) == 1
        }
        XCTAssertTrue(clicked, "A real click reaches the page's control after the round trip")
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - Framework-like player (YouTube-like)

    /// A player that sizes its `<video>` and controls from its own box on every resize and on a timer (YouTube's
    /// padding-top aspect box + `style="width;height;left;top"` on the video) keeps its own layout: no foreign
    /// style writes, the video keeps its box while popped out, and layout + controls equal the pre-pop-out state.
    func testMiniplayerFrameworkPlayerKeepsItsLayoutAndControls() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLensFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }
        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/lens/player"))
        let wv = try webView(of: video)
        try await startLensPlayback(of: video, play: "document.getElementById('fw-play').click()", video: "#fw-video")
        let before = try await lensJSON("window.__fw.snapshot()", in: wv)
        let videoBefore = try XCTUnwrap(Self.rect(before["video"]))
        XCTAssertGreaterThan(videoBefore.width * videoBefore.height, 1000, "The fixture player laid its video out")
        _ = try await evaluateJavaScript("window.__fw.arm()", in: wv)

        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)
        try await Task.sleep(for: .milliseconds(900))

        let during = try await lensJSON("window.__fw.snapshot()", in: wv)
        let videoDuring = Self.rect(during["video"]) ?? .zero
        XCTAssertEqual(videoDuring, videoBefore, "The player's video keeps its box while popped out (got \(videoDuring))")
        let foreignDuring = try await lensJSON("JSON.stringify({ f: __fw.foreign })", in: wv)["f"] as? [String] ?? []
        XCTAssertEqual(foreignDuring, [], "Aere wrote into the player's page: \(foreignDuring.prefix(12))")
        let shown = shownPageRect(of: wv, in: auto.miniplayer.panel)
        XCTAssertTrue(shown.map { Self.covers($0, videoDuring, slack: 2) } ?? false,
                      "The panel shows the player's video (shown \(String(describing: shown)), video \(videoDuring))")

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: auto.miniplayer.panel))
        let back = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && wv.window === window }
        XCTAssertTrue(back)
        try await Task.sleep(for: .milliseconds(700)) // the player's own timer runs at least twice

        let after = try await lensJSON("window.__fw.snapshot()", in: wv)
        for key in ["video", "player", "controls", "fill", "caption", "button"] {
            XCTAssertEqual(Self.rect(after[key]), Self.rect(before[key]), "\(key) box after the round trip")
        }
        XCTAssertEqual(after["styles"] as? [String], before["styles"] as? [String], "The player's own inline styles")
        XCTAssertEqual(after["scrollY"] as? Double, before["scrollY"] as? Double)
        let tail = try await lensJSON("JSON.stringify({ f: __fw.foreign, r: __fw.resizes, l: __fw.layouts })", in: wv)
        XCTAssertEqual(tail["f"] as? [String] ?? ["unreadable"], [], "Foreign writes after the round trip")
        XCTAssertEqual(tail["r"] as? Int, 0, "The player saw resize events")

        // The control bar works where it was: elementFromPoint, then a real click pauses through the page's button.
        let button = try XCTUnwrap(Self.rect(before["button"]))
        let hit = try await evaluateJavaScript(
            "(document.elementFromPoint(\(button.midX), \(button.midY)) || {}).id || ''", in: wv) as? String
        XCTAssertEqual(hit, "fw-play", "The player's button is under its own box")
        driver.clickDirectly(wv, at: wv.convert(NSPoint(x: button.midX * wv.pageZoom, y: button.midY * wv.pageZoom), to: nil))
        let paused = await waitUntilAsync(timeout: 5) {
            ((try? await self.evaluateJavaScript("document.getElementById('fw-video').paused", in: wv)) as? Bool) == true
        }
        XCTAssertTrue(paused, "A real click on the player's own button pauses it")
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - Real playback in the panel

    /// Frames keep being presented in the panel (not only time advancing), the page stays visible, the HUD acts on
    /// the real element, and playback is continuous across the return. Once with a video that has an (inaudible)
    /// audio track and once with a video without one (WebKit pauses silent video in hidden pages, #131).
    func testMiniplayerPlaysLiveInThePanelAndContinuesAfterReturn() async throws {
        for silent in [false, true] {
            try await scenario("live playback, \(silent ? "silent" : "audio track") video") {
                try await self.checkLivePlayback(silent: silent)
            }
        }
    }

    private func checkLivePlayback(silent: Bool) async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLensFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }
        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/lens/player\(silent ? "?silent=1" : "")"))
        let wv = try webView(of: video)
        try await startLensPlayback(of: video, play: "document.getElementById('fw-play').click()", video: "#fw-video")
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)
        let panel = auto.miniplayer.panel
        try await Task.sleep(for: .milliseconds(400))

        let a = try await playbackSample(of: wv)
        try await Task.sleep(for: .milliseconds(1700))
        let b = try await playbackSample(of: wv)
        XCTAssertGreaterThan(b.time, a.time + 1.0, "currentTime advances in the panel (\(a.time) → \(b.time))")
        XCTAssertFalse(b.paused, "The video plays in the panel")
        XCTAssertEqual(b.visibility, "visible", "The page is visible in the panel")
        XCTAssertGreaterThanOrEqual(b.frames - a.frames, 15,
                                    "Video frames are presented in the panel (rVFC \(a.frames) → \(b.frames))")
        XCTAssertGreaterThan(b.video.width * b.video.height, 1000, "The video has its box (\(b.video))")
        let shown = shownPageRect(of: wv, in: panel)
        XCTAssertTrue(shown.map { Self.covers($0, b.video, slack: 2) } ?? false,
                      "The panel shows the video (shown \(String(describing: shown)), video \(b.video))")

        // The HUD acts on the real element.
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerPlayPauseButton", in: panel))
        let pausedByHUD = await waitUntilAsync(timeout: 5) { (try? await self.playbackSample(of: wv))?.paused == true }
        XCTAssertTrue(pausedByHUD, "HUD pause pauses the page's video")
        let pausedValue = await waitUntil(timeout: 3) {
            panel.playPauseButton.accessibilityValue() as? String == "paused"
        }
        XCTAssertTrue(pausedValue)
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerPlayPauseButton", in: panel))
        let resumedByHUD = await waitUntilAsync(timeout: 5) { (try? await self.playbackSample(of: wv))?.paused == false }
        XCTAssertTrue(resumedByHUD, "HUD play resumes the page's video")
        let beforeSkip = try await playbackSample(of: wv)
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerSkipForwardButton", in: panel))
        let skipped = await waitUntilAsync(timeout: 5) {
            ((try? await self.playbackSample(of: wv))?.time ?? 0) >= beforeSkip.time + 10
        }
        XCTAssertTrue(skipped, "HUD skip forward moves the real element by 10 s")
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerSkipBackButton", in: panel))
        let skippedBack = await waitUntilAsync(timeout: 5) {
            ((try? await self.playbackSample(of: wv))?.time ?? 99) < beforeSkip.time + 5
        }
        XCTAssertTrue(skippedBack, "HUD skip back moves the real element back")
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMuteButton", in: panel))
        let hostedTab = try XCTUnwrap(video as? WebKitTab)
        let muted = await waitUntil(timeout: 5) {
            hostedTab.state.isAudioMuted && panel.muteButton.accessibilityValue() as? String == "muted"
        }
        XCTAssertTrue(muted, "HUD mute mutes the tab")
        let domMuted = try await evaluateJavaScript("document.getElementById('fw-video').muted", in: wv) as? Bool
        XCTAssertEqual(domMuted, false, "The page can't see the mute (#2345)")
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMuteButton", in: panel))
        let unmuted = await waitUntil(timeout: 5) {
            !hostedTab.state.isAudioMuted && panel.muteButton.accessibilityValue() as? String == "unmuted"
        }
        XCTAssertTrue(unmuted)

        // Return: playback is continuous (no jump back, still playing, still presenting frames).
        let beforeReturn = try await playbackSample(of: wv)
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: panel))
        let back = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && wv.window === window }
        XCTAssertTrue(back)
        try await Task.sleep(for: .milliseconds(800))
        let afterReturn = try await playbackSample(of: wv)
        XCTAssertGreaterThan(afterReturn.time, beforeReturn.time, "Time did not jump back across the return")
        XCTAssertFalse(afterReturn.paused, "Still playing after the return")
        XCTAssertGreaterThan(afterReturn.frames, beforeReturn.frames, "Frames keep coming after the return")
        XCTAssertEqual(afterReturn.video, b.video, "Same video box after the return")
        browser.closeTab(id: video.id)
    }

    // MARK: - Crop geometry

    /// The video's box maps aspect-fit into the viewport; the web view keeps its pane size throughout; AppKit's
    /// visible rect (what WebKit is told is on screen) is the video; resizing the panel re-maps without touching
    /// the web view; the player moving in the page is followed within a poll; a video partly scrolled off shows
    /// its visible part; after return nothing scaled is left around the web view.
    func testMiniplayerCropFollowsTheVideoWithoutResizingTheWebView() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLensFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }
        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/lens/untouched"))
        let wv = try webView(of: video)
        _ = try await evaluateJavaScript("window.scrollTo(0, 200); 0", in: wv)
        try await startLensPlayback(of: video, play: "document.getElementById('mp-video').play()", video: "#mp-video")
        let paneSize = wv.frame.size
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)
        let panel = auto.miniplayer.panel

        /// The web view's visible rect, as a page (CSS px) rect.
        func visibleCSS() -> CGRect { Self.cssRect(fromView: wv.visibleRect, of: wv) }
        func videoCSS() async throws -> CGRect {
            try await lensPageGeometry(of: wv, video: "#mp-video", control: "#ctl").visibleVideo
        }

        var target = try await videoCSS()
        let cropped = await waitUntil(timeout: 3) { Self.near(visibleCSS(), target, 1.5) }
        XCTAssertTrue(cropped, "visibleRect is the video (visible \(visibleCSS()), video \(target))")
        XCTAssertEqual(wv.frame.size, paneSize, "Pane size kept in the panel")
        assertAspectFit(of: wv, video: target, in: panel)

        // Resizing the panel re-maps the crop; the web view is not resized.
        panel.resizeViewport(width: 480)
        XCTAssertEqual(wv.frame.size, paneSize, "Pane size kept after a panel resize")
        XCTAssertTrue(Self.near(visibleCSS(), target, 1.5), "Still the video after a resize: \(visibleCSS())")
        assertAspectFit(of: wv, video: target, in: panel)

        // The player moves inside the page (the page's own doing): followed within a poll.
        _ = try await evaluateJavaScript(
            "document.getElementById('player').style.marginLeft = '140px'; document.getElementById('top').style.height = '360px'; 0",
            in: wv)
        target = try await videoCSS()
        let followed = await waitUntil(timeout: 0.8) { Self.near(visibleCSS(), target, 1.5) }
        XCTAssertTrue(followed, "The crop follows a moved player within a poll (visible \(visibleCSS()), video \(target))")
        assertAspectFit(of: wv, video: target, in: panel)

        // Partly scrolled off (the page scrolls itself): the visible part is shown, letterboxed.
        _ = try await evaluateJavaScript("window.scrollTo(0, window.scrollY + 250); 0", in: wv)
        target = try await videoCSS()
        let full = try await lensPageGeometry(of: wv, video: "#mp-video", control: "#ctl").video
        XCTAssertLessThan(target.height, full.height - 50, "The fixture scrolled the video partly off the top")
        let partial = await waitUntil(timeout: 0.8) { Self.near(visibleCSS(), target, 1.5) }
        XCTAssertTrue(partial, "Only the visible part is shown (visible \(visibleCSS()), part \(target))")
        XCTAssertEqual(wv.frame.size, paneSize)

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: panel))
        let back = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && wv.window === window && wv.superview is TabPaneView
        }
        XCTAssertTrue(back)
        XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero, "Back at its pane's bounds")
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))
        assertNoScaledAncestors(of: wv)
        XCTAssertEqual(visibleCSS().size, Self.cssRect(fromView: wv.bounds, of: wv).size, "The whole page is visible again")
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - The real app's tab switch (blend ghost)

    /// In the real app a tab switch keeps the leaving page in a ghost view under the incoming one for 0.10 s (#484),
    /// so the web view is still in the window when the miniplayer asks for it. The miniplayer takes it from the ghost
    /// in the same turn (the blend lands, nothing is left in the ghost), without resizing it, and the page never
    /// leaves a visible window on the way. (Under the test host transitions are instant unless a hook is set: this
    /// test sets `AereMotion.durationOverride` and holds the clock.)
    func testMiniplayerTakesTheLeavingPageFromTheTabBlendInTheSameTurn() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerLensFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let container = browser.rootView.container

        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let video = try await openTabAndWait(fixtureURL("/media/lens/untouched"))
        let wv = try webView(of: video)
        try await startLensPlayback(of: video, play: "document.getElementById('mp-video').play()", video: "#mp-video")
        let paneSize = wv.frame.size
        let before = try await lensPageGeometry(of: wv, video: "#mp-video", control: "#ctl")

        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        let started = container.tabBlendsStarted
        browser.selectTab(id: other.id)
        // Same turn: the blend began with the leaving page in its ghost, and the miniplayer took it from there.
        XCTAssertEqual(container.tabBlendsStarted, started + 1, "The real app's tab switch blend ran")
        XCTAssertTrue(wv.superview === auto.miniplayer.panel.lensView, "Taken into the panel in the same turn")
        XCTAssertTrue(wv.window === auto.miniplayer.panel, "Never out of a window on the way")
        XCTAssertNil(container.blendGhostWebView, "Nothing is left in the ghost: the blend landed")
        XCTAssertEqual(container.tabBlendsStarted, container.tabBlendsFinished)
        XCTAssertEqual(wv.frame.size, paneSize, "Taken at its pane size")
        AereMotion.finishAll()
        AereMotion.holdsClock = false
        AereMotion.durationOverride = nil

        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)
        let target = before.visibleVideo
        let cropped = await waitUntil(timeout: 3) {
            Self.near(Self.cssRect(fromView: wv.visibleRect, of: wv), target, 1.5)
        }
        XCTAssertTrue(cropped, "The panel shows the video (visible \(Self.cssRect(fromView: wv.visibleRect, of: wv)))")
        let playing = try await evaluateJavaScript("!document.getElementById('mp-video').paused", in: wv) as? Bool
        XCTAssertEqual(playing, true)

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: auto.miniplayer.panel))
        let back = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && wv.window === window && wv.superview is TabPaneView
        }
        XCTAssertTrue(back)
        XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero)
        let after = try await lensPageGeometry(of: wv, video: "#mp-video", control: "#ctl")
        XCTAssertEqual(after.video, before.video)
        XCTAssertEqual(after.scrollY, before.scrollY)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - Measuring helpers

    struct LensPageGeometry: Equatable {
        var video: CGRect
        var visibleVideo: CGRect
        var control: CGRect
        var scrollY: Double
        var innerWidth: Double
        var innerHeight: Double
        var visibility: String
        var hitAtControl: String
    }

    func lensPageGeometry(of wv: WKWebView, video: String, control: String) async throws -> LensPageGeometry {
        let dict = try await lensJSON("""
            (() => {
              const box = (el) => { const r = el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; };
              const v = document.querySelector('\(video)'), c = document.querySelector('\(control)');
              const r = v.getBoundingClientRect();
              const l = Math.max(0, r.left), t = Math.max(0, r.top);
              const vis = [l, t, Math.max(0, Math.min(innerWidth, r.right) - l), Math.max(0, Math.min(innerHeight, r.bottom) - t)];
              const cr = c.getBoundingClientRect();
              const hit = document.elementFromPoint(cr.left + cr.width / 2, cr.top + cr.height / 2);
              return JSON.stringify({ video: box(v), visibleVideo: vis, control: box(c), scrollY: scrollY,
                innerWidth: innerWidth, innerHeight: innerHeight, visibility: document.visibilityState,
                hit: hit ? (hit.id || hit.nodeName) : '' });
            })()
            """, in: wv)
        return LensPageGeometry(
            video: Self.rect(dict["video"]) ?? .null,
            visibleVideo: Self.rect(dict["visibleVideo"]) ?? .null,
            control: Self.rect(dict["control"]) ?? .null,
            scrollY: (dict["scrollY"] as? NSNumber)?.doubleValue ?? -1,
            innerWidth: (dict["innerWidth"] as? NSNumber)?.doubleValue ?? -1,
            innerHeight: (dict["innerHeight"] as? NSNumber)?.doubleValue ?? -1,
            visibility: dict["visibility"] as? String ?? "",
            hitAtControl: dict["hit"] as? String ?? ""
        )
    }

    struct PlaybackSample {
        var time: Double
        var paused: Bool
        var frames: Int
        var visibility: String
        var video: CGRect
    }

    func playbackSample(of wv: WKWebView) async throws -> PlaybackSample {
        let dict = try await lensJSON("""
            (() => { const v = document.getElementById('fw-video'); const r = v.getBoundingClientRect();
              return JSON.stringify({ t: v.currentTime, p: v.paused, f: window.__fw.frames, vis: document.visibilityState,
                video: [r.left, r.top, r.width, r.height] }); })()
            """, in: wv)
        return PlaybackSample(time: (dict["t"] as? NSNumber)?.doubleValue ?? -1, paused: dict["p"] as? Bool ?? true,
                              frames: dict["f"] as? Int ?? -1, visibility: dict["vis"] as? String ?? "",
                              video: Self.rect(dict["video"]) ?? .zero)
    }

    func lensJSON(_ script: String, in wv: WKWebView) async throws -> [String: Any] {
        let raw = try await evaluateJavaScript(script, in: wv)
        guard let text = raw as? String, let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            XCTFail("Unreadable page answer: \(String(describing: raw))")
            return [:]
        }
        return object
    }

    static func rect(_ value: Any?) -> CGRect? {
        guard let numbers = value as? [NSNumber], numbers.count == 4 else { return nil }
        let r = CGRect(x: numbers[0].doubleValue, y: numbers[1].doubleValue,
                       width: numbers[2].doubleValue, height: numbers[3].doubleValue)
        // Page boxes come back with fractions; compare at a quarter pixel.
        return CGRect(x: (r.minX * 4).rounded() / 4, y: (r.minY * 4).rounded() / 4,
                      width: (r.width * 4).rounded() / 4, height: (r.height * 4).rounded() / 4)
    }

    static func near(_ a: CGRect, _ b: CGRect, _ slack: CGFloat) -> Bool {
        !a.isNull && !b.isNull && abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack
            && abs(a.maxX - b.maxX) <= slack && abs(a.maxY - b.maxY) <= slack
    }

    /// `outer` contains `inner` (within `slack`) and `inner` has an area.
    static func covers(_ outer: CGRect, _ inner: CGRect, slack: CGFloat) -> Bool {
        inner.width >= 1 && inner.height >= 1 && outer.minX <= inner.minX + slack && outer.minY <= inner.minY + slack
            && outer.maxX >= inner.maxX - slack && outer.maxY >= inner.maxY - slack
    }

    /// Points per CSS pixel of `wv` (its page zoom; the tests never magnify).
    static func cssScale(of wv: WKWebView) -> CGFloat { max(0.01, wv.pageZoom) }

    /// A rect in the web view's own coordinates → page CSS px (top-left origin).
    static func cssRect(fromView rect: CGRect, of wv: WKWebView) -> CGRect {
        guard !rect.isNull, !rect.isEmpty else { return .null }
        let s = cssScale(of: wv)
        let y = wv.isFlipped ? rect.minY : wv.bounds.height - rect.maxY
        return CGRect(x: rect.minX / s, y: y / s, width: rect.width / s, height: rect.height / s)
    }

    /// The part of the page (CSS px) the panel's viewport maps onto, by AppKit's geometry (bounds scaling, frames)
    /// and, when the layers carry extra transforms, by Core Animation's: the smaller of the two is what both agree
    /// is on show. Nil when the web view isn't in the panel.
    func shownPageRect(of wv: WKWebView, in panel: MiniplayerPanel) -> CGRect? {
        guard wv.window === panel else { return nil }
        let viewport = panel.viewportContainer
        let appKit = wv.convert(viewport.bounds, from: viewport).intersection(wv.bounds)
        var shown = Self.cssRect(fromView: appKit, of: wv)
        if let webLayer = wv.layer, let viewportLayer = viewport.layer {
            let layerRect = webLayer.convert(viewportLayer.bounds, from: viewportLayer).intersection(webLayer.bounds)
            let byLayers = Self.cssRect(fromView: layerRect, of: wv)
            // Sizes are orientation-free: Core Animation and AppKit must agree on how much of the page is shown.
            if !byLayers.isNull, abs(byLayers.width - shown.width) > 2 || abs(byLayers.height - shown.height) > 2 {
                shown = CGRect(origin: shown.origin, size: CGSize(width: min(shown.width, byLayers.width),
                                                                  height: min(shown.height, byLayers.height)))
                XCTFail("AppKit and Core Animation disagree on the shown page area: \(appKit) vs \(layerRect)")
            }
        }
        return shown
    }

    /// The video maps aspect-fit into the viewport: it touches both sides on one axis and is centred on the other.
    func assertAspectFit(of wv: WKWebView, video: CGRect, in panel: MiniplayerPanel,
                         file: StaticString = #filePath, line: UInt = #line) {
        let viewport = panel.viewportContainer.bounds
        let s = Self.cssScale(of: wv)
        let pts = CGRect(x: video.minX * s, y: video.minY * s, width: video.width * s, height: video.height * s)
        let inView = wv.isFlipped ? pts : CGRect(x: pts.minX, y: wv.bounds.height - pts.maxY, width: pts.width, height: pts.height)
        let mapped = panel.viewportContainer.convert(inView, from: wv)
        guard mapped.width > 1, mapped.height > 1, viewport.width > 1, viewport.height > 1 else {
            XCTFail("The video maps to nothing in the viewport: \(mapped) in \(viewport)", file: file, line: line)
            return
        }
        let fitsWidth = abs(mapped.width - viewport.width) <= 1.5 && mapped.height <= viewport.height + 1.5
        let fitsHeight = abs(mapped.height - viewport.height) <= 1.5 && mapped.width <= viewport.width + 1.5
        XCTAssertTrue(fitsWidth || fitsHeight, "Aspect-fit: \(mapped) in \(viewport)", file: file, line: line)
        XCTAssertEqual(mapped.midX, viewport.midX, accuracy: 1.5, "Centred horizontally", file: file, line: line)
        XCTAssertEqual(mapped.midY, viewport.midY, accuracy: 1.5, "Centred vertically", file: file, line: line)
        XCTAssertEqual(mapped.width / mapped.height, video.width / video.height, accuracy: 0.02,
                       "Uniform scale", file: file, line: line)
    }

    /// No view the web view lives in scales its contents (bounds size == frame size) and nothing is transformed.
    func assertNoScaledAncestors(of wv: WKWebView, file: StaticString = #filePath, line: UInt = #line) {
        var view: NSView? = wv.superview
        while let current = view {
            XCTAssertEqual(current.bounds.size.width, current.frame.size.width, accuracy: 0.5,
                           "\(type(of: current)) scales its contents", file: file, line: line)
            XCTAssertEqual(current.bounds.size.height, current.frame.size.height, accuracy: 0.5,
                           "\(type(of: current)) scales its contents", file: file, line: line)
            view = current.superview
        }
    }

    func startLensPlayback(of tab: BrowserTabHandle, play: String, video: String) async throws {
        let wv = try webView(of: tab)
        _ = try await evaluateJavaScript("\(play); 0", in: wv)
        let playing = await waitUntilAsync(timeout: 8) {
            let domPlaying = (try? await self.evaluateJavaScript("!document.querySelector('\(video)').paused", in: wv) as? Bool) == true
            return domPlaying && tab.state.media?.isPlaying == true && tab.state.media?.canAutoPictureInPicture == true
        }
        XCTAssertTrue(playing, "Expected \(video) to start playing")
    }

    // MARK: - Fixtures

    func registerLensFixtureRoutes() {
        fixtureServer.registerRoute("/media/lens/clip.mp4") { request in
            LocalHTTPFixtureServer.ranged(.init(contentType: "video/mp4", body: Self.lensClipMP4), for: request)
        }
        fixtureServer.registerRoute("/media/lens/clip-silent.mp4") { request in
            LocalHTTPFixtureServer.ranged(.init(contentType: "video/mp4", body: Self.lensSilentClipMP4), for: request)
        }
        fixtureServer.registerRoute("/media/lens/untouched") { _ in .html(Self.untouchedPage) }
        fixtureServer.registerRoute("/media/lens/player") { request in
            .html(Self.playerPage(silent: request.query.contains("silent=1")))
        }
    }

    /// A plain page that watches itself: every DOM mutation, resize, scroll and visibility change after `arm()`.
    nonisolated static let untouchedPage = """
        <!doctype html><html><head><meta charset="utf-8"><title>Untouched Video Fixture</title>
        <style>
          body { margin: 0; font: 14px sans-serif; }
          #top { height: 300px; background: #eef; }
          #player { position: relative; margin: 0 0 0 40px; width: 480px; height: 270px; background: #000; }
          #player video { position: absolute; left: 0; top: 0; width: 100%; height: 100%; }
          #ctl { display: block; margin: 8px 40px; width: 120px; height: 32px; }
          .tall { height: 1600px; }
        </style>
        <script>
          window.__fx = { mutations: [], resizes: 0, scrolls: 0, vis: [], widths: [], armed: false, frames: 0, ctlClicks: 0 };
          new MutationObserver((list) => {
            if (!__fx.armed) { return; }
            for (const m of list) {
              __fx.mutations.push(m.type + ':' + (m.target.id || m.target.nodeName) + ':' + (m.attributeName || ''));
            }
          }).observe(document.documentElement, { attributes: true, childList: true, subtree: true, characterData: true });
          addEventListener('resize', () => { if (__fx.armed) { __fx.resizes++; __fx.widths.push(innerWidth + 'x' + innerHeight); } });
          addEventListener('scroll', () => { if (__fx.armed) { __fx.scrolls++; } });
          document.addEventListener('visibilitychange', () => { if (__fx.armed) { __fx.vis.push(document.visibilityState); } });
          // Armed two animation frames later: a scroll event from the test's own scrollTo (dispatched at the next
          // rendering update) is not counted as Aere's.
          __fx.arm = () => {
            requestAnimationFrame(() => requestAnimationFrame(() => {
              __fx.mutations = []; __fx.resizes = 0; __fx.scrolls = 0; __fx.vis = []; __fx.widths = []; __fx.armed = true;
            }));
            return 0;
          };
        </script></head>
        <body>
          <div id="top">Header</div>
          <div id="player"><video id="mp-video" src="/media/lens/clip.mp4" loop playsinline></video></div>
          <button id="ctl" onclick="window.__fx.ctlClicks++">Control</button>
          <div class="tall"></div>
          <script>
            const v = document.getElementById('mp-video');
            const tick = () => { __fx.frames++; v.requestVideoFrameCallback(tick); };
            v.requestVideoFrameCallback(tick);
          </script>
        </body></html>
        """

    /// A YouTube-like player: a padding-top aspect box, an absolutely positioned player, and a script that sizes
    /// the `<video>` (`width; height; left; top`) and its controls from the player's box on every `resize` and on
    /// a 250 ms timer, writing only when the box changed. A MutationObserver reports any style or DOM change the
    /// player didn't make itself (`__fw.foreign`): its own writes are taken out with `takeRecords()`.
    nonisolated static func playerPage(silent: Bool) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>Framework Player Fixture</title>
        <style>
          body { margin: 0; font: 13px sans-serif; }
          #masthead { height: 56px; background: #f2f2f2; }
          #columns { display: flex; padding: 0 24px; gap: 24px; }
          #primary { flex: 1; min-width: 0; }
          #secondary { width: 260px; flex: none; height: 600px; background: #fafafa; }
          #player-outer { position: relative; width: 100%; padding-top: 56.25%; }
          #player { position: absolute; top: 0; left: 0; width: 100%; height: 100%; background: #000; overflow: hidden; }
          #video-container { position: relative; width: 100%; height: 100%; }
          #fw-video { position: absolute; }
          #controls { position: absolute; left: 12px; bottom: 6px; height: 40px; }
          #progress { height: 4px; background: #555; position: relative; }
          #progress-fill { position: absolute; left: 0; top: 0; height: 4px; background: #c00; }
          #caption { position: absolute; left: 0; color: #fff; }
          #fw-play { position: absolute; left: 0; bottom: 0; width: 60px; height: 24px; }
        </style></head>
        <body>
          <div id="masthead">Masthead</div>
          <div id="columns">
            <div id="primary">
              <div id="player-outer"><div id="player">
                <div id="video-container"><video id="fw-video" src="/media/lens/\(silent ? "clip-silent" : "clip").mp4" playsinline loop></video></div>
                <div id="controls"><div id="progress"><div id="progress-fill"></div></div><div id="caption">Caption</div><button id="fw-play">Play</button></div>
              </div></div>
              <h1 id="title">Video title</h1>
            </div>
            <div id="secondary">Up next</div>
          </div>
          <script>
          (() => {
            const fw = window.__fw = { layouts: 0, foreign: [], frames: 0, resizes: 0, armed: false, last: '' };
            const $ = (id) => document.getElementById(id);
            const v = $('fw-video'), player = $('player'), controls = $('controls'), fill = $('progress-fill'), caption = $('caption');
            const handle = (list) => {
              if (!fw.armed) { return; }
              for (const m of list) { fw.foreign.push(m.type + ':' + (m.target.id || m.target.nodeName) + ':' + (m.attributeName || '')); }
            };
            const observer = new MutationObserver(handle);
            observer.observe(document.documentElement, { attributes: true, childList: true, subtree: true, characterData: true });
            const write = (el, props) => {
              handle(observer.takeRecords());
              for (const k in props) { el.style[k] = props[k]; }
              observer.takeRecords();
            };
            const layout = () => {
              const p = player.getBoundingClientRect();
              const w = Math.round(p.width), h = Math.round(p.height);
              if (fw.last === w + 'x' + h) { return; }
              fw.last = w + 'x' + h;
              fw.layouts++;
              write(v, { width: w + 'px', height: h + 'px', left: '0px', top: '0px' });
              write(controls, { width: Math.max(0, w - 24) + 'px' });
              write(fill, { width: Math.round(Math.max(0, w - 24) * 0.4) + 'px' });
              write(caption, { top: -Math.round(h * 0.5) + 'px' });
            };
            addEventListener('resize', () => { fw.resizes += fw.armed ? 1 : 0; layout(); });
            setInterval(layout, 250);
            layout();
            $('fw-play').addEventListener('click', () => { if (v.paused) { v.play(); } else { v.pause(); } });
            const tick = () => { fw.frames++; v.requestVideoFrameCallback(tick); };
            v.requestVideoFrameCallback(tick);
            const box = (el) => { const r = el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; };
            fw.arm = () => { fw.foreign = []; fw.resizes = 0; fw.armed = true; return 0; };
            fw.snapshot = () => JSON.stringify({
              video: box(v), player: box(player), controls: box(controls), fill: box(fill), caption: box(caption),
              button: box($('fw-play')), styles: [v, controls, fill, caption].map((el) => el.getAttribute('style') || ''),
              scrollY: scrollY
            });
          })();
          </script>
        </body></html>
        """
    }

    /// 40 s, 30 fps, 160×90 H.264 with an inaudible AAC track (two steps of amplitude, as `sampleMP4`, #131).
    nonisolated static let lensClipMP4: Data = makeLensClip(withAudio: true)
    /// The same picture with no audio track (WebKit's power rules for silent video apply).
    nonisolated static let lensSilentClipMP4: Data = makeLensClip(withAudio: false)

    nonisolated static func makeLensClip(withAudio: Bool) -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aere-lens-clip-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return Data() }
        let width = 160, height = 90, fps = 30, seconds = 40
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(videoInput) else { return Data() }
        writer.add(videoInput)
        let sampleRate = 44_100
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        audioInput.expectsMediaDataInRealTime = false
        var pcm = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                              mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
                                              mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var audioFormat: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &pcm, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
        let hasAudio = withAudio && audioFormat != nil && writer.canAdd(audioInput)
        if hasAudio { writer.add(audioInput) }
        guard writer.startWriting() else { return Data() }
        writer.startSession(atSourceTime: .zero)

        let frames = fps * seconds
        let group = DispatchGroup()
        nonisolated(unsafe) var nextFrame = 0
        group.enter()
        videoInput.requestMediaDataWhenReady(on: DispatchQueue(label: "aere.fixture.lens.video")) {
            while videoInput.isReadyForMoreMediaData {
                var buffer: CVPixelBuffer?
                guard nextFrame < frames, let pool = adaptor.pixelBufferPool,
                      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    let stride = CVPixelBufferGetBytesPerRow(buffer)
                    let pixels = base.assumingMemoryBound(to: UInt8.self)
                    let bar = (nextFrame * 4) % width
                    for y in 0..<height {
                        let row = pixels + y * stride
                        for x in 0..<width {
                            let p = row + x * 4
                            let hit = abs(x - bar) < 6
                            p[0] = hit ? 40 : 225; p[1] = hit ? 40 : 225; p[2] = hit ? 210 : 225; p[3] = 255
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(nextFrame), timescale: CMTimeScale(fps)))
                nextFrame += 1
            }
        }
        if hasAudio, let audioFormat {
            let chunk = sampleRate / 10
            let chunks = seconds * 10
            nonisolated(unsafe) var nextChunk = 0
            group.enter()
            audioInput.requestMediaDataWhenReady(on: DispatchQueue(label: "aere.fixture.lens.audio")) {
                while audioInput.isReadyForMoreMediaData {
                    guard nextChunk < chunks else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    let start = nextChunk * chunk
                    var samples = (0..<chunk).map { i in
                        Int16((sin(Double(start + i) * 2 * .pi * 440 / Double(sampleRate)) * 2).rounded())
                    }
                    var block: CMBlockBuffer?
                    let bytes = chunk * 2
                    var sampleBuffer: CMSampleBuffer?
                    if CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
                                                          blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                          dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                          blockBufferOut: &block) == noErr, let block,
                       samples.withUnsafeMutableBytes({ raw in
                           CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                                         offsetIntoDestination: 0, dataLength: bytes)
                       }) == noErr {
                        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                            allocator: nil, dataBuffer: block, formatDescription: audioFormat, sampleCount: chunk,
                            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
                            packetDescriptions: nil, sampleBufferOut: &sampleBuffer)
                    }
                    guard let sampleBuffer, audioInput.append(sampleBuffer) else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    nextChunk += 1
                }
            }
        }
        guard group.wait(timeout: .now() + 30) == .success else {
            writer.cancelWriting()
            return Data()
        }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 15)
        return (try? Data(contentsOf: url)) ?? Data()
    }
}
