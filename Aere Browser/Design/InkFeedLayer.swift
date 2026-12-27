//
//  InkFeedLayer.swift
//  Aere Browser
//
//  The ink trail's endless loop, "Paper Feed" (Sanskar's pick, 2026-12-16): the pen stays at the right end and only
//  moves up and down, while the line it already wrote slides left and fades out. Nothing restarts, so no pass can be
//  told from the next (the old loop wrote left to right, lifted and jumped back, which showed).
//
//  Core Animation only, nothing on the main thread: the line is one long path whose shape repeats every
//  `period` seconds of writing, slid left by exactly one period (linear, forever) under a fade mask that stays put,
//  so the wrap lands on an identical frame. The pen gets the matching up-and-down keyframes. The rhythm drifts a
//  little inside a period (height, spacing) so the handwriting doesn't look stamped.
//
//  Every feed runs on one shared clock (its loop starts at a multiple of the period since the media clock's zero), so a
//  feed started again (a reused table row, a new turn) shows the phase it would have had, and several marks keep step.
//
//  Used by the agent pane's working mark, the threads list's working glyph and an artifact's "making" card.
//  Callers keep it still under Reduce Motion and while nobody can see it: `InkFeedView` does both by itself.
//
//  Nonisolated: CALayer's initializers are (the app's default isolation is the main actor); use it on the main thread.
//

import AppKit
import QuartzCore

