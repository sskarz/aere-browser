@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import XCTest

/// (Faster motion, #510-#519) Every UI transition reads its length and curve from `AereMotion.Timing` /
/// `AereMotion.Curve`; none is longer than the cap, Reduce Motion fades stay at 0.1 s or less, and nothing waits for a
/// transition before it acts on a key or a click.
@MainActor
extension MotionE2ETests {
    // MARK: Tokens

    func everyTransitionLengthIsPositiveAndWithinTheCap() {
        for (name, seconds) in AereMotion.Timing.all {
            XCTAssertGreaterThan(seconds, 0, name)
            XCTAssertLessThanOrEqual(seconds, AereMotion.Timing.cap, "\(name) is longer than the cap")
        }
        XCTAssertLessThanOrEqual(AereMotion.reducedMaximum, 0.1 + 1e-9)
        XCTAssertLessThanOrEqual(AereMotion.Timing.tabPaintGrace, 0.1, "An unpainted page is never waited for long")
        for kind in AereMotion.Kind.allCases {
            XCTAssertLessThanOrEqual(kind.duration, AereMotion.Timing.cap, "\(kind)")
        }
    }

    func everySiteReadsItsToken() {
        let t = AereMotion.Timing.self
        XCTAssertEqual(BrowserRootView.sidebarAnimationSeconds, t.sidebarCollapse)
        XCTAssertEqual(SpaceSlideController.slideSeconds, t.spaceSlide)
        XCTAssertEqual(SpaceSlideController.commitSwitchSeconds, t.cap, accuracy: 1e-9)
        XCTAssertEqual(SpaceSlideController.settleBase, t.spaceSettleBase)
        XCTAssertEqual(SpaceSlideController.settleRange, t.spaceSettleRange)
        XCTAssertEqual(WebViewHostContainerView.blendPaintGrace, t.tabPaintGrace)
        XCTAssertEqual(AereSettingsTabsView.defaultTransitionDuration, t.settingsTab)
        XCTAssertEqual(SpaceColorTransition.duration, t.spaceColorFade)
        XCTAssertEqual(CopiedToastView.fadeDuration, t.toastFade)
        let expected: [AereMotion.Kind: TimeInterval] = [
            .tabSwitch: t.tabSwitch, .overlayIn: t.overlayIn, .overlayOut: t.overlayOut, .commandBarIn: t.commandBarIn,
            .commandBarOut: t.commandBarOut, .peekIn: t.peekIn, .peekOut: t.peekOut, .sidebarRows: t.sidebarRows,
            .findBarIn: t.findBarIn, .findBarOut: t.findBarOut, .captureIn: t.captureIn, .captureOut: t.captureOut,
            .captureSnap: t.captureSnap,
            .splitStapleIn: t.splitStapleIn, .splitStapleOut: t.splitStapleOut, .splitCursor: t.splitCursor,
            .historySwipeArm: t.historySwipeArm, .historySwipeCommitFade: t.historySwipeCommitFade,
            .historySwipeBadgeOut: t.historySwipeBadgeOut, .historySwipeCancel: t.historySwipeCancel,
        ]
        for kind in AereMotion.Kind.allCases { XCTAssertEqual(kind.duration, expected[kind], "\(kind)") }
        // (Ink Nudge) The back / forward swipe's lengths and curves, as the owner picked them.
        XCTAssertEqual(t.historySwipeArm, 0.08, accuracy: 1e-9)
        XCTAssertEqual(t.historySwipeCommitFade, 0.09, accuracy: 1e-9)
        XCTAssertEqual(t.historySwipeBadgeOut, 0.10, accuracy: 1e-9)
        XCTAssertEqual(t.historySwipeCancel, 0.12, accuracy: 1e-9)
        XCTAssertEqual(t.historySwipeCommitWait, 0.25, accuracy: 1e-9)
        XCTAssertEqual(HistorySwipeController.commitWait, t.historySwipeCommitWait)
        XCTAssertEqual(AereMotion.Kind.historySwipeCancel.curve.x1, AereMotion.Curve.softStart.x1)
        XCTAssertEqual(AereMotion.Kind.historySwipeCancel.curve.y2, AereMotion.Curve.softStart.y2)
        // A swipe's settle runs 0.12 ... 0.25 s.
        XCTAssertEqual(t.spaceSettleBase, 0.12, accuracy: 1e-9)
        XCTAssertEqual(t.spaceSettleBase + t.spaceSettleRange, 0.25, accuracy: 1e-9)
    }

