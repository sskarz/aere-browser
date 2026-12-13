@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Ink Nudge, owner 2026-12-13) The two-finger back / forward swipe over the page card that Aere draws itself
/// (docs/features/history-swipe.md): the decision model fed recorded sample sequences (this file), and real phased
/// scroll events through `window.sendEvent` over real pages (`+Gestures`, `+Look`). What can't be driven in-process:
/// the real trackpad's gesture recognition and the system's "Swipe between pages" setting
/// (`HistorySwipeController.trackingEnabledOverride` stands in for it).
@MainActor
final class HistorySwipeE2ETests: AereE2ETestCase {
    /// Event clock of the gestures these tests stamp themselves.
    var clockBase = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    var clockTime = 0.0

    override func setUp() async throws {
        try await super.setUp()
        HistorySwipeController.trackingEnabledOverride = true
    }

    override func tearDownWithError() throws {
        HistorySwipeController.trackingEnabledOverride = nil
        HistorySwipeController.pageAnswerOverride = nil
        HistorySwipeController.pinnedOverride = nil
        HistorySwipeController.wheelVerdictOverride = nil
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        SwipeHooks.resetAll()
        try super.tearDownWithError()
    }

    // MARK: Model helpers

    /// A model with history both ways, the page free at both edges, 1000 pt wide (commit point 300 pt).
    private func model(back: Bool = true, forward: Bool = true, edge: HistorySwipeModel.EdgeAnswer = .free,
                       natural: Bool = true) -> HistorySwipeModel {
        var model = HistorySwipeModel()
        model.width = 1000
        model.naturalScrolling = natural
        model.canGo = { $0 == .back ? back : forward }
        model.edge = { _ in edge }
        return model
    }

    private func sample(_ dx: CGFloat, _ dy: CGFloat = 0, _ phase: SwipeSample.Phase, at time: TimeInterval) -> SwipeSample {
        SwipeSample(dx: dx, dy: dy, phase: phase, time: time)
    }

    /// Began + `steps` changes of `step`, `dt` apart; returns the last result.
    @discardableResult
    private func drag(_ model: inout HistorySwipeModel, step: CGFloat, steps: Int, dy: CGFloat = 0, dt: TimeInterval = 1.0 / 120,
                      start: TimeInterval = 100) -> [HistorySwipeModel.Result] {
        var results = [model.feed(sample(0, 0, .began, at: start))]
        for i in 1...steps { results.append(model.feed(sample(step, dy, .changed, at: start + Double(i) * dt))) }
        return results
    }

    // MARK: Claiming

    /// Held until 6 pt of travel decide it; claimed when horizontal, with history that way and a free edge.
    func testModelClaimsAHorizontalStartWithHistoryAndAFreeEdge() {
        var m = model()
        XCTAssertEqual(m.feed(sample(0, 0, .began, at: 1)).disposition, .hold, "a began with no travel is held")
        XCTAssertEqual(m.feed(sample(3, 0, .changed, at: 1.008)).disposition, .hold, "3 pt: still deciding")
        let claim = m.feed(sample(4, 0.5, .changed, at: 1.016))
        XCTAssertEqual(claim.disposition, .consume, "7 pt horizontal: the swipe's (held events dropped)")
        XCTAssertEqual(claim.claimed, .back, "fingers right = back")
        XCTAssertTrue(m.isTracking)
        XCTAssertEqual(m.travel, 7, accuracy: 1e-9, "the held travel counts")

        var f = model()
        _ = f.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(f.feed(sample(-8, 1, .changed, at: 1.008)).claimed, .forward, "fingers left = forward")
    }

