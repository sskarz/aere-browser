@testable import Aere_Browser
import AppKit
import Foundation
import os
import QuartzCore
import WebKit
import XCTest

/// (State-blending transitions, #480-#489) Overlay cards, the Command Bar, Peek, the tab switch, sidebar rows and the
/// find bar blend between their two states instead of snapping. Under the test host animations are instant unless
/// `AereMotion.durationOverride` is set; the clock is held (`AereMotion.holdsClock`) so a test can look at the layers
/// at a chosen point of the movement (their presentation values) before letting the run land.
@MainActor
extension MotionE2ETests {

    /// The uniform scale of a layer's transform (m11) as drawn now.
    private func scale(_ layer: CALayer?) -> CGFloat {
        CATransaction.flush()
        return (layer?.presentation()?.transform ?? layer?.transform)?.m11 ?? -1
    }

    /// A card that counts how often it was told it is gone.
    private final class CountingCard: OverlayCardView {
        var dismissCount = 0
        override func overlayDidDismiss() { dismissCount += 1 }
        override func preferredSize(maxWidth: CGFloat) -> NSSize { NSSize(width: 300, height: 180) }
    }

    private func present(_ id: String = "aere.test.blendCard", in browser: BrowserWindowController) -> CountingCard {
        let card = CountingCard(identifier: id, title: "Blend")
        browser.rootView.presentOverlay(card, placement: .centered, identifier: "aere.test.blendOverlay") { [weak browser] in
            browser?.dismissOverlay()
        }
        return card
    }

    // MARK: Overlay cards

    func overlayCardFadesAndGrowsInThenOutAndIsDismissedOnce() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        let card = present(in: browser)
        let overlay = try XCTUnwrap(root.overlay)

        // Findable and in place at once, even though it is still coming in.
        XCTAssertNotNil(driver.findView(identifier: "aere.test.blendCard", in: window))
        XCTAssertEqual(root.overlayBlendsStarted, 1)
        XCTAssertEqual(AereMotion.activeCount, 1)
        XCTAssertEqual(opacity(overlay.layer), 0, accuracy: 0.01, "starts invisible")
        XCTAssertEqual(scale(card.layer), 0.96, accuracy: 0.01, "starts a little smaller")
        at(0.5)
        let midOpacity = opacity(overlay.layer)
        let midScale = scale(card.layer)
        XCTAssertGreaterThan(midOpacity, 0.05)
        XCTAssertLessThan(midOpacity, 0.99)
        XCTAssertGreaterThan(midScale, 0.96)
        XCTAssertLessThan(midScale, 1.0)
        at(1)
        XCTAssertEqual(opacity(overlay.layer), 1, accuracy: 0.001)
        XCTAssertEqual(scale(card.layer), 1, accuracy: 0.001)
        XCTAssertNil(overlay.layer?.animationKeys())
        XCTAssertEqual(AereMotion.activeCount, 0)
        XCTAssertEqual(root.overlayBlendsFinished, 1)

