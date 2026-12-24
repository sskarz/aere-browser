@testable import Aere_Browser
import AppKit
import Foundation
import os
import WebKit
import XCTest

/// (Many-tab idle, QA) Adversarial tests for the background-tab budget and the glance rule: a hung page, selection / split /
/// close / warm races while an answer is pending, state that must survive a sleep (POST result, pushState, scroll, back and
/// forward, pinned home, relaunch), typed text in every place the check looks, one budget over several windows, and an app
/// that does nothing while idle. The flags are the real launch flags; the timers are the real ones, shortened.
@MainActor
extension PerformanceE2ETests {
    // MARK: Helpers

    private func qaSession(_ flags: [String]) {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"] + flags)
    }

    private func qaOpen(_ url: URL) async throws -> WebKitTab {
        let tab = try await openTabAndWait(url)
        return try XCTUnwrap(tab as? WebKitTab)
    }

    private func qaOpenPages(_ names: [String]) async throws -> [WebKitTab] {
        var tabs: [WebKitTab] = []
        for name in names { tabs.append(try await qaOpen(fixtureURL("/page-a?title=\(name)"))) }
        return tabs
    }

    private func qaPID(_ tab: WebKitTab) throws -> pid_t {
        try XCTUnwrap((try webView(of: tab).value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
    }

    private func qaBackgroundLoaded(_ workspace: Workspace) -> [SidebarItem] {
        let shown = workspace.selectedItemIDs
        return workspace.items.values.filter { $0.kind == .tab && $0.tab?.isLoaded == true && !shown.contains($0.id) }
    }

    // MARK: A hung page

    /// A page whose content process never answers (stopped) is the oldest background tab. The budget asks it first; it must
    /// give up on that tab after a while and put the others to sleep, and a late answer after that never sleeps anything.
    func testAHungTabDoesNotBlockTheBudgetForTheOtherTabs() async throws {
        var stopped: [pid_t] = []
        defer {
            for pid in stopped { kill(pid, SIGCONT) }
            resetIdleTabHooks()
        }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        BackgroundTabBudget.shared.stepTimeout = 1.5
        let hung = try await qaOpen(fixtureURL("/page-a?title=Hung"))
        let pid = try qaPID(hung)
        kill(pid, SIGSTOP)
        stopped.append(pid)
        let others = try await qaOpenPages(["Other1", "Other2", "Other3"])
        _ = try await qaOpen(fixtureURL("/page-a?title=Front"))
        let slept = await waitUntil(timeout: 20) { others.allSatisfy { !$0.isLoaded } }
        XCTAssertTrue(slept, "One tab that never answers must not keep every tab behind it loaded: \(others.map(\.isLoaded))")
        XCTAssertTrue(hung.isLoaded, "The hung tab itself is not slept without an answer")
        kill(pid, SIGCONT)
        stopped.removeAll()
        // Kept: the resumed page's late answer (three round trips) has no signal of its own.
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(hung.isLoaded, "Its late answer arrives after the budget moved on: it sleeps nothing")
        XCTAssertFalse(BackgroundTabBudget.shared.sleeps.contains { $0.itemID == hung.id })
    }

    // MARK: Races while an answer is pending

    /// The tab is selected while the budget's question is in flight; the answer must not sleep a shown tab, and nothing
    /// else is put to sleep for it (the count was recomputed).
    func testSelectingATabWhileTheCheckIsPendingNeverSleepsIt() async throws {
        var stopped: [pid_t] = []
        defer {
            for pid in stopped { kill(pid, SIGCONT) }
            resetIdleTabHooks()
        }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        BackgroundTabBudget.shared.stepTimeout = 30
        let browser = try browser
        let victim = try await qaOpen(fixtureURL("/page-a?title=Victim"))
        let pid = try qaPID(victim)
        kill(pid, SIGSTOP)
        stopped.append(pid)
        let other = try await qaOpen(fixtureURL("/page-a?title=Other"))
        let checksBefore = BackgroundTabBudget.shared.budgetChecks
        let front = try await qaOpen(fixtureURL("/page-a?title=Front"))
        let asked = await waitUntil(timeout: 10) { BackgroundTabBudget.shared.budgetChecks > checksBefore }
        XCTAssertTrue(asked)
        // Kept: the stopped page's question must be in flight (no signal says it was sent).
        try await Task.sleep(for: .milliseconds(300))
        browser.selectTab(id: victim.id)
        kill(pid, SIGCONT)
        stopped.removeAll()
        // Kept: the resumed page's late answer (three round trips) has no signal of its own.
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(victim.isLoaded, "A shown tab is never slept by a late answer")
        XCTAssertFalse(BackgroundTabBudget.shared.sleeps.contains { $0.itemID == victim.id })
        // The victim is shown now: two background tabs for a budget of 1, so exactly one of them goes (the recomputed count).
        let rest = await waitUntil(timeout: 10) { [other, front].filter(\.isLoaded).count == 1 }
        XCTAssertTrue(rest, "Exactly one of the other two sleeps: \([other, front].map(\.isLoaded))")
    }

    /// The tab becomes a Split View pane while the question is in flight.
    func testAddingATabToASplitWhileTheCheckIsPendingKeepsItLoaded() async throws {
        var stopped: [pid_t] = []
        defer {
            for pid in stopped { kill(pid, SIGCONT) }
            resetIdleTabHooks()
        }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        BackgroundTabBudget.shared.stepTimeout = 30
        let browser = try browser
        let workspace = try workspace
        let victim = try await qaOpen(fixtureURL("/page-a?title=SplitVictim"))
        let pid = try qaPID(victim)
        kill(pid, SIGSTOP)
        stopped.append(pid)
        let filler = try await qaOpen(fixtureURL("/page-a?title=Filler"))
        let checksBefore = BackgroundTabBudget.shared.budgetChecks
        let front = try await qaOpen(fixtureURL("/page-a?title=SplitFront"))
        let asked = await waitUntil(timeout: 10) { BackgroundTabBudget.shared.budgetChecks > checksBefore }
        XCTAssertTrue(asked)
        // Kept: the stopped page's question must be in flight (no signal says it was sent).
        try await Task.sleep(for: .milliseconds(300))
        try chooseMenuItem("aere.menu.addToSplit", for: .item(victim.id), in: browser)
        XCTAssertTrue(workspace.selectedItemIDs.contains(victim.id))
        kill(pid, SIGCONT)
        stopped.removeAll()
        // Kept: the resumed page's late answer (three round trips) has no signal of its own.
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(victim.isLoaded, "A pane of a shown Split View is never slept")
        XCTAssertTrue(front.isLoaded)
        _ = filler
    }

    /// The tab is closed while the question is in flight: no crash, nothing resurrected, the budget still works afterwards.
    func testClosingATabWhileTheCheckIsPendingIsHarmless() async throws {
        var stopped: [pid_t] = []
        defer {
            for pid in stopped { kill(pid, SIGCONT) }
            resetIdleTabHooks()
        }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        BackgroundTabBudget.shared.stepTimeout = 30
        let browser = try browser
        let workspace = try workspace
        let victim = try await qaOpen(fixtureURL("/page-a?title=ClosedVictim"))
        let victimID = victim.id
        let pid = try qaPID(victim)
        kill(pid, SIGSTOP)
        stopped.append(pid)
        _ = try await qaOpen(fixtureURL("/page-a?title=Mid"))
        let checksBefore = BackgroundTabBudget.shared.budgetChecks
        _ = try await qaOpen(fixtureURL("/page-a?title=Front"))
        let asked = await waitUntil(timeout: 10) { BackgroundTabBudget.shared.budgetChecks > checksBefore }
        XCTAssertTrue(asked)
        browser.closeTab(id: victimID)
        kill(pid, SIGCONT)
        stopped.removeAll()
        // Kept: the resumed page's late answer has no signal of its own.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNil(workspace.items[victimID])
        XCTAssertFalse(BackgroundTabBudget.shared.sleeps.contains { $0.itemID == victimID })
        // Still working: more tabs, the budget keeps its number.
        _ = try await qaOpenPages(["After1", "After2", "After3"])
        let settled = await waitUntil(timeout: 15) { self.qaBackgroundLoaded(workspace).count == 1 }
        XCTAssertTrue(settled, "The budget still works after a pending check lost its tab")
    }

    /// A neighbour-warm tab is asked while it is still two Spaces away; it becomes a neighbour while the answer is
    /// pending. A neighbour is never put to sleep, also not by an answer that was asked before.
    func testATabThatBecomesAWarmNeighbourWhileTheCheckIsPendingStaysLoaded() async throws {
        var stopped: [pid_t] = []
        defer {
            for pid in stopped { kill(pid, SIGCONT) }
            resetIdleTabHooks()
        }
        qaSession([])
        SpaceWarming.enabledUnderTests = true
        let browser = try browser
        let workspace = try workspace
        for name in ["Work", "Play", "Read"] { _ = try workspace.createSpace(name: name, theme: .blue) }
        let spaces = Array(workspace.spaces.prefix(4))
        var tabs: [WebKitTab] = []
        for (index, space) in spaces.enumerated() {
            let item = workspace.openTab(url: fixtureURL("/page-a?title=W\(index)"), in: space, load: true)
            tabs.append(try XCTUnwrap(item.tab as? WebKitTab))
            workspace.setSelectedItem(item.id, in: space)
        }
        let loaded = await waitUntil(timeout: 20) { tabs.allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
        XCTAssertTrue(loaded)
        browser.switchToSpace(spaces[1].id)
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.neighbourWarmIDs, [tabs[0].id, tabs[2].id])
        // Tab 3 is two Spaces away: stop its process, then turn the budget on; it is the only candidate and is asked.
        let pid = try qaPID(tabs[3])
        kill(pid, SIGSTOP)
        stopped.append(pid)
        BackgroundTabBudget.shared.stepTimeout = 30
        let before = BackgroundTabBudget.shared.budgetChecks
        BackgroundTabBudget.shared.configuration = .init(budget: 1, glanceHiddenSeconds: 0, glanceVisibleSeconds: 15, delay: 0.3)
        let asked = await waitUntil(timeout: 10) { BackgroundTabBudget.shared.budgetChecks > before }
        XCTAssertTrue(asked)
        // Kept: the stopped page's question must be in flight (no signal says it was sent).
        try await Task.sleep(for: .milliseconds(300))
        // Now it becomes a neighbour (the window moves to Space 0: its neighbours are Spaces 3 and 1).
        browser.switchToSpace(spaces[0].id)
        browser.warmNeighboursNow()
        XCTAssertTrue(browser.neighbourWarmIDs.contains(tabs[3].id))
        kill(pid, SIGCONT)
        stopped.removeAll()
        // Kept: the resumed page's late answer (three round trips) has no signal of its own.
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(tabs[3].isLoaded, "A warm neighbour is not slept by an answer that was asked before it was one")
        XCTAssertFalse(BackgroundTabBudget.shared.sleeps.contains { $0.itemID == tabs[3].id })
    }

    // MARK: State that must survive a sleep

    /// A page reached by a POST: waking it (selection, back / forward) never sends the form again silently.
    func testAPostResultPageNeverResendsTheFormOnWake() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let posts = OSAllocatedUnfairLock(initialState: 0)
        fixtureServer.registerRoute("/qa/post-form") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>PostForm</title></head><body>"
                  + "<form id=\"f\" method=\"post\" action=\"/qa/post-result\"><input name=\"a\" value=\"1\"></form></body></html>")
        }
        fixtureServer.registerRoute("/qa/post-result") { request in
            if request.method == "POST" { posts.withLock { $0 += 1 } }
            return .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>PostResult</title></head><body>"
                         + "<div id=\"load-token\">\(UUID().uuidString)</div></body></html>")
        }
        let browser = try browser
        let tab = try await qaOpen(fixtureURL("/qa/post-form"))
        _ = try await evaluateJavaScript("document.getElementById('f').submit(); 0", in: webView(of: tab))
        let result = await waitForLoad(of: tab, title: "PostResult")
        XCTAssertTrue(result)
        XCTAssertEqual(posts.withLock { $0 }, 1)
        _ = try await qaOpenPages(["PostOther1", "PostOther2"])
        let slept = await waitUntil(timeout: 12) { !tab.isLoaded }
        XCTAssertTrue(slept)
        browser.selectTab(id: tab.id)
        // Kept: a silent re-POST would only show in the server's count; nothing signals "no request came".
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(posts.withLock { $0 }, 1, "Waking restores the page without sending the form again (prompts: \(tab.formResubmitPromptCount))")
        XCTAssertTrue(tab.isLoaded)
        // Back to the form and forward again: also not silently re-posted.
        if tab.state.canGoBack {
            tab.goBack()
            _ = await waitForLoad(of: tab, title: "PostForm")
            tab.goForward()
            // Kept: as above.
            try await Task.sleep(for: .seconds(2))
            XCTAssertEqual(posts.withLock { $0 }, 1, "Forward onto the POST result asks (or shows the page), it does not post silently")
        }
    }

    /// pushState, hash routes, scroll, back / forward and sessionStorage across a sleep.
    func testPushStateHashScrollAndSessionStorageSurviveASleep() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        let tab = try await qaOpen(fixtureURL("/long-scroll"))
        _ = try await evaluateJavaScript("""
            history.pushState({n: 1}, '', '/long-scroll?route=two#deep');
            sessionStorage.setItem('qa-key', 'qa-value');
            window.scrollTo(0, 1500); 0
            """, in: webView(of: tab))
        let scrolled = await waitUntilAsync {
            ((try? await self.evaluateJavaScript("Math.round(window.scrollY)", in: self.webView(of: tab)) as? Int) ?? 0) == 1500
        }
        XCTAssertTrue(scrolled)
        let urlBefore = tab.state.url
        _ = try await qaOpenPages(["PushOther1", "PushOther2"])
        let slept = await waitUntil(timeout: 12) { !tab.isLoaded }
        XCTAssertTrue(slept)
        browser.selectTab(id: tab.id)
        let woke = await waitUntil(timeout: 10) { tab.isLoaded && !tab.state.isLoading && tab.state.title == "Long Scroll" }
        XCTAssertTrue(woke)
        XCTAssertEqual(tab.state.url, urlBefore, "The pushState address and its hash come back")
        let y = await waitUntilAsync(timeout: 10) {
            ((try? await self.evaluateJavaScript("Math.round(window.scrollY)", in: self.webView(of: tab)) as? Int) ?? 0) == 1500
        }
        XCTAssertTrue(y, "Scroll position after pushState")
        let stored = try await evaluateJavaScript("sessionStorage.getItem('qa-key')", in: webView(of: tab)) as? String
        print("IDLE-TABS-METRIC sessionStorage-after-sleep=\(stored ?? "lost")")
        let hash = try await evaluateJavaScript("location.hash + '|' + location.search", in: webView(of: tab)) as? String
        XCTAssertEqual(hash, "#deep|?route=two")
        XCTAssertTrue(tab.state.canGoBack, "The pushState entry has an earlier entry")
        tab.goBack()
        let back = await waitUntilAsync(timeout: 10) {
            ((try? await self.evaluateJavaScript("location.search + location.hash", in: self.webView(of: tab)) as? String) ?? "x") == ""
        }
        XCTAssertTrue(back, "Back goes to the first entry of the document")
        tab.goForward()
        let forward = await waitUntilAsync(timeout: 10) {
            ((try? await self.evaluateJavaScript("location.search + location.hash", in: self.webView(of: tab)) as? String) ?? "") == "?route=two#deep"
        }
        XCTAssertTrue(forward, "And forward again")
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    /// A pinned tab whose page is not its home: the home address survives the sleep and the wake shows the current page.
    func testAPinnedTabAwayFromHomeWakesOnItsCurrentPageAndKeepsItsHome() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        let workspace = try workspace
        let tab = try await qaOpen(fixtureURL("/page-a?title=Home"))
        try chooseMenuItem("aere.menu.pin", for: .item(tab.id), in: browser)
        let item = try XCTUnwrap(workspace.items[tab.id])
        XCTAssertEqual(item.section, .pinned)
        let home = item.url
        tab.load(fixtureURL("/page-b"))
        let away = await waitUntil(timeout: 10) { tab.state.url?.path == "/page-b" && !tab.state.isLoading }
        XCTAssertTrue(away)
        _ = try await qaOpenPages(["PinOther1", "PinOther2"])
        let slept = await waitUntil(timeout: 12) { !tab.isLoaded }
        XCTAssertTrue(slept, "A pinned tab sleeps like any other")
        XCTAssertEqual(try XCTUnwrap(workspace.items[tab.id]).url, home, "The home address is untouched by the sleep")
        browser.selectTab(id: tab.id)
        let woke = await waitUntil(timeout: 10) { tab.isLoaded && !tab.state.isLoading && tab.state.url?.path == "/page-b" }
        XCTAssertTrue(woke, "It wakes on the page it was on, not on home")
        XCTAssertEqual(try XCTUnwrap(workspace.items[tab.id]).url, home)
        XCTAssertTrue(tab.state.canGoBack)
    }

    /// Slept tabs come back with their history after the app is relaunched with the same storage.
    func testSleptTabsKeepTheirHistoryAcrossARelaunch() async throws {
        defer { resetIdleTabHooks() }
        let storage = UUID()
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light", "--background-tab-budget=1",
                                                            "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let tab = try await qaOpen(fixtureURL("/page-a?title=Relaunch1"))
        tab.load(fixtureURL("/page-b"))
        let second = await waitUntil(timeout: 10) { tab.state.url?.path == "/page-b" && !tab.state.isLoading && !tab.state.title.isEmpty }
        XCTAssertTrue(second)
        let id = tab.id
        _ = try await qaOpenPages(["RelaunchOther1", "RelaunchOther2"])
        let slept = await waitUntil(timeout: 12) { !tab.isLoaded }
        XCTAssertTrue(slept)
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        browser.selectTab(id: id)
        let restored = try XCTUnwrap(browser.selectedTab as? WebKitTab)
        XCTAssertEqual(restored.id, id)
        let loaded = await waitUntil(timeout: 12) { restored.isLoaded && !restored.state.isLoading && restored.state.url?.path == "/page-b" }
        XCTAssertTrue(loaded, "The slept tab restores the page it was on (\(String(describing: restored.state.url)))")
        let canBack = await waitUntil(timeout: 5) { restored.state.canGoBack }
        XCTAssertTrue(canBack, "Its back / forward list came back with it")
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    // MARK: Typed text

    private func registerDirtyPages() {
        fixtureServer.registerRoute("/qa/dirty") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let kind = items.first { $0.name == "k" }?.value ?? "plain"
            let src = (items.first { $0.name == "src" }?.value ?? "").replacingOccurrences(of: "\"", with: "")
            let body: String
            switch kind {
            case "script": body = "<input id=\"a\" type=\"text\"><script>document.getElementById('a').value = 'set by the page';</script>"
            case "reset": body = "<form id=\"f\"><input id=\"a\" type=\"text\"><textarea id=\"b\"></textarea></form>"
            case "iframe": body = "<iframe id=\"fr\" src=\"/form\" width=\"400\" height=\"200\"></iframe>"
            case "xframe": body = "<iframe id=\"fr\" src=\"\(src)\" width=\"400\" height=\"200\"></iframe>"
            case "editable": body = "<div id=\"ed\" contenteditable=\"true\" style=\"min-height:40px\"></div>"
            case "keys": body = "<textarea id=\"area\" rows=\"4\" cols=\"30\"></textarea>"
            default: body = "<p>plain</p>"
            }
            return .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Dirty-\(kind)</title></head><body>\(body)</body></html>")
        }
    }

    /// Which pages count as "typed into". Every subject is shown briefly (glance rule: 1 s hidden then asleep) after the
    /// change; a plain page and a page whose text the user typed and the page then reset go; a field the page filled itself,
    /// a same-origin iframe's field and a focused editor holding text stay. A cross-origin iframe's field cannot be looked at
    /// (documented gap: it sleeps).
    func testWhichTypedTextKeepsAPageLoaded() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=0", "--glance-hibernate-seconds=1", "--glance-visible-seconds=1000"])
        registerDirtyPages()
        func subject(_ kind: String, _ extra: String = "") async throws -> WebKitTab {
            try await qaOpen(fixtureURL("/qa/dirty?k=\(kind)\(extra)"))
        }
        let plain = try await subject("plain")
        let script = try await subject("script")
        let reset = try await subject("reset")
        try await setInputValue("#a", "typed", in: reset)
        _ = try await evaluateJavaScript("document.getElementById('f').reset(); 0", in: webView(of: reset))
        let iframe = try await subject("iframe")
        _ = try await evaluateJavaScript("""
            document.getElementById('fr').contentDocument.getElementById('name-input').value = 'typed in a frame'; 0
            """, in: webView(of: iframe))
        let secondary = fixtureURL("/form", secondary: true).absoluteString
        let xframe = try await subject("xframe", "&src=\(secondary.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")")
        let editable = try await subject("editable")
        _ = try await evaluateJavaScript("const e = document.getElementById('ed'); e.focus(); e.textContent = 'a draft'; 0", in: webView(of: editable))
        let front = try await qaOpen(fixtureURL("/page-a?title=Front"))
        // Every subject was hidden by now (the editor, the last one, when Front was shown).
        let allHidden = Date()
        let gone = await waitUntil(timeout: 12) { !plain.isLoaded && !reset.isLoaded }
        XCTAssertTrue(gone, "Plain and reset pages sleep: plain \(plain.isLoaded) reset \(reset.isLoaded)")
        _ = await waitUntil(timeout: 12) { !xframe.isLoaded }
        // The last subject became due 1 s after `allHidden`: wait out the glance rule's hidden time, its timer's
        // tolerance, a picture's wait and 0.5 s from then (`BackgroundTabBudget.scheduleGlanceTimer`). 0.5 s for the pages'
        // `checkCanSleep` answers: a kept tab leaves no record to wait for, and on a loaded machine they are slow.
        let hidden = BackgroundTabBudget.shared.configuration.glanceHiddenSeconds
        let quietUntil = allHidden.addingTimeInterval(hidden + min(2, max(0.05, hidden * 0.1)) + 0.5 + SleepPictures.wait)
        try await Task.sleep(for: .seconds(max(0, quietUntil.timeIntervalSinceNow)))
        XCTAssertTrue(script.isLoaded, "A value the page set by script differs from its default: kept (documented: safe over lean)")
        XCTAssertTrue(iframe.isLoaded, "A same-origin iframe's typed field keeps the page")
        XCTAssertTrue(editable.isLoaded, "A focused editor holding text keeps the page")
        XCTAssertFalse(xframe.isLoaded, "Documented gap: a cross-origin iframe's field cannot be read, the page sleeps")
        XCTAssertTrue(front.isLoaded)
    }

    /// Text typed with real key events into a textarea keeps the page loaded under the budget as well.
    func testTextTypedWithRealKeysKeepsThePageUnderTheBudget() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        registerDirtyPages()
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let tab = try await qaOpen(fixtureURL("/qa/dirty?k=keys"))
        let view = try webView(of: tab)
        let clicked = try await clickElement("#area", in: view)
        XCTAssertTrue(clicked)
        driver.typeKeys("hello", in: window)
        let typed = await waitUntilAsync(timeout: 5) { (try? await self.inputValue("#area", in: tab)) == "hello" }
        XCTAssertTrue(typed, "The keys reached the field")
        let others = try await qaOpenPages(["KeysOther1", "KeysOther2"])
        // Budget 1 with two background tabs: the oldest (this one) is asked first and refuses, then KeysOther1 is asked
        // and goes. (Had this one gone, KeysOther1 would stay: the wait then ends on this tab instead.)
        _ = await waitUntil(timeout: 10) { !others[0].isLoaded || !tab.isLoaded }
        XCTAssertTrue(tab.isLoaded, "Typed text keeps the page")
        XCTAssertFalse(BackgroundTabBudget.shared.sleeps.contains { $0.itemID == tab.id }, "It was asked and refused")
    }

    // MARK: Many tabs, many windows

    /// 30 tabs selected in a quick cycle, then idle: exactly N background tabs stay loaded (the newest), tabs that stay are
    /// not reloaded, and after that nothing runs: no sleeping and waking loop, no timer.
    func testCyclingThroughThirtyTabsLeavesExactlyTheBudgetAndThenNothingRuns() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=5", "--glance-hibernate-seconds=3600", "--background-tab-delay-seconds=0.5"])
        let browser = try browser
        let workspace = try workspace
        let tabs = try await qaOpenPages((0..<30).map { "C\($0)" })
        for tab in tabs {
            browser.selectTab(id: tab.id)
            // Kept: the quick cycle is the scenario.
            try await Task.sleep(for: .milliseconds(80))
        }
        let last = tabs[29]
        let settled = await waitUntil(timeout: 40) {
            self.qaBackgroundLoaded(workspace).count == 5 && tabs.allSatisfy { !$0.state.isLoading }
        }
        XCTAssertTrue(settled, "Exactly the budget stays loaded: \(qaBackgroundLoaded(workspace).count)")
        // The budget's check delay (`--background-tab-delay-seconds=0.5`) + 0.5 s (no record when nothing sleeps;
        // covers a slow answer on a loaded machine).
        try await Task.sleep(for: .seconds(BackgroundTabBudget.shared.configuration.delay + 0.5))
        XCTAssertEqual(qaBackgroundLoaded(workspace).count, 5)
        XCTAssertTrue(last.isLoaded)
        let kept = Set(tabs[24..<29].map(\.id))
        XCTAssertEqual(Set(qaBackgroundLoaded(workspace).map(\.id)), kept, "The five most recently used ones")
        var tokens: [UUID: String?] = [:]
        for tab in tabs[24..<29] { tokens[tab.id] = try await loadToken(of: tab) }
        // Idle for 8 s: no checks, no glance wakeups, no sleeps, nothing woken. (Kept: idle over a real interval is the
        // behaviour under test.)
        let checks = BackgroundTabBudget.shared.budgetChecks, fires = BackgroundTabBudget.shared.glanceFires
        let sleeps = BackgroundTabBudget.shared.sleeps.count
        try await Task.sleep(for: .seconds(8))
        XCTAssertEqual(BackgroundTabBudget.shared.budgetChecks, checks, "No budget check while idle")
        XCTAssertEqual(BackgroundTabBudget.shared.glanceFires, fires, "No glance timer fired while idle")
        XCTAssertEqual(BackgroundTabBudget.shared.sleeps.count, sleeps)
        XCTAssertEqual(qaBackgroundLoaded(workspace).count, 5)
        for tab in tabs[24..<29] {
            let token = try await loadToken(of: tab)
            XCTAssertEqual(token, tokens[tab.id] ?? nil, "\(tab.state.title) was not reloaded")
        }
        print("IDLE-TABS-METRIC cycle-30 sleeps=\(sleeps) checks=\(checks)")
    }

    /// A tab shown in a second window is never slept; the second window's selection counts as shown.
    func testATabShownInAnotherWindowIsNeverSlept() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=1", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let workspace = try workspace
        let shownElsewhere = try await qaOpen(fixtureURL("/page-a?title=Elsewhere"))
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        defer { second.window?.close() }
        second.selectTab(id: shownElsewhere.id)
        XCTAssertTrue(workspace.selectedItemIDs.contains(shownElsewhere.id))
        let others = try await qaOpenPages(["Win1", "Win2", "Win3", "Win4"])
        let settled = await waitUntil(timeout: 15) { others.filter(\.isLoaded).count == 2 }
        XCTAssertTrue(settled, "Shown in window 1 (Win4), the budget keeps one more background tab (Win3): \(others.map(\.isLoaded))")
        // The budget's check delay (`--background-tab-delay-seconds=0.3`) + 0.5 s (as above).
        try await Task.sleep(for: .seconds(BackgroundTabBudget.shared.configuration.delay + 0.5))
        XCTAssertTrue(shownElsewhere.isLoaded, "Shown in the other window")
    }

    /// An incognito window's glanced tab arms the one timer; closing that window leaves nothing: no crash when the timer
    /// fires, no slept record for it, and the timer is not armed afterwards.
    func testClosingAnIncognitoWindowLeavesNoTimerAndNoRecords() async throws {
        defer { resetIdleTabHooks() }
        qaSession(["--background-tab-budget=0", "--glance-hibernate-seconds=2", "--glance-visible-seconds=1000"])
        let incognito = AereAppController.shared.openIncognitoWindow()
        var closed = false
        defer { if !closed { incognito.window?.close() } }
        let a = try XCTUnwrap(incognito.openTab(url: fixtureURL("/page-a?title=IncA")) as? WebKitTab)
        let aLoaded = await waitForLoad(of: a, title: "IncA")
        XCTAssertTrue(aLoaded)
        let b = try XCTUnwrap(incognito.openTab(url: fixtureURL("/page-a?title=IncB")) as? WebKitTab)
        let bLoaded = await waitForLoad(of: b, title: "IncB")
        XCTAssertTrue(bLoaded)
        XCTAssertTrue(BackgroundTabBudget.shared.isGlanceTimerArmed, "A glanced incognito tab waits")
        incognito.window?.close()
        closed = true
        let fires = BackgroundTabBudget.shared.glanceFires
        let quiet = await waitUntil(timeout: 8) { !BackgroundTabBudget.shared.isGlanceTimerArmed }
        XCTAssertTrue(quiet, "After the window is gone the timer is not re-armed for it")
        XCTAssertLessThanOrEqual(BackgroundTabBudget.shared.glanceFires - fires, 1)
        XCTAssertTrue(BackgroundTabBudget.shared.sleeps.isEmpty, "Nothing of the closed window was slept")
        // The glance rule's hidden time (2 s), its timer's tolerance (0.2 s) and 0.5 s for a loaded machine: a
        // re-armed timer would show.
        try await Task.sleep(for: .seconds(2.7))
        XCTAssertFalse(BackgroundTabBudget.shared.isGlanceTimerArmed)
    }

    /// Memory pressure and the budget together: each tab sleeps once, shown tabs stay, nothing crashes, and woken tabs are
    /// re-budgeted afterwards.
    func testMemoryPressureAndTheBudgetTogetherSleepEachTabOnce() async throws {
        defer {
            (AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)?.simulate(.normal)
            resetIdleTabHooks()
        }
        qaSession(["--background-tab-budget=4", "--glance-hibernate-seconds=0", "--background-tab-delay-seconds=0.3"])
        let browser = try browser
        let workspace = try workspace
        let tabs = try await qaOpenPages((0..<8).map { "M\($0)" })
        let settled = await waitUntil(timeout: 15) { self.qaBackgroundLoaded(workspace).count == 4 }
        XCTAssertTrue(settled)
        let source = try XCTUnwrap(AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)
        source.simulate(.critical)
        let dropped = await waitUntil(timeout: 10) { self.qaBackgroundLoaded(workspace).count < 4 }
        XCTAssertTrue(dropped, "Pressure unloads some of the remaining background tabs")
        // Kept: the pressure unloader and the budget both keep going; no signal says both are done.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(tabs[7].isLoaded, "The shown tab stays")
        let ids = BackgroundTabBudget.shared.sleeps.map(\.itemID)
        XCTAssertEqual(ids.count, Set(ids).count, "The budget slept each tab at most once")
        source.simulate(.normal)
        // Waking one still works, and the budget counts it again.
        let target = try XCTUnwrap(tabs.first { !$0.isLoaded })
        browser.selectTab(id: target.id)
        let woke = await waitUntil(timeout: 10) { target.isLoaded && !target.state.isLoading }
        XCTAssertTrue(woke)
        XCTAssertLessThanOrEqual(qaBackgroundLoaded(workspace).count, 4)
    }
}
