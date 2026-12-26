@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: a Mac used only from elsewhere that never gets an update, one that restarts under somebody's hands or loses their
/// work, and an update that can't be started any more.
final class QuietUpdateUnitTests: AereUnitTestCase {
    private var center: AereUpdateCenter { .shared }

    override func setUpWithError() throws {
        try super.setUpWithError()
        center.resetForTests()
    }

    override func tearDownWithError() throws {
        AereUpdateCenter.quitSeconds = 90
        center.resetForTests()
        try super.tearDownWithError()
    }

    // MARK: When

    func testOnlyWhenNobodyWouldNotice() {
        typealias Look = QuietUpdate.Look
        func why(_ change: (inout Look) -> Void) -> QuietUpdate.Obstacle? {
            var look = Look()
            change(&look)
            return QuietUpdate.obstacle(look)
        }
        XCTAssertNil(why { _ in })
        XCTAssertEqual(why { $0.nobodyIsHere = false }, .personIsHere)
        XCTAssertEqual(why { $0.passingWindows = true }, .passingWindow)
        XCTAssertEqual(why { $0.sheets = true }, .sheet)
        XCTAssertEqual(why { $0.listening = true }, .listening)
        XCTAssertEqual(why { $0.downloads = true }, .download)
        XCTAssertEqual(why { $0.drafts = true }, .draft)
        XCTAssertEqual(why { $0.working = 2 }, .agentsWork(2))
        XCTAssertEqual(why { $0.guestsWork = true }, .agentsWork(0))
        XCTAssertEqual(why { $0.sincePress = 60 }, .usedFromAfar)
        XCTAssertEqual(why { $0.lookedAtFor = 60 }, .usedFromAfar)
        XCTAssertNil(why { $0.lookedAtFor = QuietUpdate.longestLook }, "a phone left open doesn't hold it up for good")
        XCTAssertEqual(why { $0.questions = 1 }, .questionsWait(1))
        XCTAssertEqual(why { $0.quietFor = 179 }, .justFinished)
        XCTAssertNil(why { $0.quietFor = 180 })
        XCTAssertEqual(why { $0.sinceLast = 3600 }, .lately)
        XCTAssertNil(why { $0.sinceLast = QuietUpdate.pause })
        XCTAssertEqual(why { $0.sinceRefusal = 600 }, .lately)
        XCTAssertNil(why { $0.sinceRefusal = QuietUpdate.pauseAfterRefusal })
    }

    /// Asked for on a phone it needn't be night, but still nothing is lost and nobody is interrupted.
    func testAskedForOnAPhoneItGoesInAsSoonAsNothingIsInTheWay() {
        func why(_ change: (inout QuietUpdate.Look) -> Void) -> QuietUpdate.Obstacle? {
            var look = QuietUpdate.Look()
            change(&look)
            return QuietUpdate.obstacle(look, asked: true)
        }
        XCTAssertNil(why { $0.nobodyIsHere = false; $0.sinceLast = 60; $0.quietFor = 21; $0.sinceRefusal = 61 })
        XCTAssertEqual(why { $0.isTouched = true }, .personIsHere)
        XCTAssertEqual(why { $0.quietFor = 19 }, .justFinished)
        XCTAssertEqual(why { $0.sinceRefusal = 59 }, .lately)
        XCTAssertEqual(why { $0.working = 1 }, .agentsWork(1))
        XCTAssertEqual(why { $0.questions = 1 }, .questionsWait(1))
        XCTAssertEqual(why { $0.drafts = true }, .draft)
        XCTAssertEqual(why { $0.downloads = true }, .download)
        XCTAssertEqual(why { $0.sheets = true }, .sheet)
        XCTAssertEqual(why { $0.passingWindows = true }, .passingWindow)
    }

    // MARK: An update that waits

    private func offerWaiting(_ asked: @escaping () -> Void) {
        center.showReadyOnQuit(.preview, install: asked)
    }

