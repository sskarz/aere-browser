@testable import Aere_Browser
import XCTest

/// Bug class: a ⌫ pressed again lands on something else, or an Undo puts a row in the wrong place.
@MainActor
final class KeyedItemListUnitTests: AereUnitTestCase {
    private func rows(_ text: String) -> [(id: String, kind: String)] {
        text.split(separator: " ").map { part in (String(part), String(part.prefix(1))) }
    }

    func testTheKeyboardStaysWithItsKind() {
        // (The row it was on, before, after, where it goes. The first letter is the kind.)
        let cases: [(Int, String, String, Int?)] = [
            (1, "a1 a2 a3", "a1 a2 a3", 1), (1, "a1 a2 a3", "a3 a2 a1", 1), (0, "a1 a2", "b1 a1 a2", 1),
            (1, "a1 a2 a3", "a1 a3", 1), (2, "a1 a2 a3", "a1 a2", 1), (0, "a1", "", nil),
            // The last password, the last never-saved site: never from one to the other.
            (0, "a1 b1 b2", "b1 b2", nil), (2, "a1 a2 b1", "a1 a2", nil), (2, "a1 b1 b2", "a1 b1", 1), (1, "a1 b1 b2", "a1 b2", 1),
        ]
        for (index, old, new, expected) in cases {
            XCTAssertEqual(KeyedItemList.successor(of: index, in: rows(old), among: rows(new)), expected, "\(index) of “\(old)” → “\(new)”")
        }
    }

    func testSeveralRemovedItemsComeBackInTheirOrderWhicheverIsFirst() {
        let all = ["a", "b", "c", "d"]
        for undo in [["b", "c"], ["c", "b"], ["a", "b", "c", "d"], ["d", "c", "b", "a"], ["c", "a", "d", "b"]] {
            for removal in [undo, undo.reversed()] {
                var list = all, places = RemovedPlaces<String>()
                for id in removal {
                    places.note(id, in: list)
                    list.removeAll { $0 == id }
                }
                for id in undo { list.insert(id, at: places.place(of: id, in: list)) }
                XCTAssertEqual(list, all, "removed \(removal), undone \(undo)")
            }
        }
    }

    func testAnItemAddedMeanwhileKeepsItsPlaceToo() {
        var places = RemovedPlaces<String>(), list = ["a", "b"]
        places.note("b", in: list)
        list = ["a", "new"]
        list.insert("b", at: places.place(of: "b", in: list))
        XCTAssertEqual(list, ["a", "b", "new"])
        XCTAssertEqual(places.place(of: "never seen", in: list), 3)
    }
}
