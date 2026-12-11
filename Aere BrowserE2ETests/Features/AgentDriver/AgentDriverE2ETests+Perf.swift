@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (Review round 2026-12-11, perf, #1695–#1709) `PERF-AGENT` probes of the driver's main-thread cost: the snapshot diff
/// on a 2,000-line page with scattered changes, the scripts injected per frame and per navigation, the page's
/// mutation observer while the agent is idle, screenshots, and console capture. Each prints `PERF-AGENT …` lines.
extension AgentDriverE2ETests {
    // MARK: Main-thread stall probe

    /// A 1 ms main-run-loop timer: the longest gap between two fires is the longest the main thread was blocked.
    final class MainStallProbe {
        private var timer: Timer?
        private var last = CACurrentMediaTime()
        private(set) var longest = 0.0
        /// Sum of the time beyond 4 ms in every gap (main-thread time spent in long blocks).
        private(set) var blocked = 0.0

        func start() {
            last = CACurrentMediaTime()
            let timer = Timer(timeInterval: 0.001, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = CACurrentMediaTime()
                let gap = now - self.last
                self.longest = max(self.longest, gap)
                if gap > 0.004 { self.blocked += gap - 0.001 }
                self.last = now
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stop() {
            timer?.invalidate()
            timer = nil
            let gap = CACurrentMediaTime() - last
            longest = max(longest, gap)
            if gap > 0.004 { blocked += gap - 0.001 }
        }

        var longestMilliseconds: Int { Int((longest * 1000).rounded()) }
        var blockedMilliseconds: Int { Int((blocked * 1000).rounded()) }
    }

    func measureMain<T>(_ work: () async throws -> T) async rethrows -> (T, MainStallProbe, Int) {
        let probe = MainStallProbe()
        probe.start()
        let started = CACurrentMediaTime()
        let value = try await work()
        let ms = Int(((CACurrentMediaTime() - started) * 1000).rounded())
        probe.stop()
        return (value, probe, ms)
    }

    // MARK: Fixtures

    /// 14 × 14 groups of 10 distinct buttons (no container holds more than 15 similar children, so nothing folds):
    /// about 2,000 snapshot lines.
    func registerBigPage() {
        fixtureServer.registerRoute("/agent/perf-big") { _ in
            var html = "<!doctype html><html><head><title>Agent Big</title></head><body>"
            var n = 0
            for a in 0..<14 {
                html += "<section aria-label=\"Part \(a)\"><h2>Part \(a)</h2>"
                for b in 0..<14 {
                    html += "<div><h3>Group \(a)-\(b)</h3>"
                    for _ in 0..<9 {
                        html += "<button id=\"b\(n)\">Item \(n) of the big page</button>"
                        n += 1
                    }
                    html += "</div>"
                }
                html += "</section>"
            }
            html += "</body></html>"
            return .html(html)
        }
    }

    // MARK: #3 snapshot diff

    /// The diff's output is byte-identical to the reference LCS (the algorithm before this round) on generated
    /// snapshots, and the 2,000-line page with scattered changes is diffed without blocking the main thread.
    func testPerfAgentSnapshotDiff() async throws {
        // Pure: reference LCS vs the driver's diff on a 2,000-line snapshot with 50 scattered changes.
        var base: [String] = []
        for i in 0..<2_000 { base.append(String(repeating: " ", count: (i % 4) * 2) + "b\(i) button \"Item \(i) of the big page\"") }
        var changed = base
        for i in stride(from: 17, to: 2_000, by: 40) { changed[i] = changed[i].replacingOccurrences(of: "Item", with: "Changed") }
        changed.insert("  t9000 text \"inserted\"", at: 1_000)
        changed.remove(at: 1_500)
        let old = base.joined(separator: "\n"), new = changed.joined(separator: "\n")
        var t = CACurrentMediaTime()
        let reference = ReferenceSnapshotDiff.diff(old: old, new: new, from: 1, to: 2)
        let referenceMs = (CACurrentMediaTime() - t) * 1000
        t = CACurrentMediaTime()
        let now = AgentSnapshotDiff.diff(old: old, new: new, from: 1, to: 2)
        let nowMs = (CACurrentMediaTime() - t) * 1000
        XCTAssertEqual(now, reference, "same diff text as the reference")
        print("PERF-AGENT diff-pure lines=2000 changes=52 reference-ms=\(Int(referenceMs.rounded())) now-ms=\(Int(nowMs.rounded()))")

        // Page: two overview reads of ~2,000 lines, 49 buttons renamed in between.
        registerBigPage()
        let tab = try await openAgentTab(path: "/agent/perf-big", title: "Agent Big")
        let first = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let lines = first.text.split(separator: "\n").count
        _ = try await tab.webView?.evaluateJavaScript("""
            for (let i = 13; i < 1764; i += 36) { document.getElementById('b' + i).textContent = 'Renamed ' + i; } 0
            """)
        let (second, probe, ms) = try await measureMain {
            try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        }
        XCTAssertNotNil(second.baseRevision, "answered as a diff:\n\(second.text.prefix(400))")
        XCTAssertTrue(second.text.contains("Renamed 13"), String(second.text.prefix(400)))
        print("PERF-AGENT diff-page lines=\(lines) read-ms=\(ms) main-longest-ms=\(probe.longestMilliseconds) main-blocked-ms=\(probe.blockedMilliseconds)")
    }

    // MARK: #4 injected scripts

    /// Bytes of agent-world script each frame gets at document start, and per navigation of the two-frame fixture.
    func testPerfAgentInjectedBytes() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.frames)
        let scripts = try XCTUnwrap(tab.webView).configuration.userContentController.userScripts
            .filter { $0.source.contains("__aereAgent") }
        let main = scripts.reduce(0) { $0 + $1.source.utf8.count }
        let child = scripts.filter { !$0.isForMainFrameOnly }.reduce(0) { $0 + $1.source.utf8.count }
        let state = try XCTUnwrap(agentDriver.state(of: tab))
        let frames = state.frames.count
        print("PERF-AGENT inject main-frame-bytes=\(main) child-frame-bytes=\(child) frames=\(frames) per-navigation-bytes=\(main + child * frames)")
        // A child frame said hello with the stub only: no engine until a call needs it.
        let handles = state.frames.values.map { AgentFrameHandle(id: $0.id, info: $0.info) }
        XCTAssertEqual(handles.count, 2)
        for handle in handles {
            let probe = try await agentDriver.evaluate("return typeof globalThis.__aereAgent + ' ' + typeof globalThis.__aereAgentStub "
                                                       + "+ ' ' + typeof globalThis.__aereAgentDevData;", in: tab, frame: handle) as? String
            XCTAssertEqual(probe, "undefined object object", "frame \(handle.id) runs the stub and the developer data only")
        }
        let onDemand = agentDriver.injectedOnDemand
        // Every frame still answers (the engine is injected into each child on demand, keeping its frame id).
        let read = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertTrue(read.text.contains("button \"Cross inner\""), read.text)
        XCTAssertTrue(read.text.contains("button \"Same inner\""), read.text)
        XCTAssertEqual(agentDriver.injectedOnDemand, onDemand + 2, "the engine went into each child once")
        XCTAssertEqual(agentDriver.state(of: tab)?.frames.count, 2, "no frame said hello twice")
        let again = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertEqual(agentDriver.injectedOnDemand, onDemand + 2, "a second read injects nothing")
        XCTAssertTrue(again.text.contains("no changes") || again.text.contains("Cross inner"), again.text)
        // Detach disarms the stubs too.
        await agentDriver.detach(id(tab))
        for handle in handles {
            let after = try await tab.webView?.callAsyncJavaScript("return typeof globalThis.__aereAgent + ' ' + typeof globalThis.__aereAgentStub",
                                                                   arguments: [:], in: handle.info, contentWorld: AgentPageScripts.world) as? String
            XCTAssertEqual(after, "undefined undefined")
        }
    }

    // MARK: #4 mutation observer

    /// A page that changes every 16 ms: once the action's settle ended, the observer takes one callback and
    /// disconnects (it used to run on every frame while the agent was idle); the speculative snapshot still notices
    /// the change.
    func testPerfAgentIdleMutationObserver() async throws {
        fixtureServer.registerRoute("/agent/perf-ticker") { _ in
            .html("""
            <!doctype html><html><head><title>Agent Ticker</title></head><body>
            <button onclick="document.getElementById('s').textContent='go'">Go</button><p id="t">0</p><p id="s">idle</p>
            <script>let n = 0; setInterval(() => { document.getElementById('t').textContent = String(++n); }, 16);</script>
            </body></html>
            """)
        }
        let tab = try await openAgentTab(path: "/agent/perf-ticker", title: "Agent Ticker")
        let read = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let go = try XCTUnwrap(ref(of: "button \"Go\"", in: read.text))
        _ = try await agentDriver.click(id(tab), ref: go)
        let before = try await agentWorld("return __aereAgentActions.observed();", in: tab) as? Int ?? 0
        try await Task.sleep(for: .milliseconds(1500))
        let after = try await agentWorld("return __aereAgentActions.observed();", in: tab) as? Int ?? 0
        let watching = try await agentWorld("return __aereAgentActions.watching();", in: tab) as? String
        print("PERF-AGENT idle-observer ms=1500 page-changes≈94 callbacks=\(after - before) watching=\(watching ?? "nil")")
        XCTAssertLessThanOrEqual(after - before, 2, "idle: one callback, then the observer is off")
        XCTAssertEqual(watching, "off")
        // The next action arms it again and still settles.
        let again = try await agentDriver.click(id(tab), ref: go)
        XCTAssertTrue(again.effect.contains("click"), again.effect)
    }

    // MARK: #5 console

    /// 200 console lines in a burst reach the driver in batches (one message each before this round).
    func testPerfAgentConsoleBatches() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.forms)
        _ = try await agentDriver.console(id(tab), since: nil)
        let messages = agentDriver.devDataMessageCount
        let mark = try await agentDriver.console(id(tab), since: nil).next
        _ = try await tab.webView?.evaluateJavaScript("for (let i = 0; i < 200; i++) { console.log('burst line ' + i); } 0")
        let page = try await agentDriver.console(id(tab), since: mark)
        let sent = agentDriver.devDataMessageCount - messages
        print("PERF-AGENT console lines=200 entries=\(page.entries.count) messages=\(sent)")
        XCTAssertEqual(page.entries.count, 200, "every line arrived (the tool flushes the page's batch first)")
        XCTAssertEqual(page.entries.first?.text, "burst line 0")
        XCTAssertEqual(page.entries.last?.text, "burst line 199")
        XCTAssertLessThanOrEqual(sent, 8, "batched: at most 50 entries per message")
    }

    // MARK: #6 screenshot

    func testPerfAgentScreenshot() async throws {
        let tab = try await openAgentTab(AgentDriverFixtures.forms)
        _ = try await agentDriver.screenshot(id(tab), ref: nil, boxes: false)  // warm up
        let (shot, probe, ms) = try await measureMain {
            try await agentDriver.screenshot(id(tab), ref: nil, boxes: true)
        }
        XCTAssertGreaterThan(shot.png.count, 1_000)
        print("PERF-AGENT screenshot px=\(shot.pixelWidth)x\(shot.pixelHeight) bytes=\(shot.png.count) ms=\(ms) main-longest-ms=\(probe.longestMilliseconds) main-blocked-ms=\(probe.blockedMilliseconds)")
    }
}