    func testAfterLaterItCanStillBeInstalled() {
        var asked = 0
        offerWaiting { asked += 1 }
        center.later()
        XCTAssertEqual(center.phase, .hidden)
        XCTAssertEqual(center.waitingOffer, .preview)
        XCTAssertTrue(center.showWaiting(), "Check for Updates… shows it again")
        XCTAssertEqual(center.phase, .ready)
        center.later()
        center.installWaiting()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(center.phase, .installing)
    }

    func testAQuitThatDidNotHappenOffersRestartAgain() {
        var asked = 0
        offerWaiting { asked += 1 }
        center.primary()
        center.quitWasRefused()
        XCTAssertEqual(center.phase, .ready)
        center.primary()
        XCTAssertEqual(asked, 2)
        // Sparkle has its own way to ask again once it began to install.
        var retried = 0
        center.showInstalling { retried += 1 }
        center.quitWasRefused()
        center.primary()
        XCTAssertEqual([asked, retried], [2, 1])
    }

    func testAnUpdateFromACheckCanBeRestartedAgainToo() {
        var answers: [AereUpdateCenter.Choice] = [], retried = 0
        center.showFound(.preview, downloaded: false, userInitiated: true, informationOnly: false) { answers.append($0) }
        center.primary()
        center.showReadyToRelaunch { answers.append($0) }
        center.primary()
        center.showInstalling { retried += 1 }
        center.quitWasRefused()
        XCTAssertEqual(center.phase, .ready)
        XCTAssertEqual(center.waitingOffer, .preview)
        center.primary()
        XCTAssertEqual(answers, [.install, .install])
        XCTAssertEqual(retried, 1)
    }

    /// The person asked for it, saw "Restart" and went away: it waits like any other.
    func testAnUpdateFromACheckWaitsToo() {
        var answers: [AereUpdateCenter.Choice] = []
        center.showFound(.preview, downloaded: false, userInitiated: true, informationOnly: false) { answers.append($0) }
        XCTAssertNil(center.waitingOffer, "it isn't here yet")
        center.primary()
        center.showReadyToRelaunch { answers.append($0) }
        XCTAssertTrue(center.canInstallWaiting)
        center.installWaiting()
        XCTAssertEqual(answers, [.install, .install])

        // Later answers Sparkle's question: only its next check can ask again.
        center.resetForTests()
        center.showFound(.preview, downloaded: true, userInitiated: false, informationOnly: false) { answers.append($0) }
        XCTAssertTrue(center.canInstallWaiting)
        center.later()
        XCTAssertEqual(answers.last, .dismiss)
        XCTAssertNil(center.waitingOffer)
        XCTAssertFalse(center.showWaiting())
    }

    /// Sparkle restarts at once for one it prepared earlier, without asking "install and relaunch?".
    func testARestartSparkleBeginsByItselfIsWatchedToo() async {
        AereUpdateCenter.quitSeconds = 0.05
        center.showFound(.preview, downloaded: true, userInitiated: true, informationOnly: false) { _ in }
        center.primary()
        center.showInstalling {}
        let isBack = await waitUntil(timeout: 5) { self.center.phase == .ready }
        XCTAssertTrue(isBack)
    }

    func testSparkleGivingUpMakesRoomForAnotherCheck() {
        offerWaiting {}
        center.cycleFailed()
        XCTAssertEqual(center.phase, .hidden)
        XCTAssertFalse(center.showWaiting())
    }

    /// A card nobody closes would keep Sparkle from ever looking again.
    func testAFailureWithNobodyThereClosesByItself() {
        center.showFound(.preview, downloaded: true, userInitiated: false, informationOnly: false) { _ in }
        center.installWaiting()
        var acknowledged = 0
        center.showFailure(URLError(.cannotWriteToFile)) { acknowledged += 1 }
        XCTAssertEqual(acknowledged, 1)
        XCTAssertEqual(center.phase, .hidden)
        // The person's own press shows what went wrong.
        center.showFound(.preview, downloaded: true, userInitiated: false, informationOnly: false) { _ in }
        center.primary()
        center.showFailure(URLError(.cannotWriteToFile)) { acknowledged += 1 }
        XCTAssertEqual(acknowledged, 1)
        XCTAssertNotEqual(center.phase, .hidden)
    }

