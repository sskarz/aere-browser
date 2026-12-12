//
//  CaptureOverlay.swift
//  Aere Browser
//
//  (M14 Capture) The region picker: a layer over the whole window that dims the page in front with a flat ink veil,
//  shows a crosshair, and picks what to capture in one of two ways:
//
//  - Snap (Capture snapping): moving the pointer outlines the part of the page under it (a picture, a card, a code
//    block, a post: `CaptureSnapRules`), with the veil cut out around it and its size beside it. The outline glides
//    from part to part (`AereMotion.Timing.captureSnap`; instant under Reduce Motion). ↑ grows it to the part around
//    it, ↓ shrinks it back. A click (or Return / Space) captures the outlined part, fitted to its edges, whole even
//    where it runs past the screen. A click where there is no part keeps picking.
//  - Drag: a rectangle of any size, drawn with the Scribble pen with its size beside it. Mouse-up on a drag of at
//    least `CaptureImage.minimumRegion` points in each direction finishes (`onComplete` gets the rectangle in the
//    page's own coordinates: web view points, top-left origin).
//
//  Scrolling scrolls the page under the veil (the outline follows). Esc (the window's escape handler asks
//  `cancel()`), a right click, and a press anywhere outside the page cancel. The page below is never reloaded or
//  touched; the overlay only draws, listens, and asks the page (in Aere's own script world) what is under the pointer.
//
//  The selection is kept relative to the page, so resizing the window while the overlay is up keeps it in place on
//  the page (the overlay lays itself out again from `target`).
//
//  Ids: `aere.captureOverlay` (the layer), `aere.captureSelection` (value = "x,y,w,h" in web view points, empty
//  while nothing is outlined).
//

import AppKit
import SwiftUI

final class CaptureOverlayView: ScribbleDrawnView {
    static let identifier = "aere.captureOverlay"
    /// The hint at the bottom of the page.
    static let hint = "Click to capture the outlined part  ·  Drag to pick any area  ·  ↑ ↓ bigger or smaller"

    /// The page's rectangle in this view's coordinates (nil: the page went away; the overlay cancels itself).
    var target: () -> NSRect? = { nil }
    /// A drag finished: the rectangle in web view points.
    var onComplete: ((CGRect) -> Void)?
    /// A part was picked (a click, Return or Space on an outlined part).
    var onSnapComplete: ((CaptureSnap) -> Void)?
    /// The parts of the page at a point (web view points). Nil: no snapping.
    var findParts: ((CGPoint) async -> CaptureSnapChain)?
    /// The view that scrolls when the person scrolls over the veil (the page).
    var scrollTarget: () -> NSView? = { nil }
    var onCancel: (() -> Void)?

    /// The selection in web view points (relative to the page's top-left); nil before a drag.
    private(set) var selection: CGRect?
    private var anchor: CGPoint?
    private(set) var isDragging = false
    /// Done: takes no more events (it is fading out).
    private(set) var isFinished = false

    // Snap state.
    /// The parts under the pointer, innermost first, and which one is outlined.
    private(set) var snapChain = CaptureSnapChain.empty
    private(set) var snapLevel = 0
    /// Where (page points) `snapChain` was found; nil once the page scrolled or the pointer left.
    private var snapPoint: CGPoint?
    /// The pointer over the page (page points), last seen.
    private var pointer: CGPoint?
    private var queryTask: Task<Void, Never>?
    private var pendingQuery: CGPoint?
    private var queryGeneration = 0
    /// Asks again once a scroll over the veil settles.
    private var scrollSettle: Task<Void, Never>?
    /// A scroll came after the last question was asked: its answer may be of the page before the scroll.
    private var scrolledSinceQuery = false
    static let scrollSettleDelay: UInt64 = 120_000_000
    /// A click is waiting for the parts under it before it captures.
    private(set) var isResolvingClick = false
    /// Queries asked of the page (tests).
    private(set) var snapQueryCount = 0

    /// The outlined part, if any.
    var snapped: CaptureSnap? {
        snapChain.parts.indices.contains(snapLevel) ? snapChain.parts[snapLevel] : nil
    }

