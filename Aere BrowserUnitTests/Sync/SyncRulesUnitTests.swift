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

    /// Bug class: every tab here was compared with every tab in iCloud, addresses and all. Two Macs with imported bookmarks stood
    /// still for minutes when sync was turned on.
    func testThousandsOfTabsOnBothSidesAreMatchedAtOnce() {
        func things(_ pages: Range<Int>) -> [SyncEntity] {
            let profile = UUID().uuidString, space = UUID().uuidString, folder = UUID().uuidString
            var things = [SyncEntity(kind: .profile, id: profile, fields: ["name": "Personal"]),
                          SyncEntity(kind: .space, id: space, fields: ["name": "Home", "profile": profile]),
                          SyncEntity(kind: .item, id: folder, fields: ["type": "folder", "section": "pinned", "space": space, "title": "Imported"])]
            for page in pages {
                var fields: [String: String?] = ["type": "tab", "section": "pinned", "space": space, "title": "Page \(page)"]
                fields["url"] = "https://site\(page).example/a"
                if page.isMultiple(of: 2) { fields["parent"] = folder }
                things.append(SyncEntity(kind: .item, id: UUID().uuidString, fields: fields))
            }
            return things
        }
        var there = SyncLedger(mac: "a")
        there.observe(things(0..<4000), parts: Set(SyncPart.allCases), now: Date())
        var cloud = SyncLedger(mac: "b")
        for record in there.records.values { cloud.merge(name: record.name, payload: record.payload, server: nil) }
        let here = things(3000..<7000), start = ContinuousClock.now
        let preview = SyncJoin.preview(here, cloud)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
        XCTAssertEqual([preview.tabsInCloud, preview.tabsHere, preview.tabsOnBoth], [4000, 4000, 1000])
        XCTAssertEqual(preview.spacesOnlyHere, [])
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

    // MARK: Found in review

    private func item(_ fields: [String: String?], _ ms: Int64) -> SyncPayload {
        var payload = SyncPayload()
        for (field, value) in fields { payload.set(field, value, stamp(ms)) }
        return payload
    }

    /// A profile, two Spaces X and Y, folder G in X, and tab T in G whose record still names Y.
    private func movedTab() -> (ledger: SyncLedger, y: String, folder: String, tab: String) {
        let profile = UUID().uuidString, x = UUID().uuidString, y = UUID().uuidString, folder = UUID().uuidString, tab = UUID().uuidString
        var ledger = SyncLedger(mac: "a")
        ledger.merge(name: "profile.\(profile)", payload: item(["name": "Me"], 1), server: nil)
        for (id, name) in [(x, "X"), (y, "Y")] { ledger.merge(name: "space.\(id)", payload: item(["name": name, "profile": profile], 1), server: nil) }
        ledger.merge(name: "item.\(folder)", payload: item(["type": "folder", "section": "pinned", "space": x, "parent": nil, "title": "G"], 1), server: nil)
        ledger.merge(name: "item.\(tab)", payload: item(["type": "tab", "section": "pinned", "space": y, "parent": folder, "title": "T", "url": "https://t.example/"], 1), server: nil)
        return (ledger, y, folder, tab)
    }

    func testASpaceThatATabOnlyUsedToBeInCanBeDeleted() {
        var (ledger, y, folder, tab) = movedTab()
        ledger.delete("space.\(y)", now: Date())
        ledger.settle(now: Date())
        XCTAssertFalse(ledger.records["space.\(y)"]!.isAlive)
        // The folder it is in is wanted, though.
        ledger.delete("item.\(folder)", now: Date())
        ledger.settle(now: Date())
        XCTAssertTrue(ledger.records["item.\(folder)"]!.isAlive)
        // As a Favorite it isn't in the folder any more.
        ledger.write("item.\(tab)", ["section": "favorite"], now: Date())
        ledger.delete("item.\(folder)", now: Date())
        ledger.settle(now: Date())
        XCTAssertFalse(ledger.records["item.\(folder)"]!.isAlive)
    }

    /// A Mac made from a copy of this one sends its Space under the id that was matched with another one here.
    func testACopiedMacsThingsDoNotTakeThePlaceOfThisOnes() {
        let profile = UUID().uuidString, mine = UUID().uuidString, theirs = UUID().uuidString
        var ledger = SyncLedger(mac: "a")
        ledger.merge(name: "profile.\(profile)", payload: item(["name": "Me"], 1), server: nil)
        ledger.merge(name: "space.\(theirs)", payload: item(["name": "Home", "profile": profile], 1), server: nil)
        let entities = [SyncEntity(kind: .profile, id: profile, fields: ["name": "Me"], list: "profile"),
                        SyncEntity(kind: .space, id: mine, fields: ["name": "Home", "profile": profile], list: "space")]
        ledger.match(entities[0], with: "profile.\(profile)")
        ledger.match(entities[1], with: "space.\(theirs)")
        ledger.merge(name: "space.\(mine)", payload: item(["name": "Old Home", "profile": profile], 1), server: nil)
        ledger.observe(entities, parts: [.sidebar], now: Date())
        XCTAssertTrue(ledger.records["space.\(theirs)"]!.isAlive)
        XCTAssertEqual(ledger.record(.space, id: mine)?.name, "space.\(theirs)")
        XCTAssertEqual(ledger.plan([.sidebar]).puts.filter { $0.kind == .space && $0["name"] == "Old Home" }.count, 1)
    }

    func testADamagedStampCannotHangAere() {
        var (ledger, _, folder, _) = movedTab()
        var payload = ledger.records["item.\(folder)"]!.payload
        payload.gone = .init(seen: SyncStamp(ms: SyncStamp.maxMs, mac: "z"), at: SyncStamp(ms: SyncStamp.maxMs, mac: "z"))
        ledger.merge(name: "item.\(folder)", payload: payload, server: nil)
        ledger.settle(now: Date())
        XCTAssertFalse(ledger.records["item.\(folder)"]!.isAlive)
    }

    func testDeletedTabsLoseTheirWordsAfterAMonth() {
        var (ledger, _, _, tab) = movedTab()
        let start = Date()
        ledger.delete("item.\(tab)", now: start)
        ledger.settle(now: start.addingTimeInterval(29 * 86_400))
        XCTAssertEqual(ledger.records["item.\(tab)"]?.payload["url"], "https://t.example/")
        ledger.settle(now: start.addingTimeInterval(31 * 86_400))
        let payload = ledger.records["item.\(tab)"]!.payload
        XCTAssertFalse(payload.hasWords)
        XCTAssertTrue(payload.isDeleted)
        let revision = ledger.revision
        ledger.settle(now: start.addingTimeInterval(40 * 86_400))
        XCTAssertEqual(ledger.revision, revision)
    }

    /// Bug class (#2412): a tab pinned again after that month had no name and no address on the other Macs, because this Mac's own
    /// hadn't changed.
    func testATabPinnedAgainAfterAMonthSaysItsWordsAgain() throws {
        let entity = SyncEntity(kind: .item, id: UUID().uuidString, fields: ["type": "tab", "section": "pinned", "title": "Bread", "url": "https://t.example/"])
        let name = "item.\(entity.id)", start = Date()
        var ledger = SyncLedger(mac: "a")
        _ = ledger.observe([entity], parts: [.sidebar], now: start)
        let record = try XCTUnwrap(ledger.records.values.first { $0.localID == entity.id }?.name, name)
        _ = ledger.observe([], parts: [.sidebar], now: start.addingTimeInterval(60))
        ledger.settle(now: start.addingTimeInterval(31 * 86_400))
        XCTAssertEqual(ledger.records[record]?.payload.hasWords, false)
        _ = ledger.observe([entity], parts: [.sidebar], now: start.addingTimeInterval(32 * 86_400))
        let payload = try XCTUnwrap(ledger.records[record]?.payload)
        XCTAssertFalse(payload.isDeleted)
        XCTAssertEqual(payload["url"], "https://t.example/")
        XCTAssertEqual(payload["title"], "Bread")
    }

    func testASignInInAKeywordsAddressStaysOnItsMac() {
        XCTAssertEqual(SiteSearchEngine.withoutSignIn("https://me:pw@wiki.example/?q=%s"), "https://wiki.example/?q=%s")
        XCTAssertEqual(SiteSearchEngine.withoutSignIn("https://wiki.example/@me?q=%s"), "https://wiki.example/@me?q=%s")
        XCTAssertEqual(SiteSearchEngine.withoutSignIn("https://wiki.example?to=a@b.example"), "https://wiki.example?to=a@b.example")
    }

    func testARecordOfANewerAereIsLeftAlone() throws {
        let payload = try XCTUnwrap(SyncPayload.decode(Data(#"{"v":2,"f":[1,2,3]}"#.utf8)))
        XCTAssertTrue(payload.needsNewerAere)
        var (ledger, _, _, tab) = movedTab()
        ledger.write("item.\(tab)", ["title": "Mine"], now: Date())
        ledger.merge(name: "item.\(tab)", payload: payload, server: nil)
        XCTAssertFalse(ledger.waiting.contains("item.\(tab)"))
        XCTAssertTrue(ledger.plan([.sidebar]).removals.isEmpty)
    }
}
