@testable import Aere_Browser
import AppKit
import XCTest

/// (docs/features/cue-mascot.md) Cue's states: the sidebar's button and the one in a chat. Nothing moves here (the test host has
/// no motion), so each state is there at once; how he gets there is play-tested.
@MainActor
final class CueFigureUnitTests: AereUnitTestCase {
    // MARK: The Agents button

    func testTheButtonShowsThePointerAPressAndTheOpenPane() {
        let cue = CueButtonView()
        XCTAssertEqual(cue.figure.up, CuePeek.resting)
        cue.isHovered = true
        XCTAssertEqual(cue.figure.up, CuePeek.raised, "he comes up")
        cue.isPressed = true
        XCTAssertEqual(cue.figure.up, CuePeek.ducked, "he ducks")
        cue.isPressed = false
        cue.isHovered = false
        XCTAssertEqual(cue.figure.up, CuePeek.resting)
        cue.isSelected = true
        XCTAssertEqual(cue.figure.up, CuePeek.standing)
        cue.isHovered = true
        XCTAssertGreaterThan(cue.figure.up, CuePeek.standing, "also over the open pane's button")
    }

    func testTheButtonShowsWhatTheAgentsDo() {
        let button = AgentPaneButton()
        button.show(.init(isWorking: true))
        XCTAssertEqual(button.peek.agents, .working)
        XCTAssertEqual(button.peek.figure.loop, .followPen)

        button.show(.init(isWorking: true, needYou: 2))
        XCTAssertEqual(button.peek.agents, .needYou, "a question goes before work")
        XCTAssertEqual(button.peek.figure.face.mark, .bang)
        XCTAssertEqual(button.accessibilityHelp(), "2 waiting for you")
        XCTAssertNil(button.peek.figure.loop)

        let end = Date()
        button.show(.init(lastFinish: end))
        XCTAssertEqual(button.peek.figure.face, .init(eyes: .happy, tilt: -2, isStamped: true))
        XCTAssertEqual(button.accessibilityHelp(), button.toolTip, "nothing waits any more")
    }

