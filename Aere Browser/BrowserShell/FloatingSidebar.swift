//
//  FloatingSidebar.swift
//  Aere Browser
//
//  (M13a) The collapsed sidebar, as Arc and Zen hide theirs, drawn in Scribble: the sidebar and the header (traffic lights, back / forward / reload) hide and the page card
//  takes the whole window inside the Space bezel. Pointing at the sidebar's edge of
//  the window (a 10 pt strip, left or right with the sidebar) slides the sidebar in as a floating card over the
//  page (ink outline, checker shadow; the page doesn't reflow). It slides out 0.35 s after the pointer leaves it (BrowserRootView's floating slide:
//  real frames moved from a display link; the way out speeds up so it is seen leaving, #880).
//
//  What keeps it out: an overlay card opened from it (profile switcher, archive, downloads…), a press, a drag or a
//  resize in it. With Reduce Motion it appears and goes without sliding.
//
//  The pointer reaches `FloatingSidebarController.pointerMoved(to:)` two ways: mouse-moved events through
//  `BrowserWindow.pointerEventInterceptor` (what tests synthesize), and, in the real app, a root-view tracking area
//  that works while the app is in the background too.
//

import AppKit
import Foundation
import SwiftUI

@MainActor
final class FloatingSidebarController {
    /// The strip along the window's edge that brings the sidebar in.
    /// As wide as the gap round the page card, so the strip never reaches into the card.
    static let edgeWidth: CGFloat = BrowserRootView.outerEdge
    /// How long the sidebar stays after the pointer leaves it.
    static let hideDelay: TimeInterval = 0.35

    private enum Hold {
        /// Revealed by the pointer: hides when the pointer leaves.
        case none
        /// An overlay card opened from the sidebar is up: hides only after it closes.
        case overlay
    }

    private unowned let root: BrowserRootView
    private var hold = Hold.none
    private var hideGeneration = 0
    /// A hide is scheduled (tests wait on it).
    private(set) var isHidePending = false

    init(root: BrowserRootView) {
        self.root = root
    }

    func reset() {
        hold = .none
        cancelHide()
    }

    /// The pointer moved to `point` (root-view coordinates).
    func pointerMoved(to point: NSPoint) {
        guard root.floatsSidebar else { return }
        guard root.isSidebarRevealed else {
            // (M13a QA, #207) Not under a card laid over the window (History, Peek…): it would slide in beneath the
            // card's backdrop, out of reach, and stay after the card closed.
            // (Round 3) Nor under a Space swipe or slide: revealing lands it (`onWillChangeSidebar`).
            // (#884) Back over the part of the sidebar still on screen while it slides out brings it back from there.
            let overLeaving = root.isFloatingSlideActive && root.sidebar.frame.intersection(root.bounds).contains(point)
            if root.overlay == nil, !root.isSpaceSwipeActive(), root.bounds.contains(point),
               root.floatingEdgeZone.contains(point) || overLeaving {
                hold = .none
                root.setSidebarRevealed(true)
            }
            return
        }
        let over = root.floatingSidebarFrame.insetBy(dx: -6, dy: -6).contains(point) || root.floatingEdgeZone.contains(point)
        if over {
            cancelHide()
        } else if hold == .none {
            scheduleHide()
        }
    }

    /// The pointer left the window.
    func pointerLeftWindow() {
        // (Tabs on top, full screen) It is over the menu bar, which came with the tabs: they go when that goes.
        guard root.floatsSidebar, root.isSidebarRevealed, hold == .none, !(root.tabsOnTop && root.fullScreenBars.isWatching) else { return }
        scheduleHide()
    }

    /// An overlay card is about to open anchored to the sidebar: show it (instantly) and keep it while the card is up.
    func holdForOverlay() {
        guard root.floatsSidebar else { return }
        cancelHide()
        hold = .overlay
        if !root.isSidebarRevealed {
            root.setSidebarRevealed(true)
        }
    }

    func overlayDidDismiss() {
        guard root.floatsSidebar, hold == .overlay else { return }
        hold = .none
        scheduleHide()
    }

    private func scheduleHide() {
        guard !isHidePending else { return }
        isHidePending = true
        hideGeneration += 1
        let generation = hideGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay) { [weak self] in
            MainActor.assumeIsolated { self?.fireHide(generation) }
        }
    }

    private func cancelHide() {
        isHidePending = false
        hideGeneration += 1
    }

    private func fireHide(_ generation: Int) {
        guard generation == hideGeneration, isHidePending else { return }
        isHidePending = false
        guard root.floatsSidebar, root.isSidebarRevealed, hold != .overlay, root.overlay == nil else { return }
        // A press or drag in the sidebar keeps it (the next pointer move schedules again).
        if root.sidebar.press != nil || root.sidebar.dragState != nil || root.resizeHandle.isDragging { return }
        // (Round 3) A Space swipe from the revealed sidebar keeps it up; it goes once the swipe has settled.
        if root.isSpaceSwipeActive() { scheduleHide(); return }
        // In the app, a pointer resting over the sidebar keeps it (no move event says so). Not under the test host,
        // where the real pointer is wherever the owner left it.
        if !AereLaunchOptions.current.isXCTestHost, let window = root.window {
            let point = root.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if root.floatingSidebarFrame.contains(point) { return }
        }
        hold = .none
        root.setSidebarRevealed(false)
    }
}

/// The floating sidebar's hard checker shadow (below-right of it, like every Scribble card).
final class FloatingSidebarShadowView: ScribbleDrawnView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.floatingSidebarShadow")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let path = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: SidebarView.floatingRadius,
                                                seed: AereTheme.seed(for: "floatingSidebar"), wobble: 0.5,
                                                outline: false, anchored: true).cgPath
        ScribbleTexture.fillChecker(ctx, area: path, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
    }
}

/// (2026-12-18) The floating sidebar's ink outline, above the sidebar and a Space slide's preview (below the header):
/// rows and the next Space's look sliding across the card's edge go under it, not over it.
final class FloatingSidebarOutlineView: ScribbleDrawnView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.floatingSidebarOutline")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        SidebarView.strokeFloatingOutline(ctx, in: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

extension BrowserRootView {
    // (M13a) Real-app pointer tracking for the collapsed sidebar: a tracking area over the whole window that works while
    // the app is inactive. Not under the test host, where only synthesized events may move the sidebar.
    func updateFloatingTrackingArea() {
        if let area = floatingTrackingArea { removeTrackingArea(area) }
        floatingTrackingArea = nil
        guard floatsSidebar, !AereLaunchOptions.current.isXCTestHost else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: ["aere": "floating"])
        addTrackingArea(area)
        floatingTrackingArea = area
    }
}