nonisolated final class InkFeedLayer: CALayer {
    struct Geometry: Equatable {
        /// Where the pen sits (the line ends here); the line is written to its left.
        var penX: CGFloat
        var midY: CGFloat
        var amplitude: CGFloat
        /// Distance between two crests on the paper.
        var wavelength: CGFloat
        var lineWidth: CGFloat
        /// How far the old ink takes to fade out at the left edge.
        var fadeLeft: CGFloat
        /// With no pen, the line also fades in over this distance before `penX` (it would end bluntly otherwise).
        var fadeRight: CGFloat = 0
    }

    /// Seconds before the writing repeats exactly (any rhythm drift is periodic in this).
    static let period: CFTimeInterval = 8.8
    /// Up-and-down strokes in one period (1.1 s each).
    static let strokes: Double = 8

    private let clip = CALayer()
    private let fade = CAGradientLayer()
    /// The ink (it slides).
    let line = CAShapeLayer()
    /// The red pen dot; hidden when `showsPen` is false.
    let pen = CALayer()
    var showsPen = true {
        didSet {
            pen.isHidden = !showsPen
            if showsPen != oldValue, isAnimating { stop(); start() }
        }
    }
    private var geometry: Geometry?
    private var built: (geometry: Geometry, size: CGSize)?
    /// `start()` came before the first `configure`; the feed starts once it is laid out.
    private var wantsStart = false

    /// The feed is running (tests).
    var isAnimating: Bool { line.animation(forKey: "feed") != nil }

    override init() {
        super.init()
        setup()
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func setup() {
        clip.mask = fade
        clip.addSublayer(line)
        addSublayer(clip)
        addSublayer(pen)
        line.fillColor = nil
        line.lineCap = .round
        line.lineJoin = .round
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        pen.bounds = CGRect(x: 0, y: 0, width: 5, height: 5)
        pen.cornerRadius = 2.5
        for layer in [clip, fade, line, pen] as [CALayer] { layer.actions = Self.noActions }
        actions = Self.noActions
    }

    private static var noActions: [String: CAAction] { [
        "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "path": NSNull(), "strokeColor": NSNull(),
        "backgroundColor": NSNull(), "hidden": NSNull(), "colors": NSNull(), "locations": NSNull(),
        "lineWidth": NSNull(), "transform": NSNull(), "sublayers": NSNull(), "contents": NSNull(),
    ] }

    /// The pen's height at writing time `t` (seconds), in units of the amplitude: a stroke every 1.1 s whose
    /// height and spacing drift a little, all periodic in `period`.
    static func height(at t: Double) -> Double {
        let p = 2 * Double.pi * t / period
        let size = 0.86 + 0.14 * sin(3 * p + 1.2)
        return size * sin(strokes * p + 0.55 * sin(2 * p)) + 0.13 * sin(5 * p)
    }

    /// Points per second the paper moves.
    static func speed(for geometry: Geometry) -> CGFloat {
        geometry.wavelength * CGFloat(strokes / period)
    }

    /// Lays the feed out in `size` with `geometry` and colors (no animation; cheap when nothing changed).
    func configure(geometry: Geometry, ink: CGColor, penColor: CGColor?) {
        self.geometry = geometry
        let size = bounds.size
        let scale = superlayer?.contentsScale ?? 2
        for layer in [self, clip, fade, line, pen] as [CALayer] where layer.contentsScale != scale { layer.contentsScale = scale }
        clip.frame = bounds
        fade.frame = clip.bounds
        line.strokeColor = ink
        line.lineWidth = geometry.lineWidth
        if let penColor { pen.backgroundColor = penColor }
        guard built?.geometry != geometry || built?.size != size, size.width > 0 else {
            if wantsStart { start() }
            return
        }
        let oldSpeed = built.map { Self.speed(for: $0.geometry) }
        built = (geometry, size)
        let speed = Self.speed(for: geometry)
        // Writing time τ sits at x = penX + speed·τ before the slide starts: from the left edge (already written)
        // to one full period ahead (written while the paper slides by one period, hidden right of the pen). Samples
        // about every half point, on a grid that divides the period, so the corners land on the same spots after a wrap.
        let samples = max(1, Int((Double(speed) * Self.period / 0.5).rounded()))
        let step = Self.period / Double(samples)
        let before = Int((Double((geometry.penX + geometry.lineWidth) / speed) / step).rounded(.up))
        let path = CGMutablePath()
        path.move(to: point(at: -Double(before) * step, geometry, speed))
        for i in (1 - before)...samples { path.addLine(to: point(at: Double(i) * step, geometry, speed)) }
        line.frame = clip.bounds
        line.path = path
        // The fade stays put: old ink fades at the left; right of the pen nothing shows yet.
        let w = size.width
        let fadeIn = max(0, min(1, geometry.fadeLeft / w))
        let end = max(fadeIn, min(1, geometry.penX / w))
        let solidEnd = max(fadeIn, min(end, (geometry.penX - geometry.fadeRight) / w))
        let clear = CGColor(gray: 0, alpha: 0), solid = CGColor(gray: 0, alpha: 1)
        fade.colors = [clear, solid, solid, clear]
        let cut = geometry.fadeRight > 0 ? end : min(1, end + 0.0001)
        fade.locations = [0, fadeIn, geometry.fadeRight > 0 ? solidEnd : end, cut].map { NSNumber(value: Double($0)) }
        pen.position = CGPoint(x: geometry.penX, y: geometry.midY + geometry.amplitude * CGFloat(Self.height(at: 0)))
        pen.isHidden = !showsPen
        // A running slide was set for the old speed; it would no longer wrap onto the same frame.
        if isAnimating, oldSpeed != speed { stop(); start() }
        if wantsStart { start() }
    }

    private func point(at t: Double, _ g: Geometry, _ speed: CGFloat) -> CGPoint {
        CGPoint(x: g.penX + speed * CGFloat(t), y: g.midY + g.amplitude * CGFloat(Self.height(at: t)))
    }

    /// Starts the endless feed (no-op while running).
    func start() {
        guard !isAnimating else { return }
        guard let geometry, built != nil else { wantsStart = true; return }
        wantsStart = false
        // The shared clock: begin at the last whole period, so the loop picks up mid-way as if it had always run.
        let now = CACurrentMediaTime()
        let epoch = now - now.truncatingRemainder(dividingBy: Self.period)
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = 0
        slide.toValue = -Self.speed(for: geometry) * CGFloat(Self.period)
        slide.duration = Self.period
        slide.repeatCount = .infinity
        slide.beginTime = line.convertTime(epoch, from: nil)
        line.add(slide, forKey: "feed")
        guard showsPen else { return }
        let samples = 264  // 30 per stroke: smooth at 120 Hz once linearly interpolated
        let bob = CAKeyframeAnimation(keyPath: "position.y")
        bob.values = (0...samples).map { i in
            geometry.midY + geometry.amplitude * CGFloat(Self.height(at: Self.period * Double(i) / Double(samples)))
        }
        bob.calculationMode = .linear
        bob.duration = Self.period
        bob.repeatCount = .infinity
        bob.beginTime = pen.convertTime(epoch, from: nil)
        pen.add(bob, forKey: "pen")
    }

    /// Stops it; the still mark shows the line with the pen at its tip.
    func stop() {
        wantsStart = false
        line.removeAllAnimations()
        pen.removeAllAnimations()
    }
}

/// An ink trail in a view of its own: it runs only while it can be seen, and never under Reduce Motion.
///
/// Core Animation drops a layer's animations when its view leaves the window, so whoever starts a feed once finds it
/// standing still when the view comes back (a project's page after a look at a tab). This view starts it again. Out of its
/// window, hidden (itself or what it is in), or in a window that is covered, minimised or on another desktop, nothing runs;
/// thanks to the shared clock it goes on where it would have been.
class InkFeedView: FlippedView {
    private let feed = InkFeedLayer()
    private var look: (geometry: InkFeedLayer.Geometry, ink: AereTheme.Swatch, pen: AereTheme.Swatch?)?
    /// (Tests.)
    var isAnimating: Bool { feed.isAnimating }

    init(frame: NSRect = .zero, showsPen: Bool = true) {
        super.init(frame: frame)
        wantsLayer = true
        feed.showsPen = showsPen
        layer?.addSublayer(feed)
        setAccessibilityElement(false)
        // (Reduce Motion, in Aere's settings and the Mac's.)
        NotificationCenter.default.addObserver(self, selector: #selector(updateAnimation), name: AereSettings.didChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateAnimation),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Lays the trail out over the whole view.
    func show(_ geometry: InkFeedLayer.Geometry, ink: AereTheme.Swatch, pen: AereTheme.Swatch? = nil) {
        look = (geometry, ink, pen)
        applyLook()
        updateAnimation()
    }

    private func applyLook() {
        guard let look else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        feed.frame = bounds
        feed.configure(geometry: look.geometry, ink: look.ink.cgColor(dark: dark), penColor: look.pen?.cgColor(dark: dark))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default, covered = NSWindow.didChangeOcclusionStateNotification
        center.removeObserver(self, name: covered, object: nil)
        if let window { center.addObserver(self, selector: #selector(updateAnimation), name: covered, object: window) }
        updateAnimation()
    }

    override func viewDidHide() { super.viewDidHide(); updateAnimation() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateAnimation() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    @objc private func updateAnimation() {
        // (Test windows never come on screen.)
        let isSeen = window.map { $0.occlusionState.contains(.visible) || AereLaunchOptions.current.isXCTestHost } ?? false
        if isSeen, !isHiddenOrHasHiddenAncestor, !AereTheme.reduceMotion { feed.start() } else { feed.stop() }
    }
}
