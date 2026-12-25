//
//  MediaE2ETests+VideoFullscreen.swift
//  Aere BrowserE2ETests
//
//  (2026-12-11, owner's report) Putting a video in fullscreen threw it straight back out. WebKit moves a page in
//  element fullscreen into its own full-screen window on a new macOS Space, so the browser window read "not on the
//  active Space" (#1600's "window left the screen"), the playing video popped into the miniplayer, and taking it into
//  the miniplayer ended the fullscreen. A page in element fullscreen now keeps its window "on screen".
//  Tests never put a real full-screen window on the owner's desktop: the page's fullscreen state is simulated with
//  `WebKitTab.elementFullscreenOverride`, the Space change with `BrowserWindowController.awayFromScreenOverride`.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension MediaE2ETests {
    func testVideoFullscreenStaysInFullscreen() async throws {
        try await scenario("A playing video put in fullscreen stays in fullscreen: no miniplayer, page untouched") {
            let env = try await self.firstContactStart()
            defer {
                BrowserWindowController.awayFromScreenOverride = [:]
                WebKitTab.elementFullscreenOverride = [:]
                self.firstContactFinish()
            }
            let browser = env.browser
            let miniplayer = env.auto.miniplayer
            let videoTab = try XCTUnwrap(env.video as? WebKitTab)

            // Back on the video's tab, playing in the page.
            browser.jumpToTab(id: env.video.id)
            let back = await self.waitUntil(timeout: 8) { !miniplayer.isPresented && env.videoWV.window === env.window }
            XCTAssertTrue(back, "Selecting the video's tab puts the video back in the page")
            XCTAssertFalse(videoTab.isInElementFullscreen, "A page starts out of fullscreen (real WKWebView state)")
            let paneBefore = env.videoWV.superview

            // The page enters element fullscreen (the video's full-screen button): WebKit reports it, then macOS
            // moves to the full-screen window's Space and this window reads "not on the active Space".
            WebKitTab.elementFullscreenOverride[env.video.id] = true
            NotificationCenter.default.post(name: WebKitTab.elementFullscreenDidChange, object: videoTab)
            BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(browser)] = true
            browser.screenPresenceMayHaveChanged()
            XCTAssertTrue(browser.hasPageInElementFullscreen)
            XCTAssertFalse(browser.windowIsAwayFromScreen, "A window whose page is in fullscreen is on screen")
            XCTAssertFalse(browser.isAwayFromScreen)

            try await Task.sleep(for: .milliseconds(1200))
            XCTAssertFalse(miniplayer.isPresented, "Nothing pops into the miniplayer while the video is in fullscreen")
            XCTAssertNil(miniplayer.activeOrPendingItemID, "…and no pop-out is pending")
            XCTAssertFalse(env.auto.poppedOut.contains(env.video.id))
            XCTAssertFalse(env.auto.events.contains { $0.itemID == env.video.id && $0.kind == .enter
                    && $0.result == nil },
                           "No enter request is in flight for the fullscreen video")
            XCTAssertTrue(env.videoWV.superview === paneBefore, "The card keeps the page: it isn't taken out of fullscreen")
            let during = try await self.spikePlayback(env.videoWV)
            XCTAssertFalse(during.paused, "Still playing in fullscreen: \(during)")
            XCTAssertNotEqual(during.mode, "picture-in-picture", "Not moved into a picture in picture presentation: \(during)")

            // A tab-switch path (Split View pane change, etc.) never pops a fullscreen page out either.
            env.auto.update(displayed: [], workspace: browser.workspace, enabled: true)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertFalse(miniplayer.isPresented, "Auto picture in picture skips a page in fullscreen")
            env.auto.update(displayed: Set(browser.displayedItemIDs), workspace: browser.workspace, enabled: true)

            // Fullscreen ends while the window is still on another Space: now it is really away, and the video pops
            // out as it did before (#1600 still works).
            WebKitTab.elementFullscreenOverride[env.video.id] = false
            NotificationCenter.default.post(name: WebKitTab.elementFullscreenDidChange, object: videoTab)
            XCTAssertTrue(browser.isAwayFromScreen, "Leaving fullscreen re-reads the window's place")
            let popped = await self.waitUntil(timeout: 8) { miniplayer.isPresented && miniplayer.hostedItemID == env.video.id }
            XCTAssertTrue(popped, "Away from the screen without fullscreen: the video pops out")

            // Back on screen: the video goes back in the page.
            BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(browser)] = false
            browser.screenPresenceMayHaveChanged()
            let returned = await self.waitUntil(timeout: 8) { !miniplayer.isPresented && env.videoWV.window === env.window }
            XCTAssertTrue(returned, "Coming back puts the video back in the page")
        }
    }
}

