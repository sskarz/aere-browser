@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Fix round 2026-12-08, stream engine-audit) What the owner's real lists look like to the pipeline: real-syntax
/// buckets (which line lands where, which scriptlets are dropped) and real-size lists (shards, per-navigation
/// attach cost, the launch window before the lists are active). Generated text only, never a downloaded list.
extension ContentBlockingE2ETests {
    // MARK: Buckets

    /// Lines in the style of uBlock filters / EasyList / AdGuard, grouped by what the owner's lists contain.
    static let realSyntaxSample: [(group: String, lines: [String])] = [
        ("network", [
            "||ads.example.com^", "||doubleclick.net^$third-party", "/banner/ads/*$image", "||cdn.example^$script,domain=a.com|b.com",
            "||tracker.example^$important", "||pixel.example^$ping", "||popads.example^$popup", "|https://ads.example/*$xmlhttprequest",
            "||x.example^$xhr,3p", "||y.example^$frame,1p", "||z.example^$all", "||ad.example^$denyallow=cdn.example", "@@||good.example^$script",
        ]),
        ("network-unsupported-by-webkit", [
            "||a.example^$csp=script-src 'none'", "||b.example^$redirect=noopjs", "||c.example^$redirect-rule=noop.js",
            "||d.example^$replace=/x/y/", "||e.example^$header=via:1.1 google", "||f.example^$to=g.example",
        ]),
        ("cosmetic-css", [
            "##.ad-banner", "##div[id^=\"ad-slot-\"]", "example.com##.sponsored", "example.com,example.org###top-ad", "##a[href*=\"/sponsored/\"]",
            "~example.com##.promo", "###ad", "##.ad:not(.keep)", "##div > .ad", "example.com#@#.ad-banner",
        ]),
        ("extended-css", [
            "example.com#?#div:has-text(Sponsored)", "example.com##div:has-text(/Ad(vertisement)?/)", "##.card:has(> .ad-label)",
            "example.com##div:matches-css(display: block):has(.x)", "example.com#?#div:upward(2)", "example.com#?#.x:xpath(//div)",
            "example.com#$#.ad { display: none !important }", "example.com#$?#.ad:has(.x) { display: none !important }",
            "example.com##.a:style(opacity: 0 !important)", "example.com##:is(.a,.b):has-text(Ad)",
        ]),
        ("scriptlet-supported", [
            "example.com##+js(set-constant, adblock, false)", "example.com##+js(set, ads.enabled, false)",
            "example.com##+js(json-prune, adPlacements playerAds)", "example.com##+js(aopr, ads)", "example.com##+js(acis, document.write, adblock)",
            "example.com##+js(nostif, ad, 3000)", "example.com##+js(ra, data-ad, .x)", "example.com##+js(rc, ad-blur, .x)",
            "example.com##+js(trusted-replace-fetch-response, /adPlacements/, /x/, /api/)",
            "example.com#%#//scriptlet('abort-on-property-read', 'ads')",
        ]),
        ("scriptlet-dropped", [
            "youtube.com##+js(json-prune-fetch-response, playerResponse.adPlacements, , propsToMatch, url:/youtubei/v1/player)",
            "youtube.com##+js(json-prune-xhr-response, adPlacements, , propsToMatch, /youtubei/)",
            "youtube.com##+js(set-constant, ytInitialPlayerResponse.adPlacements, undefined)",
            "youtube.com##+js(trusted-replace-xhr-response, /\"adPlacements\".*?\\]\\,/, , /youtubei/)",
            "example.com##+js(abort-on-property-write, ads)", "example.com##+js(aopw, ads)", "example.com##+js(abort-current-script, Math.random, ads)",
            "example.com##+js(acs, eval, adb)", "example.com##+js(no-setInterval-if, ad, 1000)", "example.com##+js(nosiif, ad)",
            "example.com##+js(no-fetch-if, /ads/)", "example.com##+js(no-xhr-if, /ads/)", "example.com##+js(prevent-addEventListener, click, ad)",
            "example.com##+js(aeld, click, ad)", "example.com##+js(window.open-defuser)", "example.com##+js(nowoif)", "example.com##+js(nowebrtc)",
            "example.com##+js(noeval)", "example.com##+js(set-cookie, a, b)", "example.com##+js(trusted-set-cookie, a, b)",
            "example.com##+js(replace-node-text, script, /ads/, x)", "example.com##+js(rmnt, script, ads)", "example.com##+js(href-sanitizer, a)",
            "example.com##+js(set-local-storage-item, a, b)", "example.com##+js(adjust-setTimeout, ad, 2000)", "example.com##+js(prevent-fetch, /ads/)",
            "example.com##+js(prevent-xhr, /ads/)", "example.com##+js(remove-node-text, script, ads)", "example.com##+js(json-prune-fetch-response, ads)",
            "example.com##+js(abort-on-stack-trace, ads, x)", "example.com##+js(overlay-buster)", "example.com##+js(spoof-css, .x, display, block)",
        ]),
        ("raw-js", [
            "example.com#%#window.x = 1;", "example.com#%#(function(){ })();",
        ]),
        ("removeparam", [
            "$removeparam=utm_source", "||example.com^$removeparam=fbclid", "*$removeparam=/^utm_/", "||site.example^$removeparam,domain=a.com",
            "@@||example.com^$removeparam=utm_source",
        ]),
        ("html-filtering-and-other", [
            "example.com##^script:has-text(ads)", "example.com$$script[tag-content=\"ads\"]", "example.com#@#+js()", "example.com##+js()",
        ]),
    ]

