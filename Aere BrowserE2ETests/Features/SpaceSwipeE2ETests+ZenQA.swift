@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import WebKit
import XCTest

/// Moved from AdversarialZenSwipeQAE2ETests (Suite/AdversarialZenSwipeQAE2ETests.swift); its tests are scenarios of SpaceSwipeE2ETests.
/// (original class comment)
/// (QA of #620-#625, lessons #626-#634) The Zen-style Space swipe on shapes of input a real trackpad makes and the
/// recorded sequences of `ZenSpaceSwipeE2ETests` don't: a `mayBegin` with zero deltas, a `began` with zero deltas,
/// events whose position is over each kind of sidebar subview, a list that is scrolled, a floating sidebar, the
/// preview of a slide that is still settling, and what the claiming event costs (the preview, the woken page).
/// Real `NSEvent`s through `window.sendEvent`; fixture server only.
@MainActor
extension SpaceSwipeE2ETests {
    private enum CGPhase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128 }



    // MARK: Helpers


    /// One scroll-wheel event through the window, `t` seconds after the test's clock base.
    @discardableResult
    private func send(_ window: NSWindow, at point: NSPoint, dx: Double = 0, dy: Double = 0, _ phase: CGPhase,
                      t: Double, momentum: Int64 = 0) -> Bool {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()),
                               wheel2: Int32(dx.rounded()), wheel3: 0) else { XCTFail("event"); return false }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clockBase + UInt64(t * 1_000_000_000)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy.rounded()))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx.rounded()))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        guard let event = NSEvent(cgEvent: cg) else { XCTFail("NSEvent"); return false }
        window.sendEvent(event)
        return true
    }

    /// What a real two-finger swipe starts like: `mayBegin` (zero), `began` (zero), then `changed` events of
    /// `step` points at 120 Hz with a little vertical drift, `steps` of them. Returns the time after the last one.
    @discardableResult
    private func realisticStart(_ window: NSWindow, at point: NSPoint, step: Double = -3, steps: Int = 20,
                                from t0: Double = 0) -> Double {
        var t = t0
        send(window, at: point, .mayBegin, t: t)
        t += 0.016
        send(window, at: point, .began, t: t)
        for index in 0..<steps {
            t += 1.0 / 120
            send(window, at: point, dx: step, dy: index < 3 ? 2 : 0, .changed, t: t)
        }
        return t
    }

    private func finishGesture(_ window: NSWindow, at point: NSPoint, t: Double) {
        send(window, at: point, .ended, t: t + 0.008)
    }

    private func centre(of view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

    private func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint { centre(of: browser.rootView.sidebar) }

    private func launch() -> NSWindow { relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"]) }

    private func threeSpaces(pinned: Int = 0, today: Int = 0) throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        let spaces = workspace.spaces
        for (index, space) in spaces.prefix(3).enumerated() {
            let first = workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())-\(index)"), in: space, load: false)
            workspace.setSelectedItem(first.id, in: space)
            for k in 0..<pinned {
                let item = workspace.openTab(url: URL(string: "https://example.com/p\(index)-\(k)"), in: space, load: false)
                workspace.pin(item.id)
            }
            for k in 0..<today { _ = workspace.openTab(url: URL(string: "https://example.com/t\(index)-\(k)"), in: space, load: false) }
        }
        browser.switchToSpace(spaces[0].id)
        return (browser, workspace.spaces)
    }

    private func assertClear(_ browser: BrowserWindowController, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(browser.spaceSlide.mode, .idle, what, file: file, line: line)
        XCTAssertNil(browser.spaceSlide.preview, what, file: file, line: line)
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0, what, file: file, line: line)
        XCTAssertFalse(browser.spaceSwipe.isTracking, what, file: file, line: line)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview, what, file: file, line: line)
    }

    // MARK: 1. Where a real swipe can start

    /// A real gesture's first event is a `mayBegin` with zero deltas and the `began` may carry nothing either. The
    /// start region is decided from `began`'s position; `mayBegin` is never consumed and never decides.
    func scenarioMayBeginThenAZeroDeltaBeganStillStartsASwipeOverTheSidebar() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let point = sidebarPoint(browser)
        let claimed = browser.spaceSwipe.claimedEvents
        XCTAssertFalse(send(window, at: point, .mayBegin, t: 0) && browser.spaceSwipe.claimedEvents != claimed, "mayBegin is not a swipe event")
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed)
        XCTAssertEqual(browser.spaceSlide.mode, .idle, "mayBegin changes nothing")
        let t = realisticStart(window, at: point, step: -4, steps: 40, from: 0.05)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "claimed after a few points of real movement")
        XCTAssertNotNil(browser.spaceSlide.preview)
        finishGesture(window, at: point, t: t)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear(browser, "zero-delta start")
        // A mayBegin over the page followed by a began over the sidebar (the pointer moved between the two): the
        // began decides.
        let page = centre(of: browser.rootView.container)
        send(window, at: page, .mayBegin, t: 1)
        let t2 = realisticStart(window, at: point, step: -4, steps: 40, from: 1.05)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "decided by the began event's position")
        finishGesture(window, at: point, t: t2)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
    }

    /// Every kind of thing under the pointer at the start: the window sees the event first, so none of them matters.
    func scenarioASwipeStartsOverEveryKindOfSidebarSubview() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces(pinned: 3, today: 4)
        let workspace = try workspace
        let folder = workspace.newFolder(in: spaces[0])
        _ = folder
        browser.reloadSidebar()
        window.layoutIfNeeded()
        let sidebar = browser.rootView.sidebar
        var places: [(String, NSView)] = [
            ("address pill", sidebar.addressPill), ("favorites grid", sidebar.favoritesGrid),
            ("space dots row", sidebar.spaceDots.first ?? sidebar), ("new tab button", sidebar.newTabButton),
            ("scroll view", sidebar.scrollView), ("header", browser.rootView.header),
            ("profile selector", sidebar.profileSelector), ("downloads button", sidebar.downloadsButton),
        ]
        if let row = sidebar.rows.first { places.append(("a tab row", row)) }
        if let pinned = sidebar.pinnedRows.first { places.append(("a pinned row", pinned)) }
        places.append(("mini-player", sidebar.mediaControls))
        var tried = 0
        for (name, view) in places {
            guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 4, view.bounds.height > 4 else { continue }
            let point = centre(of: view)
            guard sidebar.frame.contains(browser.rootView.convert(point, from: nil)) else { continue }
            tried += 1
            clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let t = realisticStart(window, at: point, step: -4, steps: 40)
            XCTAssertTrue(browser.spaceSwipe.isTracking, "a swipe starting over the \(name) is claimed")
            finishGesture(window, at: point, t: t)
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "…and switches (\(name))")
            assertClear(browser, name)
            browser.switchToSpace(spaces[0].id)
        }
        XCTAssertGreaterThanOrEqual(tried, 6, "several regions were really visible and tried")
    }

    /// The list scrolled down, a long list, and the sidebar on the right.
    func scenarioAScrolledLongListAndTheRightHandSidebarStillSwipe() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces(pinned: 12, today: 40)
        browser.reloadSidebar()
        window.layoutIfNeeded()
        let sidebar = browser.rootView.sidebar
        let clip = sidebar.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 300))
        sidebar.scrollView.reflectScrolledClipView(clip)
        XCTAssertGreaterThan(clip.bounds.origin.y, 100, "the list is scrolled")
        let point = centre(of: sidebar.scrollView)
        let t = realisticStart(window, at: point, step: -4, steps: 40)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        finishGesture(window, at: point, t: t)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        AereSettings.shared.setSidebarOnRight(true)
        defer { AereSettings.shared.setSidebarOnRight(false) }
        window.layoutIfNeeded()
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let p2 = centre(of: browser.rootView.sidebar.scrollView)
        let t2 = realisticStart(window, at: p2, step: 4, steps: 40)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "right-hand sidebar, fingers right = previous Space")
        finishGesture(window, at: p2, t: t2)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear(browser, "right-hand")
    }

    /// The collapsed sidebar: nothing to start from while hidden; once revealed (the pointer at the edge) a swipe on
    /// it works, and the floating sidebar stays while the slide runs and after it lands.
    func scenarioSwipeOnTheFloatingSidebarKeepsItRevealed() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let root = browser.rootView
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        let hidden = NSPoint(x: 40, y: window.frame.height / 2)
        let before = browser.spaceSwipe.claimedEvents
        realisticStart(window, at: hidden, step: -4, steps: 30)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, before, "nothing under the pointer while the sidebar is away")
        root.setSidebarRevealed(true)
        window.layoutIfNeeded()
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let point = sidebarPoint(browser)
        let t = realisticStart(window, at: point, step: -4, steps: 40)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        XCTAssertTrue(root.isSidebarRevealed, "still revealed mid-swipe")
        XCTAssertFalse(browser.rootView.floating.isHidePending, "no hide scheduled while the fingers are on it")
        finishGesture(window, at: point, t: t)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertTrue(root.isSidebarRevealed, "revealed after landing")
        assertClear(browser, "floating")
    }

    // MARK: 2. A new swipe over a slide that is still settling

    func scenarioANewSwipeOverASettlingSlideLandsItAndStartsFromRest() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let slide = browser.spaceSlide
        for fraction in [0.1, 0.5, 0.9] as [CGFloat] {
            browser.switchToSpace(spaces[0].id)
            clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let point = sidebarPoint(browser)
            var t = realisticStart(window, at: point, step: -6, steps: 40)
            finishGesture(window, at: point, t: t)
            XCTAssertEqual(slide.mode, .settling, "released past the commit distance")
            slide.advance(toFraction: fraction)
            // The fingers come down on the preview sidebar sliding in (same x as the real one) and push the other way.
            let previewPoint = slide.preview.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) } ?? point
            t += 0.5
            let claimedBefore = browser.spaceSwipe.claimedEvents
            let t2 = realisticStart(window, at: previewPoint, step: -6, steps: 40, from: t)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "the settling slide landed first (fraction \(fraction))")
            XCTAssertTrue(browser.spaceSwipe.isTracking, "and the new swipe was claimed from rest (fraction \(fraction))")
            XCTAssertGreaterThan(browser.spaceSwipe.claimedEvents, claimedBefore)
            finishGesture(window, at: previewPoint, t: t2)
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "two swipes, two Spaces (fraction \(fraction))")
            assertClear(browser, "after two (fraction \(fraction))")
        }
    }

    // MARK: 3. What the claiming event costs

    /// The first claimed event builds the next Space's preview (sidebar rows, colour overlays) and, with warming on,
    /// wakes its page and puts it in the card. Timed with 30 pinned tabs and 30 Today tabs in the target Space.
    func scenarioMetricClaimEventCostWithThirtyPinnedTabs() async throws {
        func measure(_ label: String, warming: Bool, prewarmed: Bool = false) async throws {
            SpaceWarming.enabledUnderTests = warming
            let window = launch()
            let (browser, spaces) = try threeSpaces(pinned: 30, today: 30)
            browser.reloadSidebar()
            window.layoutIfNeeded()
            if prewarmed {
                browser.warmNeighboursNow()
                _ = await waitUntil(timeout: 5) { browser.neighbourWarmIDs.allSatisfy { browser.workspace.items[$0]?.tab?.isLoaded == true } }
                try await Task.sleep(for: .milliseconds(300))
            }
            let point = sidebarPoint(browser)
            clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            var times: [Double] = []
            var claimHook = 0.0, progressHook = 0.0
            let originalClaim = browser.spaceSwipe.onClaim, originalProgress = browser.spaceSwipe.onProgress
            browser.spaceSwipe.onClaim = { direction in
                let start = DispatchTime.now().uptimeNanoseconds
                originalClaim?(direction)
                claimHook += Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
            browser.spaceSwipe.onProgress = { progress in
                let start = DispatchTime.now().uptimeNanoseconds
                originalProgress?(progress)
                if progressHook == 0 { progressHook = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
            }
            var t = 0.0
            func timed(_ body: () -> Void) {
                let start = DispatchTime.now().uptimeNanoseconds
                body()
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            timed { send(window, at: point, .mayBegin, t: t) }
            t += 0.016
            timed { send(window, at: point, .began, t: t) }
            var claimIndex = -1
            for index in 0..<10 {
                t += 1.0 / 120
                let wasTracking = browser.spaceSwipe.isTracking
                timed { send(window, at: point, dx: -4, .changed, t: t) }
                if !wasTracking, browser.spaceSwipe.isTracking { claimIndex = times.count - 1 }
                _ = index
            }
            XCTAssertGreaterThanOrEqual(claimIndex, 0, "claimed")
            let claim = claimIndex >= 0 ? times[claimIndex] : -1
            let others = times.enumerated().filter { $0.offset != claimIndex }.map(\.element)
            let median = others.sorted()[others.count / 2]
            print(String(format: "ZEN-SWIPE-QA-METRIC claim event %@: claim_ms=%.1f other_events_median_ms=%.2f (30 pinned + 30 today in the target, preview built at the claim) [onClaim hook %.1f ms, first onProgress (slide + preview) %.1f ms]", label, claim, median, claimHook, progressHook))
            XCTAssertLessThan(claim, 400, "\(label): the claiming event stays far below a visible stall")
            finishGesture(window, at: point, t: t)
            browser.spaceSlide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
            _ = try await Task.sleep(for: .milliseconds(100))
        }
        try await measure("warming off", warming: false)
        try await measure("warming on, target never woken", warming: true)
        try await measure("warming on, neighbour already warm", warming: true, prewarmed: true)
    }
}