    /// (docs/features/m17-performance.md, rule 6) A hidden animation is off, not only hidden: the closed sidebar.
    func testNothingRunsWhereHeIsntSeen() async throws {
        let old = (AereMotion.durationOverride, AereTheme.systemReducesMotion)
        AereMotion.durationOverride = 1
        AereTheme.systemReducesMotion = { false }
        defer { (AereMotion.durationOverride, AereTheme.systemReducesMotion) = old }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = try XCTUnwrap(window.contentView), sidebar = NSView(frame: content.bounds), cue = CueButtonView()
        content.addSubview(sidebar)
        sidebar.addSubview(cue)
        func runs() -> [Bool] { [cue.isPenRunning, cue.figure.isLooping] }

        cue.agents = .working
        XCTAssertEqual(runs(), [true, true])
        sidebar.isHidden = true
        XCTAssertEqual(runs(), [false, false], "the sidebar closed")
        cue.agents = .resting
        cue.agents = .working
        XCTAssertEqual(runs(), [false, false], "agents start while it is closed")
        sidebar.isHidden = false
        XCTAssertEqual(runs(), [true, true], "it opened")
        AereMotion.durationOverride = 0
        NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: nil)
        let isStill = await waitUntil(timeout: 1) { runs() == [false, false] }
        XCTAssertTrue(isStill, "motion was turned off meanwhile")
    }

    func testHeIsHappyOnlyForAMoment() async {
        let button = CueButtonView(), cue = perch()
        button.celebrate()
        cue.show(.working, finish: nil, chat: chat)
        cue.show(.ready, finish: Date(), chat: chat)
        XCTAssertEqual([button.figure.face.eyes, cue.figure.face.eyes], [.happy, .happy])
        let isOver = await waitUntil(timeout: CuePerchView.happyLength + 2) { !button.isHappy && cue.mood == .rest }
        XCTAssertTrue(isOver)
        XCTAssertEqual([button.figure.face, cue.figure.face].map(\.isStamped), [false, false])
        XCTAssertEqual([button.figure.face.eyes, cue.figure.face.eyes], [.open, .open])
    }

    func testAnOldFinishIsNoNews() {
        let button = AgentPaneButton()
        button.show(.init(lastFinish: Date().addingTimeInterval(-60)))
        XCTAssertFalse(button.peek.isHappy, "a window that opens later")
        let end = Date()
        button.show(.init(lastFinish: end))
        XCTAssertTrue(button.peek.isHappy)
    }

    // MARK: In a chat

    private let chat = AnyHashable("chat")

    private func perch(isNew: Bool = false) -> CuePerchView {
        let cue = CuePerchView()
        cue.show(.ready, finish: nil, chat: chat)
        cue.stand(on: .init(point: CGPoint(x: 100, y: 400), isNew: isNew), feel: nil, isResized: false)
        return cue
    }

    func testEachStateHasItsFace() {
        let cue = perch()
        XCTAssertEqual(cue.mood, .rest)
        XCTAssertEqual(cue.figure.up, 36)
        for (status, mood, mark) in [(AgentPaneChatStatus.Kind.working, CuePerchView.Mood.work, nil), (.needsYou, .ask, .bang),
                                     (.failed, .stuck, .question), (.waiting, .work, nil), (.resting, .rest, nil)] as [(_, _, CueFace.Mark?)] {
            cue.show(status, finish: nil, chat: chat)
            XCTAssertEqual(cue.mood, mood, status.rawValue)
            XCTAssertEqual(cue.figure.face.mark, mark, status.rawValue)
        }
    }

    func testATurnThatEndedWellMakesHimHappyOnceAndOnlyInItsChat() {
        let cue = perch()
        cue.show(.working, finish: nil, chat: chat)
        let end = Date()
        cue.show(.ready, finish: end, chat: chat)
        XCTAssertEqual(cue.mood, .done)
        XCTAssertTrue(cue.figure.face.isStamped)
        // The next message goes out before that is over.
        cue.show(.working, finish: end, chat: chat)
        XCTAssertEqual(cue.mood, .work)
        cue.show(.ready, finish: end, chat: chat)
        XCTAssertEqual(cue.mood, .rest, "stopped: the same finish is no news")
        // Another chat that finished a moment ago.
        cue.show(.ready, finish: Date(), chat: AnyHashable("other"))
        XCTAssertEqual(cue.mood, .rest)
    }

    func testHeGoesOutOfSightWithNothingToLookOver() {
        let cue = perch(isNew: true)
        XCTAssertEqual(cue.figure.up, 64)
        cue.stand(on: nil, feel: nil, isResized: false)
        XCTAssertLessThan(cue.figure.up, 0)
        cue.show(.needsYou, finish: nil, chat: chat)
        XCTAssertLessThan(cue.figure.up, 0, "nor does a state bring him back")
        cue.stand(on: .init(point: CGPoint(x: 100, y: 400)), feel: nil, isResized: false)
        XCTAssertEqual(cue.figure.up, 52)
    }

    func testHeGoesDownUnderAMenuAndComesUpAgain() {
        let cue = perch()
        XCTAssertEqual(cue.figure.up, 36)
        cue.covered(by: NSRect(x: 300, y: 200, width: 200, height: 190))
        XCTAssertEqual(cue.figure.up, 36, "it is beside him")
        cue.covered(by: NSRect(x: 50, y: 200, width: 200, height: 190))
        XCTAssertLessThan(cue.figure.up, 0)
        XCTAssertFalse(cue.takes(NSPoint(x: 100, y: 380)))
        cue.show(.needsYou, finish: nil, chat: chat)
        XCTAssertLessThan(cue.figure.up, 0, "nor does a state bring him up")
        cue.covered(by: nil)
        XCTAssertGreaterThan(cue.figure.up, 0)
    }

    /// A thread's panel, an archived project and agents turned off never give him a place.
    func testNothingOfHimShowsBeforeHeHasAPlace() throws {
        let cue = CuePerchView()
        cue.show(.ready, finish: nil, chat: chat)
        cue.stand(on: nil, feel: nil, isResized: false)
        XCTAssertNil(cue.ledge)
        XCTAssertGreaterThan(-cue.figure.up, try XCTUnwrap(cue.figure.cutOff) + 8)
    }

    /// A new chat without a box shows all of him: he sinks out of sight too, not down onto what is under him.
    func testAllOfHimSinksBehindHisFootLine() throws {
        let cue = CuePerchView()
        cue.show(nil, finish: nil, chat: nil)
        cue.stand(on: .init(point: CGPoint(x: 100, y: 200), isNew: true, isWhole: true), feel: nil, isResized: false)
        XCTAssertGreaterThan(cue.figure.up, CueArt.size.height * 0.9)
        let cut = try XCTUnwrap(cue.figure.cutOff)
        XCTAssertGreaterThan(cut, CueArt.shadowOffset, "his foot and shadow show")
        cue.stand(on: nil, feel: nil, isResized: false)
        XCTAssertGreaterThan(-cue.figure.up, try XCTUnwrap(cue.figure.cutOff) + 8, "also the corner of a tilted card is under it")
    }

    /// The box comes a moment after the heading: he stays out of sight until it is there, and comes up once, behind it. (The
    /// window isn't on screen: so it is with a pane that is about to slide in.)
    func testHeWaitsForANewChatsBox() async throws {
        let old = AereMotion.durationOverride
        AereMotion.durationOverride = 1
        defer { AereMotion.durationOverride = old }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let cue = CuePerchView()
        window.contentView?.addSubview(cue)
        cue.show(nil, finish: nil, chat: nil)
        cue.stand(on: .init(point: CGPoint(x: 100, y: 200), isNew: true, isWhole: true), feel: nil, isResized: false)
        // (In the first pane after a launch it takes the better part of a second.)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertLessThan(cue.figure.up, 0, "no box yet")
        let box = CuePerchView.Ledge(point: CGPoint(x: 100, y: 260), isNew: true)
        cue.stand(on: box, feel: nil, isResized: false)
        XCTAssertLessThan(cue.figure.up, 0, "he doesn't jump there")
        let isUp = await waitUntil(timeout: 0.8) { cue.figure.up == box.up }
        XCTAssertTrue(isUp, "then he comes up behind it, at once")
    }

    /// (2026-12-25) The pointer on him, and words of the chat behind him: he goes down, and comes back when it has left.
    func testHeMakesWayForTheWordsBehindHim() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let cue = CuePerchView()
        cue.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        window.contentView?.addSubview(cue)
        cue.show(.ready, finish: nil, chat: chat)
        cue.stand(on: .init(point: CGPoint(x: 100, y: 400)), feel: nil, isResized: false)
        func point(_ x: CGFloat, _ y: CGFloat) throws {
            cue.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: cue.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [],
                                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                                  clickCount: 0, pressure: 0)))
        }
        try point(100, 385)
        XCTAssertEqual(cue.figure.up, 36, "nothing is behind him")
        cue.hasWords = { _ in true }
        try point(200, 385)
        XCTAssertEqual(cue.figure.up, 36, "beside him")
        try point(101, 385)
        XCTAssertTrue(cue.isAside)
        XCTAssertLessThan(cue.figure.up, 0)
        cue.show(.needsYou, finish: nil, chat: chat)
        XCTAssertLessThan(cue.figure.up, 0, "not into the pointer's way")
        try point(200, 385)
        let isBack = await waitUntil(timeout: CuePerchView.backAfter + 2) { cue.figure.up == 52 }
        XCTAssertTrue(isBack)
        // Down, and a new chat comes with the pointer where it was.
        try point(100, 385)
        XCTAssertTrue(cue.isAside)
        let new = CuePerchView.Ledge(point: CGPoint(x: 300, y: 300), isNew: true)
        cue.stand(on: new, feel: nil, isResized: false)
        XCTAssertFalse(cue.isAside)
        XCTAssertEqual(cue.figure.up, new.up)
    }

    /// A box that grows line by line in a short window: the gap closes by as much as the box takes, never in one jump.
    func testANewChatsGapGivesWayPointByPoint() {
        for isLarge in [false, true] {
            let gaps = stride(from: CGFloat(200), through: 0, by: -1).map { CuePerchView.gap(isLarge: isLarge, in: $0) }
            let up = CuePerchView.Ledge(point: .zero, isNew: true, isLarge: isLarge).up
            XCTAssertEqual(gaps.first?.gap, up + 28)
            XCTAssertEqual(gaps.last?.gap, 24)
            for (one, next) in zip(gaps, gaps.dropFirst()) { XCTAssertTrue((0...1).contains(one.gap - next.gap)) }
            XCTAssertTrue(gaps.allSatisfy { $0.stands == ($0.gap >= up + 6) }, "he stands where he fits")
        }
    }

    func testAFinishHeardWhileHeStillWorksIsNews() {
        let cue = perch(), end = Date()
        cue.show(.working, finish: nil, chat: chat)
        cue.show(.working, finish: end, chat: chat)
        XCTAssertEqual(cue.mood, .work)
        cue.show(.ready, finish: end, chat: chat)
        XCTAssertEqual(cue.mood, .done)
    }

    func testHeLooksAtTheQuestionThePenAndTheTyping() {
        let cue = perch()
        cue.pen = { CGPoint(x: 20, y: 300) }
        cue.caret = { CGPoint(x: 400, y: 440) }
        cue.typed()
        XCTAssertGreaterThan(cue.figure.look.x, 0.5, "at the caret")
        cue.show(.working, finish: nil, chat: chat)
        XCTAssertLessThan(cue.figure.look.x, 0, "at the pen")
        cue.show(.needsYou, finish: nil, chat: chat)
        XCTAssertGreaterThan(cue.figure.look.y, 0.8, "down at the question")
    }

    /// (2026-12-27) A press on him is his; one beside him, or on words behind him, is the chat's.
    func testHeTakesClicksOnlyOnHimself() {
        let cue = perch(), pane = FlippedView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        cue.frame = pane.bounds
        pane.addSubview(cue)
        XCTAssertTrue(cue.hitTest(NSPoint(x: 100, y: 380)) === cue)
        XCTAssertNil(cue.hitTest(NSPoint(x: 160, y: 380)), "beside him")
        XCTAssertNil(cue.hitTest(NSPoint(x: 100, y: 410)), "under the edge")
        cue.hasWords = { _ in true }
        XCTAssertNil(cue.hitTest(NSPoint(x: 100, y: 380)))
        cue.hasWords = { _ in false }
        cue.stand(on: nil, feel: nil, isResized: false)
        XCTAssertNil(cue.hitTest(NSPoint(x: 100, y: 380)), "he isn't there")
        XCTAssertFalse(cue.isAccessibilityElement())
        XCTAssertFalse(cue.mouseDownCanMoveWindow)
    }

    func testHeShowsWhatKindOfWorkItIs() {
        for (phrase, loop, thinks, words) in [("thinking", .think, true, false), ("reading files", .read, false, false), ("using the browser", .read, false, false),
                                              ("writing", .write, false, true), ("editing files", .write, false, true),
                                              ("running a command", nil, false, false)] as [(String, CueFigure.Loop?, Bool, Bool)] {
            let cue = perch()
            cue.show(.working, finish: nil, chat: chat, doing: .init(phrase))
            XCTAssertEqual(cue.figure.loop, loop, phrase)
            XCTAssertEqual([cue.figure.face.thinks, cue.figure.face.hasWords], [thinks, words], phrase)
            cue.show(.ready, finish: nil, chat: chat)
            XCTAssertNil(cue.figure.loop, phrase)
        }
    }

    func testTwoMoreLookOverTheEdgeWhileSeveralToolsRun() async {
        let cue = perch()
        cue.stand(on: .init(point: CGPoint(x: 100, y: 400), sides: 46...500), feel: nil, isResized: false)
        cue.show(.working, finish: nil, chat: chat)
        cue.show(.working, finish: nil, chat: chat, tools: 3)
        XCTAssertEqual(cue.figures.count, 1, "not for a moment only")
        // (The pane says it again every second, and with every step of the agent.)
        let isThere = await waitUntil(timeout: 3) {
            cue.show(.working, finish: nil, chat: self.chat, tools: 3)
            return cue.figures.count == 3 && cue.figures[2].up > 0
        }
        XCTAssertTrue(isThere)
        cue.show(.ready, finish: nil, chat: chat)
        XCTAssertLessThan(cue.figures[1].up, 0)
    }

    func testAPlanThatIsUsedUpAndThereAgain() async {
        let cue = perch()
        cue.show(.working, finish: nil, chat: chat)
        cue.show(.failed, finish: nil, chat: chat, spentUntil: Date().addingTimeInterval(0.2))
        XCTAssertEqual(cue.mood, .spent)
        XCTAssertTrue(cue.figure.face.isDry)
        let isFilled = await waitUntil(timeout: 4) { cue.mood == .rest }
        XCTAssertTrue(isFilled)
        cue.show(.failed, finish: nil, chat: chat)
        XCTAssertEqual(cue.mood, .rest, "that is over")
        cue.show(.working, finish: nil, chat: chat)
        cue.show(.failed, finish: nil, chat: chat)
        XCTAssertEqual(cue.mood, .stuck, "something else")
    }

    /// Most agents are ready again after the turn that ran into the limit.
    func testAUsedUpPlanOfAnAgentThatIsReady() async {
        let cue = perch(), later = Date().addingTimeInterval(3600)
        cue.show(.working, finish: nil, chat: chat)
        cue.show(.ready, finish: nil, chat: chat, spentUntil: .distantFuture)
        XCTAssertEqual(cue.mood, .spent)
        cue.show(.ready, finish: nil, chat: chat, spentUntil: later)
        cue.show(.ready, finish: nil, chat: chat, spentUntil: Date().addingTimeInterval(0.2))
        let isFilled = await waitUntil(timeout: 4) { cue.mood == .rest }
        XCTAssertTrue(isFilled, "the time came later than the limit")
        cue.show(.failed, finish: nil, chat: "another", spentUntil: Date().addingTimeInterval(-60))
        XCTAssertEqual(cue.mood, .rest, "it was over before the chat was opened")
    }

    /// Along the edge, by hand. (Nothing moves here by itself: his clock is the test's.)
    private func pull(_ cue: CuePerchView, by way: CGFloat) {
        let play = cue.figure.play, motion = play.motion, start = CGPoint(x: play.foot.x, y: 385)
        play.motion = { .full }
        play.down(at: start)
        for _ in 0..<20 {
            play.moved(to: CGPoint(x: start.x + way, y: start.y))
            play.step(1 / 60)
        }
        play.up()
        for _ in 0..<600 where !play.isStill { play.step(1 / 60) }
        play.motion = motion
    }

    func testPulledAlongHeIsAtHisPlaceInTheNextChat() {
        let cue = perch()
        cue.stand(on: .init(point: CGPoint(x: 100, y: 400), sides: 0...600), feel: nil, isResized: false)
        // (He is drawn once he has his colors, and here only when he is told to.)
        cue.figure.layOut()
        pull(cue, by: 80)
        cue.figure.arrive()
        XCTAssertEqual(cue.figure.play.offset.x, 80, accuracy: 1)
        XCTAssertEqual(cue.figure.carry.position.x, 80, accuracy: 1)
        cue.show(.ready, finish: nil, chat: "another")
        cue.stand(on: .init(point: CGPoint(x: 100, y: 400), sides: 0...600), feel: nil, isResized: false)
        XCTAssertEqual(cue.figure.play.offset.x, 0)
        XCTAssertEqual(cue.figure.carry.position, .zero, "and drawn there")
    }

    func testWhereHeWasPulledToStaysWhenTheBoxMoves() {
        let cue = perch()
        cue.stand(on: .init(point: CGPoint(x: 300, y: 400), sides: 0...600), feel: nil, isResized: false)
        pull(cue, by: 200)
        cue.stand(on: .init(point: CGPoint(x: 250, y: 400), sides: 0...500), feel: nil, isResized: true)
        XCTAssertEqual(cue.figure.play.rest, 200, accuracy: 1, "there is room for it")
        cue.stand(on: .init(point: CGPoint(x: 200, y: 400), sides: 0...400), feel: nil, isResized: true)
        XCTAssertLessThan(cue.figure.play.rest, 180, "not over the end")
        XCTAssertGreaterThan(cue.figure.play.rest, 100)
    }

    func testAMacThatIsntThere() {
        let cue = perch()
        cue.show(nil, finish: nil, chat: chat, isAway: true)
        XCTAssertEqual(cue.mood, .away)
        XCTAssertTrue(cue.figure.face.isPale)
        cue.show(.ready, finish: nil, chat: chat)
        XCTAssertEqual(cue.figure.face, CueFace())
    }

    // MARK: The voice helper

    func testTheVoiceHelperIsTheSameCue() {
        let cue = CueMascotView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
        XCTAssertEqual(cue.figure.face.eyes, .shut)
        cue.pose = .listening
        XCTAssertTrue(cue.figure.face.hasWords)
        cue.pose = .happy
        XCTAssertTrue(cue.figure.face.isStamped)
        cue.pose = .puzzled
        XCTAssertEqual(cue.figure.face.mark, .question)
        XCTAssertFalse(cue.figure.isLooping, "nothing runs in the test host")
        var pressed = 0
        cue.onPress = { pressed += 1 }
        XCTAssertTrue(cue.hitTest(NSPoint(x: 20, y: 20)) === cue)
        XCTAssertTrue(cue.accessibilityPerformPress())
        XCTAssertEqual(pressed, 1)
    }
}
