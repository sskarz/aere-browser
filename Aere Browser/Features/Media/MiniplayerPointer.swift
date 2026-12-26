//
//  MiniplayerPointer.swift
//  Aere Browser
//
//  (PiP build 2026-12-08, lessons #964–#969; docs/features/miniplayer.md) What makes the floating
//  miniplayer answer two-finger gestures on first contact, and hide the pointer while two fingers move it:
//
//  - `MiniplayerEventRouter`: an app-local event monitor, installed only while the panel is shown. A scroll, pinch,
//    smart zoom, rotate or swipe whose SCREEN location is inside the panel's card goes to the panel and is consumed
//    (only a two-finger scroll moves it; the rest do nothing over the panel, so the page behind never zooms),
//    whichever window AppKit addressed it to. The window server sends a gesture to the window it last saw under the
//    pointer, and a scroll stays latched to the window it began in: a panel that appeared under a still pointer is
//    not that window, so before this the first gestures scrolled / zoomed the page behind and never reached the
//    panel (#964). A phased gesture belongs to whoever owned its beginning until it ends (and its momentum with it).
//  - `MiniplayerCursorAutoHide`: the pointer is hidden from the moment two fingers really move the panel until it has
//    settled, never for hovering, resting fingers or a click (#2458). Leaving the panel, closing it, a click, the app
//    resigning active and teardown always show it. Hide / show are balanced by one Bool.
//  - `MiniplayerCursorSink`: the only place the real `NSCursor` is touched. Under the XCTest host (or --ui-testing)
//    hides and shows are COUNTED, never performed: the suite runs on the owner's Mac while they work (as `AereSound`).
//  - `MiniplayerPointer.locationProvider`: where the pointer is (NSEvent.mouseLocation in the app; nothing under the
//    test host unless a test says so, so the owner's real pointer never changes a test).
//

import AppKit
import CoreGraphics
import Darwin
import Foundation

// MARK: - Pointer location

@MainActor
enum MiniplayerPointer {
    static let isTestHost: Bool = AereSound.isSilenced

    /// The app reads the real pointer; under the test host there is no pointer unless a test provides one.
    static let defaultLocationProvider: () -> NSPoint? = isTestHost ? { nil } : { NSEvent.mouseLocation }

    /// (Tests) Replace to put a pretend pointer somewhere (screen coordinates); reset in tearDown.
    static var locationProvider: () -> NSPoint? = defaultLocationProvider

    static func location() -> NSPoint? {
        guard let point = locationProvider(), point.x.isFinite, point.y.isFinite else { return nil }
        return point
    }

    /// (Gesture mode, 2026-12-09) Moves the hidden pointer with the panel while a two-finger gesture moves or resizes
    /// it (Arc). The window server sends a trackpad gesture to the window under the pointer: once the panel had moved
    /// off a still pointer, the rest of the gesture went to whatever was under it (another app, the desktop) and the
    /// panel stopped. In the app the real pointer is warped (no event is posted, so it doesn't count as a "normal" move
    /// that brings the pointer back); under the test host the warp is recorded and handed to `warpHandler`.
    static let defaultWarpHandler: (NSPoint) -> Void = isTestHost ? { _ in } : { systemWarp(to: $0) }
    /// (Tests) Replace to follow warps with a pretend pointer; reset in tearDown.
    static var warpHandler: (NSPoint) -> Void = defaultWarpHandler
    private(set) static var warpCount = 0

    static func warp(to point: NSPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        warpCount += 1
        warpHandler(point)
    }

    static func resetForTests() {
        locationProvider = defaultLocationProvider
        warpHandler = defaultWarpHandler
        warpCount = 0
    }

    /// AppKit screen point (y up from the primary screen's bottom) → Quartz global point (y down from its top).
    private static func systemWarp(to point: NSPoint) {
        guard let primary = NSScreen.screens.first else { return }
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y))
        // Without this the hardware pointer stays frozen for ~0.25 s after a warp.
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

// MARK: - Cursor policy

@MainActor
enum MiniplayerCursorPolicy {
    /// Mouse moves within this long after two fingers last moved the panel come from the panel sliding under the
    /// pointer, not from the person: they don't bring the pointer back. (Not a transition, so no `AereMotion.Timing`.)
    static let defaultMoveGrace: TimeInterval = 0.3

    /// (Tests) A shorter value; reset in tearDown.
    static var moveGrace = defaultMoveGrace

    static func resetForTests() {
        moveGrace = defaultMoveGrace
    }
}

// MARK: - Cursor sink (the only place NSCursor is touched)

@MainActor
protocol MiniplayerCursorSink: AnyObject {
    /// The panel is shown: it may set the cursor (arrow, resize, hidden) while another app is in front.
    func allowInBackground()
    func hideCursor()
    func showCursor()
}

/// The app: the real cursor. `NSCursor.hide` only applies while the app is frontmost unless the connection may set
/// the cursor in the background (the panel can be moved while another app is in front); that
/// property is set once, guarded, the first time the panel is shown. Untested on a real desktop.
@MainActor
final class SystemCursorSink: MiniplayerCursorSink {
    private var allowedInBackground = false

