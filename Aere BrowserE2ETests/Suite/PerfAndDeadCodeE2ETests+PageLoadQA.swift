@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Perf round 2026-12-15, page-load path) Behaviour guards for the round's changes: a navigation that would give the
/// page the scripts it already has leaves them alone, and any change still rebuilds them; the filter lists' regex cache
/// answers exactly as a fresh compile; the Ask step still reports the page's count whenever native code reads it.
/// (Branch only: uses the round's new counters. The timings are in PerfAndDeadCodeE2ETests+PageLoad.swift.)
extension PerfAndDeadCodeE2ETests {
    private final class PageLoadProbeFeature: AerePageFeature {
        var source: String?
        func install(in controller: WKUserContentController, for tab: WebKitTab) {}
        func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] {
            source.map { [WKUserScript(source: $0, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: AerePageScript.world)] } ?? []
        }
    }

    func testPageLoadQASameScriptsAreLeftAloneAndChangesStillRebuild() async throws {
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=SameScripts"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let controller = try XCTUnwrap(tab.webView).configuration.userContentController
        let url = try XCTUnwrap(tab.webView?.url)
        services.tab(tab, willNavigateTo: url)
        // A real copy: `userScripts` hands back a live view of the controller's list (a saved one changes with it).
        let kept = controller.userScripts.map { $0 }
        XCTAssertFalse(kept.isEmpty)
        let rebuilds = services.userScriptRebuilds
        let skipped = services.unchangedUserScriptRebuilds
        services.tab(tab, willNavigateTo: url)
        services.tab(tab, willNavigateTo: url)
        XCTAssertEqual(services.userScriptRebuilds, rebuilds, "Nothing changed: nothing rebuilt")
        XCTAssertEqual(services.unchangedUserScriptRebuilds, skipped + 2)
        XCTAssertEqual(controller.userScripts.count, kept.count)
        XCTAssertTrue(zip(controller.userScripts, kept).allSatisfy { $0 === $1 }, "The very same scripts stay in place")

        // A feature's answer changes: rebuilt, with the new script; and again when it goes.
        let feature = PageLoadProbeFeature()
        AerePageFeatures.register(feature)
        defer { AerePageFeatures.unregister(feature) }
        feature.source = "window.__aerePageLoadProbe = 1;"
        services.tab(tab, willNavigateTo: url)
        XCTAssertEqual(services.userScriptRebuilds, rebuilds + 1)
        XCTAssertEqual(controller.userScripts.filter { $0.source == feature.source }.count, 1)
        XCTAssertEqual(controller.userScripts.count, kept.count + 1)
        feature.source = "window.__aerePageLoadProbe = 2;"
        services.tab(tab, willNavigateTo: url)
        XCTAssertEqual(services.userScriptRebuilds, rebuilds + 2, "Same count, different source: rebuilt")
        XCTAssertEqual(controller.userScripts.filter { $0.source == feature.source }.count, 1)
        feature.source = nil
        services.tab(tab, willNavigateTo: url)
        XCTAssertEqual(services.userScriptRebuilds, rebuilds + 3)
        XCTAssertEqual(controller.userScripts.map(\.source), kept.map(\.source))

        // A script added some other way is cleared by the next navigation, as before.
        controller.addUserScript(WKUserScript(source: "window.__aereStray = 1;", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        services.tab(tab, willNavigateTo: url)
        XCTAssertEqual(services.userScriptRebuilds, rebuilds + 4)
        XCTAssertFalse(controller.userScripts.contains { $0.source.contains("__aereStray") })

        // The comparison itself: order, injection time and frames count.
        let a = WKUserScript(source: "1", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        let b = WKUserScript(source: "2", injectionTime: .atDocumentStart, forMainFrameOnly: true)
        XCTAssertTrue(WebContentServices.sameUserScripts([a, b], [a, b]))
        XCTAssertTrue(WebContentServices.sameUserScripts([a], [WKUserScript(source: "1", injectionTime: .atDocumentStart, forMainFrameOnly: true)]))
        XCTAssertFalse(WebContentServices.sameUserScripts([a, b], [b, a]))
        XCTAssertFalse(WebContentServices.sameUserScripts([a], [WKUserScript(source: "1", injectionTime: .atDocumentEnd, forMainFrameOnly: true)]))
        XCTAssertFalse(WebContentServices.sameUserScripts([a], [WKUserScript(source: "1", injectionTime: .atDocumentStart, forMainFrameOnly: false)]))
        XCTAssertFalse(WebContentServices.sameUserScripts([a], [a, b]))
    }

    /// A script with a JSON payload must come out the same every time for the same answer: a dictionary's own order
    /// differs from one copy to the next, and any difference makes the tab's scripts be sent to the page again.
    func testPageLoadQAScriptSourcesAreTheSameEveryTimeTheyAreBuilt() throws {
        let rules = FilterListConverter.convert("site.example##.ad:has-text(Sponsored)").extendedCss
        XCTAssertFalse(rules.isEmpty)
        let scope = try XCTUnwrap(URL(string: "https://app.example/mail/"))
        let bake = NotificationBake(origin: "https://site.example", permission: .granted)
        let builders: [(String, () -> String?)] = [
            ("extension store", { ExtensionStorePageScript.script(fixtureHosts: [:], installedIDs: ["a", "b", "c"]).source }),
            ("notifications", { NotificationPageScript.source(bake: bake) }),
            ("web app scope", { WebAppCenter.scopeScript(scope: scope) }),
            ("extended CSS", { ExtendedCssEngine.userScript(for: rules)?.source }),
        ]
        for (name, build) in builders {
            // Dictionaries of the same shapes, kept alive between builds: each takes the storage the last build freed, so the
            // next build's dictionary gets other storage (its order depends on the address).
            var kept: [Any] = []
            var sources: Set<String> = []
            for index in 0..<200 {
                let text = String(index)
                kept.append(["a": text, "b": text])
                kept.append(["a": text, "b": text, "c": text])
                kept.append(["a": text, "b": text, "c": text, "d": text] as [String: Any])
                kept.append(["a": .cws, "b": .cws, "c": .amo] as [String: ExtensionStorePageScript.HostMode])
                sources.insert(try XCTUnwrap(build(), name))
            }
            XCTAssertEqual(sources.count, 1, "\(name): one source for one answer")
            XCTAssertEqual(kept.count, 800)
        }
    }

    func testPageLoadQAFilterRegexCacheAnswersLikeAFreshCompile() throws {
        FilterRegexCache.reset()
        let patterns: [(String, NSRegularExpression.Options)] = [
            ("^[htpsw]+:\\/\\/([a-z0-9-]+\\.)?example\\.com", [.caseInsensitive]), ("/ads/[0-9]+", []), ("^utm_", [.caseInsensitive]),
            ("^utm_", []), ("([unclosed", []), ("^www\\.site\\.(com|net)$", [.caseInsensitive]),
        ]
        let targets = ["https://www.Example.com/x", "/ads/123?x", "UTM_source", "utm_medium", "www.site.net", "www.site.org", ""]
        for (pattern, options) in patterns {
            let fresh = try? NSRegularExpression(pattern: pattern, options: options)
            let cached = FilterRegexCache.regex(pattern, options: options)
            XCTAssertEqual(cached == nil, fresh == nil, pattern)
            XCTAssertTrue(FilterRegexCache.regex(pattern, options: options) === cached, "Compiled once: \(pattern)")
            for target in targets {
                let range = NSRange(target.startIndex..., in: target)
                XCTAssertEqual(cached?.firstMatch(in: target, range: range) != nil, fresh?.firstMatch(in: target, range: range) != nil,
                               "\(pattern) on \(target)")
            }
        }
        XCTAssertGreaterThanOrEqual(FilterRegexCache.count, patterns.count, "Options are part of the key; refused patterns are kept too")

        // The users of the cache answer as before (FilterLists exceptions, scriptlet paths, removeparam).
        let output = FilterListConverter.convert("@@||site.example^$generichide\n||shop.example^$removeparam=utm_source")
        let exception = try XCTUnwrap(output.documentExceptions.first)
        XCTAssertTrue(exception.matches(url: try XCTUnwrap(URL(string: "https://www.site.example/a"))))
        XCTAssertFalse(exception.matches(url: try XCTUnwrap(URL(string: "https://other.example/a"))))
        XCTAssertTrue(exception.matches(url: try XCTUnwrap(URL(string: "https://www.site.example/b"))), "Again, from the cache")
        XCTAssertFalse(output.removeParamRules.isEmpty)
        let shopPage = try XCTUnwrap(URL(string: "https://shop.example/p?utm_source=a&id=1"))
        let cleaned = RemoveParamEngine.clean(url: shopPage, rules: output.removeParamRules)
        XCTAssertEqual(RemoveParamEngine.clean(url: shopPage, rules: output.removeParamRules), cleaned, "Same answer from the cache")
        XCTAssertFalse(cleaned?.absoluteString.contains("utm_source") ?? true, "utm_source removed on the rule's site")
        XCTAssertNil(RemoveParamEngine.clean(url: try XCTUnwrap(URL(string: "https://other.example/p?utm_source=a")),
                                             rules: output.removeParamRules), "Not on another site")
        XCTAssertTrue(ScriptletCatalog.pathMatches("^/ads/", in: try XCTUnwrap(URL(string: "https://a.example/ads/1"))))
        XCTAssertFalse(ScriptletCatalog.pathMatches("^/ads/", in: try XCTUnwrap(URL(string: "https://a.example/news"))))
        XCTAssertTrue(ScriptletCatalog.pathMatches("([unclosed", in: try XCTUnwrap(URL(string: "https://a.example/"))), "A refused path pattern applies everywhere, as before")
    }

    func testPageLoadQAAskStepReportsTheCountWhenNativeCodeReadsIt() async throws {
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=AskCount"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let webView = try XCTUnwrap(tab.webView)
        let question = "How tall is Mont Blanc"
        _ = try await evaluateJavaScript("""
            document.body.innerHTML = '<p>How tall is Mont Blanc</p><p>Earlier: How tall is Mont Blanc</p>';
            0
            """, in: webView)
        let host = try XCTUnwrap(webView.url?.host())
        func step(_ extra: [String: Any]) async -> [String: Any] {
            var arguments: [String: Any] = [
                "question": question, "mark": "qa:0:0", "phase": "start", "allowFill": false, "allowSend": false,
                "mayBeSent": false, "watch": false, "pressAgain": false, "useEnter": false, "dropped": false,
                "weFilled": false, "basePath": "", "openedPath": "/page-a", "baseCount": 0, "initialCount": 0,
                "hosts": [host], "composerSelectors": [String](), "sendSelectors": [String](),
            ]
            arguments.merge(extra) { $1 }
            return (await tab.evaluateInAereWorld(AskAutoSubmitter.stepScript, arguments: arguments) as? [String: Any]) ?? [:]
        }
        func count(_ result: [String: Any]) -> Int { (result["count"] as? NSNumber)?.intValue ?? -1 }

        // No box: counted on the first look (and without the new arguments, as before), not on later waits.
        let plain = await step([:])
        XCTAssertEqual(count(plain), 2, "Old callers: always counted")
        let first = await step(["countFirst": true, "countBase": true])
        XCTAssertEqual(count(first), 2, "First look")
        let later = await step(["countFirst": false, "countBase": true])
        XCTAssertEqual(count(later), 0, "No box, not the first look: not read")
        // Watch mode's address may have sent it: the count is still read for that check and finds it.
        let watched = await step(["countFirst": false, "countBase": false, "mayBeSent": true, "watch": true])
        XCTAssertEqual(watched["s"] as? String, "sent")

        // A box (empty, Aere may not fill yet): the base count is read before any send.
        _ = try await evaluateJavaScript("""
            const t = document.createElement('textarea'); t.placeholder = 'Ask anything'; t.style.width = '400px'; t.style.height = '60px';
            document.body.appendChild(t); 0
            """, in: webView)
        let withBox = await step(["countFirst": false, "countBase": true])
        XCTAssertEqual(withBox["composer"] as? Bool, true)
        XCTAssertEqual(withBox["s"] as? String, "empty")
        XCTAssertEqual(count(withBox), 2)
        let afterSend = await step(["countFirst": false, "countBase": false])
        XCTAssertEqual(count(afterSend), 0, "After a send: not read")
        // Verify phase: the count decides "sent" when the address didn't move.
        _ = try await evaluateJavaScript("document.body.insertAdjacentHTML('beforeend', '<p>How tall is Mont Blanc</p>'); 0", in: webView)
        let verify = await step(["phase": "verify", "countFirst": false, "countBase": false, "basePath": "/page-a", "baseCount": 2])
        XCTAssertEqual(verify["s"] as? String, "sent", "Shown more often than before the send")
    }
}
