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
}
