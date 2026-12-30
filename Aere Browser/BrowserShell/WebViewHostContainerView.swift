//
//  WebViewHostContainerView.swift
//  Aere Browser
//
//  The page card. It hosts either one tab (a `TabPaneView` filling the card) or a Split View
//  (`SplitContainerView`: 2–4 panes side by side). Either way it *reparents* the tabs' live WKWebViews:
//  switching tabs or entering/leaving a split moves web views between panes — none is recreated, reloaded
//  or loses form state, scroll position or media. With no tab selected it shows the start page.
//

import AppKit
import ObjectiveC
import QuartzCore
import SwiftUI
import WebKit

final class WebViewHostContainerView: NSView {
    var onReloadAfterCrash: ((BrowserTabHandle) -> Void)? {
        didSet { primaryPane.onReloadAfterCrash = onReloadAfterCrash; splitView.paneReload = onReloadAfterCrash }
    }
    var onRetryNavigation: ((BrowserTabHandle) -> Void)? {
        didSet { primaryPane.onRetryNavigation = onRetryNavigation; splitView.paneRetry = onRetryNavigation }
    }

    private let clipView = CardClipView()
    private let outlineView = CardOutlineView()
    /// (M17 pass 2) The checker shadow and the card face along the edges (the face inside them is `clipView`'s layer
    /// colour), so the card has no bitmap the size of the page.
    /// (#641) No `cornerExtent`: this artwork is a hard 1.5 pt checker, and a nine-slice would stretch the checker's
    /// squares along the bottom / right shadow for the whole move. Its shape has no pen noise, so a redraw at every
    /// size is the same drawing (and cheap); only the rough outline is sliced.
    private lazy var cardEdges = EdgeStripsView(depth: AereTheme.cornerRadius + AereTheme.shadowOffset + 8) { [weak self] ctx, _, _ in
        self?.drawCard(ctx)
    }
    /// Hosts the selected tab (or the start page) when no Split View is shown.
    let primaryPane = TabPaneView.cardPane()
    /// Shown instead of `primaryPane` while the selected tab is in a Split View.
    let splitView = SplitContainerView()

