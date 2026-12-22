@testable import Aere_Browser
import Foundation
import XCTest

/// When a tip would help (docs/features/tips.md). Bug class: a card for ordinary browsing (two tabs visited once, a link read
/// for a minute, a search for something else), or none at the moment it was made for.
final class TipMomentsUnitTests: AereUnitTestCase {
    private let start = Date(timeIntervalSince1970: 1_796_000_000)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    func testBackAndForthBetweenTwoTabs() {
        let a = UUID(), b = UUID(), c = UUID()
        var moments = TipMoments()
        XCTAssertEqual([(a, 0.0), (b, 10), (b, 11), (a, 20), (b, 30)].map { moments.selected($0.0, at: at($0.1)) }, [nil, nil, nil, nil, a])
        XCTAssertNil(moments.selected(a, at: at(31)), "It starts over")

        var slow = TipMoments()
        XCTAssertEqual([(a, 0.0), (b, 30), (a, 61), (b, 62)].map { slow.selected($0.0, at: at($0.1)) }, [nil, nil, nil, nil], "Over more than a minute")
        var three = TipMoments()
        XCTAssertEqual([a, b, c, a, b, c].map { three.selected($0, at: at(1)) }, Array(repeating: nil, count: 6))
    }

    func testHuntingThroughAPile() {
        let tabs = (0..<6).map { _ in UUID() }
        var moments = TipMoments()
        XCTAssertEqual((0..<4).map { moments.looked(at: tabs[$0], loose: 12, at: at(Double($0) * 2)) }, [false, false, false, true])
        var few = TipMoments()
        XCTAssertFalse((0..<6).contains { few.looked(at: tabs[$0], loose: 9, at: at(Double($0))) }, "No pile")
        var slow = TipMoments()
        XCTAssertFalse((0..<6).contains { slow.looked(at: tabs[$0], loose: 20, at: at(Double($0) * 5)) }, "Reading each")

        var scroll = TipMoments()
        XCTAssertEqual([0.0, 300, 600, 200].enumerated().map { scroll.scrolled(to: $1, height: 500, loose: 14, at: at(Double($0))) }, [false, false, false, true])
        for way in [[0.0, 300, 600], [0, 400, 800, 1200], [1200, 800, 0], [0, 900, 800]] {
            var once = TipMoments()
            XCTAssertFalse(way.enumerated().contains { once.scrolled(to: $1, height: 500, loose: 14, at: at(Double($0))) }, "One way, or its bounce, is no hunt: \(way)")
        }
        var closing = TipMoments()
        XCTAssertFalse((0..<6).contains { closing.looked(at: tabs[$0], loose: 20 - $0, at: at(Double($0))) }, "Closing one after the other")
    }

    func testALinkOpenedAndStraightBackTwice() {
        let tab = UUID()
        var moments = TipMoments()
        XCTAssertNil(moments.showed("list", in: tab, isBack: false, at: at(0)))
        XCTAssertNil(moments.showed("one", in: tab, isBack: false, at: at(5)))
        XCTAssertNil(moments.showed("list", in: tab, isBack: true, at: at(12)), "Once is nothing")
        XCTAssertNil(moments.showed("two", in: tab, isBack: false, at: at(20)))
        XCTAssertEqual(moments.showed("list", in: tab, isBack: true, at: at(26)), "two")

        var read = TipMoments()
        for (address, back, seconds) in [("list", false, 0.0), ("one", false, 1), ("list", true, 60), ("two", false, 61), ("list", true, 120)] {
            XCTAssertNil(read.showed(address, in: tab, isBack: back, at: at(seconds)), "They read it")
        }
        var home = TipMoments()
        for (address, seconds) in [("list", 0.0), ("one", 1), ("list", 3), ("two", 4), ("list", 6)] {
            XCTAssertNil(home.showed(address, in: tab, isBack: false, at: at(seconds)), "By a link, not Back")
        }
    }

    func testThreeStepsLarger() {
        let tab = UUID()
        var moments = TipMoments()
        XCTAssertEqual((0..<4).map { moments.zoomed(1, in: tab, at: at(Double($0))) }, [false, false, true, false])
        var mixed = TipMoments()
        XCTAssertEqual([1, 1, -1, 1, 1].map { mixed.zoomed($0, in: tab, at: at(0)) }, Array(repeating: false, count: 5))
        var tabs = TipMoments()
        XCTAssertFalse((0..<6).contains { tabs.zoomed(1, in: $0 % 2 == 0 ? tab : UUID(), at: at(0)) })
    }

    func testLookingForATabThatWasJustClosed() {
        func moments() -> TipMoments {
            var moments = TipMoments()
            moments.closedTab(title: "Kyoto in autumn – Travel Notes", host: "www.travel-notes.com", at: at(0))
            return moments
        }
        for text in ["kyoto", "Kyo", "travel notes", "autumn kyoto", "travel-notes.com"] {
            var moments = moments()
            XCTAssertTrue(moments.typed(text, at: at(20)), text)
            XCTAssertFalse(moments.typed(text, at: at(21)), "Once")
        }
        for text in ["", "ky", "kyoto hotels", "www.com", "weather"] {
            var moments = moments()
            XCTAssertFalse(moments.typed(text, at: at(20)), text)
        }
        var late = moments()
        XCTAssertFalse(late.typed("kyoto", at: at(61)))
        var back = moments()
        back.reopened()
        XCTAssertFalse(back.typed("kyoto", at: at(5)))
    }

    /// History has one line per page: a page opened every day is one day there, and many visits.
    func testASiteSomeoneComesBackTo() {
        let now = at(20 * 86400), calendar = Calendar(identifier: .gregorian)
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400) }
        XCTAssertTrue(TipMoments.comesBack([(1, ago(1)), (1, ago(2)), (1, ago(3))], at: now, calendar: calendar))
        XCTAssertFalse(TipMoments.comesBack([(1, ago(1)), (1, ago(2)), (2, now)], at: now, calendar: calendar))
        XCTAssertFalse(TipMoments.comesBack([(1, ago(1)), (1, ago(12)), (1, ago(13))], at: now, calendar: calendar), "Long ago")
        XCTAssertTrue(TipMoments.comesBack([(10, now)], at: now, calendar: calendar), "The same page every day")
        XCTAssertFalse(TipMoments.comesBack([(9, now)], at: now, calendar: calendar))
        XCTAssertFalse(TipMoments.comesBack([(40, ago(11))], at: now, calendar: calendar))
    }

    func testDaysAndNamesOfASite() {
        let calendar = Calendar(identifier: .gregorian)
        XCTAssertEqual(TipMoments.days([at(0), at(60), at(86400), at(3 * 86400)], calendar: calendar), 3)
        for (title, host, name) in [
            ("Pull requests · GitHub", "github.com", "GitHub"), ("Inbox (3) – Example Mail", "mail.example.com", "mail.example.com"),
            ("Lofi beats - YouTube", "www.youtube.com", "YouTube"), ("", "www.a-paper.org", "a-paper.org"),
            ("The Paper: news", "thepaper.org", "The Paper"),
        ] {
            XCTAssertEqual(TipMoments.siteName(title: title, host: host), name, title)
        }
    }
}
