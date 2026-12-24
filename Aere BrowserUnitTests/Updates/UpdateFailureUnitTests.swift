@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class (#2411): Check for Updates failed on a moment without an answer, in Sparkle's words, which are the same for every
/// cause.
final class UpdateFailureUnitTests: AereUnitTestCase {
    private var center: AereUpdateCenter { .shared }

    override func setUpWithError() throws {
        try super.setUpWithError()
        center.resetForTests()
    }

    override func tearDownWithError() throws {
        center.checkAgain = nil
        center.resetForTests()
        try super.tearDownWithError()
    }

    /// As Sparkle wraps a feed it couldn't fetch.
    private func fetchFailure(_ cause: Error? = nil) -> NSError {
        let inner = NSError(domain: "SUSparkleErrorDomain", code: 2001, userInfo: cause.map { [NSUnderlyingErrorKey: $0 as NSError] } ?? [:])
        return NSError(domain: "SUSparkleErrorDomain", code: 2001,
                       userInfo: [NSLocalizedDescriptionKey: "An error occurred in retrieving update information. Please try again later.",
                                  NSUnderlyingErrorKey: inner])
    }

    func testTheCauseIsSaidInAFewWords() {
        XCTAssertEqual(AereUpdateCenter.message(for: fetchFailure(URLError(.notConnectedToInternet))), "You're offline. Connect, then check again.")
        XCTAssertEqual(AereUpdateCenter.message(for: fetchFailure(URLError(.cannotFindHost))), "The update server can't be reached. Try again in a minute.")
        XCTAssertEqual(AereUpdateCenter.message(for: fetchFailure()), "The update server didn't answer. Try again in a minute.")
        let unreadable = NSError(domain: "SUSparkleErrorDomain", code: 1000, userInfo: [NSLocalizedDescriptionKey: "The feed\n can't be read."])
        XCTAssertEqual(AereUpdateCenter.message(for: unreadable), "The feed can't be read.")
        XCTAssertFalse(AereUpdateCenter.isFetchFailure(unreadable), "trying again doesn't mend a damaged feed")
    }

    func testAFailedCheckTriesOnceMoreAndThenSaysSo() {
        var checks = 0, acknowledged = 0
        center.checkAgain = { checks += 1; return true }
        center.showChecking {}
        center.showFailure(fetchFailure(URLError(.timedOut))) { acknowledged += 1 }
        XCTAssertEqual(center.phase, .checking, "nothing is said yet")
        XCTAssertEqual(acknowledged, 1, "Sparkle can end its check")
        center.dismissInstallation()
        XCTAssertEqual(center.phase, .checking)
        center.runRetry()
        XCTAssertEqual(checks, 1)
        center.showChecking {}
        center.showFailure(fetchFailure(URLError(.timedOut))) { acknowledged += 1 }
        XCTAssertEqual(center.phase, .failed("The update server can't be reached. Try again in a minute."))
        center.runRetry()
        XCTAssertEqual(checks, 1, "only once")
    }

    func testARetryThatFindsAeresNewestIsAGoodAnswer() {
        center.checkAgain = { true }
        center.showChecking {}
        center.showFailure(fetchFailure()) {}
        center.dismissInstallation()
        center.runRetry()
        center.showChecking {}
        center.showUpToDate {}
        XCTAssertEqual(center.phase, .upToDate)
    }

    func testCancelEndsTheWaitingRetry() {
        var checks = 0
        center.checkAgain = { checks += 1; return true }
        center.showChecking {}
        center.showFailure(fetchFailure()) {}
        center.dismissInstallation()
        center.cancel()
        XCTAssertEqual(center.phase, .hidden)
        center.runRetry()
        XCTAssertEqual(checks, 0)
    }

    func testCancelJustBeforeTheRetryBeginsEndsItToo() {
        center.checkAgain = { true }
        center.showChecking {}
        center.showFailure(fetchFailure()) {}
        center.dismissInstallation()
        center.runRetry()
        center.cancel()
        var cancelled = 0
        center.showChecking { cancelled += 1 }
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(center.phase, .hidden)
        center.dismissInstallation()
        center.showChecking {}
        XCTAssertEqual(center.phase, .checking, "the next check is an ordinary one")
    }

    func testAFailureNobodyAskedAboutIsNotRetried() {
        var checks = 0
        center.checkAgain = { checks += 1; return true }
        center.showFailure(fetchFailure()) {}
        center.runRetry()
        XCTAssertEqual([checks, center.phase == .hidden ? 1 : 0], [0, 1])
    }
}
