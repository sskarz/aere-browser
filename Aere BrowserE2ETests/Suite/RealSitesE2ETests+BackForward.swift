//
//  RealSitesE2ETests+BackForward.swift
//  Aere BrowserE2ETests
//
//  (2026-12-11, owner: "going back re-renders the page") Opt-in, read-only: on real sites, follow one ordinary link in
//  the same tab and go back. Reports whether the page came back from WebKit's back-forward cache (same live document,
//  `pageshow.persisted`) or was loaded again. Prints `BFCACHE-REAL` lines; never asserts what a site's own headers
//  decide, only that Aere itself doesn't keep a cacheable page out.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension RealSitesE2ETests {
    func testBackForwardCacheOnRealSites() async throws {
        let sites: [(name: String, address: String, link: String)] = [
            ("wikipedia", "https://en.wikipedia.org/wiki/WebKit", "#bodyContent p a[href*='/wiki/']"),
            ("google-search", "https://www.google.com/search?q=WebKit", "#search a:has(h3)"),
            ("mdn", "https://developer.mozilla.org/en-US/docs/Web/HTML", "main a[href^='/en-US/docs/Web/HTML/']"),
            ("apple", "https://www.apple.com/macos/", "main a[href^='/']"),
        ]
        var restored = 0, measured = 0
        for site in sites {
            let tab = try browser.openTab(url: try XCTUnwrap(URL(string: site.address)))
            guard await settle(tab), let webView = (tab as? WebKitTab)?.webView else {
                print("BFCACHE-REAL \(site.name) skipped: didn't load (\(tab.state.title))"); continue
            }
            _ = try? await evaluateJavaScript("""
                window.__bfMark = Math.random(); window.__bfShows = [];
                addEventListener('pageshow', e => window.__bfShows.push(e.persisted)); 0
                """, in: webView)
            let mark = try? await evaluateJavaScript("window.__bfMark", in: webView) as? Double
            let firstTitle = tab.state.title
            let href = try? await evaluateJavaScript("(document.querySelector(\"\(site.link)\") || {}).href || ''", in: webView) as? String
            guard let href, !href.isEmpty else {
                let count = (try? await evaluateJavaScript("document.links.length", in: webView)) as? Int
                print("BFCACHE-REAL \(site.name) skipped: no link found (title \(tab.state.title), \(count ?? -1) links)"); continue
            }
            _ = try? await evaluateJavaScript("location.href = \(String(reflecting: href)); 0", in: webView)
            let left = await waitUntil(timeout: 20) { tab.state.url?.absoluteString != site.address && !tab.state.isLoading }
            guard left, await settle(tab) else { print("BFCACHE-REAL \(site.name) skipped: the link didn't load"); continue }
            let started = ProcessInfo.processInfo.systemUptime
            tab.goBack()
            let back = await waitUntil(timeout: 20) { tab.state.title == firstTitle && !tab.state.isLoading }
            let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            let markAfter = try? await evaluateJavaScript("window.__bfMark", in: webView) as? Double
            let shows = (try? await evaluateJavaScript("JSON.stringify(window.__bfShows || null)", in: webView)) as? String
            let fromCache = back && mark != nil && mark == markAfter
            measured += 1
            if fromCache { restored += 1 }
            print("BFCACHE-REAL \(site.name) back \(ms) ms from-cache \(fromCache) pageshow \(shows ?? "nil") link \(href.prefix(80))")
            try browser.closeTab(id: tab.id)
        }
        print("BFCACHE-REAL summary \(restored) of \(measured) pages came back from the cache")
        if measured == 0 { throw XCTSkip("No real site could be measured (network or bot checks)") }
    }

    private func settle(_ tab: BrowserTabHandle) async -> Bool {
        let loaded = await waitUntil(timeout: 30, pollIntervalMilliseconds: 150) {
            !tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty
        }
        try? await Task.sleep(for: .milliseconds(800))
        return loaded && tab.state.navigationFailure == nil && !tab.state.isCrashed
    }
}
