@testable import Aere_Browser
import AppKit
import ContentBlockerConverter
import Foundation
import WebKit
import XCTest
import os

/// Adversarial QA coverage for the content-blocking engine: security/injection resistance,
/// `$removeparam` edge cases, real-reload / cross-origin / incognito / rapid per-site toggles,
/// advanced-only lists, ExtendedCss edge cases, and multi-batch exception resolution.
extension ContentBlockingE2ETests {
    func testSecurityInjectionResistanceForScriptletsAndExtendedCss() async throws {
        try resetBlockListServers()
        _ = launch()
        registerLists()

        fixtureServer.registerRoute("/engine/css-leak") { _ in
            .init(contentType: "image/png", body: IconBytes.png(side: 2, color: .systemRed))
        }
        fixtureServer.registerRoute("/engine/qa-security") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Security Page</title></head>
            <body>
              <div id="qa-breakout" class="qa-breakout">breakout</div>
              <div id="qa-css-leak" class="qa-css-leak">css-leak</div>
              <div id="results">PENDING</div>
              <script>
                setTimeout(() => {
                  const bodyBg = getComputedStyle(document.body).backgroundColor;
                  const leakBg = getComputedStyle(document.getElementById('qa-css-leak')).backgroundImage;
                  const breakoutColor = getComputedStyle(document.getElementById('qa-breakout')).color;
                  const res = {
                    pwned: window.__pwned !== undefined,
                    rawX: window.__x !== undefined,
                    evalRan: window.__evalRan !== undefined,
                    breakout1: window.__qaBreakout1,
                    breakout2: window.__qaBreakout2,
                    bodyBg,
                    leakBg,
                    breakoutColor
                  };
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'Security Page Done';
                }, 80);
              </script>
            </body></html>
            """)
        }

        // Static CSS safety checks covering comments, mixed case, hex escapes, and at-rules.
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent("div { background: u/**/rl(https://evil.test/x.png); }"))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent("div { background: url/**/(https://evil.test/x.png); }"))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent("div { background: UrL(https://evil.test/x.png); }"))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"div { background: \75\72\6c(https://evil.test/x.png); }"#))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"@\69mport "https://evil.test/x.css";"#))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"@im/**/port "https://evil.test/x.css";"#))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"@/**/import "https://evil.test/x.css";"#))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"div { background: image-set("https://evil.test/x.png" 1x); }"#))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"div { background: -webkit-image-set("https://evil.test/x.png" 1x); }"#))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"div { width: ex/**/pression(alert(1)); }"#))
        XCTAssertFalse(ExtendedCssEngine.isSafeStyleContent(#"div { content: "/*"; background: u/**/rl(https://evil.test/x.png); content: "*/"; }"#))
        XCTAssertTrue(ExtendedCssEngine.isSafeStyleContent("/* safe */ div { color: rgb(1, 2, 3); }"))

        let leakURL = fixtureURL("/engine/css-leak").absoluteString
        let hostileList = """
        [Adblock Plus 2.0]
        ! Raw JS injection attempts (must be rejected as raw-js)
        127.0.0.1#%#alert(1)
        127.0.0.1#%#/**/window.__x=1
        127.0.0.1#%#//notscriptlet()
        127.0.0.1#@%#window.__x=2
        ! Disallowed / unknown scriptlets (must be rejected as unsupported-scriptlet)
        127.0.0.1##+js(eval, window.__evalRan=1)
        127.0.0.1##+js(unknown-scriptlet, x)
        ! Vetted scriptlets with JS breakout payloads in args (serialized safely via JSON)
        127.0.0.1#%#//scriptlet('set-constant', '__qaBreakout1', "');window.__pwned=1;//")
        127.0.0.1#%#//scriptlet('set-constant', '__qaBreakout2', 'a\\\\b"c\\'d</script>')
        ! CSS exfiltration & closing-brace breakouts (must be rejected as unsafe-css / invalid)
        127.0.0.1#$#.qa-css-leak { background-image: u/**/rl(\(leakURL)); }
        127.0.0.1#$#.qa-css-leak { background-image: url/**/(\(leakURL)); }
        127.0.0.1#$#.qa-css-leak { background-image: UrL(\(leakURL)); }
        127.0.0.1#$#.qa-css-leak { background-image: \\75\\72\\6c(\(leakURL)); }
        127.0.0.1#$#@\\69mport "\(leakURL)";
        127.0.0.1#$#@im/**/port "\(leakURL)";
        127.0.0.1#$#.qa-css-leak { @\\69mport "\(leakURL)"; }
        127.0.0.1#$#.qa-css-leak { background-image: image-set("\(leakURL)" 1x); }
        127.0.0.1#$#.qa-css-leak { background-image: -webkit-image-set("\(leakURL)" 1x); }
        127.0.0.1#$#.qa-breakout { color: rgb(9, 9, 9); } body { background-color: rgb(255, 0, 0) !important; }
        127.0.0.1#$#.qa-breakout { color: rgb(9, 9, 9); } } * { display: none !important; }
        127.0.0.1##.qa-breakout:style(color: rgb(9, 9, 9); } body { background-color: rgb(255, 0, 0) !important; )
        127.0.0.1#?#div.qa-breakout:has-text(breakout):style(color: rgb(9, 9, 9); } body { background-color: rgb(255, 0, 0) !important; )
        """

        let converted = FilterListConverter.convert(hostileList)
        XCTAssertEqual(converted.skipped["raw-js"], 4, "All 4 raw-JS rules rejected")
        XCTAssertEqual(converted.skipped["unsupported-scriptlet"], 4, "eval, unknown-scriptlet, and non-brace #$#@import ABP-snippet parses rejected")
        XCTAssertEqual(converted.scriptlets.count, 2, "Only the 2 vetted scriptlets survive")
        XCTAssertEqual(converted.extendedCss.count, 0, "All exfiltration and brace-breakout CSS rules rejected")

        serve(list1, hostileList, etag: "\"sec1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        let tab = browser.openTab(url: fixtureURL("/engine/qa-security"))
        let done = await waitUntil(timeout: 10) { tab.state.title == "Security Page Done" && !tab.state.isLoading }
        XCTAssertTrue(done)
        let jsonText = try await text("#results", in: tab) ?? "{}"
        let res = (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] ?? [:]

        XCTAssertEqual(res["pwned"] as? Bool, false)
        XCTAssertEqual(res["rawX"] as? Bool, false)
        XCTAssertEqual(res["evalRan"] as? Bool, false)
        XCTAssertEqual(res["breakout1"] as? String, "');window.__pwned=1;//")
        XCTAssertEqual(res["breakout2"] as? String, #"a\b"c'd</script>"#)
        XCTAssertNotEqual(res["bodyBg"] as? String, "rgb(255, 0, 0)")
        XCTAssertEqual(res["leakBg"] as? String, "none")
        XCTAssertNotEqual(res["breakoutColor"] as? String, "rgb(9, 9, 9)")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/engine/css-leak"), 0, "Zero CSS exfiltration requests")
    }

    func testRemoveParamEdgeCasesThirdPartyFragmentsEncodingAndCrossListBadfilter() async throws {
        try resetBlockListServers()
        _ = launch()
        registerLists()

        fixtureServer.registerRoute("/engine/rp-edge") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>RP Edge Done</title></head>
            <body><div id="out"></div><script>
              document.getElementById('out').textContent = JSON.stringify({
                search: location.search,
                hash: location.hash
              });
            </script></body></html>
            """)
        }

        let loopRequests = OSAllocatedUnfairLock(initialState: 0)
        fixtureServer.registerRoute("/engine/rp-loop") { request in
            loopRequests.withLock { $0 += 1 }
            let hasLoopParam = request.query.contains("loop_param=")
            if !hasLoopParam {
                return .init(
                    statusCode: 302,
                    statusText: "Found",
                    contentType: "text/plain",
                    headers: ["Location": "/engine/rp-loop?loop_param=1&keep=1"],
                    body: Data()
                )
            }
            return .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Loop Safe</title></head>
            <body><div id="loop-search"></div><script>
              document.getElementById('loop-search').textContent = location.search;
            </script></body></html>
            """)
        }

        let listOne = """
        [Adblock Plus 2.0]
        ||127.0.0.1^$removeparam=tp_param,third-party
        ||127.0.0.1^$removeparam=tp3_param,3p
        ||127.0.0.1^$removeparam=fp_param,first-party
        ||127.0.0.1^$removeparam=utm_qa
        ||127.0.0.1^$removeparam=cross_cancel
        ||127.0.0.1^$removeparam=loop_param
        ||127.0.0.1*/engine/rp-imp^$removeparam=norm_keep
        ||127.0.0.1*/engine/rp-imp^$removeparam=imp_strip,important
        @@||127.0.0.1*/engine/rp-imp^$removeparam
        @@||127.0.0.1*/engine/rp-imp2^$removeparam=imp_specific
        ||127.0.0.1*/engine/rp-imp2^$removeparam=imp_specific,important
        """
        let listTwo = """
        [Adblock Plus 2.0]
        ||127.0.0.1^$removeparam=cross_cancel,badfilter
        """

        // Also register /engine/rp-imp and /engine/rp-imp2
        for path in ["/engine/rp-imp", "/engine/rp-imp2"] {
            fixtureServer.registerRoute(path) { _ in
                .html("""
                <!doctype html>
                <html><head><meta charset="utf-8"><title>RP Edge Done</title></head>
                <body><div id="out"></div><script>
                  document.getElementById('out').textContent = JSON.stringify({
                    search: location.search,
                    hash: location.hash
                  });
                </script></body></html>
                """)
            }
        }

        serve(list1, listOne, etag: "\"rpe1\"", lastModified: nil)
        serve(list2, listTwo, etag: "\"rpe2\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        func openEdge(_ url: URL) async throws -> (search: String, hash: String) {
            let tab = browser.openTab(url: url)
            let done = await waitUntil(timeout: 10) { tab.state.title == "RP Edge Done" && !tab.state.isLoading }
            XCTAssertTrue(done)
            let raw = try await text("#out", in: tab) ?? "{}"
            let obj = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: String] ?? [:]
            return (obj["search"] ?? "", obj["hash"] ?? "")
        }

        // 1. $third-party / $3p MUST NOT strip main-frame top-level navigations; $first-party DOES strip.
        let r1 = try await openEdge(fixtureURL("/engine/rp-edge?tp_param=1&tp3_param=2&fp_param=3&keep=ok"))
        XCTAssertEqual(r1.search, "?tp_param=1&tp3_param=2&keep=ok")

        // 2. Fragment preservation + percent-encoded values (%20, %26, +).
        let r2 = try await openEdge(fixtureURL("/engine/rp-edge?utm_qa=1&msg=hello%20world&amp=a%26b&plus=1+2#sec-2"))
        XCTAssertEqual(r2.search, "?msg=hello%20world&amp=a%26b&plus=1+2")
        XCTAssertEqual(r2.hash, "#sec-2")

        // 3. Fragment preserved when ALL query params are stripped.
        let r3 = try await openEdge(fixtureURL("/engine/rp-edge?utm_qa=only#only-hash"))
        XCTAssertEqual(r3.search, "")
        XCTAssertEqual(r3.hash, "#only-hash")

        // 4. Empty query `?` handled cleanly without errors or loops.
        let r4 = try await openEdge(fixtureURL("/engine/rp-edge?"))
        XCTAssertEqual(r4.search, "")

        // 5. $important overrides global @@...$removeparam and specific @@...$removeparam=x.
        let r5 = try await openEdge(fixtureURL("/engine/rp-imp?imp_strip=1&norm_keep=2"))
        XCTAssertEqual(r5.search, "?norm_keep=2", "$important strips even under global @@$removeparam")

        let r6 = try await openEdge(fixtureURL("/engine/rp-imp2?imp_specific=1&keep=2"))
        XCTAssertEqual(r6.search, "?keep=2", "$important overrides specific @@$removeparam=imp_specific")

        // 6. Cross-list $badfilter in list 2 cancels $removeparam=cross_cancel in list 1.
        let r7 = try await openEdge(fixtureURL("/engine/rp-edge?cross_cancel=kept&utm_qa=gone"))
        XCTAssertEqual(r7.search, "?cross_cancel=kept", "Cross-list $badfilter cancels list 1 removeparam rule")

        // 7. Redirect-loop safety: 302 loop back to ?loop_param=1 terminates cleanly.
        let loopTab = browser.openTab(url: fixtureURL("/engine/rp-loop?loop_param=1&keep=1"))
        let loopDone = await waitUntil(timeout: 10) { loopTab.state.title == "Loop Safe" && !loopTab.state.isLoading }
        XCTAssertTrue(loopDone, "Redirect loop must break cleanly")
        let reqs = loopRequests.withLock { $0 }
        XCTAssertLessThanOrEqual(reqs, 4, "Redirect loop stopped with bounded server requests (saw \(reqs))")
    }

    func testPerSiteReloadCrossOriginTransitionsIncognitoAndRapidToggles() async throws {
        try resetBlockListServers()
        _ = launch()
        // (Privacy round 2026-12-10) This test is about the filter lists' `$removeparam` and the per-site blocking
        // switch; Aere's own tracking-parameter list (on by default, its own switch) would strip utm_* too.
        AereSettings.shared.linkCleaningEnabled = false
        registerLists()

        let png = IconBytes.png(side: 4, color: .systemGreen)
        fixtureServer.registerRoute("/engine/qa-tog.png") { _ in .init(contentType: "image/png", body: png) }
        fixtureServer.registerRoute("/engine/qa-tog-page") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>QA Toggle Page</title></head>
            <body>
              <div class="qa-tog-cosmetic" id="cos">cosmetic</div>
              <div class="qa-tog-ext" id="ext">HideMeQA</div>
              <div id="results">PENDING</div>
              <div id="load-token"></div>
              <script>
                document.getElementById('load-token').textContent = String(Date.now()) + Math.random();
                const img = document.createElement('img');
                const finish = (imgStatus) => {
                  setTimeout(() => {
                    document.getElementById('results').textContent = JSON.stringify({
                      img: imgStatus,
                      cosmetic: getComputedStyle(document.getElementById('cos')).display,
                      ext: getComputedStyle(document.getElementById('ext')).display,
                      scriptlet: window.__qaTogConst === 77,
                      search: location.search || 'EMPTY'
                    });
                    document.title = 'QA Toggle Done';
                  }, 50);
                };
                img.onload = () => finish('loaded');
                img.onerror = () => finish('blocked');
                img.src = '/engine/qa-tog.png?t=' + Date.now() + Math.random();
                document.body.appendChild(img);
              </script>
            </body></html>
            """)
        }

        let togList = """
        [Adblock Plus 2.0]
        /engine/qa-tog.png
        ##.qa-tog-cosmetic
        ##+js(set, __qaTogConst, 77)
        #?#div.qa-tog-ext:has-text(HideMeQA)
        ||127.0.0.1^$removeparam=utm_qa
        ||localhost^$removeparam=utm_qa
        """
        serve(list1, togList, etag: "\"qt1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        let workspace = try workspace
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)

        let baselineShards = services.blocker.filterShardCompileCount
        XCTAssertGreaterThan(baselineShards, 0)

        func read(_ tab: BrowserTabHandle) async throws -> [String: Any] {
            let done = await waitUntil(timeout: 10) { tab.state.title == "QA Toggle Done" && !tab.state.isLoading }
            XCTAssertTrue(done)
            let raw = try await text("#results", in: tab) ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        }

        func reloadAndRead(_ tab: BrowserTabHandle) async throws -> [String: Any] {
            let old = try await loadToken(of: tab)
            tab.reload()
            let swapped = await waitUntilAsync(timeout: 10) {
                guard tab.state.title == "QA Toggle Done", !tab.state.isLoading else { return false }
                return (try? await self.loadToken(of: tab)) != old
            }
            XCTAssertTrue(swapped)
            let raw = try await text("#results", in: tab) ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        }

        func loadAndRead(_ tab: BrowserTabHandle, url: URL) async throws -> [String: Any] {
            let old = try await loadToken(of: tab)
            tab.load(url)
            let swapped = await waitUntilAsync(timeout: 10) {
                guard tab.state.title == "QA Toggle Done", !tab.state.isLoading else { return false }
                return (try? await self.loadToken(of: tab)) != old
            }
            XCTAssertTrue(swapped)
            let raw = try await text("#results", in: tab) ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        }

        let primaryURL = fixtureURL("/engine/qa-tog-page?utm_qa=1&keep=1")
        let secondaryURL = fixtureURL("/engine/qa-tog-page?utm_qa=1&keep=1", secondary: true)
        let primaryOrigin = try XCTUnwrap(Workspace.origin(of: primaryURL))
        let profileID = browser.currentSpace.profileID

        // 1. Initial load: everything blocked.
        let tab = browser.openTab(url: primaryURL)
        var res = try await read(tab)
        XCTAssertEqual(res["img"] as? String, "blocked")
        XCTAssertEqual(res["cosmetic"] as? String, "none")
        XCTAssertEqual(res["ext"] as? String, "none")
        XCTAssertEqual(res["scriptlet"] as? Bool, true)
        XCTAssertEqual(res["search"] as? String, "?keep=1")

        // 2. Toggle OFF and call real `tab.reload()`: network, cosmetic, scriptlets, ExtendedCss all turn off, 0 shard recompiles.
        workspace.setContentBlocking(false, origin: primaryOrigin, profileID: profileID)
        let settledOff = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(settledOff)
        XCTAssertEqual(services.blocker.filterShardCompileCount, baselineShards)

        res = try await reloadAndRead(tab)
        XCTAssertEqual(res["img"] as? String, "loaded")
        XCTAssertEqual(res["cosmetic"] as? String, "block")
        XCTAssertEqual(res["ext"] as? String, "block")
        XCTAssertEqual(res["scriptlet"] as? Bool, false)

        // Load with tracking param while allowlisted so tab URL retains ?utm_qa=1, then toggle ON and `tab.reload()`.
        res = try await loadAndRead(tab, url: primaryURL)
        XCTAssertEqual(res["search"] as? String, "?utm_qa=1&keep=1")

        workspace.setContentBlocking(true, origin: primaryOrigin, profileID: profileID)
        let settledOn = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(settledOn)
        XCTAssertEqual(services.blocker.filterShardCompileCount, baselineShards)

        res = try await reloadAndRead(tab)
        XCTAssertEqual(res["img"] as? String, "blocked")
        XCTAssertEqual(res["cosmetic"] as? String, "none")
        XCTAssertEqual(res["ext"] as? String, "none")
        XCTAssertEqual(res["scriptlet"] as? Bool, true)
        XCTAssertEqual(res["search"] as? String, "?keep=1")

        // 3. Same-tab cross-origin transition: 127.0.0.1 (allowlisted) -> localhost (blocked) -> 127.0.0.1 (allowlisted).
        workspace.setContentBlocking(false, origin: primaryOrigin, profileID: profileID)
        let settledAllow = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(settledAllow)

        res = try await loadAndRead(tab, url: primaryURL)
        XCTAssertEqual(res["img"] as? String, "loaded")
        XCTAssertEqual(res["scriptlet"] as? Bool, false)
        XCTAssertEqual(res["search"] as? String, "?utm_qa=1&keep=1")

        res = try await loadAndRead(tab, url: secondaryURL)
        XCTAssertEqual(res["img"] as? String, "blocked")
        XCTAssertEqual(res["cosmetic"] as? String, "none")
        XCTAssertEqual(res["ext"] as? String, "none")
        XCTAssertEqual(res["scriptlet"] as? Bool, true)
        XCTAssertEqual(res["search"] as? String, "?keep=1")

        res = try await loadAndRead(tab, url: primaryURL)
        XCTAssertEqual(res["img"] as? String, "loaded")
        XCTAssertEqual(res["cosmetic"] as? String, "block")
        XCTAssertEqual(res["ext"] as? String, "block")
        XCTAssertEqual(res["scriptlet"] as? Bool, false)
        XCTAssertEqual(res["search"] as? String, "?utm_qa=1&keep=1")
        XCTAssertEqual(services.blocker.filterShardCompileCount, baselineShards)

        // 4. Incognito ignores persistent-profile allowlist for 127.0.0.1.
        let incognito = app.openIncognitoWindow()
        let incTab = incognito.openTab(url: primaryURL)
        let incRes = try await read(incTab)
        XCTAssertEqual(incRes["img"] as? String, "blocked")
        XCTAssertEqual(incRes["cosmetic"] as? String, "none")
        XCTAssertEqual(incRes["ext"] as? String, "none")
        XCTAssertEqual(incRes["scriptlet"] as? Bool, true)
        XCTAssertEqual(incRes["search"] as? String, "?keep=1")
        incognito.window?.close()

        // 5. Rapid repeated per-site toggles leave consistent final state (ON) with 0 shard recompiles.
        workspace.setContentBlocking(false, origin: primaryOrigin, profileID: profileID)
        workspace.setContentBlocking(true, origin: primaryOrigin, profileID: profileID)
        workspace.setContentBlocking(false, origin: primaryOrigin, profileID: profileID)
        workspace.setContentBlocking(true, origin: primaryOrigin, profileID: profileID)
        let rapidSettled = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(rapidSettled)
        XCTAssertEqual(services.blocker.filterShardCompileCount, baselineShards)

        res = try await loadAndRead(tab, url: primaryURL)
        XCTAssertEqual(res["img"] as? String, "blocked")
        XCTAssertEqual(res["cosmetic"] as? String, "none")
        XCTAssertEqual(res["ext"] as? String, "none")
        XCTAssertEqual(res["scriptlet"] as? Bool, true)
        XCTAssertEqual(res["search"] as? String, "?keep=1")
    }

    func testAdvancedOnlyListExtendedCssEdgeCasesAndMultiBatchExceptions() async throws {
        try resetBlockListServers()
        _ = launch()
        registerLists()

        fixtureServer.registerRoute("/engine/qa-ext-edge") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Ext Edge Page</title></head>
            <body>
              <div id="up2-grandparent"><div class="up2-mid"><span class="up2-child">Up2Target</span></div></div>
              <div id="matches-css-hit" style="background-color: rgb(22, 33, 44);">css-hit</div>
              <div id="matches-css-keep" style="background-color: rgb(1, 2, 3);">css-keep</div>
              <div id="remove-target" class="remove-target">RemoveMe</div>
              <div id="chain-card" class="chain-card"><span class="chain-badge">PromoChain</span></div>
              <div id="proc-style" class="proc-style">StyleMe</div>
              <div id="valid-after-malformed" class="valid-after">ValidAd</div>
              <div id="search-out"></div>
              <div id="results">PENDING</div>
              <script>
                setTimeout(() => {
                  const styleOf = (id) => {
                    const el = document.getElementById(id);
                    return el ? getComputedStyle(el) : null;
                  };
                  const res = {
                    up2Display: styleOf('up2-grandparent')?.display,
                    matchesCssHit: styleOf('matches-css-hit')?.display,
                    matchesCssKeep: styleOf('matches-css-keep')?.display,
                    removedExists: document.getElementById('remove-target') !== null,
                    chainCard: styleOf('chain-card')?.display,
                    procStyleBg: styleOf('proc-style')?.backgroundColor,
                    validAfterMalformed: styleOf('valid-after-malformed')?.display,
                    scriptletRan: window.__advOnlyConst === 123,
                    search: location.search || 'EMPTY'
                  };
                  document.getElementById('results').textContent = JSON.stringify(res);
                  document.title = 'Ext Edge Done';
                }, 100);
              </script>
            </body></html>
            """)
        }

        // 1. Advanced-only list: 0 WebKit JSON rules (empty plan.shards), only scriptlets + ExtendedCss + $removeparam.
        let advOnlyList1 = """
        [Adblock Plus 2.0]
        127.0.0.1##+js(set, __advOnlyConst, 123)
        ||127.0.0.1^$removeparam=utm_adv
        127.0.0.1#?#span.up2-child:upward(2)
        127.0.0.1#?#div:matches-css(background-color: rgb(22, 33, 44))
        127.0.0.1#?#div.remove-target:has-text(RemoveMe):remove()
        127.0.0.1#?#span.chain-badge:has-text(PromoChain):upward(.chain-card)
        127.0.0.1#?#div.proc-style:has-text(StyleMe):style(background-color: rgb(44, 55, 66) !important;)
        ! Malformed selector alongside valid one
        127.0.0.1#?#div[[broken:has-text(ValidAd)
        127.0.0.1#?#div.valid-after:has-text(ValidAd)
        """
        let advOnlyList2 = """
        [Adblock Plus 2.0]
        ! Comment only beyond a harmless advanced rule
        localhost##+js(set, __otherHostOnly, 1)
        """

        let advConverted = FilterListConverter.convert(advOnlyList1)
        let advPlan = FilterListConverter.plan(advConverted)
        XCTAssertTrue(advPlan.shards.isEmpty, "Advanced-only list produces 0 WebKit JSON shards")
        XCTAssertEqual(advConverted.scriptlets.count, 1)
        XCTAssertEqual(advConverted.removeParamRules.count, 1)
        XCTAssertEqual(advConverted.extendedCss.count, 7)

        serve(list1, advOnlyList1, etag: "\"adv1\"", lastModified: nil)
        serve(list2, advOnlyList2, etag: "\"adv2\"", lastModified: nil)

        let services = try services()
        let browser = try browser
        let manager = services.filterLists
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        XCTAssertEqual(manager.phase, .ready)
        XCTAssertNil(services.filterListsError)
        XCTAssertEqual(manager.plan?.shards.isEmpty, true)

        let tab = browser.openTab(url: fixtureURL("/engine/qa-ext-edge?utm_adv=1&keep=1"))
        let done = await waitUntil(timeout: 10) { tab.state.title == "Ext Edge Done" && !tab.state.isLoading }
        XCTAssertTrue(done)
        let raw = try await text("#results", in: tab) ?? "{}"
        let res = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]

        XCTAssertEqual(res["up2Display"] as? String, "none", "Numeric :upward(2) hides grandparent")
        XCTAssertEqual(res["matchesCssHit"] as? String, "none", ":matches-css hides matching computed style")
        XCTAssertEqual(res["matchesCssKeep"] as? String, "block")
        XCTAssertEqual(res["removedExists"] as? Bool, false, ":remove() removes target node from DOM")
        XCTAssertEqual(res["chainCard"] as? String, "none", "Chained :has-text():upward(.class) hides ancestor")
        XCTAssertEqual(res["procStyleBg"] as? String, "rgb(44, 55, 66)", "Combined procedural selector + :style() applies")
        XCTAssertEqual(res["validAfterMalformed"] as? String, "none", "Malformed selector does not break valid ones")
        XCTAssertEqual(res["scriptletRan"] as? Bool, true)
        XCTAssertEqual(res["search"] as? String, "?keep=1")

        // 2. Multi-batch exception handling (> 40,000 cosmetic lines): `#@#` and `$badfilter` must not drop across chunks.
        var lines: [String] = [
            "[Adblock Plus 2.0]",
            "##.qa-batch-hidden",
            "##.qa-batch-domain-exempt",
            "||qa-cancelled.example^",
            "@@||qa-exc-cancelled.example^",
        ]
        lines.reserveCapacity(40_100)
        for i in 0..<(FilterListConverter.maxLinesPerConverterBatch + 50) {
            lines.append("##.qa-pad-\(i)")
        }
        lines.append("#@#.qa-batch-hidden")
        lines.append("127.0.0.1#@#.qa-batch-domain-exempt")
        lines.append("||qa-cancelled.example^$badfilter")
        lines.append("@@||qa-exc-cancelled.example^$badfilter")

        let bigOutput = FilterListConverter.convert(lines.joined(separator: "\n"))
        let allCosmetic = bigOutput.cosmetic.joined(separator: "\n")
        XCTAssertFalse(allCosmetic.contains("qa-batch-hidden"), "#@# across 40k batch boundary cancels ##.qa-batch-hidden")
        XCTAssertTrue(allCosmetic.contains("qa-batch-domain-exempt"))
        XCTAssertTrue(allCosmetic.contains("127.0.0.1"), "Domain exception across 40k batch adds unless-domain")
        XCTAssertFalse(bigOutput.blocking.joined(separator: "\n").contains("qa-cancelled\\.example"))
        XCTAssertFalse(bigOutput.exceptions.joined(separator: "\n").contains("qa-exc-cancelled\\.example"))

        // Verify live WebKit compilation and rendering of the multi-batch excepted rules.
        fixtureServer.registerRoute("/engine/qa-multibatch") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>MultiBatch Done</title></head>
            <body>
              <div id="h" class="qa-batch-hidden">hidden</div>
              <div id="d" class="qa-batch-domain-exempt">exempt</div>
              <div id="p" class="qa-pad-0">padded</div>
              <div id="load-token"></div>
              <script>document.getElementById('load-token').textContent = String(Date.now()) + Math.random();</script>
            </body></html>
            """)
        }
        let prevVersion = services.activeFilterPlanVersion
        serve(list1, lines.joined(separator: "\n"), etag: "\"big1\"", lastModified: nil)
        manager.checkForUpdates(force: true)
        let bigActive = await waitUntil(timeout: 25) {
            services.activeFilterPlanVersion > prevVersion && manager.phase == .ready && services.isBlockingReady
        }
        XCTAssertTrue(bigActive, "Multi-batch 40k+ list converts and compiles cleanly")

        let mbTab = browser.openTab(url: fixtureURL("/engine/qa-multibatch"))
        let mbLoaded = await waitUntil(timeout: 10) { mbTab.state.title == "MultiBatch Done" && !mbTab.state.isLoading }
        XCTAssertTrue(mbLoaded)
        let hDisplay = try await js("getComputedStyle(document.getElementById('h')).display", in: mbTab) as? String
        let dDisplay = try await js("getComputedStyle(document.getElementById('d')).display", in: mbTab) as? String
        let pDisplay = try await js("getComputedStyle(document.getElementById('p')).display", in: mbTab) as? String
        XCTAssertEqual(hDisplay, "block", "#@# across 40k batch leaves element visible")
        XCTAssertEqual(dDisplay, "block", "127.0.0.1#@# across 40k batch leaves element visible on 127.0.0.1")
        XCTAssertEqual(pDisplay, "none", "Non-excepted rules in the 40k+ list still hide")
    }
}
