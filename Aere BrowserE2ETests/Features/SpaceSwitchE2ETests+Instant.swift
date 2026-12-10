@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Moved from InstantSpaceSwitchE2ETests (Smoke/InstantSpaceSwitchE2ETests.swift); its tests are scenarios of SpaceSwitchE2ETests.
/// (original class comment)
/// (#660+) A switch between Spaces shows the target's page at once: its selected tab is woken and painted before the
/// slide lands, the Spaces either side of the current one stay warm, and the live page slides in with the swipe.
/// `INSTANT-SWITCH-METRIC` lines carry the measured times (see docs/features/instant-space-switch.md).
@MainActor
extension SpaceSwitchE2ETests {


    // MARK: Fixtures

    /// `/instant/page?c=RRGGBB&t=Title`: the whole page one colour (so a pixel check can tell whose page it is).
    private func registerInstantFixtures() {
        fixtureServer.registerRoute("/instant/page") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let raw = items.first { $0.name == "c" }?.value ?? "ffffff"
            let color = raw.count == 6 && raw.allSatisfy(\.isHexDigit) ? raw : "ffffff"
            let title = (items.first { $0.name == "t" }?.value ?? "Instant").filter { $0.isLetter || $0.isNumber }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
            <style>html, body { margin: 0; padding: 0; background: #\(color); height: 100%; }</style></head>
            <body><div id="load-token" style="position:absolute; left: 8px; top: 8px; font: 12px sans-serif">\(UUID().uuidString)</div></body></html>
            """)
        }
    }

    private func pageURL(_ color: String, _ title: String) -> URL { fixtureURL("/instant/page?c=\(color)&t=\(title)") }

    private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

    /// Spaces `count` (the first current), each with one tab of its own colour; `loaded` = the tabs finish loading
    /// (in the background, never shown), else they stay unloaded.
    private func spacesWithTabs(count: Int, loaded: Bool, tabsPerSpace: Int = 1) async throws -> (BrowserWindowController, [Space], [[WebKitTab]]) {
        registerInstantFixtures()
        let browser = try browser
        let workspace = try workspace
        let names = ["Work", "Play", "Read", "Mail"]
        for i in 1..<count { _ = try workspace.createSpace(name: names[i - 1], theme: [.blue, .green, .paper, .blue][i - 1]) }
        let spaces = Array(workspace.spaces.prefix(count))
        let colors = ["e02020", "20a020", "2040e0", "e0a020"]
        var tabs: [[WebKitTab]] = []
        for (index, space) in spaces.enumerated() {
            var row: [WebKitTab] = []
            for k in 0..<tabsPerSpace {
                let item = workspace.openTab(url: pageURL(colors[index], "S\(index)T\(k)"), in: space, load: loaded)
                row.append(try XCTUnwrap(item.tab as? WebKitTab))
                if k == 0 { workspace.setSelectedItem(item.id, in: space) }
            }
            tabs.append(row)
        }
        if loaded {
            let ok = await waitUntil(timeout: 20) { tabs.joined().allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
            XCTAssertTrue(ok, "background tabs loaded")
        }
        browser.switchToSpace(spaces[0].id)
        return (browser, spaces, tabs)
    }

    /// The switch's timeline, in ms from the call to `switchToSpace`: the page loaded, its web view reported a
    /// presentation update, and a requestAnimationFrame ran in the page.
    private struct SwitchTimes { var loaded = 0.0, presented = 0.0, rendered = 0.0 }

    private func timeSwitch(to space: Space, tab: WebKitTab, via switchIt: () -> Void) async throws -> SwitchTimes {
        let start = now()
        switchIt()
        var times = SwitchTimes()
        guard tab.webView != nil else { return times }
        let loaded = await waitUntil(timeout: 10, pollIntervalMilliseconds: 2) { !tab.state.isLoading && !tab.state.title.isEmpty }
        XCTAssertTrue(loaded)
        times.loaded = now() - start
        let web = try XCTUnwrap(tab.webView)
        let presentedAt: Double = await withCheckedContinuation { continuation in
            var resumed = false
            web.afterNextPresentationUpdate {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: self.now())
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: -1)
            }
        }
        times.presented = presentedAt < 0 ? -1 : presentedAt - start
        _ = try? await evaluateJavaScript("new Promise(r => requestAnimationFrame(() => r(1)))", in: web)
        times.rendered = now() - start
        return times
    }

    private func report(_ name: String, _ t: SwitchTimes) {
        print(String(format: "INSTANT-SWITCH-METRIC %@ loaded_ms=%.1f presented_ms=%.1f rendered_ms=%.1f", name, t.loaded, t.presented, t.rendered))
    }

    // MARK: Measurement of the plain switch (before / after)

    /// How long a plain (instant) switch takes to show the target's page, per state of the target tab.
    func scenarioMeasureInstantSwitchLatency() async throws {
        SpaceWarming.enabledUnderTests = false
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 2, loaded: true)
        let target = tabs[1][0]
        let colorA = tabs[0][0]
        _ = colorA

        // (a) Loaded, hidden ~1 s.
        try await Task.sleep(for: .seconds(1))
        report("loaded-hidden-1s", try await timeSwitch(to: spaces[1], tab: target) { browser.switchToSpace(spaces[1].id) })

        // (b) Loaded, hidden for a long time. Was 20 s of fixed waiting (the metric table in docs/features/instant-space-switch.md);
        // 6 s is past the hidden page's timer back-off steps (1 s, then the auto-increase of #261) and measures the same state
        // (the 1 s and 20 s rows differed by under 10 ms). The line is named for the time actually waited.
        browser.switchToSpace(spaces[0].id)
        try await Task.sleep(for: .seconds(6))
        report("loaded-hidden-6s", try await timeSwitch(to: spaces[1], tab: target) { browser.switchToSpace(spaces[1].id) })

        // (c) Hibernated.
        browser.switchToSpace(spaces[0].id)
        target.hibernate()
        try await Task.sleep(for: .milliseconds(300))
        report("hibernated", try await timeSwitch(to: spaces[1], tab: target) { browser.switchToSpace(spaces[1].id) })
    }

    /// Never woken this launch (a restored session): the tab object exists with no web view.
    func scenarioMeasureInstantSwitchToNeverWokenTab() async throws {
        SpaceWarming.enabledUnderTests = false
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 2, loaded: false)
        let target = tabs[1][0]
        XCTAssertNil(target.webView)
        report("never-woken", try await timeSwitch(to: spaces[1], tab: target) { browser.switchToSpace(spaces[1].id) })
    }

    // MARK: Helpers for the slides

    private func previewPane(_ browser: BrowserWindowController) -> TabPaneView { browser.rootView.container.previewPane }

    private func isInPreview(_ tab: WebKitTab, _ browser: BrowserWindowController) -> Bool {
        tab.webView.map { $0.isDescendant(of: previewPane(browser)) } ?? false
    }

    private func centerColor(of web: WKWebView) async throws -> (Int, Int, Int) {
        let snap = await snapshotImage(of: web)
        let image = try XCTUnwrap(snap, "snapshot of the web view")
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let color = try XCTUnwrap(driver.srgbColor(in: rep, x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        return (Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()),
                Int((color.blueComponent * 255).rounded()))
    }

    private func isMostly(_ rgb: (Int, Int, Int), _ hex: String) -> Bool {
        let v = Int(hex, radix: 16)!
        let want = ((v >> 16) & 255, (v >> 8) & 255, v & 255)
        return abs(rgb.0 - want.0) < 12 && abs(rgb.1 - want.1) < 12 && abs(rgb.2 - want.2) < 12
    }

    // MARK: Warm neighbours

    func scenarioNeighbourWarmingWakesAtMostTheTwoSpacesEitherSide() async throws {
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 4, loaded: false)
        browser.switchToSpace(spaces[1].id)
        browser.warmNeighboursNow()
        XCTAssertNotNil(tabs[0][0].webView, "previous Space's tab woken")
        XCTAssertNotNil(tabs[2][0].webView, "next Space's tab woken")
        XCTAssertNil(tabs[3][0].webView, "two Spaces away stays unloaded")
        XCTAssertEqual(browser.neighbourWarmIDs, [tabs[0][0].id, tabs[2][0].id])
        let woken = browser.warmWakeCount
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.warmWakeCount, woken, "waking is once per tab")
        // (Round 3) The first Space's neighbours wrap: the next and the last.
        browser.switchToSpace(spaces[0].id)
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.neighbourWarmIDs, [tabs[1][0].id, tabs[3][0].id])
        XCTAssertNotNil(tabs[3][0].webView, "the last Space is the first one's neighbour now")
    }

    func scenarioWarmNeighboursSurviveTheIdleSweepButNotMemoryPressure() async throws {
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 4, loaded: true)
        browser.switchToSpace(spaces[1].id)
        let workspace = try workspace
        XCTAssertEqual(browser.neighbourWarmIDs, [tabs[0][0].id, tabs[2][0].id])
        // Everything idle for a day: the sweep frees the tab two Spaces away, not the warm neighbours.
        for item in workspace.items.values { item.lastActiveAt = Date(timeIntervalSinceNow: -86_400) }
        workspace.hibernationSweep(now: Date())
        let freed = await waitUntil(timeout: 5) { !tabs[3][0].isLoaded }
        XCTAssertTrue(freed, "a tab nobody needs hibernates")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(tabs[0][0].isLoaded && tabs[2][0].isLoaded, "warm neighbours stay loaded")
        // Memory pressure does not exempt them.
        let candidates = Set(workspace.memoryPressureCandidates().map(\.id))
        XCTAssertTrue(candidates.contains(tabs[0][0].id) && candidates.contains(tabs[2][0].id))
        let source = try XCTUnwrap(AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)
        source.simulate(.critical)
        let dropped = await waitUntil(timeout: 8) { !tabs[0][0].isLoaded || !tabs[2][0].isLoaded }
        XCTAssertTrue(dropped, "pressure unloads a warm neighbour")
        // And nothing warms them again while pressure lasts.
        browser.warmNeighboursNow()
        XCTAssertFalse(tabs[0][0].isLoaded && tabs[2][0].isLoaded)
        source.simulate(.normal)
    }

    // MARK: Slides

    /// A click slide: the target's page is woken when the slide begins, sits in the card (painting) at every fraction,
    /// fades in with the slide, and moves into the card at landing without loading again.
    func scenarioClickSlideShowsTheTargetsLivePageAtEveryFractionAndNeverReloads() async throws {
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 2, loaded: false)
        let current = tabs[0][0], target = tabs[1][0]
        browser.selectTab(id: current.id)
        _ = await waitPainted(current)
        XCTAssertNil(target.webView)
        let container = browser.rootView.container

        browser.switchToSpace(spaces[1].id, animated: true)
        XCTAssertTrue(browser.spaceSlide.isActive)
        XCTAssertNotNil(target.webView, "woken as the slide begins")
        XCTAssertTrue(container.hasSpacePreview)
        XCTAssertTrue(isInPreview(target, browser))
        XCTAssertEqual(container.spacePreviewOpacity, 0)
        do { let painted = await waitPainted(target); XCTAssertTrue(painted) }
        let requests = fixtureServer.requestCount(matchingPath: "/instant/page")
        let token = try await loadToken(of: target)

        var last: CGFloat = -1
        for fraction in [0.2, 0.5, 0.8, 0.95] as [CGFloat] {
            browser.spaceSlide.advance(toFraction: fraction)
            XCTAssertTrue(container.hasSpacePreview)
            XCTAssertTrue(isInPreview(target, browser), "live page in the card at \(fraction)")
            XCTAssertNotNil(target.webView?.window)
            XCTAssertGreaterThan(container.spacePreviewOpacity, last, "it fades in")
            last = container.spacePreviewOpacity
            // Round 3: the page comes in across the whole card (it was a 96 pt slide-and-fade), the leaving one goes out.
            let cardWidth = container.cardRect.width - 2
            XCTAssertEqual(container.spacePreviewOffset, (1 - container.spacePreviewOpacity) * cardWidth, accuracy: 1,
                           "the incoming page is (1 - p) of a card width from the edge at \(fraction)")
            XCTAssertEqual(container.spaceOutgoingOffset, -container.spacePreviewOpacity * cardWidth, accuracy: 1)
            let rgb = try await centerColor(of: try XCTUnwrap(target.webView))
            XCTAssertTrue(isMostly(rgb, "20a020"), "painted with its own colour at \(fraction): \(rgb)")
        }
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertFalse(browser.spaceSlide.isActive)
        XCTAssertFalse(container.hasSpacePreview)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertTrue(browser.selectedTab === target)
        XCTAssertTrue(isInCard(target, browser), "the page moved into the card")
        XCTAssertFalse(container.hasTabBlend, "no second fade")
        XCTAssertEqual(container.incomingPageOpacity, 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/instant/page"), requests, "no reload")
        let after = try await loadToken(of: target)
        XCTAssertEqual(token, after)
        do { let rgb = try await centerColor(of: try XCTUnwrap(target.webView)); XCTAssertTrue(isMostly(rgb, "20a020")) }
        XCTAssertEqual(previewPane(browser).subviews.compactMap { $0 as? WKWebView }.count, 0)
    }

    func scenarioCancelledSlideLeavesNothingBehind() async throws {
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 2, loaded: true)
        let target = tabs[1][0]
        browser.selectTab(id: tabs[0][0].id)
        let container = browser.rootView.container
        browser.switchToSpace(spaces[1].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertTrue(isInPreview(target, browser))
        // A second request while it runs lands it first; abort() is what the window close / Space deletion use.
        browser.spaceSlide.abort()
        XCTAssertFalse(container.hasSpacePreview)
        XCTAssertNil(target.webView?.window, "back to being a hidden warm tab")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        XCTAssertTrue(isInCard(tabs[0][0], browser))
        XCTAssertEqual(container.spacePreviewsBegun, container.spacePreviewsEnded)
        let cleared = await waitUntil(timeout: 2) { target.webView?.hasBackdrop == false }
        XCTAssertTrue(cleared, "the page colour backdrop is given back")
    }

    func scenarioDeletingTheTargetSpaceMidSlideEndsThePreview() async throws {
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 3, loaded: true)
        browser.selectTab(id: tabs[0][0].id)
        browser.switchToSpace(spaces[2].id, animated: true)
        XCTAssertTrue(browser.rootView.container.hasSpacePreview)
        try workspace.deleteSpace(spaces[2].id)
        XCTAssertFalse(browser.spaceSlide.isActive)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
    }

    func scenarioAnOverlayOrKeyLandsTheSlideCleanly() async throws {
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 2, loaded: true)
        browser.selectTab(id: tabs[0][0].id)
        browser.switchToSpace(spaces[1].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.4)
        browser.spaceSlide.finishNow()
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview)
        XCTAssertTrue(isInCard(tabs[1][0], browser))
        XCTAssertNil(tabs[0][0].webView?.window, "the old page left the window")
        let c = browser.rootView.container
        XCTAssertEqual(c.spacePreviewsBegun, c.spacePreviewsEnded)
    }

    func scenarioReduceMotionSwitchesAtOnceToAnAlreadyLoadedPage() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 3, loaded: false)
        browser.switchToSpace(spaces[1].id)
        browser.warmNeighboursNow()
        let next = tabs[2][0]
        XCTAssertNotNil(next.webView, "neighbour warm")
        do { let painted = await waitPainted(next); XCTAssertTrue(painted) }
        browser.switchToSpace(spaces[2].id, animated: true)
        XCTAssertFalse(browser.spaceSlide.isActive)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        XCTAssertTrue(isInCard(next, browser))
        XCTAssertFalse(browser.rootView.container.hasSpacePreview)
        do { let rgb = try await centerColor(of: try XCTUnwrap(next.webView)); XCTAssertTrue(isMostly(rgb, "2040e0")) }
    }

    func scenarioSlideIntoASpaceOfAnotherProfile() async throws {
        registerInstantFixtures()
        let browser = try browser
        let workspace = try workspace
        let other = try workspace.createProfile(name: "Other")
        let second = try workspace.createSpace(name: "Elsewhere", theme: .green, profileID: other.id)
        let first = try XCTUnwrap(workspace.spaces.first)
        let a = workspace.openTab(url: pageURL("e02020", "A"), in: first, load: true)
        let b = workspace.openTab(url: pageURL("20a020", "B"), in: second, load: false)
        workspace.setSelectedItem(a.id, in: first)
        workspace.setSelectedItem(b.id, in: second)
        browser.switchToSpace(first.id)
        let target = try XCTUnwrap(b.tab as? WebKitTab)
        browser.switchToSpace(second.id, animated: true)
        XCTAssertTrue(isInPreview(target, browser))
        do { let painted = await waitPainted(target); XCTAssertTrue(painted) }
        let requests = fixtureServer.requestCount(matchingPath: "/instant/page")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertTrue(isInCard(target, browser))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/instant/page"), requests)
        do { let rgb = try await centerColor(of: try XCTUnwrap(target.webView)); XCTAssertTrue(isMostly(rgb, "20a020")) }
    }

    func scenarioTargetsThatArentAPlainTabHaveNoPagePreview() async throws {
        let (browser, spaces, _) = try await spacesWithTabs(count: 2, loaded: false)
        let workspace = try workspace
        let easel = workspace.newEasel(in: spaces[1])
        workspace.setSelectedItem(easel.id, in: spaces[1])
        browser.switchToSpace(spaces[1].id, animated: true)
        XCTAssertTrue(browser.spaceSlide.isActive)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
    }

    // MARK: Swipe

    private func scroll(_ window: NSWindow, at point: NSPoint, dx: Int32, phase: Int64) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)
        else { return XCTFail("event") }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
    }

    /// A swipe: the claim wakes the target before any progress; the live page follows the fingers; letting go
    /// settles it into the card.
    func scenarioSwipeWakesTheTargetAtTheClaimAndShowsItsPageWhileFollowingTheFingers() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 2, loaded: false)
        browser.selectTab(id: tabs[0][0].id)
        let target = tabs[1][0]
        XCTAssertNil(target.webView)
        let sidebar = browser.rootView.sidebar
        let point = sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
        scroll(window, at: point, dx: -4, phase: 1)
        scroll(window, at: point, dx: -8, phase: 2)
        scroll(window, at: point, dx: -8, phase: 2)
        XCTAssertNotNil(target.webView, "woken when the swipe was claimed")
        for _ in 0..<6 { scroll(window, at: point, dx: -10, phase: 2) }
        let container = browser.rootView.container
        XCTAssertTrue(container.hasSpacePreview)
        XCTAssertTrue(isInPreview(target, browser))
        XCTAssertGreaterThan(container.spacePreviewOpacity, 0)
        do { let painted = await waitPainted(target); XCTAssertTrue(painted) }
        let requests = fixtureServer.requestCount(matchingPath: "/instant/page")
        for _ in 0..<12 { scroll(window, at: point, dx: -10, phase: 2) }
        scroll(window, at: point, dx: 0, phase: 4)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertTrue(isInCard(target, browser))
        XCTAssertFalse(container.hasSpacePreview)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/instant/page"), requests)
    }

    // MARK: Metrics (after)

    /// The same states as the "before" measurements, but through an animated switch. `landed_ms` is when the slide
    /// landed (the real clock, 0.18 s tokens), `presented_ms` when the target's web view next reported a presentation
    /// update relative to the switch call, `painted_at_landing` whether the page had loaded by then.
    func scenarioMeasureSlideAfterWarming() async throws {
        SpaceSlideController.holdsClock = false
        SpaceSlideController.animationOverride = AereMotion.Timing.spaceSlide
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 2, loaded: false)
        let target = tabs[1][0]
        browser.selectTab(id: tabs[0][0].id)
        _ = await waitPainted(tabs[0][0])

        func run(_ name: String, prepare: () async throws -> Void) async throws {
            browser.switchToSpace(spaces[0].id)
            try await prepare()
            let start = now()
            browser.switchToSpace(spaces[1].id, animated: true)
            let landed = await waitUntil(timeout: 5, pollIntervalMilliseconds: 2) { browser.currentSpaceID == spaces[1].id }
            XCTAssertTrue(landed)
            let landedAt = now() - start
            let paintedAtLanding = !target.state.isLoading && !target.state.title.isEmpty
            let times = try await timeSwitchAfterLanding(target, start: start)
            print(String(format: "INSTANT-SWITCH-METRIC after %@ landed_ms=%.1f painted_at_landing=%@ presented_ms=%.1f rendered_ms=%.1f",
                         name, landedAt, paintedAtLanding ? "yes" : "no", times.presented, times.rendered))
        }
        try await run("never-woken") {}
        try await run("warm-neighbour-hidden-1s") {
            browser.warmNeighboursNow()
            try await Task.sleep(for: .seconds(1))
        }
        try await run("hibernated-then-slide") {
            target.hibernate()
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func timeSwitchAfterLanding(_ tab: WebKitTab, start: Double) async throws -> SwitchTimes {
        var times = SwitchTimes()
        let ok = await waitUntil(timeout: 10, pollIntervalMilliseconds: 2) { !tab.state.isLoading && !tab.state.title.isEmpty }
        XCTAssertTrue(ok)
        let web = try XCTUnwrap(tab.webView)
        let at: Double = await withCheckedContinuation { continuation in
            var resumed = false
            web.afterNextPresentationUpdate {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: self.now())
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: -1)
            }
        }
        times.presented = at < 0 ? -1 : at - start
        _ = try? await evaluateJavaScript("new Promise(r => requestAnimationFrame(() => r(1)))", in: web)
        times.rendered = now() - start
        return times
    }

    /// WebContent memory with the current Space's tab only (before) and with both neighbours warm (after).
    func scenarioMeasureMemoryOfWarmNeighbours() async throws {
        let (browser, spaces, tabs) = try await spacesWithTabs(count: 3, loaded: false, tabsPerSpace: 10)
        browser.switchToSpace(spaces[1].id)
        let selected = try XCTUnwrap(tabs[1][0])
        selected.wake()
        _ = await waitPainted(selected)
        tabs[0][0].hibernate()  // the first Space was current at the start (its tab woke); a restored launch has it unloaded
        func footprint(_ pid: Int32) -> UInt64 {
            var info = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
            return result == 0 ? info.ri_phys_footprint : 0
        }
        func total(_ list: [WebKitTab]) -> Double {
            var seen = Set<Int32>()
            var bytes: UInt64 = 0
            for tab in list {
                guard let pid = (tab.webView?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, seen.insert(pid).inserted else { continue }
                bytes += footprint(pid)
            }
            return Double(bytes) / 1_048_576
        }
        let all = tabs.flatMap { $0 }
        try await Task.sleep(for: .milliseconds(500))
        let before = total(all)
        let loadedBefore = all.filter { $0.webView != nil }.count
        browser.warmNeighboursNow()
        let ok = await waitUntil(timeout: 10) { tabs[0][0].state.title.hasPrefix("S") && tabs[2][0].state.title.hasPrefix("S") && !tabs[0][0].state.isLoading && !tabs[2][0].state.isLoading }
        XCTAssertTrue(ok)
        try await Task.sleep(for: .milliseconds(500))
        let after = total(all)
        let loadedAfter = all.filter { $0.webView != nil }.count
        print(String(format: "INSTANT-SWITCH-METRIC memory 3 Spaces x 10 tabs: loaded_before=%d webcontent_before_mb=%.1f loaded_after=%d webcontent_after_mb=%.1f", loadedBefore, before, loadedAfter, after))
        XCTAssertEqual(loadedAfter - loadedBefore, 2, "exactly the two neighbours' selected tabs were woken")
    }
}
