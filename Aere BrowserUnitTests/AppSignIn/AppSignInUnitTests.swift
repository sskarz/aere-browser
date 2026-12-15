@testable import Aere_Browser
import AuthenticationServices
import Foundation
import XCTest

/// (Unit tier) Sign-in Slip's pure rules: which address ends an app's sign-in (the system's `Callback` and the old
/// scheme-only form), that a request is answered exactly once, which extra headers the first request may carry, the
/// slip's title, and when a launch holds the last session's windows back. The window itself is in `AppSignInE2ETests`.
@MainActor
final class AppSignInUnitTests: AereUnitTestCase {
    /// A request that records every answer it gets.
    final class RecordingRequest: AppSignInRequesting {
        let requestID = UUID()
        let url = URL(string: "https://example.com/sign-in")!
        let callback: AppSignInCallback
        let shouldUseEphemeralSession = false
        let additionalHeaderFields: [String: String] = [:]
        private(set) var completions: [URL] = []
        private(set) var cancellations: [Error] = []

        init(callback: AppSignInCallback = .scheme("myapp")) { self.callback = callback }
        func complete(withCallbackURL url: URL) { completions.append(url) }
        func cancel(withError error: Error) { cancellations.append(error) }
    }

    private func matches(_ callback: AppSignInCallback, _ address: String) -> Bool {
        callback.matches(URL(string: address)!)
    }

    func testCustomSchemeCallbackMatchesItsSchemeOnly() {
        for callback in [AppSignInCallback.system(.customScheme("myapp")), .scheme("myapp"), .scheme("MyApp")] {
            XCTAssertTrue(matches(callback, "myapp://done?code=abc&state=1"), "\(callback)")
            XCTAssertTrue(matches(callback, "MYAPP://done"), "Schemes are compared without case: \(callback)")
            XCTAssertTrue(matches(callback, "myapp:/single-slash"), "\(callback)")
            XCTAssertFalse(matches(callback, "myapp2://done"), "Near miss: longer scheme: \(callback)")
            XCTAssertFalse(matches(callback, "my-app://done"), "Near miss: dashed: \(callback)")
            XCTAssertFalse(matches(callback, "https://myapp/done"), "The scheme as a host is not the callback: \(callback)")
            XCTAssertFalse(matches(callback, "https://example.com/?redirect=myapp://done"), "In a query: \(callback)")
        }
    }

    func testHTTPSCallbackMatchesHostAndPath() {
        let callback = AppSignInCallback.system(.https(host: "example.com", path: "/oauth/done"))
        XCTAssertTrue(matches(callback, "https://example.com/oauth/done?code=1"))
        XCTAssertTrue(matches(callback, "https://EXAMPLE.com/oauth/done"), "Host without case")
        XCTAssertTrue(matches(callback, "https://example.com/oauth/done#fragment"))
        XCTAssertFalse(matches(callback, "https://example.com/oauth/done2"), "Near miss: longer path")
        XCTAssertFalse(matches(callback, "https://example.com/oauth"), "Near miss: shorter path")
        XCTAssertFalse(matches(callback, "https://evil.com/oauth/done"), "Another host")
        XCTAssertFalse(matches(callback, "https://example.com.evil.com/oauth/done"), "A host that only starts the same")
        XCTAssertFalse(matches(callback, "https://login.example.com/oauth/done"), "A subdomain")
        XCTAssertFalse(matches(callback, "myapp://example.com/oauth/done"), "Another scheme")
    }

    func testOldSchemeFormNeverMatchesWebPagesAndEmptyNeverMatches() {
        for scheme in ["http", "HTTPS", "about", "data", "file", "javascript", "blob"] {
            XCTAssertFalse(matches(.scheme(scheme), "\(scheme.lowercased())://example.com/"),
                           "A web scheme would end the sign-in on its first page: \(scheme)")
        }
        XCTAssertFalse(matches(.scheme(""), "https://example.com/"))
        XCTAssertFalse(matches(.scheme(" "), "https://example.com/"))
        XCTAssertFalse(matches(.none, "myapp://done"))
        XCTAssertFalse(matches(.none, "https://example.com/"))
    }

    func testRequestIsAnsweredExactlyOnce() {
        scenario("complete first") {
            let request = RecordingRequest()
            let finish = AppSignInFinish(request)
            XCTAssertTrue(finish.complete(with: URL(string: "myapp://done?code=1")!))
            XCTAssertFalse(finish.complete(with: URL(string: "myapp://done?code=2")!), "A second callback is ignored")
            XCTAssertFalse(finish.cancel(), "Closing the window afterwards answers nothing")
            XCTAssertNil(finish.cancelAndReport())
            XCTAssertEqual(request.completions.map(\.absoluteString), ["myapp://done?code=1"], "The whole first address")
            XCTAssertTrue(request.cancellations.isEmpty)
            XCTAssertEqual(finish.outcome, .completed(URL(string: "myapp://done?code=1")!))
        }
        scenario("cancel first") {
            let request = RecordingRequest()
            let finish = AppSignInFinish(request)
            XCTAssertEqual(finish.cancelAndReport(), .cancelled(.canceledLogin))
            XCTAssertFalse(finish.cancel())
            XCTAssertFalse(finish.complete(with: URL(string: "myapp://done")!), "A late callback after Cancel is dropped")
            XCTAssertTrue(request.completions.isEmpty)
            XCTAssertEqual(request.cancellations.count, 1)
            let error = request.cancellations.first as? ASWebAuthenticationSessionError
            XCTAssertEqual(error?.code, .canceledLogin, "The app hears that the person cancelled")
        }
    }