    /// The tab shown full-card (nil while a split or the start page is shown).
    var hostedTab: BrowserTabHandle? { isShowingSplit ? nil : primaryPane.hostedTab }
    private(set) var isShowingSplit = false
    /// (M15a) Where a sidebar tab dragged over the card would open as a Split View pane (SplitDropZone.swift).
    let dropZone = SplitDropZoneView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.webContentContainer")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Web content")

        splitView.isHidden = true
        blendGhost.isHidden = true
        blendGhost.setAccessibilityHidden(true)
        clipView.addSubview(blendGhost)
        clipView.addSubview(primaryPane)
        clipView.addSubview(splitView)
        previewPane.isHidden = true
        previewPane.wantsLayer = true
        // (#668) The incoming page is a picture of what is coming: no clicks, and VoiceOver reads one page, not two.
        previewPane.isPassive = true
        previewPane.setAccessibilityHidden(true)
        clipView.addSubview(previewPane)
        // What comes in stays in its half: a Sketchbook's paper drew itself over the page that was leaving.
        previewPane.clipsToBounds = true
        addSubview(cardEdges)
        addSubview(clipView)
        addSubview(outlineView)
        addSubview(dropZone)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The rect of the card itself (without its checker shadow).
    var cardRect: NSRect {
        let off = AereTheme.shadowOffset
        return NSRect(x: 0, y: 0, width: max(0, bounds.width - off), height: max(0, bounds.height - off))
    }

    /// The start page, built the first time the card shows no tab: a window that opens on a tab (a restored session)
    /// never builds its SwiftUI hosting view.
    func setStartPage(_ makeView: @escaping () -> NSView) {
        primaryPane.placeholderFactory = makeView
        makeStartPage = makeView
    }
    private var makeStartPage: (() -> NSView)?
    /// A second start page: from one empty Space to another, the card's own leaves while this one comes in. They swap when
    /// the slide lands.
    private var spareStartPage: NSView?

    /// (M6) The Easel canvas shown full-card instead of a tab, if any.
    private(set) var hostedEasel: NSView?

    /// Shows `tab`'s live content view full-card (or the start page for nil). The previous tab's web view is
    /// only detached — the tab keeps it alive.
    func show(tab: BrowserTabHandle?) {
        // The same tab again (a refresh for any model change): nothing moves, a blend in flight keeps going.
        if let tab, tab === primaryPane.hostedTab, !isShowingSplit, hostedEasel == nil { return }
        // (#484) The page that is leaving stays in a ghost view under the incoming one while it fades in. While the page
        // that came in last hasn't painted yet, the one still covering it is the one to leave from.
        let covering = tabBlend.flatMap { $0.run == nil && !$0.outgoingIsLeaving ? $0.outgoing : nil }
        let coveringCover = covering == nil ? nil : tabBlend?.cover
        if covering != nil { (tabBlend?.incoming?.contentView as? AereWebView)?.pageLeavesUnpainted() }
        finishTabBlend()
        landSplitCollapse()
        // (#660) A Space switch whose target page was already shown sliding in has nothing left to fade.
        let page = FirstView(of: tab)
        var outgoing = suppressNextTabBlend ? nil : outgoingPageForBlend(to: tab)
        if outgoing != nil, let covering, covering.shownWindow == nil {
            outgoing = covering === tab?.contentView ? nil : covering
        }
        // Between a page and the start page, or away from what isn't a page (a chat, a Sketchbook, a note).
        let cover = outgoing.flatMap { $0 === covering ? coveringCover : coverLeaving(with: $0) }
        let changesKind = hostedEasel != nil || (tab == nil) != (primaryPane.hostedTab == nil)
        let leaving = outgoing == nil && changesKind ? contentLeaving() : nil
        removeEasel()
        showPrimary(tab)
        if tab == nil { dropKeptPage() }
        if isTransitioning { paintBackdrop() }
        if let outgoing, let tab { beginTabBlend(from: outgoing, under: cover, to: tab, page: page) }
        if let leaving {
            let isThere = if tab == nil || primaryPane.wakeCover?.hasPicture == true { true } else if case .seen = page { true } else { false }
            fadeOut(leaving, after: isThere ? 0 : Self.blendPaintGrace)
        }
    }

    // MARK: Between a page and what isn't one (docs/features/smooth-transitions.md)

    private(set) var cardFade: InkSettle?

    private enum Leaving {
        /// The live page (a web page can't be pictured), and what covers it while it wakes.
        case page(WKWebView, cover: InkGhostView?)
        case picture(InkGhostView)
    }

    /// What the card shows now, to fade over what comes next. nil: the change is instant (the card or a Space is moving, the
    /// window is out of sight, or the card shows a Split View, whose pages go their own ways).
    private func contentLeaving() -> Leaving? {
        endCardFade()
        guard !suppressNextTabBlend, !hasSpacePush, !isTransitioning, !isShowingSplit, InkSettle(in: clipView) != nil else { return nil }
        if let page = pageToFade() { return Leaving.page(page, cover: coverLeaving(with: page)) }
        let shown = hostedEasel ?? primaryPane
        guard shown === primaryPane ? primaryPane.hostedTab == nil : shown.superview === clipView else { return nil }
        // (An artifact open beside the chat is a web page too: a picture would show it blank.)
        guard !Self.showsWebPage(shown) else { return nil }
        return InkPicture(of: shown)?.ghost(shown.bounds, frame: clipView.bounds).map(Leaving.picture)
    }

    private static func showsWebPage(_ view: NSView) -> Bool {
        !view.isHidden && (view is WKWebView || view.subviews.contains(where: showsWebPage))
    }

    private func fadeOut(_ leaving: Leaving, after delay: TimeInterval = 0) {
        guard let run = InkSettle(in: clipView) else { return }
        let ghost: InkGhostView
        switch leaving {
        case .picture(let picture): ghost = picture
        case .page(let page, let cover):
            // Shown somewhere else by now (its tab went to another window).
            guard page.superview == nil else { return }
            let mask = page.autoresizingMask
            ghost = InkGhostView(keeping: page, frame: clipView.bounds)
            cover.map(ghost.addSubview)
            run.then {
                guard page.superview === ghost else { return }
                page.removeFromSuperview()
                page.autoresizingMask = mask
                // As after a tab blend: the page is out of sight only now.
                AgentMonitorController.shared.selectionDidChange()
            }
        }
        clipView.addSubview(ghost)
        run.leave(ghost, fade: InkSettle.T.pageFade, after: delay)
        cardFade = run
        run.start()
    }

    /// Something else on the same page of the card (another project's page, another chat): the old one fades over it.
    func fading(_ change: () -> Void) {
        let leaving = hostedEasel == nil ? nil : contentLeaving()
        change()
        if let leaving { fadeOut(leaving) }
    }

    /// What a Space slide brought in, kept on the page it lands on until it fades off it (`uncover`).
    private(set) var landingCover: InkGhostView?

    /// (2026-12-29) What the push shows where no live page is: its plain face, with the borrowed picture on it if there is
    /// one (which leaves the push). nil: there is no push.
    func takeIncomingFace() -> NSView? {
        guard hasSpacePush else { return nil }
        let face = PassthroughView(frame: clipView.bounds)
        face.wantsLayer = true
        face.layer?.backgroundColor = previewPane.layer?.backgroundColor
        if let borrowed = spacePreviewBorrowed, borrowed.superview === previewPane {
            face.addSubview(borrowed)
            borrowed.frame = face.bounds
        }
        return face
    }

    /// (2026-12-29) A Space slide brought in the bare card, or a picture of a page that has gone on since: `face` stays over
    /// the page and fades off it. Not in the landing itself: a long chat takes longer to be drawn than the fade lasts, so a
    /// fade begun there was over before its first frame, and the page popped in.
    func uncover(from face: NSView) {
        guard let hostedEasel, hostedEasel.superview === clipView, InkSettle(in: clipView) != nil else { return }
        endCardFade()
        let cover = InkGhostView(keeping: face, frame: clipView.bounds)
        clipView.addSubview(cover)
        landingCover = cover
        DispatchQueue.main.asyncAfter(deadline: .now() + InkSettle.T.landing) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.landingCover === cover else { return }
                self.landingCover = nil
                self.window?.displayIfNeeded()  // drawn before the fade's clock starts, however busy the landing was
                guard let run = InkSettle(in: self.clipView) else { return cover.removeFromSuperview() }
                run.leave(cover, fade: InkSettle.T.pageFade)
                self.cardFade = run
                run.start()
            }
        }
    }

    private func endCardFade() {
        landingCover?.removeFromSuperview()
        landingCover = nil
        cardFade?.finish()
    }

    /// (#2343) The card's pane that shows `tab` without its page (another window took it), while no view has the page.
    func paneMissingPage(of tab: BrowserTabHandle) -> TabPaneView? {
        (isShowingSplit ? splitView.panes.map(\.content) : [primaryPane]).first { $0.isMissingPage(of: tab) }
    }

    /// (M6) Shows an Easel canvas full-card (the selected tab's web view is detached, like a tab switch).
    func show(easel view: NSView) {
        finishTabBlend()
        dropKeptPage()
        landSplitCollapse()
        let leaving = hostedEasel === view ? nil : contentLeaving()
        // (2026-12-17) A slide to an empty Space has the start page lent out: a refresh meanwhile must not take it back
        // under the Sketchbook (the incoming side would turn to the bare face until landing).
        let startPageLent = hasSpacePush && spacePreviewBorrowed != nil && spacePreviewBorrowed === primaryPane.placeholder
        if !startPageLent || isShowingSplit { showPrimary(nil) }
        // Nothing shows the start page under it: hidden, its mark doesn't go on drawing itself.
        defer { if !startPageLent { primaryPane.placeholder?.isHidden = true } }
        guard hostedEasel !== view else { return }
        removeEasel()
        hostedEasel = view
        clipView.addSubview(view)
        view.frame = clipView.bounds
        if let leaving { fadeOut(leaving) }
    }

    private func removeEasel() {
        hostedEasel?.removeFromSuperview()
        hostedEasel = nil
        primaryPane.placeholder?.isHidden = false
    }

    private func showPrimary(_ tab: BrowserTabHandle?) {
        // (Ink spring) The split closes around `tab`: its page grows from its pane, the others make room.
        var collapse: (page: SplitSpringMath.Pose, ghosts: [SplitGhostView])?
        if isShowingSplit {
            if let tab, splitChangesMove, let plan = ToastMotion.plan(for: splitView), !plan.reduced {
                collapse = splitView.beginCollapse(to: tab)
            }
            // Release the panes first so the selected tab's web view is free to move into the primary pane.
            splitView.clear()
            splitView.isHidden = true
            primaryPane.isHidden = false
            isShowingSplit = false
        }
        primaryPane.show(tab: tab)
        if let collapse { springToPrimary(from: collapse.page, ghosts: collapse.ghosts) }
    }

    // MARK: Split View motion (Ink spring, SplitSpring.swift)

    /// The split that was closing around the page in the card, until the page fills it.
    private(set) var splitCollapse: SplitSpringRun?

    /// Whether a Split View change may glide now: not while the card or a Space is moving, nor when a Space switch lands.
    private var splitChangesMove: Bool { !isTransitioning && !hasSpacePush && !suppressNextTabBlend && hostedEasel == nil }

    private func springToPrimary(from pose: SplitSpringMath.Pose, ghosts: [SplitGhostView]) {
        primaryPane.layoutSubtreeIfNeeded()
        for ghost in ghosts { clipView.addSubview(ghost, positioned: .below, relativeTo: primaryPane) }
        primaryPane.wantsLayer = true
        primaryPane.clipsToBounds = true
        let size = primaryPane.frame.size
        let run = SplitSpringRun(movers: [.init(view: primaryPane, path: .init(from: pose, to: primaryPane.frame), heldSize: size,
                                                restSize: size, isOnTop: true)],
                                 ghosts: ghosts, card: clipView.bounds,
                                 onFinish: { [weak self] in
                                     self?.splitCollapse = nil
                                     self?.primaryPane.clipsToBounds = false
                                 })
        splitCollapse = run
        run.start()
    }

    private func landSplitCollapse() { splitCollapse?.finish() }

    /// Every Split View change on its way is where it goes (the card is about to move, or to show something else).
    private func landSplitMotion() {
        landSplitCollapse()
        splitView.landSpring()
    }

    /// Shows a Split View: `layout.tabs` side by side, `layout.focusedIndex` marked as the focused pane.
    func showSplit(_ layout: SplitContainerView.Layout) {
        finishTabBlend()
        endCardFade()
        dropKeptPage()
        // (Ink spring) The page that fills the card is one of the panes: the split opens around it.
        let moves = splitChangesMove
        var opening: SplitContainerView.Opening?
        if moves, !isShowingSplit, let tab = primaryPane.hostedTab, layout.tabs.contains(where: { $0 === tab }) {
            opening = .init(tab: tab, pose: splitCollapse?.pose(of: primaryPane) ?? .init(clipView.bounds))
        }
        landSplitCollapse()
        removeEasel()
        if !isShowingSplit {
            primaryPane.detachAll()
            primaryPane.isHidden = true
            splitView.isHidden = false
            isShowingSplit = true
        }
        splitView.apply(layout, opening: opening, animated: moves)
        if isTransitioning { paintBackdrop() }
    }

    override func layout() {
        super.layout()
        layoutCard()
    }

    /// The card follows its own size at once, not whenever AppKit gets to its deferred layout pass: the sidebar
    /// collapse runs `layoutSubtreeIfNeeded` inside an animation group, and a card that kept its old content size
    /// left the page laid out for the wrong width (lesson #380).
    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { endCardFade() }
        super.setFrameSize(newSize)
        layoutCard()
    }

    private func layoutCard() {
        // Every inner frame goes straight to its final value, never through an implicit animation: the collapse
        // runs this inside `allowsImplicitAnimation`, where a frame set on a layer-backed child is an animation
        // whose model value isn't visible until it ends (and never ends in an occluded window). The page then
        // stayed laid out for the old width (lesson #380).
        NSAnimationContext.runAnimationGroup { context in
            context.allowsImplicitAnimation = false
            context.duration = 0
            cardEdges.frame = bounds
            clipView.frame = cardRect.insetBy(dx: 1, dy: 1)
            outlineView.frame = bounds
            dropZone.frame = clipView.frame
            // The page panes always fill the card, also on every frame of a sidebar collapse: the page's moving edge
            // is the card's moving edge (ui-fixes-sidebar-layout.md).
            let content = clipView.bounds
            if primaryPane.frame.size != content.size {
                landSplitCollapse()
                dropKeptPage()  // its picture has the old size
            }
            let pushed = content.offsetBy(dx: spaceOutgoingOffset, dy: 0)
            setContentFrame(primaryPane, pushed)
            setContentFrame(splitView, pushed)
            if !previewPane.isHidden { previewPane.frame = content.offsetBy(dx: spacePreviewOffset, dy: 0) }
            if !blendGhost.isHidden { blendGhost.frame = primaryPane.frame }
            hostedEasel?.frame = clipView.bounds.offsetBy(dx: spaceOutgoingOffset, dy: 0)
        }
    }

    private func setContentFrame(_ view: NSView, _ frame: NSRect) {
        guard view.frame != frame else { return }
        // Only a new size makes WebKit lay the page out again; a pane sliding along the card does not.
        if !view.isHidden, view.frame.size != frame.size { contentFrameChangeCount += 1 }
        view.frame = frame
    }

    // MARK: Full-width push to the Space being switched to (#660, round 3)

    /// The incoming side of a Space push: a card-face pane above everything, holding the target's live page when it
    /// has one (woken, painting), its live Split View, or what it shows at rest (an Easel's canvas, a Note, the start
    /// page, a picture of a project's page; 2026-12-17), else the plain face (a tab shown elsewhere). It sits one card width beside the page that is leaving, and both move
    /// together (frame origins only: no web view is ever resized or reloaded by the push).
    let previewPane = TabPaneView()
    private(set) var spacePreviewTab: BrowserTabHandle?
    private weak var spacePreviewWebView: WKWebView?
    private var spacePreviewDirection = 0
    /// The incoming pane's x offset from the card (+- one card width at progress 0, 0 when it has arrived).
    private(set) var spacePreviewOffset: CGFloat = 0
    /// The leaving content's x offset (0 at rest, -+ one card width when it has gone).
    private(set) var spaceOutgoingOffset: CGFloat = 0
    /// How far the push has gone (0 = not started, 1 = the target fills the card).
    private(set) var spacePushProgress: CGFloat = 0
    /// A push is under way (a face, with or without a live page).
    private(set) var hasSpacePush = false
    /// The previews that had a live page to show / that were ended (tests).
    private(set) var spacePreviewsBegun = 0
    private(set) var spacePreviewsEnded = 0
    private(set) var spacePushesBegun = 0
    /// Set around the switch a preview already blended: the card changes pages without a second fade.
    var suppressNextTabBlend = false
    /// The target's live page is in the push.
    var hasSpacePreview: Bool { spacePreviewTab != nil }
    /// 0 (not there) ... 1 (covers the page that is leaving), as shown now.
    var spacePreviewOpacity: CGFloat { previewPane.isHidden ? 0 : spacePushProgress }

    /// The leaving content's offset and the incoming one's at `progress` (0...1): always one card width apart, on
    /// whole backing pixels so the two never show a seam or overlap.
    static func pushOffsets(progress: CGFloat, direction: Int, width: CGFloat, scale: CGFloat = 2) -> (outgoing: CGFloat, incoming: CGFloat) {
        let p = min(1, max(0, progress.isFinite ? progress : 0))
        let out = (-CGFloat(direction) * width * p * scale).rounded() / scale
        return (out, out + CGFloat(direction) * width)
    }

    /// Starts a push towards the Space whose selected tab is `tab` (nil = no live page: the paper face only). True when
    /// the live page went in. Nothing is moved from another window's card or a Peek.
    @discardableResult
    func beginSpacePush(tab: BrowserTabHandle?, direction: Int, face: AereTheme.Swatch = AereTheme.Swatch.card,
                        borrowing restView: NSView? = nil, split: SplitContainerView.Layout? = nil) -> Bool {
        endSpacePreview()
        finishTabBlend()
        endCardFade()
        dropKeptPage()
        landSplitMotion()
        hasSpacePush = true
        spacePushesBegun += 1
        spacePreviewDirection = direction == 0 ? 1 : direction
        spacePushProgress = 0
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // (Round 3 QA) The face is what the target shows at rest: paper for an Easel and the start page, the card for the rest.
        previewPane.layer?.backgroundColor = face.cgColor(dark: dark)
        previewPane.isHidden = false
        previewPane.alphaValue = 1
        // Its full size before anything goes in (a window's first push found it zero-sized: the split's panes and a lent
        // view were laid out at nothing, then resized).
        previewPane.frame = clipView.bounds.offsetBy(dx: CGFloat(spacePreviewDirection) * clipView.bounds.width, dy: 0)
        clipView.addSubview(previewPane, positioned: .above, relativeTo: nil)
        var live = false
        if let tab, let web = tab.contentView as? WKWebView, web.shownWindow == nil {
            spacePreviewTab = tab
            spacePreviewWebView = web
            spacePreviewsBegun += 1
            previewPane.show(tab: tab)
            // Where WebKit hasn't painted yet the page's own colour shows, never the white of an empty view. A page that
            // is still loading (woken by this very push) has no colour of its own yet: WebKit's default for that is a
            // dark grey whatever the appearance, so the card's face stands behind it instead.
            let cold = web.isLoading || web.url == nil
            web.beginBackdrop(fallback: cold ? face.resolved(dark: dark) : nil)
            live = true
        } else if let split, split.tabs.count > 1,
                  split.tabs.allSatisfy({ ($0.contentView as? WKWebView).map { $0.shownWindow == nil } ?? false }) {
            // (2026-12-17, no pop-in) A Split View target: its panes, live, in a split of the push's own. Landing's
            // `showSplit` moves each web view into the card's split (the same views: nothing reloads).
            let preview = previewSplit
            preview.frame = previewPane.bounds
            preview.autoresizingMask = [.width, .height]
            previewPane.addSubview(preview)
            preview.apply(split)
            Self.makePassive(preview)
            spacePreviewSplitTabs = split.tabs
            for tab in split.tabs {
                guard let web = tab.contentView as? WKWebView else { continue }
                web.beginBackdrop(fallback: web.isLoading || web.url == nil ? face.resolved(dark: dark) : nil)
                spacePreviewSplitWebViews.append(web)
            }
            spacePreviewSplitsBegun += 1
        } else if let restView, restView.superview == nil || restView.superview === primaryPane {
            // (2026-12-17, no pop-in) A target that isn't a page shows what it shows at rest (its Sketchbook's canvas, its
            // note, the start page): the window's own view for it, borrowed while nothing shows it, comes in with the push
            // and moves into the card when the slide lands (the same view: nothing new is built, nothing is drawn twice).
            restView.frame = previewPane.bounds
            restView.autoresizingMask = [.width, .height]
            restView.isHidden = false
            previewPane.addSubview(restView)
            // A view made ahead and never on screen (the start page's SwiftUI content) is drawn now, in the claim, so the
            // push brings it in drawn rather than blank until a later display pass gets to it.
            restView.layoutSubtreeIfNeeded()
            restView.displayIfNeeded()
            spacePreviewBorrowed = restView
            spacePreviewsBorrowed += 1
        }
        applyPush(0)
        return live
    }

    /// (2026-12-17) The push's split is a picture in motion: its headers and buttons are nobody's (ids marked "preview.",
    /// out of accessibility and the key loop). The pages inside are left as they are: they move to the card at landing.
    private static func makePassive(_ view: NSView) {
        for sub in view.subviews where !(sub is WKWebView) {
            let id = sub.accessibilityIdentifier()
            // Only the accessibility id: a divider seeds its hand-drawn line from its own `identifier`.
            if !id.isEmpty, !id.hasPrefix("preview.") { sub.setAccessibilityIdentifier("preview." + id) }
            sub.setAccessibilityElement(false)
            (sub as? NSControl)?.refusesFirstResponder = true
            makePassive(sub)
        }
    }

    /// (2026-12-17) A Split View target's panes in the push (made the first time one is pushed).
    private(set) lazy var previewSplit: SplitContainerView = {
        let split = SplitContainerView()
        split.setAccessibilityElement(false)
        return split
    }()
    /// The tabs whose pages the push's split shows now (memory pressure never unloads them, #667).
    private(set) var spacePreviewSplitTabs: [BrowserTabHandle] = []
    private var spacePreviewSplitWebViews: [WKWebView] = []
    /// Pushes that brought a live Split View in (tests).
    private(set) var spacePreviewSplitsBegun = 0

    /// (2026-12-17) The view a non-page target lent the push (nil: the plain face or a live page).
    private(set) weak var spacePreviewBorrowed: NSView?
    /// Pushes that brought a borrowed view in (tests).
    private(set) var spacePreviewsBorrowed = 0

    /// The start page for the push to an empty Space, built if it never was: by neighbour warming, for an empty Space
    /// beside this one, or by the slide itself when it comes first (landing would build it anyway, after a blank card).
    /// A window that never goes near an empty Space never builds it.
    func startPageForPush() -> NSView? {
        guard let page = primaryPane.makePlaceholderIfNeeded() else { return nil }
        if page.superview == nil { return page }
        // (2026-12-17) Under a Sketchbook, a note or a chat the primary pane keeps it attached though nothing shows it:
        // it can come in with the push, and landing puts it back.
        if page.superview === primaryPane, hostedEasel != nil { return page }
        // The card shows it: another empty Space brings in the spare.
        if spareStartPage == nil { spareStartPage = makeStartPage?() }
        return spareStartPage
    }

    /// (2026-12-17) The size of what the push brings in (the card's content).
    var spacePushContentSize: CGSize { clipView.bounds.size }

    /// (Round 3) The card's width in points: what a push crosses.
    var spacePushWidth: CGFloat { clipView.bounds.width }

    /// The push's progress (0...1 of the way to the target).
    func setSpacePush(progress: CGFloat) {
        guard hasSpacePush else { return }
        applyPush(progress)
    }

    /// The fingers crossed back through zero with only one other Space (it is the same one, from the other side).
    func flipSpacePush(direction: Int) {
        guard hasSpacePush, direction != 0, direction != spacePreviewDirection else { return }
        spacePreviewDirection = direction
        applyPush(spacePushProgress)
    }

    private func applyPush(_ progress: CGFloat) {
        let width = clipView.bounds.width
        let scale = window?.backingScaleFactor ?? 2
        let offsets = Self.pushOffsets(progress: progress, direction: spacePreviewDirection, width: width, scale: scale)
        spacePushProgress = min(1, max(0, progress.isFinite ? progress : 0))
        spaceOutgoingOffset = offsets.outgoing
        spacePreviewOffset = offsets.incoming
        placePushedViews()
    }

    /// Puts the leaving content and the incoming pane at the current offsets (origins only, sizes never change).
    private func placePushedViews() {
        let content = clipView.bounds
        let out = spaceOutgoingOffset
        if !primaryPane.isHidden, primaryPane.frame.origin.x != content.minX + out { primaryPane.frame.origin.x = content.minX + out }
        if !splitView.isHidden, splitView.frame.origin.x != content.minX + out { splitView.frame.origin.x = content.minX + out }
        if let easel = hostedEasel, easel.frame.origin.x != content.minX + out { easel.frame.origin.x = content.minX + out }
        let incoming = content.offsetBy(dx: spacePreviewOffset, dy: 0)
        if previewPane.frame != incoming { previewPane.frame = incoming }
    }

    /// The push is over and the switch is about to happen: the target covers the card and what left is back in place
    /// behind it, so the switch moves the page in without a frame of anything else.
    func coverCardForLanding() {
        guard hasSpacePush else { return }
        spacePushProgress = 1
        spaceOutgoingOffset = 0
        spacePreviewOffset = 0
        let content = clipView.bounds
        setContentFrame(primaryPane, content)
        setContentFrame(splitView, content)
        hostedEasel?.frame = content
        previewPane.frame = content
        if let spare = spareStartPage, spare === spacePreviewBorrowed {
            spareStartPage = primaryPane.placeholder
            primaryPane.placeholder = spare
        }
    }

    /// Takes the push away (the slide was cancelled, or has landed and the page is in the card now): the content that
    /// left is back at rest, the pane is empty and hidden, the page colour given back.
    func endSpacePreview() {
        guard hasSpacePush else { return }
        let web = spacePreviewWebView
        hasSpacePush = false
        spaceOutgoingOffset = 0
        spacePreviewOffset = 0
        spacePushProgress = 0
        let content = clipView.bounds
        setContentFrame(primaryPane, content)
        setContentFrame(splitView, content)
        hostedEasel?.frame = content
        // A borrowed view the landing didn't take into the card goes back to nowhere (its owner keeps it).
        if let borrowed = spacePreviewBorrowed, borrowed.superview === previewPane { borrowed.removeFromSuperview() }
        spacePreviewBorrowed = nil
        if !spacePreviewSplitTabs.isEmpty {
            // Panes the landing took keep their web views (a pane only lets go of a view that is still its own).
            previewSplit.clear()
            previewSplit.removeFromSuperview()
            spacePreviewSplitTabs = []
            spacePreviewSplitWebViews.forEach { $0.endBackdrop() }
            spacePreviewSplitWebViews = []
        }
        previewPane.detachAll()
        previewPane.isHidden = true
        previewPane.alphaValue = 1
        spacePreviewTab = nil
        spacePreviewWebView = nil
        if web != nil { spacePreviewsEnded += 1 }
        web?.endBackdrop()
    }

    // MARK: Tab switch blend (#484-#485)

    /// Holds the web view of the page that just left while the new page fades in over it (never takes clicks, is
    /// hidden from accessibility and the test driver).
    private let blendGhost = PassthroughView()
    private struct TabBlend {
        var outgoing: WKWebView
        var outgoingMask: NSView.AutoresizingMask
        /// Over it, when it was woken and hasn't painted (`WakeCover`).
        var cover: InkGhostView?
        /// The old page is already leaving the ghost for another host: the blend must not touch it any more.
        var outgoingIsLeaving = false
        weak var incoming: BrowserTabHandle?
        var run: AereMotion.Run?
        var plan: AereMotion.Plan
        /// (Perf 2026-12) False for a tab just opened: its page takes the card the moment it has painted, without the
        /// fade that would keep it from being fully there for another 0.1 s.
        var fades = true
        var waiting: ObservationLoop?
        var timeout: DispatchWorkItem?
        var cancelCommitNotice: (() -> Void)?
    }
    private var tabBlend: TabBlend?
    /// Tabs just opened that took the card without a fade (tests).
    private(set) var freshTabsShownWithoutFade = 0

    /// What there is to see of a tab at the moment it is selected (read before its web view goes into the card).
    private enum FirstView {
        /// Nothing: a tab just opened (⌘T, a link opened in a new tab) whose page hasn't arrived.
        case empty
        /// A page that was in a window before: WebKit itself waits for its picture when it comes back.
        case seen
        /// A page loaded in the background: never in a window, so WebKit shows nothing until it has painted it.
        case unpainted
        /// A restored or sleeping tab just woken: its page is on its way.
        case waking
        /// Not a web page (or an unloaded tab).
        case other

        @MainActor init(of tab: BrowserTabHandle?) {
            guard let tab, let web = tab.contentView as? AereWebView else { self = .other; return }
            if web.hasCommittedPage {
                self = web.pageWasInWindow ? .seen : .unpainted
            } else if tab.state.navigationFailure != nil {
                self = .seen
            } else {
                self = tab.state.wokeFromSleep ? .waking : .empty
            }
        }
    }

    /// Tab-switch blends started / finished (tests).
    private(set) var tabBlendsStarted = 0
    private(set) var tabBlendsFinished = 0
    /// First views that came in because WebKit said the page was on screen, not because the wait was over (tests).
    private(set) var firstViewsPaintedInTime = 0
    /// Longest the old page covers a tab just opened. Short: what shows after it is the empty card of a slow page.
    static let blendPaintGrace: TimeInterval = AereMotion.Timing.tabPaintGrace
    /// The same for a page that is there but never painted, or on its way back from sleep.
    static let firstPaintWait: TimeInterval = AereMotion.Timing.tabFirstPaintWait
    var hasTabBlend: Bool { tabBlend != nil }
    /// The old page's web view while it is shown under the new one (tests).
    var blendGhostWebView: WKWebView? { tabBlend?.outgoing }
    /// Whether the card's page takes no clicks for now, because the old one still covers it (tests).
    var primaryPaneIsPassive: Bool { primaryPane.isPassive }
    /// Whether the fade has started (false while the new page is still painting, and always for a tab just opened).
    var tabBlendIsFading: Bool { tabBlend?.run != nil }
    /// The new page's opacity as set (tests: 0 while covered, 1 after).
    var incomingPageOpacity: Float { primaryPane.layer?.opacity ?? 1 }
    /// Tests: the fade's layer, to read its presentation value.
    var incomingPageLayer: CALayer? { primaryPane.layer }

    /// The web view that will fade out when the card switches from its page to `tab`'s: only for a tab-to-tab
    /// switch in the full card, with a plan that animates and no sidebar change in flight.
    private func outgoingPageForBlend(to tab: BrowserTabHandle?) -> WKWebView? {
        tab == nil ? nil : pageToFade()
    }

    /// The live page that fills the card, when it may stay a moment longer to be faded from.
    private func pageToFade() -> WKWebView? {
        guard !isShowingSplit, hostedEasel == nil, !isTransitioning,
              let old = primaryPane.hostedWebView, old.window != nil, old.bounds.width > 1,
              // (2026-12-14) Not a page WebKit holds in its full-screen window (a tab closed in video fullscreen):
              // the ghost would pull it out of that window mid-exit.
              old.superview === primaryPane, old.fullscreenState == .notInFullscreen,
              AereMotion.plan(.tabSwitch, window: window) != nil else { return nil }
        return old
    }

    /// The card is left before a woken page has painted: what covers it goes along, or the page would leave as a blank one.
    private func coverLeaving(with page: WKWebView) -> InkGhostView? {
        guard let cover = primaryPane.wakeCover, primaryPane.hostedWebView === page else { return nil }
        (page as? AereWebView)?.pageLeavesUnpainted()
        return cover.view
    }

    private func beginTabBlend(from old: WKWebView, under cover: InkGhostView?, to tab: BrowserTabHandle, page: FirstView) {
        guard let plan = AereMotion.plan(.tabSwitch, window: window) else { return }
        primaryPane.wantsLayer = true
        guard let layer = primaryPane.layer else { return }
        blendGhost.frame = primaryPane.frame
        blendGhost.isHidden = false
        let oldMask = old.autoresizingMask
        blendGhost.onSubviewRemoved = { [weak self] view in self?.ghostLostSubview(view) }
        old.frame = blendGhost.bounds
        old.autoresizingMask = [.width, .height]
        blendGhost.addSubview(old)
        if let cover {
            cover.frame = blendGhost.bounds
            blendGhost.addSubview(cover)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
        tabBlend = TabBlend(outgoing: old, outgoingMask: oldMask, cover: cover, incoming: tab, run: nil, plan: plan)
        tabBlendsStarted += 1
        switch page {
        case .seen:
            startFade()
        case .other:
            startFade(after: Self.blendPaintGrace)
        case .empty:
            // A fast page is there within the grace, and the empty card never shows between the two.
            tabBlend?.fades = false
            primaryPane.isPassive = true
            startFade(after: Self.blendPaintGrace)
            startFadeOncePainted(tab)
        case .waking where primaryPane.wakeCover?.hasPicture == true:
            startFade()  // to the page as it was
        case .unpainted, .waking:
            // The old page stays up until the new one is on screen, but not longer than the wait.
            // What is on screen isn't the page a click would reach, so clicks and swipes wait too.
            primaryPane.isPassive = true
            startFade(after: Self.firstPaintWait)
            startFadeOncePainted(tab)
        }
    }

    private func startFade(after seconds: TimeInterval) {
        let timeout = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.startFade() } }
        tabBlend?.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }

    private func startFadeOncePainted(_ tab: BrowserTabHandle) {
        guard let web = tab.contentView as? AereWebView else { return }
        // Something to read or answer, or no page coming: shown now, on whatever is there.
        tabBlend?.waiting = ObservationLoop { [weak self, weak web, weak tab] in
            guard let self, let web, let state = tab?.state else { return }
            if state.isCrashed || state.navigationFailure != nil || state.pendingPrompt != nil || state.httpAuthPrompt != nil {
                DispatchQueue.main.async { self.startFade(showing: web) }
            }
        }
        let painted: @MainActor () -> Void = { [weak self, weak web] in
            guard let self, self.startFade(showing: web) else { return }
            self.primaryPane.wakeCover?.end(fades: false)  // the old page did its work
            self.firstViewsPaintedInTime += 1
        }
        if web.hasCommittedPage {
            // Twice: WebKit tells the page that it is in a window only at the end of this turn, so the first update can be
            // one from before that.
            web.afterNextPresentationUpdate { [weak web] in web?.afterNextPresentationUpdate(painted) }
        } else if let tab = tab as? WebKitTab {
            // WebKit holds a new page's updates back until it has something to show.
            let notice = tab.notifyOnNextCommit { [weak web] in web?.afterNextPresentationUpdate(painted) }
            tabBlend?.cancelCommitNotice = { [weak tab] in tab?.cancelCommitNotice(notice) }
        }
    }

    /// Starts the fade (or lands a tab just opened) if `web` is still the page waiting to come in.
    @discardableResult
    private func startFade(showing web: WKWebView?) -> Bool {
        guard let web, let blend = tabBlend, blend.run == nil, blend.incoming?.contentView === web else { return false }
        startFade()
        return true
    }

    private func startFade() {
        guard var blend = tabBlend, blend.run == nil, let layer = primaryPane.layer else { return }
        blend.waiting?.cancel()
        blend.waiting = nil
        blend.timeout?.cancel()
        blend.timeout = nil
        blend.cancelCommitNotice?()
        blend.cancelCommitNotice = nil
        tabBlend = blend
        primaryPane.isPassive = false
        guard blend.fades else {
            freshTabsShownWithoutFade += 1
            endTabBlend()
            return
        }
        let run = AereMotion.start(.tabSwitch, plan: blend.plan,
                                   steps: [.init(layer: layer, keyPath: "opacity", from: Float(0), to: Float(1))]) { [weak self] in
            self?.endTabBlend()
        }
        // `start` can finish at once (a held clock the test already moved); the blend may already be gone.
        if tabBlend != nil { tabBlend?.run = run }
    }

    /// Lands a blend in flight: the new page fully shown, the old page's ghost gone.
    func finishTabBlend() {
        guard let blend = tabBlend else { return }
        if let run = blend.run { run.finish() } else { endTabBlend() }
    }

    /// (#489) The old page's web view left the ghost without the blend's say-so (its tab was closed or unloaded, it
    /// was dragged to another window, a Split View took it): nothing is left to fade over, so the new page lands.
    private func ghostLostSubview(_ view: NSView) {
        guard let blend = tabBlend, blend.outgoing === view, !blend.outgoingIsLeaving else { return }
        tabBlend?.outgoingIsLeaving = true
        finishTabBlend()
    }

    private func endTabBlend() {
        guard let blend = tabBlend else { return }
        tabBlend = nil
        blend.cover?.removeFromSuperview()
        // (2026-12-12) The leaving page is out of sight only now: the agent monitor may come back for it.
        defer { AgentMonitorController.shared.selectionDidChange() }
        blend.waiting?.cancel()
        blend.timeout?.cancel()
        blend.cancelCommitNotice?()
        primaryPane.isPassive = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        primaryPane.layer?.opacity = 1
        CATransaction.commit()
        if !blend.outgoingIsLeaving, blend.outgoing.superview === blendGhost {
            blend.outgoing.autoresizingMask = blend.outgoingMask
            if !keepReady(blend.outgoing) { blend.outgoing.removeFromSuperview() }
        }
        if blend.outgoingIsLeaving {
            // (#923) We are inside AppKit's removal of the leaving web view (`willRemoveSubview`): hiding the ghost now
            // leaves that view's `isHiddenOrHasHiddenAncestor` stale (true with no hidden ancestor), and WebKit keeps the
            // page's visibilityState "hidden" wherever it lands (closed mid-blend, other window, Split View, miniplayer).
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    if self?.tabBlend == nil { self?.blendGhost.isHidden = true }
                }
            }
        } else {
            blendGhost.isHidden = true
        }
        tabBlendsFinished += 1
    }

    // MARK: The page left last (going back to it)

    /// (Speed round 2, 2026-12-23) WebKit holds up the whole app for a page that comes back into a window until the page's
    /// process, slowed down while hidden, has drawn it: 50 ms and more on every other switch. A page that is only hidden
    /// has its picture still. So the page left last stays in the window for a while, hidden. One page per window; WebKit
    /// slows it down like any background tab.
    private(set) weak var keptPage: AereWebView?
    private var keptPageDrop: DispatchWorkItem?
    /// (Tests shorten it.)
    static var keptPageLife: TimeInterval = 60
    private lazy var keptHost: PassthroughView = {
        let host = PassthroughView()
        host.isHidden = true
        host.setAccessibilityHidden(true)
        host.onSubviewRemoved = { [weak self] view in
            (view as? AereWebView)?.isKeptReady = false
            guard let self, self.keptPage === view else { return }
            self.keptPage = nil
            self.keptPageDrop?.cancel()
            self.keptPageDrop = nil
        }
        clipView.addSubview(host, positioned: .below, relativeTo: nil)
        return host
    }()

    /// Keeps the page that just left the card. False: it leaves the window, as every page before it.
    private func keepReady(_ page: WKWebView) -> Bool {
        guard let page = page as? AereWebView, let tab = page.tab, !tab.isClosed, window != nil,
              page.pageWasInWindow, page.fullscreenState == .notInFullscreen,
              // An agent's page goes where its input and the monitor need it, a miniplayer's to the miniplayer.
              !tab.isAgentControlled, !tab.isHostedInMiniplayer,
              !isTransitioning, !hasSpacePush, !hasPagePopUp,
              AereAppController.shared.memoryPressure.level == .normal else { return false }
        dropKeptPage()
        // As when it leaves the window: no keyboard, no card of the page's.
        if let window, let focus = window.firstResponder as? NSView, focus.isDescendant(of: page) { window.makeFirstResponder(nil) }
        tab.webViewDidLoseFocus()
        keptHost.frame = primaryPane.frame
        page.isKeptReady = true
        keptPage = page
        keptHost.addSubview(page)
        let drop = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dropKeptPage() } }
        keptPageDrop = drop
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keptPageLife, execute: drop)
        // (#2343) Another window may show this tab without its page.
        AereAppController.shared.pageMayBeFree(tab)
        return true
    }

    /// A date picker, a field's suggestions, a colour or a "fill this in" bubble is open. WebKit closes a page's own only
    /// when the page leaves the window, so that page isn't kept (its picker stayed on screen over the next tab).
    private var hasPagePopUp: Bool {
        if NSColorPanel.sharedColorPanelExists, NSColorPanel.shared.isVisible { return true }
        let webKit = Bundle(for: WKWebView.self)
        return window?.attachedSheet != nil || window?.childWindows?.contains {
            Bundle(for: type(of: $0)) == webKit || String(describing: type(of: $0)).contains("Popover")
        } == true
    }

    /// The kept page leaves the window, like every other background tab's.
    func dropKeptPage() { keptPage?.removeFromSuperview() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // (Private lock) Out of the window with everything in it. Not in the middle of AppKit's own move (#923).
        guard window == nil, keptPage != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if self?.window == nil { self?.dropKeptPage() } }
        }
    }

    // MARK: Sidebar transition (smooth sidebar collapse #460-#469, page edge #500-#509)

    /// How many times a shown page pane (full card or Split View) changed its size (tests: one per animation frame).
    private(set) var contentFrameChangeCount = 0
    /// A collapse / expand is moving the card: the panes follow it every frame, the card's edge artwork waits.
    private(set) var isTransitioning = false
    /// Web views whose page background was set to the page's own colour for the move (and what it was before).
    private var backdropped: [WeakWebView] = []
    private struct WeakWebView { weak var web: WKWebView? }
    /// Tests: how many web views are painted over their page colour right now.
    var backdropCount: Int { backdropped.count }

    private func shownWebViews() -> [WKWebView] {
        if isShowingSplit { return splitView.panes.compactMap { $0.content.hostedWebView } }
        return primaryPane.hostedWebView.map { [$0] } ?? []
    }

    /// The card starts to move. The pages are NOT held, stretched or pictured: each frame the card's frame changes,
    /// the web view is resized with it (WebKit lays the page out for the new width as fast as it can). While it
    /// does, anything WebKit has not painted yet shows the page's own background colour, not the white of an empty
    /// view.
    func beginTransition() {
        finishTabBlend()
        endCardFade()
        dropKeptPage()
        landSplitMotion()
        isTransitioning = true
        // (#466, #635) The card's edge artwork is not redrawn on every frame of the movement: its strips keep their
        // pictures (corners at their drawn size, only the straight middles stretch) and are drawn once at the end.
        paintBackdrop()
    }

    private func paintBackdrop() {
        for web in shownWebViews() where !backdropped.contains(where: { $0.web === web }) {
            guard web.supportsPrivateBackground else { continue }
            // The true original is kept on the web view itself (#503): a second collapse starting before the
            // first one's restore ran must not take the page colour for the original.
            web.beginBackdrop()
            backdropped.append(WeakWebView(web: web))
        }
    }

    /// Ends a transition: the card is at its final frame, the panes follow it, the artwork is drawn again.
    func endTransition() {
        isTransitioning = false
        layoutCard()
        cardEdges.settle()
        outlineView.settle()
        // The page's own colour stays behind the view until WebKit has shown the final size.
        let held = backdropped
        backdropped = []
        for entry in held { entry.web?.endBackdrop() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cardEdges.redraw()
    }

    /// The checker shadow and the card face (drawn by `cardEdges` along the edges).
    private func drawCard(_ ctx: CGContext) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let shadow = CGPath(roundedRect: cardRect.offsetBy(dx: off, dy: off), cornerWidth: AereTheme.cornerRadius,
                            cornerHeight: AereTheme.cornerRadius, transform: nil)
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell)
        let card = CGPath(roundedRect: cardRect, cornerWidth: AereTheme.cornerRadius,
                          cornerHeight: AereTheme.cornerRadius, transform: nil)
        ctx.addPath(card)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
    }
}

