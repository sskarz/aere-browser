//
//  SplitSpring.swift
//  Aere Browser
//
//  (2026-12-21, "Ink spring", docs/features/split-spring.md) How Split View changes move: opening and closing a pane,
//  another layout, a swap, letting go of a divider dragged past its limit. Pages go about 5 % past their mark and settle
//  in about half a second; the ink line between them draws itself, bends as it lands and its grip pops.
//
//  The views are at their final frames at once (AereMotion's rule: nothing waits for motion, a run cut short leaves the
//  final picture). Only layers move: every edge of a pane is a spring in closed form, sampled into keyframes of its
//  layer's position and bounds, so the render server plays them at the display's rate and a change in the middle of
//  another goes on from where the panes are, at the speed they have. A pane is a window onto its page, never a stretched
//  picture of it: the page is laid out once at its new size and uncovered. A pane that gets smaller keeps its page at
//  the old size until its edge first reaches its mark (`SplitPaneView.heldSize`), so no blank paper shows beside it.
//
//  Gates: `ToastMotion.plan(for:)` (no motion in the test host without `AereMotion.durationOverride`, nor in a window
//  that isn't on screen). Reduce Motion: a new pane only fades in.
//

import AppKit
import QuartzCore
import WebKit

// MARK: - Numbers

/// The motion as pure functions of time (seconds, points).
nonisolated enum SplitSpringMath {
    typealias T = AereMotion.Timing.SplitSpring

    /// One edge on its way: an underdamped spring in closed form.
    struct Edge: Equatable {
        var from: CGFloat
        var to: CGFloat
        /// Speed at the start (points per second), kept from a run this one takes over.
        var velocity: CGFloat = 0
        /// Damping ratio (under 1) and natural frequency (rad/s): Split View's, unless a calmer spring is asked for.
        var damping = T.damping
        var omega = T.omega

        private var terms: (decay: Double, wd: Double, a: Double, b: Double) {
            let decay = damping * omega, wd = omega * (1 - damping * damping).squareRoot()
            let a = Double(from - to)
            return (decay, wd, a, (Double(velocity) + decay * a) / wd)
        }

        func value(at t: TimeInterval) -> CGFloat {
            guard t > 0 else { return from }
            let k = terms
            return to + CGFloat(exp(-k.decay * t) * (k.a * cos(k.wd * t) + k.b * sin(k.wd * t)))
        }

        func velocity(at t: TimeInterval) -> CGFloat {
            guard t > 0 else { return velocity }
            let k = terms
            return CGFloat(exp(-k.decay * t) * ((k.b * k.wd - k.decay * k.a) * cos(k.wd * t)
                                                - (k.a * k.wd + k.decay * k.b) * sin(k.wd * t)))
        }
    }

    /// Where a pane is and how fast each of its edges moves.
    struct Pose: Equatable {
        var minX, minY, maxX, maxY: CGFloat
        var speed: [CGFloat] = [0, 0, 0, 0]

        init(_ rect: CGRect) {
            (minX, minY, maxX, maxY) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
        }

        var rect: CGRect { CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)) }
    }

    /// A pane's four edges.
    struct Path: Equatable {
        var minX, minY, maxX, maxY: Edge

        init(from pose: Pose, to rect: CGRect) {
            minX = Edge(from: pose.minX, to: rect.minX, velocity: pose.speed[0])
            minY = Edge(from: pose.minY, to: rect.minY, velocity: pose.speed[1])
            maxX = Edge(from: pose.maxX, to: rect.maxX, velocity: pose.speed[2])
            maxY = Edge(from: pose.maxY, to: rect.maxY, velocity: pose.speed[3])
        }

        func pose(at t: TimeInterval) -> Pose {
            var pose = Pose(CGRect(x: 0, y: 0, width: 0, height: 0))
            (pose.minX, pose.minY) = (minX.value(at: t), minY.value(at: t))
            (pose.maxX, pose.maxY) = (maxX.value(at: t), maxY.value(at: t))
            pose.speed = [minX, minY, maxX, maxY].map { $0.velocity(at: t) }
            return pose
        }

        /// The pane as shown: an edge that rests on the card's own edge never goes inside it when it passes its mark
        /// (no paper shows along the card); the page stretches those few points instead.
        func shown(at t: TimeInterval, in card: CGRect) -> CGRect {
            var (x0, y0) = (minX.value(at: t), minY.value(at: t))
            var (x1, y1) = (maxX.value(at: t), maxY.value(at: t))
            if abs(minX.to - card.minX) < 0.5, minX.from <= minX.to { x0 = min(x0, card.minX) }
            if abs(minY.to - card.minY) < 0.5, minY.from <= minY.to { y0 = min(y0, card.minY) }
            if abs(maxX.to - card.maxX) < 0.5, maxX.from >= maxX.to { x1 = max(x1, card.maxX) }
            if abs(maxY.to - card.maxY) < 0.5, maxY.from >= maxY.to { y1 = max(y1, card.maxY) }
            return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
        }

        /// Where the pane is for a change that takes over at `t`: an edge that `shown` keeps on the card's is there, at rest
        /// (the spring under it is a few points inside, and would show paper from there).
        func handOver(at t: TimeInterval, in card: CGRect) -> Pose {
            var pose = pose(at: t)
            let shown = shown(at: t, in: card)
            if shown.minX < pose.minX { (pose.minX, pose.speed[0]) = (shown.minX, 0) }
            if shown.minY < pose.minY { (pose.minY, pose.speed[1]) = (shown.minY, 0) }
            if shown.maxX > pose.maxX { (pose.maxX, pose.speed[2]) = (shown.maxX, 0) }
            if shown.maxY > pose.maxY { (pose.maxY, pose.speed[3]) = (shown.maxY, 0) }
            return pose
        }
    }

    /// The first moment `reached` is true (its last sample's time when it never is).
    static func first(within duration: TimeInterval, _ reached: (TimeInterval) -> Bool) -> TimeInterval {
        for t in times(duration) where reached(t) { return t }
        return duration
    }

    /// 0, 1/120, 2/120 … up to and including `duration`.
    static func times(_ duration: TimeInterval, rate: Double = T.sampleRate) -> [TimeInterval] {
        let count = max(1, Int((duration * rate).rounded(.up)))
        return (0...count).map { duration * Double($0) / Double(count) }
    }

    /// How far a divider dragged `over` points past its limit still gives: less and less, never more than `rubberMaximum`.
    static func rubberBand(_ over: CGFloat) -> CGFloat {
        guard over.isFinite, over != 0 else { return 0 }
        let most = T.rubberMaximum
        return (over < 0 ? -1 : 1) * most * (1 - 1 / (abs(over) * T.rubberGive / most + 1))
    }

    /// How far the middle of the divider's line bends (points along the divider's way) at each of `times`, for a divider
    /// that is at `position(t)`: the line is held at both ends, so its middle lags when the split speeds up or stops, and
    /// rings a little.
    static func bow(times: [TimeInterval], from start: (offset: CGFloat, speed: CGFloat) = (0, 0),
                    position: (TimeInterval) -> CGFloat) -> [(offset: CGFloat, speed: CGFloat)] {
        guard let first = times.first else { return [] }
        let step = 1.0 / 480
        var x = Double(start.offset), v = Double(start.speed)
        // The speed it has to begin with bends nothing: only a change does.
        var t = first, last = position(first), speed: Double?
        var out: [(offset: CGFloat, speed: CGFloat)] = []
        for target in times {
            while t < target - 1e-9 {
                let dt = min(step, target - t)
                t += dt
                let now = position(t), way = Double(now - last) / dt
                last = now
                let change = min(T.bowSpeedLimit, max(-T.bowSpeedLimit, way - (speed ?? way)))
                speed = way
                v = min(T.bowKickLimit, max(-T.bowKickLimit, v - change * T.bowKick))
                v += (-T.bowOmega * T.bowOmega * x - 2 * T.bowDamping * T.bowOmega * v) * dt
                x += v * dt
            }
            out.append((CGFloat(min(T.bowMaximum, max(-T.bowMaximum, x))), CGFloat(v)))
        }
        return out
    }
}

