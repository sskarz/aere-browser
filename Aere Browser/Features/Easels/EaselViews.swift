//
//  EaselViews.swift
//  Aere Browser
//
//  (M6, F4.5) Easels: a Space's free-form board of text notes, freehand ink and web clips, shown in the page
//  card when its sidebar row is selected. Everything is AppKit so tests can find, press and drag it:
//
//    EaselCanvasView (aere.easelCanvas)
//    ├── tool row: add text, draw (toggle), delete selected, undo, stroke count
//    └── EaselBoardView — paper, the strokes, the stroke being drawn
//        ├── EaselTextCardView (aere.easelTextCard.<i>) — grip to drag + an editable text field
//        └── EaselClipCardView (aere.easelClipCard.<i>) — page snapshot + title; click opens/focuses the page
//
//  The canvas owns the document while it is shown: every change goes through `commit`, which keeps an undo
//  history and hands the new document and the history to `onChange` (the Workspace saves both). (M15b) The
//  history is saved with the Easel (≤ 50 steps, ≤ 512 KB estimated), so undo works after leaving the canvas, in
//  another window and after a relaunch. Cards have a resize handle (aere.easelTextResize.<i> /
//  aere.easelClipResize.<i>), clip pictures are files loaded off the main thread, and ink records pen pressure
//  (tablet pressure, or Force Touch pressure through `pressureChange`): a stroke whose pressure varied is drawn
//  thinner and thicker along its length. Strokes are drawn with ScribblePen's curve through the recorded points.
//

import AppKit
import Foundation
import SwiftUI