// MARK: - One tab's page

/// Hosts one tab's live content view plus that tab's notices (crash card, navigation error, JS dialog,
/// permission prompt). Used full-card and for each Split View pane, so a dialog in one pane stays in it.
final class TabPaneView: FlippedView {
    /// (Ink Nudge) A pane of a browser window's page card (the full-card pane, Split View panes): Aere draws the back /
    /// forward swipe over it (`HistorySwipeController`), so WebKit's own is off for the web view it hosts. Every other
    /// host (Paper Plane, Peek, Web App windows, the Agent pane, the preview pane) keeps WebKit's swipe.
    private(set) var drawsOwnHistorySwipe = false

    static func cardPane() -> TabPaneView {
        let pane = TabPaneView()
        pane.drawsOwnHistorySwipe = true
        return pane
    }

    var onReloadAfterCrash: ((BrowserTabHandle) -> Void)?
    var onRetryNavigation: ((BrowserTabHandle) -> Void)?
    /// Shown when no tab is hosted (the start page; full-card pane only).
    var placeholder: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if hostedTab == nil, isActive { syncContent() }
        }
    }
    /// Makes `placeholder` when it is first needed (used once).
    var placeholderFactory: (() -> NSView)?

    /// (2026-12-17) The placeholder, made now if it wasn't yet, without showing it.
    func makePlaceholderIfNeeded() -> NSView? {
        if placeholder == nil, let make = placeholderFactory {
            placeholderFactory = nil
            let view = make()
            let wasActive = isActive
            isActive = false  // only make it: `placeholder`'s didSet would attach it
            placeholder = view
            isActive = wasActive
        }
        return placeholder
    }

    /// (#668) A pane that only shows its page (the Space slide's incoming page): clicks pass through it.
    var isPassive = false
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isPassive else { return nil }
        let hit = super.hitTest(point)
        // What shows is a picture of the page: a click on it isn't for the page behind.
        if wakeCover?.hasPicture == true, let web = hostedContent, hit?.isDescendant(of: web) == true { return self }
        return hit
    }

    /// (docs/features/smooth-transitions.md) Over the page of a tab that was asleep, until it has painted.
    private(set) var wakeCover: WakeCover?

    private(set) weak var hostedTab: BrowserTabHandle?
    /// The content view currently attached for `hostedTab` (a tab gets a new one after hibernation).
    private weak var hostedContent: NSView?
    private var noticeView: TabNoticeView?
    private var noticeKey: String?
    private var noticeFade: InkSettle?
    /// (M12c) "Save password?" banner of the hosted tab (above the page, below any notice).
    private(set) var passwordBanner: TabNoticeView?
    private var passwordBannerOfferID: UUID?
    /// (M12c) Saved logins under the focused login field.
    private(set) var suggestionsLayer: PasswordSuggestionsLayer?
    /// (M12f) "Save this address?" banner of the hosted tab (shown when no password banner is).
    private(set) var addressBanner: TabNoticeView?
    private var addressBannerOfferID: UUID?
    /// (M12f) Saved addresses under the focused address field.
    private(set) var addressSuggestionsLayer: AddressSuggestionsLayer?
    /// (M15a) "Reloaded in <profile>" banner of the hosted tab (shown when no save banner is).
    private(set) var profileBanner: TabNoticeView?
    private var profileBannerNoticeID: UUID?
    private var binding: ObservationLoop?
    /// (M18) The agent marking's attachment point while the hosted tab is agent-controlled.
    private(set) var agentSlot: AgentDecorationSlot?
    /// The hosted tab's web view, when it has one (not the start page, not an unloaded tab).
    var hostedWebView: WKWebView? { hostedContent as? WKWebView }
    /// False after `detachAll()` until the next `show(tab:)`: an inactive pane never grabs a web view back.
    private var isActive = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }

    func show(tab: BrowserTabHandle?) {
        isActive = true
        // (Also when it only takes the page back from another window.)
        (tab as? WebKitTab)?.linkPane = self
        if let tab, tab === hostedTab, tab.contentView === hostedContent, hostedContent?.superview === self { return }
        let sameTab = tab != nil && tab === hostedTab
        hostedTab = tab
        syncContent()
        if !sameTab { bindNotices(to: tab) }
    }

    /// (#2432) The tab was chosen here while its page was in full screen.
    private var waitsOutFullscreen = false

    /// (#2343) The pane shows `tab`, but its page was taken out and is in no view now (or WebKit put it back in the window it
    /// had before full screen, and this one was chosen since): `show(tab:)` puts it back.
    func isMissingPage(of tab: BrowserTabHandle) -> Bool {
        isActive && hostedTab === tab && tab.contentView.map { page in
            page.superview == nil || (page as? AereWebView)?.isKeptReady == true || (waitsOutFullscreen && page.superview !== self)
        } == true
    }

    /// Releases the hosted web view / start page and stops watching the tab.
    func detachAll() {
        isActive = false
        binding?.cancel()
        binding = nil
        clearNotices()
        wakeCover?.leavePane()
        if let hostedContent, hostedContent.superview === self { hostedContent.removeFromSuperview() }
        placeholder?.removeFromSuperview()
        removeStandIns()
        hostedContent = nil
        hostedTab = nil
    }

    /// Attaches the hosted tab's current content view (or the placeholder). An unloaded tab shows the plain
    /// card until `wake()` gives it a web view — the notices binding watches `isHibernated` and calls back.
    private func syncContent() {
        guard isActive else { return }
        if hostedTab == nil, placeholder == nil, let makePlaceholder = placeholderFactory {
            placeholderFactory = nil
            placeholder = makePlaceholder()  // its didSet attaches it (syncContent again)
            return
        }
        let content = hostedTab.map { $0.contentView } ?? placeholder
        guard content !== hostedContent || content?.superview !== self else { return }
        // (#2432) A page in full screen is in WebKit's own window: taking it out breaks the way back. Chosen here, it leaves
        // full screen first and comes when that is over (`AereAppController.pageMayBeFree`).
        let isElsewhere = content?.superview != nil && content?.superview !== self
            && (hostedTab as? WebKitTab)?.isInElementFullscreen == true
        if isElsewhere, content === hostedContent { return }
        wakeCover?.leavePane()
        if let hostedContent, hostedContent.superview === self { hostedContent.removeFromSuperview() }
        if hostedTab != nil { placeholder?.removeFromSuperview() }
        hostedContent = content
        removeStandIns()
        waitsOutFullscreen = isElsewhere
        if isElsewhere {
            (hostedTab as? WebKitTab)?.leaveElementFullscreen()
        } else if let content {
            attach(content)
        }
    }

    /// (#2432) While a page is in full screen WebKit leaves a picture of it here, above everything, and takes it away on the
    /// way back. A page that closed meanwhile may never come back, so the picture goes as soon as the pane shows something
    /// else: over the next page it hid the site and took every click. Told apart by whose it is: what else is here is Aere's
    /// own, or a web view (WebKit's docked Web Inspector).
    private func removeStandIns() {
        let aere = Bundle(for: TabPaneView.self)
        for view in subviews where view !== hostedContent && view !== placeholder && !(view is WKWebView)
            && Bundle(for: type(of: view)) != aere {
            view.removeFromSuperview()
        }
    }

    /// (Ink Nudge) A subview is about to leave the pane (the back / forward swipe ends at once when its page goes).
    var onContentWillLeave: ((NSView) -> Void)?

    /// (Ink Nudge) In the page card Aere draws the back / forward swipe (HistorySwipeController), not WebKit. Whoever puts the
    /// page here: after full screen WebKit does (#2432). Moving out of another card pane turned it on again just before.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if drawsOwnHistorySwipe { (subview as? WKWebView)?.allowsBackForwardNavigationGestures = false }
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        // Leaving a card pane: wherever the page goes next (Paper Plane, Peek, a miniplayer), WebKit's own back / forward
        // swipe is on again; a card pane it moves into turns it off (`didAddSubview`).
        if drawsOwnHistorySwipe { (subview as? WKWebView)?.allowsBackForwardNavigationGestures = true }
        onContentWillLeave?(subview)
    }

    private func attach(_ view: NSView) {
        view.layer?.transform = CATransform3DIdentity
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: noticeView)
        if let web = view as? AereWebView, let tab = hostedTab as? WebKitTab {
            wakeCover = WakeCover(over: web, of: tab, in: self) { [weak self] in self?.wakeCover = nil }
            // The page is there: a picture of it, taken for a sleep that didn't come, is old.
            if wakeCover == nil { SleepPictures.shared.drop(tab.id) }
        }
    }

    override func layout() {
        super.layout()
        for view in subviews { view.frame = bounds }
    }

    // MARK: Notices

    /// (Ink Pop) Notices are being rebound to another tab, or cleared with it: banners come and go without motion
    /// (only a notice that ends, or a new one, on the tab shown moves).
    private(set) var swapsBannersQuietly = false

    /// (Basics 2) Where the link under the pointer goes; made for the first one.
    private(set) var linkAddress: LinkAddressLayer?

    func pointer(on link: URL?) {
        if link != nil, linkAddress == nil {
            let layer = LinkAddressLayer()
            addAbovePage(layer)
            linkAddress = layer
        }
        linkAddress?.pointer(on: link)
    }

    private func clearNotices() {
        swapsBannersQuietly = true
        defer { swapsBannersQuietly = false }
        linkAddress?.pointer(on: nil)
        AgentDecorationSlot.sync(&agentSlot, surface: .card, in: self, tabID: nil, state: nil) { _ in }
        setNotice(nil, key: nil)
        setPasswordOffer(nil)
        setPasswordSuggestions(nil)
        setAddressOffer(nil)
        setAddressSuggestions(nil)
        setProfileNotice(nil, of: nil)
    }

    private func bindNotices(to tab: BrowserTabHandle?) {
        // The loop's first run (now, synchronously) shows the new tab's banners as they already were.
        swapsBannersQuietly = true
        defer { swapsBannersQuietly = false }
        binding?.cancel()
        binding = nil
        linkAddress?.removeFromSuperview()
        linkAddress = nil
        guard let tab else { return clearNotices() }
        binding = ObservationLoop { [weak self, weak tab] in
            guard let self, let tab else { return }
            let state = tab.state
            _ = state.isHibernated
            if tab === self.hostedTab { self.syncContent() }
            // (M18) Agent ring, caption, cursor and Take over / Give back: Agents/Sessions draws into this slot, above
            // the page and below notices.
            AgentDecorationSlot.sync(&self.agentSlot, surface: .card, in: self, tabID: tab.id,
                                     state: state.agentControl) { self.addAbovePage($0) }
            self.setPasswordOffer(state.passwordOffer)
            self.setPasswordSuggestions(state.passwordSuggestions)
            // (M12f) One banner at a time: an address offer waits while a password offer shows.
            self.setAddressOffer(state.passwordOffer == nil ? state.addressOffer : nil)
            // (M12f) A field both scripts claim (an e-mail field on a site with saved logins): the login card wins.
            self.setAddressSuggestions(state.passwordSuggestions == nil ? state.addressSuggestions : nil)
            // (M15a) The profile banner waits behind either save banner.
            self.setProfileNotice(state.passwordOffer == nil && state.addressOffer == nil ? state.profileMoveNotice : nil,
                                  of: tab)
            if let prompt = state.pendingPrompt {
                self.setNotice(.prompt(prompt), key: "prompt-\(prompt.id)")
            } else if let auth = state.httpAuthPrompt {
                // (Pages 2026-12-13) The site's sign-in sheet.
                self.setNotice(.httpAuth(auth), key: "auth-\(auth.id)")
            } else if state.isCrashed {
                self.setNotice(.crash, key: "crash")
            } else if let failure = state.navigationFailure {
                // (Pages 2026-12-13) A certificate failure's details arrive a moment later: the card is built again.
                self.setNotice(.failure(failure), key: "failure-\(failure.code)-\(failure.failingURL?.absoluteString ?? "")"
                               + (failure.certificate == nil ? "" : "-details"))
            } else {
                self.setNotice(nil, key: nil)
            }
        }
    }

    // MARK: Passwords (M12c)

    /// Adds a password view above the page but below a covering notice (dialogs and crash cards stay on top).
    private func addAbovePage(_ view: NSView) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        if let noticeView, noticeView.superview === self {
            addSubview(view, positioned: .below, relativeTo: noticeView)
        } else {
            addSubview(view)
        }
    }

    /// Replaces `banner` (shown for `shownID`) with `make(item)` when the item's id changed; nil removes it.
    private func swapBanner<Item>(_ item: Item?, id: UUID?, in banner: inout TabNoticeView?, shown shownID: inout UUID?,
                                  make: (Item) -> TabNoticeView) {
        if id == shownID, (item == nil) == (banner == nil) { return }
        banner?.leavesQuietly = swapsBannersQuietly
        banner?.removeFromSuperview()
        banner = nil
        shownID = id
        guard let item else { return }
        let view = make(item)
        view.entersQuietly = swapsBannersQuietly
        addAbovePage(view)
        banner = view
    }

    private func setPasswordOffer(_ offer: PasswordSaveOffer?) {
        swapBanner(offer, id: offer?.id, in: &passwordBanner, shown: &passwordBannerOfferID) { offer in
            let view = TabNoticeView(content: .init(
                identifier: "aere.passwordSavePrompt", title: offer.title, message: offer.message,
                messageIdentifier: "aere.passwordSaveMessage",
                primary: .init(title: offer.kind == .save ? "Save" : "Update", identifier: "aere.passwordSaveButton"),
                secondary: .init(title: "Not Now", identifier: "aere.passwordNotNowButton"),
                tertiary: .init(title: "Never for This Site", identifier: "aere.passwordNeverButton"),
                // (#186) A page can replace the offer (another submit) right under the pointer: presses in the banner's
                // first moments are ignored, as for the address banner (#176).
                coversPage: false, isBanner: true, guardsAnswers: true))
            view.setAccessibilityValue(offer.kind.rawValue)
            view.onPrimary = { [weak offer] _ in offer?.respond(.save) }
            view.onSecondary = { [weak offer] in offer?.respond(.notNow) }
            view.onTertiary = { [weak offer] in offer?.respond(.never) }
            return view
        }
    }

    private func setPasswordSuggestions(_ suggestions: PasswordSuggestions?) {
        place(suggestions, in: &suggestionsLayer) { layer, tab in
            layer.onChoose = { [weak tab] login, _ in tab?.choosePasswordSuggestion(login) }
            layer.onDismiss = { [weak tab] in tab?.dismissPasswordSuggestions() }
        }
    }

    /// Shows `suggestions` in `layer` (reused while it is over the same web view), or removes it for nil.
    private func place<Kind>(_ suggestions: Kind.Suggestions?, in layer: inout SuggestionsLayer<Kind>?,
                             configure: (SuggestionsLayer<Kind>, WebKitTab) -> Void) {
        guard let suggestions, let tab = hostedTab as? WebKitTab else {
            layer?.removeFromSuperview()
            layer = nil
            return
        }
        if let layer, layer.webView === tab.contentView {
            layer.update(suggestions)
            return
        }
        layer?.removeFromSuperview()
        let created = SuggestionsLayer<Kind>(suggestions: suggestions, webView: tab.contentView)
        configure(created, tab)
        addAbovePage(created)
        layer = created
    }

    // MARK: Reloaded in another profile (M15a)

    private func setProfileNotice(_ notice: ProfileMoveNotice?, of tab: BrowserTabHandle?) {
        swapBanner(notice, id: notice?.id, in: &profileBanner, shown: &profileBannerNoticeID) { notice in
            let view = TabNoticeView(content: .init(
                identifier: "aere.profileReloadNotice", title: notice.title, message: notice.message,
                messageIdentifier: "aere.profileReloadMessage",
                primary: .init(title: "OK", identifier: "aere.profileReloadNoticeDismiss"),
                coversPage: false, isBanner: true))
            view.setAccessibilityValue(notice.toProfile)
            view.onPrimary = { [weak tab] _ in tab?.state.profileMoveNotice = nil }
            return view
        }
    }

    // MARK: Addresses (M12f)

    private func setAddressOffer(_ offer: AddressSaveOffer?) {
        swapBanner(offer, id: offer?.id, in: &addressBanner, shown: &addressBannerOfferID) { offer in
            let view = TabNoticeView(content: .init(
                identifier: "aere.addressSavePrompt", title: offer.title, message: offer.message,
                messageIdentifier: "aere.addressSaveMessage",
                primary: .init(title: offer.kind == .save ? "Save" : "Update", identifier: "aere.addressSaveButton"),
                secondary: .init(title: "Not Now", identifier: "aere.addressNotNowButton"),
                // (M12f QA, #176) A page can replace the offer (a new submit) right under the pointer: presses in the
                // banner's first moments are ignored.
                coversPage: false, isBanner: true, guardsAnswers: true))
            view.setAccessibilityValue(offer.kind.rawValue)
            view.onPrimary = { [weak offer] _ in offer?.respond(.save) }
            view.onSecondary = { [weak offer] in offer?.respond(.notNow) }
            return view
        }
    }

    private func setAddressSuggestions(_ suggestions: AddressSuggestions?) {
        place(suggestions, in: &addressSuggestionsLayer) { layer, tab in
            layer.onChoose = { [weak tab] address, suggestions in tab?.chooseAddressSuggestion(address, from: suggestions) }
            layer.onDismiss = { [weak tab] in tab?.dismissAddressSuggestions() }
        }
    }

    private enum Notice {
        case prompt(TabPrompt)
        case httpAuth(HTTPAuthPrompt)
        case crash
        case failure(NavigationFailure)
    }

    private func setNotice(_ notice: Notice?, key: String?) {
        guard key != noticeKey else { return }
        noticeKey = key
        // With another tab the notice comes and goes with its page; on the same one it fades.
        noticeFade?.finish()
        let run = swapsBannersQuietly ? nil : InkSettle(in: self)
        let replaces = noticeView != nil
        if let old = noticeView, let run, notice == nil, let ghost = InkPicture(of: old)?.ghost(old.bounds, frame: old.frame) {
            addSubview(ghost, positioned: .below, relativeTo: old)
            run.leave(ghost)
            noticeFade = run
            run.start()
        }
        let hadFocus = noticeView.map { card in (window?.firstResponder as? NSView)?.isDescendant(of: card) == true } ?? false
        noticeView?.removeFromSuperview()
        noticeView = nil
        guard let notice else {
            // (Basics) The keyboard goes back to the page: else no key reaches it until a click.
            if hadFocus, let window, let page = hostedContent, page.window === window { window.makeFirstResponder(page) }
            return
        }

        let view: TabNoticeView
        switch notice {
        case .crash:
            view = TabNoticeView(content: .init(
                identifier: "aere.crashBanner", title: "This page crashed",
                message: "Its web process stopped — maybe it ran out of memory. Your other tabs are fine.",
                primary: .init(title: "Reload Page", identifier: "aere.crashReloadButton"),
                coversPage: true))
            view.onPrimary = { [weak self] _ in
                guard let self, let tab = self.hostedTab else { return }
                self.onReloadAfterCrash?(tab)
            }
        case .failure(let failure):
            // (Pages 2026-12-13) A bad certificate: "Show details" (issuer, expiry, the reason in plain words) and, under
            // it, the one way past the warning for this host and this certificate, never in an agent's tab nor
            // (Nightly 2026-12-15, SEC-W1) in a sign-in slip.
            let isAgentTab = hostedTab?.state.agentControl != nil
                || (hostedTab as? WebKitTab)?.refusesCertificateBypass == true
            let disclosure = failure.certificate.map { problem in
                TabNoticeView.DisclosureSpec(
                    show: .init(title: "Show details", identifier: "aere.certificateDetailsButton"),
                    hideTitle: "Hide details", text: problem.detailText, textIdentifier: "aere.certificateDetails",
                    // A withdrawn (revoked) certificate has no way past it, nor (Bundle fixes 2026-12-13) a site that
                    // asks to always be visited securely (HSTS; its details end with the line saying why).
                    action: isAgentTab || problem.reason == .revoked || problem.isStrictTransport
                        ? nil : .init(title: "Visit anyway (not safe)",
                                                     identifier: "aere.certificateVisitAnywayButton"))
            }
            view = TabNoticeView(content: .init(
                identifier: "aere.navigationErrorBanner", title: failure.title, message: failure.message,
                detail: failure.failingURL?.absoluteString,
                primary: .init(title: "Try Again", identifier: "aere.navigationErrorRetryButton"),
                coversPage: true, disclosure: disclosure))
            view.onPrimary = { [weak self] _ in
                guard let self, let tab = self.hostedTab else { return }
                self.onRetryNavigation?(tab)
            }
            view.onDisclosureAction = { [weak self] in
                (self?.hostedTab as? WebKitTab)?.visitDespiteCertificate()
            }
        case .httpAuth(let auth):
            view = TabNoticeView(content: .init(
                identifier: "aere.httpAuthSheet", title: auth.title, message: auth.message,
                messageIdentifier: "aere.httpAuthMessage",
                primary: .init(title: "Log In", identifier: "aere.httpAuthLogInButton"),
                secondary: .init(title: "Cancel", identifier: "aere.httpAuthCancelButton"),
                coversPage: false,
                warning: auth.warning, warningIdentifier: "aere.httpAuthWarning",
                note: auth.note, noteIdentifier: "aere.httpAuthFailedNote",
                credentials: .init(username: auth.username, password: auth.password,
                                   usernameIdentifier: "aere.httpAuthUsername", passwordIdentifier: "aere.httpAuthPassword",
                                   remember: auth.canRemember ? .init(title: "Remember in Passwords",
                                                                      identifier: "aere.httpAuthRemember") : nil,
                                   rememberByDefault: auth.rememberByDefault)))
            view.setAccessibilityValue(auth.displayHost)
            view.onCredentials = { [weak self, weak auth] username, password, remember in
                guard let auth else { return }
                let tab = self?.hostedTab as? WebKitTab
                if let tab { tab.answerHTTPAuth(auth, .logIn(username: username, password: password, remember: remember)) }
                else { auth.resolve(.logIn(username: username, password: password, remember: remember)) }
            }
            view.onSecondary = { [weak self, weak auth] in
                guard let auth else { return }
                if let tab = self?.hostedTab as? WebKitTab { tab.answerHTTPAuth(auth, .cancel) } else { auth.resolve(.cancel) }
            }
        case .prompt(let prompt):
            view = TabNoticeView(content: Self.content(for: prompt))
            view.onPrimary = { text in prompt.resolve(accepted: true, text: text, answered: true) }
            view.onSecondary = { prompt.resolve(accepted: false, answered: true) }
            view.onTertiary = { prompt.blockFurtherDialogs() }
        }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        noticeView = view
        if let run, !replaces {
            run.fadeIn(view)
            noticeFade = run
            run.start()
        }
        view.focusDefaultControl()
    }

    private static func content(for prompt: TabPrompt) -> TabNoticeView.Content {
        let block: TabNoticeView.ButtonSpec? = prompt.offersBlock
            ? .init(title: "Block Dialogs", identifier: "aere.jsDialogBlockButton") : nil
        switch prompt.kind {
        case .alert:
            return .init(identifier: "aere.jsDialogSheet", title: prompt.title, message: prompt.message,
                         messageIdentifier: "aere.jsDialogMessage",
                         primary: .init(title: "OK", identifier: "aere.jsDialogConfirmButton"), tertiary: block,
                         coversPage: false)
        case .confirm:
            return .init(identifier: "aere.jsDialogSheet", title: prompt.title, message: prompt.message,
                         messageIdentifier: "aere.jsDialogMessage",
                         primary: .init(title: "OK", identifier: "aere.jsDialogConfirmButton"),
                         secondary: .init(title: "Cancel", identifier: "aere.jsDialogCancelButton"), tertiary: block,
                         coversPage: false)
        case .textInput(let defaultText):
            return .init(identifier: "aere.jsDialogSheet", title: prompt.title, message: prompt.message,
                         messageIdentifier: "aere.jsDialogMessage", inputDefault: defaultText,
                         inputIdentifier: "aere.jsDialogPromptInput",
                         primary: .init(title: "OK", identifier: "aere.jsDialogConfirmButton"),
                         secondary: .init(title: "Cancel", identifier: "aere.jsDialogCancelButton"), tertiary: block,
                         coversPage: false)
        case .permission:
            // (Security audit 2026-12-12, EN-2) Guarded too: a page asks for the camera, microphone or location (or to
            // open another app) from its own key handler, so a Return the user meant for the page must not answer
            // "Allow" (which is remembered for the site), nor a click already on its way.
            return .init(identifier: "aere.permissionPrompt", title: prompt.title, message: prompt.message,
                         primary: .init(title: "Allow", identifier: "aere.permissionAllowButton"),
                         secondary: .init(title: "Don't Allow", identifier: "aere.permissionDenyButton"),
                         coversPage: false, guardsAnswers: true)
        case .notificationPermission:
            // (M12e) No Return / Esc answers and no focus taken, and clicks in the first moment are ignored: the page
            // asked during a click or key press, and the next press must not answer for the user.
            return .init(identifier: "aere.notificationPrompt", title: prompt.title, message: prompt.message,
                         messageIdentifier: "aere.notificationPromptMessage",
                         primary: .init(title: "Allow", identifier: "aere.notificationAllowButton"),
                         secondary: .init(title: "Don't Allow", identifier: "aere.notificationDenyButton"),
                         coversPage: false, guardsAnswers: true)
        case .beforeUnload:
            // (Pages 2026-12-13) Asked because of the person's own ⌘W / ⌘R / link: Return leaves, Escape stays.
            return .init(identifier: "aere.leavePagePrompt", title: prompt.title, message: prompt.message,
                         messageIdentifier: "aere.leavePageMessage",
                         primary: .init(title: "Leave", identifier: "aere.leavePageLeaveButton"),
                         secondary: .init(title: "Stay", identifier: "aere.leavePageStayButton"),
                         coversPage: false)
        case .formResubmission:
            // (#364) Guarded like the notification prompt: the Back / Reload press that caused it must not answer it.
            return .init(identifier: "aere.formResubmitPrompt", title: prompt.title, message: prompt.message,
                         messageIdentifier: "aere.formResubmitMessage",
                         primary: .init(title: "Resend", identifier: "aere.formResubmitResendButton"),
                         secondary: .init(title: "Cancel", identifier: "aere.formResubmitCancelButton"),
                         coversPage: false, guardsAnswers: true)
        }
    }
}

