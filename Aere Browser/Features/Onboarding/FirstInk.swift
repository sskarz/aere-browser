//
//  FirstInk.swift
//  Aere Browser
//
//  First Ink: the once-only welcome that plays over the whole screen the first time Aere opens. One red caret
//  appears; paper blooms out of it over every display and the windows on screen are redrawn in ink; the sketches
//  take Space colours and spiral into the Aere mark; then the paper folds down into the onboarding window, which
//  takes over on its welcome page with the mark already drawn.
//
//  Window outlines come from CGWindowList bounds only. That needs no Screen Recording permission and no pixels
//  are read: every sketched window is the same generic ink (outline, loops, scribbles), never its real content.
//  Skipped under Reduce Motion, the test hosts and `--no-first-ink`; any click or key skips it.
//

import AppKit
import CoreGraphics
import os
import QuartzCore

private let firstInkLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "first-ink")

// MARK: - Timing (pure, unit-tested)

nonisolated enum FirstInkTimeline {
    static let caretIn: Double = 0.1
    static let bloomStart: Double = 0.95
    static let bloomDuration: Double = 1.9
    static let colourStart: Double = 3.3
    static let gatherStart: Double = 3.55
    static let gatherDuration: Double = 1.25
    static let gatherStagger: Double = 0.09
    static let markStart: Double = 3.95
    static let markDuration: Double = 0.95
    static let foldStart: Double = 5.25
    static let foldDuration: Double = 1.1
    static var total: Double { foldStart + foldDuration }
    /// The welcome scene's local time the onboarding window starts at: its mark is fully drawn and the cursor is
    /// home, which is the overlay's last frame.
    static let welcomeHandoff: TimeInterval = 2.3

    /// Slow out of the caret, fast across the screen, settling at the edges.
    static func bloomEase(_ x: Double) -> Double {
        let p = min(1, max(0, x))
        return p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
    }

    /// The paper's radius at `t` when the farthest point to cover is `reach` away.
    static func bloomRadius(at t: Double, reach: CGFloat) -> CGFloat {
        reach * CGFloat(bloomEase((t - bloomStart) / bloomDuration))
    }

    /// When the paper's edge reaches `distance`.
    static func reachTime(distance: CGFloat, reach: CGFloat) -> Double {
        guard reach > 0 else { return bloomStart }
        let want = Double(min(1, max(0, (distance + 24) / reach)))
        var lo = 0.0, hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if bloomEase(mid) < want { lo = mid } else { hi = mid }
        }
        return bloomStart + bloomDuration * hi
    }

    /// 0…1 gather progress of the window at `index` of `count` (eased in: the sketches are pulled faster as they
    /// near the mark). However many windows there are, the last one is in before the paper folds.
    static func gather(at t: Double, index: Int, count: Int) -> Double {
        let stagger = min(gatherStagger, 0.4 / Double(max(1, count - 1)))
        let p = min(1, max(0, (t - gatherStart - Double(index) * stagger) / gatherDuration))
        return p * p
    }

    static func fold(at t: Double) -> Double { ScribbleEase.segment(t, foldStart, foldDuration) }
}

// MARK: - Geometry (pure, unit-tested). "Global" = y-down points from the top of the primary display (CGWindowList).

