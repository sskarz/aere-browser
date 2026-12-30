@testable import Aere_Browser
import AppKit
import Foundation
import os
import WebKit
import XCTest

/// (Fix round 2026-12-08, QA of stream engine-audit) Tries to break the plan cache and the new scriptlets on the real
/// path: a real WKWebView, real compiled rule lists, the loopback fixture server, lists written in uBO syntax.
extension ContentBlockingE2ETests {
    // MARK: Fixtures

    static let qaPruneBody = #"{"playerResponse":{"adPlacements":[{"id":1}],"playerAds":[{"id":2}],"videoDetails":{"id":"keep"}}}"#

    static let qaPruneList = """
    [Adblock Plus 2.0]
    127.0.0.1##+js(json-prune-fetch-response, playerResponse.adPlacements playerResponse.playerAds, , propsToMatch, url:/qa/yt)
    127.0.0.1##+js(json-prune-xhr-response, playerResponse.adPlacements playerResponse.playerAds, , propsToMatch, url:/qa/xhr)
    """

    func qaRegisterPruneRoutes() -> OSAllocatedUnfairLock<Int> {
        let body = Data(Self.qaPruneBody.utf8)
        let cors = ["X-Qa": "1"]
        for path in ["/qa/ref", "/qa/yt", "/qa/xhr", "/qa/yt-cors"] {
            fixtureServer.registerRoute(path) { _ in .init(contentType: "application/json", headers: cors, body: body) }
        }
        fixtureServer.registerRoute("/qa/yt-redirect") { _ in
            .init(statusCode: 302, statusText: "Found", contentType: "text/plain", headers: ["Location": "/qa/ref"], body: Data())
        }
        fixtureServer.registerRoute("/qa/ref-redirect") { _ in
            .init(statusCode: 302, statusText: "Found", contentType: "text/plain", headers: ["Location": "/qa/ref"], body: Data())
        }
        fixtureServer.registerRoute("/qa/yt-text") { _ in .init(contentType: "text/plain", body: Data("hello world".utf8)) }
        fixtureServer.registerRoute("/qa/yt-sse") { _ in .init(contentType: "text/event-stream", body: body) }
        fixtureServer.registerRoute("/qa/yt-slow") { _ in .init(contentType: "application/json", body: body, delay: 1.0) }
        let counter = OSAllocatedUnfairLock(initialState: 0)
        fixtureServer.registerRoute("/qa/xhr-seq") { _ in
            let n = counter.withLock { $0 += 1; return $0 }
            let json = #"{"playerResponse":{"adPlacements":[{"id":1}],"videoDetails":{"id":"seq\#(n)"}}}"#
            return .init(contentType: "application/json", body: Data(json.utf8))
        }
        return counter
    }

    func qaRawResults(_ tab: BrowserTabHandle, title: String) async throws -> [String: Any] {
        let done = await waitUntil(timeout: 20) { tab.state.title == title && !tab.state.isLoading }
        if !done {
            let diag = try? await js("document.title + ' | ' + document.getElementById('results')?.textContent", in: tab)
            XCTFail("The page never finished: \(String(describing: diag))")
        }
        let raw = try await text("#results", in: tab) ?? "{}"
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? ["parse-error": raw]
    }

    // MARK: json-prune-fetch-response / json-prune-xhr-response keep the response they replace

