@testable import Aere_Browser
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// (Agent tool timing, 2026-12-18, thread "Check if this post's speedups work in Aere") How long each `aere` command
/// takes, end to end, through the REAL helper, socket, session and driver on local fixture pages. Written to compare
/// with Ardia CLI's speedup claims (C launcher, HTTP-first read, WebP screenshots, event-driven waits, batching) and
/// to decide which of those are worth copying. It measures; it asserts only that each step worked.
///
/// Opt-in (skipped otherwise), on the Mac mini:
///     TEST_RUNNER_AERE_AGENT_TIMING=1 tools/e2e.sh --slot 3 --wait \
///       -only-testing:"Aere BrowserE2ETests/AgentBridgeE2ETests/testAgentToolTiming"
/// Optional: TEST_RUNNER_AERE_AGENT_TIMING_RUNS (default 15) and TEST_RUNNER_AERE_AGENT_TIMING_OUT (a .tsv path; the
/// table is always printed as `AGENT-TIMING` lines too).
///
/// Each row: a step name, runs, median / p90 / min wall ms (helper start to helper exit, taken from the process's own
/// start and termination, so the test's polling doesn't count), the median of Aere's own "(N ms)" from the reply
/// where the reply has one (in-app time; wall minus that = helper start + socket + session overhead), and notes.
extension AgentBridgeE2ETests {
    func testAgentToolTiming() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["AERE_AGENT_TIMING"] == "1",
                          "Agent tool timing is opt-in: run with TEST_RUNNER_AERE_AGENT_TIMING=1.")
        let runs = max(3, Int(env["AERE_AGENT_TIMING_RUNS"] ?? "") ?? 15)

        try useRealDriver()
        AgentTimingPages.register(on: fixtureServer)
        try await startAgents()
        try await grantFixtureOrigin()
        allowAlways(cliClientID, name: "Aere Browser Dev (aere timing)")
        let table = AgentTimingTable()
        // Whatever was measured is reported even when a step throws.
        defer { table.report(to: env["AERE_AGENT_TIMING_OUT"]) }

        let form = fixtureURL(AgentTimingPages.form).absoluteString
        let article = fixtureURL(AgentTimingPages.article).absoluteString
        let table2k = fixtureURL(AgentTimingPages.table).absoluteString
        let list = fixtureURL(AgentTimingPages.list).absoluteString

        // Warm-up (first session, first tab, first page load), not counted.
        try await timed(["navigate", form])
        try await timed(["read"])

        // 1. The helper alone: start, print, exit (no socket). Ardia's "3 ms startup" is this number for their C client.
        for _ in 0..<runs { table.add("helper start (--version)", try await timed(["--version"])) }
        // 2. The smallest round trip to the app: helper start + socket + session lookup + a list of tabs.
        for _ in 0..<runs { table.add("tabs (round trip floor)", try await timed(["tabs"])) }

        // 3. Navigation and reading.
        for _ in 0..<runs { table.add("navigate form page", try await timed(["navigate", form])) }
        for _ in 0..<runs { table.add("read form (interactive)", try await timed(["read", "--mode", "interactive"])) }
        try await timed(["navigate", article])
        for _ in 0..<runs { table.add("read article (text)", try await timed(["read", "--mode", "text"])) }
        for _ in 0..<runs { table.add("read article (overview, the default)", try await timed(["read"])) }
        for _ in 0..<runs { table.add("read article (interactive)", try await timed(["read", "--mode", "interactive"])) }
        for _ in 0..<runs { table.add("navigate + read article (text)", try await timedNavigateRead(article, mode: "text")) }
        // The lower bound of an Ardia-style HTTP-first read: the same page fetched without any tab.
        for _ in 0..<runs { table.add("HTTP-only fetch of article (no tab)", try await timedFetch(URL(string: article)!)) }
        try await timed(["navigate", list])
        for _ in 0..<runs { table.add("read 360-link folded list (overview)", try await timed(["read"])) }
        try await timed(["navigate", table2k])
        for _ in 0..<runs { table.add("read 2,000-row table (overview)", try await timed(["read"])) }
        for _ in 0..<runs { table.add("read 2,000-row table (interactive)", try await timed(["read", "--mode", "interactive"])) }
        for _ in 0..<runs { table.add("read 2,000-row table (text)", try await timed(["read", "--mode", "text"])) }

        // 4. Actions on the form (refs from one read).
        try await timed(["navigate", form])
        // The page doesn't change its controls, so the refs of one read stay good for every action below.
        var refs = try await formRefs()
        for _ in 0..<runs { table.add("click checkbox", try await timed(["click", refs.newsletter])) }
        for index in 0..<runs { table.add("type into text field", try await timed(["type", refs.name, "Ada \(index)"])) }
        for index in 0..<runs {
            table.add("fill 2 fields", try await timed(["fill", "\(refs.name)=Grace \(index)", "\(refs.email)=g\(index)@example.com"]))
        }
        for _ in 0..<runs { table.add("select option", try await timed(["select", refs.plan, "Team"])) }
        // A click whose result shows up 300 ms later, then `wait text`: wall minus 300 ms is the waiting overhead.
        for _ in 0..<runs {
            try await timed(["navigate", form])
            refs = try await formRefs()
            let click = try await timed(["click", refs.start])
            let wait = try await timed(["wait", "text", "Report ready", "--timeout", "5"])
            XCTAssertEqual(wait.code, 0, wait.stdout)
            table.add("click + wait text (page needs 300 ms)",
                      AgentTimingSample(wallMs: click.wallMs + wait.wallMs, appMs: nil, note: "overhead = wall - 300"))
        }

        // 5. Screenshots: time and size as shipped (PNG, at most 1,280 px wide), plus what JPEG / HEIC would weigh.
        try await timed(["navigate", article])
        var pngSizes: [Int] = []
        var pixelSize = CGSize.zero
        for index in 0..<runs {
            let name = "shot-\(index).png"
            let sample = try await timed(["screenshot", "--out", name])
            XCTAssertEqual(sample.code, 0, sample.stdout)
            table.add("screenshot (PNG, as shipped)", sample)
            let data = try Data(contentsOf: tempHome.appendingPathComponent(name))
            pngSizes.append(data.count)
            if let image = NSBitmapImageRep(data: data) { pixelSize = CGSize(width: image.pixelsWide, height: image.pixelsHigh) }
        }
        let png = try Data(contentsOf: tempHome.appendingPathComponent("shot-0.png"))
        for (label, type, quality) in [("JPEG q0.8", UTType.jpeg, 0.8), ("JPEG q0.6", UTType.jpeg, 0.6), ("HEIC q0.6", UTType.heic, 0.6)] {
            var bytes = 0
            var samples: [Double] = []
            for _ in 0..<runs {
                let (encoded, ms) = try Self.reencode(png, as: type, quality: quality)
                bytes = encoded
                samples.append(ms)
            }
            table.addRaw("re-encode shot as \(label) (in-process)", samples,
                         note: "\(bytes) bytes vs PNG \(pngSizes.sorted()[pngSizes.count / 2]) (\(Int(pixelSize.width))x\(Int(pixelSize.height)) px)")
        }

        // 6. One small task three ways: separate commands, one batch, one script. Each starts from a fresh page and
        //    includes the read that finds the refs; each must submit the form (checked from the fixture's log).
        for index in 0..<runs {
            let before = submittedCount()
            var total = 0.0
            total += try await timed(["navigate", form]).wallMs
            let read = try await timed(["read"])
            total += read.wallMs
            let r = try formRefs(from: read.stdout)
            for argv in [["type", r.name, "Lin \(index)"], ["type", r.email, "lin\(index)@example.com"], ["click", r.newsletter],
                         ["select", r.plan, "Team"], ["click", r.send]] {
                let step = try await timed(argv)
                XCTAssertEqual(step.code, 0, step.stdout)
                total += step.wallMs
            }
            let submitted = await waitUntil(timeout: 5) { self.submittedCount() == before + 1 }
            XCTAssertTrue(submitted, "the separate commands submitted the form")
            table.add("task: 7 separate commands", AgentTimingSample(wallMs: total, appMs: nil, note: ""))
        }
        for index in 0..<runs {
            let before = submittedCount()
            var total = try await timed(["navigate", form]).wallMs
            let read = try await timed(["read"])
            total += read.wallMs
            let r = try formRefs(from: read.stdout)
            let steps: [[String: Any]] = [
                ["tool": "type", "ref": r.name, "text": "Batch \(index)"],
                ["tool": "type", "ref": r.email, "text": "b\(index)@example.com"],
                ["tool": "click", "ref": r.newsletter],
                ["tool": "select", "ref": r.plan, "values": ["Team"]],
                ["tool": "click", "ref": r.send],
            ]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: ["steps": steps]), as: UTF8.self)
            let batch = try await timed(["batch", "-"], stdin: json)
            XCTAssertEqual(batch.code, 0, batch.stdout)
            total += batch.wallMs
            let submitted = await waitUntil(timeout: 5) { self.submittedCount() == before + 1 }
            XCTAssertTrue(submitted, "the batch submitted the form")
            table.add("task: navigate + read + 1 batch", AgentTimingSample(wallMs: total, appMs: nil, note: ""))
        }
        for index in 0..<runs {
            let before = submittedCount()
            let script = AgentTimingPages.taskScript(url: form, index: index)
            let ran = try await timed(["script", "-e", script])
            XCTAssertEqual(ran.code, 0, ran.stdout)
            let submitted = await waitUntil(timeout: 5) { self.submittedCount() == before + 1 }
            XCTAssertTrue(submitted, "the script submitted the form: \(ran.stdout)")
            var sample = ran
            sample.appMs = nil  // the script prints only its last click's line
            table.add("task: 1 aere script", sample)
        }

    }

    // MARK: Helpers

    /// Runs `aere <argv>` to the end and times it from the helper's own start and exit.
    @discardableResult
    private func timed(_ argv: [String], stdin: String? = nil) async throws -> AgentTimingSample {
        let helper = try launchHelper(argv)
        if let stdin { helper.write(Data(stdin.utf8)) }
        helper.closeInput()
        let exited = await waitUntil(timeout: 60, pollIntervalMilliseconds: 5) { helper.exitCode != nil && helper.outputEnded }
        XCTAssertTrue(exited, "aere \(argv.first ?? "") finished")
        let output = helper.stdoutText + helper.stderrText
        // Measured and exited: let it go (the test's list keeps every helper to tearDown otherwise, hundreds here). Its
        // stdout/stderr read ends closed at EOF and its stdin at closeInput, so nothing stays open.
        helpers.removeAll { $0 === helper }
        XCTAssertEqual(helper.exitCode, 0, "aere \(argv.joined(separator: " ")): \(output)")
        return AgentTimingSample(wallMs: try XCTUnwrap(helper.wallMilliseconds), appMs: Self.appMilliseconds(in: output),
                                 note: "", code: helper.exitCode, stdout: output)
    }

    private func timedNavigateRead(_ url: String, mode: String) async throws -> AgentTimingSample {
        let navigate = try await timed(["navigate", url])
        let read = try await timed(["read", "--mode", mode])
        return AgentTimingSample(wallMs: navigate.wallMs + read.wallMs, appMs: nil, note: "2 commands")
    }

    private func timedFetch(_ url: URL) async throws -> AgentTimingSample {
        let start = DispatchTime.now().uptimeNanoseconds
        let (data, response) = try await URLSession.shared.data(from: url)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertGreaterThan(data.count, 0)
        return AgentTimingSample(wallMs: ms, appMs: nil, note: "lower bound, no text extraction")
    }

    private func formRefs() async throws -> AgentTimingPages.Refs {
        try formRefs(from: try await timed(["read"]).stdout)
    }

    private func formRefs(from text: String) throws -> AgentTimingPages.Refs {
        let find = { (role: String, name: String) throws -> String in
            try XCTUnwrap(self.realRef(role, name, in: text), "no \(role) \"\(name)\" in: \(text)")
        }
        return AgentTimingPages.Refs(name: try find("textbox", "Full name"), email: try find("textbox", "Email"),
                                     newsletter: try find("checkbox", "Send me the newsletter"),
                                     plan: try find("combobox", "Plan"), send: try find("button", "Send"),
                                     start: try find("button", "Build report"))
    }

    private func submittedCount() -> Int { fixtureServer.requestCount(matchingPath: AgentTimingPages.submitted) }

    /// Aere's own time from a reply's effect line ("ok click e5 … (42 ms)").
    static func appMilliseconds(in text: String) -> Double? {
        let pattern = try! NSRegularExpression(pattern: #"\((\d+) ms\)"#)
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Double(text[range])
    }

    /// Re-encodes PNG bytes as `type` at `quality`: (encoded bytes, milliseconds to encode).
    static func reencode(_ png: Data, as type: UTType, quality: Double) throws -> (Int, Double) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let start = DispatchTime.now().uptimeNanoseconds
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return (out.length, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }
}