    func hideCursor() {
        NSCursor.hide()
    }

    func showCursor() {
        NSCursor.unhide()
    }

    func allowInBackground() {
        guard !allowedInBackground else { return }
        allowedInBackground = true
        typealias DefaultConnection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connectionSymbol = dlsym(handle, "_CGSDefaultConnection"),
              let setSymbol = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let connection = unsafeBitCast(connectionSymbol, to: DefaultConnection.self)()
        _ = unsafeBitCast(setSymbol, to: SetProperty.self)(connection, connection, "SetsCursorInBackground" as CFString,
                                                         kCFBooleanTrue)
    }
}

/// Tests: hides and shows are counted, never performed (the owner's real cursor is never hidden).
@MainActor
final class RecordingCursorSink: MiniplayerCursorSink {
    private(set) var hides = 0
    private(set) var shows = 0
    var isHidden: Bool { hides > shows }

    func allowInBackground() {}
    func hideCursor() { hides += 1 }
    func showCursor() { shows += 1 }
}

// MARK: - Pointer hiding while two fingers move the panel

@MainActor
final class MiniplayerCursorAutoHide {
    /// Real cursor in the app; a counter under the XCTest host / --ui-testing.
    static let sink: MiniplayerCursorSink = MiniplayerPointer.isTestHost ? RecordingCursorSink() : SystemCursorSink()
    static var recording: RecordingCursorSink? { sink as? RecordingCursorSink }

    /// True while THIS panel has the pointer hidden (one Bool: hides and shows are always balanced). (Gesture mode)
    /// The hidden pointer travels with the panel.
    private(set) var hidesCursor = false
    /// Per-panel counts (tests).
    private(set) var hideCount = 0
    private(set) var showCount = 0
    private var lastMoveAt: TimeInterval = -.infinity
    private var leaveMonitor: Any?
    /// Where the panel's card is on screen (for the leave check while the pointer is hidden).
    var cardRectOnScreen: (() -> NSRect?)?
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?

    init() {
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.show() }
        }
    }

    deinit {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Two fingers move the panel (recognized as a move, not a touch or a click): the pointer goes.
    func twoFingersMovedPanel() {
        lastMoveAt = now
        guard !hidesCursor else { return }
        hidesCursor = true
        hideCount += 1
        Self.sink.hideCursor()
        installLeaveMonitor()
    }

    /// A normal mouse move brings the pointer back, should the end of the gesture never have come.
    func pointerMoved() {
        guard now - lastMoveAt >= MiniplayerCursorPolicy.moveGrace else { return }
        show()
    }

    /// The panel settled, was clicked, closed or torn down, or the app resigned active: the pointer is given back.
    func show() {
        guard hidesCursor else { return }
        hidesCursor = false
        showCount += 1
        Self.sink.showCursor()
        removeLeaveMonitor()
    }

    /// The pointer is no longer over the card (a warp that failed, or a move outside): show it. A panel moving under
    /// the pointer also reports leaving; then the pointer has already been carried back onto the card.
    func checkStillInside() {
        if let point = MiniplayerPointer.location(), let card = cardRectOnScreen?(), card.contains(point) { return }
        show()
    }

    /// While the pointer is hidden, a move that ends outside the card (also over another app, where our windows get
    /// no events) gives it back. Never installed under the test host (the owner's real moves must not reach tests).
    private func installLeaveMonitor() {
        guard !MiniplayerPointer.isTestHost, leaveMonitor == nil else { return }
        leaveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkStillInside() }
        }
    }

    private func removeLeaveMonitor() {
        if let leaveMonitor { NSEvent.removeMonitor(leaveMonitor) }
        leaveMonitor = nil
    }
}

// MARK: - Gesture routing by screen location

@MainActor
final class MiniplayerEventRouter {
    enum Owner: Equatable { case panel, elsewhere }

    static let routedTypes: NSEvent.EventTypeMask = [.scrollWheel, .magnify, .smartMagnify, .rotate, .swipe,
                                                     .beginGesture, .endGesture]

    private weak var panel: MiniplayerPanel?
    private var monitor: Any?
    private(set) var scrollOwner: Owner?
    private(set) var magnifyOwner: Owner?
    /// Events taken from another window and handled by the panel (tests and diagnostics).
    private(set) var consumedEvents = 0
    /// Events whose screen location was over the card but that were left alone (a gesture that began elsewhere).
    private(set) var passedLatchedEvents = 0

    var isInstalled: Bool { monitor != nil }

    init(panel: MiniplayerPanel) {
        self.panel = panel
    }

