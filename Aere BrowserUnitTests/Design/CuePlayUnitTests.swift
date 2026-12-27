@testable import Aere_Browser
import CoreGraphics
import Foundation
import XCTest

/// (docs/features/cue-mascot.md) What Cue does, on a clock of its own: `CuePlay` is numbers only, and the same on the Mac and the iPhone.
@MainActor
final class CuePlayUnitTests: AereUnitTestCase {
    private let edge: CGFloat = 190, scale: CGFloat = 0.9, up: CGFloat = 54
    private var touches = 0
    private var outs: [Bool] = []

    private func cue(_ mood: CuePlay.Mood = .rests, face: CueFace = .init(), motion: CuePlay.Motion = .full) -> CuePlay {
        let play = CuePlay()
        play.motion = { motion }
        play.seat = { [edge, scale, up] in
            .init(foot: CGPoint(x: 100, y: edge - up + CueArt.size.height * scale), edge: edge, sides: 0...300, scale: scale, up: up)
        }
        play.field = { CGRect(x: 0, y: 0, width: 300, height: 260) }
        play.random = { ($0.lowerBound + $0.upperBound) / 2 }
        play.onTouch = { [weak self] in self?.touches += 1 }
        play.onOut = { [weak self] in self?.outs.append($0) }
        play.mood = mood
        play.face = face
        play.body.settle()
        return play
    }

    private func run(_ play: CuePlay, _ seconds: TimeInterval, each: (Int) -> Void = { _ in }) {
        for frame in 0..<Int(seconds * 60) {
            each(frame)
            play.step(1 / 60)
        }
    }

    /// The clock has to stop: he costs nothing while he stands still.
    private func rests(_ play: CuePlay, within seconds: TimeInterval = 9, _ message: String = "", line: UInt = #line) {
        var time = 0.0
        while !play.isStill, time < seconds {
            play.step(1 / 60)
            time += 1 / 60
        }
        XCTAssertTrue(play.isStill, "\(message) still moves", line: line)
        XCTAssertEqual(play.state, .sits, message, line: line)
        XCTAssertEqual(play.body[.tilt], play.face.tilt, accuracy: 0.01, message, line: line)
        XCTAssertEqual(play.body[.bend], play.face.bend, accuracy: 0.01, message, line: line)
        XCTAssertEqual(play.body[.squash], 1, accuracy: 0.01, message, line: line)
        XCTAssertEqual(play.body[.turn], 0, accuracy: 0.001, message, line: line)
        XCTAssertEqual(play.body.eyes, play.face.eyes, message, line: line)
        XCTAssertEqual(play.offset.y, 0, accuracy: 0.01, message, line: line)
        XCTAssertNil(play.fingers, message, line: line)
    }

    private let acts: [CuePlay.Act] = [
        .tapped(1), .tapped(2), .tapped(3), .tapped(4), .tapped(5), .startled, .glances, .points, .cheersUp, .mumbles, .springs(0.2), .springs(1),
        .comesUp(wasUnder: false), .comesUp(wasUnder: true), .lands(isDizzy: false), .lands(isDizzy: true), .reels, .isStroked, .hello, .fidgets(0),
        .fidgets(1), .fidgets(2), .knocks, .dozes, .turnsPage, .sees, .agrees, .refuses, .finishes(isBig: false), .finishes(isBig: true), .fails, .stops,
        .isBack, .isFilled, .swallows, .wonders,
    ]

    func testEveryActEndsWhereItBegan() {
        for act in acts {
            let play = cue(face: .init(eyes: .happy, tilt: 3, bend: 0.1, isStamped: true))
            var wokeUp = 0
            play.onWake = { wokeUp += 1 }
            XCTAssertTrue(play.perform(act), "\(act)")
            XCTAssertGreaterThan(wokeUp, 0, "\(act): the clock has to run")
            rests(play, "\(act)")
            XCTAssertEqual(play.body[.stamp], 1, accuracy: 0.01, "\(act)")
            if act != .tapped(4) { XCTAssertEqual(play.offset.x, 0, accuracy: 0.01, "\(act)") }
        }
    }

    func testReduceMotionIsOnePoseForAMoment() {
        for act in acts {
            let play = cue(motion: .fades)
            var fades = 0
            play.onFade = { fades += 1 }
            XCTAssertTrue(play.perform(act), "\(act)")
            let stand = play.body[.tilt]
            run(play, 0.5)
            XCTAssertEqual(play.body[.tilt], stand, "\(act) moves")
            XCTAssertEqual(play.offset, .zero, "\(act) moves")
            XCTAssertTrue(play.flecks.isEmpty, "\(act)")
            rests(play, within: 2, "\(act)")
            XCTAssertEqual(fades, 2, "\(act): there and back")
        }
    }

