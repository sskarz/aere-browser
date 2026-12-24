@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// Performance budgets and memory (M17): tab switch latency, hidden background tabs and an idle app, refresh-rate setting, link windows, memory-pressure unloading, 30 hibernating tabs, loading marks. M17-METRIC lines and budgets unchanged.
@MainActor
final class PerformanceE2ETests: AereE2ETestCase {
    // MARK: Tests

    /// Tab switch latency budget; windows opened for links don't load the old selection first.
    ///
    /// Merged from: PerformanceBudgetE2ETests.testTabSwitchLatency, PerformanceBudgetE2ETests.testWindowsOpenedForLinksDontLoadTheOldSelectionFirst.
    /// Guards lessons: #260.
    func testTabSwitchLatencyAndLinkWindowsDontLoadTheOldSelection() async throws {
        try await scenario("PerformanceBudgetE2ETests.testTabSwitchLatency") {
            try await self.pb_TabSwitchLatency()
        }
        try await scenario("PerformanceBudgetE2ETests.testWindowsOpenedForLinksDontLoadTheOldSelectionFirst") {
            try self.resetScenarioState()
            try await self.pb_WindowsOpenedForLinksDontLoadTheOldSelectionFirst()
        }
    }

    /// Hidden background tabs and an idle app; the refresh-rate setting reaches web views and the RAF rate.
    ///
    /// Merged from: PerformanceBudgetE2ETests.testBackgroundTabsAreOutOfTheWindowAndTheAppIdles, PerformanceBudgetE2ETests.testRefreshRateSettingReachesWebViewsAndRAFRate.
    func testBackgroundTabsIdleAndTheRefreshRateSetting() async throws {
        try await scenario("PerformanceBudgetE2ETests.testBackgroundTabsAreOutOfTheWindowAndTheAppIdles") {
            try await self.pb_BackgroundTabsAreOutOfTheWindowAndTheAppIdles()
        }
        try await scenario("PerformanceBudgetE2ETests.testRefreshRateSettingReachesWebViewsAndRAFRate") {
            try self.resetScenarioState()
            try await self.pb_RefreshRateSettingReachesWebViewsAndRAFRate()
        }
    }

    /// Batch sizes; pressure unloads least recently used background tabs; never shown or busy tabs; reaches incognito.
    ///
    /// Merged from: MemoryPressureSmokeE2ETests.testBatchSizes, MemoryPressureSmokeE2ETests.testPressureUnloadsLeastRecentlyUsedBackgroundTabsInBatches, MemoryPressureSmokeE2ETests.testPressureNeverUnloadsShownOrBusyTabs, MemoryPressureSmokeE2ETests.testPressureReachesIncognitoTabs.
    func testMemoryPressureUnloadsInBatchesNeverShownOrBusyTabs() async throws {
        scenario("MemoryPressureSmokeE2ETests.testBatchSizes") {
            defer { try? self.endSimulatedMemoryPressure() }
            self.mpr_BatchSizes()
        }
        try await scenario("MemoryPressureSmokeE2ETests.testPressureUnloadsLeastRecentlyUsedBackgroundTabsInBatches") {
            try self.resetScenarioState()
            defer { try? self.endSimulatedMemoryPressure() }
            try await self.mpr_PressureUnloadsLeastRecentlyUsedBackgroundTabsInBatches()
        }
        try await scenario("MemoryPressureSmokeE2ETests.testPressureNeverUnloadsShownOrBusyTabs") {
            try self.resetScenarioState()
            defer { try? self.endSimulatedMemoryPressure() }
            try await self.mpr_PressureNeverUnloadsShownOrBusyTabs()
        }
        try await scenario("MemoryPressureSmokeE2ETests.testPressureReachesIncognitoTabs") {
            try self.resetScenarioState()
            defer { try? self.endSimulatedMemoryPressure() }
            try await self.mpr_PressureReachesIncognitoTabs()
        }
    }