        // Out: gone for lookups and clicks at once, still drawn while it fades, told once.
        browser.dismissOverlay()
        XCTAssertNil(root.overlay)
        XCTAssertEqual(card.dismissCount, 1)
        XCTAssertNil(driver.findView(identifier: "aere.test.blendCard", in: window), "a dismissed card leaves the lookups at once")
        XCTAssertTrue(overlay.isAccessibilityHidden())
        XCTAssertEqual(root.outgoingOverlays.count, 1)
        XCTAssertNil(overlay.hitTest(NSPoint(x: card.frame.midX, y: card.frame.midY)), "no clicks after dismissal starts")
        XCTAssertEqual(opacity(overlay.layer), 1, accuracy: 0.01, "the fade starts from fully shown")
        at(0.5)
        XCTAssertGreaterThan(opacity(overlay.layer), 0.01)
        XCTAssertLessThan(opacity(overlay.layer), 0.99)
        XCTAssertLessThan(scale(card.layer), 1.0)
        browser.dismissOverlay()
        XCTAssertEqual(card.dismissCount, 1, "a second dismissal tells the card nothing")
        at(1)
        XCTAssertTrue(root.outgoingOverlays.isEmpty)
        XCTAssertNil(overlay.superview)
        XCTAssertEqual(card.dismissCount, 1)
        XCTAssertEqual(AereMotion.activeCount, 0)
        XCTAssertEqual(root.overlayBlendsFinished, 2)
    }

    func replacingAndInterruptingOverlaysLeavesNothingBehind() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        let first = present("aere.test.first", in: browser)
        at(0.5)
        // A second card while the first is still coming in: the first fades out from where it is.
        let firstOverlay = try XCTUnwrap(root.overlay)
        let shown = opacity(firstOverlay.layer)
        let second = present("aere.test.second", in: browser)
        XCTAssertEqual(first.dismissCount, 1)
        XCTAssertEqual(root.outgoingOverlays.count, 1)
        XCTAssertEqual(opacity(firstOverlay.layer), shown, accuracy: 0.05, "the fade out starts from the picture on screen")
        XCTAssertNil(driver.findView(identifier: "aere.test.first", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.test.second", in: window))
        // Dismissed while still coming in, then a third one on top.
        browser.dismissOverlay()
        let third = present("aere.test.third", in: browser)
        XCTAssertEqual(second.dismissCount, 1)
        XCTAssertEqual(root.outgoingOverlays.count, 2)
        AereMotion.finishAll()
        XCTAssertTrue(root.outgoingOverlays.isEmpty, "every ghost is gone")
        XCTAssertEqual(AereMotion.activeCount, 0)
        let overlay = try XCTUnwrap(root.overlay)
        XCTAssertEqual(opacity(overlay.layer), 1)
        XCTAssertEqual(scale(third.layer), 1, accuracy: 0.001)
        XCTAssertEqual(root.subviews.filter { $0 is OverlayView }.count, 1)
        browser.dismissOverlay()
        AereMotion.finishAll()
        XCTAssertEqual(third.dismissCount, 1)
        XCTAssertEqual(root.subviews.filter { $0 is OverlayView }.count, 0)
        XCTAssertEqual(root.overlayBlendsStarted, root.overlayBlendsFinished)
    }

    func closingTheWindowMidBlendLeavesNoGhost() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        _ = present(in: browser)
        at(0.3)
        browser.dismissOverlay()
        XCTAssertEqual(root.outgoingOverlays.count, 1)
        root.removeFromSuperview()
        XCTAssertEqual(AereMotion.activeCount, 0, "runs land when their window goes away")
    }

    func realCardsBlendToo() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        browser.showHistory()
        let overlay = try XCTUnwrap(root.overlay)
        XCTAssertNotNil(driver.findView(identifier: "aere.historyOverlay", in: window), "findable at once")
        XCTAssertEqual(opacity(overlay.layer), 0, accuracy: 0.01)
        at(1)
        browser.dismissOverlay()
        XCTAssertNil(driver.findView(identifier: "aere.historyOverlay", in: window))
        AereMotion.finishAll()
        XCTAssertNil(root.overlay)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func overlayReduceMotionIsAShortFadeOnly() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let card = present(in: browser)
        let overlay = try XCTUnwrap(browser.rootView.overlay)
        let fade = try XCTUnwrap(overlay.layer?.animation(forKey: "aere.motion.opacity"))
        XCTAssertLessThanOrEqual(fade.duration, AereMotion.reducedMaximum + 0.0001)
        XCTAssertNil(card.layer?.animation(forKey: "aere.motion.transform"), "no scaling under Reduce Motion")
        AereMotion.finishAll()
        browser.dismissOverlay()
        XCTAssertNil(card.layer?.animation(forKey: "aere.motion.transform"))
        let out = try XCTUnwrap(overlay.layer?.animation(forKey: "aere.motion.opacity"))
        XCTAssertLessThanOrEqual(out.duration, AereMotion.reducedMaximum + 0.0001)
        AereMotion.finishAll()
    }

    func overlayIsInstantByDefaultUnderTheTestHost() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = nil
        let browser = try browser
        let started = AereMotion.startedCount
        let card = present(in: browser)
        XCTAssertEqual(AereMotion.startedCount, started, "no animation without the hook")
        XCTAssertNil(browser.rootView.overlay?.layer?.animationKeys())
        browser.dismissOverlay()
        XCTAssertNil(driver.findView(identifier: "aere.test.blendCard", in: window))
        XCTAssertTrue(browser.rootView.outgoingOverlays.isEmpty)
        XCTAssertEqual(card.dismissCount, 1)
        XCTAssertEqual(AereMotion.startedCount, started)
    }

    // MARK: Command Bar

    func commandBarFadesInAndOutAndTakesNoClicksWhileLeaving() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let bar = browser.commandBar
        browser.showCommandBar(.newTab)
        XCTAssertTrue(bar.isVisible)
        let card = try XCTUnwrap(bar.panel.contentView)
        XCTAssertEqual(bar.blendsStarted, 1)
        XCTAssertEqual(opacity(card.layer), 0, accuracy: 0.01)
        XCTAssertEqual(scale(card.layer), 0.97, accuracy: 0.01)
        XCTAssertNotNil(commandBarPanel(), "the panel is findable and typeable at once")
        at(0.5)
        XCTAssertGreaterThan(opacity(card.layer), 0.01)
        XCTAssertLessThan(opacity(card.layer), 0.99)
        at(1)
        XCTAssertEqual(opacity(card.layer), 1, accuracy: 0.001)
        XCTAssertEqual(bar.blendsFinished, 1)

        bar.dismiss()
        XCTAssertFalse(bar.isVisible, "a dismissed bar counts as gone at once")
        XCTAssertTrue(bar.panel.ignoresMouseEvents)
        XCTAssertTrue(bar.isDismissing)
        at(0.5)
        XCTAssertLessThan(opacity(card.layer), 0.99)
        XCTAssertGreaterThan(opacity(card.layer), 0.01)
        bar.dismiss()
        XCTAssertEqual(bar.blendsStarted, 2, "dismissing twice starts one fade")
        at(1)
        XCTAssertFalse(bar.panel.isVisible)
        XCTAssertFalse(bar.panel.ignoresMouseEvents)
        XCTAssertEqual(card.layer?.opacity, 1, "ready for the next time")
        XCTAssertEqual(AereMotion.activeCount, 0)

        // Reopened while still fading: the old fade lands, the new one starts clean.
        browser.showCommandBar(.newTab)
        at(0.4)
        bar.dismiss()
        browser.showCommandBar(.newTab)
        XCTAssertTrue(bar.isVisible)
        XCTAssertFalse(bar.isDismissing)
        AereMotion.finishAll()
        XCTAssertEqual(opacity(card.layer), 1)
        XCTAssertTrue(bar.panel.isVisible)
        bar.dismiss()
        AereMotion.finishAll()
        XCTAssertFalse(bar.panel.isVisible)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func commandBarIsInstantByDefaultAndReduceMotionFadesOnly() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.durationOverride = nil
        var browser = try browser
        browser.showCommandBar(.newTab)
        XCTAssertEqual(browser.commandBar.blendsStarted, 0)
        browser.commandBar.dismiss()
        XCTAssertFalse(browser.commandBar.panel.isVisible, "gone at once")

        AereMotion.durationOverride = 0.4
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        browser = try self.browser
        browser.showCommandBar(.newTab)
        let card = try XCTUnwrap(browser.commandBar.panel.contentView)
        XCTAssertLessThanOrEqual(try XCTUnwrap(card.layer?.animation(forKey: "aere.motion.opacity")).duration, AereMotion.reducedMaximum + 0.0001)
        XCTAssertNil(card.layer?.animation(forKey: "aere.motion.transform"))
        AereMotion.finishAll()
        browser.commandBar.dismiss()
        AereMotion.finishAll()
    }

    // MARK: Peek

    func peekGrowsInAndFadesOutOnceWithItsTabClosed() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        // (#517) The counter is process-wide: another class that opened a Peek earlier in the same host counted too.
        let peeksBefore = AereMotion.startedByKind[.peekIn] ?? 0
        let peekOutsBefore = AereMotion.startedByKind[.peekOut] ?? 0
        browser.showPeek(fixtureURL("/peek-target"))
        let session = try XCTUnwrap(browser.peek)
        let overlay = try XCTUnwrap(root.overlay)
        XCTAssertEqual(AereMotion.startedByKind[.peekIn], peeksBefore + 1, "a Fold uses its own, bigger blend")
        XCTAssertNotNil(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertEqual(scale(session.card.layer), 0.94, accuracy: 0.01)
        XCTAssertEqual(opacity(overlay.layer), 0, accuracy: 0.01)
        at(0.5)
        XCTAssertGreaterThan(scale(session.card.layer), 0.94)
        XCTAssertLessThan(scale(session.card.layer), 1)
        at(1)
        browser.dismissOverlay()
        XCTAssertNil(browser.peek, "the session is told at once")
        XCTAssertNil(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertEqual(AereMotion.startedByKind[.peekOut], peekOutsBefore + 1)
        XCTAssertEqual(root.outgoingOverlays.count, 1)
        at(0.5)
        XCTAssertLessThan(opacity(overlay.layer), 0.99)
        at(1)
        XCTAssertTrue(root.outgoingOverlays.isEmpty)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    // MARK: Tab switch

    func tabSwitchCrossfadesFromTheOldPageWithoutReloading() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        let tokenA = try await loadToken(of: a), tokenB = try await loadToken(of: b)
        let requestsA = fixtureServer.requestCount(matchingPath: "/page-a"), requestsB = fixtureServer.requestCount(matchingPath: "/page-b")
        let webA = try webView(of: a), webB = try webView(of: b)

        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        XCTAssertTrue(container.tabBlendIsFading, "a painted page starts fading in at once")
        XCTAssertTrue(container.blendGhostWebView === webA, "the old page stays up under the new one")
        XCTAssertNotNil(webA.window, "the old page is still in the window")
        XCTAssertNotNil(webB.window, "the new page is already in the window (never delayed)")
        XCTAssertEqual(browser.selectedTab?.id, b.id)
        XCTAssertEqual(opacity(container.incomingPageLayer), 0, accuracy: 0.01, "the new page starts invisible over the old one")
        XCTAssertEqual(webA.frame.size, webB.frame.size)
        XCTAssertTrue(driver.locateWebView(in: window) === webB, "lookups see the new page, not the ghost")
        let start = try await composedWhiteShare(window, "blend-tab-0", browser)
        at(0.5)
        let mid = opacity(container.incomingPageLayer)
        XCTAssertGreaterThan(mid, 0.05)
        XCTAssertLessThan(mid, 0.99)
        let middle = try await composedWhiteShare(window, "blend-tab-50", browser)
        at(0.99)
        let end = try await composedWhiteShare(window, "blend-tab-99", browser)
        for (label, share) in [("0", start), ("50", middle), ("99", end)] {
            XCTAssertLessThan(share, 0.1, "no blank or white frame at \(label)% (\(share))")
        }
        at(1)
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertNil(webA.shownWindow, "the old page's ghost is gone")
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertEqual(webB.frame, webB.superview?.bounds)
        XCTAssertEqual(container.tabBlendsStarted, container.tabBlendsFinished)
        let tokenA2 = try await loadToken(of: a), tokenB2 = try await loadToken(of: b)
        XCTAssertEqual(tokenA2, tokenA)
        XCTAssertEqual(tokenB2, tokenB)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requestsA)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-b"), requestsB)
        _ = c
    }

    /// Share of the page card's pixels that are white-ish paper (a blank page frame).
    private func composedWhiteShare(_ window: NSWindow, _ name: String, _ browser: BrowserWindowController) async throws -> Double {
        await saveComposedSnapshot(window: window, name)
        let data = try Data(contentsOf: Self.snapshotDirectory.appendingPathComponent("\(name).png"))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
        let container = browser.rootView.container
        let card = container.convert(container.cardRect.insetBy(dx: 30, dy: 30), to: nil)
        let scale = CGFloat(bitmap.pixelsWide) / (window.contentView?.bounds.width ?? 1)
        let height = window.contentView?.bounds.height ?? 1
        var white = 0, total = 0
        for y in stride(from: card.minY, to: card.maxY, by: 8) {
            for x in stride(from: card.minX, to: card.maxX, by: 8) {
                guard let c = driver.srgbColor(in: bitmap, x: Int(x * scale), y: Int((height - y) * scale)) else { continue }
                total += 1
                if c.redComponent > 0.93, c.greenComponent > 0.93, c.blueComponent > 0.93 { white += 1 }
            }
        }
        return total == 0 ? 1 : Double(white) / Double(total)
    }

    /// (2026-12-24) A tab that went to sleep left a picture of its page: it shows at once when the tab wakes, takes the clicks,
    /// and goes when the page has painted. Without one the card is plain until then.
    func aWakingTabShowsItsPageAsItWasUntilItIsBack() async throws {
        SleepPictures.shared.dropAll()
        defer { SleepPictures.shared.dropAll() }
        let visits = OSAllocatedUnfairLock(initialState: 0), hasMoved = OSAllocatedUnfairLock(initialState: false)
        fixtureServer.registerRoute("/wake/slow") { _ in
            if hasMoved.withLock({ $0 }) { return .init(statusCode: 302, statusText: "Found", headers: ["Location": "/page-a", "Cache-Control": "no-store"], body: Data()) }
            let visit = visits.withLock { count in count += 1; return count }
            return .init(headers: ["Cache-Control": "no-store"],
                         body: Data("<!doctype html><title>Slow</title><body style='margin:0;background:#20a020'><p>Slow".utf8),
                         delay: visit == 1 ? 0 : visit == 2 ? 1.2 : 3)
        }
        let browser = try browser
        let container = browser.rootView.container, pane = container.primaryPane
        let opened = try await openTabAndWait(fixtureURL("/wake/slow"))
        let sleeper = try XCTUnwrap(opened as? WebKitTab)
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        AereMotion.finishAll()
        let maySleep = await withCheckedContinuation { answer in sleeper.checkCanSleep { answer.resume(returning: $0) } }
        XCTAssertTrue(maySleep)
        _ = await waitUntil(timeout: 3) { SleepPictures.shared.count == 1 }
        XCTAssertEqual(SleepPictures.shared.count, 1, "its picture was taken")
        XCTAssertLessThan(SleepPictures.shared.bytes, 600_000)
        sleeper.hibernate()

        browser.selectTab(id: sleeper.id)
        let cover = try XCTUnwrap(pane.wakeCover)
        XCTAssertTrue(cover.hasPicture)
        XCTAssertTrue(container.tabBlendIsFading, "the page as it was fades in at once: nothing to wait for")
        AereMotion.finishAll()
        XCTAssertTrue(pane.wakeCover === cover, "it stays while the page loads")
        let middle = pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: pane.superview)
        XCTAssertTrue(pane.hitTest(middle) === pane, "a click on the picture isn't for the page")
        let painted = await waitUntil(timeout: 8) { pane.wakeCover == nil }
        XCTAssertTrue(painted, "it goes when the page is there")
        AereMotion.finishAll()
        XCTAssertNil(cover.view.superview)
        XCTAssertEqual(sleeper.state.title, "Slow")
        XCTAssertEqual(SleepPictures.shared.count, 0, "and isn't kept")
        XCTAssertFalse(pane.hitTest(middle) === pane)

        // Left again before anything arrived: the picture goes along (the page under it is blank), and comes back with it.
        // Force Dark's look on the page (in a light Aere) is no reason not to show it.
        browser.selectTab(id: other.id)
        AereMotion.finishAll()
        try webView(of: sleeper).appearance = NSAppearance(named: .darkAqua)
        _ = await withCheckedContinuation { answer in sleeper.checkCanSleep { answer.resume(returning: $0) } }
        _ = await waitUntil(timeout: 3) { SleepPictures.shared.count == 1 }
        sleeper.hibernate()
        browser.selectTab(id: sleeper.id)
        AereMotion.finishAll()
        let left = try XCTUnwrap(pane.wakeCover)
        XCTAssertTrue(left.hasPicture)
        browser.selectTab(id: other.id)
        XCTAssertNil(pane.wakeCover)
        XCTAssertNotNil(left.view.superview, "it fades with its page")
        XCTAssertTrue(left.view.superview === container.blendGhostWebView?.superview)
        AereMotion.finishAll()
        XCTAssertNil(left.view.superview)
        browser.selectTab(id: sleeper.id)
        AereMotion.finishAll()
        XCTAssertEqual(pane.wakeCover?.hasPicture, true)
        // Stopped: no page is coming, so nothing stands for one.
        _ = await waitUntil(timeout: 2) { sleeper.state.isLoading }
        let paints = WakeCover.endedByPaint
        sleeper.stopLoading()
        let stopped = await waitUntil(timeout: 2.8) { pane.wakeCover == nil }
        XCTAssertEqual(WakeCover.endedByPaint, paints, "the stop took it, not a page that came after all")
        XCTAssertTrue(stopped, "a picture isn't left over a page that was stopped")
        try webView(of: sleeper).appearance = nil
        sleeper.reload()
        let stoppedPage = try XCTUnwrap(webView(of: sleeper) as? AereWebView)
        let reloaded = await waitUntil(timeout: 8) { stoppedPage.hasCommittedPage && !sleeper.state.isLoading }
        XCTAssertTrue(reloaded)

        // Looked at for a moment, it loads out of sight and sleeps again: nobody saw a newer page, so the picture still stands.
        browser.selectTab(id: other.id)
        AereMotion.finishAll()
        _ = await withCheckedContinuation { answer in sleeper.checkCanSleep { answer.resume(returning: $0) } }
        _ = await waitUntil(timeout: 3) { SleepPictures.shared.count == 1 }
        sleeper.hibernate()
        browser.selectTab(id: sleeper.id)
        AereMotion.finishAll()
        let unseen = try XCTUnwrap(webView(of: sleeper) as? AereWebView)
        browser.selectTab(id: other.id)
        AereMotion.finishAll()
        let loadedUnseen = await waitUntil(timeout: 8) { unseen.hasCommittedPage && !sleeper.state.isLoading }
        XCTAssertTrue(loadedUnseen)
        let sleepsAgain = await withCheckedContinuation { answer in sleeper.checkCanSleep { answer.resume(returning: $0) } }
        XCTAssertTrue(sleepsAgain)
        XCTAssertEqual(SleepPictures.shared.count, 1)
        sleeper.hibernate()
        browser.selectTab(id: sleeper.id)
        XCTAssertEqual(pane.wakeCover?.hasPicture, true)
        _ = await waitUntil(timeout: 8) { pane.wakeCover == nil }
        AereMotion.finishAll()
        XCTAssertEqual(SleepPictures.shared.count, 0, "seen now")

        // Left while it woke, and it turned out to be at another address: the old one's picture goes at once.
        browser.selectTab(id: other.id)
        AereMotion.finishAll()
        _ = await withCheckedContinuation { answer in sleeper.checkCanSleep { answer.resume(returning: $0) } }
        _ = await waitUntil(timeout: 3) { SleepPictures.shared.count == 1 }
        XCTAssertEqual(SleepPictures.shared.count, 1)
        sleeper.hibernate()
        hasMoved.withLock { $0 = true }
        browser.selectTab(id: sleeper.id)
        browser.selectTab(id: other.id)
        AereMotion.finishAll()
        let moved = try XCTUnwrap(webView(of: sleeper) as? AereWebView)
        let hasArrived = await waitUntil(timeout: 8) { moved.url?.path == "/page-a" && moved.hasCommittedPage && !sleeper.state.isLoading }
        XCTAssertTrue(hasArrived)
        XCTAssertEqual(SleepPictures.shared.count, 0)
        hasMoved.withLock { $0 = false }
        browser.selectTab(id: sleeper.id)
        // It loaded out of sight: left before it has painted, it would have no picture to give.
        let hasPainted = await waitUntil(timeout: 3) { container.tabBlendIsFading }
        XCTAssertTrue(hasPainted)
        AereMotion.finishAll()

        // A site is forgotten: so are the pictures.
        browser.selectTab(id: other.id)
        AereMotion.finishAll()
        _ = await withCheckedContinuation { answer in sleeper.checkCanSleep { answer.resume(returning: $0) } }
        _ = await waitUntil(timeout: 3) { SleepPictures.shared.count == 1 }
        XCTAssertEqual(SleepPictures.shared.count, 1)
        _ = await browser.workspace.deleteHistory(profileID: UUID(), host: "example.com")
        XCTAssertEqual(SleepPictures.shared.count, 0)

        // Memory runs short, or the tab closes: no picture stays.
        _ = await withCheckedContinuation { answer in sleeper.checkCanSleep { answer.resume(returning: $0) } }
        _ = await waitUntil(timeout: 3) { SleepPictures.shared.count == 1 }
        (AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)?.simulate(.warning)
        XCTAssertEqual(SleepPictures.shared.count, 0)
        (AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)?.simulate(.normal)

        // Slept without one (memory pressure, a relaunch): plain, and clicks go where they went.
        sleeper.hibernate()
        browser.selectTab(id: sleeper.id)
        XCTAssertEqual(pane.wakeCover?.hasPicture, false)
        let back = await waitUntil(timeout: 8) { pane.wakeCover == nil }
        XCTAssertTrue(back)
        AereMotion.finishAll()
    }

    /// (Perf 2026-12) A tab opened just now takes the card without a fade, once its page has painted or after the short
    /// grace, so no empty card flashes between the two pages; going back to a tab already seen still crossfades, and so
    /// does a tab that was put to sleep or loaded in the background, once it has painted.
    func aBrandNewTabLandsWithoutAFadeButSwitchingBackBlends() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        let started = container.tabBlendsStarted, fresh = container.freshTabsShownWithoutFade
        let before = try webView(of: a)
        let b = browser.openTab(url: fixtureURL("/page-b"))
        XCTAssertEqual(browser.selectedTab?.id, b.id)
        XCTAssertTrue(container.blendGhostWebView === before, "the old page covers the empty card")
        XCTAssertTrue(container.primaryPaneIsPassive, "a click on the old page must not reach the one under it")
        // The clock is held: a fade would stay up, so only a landing without one gets here.
        let landed = await waitUntil(timeout: 3) { !container.hasTabBlend }
        XCTAssertTrue(landed, "a brand-new tab doesn't fade in")
        XCTAssertNil(container.blendGhostWebView)
        XCTAssertFalse(container.primaryPaneIsPassive)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1, accuracy: 0.01, "the new tab is fully shown")
        XCTAssertEqual(container.tabBlendsStarted, started + 1)
        XCTAssertEqual(container.freshTabsShownWithoutFade, fresh + 1)
        let loaded = await waitForLoad(of: b)
        XCTAssertTrue(loaded)
        AereMotion.finishAll()
        browser.selectTab(id: a.id)
        XCTAssertTrue(container.tabBlendIsFading, "going back to a tab already seen still crossfades")
        XCTAssertEqual(container.tabBlendsStarted, started + 2)
        AereMotion.finishAll()
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend, "the new tab, once seen, crossfades like any other")
        AereMotion.finishAll()
        // Never shown here, but its page went to sleep (as after a relaunch): selecting it wakes it, so it isn't new.
        let sleeper = try XCTUnwrap(browser.openTab(url: fixtureURL("/page-a"), inBackground: true) as? WebKitTab)
        let sleeperLoaded = await waitForLoad(of: sleeper)
        XCTAssertTrue(sleeperLoaded)
        sleeper.hibernate()
        browser.selectTab(id: sleeper.id)
        XCTAssertTrue(container.hasTabBlend, "a waking tab keeps the old page up while it paints")
        let fading = await waitUntil(timeout: 3) { container.tabBlendIsFading }
        XCTAssertTrue(fading, "and fades in once it has")
        AereMotion.finishAll()
        // Loaded in the background and never in a window: WebKit has nothing to show of it yet, so the old page covers the
        // card. Going on to another such tab before it has painted still leaves from the page that is on screen.
        let onScreen = try webView(of: sleeper)
        let c = browser.openTab(url: fixtureURL("/page-b"), inBackground: true)
        let d = browser.openTab(url: fixtureURL("/page-b"), inBackground: true)
        let cLoaded = await waitForLoad(of: c), dLoaded = await waitForLoad(of: d)
        XCTAssertTrue(cLoaded && dLoaded)
        // Back to `c` at the end: it was in the window for a moment, but it never painted there.
        for tab in [c, d, c] {
            browser.selectTab(id: tab.id)
            XCTAssertTrue(container.hasTabBlend, "a page loaded in the background is not shown blank")
            XCTAssertFalse(container.tabBlendIsFading, "nothing fades in before it has painted")
            XCTAssertTrue(container.blendGhostWebView === onScreen, "the page on screen covers the card")
            XCTAssertEqual(opacity(container.incomingPageLayer), 0, accuracy: 0.01)
            XCTAssertTrue(container.primaryPaneIsPassive, "a click on the old page must not reach the one under it")
        }
        let begin = Date()
        let shown = await waitUntil(timeout: 3) { container.tabBlendIsFading }
        XCTAssertTrue(shown)
        XCTAssertLessThan(Date().timeIntervalSince(begin), 1.0, "the cover never stays long")
        XCTAssertFalse(container.primaryPaneIsPassive)
        AereMotion.finishAll()
        // A page that arrived while its tab was out of the window is a first view again, though the tab was seen before.
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        c.load(fixtureURL("/page-a"))
        let away = await waitUntil(timeout: 10) { c.state.url?.path == "/page-a" && !c.state.isLoading }
        XCTAssertTrue(away)
        browser.selectTab(id: c.id)
        XCTAssertTrue(container.hasTabBlend)
        XCTAssertFalse(container.tabBlendIsFading, "the new page hasn't painted yet")
        let again = await waitUntil(timeout: 3) { container.tabBlendIsFading }
        XCTAssertTrue(again)
        AereMotion.finishAll()
        // The paint starts the fade, not only the time limit (a busy machine may miss it once).
        let inTime = container.firstViewsPaintedInTime
        for _ in 0..<5 where container.firstViewsPaintedInTime == inTime {
            let next = browser.openTab(url: fixtureURL("/page-b"), inBackground: true)
            _ = await waitForLoad(of: next)
            browser.selectTab(id: next.id)
            _ = await waitUntil(timeout: 3) { container.tabBlendIsFading }
            AereMotion.finishAll()
        }
        XCTAssertGreaterThan(container.firstViewsPaintedInTime, inTime, "WebKit says when a page is on screen")
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertEqual(container.tabBlendsStarted, container.tabBlendsFinished)
    }

    func rapidSwitchingNeverPilesUpGhosts() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        let order = [a, b, c, a, c, b, a, b, c, a]
        for (index, tab) in order.enumerated() {
            browser.selectTab(id: tab.id)
            if index % 3 == 0 { at(0.4) }
            XCTAssertLessThanOrEqual(AereMotion.activeCount, 1, "one blend at a time (\(index))")
            let ghosts = ghostCount(browser)
            XCTAssertLessThanOrEqual(ghosts, 1, "one ghost at a time (\(index))")
            XCTAssertEqual(browser.selectedTab?.id, tab.id)
            XCTAssertTrue(try webView(of: tab).window != nil)
        }
        AereMotion.finishAll()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(ghostCount(browser), 0)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        XCTAssertEqual(AereMotion.activeCount, 0)
        XCTAssertEqual(container.tabBlendsStarted, container.tabBlendsFinished)
        // Only the selected tab's page is shown, and one more at most is kept ready.
        XCTAssertLessThanOrEqual(try [a, b, c].filter { try webView(of: $0).window != nil }.count, 2)
        for tab in [a, b, c] where tab.id != browser.selectedTab?.id {
            XCTAssertNil(try webView(of: tab).shownWindow, "a background page is out of sight again")
        }
    }

    /// (Speed round 2) The page left last stays in the window, hidden, until something else needs the place.
    func theLastPageStaysReadyUntilItIsInTheWay() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        let webA = try webView(of: a), webB = try webView(of: b), webC = try webView(of: c)
        func go(to tab: BrowserTabHandle) async {
            browser.selectTab(id: tab.id)
            let landed = await waitUntil(timeout: 3) { AereMotion.finishAll(); return !container.hasTabBlend }
            XCTAssertTrue(landed)
        }
        func sees(_ state: String, _ tab: BrowserTabHandle) async -> Bool {
            await waitUntilAsync(timeout: 3) { (try? await self.js("document.visibilityState", in: tab) as? String) == state }
        }
        await go(to: a)
        XCTAssertTrue(window.makeFirstResponder(webA))
        await go(to: b)
        XCTAssertTrue(container.keptPage === webA)
        XCTAssertTrue(webA.window === window && webA.isHiddenOrHasHiddenAncestor)
        XCTAssertNil(webA.shownWindow)
        XCTAssertFalse((window.firstResponder as? NSView)?.isDescendant(of: webA) == true, "the keyboard doesn't stay with it")
        var hidden = await sees("hidden", a)
        XCTAssertTrue(hidden, "to the page it is a background tab")
        // Back to it, then on to a third: one page at a time.
        await go(to: a)
        var visible = await sees("visible", a)
        XCTAssertTrue(visible)
        XCTAssertTrue(webA.shownWindow === window)
        XCTAssertTrue(container.keptPage === webB)
        await go(to: c)
        XCTAssertTrue(container.keptPage === webA)
        XCTAssertNil(webB.window)
        // A new document has no picture yet.
        webA.load(URLRequest(url: fixtureURL("/page-b")))
        let left = await waitUntil(timeout: 5) { webA.window == nil }
        XCTAssertTrue(left, "a page that loads leaves the window")
        XCTAssertNil(container.keptPage)
        let loaded = await waitForLoad(of: a)
        XCTAssertTrue(loaded)
        await go(to: a)
        visible = await sees("visible", a)
        XCTAssertTrue(visible)
        // A new size: the picture would be the wrong one.
        XCTAssertTrue(container.keptPage === webC)
        window.setContentSize(NSSize(width: 1180, height: 790))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNil(webC.window)
        await go(to: c)
        visible = await sees("visible", c)
        XCTAssertTrue(visible, "seen again after it was let go")
        // Memory pressure, a Sketchbook.
        XCTAssertNotNil(container.keptPage)
        let pressure = try XCTUnwrap(AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)
        pressure.simulate(.warning)
        XCTAssertNil(container.keptPage)
        await go(to: b)
        XCTAssertNil(container.keptPage, "none is kept while memory is short")
        pressure.simulate(.normal)
        let awake = await waitForLoad(of: b)  // the pressure may have put it to sleep
        XCTAssertTrue(awake)
        await go(to: c)
        XCTAssertTrue(container.keptPage === (try? webView(of: b)))
        XCTAssertNotNil(browser.newEasel())
        XCTAssertNil(container.keptPage)
        // (Smooth transitions) The page fades over the Sketchbook first, on the held clock.
        AereMotion.finishAll()
        hidden = await sees("hidden", c)
        XCTAssertTrue(hidden)
    }

    /// (Speed round 2) The kept page's tab closes, goes to another window or gets a new web view, and the minute passes.
    func aKeptPageIsLetGoWhenItsTabMovesOn() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let life = WebViewHostContainerView.keptPageLife
        defer { WebViewHostContainerView.keptPageLife = life }
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        func go(to tab: BrowserTabHandle, in browser: BrowserWindowController) async {
            browser.selectTab(id: tab.id)
            let landed = await waitUntil(timeout: 3) { AereMotion.finishAll(); return !browser.rootView.container.hasTabBlend }
            XCTAssertTrue(landed)
        }
        // The time is up.
        await go(to: a, in: browser)
        WebViewHostContainerView.keptPageLife = 0.2
        await go(to: b, in: browser)
        let webA = try webView(of: a)
        XCTAssertTrue(container.keptPage === webA)
        let dropped = await waitUntil(timeout: 3) { webA.window == nil }
        XCTAssertTrue(dropped)
        XCTAssertNil(container.keptPage)
        WebViewHostContainerView.keptPageLife = life
        // Two windows (#2343): one that shows the tab without its page gets it, not the one that keeps it ready.
        await go(to: a, in: browser)
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        await go(to: a, in: second)
        XCTAssertTrue(webA.shownWindow === second.window)
        await go(to: b, in: second)
        let back = await waitUntil(timeout: 3) { webA.superview === container.primaryPane }
        XCTAssertTrue(back, "the first window has its page again")
        XCTAssertTrue(webA.shownWindow === browser.window)
        XCTAssertNil(second.rootView.container.keptPage)
        second.window?.close()
        // A new web view (the tab goes to an extension's page): in no window, like any background tab's.
        await go(to: c, in: browser)
        XCTAssertTrue(container.keptPage === webA)
        let tabA = try XCTUnwrap(a as? WebKitTab)
        tabA.load(try XCTUnwrap(URL(string: "webkit-extension://aere-no-such-extension/page.html")))
        XCTAssertFalse(tabA.webView === webA)
        XCTAssertNil(tabA.webView?.superview)
        XCTAssertNil(container.keptPage)
        // Its tab closes: nothing holds the page.
        await go(to: b, in: browser)
        weak var weakWeb: WKWebView?
        autoreleasepool { weakWeb = (c as? WebKitTab)?.webView }
        XCTAssertTrue(container.keptPage === weakWeb)
        browser.closeTab(id: c.id)
        XCTAssertNil(container.keptPage)
        let released = await waitUntil(timeout: 5) { weakWeb == nil }
        XCTAssertTrue(released, "the closed tab's page is not kept alive")
    }

    private func ghostCount(_ browser: BrowserWindowController) -> Int {
        browser.rootView.container.hasTabBlend ? 1 : 0
    }

    func aWakingTabKeepsTheOldPageUpUntilItPaintsButNotLong() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, _) = try await twoPages()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        let sleeper = try XCTUnwrap(b as? WebKitTab)
        sleeper.hibernate()
        XCTAssertNil(sleeper.webView)
        let begin = Date()
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        XCTAssertNotNil(container.blendGhostWebView, "the old page covers the card while the new one wakes")
        XCTAssertEqual(opacity(container.incomingPageLayer), 0, accuracy: 0.01)
        let fading = await waitUntil(timeout: 3) { container.tabBlendIsFading }
        XCTAssertTrue(fading)
        XCTAssertLessThan(Date().timeIntervalSince(begin), 1.0, "the cover never stays long")
        AereMotion.finishAll()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(browser.selectedTab?.id, b.id)
    }

    func tabSwitchBlendLandsWhenSomethingElseNeedsThePage() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, c) = try await twoPages()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        // Sidebar collapse mid-blend.
        browser.selectTab(id: b.id)
        XCTAssertTrue(container.hasTabBlend)
        browser.toggleSidebar()
        XCTAssertFalse(container.hasTabBlend, "a sidebar change lands the blend first")
        browser.toggleSidebar()
        AereMotion.finishAll()
        // Closing the incoming tab, then the outgoing one, mid-blend.
        browser.selectTab(id: c.id)
        XCTAssertTrue(container.hasTabBlend)
        browser.closeTab(id: c.id)
        AereMotion.finishAll()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
        browser.selectTab(id: a.id)
        browser.closeTab(id: a.id)
        AereMotion.finishAll()
        XCTAssertFalse(container.hasTabBlend)
        XCTAssertEqual(AereMotion.activeCount, 0)
        // Start page and Easel switches need no blend.
        let started = container.tabBlendsStarted
        browser.selectTab(id: b.id)
        AereMotion.finishAll()
        XCTAssertGreaterThanOrEqual(container.tabBlendsStarted, started)
    }

    func tabSwitchReduceMotionAndInstantDefault() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let container = browser.rootView.container
        let (a, b, _) = try await twoPages()
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        browser.selectTab(id: b.id)
        let animation = try XCTUnwrap(container.incomingPageLayer?.animation(forKey: "aere.motion.opacity"))
        XCTAssertLessThanOrEqual(animation.duration, AereMotion.reducedMaximum + 0.0001)
        AereMotion.finishAll()

        AereMotion.durationOverride = nil
        let started = AereMotion.startedCount
        browser.selectTab(id: a.id)
        XCTAssertFalse(container.hasTabBlend, "instant under the test host without the hook")
        XCTAssertEqual(AereMotion.startedCount, started)
        XCTAssertEqual(opacity(container.incomingPageLayer), 1)
    }

    // MARK: Sidebar rows

    func sidebarRowsSlideAndFadeToTheirNewPlaces() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let sidebar = browser.rootView.sidebar
        let (a, b, c) = try await twoPages()
        AereMotion.finishAll()
        sidebar.layoutSubtreeIfNeeded()
        let rowC = try XCTUnwrap(sidebar.todayRows.first { ($0 as? TabRowView)?.tab === c })
        let rowA = try XCTUnwrap(sidebar.todayRows.first { ($0 as? TabRowView)?.tab === a })
        let yA = rowA.frame.minY
        _ = b
        // A new tab: it comes in at the top, fades in, the others slide down.
        let before = sidebar.rowBlendsStarted
        let d = browser.openTab(url: fixtureURL("/page-a?title=D"))
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(sidebar.rowBlendsStarted, before)
        let rowD = try XCTUnwrap(sidebar.todayRows.first { ($0 as? TabRowView)?.tab === d })
        XCTAssertEqual(opacity(rowD.layer), 0, accuracy: 0.01, "a new row fades in")
        XCTAssertGreaterThan(rowA.frame.minY, yA, "the model frame is already where the row ends up")
        let slide = try XCTUnwrap(rowA.layer?.animation(forKey: "aere.motion.transform") as? CABasicAnimation)
        let from = try XCTUnwrap((slide.fromValue as? NSValue)?.caTransform3DValue)
        XCTAssertLessThan(abs(from.m42), 60)
        XCTAssertGreaterThan(abs(from.m42), 5, "the row starts a row height from its new place")
        _ = rowC
        at(0.5)
        XCTAssertGreaterThan(opacity(rowD.layer), 0.01)
        XCTAssertLessThan(opacity(rowD.layer), 0.99)
        at(1)
        XCTAssertEqual(opacity(rowD.layer), 1, accuracy: 0.001)
        XCTAssertNil(rowA.layer?.animationKeys())
        XCTAssertEqual(AereMotion.activeCount, 0)
        // A close: the rows below slide up; a rapid second change lands the first.
        browser.closeTab(id: d.id)
        let second = browser.openTab(url: fixtureURL("/page-a?title=E"), inBackground: true)
        browser.closeTab(id: second.id)
        AereMotion.finishAll()
        for row in sidebar.todayRows { XCTAssertNil(row.layer?.animationKeys(), "no animation left on a row") }
        XCTAssertEqual(sidebar.rowBlendsStarted, sidebar.rowBlendsFinished)
    }

    // MARK: Find bar

    func findBarFadesInAndOutAndReopensCleanly() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        browser.showFind()
        let bar = try XCTUnwrap(root.findBar)
        XCTAssertEqual(root.findBarBlendsStarted, 1)
        XCTAssertEqual(opacity(bar.layer), 0, accuracy: 0.01)
        at(0.5)
        XCTAssertGreaterThan(opacity(bar.layer), 0.01)
        at(1)
        XCTAssertEqual(opacity(bar.layer), 1, accuracy: 0.001)
        browser.closeFind()
        XCTAssertNil(root.findBar)
        XCTAssertFalse(browser.isFindBarVisible)
        XCTAssertTrue(root.isFindBarFadingOut)
        XCTAssertNil(driver.findView(identifier: "aere.findInput", in: window), "gone for lookups at once")
        at(0.5)
        XCTAssertLessThan(opacity(bar.layer), 0.99)
        // ⌘F again while it is leaving: it lands, then comes back in.
        browser.showFind()
        XCTAssertFalse(root.isFindBarFadingOut)
        XCTAssertTrue(root.findBar === bar)
        XCTAssertNotNil(driver.findView(identifier: "aere.findInput", in: window))
        AereMotion.finishAll()
        XCTAssertEqual(opacity(bar.layer), 1)
        browser.closeFind()
        AereMotion.finishAll()
        XCTAssertNil(bar.superview)
        XCTAssertFalse(root.isFindBarFadingOut)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    // MARK: Cost

    /// The tab switch with and without the blend: the switch itself (selectTab, layout, display) must not get slower.
    func tabSwitchCostWithTheBlend() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        AereMotion.holdsClock = false
        var tabs: [BrowserTabHandle] = []
        for i in 0..<12 {
            tabs.append(browser.openTab(url: fixtureURL("/page-a?title=Blend\(i)"), inBackground: i > 0))
        }
        let loaded = await waitUntil(timeout: 30) { tabs.allSatisfy { !$0.state.isLoading && $0.state.title.hasPrefix("Blend") } }
        XCTAssertTrue(loaded)
        try await Task.sleep(for: .milliseconds(300))
        func run(_ override: TimeInterval?) async throws -> [Double] {
            AereMotion.durationOverride = override
            var samples: [Double] = []
            for step in 0..<30 {
                let tab = tabs[(step * 5 + 1) % tabs.count]
                let start = DispatchTime.now().uptimeNanoseconds
                browser.selectTab(id: tab.id)
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                try await Task.sleep(for: .milliseconds(60))
            }
            AereMotion.finishAll()
            try await Task.sleep(for: .milliseconds(200))
            return samples
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let instant = try await run(0)
        let blended = try await run(0.16)
        let rapid = try await run(0.16)
        print(String(format: "M17-METRIC state-blends tab-switch: instantMedianMs=%.2f blendedMedianMs=%.2f blendedMaxMs=%.2f rapidMedianMs=%.2f",
                     median(instant), median(blended), blended.max() ?? 0, median(rapid)))
        XCTAssertLessThan(median(blended), max(250, median(instant) * 3), "the blend does not make a switch slow")
        XCTAssertFalse(browser.rootView.container.hasTabBlend)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func aRealClockRunLandsByItself() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereMotion.holdsClock = false
        AereMotion.durationOverride = 0.15
        let browser = try browser
        _ = present(in: browser)
        XCTAssertEqual(AereMotion.activeCount, 1)
        let landed = await waitUntil(timeout: 3) { AereMotion.activeCount == 0 }
        XCTAssertTrue(landed, "a run ends without anyone advancing it")
        let overlay = try XCTUnwrap(browser.rootView.overlay)
        XCTAssertEqual(overlay.layer?.opacity, 1)
        browser.dismissOverlay()
        let gone = await waitUntil(timeout: 3) { browser.rootView.outgoingOverlays.isEmpty }
        XCTAssertTrue(gone)
        XCTAssertNil(driver.findView(identifier: "aere.test.blendCard", in: window))
        XCTAssertEqual(AereMotion.activeCount, 0)
    }
}
