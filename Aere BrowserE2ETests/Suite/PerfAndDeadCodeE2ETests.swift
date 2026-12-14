@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// (Perf round 2026-12-06) Idle cost probe + "AI off is zero work" checks.
///
/// The idle probe is the in-host version of `tools/bench/bench.py`'s idle window: it opens N tabs in the bench's 2:1 mix
/// of a static article page and a dashboard page (a 250 ms `setInterval`, a 1 s clock, a 400-row table), lets them
/// settle, and sums CPU time, idle wakeups and energy over the test host process AND every process macOS says is
/// responsible to it (WebContent, GPU, Networking), as `tools/bench/procstat.c` does. It prints `PERF-METRIC` lines,
/// per process kind too. The numbers are for comparing builds on a quiet machine (a Debug host is far slower than the
/// shipped Release build, and the test host's windows are ordered back), the assertions are only generous sanity budgets.
///
/// Env (xcodebuild passes `TEST_RUNNER_<name>` as `<name>`): `AERE_PERF_LONG=1` runs the idle probes and the hidden-timer
/// measurement (about 7 min; skipped in the default suite, where only the short guards of the changes run);
/// `AERE_PERF_WINDOW=<seconds>` sets the measuring window (default 15).
@MainActor
final class PerfAndDeadCodeE2ETests: AereE2ETestCase {
    // MARK: Process accounting (the Swift port of tools/bench/procstat.c)

    struct Totals {
        var cpuNs: UInt64 = 0
        var idleWakeups: UInt64 = 0
        var interruptWakeups: UInt64 = 0
        var energyNJ: UInt64 = 0
        var processes = 0
        /// The same per process kind ("app", "WebContent", "GPU", "Networking", "other").
        var byKind: [String: Totals] = [:]
    }

    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t

    nonisolated private static func kind(of name: String, pid: pid_t, frontWebContent: pid_t) -> String {
        if pid == getpid() { return "app" }
        if name.contains("WebContent") { return pid == frontWebContent ? "WebContentFront" : "WebContentHidden" }
        if name.contains("GPU") { return "GPU" }
        if name.contains("Networking") { return "Networking" }
        return "other"
    }

    /// Totals over this process and every process responsible to it.
    nonisolated static func sampleTotals(frontWebContent: pid_t = 0) -> Totals {
        let responsible: ResponsibleFunction? = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                                      "responsibility_get_pid_responsible_for_pid")
            .map { unsafeBitCast($0, to: ResponsibleFunction.self) }
        let me = getpid()
        var count = Int(proc_listallpids(nil, 0))
        var pids = [pid_t](repeating: 0, count: count + 64)
        count = Int(proc_listallpids(&pids, Int32((count + 64) * MemoryLayout<pid_t>.size)))
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        var total = Totals()
        for pid in pids.prefix(max(0, count)) where pid > 1 {
            if pid != me, responsible?(pid) != me { continue }
            var usage = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard status == 0 else { continue }
            var nameBuffer = [CChar](repeating: 0, count: 1024)
            proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            let name = String(cString: nameBuffer)
            let cpu = (usage.ri_user_time + usage.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
            func add(_ totals: inout Totals) {
                totals.cpuNs += cpu
                totals.idleWakeups += usage.ri_pkg_idle_wkups
                totals.interruptWakeups += usage.ri_interrupt_wkups
                totals.energyNJ += usage.ri_energy_nj
                totals.processes += 1
            }
            add(&total)
            add(&total.byKind[kind(of: name, pid: pid, frontWebContent: frontWebContent), default: Totals()])
        }
        return total
    }

    struct Window {
        var cpuPercent: Double
        var idleWakeupsPerSecond: Double
        var interruptWakeupsPerSecond: Double
        var energyMilliwatts: Double
        var processes: Int
        var byKind: [String: (cpuPercent: Double, wakeups: Double, energyMw: Double, processes: Int)]
    }

    nonisolated static func window(from a: Totals, to b: Totals, seconds: Double) -> Window {
        func cpu(_ x: UInt64, _ y: UInt64) -> Double { Double(y &- x) / 1e9 / seconds * 100 }
        var kinds: [String: (cpuPercent: Double, wakeups: Double, energyMw: Double, processes: Int)] = [:]
        for (name, end) in b.byKind {
            let start = a.byKind[name] ?? Totals()
            // Idle (package idle exits) + interrupt wakeups: what Activity Monitor calls wakeups.
            kinds[name] = (cpu(start.cpuNs, end.cpuNs),
                           Double((end.idleWakeups &- start.idleWakeups) + (end.interruptWakeups &- start.interruptWakeups)) / seconds,
                           Double(end.energyNJ &- start.energyNJ) / 1e6 / seconds, end.processes)
        }
        return Window(cpuPercent: cpu(a.cpuNs, b.cpuNs),
                      idleWakeupsPerSecond: Double(b.idleWakeups &- a.idleWakeups) / seconds,
                      interruptWakeupsPerSecond: Double(b.interruptWakeups &- a.interruptWakeups) / seconds,
                      energyMilliwatts: Double(b.energyNJ &- a.energyNJ) / 1e6 / seconds,
                      processes: b.processes, byKind: kinds)
    }

    // MARK: Fixture pages (the bench's article and dashboard, same shape and timers)

    private func registerPerfRoutes() {
        fixtureServer.registerRoute("/perf/article") { request in
            let i = request.query.split(separator: "&").first { $0.hasPrefix("i=") }.map { String($0.dropFirst(2)) } ?? "0"
            let paragraph = (0..<12).map { "<p>Paragraph \($0) of story \(i). Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.</p>" }.joined()
            let items = (0..<60).map { "<li><a href='/perf/article?i=\($0)'>Story \($0)</a> <span>Related headline number \($0)</span></li>" }.joined()
            return .html("<!doctype html><html lang=en><head><meta charset=utf-8><title>Article \(i)</title><style>body{font:16px Georgia;max-width:720px;margin:0 auto}li{margin:4px 0}</style></head><body><h1>Story \(i)</h1>\(paragraph)<ul>\(items)</ul></body></html>")
        }
        fixtureServer.registerRoute("/perf/app") { request in
            let i = request.query.split(separator: "&").first { $0.hasPrefix("i=") }.map { String($0.dropFirst(2)) } ?? "0"
            return .html("""
                <!doctype html><html lang=en><head><meta charset=utf-8><title>App \(i)</title>
                <style>body{font:13px -apple-system;margin:0;display:grid;grid-template-columns:220px 1fr}nav{background:#f2f2f2;height:100vh;padding:12px}td,th{border-bottom:1px solid #eee;padding:4px 8px}</style></head>
                <body><nav><h3>Dashboard \(i)</h3><div id=clock></div><div id=live></div></nav>
                <main><table><tbody id=rows></tbody></table></main>
                <script>
                const rows=document.getElementById('rows');let seed=\(i)*9301+49297;const rnd=()=>(seed=(seed*9301+49297)%233280)/233280;
                const data=Array.from({length:400},(_,k)=>({k,name:'Item '+k,value:rnd()*1000}));
                const frag=document.createDocumentFragment();
                for(const d of data){const tr=document.createElement('tr');const c=(rnd()-0.5)*10;
                  tr.innerHTML=`<td>${d.k}</td><td>${d.name}</td><td>${d.value.toFixed(2)}</td><td>${c.toFixed(2)}%</td>`;frag.appendChild(tr);}
                rows.replaceChildren(frag);
                setInterval(()=>{document.getElementById('clock').textContent=new Date().toLocaleTimeString();},1000);
                let n=0;setInterval(()=>{document.getElementById('live').textContent='live '+(++n);},250);
                </script></body></html>
                """)
        }
    }

    // MARK: The idle probe

    private var windowSeconds: Double {
        Double(ProcessInfo.processInfo.environment["AERE_PERF_WINDOW"] ?? "") ?? 15
    }