    /// Vertical or diagonal starts, no history that way, a page that can scroll that way: the held events go back to the
    /// page in order (`replay`) and the rest of the gesture is the page's.
    func testModelGivesBackWhatIsNotASwipe() {
        var vertical = model()
        _ = vertical.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(vertical.feed(sample(1, 8, .changed, at: 1.01)).disposition, .replay)
        XCTAssertTrue(vertical.isRejected)
        XCTAssertEqual(vertical.feed(sample(40, 0, .changed, at: 1.02)).disposition, .pass, "a later sideways turn stays the page's")
        XCTAssertEqual(vertical.feed(sample(0, 0, .ended, at: 1.03)).disposition, .pass)

        var diagonal = model()
        _ = diagonal.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(diagonal.feed(sample(6, 4, .changed, at: 1.01)).disposition, .replay, "6:4 is not 1.8:1")

        var noBack = model(back: false)
        _ = noBack.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(noBack.feed(sample(10, 0, .changed, at: 1.01)).disposition, .replay, "nothing behind")
        var noForward = model(forward: false)
        _ = noForward.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(noForward.feed(sample(-10, 0, .changed, at: 1.01)).disposition, .replay, "nothing ahead")

        var blocked = model(edge: .blocked)
        _ = blocked.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(blocked.feed(sample(10, 0, .changed, at: 1.01)).disposition, .replay, "the page scrolls that way")

        var tiny = model()
        _ = tiny.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(tiny.feed(sample(2, 1, .changed, at: 1.01)).disposition, .hold)
        XCTAssertEqual(tiny.feed(sample(0, 0, .ended, at: 1.02)).disposition, .replay, "let go undecided: the page's tiny scroll")
        XCTAssertTrue(tiny.isIdle)
    }

    /// While the page hasn't answered, events are held; the answer (or 50 ms after the gesture began) decides.
    func testModelWaitsForThePageAtMostFiftyMilliseconds() {
        var answer = HistorySwipeModel.EdgeAnswer.pending
        var m = model()
        m.edge = { _ in answer }
        _ = m.feed(sample(0, 0, .began, at: 1))
        XCTAssertEqual(m.feed(sample(10, 0, .changed, at: 1.01)).disposition, .hold)
        XCTAssertTrue(m.isAwaitingPage)
        XCTAssertEqual(m.resolve(timedOut: false).disposition, .hold, "no answer yet: keep holding")
        XCTAssertEqual(m.feed(sample(10, 0, .changed, at: 1.02)).disposition, .hold)
        answer = .free
        let resolved = m.resolve(timedOut: false)
        XCTAssertEqual(resolved.disposition, .consume)
        XCTAssertEqual(resolved.claimed, .back)
        XCTAssertEqual(m.travel, 20, accuracy: 1e-9, "the travel held while waiting counts")

        answer = .pending
        var late = model()
        late.edge = { _ in answer }
        _ = late.feed(sample(0, 0, .began, at: 1))
        _ = late.feed(sample(10, 0, .changed, at: 1.01))
        XCTAssertEqual(late.feed(sample(10, 0, .changed, at: 1.051)).disposition, .replay, "51 ms after began: the page's")
        XCTAssertTrue(late.isRejected)

        var timer = model()
        timer.edge = { _ in .pending }
        _ = timer.feed(sample(0, 0, .began, at: 1))
        _ = timer.feed(sample(10, 0, .changed, at: 1.01))
        XCTAssertEqual(timer.resolve(timedOut: true).disposition, .replay, "the controller's timer gives it back")

        var said = model()
        said.edge = { _ in answer }
        answer = .pending
        _ = said.feed(sample(0, 0, .began, at: 1))
        _ = said.feed(sample(10, 0, .changed, at: 1.01))
        answer = .blocked
        XCTAssertEqual(said.resolve(timedOut: false).disposition, .replay, "the page can scroll that way")
    }

    /// The edge question is about the content's scrolling: with natural scrolling fingers right scroll the content
    /// left (toward its start), without it right. The direction stays the fingers' (right = back) either way.
    func testModelNaturalAndNonNaturalScrolling() {
        for natural in [true, false] {
            var asked: [Bool] = []
            var m = model(natural: natural)
            m.edge = { left in asked.append(left); return .free }
            _ = m.feed(sample(0, 0, .began, at: 1))
            XCTAssertEqual(m.feed(sample(10, 0, .changed, at: 1.01)).claimed, .back, "natural \(natural): fingers right = back")
            XCTAssertEqual(asked, [natural], "natural \(natural): content scrolls \(natural ? "left" : "right")")
            var f = model(natural: natural)
            asked = []
            f.edge = { left in asked.append(left); return .free }
            _ = f.feed(sample(0, 0, .began, at: 1))
            XCTAssertEqual(f.feed(sample(-10, 0, .changed, at: 1.01)).claimed, .forward)
            XCTAssertEqual(asked, [!natural])
        }
    }

