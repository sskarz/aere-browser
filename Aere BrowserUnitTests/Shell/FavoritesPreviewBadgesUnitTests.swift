@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) The unread-count rule read from a page title. From `FavoritesPreviewBadgesE2ETests`, whose badge tests
/// on real tiles stay in the E2E tier.
@MainActor
final class FavoritesPreviewBadgesUnitTests: AereUnitTestCase {
    func testTitleRuleAcceptsCountsAndRefusesLookalikes() {
        let counts: [(String, String)] = [
            ("(3) Inbox", "3"), ("(12) Inbox - me@example.com", "12"), ("Inbox (12)", "12"), ("(99+) Chat", "99+"),
            ("(150) Feed", "99+"), ("(1) a", "1"), ("  (7) padded", "7"), ("Inbox (9999)", "99+"), ("(1899) Page", "99+"),
        ]
        for (title, expected) in counts { XCTAssertEqual(UnreadCount.parse(title: title)?.text, expected, title) }
        let none = [
            "Inbox", "", "()", "(0) Inbox", "(-1) Inbox", "(1e3) Inbox", "(999999) Inbox", "(1/3) Inbox", "($5) Sale", "(2026) Report",
            "Report (2026)", "Report (1999)", "(3)", "(3)Inbox", "Inbox(12)", "Inbox (99+)", "(٣) Inbox", "(０３) Inbox", "(03) Inbox",
            "\u{202E}(3) Inbox", "Python (3) docs", "Docs (v3)", "(3 ) Inbox", "( 3) Inbox", "(3)(4)", "Item (12) of 40",
            "(" + String(repeating: "9", count: 5000) + ") x",
        ]
        for title in none where title != "Python (3) docs" && title != "Item (12) of 40" {
            XCTAssertNil(UnreadCount.parse(title: title), "No count in \(title.prefix(40))")
        }
        // The long title with a count at its very end is still read (only the ends are examined).
        XCTAssertEqual(UnreadCount.parse(title: String(repeating: "x", count: 10_000) + " (5)")?.text, "5")
        XCTAssertNil(UnreadCount.parse(title: "Python (3) docs"), "Only the very start or end counts")
        XCTAssertNil(UnreadCount.parse(title: "Item (12) of 40"))
    }
}
