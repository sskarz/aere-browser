//
//  SpaceSlide.swift
//  Aere Browser
//
//  (#470) The motion between two Spaces, for a two-finger swipe over the sidebar and for a click on a Space dot or a
//  Command Bar "Switch to Space". One progress value p (-1…1; positive = the next Space, negative = the previous one)
//  drives everything:
//    • the sidebar's contents sit at -p × width (following Zen's damped ~1:3 preview curve while dragging);
//    • the target Space's own sidebar (a second `SidebarView` laid out with that Space's rows, favorites and dots,
//      without a background) sits beside them, at (1 - |p|) × width from the edge it comes in from;
//    • the target's look (paper, theme face or colour blend) is laid over the sidebar's background and the bezel's
//      ring as `SpaceLookOverlayView`s whose opacity is |p| (Core Animation composites it; nothing is redrawn).
//  While the fingers are down p follows Zen's damped ~1:3 curve (and both sidebar and page card shift by that damped
//  amount). Letting go animates p from where it is to ±1 over fixed 0.25 s on commit (Zen `switch-animation-duration`),
//  or smoothly springs back to 0 on cancel, on the display's refresh rate (`CADisplayLink`). The switch itself
//  (`performSwitch`) happens when p reaches ±1, so a slide never reloads a web view and the page card changes with
//  the sidebar's last frame.
//  (Tabs on top) The tabs' line moves by a sidebar's width and the two Spaces' tabs pass into each other as they go; the
//  first line, the same in every Space, stays.
//
//  Gates: Reduce Motion, a window that isn't on screen, and the XCTest host (unless `animationOverride` is set) land
//  at once. A new gesture, an immediate switch, an overlay opening, a resize or the window closing end a slide in
//  flight without leaving an offset, a preview, an overlay or a display link behind.
//

import AppKit
import Foundation
import QuartzCore

@MainActor
final class SpaceSlideController: NSObject {
    /// Tests: the duration of a full slide (0 → 1) under the XCTest host. Unset = slides land at once there
    /// unless `animatesUnderTests` is enabled.
    static var animationOverride: TimeInterval?
    /// Tests: run real durations (including `commitSwitchSeconds` = 0.25 s) under the XCTest host when `animationOverride` is nil.
    static var animatesUnderTests = false
    /// Tests: the clock only moves when `advance(toFraction:)` is called.
    static var holdsClock = false
    /// The duration of a click / command slide, and the range of a cancel spring-back after a gesture.
    static let slideSeconds: TimeInterval = AereMotion.Timing.spaceSlide
    /// Fixed duration for a committed swipe switch animation (Zen `zen.workspaces.switch-animation-duration = 250`).
    static let commitSwitchSeconds: TimeInterval = 0.25
    /// (2026-12-17) How long a click slide waits before moving when its target's video came back from the miniplayer at
    /// the claim: two 60 Hz frames and a little, for WebKit to draw the video in its page.
    static let videoReturnHold: TimeInterval = 0.04
    static func commitDuration() -> TimeInterval { commitSwitchSeconds }
    static let settleBase: TimeInterval = AereMotion.Timing.spaceSettleBase
    static let settleRange: TimeInterval = AereMotion.Timing.spaceSettleRange

    enum Mode: Equatable { case idle, dragging, settling }

    private struct Animation {
        let from: CGFloat
        let to: CGFloat
        let duration: TimeInterval
        let commits: Bool
        let generation: Int
        var startTime: CFTimeInterval?
        var fraction: CGFloat = 0
        /// Fast start (the fingers' speed carries on), settling softly (`AereMotion.Curve.fastStart`).
        var eased: CGFloat { CGFloat(AereMotion.Curve.fastStart.value(at: Double(fraction))) }
        var value: CGFloat { from + (to - from) * eased }
    }

