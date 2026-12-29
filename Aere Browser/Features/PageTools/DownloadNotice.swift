//
//  DownloadNotice.swift
//  Aere Browser
//
//  (2026-12-11, owner: "whenever something is downloaded, it's not apparent that the download button has the
//  download at the bottom left … I'd like a stronger attention animation that shows the download started happening,
//  in progress, etc. and that it's accessible from that button") Two Scribble pieces on top of the Downloads
//  button's own ring (DownloadActivity.swift):
//
//  1. The flight (`DownloadFlightView`): when a download starts, the file pops out of the page as a small dog-eared
//     paper slip with its extension inked on it, hops, and is thrown along a dotted ink arc into the Downloads
//     button, spinning and shrinking as it goes. The button gulps it (squash and stretch, `gulp()`).
//  2. The tag (`DownloadTagView`, `aere.downloadTag`): a small card that springs out of the button with a tail
//     pointing at it: the file's slip, "Downloading", the name, a percentage and a red ink line that fills (a short
//     stroke chases along while the size is unknown). It folds back into the button after a few seconds (not while
//     the pointer is on it). When the downloads land it springs out again: a red tick is drawn over the slip, ink
//     ticks burst and "Saved to Downloads" says where the file went. Clicking it opens the recent
//     downloads, which it grows into (RecentDownloadsCard.swift).
//     With the sidebar collapsed (and not slid in) the tag sits at the page card's bottom corner on the sidebar's
//     side, pointing at the edge the sidebar comes from, and the slip flies there.
//
//  Only the window in front announces (another window that lists the same download keeps just the ring), and not
//  while a card is laid over the window. Motion as the rest of Scribble: one-shots and only while visible; the tag
//  ticks at ≤ 30 fps (its outline boils at 8 drawings a second), the flight at the display's rate up to 60 fps for
//  its 1.1 s (a slip crossing the window at 30 fps reads as jumps). Reduce Motion and the test host: no flight, no
//  spring, no boil; the tag just appears and goes. `timeOverride` pins frames (tests, recordings).
//

import AppKit
import QuartzCore
import SwiftUI

// MARK: - The paper slip

/// A downloaded file as a small paper slip: dog-eared top corner, ink outline, checker shadow, the extension inked on
/// it and two lines of "handwriting".
enum DownloadSlipPainter {
    static let size = NSSize(width: 22, height: 28)

    /// "PDF", "ZIP"… (at most 4 letters) or "" when the name has no short extension.
    nonisolated static func badge(for filename: String) -> String {
        let ext = (filename as NSString).pathExtension
        guard !ext.isEmpty, ext.count <= 5 else { return "" }
        return String(ext.uppercased().prefix(4))
    }

