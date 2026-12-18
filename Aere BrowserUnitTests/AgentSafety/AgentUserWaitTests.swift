@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-18, card waits) `AgentUserWait`: how long an agent's cards waited on the person, per key, within a span.
@MainActor
final class AgentUserWaitTests: AereUnitTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    func testOneCardCountsItsTimeInsideTheSpan() {
        let waits = AgentUserWait()
        let token = waits.begin("session:a", at: at(10))
        XCTAssertTrue(waits.isWaiting(["session:a"]))
        XCTAssertFalse(waits.isWaiting(["session:b"]))
        XCTAssertEqual(waits.seconds(["session:a"], from: at(0), to: at(15)), 5, accuracy: 0.001, "an open card counts up to now")
        waits.end(token, at: at(40))
        XCTAssertFalse(waits.isWaiting(["session:a"]))
        XCTAssertEqual(waits.seconds(["session:a"], from: at(0), to: at(100)), 30, accuracy: 0.001)
        XCTAssertEqual(waits.seconds(["session:a"], from: at(20), to: at(100)), 20, accuracy: 0.001, "clipped to the span")
        XCTAssertEqual(waits.seconds(["session:a"], from: at(50), to: at(100)), 0, "before the span: nothing")
        XCTAssertEqual(waits.seconds(["session:b"], from: at(0), to: at(100)), 0, "another key: nothing")
        waits.end(token, at: at(60))
        XCTAssertEqual(waits.seconds(["session:a"], from: at(0), to: at(100)), 30, accuracy: 0.001, "a second end does nothing")
    }

    func testOverlappingCardsAndKeysCountOnce() {
        let waits = AgentUserWait()
        let first = waits.begin("session:a", at: at(0))
        let second = waits.begin("session:a", at: at(5))
        waits.end(first, at: at(10))
        XCTAssertTrue(waits.isWaiting(["session:a"]), "still waiting while any card of the key is up")
        waits.end(second, at: at(20))
        let consent = waits.begin("client:x", at: at(15))
        waits.end(consent, at: at(30))
        XCTAssertEqual(waits.seconds(["session:a"], from: at(0), to: at(100)), 20, accuracy: 0.001)
        XCTAssertEqual(waits.seconds(["session:a", "client:x"], from: at(0), to: at(100)), 30, accuracy: 0.001,
                       "the consent card and the site card overlap for 5 s: counted once")
    }

    func testObserversHearEveryBeginAndEnd() {
        let waits = AgentUserWait()
        var heard = 0
        let observer = waits.observe { heard += 1 }
        let token = waits.begin("session:a")
        waits.end(token)
        XCTAssertEqual(heard, 2)
        waits.stopObserving(observer)
        waits.end(waits.begin("session:a"))
        XCTAssertEqual(heard, 2)
    }

    func testUnionClipsAndMerges() {
        let spans = [(at(0), at(10)), (at(5), at(12)), (at(20), at(25)), (at(30), at(29))]
        XCTAssertEqual(AgentUserWait.union(spans, from: at(2), to: at(22)), 12, accuracy: 0.001)
        XCTAssertEqual(AgentUserWait.union([], from: at(0), to: at(10)), 0)
    }
}