/// The card's hand-drawn ink outline, drawn above the page so it can wobble over the web view's edge.
/// (M17 pass 2) The page card's inside: the card face as the layer's colour (no bitmap), clipping the page to the
/// card's rounded corners. `draw(_:)` paints the same face for `cacheDisplay` (snapshots); on screen `updateLayer` is
/// used instead.
private final class CardClipView: ScribbleDrawnView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = AereTheme.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    private var face: NSColor { AereTheme.Swatch.card.resolved(dark: AereTheme.Swatch.isDark(effectiveAppearance)) }

    override func updateLayer() {
        layer?.backgroundColor = face.cgColor
    }

    /// Only `cacheDisplay` (snapshots) gets here; it ignores the layer's rounded mask, so the face is rounded here.
    override func draw(_ dirtyRect: NSRect) {
        face.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: AereTheme.cornerRadius, yRadius: AereTheme.cornerRadius).fill()
    }
}

/// The page card's rough outline, drawn in strips along the edges (M17 pass 2: no page-sized bitmap).
private final class CardOutlineView: NSView {
    private var strips: EdgeStripsView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The rough outline wobbles and overshoots a few points past the bounds (up to ~5 pt at the closing stroke).
        let strips = EdgeStripsView(depth: AereTheme.cornerRadius + AereTheme.shadowOffset + 8, outset: 8,
                                       cornerExtent: Self.cornerExtent) { [weak self] ctx, _, _ in
            self?.drawOutline(ctx)
        }
        strips.frame = bounds
        addSubview(strips)
        self.strips = strips
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Everything size-dependent in the (anchored) outline, as measured from a corner: the radius, the closing
    /// overlap (at most ~28 pt) and the second pass (at most ~116 pt along its side, where it ends).
    static let cornerExtent: CGFloat = 120

