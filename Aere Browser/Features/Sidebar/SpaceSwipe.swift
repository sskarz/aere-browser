//
//  SpaceSwipe.swift
//  Aere Browser
//
//  Arc's / Zen's two-finger swipe between Spaces, over the sidebar / outer edge only (over the page the same gesture
//  stays WebKit's back / forward). Two layers (docs/features/zen-space-swipe.md):
//
//  • `SpaceSwipeModel` is the pure decision model: it is fed (dx, dy, phase, momentum, time) samples and says whether a
//    sample is the swipe's, how far the contents have moved (progress) and, when the fingers lift, whether to switch.
//    It knows nothing about AppKit, so tests feed it recorded trackpad-shaped sequences.
//  • `SpaceSwipeTracker` turns real scroll-wheel events into samples (the window hands it every scroll-wheel event
//    before the view under the pointer sees it, `BrowserWindow.pointerEventInterceptor`) and drives
//    `SpaceSlideController` from the model's answers.
//
//  The rules follow Zen / Gecko's `SwipeTracker` (its constants are named below), not AppKit's `trackSwipeEvent`:
//    • Over non-scrollable regions (header, outerEdge, edgeStrip, outside the tab list's scroll view, or when the
//      list does not overflow or is pinned at a vertical boundary in the gesture's direction), vertical drift never
//      rejects a swipe. Over a scrollable tab list, a widened recent-window direction check lets early settle drift
//      recover while sustained vertical scrolling stays the list's.
//    • Once claimed, the gesture's events (and its momentum) are swallowed. The sidebar and page card follow Zen's
//      damped ~1:3 preview curve (smooth, monotonic, asymptotically bounded well below one sidebar width).
//    • Letting go switches when `travel + 0.5 × speed >= 137.5 pt` (Zen: gesture amount + velocity contribution 0.5 >=
//      0.25 of 550 pt), or after `commitFraction` of the width (never more than 90 pt) whatever the speed. No
//      lift-off retreatSpeed abort (matching Zen's `SwipeTracker-cpp.patch`).
//    • Threshold-crossing emits a haptic feedback event when `computeSwipeSuccess` changes state during tracking.
//    • With no Space that way (single-Space windows), the preview applies tighter `rubberBand` resistance on top of
//      the damped curve and nothing switches.
//
//  Fingers moving left go to the next Space, as in Arc. (M13a QA, #203) That is the fingers' direction, whatever
//  the scrolling direction setting: with natural scrolling (`isDirectionInvertedFromDevice`) scrollingDeltaX follows
//  the fingers, without it the delta runs against them.
//

import AppKit
import Foundation
import SwiftUI

/// Opt-in diagnostic logger for Space swipe & mouse-wheel switching (`AERE_LOG_SWIPE=1`). Zero overhead when off.
enum SwipeLog {
    static var isEnabled: Bool = ProcessInfo.processInfo.environment["AERE_LOG_SWIPE"] == "1"

    @inline(__always)
    static func write(_ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        fputs("[AERE_SWIPE] \(message())\n", stderr)
    }
}

/// One scroll-wheel event, reduced to what the swipe needs. `dx` / `dy` are in the fingers' direction (negative
/// dx = fingers moving left) in points (line deltas already scaled).
struct SwipeSample: Equatable {
    enum Phase: Equatable {
        case began, changed, ended, cancelled
        /// The decaying tail macOS adds after the fingers lifted.
        case momentum, momentumEnded
    }
    var dx: CGFloat
    var dy: CGFloat
    var phase: Phase
    var time: TimeInterval
}

struct SpaceSwipeModel {
    enum Outcome: Equatable {
        case next, previous, cancelled
    }

    struct Finish: Equatable {
        var outcome: Outcome
        /// The displayed progress at the end (-1…1, rubber-banded when no Space is that way).
        var releaseProgress: CGFloat
        /// Progress per second at the end (positive = toward the next Space).
        var releaseVelocity: CGFloat
    }

