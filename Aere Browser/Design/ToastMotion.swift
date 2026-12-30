//
//  ToastMotion.swift
//  Aere Browser
//
//  (2026-12-17, Ink Pop, docs/features/toast-motion.md) How toasts and notices move: they spring in from their page edge,
//  their mark draws itself, each kind has one small flourish, and they sink away. Shared by the Copied toast, the page
//  notice, the Undo toasts, the AI notice, the zoom indicator, the in-page banners and the shared Space offer.
//
//  Rules (the spec's):
//  - Core Animation only: spring / basic / keyframe animations on layers, run by the render server. No display link,
//    no redraw per frame. Flourish layers are temporary sublayers, removed by one timer when their run is over.
//  - Model state never waits: an entrance is visual (the layer's model is already final), and an exit plays on a
//    *ghost* (a bitmap of the toast plus copies of its mark layers, in a plain layer of the host) while the real view
//    is hidden or removed at once, exactly when it was before.
//  - Gates: nothing under the XCTest host unless `AereMotion.durationOverride` > 0, nothing while the window is not on
//    screen. Reduce Motion: a short fade in, marks already drawn, no flourish, a fade out.
//
//  Marks are `CAShapeLayer`s (`ToastInk`) in the view's own y-down coordinates, built from the same ScribblePen points
//  as before, so a stroke can draw itself (`strokeEnd`). Their colours follow the appearance (`ToastInk.restyle`).
//

import AppKit
import SwiftUI
import QuartzCore

// MARK: - Numbers

