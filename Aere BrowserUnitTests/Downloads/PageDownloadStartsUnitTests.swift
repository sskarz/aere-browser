@testable import Aere_Browser
import XCTest

/// Bug class: a file the person never asked for lands in Downloads, or one they did ask for waits behind a question.
final class PageDownloadStartsUnitTests: AereUnitTestCase {
    private func page(by load: PageDownloadStarts.Load) -> PageDownloadStarts {
        var starts = PageDownloadStarts()
        switch load {
        case .address: starts.willLoadAddress()
        case .press: starts.openedByPress()
        case .byItself: break
        }
        decide(&starts)
        starts.pageDidCommit(now: 0)
        return starts
    }

    /// A load that goes ahead.
    private func decide(_ starts: inout PageDownloadStarts) {
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil, now: 0)
        starts.wasAllowed()
    }

    private func own(_ starts: inout PageDownloadStarts, press: TimeInterval? = nil, now: TimeInterval? = nil) -> PageDownloadStarts.Verdict {
        starts.verdict(isMainLoad: false, pressed: false, lastPress: press, now: now ?? press ?? 0)
    }

    func testAnOldPressPaysForNothing() {
        var starts = page(by: .address)
        XCTAssertEqual(own(&starts, press: 10, now: 1_200), .ask, "an ad's file, long after a click on the page")
        starts.decides(redirect: false, history: false, pressed: false, lastPress: 10, now: 1_200)
        starts.wasAllowed()
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: 10, now: 1_200), .ask)
        XCTAssertEqual(own(&starts, press: 1_190, now: 1_200), .start)
        var arrived = page(by: .press)
        XCTAssertEqual(own(&arrived, now: 1_200), .ask, "nor the press that led to the page")
    }

    func testAPageThatReloadsItselfGetsNoNewMinute() {
        var starts = page(by: .press)
        for now in [50.0, 100.0] {
            starts.decides(redirect: false, history: false, pressed: false, lastPress: nil, now: now)
            starts.wasAllowed()
            starts.pageDidCommit(now: now)
        }
        XCTAssertEqual(own(&starts, now: 110), .ask)
        // Nor does the first reload after a click on the page.
        var clicked = page(by: .address)
        clicked.decides(redirect: false, history: false, pressed: false, lastPress: 10, now: 50)
        clicked.wasAllowed()
        clicked.pageDidCommit(now: 50)
        XCTAssertEqual(own(&clicked, now: 90), .ask)
    }

    func testATypedAddressThatIsAFileStarts() {
        var starts = PageDownloadStarts()
        starts.willLoadAddress()
        decide(&starts)
        starts.decides(redirect: true, history: false, pressed: false, lastPress: nil)
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: nil), .start)
    }

    func testATypedPageMayNotStartOneByItself() {
        var starts = page(by: .address)
        XCTAssertEqual(own(&starts), .ask)
        // Nor by sending the whole tab to a file.
        decide(&starts)
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: nil), .ask)
    }

    func testAPageAPressLedToStartsOneAndAsksForTheNext() {
        var starts = page(by: .press)
        XCTAssertEqual(own(&starts), .start)
        XCTAssertEqual(own(&starts), .ask)
    }

    func testThePressStillCountsAfterAPageThatGoesOnByItself() {
        var starts = page(by: .press)
        decide(&starts)
        starts.pageDidCommit(now: 0)
        XCTAssertEqual(own(&starts), .start)
        // Spent: the page after this one was not asked for.
        decide(&starts)
        starts.pageDidCommit(now: 0)
        XCTAssertEqual(own(&starts), .ask)
    }

    func testAPressOnThePagePaysForOneLateFile() {
        var starts = page(by: .address)
        XCTAssertEqual(own(&starts, press: 10), .start, "an export that took its time")
        XCTAssertEqual(own(&starts, press: 10), .ask, "the same press again")
        XCTAssertEqual(own(&starts, press: 20), .start)
        XCTAssertEqual(starts.verdict(isMainLoad: false, pressed: true, lastPress: 20), .start, "two files from one press")
    }

    func testAnAnswerHoldsForThePageOnly() {
        var starts = page(by: .address)
        XCTAssertEqual(own(&starts), .ask)
        starts.answered(false)
        XCTAssertEqual(own(&starts), .refuse)
        XCTAssertEqual(own(&starts, press: 5), .start, "the person's own press after a no")
        starts.answered(true)
        XCTAssertEqual(own(&starts, press: 5), .start)
        starts.decides(redirect: false, history: true, pressed: false, lastPress: 5, now: 5)
        starts.wasAllowed()
        starts.pageDidCommit(now: 5)
        XCTAssertEqual(own(&starts), .ask, "Back and Reload are no press on a link")
    }

    func testALoadCarriedOnKeepsItsStart() {
        var starts = PageDownloadStarts()
        starts.openedByPress()
        starts.willLoadAddress()
        decide(&starts)
        XCTAssertEqual(starts.load, .press, "a tab a pressed link opened")
        starts.carriesOn()
        decide(&starts)
        XCTAssertEqual(starts.load, .press)
    }

    /// The old page tries something that is stopped while the typed file is on its way.
    func testALoadThatIsStoppedChangesNothing() {
        var starts = PageDownloadStarts()
        starts.willLoadAddress()
        decide(&starts)
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)  // not allowed
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: nil), .start)
    }

    func testATypedPlaceOnThePageLeavesNothingToThePage() {
        var starts = page(by: .address)
        starts.willLoadAddress()
        starts.staysOnPage()
        decide(&starts)
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: nil), .ask)
    }
}
