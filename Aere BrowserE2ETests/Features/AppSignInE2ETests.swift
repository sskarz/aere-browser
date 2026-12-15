@testable import Aere_Browser
import AppKit
import AuthenticationServices
import Foundation
import WebKit
import XCTest

/// Sign-in Slip (2026-12-14): another app's `ASWebAuthenticationSession` sign-in in Aere's own small window. Driven
/// through `AppSignInCenter` with a fake request (the system's request can't be made outside AuthenticationServices),
/// against fixture pages that end at the callback by a server redirect, by script, through a pop-up's opener and at an
/// http(s) callback path; Cancel, closing and the app's own cancel; private sign-ins; several at once; extra headers;
/// requests that wait for the store; and a launch made only for a sign-in.
@MainActor
final class AppSignInE2ETests: AereE2ETestCase {
    /// A request as macOS would hand it over, recording every answer.
    final class FakeRequest: AppSignInRequesting {
        let requestID = UUID()
        let url: URL
        let callback: AppSignInCallback
        let shouldUseEphemeralSession: Bool
        let additionalHeaderFields: [String: String]
        private(set) var completions: [URL] = []
        private(set) var cancellations: [Error] = []
        var answers: Int { completions.count + cancellations.count }
        var cancelCode: ASWebAuthenticationSessionError.Code? {
            (cancellations.first as? ASWebAuthenticationSessionError)?.code
        }

        init(url: URL, callback: AppSignInCallback = .system(.customScheme("aeretest")), ephemeral: Bool = false,
             headers: [String: String] = [:]) {
            self.url = url
            self.callback = callback
            shouldUseEphemeralSession = ephemeral
            additionalHeaderFields = headers
        }

        func complete(withCallbackURL url: URL) { completions.append(url) }
        func cancel(withError error: Error) { cancellations.append(error) }
    }

    var center: AppSignInCenter { AppSignInCenter.shared }

    override func setUpWithError() throws {
        try super.setUpWithError()
        MainActor.assumeIsolated {
            AppSignInCenter.shared.resetForTesting()
            AppSignInCenter.shared.requestingAppName = { "Test App" }
        }
    }

    override func tearDownWithError() throws {
        MainActor.assumeIsolated { AppSignInCenter.shared.resetForTesting() }
        try super.tearDownWithError()
    }

    // MARK: Fixtures