    // The outline on screen (page points), gliding toward the outlined part.
    private var shownRect: CGRect?
    private var glide: (from: CGRect, to: CGRect, start: CFTimeInterval, duration: TimeInterval)?
    private var glideLink: CADisplayLink?
    private var trackingArea: NSTrackingArea?

    /// Clips the outline to the page (a part can reach past the screen's edge).
    let clipView = CaptureClipView()
    /// The outline of the selection (an accessibility element of its own, so tests read its value).
    let selectionView = CaptureSelectionView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, Self.identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Capture region")
        setAccessibilityHelp(Self.hint)
        autoresizingMask = [.width, .height]
        clipView.clipsToBounds = true
        addSubview(clipView)
        clipView.addSubview(selectionView)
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

    /// The outline in this view's coordinates.
    private var shownRectInView: NSRect? {
        shownRect.map { $0.offsetBy(dx: targetRect.minX, dy: targetRect.minY) }
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        let area = targetRect
        return CGPoint(x: min(max(point.x, area.minX), area.maxX), y: min(max(point.y, area.minY), area.maxY))
    }

    private func relative(_ point: CGPoint) -> CGPoint {
        let area = targetRect
        return CGPoint(x: point.x - area.minX, y: point.y - area.minY)
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        guard !isDragging else { return }
        hover(at: nil)
    }

    /// The pointer is at `point` (this view's coordinates; nil: it left): outlines the part under it.
    func hover(at point: NSPoint?) {
        guard !isFinished, !isDragging, !isResolvingClick else { return }
        guard let point, targetRect.contains(point) else {
            pointer = nil
            // Answers still on their way are for a pointer that left.
            queryGeneration += 1
            queryTask = nil
            pendingQuery = nil
            setChain(.empty, at: nil)
            return
        }
        pointer = relative(point)
        query(relative(point))
    }

    /// Asks the page for the parts at `point` (page points): one question at a time, the latest point next.
    private func query(_ point: CGPoint, then: ((CaptureSnapChain) -> Void)? = nil) {
        guard let findParts else { return }
        if queryTask != nil, then == nil {
            pendingQuery = point
            return
        }
        queryGeneration += 1
        let generation = queryGeneration
        snapQueryCount += 1
        queryTask = Task { @MainActor [weak self] in
            let chain = await findParts(point)
            // A newer question (or the end of the picker) makes this answer moot.
            guard let self, !self.isFinished, generation == self.queryGeneration else { return }
            self.queryTask = nil
            if !self.isDragging { self.setChain(chain, at: point) }
            if let then {
                self.pendingQuery = nil
                then(chain)
            } else if let next = self.pendingQuery, !self.isDragging {
                self.pendingQuery = nil
                self.query(next)
            }
        }
    }

    /// New parts under the pointer. The outlined level stays when the part it outlines is still there (moving inside
    /// a post after ↑ keeps the post); otherwise the innermost part is outlined.
    private func setChain(_ chain: CaptureSnapChain, at point: CGPoint?) {
        let previous = snapped
        snapChain = chain
        snapPoint = chain.parts.isEmpty || scrolledSinceQuery ? nil : point
        scrolledSinceQuery = false
        if let previous, let kept = chain.parts.firstIndex(where: { Self.sameBox($0.frame, previous.frame) }) {
            snapLevel = kept
        } else {
            snapLevel = 0
        }
        outlineChanged()
    }

