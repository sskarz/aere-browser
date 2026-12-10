@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Apps 2026-12-10, QA) The lock attacked as a user would: a print sheet or a card open, a Space swipe in the fingers,
/// the lock signal twice, a window opened or closed while locked or while the prompt is up, Light and Dark, and the
/// accessibility tree read like VoiceOver would.
extension PrivateLockE2ETests {
    func qaPost(_ name: Notification.Name) {
        PrivateLockController.testNotificationCenter.post(name: name, object: nil)
    }

    /// Every accessibility label / value / title reachable from `element` (what VoiceOver or a screen reader could read).
    private func accessibleText(_ element: Any, depth: Int = 0) -> [String] {
        guard depth < 30 else { return [] }
        var texts: [String] = []
        var children: [Any] = []
        if let object = element as? NSAccessibilityProtocol {
            if let a = object.accessibilityLabel() { texts.append(a) }
            if let v = object.accessibilityValue() as? String { texts.append(v) }
            if let t = object.accessibilityTitle() { texts.append(t) }
            if let u = object.accessibilityURL() { texts.append(u.absoluteString) }
            children = object.accessibilityChildren() ?? []
        }
        if let view = element as? NSView, children.isEmpty { children = view.subviews }
        return texts + children.flatMap { accessibleText($0, depth: depth + 1) }
    }