    /// Draws the slip in `rect` (flipped coordinates). `check` 0…1 draws the red tick over it (pen order).
    static func draw(_ ctx: CGContext, in rect: CGRect, badge: String, seed: Int, dark: Bool, check: Double = 0) {
        let fold = min(rect.width, rect.height) * 0.32
        func outline(_ r: CGRect, _ seed: Int) -> CGPath {
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX - fold, y: r.minY),
                           CGPoint(x: r.maxX, y: r.minY + fold), CGPoint(x: r.maxX, y: r.maxY),
                           CGPoint(x: r.minX, y: r.maxY)]
            var points: [CGPoint] = []
            for i in 0..<corners.count {
                let edge = ScribblePen.linePoints(from: corners[i], to: corners[(i + 1) % corners.count], seed: seed &+ i,
                                                  wobble: 0.3, step: 3)
                points += i == 0 ? edge : Array(edge.dropFirst())
            }
            var path = ScribblePen.curve(through: points)
            path.closeSubpath()
            return path.cgPath
        }
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        ScribbleTexture.fillChecker(ctx, area: outline(rect.offsetBy(dx: 2, dy: 2), seed), color: ink,
                                    cell: AereTheme.checkerCell)
        let body = outline(rect, seed)
        ctx.addPath(body)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(body)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(1.4)
        ctx.strokePath()
        // The dog-ear's fold.
        var ear = Path()
        ear.move(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        ear.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + fold),
                         control: CGPoint(x: rect.maxX - fold * 0.9, y: rect.minY + fold * 0.95))
        ctx.addPath(ear.cgPath)
        ctx.setLineWidth(1.1)
        ctx.strokePath()
        // Two lines of handwriting near the top.
        let secondary = AereTheme.Swatch.inkSecondary.cgColor(dark: dark)
        ctx.setStrokeColor(secondary)
        ctx.setLineWidth(1)
        for (i, width) in [0.42, 0.6].enumerated() {
            let y = rect.minY + rect.height * (0.27 + 0.13 * Double(i))
            let line = ScribblePen.linePoints(from: CGPoint(x: rect.minX + rect.width * 0.18, y: y),
                                              to: CGPoint(x: rect.minX + rect.width * (0.18 + width), y: y),
                                              seed: seed &+ 20 &+ i, wobble: 0.35, step: 2)
            ctx.addPath(ScribblePen.curve(through: line).cgPath)
            ctx.strokePath()
        }
        // The extension, in ink.
        if !badge.isEmpty {
            let size = max(5, min(rect.width * (badge.count > 3 ? 0.27 : 0.33), 9))
            let text = NSAttributedString(string: badge, attributes: [
                .font: AereTheme.nsBodyFont(size: size, weight: .heavy),
                .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
            ])
            let textSize = text.size()
            let origin = CGPoint(x: rect.midX - textSize.width / 2, y: rect.minY + rect.height * 0.6 - textSize.height / 2)
            ctx.saveGState()
            ctx.setAlpha(CGFloat(1 - 0.85 * min(1, check * 1.6)))  // the tick takes its place once done
            NSGraphicsContext.saveGraphicsState()
            text.draw(at: origin)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
        } else {
            let y = rect.minY + rect.height * 0.66
            let line = ScribblePen.linePoints(from: CGPoint(x: rect.minX + rect.width * 0.18, y: y),
                                              to: CGPoint(x: rect.maxX - rect.width * 0.2, y: y), seed: seed &+ 30,
                                              wobble: 0.35, step: 2)
            ctx.addPath(ScribblePen.curve(through: line).cgPath)
            ctx.strokePath()
        }
        // The red tick, drawn over the slip in pen order.
        if check > 0 {
            let box = CGRect(x: rect.minX + rect.width * 0.12, y: rect.minY + rect.height * 0.3,
                             width: rect.width * 0.95, height: rect.height * 0.55)
            let tick = ScribblePen.checkmark(in: box, seed: seed &+ 40).trimmedPath(from: 0, to: CGFloat(min(1, check)))
            ctx.addPath(tick.cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.marker)
            ctx.strokePath()
        }
    }

    /// `count` ink ticks flying out of a circle round `center` (`f` 0…1 = the burst's progress; they fade out).
    static func drawBurst(_ ctx: CGContext, center: CGPoint, radius: CGFloat, fraction f: Double, count: Int, seed: Int,
                          color: CGColor) {
        guard f > 0, f < 1 else { return }
        let eased = CGFloat(ScribbleEase.easeOut(f))
        ctx.saveGState()
        ctx.setAlpha(CGFloat(1 - f * f))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        for i in 0..<count {
            let angle = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / CGFloat(count) + ScribblePen.jitter(seed, i) * 0.35
            let inner = radius + 9 * eased
            let outer = inner + 5 * (1 - CGFloat(f) * 0.6)
            ctx.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
            ctx.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// Shared gates for the download notice's motion.
@MainActor
enum DownloadNoticeMotion {
    /// Nothing moves under Reduce Motion or the test hosts.
    static var allowed: Bool {
        if AereTheme.reduceMotion { return false }
        let options = AereLaunchOptions.current
        return !(options.isXCTestHost || options.isUITesting)
    }

    static func isOnScreen(_ view: NSView) -> Bool {
        guard let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor else { return false }
        return window.occlusionState.contains(.visible)
    }
}

// MARK: - The flight

/// The slip thrown from the page into the Downloads button along a dotted ink arc. One-shot; removes itself.
final class DownloadFlightView: FlippedDrawnView {
    static let identifier = "aere.downloadFlight"
    /// The whole flight: pop and hop (0.22 s), the throw (0.74 s), the landing (0.14 s).
    nonisolated static let duration: Double = 1.1
    nonisolated static let popEnd: Double = 0.22
    nonisolated static let flyEnd: Double = 0.96

    /// What the flight looks like at `t` seconds (pure, for tests).
    nonisolated struct Pose: Equatable {
        /// 0…1 along the arc.
        var along: Double = 0
        var scale: CGFloat = 1
        var tilt: CGFloat = 0
        var lift: CGFloat = 0
        var alpha: CGFloat = 1
        /// The visible piece of the dotted trail, 0…1 along the arc.
        var trailFrom: Double = 0
        var trailTo: Double = 0
        /// 0…1 progress of the little puff of ink where the slip leaves the page (0 = none).
        var puff: Double = 0
        var landed = false
    }

    nonisolated static func pose(at t: Double) -> Pose {
        var pose = Pose()
        func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
        pose.puff = t > 0.04 ? clamp((t - 0.04) / 0.36) : 0
        if t < popEnd {
            // Pops out of the page with an overshoot and a little hop.
            let f = clamp(t / popEnd)
            pose.scale = CGFloat(f < 0.6 ? 1.15 * ScribbleEase.easeOut(f / 0.6) : 1.15 - 0.15 * ScribbleEase.smooth((f - 0.6) / 0.4))
            pose.lift = -CGFloat(9 * sin(.pi * f))
            pose.tilt = -CGFloat(0.22 * f)
            pose.alpha = CGFloat(min(1, f / 0.35))
        } else if t < flyEnd {
            // Thrown: an S-curve along the arc, spinning a little, shrinking towards the button.
            let g = clamp((t - popEnd) / (flyEnd - popEnd))
            let u = ScribbleEase.smooth(g)
            pose.along = u
            pose.scale = CGFloat(1 - 0.48 * u)
            pose.tilt = CGFloat(-0.22 + 0.75 * u + 0.1 * sin(g * .pi * 3) * (1 - g))
            pose.trailTo = u
            pose.trailFrom = max(0, u - 0.5)
        } else {
            // Lands: dives into the button; the trail is wiped up behind it.
            let f = clamp((t - flyEnd) / (duration - flyEnd))
            pose.along = 1
            pose.scale = CGFloat(0.52 * (1 - f))
            pose.tilt = 0.53
            pose.alpha = CGFloat(1 - f)
            pose.trailTo = 1
            pose.trailFrom = 0.5 + 0.5 * ScribbleEase.easeOut(f)
            pose.landed = true
        }
        return pose
    }

    /// Start, end and the arc's control point, in this view's coordinates.
    let start: CGPoint
    let end: CGPoint
    let control: CGPoint
    let badge: String
    /// What the tag shows when this flight lands (a start during the flight updates it).
    var pendingContent: DownloadTagView.Content?
    /// Runs once when the slip reaches the button (at once when nothing moves).
    var onLanded: (() -> Void)?
    /// Runs when the flight is over (the view is about to go).
    var onFinished: (() -> Void)?
    /// Pins the clock (seconds into the flight). Tests and recordings.
    var timeOverride: Double? { didSet { needsDisplay = true } }
    private(set) var didLand = false
    private var startTime = CACurrentMediaTime()
    private var link: CADisplayLink?
    private let seed: Int

    /// A flight from `from` to `to` (both in `host` coordinates) inside `host`'s bounds.
    init(from: CGPoint, to: CGPoint, in hostBounds: NSRect, badge: String) {
        let lift = max(70, min(170, abs(to.x - from.x) * 0.35 + 40))
        let peak = max(hostBounds.minY + 24, min(from.y, to.y) - lift)
        let control = CGPoint(x: (from.x + to.x) / 2 + (from.x - to.x) * 0.12, y: peak)
        let hull = NSRect(x: min(from.x, to.x, control.x), y: min(from.y, to.y, control.y),
                          width: max(from.x, to.x, control.x) - min(from.x, to.x, control.x),
                          height: max(from.y, to.y, control.y) - min(from.y, to.y, control.y))
        let frame = hull.insetBy(dx: -40, dy: -40).integral
        start = CGPoint(x: from.x - frame.minX, y: from.y - frame.minY)
        end = CGPoint(x: to.x - frame.minX, y: to.y - frame.minY)
        self.control = CGPoint(x: control.x - frame.minX, y: control.y - frame.minY)
        self.badge = badge
        seed = AereTheme.seed(for: "downloadFlight.\(badge)")
        super.init(frame: frame)
        ScribbleLabels.identify(self, Self.identifier)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Starts the flight; without motion (Reduce Motion, tests, window not on screen) it lands at once.
    func run() {
        guard DownloadNoticeMotion.allowed, DownloadNoticeMotion.isOnScreen(self) else { return finish() }
        startTime = CACurrentMediaTime()
        let link = displayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = CACurrentMediaTime() - startTime
        if t >= Self.flyEnd { land() }
        if t >= Self.duration || !DownloadNoticeMotion.isOnScreen(self) { return finish() }
        needsDisplay = true
    }

    private func land() {
        guard !didLand else { return }
        didLand = true
        onLanded?()
    }

    /// Lands (if it hasn't) and goes.
    func finish() {
        link?.invalidate()
        link = nil
        land()
        removeFromSuperview()
        onFinished?()
        onFinished = nil
    }

    /// The arc at `u` 0…1 (quadratic Bézier).
    func point(at u: Double) -> CGPoint {
        let u = CGFloat(u), v = 1 - u
        return CGPoint(x: v * v * start.x + 2 * v * u * control.x + u * u * end.x,
                       y: v * v * start.y + 2 * v * u * control.y + u * u * end.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t = timeOverride ?? (CACurrentMediaTime() - startTime)
        guard t >= 0, t < Self.duration else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let pose = Self.pose(at: t)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // The dotted ink trail: a hand-drawn arc, only the stretch behind the slip, as round dots.
        if pose.trailTo - pose.trailFrom > 0.01 {
            let steps = max(6, Int((pose.trailTo - pose.trailFrom) * 60))
            var points: [CGPoint] = []
            for i in 0...steps {
                let u = pose.trailFrom + (pose.trailTo - pose.trailFrom) * Double(i) / Double(steps)
                let p = point(at: u)
                let wobble = CGFloat(ScribbleNoise.wobble(u * 5, seed: seed)) * 2.2
                points.append(CGPoint(x: p.x + wobble, y: p.y - wobble * 0.6))
            }
            ctx.addPath(ScribblePen.curve(through: points).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(2.4)
            ctx.setLineDash(phase: 0, lengths: [0.01, 7])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        // A puff of ink where it left the page.
        DownloadSlipPainter.drawBurst(ctx, center: start, radius: 12, fraction: pose.puff, count: 5, seed: seed,
                                      color: AereTheme.Swatch.ink.cgColor(dark: dark))

        // The slip.
        guard pose.scale > 0.01, pose.alpha > 0.01 else { return }
        let at = point(at: pose.along)
        let size = DownloadSlipPainter.size
        ctx.saveGState()
        ctx.setAlpha(pose.alpha)
        ctx.translateBy(x: at.x, y: at.y + pose.lift)
        ctx.rotate(by: pose.tilt)
        ctx.scaleBy(x: pose.scale * 1.7, y: pose.scale * 1.7)
        DownloadSlipPainter.draw(ctx, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height),
                                 badge: badge, seed: seed, dark: dark)
        ctx.restoreGState()
    }
}

// MARK: - The tag

/// The card that springs out of the Downloads button (`aere.downloadTag`; value `hidden` / `running` / `done` /
/// `failed`).
final class DownloadTagView: FlippedDrawnView {
    static let identifier = "aere.downloadTag"

    enum Phase: String { case running, done, failed, paused }

    /// (Decisions 2026-12-13) The tag's own button for one download: Pause (running), Resume (paused), Try Again (failed).
    enum Action: String, Equatable {
        case pause, resume, retry

        var label: String {
            switch self {
            case .pause: "Pause"
            case .resume: "Resume"
            case .retry: "Try Again"
            }
        }

        var glyph: ScribbleGlyph {
            switch self {
            case .pause: .pause
            case .resume: .play
            case .retry: .reload
            }
        }
    }

    struct Content: Equatable {
        var phase: Phase
        var title: String
        var detail: String
        /// 0…1, nil = size unknown (running only).
        var progress: Double?
        var badge: String
        /// (Decisions 2026-12-13) The button the tag offers, and the download it acts on (one download only).
        var action: Action? = nil
        var itemID: UUID? = nil

        /// What a window's running downloads show.
        static func running(_ items: [DownloadItem]) -> Content? {
            guard let first = items.first else { return nil }
            let known = items.map(\.progress).filter { $0 >= 0 }
            let progress = known.isEmpty ? nil : min(1, max(0, known.reduce(0, +) / Double(known.count)))
            let detail = items.count == 1 ? first.displayName : items.map(\.displayName).joined(separator: ", ")
            let pausable = items.count == 1 && first.canPause
            return Content(phase: .running, title: items.count == 1 ? "Downloading" : "Downloading \(items.count) files",
                           detail: detail, progress: progress, badge: DownloadSlipPainter.badge(for: first.displayName),
                           action: pausable ? .pause : nil, itemID: pausable ? first.id : nil)
        }

        /// (Decisions 2026-12-13) A download paused from the tag (or the list) while the tag is out: "Paused", its
        /// progress kept, and Resume.
        static func paused(_ items: [DownloadItem]) -> Content? {
            guard let last = items.last else { return nil }
            let one = items.count == 1
            return Content(phase: .paused, title: one ? "Paused" : "\(items.count) downloads paused",
                           detail: one ? last.displayName : items.map(\.displayName).joined(separator: ", "),
                           progress: one && last.progress > 0 ? last.progress : nil,
                           badge: DownloadSlipPainter.badge(for: last.displayName),
                           action: one ? .resume : nil, itemID: one ? last.id : nil)
        }

        /// What downloads that just finished show. (Play-test 2026-12-13) Names the folder the files went to:
        /// "Saved to Downloads" only when they went to the Downloads folder, not to one picked in the save panel.
        static func done(_ items: [DownloadItem]) -> Content? {
            guard let last = items.last else { return nil }
            let detail = items.count == 1 ? last.displayName : "\(items.count) files"
            return Content(phase: .done, title: savedTitle(items), detail: detail, progress: 1,
                           badge: DownloadSlipPainter.badge(for: last.displayName))
        }

        /// (Play-test 2026-12-13) What downloads that failed in the run that just ended show (before, a failure only
        /// folded the tag away, so the person never learnt the file didn't come).
        static func failed(_ items: [DownloadItem]) -> Content? {
            guard let last = items.last else { return nil }
            let detail = items.count == 1 ? last.displayName : "\(items.count) files"
            let retryable = items.count == 1 && last.canRetry
            return Content(phase: .failed, title: items.count == 1 ? "Download failed" : "Downloads failed",
                           detail: detail, progress: nil, badge: DownloadSlipPainter.badge(for: last.displayName),
                           action: retryable ? .retry : nil, itemID: retryable ? last.id : nil)
        }

        static func savedTitle(_ items: [DownloadItem]) -> String {
            let chosen = items.filter(\.askedWhereToSave)
            guard !chosen.isEmpty else { return "Saved to Downloads" }
            let folders = Set(items.compactMap { $0.destination?.deletingLastPathComponent().standardizedFileURL })
            guard folders.count == 1, let folder = folders.first else { return "Saved" }
            return "Saved to \(FileManager.default.displayName(atPath: folder.path))"
        }

        var percentText: String? {
            guard phase == .running || phase == .paused, let progress else { return nil }
            return "\(Int((progress * 100).rounded())) %"
        }

        var summary: String {
            let what = detail.isEmpty ? title : "\(title): \(detail)"
            return percentText.map { "\(what) — \($0)" } ?? what
        }
    }

    /// Where the anchor is, seen from the card.
    enum Tail: Equatable { case below, leading, trailing }

    /// The card's size with its checker shadow.
    static let cardSize = NSSize(width: 228, height: 59)
    static let tailLength: CGFloat = 9
    /// Room round the card for the spring's overshoot and the ink burst.
    static let margin: CGFloat = 30
    /// How long the tag stays out before it folds into the button (running / done). Tests change them.
    static var runningHold: TimeInterval = 3.5
    static var doneHold: TimeInterval = 4.5
    /// After the pointer leaves the tag.
    static var hoverHold: TimeInterval = 1.2
    nonisolated static let springDuration: Double = 0.36
    nonisolated static let foldDuration: Double = 0.2
    nonisolated static let stampDuration: Double = 0.6
    static let boilRate: Double = 8
    static let chaseCycle: Double = 1.3

    var onOpen: (() -> Void)?
    /// (Decisions 2026-12-13) The tag's button was pressed (`aere.downloadTagAction`).
    var onAction: ((Action, UUID) -> Void)?
    /// (Decisions 2026-12-13) Pause / Resume / Try Again for the one download the tag shows; hidden while the card
    /// springs or folds (it would not follow the drawn motion).
    let actionButton = ScribbleIconButton(glyph: .pause, identifier: "aere.downloadTagAction", label: "Pause")
    private(set) var content: Content?
    /// Out (or springing out); false once it starts folding.
    private(set) var isShown = false
    private(set) var tail: Tail = .below
    /// The card face (with shadow) and the tail's tip, in this view's coordinates.
    private(set) var cardRect = NSRect.zero
    private(set) var tip = CGPoint.zero
    /// Times it was stamped done (tests).
    private(set) var stampCount = 0
    /// Pins the clock for every running motion (seconds since it started). Tests and recordings.
    var timeOverride: Double? { didSet { needsDisplay = true } }

    private var springStart: CFTimeInterval?
    private var foldStart: CFTimeInterval?
    private var stampStart: CFTimeInterval?
    private var clockStart = CACurrentMediaTime()
    private var link: CADisplayLink?
    private var holdWork: DispatchWorkItem?
    private var isHovering = false
    private var trackingArea: NSTrackingArea?
    private let seed = AereTheme.seed(for: DownloadTagView.identifier)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, Self.identifier, label: "Show Downloads")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue("hidden")
        isHidden = true
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        actionButton.isHidden = true
        addSubview(actionButton)
    }

    @objc private func actionPressed() {
        guard let action = content?.action, let id = content?.itemID else { return }
        // Try Again turns the failure back into a download: the running progress may replace it now.
        if action == .retry { content?.phase = .running }
        holdWork?.cancel()
        onAction?(action, id)
        if isShown { scheduleFold(after: Self.doneHold) }
    }

    /// The card's face (without its checker shadow), in this view's coordinates.
    private var faceRect: NSRect {
        let off = AereTheme.compactShadowOffset
        return NSRect(x: cardRect.minX + 1, y: cardRect.minY + 1, width: cardRect.width - off - 2,
                      height: cardRect.height - off - 2)
    }

    static let actionSide: CGFloat = 24

    /// Shows the button for the content's action once the card is at rest.
    private func updateActionButton() {
        let springing = elapsed(springStart).map { $0 < Self.springDuration } ?? false
        let show = isShown && !isHidden && foldStart == nil && !springing && content?.action != nil
        if let action = content?.action {
            actionButton.glyph = action.glyph
            let name = content?.detail ?? ""
            ScribbleLabels.identify(actionButton, "aere.downloadTagAction", label: name.isEmpty ? action.label : "\(action.label) \(name)")
            actionButton.setAccessibilityValue(action.rawValue)
        }
        let face = faceRect
        actionButton.frame = NSRect(x: face.maxX - 8 - Self.actionSide, y: face.midY - Self.actionSide / 2 - 3,
                                    width: Self.actionSide, height: Self.actionSide)
        if actionButton.isHidden == show { actionButton.isHidden = !show }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var stateDescription: String { isShown ? (content?.phase.rawValue ?? "hidden") : "hidden" }

    // MARK: Placement

    /// Puts the card at `card` (superview coordinates, shadow included) with its tail touching `tip`.
    func place(card: NSRect, tip tipPoint: CGPoint, tail: Tail) {
        let m = Self.margin
        let outer = card.union(NSRect(x: tipPoint.x - 1, y: tipPoint.y - 1, width: 2, height: 2)).insetBy(dx: -m, dy: -m).integral
        let localCard = card.offsetBy(dx: -outer.minX, dy: -outer.minY)
        let localTip = CGPoint(x: tipPoint.x - outer.minX, y: tipPoint.y - outer.minY)
        guard outer != frame || localCard != cardRect || localTip != tip || tail != self.tail else { return }
        frame = outer
        cardRect = localCard
        tip = localTip
        self.tail = tail
        updateActionButton()
        needsDisplay = true
    }

    // MARK: State

    /// Shows `content`: springs out when hidden, stamps a tick when it turns done, and (re)starts the hold.
    func present(_ content: Content) {
        let wasShown = isShown
        let turnsDone = content.phase == .done && self.content?.phase != .done
        self.content = content
        isShown = true
        foldStart = nil
        isHidden = false
        alphaValue = 1
        if !wasShown {
            springStart = DownloadNoticeMotion.allowed && DownloadNoticeMotion.isOnScreen(self) ? CACurrentMediaTime() : nil
        }
        if content.phase == .done, turnsDone || !wasShown {
            stampCount += 1
            stampStart = DownloadNoticeMotion.allowed && DownloadNoticeMotion.isOnScreen(self)
                ? CACurrentMediaTime() + (wasShown ? 0 : Self.springDuration * 0.6) : nil
        }
        refreshAccessibility()
        scheduleFold(after: content.phase == .running ? Self.runningHold : Self.doneHold)
        updateClock()
        updateActionButton()
        needsDisplay = true
    }

    /// New progress / names while out; ignored while hidden.
    func update(_ content: Content) {
        guard isShown, content != self.content else { return }
        if content.phase == .done, self.content?.phase != .done { return present(content) }
        // (Play-test review) A failure stays up for its hold: other downloads' progress doesn't wipe it at once.
        if content.phase == .running, self.content?.phase == .failed { return }
        self.content = content
        refreshAccessibility()
        updateActionButton()
        needsDisplay = true
    }

    /// Folds back into the button (at once without motion).
    func fold() {
        holdWork?.cancel()
        guard isShown else { return }
        isShown = false
        springStart = nil
        stampStart = nil
        refreshAccessibility()
        updateActionButton()
        if DownloadNoticeMotion.allowed, DownloadNoticeMotion.isOnScreen(self) {
            foldStart = CACurrentMediaTime()
            updateClock()
        } else {
            finishFold()
        }
    }

    /// The recent downloads menu takes its place: it is gone at once.
    func giveWay() {
        guard isShown else { return }
        holdWork?.cancel()
        isShown = false
        springStart = nil
        stampStart = nil
        refreshAccessibility()
        finishFold()
    }

    private func finishFold() {
        foldStart = nil
        isHidden = true
        updateActionButton()
        updateClock()
    }

    private func scheduleFold(after delay: TimeInterval) {
        holdWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isShown else { return }
                if self.isHovering { return }  // the pointer is reading it; leaving reschedules
                self.fold()
            }
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshAccessibility() {
        setAccessibilityValue(stateDescription)
        let label = content.map { "\($0.summary). Show Downloads" } ?? "Show Downloads"
        setAccessibilityLabel(label)
        toolTip = isShown ? "Show Downloads" : nil
    }

    /// Recordings: marks the spring and / or the done stamp as playing, so `timeOverride` frames show them.
    func pinMotionForFrames(spring: Bool, stamp: Bool, fold: Bool = false) {
        springStart = spring ? CACurrentMediaTime() : nil
        stampStart = stamp ? CACurrentMediaTime() : nil
        foldStart = fold ? CACurrentMediaTime() : nil
        needsDisplay = true
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isShown, !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        if !actionButton.isHidden, actionButton.frame.contains(local) { return actionButton }
        return cardRect.insetBy(dx: -2, dy: -2).contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeAlways)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        holdWork?.cancel()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        if isShown { scheduleFold(after: Self.hoverHold) }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if cardRect.contains(point) { onOpen?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onOpen?()
        return true
    }

    // MARK: Clock

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateClock()
    }

    var isClockRunning: Bool { link != nil }

    private func elapsed(_ start: CFTimeInterval?) -> Double? {
        guard let start else { return nil }
        if let timeOverride { return timeOverride }
        return CACurrentMediaTime() - start
    }

    private var isMoving: Bool {
        if foldStart != nil { return true }
        if let t = elapsed(springStart), t < Self.springDuration { return true }
        if let t = elapsed(stampStart), t < Self.stampDuration { return true }
        return isShown && content?.phase == .running
    }

    func updateClock() {
        let wants = timeOverride == nil && !isHidden && DownloadNoticeMotion.allowed && DownloadNoticeMotion.isOnScreen(self)
            && isMoving
        if wants, link == nil {
            clockStart = CACurrentMediaTime()
            let link = displayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !wants, let link {
            link.invalidate()
            self.link = nil
            if foldStart != nil { finishFold() }  // a fold cut short (window hidden) still ends hidden
            needsDisplay = true
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        if let t = elapsed(foldStart), t >= Self.foldDuration { return finishFold() }
        if let t = elapsed(springStart), t >= Self.springDuration { springStart = nil }
        if let t = elapsed(stampStart), t >= Self.stampDuration { stampStart = nil }
        updateActionButton()
        needsDisplay = true
        updateClock()
    }

    // MARK: Motion curves (pure, so tests can check them)

    nonisolated struct Pose: Equatable {
        var scale: CGFloat = 1
        var tilt: CGFloat = 0
        var alpha: CGFloat = 1
        var lift: CGFloat = 0
    }

    /// Springing out of the button: from small at the tail's tip, past full size, settling with a wobble.
    nonisolated static func springPose(at t: Double) -> Pose {
        let f = min(1, max(0, t / springDuration))
        var pose = Pose()
        pose.scale = CGFloat(f < 0.55 ? 0.35 + 0.73 * ScribbleEase.easeOut(f / 0.55)
                             : 1.08 - 0.08 * ScribbleEase.smooth((f - 0.55) / 0.45))
        pose.alpha = CGFloat(min(1, 0.45 + f / 0.25))
        pose.tilt = CGFloat(-0.09 * (1 - f) * cos(f * .pi * 2.5))
        return pose
    }

    /// Folding back into the button: shrinks to the tip, tips over a little and fades.
    nonisolated static func foldPose(at t: Double) -> Pose {
        let f = min(1, max(0, t / foldDuration))
        return Pose(scale: CGFloat(1 - 0.75 * f * f), tilt: CGFloat(0.1 * f), alpha: CGFloat(1 - f * f), lift: 0)
    }

    /// The done stamp: the card hops while the tick is drawn and the ink bursts.
    nonisolated static func stampHop(at t: Double) -> CGFloat {
        guard t > 0, t < 0.32 else { return 0 }
        return -CGFloat(5 * sin(.pi * t / 0.32))
    }

    nonisolated static func stampCheck(at t: Double?) -> Double {
        guard let t else { return 1 }
        return min(1, max(0, (t - 0.04) / 0.28))
    }

    nonisolated static func stampBurst(at t: Double?) -> Double {
        guard let t else { return 0 }
        return min(1, max(0, (t - 0.18) / 0.42))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let content, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        var pose = Pose()
        if let t = elapsed(foldStart) {
            pose = Self.foldPose(at: t)
        } else if let t = elapsed(springStart), t < Self.springDuration {
            pose = Self.springPose(at: t)
        }
        let stampT = elapsed(stampStart).flatMap { $0 < Self.stampDuration ? $0 : nil }
        if let stampT { pose.lift = Self.stampHop(at: stampT) }
        // A stamp waiting for the spring to finish has not started: the tick is not drawn yet.
        let stampPending = stampT == nil && stampStart != nil && (elapsed(stampStart) ?? 0) < 0
        guard pose.alpha > 0.01, pose.scale > 0.01 else { return }

        let moving = isClockRunning
        let boil = moving && content.phase == .running ? Int((CACurrentMediaTime() - clockStart) * Self.boilRate) % 3 : 0

        ctx.saveGState()
        ctx.setAlpha(pose.alpha)
        ctx.translateBy(x: tip.x, y: tip.y)
        ctx.rotate(by: pose.tilt)
        ctx.scaleBy(x: pose.scale, y: pose.scale)
        ctx.translateBy(x: -tip.x, y: -tip.y + pose.lift)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let off = AereTheme.compactShadowOffset
        let face = NSRect(x: cardRect.minX + 1, y: cardRect.minY + 1, width: cardRect.width - off - 2,
                          height: cardRect.height - off - 2)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed &+ boil, dark: dark, radius: AereTheme.compactCornerRadius,
                                     offset: off)
        Self.drawTail(ctx, tail, from: face, to: tip, seed: seed, dark: dark)

        // The slip, with the red tick once done.
        let slipSize = DownloadSlipPainter.size
        let slip = CGRect(x: face.minX + 12, y: face.midY - slipSize.height / 2, width: slipSize.width, height: slipSize.height)
        let check = content.phase == .done ? (stampPending ? 0 : Self.stampCheck(at: stampT)) : 0
        DownloadSlipPainter.draw(ctx, in: slip, badge: content.badge, seed: seed &+ 5, dark: dark, check: check)
        if content.phase == .done {
            DownloadSlipPainter.drawBurst(ctx, center: CGPoint(x: slip.midX, y: slip.midY), radius: 13,
                                          fraction: Self.stampBurst(at: stampT), count: 6, seed: seed &+ 9,
                                          color: AereTheme.Swatch.accent.cgColor(dark: dark))
        }

        // Title, percentage, name.
        let textX = slip.maxX + 12
        // (Decisions 2026-12-13) Room for the action button on the right.
        let right = face.maxX - 12 - (content.action == nil ? 0 : Self.actionSide + 4)
        var titleRight = right
        if let percent = content.percentText {
            let text = NSAttributedString(string: percent, attributes: [
                .font: AereTheme.nsBodyFont(size: 11, weight: .semibold),
                .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ])
            let width = ceil(text.size().width)
            text.draw(at: CGPoint(x: right - width, y: face.minY + 9))
            titleRight = right - width - 6
        }
        draw(content.title, in: NSRect(x: textX, y: face.minY + 8, width: max(0, titleRight - textX), height: 17),
             font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold), swatch: .ink, dark: dark, breaking: .byTruncatingTail)
        draw(content.detail, in: NSRect(x: textX, y: face.minY + 24, width: max(0, right - textX), height: 15),
             font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, dark: dark, breaking: .byTruncatingMiddle)

        // The ink line.
        let lineY = face.maxY - 9
        let track = ScribblePen.linePoints(from: CGPoint(x: textX, y: lineY), to: CGPoint(x: right, y: lineY),
                                           seed: seed &+ 11, wobble: 0.4, step: 4)
        ctx.addPath(ScribblePen.curve(through: track).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.strokePath()
        let span = right - textX
        var from: CGFloat = 0, to: CGFloat = 1
        if content.phase == .failed {
            to = 0  // (Play-test 2026-12-13) no ink line: nothing came
        } else if content.phase == .paused {
            to = CGFloat(content.progress ?? 0)  // (Decisions 2026-12-13) stopped where it was
        } else if content.phase == .running {
            if let progress = content.progress {
                to = CGFloat(progress)
            } else {
                let t = moving ? (CACurrentMediaTime() - clockStart) / Self.chaseCycle : 0
                from = CGFloat(t.truncatingRemainder(dividingBy: 1)) * 0.75
                to = from + 0.25
            }
        }
        if to - from > 0.005 {
            let ink = ScribblePen.linePoints(from: CGPoint(x: textX + span * from, y: lineY),
                                             to: CGPoint(x: textX + span * to, y: lineY), seed: seed &+ 13 &+ boil,
                                             wobble: 0.45, step: 3)
            ctx.addPath(ScribblePen.curve(through: ink).cgPath)
            ctx.setStrokeColor((content.phase == .paused ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.accent)
                .cgColor(dark: dark))
            ctx.setLineWidth(2.4)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func draw(_ string: String, in rect: NSRect, font: NSFont, swatch: AereTheme.Swatch, dark: Bool,
                      breaking: NSLineBreakMode) {
        guard rect.width > 4 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = breaking
        NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: swatch.resolved(dark: dark), .paragraphStyle: style,
        ]).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// The speech tail from the card's edge to `tip`: paper filled over the outline, two ink edges.
    static func drawTail(_ ctx: CGContext, _ tail: Tail, from face: NSRect, to tip: CGPoint, seed: Int, dark: Bool) {
        let half: CGFloat = 6.5
        let a: CGPoint, b: CGPoint
        switch tail {
        case .below:
            let x = min(max(tip.x, face.minX + 16), face.maxX - 16)
            a = CGPoint(x: x - half, y: face.maxY - 0.5)
            b = CGPoint(x: x + half, y: face.maxY - 0.5)
        case .leading:
            let y = min(max(tip.y, face.minY + 14), face.maxY - 14)
            a = CGPoint(x: face.minX + 0.5, y: y - half)
            b = CGPoint(x: face.minX + 0.5, y: y + half)
        case .trailing:
            let y = min(max(tip.y, face.minY + 14), face.maxY - 14)
            a = CGPoint(x: face.maxX - 0.5, y: y - half)
            b = CGPoint(x: face.maxX - 0.5, y: y + half)
        }
        ctx.move(to: a)
        ctx.addLine(to: tip)
        ctx.addLine(to: b)
        ctx.closePath()
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        var edges = Path()
        ScribblePen.addCurve(&edges, through: ScribblePen.linePoints(from: a, to: tip, seed: seed &+ 21, wobble: 0.3, step: 3))
        ScribblePen.addCurve(&edges, through: ScribblePen.linePoints(from: tip, to: b, seed: seed &+ 22, wobble: 0.3, step: 3))
        ctx.addPath(edges.cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.strokePath()
    }
}

// MARK: - The window

extension BrowserRootView {
    /// Lays the tag at the Library button (or, with the sidebar away, at the page card's corner on the sidebar's
    /// side). `sidebarFrame` / `card` are this layout pass's rects.
    func layoutDownloadTag(sidebarFrame: NSRect, card: NSRect, sidebarAway: Bool) {
        downloadPlaces = (sidebarFrame, card)
        let size = DownloadTagView.cardSize
        if let button = downloadsButtonRect(sidebarFrame: sidebarFrame), !sidebarAway {
            let width = min(size.width, max(150, sidebarFrame.width - 24))
            let x = min(max(button.midX - width * 0.62, sidebarFrame.minX + 12), sidebarFrame.maxX - 12 - width)
            let rect = NSRect(x: x, y: button.minY - 6 - DownloadTagView.tailLength - size.height, width: width,
                              height: size.height)
            downloadTag.place(card: rect, tip: CGPoint(x: button.midX, y: button.minY - 2), tail: .below)
        } else {
            let spot = cornerSpot(for: size, in: card)
            downloadTag.place(card: spot.rect, tip: spot.tip, tail: spot.tail)
        }
        // The recent downloads menu goes along (its overlay is laid out after this).
        if overlay?.card is RecentDownloadsCard { overlay?.needsLayout = true }
    }

    /// A card of `size` at the bottom corner of the page (`card`) on the sidebar's side. Its tail points at the same place
    /// whatever its size.
    private func cornerSpot(for size: NSSize, in card: NSRect) -> (rect: NSRect, tip: CGPoint, tail: DownloadTagView.Tail) {
        let reach = 14 + DownloadTagView.tailLength
        let tipY = card.maxY - 16 - (DownloadTagView.cardSize.height + AereTheme.compactShadowOffset) / 2
        let x = isSidebarOnRight ? card.maxX - reach - size.width : card.minX + reach
        return (NSRect(x: x, y: card.maxY - 16 - size.height, width: size.width, height: size.height),
                CGPoint(x: isSidebarOnRight ? card.maxX - 6 : card.minX + 6, y: tipY), isSidebarOnRight ? .trailing : .leading)
    }

    /// Stands the recent downloads menu where the note was: at the Library button, wider than the sidebar if need be, or at
    /// the page's corner.
    func placeDownloadsMenu(_ menu: RecentDownloadsCard) {
        guard let (sidebarFrame, card) = downloadPlaces else { return }
        if !menu.isAtCorner, let button = downloadsButtonRect(sidebarFrame: sidebarFrame) {
            let bottom = button.minY - 6 - DownloadTagView.tailLength
            let size = menu.size(within: bottom - 12)
            let least = isSidebarOnRight ? 12 : sidebarFrame.minX + 12
            let most = (isSidebarOnRight ? sidebarFrame.maxX : bounds.width) - 12 - size.width
            let x = max(least, min(button.midX - size.width * 0.62, most))
            menu.stand(at: NSRect(x: x, y: bottom - size.height, width: size.width, height: size.height),
                       tip: CGPoint(x: button.midX, y: button.minY - 2), tail: .below)
        } else {
            let spot = cornerSpot(for: menu.size(within: card.height - 32), in: card)
            menu.stand(at: spot.rect, tip: spot.tip, tail: spot.tail)
        }
    }

    /// The note that is out, for the menu to grow out of; it is gone then.
    func takeDownloadNote() -> RecentDownloadsCard.Note? {
        let tag = downloadTag
        guard tag.isShown, !tag.isHidden else { return nil }
        // What is written on it (its edge is the menu's own).
        let inside = tag.cardRect.insetBy(dx: 4, dy: 4)
        let words = InkPicture(of: tag, rect: inside)?.ghost(inside)
        let note = RecentDownloadsCard.Note(rect: convert(tag.cardRect, from: tag), words: words)
        tag.giveWay()
        return note
    }

    /// The Library button in this view's coordinates for a sidebar at `sidebarFrame`. The button keeps its distance
    /// from the sidebar's right and bottom edges, so it is read from the sidebar's last layout and moved with the frame
    /// (the sidebar itself may not have been laid out for this frame yet).
    func downloadsButtonRect(sidebarFrame: NSRect) -> NSRect? {
        let button = sidebar.libraryButton.frame
        guard sidebar.bounds.width > 0, button.width > 0, !sidebar.libraryButton.isHidden else { return nil }
        let fromRight = sidebar.bounds.width - button.minX
        let fromBottom = sidebar.bounds.height - button.minY
        return NSRect(x: sidebarFrame.maxX - fromRight, y: sidebarFrame.maxY - fromBottom, width: button.width,
                      height: button.height)
    }

    /// Where a flight ends: the button, or the tag's tip while the sidebar is away.
    var downloadFlightTarget: CGPoint {
        if downloadTag.tail == .below, let button = downloadsButtonRect(sidebarFrame: sidebar.frame) { return CGPoint(x: button.midX, y: button.midY) }
        return convert(downloadTag.tip, from: downloadTag)
    }

    /// A download started: the slip flies from the page into the button, which gulps it, then the tag springs out
    /// with `content`. A second start during a flight only updates what the tag will show.
    func announceDownload(badge: String, content: DownloadTagView.Content?) {
        layoutSubtreeIfNeeded()
        if let flight = downloadFlight {
            flight.pendingContent = content
            return
        }
        let card = container.convert(container.cardRect, to: self)
        let from = CGPoint(x: card.midX, y: card.minY + card.height * 0.42)
        let flight = DownloadFlightView(from: from, to: downloadFlightTarget, in: bounds, badge: badge)
        flight.pendingContent = content
        flight.onLanded = { [weak self, weak flight] in
            guard let self else { return }
            self.sidebar.libraryButton.gulp()
            // (Not under the recent downloads menu, which lists it.)
            if let content = flight?.pendingContent, !(self.overlay?.card is RecentDownloadsCard) { self.downloadTag.present(content) }
        }
        flight.onFinished = { [weak self, weak flight] in
            guard let self, self.downloadFlight === flight else { return }
            self.downloadFlight = nil
        }
        addSubview(flight, positioned: .above, relativeTo: downloadTag)
        downloadFlight = flight
        flightsStarted += 1
        flight.run()
    }

    /// Shows `content` on the tag now (springing out if `presents`), or when the flight in progress lands.
    func showDownloadTag(_ content: DownloadTagView.Content, presents: Bool) {
        if let flight = downloadFlight {
            flight.pendingContent = content
        } else if presents {
            downloadTag.present(content)
        } else {
            downloadTag.update(content)
        }
    }
}

extension BrowserWindowController {
    /// (2026-12-11) Announces this refresh's downloads: `started` (new to this window, listed by it) fly in and spring
    /// the tag out; `landed` (finished in the run that just ended) stamp it done; otherwise an out tag follows the
    /// running downloads' progress. Only the browser window in front announces, and not under a card.
    func noticeDownloads(listed: [DownloadItem], started: [DownloadItem], landed: [UUID], failed: [UUID] = []) {
        let running = listed.filter { $0.status == .inProgress }
        var landedItems = landed.compactMap { id in listed.first { $0.id == id } }
        // (Play-test 2026-12-13) A failure says so (a finished file in the same run still wins: it stamps done).
        let failedItems = failed.compactMap { id in listed.first { $0.id == id } }
        // (Decisions 2026-12-13) With nothing running, an out tag that showed a download now paused says "Paused".
        let paused = listed.filter { $0.status == .paused && $0.id == rootView.downloadTag.content?.itemID }
        let content = DownloadTagView.Content.done(landedItems)
            ?? DownloadTagView.Content.failed(failedItems) ?? DownloadTagView.Content.running(running)
            ?? DownloadTagView.Content.paused(paused)
        if landedItems.isEmpty, !failedItems.isEmpty { landedItems = failedItems }
        let tag = rootView.downloadTag
        let isFront = AereAppController.shared.currentBrowser === self && rootView.overlay == nil
        if let item = started.last, isFront {
            rootView.announceDownload(badge: DownloadSlipPainter.badge(for: item.displayName), content: content)
        } else if let content, !landedItems.isEmpty, isFront || tag.isShown {
            rootView.showDownloadTag(content, presents: true)
        } else if let content, tag.isShown || rootView.downloadFlight != nil {
            rootView.showDownloadTag(content, presents: false)
        }
    }
}