    struct Result: Equatable {
        /// The sample belongs to the swipe: the view under the pointer must not see it.
        var consumed = false
        /// The displayed progress to show (nil = unchanged).
        var progress: CGFloat?
        /// A claimed gesture ended with this sample (or a lost one ended because a new one began).
        var finish: Finish?
        /// Set on the sample that claims the gesture: the direction it is going (+1 next, -1 previous).
        var claimedDirection: Int?
        /// True when `computeSwipeSuccess` flips state during tracking (Gecko `SwipeTracker.cpp:146-152`).
        var thresholdCrossed = false
    }

    // MARK: Constants (Zen / Gecko where noted)

    /// Gecko `widget.swipe.pixel-size` on macOS: finger travel of a whole gesture amount of 1.0.
    static let gestureSize: CGFloat = 550
    /// Zen `ZenSpacesSwipe.SUCCESS_THRESHOLD`: gesture amount (travel / `gestureSize`) that switches.
    static let successThreshold: CGFloat = 0.25
    /// Zen `ZenSpacesSwipe.SUCCESS_VELOCITY_CONTRIBUTION`: how much of the release speed (in amounts per second) counts.
    static let velocityContribution: CGFloat = 0.5
    /// Tiny noise guard for speed-based flicks (points) so real quick flicks (< 20 pt) still commit per Zen's rule.
    static let minimumTravel: CGFloat = 5

    /// Fast horizontal claim (matching Zen's immediate claim on cleanly horizontal trackpad starts, ≤ ~18°):
    /// avoids handing small initial horizontal deltas (1–7 pt) to `NSScrollView`, which otherwise swallows the
    /// remainder of the gesture in AppKit's internal scroll tracking loop.
    static let fastHorizontalDistance: CGFloat = 3
    static let fastHorizontalBias: CGFloat = 3.0
    /// Horizontal claim for wider diagonal starts over a scrollable list (about 41°).
    static let decisionDistance: CGFloat = 8
    static let horizontalBias: CGFloat = 1.15
    /// Vertical claim (left to the list for good when scrollable): snappy enough for real vertical scrolls while still
    /// allowing 12–20 pt early settle drift to recover into a horizontal swipe.
    static let verticalDistance: CGFloat = 24
    static let verticalBias: CGFloat = 2
    /// Budget for an undecided gesture over a scrollable list before permanent rejection.
    static let decisionBudget: CGFloat = 40
    /// Recent-window span used so early vertical drift followed by horizontal motion recovers cleanly.
    static let recentWindowTravel: CGFloat = 24
    static let recentWindowTime: TimeInterval = 0.12
    /// Max gap (seconds) for treating a repeated `.began` without an intervening `.mayBegin` as continuation.
    static let repeatedBeganWindow: TimeInterval = 0.25

    /// The fraction of the width (0…1) past which letting go switches at any speed, but never more than
    /// `maxCommitDistance` points of finger travel (28 % of a 500 pt sidebar would be 140 pt, #470).
    static let commitFraction: CGFloat = 0.28
    static let maxCommitDistance: CGFloat = 90
    /// The speed at release is measured over this window before the last move (seconds), over at least `minimumSpan`.
    static let velocityWindow: TimeInterval = 0.12
    static let minimumSpan: TimeInterval = 0.04
    /// Momentum events later than this after the gesture's end are not its (a lost momentum end).
    static let momentumLifetime: TimeInterval = 2.0
    /// With no Space that way the preview applies this extra resistance on top of the damped curve.
    static let rubberBand: CGFloat = 0.25
    /// Maximum sidebar-width fraction asymptotically approached by `dampedPreviewProgress(travel:width:)`.
    static let previewMaxFraction: CGFloat = 0.65

    // MARK: State

    private enum Phase {
        case idle
        case undecided(x: CGFloat, y: CGFloat)
        case tracking
        case rejected
    }

    /// The width a full swipe covers (the sidebar's).
    var width: CGFloat = SidebarView.defaultWidth
    /// Whether there is a Space before (-1) / after (+1) the current one.
    var hasTarget: (Int) -> Bool = { _ in false }
    /// Whether the gesture's start view can scroll vertically in the sample's `dy` direction.
    var canScrollVertically: (CGFloat) -> Bool = { _ in true }

    private var phase = Phase.idle
    /// Finger travel since the gesture began (negative = fingers moved left).
    private var accumulated: CGFloat = 0
    private var recent: [(time: TimeInterval, dx: CGFloat)] = []
    private var undecidedRecent: [(time: TimeInterval, dx: CGFloat, dy: CGFloat)] = []
    private var lastCrossedThreshold = false
    private var sawMayBegin = false
    private var lastTime: TimeInterval = 0
    private var momentumUntil: TimeInterval?

