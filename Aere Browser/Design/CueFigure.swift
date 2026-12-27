//
//  CueFigure.swift
//  Aere Browser
//
//  (2026-12-24, docs/features/cue-mascot.md) Cue, the little index card with eyes from the Aere Agents icon: the one drawing
//  of him that the sidebar's Agents button, the agents page and the voice helper share. Sanskar picked how he lives in Aere
//  from a mockup ("Peek"): he looks over the edge of something, comes up when he has news and ducks when he is pressed.
//  (2026-12-27) And from a second one ("Playful") what he does there: he hops, bends, turns over, is pulled out and thrown.
//
//  He is layers only. Where he stands and how far he is up is in the model at once and gets there on a spring sampled in closed
//  form (as `InkSettle`), so the render server moves him. His body (`CueBody`, moved by `CuePlay`, drawn by `CueLayers`) goes by a
//  display link, which runs only while something of him moves. Gates: `ToastMotion.plan` (no motion in the test host or in a
//  window that isn't on screen). Reduce Motion: one pose fades into the next. Standing still he costs nothing: only a `Loop`
//  goes on, on the render server, and only while something is going on.
//

import AppKit
import QuartzCore

// MARK: - Cue

@MainActor
final class CueFigure {
    typealias Face = CueFace
    typealias Loop = CueLayers.Loop

    /// How he goes from place to place, by what moves.
    enum Feel {
        /// He comes up and ducks: well past his place and back.
        case hop
        /// He goes along with something else of the page.
        case quiet, far

        var length: TimeInterval {
            switch self {
            case .hop: 0.6
            case .quiet: InkSettle.T.quietLength
            case .far: InkSettle.T.panelLength
            }
        }

        func edge(from: CGFloat, to: CGFloat, velocity: CGFloat) -> SplitSpringMath.Edge {
            switch self {
            case .hop: .init(from: from, to: to, velocity: velocity, damping: 0.5, omega: 21)
            case .quiet: InkSettle.Feel.quiet.edge(from: from, to: to, velocity: velocity)
            case .far: InkSettle.Feel.far.edge(from: from, to: to, velocity: velocity)
            }
        }
    }

    /// What he is drawn in (layer-backed).
    weak var view: NSView?
    /// As big as the view, y down.
    let canvas = ToastMotion.plainLayer()
    /// Everything he is, in the view's own coordinates.
    let stage = ToastMotion.plainLayer()

    // The edge he stands behind (his place), what it leaves to be seen, how far he is up, how far that is from where he
    // sits just now, and how big he is.
    private let ground = ToastMotion.plainLayer()
    private let opening = ToastMotion.plainLayer()
    private let lift = ToastMotion.plainLayer()
    let carry = ToastMotion.plainLayer()
    private let sized = ToastMotion.plainLayer()
    private let layers = CueLayers()

    /// What is before the edge: his fingertips, what flies off him, and he himself while he is out. In the view's coordinates.
    let front = ToastMotion.plainLayer()
    private let out = ToastMotion.plainLayer()
    private let before = CueFrontLayers()
    /// Something is in `front`, or nothing any more.
    var onFront: ((Bool) -> Void)?
    private var isFrontUsed = false

