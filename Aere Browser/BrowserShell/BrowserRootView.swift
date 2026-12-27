//
//  BrowserRootView.swift
//  Aere Browser
//
//  The window's content view: warm dot-grid paper, the sidebar column, the header row (traffic lights,
//  toggle, navigation), the page card and the Space bezel on top. Manual top-down layout. Collapsing the sidebar
//  (⌘S) is Arc's: the page card fills the window inside a thin even outer edge (no header strip), the traffic
//  lights, toggle and navigation go with the sidebar, and the sidebar floats back in at the window's edge, the
//  same way Zen hides its sidebar. The outer edge drags the window. The sidebar's width is resizable
//  (SidebarResize.swift).
//  (M13a) The layout mirrors when the sidebar is on the right; collapsed, the sidebar and header
//  hide and the page card takes the room; pointing at the sidebar's edge slides the sidebar in as a floating
//  card over the page (FloatingSidebar.swift).
//

import AppKit
import QuartzCore

final class BrowserRootView: NSView {
    let sidebar = SidebarView()
    let header = ChromeHeaderView()
    let container = WebViewHostContainerView()
    let bezel = SpaceBezelView(frame: .zero)
    let zoomIndicator = ZoomIndicatorView()
    /// (M12b) "Saved …" / why a page couldn't be printed or saved, at the bottom of the page card.
    let pageNotice = PageNoticeView()
    /// Message boxes and questions of the chats on the page card (`BrowserWindowController.chatControlsOnCard`): the notice
    /// stands above them.
    var chatControls: (() -> [NSRect])?
    /// Where a toast with an Undo may stand: the page card, or as much of it as is above the message boxes at its bottom.
    var toastAnchor: NSRect {
        var card = container.convert(container.cardRect, to: self)
        let toast: CGFloat = 46 + AereTheme.compactShadowOffset
        for controls in (chatControls?() ?? []).sorted(by: { $0.minY > $1.minY }) {
            let strip = NSRect(x: card.minX + 20, y: card.maxY - 16 - toast, width: max(0, card.width - 40), height: toast)
            // (The toast ends 16 above its anchor's bottom, and 10 above the box, like the notice.)
            let height = controls.minY + 6 - card.minY
            if controls.intersects(strip), height >= toast + 32 { card.size.height = height }
        }
        return card
    }
    /// (2026-12-10) "Add as Space" over a shared-Space file shown in the selected tab.
    let sharedSpaceOffer = SharedSpaceOfferView()
    /// (2026-12-11) The card that springs out of the Downloads button when downloads start and land (DownloadNotice.swift).
    let downloadTag = DownloadTagView()
    /// The slip flying from the page into the Downloads button, while it flies.
    var downloadFlight: DownloadFlightView?
    /// Flights started (tests).
    var flightsStarted = 0
    /// (Cue, 2026-12-18) The voice helper at the page card's bottom-left corner (hidden while Cue is off).
    let cue = CueView()
    /// The find bar while it is open (⌘F).
    private(set) var findBar: FindBarView?
    /// (M16c) The Ask on Page answer card, under the find bar while it is open.
    private(set) var askCard: AskCardView?
    private var askCardMotion: InkSettle?

    private(set) var isSidebarCollapsed = false
    /// (ui-fixes) The sidebar's width in this window as set (the shared setting or a drag in progress); the layout
    /// uses `effectiveSidebarWidth`, which a small window may limit.
    var sidebarWidth: CGFloat = SidebarWidth.default {
        didSet {
            guard sidebarWidth != oldValue else { return }
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }
    /// The width the layout uses, in whole points (#1760): a dragged width such as 280.34 pt made the page card
    /// (and its web view) a fraction of a point wide, and WebKit then never shows its back / forward swipe snapshots
    /// (it uses one only when its size equals the view's, taken on whole points), so the swipe slid in a blank page.
    var effectiveSidebarWidth: CGFloat { swipeAligned(SidebarWidth.clamp(sidebarWidth, windowWidth: bounds.width)) }
    /// The drag handle on the sidebar's inner edge.
    private(set) lazy var resizeHandle = SidebarResizeHandle(root: self)
    /// The sidebar floats over the page (it is collapsed): hidden until the pointer reaches the edge.
    var floatsSidebar: Bool { isSidebarCollapsed }
    /// (M13a) The sidebar (and with it the header, Space-switching swipes and the floating sidebar's edge) is on the right.
    var isSidebarOnRight = false {
        didSet {
            guard isSidebarOnRight != oldValue else { return }
            setAccessibilityValue(layoutDescription)
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }
    /// (Tabs on top) The sidebar lies across the top in two lines (`TopTabsParts`), the agent pane is at the right.
    var tabsOnTop = false {
        didSet {
            guard tabsOnTop != oldValue else { return }
            finishTransition()
            columnMotion.stop()
            fullScreenBars.stop()
            sidebar.isAcross = tabsOnTop
            fullScreenBars.updateTrackingArea()
            agentsColumn.isHidden = true
            columnShown = tabsOnTop && sidebar.top.showsColumn ? 1 : 0
            applyFloatingState()
        }
    }
    var tabsPlace: TabsPlace { tabsOnTop ? .top : isSidebarOnRight ? .right : .left }
    /// The sidebar when it is at the window's right edge (it keeps its side while the tabs are on top).
    var isMirrored: Bool { isSidebarOnRight && !tabsOnTop }
    /// (Tabs on top) The projects and chats beside the page, while the Agents tab is open.
    private(set) lazy var agentsColumn: AgentsColumnView = {
        let column = sidebar.top.agentsColumn
        addSubview(column, positioned: .below, relativeTo: container)
        return column
    }()
    /// How far the column is in (0: no room taken).
    private(set) var columnShown: CGFloat = 0
    private let columnMotion = FrameClock()
    /// Whether the collapsed sidebar is slid in over the page.
    private(set) var isSidebarRevealed = false
    /// The checker shadow under the floating sidebar.
    let floatingShadow = FloatingSidebarShadowView()
    /// (2026-12-18) The floating sidebar's ink outline, above it (and a Space slide's preview), below the header.
    let floatingOutline = FloatingSidebarOutlineView()
    /// The floating sidebar's reveal / hide logic (pointer at the edge, delays, held reveals).
    private(set) lazy var floating = FloatingSidebarController(root: self)
    /// The real app's pointer tracking for the floating sidebar (FloatingSidebar.swift).
    var floatingTrackingArea: NSTrackingArea?
    /// (Tabs on top) The menu bar in full screen, and the room it gets.
    private(set) lazy var fullScreenBars = FullScreenBars(root: self)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        updateFloatingTrackingArea()
        if tabsOnTop { fullScreenBars.updateTrackingArea() }
    }

    override func mouseMoved(with event: NSEvent) {
        floating.pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        guard (event.trackingArea?.userInfo?["aere"] as? String) == "floating" else { return }
        floating.pointerLeftWindow()
    }

    /// (ui-fixes) The outer edge around the page card drags the window while the sidebar floats (WindowEdgeDrag.swift).
    var edgeDrag = WindowEdgeDrag()

    /// A press on the edge works at once, even while Aere is in the background (like a title bar).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// While the sidebar floats the page container's shadow strip (right and bottom, under the bezel) belongs to the
    /// window's drag area, so the edge is as wide as the gap all round.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if floatsSidebar, hit === container {
            let local = convert(point, from: superview)
            if !container.convert(container.cardRect, to: self).contains(local) { return self }
        }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        if floatsSidebar { edgeMouseDown(event) } else { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        if edgeDrag.start != nil { edgeMouseDragged(event) } else { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if edgeDrag.start != nil { edgeMouseUp() } else { super.mouseUp(with: event) }
    }
    /// The card currently laid over the window (Space editor, profiles, archive drawer), if any.
    private(set) var overlay: OverlayView?

    static let bezelThickness: CGFloat = 8

    /// The current Space's custom colour blend (nil = paper and the theme's bezel). The root view paints it behind
    /// everything; the sidebar paints the same blend (phase-matched) and, with the header and bezel, takes the
    /// colour's light/dark mode. The page card and overlays keep the window's appearance.
    var spaceColor: SpaceColor? {
        didSet {
            guard spaceColor != oldValue else { return }
            let appearance = spaceColor?.appearanceName.flatMap(NSAppearance.init(named:))
            for view in [sidebar, sidebar.top.agentsColumn, floatingOutline, header, bezel] as [NSView] { view.appearance = appearance }
            sidebar.spaceColor = spaceColor
            bezel.spaceColor = spaceColor
            needsDisplay = true
            if tabsOnTop { fullScreenBars.colorChanged() }
        }
    }

    // MARK: Space look (M15a)

    /// (M15a) Fades the old Space look out when the Space or its colour changes (SpaceColorTransition.swift).
    let colorTransition = SpaceColorTransition()
    /// The Space whose look is painted (a change of Space fades).
    private(set) var lookSpaceID: UUID?

    /// Paints `spaceID`'s look. `fades` asks for a crossfade from the current look (an applied colour); a Space
    /// switch always fades. Nothing happens when the look is unchanged.
    func showSpaceLook(spaceID: UUID, theme: SpaceTheme, color: SpaceColor?, fades: Bool) {
        let switched = lookSpaceID != nil && lookSpaceID != spaceID
        lookSpaceID = spaceID
        let old = SpaceLook(theme: bezel.theme, color: spaceColor)
        guard old != SpaceLook(theme: theme, color: color) else { return }
        bezel.theme = theme
        spaceColor = color
        // (#470) A slide between Spaces already blended the colour: nothing fades back.
        let suppressed = suppressNextSpaceLookFade
        suppressNextSpaceLookFade = false
        if (switched || fades) && !suppressed { colorTransition.start(from: old, in: window) }
    }

    /// (#470) Set by `SpaceSlideController` right before the switch its slide ends with.
    var suppressNextSpaceLookFade = false
    /// (#470) A layout pass of the window ended (the slide keeps its preview and overlays on the sidebar's frame).
    var onLayoutPass: (() -> Void)?
    /// (#470) An overlay is about to open: a slide lands first.
    var onWillPresentOverlay: (() -> Void)?
    /// (#480) The sidebar is about to collapse, expand or slide in / out: a Space slide lands first.
    var onWillChangeSidebar: (() -> Void)?

    private func colorFadeChanged() {
        let fade = colorTransition.from.map { (look: $0, alpha: colorTransition.alpha) }
        sidebar.colorFade = fade
        bezel.colorFade = fade
        if tabsOnTop { fullScreenBars.colorChanged() }
        // (#1021) The window's background is paper for every look without a colour (a preset theme only changes the
        // bezel): a fade between two such looks paints the same paper on every frame, so it isn't repainted.
        let paintsColor = spaceColor != nil || (fade?.look.color != nil && fade!.alpha > 0)
        if paintsColor || paintedFadeColor { needsDisplay = true }
        paintedFadeColor = paintsColor
    }

    /// (#1021) The last fade frame painted a colour (the next one must repaint even if it is paper again).
    private var paintedFadeColor = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            // (#480) Blends in flight land: no ghost card, cover or animation is left on a window that went away.
            for run in Array(overlayRuns.values) { run.finish() }
            for view in [overlay].compactMap({ $0 }) + outgoingOverlays { (view.card as? OverlayChoreography)?.landMotion() }
            finishFloatingSlide()
            columnMotion.finish()
            travelClock.finish()
            container.finishTabBlend()
            colorTransition.finish()
            landAgentPaneMotion()
            onLayoutPass = nil
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        colorTransition.onFrame = { [weak self] in self?.colorFadeChanged() }
        identifier = NSUserInterfaceItemIdentifier("aere.rootContent")
        setAccessibilityIdentifier("aere.rootContent")
        bezel.identifier = NSUserInterfaceItemIdentifier("aere.spaceBezel")
        bezel.setAccessibilityIdentifier("aere.spaceBezel")
        bezel.thickness = Self.bezelThickness
        bezel.theme = .paper
        floatingShadow.isHidden = true
        floatingOutline.isHidden = true
        sidebar.settlesChanges = true
        sidebar.top.onColumnChange = { [weak self] in self?.agentsColumnChanged() }
        [sidebar, floatingOutline, container, floatingShadow, header, zoomIndicator, pageNotice, sharedSpaceOffer, cue, resizeHandle, bezel, downloadTag].forEach(addSubview)
        agentPaneDivider.isHidden = true
        setAccessibilityValue(layoutDescription)
    }

