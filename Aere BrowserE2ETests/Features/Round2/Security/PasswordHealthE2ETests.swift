//
//  PasswordHealthE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Security round 2026-12-10) Compromised, reused and weak passwords.
//
//  User story (written first; docs/features/security-2026-12-10.md section 3):
//   1. I have saved logins: one on the shop I use (its password is in a breach), the same password on a forum and a
//      newsletter site, and an old "sunshine" one. I open Passwords from the Command Bar: Reused and Weak are marked
//      already; the summary says I haven't checked for compromised passwords yet.
//   2. I press "Check Passwords". Aere asks the breach service about each password by a 5-character hash prefix only;
//      the shop's login is marked Compromised, the summary counts each kind.
//   3. I press "Change Password" on the shop's row: a new tab opens the site's change-password page. I type a new
//      password and submit; Aere offers to update the saved one and I press Update.
//   4. Back in Passwords the shop's Compromised marker is gone (the new password was checked quietly).
//   5. Offline, or the service fails: the card says why and nothing is marked compromised. Pressing Check twice runs one
//      check.
//   6. After a relaunch the marks are still there; another profile has its own; incognito never checks; deleting a
//      profile forgets its marks. The weekly background check runs only on AC power with the setting on.
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

@MainActor
final class PasswordHealthE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        PwnedPasswords.setBaseForTests(nil)
        PasswordHealthScheduler.resetForTests()
        PasswordImport.resetForTests()
        try super.tearDownWithError()
    }

    private let breached = "Tr0ub4dor&3-shop"
    private let shared = "Shared-Pass-2026!x"
    private let weak = "sunshine"
    private let fresh = "Kq7-vRt9-Wm2p-Xz4n"

    // MARK: 1–4. Check, markers, Change Password, marker clears

    func testCheckPasswordsMarksCompromisedReusedAndWeakAndChangingItClearsTheMarker() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        pwRegisterPages()
        let manager = try pwManager
        let origin = pwOrigin
        pwServeRanges(breached: [breached: 4_242], all: [breached, shared, weak, fresh, "Same-Site-Pass-77"])
        try await pwSave("shopper", breached, origin: origin)
        try await pwSave("reader", shared, origin: "https://forum.example")
        try await pwSave("reader", shared, origin: "https://news.example.org")
        try await pwSave("old", weak, origin: "https://old.example")
        // The same password twice on one site (two user names) is not reuse.
        try await pwSave("one", "Same-Site-Pass-77", origin: "https://mail.example.com")
        try await pwSave("two", "Same-Site-Pass-77", origin: "https://www.example.com")

        var card = try await pwOpenPasswordsCard(in: window)
        let host = PasswordPolicy.displayHost(ofOrigin: origin)
        XCTAssertEqual(pwMarkers(card), ["reader@forum.example": "reused", "reader@news.example.org": "reused", "old@old.example": "weak"],
                       "Reused and weak are local: shown before any check")
        XCTAssertTrue(card.healthSummaryLabel.stringValue.hasPrefix("Not checked for compromised passwords yet. 2 reused, 1 weak."),
                      card.healthSummaryLabel.stringValue)
        XCTAssertEqual(pwRangeRequests().count, 0, "Opening the card sends nothing")

        // Check Passwords.
        let before = manager.health.completedChecks
        try pwPress("aere.passwordsCheckButton", in: window)
        let done = await waitUntil(timeout: 15) { manager.health.completedChecks > before }
        XCTAssertTrue(done, "The check finished")
        let marked = await waitUntil { self.pwMarkers(card)["shopper@\(host)"] == "compromised" }
        XCTAssertTrue(marked, "\(pwMarkers(card)) events \(manager.events.suffix(4)) status \(card.statusLabel.stringValue) "
                      + "requests \(pwRangeRequests().map(\.path)) shopper \(host) rows \(card.rows.map { "\($0.login.username)@\($0.login.host)" })")
        XCTAssertEqual(pwMarkers(card).count, 4)
        XCTAssertTrue(card.healthSummaryLabel.stringValue.hasPrefix("Checked today. 1 compromised, 2 reused, 1 weak."),
                      card.healthSummaryLabel.stringValue)
        XCTAssertTrue(card.statusLabel.stringValue.hasPrefix("Checked 6 passwords"), card.statusLabel.stringValue)
        let shopRow = try XCTUnwrap(card.rows.first { $0.login.username == "shopper" })
        XCTAssertFalse(shopRow.changeButton.isHidden, "Flagged rows offer Change Password")
        XCTAssertTrue(try XCTUnwrap(card.rows.first { $0.login.username == "one" }).changeButton.isHidden)

        // What went over the wire: 5-character prefixes only, padded, each prefix once.
        let requests = pwRangeRequests()
        let prefixes = requests.map { String($0.path.dropFirst("/hibp/range/".count)) }
        let expected = Set([breached, shared, weak, "Same-Site-Pass-77"].map { String(Self.pwSHA1($0).prefix(5)) })
        XCTAssertEqual(Set(prefixes), expected)
        XCTAssertEqual(prefixes.count, expected.count, "Each prefix asked once")
        XCTAssertTrue(requests.allSatisfy { $0.headers["add-padding"] == "true" }, "Add-Padding: true")
        XCTAssertTrue(requests.allSatisfy { $0.headers["cookie"] == nil && $0.headers["authorization"] == nil })
        XCTAssertTrue(prefixes.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isHexDigit) })
        try pwAssertNoLeak([breached, shared, weak, fresh], in: window)

        // Change Password opens the site's change-password page in a new tab.
        let tabsBefore = try browser.workspace.items.count
        try pwPress(shopRow.changeButton.identifier!.rawValue, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.passwordsCard", in: window), "The card closes")
        let tab = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: tab, title: "PW Change")
        XCTAssertTrue(loaded, "Redirected to the change page")
        XCTAssertEqual(try browser.workspace.items.count, tabsBefore + 1, "A new tab")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/.well-known/change-password"), 1)

        // The user changes the password; Update.
        try await pwType("shopper", into: "#user", in: tab, window: window)
        try await pwType(fresh, into: "#pass", in: tab, window: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 8) { tab.state.passwordOffer != nil }
        XCTAssertEqual(tab.state.passwordOffer?.kind, .update)
        await waitUntilTakesAnswers("aere.passwordSaveButton", in: window)
        try pwPress("aere.passwordSaveButton", in: window)
        let updated = await waitUntilAsync { (try? await self.pwStored("shopper", origin: origin)) == fresh }
        XCTAssertTrue(updated)

        // The marker clears; the new password was checked quietly (one request for its prefix).
        let rangeCount = pwRangeRequests().count
        card = try await pwOpenPasswordsCard(in: window)
        let cleared = await waitUntil { self.pwMarkers(card)["shopper@\(host)"] == nil }
        XCTAssertTrue(cleared, "\(pwMarkers(card))")
        let rechecked = await waitUntil { manager.events.contains { $0.hasPrefix("health rechecked 1 compromised=0") } }
        XCTAssertTrue(rechecked, "\(manager.events.suffix(4))")
        XCTAssertEqual(pwRangeRequests().count, rangeCount + 1)
        XCTAssertEqual(pwRangeRequests().last?.path, "/hibp/range/\(Self.pwSHA1(fresh).prefix(5))")
        XCTAssertTrue(card.healthSummaryLabel.stringValue.contains("2 reused, 1 weak"), card.healthSummaryLabel.stringValue)
        XCTAssertFalse(card.healthSummaryLabel.stringValue.contains("compromised,"))
        try pwAssertNoLeak([breached, fresh], in: window)

        // Changing the password back to the breached one is caught by the quiet re-check too.
        try pwPress("aere.passwordsCheckButton", in: window) // a full check settles the state first
        _ = await waitUntil(timeout: 15) { !(card.healthReport.isChecking) && manager.health.completedChecks > before + 1 }
        await manager.backend.save(profileID: try browser.currentSpace.profileID, origin: origin, username: "shopper", password: breached)
        card.reloadLogins()
        let flaggedAgain = await waitUntil(timeout: 10) { self.pwMarkers(card)["shopper@\(host)"] == "compromised" }
        XCTAssertTrue(flaggedAgain, "\(pwMarkers(card))")
    }

    // MARK: 5. Failures

    func testAFailedCheckSaysWhyAndMarksNothingAndTwoPressesRunOneCheck() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        let manager = try pwManager
        try await pwSave("shopper", breached, origin: "https://shop.example")
        try await pwSave("other", "Unrelated-Strong-91x", origin: "https://other.example")
        let all = [breached, "Unrelated-Strong-91x"]

        // The service answers 503.
        pwServeRanges(breached: [breached: 9], all: all, status: 503)
        let card = try await pwOpenPasswordsCard(in: window)
        try pwPress("aere.passwordsCheckButton", in: window)
        var failed = await waitUntil(timeout: 15) { card.statusLabel.stringValue.hasPrefix("Couldn't check") }
        XCTAssertTrue(failed, card.statusLabel.stringValue)
        XCTAssertEqual(card.statusLabel.stringValue,
                       "Couldn't check for compromised passwords: the service answered 503. Nothing was marked.")
        _ = await waitUntil { card.healthSummaryLabel.stringValue.hasPrefix("Couldn't check") }
        XCTAssertTrue(card.healthSummaryLabel.stringValue.contains("Nothing was marked compromised"), card.healthSummaryLabel.stringValue)
        XCTAssertEqual(pwMarkers(card), [:], "Nothing marked")
        XCTAssertTrue(AereSettings.shared.passwordCompromisedMarks(profileID: try browser.currentSpace.profileID).isEmpty)

        // A body that isn't a range list (a captive portal's HTML page).
        pwServeRanges(breached: [:], all: all, body: "<html><body>Sign in to the Wi-Fi</body></html>")
        try pwPress("aere.passwordsCheckButton", in: window)
        failed = await waitUntil(timeout: 15) { card.statusLabel.stringValue.contains("the service's answer wasn't readable") }
        XCTAssertTrue(failed, card.statusLabel.stringValue)
        XCTAssertEqual(pwMarkers(card), [:])

        // No server at all (connection refused): offline.
        PwnedPasswords.setBaseForTests(URL(string: "http://127.0.0.1:9/hibp")!)
        try pwPress("aere.passwordsCheckButton", in: window)
        failed = await waitUntil(timeout: 15) {
            card.statusLabel.stringValue.hasPrefix("Couldn't check") && card.checkButton.isEnabled
                && manager.events.last?.hasPrefix("health failed") == true
        }
        XCTAssertTrue(failed, card.statusLabel.stringValue)
        XCTAssertEqual(pwMarkers(card), [:])

        // The service works again: two quick presses run one check, and the breached login is marked.
        pwServeRanges(breached: [breached: 9], all: all)
        fixtureServer.clearRequests()
        let checks = manager.health.completedChecks
        try pwPress("aere.passwordsCheckButton", in: window)
        card.checkClicked() // a second press while it runs (the button is disabled; a stray call is ignored too)
        let finished = await waitUntil(timeout: 15) { manager.health.completedChecks > checks && card.checkButton.isEnabled }
        XCTAssertTrue(finished)
        try await quietPeriod()
        XCTAssertEqual(manager.health.completedChecks, checks + 1, "One check")
        XCTAssertEqual(pwRangeRequests().count, 2, "One request per prefix")
        let marked = await waitUntil { self.pwMarkers(card)["shopper@shop.example"] == "compromised" }
        XCTAssertTrue(marked, "\(pwMarkers(card))")
        // Under tests without a fake server nothing can reach the real service.
        PwnedPasswords.setBaseForTests(nil)
        XCTAssertNil(PwnedPasswords.base, "The real service is unreachable from tests unless the opt-in run asks for it")
        let ran = await manager.checkPasswords(profileID: try browser.currentSpace.profileID)
        XCTAssertFalse(ran)
        XCTAssertEqual(manager.health.profiles[try browser.currentSpace.profileID]?.lastError, "the service isn't reachable from tests")
        saveSnapshot(window: window, "pw-health-dark")
        try pwAssertNoLeak(all, in: window)
    }

    // MARK: 6. Relaunch, profiles, incognito, background

    func testMarksSurviveARelaunchStayInTheirProfileAndNeverRunInIncognito() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var manager = try pwManager
        let personal = try browser.currentSpace.profileID
        pwServeRanges(breached: [breached: 3], all: [breached])
        try await pwSave("shopper", breached, origin: "https://shop.example")
        let ok = await manager.checkPasswords(profileID: personal)
        XCTAssertTrue(ok)
        // The marks in the defaults are keyed HMAC-SHA256 marks, never the user name, password, hash, or unsalted SHA-256.
        let marks = AereSettings.shared.passwordCompromisedMarks(profileID: personal)
        XCTAssertEqual(marks.count, 1)
        XCTAssertTrue(marks.keys.allSatisfy { PasswordManager.isCurrentHealthMark($0) })
        let legacyShopper = PasswordManager.legacyHealthMark(ofID: PasswordPolicy.key(origin: "https://shop.example", username: "shopper"))
        XCTAssertNil(marks[legacyShopper])
        XCTAssertFalse(marks.keys.contains { $0.contains("shopper") || $0.contains("shop.example") })

        // A second profile: its own (empty) marks, its own check.
        let (work, space) = try makeWorkSpace(in: try browser)
        try browser.switchToSpace(space.id)
        try await pwSave("worker", breached, origin: "https://shop.example", profileID: work.id)
        var card = try await pwOpenPasswordsCard(in: window)
        XCTAssertEqual(card.healthProfileID, work.id)
        XCTAssertEqual(pwMarkers(card), [:], "Another profile's check doesn't mark this one")
        XCTAssertTrue(card.healthSummaryLabel.stringValue.hasPrefix("Not checked"), card.healthSummaryLabel.stringValue)
        try browser.dismissOverlay()

        // Incognito never checks and never opens the card.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let before = manager.events.count
        let refused = await manager.checkPasswords(profileID: incognito.currentSpace.profileID, isIncognito: true)
        XCTAssertFalse(refused)
        XCTAssertEqual(manager.events.dropFirst(before).last, "health refused incognito")
        incognito.showPasswords()
        XCTAssertNil(driver.findView(identifier: "aere.passwordsCard", in: try XCTUnwrap(incognito.window)))
        incognito.window?.close()

        // Deleting the Work profile forgets its marks.
        _ = await manager.checkPasswords(profileID: work.id)
        XCTAssertFalse(AereSettings.shared.passwordCompromisedMarks(profileID: work.id).isEmpty)
        try browser.switchToSpace(try XCTUnwrap(browser.workspace.spaces.first { $0.profileID == personal }).id)
        try browser.workspace.deleteProfile(work.id)
        XCTAssertTrue(AereSettings.shared.passwordCompromisedMarks(profileID: work.id).isEmpty)

        // Relaunch: the mark is still there without asking the service again.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        manager = try pwManager
        pwServeRanges(breached: [breached: 3], all: [breached])
        fixtureServer.clearRequests()
        card = try await pwOpenPasswordsCard(in: window)
        XCTAssertEqual(pwMarkers(card), ["shopper@shop.example": "compromised"])
        XCTAssertTrue(card.healthSummaryLabel.stringValue.hasPrefix("Checked today. 1 compromised."), card.healthSummaryLabel.stringValue)
        try await quietPeriod()
        XCTAssertEqual(pwRangeRequests().count, 0, "No request after a relaunch")
    }

    func testTheWeeklyBackgroundCheckRunsOnlyOnACPowerWithTheSettingOnAndAtMostWeekly() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let manager = try pwManager
        let profileID = try browser.currentSpace.profileID
        pwServeRanges(breached: [breached: 1], all: [breached])
        try await pwSave("shopper", breached, origin: "https://shop.example")
        let settings = AereSettings.shared
        XCTAssertTrue(settings.passwordsCheckCompromised, "On by default")

        XCTAssertEqual(PasswordHealthScheduler.reasonNotDue(), "tests", "Off under the test host unless a test opts in")
        let skipped = await PasswordHealthScheduler.runIfDue()
        XCTAssertFalse(skipped)
        PasswordHealthScheduler.enabledUnderTests = true
        PasswordHealthScheduler.profileIDs = { [profileID] }

        var onAC = false
        PasswordHealthScheduler.isOnACPower = { onAC }
        XCTAssertEqual(PasswordHealthScheduler.reasonNotDue(), "battery")
        settings.passwordsCheckCompromised = false
        XCTAssertEqual(PasswordHealthScheduler.reasonNotDue(), "off")
        settings.passwordsCheckCompromised = true
        onAC = true
        XCTAssertNil(PasswordHealthScheduler.reasonNotDue())

        let now = Date()
        let ran = await PasswordHealthScheduler.runIfDue(now: now)
        XCTAssertTrue(ran)
        XCTAssertEqual(PasswordHealthScheduler.runs, 1)
        XCTAssertTrue(manager.events.contains("health checked 1 compromised=1 quiet"), "\(manager.events.suffix(3))")
        XCTAssertEqual(settings.passwordsLastCompromisedCheck?.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(settings.passwordCompromisedMarks(profileID: profileID).count, 1)

        // Not again within a week; due again after one.
        XCTAssertEqual(PasswordHealthScheduler.reasonNotDue(now: now.addingTimeInterval(6 * 24 * 3600)), "recent")
        XCTAssertNil(PasswordHealthScheduler.reasonNotDue(now: now.addingTimeInterval(7 * 24 * 3600 + 1)))

        // A failed run is retried after 6 hours, not every tick.
        settings.passwordsLastCompromisedCheck = nil
        PwnedPasswords.setBaseForTests(URL(string: "http://127.0.0.1:9/hibp")!)
        let later = now.addingTimeInterval(8 * 24 * 3600)
        let failed = await PasswordHealthScheduler.runIfDue(now: later)
        XCTAssertFalse(failed)
        XCTAssertNil(settings.passwordsLastCompromisedCheck)
        XCTAssertEqual(PasswordHealthScheduler.reasonNotDue(now: later.addingTimeInterval(3600)), "retry")
        XCTAssertNil(PasswordHealthScheduler.reasonNotDue(now: later.addingTimeInterval(6 * 3600 + 1)))
        XCTAssertEqual(settings.passwordCompromisedMarks(profileID: profileID).count, 1, "A failed run keeps the earlier marks")
    }

    // MARK: Rules

    func testWeakAndReusedRulesAndTheRangeParser() throws {
        for weak in ["sunshine", "Password1", "P@ssw0rd", "abc", "12345678", "abcdefgh", "87654321", "qwertyui", "aaaaaaaaaaaa",
                     "ababababab", "lowercaseo", "ALLUPPERCAS"] {
            XCTAssertTrue(PasswordStrengthRules.isWeak(weak), weak)
        }
        for strong in ["Kq7-vRt9-Wm2p-Xz4n", "correct horse battery staple", "Tr0ub4dor&3-shop", "aB3$eF6&"] {
            XCTAssertFalse(PasswordStrengthRules.isWeak(strong), strong)
        }
        let reused = PasswordStrengthRules.reusedIDs([
            (id: "a", origin: "https://mail.example.com", password: "x"),
            (id: "b", origin: "https://www.example.com", password: "x"),
            (id: "c", origin: "http://127.0.0.1:8080", password: "y"),
            (id: "d", origin: "http://127.0.0.1:9090", password: "y"),
            (id: "e", origin: "https://a.example", password: "z"),
            (id: "f", origin: "http://localhost:8080", password: "z"),
        ])
        XCTAssertEqual(reused, ["e", "f"], "Same site (subdomains, ports) is not reuse; different sites are")

        // The SHA-1 split, and range answers (CRLF / LF, padding count 0, malformed).
        let hash = PwnedHash(password: "password")
        XCTAssertEqual(hash.prefix + hash.suffix, "5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8")
        XCTAssertEqual(PwnedPasswords.parse(Data("1E4C9B93F3F0682250B6CF8331B7EE68FD8:9545824\r\nAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:0\r\n".utf8)),
                       ["1E4C9B93F3F0682250B6CF8331B7EE68FD8"])
        XCTAssertEqual(PwnedPasswords.parse(Data("1e4c9b93f3f0682250b6cf8331b7ee68fd8:2\n".utf8)), ["1E4C9B93F3F0682250B6CF8331B7EE68FD8"])
        XCTAssertEqual(PwnedPasswords.parse(Data("\u{FEFF}1E4C9B93F3F0682250B6CF8331B7EE68FD8:3\r\n".utf8)),
                       ["1E4C9B93F3F0682250B6CF8331B7EE68FD8"], "A byte order mark is ignored")
        XCTAssertNil(PwnedPasswords.parse(Data("\u{FF11}E4C9B93F3F0682250B6CF8331B7EE68FD8:3".utf8)), "ASCII hex only")
        XCTAssertNil(PwnedPasswords.parse(Data("<html>".utf8)))
        XCTAssertNil(PwnedPasswords.parse(Data()))
        XCTAssertNil(PwnedPasswords.parse(Data("1E4C9B93F3F0682250B6CF8331B7EE68FD8:-1\r\n".utf8)))
        XCTAssertNil(PwnedPasswords.parse(Data([0xFF, 0xFE, 0x00])))
        XCTAssertEqual(PasswordManager.changePasswordURL(for: SavedLogin(origin: "https://shop.example", username: "a",
                                                                         created: Date(), modified: Date()))?.absoluteString,
                       "https://shop.example/.well-known/change-password")
        XCTAssertEqual(PasswordManager.changePasswordURL(for: SavedLogin(origin: "http://127.0.0.1:8080", username: "a",
                                                                         created: Date(), modified: Date()))?.absoluteString,
                       "http://127.0.0.1:8080/.well-known/change-password")
    }
}