/// The pure curves behind the motion (the mockup's functions), shared by the animations and the unit tests.
nonisolated enum ToastMotionMath {
    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    static func easeIn(_ x: Double) -> Double { pow(clamp(x), 3) }
    static func easeOut(_ x: Double) -> Double { 1 - pow(1 - clamp(x), 3) }
    static func easeInOut(_ x: Double) -> Double {
        let x = clamp(x)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    /// An underdamped spring's step response (0 → 1), as CASpringAnimation runs it.
    static func spring(_ t: Double, zeta: Double, omega: Double) -> Double {
        guard t > 0 else { return 0 }
        let wd = omega * (1 - zeta * zeta).squareRoot()
        return 1 - exp(-zeta * omega * t) * (cos(wd * t) + (zeta * omega / wd) * sin(wd * t))
    }

    /// CASpringAnimation's parameters for a damping ratio and natural frequency (mass 1).
    static func springParameters(zeta: Double, omega: Double) -> (mass: Double, stiffness: Double, damping: Double) {
        (1, omega * omega, 2 * zeta * omega)
    }

    /// The problem head-shake's x offset (points) `t` seconds after it starts.
    static func shake(_ t: Double) -> Double { t <= 0 ? 0 : 6 * exp(-5.5 * t) * sin(2 * .pi * 7.5 * t) }

    /// The blocked-window glyph's "nope" (points).
    static func nope(_ t: Double) -> Double { t <= 0 ? 0 : 2.5 * exp(-7 * t) * sin(2 * .pi * 9 * t) }

    /// How high (points, up) waiting dot `index` is at `t`.
    static func wave(_ t: Double, index: Int, hz: Double, height: Double) -> Double {
        height * max(0, sin(2 * .pi * hz * t - Double(index) * 0.75))
    }

    /// Undo's hop (points, up).
    static func hop(_ t: Double, duration: Double, height: Double) -> Double { height * sin(.pi * clamp(t / duration)) }

    /// `count` + 1 values of `f` over 0...duration (a keyframe animation's values).
    static func samples(duration: Double, count: Int, _ f: (Double) -> Double) -> [Double] {
        (0...count).map { f(duration * Double($0) / Double(count)) }
    }

    /// The part of an Undo toast's message the red strike goes through: the first quoted name (“…”) of a deletion
    /// ("Deleted …" / "Removed …"); nil when there is no deletion or no complete quote.
    static func strikeRange(in message: String) -> Range<String.Index>? {
        message.hasPrefix("Deleted ") || message.hasPrefix("Removed ") ? quotedName(in: message) : nil
    }

    /// The first “…” in `message`, with its quotes.
    static func quotedName(in message: String) -> Range<String.Index>? {
        guard let open = message.firstIndex(of: "“") else { return nil }
        guard let close = message[message.index(after: open)...].firstIndex(of: "”") else { return nil }
        return open..<message.index(after: close)
    }

    /// As much of `message` as `width` has room for: its quoted name gives way first, in the middle (a file's ending says what
    /// it is), then all that stands before a second sentence, which says what became of the thing.
    static func fitted(_ message: String, width: Double, measure: (String) -> Double) -> String {
        guard measure(message) > width, let quoted = quotedName(in: message) else { return message }
        let name = Array(message[quoted].dropFirst().dropLast())
        func short(_ kept: Int) -> String {
            let end = name.last == "…" ? 0 : kept / 3  // (cut off before already)
            return "\(message[..<quoted.lowerBound])“\(String(name.prefix(kept - end)))…\(String(name.suffix(end)))”\(message[quoted.upperBound...])"
        }
        // The most letters that fit, of at least three.
        var (fits, tooMany) = (2, name.count)
        while tooMany - fits > 1 {
            let kept = (fits + tooMany) / 2
            if measure(short(kept)) <= width { fits = kept } else { tooMany = kept }
        }
        if fits > 2 { return short(fits) }
        let rest = message[quoted.upperBound...]
        return rest.range(of: ". ").map { String(rest[$0.upperBound...]) } ?? message
    }
}

// MARK: - Gates, building blocks, counters

@MainActor
enum ToastMotion {
    nonisolated struct Plan: Equatable, Sendable {
        /// Reduce Motion: fades only, marks already drawn, no flourish.
        let reduced: Bool
    }

    /// The edge a toast comes from (and sinks back toward); `none` pops in place (the zoom indicator).
    enum Edge { case top, bottom, none }

    typealias T = AereMotion.Timing.Toast

    /// The gate, as a pure function (unit tests).
    nonisolated static func decide(windowOnScreen: Bool, occluded: Bool, isXCTestHost: Bool, durationOverride: TimeInterval?,
                                   reduceMotion: Bool) -> Plan? {
        guard windowOnScreen else { return nil }
        if let durationOverride {
            guard durationOverride > 0 else { return nil }
        } else if isXCTestHost || occluded {
            return nil
        }
        return Plan(reduced: reduceMotion)
    }

    /// nil = no motion at all (the XCTest host without the hook, a window that isn't on screen).
    static func plan(for view: NSView) -> Plan? {
        let window = view.window
        return decide(windowOnScreen: window.map { $0.isVisible && !$0.isMiniaturized } ?? false,
                      occluded: !(window?.occlusionState.contains(.visible) ?? false),
                      isXCTestHost: AereLaunchOptions.current.isXCTestHost,
                      durationOverride: AereMotion.durationOverride, reduceMotion: AereTheme.reduceMotion)
    }

    // MARK: Counters and test hooks

    private(set) static var entranceCount = 0
    private(set) static var pulseCount = 0
    private(set) static var exitCount = 0
    /// The ghost layers' name (tests find them in the host's layer).
    static let ghostName = "aere.toastGhost"
    static let flourishName = "aere.toastFlourish"
    /// Animation keys (tests read them on the toast's layer).
    static let entranceKey = "aere.toast.entrance"
    static let fadeKey = "aere.toast.fade"
    static let pulseKey = "aere.toast.pulse"

    /// Temporary layers (ghosts and flourishes) still in a host, each removed by its own timer.
    private static var temporaries: [Int: CALayer] = [:]
    private static var nextToken = 0
    static var liveGhostCount: Int { temporaries.values.filter { $0.name == ghostName }.count }
    static var liveFlourishCount: Int { temporaries.values.filter { $0.name == flourishName }.count }

    static func noteEntrance() { entranceCount += 1 }
    static func notePulse() { pulseCount += 1 }
    static func noteExit() { exitCount += 1 }

    /// Puts `layer` in `host` and takes it out after `lifetime` (or at `finishAll`).
    static func addTemporary(_ layer: CALayer, to host: CALayer, lifetime: TimeInterval) {
        if layer.name == nil { layer.name = flourishName }
        host.addSublayer(layer)
        nextToken += 1
        let token = nextToken
        temporaries[token] = layer
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime + 0.05) {
            MainActor.assumeIsolated { removeTemporary(token) }
        }
    }

    private static func removeTemporary(_ token: Int) {
        guard let layer = temporaries.removeValue(forKey: token) else { return }
        layer.removeAllAnimations()
        layer.removeFromSuperlayer()
    }

    /// Tests: every ghost and flourish goes now.
    static func finishAll() {
        for token in Array(temporaries.keys) { removeTemporary(token) }
    }

    // MARK: Building blocks

    static let easeIn = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.67, 0)
    static let easeOut = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1)
    static let easeInOut = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
    static let linear = CAMediaTimingFunction(name: .linear)

    /// No implicit animations on layers this file makes.
    static let noActions: [String: CAAction] = [
        "strokeEnd": NSNull(), "strokeStart": NSNull(), "path": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull(),
        "opacity": NSNull(), "position": NSNull(), "bounds": NSNull(), "transform": NSNull(), "contents": NSNull(),
        "hidden": NSNull(), "sublayers": NSNull(), "frame": NSNull(), "backgroundColor": NSNull(),
    ]

    static func plainLayer() -> CALayer {
        let layer = CALayer()
        layer.actions = noActions
        return layer
    }

    static func shapeLayer(stroke: CGColor?, fill: CGColor? = nil, width: CGFloat = AereTheme.marker) -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.actions = noActions
        shape.strokeColor = stroke
        shape.fillColor = fill
        shape.lineWidth = width
        shape.lineCap = .round
        shape.lineJoin = .round
        return shape
    }

    /// Adds `animation` to `layer`, starting `delay` seconds from now (held at its first value until then, unless
    /// `unseenUntilStart`: then the layer keeps its model value, opacity 0 for a burst, ripple or floating copy, so it
    /// isn't seen before its moment; play-test finding).
    static func add(_ animation: CAAnimation, to layer: CALayer, key: String, delay: TimeInterval = 0,
                    unseenUntilStart: Bool = false) {
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        if delay > 0, !unseenUntilStart { animation.fillMode = .backwards }
        layer.add(animation, forKey: key)
    }

    static func basic(_ keyPath: String, from: Any?, to: Any?, duration: TimeInterval,
                      timing: CAMediaTimingFunction = easeInOut) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        return animation
    }

    static func spring(_ keyPath: String, from: Any?, to: Any?, zeta: Double, omega: Double,
                       duration: TimeInterval) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        let p = ToastMotionMath.springParameters(zeta: zeta, omega: omega)
        animation.mass = p.mass
        animation.stiffness = p.stiffness
        animation.damping = p.damping
        animation.initialVelocity = 0
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        return animation
    }

    /// A keyframe run of `f` sampled `count` times over `duration` (additive: on top of the layer's other motion).
    static func sampled(_ keyPath: String, duration: TimeInterval, count: Int = 48, additive: Bool = true,
                        _ f: (Double) -> Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = ToastMotionMath.samples(duration: duration, count: count, f).map { NSNumber(value: $0) }
        animation.duration = duration
        animation.isAdditive = additive
        animation.calculationMode = .linear
        return animation
    }

    /// `shape` draws itself (strokeEnd 0 → 1) from `delay`.
    static func draw(_ shape: CAShapeLayer, delay: TimeInterval, duration: TimeInterval,
                     timing: CAMediaTimingFunction = easeInOut, key: String = "aere.toast.draw") {
        add(basic("strokeEnd", from: 0, to: 1, duration: duration, timing: timing), to: shape, key: key, delay: delay)
    }

    /// A dot (filled circle) layer whose anchor is its centre, so it can scale and drop about it.
    static func dotLayer(center: CGPoint, radius: CGFloat, color: CGColor?) -> CAShapeLayer {
        let dot = shapeLayer(stroke: nil, fill: color, width: 0)
        dot.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        dot.position = center
        dot.path = CGPath(ellipseIn: dot.bounds, transform: nil)
        return dot
    }

    /// `count` short ink ticks bursting out of a circle round `center` (the download landing's burst), in `host`
    /// (y-down coordinates), from `delay`.
    static func burst(in host: CALayer, center: CGPoint, count: Int, inner: CGFloat, length: CGFloat, color: CGColor,
                      width: CGFloat = 2, delay: TimeInterval) {
        func rays(_ a: CGFloat, _ b: CGFloat) -> CGPath {
            let path = CGMutablePath()
            for i in 0..<count {
                let angle = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / CGFloat(count) + 0.3
                path.move(to: CGPoint(x: center.x + cos(angle) * a, y: center.y + sin(angle) * a))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * b, y: center.y + sin(angle) * b))
            }
            return path
        }
        let shape = shapeLayer(stroke: color, width: width)
        shape.frame = host.bounds
        let start = rays(inner, inner + length + 1.5), end = rays(inner + 10, inner + 11.5)
        shape.path = end
        shape.opacity = 0
        add(basic("path", from: start, to: end, duration: T.burst, timing: easeOut), to: shape, key: "aere.toast.burst", delay: delay)
        add(basic("opacity", from: 1, to: 0, duration: T.burst, timing: easeIn), to: shape, key: "aere.toast.burstFade", delay: delay,
            unseenUntilStart: true)
        addTemporary(shape, to: host, lifetime: delay + T.burst)
    }

    /// The four-point sparkle of the Sort Lines mark, centred on 0,0.
    static func sparklePath(size s: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -s))
        path.addQuadCurve(to: CGPoint(x: s, y: 0), control: .zero)
        path.addQuadCurve(to: CGPoint(x: 0, y: s), control: .zero)
        path.addQuadCurve(to: CGPoint(x: -s, y: 0), control: .zero)
        path.addQuadCurve(to: CGPoint(x: 0, y: -s), control: .zero)
        path.closeSubpath()
        return path
    }

    // MARK: Rolling a number

    /// Rolls `old` out and `new` in over `rect` of `host` (a view's ink root, y-down), on a patch of `face`: two small
    /// text layers slide, nothing is drawn or read back (the countdown changes every second). The text starts at
    /// (`textLeft`, `textTop`); `up` sends the old text up. Returns the temporary clip (a newer roll removes an older one).
    @discardableResult
    static func rollText(_ old: String, to new: String, font: NSFont, color: CGColor, face: CGColor, in rect: CGRect,
                         textLeft: CGFloat, textTop: CGFloat, host: CALayer, up: Bool, duration: TimeInterval, scale: CGFloat,
                         centered: Bool = false, replacing previous: CALayer? = nil) -> CALayer {
        if let previous, previous.superlayer != nil { previous.removeAllAnimations(); previous.removeFromSuperlayer() }
        let clip = plainLayer()
        clip.frame = rect
        clip.masksToBounds = true
        clip.backgroundColor = face
        clip.zPosition = 20
        let travel = rect.height
        // An NSColor (AppKit's key; a CGColor there would draw black or crash).
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: color) ?? NSColor.labelColor]
        for (text, from, to) in [(old, 0.0, up ? -travel : travel), (new, up ? travel : -travel, 0.0)] {
            let layer = CATextLayer()
            layer.actions = noActions
            layer.contentsScale = scale
            layer.string = NSAttributedString(string: text, attributes: attributes)
            // Centred: each text in the middle of the clip (a number whose width changes); else from `textLeft`.
            layer.alignmentMode = centered ? .center : .left
            layer.frame = centered ? CGRect(x: 0, y: textTop - rect.minY, width: rect.width, height: rect.height)
                : CGRect(x: textLeft - rect.minX, y: textTop - rect.minY, width: rect.maxX - textLeft, height: rect.height)
            let y = layer.position.y
            layer.position.y = y + to
            add(basic("position.y", from: y + from, to: y + to, duration: duration), to: layer, key: "aere.toast.roll")
            clip.addSublayer(layer)
        }
        addTemporary(clip, to: host, lifetime: duration)
        return clip
    }

    /// A bitmap of `rect` of `view` (its drawing and its subviews).
    static func snapshot(_ view: NSView, rect: NSRect) -> CGImage? {
        guard rect.width >= 1, rect.height >= 1, let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: rep)
        return rep.cgImage
    }
}