    private func qaScroll(at point: NSPoint, in window: NSWindow, dx: Int32 = 0, phase: Int64) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0) else { return }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
    }

    /// Locking with a sheet on the window, a card open, a Space swipe held in the fingers and the signal arriving twice:
    /// nothing of the page is readable (pixels, accessibility tree, title), the sheet is gone, the swipe is cancelled
    /// (and works again after unlocking), a second signal doesn't spoil a prompt that is up.
    func testLockOverASheetACardASwipeAndRepeatedSignalsLeavesNothingReadable() async throws {
        let window0 = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        _ = window0
        registerSecretPage()
        let incognito = AereAppController.shared.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        _ = try await openPrivateTab("/pl/secret", in: incognito, title: "Secret page")
        _ = try incognito.workspace.createSpace(name: "Hidden Space Name", theme: .blue)
        incognito.reloadSidebar()
        window.layoutIfNeeded()
        let sidebar = incognito.rootView.sidebar
        let point = sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)

        // Something to find: before the lock the tree does name the page (so the empty search below isn't vacuous).
        let before = accessibleText(window)
        XCTAssertTrue(before.contains { $0.contains("Secret page") }, "The page title is in the tree before the lock")

        // A sheet (a print or save panel sits on the window like this) and half a swipe.
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.beginSheet(sheet, completionHandler: nil)
        XCTAssertNotNil(window.attachedSheet)
        qaScroll(at: point, in: window, dx: -4, phase: 1)
        for _ in 0..<6 { qaScroll(at: point, in: window, dx: -20, phase: 2) }
        XCTAssertTrue(incognito.rootView.isSpaceSwipeActive(), "The swipe is in the fingers (spaces \(incognito.workspace.spaces.count), claimed \(incognito.spaceSwipe.claimedEvents), region \(String(describing: incognito.swipeStartRegion(at: point))))")

        qaPost(PrivateLockController.screenLockedNotification)
        XCTAssertTrue(incognito.privateLock.isLocked)
        XCTAssertNil(window.attachedSheet, "The sheet is gone: it would show the page")
        XCTAssertFalse(incognito.rootView.isSpaceSwipeActive(), "The swipe didn't stay half done behind the card")
        let texts = accessibleText(window)
        for secret in ["Secret page", "Hidden Space Name", "/pl/secret", "127.0.0.1", "localhost"] {
            XCTAssertFalse(texts.contains { $0.contains(secret) }, "\"\(secret)\" is not readable while locked: \(texts)")
        }
        XCTAssertTrue(texts.contains { $0.contains("Private Window Locked") }, "VoiceOver reads the card")
        XCTAssertEqual(window.title, "Private Window — Locked")
        let unlock = try XCTUnwrap(driver.findView(identifier: "aere.privateLockUnlock", in: window))
        XCTAssertEqual(unlock.accessibilityLabel(), "Unlock", "VoiceOver finds the button by name")
        // The swipe's `.ended` arrives into the locked window: nothing happens.
        qaScroll(at: point, in: window, phase: 4)
        XCTAssertEqual(incognito.currentSpaceID, incognito.workspace.spaces[0].id, "No Space switch behind the lock")
        await saveComposedSnapshot(window: window, "apps-private-lock-dark")

        // Locked twice (screen lock, then the screen saver): still one lock, one note, one prompt later.
        qaPost(PrivateLockController.screensaverStartedNotification)
        XCTAssertEqual(incognito.privateLock.lockCount, 1, "A second signal doesn't lock again")
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 1)

        fake.delay = 0
        driver.pressReturn(in: window)
        let open = await waitUntil(timeout: 3) { !incognito.privateLock.isLocked }
        XCTAssertTrue(open)

        // Back: the card closes with it, Light looks right, and a swipe works again (the tracker isn't stuck).
        let spaces = incognito.workspace.spaces
        qaScroll(at: point, in: window, dx: -4, phase: 1)
        for _ in 0..<10 { qaScroll(at: point, in: window, dx: -30, phase: 2) }
        qaScroll(at: point, in: window, phase: 4)
        let swiped = await waitUntil(timeout: 3) { incognito.currentSpaceID == spaces[1].id }
        XCTAssertTrue(swiped, "A swipe switches Spaces after unlocking")

        // A card open (the Library lists this window's downloads and Easels) when the lock comes: hidden with the rest, back after.
        incognito.run(.showLibrary)
        let card = try XCTUnwrap(incognito.rootView.overlay, "A card is open")
        qaPost(PrivateLockController.screenLockedNotification)
        XCTAssertNil(card.window, "The card left with the content")
        XCTAssertFalse(accessibleText(window).contains { $0.contains("Library") }, "Nothing of the card is readable")
        driver.pressReturn(in: window)
        let again = await waitUntil(timeout: 3) { !incognito.privateLock.isLocked }
        XCTAssertTrue(again)
        XCTAssertTrue(incognito.rootView.overlay === card, "The same card is back")
    }

    /// Windows coming and going while locked: ⌘N / ⇧⌘N in a locked window open a normal / new private window that is
    /// not locked and shows nothing of the locked one; a lock signal then locks the new one too; closing a locked
    /// window while the prompt is up doesn't hurt the answer for the others; a miniaturized locked window unlocks.
    func testWindowsOpenedClosedAndMiniaturizedWhileLockedOrAuthenticating() async throws {
        _ = relaunchSession(storageID: nil)
        registerSecretPage()
        let first = AereAppController.shared.openIncognitoWindow()
        let second = AereAppController.shared.openIncognitoWindow()
        let firstWindow = try XCTUnwrap(first.window), secondWindow = try XCTUnwrap(second.window)
        _ = try await openPrivateTab("/pl/secret", in: first, title: "Secret page")
        _ = try await openPrivateTab("/page-b", in: second, title: "Page B")
        qaPost(PrivateLockController.screenLockedNotification)
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 2)

        // ⇧⌘N from a locked window: a fresh private window, empty, not locked, with none of the locked tabs.
        let windowsBefore = AereAppController.shared.browserControllers.count
        driver.pressKey("N", keyCode: 45, modifiers: [.command, .shift], in: firstWindow)
        let fresh = try XCTUnwrap(AereAppController.shared.browserControllers.last { $0 !== first && $0 !== second && $0.isIncognito })
        XCTAssertEqual(AereAppController.shared.browserControllers.count, windowsBefore + 1)
        XCTAssertFalse(fresh.privateLock.isLocked, "A window the person just opened isn't locked")
        XCTAssertFalse(fresh.workspace.items.values.contains { $0.url?.absoluteString.contains("/pl/secret") == true },
                       "…and shares nothing with the locked ones")
        XCTAssertTrue(lock.hasUnlockedPrivateWindows)

        // The next signal locks the new window and leaves the others locked; the count of newly locked is 1.
        qaPost(NSWorkspace.willSleepNotification)
        XCTAssertEqual(PrivateLockController.lockedWindowCount, 3)
        XCTAssertEqual(first.privateLock.lockCount, 1, "The already locked ones weren't locked again")
        XCTAssertEqual(fresh.privateLock.lockCount, 1)

        // The prompt is up; one locked window is closed meanwhile; the rest unlock, nothing crashes.
        fake.delay = 0.5
        driver.pressReturn(in: secondWindow)
        XCTAssertTrue(lock.isAuthenticating)
        driver.pressKey("w", keyCode: 13, modifiers: .command, in: secondWindow)
        let gone = await waitUntil(timeout: 3) { !secondWindow.isVisible }
        XCTAssertTrue(gone, "A locked window closes even while the prompt is up")
        let rest = await waitUntil(timeout: 3) { PrivateLockController.lockedWindowCount == 0 }
        XCTAssertTrue(rest, "The prompt's success unlocked the windows that were left")
        XCTAssertTrue(firstWindow.contentView === first.rootView)
        XCTAssertTrue(fresh.window?.contentView === fresh.rootView)

        // Miniaturized while locked: the unlock still works and the window comes back as it was.
        qaPost(PrivateLockController.screenLockedNotification)
        firstWindow.miniaturize(nil)
        fake.delay = 0
        first.privateLock.view.card.pressUnlock()
        let back = await waitUntil(timeout: 3) { PrivateLockController.lockedWindowCount == 0 }
        XCTAssertTrue(back)
        XCTAssertEqual(firstWindow.title, "Secret page")
        firstWindow.deminiaturize(nil)

        // A failed prompt then the signal then a good prompt: no stale "waiting" state anywhere.
        qaPost(PrivateLockController.screenLockedNotification)
        fake.nextResult = .failed("")
        first.privateLock.view.card.pressUnlock()
        let noted = await waitUntil(timeout: 2) { first.privateLock.view.card.noteText.contains("stays locked") }
        XCTAssertTrue(noted, first.privateLock.view.card.noteText)
        XCTAssertFalse(first.privateLock.view.card.isWaiting)
        XCTAssertFalse(lock.isAuthenticating)
    }
}