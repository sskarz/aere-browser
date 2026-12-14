@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import WebKit
import XCTest

extension MediaE2ETests {
    // MARK: - Miniplayer Panel (the lens over the live page; fix round 2026-12-08, #910–#929)

    func testMiniplayerPanelReparentingScalingAndHibernationGuard() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        let originalWebView = try webView(of: video)
        let initialToken = try await evaluateJavaScript("window.__miniplayerToken", in: originalWebView) as? String
        XCTAssertNotNil(initialToken)
        let initialRequests = fixtureServer.requestCount(matchingPath: "/media/nested-video")
        // The video sits partly in the viewport (the fixture's spacer is 900 px).
        _ = try await evaluateJavaScript("window.scrollTo(0, 420); 0", in: originalWebView)

        try await startNestedVideoPlayback(of: video)
        let paneSize = originalWebView.frame.size
        let innerWidthBefore = try await evaluateJavaScript("window.innerWidth", in: originalWebView) as? Int

        // 1. Auto pop-out on tab switch.
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented, "Leaving a playing video tab opens MiniplayerPanel")
        XCTAssertEqual(auto.miniplayer.hostedItemID, video.id)
        XCTAssertTrue(webKitVideo.isHostedInMiniplayer)

        // Verify panel style, level, collection behavior, and non-activation under XCTest.
        let panel = auto.miniplayer.panel
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.preferredLevel, .floating)
        XCTAssertEqual(panel.level, .normal, "Under XCTest host panel uses .normal level")
        XCTAssertEqual(panel.animationBehavior, .none)
        XCTAssertFalse(panel.isRestorable)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.ignoresCycle))
        XCTAssertFalse(NSApp.isActive)

        // Same WKWebView instance, zero reload, playback continues uninterrupted.
        XCTAssertTrue(try webView(of: video) === originalWebView)
        XCTAssertTrue(originalWebView.window === panel)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/media/nested-video"), initialRequests)
        let tokenAfterPopOut = try await evaluateJavaScript("window.__miniplayerToken", in: originalWebView) as? String
        let loadCountAfterPopOut = try await evaluateJavaScript("window.__miniplayerLoadCount", in: originalWebView) as? Int
        XCTAssertEqual(tokenAfterPopOut, initialToken)
        XCTAssertEqual(loadCountAfterPopOut, 1)
        let stillPlaying = try await evaluateJavaScript("!document.getElementById('nested-video').paused", in: originalWebView) as? Bool
        XCTAssertEqual(stillPlaying, true)

        // (#910) The web view keeps its pane size (the page never re-lays out), carries no layer transform, and sits in
        // the panel's lens, which crops the video's visible part.
        XCTAssertEqual(originalWebView.frame.size, paneSize)
        XCTAssertTrue(originalWebView.superview === panel.lensView)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(originalWebView.layer?.transform), CATransform3DIdentity))
        let innerWidth = try await evaluateJavaScript("window.innerWidth", in: originalWebView) as? Int
        XCTAssertEqual(innerWidth, innerWidthBefore)
        let cropped = await waitUntil(timeout: 3) { panel.cropRect != nil && panel.lensView.alphaValue == 1 }
        XCTAssertTrue(cropped, "The lens shows the video once the page answered")

        // Resizing the panel re-maps the crop only: the web view keeps its size, the page its viewport.
        panel.resizeViewport(width: 480)
        XCTAssertEqual(panel.viewportContainer.bounds.width, 480, accuracy: 1)
        XCTAssertEqual(originalWebView.frame.size, paneSize)
        let innerWidthAfterResize = try await evaluateJavaScript("window.innerWidth", in: originalWebView) as? Int
        XCTAssertEqual(innerWidthAfterResize, innerWidthBefore)

        // Hibernation guard: even if paused while hosted, checkCanHibernate must return false.
        _ = try await evaluateJavaScript("document.getElementById('nested-video').pause(); 0", in: originalWebView)
        let canHibernate = await checkCanHibernate(webKitVideo)
        XCTAssertFalse(canHibernate, "Tabs hosted in miniplayer must never hibernate")
        try await startNestedVideoPlayback(of: video)

        // Return to tab clears hosting and restores WKWebView to TabPaneView.
        browser.selectTab(id: video.id)
        let dismissedOnReturn = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && !webKitVideo.isHostedInMiniplayer }
        XCTAssertTrue(dismissedOnReturn)
        XCTAssertTrue(originalWebView.window === window)

        // 2. Auto pop-out on Space switch.
        let secondSpace = try browser.workspace.createSpace(name: "Second", theme: .blue)
        browser.switchToSpace(secondSpace.id)
        let spacePopped = await waitUntil(timeout: 8) { auto.miniplayer.isPresented && auto.miniplayer.hostedItemID == video.id }
        XCTAssertTrue(spacePopped, "Switching Spaces pops playing video into MiniplayerPanel")

        let homeSpace = try XCTUnwrap(browser.workspace.spaces.first { $0.id != secondSpace.id })
        browser.switchToSpace(homeSpace.id)
        browser.selectTab(id: video.id)
        let spaceReturned = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && originalWebView.window === window }
        XCTAssertTrue(spaceReturned)

        // 3. Split View: adding another pane keeps video visible (no pop-out); removing video from split view pops it out.
        XCTAssertTrue(browser.addToSplit(other.id))
        XCTAssertFalse(auto.miniplayer.isPresented, "Visible split pane stays in Split View")
        browser.focusPane(1) // focus `other` so removing it dissolves split while keeping `other` selected
        browser.removeFocusedFromSplit()
        let splitPopped = await waitUntil(timeout: 8) { auto.miniplayer.isPresented && auto.miniplayer.hostedItemID == video.id }
        XCTAssertTrue(splitPopped, "Removing a playing video pane from Split View pops it into MiniplayerPanel")

        // Return & pause, then test manual enterManual / sidebar PiP button.
        browser.selectTab(id: video.id)
        let returnedFromSplit = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented }
        XCTAssertTrue(returnedFromSplit)
        browser.selectTab(id: other.id)
        let poppedBeforeManual = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(poppedBeforeManual)
        // (2026-12-09) Minimize keeps playing; × would pause it.
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMinimizeButton", in: panel))
        let closedBeforeManual = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented }
        XCTAssertTrue(closedBeforeManual)

        let barShown = await waitUntil(timeout: 8) {
            self.driver.findView(identifier: "aere.mediaPiPButton", in: window)?.isHidden == false
        }
        XCTAssertTrue(barShown)
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPiPButton", in: window))
        // (2026-12-14, owner's ask) The card's button opens Aere's own miniplayer, not Apple's window.
        let manualShown = await waitUntil(timeout: 8) {
            auto.miniplayer.isPresented && auto.miniplayer.hostedItemID == video.id
        }
        XCTAssertTrue(manualShown, "The media card's PiP button opens the miniplayer")
        XCTAssertEqual(browser.lastPictureInPictureResult, "ok")
        // While the miniplayer shows it, the card offers to close the miniplayer (not a second PiP).
        let closeOffered = await waitUntil {
            self.driver.findView(identifier: "aere.mediaExitPiPButton", in: window)?.isHidden == false
                && self.driver.findView(identifier: "aere.mediaPiPButton", in: window)?.isHidden == true
        }
        XCTAssertTrue(closeOffered)
        XCTAssertEqual(driver.findView(identifier: "aere.mediaExitPiPButton", in: window)?.accessibilityLabel(),
                       "Close Miniplayer")
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaExitPiPButton", in: window))
        let closedFromCard = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented }
        XCTAssertTrue(closedFromCard, "Close Miniplayer closes it")
        let pipOfferedAgain = await waitUntil(timeout: 8) {
            self.driver.findView(identifier: "aere.mediaPiPButton", in: window)?.isHidden == false
        }
        XCTAssertTrue(pipOfferedAgain, "…and the card offers Picture in Picture again")
        XCTAssertEqual(video.state.media?.isPlaying, true, "The video keeps playing in its tab")

        // (2026-12-14, owner's ask) Back to Tab from the miniplayer brings the window forward (from another app or
        // macOS Space) as well as selecting the tab. Under the test host the call is only counted.
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPiPButton", in: window))
        let shownAgain = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(shownAgain)
        let forwardBefore = browser.windowBroughtForwardCount
        auto.miniplayer.returnToTab()
        XCTAssertEqual(browser.selectedTabID, video.id)
        XCTAssertEqual(browser.windowBroughtForwardCount, forwardBefore + 1, "Back to Tab brings the window forward")
        let backInPage = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && originalWebView.window === window }
        XCTAssertTrue(backInPage)
        XCTAssertFalse(NSApp.isActive)
    }

    /// (#910) A video inside transformed / filtered / contained ancestors: the panel shows it by cropping, and no
    /// style of the video or any ancestor, no style attribute and no scroll offset changes — during the pop-out or
    /// after Back to Tab. (Replaces the DOM-isolation test of the old design, which asserted the opposite.)
    func testMiniplayerTransformedAncestorsAreLeftAloneAndScrollIsKept() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        let wv = try webView(of: video)

        _ = try await evaluateJavaScript("window.scrollTo(0, 420); 0", in: wv)
        let initialScroll = try await evaluateJavaScript("Math.round(window.scrollY)", in: wv) as? Int
        XCTAssertEqual(initialScroll, 420)
        try await startNestedVideoPlayback(of: video)
        let styleProbe = """
        (() => {
          const ids = ['nested-video', 'anc-pos', 'anc-contain', 'anc-filter', 'anc-transform', 'anc-clean'];
          const out = {};
          for (const id of ids) {
            const el = document.getElementById(id);
            const cs = getComputedStyle(el);
            const r = el.getBoundingClientRect();
            out[id] = [el.getAttribute('style'), cs.position, cs.transform, cs.filter, cs.contain, cs.overflow,
              cs.opacity, cs.visibility, cs.zIndex, Math.round(r.left), Math.round(r.top), Math.round(r.width),
              Math.round(r.height)].join('|');
          }
          out.html = String(document.documentElement.getAttribute('style'));
          out.body = String(document.body.getAttribute('style'));
          out.scrollY = Math.round(window.scrollY);
          return JSON.stringify(out);
        })()
        """
        let before = try await evaluateJavaScript(styleProbe, in: wv) as? String
        XCTAssertNotNil(before)

        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)
        let panel = auto.miniplayer.panel
        let cropped = await waitUntil(timeout: 3) { panel.cropRect != nil }
        XCTAssertTrue(cropped, "The visible part of the video is cropped into the panel")
        // What the panel shows is inside the video's box (CSS px), never another part of the page.
        let boxValue = try await evaluateJavaScript("""
            (() => { const r = document.getElementById('nested-video').getBoundingClientRect();
              const l = Math.max(0, r.left), t = Math.max(0, r.top);
              return [l, t, Math.min(innerWidth, r.right) - l, Math.min(innerHeight, r.bottom) - t]; })()
            """, in: wv)
        let box = try XCTUnwrap(Self.rect(boxValue))
        let shown = Self.cssRect(fromView: wv.visibleRect, of: wv)
        XCTAssertTrue(Self.covers(box.insetBy(dx: -1.5, dy: -1.5), shown, slack: 0), "Shown \(shown) inside the video \(box)")
        XCTAssertGreaterThan(shown.width * shown.height, box.width * box.height * 0.8, "Most of the video is shown")

        let during = try await evaluateJavaScript(styleProbe, in: wv) as? String
        // (PiP build) The fallback's scoped style sheet changes computed `visibility` only (#966): the ancestors
        // read hidden, the video visible, and nothing else in the page changes.
        XCTAssertEqual(Self.styleProbe(during, dropping: 7, of: 13), Self.styleProbe(before, dropping: 7, of: 13),
                       "Nothing in the page changes while it is in the panel")
        XCTAssertEqual(Self.styleProbeField(during, "nested-video", 7, of: 13), "visible", "The video stays visible")
        XCTAssertEqual(Self.styleProbeField(during, "anc-clean", 7, of: 13), "hidden",
                       "The rest of the page is hidden in the panel")

        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerBackToTabButton", in: panel))
        let restored = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && !webKitVideo.isHostedInMiniplayer && wv.window === window
        }
        XCTAssertTrue(restored)
        XCTAssertEqual(browser.selectedTabID, video.id)
        XCTAssertTrue(wv.superview is TabPaneView)
        XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))
        XCTAssertEqual(wv.autoresizingMask, [.width, .height])
        let after = try await evaluateJavaScript(styleProbe, in: wv) as? String
        XCTAssertEqual(after, before, "The page is exactly as it was after Back to Tab")
        XCTAssertFalse(NSApp.isActive)
    }

    func testMiniplayerCloseKeepingAudioAndControls() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        let wv = try webView(of: video)
        try await startNestedVideoPlayback(of: video)

        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)

        let bar = try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window) as? MediaControlsView)
        let barShown = await waitUntil { !bar.isHidden }
        XCTAssertTrue(barShown)

        // (2026-12-09) Minimize keeps playing (× now pauses; MiniplayerGesturesHUD covers it).
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMinimizeButton", in: auto.miniplayer.panel))
        let dismissed = await waitUntil(timeout: 8) { !auto.miniplayer.isPresented && !webKitVideo.isHostedInMiniplayer }
        XCTAssertTrue(dismissed)
        XCTAssertEqual(browser.selectedTabID, other.id, "Closing miniplayer does NOT jump to the video tab")
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))

        // DOM restored, video keeps playing in background, and MediaControlsView continues controlling it.
        let domRestoredAndPlaying = await waitUntilAsync(timeout: 5) {
            let state = try? await self.evaluateJavaScript("""
            (() => {
              const v = document.getElementById('nested-video');
              return { pos: getComputedStyle(v).position, paused: v.paused };
            })()
            """, in: wv) as? [String: Any]
            return state?["pos"] as? String != "fixed" && state?["paused"] as? Bool == false
        }
        XCTAssertTrue(domRestoredAndPlaying, "DOM CSS restored and video stays playing in background")
        XCTAssertFalse(bar.isHidden, "Sidebar MediaControlsView stays visible")
        XCTAssertEqual(browser.mediaItemID, video.id)

        // Control playback from sidebar MediaControlsView.
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        let pausedViaSidebar = await waitUntilAsync(timeout: 5) {
            (try? await self.evaluateJavaScript("document.getElementById('nested-video').paused", in: wv) as? Bool) == true
        }
        XCTAssertTrue(pausedViaSidebar)
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPlayPauseButton", in: window))
        let resumedViaSidebar = await waitUntilAsync(timeout: 5) {
            (try? await self.evaluateJavaScript("document.getElementById('nested-video').paused", in: wv) as? Bool) == false
        }
        XCTAssertTrue(resumedViaSidebar)
        XCTAssertFalse(NSApp.isActive)
    }

    func testMiniplayerNativePiPFallbackPreference() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        AutoPictureInPicture.recordsInsteadOfPresenting = true
        AutoPictureInPicture.useNativePiP = true
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        try await startNestedVideoPlayback(of: video)

        // Auto pop-out goes through native WebKit PiP dry run, without opening MiniplayerPanel.
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let answered = await waitUntil(timeout: 8) { auto.events.last?.kind == .enter && auto.events.last?.result != nil }
        XCTAssertTrue(answered)
        XCTAssertEqual(auto.events.last?.result, "ok")
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(webKitVideo.isHostedInMiniplayer)
        let candidate = await webKitVideo.evaluateInAereWorld("return window.__aereMedia?.lastPiPCandidate;") as? String
        XCTAssertEqual(candidate, "nested-video")

        // Returning to tab requests native close.
        let closesBefore = auto.closeRequests.count
        browser.selectTab(id: video.id)
        XCTAssertGreaterThan(auto.closeRequests.count, closesBefore)

        // Manual enter also routes through native PiP when preference is true.
        browser.selectTab(id: other.id)
        AereSettings.shared.setAutoPictureInPicture(false)
        browser.selectTab(id: video.id)
        browser.selectTab(id: other.id)
        let barShown = await waitUntil { self.driver.findView(identifier: "aere.mediaPiPButton", in: window)?.isHidden == false }
        XCTAssertTrue(barShown)
        XCTAssertTrue(driver.pressElement(identifier: "aere.mediaPiPButton", in: window))
        let manualResult = await waitUntil(timeout: 8) { browser.lastPictureInPictureResult != nil }
        XCTAssertTrue(manualResult)
        XCTAssertEqual(browser.lastPictureInPictureResult, "ok")
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(NSApp.isActive)
    }

    func testMiniplayerCleanupEdgeCases() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        // 1. Closing a Today tab while hosted in MiniplayerPanel cleans up cleanly.
        let video = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        try await startNestedVideoPlayback(of: video)
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let popped = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(popped)

        browser.closeTab(id: video.id)
        let cleanedOnClose = await waitUntil(timeout: 5) {
            !auto.miniplayer.isPresented && !webKitVideo.isHostedInMiniplayer && !auto.poppedOut.contains(video.id)
        }
        XCTAssertTrue(cleanedOnClose)

        // 2. Closing a Pinned tab while hosted in MiniplayerPanel (unloads tab without deleting item).
        let pinned = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let webKitPinned = try XCTUnwrap(pinned as? WebKitTab)
        XCTAssertTrue(browser.workspace.drop(pinned.id, on: .section(.pinned, index: nil), in: browser.currentSpace))
        try await startNestedVideoPlayback(of: pinned)
        browser.selectTab(id: other.id)
        let pinnedPopped = await waitUntil(timeout: 8) { auto.miniplayer.isPresented && auto.miniplayer.hostedItemID == pinned.id }
        XCTAssertTrue(pinnedPopped)

        browser.closeTab(id: pinned.id)
        let cleanedOnPinnedClose = await waitUntil(timeout: 5) {
            !auto.miniplayer.isPresented && !webKitPinned.isHostedInMiniplayer && !auto.poppedOut.contains(pinned.id)
        }
        XCTAssertTrue(cleanedOnPinnedClose, "presented=\(auto.miniplayer.isPresented) hosted=\(webKitPinned.isHostedInMiniplayer) popped=\(auto.poppedOut.contains(pinned.id)) isClosed=\(webKitPinned.isClosed) itemTabNil=\(browser.workspace.items[pinned.id]?.tab == nil)")

        // 3. disablepictureinpicture refusal.
        let disabled = try await openTabAndWait(fixtureURL("/media/pip-disabled"))
        try await startNestedVideoPlayback(of: disabled, button: "#play-video", videoSelector: "#video", requireAutoPiP: false)
        browser.selectTab(id: other.id)
        XCTAssertFalse(auto.miniplayer.isPresented)
        let manualRefusal = expectation(description: "disablepictureinpicture refused")
        var receivedAnswer: String?
        auto.enterManual(itemID: disabled.id, workspace: browser.workspace) { answer in
            receivedAnswer = answer
            manualRefusal.fulfill()
        }
        await fulfillment(of: [manualRefusal], timeout: 8)
        XCTAssertEqual(receivedAnswer, "error:InvalidStateError")
        XCTAssertFalse(auto.miniplayer.isPresented)

        // 4. tearDownAll() on second browser window close.
        let secondWindowController = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondVideo = secondWindowController.openTab(url: fixtureURL("/media/nested-video"))
        let secondLoaded = await waitForLoad(of: secondVideo, title: "Nested Video Fixture")
        XCTAssertTrue(secondLoaded)
        let webKitSecond = try XCTUnwrap(secondVideo as? WebKitTab)
        try await startNestedVideoPlayback(of: secondVideo)
        let secondOther = secondWindowController.openTab(url: fixtureURL("/page-a"))
        _ = await waitForLoad(of: secondOther)
        let secondPopped = await waitUntil(timeout: 8) {
            secondWindowController.autoPictureInPicture.miniplayer.isPresented
        }
        XCTAssertTrue(secondPopped)

        secondWindowController.window?.performClose(nil)
        let tornDown = await waitUntil(timeout: 5) {
            !secondWindowController.autoPictureInPicture.miniplayer.isPresented && !webKitSecond.isHostedInMiniplayer
        }
        XCTAssertTrue(tornDown, "Closing a window tears down its miniplayer panel")
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - Adversarial QA Tests

    /// (#910) A rotated / scaled video in a fixed, blended ancestor under max-z-index page overlays: nothing in the
    /// page is touched (inline styles, root overflow / background, overlays, scroll), the lens crops the video's
    /// box, and nothing needs restoring afterwards. The overlays stay over the video in the panel as they do in the
    /// page — the crop shows the page as it is.
    func testMiniplayerCSSLevel2TransformsContainerOverflowAndSiblingOverlayQA() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/adversarial-video"))
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        let wv = try webView(of: video)

        _ = try await evaluateJavaScript("window.scrollTo(0, 350); 0", in: wv)
        let initialScroll = try await evaluateJavaScript("Math.round(window.scrollY)", in: wv) as? Int
        XCTAssertEqual(initialScroll, 350)
        try await startNestedVideoPlayback(of: video)
        let paneSize = wv.frame.size

        let pageProbe = """
        (() => {
          const ids = ['nested-video', 'anc-l2', 'anc-container', 'anc-fixed', 'sticky-overlay', 'nested-overlay-wrap',
            'nested-sticky-overlay'];
          const out = { html: String(document.documentElement.getAttribute('style')),
            body: String(document.body.getAttribute('style')), scrollY: Math.round(window.scrollY),
            htmlOverflow: getComputedStyle(document.documentElement).overflow,
            bodyBg: getComputedStyle(document.body).backgroundColor };
          for (const id of ids) {
            const el = document.getElementById(id);
            const cs = getComputedStyle(el);
            const r = el.getBoundingClientRect();
            out[id] = [el.getAttribute('style'), cs.position, cs.translate, cs.rotate, cs.scale, cs.zIndex,
              cs.visibility, cs.containerType, Math.round(r.left), Math.round(r.top), Math.round(r.width),
              Math.round(r.height)].join('|');
          }
          return JSON.stringify(out);
        })()
        """
        let before = try await evaluateJavaScript(pageProbe, in: wv) as? String

        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let presented = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(presented)
        let panel = auto.miniplayer.panel
        let cropped = await waitUntil(timeout: 3) { panel.cropRect != nil }
        XCTAssertTrue(cropped)
        XCTAssertEqual(wv.frame.size, paneSize, "The web view keeps its pane size")

        let during = try await evaluateJavaScript(pageProbe, in: wv) as? String
        // (PiP build) The fallback's scoped style sheet hides everything but the video (`visibility` only, #966):
        // apart from computed visibility, containing blocks, root overflow / background, overlays and scroll are
        // untouched; the overlays are hidden and the video is not.
        XCTAssertEqual(Self.styleProbe(during, dropping: 6, of: 12), Self.styleProbe(before, dropping: 6, of: 12),
                       "Containing blocks, root overflow / background, overlays and scroll untouched")
        XCTAssertEqual(Self.styleProbeField(during, "nested-video", 6, of: 12), "visible", "The video stays visible")
        XCTAssertEqual(Self.styleProbeField(during, "sticky-overlay", 6, of: 12), "hidden",
                       "The page's overlay is hidden in the panel")
        let boxValue = try await evaluateJavaScript("""
            (() => { const r = document.getElementById('nested-video').getBoundingClientRect();
              const l = Math.max(0, r.left), t = Math.max(0, r.top);
              return [l, t, Math.min(innerWidth, r.right) - l, Math.min(innerHeight, r.bottom) - t]; })()
            """, in: wv)
        let box = try XCTUnwrap(Self.rect(boxValue))
        let shown = Self.cssRect(fromView: wv.visibleRect, of: wv)
        XCTAssertTrue(Self.covers(box.insetBy(dx: -1.5, dy: -1.5), shown, slack: 0),
                      "The lens shows (part of) the transformed video's box: \(shown) in \(box)")
        XCTAssertGreaterThan(shown.width * shown.height, 1000)

        browser.selectTab(id: video.id)
        let returned = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented && !webKitVideo.isHostedInMiniplayer && wv.window === window
        }
        XCTAssertTrue(returned)
        XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero)
        let after = try await evaluateJavaScript(pageProbe, in: wv) as? String
        XCTAssertEqual(after, before, "Nothing to restore: the page is as it was")
        XCTAssertFalse(NSApp.isActive)
    }

    func testMiniplayerDirectUpdateExitManualAndRapidSwitchQA() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        forceMiniplayerFallback()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        let video = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let webKitVideo = try XCTUnwrap(video as? WebKitTab)
        let wv = try webView(of: video)
        try await startNestedVideoPlayback(of: video)
        let other = try await openTabAndWait(fixtureURL("/page-a"))
        let popped = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(popped)

        // 1. Direct auto.update(displayed: [video.id]) WITHOUT TabPaneView stealing webView back first.
        //    When update runs, wv.superview is panel.lensView (NOT nil); restoreTabViewIfNeeded must still fire
        //    onRestoreTabView and restore webView into TabPaneView.
        let pane = browser.rootView.container.primaryPane
        let originalOnRestore = auto.onRestoreTabView
        var restoredCallbacks: [UUID] = []
        auto.onRestoreTabView = { id in
            restoredCallbacks.append(id)
            if id == video.id {
                pane.show(tab: video)
            } else {
                originalOnRestore?(id)
            }
        }
        defer { auto.onRestoreTabView = originalOnRestore }

        XCTAssertTrue(wv.superview === auto.miniplayer.panel.lensView)
        auto.update(displayed: [video.id], workspace: browser.workspace, enabled: true)
        XCTAssertEqual(restoredCallbacks, [video.id], "Direct auto.update must invoke onRestoreTabView after detachWebView")
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(webKitVideo.isHostedInMiniplayer)
        XCTAssertTrue(wv.superview === pane, "Direct auto.update must restore webView into TabPaneView")
        XCTAssertTrue(wv.window === window)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))

        // Restore browser selection to video so browser state matches displayed pane, then test manual enter + direct auto.update.
        browser.selectTab(id: video.id)
        browser.selectTab(id: other.id)
        let poppedAgain = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(poppedAgain)
        // (2026-12-09) Minimize keeps the video playing (× would pause it, and 2b needs it playing).
        XCTAssertTrue(driver.pressElement(identifier: "aere.miniplayerMinimizeButton", in: auto.miniplayer.panel))
        let closedBeforeManual = await waitUntil(timeout: 5) { !auto.miniplayer.isPresented }
        XCTAssertTrue(closedBeforeManual)

        let manualEntered = expectation(description: "manual enter")
        var manualAnswer: String?
        auto.enterManual(itemID: video.id, workspace: browser.workspace) { answer in
            manualAnswer = answer
            manualEntered.fulfill()
        }
        await fulfillment(of: [manualEntered], timeout: 8)
        XCTAssertEqual(manualAnswer, "ok")
        XCTAssertTrue(auto.miniplayer.isPresented)
        XCTAssertTrue(wv.superview === auto.miniplayer.panel.lensView)

        restoredCallbacks.removeAll()
        auto.update(displayed: [video.id], workspace: browser.workspace, enabled: true)
        XCTAssertEqual(restoredCallbacks, [video.id], "Direct auto.update from manual miniplayer must invoke onRestoreTabView")
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(webKitVideo.isHostedInMiniplayer)
        XCTAssertTrue(wv.superview === pane, "Returning from manual miniplayer via direct auto.update must restore TabPaneView")
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))
        auto.onRestoreTabView = originalOnRestore
        browser.selectTab(id: video.id)

        // 2b. Manual enter while other is displayed -> exitManual while other stays displayed -> selectTab restores TabPaneView.
        browser.selectTab(id: other.id)
        let poppedForExitManual = await waitUntil(timeout: 8) { auto.miniplayer.isPresented }
        XCTAssertTrue(poppedForExitManual)
        auto.exitManual(itemID: video.id, workspace: browser.workspace)
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(webKitVideo.isHostedInMiniplayer)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))
        browser.selectTab(id: video.id)
        XCTAssertTrue(wv.superview is TabPaneView)
        XCTAssertEqual(wv.frame.size, pane.bounds.size)

        // 3. Manual enter when video IS already displayed (shouldContinue == false) takes nothing from the pane.
        browser.selectTab(id: video.id)
        let blockedManual = expectation(description: "manual enter while displayed")
        auto.enterManual(itemID: video.id, workspace: browser.workspace) { _ in
            blockedManual.fulfill()
        }
        await fulfillment(of: [blockedManual], timeout: 8)
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(webKitVideo.isHostedInMiniplayer)
        let domNotStuckAfterCancelledEnter = await waitUntilAsync(timeout: 5) {
            let pos = try? await self.evaluateJavaScript("getComputedStyle(document.getElementById('nested-video')).position", in: wv) as? String
            return pos == "static"
        }
        XCTAssertTrue(domNotStuckAfterCancelledEnter, "A refused enterManual leaves the page alone")
        XCTAssertTrue(wv.superview is TabPaneView && wv.window === window, "A refused enterManual never takes the shown web view")

        // 4. Rapid tab switching (10x back and forth without waiting), ending on other -> video -> clean state.
        for _ in 0..<10 {
            browser.selectTab(id: other.id)
            browser.selectTab(id: video.id)
        }
        browser.selectTab(id: other.id)
        let settledInPanel = await waitUntil(timeout: 8) {
            auto.miniplayer.isPresented && auto.miniplayer.hostedItemID == video.id && webKitVideo.isHostedInMiniplayer
        }
        XCTAssertTrue(settledInPanel, "Rapid switching ending on background tab settles in MiniplayerPanel")

        for _ in 0..<10 {
            browser.selectTab(id: video.id)
            browser.selectTab(id: other.id)
        }
        browser.selectTab(id: video.id)
        let settledBackInTab = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented
                && auto.miniplayer.activeOrPendingItemID == nil
                && !webKitVideo.isHostedInMiniplayer
                && !auto.poppedOut.contains(video.id)
                && wv.superview is TabPaneView
                && wv.window === window
        }
        XCTAssertTrue(settledBackInTab, "Rapid switching ending on video tab must leave zero stale reparenting")
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wv.layer?.transform), CATransform3DIdentity))
        let domCleanAfterRapidSwitch = await waitUntilAsync(timeout: 5) {
            let pos = try? await self.evaluateJavaScript("getComputedStyle(document.getElementById('nested-video')).position", in: wv) as? String
            return pos == "static"
        }
        XCTAssertTrue(domCleanAfterRapidSwitch, "The page is untouched after rapid switching")
        XCTAssertEqual(wv.frame, wv.superview?.bounds ?? .zero, "Back at its pane's bounds after rapid switching")
        XCTAssertFalse(NSApp.isActive)
    }

    func testMiniplayerReplacementNavigationIdempotencyAndAspectClampingQA() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerMiniplayerFixtureRoutes()
        AutoPictureInPicture.useNativePiP = false
        AereSettings.shared.setAutoPictureInPicture(true)
        defer {
            AutoPictureInPicture.useNativePiP = false
            AereSettings.shared.setAutoPictureInPicture(false)
        }

        let browser = try browser
        let auto = browser.autoPictureInPicture

        // 1. Video Tab A -> Video Tab B -> Tab C takeover without leak or dual hosting.
        let tabA = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let wkA = try XCTUnwrap(tabA as? WebKitTab)
        let wvA = try webView(of: tabA)
        try await startNestedVideoPlayback(of: tabA)

        let tabB = try await openTabAndWait(fixtureURL("/media/nested-video"))
        let wkB = try XCTUnwrap(tabB as? WebKitTab)
        let wvB = try webView(of: tabB)
        let popA = await waitUntil(timeout: 8) {
            auto.miniplayer.isPresented && auto.miniplayer.hostedItemID == tabA.id && wkA.isHostedInMiniplayer
        }
        XCTAssertTrue(popA)

        try await startNestedVideoPlayback(of: tabB)
        let tabC = try await openTabAndWait(fixtureURL("/page-a"))
        let popB = await waitUntil(timeout: 8) {
            auto.miniplayer.isPresented && auto.miniplayer.hostedItemID == tabB.id && wkB.isHostedInMiniplayer
        }
        XCTAssertTrue(popB, "Tab B takes over MiniplayerPanel")
        XCTAssertFalse(wkA.isHostedInMiniplayer, "Tab A is no longer hosted")
        XCTAssertFalse(auto.poppedOut.contains(tabA.id), "Tab A removed from poppedOut when replaced")
        XCTAssertTrue(wvA.superview !== auto.miniplayer.panel.lensView)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wvA.layer?.transform), CATransform3DIdentity))
        let domARestored = await waitUntilAsync(timeout: 5) {
            (try? await self.evaluateJavaScript("getComputedStyle(document.getElementById('nested-video')).position", in: wvA) as? String) == "static"
        }
        XCTAssertTrue(domARestored, "Tab A's page untouched on takeover")

        // 2. Navigating the hosted tab away while inside MiniplayerPanel dismisses and cleans up.
        tabB.load(fixtureURL("/page-a"))
        let dismissedOnNav = await waitUntil(timeout: 8) {
            !auto.miniplayer.isPresented
                && !wkB.isHostedInMiniplayer
                && !auto.poppedOut.contains(tabB.id)
                && wvB.superview !== auto.miniplayer.panel.lensView
        }
        XCTAssertTrue(dismissedOnNav, "Navigating hosted tab away must dismiss MiniplayerPanel")
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wvB.layer?.transform), CATransform3DIdentity))
        browser.selectTab(id: tabB.id)
        let navigatedTabVisible = await waitUntil(timeout: 5) { wvB.superview is TabPaneView && tabB.state.url?.path() == "/page-a" }
        XCTAssertTrue(navigatedTabVisible)

        // 3. enterManual on tab with no <video> returns "no-video"; double enterManual on same tab is idempotent.
        let noVideoDone = expectation(description: "no-video enterManual")
        var noVideoAnswer: String?
        auto.enterManual(itemID: tabC.id, workspace: browser.workspace) { answer in
            noVideoAnswer = answer
            noVideoDone.fulfill()
        }
        await fulfillment(of: [noVideoDone], timeout: 8)
        XCTAssertEqual(noVideoAnswer, "no-video")
        XCTAssertFalse(auto.miniplayer.isPresented)

        browser.selectTab(id: tabC.id)
        try await startNestedVideoPlayback(of: tabA)
        let firstManual = expectation(description: "first manual enter")
        var firstAnswer: String?
        auto.enterManual(itemID: tabA.id, workspace: browser.workspace) { answer in
            firstAnswer = answer
            firstManual.fulfill()
        }
        await fulfillment(of: [firstManual], timeout: 8)
        XCTAssertEqual(firstAnswer, "ok")

        let secondManual = expectation(description: "second manual enter")
        var secondAnswer: String?
        auto.enterManual(itemID: tabA.id, workspace: browser.workspace) { answer in
            secondAnswer = answer
            secondManual.fulfill()
        }
        await fulfillment(of: [secondManual], timeout: 8)
        XCTAssertEqual(secondAnswer, "ok")
        XCTAssertTrue(auto.miniplayer.isPresented)
        XCTAssertEqual(auto.miniplayer.hostedItemID, tabA.id)

        auto.exitManual(itemID: tabA.id, workspace: browser.workspace)
        XCTAssertFalse(auto.miniplayer.isPresented)
        XCTAssertFalse(wkA.isHostedInMiniplayer)

        // 4. Extreme and zero aspect ratios: 0x0, 5:1, 9:16, 1:5, NaN, infinity.
        let zeroTab = try await openTabAndWait(fixtureURL("/media/aspect-zero"))
        let wkZero = try XCTUnwrap(zeroTab as? WebKitTab)
        let wvZero = try webView(of: zeroTab)
        browser.selectTab(id: tabC.id)
        let zeroManual = expectation(description: "zero-aspect manual enter")
        var zeroAnswer: String?
        auto.enterManual(itemID: zeroTab.id, workspace: browser.workspace) { answer in
            zeroAnswer = answer
            zeroManual.fulfill()
        }
        await fulfillment(of: [zeroManual], timeout: 8)
        XCTAssertEqual(zeroAnswer, "ok")
        let panel = auto.miniplayer.panel
        XCTAssertEqual(panel.videoAspectRatio, 16.0 / 9.0, accuracy: 0.01)
        XCTAssertGreaterThan(panel.frame.width, 0)
        XCTAssertGreaterThan(panel.frame.height, 0)
        // A 0×0 video has no picture to crop: the lens shows nothing (black), the web view is neither resized nor
        // transformed.
        let zeroSize = wvZero.frame.size
        XCTAssertNil(panel.cropRect)
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wvZero.layer?.transform), CATransform3DIdentity))
        XCTAssertTrue(wvZero.superview === panel.lensView)

        // Direct aspect ratio clamping checks on MiniplayerPanel with live WebView.
        panel.attach(webView: wvZero, aspectRatio: 5.0)
        XCTAssertEqual(panel.videoAspectRatio, 3.0, accuracy: 0.001)
        XCTAssertEqual(panel.viewportContainer.bounds.width / panel.viewportContainer.bounds.height, 3.0, accuracy: 0.02)
        XCTAssertEqual(wvZero.frame.size, zeroSize)

        panel.attach(webView: wvZero, aspectRatio: 9.0 / 16.0)
        XCTAssertEqual(panel.videoAspectRatio, 9.0 / 16.0, accuracy: 0.001)
        XCTAssertGreaterThan(panel.viewportContainer.bounds.height, panel.viewportContainer.bounds.width)
        XCTAssertEqual(wvZero.frame.size, zeroSize)

        panel.attach(webView: wvZero, aspectRatio: 0.2)
        XCTAssertEqual(panel.videoAspectRatio, 0.4, accuracy: 0.001)

        panel.attach(webView: wvZero, aspectRatio: 0)
        XCTAssertEqual(panel.videoAspectRatio, 16.0 / 9.0, accuracy: 0.001)

        panel.attach(webView: wvZero, aspectRatio: .nan)
        XCTAssertEqual(panel.videoAspectRatio, 16.0 / 9.0, accuracy: 0.001)

        panel.attach(webView: wvZero, aspectRatio: .infinity)
        XCTAssertEqual(panel.videoAspectRatio, 16.0 / 9.0, accuracy: 0.001)

        XCTAssertEqual(wvZero.frame.size, zeroSize, "No aspect ratio ever resizes the web view")
        XCTAssertTrue(CATransform3DEqualToTransform(try XCTUnwrap(wvZero.layer?.transform), CATransform3DIdentity))
        // A crop maps aspect-fit into whatever viewport the clamped ratio gave.
        panel.setCrop(CGRect(x: 10, y: 20, width: 160, height: 90))
        XCTAssertEqual(panel.lensView.bounds, CGRect(x: 10, y: 20, width: 160, height: 90))
        XCTAssertLessThanOrEqual(panel.lensView.frame.width, panel.viewportContainer.bounds.width + 0.5)
        XCTAssertLessThanOrEqual(panel.lensView.frame.height, panel.viewportContainer.bounds.height + 0.5)
        XCTAssertEqual(panel.lensView.frame.width / panel.lensView.frame.height, 160.0 / 90.0, accuracy: 0.01)

        auto.exitManual(itemID: zeroTab.id, workspace: browser.workspace)
        XCTAssertFalse(wkZero.isHostedInMiniplayer)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - Helpers

    private func registerMiniplayerFixtureRoutes() {
        fixtureServer.registerRoute("/media/nested-video") { _ in
            .html("""
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <title>Nested Video Fixture</title>
              <style>
                body { margin: 0; padding: 0; }
                .spacer { height: 900px; }
              </style>
            </head>
            <body>
              <div class="spacer"></div>
              <div id="anc-clean">
                <div id="anc-transform" style="transform: translateZ(0px); perspective: 800px; will-change: transform;">
                  <div id="anc-filter" style="filter: brightness(1); backdrop-filter: blur(2px); isolation: isolate;">
                    <div id="anc-contain" style="contain: layout; clip-path: inset(0px); overflow: hidden; opacity: 0.99; visibility: visible;">
                      <div id="anc-pos" style="position: relative; z-index: 1; width: 320px; height: 240px;">
                        <video id="nested-video" src="/media/sample.mp4" loop playsinline style="width: 320px; height: 240px; border: 2px solid red;"></video>
                      </div>
                    </div>
                  </div>
                </div>
              </div>
              <button id="play-nested" onclick="document.getElementById('nested-video').play()">Play</button>
              <div class="spacer"></div>
              <script>
                window.__miniplayerToken = 'tok-' + Math.random().toString(36).slice(2);
                window.__miniplayerLoadCount = (window.__miniplayerLoadCount || 0) + 1;
              </script>
            </body>
            </html>
            """)
        }
        fixtureServer.registerRoute("/media/adversarial-video") { _ in
            .html("""
            <!doctype html>
            <html style="font-size: 16px;">
            <head>
              <meta charset="utf-8">
              <title>Adversarial Video Fixture</title>
              <style>
                .spacer { height: 900px; }
              </style>
            </head>
            <body style="margin: 0px; padding: 0px; overflow: auto; background: rgb(18, 52, 86);">
              <div class="spacer"></div>
              <div id="anc-l2" style="translate: 10px 0px; rotate: 5deg; scale: 0.99;">
                <div id="anc-container" style="container-type: inline-size; overflow: hidden;">
                  <div id="anc-fixed" style="position: fixed; top: 20px; left: 20px; mix-blend-mode: multiply;">
                    <video id="nested-video" src="/media/sample.mp4" loop playsinline style="width: 320px; height: 240px; translate: 15px 5px; rotate: 12deg; scale: 0.5;"></video>
                  </div>
                </div>
              </div>
              <div id="sticky-overlay" style="position: fixed; inset: 0; z-index: 2147483647; background: rgba(255,0,0,0.8);"></div>
              <div id="nested-overlay-wrap">
                <div id="nested-sticky-overlay" style="position: fixed; inset: 0; z-index: 2147483647; visibility: visible !important; pointer-events: auto !important; background: rgba(0,255,0,0.5);"></div>
              </div>
              <button id="play-nested" onclick="document.getElementById('nested-video').play()">Play</button>
              <div class="spacer"></div>
            </body>
            </html>
            """)
        }
        fixtureServer.registerRoute("/media/aspect-zero") { _ in
            .html("""
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><title>Zero Aspect Fixture</title></head>
            <body>
              <video id="zero-video" style="width: 0px; height: 0px;"></video>
            </body>
            </html>
            """)
        }
    }

    private func startNestedVideoPlayback(
        of tab: BrowserTabHandle,
        button: String = "#play-nested",
        videoSelector: String = "#nested-video",
        requireAutoPiP: Bool = true
    ) async throws {
        let wv = try webView(of: tab)
        _ = try await evaluateJavaScript("document.querySelector('\(button)').click(); 0", in: wv)
        let playing = await waitUntilAsync(timeout: 8) {
            let domPlaying = (try? await self.evaluateJavaScript("!document.querySelector('\(videoSelector)').paused", in: wv) as? Bool) == true
            let autoReady = !requireAutoPiP || tab.state.media?.canAutoPictureInPicture == true
            return domPlaying && tab.state.media?.isPlaying == true && autoReady
        }
        XCTAssertTrue(playing, "Expected video to start playing")
    }

    private func checkCanHibernate(_ tab: WebKitTab) async -> Bool {
        await withCheckedContinuation { continuation in
            tab.checkCanHibernate { allowed in
                continuation.resume(returning: allowed)
            }
        }
    }
}

extension MediaE2ETests {
    /// A style probe's JSON (`id → "a|b|c…"`) with one `|` field dropped from every entry of `count` fields
    /// (the fallback style sheet changes computed `visibility` only).
    static func styleProbe(_ json: String?, dropping index: Int, of count: Int) -> [String: String] {
        let object = (try? JSONSerialization.jsonObject(with: Data((json ?? "{}").utf8))) as? [String: Any] ?? [:]
        var out: [String: String] = [:]
        for (key, value) in object {
            var parts = "\(value)".components(separatedBy: "|")
            if parts.count == count { parts.remove(at: index) }
            out[key] = parts.joined(separator: "|")
        }
        return out
    }

    static func styleProbeField(_ json: String?, _ id: String, _ index: Int, of count: Int) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: Data((json ?? "{}").utf8))) as? [String: Any] ?? [:]
        let parts = (object[id] as? String)?.components(separatedBy: "|") ?? []
        return parts.count == count ? parts[index] : nil
    }
}