// MARK: - Marks

/// A toast's hand-drawn marks as shape layers over its drawing, in the view's own coordinates (y-down: AppKit gives
/// a flipped view's layer y-down geometry, so the root is not flipped again). Colours are swatches, re-read on an
/// appearance change.
@MainActor
final class ToastInk {
    private weak var view: NSView?
    let root = ToastMotion.plainLayer()
    private(set) var shapes: [CAShapeLayer] = []
    private var swatches: [ObjectIdentifier: (swatch: AereTheme.Swatch, fill: Bool, fullSize: Bool)] = [:]

    init(view: NSView) {
        self.view = view
        root.name = "aere.toastInk"
        root.zPosition = 10
    }

    var dark: Bool { AereTheme.Swatch.isDark(view?.effectiveAppearance ?? NSApp.effectiveAppearance) }
    func color(_ swatch: AereTheme.Swatch) -> CGColor { swatch.cgColor(dark: dark) }

    /// Puts the root in the view's layer, as big as the view. From the view's layout.
    func attach() {
        guard let view else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if root.superlayer !== layer { layer.addSublayer(root) }
        root.isGeometryFlipped = false
        root.frame = layer.bounds
        for shape in shapes where swatches[ObjectIdentifier(shape)]?.fullSize == true { shape.frame = root.bounds }
        CATransaction.commit()
    }