    /// 30 tabs hibernate and release their web views and processes; the loading mark stops ticking when loading ends.
    ///
    /// Merged from: MemoryBatteryE2ETests.testThirtyTabsHibernateAndReleaseTheirWebViewsAndProcesses, MemoryBatteryE2ETests.testLoadingMarkStopsTickingWhenLoadingEnds.
    func testThirtyTabsHibernateAndLoadingMarksStop() async throws {
        try await scenario("MemoryBatteryE2ETests.testThirtyTabsHibernateAndReleaseTheirWebViewsAndProcesses") {
            try await self.mb_ThirtyTabsHibernateAndReleaseTheirWebViewsAndProcesses()
        }
        try await scenario("MemoryBatteryE2ETests.testLoadingMarkStopsTickingWhenLoadingEnds") {
            try self.resetScenarioState()
            try await self.mb_LoadingMarkStopsTickingWhenLoadingEnds()
        }
    }

    /// Runs every old class's teardown once more: a failed assertion aborts the test before the scenario's `defer`.
    override func tearDownWithError() throws {
        try? endSimulatedMemoryPressure()
        resetIdleTabHooks()
        try super.tearDownWithError()
    }

    // MARK: Per-scenario setup / teardown (the old classes' overrides)

    private func endSimulatedMemoryPressure() throws {
        (unloader.source as? SimulatedMemoryPressureSource)?.simulate(.normal)
    }

    // MARK: - From PerformanceBudgetE2ETests

