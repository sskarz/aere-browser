@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Faster motion, QA of #510-#519) Trying to break the shortened transitions: (a source grep for stragglers is in the doc)
/// the tokens, the curve maths (accuracy against a dense inverse, NaN / out-of-range input, Core Animation's
/// control points), the swipe's settle length (floor, NaN, infinite slope), input in the first frame of every
/// transition (⌘S ⌘T together, ⌘S ×3, ⌃Tab ×3, Esc right after opening, a click on a row mid-slide, a click on a row
/// that exists only in the next Space, a key while the fingers still hold the swipe), a slide landed by a key or click
/// leaving nothing behind, the 30 fps colour fade, Reduce Motion, and transitions overlapping in the short times.
///
/// Fixture server only; every hook is reset in tearDown.
@MainActor
extension MotionE2ETests {
    // MARK: Helpers

    private func launch(_ extra: [String] = []) -> NSWindow {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"] + extra)
    }

    private func spaces(_ browser: BrowserWindowController, count: Int = 2, tabs: [Int] = [1, 1, 1]) throws -> [Space] {
        let workspace = try workspace
        let names = ["Work", "Play", "Study"]
        while workspace.spaces.count < count { _ = try workspace.createSpace(name: names[workspace.spaces.count - 1], theme: .blue) }
        let all = workspace.spaces
        for (index, space) in all.prefix(count).enumerated() {
            for n in 0..<tabs[index] {
                workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())-\(n)"), in: space, load: false)
            }
        }
        browser.switchToSpace(all[0].id)
        return workspace.spaces
    }

    private func holdSlides(_ seconds: TimeInterval = 0.4) {
        SpaceSlideController.animationOverride = seconds
        SpaceSlideController.holdsClock = true
    }

    private func assertSlideClear(_ browser: BrowserWindowController, _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let root = browser.rootView, slide = browser.spaceSlide
        XCTAssertEqual(slide.mode, .idle, "\(message): mode", file: file, line: line)
        XCTAssertNil(slide.preview, "\(message): preview", file: file, line: line)
        XCTAssertNil(root.sidebar.lookOverlay, "\(message): sidebar overlay", file: file, line: line)
        XCTAssertNil(root.bezel.lookOverlay, "\(message): bezel overlay", file: file, line: line)
        XCTAssertEqual(slide.blendAlpha, 0, "\(message): blend alpha", file: file, line: line)
        XCTAssertEqual(slide.overlayDrawCounts.sidebar, 0, "\(message): overlay drawn", file: file, line: line)
        XCTAssertEqual(root.sidebar.swipeOffset, 0, "\(message): offset", file: file, line: line)
        XCTAssertFalse(root.sidebar.clipsToBounds, "\(message): clip", file: file, line: line)
        XCTAssertFalse(slide.hasClock, "\(message): display link", file: file, line: line)
        XCTAssertNil(root.onLayoutPass, "\(message): layout hook", file: file, line: line)
        XCTAssertNil(slide.targetSpaceID, "\(message): target", file: file, line: line)
    }

    private func assertRest(_ root: BrowserRootView, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(root.isTransitioning, "\(message): transitioning", file: file, line: line)
        XCTAssertFalse(root.hasTransitionClock, "\(message): display link", file: file, line: line)
        XCTAssertEqual(root.transitionsStarted, root.transitionsFinished, "\(message): started == finished", file: file, line: line)
        XCTAssertEqual(AereMotion.activeCount, 0, "\(message): runs", file: file, line: line)
    }

    // MARK: 2. Curve maths

    /// The bisection against a dense, independent inverse (Newton from a sampled start), for every curve.
    func curveValueMatchesADenseInverseAndTheCoreAnimationPoints() {
        let curves: [(String, AereMotion.Curve)] = [("fastStart", .fastStart), ("exit", .exit), ("softStart", .softStart)]
        for (name, curve) in curves {
            func x(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * curve.x1 + 3 * (1 - s) * s * s * curve.x2 + s * s * s }
            func y(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * curve.y1 + 3 * (1 - s) * s * s * curve.y2 + s * s * s }
            // 200 000 samples of the curve, interpolated.
            let n = 200_000
            let xs = (0...n).map { x(Double($0) / Double(n)) }
            var last = -1.0
            for i in 0...n { XCTAssertGreaterThanOrEqual(xs[i], last - 1e-12, "\(name): x(s) is monotone"); last = xs[i] }
            var worst = 0.0
            for i in 0...400 {
                let t = Double(i) / 400
                var lo = 0, hi = n
                while hi - lo > 1 { let mid = (lo + hi) / 2; if xs[mid] < t { lo = mid } else { hi = mid } }
                let span = xs[hi] - xs[lo]
                let f = span > 0 ? (t - xs[lo]) / span : 0
                let s = (Double(lo) + f) / Double(n)
                worst = max(worst, abs(curve.value(at: t) - y(s)))
            }
            XCTAssertLessThan(worst, 1e-5, "\(name): value(at:) agrees with a dense inverse (worst \(worst))")
            // Core Animation's function carries the same control points.
            let fn = curve.timingFunction
            var p = [Float](repeating: 0, count: 2)
            fn.getControlPoint(at: 1, values: &p)
            XCTAssertEqual(Double(p[0]), curve.x1, accuracy: 1e-6, name)
            XCTAssertEqual(Double(p[1]), curve.y1, accuracy: 1e-6, name)
            fn.getControlPoint(at: 2, values: &p)
            XCTAssertEqual(Double(p[0]), curve.x2, accuracy: 1e-6, name)
            XCTAssertEqual(Double(p[1]), curve.y2, accuracy: 1e-6, name)
            // Endpoints, slightly outside, NaN and infinities: always finite and within 0...1.
            XCTAssertEqual(curve.value(at: 0), 0, name)
            XCTAssertEqual(curve.value(at: 1), 1, name)
            for t in [-0.001, -1, -Double.infinity, 1.001, 7, Double.infinity, Double.nan] {
                let v = curve.value(at: t)
                XCTAssertTrue(v.isFinite && v >= 0 && v <= 1, "\(name): value(at: \(t)) = \(v)")
            }
            XCTAssertEqual(curve.value(at: -0.001), 0, name)
            XCTAssertEqual(curve.value(at: 1.001), 1, name)
        }
    }

    func initialSlopeIsFiniteOrExplicitlyInfinite() {
        XCTAssertEqual(AereMotion.Curve.fastStart.initialSlope, 4.5, accuracy: 1e-9)
        XCTAssertEqual(AereMotion.Curve.exit.initialSlope, 0, accuracy: 1e-9, "The exit curve starts flat (y1 = 0)")
        XCTAssertEqual(AereMotion.Curve.softStart.initialSlope, 0.46 / 0.25, accuracy: 1e-9)
        let vertical = AereMotion.Curve(x1: 0, y1: 0.5, x2: 0.5, y2: 1)
        XCTAssertEqual(vertical.initialSlope, .infinity)
        // A curve with x1 = 0 still evaluates to finite, monotone values.
        var last = 0.0
        for i in 0...100 {
            let v = vertical.value(at: Double(i) / 100)
            XCTAssertTrue(v.isFinite)
            XCTAssertGreaterThanOrEqual(v, last - 1e-9)
            last = v
        }
    }

    // MARK: 3. The settle's length

    func settleDurationStaysFiniteAndBetweenTheFloorAndTheLongestForAnyInput() {
        let slide = SpaceSlideController.self
        let floor = AereMotion.Timing.spaceSettleFloor
        let longest = slide.settleBase + slide.settleRange
        XCTAssertEqual(floor, 0.10)
        // No speed (a click, a slow release): the plain distance rule, 0.12 ... 0.25 s.
        XCTAssertEqual(slide.settleDuration(remaining: 1, velocityToward: 0), longest, accuracy: 1e-9)
        XCTAssertEqual(slide.settleDuration(remaining: 0, velocityToward: 0), slide.settleBase, accuracy: 1e-9)
        XCTAssertEqual(slide.settleDuration(remaining: 0.5, velocityToward: 0.4), slide.settleBase + slide.settleRange * 0.5, accuracy: 1e-9)
        // A fast flick: shortened to match the release speed, never below the floor.
        XCTAssertEqual(slide.settleDuration(remaining: 0.5, velocityToward: 1000), floor, accuracy: 1e-9)
        XCTAssertEqual(slide.settleDuration(remaining: 0.5, velocityToward: .infinity), floor, accuracy: 1e-9)
        XCTAssertEqual(slide.settleDuration(remaining: 0, velocityToward: 3), floor, accuracy: 1e-9, "Nothing left: the floor, never NaN")
        XCTAssertEqual(slide.settleDuration(remaining: 0.9, velocityToward: 4.5 * 0.9 / 0.2), 0.2, accuracy: 1e-9, "Matches the curve's start slope")
        // Never longer than the plain rule, however slow the matched speed would be.
        XCTAssertEqual(slide.settleDuration(remaining: 1, velocityToward: 0.51), longest, accuracy: 1e-9)
        // Garbage in: finite out, within bounds.
        for remaining in [CGFloat.nan, .infinity, -1, -.infinity, 0, 0.001, 1, 2] {
            for velocity in [CGFloat.nan, .infinity, -.infinity, -5, 0, 0.5, 0.51, 3, 1e9] {
                let d = slide.settleDuration(remaining: remaining, velocityToward: velocity)
                XCTAssertTrue(d.isFinite, "remaining \(remaining), velocity \(velocity): \(d)")
                XCTAssertGreaterThanOrEqual(d, floor - 1e-9, "remaining \(remaining), velocity \(velocity)")
                XCTAssertLessThanOrEqual(d, slide.settleBase + slide.settleRange * max(2, 1) + 1e-9)
            }
        }
        // Monotone in the distance at a given speed.
        var last = 0.0
        for i in 0...20 {
            let d = slide.settleDuration(remaining: CGFloat(i) / 20, velocityToward: 2)
            XCTAssertGreaterThanOrEqual(d, last - 1e-9)
            last = d
        }
        // A curve with an infinite start slope never shortens (and never produces NaN at zero distance).
        let vertical = AereMotion.Curve(x1: 0, y1: 0.5, x2: 0.5, y2: 1)
        XCTAssertEqual(slide.settleDuration(remaining: 0.5, velocityToward: 50, curve: vertical),
                       slide.settleBase + slide.settleRange * 0.5, accuracy: 1e-9)
        XCTAssertEqual(slide.settleDuration(remaining: 0, velocityToward: 50, curve: vertical), floor, accuracy: 1e-9)
    }

    // MARK: 4. Input in the first frame

    func commandSThenCommandTAtOnceActOnTheNewStateAndLeaveNothingRunning() async throws {
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertTrue(root.isSidebarCollapsed, "⌘S flips the state at once")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertTrue(browser.commandBar.isVisible, "⌘T in the same frame opens the bar")
        XCTAssertTrue(root.isSidebarCollapsed)
        browser.commandBar.dismiss()
        AereMotion.finishAll()
        let rested = await waitUntil(timeout: 5) { root.advanceTransition(toFraction: 1); return !root.isTransitioning }
        XCTAssertTrue(rested)
        assertRest(root, "after ⌘S ⌘T")
        XCTAssertFalse(browser.commandBar.isVisible)
        XCTAssertTrue(root.isSidebarCollapsed)
    }

    func commandSThreeTimesFastEndsCollapsedWithBalancedCountersAndNoClock() async throws {
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        for i in 0..<3 {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
            XCTAssertEqual(root.isSidebarCollapsed, i % 2 == 0, "⌘S #\(i + 1) acts at once")
            if i == 1 { root.advanceTransition(toFraction: 0.3) }
        }
        let moving = await waitUntil(timeout: 5) { root.transitionIsRunning || !root.isTransitioning }
        XCTAssertTrue(moving)
        root.advanceTransition(toFraction: 1)
        let rested = await waitUntil(timeout: 4) { root.advanceTransition(toFraction: 1); return !root.isTransitioning }
        XCTAssertTrue(rested)
        assertRest(root, "after ⌘S ×3")
        XCTAssertTrue(root.isSidebarCollapsed)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.container.frame.minX, BrowserRootView.outerEdge, accuracy: 0.5, "The card fills the window")
    }

    func controlTabThreeTimesDuringCrossfadesLandsOnThePageThreeAheadAndLeavesNoGhost() async throws {
        let window = launch()
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await openTabAndWait(fixtureURL("/page-b"))
        _ = try await openTabAndWait(fixtureURL("/page-a?title=C"))
        let d = try await openTabAndWait(fixtureURL("/page-b?title=D"))
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        let order = browser.workspace.visibleTabItems(in: browser.currentSpace).map(\.id)
        let start = try XCTUnwrap(order.firstIndex(of: d.id))
        for i in 1...3 {
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "\u{F701}", modifierFlags: [.option, .command, .function, .numericPad], keyCode: 125, in: window))  // (2026-12-10) Next Tab is ⌥⌘↓ (⌃Tab is the recent-tabs switcher)
            XCTAssertEqual(browser.selectedItemID, order[(start + i) % order.count], "Next Tab #\(i) acts at once")
            AereMotion.advanceAll(toFraction: 0.3)
        }
        XCTAssertLessThanOrEqual(AereMotion.activeCount, 3)
        AereMotion.finishAll()
        XCTAssertFalse(browser.rootView.container.hasTabBlend)
        XCTAssertEqual(AereMotion.activeCount, 0)
        XCTAssertEqual(browser.rootView.container.tabBlendsStarted, browser.rootView.container.tabBlendsFinished)
        XCTAssertNil(browser.rootView.container.blendGhostWebView, "No old page left on screen")
    }

    func escRightAfterOpeningACardPeekOrTheCommandBarClosesItOnceAndLeavesNothing() async throws {
        let window = launch()
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        // A card.
        browser.showHistory()
        XCTAssertNotNil(root.overlay)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(root.overlay, "Esc in the card's first frame closes it")
        AereMotion.finishAll()
        XCTAssertTrue(root.outgoingOverlays.isEmpty)
        // Peek.
        browser.showPeek(fixtureURL("/page-b"))
        XCTAssertNotNil(browser.peek)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(browser.peek, "Esc in Fold's first frame closes it")
        AereMotion.finishAll()
        XCTAssertNil(driver.findView(identifier: "aere.peekOverlay", in: window))
        // The Command Bar.
        browser.showCommandBar(.newTab)
        XCTAssertTrue(browser.commandBar.isVisible)
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(browser.commandBar.isVisible)
        AereMotion.finishAll()
        XCTAssertFalse(browser.commandBar.panel.isVisible)
        XCTAssertEqual(browser.commandBar.blendsStarted, browser.commandBar.blendsFinished)
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    func aClickOnASidebarRowWhileRowsSlideSelectsThatRow() async throws {
        let window = launch()
        let browser = try browser
        let tabs = [try await openTabAndWait(fixtureURL("/page-a")), try await openTabAndWait(fixtureURL("/page-b")),
                    try await openTabAndWait(fixtureURL("/page-a?title=C")), try await openTabAndWait(fixtureURL("/page-b?title=D"))]
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        // Closing the first tab slides the rows up; click the last row (its model frame is where it will land).
        browser.closeTab(id: tabs[0].id)
        AereMotion.advanceAll(toFraction: 0.1)
        let sidebar = browser.rootView.sidebar
        sidebar.layoutSubtreeIfNeeded()
        let rows = sidebar.todayRows.compactMap { $0 as? TabRowView }
        let target = try XCTUnwrap(rows.first { $0.tab.id == tabs[1].id }, "The second tab's row")
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
        XCTAssertEqual(browser.selectedItemID, tabs[1].id, "The click hit the row where the model puts it, mid-slide")
        AereMotion.finishAll()
        XCTAssertEqual(AereMotion.activeCount, 0)
    }

    // MARK: 5. A slide landed by input (#510)

    func aKeyLandingASettlingSlideLeavesNoOverlayOrCounterBehindAndSwitchesOnce() async throws {
        let window = launch()
        holdSlides()
        let browser = try browser
        let all = try spaces(browser)
        let slide = browser.spaceSlide
        let completed = slide.completedCount
        browser.switchToSpace(all[1].id, animated: true)
        slide.advance(toFraction: 0.4)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertGreaterThan(slide.blendAlpha, 0)
        let before = AereMotion.startedCount
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertEqual(slide.completedCount, completed + 1, "Landed exactly once")
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        assertSlideClear(browser, "after ⌘T landed the slide")
        XCTAssertTrue(browser.commandBar.isVisible, "…and the key still did its job")
        _ = before
        // A second landing request is a no-op, not a second switch.
        slide.finishNow()
        slide.advance(toFraction: 1)
        XCTAssertEqual(slide.completedCount, completed + 1)
        browser.commandBar.dismiss()
        AereMotion.finishAll()
        // Same for the remaining shortcuts that act on the page: ⌘1 selects in the new Space.
        browser.switchToSpace(all[0].id, animated: true)
        slide.advance(toFraction: 0.5)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "1", modifierFlags: .command, keyCode: 18, in: window))
        XCTAssertEqual(browser.currentSpaceID, all[0].id)
        let picked = try XCTUnwrap(browser.selectedItemID)
        XCTAssertTrue(browser.workspace.isItem(try XCTUnwrap(browser.workspace.items[picked]), visibleIn: all[0]), "⌘1 picked a tab of the Space it landed on")
        assertSlideClear(browser, "after ⌘1 landed the slide")
    }

    func aClickOnARowThatOnlyExistsInTheNextSpaceHitsItAfterTheClickLandedTheSlide() async throws {
        let window = launch()
        let browser = try browser
        let all = try spaces(browser, tabs: [1, 4, 1])
        // Where the third row of Play sits once Play is shown.
        browser.switchToSpace(all[1].id)
        let sidebar = browser.rootView.sidebar
        sidebar.layoutSubtreeIfNeeded()
        let playRows = sidebar.todayRows.compactMap { $0 as? TabRowView }
        XCTAssertGreaterThanOrEqual(playRows.count, 4)
        let wanted = playRows[3]
        let wantedID = wanted.tab.id
        let point = wanted.convert(NSPoint(x: wanted.bounds.midX, y: wanted.bounds.midY), to: nil)
        browser.switchToSpace(all[0].id)
        XCTAssertLessThan(sidebar.todayRows.count, 4, "Work has fewer rows: nothing there before the switch")
        holdSlides()
        let slide = browser.spaceSlide
        browser.switchToSpace(all[1].id, animated: true)
        slide.advance(toFraction: 0.5)
        XCTAssertEqual(slide.mode, .settling)
        driver.clickInWindow(at: point, in: window)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        XCTAssertEqual(browser.selectedItemID, wantedID, "The click was hit-tested against the layout the slide lands on")
        assertSlideClear(browser, "after the click")
        AereMotion.finishAll()
    }

    func aSwitchStartedWhileAnotherSettlesLandsTheFirstThenSlidesToTheSecond() async throws {
        _ = launch()
        holdSlides()
        let browser = try browser
        let all = try spaces(browser, count: 3)
        let slide = browser.spaceSlide
        browser.switchToSpace(all[1].id, animated: true)
        slide.advance(toFraction: 0.5)
        let completed = slide.completedCount
        browser.switchToSpace(all[2].id, animated: true)
        XCTAssertEqual(slide.completedCount, completed + 1, "The first landed")
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertEqual(slide.targetSpaceID, all[2].id)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[2].id)
        XCTAssertEqual(slide.completedCount, completed + 2)
        assertSlideClear(browser, "after two slides")
        // And to the Space it is already on: nothing starts.
        let started = slide.startedCount
        browser.switchToSpace(all[2].id, animated: true)
        XCTAssertEqual(slide.startedCount, started)
        assertSlideClear(browser, "no-op switch")
    }

    func aKeyWhileTheFingersStillHoldTheSwipeNeverLandsIt() async throws {
        let window = launch()
        holdSlides()
        let browser = try browser
        let all = try spaces(browser)
        let slide = browser.spaceSlide
        slide.drag(0.6)
        XCTAssertEqual(slide.mode, .dragging)
        let completed = slide.completedCount
        // A shortcut that does not open anything: no landing.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "1", modifierFlags: .command, keyCode: 18, in: window))
        XCTAssertEqual(slide.mode, .dragging, "A held swipe is not settling: a key doesn't land it")
        XCTAssertEqual(slide.completedCount, completed)
        XCTAssertEqual(browser.currentSpaceID, all[0].id)
        // One that opens the Command Bar ends the gesture without switching.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertEqual(browser.currentSpaceID, all[0].id, "The held gesture ended without switching Space")
        XCTAssertEqual(slide.completedCount, completed)
        XCTAssertTrue(browser.commandBar.isVisible, "⌘T reached the window")
        assertSlideClear(browser, "after the key")
        XCTAssertFalse(browser.spaceSwipe.isTracking)
        browser.commandBar.dismiss()
        AereMotion.finishAll()
    }

    func aTabSwitchDuringASpaceSlideLeavesOnePageAndNoGhostWhenItLands() async throws {
        _ = launch()
        holdSlides()
        let browser = try browser
        let root = browser.rootView
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        let all = try spaces(browser)
        browser.selectTab(id: a.id)
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        let slide = browser.spaceSlide
        browser.switchToSpace(all[1].id, animated: true)
        slide.advance(toFraction: 0.3)
        browser.selectTab(id: b.id)
        AereMotion.advanceAll(toFraction: 0.5)
        slide.advance(toFraction: 1)
        AereMotion.finishAll()
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        assertSlideClear(browser, "landed")
        let blendGone = await waitUntil(timeout: 3) { AereMotion.finishAll(); return !root.container.hasTabBlend }
        XCTAssertTrue(blendGone, "No tab blend left")
        XCTAssertFalse(root.container.hasTabBlend)
        XCTAssertNil(root.container.blendGhostWebView)
        XCTAssertEqual(AereMotion.activeCount, 0)
        let shown = [a, b].compactMap { try? webView(of: $0) }.filter { $0.window != nil }
        XCTAssertLessThanOrEqual(shown.count, 1, "At most one old page is still in the window")
        let selected = try XCTUnwrap(browser.selectedItemID)
        XCTAssertTrue(browser.workspace.isItem(try XCTUnwrap(browser.workspace.items[selected]), visibleIn: browser.currentSpace),
                      "The selection belongs to the Space that is shown")
    }

    // MARK: 6. The colour fade at 30 fps

    func theColourFadeStartsSoftlyFinishesAtZeroAndAnInterruptionHandsOver() async throws {
        let window = launch()
        _ = window
        let browser = try browser
        let root = browser.rootView
        let all = try spaces(browser, tabs: [1, 1, 1])
        let transition = root.colorTransition
        SpaceColorTransition.animatesUnderTests = true
        var alphas: [CGFloat] = []
        let previous = transition.onFrame
        transition.onFrame = { previous?(); alphas.append(transition.alpha) }
        // Its clock goes on by one frame at a time, and waits at the second one: on a busy Mac the first tick can come when the time is already up.
        var clock = 0.0, waits = true
        transition.now = {
            defer { clock = waits ? min(clock + 1, 2) : clock + 1 }
            return Date(timeIntervalSinceReferenceDate: clock / SpaceColorTransition.framesPerSecond)
        }
        defer {
            transition.onFrame = previous
            transition.now = { Date() }
        }
        browser.switchToSpace(all[1].id)
        XCTAssertTrue(transition.isRunning)
        XCTAssertEqual(transition.alpha, 1, "The old look starts fully painted")
        // Interrupt it midway with another change: the new fade starts from the full old look again.
        let midway = await waitUntil(timeout: 3) { alphas.count >= 3 }
        XCTAssertTrue(midway)
        XCTAssertTrue(transition.isRunning)
        XCTAssertLessThan(transition.alpha, 1)
        let started = Date()
        browser.switchToSpace(all[0].id)
        XCTAssertTrue(transition.isRunning)
        XCTAssertEqual(transition.alpha, 1, "A second change restarts from the look now on screen")
        (clock, waits) = (3, false)
        let ended = await waitUntil(timeout: 3) { !transition.isRunning }
        XCTAssertTrue(ended)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(transition.alpha, 0, "It lands exactly on the new look")
        XCTAssertNil(transition.from)
        XCTAssertNil(root.sidebar.colorFade)
        XCTAssertNil(root.bezel.colorFade)
        XCTAssertGreaterThanOrEqual(elapsed, SpaceColorTransition.duration - 0.06)
        // Every drawn alpha is within 0...1, and the second fade's first tick has not already gone most of the way.
        XCTAssertTrue(alphas.allSatisfy { $0 >= 0 && $0 <= 1 })
        let secondStart = try XCTUnwrap(alphas.lastIndex(of: 1), "The restart frame")
        let firstTick = try XCTUnwrap(alphas.dropFirst(secondStart + 1).first)
        XCTAssertGreaterThan(firstTick, 0.35, "A first frame at 30 fps is not already ≥ 65 % faded (soft start): \(firstTick)")
        let tail = Array(alphas.dropFirst(secondStart + 1))
        XCTAssertGreaterThanOrEqual(tail.count, 3, "At least three frames after the restart: \(tail)")
        XCTAssertLessThanOrEqual(tail.count, 9, "About six frames at 30 fps, never more than nine: \(tail)")
        for (a, b) in zip(tail, tail.dropFirst()) { XCTAssertLessThanOrEqual(b, a + 1e-9, "The old look only lets go: \(tail)") }
        XCTAssertEqual(tail.last, 0)
        // An idle window keeps no timer: nothing ticks any more.
        let frames = transition.frameCount
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(transition.frameCount, frames, "No timer left running")
    }

    // MARK: 7. Reduce Motion

    func reduceMotionLeavesNoClockOrRunEvenWithEveryOverrideSet() async throws {
        let window = launch(["--reduce-motion"])
        _ = window
        let browser = try browser
        let root = browser.rootView
        BrowserRootView.sidebarAnimationOverride = 0.4
        SpaceSlideController.animationOverride = 0.4
        AereMotion.durationOverride = 5
        SpaceColorTransition.animatesUnderTests = true
        let all = try spaces(browser)
        let slide = browser.spaceSlide
        browser.toggleSidebar()
        XCTAssertFalse(root.isTransitioning, "Reduce Motion: the collapse is instant")
        XCTAssertFalse(root.hasTransitionClock)
        browser.toggleSidebar()
        browser.switchToSpace(all[1].id, animated: true)
        XCTAssertEqual(browser.currentSpaceID, all[1].id, "The slide is instant")
        XCTAssertEqual(slide.mode, .idle)
        XCTAssertFalse(slide.hasClock)
        XCTAssertFalse(root.colorTransition.isRunning, "The colour change is instant")
        for kind in AereMotion.Kind.allCases {
            let plan = try XCTUnwrap(AereMotion.plan(kind, window: browser.window), "\(kind)")
            XCTAssertTrue(plan.reduced)
            XCTAssertLessThanOrEqual(plan.duration, AereMotion.reducedMaximum + 1e-9, "\(kind)")
        }
        XCTAssertEqual(AereMotion.activeCount, 0)
        assertRest(root, "reduce motion")
    }

    // MARK: 8. Overlapping transitions

    private final class PlainCard: OverlayCardView {
        override func preferredSize(maxWidth: CGFloat) -> NSSize { NSSize(width: 300, height: 160) }
    }

    func aCardLeavingWhileTheCommandBarArrivesFinishesBothInOrder() async throws {
        _ = launch()
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        let card = PlainCard(identifier: "aere.test.fm", title: "Card")
        root.presentOverlay(card, placement: .centered, identifier: "aere.test.fm.overlay") { [weak browser] in browser?.dismissOverlay() }
        AereMotion.advanceAll(toFraction: 0.5)
        browser.dismissOverlay()
        browser.showCommandBar(.newTab)
        XCTAssertTrue(browser.commandBar.isVisible)
        XCTAssertLessThanOrEqual(AereMotion.activeCount, 3)
        AereMotion.advanceAll(toFraction: 0.5)
        AereMotion.advanceAll(toFraction: 1)
        XCTAssertEqual(AereMotion.activeCount, 0)
        XCTAssertNil(root.overlay)
        XCTAssertTrue(root.outgoingOverlays.isEmpty, "The leaving card is gone")
        XCTAssertTrue(browser.commandBar.isVisible, "The Command Bar kept its place")
        XCTAssertEqual(root.overlayBlendsStarted, root.overlayBlendsFinished)
        browser.commandBar.dismiss()
        AereMotion.finishAll()
        XCTAssertEqual(browser.commandBar.blendsStarted, browser.commandBar.blendsFinished)
    }

    func peekOpenedDuringACollapseSurvivesItAndTheWindowSettlesCleanly() async throws {
        _ = launch()
        let browser = try browser
        let root = browser.rootView
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        AereMotion.finishAll()
        AereMotion.durationOverride = 0.4
        AereMotion.holdsClock = true
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        browser.toggleSidebar()
        _ = await waitUntil(timeout: 5) { root.transitionIsRunning }
        root.advanceTransition(toFraction: 0.4)
        browser.showPeek(fixtureURL("/page-b"))
        XCTAssertNotNil(browser.peek)
        AereMotion.advanceAll(toFraction: 0.6)
        AereMotion.finishAll()
        let rested = await waitUntil(timeout: 5) { root.advanceTransition(toFraction: 1); return !root.isTransitioning }
        XCTAssertTrue(rested)
        XCTAssertNotNil(browser.peek, "A collapse does not close Fold")
        XCTAssertTrue(root.isSidebarCollapsed)
        assertRest(root, "peek + collapse")
        root.layoutSubtreeIfNeeded()
        let overlay = try XCTUnwrap(driver.findView(identifier: "aere.peekOverlay", in: browser.window!))
        XCTAssertEqual(overlay.layer?.presentation()?.opacity ?? 1, 1, accuracy: 0.01, "Fold is fully in")
        browser.dismissOverlay()
        AereMotion.finishAll()
    }
}
