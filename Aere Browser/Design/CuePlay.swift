//
//  CuePlay.swift
//  Aere Browser, Aere Agents (iPhone)
//
//  (2026-12-27, docs/features/cue-mascot.md) What Cue does: small acts for what a person does with him (tap, hold, stroke, pull out,
//  throw) and for what Aere's agents do (at work, done, stopped). The owner picked them from a playable mockup ("Playful"). Shared by
//  the Mac and the iPhone; the view that has him says where he stands, passes on the pointer and steps the clock while `isStill` is
//  false. Standing still, he costs nothing.
//
//  An act is a list of moments. `face` is what he goes back to after it.
//

import CoreGraphics
import Foundation

final class CuePlay {
    enum Motion {
        /// Nobody sees him: everything is there at once, and he does nothing.
        case none
        /// Reduce Motion: one pose fades into the next.
        case fades
        case full
    }

    /// Where he stands, in the view's coordinates (y down).
    struct Seat: Equatable {
        /// The middle of his card's lower edge while he sits still.
        var foot: CGPoint
        /// The edge he looks over, from one end to the other.
        var edge: CGFloat
        var sides: ClosedRange<CGFloat>
        /// Of the icon's size.
        var scale: CGFloat
        /// How much of him shows over the edge.
        var up: CGFloat
    }

    enum State {
        case sits
        /// A finger is on him. In the hand, out from behind the edge.
        case pressed, held
        /// Thrown. On his way down as a sheet of paper falls, from side to side.
        case flies, sails
    }

    /// What goes on with him, as far as a finger on him means something else then.
    enum Mood { case rests, sleeps, works, asks, isStuck, isAway }

    enum Act: Equatable {
        // What a person does.
        case tapped(Int), startled, glances, points, cheersUp, mumbles, springs(CGFloat), comesUp(wasUnder: Bool), lands(isDizzy: Bool), reels, isStroked
        // What he does by himself.
        case hello, fidgets(Int), knocks, dozes, turnsPage
        // What Aere does.
        case sees, agrees, refuses, finishes(isBig: Bool), fails, stops, isBack, isFilled, swallows, wonders

        /// He stops it when something else is to be shown.
        var yields: Bool {
            switch self {
            case .fidgets, .dozes, .hello, .knocks, .glances, .points, .cheersUp, .mumbles, .turnsPage: true
            default: false
            }
        }
    }

    let body = CueBody()
    /// What he shows between his acts.
    var face = CueFace() { didSet { if face != oldValue { faceChanged() } } }
    var mood = Mood.rests
    /// Where he looks between his acts: -1 to 1 each way.
    var look = CGPoint.zero { didSet { if look != oldValue { applyLook() } } }
    /// He leans over to something (degrees).
    var lean: CGFloat = 0 { didSet { if lean != oldValue, run == nil, state == .sits { change { body.go(.tilt, to: face.tilt + lean) } } } }

    // What the view says.
    var motion: () -> Motion = { .full }
    var seat: () -> Seat? = { nil }
    /// Where he can fly.
    var field: () -> CGRect = { .zero }

    // What the view is told.
    /// The clock has to run.
    var onWake: () -> Void = {}
    /// What he shows fades into something else now.
    var onFade: () -> Void = {}
    /// He comes out from behind the edge, or is behind it again.
    var onOut: (_ isOut: Bool) -> Void = { _ in }
    /// Someone is busy with him.
    var onTouch: () -> Void = {}
    /// He pushes the edge down (points).
    var onBump: (CGFloat) -> Void = { _ in }
    var random: (ClosedRange<CGFloat>) -> CGFloat = { .random(in: $0) }

    private(set) var state = State.sits { didSet { if isOut != [.held, .flies, .sails].contains(oldValue) { onOut(isOut) } } }
    var isOut: Bool { [.held, .flies, .sails].contains(state) }
    private(set) var now: TimeInterval = 0
    private(set) var flecks: [CueFleck] = []
    private var fleckCount = 0
    /// The middle of his foot while he is out.
    private var place = CGPoint.zero
    private var speed = CGPoint.zero
    private var spin: CGFloat = 0
    private var sway: CGFloat = 0
    private var isThrown = false, hasBounced = false

    /// How far he sits from his place: along the edge, and down.
    private var slide = CueBody.Spring(0, .slide)
    private var dip = CueBody.Spring(0, .hop)
    private var hop = (height: CGFloat(0), speed: CGFloat(0))
    /// His fingertips on the edge, and where they hold it while he is pulled.
    private var grip = CueBody.Spring(0, .hop)
    private var gripAt: CGFloat?

    /// How far a jump goes and how fast he falls (points per second, twice).
    private static let gravity: CGFloat = 2300

    // MARK: Where he is

    /// The middle of his foot.
    var foot: CGPoint {
        guard !isOut, let seat = seat() else { return place }
        return CGPoint(x: seat.foot.x + slide.value, y: seat.foot.y + dip.value + hop.height)
    }

    /// Where along the edge he comes to rest, from his place.
    var rest: CGFloat { slide.target }

    /// While he sits: how far that is from where he stands.
    var offset: CGPoint { CGPoint(x: slide.value, y: dip.value + hop.height) }

    private var scale: CGFloat { seat()?.scale ?? 1 }

