//
//  CaptureOverlay.swift
//  Aere Browser
//
//  (M14 Capture) The region picker: a layer over the whole window that dims the page in front with a flat ink veil,
//  shows a crosshair, and lets the person drag a rectangle (drawn with the Scribble pen, with its size beside it).
//
//  Mouse-up on a drag of at least `CaptureImage.minimumRegion` points in each direction finishes (`onComplete` gets
//  the rectangle in the page's own coordinates: web view points, top-left origin). Esc (the window's escape handler
//  asks `cancel()`), a right click, and a press anywhere outside the page cancel. A press inside the page that is
//  never dragged just starts over. The page below is never reloaded or touched; the overlay only draws and listens.
//
//  The selection is kept relative to the page, so resizing the window while the overlay is up keeps it in place on
//  the page (the overlay lays itself out again from `target`).
//
//  Ids: `aere.captureOverlay` (the layer), `aere.captureSelection` (value = "x,y,w,h" in web view points, empty
//  until a drag starts).
//

import AppKit
import QuartzCore
import SwiftUI

final class CaptureOverlayView: ScribbleDrawnView {
    static let identifier = "aere.captureOverlay"

    /// The page's rectangle in this view's coordinates (nil: the page went away; the overlay cancels itself).
    var target: () -> NSRect? = { nil }
    /// A drag finished: the rectangle in web view points.
    var onComplete: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    /// The selection in web view points (relative to the page's top-left); nil before a drag.
    private(set) var selection: CGRect?
    private var anchor: CGPoint?
    private(set) var isDragging = false
    /// Done: takes no more events (it is fading out).
    private(set) var isFinished = false

    /// The outline of the selection (an accessibility element of its own, so tests read its value).
    let selectionView = CaptureSelectionView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, Self.identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Capture region")
        autoresizingMask = [.width, .height]
        addSubview(selectionView)
        selectionView.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { isFinished ? nil : (frame.contains(point) ? self : nil) }

    // MARK: Geometry

    private var targetRect: NSRect { target() ?? .zero }

    /// The selection in this view's coordinates.
    private var selectionRect: NSRect? {
        guard let selection else { return nil }
        return selection.offsetBy(dx: targetRect.minX, dy: targetRect.minY)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        let area = targetRect
        return CGPoint(x: min(max(point.x, area.minX), area.maxX), y: min(max(point.y, area.minY), area.maxY))
    }

    private func relative(_ point: CGPoint) -> CGPoint {
        let area = targetRect
        return CGPoint(x: point.x - area.minX, y: point.y - area.minY)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard !isFinished else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard targetRect.contains(point) else {
            cancel()
            return
        }
        anchor = relative(point)
        isDragging = true
        setSelection(CGRect(origin: anchor!, size: .zero), visible: false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isFinished, isDragging, let anchor else { return }
        let point = relative(clamped(convert(event.locationInWindow, from: nil)))
        setSelection(CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y), width: abs(point.x - anchor.x),
                            height: abs(point.y - anchor.y)), visible: true)
    }

    override func mouseUp(with event: NSEvent) {
        guard !isFinished, isDragging, let selection else { return }
        isDragging = false
        anchor = nil
        let min = CaptureImage.minimumRegion
        guard selection.width >= min, selection.height >= min else {
            // A click, not a drag: start over.
            self.selection = nil
            selectionView.isHidden = true
            selectionView.setAccessibilityValue("")
            needsDisplay = true
            return
        }
        onComplete?(selection.integral.intersection(CGRect(origin: .zero, size: targetRect.size)))
    }

    override func rightMouseDown(with event: NSEvent) { cancel() }
    override func otherMouseDown(with event: NSEvent) { cancel() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { cancel() }

    /// Esc, a right click, a press outside the page, a command: the picker goes and nothing is captured.
    func cancel() {
        guard !isFinished else { return }
        onCancel?()
    }

    /// The overlay is leaving (completed or cancelled): no more events.
    func markFinished() {
        isFinished = true
        isDragging = false
        setAccessibilityHidden(true)
        selectionView.setAccessibilityHidden(true)
    }

    // MARK: Selection

    private func setSelection(_ rect: CGRect, visible: Bool) {
        selection = rect
        selectionView.isHidden = !visible
        let value = "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())),\(Int(rect.width.rounded())),\(Int(rect.height.rounded()))"
        selectionView.setAccessibilityValue(visible ? value : "")
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if target() == nil, !isFinished {
            DispatchQueue.main.async { [weak self] in self?.cancel() }
        }
        if let rect = selectionRect {
            selectionView.frame = rect.insetBy(dx: -CaptureSelectionView.outset, dy: -CaptureSelectionView.outset)
        }
    }

    override func resetCursorRects() {
        addCursorRect(targetRect, cursor: .crosshair)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let area = targetRect
        guard !area.isEmpty else { return }
        // A flat veil of ink (never a blur or a gradient) over the page, with the selection left clear.
        ctx.saveGState()
        let path = CGMutablePath()
        path.addRect(area)
        if let rect = selectionRect { path.addRect(rect) }
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: false).copy(alpha: 0.22) ?? CGColor(gray: 0, alpha: 0.22))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        guard let rect = selectionRect, selectionView.isHidden == false else { return }
        drawSizeLabel(ctx, for: rect, within: area, dark: dark)
    }

    /// "412 × 260" on a small paper tag at the selection's lower right (inside the page; above it when there is no room).
    private func drawSizeLabel(_ ctx: CGContext, for rect: NSRect, within area: NSRect, dark: Bool) {
        let text = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 12, weight: .semibold),
            .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let tag = NSSize(width: ceil(size.width) + 16, height: ceil(size.height) + 8)
        var origin = NSPoint(x: rect.maxX - tag.width, y: rect.maxY + 6)
        if origin.y + tag.height > area.maxY - 2 { origin.y = rect.minY - tag.height - 6 }
        if origin.y < area.minY + 2 { origin.y = rect.maxY - tag.height - 6 }
        origin.x = min(max(origin.x, area.minX + 2), area.maxX - tag.width - 2)
        let box = NSRect(origin: origin, size: tag)
        let seed = AereTheme.seed(for: "captureSizeLabel")
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: seed, dark: dark, radius: AereTheme.compactCornerRadius,
                                     offset: 0, lineWidth: AereTheme.hairline)
        string.draw(at: NSPoint(x: box.minX + 8, y: box.minY + 4))
    }
}

/// The hand-drawn outline of the selection. Takes no clicks; its accessibility value is the rectangle.
final class CaptureSelectionView: ScribbleDrawnView {
    static let identifier = "aere.captureSelection"
    /// The outline is drawn this far outside the selection, so it never covers the picture's edge.
    static let outset: CGFloat = 2

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, Self.identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Selection")
        setAccessibilityValue("")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 4, bounds.height > 4 else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let path = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 1), radius: 2,
                                                seed: AereTheme.seed(for: Self.identifier), outline: true).cgPath
        // Paper under ink so the outline reads on any page.
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line + 2)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.strokePath()
    }
}