    var isIdle: Bool { if case .idle = phase { return true } else { return false } }
    var isUndecided: Bool { if case .undecided = phase { return true } else { return false } }
    var isTracking: Bool { if case .tracking = phase { return true } else { return false } }
    var isActive: Bool { isUndecided || isTracking }
    var isRejected: Bool { if case .rejected = phase { return true } else { return false } }
    var isSwallowingMomentum: Bool { momentumUntil != nil }
    var lastSampleTime: TimeInterval { lastTime }
    var hasSeenMayBegin: Bool { sawMayBegin }
    var phaseName: String {
        switch phase {
        case .idle: return "idle"
        case .undecided: return "undecided"
        case .tracking: return "tracking"
        case .rejected: return "rejected"
        }
    }

    mutating func noteMayBegin() {
        sawMayBegin = true
    }

    /// The signed progress for the current gesture (positive = next Space).
    var progress: CGFloat { min(1, max(-1, -accumulated / max(1, width))) }

    /// (Round 3 QA) The fingers' travel in points, not clamped to the sidebar's width (positive = toward the next Space):
    /// the page card follows it for as long as the fingers go.
    var travel: CGFloat { -accumulated }

    /// Zen's damped ~1:3 drag preview curve (`ZenSpacesSwipe.mjs:212-224` `deltaMultiplier = 100` + `forceMultiplier`):
    /// initial slope ~1/3 of finger travel, smooth, strictly monotonic, reversible through zero, and asymptotically
    /// capped strictly below `previewMaxFraction` (< 1.0) even on huge drags.
    static func dampedPreviewProgress(travel: CGFloat, width: CGFloat) -> CGFloat {
        guard travel.isFinite, travel != 0 else { return 0 }
        let w = max(1, width.isFinite ? width : 1)
        let sign: CGFloat = travel > 0 ? 1 : -1
        let rawShift = abs(travel) / 3.0
        let maxShift = w * previewMaxFraction
        let dampedFraction = previewMaxFraction / (1.0 + maxShift / rawShift)
        return dampedFraction.isFinite ? sign * dampedFraction : 0
    }

    /// The progress shown: Zen's damped ~1:3 preview when a Space waits that way, tighter rubber-band resistance
    /// when none does (single-Space window).
    var displayProgress: CGFloat {
        let t = travel
        guard t != 0 else { return 0 }
        let damped = Self.dampedPreviewProgress(travel: t, width: width)
        return hasTarget(t > 0 ? 1 : -1) ? damped : damped * Self.rubberBand
    }

    /// The distance (as a fraction of the width) past which letting go switches at any speed.
    var commitProgress: CGFloat { min(Self.commitFraction, Self.maxCommitDistance / max(1, width)) }

    // MARK: Feeding

    mutating func feed(_ sample: SwipeSample) -> Result {
        var result = Result()
        switch sample.phase {
        case .momentum, .momentumEnded:
            guard let until = momentumUntil, sample.time <= until else {
                momentumUntil = nil
                return result
            }
            if sample.phase == .momentumEnded { momentumUntil = nil }
            result.consumed = true
            return result

        case .began:
            let isRepeatedUndecided = isUndecided && !sawMayBegin
                && sample.time >= lastTime
                && (sample.time - lastTime) < Self.repeatedBeganWindow
            sawMayBegin = false
            if isRepeatedUndecided {
                lastTime = sample.time
                return decide(sample, into: result)
            }
            // (M13a QA, #205) A claimed gesture whose end never came ends now, without switching.
            if isTracking { result.finish = finish(cancelled: true, at: lastTime) }
            momentumUntil = nil
            phase = .undecided(x: 0, y: 0)
            accumulated = 0
            recent = []
            undecidedRecent = []
            lastCrossedThreshold = false
            lastTime = sample.time
            return decide(sample, into: result)

        case .changed:
            lastTime = sample.time
            switch phase {
            case .undecided: return decide(sample, into: result)
            case .tracking:
                accumulate(sample)
                result.consumed = true
                result.progress = displayProgress
                updateThresholdCrossed(at: sample.time, into: &result)
                return result
            case .rejected, .idle: return result
            }

        case .ended, .cancelled:
            lastTime = sample.time
            guard case .tracking = phase else {
                phase = .idle
                undecidedRecent = []
                return result
            }
            // Do not append zero-delta `.ended` to `recent`, avoiding gap dilution on 30-50 ms lift-off lag.
            if sample.dx != 0 { accumulate(sample) }
            result.consumed = true
            result.finish = finish(cancelled: sample.phase == .cancelled, at: sample.time)
            return result
        }
    }