@MainActor
extension MediaE2ETests {
    /// (2026-12-14, owner's report) ⌘W on a video in fullscreen glitched the whole window: the tab's web view was pulled
    /// out of WebKit's full-screen window (by the teardown and by the tab-switch fade) and its page closed mid-exit.
    /// The page now leaves fullscreen first, then goes. WebKit's move is simulated: the web view goes into a stand-in
    /// window (never ordered on screen) and a placeholder takes its place in the card, as WebKit's controller does.
    func testClosingATabInVideoFullscreenLetsItLeaveFullscreenFirst() async throws {
        try await scenario("Closing a tab whose video is in fullscreen: the page leaves fullscreen first, then goes") {
            let env = try await self.firstContactStart()
            let savedTimeouts = (WebKitTab.fullscreenExitTimeout, WebKitTab.fullscreenSpaceReturnTimeout)
            let standIn = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 450), styleMask: [.borderless],
                                   backing: .buffered, defer: false)
            standIn.isReleasedWhenClosed = false
            let placeholder = NSView()
            defer {
                placeholder.removeFromSuperview()
                standIn.close()
                (WebKitTab.fullscreenExitTimeout, WebKitTab.fullscreenSpaceReturnTimeout) = savedTimeouts
                BrowserWindowController.awayFromScreenOverride = [:]
                WebKitTab.elementFullscreenOverride = [:]
                self.firstContactFinish()
            }
            let browser = env.browser
            let miniplayer = env.auto.miniplayer
            let videoTab = try XCTUnwrap(env.video as? WebKitTab)
            browser.jumpToTab(id: env.video.id)
            let back = await self.waitUntil(timeout: 8) { !miniplayer.isPresented && env.videoWV.window === env.window }
            XCTAssertTrue(back, "Selecting the video's tab puts the video back in the page")
            let webView = env.videoWV
            let pane = try XCTUnwrap(webView.superview)
            let playing = try await self.spikePlayback(webView)
            XCTAssertFalse(playing.paused, "Playing before fullscreen: \(playing)")