    func testEngineAuditJsonPruneFetchAndXhrKeepTheResponseTheyReplace() async throws {
        _ = launch()
        registerLists()
        _ = qaRegisterPruneRoutes()
        let other = fixtureURL("", secondary: true).absoluteString
        fixtureServer.registerRoute("/qa/prune") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>QA Loading</title></head>
            <body><div id="results">PENDING</div><script>
            (async () => {
              const res = {};
              const ads = (o) => JSON.stringify(o).includes('adPlacements');
              const meta = (r) => ({ path: new URL(r.url).pathname, redirected: r.redirected, type: r.type, ok: r.ok,
                status: r.status, statusText: r.statusText, ct: r.headers.get('content-type'), xqa: r.headers.get('x-qa') });
              try {
                const ref = await fetch('/qa/ref');
                res.refMeta = meta(ref); res.refAds = ads(await ref.json());
                const yt = await fetch('/qa/yt');
                res.ytMeta = meta(yt);
                const ytText = await yt.text();
                res.ytAds = ytText.includes('adPlacements'); res.ytKeep = ytText.includes('keep');
                res.ytCL = yt.headers.get('content-length'); res.ytLen = new TextEncoder().encode(ytText).length;
                const refRed = await fetch('/qa/ref-redirect');
                res.refRedMeta = meta(refRed); await refRed.text();
                const red = await fetch('/qa/yt-redirect');
                res.redMeta = meta(red); res.redAds = ads(await red.json());
                const t = await fetch('/qa/yt-text');
                res.textUsed = t.bodyUsed; res.text = await t.text();
                const s = await fetch('/qa/yt-sse');
                res.sseUsed = s.bodyUsed; res.sseAds = (await s.text()).includes('adPlacements');
                const o = await fetch('\(other)/qa/yt-cors', { mode: 'no-cors' });
                res.opaque = { type: o.type, used: o.bodyUsed, status: o.status };
                const ac = new AbortController();
                const p = fetch('/qa/yt-slow', { signal: ac.signal });
                setTimeout(() => ac.abort(), 100);
                try { await p; res.abort = 'resolved'; } catch (e) { res.abort = e.name; }
                const ac3 = new AbortController();
                const p3 = fetch(new Request('/qa/yt-slow?r=1', { signal: ac3.signal }));
                setTimeout(() => ac3.abort(), 100);
                try { await p3; res.abortReq = 'resolved'; } catch (e) { res.abortReq = e.name; }
                res.reqAds = ads(await (await fetch(new Request('/qa/yt?req=1'))).json());
                res.urlAds = ads(await (await fetch(new URL('/qa/yt?u=1', location.href))).json());
                const ac2 = new AbortController();
                res.sigAds = ads(await (await fetch('/qa/yt?s=1', { signal: ac2.signal })).json());
              } catch (e) { res.fetchError = String(e); }

              const analyse = (s) => { try { const o = JSON.parse(s); return { ads: s.includes('adPlacements'), keep: s.includes('keep') }; }
                catch (e) { return { bad: String(s).slice(0, 40) }; } };
              const read = async (x, type) => {
                if (type === 'json') return JSON.stringify(x.response);
                if (type === 'arraybuffer') return new TextDecoder().decode(x.response);
                if (type === 'blob') return await x.response.text();
                return x.responseText;
              };
              const xhr = (type) => new Promise((resolve) => {
                const x = new XMLHttpRequest();
                const seen = { states: [], errs: [] };
                x.open('GET', '/qa/xhr?t=' + type);
                x.responseType = type;
                x.onreadystatechange = () => {
                  try { if (type === '' || type === 'text') seen.states.push(x.readyState + ':' + (x.responseText.includes('adPlacements') ? 'ad' : 'clean')); }
                  catch (e) { seen.errs.push(x.readyState + ':' + e.name); }
                };
                let listener = null;
                x.addEventListener('load', async () => { listener = await read(x, type); });
                x.onload = async () => {
                  seen.onload = analyse(await read(x, type));
                  await new Promise((r) => setTimeout(r, 20));
                  seen.listener = analyse(listener === null ? 'null' : listener);
                  resolve(seen);
                };
                x.onerror = () => resolve({ error: true });
                x.send();
              });
              try {
                res.xhrTypes = {};
                for (const type of ['', 'text', 'json', 'arraybuffer', 'blob']) res.xhrTypes[type || 'default'] = await xhr(type);
                const x = new XMLHttpRequest();
                const once = (url) => new Promise((r) => { x.open('GET', url); x.onload = () => r(x.responseText); x.send(); });
                const a = await once('/qa/xhr-seq?1'); const b = await once('/qa/xhr-seq?2'); const c = await once('/qa/ref');
                res.reuse = { a: analyse(a), b: analyse(b), bId: JSON.parse(b).playerResponse.videoDetails.id, c: analyse(c) };
              } catch (e) { res.xhrError = String(e); }
              document.getElementById('results').textContent = JSON.stringify(res);
              document.title = 'QA Done';
            })();
            </script></body></html>
            """)
        }
        serve(list1, Self.qaPruneList, etag: "\"qp1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"qp2\"", lastModified: nil)
        let services = try services()
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        XCTAssertEqual(services.filterLists.plan?.scriptlets.count, 2)

        let tab = try browser.openTab(url: fixtureURL("/qa/prune"))
        let res = try await qaRawResults(tab, title: "QA Done")
        XCTAssertNil(res["fetchError"], "fetch part: \(String(describing: res["fetchError"]))")
        XCTAssertNil(res["xhrError"], "xhr part: \(String(describing: res["xhrError"]))")

        // fetch: the replacement response looks like the one it replaces.
        XCTAssertEqual(res["refAds"] as? Bool, true, "an unmatched URL is untouched")
        XCTAssertEqual(res["ytAds"] as? Bool, false, "the matched response is pruned")
        XCTAssertEqual(res["ytKeep"] as? Bool, true)
        let ref = res["refMeta"] as? [String: Any] ?? [:]
        let yt = res["ytMeta"] as? [String: Any] ?? [:]
        XCTAssertEqual(yt["path"] as? String, "/qa/yt", "response.url survives pruning (was \(String(describing: yt["path"])))")
        for key in ["redirected", "type", "ok", "status", "statusText", "ct", "xqa"] {
            XCTAssertEqual("\(String(describing: yt[key]))", "\(String(describing: ref[key]))", "pruned response's \(key) equals the unpruned one")
        }
        if let cl = res["ytCL"] as? String, let len = res["ytLen"] as? Int {
            XCTAssertEqual(Int(cl), len, "no stale content-length header on the pruned response")
        }
        let refRed = res["refRedMeta"] as? [String: Any] ?? [:]
        let red = res["redMeta"] as? [String: Any] ?? [:]
        XCTAssertEqual(refRed["redirected"] as? Bool, true)
        XCTAssertEqual(red["redirected"] as? Bool, true, "response.redirected survives pruning")
        XCTAssertEqual(red["path"] as? String, "/qa/ref", "response.url after a redirect survives pruning")
        XCTAssertEqual(res["redAds"] as? Bool, false, "a redirected matching request is pruned too")
        XCTAssertEqual(res["textUsed"] as? Bool, false, "non-JSON: the caller's body is unconsumed")
        XCTAssertEqual(res["text"] as? String, "hello world")
        XCTAssertEqual(res["sseUsed"] as? Bool, false)
        XCTAssertEqual(res["sseAds"] as? Bool, true, "an event stream is never read or rewritten")
        let opaque = res["opaque"] as? [String: Any] ?? [:]
        XCTAssertEqual(opaque["type"] as? String, "opaque", "no-cors answer stays opaque")
        XCTAssertEqual(opaque["used"] as? Bool, false)
        XCTAssertEqual(res["abort"] as? String, "AbortError", "an aborted fetch still rejects with AbortError")
        XCTAssertEqual(res["abortReq"] as? String, "AbortError", "…also when the signal is on a Request")
        XCTAssertEqual(res["reqAds"] as? Bool, false, "Request input is matched and pruned")
        XCTAssertEqual(res["urlAds"] as? Bool, false, "URL input is matched and pruned")
        XCTAssertEqual(res["sigAds"] as? Bool, false, "init.signal fetches are pruned")

        // XHR
        let types = res["xhrTypes"] as? [String: [String: Any]] ?? [:]
        for type in ["default", "text", "json"] {
            let seen = types[type] ?? [:]
            XCTAssertEqual((seen["onload"] as? [String: Any])?["ads"] as? Bool, false, "xhr \(type): onload sees the pruned body")
            XCTAssertEqual((seen["onload"] as? [String: Any])?["keep"] as? Bool, true, "xhr \(type): the rest is kept")
            XCTAssertEqual((seen["listener"] as? [String: Any])?["ads"] as? Bool, false, "xhr \(type): addEventListener('load') sees the pruned body")
            XCTAssertEqual((seen["errs"] as? [String])?.count ?? 0, 0, "xhr \(type): no read throws at any readyState (\(String(describing: seen["errs"])))")
        }
        for type in ["default", "text"] {
            let states = (types[type]?["states"] as? [String]) ?? []
            XCTAssertTrue(states.contains("4:clean"), "xhr \(type): onreadystatechange at 4 reads the pruned body (\(states))")
            XCTAssertFalse(states.contains { $0.hasPrefix("4:") && $0.hasSuffix(":ad") }, "…and never the original at 4")
        }
        for type in ["arraybuffer", "blob"] {
            let seen = types[type] ?? [:]
            let onload = seen["onload"] as? [String: Any] ?? [:]
            XCTAssertNil(onload["bad"], "xhr \(type): still a valid JSON body (\(String(describing: onload)))")
            XCTAssertEqual(onload["keep"] as? Bool, true, "xhr \(type): the body is intact")
        }
        let reuse = res["reuse"] as? [String: Any] ?? [:]
        XCTAssertEqual(reuse["bId"] as? String, "seq2", "a reused XHR reads its second response, not the first one's cached text")
        XCTAssertEqual((reuse["b"] as? [String: Any])?["ads"] as? Bool, false, "the second response is pruned")
        XCTAssertEqual((reuse["c"] as? [String: Any])?["ads"] as? Bool, true, "a reused XHR moved to an unmatched URL is untouched")
    }

    // MARK: Scriptlets never break pages where they don't match

    static let qaSafetyList = """
    [Adblock Plus 2.0]
    127.0.0.1##+js(aeld, qaclick, qaObjBlocked)
    127.0.0.1##+js(aeld, qaonce, qaMatchMe)
    127.0.0.1##+js(nowoif, qa-popup)
    127.0.0.1##+js(no-fetch-if, url:/qa/nofetch)
    127.0.0.1##+js(nosiif, qaBlockedStr)
    127.0.0.1##+js(aopw, NaN)
    127.0.0.1##+js(aopw, qaLater.flag)
    127.0.0.1##+js(aopw, qaPlain)
    """

    func testEngineAuditScriptletsNeverThrowIntoPagesWhereTheyDoNotMatch() async throws {
        _ = launch()
        registerLists()
        _ = qaRegisterPruneRoutes()
        fixtureServer.registerRoute("/qa/nofetch.json") { _ in .init(contentType: "application/json", body: Data("{\"a\":1}".utf8)) }
        fixtureServer.registerRoute("/qa/safety") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>QA Loading</title></head>
            <body><div id="results">PENDING</div><script>
            (async () => {
              const res = {};
              const T = (name, f) => { try { res[name] = f(); } catch (e) { res[name] = 'THROW ' + e.name + ': ' + e.message; } };
              T('nanAlive', () => Number.isNaN(NaN) && typeof NaN === 'number');
              window.qaLater = {};
              T('laterWrite', () => { try { qaLater.flag = 1; return 'wrote'; } catch (e) { return 'aborted'; } });
              T('laterOther', () => { qaLater.other = 2; return qaLater.other; });
              T('plainRead', () => typeof qaPlain);
              T('plainWrite', () => { try { window.qaPlain = 1; return 'wrote'; } catch (e) { return 'aborted'; } });
              let o1 = 0, o2 = 0, once = 0, sig = 0, cap = 0;
              T('aeldNull', () => { document.addEventListener('qaclick', null); return 'ok'; });
              T('aeldObjects', () => {
                document.addEventListener('qaclick', { handleEvent: function qaObjBlocked() { o1++; } });
                document.addEventListener('qaclick', { handleEvent() { o2++; } });
                document.addEventListener('qaonce', function () { once++; }, { once: true });
                const ac = new AbortController();
                document.addEventListener('qaclick', function qaSig() { sig++; }, { signal: ac.signal });
                document.addEventListener('qaclick', function qaCap() { cap++; }, true);
                document.dispatchEvent(new Event('qaclick'));
                document.dispatchEvent(new Event('qaonce'));
                document.dispatchEvent(new Event('qaonce'));
                ac.abort();
                document.dispatchEvent(new Event('qaclick'));
                return 'ok';
              });
              res.listeners = { o1, o2, once, sig, cap };
              T('oneArgIsTypeError', () => { try { document.addEventListener('x'); return false; } catch (e) { return e instanceof TypeError; } });
              T('windowTarget', () => { let n = 0; window.addEventListener('qaw', function () { n++; }); window.dispatchEvent(new Event('qaw')); return n; });
              T('woNull', () => window.open('about:blank#qa-popup') === null);
              T('woPageCode', () => { const w = window.open('about:blank#qa-popup'); return w ? 'win' : 'null'; });
              T('toStringFetch', () => typeof Function.prototype.toString.call(window.fetch));
              T('toStringOpen', () => typeof Function.prototype.toString.call(window.open));
              window.qaBlockedStr = function () { window.__bs = 1; };
              res.strId = setInterval('window.qaBlockedStr()', 10);
              res.okId = setInterval('window.__sOk = (window.__sOk || 0) + 1', 10);
              const argId = setInterval(function (a) { window.__arg = a; }, 10, 'extra');
              setTimeout(function qaBlockedStr() { window.__to = 1; }, 10);
              T('nullCallbackTimer', () => { const id = setInterval(null, 10); clearInterval(id); return 'ok'; });
              try {
                const r1 = await fetch(new Request('/qa/nofetch.json?r=1'));
                res.nfReq = [r1.status, (await r1.text()).length];
                const r2 = await fetch(new URL('/qa/nofetch.json?u=1', location.href));
                res.nfUrl = [r2.status, (await r2.text()).length];
                res.nfRef = (await (await fetch('/qa/ref')).text()).length > 0;
              } catch (e) { res.fetchError = String(e); }
              try { await fetch(); res.fetchNoArgs = 'resolved'; } catch (e) { res.fetchNoArgs = e.name; }
              await new Promise((r) => setTimeout(r, 150));
              res.timers = { bs: window.__bs === undefined, sOk: (window.__sOk || 0) >= 1, arg: window.__arg, to: window.__to };
              clearInterval(res.okId); clearInterval(argId);
              document.getElementById('results').textContent = JSON.stringify(res);
              document.title = 'QA Done';
            })();
            </script></body></html>
            """)
        }
        serve(list1, Self.qaSafetyList, etag: "\"qs1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"qs2\"", lastModified: nil)
        let services = try services()
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active)
        XCTAssertEqual(services.filterLists.plan?.scriptlets.count, 8)

        let tab = try browser.openTab(url: fixtureURL("/qa/safety"))
        let res = try await qaRawResults(tab, title: "QA Done")
        for (key, value) in res {
            if let s = value as? String, s.hasPrefix("THROW") { XCTFail("\(key) threw into the page: \(s)") }
        }
        XCTAssertNil(res["fetchError"], "\(String(describing: res["fetchError"]))")
        XCTAssertEqual(res["nanAlive"] as? Bool, true, "aopw on a non-configurable builtin leaves it alone")
        XCTAssertEqual(res["laterWrite"] as? String, "aborted", "aopw on a later-created object")
        XCTAssertEqual(res["laterOther"] as? Int, 2, "…but its other properties work")
        XCTAssertEqual(res["plainRead"] as? String, "undefined")
        XCTAssertEqual(res["plainWrite"] as? String, "aborted")
        let l = res["listeners"] as? [String: Int] ?? [:]
        XCTAssertEqual(l["o1"], 0, "a handleEvent object whose function matches is not registered")
        XCTAssertEqual(l["o2"], 2, "a non-matching listener object works")
        XCTAssertEqual(l["once"], 1, "options ({once}) pass through")
        XCTAssertEqual(l["sig"], 1, "options ({signal}) pass through")
        XCTAssertEqual(l["cap"], 2, "the capture boolean passes through")
        XCTAssertEqual(res["oneArgIsTypeError"] as? Bool, true)
        XCTAssertEqual(res["windowTarget"] as? Int, 1)
        XCTAssertEqual(res["woNull"] as? Bool, true)
        XCTAssertEqual(res["strId"] as? Int, 0, "a defused string-callback interval returns 0")
        XCTAssertGreaterThan(res["okId"] as? Int ?? 0, 0)
        let timers = res["timers"] as? [String: Any] ?? [:]
        XCTAssertEqual(timers["bs"] as? Bool, true, "the matching string callback never ran")
        XCTAssertEqual(timers["sOk"] as? Bool, true, "a non-matching string callback runs")
        XCTAssertEqual(timers["arg"] as? String, "extra", "extra timer arguments pass through")
        XCTAssertEqual(timers["to"] as? Int, 1, "setTimeout is not touched by no-setInterval-if")
        XCTAssertEqual((res["nfReq"] as? [Int])?.first, 200)
        XCTAssertEqual((res["nfReq"] as? [Int])?.last, 0, "no-fetch-if with a Request: empty body")
        XCTAssertEqual((res["nfUrl"] as? [Int])?.last, 0, "no-fetch-if with a URL object: empty body")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/nofetch.json"), 0, "neither request left the page")
        XCTAssertEqual(res["nfRef"] as? Bool, true)
        XCTAssertEqual(res["fetchNoArgs"] as? String, "TypeError")
    }

    // MARK: Hostile input at injection time

    func testEngineAuditInjectionTimeValidationRejectsWhatTheLiveConverterWouldNotProduce() async throws {
        _ = launch()
        func scriptlet(_ name: String, _ args: [String] = []) -> ScriptletRule {
            ScriptletRule(name: name, args: args, isException: false, permittedDomains: [], restrictedDomains: [], pathRegex: nil)
        }
        XCTAssertNil(ScriptletCatalog.userScript(for: [scriptlet("evil-raw", ["alert(1)"])]), "a name outside the catalog is never injected")
        XCTAssertNil(ScriptletCatalog.userScript(for: [scriptlet("constructor"), scriptlet("__proto__")]))
        let mixed = try XCTUnwrap(ScriptletCatalog.userScript(for: [scriptlet("evil-raw", ["x"]), scriptlet("set-constant", ["qa", "1"])]))
        XCTAssertTrue(mixed.source.contains("set-constant"))
        XCTAssertFalse(mixed.source.contains("evil-raw"))

        func css(selector: String, raw: String? = nil, style: String? = nil) -> ExtendedCssRule {
            ExtendedCssRule(rawContent: raw ?? selector, selector: selector, style: style, isException: false, isExtended: false,
                            permittedDomains: [], restrictedDomains: [], pathRegex: nil)
        }
        XCTAssertNotNil(ExtendedCssEngine.userScript(for: [css(selector: ".ad", style: "display: none !important")]))
        XCTAssertNil(ExtendedCssEngine.userScript(for: [css(selector: ".ad", style: "background: url(http://evil.test/p.png)")]), "style url(")
        XCTAssertNil(ExtendedCssEngine.userScript(for: [css(selector: ".ad", raw: ".ad{background:url(http://evil.test/p.png)}", style: "display:none")]), "raw url(")
        // A cache edited by hand can carry a selector the raw text doesn't show: the selector is injected into a style element.
        XCTAssertNil(ExtendedCssEngine.userScript(for: [css(selector: "x { background: url(http://evil.test/p.png) } y", raw: ".ad", style: "display:none")]), "selector url(")
        XCTAssertNil(ExtendedCssEngine.userScript(for: [css(selector: "x { background: \\75 rl(http://evil.test/p.png) }", raw: ".ad", style: "display:none")]), "selector url( by escape")
        XCTAssertNil(ExtendedCssEngine.userScript(for: [css(selector: "@import 'http://evil.test/a.css'; y", raw: ".ad", style: "display:none")]), "selector @import")
    }

    /// (Security audit 2026-12-12) A list subscribed to by address can't rewrite responses or plant arbitrary strings;
    /// the built-in lists keep both, and a custom list keeps the scriptlets that only remove or neutralise.
    func testEngineAuditCustomListsCannotUseTrustedScriptletsOrArbitraryConstants() async throws {
        _ = launch()
        let list = """
        [Adblock Plus 2.0]
        bank.example##+js(trusted-replace-fetch-response, ORIGINAL_IBAN, EVIL_IBAN, /api/)
        bank.example##+js(replace-fetch-response, ORIGINAL, EVIL)
        bank.example##+js(trusted-replace-argument, JSON.parse, 0, repl:/ORIGINAL/EVIL/)
        bank.example##+js(set-constant, config.scriptBase, https://evil.example/)
        bank.example##+js(set-constant, config.retries, 99999)
        bank.example##+js(set-constant, ads.enabled, false)
        bank.example##+js(set-constant, ads.count, 0)
        bank.example##+js(set-constant, ads.slots, -1)
        bank.example##+js(set-constant, ads.init, noopFunc)
        bank.example##+js(json-prune, adPlacements)
        """
        let custom = FilterListConverter.convert(list, trusted: false)
        XCTAssertEqual(custom.skipped["untrusted-scriptlet"], 5, "the three rewriters and both unsafe constants dropped")
        XCTAssertFalse(custom.scriptlets.contains { $0.name == "trusted-replace-fetch-response" })
        XCTAssertFalse(custom.scriptlets.contains { $0.args.contains("https://evil.example/") })
        XCTAssertEqual(custom.scriptlets.count, 5, "safe constants and json-prune kept")

        let builtIn = FilterListConverter.convert(list)
        XCTAssertNil(builtIn.skipped["untrusted-scriptlet"], "built-in lists keep their trusted scriptlets")
        XCTAssertTrue(builtIn.scriptlets.contains { $0.name == "trusted-replace-fetch-response" })
    }

    // MARK: Plan cache: what a damaged or edited cache can and cannot do

    /// A session whose lists are downloaded, compiled and cached. Returns the cache file and the primed plan.
    func qaPrime(storageID: UUID, listText: String = ContentBlockingE2ETests.realPathList) async throws -> (cache: URL, plan: FilterListConverter.ShardPlan) {
        _ = relaunchSession(storageID: storageID, arguments: qaLaunchArguments())
        qaServe(listText)
        let services = try services()
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active, "priming: lists download, convert, compile")
        let cache = FilterListManager.planCacheURL(in: services.filterLists.directory)
        let written = await waitUntil(timeout: 20) { FileManager.default.fileExists(atPath: cache.path) }
        XCTAssertTrue(written, "priming: plan-cache.json written")
        return (cache, try XCTUnwrap(services.filterLists.plan))
    }

    func qaLaunchArguments() -> [String] {
        let urls = [fixtureURL("/abp/easylist.txt"), fixtureURL("/abp/easyprivacy.txt")].map(\.absoluteString)
        return ["-AppleInterfaceStyle", "Light", "--blocklist-urls=" + urls.joined(separator: ",")]
    }

    func qaServe(_ listText: String = ContentBlockingE2ETests.realPathList) {
        registerLists()
        registerRealPathFixture()
        serve(list1, listText, etag: "\"qa-l1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"qa-l2\"", lastModified: nil)
    }

    func qaRelaunch(_ storageID: UUID, listText: String = ContentBlockingE2ETests.realPathList) {
        _ = relaunchSession(storageID: storageID, arguments: qaLaunchArguments())
        qaServe(listText)
    }

    /// Ends `.ready`, no compile error in the card, and every kind blocked on a fresh load.
    func qaAssertReadyAndBlocking(_ services: WebContentServices, _ context: String, timeout: TimeInterval = 60) async throws {
        let active = await waitForActiveLists(services, timeout: timeout)
        XCTAssertTrue(active, "\(context): lists active (phase \(services.filterLists.phase))")
        XCTAssertEqual(services.filterLists.phase, .ready, "\(context): phase")
        XCTAssertNil(services.filterListsError, "\(context): no lingering compile error in the card")
        // (The cached rules can be compiled, and block, a moment before the full conversion takes their place.)
        let isReplaced = await waitUntil(timeout: 20) { !services.filterLists.planIsCachePlaceholder && services.filterLists.phase == .ready }
        XCTAssertTrue(isReplaced, "\(context): the placeholder was replaced")
        // A relaunched session wakes its restored selection 0.5 s after launch; that reload of the previous
        // run's page also requests the control iframe and would be counted in this load's delta.
        try await Task.sleep(for: .milliseconds(1500))
        let (_, report) = try await rpLoad(fixtureURL("/rp/page?rp_utm=1&keep=1"), in: try browser, thirdParty: .secondary)
        assertRPBlocked(report, context)
    }

    func testEngineAuditDamagedOrEditedPlanCacheNeverBecomesAPlan() async throws {
        let storageID = UUID()
        let (cacheFile, _) = try await qaPrime(storageID: storageID)
        let manager = try services().filterLists
        let directory = manager.directory
        let active = manager.activeSources
        let original = try Data(contentsOf: cacheFile)
        XCTAssertNotNil(FilterListManager.readPlanCache(directory: directory, active: active), "control: the real cache reads")

        func edited(_ change: (inout [String: Any]) -> Void) throws -> Data {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            change(&json)
            return try JSONSerialization.data(withJSONObject: json)
        }
        let evilScriptlet: [String: Any] = ["name": "evil-raw", "args": ["alert(1)"], "isException": false,
                                            "permittedDomains": [String](), "restrictedDomains": [String]()]
        let variants: [(String, Data)] = [
            ("empty file", Data()),
            ("truncated", original.prefix(original.count / 2)),
            ("not json", Data("<html>".utf8)),
            ("json null", Data("null".utf8)),
            ("json array", Data("[]".utf8)),
            ("empty object", Data("{}".utf8)),
            ("wrong types", Data(#"{"key":1,"hashes":"x"}"#.utf8)),
            ("empty hashes", try edited { $0["hashes"] = [String]() }),
            ("path-like shard hash", try edited { $0["hashes"] = ["../../../../etc/passwd"] }),
            ("uppercase / non-hex hash", try edited { $0["hashes"] = ["ZZZZ"] }),
            ("empty-string hash", try edited { $0["hashes"] = [""] }),
            ("600 hashes", try edited { $0["hashes"] = (0..<600).map { String(format: "%024x", $0) } }),
            ("scriptlet outside the catalog", try edited { $0["scriptlets"] = ((($0["scriptlets"] as? [[String: Any]]) ?? []) + [evilScriptlet]) }),
            ("wrong key", try edited { $0["key"] = "deadbeef" }),
        ]
        for (name, data) in variants {
            try data.write(to: cacheFile)
            XCTAssertNil(FilterListManager.readPlanCache(directory: directory, active: active), "\(name) is not a cache")
        }

        // A list updated on disk (new download time, or a different size) invalidates the cache.
        try original.write(to: cacheFile)
        XCTAssertNotNil(FilterListManager.readPlanCache(directory: directory, active: active))
        let states = FilterListManager.readState(in: directory)
        var later = states
        for key in later.keys { later[key]?.fetchedAt = Date().addingTimeInterval(3600) }
        FilterListManager.writeState(later, in: directory)
        XCTAssertNil(FilterListManager.readPlanCache(directory: directory, active: active), "a newer fetchedAt invalidates the cache")
        FilterListManager.writeState(states, in: directory)
        XCTAssertNotNil(FilterListManager.readPlanCache(directory: directory, active: active))
        let textFile = FilterListManager.textURL(for: try XCTUnwrap(active.first), in: directory)
        let text = try Data(contentsOf: textFile)
        try (text + Data("\n! one more line\n".utf8)).write(to: textFile)
        XCTAssertNil(FilterListManager.readPlanCache(directory: directory, active: active), "a different list size invalidates the cache")
        try text.write(to: textFile)
        XCTAssertNotNil(FilterListManager.readPlanCache(directory: directory, active: active))

        // And a launch with the hostile file: no placeholder, the full conversion, real blocking, nothing from the edit.
        try edited {
            $0["hashes"] = ["../../x"]
            $0["scriptlets"] = [evilScriptlet]
        }.write(to: cacheFile)
        qaRelaunch(storageID)
        let services = try services()
        try await qaAssertReadyAndBlocking(services, "after a hostile cache")
        XCTAssertEqual(services.filterLists.cachedPlansInstalled, 0, "a cache that fails validation is never installed")
        XCTAssertFalse(services.filterLists.plan?.scriptlets.contains { $0.name == "evil-raw" } ?? true)

        // A truncated file at launch.
        try original.prefix(original.count / 3).write(to: FilterListManager.planCacheURL(in: services.filterLists.directory))
        qaRelaunch(storageID)
        let again = try self.services()
        try await qaAssertReadyAndBlocking(again, "after a truncated cache")
        XCTAssertEqual(again.filterLists.cachedPlansInstalled, 0)
    }

    func testEngineAuditUpdatedListOnDiskDoesNotUseTheOldCache() async throws {
        let storageID = UUID()
        let (cacheFile, primed) = try await qaPrime(storageID: storageID)
        let manager = try services().filterLists
        let directory = manager.directory
        let source = try XCTUnwrap(manager.activeSources.first { $0.url.absoluteString.hasSuffix("easylist.txt") })
        // The list changed on disk since the cache was written (as if an update finished while the app was closed).
        let textFile = FilterListManager.textURL(for: source, in: directory)
        try (try Data(contentsOf: textFile) + Data("\n/rp-qa-extra.png$image\n".utf8)).write(to: textFile)
        var states = FilterListManager.readState(in: directory)
        states[source.url.absoluteString]?.fetchedAt = Date().addingTimeInterval(5)
        FilterListManager.writeState(states, in: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheFile.path))
        qaRelaunch(storageID)
        let services = try services()
        try await qaAssertReadyAndBlocking(services, "after the list changed on disk")
        XCTAssertEqual(services.filterLists.cachedPlansInstalled, 0, "the old cache is not used for a changed list")
        XCTAssertEqual(services.filterLists.plan?.filters ?? 0, primed.filters + 1, "the new rule is in the plan")
    }

    /// (2026-12-30) A list that came again with the same rules and only another date in its head: the cache holds for the next launch.
    func testEngineAuditAListFetchedAgainWithTheSameRulesKeepsTheCache() async throws {
        let storageID = UUID()
        let (cacheFile, primed) = try await qaPrime(storageID: storageID)
        let manager = try services().filterLists, before = try Data(contentsOf: cacheFile), conversions = manager.conversionCount
        serve(list1, "! Last modified: today\n" + ContentBlockingE2ETests.realPathList, etag: "\"qa-l1-again\"", lastModified: nil)
        manager.checkForUpdates(force: true)
        let isConverted = await waitUntil(timeout: 20) { manager.conversionCount > conversions && manager.phase == .ready }
        XCTAssertTrue(isConverted)
        XCTAssertEqual(manager.plan, primed, "the rules are the same")
        let isWritten = await waitUntil(timeout: 10) { (try? Data(contentsOf: cacheFile)) != before }
        XCTAssertTrue(isWritten)
        qaRelaunch(storageID)
        let services = try services()
        try await qaAssertReadyAndBlocking(services, "after the list came again")
        XCTAssertEqual(services.filterLists.cachedPlansInstalled, 1)
    }

    func testEngineAuditShardsEvictedFromWebKitsStoreFallBackAndStillBlock() async throws {
        let storageID = UUID()
        _ = try await qaPrime(storageID: storageID)
        let primedServices = try services()
        await primedServices.blocker.removeFilterShards(keeping: [])
        qaRelaunch(storageID)
        let services = try services()
        try await qaAssertReadyAndBlocking(services, "after the shards were evicted")
        XCTAssertEqual(services.filterLists.cachedPlansInstalled, 1)
        XCTAssertGreaterThan(services.activeFilterShardCount, 0)
        XCTAssertGreaterThanOrEqual(services.blocker.filterShardCompileCount, 1, "the shards were compiled again from the conversion")
    }

    func testEngineAuditTogglingListsWhileThePlaceholderCompilesEndsReadyAndBlocking() async throws {
        let storageID = UUID()
        _ = try await qaPrime(storageID: storageID)
        qaRelaunch(storageID)
        let services = try services()
        let content = try XCTUnwrap(workspace.contentBlocking)
        let second = try XCTUnwrap(services.filterLists.allSources.first { $0.url.absoluteString.hasSuffix("easyprivacy.txt") })
        // Invariant: `.ready` is never reported before WebKit has the current plan's rules (placeholder swap included).
        var readyBeforeCompiled = 0
        for _ in 0..<200 {
            let m = services.filterLists
            if m.phase == .ready, m.plan != nil, services.activeFilterPlanVersion != m.planVersion { readyBeforeCompiled += 1 }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(readyBeforeCompiled, 0, "phase was .ready while the plan's compile was still in flight")
        // Straight after launch, while the cached plan's compile may still be in flight.
        content.setSourceEnabled(false, id: second.id)
        content.setSourceEnabled(true, id: second.id)
        content.setSourceEnabled(false, id: second.id)
        try await qaAssertReadyAndBlocking(services, "list 2 off during launch")
        XCTAssertEqual(services.filterLists.activeSources.count, 1)
        content.setSourceEnabled(true, id: second.id)
        try await qaAssertReadyAndBlocking(services, "list 2 back on")
        XCTAssertEqual(services.filterLists.activeSources.count, 2)
    }

    func testEngineAuditAddingAndRemovingACustomListWhileThePlaceholderCompiles() async throws {
        let storageID = UUID()
        _ = try await qaPrime(storageID: storageID)
        qaRelaunch(storageID)
        fixtureServer.registerRoute("/abp/qa-custom.txt") { _ in
            .init(contentType: "text/plain; charset=utf-8", body: Data("[Adblock Plus 2.0]\n##.rp-keep\n".utf8))
        }
        let services = try services()
        let content = try XCTUnwrap(workspace.contentBlocking)
        let customURL = fixtureURL("/abp/qa-custom.txt").absoluteString
        if case .failure(let error) = content.addCustomFilterListURL(customURL) { XCTFail("custom list refused: \(error)") }
        let customReady = await waitUntil(timeout: 60) {
            services.filterLists.phase == .ready && services.filterLists.activeSources.count == 3
                && services.activeFilterPlanVersion == services.filterLists.planVersion && services.filterLists.activeLoadedSourceCount == 3
        }
        XCTAssertTrue(customReady, "the custom list is downloaded and compiled (phase \(services.filterLists.phase))")
        XCTAssertNil(services.filterListsError)
        var (tab, report) = try await rpLoad(fixtureURL("/rp/page?rp_utm=1&keep=1"), in: try browser, thirdParty: .secondary)
        XCTAssertEqual(report.page["keep"] as? String, "none", "the custom list's ##.rp-keep hides the element")
        XCTAssertEqual(report.served["script"], 0)
        content.removeCustomFilterListURL(customURL)
        try await qaAssertReadyAndBlocking(services, "custom list removed")
        (tab, report) = try await rpLoad(fixtureURL("/rp/page?rp_utm=1&keep=1"), in: try browser, tab: tab, thirdParty: .secondary)
        XCTAssertEqual(report.page["keep"] as? String, "block", "the element is back after the list is removed")
    }

    func testEngineAuditMasterSwitchOffDuringLaunchLeavesNothingAndComesBackClean() async throws {
        let storageID = UUID()
        let (cacheFile, _) = try await qaPrime(storageID: storageID)
        qaRelaunch(storageID)
        let services = try services()
        let content = try XCTUnwrap(workspace.contentBlocking)
        content.setFilterListsEnabled(false)
        try? await Task.sleep(for: .seconds(2))
        XCTAssertNil(services.filterLists.plan, "off: no plan")
        XCTAssertEqual(services.filterLists.phase, .off)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheFile.path), "off: no cache file written back after the folder was removed")
        XCTAssertEqual(services.activeFilterPlanVersion, 0, "off: no shard stays attached")
        let (tab, off) = try await rpLoad(fixtureURL("/rp/page?rp_utm=1&keep=1"), in: try browser, thirdParty: .secondary)
        XCTAssertEqual(off.page["script"] as? String, "loaded", "off: the lists' kinds load")
        XCTAssertEqual(off.page["banner"] as? String, "block")
        _ = tab
        content.setFilterListsEnabled(true)
        try await qaAssertReadyAndBlocking(services, "switched back on")
    }

    func testEngineAuditRelaunchingTwiceInARowLeavesAWorkingCache() async throws {
        let storageID = UUID()
        _ = try await qaPrime(storageID: storageID)
        qaRelaunch(storageID)
        qaRelaunch(storageID)
        qaRelaunch(storageID)
        let services = try services()
        try await qaAssertReadyAndBlocking(services, "after three quick relaunches")
        XCTAssertEqual(services.filterLists.cachedPlansInstalled, 1, "the cache survived the quick relaunches")
    }

    // MARK: First launch with no cache: the window is real, measured

    func testEngineAuditNoCacheLaunchWindowIsMeasuredNotHidden() async throws {
        let storageID = UUID()
        let text = Self.scaleList(fixture: Self.realPathList, networkLines: 60_000)
        let (cacheFile, _) = try await qaPrime(storageID: storageID, listText: text)
        try FileManager.default.removeItem(at: cacheFile)  // an upgrade from a build without the cache
        qaRelaunch(storageID, listText: text)
        let launched = Date()
        let services = try services()
        let manager = services.filterLists
        let before = rpServed(.secondary)
        let tab = try browser.openTab(url: fixtureURL("/rp/page?rp_utm=1&keep=1"))
        var activeBeforeConversion = false
        let ready = await waitUntil(timeout: 240) {
            let active = manager.plan != nil && services.activeFilterPlanVersion == manager.planVersion && services.isBlockingReady
            if active, manager.activeLoadedSourceCount == 0 { activeBeforeConversion = true }
            return active && manager.activeLoadedSourceCount > 0
        }
        let readyAfter = Date().timeIntervalSince(launched)
        XCTAssertTrue(ready)
        XCTAssertFalse(activeBeforeConversion, "without a cache nothing is active before the conversion")
        XCTAssertEqual(manager.cachedPlansInstalled, 0)
        let report = try await rpReport(tab, thirdParty: .secondary, since: before, oldToken: nil)
        print("EA-METRIC no-cache launch window (60k lines, Debug): lists active \(String(format: "%.2f", readyAfter)) s after launch (conversion \(String(format: "%.2f", manager.lastConversionSeconds)) s); tab opened at once: img \(report.page["img"] ?? "?"), script \(report.page["script"] ?? "?"), ad requests served \(report.served["script"] ?? -1)/\(report.served["img"] ?? -1)/\(report.served["frame"] ?? -1)/\(report.served["xhr"] ?? -1)")
        let (_, next) = try await rpLoad(fixtureURL("/rp/page?rp_utm=1&keep=1"), in: try browser, tab: tab, thirdParty: .secondary)
        assertRPBlocked(next, "next load after the uncached launch")
        // The cache is rewritten for the launch after this one.
        let rewritten = await waitUntil(timeout: 20) { FileManager.default.fileExists(atPath: cacheFile.path) }
        XCTAssertTrue(rewritten, "the cache is written again after the uncached conversion")
    }
}