    func testRealSyntaxBucketsAreMeasuredAndTheDroppedScriptletsAreNamed() async throws {
        _ = launch()
        var table: [String] = []
        var totals = FilterListConverter.Output()
        for (group, lines) in Self.realSyntaxSample {
            var network = 0, cosmetic = 0, exceptions = 0, scriptlets = 0, extended = 0, docExc = 0, removeparam = 0, skipped = 0
            var unsupported: [String] = []
            for line in lines {
                let out = FilterListConverter.convert(line)
                network += out.blocking.count
                cosmetic += out.cosmetic.count
                exceptions += out.exceptions.count
                scriptlets += out.scriptlets.count
                extended += out.extendedCss.count
                docExc += out.documentExceptions.count
                removeparam += out.removeParamRules.count
                skipped += out.skippedTotal
                if out.skippedTotal > 0 || out.converted == 0 { unsupported.append(line) }
                totals = FilterListConverter.merge([totals, out])
            }
            table.append("RP-BUCKET \(group): lines \(lines.count) → network \(network), css-display-none \(cosmetic), exceptions \(exceptions), scriptlets \(scriptlets), extendedCss \(extended), docExceptions \(docExc), removeparam \(removeparam), skipped/unconverted \(unsupported.count)")
            if group == "scriptlet-dropped" || group == "network-unsupported-by-webkit" || group == "html-filtering-and-other" {
                for line in unsupported { table.append("RP-DROPPED \(group): \(line)") }
            }
        }
        print(table.joined(separator: "\n"))
        print("RP-BUCKET skipped reasons: \(totals.skipped)")

        func result(_ group: String) -> (lines: Int, kept: Int) {
            let lines = Self.realSyntaxSample.first { $0.group == group }!.lines
            var kept = 0
            for line in lines {
                let out = FilterListConverter.convert(line)
                if out.scriptlets.count + out.extendedCss.count + out.blocking.count + out.cosmetic.count + out.removeParamRules.count + out.exceptions.count + out.documentExceptions.count > 0 { kept += 1 }
            }
            return (lines.count, kept)
        }
        let supported = result("scriptlet-supported")
        XCTAssertEqual(supported.kept, supported.lines, "Every supported scriptlet line (names and uBO aliases) is accepted")
        let dropped = result("scriptlet-dropped")
        print("RP-BUCKET scriptlet-dropped kept \(dropped.kept) of \(dropped.lines)")
        let rp = result("removeparam")
        XCTAssertEqual(rp.kept, rp.lines, "removeparam lines are all parsed")
        let css = result("cosmetic-css")
        XCTAssertEqual(css.kept, css.lines - 1, "Plain cosmetic lines convert (the #@# exception line emits no rule of its own)")
        XCTAssertEqual(totals.skipped["raw-js"], 2, "Raw JS is refused")
    }