    func testReduceMotionHeldDownHeStandsStill() {
        let play = cue(motion: .fades)
        play.down(at: CGPoint(x: 100, y: 170))
        run(play, 1)
        let stand = play.body[.tilt]
        run(play, 0.1) { _ in XCTAssertEqual(play.body[.tilt], stand) }
        play.up()
        rests(play)
    }

    func testNobodySeesHim() {
        let play = cue(motion: .none)
        XCTAssertFalse(play.perform(.hello))
        play.down(at: CGPoint(x: 100, y: 150))
        XCTAssertEqual(play.state, .sits)
        play.face = .init(eyes: .sad, tilt: 4, bend: 0.3)
        XCTAssertTrue(play.isStill, "it is there at once")
        XCTAssertEqual(play.body[.tilt], 4)
    }

    func testWhatIsNewGoesBeforeAFidgetButNotBeforeAnAnswer() {
        let play = cue()
        play.perform(.fidgets(1))
        play.face = .init(tilt: 3, mark: .bang)
        XCTAssertNil(play.act)
        play.perform(.refuses)
        play.face = .init(tilt: -1)
        XCTAssertEqual(play.act, .refuses, "he shakes his head to the end")
        rests(play)
        XCTAssertEqual(play.body[.mark], 0, accuracy: 0.01)
    }

    // MARK: A finger on him

    private func tap(_ play: CuePlay, at point: CGPoint = CGPoint(x: 100, y: 150)) {
        play.down(at: point)
        run(play, 0.08)
        play.up()
    }

    func testTapsGoOnFromOneToTheNext() {
        let play = cue()
        for count in 1...5 {
            tap(play)
            XCTAssertEqual(play.act, .tapped(count))
            run(play, 0.3)
        }
        rests(play)
        run(play, 2)
        tap(play)
        XCTAssertEqual(play.act, .tapped(1), "a while later he begins again")
        XCTAssertGreaterThan(touches, 5)
    }

    func testATapMeansWhatGoesOn() {
        for (mood, act) in [(.sleeps, .startled), (.works, .glances), (.asks, .points), (.isStuck, .cheersUp), (.isAway, .mumbles)] as [(CuePlay.Mood, CuePlay.Act)] {
            let play = cue(mood)
            // (Touched, he is awake at once.)
            play.onTouch = { [weak play] in if play?.mood == .sleeps { play?.mood = .rests } }
            tap(play)
            XCTAssertEqual(play.act, act)
            rests(play, "\(act)")
        }
    }

    func testHeldDownHeSpringsUp() {
        let play = cue()
        play.down(at: CGPoint(x: 100, y: 150))
        run(play, 1.5)
        XCTAssertLessThan(play.body[.squash], 0.6)
        play.up()
        guard case .springs(let force) = play.act else { return XCTFail("\(String(describing: play.act))") }
        XCTAssertEqual(force, 1, accuracy: 0.05)
        rests(play)
    }

    func testPulledOutAndLetGoHeSailsBackAndStaysThere() throws {
        let play = cue()
        play.down(at: CGPoint(x: 100, y: 150))
        run(play, 1.2) { play.moved(to: CGPoint(x: 100 + min(90, CGFloat($0) * 2), y: 150 - min(100, CGFloat($0) * 2))) }
        XCTAssertEqual(play.state, .held)
        XCTAssertEqual(outs, [true])
        XCTAssertNil(play.fingers)
        play.up()
        XCTAssertEqual(play.state, .sails)
        rests(play)
        XCTAssertEqual(outs, [true, false])
        XCTAssertGreaterThan(play.offset.x, 20, "where he came down")
        play.goHome()
        rests(play)
        XCTAssertEqual(play.offset, .zero)
    }

    func testThrownHeStaysOnThePageAndComesBackDizzy() {
        let play = cue()
        play.down(at: CGPoint(x: 100, y: 150))
        run(play, 0.6) { play.moved(to: CGPoint(x: 100, y: 150 - CGFloat($0) * 3)) }
        run(play, 0.1) { play.moved(to: CGPoint(x: 100 + CGFloat($0) * 26, y: 45 - CGFloat($0) * 8)) }
        play.up()
        XCTAssertEqual(play.state, .flies)
        var wasDizzy = false
        run(play, 8) { _ in
            XCTAssertTrue((-1...301).contains(play.foot.x), "\(play.foot)")
            wasDizzy = wasDizzy || play.body.eyes == .dizzy
        }
        XCTAssertTrue(wasDizzy)
        rests(play)
        XCTAssertTrue((-100...200).contains(play.offset.x))
    }

