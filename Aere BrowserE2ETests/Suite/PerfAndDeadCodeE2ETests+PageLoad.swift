@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Perf round 2026-12-15, page-load path) Timings of what runs on every main-frame navigation and every Ask step.
/// Printed as `PERF-PAGELOAD` lines. This file uses only API that `main` already has, so it can be copied onto `main`
/// unchanged and run there for the "before" numbers (a Debug host: compare builds on one machine, don't read the
/// numbers as shipped speeds). The assertions are only sanity checks.
///
///   xcodebuild test -scheme "Aere Browser" -only-testing:"Aere BrowserE2ETests/PerfAndDeadCodeE2ETests/testPageLoad…"
extension PerfAndDeadCodeE2ETests {
    private func pageLoadMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private func pageLoadMs(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    /// The filter lists' per-page rule matching: the element-hiding / document exceptions every page's user scripts
    /// are filtered with (`FilterListManager.userScripts`), and `$removeparam` cleaning of an address with a query.
    /// 1,500 `$generichide` / `$elemhide` exceptions and 400 `$removeparam` rules, about what EasyList + EasyPrivacy +
    /// a uBO list carry. The first pass is a cold one on the branch (patterns compiled); later passes show the steady
    /// cost of every navigation (main compiles every pattern on every pass).
    func testPageLoadFilterRuleMatchingCost() throws {
        var lines: [String] = []
        for i in 0..<1_200 { lines.append("@@||site\(i).example^$generichide") }
        for i in 0..<300 { lines.append("@@||news\(i).example^$elemhide") }
        for i in 0..<400 { lines.append("||shop\(i).example^$removeparam=utm_source") }
        let output = FilterListConverter.convert(lines.joined(separator: "\n"))
        let exceptions = output.documentExceptions
        let withPattern = exceptions.filter { $0.urlRegex != nil }.count
        let removeParam = output.removeParamRules
        XCTAssertGreaterThan(exceptions.count, 1_000)
        let page = try XCTUnwrap(URL(string: "https://www.unrelated-site.example/articles/today?utm_source=x&id=7"))

        var exceptionPasses: [Double] = []
        var removeParamPasses: [Double] = []
        var matched = -1
        for _ in 0..<8 {
            exceptionPasses.append(pageLoadMs { matched = exceptions.filter { $0.matches(url: page) }.count })
            removeParamPasses.append(pageLoadMs { _ = RemoveParamEngine.clean(url: page, rules: removeParam) })
        }
        XCTAssertEqual(matched, 0, "No exception applies on an unrelated site")
        print(String(format: "PERF-PAGELOAD filter-exceptions: rules=%d withUrlPattern=%d firstPassMs=%.2f steadyMedianMs=%.2f",
                     exceptions.count, withPattern, exceptionPasses[0], pageLoadMedian(Array(exceptionPasses.dropFirst()))))
        print(String(format: "PERF-PAGELOAD removeparam-clean: rules=%d firstPassMs=%.2f steadyMedianMs=%.2f",
                     removeParam.count, removeParamPasses[0], pageLoadMedian(Array(removeParamPasses.dropFirst()))))
    }

    /// What `WebContentServices.tab(_:willNavigateTo:)` costs on the app's main thread for a same-address navigation
    /// (a reload, a fragment jump, a redirect back to the same page), and what the front WebContent process spends
    /// receiving the result. Also prints how many user-script rebuilds the calls caused.
    func testPageLoadWillNavigateCost() async throws {
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=WillNavigate"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let webView = try XCTUnwrap(tab.webView)
        let url = try XCTUnwrap(webView.url)
        let frontPID = pid_t((webView.value(forKey: "_webProcessIdentifier") as? Int32) ?? 0)
        services.tab(tab, willNavigateTo: url)
        let rebuildsBefore = services.userScriptRebuilds
        let scriptCount = webView.configuration.userContentController.userScripts.count
        let scriptBytes = webView.configuration.userContentController.userScripts.reduce(0) { $0 + $1.source.utf8.count }
        try await Task.sleep(nanoseconds: 500_000_000)
        let before = Self.sampleTotals(frontWebContent: frontPID)
        var calls: [Double] = []
        for _ in 0..<60 {
            calls.append(pageLoadMs { services.tab(tab, willNavigateTo: url) })
        }
        // Let the web process take in whatever was sent.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let after = Self.sampleTotals(frontWebContent: frontPID)
        let webCPU = Double((after.byKind["WebContentFront"]?.cpuNs ?? 0) &- (before.byKind["WebContentFront"]?.cpuNs ?? 0)) / 1e6
        let appCPU = Double((after.byKind["app"]?.cpuNs ?? 0) &- (before.byKind["app"]?.cpuNs ?? 0)) / 1e6
        print(String(format: "PERF-PAGELOAD will-navigate: scripts=%d scriptKB=%.1f medianMs=%.3f maxMs=%.3f rebuilds=%d appCPUms=%.1f webContentFrontCPUms=%.1f (60 calls + 1 s)",
                     scriptCount, Double(scriptBytes) / 1024, pageLoadMedian(calls), calls.max() ?? 0,
                     services.userScriptRebuilds - rebuildsBefore, appCPU, webCPU))
        XCTAssertEqual(webView.configuration.userContentController.userScripts.count, scriptCount,
                       "The same page gets the same scripts")
    }

    /// One Ask step (`AskAutoSubmitter.stepScript`) on a long page while the message box hasn't appeared yet (the
    /// "wait" ticks every 0.4 s while the provider's page loads). Arguments are those `AskAutoSubmitter.run` passes after
    /// its first look; main ignores the two count arguments.
    func testPageLoadAskWaitStepCost() async throws {
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=AskStepCost"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let webView = try XCTUnwrap(tab.webView)
        _ = try await evaluateJavaScript("""
            document.body.innerHTML = '';
            for (let i = 0; i < 6000; i++) { const p = document.createElement('p'); p.textContent = 'Conversation line ' + i + ' with some words in it'; document.body.appendChild(p); }
            0
            """, in: webView)
        let host = try XCTUnwrap(webView.url?.host())
        let arguments: [String: Any] = [
            "question": "What is the tallest mountain in Europe?", "mark": "perf:0:0", "phase": "start",
            "allowFill": false, "allowSend": false, "mayBeSent": false, "watch": false, "pressAgain": false,
            "useEnter": false, "dropped": false, "weFilled": false, "basePath": "", "openedPath": "/page-a",
            "baseCount": 0, "initialCount": 0, "hosts": [host], "composerSelectors": [String](), "sendSelectors": [String](),
            "countFirst": false, "countBase": true,
        ]
        var steps: [Double] = []
        var state = ""
        for _ in 0..<15 {
            // Through the same call `AskAutoSubmitter` makes (round trip included, as the step's tick sees it).
            let start = DispatchTime.now().uptimeNanoseconds
            let value = await tab.evaluateInAereWorld(AskAutoSubmitter.stepScript, arguments: arguments)
            steps.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            state = ((value as? [String: Any])?["s"] as? String) ?? "?"
        }
        print(String(format: "PERF-PAGELOAD ask-wait-step: state=%@ medianMs=%.2f maxMs=%.2f",
                     state, pageLoadMedian(steps), steps.max() ?? 0))
        XCTAssertTrue(["wait", "maybeLogin"].contains(state), "No box on the page: the step waits (got \(state))")
    }

    /// (Measurement only, no change this round) What Ink Nudge's wheel listener (`HistorySwipePageFeature`, a passive
    /// capture `wheel` listener in every frame) costs while the person scrolls: 3 rounds of 240 vertical trackpad events
    /// over the page card, front WebContent CPU and app CPU, with the feature's script in the page and without it (the
    /// feature unregistered, the tab's scripts rebuilt and the page reloaded). Without any wheel listener WebKit scrolls
    /// on its scrolling thread and never wakes the page's main thread for the events.
    func testPageLoadInkNudgeWheelListenerCost() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=WheelCost"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        let webView = try XCTUnwrap(tab.webView)
        let container = browser.rootView.container
        let point = container.convert(NSPoint(x: container.bounds.midX, y: container.bounds.midY), to: nil)
        let base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var clock = 0.0

        func makeTall() async throws {
            _ = try await evaluateJavaScript("""
                document.body.innerHTML = '';
                for (let i = 0; i < 3000; i++) { const p = document.createElement('p'); p.textContent = 'Line ' + i; document.body.appendChild(p); }
                0
                """, in: webView)
        }
        func send(_ dy: Int, phase: Int64) {
            clock += 1.0 / 120
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: 0, wheel3: 0) else { return }
            let screen = window.convertPoint(toScreen: point)
            cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
            cg.timestamp = base + UInt64(clock * 1_000_000_000)
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
        }
        func measure(_ label: String) async throws {
            let pid = pid_t((webView.value(forKey: "_webProcessIdentifier") as? Int32) ?? 0)
            let listening = (await tab.evaluateInAereWorld("return window.__aereSwipeWheel === true;") as? Bool) ?? false
            var web: [Double] = [], app: [Double] = []
            for round in 0..<3 {
                try await Task.sleep(nanoseconds: 500_000_000)
                let before = Self.sampleTotals(frontWebContent: pid)
                send(0, phase: 1)
                for index in 0..<240 {
                    send(round % 2 == 0 ? -6 : 6, phase: 2)
                    if index % 8 == 0 { try await Task.sleep(nanoseconds: 8_000_000) }
                }
                send(0, phase: 4)
                try await Task.sleep(nanoseconds: 300_000_000)
                let after = Self.sampleTotals(frontWebContent: pid)
                web.append(Double((after.byKind["WebContentFront"]?.cpuNs ?? 0) &- (before.byKind["WebContentFront"]?.cpuNs ?? 0)) / 1e6)
                app.append(Double((after.byKind["app"]?.cpuNs ?? 0) &- (before.byKind["app"]?.cpuNs ?? 0)) / 1e6)
            }
            print(String(format: "PERF-PAGELOAD ink-nudge-wheel %@: listener=%@ webContentFrontCPUmsMedian=%.1f appCPUmsMedian=%.1f (240 events a round)",
                         label, listening ? "yes" : "no", pageLoadMedian(web), pageLoadMedian(app)))
        }

        try await makeTall()
        try await measure("with-listener")
        AerePageFeatures.unregister(HistorySwipePageFeature.shared)
        defer { AerePageFeatures.register(HistorySwipePageFeature.shared) }
        AerePageFeatures.refreshUserScripts(of: tab)
        tab.reload()
        _ = await waitForLoad(of: tab, title: "WheelCost")
        try await makeTall()
        try await measure("without-listener")
        AerePageFeatures.register(HistorySwipePageFeature.shared)
        AerePageFeatures.refreshUserScripts(of: tab)
    }
}