/// One timed step.
struct AgentTimingSample {
    var wallMs: Double
    var appMs: Double?
    var note: String
    var code: Int32? = 0
    var stdout: String = ""
}

/// The rows, in the order they were measured (a class, so `defer` can report what a throw left behind).
final class AgentTimingTable {
    private var order: [String] = []
    private var rows: [String: (wall: [Double], app: [Double], note: String)] = [:]

    func add(_ name: String, _ sample: AgentTimingSample) {
        if rows[name] == nil { order.append(name); rows[name] = ([], [], sample.note) }
        rows[name]!.wall.append(sample.wallMs)
        if let app = sample.appMs { rows[name]!.app.append(app) }
    }

    func addRaw(_ name: String, _ samples: [Double], note: String) {
        for sample in samples { add(name, AgentTimingSample(wallMs: sample, appMs: nil, note: note)) }
        rows[name]!.note = note
    }

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return .nan }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    func report(to path: String?) {
        var lines = ["step\truns\tmedian_ms\tp90_ms\tmin_ms\tapp_median_ms\tnote"]
        for name in order {
            guard let row = rows[name] else { continue }
            let app = row.app.isEmpty ? "" : String(format: "%.0f", Self.percentile(row.app, 0.5))
            lines.append([name, "\(row.wall.count)", String(format: "%.1f", Self.percentile(row.wall, 0.5)),
                          String(format: "%.1f", Self.percentile(row.wall, 0.9)), String(format: "%.1f", row.wall.min() ?? .nan),
                          app, row.note].joined(separator: "\t"))
        }
        for line in lines { print("AGENT-TIMING \(line)") }
        if let path, !path.isEmpty {
            do {
                try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
                print("AGENT-TIMING written to \(path)")
            } catch {
                print("AGENT-TIMING could not write \(path): \(error)")
            }
        }
    }
}