    weak var owner: BrowserWindowController?
    /// Hook: a slide (swipe, click or command) is heading for this Space; called each time its preview is built,
    /// before anything is shown. Never called for the rubber band (no Space that way).
    var onTargetChosen: ((UUID) -> Void)?
    private(set) var mode = Mode.idle
    /// The signed progress shown now.
    private(set) var progress: CGFloat = 0
    /// The Space the slide is going to (nil with no Space that way: the rubber band).
    private(set) var targetSpaceID: UUID?
    private var direction = 0
    /// The Space the window was on when the slide began (a Space deleted under the slide ends it).
    private var originSpaceID: UUID?
    private var animation: Animation?
    /// (Round 3) How the card's push follows a settle: the card goes from `c0` (where the fingers left it) to `c1`
    /// (0 or 1) on the same eased fraction as the sidebar's progress, so both arrive in the same frame. (QA: keyed by the
    /// animation's fraction, not by the sidebar's progress, which can already be at its end while the card is not.)
    private var cardMap: (c0: CGFloat, c1: CGFloat)?
    /// (Round 3 QA) The card's push progress as last shown while the fingers held it (it can be past the sidebar's share).
    private var shownCardProgress: CGFloat = 0
    private var link: CADisplayLink?
    private var generation = 0
    private var canvasSize = CGSize.zero

    private(set) var preview: SidebarView?
    /// (2026-12-17) A slide's visuals came down in this run-loop turn (landed, aborted, retargeted): its layout isn't
    /// done until this turn's end, so nothing may be committed early (`hideMiniplayerBeforeSlide`).
    private var visualsEndedThisTurn = false
    /// The selection the preview shows (its chrome follows that item's page).
    private var previewSelection: UUID?
    private var previewClip: NSView?
    private var sidebarOverlay: SpaceLookOverlayView?
    private var bezelOverlay: SpaceLookOverlayView?

    /// (Claim cost) Previews built ahead of the gesture for the Space on each side (-1 / +1), detached from the
    /// window, with their look overlays; `SpacePreviewPreparation.swift`.
    var prepared: [Int: PreparedSpacePreview] = [:]
    var prepareWork: DispatchWorkItem?

    // Tests and diagnostics.
    /// Previews built ahead of a gesture, and slides whose preview came from that stock (the rest were built at the claim).
    private(set) var previewsPrepared = 0
    private(set) var preparedUsed = 0
    /// Where the last `buildPreview` spent its time (seconds): inputs + validation, making the views (0 when prepared),
    /// putting them in the window, waking / attaching the target's page.
    private(set) var lastBuild = BuildBreakdown()
    struct BuildBreakdown { var inputs = 0.0, make = 0.0, chrome = 0.0, attach = 0.0, page = 0.0, usedPrepared = false }
    private(set) var startedCount = 0
    private(set) var completedCount = 0
    private(set) var cancelledCount = 0
    private(set) var instantCount = 0
    private(set) var frameCount = 0
    private(set) var previewsBuilt = 0
    /// Pinned + Today rows the last preview built (tests: a long list builds only what the viewport can show).
    private(set) var previewRowCount = 0
    /// Seconds the last `apply` took (the per-frame step), for the M17 metric.
    private(set) var lastStepSeconds: TimeInterval = 0
    /// Duration (seconds) of the last settle/commit animation started (0 when landed immediately).
    private(set) var lastAnimationDuration: TimeInterval = 0
    var hasClock: Bool { link != nil }
    var isActive: Bool { mode != .idle }
    /// The blend's opacity now (0 = this Space's look, 1 = the target's).
    var blendAlpha: CGFloat { sidebarOverlay?.alphaValue ?? 0 }
    var overlayDrawCounts: (sidebar: Int, bezel: Int) { (sidebarOverlay?.drawCount ?? 0, bezelOverlay?.drawCount ?? 0) }

    init(window owner: BrowserWindowController) {
        self.owner = owner
        super.init()
    }

    var root: BrowserRootView? { owner?.rootView }

    // MARK: Gate

    /// How long a full slide takes now; nil = land at once.
    private func fullDuration() -> TimeInterval? {
        if AereTheme.reduceMotion { return nil }
        guard let window = root?.window, window.isVisible, !window.isMiniaturized else { return nil }
        if let override = Self.animationOverride { return override > 0 ? override : nil }
        if AereLaunchOptions.current.isXCTestHost { return Self.animatesUnderTests ? 1 : nil }
        return window.occlusionState.contains(.visible) ? 1 : nil
    }

    // MARK: Following the fingers

    /// The tracker's progress (rubber-banded when no Space is that way).
    func drag(_ p: CGFloat) {
        // A settle in flight ends first (a new gesture starts from rest).
        if mode == .settling { finishNow() }
        if mode == .idle { originSpaceID = owner?.currentSpaceID }
        mode = .dragging
        setProgress(p)
    }