    /// Draws a size change that is waiting (a transition or live resize ended).
    func settle() { strips?.settle() }

    private func drawOutline(_ ctx: CGContext) {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let card = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off).insetBy(dx: 0.8, dy: 0.8)
        ctx.addPath(ScribblePen.roughRoundedRect(card, radius: AereTheme.cornerRadius, seed: AereTheme.seed(for: "page"),
                                                 wobble: 0.6, outline: true, anchored: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        strips?.redraw()
    }
}

/// A plain view that takes no clicks (the tab-switch ghost).
final class PassthroughView: FlippedView {
    /// Called as a subview is about to leave (the tab-switch ghost watches for its old page leaving).
    var onSubviewRemoved: ((NSView) -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        onSubviewRemoved?(subview)
    }
}


extension WKWebView {
    private static let backgroundSetter = Selector(("_setBackgroundColor:"))
    private static let presentationSelector = Selector(("_doAfterNextPresentationUpdate:"))

    /// Private API (guarded): the colour WebKit shows behind a page where nothing is painted yet.
    var supportsPrivateBackground: Bool { responds(to: Selector(("_backgroundColor"))) && responds(to: Self.backgroundSetter) }
    var privateBackground: NSColor? { value(forKey: "_backgroundColor") as? NSColor }
    func setPrivateBackground(_ color: NSColor?) {
        guard supportsPrivateBackground else { return }
        perform(Self.backgroundSetter, with: color)
    }

