@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import XCTest

/// Moved from ZenSpaceSwipeE2ETests (Suite/ZenSpaceSwipeE2ETests.swift); its tests are scenarios of SpaceSwipeE2ETests.
/// (original class comment)
/// (Zen-style Space swipe, lessons #620-#634) The swipe between Spaces is a pure decision model (`SpaceSwipeModel`)
/// fed with trackpad-shaped event sequences, and the same sequences are played as real scroll-wheel events through
/// the window. Sequences are data: a MacBook trackpad sends ~120 events a second of 1-15 pt, `began` then `changed`
/// then `ended`, then (after a flick) a decaying momentum tail. Event times are set explicitly, so speeds are exact.
@MainActor
extension SpaceSwipeE2ETests {
    // MARK: Recorded sequences

    /// One recorded event: time (seconds from the start), finger movement (negative dx = fingers moving left =
    /// toward the next Space) and phase.
    private struct Frame {
        var t: Double
        var dx: Double
        var dy: Double
        var phase: SwipeSample.Phase
    }

    private enum Curve {
        case linear
        /// Fast start, slow end: how a hand throws a swipe.
        case decelerating
        func value(_ u: Double) -> Double {
            switch self {
            case .linear: return u
            case .decelerating: return 1 - (1 - u) * (1 - u)
            }
        }
    }

    /// A swipe toward the next Space: `travel` points over `seconds` at `hz` events a second, `driftY` points of
    /// vertical drift over the gesture, `rest` seconds of stillness before the lift, an optional pull-back (points,
    /// seconds) right before the lift. Ends with the `ended` event 8 ms after the last movement (+ rest).
    private func swipe(travel: Double, seconds: Double, hz: Double = 120, curve: Curve = .linear, driftY: Double = 0,
               startY: [Double] = [], rest: Double = 0, pullBack: (points: Double, seconds: Double)? = nil,
               direction: Double = -1, start: Double = 0) -> [Frame] {
        var frames: [Frame] = []
        let steps = max(1, Int((seconds * hz).rounded()))
        var previous = 0.0
        for index in 1...steps {
            let u = Double(index) / Double(steps)
            let position = curve.value(u)
            var dy = driftY * (position - previous)
            if index <= startY.count { dy += startY[index - 1] }
            frames.append(Frame(t: start + Double(index) / hz, dx: direction * travel * (position - previous), dy: dy,
                                phase: index == 1 ? .began : .changed))
            previous = position
        }
        var now = start + Double(steps) / hz
        if let pull = pullBack {
            let pullSteps = max(1, Int((pull.seconds * hz).rounded()))
            for _ in 1...pullSteps {
                now += 1 / hz
                frames.append(Frame(t: now, dx: -direction * pull.points / Double(pullSteps), dy: 0, phase: .changed))
            }
        }
        now += rest + 0.008
        frames.append(Frame(t: now, dx: 0, dy: 0, phase: .ended))
        return frames
    }

    /// The decaying tail macOS sends after a flick: `count` events from `speed` points per second, each `decay` of
    /// the one before, then the end.
    private func momentum(after frames: [Frame], speed: Double, decay: Double = 0.85, count: Int = 20, hz: Double = 60,
                  direction: Double = -1, lag: Double = 0.016) -> [Frame] {
        var out: [Frame] = []
        var now = (frames.last?.t ?? 0) + lag
        var current = speed / hz
        for _ in 0..<count {
            out.append(Frame(t: now, dx: direction * current, dy: 0, phase: .momentum))
            current *= decay
            now += 1 / hz
        }
        out.append(Frame(t: now, dx: 0, dy: 0, phase: .momentumEnded))
        return out
    }

    private struct Run {
        var consumed: [Bool] = []
        var claims = 0
        var finishes: [SpaceSwipeModel.Finish] = []
        var lastProgress: CGFloat?
        var maxDisplayProgress: CGFloat = 0
        var outcome: SpaceSwipeModel.Outcome? { finishes.last?.outcome }
        var claimed: Bool { claims > 0 }
    }

    private func run(_ frames: [Frame], hasNext: Bool = true, hasPrevious: Bool = true, width: CGFloat = 252,
             model start: SpaceSwipeModel? = nil) -> (Run, SpaceSwipeModel) {
        var model = start ?? SpaceSwipeModel()
        model.width = width
        model.hasTarget = { $0 > 0 ? hasNext : hasPrevious }
        var result = Run()
        for frame in frames {
            let step = model.feed(SwipeSample(dx: CGFloat(frame.dx), dy: CGFloat(frame.dy), phase: frame.phase,
                                               time: frame.t))
            result.consumed.append(step.consumed)
            if step.claimedDirection != nil { result.claims += 1 }
            if let finish = step.finish { result.finishes.append(finish) }
            if let p = step.progress {
                result.lastProgress = p
                result.maxDisplayProgress = max(result.maxDisplayProgress, abs(p))
            }
        }
        return (result, model)
    }

    // MARK: The rules the swipe had before (kept here only to compare the two on the same sequences)

    /// `SpaceSwipeTracker` as it was at 56142a4: final decision after 8 pt (1.15 x), 28 % / 90 pt distance, a flick of
    /// 10 % of the width in the last 0.12 s.
    private struct LegacyRules {
        func claims(_ frames: [Frame]) -> Bool {
            var x = 0.0, y = 0.0
            for frame in frames where frame.phase == .began || frame.phase == .changed {
                x += frame.dx
                y += frame.dy
                if max(abs(x), abs(y)) >= 8 { return abs(x) >= 1.15 * abs(y) }
            }
            return false
        }

        func outcome(_ frames: [Frame], width: Double = 252) -> SpaceSwipeModel.Outcome {
            guard claims(frames) else { return .cancelled }
            var acc = 0.0
            var recent: [(Double, Double)] = []
            for frame in frames where frame.phase != .momentum && frame.phase != .momentumEnded {
                acc += frame.dx
                recent.append((frame.t, frame.dx))
                recent.removeAll { frame.t - $0.0 > 0.12 }
            }
            let p = -acc / width
            let flick = -recent.reduce(0) { $0 + $1.1 } / width
            let far = abs(p) >= min(0.28, 90 / width)
            let flicked = abs(flick) >= 0.10 && abs(p) >= 0.05 && (flick > 0) == (p > 0)
            guard far || flicked else { return .cancelled }
            return p > 0 ? .next : .previous
        }
    }

    // MARK: Model: committing

    /// A slow drag that goes past the distance switches; a slow short one springs back.
    func scenarioSlowDragsSwitchByDistanceAndShortOnesSpringBack() {
        let (past, _) = run(swipe(travel: 100, seconds: 0.8))
        XCTAssertEqual(past.outcome, .next, "100 pt (40 %) at 125 pt/s")
        let (short, _) = run(swipe(travel: 45, seconds: 0.6))
        XCTAssertEqual(short.outcome, .cancelled, "45 pt at 75 pt/s: 45 + 0.5 x 75 = 82 < 137.5")
        XCTAssertEqual(short.finishes.count, 1)
    }