/// Pages for the timing test: a form (text fields, a checkbox, a select, a button whose result appears 300 ms later),
/// an article (about 1,500 words), a 2,000-row table, and the 360-link folded list the real-agent tests use.
nonisolated enum AgentTimingPages {
    static let form = "/timing/form"
    static let submitted = "/timing/form/submitted"
    static let article = "/timing/article"
    static let table = "/timing/table"
    static let list = "/timing/list"

    struct Refs {
        var name: String
        var email: String
        var newsletter: String
        var plan: String
        var send: String
        var start: String
    }

    static let formHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>Timing Form</title></head><body>
    <h1>Sign up</h1>
    <form action="/timing/form/submitted" method="get">
      <label>Full name <input name="name" aria-label="Full name"></label>
      <label>Email <input name="email" type="email" aria-label="Email"></label>
      <label><input type="checkbox" name="news" aria-label="Send me the newsletter"> Send me the newsletter</label>
      <label>Plan <select name="plan" aria-label="Plan"><option>Solo</option><option>Team</option><option>Business</option></select></label>
      <button type="submit">Send</button>
    </form>
    <button id="start" onclick="setTimeout(function () { document.getElementById('report').textContent = 'Report ready'; }, 300)">Build report</button>
    <p id="report">Nothing yet</p>
    </body></html>
    """

    static var articleHTML: String {
        let sentence = "Aere reads this paragraph to measure how long a plain text read of a long article takes. "
        var html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Timing Article</title></head><body><article><h1>A long read</h1>"
        for section in 1...12 {
            html += "<h2>Section \(section)</h2>"
            for _ in 0..<4 { html += "<p>" + String(repeating: sentence, count: 2) + "<a href=\"#s\(section)\">more</a></p>" }
        }
        return html + "</article></body></html>"
    }

    static var tableHTML: String {
        var html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Timing Table</title></head><body><h1>Orders</h1><table>"
        html += "<tr><th>Order</th><th>Customer</th><th>Total</th><th></th></tr>"
        for row in 1...2_000 {
            html += "<tr><td>#\(10_000 + row)</td><td>Customer \(row)</td><td>$\(row % 97).\(row % 10)0</td>"
            html += "<td><a href=\"/timing/order?id=\(row)\">Open</a></td></tr>"
        }
        return html + "</table></body></html>"
    }

    /// navigate, read, find the refs in the reply, type, type, click the checkbox, select, click Send: one script.
    static func taskScript(url: String, index: Int) -> String {
        """
        aere.navigate(\(jsString(url)));
        const page = aere.read();
        function ref(role, name) {
          const m = page.match(new RegExp('^(?!- )[ +]*([a-z]+\\\\d+) ' + role + ' "' + name + '"', 'm'));
          if (!m) throw new Error('no ' + role + ' ' + name);
          return m[1];
        }
        aere.type(ref('textbox', 'Full name'), 'Script \(index)');
        aere.type(ref('textbox', 'Email'), 's\(index)@example.com');
        aere.click(ref('checkbox', 'Send me the newsletter'));
        aere.select(ref('combobox', 'Plan'), ['Team']);
        print(aere.click(ref('button', 'Send')).split('\\n')[0]);
        """
    }

    private static func jsString(_ text: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: [text]), as: UTF8.self).dropFirst().dropLast().description
    }

    static func register(on server: LocalHTTPFixtureServer) {
        server.registerRoute(form) { _ in .html(formHTML) }
        server.registerRoute(submitted) { _ in
            .html("<!doctype html><html><head><title>Thanks</title></head><body><h1>Thanks</h1></body></html>")
        }
        let article = articleHTML
        server.registerRoute(self.article) { _ in .html(article) }
        let table = tableHTML
        server.registerRoute(self.table) { _ in .html(table) }
        let listPage = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Warehouse</title></head><body>"
            + RealAgentPages.listHTML + "</body></html>"
        server.registerRoute(list) { _ in .html(listPage) }
    }
}