// MARK: - Where panes come from and go to

/// The arrangement before or after a change, as rects in pane order.
nonisolated struct SplitArrangement {
    var kind: SplitLayout
    var rects: [CGRect]

    /// Along x or y the panes follow each other; a grid of two is side by side.
    private enum Along { case x, y, grid }
    private var along: Along {
        switch kind {
        case .horizontal: .x
        case .vertical: .y
        case .grid: rects.count > 2 ? .grid : .x
        }
    }

    /// Where pane `index` of this arrangement is while it isn't there: off the card's edge it is nearest to, as far as its
    /// neighbour moves (the gap between the two stays the gap), or shut between two neighbours. The place a new pane comes
    /// from, and the place a leaving one goes to. `other(i)` is where pane `i` is in the arrangement on the other side of
    /// the change (nil: not in it).
    func offstage(_ index: Int, card: CGRect, gap: CGFloat, other: (Int) -> CGRect?) -> CGRect {
        let rect = rects[index]
        if along == .grid {
            // The third pane alone in the second row comes from below. With a fourth, each comes from its own side: the third
            // gives up its right half as the fourth comes in, so no card shows between them.
            if index == 2, rects.count == 3 { return rect.offsetBy(dx: 0, dy: card.maxY + gap - rect.minY) }
            return index % 2 == 0 ? rect.offsetBy(dx: card.minX - gap - rect.maxX, dy: 0)
                : rect.offsetBy(dx: card.maxX + gap - rect.minX, dy: 0)
        }
        let vertical = along == .y
        func low(_ r: CGRect) -> CGFloat { vertical ? r.minY : r.minX }
        func high(_ r: CGRect) -> CGFloat { vertical ? r.maxY : r.maxX }
        func moved(_ by: CGFloat) -> CGRect { rect.offsetBy(dx: vertical ? 0 : by, dy: vertical ? by : 0) }
        let before = rects.indices.prefix(index).last { other($0) != nil }
        let after = rects.indices.dropFirst(index + 1).first { other($0) != nil }
        switch (before, after) {
        case (nil, let next?):
            return moved(min(low(other(next)!) - low(rects[next]), low(card) - high(rect)))
        case (let previous?, nil):
            return moved(max(high(other(previous)!) - high(rects[previous]), high(card) - low(rect)))
        case (let previous?, _?):
            let seam = high(other(previous)!) + gap / 2
            return vertical ? CGRect(x: rect.minX, y: seam, width: rect.width, height: 0)
                : CGRect(x: seam, y: rect.minY, width: 0, height: rect.height)
        case (nil, nil):
            return moved(high(card) + gap - low(rect))
        }
    }
}

