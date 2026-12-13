@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest

/// The static test hooks the Space swipe / switch tests set. Every scenario of `SpaceSwipeE2ETests` / `SpaceSwitchE2ETests` starts
/// from `apply(_:)` (all hooks at their defaults, plus the set its old class's setUp used), and tearDown calls `resetAll()`.
enum SwipeHooks {
    /// `plain`: no hooks (what the bare test host does); `slide`: the held Space-slide clock; `slideSidebar`: also the held
    /// sidebar-collapse clock; `slideWarming`: the held slide clock with neighbour warming on.
    case plain, slide, slideSidebar, slideWarming

    @MainActor static func resetAll() {
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.holdsClock = false
        SpaceWarming.enabledUnderTests = false
        SpaceWarming.preparesPreviewsUnderTests = false
        SpaceWarming.previewPrepareDelay = 0.3
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AereSettings.shared.setSidebarOnRight(false)
        (AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)?.simulate(.normal)
    }

    @MainActor static func apply(_ hooks: SwipeHooks) {
        resetAll()
        guard hooks != .plain else { return }
        SpaceSlideController.animationOverride = 0.4
        SpaceSlideController.holdsClock = true
        switch hooks {
        case .slideSidebar:
            BrowserRootView.sidebarAnimationOverride = 0.4
            BrowserRootView.holdsTransitionClock = true
        case .slideWarming:
            SpaceWarming.enabledUnderTests = true
        default: break
        }
    }
}

extension AereE2ETestCase {
    /// The middle of the sidebar in window coordinates, where the Space swipe / switch tests put the fingers.
    /// `@nonobjc`: SidebarCollapseE2ETests has its own `sidebarPoint(_:)` (of a root view) with the same selector.
    @nonobjc func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint { windowCenter(of: browser.rootView.sidebar) }

    /// Whether `tab`'s web view is in the Space preview pane (a live preview) rather than the card.
    func isInPreview(_ tab: WebKitTab, _ browser: BrowserWindowController) -> Bool {
        tab.webView.map { $0.isDescendant(of: browser.rootView.container.previewPane) } ?? false
    }
}

/// (Ink Nudge) Real phased trackpad scroll events for Aere's back / forward swipe over the page card, stamped on their
/// own clock (natural scrolling: the deltas follow the fingers).
@MainActor
struct TrackpadGesture {
    let window: NSWindow
    private let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    private var time = 0.0

    init(window: NSWindow) { self.window = window }

    /// CGScrollPhase raw values: began 1, changed 2, ended 4, cancelled 8, mayBegin 128.
    mutating func send(at point: NSPoint, fingers: Double = 0, phase: Int64, dt: Double = 1.0 / 120) {
        time += dt
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0,
                               wheel2: Int32(fingers.rounded()), wheel3: 0) else { return }
        let screen = window.convertPoint(toScreen: point)
        cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        cg.timestamp = base + UInt64(time * 1_000_000_000)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(fingers.rounded()))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
    }
}

extension AereE2ETestCase {
    /// A history swipe at `point` (window coordinates): fingers down, the page's answer in, `steps` moves of `step`
    /// (positive = right = back), and, unless `end` is false, the lift.
    func historySwipe(_ browser: BrowserWindowController, at point: NSPoint, step: Double, steps: Int, dt: Double = 0.03,
                      end: Bool = true) async throws {
        var gesture = TrackpadGesture(window: try XCTUnwrap(browser.window))
        gesture.send(at: point, phase: 128)
        _ = await waitUntil(timeout: 2) { browser.historySwipe.hasPageAnswer }
        gesture.send(at: point, phase: 1)
        for index in 0..<steps {
            let reports = browser.historySwipe.wheelReports
            gesture.send(at: point, fingers: step, phase: 2, dt: dt)
            // The page's report of the first move (did it handle the wheel itself?).
            if index == 0 { _ = await waitUntil(timeout: 0.5) { browser.historySwipe.wheelReports > reports } }
        }
        if end { gesture.send(at: point, phase: 4) }
    }
}