    func testExtraHeadersNeverOverwriteTheBrowsersOwn() {
        let allowed = AppSignInHeaders.allowed([
            "X-App-Client": "aere-test",
            "Authorization": "Bearer t",
            "User-Agent": "Not Aere",
            "Cookie": "session=stolen",
            "Host": "evil.com",
            "Sec-Fetch-Site": "none",
            "Sec-Custom": "x",
            "Proxy-Anything": "x",
            "Accept-Charset": "x",
            "Cache-Control": "no-cache",
            "If-None-Match": "x",
            "Bad Name": "x",
            "X-Split": "a\r\nInjected: yes",
            "": "x",
        ])
        XCTAssertEqual(allowed, ["X-App-Client": "aere-test", "Authorization": "Bearer t"])
    }

    func testTitleNamesTheSiteAndTheHintOnlyWhatWasInFront() {
        XCTAssertEqual(AppSignInWindowController.title(host: "accounts.google.com"), "Signing in to accounts.google.com")
        XCTAssertEqual(AppSignInWindowController.title(host: ""), "Signing in for an app")
        // (Nightly 2026-12-15, SEC-W3) The app in front isn't necessarily the one asking: the hint says so.
        XCTAssertEqual(AppSignInWindowController.appHint(appName: "Slack"),
                       "Started while Slack was in front. Aere can't tell which app asked.")
        XCTAssertEqual(AppSignInWindowController.appHint(appName: "Line\nBreak"),
                       "Started while Line Break was in front. Aere can't tell which app asked.")
        XCTAssertNil(AppSignInWindowController.appHint(appName: nil))
        XCTAssertNil(AppSignInWindowController.appHint(appName: " "))
        // A pop-up's title is never the page's own title: only the site on screen.
        XCTAssertEqual(AppSignInWindowController.popupTitle(host: "accounts.google.com"), "Sign-in window: accounts.google.com")
        XCTAssertEqual(AppSignInWindowController.popupTitle(host: ""), "Sign-in window")
    }

    /// (Nightly 2026-12-15, SEC-W2/SEC-W1) The site row and lock read like the address pill: a pending page-started
    /// address never shows, and a page let through despite its certificate never gets the lock.
    func testSiteRowNamesThePageOnScreenAndItsRealSecurity() {
        let a = URL(string: "https://login.example.com/")!, b = URL(string: "https://accounts.google.com:8444/")!
        let state = TabWebState()
        // The first load (the app's own address, asked for by Aere): shown at once, lock by scheme until it arrives.
        state.url = a
        var row = AppSignInWindowController.siteRow(state: state, fallback: a)
        XCTAssertEqual(row.url, a)
        XCTAssertTrue(row.isSecure)
        // On screen over https with only secure content.
        state.currentItemURL = a
        state.hasOnlySecureContent = true
        row = AppSignInWindowController.siteRow(state: state, fallback: a)
        XCTAssertTrue(row.isSecure)
        // The page starts a load that never answers: the row still names the page on screen.
        state.url = b
        state.urlIsUncommittedPageNavigation = true
        row = AppSignInWindowController.siteRow(state: state, fallback: a)
        XCTAssertEqual(row.url, a)
        XCTAssertEqual(URLDisplay.host(of: row.url), "login.example.com")
        XCTAssertEqual(AppSignInWindowController.title(host: URLDisplay.host(of: row.url)), "Signing in to login.example.com")
        // A certificate exception (or mixed content): not secure, whatever the scheme.
        state.url = a
        state.urlIsUncommittedPageNavigation = false
        state.usesCertificateException = true
        XCTAssertFalse(AppSignInWindowController.siteRow(state: state, fallback: a).isSecure)
        state.usesCertificateException = false
        state.hasOnlySecureContent = false
        XCTAssertFalse(AppSignInWindowController.siteRow(state: state, fallback: a).isSecure)
        // A pop-up that has shown nothing yet names nothing and has no lock.
        let popup = TabWebState()
        popup.url = b
        popup.urlIsUncommittedPageNavigation = true
        row = AppSignInWindowController.siteRow(state: popup, fallback: nil)
        XCTAssertNil(row.url)
        XCTAssertFalse(row.isSecure)
    }

    func testOnlyALaunchForASignInWithNoLinksHoldsWindowsBack() {
        XCTAssertTrue(AppSignInCenter.holdsWindowsAtLaunch(launchedForSignIn: true, links: 0))
        XCTAssertFalse(AppSignInCenter.holdsWindowsAtLaunch(launchedForSignIn: true, links: 1))
        XCTAssertFalse(AppSignInCenter.holdsWindowsAtLaunch(launchedForSignIn: false, links: 0))
    }
}
