@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import XCTest

/// FloatingHide (fix round 2026-12-08, #880-#886): the collapsed sidebar slides back out over the page and is SEEN leaving.
/// Driven like the real app: ⌘S collapses, a real mouse-moved event at the window's edge reveals, a real move onto the page
/// schedules the hide and `FloatingSidebarController`'s own 0.35 s timer fires it. The animated path runs with a long
/// `sidebarAnimationOverride` on the real clock, and the sidebar's on-screen place is sampled mid-flight from what is
/// composited (the presentation layer's frame, which includes any layer transform), plus the window's layer tree rendered
/// to pixels. These only read API that already existed at cce184a, so they ran against the old code too (see
/// docs/features/fixround-2026-12-08-sidebar.md for the failures they recorded there).
@MainActor
extension SidebarCollapseE2ETests {

    /// The hide is seen: views stay visible, the sidebar moves monotonically from its place to past the edge, at least a
    /// quarter of it is on screen for the first 40 % of the slide, it is between the two at half time, and its ink is in
    /// the window there and gone at the end. Left and right. Lessons: #880, #881, #882.
    func testFloatingSidebarHideIsSeenLeavingThroughTheRealPointerPath() async throws {
        resetHooks()
        try await scenario("FloatingHide: left sidebar, real pointer and hide timer (#880, #881, #882)") { try await scenarioHideIsSeenLeaving(onRight: false) }
        resetHooks()
        try await scenario("FloatingHide: right sidebar, real pointer and hide timer (#880)") { try await scenarioHideIsSeenLeaving(onRight: true) }
    }

    /// The reveal is seen too, a change of mind mid-hide (pointer back at the edge, or back over the part still on screen)
    /// continues from where the sidebar is, ⌘S mid-hide expands from there, and Reduce Motion still changes at once.
    /// Lessons: #883, #884, #885.
    func testFloatingSidebarReversalsCollapseToggleAndReduceMotion() async throws {
        resetHooks()
        try await scenario("FloatingHide: the reveal is seen arriving (#880)") { try await scenarioRevealIsSeenArriving() }
        resetHooks()
        try await scenario("FloatingHide: pointer back at the edge mid-hide reverses from where it is (#884)") { try await scenarioReversalAtTheEdgeMidHide() }
        resetHooks()
        try await scenario("FloatingHide: pointer back over the leaving sidebar brings it back (#884)") { try await scenarioPointerBackOverTheLeavingSidebar() }
        resetHooks()
        try await scenario("FloatingHide: ⌘S mid-hide expands from where the sidebar is (#883)") { try await scenarioShortcutMidHideExpandsFromWhereItIs() }
        resetHooks()
        try await scenario("FloatingHide: Reduce Motion still changes at once (#885)") { try await scenarioFloatingReduceMotionIsInstant() }
        resetHooks()
        try await scenario("FloatingHide: the instant path moves the real frame both ways (#886)") { try await scenarioFloatingInstantPathMovesTheRealFrame() }
    }

    /// Adversarial (QA): reversals at arbitrary fractions on the held clock, rapid pointer repeats, interruptions mid-hide
    /// (resize, width, side flip, overlays, ⌘S twice, hidden / closed window), a click on the leaving sidebar, a narrow window.
    /// Lessons: #886, #887, #888.
    func testFloatingSlideSurvivesReversalsRepeatsInterruptionsAndClicks() async throws {
        resetHooks()
        try await scenario("FloatingHide QA: held-clock reversals at 0.01 / 0.5 / 0.99 are continuous and land exactly (#886)") { try await scenarioHeldClockReversals() }
        resetHooks()
        try await scenario("FloatingHide QA: rapid edge / page repeats end consistent, no link left (#886)") { try await scenarioRapidPointerRepeats() }
        for kind in ["resize", "narrow", "width", "side", "overlay anchor", "history card", "⌘S twice", "window hidden", "window closed"] {
            resetHooks()
            try await scenario("FloatingHide QA: \(kind) mid-hide leaves it consistent (#887)") { try await scenarioInterruptionMidHide(kind) }
        }
        resetHooks()
        try await scenario("FloatingHide QA: a click on the leaving sidebar reaches the sidebar, not the page (#888)") { try await scenarioClickOnTheLeavingSidebar() }
    }

    // MARK: Scenarios