    /// Opens `count` tabs in the bench's 2:1 article / dashboard mix (the last one `frontIsDashboard` or not, selected),
    /// settles, measures `windowSeconds`, prints the line and returns the window.
    @discardableResult
    private func idleProbe(tabs count: Int, frontIsDashboard: Bool, settle: TimeInterval = 20,
                           matchRefreshRate: Bool = true, visitEach: Bool = true,
                           laterWindows: [TimeInterval] = [], line label: String) async throws -> Window {
        // (Test speed) The sleeps in the probes are kept: opening pace, settle time and the measuring windows are the
        // measurement itself (opt-in, AERE_PERF_LONG).
        registerPerfRoutes()
        AereSettings.shared.setMatchDisplayRefreshRate(matchRefreshRate)
        defer { AereSettings.shared.setMatchDisplayRefreshRate(true) }
        let browser = try browser
        var paths: [String] = []
        for k in 0..<(count - 1) { paths.append(k % 3 == 2 ? "/perf/app" : "/perf/article") }
        paths.append(frontIsDashboard ? "/perf/app" : "/perf/article")
        var opened: [WebKitTab] = []
        for (k, path) in paths.enumerated() {
            // The bench's way (`open -a <app> <url> --args --external-links-as-tabs`, one URL at a time): every new tab is
            // selected, so each page is shown for a moment and then hidden by the next one. `visitEach: false` keeps the
            // earlier probe's behaviour (background tabs that never entered the window).
            let tab = browser.openTab(url: fixtureURL("\(path)?i=\(k)"), inBackground: !visitEach && k < count - 1)
            opened.append(try XCTUnwrap(tab as? WebKitTab))
            try await Task.sleep(for: .milliseconds(visitEach ? 600 : (k % 10 == 9 ? 300 : 0)))
        }
        let loaded = await waitUntil(timeout: 20 + Double(count) / 2) { opened.allSatisfy { !$0.state.isLoading } }
        XCTAssertTrue(loaded, "\(count) tabs loaded")
        browser.selectTab(id: try XCTUnwrap(opened.last).id)
        try await Task.sleep(for: .seconds(settle))

        let frontPID = pid_t((try? XCTUnwrap(opened.last?.webView?.value(forKey: "_webProcessIdentifier") as? Int32)) ?? 0)
        print("PERF-METRIC display: maxFramesPerSecond=\(NSScreen.main?.maximumFramesPerSecond ?? 0)")
        var first: Window?
        for (index, wait) in ([0] + laterWindows).enumerated() {
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let seconds = windowSeconds
            let before = Self.sampleTotals(frontWebContent: frontPID)
            let start = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .seconds(seconds))
            let after = Self.sampleTotals(frontWebContent: frontPID)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            let result = Self.window(from: before, to: after, seconds: elapsed)
            let kinds = result.byKind.keys.sorted().map { name -> String in
                let value = result.byKind[name]!
                return String(format: "%@[%d]=%.2f%%/%.0fw/%.1fmW", name, value.processes, value.cpuPercent, value.wakeups, value.energyMw)
            }.joined(separator: " ")
            print(String(format: "PERF-METRIC %@: tabs=%d front=%@ visitEach=%@ window=%d matchRefresh=%@ seconds=%.1f cpuPercent=%.2f idleWakeupsPerSec=%.0f interruptWakeupsPerSec=%.0f energyMw=%.1f processes=%d | %@",
                         label, count, frontIsDashboard ? "dashboard" : "article", visitEach ? "yes" : "no", index,
                         matchRefreshRate ? "on" : "off", elapsed, result.cpuPercent,
                         result.idleWakeupsPerSecond, result.interruptWakeupsPerSecond, result.energyMilliwatts, result.processes, kinds))
            if first == nil { first = result }
        }
        return first!
    }

    private var isLong: Bool { ProcessInfo.processInfo.environment["AERE_PERF_LONG"] == "1" }

    func testIdle10TabsDashboardInFront() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        let result = try await idleProbe(tabs: 10, frontIsDashboard: true, line: "idle10")
        XCTAssertGreaterThan(result.processes, 1, "The page processes are counted")
        XCTAssertLessThan(result.cpuPercent, 400, "A budget that only catches a runaway")
    }

    func testIdle10TabsArticleInFront() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        let result = try await idleProbe(tabs: 10, frontIsDashboard: false, line: "idle10")
        XCTAssertLessThan(result.cpuPercent, 400)
    }

    /// What "Match the display's refresh rate" (the 120 Hz setting, default on) costs at idle, for the bench's two page kinds.
    func testIdle10TabsRefreshRateOffDashboardInFront() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        try await idleProbe(tabs: 10, frontIsDashboard: true, matchRefreshRate: false, line: "idle10")
    }

    func testIdle10TabsRefreshRateOffArticleInFront() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        try await idleProbe(tabs: 10, frontIsDashboard: false, matchRefreshRate: false, line: "idle10")
    }

    /// The earlier probe: background tabs that never entered the window (they do not reproduce the bench's growth).
    func testIdle30TabsNeverVisitedDashboardInFront() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        try await idleProbe(tabs: 30, frontIsDashboard: true, visitEach: false, line: "idle30never")
    }

    func testIdle30TabsDashboardInFront() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        let result = try await idleProbe(tabs: 30, frontIsDashboard: true, line: "idle30")
        XCTAssertLessThan(result.cpuPercent, 400)
    }

    /// The bench's 60 / 100 steps: which page is in front changes the idle cost a lot (see the doc): at 60 the bench's
    /// last tab is an article, at 100 a dashboard.
    func testIdle60And100TabsLongRun() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        try await idleProbe(tabs: 60, frontIsDashboard: false, settle: 20, laterWindows: [90], line: "idle60")
    }

    func testIdle100TabsLongRun() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        try await idleProbe(tabs: 100, frontIsDashboard: true, settle: 20, laterWindows: [90], line: "idle100")
    }

    func testIdle100TabsArticleFrontLongRun() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        try await idleProbe(tabs: 100, frontIsDashboard: false, settle: 20, laterWindows: [90], line: "idle100")
    }

    // MARK: AI off = zero work

    private final class Counter: @unchecked Sendable {
        var engines = 0
        var powers = 0
    }

    private func makeLazyService(_ counter: Counter) -> (AIService, FakeAIEngine) {
        let fake = FakeAIEngine()
        let service = AIService(engineFactory: { counter.engines += 1; return fake },
                                powerFactory: { counter.powers += 1; return SimulatedAIPowerSource(AIPowerSnapshot()) },
                                isTesting: true, lazily: true)
        return (service, fake)
    }

    /// The real app's path (lazy): with the master switch off nothing is built, whatever asks about status or refusals;
    /// switching it on builds the engine, the power source and the watcher once; behaviour is then the eager one.
    func testAIServiceBuildsNothingUntilTheSwitchIsOn() async throws {
        AereSettings.shared.setAIEnabled(false)
        let counter = Counter()
        let (service, fake) = makeLazyService(counter)
        defer { service.shutDown() }
        XCTAssertFalse(service.isActive)
        XCTAssertEqual(service.status, .unavailable(.turnedOff))
        for feature in AIFeature.allCases {
            XCTAssertEqual(service.refusal(for: feature, isIncognito: false), .unavailable(.turnedOff))
        }
        XCTAssertEqual(counter.engines, 0, "No engine (no FoundationModels load) while AI is off")
        XCTAssertEqual(counter.powers, 0, "No power source (no IOKit run-loop source) while AI is off")
        XCTAssertFalse(service.isActive)

        AereSettings.shared.setAIEnabled(true)
        XCTAssertTrue(service.isActive, "Switching AI on builds the service's parts")
        XCTAssertEqual(counter.engines, 1)
        XCTAssertEqual(counter.powers, 1)
        XCTAssertEqual(service.status, fake.availability)
        _ = service.status; _ = service.modelAvailability; _ = service.powerSnapshot
        XCTAssertEqual(counter.engines, 1, "Built once")
        XCTAssertEqual(counter.powers, 1)

        // The watcher is live: an availability change reaches the service.
        fake.availability = .unavailable(.appleIntelligenceOff)
        let seen = await waitUntilAsync { service.modelAvailability == .unavailable(.appleIntelligenceOff) }
        XCTAssertTrue(seen, "Availability updates arrive after activation")
        AereSettings.shared.setAIEnabled(false)
    }

    /// Something that really needs the model (Settings ▸ AI's availability, a token count) builds it even with the
    /// switch off; a service started with the switch already on builds at once.
    func testAIServiceBuildsOnDemandAndWhenAlreadyOn() async throws {
        AereSettings.shared.setAIEnabled(false)
        let counter = Counter()
        let (service, _) = makeLazyService(counter)
        defer { service.shutDown() }
        _ = service.modelAvailability
        XCTAssertEqual(counter.engines, 1)
        XCTAssertEqual(counter.powers, 1)

        AereSettings.shared.setAIEnabled(true)
        defer { AereSettings.shared.setAIEnabled(false) }
        let counter2 = Counter()
        let (service2, _) = makeLazyService(counter2)
        defer { service2.shutDown() }
        XCTAssertTrue(service2.isActive)
        XCTAssertEqual(counter2.engines, 1)
    }

    /// `AIService.make` (the launch path) is lazy outside tests: forced here with the fake engine; and the history index
    /// is never built by page loads while AI (or the history-by-meaning switch) is off.
    func testLaunchPathStaysLazyAndPageLoadsDoNotBuildTheHistoryIndex() async throws {
        AereSettings.shared.setAIEnabled(false)
        let lazy = AIService.make(for: AereLaunchOptions.current, lazily: true)
        defer { lazy.shutDown() }
        XCTAssertFalse(lazy.isActive)
        XCTAssertEqual(lazy.status, .unavailable(.turnedOff))
        XCTAssertFalse(lazy.isActive)
        XCTAssertTrue(ai.isActive, "Under the test host the service is eager (tests script the fake at once)")

        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertFalse(workspace.historyIndexIsBuilt)
        _ = try await openTabAndWait(fixtureURL("/page-a?title=NoIndex"))
        XCTAssertFalse(workspace.historyIndexIsBuilt, "A page load with AI off doesn't build the history index")
    }

    /// What the real app used to do at launch whether or not AI was on, on the main thread: build Apple's engine, read
    /// the model's availability (the first read asks the system), arm the availability watcher and start the IOKit power
    /// source. Printed, not judged: this is the cost the lazy service removes while AI is off. (The real engine is only
    /// constructed and asked for its availability here; no request is ever made.)
    func testEagerAIStartupCostThatLazyServiceRemoves() async throws {
        let start = DispatchTime.now().uptimeNanoseconds
        func ms(_ from: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - from) / 1e6 }
        let engine = AppleFoundationEngine()
        let tEngine = ms(start)
        let availability = engine.availability
        let tAvailability = ms(start)
        let updates = engine.availabilityUpdates()
        let watcher = Task { for await _ in updates { } }
        let tWatcher = ms(start)
        let power = SystemAIPowerSource()
        power.start()
        _ = power.snapshot
        let tPower = ms(start)
        power.stop()
        watcher.cancel()
        print(String(format: "PERF-METRIC ai-eager-startup: engineInitMs=%.2f cumAfterAvailabilityMs=%.2f cumAfterWatcherMs=%.2f cumAfterPowerMs=%.2f availability=%@",
                     tEngine, tAvailability, tWatcher, tPower, "\(availability)"))
    }

    /// How often a hidden dashboard's 250 ms timer really fires (the page counts its ticks in `n`), for tabs that were
    /// shown once and then hidden by the next one (the bench's way) and, as a control, for ones never shown.
    func testHiddenDashboardTimerRate() async throws {
        try XCTSkipUnless(isLong, "Set TEST_RUNNER_AERE_PERF_LONG=1")
        // (Test speed) Kept: the opening pace and the 20 / 40 s windows are the measurement (opt-in).
        registerPerfRoutes()
        let browser = try browser
        var dashboards: [(tab: WebKitTab, visited: Bool)] = []
        var all: [WebKitTab] = []
        for k in 0..<30 {
            let isApp = k % 3 == 2
            let visited = k < 20
            let tab = browser.openTab(url: fixtureURL("\(isApp ? "/perf/app" : "/perf/article")?i=\(k)"), inBackground: !visited && k < 29)
            let web = try XCTUnwrap(tab as? WebKitTab)
            all.append(web)
            if isApp && k != 29 { dashboards.append((web, visited)) }
            try await Task.sleep(for: .milliseconds(600))
        }
        _ = await waitUntil(timeout: 30) { all.allSatisfy { !$0.state.isLoading } }
        browser.selectTab(id: try XCTUnwrap(all.last).id)
        func counts() async throws -> [Double] {
            var out: [Double] = []
            for d in dashboards { out.append(((try await js("n", in: d.tab)) as? Double) ?? -1) }
            return out
        }
        for (round, wait) in [20.0, 20.0, 40.0].enumerated() {
            try await Task.sleep(for: .seconds(wait))
            let a = try await counts(); let t0 = Date()
            try await Task.sleep(for: .seconds(20))
            let b = try await counts(); let dt = Date().timeIntervalSince(t0)
            for visited in [true, false] {
                let rates = dashboards.indices.filter { dashboards[$0].visited == visited }.map { (b[$0] - a[$0]) / dt }
                let mean = rates.reduce(0, +) / Double(max(1, rates.count))
                print(String(format: "PERF-METRIC hidden-timer: round=%d visited=%@ dashboards=%d ticksPerSecond(250ms timer, unthrottled=4)=%.2f", round, visited ? "yes" : "no", rates.count, mean))
            }
        }
    }

    // MARK: QA: lazy AI service, adversarial

    override func tearDownWithError() throws {
        AIService.lazyOverride = nil
        resetLinksAIHooks()
        AereSettings.shared.setAIEnabled(false)
        try super.tearDownWithError()
    }

    private final class RecordingPower: AIPowerSource, @unchecked Sendable {
        var snapshot = AIPowerSnapshot()
        var onChange: (() -> Void)?
        var starts = 0
        var stops = 0
        func start() { starts += 1 }
        func stop() { stops += 1 }
    }

    private final class WatchCounter: @unchecked Sendable {
        var engines = 0
        var powers = 0
        var fake = FakeAIEngine()
        var power = RecordingPower()
    }

    private func makeWatched(_ c: WatchCounter) -> AIService {
        AIService(engineFactory: { c.engines += 1; return c.fake }, powerFactory: { c.powers += 1; return c.power },
                  isTesting: true, lazily: true)
    }

    /// Switch toggled on and off many times: the parts are built once, the power source started once, and `status` is
    /// right every time.
    func testRapidToggleBuildsOnceAndStatusIsRightEachTime() async throws {
        AereSettings.shared.setAIEnabled(false)
        let c = WatchCounter()
        let service = makeWatched(c)
        defer { service.shutDown() }
        for i in 0..<60 {
            let on = i % 2 == 0
            AereSettings.shared.setAIEnabled(on)
            XCTAssertEqual(service.status, on ? .available : .unavailable(.turnedOff), "round \(i)")
            XCTAssertEqual(service.refusal(for: .summarise, isIncognito: false), on ? nil : .unavailable(.turnedOff))
        }
        XCTAssertEqual(c.engines, 1)
        XCTAssertEqual(c.powers, 1)
        XCTAssertEqual(c.power.starts, 1, "The power source starts once")
        XCTAssertEqual(c.power.stops, 0)
    }

    func testShutDownBeforeActivationLeavesNothingRunning() async throws {
        AereSettings.shared.setAIEnabled(false)
        let c = WatchCounter()
        let service = makeWatched(c)
        service.shutDown()
        XCTAssertFalse(service.isActive)
        // The switch changes after shutdown: its observer is gone, so nothing is built.
        AereSettings.shared.setAIEnabled(true)
        XCTAssertFalse(service.isActive)
        XCTAssertEqual(c.engines, 0)
        XCTAssertEqual(c.power.starts, 0)
        // A caller that still asks (status needs the engine) gets an answer, but nothing is started that nothing could stop.
        _ = service.status
        XCTAssertEqual(c.power.starts, 0, "A shut-down service never starts the power source")
        c.fake.availability = .unavailable(.modelNotReady)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.status, .available, "No watcher runs after shutDown")
        AereSettings.shared.setAIEnabled(false)
    }

    func testShutDownAfterActivationStopsPowerAndWatcher() async throws {
        AereSettings.shared.setAIEnabled(true)
        let c = WatchCounter()
        let service = makeWatched(c)
        XCTAssertTrue(service.isActive)
        XCTAssertEqual(c.power.starts, 1)
        c.fake.availability = .unavailable(.modelNotReady)
        let seen = await waitUntilAsync { service.status == .unavailable(.modelNotReady) }
        XCTAssertTrue(seen, "The watcher runs while active")
        service.shutDown()
        XCTAssertEqual(c.power.stops, 1)
        c.fake.availability = .available
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(service.status, .unavailable(.modelNotReady), "The watcher is cancelled by shutDown")
        service.shutDown()  // twice is harmless
    }

    /// Every kind of request arriving while the switch is off is refused as before and builds nothing.
    func testRequestsWhileOffAreRefusedWithoutBuilding() async throws {
        AereSettings.shared.setAIEnabled(false)
        let c = WatchCounter()
        let service = makeWatched(c)
        defer { service.shutDown() }
        for feature in AIFeature.allCases {
            let request = aiRequest(feature: feature)
            let failure = await aiFailure { _ = try await service.respond(request) }
            XCTAssertEqual(failure, .unavailable(.turnedOff), "\(feature)")
            let streamed = await aiFailure { for try await _ in service.stream(request) {} }
            XCTAssertEqual(streamed, .unavailable(.turnedOff), "\(feature) (stream)")
            // The incognito rule still comes first.
            XCTAssertNotNil(service.refusal(for: feature, isIncognito: true))
        }
        XCTAssertEqual(c.engines, 0, "Refusals while off don't build the engine")
        XCTAssertEqual(c.powers, 0)
        XCTAssertFalse(service.isActive)
        // A feature switched off with the master on is refused as .featureOff, after building (it needs no model).
        AereSettings.shared.setAIEnabled(true)
        AereSettings.shared.setAIFeature(.summarise, false)
        XCTAssertEqual(service.refusal(for: .summarise, isIncognito: false), .unavailable(.featureOff))
        AereSettings.shared.setAIFeature(.summarise, true)
        let text = try await service.respond(aiRequest())
        XCTAssertFalse(text.isEmpty)
        XCTAssertEqual(c.engines, 1)
    }

    /// The real app's path end to end: a relaunched session with a lazy service, a window open, AI turned on later.
    func testTurningAIOnWithAWindowOpenMakesFeaturesUsable() async throws {
        AIService.lazyOverride = true
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertFalse(ai.isActive, "A lazy session builds nothing with AI off")
        AereSettings.shared.setSelectedSettingsTab("ai")
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size(for: "ai")))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        func status() -> String? { driver.findView(identifier: "aere.settings.ai.status", in: window)?.accessibilityHelp() as? String }
        func buttonShown() -> Bool { driver.findView(identifier: "aere.settings.ai.openSystemSettings", in: window).map { !$0.isHidden } ?? false }
        XCTAssertEqual(status(), "turnedOff")
        XCTAssertFalse(buttonShown())
        XCTAssertFalse(ai.isActive, "Settings > AI with the switch off doesn't ask the model")

        _ = try await openTabAndWait(fixtureURL("/page-a?title=Open%20Window"))
        XCTAssertFalse(ai.isActive, "Loading pages doesn't wake it")
        XCTAssertEqual(ai.refusal(for: .summarise, isIncognito: false), .unavailable(.turnedOff))

        AereSettings.shared.setAIEnabled(true)
        XCTAssertTrue(ai.isActive)
        window.layoutIfNeeded()
        let cases: [(AIAvailability, String, Bool)] = [
            (.available, "available", false),
            (.unavailable(.appleIntelligenceOff), "appleIntelligenceOff", true),
            (.unavailable(.modelNotReady), "modelNotReady", false),
            (.unavailable(.deviceNotEligible), "deviceNotEligible", false),
        ]
        for (availability, code, showsButton) in cases {
            fakeAI.availability = availability
            let updated = await waitUntilAsync { self.ai.modelAvailability == availability }
            XCTAssertTrue(updated, code)
            window.layoutIfNeeded()
            XCTAssertEqual(status(), code)
            XCTAssertEqual(buttonShown(), showsButton, code)
            if case .unavailable(let reason) = availability {
                XCTAssertEqual(ai.refusal(for: .summarise, isIncognito: false), .unavailable(reason))
            } else {
                XCTAssertNil(ai.refusal(for: .summarise, isIncognito: false))
            }
        }
        fakeAI.availability = .available
        _ = await waitUntilAsync { self.ai.status == .available }
        let text = try await ai.respond(aiRequest())
        XCTAssertEqual(text, "Fake summary answer.")
        // Off again: the button hides and status reads Off, the service stays built (and quiet).
        fakeAI.availability = .unavailable(.appleIntelligenceOff)
        _ = await waitUntilAsync { self.ai.modelAvailability == .unavailable(.appleIntelligenceOff) }
        AereSettings.shared.setAIEnabled(false)
        window.layoutIfNeeded()
        XCTAssertEqual(status(), "turnedOff")
        XCTAssertFalse(buttonShown())
    }

    /// Tidy Tabs on a lazy session: refused while off (no build), then works once AI is on, with history search off.
    func testTidyTabsOnLazySessionAndHistorySearchOff() async throws {
        AIService.lazyOverride = true
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        try addTodayTabs()
        let refused = try await runTidy()
        XCTAssertEqual(refused, .refused("unavailable.turnedOff"))
        XCTAssertFalse(ai.isActive, "A refused Group Tabs doesn't build the model")
        enableAI(features: [.historySearch: false])
        let result = try await runTidy()
        guard case .applied = result else { return XCTFail("\(result)") }
    }

    /// History search switched on AFTER pages were visited: later visits and title changes are indexed, earlier pages
    /// arrive through the backfill; switched off again nothing new is indexed; incognito never builds an index.
    func testHistorySearchTurnedOnLaterAndOffAgain() async throws {
        AIService.lazyOverride = true
        let embedder = FakePageEmbedder()
        HistoryVectorIndex.embedderOverride = embedder
        HistoryVectorIndex.dwellOverride = 0.2
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let store = try XCTUnwrap(AereAppController.shared.store)
        _ = try browser.currentSpace.profileID
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        _ = try await openTabAndWait(fixtureURL("/page-a?title=Early%20One"))
        _ = try await openTabAndWait(fixtureURL("/page-a?title=Early%20Two"))
        XCTAssertFalse(workspace.historyIndexIsBuilt)
        XCTAssertFalse(ai.isActive)
        var count = await store.pageVectorCount()
        XCTAssertEqual(count, 0)

        enableAI(features: [.historySearch: true, .historyPageText: true])
        let late = try await openTabAndWait(fixtureURL("/page-a?title=Late%20Three"))
        XCTAssertTrue(workspace.historyIndexIsBuilt, "The first visit with history search on builds the index")
        let index = try XCTUnwrap(workspace.historyIndex)
        var ok = await waitUntilAsync(timeout: 8) { await store.pageVectorCount() >= 3 }
        XCTAssertTrue(ok, "Late visit and (through the backfill) the earlier pages are indexed")
        XCTAssertTrue(embedder.embeddedTexts.contains { $0.contains("Early One") })
        XCTAssertTrue(embedder.embeddedTexts.contains { $0.contains("Late Three") })
        // A title change is indexed.
        _ = try await js("document.title = 'Retitled Late'; 0", in: late)
        ok = await waitUntil(timeout: 8) { embedder.embeddedTexts.contains { $0.contains("Retitled Late") } }
        XCTAssertTrue(ok, "Title changes reach the index")
        // The dwell wait runs for the page on screen.
        XCTAssertGreaterThanOrEqual(index.dwellScheduledCount, 1)

        // Off again: nothing new is indexed and no dwell wait starts.
        AereSettings.shared.setAIFeature(.historySearch, false)
        try await Task.sleep(for: .milliseconds(300))
        let dwells = index.dwellScheduledCount
        let embedded = embedder.embeddedTexts.count
        count = await store.pageVectorCount()
        let off = try await openTabAndWait(fixtureURL("/page-a?title=After%20Off"))
        _ = try await js("document.title = 'Retitled After Off'; 0", in: off)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(index.dwellScheduledCount, dwells, "No dwell waits while history search is off")
        XCTAssertEqual(embedder.embeddedTexts.count, embedded)
        let after = await store.pageVectorCount()
        XCTAssertEqual(after, count)
        XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("After Off") })

        // Incognito never builds one, even with everything on.
        AereSettings.shared.setAIFeature(.historySearch, true)
        let incognito = AereAppController.shared.openIncognitoWindow()
        XCTAssertNil(incognito.workspace.historyIndex)
        XCTAssertFalse(incognito.workspace.historyIndexIsBuilt)
        let tab = incognito.openTab(url: fixtureURL("/page-a?title=Secret%20Later"))
        _ = await waitUntil { !tab.state.isLoading && tab.state.url != nil }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("Secret Later") })
    }

    // MARK: Sidebar inserts (round 3)

    private func ms(_ since: CFAbsoluteTime) -> Int { Int((CFAbsoluteTimeGetCurrent() - since) * 1000) }

    /// Fills one Space with `batches` x `size` new items through the real Workspace, store and an open window (sidebar
    /// shown), returning the per-batch milliseconds. `batched` tells the windows once per batch (`performBatch`).
    private func fillBatches(_ label: String, batches: Int = 5, size: Int = 100, batched: Bool,
                             make: (Workspace, Space, Int) throws -> Void) throws -> [Int] {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let workspace = try workspace
        let space = try browser.currentSpace
        let rowsBefore = workspace.itemRowsSaved
        var perBatch: [Int] = []
        for batch in 0..<batches {
            let started = CFAbsoluteTimeGetCurrent()
            if batched {
                try workspace.performBatch { for index in 0..<size { try make(workspace, space, batch * size + index) } }
            } else {
                for index in 0..<size { try make(workspace, space, batch * size + index) }
            }
            perBatch.append(ms(started))
        }
        let total = batches * size
        let store = try XCTUnwrap(AereAppController.shared.store)
        let drainStart = CFAbsoluteTimeGetCurrent()
        store.flush()
        let written = workspace.itemRowsSaved - rowsBefore
        print("PERF-METRIC insert \(label) \(batched ? "batched" : "one by one"): per \(size)-batch ms \(perBatch), "
              + "rows written \(written) for \(total) inserts, store drain \(ms(drainStart)) ms")
        XCTAssertEqual(workspace.todayItems(in: space).count, total)
        return perBatch
    }

    private func assertFlat(_ times: [Int], _ label: String) {
        guard let first = times.first, let last = times.last else { return }
        XCTAssertLessThan(last, max(3 * first, first + 400), "\(label): the last batch costs about what the first did \(times)")
    }

    func testEaselInsertsDoNotGrowWithTheListAndWriteOneRowEach() async throws {
        let times = try fillBatches("easels", batched: true) { workspace, space, _ in _ = workspace.newEasel(in: space) }
        assertFlat(times, "easels")
        let workspace = try workspace
        XCTAssertLessThanOrEqual(workspace.itemRowsSaved, 520, "A top insert writes its own row, not every row of Today")
    }

    func testNoteInsertsDoNotGrowWithTheList() async throws {
        let times = try fillBatches("notes", batched: true) { workspace, space, _ in _ = workspace.newNote(in: space) }
        assertFlat(times, "notes")
    }

    func testTabInsertsDoNotGrowWithTheList() async throws {
        let times = try fillBatches("tabs", batched: true) { workspace, space, index in
            _ = workspace.openTab(url: URL(string: "https://aere.test/t\(index)"), in: space, load: false)
        }
        assertFlat(times, "tabs")
    }

    /// What one-by-one inserts cost (a window rebuilds its sidebar per change: ~10 us per row): printed, with a loose
    /// bound only on the number of rows written.
    func testEaselInsertsOneByOneWriteOneRowEach() async throws {
        let times = try fillBatches("easels", batched: false) { workspace, space, _ in _ = workspace.newEasel(in: space) }
        XCTAssertEqual(times.count, 5)
        let workspace = try workspace
        XCTAssertLessThanOrEqual(workspace.itemRowsSaved, 520)
    }

    /// 2,000 top inserts then closing the store: the drain used to take tens of seconds (every insert wrote every row).
    func testTwoThousandInsertsDrainQuicklyOnClose() async throws {
        relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let workspace = try workspace
        let space = try browser.currentSpace
        let started = CFAbsoluteTimeGetCurrent()
        workspace.performBatch { for _ in 0..<2_000 { _ = workspace.newEasel(in: space) } }
        let inserted = ms(started)
        let store = try XCTUnwrap(AereAppController.shared.store)
        let closeStart = CFAbsoluteTimeGetCurrent()
        store.close()
        let closeMs = ms(closeStart)
        print("PERF-METRIC insert 2000 easels: \(inserted) ms, store.close() drain \(closeMs) ms, rows written \(workspace.itemRowsSaved)")
        XCTAssertLessThan(closeMs, 3_000, "Closing the store after 2,000 inserts is quick")
    }

    // MARK: Order survives everything (same outline as before the change, same after a relaunch)

    private struct Labels {
        var byID: [UUID: String] = [:]
        func label(_ item: SidebarItem) -> String { byID[item.id] ?? "?\(item.kind.rawValue)" }
    }

    private func outline(_ workspace: Workspace, _ space: Space, _ labels: Labels) -> [String] {
        var lines: [String] = []
        lines.append("fav: " + workspace.favorites(for: space.profileID).map(labels.label).joined(separator: " "))
        lines.append("pinned: " + workspace.pinnedTree(in: space, visibleOnly: false)
            .map { String(repeating: ">", count: $0.depth) + labels.label($0.item) }.joined(separator: " "))
        lines.append("today: " + workspace.todayTree(in: space, visibleOnly: false)
            .map { String(repeating: ">", count: $0.depth) + labels.label($0.item) }.joined(separator: " "))
        return lines
    }

    func testOrderIsTheSameAfterEveryKindOfChangeAndARelaunch() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var ws = try workspace
        var space = try browser.currentSpace
        var labels = Labels()
        func tab(_ name: String, after opener: String? = nil) -> SidebarItem {
            let openerID = opener.flatMap { name in labels.byID.first { $0.value == name }?.key }
            let item = ws.openTab(url: URL(string: "https://aere.test/\(name)"), in: space, after: openerID, load: false)
            labels.byID[item.id] = name
            return item
        }
        func id(_ name: String) -> UUID { labels.byID.first { $0.value == name }!.key }
        func easel(_ name: String) { let item = ws.newEasel(in: space); labels.byID[item.id] = name; try? ws.renameEasel(item.id, to: name) }
        func note(_ name: String) { if let item = ws.newNote(in: space) { labels.byID[item.id] = name } }
        var dropResults: [String] = []
        func drop(_ name: String, _ target: SidebarDropTarget) {
            dropResults.append("\(name) \(target): \(ws.drop(id(name), on: target, in: space))")
        }

        for index in 0..<20 { _ = tab("t\(index)") }
        for index in 0..<5 { easel("e\(index)"); note("n\(index)") }
        // Openers: after a middle row (no room under it), after the top row, after the last row, repeatedly.
        _ = tab("o0", after: "t5"); _ = tab("o1", after: "t5"); _ = tab("o2", after: "t0"); _ = tab("o3", after: "t19")
        _ = tab("o4", after: "o2")
        // Pin, favorites, folders.
        ws.pin(id("t1")); ws.pin(id("t2")); ws.pin(id("e1"))
        ws.unpin(id("t1"))
        ws.addToFavorites(id("t3")); ws.addToFavorites(id("t4")); ws.removeFromFavorites(id("t3"), to: space)
        let pinnedFolder = ws.newFolder(in: space, containing: id("t2"), name: "PF"); labels.byID[pinnedFolder.id] = "PF"
        let todayFolder = ws.newTodayFolder(in: space, containing: id("t7"), name: "TF"); labels.byID[todayFolder.id] = "TF"
        let todayFolder2 = ws.newTodayFolder(in: space, name: "TG"); labels.byID[todayFolder2.id] = "TG"
        // Drag and drop.
        drop("t9", .before(id("t12"))); drop("e2", .after(id("t4"))); drop("t10", .intoFolder(todayFolder.id, index: 0))
        drop("t11", .intoFolder(todayFolder.id, index: nil)); drop("n1", .section(.pinned, index: 0))
        drop("t13", .section(.pinned, index: nil)); drop("t14", .intoFolder(pinnedFolder.id, index: 1))
        drop("o3", .section(.today, index: 2)); drop("t7", .section(.today, index: nil)); drop("n2", .after(id("t16")))
        // Closes, archive + restore, reopen from the closed-items stack.
        ws.closeItem(id("t15")); ws.closeItem(id("t0")); ws.closeItem(id("e0"))
        ws.archive(id("e3")); ws.archive(id("t17")); ws.archive(id("n3"))
        _ = await ws.restoreArchived(id("e3"), into: space)
        _ = await ws.restoreArchived(id("t17"), into: space)
        _ = await ws.restoreArchived(id("n3"), into: space)
        let browser = try browser
        browser.closeTab(id: id("t18")); browser.closeTab(id: id("t8"))
        browser.reopenClosedTab(); await browser.waitForReopens()
        for index in 0..<4 { _ = tab("late\(index)") }
        _ = tab("late-after", after: "late1")
        // The reopened tab came back under a new id: label whatever has no label by its address.
        for item in ws.items.values where labels.byID[item.id] == nil && item.kind == .tab {
            labels.byID[item.id] = "r:" + (item.url?.lastPathComponent ?? "?")
        }
        let before = outline(ws, space, labels)
        for line in before { print("PERF-METRIC insert outline \(line)") }
        print("PERF-METRIC insert outline drops \(dropResults)")
        let storeRows = try XCTUnwrap(AereAppController.shared.store)
        storeRows.flush()

        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ws = try workspace
        space = try self.browser.currentSpace
        XCTAssertEqual(outline(ws, space, labels), before, "Every container comes back in the same order")
    }

    // MARK: Capture pruning (round 3)

    private func makeCaptureRoot() -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aere-capture-prune-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    /// The caps as the old store applied them after every save: newest first (date, then id), a capture stays while it
    /// is inside both caps, the newest always stays.
    private func expectedKept(_ saved: [(id: UUID, date: Date, bytes: Int)], maxCount: Int, maxBytes: Int) -> [UUID] {
        let newestFirst = saved.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id.uuidString < $1.id.uuidString }
        var kept: [UUID] = [], bytes = 0
        for entry in newestFirst where kept.isEmpty || (kept.count < maxCount && bytes + entry.bytes <= maxBytes) {
            kept.append(entry.id)
            bytes += entry.bytes
        }
        return kept
    }

    private func saveCapture(_ store: CaptureStore, profile: UUID, index: Int, bytes: Int, dateOffset: Int? = nil,
                             into saved: inout [(id: UUID, date: Date, bytes: Int)]) {
        let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(dateOffset ?? index))
        let record = store.save(png: Data(repeating: 7, count: bytes), profileID: profile, sourceURL: nil, title: "C\(index)",
                                pixelWidth: 1, pixelHeight: 1, kind: .region, date: date)
        saved.append((record.id, date, bytes))
    }

    func testCaptureSavesDoNotScanTheFolderEachTime() throws {
        let store = CaptureStore(root: makeCaptureRoot(), maxCount: 5_000, maxBytes: 500_000_000)
        let profile = UUID()
        var saved: [(id: UUID, date: Date, bytes: Int)] = []
        let started = CFAbsoluteTimeGetCurrent()
        for index in 0..<1_000 { saveCapture(store, profile: profile, index: index, bytes: 64, into: &saved) }
        store.drain()
        let spent = ms(started)
        print("PERF-METRIC insert 1000 capture saves under the caps: \(spent) ms")
        XCTAssertEqual(store.list(profileID: profile).count, 1_000)
        XCTAssertLessThan(spent, 6_000, "1,000 saves (it took 9.8 s when each one listed and decoded the whole folder)")
    }

    func testCaptureCapsPruneTheOldestExactlyAsBefore() throws {
        let profile = UUID(), other = UUID()
        // Count cap: 130 saves in date order keep the newest 50.
        let counted = CaptureStore(root: makeCaptureRoot(), maxCount: 50, maxBytes: 500_000_000)
        var saved: [(id: UUID, date: Date, bytes: Int)] = []
        var savedOther: [(id: UUID, date: Date, bytes: Int)] = []
        for index in 0..<130 { saveCapture(counted, profile: profile, index: index, bytes: 100, into: &saved) }
        for index in 0..<10 { saveCapture(counted, profile: other, index: index, bytes: 100, into: &savedOther) }
        counted.drain()
        XCTAssertEqual(Set(counted.list(profileID: profile).map(\.id)), Set(expectedKept(saved, maxCount: 50, maxBytes: .max)))
        XCTAssertEqual(counted.list(profileID: profile).count, 50)
        XCTAssertEqual(counted.list(profileID: other).count, 10, "Another profile's captures are not counted against it")
        // A capture with an older date than all kept ones goes at once when it is over the cap.
        saveCapture(counted, profile: profile, index: 999, bytes: 100, dateOffset: -5_000, into: &saved)
        counted.drain()
        XCTAssertEqual(Set(counted.list(profileID: profile).map(\.id)), Set(expectedKept(saved.filter { _ in true }, maxCount: 50, maxBytes: .max)))
        // The files of what went are gone too (no orphan pictures).
        let names = try FileManager.default.contentsOfDirectory(atPath: counted.folder(profileID: profile).path)
        XCTAssertEqual(names.filter { $0.hasSuffix(".png") }.count, 50)
        XCTAssertEqual(names.filter { $0.hasSuffix(".json") }.count, 50)

        // Byte cap: 1,000-byte pictures, room for 10 (the newest always stays, even over the cap).
        let heavy = CaptureStore(root: makeCaptureRoot(), maxCount: 500, maxBytes: 10_500)
        var heavySaved: [(id: UUID, date: Date, bytes: Int)] = []
        for index in 0..<35 { saveCapture(heavy, profile: profile, index: index, bytes: index % 7 == 0 ? 2_500 : 1_000, into: &heavySaved) }
        heavy.drain()
        XCTAssertEqual(heavy.list(profileID: profile).map(\.id), expectedKept(heavySaved, maxCount: 500, maxBytes: 10_500))
        let tiny = CaptureStore(root: makeCaptureRoot(), maxCount: 500, maxBytes: 10)
        var tinySaved: [(id: UUID, date: Date, bytes: Int)] = []
        for index in 0..<4 { saveCapture(tiny, profile: profile, index: index, bytes: 1_000, into: &tinySaved) }
        tiny.drain()
        XCTAssertEqual(tiny.list(profileID: profile).map(\.id), [tinySaved[3].id], "Only the newest stays when one picture is over the byte cap")
    }

    func testCapturePruneStillRightAfterOutsideDeletesAndStoreDeletes() throws {
        let profile = UUID()
        let store = CaptureStore(root: makeCaptureRoot(), maxCount: 10, maxBytes: 500_000_000)
        var saved: [(id: UUID, date: Date, bytes: Int)] = []
        for index in 0..<20 { saveCapture(store, profile: profile, index: index, bytes: 100, into: &saved) }
        store.drain()
        var kept = store.list(profileID: profile)
        XCTAssertEqual(kept.count, 10)
        // The model only knows what is still there (the first ten went through the cap).
        let remaining = Set(kept.map(\.id))
        saved.removeAll { !remaining.contains($0.id) }
        // Five are deleted behind the store's back (picture and sidecar), then three more are saved: 8 in all, none may go.
        for record in kept.prefix(5) {
            try FileManager.default.removeItem(at: store.fileURL(profileID: profile, id: record.id))
            try FileManager.default.removeItem(at: store.folder(profileID: profile).appendingPathComponent("\(record.id.uuidString).json"))
        }
        saved.removeAll { entry in kept.prefix(5).contains { $0.id == entry.id } }
        for index in 20..<23 { saveCapture(store, profile: profile, index: index, bytes: 100, into: &saved) }
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(expectedKept(saved, maxCount: 10, maxBytes: .max)))
        XCTAssertEqual(store.list(profileID: profile).count, 8, "Nothing was pruned: the outside deletes made room")
        // Deleting through the store, then saving past the cap, prunes the right ones.
        kept = store.list(profileID: profile)
        let stillThere = Set(kept.map(\.id))
        saved.removeAll { !stillThere.contains($0.id) }
        store.delete(profileID: profile, id: kept[0].id)
        saved.removeAll { $0.id == kept[0].id }
        for index in 23..<33 { saveCapture(store, profile: profile, index: index, bytes: 100, into: &saved) }
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(expectedKept(saved, maxCount: 10, maxBytes: .max)))
        // Lower caps apply at the next save.
        let afterTen = Set(store.list(profileID: profile).map(\.id))
        saved.removeAll { !afterTen.contains($0.id) }
        store.setLimits(maxCount: 4, maxBytes: 500_000_000)
        saveCapture(store, profile: profile, index: 40, bytes: 100, into: &saved)
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(expectedKept(saved, maxCount: 4, maxBytes: .max)))
        // A removed profile starts again from nothing.
        store.removeProfile(profile)
        var fresh: [(id: UUID, date: Date, bytes: Int)] = []
        for index in 0..<6 { saveCapture(store, profile: profile, index: index, bytes: 100, into: &fresh) }
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(expectedKept(fresh, maxCount: 4, maxBytes: .max)))
    }

    // MARK: QA round: sparse + dense orders, containers, batches, names, capture caps

    private func names(_ rows: [(item: SidebarItem, depth: Int)], _ byID: [UUID: String]) -> [String] {
        rows.map { String(repeating: ">", count: $0.depth) + (byID[$0.item.id] ?? "?\($0.item.kind.rawValue)") }
    }

    /// Mixes top inserts (negative orders), openers with and without room, drops to the middle, closes (gaps), pin /
    /// unpin, archive / restore, Easels, Notes and Today folders; every step is compared with a plain array model, and
    /// the final state again after two relaunches (the second one after more inserts on loaded negative orders).
    func testSparseAndDenseOrdersFollowAModelAcrossRelaunches() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var ws = try workspace
        var space = try browser.currentSpace
        var byID: [UUID: String] = [:]
        var model: [String] = []
        var pinnedModel: [String] = []
        func idOf(_ name: String) -> UUID { byID.first { $0.value == name }!.key }
        func check(_ step: String) {
            XCTAssertEqual(names(ws.todayTree(in: space, visibleOnly: false), byID), model, "today after \(step)")
            XCTAssertEqual(names(ws.pinnedTree(in: space, visibleOnly: false), byID), pinnedModel, "pinned after \(step)")
        }
        @discardableResult func tab(_ name: String, after opener: String? = nil) -> SidebarItem {
            let item = ws.openTab(url: URL(string: "https://aere.test/\(name)"), in: space, after: opener.map(idOf), load: false)
            byID[item.id] = name
            if let opener, let at = model.firstIndex(of: opener) { model.insert(name, at: at + 1) } else { model.insert(name, at: 0) }
            return item
        }
        func close(_ name: String) { ws.closeItem(idOf(name)); model.removeAll { $0 == name } }

        for index in 0..<8 { tab("a\(index)") }
        check("8 top inserts")
        tab("o1", after: "a3"); check("opener without room")
        tab("o2", after: "a3"); check("second opener at the same row")
        close("a5"); check("close in the middle")
        tab("o3", after: "a6"); check("opener into the gap")
        tab("o4", after: "o3"); check("opener where the gap is used up")
        close("a7"); close("a6"); tab("a8"); check("close the top rows then a top insert")
        // Drag and drop to the middle.
        XCTAssertTrue(ws.drop(idOf("a0"), on: .before(idOf("a4")), in: space))
        model.removeAll { $0 == "a0" }; model.insert("a0", at: model.firstIndex(of: "a4")!)
        XCTAssertTrue(ws.drop(idOf("a8"), on: .after(idOf("a1")), in: space))
        model.removeAll { $0 == "a8" }; model.insert("a8", at: model.firstIndex(of: "a1")! + 1)
        check("drops")
        // Pin / unpin round trip, archive / restore.
        ws.pin(idOf("a2")); model.removeAll { $0 == "a2" }; pinnedModel.append("a2"); check("pin")
        ws.pin(idOf("o2")); model.removeAll { $0 == "o2" }; pinnedModel.append("o2"); check("pin two")
        ws.unpin(idOf("a2")); pinnedModel.removeAll { $0 == "a2" }; model.insert("a2", at: 0); check("unpin goes to the top")
        ws.archive(idOf("a4")); model.removeAll { $0 == "a4" }; check("archive")
        let restored = await ws.restoreArchived(idOf("a4"), into: space)
        XCTAssertNotNil(restored); model.insert("a4", at: 0); check("restore goes to the top")
        // Easel, Note, Today folder (takes the row's place), emptied folder.
        let easel = ws.newEasel(in: space); byID[easel.id] = "E"; model.insert("E", at: 0)
        let note = try XCTUnwrap(ws.newNote(in: space)); byID[note.id] = "N"; model.insert("N", at: 0)
        check("easel and note")
        let folder = ws.newTodayFolder(in: space, containing: idOf("a1"), name: "F"); byID[folder.id] = "F"
        let at = model.firstIndex(of: "a1")!; model[at] = "F"; model.insert(">a1", at: at + 1)
        check("today folder around a1")
        tab("kid", after: "a1")  // an opener inside the folder joins it
        model.removeAll { $0 == "kid" }; model.insert(">kid", at: model.firstIndex(of: ">a1")! + 1)
        check("opener inside a folder")
        ws.closeItem(idOf("kid")); ws.closeItem(idOf("a1")); model.removeAll { $0 == ">kid" || $0 == ">a1" || $0 == "F" }
        check("folder emptied by closing its tabs")
        ws.performBatch { for index in 0..<5 { tab("b\(index)") } }; check("batched top inserts")
        try XCTUnwrap(AereAppController.shared.store).flush()

        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ws = try workspace; space = try browser.currentSpace
        check("relaunch 1")
        // More on top of loaded (negative) orders.
        tab("c0"); tab("c1", after: "b2"); close("b3"); tab("c2", after: "b4"); tab("c3")
        check("inserts after a relaunch")
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ws = try workspace; space = try browser.currentSpace
        check("relaunch 2")
    }

    /// Items moved between Spaces, profiles, favorites, pinned and Today (with a folder and its children) keep their
    /// container and order, also when the order number did not change: everything is the same after a relaunch.
    func testMovesBetweenContainersPersistEveryRow() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var ws = try workspace
        let spaceA = try browser.currentSpace
        let spaceB = try ws.createSpace(name: "B", theme: .blue)
        let work = try ws.createProfile(name: "Work")
        let spaceW = try ws.createSpace(name: "W", theme: .green, profileID: work.id)
        var byID: [UUID: String] = [:]
        func tab(_ name: String, in space: Space) -> SidebarItem {
            let item = ws.openTab(url: URL(string: "https://aere.test/\(name)"), in: space, load: false)
            byID[item.id] = name
            return item
        }
        func id(_ name: String) -> UUID { byID.first { $0.value == name }!.key }
        func dump() -> [String] {
            var lines: [String] = []
            for (label, space) in [("A", spaceA), ("B", spaceB), ("W", spaceW)] {
                lines.append("\(label) fav " + ws.favorites(for: space.profileID).map { byID[$0.id] ?? "?" }.joined(separator: " "))
                lines.append("\(label) pinned " + names(ws.pinnedTree(in: space, visibleOnly: false), byID).joined(separator: " "))
                lines.append("\(label) today " + names(ws.todayTree(in: space, visibleOnly: false), byID).joined(separator: " "))
            }
            return lines
        }
        for name in ["p0", "p1", "p2", "p3", "p4"] { _ = tab(name, in: spaceA); ws.pin(id(name)) }
        for name in ["q0", "q1", "q2"] { _ = tab(name, in: spaceB); ws.pin(id(name)) }
        for name in ["t0", "t1", "t2"] { _ = tab(name, in: spaceA) }
        _ = tab("w0", in: spaceW); ws.pin(id("w0"))
        let before = dump()
        // Same order number, other Space: p0 (order 0) to B's pinned index 0 (order 0 there too), then back.
        ws.move(id("p0"), to: .pinned, parentID: nil, index: 0, in: spaceB)
        XCTAssertEqual(try XCTUnwrap(ws.items[id("p0")]).spaceID, spaceB.id)
        ws.move(id("p0"), to: .pinned, parentID: nil, index: 0, in: spaceA)
        XCTAssertEqual(dump(), before, "Moving there and back is the identity")
        ws.move(id("p1"), to: .pinned, parentID: nil, index: 1, in: spaceB)
        ws.move(id("p2"), to: .pinned, parentID: nil, index: 0, in: spaceW)        // another profile
        ws.move(id("t0"), to: .favorite, parentID: nil, index: 0, in: spaceA)
        ws.move(id("t1"), to: .favorite, parentID: nil, index: nil, in: spaceW)    // favorite of the other profile
        ws.move(id("q1"), to: .today, parentID: nil, index: 1, in: spaceA)
        ws.moveToSpace(id("t2"), spaceID: spaceB.id)
        // A folder with children travels with them: Space B, then the other profile, then home.
        let folder = ws.newFolder(in: spaceA, containing: id("p3"), name: "Dir"); byID[folder.id] = "Dir"
        ws.move(id("p4"), to: .pinned, parentID: folder.id, index: 0, in: spaceA)
        ws.move(folder.id, to: .pinned, parentID: nil, index: 0, in: spaceB)
        let afterB = dump()
        XCTAssertEqual(try XCTUnwrap(ws.items[id("p3")]).spaceID, spaceB.id)
        ws.move(folder.id, to: .pinned, parentID: nil, index: 0, in: spaceW)
        XCTAssertEqual(try XCTUnwrap(ws.items[id("p4")]).profileID, work.id)
        ws.move(folder.id, to: .pinned, parentID: nil, index: 2, in: spaceA)
        ws.unpin(id("t0"), to: spaceB)                                              // favorite -> Today of B
        let expected = dump()
        _ = afterB
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ws = try workspace
        XCTAssertEqual(dump(), expected, "Every container and order comes back as it was")
        for item in ws.items.values where item.kind != .folder { XCTAssertNotNil(byID[item.id]) }
    }

    /// Equal order numbers (an older database) read back in creation order, before and after a relaunch.
    func testEqualOrderNumbersKeepCreationOrderAcrossRelaunch() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var ws = try workspace
        var space = try browser.currentSpace
        var made: [SidebarItem] = []
        for index in 0..<4 {
            made.append(ws.openTab(url: URL(string: "https://aere.test/tie\(index)"), in: space, load: false))
            try await Task.sleep(for: .milliseconds(15))
        }
        let ids = made.map(\.id)
        // Newest on top: [3,2,1,0]. Give the three oldest the same number: they read oldest first.
        for item in made.prefix(3) { item.sortOrder = 7 }
        made[3].sortOrder = 5
        ws.save(made)
        let live = ws.todayItems(in: space).map(\.id)
        XCTAssertEqual(live, [ids[3], ids[0], ids[1], ids[2]])
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ws = try workspace; space = try browser.currentSpace
        XCTAssertEqual(ws.todayItems(in: space).map(\.id), live, "Ties fall back to creation time, in memory and on disk")
        // A top insert and an opener insert next to a tie: strictly ordered again.
        let top = ws.openTab(url: URL(string: "https://aere.test/tie-top"), in: space, load: false)
        let after = ws.openTab(url: URL(string: "https://aere.test/tie-after"), in: space, after: ids[0], load: false)
        let expected = [top.id, ids[3], ids[0], after.id, ids[1], ids[2]]
        XCTAssertEqual(ws.todayItems(in: space).map(\.id), expected)
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertEqual(try workspace.todayItems(in: try browser.currentSpace).map(\.id), expected)
    }

    /// A database written by an older build: Today stored as 0…n−1 with no gaps. The first top insert takes −1 and writes
    /// one row; an insert after an opener with no gap behind it re-numbers and writes only the rows that moved; a relaunch
    /// keeps the order.
    func testDenseOrdersFromAnOlderBuildTakeNewInsertsAndKeepTheOrder() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var ws = try workspace
        var space = try browser.currentSpace
        for index in 0..<6 { _ = ws.openTab(url: URL(string: "https://aere.test/dense\(index)"), in: space, load: false) }
        let oldOrder = ws.todayItems(in: space).map(\.id)
        // What an older build stored: the same order, numbered 0…n−1.
        let shown = ws.todayItems(in: space)
        for (index, item) in shown.enumerated() { item.sortOrder = index }
        ws.save(shown)
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ws = try workspace; space = try browser.currentSpace
        XCTAssertEqual(ws.todayItems(in: space).map(\.id), oldOrder)
        XCTAssertEqual(ws.todayItems(in: space).map(\.sortOrder), Array(0..<6), "Loaded as stored")

        // After the 3rd old row (order 2; order 3 follows, no gap): the new row and the 3 below it are written, not the rest.
        var saved = ws.itemRowsSaved
        let opener = try XCTUnwrap(ws.items[oldOrder[2]])
        let after = ws.openTab(url: URL(string: "https://aere.test/dense-after"), in: space, after: opener.id, load: false)
        print("PERF-METRIC dense-db opener insert wrote \(ws.itemRowsSaved - saved) of 7 rows")
        XCTAssertLessThan(ws.itemRowsSaved - saved, 7, "Only rows whose order changed are written")
        XCTAssertEqual(ws.todayItems(in: space).map(\.sortOrder), Array(0..<7))

        saved = ws.itemRowsSaved
        let top = ws.openTab(url: URL(string: "https://aere.test/dense-top"), in: space, load: false)
        XCTAssertEqual(top.sortOrder, -1)
        XCTAssertEqual(ws.itemRowsSaved - saved, 1, "A top insert writes its own row only")
        let expected = [top.id] + oldOrder.prefix(3) + [after.id] + oldOrder.suffix(3)
        XCTAssertEqual(ws.todayItems(in: space).map(\.id), expected)
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertEqual(try workspace.todayItems(in: try browser.currentSpace).map(\.id), expected)
    }

    /// Tidy Tabs apply + undo, with closes before and after, keeps the order saved.
    func testTidyApplyAndUndoPersistAfterGaps() async throws {
        let storageID = UUID()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var ws = try workspace
        var space = try browser.currentSpace
        var items: [SidebarItem] = []
        for index in 0..<8 { items.append(ws.openTab(url: URL(string: "https://aere.test/z\(index)"), in: space, load: false)) }
        ws.closeItem(items[2].id); ws.closeItem(items[5].id)           // gaps
        let live = items.filter { $0.id != items[2].id && $0.id != items[5].id }
        let beforeIDs = ws.todayTree(in: space, visibleOnly: false).map { $0.item.id }
        let candidates = Set(live.map(\.id))
        let record = try ws.applyTidy(groups: [(name: "G1", itemIDs: [live[0].id, live[2].id]), (name: "G2", itemIDs: [live[4].id])],
                                      ungrouped: [live[1].id, live[3].id, live[5].id], candidateIDs: candidates, in: space)
        let tidied = ws.todayTree(in: space, visibleOnly: false).map { "\($0.depth)\($0.item.title)" }
        XCTAssertTrue(ws.undoTidy(record))
        XCTAssertEqual(ws.todayTree(in: space, visibleOnly: false).map { $0.item.id }, beforeIDs)
        _ = try ws.applyTidy(groups: [(name: "G1", itemIDs: [live[0].id, live[2].id]), (name: "G2", itemIDs: [live[4].id])],
                             ungrouped: [live[1].id, live[3].id, live[5].id], candidateIDs: candidates, in: space)
        XCTAssertEqual(ws.todayTree(in: space, visibleOnly: false).map { "\($0.depth)\($0.item.title)" }, tidied)
        let applied = ws.todayTree(in: space, visibleOnly: false).map { "\($0.depth)\($0.item.id)" }
        try XCTUnwrap(AereAppController.shared.store).flush()
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        ws = try workspace; space = try browser.currentSpace
        XCTAssertEqual(ws.todayTree(in: space, visibleOnly: false).map { "\($0.depth)\($0.item.id)" }, applied)
        // Undo after the relaunch is not possible (no record), but closes + inserts on the tidied tree stay consistent.
        ws.closeItem(live[0].id)
        let fresh = ws.openTab(url: URL(string: "https://aere.test/z-new"), in: space, load: false)
        XCTAssertEqual(ws.todayTree(in: space, visibleOnly: false).first?.item.id, fresh.id)
    }

    private final class CountingObserver: WorkspaceObserver {
        let currentSpaceID: UUID
        var changes = 0
        init(_ id: UUID) { currentSpaceID = id }
        var selectedItemID: UUID? { nil }
        var displayedItemIDs: [UUID] { [] }
        var neighbourWarmIDs: Set<UUID> { [] }
        var previewedItemIDs: Set<UUID> { [] }
        func workspaceDidChange(_ workspace: Workspace) { changes += 1 }
        func workspace(_ workspace: Workspace, shouldSelect itemID: UUID) {}
        func workspace(_ workspace: Workspace, closeRequestedFor itemID: UUID) {}
        func workspace(_ workspace: Workspace, peek url: URL, from itemID: UUID) {}
        func workspace(_ workspace: Workspace, mediaDidChangeFor itemID: UUID) {}
    }

    func testPerformBatchNestsAndSurvivesAThrow() throws {
        let ws = try workspace
        let space = try browser.currentSpace
        let observer = CountingObserver(space.id)
        ws.addObserver(observer)
        defer { ws.removeObserver(observer) }
        struct Boom: Error {}
        ws.performBatch { }
        XCTAssertEqual(observer.changes, 0, "A batch that changed nothing tells nobody")
        ws.performBatch {
            _ = ws.newEasel(in: space)
            ws.performBatch { _ = ws.newEasel(in: space); _ = ws.openTab(url: nil, in: space, load: false) }
            _ = ws.newEasel(in: space)
            XCTAssertEqual(observer.changes, 0, "Nothing is announced inside the batch")
        }
        XCTAssertEqual(observer.changes, 1, "Nested batches announce once, at the end of the outermost one")
        let before = ws.todayItems(in: space).count
        XCTAssertThrowsError(try ws.performBatch { _ = ws.newEasel(in: space); throw Boom() })
        XCTAssertEqual(observer.changes, 2, "A throw still announces what was done")
        XCTAssertEqual(ws.todayItems(in: space).count, before + 1)
        // An inner throw that the outer batch catches.
        ws.performBatch {
            try? ws.performBatch { _ = ws.newEasel(in: space); throw Boom() }
            XCTAssertEqual(observer.changes, 2)
        }
        XCTAssertEqual(observer.changes, 3)
        // Outside a batch every change announces again.
        _ = ws.newEasel(in: space)
        XCTAssertEqual(observer.changes, 4)
    }

    func testUniqueNameMatchesTheOldRule() {
        func old(_ base: String, taken: Set<String>) -> String {
            let lowered = Set(taken.map { $0.lowercased() })
            if !lowered.contains(base.lowercased()) { return base }
            var number = 2
            while lowered.contains("\(base) \(number)".lowercased()) { number += 1 }
            return "\(base) \(number)"
        }
        let sets: [Set<String>] = [
            [], ["Sketchbook"], ["easel"], ["EASEL", "easel 2"], ["Sketchbook", "Sketchbook 3"], ["Sketchbook", "easel 02"], ["Sketchbook", "Sketchbook 2 copy"],
            ["Sketchbook", "Sketchbook -1", "Sketchbook 0", "Sketchbook 1"], ["Sketchbook", "Sketchbook +2"], ["Sketchbook", "Sketchbook  2"], ["Sketchbook", "Sketchbook 2 "],
            ["Sketchbook", "Sketchbook 9223372036854775807"], ["Sketchbook", "Sketchbook 99999999999999999999"], ["Sketchbook", "Sketchbook 2", "Sketchbook 3", "Sketchbook 4"],
            ["Sketchbook", "Sketchbook ٢"], ["Sketchbook", "Sketchbook 2\u{0301}"], ["Sketchbook", "ÉASEL", "Sketchbook ２"], ["Sketchbook 2"], ["Sketchbook", "Easel2"],
            Set((1...300).map { $0 == 1 ? "Sketchbook" : "Sketchbook \($0)" }),
        ]
        for taken in sets {
            for base in ["Sketchbook", "easel", "Folder", "İ", "Sketchbook 2"] {
                XCTAssertEqual(Workspace.uniqueName(base, taken: taken), old(base, taken: taken), "\(base) in \(taken.sorted().prefix(6))")
            }
        }
    }

    // Capture caps against the old rule, applied after every save.

    private func applyCaps(_ saved: inout [(id: UUID, date: Date, bytes: Int)], maxCount: Int, maxBytes: Int) {
        let kept = Set(expectedKept(saved, maxCount: maxCount, maxBytes: maxBytes))
        saved.removeAll { !kept.contains($0.id) }
    }

    func testCaptureCapsAtTheExactLimitsAndAfterLoweringThem() throws {
        let profile = UUID()
        // Exactly at the count and byte limits nothing goes; one more does.
        let store = CaptureStore(root: makeCaptureRoot(), maxCount: 5, maxBytes: 500)
        var saved: [(id: UUID, date: Date, bytes: Int)] = []
        for index in 0..<5 { saveCapture(store, profile: profile, index: index, bytes: 100, into: &saved) }
        store.drain()
        XCTAssertEqual(store.list(profileID: profile).count, 5, "5 pictures of 100 bytes fit 5 / 500 exactly")
        saveCapture(store, profile: profile, index: 5, bytes: 1, into: &saved); applyCaps(&saved, maxCount: 5, maxBytes: 500)
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(saved.map(\.id)), "Over both: the oldest goes")
        // Lower the caps between saves: the next save prunes to the new limits exactly.
        store.setLimits(maxCount: 3, maxBytes: 250)
        saveCapture(store, profile: profile, index: 6, bytes: 50, into: &saved); applyCaps(&saved, maxCount: 3, maxBytes: 250)
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(saved.map(\.id)))
        // Raise them: nothing is pruned, then it fills up to the new caps.
        store.setLimits(maxCount: 6, maxBytes: 10_000)
        for index in 7..<12 { saveCapture(store, profile: profile, index: index, bytes: 10, into: &saved); applyCaps(&saved, maxCount: 6, maxBytes: 10_000) }
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(saved.map(\.id)))
        XCTAssertEqual(saved.count, 6)
        // A picture bigger than the byte cap stays alone as the newest, and is the only one left.
        store.setLimits(maxCount: 6, maxBytes: 100)
        saveCapture(store, profile: profile, index: 20, bytes: 5_000, into: &saved); applyCaps(&saved, maxCount: 6, maxBytes: 100)
        store.drain()
        XCTAssertEqual(store.list(profileID: profile).map(\.id), saved.map(\.id))
        XCTAssertEqual(saved.count, 1)
        // The next small one cannot join it (over the byte cap), and it is not the newest-wins either: dates decide.
        saveCapture(store, profile: profile, index: 21, bytes: 10, into: &saved); applyCaps(&saved, maxCount: 6, maxBytes: 100)
        store.drain()
        XCTAssertEqual(store.list(profileID: profile).map(\.id), saved.map(\.id))
    }

    func testCaptureCapsWithLeftoversConcurrentSavesAndASecondStore() throws {
        let profile = UUID()
        let root = makeCaptureRoot()
        let store = CaptureStore(root: root, maxCount: 20, maxBytes: 500_000_000)
        let folder = store.folder(profileID: profile)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A crash leftover: a picture without a sidecar, and a sidecar without a picture.
        let orphan = folder.appendingPathComponent("\(UUID().uuidString).png")
        try Data(repeating: 1, count: 10).write(to: orphan)
        let stray = folder.appendingPathComponent("\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: stray)
        var saved: [(id: UUID, date: Date, bytes: Int)] = []
        saveCapture(store, profile: profile, index: 0, bytes: 10, into: &saved)
        store.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path), "The first save scans and removes the orphan picture")
        XCTAssertEqual(store.list(profileID: profile).count, 1)
        // Concurrent saves from many threads: the newest 20 by date survive, files and sidecars match.
        let lock = NSLock()
        nonisolated(unsafe) var concurrent: [(id: UUID, date: Date, bytes: Int)] = saved
        DispatchQueue.concurrentPerform(iterations: 60) { index in
            let date = Date(timeIntervalSince1970: 1_700_000_100 + Double((index * 37) % 60))
            let record = store.save(png: Data(repeating: 3, count: 20), profileID: profile, sourceURL: nil, title: "c\(index)",
                                    pixelWidth: 1, pixelHeight: 1, kind: .region, date: date)
            lock.lock(); concurrent.append((record.id, date, 20)); lock.unlock()
        }
        store.drain()
        XCTAssertEqual(Set(store.list(profileID: profile).map(\.id)), Set(expectedKept(concurrent, maxCount: 20, maxBytes: .max)))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".png") }.count, 20)
        // A second store over the same folder (a relaunch) starts from what is on disk.
        let second = CaptureStore(root: root, maxCount: 20, maxBytes: 500_000_000)
        var again = second.list(profileID: profile).map { (id: $0.id, date: $0.date, bytes: 20) }
        saveCapture(second, profile: profile, index: 500, bytes: 20, dateOffset: 5_000, into: &again)
        second.drain()
        XCTAssertEqual(Set(second.list(profileID: profile).map(\.id)), Set(expectedKept(again, maxCount: 20, maxBytes: .max)))
        // Delete then save: the freed room is used, nothing else goes.
        let victim = second.list(profileID: profile)[3]
        second.delete(profileID: profile, id: victim.id)
        again.removeAll { $0.id == victim.id }
        saveCapture(second, profile: profile, index: 501, bytes: 20, dateOffset: 5_001, into: &again)
        second.drain()
        XCTAssertEqual(Set(second.list(profileID: profile).map(\.id)), Set(expectedKept(again, maxCount: 20, maxBytes: .max)))
        XCTAssertEqual(second.list(profileID: profile).count, 20)
    }
}