    func curvesStartFastAndNeverGoBackwards() {
        for curve in [AereMotion.Curve.fastStart, .exit, .softStart, .linear] {
            XCTAssertEqual(curve.value(at: 0), 0)
            XCTAssertEqual(curve.value(at: 1), 1)
            var last = 0.0
            for i in 1...100 {
                let v = curve.value(at: Double(i) / 100)
                XCTAssertGreaterThanOrEqual(v, last - 1e-9, "monotone")
                last = v
            }
        }
        // Fast start: most of the way in the first quarter of the time; the exit curve never lags a plain ease-in.
        XCTAssertGreaterThan(AereMotion.Curve.fastStart.value(at: 0.25), 0.7)
        XCTAssertGreaterThan(AereMotion.Curve.fastStart.initialSlope, 3)
        XCTAssertGreaterThan(AereMotion.Curve.exit.value(at: 0.5), 0.25)
        // The Core Animation function is the same curve.
        var points = [Float](repeating: 0, count: 2)
        AereMotion.Curve.fastStart.timingFunction.getControlPoint(at: 1, values: &points)
        XCTAssertEqual(points[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(points[1], 0.9, accuracy: 1e-6)
    }

    /// The animation Core Animation actually runs carries the token's length and curve.
    func runningBlendsUseTheTokensLengthAndCurve() throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        AereMotion.holdsClock = true
        AereMotion.durationOverride = AereMotion.Kind.overlayIn.duration
        let card = OverlayCardView(identifier: "aere.test.tokenCard", title: "Token")
        root.presentOverlay(card, placement: .centered, identifier: "aere.test.tokenOverlay") { [weak browser] in browser?.dismissOverlay() }
        let overlay = try XCTUnwrap(root.overlay)
        let inAnimation = try XCTUnwrap(overlay.layer?.animation(forKey: "aere.motion.opacity") as? CABasicAnimation)
        XCTAssertEqual(inAnimation.duration, AereMotion.Timing.overlayIn, accuracy: 1e-9)
        var p = [Float](repeating: 0, count: 2)
        inAnimation.timingFunction?.getControlPoint(at: 1, values: &p)
        XCTAssertEqual(Double(p[1]), AereMotion.Curve.fastStart.y1, accuracy: 1e-5, "enters on the fast-start curve")
        AereMotion.finishAll()
        AereMotion.durationOverride = AereMotion.Kind.overlayOut.duration
        browser.dismissOverlay()
        let outAnimation = try XCTUnwrap(overlay.layer?.animation(forKey: "aere.motion.opacity") as? CABasicAnimation)
        XCTAssertEqual(outAnimation.duration, AereMotion.Timing.overlayOut, accuracy: 1e-9)
        outAnimation.timingFunction?.getControlPoint(at: 1, values: &p)
        XCTAssertEqual(Double(p[1]), AereMotion.Curve.exit.y1, accuracy: 1e-5, "leaves on the exit curve")
        AereMotion.finishAll()
    }

    func reduceMotionFadesStayWithinTenthOfASecond() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        AereMotion.durationOverride = 5
        for kind in AereMotion.Kind.allCases {
            let plan = try XCTUnwrap(AereMotion.plan(kind, window: window), "\(kind)")
            XCTAssertTrue(plan.reduced)
            XCTAssertLessThanOrEqual(plan.duration, 0.1 + 1e-9, "\(kind)")
        }
        AereMotion.durationOverride = nil
    }

    // MARK: Input never waits (typing right after opening the Command Bar / a card is covered by AdversarialStateBlendsE2ETests)

    private func twoSpaces(_ browser: BrowserWindowController) throws -> [Space] {
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        let spaces = workspace.spaces
        for space in spaces.prefix(2) { workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())"), in: space, load: false) }
        browser.switchToSpace(spaces[0].id)
        return workspace.spaces
    }

    func aKeyDuringASpaceSlideLandsItAndActsOnTheNewSpace() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        SpaceSlideController.animationOverride = 0.4
        SpaceSlideController.holdsClock = true
        let browser = try browser
        let spaces = try twoSpaces(browser)
        let slide = browser.spaceSlide
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.3)
        XCTAssertEqual(slide.mode, .settling)
        driver.pressKey("t", keyCode: 17, modifiers: [.command], in: window)
        XCTAssertEqual(slide.mode, .idle, "⌘T did not wait for the slide")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "…and acted on the Space it was going to")
        XCTAssertTrue(browser.commandBar.isVisible)
        browser.commandBar.dismiss()
    }

    func aClickDuringASpaceSlideLandsItFirst() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        SpaceSlideController.animationOverride = 0.4
        SpaceSlideController.holdsClock = true
        let browser = try browser
        let spaces = try twoSpaces(browser)
        let slide = browser.spaceSlide
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.5)
        XCTAssertEqual(slide.mode, .settling)
        let point = NSPoint(x: window.contentView?.bounds.midX ?? 400, y: (window.contentView?.bounds.midY ?? 300))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        XCTAssertEqual(slide.mode, .idle, "The click landed the slide before it was hit-tested")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
    }

    func controlTabTwiceDuringATabCrossfadeSwitchesAtOnceBothTimes() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        let c = try await openTabAndWait(fixtureURL("/page-a?title=C"))
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        XCTAssertEqual(browser.selectedItemID, c.id)
        let order = browser.workspace.visibleTabItems(in: browser.currentSpace).map(\.id)
        let start = try XCTUnwrap(order.firstIndex(of: c.id))
        let first = order[(start + 1) % order.count], second = order[(start + 2) % order.count]
        _ = (a, b)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "\u{F701}", modifierFlags: [.option, .command, .function, .numericPad], keyCode: 125, in: window))  // (2026-12-10) Next Tab is ⌥⌘↓ (⌃Tab is the recent-tabs switcher)
        XCTAssertEqual(browser.selectedItemID, first, "The first Next Tab acts at once")
        XCTAssertTrue(browser.rootView.container.hasTabBlend || AereMotion.startedCount > 0)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "\u{F701}", modifierFlags: [.option, .command, .function, .numericPad], keyCode: 125, in: window))  // (2026-12-10) Next Tab is ⌥⌘↓ (⌃Tab is the recent-tabs switcher)
        XCTAssertEqual(browser.selectedItemID, second, "The second does not wait for the crossfade")
        AereMotion.finishAll()
        XCTAssertFalse(browser.rootView.container.hasTabBlend)
    }
}
