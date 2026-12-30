@testable import Aere_Browser
import XCTest

/// Bug class: a site's Print button does nothing, or a page holds the person in one print window after the other.
final class PagePrintsUnitTests: AereUnitTestCase {
    func testEachPressPrintsOnce() {
        var prints = PagePrints()
        XCTAssertTrue(prints.mayPrint(lastPress: 10, now: 30), "a site may make a PDF first")
        prints.ended(now: 35)
        XCTAssertFalse(prints.mayPrint(lastPress: 10, now: 36), "the same press again")
        XCTAssertTrue(prints.mayPrint(lastPress: 40, now: 41))
    }

    func testPrintsNobodyPressedForWaitLongerAndLonger() {
        var prints = PagePrints()
        XCTAssertTrue(prints.mayPrint(lastPress: nil, now: 5), "a print view, as it opens")
        XCTAssertFalse(prints.mayPrint(lastPress: nil, now: 5))
        var end: TimeInterval = 300
        for wait: TimeInterval in [2, 8, 32, 60, 60] {
            prints.ended(now: end)
            XCTAssertFalse(prints.mayPrint(lastPress: nil, now: end + wait - 1), "\(wait)")
            XCTAssertTrue(prints.mayPrint(lastPress: nil, now: end + wait), "\(wait)")
            end += 1000
        }
        XCTAssertTrue(prints.mayPrint(lastPress: end, now: end), "a press never waits")
    }

    func testTheNextPrintViewThePersonOpensPrintsAtOnce() {
        var prints = PagePrints()
        XCTAssertTrue(prints.mayPrint(lastPress: nil, now: 2))
        prints.ended(now: 3)
        prints.personOpenedPage()
        XCTAssertTrue(prints.mayPrint(lastPress: nil, now: 4))
    }

    func testAPDFThatJustCameIsWaitedForButNotWhenThePagesButtonIsPressed() {
        XCTAssertFalse(PagePrints.mayBePDF(at: nil, lastPress: 5, now: 6))
        XCTAssertTrue(PagePrints.mayBePDF(at: 10, lastPress: nil, now: 11), "printed as it loads")
        XCTAssertTrue(PagePrints.mayBePDF(at: 10, lastPress: 9, now: 200), "a press, then a long PDF")
        XCTAssertTrue(PagePrints.mayBePDF(at: 10, lastPress: 12, now: 60), "a click while it loads")
        XCTAssertFalse(PagePrints.mayBePDF(at: 10, lastPress: 12, now: 12.1), "the page's own button beside a PDF")
    }

    func testAnOldPressIsNone() {
        var prints = PagePrints()
        XCTAssertTrue(prints.mayPrint(lastPress: nil, now: 99))
        XCTAssertFalse(prints.mayPrint(lastPress: 5, now: 100))
    }
}