// MARK: - A run

/// One Split View change on its way. The model (frames, accessibility, focus) is final before it starts.
@MainActor
final class SplitSpringRun: AereMotion.Choreography {
    typealias T = AereMotion.Timing.SplitSpring
    typealias Path = SplitSpringMath.Path

    /// A view on its way to its frame.
    struct Mover {
        let view: NSView
        let path: Path
        /// The size its content is laid out at until its edges cross their marks, and from then on.
        let heldSize: CGSize
        let restSize: CGSize
        /// Drawn over the others (the focused pane).
        var isOnTop = false
    }

    /// A divider on its way: its place comes from the panes at its sides.
    struct DividerMover {
        let divider: SplitDividerView
        /// Its leading edge along its axis at a moment.
        let position: (TimeInterval) -> CGFloat
        /// How far it reaches across at a moment (nil: as far as its frame).
        var length: ((TimeInterval) -> CGFloat)?
        /// It wasn't there before: its line draws itself, from this many seconds in.
        var inksFrom: TimeInterval?
        var bow: (offset: CGFloat, speed: CGFloat) = (0, 0)
    }

    static let positionKey = "aere.split.position"
    static let boundsKey = "aere.split.bounds"
    static let stretchKey = "aere.split.stretch"
    static let fadeKey = "aere.split.fade"
    static let headerKey = "aere.split.header"
    static let underKey = "aere.split.under"

    private let movers: [Mover]
    private let dividers: [DividerMover]
    private let ghosts: [SplitGhostView]
    private let card: CGRect
    private let startTime = CACurrentMediaTime()
    private var bows: [ObjectIdentifier: [(offset: CGFloat, speed: CGFloat)]] = [:]
    private var backdropped: [WKWebView] = []
    private var onCross: (() -> Void)?
    private var onFinish: (() -> Void)?
    private var timers: [DispatchWorkItem] = []
    private var hasCrossed = false
    private(set) var isFinished = false
    /// When the edges first reach their marks (the held pages take their new size, the leaving panes are gone).
    let crossing: TimeInterval