            // In fullscreen, on the full-screen window's Space: WebKit's window holds the web view, a placeholder the card.
            placeholder.frame = webView.frame
            pane.replaceSubview(webView, with: placeholder)
            standIn.contentView?.addSubview(webView)
            WebKitTab.elementFullscreenOverride[env.video.id] = true
            NotificationCenter.default.post(name: WebKitTab.elementFullscreenDidChange, object: videoTab)
            BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(browser)] = true
            browser.screenPresenceMayHaveChanged()
            XCTAssertFalse(browser.isAwayFromScreen)

            // ⌘W: the tab goes at once; nothing takes its web view out of WebKit's window until the exit ends.
            WebKitTab.fullscreenExitTimeout = 1.5
            WebKitTab.fullscreenSpaceReturnTimeout = 0.5
            browser.closeTab(id: env.video.id)  // what ⌘W does once the page allows it
            XCTAssertTrue(videoTab.isClosed)
            XCTAssertNil(browser.workspace.items[env.video.id], "The tab is gone at once")
            XCTAssertNotEqual(browser.selectedItemID, env.video.id)
            XCTAssertTrue(webView.superview === standIn.contentView,
                          "The web view stays in the full-screen window (no fade ghost, no teardown pulls it out)")
            XCTAssertNil(browser.rootView.container.blendGhostWebView, "No tab-switch fade takes the gone page")
            XCTAssertTrue(WebKitTab.isClosedPageLeavingFullscreen, "Its page is still leaving fullscreen")
            XCTAssertFalse(browser.windowIsAwayFromScreen, "Still on the full-screen Space: the window isn't away")
            let stopped = try await self.spikePlayback(webView)
            XCTAssertTrue(stopped.paused, "The gone tab's video stops at once: \(stopped)")
            let nextShown = await self.waitUntil(timeout: 4) {
                (browser.selectedTab as? WebKitTab)?.contentView?.superview === pane
            }
            XCTAssertTrue(nextShown, "The next tab is in the card")
            // (#2432) WebKit's picture of the gone page stayed over every page that came next, and took the clicks. Here
            // WebKit never takes it away.
            XCTAssertNil(placeholder.superview, "WebKit's picture of the gone page left the card with it")
            let next = try XCTUnwrap((browser.selectedTab as? WebKitTab)?.webView)
            let reached = await self.waitUntil(timeout: 4) {
                pane.hitTest(NSPoint(x: pane.frame.midX, y: pane.frame.midY))?.isDescendant(of: next) == true
            }
            XCTAssertTrue(reached, "A click in the card reaches the next page")

            // Fullscreen over: the page goes; once macOS is back on the browser's Space the window re-reads its place.
            let gone = await self.waitUntil(timeout: 6) { webView.superview == nil }
            XCTAssertTrue(gone, "After the exit the web view goes")
            let settled = await self.waitUntil(timeout: 4) { !WebKitTab.isClosedPageLeavingFullscreen }
            XCTAssertTrue(settled)
            let reread = await self.waitUntil(timeout: 4) { browser.isAwayFromScreen }
            XCTAssertTrue(reread, "The window re-reads its place once the page has gone")
            XCTAssertFalse(miniplayer.isPresented, "Nothing popped into the miniplayer")
        }
    }

    /// (#2432) Another tab chosen while a video is in full screen: WebKit's picture of its page doesn't stay over that tab,
    /// and choosing the video's tab again ends full screen as Esc does, and shows the page when that is over.
    func testSwitchingTabsDuringVideoFullscreenLeavesNothingOverThePage() async throws {
        try await scenario("Tabs switched while a video is in fullscreen: nothing covers the other tab, the page comes back") {
            let env = try await self.firstContactStart()
            let standIn = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 450), styleMask: [.borderless],
                                   backing: .buffered, defer: false)
            standIn.isReleasedWhenClosed = false
            let placeholder = NSView()
            defer {
                placeholder.removeFromSuperview()
                standIn.close()
                WebKitTab.elementFullscreenOverride = [:]
                self.firstContactFinish()
            }
            let browser = env.browser
            let videoTab = try XCTUnwrap(env.video as? WebKitTab)
            browser.jumpToTab(id: env.video.id)
            let back = await self.waitUntil(timeout: 8) { !env.auto.miniplayer.isPresented && env.videoWV.window === env.window }
            XCTAssertTrue(back, "Selecting the video's tab puts the video back in the page")
            let webView = env.videoWV
            let pane = try XCTUnwrap(webView.superview)
            placeholder.frame = webView.frame
            pane.replaceSubview(webView, with: placeholder)
            standIn.contentView?.addSubview(webView)
            WebKitTab.elementFullscreenOverride[env.video.id] = true
            NotificationCenter.default.post(name: WebKitTab.elementFullscreenDidChange, object: videoTab)
            (pane as? TabPaneView)?.show(tab: env.video)  // what a refresh of the card does
            XCTAssertTrue(placeholder.superview === pane, "While its tab is shown the picture stays: WebKit needs its place")
            XCTAssertTrue(webView.superview === standIn.contentView, "…and the page stays in fullscreen")

            // Counts what asks WebKit to leave fullscreen (Aere's own script world).
            videoTab.callInAereWorld("Document.prototype.webkitExitFullscreen = () => { window.__left = (window.__left || 0) + 1; };")

            browser.jumpToTab(id: env.page.id)
            let other = await self.waitUntil(timeout: 4) { env.pageWV.superview === pane }
            XCTAssertTrue(other, "The other tab is in the card")
            XCTAssertNil(placeholder.superview, "Nothing of the page in fullscreen is left over it")

            browser.jumpToTab(id: env.video.id)
            XCTAssertTrue(webView.superview === standIn.contentView, "The page isn't pulled out of fullscreen")
            let asked = await videoTab.evaluateInAereWorld("return window.__left || 0;") as? Int
            XCTAssertEqual(asked, 1, "…it is asked to leave, once: the card would stay empty")

            // Fullscreen over: WebKit has no place to put the page back.
            WebKitTab.elementFullscreenOverride[env.video.id] = false
            webView.removeFromSuperview()
            let returned = await self.waitUntil(timeout: 4) { webView.superview === pane }
            XCTAssertTrue(returned, "The page is in its card again")

            // In fullscreen from this window, and its tab chosen in a second one meanwhile: WebKit puts the page back here,
            // and the window it was chosen in last gets it.
            pane.replaceSubview(webView, with: placeholder)
            standIn.contentView?.addSubview(webView)
            WebKitTab.elementFullscreenOverride[env.video.id] = true
            let second = try XCTUnwrap(self.app.openBrowserWindow())
            defer { second.window?.close() }
            XCTAssertEqual(second.selectedItemID, env.video.id)
            XCTAssertTrue(webView.superview === standIn.contentView, "A new window doesn't pull it out of fullscreen")
            WebKitTab.elementFullscreenOverride[env.video.id] = false
            pane.replaceSubview(placeholder, with: webView)
            AereAppController.shared.pageMayBeFree(videoTab)  // WebKit's state change says so in the app
            let taken = await self.waitUntil(timeout: 4) { webView.window === second.window }
            XCTAssertTrue(taken, "The second window has its page")
        }
    }
}