    private func setProgress(_ p: CGFloat) {
        guard let owner, root != nil else { return }
        progress = p
        if p != 0 {
            let wanted = p > 0 ? 1 : -1
            if wanted != direction || (targetSpaceID == nil && owner.swipeTarget(wanted) != nil) { retarget(wanted) }
        }
        apply()
    }

    /// Builds the preview for the Space `direction` away (nothing with no Space there).
    private func retarget(_ wanted: Int) {
        // (Round 3) With two Spaces the other side leads to the same Space: it comes in from the other edge, nothing
        // is rebuilt or reloaded.
        if let space = owner?.swipeTarget(wanted), space.id == targetSpaceID, preview != nil {
            direction = wanted
            root?.container.flipSpacePush(direction: wanted)
            return
        }
        tearDownVisuals()
        owner?.settleVideoAfterCancelledPush()  // the other side: a video brought back for this one is out of sight
        direction = wanted
        guard let space = owner?.swipeTarget(wanted) else { return }
        buildPreview(for: space)
    }

    // MARK: Click / command

    /// Slides to `id` (any Space, near or far); false = the caller switches at once (animations are off).
    func start(to id: UUID) -> Bool {
        guard let owner, owner.workspace.space(id) != nil, fullDuration() != nil else { return false }
        let spaces = owner.workspace.visibleSpaces
        guard let from = spaces.firstIndex(where: { $0.id == owner.currentSpaceID }),
              let to = spaces.firstIndex(where: { $0.id == id }), from != to else { return false }
        abort()
        originSpaceID = owner.currentSpaceID
        direction = to > from ? 1 : -1
        buildPreview(for: spaces[to])
        guard preview != nil else { return false }
        startedCount += 1
        progress = 0
        apply()
        settle(to: CGFloat(direction), commits: true, velocity: 0, fixedFull: true)
        return true
    }

    // MARK: Letting go

    /// The tracker ended a gesture.
    func release(_ outcome: SpaceSwipeTracker.Outcome) {
        guard mode == .dragging else { return }
        let velocity = owner?.spaceSwipe.releaseVelocity ?? 0
        switch outcome {
        case .next, .previous:
            let wanted = outcome == .next ? 1 : -1
            if wanted != direction || preview == nil { retarget(wanted) }
            if progress * CGFloat(wanted) < 0 {
                let rp = owner?.spaceSwipe.releaseProgress ?? 0
                progress = rp * CGFloat(wanted) > 0 ? rp : 0
                apply()
            }
            guard preview != nil else { abort(); return }
            startedCount += 1
            settle(to: CGFloat(wanted), commits: true, velocity: velocity, fixedFull: false)
        case .cancelled:
            if progress == 0 { abort(); return }
            settle(to: 0, commits: false, velocity: velocity, fixedFull: false)
        }
    }

    /// (#513) How long a settle after a gesture takes: `settleBase + settleRange × remaining`, shortened so the curve's
    /// start matches the release speed, never below `spaceSettleFloor`. Finite for any input (a curve with
    /// `initialSlope == .infinity`, a zero distance, NaN or infinite speeds).
    static func settleDuration(remaining: CGFloat, velocityToward toward: CGFloat,
                               curve: AereMotion.Curve = .fastStart) -> TimeInterval {
        let remaining = remaining.isFinite ? max(0, Double(remaining)) : 1
        var duration = settleBase + settleRange * remaining
        let speed = Double(toward)
        if speed > 0.5 {
            var matched = curve.initialSlope * remaining / speed
            if matched.isNaN { matched = 0 }
            duration = min(duration, max(AereMotion.Timing.spaceSettleFloor, matched))
        }
        return duration
    }

