@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Apps 2026-12-10) Private window lock. User story: I have a private window with a page and some music playing, and a
/// normal window beside it. I lock my Mac (or it sleeps). When I come back my private window shows only a card,
/// "Private Window Locked": no page, no tab titles, no address, the music has stopped; my normal window is as it was.
/// I press Return (or click Unlock), Touch ID asks once, and the window is back exactly as I left it — same pages, not
/// reloaded, music still paused. A failed or cancelled Touch ID keeps it locked. From my normal window "Lock Private
/// Windows" in the Command Bar locks every private window at once; with the setting off only that command locks.
/// Closing a locked window just closes it.
@MainActor
final class PrivateLockE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        PrivateLockController.shared.resetForTests()
    }

    override func tearDownWithError() throws {
        PrivateLockController.shared.resetForTests()
        try super.tearDownWithError()
    }

    var lock: PrivateLockController { PrivateLockController.shared }
    var fake: FakePrivateLockAuthenticator { lock.fakeAuthenticator! }

    func post(_ name: Notification.Name) {
        PrivateLockController.testNotificationCenter.post(name: name, object: nil)
    }

    func registerSecretPage() {
        fixtureServer.registerRoute("/pl/secret") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Secret page</title>
            <style>html,body{margin:0;height:100%;background:#ff00ff}</style></head>
            <body><div id="load-token">\(Int(Date().timeIntervalSince1970 * 1000))</div></body></html>
            """)
        }
    }

    func openPrivateTab(_ path: String, in incognito: BrowserWindowController, title: String) async throws -> BrowserTabHandle {
        let tab = incognito.openTab(url: fixtureURL(path))
        let loaded = await waitForLoad(of: tab, title: title)
        XCTAssertTrue(loaded, "\(path) loads in the private window")
        return tab
    }

    private func webViews(in view: NSView?) -> [WKWebView] {
        guard let view else { return [] }
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap { webViews(in: $0) }
    }

    /// The window's pixels with each shown web view's own snapshot over it (WebKit's layers don't `cacheDisplay`).
    private func composedBitmap(of window: NSWindow) async -> NSBitmapImageRep? {
        guard let content = window.contentView else { return nil }
        content.layoutSubtreeIfNeeded()
        var stand: [NSView] = []
        for web in webViews(in: content) where !web.isHiddenOrHasHiddenAncestor && web.bounds.width > 1 {
            guard let superview = web.superview, let image = await snapshotImage(of: web) else { continue }
            let imageView = NSImageView(frame: web.frame)
            imageView.image = image
            imageView.imageScaling = .scaleAxesIndependently
            superview.addSubview(imageView, positioned: .above, relativeTo: web)
            stand.append(imageView)
        }
        defer { stand.forEach { $0.removeFromSuperview() } }
        return driver.captureBitmap(for: content)
    }

    private func magentaPixels(_ window: NSWindow) async -> Int {
        guard let bitmap = await composedBitmap(of: window) else { return -1 }
        return countPixels(in: bitmap, near: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1), tolerance: 0.1, step: 4)
    }

    private func mediaPaused(_ web: WKWebView) async throws -> Bool {
        try await evaluateJavaScript("document.querySelector('audio').paused", in: web) as? Bool ?? false
    }

    /// Screen lock with a page and playing audio in a private window and a normal window beside it: the private content
    /// leaves the window (no web view, sidebar or page pixels; neutral title), audio pauses, keys do nothing, the
    /// normal window is untouched; Return + Touch ID brings back the same web views without a reload, audio still paused.
    func testScreenLockHidesPrivateContentPausesMediaAndUnlockBringsItBackWithoutReload() async throws {
        _ = relaunchSession(storageID: nil)
        registerSecretPage()
        XCTAssertTrue(AereSettings.shared.privateLockEnabled, "On by default")
        let normal = try browser
        let normalTab = try await openTabAndWait(fixtureURL("/page-a"))
        let normalWeb = try webView(of: normalTab)

        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        let audioTab = try await openPrivateTab("/media/audio", in: incognito, title: "Audio Fixture")
        let audioWeb = try webView(of: audioTab)
        _ = try await evaluateJavaScript("document.querySelector('#play-audio').click(); 0", in: audioWeb)
        let playing = await waitUntil(timeout: 8) { audioTab.state.media?.isPlaying == true }
        XCTAssertTrue(playing, "The private page plays")
        let secret = try await openPrivateTab("/pl/secret", in: incognito, title: "Secret page")
        let secretWeb = try webView(of: secret)
        let token = try await loadToken(of: secret)
        let requests = fixtureServer.requestCount(matchingPath: "/pl/secret")
        let before = await magentaPixels(window)
        XCTAssertGreaterThan(before, 100, "The page is on screen before the lock")
        XCTAssertEqual(window.title, "Secret page")
        let sharing = window.sharingType

        // The screen locks (the real observer path, through the test notification centre).
        post(PrivateLockController.screenLockedNotification)
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 1)
        XCTAssertTrue(incognito.privateLock.isLocked)
        XCTAssertEqual(lock.triggers, [.screenLocked])
        XCTAssertTrue(window.contentView === incognito.privateLock.view, "The lock card is the window's content")
        XCTAssertNil(secretWeb.window, "The page's web view left the window")
        XCTAssertNil(audioWeb.window)
        XCTAssertTrue(webViews(in: window.contentView).isEmpty, "No web view anywhere in the window")
        XCTAssertNil(incognito.rootView.sidebar.window, "Tab titles and the address left with it")
        XCTAssertNotNil(driver.findView(identifier: "aere.privateLockCard", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.privateLockUnlock", in: window))
        XCTAssertEqual(window.title, "Private Window — Locked")
        XCTAssertEqual(window.sharingType, sharing, "Sharing type unchanged: there is nothing left to hide")
        let lockedPixels = await magentaPixels(window)
        XCTAssertEqual(lockedPixels, 0, "No page pixels in a window picture")
        await saveComposedSnapshot(window: window, "apps-private-lock-locked")
        let paused = await waitUntilAsync(timeout: 4) { (try? await self.mediaPaused(audioWeb)) == true }
        XCTAssertTrue(paused, "The private page's audio paused")
        // The normal window never locks.
        XCTAssertFalse(normal.privateLock.isLocked)
        XCTAssertNotNil(normalWeb.window)
        XCTAssertTrue(normal.window?.contentView === normal.rootView)

        // Keys in the locked window do nothing (⌘T would open the Command Bar with tab titles; ⌘L the address).
        let ignoredBefore = incognito.privateLock.ignoredKeys
        driver.pressKey("t", keyCode: 17, modifiers: .command, in: window)
        driver.pressKey("l", keyCode: 37, modifiers: .command, in: window)
        XCTAssertNil(commandBarPanel(), "No Command Bar over a locked window")
        XCTAssertEqual(incognito.privateLock.ignoredKeys, ignoredBefore + 2)
        XCTAssertTrue(incognito.hasNoPageSelected, "Page menu items are off while locked")

        // Return presses Unlock: one prompt, then everything is back as it was.
        driver.pressReturn(in: window)
        let unlocked = await waitUntil(timeout: 3) { !incognito.privateLock.isLocked }
        XCTAssertTrue(unlocked)
        XCTAssertEqual(fake.reasons, [PrivateLockController.unlockReason])
        XCTAssertTrue(window.contentView === incognito.rootView)
        XCTAssertTrue((secret as? WebKitTab)?.webView === secretWeb, "The same web view")
        XCTAssertTrue(secretWeb.window === window, "…back in the window")
        let tokenAfter = try await loadToken(of: secret)
        XCTAssertEqual(tokenAfter, token, "Not reloaded")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pl/secret"), requests, "No new request")
        XCTAssertEqual(window.title, "Secret page")
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 0)
        XCTAssertFalse(incognito.hasNoPageSelected)
        let stillPaused = try await mediaPaused(audioWeb)
        XCTAssertTrue(stillPaused, "Unlocking doesn't start the music again")
        let pixelsBack = await waitUntilAsync(timeout: 3) { await self.magentaPixels(window) > 100 }
        XCTAssertTrue(pixelsBack, "The page shows again")
        await saveComposedSnapshot(window: window, "apps-private-lock-unlocked")
    }

    /// A failed and a cancelled unlock keep it locked with a note; presses while the prompt is up do nothing; a lock
    /// that arrives while the prompt is up wins over that prompt's success.
    func testFailedCancelledRepeatedAndOvertakenUnlocksKeepItLocked() async throws {
        _ = relaunchSession(storageID: nil)
        registerSecretPage()
        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        _ = try await openPrivateTab("/pl/secret", in: incognito, title: "Secret page")
        post(NSWorkspace.willSleepNotification)
        XCTAssertTrue(incognito.privateLock.isLocked, "Sleep locks")
        let card = incognito.privateLock.view.card
        let button = try XCTUnwrap(driver.findView(identifier: "aere.privateLockUnlock", in: window))
        func clickUnlock() {
            window.contentView?.layoutSubtreeIfNeeded()
            driver.clickInWindow(at: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: window)
        }

        fake.nextResult = .failed("Not recognised")
        clickUnlock()
        let failed = await waitUntil(timeout: 2) { card.noteText.contains("Not recognised") }
        XCTAssertTrue(failed, "Note: \(card.noteText)")
        XCTAssertTrue(incognito.privateLock.isLocked, "A failed unlock keeps it locked")
        XCTAssertTrue(webViews(in: window.contentView).isEmpty)

        fake.nextResult = .cancelled
        driver.pressReturn(in: window)
        let cancelled = await waitUntil(timeout: 2) { card.noteText.contains("cancelled") }
        XCTAssertTrue(cancelled, "Note: \(card.noteText)")
        XCTAssertTrue(incognito.privateLock.isLocked)
        XCTAssertEqual(lock.authRequests, 2)

        // While the prompt is up: the button is off and Return does nothing more.
        fake.nextResult = .success
        fake.delay = 0.6
        driver.pressReturn(in: window)
        XCTAssertTrue(lock.isAuthenticating)
        XCTAssertTrue(card.isWaiting, "Unlock is off while the prompt is up")
        driver.pressReturn(in: window)
        driver.pressReturn(in: window)
        clickUnlock()
        XCTAssertEqual(lock.ignoredUnlockPresses, 2, "Two Returns ignored; the click hit a disabled button")
        XCTAssertEqual(lock.authRequests, 3, "One prompt at a time")
        let unlocked = await waitUntil(timeout: 3) { !incognito.privateLock.isLocked }
        XCTAssertTrue(unlocked)

        // The screen saver locks again; the screen locks while the next prompt is up: that prompt's success loses.
        post(PrivateLockController.screensaverStartedNotification)
        XCTAssertTrue(incognito.privateLock.isLocked)
        driver.pressReturn(in: window)
        post(PrivateLockController.screenLockedNotification)
        let answered = await waitUntil(timeout: 3) { !self.lock.isAuthenticating }
        XCTAssertTrue(answered)
        XCTAssertTrue(incognito.privateLock.isLocked, "A lock during the prompt wins")
        XCTAssertTrue(card.noteText.contains("Locked again"), "Note: \(card.noteText)")
        fake.delay = 0
        driver.pressReturn(in: window)
        let finallyUnlocked = await waitUntil(timeout: 2) { !incognito.privateLock.isLocked }
        XCTAssertTrue(finallyUnlocked)
        XCTAssertEqual(lock.triggers, [.systemSleep, .screensaverStarted, .screenLocked])
        XCTAssertEqual(incognito.privateLock.lockCount, 2)
    }

    /// With the setting off the Mac's lock doesn't lock, but "Lock Private Windows" typed in a normal window's Command
    /// Bar locks every private window; one unlock brings all back; the command is offered only while one is unlocked;
    /// the switch survives a relaunch.
    func testCommandFromANormalWindowLocksAllAndTheSettingOnlyGovernsAutomaticLocks() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        registerSecretPage()
        AereSettings.shared.setPrivateLockEnabled(false)
        _ = relaunchSession(storageID: storage)
        registerSecretPage()
        XCTAssertFalse(AereSettings.shared.privateLockEnabled, "The switch survives a relaunch")
        let normal = try browser
        XCTAssertFalse(normal.availableCommands.contains(.lockPrivateWindows), "Nothing to lock yet")

        let first = AereAppController.shared.openIncognitoWindow()
        let second = AereAppController.shared.openIncognitoWindow()
        _ = try await openPrivateTab("/pl/secret", in: first, title: "Secret page")
        _ = try await openPrivateTab("/page-b", in: second, title: "Page B")
        post(PrivateLockController.screenLockedNotification)
        post(NSWorkspace.willSleepNotification)
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 0, "Setting off: the Mac's lock and sleep don't lock")
        XCTAssertEqual(lock.ignoredTriggers, 2)

        XCTAssertTrue(normal.availableCommands.contains(.lockPrivateWindows))
        try runCommand("lock private windows", in: normal)
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 2, "Both private windows locked from the normal window")
        XCTAssertFalse(normal.privateLock.isLocked)
        XCTAssertEqual(lock.triggers.last, .command)
        XCTAssertFalse(normal.availableCommands.contains(.lockPrivateWindows), "Not offered when all are locked")
        // A locked window runs no command (a menu item reaching `run` directly).
        first.run(.showLibrary)
        XCTAssertNil(first.rootView.overlay)

        // One unlock (in the second window) brings both back.
        driver.pressReturn(in: try XCTUnwrap(second.window))
        let both = await waitUntil(timeout: 3) { PrivateLockController.lockedWindowCount == 0 }
        XCTAssertTrue(both)
        XCTAssertEqual(fake.reasons.count, 1, "One prompt for both windows")
        XCTAssertEqual(first.window?.title, "Secret page")
        XCTAssertEqual(second.window?.title, "Page B")

        // Rapid: lock / unlock five times through the real paths; it ends unlocked with the content in place.
        for _ in 0..<5 {
            try runCommand("lock private", in: normal)
            XCTAssertEqual(PrivateLockController.lockedWindowCount, 2)
            driver.pressReturn(in: try XCTUnwrap(first.window))
            let open = await waitUntil(timeout: 2) { PrivateLockController.lockedWindowCount == 0 }
            XCTAssertTrue(open)
        }
        XCTAssertTrue(first.window?.contentView === first.rootView)
        XCTAssertEqual(webViews(in: first.window?.contentView).count, 1)
    }

    /// Split View, an open Peek, the Command Bar and a private Little Arc when the window locks: all hidden (the
    /// Command Bar closed), all back on unlock with the same web views; ⌘W closes a locked window and nothing stays.
    func testSplitViewPeekLittleArcHiddenAndClosingALockedWindowLeavesNothing() async throws {
        _ = relaunchSession(storageID: nil)
        registerSecretPage()
        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        let left = try await openPrivateTab("/pl/secret", in: incognito, title: "Secret page")
        let right = try await openPrivateTab("/page-b", in: incognito, title: "Page B")
        incognito.selectTab(id: left.id)
        XCTAssertTrue(incognito.addToSplit(right.id), "Split View in the private window")
        let leftWeb = try webView(of: left), rightWeb = try webView(of: right)

        // The Command Bar open with text typed (it lists tab titles) when the screen locks: it closes.
        incognito.showCommandBar(.newTab)
        let panel = try XCTUnwrap(commandBarPanel())
        driver.typeKeys("secret", in: panel)
        post(PrivateLockController.screenLockedNotification)
        XCTAssertTrue(incognito.privateLock.isLocked)
        XCTAssertNil(commandBarPanel(), "The Command Bar closed")
        XCTAssertNil(leftWeb.window)
        XCTAssertNil(rightWeb.window, "Both Split panes left the window")
        driver.pressReturn(in: window)
        let firstUnlock = await waitUntil(timeout: 3) { !incognito.privateLock.isLocked }
        XCTAssertTrue(firstUnlock)
        XCTAssertNil(commandBarPanel(), "It doesn't come back by itself")

        // A Peek and a private Little Arc when the Mac sleeps.
        incognito.showPeek(fixtureURL("/peek-target"))
        let peekTab = try XCTUnwrap(incognito.peek?.tab)
        let peekLoaded = await waitForLoad(of: peekTab)
        XCTAssertTrue(peekLoaded)
        let peekWeb = try webView(of: peekTab)
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/page-c"),
                                                                             privateWorkspace: incognito.workspace))
        let littlePanel = try XCTUnwrap(littleArc.window)
        let arcLoaded = await waitForLoad(of: littleArc.tab)
        XCTAssertTrue(arcLoaded)
        XCTAssertTrue(littlePanel.isVisible)
        XCTAssertTrue(littleArc.isPrivate)
        post(NSWorkspace.willSleepNotification)
        XCTAssertTrue(incognito.privateLock.isLocked)
        for (name, web) in [("left", leftWeb), ("right", rightWeb), ("peek", peekWeb)] {
            XCTAssertNil(web.window, "\(name) left the window")
        }
        XCTAssertFalse(littlePanel.isVisible, "The private Paper Plane is hidden")
        let lockedPixels = await magentaPixels(window)
        XCTAssertEqual(lockedPixels, 0)

        driver.pressReturn(in: window)
        let unlocked = await waitUntil(timeout: 3) { !incognito.privateLock.isLocked }
        XCTAssertTrue(unlocked)
        for (name, web) in [("left", leftWeb), ("right", rightWeb), ("peek", peekWeb)] {
            XCTAssertTrue(web.window === window, "\(name) is back")
        }
        XCTAssertTrue(incognito.peek?.tab === peekTab, "The same Fold")
        XCTAssertTrue(littlePanel.isVisible, "The Paper Plane is back")

        // Locked from its own Command Bar, then ⌘W: the window goes, its Little Arc too, nothing stays registered.
        try runCommand("lock private windows", in: incognito)
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 1)
        driver.pressKey("w", keyCode: 13, modifiers: .command, in: window)
        let closed = await waitUntil(timeout: 3) { !window.isVisible }
        XCTAssertTrue(closed, "⌘W closes a locked window")
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 0)
        XCTAssertFalse(lock.hasUnlockedPrivateWindows)
        XCTAssertFalse(AereAppController.shared.littleArcControllers.contains { $0 === littleArc }, "Its Paper Plane closed too")
        XCTAssertFalse(littlePanel.isVisible)
        XCTAssertFalse(AereAppController.shared.browserControllers.contains { $0 === incognito })
    }
}
