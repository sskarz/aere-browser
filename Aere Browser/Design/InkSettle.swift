//
//  InkSettle.swift
//  Aere Browser
//
//  (2026-12-23, docs/features/smooth-transitions.md) How things take their new places when something opens, closes or
//  switches: the project page's panel and viewer, lists, cards, what a chat gains. The owner picked "Ink spring" for it,
//  the feel Split View has: a panel goes a little past its mark and settles in about half a second; small things (rows,
//  cards) take a calmer, shorter spring.
//
//  Used like this: note where things are (`InkSettle.place(of:)`), make the change and lay out, then `glide` each view from
//  its old place, `fadeIn` what is new, let an `InkGhostView` leave for what is gone, and `start()`.
//
//  AereMotion's rules hold: views have their final frames at once and nothing waits; only layers move, on keyframes sampled
//  from a spring in closed form, so the render server plays them; a run cut short leaves the final picture; a change in the
//  middle of another goes on from where things are, at the speed they have. Gates: `ToastMotion.plan(for:)` (none in the
//  test host without `AereMotion.durationOverride`, nor in a window that isn't on screen). Reduce Motion: fades only.
//

import AppKit
import QuartzCore

@MainActor
final class InkSettle: AereMotion.Choreography {
    typealias T = AereMotion.Timing.InkSettle
    typealias Edge = SplitSpringMath.Edge

    /// `panel`: something as tall as the page (Split View's spring). `page`: a panel that fills the page or goes back: it
    /// doesn't go past its mark, what is at its edges would leave the card. `far`: a card that goes as far as a panel does; it
    /// goes past its mark by less than the gap round it. `quiet`: rows, cards, buttons.
    nonisolated enum Feel {
        case panel, page, far, quiet

        var length: TimeInterval { self == .quiet ? T.quietLength : T.panelLength }

        func edge(from: CGFloat, to: CGFloat = 0, velocity: CGFloat = 0) -> Edge {
            switch self {
            case .panel: Edge(from: from, to: to, velocity: velocity)
            case .page: Edge(from: from, to: to, velocity: velocity, damping: T.pageDamping)
            case .far: Edge(from: from, to: to, velocity: velocity, damping: T.farDamping)
            case .quiet: Edge(from: from, to: to, velocity: velocity, damping: T.quietDamping, omega: T.quietOmega)
            }
        }
    }

    /// Where a view is on screen: its frame, how far from it a run holds it now, and how fast that changes.
    nonisolated struct Place: Equatable {
        var frame: CGRect
        var shift = CGVector.zero
        var speed = CGVector.zero
        /// Below 1: it is still fading in.
        var opacity: CGFloat = 1

        var shown: CGRect { frame.offsetBy(dx: shift.dx, dy: shift.dy) }

        enum Anchor { case leading, center, trailing }

        /// How far from its new `frame` the view has to start to be where it was, its `anchor` kept.
        func start(for frame: CGRect, keeping anchor: Anchor = .leading) -> CGVector {
            let dx: CGFloat = switch anchor {
            case .leading: shown.minX - frame.minX
            case .center: shown.midX - frame.midX
            case .trailing: shown.maxX - frame.maxX
            }
            return CGVector(dx: dx, dy: shown.minY - frame.minY)
        }
    }

    /// One view on its way.
    private final class Track {
        weak var view: NSView?
        let x: Edge, y: Edge
        weak var run: InkSettle?

        init(view: NSView, x: Edge, y: Edge, run: InkSettle) {
            (self.view, self.x, self.y, self.run) = (view, x, y, run)
        }
    }

    private struct Glide {
        let view: NSView
        let track: Track
        let stretches: Bool
    }

    static let glideKey = "aere.settle.glide"
    static let fadeKey = "aere.settle.fade"
    static let turnKey = "aere.settle.turn"
    static let growKey = "aere.settle.grow"