    /// AppKit refuses to quit under a sheet without telling anybody.
    func testAQuitNobodyAnsweredIsNoticed() async {
        AereUpdateCenter.quitSeconds = 0.05
        offerWaiting {}
        center.primary()
        XCTAssertEqual(center.phase, .installing)
        let isBack = await waitUntil(timeout: 5) { self.center.phase == .ready }
        XCTAssertTrue(isBack)
    }

    func testNothingWaitsOnceSparkleIsDoneOrFoundANewerOne() {
        offerWaiting {}
        center.dismissInstallation()
        XCTAssertNil(center.waitingOffer)
        XCTAssertFalse(center.showWaiting())
        var old = 0, new = 0
        offerWaiting { old += 1 }
        offerWaiting { new += 1 }
        center.primary()
        XCTAssertEqual([old, new], [0, 1])
    }

    func testOnlyTheUpdatesOwnStartComesUpPutAway() {
        let defaults = AereSettings.shared.defaults
        defer { defaults.removeObject(forKey: QuietUpdate.returnsAwayKey) }
        XCTAssertFalse(QuietUpdate.shared.takeReturnsAway())
        defaults.set(Date(), forKey: QuietUpdate.returnsAwayKey)
        XCTAssertTrue(QuietUpdate.shared.takeReturnsAway())
        XCTAssertFalse(QuietUpdate.shared.takeReturnsAway(), "asked once")
        defaults.set(Date().addingTimeInterval(-QuietUpdate.returnsWithin - 1), forKey: QuietUpdate.returnsAwayKey)
        XCTAssertFalse(QuietUpdate.shared.takeReturnsAway(), "the person opened Aere much later")
    }

    // MARK: The login item

    private final class FakeLogin {
        var isOn = false
        var refuses = false
        var calls: [String] = []
        var service: OpensAtLogin.Service {
            .init(isOn: { self.isOn },
                  turnOn: {
                      self.calls.append("on")
                      if self.refuses { throw URLError(.unknown) }
                      self.isOn = true
                  },
                  turnOff: { self.calls.append("off"); self.isOn = false })
        }
    }

    private func loginDefaults() throws -> UserDefaults {
        let name = "aere.tests.login.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    func testAereAsksOnceAndTakesBackOnlyItsOwnLoginItem() throws {
        let defaults = try loginDefaults(), login = FakeLogin()
        func follow(_ wanted: Bool) { OpensAtLogin.follow(wanted: wanted, defaults: defaults, service: login.service) }
        follow(false)
        XCTAssertEqual(login.calls, [])
        follow(true)
        follow(true)
        XCTAssertEqual(login.calls, ["on"])
        // Turned off in System Settings: the next launches leave it.
        login.isOn = false
        follow(true)
        XCTAssertEqual(login.calls, ["on"])
        follow(false)
        XCTAssertEqual(login.calls, ["on"], "nothing of Aere's is left to take back")
        follow(true)
        follow(false)
        XCTAssertEqual(login.calls, ["on", "on", "off"])
    }

    func testAPersonsOwnLoginItemStays() throws {
        let defaults = try loginDefaults(), login = FakeLogin()
        login.isOn = true
        OpensAtLogin.follow(wanted: true, defaults: defaults, service: login.service)
        OpensAtLogin.follow(wanted: false, defaults: defaults, service: login.service)
        XCTAssertEqual(login.calls, [])
        XCTAssertTrue(login.isOn)
    }

    func testARefusedLoginItemIsAskedForAgain() throws {
        let defaults = try loginDefaults(), login = FakeLogin()
        login.refuses = true
        OpensAtLogin.follow(wanted: true, defaults: defaults, service: login.service)
        login.refuses = false
        OpensAtLogin.follow(wanted: true, defaults: defaults, service: login.service)
        XCTAssertEqual(login.calls, ["on", "on"])
        XCTAssertTrue(login.isOn)
    }
}