    // MARK: Tracking and the commit point

    /// The page nudges 8 % of the travel, the progress reaches 1 at 30 % of the width; crossing it arms, crossing back
    /// un-arms; a slow release past it commits, before it cancels.
    func testModelNudgeProgressAndCommitByDistance() {
        var m = model()
        let results = drag(&m, step: 20, steps: 10, dt: 0.05)
        XCTAssertEqual(m.travel, 200, accuracy: 1e-9)
        XCTAssertEqual(m.nudge, 16, accuracy: 1e-9, "8 % of 200 pt")
        XCTAssertEqual(m.progress, 200.0 / 300, accuracy: 1e-9)
        XCTAssertNil(results.compactMap(\.armed).first, "slow and short of 300 pt: not armed")
        var armedAt: Int?
        for i in 1...6 {
            let r = m.feed(sample(20, 0, .changed, at: 100.5 + Double(i) * 0.05))
            if r.armed == true { armedAt = i }
        }
        XCTAssertEqual(armedAt, 5, "arms on the sample that reaches 300 pt")
        XCTAssertEqual(m.progress, 1)
        XCTAssertEqual(m.feed(sample(-30, 0, .changed, at: 100.85)).armed, false, "back under the point: un-armed")
        // Let go after a rest (no speed) at 290 pt: cancelled; the momentum is swallowed.
        let end = m.feed(sample(0, 0, .ended, at: 101.2))
        XCTAssertEqual(end.finish?.outcome, .cancelled)
        XCTAssertEqual(end.disposition, .consume)
        XCTAssertEqual(m.feed(sample(-5, 0, .momentum, at: 101.25)).disposition, .consume, "its momentum is swallowed")

        var far = model()
        drag(&far, step: 31, steps: 10, dt: 0.05)
        let commit = far.feed(sample(0, 0, .ended, at: 101))
        XCTAssertEqual(commit.finish?.outcome, .committed(.back), "310 pt, slow: commits")
        var forward = model()
        drag(&forward, step: -31, steps: 10, dt: 0.05)
        XCTAssertEqual(forward.feed(sample(0, 0, .ended, at: 101)).finish?.outcome, .committed(.forward))

        // Fingers going back past where they started: no negative nudge, no progress.
        var reversed = model()
        drag(&reversed, step: 10, steps: 1)
        _ = reversed.feed(sample(-60, 0, .changed, at: 100.1))
        XCTAssertEqual(reversed.nudge, 0)
        XCTAssertEqual(reversed.progress, 0)
    }

    /// A release faster than 500 pt/s toward the swipe commits after 12 pt; a twitch, a flick the other way, or a rest
    /// before letting go does not.
    func testModelCommitByFlickSpeed() {
        var flick = model()
        drag(&flick, step: 10, steps: 4, dt: 0.01)        // 40 pt in 40 ms = 1000 pt/s
        XCTAssertTrue(flick.isArmed, "a quick flick shows armed while it moves")
        XCTAssertEqual(flick.feed(sample(0, 0, .ended, at: 100.05)).finish?.outcome, .committed(.back))

        var twitch = model()
        drag(&twitch, step: 4, steps: 2, dt: 0.005)       // 8 pt, fast
        XCTAssertEqual(twitch.feed(sample(0, 0, .ended, at: 100.015)).finish?.outcome, .cancelled, "under 12 pt never navigates")

        var slow = model()
        drag(&slow, step: 5, steps: 8, dt: 0.02)          // 40 pt at 250 pt/s
        XCTAssertEqual(slow.feed(sample(0, 0, .ended, at: 100.17)).finish?.outcome, .cancelled)

        var rested = model()
        drag(&rested, step: 10, steps: 4, dt: 0.01)
        XCTAssertEqual(rested.feed(sample(0, 0, .ended, at: 100.2)).finish?.outcome, .cancelled, "a 160 ms rest: no speed left")

        var backtrack = model()
        drag(&backtrack, step: 20, steps: 4, dt: 0.05)    // 80 pt out, slowly
        _ = backtrack.feed(sample(-20, 0, .changed, at: 100.21))
        _ = backtrack.feed(sample(-20, 0, .changed, at: 100.22))
        XCTAssertLessThan(backtrack.speed(at: 100.23), HistorySwipeModel.flickSpeed)
        XCTAssertEqual(backtrack.feed(sample(0, 0, .ended, at: 100.23)).finish?.outcome, .cancelled, "pulled back: cancelled")

        var cancelled = model()
        drag(&cancelled, step: 40, steps: 10, dt: 0.01)
        XCTAssertEqual(cancelled.feed(sample(0, 0, .cancelled, at: 100.11)).finish?.outcome, .cancelled, "a cancelled gesture never navigates")
    }

