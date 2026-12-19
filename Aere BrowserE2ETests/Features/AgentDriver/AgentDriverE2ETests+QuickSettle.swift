@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-18, quick settle) A single action whose effect is immediate answers after 24 ms instead of waiting out the
/// 80 ms quiet window; a page that keeps changing, or that is leaving, still gets the full rule.
extension AgentDriverE2ETests {
    private static let quickPath = "/agent/quick-settle"

    private func openQuickSettlePage() async throws -> WebKitTab {
        fixtureServer.registerRoute(Self.quickPath) { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Quick Settle</title></head><body>
            <h1>Quick settle</h1>
            <label><input type="checkbox" id="box" aria-label="Remember me"> Remember me</label>
            <h2 id="steps">Step 0</h2>
            <button id="chain" onclick="
              var n = 1; document.getElementById('steps').textContent = 'Step 1';
              var next = function () { n++; document.getElementById('steps').textContent = 'Step ' + n; if (n < 6) setTimeout(next, 10); };
              setTimeout(next, 10);">Keep changing</button>
            <p id="a">A waiting</p><p id="b">B waiting</p>
            <button id="later" onclick="
              Promise.resolve().then(function () { document.getElementById('a').textContent = 'A done'; });
              setTimeout(function () { document.getElementById('b').textContent = 'B done'; }, 0);">Update soon</button>
            </body></html>
            """)
        }
        return try await openAgentTab(path: Self.quickPath, title: "Quick Settle")
    }

    /// A checkbox changes no DOM: the reply comes back well under the old 80 ms quiet window, with the box ticked.
    func testQuickSettleAnswersAnImmediateChangeQuickly() async throws {
        let tab = try await openQuickSettlePage()
        let text = try await overview(tab)
        let box = try actRef("checkbox \"Remember me\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: box)  // warm up
        var elapsed: [Int] = []
        for _ in 0..<6 {
            let reply = try await agentDriver.click(id(tab), ref: box)
            XCTAssertTrue(reply.effect.hasPrefix("ok click \(box)"), reply.effect)
            XCTAssertFalse(reply.navigated)
            elapsed.append(reply.elapsedMilliseconds)
        }
        let checked = try await pageString("String(document.getElementById('box').checked)", in: tab)
        XCTAssertEqual(checked, "true", "seven clicks leave it ticked")
        let median = elapsed.sorted()[elapsed.count / 2]
        print("AGENT-METRIC quick-settle checkbox click median=\(median) ms all=\(elapsed)")
        XCTAssertLessThan(median, 75, "the quick exit, not the 80 ms quiet window: \(elapsed)")
    }

    /// A page that changes during the first milliseconds (every 10 ms, five times) gets the full rule: the reply comes
    /// back only after the last change.
    func testQuickSettleStillWaitsForAPageThatKeepsChanging() async throws {
        let tab = try await openQuickSettlePage()
        let text = try await overview(tab)
        let chain = try actRef("button \"Keep changing\"", in: text)
        let reply = try await agentDriver.click(id(tab), ref: chain)
        let shown = try await pageString("document.getElementById('steps').textContent", in: tab)
        XCTAssertEqual(shown, "Step 6", "the reply waited for the last change (\(reply.effect))")
        XCTAssertTrue(reply.diff?.contains("Step 6") ?? true, reply.diff ?? "")
    }

    /// Changes a microtask or a zero-delay timer after the click are in the page before the reply.
    func testQuickSettleWaitsForMicrotaskAndTimerUpdates() async throws {
        let tab = try await openQuickSettlePage()
        let text = try await overview(tab)
        let later = try actRef("button \"Update soon\"", in: text)
        let reply = try await agentDriver.click(id(tab), ref: later)
        let a = try await pageString("document.getElementById('a').textContent", in: tab)
        let b = try await pageString("document.getElementById('b').textContent", in: tab)
        XCTAssertEqual(a, "A done", reply.effect)
        XCTAssertEqual(b, "B done", reply.effect)
        if let diff = reply.diff {
            XCTAssertTrue(diff.contains("A done") && diff.contains("B done"), "the reply's diff carries both: \(diff)")
        }
    }
}
