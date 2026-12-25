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
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        starts.pageDidCommit()
        return starts
    }

    private func own(_ starts: inout PageDownloadStarts, press: TimeInterval? = nil) -> PageDownloadStarts.Verdict {
        starts.verdict(isMainLoad: false, pressed: false, lastPress: press)
    }

    func testATypedAddressThatIsAFileStarts() {
        var starts = PageDownloadStarts()
        starts.willLoadAddress()
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        starts.decides(redirect: true, history: false, pressed: false, lastPress: nil)
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: nil), .start)
    }

    func testATypedPageMayNotStartOneByItself() {
        var starts = page(by: .address)
        XCTAssertEqual(own(&starts), .ask)
        // Nor by sending the whole tab to a file.
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: nil), .ask)
    }

    func testAPageAPressLedToStartsOneAndAsksForTheNext() {
        var starts = page(by: .press)
        XCTAssertEqual(own(&starts), .start)
        XCTAssertEqual(own(&starts), .ask)
    }

    func testThePressStillCountsAfterAPageThatGoesOnByItself() {
        var starts = page(by: .press)
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        starts.pageDidCommit()
        XCTAssertEqual(own(&starts), .start)
        // Spent: the page after this one was not asked for.
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        starts.pageDidCommit()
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
        starts.decides(redirect: false, history: true, pressed: false, lastPress: 5)
        starts.pageDidCommit()
        XCTAssertEqual(own(&starts), .ask, "Back and Reload are no press on a link")
    }

    func testALoadCarriedOnKeepsItsStart() {
        var starts = PageDownloadStarts()
        starts.openedByPress()
        starts.willLoadAddress()
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        XCTAssertEqual(starts.load, .press, "a tab a pressed link opened")
        starts.carriesOn()
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        XCTAssertEqual(starts.load, .press)
        starts.willLoadAddress(byExtension: true)
        starts.decides(redirect: false, history: false, pressed: false, lastPress: nil)
        XCTAssertEqual(starts.verdict(isMainLoad: true, pressed: false, lastPress: nil), .ask, "an extension opened a file")
    }
}