    // MARK: Scale

    /// A list the size of the owner's (EasyList-like), with the fixture's kinds at both ends and in the middle.
    static func scaleList(fixture: String, networkLines: Int) -> String {
        var lines: [String] = ["[Adblock Plus 2.0]", fixture]
        lines.reserveCapacity(networkLines + 100)
        for i in 0..<networkLines {
            switch i % 6 {
            case 0: lines.append("||ad\(i).tracker\(i % 997).example^$third-party")
            case 1: lines.append("/banner-ads-\(i)/*$image")
            case 2: lines.append("||cdn\(i).adhost.example^$script,domain=site\(i).example|other\(i).example")
            case 3: lines.append("site\(i).example##.ad-\(i)")
            case 4: lines.append("##div[class*=\"sponsor-\(i)\"]")
            default: lines.append("||x\(i).example^$xhr,3p")
            }
            if i == networkLines / 2 { lines.append(fixture) }
        }
        lines.append(fixture)
        return lines.joined(separator: "\n")
    }

    func testRealScaleListBlocksAfterShardingAndNavigationAttachStaysCheap() async throws {
        _ = launch()
        registerLists()
        registerRealPathFixture()
        let text = Self.scaleList(fixture: Self.realPathList, networkLines: 130_000)
        serve(list1, text, etag: "\"scale1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p1\"", lastModified: nil)
        let services = try services()
        let browser = try browser
        let start = Date()
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let active = await waitForActiveLists(services, timeout: 240)
        XCTAssertTrue(active, "Scale lists convert and compile (phase \(services.filterLists.phase))")
        let ready = Date().timeIntervalSince(start)
        let plan = try XCTUnwrap(services.filterLists.plan)
        print("RP-METRIC scale: \(text.utf8.count / 1024) KB text, conversion \(String(format: "%.2f", services.filterLists.lastConversionSeconds)) s, compile \(String(format: "%.2f", services.lastFilterCompileSeconds)) s, ready after \(String(format: "%.2f", ready)) s, shards \(plan.shards.count), rules \(plan.ruleCount), skipped \(plan.skipped), scriptlets \(plan.scriptlets.count), extendedCss \(plan.extendedCss.count)")

        // What every main-frame navigation does (WebContentServices.tab(_:willNavigateTo:)): drop and re-add the base
        // list and every shard, rebuild the user scripts. Measured on a real open tab.
        let probe = try XCTUnwrap(browser.openTab(url: fixtureURL("/rp/page")) as? WebKitTab)
        _ = await waitForLoad(of: probe)
        var best = Double.infinity, worst = 0.0
        for _ in 0..<5 {
            let t = Date()
            services.tab(probe, willNavigateTo: fixtureURL("/rp/page"))
            let ms = Date().timeIntervalSince(t) * 1000
            best = min(best, ms); worst = max(worst, ms)
        }
        print("RP-METRIC per-navigation attach (willNavigateTo): best \(String(format: "%.2f", best)) ms, worst \(String(format: "%.2f", worst)) ms, shards \(services.activeFilterShardCount)")

        let primaryPage = fixtureURL("/rp/page?rp_utm=1&keep=1")
        let secondaryPage = fixtureURL("/rp/page?rp_utm=1&keep=1", secondary: true)
        var (tab, report) = try await rpLoad(primaryPage, in: browser, thirdParty: .secondary)
        assertRPBlocked(report, "scale: new tab")
        (_, report) = try await rpLoad(secondaryPage, in: browser, tab: tab, thirdParty: .primary)
        assertRPBlocked(report, "scale: cross-site")
        (tab, report) = try await rpLoad(primaryPage, in: browser, tab: tab, thirdParty: .secondary)
        assertRPBlocked(report, "scale: back across sites")
    }