    private static var backdropKey = 0
    private final class Backdrop {
        var original: NSColor?
        /// Bumped by every begin / end: a restore only runs for the end that scheduled it.
        var token = 0
        var holds = 0
    }
    private var backdrop: Backdrop? { objc_getAssociatedObject(self, &Self.backdropKey) as? Backdrop }

    /// True while a page colour is set for a move or a restore is still pending (tests).
    var hasBackdrop: Bool { backdrop != nil }

    /// The colour behind the page when nothing moves: while the page's own is painted for a move, the one that comes back.
    var restingBackground: NSColor? {
        get { backdrop?.original ?? privateBackground }
        set { if let backdrop { backdrop.original = newValue } else { setPrivateBackground(newValue) } }
    }

    /// Paints the page's own colour behind the view. The colour that was there before is kept once: overlapping
    /// begin / end pairs (a second collapse before the first restore ran) never take the page colour for it.
    func beginBackdrop(fallback: NSColor? = nil) {
        guard supportsPrivateBackground else { return }
        let record: Backdrop
        if let existing = backdrop { record = existing } else {
            record = Backdrop()
            record.original = privateBackground
            objc_setAssociatedObject(self, &Self.backdropKey, record, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        record.holds += 1
        record.token += 1
        setPrivateBackground(fallback ?? underPageBackgroundColor)
    }

    /// Gives the original colour back after the next presentation update, or after 0.5 s at the latest (a web view
    /// that left its window or whose process died never reports one).
    func endBackdrop() {
        guard let record = backdrop else { return }
        record.holds = max(0, record.holds - 1)
        record.token += 1
        let token = record.token
        let restore: @MainActor () -> Void = { [weak self] in
            guard let self, let record = self.backdrop, record.token == token, record.holds == 0 else { return }
            self.setPrivateBackground(record.original)
            objc_setAssociatedObject(self, &Self.backdropKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        afterNextPresentationUpdate(restore)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { restore() } }
    }

    /// Runs `block` once the web process's next commit is on screen; at once when WebKit has no such hook.
    func afterNextPresentationUpdate(_ block: @escaping @MainActor () -> Void) {
        guard responds(to: Self.presentationSelector) else { block(); return }
        let wrapped: @convention(block) () -> Void = { MainActor.assumeIsolated { block() } }
        perform(Self.presentationSelector, with: wrapped)
    }
}
