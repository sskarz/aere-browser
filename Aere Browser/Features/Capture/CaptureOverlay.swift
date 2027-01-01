//
//  CaptureOverlay.swift
//  Aere Browser
//
//  (M14 Capture) The region picker: a layer over the whole window that dims the page in front with a flat ink veil,
//  shows a crosshair, and picks what to capture in one of two ways:
//
//  - Snap (Capture snapping): moving the pointer outlines the part of the page under it (a picture, a card, a code
//    block, a post: `CaptureSnapRules`), with the veil cut out around it and its size beside it. It is forgiving: a
//    part within `CaptureSnapRules.tolerance` of the pointer is found, and an outlined part stays while the pointer
//    is within `stickiness` of it and nothing under the pointer itself replaces it (no flicker at edges and in gaps).
//    Outside the page the parts of the window itself are outlined (the sidebar, a tab, the toolbar, …), and ↑ from
//    any part reaches the page as shown, then the whole window. The outline glides from part to part
//    (`AereMotion.Timing.captureSnap`; instant under Reduce Motion). ↑ grows it to the part around it, ↓ shrinks it
//    back. A click (or Return / Space) captures the outlined part, fitted to its edges, whole even where a page part
//    runs past the screen. A click on bare page keeps picking.
//  - Drag: a rectangle of any size anywhere in the window, drawn with the Scribble pen with its size beside it.
//    Mouse-up on a drag of at least `CaptureImage.minimumRegion` points in each direction finishes: a drag that
//    started in the page gets `onComplete` with the rectangle clamped to the page, in its own coordinates (web view
//    points, top-left origin); one that started outside it gets `onWindowComplete` in this view's coordinates (the
//    window's chrome is in the picture).
//
//  Scrolling scrolls what is under the pointer (the page, the sidebar; the outline follows). Esc (the window's escape
//  handler asks `cancel()`) and a right click cancel. The page below is never reloaded or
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
    static let hint = "Click to capture the outlined part  ·  Drag to pick any area  ·  ↑ ↓ bigger or smaller, up to the whole window"

    /// The page's rectangle in this view's coordinates (nil: the page went away; the overlay cancels itself). With no
    /// page (`pageless`) it is the whole window.
    var target: () -> NSRect? = { nil }
    /// No page in front (the agent chat, a Sketchbook, a note, the start page): everything under the veil is a part of
    /// the window, and every pick and drag is of the window as it is on screen.
    var pageless = false
    /// A drag finished: the rectangle in web view points.
    var onComplete: ((CGRect) -> Void)?
    /// A part of the page was picked (a click, Return or Space on an outlined part).
    var onSnapComplete: ((CaptureSnap) -> Void)?
    /// A part of the window, or a drag reaching past the page, was picked: the rectangle in this view's coordinates.
    var onWindowComplete: ((CGRect) -> Void)?
    /// The parts of the page at a point (web view points). Nil: no snapping.
    var findParts: ((CGPoint) async -> CaptureSnapChain)?
    /// The parts of the window at a point (this view's coordinates), innermost first, ending with the whole window.
    var findWindowParts: ((NSPoint) -> [CaptureWindowPart])?
    /// The view that scrolls when the person scrolls over the veil at a point (this view's coordinates).
    var scrollTarget: (NSPoint) -> NSView? = { _ in nil }
    var onCancel: ((CaptureCancelReason) -> Void)?
    private var hasScheduledTargetRecheck = false
    /// Deferred nil-target rechecks that have completed (tests).
    private(set) var targetRecheckCount = 0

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
    /// The level was chosen with ↑ / ↓: moving the pointer keeps the part while it is still around the pointer.
    private var levelChosen = false
    /// How far (points) the pointer may stray from the outlined part before something nearby replaces it.
    static let stickiness: CGFloat = 12
    /// Where the page was (this view's coordinates) when `snapChain` was measured: the window's parts are kept
    /// relative to it, so a page that moves (the sidebar collapsing, the window resizing) makes them stale.
    private var chainOrigin: CGPoint?
    /// The window's size when `snapChain` was measured (a picker over the window alone).
    private var chainSize: CGSize?
    /// A click is waiting for the parts under it before it captures.
    private(set) var isResolvingClick = false
    /// Queries asked of the page (tests).
    private(set) var snapQueryCount = 0
    /// Whether an answer from the page is still on its way (tests wait on this, not on a fixed time).
    var hasPendingSnapQuery: Bool { queryTask != nil || pendingQuery != nil }

    /// The outlined part, if any (level -1: nothing, over bare page).
    var snapped: CaptureSnap? {
        snapChain.parts.indices.contains(snapLevel) ? snapChain.parts[snapLevel] : nil
    }

    /// The level outlined first for a chain: its innermost part, or nothing over bare page.
    private static func baseLevel(of chain: CaptureSnapChain) -> Int { chain.startsBare ? -1 : 0 }

    // The outline on screen (page points), gliding toward the outlined part.
    private var shownRect: CGRect?
    private var glide: (from: CGRect, to: CGRect, start: CFTimeInterval, duration: TimeInterval)?
    private var glideLink: CADisplayLink?
    private var trackingArea: NSTrackingArea?

    /// Clips the outline to the page (a part can reach past the screen's edge).
    let clipView = CaptureClipView()
    /// The outline of the selection (an accessibility element of its own, so tests read its value).
    let selectionView = CaptureSelectionView()

    /// Pickers that exist (weakly held), so the window's own views can tell one is up.
    private static let pickers = NSHashTable<CaptureOverlayView>.weakObjects()

    /// Whether a picker is up in `window`: the window's own views (tab rows, the address pill) don't light up on hover
    /// under the veil, so the outline isn't fighting their redraws and a captured row looks as it does at rest.
    static func isPicking(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        return pickers.allObjects.contains { $0.pickWindow === window && (!$0.isFinished || $0.holdsHover) }
    }

    /// The window the picker is up in (kept once it fades out of it).
    private weak var pickWindow: NSWindow?
    /// Set while a part of the window is being drawn after the picker ended: the window's views stay unlit until then
    /// (a clicked tab row is captured as it is at rest, not with its hover highlight and close button).
    var holdsHover = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { pickWindow = window }
    }

    /// The window's own views that light up on hover (tab rows, the address pill, icon buttons, …) look again at whether
    /// they should: not while a picker is up in their window (the row the pointer was on when it came up included), and
    /// again once it is gone (the row still under the pointer lights back up).
    static func refreshHover(in view: NSView) {
        for subview in view.subviews {
            (subview as? CaptureHoverQuieting)?.refreshHoverForCapture()
            refreshHover(in: subview)
        }
    }

    /// Tooltips taken off the window's views while a picker is up (they showed over the veil, and showing one sent
    /// every tracking area "exited" and back), to give back when it ends.
    private static let quietedToolTips = NSMapTable<NSView, NSString>.weakToStrongObjects()

    /// Takes the tooltips off the views under `root` (`quiet`), or gives them back.
    static func quietToolTips(in root: NSView, _ quiet: Bool) {
        if quiet {
            func walk(_ view: NSView) {
                // A hidden view shows no tooltip, and one taken off and given back while hidden never came back once it
                // showed again (the dev-mode toolbar under a Sketchbook): hidden views are left alone.
                guard !view.isHidden else { return }
                if let tip = view.toolTip, !tip.isEmpty, !(view is CaptureOverlayView) {
                    quietedToolTips.setObject(tip as NSString, forKey: view)
                    view.toolTip = nil
                }
                view.subviews.forEach(walk)
            }
            walk(root)
        } else {
            // Every view of this window, also one taken out of it meanwhile (a Sketchbook or the chat left the front
            // and the picker went with it): it may come back.
            for view in quietedToolTips.keyEnumerator().allObjects.compactMap({ $0 as? NSView })
            where view.window == nil || view.window === root.window {
                // A view that set a new tooltip of its own meanwhile keeps it.
                if view.toolTip == nil, let tip = quietedToolTips.object(forKey: view) { view.toolTip = tip as String }
                quietedToolTips.removeObject(forKey: view)
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        Self.pickers.add(self)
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
    /// Set for a moment while the picker asks which of the window's views is under a point (it is above them all).
    var passesHitTests = false
    override func hitTest(_ point: NSPoint) -> NSView? {
        isFinished || passesHitTests ? nil : (frame.contains(point) ? self : nil)
    }

    // MARK: Geometry

    private var targetRect: NSRect { target() ?? .zero }

    /// Whether `point` (this view's coordinates) is over the page in front (never without one).
    private func isOverPage(_ point: NSPoint) -> Bool { !pageless && targetRect.contains(point) }

    /// The outline in this view's coordinates.
    private var shownRectInView: NSRect? {
        shownRect.map { $0.offsetBy(dx: targetRect.minX, dy: targetRect.minY) }
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        let area = bounds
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
        // (2026-12-14) AppKit sometimes sends every tracking area of the window "exited" and then "entered" again while
        // the pointer rests (a tooltip or a view redrawing under the veil): the outline stays while the pointer is still
        // over the window.
        if let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { return }
        hover(at: nil)
    }

    /// The pointer is at `point` (this view's coordinates; nil: it left): outlines the part under it.
    func hover(at point: NSPoint?) {
        guard !isFinished, !isDragging, !isResolvingClick else { return }
        guard let point, bounds.contains(point) else {
            pointer = nil
            dropQueries()
            setChain(.empty, at: nil)
            return
        }
        pointer = relative(point)
        if isOverPage(point) {
            query(relative(point))
        } else {
            // The window's own parts are measured at once (no page to ask).
            dropQueries()
            setChain(windowChain(at: relative(point), page: .empty), at: relative(point))
        }
    }

    /// Answers still on their way are for a pointer that left (the window, or the page).
    private func dropQueries() {
        queryGeneration += 1
        queryTask = nil
        pendingQuery = nil
    }

    /// The window's parts at `point` (page points) after the page's own parts (`page`), without repeats: the page as
    /// shown, the sidebar, …, the whole window. Over bare page nothing is outlined at first (↑ reaches them).
    private func windowChain(at point: CGPoint, page: CaptureSnapChain) -> CaptureSnapChain {
        let origin = targetRect.origin
        let viewPoint = CGPoint(x: point.x + origin.x, y: point.y + origin.y)
        var parts = page.parts
        for part in findWindowParts?(viewPoint) ?? [] {
            let frame = part.rect.offsetBy(dx: -origin.x, dy: -origin.y)
            guard !parts.contains(where: { Self.sameBox($0.frame, frame) }) else { continue }
            parts.append(CaptureSnap(frame: frame, visible: frame, scroll: .zero, isPinned: true, label: part.label, isWindow: true))
        }
        let overPage = isOverPage(viewPoint)
        return CaptureSnapChain(parts: parts, startsBare: overPage && page.parts.isEmpty && !parts.isEmpty)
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
            let pageChain = await findParts(point)
            // A newer question (or the end of the picker) makes this answer moot.
            guard let self, !self.isFinished, generation == self.queryGeneration else { return }
            let chain = self.windowChain(at: point, page: pageChain)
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

    /// New parts under the pointer.
    /// - A level chosen with ↑ / ↓ stays while the part it outlines is still there (moving inside a post after ↑ keeps
    ///   the post).
    /// - Stickiness: the outlined part stays while the pointer is within `stickiness` of it and the new innermost part
    ///   is nothing, a part around it, or a part only near the pointer (not under it): no flicker at edges and gaps.
    /// - Otherwise the innermost part is outlined (nothing over bare page).
    private func setChain(_ chain: CaptureSnapChain, at point: CGPoint?) {
        let previous = snapped
        let scrolled = scrolledSinceQuery
        scrolledSinceQuery = false
        let base = Self.baseLevel(of: chain)
        if let previous, levelChosen, let kept = chain.parts.firstIndex(where: { Self.sameBox($0.frame, previous.frame) }) {
            snapChain = chain
            snapLevel = kept
        } else if let previous, let point, !scrolled, Self.sticks(previous, to: chain, base: base, at: point) {
            // The outline stays as it is (its chain too, so ↑ / ↓ still walk from it).
        } else {
            snapChain = chain
            snapLevel = base
            levelChosen = false
        }
        snapPoint = snapped == nil || scrolled ? nil : point
        let moved = chainOrigin != targetRect.origin || (pageless && chainSize != bounds.size)
        chainOrigin = targetRect.origin
        chainSize = bounds.size
        outlineChanged()
        if moved {
            needsLayout = true
            needsDisplay = true
        }
    }

    /// Whether the outlined part `previous` should stay with `chain` newly found at `point` (page points).
    static func sticks(_ previous: CaptureSnap, to chain: CaptureSnapChain, base: Int, at point: CGPoint) -> Bool {
        guard previous.visible.insetBy(dx: -stickiness, dy: -stickiness).contains(point) else { return false }
        if previous.isWindow {
            // The page as shown and the whole window are big boxes: they never hold.
            guard !["page", "window"].contains(previous.label) else { return false }
            // A part of the window (a tab row, a button) holds against the window's bigger parts around it (its section,
            // the sidebar) in the gaps between rows, so the outline doesn't swing out to the section and back at every
            // gap. A page part, another row, or bare page under the pointer replaces it (a click on bare page keeps
            // picking).
            guard chain.parts.indices.contains(base) else { return false }
            let next = chain.parts[base]
            return next.isWindow && !sameBox(next.frame, previous.frame)
                && next.frame.insetBy(dx: -1, dy: -1).contains(previous.frame)
        }
        guard chain.parts.indices.contains(base) else { return true }
        let next = chain.parts[base]
        if sameBox(next.frame, previous.frame) { return false }
        // A part around the outlined one (its padding, its margin): keep the finer one.
        if next.frame.insetBy(dx: -1, dy: -1).contains(previous.frame) { return true }
        // A part found near the pointer, not under it: the outlined one is as near.
        return !next.frame.contains(point)
    }

    static func sameBox(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isFinished else { return }
        // Where the pointer was last seen over the veil (an event's own location, failing that).
        let origin = targetRect.origin
        let at = pointer.map { NSPoint(x: $0.x + origin.x, y: $0.y + origin.y) } ?? convert(event.locationInWindow, from: nil)
        guard let target = scrollTarget(at) else { return }
        target.scrollWheel(with: event)
        // The parts move with the page: what was measured is stale (a click measures again), and once the scroll
        // settles (WebKit scrolls on its own thread, with momentum) the pointer's part is asked for again.
        snapPoint = nil
        scrolledSinceQuery = true
        scrollSettle?.cancel()
        scrollSettle = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.scrollSettleDelay)
            guard let self, !Task.isCancelled, !self.isFinished, !self.isDragging, !self.isResolvingClick,
                  let pointer = self.pointer else { return }
            let origin = self.targetRect.origin
            self.hover(at: NSPoint(x: pointer.x + origin.x, y: pointer.y + origin.y))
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
        guard bounds.contains(point) else {
            cancel()
            return
        }
        anchor = relative(point)
        isDragging = true
        selection = CGRect(origin: anchor!, size: .zero)
        selectionView.setAccessibilityValue("")
        // The hint goes and the outline may now reach past the page.
        redrawOutline()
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
            redrawOutline()
            // A click (the pointer barely moved): the part under it. A thin drag: start over.
            if let anchor, hypot(selection.width, selection.height) < min { clickPart(at: anchor) }
            return
        }
        let page = CGRect(origin: .zero, size: targetRect.size)
        let picked = selection.integral
        // A drag that starts in the page stays the page's (overshooting its edge is clamped to it, as always); one that
        // starts on the window's own parts is the window's.
        if let anchor, !pageless, page.contains(anchor) {
            onComplete?(picked.intersection(page))
        } else {
            // Past the page: the window as it is, chrome and all.
            let origin = targetRect.origin
            onWindowComplete?(picked.offsetBy(dx: origin.x, dy: origin.y).intersection(bounds))
        }
    }

    /// Captures `snap`: a part of the page from the page, a part of the window from the window.
    private func complete(_ snap: CaptureSnap) {
        if snap.isWindow {
            let origin = targetRect.origin
            onWindowComplete?(snap.frame.offsetBy(dx: origin.x, dy: origin.y).intersection(bounds))
        } else {
            onSnapComplete?(snap)
        }
    }

    /// A click at `point` (page points): captures the part outlined there, asking the page first when the outline
    /// isn't of that point (no pointer moves came first, or the page scrolled).
    private func clickPart(at point: CGPoint) {
        if let snap = snapped, let snapPoint, hypot(snapPoint.x - point.x, snapPoint.y - point.y) <= 3,
           queryTask == nil, pendingQuery == nil {
            complete(snap)
            return
        }
        let origin = targetRect.origin
        if !isOverPage(NSPoint(x: point.x + origin.x, y: point.y + origin.y)) {
            // The window's own parts: measured now.
            dropQueries()
            setChain(windowChain(at: point, page: .empty), at: point)
            // Nothing but the window itself under it (the gutter, the edge): keep picking; ↑ reaches the window.
            if let snap = snapped, snapChain.parts.count > 1 || snap.label != "window" { complete(snap) }
            return
        }
        guard findParts != nil else { return }
        isResolvingClick = true
        pendingQuery = nil
        queryTask = nil
        query(point) { [weak self] _ in
            guard let self, !self.isFinished else { return }
            self.isResolvingClick = false
            if let snap = self.snapped { self.complete(snap) }
        }
    }

    override func rightMouseDown(with event: NSEvent) { cancel(.overlayAction) }
    override func otherMouseDown(with event: NSEvent) { cancel(.overlayAction) }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancel(.escape)
        case 126: changeLevel(by: 1)    // ↑: the part around this one
        case 125: changeLevel(by: -1)   // ↓: back to the part inside
        case 36, 76, 49:                // Return, Enter, Space: capture the outlined part
            if !isDragging, !isResolvingClick, let snap = snapped { complete(snap) }
        default: super.keyDown(with: event)
        }
    }

    /// ↑ / ↓: the outline grows to the part around it or shrinks back. True if it moved.
    @discardableResult
    func changeLevel(by delta: Int) -> Bool {
        guard !isFinished, !isDragging, !snapChain.parts.isEmpty else { return false }
        let level = min(max(Self.baseLevel(of: snapChain), snapLevel + delta), snapChain.parts.count - 1)
        guard level != snapLevel else { return false }
        snapLevel = level
        levelChosen = true
        outlineChanged()
        return true
    }

    override func cancelOperation(_ sender: Any?) { cancel(.escape) }

    /// Esc, a right click, a command: the picker goes and nothing is captured.
    func cancel(_ reason: CaptureCancelReason = .overlayAction) {
        guard !isFinished else { return }
        onCancel?(reason)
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
            redrawOutline()
            return
        }
        // (Nightly review) Hovering inside the same part: nothing to redraw, and a glide already on its way there goes on
        // (starting it again each mouse move made it lag behind).
        if let glide, Self.sameBox(glide.to, goal) { return redrawOutline() }
        if glide == nil, !selectionView.isHidden, let shownRect, Self.sameBox(shownRect, goal) { return redrawOutline() }
        selectionView.setAccessibilityValue(Self.value(of: goal))
        selectionView.isHidden = false
        // (2026-12-14) The outline glides between the window's parts as it does between a page's: jumping at once from
        // box to box (28 times a second on a fast sweep over the sidebar) read as choppy even with no frame dropped. A
        // glide already on its way starts again from where the outline is now, so it never jumps back.
        if let from = shownRect, !Self.sameBox(from, goal),
           let plan = AereMotion.plan(.captureSnap, window: window), !plan.reduced {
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
        redrawOutline()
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
        redrawOutline()
    }

    private func stopGlide() {
        if let glide { shownRect = glide.to }
        glide = nil
        glideLink?.invalidate()
        glideLink = nil
    }

    override func layout() {
        super.layout()
        if !isFinished, target() == nil, !hasScheduledTargetRecheck {
            hasScheduledTargetRecheck = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hasScheduledTargetRecheck = false
                guard !self.isFinished else { return }
                self.targetRecheckCount += 1
                if self.target() == nil {
                    self.cancel(.overlayNilTarget)
                }
            }
        }
        // The page moved under the window's parts: they are measured again where the pointer is.
        // Over the window alone the "page" is the whole window: a relayout (the sidebar collapsing, a resize) shows as
        // a new size instead.
        let relaid = chainOrigin.map { $0 != targetRect.origin } == true || (pageless && chainSize != nil && chainSize != bounds.size)
        if relaid, snapChain.parts.contains(where: \.isWindow), !isDragging {
            self.chainOrigin = nil
            chainSize = nil
            snapChain = .empty
            snapLevel = 0
            levelChosen = false
            snapPoint = nil
            pointer = nil
            outlineChanged()
        }
        let clip = outlineClip
        clipView.frame = clip
        if let rect = shownRectInView {
            selectionView.frame = rect.offsetBy(dx: -clip.minX, dy: -clip.minY)
                .insetBy(dx: -CaptureSelectionView.outset, dy: -CaptureSelectionView.outset)
        }
    }

    /// Where the outline may show: a part of the page within the page (it may run past the screen), a part of the
    /// window or a drag anywhere in the window.
    private var outlineClip: NSRect {
        (selection != nil || snapped?.isWindow == true) ? bounds : targetRect
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: Drawing

    /// What the veil shows besides the dimming (this view's coordinates): the clear outline, its size tag and the hint.
    struct Painted: Equatable {
        var outline: NSRect?
        var sizeTag: NSRect?
        /// The size tag's text ("412 × 260"): it can change while its box doesn't.
        var sizeText: String?
        var hint: NSRect?
    }

    /// Where the outline, its size tag and the hint are drawn now.
    private var painted: Painted {
        let page = targetRect
        guard !bounds.isEmpty, !page.isEmpty else { return Painted() }
        var outline = selectionView.isHidden ? nil : shownRectInView?.intersection(outlineClip)
        if let rect = outline, rect.isNull || rect.isEmpty { outline = nil }
        var result = Painted(outline: outline)
        if !isDragging, selection == nil { result.hint = Self.hintBox(within: page, avoiding: outline) }
        if let outline, let whole = shownRectInView {
            let tag = Self.sizeTag(for: whole, visible: outline, within: bounds)
            result.sizeTag = tag.box
            result.sizeText = tag.text.string
        }
        return result
    }

    /// What the last drawing showed (set by `draw`): the changes since are what needs drawing again.
    private var onScreen = Painted()

    /// Redraws only what the outline changed since it was last drawn: the old and new outline with their size tags,
    /// and the hint where it moved. The veil is as big as the window: redrawing all of it on every glide frame (and
    /// every part change over the sidebar) is what made the picker lag over the window's own parts.
    private func redrawOutline() {
        let before = onScreen
        let after = painted
        guard after != before else { return }
        var dirty = NSRect.null
        for rect in [before.outline, after.outline, before.sizeTag, after.sizeTag].compactMap({ $0 }) {
            dirty = dirty.union(rect)
        }
        if before.hint != after.hint {
            for rect in [before.hint, after.hint].compactMap({ $0 }) { dirty = dirty.union(rect) }
        }
        guard !dirty.isNull else { return }
        // A little past the edges: anti-aliasing and the tags' hand-drawn strokes.
        setNeedsDisplay(dirty.insetBy(dx: -4, dy: -4).intersection(bounds))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let area = bounds
        let painted = painted
        onScreen = painted
        guard !area.isEmpty, !targetRect.isEmpty else { return }
        // A flat veil of ink (never a blur or a gradient) over the page, with the selection left clear.
        ctx.saveGState()
        let path = CGMutablePath()
        path.addRect(area)
        if let outline = painted.outline { path.addRect(outline) }
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: false).copy(alpha: 0.22) ?? CGColor(gray: 0, alpha: 0.22))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // The tags are drawn only where they need it (a glide frame redraws only around the outline).
        if let box = painted.hint, box.intersects(dirtyRect) { drawHint(ctx, in: box, dark: dark) }
        if let outline = painted.outline, let whole = shownRectInView {
            let tag = Self.sizeTag(for: whole, visible: outline, within: area)
            if tag.box.intersects(dirtyRect) { drawSizeTag(ctx, tag.text, in: tag.box, dark: dark) }
        }
    }

    private static var hintAttributes: [NSAttributedString.Key: Any] {
        [.font: AereTheme.nsBodyFont(size: 12, weight: .medium), .foregroundColor: AereTheme.Swatch.ink.nsColor]
    }

    private static var sizeTagAttributes: [NSAttributedString.Key: Any] {
        [.font: AereTheme.nsBodyFont(size: 12, weight: .semibold), .foregroundColor: AereTheme.Swatch.ink.nsColor]
    }

    /// The hint's size (measured once: its text never changes).
    private static let hintSize = NSAttributedString(string: hint, attributes: hintAttributes).size()

    /// The hint's paper tag: at the bottom middle of the page (at the top when the outline is down there), or nil when
    /// the page is too small for it.
    private static func hintBox(within area: NSRect, avoiding outline: NSRect?) -> NSRect? {
        let tag = NSSize(width: ceil(hintSize.width) + 24, height: ceil(hintSize.height) + 12)
        guard tag.width < area.width - 16, tag.height * 3 < area.height else { return nil }
        var box = NSRect(x: area.midX - tag.width / 2, y: area.maxY - tag.height - 16, width: tag.width, height: tag.height)
        if let outline, outline.intersects(box.insetBy(dx: -4, dy: -4)) { box.origin.y = area.minY + 16 }
        return box
    }

    private func drawHint(_ ctx: CGContext, in box: NSRect, dark: Bool) {
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: AereTheme.seed(for: "captureHint"), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: 0, lineWidth: AereTheme.hairline)
        NSAttributedString(string: Self.hint, attributes: Self.hintAttributes).draw(at: NSPoint(x: box.minX + 12, y: box.minY + 6))
    }

    /// "412 × 260" on a small paper tag at the selection's lower right (inside the page; above it when there is no
    /// room). The size is the whole selection's, even where a part runs past the screen.
    private static func sizeTag(for whole: NSRect, visible rect: NSRect, within area: NSRect) -> (text: NSAttributedString, box: NSRect) {
        let text = "\(Int(whole.width.rounded())) × \(Int(whole.height.rounded()))"
        // (2026-12-14) Measured once per text: this runs on every pointer move (measuring was most of a move's cost).
        let (string, size): (NSAttributedString, NSSize)
        if let cached = sizeTagCache[text] {
            (string, size) = cached
        } else {
            let made = NSAttributedString(string: text, attributes: sizeTagAttributes)
            (string, size) = (made, made.size())
            if sizeTagCache.count > 400 { sizeTagCache.removeAll(keepingCapacity: true) }
            sizeTagCache[text] = (string, size)
        }
        let tag = NSSize(width: ceil(size.width) + 16, height: ceil(size.height) + 8)
        var origin = NSPoint(x: rect.maxX - tag.width, y: rect.maxY + 6)
        if origin.y + tag.height > area.maxY - 2 { origin.y = rect.minY - tag.height - 6 }
        if origin.y < area.minY + 2 { origin.y = rect.maxY - tag.height - 6 }
        origin.x = min(max(origin.x, area.minX + 2), area.maxX - tag.width - 2)
        return (string, NSRect(origin: origin, size: tag))
    }

    private static var sizeTagCache: [String: (NSAttributedString, NSSize)] = [:]

    private func drawSizeTag(_ ctx: CGContext, _ string: NSAttributedString, in box: NSRect, dark: Bool) {
        let seed = AereTheme.seed(for: "captureSizeLabel")
        ScribbleCardPainter.drawCard(ctx, rect: box, seed: seed, dark: dark, radius: AereTheme.compactCornerRadius,
                                     offset: 0, lineWidth: AereTheme.hairline)
        string.draw(at: NSPoint(x: box.minX + 8, y: box.minY + 4))
    }
}

/// A view of the window that lights up on hover, and doesn't under a capture picker's veil.
@MainActor
protocol CaptureHoverQuieting: AnyObject {
    func refreshHoverForCapture()
}

extension TabRowView: CaptureHoverQuieting {}
extension AddressPillView: CaptureHoverQuieting {}
extension NewTabRowButton: CaptureHoverQuieting {}
extension PressableRowView: CaptureHoverQuieting {}
extension ScribbleIconButton: CaptureHoverQuieting {}
extension PinnedHomeButton: CaptureHoverQuieting {}
extension ProjectTabRowView: CaptureHoverQuieting {}
extension MachineHeadingView: CaptureHoverQuieting {}
extension AgentPaneLinkButton: CaptureHoverQuieting {}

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
