//
//  MiniplayerPanel.swift
//  Aere Browser
//
//  Borderless, non-activating floating NSPanel showing a crop of a tab's LIVE WKWebView: the web view keeps the exact
//  size it had in its tab pane (the page never re-lays out) and sits inside a clipping lens view whose bounds are the
//  video's rect and whose frame is that rect fitted into the viewport (AppKit bounds scaling, black letterbox), so
//  the page is neither changed nor resized (fix round 2026-12-08, #910–#929). Supports Arc-style trackpad two-finger pan/throw with multi-monitor corner
//  snapping, corner-drag resize, discrete wheel volume adjustment, single-finger click-drag &
//  double-click-to-return, and a Scribble hover overlay HUD. (2026-12-12: pinch-to-resize and the raw-touch reading
//  were removed; a pinch over the card does nothing.)
//

import AppKit
import os
import QuartzCore
import SwiftUI
import WebKit

private let resizeLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "miniplayer")

@MainActor
final class MiniplayerPanel: NSPanel {
    static let defaultViewportWidth: CGFloat = 360
    static let minViewportWidth: CGFloat = MiniplayerResizeMath.minViewportWidth
    static let maxViewportWidth: CGFloat = 640
    static let defaultMargin: CGFloat = MiniplayerSnapper.defaultPadding

    static let fallbackVisibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