    private static func sameBox(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isFinished else { return }
        guard let page = scrollTarget() else { return }
        page.scrollWheel(with: event)
        // The parts move with the page: what was measured is stale (a click measures again), and once the scroll
        // settles (WebKit scrolls on its own thread, with momentum) the pointer's part is asked for again.
        snapPoint = nil
        scrolledSinceQuery = true
        scrollSettle?.cancel()
        scrollSettle = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.scrollSettleDelay)
            guard let self, !Task.isCancelled, !self.isFinished, !self.isDragging, !self.isResolvingClick,
                  let pointer = self.pointer else { return }
            self.query(pointer)
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard !isFinished else { return }
        if isResolvingClick {
            // A new press abandons a click still waiting for the page.
            isResolvingClick = false
            queryGeneration += 1
            queryTask = nil
        }
        let point = convert(event.locationInWindow, from: nil)
        guard targetRect.contains(point) else {
            cancel()
            return
        }
        anchor = relative(point)
        isDragging = true
        selection = CGRect(origin: anchor!, size: .zero)
        selectionView.setAccessibilityValue("")
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isFinished, isDragging, let anchor else { return }
        let point = relative(clamped(convert(event.locationInWindow, from: nil)))
        let rect = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y), width: abs(point.x - anchor.x),
                          height: abs(point.y - anchor.y))
        selection = rect
        // A drag shows its own rectangle (and hides the part outline) once it is more than a click.
        let min = CaptureImage.minimumRegion
        if rect.width >= min || rect.height >= min {
            showDragSelection(rect)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard !isFinished, isDragging, let selection else { return }
        isDragging = false
        let anchor = self.anchor
        self.anchor = nil
        let min = CaptureImage.minimumRegion
        guard selection.width >= min, selection.height >= min else {
            self.selection = nil
            selectionView.setAccessibilityValue("")
            outlineChanged()
            // A click (the pointer barely moved): the part under it. A thin drag: start over.
            if let anchor, hypot(selection.width, selection.height) < min { clickPart(at: anchor) }
            return
        }
        onComplete?(selection.integral.intersection(CGRect(origin: .zero, size: targetRect.size)))
    }

    /// A click at `point` (page points): captures the part outlined there, asking the page first when the outline
    /// isn't of that point (no pointer moves came first, or the page scrolled).
    private func clickPart(at point: CGPoint) {
        if let snap = snapped, let snapPoint, hypot(snapPoint.x - point.x, snapPoint.y - point.y) <= 3,
           queryTask == nil, pendingQuery == nil {
            onSnapComplete?(snap)
            return
        }
        guard findParts != nil else { return }
        isResolvingClick = true
        pendingQuery = nil
        queryTask = nil
        query(point) { [weak self] _ in
            guard let self, !self.isFinished else { return }
            self.isResolvingClick = false
            if let snap = self.snapped { self.onSnapComplete?(snap) }
        }
    }

    override func rightMouseDown(with event: NSEvent) { cancel() }
    override func otherMouseDown(with event: NSEvent) { cancel() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancel()
        case 126: changeLevel(by: 1)    // ↑: the part around this one
        case 125: changeLevel(by: -1)   // ↓: back to the part inside
        case 36, 76, 49:                // Return, Enter, Space: capture the outlined part
            if !isDragging, !isResolvingClick, let snap = snapped { onSnapComplete?(snap) }
        default: super.keyDown(with: event)
        }
    }

    /// ↑ / ↓: the outline grows to the part around it or shrinks back. True if it moved.
    @discardableResult
    func changeLevel(by delta: Int) -> Bool {
        guard !isFinished, !isDragging, !snapChain.parts.isEmpty else { return false }
        let level = min(max(0, snapLevel + delta), snapChain.parts.count - 1)
        guard level != snapLevel else { return false }
        snapLevel = level
        outlineChanged()
        return true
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
        isResolvingClick = false
        queryTask?.cancel()
        queryTask = nil
        pendingQuery = nil
        scrollSettle?.cancel()
        scrollSettle = nil
        stopGlide()
        setAccessibilityHidden(true)
        selectionView.setAccessibilityHidden(true)
    }

    // MARK: Outline

    private func showDragSelection(_ rect: CGRect) {
        selectionView.isHidden = false
        selectionView.setAccessibilityValue(Self.value(of: rect))
        stopGlide()
        shownRect = rect
        needsLayout = true
        needsDisplay = true
    }

    private static func value(of rect: CGRect) -> String {
        "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())),\(Int(rect.width.rounded())),\(Int(rect.height.rounded()))"
    }

    /// The outlined part (or nothing) changed: the outline glides to it.
    private func outlineChanged() {
        guard !isDragging || selection == nil else { return }
        guard let goal = snapped?.frame else {
            stopGlide()
            shownRect = nil
            selectionView.isHidden = true
            selectionView.setAccessibilityValue("")
            needsLayout = true
            needsDisplay = true
            return
        }
        selectionView.setAccessibilityValue(Self.value(of: goal))
        selectionView.isHidden = false
        if let from = shownRect, !Self.sameBox(from, goal), let plan = AereMotion.plan(.captureSnap, window: window), !plan.reduced {
            glide = (from, goal, CACurrentMediaTime(), plan.duration)
            if glideLink == nil {
                let link = displayLink(target: self, selector: #selector(glideTick(_:)))
                link.add(to: .main, forMode: .common)
                glideLink = link
            }
        } else {
            stopGlide()
            shownRect = goal
        }
        needsLayout = true
        needsDisplay = true
    }

    @objc private func glideTick(_ link: CADisplayLink) {
        guard let glide else {
            stopGlide()
            return
        }
        let t = min(1, (CACurrentMediaTime() - glide.start) / max(0.001, glide.duration))
        let p = CGFloat(AereMotion.Curve.fastStart.value(at: t))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        shownRect = CGRect(x: mix(glide.from.minX, glide.to.minX), y: mix(glide.from.minY, glide.to.minY),
                           width: mix(glide.from.width, glide.to.width), height: mix(glide.from.height, glide.to.height))
        if t >= 1 { stopGlide() }
        needsLayout = true
        needsDisplay = true
    }

    private func stopGlide() {
        if let glide { shownRect = glide.to }
        glide = nil
        glideLink?.invalidate()
        glideLink = nil
    }

    override func layout() {
        super.layout()
        if target() == nil, !isFinished {
            DispatchQueue.main.async { [weak self] in self?.cancel() }
        }
        clipView.frame = targetRect
        if let rect = shownRect {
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
        let outline = selectionView.isHidden ? nil : shownRectInView?.intersection(area)
        // A flat veil of ink (never a blur or a gradient) over the page, with the selection left clear.
        ctx.saveGState()
        let path = CGMutablePath()
        path.addRect(area)
        if let outline, !outline.isNull, !outline.isEmpty { path.addRect(outline) }
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: false).copy(alpha: 0.22) ?? CGColor(gray: 0, alpha: 0.22))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        if !isDragging, selection == nil { drawHint(ctx, within: area, avoiding: outline, dark: dark) }
        guard let rect = shownRectInView, let outline, !outline.isNull, !outline.isEmpty else { return }
        drawSizeLabel(ctx, for: rect, visible: outline, within: area, dark: dark)
    }

    /// The hint, on a paper tag at the bottom middle of the page (at the top when the outline is down there).
    private func drawHint(_ ctx: CGContext, within area: NSRect, avoiding outline: NSRect?, dark: Bool) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 12, weight: .medium),
            .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ]
        let string = NSAttributedString(string: Self.hint, attributes: attributes)
        let size = string.size()
        let tag = NSSize(width: ceil(size.width) + 24, height: ceil(size.height) + 12)
        guard tag.width < area.width - 16, tag.height * 3 < area.height else { return }
        var box = NSRect(x: area.midX - tag.width / 2, y: area.maxY - tag.height - 16, width: tag.width, height: tag.height)
        if let outline, outline.intersects(box.insetBy(dx: -4, dy: -4)) { box.origin.y = area.minY + 16 }
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: AereTheme.seed(for: "captureHint"), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: 0, lineWidth: AereTheme.hairline)
        string.draw(at: NSPoint(x: box.minX + 12, y: box.minY + 6))
    }

    /// "412 × 260" on a small paper tag at the selection's lower right (inside the page; above it when there is no
    /// room). The size is the whole selection's, even where a part runs past the screen.
    private func drawSizeLabel(_ ctx: CGContext, for whole: NSRect, visible rect: NSRect, within area: NSRect, dark: Bool) {
        let text = "\(Int(whole.width.rounded())) × \(Int(whole.height.rounded()))"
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

/// Holds the outline and clips it to the page. Takes no clicks.
final class CaptureClipView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
