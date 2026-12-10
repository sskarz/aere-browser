@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Reading round 2026-12-10) Opt-in, read-only: highlights on real pages (Wikipedia, MDN) are made over a sentence
/// that crosses a link, then found again after a reload. Two loads per site, no sign-ins, no forms, no banners
/// accepted. Prints `REAL-HIGHLIGHTS` lines (results table in docs/features/reading-2026-12-10.md).
///
///     tools/e2e.sh --slot 3 --real-sites -only-testing:"Aere BrowserE2ETests/RealHighlightsE2ETests"
///
/// Without `AERE_REAL_SITES=1` every test skips, so the default suite never touches the internet.
@MainActor
final class RealHighlightsE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        MainActor.assumeIsolated { HighlightsFeature.install() }
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real-site QA is opt-in: set TEST_RUNNER_AERE_REAL_SITES=1 (loads public websites)")
        MainActor.assumeIsolated { HighlightsController.shared.resetForTests() }
    }

    override func tearDownWithError() throws {
        MainActor.assumeIsolated { HighlightsController.shared.resetForTests() }
        try super.tearDownWithError()
    }

    private struct Site {
        let slug: String
        let address: String
        /// Where the article text is.
        let container: String
    }

    func testWikipedia() async throws {
        try await run(Site(slug: "wikipedia", address: "https://en.wikipedia.org/wiki/Lighthouse", container: "#mw-content-text"))
    }

    func testMDN() async throws {
        try await run(Site(slug: "mdn", address: "https://developer.mozilla.org/en-US/docs/Web/API/CSS_Custom_Highlight_API",
                           container: "main"))
    }

    // MARK: The run

    private func run(_ site: Site) async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let url = try XCTUnwrap(URL(string: site.address))
        let tab = try XCTUnwrap(try browser.openTab(url: url) as? WebKitTab)
        try await waitForRealLoad(of: tab, host: url.host() ?? site.slug)
        let controller = HighlightsController.shared
        let ready = await waitUntilAsync(timeout: 15) { await self.status(tab)["key"] is String }
        XCTAssertTrue(ready, "\(site.slug): the page script answered its handshake")
        let web = try XCTUnwrap(tab.webView)

        // A visible sentence that crosses a link: from 24 characters before the paragraph's first link to 24 after it.
        let chosen = try await evaluateJavaScript("""
            (() => { const root = document.querySelector(\(json(site.container))); if (!root) { return null; }
              for (const p of root.querySelectorAll('p')) {
                if (!p.checkVisibility() || p.textContent.trim().length < 160) { continue; }
                const a = p.querySelector('a'); if (!a || !a.textContent.trim()) { continue; }
                const before = a.previousSibling, after = a.nextSibling;
                if (!before || before.nodeType !== 3 || before.data.length < 30) { continue; }
                if (!after || after.nodeType !== 3 || after.data.length < 30) { continue; }
                p.scrollIntoView({block: 'center'});
                const r = document.createRange(); r.setStart(before, before.data.length - 24); r.setEnd(after, 24);
                getSelection().removeAllRanges(); getSelection().addRange(r);
                return getSelection().toString(); }
              return null; })()
            """, in: web) as? String
        let phrase = try XCTUnwrap(chosen, "\(site.slug): no paragraph with a link in \(site.container) (layout changed?)")
        let selected = await waitUntil(timeout: 3) { controller.state(of: tab.id)?.hasSelection == true }
        XCTAssertTrue(selected, "\(site.slug): the page reported its selection")
        let before = controller.lastCreated
        try choosePageMenuItem("aere.menu.highlight.yellow", for: tab, in: browser)
        let made = await waitUntil(timeout: 5) { controller.lastCreated != before }
        if !made {
            let again = await tab.evaluateInAereWorld("return await window.__aereHL.create('yellow');") as? String
            let sel = try await evaluateJavaScript("getSelection().toString()", in: web) as? String
            let chain = await tab.evaluateInAereWorld("""
                const s = getSelection(); if (!s.rangeCount) { return 'none'; }
                const out = []; let n = s.getRangeAt(0).startContainer;
                out.push('start=' + n.nodeName + ' end=' + s.getRangeAt(0).endContainer.nodeName);
                n = n.parentElement;
                while (n) { out.push(n.tagName + (n.id ? '#' + n.id : '') + ' vis=' + n.checkVisibility({opacityProperty: true}) + ' vv=' + n.checkVisibility({visibilityProperty: true}) + ' ah=' + n.getAttribute('aria-hidden') + ' ce=' + n.isContentEditable + ' root=' + (n.getRootNode() === document)); n = n.parentElement; }
                return out.join(' | ');
                """) as? String
            print("REAL-HIGHLIGHTS-CHAIN \(chain ?? "nil")")
            print("REAL-HIGHLIGHTS-DEBUG site=\(site.slug) notice=\(controller.lastNotice ?? "nil") rejected=\(controller.rejectedMessages) "
                  + "retry=\(again ?? "nil") selection=\(sel ?? "nil") status=\(await status(tab)) url=\(web.url?.absoluteString ?? "")")
        }
        XCTAssertTrue(made, "\(site.slug): Highlight ▸ Yellow made a highlight")
        let id = try XCTUnwrap(controller.lastCreated)
        let drawnNow = await waitUntilAsync(timeout: 3) { (await self.status(tab))["found"] as? [String] == [id.uuidString] }
        XCTAssertTrue(drawnNow)

        // The second (and last) load of the site.
        let started = Date()
        web.reload()
        try await waitForRealLoad(of: tab, host: url.host() ?? site.slug)
        let refound = await waitUntilAsync(timeout: 20) { (await self.status(tab))["found"] as? [String] == [id.uuidString] }
        let seconds = Date().timeIntervalSince(started)
        let status = await status(tab)
        let anchorMs = status["anchorMs"] as? Double ?? -1
        let text = await tab.evaluateInAereWorld("return window.__aereHL.text(id);", arguments: ["id": id.uuidString]) as? String
        let bytes = try await evaluateJavaScript("document.body.innerText.length", in: web) as? Int ?? 0
        print("REAL-HIGHLIGHTS site=\(site.slug) chars=\(bytes) phrase_chars=\(phrase.count) refound=\(refound) "
              + "reload_to_found_s=\(String(format: "%.2f", seconds)) last_anchor_ms=\(String(format: "%.1f", anchorMs)) "
              + "missing=\((status["missing"] as? [String])?.count ?? -1)")
        XCTAssertTrue(refound, "\(site.slug): found again after a reload (\(status))")
        XCTAssertEqual(HighlightPageKey.folded(text ?? ""), HighlightPageKey.folded(phrase), "\(site.slug): the same words")
        saveSnapshot(window: try XCTUnwrap(try browser.window), "real-highlights-\(site.slug)")
    }

    // MARK: Helpers

    private func status(_ tab: WebKitTab) async -> [String: Any] {
        (await tab.evaluateInAereWorld("return window.__aereHL ? window.__aereHL.status() : null;") as? [String: Any]) ?? [:]
    }

    private func json(_ text: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [text])
        return String(String(data: data, encoding: .utf8)!.dropFirst().dropLast())
    }

    /// Loaded, failed or crashed; network trouble and bot checks skip (as `RealSitesE2ETests`).
    private func waitForRealLoad(of tab: BrowserTabHandle, host: String, timeout: TimeInterval = 45) async throws {
        var sawLoading = false
        let deadline = Date().addingTimeInterval(timeout)
        var settled = false
        while Date() < deadline {
            if tab.state.isLoading { sawLoading = true }
            if tab.state.isCrashed || tab.state.navigationFailure != nil
                || (!tab.state.isLoading && tab.state.url != nil && (sawLoading || !tab.state.title.isEmpty)) {
                settled = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let failure = tab.state.navigationFailure, failure.domain == NSURLErrorDomain {
            throw XCTSkip("\(host) is unreachable from this Mac: \(failure.title)")
        }
        let title = tab.state.title.lowercased()
        if ["just a moment", "attention required", "access denied", "are you a robot", "too many requests"].contains(where: title.contains) {
            throw XCTSkip("\(host) answered with a bot check (\"\(tab.state.title)\")")
        }
        guard settled else { throw XCTSkip("\(host) didn't finish loading within \(Int(timeout)) s") }
        XCTAssertFalse(tab.state.isCrashed, "\(host): the web content process crashed")
    }
}
