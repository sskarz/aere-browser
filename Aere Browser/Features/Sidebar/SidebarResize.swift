//
//  SidebarResize.swift
//  Aere Browser
//
//  A resizable sidebar, copying Zen (docs/features/ui-fixes-sidebar-layout.md has the source references): a handle on
//  the sidebar's inner edge (`aere.sidebarResizeHandle`) drags the width between a minimum and a maximum; dragging
//  below a collapse threshold folds the sidebar away (Zen: into its compact sidebar; here: collapsed, which floats too),
//  dragging back out brings it back; a double click resets the width. The width is one `AereSettings` value that
//  every window follows. Drawn in Scribble: invisible until pointed at, then a short ink stroke with the accent red
//  like a text cursor while it is pressed.
//

import AppKit
import Foundation
import SwiftUI

enum SidebarWidth {
    /// Aere's own default (Zen: 230 on macOS).
    static let `default`: CGFloat = 252
    /// The narrowest the header (traffic lights, toggle, back / forward / reload) and the footer still fit in
    /// (Zen: 169 on macOS, 0.73 of its default; here 0.78, set by the header).
    static let minimum: CGFloat = 196
    /// The widest (Zen: `zen.view.sidebar-expanded.max-width` = 500).
    static let maximum: CGFloat = 500
    /// Dragging narrower than this folds the sidebar away (Zen: `kCollapseSidebarWidth` = 60).
    static let collapseThreshold: CGFloat = 60
    /// The page card always keeps at least this much room (Zen has no such rule; a small window with a wide
    /// sidebar would otherwise leave the page a sliver).
    static let minimumPageWidth: CGFloat = 300

    /// `width` limited to the allowed range, and in a window of `windowWidth` (0 = unknown) to what leaves the page its room.
    static func clamp(_ width: CGFloat, windowWidth: CGFloat = 0) -> CGFloat {
        guard width.isFinite else { return Self.default }
        var upper = maximum
        if windowWidth > 0 {
            let room = windowWidth - 2 * BrowserRootView.bezelThickness - 6 - minimumPageWidth
            upper = min(maximum, max(0, room))
        }
        // A window too narrow for the minimum sidebar and the page's minimum: the sidebar gives way (down to
        // nothing) so the page card keeps its room. Real windows can't get that small (minSize 560).
        return min(max(width, min(minimum, upper)), upper)
    }
}

extension AereSettings {
    /// The sidebar's width in points, shared by every window (absent = the default).
    static let sidebarWidthKey = "aere.layout.sidebarWidth"

    var sidebarWidth: CGFloat {
        guard let stored = defaults.object(forKey: Self.sidebarWidthKey) as? Double, stored.isFinite else {
            return SidebarWidth.default
        }
        return SidebarWidth.clamp(CGFloat(stored))
    }

    func setSidebarWidth(_ width: CGFloat) {
        let clamped = SidebarWidth.clamp(width)
        guard clamped != sidebarWidth else { return }
        if clamped == SidebarWidth.default {
            defaults.removeObject(forKey: Self.sidebarWidthKey)
        } else {
            defaults.set(Double(clamped), forKey: Self.sidebarWidthKey)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

/// A strip on the edge of a part of the window that resizes it when dragged: invisible until pointed at, then a short ink
/// stroke (red while pressed).
class EdgeHandleView: ScribbleDrawnView {
    static let thickness: CGFloat = 10

    private(set) var isHovering = false
    var isDragging = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?
    private let seedName: String

    init(identifier: String, label: String, toolTip: String, seedName: String) {
        self.seedName = seedName
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        self.toolTip = toolTip
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The cursor over the handle (tests read it; the real one comes from the cursor rect).
    var cursor: NSCursor { .resizeLeftRight }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(bounds, cursor: cursor)
    }

    override func layout() {
        super.layout()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeAlways)
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    private func setHovering(_ on: Bool) {
        guard on != isHovering else { return }
        isHovering = on
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isHidden ? nil : super.hitTest(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovering || isDragging, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let length = min(56, bounds.height * 0.5)
        let x = bounds.midX
        let a = CGPoint(x: x, y: bounds.midY - length / 2), b = CGPoint(x: x, y: bounds.midY + length / 2)
        let points = ScribblePen.linePoints(from: a, to: b, seed: AereTheme.seed(for: seedName), wobble: 0.6)
        let path = ScribblePen.curve(through: points).cgPath
        ctx.addPath(path)
        ctx.setLineCap(.round)
        ctx.setLineWidth(AereTheme.line * 1.4)
        ctx.setStrokeColor((isDragging ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.strokePath()
    }
}

/// The strip straddling the sidebar's inner edge that resizes it.
final class SidebarResizeHandle: EdgeHandleView {
    unowned let root: BrowserRootView

    private struct Session {
        var startX: CGFloat
        var startWidth: CGFloat
        /// +1 for a left sidebar (dragging right widens), -1 for a right one.
        var direction: CGFloat
        /// The drag folded the sidebar away; going back past the threshold brings it back (Zen's `reveal`).
        var foldedAway = false
        var moved = false
    }
    private var session: Session?

    init(root: BrowserRootView) {
        self.root = root
        super.init(identifier: "aere.sidebarResizeHandle", label: "Resize Sidebar",
                   toolTip: "Drag to resize the sidebar. Double-click to reset.", seedName: "sidebarHandle")
        updateAccessibilityValue()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func updateAccessibilityValue() {
        setAccessibilityValue("\(Int(root.effectiveSidebarWidth.rounded()))")
    }

    // MARK: Dragging

    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown else { return }
        if event.clickCount == 2 {
            AereSettings.shared.setSidebarWidth(SidebarWidth.default)
            return
        }
        let x = root.convert(event.locationInWindow, from: nil).x
        session = Session(startX: x, startWidth: root.effectiveSidebarWidth, direction: root.isSidebarOnRight ? -1 : 1)
        isDragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = session else { return }
        let x = root.convert(event.locationInWindow, from: nil).x
        let proposed = current.startWidth + current.direction * (x - current.startX)
        current.moved = true
        defer { session = current }
        if current.foldedAway {
            // Folded away by this drag: nothing until the pointer is back out past the threshold.
            guard proposed >= SidebarWidth.collapseThreshold else { return }
            current.foldedAway = false
            root.setSidebarCollapsed(false, animated: true)
        } else if proposed < SidebarWidth.collapseThreshold, !root.floatsSidebar {
            // Zen: the width goes back to what it was and the sidebar folds away.
            root.liveSidebarWidth = current.startWidth
            current.foldedAway = true
            root.setSidebarCollapsed(true, animated: true)
            (window?.windowController as? BrowserWindowController)?.noteMove(.hide)
            return
        }
        root.liveSidebarWidth = proposed
    }

    override func mouseUp(with event: NSEvent) {
        guard let finished = session else { return }
        session = nil
        isDragging = false
        root.sidebarResizeEnded(changed: finished.moved)
    }
}
