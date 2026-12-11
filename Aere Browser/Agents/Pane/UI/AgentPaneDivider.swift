//
//  AgentPaneDivider.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The Agent pane's width and the handle that resizes it (`aere.agentPane.divider`), the same
//  rules as the sidebar's handle (SidebarResize.swift): a strip in the 8 pt gap between the page card and the pane,
//  invisible until pointed at, then a short ink stroke (red while pressed); dragging changes the width between
//  `AgentPaneWidth.minimum` and `.maximum`; the page card always keeps `SidebarWidth.minimumPageWidth`; a double click
//  resets the width. The width is one `AereSettings` value (`aere.agentPane.width`) every window follows.
//

import AppKit
import Foundation
import SwiftUI

enum AgentPaneWidth {
    /// The mockup's ≈ 350 pt, rounded up so a 360 pt pane keeps the composer's chips on one line.
    static let `default`: CGFloat = 360
    /// The narrowest the header (agent picker, New Chat, close) and the chips still fit in.
    static let minimum: CGFloat = 280
    static let maximum: CGFloat = 720

    /// `width` limited to the allowed range and, with `sharedWidth` (the page card's width without the pane, 0 =
    /// unknown), to what leaves the page card its minimum. In a window too narrow for both minimums the pane gives way
    /// (down to nothing) so the page keeps its room.
    static func clamp(_ width: CGFloat, sharedWidth: CGFloat = 0) -> CGFloat {
        guard width.isFinite else { return Self.default }
        var upper = maximum
        if sharedWidth > 0 {
            let room = sharedWidth - BrowserRootView.outerEdge - SidebarWidth.minimumPageWidth
            upper = min(maximum, max(0, room))
        }
        return min(max(width, min(minimum, upper)), upper)
    }
}

extension AereSettings {
    /// The Agent pane's width in points, shared by every window (absent = the default).
    static let agentPaneWidthKey = "aere.agentPane.width"

    var agentPaneWidth: CGFloat {
        guard let stored = defaults.object(forKey: Self.agentPaneWidthKey) as? Double, stored.isFinite else {
            return AgentPaneWidth.default
        }
        return AgentPaneWidth.clamp(CGFloat(stored))
    }

    func setAgentPaneWidth(_ width: CGFloat) {
        let clamped = AgentPaneWidth.clamp(width)
        guard clamped != agentPaneWidth else { return }
        if clamped == AgentPaneWidth.default {
            defaults.removeObject(forKey: Self.agentPaneWidthKey)
        } else {
            defaults.set(Double(clamped), forKey: Self.agentPaneWidthKey)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

/// The strip in the gap between the page card and the Agent pane that resizes the pane.
final class AgentPaneDivider: ScribbleDrawnView {
    static let thickness: CGFloat = 10

    private(set) var isHovering = false
    private(set) var isDragging = false
    private var trackingArea: NSTrackingArea?
    private var session: (startX: CGFloat, startWidth: CGFloat, direction: CGFloat, moved: Bool)?
    /// Drags that changed the width / double clicks that reset it (tests).
    private(set) var dragCount = 0
    private(set) var resetCount = 0

    private var root: BrowserRootView? { superview as? BrowserRootView }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.divider", label: "Resize Agent Pane")
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        toolTip = "Drag to resize the Agent pane. Double-click to reset."
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var cursor: NSCursor { .resizeLeftRight }

    func updateAccessibilityValue(width: CGFloat) {
        let value = "\(Int(width.rounded()))"
        if accessibilityValue() as? String != value { setAccessibilityValue(value) }
    }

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

    override func hitTest(_ point: NSPoint) -> NSView? { isHidden ? nil : super.hitTest(point) }

    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown, let root else { return }
        if event.clickCount == 2 {
            resetCount += 1
            AereSettings.shared.setAgentPaneWidth(AgentPaneWidth.default)
            root.agentPaneWidth = AgentPaneWidth.default
            return
        }
        let x = root.convert(event.locationInWindow, from: nil).x
        // Pane on the right: dragging left widens it.
        session = (x, root.effectiveAgentPaneWidth, root.isAgentPaneOnLeft ? 1 : -1, false)
        isDragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = session, let root else { return }
        let x = root.convert(event.locationInWindow, from: nil).x
        current.moved = true
        session = current
        root.agentPaneWidth = AgentPaneWidth.clamp(current.startWidth + current.direction * (x - current.startX))
    }

    override func mouseUp(with event: NSEvent) {
        guard let finished = session else { return }
        session = nil
        isDragging = false
        needsDisplay = true
        guard finished.moved, let root else { return }
        dragCount += 1
        // What the window shows is what every window gets (a window too small for it limits only itself).
        root.agentPaneWidth = root.effectiveAgentPaneWidth
        AereSettings.shared.setAgentPaneWidth(root.agentPaneWidth)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovering || isDragging, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let length = min(56, bounds.height * 0.5)
        let x = bounds.midX
        let a = CGPoint(x: x, y: bounds.midY - length / 2), b = CGPoint(x: x, y: bounds.midY + length / 2)
        let points = ScribblePen.linePoints(from: a, to: b, seed: AereTheme.seed(for: "agentPaneDivider"), wobble: 0.6)
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        ctx.setLineCap(.round)
        ctx.setLineWidth(AereTheme.line * 1.4)
        ctx.setStrokeColor((isDragging ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.strokePath()
    }
}

/// The Agent pane's key: ⇧⌘A (free in Aere and not reserved by macOS; the design's choice).
enum AgentPaneShortcut {
    static let combo = KeyCombo("a", [.command, .shift])
}
