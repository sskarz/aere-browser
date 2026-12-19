@testable import Aere_Browser
import AppKit
import XCTest

/// Report Bug in a real window: the crash offer after an unclean quit, the card's "What's sent", sending through a relay (the
/// fixture server stands in for tools/bug-relay), the toast after an exception AppKit caught, the person's own report, and the
/// Settings switch. Bug class: a crash or failure that offers nothing, offers twice, sends something the card didn't show,
/// or a send that fails without saying so.
@MainActor
final class BugReportE2ETests: AereE2ETestCase {
    private var crashFolder: URL!
    private var center: BugReportCenter { BugReportCenter.shared }
    private let bundleID = "com.sanskarthapa.Aere-Browser"

    override func setUpWithError() throws {
        try super.setUpWithError()
        crashFolder = FileManager.default.temporaryDirectory.appendingPathComponent("bug-crashes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: crashFolder, withIntermediateDirectories: true)
        center.resetForTests()
        center.crashFolder = crashFolder
        center.processName = "Aere Browser"
        center.bundleID = bundleID
    }

    override func tearDownWithError() throws {
        center.resetForTests()
        try? FileManager.default.removeItem(at: crashFolder)
        try super.tearDownWithError()
    }

    private func writeCrash(incident: String = UUID().uuidString) throws {
        let header = #"{"app_name":"Aere Browser","app_version":"1.0.0","build_version":"991","bundleID":"\#(bundleID)","bug_type":"309","name":"Aere Browser","incident_id":"\#(incident)"}"#
        let body = #"""
        {"procName":"Aere Browser","exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
         "asi":{"libswiftCore.dylib":["Fatal error: Unexpectedly found nil while unwrapping an Optional value"]},
         "faultingThread":0,
         "threads":[{"triggered":true,"queue":"com.apple.main-thread","frames":[
           {"imageOffset":10,"symbol":"BrowserWindowController.performSwitch(to:)","symbolLocation":120,"imageIndex":0},
           {"imageOffset":20,"symbol":"-[NSApplication run]","symbolLocation":480,"imageIndex":1}]}],
         "usedImages":[{"name":"Aere Browser","path":"\/Users\/jane\/Applications\/Aere Browser.app\/Contents\/MacOS\/Aere Browser"},{"name":"AppKit"}]}
        """#
        try Data((header + "\n" + body).utf8).write(to: crashFolder.appendingPathComponent("Aere Browser-\(incident).ips"))
    }

    /// The relay's answer at /relay/v1/report.
    private func relayAnswers(status: Int, json: String) {
        fixtureServer.registerRoute("/relay/v1/report") { _ in
            .init(statusCode: status, statusText: "X", contentType: "application/json", body: Data(json.utf8))
        }
        center.relayURL = fixtureURL("/relay/v1/report")
    }

    private func card(in window: NSWindow) -> BugReportCard? {
        driver.findView(identifier: "aere.bugReportCard", in: window) as? BugReportCard
    }

    private func isSent(_ card: BugReportCard) -> Bool {
        if case .sent = card.phase { return true }
        return false
    }

    func testACrashIsOfferedOnceShowsWhatIsSentAndBecomesAnIssue() async throws {
        let window = try XCTUnwrap(driver.mainWindow())
        relayAnswers(status: 201, json: #"{"ok":true,"number":300,"url":"https://github.com/sskarz/aere-browser/issues/300","repeat":false}"#)
        try writeCrash(incident: "incident-1")

        let offered = await center.offerLastCrash(since: Date().addingTimeInterval(-30))
        XCTAssertTrue(offered)
        let card = try XCTUnwrap(card(in: window))
        XCTAssertEqual(card.titleLabel.stringValue, "Aere quit unexpectedly")
        XCTAssertTrue(card.introLabel.stringValue.contains("You don't need an account"))
        XCTAssertTrue(card.detailsScroll.isHidden, "What's sent starts folded")
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.details", in: window))
        XCTAssertFalse(card.detailsScroll.isHidden)
        let shown = card.detailsText.string
        XCTAssertTrue(shown.contains("BrowserWindowController.performSwitch(to:) + 120"), shown)
        XCTAssertTrue(shown.contains("Fatal error: Unexpectedly found nil"), shown)
        XCTAssertFalse(shown.contains("jane") || shown.contains("Users"), shown)

        card.descriptionBox.text = "Switching Spaces. Mail me at jane@example.com"
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.send", in: window))
        let sent = await waitUntil(timeout: 10) { self.isSent(card) }
        XCTAssertTrue(sent, card.statusLabel.stringValue)
        XCTAssertEqual(card.statusLabel.stringValue, "Thanks! Your report is issue #300 on GitHub.")
        XCTAssertFalse(card.viewIssueButton.isHidden)
        XCTAssertTrue(card.sendButton.isHidden)

        let request = try XCTUnwrap(fixtureServer.recordedRequests.last { $0.path == "/relay/v1/report" })
        XCTAssertEqual(request.method, "POST")
        let headers = Dictionary(uniqueKeysWithValues: request.headers.map { ($0.key.lowercased(), $0.value) })
        XCTAssertEqual(headers["x-aere-report"], "1")
        XCTAssertNil(headers["cookie"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(json["kind"] as? String, "crash")
        XCTAssertEqual(json["description"] as? String, "Switching Spaces. Mail me at <email>")
        XCTAssertEqual(json["summary"] as? String, "EXC_BREAKPOINT in BrowserWindowController.performSwitch(to:)")
        let body = String(decoding: request.body, as: UTF8.self)
        XCTAssertFalse(body.contains("jane") || body.contains("incident-1"), body)
        // Everything sent was on the card.
        for frame in ((json["problem"] as? [String: Any])?["frames"] as? [String]) ?? [] { XCTAssertTrue(shown.contains(frame), frame) }

        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.done", in: window))
        let gone = await waitUntil(timeout: 5) { self.card(in: window) == nil }
        XCTAssertTrue(gone)

        // The same crash isn't offered again (another launch would look again).
        let again = await center.offerLastCrash(since: Date().addingTimeInterval(-30))
        XCTAssertTrue(again)
        XCTAssertNil(self.card(in: window), "Offered once")
    }

    func testNoCrashReportOffersNothingAndASendThatFailsSaysWhy() async throws {
        let window = try XCTUnwrap(driver.mainWindow())
        let none = await center.offerLastCrash(since: Date().addingTimeInterval(-30))
        XCTAssertFalse(none, "Nothing yet: look again later")
        XCTAssertNil(card(in: window))

        relayAnswers(status: 429, json: #"{"ok":false,"error":"too many reports"}"#)
        try writeCrash()
        let offered = await center.offerLastCrash(since: Date().addingTimeInterval(-30))
        XCTAssertTrue(offered)
        let card = try XCTUnwrap(card(in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.send", in: window))
        let busy = await waitUntil(timeout: 10) { card.statusLabel.stringValue.contains("busy") }
        XCTAssertTrue(busy, card.statusLabel.stringValue)
        XCTAssertTrue(card.sendButton.isEnabled, "Send can be pressed again")

        relayAnswers(status: 400, json: #"{"ok":false,"error":"kind must be crash, problem or manual"}"#)
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.send", in: window))
        let refused = await waitUntil(timeout: 10) { card.statusLabel.stringValue.contains("kind must be") }
        XCTAssertTrue(refused, card.statusLabel.stringValue)

        // A relay that isn't there at all.
        center.relayURL = URL(string: "http://127.0.0.1:9/v1/report")
        center.urlSession = BugReportSender.ephemeralSession
        let reopened = center.present(center.lastPresented!, in: try XCTUnwrap(AereAppController.shared.currentBrowser))
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.send", in: window))
        let offline = await waitUntil(timeout: 25) { reopened.statusLabel.stringValue.contains("couldn't reach") }
        XCTAssertTrue(offline, reopened.statusLabel.stringValue)
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.cancel", in: window))
        let gone = await waitUntil(timeout: 5) { self.card(in: window) == nil }
        XCTAssertTrue(gone)
    }

    func testAnExceptionAppKitCaughtOffersReportBugOnce() async throws {
        let window = try XCTUnwrap(driver.mainWindow())
        ExceptionReporting.install()
        center.listensForExceptions = true
        let exception = NSException(name: .rangeException, reason: "index 9 beyond bounds for /Users/jane/x", userInfo: nil)
        NSApp.reportException(exception)
        let toastShown = await waitUntil(timeout: 5) { self.driver.findView(identifier: BugReportToast.identifier, in: window) != nil }
        XCTAssertTrue(toastShown, "AppKit's report reached Aere")
        XCTAssertTrue(driver.pressElement(identifier: "\(BugReportToast.identifier).report", in: window))
        let card = try XCTUnwrap(card(in: window))
        XCTAssertEqual(card.titleLabel.stringValue, "Something went wrong in Aere")
        XCTAssertEqual(card.report.kind, .problem)
        XCTAssertEqual(card.report.problem?.reason, "index 9 beyond bounds for <path>")
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.cancel", in: window))
        _ = await waitUntil(timeout: 5) { self.card(in: window) == nil }

        // The same failure again: no second toast this launch.
        let browser = try XCTUnwrap(AereAppController.shared.currentBrowser)
        func toasts() -> Int { browser.rootView.subviews.filter { $0 is BugReportToast }.count }
        let firstGone = await waitUntil(timeout: 5) { toasts() == 0 }
        XCTAssertTrue(firstGone, "Report Bug took the toast away")
        NSApp.reportException(exception)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }  // the offer's turn
        XCTAssertEqual(toasts(), 0, "Offered once a launch")
        XCTAssertNil(center.offerException(name: exception.name.rawValue, reason: exception.reason, stack: []))
        // At most three kinds a launch.
        XCTAssertNotNil(center.offerException(name: "Second", reason: nil, stack: []))
        XCTAssertNotNil(center.offerException(name: "Third", reason: nil, stack: []))
        XCTAssertNil(center.offerException(name: "Fourth", reason: nil, stack: []))
    }

    func testOffersCanBeTurnedOffAndTheOwnReportStillWorksWithoutARelay() async throws {
        let window = try XCTUnwrap(driver.mainWindow())
        let browser = try XCTUnwrap(AereAppController.shared.currentBrowser)
        AereSettings.shared.setOffersBugReports(false)
        defer { AereSettings.shared.setOffersBugReports(true) }
        try writeCrash()
        let offered = await center.offerLastCrash(since: Date().addingTimeInterval(-30))
        XCTAssertTrue(offered, "Nothing to look for")
        XCTAssertNil(card(in: window))
        XCTAssertNil(center.offerException(name: "Off", reason: nil, stack: []))

        // Help ▸ Report a Bug… (the Command Bar runs the same command), with no relay yet.
        center.relayURL = nil
        XCTAssertTrue(browser.availableCommands.contains(.reportBug))
        browser.run(.reportBug)
        let card = try XCTUnwrap(card(in: window))
        XCTAssertEqual(card.titleLabel.stringValue, "Report a Bug")
        XCTAssertTrue(card.sendButton.isHidden)
        XCTAssertFalse(card.githubButton.isHidden)
        card.descriptionBox.text = "Tabs vanish when I switch Spaces"
        XCTAssertTrue(driver.pressElement(identifier: "aere.bugReport.copy", in: window))
        let copied = URLCopier.pasteboard.string(forType: .string) ?? ""
        XCTAssertTrue(copied.hasPrefix("# [Report] Tabs vanish when I switch Spaces"), "A report of their own is titled by its first line: \(copied)")
        XCTAssertTrue(copied.contains("Tabs vanish when I switch Spaces"), copied)
        XCTAssertTrue(card.statusLabel.stringValue.hasPrefix("Copied."))
        card.cancelOperation(nil)
        let gone = await waitUntil(timeout: 5) { self.card(in: window) == nil }
        XCTAssertTrue(gone, "Esc closes it")
    }
}
