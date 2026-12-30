//
//  UpdateCardView.swift
//  Aere Browser
//
//  (2026-12-10) The update card at the bottom of the sidebar (`aere.updateCard`, value = the phase id): Aere's
//  answer to Sparkle's standard windows, drawn in Scribble. It shows `AereUpdateCenter.phase`:
//
//    available   "A fresh Aere is here" + the version and the first line of its notes; Update / Later
//    downloading "Fetching fresh ink…" with an inked progress line and a percentage; ×
//    preparing   "Almost there…" (the line keeps filling)
//    ready       "Ready when you are"; Restart / Later (Later still installs when Aere quits)
//    installing  "Updating Aere…" with the working mark
//    checking    "Looking for updates…" with the working mark; ×
//    upToDate    "You're up to date" + this version, with a tick; ×; goes after 4 s
//    failed      "Couldn't update" + one line of why; ×
//
//  The celebration: when an offer arrives, and each time the pointer comes over an available / ready card, the
//  card plays a 1.5 s one-shot: Aere's window mark hops twice (squash on landing, a tilt in the air) while its
//  traffic-light loops ripple and its red cursor types across the page; ink bursts pop from the mark and then from
//  the Update button, small ink sparkles twinkle round the card, the card's outline boils for a beat, the red
//  underline under the title is scribbled again and the button gives an excited wiggle. 30 fps, only while it
//  plays; nothing moves at rest. Reduce Motion: no celebration. `timeOverride` pins a frame (tests, the GIF).
//

import AppKit
import QuartzCore
import SwiftUI

final class UpdateCardView: FlippedDrawnView {
    static let identifier = "aere.updateCard"
    /// The celebration's length.
    static let celebrationSeconds: Double = 1.5

