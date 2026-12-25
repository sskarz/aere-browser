@testable import Aere_Browser
import XCTest

/// Where the start page's mark stops, after its rounds or behind another app: always on its finished drawing.
@MainActor
final class BrowserMarkRestUnitTests: AereUnitTestCase {
    typealias Mark = AereBrowserMarkView

    func testTheHeroRestsOnItsFinishedDrawingFromAnyMoment() {
        for step in 0..<1_680 {
            let t = Double(step) * 0.01, rest = Mark.heroRest(after: t)
            XCTAssertGreaterThanOrEqual(rest, t)
            XCTAssertLessThanOrEqual(rest - t, 8.4, "within one round, from \(t)")
            let frame = Mark.frame(mode: .hero, time: rest, reduceMotion: false)
            XCTAssertEqual(frame.drawn, 1, accuracy: 1e-6, "the whole line, from \(t)")
            XCTAssertEqual(frame.opacity, 1, accuracy: 1e-6, "not fading, from \(t)")
            XCTAssertEqual(frame.cursorTravel, 0, accuracy: 1e-6, "the cursor is home, from \(t)")
            XCTAssertEqual(frame.loopScale, [1, 1, 1])
            XCTAssertNil(frame.boil)
        }
    }

    func testTheRoundsEndOnTheFinishedDrawing() {
        XCTAssertEqual(Mark.heroEnd, 16.8, accuracy: 1e-6, "two rounds")
        let frame = Mark.frame(mode: .hero, time: Mark.heroEnd, reduceMotion: false)
        XCTAssertEqual(frame.drawn, 1, accuracy: 1e-6)
        XCTAssertEqual(frame.opacity, 1, accuracy: 1e-6)
        XCTAssertEqual(frame.cursorTravel, 0, accuracy: 1e-6)
        XCTAssertTrue(frame.cursorOn, "it stops with the cursor lit, without a blink")
    }

    func testAFinishedDrawingRestsAtOnce() {
        XCTAssertEqual(Mark.heroRest(after: 0), 0, "a window that opens behind another app never starts the pen")
        XCTAssertEqual(Mark.heroRest(after: 0.3), 0.3)
        XCTAssertEqual(Mark.heroRest(after: 1), 8.4, accuracy: 1e-6, "already fading: it draws one more round")
    }
}