    /// Runs started (tests).
    private(set) static var startedCount = 0

    init(movers: [Mover], dividers: [DividerMover] = [], ghosts: [SplitGhostView] = [], card: CGRect,
         onCross: (() -> Void)? = nil, onFinish: (() -> Void)? = nil) {
        self.movers = movers
        self.dividers = dividers
        self.ghosts = ghosts
        self.card = card
        self.onCross = onCross
        self.onFinish = onFinish
        let covered = ghosts.contains { $0.isCovered }
        let leaving = ghosts.filter { !$0.isCovered }.map(\.path)
        let reached = SplitSpringMath.first(within: T.settle) { t in
            movers.allSatisfy { mover in
                let size = mover.path.pose(at: t).rect.size
                return (mover.heldSize.width <= mover.restSize.width || size.width <= mover.restSize.width + 1)
                    && (mover.heldSize.height <= mover.restSize.height || size.height <= mover.restSize.height + 1)
            } && leaving.allSatisfy {
                let left = $0.pose(at: t).rect.intersection(card)
                return left.isNull || left.width < 1 || left.height < 1
            }
        }
        crossing = max(reached, covered ? T.fade : 0)
    }

    /// Where `view` is right now (nil: this run doesn't move it, or it is over).
    func pose(of view: NSView) -> SplitSpringMath.Pose? {
        guard !isFinished, let mover = movers.first(where: { $0.view === view }) else { return nil }
        return mover.path.handOver(at: elapsed, in: card)
    }

    /// How bent a divider's line is right now.
    func bow(of divider: SplitDividerView) -> (offset: CGFloat, speed: CGFloat) {
        guard !isFinished, let samples = bows[ObjectIdentifier(divider)], !samples.isEmpty else { return (0, 0) }
        return samples[min(samples.count - 1, Int(elapsed * T.bowRate))]
    }

    private var elapsed: TimeInterval { CACurrentMediaTime() - startTime }

    func start() {
        Self.startedCount += 1
        AereMotion.register(self)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let times = SplitSpringMath.times(T.settle)
        for mover in movers {
            let before = mover.path.pose(at: 0).rect.size
            let shown = times.map { mover.path.shown(at: $0, in: card) }
            let content = times.map { $0 < crossing ? mover.heldSize : mover.restSize }
            Self.move(mover.view, through: shown, content: content, duration: T.settle)
            mover.view.layer?.zPosition = mover.isOnTop ? 2 : 1
            if let web = Self.webView(in: mover.view),
               mover.restSize.width > before.width + 1 || mover.restSize.height > before.height + 1 {
                // What WebKit hasn't painted at the new size yet shows the page's own colour.
                // (While it loads it has none: WebKit's default is dark grey, so the card's face, as in a Space push.)
                let dark = AereTheme.Swatch.isDark(mover.view.effectiveAppearance)
                web.beginBackdrop(fallback: web.isLoading || web.url == nil ? AereTheme.Swatch.card.resolved(dark: dark) : nil)
                backdropped.append(web)
            }
        }
        for ghost in ghosts {
            let shown = times.map { ghost.path.pose(at: $0).rect }
            Self.move(ghost, through: shown, content: shown.map { _ in ghost.bounds.size }, duration: T.settle)
        }
        for mover in dividers { start(mover) }
        CATransaction.commit()
        guard !AereMotion.holdsClock else { return }
        after(crossing) { $0.cross() }
        after(dividers.isEmpty ? T.settle : max(T.settle, T.line)) { $0.finish() }
    }

