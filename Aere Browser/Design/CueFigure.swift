//
//  CueFigure.swift
//  Aere Browser
//
//  (2026-12-24, docs/features/cue-mascot.md) Cue, the little index card with eyes from the Aere Agents icon: the one drawing
//  of him that the sidebar's Agents button, the agents page and the voice helper share. Sanskar picked how he lives in Aere
//  from a mockup ("Peek"): he looks over the edge of something, comes up when he has news and ducks when he is pressed.
//
//  He is layers only, so the render server draws him: every pose is in the model at once, and what changes gets there on a
//  spring sampled in closed form (as `InkSettle`), going on from where it is at the speed it has. Gates: `ToastMotion.plan`
//  (no motion in the test host or in a window that isn't on screen). Reduce Motion: one pose fades into the next. Standing
//  still he costs nothing: only a `Loop` runs by itself, and only while something is going on.
//

import AppKit
import QuartzCore

// MARK: - The drawing

/// His lines, in the icon's own units: x from the middle of the card, y down from its top edge.
enum CueArt {
    static let size = CGSize(width: 79, height: 96)
    static let radius: CGFloat = 11.6
    static let outline: CGFloat = 5.8
    static let ruleY: CGFloat = 18
    static let ruleWidth: CGFloat = 6.6
    static let eyeX: CGFloat = 15.6
    static let eyeY: CGFloat = 42.4
    static let eye = CGSize(width: 9.8, height: 12.6)
    /// The light in his eyes: its radius, and where it sits from the middle of the eye.
    static let glint: CGFloat = 4.8
    static let glintAt = CGPoint(x: 2.4, y: -4.4)
    /// He leans round this point, low on the card.
    static let pivotY: CGFloat = 56
    static let shadowOffset: CGFloat = 4.5
    static let markPoint = CGPoint(x: 37, y: 4)
    static let stampPoint = CGPoint(x: 31, y: 63)

    static var card: CGPath {
        CGPath(roundedRect: CGRect(x: -size.width / 2, y: 0, width: size.width, height: size.height), cornerWidth: radius,
               cornerHeight: radius, transform: nil)
    }

    static var rule: CGPath { line([CGPoint(x: -37.5, y: ruleY), CGPoint(x: 37.5, y: ruleY)]) }

    static func ellipse(_ radii: CGSize) -> CGPath {
        CGPath(ellipseIn: CGRect(x: -radii.width, y: -radii.height, width: 2 * radii.width, height: 2 * radii.height), transform: nil)
    }

    /// Both eyes shut: resting on the line, or arched when he is happy.
    static func shutEyes(happy: Bool) -> CGPath {
        let path = CGMutablePath(), y: CGFloat = happy ? 45 : 42
        for x in [-eyeX, eyeX] {
            path.move(to: CGPoint(x: x - 9, y: y))
            path.addQuadCurve(to: CGPoint(x: x + 9, y: y), control: CGPoint(x: x, y: y + (happy ? -15 : 10)))
        }
        return path
    }

    /// What he hears, written on the card.
    static var words: CGPath {
        let path = CGMutablePath()
        for (y, waves) in [(CGFloat(68), 4), (81, 3)] {
            path.move(to: CGPoint(x: -26, y: y))
            for i in 0..<waves {
                let x = -26 + 13 * CGFloat(i)
                path.addQuadCurve(to: CGPoint(x: x + 13, y: y), control: CGPoint(x: x + 6.5, y: y + (i % 2 == 0 ? -6 : 6)))
            }
        }
        return path
    }

    static var check: CGPath { line([CGPoint(x: -7.5, y: 0.5), CGPoint(x: -2, y: 6.5), CGPoint(x: 8, y: -6)]) }

    static var bang: CGPath {
        let path = CGMutablePath()
        path.addPath(line([CGPoint(x: 0, y: -8), CGPoint(x: 0, y: 1.5)]))
        path.addPath(line([CGPoint(x: 0, y: 8), CGPoint(x: 0, y: 8.1)]))
        return path
    }

