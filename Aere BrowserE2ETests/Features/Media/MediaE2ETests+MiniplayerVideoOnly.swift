@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (PiP build 2026-12-08, lessons #964–#969; docs/features/pip-zen-2026-12-08.md "Build") The production miniplayer:
/// WebKit's video-only presentation (technique A) in Aere's panel, every way out of it, the fallback (crop lens +
/// scoped style sheet, technique B) when A is unavailable or times out, Arc's pointer hiding over the panel (counted
/// by the test cursor sink, never the real cursor), and the event router's ownership rules.
///
/// Safety: under the XCTest host the interception is installed and verified before any presentation request, every
/// unclaimed presentation is swallowed, and each test checks that no window other than the panel appeared for this
/// process (window-list metadata only: no Screen Recording prompt).
extension MediaE2ETests {
    /// The lens tests (#910–#929) now test the fallback: A is reported unavailable, so the crop lens + style sheet run.
    func forceMiniplayerFallback(_ reason: String = "test: fallback forced") {
        VideoOnlyPresentation.forcedUnavailableReason = reason
    }

    // MARK: - Every exit of the video-only presentation

    enum VideoOnlyExit: String, CaseIterable {
        case backToTab, closeKeepingAudio, pageExits, navigation, tabClosed, replacement, controllerTearDown, windowClosed
    }

    /// Every way out of the video-only presentation: the panel goes, WebKit's container leaves it, the video is inline
    /// again (or gone with its page), nothing unclaimed was presented and no other window ever appeared.
    func testMiniplayerVideoOnlyEveryExitPath() async throws {
        for exit in VideoOnlyExit.allCases {
            try await scenario("video-only exit: \(exit.rawValue)") {
                try await self.runVideoOnlyExit(exit)
            }
        }
    }

    private func runVideoOnlyExit(_ exit: VideoOnlyExit) async throws {
        let env = try await videoOnlyStart()
        defer { AereSettings.shared.setAutoPictureInPicture(false) }
        let miniplayer = env.auto.miniplayer
        let panel = miniplayer.panel
        let swallowedBefore = VideoOnlyPresentation.shared.swallowedPresentations
        let endingsBefore = miniplayer.videoOnlyEndings.count
        let before = try await spikePlayback(env.wv)

        var expectsInline = true
        var expectsPlaying = true
        switch exit {
        case .backToTab:
            XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: panel))
            let shown = await waitUntil(timeout: 3) { env.browser.selectedTabID == env.tab.id }
            XCTAssertTrue(shown, "Back to Tab shows the tab")
        case .closeKeepingAudio:
            // (2026-12-09) The minimize button keeps playing; × pauses.
            XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMinimizeButton", in: panel))
        case .pageExits:
            expectsPlaying = false // the page decides
            _ = try await evaluateJavaScript("document.getElementById('sp-video').webkitSetPresentationMode('inline'); 0", in: env.wv)
        case .navigation:
            expectsInline = false
            expectsPlaying = false
            _ = try await evaluateJavaScript("location.href = '\(fixtureURL("/page-b").absoluteString)'; 0", in: env.wv)
        case .tabClosed:
            expectsInline = false
            expectsPlaying = false
            env.browser.closeTab(id: env.tab.id)
            XCTAssertFalse(panel.isVisible, "Closing the tab takes the panel down at once (#957 / #958)")
        case .replacement:
            // A second playing video leaves the window: it replaces the first, which goes back inline at once.
            let second = try await openTabAndWait(fixtureURL("/media/spike/overlay?silent=1"))
            let secondWV = try webView(of: second)
            try await startSpikePlayback(second, secondWV)
            env.browser.selectTab(id: env.other.id)
            let replaced = await waitUntil(timeout: 8) { miniplayer.hostedItemID == second.id && miniplayer.isPresented }
            XCTAssertTrue(replaced, "The second video replaces the first in the panel")
            XCTAssertEqual(miniplayer.presentation, .videoOnly)
            XCTAssertTrue(Self.descendants(of: panel.contentView ?? NSView()).contains {
                NSStringFromClass(type(of: $0)) == "WebVideoViewContainer"
            }, "WebKit's container of the second video is in the panel")
        case .controllerTearDown:
            // What the app's will-terminate observer and the window's teardown call.
            miniplayer.tearDown()
            XCTAssertFalse(panel.isVisible, "Teardown takes the panel down at once")
        case .windowClosed:
            expectsPlaying = false
            env.window.close()
            XCTAssertFalse(panel.isVisible, "Closing the browser window takes its panel down at once")
        }

        if exit != .replacement {
            let gone = await waitUntil(timeout: MiniplayerController.closeCap + 1.5) { !panel.isVisible }
            XCTAssertTrue(gone, "The panel goes (\(exit))")
            XCTAssertFalse(miniplayer.isPresented)
            XCTAssertNil(miniplayer.videoOnlySession)
            XCTAssertNil(panel.videoOnlyHostView.flatMap { host in
                Self.descendants(of: host).first { NSStringFromClass(type(of: $0)) == "WebVideoViewContainer" }
            }, "WebKit's container left the panel")
        }
        if expectsInline, exit != .windowClosed {
            let inline = await waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(env.wv))?.mode == "inline" }
            XCTAssertTrue(inline, "The video is inline again (\(exit))")
            if expectsPlaying {
                try await Task.sleep(for: .milliseconds(600))
                let after = try await spikePlayback(env.wv)
                XCTAssertFalse(after.paused, "Still playing (\(exit)): \(after)")
                XCTAssertGreaterThanOrEqual(after.time, before.time)
            }
        }
        if exit == .backToTab || exit == .closeKeepingAudio || exit == .pageExits {
            let ended = await waitUntil(timeout: 3) { miniplayer.videoOnlyEndings.count > endingsBefore }
            XCTAssertTrue(ended, "WebKit ended the session (\(exit)): \(miniplayer.videoOnlyEndings)")
        }
        if exit == .backToTab {
            let geometry = try await spikeGeometry(env.wv)
            XCTAssertEqual(geometry.video, env.geometry.video, "Same video box after the round trip")
            XCTAssertEqual(geometry.scrollY, env.geometry.scrollY)
        }
        if exit == .closeKeepingAudio {
            XCTAssertNotEqual(env.browser.selectedTabID, env.tab.id, "Closing keeps the user where they are")
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(VideoOnlyPresentation.shared.swallowedPresentations, swallowedBefore, "Nothing unclaimed was presented")
        let extra = Self.ownWindowNumbers().subtracting(env.windowsBefore).subtracting([panel.windowNumber])
        Self.describeWindows(Self.onScreen(extra), label: "exit \(exit)")
        XCTAssertEqual(Self.onScreen(extra), [], "No other window appeared (\(exit))")
        XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") }, "No system PiP window")
        if exit == .replacement {
            let firstInline = await waitUntilAsync(timeout: 5) { (try? await self.spikePlayback(env.wv))?.mode == "inline" }
            XCTAssertTrue(firstInline, "The replaced video is inline again")
        }
    }

    // MARK: - Fallback (B)

    /// A unavailable: the crop lens shows the video with the scoped style sheet, so the page's overlay and open
    /// dropdown are not in what the panel shows (WebKit's own snapshot of the crop); the sheet comes off exactly.
    func testMiniplayerFallbackShowsOnlyTheVideoThroughTheStyleSheet() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerVideoOnlySpikeRoutes()
        forceMiniplayerFallback("test: A unavailable")
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer { AereSettings.shared.setAutoPictureInPicture(false) }
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let windowsBefore = Self.ownWindowNumbers()
        let tab = try await openTabAndWait(fixtureURL("/media/spike/overlay"))
        let wv = try webView(of: tab)
        try await startSpikePlayback(tab, wv)
        try await openSuggestions(wv)
        let geometry = try await spikeGeometry(wv)
        let visibilities = try await evaluateJavaScript("__sp.visibilities()", in: wv) as? String ?? ""
        _ = try await evaluateJavaScript("window.__sp.arm()", in: wv)
        _ = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("window.__sp.armed", in: wv)) as? Bool) == true
        }

        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented && auto.miniplayer.panel.cropRect != nil }
        XCTAssertTrue(presented)
        XCTAssertEqual(auto.miniplayer.presentation, .lens)
        XCTAssertEqual(auto.miniplayer.lastFallbackReason, "unavailable(test: A unavailable)")
        let sheeted = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("getComputedStyle(document.getElementById('overlay')).visibility", in: wv)) as? String) == "hidden"
        }
        XCTAssertTrue(sheeted, "The scoped style sheet reached the page")
        try await Task.sleep(for: .milliseconds(250))
        let crop = try XCTUnwrap(auto.miniplayer.panel.cropRect)
        let shot = try await spikeSnapshot(wv, rect: crop)
        let overlay = shot.colour(atPage: geometry.overlayInVideo.spikeCenter, crop: crop)
        let dropdown = shot.colour(atPage: geometry.dropdownInVideo.spikeCenter, crop: crop)
        let red = shot.share(where: SpikeColour.isOverlayRed), green = shot.share(where: SpikeColour.isDropdownGreen)
        print("MINIPLAYER-FALLBACK crop=\(crop) overlay=\(overlay) dropdown=\(dropdown) redShare=\(red) greenShare=\(green)")
        XCTAssertFalse(SpikeColour.isOverlayRed(overlay), "The page's fixed overlay is not in the panel")
        XCTAssertFalse(SpikeColour.isDropdownGreen(dropdown), "The open dropdown is not in the panel")
        XCTAssertLessThan(red + green, 0.001)
        let videoVisibility = try await evaluateJavaScript("getComputedStyle(document.getElementById('sp-video')).visibility", in: wv) as? String
        XCTAssertEqual(videoVisibility, "visible")
        let p1 = try await spikePlayback(wv)
        try await Task.sleep(for: .milliseconds(1200))
        let p2 = try await spikePlayback(wv)
        XCTAssertGreaterThan(p2.time, p1.time + 0.8, "Plays under the sheet")

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: auto.miniplayer.panel))
        let back = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && wv.window === window }
        XCTAssertTrue(back)
        let restored = await waitUntilAsync(timeout: 3) {
            ((try? await self.evaluateJavaScript("__sp.visibilities()", in: wv)) as? String) == visibilities
        }
        XCTAssertTrue(restored, "Every element's computed visibility is back exactly")
        XCTAssertNil(auto.miniplayer.styleSheet, "The sheet is removed")
        let fx = try await spikeJSON("JSON.stringify(__sp.report())", in: wv)
        print("MINIPLAYER-FALLBACK page saw \(fx)")
        // (#959) B hides the focused search field, which blurs it; the page's own focus handler re-opens its dropdown
        // when the field is focused again (its own class write). Nothing else may change.
        let mutations = fx["mutations"] as? [String] ?? ["unreadable"]
        XCTAssertEqual(mutations.filter { $0 != "attributes:suggest:class" }, [], "No DOM mutation by Aere: \(mutations)")
        XCTAssertEqual(fx["resizes"] as? Int, 0, "No resize")
        XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(windowsBefore).subtracting([auto.miniplayer.panel.windowNumber])), [])
        browser.closeTab(id: tab.id)
    }

    /// A times out (WebKit answers after the deadline): the fallback shows the video, the late presentation is
    /// swallowed (never Apple's window) and WebKit is told to bring the video back inline.
    func testMiniplayerVideoOnlyTimeoutFallsBackAndSwallowsTheLatePresentation() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerVideoOnlySpikeRoutes()
        MiniplayerController.videoOnlyTimeout = 0.001
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer { AereSettings.shared.setAutoPictureInPicture(false) }
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let windowsBefore = Self.ownWindowNumbers()
        let lateBefore = VideoOnlyPresentation.shared.lateSwallowedPresentations
        let tab = try await openTabAndWait(fixtureURL("/media/spike/overlay"))
        let wv = try webView(of: tab)
        try await startSpikePlayback(tab, wv)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented && auto.miniplayer.panel.cropRect != nil }
        XCTAssertTrue(presented, "The fallback shows the video")
        XCTAssertEqual(auto.miniplayer.presentation, .lens)
        XCTAssertEqual(auto.miniplayer.lastFallbackReason, "timed-out")
        try await Task.sleep(for: .milliseconds(1500))
        let late = VideoOnlyPresentation.shared.lateSwallowedPresentations - lateBefore
        let mode = (try? await spikePlayback(wv))?.mode ?? "?"
        print("MINIPLAYER-FALLBACK timeout: late presentations swallowed=\(late) mode=\(mode)")
        XCTAssertNotEqual(mode, "picture-in-picture", "A late presentation is ended, not left in picture in picture")
        XCTAssertEqual(Self.onScreen(Self.ownWindowNumbers().subtracting(windowsBefore).subtracting([auto.miniplayer.panel.windowNumber])), [],
                       "The late presentation never shows a window")
        XCTAssertFalse(NSApp.windows.contains { NSStringFromClass(type(of: $0)).contains("PIP") })
        let p = try await spikePlayback(wv)
        XCTAssertFalse(p.paused, "Still playing in the fallback")
        auto.miniplayer.returnToTab()
        _ = await waitUntil(timeout: 5) { !auto.miniplayer.panel.isVisible }
    }

    // MARK: - Arc's pointer

    /// Over the panel the pointer hides at once (first gesture without hovering, or the panel appearing under a still
    /// pointer), a move after the grace or a click shows it, it hides again after the dwell, and leaving, the app
    /// resigning active, closing and teardown always give it back. Hides and shows are balanced. The test host's
    /// sink only counts: the real cursor is never hidden.
    func testMiniplayerPointerHidesOverThePanelLikeArc() async throws {
        let sink = try XCTUnwrap(MiniplayerCursorAutoHide.recording, "Under the test host the cursor sink only counts")
        let hides0 = sink.hides, shows0 = sink.shows
        MiniplayerCursorPolicy.enterGrace = 0
        MiniplayerCursorPolicy.idleDwell = 0.25
        let env = try await firstContactStart()
        defer { firstContactFinish() }
        let panel = env.auto.miniplayer.panel
        let cursor = panel.cursorAutoHide
        let hud = panel.hudContainer
        let point = try placePageUnderPanel(env)
        XCTAssertFalse(cursor.hidesCursor, "No pointer over the panel yet")

        // 1. First contact, no hover: a wheel over the panel (addressed to the browser window) hides the pointer.
        guard let wheel = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: 0, dy: -1, phase: .none, continuous: false) else {
            return XCTFail("Could not make a wheel event")
        }
        NSApp.sendEvent(wheel)
        XCTAssertTrue(cursor.hidesCursor, "The first gesture over the panel hides the pointer")
        XCTAssertTrue(sink.isHidden)
        XCTAssertTrue(hud.isHUDVisible, "…and shows the controls, as hovering does")

        // 2. A move shows it; still, it hides again after the dwell.
        hud.mouseMoved(with: try pointerEvent(.mouseMoved, in: hud, panel: panel))
        XCTAssertFalse(cursor.hidesCursor, "A move over the panel shows the pointer")
        XCTAssertTrue(cursor.isIdleTimerArmed)
        let rehidden = await waitUntil(timeout: 2) { cursor.hidesCursor }
        XCTAssertTrue(rehidden, "A still pointer over the panel hides again after the dwell")

        // 3. A click shows it.
        let centre = panel.cardView.convert(NSPoint(x: panel.cardView.bounds.midX, y: panel.cardView.bounds.maxY - 6), to: nil)
        if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: centre, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                         context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
           let up = NSEvent.mouseEvent(with: .leftMouseUp, location: centre, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: panel.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 0) {
            panel.sendEvent(down)
            XCTAssertFalse(cursor.hidesCursor, "A click on the panel shows the pointer")
            panel.sendEvent(up)
        }
        _ = await waitUntil(timeout: 2) { cursor.hidesCursor }

        // 4. Leaving gives it back.
        hud.mouseExited(with: try pointerEvent(.mouseExited, in: hud, panel: panel))
        XCTAssertFalse(cursor.hidesCursor, "Leaving the panel shows the pointer")
        XCTAssertFalse(cursor.isPointerInside)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(cursor.hidesCursor, "…and nothing hides it while outside")

        // 5. Entering hides at once; the app resigning active gives it back.
        hud.mouseEntered(with: try pointerEvent(.mouseEntered, in: hud, panel: panel))
        XCTAssertTrue(cursor.hidesCursor, "Entering the panel hides the pointer at once")
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertFalse(cursor.hidesCursor, "The app resigning active shows the pointer")

        // 6. Closing the panel gives it back.
        hud.mouseEntered(with: try pointerEvent(.mouseEntered, in: hud, panel: panel))
        XCTAssertTrue(cursor.hidesCursor)
        // (2026-12-09) Minimize, so the video keeps playing for step 7 (× pauses).
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMinimizeButton", in: panel))
        XCTAssertFalse(cursor.hidesCursor, "Closing the panel shows the pointer")
        let closed = await waitUntil(timeout: 4) { !panel.isVisible }
        XCTAssertTrue(closed)

        // 7. The panel appearing under a still pointer hides it at once; teardown gives it back.
        let card = panel.cardRectOnScreen ?? NSRect(origin: NSPoint(x: point.x - 2, y: point.y - 2), size: NSSize(width: 4, height: 4))
        MiniplayerPointer.locationProvider = { NSPoint(x: card.midX, y: card.midY) }
        env.browser.selectTab(id: env.video.id)
        _ = await waitUntil(timeout: 3) { env.browser.selectedTabID == env.video.id }
        try await Task.sleep(for: .milliseconds(300))
        env.browser.selectTab(id: env.page.id)
        let again = await waitUntil(timeout: 8) { env.auto.miniplayer.isPresented }
        XCTAssertTrue(again)
        let under = await waitUntil(timeout: 2) { cursor.hidesCursor }
        XCTAssertTrue(under, "A panel that appears under a still pointer hides it at once (card \(String(describing: panel.cardRectOnScreen)))")
        XCTAssertTrue(hud.isHUDVisible)
        env.auto.tearDownAll()
        XCTAssertFalse(cursor.hidesCursor, "Teardown shows the pointer")
        XCTAssertFalse(panel.isVisible)

        print("MINIPLAYER-CURSOR hides=\(sink.hides - hides0) shows=\(sink.shows - shows0) panel hides=\(cursor.hideCount) shows=\(cursor.showCount)")
        XCTAssertEqual(sink.hides - hides0, sink.shows - shows0, "Every hide was matched by a show")
        XCTAssertEqual(cursor.hideCount, cursor.showCount)
        XCTAssertFalse(sink.isHidden)
        XCTAssertGreaterThanOrEqual(cursor.hideCount, 5)
    }

    // MARK: - Router ownership

    /// A gesture belongs to whoever owned its beginning: one that began over the page keeps going to the page when the
    /// fingers come over the panel; a wheel over the panel acts on the video (volume); events addressed to the panel
    /// itself are handled once; once the panel is gone nothing is taken.
    func testMiniplayerRouterLatchesGesturesAndLetsGoWhenThePanelCloses() async throws {
        let env = try await firstContactStart()
        defer { firstContactFinish() }
        let panel = env.auto.miniplayer.panel
        let router = panel.eventRouter
        XCTAssertTrue(router.isInstalled, "The monitor is installed while the panel is shown")
        XCTAssertTrue(router.asksForTouches, "Raw trackpad touches are asked for while the panel is shown (#1605)")
        let point = try placePageUnderPanel(env)
        let card = try XCTUnwrap(panel.cardRectOnScreen)
        let outside = NSPoint(x: card.minX - 30, y: card.midY)
        let webRect = env.window.convertToScreen(env.pageWV.convert(env.pageWV.bounds, to: nil))
        XCTAssertTrue(webRect.contains(outside), "The start point is over the page")
        let frameBefore = panel.frame
        var t = ProcessInfo.processInfo.systemUptime
        func scroll(_ at: NSPoint, to window: NSWindow, _ dy: Int32, _ phase: MiniplayerTestEvents.Phase) {
            t += 0.012
            if let event = MiniplayerTestEvents.scroll(at: at, to: window, dx: 0, dy: dy, phase: phase, timestamp: t) {
                NSApp.sendEvent(event)
            }
        }
        // 0. The page takes wheels at all (its web process caught up with the window move): a scroll entirely
        // outside the panel reaches it. In a full run the first gesture after the move is sometimes dropped by
        // WebKit (#971, #978), so it is retried; the router must take none of these events either way.
        let consumedBeforePriming = router.consumedEvents
        let ready = await primePageWheel(env, outside: outside)
        XCTAssertTrue(ready, "A scroll outside the panel reaches the page")
        XCTAssertEqual(router.consumedEvents, consumedBeforePriming, "The router took nothing outside the panel")
        XCTAssertEqual(panel.frame, frameBefore, "…and never moves the panel")
        try await Task.sleep(for: .milliseconds(200))
        let before = try await routingPageState(env.pageWV)
        let consumedBefore = router.consumedEvents

        // 1. Began over the page, moves over the panel: the page's.
        scroll(outside, to: env.window, 0, .began)
        for _ in 0..<4 { scroll(point, to: env.window, -40, .changed) }
        scroll(point, to: env.window, 0, .ended)
        XCTAssertEqual(router.consumedEvents, consumedBefore, "A scroll that began over the page is never taken")
        XCTAssertGreaterThan(router.passedLatchedEvents, 0)
        XCTAssertEqual(panel.frame, frameBefore, "The panel didn't move")
        let reached = await waitUntilAsync(timeout: 3) {
            ((try? await self.routingPageState(env.pageWV))?.wheel ?? 0) > before.wheel
        }
        XCTAssertTrue(reached, "The page got its scroll")

        // 2. A pinch that began over the page stays the page's.
        let widthBefore = panel.frame.width
        for (amount, phase) in [(0.0, MiniplayerTestEvents.Phase.began), (0.1, .changed), (0.1, .changed), (0.0, .ended)] {
            let at = phase == .began ? outside : point
            if let event = MiniplayerTestEvents.magnify(amount, phase: phase, at: at, to: env.window) { NSApp.sendEvent(event) }
        }
        XCTAssertEqual(panel.frame.width, widthBefore, "A pinch that began over the page doesn't resize the panel")
        env.pageWV.magnification = 1

        // 3. A mouse wheel (no phases) over the panel turns the video's volume down.
        _ = try await evaluateJavaScript("(() => { const v = document.getElementById('sp-video'); v.volume = 0.8; v.muted = false; return 0; })()",
                                         in: env.videoWV)
        for _ in 0..<4 {
            if let event = MiniplayerTestEvents.scroll(at: point, to: env.window, dx: 0, dy: -2, phase: .none, continuous: false) {
                NSApp.sendEvent(event)
            }
        }
        let quieter = await waitUntilAsync(timeout: 4) {
            ((try? await self.evaluateJavaScript("document.getElementById('sp-video').volume", in: env.videoWV)) as? Double ?? 1) < 0.6
        }
        XCTAssertTrue(quieter, "A wheel over the panel changes the video's volume")
        XCTAssertEqual(panel.frame, frameBefore, "A wheel never moves the panel")

        // 4. Addressed to the panel itself: handled once, by the panel.
        let consumedBeforeOwn = router.consumedEvents
        scroll(point, to: panel, 0, .began)
        XCTAssertTrue(panel.isDragging, "The panel's own events move it")
        scroll(point, to: panel, -30, .changed)
        scroll(point, to: panel, 0, .ended)
        XCTAssertEqual(router.consumedEvents, consumedBeforeOwn, "The panel's own events go through its own sendEvent, not twice")
        XCTAssertFalse(panel.isDragging)

        // 5. Closed: the monitor is gone and the same spot is the page's again.
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerCloseButton", in: panel))
        _ = await waitUntil(timeout: 4) { !panel.isVisible }
        XCTAssertFalse(router.isInstalled, "The monitor is removed with the panel")
        XCTAssertFalse(router.asksForTouches, "…and so is the request for raw touches (#1605)")
        let wheelBefore = try await routingPageState(env.pageWV).wheel
        scroll(point, to: env.window, 0, .began)
        scroll(point, to: env.window, -40, .changed)
        scroll(point, to: env.window, 0, .ended)
        let pageAgain = await waitUntilAsync(timeout: 3) {
            ((try? await self.routingPageState(env.pageWV))?.wheel ?? 0) > wheelBefore
        }
        XCTAssertTrue(pageAgain, "With the panel closed the page gets its scroll")
    }

    // MARK: - Helpers

    struct VideoOnlyEnv {
        let window: NSWindow
        let browser: BrowserWindowController
        let auto: AutoPictureInPicture
        let tab: BrowserTabHandle
        let wv: WKWebView
        let other: BrowserTabHandle
        let geometry: SpikeGeometry
        let windowsBefore: Set<Int>
    }

    /// The overlay fixture playing with its dropdown open, popped out into the video-only presentation.
    func videoOnlyStart() async throws -> VideoOnlyEnv {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerVideoOnlySpikeRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        let browser = try browser
        let auto = browser.autoPictureInPicture
        let windowsBefore = Self.ownWindowNumbers()
        let tab = try await openTabAndWait(fixtureURL("/media/spike/overlay"))
        let wv = try webView(of: tab)
        try await startSpikePlayback(tab, wv)
        try await openSuggestions(wv)
        let geometry = try await spikeGeometry(wv)
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented, "Leaving the playing tab opens the miniplayer")
        XCTAssertEqual(auto.miniplayer.presentation, .videoOnly, "Technique A (fallback reason: \(auto.miniplayer.lastFallbackReason ?? "none"))")
        XCTAssertNotNil(auto.miniplayer.videoOnlySession)
        return VideoOnlyEnv(window: window, browser: browser, auto: auto, tab: tab, wv: wv, other: other, geometry: geometry,
                            windowsBefore: windowsBefore)
    }

    func pointerEvent(_ type: NSEvent.EventType, in hud: MiniplayerHUDView, panel: MiniplayerPanel) throws -> NSEvent {
        let location = hud.convert(NSPoint(x: hud.bounds.midX, y: hud.bounds.midY), to: nil)
        let now = ProcessInfo.processInfo.systemUptime
        if type == .mouseMoved {
            return try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: now,
                                                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 0, pressure: 0))
        }
        return try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [], timestamp: now,
                                                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                                    trackingNumber: 0, userData: nil))
    }
}