    func scenarioHideIsSeenLeaving(onRight: Bool) async throws {
        let (root, window) = try await collapsedForFloatingTests(onRight: onRight)
        let reference = try XCTUnwrap(layerTreeBitmap(root), "the window's layer tree renders")
        let duration: TimeInterval = 1.2
        BrowserRootView.sidebarAnimationOverride = duration

        // Reveal with a real pointer move into the edge strip, wait for it to land.
        movePointer(to: edgePoint(root), in: root)
        XCTAssertTrue(root.isSidebarRevealed, "the edge reveals")
        let landed = await waitUntil(timeout: duration + 2) { root.slidesInFlight == 0 }
        XCTAssertTrue(landed, "the reveal lands")
        let shownX = root.floatingSidebarFrame.minX, width = root.floatingSidebarFrame.width
        XCTAssertEqual(onScreenSidebarMinX(root), shownX, accuracy: 0.5, "revealed in place")
        let hiddenX = shownX + (onRight ? 1 : -1) * floatingAway(root)

        // Leave onto the page: the controller's own timer fires the hide after its delay.
        movePointer(to: pagePoint(root), in: root)
        XCTAssertTrue(root.floating.isHidePending, "leaving schedules the hide")
        XCTAssertTrue(root.isSidebarRevealed, "not at once")
        let fired = await waitUntil(timeout: FloatingSidebarController.hideDelay + 2, pollIntervalMilliseconds: 5) { !root.isSidebarRevealed }
        XCTAssertTrue(fired, "the hide timer fires")
        let start = CACurrentMediaTime()

        var samples: [(t: Double, x: CGFloat, hidden: Bool)] = []
        var mid: (t: Double, x: CGFloat, bitmap: NSBitmapImageRep?)?
        while root.slidesInFlight > 0, CACurrentMediaTime() - start < duration + 1 {
            let t = (CACurrentMediaTime() - start) / duration
            let x = onScreenSidebarMinX(root)
            samples.append((t, x, root.sidebar.isHidden || root.header.isHidden || root.floatingShadow.isHidden))
            if mid == nil, t >= 0.45 { mid = (t, x, layerTreeBitmap(root)) }
            try await Task.sleep(for: .milliseconds(40))
        }
        let described = samples.map { String(format: "t=%.2f x=%.0f%@", $0.t, $0.x, $0.hidden ? " HIDDEN" : "") }.joined(separator: ", ")
        print("FLOATING-HIDE side=\(onRight ? "right" : "left") shownX=\(shownX) hiddenX=\(hiddenX) samples: \(described)")
        XCTAssertGreaterThanOrEqual(samples.count, 8, "the hide lasts its duration (\(described))")
        func out(_ x: CGFloat) -> CGFloat { (x - shownX) / (hiddenX - shownX) }
        for (index, sample) in samples.enumerated() {
            XCTAssertFalse(sample.hidden, "sidebar, header and shadow stay visible while it slides out (t \(sample.t))")
            if index > 0 { XCTAssertGreaterThanOrEqual(out(sample.x), out(samples[index - 1].x) - 0.002, "moves only toward the edge (\(described))") }
            if sample.t <= 0.4 {
                let visible = visibleWidth(minX: sample.x, width: width, in: root)
                XCTAssertGreaterThanOrEqual(visible, width / 4,
                                            "at t \(String(format: "%.2f", sample.t)) at least a quarter of the sidebar is still on screen (\(Int(visible)) pt of \(Int(width))): the hide is seen, not a pop (\(described))")
            }
        }
        let half = try XCTUnwrap(samples.min { abs($0.t - 0.5) < abs($1.t - 0.5) })
        XCTAssertGreaterThan(out(half.x), 0.05, "half way through it has left its place (t \(half.t), x \(half.x))")
        XCTAssertLessThan(out(half.x), 0.95, "half way through it has not reached the edge yet (t \(half.t), x \(half.x))")

        // Pixels: the sidebar's ink is in the window at half time, where the sampled frame says, and gone at the end.
        let midSample = try XCTUnwrap(mid, "a sample at half time")
        let midBitmap = try XCTUnwrap(midSample.bitmap)
        let midColumns = differingColumns(midBitmap, reference, onRight: onRight, in: root)
        let side = onRight ? "right" : "left"
        try? FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
        for (name, rep) in [("reference", reference), ("mid", midBitmap)] {
            try? rep.representation(using: .png, properties: [:])?.write(to: Self.snapshotDirectory.appendingPathComponent("floating-hide-\(side)-\(name).png"))
        }
        print("FLOATING-HIDE pixels side=\(onRight ? "right" : "left") t=\(midSample.t) x=\(midSample.x) columns=\(midColumns.count) range=\(midColumns.min() ?? -1)...\(midColumns.max() ?? -1)")
        XCTAssertGreaterThanOrEqual(midColumns.count, 20, "sidebar ink is in the window mid-hide (t \(midSample.t), \(midColumns.count) columns differ from the hidden state)")
        let shadow = AereTheme.shadowOffset
        if onRight {
            let inner = CGFloat(midColumns.min() ?? Int(root.bounds.width))
            XCTAssertEqual(inner, midSample.x, accuracy: 16, "the ink's inner edge is the sampled sidebar edge")
            XCTAssertGreaterThan(inner, shownX + 20, "mid-hide the ink is not at the shown place")
            XCTAssertLessThan(inner, root.bounds.width - 20, "mid-hide the ink is still well inside the window")
        } else {
            let inner = CGFloat(midColumns.max() ?? 0)
            XCTAssertEqual(inner, midSample.x + width + shadow, accuracy: 16, "the ink's inner edge is the sampled sidebar edge (+ shadow)")
            XCTAssertLessThan(inner, shownX + width + shadow - 20, "mid-hide the ink is not at the shown place")
            XCTAssertGreaterThan(inner, 20, "mid-hide the ink is still well inside the window")
        }

        let ended = await waitUntil(timeout: 3) { root.slidesInFlight == 0 }
        XCTAssertTrue(ended)
        XCTAssertTrue(root.sidebar.isHidden && root.header.isHidden && root.floatingShadow.isHidden, "hidden once it has left")
        XCTAssertEqual(root.sidebar.frame.minX, hiddenX, accuracy: 0.5, "past the edge")
        XCTAssertEqual(root.lastSlideAnimated, true)
        let endBitmap = try XCTUnwrap(layerTreeBitmap(root))
        let endColumns = differingColumns(endBitmap, reference, onRight: onRight, in: root)
        XCTAssertLessThanOrEqual(endColumns.count, 4, "no sidebar ink is left in the window (\(endColumns.count) columns differ)")
        _ = window
    }