    /// Production floating level and collection behavior (exposed for verification under tests).
    let preferredLevel: NSWindow.Level = .floating
    let preferredCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle,
    ]
    let isTesting: Bool

    var onClose: (() -> Void)? {
        didSet { cardView.hudContainer.onClose = onClose }
    }
    var onBackToTab: (() -> Void)? {
        didSet { cardView.hudContainer.onBackToTab = onBackToTab }
    }
    /// (2026-12-09) Hides the panel and keeps the media playing in its tab.
    var onMinimize: (() -> Void)? {
        didSet { cardView.hudContainer.onMinimize = onMinimize }
    }
    var onPlayPause: (() -> Void)? {
        didSet { cardView.hudContainer.onPlayPause = onPlayPause }
    }
    var onSkipBack: (() -> Void)? {
        didSet { cardView.hudContainer.onSkipBack = onSkipBack }
    }
    var onSkipForward: (() -> Void)? {
        didSet { cardView.hudContainer.onSkipForward = onSkipForward }
    }
    var onMute: (() -> Void)? {
        didSet { cardView.hudContainer.onMute = onMute }
    }
    /// (Media controls 2026-12-13) Previous (false) / next (true) track.
    var onChangeTrack: ((Bool) -> Void)? {
        didSet { cardView.hudContainer.onChangeTrack = onChangeTrack }
    }
    var onSeekFraction: ((Double) -> Void)? {
        didSet { cardView.hudContainer.onSeekFraction = onSeekFraction }
    }
    var onAdjustVolume: ((CGFloat) -> Void)?

    /// Optional override for screen `visibleFrame`s (used by multi-monitor E2E tests).
    var screensProvider: (() -> [CGRect])?

    private(set) var videoAspectRatio: CGFloat = 16.0 / 9.0
    private(set) weak var hostedWebView: WKWebView?
    /// The part of the hosted web view on show, in the lens's (top-left) coordinates = the web view's frame space;
    /// nil until the page reports where its video is (the lens is transparent meanwhile: a black viewport).
    private(set) var cropRect: CGRect?
    var hasCustomFrame = false

    var dockedCorner: MiniplayerCorner? = .bottomRight
    private(set) var isDragging = false
    /// (2026-12-11, #1601) A corner drag in progress: the dragged corner, the opposite card corner that stays put (screen
    /// coordinates) and whether the panel was docked when it began.
    private(set) var cornerResize: (corner: MiniplayerCorner, fixed: NSPoint, wasDocked: Bool, axis: MiniplayerResizeAxis)?
    /// (Media controls 2026-12-13) Where in the grab zone the press landed, from the dragged corner (screen points):
    /// the card's corner keeps that distance from the pointer instead of jumping to it (the zones are wider now).
    private var resizeGrabOffset = NSPoint.zero
    var isCornerResizing: Bool { cornerResize != nil }

    private var velocityBuffer = VelocityBuffer()
    private var unclampedPanOrigin: NSPoint?
    /// How far two fingers have travelled while it isn't yet clear that they move the panel; nil once it is.
    private var heldTwoFingerTravel: CGVector?
    static let twoFingerMoveThreshold: CGFloat = 3
    private var snapTimer: Timer?
    var isSnapAnimating: Bool { snapTimer?.isValid == true }

    let cardView = MiniplayerCardView()
    /// (PiP build, #964) Gestures over the card reach the panel whichever window AppKit addressed them to.
    private(set) lazy var eventRouter = MiniplayerEventRouter(panel: self)
    /// (#965, #2458) The pointer hides while two fingers move the panel.
    let cursorAutoHide = MiniplayerCursorAutoHide()

    var viewportContainer: NSView { cardView.viewportContainer }
    /// The clipping view the hosted web view lives in (bounds = the crop, frame = the crop fitted in the viewport).
    var lensView: MiniplayerLensView { cardView.viewportContainer.lensView }
    var hudContainer: MiniplayerHUDView { cardView.hudContainer }
    var closeButton: ScribbleIconButton { cardView.hudContainer.closeButton }
    var minimizeButton: ScribbleIconButton { cardView.hudContainer.minimizeButton }
    var backToTabButton: ScribbleIconButton { cardView.hudContainer.backToTabButton }
    var playPauseButton: ScribbleIconButton { cardView.hudContainer.playPauseButton }
    var muteButton: ScribbleIconButton { cardView.hudContainer.muteButton }
    var scrubBar: MiniplayerScrubBarView { cardView.hudContainer.scrubBar }

    init(isTesting: Bool = AereLaunchOptions.current.isXCTestHost
        || AereBuildIdentity.isXCTestHostProcess)
    {
        self.isTesting = isTesting
        let initialViewport = Self.viewportSize(forWidth: Self.defaultViewportWidth, aspectRatio: 16.0 / 9.0)
        let initialPanel = MiniplayerCardView.panelSize(forViewportSize: initialViewport)
        super.init(
            contentRect: NSRect(origin: .zero, size: initialPanel),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = !isTesting
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        collectionBehavior = preferredCollectionBehavior
        if isTesting {
            level = .normal
            animationBehavior = .none
            isRestorable = false
        } else {
            level = preferredLevel
            animationBehavior = .utilityWindow
            isRestorable = false
        }

        identifier = NSUserInterfaceItemIdentifier("aere.miniplayerPanel")
        setAccessibilityIdentifier("aere.miniplayerPanel")
        setAccessibilityLabel("Miniplayer")
        contentView = cardView
        cardView.hudContainer.isTesting = isTesting
        cardView.onLayout = { [weak self] in
            self?.layoutLens()
        }
        cardView.viewportContainer.onLayout = { [weak self] in
            self?.layoutLens()
        }
        let hud = cardView.hudContainer
        hud.onPointerMoved = { [weak self] in self?.cursorAutoHide.pointerMoved() }
        hud.onPointerExited = { [weak self] in self?.cursorAutoHide.checkStillInside() }
        cursorAutoHide.cardRectOnScreen = { [weak self] in self?.cardRectOnScreen }
    }

    /// The visible card (the video and its outline, not the checker shadow) in screen coordinates.
    var cardRectOnScreen: NSRect? {
        guard isVisible else { return nil }
        let inWindow = cardView.convert(cardView.cardRect, to: nil)
        let rect = convertToScreen(inWindow)
        return rect.isEmpty || !rect.origin.x.isFinite ? nil : rect
    }

    /// A gesture reached the panel: it is under the pointer, so the panel acts as hovered (HUD shown), even when no
    /// mouse-entered event ever came (it appeared under a still pointer).
    func noteGestureContact() {
        if !hudContainer.isPointerInside {
            hudContainer.pointerArrived()
        }
    }

    /// Tracking areas only report entering on a move: a panel that appears under a still pointer is entered now.
    func adoptPointerIfInside() {
        guard let point = MiniplayerPointer.location(), let card = cardRectOnScreen, card.contains(point) else { return }
        hudContainer.pointerArrived()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // MARK: Gesture mode: the hidden pointer travels with the panel

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        let old = frame
        super.setFrame(frameRect, display: flag)
        carryPointer(from: old)
    }

    override func setFrameOrigin(_ point: NSPoint) {
        let old = frame
        super.setFrameOrigin(point)
        carryPointer(from: old)
    }

    /// While the panel holds the hidden pointer (a two-finger move or the snap after a flick), the pointer
    /// keeps its place inside the panel: the rest of the gesture still reaches the panel wherever it goes (Arc).
    private func carryPointer(from old: NSRect) {
        guard isVisible, cursorAutoHide.hidesCursor, old != frame, old.width > 0, old.height > 0,
              let pointer = MiniplayerPointer.location() else { return }
        let u = min(1, max(0, (pointer.x - old.minX) / old.width))
        let v = min(1, max(0, (pointer.y - old.minY) / old.height))
        guard u.isFinite, v.isFinite else { return }
        // Inside the card, never on its shadow strip or edge.
        let card = cardRectOnScreen?.insetBy(dx: 2, dy: 2) ?? frame
        let target = NSPoint(x: min(max(frame.minX + u * frame.width, card.minX), card.maxX),
                             y: min(max(frame.minY + v * frame.height, card.minY), card.maxY))
        MiniplayerPointer.warp(to: target)
    }

    static func viewportSize(forWidth width: CGFloat, aspectRatio: CGFloat) -> NSSize {
        let clampedAspect = MiniplayerResizeMath.clampedAspectRatio(aspectRatio)
        let clampedWidth = min(maxViewportWidth, max(minViewportWidth, width.rounded()))
        let height = max(1, (clampedWidth / clampedAspect).rounded())
        return NSSize(width: clampedWidth, height: height)
    }

    func screensForLayout() -> [CGRect] {
        if let provided = screensProvider?() {
            let valid = provided.filter { MiniplayerSnapper.isValidScreenRect($0) }
            if !valid.isEmpty { return valid }
        }
        let frames = NSScreen.screens.map(\.visibleFrame).filter { MiniplayerSnapper.isValidScreenRect($0) }
        return frames.isEmpty ? [Self.fallbackVisibleFrame] : frames
    }

    func activeScreenVisibleFrame() -> NSRect {
        let screens = screensForLayout()
        let center = NSPoint(x: frame.midX, y: frame.midY)
        if center.x.isFinite, center.y.isFinite {
            if let matching = screens.first(where: { $0.contains(center) }) {
                return matching
            }
            if let overlapping = screens.max(by: { a, b in
                let ia = frame.intersection(a)
                let ib = frame.intersection(b)
                let areaA = (ia.isNull || ia.isEmpty) ? 0 : ia.width * ia.height
                let areaB = (ib.isNull || ib.isEmpty) ? 0 : ib.width * ib.height
                return areaA < areaB
            }) {
                let inter = frame.intersection(overlapping)
                if !inter.isNull, !inter.isEmpty {
                    return overlapping
                }
            }
            if screensProvider != nil,
               let nearest = screens.min(by: { a, b in
                   hypot(a.midX - center.x, a.midY - center.y) < hypot(b.midX - center.x, b.midY - center.y)
               })
            {
                return nearest
            }
        }
        if let hostScreenFrame = screen?.visibleFrame, MiniplayerSnapper.isValidScreenRect(hostScreenFrame) {
            return hostScreenFrame
        }
        if let mainFrame = NSScreen.main?.visibleFrame, MiniplayerSnapper.isValidScreenRect(mainFrame) {
            return mainFrame
        }
        return screens.first ?? Self.fallbackVisibleFrame
    }

    /// Sizes the panel for `rawAspect` and moves `webView` into the lens WITHOUT changing its size: it keeps the frame
    /// it had in its tab pane (a web view without a usable size — never shown — gets `fallbackSize`). Nothing is
    /// shown until `setCrop(_:)` says where the video is.
    func attach(webView: WKWebView, aspectRatio rawAspect: CGFloat, fallbackSize: NSSize? = nil) {
        let clamped = MiniplayerResizeMath.clampedAspectRatio(rawAspect)
        videoAspectRatio = clamped
        sizePanel(forAspectRatio: clamped)

        if hostedWebView !== webView {
            cropRect = nil
        }
        hostedWebView = webView
        var size = webView.frame.size
        if size.width < 2 || size.height < 2, let fallbackSize, fallbackSize.width >= 2, fallbackSize.height >= 2 {
            size = fallbackSize
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webView.autoresizingMask = []
        webView.translatesAutoresizingMaskIntoConstraints = true
        if webView.superview !== lensView {
            lensView.addSubview(webView)
        }
        webView.frame = NSRect(origin: .zero, size: size)
        CATransaction.commit()
        layoutLens()
        Self.repairStaleHiddenFlag(of: webView)
    }

    /// (#923) The tab-blend ghost hides itself in the middle of a web view being taken out of it. AppKit then keeps
    /// `isHiddenOrHasHiddenAncestor == true` on that web view although none of its ancestors is hidden any more, and
    /// WebKit goes by that flag: the page stayed `visibilityState == "hidden"` (timers throttled, silent video
    /// paused) in a visible window, also after Back to Tab. Hiding and unhiding the web view makes AppKit recompute.
    static func repairStaleHiddenFlag(of view: NSView) {
        guard view.window != nil, view.isHiddenOrHasHiddenAncestor else { return }
        var ancestor: NSView? = view
        while let current = ancestor {
            if current.isHidden { return }
            ancestor = current.superview
        }
        view.isHidden = true
        view.isHidden = false
    }

    /// (PiP build) Sizes the panel for a video shown by WebKit's own container (technique A): no web view is attached
    /// and the lens stays empty; the container fills the viewport.
    func prepareVideoOnly(aspectRatio rawAspect: CGFloat) {
        _ = detachWebView()
        let clamped = MiniplayerResizeMath.clampedAspectRatio(rawAspect)
        videoAspectRatio = clamped
        sizePanel(forAspectRatio: clamped)
        layoutLens()
    }

    /// The panel takes the video's aspect ratio (a new video in the same page, a page that changed its player).
    /// Gestures in flight and a size the user chose keep their width.
    func adoptVideoAspectRatio(_ rawAspect: CGFloat) {
        let clamped = MiniplayerResizeMath.clampedAspectRatio(rawAspect)
        guard abs(clamped - videoAspectRatio) > 0.01, !isDragging, !isSnapAnimating, cornerResize == nil else { return }
        videoAspectRatio = clamped
        sizePanel(forAspectRatio: clamped)
        layoutLens()
    }

    private func sizePanel(forAspectRatio clamped: CGFloat) {
        let visibleFrame = activeScreenVisibleFrame()
        if hasCustomFrame || isVisible {
            let currentWidth = max(Self.minViewportWidth, cardView.viewportContainer.bounds.width)
            let nextFrame = MiniplayerResizeMath.resizedFrame(
                currentFrame: frame,
                proposedViewportWidth: currentWidth,
                aspectRatio: clamped,
                dockedCorner: dockedCorner,
                visibleFrame: visibleFrame,
                padding: Self.defaultMargin,
                panelExtra: MiniplayerCardView.panelExtra
            )
            if frame != nextFrame {
                setFrame(nextFrame, display: false)
            }
            cardView.frame = NSRect(origin: .zero, size: nextFrame.size)
        } else {
            let viewport = MiniplayerResizeMath.clampedViewportSize(
                proposedWidth: Self.defaultViewportWidth,
                aspectRatio: clamped,
                visibleFrame: visibleFrame,
                padding: Self.defaultMargin,
                panelExtra: MiniplayerCardView.panelExtra
            )
            let targetPanelSize = MiniplayerCardView.panelSize(forViewportSize: viewport)
            if frame.size != targetPanelSize {
                setContentSize(targetPanelSize)
            }
            cardView.frame = NSRect(origin: .zero, size: targetPanelSize)
        }
        cardView.layoutSubtreeIfNeeded()
    }

    /// Shows `rect` of the hosted web view (its frame space, top-left origin; points) aspect-fit in the viewport.
    /// Nil or empty: nothing is shown (a black viewport) — the page keeps playing.
    func setCrop(_ rect: CGRect?) {
        let next = rect.flatMap { $0.isNull || $0.isEmpty || !$0.width.isFinite || !$0.height.isFinite ? nil : $0 }
        guard next != cropRect else { return }
        cropRect = next
        layoutLens()
    }

    /// The lens's frame = the crop fitted (aspect-fit, centred) in the viewport; its bounds = the crop, so AppKit
    /// scales the web view's coordinates (no layer transform: `visibleRect`, hit testing and WebKit's own idea of
    /// what is on screen all agree with what the panel shows).
    func layoutLens() {
        let lens = lensView
        let viewport = cardView.viewportContainer.bounds
        if let host = videoOnlyHostView, host.frame != viewport {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            host.frame = viewport
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let webView = hostedWebView, webView.superview === lens, let crop = cropRect,
              viewport.width > 0, viewport.height > 0
        else {
            lens.frame = viewport
            lens.bounds = NSRect(origin: .zero, size: viewport.size)
            lens.alphaValue = 0
            return
        }
        let scale = min(viewport.width / crop.width, viewport.height / crop.height)
        let fitted = NSSize(width: crop.width * scale, height: crop.height * scale)
        lens.frame = NSRect(x: viewport.midX - fitted.width / 2, y: viewport.midY - fitted.height / 2,
                            width: fitted.width, height: fitted.height)
        lens.bounds = crop
        lens.alphaValue = 1
    }

    /// (PiP research 2026-12-08, spike) The view WebKit's own video container goes into (technique A in
    /// `VideoOnlyPresentation.swift`): it fills the viewport above the lens, under the HUD, never hit-tested.
    private(set) var videoOnlyHostView: VideoOnlyHostView?

    @discardableResult
    func installVideoOnlyHost() -> VideoOnlyHostView {
        if let host = videoOnlyHostView { return host }
        let host = VideoOnlyHostView(frame: cardView.viewportContainer.bounds)
        cardView.viewportContainer.addSubview(host, positioned: .above, relativeTo: lensView)
        videoOnlyHostView = host
        layoutLens()
        return host
    }

    func removeVideoOnlyHost() {
        videoOnlyHostView?.removeFromSuperview()
        videoOnlyHostView = nil
    }

    /// Resizes the panel viewport while keeping the aspect ratio and preserving `webView.frame` unchanged.
    func resizeViewport(width: CGFloat) {
        cancelSnapAnimation()
        let visibleFrame = activeScreenVisibleFrame()
        let nextFrame = MiniplayerResizeMath.resizedFrame(
            currentFrame: frame,
            proposedViewportWidth: width,
            aspectRatio: videoAspectRatio,
            dockedCorner: dockedCorner,
            visibleFrame: visibleFrame,
            padding: Self.defaultMargin,
            panelExtra: MiniplayerCardView.panelExtra
        )
        setFrame(nextFrame, display: true)
        hasCustomFrame = true
        cardView.layoutSubtreeIfNeeded()
        layoutLens()
    }

    /// Takes the hosted `WKWebView` out of the lens. Its frame size was never changed; it gets its pane's
    /// autoresizing back. A web view something else already took (its pane showed the tab again) is left alone.
    @discardableResult
    func detachWebView() -> WKWebView? {
        cancelSnapAnimation()
        isDragging = false
        cursorAutoHide.show()
        cornerResize = nil
        unclampedPanOrigin = nil
        velocityBuffer.clear()

        let webView = hostedWebView
        hostedWebView = nil
        cropRect = nil
        lensView.alphaValue = 0

        if let webView, webView.superview === lensView {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            webView.removeFromSuperview()
            webView.setFrameOrigin(.zero)
            webView.autoresizingMask = [.width, .height]
            CATransaction.commit()
        }
        layoutLens()
        return webView
    }

    /// Positions the panel relative to `hostWindow`'s screen (default bottom-right) and orders it safely.
    func present(relativeTo hostWindow: NSWindow?) {
        showOpaque()  // (2026-12-17) a slide's return may have left it clear (`hideAtOnce`)
        cancelSnapAnimation()
        isDragging = false
        cursorAutoHide.show()
        MiniplayerCursorAutoHide.sink.allowInBackground()
        cornerResize = nil
        unclampedPanOrigin = nil
        velocityBuffer.clear()
        hudContainer.resetHoverState()
        let fallbackScreen = (hostWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        let visibleFrame: NSRect
        if screensProvider != nil {
            visibleFrame = screensForLayout().first ?? fallbackScreen ?? Self.fallbackVisibleFrame
        } else if let fallbackScreen, MiniplayerSnapper.isValidScreenRect(fallbackScreen) {
            visibleFrame = fallbackScreen
        } else {
            visibleFrame = screensForLayout().first ?? Self.fallbackVisibleFrame
        }
        if !hasCustomFrame {
            dockedCorner = .bottomRight
            let cornerRect = MiniplayerSnapper.cornerFrame(
                corner: .bottomRight,
                panelSize: frame.size,
                in: visibleFrame,
                padding: Self.defaultMargin
            )
            setFrameOrigin(cornerRect.origin)
        } else {
            clamp(to: activeScreenVisibleFrame())
        }

        if isTesting {
            level = .normal
            animationBehavior = .none
            isRestorable = false
            orderBack(nil)
        } else {
            level = preferredLevel
            orderFrontRegardless()
        }
        layoutIfNeeded()
        displayIfNeeded()
        layoutLens()
        eventRouter.install()
        adoptPointerIfInside()
    }

    func clamp(to visibleFrame: NSRect) {
        let clamped = MiniplayerResizeMath.clampedToVisibleFrame(frame, visibleFrame: visibleFrame)
        if frame.origin != clamped.origin {
            setFrameOrigin(clamped.origin)
        }
    }

    /// Fully opaque at once, replacing a fade still running (a plain set doesn't reliably stop a window's animation).
    func showOpaque() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().alphaValue = 1
        }
    }

    /// (2026-12-17) Clear now (WindowServer applies a window's alpha at once, ahead of the video's layers leaving it);
    /// it stays ordered in until its video-only session ends, as before. `present` / `showOpaque` bring it back.
    func hideAtOnce() {
        alphaValue = 0
    }

    func dismiss() {
        cancelSnapAnimation()
        unclampedPanOrigin = nil
        endInteraction()
        orderOut(nil)
    }

    /// The panel is on its way out (A: kept on screen until WebKit has put the video back inline): a drag,
    /// scrub or hover in progress ends now, gestures are no longer taken and the pointer is given back.
    func endInteraction() {
        cancelSnapAnimation()
        isDragging = false
        cornerResize = nil
        velocityBuffer.clear()
        hudContainer.resetHoverState()
        eventRouter.remove()
        cursorAutoHide.show()
    }

    /// (#965) However the panel leaves the screen (also when something other than `dismiss` orders every window out,
    /// as the test host's session teardown does), the monitor goes and the pointer is given back.
    override func orderOut(_ sender: Any?) {
        eventRouter.remove()
        cursorAutoHide.show()
        super.orderOut(sender)
    }

    override func close() {
        eventRouter.remove()
        cursorAutoHide.show()
        super.close()
    }

    // MARK: - Gestures (Pan, Throw, Volume, Click-Drag)

    override func sendEvent(_ event: NSEvent) {
        // (#965) Any click on the panel (HUD buttons included) brings the pointer back.
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            cursorAutoHide.show()
        }
        if event.windowNumber == 0, event.type == .scrollWheel || event.type == .magnify {
            let pointInWindow = convertPoint(fromScreen: event.locationInWindow)
            if cardView.frame.contains(pointInWindow) {
                if event.type == .scrollWheel {
                    handleScrollWheel(event)
                } else {
                    noteGestureContact() // (2026-12-12) a pinch over the card does nothing
                }
                return
            }
        }
        // (2026-12-09) A scroll addressed to the panel goes to the panel itself, never to whichever subview is under the
        // pointer. (2026-12-12) A pinch addressed to the panel is taken and does nothing (pinch-to-resize was removed).
        if event.window === self, event.type == .magnify {
            noteGestureContact()
            return
        }
        if event.window === self, event.type == .scrollWheel, !scrubBar.isScrubbing {
            handleScrollWheel(event)
            return
        }
        super.sendEvent(event)
    }

    override func scrollWheel(with event: NSEvent) {
        handleScrollWheel(event)
    }

    func handleScrollWheel(_ event: NSEvent) {
        guard isVisible, cornerResize == nil else { return }
        if event.momentumPhase.isEmpty {
            noteGestureContact()
        }
        // Discrete mouse wheel: adjust volume without moving the panel.
        if !event.hasPreciseScrollingDeltas, event.phase.isEmpty, event.momentumPhase.isEmpty {
            if event.scrollingDeltaY.isFinite, event.scrollingDeltaY != 0 {
                let delta = event.scrollingDeltaY * 0.05
                if delta.isFinite {
                    onAdjustVolume?(delta)
                }
            }
            return
        }

        // Ignore trackpad momentum completely (no momentum drift or spurious re-snapping).
        if !event.momentumPhase.isEmpty {
            return
        }

        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty else { return }

        let rawDX = event.scrollingDeltaX.isFinite ? event.scrollingDeltaX : 0
        let rawDY = event.scrollingDeltaY.isFinite ? event.scrollingDeltaY : 0
        let fingerDX = event.isDirectionInvertedFromDevice ? rawDX : -rawDX
        let fingerDY = event.isDirectionInvertedFromDevice ? rawDY : -rawDY
        let screenDX = fingerDX
        let screenDY = -fingerDY

        let isCancelled = event.phase.contains(.cancelled)
        let isEndedOrCancelled = event.phase.contains(.ended) || isCancelled

        if event.phase.contains(.mayBegin) && !event.phase.contains(.began) {
            // Two fingers touched. Nothing moves until it is a scroll.
        } else if event.phase.contains(.began) || event.phase.contains(.changed) {
            if !isDragging {
                beginPanSession()
            } else if event.phase.contains(.began) {
                heldTwoFingerTravel = .zero // the last gesture's end never came
            }
            if !isCancelled, screenDX != 0 || screenDY != 0 {
                applyTwoFingerDelta(dx: screenDX, dy: screenDY, at: event.timestamp)
            }
        }

        if isEndedOrCancelled, isDragging {
            let handledDeltaAlready = event.phase.contains(.mayBegin)
                || event.phase.contains(.began)
                || event.phase.contains(.changed)
            if !isCancelled, !handledDeltaAlready, screenDX != 0 || screenDY != 0 {
                applyTwoFingerDelta(dx: screenDX, dy: screenDY, at: event.timestamp)
            }
            finishPanSession(cancelled: isCancelled, at: event.timestamp)
        }
    }

    // MARK: Corner resize (#1601)

    /// (Media controls 2026-12-13) An edge drag: the corner whose drag it acts as (the opposite edge stays put, and
    /// so does the docked side) and the one axis the size follows.
    func beginEdgeResize(_ edge: MiniplayerEdge, at pointer: NSPoint? = nil) {
        let bottomStays = dockedCorner.map { $0 == .bottomLeft || $0 == .bottomRight } ?? true
        let rightStays = dockedCorner.map { $0 == .topRight || $0 == .bottomRight } ?? true
        switch edge {
        case .left: beginCornerResize(bottomStays ? .topLeft : .bottomLeft, axis: .horizontal, at: pointer)
        case .right: beginCornerResize(bottomStays ? .topRight : .bottomRight, axis: .horizontal, at: pointer)
        case .top: beginCornerResize(rightStays ? .topLeft : .topRight, axis: .vertical, at: pointer)
        case .bottom: beginCornerResize(rightStays ? .bottomLeft : .bottomRight, axis: .vertical, at: pointer)
        }
    }

    func beginCornerResize(_ corner: MiniplayerCorner, axis: MiniplayerResizeAxis = .both, at pointer: NSPoint? = nil) {
        cancelSnapAnimation()
        if isDragging { abandonPanSession() }
        guard let card = cardRectOnScreen else { return }
        let fixed: NSPoint
        switch corner {
        case .topLeft: fixed = NSPoint(x: card.maxX, y: card.minY)
        case .topRight: fixed = NSPoint(x: card.minX, y: card.minY)
        case .bottomLeft: fixed = NSPoint(x: card.maxX, y: card.maxY)
        case .bottomRight: fixed = NSPoint(x: card.minX, y: card.maxY)
        }
        cornerResize = (corner, fixed, dockedCorner != nil, axis)
        let dragged = NSPoint(x: corner == .topLeft || corner == .bottomLeft ? card.minX : card.maxX,
                              y: corner == .topLeft || corner == .topRight ? card.maxY : card.minY)
        if let pointer, pointer.x.isFinite, pointer.y.isFinite {
            resizeGrabOffset = NSPoint(x: pointer.x - dragged.x, y: pointer.y - dragged.y)
        } else {
            resizeGrabOffset = .zero
        }
        hasCustomFrame = true
        resizeLog.notice("miniplayer corner resize began (\(corner.rawValue, privacy: .public)), width \(Int(card.width))")
    }

    /// The card's corner follows the pointer; the opposite corner stays put and the video keeps its aspect ratio.
    func updateCornerResize(to pointer: NSPoint) {
        guard let resize = cornerResize, pointer.x.isFinite, pointer.y.isFinite else { return }
        let corner = NSPoint(x: pointer.x - resizeGrabOffset.x, y: pointer.y - resizeGrabOffset.y)
        let frame = Self.cornerResizedFrame(fixed: resize.fixed, dragged: resize.corner, pointer: corner,
                                            aspectRatio: videoAspectRatio, visibleFrame: activeScreenVisibleFrame(),
                                            axis: resize.axis)
        // The docked corner stays docked when it is the one that doesn't move.
        if let docked = dockedCorner, docked != Self.opposite(of: resize.corner) { dockedCorner = nil }
        setFrame(frame, display: true)
        cardView.layoutSubtreeIfNeeded()
        layoutLens()
    }

    func endCornerResize() {
        guard let resize = cornerResize else { return }
        cornerResize = nil
        resizeLog.notice("miniplayer corner resize ended, width \(Int(self.cardRectOnScreen?.width ?? 0))")
        // A docked panel that left its corner goes back to the nearest one (keeping its new size).
        if resize.wasDocked, dockedCorner == nil { snapToNearestCorner() }
    }

    static func opposite(of corner: MiniplayerCorner) -> MiniplayerCorner {
        switch corner {
        case .topLeft: return .bottomRight
        case .topRight: return .bottomLeft
        case .bottomLeft: return .topRight
        case .bottomRight: return .topLeft
        }
    }

    /// The panel frame for a corner drag: the card is `fixed`-anchored, as wide as the pointer reaches (horizontally,
    /// or vertically × the aspect ratio, whichever is larger), within the usual size limits and the screen.
    /// (Media controls 2026-12-13) `axis`: an edge drag follows only the pointer's distance across that edge.
    static func cornerResizedFrame(fixed: NSPoint, dragged: MiniplayerCorner, pointer: NSPoint, aspectRatio: CGFloat,
                                   visibleFrame: NSRect, axis: MiniplayerResizeAxis = .both) -> NSRect {
        let aspect = MiniplayerResizeMath.clampedAspectRatio(aspectRatio)
        let proposed: CGFloat
        switch axis {
        case .both: proposed = max(abs(pointer.x - fixed.x), abs(pointer.y - fixed.y) * aspect)
        case .horizontal: proposed = abs(pointer.x - fixed.x)
        case .vertical: proposed = abs(pointer.y - fixed.y) * aspect
        }
        let viewport = MiniplayerResizeMath.clampedViewportSize(
            proposedWidth: proposed, aspectRatio: aspect, visibleFrame: visibleFrame,
            padding: defaultMargin, panelExtra: MiniplayerCardView.panelExtra)
        let leftEdgeMoves = dragged == .topLeft || dragged == .bottomLeft
        let bottomEdgeMoves = dragged == .bottomLeft || dragged == .bottomRight
        let cardMinX = leftEdgeMoves ? fixed.x - viewport.width : fixed.x
        let cardMinY = bottomEdgeMoves ? fixed.y - viewport.height : fixed.y
        let inset = MiniplayerCardView.cardInset
        let size = MiniplayerCardView.panelSize(forViewportSize: viewport)
        let origin = NSPoint(x: cardMinX - inset, y: cardMinY - inset - AereTheme.shadowOffset)
        return MiniplayerResizeMath.clampedToVisibleFrame(NSRect(origin: origin, size: size), visibleFrame: visibleFrame)
    }

    func beginMouseDrag() {
        beginPanSession()
    }

    func updateMouseDrag(dx: CGFloat, dy: CGFloat, at timestamp: TimeInterval) {
        if !isDragging {
            beginPanSession()
        }
        applyPanDelta(dx: dx, dy: dy, at: timestamp)
    }

    func endMouseDrag(at timestamp: TimeInterval) {
        finishPanSession(cancelled: false, at: timestamp)
    }

    private func beginPanSession() {
        isDragging = true // before the snap is cancelled: fingers catching a sliding panel keep the pointer hidden
        cancelSnapAnimation()
        velocityBuffer.clear()
        heldTwoFingerTravel = .zero
        dockedCorner = nil
        hasCustomFrame = true
        unclampedPanOrigin = frame.origin
    }

    /// (#2458) Two fingers have to travel `twoFingerMoveThreshold` before they move the panel and hide the pointer:
    /// a two-finger click shakes by a point or two. The held travel is not lost.
    private func applyTwoFingerDelta(dx: CGFloat, dy: CGFloat, at timestamp: TimeInterval) {
        var delta = CGVector(dx: dx, dy: dy)
        if let held = heldTwoFingerTravel {
            delta = CGVector(dx: held.dx + dx, dy: held.dy + dy)
            guard hypot(delta.dx, delta.dy) >= Self.twoFingerMoveThreshold else {
                heldTwoFingerTravel = delta
                return
            }
            heldTwoFingerTravel = nil
        }
        cursorAutoHide.twoFingersMovedPanel()
        applyPanDelta(dx: delta.dx, dy: delta.dy, at: timestamp)
    }

    private func applyPanDelta(dx: CGFloat, dy: CGFloat, at timestamp: TimeInterval) {
        guard dx.isFinite, dy.isFinite else { return }
        velocityBuffer.append(dx: dx, dy: dy, at: timestamp)
        let base = unclampedPanOrigin ?? frame.origin
        let proposed = NSPoint(x: base.x + dx, y: base.y + dy)
        guard proposed.x.isFinite, proposed.y.isFinite else { return }
        unclampedPanOrigin = proposed
        let clamped = MiniplayerSnapper.rubberBandedOrigin(
            proposed: proposed,
            size: frame.size,
            screens: screensForLayout()
        )
        setFrameOrigin(clamped)
    }

    private func abandonPanSession() {
        velocityBuffer.clear()
        unclampedPanOrigin = nil
        isDragging = false
    }

    private func finishPanSession(cancelled: Bool, at timestamp: TimeInterval) {
        let velocity = cancelled ? .zero : velocityBuffer.velocity(at: timestamp)
        velocityBuffer.clear()
        unclampedPanOrigin = nil
        isDragging = false
        snapToNearestCorner(velocity: velocity)
        if !isSnapAnimating { cursorAutoHide.show() } // else once the slide to the corner is over
    }

    func snapToNearestCorner(velocity: CGVector = .zero) {
        let screens = screensForLayout()
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let target = MiniplayerSnapper.snapTarget(
            panelSize: frame.size,
            currentCenter: center,
            velocity: velocity,
            screens: screens,
            padding: Self.defaultMargin
        ) else { return }
        dockedCorner = target.corner
        hasCustomFrame = true
        animateFrame(to: target.frame)
    }

    /// Ends the slide to a corner, arrived or not: the pointer comes back, unless two fingers have caught the panel.
    func cancelSnapAnimation() {
        guard let snapTimer else { return }
        snapTimer.invalidate()
        self.snapTimer = nil
        if !isDragging { cursorAutoHide.show() }
    }

    private func animateFrame(to targetFrame: CGRect) {
        cancelSnapAnimation()
        if isTesting || AereTheme.reduceMotion || !isVisible {
            setFrame(targetFrame, display: true)
            cardView.layoutSubtreeIfNeeded()
            layoutLens()
            return
        }

        let startFrame = frame
        let duration = AereMotion.Timing.spaceSlide
        let startTime = ProcessInfo.processInfo.systemUptime
        let curve = AereMotion.Curve.fastStart

        snapTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - startTime
                let rawT = min(1.0, max(0.0, elapsed / duration))
                let eased = CGFloat(curve.value(at: rawT))
                let nextFrame = NSRect(
                    x: startFrame.origin.x + (targetFrame.origin.x - startFrame.origin.x) * eased,
                    y: startFrame.origin.y + (targetFrame.origin.y - startFrame.origin.y) * eased,
                    width: startFrame.size.width + (targetFrame.size.width - startFrame.size.width) * eased,
                    height: startFrame.size.height + (targetFrame.size.height - startFrame.size.height) * eased
                )
                self.setFrame(nextFrame, display: true)
                self.cardView.layoutSubtreeIfNeeded()
                self.layoutLens()
                if rawT >= 1.0 {
                    self.cancelSnapAnimation()
                }
            }
        }
    }
}