    /// What he does.
    let play = CuePlay()
    /// The edge he looks over, from one end to the other (nil: only his place).
    private(set) var sides: ClosedRange<CGFloat>?
    /// Whether the finger that is on him still presses. (A menu or an alert can keep the end of a press to itself.)
    var isPressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 == 1 }

    var face: Face { play.face }
    /// Where he looks when nothing else catches his eye: -1 to 1 each way.
    private(set) var look = CGPoint.zero
    private(set) var place = (point: CGPoint.zero, scale: CGFloat(1))
    private(set) var up: CGFloat = 0
    private(set) var cutOff: CGFloat?
    private let castsShadow: Bool

    /// The values that move, by layer and key path.
    private struct Key: Hashable {
        var layer: ObjectIdentifier
        var path: String
    }
    private var targets: [Key: CGFloat] = [:]
    private var runs: [Key: SplitSpringMath.Edge] = [:]

    init(castsShadow: Bool) {
        self.castsShadow = castsShadow
        canvas.addSublayer(stage)
        canvas.addSublayer(front)
        stage.addSublayer(ground)
        ground.addSublayer(opening)
        opening.addSublayer(lift)
        lift.addSublayer(carry)
        carry.addSublayer(sized)
        sized.addSublayer(layers.root)
        front.addSublayer(out)
        front.addSublayer(before.root)
        play.motion = { [weak self] in
            guard let moves = self?.moves else { return .none }
            return moves ? .full : .fades
        }
        play.seat = { [weak self] in self?.seat }
        play.field = { [weak self] in self?.view?.bounds ?? .zero }
        play.onWake = { [weak self] in self?.wake() }
        play.onFade = { [weak self] in self?.fadeIfReduced() }
        play.onOut = { [weak self] isOut in self?.move(isOut: isOut) }
    }

    /// He moves; nil when the change is just made, false when it only fades (Reduce Motion).
    private var moves: Bool? {
        guard let view, !view.isHiddenOrHasHiddenAncestor, let plan = ToastMotion.plan(for: view) else { return nil }
        return !plan.reduced
    }

    var canMove: Bool { moves == true }

    /// Something may go on by itself: only where he can be seen. (Test windows never come on screen.)
    var mayLoop: Bool {
        guard let view, let window = view.window, !view.isHiddenOrHasHiddenAncestor, !AereTheme.reduceMotion else { return false }
        let isTest = AereLaunchOptions.current.isXCTestHost
        guard isTest || window.occlusionState.contains(.visible) else { return false }
        return AereMotion.durationOverride.map { $0 > 0 } ?? !isTest
    }

    /// He may or may not be seen now.
    func updateLoop() {
        if moves == nil {
            if !play.isStill { recall() } else if clock != nil { stopClock(); draw() }
        }
        refreshLoop()
    }

    /// He is at his place, at once, whatever he did.
    func recall() {
        stopClock()
        play.recall()
        draw()
    }

    // MARK: Drawing

    /// From the view's layout: his layers stand in the view's coordinates.
    func layOut() {
        guard let view, let layer = view.layer else { return }
        Self.quietly {
            if canvas.superlayer !== layer { layer.addSublayer(canvas) }
            // (AppKit turns the layer of a flipped view over itself. Asked before the view is in its window, it says it hasn't.)
            canvas.isGeometryFlipped = false
            canvas.frame = layer.bounds
            stage.frame = canvas.bounds
            if front.superlayer === canvas { front.frame = canvas.bounds }
        }
        color()
    }

    private var inks: CueLayers.Inks?
    private var colored: (dark: Bool, pixels: CGFloat)?

    func color() {
        guard let view else { return }
        let dark = AereTheme.Swatch.isDark(view.effectiveAppearance), pixels = view.window?.backingScaleFactor ?? 2
        guard colored.map({ $0 != (dark, pixels) }) ?? true else { return }
        colored = (dark, pixels)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let new = CueLayers.Inks(ink: ink, paper: AereTheme.Swatch.card.cgColor(dark: dark), red: AereTheme.Swatch.accent.cgColor(dark: dark), pixels: pixels,
                                 shadow: castsShadow ? { ScribbleTexture.fillChecker($0, area: $1, color: ink, cell: AereTheme.checkerCell) } : nil)
        inks = new
        layers.inks = new
        draw()
    }

    private func draw() {
        guard let inks, place.scale > 0 else { return }
        layers.draw(play.body, scale: place.scale, now: play.now)
        before.draw(play, scale: place.scale, inks)
        Self.quietly {
            if play.isOut {
                let foot = play.foot
                out.position = CGPoint(x: foot.x, y: foot.y - CueArt.size.height * place.scale)
                out.transform = CATransform3DMakeAffineTransform(CGAffineTransform(scaleX: place.scale, y: place.scale))
            } else {
                carry.position = play.offset
            }
        }
        let isUsed = play.isOut || play.fingers != nil || !play.flecks.isEmpty
        guard isUsed != isFrontUsed else { return }
        isFrontUsed = isUsed
        onFront?(isUsed)
    }

    /// Out from behind the edge, or back.
    private func move(isOut: Bool) {
        layers.stop()
        // (In one change: else he is big and at the side for a frame.)
        Self.quietly {
            (isOut ? out : sized).addSublayer(layers.root)
            draw()
        }
    }

    // MARK: His clock

    private var clock: CADisplayLink?
    private var lastTick: CFTimeInterval?

    private final class Ticker: NSObject {
        weak var figure: CueFigure?
        init(_ figure: CueFigure) { self.figure = figure }
        @objc func tick(_ link: CADisplayLink) {
            guard let figure else { return link.invalidate() }
            figure.tick(link)
        }
    }

    private func wake() {
        refreshLoop()
        if moves != true { draw() }
        guard moves != nil, !play.isStill, clock == nil, let view else { return }
        let link = view.displayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        link.add(to: .main, forMode: .common)
        (clock, lastTick) = (link, nil)
    }

    private func tick(_ link: CADisplayLink) {
        guard moves != nil else { return updateLoop() }
        // (After a hitch he goes on from where he was.)
        let time = lastTick.map { min(0.05, max(0.001, link.targetTimestamp - $0)) } ?? 1 / 60
        lastTick = link.targetTimestamp
        if [.pressed, .held].contains(play.state), !isPressed() { play.up() }
        play.step(time)
        draw()
        let rate: Float = play.isSlow ? 30 : 60
        if link.preferredFrameRateRange.preferred != rate {
            // (In the hand he keeps up with the pointer.)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: play.isSlow ? 30 : 120, preferred: rate)
        }
        if play.isStill { stopClock() }
        refreshLoop()
    }

    private func stopClock() {
        clock?.invalidate()
        (clock, lastTick) = (nil, nil)
    }

    isolated deinit { clock?.invalidate() }

    // MARK: Poses

    /// Where he sits, as it is on screen.
    private var seat: CuePlay.Seat? {
        guard place.scale > 0 else { return nil }
        let x = shown(ground, "position.x").value, edge = shown(ground, "position.y").value
        // (On his way there, the ends of the edge come along: how far he may go is counted from his place.)
        let away = x - place.point.x, ends = sides.map { $0.lowerBound + away...$0.upperBound + away }
        return .init(foot: CGPoint(x: x, y: edge - up + CueArt.size.height * place.scale), edge: edge, sides: ends ?? x...x, scale: place.scale, up: up)
    }

    /// He stands behind an edge at `point` (the middle of his card), `scale` of the icon's size. `feel` nil: at once.
    func stand(at point: CGPoint, scale: CGFloat, sides: ClosedRange<CGFloat>? = nil, feel: Feel?) {
        let old = self.sides
        self.sides = sides
        guard point != place.point || scale != place.scale else {
            if sides != old { play.fit() }
            return
        }
        let isResized = scale != place.scale
        place = (point, scale)
        set(ground, "position.x", to: point.x, feel)
        set(ground, "position.y", to: point.y, feel)
        set(sized, "transform.scale", to: scale, feel)
        play.fit()
        if isResized { draw() }
    }

    /// Nothing of him shows lower than `y` under his edge (nil: nothing is cut off).
    func cut(at y: CGFloat?) {
        cutOff = y
        Self.quietly {
            opening.masksToBounds = y != nil
            // (Its own coordinates are the edge's. He slides along it.)
            opening.frame = CGRect(x: -4000, y: -1000, width: 8000, height: 1000 + (y ?? 0))
            opening.bounds.origin = opening.frame.origin
        }
    }

    /// How much of him shows over the edge, in points.
    func rise(to points: CGFloat, feel: Feel? = .hop) {
        guard points != up else { return }
        up = points
        set(lift, "position.y", to: -points, feel)
    }

    func show(_ new: Face, animated: Bool = true) {
        guard new != face else { return }
        if animated { fadeIfReduced() }
        play.face = new
        if !animated { settle() }
    }

    /// He looks as he will look, now.
    private func settle() {
        play.body.settle()
        draw()
    }

    func blink() {
        guard canMove, play.act == nil, !play.body.eyes.isLine else { return }
        layers.blink()
    }

    func look(_ x: CGFloat, _ y: CGFloat, animated: Bool = true) {
        let to = CGPoint(x: min(1, max(-1, x)), y: min(1, max(-1, y)))
        // (The pointer moves many times a second; less than this isn't seen.)
        guard abs(to.x - look.x) > 0.03 || abs(to.y - look.y) > 0.03 || (to == .zero && look != .zero) else { return }
        look = to
        play.look = to
        if !animated { settle() }
    }

    /// Looks at a point of the view.
    func look(at point: CGPoint) {
        let width = CueArt.size.width * place.scale
        let dx = point.x - place.point.x - play.offset.x, dy = point.y - (place.point.y - up + CueArt.eyeY * place.scale)
        let distance = max(1, hypot(dx, dy)), far = min(1, distance / (width * 1.1))
        look(dx / distance * far, dy / distance * far)
    }

    // MARK: What goes on by itself

    var loop: Loop? {
        didSet {
            guard loop != oldValue else { return }
            if let rest = loop?.restingLook { look(rest.x, rest.y) }
            refreshLoop()
        }
    }
    var isLooping: Bool { layers.isLooping }

    /// It goes on where he may move and does nothing else.
    private func refreshLoop() {
        guard let loop, mayLoop, play.act == nil, play.state == .sits else { return layers.stop() }
        // (What he has written stays until he does something else.)
        if loop != .write || layers.loop != .write { layers.start(loop) }
    }

    // MARK: Springs

    /// (Kept here: a transform doesn't give back every value that was put in it.)
    private func target(_ layer: CALayer, _ path: String) -> CGFloat {
        targets[Key(layer: ObjectIdentifier(layer), path: path)] ?? (layer.value(forKeyPath: path) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    /// Where a value is on screen, and how fast it changes.
    private func shown(_ layer: CALayer, _ path: String) -> (value: CGFloat, speed: CGFloat) {
        let key = Key(layer: ObjectIdentifier(layer), path: path)
        guard let edge = runs[key], let running = layer.animation(forKey: path) else { return (target(layer, path), 0) }
        // (Core Animation gives it its start with the commit that first shows it.)
        let t = running.beginTime > 0 ? layer.convertTime(CACurrentMediaTime(), from: nil) - running.beginTime : 0
        return t < running.duration ? (edge.value(at: t), edge.velocity(at: t)) : (target(layer, path), 0)
    }

    /// True: it moves there.
    @discardableResult
    func set(_ layer: CALayer, _ path: String, to value: CGFloat, _ feel: Feel? = nil) -> Bool {
        let key = Key(layer: ObjectIdentifier(layer), path: path)
        let now = shown(layer, path)
        targets[key] = value
        Self.quietly {
            layer.setValue(NSNumber(value: Double(value)), forKeyPath: path)
            // (It scales the depth too, and a picture of the layers leaves out a transform that isn't flat.)
            if path == "transform.scale" { layer.transform.m33 = 1 }
        }
        guard let feel, canMove, abs(now.value - value) > 0.001 || now.speed != 0 else {
            layer.removeAnimation(forKey: path)
            runs[key] = nil
            return false
        }
        let edge = feel.edge(from: now.value, to: value, velocity: now.speed)
        runs[key] = edge
        layer.add(CueLayers.keys(path, SplitSpringMath.times(feel.length, rate: 60).map(edge.value), feel.length), forKey: path)
        return true
    }

    /// What moves is there at once.
    func arrive() {
        for layer in [ground, sized, lift] {
            for key in runs.keys where key.layer == ObjectIdentifier(layer) {
                layer.removeAnimation(forKey: key.path)
                runs[key] = nil
            }
        }
        if play.act == nil, play.state == .sits { settle() }
    }

    /// Reduce Motion: what he shows now fades into what he shows next.
    func fadeIfReduced() {
        guard moves == false else { return }
        for layer in front.superlayer === canvas ? [canvas] : [canvas, front] {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = AereMotion.reducedMaximum
            layer.add(fade, forKey: "fade")
        }
    }

    static func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

// MARK: - A view for him

/// A view he is drawn in. It takes no clicks and says nothing: what he stands on does.
class CueStageView: FlippedView {
    let figure: CueFigure
    /// Everyone who is drawn here.
    var figures: [CueFigure] { [figure] }
    private var listeners: [(NotificationCenter, NSObjectProtocol)] = []

    init(castsShadow: Bool) {
        figure = CueFigure(castsShadow: castsShadow)
        super.init(frame: .zero)
        figure.view = self
        wantsLayer = true
        // (The view has no drawing of its own: `cacheDisplay` takes his layers.)
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        figures.forEach { $0.layOut() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        figures.forEach { $0.layOut() }
        stopListening()
        if let window {
            for (center, name, object) in [(NotificationCenter.default, NSWindow.didChangeOcclusionStateNotification, window),
                                           (.default, AereSettings.didChangeNotification, nil),
                                           (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, nil)]
                as [(NotificationCenter, Notification.Name, NSWindow?)] {
                listeners.append((center, center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateMotion() }
                }))
            }
        }
        updateMotion()
    }

    override func viewDidHide() { super.viewDidHide(); updateMotion() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateMotion() }

    /// Nothing runs where he can't be seen (hidden, covered, no window) or while Reduce Motion is on.
    func updateMotion() { figures.forEach { $0.updateLoop() } }

    private func stopListening() {
        listeners.forEach { $0.removeObserver($1) }
        listeners = []
    }

    isolated deinit { stopListening() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        figures.forEach { $0.color() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        figures.forEach { $0.color() }
    }
}