    /// (M13a QA, #204) The Space changed under a swipe in progress (a click on a dot, a command, an overlay): the swipe ends
    /// without switching, and the rest of its gesture stays rejected until `.ended`/`.cancelled`.
    mutating func cancelIfTracking() -> Finish? {
        guard isTracking || isUndecided else { return nil }
        return abandon(becoming: .rejected)
    }

    /// Marks the current gesture as rejected (e.g. `.began` over the page card) so later `.changed` events from
    /// the same gesture see `.rejected` and are never hijacked if the fingers cross the sidebar.
    mutating func rejectGesture() -> Finish? { abandon(becoming: .rejected) }

    /// Resets back to `.idle`. A swipe in progress is cancelled.
    mutating func reset() -> Finish? { abandon(becoming: .idle) }

    /// Ends a swipe in progress without switching (its momentum isn't swallowed) and clears the gesture.
    private mutating func abandon(becoming next: Phase) -> Finish? {
        momentumUntil = nil
        var finished: Finish?
        if isTracking { finished = finish(cancelled: true, at: lastTime, swallowMomentum: false) }
        phase = next
        accumulated = 0
        recent = []
        undecidedRecent = []
        lastCrossedThreshold = false
        return finished
    }

    // MARK: Deciding

    private mutating func decide(_ sample: SwipeSample, into result: Result) -> Result {
        var result = result
        guard case .undecided(let x, let y) = phase else { return result }
        let total = (x: x + sample.dx, y: y + sample.dy)
        if sample.dx != 0 { recent.append((sample.time, sample.dx)) }
        recent.removeAll { sample.time - $0.time > Self.velocityWindow }
        undecidedRecent.append((sample.time, sample.dx, sample.dy))
        while undecidedRecent.count > 1 {
            let head = undecidedRecent[0]
            let restTravel = undecidedRecent.dropFirst().reduce(CGFloat(0)) { $0 + abs($1.dx) + abs($1.dy) }
            if sample.time - head.time > Self.recentWindowTime || restTravel >= Self.recentWindowTravel {
                undecidedRecent.removeFirst()
            } else {
                break
            }
        }

        let ax = abs(total.x), ay = abs(total.y)
        let effectiveY = total.y != 0 ? total.y : sample.dy
        let scrollable = canScrollVertically(effectiveY)

        let rx = undecidedRecent.reduce(CGFloat(0)) { $0 + $1.dx }
        let ry = undecidedRecent.reduce(CGFloat(0)) { $0 + $1.dy }
        let arx = abs(rx), ary = abs(ry)

        let fastHorizontal = (ax >= Self.fastHorizontalDistance && ax >= Self.fastHorizontalBias * ay)
            || (arx >= Self.fastHorizontalDistance && arx >= Self.fastHorizontalBias * ary)
        let shouldClaim: Bool
        if fastHorizontal {
            shouldClaim = true
        } else if !scrollable {
            // Non-scrollable regions never reject for vertical motion; claim on meaningful horizontal travel (including
            // 45-65° diagonals / wrist-arcs and horizontal swipes after early vertical settle noise), while ignoring
            // near-pure vertical scrolls with sub-pixel horizontal jitter (e.g. dx=0.5, dy=-8).
            let cumulativeEnough = ax >= Self.fastHorizontalDistance && ax >= 0.45 * ay
            let recentEnough = arx >= Self.fastHorizontalDistance && arx >= 0.45 * ary
            shouldClaim = cumulativeEnough || recentEnough
        } else {
            let cumulativeHorizontal = ax >= Self.decisionDistance && ax >= Self.horizontalBias * ay
            let recentHorizontal = arx >= Self.decisionDistance && arx >= Self.horizontalBias * ary
            shouldClaim = cumulativeHorizontal || recentHorizontal
        }

        if shouldClaim {
            phase = .tracking
            accumulated = total.x
            undecidedRecent = []
            result.consumed = true
            result.progress = displayProgress
            result.claimedDirection = progress > 0 ? 1 : -1
            updateThresholdCrossed(at: sample.time, into: &result)
            SwipeLog.write("model claimed dir=\(result.claimedDirection ?? 0) scrollable=\(scrollable) total=(\(String(format: "%.1f", total.x)),\(String(format: "%.1f", total.y))) recent=(\(String(format: "%.1f", rx)),\(String(format: "%.1f", ry)))")
            return result
        }

        if scrollable && ((ay >= Self.verticalDistance && ay > Self.verticalBias * ax && ary > Self.verticalBias * arx)
                          || max(ax, ay) >= Self.decisionBudget) {
            phase = .rejected
            recent = []
            undecidedRecent = []
            SwipeLog.write("model rejected total=(\(String(format: "%.1f", total.x)),\(String(format: "%.1f", total.y))) recent=(\(String(format: "%.1f", rx)),\(String(format: "%.1f", ry)))")
            return result
        }

        phase = .undecided(x: total.x, y: total.y)
        return result
    }

