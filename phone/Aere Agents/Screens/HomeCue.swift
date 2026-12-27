//
//  HomeCue.swift
//  Aere Agents
//
//  (2026-12-27, docs/features/iphone-look.md) Cue behind the Mac of the first page. He is the Cue of Aere on the Mac (`CuePlay`, `CueBody`, `CueLayers`):
//  he shows how things stand, and a finger can tap him, hold him down, stroke him, pull him out and throw him. One view stands behind the
//  Mac; what is before it (his fingertips, he himself in the hand) is in another one over it. Nothing runs while he stands still.
//  In a chat he looks over the message box in the same way, only while the agent works.
//

import QuartzCore
import SwiftUI
import UIKit

final class HomeCue: NSObject, UIGestureRecognizerDelegate {
    /// How things stand.
    struct News: Equatable {
        var needs = 0
        /// The chats at work, and those that ended well, of the Macs that say so now.
        var working: Set<UUID> = [], done: Set<UUID> = []
        var isAway = false
    }

    /// Of the icon's size, and where he stands in his view: the edge he looks over, from one end to the other.
    struct Place {
        let scale: CGFloat, edge: CGFloat, x: CGFloat, sides: ClosedRange<CGFloat>
        /// He is there only while something works.
        var onlyWorks = false
        static let home = Place(scale: 0.57, edge: 41, x: 84, sides: 40...126)
        static let box = Place(scale: 0.6, edge: 52, x: 58, sides: 12...140, onlyWorks: true)
    }

    private let place: Place
    private var scale: CGFloat { place.scale }
    /// Behind the edge, out of sight.
    private static let under: CGFloat = -20
    private static let sleepsAfter: TimeInterval = 14

    let back = Stage(), front = Stage()
    /// Over everything while he is out: the small drawing gets no touches from beyond its edges.
    private let air = Stage()
    let play = CuePlay()
    private let layers = CueLayers(), before = CueFrontLayers(), opening = CALayer(), sized = CALayer(), out = CALayer()
    /// How much of him shows over the Mac.
    private var up = CueBody.Spring(HomeCue.under, .hop)
    private var news: News?
    private var isAsleep = false
    private var lastStir = Date.distantPast
    private var clock: CADisplayLink?
    private var lastTick: CFTimeInterval?
    private var inks: CueLayers.Inks?
    private var saidHello = false

    /// There is one first page.
    static let shared = HomeCue(.home)

    /// Not a view of its own to anyone: he takes only the touches on him.
    final class Stage: UIView {
        var takes: ((CGPoint) -> Bool)?
        var onChange: (() -> Void)?
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { takes?(point) ?? false }
        override func didMoveToWindow() { super.didMoveToWindow(); onChange?() }
    }

