@testable import Aere_Browser
import Foundation
import XCTest

/// The merge rules on their own: what two Macs decide must not depend on who asks first, or how often.
final class SyncRulesUnitTests: AereUnitTestCase {
    private func stamp(_ ms: Int64, _ mac: String = "a") -> SyncStamp { SyncStamp(ms: ms, mac: mac) }

    func testMergingGivesTheSameInAnyOrderAndAnyNumberOfTimes() {
        var random = SystemRandomNumberGenerator()
        func payload() -> SyncPayload {
            var payload = SyncPayload()
            for field in ["title", "url", "order"] where Bool.random(using: &random) {
                payload.set(field, ["x", "y", nil].randomElement(using: &random)!, stamp(.random(in: 1...4, using: &random), ["a", "b"].randomElement(using: &random)!))
            }
            if Bool.random(using: &random) { payload.delete(stamp(.random(in: 1...6, using: &random), "b")) }
            return payload
        }
        for _ in 0..<3000 {
            let a = payload(), b = payload(), c = payload()
            XCTAssertEqual(a.merged(with: b), b.merged(with: a))
            XCTAssertEqual(a.merged(with: b).merged(with: c), a.merged(with: b.merged(with: c)))
            XCTAssertEqual(a.merged(with: a), a)
        }
    }

    func testAnEditBeatsADeleteThatDidNotKnowAboutIt() {
        var there = SyncPayload()
        there.set("title", "Bread", stamp(1))
        var here = there
        there.delete(stamp(5, "b"))
        XCTAssertTrue(there.merged(with: here).isDeleted)
        here.set("order", "k", stamp(6))
        XCTAssertTrue(there.merged(with: here).isDeleted, "moving another tab isn't wanting this one")
        here.set("title", "Sourdough", stamp(3))
        XCTAssertFalse(there.merged(with: here).isDeleted)
        XCTAssertEqual(there.merged(with: here)["title"], "Sourdough")
    }

    func testAClockThatIsWrongDoesNotFreezeAField() {
        var payload = SyncPayload()
        payload.set("title", "From the future", stamp(9_000_000_000_000, "b"))
        var clock = SyncClock(mac: "a")
        payload = payload.merged(with: {
            var mine = payload
            mine.set("title", "Now", clock.stamp(after: mine, now: Date(timeIntervalSince1970: 1_000)))
            return mine
        }())
        XCTAssertEqual(payload["title"], "Now")
    }

    func testWhatIsNotAeresIsRefused() {
        XCTAssertNil(SyncPayload.decode(Data("{}".utf8)))
        XCTAssertNil(SyncPayload.decode(Data(#"{"v":1,"f":{"t":{"v":"x","t":"soon","m":"a"}}}"#.utf8)))
        XCTAssertNil(SyncPayload.decode(Data(#"{"v":1,"f":{"t":{"v":"\#(String(repeating: "x", count: 40_000))","t":1,"m":"a"}}}"#.utf8)))
        var ledger = SyncLedger(mac: "a")
        XCTAssertFalse(ledger.merge(name: "item.../../x", payload: SyncPayload(), server: nil))
        XCTAssertFalse(ledger.merge(name: "item.\(UUID().uuidString.lowercased())", payload: SyncPayload(), server: nil))
        XCTAssertTrue(ledger.records.isEmpty)
        var payload = SyncPayload()
        payload.set("title", "Bread", stamp(1))
        XCTAssertEqual(SyncPayload.decode(payload.encoded), payload)
    }

    func testPlacesBetweenOthersStayShortAndInOrder() {
        for _ in 0..<50 {
            var places: [String] = []
            for _ in 0..<100 {
                let index = Int.random(in: 0...places.count)
                var wanted: [String?] = places
                wanted.insert(nil, at: index)
                for (index, place) in SyncOrder.changes(wanted) { wanted[index] = place }
                XCTAssertNil(wanted.firstIndex { $0 == nil })
                places = wanted.compactMap { $0 }
                XCTAssertEqual(places, places.sorted())
                XCTAssertEqual(Set(places).count, places.count)
            }
            XCTAssertLessThan(places.map(\.count).max() ?? 0, 100)
        }
    }

    /// Two Macs put two folders into each other: every Mac shows the same, and nothing is lost.
    func testFoldersPutIntoEachOtherDoNotDisappear() {
        let profile = UUID().uuidString, space = UUID().uuidString, one = UUID().uuidString, two = UUID().uuidString
        func ledger(_ mac: String) -> SyncLedger {
            var ledger = SyncLedger(mac: mac)
            var payload = SyncPayload()
            payload.set("name", "Me", stamp(1))
            ledger.merge(name: "profile.\(profile)", payload: payload, server: nil)
            payload.set("profile", profile, stamp(1))
            ledger.merge(name: "space.\(space)", payload: payload, server: nil)
            for (id, parent) in [(one, two), (two, one)] {
                var item = SyncPayload()
                for (field, value) in ["section": "pinned", "type": "folder", "title": "F", "space": space, "parent": parent] { item.set(field, value, stamp(1)) }
                ledger.merge(name: "item.\(id)", payload: item, server: nil)
            }
            return ledger
        }
        let plan = ledger("a").plan([.sidebar]), other = ledger("b").plan([.sidebar])
        XCTAssertEqual(plan, other)
        let folders = plan.puts.filter { $0.kind == .item }
        XCTAssertEqual(folders.count, 2)
        XCTAssertEqual(folders.filter { $0["parent"] == nil }.count, 1)
    }
}