    // M17 performance budgets. Each test prints `M17-METRIC …` lines with what it measured; the budgets are generous
    // (a Debug build on a busy machine must still pass) so they only catch a regression of an order of magnitude, never
    // noise. The numbers to compare between builds are the printed ones.

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2]
            : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    private func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    /// CPU time (user + system) of this process so far, in nanoseconds.
    private func processCPUNanoseconds() -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { return 0 }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    private func openLoadedTabs(_ count: Int, in browser: BrowserWindowController) async throws -> [WebKitTab] {
        var tabs: [WebKitTab] = []
        for i in 0..<count {
            let tab = browser.openTab(url: fixtureURL("/page-a?title=Perf\(i)"), inBackground: i > 0)
            tabs.append(try XCTUnwrap(tab as? WebKitTab))
        }
        let loaded = await waitUntil(timeout: 30) {
            tabs.allSatisfy { !$0.state.isLoading && $0.state.title.hasPrefix("Perf") }
        }
        XCTAssertTrue(loaded, "\(count) tabs loaded")
        return tabs
    }

    private func allMarks(in window: NSWindow) -> [AereBrowserMarkView] {
        var found: [AereBrowserMarkView] = []
        func walk(_ view: NSView) {
            if let mark = view as? AereBrowserMarkView { found.append(mark) }
            view.subviews.forEach(walk)
        }
        if let root = window.contentView { walk(root) }
        return found
    }

    /// Tab switch: the time from `selectTab` to the new page being in the window and the window drawn (sidebar
    /// rows, page card, header and bindings all updated), over 40 switches between 20 loaded tabs.
    private func pb_TabSwitchLatency() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let tabs = try await openLoadedTabs(20, in: browser)
        try await Task.sleep(for: .milliseconds(300))

        var samples: [Double] = []
        for step in 0..<40 {
            let tab = tabs[(step * 7 + 3) % tabs.count]
            let start = DispatchTime.now().uptimeNanoseconds
            browser.selectTab(id: tab.id)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            samples.append(milliseconds(since: start))
            XCTAssertTrue(tab.webView?.window === window, "The selected tab's page is in the window")
            // Let the run loop turn (observation callbacks, WebKit's own updates) between switches.
            try await Task.sleep(for: .milliseconds(20))
        }
        let med = median(samples)
        let worst = samples.max() ?? 0
        print(String(format: "M17-METRIC tab-switch: tabs=%d switches=%d medianMs=%.2f maxMs=%.2f", tabs.count,
                     samples.count, med, worst))
        XCTAssertLessThan(med, 250, "Median tab switch (Debug build) stays far below a quarter second")
    }

    /// Launching from a link loads the link first: a window opened for links doesn't load the Space's previously
    /// selected tab, and restored windows' selections wait until `wakeSelection()` (the app calls it half a second
    /// after the links started). Without links both load as before.
    private func pb_WindowsOpenedForLinksDontLoadTheOldSelectionFirst() async throws {
        let browser = try browser
        let app = AereAppController.shared
        let opened = try await openTabAndWait(fixtureURL("/page-a?title=OldSelection"))
        let old = try XCTUnwrap(opened as? WebKitTab)
        // The first window shows another tab (a window keeps the one it shows loaded); the Space still remembers the old one.
        _ = try await openTabAndWait(fixtureURL("/page-a?title=Shown"))
        browser.workspace.setSelectedItem(old.id, in: browser.currentSpace)
        old.hibernate()
        XCTAssertFalse(old.isLoaded)

        // A new window for a link: the link's tab loads and is selected; the old selection stays unloaded.
        let second = try XCTUnwrap(app.openBrowserWindow(urls: [fixtureURL("/page-a?title=FromLink")]))
        let linkTab = try XCTUnwrap(second.selectedTab as? WebKitTab)
        let loaded = await waitForLoad(of: linkTab, title: "FromLink")
        XCTAssertTrue(loaded)
        XCTAssertNotEqual(linkTab.id, old.id)
        XCTAssertFalse(old.isLoaded, "The Space's old selection isn't loaded for a window opened for a link")
        second.window?.close()

        // A restored window that defers its selection shows it unloaded until woken. (The first window moves on to
        // another tab: one web view can only be in one window.)
        _ = try await openTabAndWait(fixtureURL("/page-a?title=Other"))
        XCTAssertFalse(old.isLoaded)
        let frame = CGRect(x: 160, y: 160, width: 900, height: 640)
        let record = WindowRecord(id: UUID(), spaceID: browser.currentSpace.id, frame: frame, selectedItemID: old.id,
                                  isSidebarCollapsed: false, isFullScreen: false)
        let restored = try XCTUnwrap(app.restoreWindows([record], wakesSelections: false).first)
        XCTAssertEqual(restored.selectedTab?.id, old.id)
        XCTAssertFalse(old.isLoaded, "Deferred: the restored selection isn't loaded yet")
        restored.wakeSelection()
        let woke = await waitForLoad(of: old, title: "OldSelection")
        XCTAssertTrue(woke, "…and loads when woken")
        XCTAssertTrue(old.webView?.window === restored.window, "…into the restored window's page card")
        restored.window?.close()
    }

    /// Background tabs are hidden from WebKit: only the selected tab's web view is visible in a window, so WebKit throttles
    /// the others' timers and stops rendering them. And the app process itself does (almost) nothing while idle with
    /// 20 tabs open: no loading marks ticking, no observation storms.
    private func pb_BackgroundTabsAreOutOfTheWindowAndTheAppIdles() async throws {
        let browser = try browser
        let tabs = try await openLoadedTabs(20, in: browser)
        browser.selectTab(id: tabs[5].id)
        try await Task.sleep(for: .milliseconds(500))

        let shown = tabs.filter { $0.webView?.shownWindow != nil }
        XCTAssertEqual(shown.map(\.id), [tabs[5].id], "Only the selected tab's page is shown")
        let seen = tabs.filter { $0.webView.map { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } == true }
        XCTAssertEqual(seen.map(\.id), [tabs[5].id], "The page left last is hidden, so WebKit slows it down too")
        let window = try mainWindow(of: browser)
        let ticking = allMarks(in: window).filter(\.hasDisplayLink)
        let where_ = ticking.map { mark -> String in
            var chain: [String] = []
            var view: NSView? = mark
            while let v = view, chain.count < 4 { chain.append(v.identifier?.rawValue ?? "\(type(of: v))"); view = v.superview }
            return "\(mark.mode)@" + chain.joined(separator: "<")
        }
        XCTAssertTrue(ticking.isEmpty, "No loading mark ticks once every page has loaded: \(where_)")

        let cpuBefore = processCPUNanoseconds()
        let start = DispatchTime.now().uptimeNanoseconds
        try await Task.sleep(for: .seconds(3))
        let seconds = milliseconds(since: start) / 1000
        let cpuPercent = Double(processCPUNanoseconds() - cpuBefore) / 1e9 / seconds * 100
        print(String(format: "M17-METRIC app-idle: tabs=%d seconds=%.1f appCPUPercent=%.2f", tabs.count, seconds,
                     cpuPercent))
        // The test process also runs XCTest and the fixture server; idle Aere itself is well under 1 %.
        XCTAssertLessThan(cpuPercent, 25, "The app process idles with 20 tabs open")
    }

    /// (M17 pass 2) Page rendering rate: requestAnimationFrame callbacks per second with "Match the display's refresh
    /// rate" on and off, for a new web view and for an open tab shown again after the change. Only the preference is
    /// asserted: the test host's windows are ordered back and the display may run at 60 Hz, so the measured rates are
    /// printed, not judged (on a 120 Hz display: on 120, off 60, an open tab follows the next time it is shown).
    private func pb_RefreshRateSettingReachesWebViewsAndRAFRate() async throws {
        guard WebKitTabEngine.webKitFeature(WebKitTabEngine.near60FPSFeatureKey) != nil else {
            throw XCTSkip("This WebKit has no PreferPageRenderingUpdatesNear60FPSEnabled feature")
        }
        let browser = try browser
        func rafRate(_ tab: BrowserTabHandle) async throws -> Double {
            browser.selectTab(id: tab.id)
            _ = try await js("""
                window.__aereRAF = null; (() => { let n = 0, t0 = null; const tick = (t) => { if (t0 === null) t0 = t;
                n++; if (t - t0 < 800) requestAnimationFrame(tick); else window.__aereRAF = 1000 * (n - 1) / (t - t0); };
                requestAnimationFrame(tick); })(); 0
                """, in: tab)
            var rate: Double?
            _ = await waitUntilAsync(timeout: 6) {
                rate = (try? await self.js("window.__aereRAF", in: tab)) as? Double
                return rate != nil
            }
            return rate ?? 0
        }
        func near60(_ tab: BrowserTabHandle) throws -> Bool? {
            WebKitTabEngine.prefersNear60FPS(try XCTUnwrap((tab as? WebKitTab)?.webPreferences))
        }
        XCTAssertTrue(AereSettings.shared.matchDisplayRefreshRate, "On by default")
        let a = try await openTabAndWait(fixtureURL("/page-a?title=FramesA"))
        XCTAssertEqual(try near60(a), false)
        let aOn = try await rafRate(a)

        AereSettings.shared.setMatchDisplayRefreshRate(false)
        XCTAssertEqual(try near60(a), true, "Applied to the open page's preferences")
        let b = try await openTabAndWait(fixtureURL("/page-a?title=FramesB"))
        XCTAssertEqual(try near60(b), true, "A new web view starts near 60 fps")
        let bOff = try await rafRate(b)
        let aAfterOff = try await rafRate(a)

        AereSettings.shared.setMatchDisplayRefreshRate(true)
        XCTAssertEqual(try near60(b), false)
        let bAfterOn = try await rafRate(b)
        let screenRate = browser.window?.screen?.maximumFramesPerSecond ?? 0
        print(String(format: "M17-METRIC raf: newOn=%.1fHz newOff=%.1fHz openOnThenOff=%.1fHz openOffThenOn=%.1fHz "
                     + "screenMaxFPS=%d", aOn, bOff, aAfterOff, bAfterOn, screenRate))
        XCTAssertGreaterThan(aOn, 0, "requestAnimationFrame ran")
    }

    // MARK: - From MemoryPressureSmokeE2ETests

    // (M17 pass 2) Unloading background tabs under memory pressure. The XCTest host's pressure source is simulated
    // (`SimulatedMemoryPressureSource`): these tests report warning / critical / normal through it and never cause
    // real memory pressure, and real pressure on this Mac never reaches a test's tabs.

    private var unloader: MemoryPressureUnloader { AereAppController.shared.memoryPressure }

    private var pressure: SimulatedMemoryPressureSource {
        get throws {
            try XCTUnwrap(unloader.source as? SimulatedMemoryPressureSource, "The test host uses a simulated source")
        }
    }

    private func mpr_pid(of tab: BrowserTabHandle) throws -> pid_t {
        let web = try webView(of: tab)
        return try XCTUnwrap((web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
    }

    private func isRunning(_ mpr_pid: pid_t) -> Bool { kill(mpr_pid, 0) == 0 }

    private func mpr_BatchSizes() {
        XCTAssertEqual(MemoryPressureUnloader.batchSize(eligible: 0, level: .critical), 0)
        XCTAssertEqual(MemoryPressureUnloader.batchSize(eligible: 7, level: .normal), 0)
        XCTAssertEqual(MemoryPressureUnloader.batchSize(eligible: 1, level: .warning), 1, "At least one")
        XCTAssertEqual(MemoryPressureUnloader.batchSize(eligible: 7, level: .warning), 2, "25 %, rounded up")
        XCTAssertEqual(MemoryPressureUnloader.batchSize(eligible: 40, level: .warning), 10)
        XCTAssertEqual(MemoryPressureUnloader.batchSize(eligible: 5, level: .critical), 3, "50 %, rounded up")
        XCTAssertEqual(MemoryPressureUnloader.batchSize(eligible: 40, level: .critical), 20)
    }

    /// Warning unloads a quarter of the background tabs, least recently used first; critical half of the rest; normal
    /// stops it. An unloaded tab's web process ends, and the tab loads again (same page) when it is shown.
    private func mpr_PressureUnloadsLeastRecentlyUsedBackgroundTabsInBatches() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let pressure = try pressure
        let browser = try browser
        let workspace = try workspace
        var tabs: [BrowserTabHandle] = []
        for n in 0..<8 { tabs.append(try await openTabAndWait(fixtureURL("/page-a?title=Tab\(n)"))) }
        XCTAssertEqual(browser.selectedTabID, tabs[7].id)
        // Recency on purpose not the opening order: least recently used first.
        let leastRecentFirst = [3, 1, 5, 0, 6, 2, 4]
        for (rank, index) in leastRecentFirst.enumerated() {
            try XCTUnwrap(workspace.items[tabs[index].id]).lastActiveAt = Date(timeIntervalSinceNow: -1000 + Double(rank))
        }
        XCTAssertEqual(Set(workspace.memoryPressureCandidates().map(\.id)), Set(leastRecentFirst.map { tabs[$0].id }))
        let pid3 = try mpr_pid(of: tabs[3])
        XCTAssertTrue(isRunning(pid3))

        pressure.simulate(.warning)
        XCTAssertEqual(unloader.level, .warning)
        let first = await waitUntil(timeout: 5) { !tabs[3].isLoaded && !tabs[1].isLoaded }
        XCTAssertTrue(first, "Warning: 25 % of 7 background tabs (2), the least recently used")
        try await Task.sleep(for: .milliseconds(300))
        for index in [5, 0, 6, 2, 4, 7] { XCTAssertTrue(tabs[index].isLoaded, "Tab\(index) stays loaded") }
        // A batch's tabs answer `checkCanHibernate` asynchronously, so they are recorded in any order.
        XCTAssertEqual(Set(unloader.unloads.map(\.itemID)), [tabs[3].id, tabs[1].id])
        XCTAssertEqual(unloader.unloads.map(\.level), [.warning, .warning])
        XCTAssertTrue(tabs[3].state.isHibernated, "Unloaded through the hibernation path")
        XCTAssertEqual(tabs[3].state.title, "Tab3", "The sidebar keeps its title")
        let ended = await waitUntil(timeout: 10) { !self.isRunning(pid3) }
        XCTAssertTrue(ended, "The unloaded tab's web content process ends")

        pressure.simulate(.critical)
        let second = await waitUntil(timeout: 5) { !tabs[5].isLoaded && !tabs[0].isLoaded && !tabs[6].isLoaded }
        XCTAssertTrue(second, "Critical: 50 % of the 5 left (3), the next least recently used")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(tabs[2].isLoaded)
        XCTAssertTrue(tabs[4].isLoaded)
        XCTAssertTrue(tabs[7].isLoaded, "The selected tab is never unloaded")
        XCTAssertEqual(unloader.unloads.count, 5)

        pressure.simulate(.normal)
        XCTAssertEqual(unloader.level, .normal)
        let batches = unloader.batchCount
        unloader.unloadBatch()
        XCTAssertEqual(unloader.batchCount, batches, "Nothing is unloaded at normal pressure")
        XCTAssertTrue(tabs[2].isLoaded)

        browser.selectTab(id: tabs[3].id)
        XCTAssertTrue(tabs[3].isLoaded, "Showing an unloaded tab loads it again")
        let back = await waitForLoad(of: tabs[3], title: "Tab3")
        XCTAssertTrue(back)
        XCTAssertFalse(tabs[3].state.isHibernated)
    }

    /// Shown tabs (selected and every Split View pane), a tab with an open JS dialog, a password or address save
    /// banner waiting, and a tab playing audio stay loaded, however high the pressure.
    private func mpr_PressureNeverUnloadsShownOrBusyTabs() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let pressure = try pressure
        let browser = try browser
        let workspace = try workspace
        let app = AereAppController.shared
        let plain = try await openTabAndWait(fixtureURL("/page-a?title=Plain"))
        let dialog = try await openTabAndWait(fixtureURL("/page-a?title=Dialog"))
        let password = try await openTabAndWait(fixtureURL("/page-a?title=Password"))
        let address = try await openTabAndWait(fixtureURL("/page-a?title=Address"))
        let audio = try await openTabAndWait(fixtureURL("/page-a?title=Audio"))
        let paneA = try await openTabAndWait(fixtureURL("/page-a?title=PaneA"))
        let paneB = try await openTabAndWait(fixtureURL("/page-a?title=PaneB"))
        browser.selectTab(id: paneA.id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(paneB.id), in: browser)
        XCTAssertEqual(workspace.selectedItemIDs, [paneA.id, paneB.id], "Both panes are shown")

        // A JavaScript alert in a background tab.
        _ = try await evaluateJavaScript("setTimeout(() => alert('Still here'), 0); 0", in: webView(of: dialog))
        let alerted = await waitUntil(timeout: 5) { dialog.state.pendingPrompt != nil }
        XCTAssertTrue(alerted)
        // Save banners, offered the way the page script's submit messages offer them.
        let origin = try XCTUnwrap(fixtureURL("/").absoluteString.dropLast().description)
        let passwords = try XCTUnwrap(app.passwords)
        passwords.tab(try XCTUnwrap(password as? WebKitTab), didSubmitLogin: "pressure", password: "memory-test-1", origin: origin)
        let offered = await waitUntil(timeout: 5) { password.state.passwordOffer != nil }
        XCTAssertTrue(offered)
        let addresses = try XCTUnwrap(app.addresses)
        addresses.tab(try XCTUnwrap(address as? WebKitTab),
                      didSubmitAddress: [.name: "Ada Lovelace", .street: "1 Bench Street", .city: "London",
                                         .postalCode: "N1 1AA"], optOut: false, origin: origin)
        let addressOffered = await waitUntil(timeout: 5) { address.state.addressOffer != nil }
        XCTAssertTrue(addressOffered)
        // WebKit's `_isPlayingAudio`, as the tab's observer reports it (the fixture's real audio is covered by
        // HibernationArchiveSmokeE2ETests.testPlayingMediaKeepsATabAwake; checkCanHibernate asks WebKit too).
        audio.state.isPlayingAudio = true

        XCTAssertEqual(workspace.memoryPressureCandidates().map(\.id), [plain.id])
        pressure.simulate(.critical)
        let unloaded = await waitUntil(timeout: 5) { !plain.isLoaded }
        XCTAssertTrue(unloaded)
        pressure.simulate(.normal)
        pressure.simulate(.critical)
        try await Task.sleep(for: .milliseconds(500))
        for tab in [dialog, password, address, audio, paneA, paneB] {
            XCTAssertTrue(tab.isLoaded, "\(tab.state.title) stays loaded")
        }
        XCTAssertEqual(unloader.unloads.map(\.itemID), [plain.id])

        // Once the alert is answered and the audio stops, those tabs may go too.
        pressure.simulate(.normal)
        dialog.state.pendingPrompt?.resolve(accepted: true, answered: true)
        let answered = await waitUntil(timeout: 5) { dialog.state.pendingPrompt == nil }
        XCTAssertTrue(answered)
        audio.state.isPlayingAudio = false
        XCTAssertEqual(Set(workspace.memoryPressureCandidates().map(\.id)), [dialog.id, audio.id])
        pressure.simulate(.critical)
        let one = await waitUntil(timeout: 5) { !dialog.isLoaded || !audio.isLoaded }
        XCTAssertTrue(one, "Critical: 50 % of 2 → 1")
        pressure.simulate(.critical)
        let rest = await waitUntil(timeout: 5) { !dialog.isLoaded && !audio.isLoaded }
        XCTAssertTrue(rest, "Another critical report unloads the other")
        XCTAssertTrue(password.isLoaded)
        XCTAssertTrue(address.isLoaded)
        password.state.passwordOffer?.respond(.notNow)
        address.state.addressOffer?.respond(.notNow)
    }

    /// Incognito windows' tabs count too (hibernation already frees them; their history stays in memory only), in
    /// one least-recently-used order with the profile's tabs.
    private func mpr_PressureReachesIncognitoTabs() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let pressure = try pressure
        let workspace = try workspace
        let normal = try await openTabAndWait(fixtureURL("/page-a?title=Normal"))
        _ = try await openTabAndWait(fixtureURL("/page-a?title=NormalFront"))
        let incognito = AereAppController.shared.openIncognitoWindow()
        let hidden = incognito.openTab(url: fixtureURL("/page-a?title=Hidden"))
        let hiddenLoaded = await waitForLoad(of: hidden, title: "Hidden")
        XCTAssertTrue(hiddenLoaded)
        let front = incognito.openTab(url: fixtureURL("/page-a?title=Front"))
        let frontLoaded = await waitForLoad(of: front, title: "Front")
        XCTAssertTrue(frontLoaded)
        XCTAssertEqual(incognito.selectedTabID, front.id)
        XCTAssertTrue(AereAppController.shared.openWorkspaces.contains { $0 === incognito.workspace })
        try XCTUnwrap(incognito.workspace.items[hidden.id]).lastActiveAt = Date(timeIntervalSinceNow: -500)
        try XCTUnwrap(workspace.items[normal.id]).lastActiveAt = Date(timeIntervalSinceNow: -100)

        pressure.simulate(.warning)
        let first = await waitUntil(timeout: 5) { !hidden.isLoaded }
        XCTAssertTrue(first, "Warning, 2 eligible → 1: the incognito tab, used longest ago")
        XCTAssertTrue(normal.isLoaded)
        XCTAssertTrue(front.isLoaded)
        pressure.simulate(.critical)
        let second = await waitUntil(timeout: 5) { !normal.isLoaded }
        XCTAssertTrue(second)
        XCTAssertTrue(front.isLoaded, "Each window's selected tab stays")
        pressure.simulate(.normal)
        incognito.selectTab(id: hidden.id)
        let back = await waitForLoad(of: hidden, title: "Hidden")
        XCTAssertTrue(back, "An unloaded incognito tab comes back from its in-memory history")
        incognito.window?.close()
    }

    // MARK: - From MemoryBatteryE2ETests

    // M7 memory sanity: 30 tabs, then a hibernation sweep. Measures (and prints as `M7-METRIC`) live web views,
    // live WebContent processes and their summed physical footprint before and after, and checks that hibernated
    // tabs really release their web view and process. Numbers are machine-dependent; only the releases are asserted.

    private func mb_pid(of tab: WebKitTab) -> Int32? {
        (tab.webView?.value(forKey: "_webProcessIdentifier") as? Int32).flatMap { $0 > 0 ? $0 : nil }
    }

    private func isAlive(_ mb_pid: Int32) -> Bool { Darwin.kill(mb_pid, 0) == 0 }

    /// phys_footprint of a process (what Activity Monitor calls Memory), in bytes.
    private func footprint(_ mb_pid: Int32) -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(mb_pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : 0
    }

    private func megabytes(_ bytes: UInt64) -> String { String(format: "%.1f", Double(bytes) / 1_048_576) }

    private func mb_ThirtyTabsHibernateAndReleaseTheirWebViewsAndProcesses() async throws {
        // The default threshold (30 minutes): nothing hibernates on its own while the 30 tabs load.
        let browser = try browser
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        var tabs: [WebKitTab] = []
        for i in 0..<30 {
            let tab = browser.openTab(url: fixtureURL("/page-a?title=Tab\(i)"), inBackground: i > 0)
            tabs.append(try XCTUnwrap(tab as? WebKitTab))
        }
        let allLoaded = await waitUntil(timeout: 30) {
            tabs.allSatisfy { !$0.state.isLoading && $0.state.title.hasPrefix("Tab") }
        }
        XCTAssertTrue(allLoaded, "30 tabs loaded")
        try await Task.sleep(for: .milliseconds(500))

        let pidsBefore = Set(tabs.compactMap(mb_pid(of:)))
        let liveBefore = engine.openTabs.filter { $0.webView != nil }.count
        let footprintBefore = pidsBefore.reduce(UInt64(0)) { $0 + footprint($1) }
        let appBefore = footprint(getpid())
        print("M7-METRIC memory before: webViews=\(liveBefore) webContentProcesses=\(pidsBefore.count) webContentFootprint=\(megabytes(footprintBefore))MB appFootprint=\(megabytes(appBefore))MB")
        XCTAssertEqual(liveBefore, 30)
        XCTAssertGreaterThanOrEqual(pidsBefore.count, 2)

        // Everything but the selected tab is idle past the threshold.
        browser.selectTab(id: tabs[0].id)
        browser.workspace.hibernationSweep(now: Date().addingTimeInterval(2 * browser.workspace.hibernationThreshold))
        let hibernated = await waitUntil(timeout: 10) { tabs.dropFirst().allSatisfy { $0.webView == nil } }
        XCTAssertTrue(hibernated, "29 tabs hibernated")
        XCTAssertNotNil(tabs[0].webView, "The selected tab stays live")
        XCTAssertTrue(tabs.dropFirst().allSatisfy(\.state.isHibernated))

        let keptPID = mb_pid(of: tabs[0])
        let released = pidsBefore.subtracting(keptPID.map { [$0] } ?? [])
        let exited = await waitUntil(timeout: 10) { released.allSatisfy { !self.isAlive($0) } }
        let stillAlive = released.filter(isAlive)
        let liveAfter = engine.openTabs.filter { $0.webView != nil }.count
        let footprintAfter = (keptPID.map { footprint($0) } ?? 0) + stillAlive.reduce(UInt64(0)) { $0 + footprint($1) }
        let appAfter = footprint(getpid())
        print("M7-METRIC memory after: webViews=\(liveAfter) webContentProcessesAlive=\(stillAlive.count + (keptPID == nil ? 0 : 1)) webContentFootprint=\(megabytes(footprintAfter))MB appFootprint=\(megabytes(appAfter))MB exitedWithin10s=\(exited)")
        XCTAssertEqual(liveAfter, 1)
        XCTAssertTrue(exited, "The hibernated tabs' WebContent processes exit (\(stillAlive.count) still alive)")

        // A hibernated tab comes back on selection with its page.
        browser.selectTab(id: tabs[17].id)
        let woke = await waitForLoad(of: tabs[17], title: "Tab17")
        XCTAssertTrue(woke)
        XCTAssertNotNil(tabs[17].webView)
    }

    private func mb_LoadingMarkStopsTickingWhenLoadingEnds() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView)
        let mark = pill.indicator
        let hanging = browser.openTab(url: fixtureURL("/hang"))
        let requested = await fixtureServer.waitForRequest(matchingPath: "/hang")
        XCTAssertTrue(requested)
        let animating = await waitUntil { mark.isAnimating && mark.hasDisplayLink }
        XCTAssertTrue(animating, "The mark animates while a page loads")
        // A hidden ancestor (a collapsed sidebar) leaves the mark nothing to draw: no display link until it shows again.
        pill.isHidden = true
        XCTAssertTrue(mark.isAnimating && !mark.hasDisplayLink, "A hidden mark holds no display link while the page loads")
        pill.isHidden = false
        XCTAssertTrue(mark.hasDisplayLink, "…and ticks again once shown")
        hanging.stopLoading()
        let still = await waitUntil { !mark.isAnimating && !mark.hasDisplayLink }
        XCTAssertTrue(still, "…and its display link is gone as soon as loading ends (nothing ticks while idle)")
        browser.closeTab(id: hanging.id)
    }

}
