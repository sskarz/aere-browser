//
//  HistorySwipeModel.swift
//  Aere Browser
//
//  (Ink Nudge, owner 2026-12-13) The two-finger back / forward swipe over the page card, drawn by Aere instead of
//  WebKit's built-in swipe (docs/features/history-swipe.md). Three layers, mirroring the Space swipe:
//
//  • `HistorySwipeModel` (this file) is the pure decision model: fed `SwipeSample`s, it says whether a sample is the
//    swipe's, held back while it decides, or the page's; how far the page nudges and the badge has come; when the
//    swipe is armed (past the commit point); and, when the fingers lift, whether to go back / forward.
//  • `HistorySwipeController` turns real scroll-wheel events into samples, asks the page whether it can scroll that
//    way (WebKit's pinned state + a script in Aere's isolated world), holds the events while it waits, and drives the
//    look (page nudge, ink arrow badge, outgoing-page snapshot) and the navigation.
//  • `HistorySwipeBadgeView` draws the badge.
//
//  The rules (the owner's Ink Nudge spec):
//    • Only a phased trackpad gesture that starts over a page, goes horizontal first (|x| >= 1.8 |y| after 6 pt), has
//      history that way (fingers right = back, left = forward, whatever the scrolling direction setting) and whose page
//      can't scroll that way (the main frame is pinned at that edge and nothing under the pointer scrolls sideways).
//      Anything else is handed back to the page untouched (held events are replayed in order).
//    • Once claimed, the gesture and its momentum are the swipe's. The page nudges 8 % of the fingers' travel, the
//      badge comes in as travel goes 0 → the commit point.
//    • Commit when travel >= 30 % of the page's width, or the release speed toward the swipe is > 500 pt/s (after at
//      least 12 pt, so a twitch never navigates).
//

import AppKit
import Foundation

/// Which way a history swipe goes. Fingers moving right go back, as in Safari.
enum HistorySwipeDirection: Equatable {
    case back, forward

    /// +1 when the fingers move right for this direction (back), -1 when they move left (forward).
    var fingerSign: CGFloat { self == .back ? 1 : -1 }
}

struct HistorySwipeModel {
    /// Whether the page lets a swipe have the gesture: it can't scroll that way (`free`), it can (`blocked`), or the
    /// page hasn't answered yet (`pending`).
    enum EdgeAnswer: Equatable { case free, blocked, pending }

    /// What the controller does with the event that was fed.
    enum Disposition: Equatable {
        /// The page's: send it on.
        case pass
        /// Undecided: hold it back (the page must not see it yet).
        case hold
        /// The swipe's: swallow it, and drop any held events (they were the swipe's too).
        case consume
        /// Not a swipe after all: replay the held events to the page, then this one.
        case replay
    }

    enum Outcome: Equatable {
        case committed(HistorySwipeDirection)
        case cancelled
    }

    struct Finish: Equatable {
        var outcome: Outcome
        /// Finger travel toward the swipe's direction at the end (points, >= 0).
        var travel: CGFloat
        /// Finger speed toward the swipe's direction at the end (points per second).
        var speed: CGFloat
    }

    struct Result: Equatable {
        var disposition = Disposition.pass
        /// Set on the sample (or resolve) that claims the gesture.
        var claimed: HistorySwipeDirection?
        /// 0…1: how far toward the commit point the fingers are (nil = unchanged).
        var progress: CGFloat?
        /// The page's offset in points, in the fingers' direction (positive = right; nil = unchanged).
        var nudge: CGFloat?
        /// Set when the swipe arms (true) or un-arms (false).
        var armed: Bool?
        /// A claimed gesture ended (let go, cancelled, or lost because a new one began).
        var finish: Finish?
    }

    // MARK: Constants (the owner's spec)

    /// The page follows this fraction of the fingers' travel.
    static let nudgeFactor: CGFloat = 0.08
    /// Letting go past this fraction of the page's width commits at any speed.
    static let commitFraction: CGFloat = 0.30
    /// A release faster than this toward the swipe (points per second) commits.
    static let flickSpeed: CGFloat = 500
    /// A flick needs at least this much travel (points).
    static let minimumFlickTravel: CGFloat = 12
    /// Travel (|x| + |y|, points) before the gesture's direction is decided.
    static let decisionDistance: CGFloat = 6
    /// Horizontal wins when |x| >= this × |y|.
    static let horizontalBias: CGFloat = 1.8
    /// Longest the gesture waits for the page's answer after it began (seconds).
    static let probeTimeout: TimeInterval = 0.05
    /// Release speed window (as the Space swipe).
    static let velocityWindow: TimeInterval = 0.12
    static let minimumSpan: TimeInterval = 0.04
    /// Momentum events later than this after the gesture's end are not its own.
    static let momentumLifetime: TimeInterval = 2.0

    // MARK: Inputs

