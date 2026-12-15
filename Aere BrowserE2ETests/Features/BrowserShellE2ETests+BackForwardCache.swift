//
//  BrowserShellE2ETests+BackForwardCache.swift
//  Aere BrowserE2ETests
//
//  (2026-12-11, owner: "going back looks like it re-renders the page") Back and forward in one tab must come from
//  WebKit's back-forward cache: the same live document (its script state kept, `pageshow.persisted`), no new request.
//  Prints `BFCACHE-METRIC` lines.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension BrowserShellE2ETests {
    func testBackAndForwardRestoreTheLivePageFromTheBackForwardCache() async throws {
        for name in ["a", "b", "c"] {
            fixtureServer.registerRoute("/bf/\(name)") { _ in
                .html("""
                <!doctype html><html><head><title>BF \(name.uppercased())</title></head><body>
                <h1>Page \(name)</h1><p>\(String(repeating: "Some text. ", count: 200))</p>
                <script>
                window.__bfLoadedAt = Math.random();
                window.__bfShows = [];
                addEventListener('pageshow', e => window.__bfShows.push(e.persisted));
                </script></body></html>
                """)
            }
        }
        let tab = try await openTabAndWait(fixtureURL("/bf/a"))
        var webView: WKWebView { get throws { try self.webView(of: tab) } }  // never held: see assertClosedTabsAreFreed
        let markA = try await evaluateJavaScript("window.__bfLoadedAt", in: webView) as? Double

        // Two link-like navigations in the same tab (page script, as a click would).
        for (next, title) in [("/bf/b", "BF B"), ("/bf/c", "BF C")] {
            _ = try await evaluateJavaScript("location.href = '\(next)'; 0", in: webView)
            let loaded = await waitForLoad(of: tab, title: title)
            XCTAssertTrue(loaded, "\(next) loaded")
        }
        let markB = try await evaluateJavaScript("window.__bfLoadedAt", in: webView) as? Double
        _ = markB

        let requestsBefore = fixtureServer.requestCount(matchingPath: "/bf/b") + fixtureServer.requestCount(matchingPath: "/bf/a")
        var started = ProcessInfo.processInfo.systemUptime
        tab.goBack()
        var back = await waitForLoad(of: tab, title: "BF B")
        let backMs = (ProcessInfo.processInfo.systemUptime - started) * 1000
        XCTAssertTrue(back)
        started = ProcessInfo.processInfo.systemUptime
        tab.goBack()
        back = await waitForLoad(of: tab, title: "BF A")
        let back2Ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
        XCTAssertTrue(back)
        let markAAfter = try await evaluateJavaScript("window.__bfLoadedAt", in: webView) as? Double
        let shows = try await evaluateJavaScript("JSON.stringify(window.__bfShows)", in: webView) as? String
        let requestsAfter = fixtureServer.requestCount(matchingPath: "/bf/b") + fixtureServer.requestCount(matchingPath: "/bf/a")

        // What the shell shows while a cached page comes back: every change of loading / progress / title.
        var trace: [String] = []
        var last = ""
        let sampler = Task { @MainActor in
            let t0 = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let now = "loading=\(tab.state.isLoading) progress=\(String(format: "%.2f", tab.state.estimatedProgress)) title=\(tab.state.title)"
                if now != last { trace.append(String(format: "%.0fms ", (ProcessInfo.processInfo.systemUptime - t0) * 1000) + now); last = now }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        started = ProcessInfo.processInfo.systemUptime
        tab.goForward()
        let forward = await waitForLoad(of: tab, title: "BF B")
        let forwardMs = (ProcessInfo.processInfo.systemUptime - started) * 1000
        try await Task.sleep(for: .milliseconds(300))
        sampler.cancel()
        print("BFCACHE-SHELL forward trace: " + trace.joined(separator: " | "))
        XCTAssertTrue(forward)
        let showsB = try await evaluateJavaScript("JSON.stringify(window.__bfShows)", in: webView) as? String

        print("BFCACHE-METRIC same document after back: \(markA == markAAfter) shows A \(shows ?? "nil") shows B \(showsB ?? "nil") new requests \(requestsAfter - requestsBefore) back \(Int(backMs)) / \(Int(back2Ms)) ms forward \(Int(forwardMs)) ms")
        XCTAssertEqual(markA, markAAfter, "Back restores page A's live document (its script state), not a reload")
        XCTAssertEqual(shows, "[false,true]", "Page A's pageshow says it came from the back-forward cache")
        XCTAssertEqual(showsB, "[false,true,true]", "Page B came back from the cache twice (back from C, forward from A)")
        XCTAssertEqual(requestsAfter, requestsBefore, "Back and forward made no new request")
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }
}