    init(_ place: Place) {
        self.place = place
        super.init()
        sized.addSublayer(layers.root)
        // (Ducked, he is taller than the Mac: nothing of him comes out under it.)
        opening.masksToBounds = true
        opening.frame = CGRect(x: -1000, y: -1000, width: 2132, height: 1000 + place.edge + (place.onlyWorks ? 14 : 49))
        opening.bounds.origin = opening.frame.origin
        opening.addSublayer(sized)
        back.layer.addSublayer(opening)
        front.layer.addSublayer(out)
        front.layer.addSublayer(before.root)
        front.isUserInteractionEnabled = false
        back.takes = { [weak self] in self?.play.isOn($0) ?? false }
        back.onChange = { [weak self] in self?.appeared() }
        air.takes = { [weak self] point in
            guard let self else { return false }
            return play.isOut && play.isOn(air.convert(point, to: back))
        }
        for view in [back, air] {
            let finger = UILongPressGestureRecognizer(target: self, action: #selector(touched))
            finger.minimumPressDuration = 0
            finger.allowableMovement = .greatestFiniteMagnitude
            finger.delegate = self
            view.addGestureRecognizer(finger)
        }
        back.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { [weak self] (_: Stage, _: UITraitCollection) in self?.color() }
        play.motion = { [weak self] in
            guard let self, back.window != nil, UIApplication.shared.applicationState != .background else { return .none }
            return UIAccessibility.isReduceMotionEnabled ? .fades : .full
        }
        play.seat = { [weak self] in
            guard let self else { return nil }
            return .init(foot: CGPoint(x: place.x, y: place.edge - up.value + CueArt.size.height * scale), edge: place.edge, sides: place.sides, scale: scale, up: up.target)
        }
        play.field = { [weak self] in self?.field ?? .zero }
        play.onWake = { [weak self] in self?.wake() }
        play.onFade = { [weak self] in self?.fade() }
        play.onOut = { [weak self] isOut in
            guard let self else { return }
            layers.stop()
            // (In one change: else he is big and at the side for a frame.)
            quietly {
                (isOut ? self.out : self.sized).addSublayer(self.layers.root)
                self.draw()
            }
            if isOut, let window = back.window {
                air.frame = window.bounds
                window.addSubview(air)
            } else {
                air.removeFromSuperview()
            }
        }
        play.onTouch = { [weak self] in self?.stir() }
        play.onBump = { [weak self] in self?.bump($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    /// The Mac under him gets a push.
    var onBump: (CGFloat) -> Void = { _ in }
    private func bump(_ points: CGFloat) { if play.motion() == .full { onBump(points) } }

    /// The screen without its bars: he can fly there. (The page's own insets also hold what puts it in the middle.)
    private var field: CGRect { back.window.map { back.convert($0.bounds.inset(by: $0.safeAreaInsets), from: $0) } ?? back.bounds }

    // MARK: Drawing

    private func color() {
        let traits = back.traitCollection
        func color(_ color: Color) -> CGColor { UIColor(color).resolvedColor(with: traits).cgColor }
        let ink = color(.ink), cell: CGFloat = 2.5
        let new = CueLayers.Inks(ink: ink, paper: color(.card), red: color(.signal), pixels: max(2, traits.displayScale)) { context, shape in
            context.addPath(shape)
            context.clip()
            context.setFillColor(ink)
            let area = shape.boundingBoxOfPath
            for row in 0...Int(area.maxY / cell) {
                for column in 0...Int(area.maxX / cell) where (row + column).isMultiple(of: 2) {
                    context.fill(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                }
            }
        }
        inks = new
        layers.inks = new
        draw()
    }

    private func draw() {
        guard let inks else { return }
        layers.draw(play.body, scale: scale, now: play.now)
        before.draw(play, scale: scale, inks)
        quietly {
            let foot = play.foot, holder = play.isOut ? out : sized
            holder.position = CGPoint(x: foot.x, y: foot.y - CueArt.size.height * scale)
            holder.transform = CATransform3DMakeAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        }
    }

    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func fade() {
        for view in [back, front] {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            view.layer.add(fade, forKey: "fade")
        }
    }

    // MARK: His clock

    private func wake() {
        refreshLoop()
        if play.motion() != .full {
            up.set(up.target)
            draw()
        }
        guard play.motion() != .none, !isStill, clock == nil else { return }
        let link = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick))
        link.add(to: .main, forMode: .common)
        (clock, lastTick) = (link, nil)
    }

    private final class Ticker: NSObject {
        weak var cue: HomeCue?
        init(_ cue: HomeCue) { self.cue = cue }
        @objc func tick(_ link: CADisplayLink) {
            guard let cue else { return link.invalidate() }
            cue.tick(link)
        }
    }

    private var isStill: Bool { play.isStill && up.isStill }

    private func tick(_ link: CADisplayLink) {
        guard play.motion() != .none else { return stop() }
        let time = lastTick.map { min(0.05, max(0.001, link.targetTimestamp - $0)) } ?? 1 / 60
        lastTick = link.targetTimestamp
        up.step(time)
        play.step(time)
        draw()
        let rate: Float = play.isSlow ? 30 : 60
        if link.preferredFrameRateRange.preferred != rate { link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: play.isSlow ? 30 : 120, preferred: rate) }
        if isStill { stopClock() }
        refreshLoop()
    }

    private func stopClock() {
        clock?.invalidate()
        (clock, lastTick) = (nil, nil)
    }

    /// Nobody sees him.
    private func stop() {
        stopClock()
        up.set(up.target)
        play.recall()
        layers.stop()
        draw()
    }

    private func refreshLoop() {
        guard play.mood == .works, play.motion() == .full, play.act == nil, play.state == .sits else { return layers.stop() }
        layers.start(.read)
    }

    // MARK: How things stand

    private func appeared() {
        guard back.window != nil else { return stop() }
        color()
        stir()
        guard news != nil else { return }
        pose()
        if !place.onlyWorks, !saidHello, play.mood == .rests, play.motion() == .full {
            up.set(up.target)
            hello()
        }
    }

    /// Once, to its end: news may come in the middle of it, and then he waves when there is nothing else.
    private func hello() { play.perform(.hello) { [weak self] in self?.saidHello = true } }

    @objc private func cameBack() {
        guard back.window != nil else { return }
        stir()
        pose()
    }

    func show(_ new: News) {
        guard new != news else { return }
        let old = news
        news = new
        stir()
        pose()
        if back.window == nil { return stop() }
        guard let old, !place.onlyWorks else { return }
        if new.needs > old.needs {
            play.perform(.knocks)
        } else if new.needs > 0 {
            return
        } else if old.isAway, !new.isAway {
            play.perform(.isBack)
        } else if !old.working.isDisjoint(with: new.done), new.working.isEmpty {
            play.perform(.finishes(isBig: false))
        } else if old.needs > 0 {
            play.perform(.agrees)
        }
    }

    private func pose() {
        guard let news else { return }
        let mood: CuePlay.Mood = news.needs > 0 ? .asks : news.isAway ? .isAway : !news.working.isEmpty ? .works : isAsleep ? .sleeps : .rests
        if play.motion() == .fades { fade() }
        play.mood = mood
        play.face = switch mood {
        case .asks: .init(tilt: 3, mark: .bang)
        case .isAway: .init(eyes: .shut, tilt: -9, isPale: true)
        case .works: .init(tilt: -1)
        case .sleeps: .init(eyes: .shut, tilt: -11, bend: 0.14)
        case .rests, .isStuck: .init()
        }
        // (At what needs the person he looks down, to the words under the drawing.)
        play.look = switch mood {
        case .asks: CGPoint(x: -0.2, y: 0.85)
        case .works: CueLayers.Loop.read.restingLook ?? .zero
        default: CGPoint(x: 0, y: 0.2)
        }
        up.target = switch mood {
        case .works: place.onlyWorks ? 46 : 39
        case _ where place.onlyWorks: Self.under
        case .asks: 49
        case .isAway, .sleeps: 31
        case .rests, .isStuck: 34
        }
        wake()
    }

    private func stir() {
        lastStir = Date()
        guard isAsleep else { return }
        isAsleep = false
        pose()
    }

    /// While he is on the page: he blinks now and then, fidgets once, and falls asleep.
    func live() async {
        var fidgeted = Date.distantPast
        while (try? await Task.sleep(for: .seconds(.random(in: 2.4...5)))) != nil {
            guard play.motion() == .full, isStill else { continue }
            let quiet = Date().timeIntervalSince(lastStir)
            if place.onlyWorks {
                if play.mood == .works, !play.body.eyes.isLine { layers.blink() }
            } else if play.mood == .rests, !saidHello {
                hello()
            } else if play.mood == .rests, quiet > Self.sleepsAfter {
                isAsleep = true
                pose()
                play.perform(.dozes)
            } else if play.mood == .rests, quiet > 4, fidgeted < lastStir {
                fidgeted = Date()
                play.perform(.fidgets(.random(in: 0...2)))
            } else if !play.body.eyes.isLine {
                layers.blink()
            }
        }
    }

    // MARK: A finger on him

    /// On him the page doesn't scroll.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { play.isOn(touch.location(in: back)) }

    @objc private func touched(_ finger: UILongPressGestureRecognizer) {
        let point = finger.location(in: back)
        switch finger.state {
        case .began: play.down(at: point)
        case .changed: play.moved(to: point)
        case .ended, .cancelled, .failed: play.up()
        default: break
        }
    }
}

/// One of his two views, as big as the drawing.
struct HomeCueView: UIViewRepresentable {
    let view: HomeCue.Stage
    /// Gone at once, whatever moves around him.
    var isAway = false
    func makeUIView(context: Context) -> Holder { Holder(view) }
    func updateUIView(_ holder: Holder, context: Context) { holder.isHidden = isAway }

    /// (While one page fades into the next there are two: he is in the one that came last, and goes back if that one leaves.)
    final class Holder: UIView {
        private let view: HomeCue.Stage
        private static var all: [ObjectIdentifier: [Weak]] = [:]
        private struct Weak { weak var holder: Holder? }

        init(_ view: HomeCue.Stage) {
            self.view = view
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var others = (Self.all[ObjectIdentifier(view)] ?? []).filter { $0.holder.map { $0 !== self && $0.window != nil } ?? false }
            if window != nil { others.append(Weak(holder: self)) }
            Self.all[ObjectIdentifier(view)] = others
            if let last = others.last?.holder { last.take() } else if view.superview === self { view.removeFromSuperview() }
        }

        private func take() {
            guard view.superview !== self else { return }
            addSubview(view)
            view.frame = bounds
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if view.superview === self { view.frame = bounds }
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { view.superview === self && view.point(inside: convert(point, to: view), with: event) }
    }
}