    static var question: CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -5, y: -4.5))
        path.addCurve(to: CGPoint(x: 5, y: -4.5), control1: CGPoint(x: -5, y: -11), control2: CGPoint(x: 5, y: -11))
        path.addCurve(to: CGPoint(x: 0, y: 2.5), control1: CGPoint(x: 5, y: -1), control2: CGPoint(x: 0, y: -1))
        path.addPath(line([CGPoint(x: 0, y: 8.5), CGPoint(x: 0, y: 8.6)]))
        return path
    }

    private static func line(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        return path
    }
}

// MARK: - Cue

@MainActor
final class CueFigure {
    enum Eyes { case open, shut, happy }
    /// The red mark at his corner.
    enum Mark { case bang, question }

    struct Face: Equatable {
        var eyes = Eyes.open
        /// How far he leans (degrees).
        var tilt: CGFloat = -6
        /// The red check on his card: something is done.
        var isStamped = false
        var mark: Mark?
        /// Words stand on his card (he is listening).
        var hasWords = false
    }

    /// How he moves, by what moves.
    enum Feel {
        /// He comes up, ducks, leans; a mark lands on him: well past its place and back.
        case hop
        /// He goes along with something else of the page.
        case quiet, far
        case eyes

        var length: TimeInterval {
            switch self {
            case .hop: 0.6
            case .quiet: InkSettle.T.quietLength
            case .far: InkSettle.T.panelLength
            case .eyes: 0.32
            }
        }

        func edge(from: CGFloat, to: CGFloat, velocity: CGFloat) -> SplitSpringMath.Edge {
            switch self {
            case .hop: .init(from: from, to: to, velocity: velocity, damping: 0.5, omega: 21)
            case .quiet: InkSettle.Feel.quiet.edge(from: from, to: to, velocity: velocity)
            case .far: InkSettle.Feel.far.edge(from: from, to: to, velocity: velocity)
            case .eyes: .init(from: from, to: to, velocity: velocity, damping: 0.8, omega: 26)
            }
        }
    }

    /// What goes on by itself until it is told to stop.
    enum Loop {
        /// Sways, half asleep.
        case sway
        /// Writes what it hears.
        case write
        /// Turns round, thinking.
        case turn
        /// Blinks now and then.
        case blink
        /// His eyes follow a pen that runs left and right (`penPeriod`).
        case followPen
    }

    /// One run of the pen along an edge and back.
    static let penPeriod: TimeInterval = 3.9
    /// Where on its way the pen is now: one clock for the pen and the eyes that follow it.
    static var penOffset: TimeInterval { CACurrentMediaTime().truncatingRemainder(dividingBy: penPeriod) }
    static let blinkLength: TimeInterval = 0.17
    private static let lidLength: TimeInterval = 0.08

    /// What he is drawn in (layer-backed).
    weak var view: NSView?
    /// As big as the view, y down.
    let canvas = ToastMotion.plainLayer()
    /// Everything he is, in the view's own coordinates.
    let stage = ToastMotion.plainLayer()

    // The edge he stands behind (his place, and how big he is), what it leaves to be seen, how far he is up, how he leans
    // and turns.
    private let ground = ToastMotion.plainLayer()
    private let opening = ToastMotion.plainLayer()
    private let lift = ToastMotion.plainLayer()
    private let sized = ToastMotion.plainLayer()
    private let lean = ToastMotion.plainLayer()
    private let body = ToastMotion.plainLayer()

    private let shadow = ToastMotion.plainLayer()
    private let sheet = CueFigure.shape(CueArt.card)
    private let rule = CueFigure.shape(CueArt.rule, width: CueArt.ruleWidth)
    private let border = CueFigure.shape(CueArt.card, width: CueArt.outline)
    private let words = CueFigure.shape(CueArt.words, width: 3.6)
    private let gaze = ToastMotion.plainLayer()
    private let eyes = [CueFigure.shape(CueArt.ellipse(CueArt.eye)), CueFigure.shape(CueArt.ellipse(CueArt.eye))]
    private let glints = [CueFigure.shape(CueArt.ellipse(CGSize(width: CueArt.glint, height: CueArt.glint))),
                          CueFigure.shape(CueArt.ellipse(CGSize(width: CueArt.glint, height: CueArt.glint)))]
    private let shut = CueFigure.shape(CueArt.shutEyes(happy: false), width: 5)
    private let stamp = CueFigure.shape(CueArt.ellipse(CGSize(width: 17, height: 17)), width: 5)
    private let check = CueFigure.shape(CueArt.check, width: 5)
    private let badge = CueFigure.shape(CueArt.ellipse(CGSize(width: 16, height: 16)), width: 5)
    private let badgeMark = CueFigure.shape(CueArt.bang, width: 5.5)

