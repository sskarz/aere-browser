//
//  LibraryPush.swift
//  Aere Browser
//
//  (2026-12-27, docs/features/library-push.md) The Library comes in at the window's edge and pushes the sidebar and the
//  page aside together; closing lets them back. One spring moves all of it: `place` is 0 with the Library away and 1 with
//  it in, and `BrowserRootView.layout()` puts the sidebar, the header, the page card and the Library's drawer where it
//  says. The page keeps its size (it runs off the window's far edge), so no website lays itself out again.
//
//  A display link moves the views' real frames, like the sidebar's collapse: what AppKit lays out is what is on screen at
//  every tick, and clicks land where things are seen. Opening and closing can turn round at any moment and go on from
//  there, at the speed they have. At once under Reduce Motion, in a window that isn't on screen and in the test host
//  without `AereMotion.durationOverride`; `AereMotion.holdsClock` (tests) leaves the clock to `advance(by:)`.
//

import AppKit

@MainActor
final class LibraryPush {
    private typealias T = AereMotion.Timing.LibraryDrawer

    /// How far the Library is in (a little over 1 for a moment as it lands).
    private(set) var place: CGFloat = 0
    /// Where it is going, or is: 0 or 1.
    private(set) var target: CGFloat = 0
    /// Moves that ran on the spring (tests).
    private(set) var movesStarted = 0

    /// The window's own buttons stay in its corner while the sidebar goes. With a sidebar that is hidden they come in, and
    /// leave, with the Library: 0 = in the corner, 1 = as far outside the window as the Library is when it is away.
    private(set) var lightsAway: CGFloat = 0
    private var lightsFrom: (place: CGFloat, away: CGFloat) = (0, 0)
    private var lightsTo: CGFloat = 0

    private weak var root: BrowserRootView?
    private var edge: SplitSpringMath.Edge?
    private var elapsed: TimeInterval = 0
    private lazy var clock = SpringClock(onStep: { [weak self] in self?.advance(by: $0) }, onEnd: { [weak self] in self?.land() })
    private var onLanded: (() -> Void)?

    init(root: BrowserRootView) {
        self.root = root
    }

    var isMoving: Bool { edge != nil }
    /// The Library is in, on its way in or on its way out.
    var isShowing: Bool { place != 0 || target != 0 }
    /// Whether the display link is attached (tests: none at rest).
    var hasClock: Bool { clock.hasLink }

    /// Goes to `target` from wherever it is. `then` runs once it is there, or when another move takes its place.
    func move(to target: CGFloat, animated: Bool, then: (() -> Void)? = nil) {
        let speed = edge?.velocity(at: elapsed) ?? 0
        let overtaken = onLanded
        stopClock()
        onLanded = then
        self.target = target
        overtaken?()
        aimLights()
        root?.libraryPushChanged()
        guard animated, abs(place - target) > 0.001 || abs(speed) > 0.05 else { return land() }
        let opens = target > place
        edge = SplitSpringMath.Edge(from: place, to: target, velocity: speed, damping: opens ? T.openDamping : T.closeDamping,
                                    omega: opens ? T.openOmega : T.closeOmega)
        elapsed = 0
        movesStarted += 1
        clock.start(in: root, limit: 2 * T.length)
    }

    /// Lands at once where it was going.
    func finish() {
        if isMoving { land() }
    }

    /// Tests: the held clock goes on by `seconds`.
    func advance(by seconds: TimeInterval) {
        guard let edge else { return }
        elapsed += seconds
        let next = edge.value(at: elapsed)
        let isStill = abs(next - target) < T.rest && abs(edge.velocity(at: elapsed)) < T.rest * 30
        if elapsed >= T.length || isStill { return land() }
        place = next
        followLights()
        root?.libraryPushMoved()
    }

    private func stopClock() {
        clock.stop()
        edge = nil
    }

    private func land() {
        stopClock()
        place = target
        followLights()
        root?.libraryPushMoved()
        root?.libraryPushChanged()
        let done = onLanded
        onLanded = nil
        done?()
    }

    // MARK: The window's buttons

    /// The sidebar went or came back meanwhile, or the Library turned round: the buttons go to where they will belong.
    func aimLights() {
        let withSidebar: CGFloat = root?.hasSidebarInPlace == false ? 1 : 0
        if place == 0 { lightsAway = withSidebar }
        lightsFrom = (place, lightsAway)
        lightsTo = target == 0 ? withSidebar : 0
        followLights()
    }

    private func followLights() {
        let way = target - lightsFrom.place
        let done = abs(way) < 0.001 ? 1 : min(1, max(0, (place - lightsFrom.place) / way))
        lightsAway = lightsFrom.away + (lightsTo - lightsFrom.away) * done
    }
}

// MARK: - The root view's side of it

extension BrowserRootView {
    /// The Library's width in this window: in a small one it is narrower, for the sidebar's sake.
    var libraryWidth: CGFloat {
        min(bounds.width, max(LibraryCard.leastWidth, min(LibraryCard.width, bounds.width - effectiveSidebarWidth - 2 * Self.bezelThickness)))
    }

    /// How far everything will be pushed once the Library is where it is going.
    var libraryPushEnd: CGFloat { libraryPush.target == 0 ? 0 : isSidebarOnRight ? -libraryWidth : libraryWidth }

    /// What can be seen of the page card once the Library is where it is going: a toast stays where it is put.
    var seenPage: NSRect {
        let card = settled(container.convert(container.cardRect, to: self))
        return libraryPush.target == 0 ? card : seenPart(of: card.offsetBy(dx: libraryPushEnd, dy: 0))
    }

    /// Something opens at the page's far edge, or the sidebar changes sides: an open Library goes.
    func leaveDrawer() {
        if let overlay, overlay.isDrawer { overlay.onDismiss?() }
    }

    /// A Library on its way out, moving or fading, is gone at once.
    func landLibrary() {
        for view in outgoingOverlays where view.isDrawer { (view.card as? OverlayChoreography)?.landMotion() }
        if libraryPush.target == 0 { libraryPush.finish() }
    }

    /// How far the Library has everything pushed now, on whole pixels: to the right, or to the left with the sidebar on the
    /// right.
    var libraryPushOffset: CGFloat {
        guard libraryPush.place != 0 else { return 0 }
        let scale = window?.backingScaleFactor ?? 2
        let offset = (libraryWidth * libraryPush.place * scale).rounded() / scale
        return isSidebarOnRight ? -offset : offset
    }

    /// The window's buttons are in the corner the Library opens in: the header is above it meanwhile, spread from there to
    /// where the sidebar is. (With the sidebar on the right they are in the sidebar and go with it.)
    var spreadsHeader: Bool { libraryPush.isShowing && !isSidebarOnRight }

    /// Where `rect` (in this view) is once the Library is away.
    func settled(_ rect: NSRect) -> NSRect { rect.offsetBy(dx: -libraryPushOffset, dy: 0) }

    /// What can be seen of the page card (`card`, in this view) while the Library has it pushed off the window's edge: notes to
    /// the person go there. A window too narrow for that has them in its middle.
    func seenPart(of card: NSRect) -> NSRect {
        guard libraryPush.isShowing else { return card }
        let seen = card.intersection(bounds.insetBy(dx: Self.outerEdge, dy: 0))
        return seen.width >= 300 ? seen : NSRect(x: bounds.minX + 20, y: card.minY, width: max(0, bounds.width - 40), height: card.height)
    }

    /// The spring moved.
    func libraryPushMoved() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// The Library starts to come in or go, or is there.
    func libraryPushChanged() {
        placeHeader()
        applyChromeVisibility()
        needsLayout = true
    }
}