    let titleLabel = ScribbleLabels.title("", size: 15)
    let noteLabel = ScribbleLabels.body("", size: 11.5)
    let percentLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary, weight: .semibold)
    private(set) var primaryButton: ScribbleNSButton!
    private(set) var laterButton: ScribbleNSButton!
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.updateCard.close", label: "Close")

    var onPrimary: (() -> Void)?
    var onLater: (() -> Void)?
    /// × while checking / downloading (stops) or on a result (closes).
    var onClose: (() -> Void)?

    private(set) var phase: AereUpdateCenter.Phase = .hidden
    private var offer: AereUpdateCenter.Offer?

    /// Pins the celebration clock (seconds into it; nil = real time). Tests and the GIF recorder.
    var timeOverride: Double? { didSet { needsDisplay = true; needsLayout = true } }
    /// Overrides Reduce Motion (tests).
    var reduceMotionOverride: Bool?
    /// How many celebrations started (tests).
    private(set) var celebrationCount = 0
    /// A display link is running (tests check nothing ticks at rest).
    var isTicking: Bool { displayLink != nil }

    private var celebrationStart: CFTimeInterval?
    private var workingStart = CACurrentMediaTime()
    private var displayLink: CADisplayLink?
    private var trackingArea: NSTrackingArea?
    private var lastCelebrationRequest = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, Self.identifier, label: "Update")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        primaryButton = ScribbleNSButton.make("Update", identifier: "aere.updateCard.primary", style: .primary,
                                              target: self, action: #selector(primaryAction))
        laterButton = ScribbleNSButton.make("Later", identifier: "aere.updateCard.later", style: .secondary,
                                            target: self, action: #selector(laterAction))
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        ScribbleLabels.identify(titleLabel, "aere.updateCard.title")
        ScribbleLabels.identify(noteLabel, "aere.updateCard.note")
        ScribbleLabels.identify(percentLabel, "aere.updateCard.progress")
        titleLabel.lineBreakMode = .byTruncatingTail
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.maximumNumberOfLines = 3
        noteLabel.cell?.truncatesLastVisibleLine = true
        for view: NSView in [titleLabel, noteLabel, percentLabel, primaryButton, laterButton, closeButton] { addSubview(view) }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: State

    /// Shows `phase` (hidden hides the card). `celebrationRequest` from the center: a new value plays the celebration.
    func apply(phase: AereUpdateCenter.Phase, offer: AereUpdateCenter.Offer?, currentName: String, celebrationRequest: Int) {
        let changed = phase != self.phase || offer != self.offer
        self.phase = phase
        self.offer = offer
        isHidden = phase == .hidden
        if !phase.celebrates { celebrationStart = nil }
        setAccessibilityValue(phase.id)
        let name = offer?.name ?? "The new version"
        var title = "", note = "", primary: String?, later = false, close = false
        switch phase {
        case .hidden: break
        case .available:
            title = "A fresh Aere is here"
            note = offer.map { $0.note.isEmpty ? "\($0.name) is ready to download." : "\($0.name) · \($0.note)" } ?? ""
            primary = "Update"
            later = true
        case .downloading, .preparing:
            title = phase.id == "downloading" ? "Fetching fresh ink…" : "Almost there…"
            close = phase.id == "downloading"
        case .ready:
            title = "Ready when you are"
            note = "Restart to finish \(name). Your tabs come back."
            primary = "Restart"
            later = true
        case .installing:
            title = "Updating Aere…"
            note = "Aere reopens in a moment."
        case .checking:
            title = "Looking for updates…"
            close = true
        case .upToDate:
            title = "You're up to date"
            note = currentName
            close = true
        case let .failed(message):
            title = "Couldn't update"
            note = message
            close = true
        }
        titleLabel.stringValue = title
        noteLabel.stringValue = note
        titleLabel.toolTip = title.isEmpty ? nil : title
        noteLabel.toolTip = note.isEmpty ? nil : note
        noteLabel.isHidden = note.isEmpty
        primaryButton.isHidden = primary == nil
        if let primary {
            primaryButton.title = primary
            primaryButton.setAccessibilityLabel(primary)
        }
        laterButton.isHidden = !later
        closeButton.isHidden = !close
        closeButton.setAccessibilityLabel(phase == .checking || phase.id == "downloading" ? "Cancel" : "Close")
        let fraction = progress
        percentLabel.isHidden = fraction == nil && phase.id != "downloading"
        percentLabel.stringValue = fraction.map { "\(Int(($0 * 100).rounded())) %" } ?? "Starting…"
        percentLabel.setAccessibilityValue(fraction.map { String(Int(($0 * 100).rounded())) } ?? "")
        if celebrationRequest != lastCelebrationRequest {
            lastCelebrationRequest = celebrationRequest
            if phase.celebrates { celebrate() }
        }
        if changed {
            workingStart = CACurrentMediaTime()
            needsLayout = true
            superview?.needsLayout = true
        }
        updateTicking()
        needsDisplay = true
    }

    /// (2026-12-17) Shows what `other` shows, without starting its celebration: the Space slide's preview of the
    /// sidebar wears the window's update card, so it doesn't pop in when the slide lands.
    func mirror(_ other: UpdateCardView) {
        guard other.phase != phase || other.offer != offer else { return }
        lastCelebrationRequest = other.lastCelebrationRequest
        apply(phase: other.phase, offer: other.offer, currentName: AereUpdateCenter.shared.currentName,
              celebrationRequest: other.lastCelebrationRequest)
    }

    private var progress: Double? {
        switch phase {
        case let .downloading(value): value
        case let .preparing(value): value.map { 0.85 + 0.15 * $0 } ?? 0.92
        default: nil
        }
    }

    private var showsProgress: Bool { phase.id == "downloading" || phase.id == "preparing" }
    private var showsWorkingMark: Bool { phase == .checking || phase == .installing }

    // MARK: Size

    /// The card's height at `width` for the current phase (0 when hidden).
    func height(forWidth width: CGFloat) -> CGFloat {
        guard phase != .hidden else { return 0 }
        let off = AereTheme.compactShadowOffset
        let textWidth = width - off - Self.textX - (closeButton.isHidden ? 12 : 34)
        var height: CGFloat = 12 + 20
        if !noteLabel.isHidden {
            noteLabel.preferredMaxLayoutWidth = textWidth
            height += 2 + min(noteLabel.fittingSize.height, noteLimit)
        }
        if showsProgress { height += 22 }
        if !primaryButton.isHidden { height += 10 + 28 }
        height = max(height, 12 + 34)
        return ceil(height + 12 + off)
    }

    private static let textX: CGFloat = 60
    /// Two lines; three for what went wrong, which is no use without its end.
    private var noteLimit: CGFloat { if case .failed = phase { 48 } else { 32 } }

    /// The title as large as fits on its line beside the ×.
    private func fitTitle(_ width: CGFloat) {
        var size: CGFloat = 15
        func font() -> NSFont { AereTheme.nsTitleFont(size: size) }
        // (The label's own margins are 2 pt a side.)
        while size > 11, (titleLabel.stringValue as NSString).size(withAttributes: [.font: font()]).width + 4 > width { size -= 0.5 }
        if titleLabel.font != font() { titleLabel.font = font() }
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let face = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        let textWidth = face.width - Self.textX - (closeButton.isHidden ? 12 : 34)
        var y: CGFloat = 11
        fitTitle(textWidth)
        let titleHeight = titleLabel.fittingSize.height
        titleLabel.frame = NSRect(x: Self.textX, y: y, width: textWidth, height: titleHeight)
        y += 21
        if !noteLabel.isHidden {
            noteLabel.preferredMaxLayoutWidth = textWidth
            let height = min(noteLabel.fittingSize.height, noteLimit)
            noteLabel.frame = NSRect(x: Self.textX, y: y + 1, width: textWidth, height: height)
            y += 2 + height
        }
        if showsProgress {
            let width = percentLabel.fittingSize.width
            percentLabel.frame = NSRect(x: face.maxX - 12 - width, y: y + 4, width: width, height: 15)
            y += 22
        }
        closeButton.frame = NSRect(x: face.maxX - 30, y: 7, width: 24, height: 24)
        if !primaryButton.isHidden {
            let buttonY = max(y + 10, 12 + 34 + 4)
            // The main one at the bottom right, "Later" beside it.
            let primaryWidth = primaryButton.intrinsicContentSize.width, laterWidth = laterButton.intrinsicContentSize.width
            let primaryX = face.maxX - 10 - primaryWidth
            primaryButton.frame = NSRect(x: primaryX + Self.buttonJiggle(at: celebrationTime), y: buttonY, width: primaryWidth, height: 28)
            laterButton.frame = NSRect(x: primaryX - 6 - laterWidth, y: buttonY, width: laterWidth, height: 28)
        }
    }

    // MARK: Celebration

    /// Plays the celebration (no-op under Reduce Motion, when hidden, or while one is playing).
    func celebrate() {
        guard !isHidden, phase.celebrates, !reduceMotion, timeOverride == nil else { return }
        if let start = celebrationStart, CACurrentMediaTime() - start < Self.celebrationSeconds { return }
        celebrationStart = CACurrentMediaTime()
        celebrationCount += 1
        updateTicking()
    }

    private var reduceMotion: Bool { reduceMotionOverride ?? AereTheme.reduceMotion }

    /// Seconds into the celebration, or nil at rest.
    var celebrationTime: Double? {
        if let timeOverride { return timeOverride }
        guard let start = celebrationStart, !reduceMotion else { return nil }
        let t = CACurrentMediaTime() - start
        return t < Self.celebrationSeconds ? t : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        celebrate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTicking()
    }

    private func updateTicking() {
        let wants = window != nil && !isHidden && (celebrationTime != nil && timeOverride == nil
            || showsWorkingMark && !reduceMotion)
        if wants, displayLink == nil {
            let link = displayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else if !wants, let link = displayLink {
            link.invalidate()
            displayLink = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        if celebrationStart != nil, celebrationTime == nil {
            celebrationStart = nil
            needsLayout = true
        }
        if celebrationTime != nil { needsLayout = true }
        needsDisplay = true
        updateTicking()
    }

    // MARK: Motion curves (pure, so tests can check them)

    struct Pose: Equatable {
        /// The mark's lift (points, negative = up), tilt (radians) and squash (0 = none).
        var lift: CGFloat = 0
        var tilt: CGFloat = 0
        var squash: CGFloat = 0
        var loopScale: [CGFloat] = [1, 1, 1]
        var cursorTravel: CGFloat = 0
        /// 0…1 progress of the burst from the mark and from the button.
        var markBurst: Double = 0
        var buttonBurst: Double = 0
        /// 0…1 drawn share of the title's red underline.
        var underline: Double = 1
        /// Outline boil step (nil = the card's own outline).
        var boil: Int?
    }

    nonisolated static func pose(at time: Double?) -> Pose {
        var pose = Pose()
        guard let t = time else { return pose }
        func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
        let hop1 = clamp(t / 0.42), hop2 = clamp((t - 0.42) / 0.28)
        pose.lift = -CGFloat(7 * sin(.pi * hop1) + 3 * sin(.pi * hop2))
        pose.tilt = -CGFloat(0.12 * sin(.pi * hop1) - 0.05 * sin(.pi * hop2))
        func bump(_ center: Double, _ width: Double) -> Double { max(0, 1 - abs(t - center) / width) }
        pose.squash = CGFloat(0.14 * bump(0.43, 0.07) + 0.07 * bump(0.71, 0.06))
        if t > 0.08, t < 1.25 {
            let fade = 1 - clamp((t - 0.95) / 0.3)
            pose.loopScale = AereBrowserMarkView.ripple((t - 0.08) * 2 * .pi / 0.42, amount: 0.5 * fade)
        }
        pose.cursorTravel = CGFloat(0.62 * sin(.pi * clamp((t - 0.2) / 1.0)))
        pose.markBurst = clamp((t - 0.1) / 0.55)
        pose.buttonBurst = clamp((t - 0.62) / 0.55)
        pose.underline = t < 0.18 ? 1 - t / 0.18 : clamp((t - 0.24) / 0.5)
        if t < 0.6 { pose.boil = Int(t * 12) % 3 }
        return pose
    }

    nonisolated static func buttonJiggle(at time: Double?) -> CGFloat {
        guard let t = time, t > 0.6, t < 1.15 else { return 0 }
        let decay = 1 - (t - 0.6) / 0.55
        return CGFloat(2.5 * sin((t - 0.6) * 38) * decay).rounded()
    }

    /// Sparkle i's centre (in the face), size 0…1 and spin at `time`.
    nonisolated static func sparkle(_ index: Int, at time: Double?, in face: CGRect) -> (center: CGPoint, size: Double, spin: Double)? {
        guard let t = time else { return nil }
        let start = 0.12 + Double(index) * 0.11
        let p = (t - start) / 0.55
        guard p > 0, p < 1 else { return nil }
        // Spots round the card's edge, seeded so they're the same every time.
        let u = 0.5 + 0.5 * ScribbleNoise.value(Double(index) * 13.7, seed: 4_211)
        let side = index % 4
        let point: CGPoint
        switch side {
        case 0: point = CGPoint(x: face.minX + 30 + (face.width - 60) * u, y: face.minY + 3)
        case 1: point = CGPoint(x: face.maxX - 4, y: face.minY + 14 + (face.height - 28) * u)
        case 2: point = CGPoint(x: face.minX + 50 + (face.width - 70) * u, y: face.maxY - 3)
        default: point = CGPoint(x: face.minX + 4, y: face.minY + 46 + (face.height - 56) * u)
        }
        return (point, sin(.pi * p), p * .pi / 2)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, phase != .hidden else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let face = NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
        let time = celebrationTime
        let pose = Self.pose(at: time)
        let seed = AereTheme.seed(for: "updateCard") &+ (pose.boil ?? 0) &* 17
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: seed, dark: dark, offset: off, anchored: true)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)

        // The mark (or a tick / a stroke for results).
        let markRect = CGRect(x: 13, y: 14, width: 38, height: 30)
        switch phase {
        case .upToDate, .failed:
            ScribbleCardPainter.drawStatusMark(ctx, success: phase == .upToDate, in: markRect.insetBy(dx: 0, dy: 2),
                                               tickX: (markRect.minX + 8, markRect.minX + 16, markRect.minX + 30),
                                               problemX: markRect.midX, seed: AereTheme.seed(for: "updateCard.mark"),
                                               color: phase == .upToDate ? ink : AereTheme.Swatch.accent.cgColor(dark: dark))
        default:
            var frame = AereBrowserMarkView.Frame()
            if showsWorkingMark, !reduceMotion {
                let t = CACurrentMediaTime() - workingStart
                frame.loopScale = AereBrowserMarkView.ripple(t * 2 * .pi / 1.1, amount: 0.45)
                frame.cursorTravel = CGFloat(0.5 - 0.5 * cos(t * 2 * .pi / 2.2))
            } else {
                frame.loopScale = pose.loopScale
                frame.cursorTravel = pose.cursorTravel
            }
            ctx.saveGState()
            // Hop, tilt and squash about the mark's bottom centre.
            let base = CGPoint(x: markRect.midX, y: markRect.maxY)
            ctx.translateBy(x: base.x, y: base.y + pose.lift)
            ctx.rotate(by: pose.tilt)
            ctx.scaleBy(x: 1 + pose.squash, y: 1 - pose.squash)
            ctx.translateBy(x: -base.x, y: -base.y)
            AereBrowserMarkView.draw(frame: frame, in: ctx, rect: markRect, dark: dark, showsShadow: true)
            ctx.restoreGState()
        }

        // The red underline under the title (the card's one accent).
        if phase.celebrates || phase == .upToDate, pose.underline > 0.01 {
            let text = titleLabel.frame
            let width = min(text.width, titleLabel.fittingSize.width + 6)
            let path = ScribblePen.underline(in: CGRect(x: text.minX - 2, y: text.maxY - 1, width: width, height: 6),
                                             seed: AereTheme.seed(for: "updateCard.underline"))
                .trimmedPath(from: 0, to: pose.underline)
            ctx.addPath(path.cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.marker)
            ctx.setLineCap(.round)
            ctx.strokePath()
        }

        // The progress line: a pale track and the inked share.
        if showsProgress {
            let y = noteLabel.isHidden ? titleLabel.frame.maxY + 12 : noteLabel.frame.maxY + 12
            let track = CGRect(x: Self.textX, y: y, width: percentLabel.frame.minX - Self.textX - 8, height: 4)
            let seedLine = AereTheme.seed(for: "updateCard.progress")
            let trackPoints = ScribblePen.linePoints(from: CGPoint(x: track.minX, y: track.midY),
                                                     to: CGPoint(x: track.maxX, y: track.midY), seed: seedLine, wobble: 0.5, step: 4)
            stroke(ctx, trackPoints, width: 3, color: AereTheme.Swatch.ink.cgColor(dark: dark).copy(alpha: 0.18) ?? ink)
            if let fraction = progress, fraction > 0 {
                let count = max(2, Int(Double(trackPoints.count) * fraction))
                stroke(ctx, Array(trackPoints.prefix(count)), width: 3, color: ink)
            }
        }

        // Bursts from the mark and the button, and sparkles round the card.
        if time != nil {
            burst(ctx, at: CGPoint(x: markRect.maxX + 3, y: markRect.minY + 2), reach: 16, progress: pose.markBurst,
                  angles: [-75, -40, -5], color: ink)
            if !primaryButton.isHidden {
                let button = primaryButton.frame
                burst(ctx, at: CGPoint(x: button.maxX + 2, y: button.minY + 4), reach: 12, progress: pose.buttonBurst,
                      angles: [-70, -35, 0], color: ink)
            }
            for index in 0..<7 {
                guard let spark = Self.sparkle(index, at: time, in: face) else { continue }
                star(ctx, at: spark.center, radius: CGFloat(4.5 * spark.size), spin: spark.spin, color: ink)
            }
        }
    }

    private func stroke(_ ctx: CGContext, _ points: [CGPoint], width: CGFloat, color: CGColor) {
        guard points.count > 1 else { return }
        ctx.addLines(between: points)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    /// Three ink ticks flying out of `origin` (Aere's pop), 0…1.
    private func burst(_ ctx: CGContext, at origin: CGPoint, reach: CGFloat, progress: Double, angles: [Double], color: CGColor) {
        guard progress > 0.001, progress < 0.999 else { return }
        let travel = CGFloat(1 - pow(1 - progress, 3))
        let shrink = CGFloat(1 - min(1, max(0, (progress - 0.45) / 0.55)))
        for degrees in angles {
            let a = degrees * .pi / 180
            let start = reach * (0.2 + 0.55 * travel)
            let end = start + reach * 0.45 * shrink
            guard end > start + 0.5 else { continue }
            ctx.move(to: CGPoint(x: origin.x + cos(a) * start, y: origin.y + sin(a) * start))
            ctx.addLine(to: CGPoint(x: origin.x + cos(a) * end, y: origin.y + sin(a) * end))
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.8)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }

    /// A four-point ink sparkle: two crossing strokes.
    private func star(_ ctx: CGContext, at center: CGPoint, radius: CGFloat, spin: Double, color: CGColor) {
        guard radius > 0.4 else { return }
        for k in 0..<2 {
            let a = spin + Double(k) * .pi / 2
            let dx = cos(a) * radius, dy = sin(a) * radius
            ctx.move(to: CGPoint(x: center.x - dx, y: center.y - dy))
            ctx.addLine(to: CGPoint(x: center.x + dx, y: center.y + dy))
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }

    // MARK: Actions

    @objc private func primaryAction() { onPrimary?() }
    @objc private func laterAction() { onLater?() }
    @objc private func closeAction() { onClose?() }
}