    private(set) var face = Face()
    /// Where he looks: -1 to 1 each way.
    private(set) var look = CGPoint.zero
    private(set) var place = (point: CGPoint.zero, scale: CGFloat(1))
    private(set) var up: CGFloat = 0
    private(set) var cutOff: CGFloat?
    private let castsShadow: Bool
    private var drawnShadow: (scale: CGFloat, dark: Bool, pixels: CGFloat)?

    /// The values that move, by layer and key path.
    private struct Key: Hashable {
        var layer: ObjectIdentifier
        var path: String
    }
    private var targets: [Key: CGFloat] = [:]
    private var runs: [Key: SplitSpringMath.Edge] = [:]

    private static func shape(_ path: CGPath, width: CGFloat = 0) -> CAShapeLayer {
        let shape = ToastMotion.shapeLayer(stroke: nil, width: width)
        shape.path = path
        return shape
    }

    init(castsShadow: Bool) {
        self.castsShadow = castsShadow
        canvas.addSublayer(stage)
        stage.addSublayer(ground)
        ground.addSublayer(opening)
        opening.addSublayer(lift)
        lift.addSublayer(sized)
        sized.addSublayer(lean)
        lean.position = CGPoint(x: 0, y: CueArt.pivotY)
        body.position = CGPoint(x: 0, y: -CueArt.pivotY)
        lean.addSublayer(body)
        for (index, eye) in eyes.enumerated() {
            eye.position = CGPoint(x: index == 0 ? -CueArt.eyeX : CueArt.eyeX, y: CueArt.eyeY)
            eye.addSublayer(glints[index])
            glints[index].position = CueArt.glintAt
            gaze.addSublayer(eye)
        }
        gaze.addSublayer(shut)
        shut.opacity = 0
        words.opacity = 0
        for layer in [shadow, sheet, rule, border, words, gaze] as [CALayer] { body.addSublayer(layer) }
        let stampPlace = ToastMotion.plainLayer()
        stampPlace.position = CueArt.stampPoint
        stampPlace.transform = CATransform3DMakeRotation(-8 * .pi / 180, 0, 0, 1)
        stampPlace.addSublayer(stamp)
        stamp.addSublayer(check)
        badge.position = CueArt.markPoint
        badge.addSublayer(badgeMark)
        sized.addSublayer(stampPlace)
        sized.addSublayer(badge)
        for layer in [stamp, badge] {
            set(layer, "transform.scale", to: Self.gone)
            layer.isHidden = true
        }
        set(lean, "transform.rotation.z", to: face.tilt * .pi / 180)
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
    func updateLoop() { mayLoop ? start() : stop(loop) }

    // MARK: Drawing

    /// From the view's layout: his layers stand in the view's coordinates.
    func layOut() {
        guard let view, let layer = view.layer else { return }
        quietly {
            if canvas.superlayer !== layer { layer.addSublayer(canvas) }
            // (AppKit turns the layer of a flipped view over itself. Asked before the view is in its window, it says it hasn't.)
            canvas.isGeometryFlipped = false
            canvas.frame = layer.bounds
            stage.frame = canvas.bounds
        }
        color()
    }

    func color() {
        guard let view else { return }
        let dark = AereTheme.Swatch.isDark(view.effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark), paper = AereTheme.Swatch.card.cgColor(dark: dark)
        let red = AereTheme.Swatch.accent.cgColor(dark: dark), pixels = view.window?.backingScaleFactor ?? 2
        quietly {
            sheet.fillColor = paper
            border.strokeColor = ink
            rule.strokeColor = red
            words.strokeColor = ink.copy(alpha: 0.6)
            eyes.forEach { $0.fillColor = ink }
            glints.forEach { $0.fillColor = paper }
            shut.strokeColor = ink
            (stamp.fillColor, stamp.strokeColor, check.strokeColor) = (paper, red, red)
            (badge.fillColor, badge.strokeColor, badgeMark.strokeColor) = (red, paper, paper)
            for shape in [sheet, rule, border, words, shut, stamp, check, badge, badgeMark] + eyes + glints where shape.contentsScale != pixels {
                shape.contentsScale = pixels
            }
            drawShadow(dark: dark, pixels: pixels)
        }
    }

    /// The checker shadow of Aere's cards, at the size he has.
    private func drawShadow(dark: Bool, pixels: CGFloat) {
        guard castsShadow, place.scale > 0, drawnShadow.map({ $0 != (place.scale, dark, pixels) }) ?? true else { return }
        drawnShadow = (place.scale, dark, pixels)
        let out = CueArt.outline / 2, off = CueArt.shadowOffset, scale = place.scale
        let area = CGRect(x: -CueArt.size.width / 2 + off, y: off, width: CueArt.size.width, height: CueArt.size.height).insetBy(dx: -out, dy: -out)
        let size = CGSize(width: ceil(area.width * scale * pixels), height: ceil(area.height * scale * pixels))
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: pixels, y: pixels)
        let round = (CueArt.radius + out) * scale
        ScribbleTexture.fillChecker(ctx, area: CGPath(roundedRect: CGRect(x: 0, y: 0, width: area.width * scale, height: area.height * scale),
                                                      cornerWidth: round, cornerHeight: round, transform: nil),
                                    color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        shadow.contents = ctx.makeImage()
        shadow.frame = area
    }

    // MARK: Poses

    /// He stands behind an edge at `point` (the middle of his card), `scale` of the icon's size. `feel` nil: at once.
    func stand(at point: CGPoint, scale: CGFloat, feel: Feel?) {
        guard point != place.point || scale != place.scale else { return }
        place = (point, scale)
        set(ground, "position.x", to: point.x, feel)
        set(ground, "position.y", to: point.y, feel)
        set(sized, "transform.scale", to: scale, feel)
        color()
    }

    /// Nothing of him shows lower than `y` under his edge (nil: nothing is cut off).
    func cut(at y: CGFloat?) {
        cutOff = y
        quietly {
            opening.masksToBounds = y != nil
            // (Its own coordinates are the edge's.)
            opening.frame = CGRect(x: -200, y: -400, width: 400, height: 400 + (y ?? 0))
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
        let old = face
        face = new
        if animated { fadeIfReduced() }
        let hop: Feel? = animated ? .hop : nil
        set(lean, "transform.rotation.z", to: new.tilt * .pi / 180, hop)
        if new.eyes != old.eyes { turnEyes(from: old.eyes, animated: animated) }
        if let mark = new.mark { quietly { badgeMark.path = mark == .bang ? CueArt.bang : CueArt.question } }
        if new.isStamped != old.isStamped { land(stamp, new.isStamped, hop) }
        if (new.mark == nil) != (old.mark == nil) { land(badge, new.mark != nil, hop) }
        if new.hasWords != old.hasWords { set(words, "opacity", to: new.hasWords ? 1 : 0, animated ? .quiet : nil) }
    }

    /// The size of a mark that isn't there (a layer's transform can't come back from nothing at all).
    private static let gone: CGFloat = 0.001

    /// A red mark comes or goes.
    private func land(_ layer: CALayer, _ on: Bool, _ feel: Feel?) {
        if on { quietly { layer.isHidden = false } }
        guard set(layer, "transform.scale", to: on ? 1 : Self.gone, on ? feel : feel.map { _ in .quiet }), !on else {
            return quietly { layer.isHidden = !on }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Feel.quiet.length) { [weak self, weak layer] in
            MainActor.assumeIsolated {
                guard let self, let layer, self.targets[Key(layer: ObjectIdentifier(layer), path: "transform.scale")] == Self.gone else { return }
                self.quietly { layer.isHidden = true }
            }
        }
    }

    private func turnEyes(from old: Eyes, animated: Bool) {
        let open = face.eyes == .open
        quietly {
            if !open { shut.path = CueArt.shutEyes(happy: face.eyes == .happy) }
            eyes.forEach { $0.opacity = open ? 1 : 0 }
            shut.opacity = open ? 0 : 1
        }
        for layer in eyes + [shut] { for key in ["lid", "lidFade", "blink"] { layer.removeAnimation(forKey: key) } }
        guard animated, canMove, (old == .open) != open else { return }
        for eye in eyes {
            eye.add(Self.keys("transform.scale.y", open ? [0.05, 1] : [1, 0.05], Self.lidLength), forKey: "lid")
            if !open { eye.add(Self.keys("opacity", [1, 1, 0], at: [0, 0.9, 1], Self.lidLength), forKey: "lidFade") }
        }
        if !open { shut.add(Self.keys("opacity", [0, 0, 1], at: [0, 0.9, 1], Self.lidLength), forKey: "lidFade") }
    }

    func blink() {
        guard canMove, face.eyes == .open else { return }
        eyes.forEach { $0.add(Self.keys("transform.scale.y", [1, 0.05, 0.05, 1], at: [0, 0.4, 0.55, 1], Self.blinkLength), forKey: "blink") }
    }

    func look(_ x: CGFloat, _ y: CGFloat, animated: Bool = true) {
        let to = CGPoint(x: min(1, max(-1, x)), y: min(1, max(-1, y)))
        // (The pointer moves many times a second; less than this isn't seen.)
        guard abs(to.x - look.x) > 0.03 || abs(to.y - look.y) > 0.03 || (to == .zero && look != .zero) else { return }
        look = to
        let feel: Feel? = animated ? .eyes : nil
        set(gaze, "position.x", to: Self.gazeX(to.x), feel)
        set(gaze, "position.y", to: 4.5 * to.y, feel)
        for glint in glints {
            set(glint, "position.x", to: Self.glintX(to.x), feel)
            set(glint, "position.y", to: CueArt.glintAt.y + (to.y > 0 ? 7 : 2) * to.y, feel)
        }
    }

    private static func gazeX(_ look: CGFloat) -> CGFloat { 5 * look }
    private static func glintX(_ look: CGFloat) -> CGFloat { CueArt.glintAt.x + 2.2 * look }

    /// Looks at a point of the view.
    func look(at point: CGPoint) {
        let width = CueArt.size.width * place.scale
        let dx = point.x - place.point.x, dy = point.y - (place.point.y - up + CueArt.eyeY * place.scale)
        let distance = max(1, hypot(dx, dy)), far = min(1, distance / (width * 1.1))
        look(dx / distance * far, dy / distance * far)
    }

    // MARK: What goes on by itself

    var loop: Loop? {
        didSet {
            guard loop != oldValue else { return }
            stop(oldValue)
            start()
        }
    }
    var isLooping: Bool { loopLayers(loop).contains { $0.animation(forKey: Self.loopKey) != nil } }
    private static let loopKey = "loop", joinKey = "join"

    private func loopLayers(_ loop: Loop?) -> [CALayer] {
        switch loop {
        case .sway: [lean]
        case .write: [words]
        case .turn: [body]
        case .blink: eyes
        case .followPen: [gaze] + glints
        case nil: []
        }
    }

    /// Goes on from where the loop has him.
    private func stop(_ loop: Loop?) {
        let layers = loopLayers(loop).filter { $0.animation(forKey: Self.loopKey) != nil }
        guard !layers.isEmpty else { return }
        layers.forEach { $0.removeAnimation(forKey: Self.joinKey) }
        let path = switch loop { case .sway: "transform.rotation.z"; case .followPen: "position.x"; default: "" }
        for layer in layers {
            let shown = path.isEmpty ? nil : (layer.presentation()?.value(forKeyPath: path) as? NSNumber).map { CGFloat($0.doubleValue) }
            layer.removeAnimation(forKey: Self.loopKey)
            guard let shown, canMove else { continue }
            run(layer, path, Feel.quiet.edge(from: shown, to: target(layer, path), velocity: 0), Feel.quiet.length)
        }
    }

    /// Starts the loop there is, if he may move and it doesn't run.
    func start() {
        guard let loop, mayLoop, !isLooping else { return }
        var pairs: [(CALayer, CAKeyframeAnimation)] = []
        switch loop {
        case .sway:
            let middle = face.tilt * .pi / 180, reach = CGFloat(2 * Double.pi / 180)
            pairs = [(lean, Self.wave("transform.rotation.z", 3.8) { middle + reach * $0 })]
        case .write:
            pairs = [(words, Self.keys("strokeEnd", [0, 1, 1], at: [0, 0.75, 1], 1.7))]
        case .turn:
            pairs = [(body, Self.keys("transform.scale.x", [1, 0.06, 1, 1], at: [0, 0.25, 0.5, 1], 1.1))]
        case .blink:
            pairs = eyes.map { ($0, Self.keys("transform.scale.y", [1, 1, 0.05, 1], at: [0, 0.92, 0.955, 1], 4.4)) }
        case .followPen:
            pairs = [(gaze, Self.wave("position.x", Self.penPeriod) { Self.gazeX(0.95 * $0) })]
                + glints.map { ($0, Self.wave("position.x", Self.penPeriod) { Self.glintX(0.95 * $0) }) }
        }
        for (layer, animation) in pairs {
            Self.repeats(animation)
            // (He gets there first.)
            if loop == .sway { animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + Feel.hop.length }
            guard loop == .followPen else {
                layer.add(animation, forKey: Self.loopKey)
                continue
            }
            // The pen may have been running for a while: his eyes go from where they look to where it is.
            let from = shown(layer, "position.x").value, wave = 0.95 * CGFloat(sin(Self.penOffset / Self.penPeriod * 2 * .pi))
            let off = from - (layer === gaze ? Self.gazeX(wave) : Self.glintX(wave))
            animation.timeOffset = Self.penOffset
            layer.add(animation, forKey: Self.loopKey)
            let edge = Feel.quiet.edge(from: off, to: 0, velocity: 0)
            let join = Self.keys("position.x", SplitSpringMath.times(Feel.quiet.length, rate: 60).map(edge.value), Feel.quiet.length)
            join.isAdditive = true
            layer.add(join, forKey: Self.joinKey)
        }
    }

    /// Runs until it is taken away, at a rate that is easy on the battery.
    static func repeats(_ animation: CAAnimation) {
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    }

    /// `value` of a sine, one whole wave long.
    static func wave(_ path: String, _ length: TimeInterval, _ value: (CGFloat) -> CGFloat) -> CAKeyframeAnimation {
        keys(path, (0...48).map { value(CGFloat(sin(Double($0) / 48 * 2 * .pi))) }, length)
    }

    static func keys(_ path: String, _ values: [CGFloat], at times: [Double]? = nil, _ length: TimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values.map { NSNumber(value: Double($0)) }
        animation.keyTimes = times?.map { NSNumber(value: $0) }
        animation.duration = length
        animation.calculationMode = .linear
        return animation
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
        quietly {
            layer.setValue(NSNumber(value: Double(value)), forKeyPath: path)
            // (It scales the depth too, and a picture of the layers leaves out a transform that isn't flat.)
            if path == "transform.scale" { layer.transform.m33 = 1 }
        }
        guard let feel, canMove, abs(now.value - value) > 0.001 || now.speed != 0 else {
            layer.removeAnimation(forKey: path)
            runs[key] = nil
            return false
        }
        run(layer, path, feel.edge(from: now.value, to: value, velocity: now.speed), feel.length)
        return true
    }

    private func run(_ layer: CALayer, _ path: String, _ edge: SplitSpringMath.Edge, _ length: TimeInterval) {
        runs[Key(layer: ObjectIdentifier(layer), path: path)] = edge
        layer.add(Self.keys(path, SplitSpringMath.times(length, rate: 60).map(edge.value), length), forKey: path)
    }

    /// What moves is there at once.
    func arrive() {
        for layer in [ground, sized, lift, lean, stamp, badge] {
            for key in runs.keys where key.layer == ObjectIdentifier(layer) {
                layer.removeAnimation(forKey: key.path)
                runs[key] = nil
            }
        }
    }

    /// Reduce Motion: what he shows now fades into what he shows next.
    func fadeIfReduced() {
        guard moves == false else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = AereMotion.reducedMaximum
        canvas.add(fade, forKey: "fade")
    }

    private func quietly(_ change: () -> Void) {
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
        figure.layOut()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        figure.layOut()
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
    func updateMotion() { figure.updateLoop() }

    private func stopListening() {
        listeners.forEach { $0.removeObserver($1) }
        listeners = []
    }

    isolated deinit { stopListening() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        figure.color()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        figure.color()
    }
}