    private mutating func accumulate(_ sample: SwipeSample) {
        accumulated += sample.dx
        if sample.dx != 0 { recent.append((sample.time, sample.dx)) }
        recent.removeAll { sample.time - $0.time > Self.velocityWindow }
    }

    private func velocity(endingAt end: TimeInterval, window: TimeInterval) -> CGFloat {
        // A genuine stationary rest (>= 0.12 s before lift-off) yields zero velocity; a short 30-50 ms lag
        // between the last moving sample and `.ended` preserves the moving samples' velocity.
        guard let lastMove = recent.last?.time, end - lastMove < Self.velocityWindow else { return 0 }
        let inside = recent.filter { lastMove - $0.time <= window }
        guard let oldest = inside.first else { return 0 }
        let value = inside.reduce(0) { $0 + $1.dx } / CGFloat(max(Self.minimumSpan, lastMove - oldest.time))
        return value.isFinite ? value : 0
    }

    private func computeSwipeSuccess(at time: TimeInterval) -> Bool {
        let p = progress
        guard p != 0 else { return false }
        let direction = p > 0 ? 1 : -1
        guard hasTarget(direction) else { return false }
        let travel = abs(accumulated)
        let far = abs(p) >= commitProgress
        let fingerVelocity = velocity(endingAt: time, window: Self.velocityWindow)
        let speedToward = direction > 0 ? -fingerVelocity : fingerVelocity
        let amount = travel / Self.gestureSize + Self.velocityContribution * speedToward / Self.gestureSize
        let fast = travel >= Self.minimumTravel && amount >= Self.successThreshold
        return far || fast
    }

    private mutating func updateThresholdCrossed(at time: TimeInterval, into result: inout Result) {
        let computed = computeSwipeSuccess(at: time)
        if computed != lastCrossedThreshold {
            lastCrossedThreshold = computed
            result.thresholdCrossed = true
        }
    }

    private mutating func finish(cancelled: Bool, at end: TimeInterval, swallowMomentum: Bool = true) -> Finish {
        let p = progress
        let fingerVelocity = velocity(endingAt: end, window: Self.velocityWindow)
        var outcome = Outcome.cancelled
        if !cancelled, p != 0, computeSwipeSuccess(at: end) {
            outcome = p > 0 ? .next : .previous
        }
        SwipeLog.write("model finish outcome=\(outcome) cancelled=\(cancelled) travel=\(String(format: "%.1f", abs(accumulated))) vel=\(String(format: "%.1f", fingerVelocity))")
        let finished = Finish(outcome: outcome, releaseProgress: displayProgress,
                              releaseVelocity: -fingerVelocity / max(1, width))
        phase = .idle
        accumulated = 0
        recent = []
        undecidedRecent = []
        lastCrossedThreshold = false
        if swallowMomentum { momentumUntil = end + Self.momentumLifetime }
        return finished
    }
}