/// The sidebar row of an Easel: board glyph + name; selected like a tab row (NoteRowView.swift).
final class EaselRowView: GlyphItemRowView {
    init(itemID: UUID) {
        super.init(itemID: itemID, glyph: .easel, kind: "easel", closeLabel: "Close Sketchbook") { "aere.easelRow.\($0)" }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

// MARK: - Canvas

/// (Easel canvas round) A continuous canvas: the board is only as big as the window area it fills (the viewport) and
/// shows the part of an endless plane at `scroll` (the canvas point at its top-left) magnified by `zoom`. Content may
/// sit at any coordinate, negative ones too; nothing is shifted when the canvas grows, because the saved coordinates
/// are canvas points and a scroll position is one too. The scrollable `extentRect` is the content plus half a
/// viewport of margin on every side, plus the first screen. Only cards that touch the viewport are in the view tree
/// and only ink in the dirty rectangle is drawn, so nothing is canvas-sized.
final class EaselCanvasView: FlippedView, NSTextFieldDelegate {
    let easelID: UUID
    private(set) var document: EaselDocument {
        didSet { contentBoundsValid = false }
    }
    /// Every committed change with the undo history (the Workspace saves both).
    var onChange: ((EaselDocument, [EaselDocument]) -> Void)?
    /// A clip card was clicked.
    var onOpenClip: ((URL) -> Void)?
    /// (M15b) Where a clip's picture file is, and who reads it.
    private let imageURL: ((String) -> URL?)?
    private let imageStore: EaselImageStore?

    let addTextButton = ScribbleIconButton(glyph: .text, identifier: "aere.easelAddTextButton", label: "Add Text")
    let drawToolButton = ScribbleIconButton(glyph: .pen, identifier: "aere.easelDrawToolButton", label: "Draw")
    let deleteButton = ScribbleIconButton(glyph: .close, identifier: "aere.easelDeleteButton", label: "Delete Selected")
    let undoButton = ScribbleIconButton(glyph: .undo, identifier: "aere.easelUndoButton", label: "Undo")
    let strokeCountLabel = ScribbleLabels.body("", size: 11)
    /// (Easel canvas round) "250%": the canvas zoom.
    let zoomLabel = ScribbleLabels.body("100%", size: 11)
    private let titleLabel: NSTextField
    let board = EaselBoardView()
    let horizontalIndicator = EaselScrollIndicator(axis: .horizontal)
    let verticalIndicator = EaselScrollIndicator(axis: .vertical)
    /// (M15 follow-up, #362) "This Easel couldn't be read" when the saved document was damaged.
    let damageNotice = ScribbleBanner(identifier: "aere.easelDamagedNotice")

    private(set) var isDrawing = false {
        didSet {
            drawToolButton.glyphColor = isDrawing ? .accent : .ink
            drawToolButton.setAccessibilityValue(isDrawing ? "on" : "off")
            board.isDrawing = isDrawing
        }
    }
    private(set) var selectedElementID: UUID? {
        didSet {
            deleteButton.isEnabled = selectedElementID != nil
            if let old = oldValue { cardViews[old]?.isSelected = false }
            if let id = selectedElementID { cardViews[id]?.isSelected = true }
            // Plain boxes (below the detail zoom) are drawn by the board: it shows the selection.
            if zoom < Self.detailZoom { board.needsDisplay = true }
        }
    }
    /// Earlier documents, oldest first (their saved view state is always nil: undo never moves the view).
    private(set) var undoStack: [EaselDocument] = []
    static let undoLimit = 50
    /// (M15b) The saved history's size bound (estimated, `EaselDocument.estimatedBytes`).
    static let undoByteLimit = 512 * 1024

    // MARK: Viewport

    /// The canvas point at the board's top-left corner.
    private(set) var scroll: CGPoint = .zero
    /// 1 = 100 %.
    private(set) var zoom: CGFloat = 1
    static let minimumZoom: CGFloat = 0.1
    static let maximumZoom: CGFloat = 4
    /// What ⌘+ / ⌘− step through (⌘0 = 1).
    static let zoomSteps: [CGFloat] = [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4]
    /// Below this zoom cards are drawn as plain boxes (no text, picture or handle): at 10 % hundreds are in view.
    static let detailZoom: CGFloat = 0.3

    /// Where the user last put the view (unclamped): a viewport that is briefly smaller (a window still laying out)
    /// doesn't lose it.
    private var desiredScroll: CGPoint = .zero
    private var contentBoundsValid = false
    private var cachedContentBounds: CGRect?
    /// Boxes of strokes by id (a stroke never changes once drawn).
    private var strokeBoundsCache: [UUID: CGRect] = [:]
    /// The element being dragged or resized, while it moves (the extent includes it).
    private var liveRects: [UUID: CGRect] = [:]
    /// The stroke being drawn, in canvas points.
    var liveInkBounds: CGRect?

    // (Easel canvas, performance round) Cards are built lazily. The document is the model; a card view exists only
    // for an item near the viewport (and for the one being edited, dragged or clicked), and views are recycled.
    /// The card views that exist, by element id (what `board.cards` lists).
    private(set) var cardViews: [UUID: EaselCardView] = [:]
    private var freeTextCards: [EaselTextCardView] = []
    private var freeClipCards: [EaselClipCardView] = []
    private static let cardPoolLimit = 48
    /// Position of every note / clip in the document, and its rectangle (canvas points): what visibility, hit
    /// tests, the extent and the plain-box drawing read, so no view is needed to answer them.
    private(set) var textIndex: [UUID: Int] = [:]
    private(set) var clipIndex: [UUID: Int] = [:]
    private(set) var textRects: [CGRect] = []
    private(set) var clipRects: [CGRect] = []
    /// A card that must keep its view though it is off screen or a plain box: the one under a click on a box.
    var pinnedCardID: UUID?
    /// Up to this many items every card view is built whatever the viewport (before the first layout, or in tests).
    private static let buildAllLimit = 64

    init(easelID: UUID, title: String, document: EaselDocument, undo: [EaselDocument] = [],
         imageURL: ((String) -> URL?)? = nil, imageStore: EaselImageStore? = nil) {
        self.easelID = easelID
        self.document = document
        self.imageURL = imageURL
        self.imageStore = imageStore
        titleLabel = ScribbleLabels.title(title, size: 17)
        super.init(frame: .zero)
        // The board fills whatever AppKit asks it to draw, which can be more than itself: sliding in with its Space, its paper
        // lay over the page that was leaving.
        clipsToBounds = true
        ScribbleLabels.identify(self, "aere.easelCanvas", label: title)
        ScribbleLabels.identify(titleLabel, "aere.easelTitle", label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(strokeCountLabel, "aere.easelStrokeCount", label: "Strokes")
        strokeCountLabel.setAccessibilityElement(true)
        ScribbleLabels.identify(zoomLabel, "aere.easelZoomLabel", label: "Zoom")
        zoomLabel.setAccessibilityElement(true)
        zoomLabel.setAccessibilityValue("100")
        for (button, action) in [(addTextButton, #selector(addTextClicked)), (drawToolButton, #selector(drawClicked)),
                                 (deleteButton, #selector(deleteClicked)), (undoButton, #selector(undoClicked))] {
            button.target = self
            button.action = action
        }
        drawToolButton.setAccessibilityValue("off")
        deleteButton.isEnabled = false
        undoStack = Self.bounded(undo)
        undoButton.isEnabled = !undoStack.isEmpty
        board.canvas = self
        [board, horizontalIndicator, verticalIndicator, titleLabel, addTextButton, drawToolButton, deleteButton, undoButton,
         strokeCountLabel, zoomLabel, damageNotice].forEach(addSubview)
        if let state = document.view {
            zoom = Self.clampedZoom(CGFloat(state.zoom ?? 1))
            scroll = state.scroll
            desiredScroll = state.scroll
        }
        rebuildIndices()
        updateStrokeCount()
        layoutCards()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var title: String { titleLabel.stringValue }

    /// (#362) Shows (or, with nil, hides) the damaged-Easel notice under the tool row.
    func setDamageNotice(_ message: String?) {
        guard damageNotice.message != message else { return }
        damageNotice.message = message
        needsLayout = true
    }

    /// (M15b) The Easel was renamed.
    func setTitle(_ title: String) {
        guard title != titleLabel.stringValue else { return }
        titleLabel.stringValue = title
        ScribbleLabels.identify(self, "aere.easelCanvas", label: title)
        ScribbleLabels.identify(titleLabel, "aere.easelTitle", label: title)
        needsLayout = true
    }

    // MARK: Geometry (canvas points ↔ board points)

    static func clampedZoom(_ value: CGFloat) -> CGFloat { min(max(value, minimumZoom), maximumZoom) }

    /// The board's size: what is on screen.
    var viewportSize: CGSize { board.bounds.size }
    /// The size of the visible part in canvas points.
    var visibleSize: CGSize { CGSize(width: viewportSize.width / zoom, height: viewportSize.height / zoom) }
    /// The visible part of the canvas.
    var visibleCanvasRect: CGRect { CGRect(origin: scroll, size: visibleSize) }

    func boardPoint(forCanvas point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - scroll.x) * zoom, y: (point.y - scroll.y) * zoom)
    }

    func canvasPoint(forBoard point: CGPoint) -> CGPoint {
        CGPoint(x: scroll.x + point.x / zoom, y: scroll.y + point.y / zoom)
    }

    /// A point of the window (an event's location) as a canvas point.
    func canvasPoint(fromWindow location: CGPoint) -> CGPoint {
        canvasPoint(forBoard: board.convert(location, from: nil))
    }

    // MARK: Extent

    /// Every element's box (cards at their sizes, ink with the pen's width), nil when the Easel is empty.
    var contentBounds: CGRect? {
        if !contentBoundsValid {
            var bounds: CGRect?
            func add(_ rect: CGRect) { bounds = bounds.map { $0.union(rect) } ?? rect }
            for rect in textRects { add(rect) }
            for rect in clipRects { add(rect) }
            for stroke in document.strokes { add(strokeBounds(stroke)) }
            cachedContentBounds = bounds
            contentBoundsValid = true
        }
        return cachedContentBounds
    }

    static func rect(of text: EaselDocument.Text) -> CGRect {
        let size = EaselCardView.clamped(NSSize(width: text.width ?? EaselTextCardView.size.width,
                                                height: text.height ?? EaselTextCardView.size.height), for: EaselTextCardView.self)
        return CGRect(origin: CGPoint(x: text.x, y: text.y), size: size)
    }

    static func rect(of clip: EaselDocument.Clip) -> CGRect {
        let size = EaselCardView.clamped(NSSize(width: clip.width ?? EaselClipCardView.size.width,
                                                height: clip.height ?? EaselClipCardView.size.height), for: EaselClipCardView.self)
        return CGRect(origin: CGPoint(x: clip.x, y: clip.y), size: size)
    }

    func strokeBounds(_ stroke: EaselDocument.Stroke) -> CGRect {
        if let cached = strokeBoundsCache[stroke.id] { return cached }
        let box = EaselDocument.bounds(ofPoints: stroke.points)?.insetBy(dx: -3, dy: -3) ?? .null
        if strokeBoundsCache.count > document.strokes.count + 64 {
            let live = Set(document.strokes.map(\.id))
            strokeBoundsCache = strokeBoundsCache.filter { live.contains($0.key) }
        }
        strokeBoundsCache[stroke.id] = box
        return box
    }

    /// The content (including what is being dragged or drawn) with half a viewport of margin on every side, joined
    /// with the first screen: what can be scrolled over. Never smaller than the content, so deleting something never
    /// moves what is left.
    var extentRect: CGRect {
        let home = CGRect(origin: .zero, size: viewportSize)
        var content = contentBounds
        for rect in liveRects.values { content = content.map { $0.union(rect) } ?? rect }
        if let live = liveInkBounds { content = content.map { $0.union(live) } ?? live }
        guard let content, !content.isNull else { return home }
        let margin = visibleSize
        return home.union(content.insetBy(dx: -margin.width / 2, dy: -margin.height / 2))
    }

    /// The scroll positions the extent allows (one value when the view is larger than the extent: centred).
    private func scrollLimits() -> (x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) {
        let extent = extentRect
        let visible = visibleSize
        func range(_ low: CGFloat, _ length: CGFloat, _ view: CGFloat) -> ClosedRange<CGFloat> {
            let high = low + length - view
            if high < low {
                let centred = low + (length - view) / 2
                return centred...centred
            }
            return low...high
        }
        return (range(extent.minX, extent.width, visible.width), range(extent.minY, extent.height, visible.height))
    }

    func clampedScroll(_ point: CGPoint) -> CGPoint {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return point }
        let limits = scrollLimits()
        return CGPoint(x: min(max(point.x, limits.x.lowerBound), limits.x.upperBound),
                       y: min(max(point.y, limits.y.lowerBound), limits.y.upperBound))
    }

    // MARK: Scrolling and zooming

    func setScroll(_ point: CGPoint) {
        let next = clampedScroll(point)
        desiredScroll = next
        guard next != scroll else {
            updateIndicators()
            return
        }
        scroll = next
        viewportChanged()
    }

    /// Scrolls by canvas points (positive = further right / down).
    func scrollBy(_ delta: CGSize) {
        setScroll(CGPoint(x: scroll.x + delta.width, y: scroll.y + delta.height))
    }

    /// A scroll wheel / trackpad event (momentum phases included: they are ordinary events that keep arriving).
    func handleScroll(_ event: NSEvent) {
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        scrollBy(CGSize(width: -event.scrollingDeltaX * scale / zoom, height: -event.scrollingDeltaY * scale / zoom))
    }

    /// Sets the zoom keeping the canvas point under `anchor` (a board point; nil = the board's centre) where it is.
    func setZoom(_ value: CGFloat, anchor: CGPoint? = nil) {
        let next = Self.clampedZoom(value)
        guard next != zoom else { return }
        let point = anchor ?? CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let under = canvasPoint(forBoard: point)
        zoom = next
        scroll = clampedScroll(CGPoint(x: under.x - point.x / next, y: under.y - point.y / next))
        desiredScroll = scroll
        viewportChanged()
    }

    /// A pinch: `magnification` is the gesture's change (NSEvent.magnification) at a window location.
    func pinch(magnification: CGFloat, atWindow location: CGPoint) {
        cancelZoomAnimation()
        setZoom(zoom * (1 + magnification), anchor: board.convert(location, from: nil))
    }

    /// ⌘+ (1), ⌘− (−1), ⌘0 (0): the next step up or down, or 100 %.
    func zoomStep(_ direction: Int) {
        let target: CGFloat
        switch direction {
        case 0: target = 1
        case 1: target = Self.zoomSteps.first { $0 > zoomTarget * 1.001 } ?? Self.maximumZoom
        default: target = Self.zoomSteps.last { $0 < zoomTarget / 1.001 } ?? Self.minimumZoom
        }
        animateZoom(to: target)
    }

    func zoomIn() { zoomStep(1) }
    func resetZoom() { zoomStep(0) }

    /// Where the zoom is heading (the current zoom when nothing is animating).
    var zoomTarget: CGFloat { zoomAnimation?.to ?? zoom }

    // The zoom step animation: a display link, only while it runs. Instant when the window isn't showing or under the
    // test host (unless AereMotion's hooks ask for the animated path); held by `AereMotion.holdsClock`.
    private struct ZoomAnimation {
        let from: CGFloat, to: CGFloat
        let anchor: CGPoint
        let anchorCanvas: CGPoint
        let duration: TimeInterval
        var start: CFTimeInterval
    }
    private var zoomAnimation: ZoomAnimation?
    private var zoomLink: CADisplayLink?
    var isAnimatingZoom: Bool { zoomAnimation != nil }

    func animateZoom(to target: CGFloat) {
        let target = Self.clampedZoom(target)
        cancelZoomAnimation()
        guard let plan = AereMotion.plan(.tabSwitch, window: window), !plan.reduced, target != zoom else {
            setZoom(target)
            return
        }
        let anchor = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let duration = AereMotion.durationOverride ?? AereMotion.Timing.easelZoom
        zoomAnimation = ZoomAnimation(from: zoom, to: target, anchor: anchor, anchorCanvas: canvasPoint(forBoard: anchor),
                                      duration: duration, start: CACurrentMediaTime())
        guard !AereMotion.holdsClock else { return }
        let link = displayLink(target: self, selector: #selector(zoomTick))
        link.add(to: .main, forMode: .common)
        zoomLink = link
    }

    @objc private func zoomTick() {
        guard let animation = zoomAnimation else { return }
        advanceZoomAnimation(toFraction: CGFloat((CACurrentMediaTime() - animation.start) / animation.duration))
    }

    /// Moves the zoom animation to `fraction` of its length (1 lands it). The display link calls it; tests do too.
    func advanceZoomAnimation(toFraction fraction: CGFloat) {
        guard let animation = zoomAnimation else { return }
        let done = fraction >= 1
        let eased = CGFloat(AereMotion.Curve.fastStart.value(at: Double(min(max(fraction, 0), 1))))
        let value = animation.from + (animation.to - animation.from) * eased
        if done { endZoomAnimation() }
        zoom = Self.clampedZoom(value)
        // The canvas point at the anchor stays under it.
        scroll = clampedScroll(CGPoint(x: animation.anchorCanvas.x - animation.anchor.x / zoom,
                                       y: animation.anchorCanvas.y - animation.anchor.y / zoom))
        desiredScroll = scroll
        viewportChanged()
    }

    private func endZoomAnimation() {
        zoomLink?.invalidate()
        zoomLink = nil
        zoomAnimation = nil
    }

    /// Stops an animation where it is (a pinch or a new step takes over).
    func cancelZoomAnimation() { endZoomAnimation() }

    /// Everything that depends on scroll and zoom.
    private func viewportChanged() {
        layoutCards()
        updateIndicators()
        updateZoomLabel()
        board.needsDisplay = true
        scheduleViewSave()
    }

    private func updateZoomLabel() {
        let percent = Int((zoom * 100).rounded())
        zoomLabel.stringValue = "\(percent)%"
        zoomLabel.setAccessibilityValue("\(percent)")
    }

    // MARK: Indicators

    private func updateIndicators() {
        let extent = extentRect, visible = visibleCanvasRect
        let board = board.frame
        func update(_ indicator: EaselScrollIndicator, start: CGFloat, length: CGFloat, position: CGFloat, view: CGFloat,
                    track: CGFloat, origin: CGFloat) {
            guard length > view + 0.5, track > 0 else {
                indicator.fraction = nil
                return
            }
            let thumb = max(24, track * view / length)
            let fraction = min(max((position - start) / (length - view), 0), 1)
            indicator.fraction = fraction
            indicator.thumbLength = thumb
            indicator.thumbOffset = origin + (track - thumb) * fraction
        }
        update(horizontalIndicator, start: extent.minX, length: extent.width, position: visible.minX, view: visible.width,
               track: board.width - EaselScrollIndicator.inset * 3, origin: board.minX + EaselScrollIndicator.inset)
        update(verticalIndicator, start: extent.minY, length: extent.height, position: visible.minY, view: visible.height,
               track: board.height - EaselScrollIndicator.inset * 3, origin: board.minY + EaselScrollIndicator.inset)
        horizontalIndicator.layoutThumb(in: board)
        verticalIndicator.layoutThumb(in: board)
    }

    // MARK: Saved view state

    private var viewSaveTimer: Timer?
    static let viewSaveDelay: TimeInterval = 0.4

    /// The extent, scroll and zoom as saved in the document; nil while the Easel fits its first screen at the top-left
    /// (documents then look exactly as before this round).
    func currentViewState() -> EaselDocument.ViewState? {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return document.view }
        let home = CGRect(origin: .zero, size: viewportSize)
        let outside = contentBounds.map { !home.contains($0) } ?? false
        if scroll == .zero, zoom == 1, !outside { return nil }
        let extent = extentRect.union(visibleCanvasRect)
        // (QA) A hostile document with coordinates at the limits of Double overflows the extent to infinity, which
        // can't be saved (JSON has no infinity): such an Easel saves no view.
        guard [extent.minX, extent.minY, extent.width, extent.height, scroll.x, scroll.y].allSatisfy(\.isFinite) else { return nil }
        return EaselDocument.ViewState(x: extent.minX, y: extent.minY, width: extent.width, height: extent.height,
                                       scrollX: scroll.x, scrollY: scroll.y, zoom: zoom == 1 ? nil : Double(zoom))
    }

    private func scheduleViewSave() {
        guard viewSaveTimer == nil else { return }
        let timer = Timer(timeInterval: Self.viewSaveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushViewState() }
        }
        RunLoop.main.add(timer, forMode: .common)
        viewSaveTimer = timer
    }

    /// Saves the view state now (leaving the Easel, closing the window, a relaunch) when it changed.
    func flushViewState() {
        viewSaveTimer?.invalidate()
        viewSaveTimer = nil
        let state = currentViewState()
        guard state != document.view else { return }
        document.view = state
        onChange?(document, undoStack)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelZoomAnimation()
            cancelGesture()
            flushViewState()
        }
    }

    // MARK: Model

    /// Applies a change: remembers the old document for undo, redraws, saves. The saved view state follows the new
    /// content (the extent grows or shrinks with it), the scroll and zoom stay.
    func commit(_ newDocument: EaselDocument) {
        guard !newDocument.sameContent(as: document) else { return }
        pushUndo()
        let old = document
        document = newDocument
        documentChanged(from: old)
        document.view = currentViewState()
        onChange?(document, undoStack)
        setScroll(scroll)
    }

    /// (M15b QA) The saved document and history changed elsewhere (another window's canvas of this Easel): show them
    /// without saving again. No-op when they are this canvas's own (a different scroll or zoom doesn't count).
    func adopt(document newDocument: EaselDocument, undo newUndo: [EaselDocument]) {
        guard !newDocument.sameContent(as: document) || newUndo != undoStack else { return }
        let view = document.view
        let old = document
        document = newDocument
        document.view = view
        undoStack = newUndo
        undoButton.isEnabled = !undoStack.isEmpty
        documentChanged(from: old)
        if let selected = selectedElementID, !contains(selected) { selectedElementID = nil }
        setScroll(scroll)
    }

    /// Replaces the document from outside (a web clip arrived), keeping undo.
    func setDocument(_ newDocument: EaselDocument) {
        commit(newDocument)
    }

    private func pushUndo() {
        var snapshot = document
        snapshot.view = nil
        undoStack.append(snapshot)
        undoStack = Self.bounded(undoStack)
        undoButton.isEnabled = !undoStack.isEmpty
    }

    /// The newest steps that fit both bounds (oldest dropped first).
    static func bounded(_ history: [EaselDocument]) -> [EaselDocument] {
        var kept: [EaselDocument] = []
        var bytes = 0
        for doc in history.reversed() {
            let size = doc.estimatedBytes
            guard kept.count < undoLimit, bytes + size <= undoByteLimit else { break }
            kept.append(doc)
            bytes += size
        }
        return kept.reversed()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        window?.makeFirstResponder(self)
        // The history holds content only: the view (scroll, zoom) stays where it is, and the extent follows the
        // restored content (a move that grew the canvas shrinks it back, nothing shifts on screen).
        let old = document
        document = previous
        documentChanged(from: old)
        document.view = currentViewState()
        undoButton.isEnabled = !undoStack.isEmpty
        if let selected = selectedElementID, !contains(selected) { selectedElementID = nil }
        onChange?(document, undoStack)
        setScroll(scroll)
    }

    private func contains(_ id: UUID) -> Bool {
        textIndex[id] != nil || clipIndex[id] != nil || document.strokes.contains { $0.id == id }
    }

    func addText(_ text: String = "") {
        var next = document
        // New notes cascade from the top-left of what is on screen (at the origin: the same places as before).
        let n = Double((next.texts.count + next.clips.count) % 12)
        let visible = visibleCanvasRect
        next.texts.append(.init(x: (visible.minX + 24 + 18 * n).rounded(), y: (visible.minY + 24 + 18 * n).rounded(), text: text))
        commit(next)
        let index = next.texts.count - 1
        selectedElementID = next.texts[index].id
        if let card = materializedCard(next.texts[index].id) as? EaselTextCardView {
            card.field.isHidden = false  // a note is editable at any zoom
            window?.makeFirstResponder(card.field)
        }
    }

    /// A finished stroke; `pressures` (one per point) is kept only if it varied (M15b).
    func addStroke(_ points: [CGPoint], pressures: [Double]? = nil) {
        guard points.count >= 2 else { return }
        var next = document
        // Tenths of a point and hundredths of pressure: the same drawing, a much smaller document.
        let rounded = points.flatMap { [($0.x * 10).rounded() / 10, ($0.y * 10).rounded() / 10] }.map(Double.init)
        var kept: [Double]?
        if let pressures, pressures.count == points.count, let low = pressures.min(), let high = pressures.max(),
           high - low >= Self.pressureVariation {
            kept = pressures.map { (min(max($0, 0), 1) * 100).rounded() / 100 }
        }
        next.strokes.append(.init(points: rounded, pressures: kept))
        liveInkBounds = nil
        commit(next)
    }

    /// Pressure that changes less than this along a stroke counts as none (a mouse reports 1 throughout).
    static let pressureVariation = 0.02

    func deleteSelected() {
        guard let id = selectedElementID else { return }
        var next = document
        next.texts.removeAll { $0.id == id }
        next.clips.removeAll { $0.id == id }
        next.strokes.removeAll { $0.id == id }
        selectedElementID = nil
        window?.makeFirstResponder(self)
        commit(next)
    }

    func select(_ id: UUID?) { selectedElementID = id }

    /// A card was moved to `origin` (canvas points).
    func moveElement(_ id: UUID, to origin: CGPoint) {
        var next = document
        let x = (Double(origin.x) * 10).rounded() / 10, y = (Double(origin.y) * 10).rounded() / 10
        if let index = next.texts.firstIndex(where: { $0.id == id }) {
            next.texts[index].x = x
            next.texts[index].y = y
        } else if let index = next.clips.firstIndex(where: { $0.id == id }) {
            next.clips[index].x = x
            next.clips[index].y = y
        }
        commit(next)
    }

    /// (M15b) A card was resized to `size` (already within the card's limits).
    func resizeElement(_ id: UUID, to size: CGSize) {
        var next = document
        let width = Double(size.width.rounded()), height = Double(size.height.rounded())
        if let index = next.texts.firstIndex(where: { $0.id == id }) {
            next.texts[index].width = width
            next.texts[index].height = height
        } else if let index = next.clips.firstIndex(where: { $0.id == id }) {
            next.clips[index].width = width
            next.clips[index].height = height
        }
        commit(next)
    }

    // MARK: Dragging and resizing cards (with auto-scroll)

    private enum Gesture {
        case move(id: UUID, grab: CGSize)
        case resize(id: UUID, startSize: CGSize, startPointer: CGPoint, type: EaselCardView.Type)
        case ink
    }
    private var gesture: Gesture?
    private var pointerInWindow: CGPoint?

    func beginMove(_ card: EaselCardView, event: NSEvent) {
        let pointer = canvasPoint(fromWindow: event.locationInWindow)
        gesture = .move(id: card.elementID, grab: CGSize(width: pointer.x - card.modelFrame.minX,
                                                        height: pointer.y - card.modelFrame.minY))
        pointerInWindow = event.locationInWindow
    }

    func beginResize(_ card: EaselCardView, event: NSEvent) {
        gesture = .resize(id: card.elementID, startSize: card.modelFrame.size,
                          startPointer: canvasPoint(fromWindow: event.locationInWindow), type: type(of: card))
        pointerInWindow = event.locationInWindow
    }

    /// Ink: the board owns the stroke; the canvas scrolls while the pen is held at an edge.
    func beginInk(at location: CGPoint) {
        gesture = .ink
        pointerInWindow = location
    }

    func continueGesture(at location: CGPoint) {
        pointerInWindow = location
        applyGesture()
        updateAutoScroll()
    }

    /// Ends the gesture; true if it was a move or resize that changed the card (committed).
    @discardableResult
    func endGesture(at location: CGPoint, commit: Bool = true) -> Bool {
        pointerInWindow = location
        if commit { applyGesture() }
        let finished = gesture
        gesture = nil
        pointerInWindow = nil
        stopAutoScroll()
        defer { liveRects = [:] }
        guard commit else { return false }
        switch finished {
        case .move(let id, _):
            if let rect = liveRects[id] { moveElement(id, to: rect.origin) }
            return true
        case .resize(let id, _, _, _):
            if let rect = liveRects[id] { resizeElement(id, to: rect.size) }
            return true
        default:
            return false
        }
    }

    /// Places the dragged or resized card (or, for ink, adds a point) for the pointer's current position.
    private func applyGesture() {
        guard let location = pointerInWindow, let gesture else { return }
        let pointer = canvasPoint(fromWindow: location)
        switch gesture {
        case .move(let id, let grab):
            guard let card = cardViews[id] else { return }
            var rect = card.modelFrame
            rect.origin = CGPoint(x: pointer.x - grab.width, y: pointer.y - grab.height)
            liveRects[id] = rect
            card.modelFrame = rect
            place(card)
        case .resize(let id, let start, let startPointer, let type):
            guard let card = cardViews[id] else { return }
            let size = EaselCardView.clamped(NSSize(width: start.width + pointer.x - startPointer.x,
                                                    height: start.height + pointer.y - startPointer.y), for: type)
            var rect = card.modelFrame
            rect.size = size
            liveRects[id] = rect
            card.modelFrame = rect
            place(card)
            card.needsLayout = true
            card.needsDisplay = true
        case .ink:
            break
        }
        updateIndicators()
    }

    // Auto-scroll: while a drag is held near an edge the canvas scrolls (a display link that exists only then).
    /// Tests: no display link; drive `autoScrollTick(dt:)` by hand.
    static var holdsAutoScrollClock = false
    private var autoScrollLink: CADisplayLink?
    private(set) var isAutoScrolling = false
    static let autoScrollZone: CGFloat = 32
    static let autoScrollMaxSpeed: CGFloat = 900

    /// Board points per second the canvas scrolls at for the pointer's position (zero away from the edges).
    func autoScrollVelocity() -> CGVector {
        guard let location = pointerInWindow, gesture != nil else { return .zero }
        let p = board.convert(location, from: nil)
        let zone = Self.autoScrollZone
        func axis(_ position: CGFloat, _ length: CGFloat) -> CGFloat {
            guard length > zone * 2 else { return 0 }
            if position < zone { return -min((zone - position) / zone, 1.5) }
            if position > length - zone { return min((position - (length - zone)) / zone, 1.5) }
            return 0
        }
        return CGVector(dx: axis(p.x, viewportSize.width) * Self.autoScrollMaxSpeed,
                        dy: axis(p.y, viewportSize.height) * Self.autoScrollMaxSpeed)
    }

    private func updateAutoScroll() {
        let v = autoScrollVelocity()
        guard v != .zero else {
            stopAutoScroll()
            return
        }
        guard !isAutoScrolling else { return }
        isAutoScrolling = true
        guard !Self.holdsAutoScrollClock else { return }
        let link = displayLink(target: self, selector: #selector(autoScrollFired(_:)))
        link.add(to: .main, forMode: .common)
        autoScrollLink = link
    }

    /// (QA) A drag, resize or stroke that never gets its mouse-up (the Easel was left, the window closed) ends
    /// undone: the card goes back to where the document has it, nothing ticks, the extent forgets the live rectangle.
    func cancelGesture() {
        let hadGesture = gesture != nil || !liveRects.isEmpty || liveInkBounds != nil
        let wasPinned = pinnedCardID != nil
        pinnedCardID = nil
        gesture = nil
        pointerInWindow = nil
        stopAutoScroll()
        guard hadGesture || wasPinned else { return }
        let moved = Array(liveRects.keys)
        liveRects = [:]
        liveInkBounds = nil
        board.cancelInk()
        // The cards that were being moved go back to where the document has them.
        for id in moved { if let card = cardViews[id] { configure(card, id: id) } }
        layoutCards()
        board.needsDisplay = true
        setScroll(scroll)
    }

    func stopAutoScroll() {
        autoScrollLink?.invalidate()
        autoScrollLink = nil
        isAutoScrolling = false
    }

    @objc private func autoScrollFired(_ link: CADisplayLink) {
        autoScrollTick(dt: min(max(link.targetTimestamp - link.timestamp, 0), 0.05))
    }

    /// One auto-scroll step of `dt` seconds (the display link calls it; tests do too).
    func autoScrollTick(dt: TimeInterval) {
        let v = autoScrollVelocity()
        guard v != .zero else {
            stopAutoScroll()
            return
        }
        scrollBy(CGSize(width: v.dx * CGFloat(dt) / zoom, height: v.dy * CGFloat(dt) / zoom))
        applyGesture()
        if case .ink = gesture, let location = pointerInWindow { board.inkMoved(to: location, scrolled: true) }
    }

    // MARK: Cards

    /// What a commit changed in one list of the document, by element id.
    private struct Delta {
        var changed = Set<UUID>()
        var removed = Set<UUID>()
        /// Elements were added, removed or reordered (positions of the others may have moved).
        var structural = false
    }

    private static func sameStorage<T>(_ a: [T], _ b: [T]) -> Bool {
        a.withUnsafeBufferPointer { x in b.withUnsafeBufferPointer { y in x.count == y.count && x.baseAddress == y.baseAddress } }
    }

    /// Which elements differ between two lists: a list that is the same storage costs nothing, a list with the same
    /// ids in the same places costs one pass, anything else one dictionary pass.
    private static func delta<T: Equatable>(_ old: [T], _ new: [T], id: (T) -> UUID) -> Delta {
        if sameStorage(old, new) { return Delta() }
        var result = Delta()
        if old.count == new.count {
            var samePlaces = true
            for index in 0..<new.count {
                let a = old[index], b = new[index]
                if id(a) != id(b) {
                    samePlaces = false
                    break
                }
                if a != b { result.changed.insert(id(b)) }
            }
            if samePlaces { return result }
            result = Delta()
        }
        result.structural = true
        var before: [UUID: T] = [:]
        before.reserveCapacity(old.count)
        for element in old { before[id(element)] = element }
        var kept = Set<UUID>()
        for element in new {
            let key = id(element)
            kept.insert(key)
            if before[key] != element { result.changed.insert(key) }
        }
        for key in before.keys where !kept.contains(key) { result.removed.insert(key) }
        return result
    }

    /// The document was replaced (commit, undo, a change from another window): updates only the cards of the
    /// elements that differ, never every card.
    private func documentChanged(from old: EaselDocument) {
        let texts = Self.delta(old.texts, document.texts) { $0.id }
        let clips = Self.delta(old.clips, document.clips) { $0.id }
        let strokes = Self.delta(old.strokes, document.strokes) { $0.id }
        if texts.structural { rebuildTextIndex() } else { for id in texts.changed { updateTextRect(id) } }
        if clips.structural { rebuildClipIndex() } else { for id in clips.changed { updateClipRect(id) } }
        for id in texts.removed.union(clips.removed) { recycleCard(id) }
        if texts.structural || clips.structural {
            // Ids in accessibility follow the position in the document.
            for (id, card) in cardViews where !texts.changed.contains(id) && !clips.changed.contains(id) { configure(card, id: id) }
        }
        for id in texts.changed.union(clips.changed) { if let card = cardViews[id] { configure(card, id: id) } }
        if !strokes.changed.isEmpty || !strokes.removed.isEmpty { updateStrokeCount() }
        layoutCards()
        board.needsDisplay = true
    }

    private func updateStrokeCount() {
        let count = document.strokes.count
        strokeCountLabel.stringValue = count == 1 ? "1 stroke" : "\(count) strokes"
        strokeCountLabel.setAccessibilityValue("\(count)")
    }

    private func rebuildIndices() {
        rebuildTextIndex()
        rebuildClipIndex()
    }

    private func rebuildTextIndex() {
        textIndex = [:]
        textIndex.reserveCapacity(document.texts.count)
        textRects = document.texts.enumerated().map { index, text in
            textIndex[text.id] = index
            return Self.rect(of: text)
        }
    }

    private func rebuildClipIndex() {
        clipIndex = [:]
        clipIndex.reserveCapacity(document.clips.count)
        clipRects = document.clips.enumerated().map { index, clip in
            clipIndex[clip.id] = index
            return Self.rect(of: clip)
        }
    }

    private func updateTextRect(_ id: UUID) {
        if let index = textIndex[id] { textRects[index] = Self.rect(of: document.texts[index]) }
    }

    private func updateClipRect(_ id: UUID) {
        if let index = clipIndex[id] { clipRects[index] = Self.rect(of: document.clips[index]) }
    }

    /// The model frame of an element (canvas points), nil for an unknown id.
    func modelFrame(of id: UUID) -> CGRect? {
        if let index = textIndex[id] { return textRects[index] }
        if let index = clipIndex[id] { return clipRects[index] }
        return nil
    }

    /// Fills a card view (new or recycled) from the document's element.
    private func configure(_ card: EaselCardView, id: UUID) {
        if let index = textIndex[id], let card = card as? EaselTextCardView {
            card.configure(index: index, element: document.texts[index])
        } else if let index = clipIndex[id], let card = card as? EaselClipCardView {
            let element = document.clips[index]
            card.configure(index: index, element: element, imageFile: element.imageFile.flatMap { imageURL?($0) },
                           imageStore: imageStore)
        }
        card.isSelected = card.elementID == selectedElementID
        place(card)
    }

    /// Builds (or reuses) the view for an element and puts it in the board.
    @discardableResult
    private func buildCard(_ id: UUID) -> EaselCardView? {
        if let existing = cardViews[id] { return existing }
        let card: EaselCardView
        if let index = textIndex[id] {
            if let reused = freeTextCards.popLast() {
                card = reused
            } else {
                let made = EaselTextCardView(index: index, element: document.texts[index])
                made.field.delegate = self
                card = made
            }
        } else if let index = clipIndex[id] {
            if let reused = freeClipCards.popLast() {
                card = reused
            } else {
                let made = EaselClipCardView(index: index, element: document.clips[index])
                made.onOpen = { [weak made] in
                    // (Play-test 2026-12-13) A capture of the window has no page: nothing to open (no blank tab).
                    guard let made, !made.isPageless, let url = URL(string: made.url), let canvas = made.canvas else { return }
                    canvas.onOpenClip?(url)
                }
                card = made
            }
        } else {
            return nil
        }
        card.canvas = self
        cardViews[id] = card
        configure(card, id: id)
        // Later elements are above earlier ones (notes, then clips): the new view goes below the first one after it.
        let order = card.orderKey
        if let above = board.subviews.lazy.compactMap({ $0 as? EaselCardView }).first(where: { $0.orderKey > order }) {
            board.addSubview(card, positioned: .below, relativeTo: above)
        } else {
            board.addSubview(card)
        }
        return card
    }

    /// Takes a card's view out of the board into the pool (its element stays in the document).
    private func recycleCard(_ id: UUID) {
        guard let card = cardViews.removeValue(forKey: id) else { return }
        card.removeFromSuperview()
        card.canvas = nil
        card.isSelected = false
        if let text = card as? EaselTextCardView {
            if freeTextCards.count < Self.cardPoolLimit { freeTextCards.append(text) }
        } else if let clip = card as? EaselClipCardView {
            if freeClipCards.count < Self.cardPoolLimit { freeClipCards.append(clip) }
        }
    }

    /// A view for an element whatever the zoom or place (a click on a plain box, a new note being edited). It stays
    /// while it is pinned (the board pins it for the click), edited or dragged; `layoutCards()` lets go of it after.
    func materializedCard(_ id: UUID) -> EaselCardView? { buildCard(id) }

    /// The topmost note or clip under a canvas point (nil for none): hit testing for plain boxes, which have no view.
    func elementID(atCanvas point: CGPoint) -> UUID? {
        for (index, rect) in clipRects.enumerated().reversed() where rect.contains(point) { return document.clips[index].id }
        for (index, rect) in textRects.enumerated().reversed() where rect.contains(point) { return document.texts[index].id }
        return nil
    }

    /// The element being dragged or resized (it keeps its view while it moves).
    private var gestureCardID: UUID? {
        switch gesture {
        case .move(let id, _), .resize(let id, _, _, _): id
        default: nil
        }
    }

    /// Builds the card views that touch the viewport (plus a tenth of it around) and lets go of the others. Below
    /// the detail zoom no view is built at all: plain boxes are drawn by the board, and only a card being edited,
    /// dragged or clicked has one.
    func layoutCards() {
        let visible = visibleCanvasRect
        let marginX = max(16 / zoom, visibleSize.width * 0.1), marginY = max(16 / zoom, visibleSize.height * 0.1)
        let near = visible.insetBy(dx: -marginX, dy: -marginY)
        // Before the first layout the board has no size: a small Easel attaches every card (so that it can be found),
        // a big one the first screen's worth.
        let unmeasured = viewportSize.width <= 0 || viewportSize.height <= 0
        let all = unmeasured && textRects.count + clipRects.count <= Self.buildAllLimit
        let detailed = zoom >= Self.detailZoom || unmeasured
        let region = unmeasured ? CGRect(x: scroll.x, y: scroll.y, width: 1_600, height: 1_200) : near
        let keep = [pinnedCardID, gestureCardID].compactMap { $0 }
        var drop: [UUID] = []
        for (id, card) in cardViews {
            if all || card.isEditing || keep.contains(id) || liveRects[id] != nil { continue }
            if !detailed || !card.modelFrame.intersects(region) { drop.append(id) }
        }
        for id in drop { recycleCard(id) }
        if detailed {
            for (index, rect) in textRects.enumerated() where all || rect.intersects(region) {
                let id = document.texts[index].id
                if cardViews[id] == nil { buildCard(id) }
            }
            for (index, rect) in clipRects.enumerated() where all || rect.intersects(region) {
                let id = document.clips[index].id
                if cardViews[id] == nil { buildCard(id) }
            }
        }
        for card in cardViews.values { place(card) }
    }

    /// Sets a card's frame from its canvas rectangle: the frame is in board points, the bounds in canvas points, so
    /// everything inside the card (text, the field editor) scales with the zoom and stays sharp.
    func place(_ card: EaselCardView) {
        let rect = card.modelFrame
        let origin = boardPoint(forCanvas: rect.origin)
        let frame = CGRect(origin: origin, size: CGSize(width: rect.width * zoom, height: rect.height * zoom))
        if card.frame != frame { card.frame = frame }
        if card.bounds != CGRect(origin: .zero, size: rect.size) {
            card.setBoundsSize(rect.size)
            card.setBoundsOrigin(.zero)
        }
        card.setDetail(simplified: zoom < Self.detailZoom)
    }

    // MARK: Text editing

    private var editingSnapshotTaken = false

    func controlTextDidBeginEditing(_ notification: Notification) {
        editingSnapshotTaken = false
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              let card = field.superview as? EaselTextCardView, card.field === field,
              let index = textIndex[card.elementID] else { return }
        if !editingSnapshotTaken {
            pushUndo()
            editingSnapshotTaken = true
        }
        document.texts[index].text = field.stringValue
        onChange?(document, undoStack)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        editingSnapshotTaken = false
        // A note edited below the detail zoom goes back to a plain box.
        if let field = notification.object as? NSTextField {
            // (The field editor is still attached while this is posted.)
            (field.superview as? EaselTextCardView)?.applyDetail(ignoringEditing: true)
            // The card keeps its view only while edited: let go of it once the editor is gone.
            DispatchQueue.main.async { [weak self] in self?.layoutCards() }
        }
    }

    // MARK: Actions

    @objc private func addTextClicked() { addText() }

    @objc private func drawClicked() {
        isDrawing.toggle()
        if isDrawing { window?.makeFirstResponder(self) }
    }

    @objc private func deleteClicked() { deleteSelected() }
    @objc private func undoClicked() { undo() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 {
            deleteSelected()
        } else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "z" {
            undo()
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Layout

    static let toolRowHeight: CGFloat = 44

    override func layout() {
        super.layout()
        let titleSize = titleLabel.fittingSize
        titleLabel.frame = NSRect(x: 18, y: (Self.toolRowHeight - titleSize.height) / 2, width: min(titleSize.width, 260),
                                  height: titleSize.height)
        var x = titleLabel.frame.maxX + 16
        for button in [addTextButton, drawToolButton, deleteButton, undoButton] {
            button.frame = NSRect(x: x, y: 8, width: 28, height: 28)
            x += 32
        }
        let countHeight = strokeCountLabel.fittingSize.height
        strokeCountLabel.frame = NSRect(x: x + 8, y: (Self.toolRowHeight - countHeight) / 2, width: 120, height: countHeight)
        let zoomHeight = zoomLabel.fittingSize.height
        zoomLabel.frame = NSRect(x: max(strokeCountLabel.frame.maxX + 8, bounds.width - 72), y: (Self.toolRowHeight - zoomHeight) / 2,
                                 width: 54, height: zoomHeight)
        let noticeWidth = max(0, bounds.width - 36)
        let noticeHeight = damageNotice.height(forWidth: noticeWidth)
        damageNotice.frame = NSRect(x: 18, y: Self.toolRowHeight, width: noticeWidth, height: noticeHeight)
        let top = Self.toolRowHeight + (noticeHeight > 0 ? noticeHeight + 6 : 0)
        let before = board.frame.size
        board.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        if before != board.frame.size {
            // A new viewport: the view goes where it was put, as far as the new size allows.
            scroll = clampedScroll(desiredScroll)
            layoutCards()
            board.needsDisplay = true
            updateZoomLabel()
        }
        updateIndicators()
    }
}

// MARK: - Scroll indicators

/// A slim ink bar along the board's bottom or right edge showing where the view is on the canvas. Not interactive
/// (scroll with the trackpad, wheel or by dragging a card to an edge); hidden while the whole canvas fits.
final class EaselScrollIndicator: ScribbleDrawnView {
    enum Axis { case horizontal, vertical }
    let axis: Axis
    static let inset: CGFloat = 8
    static let thickness: CGFloat = 5
    /// 0...1 along the canvas; nil = nothing to scroll (hidden).
    var fraction: CGFloat? {
        didSet {
            isHidden = fraction == nil
            setAccessibilityValue(fraction.map { String(format: "%.3f", Double($0)) } ?? "")
        }
    }
    var thumbLength: CGFloat = 0
    var thumbOffset: CGFloat = 0

    init(axis: Axis) {
        self.axis = axis
        super.init(frame: .zero)
        isHidden = true
        ScribbleLabels.identify(self, axis == .horizontal ? "aere.easelScrollIndicator.horizontal"
                                                           : "aere.easelScrollIndicator.vertical",
                                label: axis == .horizontal ? "Horizontal position" : "Vertical position")
        setAccessibilityElement(true)
        setAccessibilityRole(.valueIndicator)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func layoutThumb(in board: CGRect) {
        guard fraction != nil else { return }
        let t = Self.thickness
        switch axis {
        case .horizontal:
            frame = CGRect(x: thumbOffset, y: board.maxY - t - 4, width: thumbLength, height: t)
        case .vertical:
            frame = CGRect(x: board.maxX - t - 4, y: thumbOffset, width: t, height: thumbLength)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
    }
}

// MARK: - Board

/// The viewport: paper, the visible ink and the cards that touch it. It has the size of what is on screen whatever
/// the canvas size, and draws only its dirty rectangle.
final class EaselBoardView: FlippedDrawnView {
    weak var canvas: EaselCanvasView?
    /// The card views that exist (only items near the viewport have one; the rest are model values the board draws).
    var cards: [EaselCardView] { canvas.map { Array($0.cardViews.values) } ?? [] }
    /// The card a press on a plain box was handed to (its drag and release follow it).
    private var forwardingCard: EaselCardView?
    var isDrawing = false {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    /// The stroke being drawn, in canvas points.
    private var currentStroke: [CGPoint] = []
    /// (M15b) Pen pressure at each point of the stroke being drawn.
    private var currentPressures: [Double] = []
    /// (M15b) The latest Force Touch pressure of this stroke (trackpads report it through `pressureChange`, not on
    /// the mouse events).
    private var forcePressure: Double?
    private var lastPressure: Double = 1

    override init(frame: NSRect) {
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.easelBoard", label: "Sketchbook board")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        if isDrawing { addCursorRect(bounds, cursor: .crosshair) }
    }

    /// The pressure of a mouse-down or drag: Force Touch if the trackpad reported any, else the event's own
    /// (a tablet's pen pressure; 1 for a mouse).
    private func pressure(of event: NSEvent) -> Double {
        if let forcePressure { return forcePressure }
        return min(max(Double(event.pressure), 0.05), 1)
    }

    override func mouseDown(with event: NSEvent) {
        guard let canvas else { return }
        if isDrawing {
            forcePressure = nil
            let point = canvas.canvasPoint(fromWindow: event.locationInWindow)
            currentStroke = [point]
            lastPressure = pressure(of: event)
            currentPressures = [lastPressure]
            canvas.liveInkBounds = CGRect(origin: point, size: .zero).insetBy(dx: -3, dy: -3)
            canvas.beginInk(at: event.locationInWindow)
        } else if canvas.zoom < EaselCanvasView.detailZoom,
                  let id = canvas.elementID(atCanvas: canvas.canvasPoint(fromWindow: event.locationInWindow)),
                  let card = canvas.materializedCard(id) {
            // A plain box has no view: it gets one for this press (select, drag, click to edit), then lets go.
            canvas.pinnedCardID = id
            forwardingCard = card
            card.mouseDown(with: event)
        } else {
            canvas.select(nil)
            window?.makeFirstResponder(canvas)
        }
    }

    /// (QA) Drops the stroke being drawn (its mouse-up will never come).
    func cancelInk() {
        currentStroke = []
        currentPressures = []
        forcePressure = nil
        forwardingCard = nil
        canvas?.pinnedCardID = nil
        needsDisplay = true
    }

    override func pressureChange(with event: NSEvent) {
        guard isDrawing, !currentStroke.isEmpty else { return }
        // Stage 2 is a force click: as hard as it gets.
        forcePressure = event.stage >= 2 ? 1 : min(max(Double(event.pressure), 0.05), 1)
    }

    override func mouseDragged(with event: NSEvent) {
        if let forwardingCard {
            forwardingCard.mouseDragged(with: event)
            return
        }
        guard isDrawing, !currentStroke.isEmpty else { return }
        lastPressure = pressure(of: event)
        inkMoved(to: event.locationInWindow, scrolled: false)
        canvas?.continueGesture(at: event.locationInWindow)
    }

    /// Adds the point under a window location to the stroke (a drag, or a scroll tick while the pen is held still).
    func inkMoved(to location: CGPoint, scrolled: Bool) {
        guard let canvas, !currentStroke.isEmpty else { return }
        let point = canvas.canvasPoint(fromWindow: location)
        guard !scrolled || point != currentStroke.last else { return }
        currentStroke.append(point)
        currentPressures.append(lastPressure)
        if var bounds = canvas.liveInkBounds {
            bounds = bounds.union(CGRect(origin: point, size: .zero).insetBy(dx: -3, dy: -3))
            canvas.liveInkBounds = bounds
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let card = forwardingCard {
            forwardingCard = nil
            card.mouseUp(with: event)
            canvas?.pinnedCardID = nil
            canvas?.layoutCards()
            return
        }
        guard isDrawing, !currentStroke.isEmpty, let canvas else { return }
        inkMoved(to: event.locationInWindow, scrolled: false)
        canvas.endGesture(at: event.locationInWindow)
        // A mouse-up reports no pressure: the pen ends as it was (the last drag's).
        let points = currentStroke, pressures = currentPressures
        currentStroke = []
        currentPressures = []
        forcePressure = nil
        canvas.liveInkBounds = nil
        canvas.addStroke(points, pressures: pressures)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let canvas else {
            super.scrollWheel(with: event)
            return
        }
        canvas.handleScroll(event)
    }

    override func magnify(with event: NSEvent) {
        canvas?.pinch(magnification: event.magnification, atWindow: event.locationInWindow)
    }

    /// The standard ink width (a stroke without pressure).
    static let inkWidth: CGFloat = 2.4

    /// (M15b) The width at a pen pressure: 0.8 pt at the lightest, 4 pt at the hardest, the standard width at 0.5.
    static func inkWidth(pressure: Double) -> CGFloat {
        0.8 + 3.2 * CGFloat(min(max(pressure, 0), 1))
    }

    // MARK: Drawing

    /// A stroke ready to draw: points thinned for the zoom (`level`: each level doubles the spacing), and the curve
    /// through them (strokes with pressure are drawn per segment from the points).
    private struct PreparedStroke {
        var level: Int
        var points: [CGPoint]
        var path: CGPath?
    }
    private var prepared: [UUID: PreparedStroke] = [:]

    private static func polyline(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        return path
    }

    private func prepare(_ stroke: EaselDocument.Stroke, level: Int) -> PreparedStroke {
        if let cached = prepared[stroke.id], cached.level == level { return cached }
        var points = stride(from: 0, to: stroke.points.count - 1, by: 2).map {
            CGPoint(x: stroke.points[$0], y: stroke.points[$0 + 1])
        }
        if level > 0, points.count > 2 {
            // Drop points closer than a pixel and a half or so at this zoom; the last one always stays.
            let spacing = 1.5 * pow(2, CGFloat(level))
            var kept = [points[0]]
            for point in points.dropFirst().dropLast() where hypot(point.x - kept[kept.count - 1].x, point.y - kept[kept.count - 1].y) >= spacing {
                kept.append(point)
            }
            kept.append(points[points.count - 1])
            points = kept
        }
        let hasPressure = stroke.pressures?.count == stroke.points.count / 2
        // Zoomed out (level >= 1) a smooth curve is invisible: straight segments stroke far faster.
        let path: CGPath? = hasPressure ? nil : (level >= 1 ? Self.polyline(points) : ScribblePen.curve(through: points).cgPath)
        let result = PreparedStroke(level: level, points: points, path: path)
        if prepared.count > (canvas?.document.strokes.count ?? 0) + 64 {
            let live = Set(canvas?.document.strokes.map(\.id) ?? [])
            prepared = prepared.filter { live.contains($0.key) }
        }
        prepared[stroke.id] = result
        return result
    }

    /// Below the detail zoom the notes and clips that have no view are drawn here as plain boxes, only those in
    /// `visible` (canvas points): one fill and one stroke for all of them. The selected one gets the accent outline.
    private func drawPlainBoxes(_ ctx: CGContext, canvas: EaselCanvasView, visible: CGRect, dark: Bool) {
        let offset = AereTheme.compactShadowOffset
        func face(_ rect: CGRect) -> CGPath {
            CGPath(roundedRect: CGRect(x: rect.minX + 1, y: rect.minY + 1, width: rect.width - offset - 2, height: rect.height - offset - 2),
                   cornerWidth: 8, cornerHeight: 8, transform: nil)
        }
        let boxes = CGMutablePath()
        let selected = CGMutablePath()
        let selectedID = canvas.selectedElementID
        let hasViews = !canvas.cardViews.isEmpty
        func add(_ rects: [CGRect], ids: (Int) -> UUID) {
            for (index, rect) in rects.enumerated() where rect.intersects(visible) {
                let id = ids(index)
                if hasViews, canvas.cardViews[id] != nil { continue }
                (id == selectedID ? selected : boxes).addPath(face(rect))
            }
        }
        add(canvas.textRects) { canvas.document.texts[$0].id }
        add(canvas.clipRects) { canvas.document.clips[$0].id }
        for (path, color) in [(boxes, AereTheme.Swatch.ink), (selected, AereTheme.Swatch.accent)] where !path.isEmpty {
            ctx.addPath(path)
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(color.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line * 2)
            ctx.strokePath()
        }
    }

    /// How many times the board drew (tests).
    private(set) var drawCount = 0

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let canvas else { return }
        drawCount += 1
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let zoom = canvas.zoom, scroll = canvas.scroll
        ScribbleTexture.fillPaper(ctx, rect: dirtyRect, dark: dark, scale: window?.backingScaleFactor ?? 2,
                                  phase: CGPoint(x: scroll.x * zoom, y: scroll.y * zoom))
        // Everything below is in canvas points, vector, at the current zoom: sharp at any magnification.
        ctx.saveGState()
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.translateBy(x: -scroll.x, y: -scroll.y)
        let visible = CGRect(x: scroll.x + dirtyRect.minX / zoom, y: scroll.y + dirtyRect.minY / zoom,
                             width: dirtyRect.width / zoom, height: dirtyRect.height / zoom)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // Thin the points at low zoom: level 0 at 100 % and above.
        let level = zoom >= 1 ? 0 : Int(floor(log2(1 / zoom)))
        // Never thinner than a device pixel.
        let hairline = 1 / zoom
        let minimumScreen = 1.2 / zoom
        var batch = CGMutablePath()
        var batched = 0
        for stroke in canvas.document.strokes {
            let box = canvas.strokeBounds(stroke)
            guard box.intersects(visible), max(box.width, box.height) >= minimumScreen else { continue }
            let drawing = prepare(stroke, level: level)
            guard drawing.points.count > 1 else { continue }
            if let pressures = stroke.pressures, pressures.count == stroke.points.count / 2, drawing.path == nil {
                let full = pressures.count
                // Each segment at the mean pressure of its ends; round caps join them. (Thinned points map to the
                // nearest recorded pressure by index.)
                for index in 1..<drawing.points.count {
                    let a = pressures[min(full - 1, (index - 1) * full / drawing.points.count)]
                    let b = pressures[min(full - 1, index * full / drawing.points.count)]
                    ctx.setLineWidth(max(Self.inkWidth(pressure: (a + b) / 2), hairline))
                    ctx.move(to: drawing.points[index - 1])
                    ctx.addLine(to: drawing.points[index])
                    ctx.strokePath()
                }
            } else if let path = drawing.path {
                // Strokes of one width go in one path and one stroke call (thousands of calls cost frames).
                batch.addPath(path)
                batched += 1
                if batched == 96 {
                    ctx.setLineWidth(max(Self.inkWidth, hairline))
                    ctx.addPath(batch)
                    ctx.strokePath()
                    batch = CGMutablePath()
                    batched = 0
                }
            }
        }
        if !batch.isEmpty {
            ctx.setLineWidth(max(Self.inkWidth, hairline))
            ctx.addPath(batch)
            ctx.strokePath()
        }
        if zoom < EaselCanvasView.detailZoom { drawPlainBoxes(ctx, canvas: canvas, visible: visible, dark: dark) }
        if currentStroke.count > 1 {
            let low = currentPressures.min() ?? 1, high = currentPressures.max() ?? 1
            if high - low >= EaselCanvasView.pressureVariation, currentPressures.count == currentStroke.count {
                for index in 1..<currentStroke.count {
                    ctx.setLineWidth(max(Self.inkWidth(pressure: (currentPressures[index - 1] + currentPressures[index]) / 2), hairline))
                    ctx.move(to: currentStroke[index - 1])
                    ctx.addLine(to: currentStroke[index])
                    ctx.strokePath()
                }
            } else {
                ctx.setLineWidth(max(Self.inkWidth, hairline))
                ctx.addPath(ScribblePen.curve(through: currentStroke).cgPath)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }
}

// MARK: - Cards

/// A card on the board: selectable, draggable by its grip (text) or anywhere (clips), and (M15b) resizable by the
/// handle in its bottom-right corner, within the card's own limits.
class EaselCardView: FlippedDrawnView {
    private(set) var elementID: UUID
    /// Where the card sits among its siblings (notes, then clips, each in document order).
    var orderKey = 0
    weak var canvas: EaselCanvasView?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilityValue(isSelected ? "selected" : "")
            needsDisplay = true
        }
    }
    private(set) var didDrag = false
    private var pressStart: CGPoint?
    /// (M15b) The corner handle (added by subclasses with their identifier, above their content).
    private(set) var resizeHandle: EaselResizeHandle?
    /// (Easel canvas round) Where the card is on the canvas, in canvas points. The view's frame is this at the
    /// canvas's scroll and zoom (`EaselCanvasView.place`); the bounds stay in canvas points, so the card draws and
    /// edits at any zoom.
    var modelFrame: CGRect
    /// At a low zoom the card is a plain box: no text, picture or handle (hundreds can be in view).
    private(set) var simplified = false

    init(elementID: UUID, frame: NSRect) {
        self.elementID = elementID
        modelFrame = frame
        super.init(frame: frame)
    }

    /// A pooled view takes over another element (called by the subclasses' `configure`).
    func rebind(to id: UUID, frame: NSRect) {
        // The same element refreshed (a commit finished its own drag: the release is still being handled) keeps its press.
        if elementID != id {
            didDrag = false
            pressStart = nil
        }
        elementID = id
        modelFrame = frame
        toolTip = nil
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The card's text is being edited (it stays in the view tree even when scrolled off screen).
    var isEditing: Bool { false }

    func setDetail(simplified value: Bool) {
        guard value != simplified else { return }
        simplified = value
        applyDetail()
        needsDisplay = true
    }

    /// Hides the card's content while it is a plain box, except what the card says must stay (a note being edited).
    func applyDetail(ignoringEditing: Bool = false) {
        for subview in subviews { subview.isHidden = simplified && (ignoringEditing || !keepsVisibleWhenSimplified(subview)) }
    }

    /// (QA) A subview that stays visible in a plain box: the field that has the keyboard (zooming out mid-edit must
    /// not end the edit).
    func keepsVisibleWhenSimplified(_ subview: NSView) -> Bool { false }

    /// The smallest and largest frame a resize gives (subclasses).
    class var minimumSize: NSSize { NSSize(width: 120, height: 80) }
    class var maximumSize: NSSize { NSSize(width: 640, height: 520) }

    static func clamped(_ size: NSSize, for type: EaselCardView.Type) -> NSSize {
        NSSize(width: min(max(size.width, type.minimumSize.width), type.maximumSize.width),
               height: min(max(size.height, type.minimumSize.height), type.maximumSize.height))
    }

    /// Adds the resize handle last, so it sits above the card's content.
    func installResizeHandle(identifier: String) {
        let handle = EaselResizeHandle(identifier: identifier)
        handle.card = self
        addSubview(handle)
        resizeHandle = handle
    }

    override func layout() {
        super.layout()
        let face = faceRect
        let side = EaselResizeHandle.side
        resizeHandle?.frame = NSRect(x: face.maxX - side - 2, y: face.maxY - side - 2, width: side, height: side)
    }

    // MARK: Resizing (driven by the handle; the canvas does the arithmetic so it can scroll at the edges)

    func beginResize(_ event: NSEvent) {
        canvas?.select(elementID)
        canvas?.beginResize(self, event: event)
    }

    func continueResize(_ event: NSEvent) {
        canvas?.continueGesture(at: event.locationInWindow)
    }

    func endResize(_ event: NSEvent) {
        canvas?.endGesture(at: event.locationInWindow)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // The canvas scrolls and zooms under a card too.
    override func scrollWheel(with event: NSEvent) {
        if let canvas { canvas.handleScroll(event) } else { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) {
        canvas?.pinch(magnification: event.magnification, atWindow: event.locationInWindow)
    }

    override func mouseDown(with event: NSEvent) {
        canvas?.select(elementID)
        canvas?.beginMove(self, event: event)
        pressStart = event.locationInWindow
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressStart else { return }
        if abs(event.locationInWindow.x - start.x) + abs(event.locationInWindow.y - start.y) > 3 { didDrag = true }
        if didDrag { canvas?.continueGesture(at: event.locationInWindow) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressStart = nil }
        canvas?.endGesture(at: event.locationInWindow, commit: didDrag)
        if !didDrag { clicked() }
    }

    func clicked() {}

    var faceRect: CGRect {
        let off = AereTheme.compactShadowOffset
        return CGRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if simplified {
            let path = CGPath(roundedRect: faceRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor((isSelected ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line * 2)
            ctx.strokePath()
            return
        }
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: AereTheme.seed(for: elementID.uuidString), dark: dark,
                                     radius: 8, offset: AereTheme.compactShadowOffset, lineWidth: AereTheme.line * 0.85,
                                     wobble: 0.5)
        if isSelected {
            // The one red accent: a marker line under the selected card.
            let y = faceRect.maxY - 3
            let points = ScribblePen.linePoints(from: CGPoint(x: faceRect.minX + 10, y: y),
                                                to: CGPoint(x: faceRect.maxX - 10, y: y),
                                                seed: AereTheme.seed(for: elementID.uuidString), wobble: 0.6, step: 8)
            ctx.addPath(ScribblePen.curve(through: points).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(2)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }
    }
}

/// (M15b) The corner a card is resized by: three short ink hatches, like the text card's grip.
final class EaselResizeHandle: ScribbleDrawnView {
    weak var card: EaselCardView?
    static let side: CGFloat = 16

    init(identifier: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        ScribbleLabels.identify(self, identifier, label: "Resize")
        setAccessibilityElement(true)
        setAccessibilityRole(.handle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
    }

    override func mouseDown(with event: NSEvent) { card?.beginResize(event) }
    override func mouseDragged(with event: NSEvent) { card?.continueResize(event) }
    override func mouseUp(with event: NSEvent) { card?.endResize(event) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let b = bounds.insetBy(dx: 3, dy: 3)
        for inset in [0.0, 4.0, 8.0] where inset < b.width {
            ctx.move(to: CGPoint(x: b.maxX - (b.width - inset), y: b.maxY))
            ctx.addLine(to: CGPoint(x: b.maxX, y: b.maxY - (b.height - inset)))
        }
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// The note's text field: scrolling and pinching over it belong to the canvas.
final class EaselTextField: NSTextField {
    override func scrollWheel(with event: NSEvent) {
        if let card = superview as? EaselCardView { card.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) {
        if let card = superview as? EaselCardView { card.magnify(with: event) } else { super.magnify(with: event) }
    }
}

/// A text note: a grip strip (drag here) and an editable, multi-line field.
final class EaselTextCardView: EaselCardView {
    let field = EaselTextField(string: "")
    static let size = NSSize(width: 210, height: 110)
    static let gripHeight: CGFloat = 18
    override class var minimumSize: NSSize { NSSize(width: 140, height: 70) }
    override class var maximumSize: NSSize { NSSize(width: 640, height: 480) }

    init(index: Int, element: EaselDocument.Text) {
        let size = EaselCardView.clamped(NSSize(width: element.width ?? Self.size.width,
                                                height: element.height ?? Self.size.height), for: Self.self)
        super.init(elementID: element.id, frame: NSRect(origin: CGPoint(x: element.x, y: element.y), size: size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14), multiline: true)
        field.placeholderString = "Write something…"
        addSubview(field)
        installResizeHandle(identifier: "aere.easelTextResize.\(index)")
        configure(index: index, element: element)
    }

    /// Shows `element` (a new view, a recycled one, or the same one after the element changed). A note being edited
    /// keeps what is in its field.
    func configure(index: Int, element: EaselDocument.Text) {
        let size = EaselCardView.clamped(NSSize(width: element.width ?? Self.size.width,
                                                height: element.height ?? Self.size.height), for: Self.self)
        rebind(to: element.id, frame: NSRect(origin: CGPoint(x: element.x, y: element.y), size: size))
        orderKey = index
        ScribbleLabels.identify(self, "aere.easelTextCard.\(index)", label: element.text.isEmpty ? "Text note" : element.text)
        ScribbleLabels.identify(field, "aere.easelTextField.\(index)", label: "Note text")
        if let handle = resizeHandle { ScribbleLabels.identify(handle, "aere.easelTextResize.\(index)", label: "Resize") }
        if field.stringValue != element.text { field.stringValue = element.text }
        applyDetail()
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isEditing: Bool { field.currentEditor() != nil }

    override func keepsVisibleWhenSimplified(_ subview: NSView) -> Bool { subview === field && isEditing }

    /// (QA) A note is editable at any zoom: a click on a plain box (below the detail zoom, where the field is hidden)
    /// shows the field and starts editing.
    override func clicked() {
        guard simplified, let window else { return }
        field.isHidden = false
        window.makeFirstResponder(field)
    }

    override func layout() {
        super.layout()
        let face = faceRect
        // The field stops short of the resize corner's row.
        field.frame = NSRect(x: face.minX + 10, y: face.minY + Self.gripHeight, width: face.width - 20,
                             height: face.height - Self.gripHeight - EaselResizeHandle.side - 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !simplified, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // Grip: three short hatch marks at the top.
        let midX = faceRect.midX
        for offset in [-8.0, 0.0, 8.0] {
            ctx.move(to: CGPoint(x: midX + offset - 2, y: faceRect.minY + 10))
            ctx.addLine(to: CGPoint(x: midX + offset + 2, y: faceRect.minY + 6))
        }
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

/// A web clip: the page's snapshot, title and host. A click opens (or focuses) the page; a drag moves it.
final class EaselClipCardView: EaselCardView {
    private(set) var url: String
    var onOpen: (() -> Void)?
    /// (Play-test 2026-12-13) A clip with no page behind it (a capture of the window, kept as "about:blank").
    var isPageless: Bool { Self.isPageless(url) }
    static func isPageless(_ url: String) -> Bool { url.isEmpty || url == "about:blank" }
    /// The picture, once read (M15b: from its file, off the main thread; a pre-M15b inline one at once).
    private(set) var picture: CGImage?
    private let titleLabel: NSTextField
    private let hostLabel: NSTextField
    /// The picture file this card is waiting for (a recycled card ignores the answer for an earlier clip).
    private var wantedFile: URL?
    static let size = NSSize(width: 230, height: 170)
    override class var minimumSize: NSSize { NSSize(width: 170, height: 130) }
    override class var maximumSize: NSSize { NSSize(width: 640, height: 520) }
    /// Decoded pictures by file (cards are recycled as the canvas scrolls).
    private static let pictures = NSCache<NSURL, CGImage>()

    init(index: Int, element: EaselDocument.Clip, imageFile: URL? = nil, imageStore: EaselImageStore? = nil) {
        url = element.url
        titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
        hostLabel = ScribbleLabels.body("", size: 11)
        let size = EaselCardView.clamped(NSSize(width: element.width ?? Self.size.width,
                                                height: element.height ?? Self.size.height), for: Self.self)
        super.init(elementID: element.id, frame: NSRect(origin: CGPoint(x: element.x, y: element.y), size: size))
        titleLabel.lineBreakMode = .byTruncatingTail
        hostLabel.lineBreakMode = .byTruncatingMiddle
        [titleLabel, hostLabel].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        installResizeHandle(identifier: "aere.easelClipResize.\(index)")
        configure(index: index, element: element, imageFile: imageFile, imageStore: imageStore)
    }

    /// Shows `element` (a new view, a recycled one, or the same one after the element changed).
    func configure(index: Int, element: EaselDocument.Clip, imageFile: URL?, imageStore: EaselImageStore?) {
        let size = EaselCardView.clamped(NSSize(width: element.width ?? Self.size.width,
                                                height: element.height ?? Self.size.height), for: Self.self)
        rebind(to: element.id, frame: NSRect(origin: CGPoint(x: element.x, y: element.y), size: size))
        orderKey = (1 << 30) + index
        url = element.url
        let pageless = Self.isPageless(element.url)
        titleLabel.stringValue = element.title.isEmpty ? (pageless ? "Capture" : element.url) : element.title
        hostLabel.stringValue = pageless ? "" : (URL(string: element.url)?.host() ?? element.url)
        ScribbleLabels.identify(self, "aere.easelClipCard.\(index)", label: element.title)
        if let handle = resizeHandle { ScribbleLabels.identify(handle, "aere.easelClipResize.\(index)", label: "Resize") }
        toolTip = pageless ? nil : element.url
        let previous = wantedFile
        wantedFile = imageFile
        if let data = element.image {
            picture = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } else if let imageFile {
            if let cached = Self.pictures.object(forKey: imageFile as NSURL) {
                picture = cached
            } else {
                if previous != imageFile { picture = nil }
                imageStore?.loadImage(at: imageFile) { [weak self] image in
                    guard let image else { return }
                    Self.pictures.setObject(image, forKey: imageFile as NSURL)
                    guard let self, self.wantedFile == imageFile else { return }
                    self.picture = image
                    self.needsDisplay = true
                }
            }
        } else {
            picture = nil
        }
        applyDetail()
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func clicked() { onOpen?() }

    override func accessibilityPerformPress() -> Bool {
        guard !isPageless else { return false }
        onOpen?()
        return true
    }

    private var imageRect: CGRect {
        let face = faceRect
        return CGRect(x: face.minX + 8, y: face.minY + 8, width: face.width - 16, height: max(0, face.height - 56))
    }

    override func layout() {
        super.layout()
        let face = faceRect
        titleLabel.frame = NSRect(x: face.minX + 10, y: imageRect.maxY + 6, width: face.width - 20 - EaselResizeHandle.side,
                                  height: titleLabel.fittingSize.height)
        hostLabel.frame = NSRect(x: face.minX + 10, y: titleLabel.frame.maxY, width: face.width - 20 - EaselResizeHandle.side,
                                 height: hostLabel.fittingSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !simplified, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let rect = imageRect
        if let cgImage = picture {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.clip()
            // Fill the frame top-aligned (the top of the page is what matters).
            let scale = rect.width / CGFloat(cgImage.width)
            let height = CGFloat(cgImage.height) * scale
            ctx.translateBy(x: rect.minX, y: rect.minY + height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: rect.width, height: height))
            ctx.restoreGState()
        } else {
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
            ctx.fill(rect)
        }
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}