// MARK: - Card, Viewport, Outline & HUD Views

@MainActor
final class MiniplayerCardView: FlippedView {
    static let cardInset: CGFloat = 2
    static var panelExtra: CGFloat { cardInset * 2 + AereTheme.shadowOffset }
    static let cardSeed = AereTheme.seed(for: "miniplayerCard")

    let viewportContainer = MiniplayerViewportView()
    let outlineView = MiniplayerOutlineView()
    let hudContainer = MiniplayerHUDView()
    var onLayout: (() -> Void)?

    static func panelSize(forViewportSize viewport: NSSize) -> NSSize {
        NSSize(
            width: viewport.width + panelExtra,
            height: viewport.height + panelExtra
        )
    }

    var cardRect: NSRect {
        let off = AereTheme.shadowOffset
        return NSRect(
            x: Self.cardInset,
            y: Self.cardInset,
            width: max(0, bounds.width - Self.cardInset * 2 - off),
            height: max(0, bounds.height - Self.cardInset * 2 - off)
        )
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        ScribbleLabels.identify(self, "aere.miniplayerCard", label: "Miniplayer Card")
        addSubview(viewportContainer)
        addSubview(outlineView)
        addSubview(hudContainer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return hudContainer.hitTest(local) ?? hudContainer
    }

    override func layout() {
        super.layout()
        let rect = cardRect
        viewportContainer.frame = rect
        outlineView.frame = bounds
        hudContainer.frame = rect
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        outlineView.needsDisplay = true
        hudContainer.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let rect = cardRect
        let shadowPath = ScribblePen.roughRoundedRect(
            rect.offsetBy(dx: off, dy: off),
            radius: AereTheme.cornerRadius,
            seed: Self.cardSeed,
            wobble: 0.6,
            outline: false,
            anchored: true
        ).cgPath
        ScribbleTexture.fillChecker(
            ctx,
            area: shadowPath,
            color: AereTheme.Swatch.ink.cgColor(dark: dark),
            cell: AereTheme.checkerCell
        )
        let facePath = ScribblePen.roughRoundedRect(
            rect,
            radius: AereTheme.cornerRadius,
            seed: Self.cardSeed,
            wobble: 0.6,
            outline: false,
            anchored: true
        ).cgPath
        ctx.addPath(facePath)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
    }
}

@MainActor
final class MiniplayerViewportView: FlippedView {
    var onLayout: (() -> Void)?
    let lensView = MiniplayerLensView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizesSubviews = false
        layer?.cornerRadius = AereTheme.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        ScribbleLabels.identify(self, "aere.miniplayerViewport", label: "Miniplayer Video")
        lensView.alphaValue = 0
        addSubview(lensView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// (#910) The clipping "lens" the hosted web view lives in: bounds = the part of the page on show (the video), frame
/// = that part fitted into the viewport. Never takes events (the HUD above does), never draws.
@MainActor
final class MiniplayerLensView: FlippedView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        autoresizesSubviews = false
        identifier = NSUserInterfaceItemIdentifier("aere.miniplayerLens")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class MiniplayerOutlineView: FlippedView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let inset = MiniplayerCardView.cardInset
        let rect = NSRect(
            x: inset,
            y: inset,
            width: max(0, bounds.width - inset * 2 - off),
            height: max(0, bounds.height - inset * 2 - off)
        ).insetBy(dx: 0.5, dy: 0.5)
        ctx.addPath(ScribblePen.roughRoundedRect(
            rect,
            radius: AereTheme.cornerRadius,
            seed: MiniplayerCardView.cardSeed,
            wobble: 0.6,
            outline: true,
            anchored: true
        ).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

// MARK: - Scribble Hover HUD & Controls

@MainActor
final class MiniplayerSkipButton: ScribbleIconButton {
    enum Direction {
        case backward
        case forward
    }

    let direction: Direction
    /// (Media controls 2026-12-13) The number drawn inside the arrow: `MediaTransport.skipInterval`.
    var seconds = Int(MediaTransport.skipInterval) { didSet { if seconds != oldValue { needsDisplay = true } } }
    /// The digits' size (the sidebar card's smaller buttons draw them smaller).
    var digitSize: CGFloat = 7.5

    init(direction: Direction, identifier: String, label: String) {
        self.direction = direction
        super.init(glyph: direction == .backward ? .back : .forward, identifier: identifier, label: label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let box = bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: sink, dy: sink)

        if isHighlighted && isEnabled {
            let face = ScribblePen.roughRoundedRect(box, radius: 7, seed: seed, wobble: 0.5, outline: false).cgPath
            ctx.addPath(face)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.45)!)
            ctx.fillPath()
        }

        let inkColor = (isEnabled ? glyphColor : .inkFaint).cgColor(dark: dark)
        let center = CGPoint(x: box.midX, y: box.midY + 0.5)
        let radius = min(box.width, box.height) * 0.37

        // Hand-drawn circular arc + arrowhead.
        let path = CGMutablePath()
        let segments = 18
        var arcPoints: [CGPoint] = []
        let resolvedStart = direction == .backward ? (-CGFloat.pi * 0.68) : (-CGFloat.pi * 0.32)
        let sweep: CGFloat = direction == .backward ? (CGFloat.pi * 1.55) : (-CGFloat.pi * 1.55)
        let resolvedEnd = resolvedStart + sweep
        for i in 0...segments {
            let t = CGFloat(i) / CGFloat(segments)
            let angle = resolvedStart + (resolvedEnd - resolvedStart) * t
            let wob = 1 + CGFloat(ScribbleNoise.wobble(Double(angle), seed: seed)) * 0.05
            arcPoints.append(CGPoint(x: center.x + cos(angle) * radius * wob, y: center.y + sin(angle) * radius * wob))
        }
        path.addPath(ScribblePen.curve(through: arcPoints).cgPath)

        if arcPoints.count >= 2 {
            let tip = arcPoints[0]
            let prev = arcPoints[1]
            let dx = tip.x - prev.x
            let dy = tip.y - prev.y
            let len = max(0.001, hypot(dx, dy))
            let ux = dx / len
            let uy = dy / len
            let head: CGFloat = 3.2
            let angle = CGFloat.pi * 0.72
            let cosA = cos(angle)
            let sinA = sin(angle)
            let leftWing = CGPoint(
                x: tip.x + head * (ux * cosA - uy * sinA),
                y: tip.y + head * (ux * sinA + uy * cosA)
            )
            let rightWing = CGPoint(
                x: tip.x + head * (ux * cosA + uy * sinA),
                y: tip.y + head * (-ux * sinA + uy * cosA)
            )
            path.move(to: leftWing)
            path.addLine(to: tip)
            path.addLine(to: rightWing)
        }

        ctx.addPath(path)
        ctx.setStrokeColor(inkColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        let text = "\(seconds)" as NSString
        let font = AereTheme.nsBodyFont(size: digitSize, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isEnabled ? glyphColor.resolved(dark: dark) : AereTheme.Swatch.inkFaint.resolved(dark: dark),
        ]
        let textSize = text.size(withAttributes: attrs)
        text.draw(
            at: NSPoint(x: center.x - textSize.width / 2, y: center.y - textSize.height / 2 + 0.5),
            withAttributes: attrs
        )
    }
}

@MainActor
final class MiniplayerScrubBarView: FlippedView {
    private(set) var progress: CGFloat = 0
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isScrubbing = false
    private var isHovering = false
    private var trackingArea: NSTrackingArea?

    var onSeekFraction: ((Double) -> Void)?
    var onScrubStateChanged: ((Bool) -> Void)?

    private static let horizontalInset: CGFloat = 6
    private static let trackHeight: CGFloat = 6

    override convenience init(frame frameRect: NSRect) {
        self.init(identifier: "aere.miniplayerScrubBar", label: "Timeline")
        frame = frameRect
    }

    /// (Media controls 2026-12-13) The sidebar media card uses the same timeline under its own identifier.
    init(identifier: String, label: String) {
        super.init(frame: .zero)
        wantsLayer = true
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityValue("0.00")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(currentTime: Double, duration: Double) {
        let safeDuration = (duration.isFinite && duration > 0) ? duration : 0
        let safeCurrent = (currentTime.isFinite && currentTime >= 0) ? currentTime : 0
        self.currentTime = safeCurrent
        self.duration = safeDuration
        let next = safeDuration > 0 ? CGFloat(min(1, max(0, safeCurrent / safeDuration))) : 0
        setProgress(next)
    }

    private func setProgress(_ value: CGFloat) {
        let clamped = value.isFinite ? min(1, max(0, value)) : 0
        if abs(progress - clamped) > 0.0001 {
            progress = clamped
            needsDisplay = true
        }
        setAccessibilityValue(String(format: "%.2f", Double(clamped)))
    }

    var trackRect: NSRect {
        let width = max(12, bounds.width - Self.horizontalInset * 2)
        return NSRect(
            x: Self.horizontalInset,
            y: (bounds.height - Self.trackHeight) / 2,
            width: width,
            height: Self.trackHeight
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func resetScrubState() {
        isScrubbing = false
        isHovering = false
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isScrubbing = true
        onScrubStateChanged?(true)
        let fraction = fraction(for: event)
        setProgress(duration > 0 ? CGFloat(fraction) : 0)
        onSeekFraction?(fraction)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isScrubbing else { return }
        let fraction = fraction(for: event)
        setProgress(duration > 0 ? CGFloat(fraction) : 0)
        onSeekFraction?(fraction)
    }

    override func mouseUp(with event: NSEvent) {
        guard isScrubbing else { return }
        let fraction = fraction(for: event)
        setProgress(duration > 0 ? CGFloat(fraction) : 0)
        onSeekFraction?(fraction)
        isScrubbing = false
        onScrubStateChanged?(false)
        needsDisplay = true
    }

    private func fraction(for event: NSEvent) -> Double {
        let local = convert(event.locationInWindow, from: nil)
        let track = trackRect
        guard track.width > 0 else { return 0 }
        return Double(min(1, max(0, (local.x - track.minX) / track.width)))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let track = trackRect
        let seed = AereTheme.seed(for: "miniplayerScrubBar")

        let trackPath = ScribblePen.roughRoundedRect(
            track,
            radius: Self.trackHeight / 2,
            seed: seed,
            wobble: 0.25,
            outline: false
        ).cgPath

        ctx.addPath(trackPath)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fillPath()

        let thumbX = track.minX + track.width * progress
        if progress > 0 {
            ctx.saveGState()
            ctx.addPath(trackPath)
            ctx.clip()
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fill(CGRect(x: track.minX, y: track.minY - 2, width: max(0, thumbX - track.minX), height: track.height + 4))
            ctx.restoreGState()
        }

        let outlinePath = ScribblePen.roughRoundedRect(
            track,
            radius: Self.trackHeight / 2,
            seed: seed,
            wobble: 0.25,
            outline: true
        ).cgPath
        ctx.addPath(outlinePath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        let thumbRadius: CGFloat = (isHovering || isScrubbing) ? 5.5 : 4.5
        let thumbRect = CGRect(
            x: thumbX - thumbRadius,
            y: track.midY - thumbRadius,
            width: thumbRadius * 2,
            height: thumbRadius * 2
        )
        let thumbPath = ScribblePen.loop(
            in: thumbRect,
            seed: seed &+ 7,
            extraTurn: 0.08,
            tilt: 0,
            drift: 0.02,
            wobble: 0.04
        ).cgPath
        ctx.addPath(thumbPath)
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(thumbPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
    }
}

@MainActor
final class MiniplayerHUDView: FlippedView {
    let backToTabButton = ScribbleIconButton(
        glyph: .expand,
        identifier: "aere.miniplayerBackToTabButton",
        label: "Back to Tab"
    )
    let closeButton = ScribbleIconButton(
        glyph: .close,
        identifier: "aere.miniplayerCloseButton",
        label: "Close Miniplayer"
    )
    /// (2026-12-09) Hides the miniplayer; the audio / video keeps playing in its tab.
    let minimizeButton = ScribbleIconButton(
        glyph: .minimize,
        identifier: "aere.miniplayerMinimizeButton",
        label: "Minimize Miniplayer"
    )
    let skipBackButton = MiniplayerSkipButton(
        direction: .backward,
        identifier: "aere.miniplayerSkipBackButton",
        label: "Skip Back 10 Seconds"
    )
    let playPauseButton = ScribbleIconButton(
        glyph: .pause,
        identifier: "aere.miniplayerPlayPauseButton",
        label: "Pause"
    )
    let skipForwardButton = MiniplayerSkipButton(
        direction: .forward,
        identifier: "aere.miniplayerSkipForwardButton",
        label: "Skip Forward 10 Seconds"
    )
    let muteButton = ScribbleIconButton(
        glyph: .speaker,
        identifier: "aere.miniplayerMuteButton",
        label: "Mute"
    )
    /// (Media controls 2026-12-13) Shown only where the page offers track changes.
    let previousTrackButton = ScribbleIconButton(
        glyph: .previousTrack,
        identifier: "aere.miniplayerPreviousTrackButton",
        label: "Previous Track"
    )
    let nextTrackButton = ScribbleIconButton(
        glyph: .nextTrack,
        identifier: "aere.miniplayerNextTrackButton",
        label: "Next Track"
    )
    let scrubBar = MiniplayerScrubBarView()
    /// (Media controls 2026-12-13) Elapsed / remaining time beside the timeline (roomy layout only), "Live" instead of
    /// the timeline for a live stream.
    let elapsedLabel = ScribbleLabels.body("0:00", size: 10, swatch: .ink, weight: .medium)
    let remainingLabel = ScribbleLabels.body("-0:00", size: 10, swatch: .ink, weight: .medium)
    let liveLabel = ScribbleLabels.body("Live", size: 10.5, swatch: .ink, weight: .semibold)
    private(set) var mediaState = MiniplayerMediaState()

    var onBackToTab: (() -> Void)?
    var onClose: (() -> Void)?
    var onMinimize: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onSkipBack: (() -> Void)?
    var onSkipForward: (() -> Void)?
    var onMute: (() -> Void)?
    var onChangeTrack: ((Bool) -> Void)?
    var onSeekFraction: ((Double) -> Void)? {
        didSet {
            scrubBar.onSeekFraction = { [weak self] fraction in
                guard let self else { return }
                if self.mediaState.duration > 0 {
                    self.showTimes(elapsed: self.mediaState.duration * min(1, max(0, fraction)),
                                   duration: self.mediaState.duration)
                }
                self.onSeekFraction?(fraction)
            }
        }
    }
    /// (PiP build, #965) Pointer events for the panel's pointer hiding.
    var onPointerMoved: (() -> Void)?
    var onPointerExited: (() -> Void)?

    var isTesting = false
    private(set) var isPointerInside = false
    private(set) var trackingArea: NSTrackingArea?
    private var hideTimer: Timer?

    private var mouseStartScreen: NSPoint?
    private var lastMouseScreen: NSPoint?
    private var didDragPastThreshold = false
    private var pendingDoubleClick = false
    /// (2026-12-11, #1601) A press within this distance of a card corner resizes the panel from that corner.
    /// (Media controls 2026-12-13) Widened from 14 pt: the controls under a grab zone win over it instead
    /// (`resizeHandle(at:)`), so the zone no longer has to stay clear of the close button.
    static let cornerGrabSize: CGFloat = 26
    /// (Media controls 2026-12-13) A press within this distance of an edge (away from the corners) resizes along it.
    static let edgeGrabSize: CGFloat = 12
    /// The corner being dragged (a resize in progress, an edge drag included), nil otherwise.
    private(set) var resizingCorner: MiniplayerCorner?
    /// The corner under the pointer (drawn in the accent by `gripsView`), nil otherwise.
    private(set) var hoveredCorner: MiniplayerCorner? {
        didSet { if hoveredCorner != oldValue { gripsView.highlighted = hoveredCorner } }
    }
    /// Small hand-drawn brackets in the four corners, shown with the HUD: the corners can be dragged.
    let gripsView = MiniplayerResizeGripsView()

    /// (2026-12-09) Larger targets: the owner found 22–24 pt "too small and awkwardly precise".
    private static let buttonSize: CGFloat = 30
    private static let barButtonSize: CGFloat = 32
    private static let barButtonSpacing: CGFloat = 14
    private static let pillPadding: CGFloat = 4
    private static let pillInset: CGFloat = 8
    private static let bottomBarHeight: CGFloat = 58
    /// Buttons in the top pill (minimize, back to tab, close).
    private static let topButtonCount: CGFloat = 3
    private static let maxBottomBarWidth: CGFloat = 340
    private static let dragThreshold: CGFloat = 3.0
    private static let hoverHideDelay: TimeInterval = 0.25

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        alphaValue = 0
        ScribbleLabels.identify(self, "aere.miniplayerHUD", label: "Miniplayer Controls")

        backToTabButton.lineWidth = 1.4
        backToTabButton.target = self
        backToTabButton.action = #selector(backToTabAction)

        closeButton.lineWidth = 1.4
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        closeButton.toolTip = "Close (pauses)"

        minimizeButton.lineWidth = 1.5
        minimizeButton.target = self
        minimizeButton.action = #selector(minimizeAction)
        minimizeButton.toolTip = "Minimize (keeps playing)"
        backToTabButton.toolTip = "Back to Tab"

        skipBackButton.lineWidth = 1.35
        skipBackButton.target = self
        skipBackButton.action = #selector(skipBackAction)

        playPauseButton.lineWidth = 1.45
        playPauseButton.setAccessibilityValue("playing")
        playPauseButton.target = self
        playPauseButton.action = #selector(playPauseAction)

        skipForwardButton.lineWidth = 1.35
        skipForwardButton.target = self
        skipForwardButton.action = #selector(skipForwardAction)

        muteButton.lineWidth = 1.4
        muteButton.setAccessibilityValue("unmuted")
        muteButton.target = self
        muteButton.action = #selector(muteAction)

        for (button, action) in [(previousTrackButton, #selector(previousTrackAction)),
                                 (nextTrackButton, #selector(nextTrackAction))] {
            button.lineWidth = 1.4
            button.target = self
            button.action = action
            button.isHidden = true
        }
        for (label, identifier) in [(elapsedLabel, "aere.miniplayerElapsedTime"),
                                    (remainingLabel, "aere.miniplayerRemainingTime"),
                                    (liveLabel, "aere.miniplayerLiveLabel")] {
            ScribbleLabels.identify(label, identifier)
            label.isHidden = true
        }
        elapsedLabel.alignment = .left
        remainingLabel.alignment = .right
        liveLabel.alignment = .center
        liveLabel.setAccessibilityLabel("Live stream")

        scrubBar.onScrubStateChanged = { [weak self] scrubbing in
            guard let self else { return }
            if scrubbing {
                self.cancelHideTimer()
                self.setHUDVisible(true)
            } else if !self.isPointerInside {
                self.scheduleHide()
            }
        }

        [gripsView, minimizeButton, backToTabButton, closeButton, scrubBar, elapsedLabel, remainingLabel, liveLabel,
         previousTrackButton, skipBackButton, playPauseButton, skipForwardButton, nextTrackButton, muteButton]
            .forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isHUDVisible: Bool { alphaValue > 0.01 }

    /// (#1601) The card corner whose grab square holds `local` (this view's flipped coordinates), nil elsewhere or on a
    /// card too small to tell corners from the controls.
    func resizeCorner(at local: NSPoint) -> MiniplayerCorner? {
        resizeHandle(at: local)?.corner
    }

    /// (Media controls 2026-12-13) Where a press at `local` resizes from: a corner (`cornerGrabSize` square) or an edge
    /// (`edgeGrabSize` band), both narrower on a small card. Never over a control: a button or the timeline
    /// under the point keeps its click. Nil on a card too small to tell the zones from the controls.
    func resizeHandle(at local: NSPoint) -> MiniplayerResizeHandle? {
        // A small or very wide card keeps its zones, narrower (a 240 pt wide 2.39:1 video is 100 pt tall).
        let shortSide = min(bounds.width, bounds.height)
        let grab = min(Self.cornerGrabSize, shortSide / 4), edge = min(Self.edgeGrabSize, shortSide / 6)
        guard shortSide >= 40, bounds.contains(local) else { return nil }
        if controlContains(local) { return nil }
        let left = local.x <= grab, right = local.x >= bounds.width - grab
        let top = local.y <= grab, bottom = local.y >= bounds.height - grab
        switch (left, right, top, bottom) {
        case (true, _, true, _): return .corner(.topLeft)
        case (_, true, true, _): return .corner(.topRight)
        case (true, _, _, true): return .corner(.bottomLeft)
        case (_, true, _, true): return .corner(.bottomRight)
        default: break
        }
        if local.x <= edge { return .edge(.left) }
        if local.x >= bounds.width - edge { return .edge(.right) }
        if local.y <= edge { return .edge(.top) }
        if local.y >= bounds.height - edge { return .edge(.bottom) }
        return nil
    }

    /// A shown button or the timeline is under `local`.
    private func controlContains(_ local: NSPoint) -> Bool {
        let controls: [NSView] = [minimizeButton, backToTabButton, closeButton, scrubBar, previousTrackButton,
                                  skipBackButton, playPauseButton, skipForwardButton, nextTrackButton, muteButton]
        return controls.contains { !$0.isHidden && $0.frame.contains(local) }
    }

    /// The zone under the pointer (corner or edge), nil otherwise.
    private(set) var hoveredHandle: MiniplayerResizeHandle?

    private func updateResizeCursor(at local: NSPoint) {
        let handle = resizeHandle(at: local)
        guard handle != hoveredHandle || handle != nil else { return }
        hoveredHandle = handle
        hoveredCorner = handle?.corner
        if let handle { Self.resizeCursor(for: handle).set() } else if resizingCorner == nil { NSCursor.arrow.set() }
    }

    static func resizeCursor(for handle: MiniplayerResizeHandle) -> NSCursor {
        switch handle {
        case let .corner(corner): return resizeCursor(for: corner)
        case let .edge(edge):
            let position: NSCursor.FrameResizePosition
            switch edge {
            case .left: position = .left
            case .right: position = .right
            case .top: position = .top
            case .bottom: position = .bottom
            }
            return NSCursor.frameResize(position: position, directions: .all)
        }
    }

    static func resizeCursor(for corner: MiniplayerCorner) -> NSCursor {
        let position: NSCursor.FrameResizePosition
        switch corner {
        case .topLeft: position = .topLeft
        case .topRight: position = .topRight
        case .bottomLeft: position = .bottomLeft
        case .bottomRight: position = .bottomRight
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    func apply(_ state: MiniplayerMediaState) {
        playPauseButton.glyph = state.isPlaying ? .pause : .play
        playPauseButton.setAccessibilityLabel(state.isPlaying ? "Pause" : "Play")
        playPauseButton.setAccessibilityValue(state.isPlaying ? "playing" : "paused")

        muteButton.glyph = state.isMuted ? .speakerMuted : .speaker
        muteButton.setAccessibilityLabel(state.isMuted ? "Unmute" : "Mute")
        muteButton.setAccessibilityValue(state.isMuted ? "muted" : "unmuted")

        // (Media controls 2026-12-13) Only the buttons that apply; a live stream has no timeline.
        let layoutChanged = state.offersTrackChange != mediaState.offersTrackChange || state.canSeek != mediaState.canSeek
            || state.isLive != mediaState.isLive || (state.duration > 0) != (mediaState.duration > 0)
        mediaState = state
        previousTrackButton.isHidden = !state.offersTrackChange
        nextTrackButton.isHidden = !state.offersTrackChange
        skipBackButton.isHidden = !state.canSeek
        skipForwardButton.isHidden = !state.canSeek
        scrubBar.isHidden = state.isLive
        liveLabel.isHidden = !state.isLive
        if !scrubBar.isScrubbing {
            scrubBar.update(currentTime: state.currentTime, duration: state.duration)
            showTimes(elapsed: state.currentTime, duration: state.duration)
        }
        if layoutChanged { needsLayout = true }
    }

    /// The elapsed / remaining labels (shown in the roomy layout when there is a timeline).
    private func showTimes(elapsed: Double, duration: Double) {
        guard duration > 0 else { return }
        let clamped = min(max(0, elapsed), duration)
        elapsedLabel.stringValue = MediaTransport.clock(clamped)
        remainingLabel.stringValue = MediaTransport.remaining(clamped, of: duration)
        elapsedLabel.setAccessibilityValue(elapsedLabel.stringValue)
        remainingLabel.setAccessibilityValue(remainingLabel.stringValue)
    }

    func resetHoverState() {
        cancelHideTimer()
        isPointerInside = false
        mouseStartScreen = nil
        lastMouseScreen = nil
        didDragPastThreshold = false
        pendingDoubleClick = false
        if resizingCorner != nil { (window as? MiniplayerPanel)?.endCornerResize() }
        resizingCorner = nil
        hoveredCorner = nil
        hoveredHandle = nil
        scrubBar.resetScrubState()
        setHUDVisible(false, immediate: true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // A pointer we know is inside (it was there when the panel appeared, or a gesture came from it) must still
        // get its mouse-exited: AppKit only reports leaving an area it saw entered.
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        if isPointerInside { options.insert(.assumeInside) }
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    /// The pointer is over the panel without a mouse-entered event (appeared under it, or a gesture came first).
    func pointerArrived() {
        let wasInside = isPointerInside
        isPointerInside = true
        cancelHideTimer()
        setHUDVisible(true)
        if !wasInside {
            updateTrackingAreas()
            if resizingCorner == nil { NSCursor.arrow.set() } // as in `mouseEntered`, which doesn't come now
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        cancelHideTimer()
        setHUDVisible(true)
        // (#2458) The pointer is seen from the start now: not with the hand or the text beam of the page behind.
        if resizingCorner == nil, resizeHandle(at: convert(event.locationInWindow, from: nil)) == nil { NSCursor.arrow.set() }
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            isPointerInside = true
            cancelHideTimer()
            if !isHUDVisible {
                setHUDVisible(true)
            }
            onPointerMoved?()
        }
        updateResizeCursor(at: local)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        if resizingCorner == nil, hoveredHandle != nil { hoveredHandle = nil; hoveredCorner = nil; NSCursor.arrow.set() }
        onPointerExited?()
        guard !scrubBar.isScrubbing else { return }
        scheduleHide()
    }

    override func scrollWheel(with event: NSEvent) {
        (window as? MiniplayerPanel)?.handleScrollWheel(event)
    }

    override func magnify(with event: NSEvent) {
        (window as? MiniplayerPanel)?.noteGestureContact() // (2026-12-12) a pinch does nothing
    }

    override func mouseDown(with event: NSEvent) {
        guard let panel = window as? MiniplayerPanel else { return }
        panel.cancelSnapAnimation()
        let screenPoint = panel.convertPoint(toScreen: event.locationInWindow)
        if let handle = resizeHandle(at: convert(event.locationInWindow, from: nil)) {
            // (#1601) A press on a corner resizes from it; the opposite corner stays where it is. (Media controls
            // 2026-12-13) A press on an edge resizes along it; the opposite edge stays.
            cancelHideTimer()
            setHUDVisible(true)
            switch handle {
            case let .corner(corner):
                hoveredCorner = corner
                panel.beginCornerResize(corner, at: screenPoint)
            case let .edge(edge):
                panel.beginEdgeResize(edge, at: screenPoint)
            }
            resizingCorner = panel.cornerResize?.corner
            return
        }
        mouseStartScreen = screenPoint
        lastMouseScreen = screenPoint
        didDragPastThreshold = false
        pendingDoubleClick = (event.clickCount == 2)
    }

    override func mouseDragged(with event: NSEvent) {
        if resizingCorner != nil, let panel = window as? MiniplayerPanel {
            panel.updateCornerResize(to: panel.convertPoint(toScreen: event.locationInWindow))
            return
        }
        guard let panel = window as? MiniplayerPanel, let start = mouseStartScreen else { return }
        let screenPoint = panel.convertPoint(toScreen: event.locationInWindow)
        if !didDragPastThreshold {
            let moved = hypot(screenPoint.x - start.x, screenPoint.y - start.y)
            guard moved >= Self.dragThreshold else { return }
            didDragPastThreshold = true
            pendingDoubleClick = false
            panel.beginMouseDrag()
        }
        let prev = lastMouseScreen ?? start
        let dx = screenPoint.x - prev.x
        let dy = screenPoint.y - prev.y
        lastMouseScreen = screenPoint
        panel.updateMouseDrag(dx: dx, dy: dy, at: event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        if resizingCorner != nil {
            resizingCorner = nil
            (window as? MiniplayerPanel)?.endCornerResize()
            updateResizeCursor(at: convert(event.locationInWindow, from: nil))
            if !isPointerInside { scheduleHide() }
            return
        }
        defer {
            mouseStartScreen = nil
            lastMouseScreen = nil
            didDragPastThreshold = false
            pendingDoubleClick = false
        }
        guard let panel = window as? MiniplayerPanel else { return }
        if didDragPastThreshold {
            panel.endMouseDrag(at: event.timestamp)
        } else if pendingDoubleClick || event.clickCount == 2 {
            onBackToTab?()
        }
    }

    private func scheduleHide() {
        cancelHideTimer()
        if isTesting || AereTheme.reduceMotion {
            setHUDVisible(false, immediate: true)
            return
        }
        hideTimer = Timer.scheduledTimer(withTimeInterval: Self.hoverHideDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPointerInside, !self.scrubBar.isScrubbing else { return }
                self.setHUDVisible(false)
            }
        }
    }

    private func cancelHideTimer() {
        hideTimer?.invalidate()
        hideTimer = nil
    }

    private func setHUDVisible(_ visible: Bool, immediate: Bool = false) {
        let targetAlpha: CGFloat = visible ? 1 : 0
        if immediate || isTesting || AereTheme.reduceMotion {
            alphaValue = targetAlpha
            return
        }
        let duration = visible ? AereMotion.Timing.floatingReveal : AereMotion.Timing.floatingHide
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = (visible ? AereMotion.Curve.fastStart : AereMotion.Curve.exit).timingFunction
            animator().alphaValue = targetAlpha
        }
    }

    private struct HUDLayoutMetrics {
        let topPillRect: NSRect
        let bottomBarRect: NSRect
        let pillPadding: CGFloat
        let topButtonSize: CGFloat
        let scrubBarRect: NSRect
        let barButtonSize: CGFloat
        let barButtonsY: CGFloat
        let barButtonSpacing: CGFloat
    }

    private func computeHUDLayout() -> HUDLayoutMetrics {
        let width = max(0, bounds.width)
        let height = max(0, bounds.height)
        let shadow: CGFloat = 2

        guard width >= 1, height >= 1 else {
            return HUDLayoutMetrics(
                topPillRect: .zero,
                bottomBarRect: .zero,
                pillPadding: 0,
                topButtonSize: 0,
                scrubBarRect: .zero,
                barButtonSize: 0,
                barButtonsY: 0,
                barButtonSpacing: 0
            )
        }

        if height >= 100 && width >= 200 {
            let inset = Self.pillInset
            let pad = Self.pillPadding
            let btnSize = Self.buttonSize
            let pillWidth = pad * 2 + btnSize * Self.topButtonCount + 2 * (Self.topButtonCount - 1)
            let pillHeight = pad * 2 + btnSize
            let pill = NSRect(
                x: max(inset, width - inset - pillWidth - shadow),
                y: inset,
                width: pillWidth,
                height: pillHeight
            )

            let available = max(120, width - inset * 2 - shadow)
            let barWidth = min(Self.maxBottomBarWidth, available)
            let barX = max(inset, (width - barWidth - shadow) / 2)
            let barY = max(pill.maxY + 4, height - inset - Self.bottomBarHeight - shadow)
            let bar = NSRect(x: barX, y: barY, width: barWidth, height: Self.bottomBarHeight)

            let scrubRect = NSRect(
                x: bar.minX + 6,
                y: bar.minY + 4,
                width: max(40, bar.width - 12),
                height: 18
            )
            return HUDLayoutMetrics(
                topPillRect: pill,
                bottomBarRect: bar,
                pillPadding: pad,
                topButtonSize: btnSize,
                scrubBarRect: scrubRect,
                barButtonSize: Self.barButtonSize,
                barButtonsY: bar.minY + 23,
                barButtonSpacing: Self.barButtonSpacing
            )
        }

        if height >= 76 && width >= 160 {
            let inset: CGFloat = 4
            let pad: CGFloat = 3
            let topBtn: CGFloat = 24
            let gaps = 2 * (Self.topButtonCount - 1)
            let pillWidth = min(pad * 2 + topBtn * Self.topButtonCount + gaps, max(1, width - inset * 2 - shadow))
            let resolvedTopBtn = max(8, floor((pillWidth - pad * 2 - gaps) / Self.topButtonCount))
            let pillHeight = pad * 2 + resolvedTopBtn
            let pill = NSRect(
                x: max(inset, width - inset - pillWidth - shadow),
                y: inset,
                width: pillWidth,
                height: pillHeight
            )

            let gap: CGFloat = 3
            let barY = pill.maxY + gap
            let maxBarHeight = max(20, height - inset - shadow - barY)
            let barHeight = min(42, maxBarHeight)
            let barWidth = min(Self.maxBottomBarWidth, max(1, width - inset * 2 - shadow))
            let barX = max(inset, (width - barWidth - shadow) / 2)
            let bar = NSRect(x: barX, y: barY, width: barWidth, height: barHeight)

            let scrubHeight: CGFloat = min(13, max(6, floor(barHeight * 0.32)))
            let scrubRect = NSRect(
                x: bar.minX + 6,
                y: bar.minY + 3,
                width: max(20, bar.width - 12),
                height: scrubHeight
            )
            let barBtn = min(24, max(12, barHeight - 18))
            let buttonsY = max(scrubRect.maxY + 2, bar.maxY - barBtn - 3)
            let spacing = min(8, max(2, floor((bar.width - 4 * barBtn - 12) / 3)))
            return HUDLayoutMetrics(
                topPillRect: pill,
                bottomBarRect: bar,
                pillPadding: pad,
                topButtonSize: resolvedTopBtn,
                scrubBarRect: scrubRect,
                barButtonSize: barBtn,
                barButtonsY: buttonsY,
                barButtonSpacing: spacing
            )
        }

        // Side-by-side fallback for ultra-short or ultra-narrow bounds: never overlap or clip outside bounds.
        let inset: CGFloat = min(3, max(1, floor(min(width, height) * 0.05)))
        let pad: CGFloat = 2
        let maxTopBtn = max(6, floor(height - inset * 2 - shadow - pad * 2))
        let topBtn = min(20, maxTopBtn)
        let gaps = 2 * (Self.topButtonCount - 1)
        let desiredPillWidth = pad * 2 + topBtn * Self.topButtonCount + gaps
        let pillWidth = min(desiredPillWidth, max(1, floor(width * 0.42)))
        let resolvedTopBtn = max(4, min(topBtn, floor((pillWidth - pad * 2 - gaps) / Self.topButtonCount)))
        let pillHeight = min(pad * 2 + resolvedTopBtn, max(1, height - inset * 2 - shadow))
        let pillY = max(inset, (height - pillHeight - shadow) / 2)
        let pill = NSRect(
            x: max(inset, width - inset - pillWidth - shadow),
            y: pillY,
            width: pillWidth,
            height: pillHeight
        )

        let gap: CGFloat = 4
        let availableBarWidth = max(1, pill.minX - gap - inset)
        let barWidth = min(Self.maxBottomBarWidth, availableBarWidth)
        let barHeight = min(40, max(1, height - inset * 2 - shadow))
        let barY = max(inset, (height - barHeight - shadow) / 2)
        let bar = NSRect(x: inset, y: barY, width: barWidth, height: barHeight)

        let scrubHeight = min(13, max(4, floor(barHeight * 0.34)))
        let scrubRect = NSRect(
            x: bar.minX + min(6, bar.width * 0.1),
            y: bar.minY + 2,
            width: max(1, bar.width - min(12, bar.width * 0.2)),
            height: scrubHeight
        )
        let availableBtnHeight = max(4, bar.maxY - scrubRect.maxY - 3)
        let maxBtnByWidth = max(4, floor((bar.width - 8 - 6) / 4))
        let barBtn = min(18, min(availableBtnHeight, maxBtnByWidth))
        let buttonsY = min(bar.maxY - barBtn, max(scrubRect.maxY + 1, bar.maxY - barBtn - 2))
        let spacing = min(8, max(1, floor((bar.width - 4 * barBtn - 8) / 3)))
        return HUDLayoutMetrics(
            topPillRect: pill,
            bottomBarRect: bar,
            pillPadding: pad,
            topButtonSize: resolvedTopBtn,
            scrubBarRect: scrubRect,
            barButtonSize: barBtn,
            barButtonsY: buttonsY,
            barButtonSpacing: spacing
        )
    }

    var topPillRect: NSRect { computeHUDLayout().topPillRect }
    var bottomBarRect: NSRect { computeHUDLayout().bottomBarRect }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        // (#1601) A press in a corner or (2026-12-13) edge zone resizes; a control under it keeps its click
        // (`resizeHandle(at:)` leaves the controls out).
        if resizeHandle(at: local) != nil { return self }
        let hit = super.hitTest(point)
        return hit == nil || hit === gripsView ? self : hit
    }

    override func layout() {
        super.layout()
        gripsView.frame = bounds
        let layout = computeHUDLayout()
        let pill = layout.topPillRect
        let topPad = layout.pillPadding
        let topBtn = layout.topButtonSize
        minimizeButton.frame = NSRect(
            x: pill.minX + topPad,
            y: pill.minY + topPad,
            width: topBtn,
            height: topBtn
        )
        backToTabButton.frame = NSRect(
            x: minimizeButton.frame.maxX + 2,
            y: pill.minY + topPad,
            width: topBtn,
            height: topBtn
        )
        closeButton.frame = NSRect(
            x: backToTabButton.frame.maxX + 2,
            y: pill.minY + topPad,
            width: topBtn,
            height: topBtn
        )

        let bar = layout.bottomBarRect
        // (Media controls 2026-12-13) Elapsed | timeline | remaining when the bar is roomy enough; "Live" in the
        // timeline's place for a live stream.
        var scrubRect = layout.scrubBarRect
        let showsTimes = !mediaState.isLive && mediaState.duration > 0 && scrubRect.width >= 200 && scrubRect.height >= 14
        elapsedLabel.isHidden = !showsTimes
        remainingLabel.isHidden = !showsTimes
        if showsTimes {
            let labelWidth: CGFloat = 40
            let labelHeight = elapsedLabel.fittingSize.height
            let labelY = scrubRect.midY - labelHeight / 2
            elapsedLabel.frame = NSRect(x: scrubRect.minX + 2, y: labelY, width: labelWidth, height: labelHeight)
            remainingLabel.frame = NSRect(x: scrubRect.maxX - 2 - labelWidth, y: labelY, width: labelWidth,
                                          height: labelHeight)
            scrubRect = NSRect(x: elapsedLabel.frame.maxX, y: scrubRect.minY,
                               width: remainingLabel.frame.minX - elapsedLabel.frame.maxX, height: scrubRect.height)
        }
        scrubBar.frame = scrubRect
        let liveHeight = liveLabel.fittingSize.height
        liveLabel.frame = NSRect(x: layout.scrubBarRect.minX, y: layout.scrubBarRect.midY - liveHeight / 2,
                                 width: layout.scrubBarRect.width, height: liveHeight)

        let buttons = [previousTrackButton, skipBackButton, playPauseButton, skipForwardButton, nextTrackButton,
                       muteButton].filter { !$0.isHidden }
        let count = CGFloat(buttons.count)
        let usable = max(1, bar.width - 12)
        let barBtn = max(4, min(layout.barButtonSize, floor((usable - (count - 1) * 2) / count)))
        let spacing = count > 1 ? max(1, min(layout.barButtonSpacing, floor((usable - count * barBtn) / (count - 1)))) : 0
        let totalButtonsWidth = count * barBtn + (count - 1) * spacing
        var x = bar.minX + max(0, (bar.width - totalButtonsWidth) / 2)
        let y = layout.barButtonsY + (layout.barButtonSize - barBtn) / 2
        for button in buttons {
            button.frame = NSRect(x: x, y: y, width: barBtn, height: barBtn)
            x += barBtn + spacing
        }
        if trackingArea?.rect != bounds {
            updateTrackingAreas()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let layout = computeHUDLayout()
        guard !layout.topPillRect.isEmpty, !layout.bottomBarRect.isEmpty else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(
            ctx,
            rect: layout.topPillRect,
            seed: AereTheme.seed(for: "miniplayerHUD"),
            dark: dark,
            radius: 8,
            offset: 2,
            face: .card,
            lineWidth: AereTheme.hairline,
            wobble: 0.4
        )
        ScribbleCardPainter.drawCard(
            ctx,
            rect: layout.bottomBarRect,
            seed: AereTheme.seed(for: "miniplayerHUDBottom"),
            dark: dark,
            radius: 9,
            offset: 2,
            face: .card,
            lineWidth: AereTheme.hairline,
            wobble: 0.4
        )
    }

    @objc private func backToTabAction() { onBackToTab?() }
    @objc private func closeAction() { onClose?() }
    @objc private func minimizeAction() { onMinimize?() }
    @objc private func skipBackAction() { onSkipBack?() }
    @objc private func playPauseAction() { onPlayPause?() }
    @objc private func skipForwardAction() { onSkipForward?() }
    @objc private func muteAction() { onMute?() }
    @objc private func previousTrackAction() { onChangeTrack?(false) }
    @objc private func nextTrackAction() { onChangeTrack?(true) }
}


/// (2026-12-11, #1601) Four small hand-drawn brackets in the card's corners, shown with the HUD: the corners can be
/// dragged to resize. The hovered / dragged one is drawn in the accent. Takes no events (the HUD does).
@MainActor
final class MiniplayerResizeGripsView: FlippedView {
    var highlighted: MiniplayerCorner? {
        didSet { if highlighted != oldValue { needsDisplay = true } }
    }
    static let armLength: CGFloat = 9
    static let inset: CGFloat = 5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let arm = Self.armLength, i = Self.inset
        guard bounds.width > arm * 4, bounds.height > arm * 4 else { return }
        for corner in MiniplayerCorner.allCases {
            let x = (corner == .topLeft || corner == .bottomLeft) ? i : bounds.width - i
            let y = (corner == .topLeft || corner == .topRight) ? i : bounds.height - i
            let dx: CGFloat = (corner == .topLeft || corner == .bottomLeft) ? arm : -arm
            let dy: CGFloat = (corner == .topLeft || corner == .topRight) ? arm : -arm
            let path = NSBezierPath()
            // A slight hand-drawn bow: the arms meet with a small round, never a sharp machine corner.
            path.move(to: NSPoint(x: x + dx, y: y + dy * 0.04))
            path.curve(to: NSPoint(x: x, y: y + dy * 0.05), controlPoint1: NSPoint(x: x + dx * 0.5, y: y - dy * 0.06),
                       controlPoint2: NSPoint(x: x + dx * 0.1, y: y))
            path.line(to: NSPoint(x: x + dx * 0.03, y: y + dy))
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = 3.6
            NSColor.black.withAlphaComponent(0.55).setStroke()
            path.stroke()
            path.lineWidth = 1.8
            (corner == highlighted ? AereTheme.Swatch.accent.resolved(dark: true) : NSColor.white).setStroke()
            path.stroke()
        }
    }
}
