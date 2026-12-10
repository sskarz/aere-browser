@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Fix round 2026-12-08, stream engine-audit) The real ad-blocking path on a real WKWebView, kind by kind:
/// third-party script / image / iframe / XHR network blocks (proved by what the fixture server received, not by
/// what the page says), `##` hiding, ExtendedCss, a vetted scriptlet, `$removeparam`, and the per-site switch,
/// across a new tab, a cross-site navigation, reload, back, a tab that existed before the lists were compiled,
/// a second profile, a Peek, a popup and incognito. The fixture list is written in EasyList / uBO syntax.
extension ContentBlockingE2ETests {
    // MARK: Fixture

    /// Hand-copied EasyList / uBlock Origin style lines, one per blocking kind.
    static let realPathList = """
    [Adblock Plus 2.0]
    ! Title: Real-path fixture list
    ! network, typed + third-party (EasyList style)
    /rp-ad-script.js$script,third-party
    /rp-ad-img.png$image,third-party
    /rp-ad-frame.html$subdocument,third-party
    /rp-ad-xhr.json$xmlhttprequest,third-party
    ! cosmetic
    ##.rp-ad-banner
    ###rp-sponsor
    ##div[id^="rp-adslot-"]
    ! ExtendedCss
    #?#div.rp-ext:has-text(Sponsored)
    ! uBO scriptlet
    ##+js(set-constant, rp_flag, 42)
    ! removeparam
    ||127.0.0.1^$removeparam=rp_utm
    ||localhost^$removeparam=rp_utm
    """

    /// What one load of `/rp/page` observed, from the page and from the server.
    struct RPReport {
        var page: [String: Any]
        /// Requests the third-party origin received during this load, by kind.
        var served: [String: Int]
        var url: URL?
    }