    /// A stroked mark the size of the view (its path in the view's coordinates), or of `group` (its path in the
    /// group's coordinates).
    func stroke(_ swatch: AereTheme.Swatch, width: CGFloat = AereTheme.marker, in group: CALayer? = nil) -> CAShapeLayer {
        let shape = ToastMotion.shapeLayer(stroke: color(swatch), width: width)
        shape.frame = (group ?? root).bounds
        register(shape, swatch: swatch, fill: false, fullSize: group == nil, parent: group)
        return shape
    }

    /// A filled dot (its own bounds, so it can scale and move about its centre; place it with `position`).
    func dot(_ swatch: AereTheme.Swatch, radius: CGFloat, in group: CALayer? = nil) -> CAShapeLayer {
        let dot = ToastMotion.dotLayer(center: .zero, radius: radius, color: color(swatch))
        register(dot, swatch: swatch, fill: true, fullSize: false, parent: group)
        return dot
    }

    /// A plain layer for marks that move together (a glyph): place it with `bounds` and `position`.
    func group() -> CALayer {
        let layer = ToastMotion.plainLayer()
        root.addSublayer(layer)
        return layer
    }

    private func register(_ shape: CAShapeLayer, swatch: AereTheme.Swatch, fill: Bool, fullSize: Bool, parent: CALayer?) {
        (parent ?? root).addSublayer(shape)
        shapes.append(shape)
        swatches[ObjectIdentifier(shape)] = (swatch, fill, fullSize)
    }