    private static var tracks: [ObjectIdentifier: Track] = [:]
    /// The run each view fades in with (by its layer's address, checked against the view).
    private static var fadeOwners: [ObjectIdentifier: FadeOwner] = [:]
    private struct FadeOwner {
        weak var view: NSView?
        weak var run: InkSettle?
    }
    /// Runs started (tests).
    private(set) static var startedCount = 0

    /// (A change's own settling may ask for another before anything glides.)
    var feel: Feel
    /// Reduce Motion: things fade, nothing moves.
    let reduced: Bool
    private var glides: [Glide] = []
    private var fades: [(view: NSView, from: CGFloat, to: CGFloat, length: TimeInterval, delay: TimeInterval)] = []
    private var turns: [(view: NSView, by: CGFloat)] = []
    private var growths: [(view: NSView, from: CGFloat, point: CGPoint)] = []
    private var ghosts: [InkGhostView] = []
    /// Views that went on fading in from the run before this one.
    private var taken: [NSView] = []
    private var tookLeaving = false
    private var onFinish: [() -> Void] = []
    private var timer: DispatchWorkItem?
    private(set) var isFinished = false

    /// nil: the change is instant (`host` isn't on screen, or the test host).
    init?(in host: NSView, feel: Feel = .quiet) {
        guard let plan = ToastMotion.plan(for: host), !host.isHiddenOrHasHiddenAncestor else { return nil }
        self.feel = feel
        reduced = plan.reduced
    }

    // MARK: Before the change

    static func place(of view: NSView) -> Place {
        var place = Place(frame: view.frame)
        guard let layer = view.layer else { return place }
        // Core Animation gives an animation its start with the commit that first shows it.
        func elapsed(_ running: CAAnimation) -> TimeInterval {
            running.beginTime > 0 ? layer.convertTime(CACurrentMediaTime(), from: nil) - running.beginTime : 0
        }
        if let owner = fadeOwners[ObjectIdentifier(view)], owner.view === view, let fade = layer.animation(forKey: fadeKey) as? CABasicAnimation,
           fade.duration > 0, let from = (fade.fromValue as? NSNumber).map({ CGFloat($0.doubleValue) }) {
            place.opacity = min(1, from + (1 - from) * CGFloat(elapsed(fade) / fade.duration))
        }
        guard let track = tracks[ObjectIdentifier(view)], track.view === view, let running = layer.animation(forKey: glideKey) else { return place }
        let t = elapsed(running)
        place.shift = CGVector(dx: track.x.value(at: t), dy: track.y.value(at: t))
        place.speed = CGVector(dx: track.x.velocity(at: t), dy: track.y.velocity(at: t))
        return place
    }

    /// This run goes on where `earlier` is: what still fades in keeps fading, the rest of it is over (note the places first).
    func take(over earlier: InkSettle?) {
        guard let earlier, earlier !== self, !earlier.isFinished else { return }
        for view in earlier.fadingIn where Self.fadeOwners[ObjectIdentifier(view)]?.run === earlier && view.layer?.animation(forKey: Self.fadeKey) != nil {
            Self.fadeOwners[ObjectIdentifier(view)]?.run = self
            taken.append(view)
        }
        earlier.finish()
    }

    /// The pictures that fade out with `earlier` go on here (before `take(over:)`, which would end them).
    func takeLeaving(from earlier: InkSettle?) {
        guard let earlier, earlier !== self, !earlier.isFinished else { return }
        let fading = earlier.ghosts.filter { $0.layer?.animation(forKey: Self.fadeKey) != nil && $0.layer?.animation(forKey: Self.glideKey) == nil }
        guard !fading.isEmpty else { return }
        earlier.ghosts.removeAll { ghost in fading.contains { $0 === ghost } }
        ghosts += fading
        tookLeaving = true
    }

    private var fadingIn: [NSView] { fades.filter { $0.to == 1 }.map(\.view) + taken }

    // MARK: The change