    /// The Zen rule: travel + 0.5 x speed >= 137.5 pt. A quick short flick switches (even < 20 pt, with a 5 pt
    /// noise guard), a relaxed 66 pt does too (the old rules sent both back or needed more).
    func scenarioSpeedHelpsTheDistanceTheWayZenDoes() {
        let (flick, _) = run(swipe(travel: 30, seconds: 0.06, curve: .decelerating))
        XCTAssertEqual(flick.outcome, .next, "30 pt in 60 ms")
        XCTAssertGreaterThan(flick.finishes[0].releaseVelocity, 0)
        let (relaxed, _) = run(swipe(travel: 66, seconds: 0.4))
        XCTAssertEqual(relaxed.outcome, .next, "66 pt at ~165 pt/s: 66 + 82 >= 137.5")
        XCTAssertEqual(LegacyRules().outcome(swipe(travel: 66, seconds: 0.4)), .cancelled, "…which the old rules cancelled")
        let (fastShortFlick, _) = run(swipe(travel: 16, seconds: 0.03))
        XCTAssertEqual(fastShortFlick.outcome, .next, "16 pt at 533 pt/s commits under Zen's rule (20 pt floor dropped to 5 pt noise guard)")
        let (microTwitch, _) = run(swipe(travel: 2, seconds: 0.01))
        XCTAssertFalse(microTwitch.claimed, "2 pt is under fastHorizontalDistance (3 pt)")
        XCTAssertNil(microTwitch.outcome)
        let (fourPtClaim, _) = run(swipe(travel: 4, seconds: 0.01))
        XCTAssertTrue(fourPtClaim.claimed, "4 pt pure horizontal claims immediately like Zen")
        XCTAssertEqual(fourPtClaim.outcome, .cancelled, "4 pt total travel is still under the 5 pt noise guard")
        let (claimedUnderFloor, _) = run([
            Frame(t: 0.00, dx: -10, dy: 0, phase: .began),
            Frame(t: 0.01, dx: 6, dy: 0, phase: .changed),
            Frame(t: 0.02, dx: 0, dy: 0, phase: .ended),
        ])
        XCTAssertEqual(claimedUnderFloor.outcome, .cancelled, "4 pt net travel is under the 5 pt noise guard")
        let (small, _) = run(swipe(travel: 24, seconds: 0.05))
        XCTAssertEqual(small.outcome, .next, "24 pt in 50 ms (480 pt/s): 24 + 240 passes")
    }

    /// Fingers resting before they lift are not a flick; far enough is still far enough.
    func scenarioPausingBeforeTheLiftIsNotAFlick() {
        let (short, _) = run(swipe(travel: 50, seconds: 0.1, rest: 0.3))
        XCTAssertEqual(short.outcome, .cancelled, "50 pt, then 300 ms of rest")
        let (far, _) = run(swipe(travel: 80, seconds: 0.1, rest: 0.3))
        XCTAssertEqual(far.outcome, .next, "80 pt (32 %) is far enough at any speed")
    }

    /// Matching Zen's SwipeTracker-cpp.patch:23-28: no lift-off retreatSpeed abort; user must drag back below threshold
    /// to cancel, while slight lift-off jitter/roll-back while still above threshold does not abort.
    func scenarioPullingBackAtLiftOffCancels() {
        let (dragBackBelowThreshold, _) = run(swipe(travel: 120, seconds: 0.2, pullBack: (points: 80, seconds: 0.06)))
        XCTAssertEqual(dragBackBelowThreshold.outcome, .cancelled, "dragging back to 40 pt (below commit threshold) cancels")
        let (smallRollBackAboveThreshold, _) = run(swipe(travel: 120, seconds: 0.2, pullBack: (points: 15, seconds: 0.02)))
        XCTAssertEqual(smallRollBackAboveThreshold.outcome, .next, "lift-off roll-back while still above threshold does not abort (Zen)")
    }

    func scenarioACancelledGestureNeverSwitches() {
        var frames = swipe(travel: 150, seconds: 0.2)
        frames[frames.count - 1].phase = .cancelled
        let (result, _) = run(frames)
        XCTAssertEqual(result.outcome, .cancelled)
    }

    /// The other direction, and a Space that isn't there: previous switches; with none that way the contents move a
    /// quarter as far and nothing switches.
    func scenarioBothDirectionsAndTheEdges() {
        let (previous, _) = run(swipe(travel: 90, seconds: 0.2, direction: 1))
        XCTAssertEqual(previous.outcome, .previous)
        XCTAssertLessThan(previous.finishes[0].releaseVelocity, 0)

        let (edge, _) = run(swipe(travel: 120, seconds: 0.2, direction: 1), hasPrevious: false)
        XCTAssertEqual(edge.outcome, .cancelled, "No Space before the first one")
        let expectedRubber = SpaceSwipeModel.dampedPreviewProgress(travel: 120, width: 252) * SpaceSwipeModel.rubberBand
        XCTAssertEqual(edge.maxDisplayProgress, expectedRubber, accuracy: 0.005, "Damped rubber band")
        XCTAssertEqual(abs(edge.finishes[0].releaseProgress), expectedRubber, accuracy: 0.005)
        let (last, _) = run(swipe(travel: 120, seconds: 0.2), hasNext: false)
        XCTAssertEqual(last.outcome, .cancelled, "…and none after the last")
    }

    // MARK: Model: starting

    /// A vertical scroll is the list's, a horizontal swipe is ours, from the first events.
    func scenarioVerticalIsTheListsAndHorizontalIsOurs() {
        var vertical: [Frame] = [Frame(t: 0, dx: 0.5, dy: -3, phase: .began)]
        for index in 1..<30 { vertical.append(Frame(t: Double(index) / 120, dx: 0.4, dy: -6, phase: .changed)) }
        vertical.append(Frame(t: 0.3, dx: 0, dy: 0, phase: .ended))
        let (scroll, _) = run(vertical)
        XCTAssertFalse(scroll.claimed)
        XCTAssertFalse(scroll.consumed.contains(true), "Not one event taken from the list")

        let (sideways, _) = run(swipe(travel: 120, seconds: 0.3, driftY: 40))
        XCTAssertTrue(sideways.claimed, "A 3:1 swipe")
        XCTAssertTrue(sideways.consumed.dropFirst(2).allSatisfy { $0 }, "Claimed within the first events, then all ours")
    }

    /// A start that wanders (mostly vertical for the first events, then sideways) used to be given to the list for
    /// good; now it stays open until it is clear.
    func scenarioAWanderingStartStaysOpenAndBecomesASwipe() {
        // Fingers settle: vertical 7 pt first, then the real swipe. Cumulative at the 3rd event: x 8, y 10.
        let start: [Frame] = [
            Frame(t: 0.000, dx: -1, dy: 5, phase: .began),
            Frame(t: 0.008, dx: -2, dy: 4, phase: .changed),
            Frame(t: 0.016, dx: -5, dy: 1, phase: .changed),
        ]
        var frames = start
        for index in 0..<10 { frames.append(Frame(t: 0.024 + Double(index) * 0.008, dx: -10, dy: -1, phase: .changed)) }
        frames.append(Frame(t: 0.12, dx: 0, dy: 0, phase: .ended))
        let (result, _) = run(frames)
        XCTAssertTrue(result.claimed, "Claimed once x outgrew y")
        XCTAssertEqual(result.outcome, .next)
        XCTAssertEqual(LegacyRules().claims(frames), false, "The old rule judged this start final after 8 pt: x 3 against y 9")
    }

    /// A true 45 degree diagonal is a scroll (decided at the budget), and so is a wide-open noisy start.
    func scenarioADiagonalIsAScrollAfterTheBudget() {
        var frames: [Frame] = []
        for index in 0..<10 { frames.append(Frame(t: Double(index) / 120, dx: -12, dy: -12, phase: index == 0 ? .began : .changed)) }
        frames.append(Frame(t: 0.1, dx: 0, dy: 0, phase: .ended))
        let (result, _) = run(frames)
        XCTAssertFalse(result.claimed)
        XCTAssertEqual(result.consumed.filter { $0 }.count, 0)

        // Updated for widened scroll-aware budget: 24 pt early diagonal drift recovers when followed by strong horizontal
        // travel, whereas a sustained 60 pt diagonal past the widened budget stays the list's even if it later turns horizontal.
        var recovered: [Frame] = []
        for index in 0..<2 { recovered.append(Frame(t: Double(index) / 120, dx: -12, dy: -12, phase: index == 0 ? .began : .changed)) }
        for index in 2..<12 { recovered.append(Frame(t: Double(index) / 120, dx: -30, dy: 0, phase: .changed)) }
        recovered.append(Frame(t: 0.2, dx: 0, dy: 0, phase: .ended))
        let (recoveredResult, _) = run(recovered)
        XCTAssertTrue(recoveredResult.claimed, "24 pt early diagonal drift recovers when followed by strong horizontal travel")

        var sustained: [Frame] = []
        for index in 0..<5 { sustained.append(Frame(t: Double(index) / 120, dx: -12, dy: -12, phase: index == 0 ? .began : .changed)) }
        for index in 5..<15 { sustained.append(Frame(t: Double(index) / 120, dx: -30, dy: 0, phase: .changed)) }
        sustained.append(Frame(t: 0.2, dx: 0, dy: 0, phase: .ended))
        let (sustainedResult, _) = run(sustained)
        XCTAssertFalse(sustainedResult.claimed, "a sustained diagonal past the widened budget stays the list's")
        XCTAssertEqual(sustainedResult.consumed.filter { $0 }.count, 0)
    }

