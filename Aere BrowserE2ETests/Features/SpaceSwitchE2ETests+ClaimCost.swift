@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest
import Darwin.malloc

/// Moved from SwipeClaimCostE2ETests (Suite/SwipeClaimCostE2ETests.swift); its tests are scenarios of SpaceSwitchE2ETests.
/// (original class comment)
/// (Claim cost follow-up, lessons #632-#634, #674) The scroll event that claims a two-finger Space swipe used to build
/// the next Space's preview (sidebar rows, two look overlays) on the spot: 28-52 ms of main thread in one event. The
/// previews of both neighbours are now built ahead of the gesture; this class times the claim with and without them,
/// checks a stock preview is never stale when shown, and counts what is built and when.
/// Real `NSEvent`s through `window.sendEvent`; fixture server only. Numbers are the XCTest host's (Debug, no GPU).
@MainActor
extension SpaceSwitchE2ETests {
    private enum CGPhase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8, mayBegin = 128 }



    // MARK: Helpers


    @discardableResult
    private func send(_ window: NSWindow, at point: NSPoint, dx: Double = 0, dy: Double = 0, _ phase: CGPhase, t: Double) -> Bool {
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
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        guard let event = NSEvent(cgEvent: cg) else { XCTFail("NSEvent"); return false }
        window.sendEvent(event)
        return true
    }

    private func launch() -> NSWindow { relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"]) }

    private func spaces(pinned: Int, today: Int) throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        for (index, space) in workspace.spaces.prefix(3).enumerated() {
            let first = workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())-\(index)"), in: space, load: false)
            workspace.setSelectedItem(first.id, in: space)
            for k in 0..<pinned {
                let item = workspace.openTab(url: URL(string: "https://example.com/p\(index)-\(k)"), in: space, load: false)
                workspace.pin(item.id)
            }
            for k in 0..<today { _ = workspace.openTab(url: URL(string: "https://example.com/t\(index)-\(k)"), in: space, load: false) }
        }
        browser.switchToSpace(workspace.spaces[0].id)
        browser.reloadSidebar()
        return (browser, workspace.spaces)
    }

    private func ms(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    /// A real swipe's start: `mayBegin`, `began`, then 4-point `changed` events; the milliseconds the claiming one took
    /// and the other events' median. Leaves the gesture open at the returned time.
    private func claim(_ window: NSWindow, _ browser: BrowserWindowController, steps: Int = 10) -> (claimMs: Double, medianMs: Double, t: Double) {
        let point = sidebarPoint(browser)
        clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0
        var others: [Double] = []
        others.append(ms { send(window, at: point, .mayBegin, t: t) })
        t += 0.016
        others.append(ms { send(window, at: point, .began, t: t) })
        var claimMs = -1.0
        for _ in 0..<steps {
            t += 1.0 / 120
            let wasTracking = browser.spaceSwipe.isTracking
            let took = ms { send(window, at: point, dx: -4, .changed, t: t) }
            if !wasTracking, browser.spaceSwipe.isTracking { claimMs = took } else { others.append(took) }
        }
        return (claimMs, others.sorted()[others.count / 2], t)
    }

    private func land(_ window: NSWindow, _ browser: BrowserWindowController, t: Double) {
        send(window, at: sidebarPoint(browser), .ended, t: t + 0.008)
        browser.spaceSlide.advance(toFraction: 1)
    }

    /// Every view of a preview with what a lookup or VoiceOver could read from it.
    private func dump(_ view: NSView, depth: Int = 0) -> [String] {
        var lines = ["\(depth) \(type(of: view)) id=\(view.accessibilityIdentifier()) label=\(view.accessibilityLabel() ?? "-") value=\(String(describing: view.accessibilityValue())) frame=\(depth == 0 ? "-" : "\(view.frame.integral)") hidden=\(view.isHidden)"]
        for sub in view.subviews { lines += dump(sub, depth: depth + 1) }
        return lines
    }

    /// Takes the stock for the next Space (preparing it first), changes something with `change`, claims a real swipe
    /// and checks what is shown is exactly what a fresh build of the same Space gives. Returns whether the stock was used.
    @discardableResult
    private func claimAfter(_ label: String, expectsStockUsed: Bool?, change: (BrowserWindowController) throws -> Void) throws -> Bool {
        let window = launch()
        let (browser, _) = try spaces(pinned: 8, today: 8)
        browser.spaceSlide.prepareNeighbours()
        XCTAssertNotNil(browser.spaceSlide.prepared[1], "\(label): a stock exists before the change")
        try change(browser)
        window.layoutIfNeeded()
        let result = claim(window, browser)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "\(label): claimed")
        guard let target = browser.spaceSlide.targetSpaceID.flatMap({ browser.workspace.space($0) }),
              let shown = browser.spaceSlide.preview, let inputs = browser.spaceSlide.previewInputs(for: target) else {
            XCTFail("\(label): a preview"); return false
        }
        let fresh = browser.spaceSlide.makePreview(for: target, inputs: inputs)
        // (2026-12-17) The shown preview also wears the target's chrome (the Group Tabs mark…), put on at the claim.
        fresh.ghost.applyChrome(browser.sidebarChrome(for: target, selected: inputs.selected),
                                updateCardLike: browser.rootView.sidebar.updateCard)
        SpaceSlideController.hideFromAccessibility(fresh.ghost.extensionsToolbar)
        fresh.ghost.layoutSubtreeIfNeeded()
        XCTAssertEqual(dump(shown), dump(fresh.ghost), "\(label): the preview shown is what a fresh build gives")
        XCTAssertEqual(browser.rootView.sidebar.lookOverlay?.look, fresh.sidebarOverlay.look, "\(label): sidebar look")
        XCTAssertEqual(browser.rootView.bezel.lookOverlay?.look, fresh.ringOverlay.look, "\(label): ring look")
        // (Round 3) A stock built for another position of the sidebar lies where the sidebar is now.
        XCTAssertEqual(browser.rootView.sidebar.lookOverlay?.canvas, fresh.sidebarOverlay.canvas, "\(label): sidebar look is aligned")
        XCTAssertEqual(browser.rootView.sidebar.lookOverlay?.phase, fresh.sidebarOverlay.phase, "\(label): sidebar look phase")
        XCTAssertEqual(browser.spaceSlide.previewRowCount, fresh.rowCount, "\(label): rows")
        let used = browser.spaceSlide.lastBuild.usedPrepared
        if let expectsStockUsed { XCTAssertEqual(used, expectsStockUsed, "\(label): stock used") }
        fresh.discard()
        land(window, browser, t: result.t)
        return used
    }

    // MARK: Cost

    /// Before / after: the claim event with the preview built at the claim (preparation off) and from the stock.
    func scenarioMetricClaimEventCostBeforeAndAfter() async throws {
        for (rows, pinned, today) in [(10, 5, 5), (60, 30, 30)] {
            for (label, prepare, warming) in [("before: built at the claim", false, false), ("after: stock", true, false),
                                              ("before + warm page", false, true), ("after + warm page", true, true)] {
                SpaceWarming.preparesPreviewsUnderTests = prepare
                SpaceWarming.enabledUnderTests = warming
                let window = launch()
                let (browser, spaces) = try self.spaces(pinned: pinned, today: today)
                window.layoutIfNeeded()
                if warming {
                    browser.warmNeighboursNow()
                    _ = await waitUntil(timeout: 5) { browser.neighbourWarmIDs.allSatisfy { browser.workspace.items[$0]?.tab?.isLoaded == true } }
                }
                if prepare { browser.spaceSlide.prepareNeighbours() }
                try await Task.sleep(for: .milliseconds(200))
                let result = claim(window, browser)
                let b = browser.spaceSlide.lastBuild
                print(String(format: "SWIPE-CLAIM-METRIC rows=%d %@: claim_ms=%.1f others_median_ms=%.2f [inputs %.1f, make %.1f, attach %.1f, page %.1f] usedPrepared=%@",
                             rows, label, result.claimMs, result.medianMs, b.inputs * 1000, b.make * 1000, b.attach * 1000, b.page * 1000,
                             b.usedPrepared ? "yes" : "no"))
                XCTAssertGreaterThan(result.claimMs, 0, "claimed")
                XCTAssertEqual(b.usedPrepared, prepare, "\(label)")
                if prepare && !warming {
                    XCTAssertLessThan(result.claimMs, 8, "\(label) rows=\(rows): the claim only shows what is ready")
                }
                land(window, browser, t: result.t)
                XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
                browser.spaceSlide.discardPrepared()
            }
        }
    }

    /// The claim when the neighbour's page is really loaded (fixture page) and goes into the card: where the time goes.
    func scenarioMetricClaimWithALoadedNeighbourPage() async throws {
        for (label, prepare) in [("before", false), ("after", true)] {
            SpaceWarming.preparesPreviewsUnderTests = prepare
            SpaceWarming.enabledUnderTests = true
            let window = launch()
            let (browser, spaces) = try self.spaces(pinned: 30, today: 30)
            let target = spaces[1]
            let item = browser.workspace.openTab(url: fixtureURL("/"), in: target, load: true)
            browser.workspace.setSelectedItem(item.id, in: target)
            let tab = try XCTUnwrap(browser.workspace.items[item.id]?.tab)
            let loaded = await waitForLoad(of: tab)
            XCTAssertTrue(loaded, "fixture page loaded")
            browser.warmNeighboursNow()
            if prepare { browser.spaceSlide.prepareNeighbours() }
            try await Task.sleep(for: .milliseconds(300))
            let result = claim(window, browser)
            let b = browser.spaceSlide.lastBuild
            print(String(format: "SWIPE-CLAIM-METRIC rows=60 loaded page %@: claim_ms=%.1f [inputs %.1f, make %.1f, attach %.1f, page %.1f] pagePreview=%@",
                         label, result.claimMs, b.inputs * 1000, b.make * 1000, b.attach * 1000, b.page * 1000,
                         browser.rootView.container.hasSpacePreview ? "yes" : "no"))
            XCTAssertTrue(browser.rootView.container.hasSpacePreview)
            if prepare { XCTAssertLessThan(result.claimMs, 14, "a stock plus a loaded page still fits in one 60 Hz frame (16.7 ms) with room") }
            land(window, browser, t: result.t)
            browser.spaceSlide.discardPrepared()
        }
    }

    // MARK: Staleness

    func scenarioStockIsUsedAndIdenticalWhenNothingChanged() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        XCTAssertTrue(try claimAfter("unchanged", expectsStockUsed: true) { _ in })
    }

    func scenarioStockNeverStaleAfterContentChanges() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        try claimAfter("tab opened in the target", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            let space = browser.swipeTarget(1)!
            _ = workspace.openTab(url: URL(string: "https://example.com/new"), in: space, load: false)
        }
        try claimAfter("tab closed in the target", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            let space = browser.swipeTarget(1)!
            if let item = workspace.todayItems(in: space).last { workspace.closeItem(item.id) }
        }
        try claimAfter("tab pinned in the target", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            let space = browser.swipeTarget(1)!
            if let item = workspace.todayItems(in: space).last { workspace.pin(item.id) }
        }
        try claimAfter("target selection changed", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            let space = browser.swipeTarget(1)!
            if let item = workspace.todayItems(in: space).first(where: { $0.id != space.selectedItemID }) { workspace.setSelectedItem(item.id, in: space) }
        }
        try claimAfter("folder made in the target", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            _ = workspace.newFolder(in: browser.swipeTarget(1)!, name: "Fresh")
        }
        try claimAfter("target renamed", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            let space = browser.swipeTarget(1)!
            try workspace.updateSpace(space.id, name: "Renamed", theme: space.theme, profileID: space.profileID)
        }
        try claimAfter("target colour changed", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            let space = browser.swipeTarget(1)!
            workspace.updateSpaceColor(space.id, theme: .green, color: SpaceColor.presetPages[4][2].color)
        }
        try claimAfter("a Space added", expectsStockUsed: false) { browser in _ = try browser.workspace.createSpace(name: "Extra", theme: .blue) }
        try claimAfter("another Space renamed (dots)", expectsStockUsed: false) { browser in
            let workspace = browser.workspace
            let space = browser.swipeTarget(-1) ?? browser.currentSpace
            try workspace.updateSpace(space.id, name: "Dots", theme: space.theme, profileID: space.profileID)
        }
    }

    func scenarioStockNeverStaleAfterLayoutChanges() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        try claimAfter("sidebar width", expectsStockUsed: false) { browser in browser.rootView.sidebarWidth = 320 }
        // (Round 3, #692) The key holds no position any more: a stock built for the left sidebar is realigned, not rebuilt.
        try claimAfter("sidebar on the right", expectsStockUsed: true) { browser in browser.rootView.isSidebarOnRight = true }
        try claimAfter("window resized", expectsStockUsed: false) { browser in
            if let window = browser.window { window.setContentSize(NSSize(width: window.contentLayoutRect.width - 60, height: window.contentLayoutRect.height - 40)) }
        }
        try claimAfter("easel button", expectsStockUsed: false) { browser in browser.rootView.sidebar.showsEaselButton.toggle() }
    }

    func scenarioStockNeverStaleAfterSwitchingSpace() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = launch()
        let (browser, spaces) = try self.spaces(pinned: 6, today: 6)
        browser.spaceSlide.prepareNeighbours()
        XCTAssertEqual(browser.spaceSlide.prepared[1]?.key.spaceID, spaces[1].id)
        // Round 3: the Space before the first is the last one (the ends wrap).
        XCTAssertEqual(browser.spaceSlide.prepared[-1]?.key.spaceID, spaces[2].id, "the Space before the first is the last")
        browser.switchToSpace(spaces[1].id)
        browser.spaceSlide.prepareNeighbours()
        XCTAssertEqual(browser.spaceSlide.prepared[-1]?.key.spaceID, spaces[0].id)
        XCTAssertEqual(browser.spaceSlide.prepared[1]?.key.spaceID, spaces[2].id)
        // Swipe back: the previous Space's stock is used.
        let result = claim(window, browser)
        _ = result
        XCTAssertTrue(browser.spaceSlide.lastBuild.usedPrepared || browser.spaceSwipe.progress > 0)
        XCTAssertEqual(browser.spaceSlide.targetSpaceID, browser.spaceSwipe.progress > 0 ? spaces[2].id : spaces[0].id)
    }

    // MARK: Counts and idle

    func scenarioAtMostTwoStocksNoneWithOneSpaceAndNothingWhileIdle() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        SpaceWarming.previewPrepareDelay = 0.05
        // One Space: nothing is built.
        let window = launch()
        let browser = try self.browser
        browser.reloadSidebar()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(browser.spaceSlide.previewsPrepared, 0)
        XCTAssertTrue(browser.spaceSlide.prepared.isEmpty)
        XCTAssertNil(browser.spaceSlide.prepareWork, "no timer pending with one Space")

        // Three Spaces in the middle: two stocks, built once after the change, nothing more while idle.
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        browser.switchToSpace(workspace.spaces[1].id)
        let ready = await waitUntil(timeout: 5) { browser.spaceSlide.prepared.count == 2 }
        XCTAssertTrue(ready, "both neighbours prepared by the timer")
        XCTAssertEqual(browser.spaceSlide.prepared.count, 2)
        let prepared = browser.spaceSlide.previewsPrepared, built = browser.spaceSlide.previewsBuilt
        XCTAssertLessThanOrEqual(prepared, 6)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(browser.spaceSlide.previewsPrepared, prepared, "nothing built while idle")
        XCTAssertEqual(browser.spaceSlide.previewsBuilt, built)
        XCTAssertNil(browser.spaceSlide.prepareWork)
        XCTAssertFalse(browser.spaceSlide.hasClock, "no display link")
        XCTAssertEqual(browser.spaceSlide.mode, .idle)
        XCTAssertTrue(window.isVisible)
        // A burst of changes builds once.
        for _ in 0..<10 { browser.reloadSidebar() }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(browser.spaceSlide.previewsPrepared, prepared, "an unchanged sidebar keeps its stock (nothing rebuilt)")
    }

    func scenarioMetricIdleCostOfTheStock() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = launch()
        let (browser, spaces) = try self.spaces(pinned: 30, today: 30)
        browser.switchToSpace(spaces[1].id)
        window.layoutIfNeeded()
        func heap() -> Double {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Double(stats.size_in_use) / 1_048_576
        }
        func viewCount(_ view: NSView) -> Int { 1 + view.subviews.reduce(0) { $0 + viewCount($1) } }
        let before = heap()
        let cost = ms { browser.spaceSlide.prepareNeighbours() }
        let after = heap()
        XCTAssertEqual(browser.spaceSlide.prepared.count, 2)
        let views = browser.spaceSlide.prepared.values.reduce(0) { $0 + viewCount($1.clip) }
        print(String(format: "SWIPE-CLAIM-METRIC stock for the two neighbours (60 rows each, window %.0fx%.0f): built in %.1f ms (both), %d views, malloc heap +%.1f MB",
                     browser.rootView.bounds.width, browser.rootView.bounds.height, cost, views, after - before))
        // Idle: nothing runs.
        let built = browser.spaceSlide.previewsPrepared
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(browser.spaceSlide.previewsPrepared, built)
        XCTAssertNil(browser.spaceSlide.prepareWork)
        XCTAssertFalse(browser.spaceSlide.hasClock)
        browser.spaceSlide.discardPrepared()
        XCTAssertTrue(browser.spaceSlide.prepared.isEmpty)
    }

    // MARK: Real swipe, lifecycle

    func scenarioRealSwipeStillSwitchesFromTheStockAndTheNextOneIsBuilt() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        SpaceWarming.previewPrepareDelay = 0.05
        let window = launch()
        let (browser, spaces) = try self.spaces(pinned: 6, today: 6)
        browser.spaceSlide.prepareNeighbours()
        let result = claim(window, browser, steps: 40)
        XCTAssertTrue(browser.spaceSlide.lastBuild.usedPrepared)
        XCTAssertEqual(browser.spaceSlide.preparedUsed, 1)
        XCTAssertNotNil(browser.spaceSlide.preview)
        XCTAssertEqual(browser.spaceSlide.preview?.accessibilityIdentifier(), "aere.spaceSwipePreview")
        // Hidden from lookups: every id below the preview is prefixed.
        XCTAssertTrue(dump(browser.spaceSlide.preview!).dropFirst().allSatisfy { !$0.contains("id=aere.") }, "ids prefixed preview.")
        land(window, browser, t: result.t)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertNil(browser.spaceSlide.preview)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview)
        let ready = await waitUntil(timeout: 5) { browser.spaceSlide.prepared.count == 2 }
        XCTAssertTrue(ready, "after landing both neighbours of the new Space are prepared again")
        // And the second swipe (the same direction) uses a stock too.
        let second = claim(window, browser, steps: 40)
        XCTAssertTrue(browser.spaceSlide.lastBuild.usedPrepared, "second swipe from the stock")
        land(window, browser, t: second.t)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
    }

    func scenarioSpringBackKeepsTheNextSwipeReady() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        SpaceWarming.previewPrepareDelay = 0.05
        let window = launch()
        let (browser, spaces) = try self.spaces(pinned: 4, today: 4)
        browser.spaceSlide.prepareNeighbours()
        let first = claim(window, browser, steps: 3)
        XCTAssertTrue(browser.spaceSlide.lastBuild.usedPrepared)
        // Cancelled: a spring back.
        send(window, at: sidebarPoint(browser), .cancelled, t: first.t + 0.01)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        let ready = await waitUntil(timeout: 5) { browser.spaceSlide.prepared[1] != nil }
        XCTAssertTrue(ready, "a new stock replaces the one the slide used")
    }

    func scenarioNothingLeftBehindWhenTheWindowCloses() async throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = launch()
        let (browser, _) = try self.spaces(pinned: 4, today: 4)
        browser.spaceSlide.prepareNeighbours()
        XCTAssertEqual(browser.spaceSlide.prepared.count, 2, "both wrapped neighbours")
        weak let ghost = browser.spaceSlide.prepared[1]?.ghost
        XCTAssertNotNil(ghost)
        window.close()
        XCTAssertTrue(browser.spaceSlide.prepared.isEmpty)
        XCTAssertNil(browser.spaceSlide.prepareWork)
        let released = await waitUntil(timeout: 3) { ghost == nil }
        XCTAssertTrue(released, "the preview's views are freed with the window")
    }

    func scenarioStockStaysHiddenAndClickThroughUntilShown() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = launch()
        let (browser, _) = try self.spaces(pinned: 4, today: 4)
        browser.spaceSlide.prepareNeighbours()
        let stock = try XCTUnwrap(browser.spaceSlide.prepared[1])
        XCTAssertTrue(stock.clip.superview === browser.rootView, "in the window (so showing it moves no views) ...")
        XCTAssertTrue(stock.clip.isHidden, "... but hidden")
        XCTAssertNil(stock.clip.hitTest(NSPoint(x: 5, y: 5)), "takes no clicks")
        XCTAssertNil(stock.sidebarOverlay.superview, "overlays join at the claim")
        XCTAssertNil(stock.ringOverlay.superview)
        XCTAssertNil(browser.rootView.sidebar.lookOverlay, "the real sidebar has no overlay")
        XCTAssertNil(browser.rootView.bezel.lookOverlay)
        XCTAssertEqual(stock.sidebarOverlay.alphaValue, 0)
        XCTAssertNil(stock.ringOverlay.hitTest(NSPoint(x: 5, y: 5)))
        // Not found by a lookup by id: nothing under a stock keeps an `aere.` id.
        XCTAssertTrue(dump(stock.ghost).dropFirst().allSatisfy { !$0.contains("id=aere.") })
        XCTAssertNotNil(window)
    }

    func scenarioReduceMotionStillUsesTheStock() throws {
        SpaceWarming.preparesPreviewsUnderTests = true
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (browser, spaces) = try self.spaces(pinned: 4, today: 4)
        browser.spaceSlide.prepareNeighbours()
        let result = claim(window, browser, steps: 40)
        XCTAssertTrue(browser.spaceSlide.lastBuild.usedPrepared)
        land(window, browser, t: result.t)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
    }
}
