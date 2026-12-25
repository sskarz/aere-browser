@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-18, quick settle) A single action whose effect is immediate answers after 24 ms instead of waiting out the
/// 80 ms quiet window; a page that keeps changing, or that is leaving, still gets the full rule.
extension AgentDriverE2ETests {
    private static let quickPath = "/agent/quick-settle"
    private static let quickNext = "/agent/quick-settle-next"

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
            <form id="f" action="/agent/quick-settle-next" method="get"><input name="q" value="x" aria-label="Query"></form>
            <button onclick="document.getElementById('f').submit()">Submit by script</button>
            <button onclick="location.assign('/agent/quick-settle-next?via=assign')">Go by script</button>
            <select aria-label="Jump to" onchange="location.href = this.value">
              <option value="">Pick a page</option><option value="/agent/quick-settle-next?via=jump">Next page</option>
            </select>
            <p id="far">Far section</p>
            <a href="#far">Jump to far section</a>
            </body></html>
            """)
        }
        fixtureServer.registerRoute(Self.quickNext) { _ in
            .html("<!doctype html><html><head><title>Quick Next</title></head><body><h1>Next page</h1></body></html>")
        }
        return try await openAgentTab(path: Self.quickPath, title: "Quick Settle")
    }

    /// A checkbox changes no DOM: the reply comes back well under the old 80 ms quiet window, with the box ticked.
    func testQuickSettleAnswersAnImmediateChangeQuickly() async throws {
        let tab = try await openQuickSettlePage()
        let text = try await overview(tab)
        let box = try actRef("checkbox \"Remember me\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: box)  // warm up
        var elapsed: [Int] = [], quick: [Bool] = []
        for _ in 0..<6 {
            AgentWaitProbe.lastSettleWasQuick = false
            let reply = try await agentDriver.click(id(tab), ref: box)
            XCTAssertTrue(reply.effect.hasPrefix("ok click \(box)"), reply.effect)
            XCTAssertFalse(reply.navigated)
            quick.append(AgentWaitProbe.lastSettleWasQuick)
            elapsed.append(reply.elapsedMilliseconds)
        }
        let checked = try await pageString("String(document.getElementById('box').checked)", in: tab)
        XCTAssertEqual(checked, "true", "seven clicks leave it ticked")
        let quickest = elapsed.min() ?? .max
        print("AGENT-METRIC quick-settle checkbox click quickest=\(quickest) ms all=\(elapsed) quick=\(quick)")
        // On a busy Mac the page can have been quiet for the whole 80 ms before the settle gets to look: it then answers at
        // once by the ordinary rule, without the mark. So not every click has to carry it.
        XCTAssertTrue(quick.contains(true), "the settle takes the quick exit \(quick)")
        // Loose: the probe is the real check; this only catches a wait that went back to the slow path. That one is in
        // every click, and a busy Mac is only in some.
        XCTAssertLessThan(quickest, 150, "\(elapsed)")
    }

    /// A page that changes during the first milliseconds (every 10 ms, five times) gets the full rule: the reply comes
    /// back only after the last change.
    func testQuickSettleStillWaitsForAPageThatKeepsChanging() async throws {
        let tab = try await openQuickSettlePage()
        let text = try await overview(tab)
        let chain = try actRef("button \"Keep changing\"", in: text)
        AgentWaitProbe.lastSettleWasQuick = true
        let reply = try await agentDriver.click(id(tab), ref: chain)
        XCTAssertFalse(AgentWaitProbe.lastSettleWasQuick, "a page still changing gets the full rule")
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

    /// Navigations the page gives no sign of (`form.submit()`, `location.assign`, a jump menu) are still reported as
    /// navigations, with the new page; a `#` link in the same document answers without waiting for a load.
    func testQuickSettleStillReportsNavigationsWithoutAHint() async throws {
        for (control, via) in [("button \"Submit by script\"", "q=x"), ("button \"Go by script\"", "via=assign")] {
            let tab = try await openQuickSettlePage()
            let text = try await overview(tab)
            let reply = try await agentDriver.click(id(tab), ref: try actRef(control, in: text))
            XCTAssertTrue(reply.navigated, "\(control): \(reply.effect)")
            XCTAssertTrue(reply.effect.contains(via), reply.effect)
            XCTAssertEqual(tab.state.title, "Quick Next")
        }
        let tab = try await openQuickSettlePage()
        let text = try await overview(tab)
        let jump = try await agentDriver.select(id(tab), ref: try actRef("combobox \"Jump to\"", in: text), values: ["Next page"])
        XCTAssertTrue(jump.navigated, jump.effect)
        XCTAssertEqual(tab.state.title, "Quick Next")

        let back = try await openQuickSettlePage()
        let page = try await overview(back)
        let anchor = try await agentDriver.click(id(back), ref: try actRef("link \"Jump to far section\"", in: page))
        XCTAssertFalse(anchor.navigated, anchor.effect)
        XCTAssertLessThan(anchor.elapsedMilliseconds, 1_000, "a same-document jump doesn't wait for a load: \(anchor.effect)")
    }
}