nonisolated enum FirstInkGeometry {
    /// An AppKit screen rect (y-up) in global y-down points.
    static func global(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A point on the gather spiral from `start` into `centre` (progress 0…1, turning `turn` radians on the way).
    static func spiral(from start: CGPoint, to centre: CGPoint, progress p: Double, turn: Double = 1.6) -> CGPoint {
        let dx = Double(start.x - centre.x), dy = Double(start.y - centre.y)
        let r0 = (dx * dx + dy * dy).squareRoot(), a0 = atan2(dy, dx)
        let r = r0 * (1 - p), a = a0 + turn * p
        return CGPoint(x: Double(centre.x) + cos(a) * r, y: Double(centre.y) + sin(a) * r)
    }

    /// The farthest any point of `rects` is from `centre`.
    static func reach(from centre: CGPoint, covering rects: [CGRect]) -> CGFloat {
        rects.flatMap { [CGPoint(x: $0.minX, y: $0.minY), CGPoint(x: $0.maxX, y: $0.minY),
                         CGPoint(x: $0.minX, y: $0.maxY), CGPoint(x: $0.maxX, y: $0.maxY)] }
            .map { hypot($0.x - centre.x, $0.y - centre.y) }.max() ?? 0
    }

    /// Distance from `point` to the nearest point of `rect` (0 inside).
    static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX), dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    /// A hand-inked rounded rectangle as points (pen order from the top-left, overshooting the start a little).
    static func roughRect(_ rect: CGRect, radius r: CGFloat, seed: Int, jitter: CGFloat = 1.5) -> [CGPoint] {
        var pts: [CGPoint] = []
        func edge(_ a: CGPoint, _ b: CGPoint) {
            let n = max(2, Int(hypot(b.x - a.x, b.y - a.y) / 10))
            for i in 0..<n { pts.append(CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / CGFloat(n), y: a.y + (b.y - a.y) * CGFloat(i) / CGFloat(n))) }
        }
        func arc(_ c: CGPoint, _ a0: Double) {
            for i in 0..<6 { let a = a0 + Double(i) / 6 * .pi / 2; pts.append(CGPoint(x: c.x + CGFloat(cos(a)) * r, y: c.y + CGFloat(sin(a)) * r)) }
        }
        let x = rect.minX, y = rect.minY, w = rect.width, h = rect.height
        edge(CGPoint(x: x + r, y: y), CGPoint(x: x + w - r, y: y)); arc(CGPoint(x: x + w - r, y: y + r), -.pi / 2)
        edge(CGPoint(x: x + w, y: y + r), CGPoint(x: x + w, y: y + h - r)); arc(CGPoint(x: x + w - r, y: y + h - r), 0)
        edge(CGPoint(x: x + w - r, y: y + h), CGPoint(x: x + r, y: y + h)); arc(CGPoint(x: x + r, y: y + h - r), .pi / 2)
        edge(CGPoint(x: x, y: y + h - r), CGPoint(x: x, y: y + r)); arc(CGPoint(x: x + r, y: y + r), .pi)
        let extra = max(1, pts.count / 25)
        pts += pts.prefix(extra)
        var s: CGFloat = 0
        return pts.enumerated().map { i, p in
            if i > 0 { s += hypot(p.x - pts[i - 1].x, p.y - pts[i - 1].y) }
            let lift: CGFloat = i >= pts.count - extra ? 2 * CGFloat(i - pts.count + extra) / CGFloat(extra) : 0
            return CGPoint(x: p.x + CGFloat(ScribbleNoise.value(Double(s) / 70, seed: seed)) * jitter,
                           y: p.y + CGFloat(ScribbleNoise.value(Double(s) / 70, seed: seed &+ 17)) * jitter + lift)
        }
    }

    /// A slightly open hand loop (the sketches' traffic lights).
    static func loop(centre c: CGPoint, radius r: CGFloat, seed: Int) -> [CGPoint] {
        (0...32).map { i in
            let a = -0.8 * .pi + Double(i) / 32 * 2 * .pi * 1.1
            let k = 1 + 0.06 * sin(a * 2 + Double(seed)) + Double(i) / 32 * 0.07
            return CGPoint(x: c.x + CGFloat(cos(a) * k) * r, y: c.y + CGFloat(sin(a) * k) * r)
        }
    }

    /// Aere's "written text": a row of little loops.
    static func scribble(from p: CGPoint, length: CGFloat, radius r: CGFloat = 4.5) -> [CGPoint] {
        let loops = max(1, Int(length / (2 * r)))
        var pts: [CGPoint] = []
        for l in 0..<loops {
            for i in 0...8 {
                let a = Double.pi - Double(i) / 8 * .pi
                pts.append(CGPoint(x: p.x + CGFloat(l) * 2 * r + r + CGFloat(cos(a)) * r, y: p.y + CGFloat(sin(a)) * r * 0.9))
            }
        }
        return pts
    }

    /// The mark's cursor rect when the mark is drawn aspect-fit into `rect` (as AereBrowserMarkView.draw places it).
    static func markCursor(in rect: CGRect) -> CGRect {
        typealias Geo = AereBrowserMarkGeometry
        let bounds = Geo.drawingBounds(small: false)
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let c = Geo.cursorRect(small: false, atX: 0)
        let ox = rect.midX - bounds.midX * scale, oy = rect.midY - bounds.midY * scale
        return CGRect(x: ox + c.minX * scale, y: oy + c.minY * scale, width: c.width * scale, height: c.height * scale)
    }

    static func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }
}

// MARK: - The sketched windows

/// One window on screen, redrawn in ink. Paths are in points relative to the window's centre.
struct FirstInkSketch {
    let frame: CGRect
    let outer: [CGPoint]
    let inner: [CGPoint]
    let loops: [[CGPoint]]
    let lines: [[CGPoint]]
    let colour: AereTheme.Swatch
    var reach: Double = 0