    /// After a claimed gesture its momentum is swallowed (and only its own: not after 2 s, not after a rejected one).
    func testModelMomentumIsSwallowedOnlyAfterAClaimedGesture() {
        var m = model()
        drag(&m, step: 40, steps: 10, dt: 0.01)
        _ = m.feed(sample(0, 0, .ended, at: 100.11))
        XCTAssertTrue(m.isSwallowingMomentum)
        XCTAssertEqual(m.feed(sample(30, 0, .momentum, at: 100.2)).disposition, .consume)
        XCTAssertEqual(m.feed(sample(0, 0, .momentumEnded, at: 100.5)).disposition, .consume)
        XCTAssertFalse(m.isSwallowingMomentum)
        XCTAssertEqual(m.feed(sample(30, 0, .momentum, at: 100.6)).disposition, .pass, "after its end: the page's")

        var stale = model()
        drag(&stale, step: 40, steps: 10, dt: 0.01)
        _ = stale.feed(sample(0, 0, .ended, at: 100.11))
        XCTAssertEqual(stale.feed(sample(30, 0, .momentum, at: 103)).disposition, .pass, "a lost momentum end: 2 s later it is not ours")

        // A new gesture anywhere (a sidebar flick that never reaches the model) ends the swipe's momentum at once.
        var other = model()
        drag(&other, step: 40, steps: 10, dt: 0.01)
        _ = other.feed(sample(0, 0, .ended, at: 100.11))
        other.clearMomentum()
        XCTAssertEqual(other.feed(sample(30, 0, .momentum, at: 100.3)).disposition, .pass, "the new gesture's momentum")

        var rejected = model()
        _ = rejected.feed(sample(0, 0, .began, at: 1))
        _ = rejected.feed(sample(0, 10, .changed, at: 1.01))
        _ = rejected.feed(sample(0, 0, .ended, at: 1.02))
        XCTAssertEqual(rejected.feed(sample(0, 10, .momentum, at: 1.05)).disposition, .pass, "a page scroll keeps its momentum")
    }

    /// Esc / a tab switch mid-swipe: nothing navigates and the rest of the gesture is swallowed; a gesture whose end
    /// never came is cancelled when the next one begins.
    func testModelAbandonAndALostEnd() {
        var m = model()
        drag(&m, step: 40, steps: 10, dt: 0.01)
        XCTAssertTrue(m.isArmed)
        XCTAssertEqual(m.abandon()?.outcome, .cancelled, "abandoned past the commit point still cancels")
        XCTAssertTrue(m.isAbandoned)
        XCTAssertEqual(m.feed(sample(40, 0, .changed, at: 100.2)).disposition, .consume, "the rest is swallowed")
        let end = m.feed(sample(0, 0, .ended, at: 100.3))
        XCTAssertEqual(end.disposition, .consume)
        XCTAssertNil(end.finish, "nothing to finish twice")
        XCTAssertTrue(m.isIdle)
        XCTAssertNil(m.abandon(), "nothing to abandon")
        XCTAssertFalse(m.isAbandoned, "an idle model stays idle")

        var lost = model()
        drag(&lost, step: 40, steps: 10, dt: 0.01)
        let next = lost.feed(sample(0, 0, .began, at: 101))
        XCTAssertEqual(next.finish?.outcome, .cancelled, "a lost end never navigates")
        XCTAssertTrue(lost.isUndecided, "the new gesture starts deciding")

        var rejected = model()
        rejected.reject()
        XCTAssertEqual(rejected.feed(sample(40, 0, .changed, at: 1)).disposition, .pass)
        XCTAssertFalse(rejected.ownsGesture)
    }
}
