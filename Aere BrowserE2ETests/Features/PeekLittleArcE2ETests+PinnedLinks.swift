@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-13) In a pinned tab (or a Favorite) a plain left click on a link to another site opens Peek and the pinned
/// tab stays; same-site links, modifier clicks, target=_blank, script navigations, redirects and form posts keep their
/// current behaviour; Today tabs are unchanged. Real click events on a fixture page; 127.0.0.1 and localhost are two
/// sites.
@MainActor
extension PeekLittleArcE2ETests {
    private func registerPinnedLinkPages() -> (source: URL, crossTarget: URL) {
        let crossTarget = fixtureURL("/pinned/target?n=cross", secondary: true)
        let crossBase = fixtureURL("/pinned/target", secondary: true).absoluteString
        let homeURL = fixtureURL("/pinned/source").absoluteString
        fixtureServer.registerRoute("/pinned/source") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Pinned Source</title>
            <style>a, button { display: block; margin: 6px; padding: 10px; font-size: 18px; }</style></head>
            <body>
              <div id="load-token">\(UUID().uuidString)</div>
              <a id="same" href="/pinned/target?n=same">Same site</a>
              <a id="cross" href="\(crossBase)?n=cross">Other site</a>
              <a id="cross-blank" href="\(crossBase)?n=blank" target="_blank">Other site, new tab</a>
              <a id="redirect" href="/pinned/redirect">Same-site link that redirects away</a>
              <button id="script-nav" onclick="location.href='\(crossBase)?n=script'">Script navigation</button>
              <form id="post" method="post" action="\(crossBase)?n=form"><button id="post-button" type="submit">Send</button></form>
            </body></html>
            """)
        }
        // Loaded by the test (no gesture): the page clicks a link to another site on its own.
        fixtureServer.registerRoute("/pinned/autoclick") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Pinned Autoclick</title></head>
            <body><a id="cross-timer" href="\(crossBase)?n=timer">Clicked by a timer</a>
            <script>window.addEventListener('load', () => setTimeout(() => document.getElementById('cross-timer').click(), 50));</script>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/pinned/redirect") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found",
                                                headers: ["Location": "\(crossBase)?n=redirect"], body: Data())
        }
        fixtureServer.registerRoute("/pinned/target") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "?"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Pinned Target \(n.filter(\.isLetter))</title></head>
            <body><h1>TARGET</h1><a id="home" href="\(homeURL)" style="display:block;padding:10px;font-size:18px">Back to the app</a></body></html>
            """)
        }
        return (fixtureURL("/pinned/source"), crossTarget)
    }

    /// Back on the source page, nothing open over it.
    private func resetPinnedSource(_ tab: BrowserTabHandle, source: URL, browser: BrowserWindowController) async throws {
        if browser.peek != nil { browser.dismissOverlay() }
        if tab.state.url != source {
            tab.load(source)
            let loaded = await waitForLoad(of: tab, title: "Pinned Source")
            XCTAssertTrue(loaded)
        }
    }

    func testPinnedTabSendsPlainClicksToOtherSitesToPeekAndKeepsEverythingElse() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let (source, crossTarget) = registerPinnedLinkPages()
        let tab = try await openTabAndWait(source)
        workspace.pin(tab.id)
        XCTAssertEqual(workspace.items[tab.id]?.section, .pinned)
        XCTAssertEqual(browser.selectedTabID, tab.id)
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        let web = try webView(of: tab)
        let token = try await loadToken(of: tab)

        // Plain click, another site → Peek; the pinned tab didn't move or reload.
        let clicked = try await clickElement("#cross", in: web)
        XCTAssertTrue(clicked)
        let peeked = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peeked, "A plain click on another site's link opens Peek")
        let peek = try XCTUnwrap(browser.peek)
        let peekLoaded = await waitForLoad(of: peek.tab, title: "Pinned Target cross")
        XCTAssertTrue(peekLoaded)
        XCTAssertEqual(peek.tab.state.url, crossTarget)
        XCTAssertEqual(peek.sourceItemID, tab.id)
        XCTAssertEqual(tab.state.url, source, "The pinned tab stays on its page")
        let tokenAfter = try await loadToken(of: tab)
        XCTAssertEqual(tokenAfter, token, "…without reloading")
        XCTAssertFalse(tab.state.canGoBack)
        XCTAssertEqual(webTab.pinnedLinkPeeks, 1)
        // Expand to Tab works as for any Peek: a Today tab, the pinned tab untouched.
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekExpandButton", in: try XCTUnwrap(browser.window)))
        XCTAssertEqual(browser.selectedTabID, peek.tab.id)
        XCTAssertEqual(workspace.items[peek.tab.id]?.section, .today)
        XCTAssertEqual(workspace.items[tab.id]?.section, .pinned)
        browser.selectTab(id: tab.id)

        // Same site: the pinned tab follows it.
        try await clickElement("#same", in: web)
        let followed = await waitForLoad(of: tab, title: "Pinned Target same")
        XCTAssertTrue(followed, "A same-site link stays in the pinned tab")
        XCTAssertNil(browser.peek)
        try await resetPinnedSource(tab, source: source, browser: browser)

        // ⌘-click: a background tab, as before.
        let todayBefore = workspace.todayItems(in: browser.currentSpace).count
        try await clickElement("#cross", in: web, modifiers: .command)
        let backgroundTab = await waitUntil { workspace.todayItems(in: browser.currentSpace).count == todayBefore + 1 }
        XCTAssertTrue(backgroundTab, "⌘-click still opens a background tab")
        XCTAssertNil(browser.peek)
        XCTAssertEqual(browser.selectedTabID, tab.id)
        XCTAssertEqual(tab.state.url, source)

        // ⇧-click: Peek, as before (its own path, not this one).
        try await clickElement("#cross", in: web, modifiers: .shift)
        let shiftPeek = await waitUntil { browser.peek != nil }
        XCTAssertTrue(shiftPeek)
        XCTAssertEqual(webTab.pinnedLinkPeeks, 1, "⇧-click isn't counted as a pinned-tab Peek")
        try await resetPinnedSource(tab, source: source, browser: browser)

        // target=_blank: a new tab, as before.
        let todayBeforeBlank = workspace.todayItems(in: browser.currentSpace).count
        try await clickElement("#cross-blank", in: web)
        let blankTab = await waitUntil { workspace.todayItems(in: browser.currentSpace).count == todayBeforeBlank + 1 }
        XCTAssertTrue(blankTab, "target=_blank still opens a tab")
        XCTAssertNil(browser.peek)
        XCTAssertEqual(webTab.pinnedLinkPeeks, 1)
        browser.selectTab(id: tab.id)
        try await resetPinnedSource(tab, source: source, browser: browser)

        // A script's navigation after a real button click is not a link click: the tab goes.
        try await clickElement("#script-nav", in: web)
        let scripted = await waitForLoad(of: tab, title: "Pinned Target script")
        XCTAssertTrue(scripted, "location.href from a script navigates the pinned tab as before")
        XCTAssertNil(browser.peek)
        // Now on another site, a link back to the pinned tab's own site stays in the tab (a sign-in page's "Continue").
        try await clickElement("#home", in: web)
        let home = await waitForLoad(of: tab, title: "Pinned Source")
        XCTAssertTrue(home, "A link back to the pinned site is followed in the tab")
        XCTAssertNil(browser.peek)
        XCTAssertEqual(webTab.pinnedLinkPeeks, 1)
        try await resetPinnedSource(tab, source: source, browser: browser)

        // A link the page clicks by itself from a timer after loading (no user gesture) is not taken either.
        tab.load(fixtureURL("/pinned/autoclick"))
        let timer = await waitForLoad(of: tab, title: "Pinned Target timer")
        XCTAssertTrue(timer, "A script's a.click() without a gesture navigates as before")
        XCTAssertNil(browser.peek)
        try await resetPinnedSource(tab, source: source, browser: browser)

        // A same-site link that the server redirects to another site: the redirect is followed in the tab.
        try await clickElement("#redirect", in: web)
        let redirected = await waitForLoad(of: tab, title: "Pinned Target redirect")
        XCTAssertTrue(redirected, "Redirects aren't intercepted")
        XCTAssertNil(browser.peek)
        try await resetPinnedSource(tab, source: source, browser: browser)

        // A form posting to another site: sent from the tab.
        try await clickElement("#post-button", in: web)
        let posted = await waitForLoad(of: tab, title: "Pinned Target form")
        XCTAssertTrue(posted, "Form posts aren't intercepted")
        XCTAssertNil(browser.peek)
        XCTAssertEqual(webTab.pinnedLinkPeeks, 1)
        try await resetPinnedSource(tab, source: source, browser: browser)

        // A Favorite behaves like a pinned tab.
        workspace.addToFavorites(tab.id)
        XCTAssertEqual(workspace.items[tab.id]?.section, .favorite)
        browser.selectTab(id: tab.id)
        try await clickElement("#cross", in: web)
        let favoritePeek = await waitUntil { browser.peek != nil }
        XCTAssertTrue(favoritePeek, "A Favorite sends other sites to Peek too")
        XCTAssertEqual(tab.state.url, source)
        XCTAssertEqual(webTab.pinnedLinkPeeks, 2)
        try await resetPinnedSource(tab, source: source, browser: browser)

        // A Today tab follows the link, as before.
        let today = try await openTabAndWait(source)
        let todayWeb = try webView(of: today)
        try await clickElement("#cross", in: todayWeb)
        let todayFollowed = await waitForLoad(of: today, title: "Pinned Target cross")
        XCTAssertTrue(todayFollowed, "Today tabs follow links to other sites")
        XCTAssertNil(browser.peek)
        XCTAssertEqual((today as? WebKitTab)?.pinnedLinkPeeks, 0)
        XCTAssertFalse(NSApp.isActive)
    }

    /// The site rule: registrable domains from the Public Suffix List; IPs and single-label hosts are their own site.
    func testSiteIdentityUsesRegistrableDomains() {
        XCTAssertEqual(SiteIdentity.site(ofHost: "news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(SiteIdentity.site(ofHost: "WWW.Example.COM."), "example.com")
        XCTAssertEqual(SiteIdentity.site(ofHost: "a.github.io"), "a.github.io", "github.io is a public suffix")
        XCTAssertEqual(SiteIdentity.site(ofHost: "127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(SiteIdentity.site(ofHost: "[::1]"), "::1")
        XCTAssertEqual(SiteIdentity.site(ofHost: "localhost"), "localhost")
        XCTAssertEqual(SiteIdentity.site(ofHost: "app.localhost"), "app.localhost")
        func cross(_ a: String, _ b: String) -> Bool {
            PinnedLinkPeek.leavesSite(URL(string: a)!, from: URL(string: b)!)
        }
        XCTAssertFalse(cross("https://docs.example.com/x", "https://mail.example.com/"), "Subdomains are one site")
        XCTAssertFalse(cross("http://example.com:8080/", "https://example.com/"), "Ports and http/https don't matter")
        XCTAssertTrue(cross("https://example.org/", "https://example.com/"))
        XCTAssertTrue(cross("https://b.github.io/", "https://a.github.io/"), "Two github.io sites are two sites")
        XCTAssertTrue(cross("http://localhost:80/", "http://127.0.0.1:80/"))
        XCTAssertFalse(cross("https://example.org/", "file:///tmp/x.html"), "Only from a web page")
        XCTAssertFalse(cross("mailto:a@example.org", "https://example.com/"), "Only to a web page")
        XCTAssertFalse(cross("https://example.org/", "about:blank"))
    }

    // MARK: Beta 26 review: a sign-in that ends back on the pinned site finishes in the pinned tab

    /// The pinned app on 127.0.0.1 (signed in = its `session` cookie), a sign-in provider on localhost (another site).
    /// The provider's "Authorize" link redirects back to the app's callback (GET); its "Authorize by form" button posts
    /// to the app, which answers with a page (no redirect).
    private func registerSignInPages() -> URL {
        let provider = fixtureURL("/signin/provider", secondary: true).absoluteString
        let appBase = fixtureURL("/signin/app").absoluteString.replacingOccurrences(of: "/signin/app", with: "")
        fixtureServer.registerRoute("/signin/app") { request in
            let signedIn = request.headers["cookie"]?.contains("session=") == true
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>App \(signedIn ? "signed in" : "signed out")</title>
            <style>a { display: block; margin: 8px; padding: 12px; font-size: 18px; }</style></head>
            <body><a id="signin" href="\(provider)?client=app&amp;redirect_uri=\(appBase)/signin/callback">Sign in with Fixture</a>
            <a id="plain" href="\(provider)">The provider's home page</a></body></html>
            """)
        }
        fixtureServer.registerRoute("/signin/provider") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Provider</title>
            <style>a, button { display: block; margin: 8px; padding: 12px; font-size: 18px; }</style></head>
            <body><a id="authorize" href="/signin/authorize">Authorize</a>
            <form method="post" action="\(appBase)/signin/formpost"><input type="hidden" name="code" value="f1">
            <button id="authorize-form" type="submit">Authorize by form</button></form></body></html>
            """)
        }
        fixtureServer.registerRoute("/signin/authorize") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found",
                                                headers: ["Location": "\(appBase)/signin/callback?code=one-time"], body: Data())
        }
        fixtureServer.registerRoute("/signin/callback") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found",
                                                headers: ["Location": "/signin/app", "Set-Cookie": "session=get; Path=/"],
                                                body: Data())
        }
        fixtureServer.registerRoute("/signin/formpost") { _ in
            .html("<!doctype html><html><head><title>Form signed in</title></head><body>Done</body></html>",
                  headers: ["Set-Cookie": "session=form; Path=/"])
        }
        return fixtureURL("/signin/app")
    }

    /// (Beta 26 review) "Sign in with …" from a pinned tab opens the provider in Peek; when the provider sends the
    /// person back to the pinned site, the pinned tab takes that address (the one-time code is used once, by the tab),
    /// is selected and signed in, and the Peek closes. A provider that answers with a form post the site answers with a
    /// page: the Peek closes and the pinned tab reloads, signed in. Real clicks on fixture pages.
    func testPinnedTabSignInThatEndsBackOnThePinnedSiteFinishesInThePinnedTab() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let app = registerSignInPages()
        let tab = try await openTabAndWait(app)
        XCTAssertEqual(tab.state.title, "App signed out")
        workspace.pin(tab.id)
        let web = try webView(of: tab)

        // A link (GET) back: the redirect from the provider is handed over before it is sent.
        let clicked = try await clickElement("#signin", in: web)
        XCTAssertTrue(clicked)
        let peeked = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peeked, "the provider opens in Peek")
        let peek = try XCTUnwrap(browser.peek)
        let providerLoaded = await waitForLoad(of: peek.tab, title: "Provider")
        XCTAssertTrue(providerLoaded)
        let peekWeb = try webView(of: peek.tab)
        let authorized = try await clickElement("#authorize", in: peekWeb)
        XCTAssertTrue(authorized)
        let signedIn = await waitForLoad(of: tab, title: "App signed in")
        XCTAssertTrue(signedIn, "the pinned tab finished the sign-in: \(String(describing: tab.state.title))")
        let closed = await waitUntil { browser.peek == nil }
        XCTAssertTrue(closed, "the Peek closed")
        XCTAssertEqual(browser.selectedTabID, tab.id)
        XCTAssertEqual(workspace.items[tab.id]?.section, .pinned)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/signin/callback"), 1, "the one-time code is used once")
        XCTAssertEqual(browser.pinnedTabSignInReturns, 1)
        XCTAssertNil(workspace.items[peek.tab.id], "the Peek's page didn't become a tab")

        // A form post back: the site answers it in the Peek, then the Peek closes and the pinned tab reloads.
        let clearCookie = "document.cookie = 'session=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/'; 0"
        _ = try await web.evaluateJavaScript(clearCookie)
        tab.reload()
        let signedOut = await waitForLoad(of: tab, title: "App signed out")
        XCTAssertTrue(signedOut)
        try await clickElement("#signin", in: web)
        let peekedAgain = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peekedAgain)
        let second = try XCTUnwrap(browser.peek)
        let providerAgain = await waitForLoad(of: second.tab, title: "Provider")
        XCTAssertTrue(providerAgain)
        let secondWeb = try webView(of: second.tab)
        try await clickElement("#authorize-form", in: secondWeb)
        let formSignedIn = await waitForLoad(of: tab, title: "App signed in")
        XCTAssertTrue(formSignedIn, "\(String(describing: tab.state.title))")
        let closedAgain = await waitUntil { browser.peek == nil }
        XCTAssertTrue(closedAgain)
        XCTAssertEqual(browser.selectedTabID, tab.id)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/signin/formpost"), 1, "the form is sent once")
        XCTAssertEqual(browser.pinnedTabSignInReturns, 2)

        // A pinned-tab Peek of a link that doesn't say to come back here (not a sign-in start) is an ordinary Peek.
        _ = try await web.evaluateJavaScript(clearCookie)
        try await clickElement("#plain", in: web)
        let plainPeek = await waitUntil { browser.peek != nil }
        XCTAssertTrue(plainPeek)
        let plain = try XCTUnwrap(browser.peek)
        _ = await waitForLoad(of: plain.tab, title: "Provider")
        try await clickElement("#authorize", in: try webView(of: plain.tab))
        let plainStayed = await waitForLoad(of: plain.tab, title: "App signed in")
        XCTAssertTrue(plainStayed, "a Peek that isn't a sign-in start keeps its page")
        XCTAssertTrue(browser.peek === plain)
        XCTAssertEqual(browser.pinnedTabSignInReturns, 2)
        browser.dismissOverlay()

        // A ⇧-click Peek (not from the pinned-tab rule) is left alone: going back to the site stays in the Peek.
        _ = try await web.evaluateJavaScript(clearCookie)
        try await clickElement("#signin", in: web, modifiers: .shift)
        let shiftPeek = await waitUntil { browser.peek != nil }
        XCTAssertTrue(shiftPeek)
        let third = try XCTUnwrap(browser.peek)
        _ = await waitForLoad(of: third.tab, title: "Provider")
        let thirdWeb = try webView(of: third.tab)
        try await clickElement("#authorize", in: thirdWeb)
        let stayed = await waitForLoad(of: third.tab, title: "App signed in")
        XCTAssertTrue(stayed, "a ⇧-click Peek keeps its page")
        XCTAssertTrue(browser.peek === third)
        XCTAssertEqual(browser.pinnedTabSignInReturns, 2)
        browser.dismissOverlay()
        XCTAssertFalse(NSApp.isActive)
    }

    /// (SEC-W2) A page in a pinned tab's sign-in Peek can't steer the pinned tab: its script's `location = <pinned site>`
    /// loads in the Peek, and the pinned tab keeps (reloads) its own page instead of taking the script's address.
    func testPinnedTabSignInPeekIgnoresScriptNavigationsBackToThePinnedSite() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let app = registerSignInPages()
        let appBase = app.absoluteString.replacingOccurrences(of: "/signin/app", with: "")
        fixtureServer.registerRoute("/signin/elsewhere") { _ in
            .html("<!doctype html><html><head><title>Elsewhere</title></head><body>elsewhere</body></html>")
        }
        fixtureServer.registerRoute("/signin/provider-script") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Scripted provider</title></head><body>
            <script>setTimeout(() => { location.href = '\(appBase)/signin/elsewhere?from=script'; }, 600);</script>
            </body></html>
            """)
        }
        let tab = try await openTabAndWait(app)
        workspace.pin(tab.id)
        let web = try webView(of: tab)
        let provider = fixtureURL("/signin/provider-script", secondary: true).absoluteString
        _ = try await web.evaluateJavaScript("""
        const a = document.createElement('a'); a.id = 'scripted'; a.textContent = 'Sign in (scripted)';
        a.style.cssText = 'display:block;margin:8px;padding:12px;font-size:18px';
        a.href = '\(provider)?redirect_uri=' + encodeURIComponent('\(appBase)/signin/callback');
        document.body.prepend(a); 0
        """)
        let clicked = try await clickElement("#scripted", in: web)
        XCTAssertTrue(clicked)
        let peeked = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peeked, "the provider opens in Peek")
        let reached = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: "/signin/elsewhere") >= 1 }
        XCTAssertTrue(reached, "the script's navigation went ahead in the Peek")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(tab.state.url?.path, "/signin/app", "the pinned tab never took the script's address")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/signin/elsewhere"), 1, "only the Peek loaded it")
        XCTAssertEqual(workspace.items[tab.id]?.section, .pinned)
        if browser.peek != nil { browser.dismissOverlay() }
        XCTAssertFalse(NSApp.isActive)
    }

    /// (Beta 26 review) Which Peeks hand a way back to the pinned tab: only a sign-in start that names the pinned site as
    /// where to come back, never the link's own site.
    func testSignInReturnSitesNeedTheLinkToNameThePinnedSite() {
        func sites(_ link: String, _ pages: [String]) -> Set<String> {
            PeekSession.signInReturnSites(link: URL(string: link)!, pinnedPages: pages.map { URL(string: $0) })
        }
        XCTAssertEqual(sites("https://github.com/login/oauth/authorize?client_id=1&redirect_uri=https%3A%2F%2Fapp.example.com%2Fcb",
                             ["https://app.example.com/", "https://app.example.com/board"]), ["example.com"])
        XCTAssertEqual(sites("https://idp.example.org/login?return_to=https://www.example.com/x", ["https://example.com/"]),
                         ["example.com"])
        XCTAssertTrue(sites("https://news.example.org/article", ["https://mail.google.com/"]).isEmpty,
                      "an article is not a sign-in start")
        XCTAssertTrue(sites("https://accounts.google.com/o/oauth2/auth?redirect_uri=https://news.example.org/cb",
                            ["https://mail.google.com/"]).isEmpty, "a sign-in for another site is not this tab's")
        XCTAssertTrue(sites("https://example.com/x?next=https://example.com/y", ["https://example.com/"]).isEmpty,
                      "never the link's own site")
    }
}