    /// `view` starts `shift` from its frame and settles into it. `stretches`: what goes past its mark to the left keeps its
    /// right edge where it is (the card's edge: no paper shows there), as a page in Split View does. `rest`: so far above or below
    /// its frame it stops instead, out of sight, and is in its frame once the run is over.
    func glide(_ view: NSView, by shift: CGVector, to rest: CGFloat = 0, speed: CGVector = .zero, stretches: Bool = false) {
        guard !reduced, abs(shift.dx) > 0.5 || abs(shift.dy) > 0.5 || abs(speed.dx) > 20 || abs(speed.dy) > 20 else { return }
        view.wantsLayer = true
        let track = Track(view: view, x: feel.edge(from: shift.dx, velocity: speed.dx), y: feel.edge(from: shift.dy, to: rest, velocity: speed.dy),
                          run: self)
        glides.append(Glide(view: view, track: track, stretches: stretches))
    }

    /// `view` goes on from `place` to its frame.
    func glide(_ view: NSView, from place: Place, keeping anchor: Place.Anchor = .leading, stretches: Bool = false) {
        glide(view, by: place.start(for: view.frame, keeping: anchor), speed: place.speed, stretches: stretches)
        keepFading(view, from: place)
    }

    /// `view` stands for what was at `place`, still fading in there.
    func keepFading(_ view: NSView, from place: Place) {
        guard place.opacity < 0.98 else { return }
        view.wantsLayer = true
        fades.append((view, place.opacity, 1, T.fadeIn * Double(1 - place.opacity), 0))
    }

    func fadeIn(_ view: NSView, over length: TimeInterval = T.fadeIn) {
        view.wantsLayer = true
        fades.append((view, 0, 1, reduced ? min(length, AereMotion.reducedMaximum) : length, 0))
    }

    /// New, and as tall as the page: it slides in from `distance` points to the right (Reduce Motion: it fades in).
    func slideIn(_ view: NSView, from distance: CGFloat) {
        if reduced { fadeIn(view) } else { glide(view, by: CGVector(dx: distance, dy: 0), stretches: true) }
    }

    /// New: it comes in from `shift` away, fading in.
    func arrive(_ view: NSView, from shift: CGVector) {
        glide(view, by: shift)
        fadeIn(view)
    }

    /// Gone: its ghost moves by `shift` (at its feel), and fades over `fade` (nil: it leaves the card whole), `delay` from now.
    func leave(_ ghost: InkGhostView, by shift: CGVector = .zero, speed: CGVector = .zero, fade: TimeInterval? = T.fadeOut,
               after delay: TimeInterval = 0) {
        ghosts.append(ghost)
        if let length = reduced ? min(fade ?? T.fadeOut, AereMotion.reducedMaximum) : fade { fades.append((ghost, 1, 0, length, delay)) }
        guard !reduced, shift != .zero else { return }
        // Its frame is where it goes; the picture starts where it was.
        ghost.frame = ghost.frame.offsetBy(dx: shift.dx, dy: shift.dy)
        glide(ghost, by: CGVector(dx: -shift.dx, dy: -shift.dy), speed: speed)
    }

    /// `ghost` stays as it is until the run is over (something moves over it), or goes along by `glide`.
    func keep(_ ghost: InkGhostView) { ghosts.append(ghost) }

    /// `view` starts turned by `angle` round its middle, and turns back. Reduce Motion: it is there.
    func turn(_ view: NSView, by angle: CGFloat) {
        guard !reduced, abs(angle) > 0.01 else { return }
        view.wantsLayer = true
        turns.append((view, angle))
    }

    /// `view` starts at `scale` of its size and grows to all of it; `point` (in its own coordinates) stays where it is.
    /// Reduce Motion: it is there.
    func grow(_ view: NSView, from scale: CGFloat, about point: CGPoint) {
        guard !reduced, scale < 0.999 else { return }
        view.wantsLayer = true
        growths.append((view, scale, point))
    }