    func scenarioRevealIsSeenArriving() async throws {
        let (root, _) = try await collapsedForFloatingTests(onRight: false)
        let duration: TimeInterval = 1.2
        BrowserRootView.sidebarAnimationOverride = duration
        let shownX = root.floatingSidebarFrame.minX, hiddenX = shownX - floatingAway(root)
        movePointer(to: edgePoint(root), in: root)
        let start = CACurrentMediaTime()
        XCTAssertTrue(root.isSidebarRevealed)
        var samples: [(t: Double, x: CGFloat)] = []
        while root.slidesInFlight > 0, CACurrentMediaTime() - start < duration + 1 {
            XCTAssertFalse(root.sidebar.isHidden || root.header.isHidden || root.floatingShadow.isHidden, "visible while it slides in")
            samples.append(((CACurrentMediaTime() - start) / duration, onScreenSidebarMinX(root)))
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertGreaterThanOrEqual(samples.count, 8)
        for (a, b) in zip(samples, samples.dropFirst()) { XCTAssertGreaterThanOrEqual(b.x, a.x - 0.5, "moves only inward") }
        let half = try XCTUnwrap(samples.min { abs($0.t - 0.5) < abs($1.t - 0.5) })
        XCTAssertGreaterThan(half.x, hiddenX + 5, "between at half time (\(half.x))")
        XCTAssertLessThan(half.x, shownX + 0.5)
        XCTAssertEqual(root.sidebar.frame.minX, shownX, accuracy: 0.5, "lands in place")
    }

    func scenarioReversalAtTheEdgeMidHide() async throws {
        let (root, _) = try await collapsedForFloatingTests(onRight: false)
        let duration: TimeInterval = 1.5
        try await revealThenStartHide(root, duration: duration)
        try await Task.sleep(for: .milliseconds(Int(duration * 0.4 * 1000)))
        let before = onScreenSidebarMinX(root)
        XCTAssertEqual(root.slidesInFlight, 1, "still sliding out at 40 %")
        movePointer(to: edgePoint(root), in: root)
        XCTAssertTrue(root.isSidebarRevealed, "the edge brings it back")
        let first = onScreenSidebarMinX(root)
        XCTAssertEqual(first, before, accuracy: 12, "it reverses from where it is: no jump (\(before) → \(first))")
        var last = first
        while root.slidesInFlight > 0 {
            XCTAssertFalse(root.sidebar.isHidden)
            let x = onScreenSidebarMinX(root)
            XCTAssertGreaterThanOrEqual(x, last - 0.5, "moves back in only")
            last = x
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(root.sidebar.frame.minX, root.floatingSidebarFrame.minX, accuracy: 0.5)
        XCTAssertFalse(root.sidebar.isHidden)
    }

    func scenarioPointerBackOverTheLeavingSidebar() async throws {
        let (root, _) = try await collapsedForFloatingTests(onRight: false)
        let duration: TimeInterval = 1.5
        try await revealThenStartHide(root, duration: duration)
        try await Task.sleep(for: .milliseconds(Int(duration * 0.3 * 1000)))
        let x = onScreenSidebarMinX(root)
        let right = x + root.floatingSidebarFrame.width
        XCTAssertGreaterThan(right, 60, "a good part of it is still on screen at 30 % (right edge \(right))")
        // Onto the part still on screen, well inside the window (not the edge strip).
        movePointer(to: NSPoint(x: max(20, right - 30), y: root.bounds.midY), in: root)
        XCTAssertTrue(root.isSidebarRevealed, "pointing at the sidebar while it leaves brings it back")
        let back = await waitUntil(timeout: duration + 2) { root.slidesInFlight == 0 }
        XCTAssertTrue(back)
        XCTAssertEqual(root.sidebar.frame.minX, root.floatingSidebarFrame.minX, accuracy: 0.5)
        XCTAssertFalse(root.sidebar.isHidden)
    }

    func scenarioShortcutMidHideExpandsFromWhereItIs() async throws {
        let (root, window) = try await collapsedForFloatingTests(onRight: false)
        let duration: TimeInterval = 1.5
        try await revealThenStartHide(root, duration: duration)
        try await Task.sleep(for: .milliseconds(Int(duration * 0.3 * 1000)))
        BrowserRootView.holdsTransitionClock = true
        let before = onScreenSidebarMinX(root)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        let running = await waitUntil(timeout: 5) { root.transitionIsRunning }
        XCTAssertTrue(running, "⌘S starts the expand")
        XCTAssertFalse(root.isSidebarCollapsed)
        XCTAssertEqual(root.slidesInFlight, 0, "the slide ended: the expand took over")
        XCTAssertFalse(root.sidebar.isHidden)
        let first = onScreenSidebarMinX(root)
        XCTAssertEqual(first, before, accuracy: 12, "the expand starts from where the slide had the sidebar (\(before) → \(first))")
        var last = first
        for fraction in [0.25, 0.5, 0.75] {
            root.advanceTransition(toFraction: CGFloat(fraction))
            let x = onScreenSidebarMinX(root)
            XCTAssertGreaterThanOrEqual(x, last - 0.5, "moves in only (\(fraction))")
            last = x
        }
        root.advanceTransition(toFraction: 1)
        XCTAssertFalse(root.isTransitioning)
        XCTAssertEqual(root.sidebar.frame.minX, BrowserRootView.bezelThickness, accuracy: 0.5, "docked")
        XCTAssertFalse(root.sidebar.isHidden)
        XCTAssertEqual(root.slidesInFlight, 0)
    }

    func scenarioFloatingReduceMotionIsInstant() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = nil
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertTrue(root.isSidebarCollapsed)
        root.layoutSubtreeIfNeeded()
        BrowserRootView.sidebarAnimationOverride = 1.2
        movePointer(to: edgePoint(root), in: root)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertEqual(root.slidesInFlight, 0, "no slide under Reduce Motion")
        XCTAssertEqual(root.lastSlideAnimated, false)
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "in place at once")
        XCTAssertFalse(root.sidebar.isHidden)
        movePointer(to: pagePoint(root), in: root)
        let hidden = await waitUntil(timeout: FloatingSidebarController.hideDelay + 2) { !root.isSidebarRevealed }
        XCTAssertTrue(hidden)
        XCTAssertEqual(root.slidesInFlight, 0)
        XCTAssertTrue(root.sidebar.isHidden, "gone at once")
        XCTAssertEqual(root.lastSlideAnimated, false)
        // (#886) The real frame, not only the flags: past the edge at once.
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.sidebar.frame.minX, root.floatingSidebarFrame.minX - floatingAway(root), accuracy: 0.5, "past the edge at once")
    }

    /// (#886) The instant path (bare test host: no `sidebarAnimationOverride`, the real app's hidden / occluded window) moves
    /// the real frame at once, both ways, through the real pointer path and hide timer.
    func scenarioFloatingInstantPathMovesTheRealFrame() async throws {
        let (root, _) = try await collapsedForFloatingTests(onRight: false)
        XCTAssertNil(BrowserRootView.sidebarAnimationOverride)
        movePointer(to: edgePoint(root), in: root)
        XCTAssertTrue(root.isSidebarRevealed)
        XCTAssertFalse(root.isFloatingSlideActive, "no slide under the bare test host")
        XCTAssertEqual(root.lastSlideAnimated, false)
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "in place at once (no layout pass asked for)")
        XCTAssertFalse(root.sidebar.isHidden || root.header.isHidden || root.floatingShadow.isHidden)
        movePointer(to: pagePoint(root), in: root)
        let hidden = await waitUntil(timeout: FloatingSidebarController.hideDelay + 2) { !root.isSidebarRevealed }
        XCTAssertTrue(hidden)
        XCTAssertFalse(root.isFloatingSlideActive)
        XCTAssertEqual(root.sidebar.frame.minX, root.floatingSidebarFrame.minX - floatingAway(root), accuracy: 0.5, "past the edge at once")
        XCTAssertTrue(root.sidebar.isHidden)
    }

    // MARK: QA scenarios

    /// Everything at rest for the root's own `isSidebarRevealed`: no slide, no link, frames where the flag says.
    func assertFloatingConsistent(_ root: BrowserRootView, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(root.slidesInFlight, 0, "\(label): no slide in flight", file: file, line: line)
        XCTAssertFalse(root.isFloatingSlideActive, "\(label): no slide object", file: file, line: line)
        XCTAssertFalse(root.hasFloatingSlideClock, "\(label): no display link", file: file, line: line)
        root.layoutSubtreeIfNeeded()
        if root.isSidebarRevealed {
            XCTAssertEqual(root.floatingShownFraction, 1, accuracy: 0.0001, "\(label): fully in", file: file, line: line)
            XCTAssertFalse(root.sidebar.isHidden || root.header.isHidden, "\(label): visible", file: file, line: line)
            XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "\(label): in place", file: file, line: line)
        } else {
            XCTAssertEqual(root.floatingShownFraction, 0, accuracy: 0.0001, "\(label): fully out", file: file, line: line)
            XCTAssertTrue(root.sidebar.isHidden && root.header.isHidden && root.floatingShadow.isHidden, "\(label): hidden", file: file, line: line)
            XCTAssertTrue(root.sidebar.frame.intersection(root.bounds).isEmpty, "\(label): past the edge (\(root.sidebar.frame))", file: file, line: line)
        }
    }

    func scenarioHeldClockReversals() async throws {
        for onRight in [false, true] {
            let (root, _) = try await collapsedForFloatingTests(onRight: onRight)
            BrowserRootView.holdsFloatingSlideClock = true
            BrowserRootView.sidebarAnimationOverride = 1.0
            movePointer(to: edgePoint(root), in: root)
            XCTAssertTrue(root.isFloatingSlideActive, "the reveal is held")
            XCTAssertFalse(root.hasFloatingSlideClock, "the test clock holds it: no display link")
            root.advanceFloatingSlide(toFraction: 1)
            assertFloatingConsistent(root, "revealed (right \(onRight))")
            // Hide, then reverse at arbitrary fractions, both ways.
            root.setSidebarRevealed(false)
            XCTAssertTrue(root.isFloatingSlideActive)
            for fraction in [0.01, 0.5, 0.99, 0.0] as [CGFloat] {
                root.advanceFloatingSlide(toFraction: fraction)
                let x = root.sidebar.frame.minX, shown = root.floatingShownFraction
                root.setSidebarRevealed(root.isSidebarRevealed == false)
                XCTAssertEqual(root.sidebar.frame.minX, x, accuracy: 0.51, "reversal at \(fraction) starts where it is (right \(onRight))")
                XCTAssertEqual(root.floatingShownFraction, shown, accuracy: 0.0011)
                XCTAssertTrue(root.isFloatingSlideActive || abs(shown - (root.isSidebarRevealed ? 1 : 0)) < 0.002)
                XCTAssertFalse(root.sidebar.isHidden, "visible while it moves (\(fraction))")
                XCTAssertEqual(root.slidesInFlight, root.isFloatingSlideActive ? 1 : 0)
                // Moves the right way from there.
                let before = root.floatingShownFraction
                root.advanceFloatingSlide(toFraction: 0.5)
                if root.isFloatingSlideActive {
                    if root.isSidebarRevealed { XCTAssertGreaterThanOrEqual(root.floatingShownFraction, before - 0.0001, "moves in") }
                    else { XCTAssertLessThanOrEqual(root.floatingShownFraction, before + 0.0001, "moves out") }
                }
            }
            // Land exactly, whichever direction it ended up going.
            root.advanceFloatingSlide(toFraction: 1)
            assertFloatingConsistent(root, "landed (right \(onRight))")
            XCTAssertEqual(root.slidesInFlight, 0)
            if !root.isSidebarRevealed {
                XCTAssertEqual(root.sidebar.frame.minX, root.floatingSidebarFrame.minX + (onRight ? 1 : -1) * floatingAway(root), accuracy: 0.51)
            }
            BrowserRootView.holdsFloatingSlideClock = false
        }
    }

    func scenarioRapidPointerRepeats() async throws {
        let (root, _) = try await collapsedForFloatingTests(onRight: false)
        BrowserRootView.sidebarAnimationOverride = 0.4
        // A full slide is ~264 pt in 0.13-0.4 s: between samples 10 ms apart it moves ~60 pt at worst, never a pop of the whole
        // width. On a busy Mac samples are further apart, and a slide may move all the way between two: those say nothing.
        var last: (x: CGFloat, at: Double)?
        var worstJump: CGFloat = 0
        var judged = 0
        func sample() {
            let x = onScreenSidebarMinX(root), now = CACurrentMediaTime()
            if let last, now - last.at < 0.02 {
                worstJump = max(worstJump, abs(x - last.x))
                judged += 1
            }
            last = (x, now)
            XCTAssertLessThanOrEqual(root.slidesInFlight, 1)
        }
        let waits: [Int] = [20, 60, 140, 260, 380, 30, 90]
        for round in 0..<14 {
            movePointer(to: edgePoint(root), in: root)
            for _ in 0..<(waits[round % waits.count] / 10) { sample(); try await Task.sleep(for: .milliseconds(10)) }
            movePointer(to: pagePoint(root), in: root)
            for _ in 0..<(waits[(round + 3) % waits.count] / 10) { sample(); try await Task.sleep(for: .milliseconds(10)) }
        }
        print("FLOATING-HIDE rapid worst jump between \(judged) samples under 20 ms apart: \(worstJump) pt")
        if judged > 10 { XCTAssertLessThan(worstJump, 150, "no pop") }  // (fewer: the Mac was too busy to say)
        // End on the page and let the controller finish.
        movePointer(to: pagePoint(root), in: root)
        let settled = await waitUntil(timeout: 4) { root.slidesInFlight == 0 && !root.floating.isHidePending && !root.isSidebarRevealed }
        XCTAssertTrue(settled, "ends hidden (revealed \(root.isSidebarRevealed), pending \(root.floating.isHidePending), slides \(root.slidesInFlight))")
        assertFloatingConsistent(root, "after rapid repeats")
        // And once more on the edge: revealed and consistent.
        movePointer(to: edgePoint(root), in: root)
        let revealed = await waitUntil(timeout: 4) { root.slidesInFlight == 0 }
        XCTAssertTrue(revealed)
        XCTAssertTrue(root.isSidebarRevealed)
        assertFloatingConsistent(root, "revealed after rapid repeats")
    }

    func scenarioInterruptionMidHide(_ kind: String) async throws {
        let (root, window) = try await collapsedForFloatingTests(onRight: false)
        let browser = try browser
        let duration: TimeInterval = 1.0
        try await revealThenStartHide(root, duration: duration)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(root.slidesInFlight, 1, "mid-hide")
        var expectRevealed = false
        switch kind {
        case "resize":
            window.setContentSize(NSSize(width: 900, height: 600))
            window.setContentSize(NSSize(width: 1300, height: 820))
        case "narrow":
            window.setContentSize(NSSize(width: 520, height: 600))
        case "width":
            root.sidebarWidth = 320
        case "side":
            AereSettings.shared.setSidebarOnRight(true)
            XCTAssertTrue(root.isSidebarOnRight)
        case "overlay anchor":
            // A sidebar-anchored card opening (profile switcher, archive…) keeps it: it comes back from where it is.
            let before = onScreenSidebarMinX(root)
            _ = browser.anchor(for: root.sidebar)
            XCTAssertTrue(root.isSidebarRevealed, "the anchored card brings it back")
            XCTAssertEqual(onScreenSidebarMinX(root), before, accuracy: 12, "from where it is")
            expectRevealed = true
        case "history card":
            browser.showHistory()
            XCTAssertNotNil(root.overlay)
        case "⌘S twice":
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
            XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
            BrowserRootView.holdsTransitionClock = false
            _ = await waitUntil(timeout: 4) { !root.isTransitioning && root.slidesInFlight == 0 }
            XCTAssertTrue(root.isSidebarCollapsed, "expand then collapse again = collapsed")
            XCTAssertEqual(root.slidesInFlight, 0)
            XCTAssertFalse(root.hasFloatingSlideClock)
            await settle(0.1)
            XCTAssertEqual(root.sidebar.isHidden, !root.isSidebarRevealed)
            XCTAssertTrue(root.floatingShownFraction == 0 || root.isSidebarRevealed)
            return
        case "window hidden":
            window.orderOut(nil)
        case "window closed":
            window.close()
            await settle(duration + 0.5)
            XCTAssertEqual(root.slidesInFlight, 0)
            XCTAssertFalse(root.hasFloatingSlideClock, "no display link after the window closed")
            XCTAssertFalse(root.isFloatingSlideActive)
            return
        default: XCTFail("unknown kind")
        }
        let ended = await waitUntil(timeout: duration + 2) { root.slidesInFlight == 0 }
        XCTAssertTrue(ended, "\(kind): the slide ends (\(root.slidesInFlight))")
        await settle(FloatingSidebarController.hideDelay + 0.3)
        XCTAssertEqual(root.isSidebarRevealed, expectRevealed, "\(kind): revealed flag")
        if kind == "history card" { root.dismissOverlay() }
        assertFloatingConsistent(root, kind)
        if kind == "overlay anchor" {
            XCTAssertTrue(root.isSidebarRevealed, "it stays while the card is up")
            root.floating.overlayDidDismiss()
            let gone = await waitUntil(timeout: FloatingSidebarController.hideDelay + duration + 2) { !root.isSidebarRevealed && root.slidesInFlight == 0 }
            XCTAssertTrue(gone, "and goes after it closes")
            assertFloatingConsistent(root, "after the card closed")
        }
        if kind == "narrow" {
            XCTAssertLessThanOrEqual(root.effectiveSidebarWidth, root.bounds.width)
        }
    }

    func scenarioClickOnTheLeavingSidebar() async throws {
        let (root, window) = try await collapsedForFloatingTests(onRight: false)
        let browser = try browser
        let duration: TimeInterval = 1.5
        try await revealThenStartHide(root, duration: duration)
        try await Task.sleep(for: .milliseconds(Int(duration * 0.3 * 1000)))
        let right = onScreenSidebarMinX(root) + root.floatingSidebarFrame.width
        XCTAssertGreaterThan(right, 60)
        let point = NSPoint(x: max(20, right - 30), y: root.bounds.midY)
        let inWindow = root.convert(point, to: nil)
        let hit = window.contentView?.hitTest(root.convert(point, to: window.contentView?.superview))
        XCTAssertNotNil(hit)
        XCTAssertTrue(hit?.isDescendant(of: root.sidebar) == true, "a point on the leaving sidebar hits the sidebar, not the page (\(String(describing: hit)))")
        // A real pointer arrives with moves before the press (that is what brings it back); the press itself reaches the sidebar.
        movePointer(to: point, in: root)
        XCTAssertTrue(root.isSidebarRevealed, "the pointer arriving brings it back")
        let pageRequests = browser.selectedTab?.state.url
        driver.clickInWindow(at: inWindow, in: window)
        XCTAssertEqual(browser.selectedTab?.state.url, pageRequests, "the press did not reach the page")
        XCTAssertTrue(root.isSidebarRevealed, "pressing on it keeps it")
        let landed = await waitUntil(timeout: duration + 2) { root.slidesInFlight == 0 }
        XCTAssertTrue(landed)
        await settle(FloatingSidebarController.hideDelay + 0.3)
        XCTAssertTrue(root.isSidebarRevealed, "it stays while the pointer rests on it")
        assertFloatingConsistent(root, "after the click")
    }

    // MARK: Helpers

    /// A fresh window, collapsed with ⌘S (instant: no override yet), sidebar on the chosen side.
    func collapsedForFloatingTests(onRight: Bool) async throws -> (BrowserRootView, NSWindow) {
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.sidebarAnimationOverride = nil
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        window.setContentSize(NSSize(width: 1200, height: 800))
        AereSettings.shared.setSidebarOnRight(onRight)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.isSidebarOnRight, onRight)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, keyCode: 1, in: window))
        XCTAssertTrue(root.isSidebarCollapsed, "⌘S collapses")
        XCTAssertFalse(root.isTransitioning)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(root.sidebar.isHidden)
        try await Task.sleep(for: .milliseconds(150))
        return (root, window)
    }

    /// Reveals at the edge (lands; a short slide, the reveal itself is `scenarioRevealIsSeenArriving`'s), then leaves onto
    /// the page and waits for the controller's hide timer to start the hide, which takes `duration`.
    func revealThenStartHide(_ root: BrowserRootView, duration: TimeInterval) async throws {
        BrowserRootView.sidebarAnimationOverride = 0.15
        movePointer(to: edgePoint(root), in: root)
        let landed = await waitUntil(timeout: duration + 2) { root.slidesInFlight == 0 && root.isSidebarRevealed }
        XCTAssertTrue(landed, "revealed")
        BrowserRootView.sidebarAnimationOverride = duration
        movePointer(to: pagePoint(root), in: root)
        let fired = await waitUntil(timeout: FloatingSidebarController.hideDelay + 2, pollIntervalMilliseconds: 5) { !root.isSidebarRevealed }
        XCTAssertTrue(fired, "the hide timer fires")
        XCTAssertEqual(root.slidesInFlight, 1, "the hide slides")
    }

    func edgePoint(_ root: BrowserRootView) -> NSPoint {
        NSPoint(x: root.isSidebarOnRight ? root.bounds.width - 3 : 3, y: root.bounds.midY)
    }

    func pagePoint(_ root: BrowserRootView) -> NSPoint {
        NSPoint(x: root.isSidebarOnRight ? root.bounds.width * 0.3 : root.bounds.width * 0.7, y: root.bounds.midY)
    }

    /// How far past its place the hidden floating sidebar waits.
    func floatingAway(_ root: BrowserRootView) -> CGFloat {
        root.floatingSidebarFrame.width + AereTheme.shadowOffset + BrowserRootView.bezelThickness + 8
    }

    /// The sidebar's left edge as composited, in root coordinates: the presentation layer's frame (position, bounds and
    /// any transform as they are on screen at this moment), else the view's frame.
    func onScreenSidebarMinX(_ root: BrowserRootView) -> CGFloat {
        if let layer = root.sidebar.layer, let presentation = layer.presentation(), layer.superlayer === root.layer {
            return presentation.frame.minX
        }
        return root.sidebar.frame.minX
    }

    func visibleWidth(minX: CGFloat, width: CGFloat, in root: BrowserRootView) -> CGFloat {
        max(0, min(minX + width, root.bounds.width) - max(minX, 0))
    }

    /// The root view's layer tree as composited now (presentation values, so a layer animation counts), rendered at 1×.
    func layerTreeBitmap(_ root: BrowserRootView) -> NSBitmapImageRep? {
        guard let layer = root.layer else { return nil }
        let source = layer.presentation() ?? layer
        let width = Int(root.bounds.width), height = Int(root.bounds.height)
        guard width > 0, height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
        source.render(in: context)
        return rep
    }

    /// x columns (root points) in the sidebar's band of the window where at least 3 % of the pixels differ clearly.
    func differingColumns(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, onRight: Bool, in root: BrowserRootView) -> [Int] {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let da = a.bitmapData, let db = b.bitmapData else { return [] }
        let width = a.pixelsWide, height = a.pixelsHigh
        // Only the band the sidebar travels through (its shown place + shadow, from the window's edge): the start page's
        // animated mark in the middle of the card must not count.
        let band = Int((root.floatingSidebarFrame.width + BrowserRootView.outerEdge + AereTheme.shadowOffset + 8).rounded(.up))
        let range = onRight ? max(0, width - band)..<width : 0..<min(width, band)
        var columns: [Int] = []
        for x in range {
            var differing = 0, total = 0
            for y in stride(from: 0, to: height, by: 2) {
                let ia = y * a.bytesPerRow + x * 4, ib = y * b.bytesPerRow + x * 4
                let delta = abs(Int(da[ia]) - Int(db[ib])) + abs(Int(da[ia + 1]) - Int(db[ib + 1])) + abs(Int(da[ia + 2]) - Int(db[ib + 2]))
                total += 1
                if delta > 60 { differing += 1 }
            }
            if differing * 100 >= total * 3 { columns.append(x) }
        }
        return columns
    }
}