    private func start(_ mover: DividerMover) {
        let divider = mover.divider, frame = divider.frame, vertical = divider.axis == .verticalBar
        let times = SplitSpringMath.times(T.settle)
        let rects = times.map { t -> CGRect in
            let length = max(0, mover.length?(t) ?? (vertical ? frame.height : frame.width))
            return vertical ? CGRect(x: mover.position(t), y: frame.minY, width: frame.width, height: length)
                : CGRect(x: frame.minX, y: mover.position(t), width: length, height: frame.height)
        }
        Self.move(divider, through: rects, content: rects.map(\.size), duration: T.settle)
        divider.layer?.zPosition = 3
        // Pages that cross it (a swap, another layout) pass over it: its line never cuts through a page.
        let lastCrossed = times.indices.last(where: { i in
            let line = rects[i].insetBy(dx: 1.5, dy: 1.5)
            return movers.contains { $0.path.pose(at: times[i]).rect.intersects(line) }
        }).map { times[$0] }
        if let lastCrossed, let layer = divider.layer {
            let clear = min(T.settle, lastCrossed + 1 / T.sampleRate)
            let under = CAKeyframeAnimation(keyPath: "zPosition")
            under.values = [0.5, 3]
            under.keyTimes = [0, NSNumber(value: clear / T.settle), 1]
            under.calculationMode = .discrete
            under.duration = T.settle
            Self.addHeld(under, to: layer, key: Self.underKey)
        }
        let bowTimes = SplitSpringMath.times(T.line, rate: T.bowRate)
        // A line that isn't there yet doesn't bend before it is drawn.
        let from = mover.inksFrom ?? 0
        let bow = SplitSpringMath.bow(times: bowTimes, from: mover.bow) { mover.position(max($0, from)) }
        bows[ObjectIdentifier(divider)] = bow
        divider.playInk(bow: bow.map(\.offset), duration: T.line, inksFrom: mover.inksFrom)
    }

    private func after(_ delay: TimeInterval, _ body: @escaping (SplitSpringRun) -> Void) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        timers.append(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The edges are at their marks for the first time.
    private func cross() {
        guard !hasCrossed else { return }
        hasCrossed = true
        ghosts.forEach { $0.leave() }
        let done = onCross
        onCross = nil
        done?()
    }

    /// The next change takes over: everything of this one ends, and its panes keep their held sizes (the next run has set
    /// them) and go on from where they are.
    func handOver() {
        onCross = nil
        finish()
    }

    /// Lands everything (the model is already there). Safe to call any number of times.
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        AereMotion.unregister(self)
        timers.forEach { $0.cancel() }
        timers = []
        cross()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in movers.map(\.view) + dividers.map(\.divider) { Self.rest(view) }
        CATransaction.commit()
        dividers.forEach { $0.divider.endInk() }
        backdropped.forEach { $0.endBackdrop() }
        backdropped = []
        let done = onFinish
        onFinish = nil
        done?()
    }

    // MARK: Layers

    private static func webView(in view: NSView) -> WKWebView? {
        (view as? SplitPaneView)?.content.hostedWebView ?? (view as? TabPaneView)?.hostedWebView
    }

    /// Plays `view`'s layer through `rects` (its superview's coordinates, evenly spaced over `duration`), its content
    /// laid out at `content` and stretched only where the pane is larger than that.
    static func move(_ view: NSView, through rects: [CGRect], content: [CGSize], duration: TimeInterval) {
        guard let layer = view.layer else { return }
        // A view's layer has its anchor at its origin, and the split's views are all flipped: y runs down here too.
        let origin = layer.position, frame = view.frame
        let positions = rects.map { NSValue(point: NSPoint(x: origin.x + $0.minX - frame.minX, y: origin.y + $0.minY - frame.minY)) }
        let bounds = rects.map { NSValue(rect: NSRect(origin: layer.bounds.origin, size: $0.size)) }
        let stretch = zip(rects, content).map { rect, size -> CATransform3D in
            CATransform3DMakeScale(size.width > 0 ? max(1, rect.width / size.width) : 1,
                                   size.height > 0 ? max(1, rect.height / size.height) : 1, 1)
        }
        add(positions, "position", key: positionKey, duration: duration, to: layer)
        add(bounds, "bounds", key: boundsKey, duration: duration, to: layer)
        if stretch.contains(where: { !CATransform3DIsIdentity($0) }) {
            add(stretch.map { NSValue(caTransform3D: $0) }, "sublayerTransform", key: stretchKey, duration: duration, to: layer)
        } else {
            layer.removeAnimation(forKey: stretchKey)
        }
    }

    /// Holds `view`'s layer at `rect` until `rest` (a divider held past its limit).
    static func hold(_ view: NSView, at rect: CGRect, content: CGSize) {
        move(view, through: [rect, rect], content: [content, content], duration: T.holdLength)
    }

