//
//  ContentBlockingE2ETests+SiteLoadReliability.swift
//  Aere BrowserE2ETests
//
//  (2026-12-13, "claude.ai and x.com sometimes don't load") Two things a page's own load must never be disturbed by:
//    • the rule lists: every main-frame navigation decision (server redirects too: claude.ai → /login, x.com → /home)
//      used to take every rule list off the web view and put them all back, mid-load. Now a controller's lists change
//      only when the set a page needs changes.
//    • a woken or restored tab's restore flag: it stayed set until a finish that might never come, and every main-frame
//      POST of the tab meanwhile (a sign-in form, a Cloudflare check) was cancelled and loaded again as a GET.
//

@testable import Aere_Browser
import Foundation
import WebKit
import XCTest

extension ContentBlockingE2ETests {
    func testRedirectsAndSameSiteNavigationsLeaveTheRuleListsAlone() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let services = try services()
        let ready = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(ready, "Rule lists compile")
        let browser = try browser

        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let changesBefore = services.ruleListChanges
        let unchangedBefore = services.unchangedRuleListApplies

        // A two-hop server redirect on the same site, then another page of it.
        tab.load(fixtureURL("/redirect-1"))
        let redirected = await waitForLoad(of: tab, title: "Redirect Final")
        XCTAssertTrue(redirected, "The 302 chain arrives")
        tab.load(fixtureURL("/page-b"))
        let second = await waitForLoad(of: tab, title: "Page B")
        XCTAssertTrue(second)
        print("SITE-LOAD-METRIC rule list changes \(services.ruleListChanges - changesBefore), "
              + "unchanged applies \(services.unchangedRuleListApplies - unchangedBefore)")
        XCTAssertEqual(services.ruleListChanges, changesBefore, "Nothing to change on the same site: no list is swapped mid-load")
        XCTAssertGreaterThanOrEqual(services.unchangedRuleListApplies - unchangedBefore, 2,
                                    "Each main-frame decision (the redirect hops included) was looked at")

