@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import WebKit
import XCTest

/// The Ink Nudge look on the animated path (`AereMotion.durationOverride` + the held clock, which the XCTest host
/// otherwise skips): the arm draws, the commit covers the swap with the outgoing page's picture and fades it off, the
/// badge pops, a cancel goes back on softStart; Reduce Motion; and Esc / a tab switch / closing the window mid-swipe
/// leave nothing behind.
@MainActor
extension HistorySwipeE2ETests {
    private func holdClock() {
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
    }

    private func started(_ kind: AereMotion.Kind) -> Int { AereMotion.startedByKind[kind] ?? 0 }

    /// The run of `kind` still going (held clock).
    private func run(_ kind: AereMotion.Kind) -> AereMotion.Run? { AereMotion.active.last { $0.kind == kind } }

    func testAnimatedArmCommitCoverAndBadgePop() async throws {
        registerHistoryFixtures()
        HistorySwipeController.wheelVerdictOverride = .kept   // the look, not the page's wheel answer (Gestures tests)
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await tabWithHistory()
        let webView = try webView(of: tab)
        let window = try XCTUnwrap(browser.window)
        let point = cardWindowPoint(browser)
        let hs = browser.historySwipe
        holdClock()
        let arms = started(.historySwipeArm)
        try await touchDown(browser, at: point)
        for _ in 0..<4 { send(window, at: point, fingers: 15, .changed, dt: 0.05) }
        // The outgoing page's picture is taken at the claim.
        let pictured = await waitUntil(timeout: 3) { hs.session?.snapshot != nil }
        XCTAssertTrue(pictured, "a snapshot of the outgoing page")
        let width = webView.bounds.width
        for _ in 0..<(Int(0.3 * width / 20) + 1) { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        let badge = try XCTUnwrap(hs.badge)
        XCTAssertTrue(badge.isArmed)
        XCTAssertGreaterThanOrEqual(started(.historySwipeArm), arms + 1, "the arm draws (80 ms run)")
        let armRun = try XCTUnwrap(run(.historySwipeArm))
        XCTAssertNotNil(badge.loop.animation(forKey: "aere.motion.strokeEnd"), "the red loop draws itself")
        armRun.advance(toFraction: 1)
        let nudge = hs.nudge
        XCTAssertGreaterThan(nudge, 0)

        send(window, at: point, .ended)
        XCTAssertEqual(hs.lastOutcome, .committed(.back))
        let session = try XCTUnwrap(hs.session, "the look stays while the cover fades")
        XCTAssertEqual(session.stage, .committing)
        let cover = session.overlay.cover
        XCTAssertFalse(cover.isHidden, "the outgoing page covers the swap")
        XCTAssertEqual(cover.frame.minX, nudge, accuracy: 0.5, "where the nudged page was")
        XCTAssertTrue(CATransform3DIsIdentity(webView.layer?.transform ?? CATransform3DIdentity), "the page is back at rest under it")
        let pop = try XCTUnwrap(run(.historySwipeBadgeOut), "the badge pops")
        XCTAssertEqual(pop.duration, 0.4, accuracy: 1e-9)
        XCTAssertEqual(badge.content.transform.m11, HistorySwipeBadgeView.popScale, accuracy: 1e-6, "to 1.25")
        XCTAssertEqual(badge.content.opacity, 0, "and fades")
        // The cover fades only once the page it went to is in (or after 250 ms).
        XCTAssertNil(run(.historySwipeCommitFade))
        let back = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(back)
        let fading = await waitUntil(timeout: 2) { hs.coverFades == 1 }
        XCTAssertTrue(fading, "the cover fades once the new page is on screen")
        XCTAssertEqual(cover.layer?.opacity, 0)
        AereMotion.advanceAll(toFraction: 1)
        assertNothingLeft(browser, "animated commit")
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func testAnimatedCancelGoesBackOnSoftStartAndLeavesNothing() async throws {
        registerHistoryFixtures()
        HistorySwipeController.wheelVerdictOverride = .kept   // the look, not the page's wheel answer (Gestures tests)
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let browser = try browser
        let tab = try await tabWithHistory()
        let webView = try webView(of: tab)
        let window = try XCTUnwrap(browser.window)
        let point = cardWindowPoint(browser)
        let hs = browser.historySwipe
        holdClock()
        try await touchDown(browser, at: point)
        for _ in 0..<6 { send(window, at: point, fingers: 15, .changed, dt: 0.05) }
        let badge = try XCTUnwrap(hs.badge)
        XCTAssertTrue(badge.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, "dark mode badge")
        send(window, at: point, .ended)
        XCTAssertEqual(hs.lastOutcome, .cancelled)
        let cancel = try XCTUnwrap(run(.historySwipeCancel))
        let animation = try XCTUnwrap(webView.layer?.animation(forKey: "aere.motion.transform") as? CABasicAnimation)
        var p = [Float](repeating: 0, count: 2)
        animation.timingFunction?.getControlPoint(at: 1, values: &p)
        XCTAssertEqual(Double(p[0]), AereMotion.Curve.softStart.x1, accuracy: 1e-5, "softStart")
        XCTAssertTrue(CATransform3DIsIdentity(webView.layer?.transform ?? CATransform3DIdentity), "the model is already at rest")
        XCTAssertEqual(badge.content.opacity, 0)
        cancel.advance(toFraction: 1)
        assertNothingLeft(browser, "animated cancel")
        XCTAssertEqual(tab.state.title, "HS b")
    }

    /// Reduce Motion: no nudge, no ride-in: the badge sits at its spot and fades in with the progress; arming is
    /// instant (no run); the commit is a 0.1 s cross-fade.
    func testReduceMotionNothingMoves() async throws {
        registerHistoryFixtures()
        HistorySwipeController.wheelVerdictOverride = .kept   // the look, not the page's wheel answer (Gestures tests)
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let tab = try await tabWithHistory()
        let webView = try webView(of: tab)
        let window = try XCTUnwrap(browser.window)
        let point = cardWindowPoint(browser)
        let hs = browser.historySwipe
        holdClock()
        let arms = started(.historySwipeArm)
        try await touchDown(browser, at: point)
        for _ in 0..<6 { send(window, at: point, fingers: 15, .changed, dt: 0.05) }
        let badge = try XCTUnwrap(hs.badge)
        XCTAssertTrue(CATransform3DIsIdentity(webView.layer?.transform ?? CATransform3DIdentity), "the page never moves")
        XCTAssertEqual(badge.contentOffset, 0, accuracy: 0.01, "the badge sits at its resting spot")
        XCTAssertEqual(badge.content.opacity, Float(0.25 + 0.75 * hs.progress), accuracy: 0.001, "its opacity follows the progress")
        XCTAssertEqual(badge.arrow.strokeEnd, 1, "the arrow is whole")
        let pictured = await waitUntil(timeout: 3) { hs.session?.snapshot != nil }
        XCTAssertTrue(pictured)
        for _ in 0..<40 { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        XCTAssertTrue(badge.isArmed)
        XCTAssertEqual(started(.historySwipeArm), arms, "arming doesn't draw")
        XCTAssertEqual(badge.loop.strokeEnd, 1, "the loop is simply there")
        XCTAssertEqual(badge.content.opacity, 1)
        send(window, at: point, .ended)
        XCTAssertEqual(hs.lastOutcome, .committed(.back))
        XCTAssertEqual(badge.content.transform.m11, 1, accuracy: 1e-6, "no pop under Reduce Motion")
        let back = await waitForLoad(of: tab, title: "HS a")
        XCTAssertTrue(back)
        let fading = await waitUntil(timeout: 2) { self.run(.historySwipeCommitFade) != nil }
        XCTAssertTrue(fading)
        XCTAssertEqual(run(.historySwipeCommitFade)?.duration ?? 0, AereMotion.reducedMaximum, accuracy: 1e-9, "a 0.1 s cross-fade")
        AereMotion.finishAll()
        assertNothingLeft(browser, "reduce motion")
    }

    /// Esc, selecting another tab, closing the window: the swipe ends at once without navigating, nothing is left
    /// on any page, and the rest of the gesture (still under the fingers) is swallowed.
    func testEscTabSwitchAndClosingMidSwipeLeaveNothingBehind() async throws {
        registerHistoryFixtures()
        HistorySwipeController.wheelVerdictOverride = .kept   // the look, not the page's wheel answer (Gestures tests)
        let browser = try browser
        let tab = try await tabWithHistory()
        let other = try await openTabAndWait(fixtureURL("/hs/c"))
        browser.selectTab(id: tab.id)
        try await waitForTwoFrames(tab)
        let window = try XCTUnwrap(browser.window as? BrowserWindow)
        let point = cardWindowPoint(browser)
        let hs = browser.historySwipe

        // Esc.
        try await touchDown(browser, at: point)
        for _ in 0..<30 { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        XCTAssertTrue(hs.isArmed)
        XCTAssertEqual(window.escapeHandler?(), true, "Esc ends the swipe (and nothing else)")
        assertNothingLeft(browser, "esc")
        let before = try await wheels(tab)
        for _ in 0..<5 { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        send(window, at: point, .ended)
        XCTAssertNotEqual(hs.lastOutcome, .committed(.back))
        XCTAssertEqual(hs.commits, 0)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(tab.state.title, "HS b", "Esc never navigates")
        let after = try await wheels(tab)
        XCTAssertEqual(after, before, "the rest of the gesture was swallowed")
        assertNothingLeft(browser, "esc end")

        // Another tab selected mid-swipe.
        try await touchDown(browser, at: point)
        for _ in 0..<10 { send(window, at: point, fingers: 20, .changed, dt: 0.05) }
        XCTAssertNotNil(hs.badge)
        browser.selectTab(id: other.id)
        assertNothingLeft(browser, "tab switch")
        XCTAssertTrue(CATransform3DIsIdentity(try webView(of: tab).layer?.transform ?? CATransform3DIdentity),
                      "the page that left is at rest")
        send(window, at: point, .ended)
        XCTAssertEqual(hs.commits, 0)

        // A window closes mid-swipe.
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        let secondTab = second.openTab(url: fixtureURL("/hs/a"))
        let loadedA = await waitForLoad(of: secondTab, title: "HS a")
        XCTAssertTrue(loadedA)
        try await go(secondTab, to: "/hs/b", title: "HS b")
        let secondPoint = cardWindowPoint(second)
        try await touchDown(second, at: secondPoint)
        for _ in 0..<10 { send(secondWindow, at: secondPoint, fingers: 20, .changed, dt: 0.05) }
        XCTAssertNotNil(second.historySwipe.badge, "swiping in the second window")
        let secondView = try webView(of: secondTab)
        secondWindow.close()
        XCTAssertNil(second.historySwipe.session, "closing the window ends the swipe")
        XCTAssertTrue(CATransform3DIsIdentity(secondView.layer?.transform ?? CATransform3DIdentity))
        XCTAssertEqual(second.historySwipe.commits, 0)
        XCTAssertEqual(hs.commits, 0)
    }
}