    /// `view`'s layer is where its frame says again.
    static func rest(_ view: NSView) {
        guard let layer = view.layer else { return }
        for key in [positionKey, boundsKey, stretchKey, underKey, fadeKey] { layer.removeAnimation(forKey: key) }
        layer.zPosition = 0
        if let pane = view as? SplitPaneView {
            for part in [pane.header, pane.content] { part.layer?.removeAnimation(forKey: headerKey) }
        }
    }

    private static func add(_ values: [Any], _ keyPath: String, key: String, duration: TimeInterval, to layer: CALayer) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.duration = duration
        animation.calculationMode = .linear
        addHeld(animation, to: layer, key: key)
    }

    /// Adds an animation to a layer. While a test holds the clock the animation also stays on the layer when its
    /// short run (a 0.1 s fade) ends, so a loaded Mac giving the main thread > 0.1 s before the check can't erase it.
    static func addHeld(_ animation: CAAnimation, to layer: CALayer, key: String, delay: TimeInterval = 0) {
        if AereMotion.holdsClock { animation.isRemovedOnCompletion = false }
        ToastMotion.add(animation, to: layer, key: key, delay: delay)
    }

    /// `view` fades in (a tab that takes a pane's place; every new pane under Reduce Motion).
    static func fadeIn(_ view: NSView) {
        guard let layer = view.layer else { return }
        addHeld(ToastMotion.basic("opacity", from: 0, to: 1, duration: T.fade), to: layer, key: fadeKey)
    }
}

// MARK: - A pane on its way out

/// What is left of a pane that left the split while its neighbours take its room: a picture of its header over its page
/// (the live web view when nothing else shows it, else the page's colour). Takes no clicks, out of accessibility.
@MainActor
final class SplitGhostView: FlippedView {
    private(set) var path: SplitSpringMath.Path
    /// It stays where it is while another page fades in over it.
    private(set) var isCovered = true
    /// Its pane's place in the split it left.
    let index: Int
    private let place: SplitSpringMath.Pose
    private weak var web: WKWebView?
    private let headerLayer = CALayer()

    /// Takes over what `pane` shows. Call before the pane lets go of its tab; `place` is the pane as it is on screen.
    init(of pane: SplitPaneView, place: SplitSpringMath.Pose, index: Int) {
        self.index = index
        self.place = place
        path = SplitSpringMath.Path(from: .init(place.rect), to: place.rect)
        let size = pane.layoutSize, head = SplitPaneView.headerHeight
        super.init(frame: NSRect(origin: place.rect.origin, size: size))
        identifier = NSUserInterfaceItemIdentifier("aere.splitGhost")
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        wantsLayer = true
        clipsToBounds = true
        let dark = AereTheme.Swatch.isDark(pane.effectiveAppearance)
        headerLayer.contents = ToastMotion.snapshot(pane.header, rect: pane.header.bounds)
        headerLayer.contentsScale = pane.window?.backingScaleFactor ?? 2
        headerLayer.frame = CGRect(x: 0, y: 0, width: size.width, height: head)
        layer?.backgroundColor = AereTheme.Swatch.card.cgColor(dark: dark)
        if let page = pane.content.hostedWebView, page.superview === pane.content,
           // As in the tab blend: not a page WebKit holds in its full-screen window.
           page.fullscreenState == .notInFullscreen {
            if let color = page.underPageBackgroundColor { layer?.backgroundColor = color.cgColor }
            addSubview(page)
            page.frame = NSRect(x: 0, y: head, width: size.width, height: max(0, size.height - head))
            web = page
        }
        layer?.addSublayer(headerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where it goes (nil: nowhere, a new page comes in over it).
    func go(to rect: CGRect?) {
        isCovered = rect == nil
        if let rect { path = SplitSpringMath.Path(from: place, to: rect) }
    }

    /// Gone; a page still in here leaves the window with it.
    func leave() {
        if let web, web.superview === self {
            web.removeFromSuperview()
            // As after a tab blend: the page is out of sight only now.
            AgentMonitorController.shared.selectionDidChange()
        }
        web = nil
        removeFromSuperview()
    }
}