    var centre: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    init(frame: CGRect, index: Int) {
        self.frame = frame
        let w = frame.width, h = frame.height
        let local = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        outer = FirstInkGeometry.roughRect(local.insetBy(dx: 1, dy: 1), radius: 18, seed: 100 + index * 7)
        inner = FirstInkGeometry.roughRect(local.insetBy(dx: 9, dy: 9), radius: 11, seed: 200 + index * 7, jitter: 1.1)
        loops = (0..<3).map { FirstInkGeometry.loop(centre: CGPoint(x: local.minX + 30 + CGFloat($0) * 19, y: local.minY + 28),
                                                     radius: 5.5, seed: 300 + index * 3 + $0) }
        var lines: [[CGPoint]] = []
        let left = local.minX + 28, top = local.minY + 62
        let headline = min(w * 0.4, 260)
        if h > 110 {
            lines.append(FirstInkGeometry.roughRect(CGRect(x: left, y: top - 1, width: headline, height: 2), radius: 1, seed: 400 + index, jitter: 0.6))
        }
        let rows = max(0, min(6, Int((h - 110) / 30)))
        for r in 0..<rows {
            let len = max(40, min(w - 70, w * [0.62, 0.78, 0.55, 0.7, 0.48, 0.66][r % 6]))
            lines.append(FirstInkGeometry.scribble(from: CGPoint(x: left, y: top + 32 + CGFloat(r) * 30), length: len))
        }
        self.lines = lines
        let palette: [AereTheme.Swatch] = [.init(light: 0x8DB6E6, dark: 0x4C6E9E), .init(light: 0xF2C14E, dark: 0xA8842F),
                                           .init(light: 0xA3CF95, dark: 0x3F6B48), .init(light: 0xC3B1EA, dark: 0x6A5A93),
                                           .init(light: 0xEE9378, dark: 0xA65A47)]
        colour = palette[index % palette.count]
    }

    /// Ordinary app windows on screen, back to front, in global y-down points (bounds only; no names, no pixels).
    static func windowsOnScreen(limit: Int = 14) -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        let rects: [CGRect] = info.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) != me }) ?? false,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.width >= 120, rect.height >= 80 else { return nil }
            return rect
        }
        return Array(rects.prefix(limit).reversed())
    }
}

// MARK: - Controller

/// Plays First Ink over every screen, then hands over to the onboarding window.
@MainActor
final class FirstInkController {
    /// Whether this launch should play it: first-run onboarding only, once per Mac, never under tests or Reduce
    /// Motion, and not when the app was opened for an app's sign-in (those windows stay on top). A forced
    /// `--show-onboarding` launch plays it only with `--first-ink` (play-tests); `--no-first-ink` always wins. Both
    /// switches are test hooks: only the Dev build reads them (`allowsTestHooks`), the shipped app ignores them.
    static func shouldPlay(options: AereLaunchOptions, arguments: [String] = ProcessInfo.processInfo.arguments,
                           alreadyShown: Bool = false, launchedForSignIn: Bool = false,
                           reduceMotion: Bool? = nil, underTests: Bool? = nil,
                           allowsTestHooks: Bool = AereBuildIdentity.current.isDev) -> Bool {
        let arguments = allowsTestHooks ? arguments : []
        if arguments.contains("--no-first-ink") { return false }
        if underTests ?? (options.isXCTestHost || options.isUITesting || options.isNonIntrusiveTesting) { return false }
        if (reduceMotion ?? AereTheme.reduceMotion) || NSScreen.screens.isEmpty { return false }
        if arguments.contains("--first-ink") { return true }
        if options.showOnboarding || alreadyShown || launchedForSignIn { return false }
        return true
    }

    private let landingFrame: CGRect     // the onboarding window, global
    private let landingMark: CGRect      // its welcome-page mark, global
    private let dark: Bool
    private let onDone: (_ skipped: Bool) -> Void
    private var overlays: [NSWindow] = []
    private var sketches: [FirstInkSketch] = []
    private var stages: [FirstInkStage] = []
    private var markArt: FirstInkMarkArt?
    private var finished = false
    /// Frame pacing, logged when it ends (how smooth it was on this Mac).
    private var frames = 0, droppedFrames = 0, lastFrameAt: Double = -1, worstGap: Double = 0, renderTime: CFTimeInterval = 0
    private(set) var startTime: CFTimeInterval = 0

    init(windowFrame: CGRect, markRect: CGRect, dark: Bool, onDone: @escaping (_ skipped: Bool) -> Void) {
        let primary = NSScreen.screens.first?.frame.height ?? 0
        landingFrame = FirstInkGeometry.global(windowFrame, primaryHeight: primary)
        landingMark = FirstInkGeometry.global(markRect, primaryHeight: primary)
        self.dark = dark
        self.onDone = onDone
    }

    func play() {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return finish(skipped: false) }
        let h0 = primary.frame.height
        let globals = screens.map { FirstInkGeometry.global($0.frame, primaryHeight: h0) }
        let home = screens.first(where: { FirstInkGeometry.global($0.frame, primaryHeight: h0).intersects(landingFrame) }) ?? primary
        let homeRect = FirstInkGeometry.global(home.frame, primaryHeight: h0)
        let centre = CGPoint(x: homeRect.midX, y: homeRect.midY)
        let reach = FirstInkGeometry.reach(from: centre, covering: globals)

        sketches = FirstInkSketch.windowsOnScreen().enumerated().map { i, rect in
            var s = FirstInkSketch(frame: rect, index: i)
            s.reach = FirstInkTimeline.reachTime(distance: FirstInkGeometry.distance(from: centre, to: rect), reach: reach)
            return s
        }
        // Far windows gather first, so the ones in the middle are pulled in last, over the mark.
        let order = sketches.indices.sorted {
            hypot(sketches[$0].centre.x - centre.x, sketches[$0].centre.y - centre.y)
                > hypot(sketches[$1].centre.x - centre.x, sketches[$1].centre.y - centre.y)
        }
        var rank = [Int](repeating: 0, count: sketches.count)
        for (r, i) in order.enumerated() { rank[i] = r }