    /// A point of the card, in the view.
    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let at = body.stand(x, y), foot = foot
        return CGPoint(x: foot.x + at.x * scale, y: foot.y + (at.y - CueArt.size.height) * scale)
    }

    /// Whether this is on the part of him that shows.
    func isOn(_ point: CGPoint) -> Bool {
        guard let seat = seat() else { return false }
        let middle = self.point(0, 48)
        return abs(point.x - middle.x) < 46 * scale && abs(point.y - middle.y) < 56 * scale && (isOut || point.y < seat.edge)
    }

    /// The fingertips that show: the middle of each on the edge, and how far they are over it (0 to 1).
    var fingers: (at: [CGPoint], out: CGFloat)? {
        guard grip.value > 0.03, let seat = seat() else { return nil }
        let x = gripAt ?? foot.x
        return ([-37, -24.5, 24.5, 37].map { CGPoint(x: x + $0 * scale, y: seat.edge) }, grip.value)
    }

    /// Nothing moves and nothing is going to.
    var isStill: Bool { state == .sits && run == nil && flip == nil && blinks == nil && flecks.isEmpty && hop == (0, 0) && [slide, dip, grip].allSatisfy(\.isStill) && body.isStill }
    /// He breathes, and little else: a slower clock will do.
    var isSlow: Bool { run?.act == .dozes }
    var act: Act? { run?.act }

    /// The end of his edge came nearer.
    func fit() {
        guard state == .sits, let range = range() else { return }
        let to = min(range.upperBound, max(range.lowerBound, slide.target))
        if to != slide.target { change { go(\.slide, to: to) } }
    }

    private func range() -> ClosedRange<CGFloat>? {
        guard let seat = seat() else { return nil }
        let room = CueArt.size.width / 2 * seat.scale + 8, low = seat.sides.lowerBound + room - seat.foot.x, high = seat.sides.upperBound - room - seat.foot.x
        // (He has a place where the edge is short.)
        return min(0, low)...max(0, high)
    }

    /// He is at his place again, at once.
    func recall() {
        (run, flip, flecks, gripAt) = (nil, nil, [], nil)
        hop = (0, 0)
        slide.set(0)
        dip.set(0)
        grip.set(0)
        body.set(.turn, to: 0)
        state = .sits
        isThrown = false
        settle()
        body.settle()
    }

    /// Back to his place along the edge.
    func goHome() { if slide.target != 0 { change { go(\.slide, to: 0) } } }

    // MARK: The clock

    private func change(_ what: () -> Void) {
        body.snaps = motion() != .full
        what()
        onWake()
    }

    private func go(_ spring: ReferenceWritableKeyPath<CuePlay, CueBody.Spring>, to value: CGFloat, _ feel: CueBody.Feel? = nil) {
        if let feel { self[keyPath: spring].feel = feel }
        if body.snaps { self[keyPath: spring].set(value) } else { self[keyPath: spring].target = value }
    }

    func step(_ dt: TimeInterval) {
        guard let seat = seat() else { return recall() }
        body.snaps = motion() != .full
        now += dt
        stepAct(dt)
        slide.step(dt)
        dip.step(dt)
        grip.step(dt)
        if let blinks, now >= blinks {
            self.blinks = nil
            if !body.eyes.isLine { body.go(.lid, to: 1) }
        }
        body.step(dt)
        stepFlip()
        let time = CGFloat(min(dt, 0.064))
        switch state {
        case .sits: stepHop(time)
        case .pressed: stepPress(seat)
        case .held: stepHeld(time)
        case .flies, .sails: stepFlight(time, seat)
        }
        flecks.removeAll { $0.isOver(at: now) }
    }

    private func stepHop(_ time: CGFloat) {
        guard hop != (0, 0) else { return }
        hop.speed += Self.gravity * time
        hop.height += hop.speed * time
        guard hop.height >= 0 else { return }
        body.kick(.squash, -min(9, hop.speed / 90))
        hop = (0, 0)
    }

    // MARK: Acts

    private struct Run {
        let act: Act
        let start: TimeInterval
        var length: TimeInterval
        /// What comes, the next last.
        var moments: [(at: TimeInterval, does: () -> Void)]
        var always: ((TimeInterval) -> Void)?
        var then: () -> Void
    }
    private var run: Run?
    private var gaze: CGPoint? { didSet { applyLook() } }
    private var strokedAt: TimeInterval = 0

    private func applyLook() {
        guard state == .sits else { return }
        let to = gaze ?? look
        change { body.look(to.x, to.y) }
    }

    private func faceChanged() {
        if let run, !run.act.yields { return }
        run = nil
        guard state == .sits else { return }
        change(settle)
    }

    /// As he sits while nothing is going on.
    private func settle() {
        gaze = nil
        if flip == nil { body.go(.turn, to: 0) }
        body.go(.tilt, to: face.tilt + lean, .hop)
        body.go(.bend, to: face.bend, .bend)
        body.go(.squash, to: face.squash, .squash)
        body.go(.ear, to: 0)
        body.show(face.eyes)
        if let mark = face.mark { body.badge = mark }
        body.go(.mark, to: face.mark == nil ? 0 : 1)
        body.go(.stamp, to: face.isStamped ? 1 : 0)
        body.go(.ink, to: face.isDry ? 0.07 : 1)
        body.go(.pale, to: face.isPale ? 1 : 0)
        body.go(.words, to: face.hasWords ? 1 : 0)
        body.go(.cloud, to: face.thinks ? 1 : 0)
        body.go(.hear, to: face.hears ? 1 : 0)
        go(\.dip, to: 0, .hop)
        go(\.grip, to: 0)
        gripAt = nil
    }

    private func stepAct(_ dt: TimeInterval) {
        guard var current = run else { return }
        let time = now - current.start
        while let next = current.moments.last, next.at <= time {
            current.moments.removeLast()
            run = current
            next.does()
            // (A moment may have ended it, or made it longer.)
            guard let still = run else { return }
            current = still
        }
        current.always?(time)
        guard let still = run, time >= still.length else { return }
        run = nil
        if motion() == .fades { onFade() }
        settle()
        still.then()
    }

    /// False: nobody would see it. `then`: he did it to the end.
    @discardableResult
    func perform(_ act: Act, then: @escaping () -> Void = {}) -> Bool {
        let motion = motion()
        guard motion != .none, state == .sits, let seat = seat() else { return false }
        body.snaps = motion != .full
        flip = nil
        body.set(.turn, to: 0)
        gaze = nil
        var script = Script()
        write(act, into: &script, seat)
        if motion == .fades {
            // One pose, for a moment.
            onFade()
            body.show(script.still)
            script.moments = []
            script.always = nil
            script.length = 1.1
        }
        // (Moments at the same time stay in their order.)
        let moments = script.moments.enumerated().sorted { ($0.element.at, $0.offset) > ($1.element.at, $1.offset) }.map(\.element)
        run = Run(act: act, start: now, length: script.length, moments: moments, always: script.always, then: then)
        stepAct(0)
        onWake()
        return true
    }

    private struct Script {
        var length: TimeInterval = 0
        /// His eyes where nothing moves.
        var still = CueFace.Eyes.open
        var moments: [(at: TimeInterval, does: () -> Void)] = []
        var always: ((TimeInterval) -> Void)?

        mutating func at(_ time: TimeInterval, _ does: @escaping () -> Void) { moments.append((time, does)) }
    }

    /// So much of him shows over the edge, 1 is all.
    private func show(_ part: CGFloat, _ feel: CueBody.Feel? = nil) {
        guard let seat = seat() else { return }
        go(\.dip, to: seat.up - part * CueArt.size.height * seat.scale, feel)
    }

    private func jump(_ height: CGFloat) {
        guard !body.snaps else { return }
        hop.speed = -(2 * Self.gravity * height * scale).squareRoot()
        body.kick(.squash, 5)
    }

    private func nod() {
        guard !body.snaps else { return }
        dip.speed += 260 * scale
        body.kick(.tilt, 60)
    }

    private var flip: (from: TimeInterval, length: TimeInterval)?

    /// Round once.
    private func turnOver(_ length: TimeInterval) { if !body.snaps { flip = (now, length) } }

    private func stepFlip() {
        guard let flip else { return }
        let part = CGFloat(min(1, (now - flip.from) / flip.length)), eased = part < 0.5 ? 2 * part * part : 1 - pow(2 - 2 * part, 2) / 2
        body.set(.turn, to: part < 1 ? 2 * .pi * eased : 0)
        if part >= 1 { self.flip = nil }
    }

    /// He shakes it off.
    private func shake(_ script: inout Script, at start: TimeInterval, _ turns: [CGFloat], every: TimeInterval) {
        for (index, turn) in (turns + [0]).enumerated() { script.at(start + Double(index) * every) { [body] in body.go(.turn, to: turn) } }
    }

    private func wave(_ script: inout Script, at start: TimeInterval) {
        script.at(start) { [body] in
            body.show(.happy)
            body.go(.tilt, to: 6)
        }
        for (time, fold) in [(0, 1), (0.17, 0.3), (0.32, 1), (0.49, 0.3), (0.64, 0)] as [(TimeInterval, CGFloat)] { script.at(start + time) { [body] in body.go(.ear, to: fold) } }
        script.length = start + 0.84
    }

    private func reel(_ time: TimeInterval, of length: TimeInterval) {
        guard time < length else { return }
        let fades = CGFloat(1 - time / length)
        body.go(.tilt, to: CGFloat(sin(time * 9)) * 15 * fades)
        body.go(.bend, to: CGFloat(cos(time * 9)) * 0.3 * fades)
    }

    private func write(_ act: Act, into script: inout Script, _ seat: Seat) {
        let body = body
        func at(_ time: TimeInterval, _ does: @escaping () -> Void) { script.at(time, does) }
        func looks(_ time: TimeInterval, _ x: CGFloat, _ y: CGFloat) { script.at(time) { [weak self] in self?.gaze = CGPoint(x: x, y: y) } }
        func eyes(_ time: TimeInterval, _ eyes: CueFace.Eyes) { script.at(time) { body.show(eyes) } }

        switch act {
        case .tapped(1):
            (script.length, script.still) = (0.63, .happy)
            looks(0, 0, 0)
            at(0) { [self] in body.kick(.squash, -7); blink() }
            at(0.13) { [self] in jump(11) }
        case .tapped(2):
            (script.length, script.still) = (0.68, .happy)
            at(0) { [self] in body.kick(.squash, -6); body.show(.happy); jump(20) }
            for (index, tilt) in [CGFloat(7), -13, 5, -9].enumerated() { at(0.12 * Double(index)) { body.go(.tilt, to: tilt) } }
        case .tapped(3):
            (script.length, script.still) = (1.06, .happy)
            at(0) { body.go(.squash, to: 0.8) }
            at(0.08) { [self] in body.go(.squash, to: 1); jump(44); turnOver(0.48) }
            eyes(0.56, .happy)
        case .tapped(4):
            // He would rather sit over there.
            (script.length, script.still) = (1.16, .flat)
            guard let range = range() else { return }
            let from = slide.target, way: CGFloat = from - range.lowerBound > range.upperBound - from ? -1 : 1
            let to = min(range.upperBound, max(range.lowerBound, from + way * 92 * seat.scale))
            at(0) { [self] in go(\.slide, to: to); jump(26); streak(way); body.show(.squeezed); body.go(.tilt, to: 14 * way) }
            eyes(0.36, .flat)
            looks(0.36, -0.9 * way, 0)
        case .tapped:
            // He has had enough, and looks whether you are still there.
            (script.length, script.still) = (3.36, .flat)
            at(0) { [self] in show(-0.12, .quiet) }
            at(1) { [self] in show(0.54); go(\.grip, to: 1); body.go(.tilt, to: 0) }
            looks(1.42, -1, 0)
            looks(1.84, 1, 0)
            looks(2.26, 0, -0.2)
            eyes(2.26, .flat)
            at(2.96) { [self] in go(\.dip, to: 0, .hop) }
        case .startled:
            (script.length, script.still) = (2.14, .wide)
            at(0) { [self] in body.show(.wide); jump(44); body.kick(.tilt, -200); ticks() }
            looks(0.52, -1, 0)
            looks(0.82, 1, 0)
            at(1.12) { [weak self] in self?.gaze = nil; self?.blink() }
            eyes(1.38, .flat)
        case .glances:
            (script.length, script.still) = (0.62, .happy)
            at(0) { body.kick(.squash, -3); body.show(.happy) }
        case .points:
            script.length = 0.86
            looks(0, 0.3, 1)
            at(0) { [self] in body.kick(.squash, -3); nod() }
            at(0.26) { [self] in nod() }
        case .cheersUp:
            script.length = 0.7
            looks(0, 0, 0)
            at(0) { body.kick(.squash, -3); body.go(.bend, to: 0.1) }
        case .mumbles:
            (script.length, script.still) = (0.7, .tired)
            at(0) { body.kick(.tilt, 90); body.show(.tired) }
        case .springs(let force):
            // Held down, and let go.
            (script.length, script.still) = (1.07, .happy)
            at(0) { [self] in body.go(.squash, to: 1); jump(24 + 96 * force); body.show(force > 0.5 ? .happy : .wide); if force > 0.6 { turnOver(0.62) } }
            at(0.62) { [self] in ticks() }
        case .comesUp(let wasUnder):
            script.length = 0.3
            at(0) { body.go(.squash, to: 1) }
            var start: TimeInterval = 0
            if wasUnder {
                start = 1.2
                script.length = 1.5
                at(0) { [self] in show(-0.1) }
                at(0.5) { [self] in show(0.54, .quiet); go(\.grip, to: 1); body.go(.tilt, to: 0); body.show(.flat) }
            }
            at(start) { [self] in settle(); blink() }
        case .lands(let isDizzy):
            (script.length, script.still) = (isDizzy ? 2.18 : 0.71, .happy)
            at(0) { [self] in show(-0.05); body.show(.squeezed) }
            at(0.15) { [self] in
                onBump(4)
                settle()
                body.show(isDizzy ? .dizzy : .happy)
                if !isDizzy { body.kick(.squash, -5) }
            }
            guard isDizzy else { return }
            script.always = { [weak self] time in if time > 0.15 { self?.reel(time - 0.15, of: 1.5) } }
            eyes(1.65, .squeezed)
            shake(&script, at: 1.65, [0.6, -0.6, 0.4], every: 0.11)
            eyes(1.98, .open)
        case .reels:
            (script.length, script.still) = (2.48, .dizzy)
            eyes(0, .dizzy)
            script.always = { [weak self] in self?.reel($0, of: 1.9) }
            eyes(1.9, .squeezed)
            shake(&script, at: 1.9, [0.6, -0.6, 0.4], every: 0.11)
            eyes(2.23, .open)
        case .isStroked:
            // For as long as the hand goes on.
            (script.length, script.still) = (.infinity, .happy)
            at(0) { body.show(.happy); body.go(.squash, to: 0.93) }
            script.always = { [weak self] time in
                guard let self else { return }
                if now - strokedAt < 0.65, let pointer {
                    let x = min(1, max(-1, (pointer.x - foot.x) / (CueArt.size.width / 2 * scale)))
                    body.go(.tilt, to: 13 * x)
                    body.go(.bend, to: 0.3 * x)
                } else {
                    run?.always = nil
                    run?.length = time + 0.5
                    body.go(.squash, to: 1)
                    jump(12)
                }
            }

        case .hello:
            // First only his eyes and fingertips, a look round, and then up.
            script.still = .happy
            at(0) { [self] in show(0.54, .quiet); go(\.grip, to: 1); body.go(.tilt, to: 0) }
            looks(0.42, -1, 0)
            looks(0.84, 1, 0)
            looks(1.3, 0, 0)
            at(1.3) { [self] in blink() }
            at(1.56) { [self] in settle(); jump(16) }
            wave(&script, at: 1.89)
        case .fidgets(let which):
            switch which % 3 {
            case 0:
                script.length = 1.7
                looks(0, -1, 0.1)
                eyes(0, .flat)
                looks(0.7, 1, 0.1)
                at(1.5) { [self] in body.show(.open); blink() }
            case 1:
                // He stretches.
                script.length = 1.02
                at(0) { body.go(.squash, to: 1.14); body.show(.squeezed) }
                at(0.52) { body.go(.squash, to: 1); body.kick(.tilt, 120); body.show(.open) }
            default:
                // A little dance.
                script.length = 0.96
                for (index, tilt) in [CGFloat(5), -12, 4, -8].enumerated() { at(0.24 * Double(index)) { body.go(.tilt, to: tilt); body.go(.bend, to: -tilt / 60) } }
            }
        case .knocks:
            script.length = 1.27
            looks(0, 0, -0.2)
            for index in 0..<3 {
                at(0.2 + 0.19 * Double(index)) { [self] in
                    guard !body.snaps else { return }
                    body.kick(.tilt, 170)
                    dip.speed += 120 * scale
                    onBump(3)
                }
            }
            looks(0.77, 0.3, 0.9)
        case .dozes:
            // His eyes fall shut, once more open, and then he breathes a little.
            (script.length, script.still) = (6.16, .shut)
            at(0) { body.show(.tired); body.go(.bend, to: 0.1) }
            eyes(0.7, .open)
            eyes(0.96, .tired)
            at(1.76) { [self] in settle(); fly(.z, .ink, from: head) }
            at(2.66) { [self] in fly(.z, .red, from: head) }
            for start in [1.76, 3.96] {
                at(start) { body.go(.squash, to: 1.035, .soft) }
                at(start + 0.9) { body.go(.squash, to: 1, .soft) }
            }
        case .turnsPage:
            script.length = 0.64
            at(0) { [self] in jump(10); turnOver(0.64) }
            at(0.32) { body.set(.words, to: 0) }

        case .sees:
            script.length = 0.9
            looks(0, 0.7, -0.9)
            at(0) { [self] in jump(8); body.show(.wide) }
            at(0.52) { [self] in nod() }
        case .agrees:
            (script.length, script.still) = (0.65, .happy)
            at(0) { [self] in body.go(.mark, to: 0); body.show(.happy); nod() }
            at(0.23) { [self] in nod() }
        case .refuses:
            (script.length, script.still) = (1.34, .flat)
            at(0) { body.go(.mark, to: 0); body.show(.flat) }
            shake(&script, at: 0, [0.75, -0.75, 0.5], every: 0.15)
            at(0.71) { body.go(.squash, to: 1.12); body.go(.tilt, to: -13) }
            at(1.04) { body.go(.squash, to: 0.94) }
        case .finishes(isBig: false):
            (script.length, script.still) = (2.43, .happy)
            at(0) { [self] in body.go(.stamp, to: 0); body.go(.mark, to: 0); show(0.86); body.go(.squash, to: 0.82); body.show(.happy) }
            at(0.11) { [self] in body.go(.squash, to: 1); jump(38); turnOver(0.43) }
            at(0.53) { [self] in body.go(.stamp, to: 1); ticks() }
        case .finishes(isBig: true):
            (script.length, script.still) = (3.61, .happy)
            at(0) { [self] in body.go(.stamp, to: 0); body.go(.mark, to: 0); show(0.86); body.go(.tilt, to: -4); body.go(.squash, to: 0.62); body.show(.squeezed) }
            at(0.26) { [self] in
                body.go(.squash, to: 1)
                body.show(.happy)
                jump(100)
                // Head over heels.
                guard !body.snaps else { return }
                body.go(.tilt, to: -4, .soft)
                body.set(.tilt, to: body[.tilt] - 360)
                body.go(.tilt, to: -4)
            }
            at(0.56) { [self] in confetti() }
            at(0.89) { [self] in body.go(.tilt, to: -4, .hop); body.go(.stamp, to: 1); ticks() }
            at(1.59) { [self] in jump(20) }
            at(2.01) { [self] in jump(20) }
        case .fails:
            (script.length, script.still) = (1.63, .sad)
            at(0) { body.go(.mark, to: 0); body.go(.bend, to: 0); body.show(.wide); body.kick(.tilt, -260) }
            at(0.42) { [self] in blink() }
            at(0.68) { [self] in body.show(.sad); body.go(.bend, to: face.bend, .limp); body.go(.tilt, to: 2) }
            at(1.33) { [self] in body.go(.mark, to: face.mark == nil ? 0 : 1) }
        case .stops:
            // He pulls up.
            script.length = 1.34
            looks(0, 0, 0)
            at(0) { [self] in
                body.show(.wide)
                body.go(.tilt, to: 17)
                body.go(.bend, to: -0.35)
                if !body.snaps { slide.speed -= 160 * scale }
            }
            at(0.56) { body.go(.tilt, to: -6); body.go(.bend, to: 0) }
            at(0.78) { body.show(.shut); body.go(.squash, to: 0.9) }
            at(1.14) { body.go(.squash, to: 1); body.show(.open) }
        case .isBack:
            script.still = .happy
            at(0) { [self] in body.show(.wide); jump(26); ticks() }
            at(0.46) { [self] in blink() }
            wave(&script, at: 0.66)
        case .isFilled:
            (script.length, script.still) = (1.1, .happy)
            looks(0, 0, -1)
            eyes(0, .wide)
            at(0.6) { [self] in body.show(.happy); jump(22) }
        case .swallows:
            (script.length, script.still) = (1.1, .happy)
            at(0) { body.show(.squeezed); body.go(.squash, to: 0.7) }
            at(0.15) { body.go(.squash, to: 1.16) }
            at(0.32) { body.go(.squash, to: 1) }
            at(0.48) { [self] in body.show(.happy); nod() }
        case .wonders:
            (script.length, script.still) = (1.3, .puzzled)
            at(0) { body.show(.puzzled); body.go(.tilt, to: 9) }
            looks(0, -0.2, 0.9)
            looks(0.9, 0, 0)
        }
    }

    func blink() {
        guard !body.snaps, !body.eyes.isLine else { return }
        blinks = now + 0.085
        body.go(.lid, to: 0)
        onWake()
    }
    private var blinks: TimeInterval?

    // MARK: What flies off him

    private var head: CGPoint { point(0, 0) }

    private func fly(_ kind: CueFleck.Kind, _ ink: CueFleck.Ink, from: CGPoint) {
        guard !body.snaps else { return }
        fleckCount += 1
        flecks.append(CueFleck(id: fleckCount, kind: kind, ink: ink, from: from, scale: scale, start: now))
    }

    private func ticks() {
        let from = CGPoint(x: head.x, y: head.y + 14 * scale)
        for degrees in [CGFloat(-150), -115, -65, -30] { fly(.tick(angle: degrees * .pi / 180, reach: 50 * scale...70 * scale), .red, from: from) }
    }

    private func streak(_ way: CGFloat) {
        let foot = foot
        for (index, y) in [CGFloat(26), 48, 70].enumerated() {
            fly(.dash(toward: -way, length: 30 * scale), index == 1 ? .ink : .red, from: CGPoint(x: foot.x - way * (index == 1 ? 54 : 46) * scale, y: foot.y - y * scale))
        }
    }

    private func confetti() {
        let size = max(0.4, scale), inks = [CueFleck.Ink.red, .paper, .ink]
        for index in 0..<24 {
            let angle = random(-165 ... -15) * .pi / 180, speed = random(260...620) * size
            fly(.paper(speed: CGPoint(x: speed * cos(angle), y: speed * sin(angle)), turns: random(-9...9), start: random(0...6)), inks[index % 3], from: head)
        }
    }

    // MARK: A finger on him

    private var pointer: CGPoint?
    private var press = (at: CGPoint.zero, time: 0.0, slide: CGFloat(0), dip: CGFloat(0), wasAsleep: false)
    private var hasMoved = false
    /// Where the finger was in the last moment, for its speed.
    private var trail: [(time: TimeInterval, at: CGPoint)] = []
    private var rub = (way: CGFloat(0), turns: [TimeInterval]())
    /// The point of the card the finger holds, and how far that is from the finger still.
    private var held = (point: CGPoint.zero, off: CGPoint.zero)
    private var taps = (count: 0, last: -10.0)

    private func fingerSpeed() -> CGPoint {
        guard let first = trail.first, let last = trail.last, last.time - first.time > 0.008 else { return .zero }
        let time = CGFloat(max(0.016, now - first.time))
        return CGPoint(x: (last.at.x - first.at.x) / time, y: (last.at.y - first.at.y) / time)
    }

    private func follow(_ point: CGPoint) {
        trail.append((now, point))
        trail.removeAll { now - $0.time > 0.09 }
    }

    func down(at point: CGPoint) {
        guard motion() != .none, seat() != nil else { return }
        body.snaps = motion() != .full
        (run, flip) = (nil, nil)
        gaze = nil
        body.set(.turn, to: 0)
        pointer = point
        trail = [(now, point)]
        if isOut {
            // Caught in the air.
            let foot = foot
            held.point = body.under(CGPoint(x: (point.x - foot.x) / scale, y: (point.y - foot.y) / scale + CueArt.size.height))
            return take(at: point)
        }
        press = (point, now, slide.value, offset.y, mood == .sleeps)
        hop = (0, 0)
        (hasMoved, rub, gripAt) = (false, (0, []), nil)
        state = .pressed
        onTouch()
        onWake()
    }

    func moved(to point: CGPoint) {
        guard state == .pressed || state == .held else { return }
        pointer = point
        follow(point)
        if hypot(point.x - press.at.x, point.y - press.at.y) > 7 { hasMoved = true }
    }

    /// Out from behind the edge and into the hand.
    private func take(at point: CGPoint) {
        place = foot
        state = .held
        let on = self.point(held.point.x, held.point.y)
        held.off = CGPoint(x: on.x - point.x, y: on.y - point.y)
        grip.set(0)
        gripAt = nil
        slide.set(0)
        dip.set(0)
        body.show(.wide)
        body.go(.mark, to: 0)
        body.go(.stamp, to: 0)
        body.go(.cloud, to: 0)
        body.go(.ear, to: 0)
        body.go(.squash, to: 1, .squash)
        body.kick(.squash, -4)
        body.go(.tilt, to: body.target(.tilt), .swing)
        trail = [(now, point)]
        onWake()
    }

    private func stepPress(_ seat: Seat) {
        guard let pointer, let range = range() else { return }
        let k = seat.scale
        guard hasMoved else {
            // Held down he gets smaller and smaller.
            let time = now - press.time
            guard time > 0.2 else { return }
            let part = CGFloat(min(1, (time - 0.2) / 1.1))
            body.go(.squash, to: 0.9 - 0.4 * part)
            if body.eyes != .squeezed { body.show(.squeezed) }
            guard !body.snaps else { return }
            return body.go(.tilt, to: CGFloat(sin(now * 35.7)) * 1.6 * part)
        }
        let dx = pointer.x - press.at.x, pull = press.at.y - pointer.y, v = fingerSpeed().x, slack = 46 * k
        slide.set(min(range.upperBound, max(range.lowerBound, press.slide + dx)))
        body.go(.tilt, to: min(24, max(-24, v / 26)) - 2)
        body.go(.bend, to: min(0.5, max(-0.5, -v / 1700)))
        if abs(v) > 60 {
            let way: CGFloat = v > 0 ? 1 : -1
            if rub.way != 0, way != rub.way { rub.turns.append(now) }
            rub.way = way
        }
        rub.turns.removeAll { now - $0 > 1.4 }
        if pull > 0 {
            // He holds on, and gets longer.
            dip.set(press.dip - pull / 2)
            body.go(.squash, to: 1 + min(pull, slack) / slack * 0.24)
        } else {
            dip.set(min(press.dip - pull, seat.up + 0.12 * CueArt.size.height * k))
            body.go(.squash, to: 1)
        }
        gripAt = pull > 8 ? gripAt ?? foot.x : nil
        go(\.grip, to: pull > 8 ? 1 : 0)
        let eyes: CueFace.Eyes = rub.turns.count > 2 ? .happy : pull > 10 ? .squeezed : pull < -24 ? .tired : .open
        if eyes != body.eyes { body.show(eyes) }
        body.look(dx / 60, -0.2)
        guard pull > slack else { return }
        let foot = foot
        held.point = body.under(CGPoint(x: (pointer.x - foot.x) / k, y: max((pointer.y - foot.y) / k + CueArt.size.height, 6)))
        ticks()
        take(at: pointer)
    }

    private func stepHeld(_ time: CGFloat) {
        guard let pointer else { return }
        let v = fingerSpeed()
        // He hangs from the finger, whatever part of him it holds.
        let hangs = atan2(-held.point.x, 52 - held.point.y) * 180 / .pi, round = ((body[.tilt] - hangs) / 360).rounded() * 360
        body.go(.tilt, to: hangs + round + min(62, max(-62, v.x / 14)))
        body.go(.bend, to: min(0.8, max(-0.8, -v.x / 1000)) * (held.point.y < 52 ? 1 : -1))
        body.go(.squash, to: 1 + min(0.16, max(-0.12, -v.y / 6000)))
        body.look(v.x / 300, v.y / 300 + 0.35)
        let nears = exp(-time * 16)
        held.off = CGPoint(x: held.off.x * nears, y: held.off.y * nears)
        let on = body.stand(held.point.x, held.point.y)
        place = CGPoint(x: pointer.x + held.off.x - on.x * scale, y: pointer.y + held.off.y - (on.y - CueArt.size.height) * scale)
    }

    func up() {
        guard state == .pressed || state == .held, let seat = seat() else { return }
        body.snaps = motion() != .full
        onWake()
        if state == .pressed { return letGo(seat) }
        guard !body.snaps else {
            onFade()
            return sit(seat, speed: 0)
        }
        let v = fingerSpeed(), fast = hypot(v.x, v.y) > 750
        speed = CGPoint(x: min(2300, max(-2300, v.x)), y: min(2300, max(-2300, v.y)))
        (isThrown, hasBounced, sway) = (fast, false, 0)
        spin = fast ? min(900, max(-900, speed.x * 0.55)) : 0
        if place.y > seat.edge - 2, speed.y > -300 {
            // Let go under his edge: he jumps up behind it.
            speed = CGPoint(x: speed.x * 0.4, y: -(2 * Self.gravity * (place.y - seat.edge + 44)).squareRoot())
            spin = 0
            state = .flies
            body.show(.squeezed)
        } else {
            state = fast ? .flies : .sails
            body.show(fast ? .squeezed : .open)
            if !fast { speed = CGPoint(x: speed.x * 0.4, y: min(speed.y, 60)) }
        }
        body.set(.tilt, to: body[.tilt])
        if fast, abs(speed.x) > 400 { streak(speed.x > 0 ? 1 : -1) }
    }

    /// The press on him is over, and he is still behind his edge.
    private func letGo(_ seat: Seat) {
        let time = now - press.time, height = CueArt.size.height * seat.scale
        state = .sits
        go(\.grip, to: 0)
        gripAt = nil
        guard hasMoved else {
            if time < 0.32 { return tapped() }
            return done(perform(.springs(CGFloat(min(1, max(0, (time - 0.3) / 1.2)))), then: onTouch))
        }
        let isUnder = height - seat.up + dip.value > 0.8 * height
        if !body.snaps { slide.speed += min(900, max(-900, fingerSpeed().x)) * 0.4 }
        if let range = range() { go(\.slide, to: min(range.upperBound, max(range.lowerBound, slide.value))) }
        done(perform(.comesUp(wasUnder: isUnder), then: onTouch))
    }

    /// (An act that can't be shown leaves him as he sits.)
    private func done(_ performs: Bool) { if !performs { change(settle) } }

    /// A short press, or a tap where nothing can be dragged.
    func tapped() {
        taps = (now - taps.last < 1.5 ? min(5, taps.count + 1) : 1, now)
        let act: Act = switch mood {
        case _ where press.wasAsleep: .startled
        case .sleeps: .startled
        case .rests: .tapped(taps.count)
        case .works: .glances
        case .asks: .points
        case .isStuck: .cheersUp
        case .isAway: .mumbles
        }
        press.wasAsleep = false
        if taps.count == 5 { taps.count = 0 }
        done(perform(act, then: onTouch))
    }

    // MARK: In the air

    private func stepFlight(_ time: CGFloat, _ seat: Seat) {
        let k = seat.scale, field = field(), half = 44 * k, was = place.y
        /// How far beside the edge he is.
        var home: CGFloat {
            let x = place.x - seat.foot.x
            return range().map { min($0.upperBound, max($0.lowerBound, x)) - x } ?? 0
        }
        if state == .flies {
            speed.y += Self.gravity * time
            body.set(.tilt, to: body[.tilt] + spin * time)
            body.go(.bend, to: min(0.4, max(-0.4, speed.x / 2600)))
            if isThrown, speed.y > 120, was < seat.edge - 60 * k, abs(speed.x) < 460 {
                state = .sails
                body.show(.open)
            }
        } else {
            // A sheet of paper: from side to side on its way down, and to where there is an edge under him.
            sway += time * 5.2
            let swing = 230 * k * min(1, max(0.2, (seat.edge - place.y) / (110 * k)))
            speed.x += (cos(sway) * swing + home * 5 - speed.x) * min(1, time * 5)
            speed.y += (150 + 70 * abs(sin(sway)) - speed.y) * min(1, time * 6)
            body.go(.tilt, to: (body[.tilt] / 360).rounded() * 360 + cos(sway) * 24, .swing)
            body.go(.bend, to: -cos(sway) * 0.5)
            body.look(cos(sway), 0.6)
        }
        place.x += speed.x * time
        place.y += speed.y * time
        for (wall, way) in [(field.minX + half, CGFloat(1)), (field.maxX - half, -1)] where (place.x - wall) * way < 0 {
            place.x = wall
            speed.x = way * abs(speed.x) * 0.62
            spin *= -0.7
            guard state == .flies else { continue }
            body.kick(.squash, -8)
            for (y, degrees) in [(CGFloat(48), CGFloat(-20)), (40, 25)] {
                let angle = degrees * .pi / 180
                fly(.tick(angle: way > 0 ? angle : .pi - angle, reach: 8 * k...30 * k), .red, from: CGPoint(x: wall - way * (half - 6), y: place.y - y * k))
            }
        }
        // (However low the ceiling is, he gets over his edge: under it he would hang there for good.)
        let top = min(field.minY + 92 * k, seat.edge - 60 * k)
        if place.y < top, speed.y < 0 {
            place.y = top
            speed.y *= -0.4
            body.kick(.squash, -6)
        }
        guard speed.y > 0 else { return }
        if was <= seat.edge, place.y >= seat.edge, abs(home) > 16 * k, !hasBounced {
            // Beside it there is nothing to sit on: once more up, and over it.
            hasBounced = true
            state = .flies
            place.y = seat.edge
            let rise = (2 * Self.gravity * 100 * k).squareRoot()
            speed = CGPoint(x: home * Self.gravity / (2 * rise), y: -rise)
            body.kick(.squash, -8)
        } else if was <= seat.edge, place.y >= seat.edge {
            sit(seat, speed: speed.y)
        } else if was > seat.edge {
            speed.y = -(2 * Self.gravity * (was - seat.edge + 40)).squareRoot()
        }
    }

    /// Behind the edge again, where he came down. There he stays.
    private func sit(_ seat: Seat, speed down: CGFloat) {
        let isDizzy = isThrown, tilt = body[.tilt].truncatingRemainder(dividingBy: 360)
        slide.set(place.x - seat.foot.x)
        dip.set(place.y - seat.foot.y)
        state = .sits
        isThrown = false
        body.set(.tilt, to: tilt > 180 ? tilt - 360 : tilt < -180 ? tilt + 360 : tilt)
        if let range = range() { go(\.slide, to: min(range.upperBound, max(range.lowerBound, slide.value))) }
        settle()
        guard !body.snaps else { return onTouch() }
        dip.speed = down
        perform(.lands(isDizzy: isDizzy), then: onTouch)
    }

    // MARK: A pointer near him

    private var strokes = (way: CGFloat(0), turns: [TimeInterval]())
    private var circle: (at: CGPoint, angle: CGFloat, time: TimeInterval, round: CGFloat)?
    private(set) var isUnderPointer = false

    /// Nil: it is gone. `time`: when that was (his own clock stands still with him).
    func pointer(at point: CGPoint?, time: TimeInterval) {
        guard let point else {
            (pointer, circle, isUnderPointer) = (nil, nil, false)
            return
        }
        guard state == .sits else { return }
        pointer = point
        guard motion() == .full, seat() != nil else { return }
        let foot = foot, eyes = CGPoint(x: foot.x, y: foot.y - 55 * scale), far = hypot(point.x - eyes.x, point.y - eyes.y)
        let isOn = isOn(point), angle = atan2(point.y - eyes.y, point.x - eyes.x), last = circle
        if isOn, !isUnderPointer, run == nil {
            body.snaps = false
            dip.speed -= 90 * scale
            blink()
        }
        isUnderPointer = isOn
        let isFree = mood == .rests || mood == .sleeps
        // Stroked, he likes it.
        if isOn, let last {
            let by = point.x - last.at.x, way: CGFloat = by > 0 ? 1 : -1
            if abs(by) > 0.6 {
                if strokes.way != 0, way != strokes.way { strokes.turns.append(time) }
                strokes.way = way
            }
            strokes.turns.removeAll { time - $0 > 1.5 }
            if run?.act == .isStroked {
                strokedAt = now
            } else if strokes.turns.count >= 3, isFree, run?.act.yields ?? true {
                strokes.turns = []
                strokedAt = now
                perform(.isStroked, then: onTouch)
            }
        }
        // Circled, he gets dizzy.
        var round = last?.round ?? 0
        if let last {
            var by = angle - last.angle
            if by > .pi { by -= 2 * .pi } else if by < -.pi { by += 2 * .pi }
            let isRound = time - last.time < 0.26 && far < 210 * scale + 60 && far > 24 * scale
            round = !isRound ? 0 : by * round < 0 && abs(by) > 0.02 ? by : round + by
        }
        if abs(round) > 2.5 * 2 * .pi, isFree, run == nil {
            round = 0
            perform(.reels, then: onTouch)
        }
        circle = (point, angle, time, round)
    }
}