    /// The launch window: with the lists already on disk, how long until the plan is active, and what a tab opened
    /// at once gets in that window. (Same storage across the relaunch, like the real app.)
    func testRealScaleLaunchWindowWithListsAlreadyOnDisk() async throws {
        let storageID = UUID()
        let urls = [fixtureURL("/abp/easylist.txt"), fixtureURL("/abp/easyprivacy.txt")].map(\.absoluteString)
        let args = ["-AppleInterfaceStyle", "Light", "--blocklist-urls=" + urls.joined(separator: ",")]
        _ = relaunchSession(storageID: storageID, arguments: args)
        registerLists()
        registerRealPathFixture()
        let text = Self.scaleList(fixture: Self.realPathList, networkLines: 60_000)
        serve(list1, text, etag: "\"scale2\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p2\"", lastModified: nil)
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let firstActive = await waitForActiveLists(try services(), timeout: 240)
        XCTAssertTrue(firstActive)

        // The plan cache is written off the main actor right after the plan is built.
        let cacheFile = try services().filterLists.directory.appendingPathComponent("plan-cache.json")
        _ = await waitUntil(timeout: 8) { FileManager.default.fileExists(atPath: cacheFile.path) }

        // Quit and relaunch: the files stay, nothing is downloaded again before the check.
        _ = relaunchSession(storageID: storageID, arguments: args)
        registerLists()
        registerRealPathFixture()
        serve(list1, text, etag: "\"scale2\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p2\"", lastModified: nil)
        let launched = Date()
        let services = try services()
        let browser = try browser
        let manager = services.filterLists
        let persisted = try workspace.contentBlocking.filterListsEnabled
        XCTAssertTrue(persisted, "The choice persists")
        // A tab opened the moment the app is up (a restored tab does the same).
        let page = fixtureURL("/rp/page?rp_utm=1&keep=1")
        let before = rpServed(.secondary)
        let tab = browser.openTab(url: page)
        var activeBeforeConversion = false
        let ready = await waitUntil(timeout: 240) {
            let active = manager.plan != nil && services.activeFilterPlanVersion == manager.planVersion && services.isBlockingReady
            if active, manager.activeLoadedSourceCount == 0 { activeBeforeConversion = true }
            return active && manager.activeLoadedSourceCount > 0
        }
        let readyAfter = Date().timeIntervalSince(launched)
        XCTAssertTrue(ready)
        XCTAssertTrue(activeBeforeConversion, "The compiled lists are active before the lists are converted again (plan cache)")
        XCTAssertEqual(services.blocker.filterShardCompileCount, 0,
                       "Nothing is compiled again at launch (compiled \(services.blocker.compiledFilterShardHashes), "
                       + "plan \(manager.plan?.hashes ?? []), version \(manager.planVersion), cached installed "
                       + "\(manager.cachedPlansInstalled) rejected \(manager.cachedPlansRejected), conversions "
                       + "\(manager.conversionCount), checks \(manager.checkCount))")
        let report = try await rpReport(tab, thirdParty: .secondary, since: before, oldToken: nil)
        print("RP-METRIC launch window: conversion finished \(String(format: "%.2f", readyAfter)) s after launch (\(String(format: "%.2f", manager.lastConversionSeconds)) s of it conversion); active before conversion \(activeBeforeConversion); the tab opened first: img \(report.page["img"] ?? "?"), script \(report.page["script"] ?? "?"), ad requests served \(report.served["script"] ?? -1)/\(report.served["img"] ?? -1)/\(report.served["frame"] ?? -1)/\(report.served["xhr"] ?? -1)")

        // Whatever the first load got, the next load must be fully blocked.
        let (_, next) = try await rpLoad(page, in: browser, tab: tab, thirdParty: .secondary)
        assertRPBlocked(next, "scale: next load after launch")
    }
}