    /// (M13a) "left" / "right", plus " collapsed" / " collapsed revealed" (tests and VoiceOver read the layout here).
    var layoutDescription: String {
        let side = tabsOnTop ? "top" : isSidebarOnRight ? "right" : "left"
        guard floatsSidebar else { return side }
        return side + " collapsed" + (isSidebarRevealed ? " revealed" : "")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    /// While the sidebar floats the outer edge around the page card is the window's drag area (mouseDown in
    /// WindowEdgeDrag.swift); docked, the whole background moves the window as before.
    override var mouseDownCanMoveWindow: Bool { !floatsSidebar }

    func presentOverlay(_ card: OverlayCardView, placement: OverlayView.Placement, identifier: String = "aere.overlay",
                        onDismiss: @escaping () -> Void) {
        onWillPresentOverlay?()
        dismissOverlay()
        let view = OverlayView(card: card, placement: placement, identifier: identifier)
        view.onDismiss = onDismiss
        card.onCancel = onDismiss
        view.frame = bounds
        addSubview(view)
        // An Undo still on offer stays in view and can be pressed: its few seconds go on under a card.
        subviews.filter { $0 is UndoToastView }.forEach { addSubview($0, positioned: .above, relativeTo: nil) }
        overlay = view
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        blendIn(view)
    }

    // MARK: Overlay blends (#480-#483)

    /// Overlay cards still fading out (they are no longer `overlay`, and are hidden from accessibility).
    private(set) var outgoingOverlays: [OverlayView] = []
    private var overlayRuns: [ObjectIdentifier: AereMotion.Run] = [:]
    /// Overlay blends started / finished (tests).
    private(set) var overlayBlendsStarted = 0
    private(set) var overlayBlendsFinished = 0

    /// The whole overlay (scrim and card) fades in and the card grows a little (Reduce Motion: fade only).
    private func blendIn(_ view: OverlayView) {
        let card = view.card
        // (2026-12-14) The Library drawer plays its own entrance (page lift + ink in).
        if let choreography = card as? OverlayChoreography {
            overlayBlendsStarted += 1
            choreography.playEntrance()
            overlayBlendsFinished += 1
            return
        }
        guard let plan = AereMotion.plan(card.blendsAsPeek ? .peekIn : .overlayIn, window: window) else { return }
        view.wantsLayer = true
        card.wantsLayer = true
        guard let viewLayer = view.layer, let cardLayer = card.layer else { return }
        var steps = [AereMotion.Step(layer: viewLayer, keyPath: "opacity", from: Float(0), to: Float(1))]
        if !plan.reduced {
            steps.append(.init(layer: cardLayer, keyPath: "transform",
                               from: AereMotion.scaleAboutCenter(card.entryScale, size: card.bounds.size),
                               to: AereMotion.identityTransform))
        }
        overlayBlendsStarted += 1
        let key = ObjectIdentifier(view)
        overlayRuns[key] = AereMotion.start(card.blendsAsPeek ? .peekIn : .overlayIn, plan: plan, steps: steps) { [weak self] in
            self?.overlayRuns[key] = nil
            self?.overlayBlendsFinished += 1
        }
    }

    func showFindBar(_ bar: FindBarView) {
        guard findBar !== bar else { return }
        finishFindBarBlend()
        findBar?.removeFromSuperview()
        findBar = bar
        // (M13a QA, #208) With a floating sidebar, under it (see applyFloatingState).
        addSubview(bar, positioned: .below, relativeTo: floatsSidebar ? floatingShadow : bezel)
        needsLayout = true
        layoutSubtreeIfNeeded()
        blendFindBar(bar, kind: .findBarIn)
    }

    /// (M16c) Shows the Ask on Page answer card under the find bar (no blend: it appears with the first question).
    func showAskCard(_ card: AskCardView) {
        guard askCard !== card else { return }
        askCard?.removeFromSuperview()
        askCard = card
        addSubview(card, positioned: .below, relativeTo: floatsSidebar ? floatingShadow : bezel)
        needsLayout = true
        layoutSubtreeIfNeeded()
        askCardMotion?.finish()
        guard let run = InkSettle(in: self) else { return }
        run.arrive(card, from: CGVector(dx: 0, dy: -InkSettle.T.rise))
        askCardMotion = run
        run.start()
    }

    func hideAskCard() {
        guard let card = askCard else { return }
        askCard = nil
        askCardMotion?.finish()
        if let run = InkSettle(in: self), let ghost = InkPicture(of: card)?.ghost(card.bounds, frame: card.frame) {
            addSubview(ghost, positioned: .below, relativeTo: card)
            run.leave(ghost, by: CGVector(dx: 0, dy: -InkSettle.T.rise))
            askCardMotion = run
            run.start()
        }
        card.removeFromSuperview()
    }

    func hideFindBar() {
        guard let bar = findBar else { return }
        findBar = nil
        let fromOpacity = bar.layer?.presentation()?.opacity ?? 1
        finishFindBarBlend()
        guard AereMotion.plan(.findBarOut, window: window) != nil else {
            bar.removeFromSuperview()
            return
        }
        // The bar fades out where it is; the next ⌘F lands it first.
        outgoingFindBar = bar
        bar.setAccessibilityHidden(true)
        blendFindBar(bar, kind: .findBarOut, fromOpacity: fromOpacity)
    }

    // MARK: Find bar blends (#488)

    private var findBarRun: AereMotion.Run?
    private var outgoingFindBar: FindBarView?
    private(set) var findBarBlendsStarted = 0
    var isFindBarFadingOut: Bool { outgoingFindBar != nil }

    private func blendFindBar(_ bar: FindBarView, kind: AereMotion.Kind, fromOpacity: Float = 0) {
        guard let plan = AereMotion.plan(kind, window: window) else { return }
        bar.wantsLayer = true
        guard let layer = bar.layer else { return }
        let appearing = kind == .findBarIn
        var steps = [AereMotion.Step(layer: layer, keyPath: "opacity", from: appearing ? Float(0) : fromOpacity,
                                     to: appearing ? Float(1) : Float(0))]
        if !plan.reduced {
            let small = AereMotion.scaleAboutCenter(0.97, size: bar.bounds.size)
            steps.append(.init(layer: layer, keyPath: "transform", from: appearing ? small : AereMotion.identityTransform,
                               to: appearing ? AereMotion.identityTransform : small))
        }
        findBarBlendsStarted += 1
        findBarRun = AereMotion.start(kind, plan: plan, steps: steps) { [weak self, weak bar] in
            guard let self else { return }
            self.findBarRun = nil
            if !appearing, let bar, self.outgoingFindBar === bar {
                bar.removeFromSuperview()
                bar.setAccessibilityHidden(false)
                bar.layer?.opacity = 1
                bar.layer?.transform = CATransform3DIdentity
                self.outgoingFindBar = nil
            }
        }
    }

    /// Lands a find bar blend in flight (a bar fading out is gone, one fading in is fully shown).
    func finishFindBarBlend() { findBarRun?.finish() }

    func dismissOverlay() {
        guard let overlay else { return }
        self.overlay = nil
        ItemDeleteConfirm.withdraw(askedIn: overlay)  // "Delete …?" asked in the card goes with it
        let card = overlay.card
        let plan = AereMotion.plan(card.blendsAsPeek ? .peekOut : .overlayOut, window: window)
        // Where the fade starts: the picture on screen now (the card may still be coming in).
        let fromOpacity = overlay.layer?.presentation()?.opacity ?? 1
        let fromTransform = card.layer?.presentation()?.transform
        let key = ObjectIdentifier(overlay)
        overlayRuns[key]?.finish()
        // (2026-12-14, owner: "exiting the library drawer has no exit animation") The drawer plays its own exit and
        // leaves the window when it ends; meanwhile it is outgoing (no clicks, hidden from queries) like a fading card.
        if let choreography = card as? OverlayChoreography {
            overlay.markOutgoing()
            if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: overlay) {
                window?.makeFirstResponder(nil)
            }
            outgoingOverlays.append(overlay)
            overlayBlendsStarted += 1
            card.overlayDidDismiss()
            floating.overlayDidDismiss()
            choreography.playExit { [weak self, weak overlay] in
                guard let self else { return }
                if let overlay {
                    overlay.removeFromSuperview()
                    self.outgoingOverlays.removeAll { $0 === overlay }
                }
                self.overlayBlendsFinished += 1
            }
            return
        }
        guard let plan else {
            overlay.removeFromSuperview()
            card.overlayDidDismiss()
            floating.overlayDidDismiss()
            return
        }
        overlay.wantsLayer = true
        card.wantsLayer = true
        overlay.markOutgoing()
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: overlay) {
            window?.makeFirstResponder(nil)
        }
        outgoingOverlays.append(overlay)
        var steps: [AereMotion.Step] = []
        if let viewLayer = overlay.layer {
            steps.append(.init(layer: viewLayer, keyPath: "opacity", from: fromOpacity, to: Float(0)))
        }
        if !plan.reduced, let cardLayer = card.layer {
            steps.append(.init(layer: cardLayer, keyPath: "transform",
                               from: fromTransform.map { NSValue(caTransform3D: $0) } ?? AereMotion.identityTransform,
                               to: AereMotion.scaleAboutCenter(card.entryScale + (1 - card.entryScale) / 2, size: card.bounds.size)))
        }
        overlayBlendsStarted += 1
        overlayRuns[key] = AereMotion.start(card.blendsAsPeek ? .peekOut : .overlayOut, plan: plan, steps: steps) { [weak self, weak overlay] in
            guard let self else { return }
            if let overlay {
                overlay.removeFromSuperview()
                self.outgoingOverlays.removeAll { $0 === overlay }
            }
            self.overlayRuns[key] = nil
            self.overlayBlendsFinished += 1
        }
        card.overlayDidDismiss()
        floating.overlayDidDismiss()
    }

    // MARK: Collapse transition (smooth sidebar collapse, #460-#469)

    /// Tests: the duration of every animated sidebar transition and slide. Under the XCTest host animations are
    /// instant unless this is set (> 0), which makes the real animated path run.
    static var sidebarAnimationOverride: TimeInterval?
    /// Tests: the transition clock only moves when `advanceTransition(toFraction:)` is called.
    static var holdsTransitionClock = false
    static let sidebarAnimationSeconds: TimeInterval = AereMotion.Timing.sidebarCollapse

    /// One collapse or expand in flight. `container` goes from `c0` to `c1` (0 = docked card, 1 = full-window card),
    /// the sidebar from `h0` to `h1` hidden (0 = in place, 1 = just past the window's edge).
    private struct Transition {
        let c0, c1, h0, h1: CGFloat
        let duration: TimeInterval
        let generation: Int
        let boundsSize: NSSize
        var fraction: CGFloat = 0
        var startTime: CFTimeInterval?
        var eased: CGFloat { CGFloat(AereMotion.Curve.fastStart.value(at: Double(fraction))) }
        var container: CGFloat { c0 + (c1 - c0) * eased }
        var hidden: CGFloat { h0 + (h1 - h0) * eased }
    }
    private var transition: Transition?
    private var transitionGeneration = 0
    private var transitionLink: CADisplayLink?
    /// Transitions started / finished and whether the last one drew a snapshot cover (tests).
    private(set) var transitionsStarted = 0
    private(set) var transitionsFinished = 0
    var isTransitioning: Bool { transition != nil }

    /// Whether the transition's display link is still attached (tests: none after a change ends).
    var hasTransitionClock: Bool { transitionLink != nil }

    /// The duration an animated change would take now; nil = change at once (Reduce Motion, window not on screen,
    /// the test host without an override).
    private func animationDuration() -> TimeInterval? {
        if AereTheme.reduceMotion { return nil }
        guard let window, window.isVisible, !window.isMiniaturized else { return nil }
        if let override = Self.sidebarAnimationOverride { return override > 0 ? override : nil }
        if AereLaunchOptions.current.isXCTestHost { return nil }
        return window.occlusionState.contains(.visible) ? Self.sidebarAnimationSeconds : nil
    }

    func setSidebarCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isSidebarCollapsed else { return }
        onWillChangeSidebar?()
        // (#484) A tab-switch blend lands first (the collapse takes a picture of the page on screen).
        container.finishTabBlend()
        // An unfinished change lands first (its final state is already the flag's), then this one starts.
        landCollapseTransition()
        // (#883) Expanding mid-slide starts the sidebar from where the slide had it, not from the edge.
        let wasShown = floatsSidebar ? floatingShownFraction : 1
        isSidebarCollapsed = collapsed
        guard animated, let duration = animationDuration(), bounds.width > 0 else {
            applyFloatingState()
            return
        }
        transitionGeneration += 1
        transitionsStarted += 1
        transition = Transition(c0: collapsed ? 0 : 1, c1: collapsed ? 1 : 0,
                                h0: collapsed ? 0 : 1 - wasShown, h1: collapsed ? 1 : 0,
                                duration: duration, generation: transitionGeneration, boundsSize: bounds.size)
        // Everything is laid out at the old arrangement (fraction 0), the page follows the card from the first frame:
        // no picture is taken and nothing waits for one.
        container.beginTransition()
        applyFloatingState()
        startTransitionClock()
    }

    private func startTransitionClock() {
        guard var current = transition else { return }
        current.startTime = CACurrentMediaTime()
        transition = current
        if Self.holdsTransitionClock { return }
        let link = displayLink(target: self, selector: #selector(transitionTick(_:)))
        link.add(to: .main, forMode: .common)
        transitionLink = link
        // The display link may never tick (an occluded window); the change still ends on time.
        let generation = current.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + current.duration + AereMotion.Timing.safetyMargin) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transition?.generation == generation else { return }
                self.landCollapseTransition()
            }
        }
    }

    @objc private func transitionTick(_ link: CADisplayLink) {
        guard let current = transition, let start = current.startTime else { return }
        let fraction = CGFloat((CACurrentMediaTime() - start) / current.duration)
        if fraction >= 1 { landCollapseTransition(); return }
        applyTransitionFraction(fraction)
    }

    /// Tests: moves the held transition clock (0...1); 1 ends it.
    func advanceTransition(toFraction fraction: CGFloat) {
        guard transition != nil, transition?.startTime != nil else { return }
        if fraction >= 1 { landCollapseTransition() } else { applyTransitionFraction(max(0, fraction)) }
    }

    /// Whether the transition is moving (tests wait for it before advancing).
    var transitionIsRunning: Bool { transition?.startTime != nil }

    private func applyTransitionFraction(_ fraction: CGFloat) {
        transition?.fraction = fraction
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Lands every sidebar change in flight: the collapse / expand transition and a floating slide. What callers outside
    /// this view use (a Space swipe's start, the window closing, tests). (#886) A swipe's start realigns its prepared preview
    /// to `sidebar.frame`; a floating reveal still moving would leave the preview where the sidebar was at the claim.
    func finishTransition() {
        landCollapseTransition()
        finishFloatingSlide()
        travelClock.finish()
    }

    /// Ends a collapse / expand transition in flight at its final state: settled layout, panes fill the card. A floating
    /// slide is left moving (a reveal / hide or ⌘S starts from where it has the sidebar, #883, #884).
    private func landCollapseTransition() {
        guard transition != nil else { return }
        transition = nil
        transitionGeneration += 1
        transitionLink?.invalidate()
        transitionLink = nil
        // The card reaches its final frame, then the panes get exactly its content size.
        applyFloatingState()
        container.endTransition()
        transitionsFinished += 1
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // A resize mid-transition lands it: its end state was worked out for the old window size.
        if let transition, transition.boundsSize != newSize { landCollapseTransition() }
    }

    /// (Round 3) The page card's rect in this view's coordinates as the layout will settle (a collapse in flight counts as
    /// done), without the checker shadow. Everything of the window outside it is the outer edge.
    var settledCardRect: NSRect {
        let frame = floatsSidebar ? floatingContainerFrame : dockedContainerFrame
        let off = AereTheme.shadowOffset
        return NSRect(x: frame.minX, y: frame.minY, width: max(0, frame.width - off), height: max(0, frame.height - off))
    }

    /// (Round 3) A Space swipe is tracking or settling: the floating sidebar neither hides nor is revealed meanwhile.
    var isSpaceSwipeActive: () -> Bool = { false }

    private var dockedContainerFrame: NSRect {
        let b = Self.bezelThickness, e = Self.outerEdge, off = AereTheme.shadowOffset
        if tabsOnTop {
            let top = b + TopTabs.bandHeight
            return reservingAgentPane(besideColumn(NSRect(x: e, y: top, width: bounds.width - 2 * e + off, height: bounds.height - top - e + off)))
        }
        let sw = effectiveSidebarWidth
        return reservingAgentPane(mirrored(NSRect(x: b + sw, y: e, width: bounds.width - b - sw - e + off,
                                                  height: bounds.height - 2 * e + off)))
    }

    // MARK: Floating sidebar

    /// Moves everything to the state `floatsSidebar` asks for: the floating
    /// sidebar card above the page and hidden until revealed, or the docked column.
    private func applyFloatingState() {
        // A floating slide in flight ends here: the arrangement changes (the collapse transition took its place over).
        stopFloatingSlideClock()
        slidesInFlight = 0
        floatingShownFraction = 0
        // (#461) A change in flight keeps the floating arrangement (sidebar above the page) until it ends.
        let floating = floatsSidebar || transition != nil
        isSidebarRevealed = false
        self.floating.reset()
        sidebar.isFloating = floating
        if tabsOnTop { sidebar.top.dressRows() }
        if floating {
            // The floating sidebar, its shadow and the header go above the page card. (M13a QA, #208) Above the
            // page tools laid over the card too (find bar, zoom indicator, page notice): the find bar sits at the
            // card's top right, right under a right-hand floating header, and would take the traffic lights' clicks.
            addSubview(floatingShadow, positioned: .below, relativeTo: bezel)
            addSubview(sidebar, positioned: .above, relativeTo: floatingShadow)
            addSubview(floatingOutline, positioned: .above, relativeTo: sidebar)
            addSubview(header, positioned: .above, relativeTo: floatingOutline)
            if let findBar { addSubview(findBar, positioned: .below, relativeTo: floatingShadow) }
        } else {
            // (On top the open tab runs over the page card's edge.)
            addSubview(sidebar, positioned: tabsOnTop ? .above : .below, relativeTo: container)
            if tabsOnTop { addSubview(header, positioned: .above, relativeTo: sidebar) }
            addSubview(floatingOutline, positioned: .above, relativeTo: sidebar)
            if let findBar { addSubview(findBar, positioned: .below, relativeTo: bezel) }
        }
        addSubview(resizeHandle, positioned: .below, relativeTo: bezel)
        applyChromeVisibility()
        updateFloatingTrackingArea()
        needsLayout = true
        layoutSubtreeIfNeeded()
        setAccessibilityValue(layoutDescription)
    }

    // MARK: Floating slide (#880-#889)

    /// One floating-sidebar slide in flight: `shown` goes from `from` to `to` (0 = waiting just past the window's edge,
    /// 1 = in place) on `curve`. It moves the views' real frames from a display link, like the collapse transition:
    /// no layer transform, so what AppKit lays out is what is on screen at every tick (#880, #881).
    private struct FloatingSlide {
        let from, to: CGFloat
        let duration: TimeInterval
        let curve: AereMotion.Curve
        let generation: Int
        var fraction: CGFloat = 0
        var startTime: CFTimeInterval?
        var shown: CGFloat { from + (to - from) * CGFloat(curve.value(at: Double(fraction))) }
    }
    private var floatingSlide: FloatingSlide?
    private var floatingSlideLink: CADisplayLink?
    private var slideGeneration = 0
    /// How far the floating sidebar is in: 0 = just past the window's edge, 1 = in place. Between the two only while a
    /// slide moves; the layout places the sidebar, its header, shadow and resize handle from it.
    private(set) var floatingShownFraction: CGFloat = 0

    /// Tests: the floating slide's clock only moves when `advanceFloatingSlide(toFraction:)` is called.
    static var holdsFloatingSlideClock = false
    /// A slide is moving (or held by the test clock).
    var isFloatingSlideActive: Bool { floatingSlide != nil }
    /// Whether the slide's display link is attached (tests: none once it ends).
    var hasFloatingSlideClock: Bool { floatingSlideLink != nil }
    /// The duration of the slide in flight (tests).
    var floatingSlideDuration: TimeInterval? { floatingSlide?.duration }

    /// The curve a slide uses: in, a fast start and a soft landing that is on screen; out, a start that speeds up, so
    /// the sidebar is seen leaving through the whole slide. (#880) `fastStart` on the way out put almost half the sidebar
    /// past the edge in the first 60 Hz frame and finished its motion off screen: the hide read as a pop.
    static func floatingSlideCurve(revealing: Bool) -> AereMotion.Curve { revealing ? .fastStart : .exit }

    /// Stops the slide where it is (no state change): the next slide starts from `floatingShownFraction`.
    private func stopFloatingSlideClock() {
        floatingSlide = nil
        floatingSlideLink?.invalidate()
        floatingSlideLink = nil
        slideGeneration += 1
    }

    /// Lands a slide in flight at its end (the window went away, a collapse change starts, tests).
    func finishFloatingSlide() {
        guard floatingSlide != nil else { return }
        stopFloatingSlideClock()
        floatingShownFraction = isSidebarRevealed ? 1 : 0
        slidesInFlight = 0
        needsLayout = true
        layoutSubtreeIfNeeded()
        applyChromeVisibility()
    }

    /// Slides the floating sidebar in or out (collapsed only). The views' frames move from a display link over
    /// `AereMotion.Timing.floatingReveal` / `floatingHide` and stay visible until a hide has reached the edge; a change
    /// of mind mid-slide starts from where the sidebar is (no jump). At once under Reduce Motion, in a hidden window and
    /// under the test host without `sidebarAnimationOverride`.
    func setSidebarRevealed(_ revealed: Bool) {
        guard floatsSidebar, revealed != isSidebarRevealed else { return }
        onWillChangeSidebar?()
        // A collapse still moving lands first, so the slide starts from a settled layout.
        landCollapseTransition()
        let current = floatingShownFraction
        stopFloatingSlideClock()
        isSidebarRevealed = revealed
        let target: CGFloat = revealed ? 1 : 0
        let full = animationDuration().map {
            Self.sidebarAnimationOverride != nil ? $0 : (revealed ? AereMotion.Timing.floatingReveal : AereMotion.Timing.floatingHide)
        }
        let distance = abs(target - current)
        lastSlideAnimated = full != nil && distance > 0.001
        slideCount += 1
        setAccessibilityValue(layoutDescription)
        // Already there (a reversal before the slide moved): nothing to animate.
        guard let full, distance > 0.001 else {
            floatingShownFraction = target
            slidesInFlight = 0
            needsLayout = true
            layoutSubtreeIfNeeded()
            applyChromeVisibility()
            return
        }
        // A reversal covers only the distance left, at the same pace (never under a third of the full length).
        let duration = full * max(1.0 / 3, Double(distance))
        slideGeneration += 1
        floatingSlide = FloatingSlide(from: current, to: target, duration: duration,
                                      curve: Self.floatingSlideCurve(revealing: revealed), generation: slideGeneration)
        slidesInFlight = 1
        applyChromeVisibility()
        applyFloatingSlideFraction(0)
        startFloatingSlideClock()
    }

    private func startFloatingSlideClock() {
        guard var slide = floatingSlide else { return }
        slide.startTime = CACurrentMediaTime()
        floatingSlide = slide
        if Self.holdsFloatingSlideClock { return }
        let link = displayLink(target: self, selector: #selector(floatingSlideTick(_:)))
        link.add(to: .main, forMode: .common)
        floatingSlideLink = link
        // The display link may never tick (an occluded window); the slide still ends on time.
        let generation = slide.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + slide.duration + AereMotion.Timing.safetyMargin) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.floatingSlide?.generation == generation else { return }
                self.finishFloatingSlide()
            }
        }
    }

    @objc private func floatingSlideTick(_ link: CADisplayLink) {
        guard let slide = floatingSlide, let start = slide.startTime else { return }
        let fraction = CGFloat((CACurrentMediaTime() - start) / slide.duration)
        if fraction >= 1 { finishFloatingSlide(); return }
        applyFloatingSlideFraction(fraction)
    }

    /// Tests: moves the held slide clock (0...1); 1 ends it.
    func advanceFloatingSlide(toFraction fraction: CGFloat) {
        guard floatingSlide != nil else { return }
        if fraction >= 1 { finishFloatingSlide() } else { applyFloatingSlideFraction(max(0, fraction)) }
    }

    private func applyFloatingSlideFraction(_ fraction: CGFloat) {
        guard var slide = floatingSlide else { return }
        slide.fraction = fraction
        floatingSlide = slide
        floatingShownFraction = slide.shown
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Whether the last slide animated (false when it changed at once: Reduce Motion, hidden window, bare test host),
    /// and how many there were (tests).
    private(set) var lastSlideAnimated: Bool?
    private(set) var slideCount = 0
    /// Slides whose animation has not finished (tests).
    private(set) var slidesInFlight = 0

    /// Sidebar / header / shadow visibility for the current mode. A floating sidebar is shown while revealed and while a
    /// slide moves it (a hide keeps it visible until it has reached the edge).
    private func applyChromeVisibility() {
        let moving = transition != nil
        let sidebarShown = moving ? true : (floatsSidebar ? (isSidebarRevealed || floatingSlide != nil) : true)
        sidebar.isHidden = !sidebarShown
        sidebar.setAccessibilityElement(sidebarShown)
        header.isHidden = !sidebarShown
        floatingShadow.isHidden = moving || !(floatsSidebar && sidebarShown)
        // The outline goes with the floating card, through a collapse / expand too (the sidebar is a card meanwhile).
        floatingOutline.isHidden = !(sidebar.isFloating && sidebarShown)
        // The handle stays through a drag that folded the sidebar away (it is still receiving the drag).
        resizeHandle.isHidden = tabsOnTop || (!sidebarShown || moving) && !resizeHandle.isDragging
    }

    /// The floating sidebar's frame when shown (collapsed), in this view's coordinates.
    var floatingSidebarFrame: NSRect {
        let e = Self.outerEdge
        if tabsOnTop { return NSRect(x: e, y: e, width: bounds.width - 2 * e, height: TopTabs.bandHeight + TopTabs.floatingFoot) }
        return mirrored(NSRect(x: e, y: e, width: effectiveSidebarWidth, height: bounds.height - 2 * e))
    }

    /// The even gap between the window's edge and the page card, docked or floating: Zen's
    /// `zen.theme.content-element-separation` (8, prefs/zen/theme.yaml), which it puts around its content box in
    /// both layouts. It is the bezel's width. While the sidebar floats it is the window's drag area.
    static let outerEdge: CGFloat = 8

    /// The page container's frame: the card is inset `outerEdge` on all four sides (the
    /// container is `shadowOffset` bigger at the right and bottom, for the card's checker shadow).
    var floatingContainerFrame: NSRect {
        let e = Self.outerEdge, off = AereTheme.shadowOffset
        return reservingAgentPane(besideColumn(NSRect(x: e, y: e, width: bounds.width - 2 * e + off, height: bounds.height - 2 * e + off)))
    }

    /// Where the pointer must be to slide the sidebar in: a strip along the sidebar's edge of the window.
    var floatingEdgeZone: NSRect {
        let width = FloatingSidebarController.edgeWidth
        if tabsOnTop { return NSRect(x: 0, y: 0, width: bounds.width, height: width) }
        return isSidebarOnRight ? NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height)
            : NSRect(x: 0, y: 0, width: width, height: bounds.height)
    }

    /// A left-sidebar rect mirrored for a right sidebar.
    private func mirrored(_ rect: NSRect) -> NSRect {
        guard isMirrored else { return rect }
        return NSRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        bezel.frame = bounds
        overlay?.frame = bounds
        for ghost in outgoingOverlays { ghost.frame = bounds }
        let headerHeight: CGFloat = 30
        // (#430) Every later rect is worked out from these locals, never read back from `sidebar.frame` /
        // `container.frame`: inside the animated collapse (`allowsImplicitAnimation`) those still hold the previous
        // layout's frame, and a read-back left the resize handle at the collapsed position and the find bar,
        // zoom indicator and page notice laid out for the old card.
        let sidebarFrame: NSRect
        let containerFrame: NSRect

        if let transition {
            // (#461) Mid-change: the card and the sidebar sit between the docked and the collapsed arrangement.
            let docked = dockedContainerFrame, collapsed = floatingContainerFrame, c = transition.container
            containerFrame = NSRect(x: docked.minX + (collapsed.minX - docked.minX) * c,
                                    y: docked.minY + (collapsed.minY - docked.minY) * c,
                                    width: docked.width + (collapsed.width - docked.width) * c,
                                    height: docked.height + (collapsed.height - docked.height) * c)
            sidebarFrame = awayFrame(tabsOnTop ? floatingSidebarFrame : dockedSidebarFrame, hidden: transition.hidden)
            layoutHeader(over: sidebarFrame, height: headerHeight)
        } else if floatsSidebar {
            // The page card takes the whole window inside the thin outer edge; the sidebar floats over it when
            // revealed and waits just past the window's edge when not.
            containerFrame = floatingContainerFrame
            // (#880) Mid-slide it sits between the two, from `floatingShownFraction` (whole backing pixels: no blur).
            let floating = awayFrame(floatingSidebarFrame, hidden: 1 - floatingShownFraction)
            sidebarFrame = floating
            layoutHeader(over: floating, height: headerHeight)
            let off = AereTheme.shadowOffset
            floatingShadow.frame = floating.offsetBy(dx: off, dy: off)
        } else {
            sidebarFrame = dockedSidebarFrame
            layoutHeader(over: sidebarFrame, height: headerHeight)
            containerFrame = dockedContainerFrame
        }
        // `headerInset` no longer lays the sidebar out on every pass: a new size still does (as it always did).
        if sidebar.frame.size != sidebarFrame.size { sidebar.needsLayout = true }
        // (The tabs are moving to another side: the card is on its way from the size it had.)
        let shownContainer = cardTravel.map { travel in
            func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * travel.progress).rounded() }
            return NSRect(x: between(travel.from.minX, containerFrame.minX), y: between(travel.from.minY, containerFrame.minY),
                          width: between(travel.from.width, containerFrame.width), height: between(travel.from.height, containerFrame.height))
        } ?? containerFrame
        sidebar.frame = sidebarFrame
        floatingOutline.frame = sidebarFrame
        // (2026-12-18) The backdrop is painted as where the sidebar rests in this arrangement (docked, or through a
        // collapse / expand: the column; floating: the card), wherever a slide has it now.
        let resting = floatsSidebar && transition == nil || transition != nil && tabsOnTop ? floatingSidebarFrame : dockedSidebarFrame
        sidebar.backdropShift = CGSize(width: sidebarFrame.minX - resting.minX, height: sidebarFrame.minY - resting.minY)
        container.frame = shownContainer
        layoutAgentsColumn(card: containerFrame)
        layoutAgentPane(card: containerFrame)
        let edge = isSidebarOnRight ? sidebarFrame.minX : sidebarFrame.maxX
        let thickness = SidebarResizeHandle.thickness
        resizeHandle.frame = NSRect(x: edge - thickness / 2, y: sidebarFrame.minY, width: thickness, height: sidebarFrame.height)
        resizeHandle.updateAccessibilityValue()
        // Both views are flipped: the card is the container's top-left, without the checker shadow.
        let shadow = AereTheme.shadowOffset
        let card = NSRect(x: containerFrame.minX, y: containerFrame.minY, width: max(0, containerFrame.width - shadow),
                          height: max(0, containerFrame.height - shadow))
        let findSize = FindBarView.size
        // (M12b QA) x from the clamped width: in a narrow window the bar spilled out of the card over the sidebar.
        let findWidth = max(0, min(findBar?.preferredWidth ?? findSize.width, card.width - 28))
        findBar?.frame = NSRect(x: card.maxX - findWidth - 14, y: card.minY + 10, width: findWidth, height: findSize.height)
        // (M16c) The Ask on Page answer card hangs under the find bar, as wide as it.
        if let askCard {
            let top = card.minY + 10 + findSize.height + 4
            askCard.heightLimit = max(0, card.maxY - top - 16)
            let height = min(askCard.height(forWidth: findWidth), askCard.heightLimit)
            askCard.frame = NSRect(x: card.maxX - findWidth - 14, y: top, width: findWidth, height: height)
        }
        let zoomSize = ZoomIndicatorView.size
        zoomIndicator.frame = NSRect(x: card.midX - zoomSize.width / 2, y: card.minY + 14, width: zoomSize.width,
                                     height: zoomSize.height)
        if !cue.isHidden {
            let cueWidth = cue.preferredWidth(maxWidth: max(CueView.mascotSize, card.width - 32))
            cue.frame = NSRect(x: card.minX + 14, y: card.maxY - CueView.height - 12, width: cueWidth,
                                 height: CueView.height)
        }
        let noticeWidth = pageNotice.preferredWidth(maxWidth: max(120, card.width - 40))
        var notice = NSRect(x: card.midX - noticeWidth / 2, y: card.maxY - PageNoticeView.height - 16,
                            width: noticeWidth, height: PageNoticeView.height)
        if !pageNotice.isHidden {
            // The lowest first: what the notice moves up from may put it on another one.
            for controls in (chatControls?() ?? []).sorted(by: { $0.minY > $1.minY }) where controls.intersects(notice) {
                notice.origin.y = max(card.minY + 16, controls.minY - PageNoticeView.height - 10)
            }
        }
        pageNotice.frame = notice
        if !sharedSpaceOffer.isHidden {
            let offerWidth = sharedSpaceOffer.preferredWidth(maxWidth: max(120, card.width - 40))
            sharedSpaceOffer.frame = NSRect(x: card.midX - offerWidth / 2, y: card.minY + 14, width: offerWidth,
                                            height: SharedSpaceOfferView.height)
        }
        // (2026-12-11) The download tag follows the Downloads button (or the page card's corner while the sidebar is away).
        let sidebarAway = floatsSidebar && transition == nil && !isSidebarRevealed && floatingSlide == nil
        // The tag reads the Downloads button from the sidebar's own layout. This pass no longer always lays the
        // sidebar out and no later window layout comes to re-place the tag, so lay the sidebar out first when it is due
        // (it would be laid out in this same pass anyway; no-op otherwise).
        sidebar.layoutSubtreeIfNeeded()
        layoutDownloadTag(sidebarFrame: sidebarFrame, card: card, sidebarAway: sidebarAway)
        onLayoutPass?()
        // (Claim cost) The sidebar's size / place or the window's size changed: the neighbours' previews are rebuilt.
        // (Round 3) Not its position: a floating sidebar hidden / revealed is the same stock.
        let geometry = [sidebarFrame.size.width, sidebarFrame.size.height, w, h]
        if geometry != lastPreviewGeometry, transition == nil {
            lastPreviewGeometry = geometry
            onPreviewInputsChanged?()
        }
    }

    // MARK: Tabs on top

    /// The sidebar's place while it isn't hidden.
    private var dockedSidebarFrame: NSRect {
        let b = Self.bezelThickness
        if tabsOnTop { return NSRect(x: b, y: b, width: bounds.width - 2 * b, height: TopTabs.bandHeight + TopTabs.join) }
        return mirrored(NSRect(x: b, y: b, width: effectiveSidebarWidth, height: bounds.height - 2 * b))
    }

    /// `frame` on its way past the window's edge (1: out of sight), on whole pixels: no blur.
    private func awayFrame(_ frame: NSRect, hidden: CGFloat) -> NSRect {
        guard hidden > 0 else { return frame }
        let around = AereTheme.shadowOffset + Self.bezelThickness + 8, scale = window?.backingScaleFactor ?? 2
        func onPixel(_ way: CGFloat) -> CGFloat { (way * hidden * scale).rounded() / scale }
        if tabsOnTop { return frame.offsetBy(dx: 0, dy: onPixel(-frame.height - around)) }
        return frame.offsetBy(dx: onPixel((isSidebarOnRight ? 1 : -1) * (frame.width + around)), dy: 0)
    }

    /// The window's buttons over the sidebar: along its top, or at the first line's start.
    private func layoutHeader(over sidebarFrame: NSRect, height: CGFloat) {
        guard tabsOnTop else {
            header.roomForSpaces = nil
            header.frame = NSRect(x: sidebarFrame.minX + 12, y: sidebarFrame.minY + 6, width: sidebarFrame.width - 24, height: height)
            sidebar.headerInset = 6 + height + 8
            return
        }
        header.isNarrow = sidebarFrame.width < TopTabs.narrowWindow
        let count = header.isNarrow ? 1 : max(1, sidebar.spaceDots.count)
        let room = min(CGFloat(count) * TopTabs.dotWidth, max(TopTabs.dotWidth, (sidebarFrame.width * 0.22).rounded()))
        header.roomForSpaces = room
        header.frame = NSRect(x: sidebarFrame.minX + TopTabs.inset, y: sidebarFrame.minY + TopTabs.toolsMidY - height / 2,
                              width: ChromeHeaderView.width(roomForSpaces: room, isNarrow: header.isNarrow), height: height)
        sidebar.acrossHeader = (TopTabs.inset + header.frame.width, header.spacesFrame.offsetBy(dx: TopTabs.inset, dy: TopTabs.toolsMidY - height / 2))
    }

    /// What the agents' column takes from the page.
    private var columnRoom: CGFloat {
        guard tabsOnTop, columnShown > 0 else { return 0 }
        return (columnWidth * columnShown).rounded()
    }
    private var columnWidth: CGFloat { min(TopTabs.agentsColumnWidth, (bounds.width * 0.32).rounded()) }

    private func besideColumn(_ frame: NSRect) -> NSRect {
        let room = columnRoom
        return NSRect(x: frame.minX + room, y: frame.minY, width: frame.width - room, height: frame.height)
    }

    private func layoutAgentsColumn(card: NSRect) {
        guard tabsOnTop else { return }
        agentsColumn.isHidden = columnShown <= 0
        guard columnShown > 0 else { return }
        // It comes out from under the window's edge with the page making room.
        agentsColumn.frame = NSRect(x: Self.outerEdge - columnWidth + columnRoom, y: card.minY, width: columnWidth,
                                    height: max(0, card.height - AereTheme.shadowOffset))
    }

    /// The Agents tab was opened or left.
    func agentsColumnChanged() {
        guard tabsOnTop else { return }
        let target: CGFloat = sidebar.top.showsColumn ? 1 : 0
        let going = columnMotion.isRunning ? columnTarget : columnShown
        guard abs(going - target) > 0.001 else { return }
        columnTarget = target
        guard let duration = animationDuration(), !isSpaceSwipeActive() else {
            columnMotion.stop()
            columnShown = target
            needsLayout = true
            layoutSubtreeIfNeeded()
            return
        }
        let from = columnShown
        if !columnMotion.isRunning { container.beginTransition() }
        columnMotion.start(on: self, duration: duration) { [weak self] fraction in
            guard let self else { return }
            self.columnShown = from + (target - from) * CGFloat(AereMotion.Curve.fastStart.value(at: Double(fraction)))
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        } onEnd: { [weak self] in self?.container.endTransition() }
    }
    private var columnTarget: CGFloat = 0

    /// The card's way to its new frame after the tabs went to another place (`TabsTravel`).
    private var cardTravel: (from: NSRect, progress: CGFloat)?
    private let travelClock = FrameClock()

    func addTravel(from frame: NSRect, isReduced: Bool) {
        travelClock.finish()
        guard !isReduced, let duration = animationDuration(), frame != container.frame else { return }
        container.beginTransition()
        travelClock.start(on: self, duration: duration) { [weak self] fraction in
            guard let self else { return }
            self.cardTravel = (frame, CGFloat(AereMotion.Curve.fastStart.value(at: Double(fraction))))
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        } onEnd: { [weak self] in
            guard let self else { return }
            self.cardTravel = nil
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
            self.container.endTransition()
        }
        cardTravel = (frame, 0)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // MARK: Agent pane (M18 Phase 5, Agents/Pane/UI)

    /// The docked Agent pane (`aere.agentPane`), nil while closed. A second card beside the page card, the same height,
    /// on the side away from the sidebar (right; left when the sidebar is on the right), with the outer edge's 8 pt gap.
    private(set) var agentPane: NSView?
    /// The handle in the gap between the page card and the pane (`aere.agentPane.divider`).
    let agentPaneDivider = AgentPaneDivider()
    /// The pane's width as set (the shared setting or a drag in progress); the layout uses `effectiveAgentPaneWidth`.
    var agentPaneWidth: CGFloat = AgentPaneWidth.default {
        didSet {
            guard agentPaneWidth != oldValue else { return }
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }
    /// How far the pane is in: 0 = closed (no room taken), 1 = docked. Between the two only while it opens / closes.
    private(set) var agentPaneShownFraction: CGFloat = 0
    private var agentPaneLink: CADisplayLink?
    private var agentPaneMotion: (from: CGFloat, to: CGFloat, start: CFTimeInterval?, duration: TimeInterval, generation: Int)?
    private var agentPaneGeneration = 0
    /// Opens / closes started and finished (tests).
    private(set) var agentPaneMotionsStarted = 0
    private(set) var agentPaneMotionsFinished = 0
    /// Tests: the pane's clock only moves when `advanceAgentPane(toFraction:)` is called.
    static var holdsAgentPaneClock = false
    var isAgentPaneMoving: Bool { agentPaneMotion != nil }
    var hasAgentPaneClock: Bool { agentPaneLink != nil }

    /// The pane sits left of the page card (the sidebar is on the right).
    var isAgentPaneOnLeft: Bool { isMirrored }

    /// The room the page card and the pane share (the card's width with no pane, without its checker shadow).
    private var agentPaneSharedWidth: CGFloat {
        let b = Self.bezelThickness, e = Self.outerEdge
        if tabsOnTop { return bounds.width - 2 * e - columnRoom }
        return floatsSidebar || transition != nil ? bounds.width - 2 * e : bounds.width - b - effectiveSidebarWidth - e
    }

    /// The pane's docked width in this window: the setting limited so the page keeps `SidebarWidth.minimumPageWidth`.
    var effectiveAgentPaneWidth: CGFloat {
        guard agentPane != nil else { return 0 }
        return AgentPaneWidth.clamp(agentPaneWidth, sharedWidth: agentPaneSharedWidth)
    }

    /// What the pane takes from the page card now (its width and the gap, scaled while it opens / closes).
    private var agentPaneReservation: CGFloat {
        guard agentPane != nil, agentPaneShownFraction > 0 else { return 0 }
        let full = effectiveAgentPaneWidth
        guard full > 0 else { return 0 }
        return ((full + Self.outerEdge) * agentPaneShownFraction).rounded()
    }

    /// A container frame with the pane's room taken off its pane side.
    private func reservingAgentPane(_ frame: NSRect) -> NSRect {
        let r = min(agentPaneReservation, max(0, frame.width - AereTheme.shadowOffset))
        guard r > 0 else { return frame }
        var out = frame
        out.size.width -= r
        if isAgentPaneOnLeft { out.origin.x += r }
        return out
    }

    /// Lays out the pane and its divider beside `card` (the container frame, with its checker shadow).
    private func layoutAgentPane(card containerFrame: NSRect) {
        guard let pane = agentPane else {
            agentPaneDivider.isHidden = true
            return
        }
        let e = Self.outerEdge, off = AereTheme.shadowOffset
        let width = effectiveAgentPaneWidth
        let shown = agentPaneShownFraction
        let cardMaxX = containerFrame.maxX - off
        let paneX: CGFloat
        if isAgentPaneOnLeft {
            // Slides in from the window's left edge.
            paneX = containerFrame.minX - e - width
        } else {
            paneX = cardMaxX + e
        }
        pane.frame = NSRect(x: paneX, y: containerFrame.minY, width: width + off, height: containerFrame.height)
        pane.isHidden = shown <= 0 || width < 1
        let thickness = AgentPaneDivider.thickness
        let gapMid = isAgentPaneOnLeft ? containerFrame.minX - e / 2 : cardMaxX + e / 2
        agentPaneDivider.frame = NSRect(x: gapMid - thickness / 2, y: containerFrame.minY + 12, width: thickness,
                                        height: max(0, containerFrame.height - off - 24))
        agentPaneDivider.isHidden = pane.isHidden || agentPaneMotion != nil
        agentPaneDivider.updateAccessibilityValue(width: width)
    }

    /// Docks `view` as the Agent pane (nil closes it). `animated` slides it in / out over
    /// `AereMotion.Timing.sidebarCollapse` (the page card follows every frame, like a sidebar collapse); at once under
    /// Reduce Motion, in a hidden window and under the test host without `sidebarAnimationOverride`.
    func setAgentPane(_ view: NSView?, animated: Bool) {
        landAgentPaneMotion()
        if let view {
            if agentPane !== view {
                agentPane?.removeFromSuperview()
                agentPane = view
                addSubview(view, positioned: .below, relativeTo: floatsSidebar ? floatingShadow : zoomIndicator)
            }
            if agentPaneDivider.superview == nil { addSubview(agentPaneDivider, positioned: .below, relativeTo: bezel) }
            moveAgentPane(to: 1, animated: animated)
        } else {
            guard agentPane != nil else { return }
            moveAgentPane(to: 0, animated: animated)
        }
    }

    private func moveAgentPane(to target: CGFloat, animated: Bool) {
        let from = agentPaneShownFraction
        guard abs(from - target) > 0.001 else {
            finishAgentPaneMotion(at: target)
            return
        }
        guard animated, let duration = animationDuration().map({ Self.sidebarAnimationOverride ?? $0 }), bounds.width > 0 else {
            finishAgentPaneMotion(at: target)
            return
        }
        agentPaneGeneration += 1
        agentPaneMotionsStarted += 1
        agentPaneMotion = (from, target, nil, duration, agentPaneGeneration)
        container.beginTransition()
        needsLayout = true
        layoutSubtreeIfNeeded()
        agentPaneMotion?.start = CACurrentMediaTime()
        if Self.holdsAgentPaneClock { return }
        let link = displayLink(target: self, selector: #selector(agentPaneTick(_:)))
        link.add(to: .main, forMode: .common)
        agentPaneLink = link
        let generation = agentPaneGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + AereMotion.Timing.safetyMargin) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.agentPaneMotion?.generation == generation else { return }
                self.landAgentPaneMotion()
            }
        }
    }

    @objc private func agentPaneTick(_ link: CADisplayLink) {
        guard let motion = agentPaneMotion, let start = motion.start else { return }
        let fraction = CGFloat((CACurrentMediaTime() - start) / motion.duration)
        if fraction >= 1 { landAgentPaneMotion(); return }
        applyAgentPaneFraction(fraction)
    }

    /// Tests: moves the held pane clock (0...1); 1 ends it.
    func advanceAgentPane(toFraction fraction: CGFloat) {
        guard agentPaneMotion != nil else { return }
        if fraction >= 1 { landAgentPaneMotion() } else { applyAgentPaneFraction(max(0, fraction)) }
    }

    private func applyAgentPaneFraction(_ fraction: CGFloat) {
        guard let motion = agentPaneMotion else { return }
        let eased = CGFloat(AereMotion.Curve.fastStart.value(at: Double(fraction)))
        agentPaneShownFraction = motion.from + (motion.to - motion.from) * eased
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Lands an open / close in flight at its end.
    func landAgentPaneMotion() {
        guard let motion = agentPaneMotion else { return }
        finishAgentPaneMotion(at: motion.to)
    }

    private func finishAgentPaneMotion(at target: CGFloat) {
        let wasMoving = agentPaneMotion != nil
        agentPaneMotion = nil
        agentPaneGeneration += 1
        agentPaneLink?.invalidate()
        agentPaneLink = nil
        agentPaneShownFraction = target
        if target <= 0 {
            agentPane?.removeFromSuperview()
            agentPane = nil
            agentPaneDivider.removeFromSuperview()
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if wasMoving {
            container.endTransition()
            agentPaneMotionsFinished += 1
        }
        onAgentPaneLayoutChanged?()
    }

    /// The pane opened / closed or its width settled (the pane controller re-lays out its content).
    var onAgentPaneLayoutChanged: (() -> Void)?

    /// (Claim cost) What `layout()` last reported to `onPreviewInputsChanged`.
    private var lastPreviewGeometry: [CGFloat] = []
    /// (Claim cost) The sidebar's frame or the window's size changed.
    var onPreviewInputsChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onPreviewInputsChanged?()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        paintBackdrop(ctx, rect: dirtyRect, canvas: bounds)
    }

    func paintBackdrop(_ ctx: CGContext, rect: NSRect, canvas: NSRect) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let scale = window?.backingScaleFactor ?? 2
        if let spaceColor {
            SpaceBackdrop.fill(ctx, rect: rect, canvas: canvas, color: spaceColor,
                               dark: spaceColor.isDark(systemDark: dark), scale: scale)
        } else {
            ScribbleTexture.fillPaper(ctx, rect: rect, dark: dark, scale: scale)
        }
        if let old = colorTransition.from, colorTransition.alpha > 0 {
            SpaceBackdrop.fade(ctx, alpha: colorTransition.alpha) {
                SpaceBackdrop.paint(ctx, look: old, rect: rect, canvas: canvas, systemDark: dark, scale: scale)
            }
        }
    }
}
