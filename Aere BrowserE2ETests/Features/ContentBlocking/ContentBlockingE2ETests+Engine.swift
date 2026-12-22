@testable import Aere_Browser
import AppKit
import ContentBlockerConverter
import Foundation
import WebKit
import XCTest

/// E2E verification of SafariConverterLib conversion, vetted scriptlets, isolated ExtendedCss,
/// `$removeparam` URL cleaning, instant per-site allowlist toggles (zero shard recompiles),
/// and WKWebExtension DNR coexistence.
extension ContentBlockingE2ETests {
    func testSafariConverterLibAdvancedRulesAndWebKitCompilation() async throws {
        _ = launch()
        let rules = """
        [Adblock Plus 2.0]
        ||deny-base.example/ad.js$domain=site.example,denyallow=good.example
        ||method.example/track$method=post
        /^https:\\/\\/regex\\.example\\/ads\\/[0-9]+\\.js$/
        ||tëst-idn.example^
        ||wildcard.*^$script
        example.*##.tld-wildcard-ad
        @@||allow-doc.example^$document
        @@||allow-eh.example^$elemhide
        @@||allow-gh.example^$generichide
        @@||allow-sh.example^$specifichide
        @@||allow-js.example^$jsinject
        ||cancelled.example^
        ||cancelled.example^$badfilter
        """
        let output = FilterListConverter.convert(rules)
        XCTAssertGreaterThanOrEqual(output.converted, 12, "SafariConverterLib converts advanced modifiers")
        XCTAssertEqual(output.documentExceptions.count, 5, "Extracts $document/$elemhide/$generichide/$specifichide/$jsinject")

        let blockingText = output.blocking.joined(separator: "\n")
        XCTAssertFalse(blockingText.contains("cancelled\\.example"), "$badfilter removes the matching block rule")
        XCTAssertTrue(blockingText.contains("xn--") && blockingText.contains("idn"), "Punycode domain encoded: \(blockingText)")
        XCTAssertTrue(blockingText.contains("\"request-method\":\"post\""), "$method converted for Safari 26")

        let services = try services()
        let plan = FilterListConverter.plan(output)
        for (index, shard) in plan.shards.enumerated() {
            _ = try await services.blocker.filterShard(rules: shard, trailer: nil, hash: "advtest\(index)")
        }
        XCTAssertEqual(services.blocker.rejectedFilterRules, 0, "All converted rules compile in WebKit without bisection")
    }