        let big = min(2.0, homeRect.height * 0.36 / max(1, landingMark.height))
        let bigMark = CGRect(x: centre.x - landingMark.width * big / 2, y: centre.y - landingMark.height * big / 2,
                             width: landingMark.width * big, height: landingMark.height * big)
        let scene = FirstInkScene(centre: centre, reach: reach, everything: globals.reduce(CGRect.null) { $0.union($1) },
                                  bigMark: bigMark, landingMark: landingMark, landingFrame: landingFrame,
                                  sketches: sketches, rank: rank, dark: dark)
        let markArt = FirstInkMarkArt(size: landingMark.size, density: max(1, big) * (screens.map(\.backingScaleFactor).max() ?? 2),
                                      dark: dark)
        self.markArt = markArt
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for screen in screens {
            let window = FirstInkWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = false   // clear areas still take the click that skips
            window.level = .screenSaver
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.animationBehavior = .none
            window.setAccessibilityElement(false)
            let view = FirstInkView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onSkip = { [weak self] in self?.finish(skipped: true) }
            window.contentView = view
            window.setFrame(screen.frame, display: false)
            if let root = view.layer {
                // The stage is laid out y-up; undo any flip the hosting view might pass down.
                if root.contentsAreFlipped() { root.isGeometryFlipped.toggle() }
                stages.append(FirstInkStage(scene: scene, screen: FirstInkGeometry.global(screen.frame, primaryHeight: h0),
                                            scale: screen.backingScaleFactor, root: root, markArt: markArt))
            }
            overlays.append(window)
        }
        stages.forEach { $0.update(at: 0, mark: nil) }
        CATransaction.commit()
        overlays.forEach { $0.orderFrontRegardless() }
        let homeWindow = overlays.first(where: { $0.screen == home }) ?? overlays.first
        if let key = homeWindow {
            key.makeKey()
            key.makeFirstResponder(key.contentView)
        }
        // One clock (the home screen's display link) drives every screen's layers.
        startTime = CACurrentMediaTime()
        if let clock = view(of: homeWindow) {
            clock.startTime = startTime
            clock.onFrame = { [weak self] t, duration in self?.render(at: t, frameDuration: duration) }
            clock.startClock()
        }
        // A safety net: if the display link never runs (display asleep), still hand over.
        DispatchQueue.main.asyncAfter(deadline: .now() + FirstInkTimeline.total + 2) { [weak self] in
            MainActor.assumeIsolated { self?.finish(skipped: false) }
        }
    }

    /// One frame: only layer properties change (positions, opacities, stroke ends); the window server composites.
    private func render(at t: Double, frameDuration: Double) {
        guard !finished else { return }
        let now = CACurrentMediaTime()
        if lastFrameAt >= 0 {
            let gap = t - lastFrameAt
            worstGap = max(worstGap, gap)
            if frameDuration > 0, gap > 1.5 * frameDuration { droppedFrames += Int((gap / frameDuration).rounded()) - 1 }
        }
        lastFrameAt = t
        frames += 1
        defer { renderTime += CACurrentMediaTime() - now }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let mark = markArt?.update(at: t)
        stages.forEach { $0.update(at: t, mark: mark) }
        CATransaction.commit()
        if t >= FirstInkTimeline.total { finish(skipped: false) }
    }

    private func view(of window: NSWindow?) -> FirstInkView? { window?.contentView as? FirstInkView }

    /// Hands over to onboarding (which orders its window in), then lets the overlay go.
    private func finish(skipped: Bool) {
        guard !finished else { return }
        finished = true
        let played = max(0, lastFrameAt)
        let perFrame = renderTime * 1000 / Double(max(1, frames))
        firstInkLog.notice("First Ink \(skipped ? "skipped" : "played", privacy: .public): \(self.frames) frames in \(played, format: .fixed(precision: 2)) s, \(self.droppedFrames) dropped, worst gap \(self.worstGap * 1000, format: .fixed(precision: 1)) ms, \(perFrame, format: .fixed(precision: 2)) ms main-thread work per frame")
        overlays.forEach { view(of: $0)?.stop(); $0.ignoresMouseEvents = true }
        onDone(skipped)
        let windows = overlays
        overlays = []
        stages = []
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = skipped ? 0.2 : 0.25
            windows.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated { windows.forEach { $0.orderOut(nil); $0.close() } }
        })
    }
}

/// Borderless overlay that can take the click or key that skips.
private final class FirstInkWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Everything a frame needs, shared by the overlay on each screen.
struct FirstInkScene {
    let centre: CGPoint
    let reach: CGFloat
    /// Every screen together (global).
    let everything: CGRect
    let bigMark: CGRect
    let landingMark: CGRect
    let landingFrame: CGRect
    let sketches: [FirstInkSketch]
    let rank: [Int]
    let dark: Bool
}