@MainActor
final class SpaceSwipeTracker {
    typealias Outcome = SpaceSwipeModel.Outcome

    /// Factor for imprecise (line) deltas (#471).
    static let lineDeltaScale: CGFloat = 10
    /// Cooldown between non-phased mouse-wheel Space switches (Zen `ZenSpaceManager.mjs:674`).
    static let wheelCooldown: TimeInterval = 0.2
    static let commitFraction = SpaceSwipeModel.commitFraction
    static let maxCommitDistance = SpaceSwipeModel.maxCommitDistance

    private var model = SpaceSwipeModel()

    /// The width a full swipe covers (the sidebar's).
    var width: CGFloat {
        get { model.width }
        set { model.width = newValue }
    }
    /// Whether there is a Space before (-1) / after (+1) the current one.
    var hasTarget: (Int) -> Bool = { _ in false } {
        didSet { model.hasTarget = hasTarget }
    }
    /// Whether the gesture's start view can scroll vertically in the sample's `dy` direction.
    var canScrollVertically: (CGFloat) -> Bool = { _ in true } {
        didSet { model.canScrollVertically = canScrollVertically }
    }
    /// Called while tracking with the displayed progress (-1…1; positive = next Space).
    var onProgress: ((CGFloat) -> Void)?
    /// Called once when a claimed gesture ends.
    var onFinish: ((Outcome) -> Void)?
    /// Called once when a gesture is claimed as a swipe, with the direction it goes (+1 next, -1 previous): before
    /// the first `onProgress`, so a listener can start preparing the Space that is coming (the slide's preview).
    var onClaim: ((Int) -> Void)?
    /// Called when the swipe crosses the commit threshold (or crosses back below it) during tracking.
    var onThresholdCrossed: (() -> Void)?

    /// Events swallowed (tests and diagnostics).
    private(set) var claimedEvents = 0
    private(set) var thresholdCrossedCount = 0
    private(set) var lastOutcome: Outcome?
    /// Timestamp of the last non-phased mouse-wheel Space switch (for `wheelCooldown`).
    var lastWheelSwitchTime: TimeInterval?
    /// What the fingers left at the end of the last claimed gesture: the displayed progress (-1…1, rubber-banded when
    /// no Space is that way) and the velocity in progress per second (positive = toward the next Space).
    private(set) var releaseProgress: CGFloat = 0
    private(set) var releaseVelocity: CGFloat = 0

    var isIdle: Bool { model.isIdle }
    var isUndecided: Bool { model.isUndecided }
    var isTracking: Bool { model.isTracking }
    var isActive: Bool { model.isActive }
    var isRejected: Bool { model.isRejected }
    var phaseName: String { model.phaseName }
    var lastSampleTime: TimeInterval { model.lastSampleTime }
    var hasSeenMayBegin: Bool { model.hasSeenMayBegin }
    var progress: CGFloat { model.progress }
    /// The fingers' travel in points (positive = toward the next Space), beyond the sidebar's width too.
    var travel: CGFloat { model.travel }
    var displayProgress: CGFloat { model.displayProgress }
    var commitProgress: CGFloat { model.commitProgress }

    /// Events held back from `NSScrollView` while the gesture's direction is `.undecided`, so AppKit's scroll view
    /// cannot enter its internal tracking loop and steal subsequent `.changed`/`.ended` events before we decide.
    private var bufferedUndecidedEvents: [NSEvent] = []

    func noteMayBegin() {
        model.noteMayBegin()
    }

    func isRepeatedUndecidedBegan(at time: TimeInterval) -> Bool {
        model.isUndecided && !model.hasSeenMayBegin
            && time >= model.lastSampleTime
            && (time - model.lastSampleTime) < SpaceSwipeModel.repeatedBeganWindow
    }

    func bufferUndecidedEvent(_ event: NSEvent) {
        bufferedUndecidedEvents.append(event)
    }

    func clearBufferedUndecidedEvents() {
        bufferedUndecidedEvents.removeAll()
    }

    func drainBufferedUndecidedEvents() -> [NSEvent] {
        guard !bufferedUndecidedEvents.isEmpty else { return [] }
        let events = bufferedUndecidedEvents
        bufferedUndecidedEvents.removeAll()
        return events
    }