    func testVettedScriptletsExecuteInPageWorldAndRawJSIsRejected() async throws {
        _ = launch()
        registerLists()

        let fetchData = #"{"status":"ORIGINAL_AD","safe":"ok"}"#
        fixtureServer.registerRoute("/engine/fetch-data") { _ in
            .init(contentType: "application/json", body: Data(fetchData.utf8))
        }
        fixtureServer.registerRoute("/engine/scriptlets") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Scriptlet Page</title></head>
            <body>
              <div id="ra-target" data-ad-attr="1" onclick="window.__clicked=1">ra</div>
              <div id="rc-target" class="ad-blur sponsored-class keep-class">rc</div>
              <div id="inline-status"></div>
              <div id="results">PENDING</div>
              <script>
                window.__inlineAllowed = false;
                window.__inlineBlocked = false;
                try { document.write('<span id="w-ok">safeText</span>'); window.__inlineAllowed = true; } catch (e) {}
              </script>
              <script>
                try { document.write('blockedInlineMarker'); window.__inlineBlocked = true; } catch (e) { window.__inlineAborted = true; }
              </script>
              <script>
                (async () => {
                  const res = {};
                  res.scVal = window.__sc_val;
                  res.scBool = window.__sc_bool;
                  const pruned = JSON.parse('{"keep":1,"adPayload":{"x":2}}');
                  res.pruneKeep = pruned.keep;
                  res.pruneRemoved = (pruned.adPayload === undefined);
                  try {
                    void window.__abortedProp;
                    res.aoprThrew = false;
                  } catch (e) {
                    res.aoprThrew = true;
                  }
                  res.inlineAllowed = Boolean(window.__inlineAllowed);
                  res.inlineAborted = Boolean(window.__inlineAborted) && !window.__inlineBlocked;

                  window.blockedTimerFlag = false;
                  window.allowedTimerFlag = false;
                  setTimeout(() => { window.blockedTimerFlag = true; }, 10);
                  setTimeout(() => { window.allowedTimerFlag = true; }, 10);

                  const fetched = await fetch('/engine/fetch-data').then(r => r.text());
                  res.fetchText = fetched;

                  await new Promise(r => setTimeout(r, 60));
                  res.timerBlocked = !window.blockedTimerFlag;
                  res.timerAllowed = Boolean(window.allowedTimerFlag);

                  const ra = document.getElementById('ra-target');
                  res.raClean = !ra.hasAttribute('data-ad-attr') && !ra.hasAttribute('onclick');

                  const rc = document.getElementById('rc-target');
                  res.rcClean = !rc.classList.contains('ad-blur')
                    && !rc.classList.contains('sponsored-class')
                    && rc.classList.contains('keep-class');

                  res.rawEvilBlocked = (window.__rawEvil === undefined && window.__rawEvil2 === undefined && document.title !== 'PWNED');
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'Scriptlet Page Done';
                })();
              </script>
            </body></html>
            """)
        }

        let scriptletList = """
        [Adblock Plus 2.0]
        127.0.0.1##+js(set, __sc_val, 42)
        127.0.0.1#%#//scriptlet('set-constant', '__sc_bool', 'true')
        127.0.0.1##+js(json-prune, adPayload)
        127.0.0.1#%#//scriptlet('aopr', '__abortedProp')
        127.0.0.1##+js(acis, document.write, blockedInlineMarker)
        127.0.0.1#%#//scriptlet('nostif', 'blockedTimerFlag', '10')
        127.0.0.1##+js(replace-fetch-response, ORIGINAL_AD, CLEAN_CONTENT, /engine/fetch-data)
        127.0.0.1#%#//scriptlet('ra', 'data-ad-attr|onclick', '#ra-target')
        127.0.0.1##+js(rc, ad-blur|sponsored-class, #rc-target)
        ! Raw JS MUST be rejected and never executed
        127.0.0.1#%#window.__rawEvil = 1;
        127.0.0.1#%#window.__rawEvil2 = 1; document.title = 'PWNED';
        """

        let check = FilterListConverter.convert(scriptletList)
        XCTAssertEqual(check.skipped["raw-js"], 2, "Raw JS rules must be strictly rejected")
        XCTAssertEqual(check.scriptlets.count, 9, "All 9 vetted scriptlet directives extracted")

        serve(list1, scriptletList, etag: "\"sc1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        let tab = browser.openTab(url: fixtureURL("/engine/scriptlets"))
        let done = await waitUntil(timeout: 10) { tab.state.title == "Scriptlet Page Done" && !tab.state.isLoading }
        if !done {
            let diag = try? await js("document.title + ' | ' + document.getElementById('results')?.textContent + ' | inline=' + window.__inlineAllowed + '/' + window.__inlineAborted + '/' + window.__inlineBlocked + ' | err=' + window.__pageErr", in: tab)
            XCTFail("Scriptlet page completed (diag: \(String(describing: diag)))")
        }
        let jsonText = try await text("#results", in: tab) ?? "{}"
        let res = (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] ?? [:]

        XCTAssertEqual(res["scVal"] as? Int, 42)
        XCTAssertEqual(res["scBool"] as? Bool, true)
        XCTAssertEqual(res["pruneKeep"] as? Int, 1)
        XCTAssertEqual(res["pruneRemoved"] as? Bool, true)
        XCTAssertEqual(res["aoprThrew"] as? Bool, true)
        XCTAssertEqual(res["inlineAllowed"] as? Bool, true)
        XCTAssertEqual(res["inlineAborted"] as? Bool, true)
        XCTAssertEqual(res["fetchText"] as? String, #"{"status":"CLEAN_CONTENT","safe":"ok"}"#)
        XCTAssertEqual(res["timerBlocked"] as? Bool, true)
        XCTAssertEqual(res["timerAllowed"] as? Bool, true)
        XCTAssertEqual(res["raClean"] as? Bool, true)
        XCTAssertEqual(res["rcClean"] as? Bool, true)
        XCTAssertEqual(res["rawEvilBlocked"] as? Bool, true)

        // Non-matched host (localhost): 127.0.0.1-scoped scriptlets do NOT run.
        let other = browser.openTab(url: fixtureURL("/engine/scriptlets", secondary: true))
        let otherDone = await waitUntil(timeout: 10) { other.state.title == "Scriptlet Page Done" && !other.state.isLoading }
        XCTAssertTrue(otherDone)
        let otherText = try await text("#results", in: other) ?? "{}"
        let otherRes = (try? JSONSerialization.jsonObject(with: Data(otherText.utf8))) as? [String: Any] ?? [:]
        XCTAssertNil(otherRes["scVal"], "set-constant must not run on non-matched host")
        XCTAssertEqual(otherRes["aoprThrew"] as? Bool, false, "aopr must not run on non-matched host")
        XCTAssertEqual(otherRes["timerBlocked"] as? Bool, false, "nostif must not run on non-matched host")
        XCTAssertEqual(otherRes["raClean"] as? Bool, false, "remove-attr must not run on non-matched host")
        XCTAssertEqual(otherRes["rcClean"] as? Bool, false, "remove-class must not run on non-matched host")
    }

    func testExtendedCssRunsInIsolatedWorldAndRejectsUnsafeCSS() async throws {
        XCTAssertEqual(ExtendedCssEngine.world.name, "aere-adblock-css")
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent("body { background: url(https://evil.test/x.png); }"))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent("@import 'https://evil.test/x.css';"))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent("div { width: expression(alert(1)); }"))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"div { background: \75 rl(https://evil.test/x.png); }"#))
        XCTAssertTrue(ExtendedCssEngine.isSafeStyleContent("div { background-color: rgb(11, 22, 33) !important; }"))

        _ = launch()
        registerLists()

        fixtureServer.registerRoute("/engine/extcss") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>ExtendedCss Page</title></head>
            <body>
              <div id="hide-has-text" class="ext-card">Sponsored Offer</div>
              <div id="keep-has-text" class="ext-card">Organic Post</div>
              <div id="parent-upward" class="parent-card"><span class="badge">Promoted</span></div>
              <div id="parent-keep" class="parent-card"><span class="badge">Article</span></div>
              <div id="abp-container" class="container"><span class="inner">AdInside</span></div>
              <div id="abp-keep" class="container"><span class="inner">Content</span></div>
              <div id="style-target" class="style-target">styled</div>
              <div id="raw-css-target" class="raw-css-target" style="border-left-style: solid;">raw</div>
              <div id="unsafe-target" class="unsafe-target">unsafe</div>
              <div id="results">PENDING</div>
              <script>
                setTimeout(() => {
                  const dyn = document.createElement('div');
                  dyn.id = 'dyn-has-text';
                  dyn.className = 'ext-card';
                  dyn.textContent = 'Sponsored Dynamic';
                  document.body.appendChild(dyn);
                }, 40);
                setTimeout(() => {
                  const styleOf = (id) => getComputedStyle(document.getElementById(id));
                  const res = {
                    hideHasText: styleOf('hide-has-text').display,
                    keepHasText: styleOf('keep-has-text').display,
                    dynHasText: styleOf('dyn-has-text').display,
                    parentUpward: styleOf('parent-upward').display,
                    parentKeep: styleOf('parent-keep').display,
                    abpContainer: styleOf('abp-container').display,
                    abpKeep: styleOf('abp-keep').display,
                    styleBg: styleOf('style-target').backgroundColor,
                    rawBorder: styleOf('raw-css-target').borderLeftWidth,
                    unsafeBg: styleOf('unsafe-target').backgroundImage
                  };
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'ExtendedCss Page Done';
                }, 140);
              </script>
            </body></html>
            """)
        }

        let extList = """
        [Adblock Plus 2.0]
        127.0.0.1#?#div.ext-card:has-text(Sponsored)
        127.0.0.1#?#span.badge:has-text(/Promoted/i):upward(.parent-card)
        127.0.0.1#?#div.container:-abp-has(span:-abp-contains(AdInside))
        127.0.0.1##.style-target:style(background-color: rgb(11, 22, 33) !important;)
        127.0.0.1#$#.raw-css-target { border-left-width: 7px !important; }
        ! Unsafe CSS MUST be rejected
        127.0.0.1#$#.unsafe-target { background-image: url(https://evil.example/a.png); }
        127.0.0.1#$#@import "https://evil.example/a.css";
        127.0.0.1#$#.unsafe-target { width: expression(alert(1)); }
        127.0.0.1##.unsafe-target:style(background-image: \\75 rl(https://evil.example/b.png))
        """

        let converted = FilterListConverter.convert(extList)
        XCTAssertEqual(converted.extendedCss.count, 5, "Only the 5 safe ExtendedCss/CSS-injection rules remain")

        serve(list1, extList, etag: "\"ext1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        let tab = browser.openTab(url: fixtureURL("/engine/extcss"))
        let done = await waitUntil(timeout: 10) { tab.state.title == "ExtendedCss Page Done" && !tab.state.isLoading }
        XCTAssertTrue(done)
        let jsonText = try await text("#results", in: tab) ?? "{}"
        let res = (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] ?? [:]

        XCTAssertEqual(res["hideHasText"] as? String, "none")
        XCTAssertEqual(res["keepHasText"] as? String, "block")
        XCTAssertEqual(res["dynHasText"] as? String, "none", "MutationObserver hides dynamically inserted nodes")
        XCTAssertEqual(res["parentUpward"] as? String, "none")
        XCTAssertEqual(res["parentKeep"] as? String, "block")
        XCTAssertEqual(res["abpContainer"] as? String, "none")
        XCTAssertEqual(res["abpKeep"] as? String, "block")
        XCTAssertEqual(res["styleBg"] as? String, "rgb(11, 22, 33)")
        XCTAssertEqual(res["rawBorder"] as? String, "7px")
        XCTAssertEqual(res["unsafeBg"] as? String, "none")

        // Verify world isolation: page world cannot see any ExtendedCss state, while aere-adblock-css world works.
        let pageType = try await driver.evaluateJavaScript("typeof window.__aereExtCss", in: webView(of: tab)) as? String
        XCTAssertEqual(pageType, "undefined")
        let worldTitle = try await webView(of: tab).evaluateJavaScript("document.title", in: nil, contentWorld: ExtendedCssEngine.world) as? String
        XCTAssertEqual(worldTitle, "ExtendedCss Page Done")
    }

    /// (Page speed 2026-12-18) The procedural-selector script runs at most once per frame and backs off on busy pages
    /// instead of re-running after every mutation batch; hiding must still keep up: a feed that keeps adding sponsored
    /// items, an item whose text node changes into an ad's, a page that keeps mutating, and (style rules only, on the
    /// other host) a page that removes the injected style element.
    func testExtendedCssKeepsUpWithFeedsTextChangesAndRemovedStyles() async throws {
        _ = launch()
        registerLists()
        fixtureServer.registerRoute("/engine/extcss-feed") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Feed</title></head>
            <body>
              <div id="feed"><div class="item" id="flip"><span id="flip-text">Organic</span></div></div>
              <div id="busy"></div>
              <div id="results">PENDING</div>
              <script>
                const feed = document.getElementById('feed');
                let n = 0;
                const add = setInterval(() => {
                  for (let k = 0; k < 3; k++) {
                    const d = document.createElement('div');
                    d.className = 'item';
                    d.id = 'i' + n;
                    d.innerHTML = '<span>' + (n % 5 === 0 ? 'Sponsored' : 'Post') + ' ' + n + '</span>';
                    feed.appendChild(d);
                    n += 1;
                  }
                  if (n >= 60) clearInterval(add);
                }, 25);
                // A busy page: one non-matching node replaced every 4 ms for 1.5 s.
                const busy = document.getElementById('busy');
                const churn = setInterval(() => { busy.textContent = String(Math.random()); }, 4);
                setTimeout(() => clearInterval(churn), 1500);
                // Only the text node changes (characterData), no node is added.
                setTimeout(() => { document.getElementById('flip-text').firstChild.data = 'Sponsored now'; }, 700);
                setTimeout(() => {
                  const items = Array.from(document.querySelectorAll('.item'));
                  const shown = (el) => getComputedStyle(el).display !== 'none';
                  const res = {
                    count: items.length,
                    adsShown: items.filter((el) => /Sponsored/.test(el.textContent) && shown(el)).map((el) => el.id),
                    postsHidden: items.filter((el) => !/Sponsored/.test(el.textContent) && !shown(el)).map((el) => el.id),
                    flip: getComputedStyle(document.getElementById('flip')).display
                  };
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'Feed Done';
                }, 2200);
              </script>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/engine/extcss-style-only") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Style only</title></head>
            <body>
              <div id="target" class="style-only-target">styled</div>
              <div id="results">PENDING</div>
              <script>
                setTimeout(() => { const s = document.getElementById('aere-extcss-style'); if (s) s.remove(); }, 300);
                setTimeout(() => {
                  document.getElementById('results').textContent = getComputedStyle(document.getElementById('target')).color;
                  document.title = 'Style only Done';
                }, 900);
              </script>
            </body></html>
            """)
        }
        // A page that polices its <style> elements from its own observer: Aere's must not fight it within one turn.
        fixtureServer.registerRoute("/engine/extcss-style-fight") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Style fight</title></head>
            <body>
              <div class="style-only-target">styled</div>
              <script>
                const drop = () => { const s = document.getElementById('aere-extcss-style'); if (s) s.remove(); };
                new MutationObserver(drop).observe(document.documentElement, { childList: true, subtree: true });
                drop();
                setTimeout(() => { document.title = 'Style fight Done'; }, 500);
              </script>
            </body></html>
            """)
        }
        let feedList = """
        [Adblock Plus 2.0]
        127.0.0.1#?#div.item:has-text(Sponsored)
        localhost##.style-only-target:style(color: rgb(1, 2, 3) !important;)
        """
        serve(list1, feedList, etag: "\"feed1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        try await scenario("feed, busy page and a text-only change") {
            let tab = browser.openTab(url: fixtureURL("/engine/extcss-feed"))
            let done = await waitUntil(timeout: 10) { tab.state.title == "Feed Done" && !tab.state.isLoading }
            XCTAssertTrue(done)
            let jsonText = try await text("#results", in: tab) ?? "{}"
            let res = (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] ?? [:]
            XCTAssertEqual(res["count"] as? Int, 61)
            XCTAssertEqual(res["adsShown"] as? [String], [], "every sponsored feed item is hidden")
            XCTAssertEqual(res["postsHidden"] as? [String], [], "no ordinary post is hidden")
            XCTAssertEqual(res["flip"] as? String, "none", "a text node that turns into an ad's is noticed")
        }
        try await scenario("style rules only: a removed style element comes back") {
            let tab = browser.openTab(url: fixtureURL("/engine/extcss-style-only", secondary: true))
            let done = await waitUntil(timeout: 10) { tab.state.title == "Style only Done" && !tab.state.isLoading }
            XCTAssertTrue(done)
            let color = try await text("#results", in: tab)
            XCTAssertEqual(color, "rgb(1, 2, 3)")
        }
        try await scenario("style rules only: a page that keeps removing the style element doesn't freeze") {
            let tab = browser.openTab(url: fixtureURL("/engine/extcss-style-fight", secondary: true))
            let done = await waitUntil(timeout: 10) { tab.state.title == "Style fight Done" }
            XCTAssertTrue(done)
        }
    }

    func testRemoveParamCleansNavigationsAndRespectsAllowlists() async throws {
        _ = launch()
        // (Privacy round 2026-12-10) This test is about the filter lists' `$removeparam` and the per-site blocking
        // switch; Aere's own tracking-parameter list (on by default, its own switch) would strip utm_* too.
        AereSettings.shared.linkCleaningEnabled = false
        registerLists()

        for path in ["/engine/rp", "/engine/rp-exempt", "/engine/rp-all", "/engine/rp-neg"] {
            fixtureServer.registerRoute(path) { _ in
                .html("""
                <!doctype html>
                <html><head><meta charset="utf-8"><title>RemoveParam Done</title></head>
                <body><div id="search"></div><script>
                  document.getElementById('search').textContent = location.search || 'EMPTY';
                </script></body></html>
                """)
            }
        }

        let rpList = """
        [Adblock Plus 2.0]
        ||127.0.0.1^$removeparam=utm_source
        ||127.0.0.1^$removeparam=/^fb_/
        @@/engine/rp-exempt^$removeparam=utm_source
        ||127.0.0.1*/engine/rp-all^$removeparam
        ||127.0.0.1*/engine/rp-neg^$removeparam=~keep
        ||localhost^$removeparam=ref,domain=localhost
        """

        serve(list1, rpList, etag: "\"rp1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        let workspace = try workspace
        workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        func openAndReadSearch(_ url: URL) async throws -> String? {
            let tab = browser.openTab(url: url)
            let done = await waitUntil(timeout: 10) { tab.state.title == "RemoveParam Done" && !tab.state.isLoading }
            XCTAssertTrue(done)
            return try await text("#search", in: tab)
        }

        let s1 = try await openAndReadSearch(fixtureURL("/engine/rp?utm_source=x&fb_clid=y&keep=1"))
        XCTAssertEqual(s1, "?keep=1", "Exact and regex removeparam strip matching params")

        let s2 = try await openAndReadSearch(fixtureURL("/engine/rp-exempt?utm_source=x&fb_clid=y&keep=1"))
        XCTAssertEqual(s2, "?utm_source=x&keep=1", "@@ removeparam exception protects utm_source while fb_clid is stripped")

        let s3 = try await openAndReadSearch(fixtureURL("/engine/rp-all?a=1&b=2"))
        XCTAssertEqual(s3, "EMPTY", "Bare $removeparam strips all query params")

        let s4 = try await openAndReadSearch(fixtureURL("/engine/rp-neg?keep=ok&drop=1&also=2"))
        XCTAssertEqual(s4, "?keep=ok", "$removeparam=~keep keeps only matching param")

        let s5 = try await openAndReadSearch(fixtureURL("/engine/rp?ref=mail&keep=1", secondary: true))
        XCTAssertEqual(s5, "?keep=1", "Domain-scoped $removeparam=ref applies on localhost")

        // Allowlisting 127.0.0.1 disables $removeparam immediately.
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.setContentBlocking(false, origin: origin, profileID: browser.currentSpace.profileID)
        let s6 = try await openAndReadSearch(fixtureURL("/engine/rp?utm_source=x&keep=1"))
        XCTAssertEqual(s6, "?utm_source=x&keep=1", "Allowlisted site skips $removeparam")
    }

    func testInstantPerSiteToggleHasZeroFilterShardRecompilesAndTogglesEverything() async throws {
        _ = launch()
        // (Privacy round 2026-12-10) This test is about the filter lists' `$removeparam` and the per-site blocking
        // switch; Aere's own tracking-parameter list (on by default, its own switch) would strip utm_* too.
        AereSettings.shared.linkCleaningEnabled = false
        registerLists()

        let png = IconBytes.png(side: 4, color: .systemGreen)
        fixtureServer.registerRoute("/engine/toggle-img.png") { _ in .init(contentType: "image/png", body: png) }
        fixtureServer.registerRoute("/engine/toggle-page") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Toggle Page</title></head>
            <body>
              <div class="toggle-cosmetic" id="cosmetic">cosmetic</div>
              <div class="ext-toggle" id="ext">HideMe</div>
              <div id="results">PENDING</div>
              <div id="load-token"></div>
              <script>
                document.getElementById('load-token').textContent = String(Date.now()) + Math.random();
                const img = document.createElement('img');
                const finish = (imgStatus) => {
                  setTimeout(() => {
                    const out = {
                      img: imgStatus,
                      cosmetic: getComputedStyle(document.getElementById('cosmetic')).display,
                      ext: getComputedStyle(document.getElementById('ext')).display,
                      scriptlet: window.__toggleConst === 99,
                      search: location.search || 'EMPTY'
                    };
                    document.getElementById('results').textContent = JSON.stringify(out);
                    document.title = 'Toggle Page Done';
                  }, 50);
                };
                img.onload = () => finish('loaded');
                img.onerror = () => finish('blocked');
                img.src = '/engine/toggle-img.png?t=' + Date.now() + Math.random();
                document.body.appendChild(img);
              </script>
            </body></html>
            """)
        }

        let toggleList = """
        [Adblock Plus 2.0]
        /engine/toggle-img.png
        ##.toggle-cosmetic
        127.0.0.1##+js(set, __toggleConst, 99)
        127.0.0.1#?#div.ext-toggle:has-text(HideMe)
        ||127.0.0.1^$removeparam=utm_toggle
        """
        serve(list1, toggleList, etag: "\"tog1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        let workspace = try workspace
        workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        let baselineShardCompiles = services.blocker.filterShardCompileCount
        XCTAssertGreaterThan(baselineShardCompiles, 0)

        func navigateAndRead(_ tab: BrowserTabHandle, url: URL) async throws -> [String: Any] {
            let oldToken = try? await loadToken(of: tab)
            tab.load(url)
            let done = await waitUntilAsync(timeout: 10) {
                guard tab.state.title == "Toggle Page Done", !tab.state.isLoading else { return false }
                guard let oldToken else { return true }
                return (try? await self.loadToken(of: tab)) != oldToken
            }
            XCTAssertTrue(done)
            let jsonText = try await text("#results", in: tab) ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] ?? [:]
        }

        let targetURL = fixtureURL("/engine/toggle-page?utm_toggle=1&keep=1")
        let tab = browser.openTab(url: targetURL)
        let firstDone = await waitUntil(timeout: 10) { tab.state.title == "Toggle Page Done" && !tab.state.isLoading }
        XCTAssertTrue(firstDone)
        var res = (try? JSONSerialization.jsonObject(with: Data((try await text("#results", in: tab) ?? "{}").utf8))) as? [String: Any] ?? [:]

        XCTAssertEqual(res["img"] as? String, "blocked")
        XCTAssertEqual(res["cosmetic"] as? String, "none")
        XCTAssertEqual(res["ext"] as? String, "none")
        XCTAssertEqual(res["scriptlet"] as? Bool, true)
        XCTAssertEqual(res["search"] as? String, "?keep=1")

        // Toggle OFF: instant allowlist with ZERO filter-shard recompiles.
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        workspace.setContentBlocking(false, origin: origin, profileID: browser.currentSpace.profileID)
        let settledOff = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(settledOff)
        XCTAssertEqual(services.blocker.filterShardCompileCount, baselineShardCompiles,
                       "Per-site toggle OFF must cause 0 filter-shard recompiles")

        res = try await navigateAndRead(tab, url: targetURL)
        XCTAssertEqual(res["img"] as? String, "loaded")
        XCTAssertEqual(res["cosmetic"] as? String, "block")
        XCTAssertEqual(res["ext"] as? String, "block")
        XCTAssertEqual(res["scriptlet"] as? Bool, false)
        XCTAssertEqual(res["search"] as? String, "?utm_toggle=1&keep=1")

        // Toggle back ON: still ZERO filter-shard recompiles, everything blocks again.
        workspace.setContentBlocking(true, origin: origin, profileID: browser.currentSpace.profileID)
        let settledOn = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(settledOn)
        XCTAssertEqual(services.blocker.filterShardCompileCount, baselineShardCompiles,
                       "Per-site toggle ON must cause 0 filter-shard recompiles")

        res = try await navigateAndRead(tab, url: targetURL)
        XCTAssertEqual(res["img"] as? String, "blocked")
        XCTAssertEqual(res["cosmetic"] as? String, "none")
        XCTAssertEqual(res["ext"] as? String, "none")
        XCTAssertEqual(res["scriptlet"] as? Bool, true)
        XCTAssertEqual(res["search"] as? String, "?keep=1")
    }

    func testWKWebExtensionDNRCoexistsCleanlyWithNativeContentBlocking() async throws {
        _ = launch()
        registerLists()

        let png = IconBytes.png(side: 4, color: .systemGreen)
        fixtureServer.registerRoute("/engine/native-block.png") { _ in .init(contentType: "image/png", body: png) }
        fixtureServer.registerRoute("/engine/ext-dnr-blocked.js") { _ in
            .init(contentType: "text/javascript", body: Data("window.__extDnrLoaded = true;".utf8))
        }
        fixtureServer.registerRoute("/engine/dnr-coexist") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Coexist Page</title></head>
            <body>
              <div class="ext-coexist" id="ext-coexist">AdCoexist</div>
              <div id="results">PENDING</div>
              <script>
                (async () => {
                  const res = {};
                  await new Promise((resolve) => {
                    const s = document.createElement('script');
                    s.onload = () => { res.dnrScript = 'loaded'; resolve(); };
                    s.onerror = () => { res.dnrScript = 'blocked'; resolve(); };
                    s.src = '/engine/ext-dnr-blocked.js?t=' + Date.now();
                    document.body.appendChild(s);
                  });
                  await new Promise((resolve) => {
                    const img = document.createElement('img');
                    img.onload = () => { res.nativeImg = 'loaded'; resolve(); };
                    img.onerror = () => { res.nativeImg = 'blocked'; resolve(); };
                    img.src = '/engine/native-block.png?t=' + Date.now();
                    document.body.appendChild(img);
                  });
                  setTimeout(() => {
                    res.scriptlet = (window.__coexistConst === 7);
                    res.extCss = getComputedStyle(document.getElementById('ext-coexist')).display;
                    document.getElementById('results').textContent = JSON.stringify(res);
                    document.title = 'Coexist Page Done';
                  }, 50);
                })();
              </script>
            </body></html>
            """)
        }

        // Write & install an unpacked MV3 extension with declarativeNetRequest static ruleset.
        let extFolder = try makeScratchDirectory("dnr-ext")
        defer { try? FileManager.default.removeItem(at: extFolder) }
        let manifest = """
        {
          "manifest_version": 3,
          "name": "DNR Test Blocker",
          "version": "1.0",
          "permissions": ["declarativeNetRequest"],
          "host_permissions": ["<all_urls>"],
          "declarative_net_request": {
            "rule_resources": [
              { "id": "ruleset_1", "enabled": true, "path": "rules.json" }
            ]
          }
        }
        """
        let dnrRules = """
        [
          {
            "id": 1,
            "priority": 1,
            "action": { "type": "block" },
            "condition": { "urlFilter": "/engine/ext-dnr-blocked.js", "resourceTypes": ["script"] }
          }
        ]
        """
        try manifest.write(to: extFolder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try dnrRules.write(to: extFolder.appendingPathComponent("rules.json"), atomically: true, encoding: .utf8)

        let services = try services()
        let browser = try browser
        let window = try mainWindow(of: browser)
        services.extensions.sourceResponder = { extFolder }
        try runCommand("extensions", in: browser)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionLoadButton", in: window))
        let permShown = await waitUntil(timeout: 10) {
            self.driver.findView(identifier: "aere.extensionPermissionCard", in: window) != nil
        }
        XCTAssertTrue(permShown)
        XCTAssertTrue(driver.pressElement(identifier: "aere.extensionPermissionAllow", in: window))
        let extIdle = await waitUntil(timeout: 10) { services.extensions.isIdle }
        XCTAssertTrue(extIdle)
        browser.dismissOverlay()

        // Also enable native filter lists.
        let nativeList = """
        [Adblock Plus 2.0]
        /engine/native-block.png
        127.0.0.1##+js(set, __coexistConst, 7)
        127.0.0.1#?#div.ext-coexist:has-text(AdCoexist)
        """
        serve(list1, nativeList, etag: "\"co1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        let tab = browser.openTab(url: fixtureURL("/engine/dnr-coexist"))
        let done = await waitUntil(timeout: 10) { tab.state.title == "Coexist Page Done" && !tab.state.isLoading }
        XCTAssertTrue(done)
        let jsonText = try await text("#results", in: tab) ?? "{}"
        let res = (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] ?? [:]

        XCTAssertEqual(res["dnrScript"] as? String, "blocked", "WKWebExtension DNR rule blocked /engine/ext-dnr-blocked.js")
        XCTAssertEqual(res["nativeImg"] as? String, "blocked", "Native WKContentRuleList blocked /engine/native-block.png")
        XCTAssertEqual(res["scriptlet"] as? Bool, true, "Native scriptlet ran alongside DNR extension")
        XCTAssertEqual(res["extCss"] as? String, "none", "Native ExtendedCss ran alongside DNR extension")
    }

    func testModifierExceptionsControlScriptletsAndExtendedCss() async throws {
        _ = launch()
        registerLists()

        fixtureServer.registerRoute("/engine/exceptions") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Exceptions Page</title></head>
            <body>
              <div id="gen-ext" class="gen-ext">GenericHideTarget</div>
              <div id="spec-ext" class="spec-ext">SpecificHideTarget</div>
              <div id="results">PENDING</div>
              <script>
                setTimeout(() => {
                  const res = {
                    genDisplay: getComputedStyle(document.getElementById('gen-ext')).display,
                    specDisplay: getComputedStyle(document.getElementById('spec-ext')).display,
                    scAllowed: window.__excBlockedConst === undefined,
                    scStillActive: window.__keptConst === 11
                  };
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'Exceptions Page Done';
                }, 80);
              </script>
            </body></html>
            """)
        }

        // On 127.0.0.1: $generichide disables generic ExtendedCss, while specific ExtendedCss still applies.
        // Cosmetic exception #@#+js disables __excBlockedConst, while __keptConst still runs.
        // On localhost: $jsinject disables all scriptlets, and $elemhide disables all ExtendedCss.
        let excList = """
        [Adblock Plus 2.0]
        ##div.gen-ext:has-text(GenericHideTarget)
        127.0.0.1#?#div.spec-ext:has-text(SpecificHideTarget)
        localhost#?#div.spec-ext:has-text(SpecificHideTarget)
        @@||127.0.0.1^$generichide
        @@||localhost^$elemhide
        @@||localhost^$jsinject
        ##+js(set, __excBlockedConst, 55)
        127.0.0.1#@#+js(set, __excBlockedConst, 55)
        ##+js(set, __keptConst, 11)
        """
        serve(list1, excList, etag: "\"ex1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        let tab1 = browser.openTab(url: fixtureURL("/engine/exceptions"))
        let done1 = await waitUntil(timeout: 10) { tab1.state.title == "Exceptions Page Done" && !tab1.state.isLoading }
        XCTAssertTrue(done1)
        let res1 = (try? JSONSerialization.jsonObject(with: Data((try await text("#results", in: tab1) ?? "{}").utf8))) as? [String: Any] ?? [:]
        XCTAssertEqual(res1["genDisplay"] as? String, "block", "$generichide suppresses generic ExtendedCss")
        XCTAssertEqual(res1["specDisplay"] as? String, "none", "$generichide keeps domain-specific ExtendedCss active")
        XCTAssertEqual(res1["scAllowed"] as? Bool, true, "#@#+js suppresses matching scriptlet")
        XCTAssertEqual(res1["scStillActive"] as? Bool, true, "Non-excepted scriptlet still runs")

        let tab2 = browser.openTab(url: fixtureURL("/engine/exceptions", secondary: true))
        let done2 = await waitUntil(timeout: 10) { tab2.state.title == "Exceptions Page Done" && !tab2.state.isLoading }
        XCTAssertTrue(done2)
        let res2 = (try? JSONSerialization.jsonObject(with: Data((try await text("#results", in: tab2) ?? "{}").utf8))) as? [String: Any] ?? [:]
        XCTAssertEqual(res2["genDisplay"] as? String, "block", "$elemhide suppresses generic ExtendedCss")
        XCTAssertEqual(res2["specDisplay"] as? String, "block", "$elemhide suppresses specific ExtendedCss")
        XCTAssertEqual(res2["scStillActive"] as? Bool, false, "$jsinject suppresses all scriptlets on localhost")
    }
}