    /// `layer` at `scale` of its size, `point` (in its view's coordinates) staying where it is.
    static func scaled(_ layer: CALayer, to scale: CGFloat, about point: CGPoint) -> CATransform3D {
        // From wherever AppKit put the layer's anchor.
        let dx = point.x - layer.anchorPoint.x * layer.bounds.width, dy = point.y - layer.anchorPoint.y * layer.bounds.height
        return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), scale, scale, 1), -dx, -dy, 0)
    }

    /// How far `view` is turned on screen now.
    static func turned(_ view: NSView) -> CGFloat {
        guard let layer = view.layer, layer.animation(forKey: turnKey) != nil, let shown = layer.presentation()?.transform else { return 0 }
        return atan2(shown.m12, shown.m11)
    }

    func then(_ body: @escaping () -> Void) { onFinish.append(body) }

    // MARK: The run

    func start() {
        guard !glides.isEmpty || !fades.isEmpty || !turns.isEmpty || !growths.isEmpty || !taken.isEmpty || tookLeaving else { return finish() }
        Self.startedCount += 1
        AereMotion.register(self)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for glide in glides {
            guard let layer = glide.view.layer else { continue }
            Self.tracks[ObjectIdentifier(glide.view)] = glide.track
            let animation = CAKeyframeAnimation(keyPath: "transform")
            let width = glide.view.frame.width
            animation.values = SplitSpringMath.times(feel.length).map { t in
                NSValue(caTransform3D: Self.transform(dx: glide.track.x.value(at: t), dy: glide.track.y.value(at: t),
                                                      width: glide.stretches ? width : nil))
            }
            animation.duration = feel.length
            animation.calculationMode = .linear
            // (No begin time: it starts with the commit that first shows it, however long the layout before it took.)
            layer.add(animation, forKey: Self.glideKey)
        }
        let way = feel.edge(from: 1)
        for turn in turns {
            guard let layer = turn.view.layer else { continue }
            // Round the middle, wherever AppKit put the layer's anchor.
            let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width, dy = (0.5 - layer.anchorPoint.y) * layer.bounds.height
            let animation = CAKeyframeAnimation(keyPath: "transform")
            animation.values = SplitSpringMath.times(feel.length).map { t in
                let turned = CATransform3DRotate(CATransform3DMakeTranslation(dx, dy, 0), turn.by * way.value(at: t), 0, 0, 1)
                return NSValue(caTransform3D: CATransform3DTranslate(turned, -dx, -dy, 0))
            }
            animation.duration = feel.length
            animation.calculationMode = .linear
            layer.add(animation, forKey: Self.turnKey)
        }
        for growth in growths {
            guard let layer = growth.view.layer else { continue }
            let animation = CAKeyframeAnimation(keyPath: "transform")
            animation.values = SplitSpringMath.times(feel.length).map { t in
                NSValue(caTransform3D: Self.scaled(layer, to: 1 + (growth.from - 1) * way.value(at: t), about: growth.point))
            }
            animation.duration = feel.length
            animation.calculationMode = .linear
            layer.add(animation, forKey: Self.growKey)
        }
        for fade in fades {
            guard let layer = fade.view.layer else { continue }
            if fade.to == 0 { fade.view.alphaValue = 0 } else { Self.fadeOwners[ObjectIdentifier(fade.view)] = FadeOwner(view: fade.view, run: self) }
            let animation = ToastMotion.basic("opacity", from: fade.from, to: fade.to, duration: fade.length, timing: ToastMotion.linear)
            if fade.delay > 0 {
                ToastMotion.add(animation, to: layer, key: Self.fadeKey, delay: fade.delay)
            } else {
                layer.add(animation, forKey: Self.fadeKey)
            }
        }
        CATransaction.commit()
        guard !AereMotion.holdsClock else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        timer = work
        let length = max(glides.isEmpty && turns.isEmpty && growths.isEmpty ? 0 : feel.length, taken.isEmpty ? 0 : T.fadeIn, tookLeaving ? T.fadeOut : 0, fades.map { $0.length + $0.delay }.max() ?? 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + length + T.margin, execute: work)
    }

    /// A layer's transform `dx`, `dy` from its place. `width`: past its mark to the left it reaches from there to where its
    /// right edge rests, wider by those points.
    nonisolated static func transform(dx: CGFloat, dy: CGFloat, width: CGFloat?) -> CATransform3D {
        let move = CATransform3DMakeTranslation(dx, dy, 0)
        guard let width, width > 0, dx < 0 else { return move }
        return CATransform3DScale(move, (width - dx) / width, 1, 1)
    }

    /// Lands everything (the model is already there). Safe to call any number of times.
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        AereMotion.unregister(self)
        timer?.cancel()
        timer = nil
        for glide in glides {
            let id = ObjectIdentifier(glide.view)
            // Another run may have it by now.
            guard Self.tracks[id] === glide.track else { continue }
            Self.tracks[id] = nil
            glide.view.layer?.removeAnimation(forKey: Self.glideKey)
        }
        for view in fadingIn where Self.fadeOwners[ObjectIdentifier(view)]?.run === self {
            Self.fadeOwners[ObjectIdentifier(view)] = nil
            view.layer?.removeAnimation(forKey: Self.fadeKey)
        }
        turns.forEach { $0.view.layer?.removeAnimation(forKey: Self.turnKey) }
        turns = []
        growths.forEach { $0.view.layer?.removeAnimation(forKey: Self.growKey) }
        growths = []
        taken = []
        ghosts.forEach { $0.removeFromSuperview() }
        glides = []
        fades = []
        ghosts = []
        let done = onFinish
        onFinish = []
        done.forEach { $0() }
    }
}