    func setSwatch(_ swatch: AereTheme.Swatch, of shape: CAShapeLayer) {
        guard let entry = swatches[ObjectIdentifier(shape)] else { return }
        swatches[ObjectIdentifier(shape)] = (swatch, entry.fill, entry.fullSize)
        restyle()
    }

    func swatch(of shape: CAShapeLayer) -> AereTheme.Swatch? { swatches[ObjectIdentifier(shape)]?.swatch }

    /// Every mark in the current appearance's colours.
    func restyle() {
        let dark = self.dark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in shapes {
            guard let entry = swatches[ObjectIdentifier(shape)] else { continue }
            if entry.fill { shape.fillColor = entry.swatch.cgColor(dark: dark) } else { shape.strokeColor = entry.swatch.cgColor(dark: dark) }
        }
        CATransaction.commit()
    }

    /// Every mark at rest (fully drawn, no motion left).
    func settle() {
        for shape in shapes { shape.removeAllAnimations() }
        root.sublayers?.filter { $0.name == ToastMotion.flourishName }.forEach { $0.removeAllAnimations() }
    }
}

// MARK: - Ghost

/// The picture an exit plays on: a bitmap of the toast and copies of its marks, in a plain layer of the host at the
/// toast's place. Removes itself.
@MainActor
struct ToastGhost {
    let layer: CALayer
    /// In the toast view's coordinates (y-down for a flipped view).
    let ink: CALayer
    /// The marks' copies, by the original's identity.
    let copies: [ObjectIdentifier: CAShapeLayer]
    /// True when y grows downward in `layer`'s parent (the host).
    let hostFlipped: Bool

    func copy(of shape: CAShapeLayer) -> CAShapeLayer? { copies[ObjectIdentifier(shape)] }

    /// "Visually up by `points`" in the host's y.
    func up(_ points: CGFloat) -> CGFloat { hostFlipped ? -points : points }
}

// MARK: - Motor

/// One toast's motion: the entrance (or pulse) at its next layout, the exit on a ghost, and its marks.
@MainActor
final class ToastMotor {
    typealias T = AereMotion.Timing.Toast

    struct Show {
        let plan: ToastMotion.Plan
        /// Shown again while it was still visible (a pulse instead of the entrance).
        let again: Bool
        let dark: Bool
    }

    private weak var view: NSView?
    let edge: ToastMotion.Edge
    let ink: ToastInk
    /// The card's face in the view (the spring grows out of the middle of its edge).
    var face: (NSView) -> NSRect
    /// What a ghost pictures (the face and its checker shadow).
    var picture: (NSView) -> NSRect
    private var pending: (again: Bool, flourish: (Show) -> Void)?

    init(view: NSView, edge: ToastMotion.Edge, face: @escaping (NSView) -> NSRect = { $0.bounds },
         picture: @escaping (NSView) -> NSRect = { $0.bounds }) {
        self.view = view
        self.edge = edge
        self.face = face
        self.picture = picture
        ink = ToastInk(view: view)
        view.wantsLayer = true
    }