        // The lists are still attached: the starter list still blocks.
        tab.load(fixtureURL("/ad-tracker-page"))
        let done = await waitUntil(timeout: 10) { tab.state.title == "Ad Tracker Page Done" && !tab.state.isLoading }
        XCTAssertTrue(done, "The page reports")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ads/banner.js"), 0, "Still blocked")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/trackers/pixel.gif"), 0, "Still blocked")

        // Blocking off for the Space takes the lists off (a real change), and on puts them back.
        let workspace = try workspace
        let space = browser.currentSpace.id
        workspace.contentBlocking.setEnabled(false, inSpace: space)
        let off = await waitUntil(timeout: 10) { services.isBlockingReady && services.ruleListChanges > changesBefore }
        XCTAssertTrue(off, "Switching blocking off changes the lists")
        tab.reload()
        let unblocked = await waitUntil(timeout: 10) { self.fixtureServer.requestCount(matchingPath: "/ads/banner.js") == 1 }
        XCTAssertTrue(unblocked, "Nothing is blocked with blocking off")
        let changesOff = services.ruleListChanges
        workspace.contentBlocking.setEnabled(true, inSpace: space)
        let on = await waitUntil(timeout: 10) { services.isBlockingReady && services.ruleListChanges > changesOff }
        XCTAssertTrue(on, "Switching it back on changes the lists again")
        _ = await waitForLoad(of: tab)
        let firstPartyBefore = fixtureServer.requestCount(matchingPath: "/firstparty/app.js")
        tab.reload()
        // A positive sign of the new load first (the title is the old page's until then).
        let reloaded = await waitUntil(timeout: 10) {
            self.fixtureServer.requestCount(matchingPath: "/firstparty/app.js") > firstPartyBefore
                && tab.state.title == "Ad Tracker Page Done" && !tab.state.isLoading
        }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/ads/banner.js"), 1, "Blocked again")
    }

    func testAWokenTabSendsItsNextFormEvenBeforeThePageFinishes() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        // A sign-in-like page that never finishes loading (an image that hangs), as big pages often don't for a while.
        fixtureServer.registerRoute("/reliability/form") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Sign In</title></head><body>
            <form id="signin" method="post" action="/reliability/posted"><input name="user" value="someone"></form>
            <img src="/hang">
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/reliability/posted") { request in
            .html("<!doctype html><html><head><title>Signed In \(request.method)</title></head><body>ok</body></html>")
        }

        let tab = try XCTUnwrap(browser.openTab(url: fixtureURL("/reliability/form")) as? WebKitTab)
        let shown = await waitUntil(timeout: 10) { tab.state.title == "Sign In" }
        XCTAssertTrue(shown)

        // Sleep and wake it (what the background-tab budget and a relaunch do): the page is restored, commits, and is
        // still loading.
        tab.hibernate()
        XCTAssertNil(tab.webView)
        tab.wake()
        let restored = await waitUntil(timeout: 10) { tab.webView?.url?.path == "/reliability/form" && tab.state.title == "Sign In" }
        XCTAssertTrue(restored, "The woken tab shows its page again")
        let committed = await waitUntilAsync(timeout: 5) {
            (try? await self.evaluateJavaScript("document.getElementById('signin') ? 1 : 0", in: self.webView(of: tab))) as? Int == 1
        }
        XCTAssertTrue(committed, "The restored page is there")

        // The user signs in: the form's POST goes out as a POST, once.
        _ = try await evaluateJavaScript("document.getElementById('signin').submit(); 0", in: webView(of: tab))
        let posted = await waitUntil(timeout: 10) { tab.state.title.hasPrefix("Signed In") }
        XCTAssertTrue(posted)
        let requests = fixtureServer.recordedRequests.filter { $0.path == "/reliability/posted" }
        print("SITE-LOAD-METRIC woken tab form: \(requests.map(\.method)) title '\(tab.state.title)' "
              + "refused \(tab.refusedRestoredFormResubmissions)")
        XCTAssertEqual(requests.map(\.method), ["POST"], "The sign-in isn't cancelled and turned into a GET")
        XCTAssertEqual(tab.state.title, "Signed In POST")
        XCTAssertEqual(tab.refusedRestoredFormResubmissions, 0)
    }

    /// (Bundle fixes 2026-12-13, review of #78) A woken tab whose restore is cancelled at its first decision (⌘. right
    /// away) never starts, commits, fails or finishes, so before the fix nothing ended the restore: the tab's next
    /// main-frame POST was cancelled and sent again as a GET (the form data lost). Now the cancelled decision ends it, a
    /// POST goes out as a POST with its body, and a form sent with a real click does too.
    func testACancelledRestoreNeverTurnsTheNextFormIntoAGet() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        fixtureServer.registerRoute("/reliability/form2") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Form Two</title></head><body>
            <form id="f" method="post" action="/reliability/posted2"><input name="user" value="someone">
            <button id="go" type="submit" style="width:200px;height:60px">Send</button></form>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/reliability/posted2") { request in
            .html("<!doctype html><html><head><title>Posted \(request.method)</title></head><body>ok</body></html>")
        }
        func posts() -> [LocalHTTPFixtureServer.RecordedRequest] {
            fixtureServer.recordedRequests.filter { $0.path == "/reliability/posted2" }
        }

        let tab = try XCTUnwrap(browser.openTab(url: fixtureURL("/reliability/form2")) as? WebKitTab)
        let shown = await waitUntil(timeout: 10) { tab.state.title == "Form Two" && !tab.state.isLoading }
        XCTAssertTrue(shown)

        // Sleep, wake, and stop at once: the restore's first decision is cancelled (no start, commit, fail or finish).
        tab.hibernate()
        tab.wake()
        tab.stopLoading()
        let ended = await waitUntil(timeout: 5) { tab.restoresEndedByDecision == 1 }
        XCTAssertTrue(ended, "The cancelled first decision ended the restore (ended \(tab.restoresEndedByDecision))")
        XCTAssertFalse(tab.restoreLoadIsPending)

        // The tab's next main-frame POST goes out as a POST, with its body.
        var request = URLRequest(url: fixtureURL("/reliability/posted2"))
        request.httpMethod = "POST"
        request.httpBody = Data("user=direct".utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        try webView(of: tab).load(request)
        let direct = await waitUntil(timeout: 10) { tab.state.title.hasPrefix("Posted") && !tab.state.isLoading }
        XCTAssertTrue(direct)
        XCTAssertEqual(posts().map(\.method), ["POST"], "Not cancelled and sent again as a GET")
        XCTAssertEqual(posts().first.map { String(decoding: $0.body, as: UTF8.self) }, "user=direct")
        XCTAssertEqual(tab.refusedRestoredFormResubmissions, 0)

        // The whole path once more as a person would: after a cancelled restore they open the page themselves (the
        // typed address ends any restore still on its way) and send its form with a real click: a POST with its body.
        // (A woken tab shows no page before its restore commits, so a click can't happen while one is pending.)
        tab.load(fixtureURL("/reliability/form2"))
        let again = await waitUntil(timeout: 10) { tab.state.title == "Form Two" && !tab.state.isLoading }
        XCTAssertTrue(again)
        tab.hibernate()
        tab.wake()
        tab.stopLoading()
        let endedAgain = await waitUntil(timeout: 5) { tab.restoresEndedByDecision == 2 }
        XCTAssertTrue(endedAgain)
        tab.load(fixtureURL("/reliability/form2"))
        let page = await waitUntil(timeout: 10) { tab.state.title == "Form Two" && !tab.state.isLoading }
        XCTAssertTrue(page)
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement("#go", in: web)
        XCTAssertTrue(clicked, "A real click on Send")
        let sent = await waitUntil(timeout: 10) { posts().count == 2 && tab.state.title.hasPrefix("Posted") }
        XCTAssertTrue(sent, "The click sent the form (\(posts().map(\.method)), '\(tab.state.title)')")
        XCTAssertEqual(posts().map(\.method), ["POST", "POST"])
        XCTAssertEqual(posts().last.map { String(decoding: $0.body, as: UTF8.self) }, "user=someone")
        XCTAssertEqual(tab.state.title, "Posted POST")
        XCTAssertEqual(tab.refusedRestoredFormResubmissions, 0)
    }
}