    /// Synthetic population: 400 sideways swipes (90-200 pt over 0.15-0.4 s) whose first three events carry vertical
    /// noise of 0-7 pt each (a hand settling), from a fixed seed. Counts how many each rule gives to the swipe.
    func scenarioStartNoisePopulationOldAgainstNewClaimRate() {
        var seed: UInt64 = 0x5EED_5EED
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        var old = 0, new = 0, oldSwitched = 0, newSwitched = 0
        let total = 400
        for _ in 0..<total {
            let travel = 90 + random() * 110
            let seconds = 0.15 + random() * 0.25
            let sign = random() < 0.5 ? -1.0 : 1.0
            let noise = (0..<3).map { _ in sign * random() * 7 }
            let frames = swipe(travel: travel, seconds: seconds, curve: .decelerating, driftY: (random() - 0.5) * travel * 0.4,
                               startY: noise)
            let (result, _) = run(frames)
            if result.claimed { new += 1 }
            if result.outcome == .next { newSwitched += 1 }
            let legacy = LegacyRules()
            if legacy.claims(frames) { old += 1 }
            if legacy.outcome(frames) == .next { oldSwitched += 1 }
        }
        print("ZEN-SWIPE-METRIC start-noise sideways swipes=\(total) claimed old=\(old) new=\(new) switched old=\(oldSwitched) new=\(newSwitched)")
        XCTAssertGreaterThan(new, old, "A wandering start is a swipe more often")
        XCTAssertGreaterThanOrEqual(Double(new) / Double(total), 0.95)
    }

    /// Outcomes of typical paces (travel in points, seconds), old rules against new, as `ZEN-SWIPE-METRIC` lines.
    func scenarioPaceTableOldAgainstNew() {
        let paces: [(Double, Double)] = [(30, 0.06), (30, 0.15), (45, 0.2), (45, 0.4), (60, 0.25), (66, 0.4), (80, 0.8), (100, 0.8)]
        for (travel, seconds) in paces {
            let frames = swipe(travel: travel, seconds: seconds)
            let (new, _) = run(frames)
            let old = LegacyRules().outcome(frames)
            print("ZEN-SWIPE-METRIC pace \(Int(travel)) pt in \(seconds) s old=\(old) new=\(String(describing: new.outcome!))")
        }
        // The ones the owner does all day: a deliberate swipe of 100-200 pt in 0.2-0.4 s switches.
        for (travel, seconds) in [(100.0, 0.4), (150.0, 0.3), (200.0, 0.25), (120.0, 0.2)] {
            let (result, _) = run(swipe(travel: travel, seconds: seconds, curve: .decelerating))
            XCTAssertEqual(result.outcome, .next, "\(travel) pt in \(seconds) s")
        }
    }

    // MARK: Model: momentum, lost ends

    /// After a flick macOS keeps sending momentum: all of it is the swipe's, none starts a second one, and it
    /// stops being the swipe's after two seconds (a momentum end that never came).
    func scenarioMomentumAfterTheFlickIsSwallowedOnceAndExpires() {
        let flick = swipe(travel: 120, seconds: 0.15, curve: .decelerating)
        let tail = momentum(after: flick, speed: 900)
        let (result, model) = run(flick + tail)
        XCTAssertEqual(result.outcome, .next)
        XCTAssertEqual(result.finishes.count, 1, "The tail does not finish (or switch) again")
        XCTAssertTrue(result.consumed.suffix(tail.count).allSatisfy { $0 }, "Every momentum event is the swipe's")
        XCTAssertFalse(model.isSwallowingMomentum, "Its end ended it")

        // A tail whose end never came: swallowed for 2 s, then the page's again.
        let (open, openModel) = run(flick + Array(tail.dropLast()))
        XCTAssertTrue(openModel.isSwallowingMomentum)
        XCTAssertEqual(open.finishes.count, 1)
        var later = openModel
        later.hasTarget = { _ in true }
        let stale = later.feed(SwipeSample(dx: -5, dy: 0, phase: .momentum, time: (flick.last?.t ?? 0) + 3))
        XCTAssertFalse(stale.consumed, "Three seconds later it isn't ours")
        XCTAssertFalse(later.isSwallowingMomentum)
    }

    /// A momentum tail of a gesture that was never claimed (a list scroll) isn't taken.
    func scenarioTheListsMomentumIsLeftAlone() {
        var frames: [Frame] = [Frame(t: 0, dx: 0, dy: -8, phase: .began)]
        for index in 1..<10 { frames.append(Frame(t: Double(index) / 120, dx: 0, dy: -12, phase: .changed)) }
        frames.append(Frame(t: 0.1, dx: 0, dy: 0, phase: .ended))
        let tail = (0..<10).map { Frame(t: 0.12 + Double($0) / 60, dx: 0, dy: -10, phase: .momentum) }
        let (result, _) = run(frames + tail)
        XCTAssertFalse(result.consumed.contains(true))
    }

    /// A claimed gesture whose end never came: the next `began` ends it without switching and starts afresh.
    func scenarioALostEndEndsWithoutSwitchingAndTheNextGestureIsFresh() {
        let first = swipe(travel: 150, seconds: 0.2)
        let (partial, model) = run(Array(first.dropLast()))
        XCTAssertTrue(partial.claimed)
        XCTAssertTrue(model.isTracking)
        let second = swipe(travel: 120, seconds: 0.2, start: 5)
        let (result, _) = run(second, model: model)
        XCTAssertEqual(result.finishes.count, 2, "The lost gesture ended, then the new one")
        XCTAssertEqual(result.finishes[0].outcome, .cancelled, "…without switching")
        XCTAssertEqual(result.finishes[1].outcome, .next)
    }

    // MARK: Real events

    /// CGScrollPhase / CGMomentumScrollPhase raw values.
    private enum CGPhase: Int64 {
        case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8
    }

    private enum CGMomentum: Int64 {
        case none = 0, begin = 1, `continue` = 2, end = 3
    }