    private func registerSignInRoutes() {
        fixtureServer.registerRoute("/signin-302") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "aeretest://done?code=302&state=s1"], body: Data())
        }
        fixtureServer.registerRoute("/signin-js") { _ in
            .html("""
                <!doctype html><title>Signing</title><p id="p">Redirecting by script</p>
                <script>setTimeout(() => { location.href = 'aeretest://done?code=js'; }, 50);</script>
                """)
        }
        fixtureServer.registerRoute("/signin-path") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": "/oauth/done?code=path"], body: Data())
        }
        fixtureServer.registerRoute("/oauth/done") { _ in .html("<!doctype html><title>Callback page</title>") }
        fixtureServer.registerRoute("/signin-wait") { _ in
            .html("""
                <!doctype html><title>Sign in</title>
                <button id="go" style="position:fixed;left:0;top:0;width:100%;height:100%">Sign in with Popup</button>
                <script>
                  document.getElementById('go').onclick = () => { window.open('/signin-popup-child', 'p', 'width=400,height=500'); };
                  window.addEventListener('message', (e) => { if (e.data === 'signed-in') location.href = 'aeretest://done?via=popup'; });
                </script>
                """)
        }
        fixtureServer.registerRoute("/signin-popup-child") { _ in
            .html("<!doctype html><title>Popup sign-in</title><p id=\"has-opener\"></p>"
                + "<script>document.getElementById('has-opener').textContent = String(!!window.opener);</script>")
        }
        fixtureServer.registerRoute("/signin-cookie") { request in
            .html("""
                <!doctype html><title>Cookie page</title><p id="sent">\(request.headers["Cookie"] ?? request.headers["cookie"] ?? "")</p>
                """, headers: ["Set-Cookie": "\(request.query.replacingOccurrences(of: "c=", with: ""))=set; Path=/"])
        }
        let crossOrigin = fixtureURL("/signin-headers-next", secondary: true).absoluteString
        fixtureServer.registerRoute("/signin-headers") { _ in
            .init(statusCode: 302, statusText: "Found", headers: ["Location": crossOrigin], body: Data())
        }
        fixtureServer.registerRoute("/signin-headers-next") { _ in .html("<!doctype html><title>Next</title>") }
    }

    private func slip(for request: FakeRequest) throws -> AppSignInWindowController {
        try XCTUnwrap(center.slips.first { $0.requestID == request.requestID }, "No slip for the request")
    }

    private func waitForAnswer(_ request: FakeRequest, timeout: TimeInterval = 20) async -> Bool {
        await waitUntil(timeout: timeout) { request.answers > 0 }
    }

    private func waitForSlipToClose(_ request: FakeRequest) async -> Bool {
        await waitUntil { !self.center.slips.contains { $0.requestID == request.requestID } }
    }

    private var slipWindows: [NSWindow] {
        NSApp.windows.filter { $0.identifier?.rawValue == "aere.appSignInWindow" && $0.isVisible }
    }

    // MARK: Tests

    /// A server redirect, a script redirect and an http(s) callback path all end the sign-in with the whole address,
    /// once; the callback page itself is never loaded; the slip shows the app, the site and its own tab only.
    func testSignInEndsAtTheCallbackByRedirectScriptAndPath() async throws {
        registerSignInRoutes()
        let browser = try browser
        let windowsBefore = app.browserControllers.count

        try await scenario("server redirect to a custom scheme") {
            let request = FakeRequest(url: fixtureURL("/signin-302"))
            center.begin(request)
            let answered = await waitForAnswer(request)
            XCTAssertTrue(answered, "The 302 to the callback should complete the request")
            XCTAssertEqual(request.completions.map(\.absoluteString), ["aeretest://done?code=302&state=s1"])
            XCTAssertTrue(request.cancellations.isEmpty, "Answered once: no cancel after the slip closed")
            let closed = await waitForSlipToClose(request)
            XCTAssertTrue(closed)
            XCTAssertEqual(request.answers, 1)
        }

        try await scenario("script redirect, and what the slip shows") {
            let request = FakeRequest(url: fixtureURL("/signin-js"))
            center.begin(request)
            let slip = try slip(for: request)
            let window = try XCTUnwrap(slip.window)
            XCTAssertEqual(window.title, "Signing in to 127.0.0.1")
            let title = try XCTUnwrap(driver.findView(identifier: "aere.appSignInTitle", in: window) as? NSTextField)
            XCTAssertEqual(title.stringValue, "Signing in to 127.0.0.1")
            let hint = try XCTUnwrap(driver.findView(identifier: "aere.appSignInAppHint", in: window) as? NSTextField)
            XCTAssertFalse(hint.isHidden)
            XCTAssertEqual(hint.stringValue, "Started while Test App was in front. Aere can't tell which app asked.")
            XCTAssertNotNil(driver.findView(identifier: "aere.appSignInCancelButton", in: window))
            let site = try XCTUnwrap(driver.findView(identifier: "aere.appSignInSite", in: window) as? NSTextField)
            XCTAssertEqual(site.stringValue, "127.0.0.1")
            // Its own tab: no sidebar row, never agent-controlled, the person's profile.
            XCTAssertNil(try workspace.items[slip.tab.id])
            XCTAssertNil(slip.tab.state.agentControl)
            XCTAssertEqual(slip.tab.profile, try XCTUnwrap(browser.currentProfile).tabProfile)
            let answered = await waitForAnswer(request)
            XCTAssertTrue(answered)
            XCTAssertEqual(request.completions.map(\.absoluteString), ["aeretest://done?code=js"])
            let closed = await waitForSlipToClose(request)
            XCTAssertTrue(closed)
        }

        try await scenario("http(s) callback path on the sign-in site") {
            let request = FakeRequest(url: fixtureURL("/signin-path"),
                                      callback: .system(.https(host: "127.0.0.1", path: "/oauth/done")))
            center.begin(request)
            let answered = await waitForAnswer(request)
            XCTAssertTrue(answered)
            XCTAssertEqual(request.completions.first?.path(), "/oauth/done")
            XCTAssertEqual(request.completions.first?.query(), "code=path")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/oauth/done"), 0, "The callback page is never loaded")
            let closed = await waitForSlipToClose(request)
            XCTAssertTrue(closed)
        }

        XCTAssertEqual(app.browserControllers.count, windowsBefore, "A sign-in opens no browser window")
        XCTAssertTrue(slipWindows.isEmpty)
    }

    /// Cancel, closing the window and ⌘W answer "cancelled" once (Esc is left to the page); quitting cancels all; the app's own cancel closes the slip without a second
    /// answer; several sign-ins at once each keep their own window; a request before the store opened waits for it.
    func testCancelCloseSystemCancelAndSeveralAtOnce() async throws {
        registerSignInRoutes()

        try await scenario("Cancel button") {
            let request = FakeRequest(url: fixtureURL("/signin-wait"))
            center.begin(request)
            let slip = try slip(for: request)
            let loaded = await waitForLoad(of: slip.tab, title: "Sign in")
            XCTAssertTrue(loaded)
            XCTAssertTrue(driver.pressElement(identifier: "aere.appSignInCancelButton", in: try XCTUnwrap(slip.window)))
            XCTAssertEqual(request.cancelCode, .canceledLogin)
            XCTAssertEqual(request.answers, 1)
            XCTAssertTrue(center.slips.isEmpty)
            XCTAssertTrue(slipWindows.isEmpty)
        }

        try await scenario("closing the window, ⌘W; Esc is the page's") {
            let closing = FakeRequest(url: fixtureURL("/signin-wait"))
            center.begin(closing)
            try slip(for: closing).window?.close()
            XCTAssertEqual(closing.cancelCode, .canceledLogin)
            XCTAssertEqual(closing.answers, 1)

            let keyed = FakeRequest(url: fixtureURL("/signin-wait"))
            center.begin(keyed)
            let window = try XCTUnwrap(try slip(for: keyed).window)
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            window.sendEvent(escape)
            window.cancelOperation(nil)
            XCTAssertEqual(keyed.answers, 0, "Esc never ends a sign-in")
            XCTAssertEqual(center.slips.count, 1)
            let commandW = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                          windowNumber: window.windowNumber, context: nil, characters: "w",
                                                          charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
            XCTAssertTrue(window.performKeyEquivalent(with: commandW))
            XCTAssertEqual(keyed.cancelCode, .canceledLogin)
            XCTAssertEqual(keyed.answers, 1)
        }

        try await scenario("quitting cancels every open and waiting sign-in") {
            let openOne = FakeRequest(url: fixtureURL("/signin-wait"))
            center.begin(openOne)
            center.workspaceProvider = { nil }
            let waiting = FakeRequest(url: fixtureURL("/signin-wait"))
            center.begin(waiting)
            center.workspaceProvider = { AereAppController.shared.workspace }
            center.cancelAll()
            XCTAssertEqual(openOne.cancelCode, .canceledLogin)
            XCTAssertEqual(waiting.cancelCode, .canceledLogin)
            XCTAssertTrue(center.slips.isEmpty)
            XCTAssertTrue(center.waiting.isEmpty)
        }

        try await scenario("the app's cancel overtaking its begin") {
            let late = FakeRequest(url: fixtureURL("/signin-wait"))
            center.cancel(requestID: late.requestID)
            center.begin(late)
            XCTAssertEqual(late.cancelCode, .canceledLogin)
            XCTAssertTrue(center.slips.isEmpty, "A request cancelled before it began opens nothing")
        }

        try await scenario("several at once, and the app cancelling one") {
            let first = FakeRequest(url: fixtureURL("/signin-wait"))
            let second = FakeRequest(url: fixtureURL("/signin-wait"))
            let third = FakeRequest(url: fixtureURL("/signin-302"))
            center.begin(first)
            center.begin(second)
            center.begin(first)  // The same request again is ignored.
            XCTAssertEqual(center.slips.count, 2)
            XCTAssertEqual(slipWindows.count, 2)
            center.begin(third)
            let thirdDone = await waitForAnswer(third)
            XCTAssertTrue(thirdDone)
            XCTAssertEqual(first.answers + second.answers, 0, "One sign-in finishing leaves the others open")

            center.cancel(requestID: second.requestID)
            XCTAssertEqual(second.answers, 1, "The app's cancel is answered once (macOS ignores it)")
            XCTAssertFalse(center.slips.contains { $0.requestID == second.requestID }, "Its slip closed")
            XCTAssertTrue(center.slips.contains { $0.requestID == first.requestID })
            center.cancel(requestID: second.requestID)  // A late second cancel does nothing.
            XCTAssertEqual(second.answers, 1)
            try slip(for: first).cancelByPerson()
            XCTAssertEqual(first.answers, 1)
        }

        try await scenario("a request before the store opened") {
            center.workspaceProvider = { nil }
            let early = FakeRequest(url: fixtureURL("/signin-302"))
            center.begin(early)
            XCTAssertEqual(center.waiting.count, 1)
            XCTAssertTrue(center.slips.isEmpty)
            center.workspaceProvider = { AereAppController.shared.workspace }
            center.workspaceDidOpen()
            let answered = await waitForAnswer(early)
            XCTAssertTrue(answered)
            XCTAssertEqual(early.completions.first?.absoluteString, "aeretest://done?code=302&state=s1")

            center.workspaceProvider = { nil }
            let cancelledEarly = FakeRequest(url: fixtureURL("/signin-302"))
            center.begin(cancelledEarly)
            center.cancel(requestID: cancelledEarly.requestID)
            XCTAssertEqual(cancelledEarly.cancelCode, .canceledLogin)
            XCTAssertTrue(center.waiting.isEmpty)
        }

        try await scenario("a page that isn't a web address is refused") {
            let file = FakeRequest(url: URL(fileURLWithPath: "/etc/hosts"))
            center.begin(file)
            XCTAssertEqual(file.cancelCode, .presentationContextInvalid)
            XCTAssertTrue(center.slips.isEmpty)
        }
    }

    /// A pop-up the sign-in page opens (with a real click) is a window of the slip that keeps `window.opener`; the
    /// opener finishing the sign-in closes both.
    func testPopupOfTheSignInPageKeepsItsOpener() async throws {
        registerSignInRoutes()
        let request = FakeRequest(url: fixtureURL("/signin-wait"))
        center.begin(request)
        let slip = try slip(for: request)
        let loaded = await waitForLoad(of: slip.tab, title: "Sign in")
        XCTAssertTrue(loaded)
        let webView = try webView(of: slip.tab)
        let window = try XCTUnwrap(webView.window)
        window.layoutIfNeeded()
        driver.clickDirectly(webView, at: webView.convert(NSPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: nil))
        let opened = await waitUntil { slip.popups.count == 1 }
        XCTAssertTrue(opened, "The page's pop-up should open as a window of the slip")
        let popup = try XCTUnwrap(slip.popups.first)
        let popupLoaded = await waitForLoad(of: popup.tab, title: "Popup sign-in")
        XCTAssertTrue(popupLoaded)
        XCTAssertEqual(popup.window?.identifier?.rawValue, "aere.appSignInPopup")
        let hasOpener = try await text("#has-opener", in: popup.tab)
        XCTAssertEqual(hasOpener, "true", "Sign-in pop-ups talk back through window.opener")
        XCTAssertEqual(request.answers, 0)

        _ = try await evaluateJavaScript("window.opener.postMessage('signed-in', '*'); 0", in: try self.webView(of: popup.tab))
        let answered = await waitForAnswer(request)
        XCTAssertTrue(answered)
        XCTAssertEqual(request.completions.map(\.absoluteString), ["aeretest://done?via=popup"])
        let closed = await waitUntil { self.center.slips.isEmpty && !NSApp.windows.contains {
            $0.identifier?.rawValue == "aere.appSignInPopup" && $0.isVisible } }
        XCTAssertTrue(closed, "The pop-up closes with the slip")

        // The callback reached in the pop-up's own page (a provider that finishes there) ends the sign-in too.
        let second = FakeRequest(url: fixtureURL("/signin-wait"))
        center.begin(second)
        let secondSlip = try self.slip(for: second)
        let secondLoaded = await waitForLoad(of: secondSlip.tab, title: "Sign in")
        XCTAssertTrue(secondLoaded)
        let secondView = try self.webView(of: secondSlip.tab)
        try XCTUnwrap(secondView.window).layoutIfNeeded()
        driver.clickDirectly(secondView, at: secondView.convert(NSPoint(x: secondView.bounds.midX, y: secondView.bounds.midY), to: nil))
        let secondOpened = await waitUntil { secondSlip.popups.count == 1 }
        XCTAssertTrue(secondOpened)
        let secondPopup = try XCTUnwrap(secondSlip.popups.first)
        let popupReady = await waitForLoad(of: secondPopup.tab, title: "Popup sign-in")
        XCTAssertTrue(popupReady)
        _ = try await evaluateJavaScript("location.href = 'aeretest://done?via=popup-itself'; 0", in: try self.webView(of: secondPopup.tab))
        let secondAnswered = await waitForAnswer(second)
        XCTAssertTrue(secondAnswered)
        XCTAssertEqual(second.completions.map(\.absoluteString), ["aeretest://done?via=popup-itself"])
        let allClosed = await waitUntil { self.center.slips.isEmpty }
        XCTAssertTrue(allClosed)
    }

    /// A normal sign-in uses the person's profile (its cookies are sent); a private one gets a non-persistent store that
    /// sees none of them and leaves nothing behind in the profile.
    func testPrivateSignInUsesItsOwnStoreAndKeepsNothing() async throws {
        registerSignInRoutes()
        let browser = try browser
        let profile = try XCTUnwrap(browser.currentProfile).tabProfile
        _ = try await openTabAndWait(fixtureURL("/cookie-set?name=normalc&val=1"))

        try await scenario("normal: the profile's cookies") {
            let request = FakeRequest(url: fixtureURL("/signin-cookie?c=normalslip"))
            center.begin(request)
            let slip = try slip(for: request)
            let loaded = await waitForLoad(of: slip.tab, title: "Cookie page")
            XCTAssertTrue(loaded)
            let sent = try await text("#sent", in: slip.tab)
            XCTAssertTrue(sent?.contains("normalc=1") == true, "Signed-in sites are reused: \(sent ?? "nil")")
            XCTAssertTrue(try webView(of: slip.tab).configuration.websiteDataStore.isPersistent)
            let window = try XCTUnwrap(slip.window)
            XCTAssertTrue(driver.findView(identifier: "aere.appSignInPrivateNote", in: window)?.isHidden ?? true)
            slip.cancelByPerson()
        }

        try await scenario("private: its own store, nothing kept") {
            let request = FakeRequest(url: fixtureURL("/signin-cookie?c=privateslip"), ephemeral: true)
            center.begin(request)
            let slip = try slip(for: request)
            let loaded = await waitForLoad(of: slip.tab, title: "Cookie page")
            XCTAssertTrue(loaded)
            XCTAssertTrue(slip.isPrivate)
            XCTAssertTrue(slip.tab.profile.isIncognito)
            XCTAssertNotEqual(slip.tab.profile.id, profile.id)
            XCTAssertFalse(try webView(of: slip.tab).configuration.websiteDataStore.isPersistent)
            let sent = try await text("#sent", in: slip.tab)
            XCTAssertFalse(sent?.contains("normalc") == true, "A private sign-in sends none of the profile's cookies")
            let window = try XCTUnwrap(slip.window)
            XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.appSignInPrivateNote", in: window)).isHidden)
            slip.cancelByPerson()
            let profileCookies = await app.engine.dataStore(for: profile).httpCookieStore.allCookies()
            XCTAssertFalse(profileCookies.contains { $0.name == "privateslip" }, "The private sign-in's cookie stays out of the profile")
            XCTAssertTrue(profileCookies.contains { $0.name == "normalslip" }, "A normal sign-in's cookie stays, as in any tab")
            XCTAssertTrue(profileCookies.contains { $0.name == "normalc" })
        }
    }

    /// The app's extra headers go on the first request only (not to the other site it redirects to), never over the
    /// browser's own.
    func testExtraHeadersOnTheFirstRequestOnly() async throws {
        registerSignInRoutes()
        let request = FakeRequest(url: fixtureURL("/signin-headers"),
                                  headers: ["X-App-Client": "aere-test", "Authorization": "Bearer secret", "User-Agent": "Not Aere"])
        center.begin(request)
        let slip = try slip(for: request)
        let loaded = await waitForLoad(of: slip.tab, title: "Next")
        XCTAssertTrue(loaded)
        let first = try XCTUnwrap(fixtureServer.recordedRequests.first { $0.path == "/signin-headers" })
        let next = try XCTUnwrap(fixtureServer.recordedRequests.first { $0.path == "/signin-headers-next" })
        func header(_ name: String, _ recorded: LocalHTTPFixtureServer.RecordedRequest) -> String? {
            recorded.headers.first { $0.key.lowercased() == name.lowercased() }?.value
        }
        XCTAssertEqual(header("X-App-Client", first), "aere-test")
        XCTAssertEqual(header("Authorization", first), "Bearer secret")
        XCTAssertNil(header("X-App-Client", next), "Only the first request carries the app's headers")
        XCTAssertNil(header("Authorization", next), "The app's token never reaches the site it redirects to")
        XCTAssertEqual(slip.tab.state.url?.port, fixtureServer.secondaryBaseURL.port)
        XCTAssertNotEqual(header("User-Agent", first), "Not Aere", "The browser's own headers are never replaced")
        slip.cancelByPerson()
    }

    /// (Nightly 2026-12-15, SEC-W1/W2) A slip never offers a way past a bad certificate, private or not, and its lock
    /// never claims a secure connection for it.
    func testNoVisitAnywayPastABadCertificateInASlip() async throws {
        let server = try TLSFixtureServer(identity: PrivacyTestCertificates.makeIdentity())
        server.route("/") { _ in .html("TLS Page", "<p>behind a bad certificate</p>") }
        try server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "https://127.0.0.1:\(server.port)/"))
        for ephemeral in [false, true] {
            try await scenario(ephemeral ? "private sign-in" : "normal sign-in") {
                let request = FakeRequest(url: url, ephemeral: ephemeral)
                center.begin(request)
                let slip = try slip(for: request)
                let window = try XCTUnwrap(slip.window)
                let card = await waitUntil(timeout: 8) {
                    self.driver.findView(identifier: "aere.certificateDetailsButton", in: window) != nil
                }
                XCTAssertTrue(card, "The certificate card shows")
                XCTAssertTrue(driver.pressElement(identifier: "aere.certificateDetailsButton", in: window))
                XCTAssertNil(driver.findView(identifier: "aere.certificateVisitAnywayButton", in: window),
                             "No Visit anyway in a sign-in")
                let webTab = try XCTUnwrap(slip.tab as? WebKitTab)
                XCTAssertFalse(webTab.visitDespiteCertificate(), "Refused in a sign-in")
                XCTAssertFalse(CertificateExceptions.hasException(profileID: slip.profile.id, host: "127.0.0.1", port: server.port))
                XCTAssertEqual(server.requestCount(path: "/"), 0, "Nothing was loaded past the warning")
                let lock = try XCTUnwrap(driver.findView(identifier: "aere.appSignInLock", in: window))
                XCTAssertNotEqual(lock.accessibilityLabel(), "Secure connection", "Nothing secure is on screen")
                slip.cancelByPerson()
            }
        }
    }

    /// A launch made only for a sign-in shows only the sign-in; the last session's windows come back with the first
    /// window the person asks for.
    func testLaunchForASignInHoldsWindowsUntilAsked() async throws {
        registerSignInRoutes()
        let browser = try browser
        let spaceID = browser.currentSpaceID
        let record = try XCTUnwrap(browser.windowRecord())
        browser.window?.close()
        let gone = await waitUntil { self.app.browserControllers.isEmpty }
        XCTAssertTrue(gone)
        center.setLaunchedForSignInForTesting(true)
        app.windowsHeldForSignIn = [record]

        let request = FakeRequest(url: fixtureURL("/signin-wait"))
        center.begin(request)
        XCTAssertEqual(slipWindows.count, 1)
        XCTAssertTrue(app.browserControllers.isEmpty, "Only the sign-in shows")
        try slip(for: request).cancelByPerson()

        let opened = try XCTUnwrap(app.openBrowserWindow(), "Asking for a window restores the held ones")
        XCTAssertEqual(opened.currentSpaceID, spaceID)
        XCTAssertNil(app.windowsHeldForSignIn)
        XCTAssertEqual(app.browserControllers.count, 1)

        // A link routed to a Space is a window asked for too: it restores the held windows, then opens there.
        opened.window?.close()
        let goneAgain = await waitUntil { self.app.browserControllers.isEmpty }
        XCTAssertTrue(goneAgain)
        app.windowsHeldForSignIn = [record]
        app.openTab(url: fixtureURL("/signin-wait"), inSpace: spaceID)
        XCTAssertNil(app.windowsHeldForSignIn)
        let restored = try XCTUnwrap(app.browserControllers.first, "The held window came back for the link")
        XCTAssertEqual(restored.currentSpaceID, spaceID)
        XCTAssertEqual(app.browserControllers.count, 1)
    }
}
