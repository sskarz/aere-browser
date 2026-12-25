@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Fix round 2026-12-08, stream engine-audit) The scriptlets real uBO / AdGuard lists use most after the original
/// eight, in uBO's own syntax and aliases, on a real WKWebView, including the YouTube pair
/// (`json-prune-fetch-response` / `json-prune-xhr-response`).
extension ContentBlockingE2ETests {
    static let realScriptletList = """
    [Adblock Plus 2.0]
    127.0.0.1##+js(aopw, rpAopwProp)
    127.0.0.1##+js(nosiif, rpBlockedTick, 10)
    127.0.0.1##+js(aeld, rpclick, rpHandler)
    127.0.0.1##+js(nowoif, rp-popup)
    127.0.0.1##+js(no-fetch-if, url:/rp/rp-nofetch)
    127.0.0.1##+js(acs, rpAcsApi, rpAcsMarker)
    127.0.0.1##+js(json-prune-fetch-response, playerResponse.adPlacements playerResponse.playerAds entries.[-].reel.isAd, , propsToMatch, url:/rp/yt-player)
    127.0.0.1##+js(json-prune-xhr-response, playerResponse.adPlacements playerResponse.playerAds, , propsToMatch, url:/rp/yt-xhr)
    """

    func testRealScriptletsCommonOnRealListsRunOnARealPage() async throws {
        _ = launch()
        registerLists()
        let ytBody = #"{"playerResponse":{"adPlacements":[{"id":1}],"playerAds":[{"id":2}],"videoDetails":{"id":"keep"}},"entries":[{"reel":{"isAd":true}},{"reel":{"id":"keep"}},{"reel":{"isAd":true}}]}"#
        for path in ["/rp/yt-player", "/rp/yt-xhr", "/rp/rp-nofetch.json", "/rp/rp-fetch-ok.json"] {
            fixtureServer.registerRoute(path) { _ in .init(contentType: "application/json", body: Data(ytBody.utf8)) }
        }
        fixtureServer.registerRoute("/rp/scriptlets") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>RS Loading</title></head>
            <body><div id="results">PENDING</div><script>
              (async () => {
                const res = {};
                try { window.rpAopwProp = 1; res.aopw = 'wrote'; } catch (e) { res.aopw = 'aborted'; }
                window.setInterval(function rpBlockedTick() { window.__tick = 1; }, 10);
                window.setInterval(function rpOtherTick() { window.__tick2 = 1; }, 10);
                document.addEventListener('rpclick', function rpHandler() { window.__aeld = 1; });
                document.addEventListener('rpclick', function rpOtherHandler() { window.__aeld2 = 1; });
                document.dispatchEvent(new Event('rpclick'));
                res.nowoifPatched = !Function.prototype.toString.call(window.open).includes('[native code]');
                const nofetch = await fetch('/rp/rp-nofetch.json?x=1').then((r) => r.text());
                res.nofetchBody = nofetch;
                await fetch('/rp/rp-fetch-ok.json').then((r) => r.text());
                const fetched = await fetch('/rp/yt-player?z=1').then((r) => r.json());
                res.fetchAds = fetched.playerResponse.adPlacements === undefined && fetched.playerResponse.playerAds === undefined;
                res.entries = JSON.stringify(fetched.entries);
                res.fetchKeep = fetched.playerResponse.videoDetails && fetched.playerResponse.videoDetails.id;
                const readXHR = (type) => new Promise((resolve) => {
                  const x = new XMLHttpRequest();
                  x.open('GET', '/rp/yt-xhr?t=' + type);
                  x.responseType = type;
                  x.onload = () => resolve(type === 'json' ? x.response : JSON.parse(type === 'text' ? x.responseText : x.response));
                  x.send();
                });
                for (const type of ['', 'text', 'json']) {
                  const body = await readXHR(type);
                  res['xhr' + type] = body.playerResponse.adPlacements === undefined && body.playerResponse.videoDetails.id === 'keep';
                }
                await new Promise((r) => setTimeout(r, 120));
                res.tickBlocked = window.__tick === undefined;
                res.tickOther = window.__tick2 === 1;
                res.aeldBlocked = window.__aeld === undefined;
                res.aeldOther = window.__aeld2 === 1;
                document.getElementById('results').textContent = JSON.stringify(res);
                document.title = 'RS Done';
              })();
            </script></body></html>
            """)
        }
        serve(list1, Self.realScriptletList, etag: "\"rs1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        let services = try services()
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        let plan = try XCTUnwrap(services.filterLists.plan)
        XCTAssertEqual(plan.scriptlets.count, 8, "All eight lines are accepted (skipped: \(services.filterLists.plan?.skipped ?? -1))")

        let tab = try browser.openTab(url: fixtureURL("/rp/scriptlets"))
        let done = await waitUntil(timeout: 15) { tab.state.title == "RS Done" && !tab.state.isLoading }
        if !done {
            let diag = try? await js("document.getElementById('results')?.textContent", in: tab)
            XCTFail("The scriptlet page reports: \(String(describing: diag))")
        }
        let raw = try await text("#results", in: tab) ?? "{}"
        let res = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        XCTAssertEqual(res["aopw"] as? String, "aborted", "abort-on-property-write (aopw)")
        XCTAssertEqual(res["tickBlocked"] as? Bool, true, "no-setInterval-if (nosiif)")
        XCTAssertEqual(res["tickOther"] as? Bool, true, "other intervals still run")
        XCTAssertEqual(res["aeldBlocked"] as? Bool, true, "prevent-addEventListener (aeld)")
        XCTAssertEqual(res["aeldOther"] as? Bool, true, "other listeners still run")
        XCTAssertEqual(res["nowoifPatched"] as? Bool, true, "prevent-window-open (nowoif)")
        XCTAssertEqual(res["nofetchBody"] as? String, "", "no-fetch-if answers an empty body")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/rp/rp-nofetch.json"), 0, "no-fetch-if: the request never left")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/rp/rp-fetch-ok.json"), 1, "other fetches go out")
        XCTAssertEqual(res["fetchAds"] as? Bool, true, "json-prune-fetch-response removes the ad placements")
        XCTAssertEqual(res["entries"] as? String, #"[{"reel":{"id":"keep"}}]"#, "…and the entries that are ads (Shorts), as a whole")
        XCTAssertEqual(res["fetchKeep"] as? String, "keep", "…and keeps the rest")
        XCTAssertEqual(res["xhr"] as? Bool, true, "json-prune-xhr-response, default responseType")
        XCTAssertEqual(res["xhrtext"] as? Bool, true, "json-prune-xhr-response, text")
        XCTAssertEqual(res["xhrjson"] as? Bool, true, "json-prune-xhr-response, json")

        // Not on another host.
        let other = try browser.openTab(url: fixtureURL("/rp/scriptlets", secondary: true))
        let otherDone = await waitUntil(timeout: 15) { other.state.title == "RS Done" && !other.state.isLoading }
        XCTAssertTrue(otherDone)
        let otherRaw = try await text("#results", in: other) ?? "{}"
        let otherRes = (try? JSONSerialization.jsonObject(with: Data(otherRaw.utf8))) as? [String: Any] ?? [:]
        XCTAssertEqual(otherRes["aopw"] as? String, "wrote")
        XCTAssertEqual(otherRes["fetchAds"] as? Bool, false)
        XCTAssertEqual(otherRes["nowoifPatched"] as? Bool, false)
    }

    /// (2026-12-25) Pages that lock themselves with "please allow ads", as Allrecipes and Daily Mail do.
    static let wallList = #"""
    [Adblock Plus 2.0]
    127.0.0.1##+js(rmnt, script, /wall-one|wall-two/, excludes, '/,"keep/')
    127.0.0.1##+js(trusted-replace-argument, Element.prototype.setAttribute, 1, , condition, '/error-report|location\.href/')
    127.0.0.1##+js(trusted-replace-argument, JSON.parse, 0, repl:/"wall":true/"wall":false/, condition, wall)
    127.0.0.1##+js(trusted-replace-argument, String.prototype.includes, 0, json:"b", condition, unlock)
    """#

    func testScriptletsAgainstWallsWorkBeforeThePagesOwnScriptsRun() async throws {
        _ = launch()
        registerLists()
        fixtureServer.registerRoute("/rp/wall") { _ in
            .html("""
            <!doctype html>
            <html><head><meta charset="utf-8"><title>Wall Loading</title>
            <script>window.one = 1; /* wall-one */</script>
            <script>window.two = 1; /* \(String(repeating: "x", count: 300_000)) wall-two */</script>
            <script>window.kept = 1; /* wall-one [1,"keep"] */</script>
            </head><body><script>document.write('<scr' + 'ipt>window.written = 1; /* wall-' + 'one */</scr' + 'ipt>');</script>
            <div id="results">PENDING</div><script>
              const a = document.createElement('a');
              a.setAttribute('onerror', 'location.href = "/wall"');
              a.setAttribute('title', 'fine');
              document.getElementById('results').textContent = JSON.stringify({
                one: window.one === undefined, two: window.two === undefined, kept: window.kept === 1, written: window.written === 1,
                attribute: a.getAttribute('onerror'), other: a.getAttribute('title'), json: JSON.parse('{"wall":true}').wall,
                own: 'abc'.includes('unlock'), looksNative: String(Element.prototype.setAttribute).includes('[native code]')
              });
              document.title = 'Wall Done';
            </script></body></html>
            """)
        }
        serve(list1, Self.wallList, etag: "\"w1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        let services = try services()
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        XCTAssertEqual(try XCTUnwrap(services.filterLists.plan).scriptlets.count, 4)

        func results(secondary: Bool) async throws -> [String: Any] {
            let tab = try browser.openTab(url: fixtureURL("/rp/wall", secondary: secondary))
            let done = await waitUntil(timeout: 15) { tab.state.title == "Wall Done" && !tab.state.isLoading }
            XCTAssertTrue(done)
            let raw = try await text("#results", in: tab) ?? "{}"
            return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
        }
        let res = try await results(secondary: false)
        XCTAssertEqual(res["one"] as? Bool, true, "remove-node-text: the script never ran")
        XCTAssertEqual(res["two"] as? Bool, true, "…nor a long one, which comes in pieces")
        XCTAssertEqual(res["written"] as? Bool, true, "One that the page itself writes runs at once: nothing can be earlier")
        XCTAssertEqual(res["kept"] as? Bool, true, "…but what is excluded did")
        XCTAssertEqual(res["attribute"] as? String, "", "trusted-replace-argument")
        XCTAssertEqual(res["other"] as? String, "fine", "…only what meets the condition")
        XCTAssertEqual(res["json"] as? Bool, false, "…with a pattern")
        XCTAssertEqual(res["own"] as? Bool, true, "…on a function it uses itself")
        XCTAssertEqual(res["looksNative"] as? Bool, true)

        let other = try await results(secondary: true)
        XCTAssertEqual(other["one"] as? Bool, false, "not on another host")
        XCTAssertEqual(other["json"] as? Bool, true)
    }
}