// MARK: - Drawing (Core Animation)
//
// Every screen's overlay is a tree of layers built once. Each frame only moves, fades and trims them (positions,
// opacities, stroke ends, the paper's clip), and the window server composites on the GPU, so it keeps up with
// 120 Hz displays. The only CPU drawing per frame is the mark while it draws itself, into a mark-sized bitmap.
// (The first version redrew every screen in CoreGraphics each frame, tiling the dot grid and 1.5 pt checker
// shadows across the whole display, which dropped frames on large Retina screens.)

/// One screen's overlay: a layer-hosting view that takes the click or key that skips.
final class FirstInkView: NSView {
    /// (time of the frame about to be shown, one frame's duration)
    var onFrame: ((Double, Double) -> Void)?
    var onSkip: (() -> Void)?
    var startTime: CFTimeInterval = 0
    private var link: CADisplayLink?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: frame.size)
        layer = root          // set before wantsLayer: a layer-hosting view (AppKit never redraws it)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    /// Starts the frame clock (the home screen's overlay drives every screen).
    func startClock() {
        guard link == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// The time of the frame about to be shown, so motion is paced by the display, not by when the callback ran.
    @objc private func step(_ link: CADisplayLink) {
        onFrame?(link.targetTimestamp - startTime, link.targetTimestamp - link.timestamp)
    }

    /// The first click skips even when Aere isn't the active app yet.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onSkip?() }
    override func rightMouseDown(with event: NSEvent) { onSkip?() }
    override func keyDown(with event: NSEvent) { onSkip?() }
}

/// The Aere mark as a bitmap, redrawn only while it changes (drawing itself, the landing ripple). It is drawn at
/// the welcome page's mark size, at a pixel density high enough for its big size in the middle of the screen,
/// and scaled down onto the welcome page as the paper folds (so it lands exactly as the page draws it).
final class FirstInkMarkArt {
    typealias T = FirstInkTimeline
    let size: CGSize
    let pad: CGFloat = 16
    private let density: CGFloat
    private let dark: Bool
    /// Two bitmaps, drawn into in turn, so the one on screen is never written to (no copy per frame).
    private var contexts: [CGContext] = []
    private var drawCount = 0
    private var lastKey = ""

