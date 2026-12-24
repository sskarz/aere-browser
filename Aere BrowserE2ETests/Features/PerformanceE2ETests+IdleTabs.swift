@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Many-tab idle) The background-tab budget and the glance rule (`BackgroundTabBudget`, docs/features/many-tab-idle.md).
/// Both are off under the XCTest host; each test turns them on with the real launch flags (`relaunchSession` arguments).
/// Real Workspace, real web views and fixture pages; the timers are the real ones, shortened by the flags.
@MainActor
extension PerformanceE2ETests {
    // MARK: Helpers

    private func idleSession(_ flags: [String]) {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"] + flags)
    }

    /// Resets every static hook this file sets (also at the end of a failed test: `tearDownWithError` calls it).
    func resetIdleTabHooks() {
        BackgroundTabBudget.shared.configuration = .off
        BackgroundTabBudget.shared.reset()
        BackgroundTabBudget.shared.stepTimeout = 4
        SpaceWarming.enabledUnderTests = false
    }

    /// How long a "nothing more sleeps" check waits after the moment a glanced tab could first be due: the glance
    /// rule's hidden time, its timer's tolerance (`BackgroundTabBudget.scheduleGlanceTimer`: 10 %, 0.05…2 s) and 0.5 s
    /// for the page's `checkCanSleep` answer. 0.5 s, not less: a kept tab leaves no record (only a slept one does), so
    /// there is no signal that the answer came, and on a loaded machine it takes longer than 0.2 s.
    private var glanceQuietSeconds: TimeInterval {
        let hidden = BackgroundTabBudget.shared.configuration.glanceHiddenSeconds
        return hidden + min(2, max(0.05, hidden * 0.1)) + 0.5 + SleepPictures.wait  // (and its picture)
    }

    private func loadedBackgroundTabs(_ workspace: Workspace) -> [SidebarItem] {
        let shown = workspace.selectedItemIDs
        return workspace.items.values.filter { $0.kind == .tab && $0.tab?.isLoaded == true && !shown.contains($0.id) }
    }

    private func openWK(_ url: URL) async throws -> WebKitTab {
        let tab = try await openTabAndWait(url)
        return try XCTUnwrap(tab as? WebKitTab)
    }

    private func openPages(_ names: [String]) async throws -> [WebKitTab] {
        var tabs: [WebKitTab] = []
        for name in names {
            tabs.append(try await openWK(fixtureURL("/page-a?title=\(name)")))
        }
        return tabs
    }

    // MARK: Budget