    /// The page's (or Split View pane's) width.
    var width: CGFloat = 800
    /// Natural scrolling for the gesture (`isDirectionInvertedFromDevice`): with it, fingers right scroll the content
    /// left (toward its start); without it, right.
    var naturalScrolling = true
    /// Whether the tab has history that way.
    var canGo: (HistorySwipeDirection) -> Bool = { _ in false }
    /// Whether the page lets the swipe have a gesture that would scroll its content left (true) / right (false).
    var edge: (_ contentScrollsLeft: Bool) -> EdgeAnswer = { _ in .free }

    // MARK: State

    private enum Phase: Equatable {
        case idle
        case undecided(x: CGFloat, y: CGFloat, began: TimeInterval)
        case awaiting(HistorySwipeDirection, x: CGFloat, y: CGFloat, deadline: TimeInterval)
        case tracking(HistorySwipeDirection)
        /// The page's for the rest of the gesture.
        case rejected
        /// Cancelled from outside (Esc, a tab switch): the rest of the gesture is swallowed, nothing navigates.
        case abandoned
    }

    private var phase = Phase.idle
    /// Finger travel since the claim (positive = right).
    private var accumulated: CGFloat = 0
    /// Recent moves: when, how far, and when the sample before it came (the span a move covers).
    private var recent: [(time: TimeInterval, dx: CGFloat, since: TimeInterval)] = []
    private var lastSampleTime: TimeInterval = 0
    private var armed = false
    private var momentumUntil: TimeInterval?

    var isIdle: Bool { phase == .idle }
    var isUndecided: Bool { if case .undecided = phase { return true } else { return false } }
    var isAwaitingPage: Bool { if case .awaiting = phase { return true } else { return false } }
    var isTracking: Bool { if case .tracking = phase { return true } else { return false } }
    var isRejected: Bool { phase == .rejected }
    var isAbandoned: Bool { phase == .abandoned }
    /// Holding, tracking or swallowing the rest of a gesture: its next events come here first.
    var ownsGesture: Bool { isUndecided || isAwaitingPage || isTracking || isAbandoned }
    var isSwallowingMomentum: Bool { momentumUntil != nil }
    /// While waiting for the page: when the wait ends (`began` + `probeTimeout`, event time).
    var awaitingDeadline: TimeInterval? { if case .awaiting(_, _, _, let deadline) = phase { return deadline } else { return nil } }
    var isArmed: Bool { armed }
    var direction: HistorySwipeDirection? { if case .tracking(let d) = phase { return d } else { return nil } }
    var phaseName: String {
        switch phase {
        case .idle: return "idle"
        case .undecided: return "undecided"
        case .awaiting: return "awaiting"
        case .tracking: return "tracking"
        case .rejected: return "rejected"
        case .abandoned: return "abandoned"
        }
    }

    /// Travel toward the swipe's direction (points; negative when the fingers went back past where they started).
    var travel: CGFloat { direction.map { accumulated * $0.fingerSign } ?? 0 }
    var commitDistance: CGFloat { max(1, width) * Self.commitFraction }
    var progress: CGFloat { min(1, max(0, travel / commitDistance)) }
    var nudge: CGFloat { direction.map { $0.fingerSign * Self.nudgeFactor * max(0, travel) } ?? 0 }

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
            result.disposition = .consume
            return result

        case .began:
            // A claimed gesture whose end never came ends now, without navigating.
            if isTracking { result.finish = finish(cancelled: true, at: sample.time) }
            momentumUntil = nil
            reset(to: .undecided(x: 0, y: 0, began: sample.time))
            lastSampleTime = sample.time
            return decide(sample, into: result)

        case .changed:
            defer { lastSampleTime = sample.time }
            switch phase {
            case .undecided: return decide(sample, into: result)
            case .awaiting(let direction, let x, let y, let deadline):
                phase = .awaiting(direction, x: x + sample.dx, y: y + sample.dy, deadline: deadline)
                return settle(at: sample.time, timedOut: sample.time >= deadline, into: result)
            case .tracking:
                accumulate(sample)
                result.disposition = .consume
                report(at: sample.time, into: &result)
                return result
            case .abandoned:
                result.disposition = .consume
                return result
            case .idle, .rejected:
                return result
            }