    init(size: CGSize, density: CGFloat, dark: Bool) {
        self.size = size
        self.density = max(1, density)
        self.dark = dark
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: size.width + 2 * pad, height: size.height + 2 * pad) }

    /// The new bitmap when the mark changed at `t`, else nil.
    func update(at t: Double) -> CGImage? {
        guard t >= T.markStart, size.width > 1, size.height > 1 else { return nil }
        var frame = AereBrowserMarkView.Frame()
        frame.drawn = CGFloat(ScribbleEase.segment(t, T.markStart, T.markDuration))
        let landed = T.markStart + T.markDuration
        frame.cursorOn = t >= landed
        if t > landed && t < landed + 0.5 {
            frame.loopScale = AereBrowserMarkView.ripple((t - landed) / 0.5 * 2 * .pi, amount: 0.3)
        }
        let key = "\(Int(frame.drawn * 4000))|\(frame.cursorOn)|\(frame.loopScale)"
        guard key != lastKey else { return nil }
        lastKey = key
        if contexts.isEmpty {
            contexts = (0..<2).compactMap { _ in
                CGContext(data: nil, width: Int((bounds.width * density).rounded(.up)),
                          height: Int((bounds.height * density).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            }
        }
        guard !contexts.isEmpty else { return nil }
        let ctx = contexts[drawCount % contexts.count]
        drawCount += 1
        ctx.saveGState()
        ctx.clear(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        // y-down points, as the mark draws in its own (flipped) view
        ctx.translateBy(x: 0, y: CGFloat(ctx.height))
        ctx.scaleBy(x: density, y: -density)
        AereBrowserMarkView.draw(frame: frame, in: ctx, rect: CGRect(origin: CGPoint(x: pad, y: pad), size: size),
                                 dark: dark, showsShadow: true)
        ctx.restoreGState()
        return ctx.makeImage()
    }
}

/// One screen's layers. Scene geometry is global y-down points; layers here are this screen's y-up points.
final class FirstInkStage {
    typealias T = FirstInkTimeline
    private let scene: FirstInkScene
    private let screen: CGRect
    private let dim = CALayer()
    private let paper = CALayer()
    private let edge = CALayer()
    private let caret = CALayer()
    private let mark: CALayer?
    private let markArt: FirstInkMarkArt
    private var sketches: [Sketch] = []

    private enum Curve { case segment, linear, easeOut }

    private struct Sketch {
        let model: FirstInkSketch
        let rank: Int
        let root: CALayer
        let shadow: CALayer
        let card: CALayer
        let bezel: CALayer
        let thread: CAShapeLayer
        let strokes: [(layer: CAShapeLayer, start: Double, duration: Double, curve: Curve)]
    }

    init(scene: FirstInkScene, screen: CGRect, scale: CGFloat, root: CALayer, markArt: FirstInkMarkArt) {
        self.scene = scene
        self.screen = screen
        self.markArt = markArt
        // The mark, only on the screens it crosses.
        let markSpan = scene.bigMark.union(scene.landingMark).insetBy(dx: -markArt.pad, dy: -markArt.pad)
        if markSpan.intersects(screen) {
            let layer = CALayer()
            layer.bounds = markArt.bounds
            layer.contentsGravity = .resize
            layer.isHidden = true
            mark = layer
        } else {
            mark = nil
        }
        let ink = AereTheme.Swatch.ink.cgColor(dark: scene.dark)
        let card = AereTheme.Swatch.card.cgColor(dark: scene.dark)

        root.frame = CGRect(origin: .zero, size: screen.size)
        dim.frame = root.bounds
        dim.backgroundColor = CGColor(gray: 0, alpha: 1)
        dim.opacity = 0
        root.addSublayer(dim)

        // The paper: a flat colour plus a shared dot-grid tile. It clips itself to a circle (the bloom) or rounded
        // rectangle (the fold); its bounds origin always equals its frame origin, so its sublayers stay in this
        // screen's coordinates however it is cut.
        let sheet = root.bounds.insetBy(dx: -40, dy: -40)
        paper.frame = sheet
        paper.bounds = sheet
        paper.backgroundColor = AereTheme.Swatch.paper.cgColor(dark: scene.dark)
        paper.masksToBounds = true
        paper.cornerCurve = .circular
        paper.isHidden = true
        root.addSublayer(paper)
        let dotTile = AereTheme.dotSpacing * 32
        if let tile = Self.dotTile(color: AereTheme.Swatch.dots.cgColor(dark: scene.dark), size: dotTile, scale: scale) {
            // Keep the grid on global multiples of the dot spacing (y-up: anchored at this screen's top edge).
            let phase = CGPoint(x: -Self.mod(screen.minX, dotTile), y: Self.mod(screen.height + screen.minY, dotTile) - dotTile)
            paper.addSublayer(Self.tiles(tile, size: dotTile, scale: scale, cover: sheet, phase: phase))
        }

        if let mark { paper.addSublayer(mark) }

        // The sketched windows, each with its ink thread.
        let checkerTile: CGFloat = AereTheme.checkerCell * 2 * 128
        let checker = Self.checkerTile(color: ink, size: checkerTile, scale: scale)
        for (i, model) in scene.sketches.enumerated() {
            let w = model.frame.width, h = model.frame.height
            let local = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)

            let thread = Self.shape(in: paper.bounds, scale: scale, width: 2.5, color: ink)
            thread.isHidden = true
            paper.addSublayer(thread)

            let sketch = CALayer()
            sketch.bounds = local
            sketch.isHidden = true
            sketch.allowsGroupOpacity = false     // each piece fades on its own (as before), no offscreen pass

            let shadow = CALayer()
            shadow.bounds = local
            shadow.cornerRadius = 18
            shadow.masksToBounds = true
            shadow.opacity = 0
            shadow.allowsGroupOpacity = false
            if let checker {
                shadow.addSublayer(Self.tiles(checker, size: checkerTile, scale: scale, cover: local, phase: local.origin,
                                              smooth: true))
            }
            sketch.addSublayer(shadow)

            let cardLayer = CALayer()
            cardLayer.frame = local
            cardLayer.cornerRadius = 18
            cardLayer.backgroundColor = card
            cardLayer.opacity = 0
            sketch.addSublayer(cardLayer)

            let bezel = CALayer()
            bezel.frame = local
            bezel.cornerRadius = 18
            bezel.backgroundColor = model.colour.cgColor(dark: scene.dark)
            bezel.opacity = 0
            let inner = CALayer()
            inner.frame = CGRect(x: 9, y: 9, width: w - 18, height: h - 18)
            inner.cornerRadius = 11
            inner.backgroundColor = card
            bezel.addSublayer(inner)
            sketch.addSublayer(bezel)

            // Sketch paths are y-down around the window's centre: flip them into the layer's y-up space.
            var strokes: [(layer: CAShapeLayer, start: Double, duration: Double, curve: Curve)] = []
            func add(_ points: [CGPoint], width: CGFloat, start: Double, duration: Double, curve: Curve) {
                let layer = Self.shape(in: local, scale: scale, width: width, color: ink)
                let path = CGMutablePath()
                path.addLines(between: points.map { CGPoint(x: $0.x, y: -$0.y) })
                layer.path = path
                layer.strokeEnd = 0
                sketch.addSublayer(layer)
                strokes.append((layer: layer, start: start, duration: duration, curve: curve))
            }
            add(model.outer, width: 3, start: model.reach - 0.12, duration: 0.75, curve: .segment)
            add(model.inner, width: 1.8, start: model.reach + 0.05, duration: 0.65, curve: .segment)
            for (j, loop) in model.loops.enumerated() {
                add(loop, width: 2, start: model.reach + 0.25 + Double(j) * 0.07, duration: 0.22, curve: .linear)
            }
            for (j, line) in model.lines.enumerated() {
                add(line, width: 2, start: model.reach + 0.35 + Double(j) * 0.04, duration: 0.45, curve: .easeOut)
            }
            paper.addSublayer(sketch)
            sketches.append(Sketch(model: model, rank: scene.rank[i], root: sketch, shadow: shadow, card: cardLayer,
                                   bezel: bezel, thread: thread, strokes: strokes))
        }

        edge.borderColor = ink
        edge.cornerCurve = .circular
        edge.isHidden = true
        root.addSublayer(edge)

        caret.backgroundColor = AereTheme.Swatch.accent.cgColor(dark: scene.dark)
        caret.isHidden = true
        root.addSublayer(caret)
    }

    // MARK: Per frame

    func update(at t: Double, mark image: CGImage?) {
        let fold = CGFloat(T.fold(at: t))
        // The desktop dims while the caret waits, and comes back as the paper folds away.
        dim.opacity = Float(0.3 * ScribbleEase.segment(t, 0, 0.6) * (1 - Double(fold)))

        let bloom = T.bloomRadius(at: t, reach: scene.reach)
        let paperShown = t >= T.bloomStart && bloom > 0
        paper.isHidden = !paperShown
        if paperShown {
            let full = scene.reach + 2
            let rect: CGRect, corner: CGFloat
            if fold > 0 {
                // The sheet over every screen folds down into the onboarding window (the full circle and this
                // rectangle both cover every screen at fold 0, so the switch can't be seen).
                rect = FirstInkGeometry.lerp(scene.everything.insetBy(dx: -40, dy: -40), scene.landingFrame, fold)
                corner = 16 * fold
            } else {
                let r = min(full, bloom + 2)
                rect = CGRect(x: scene.centre.x - r, y: scene.centre.y - r, width: 2 * r, height: 2 * r)
                corner = r
            }
            let cut = local(rect)
            if paper.frame != cut || paper.cornerRadius != corner {
                paper.frame = cut
                paper.bounds = cut
                paper.cornerRadius = corner
            }

            // The inked edge of the spreading paper.
            let p = Double(bloom / max(1, scene.reach))
            edge.isHidden = !(fold == 0 && p < 1)
            if !edge.isHidden {
                let width = CGFloat(16 - 12 * p)
                edge.frame = local(rect).insetBy(dx: -width / 2, dy: -width / 2)
                edge.cornerRadius = corner + width / 2
                edge.borderWidth = width
                edge.opacity = Float(p < 0.75 ? 1 : 1 - (p - 0.75) / 0.25)
            }
        } else {
            edge.isHidden = true
        }

        updateMark(at: t, fold: fold, image: image)
        for sketch in sketches { update(sketch, at: t) }
        updateCaret(at: t)
    }

    /// The Aere mark draws itself as the windows arrive, then shrinks onto the welcome page's mark.
    private func updateMark(at t: Double, fold: CGFloat, image: CGImage?) {
        guard let mark else { return }
        mark.isHidden = t < T.markStart
        if let image { mark.contents = image }
        // Smooth shrinking onto the welcome page, once the image stops changing (mipmaps are built once).
        if t >= T.markStart + T.markDuration + 0.5, mark.minificationFilter != .trilinear { mark.minificationFilter = .trilinear }
        let rect = FirstInkGeometry.lerp(scene.bigMark, scene.landingMark, fold)
        mark.position = local(CGPoint(x: rect.midX, y: rect.midY))
        let s = rect.width / max(1, scene.landingMark.width)
        mark.transform = CATransform3DMakeScale(s, s, 1)
    }

    /// The red caret: blinks in the middle of the screen, then drops into the mark as it lands.
    private func updateCaret(at t: Double) {
        let blinkingOff = t > 0.5 && t < T.bloomStart && Int((t - 0.5) / 0.22) % 2 == 1
        guard t >= T.caretIn, t < T.markStart + T.markDuration, !blinkingOff else {
            caret.isHidden = true
            return
        }
        let pop = CGFloat(ScribbleEase.easeOut(ScribbleEase.linear(t, T.caretIn, 0.25)))
        let home = CGRect(x: scene.centre.x - 6, y: scene.centre.y - 48, width: 12, height: 96)
        let target = FirstInkGeometry.markCursor(in: scene.bigMark)
        let drop = CGFloat(ScribbleEase.segment(t, T.markStart + T.markDuration - 0.4, 0.4))
        var rect = FirstInkGeometry.lerp(home, target, drop)
        rect = CGRect(x: rect.minX, y: rect.midY - rect.height / 2 * pop, width: rect.width, height: rect.height * pop)
        caret.isHidden = false
        caret.frame = local(rect)
    }

    private func update(_ s: Sketch, at t: Double) {
        let g = T.gather(at: t, index: s.rank, count: scene.sketches.count)
        let shown = t >= s.model.reach - 0.12 && g < 1
        s.root.isHidden = !shown
        guard shown else {
            s.thread.isHidden = true
            return
        }
        let target = CGPoint(x: scene.bigMark.midX, y: scene.bigMark.midY)
        let at = FirstInkGeometry.spiral(from: s.model.centre, to: target, progress: g)
        let size = 1 - 0.93 * CGFloat(pow(g, 0.85))
        let alpha = Float(g < 0.78 ? 1 : 1 - (g - 0.78) / 0.22)

        // ink thread trailing the sketch into the mark
        s.thread.isHidden = g <= 0
        if g > 0 {
            let path = CGMutablePath()
            let from = max(0, g - 0.38)
            for i in 0...24 {
                let p = local(FirstInkGeometry.spiral(from: s.model.centre, to: target, progress: from + (g - from) * Double(i) / 24))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            s.thread.path = path
            s.thread.opacity = alpha
        }

        s.root.position = local(at)
        // y-up: the y-down turn runs the other way
        s.root.transform = CATransform3DScale(CATransform3DMakeRotation(-CGFloat(1.2 * g), 0, 0, 1), size, size, 1)
        s.root.opacity = alpha

        let fill = Float(ScribbleEase.segment(t, s.model.reach + 0.25, 0.35))
        let lift = 8 + 6 * CGFloat(ScribbleEase.segment(t, T.gatherStart - 0.2, 0.3))
        s.shadow.position = CGPoint(x: lift, y: -lift)
        s.shadow.opacity = fill
        s.card.opacity = fill
        s.bezel.opacity = fill > 0 ? Float(ScribbleEase.segment(t, T.colourStart + Double(s.rank) * 0.07, 0.22)) : 0
        for stroke in s.strokes {
            let x: Double
            switch stroke.curve {
            case .segment: x = ScribbleEase.segment(t, stroke.start, stroke.duration)
            case .linear: x = ScribbleEase.linear(t, stroke.start, stroke.duration)
            case .easeOut: x = ScribbleEase.easeOut(ScribbleEase.linear(t, stroke.start, stroke.duration))
            }
            let end = CGFloat(min(1, max(0, x)))
            if stroke.layer.strokeEnd != end { stroke.layer.strokeEnd = end }
        }
    }

    // MARK: Coordinates and building blocks

    private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screen.minX, y: screen.maxY - p.y) }

    private func local(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX - screen.minX, y: screen.maxY - r.maxY, width: r.width, height: r.height)
    }

    private static func mod(_ a: CGFloat, _ m: CGFloat) -> CGFloat { a - (a / m).rounded(.down) * m }

    /// A stroke-only shape layer whose coordinates are `space` (a sublayer filling its parent's bounds).
    private static func shape(in space: CGRect, scale: CGFloat, width: CGFloat, color: CGColor) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.frame = space
        layer.bounds = space
        layer.contentsScale = scale
        layer.fillColor = nil
        layer.strokeColor = color
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        return layer
    }

    /// A grid of layers sharing one tile image: the GPU repeats the texture and nothing is redrawn.
    private static func tiles(_ image: CGImage, size: CGFloat, scale: CGFloat, cover rect: CGRect, phase: CGPoint,
                              smooth: Bool = false) -> CALayer {
        let grid = CALayer()
        grid.frame = rect
        grid.bounds = rect
        let x0 = phase.x + ((rect.minX - phase.x) / size).rounded(.down) * size
        let y0 = phase.y + ((rect.minY - phase.y) / size).rounded(.down) * size
        var y = y0
        while y < rect.maxY {
            var x = x0
            while x < rect.maxX {
                let tile = CALayer()
                tile.frame = CGRect(x: x, y: y, width: size, height: size)
                tile.contents = image
                tile.contentsScale = scale
                // A shrinking sketch's 1.5 pt checker averages to grey instead of shimmering.
                if smooth { tile.minificationFilter = .trilinear }
                grid.addSublayer(tile)
                x += size
            }
            y += size
        }
        return grid
    }

    private static func bitmap(_ size: CGFloat, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let px = max(1, Int((size * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(px) / size, y: CGFloat(px) / size)
        draw(ctx)
        return ctx.makeImage()
    }

    /// The paper's dot grid, `size` points square (a whole number of dot spacings), drawn once.
    private static func dotTile(color: CGColor, size: CGFloat, scale: CGFloat) -> CGImage? {
        guard let dots = ScribbleTexture.dots(color, scale: scale) else { return nil }
        return bitmap(size, scale: scale) { ctx in
            ctx.draw(dots, in: CGRect(x: 0, y: 0, width: AereTheme.dotSpacing, height: AereTheme.dotSpacing), byTiling: true)
        }
    }

    /// The 50% checkerboard of hard shadows, `size` points square (a whole number of cells), drawn once.
    private static func checkerTile(color: CGColor, size: CGFloat, scale: CGFloat) -> CGImage? {
        guard let cell = ScribbleTexture.checker(color, scale: scale) else { return nil }
        return bitmap(size, scale: scale) { ctx in
            ctx.draw(cell, in: CGRect(x: 0, y: 0, width: AereTheme.checkerCell * 2, height: AereTheme.checkerCell * 2),
                     byTiling: true)
        }
    }
}
