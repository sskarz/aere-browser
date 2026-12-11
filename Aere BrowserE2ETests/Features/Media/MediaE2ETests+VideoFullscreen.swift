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