// MARK: - Ghosts

/// What is left of something that is gone while its place closes: a picture of it, or the view itself once nothing else needs
/// it (a web page can't be pictured). Takes no clicks, out of accessibility.
@MainActor
final class InkGhostView: FlippedView {
    static let name = NSUserInterfaceItemIdentifier("aere.inkGhost")

    private override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.name
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        wantsLayer = true
        clipsToBounds = true
    }

    /// An opening: what is put in it shows only inside `frame`.
    convenience init(opening frame: NSRect) { self.init(frame: frame) }

    /// `picture` filling `frame` (a one-point column of it, stretched, is a strip of the same paper).
    convenience init(picture: CGImage, frame: NSRect, scale: CGFloat = 2) {
        self.init(frame: frame)
        let layer = ToastMotion.plainLayer()
        layer.contents = picture
        layer.contentsScale = scale
        layer.frame = CGRect(origin: .zero, size: frame.size)
        layer.contentsGravity = .resize
        self.layer?.addSublayer(layer)
    }

    /// `view` itself, taken out of where it is.
    convenience init(keeping view: NSView, frame: NSRect) {
        self.init(frame: frame)
        view.removeFromSuperview()
        addSubview(view)
        view.frame = bounds
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A picture of a view as it is before a change, to cut ghosts out of.
@MainActor
struct InkPicture {
    private let image: CGImage
    private let rect: NSRect

    /// `rect` of `view` (nil: all of it), without the ghosts of an earlier run (end that first).
    init?(of view: NSView, rect: NSRect? = nil) {
        let rect = (rect ?? view.bounds).intersection(view.bounds)
        guard let image = ToastMotion.snapshot(view, rect: rect) else { return nil }
        (self.image, self.rect) = (image, rect)
    }

    /// The part of it that shows `part` (in the pictured view's own, flipped coordinates).
    func cut(_ part: NSRect) -> CGImage? {
        let part = part.intersection(rect)
        guard part.width >= 0.5, part.height >= 0.5, rect.width > 0 else { return nil }
        let scale = CGFloat(image.width) / rect.width
        return image.cropping(to: CGRect(x: (part.minX - rect.minX) * scale, y: (part.minY - rect.minY) * scale,
                                         width: part.width * scale, height: part.height * scale).integral)
    }

    /// A ghost of `part` where it was, for the pictured view (or `frame` in another).
    func ghost(_ part: NSRect, frame: NSRect? = nil) -> InkGhostView? {
        let part = part.intersection(rect)
        guard let image = cut(part) else { return nil }
        return InkGhostView(picture: image, frame: frame ?? part, scale: CGFloat(self.image.width) / max(1, rect.width))
    }
}