    func testUnderALowCeilingHeComesDownToo() {
        for isThrown in [false, true] {
            let play = cue()
            play.field = { [edge] in CGRect(x: 0, y: edge - 40, width: 300, height: 100) }
            play.down(at: CGPoint(x: 100, y: 150))
            run(play, 0.6) { play.moved(to: CGPoint(x: 100, y: 150 - CGFloat($0) * 3)) }
            run(play, 0.1) { play.moved(to: CGPoint(x: 100 + (isThrown ? CGFloat($0) * 26 : 0), y: 45)) }
            play.up()
            XCTAssertEqual(play.state, isThrown ? .flies : .sails)
            rests(play)
        }
    }

    func testBesideAShortEdgeHeBouncesOnceMoreAndLandsOnIt() {
        for way in [CGFloat(-1), 1] {
            let play = cue()
            play.seat = { [edge, scale, up] in
                .init(foot: CGPoint(x: 150, y: edge - up + CueArt.size.height * scale), edge: edge, sides: 90...210, scale: scale, up: up)
            }
            play.down(at: CGPoint(x: 150, y: 150))
            run(play, 0.6) { play.moved(to: CGPoint(x: 150, y: 150 - CGFloat($0) * 3)) }
            run(play, 0.1) { play.moved(to: CGPoint(x: 150 + way * CGFloat($0) * 26, y: 45 + CGFloat($0) * 8)) }
            play.up()
            var last = play.foot.x
            run(play, 8) { _ in if play.isOut { last = play.foot.x } }
            XCTAssertEqual(play.state, .sits)
            XCTAssertTrue((100...200).contains(last), "down at \(last)")
            rests(play)
        }
    }

    func testCaughtInTheAir() {
        let play = cue()
        play.down(at: CGPoint(x: 100, y: 150))
        run(play, 0.8) { play.moved(to: CGPoint(x: 100, y: 150 - min(120, CGFloat($0) * 3))) }
        play.up()
        run(play, 0.1)
        XCTAssertTrue(play.isOut)
        let middle = CGPoint(x: play.foot.x, y: play.foot.y - 45)
        XCTAssertTrue(play.isOn(middle))
        play.down(at: middle)
        XCTAssertEqual(play.state, .held)
        play.recall()
        XCTAssertTrue(play.isStill)
        XCTAssertEqual(play.offset, .zero)
        XCTAssertEqual(outs.last, false)
    }

    func testPushedUnderTheEdgeHeLooksWhetherYouAreStillThere() {
        let play = cue()
        play.down(at: CGPoint(x: 100, y: 150))
        run(play, 0.5) { play.moved(to: CGPoint(x: 100, y: 150 + min(70, CGFloat($0) * 4))) }
        XCTAssertGreaterThan(play.offset.y, 40)
        play.up()
        XCTAssertEqual(play.act, .comesUp(wasUnder: true))
        rests(play)
    }

    func testStrokedAndCircled() {
        let play = cue()
        run(play, 1) { play.pointer(at: CGPoint(x: 100 + 30 * CGFloat(sin(Double($0) / 5)), y: 150), time: Double($0) / 60) }
        XCTAssertEqual(play.act, .isStroked)
        play.pointer(at: nil, time: 1)
        rests(play)
        run(play, 2) {
            let angle = Double($0) / 110 * 6.6 * .pi
            play.pointer(at: CGPoint(x: 100 + 70 * CGFloat(cos(angle)), y: 140 + 60 * CGFloat(sin(angle))), time: 10 + Double($0) / 60)
        }
        XCTAssertEqual(play.act, .reels)
        play.pointer(at: nil, time: 12)
        rests(play)
        let busy = cue(.asks, face: .init(tilt: 3, mark: .bang))
        run(busy, 1) { busy.pointer(at: CGPoint(x: 100 + 30 * CGFloat(sin(Double($0) / 5)), y: 150), time: Double($0) / 60) }
        XCTAssertNil(busy.act, "not while he asks something")
    }

    // MARK: His body

    func testABentCardStaysAsLongAsItIs() {
        let body = CueBody()
        body.set(.tilt, to: 0)
        for bend in [CGFloat(-0.8), 0, 0.4, 0.8] {
            body.set(.bend, to: bend)
            let stand = body.stand, side = (0...40).map { stand(0, CueArt.size.height * CGFloat($0) / 40) }
            let length = zip(side, side.dropFirst()).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
            XCTAssertEqual(length, CueArt.size.height, accuracy: 0.5)
            XCTAssertEqual(side.last?.y ?? 0, CueArt.size.height, accuracy: 0.01, "his foot stays where it is")
        }
    }

    func testTurnedOverHeShowsHisBack() {
        let body = CueBody()
        XCTAssertFalse(body.ruleLine(body.stand).isEmpty)
        body.set(.turn, to: .pi)
        let stand = body.stand
        XCTAssertTrue(stand.isBack)
        XCTAssertTrue(body.ruleLine(stand).isEmpty)
        XCTAssertFalse(body.wordLines(stand).isEmpty, "what he wrote")
    }
}