    /// (M13a QA, #203) Horizontal movement in the fingers' direction (negative = fingers moving left).
    static func fingerDeltaX(_ event: NSEvent) -> CGFloat {
        let delta = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        // (#471) A phased device without precise deltas counts lines, not points.
        return event.hasPreciseScrollingDeltas ? delta : delta * lineDeltaScale
    }

    private static func fingerDeltaY(_ event: NSEvent) -> CGFloat {
        event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * lineDeltaScale
    }

    /// The sample for a scroll-wheel event; nil for events that are never a swipe's (a plain wheel, `mayBegin`, `.stationary`).
    static func sample(for event: NSEvent) -> SwipeSample? {
        guard event.type == .scrollWheel else { return nil }
        return sample(phase: event.phase, momentumPhase: event.momentumPhase,
                      dx: fingerDeltaX(event), dy: fingerDeltaY(event), time: event.timestamp)
    }

    static func sample(phase gesture: NSEvent.Phase, momentumPhase: NSEvent.Phase,
                       dx: CGFloat, dy: CGFloat, time: TimeInterval) -> SwipeSample? {
        if !momentumPhase.isEmpty {
            let ended = momentumPhase.contains(.ended) || momentumPhase.contains(.cancelled)
            return SwipeSample(dx: dx, dy: dy, phase: ended ? .momentumEnded : .momentum, time: time)
        }
        // A plain wheel (no phases) or `mayBegin` is never a Space swipe.
        if gesture.isEmpty || gesture.contains(.mayBegin) { return nil }
        let phase: SwipeSample.Phase
        if gesture.contains(.began) { phase = .began }
        else if gesture.contains(.cancelled) { phase = .cancelled }
        else if gesture.contains(.ended) { phase = .ended }
        else if gesture.contains(.stationary) { return nil }
        else { phase = .changed }
        return SwipeSample(dx: dx, dy: dy, phase: phase, time: time)
    }

    /// (M13a QA, #204) The Space changed under a swipe in progress (a click on a dot, a command): the swipe ends
    /// without switching, and the rest of its gesture is left alone.
    func cancelIfTracking() {
        clearBufferedUndecidedEvents()
        if let finished = model.cancelIfTracking() { complete(finished) }
    }

    /// A gesture began somewhere else (over the page): reject it so its `.changed` events are never hijacked.
    func rejectGesture() {
        clearBufferedUndecidedEvents()
        if let finished = model.rejectGesture() { complete(finished) }
    }

    /// Resets back to `.idle`. A swipe in progress is cancelled.
    func reset() {
        clearBufferedUndecidedEvents()
        if let finished = model.reset() { complete(finished) }
    }

    /// Recovers a gesture whose `.began` event was swallowed (e.g. by a menu or window activation), treating the
    /// `.changed` event as the start of a new undecided gesture.
    func recoverChangedWithoutBegan(_ event: NSEvent) -> Bool {
        guard var sample = Self.sample(for: event) else { return false }
        sample.phase = .began
        return feed(sample)
    }

    /// Offers one scroll-wheel event. Returns true if the swipe used it (the view under the pointer must not).
    func handle(_ event: NSEvent) -> Bool {
        guard let sample = Self.sample(for: event) else { return false }
        return feed(sample)
    }

    /// Offers one sample (tests feed recorded sequences straight in). True = the swipe used it.
    @discardableResult
    func feed(_ sample: SwipeSample) -> Bool {
        let result = model.feed(sample)
        if let finished = result.finish { complete(finished) }
        if let direction = result.claimedDirection { onClaim?(direction) }
        if result.thresholdCrossed {
            thresholdCrossedCount += 1
            if !AereLaunchOptions.current.isXCTestHost {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            onThresholdCrossed?()
        }
        if let progress = result.progress { onProgress?(progress) }
        if result.consumed { claimedEvents += 1 }
        // The ending sample is reported after its own progress would be: the gesture is over, so only the outcome.
        return result.consumed
    }

    private func complete(_ finished: SpaceSwipeModel.Finish) {
        releaseProgress = finished.releaseProgress
        releaseVelocity = finished.releaseVelocity
        lastOutcome = finished.outcome
        onFinish?(finished.outcome)
    }
}