    private func settle(to target: CGFloat, commits: Bool, velocity: CGFloat, fixedFull: Bool) {
        guard let full = fullDuration() else {
            lastAnimationDuration = 0
            instantCount += 1
            land(commits: commits)
            return
        }
        // The card and sidebar settle together from where the damped drag left them (`cardFrom`, `progress`) to
        // `goal` (1 on commit, 0 on cancel).
        let goal = min(1, abs(target))
        let cardFrom = max(shownCardProgress, cardProgress(forSidebar: min(1, abs(progress))))
        let hasPush = root?.container.hasSpacePush == true
        let remaining = max(abs(target - progress), hasPush ? abs(goal - cardFrom) : 0)
        guard remaining > 0.002 else {
            lastAnimationDuration = 0
            land(commits: commits)
            return
        }
        var duration: TimeInterval
        if fixedFull {
            duration = (Self.animationOverride != nil ? full : Self.slideSeconds) * Double(remaining)
        } else if commits {
            duration = Self.animationOverride != nil ? full : Self.commitSwitchSeconds
        } else if Self.animationOverride != nil {
            duration = full * Double(max(0.2, remaining))
        } else {
            // Smooth spring-back toward 0 on cancel, respecting release velocity.
            let toward = (target - progress) >= 0 ? velocity : -velocity
            duration = Self.settleDuration(remaining: remaining, velocityToward: toward)
        }
        // (2026-12-17) Fingers may have held the preview a while (the page became Reader-ready, a video paused): its
        // chrome is brought up to date before it lands. Only what differs changes.
        if commits, let owner, let root, let preview, let id = targetSpaceID, let space = owner.workspace.space(id) {
            preview.applyChrome(owner.sidebarChrome(for: space, selected: previewSelection), updateCardLike: root.sidebar.updateCard)
            Self.hideFromAccessibility(preview.extensionsToolbar)
            preview.layoutSubtreeIfNeeded()
        }
        let clampedDuration = max(0.05, duration)
        lastAnimationDuration = clampedDuration
        generation += 1
        mode = .settling
        cardMap = (cardFrom, goal)
        // (2026-12-17, no pop-in) A click slide that just brought its target's video back from the miniplayer starts
        // moving `videoReturnHold` later: WebKit draws the returned video a frame or two after the claim, so the card's
        // first visible frame already has it (the card is fully out of sight until it moves).
        let hold = fixedFull && commits && owner?.videoPushTarget.isEmpty == false ? Self.videoReturnHold : 0
        animation = Animation(from: progress, to: target, duration: clampedDuration, commits: commits,
                              generation: generation, startTime: CACurrentMediaTime() + hold)
        if Self.holdsClock { return }
        guard let root else { land(commits: commits); return }
        let link = root.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        // The link may never tick (an occluded window): the slide still ends on time.
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + hold + animation!.duration + AereMotion.Timing.safetyMargin) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animation?.generation == generation else { return }
                self.finishNow()
            }
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let current = animation, let start = current.startTime else { return }
        step(to: max(0, CGFloat((CACurrentMediaTime() - start) / current.duration)))
    }

    /// Tests: moves the held clock (0…1 of the running animation); 1 lands it.
    func advance(toFraction fraction: CGFloat) { step(to: max(0, fraction)) }

    private func step(to fraction: CGFloat) {
        guard var current = animation else { return }
        if fraction >= 1 {
            land(commits: current.commits)
            return
        }
        current.fraction = fraction
        animation = current
        frameCount += 1
        progress = current.value
        apply()
    }

    // MARK: Ending

    /// (#480) The workspace changed under a slide: a Space it started on or goes to was deleted, so its picture is of
    /// something that no longer exists and landing would switch to nothing. It ends without switching.
    func workspaceChanged() {
        guard mode != .idle, let owner else { return }
        let originGone = originSpaceID.map { owner.workspace.space($0) == nil } ?? false
        let targetGone = targetSpaceID.map { owner.workspace.space($0) == nil } ?? false
        guard originGone || targetGone else { return }
        owner.spaceSwipe.cancelIfTracking()
        abort()
    }

    /// Ends whatever is moving at its destination: a slide that was going to switch switches, a spring back lands
    /// at rest; a gesture the fingers still hold ends without switching.
    func finishNow() {
        switch mode {
        case .idle: return
        case .settling:
            if let animation { land(commits: animation.commits) } else { abort() }
        case .dragging: abort()
        }
    }

    /// Ends everything without switching (the window is closing, or a switch to somewhere else is happening).
    func abort() {
        guard mode != .idle || preview != nil || progress != 0 else { return }
        stopClock()
        animation = nil
        let had = mode != .idle
        let hadPreview = preview != nil
        tearDownVisuals()
        owner?.settleVideoAfterCancelledPush()
        owner?.projectPageCapturedAtClaim = nil
        defer { if hadPreview { schedulePreviewPreparation() } }
        progress = 0
        direction = 0
        originSpaceID = nil
        mode = .idle
        if had { cancelledCount += 1 }
    }

    private func land(commits: Bool) {
        let id = targetSpaceID
        let blended = sidebarOverlay != nil
        stopClock()
        animation = nil
        let pageShown = commits && root?.container.hasSpacePush == true
        tearDownVisuals(endsPagePreview: !pageShown)
        progress = 0
        direction = 0
        originSpaceID = nil
        mode = .idle
        if commits, let id, let owner {
            completedCount += 1
            // The colour already blended all the way: the switch must not fade back from the old look.
            owner.rootView.suppressNextSpaceLookFade = blended
            // (#660) The live page was already blended in: it moves from the preview into the card in this turn.
            owner.rootView.container.suppressNextTabBlend = pageShown
            let cameBare = owner.rootView.container.spacePreviewBorrowed == nil
            // The target covers the card and what left is back behind it before the page moves in.
            owner.rootView.container.coverCardForLanding()
            owner.videoPushTarget = []  // the landing's own update decides from here
            owner.performSwitch(to: id)
            // (2026-12-17) A project's page comes up now, under the picture of it that slid in.
            owner.showAgentsPageNow()
            if owner.hasAgentPaneController, let pane = owner.agentPaneController.view, pane.window != nil {
                (pane.superview ?? pane).layoutSubtreeIfNeeded()
                pane.cue.arrive()
            }
            owner.rootView.container.suppressNextTabBlend = false
            owner.rootView.container.endSpacePreview()
            if cameBare, owner.showsProjectDesk { owner.rootView.container.fadeInContent() }
            owner.rootView.suppressNextSpaceLookFade = false
        } else {
            root?.container.endSpacePreview()
            owner?.projectPageCapturedAtClaim = nil  // the page stays: a later switch pictures it as it is then
            owner?.settleVideoAfterCancelledPush()
            cancelledCount += 1
            // (Claim cost) The stock this slide used is gone: the next swipe finds a new one.
            schedulePreviewPreparation()
        }
    }

    private func stopClock() {
        link?.invalidate()
        link = nil
    }

    // MARK: Pictures

    /// The sidebar of `space`, without a background, beside the real one; its look over the real background and ring.
    /// Taken from the stock built ahead of the gesture when it is still exactly what a fresh build would give.
    private func buildPreview(for space: Space) {
        guard let owner, let root else { return }
        var breakdown = BuildBreakdown()
        var mark = CACurrentMediaTime()
        func lap(_ into: inout Double) { let now = CACurrentMediaTime(); into += now - mark; mark = now }

        guard let inputs = previewInputs(for: space) else { return }
        // (2026-12-17) Before anything of the slide is built; committed at once only when no slide came down this turn.
        owner.hideMiniplayerBeforeSlide(to: space, commitsNow: !visualsEndedThisTurn)
        lap(&breakdown.inputs)
        let made: PreparedSpacePreview
        if let ready = takePrepared(for: space, matching: inputs.key) {
            made = ready
            breakdown.usedPrepared = true
            preparedUsed += 1
        } else {
            made = makePreview(for: space, inputs: inputs)
            lap(&breakdown.make)
        }
        mark = CACurrentMediaTime()
        // (2026-12-17) The chrome the real sidebar will show there (the Group Tabs mark, the mini-player, the pill's glyphs,
        // the extension buttons…), laid out while the preview is still hidden: nothing pops in when the slide lands. Put on
        // here, not in the stock: a hidden stock would keep the mini-player's clock running for nothing.
        previewSelection = inputs.selected
        made.ghost.applyChrome(owner.sidebarChrome(for: space, selected: inputs.selected), updateCardLike: root.sidebar.updateCard)
        // (#481) Extension buttons made just now carry the real ids: hidden like the rest of the preview.
        Self.hideFromAccessibility(made.ghost.extensionsToolbar)
        made.ghost.layoutSubtreeIfNeeded()
        lap(&breakdown.chrome)

        targetSpaceID = space.id
        onTargetChosen?(space.id)
        canvasSize = root.bounds.size
        previewRowCount = made.rowCount
        // The stock's views are already in the window (hidden, put there when it was built: moving a few hundred
        // views into a window is most of what attaching costs), so showing it is only this:
        placeAboveSidebar(made.clip)
        made.clip.frame = root.sidebar.frame
        // (Round 3) A stock built while the floating sidebar was hidden (or before it changed side) is realigned to
        // where the sidebar is now instead of being rebuilt: the key holds no position.
        made.sidebarOverlay.frame = root.sidebar.lookBounds
        made.sidebarOverlay.realign(canvas: root.sidebar.convert(root.bounds, from: root), phase: root.sidebar.frame.origin)
        made.clip.isHidden = false
        // (2026-12-18) A floating sidebar's card: the preview and the look over the sidebar stay inside its outline.
        made.clip.setFloatingMask(root.sidebar.isFloating)
        root.sidebar.setSlideClipping(true)
        root.sidebar.setLookOverlay(made.sidebarOverlay)
        root.bezel.setLookOverlay(made.ringOverlay)
        preview = made.ghost
        previewClip = made.clip
        sidebarOverlay = made.sidebarOverlay
        bezelOverlay = made.ringOverlay
        root.onLayoutPass = { [weak self] in self?.layoutPassEnded() }
        lap(&breakdown.attach)
        // (#660) The target's live page goes in the card too, ready (woken and painting) by the time the slide lands.
        owner.beginSpacePagePreview(for: space, direction: direction)
        lap(&breakdown.page)
        lastBuild = breakdown
    }

    /// Everything a preview of `space` is built from; two previews with equal keys are identical.
    func previewInputs(for space: Space) -> (key: PreviewKey, content: SidebarContent, selected: UUID?)? {
        guard let owner, let root, root.sidebar.bounds.width > 0 else { return nil }
        let sidebar = root.sidebar
        var content = owner.sidebarContent(for: space)
        let selected = space.selectedItemID.flatMap { id in
            owner.workspace.items[id].flatMap { $0.isSelectable && owner.workspace.isItem($0, visibleIn: space) ? id : nil }
        } ?? owner.workspace.todayTree(in: space).first { $0.item.isSelectable }?.item.id  // as `WindowTabs.firstSelection`
            ?? owner.workspace.todayItems(in: space).first?.id
        content.selectedID = selected
        // (2026-12-17, no pop-in) The target's Split View marks its panes' rows (as `reloadSidebar` does).
        content.splitIDs = selected.flatMap { owner.workspace.splitGroup(containing: $0) }
            .flatMap { $0.spaceID == space.id ? Set($0.itemIDs) : nil } ?? []
        // (On top the number of tabs is on the line itself: all of them.)
        if !sidebar.isAcross { content = Self.visiblePart(of: content, height: sidebar.bounds.height) }
        let selectedTab = selected.flatMap { owner.workspace.items[$0] }.flatMap { owner.workspace.tab(for: $0) }
        let key = PreviewKey(
            spaceID: space.id, name: space.name, look: SpaceLook(theme: space.theme, color: space.color),
            appearance: space.color?.appearanceName, content: content.previewSignature,
            selectedTab: selectedTab.map(ObjectIdentifier.init), sidebarBounds: sidebar.bounds.size,
            isAcross: sidebar.isAcross, headerInset: sidebar.headerInset, showsEaselButton: sidebar.showsEaselButton,
            canvas: root.bounds.size, bezelOrigin: root.bezel.frame.origin, bezelSize: root.bezel.bounds.size,
            bezelThickness: root.bezel.thickness, systemDark: AereTheme.Swatch.isDark(root.effectiveAppearance))
        return (key, content, selected)
    }

    /// Builds a preview of `space` without putting it in the window: the sidebar of the Space (laid out), the look
    /// over the sidebar's background and the one over the bezel's ring (both start transparent).
    func makePreview(for space: Space, inputs: (key: PreviewKey, content: SidebarContent, selected: UUID?)) -> PreparedSpacePreview {
        guard let owner, let root else { fatalError("a preview needs its window") }
        let sidebar = root.sidebar
        previewsBuilt += 1
        let clip = SlideClipView(frame: sidebar.frame)
        clip.isHidden = true
        root.addSubview(clip, positioned: .above, relativeTo: sidebar)
        let ghost = SidebarView(frame: NSRect(origin: .zero, size: sidebar.bounds.size))
        ghost.drawsBackdrop = false
        if sidebar.isAcross {
            ghost.isAcross = true
            ghost.isFloating = sidebar.isFloating
            ghost.acrossHeader = sidebar.acrossHeader
            for part in ghost.top.commonParts { part.alphaValue = 0 }
            // (Its page would bring its own tools over the address, which stays.)
            ghost.addressPill.onToolsVisibilityChange = nil
        }
        ghost.headerInset = sidebar.headerInset
        ghost.showsEaselButton = sidebar.showsEaselButton
        ghost.appearance = space.color?.appearanceName.flatMap(NSAppearance.init(named:))
        ghost.setAccessibilityIdentifier("aere.spaceSwipePreview")
        ghost.setAccessibilityLabel("Next Space")
        ghost.setAccessibilityValue(space.name)
        clip.addSubview(ghost)
        ghost.devicesSection.iconProvider = { [weak owner] in owner?.siteIcon($0, in: space) }
        ghost.apply(inputs.content)
        // (2026-12-13) Downloads shows in the footer only while active: the preview's footer matches the live one.
        ghost.libraryButton.activity = sidebar.libraryButton.activity
        Self.hideFromAccessibility(ghost)
        ghost.addressPill.bind(to: inputs.selected.flatMap { owner.workspace.items[$0] }.flatMap { owner.workspace.tab(for: $0) })
        ghost.layoutSubtreeIfNeeded()

        // The target's look over the sidebar's background and the bezel's ring, drawn once (when first shown).
        let look = SpaceLook(theme: space.theme, color: space.color)
        let systemDark = inputs.key.systemDark
        let canvas = root.bounds
        let sidebarOverlay = SpaceLookOverlayView(
            frame: sidebar.lookBounds, look: look, canvas: sidebar.convert(canvas, from: root),
            phase: sidebar.frame.origin, systemDark: systemDark)
        let bezel = root.bezel
        let ring = SpaceLookOverlayView(
            frame: bezel.bounds, look: look, canvas: bezel.convert(canvas, from: root), phase: bezel.frame.origin,
            systemDark: systemDark,
            ring: .init(thickness: bezel.thickness, cornerRadius: AereTheme.cornerRadius, line: AereTheme.line))
        return PreparedSpacePreview(key: inputs.key, clip: clip, ghost: ghost, sidebarOverlay: sidebarOverlay,
                                    ringOverlay: ring, rowCount: inputs.content.pinned.count + inputs.content.today.count)
    }

    /// Puts `clip` just above the sidebar (below the header and the rest), unless it already is: only hidden stock
    /// clips may sit between them.
    func placeAboveSidebar(_ clip: NSView) {
        guard let root else { return }
        let views = root.subviews
        if let at = views.firstIndex(of: root.sidebar), let index = views.firstIndex(of: clip), index > at,
           views[(at + 1)..<index].allSatisfy({ $0 is SlideClipView }) { return }
        root.addSubview(clip, positioned: .above, relativeTo: root.sidebar)
    }

    func notePrepared() { previewsPrepared += 1 }

    /// (#480) A Space with a hundred tabs would build a hundred rows (35 ms measured) for a preview that shows its
    /// top ~20: only the rows the viewport can hold (every row is `TabRowView.height`; the list is shorter than the sidebar, so this is generous) are built, which
    /// looks the same while the list sits at its top. A selected row further down makes the real sidebar scroll to
    /// it, so then the whole list is built (what it shows has to match after landing).
    static func visiblePart(of content: SidebarContent, height: CGFloat) -> SidebarContent {
        let capacity = Int((height / TabRowView.height).rounded(.up)) + 1
        guard content.pinned.count + content.today.count > capacity else {
            var content = content
            for index in content.devices.indices { content.devices[index].most = capacity }
            return content
        }
        let all = content.pinned + content.today
        if let selected = content.selectedID, let index = all.firstIndex(where: { $0.id == selected }), index >= capacity {
            return content
        }
        var trimmed = content
        trimmed.pinned = Array(content.pinned.prefix(capacity))
        trimmed.today = Array(content.today.prefix(max(0, capacity - trimmed.pinned.count)))
        trimmed.devices = []
        return trimmed
    }

    /// (#481) The preview is a picture of the next Space's sidebar, not a second sidebar to operate: its views repeat
    /// every id of the real one (a lookup by id found whichever came first) and VoiceOver would read both. Ids get a
    /// "preview." prefix and nothing below the preview itself is in the accessibility tree.
    static func hideFromAccessibility(_ preview: NSView) {
        func walk(_ view: NSView) {
            for sub in view.subviews {
                let id = sub.accessibilityIdentifier()
                if !id.isEmpty, !id.hasPrefix("preview.") { sub.setAccessibilityIdentifier("preview." + id) }
                if let raw = sub.identifier?.rawValue, !raw.isEmpty, !raw.hasPrefix("preview.") {
                    sub.identifier = NSUserInterfaceItemIdentifier("preview." + raw)
                }
                sub.setAccessibilityElement(false)
                walk(sub)
            }
        }
        walk(preview)
        preview.setAccessibilityChildren([])
    }

    private func tearDownVisuals(endsPagePreview: Bool = true) {
        if preview != nil || previewClip != nil, !visualsEndedThisTurn {
            visualsEndedThisTurn = true
            DispatchQueue.main.async { [weak self] in self?.visualsEndedThisTurn = false }
        }
        targetSpaceID = nil
        cardMap = nil
        shownCardProgress = 0
        if endsPagePreview { root?.container.endSpacePreview() }
        guard let root else {
            preview?.tearDownPreview()
            preview = nil
            previewClip?.removeFromSuperview()
            previewClip = nil
            sidebarOverlay = nil
            bezelOverlay = nil
            return
        }
        preview?.tearDownPreview()
        previewClip?.removeFromSuperview()
        preview = nil
        previewClip = nil
        root.sidebar.setLookOverlay(nil)
        root.bezel.setLookOverlay(nil)
        sidebarOverlay = nil
        bezelOverlay = nil
        root.sidebar.swipeOffset = 0
        root.sidebar.swipeFade = 0
        root.sidebar.setSlideClipping(false)
        root.onLayoutPass = nil
    }

    /// The card's share of the push for a sidebar progress `p` (0...1) while the fingers hold it: the card's contents
    /// move by the same damped shift in points as the sidebar's contents, up to one card width.
    private func cardProgress(forSidebar p: CGFloat) -> CGFloat {
        guard let root else { return 0 }
        let shift = p * root.sidebar.slideWidth
        return min(1, max(0, shift / max(1, root.container.spacePushWidth)))
    }

    /// The push's progress now. Dragging: damped ~1:3 shift in points matching the sidebar. Settling: `cardMap`
    /// interpolates from where the damped drag left it (`c0`) to `1` (commit) or `0` (cancel) in lockstep with the sidebar.
    private func pushProgress() -> CGFloat {
        if mode == .settling {
            guard let map = cardMap, let animation else { return cardMap?.c1 ?? 0 }
            return min(1, max(0, map.c0 + (map.c1 - map.c0) * animation.eased))
        }
        let shown = cardProgress(forSidebar: min(1, abs(progress)))
        shownCardProgress = shown
        return shown
    }

    /// Puts everything where `progress` says.
    private func apply() {
        guard let root else { return }
        let started = CACurrentMediaTime()
        let sidebar = root.sidebar
        let width = sidebar.slideWidth
        if !sidebar.clipsToBounds { sidebar.setSlideClipping(true) }
        // (2026-12-24) On whole pixels, like the card's push: text first drawn between two kept that shift, and moved by it when
        // the slide landed.
        let scale = root.window?.backingScaleFactor ?? 2
        func onPixel(_ x: CGFloat) -> CGFloat { (x * scale).rounded() / scale }
        sidebar.swipeOffset = onPixel(-progress * width)
        if let preview, let clip = previewClip {
            clip.frame = sidebar.frame
            let rest = onPixel(CGFloat(direction) * width * (1 - min(1, abs(progress))))
            preview.frame = NSRect(x: rest, y: 0, width: sidebar.bounds.width, height: sidebar.bounds.height)
            let alpha = min(1, abs(progress))
            if sidebar.isAcross {
                sidebar.swipeFade = alpha
                preview.alphaValue = alpha
            }
            sidebarOverlay?.alphaValue = alpha
            bezelOverlay?.alphaValue = alpha
            root.container.setSpacePush(progress: pushProgress())
        }
        lastStepSeconds = CACurrentMediaTime() - started
    }

    /// The window was laid out: keep the preview on the sidebar's frame; a resized window ends the slide.
    private func layoutPassEnded() {
        guard let root, mode != .idle else { return }
        if root.bounds.size != canvasSize {
            finishNow()
            return
        }
        previewClip?.frame = root.sidebar.frame
        bezelOverlay?.frame = root.bezel.bounds
    }
}

/// Clips the next Space's sidebar to the real one's frame.
final class SlideClipView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// (2026-12-18) Clipped to a floating sidebar's card (rounded, inside its outline) rather than to its rectangle.
    private(set) var hasFloatingMask = false

    func setFloatingMask(_ on: Bool) {
        hasFloatingMask = on
        if on { wantsLayer = true }
        SidebarView.applySlideMask(to: self, on: on)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed, hasFloatingMask { SidebarView.applySlideMask(to: self, on: true) }
    }
}