/// The snapshot diff as it was before this round (full LCS table over the middle part): the reference the new diff
/// must match byte for byte.
enum ReferenceSnapshotDiff {
    enum Kind { case keep, add, remove }
    struct Step { var kind: Kind; var line: String }

    static func diff(old: String, new: String, from: Int, to: Int) -> String? {
        let a = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let b = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let script = editScript(a, b) else { return nil }
        let added = script.filter { $0.kind == .add }.count
        let removed = script.filter { $0.kind == .remove }.count
        var out = ["r\(to) Δ r\(from) (+\(added) −\(removed))"]
        if added == 0 && removed == 0 { return "r\(to) Δ r\(from): no changes" }
        var lastKept: String?
        var inHunk = false
        for step in script {
            switch step.kind {
            case .keep:
                lastKept = step.line
                inHunk = false
            case .add, .remove:
                if !inHunk {
                    if let anchor = lastKept { out.append("@ " + anchor.trimmingCharacters(in: .whitespaces)) } else { out.append("@ top") }
                    inHunk = true
                }
                out.append((step.kind == .add ? "+ " : "- ") + step.line)
            }
        }
        return out.joined(separator: "\n")
    }

    static func editScript(_ a: [String], _ b: [String]) -> [Step]? {
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        let midA = Array(a[head..<(a.count - tail)])
        let midB = Array(b[head..<(b.count - tail)])
        let n = midA.count, m = midB.count
        guard n * m <= 4_000_000 else { return nil }
        var steps: [Step] = a[0..<head].map { Step(kind: .keep, line: $0) }
        if n == 0 || m == 0 {
            steps += midA.map { Step(kind: .remove, line: $0) }
            steps += midB.map { Step(kind: .add, line: $0) }
        } else {
            let width = m + 1
            var lengths = [Int32](repeating: 0, count: (n + 1) * width)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lengths[i * width + j] = midA[i] == midB[j]
                        ? lengths[(i + 1) * width + j + 1] + 1
                        : max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
                }
            }
            var i = 0, j = 0
            while i < n, j < m {
                if midA[i] == midB[j] {
                    steps.append(Step(kind: .keep, line: midA[i])); i += 1; j += 1
                } else if lengths[(i + 1) * width + j] >= lengths[i * width + j + 1] {
                    steps.append(Step(kind: .remove, line: midA[i])); i += 1
                } else {
                    steps.append(Step(kind: .add, line: midB[j])); j += 1
                }
            }
            while i < n { steps.append(Step(kind: .remove, line: midA[i])); i += 1 }
            while j < m { steps.append(Step(kind: .add, line: midB[j])); j += 1 }
        }
        steps += a[(a.count - tail)...].map { Step(kind: .keep, line: $0) }
        return steps
    }
}