    /// The flags reach the budget; the N most recently used background tabs stay loaded, the older ones sleep through
    /// the hibernation path (title kept, interaction state saved); nothing is touched while the app is idle.
    func testBudgetKeepsTheMostRecentBackgroundTabsLoaded() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=3", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        XCTAssertEqual(AereLaunchOptions.current.backgroundTabs.budget, 3)
        XCTAssertEqual(BackgroundTabBudget.shared.configuration.budget, 3)
        let workspace = try workspace
        let tabs = try await openPages((0..<8).map { "B\($0)" })
        let settled = await waitUntil(timeout: 15) {
            tabs[0..<4].allSatisfy { !$0.isLoaded } && tabs[4...].allSatisfy(\.isLoaded)
        }
        XCTAssertTrue(settled, "Tabs 0-3 (least recently used) sleep; 4-6 and the shown 7 stay: \(tabs.map(\.isLoaded))")
        XCTAssertEqual(loadedBackgroundTabs(workspace).count, 3, "Exactly N background tabs stay loaded")
        for tab in tabs[0..<4] {
            XCTAssertTrue(tab.state.isHibernated)
            XCTAssertTrue(tab.state.title.hasPrefix("B"), "The sidebar keeps its title")
            XCTAssertNotNil(tab.savedInteractionState, "Back / forward saved")
        }
        let sleeps = BackgroundTabBudget.shared.sleeps
        XCTAssertEqual(Set(sleeps.map(\.itemID)), Set(tabs[0..<4].map(\.id)))
        XCTAssertTrue(sleeps.allSatisfy { $0.reason == .budget })
        // Idle: no further checks, no sleeps, nothing woken.
        let checks = BackgroundTabBudget.shared.budgetChecks
        // Kept: "nothing polls while idle" is the behaviour under test, over a real interval.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(BackgroundTabBudget.shared.budgetChecks, checks, "No polling timer")
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.count, 4)
        XCTAssertTrue(tabs[4...].allSatisfy(\.isLoaded))
    }

    /// Off by default under the test host: many tabs stay loaded and nothing is scheduled; `=0` is off too.
    func testBudgetAndGlanceAreOffByDefaultUnderTheHostAndWithZero() async throws {
        defer { resetIdleTabHooks() }
        idleSession([])
        XCTAssertEqual(AereLaunchOptions.current.backgroundTabs, .off)
        var tabs = try await openPages((0..<6).map { "D\($0)" })
        // Kept: the budget's own check delay (`Configuration.off.delay`, 1.5 s) is the wait.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(tabs.allSatisfy(\.isLoaded), "Nothing sleeps unasked")
        XCTAssertEqual(BackgroundTabBudget.shared.budgetChecks, 0)
        idleSession(["--background-tab-budget=0", "--glance-hibernate-seconds=0"])
        XCTAssertFalse(BackgroundTabBudget.shared.configuration.isActive)
        tabs = try await openPages((0..<6).map { "Z\($0)" })
        // Kept: as above.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(tabs.allSatisfy(\.isLoaded))
        XCTAssertEqual(BackgroundTabBudget.shared.budgetChecks, 0)
        // The real app's defaults are on.
        let real = BackgroundTabBudget.Configuration.parse(arguments: [], underTests: false)
        XCTAssertEqual(real, .appDefault)
        XCTAssertTrue(real.isActive)
    }

    /// A woken tab restores its scroll position and its back / forward list (goBack returns to the earlier page).
    func testASleptTabWakesWithItsScrollAndHistory() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        let first = try await openWK(fixtureURL("/page-a?title=First"))
        first.load(fixtureURL("/long-scroll"))
        let second = await waitForLoad(of: first, title: "Long Scroll")
        XCTAssertTrue(second)
        _ = try await evaluateJavaScript("window.scrollTo(0, 2200); 0", in: webView(of: first))
        let scrolled = await waitUntilAsync {
            ((try? await self.evaluateJavaScript("Math.round(window.scrollY)", in: self.webView(of: first)) as? Int) ?? 0) == 2200
        }
        XCTAssertTrue(scrolled)
        _ = try await openPages(["Other1", "Other2"])
        let slept = await waitUntil(timeout: 10) { !first.isLoaded }
        XCTAssertTrue(slept, "Over budget: the oldest background tab sleeps")
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.first?.itemID, first.id)

        browser.selectTab(id: first.id)
        let woke = await waitForLoad(of: first, title: "Long Scroll")
        XCTAssertTrue(woke, "Selecting it wakes it")
        XCTAssertTrue(first.isLoaded)
        let restored = await waitUntilAsync(timeout: 10) {
            ((try? await self.evaluateJavaScript("Math.round(window.scrollY)", in: self.webView(of: first)) as? Int) ?? 0) == 2200
        }
        XCTAssertTrue(restored, "The scroll position comes back")
        XCTAssertTrue(first.state.canGoBack, "The back / forward list comes back")
        first.goBack()
        let back = await waitForLoad(of: first, title: "First")
        XCTAssertTrue(back, "goBack returns to the earlier page")
    }

    /// A background tab that finishes loading without ever being shown counts toward the budget and is checked when it
    /// has loaded.
    func testBackgroundTabsThatFinishLoadingAreBudgeted() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=2", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        _ = try await openPages(["Front"])
        var tabs: [WebKitTab] = []
        for n in 0..<6 {
            tabs.append(try XCTUnwrap(browser.openTab(url: fixtureURL("/page-a?title=Back\(n)"), inBackground: true) as? WebKitTab))
            // Kept: staggered openings are the scenario.
            try await Task.sleep(for: .milliseconds(20))
        }
        let settled = await waitUntil(timeout: 20) { tabs.filter(\.isLoaded).count == 2 && tabs.allSatisfy { !$0.state.isLoading } }
        XCTAssertTrue(settled, "Six background tabs, budget 2: \(tabs.map(\.isLoaded))")
        XCTAssertTrue(tabs[4].isLoaded && tabs[5].isLoaded, "The newest stay")
    }

    // MARK: Glance

    /// A tab shown for less than the visible threshold sleeps after the short hidden time; one watched longer does not;
    /// a glanced tab holding typed form text stays (the timer retries later, it does not spin).
    func testAGlancedAtTabSleepsSoonerThanOneThatWasWatched() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=0", "--glance-hibernate-seconds=1.5", "--glance-visible-seconds=1.5"])
        let browser = try browser
        let glanced = try await openWK(fixtureURL("/page-a?title=Glanced"))
        let typed = try await openWK(fixtureURL("/form"))
        try await setInputValue("#name-input", "typed by the user", in: typed)
        let watched = try await openWK(fixtureURL("/page-a?title=Watched"))
        // Kept, as the scenario: shown longer than the visible threshold (`--glance-visible-seconds=1.5`) + 0.5 s.
        try await Task.sleep(for: .seconds(2))
        let front = try await openWK(fixtureURL("/page-a?title=Front"))
        let slept = await waitUntil(timeout: 10) { !glanced.isLoaded }
        XCTAssertTrue(slept, "Shown briefly, then hidden 1.5 s: asleep")
        // Watched was hidden when Front opened, before `slept`: had the glance rule taken it, it would be asleep by now.
        try await Task.sleep(for: .seconds(glanceQuietSeconds))
        XCTAssertTrue(watched.isLoaded, "Watched for 2 s (more than 1.5 s): not a glance")
        XCTAssertTrue(typed.isLoaded, "Typed text keeps the page loaded")
        XCTAssertTrue(front.isLoaded)
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.map(\.itemID), [glanced.id])
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.map(\.reason), [.glance])
        // The busy tab was asked once and is not asked again at once; nothing else is scheduled.
        let fires = BackgroundTabBudget.shared.glanceFires
        // Kept: "no idle wakeups" is the behaviour under test, over a real interval.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(BackgroundTabBudget.shared.glanceFires, fires, "No idle wakeups")
        // A glanced tab wakes like any other.
        browser.selectTab(id: glanced.id)
        let back = await waitForLoad(of: glanced, title: "Glanced")
        XCTAssertTrue(back)
    }

    // MARK: Exemptions

    /// Prompt, save banner, audio, typed form text and a running page download keep a tab loaded; a plain tab goes.
    /// Once the reason is gone the tab may sleep. The 30-minute idle sweep keeps typed text and downloads too.
    func testBusyTabsAreNeverPutToSleep() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        let workspace = try workspace
        let app = AereAppController.shared
        let plain = try await openPages(["Plain1", "Plain2"])
        // Each tab gets its reason the moment it is open: on a busy machine the budget (0.3 s) would otherwise put a
        // not-yet-busy tab to sleep before the test has made it busy.
        let dialog = try await openWK(fixtureURL("/page-a?title=Dialog"))
        _ = try await evaluateJavaScript("setTimeout(() => alert('Still here'), 0); 0", in: webView(of: dialog))
        let alerted = await waitUntil(timeout: 5) { dialog.state.pendingPrompt != nil }
        XCTAssertTrue(alerted)
        let password = try await openWK(fixtureURL("/page-a?title=Password"))
        let origin = try XCTUnwrap(fixtureURL("/").absoluteString.dropLast().description)
        try XCTUnwrap(app.passwords).tab(password, didSubmitLogin: "idle", password: "idle-test-1", origin: origin)
        let offered = await waitUntil(timeout: 5) { password.state.passwordOffer != nil }
        XCTAssertTrue(offered)
        let audio = try await openWK(fixtureURL("/page-a?title=Audio"))
        audio.state.isPlayingAudio = true
        let form = try await openWK(fixtureURL("/form"))
        try await setInputValue("#name-input", "half a message", in: form)
        let download = try XCTUnwrap(browser.openTab(url: fixtureURL("/download/slow-large.bin")) as? WebKitTab)
        let downloads = browser.engine.downloads
        let started = await waitUntil(timeout: 10) { downloads.items.contains { $0.filename == "slow-large.bin" && $0.status == .inProgress } }
        XCTAssertTrue(started)
        XCTAssertTrue(download.hasDownloadInProgress)
        let idle = await waitUntil(timeout: 5) { !download.state.isLoading }
        XCTAssertTrue(idle, "The download tab is idle: only the download keeps it")

        // The last tab opened is shown; all the others are background tabs over the budget of 1.
        let front = try await openWK(fixtureURL("/page-a?title=Front"))
        let plainGone = await waitUntil(timeout: 15) { plain.allSatisfy { !$0.isLoaded } }
        XCTAssertTrue(plainGone, "Plain tabs sleep")
        // Kept: the budget asks the remaining candidates one after another (no signal for "done asking").
        try await Task.sleep(for: .seconds(1))
        for tab in [dialog, password, audio, form, download, front] {
            XCTAssertTrue(tab.isLoaded, "\(tab.state.title) stays loaded")
        }

        // The idle sweep keeps typed text and a running download as well.
        for tab in [form, download] { try XCTUnwrap(workspace.items[tab.id]).lastActiveAt = Date(timeIntervalSinceNow: -86_400) }
        workspace.hibernationSweep(now: Date())
        // Kept: the sweep asks the pages asynchronously and reports nothing when they refuse.
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(form.isLoaded, "Typed text survives the 30-minute sweep")
        XCTAssertTrue(download.isLoaded, "A running download survives the 30-minute sweep")

        // Reasons end: the tabs may go. (The budget is checked again on the next change.)
        dialog.state.pendingPrompt?.resolve(accepted: true, answered: true)
        password.state.passwordOffer?.respond(.notNow)
        audio.state.isPlayingAudio = false
        try await setInputValue("#name-input", "", in: form)
        let item = try XCTUnwrap(downloads.items.first { $0.filename == "slow-large.bin" })
        downloads.cancel(item)
        let cancelled = await waitUntil(timeout: 5) { !download.hasDownloadInProgress }
        XCTAssertTrue(cancelled)
        browser.selectTab(id: front.id)
        BackgroundTabBudget.shared.activityChanged()
        // Budget 1 and five background tabs: four sleep, the most recently used one (the sweep step above made the form
        // and the download the oldest) stays.
        let five = [dialog, password, audio, form, download]
        let rest = await waitUntil(timeout: 15) { five.filter(\.isLoaded).count == 1 }
        XCTAssertTrue(rest, "Once nothing keeps them, the extra background tabs sleep: \(five.map(\.isLoaded))")
        XCTAssertTrue(dialog.isLoaded || password.isLoaded || audio.isLoaded, "The oldest are the ones that go: \(five.map(\.isLoaded))")
        XCTAssertEqual(loadedBackgroundTabs(workspace).count, 1)
    }

    /// Every pane of a shown Split View stays loaded, whatever the budget says.
    func testSplitViewPanesAreNeverPutToSleep() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        let workspace = try workspace
        let others = try await openPages(["O1", "O2", "O3"])
        let panes = try await openPages(["PaneA", "PaneB"])
        browser.selectTab(id: panes[0].id)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(panes[1].id), in: browser)
        XCTAssertEqual(workspace.selectedItemIDs, [panes[0].id, panes[1].id])
        let settled = await waitUntil(timeout: 15) { others.filter(\.isLoaded).count == 1 }
        XCTAssertTrue(settled, "The budget of 1 leaves the newest other tab: \(others.map(\.isLoaded))")
        XCTAssertTrue(panes.allSatisfy(\.isLoaded), "Both panes stay loaded")
        XCTAssertTrue(others[2].isLoaded)
        // The budget's check delay (`--background-tab-delay-seconds=0.3`) + 0.5 s: a later check would have run and
        // had its answer (a kept tab leaves no record to wait for; 0.5 s covers a slow answer on a loaded machine).
        try await Task.sleep(for: .seconds(BackgroundTabBudget.shared.configuration.delay + 0.5))
        XCTAssertTrue(panes.allSatisfy(\.isLoaded))
    }

    /// Neighbour-warm tabs count toward the budget but are never evicted by it or by the glance rule, so a switch to
    /// the next Space still shows its page at once (no reload); a tab two Spaces away is evictable.
    func testWarmNeighboursSurviveTheBudgetAndTheSwitchStaysInstant() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=1", "--glance-hibernate-seconds=1", "--glance-visible-seconds=1000",
                     "--background-tab-delay-seconds=0.3"])
        SpaceWarming.enabledUnderTests = true
        let browser = try browser
        let workspace = try workspace
        for name in ["Work", "Play", "Read"] { _ = try workspace.createSpace(name: name, theme: .blue) }
        let spaces = Array(workspace.spaces.prefix(4))
        var tabs: [WebKitTab] = []
        for (index, space) in spaces.enumerated() {
            let item = workspace.openTab(url: fixtureURL("/page-a?title=S\(index)"), in: space, load: true)
            tabs.append(try XCTUnwrap(item.tab as? WebKitTab))
            workspace.setSelectedItem(item.id, in: space)
        }
        let loaded = await waitUntil(timeout: 20) { tabs.allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
        XCTAssertTrue(loaded)
        browser.switchToSpace(spaces[1].id)
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.neighbourWarmIDs, [tabs[0].id, tabs[2].id])
        // Space 3 (two away) is the only evictable background tab; the glance rule (1 s) would take the warm ones too.
        let evicted = await waitUntil(timeout: 10) { !tabs[3].isLoaded }
        XCTAssertTrue(evicted, "Two Spaces away: evictable")
        // The neighbours were hidden by the switch above, before `evicted`: the glance rule (1 s) would have taken them.
        try await Task.sleep(for: .seconds(glanceQuietSeconds))
        XCTAssertTrue(tabs[0].isLoaded && tabs[2].isLoaded, "Warm neighbours are never evicted")
        let tokenBefore = try await loadToken(of: tabs[2])
        let start = DispatchTime.now().uptimeNanoseconds
        browser.switchToSpace(spaces[2].id)
        XCTAssertNotNil(tabs[2].webView, "The target's page is there when the switch starts")
        XCTAssertEqual(browser.selectedTabID, tabs[2].id)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print(String(format: "IDLE-TABS-METRIC instant-switch-with-budget call_ms=%.1f", ms))
        let tokenAfter = try await loadToken(of: tabs[2])
        XCTAssertEqual(tokenBefore, tokenAfter, "No reload")
        XCTAssertFalse(tabs[2].state.isHibernated)
    }

    // MARK: Incognito and recency

    /// One budget over every window: the persistent workspace's and the incognito window's tabs share one LRU order;
    /// an incognito tab wakes from its in-memory history and nothing of it is persisted.
    func testTheBudgetCoversIncognitoWindowsAndKeepsTheirHistoryInMemory() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let workspace = try workspace
        let normal = try await openPages(["Normal", "NormalFront"])
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let hidden = try XCTUnwrap(incognito.openTab(url: fixtureURL("/page-a?title=Hidden")) as? WebKitTab)
        let hiddenLoaded = await waitForLoad(of: hidden, title: "Hidden")
        XCTAssertTrue(hiddenLoaded)
        let more = try XCTUnwrap(incognito.openTab(url: fixtureURL("/page-a?title=More")) as? WebKitTab)
        let moreLoaded = await waitForLoad(of: more, title: "More")
        XCTAssertTrue(moreLoaded)
        let front = try XCTUnwrap(incognito.openTab(url: fixtureURL("/page-a?title=IncFront")) as? WebKitTab)
        let frontLoaded = await waitForLoad(of: front, title: "IncFront")
        XCTAssertTrue(frontLoaded)
        XCTAssertNil(incognito.workspace.store, "Nothing of an incognito tab is persisted")
        // Background tabs: Normal (persistent), Hidden and More (incognito), plus NormalFront (shown in the main window).
        try XCTUnwrap(workspace.items[normal[0].id]).lastActiveAt = Date(timeIntervalSinceNow: -900)
        try XCTUnwrap(incognito.workspace.items[hidden.id]).lastActiveAt = Date(timeIntervalSinceNow: -600)
        BackgroundTabBudget.shared.activityChanged()
        let slept = await waitUntil(timeout: 10) { !normal[0].isLoaded && !hidden.isLoaded }
        XCTAssertTrue(slept, "Budget 1 across windows: the two least recently used sleep, wherever they live")
        XCTAssertTrue(more.isLoaded && front.isLoaded && normal[1].isLoaded)
        incognito.selectTab(id: hidden.id)
        let back = await waitForLoad(of: hidden, title: "Hidden")
        XCTAssertTrue(back, "An incognito tab comes back from its in-memory history")
    }

    /// Quick back-and-forth never thrashes: switching among tabs that fit the budget sleeps and wakes nothing, and a
    /// tab that stayed in budget is never reloaded.
    func testRapidSwitchingDoesNotThrash() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=3", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.4"])
        let browser = try browser
        let tabs = try await openPages((0..<6).map { "R\($0)" })
        let settled = await waitUntil(timeout: 15) { tabs[0..<2].allSatisfy { !$0.isLoaded } && tabs[2...].allSatisfy(\.isLoaded) }
        XCTAssertTrue(settled)
        let kept = Array(tabs[2...5])
        var tokens: [UUID: String?] = [:]
        for tab in kept { tokens[tab.id] = try await loadToken(of: tab) }
        let sleeps = BackgroundTabBudget.shared.sleeps.count
        // 40 selections 100 ms apart among the four tabs that are loaded.
        for round in 0..<40 {
            browser.selectTab(id: kept[round % kept.count].id)
            try await Task.sleep(for: .milliseconds(100))
        }
        let checksDuring = BackgroundTabBudget.shared.budgetChecks
        // The one debounced check after the switching (0.4 s after the last), then 0.5 s for anything it would sleep
        // (no record when nothing sleeps; 0.5 s covers a slow answer on a loaded machine).
        let checked = await waitUntil(timeout: 5) { BackgroundTabBudget.shared.budgetChecks > checksDuring }
        XCTAssertTrue(checked, "The budget is checked once the switching stops")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.count, sleeps, "Nothing sleeps while the tabs fit the budget")
        XCTAssertTrue(kept.allSatisfy(\.isLoaded))
        XCTAssertLessThanOrEqual(BackgroundTabBudget.shared.budgetChecks - checksDuring, 1, "One debounced check after the switching, not one per switch")
        for tab in kept {
            let token = try await loadToken(of: tab)
            XCTAssertEqual(token, tokens[tab.id] ?? nil, "\(tab.state.title) was not reloaded")
        }
    }

    // MARK: Never-shown tabs, order, hung pages

    private func webPID(_ tab: WebKitTab) throws -> pid_t {
        try XCTUnwrap((try webView(of: tab).value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
    }

    /// A tab loaded in the background and never shown is not "glanced at": the glance rule leaves it loaded. The same tab
    /// goes under the budget, but only after every tab that was shown once.
    func testNeverShownTabsSurviveTheGlanceRuleAndGoLastUnderTheBudget() async throws {
        defer { resetIdleTabHooks() }
        idleSession(["--background-tab-budget=0", "--glance-hibernate-seconds=1", "--glance-visible-seconds=1000",
                     "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        let shownOnce = try await openWK(fixtureURL("/page-a?title=ShownOnce"))
        let background = try XCTUnwrap(browser.openTab(url: fixtureURL("/page-a?title=NeverShown"), inBackground: true) as? WebKitTab)
        _ = try await openWK(fixtureURL("/page-a?title=Front"))
        let glanced = await waitUntil(timeout: 10) { !shownOnce.isLoaded }
        XCTAssertTrue(glanced, "Shown once, then hidden: the glance rule applies")
        // The never-shown tab was hidden (loaded in the background) before ShownOnce: it would have been due first.
        try await Task.sleep(for: .seconds(glanceQuietSeconds))
        XCTAssertTrue(background.isLoaded, "Never shown: the preload is kept")
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.map(\.itemID), [shownOnce.id])

        // Budget: the never-shown tab is the oldest by lastActiveAt, yet the shown-once tabs go first.
        BackgroundTabBudget.shared.configuration = .init(budget: 1, glanceHiddenSeconds: 0, glanceVisibleSeconds: 15, delay: 0.3)
        let a = try await openWK(fixtureURL("/page-a?title=ShownA"))
        let b = try await openWK(fixtureURL("/page-a?title=ShownB"))
        _ = try await openWK(fixtureURL("/page-a?title=Front2"))
        try XCTUnwrap(try workspace.items[background.id]).lastActiveAt = Date(timeIntervalSinceNow: -5000)
        BackgroundTabBudget.shared.activityChanged()
        let settled = await waitUntil(timeout: 10) { !a.isLoaded && !b.isLoaded }
        XCTAssertTrue(settled, "Budget 1, three background tabs: both shown-once tabs go")
        XCTAssertTrue(background.isLoaded, "The never-shown tab stays: shown-once tabs are exhausted first (it counts toward the budget)")
    }

    /// A page whose content process stops answering (SIGSTOP) must not stop the glance timer for good, and an answer that
    /// arrives after the rules were switched off or reset never sleeps a tab.
    func testAHungPageDoesNotStopTheGlanceTimerAndLateAnswersAreIgnored() async throws {
        var stopped: [pid_t] = []
        defer {
            for pid in stopped { kill(pid, SIGCONT) }
            resetIdleTabHooks()
        }
        idleSession(["--background-tab-budget=0", "--glance-hibernate-seconds=1", "--glance-visible-seconds=1000"])
        let hung = try await openWK(fixtureURL("/page-a?title=Hung"))
        let pid = try webPID(hung)
        _ = try await openWK(fixtureURL("/page-a?title=Front"))
        kill(pid, SIGSTOP)
        stopped.append(pid)
        let fired = await waitUntil(timeout: 8) { BackgroundTabBudget.shared.glanceFires >= 1 }
        XCTAssertTrue(fired)
        XCTAssertTrue(hung.isLoaded, "No answer, no sleep")
        // Without the escape the timer is never set again; with it, 10 s later it waits for the hung tab's retry time.
        let rearmed = await waitUntil(timeout: 16) { BackgroundTabBudget.shared.isGlanceTimerArmed }
        XCTAssertTrue(rearmed, "The glance timer is re-armed although the page never answered")

        // Late answer after the rules went off: nothing sleeps.
        // (The glance part left a retry time on the hung tab, which the budget honours too: start from a clean count.)
        BackgroundTabBudget.shared.reset()
        try self.browser.selectTab(id: hung.id)
        // Shown once again, so it is the oldest shown-once tab: the budget asks it first.
        BackgroundTabBudget.shared.configuration = .init(budget: 1, glanceHiddenSeconds: 0, glanceVisibleSeconds: 15, delay: 0.2)
        let second = try await openWK(fixtureURL("/page-a?title=Second"))
        _ = try await openWK(fixtureURL("/page-a?title=Front2"))
        // Budget 1, background tabs Hung (stopped) and Second: the oldest (Hung) is asked and does not answer.
        // Kept: no signal says the question is in flight.
        try await Task.sleep(for: .seconds(1))
        BackgroundTabBudget.shared.configuration = .off
        kill(pid, SIGCONT)
        stopped.removeAll()
        // Kept: the resumed process's late answer has no signal of its own.
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(hung.isLoaded, "A late answer after the rules went off does not sleep the tab")
        XCTAssertTrue(second.isLoaded)
    }
}