    /// Sends a recorded sequence as real scroll-wheel events through `window.sendEvent`, event times from the
    /// recording (the first frame at `base`). Fractional deltas are carried so the totals match.
    private func play(_ frames: [Frame], at point: NSPoint, in window: NSWindow, base: UInt64 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
                      natural: Bool = true, continuous: Bool = true, until: Int? = nil) {
        var sentX = 0.0, sentY = 0.0, wantX = 0.0, wantY = 0.0
        for frame in frames.prefix(until ?? frames.count) {
            wantX += frame.dx
            wantY += frame.dy
            let dx = (wantX - sentX).rounded(), dy = (wantY - sentY).rounded()
            sentX += dx
            sentY += dy
            let shownX = natural ? dx : -dx, shownY = natural ? dy : -dy
            let phase: CGPhase, momentum: CGMomentum
            switch frame.phase {
            case .began: (phase, momentum) = (.began, .none)
            case .changed: (phase, momentum) = (.changed, .none)
            case .ended: (phase, momentum) = (.ended, .none)
            case .cancelled: (phase, momentum) = (.cancelled, .none)
            case .momentum: (phase, momentum) = (.none, .continue)
            case .momentumEnded: (phase, momentum) = (.none, .end)
            }
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(shownY),
                                   wheel2: Int32(shownX), wheel3: 0) else { XCTFail("no event"); return }
            let screen = window.convertPoint(toScreen: point)
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
            cg.timestamp = base + UInt64(frame.t * 1_000_000_000)
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(shownY))
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(shownX))
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: natural ? 1 : 0) }
            guard let event = NSEvent(cgEvent: cg) else { XCTFail("no NSEvent"); return }
            window.sendEvent(event)
        }
    }

    private func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }

    private func pagePoint(_ browser: BrowserWindowController) -> NSPoint {
        let container = browser.rootView.container
        return container.convert(NSPoint(x: container.bounds.midX, y: container.bounds.midY), to: nil)
    }

    private func threeSpaces() throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        let spaces = workspace.spaces
        XCTAssertGreaterThanOrEqual(spaces.count, 3)
        for (index, space) in spaces.prefix(3).enumerated() {
            workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())-\(index)"), in: space, load: false)
        }
        browser.switchToSpace(spaces[0].id)
        return (browser, workspace.spaces)
    }



    private func launch() -> NSWindow {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
    }

    private func assertClear(_ browser: BrowserWindowController, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let slide = browser.spaceSlide
        XCTAssertEqual(slide.mode, .idle, what, file: file, line: line)
        XCTAssertNil(slide.preview, what, file: file, line: line)
        XCTAssertEqual(browser.rootView.sidebar.swipeOffset, 0, what, file: file, line: line)
        XCTAssertNil(browser.rootView.sidebar.lookOverlay, what, file: file, line: line)
        XCTAssertFalse(slide.hasClock, what, file: file, line: line)
        XCTAssertFalse(browser.spaceSwipe.isTracking, what, file: file, line: line)
    }

    /// A recorded flick through the window: claimed, follows the fingers, release switches by speed, the slide lands
    /// once, and the momentum tail (and one arriving after the slide landed) switches nothing more.
    func scenarioARecordedFlickSwitchesOnceAndItsMomentumTailSwitchesNothing() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let point = sidebarPoint(browser)
        let slide = browser.spaceSlide
        let flick = swipe(travel: 120, seconds: 0.15, curve: .decelerating)
        let tail = momentum(after: flick, speed: 900)
        var targets: [UUID] = []
        slide.onTargetChosen = { targets.append($0) }
        var claims: [Int] = []
        browser.spaceSwipe.onClaim = { claims.append($0) }
        defer { browser.spaceSwipe.onClaim = nil }

        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        play(flick, at: point, in: window, base: base, until: flick.count - 1)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        XCTAssertEqual(claims, [1], "The claim reports its direction before the slide starts")
        XCTAssertEqual(targets, [spaces[1].id], "…and the slide is heading for the next Space")
        let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: 120, width: browser.rootView.sidebar.bounds.width) * browser.rootView.sidebar.bounds.width
        XCTAssertEqual(-browser.rootView.sidebar.swipeOffset, expectedShift, accuracy: 2, "Damped ~1:3 preview curve")
        play(Array(flick.suffix(1)), at: point, in: window, base: base)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Lands later")
        let claimed = browser.spaceSwipe.claimedEvents
        play(tail, at: point, in: window, base: base)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed + tail.count, "The tail is the swipe's")
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertEqual(slide.completedCount, 1)
        // The tail keeps coming after the slide landed: still nothing.
        play(momentum(after: flick, speed: 400, count: 5, lag: 0.9), at: point, in: window, base: base)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "No second switch")
        XCTAssertEqual(slide.completedCount, 1)
        assertClear(browser, "after the flick and its momentum")
    }

    /// A relaxed, deliberate swipe (66 pt in 0.4 s) switches; a slow short one (45 pt in 0.6 s) springs back.
    func scenarioRealEventsSwitchByDistanceOrSpeedAndSpringBack() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let point = sidebarPoint(browser)
        let slide = browser.spaceSlide

        play(swipe(travel: 45, seconds: 0.6), at: point, in: window)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear(browser, "after the cancelled swipe")

        play(swipe(travel: 66, seconds: 0.4), at: point, in: window)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear(browser, "after the relaxed swipe")
    }

    /// Where it starts: over the sidebar yes; over the page card never (WebKit's back / forward keeps it), not
    /// even when the same recorded gesture then crosses the sidebar; vertical over the sidebar is the list's.
    func scenarioWhereASwipeMayStart() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let claimed = browser.spaceSwipe.claimedEvents
        let flick = swipe(travel: 150, seconds: 0.2, curve: .decelerating)

        play(flick, at: pagePoint(browser), in: window)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Over the page card")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        XCTAssertEqual(browser.spaceSlide.mode, .idle)

        var vertical: [Frame] = [Frame(t: 0, dx: 0.5, dy: -3, phase: .began)]
        for index in 1..<24 { vertical.append(Frame(t: Double(index) / 120, dx: 0.5, dy: -8, phase: .changed)) }
        vertical.append(Frame(t: 0.22, dx: 0, dy: 0, phase: .ended))
        play(vertical, at: sidebarPoint(browser), in: window)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "A vertical scroll over the sidebar is the list's")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear(browser, "after the vertical scroll")

        // The very same swipe over the sidebar is ours.
        play(flick, at: sidebarPoint(browser), in: window)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
    }

    /// A start that wanders is claimed late through the real routing too; nothing the list saw is taken back, and
    /// the swipe's contents follow from there.
    func scenarioAWanderingStartIsClaimedThroughTheWindow() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        var frames: [Frame] = [
            Frame(t: 0.000, dx: -1, dy: 5, phase: .began),
            Frame(t: 0.008, dx: -2, dy: 4, phase: .changed),
            Frame(t: 0.016, dx: -5, dy: 1, phase: .changed),
        ]
        for index in 0..<10 { frames.append(Frame(t: 0.024 + Double(index) * 0.008, dx: -10, dy: -1, phase: .changed)) }
        frames.append(Frame(t: 0.12, dx: 0, dy: 0, phase: .ended))
        play(frames, at: sidebarPoint(browser), in: window)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
    }

    /// Not natural scrolling: the deltas run against the fingers, and fingers left still means the next Space.
    func scenarioInvertedDirectionSettingStillMeansFingersLeftIsNext() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let point = sidebarPoint(browser)
        play(swipe(travel: 120, seconds: 0.2, curve: .decelerating), at: point, in: window, natural: false)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        play(swipe(travel: 120, seconds: 0.2, curve: .decelerating, direction: 1), at: point, in: window, natural: false)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .previous)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
    }

    /// Round 3: the ends wrap. With one Space the contents resist (a quarter), no preview, snap back; with three,
    /// fingers right at the first Space go to the last and fingers left at the last go to the first.
    func scenarioEdgesWrapAndASingleSpaceResistsAndSnapsBack() throws {
        let window = launch()
        let single = try browser
        XCTAssertEqual(try workspace.spaces.count, 1)
        let point = sidebarPoint(single)
        let slide = single.spaceSlide
        let sidebar = single.rootView.sidebar
        let held = swipe(travel: 120, seconds: 0.2, direction: 1)
        play(held, at: point, in: window, until: held.count - 1)
        let expectedRubberShift = SpaceSwipeModel.dampedPreviewProgress(travel: 120, width: sidebar.bounds.width) * SpaceSwipeModel.rubberBand * sidebar.bounds.width
        XCTAssertEqual(sidebar.swipeOffset, expectedRubberShift, accuracy: 2, "Damped rubber band resistance")
        XCTAssertNil(slide.preview, "Nothing to show with one Space")
        play(Array(held.suffix(1)), at: point, in: window)
        XCTAssertEqual(single.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(slide.mode, .settling, "Snaps back with an animation")
        slide.advance(toFraction: 0.5)
        XCTAssertGreaterThan(abs(sidebar.swipeOffset), 0)
        XCTAssertLessThan(abs(sidebar.swipeOffset), 30)
        slide.advance(toFraction: 1)
        assertClear(single, "after the one-Space rubber band")

        let (browser, spaces) = try threeSpaces()
        play(swipe(travel: 120, seconds: 0.2, direction: 1), at: point, in: window)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .previous, "Before the first Space is the last one")
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        assertClear(browser, "after wrapping backwards")
        play(swipe(travel: 120, seconds: 0.2), at: point, in: window)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next, "After the last Space is the first one")
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear(browser, "after wrapping forwards")
    }

    /// A key during the settle lands the slide exactly once (#510); a gesture whose end never came ends without
    /// switching when the next one begins; two swipes in a row (the second begins while the first still settles) go
    /// two Spaces.
    func scenarioInterruptionsAndBackToBackSwipes() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let point = sidebarPoint(browser)
        let slide = browser.spaceSlide

        // A key lands the settling slide.
        play(swipe(travel: 130, seconds: 0.2, curve: .decelerating), at: point, in: window)
        slide.advance(toFraction: 0.4)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertEqual(slide.completedCount, 1, "Landed exactly once")
        XCTAssertTrue(browser.commandBar.isVisible, "The key still did its job")
        browser.commandBar.dismiss()
        assertClear(browser, "after the key")

        // A lost end: the next gesture ends it without switching.
        let lost = swipe(travel: 130, seconds: 0.2, curve: .decelerating)
        play(Array(lost.dropLast()), at: point, in: window)
        XCTAssertTrue(browser.spaceSwipe.isTracking)
        let before = browser.currentSpaceID
        play(swipe(travel: 20, seconds: 0.1, direction: 1, start: 1), at: point, in: window)
        XCTAssertEqual(browser.currentSpaceID, before, "The lost swipe did not switch")
        slide.advance(toFraction: 1)
        assertClear(browser, "after the lost end")

        // Two in a row, the second begins while the first settles.
        browser.switchToSpace(spaces[0].id)
        play(swipe(travel: 130, seconds: 0.2, curve: .decelerating), at: point, in: window)
        XCTAssertEqual(slide.mode, .settling)
        play(swipe(travel: 130, seconds: 0.2, curve: .decelerating, start: 0.3), at: point, in: window)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Two swipes, two Spaces")
        assertClear(browser, "after two swipes")
    }

    // MARK: Zen Parity Stream 1 (Scroll-aware, physics/haptic, mouse wheel, recovery)

    /// Helper to send a single CGEvent scroll wheel event with custom phase, momentum, flags, continuous flag, and timestamp.
    private func sendScrollEvent(at point: NSPoint, in window: NSWindow, dx: Double = 0, dy: Double = 0,
                                 phase: Int64 = 0, momentum: Int64 = 0, continuous: Bool = true,
                                 natural: Bool = true, flags: CGEventFlags = [], t: Double,
                                 base: UInt64) -> NSEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line,
                               wheelCount: 2, wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()),
                               wheel3: 0) else { XCTFail("no cg scroll event"); return nil }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = base + UInt64(t * 1_000_000_000)
        cg.flags = flags
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        if continuous {
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy.rounded()))
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx.rounded()))
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: natural ? 1 : 0) }
        guard let event = NSEvent(cgEvent: cg) else { XCTFail("no NSEvent"); return nil }
        window.sendEvent(event)
        return event
    }

    /// Scroll-aware recognition: non-scrollable regions (header, outerEdge, edgeStrip, outside scrollView, non-overflowing
    /// list, or pinned at vertical boundary) claim diagonals and early vertical drift cleanly; scrollable lists recover from
    /// 12-20 pt settle noise while keeping sustained vertical scrolls, with `horizontalScrollElasticity == .none`.
    func scenarioScrollAwareRecognitionNonScrollableAndScrollable() throws {
        // 1. Model: non-scrollable claims 45°/60° diagonals and early vertical drift, ignores vertical jitter.
        var nonScrollable = SpaceSwipeModel()
        nonScrollable.canScrollVertically = { _ in false }
        let diag45 = (0..<8).map { Frame(t: Double($0) / 120, dx: -12, dy: -12, phase: $0 == 0 ? .began : .changed) }
            + [Frame(t: 0.1, dx: 0, dy: 0, phase: .ended)]
        let (diagResult, _) = run(diag45, model: nonScrollable)
        XCTAssertTrue(diagResult.claimed, "45° diagonal over non-scrollable region claims")
        XCTAssertEqual(diagResult.outcome, .next)

        let diag60 = (0..<8).map { Frame(t: Double($0) / 120, dx: -6, dy: -10, phase: $0 == 0 ? .began : .changed) }
            + [Frame(t: 0.1, dx: 0, dy: 0, phase: .ended)]
        let (diag60Result, _) = run(diag60, model: nonScrollable)
        XCTAssertTrue(diag60Result.claimed, "60° diagonal over non-scrollable region claims")

        let verticalJitter = [Frame(t: 0, dx: 0.5, dy: -8, phase: .began)]
            + (1..<20).map { Frame(t: Double($0) / 120, dx: 0.5, dy: -8, phase: .changed) }
            + [Frame(t: 0.2, dx: 0, dy: 0, phase: .ended)]
        let (jitterResult, _) = run(verticalJitter, model: nonScrollable)
        XCTAssertFalse(jitterResult.claimed, "Near-pure vertical scroll with 0.5 pt jitter does not claim")

        // 2. Model: scrollable recovers from 18 pt early vertical settle drift via recent-window check.
        var scrollable = SpaceSwipeModel()
        scrollable.canScrollVertically = { _ in true }
        let settleNoise: [Frame] = [
            Frame(t: 0.000, dx: -1, dy: -6, phase: .began),
            Frame(t: 0.008, dx: -1, dy: -6, phase: .changed),
            Frame(t: 0.016, dx: -1, dy: -6, phase: .changed),
        ] + (0..<8).map { Frame(t: 0.024 + Double($0) * 0.008, dx: -14, dy: 0, phase: .changed) }
            + [Frame(t: 0.12, dx: 0, dy: 0, phase: .ended)]
        let (recovered, _) = run(settleNoise, model: scrollable)
        XCTAssertTrue(recovered.claimed, "18 pt early vertical drift followed by horizontal swipe recovers on scrollable list")
        XCTAssertEqual(recovered.outcome, .next)

        // 3. Real AppKit SidebarView scrollability, horizontalScrollElasticity, boundary pinning, and clamp.
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let workspace = try workspace
        let sidebar = browser.rootView.sidebar
        XCTAssertEqual(sidebar.scrollView.horizontalScrollElasticity, .none)

        // Non-overflowing list: 60° diagonal over scrollView claims and switches.
        for item in 0..<25 {
            _ = workspace.openTab(url: URL(string: "https://example.com/s\(item)"), in: spaces[0], load: false)
        }
        browser.reloadSidebar()
        window.layoutIfNeeded()
        let clip = sidebar.scrollView.contentView
        let docHeight = sidebar.scrollView.documentView?.frame.height ?? 0
        XCTAssertGreaterThan(docHeight, clip.bounds.height + 10, "list genuinely overflows")

        let scrollMid = sidebar.scrollView.convert(NSPoint(x: sidebar.scrollView.bounds.midX, y: sidebar.scrollView.bounds.midY), to: nil)

        // At top (origin.y == 0), scrolling UP (dy > 0) is pinned at top boundary -> claims 45° diagonal!
        clip.scroll(to: .zero)
        sidebar.scrollView.reflectScrolledClipView(clip)
        XCTAssertFalse(sidebar.canScrollVertically(deltaY: 8))
        XCTAssertTrue(sidebar.canScrollVertically(deltaY: -8))
        let topDiag = (0..<10).map { Frame(t: Double($0) / 120, dx: -12, dy: 12, phase: $0 == 0 ? .began : .changed) }
            + [Frame(t: 0.1, dx: 0, dy: 0, phase: .ended)]
        play(topDiag, at: scrollMid, in: window)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "At top boundary scrolling up, diagonal claims and switches")
        browser.switchToSpace(spaces[0].id)

        // Mid-list, scrolling DOWN (dy < 0) in sustained 45° diagonal stays the list's!
        clip.scroll(to: NSPoint(x: 0, y: 120))
        sidebar.scrollView.reflectScrolledClipView(clip)
        XCTAssertTrue(sidebar.canScrollVertically(deltaY: -12))
        let claimedBefore = browser.spaceSwipe.claimedEvents
        let midDiag = (0..<10).map { Frame(t: Double($0) / 120, dx: -12, dy: -12, phase: $0 == 0 ? .began : .changed) }
            + [Frame(t: 0.1, dx: 0, dy: 0, phase: .ended)]
        play(midDiag, at: scrollMid, in: window)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimedBefore, "Mid-list sustained 45° diagonal stays scroll")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // Mid-list, 18 pt early vertical settle noise followed by horizontal swipe recovers and clamps scroll origin!
        clip.scroll(to: NSPoint(x: 0, y: -12)) // simulate elastic overscroll before claim
        play(settleNoise, at: scrollMid, in: window)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Mid-list early settle noise recovers")
        XCTAssertGreaterThanOrEqual(clip.bounds.origin.y, 0, "scrollView origin clamped within valid bounds")
        XCTAssertEqual(clip.bounds.origin.x, 0, accuracy: 0.5)

        // At bottom boundary in Space 0, scrolling DOWN (dy < 0) is pinned -> claims 45° diagonal!
        browser.switchToSpace(spaces[0].id)
        let maxY = max(0, (sidebar.scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: maxY))
        sidebar.scrollView.reflectScrolledClipView(clip)
        XCTAssertFalse(sidebar.canScrollVertically(deltaY: -12))
        play(midDiag, at: scrollMid, in: window)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "At bottom boundary scrolling down, diagonal claims")

        // Outside scrollView (address pill): even with downward vertical drift on a scrollable Space, claims!
        browser.switchToSpace(spaces[0].id)
        clip.scroll(to: .zero)
        sidebar.scrollView.reflectScrolledClipView(clip)
        let pillPoint = sidebar.addressPill.convert(NSPoint(x: sidebar.addressPill.bounds.midX, y: sidebar.addressPill.bounds.midY), to: nil)
        play(midDiag, at: pillPoint, in: window)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Outside scrollView (address pill), diagonal always claims")
    }

    /// Stationary events are ignored (never dx=0 `.changed`), `.ended` gap (30-50 ms) does not dilute velocity,
    /// long rest (>= 0.12 s) resets velocity to 0, and threshold crossing emits haptic callback on state flip.
    func scenarioStationaryEndedGapVelocityAndThresholdHaptic() throws {
        // 1. Stationary NSEvent.Phase returns nil from SpaceSwipeTracker.sample(phase:...) and never maps to `.changed`.
        XCTAssertNil(SpaceSwipeTracker.sample(phase: .stationary, momentumPhase: [], dx: 0, dy: 0, time: 0),
                     ".stationary event must map to nil")
        XCTAssertNotNil(SpaceSwipeTracker.sample(phase: .changed, momentumPhase: [], dx: -2, dy: 0, time: 0))

        // 2. `.ended` 45 ms after last moving `.changed` preserves moving velocity (no dilution); 150 ms rest zeroes it.
        // 30 pt over 0.05 s = 600 pt/s -> 30 + 0.5*600 = 330 >= 137.5, even with 45 ms lag before `.ended`.
        var lagFrames: [Frame] = [
            Frame(t: 0.000, dx: -10, dy: 0, phase: .began),
            Frame(t: 0.025, dx: -10, dy: 0, phase: .changed),
            Frame(t: 0.050, dx: -10, dy: 0, phase: .changed),
            Frame(t: 0.095, dx: 0, dy: 0, phase: .ended), // 45 ms gap!
        ]
        let (lagResult, _) = run(lagFrames)
        XCTAssertEqual(lagResult.outcome, .next, "45 ms lift-off gap before .ended must not dilute velocity")
        XCTAssertGreaterThan(lagResult.finishes[0].releaseVelocity, 1.0)

        // Same travel with 150 ms stationary rest before `.ended` -> genuine rest -> velocity 0 -> cancelled.
        lagFrames[3].t = 0.200 // 150 ms >= 0.12 s rest
        let (restResult, _) = run(lagFrames)
        XCTAssertEqual(restResult.outcome, .cancelled, ">= 0.12 s rest before lift-off zeroes velocity")
        XCTAssertEqual(restResult.finishes[0].releaseVelocity, 0, accuracy: 0.001)

        // 3. Threshold crossing emits `thresholdCrossed` and `onThresholdCrossed` on state flip (and back when dragged back).
        let tracker = SpaceSwipeTracker()
        tracker.width = 252
        tracker.hasTarget = { _ in true }
        var hapticCount = 0
        tracker.onThresholdCrossed = { hapticCount += 1 }
        // Slow drag (~80 pt/s) across commit threshold (70.56 pt on 252 width), then back below.
        tracker.feed(SwipeSample(dx: -8, dy: 0, phase: .began, time: 0.0)) // 8 pt -> 8 + 0.5*200 = 108 < 137.5
        XCTAssertEqual(hapticCount, 0)
        var t = 0.05
        for _ in 0..<15 { // 8 + 15*4 = 68 pt at ~80 pt/s -> 68 + 40 = 108 < 137.5
            tracker.feed(SwipeSample(dx: -4, dy: 0, phase: .changed, time: t))
            t += 0.05
        }
        XCTAssertEqual(hapticCount, 0)
        tracker.feed(SwipeSample(dx: -4, dy: 0, phase: .changed, time: t)) // 72 pt >= 70.56 -> crosses!
        XCTAssertEqual(hapticCount, 1, "Crossing commit threshold fires haptic once")
        t += 0.05
        tracker.feed(SwipeSample(dx: -4, dy: 0, phase: .changed, time: t)) // 76 pt, still above -> no second fire
        XCTAssertEqual(hapticCount, 1)
        t += 0.05
        tracker.feed(SwipeSample(dx: 30, dy: 0, phase: .changed, time: t)) // dragged back to 46 pt -> flips false!
        XCTAssertEqual(hapticCount, 2, "Crossing back below threshold flips state")
        tracker.feed(SwipeSample(dx: 0, dy: 0, phase: .ended, time: t + 0.01))
        XCTAssertEqual(tracker.lastOutcome, .cancelled)
    }

    /// Zen non-phased mouse wheel & Ctrl+vertical wheel switching: 200 ms cooldown, wrap-around, natural scrolling,
    /// plain vertical wheel ignored, and start gate respected.
    func scenarioNonPhasedMouseWheelAndCtrlVerticalWheel() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let point = sidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        // 1. Plain vertical mouse wheel (no phases, no Control): must NOT switch Spaces.
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: -3, phase: 0, momentum: 0, continuous: false, t: 0.1, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .idle)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Plain vertical mouse wheel does not switch")

        // 2. Horizontal wheel -> animated Space switch, 200 ms cooldown blocks rapid repeat, > 200 ms switches again.
        _ = sendScrollEvent(at: point, in: window, dx: -3, dy: 0, phase: 0, momentum: 0, continuous: false, t: 1.0, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .settling, "Horizontal wheel starts animated slide")
        XCTAssertEqual(browser.spaceSlide.targetSpaceID, spaces[1].id)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Horizontal wheel switches forward")

        // Within 200 ms cooldown (+0.10 s): blocked!
        _ = sendScrollEvent(at: point, in: window, dx: -3, dy: 0, phase: 0, momentum: 0, continuous: false, t: 1.1, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .idle, "Cooldown blocks second wheel within 200 ms")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)

        // Past 200 ms (+0.25 s from 1.0 = 1.25 s): switches to Space 2!
        _ = sendScrollEvent(at: point, in: window, dx: -3, dy: 0, phase: 0, momentum: 0, continuous: false, t: 1.25, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "Wheel after 200 ms cooldown switches again")

        // Wrap forward with natural: false (positive deltaX = fingers left = next Space -> wraps to Space 0).
        _ = sendScrollEvent(at: point, in: window, dx: 3, dy: 0, phase: 0, momentum: 0, continuous: false, natural: false, t: 1.5, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Non-natural horizontal wheel wraps to first Space")

        // 3. Ctrl + vertical wheel: down (dy < 0) goes next, up (dy > 0) goes previous (wrapping to Space 2), respects cooldown.
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: -3, phase: 0, momentum: 0, continuous: false, flags: .maskControl, t: 2.0, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Ctrl+vertical scroll down goes next")
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 3, phase: 0, momentum: 0, continuous: false, flags: .maskControl, t: 2.1, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .idle, "Ctrl+vertical respects 200 ms cooldown")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 3, phase: 0, momentum: 0, continuous: false, flags: .maskControl, t: 2.25, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Ctrl+vertical scroll up goes previous")

        // 4. Over the page card or with an overlay open: wheel does NOT switch.
        let pagePt = pagePoint(browser)
        _ = sendScrollEvent(at: pagePt, in: window, dx: -3, dy: 0, phase: 0, momentum: 0, continuous: false, t: 3.0, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .idle)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Wheel over page card does not switch")
        browser.showProfileSwitcher()
        _ = sendScrollEvent(at: point, in: window, dx: -3, dy: 0, phase: 0, momentum: 0, continuous: false, t: 3.5, base: base)
        XCTAssertEqual(browser.spaceSlide.mode, .idle)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Wheel with overlay open does not switch")
        browser.dismissOverlay()
    }

    /// Lockout recovery & edge cases: stale `sidebar.press` cleared on `windowDidResignKey`/`performSwitch`/`reloadSidebar`,
    /// floating sidebar held during `.undecided`, missing-`.began` recovery from `.idle` vs page `.rejected`, and `SwipeLog`.
    func scenarioLockoutRecoveryAndLogging() async throws {
        SwipeLog.isEnabled = true
        defer { SwipeLog.isEnabled = false }

        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let root = browser.rootView
        let sidebar = root.sidebar
        let point = sidebarPoint(browser)

        // 1. Stale `sidebar.press` recovery on windowDidResignKey, performSwitch, and reloadSidebar.
        let row = try XCTUnwrap(sidebar.rows.first)
        let dummyMouse = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                          timestamp: 0, windowNumber: window.windowNumber,
                                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        sidebar.beginPress(row, event: dummyMouse)
        XCTAssertNotNil(sidebar.press)
        browser.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        XCTAssertNil(sidebar.press, "windowDidResignKey clears stale press")

        sidebar.beginPress(row, event: dummyMouse)
        browser.performSwitch(to: spaces[1].id)
        XCTAssertNil(sidebar.press, "performSwitch clears stale press")

        if let row2 = sidebar.rows.first {
            sidebar.beginPress(row2, event: dummyMouse)
            browser.reloadSidebar()
            XCTAssertNil(sidebar.press, "reloadSidebar clears stale non-dragging press")
        }
        browser.switchToSpace(spaces[0].id)

        // 2. Floating sidebar stays open during `.undecided` (before claim!).
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        root.setSidebarRevealed(true)
        window.layoutIfNeeded()
        let floatPt = sidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        _ = sendScrollEvent(at: floatPt, in: window, dx: -2, dy: 0, phase: 1, t: 0.0, base: base)
        XCTAssertTrue(browser.spaceSwipe.isUndecided)
        XCTAssertFalse(browser.spaceSwipe.isTracking)
        XCTAssertTrue(root.isSpaceSwipeActive(), "isSpaceSwipeActive includes .undecided")
        // Move pointer away while still .undecided -> hide timer fires after 0.35 s, but must hold sidebar!
        if let moveAway = NSEvent.mouseEvent(with: .mouseMoved, location: pagePoint(browser), modifierFlags: [],
                                             timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
            window.sendEvent(moveAway)
        }
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(root.isSidebarRevealed, "Floating sidebar stayed revealed while gesture was .undecided")
        _ = sendScrollEvent(at: floatPt, in: window, dx: -100, dy: 0, phase: 2, t: 0.46, base: base)
        _ = sendScrollEvent(at: floatPt, in: window, dx: 0, dy: 0, phase: 4, t: 0.47, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        root.setSidebarRevealed(false)
        root.setSidebarCollapsed(false, animated: false)
        window.layoutIfNeeded()
        browser.switchToSpace(spaces[0].id)

        // 3. Page-originated `.began` marks `.rejected` so `.changed` over sidebar is NEVER hijacked; missing `.began`
        // while `.idle` over the sidebar recovers cleanly and switches.
        let pagePt = pagePoint(browser)
        _ = sendScrollEvent(at: pagePt, in: window, dx: -4, dy: 0, phase: 1, t: 1.0, base: base)
        for i in 1...6 {
            _ = sendScrollEvent(at: point, in: window, dx: -20, dy: 0, phase: 2, t: 1.0 + Double(i) * 0.008, base: base)
        }
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "Page-originated gesture crossing sidebar is never hijacked")
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 0, phase: 4, t: 1.1, base: base)
        XCTAssertTrue(browser.spaceSwipe.isIdle)

        // Now `.began` was swallowed: first `.changed` arrives while `.idle` over the sidebar -> recovers!
        for i in 0..<8 {
            _ = sendScrollEvent(at: point, in: window, dx: -15, dy: 0, phase: 2, t: 2.0 + Double(i) * 0.008, base: base)
        }
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 0, phase: 4, t: 2.08, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Missing .began over sidebar recovers cleanly from .idle")
        assertClear(browser, "after recovery")
    }

    // MARK: Zen Parity Stream 2 (Damped ~1:3 preview, fixed 250 ms commit, spring-back cancel, haptic)

    /// Damped ~1:3 preview curve properties, lockstep sidebar & page card motion, reversal through zero,
    /// tighter single-Space rubber band, and zero root layout passes during drag and settle.
    func scenarioDampedPreviewCurveAndCardLockstep() throws {
        // 1. Pure curve checks: smooth, strictly monotonic, odd-symmetric, ~1:3 initial slope, asymptotic < 0.65.
        XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: 0, width: 252), 0)
        XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: .nan, width: 252), 0)
        XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: .infinity, width: 252), 0)
        let w: CGFloat = 252
        XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: 30, width: w) * w, 9.42, accuracy: 0.2, "30 pt -> ~9.4 pt (~1:3.2)")
        XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: 90, width: w) * w, 25.36, accuracy: 0.2, "90 pt -> ~25.4 pt (~1:3.5)")
        let at550 = SpaceSwipeModel.dampedPreviewProgress(travel: 550, width: w) * w
        XCTAssertGreaterThan(at550, 80, "550 pt matches Zen's ~87-100 pt damped strip shift")
        XCTAssertLessThan(at550, 105)
        XCTAssertLessThan(SpaceSwipeModel.dampedPreviewProgress(travel: 10_000, width: w), SpaceSwipeModel.previewMaxFraction,
                          "Asymptotically capped well below 1.0 even on 10,000 pt drags")
        var prev: CGFloat = 0
        for travel in stride(from: CGFloat(10), through: 2000, by: 25) {
            let p = SpaceSwipeModel.dampedPreviewProgress(travel: travel, width: w)
            XCTAssertGreaterThan(p, prev, "Strictly monotonic at \(travel)")
            XCTAssertLessThan(p, travel / w, "Strictly less than raw 1:1 at \(travel)")
            XCTAssertEqual(SpaceSwipeModel.dampedPreviewProgress(travel: -travel, width: w), -p, accuracy: 1e-9, "Odd symmetry")
            prev = p
        }

        // 2. Real window drag: sidebar and page card move in damped lockstep, reverse through zero, 0 root layouts.
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let root = browser.rootView
        let sidebar = root.sidebar
        let container = root.container
        let slide = browser.spaceSlide
        let width = sidebar.bounds.width
        let point = sidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var t = 0.0

        _ = sendScrollEvent(at: point, in: window, dx: -10, dy: 0, phase: 1, t: t, base: base)
        t += 0.008
        _ = sendScrollEvent(at: point, in: window, dx: -10, dy: 0, phase: 2, t: t, base: base)
        XCTAssertTrue(browser.spaceSwipe.isTracking)

        var layoutPasses = 0
        let existingLayoutHook = root.onLayoutPass
        root.onLayoutPass = { layoutPasses += 1; existingLayoutHook?() }

        for _ in 0..<10 {
            t += 0.008
            _ = sendScrollEvent(at: point, in: window, dx: -12, dy: 0, phase: 2, t: t, base: base)
        }
        XCTAssertEqual(layoutPasses, 0, "Zero root layout passes during damped drag")
        let dragTravel = browser.spaceSwipe.travel // 140 pt
        let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: dragTravel, width: width) * width
        XCTAssertEqual(-sidebar.swipeOffset, expectedShift, accuracy: 0.5)
        XCTAssertEqual(-container.spaceOutgoingOffset, expectedShift, accuracy: 1.0, "Card matches damped sidebar shift")
        XCTAssertLessThan(expectedShift, dragTravel * 0.35)

        // Reverse smoothly through zero toward previous Space.
        for _ in 0..<20 {
            t += 0.008
            _ = sendScrollEvent(at: point, in: window, dx: 12, dy: 0, phase: 2, t: t, base: base)
        }
        XCTAssertEqual(slide.targetSpaceID, spaces[2].id, "Reversed smoothly through zero to previous Space")
        let revShift = SpaceSwipeModel.dampedPreviewProgress(travel: browser.spaceSwipe.travel, width: width) * width
        XCTAssertEqual(-sidebar.swipeOffset, revShift, accuracy: 0.5)
        XCTAssertEqual(-container.spaceOutgoingOffset, revShift, accuracy: 1.0)

        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 0, phase: 4, t: t + 0.008, base: base)
        layoutPasses = 0
        for f in [0.25, 0.5, 0.75] as [CGFloat] { slide.advance(toFraction: f) }
        XCTAssertEqual(layoutPasses, 0, "Zero root layout passes during settle")
        slide.advance(toFraction: 1)
        assertClear(browser, "damped lockstep landed")

        // 3. Single-Space rubber band is strictly tighter than multi-Space damped preview.
        let singleWin = launch()
        let singleBrowser = try self.browser
        XCTAssertEqual(try workspace.spaces.count, 1)
        let sp = sidebarPoint(singleBrowser)
        _ = sendScrollEvent(at: sp, in: singleWin, dx: -20, dy: 0, phase: 1, t: 0.0, base: base)
        for i in 1...6 {
            _ = sendScrollEvent(at: sp, in: singleWin, dx: -20, dy: 0, phase: 2, t: Double(i) * 0.008, base: base)
        }
        let multiShift = SpaceSwipeModel.dampedPreviewProgress(travel: 140, width: width) * width
        XCTAssertLessThan(abs(singleBrowser.rootView.sidebar.swipeOffset), multiShift * 0.3,
                          "Single-Space rubber band is tightly resisted compared to multi-Space damped preview")
        _ = sendScrollEvent(at: sp, in: singleWin, dx: 0, dy: 0, phase: 4, t: 0.08, base: base)
        singleBrowser.spaceSlide.advance(toFraction: 1)
        assertClear(singleBrowser, "single-Space snapped back")
    }

    /// Fixed 0.25 s commit switch animation under normal motion, smooth spring-back on cancel, and instant under Reduce Motion.
    func scenarioFixed250msCommitAndCancelSpringBack() throws {
        XCTAssertEqual(SpaceSlideController.commitSwitchSeconds, 0.25, accuracy: 1e-9)
        XCTAssertEqual(SpaceSlideController.commitDuration(), 0.25, accuracy: 1e-9)

        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let slide = browser.spaceSlide
        let sidebar = browser.rootView.sidebar
        let container = browser.rootView.container
        let point = sidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        SpaceSlideController.animationOverride = nil
        SpaceSlideController.animatesUnderTests = true
        SpaceSlideController.holdsClock = true
        defer {
            SpaceSlideController.animatesUnderTests = false
            SpaceSlideController.holdsClock = false
        }

        // 1. Commit: fixed 0.25 s duration regardless of remaining distance.
        var t = 0.0
        _ = sendScrollEvent(at: point, in: window, dx: -15, dy: 0, phase: 1, t: t, base: base)
        for i in 1...6 {
            t = Double(i) * 0.01
            _ = sendScrollEvent(at: point, in: window, dx: -15, dy: 0, phase: 2, t: t, base: base)
        }
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 0, phase: 4, t: t + 0.01, base: base)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .next)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertEqual(slide.lastAnimationDuration, 0.25, accuracy: 1e-6, "Normal commit uses fixed 250 ms duration")
        let startOffset = -sidebar.swipeOffset
        let startCard = -container.spaceOutgoingOffset
        slide.advance(toFraction: 0.5)
        XCTAssertGreaterThan(-sidebar.swipeOffset, startOffset)
        XCTAssertGreaterThan(-container.spaceOutgoingOffset, startCard)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear(browser, "250 ms commit landed")

        // 2. Cancel: smooth spring-back to 0 using settleDuration (0.10...0.25 s).
        t = 1.0
        _ = sendScrollEvent(at: point, in: window, dx: -10, dy: 0, phase: 1, t: t, base: base)
        for _ in 1...3 {
            t += 0.05 // slow 40 pt total -> below 70.56 pt and slow -> cancels
            _ = sendScrollEvent(at: point, in: window, dx: -10, dy: 0, phase: 2, t: t, base: base)
        }
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 0, phase: 4, t: t + 0.20, base: base)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(slide.mode, .settling)
        XCTAssertGreaterThanOrEqual(slide.lastAnimationDuration, AereMotion.Timing.spaceSettleFloor - 1e-6)
        XCTAssertLessThanOrEqual(slide.lastAnimationDuration, 0.25 + 1e-6)
        let cancelStart = abs(sidebar.swipeOffset)
        slide.advance(toFraction: 0.5)
        XCTAssertLessThan(abs(sidebar.swipeOffset), cancelStart)
        XCTAssertGreaterThan(abs(sidebar.swipeOffset), 0)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear(browser, "smooth cancel spring-back landed at 0")

        // 3. Reduce Motion: instant even with animatesUnderTests = true.
        let rmWin = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (rmBrowser, rmSpaces) = try threeSpaces()
        let rmPoint = sidebarPoint(rmBrowser)
        let rmSlide = rmBrowser.spaceSlide
        _ = sendScrollEvent(at: rmPoint, in: rmWin, dx: -15, dy: 0, phase: 1, t: 0.0, base: base)
        for i in 1...6 {
            _ = sendScrollEvent(at: rmPoint, in: rmWin, dx: -15, dy: 0, phase: 2, t: Double(i) * 0.01, base: base)
        }
        _ = sendScrollEvent(at: rmPoint, in: rmWin, dx: 0, dy: 0, phase: 4, t: 0.07, base: base)
        XCTAssertEqual(rmSlide.mode, .idle, "Reduce Motion lands immediately")
        XCTAssertEqual(rmSlide.lastAnimationDuration, 0)
        XCTAssertEqual(rmSlide.instantCount, 1)
        XCTAssertEqual(rmBrowser.currentSpaceID, rmSpaces[1].id)
        assertClear(rmBrowser, "reduce motion instant commit")
    }

    /// Haptic callback fires once per commit-threshold crossing during a real window drag gesture alongside damped preview.
    func scenarioRealDragHapticThresholdCrossingOncePerCrossing() throws {
        let window = launch()
        let (browser, spaces) = try threeSpaces()
        let point = sidebarPoint(browser)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var haptics = 0
        browser.spaceSwipe.onThresholdCrossed = { haptics += 1 }
        defer { browser.spaceSwipe.onThresholdCrossed = nil }

        // Slow drag across commit threshold (70.56 pt on 252 width), stay above, drag back below, cross above again.
        var t = 0.0
        _ = sendScrollEvent(at: point, in: window, dx: -8, dy: 0, phase: 1, t: t, base: base)
        for _ in 0..<15 { // 68 pt total at 80 pt/s -> below threshold
            t += 0.05
            _ = sendScrollEvent(at: point, in: window, dx: -4, dy: 0, phase: 2, t: t, base: base)
        }
        XCTAssertEqual(haptics, 0)
        XCTAssertEqual(browser.spaceSwipe.thresholdCrossedCount, 0)
        // Cross above (72 pt) -> fires once, while preview remains damped.
        t += 0.05
        _ = sendScrollEvent(at: point, in: window, dx: -4, dy: 0, phase: 2, t: t, base: base)
        XCTAssertEqual(haptics, 1)
        XCTAssertEqual(browser.spaceSwipe.thresholdCrossedCount, 1)
        XCTAssertLessThan(-browser.rootView.sidebar.swipeOffset, 30, "Damped preview stays ~1:3 even past commit threshold")
        // Continue dragging further above -> does NOT re-fire.
        for _ in 0..<4 {
            t += 0.05
            _ = sendScrollEvent(at: point, in: window, dx: -6, dy: 0, phase: 2, t: t, base: base)
        }
        XCTAssertEqual(haptics, 1, "Does not fire continuously while above threshold")
        // Drag back below threshold -> fires once on reverse crossing.
        t += 0.05
        _ = sendScrollEvent(at: point, in: window, dx: 40, dy: 0, phase: 2, t: t, base: base) // 56 pt
        XCTAssertEqual(haptics, 2)
        // Cross above again -> fires once.
        t += 0.05
        _ = sendScrollEvent(at: point, in: window, dx: -24, dy: 0, phase: 2, t: t, base: base) // 80 pt
        XCTAssertEqual(haptics, 3)
        _ = sendScrollEvent(at: point, in: window, dx: 0, dy: 0, phase: 4, t: t + 0.01, base: base)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
    }
}
