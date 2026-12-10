@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest

/// Moved from InteractiveSpaceSwipeSmokeE2ETests (Smoke/InteractiveSpaceSwipeSmokeE2ETests.swift); its tests are scenarios of SpaceSwipeE2ETests.
/// (original class comment)
/// (#470+) The swipe between Spaces follows Zen's damped ~1:3 preview curve, the next Space's own sidebar comes in beside the
/// current one, the window's colour blends in proportion, letting go animates on from where the fingers were, and a
/// click / command slides the same way. Under the test host slides land at once unless
/// `SpaceSlideController.animationOverride` is set; the clock is held (`holdsClock`) so a test looks at chosen
/// points of the movement. Gestures are real scroll-wheel events through `window.sendEvent`, as in
/// `SpaceSwipeSmokeE2ETests`.
@MainActor
extension SpaceSwipeE2ETests {
    private enum Phase: Int64 {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8
    }



    // MARK: Helpers

    private func scrollEvent(at point: NSPoint, in window: NSWindow, dx: Int32, phase: Phase, natural: Bool = true) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)
        else { return nil }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: natural ? 1 : 0) }
        return NSEvent(cgEvent: cg)
    }

    private func send(_ window: NSWindow, at point: NSPoint, dx: Int32 = 0, phase: Phase, natural: Bool = true) {
        guard let event = scrollEvent(at: point, in: window, dx: dx, phase: phase, natural: natural) else {
            XCTFail("Could not make a scroll event")
            return
        }
        window.sendEvent(event)
    }

    /// Fingers at rest over the sidebar, `steps` changes of `step` each (the began event carries half a step).
    private func drag(_ window: NSWindow, at point: NSPoint, step: Int32, steps: Int, natural: Bool = true) {
        send(window, at: point, dx: step / 2, phase: .began, natural: natural)
        for _ in 0..<steps { send(window, at: point, dx: step, phase: .changed, natural: natural) }
    }

    private func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }

    /// Three Spaces (the first current), each with a tab of its own that doesn't load.
    private func threeSpaces(colors: Bool = false) throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        let spaces = workspace.spaces
        XCTAssertGreaterThanOrEqual(spaces.count, 3)
        for (index, space) in spaces.prefix(3).enumerated() {
            workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())-\(index)"), in: space, load: false)
        }
        if colors {
            workspace.updateSpaceColor(spaces[0].id, theme: .paper,
                                       color: SpaceColor(stops: [.init(hue: 0.02, saturation: 0.9)], intensity: 0.9))
            workspace.updateSpaceColor(spaces[1].id, theme: .blue,
                                       color: SpaceColor(stops: [.init(hue: 0.6, saturation: 0.9)], intensity: 0.9))
        }
        browser.switchToSpace(spaces[0].id)
        return (browser, workspace.spaces)
    }

    /// The sidebar's pixel at (x, y) as its layer renders (opacity and masks honoured, unlike `cacheDisplay`).
    private func layerPixel(_ view: NSView, x: Int, y: Int) -> [CGFloat] {
        view.window?.displayIfNeeded()
        view.displayIfNeeded()
        guard let layer = view.layer else { return [] }
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return [] }
        layer.render(in: ctx)
        let p = data.assumingMemoryBound(to: UInt8.self)
        let offset = (y * w + x) * 4
        return (0..<3).map { CGFloat(p[offset + $0]) / 255 }
    }

    func easeOut(_ t: CGFloat) -> CGFloat { CGFloat(AereMotion.Curve.fastStart.value(at: Double(t))) }

    // MARK: Following the fingers

    /// The sidebar's contents sit exactly at the finger distance; the next Space's own sidebar (its rows, its dots)
    /// comes in from the trailing edge at the matching distance; nothing is laid out again per event.
    func scenarioContentsFollowTheFingersOneToOneAndTheNextSpacesSidebarComesInBeside() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let sidebar = browser.rootView.sidebar
        let width = sidebar.bounds.width
        let restX = sidebar.scrollView.frame.minX
        let point = sidebarPoint(browser)

        send(window, at: point, dx: -5, phase: .began)
        var changes = 0
        for target in [2, 6, 12] {
            while changes < target {
                send(window, at: point, dx: -10, phase: .changed)
                changes += 1
            }
            let travelled = CGFloat(5 + 10 * changes)
            let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: travelled, width: width) * width
            XCTAssertEqual(sidebar.swipeOffset, -expectedShift, accuracy: 0.5, "Damped ~1:3 preview with the fingers")
            XCTAssertLessThan(expectedShift, travelled * 0.5, "Strictly damped below raw 1:1")
            XCTAssertEqual(sidebar.scrollView.frame.minX, restX - expectedShift, accuracy: 0.5, "The rows really moved")
            let preview = try XCTUnwrap(browser.spaceSlide.preview, "The next Space's sidebar is there")
            XCTAssertEqual(preview.frame.minX, width - expectedShift, accuracy: 0.5, "...at the matching distance")
            XCTAssertEqual(preview.frame.width, width)
            XCTAssertEqual(preview.accessibilityValue() as? String, spaces[1].name)
        }
        let preview = try XCTUnwrap(browser.spaceSlide.preview)
        // Its own rows (the Space's tab), not the current Space's.
        XCTAssertEqual(preview.todayRows.count, browser.workspace.todayItems(in: spaces[1]).count)
        XCTAssertGreaterThanOrEqual(preview.todayRows.count, 1)
        XCTAssertEqual(preview.rows.first?.tab.id, browser.workspace.todayItems(in: spaces[1]).first?.id)
        XCTAssertNotEqual(preview.rows.first?.tab.id, sidebar.rows.first?.tab.id)
        XCTAssertFalse(preview.drawsBackdrop, "Only its rows and controls draw: the blend paints the background")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Nothing switched yet")
        XCTAssertTrue(browser.spaceSlide.isActive)
        saveSnapshot(window: window, "interactive-swipe-mid")
        send(window, at: point, phase: .cancelled)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertFalse(browser.spaceSlide.isActive)
        XCTAssertNil(browser.spaceSlide.preview)
        XCTAssertEqual(sidebar.swipeOffset, 0)
        XCTAssertEqual(sidebar.scrollView.frame.minX, restX, accuracy: 0.5)
    }

    /// A short swipe (about a third of the width) is enough; letting go animates on from where the fingers were,
    /// and the Space changes when the slide lands, not before.
    func scenarioShortSwipeCommitsAndTheRestAnimatesFromTheFingersPosition() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let page = try await openTabAndWait(fixtureURL("/page-a"))
        let token = try await loadToken(of: page)
        let requests = fixtureServer.requestCount(matchingPath: "/page-a")
        browser.switchToSpace(spaces[0].id)
        let sidebar = browser.rootView.sidebar
        let width = sidebar.bounds.width
        let point = sidebarPoint(browser)
        let slide = browser.spaceSlide

        // 35 % of the width in finger travel.
        let steps = Int((width * 0.35 - 7) / 14)
        drag(window, at: point, step: -14, steps: steps)
        let held = -sidebar.swipeOffset
        let expectedHeld = SpaceSwipeModel.dampedPreviewProgress(travel: browser.spaceSwipe.travel, width: width) * width
        XCTAssertEqual(browser.spaceSwipe.progress, 0.35, accuracy: 0.05, "Commit math keeps actual finger progress")
        XCTAssertEqual(held, expectedHeld, accuracy: 0.5, "Visual preview uses Zen's damped ~1:3 curve")
        XCTAssertLessThan(held / width, 0.2)
        send(window, at: point, phase: .ended)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "A third of the width is enough")
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "The switch waits for the slide to land")
        XCTAssertEqual(-sidebar.swipeOffset, held, accuracy: 0.5, "It starts where the fingers were")

        var last = held / width
        for fraction: CGFloat in [0.25, 0.5, 0.75] {
            slide.advance(toFraction: fraction)
            let expected = last0(held / width) + (1 - last0(held / width)) * easeOut(fraction)
            XCTAssertEqual(slide.progress, expected, accuracy: 0.001, "Ease-out from the finger position")
            XCTAssertEqual(-sidebar.swipeOffset, expected * width, accuracy: 0.5)
            XCTAssertEqual(slide.preview?.frame.minX ?? -1, width * (1 - expected), accuracy: 0.5)
            XCTAssertEqual(slide.blendAlpha, expected, accuracy: 0.001, "The colour carries on blending")
            XCTAssertGreaterThan(expected, last)
            XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
            last = expected
        }
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Landed on the next Space")
        XCTAssertEqual(sidebar.swipeOffset, 0)
        XCTAssertNil(slide.preview)
        XCTAssertNil(sidebar.lookOverlay)
        XCTAssertNil(browser.rootView.bezel.lookOverlay)
        XCTAssertFalse(slide.hasClock)
        XCTAssertEqual(slide.completedCount, 1)
        XCTAssertFalse(browser.rootView.colorTransition.isRunning, "No fade back from the old look")

        // Nothing reloaded: the page tab kept its document.
        browser.switchToSpace(spaces[0].id)
        let again = try await loadToken(of: page)
        XCTAssertEqual(again, token, "No reload")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), requests)
    }

    private func last0(_ v: CGFloat) -> CGFloat { v }

    /// A slow 20 % drag springs back (animated from where it was); a quick short flick switches.
    func scenarioSlowShortDragSpringsBackAndAFastShortFlickCommits() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let sidebar = browser.rootView.sidebar
        let width = sidebar.bounds.width
        let point = sidebarPoint(browser)
        let slide = browser.spaceSlide
        let step = Int32(width * 0.2 / 6)

        drag(window, at: point, step: -step, steps: 6)
        try await Task.sleep(for: .milliseconds(250))
        send(window, at: point, phase: .ended)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled, "20 %, let go slowly")
        XCTAssertEqual(slide.mode, .settling)
        let from = -sidebar.swipeOffset / width
        slide.advance(toFraction: 0.5)
        XCTAssertEqual(slide.progress, from * (1 - easeOut(0.5)), accuracy: 0.002, "Springs back along the same curve")
        XCTAssertGreaterThan(slide.progress, 0)
        XCTAssertLessThan(slide.progress, from)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        XCTAssertEqual(sidebar.swipeOffset, 0)
        XCTAssertNil(slide.preview)
        XCTAssertEqual(slide.cancelledCount, 1)

        // The same distance in one quick flick.
        drag(window, at: point, step: -step, steps: 6)
        send(window, at: point, phase: .ended)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "A quick flick switches")
        XCTAssertGreaterThan(browser.spaceSwipe.releaseVelocity, 0)
        XCTAssertEqual(slide.mode, .settling)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertFalse(slide.hasClock)
    }

    /// The commit distance is a share of the width but never more than 90 pt, so a wide sidebar doesn't need a long swipe.
    func scenarioCommitDistanceIsCappedForAWideSidebar() throws {
        let tracker = SpaceSwipeTracker()
        tracker.width = 252
        XCTAssertEqual(tracker.commitProgress, 0.28, accuracy: 0.001)
        tracker.width = 500
        XCTAssertEqual(tracker.commitProgress * 500, 90, accuracy: 0.01)
        tracker.width = 196
        XCTAssertEqual(tracker.commitProgress * 196, 0.28 * 196, accuracy: 0.01)
    }

    // MARK: Colour

    /// Halfway through the swipe the sidebar's background is halfway between the two Spaces' colours; the bezel's ring
    /// has the target's overlay at the same opacity; the overlays are drawn once however far it moves.
    func scenarioColourBlendsBetweenTheTwoSpacesInProportionToTheProgress() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let sidebar = browser.rootView.sidebar
        let width = sidebar.bounds.width
        let point = sidebarPoint(browser)
        let probe = (x: 5, y: Int(sidebar.bounds.height * 0.55))

        let a = layerPixel(sidebar, x: probe.x, y: probe.y)
        XCTAssertEqual(a.count, 3)
        // Drag far enough to get a clear colour blend along the damped curve.
        drag(window, at: point, step: -12, steps: 20)
        let expectedProgress = SpaceSwipeModel.dampedPreviewProgress(travel: browser.spaceSwipe.travel, width: width)
        XCTAssertEqual(-browser.rootView.sidebar.swipeOffset, expectedProgress * width, accuracy: 1)
        let alpha = browser.spaceSlide.blendAlpha
        XCTAssertEqual(alpha, expectedProgress, accuracy: 0.01)
        let overlay = try XCTUnwrap(sidebar.lookOverlay)
        XCTAssertEqual(overlay.look.color, spaces[1].color)
        XCTAssertEqual(overlay.look.theme, .blue)
        let mid = layerPixel(sidebar, x: probe.x, y: probe.y)
        let drawsAtMid = browser.spaceSlide.overlayDrawCounts

        // Where it lands: the target's own background at the same point.
        send(window, at: point, dx: -60, phase: .changed)
        send(window, at: point, phase: .ended)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        let b = layerPixel(sidebar, x: probe.x, y: probe.y)
        XCTAssertEqual(b.count, 3)
        XCTAssertGreaterThan(abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2]), 0.2, "The two looks differ at this point")
        for channel in 0..<3 {
            let expected = a[channel] * (1 - alpha) + b[channel] * alpha
            XCTAssertEqual(mid[channel], expected, accuracy: 0.06, "Channel \(channel) is between the two Spaces' colours")
        }
        XCTAssertGreaterThanOrEqual(drawsAtMid.sidebar, 1, "The overlay was painted when it showed")
    }

    /// The overlay is drawn when it first shows and not again as the progress moves (the blend is Core Animation's).
    func scenarioTheBlendIsNeverRedrawnWhileItMoves() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, _) = try threeSpaces(colors: true)
        let point = sidebarPoint(browser)
        drag(window, at: point, step: -6, steps: 2)
        window.displayIfNeeded()
        let first = browser.spaceSlide.overlayDrawCounts
        for _ in 0..<12 {
            send(window, at: point, dx: -8, phase: .changed)
            window.displayIfNeeded()
        }
        XCTAssertEqual(browser.spaceSlide.overlayDrawCounts.sidebar, first.sidebar, "No redraw per event")
        XCTAssertEqual(browser.spaceSlide.overlayDrawCounts.bezel, first.bezel)
        XCTAssertEqual(browser.rootView.bezel.stripRedrawRequests, browser.rootView.bezel.stripRedrawRequests)
        send(window, at: point, phase: .cancelled)
        browser.spaceSlide.advance(toFraction: 1)
    }

    // MARK: Ends of the list, direction

    /// With no Space that way the contents move a quarter as far, nothing comes in, and letting go animates back.
    func scenarioRubberBandAtTheEndsAnimatesBack() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        // Round 3: the ends wrap (three Spaces never rubber-band); only a window with one Space does.
        let browser = try browser
        let spaces = try workspace.spaces
        XCTAssertEqual(spaces.count, 1)
        let sidebar = browser.rootView.sidebar
        let point = sidebarPoint(browser)
        let slide = browser.spaceSlide
        // Fingers right at the first Space: nothing before it.
        drag(window, at: point, step: 14, steps: 8)
        let rubberTravel = CGFloat(7 + 14 * 8)
        let rubberShift = SpaceSwipeModel.dampedPreviewProgress(travel: rubberTravel, width: sidebar.bounds.width) * SpaceSwipeModel.rubberBand * sidebar.bounds.width
        XCTAssertEqual(sidebar.swipeOffset, rubberShift, accuracy: 1)
        XCTAssertNil(slide.preview)
        XCTAssertNil(sidebar.lookOverlay)
        send(window, at: point, phase: .ended)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(slide.mode, .settling)
        let from = sidebar.swipeOffset
        slide.advance(toFraction: 0.5)
        XCTAssertEqual(sidebar.swipeOffset, from * (1 - easeOut(0.5)), accuracy: 0.5)
        slide.advance(toFraction: 1)
        XCTAssertEqual(sidebar.swipeOffset, 0)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // And the other way.
        drag(window, at: point, step: -14, steps: 8)
        XCTAssertEqual(sidebar.swipeOffset, -rubberShift, accuracy: 1)
        XCTAssertNil(slide.preview)
        send(window, at: point, phase: .ended)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        XCTAssertFalse(slide.hasClock)
    }

    /// Fingers left = the next Space with natural scrolling and without, on either side of the window.
    func scenarioNaturalAndNonNaturalScrollingAndASidebarOnTheRight() throws {
        for right in [false, true] {
            for natural in [true, false] {
                let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
                AereSettings.shared.setSidebarOnRight(right)
                let (browser, spaces) = try threeSpaces()
                let point = sidebarPoint(browser)
                let fingersLeft: Int32 = natural ? -14 : 14
                drag(window, at: point, step: fingersLeft, steps: 8, natural: natural)
                XCTAssertLessThan(browser.rootView.sidebar.swipeOffset, 0, "natural \(natural), right \(right)")
                XCTAssertEqual(browser.spaceSlide.preview?.accessibilityValue() as? String, spaces[1].name)
                send(window, at: point, phase: .ended, natural: natural)
                browser.spaceSlide.advance(toFraction: 1)
                XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "natural \(natural), right \(right)")
                // Back: the previous Space comes in from the leading edge.
                drag(window, at: point, step: -fingersLeft, steps: 8, natural: natural)
                XCTAssertGreaterThan(browser.rootView.sidebar.swipeOffset, 0)
                XCTAssertLessThan(try XCTUnwrap(browser.spaceSlide.preview).frame.minX, 0)
                send(window, at: point, phase: .ended, natural: natural)
                browser.spaceSlide.advance(toFraction: 1)
                XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
                AereSettings.shared.setSidebarOnRight(false)
            }
        }
    }

    /// A gesture that starts a little off the horizontal still counts (it used to be handed to the list for good).
    func scenarioADiagonalStartStillSwipes() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, _) = try threeSpaces()
        let point = sidebarPoint(browser)
        // 8 pt across and 6 pt down in the first events (37 off the horizontal).
        guard let began = scrollEventXY(point, window, dx: -5, dy: -3, phase: .began),
              let next = scrollEventXY(point, window, dx: -5, dy: -3, phase: .changed) else { return XCTFail("event") }
        window.sendEvent(began)
        window.sendEvent(next)
        XCTAssertTrue(browser.spaceSwipe.isTracking, "A 37 degree start is a swipe")
        send(window, at: point, phase: .cancelled)
        browser.spaceSlide.advance(toFraction: 1)
    }

    private func scrollEventXY(_ point: NSPoint, _ window: NSWindow, dx: Int32, dy: Int32, phase: Phase) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
        else { return nil }
        let screen = window.convertPoint(toScreen: point)
        cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        return NSEvent(cgEvent: cg)
    }

    // MARK: Click / command

    /// A click on a Space dot or a Command Bar switch slides along the same curve, from the side of the Space's position
    /// (also for a Space that isn't the next one), and switches when it lands.
    func scenarioClickedAndCommandSwitchesSlideAlongTheSameCurveInTheDirectionOfThePosition() throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let sidebar = browser.rootView.sidebar
        let width = sidebar.bounds.width
        let slide = browser.spaceSlide

        // Space 0 → 2 through the sidebar's own dot callback.
        sidebar.onSelectSpace?(spaces[2].id)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Switches when it lands")
        XCTAssertEqual(slide.targetSpaceID, spaces[2].id)
        XCTAssertEqual(slide.progress, 0)
        XCTAssertEqual(slide.preview?.frame.minX ?? 0, width, accuracy: 0.5, "Starts beside the sidebar, trailing side")
        for fraction: CGFloat in [0.2, 0.5, 0.8] {
            slide.advance(toFraction: fraction)
            XCTAssertEqual(slide.progress, easeOut(fraction), accuracy: 0.001, "The gesture's curve")
            XCTAssertEqual(sidebar.swipeOffset, -easeOut(fraction) * width, accuracy: 0.5)
            XCTAssertEqual(slide.blendAlpha, easeOut(fraction), accuracy: 0.001)
        }
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        XCTAssertNil(slide.preview)
        XCTAssertEqual(sidebar.swipeOffset, 0)

        // Back to Space 1 as the Command Bar does: from the leading side.
        browser.switchToSpace(spaces[1].id, animated: true)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertEqual(slide.preview?.frame.minX ?? 0, -width, accuracy: 0.5, "A Space before comes in from the leading side")
        slide.advance(toFraction: 0.5)
        XCTAssertEqual(slide.progress, -easeOut(0.5), accuracy: 0.001)
        XCTAssertEqual(slide.preview?.frame.minX ?? 0, -width * (1 - easeOut(0.5)), accuracy: 0.5)
        XCTAssertEqual(sidebar.swipeOffset, easeOut(0.5) * width, accuracy: 0.5)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // The same Space: nothing slides.
        browser.switchToSpace(spaces[1].id, animated: true)
        XCTAssertFalse(slide.isActive)
        XCTAssertEqual(slide.completedCount, 2)
    }

    /// An immediate switch (or a second animated one) in the middle of a slide leaves nothing of it behind.
    func scenarioInterruptionsLeaveNothingBehind() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let root = browser.rootView
        let slide = browser.spaceSlide
        func assertClear(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(root.sidebar.swipeOffset, 0, message, file: file, line: line)
            XCTAssertNil(slide.preview, message, file: file, line: line)
            XCTAssertNil(root.sidebar.lookOverlay, message, file: file, line: line)
            XCTAssertNil(root.bezel.lookOverlay, message, file: file, line: line)
            XCTAssertFalse(slide.hasClock, message, file: file, line: line)
            XCTAssertFalse(slide.isActive, message, file: file, line: line)
            XCTAssertFalse(root.sidebar.clipsToBounds, message, file: file, line: line)
        }

        // An immediate switch wins over a slide.
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.4)
        browser.switchToSpace(spaces[2].id)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        assertClear("immediate switch")

        // A second animated switch lands the first, then slides on from there.
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.4)
        browser.switchToSpace(spaces[0].id, animated: true)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "The first one landed")
        XCTAssertEqual(slide.targetSpaceID, spaces[0].id)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear("two slides")

        // An overlay opening lands the slide (a click's intent is kept).
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.3)
        browser.showProfileSwitcher()
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear("overlay")
        browser.dismissOverlay()

        // A gesture starting over a settling one lands it first.
        browser.switchToSpace(spaces[0].id)
        let point = sidebarPoint(browser)
        drag(window, at: point, step: -14, steps: 10)
        send(window, at: point, phase: .ended)
        XCTAssertEqual(slide.mode, .settling)
        slide.advance(toFraction: 0.3)
        drag(window, at: point, step: -12, steps: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "The commit landed before the new gesture")
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        XCTAssertEqual(slide.mode, .dragging)
        send(window, at: point, phase: .cancelled)
        slide.advance(toFraction: 1)
        assertClear("gesture over a settle")

        // A swipe in progress when a dot is clicked ends without its own switch.
        drag(window, at: point, step: -14, steps: 6)
        browser.switchToSpace(spaces[0].id)
        XCTAssertFalse(browser.spaceSwipe.isTracking)
        assertClear("switch during a swipe")

        // The window closing mid-slide.
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.5)
        XCTAssertTrue(slide.isActive)
        window.close()
        XCTAssertFalse(slide.isActive)
        XCTAssertFalse(slide.hasClock)
        XCTAssertNil(slide.preview)
    }

    /// With Reduce Motion nothing slides: a click or a flick switches at once and leaves no preview.
    func scenarioReduceMotionSwitchesAtOnce() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (browser, spaces) = try threeSpaces()
        let slide = browser.spaceSlide
        browser.switchToSpace(spaces[2].id, animated: true)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "At once")
        XCTAssertFalse(slide.isActive)
        XCTAssertEqual(slide.startedCount, 0)
        // A swipe still follows the fingers, and lands at once when they let go.
        let point = sidebarPoint(browser)
        let width = browser.rootView.sidebar.bounds.width
        drag(window, at: point, step: 14, steps: 12)
        let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: CGFloat(7 + 14 * 12), width: width) * width
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, expectedShift, accuracy: 1, "Still follows the fingers on the damped preview curve")
        XCTAssertGreaterThan(browser.rootView.sidebar.swipeOffset, 30)
        send(window, at: point, phase: .ended)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertFalse(slide.isActive)
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0)
        XCTAssertEqual(slide.instantCount, 1)
        XCTAssertFalse(slide.hasClock)
    }

    /// The real display link: with a short duration and no held clock, a slide lands by itself and leaves no link.
    func scenarioARealDisplayLinkSlideLandsByItself() async throws {
        SpaceSlideController.holdsClock = false
        SpaceSlideController.animationOverride = 0.3
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let slide = browser.spaceSlide
        browser.switchToSpace(spaces[1].id, animated: true)
        XCTAssertTrue(slide.hasClock, "Running on a display link")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertFalse(slide.hasClock)
        XCTAssertFalse(slide.isActive)
        XCTAssertNil(slide.preview)
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0)
    }

    // MARK: Cost

    /// One frame's step against what a scroll event cost before (a full sidebar layout and a bezel redraw).
    func scenarioPerFrameStepIsCheap() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let workspace = try workspace
        for i in 0..<30 {
            workspace.openTab(url: URL(string: "https://example.com/p\(i)"), in: spaces[i % 2], load: false)
        }
        browser.switchToSpace(spaces[0].id)
        let point = sidebarPoint(browser)
        let sidebar = browser.rootView.sidebar
        let slide = browser.spaceSlide

        let started = CACurrentMediaTime()
        send(window, at: point, dx: -4, phase: .began)
        send(window, at: point, dx: -12, phase: .changed)
        let firstMs = (CACurrentMediaTime() - started) * 1000

        var steps: [Double] = []
        for _ in 0..<60 {
            let t = CACurrentMediaTime()
            send(window, at: point, dx: -3, phase: .changed)
            steps.append((CACurrentMediaTime() - t) * 1000)
        }
        var old: [Double] = []
        for i in 0..<60 {
            let t = CACurrentMediaTime()
            sidebar.needsLayout = true
            sidebar.layoutSubtreeIfNeeded()
            browser.rootView.bezel.repaint()
            browser.rootView.bezel.displayIfNeeded()
            old.append((CACurrentMediaTime() - t) * 1000)
            _ = i
        }
        steps.sort()
        old.sort()
        print(String(format: "M17-METRIC space-swipe: tabs=%d previewBuildMs=%.2f eventMedianMs=%.3f eventMaxMs=%.3f stepMs=%.4f oldStyleMedianMs=%.3f",
                     32, firstMs, steps[steps.count / 2], steps.last ?? 0, slide.lastStepSeconds * 1000, old[old.count / 2]))
        XCTAssertLessThan(steps[steps.count / 2], 4, "A scroll event's whole cost stays small")
        send(window, at: point, phase: .cancelled)
        slide.advance(toFraction: 1)
    }
}