    func install() {
        guard monitor == nil else { return }
        scrollOwner = nil
        magnifyOwner = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: Self.routedTypes) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                return self.route(event)
            }
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        scrollOwner = nil
        magnifyOwner = nil
    }

    /// The event's location in screen coordinates, whichever window it was addressed to.
    static func screenLocation(of event: NSEvent) -> NSPoint {
        if let window = event.window {
            return window.convertPoint(toScreen: event.locationInWindow)
        }
        if event.windowNumber == 0 {
            return event.locationInWindow
        }
        if let cg = event.cgEvent {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            return NSPoint(x: cg.location.x, y: primaryHeight - cg.location.y)
        }
        return NSEvent.mouseLocation
    }

    private func isOverCard(_ event: NSEvent) -> Bool {
        guard let panel, let card = panel.cardRectOnScreen else { return false }
        return card.contains(Self.screenLocation(of: event))
    }

    /// (Gesture mode) A gesture that begins while the panel holds the hidden pointer is the panel's when it starts on
    /// the card or just beside it (the pointer travels with the panel; a warp the system hasn't applied yet can leave
    /// it a few points outside). Never farther: a pointer that didn't travel (a failed warp) is not over the panel, and
    /// the page under it keeps its scroll.
    private func claimsNewGesture(_ event: NSEvent) -> Bool {
        if isOverCard(event) { return true }
        guard let panel, panel.cursorAutoHide.hidesCursor, let card = panel.cardRectOnScreen else { return false }
        return card.insetBy(dx: -Self.gestureModeSlack, dy: -Self.gestureModeSlack).contains(Self.screenLocation(of: event))
    }

    static let gestureModeSlack: CGFloat = 24

    /// (PiP QA) The event is addressed to a window of ours that lies ABOVE the panel (Little Arc at the same level, a
    /// card or menu window over the panel's card): it keeps its own gestures. Browser windows are the pages the
    /// panel floats over: they give their events to it.
    private func isAddressedAbovePanel(_ event: NSEvent) -> Bool {
        guard let panel, let window = event.window, window !== panel, !(window is BrowserWindow) else { return false }
        if window.level != panel.level { return window.level.rawValue > panel.level.rawValue }
        let order = NSWindow.windowNumbers(options: [])?.map(\.intValue) ?? []
        guard let above = order.firstIndex(of: window.windowNumber), let own = order.firstIndex(of: panel.windowNumber) else { return false }
        return above < own
    }

    /// Returns nil when the panel took the event, the event otherwise.
    func route(_ event: NSEvent) -> NSEvent? {
        guard let panel, panel.isVisible else { return event }
        if isAddressedAbovePanel(event) { return event }
        let addressedToPanel = event.window === panel
        switch event.type {
        case .scrollWheel:
            let owner = scrollOwner(for: event)
            guard owner == .panel else {
                if isOverCard(event) { passedLatchedEvents += 1 }
                return event
            }
            if addressedToPanel { return event } // its own sendEvent handles it
            consumedEvents += 1
            panel.handleScrollWheel(event)
            return nil
        case .magnify:
            let owner = magnifyOwner(for: event)
            guard owner == .panel else {
                if isOverCard(event) { passedLatchedEvents += 1 }
                return event
            }
            if addressedToPanel { return event }
            consumedEvents += 1
            panel.noteGestureContact() // (2026-12-12) a pinch over the panel does nothing (no resize)
            return nil
        case .beginGesture, .endGesture:
            // The legacy bracket around a pinch / rotate: never let the page behind start a zoom gesture.
            guard magnifyOwner == .panel || isOverCard(event), !addressedToPanel else { return event }
            consumedEvents += 1
            return nil
        default:
            // Smart zoom, rotate, swipe over the panel do nothing (never zoom or navigate the page behind).
            guard isOverCard(event) else { return event }
            if !addressedToPanel { consumedEvents += 1 }
            panel.noteGestureContact()
            return nil
        }
    }

    /// A phased scroll belongs to whoever owned its beginning (its momentum too); an unphased wheel goes by location.
    private func scrollOwner(for event: NSEvent) -> Owner {
        let phase = event.phase
        let momentum = event.momentumPhase
        if phase.isEmpty, momentum.isEmpty {
            return isOverCard(event) ? .panel : .elsewhere
        }
        if phase.contains(.mayBegin) || phase.contains(.began) {
            scrollOwner = claimsNewGesture(event) ? .panel : .elsewhere
        } else if scrollOwner == nil {
            // We never saw this gesture begin (the panel appeared during it): it stays where it began.
            scrollOwner = .elsewhere
        }
        let owner = scrollOwner ?? .elsewhere
        if momentum.contains(.ended) || momentum.contains(.cancelled) {
            scrollOwner = nil
        }
        return owner
    }

    private func magnifyOwner(for event: NSEvent) -> Owner {
        let phase = event.phase
        if phase.isEmpty {
            return isOverCard(event) ? .panel : .elsewhere
        }
        if phase.contains(.mayBegin) || phase.contains(.began) {
            magnifyOwner = claimsNewGesture(event) ? .panel : .elsewhere
        } else if magnifyOwner == nil {
            magnifyOwner = .elsewhere
        }
        let owner = magnifyOwner ?? .elsewhere
        if phase.contains(.ended) || phase.contains(.cancelled) {
            magnifyOwner = nil
        }
        return owner
    }
}