    /// The toast is showing now (on screen, not hidden): a show now is a show *again*.
    var isShowing: Bool {
        guard let view, let window = view.window, window.isVisible, view.superview != nil else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    /// Plays the entrance (or, `again`, the pulse) at the view's next layout, then `flourish` adds the kind's own
    /// motion. The model is final already: this is all visual.
    func show(again: Bool, flourish: @escaping (Show) -> Void = { _ in }) {
        // Shown twice before its first layout: still the entrance (the newest flourish), never a pulse of nothing.
        pending = (again && (pending?.again ?? true), flourish)
        view?.needsLayout = true
    }

    /// No entrance after all (hidden before it was laid out).
    func cancelShow() { pending = nil }

    /// From the view's `layout()`, after its marks have their paths.
    func layoutDidFinish() {
        ink.attach()
        guard let (again, flourish) = pending, let view else { return }
        pending = nil
        guard !view.isHiddenOrHasHiddenAncestor, let plan = ToastMotion.plan(for: view), let layer = view.layer else {
            ink.settle()
            return
        }
        ink.settle()
        if plan.reduced {
            if !again {
                ToastMotion.add(ToastMotion.basic("opacity", from: 0, to: 1, duration: T.reducedIn, timing: ToastMotion.linear),
                                to: layer, key: ToastMotion.fadeKey)
            }
            ToastMotion.noteEntrance()
            return
        }
        if again { pulse(layer) } else { entrance(layer) }
        flourish(Show(plan: plan, again: again, dark: ink.dark))
    }

    /// The host's (superview's) y grows downward.
    private var hostFlipped: Bool { view?.superview?.isFlipped ?? true }

    /// A point of the face's edge in the host layer's coordinates, relative to the view layer's anchor.
    private func pivot(_ layer: CALayer, edge: ToastMotion.Edge) -> CGPoint {
        guard let view, let superview = view.superview else { return .zero }
        let f = superview.convertToLayer(view.convert(face(view), to: superview))
        let y: CGFloat
        switch edge {
        case .top: y = hostFlipped ? f.minY : f.maxY
        case .bottom: y = hostFlipped ? f.maxY : f.minY
        case .none: y = f.midY
        }
        return CGPoint(x: f.midX - layer.position.x, y: y - layer.position.y)
    }

    /// `scale` about `d` (relative to the anchor), then moved by `dy`.
    private static func transform(scale: CGFloat, about d: CGPoint, dy: CGFloat = 0) -> CATransform3D {
        var t = CATransform3DMakeTranslation(d.x, d.y + dy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        return CATransform3DTranslate(t, -d.x, -d.y, 0)
    }

    private func entrance(_ layer: CALayer) {
        ToastMotion.noteEntrance()
        let from: CATransform3D
        let zeta: Double, omega: Double
        switch edge {
        case .none:
            from = Self.transform(scale: T.zoomFrom, about: pivot(layer, edge: .none))
            zeta = T.zoomDamping
            omega = T.zoomOmega
        case .top, .bottom:
            // Comes from its edge: a top toast drops (starts above), a bottom one rises (starts below).
            let down: CGFloat = hostFlipped ? 1 : -1
            let dy = (edge == .top ? -1 : 1) * down * T.entranceDistance
            from = Self.transform(scale: T.entranceScale, about: pivot(layer, edge: edge), dy: dy)
            zeta = T.springDamping
            omega = T.springOmega
        }
        let spring = ToastMotion.spring("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: CATransform3DIdentity),
                                        zeta: zeta, omega: omega, duration: T.settle)
        ToastMotion.add(spring, to: layer, key: ToastMotion.entranceKey)
        ToastMotion.add(ToastMotion.basic("opacity", from: 0, to: 1, duration: T.entranceFade, timing: ToastMotion.linear),
                        to: layer, key: ToastMotion.fadeKey)
    }

    private func pulse(_ layer: CALayer) {
        ToastMotion.notePulse()
        let d = pivot(layer, edge: .none)
        // Additive: on top of an entrance that is still springing (shown again within its first 0.45 s), not
        // instead of it.
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = [CATransform3DIdentity, Self.transform(scale: T.pulseScale, about: d), CATransform3DIdentity]
            .map { NSValue(caTransform3D: $0) }
        animation.isAdditive = true
        animation.keyTimes = [0, 0.4, 1]
        animation.timingFunctions = [ToastMotion.easeOut, ToastMotion.easeInOut]
        animation.duration = T.pulse
        ToastMotion.add(animation, to: layer, key: ToastMotion.pulseKey)
    }

    /// A head-shake on the toast (the problem flourish).
    func shake(delay: TimeInterval) {
        guard let layer = view?.layer else { return }
        ToastMotion.add(ToastMotion.sampled("transform.translation.x", duration: T.shake, ToastMotionMath.shake),
                        to: layer, key: "aere.toast.shake", delay: delay)
    }

    // MARK: Exit

    /// Hides or removes the toast at once (`hide`) and, when motion is allowed, plays its exit on a ghost. `extra`
    /// adds to the ghost before it leaves (Undo's flourish) and returns how long the exit waits for it.
    /// `hide` nil: the caller is taking the view away right now (from `viewWillMove(toSuperview: nil)`). When `hide`
    /// leaves the toast on screen after all (an Undo whose owner keeps it), there is no ghost. A toast whose entrance
    /// never played (shown and taken away before its first layout) has nothing to leave from: no ghost either.
    func leave(extra: ((ToastGhost, Bool) -> TimeInterval)? = nil, hide: (() -> Void)?) {
        let neverShown = pending.map { !$0.again } ?? false
        pending = nil
        guard !neverShown, let view, let superview = view.superview, superview.layer != nil, isShowing,
              let plan = ToastMotion.plan(for: view), let picture = takePicture(view, in: superview) else {
            hide?()
            return
        }
        if let hide {
            hide()
            guard self.view == nil || view.superview == nil || view.isHiddenOrHasHiddenAncestor else { return }
        }
        let ghost = makeGhost(picture)
        ToastMotion.noteExit()
        let layer = ghost.layer
        let hostLayer = picture.host
        if plan.reduced {
            layer.opacity = 0
            ToastMotion.add(ToastMotion.basic("opacity", from: 1, to: 0, duration: T.reducedOut, timing: ToastMotion.linear),
                            to: layer, key: "aere.toast.exitFade")
            ToastMotion.addTemporary(layer, to: hostLayer, lifetime: T.reducedOut)
            return
        }
        let wait = extra?(ghost, ink.dark) ?? 0
        let sink: CGFloat
        switch edge {
        case .top: sink = ghost.up(T.exitDistance)
        case .bottom: sink = -ghost.up(T.exitDistance)
        case .none: sink = 0
        }
        var end = CATransform3DMakeTranslation(0, sink, 0)
        end = CATransform3DScale(end, T.exitScale, T.exitScale, 1)
        layer.opacity = 0
        ToastMotion.add(ToastMotion.basic("transform", from: NSValue(caTransform3D: CATransform3DIdentity),
                                          to: NSValue(caTransform3D: end), duration: T.exit, timing: ToastMotion.easeIn),
                        to: layer, key: "aere.toast.exit", delay: wait)
        ToastMotion.add(ToastMotion.basic("opacity", from: 1, to: 0, duration: T.exit, timing: ToastMotion.easeIn),
                        to: layer, key: "aere.toast.exitFade", delay: wait)
        ToastMotion.addTemporary(layer, to: hostLayer, lifetime: wait + T.exit)
    }

    /// What a ghost needs, read while the toast is still in place: its bitmap, frames and the marks as drawn now.
    struct Picture {
        let host: CALayer
        let image: CGImage
        let frame: CGRect
        let inkFrame: CGRect
        let hostFlipped: Bool
        let inkFlipped: Bool
        let marks: [Mark]
    }

    struct Mark {
        let shape: CAShapeLayer
        let position: CGPoint
        let opacity: Float
        let strokeEnd: CGFloat
    }

    private func takePicture(_ view: NSView, in superview: NSView) -> Picture? {
        guard let hostLayer = superview.layer else { return nil }
        let rect = picture(view).intersection(view.bounds)
        guard let image = ToastMotion.snapshot(view, rect: rect) else { return nil }
        let hostFlipped = superview.isFlipped
        let frame = superview.convertToLayer(view.convert(rect, to: superview))
        let viewFrame = superview.convertToLayer(view.convert(view.bounds, to: superview))
        let marks = ink.shapes.filter { !$0.isHidden }.map { shape in
            Mark(shape: shape, position: shape.superlayer.map { ink.root.convert(shape.position, from: $0) } ?? shape.position,
                 opacity: (shape.presentation()?.opacity ?? shape.opacity) * (shape.superlayer?.opacity ?? 1),
                 strokeEnd: shape.presentation()?.strokeEnd ?? shape.strokeEnd)
        }
        return Picture(host: hostLayer, image: image, frame: frame, inkFrame: viewFrame.offsetBy(dx: -frame.minX, dy: -frame.minY),
                       hostFlipped: hostFlipped, inkFlipped: hostFlipped != view.isFlipped, marks: marks)
    }

    private func makeGhost(_ picture: Picture) -> ToastGhost {
        let ghost = ToastMotion.plainLayer()
        ghost.name = ToastMotion.ghostName
        // The anchor on the edge it sinks toward, so it shrinks toward it.
        let topY: CGFloat = picture.hostFlipped ? 0 : 1
        switch edge {
        case .top: ghost.anchorPoint = CGPoint(x: 0.5, y: topY)
        case .bottom: ghost.anchorPoint = CGPoint(x: 0.5, y: 1 - topY)
        case .none: ghost.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        }
        ghost.frame = picture.frame
        ghost.contents = picture.image
        ghost.contentsGravity = .resize
        ghost.contentsScale = view?.window?.backingScaleFactor ?? 2
        ghost.zPosition = 1000
        // The marks, in the view's coordinates.
        let ink = ToastMotion.plainLayer()
        ink.isGeometryFlipped = picture.inkFlipped
        ink.frame = picture.inkFrame
        ghost.addSublayer(ink)
        var copies: [ObjectIdentifier: CAShapeLayer] = [:]
        for mark in picture.marks {
            let shape = mark.shape
            let copy = ToastMotion.shapeLayer(stroke: shape.strokeColor, fill: shape.fillColor, width: shape.lineWidth)
            copy.lineDashPattern = shape.lineDashPattern
            copy.path = shape.path
            copy.bounds = shape.bounds
            copy.anchorPoint = shape.anchorPoint
            copy.position = mark.position
            copy.transform = shape.transform
            copy.opacity = mark.opacity
            copy.strokeEnd = mark.strokeEnd
            ink.addSublayer(copy)
            copies[ObjectIdentifier(shape)] = copy
        }
        return ToastGhost(layer: ghost, ink: ink, copies: copies, hostFlipped: picture.hostFlipped)
    }
}

// MARK: - Shared marks and flourishes

/// The status marks toasts share (the same ScribblePen points the card painter drew), and their flourishes.
@MainActor
enum ToastMarks {
    typealias T = AereMotion.Timing.Toast

    /// The tick: a short stroke down to `x.1`, a long one up to `x.2`, about `midY`.
    static func tick(x: (CGFloat, CGFloat, CGFloat), midY: CGFloat, seed: Int) -> CGPath {
        let points = ScribblePen.linePoints(from: CGPoint(x: x.0, y: midY), to: CGPoint(x: x.1, y: midY + 4), seed: seed,
                                            wobble: 0.3, step: 2)
            + ScribblePen.linePoints(from: CGPoint(x: x.1, y: midY + 4), to: CGPoint(x: x.2, y: midY - 6), seed: seed + 1,
                                     wobble: 0.3, step: 3)
        return ScribblePen.curve(through: points).cgPath
    }

    /// The problem mark, an "!": a bar from the face's top down to above the dot (`dotCenter`).
    static func problem(x: CGFloat, in face: CGRect, seed: Int) -> (bar: CGPath, dotCenter: CGPoint) {
        let points = ScribblePen.linePoints(from: CGPoint(x: x, y: face.minY + 9), to: CGPoint(x: x, y: face.maxY - 15),
                                            seed: seed, wobble: 0.4, step: 4)
        return (ScribblePen.curve(through: points).cgPath, CGPoint(x: x, y: face.maxY - 9.5))
    }

    static let problemDotRadius: CGFloat = 1.7

    /// The problem flourish: the card shakes its head, the bar draws, the dot pops in under it.
    static func problemFlourish(_ motor: ToastMotor, bar: CAShapeLayer, dot: CAShapeLayer, again: Bool) {
        if !again { motor.shake(delay: T.shakeStart) }
        ToastMotion.draw(bar, delay: T.markStart, duration: T.markDraw)
        ToastMotion.add(ToastMotion.spring("transform.scale", from: 0, to: 1, zeta: 0.35, omega: 34, duration: 0.45),
                        to: dot, key: "aere.toast.pop", delay: T.problemDotAt)
    }
}