        case .ended, .cancelled:
            switch phase {
            case .tracking:
                if sample.dx != 0 { accumulate(sample) }
                lastSampleTime = sample.time
                result.disposition = .consume
                result.finish = finish(cancelled: sample.phase == .cancelled, at: sample.time)
            case .undecided, .awaiting:
                // Let go before anything was decided: it was a tiny scroll, the page's.
                result.disposition = .replay
                reset(to: .idle)
            case .abandoned:
                result.disposition = .consume
                reset(to: .idle)
                momentumUntil = sample.time + Self.momentumLifetime
            case .idle, .rejected:
                reset(to: .idle)
            }
            return result
        }
    }

    /// The page answered (or the wait ran out, `timedOut`) while the gesture waits: claim it or give it back. The
    /// held events are the controller's to drop (`consume`) or replay (`replay`); nothing new was fed.
    mutating func resolve(timedOut: Bool) -> Result {
        guard isAwaitingPage else { return Result(disposition: .hold) }
        return settle(at: nil, timedOut: timedOut, into: Result())
    }

    /// A new gesture began somewhere: the last swipe's momentum is over.
    mutating func clearMomentum() { momentumUntil = nil }

    /// The page card's gesture is not a swipe's (it began somewhere a swipe may not start): its events pass.

    mutating func reject() {
        momentumUntil = nil
        reset(to: .rejected)
    }

    /// Ends whatever the swipe holds from outside (Esc, a tab switch, an overlay): nothing navigates, and the rest of
    /// a gesture the fingers still hold is swallowed (it would scroll the page under them).
    mutating func abandon() -> Finish? {
        guard ownsGesture else { return nil }
        let finished = isTracking ? finish(cancelled: true, at: nil) : nil
        reset(to: .abandoned)
        return finished
    }

    // MARK: Deciding

    private mutating func decide(_ sample: SwipeSample, into result: Result) -> Result {
        var result = result
        guard case .undecided(let x0, let y0, let began) = phase else { return result }
        let x = x0 + sample.dx, y = y0 + sample.dy
        phase = .undecided(x: x, y: y, began: began)
        guard abs(x) + abs(y) >= Self.decisionDistance else {
            // A `.began` with no travel yet, or a few points of jitter: wait for the next event.
            result.disposition = .hold
            return result
        }
        guard abs(x) >= Self.horizontalBias * abs(y) else { return rejectHeld(into: result) }
        let direction: HistorySwipeDirection = x > 0 ? .back : .forward
        guard canGo(direction) else { return rejectHeld(into: result) }
        phase = .awaiting(direction, x: x, y: y, deadline: began + Self.probeTimeout)
        return settle(at: sample.time, timedOut: sample.time >= began + Self.probeTimeout, into: result)
    }

    /// In `.awaiting`: asks the page (again) and claims, gives back or keeps holding.
    private mutating func settle(at time: TimeInterval?, timedOut: Bool, into result: Result) -> Result {
        var result = result
        guard case .awaiting(let direction, let x, _, let deadline) = phase else { return result }
        let fingersRight = direction == .back
        switch edge(fingersRight == naturalScrolling) {
        case .free:
            phase = .tracking(direction)
            accumulated = x
            recent = []
            // The travel held so far covers the time since the gesture began.
            if let time { recent.append((time, x, deadline - Self.probeTimeout)) }
            armed = false
            result.disposition = .consume
            result.claimed = direction
            report(at: time, into: &result)
            SwipeLog.write("history claimed \(direction) x=\(String(format: "%.1f", x))")
            return result
        case .blocked:
            return rejectHeld(into: result)
        case .pending:
            if timedOut {
                SwipeLog.write("history: the page did not answer in time")
                return rejectHeld(into: result)
            }
            result.disposition = .hold
            return result
        }
    }

    private mutating func rejectHeld(into result: Result) -> Result {
        var result = result
        reset(to: .rejected)
        result.disposition = .replay
        return result
    }

    private mutating func reset(to next: Phase) {
        phase = next
        accumulated = 0
        recent = []
        armed = false
    }

    // MARK: Tracking

    private mutating func accumulate(_ sample: SwipeSample) {
        accumulated += sample.dx
        if sample.dx != 0 { recent.append((sample.time, sample.dx, lastSampleTime)) }
        recent.removeAll { sample.time - $0.time > Self.velocityWindow }
    }

    /// Finger speed toward the swipe's direction (points per second) at `end`; 0 after a rest of a velocity window.
    func speed(at end: TimeInterval?) -> CGFloat {
        guard let direction, let lastMove = recent.last?.time else { return 0 }
        if let end, end - lastMove >= Self.velocityWindow { return 0 }
        let inside = recent.filter { lastMove - $0.time <= Self.velocityWindow }
        guard let oldest = inside.first else { return 0 }
        // The span runs from the sample before the oldest move: one 20 pt move 50 ms after the last is 400 pt/s.
        let value = inside.reduce(0) { $0 + $1.dx } / CGFloat(max(Self.minimumSpan, lastMove - oldest.since))
        return value.isFinite ? value * direction.fingerSign : 0
    }

    /// Past the commit point: far enough, or quick enough toward the swipe.
    func wouldCommit(at time: TimeInterval?) -> Bool {
        let t = travel
        if t >= commitDistance { return true }
        return t >= Self.minimumFlickTravel && speed(at: time) > Self.flickSpeed
    }

    private mutating func report(at time: TimeInterval?, into result: inout Result) {
        result.progress = progress
        result.nudge = nudge
        let now = wouldCommit(at: time)
        if now != armed {
            armed = now
            result.armed = now
        }
    }

    private mutating func finish(cancelled: Bool, at end: TimeInterval?) -> Finish {
        let direction = self.direction ?? .back
        let commits = !cancelled && wouldCommit(at: end)
        let finished = Finish(outcome: commits ? .committed(direction) : .cancelled, travel: max(0, travel),
                              speed: speed(at: end))
        SwipeLog.write("history finish \(finished.outcome) travel=\(String(format: "%.1f", finished.travel)) speed=\(String(format: "%.0f", finished.speed))")
        reset(to: .idle)
        if let end { momentumUntil = end + Self.momentumLifetime }
        return finished
    }
}