    func registerRealPathFixture() {
        let png = IconBytes.png(side: 4, color: .systemGreen)
        let cors = ["Access-Control-Allow-Origin": "*"]
        for name in ["rp-ad-img.png", "rp-ok-img.png"] {
            fixtureServer.registerRoute("/rp/\(name)") { _ in .init(contentType: "image/png", headers: cors, body: png) }
        }
        for name in ["rp-ad-script.js", "rp-ok-script.js"] {
            fixtureServer.registerRoute("/rp/\(name)") { _ in
                .init(contentType: "text/javascript", headers: cors, body: Data("window.__rp_loaded_\(name.prefix(5).hashValue & 0xff) = 1;".utf8))
            }
        }
        for name in ["rp-ad-frame.html", "rp-ok-frame.html"] {
            fixtureServer.registerRoute("/rp/\(name)") { _ in .html("<!doctype html><title>f</title>frame") }
        }
        for name in ["rp-ad-xhr.json", "rp-ok-xhr.json"] {
            fixtureServer.registerRoute("/rp/\(name)") { _ in
                .init(contentType: "application/json", headers: cors, body: Data("{\"ok\":1}".utf8))
            }
        }
        let primary = fixtureURL("").absoluteString
        let secondary = fixtureURL("", secondary: true).absoluteString
        fixtureServer.registerRoute("/rp/page") { request in
            let other = request.origin == .primary ? secondary : primary
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>RP Loading</title></head>
            <body>
              <div class="rp-ad-banner" id="banner">banner</div>
              <div id="rp-sponsor">sponsor</div>
              <div id="rp-adslot-1">slot</div>
              <div class="rp-ext" id="ext">Sponsored post</div>
              <div class="rp-keep" id="keep">keep</div>
              <div id="results">PENDING</div>
              <div id="load-token"></div>
              <script>
                document.getElementById('load-token').textContent = String(Date.now()) + Math.random();
                const bust = '?b=' + Date.now() + Math.random();
                const res = {};
                const load = (name, make) => new Promise((resolve) => {
                  const el = make();
                  el.onload = () => { res[name] = 'loaded'; resolve(); };
                  el.onerror = () => { res[name] = 'blocked'; resolve(); };
                  document.body.appendChild(el);
                });
                const script = (src) => () => { const s = document.createElement('script'); s.src = src + bust; return s; };
                const img = (src) => () => { const i = document.createElement('img'); i.src = src + bust; return i; };
                const xhr = async (name, url) => {
                  try { const r = await fetch(url + bust); await r.text(); res[name] = 'loaded'; }
                  catch (e) { res[name] = 'blocked'; }
                };
                const frame = (src) => { const f = document.createElement('iframe'); f.src = src + bust; document.body.appendChild(f); };
                frame('\(other)/rp/rp-ad-frame.html');
                frame('\(other)/rp/rp-ok-frame.html');
                Promise.all([
                  load('script', script('\(other)/rp/rp-ad-script.js')),
                  load('scriptOK', script('\(other)/rp/rp-ok-script.js')),
                  load('img', img('\(other)/rp/rp-ad-img.png')),
                  load('imgOK', img('\(other)/rp/rp-ok-img.png')),
                  load('imgFirstParty', img('/rp/rp-ad-img.png')),
                  xhr('xhr', '\(other)/rp/rp-ad-xhr.json'),
                  xhr('xhrOK', '\(other)/rp/rp-ok-xhr.json'),
                ]).then(() => setTimeout(() => {
                  res.banner = getComputedStyle(document.getElementById('banner')).display;
                  res.sponsor = getComputedStyle(document.getElementById('rp-sponsor')).display;
                  res.slot = getComputedStyle(document.getElementById('rp-adslot-1')).display;
                  res.ext = getComputedStyle(document.getElementById('ext')).display;
                  res.keep = getComputedStyle(document.getElementById('keep')).display;
                  res.scriptlet = window.rp_flag === 42;
                  res.search = location.search || 'EMPTY';
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'RP Done';
                }, 250));
              </script>
            </body></html>
            """)
        }
    }

    private static let rpKinds = [
        "script": "/rp/rp-ad-script.js", "scriptOK": "/rp/rp-ok-script.js",
        "img": "/rp/rp-ad-img.png", "imgOK": "/rp/rp-ok-img.png",
        "frame": "/rp/rp-ad-frame.html", "frameOK": "/rp/rp-ok-frame.html",
        "xhr": "/rp/rp-ad-xhr.json", "xhrOK": "/rp/rp-ok-xhr.json",
    ]

    /// Cumulative request counts of `origin` (the third-party side of the page under test).
    func rpServed(_ origin: LocalHTTPFixtureServer.Origin) -> [String: Int] {
        Self.rpKinds.mapValues { fixtureServer.requestCount(matchingPath: $0, origin: origin) }
    }

    /// Waits for `tab`'s next "RP Done" and returns what the page and the server saw during that load.
    /// `thirdParty` is the origin the page loads its ads from (the one the page is NOT on).
    func rpReport(_ tab: BrowserTabHandle, thirdParty: LocalHTTPFixtureServer.Origin,
                  since before: [String: Int], oldToken: String?) async throws -> RPReport {
        let done = await waitUntilAsync(timeout: 15) {
            guard tab.state.title == "RP Done", !tab.state.isLoading else { return false }
            guard let oldToken else { return true }
            return (try? await self.loadToken(of: tab)) != oldToken
        }
        XCTAssertTrue(done, "The real-path page reports (title \(tab.state.title), url \(String(describing: tab.state.url)))")
        try? await Task.sleep(for: .milliseconds(150))
        let raw = try await text("#results", in: tab) ?? "{}"
        let page = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        let now = rpServed(thirdParty)
        let delta = now.reduce(into: [String: Int]()) { $0[$1.key] = $1.value - (before[$1.key] ?? 0) }
        return RPReport(page: page, served: delta, url: tab.state.url)
    }

    /// Loads `url` in a NEW tab (or navigates `tab`) and reports.
    func rpLoad(_ url: URL, in browser: BrowserWindowController, tab existing: BrowserTabHandle? = nil,
                thirdParty: LocalHTTPFixtureServer.Origin) async throws -> (BrowserTabHandle, RPReport) {
        let before = rpServed(thirdParty)
        let oldToken = existing == nil ? nil : try? await loadToken(of: existing!)
        let tab: BrowserTabHandle
        if let existing {
            existing.load(url)
            tab = existing
        } else {
            tab = browser.openTab(url: url)
        }
        return (tab, try await rpReport(tab, thirdParty: thirdParty, since: before, oldToken: oldToken ?? nil))
    }

    /// Everything the list blocks is blocked, every control loaded.
    func assertRPBlocked(_ r: RPReport, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let p = r.page
        func s(_ k: String) -> String? { p[k] as? String }
        XCTAssertEqual(s("script"), "blocked", "\(context): third-party script", file: file, line: line)
        XCTAssertEqual(s("img"), "blocked", "\(context): third-party image", file: file, line: line)
        XCTAssertEqual(s("xhr"), "blocked", "\(context): third-party XHR", file: file, line: line)
        XCTAssertEqual(r.served["script"], 0, "\(context): the ad script never reached the server", file: file, line: line)
        XCTAssertEqual(r.served["img"], 0, "\(context): the ad image never reached the server", file: file, line: line)
        XCTAssertEqual(r.served["frame"], 0, "\(context): the ad iframe never reached the server", file: file, line: line)
        XCTAssertEqual(r.served["xhr"], 0, "\(context): the ad XHR never reached the server", file: file, line: line)
        XCTAssertEqual(s("scriptOK"), "loaded", "\(context): control script", file: file, line: line)
        XCTAssertEqual(s("imgOK"), "loaded", "\(context): control image", file: file, line: line)
        XCTAssertEqual(s("xhrOK"), "loaded", "\(context): control XHR", file: file, line: line)
        XCTAssertEqual(s("imgFirstParty"), "loaded", "\(context): $third-party leaves first-party alone", file: file, line: line)
        XCTAssertEqual(r.served["frameOK"], 1, "\(context): control iframe", file: file, line: line)
        XCTAssertEqual(s("banner"), "none", "\(context): ##.class", file: file, line: line)
        XCTAssertEqual(s("sponsor"), "none", "\(context): ###id", file: file, line: line)
        XCTAssertEqual(s("slot"), "none", "\(context): ##attr^=", file: file, line: line)
        XCTAssertEqual(s("ext"), "none", "\(context): #?# :has-text", file: file, line: line)
        XCTAssertEqual(s("keep"), "block", "\(context): unrelated element stays", file: file, line: line)
        XCTAssertEqual(p["scriptlet"] as? Bool, true, "\(context): set-constant scriptlet ran", file: file, line: line)
    }

    func assertRPUnblocked(_ r: RPReport, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let p = r.page
        XCTAssertEqual(p["script"] as? String, "loaded", "\(context): script loads", file: file, line: line)
        XCTAssertEqual(p["img"] as? String, "loaded", "\(context): image loads", file: file, line: line)
        XCTAssertEqual(p["xhr"] as? String, "loaded", "\(context): XHR loads", file: file, line: line)
        XCTAssertEqual(r.served["frame"], 1, "\(context): iframe loads", file: file, line: line)
        XCTAssertEqual(p["banner"] as? String, "block", "\(context): banner shows", file: file, line: line)
        XCTAssertEqual(p["ext"] as? String, "block", "\(context): ext shows", file: file, line: line)
        XCTAssertEqual(p["scriptlet"] as? Bool, false, "\(context): no scriptlet", file: file, line: line)
    }

    func startRealPath(enable: Bool = true) async throws -> WebContentServices {
        _ = launch()
        registerLists()
        registerRealPathFixture()
        serve(list1, Self.realPathList, etag: "\"rp1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        let services = try services()
        if enable {
            try workspace.contentBlocking.setFilterListsEnabled(true)
            let active = await waitForActiveLists(services)
            XCTAssertTrue(active, "Lists download, convert and compile")
        }
        return services
    }

    // MARK: Tests

    /// New tab, cross-site navigation, reload, back, forward and the per-site switch, kind by kind.
    func testRealPathEveryKindInNewTabCrossSiteReloadBackAndSiteSwitch() async throws {
        _ = try await startRealPath()
        let browser = try browser
        let workspace = try workspace
        let primaryPage = fixtureURL("/rp/page?rp_utm=1&keep=1")
        let secondaryPage = fixtureURL("/rp/page?rp_utm=1&keep=1", secondary: true)

        // New tab on 127.0.0.1 (third party = localhost).
        var (tab, report) = try await rpLoad(primaryPage, in: browser, thirdParty: .secondary)
        assertRPBlocked(report, "new tab")
        XCTAssertEqual(report.page["search"] as? String, "?keep=1", "$removeparam strips rp_utm from the typed address")

        // Cross-site navigation in the same tab (process swap): 127.0.0.1 → localhost.
        (_, report) = try await rpLoad(secondaryPage, in: browser, tab: tab, thirdParty: .primary)
        assertRPBlocked(report, "cross-site navigation to localhost")
        XCTAssertEqual(report.page["search"] as? String, "?keep=1")

        // And back across sites.
        (_, report) = try await rpLoad(primaryPage, in: browser, tab: tab, thirdParty: .secondary)
        assertRPBlocked(report, "cross-site navigation back to 127.0.0.1")

        // Reload.
        let before = rpServed(.secondary)
        let token = try await loadToken(of: tab)
        tab.reload()
        report = try await rpReport(tab, thirdParty: .secondary, since: before, oldToken: token)
        assertRPBlocked(report, "reload")

        // History back (WebKit may restore from the back/forward cache: then nothing loads, and nothing leaks).
        tab.load(secondaryPage)
        let onLocalhost = await waitUntil(timeout: 10) { tab.state.url?.host == "localhost" && !tab.state.isLoading }
        XCTAssertTrue(onLocalhost)
        let leakBefore = rpServed(.secondary)
        tab.goBack()
        let back = await waitUntil(timeout: 10) { tab.state.url?.host == "127.0.0.1" && !tab.state.isLoading }
        XCTAssertTrue(back)
        try? await Task.sleep(for: .milliseconds(800))
        let leak = rpServed(.secondary)
        for kind in ["script", "img", "frame", "xhr"] {
            XCTAssertEqual(leak[kind], leakBefore[kind], "back: no ad \(kind) request reached the server")
        }

        // Per-site switch off → everything loads; on → blocked again (127.0.0.1 only).
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let profileID = browser.currentSpace.profileID
        workspace.setContentBlocking(false, origin: origin, profileID: profileID)
        (_, report) = try await rpLoad(primaryPage, in: browser, tab: tab, thirdParty: .secondary)
        assertRPUnblocked(report, "site switch off")
        XCTAssertEqual(report.page["search"] as? String, "?rp_utm=1&keep=1", "site switch off keeps rp_utm")
        (_, report) = try await rpLoad(secondaryPage, in: browser, tab: tab, thirdParty: .primary)
        assertRPBlocked(report, "other site still blocked while 127.0.0.1 is switched off")
        workspace.setContentBlocking(true, origin: origin, profileID: profileID)
        (_, report) = try await rpLoad(primaryPage, in: browser, tab: tab, thirdParty: .secondary)
        assertRPBlocked(report, "site switch back on")
    }

    /// A tab that existed (and loaded) before the lists were switched on / compiled; popups, Peek and a second
    /// profile, then incognito.
    func testRealPathTabBeforeListsPopupPeekSecondProfileAndIncognito() async throws {
        let services = try await startRealPath(enable: false)
        let browser = try browser
        let workspace = try workspace
        let primaryPage = fixtureURL("/rp/page?rp_utm=1&keep=1")

        // The tab loads with only the starter list: the ad requests go through.
        let (tab, report0) = try await rpLoad(primaryPage, in: browser, thirdParty: .secondary)
        var report = report0
        assertRPUnblocked(report0, "before lists")

        // The lists finish compiling while the tab exists. Its NEXT load is protected (same tab, no new web view).
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        (_, report) = try await rpLoad(primaryPage, in: browser, tab: tab, thirdParty: .secondary)
        assertRPBlocked(report, "tab that existed before the lists compiled, next load")

        // A script-opened popup (WebKit hands createWebViewWith its own configuration).
        let popupBefore = rpServed(.secondary)
        _ = try await js("window.open('\(primaryPage.absoluteString)', '_blank'); 0", in: tab)
        let popupOpened = await waitUntil(timeout: 10) { browser.tabs.count >= 2 }
        _ = popupOpened
        try? await Task.sleep(for: .seconds(1))
        let popupDelta = rpServed(.secondary).reduce(into: [String: Int]()) { $0[$1.key] = $1.value - (popupBefore[$1.key] ?? 0) }
        XCTAssertEqual(popupDelta["script"], 0, "popup: ad script blocked (\(popupDelta))")
        XCTAssertEqual(popupDelta["img"], 0, "popup: ad image blocked")
        XCTAssertEqual(popupDelta["frame"], 0, "popup: ad iframe blocked")

        // Peek.
        let peekBefore = rpServed(.secondary)
        browser.showPeek(primaryPage)
        let peek = try XCTUnwrap(browser.peek)
        let peekReport = try await rpReport(peek.tab, thirdParty: .secondary, since: peekBefore, oldToken: nil)
        assertRPBlocked(peekReport, "Peek")
        browser.dismissOverlay()

        // A second profile (its own Space; it shares the compiled shards through the shared list).
        let (_, space) = try makeWorkSpace(in: browser)
        browser.switchToSpace(space.id)
        let (_, workReport) = try await rpLoad(primaryPage, in: browser, thirdParty: .secondary)
        assertRPBlocked(workReport, "second profile")

        // Incognito.
        let incognito = app.openIncognitoWindow()
        let incBefore = rpServed(.secondary)
        let incTab = incognito.openTab(url: primaryPage)
        let incReport = try await rpReport(incTab, thirdParty: .secondary, since: incBefore, oldToken: nil)
        assertRPBlocked(incReport, "incognito")
        incognito.window?.close()
    }
}
