//
//  DownloadActivity.swift
//  Aere Browser
//
//  (2026-12-10, owner: "no indication that the download is happening") The sidebar's Downloads button shows what
//  this window's downloads are doing, in Scribble:
//  - downloading: a hand-drawn ring around the arrow; red ink fills it with the overall progress (a short red
//    stroke chases round it while the size is unknown); the arrow keeps dropping into its tray; the ring boils.
//  - landed: when the last running download finishes, the ring closes and a few ink ticks burst out once.
//  - unseen: a red dot stays on the button until the Downloads card is opened.
//  Ticks at ≤ 30 fps only while something moves, in a visible window; Reduce Motion and the XCTest host draw the
//  same states as stills (no drop, chase, boil or burst).
//

import AppKit
import Foundation
import QuartzCore
import SwiftUI

/// What a window's downloads are doing, as the Downloads button shows it.
nonisolated enum DownloadActivity: Equatable, Sendable {
    case idle
    /// `progress` is 0…1 over the downloads whose size is known, nil while none of them knows its size.
    case downloading(count: Int, progress: Double?)
    /// Downloads that finished since the Downloads card was last opened.
    case unseen(count: Int)
    /// (2026-12-13) Nothing running, but downloads wait paused: the button stays in the footer (plain arrow) so
    /// Resume is a click away, and the tag at the button does not jump to the page's corner.
    case paused(count: Int)

    /// The summary of a window's listed downloads. `seenIDs` are the finished ones already shown in the card.
    @MainActor
    static func summarize(_ items: [DownloadItem], seenIDs: Set<UUID>) -> DownloadActivity {
        let running = items.filter { $0.status == .inProgress }
        if !running.isEmpty {
            let known = running.map(\.progress).filter { $0 >= 0 }
            let progress = known.isEmpty ? nil : min(1, max(0, known.reduce(0, +) / Double(known.count)))
            return .downloading(count: running.count, progress: progress)
        }
        let unseen = items.filter { $0.status == .finished && !seenIDs.contains($0.id) }.count
        if unseen > 0 { return .unseen(count: unseen) }
        let paused = items.filter { $0.status == .paused }.count
        return paused > 0 ? .paused(count: paused) : .idle
    }

    /// Read by VoiceOver and shown as the tooltip.
    var summary: String {
        switch self {
        case .idle:
            return "Downloads"
        case .downloading(let count, let progress):
            let what = count == 1 ? "Downloading" : "Downloading \(count) files"
            guard let progress else { return "\(what)…" }
            return "\(what) — \(Int((progress * 100).rounded())) %"
        case .unseen(let count):
            return count == 1 ? "Downloads — 1 new file" : "Downloads — \(count) new files"
        case .paused(let count):
            return count == 1 ? "Downloads — 1 paused" : "Downloads — \(count) paused"
        }
    }

    var isDownloading: Bool { if case .downloading = self { return true } else { return false } }
}

/// The sidebar's Downloads button with its activity drawn around the arrow (`aere.downloadsButton`, value =
/// `idle` / `downloading` / `unseen` / `paused`).
final class DownloadsActivityButton: ScribbleIconButton {
    /// Seconds for one drop of the arrow into its tray.
    static let dropCycle: CFTimeInterval = 0.9
    /// Seconds for the chasing stroke to go round once (size unknown).
    static let chaseCycle: CFTimeInterval = 1.3
    /// The one-shot burst when downloads land (a celebration like the update card's, not a UI transition).
    static let landDuration: CFTimeInterval = 0.6
    /// (2026-12-11) The squash and stretch when the flying slip lands in the button (DownloadNotice.swift).
    nonisolated static let gulpDuration: CFTimeInterval = 0.45
    /// The ring boils at 8 drawings a second, like Scribble's other boiling ink.
    static let boilRate: Double = 8

    var activity: DownloadActivity = .idle {
        didSet {
            guard activity != oldValue else { return }
            refreshDescription()
            updateClock()
            needsDisplay = true
            onActivityChange?()
        }
    }
    /// (2026-12-13 footer redesign) The activity changed: the sidebar shows the button only while it isn't idle.
    var onActivityChange: (() -> Void)?

    /// Times the button was drawn while animating (tests check the clock stops).
    private(set) var tickCount = 0
    /// Landings (downloads all finished) seen, with or without motion (tests).
    private(set) var landingRequests = 0
    private var clockStart = CACurrentMediaTime()
    private var landingStart: CFTimeInterval?
    private var gulpStart: CFTimeInterval?
    /// Gulps asked for, with or without motion (tests).
    private(set) var gulpRequests = 0
    private var timer: Timer?
    private var occlusionObserver: NSObjectProtocol?

    init() {
        super.init(glyph: .download, identifier: "aere.downloadsButton", label: "Downloads")
        refreshDescription()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Main-actor isolated like ScribbleIconButton's own deinit (an override can't change the isolation).
    isolated deinit {
        timer?.invalidate()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }

    /// Shows `activity`. `landed` = the downloads just stopped and at least one of them finished during this run
    /// (a cancel, a failure or a switch to another profile's Space is not a landing).
    func show(_ activity: DownloadActivity, landed: Bool) {
        let landing = landed && !activity.isDownloading
        if landing { beginLanding() }
        self.activity = activity
        updateClock()
        // `activity`'s didSet redraws a change; an equal refresh (a tab switch) draws nothing (PerfAndDeadCode).
        if landing { needsDisplay = true }
    }

    var isClockRunning: Bool { timer != nil }

    private var motionAllowed: Bool {
        if AereTheme.reduceMotion { return false }
        if AereLaunchOptions.current.isUITesting { return false }
        return true
    }

    private var isOnScreen: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor, alphaValue > 0 else { return false }
        return window.occlusionState.contains(.visible)
    }

    private var isGulping: Bool {
        guard let gulpStart else { return false }
        return CACurrentMediaTime() - gulpStart < Self.gulpDuration
    }

    /// (2026-12-11) The flying slip landed: the button swallows it with a squash and a stretch that settles.
    func gulp() {
        gulpRequests += 1
        gulpStart = motionAllowed && isOnScreen ? CACurrentMediaTime() : nil
        updateClock()
        needsDisplay = true
    }

    /// The gulp's horizontal / vertical scale `t` seconds in (pure, for tests): a damped wobble, 1 at both ends.
    nonisolated static func gulpScale(at t: Double) -> (x: CGFloat, y: CGFloat) {
        guard t > 0, t < gulpDuration else { return (1, 1) }
        let f = t / gulpDuration
        let s = CGFloat(0.15 * sin(f * .pi * 2.5) * pow(1 - f, 1.4))
        return (1 + s, 1 - s)
    }

    private var isLanding: Bool {
        guard let landingStart else { return false }
        return CACurrentMediaTime() - landingStart < Self.landDuration
    }

    private func refreshDescription() {
        let text = activity.summary
        toolTip = text
        setAccessibilityLabel(text)
        switch activity {
        case .idle: setAccessibilityValue("idle")
        case .downloading: setAccessibilityValue("downloading")
        case .unseen: setAccessibilityValue("unseen")
        case .paused: setAccessibilityValue("paused")
        }
    }

    private func beginLanding() {
        landingRequests += 1
        // Without motion there is no burst: the button goes straight to its still state.
        landingStart = motionAllowed && isOnScreen ? CACurrentMediaTime() : nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.updateClock() } }
        }
        updateClock()
    }

    override func viewDidHide() { super.viewDidHide(); updateClock() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateClock() }

    /// Starts the ≤ 30 fps clock only while something moves on screen; stops it otherwise.
    func updateClock() {
        let wants = motionAllowed && isOnScreen && (activity.isDownloading || isLanding || isGulping)
        if wants, timer == nil {
            clockStart = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !wants {
            // A burst cut short (window hidden or occluded, sidebar folded away) is dropped, never resumed: a kept
            // `landingStart` with no clock would hold the landing face in .idle (review of #1414).
            landingStart = nil
            gulpStart = nil
            if let timer {
                timer.invalidate()
                self.timer = nil
                needsDisplay = true
            }
        }
    }

    private func tick() {
        tickCount += 1
        needsDisplay = true
        if !motionAllowed {  // Reduce Motion switched on mid-download
            updateClock()
        } else if !activity.isDownloading, !isLanding, !isGulping {
            landingStart = nil
            gulpStart = nil
            updateClock()
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if let gulpStart, isClockRunning {
            let scale = Self.gulpScale(at: CACurrentMediaTime() - gulpStart)
            ctx.translateBy(x: bounds.midX, y: bounds.midY)
            ctx.scaleBy(x: scale.x, y: scale.y)
            ctx.translateBy(x: -bounds.midX, y: -bounds.midY)
        }
        if case .idle = activity, !isLanding {
            super.draw(dirtyRect)
            return
        }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let moving = isClockRunning
        let t = moving ? CACurrentMediaTime() - clockStart : 0
        let boil = moving ? Int(t * Self.boilRate) : 0
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(bounds.width, bounds.height) / 2 - 2.5
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch activity {
        case .downloading(_, let progress):
            // Track: a faint hand-drawn ring.
            stroke(ctx, ring(center: center, radius: radius, from: 0, to: 1, seed: seed &+ boil), .inkFaint, 1.3, dark)
            // Ink: the progress arc from 12 o'clock, or a chasing stroke while the size is unknown.
            if let progress {
                if progress > 0.005 {
                    stroke(ctx, ring(center: center, radius: radius, from: 0, to: progress, seed: seed &+ 7 &+ boil),
                           .accent, 2, dark)
                }
            } else {
                let start = moving ? (t / Self.chaseCycle).truncatingRemainder(dividingBy: 1) : 0
                stroke(ctx, ring(center: center, radius: radius, from: start, to: start + 0.28, seed: seed &+ 11 &+ boil),
                       .accent, 2, dark)
            }
            let drop = moving ? CGFloat((t / Self.dropCycle).truncatingRemainder(dividingBy: 1)) : 0.35
            drawArrow(ctx, center: center, drop: drop, dark: dark)
        case .unseen, .idle, .paused:
            drawArrow(ctx, center: center, drop: 0.35, dark: dark)
            if let landingStart, moving {
                let f = min(1, (CACurrentMediaTime() - landingStart) / Self.landDuration)
                drawBurst(ctx, center: center, radius: radius, fraction: CGFloat(f), dark: dark)
            }
            if case .unseen = activity { drawDot(ctx, dark: dark) }
        }
    }

    /// The arrow falls from above into the tray: `drop` 0…1 is one cycle (fades in at the top, out at the tray).
    private func drawArrow(_ ctx: CGContext, center: CGPoint, drop: CGFloat, dark: Bool) {
        let box = bounds.insetBy(dx: 7, dy: 7)
        let trayY = box.maxY - 1.5
        let shaft: CGFloat = box.height * 0.42
        let travel: CGFloat = 5
        let tipY = trayY - 3 - travel + travel * drop
        let alpha: CGFloat = drop < 0.15 ? drop / 0.15 : (drop > 0.8 ? max(0, (1 - drop) / 0.2) : 1)
        let color = isEnabled ? glyphColor : .inkFaint
        ctx.saveGState()
        ctx.setAlpha(max(0.15, alpha))
        var path = Path()
        ScribblePen.addCurve(&path, through: ScribblePen.linePoints(from: CGPoint(x: center.x, y: tipY - shaft),
                                                                   to: CGPoint(x: center.x, y: tipY),
                                                                   seed: seed, wobble: 0.35, step: 3))
        let wing = shaft * 0.42
        path.move(to: CGPoint(x: center.x - wing, y: tipY - wing))
        path.addLine(to: CGPoint(x: center.x, y: tipY))
        path.addLine(to: CGPoint(x: center.x + wing, y: tipY - wing))
        stroke(ctx, path.cgPath, color, 1.6, dark)
        ctx.restoreGState()
        let tray = ScribblePen.linePoints(from: CGPoint(x: box.minX + 1, y: trayY), to: CGPoint(x: box.maxX - 1, y: trayY),
                                          seed: seed &+ 1, wobble: 0.35, step: 3)
        stroke(ctx, ScribblePen.curve(through: tray).cgPath, color, 1.6, dark)
    }

    /// Five ink ticks fly out of the ring and fade.
    private func drawBurst(_ ctx: CGContext, center: CGPoint, radius: CGFloat, fraction f: CGFloat, dark: Bool) {
        let eased = 1 - (1 - f) * (1 - f)
        ctx.saveGState()
        ctx.setAlpha(1 - f)
        stroke(ctx, ring(center: center, radius: radius, from: 0, to: 1, seed: seed &+ 7), .accent, 2, dark)
        for i in 0..<5 {
            let angle = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / 5 + CGFloat(ScribblePen.jitter(seed, i)) * 0.3
            let inner = radius + 1 + 3 * eased
            let outer = inner + 3.5 * (1 - f * 0.5)
            var path = Path()
            path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
            path.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
            stroke(ctx, path.cgPath, .accent, 1.5, dark)
        }
        ctx.restoreGState()
    }

    /// The red "new file" dot at the top right.
    private func drawDot(_ ctx: CGContext, dark: Bool) {
        let dot = CGRect(x: bounds.maxX - 8.5, y: bounds.minY + 1.5, width: 6.5, height: 6.5)
        ctx.addPath(ScribblePen.roughRoundedRect(dot, radius: 3.25, seed: seed &+ 3, wobble: 0.25, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
    }

    /// A hand-drawn arc from `from` to `to` turns (0 = 12 o'clock, clockwise on screen; the view is flipped).
    private func ring(center: CGPoint, radius: CGFloat, from: Double, to: Double, seed: Int) -> CGPath {
        let span = max(0.001, to - from)
        let steps = max(4, Int(span * 28))
        var points: [CGPoint] = []
        for i in 0...steps {
            let turn = from + span * Double(i) / Double(steps)
            let angle = CGFloat(turn * 2 * .pi) - .pi / 2
            let r = radius + CGFloat(ScribbleNoise.wobble(turn * 3, seed: seed)) * 0.45
            points.append(CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r))
        }
        return ScribblePen.curve(through: points).cgPath
    }

    private func stroke(_ ctx: CGContext, _ path: CGPath, _ swatch: AereTheme.Swatch, _ width: CGFloat, _ dark: Bool) {
        ctx.addPath(path)
        ctx.setStrokeColor(swatch.cgColor(dark: dark))
        ctx.setLineWidth(width)
        ctx.strokePath()
    }
}
