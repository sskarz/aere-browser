@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Review round 2026-12-11, perf #1, #1696) Agent tabs sleep like other background tabs once their session's hold has
/// passed: the tab of the session's last call and a tab with a call in flight stay awake, the others go through the
/// background-tab budget, and the driver wakes a slept tab when the agent uses it again (refs from before are stale,
/// with a message that says why). Real sessions, real safety, the real driver.
extension AgentSafetyE2ETests {
    /// Budget 1, no glance rule, checked 50 ms after a change (as `--background-tab-budget=1`).
    func smallBudget() {
        BackgroundTabBudget.shared.reset()
        BackgroundTabBudget.shared.configuration = .init(budget: 1, glanceHiddenSeconds: 0, glanceVisibleSeconds: 15, delay: 0.05)
    }

    func resetSleepRules() {
        BackgroundTabBudget.shared.configuration = .off
        BackgroundTabBudget.shared.reset()
        AgentSleepRules.untouchedSeconds = AgentSleepRules.defaultUntouchedSeconds
    }

    /// Four session tabs; the agent last used the first one. Under a budget of 1, untouched agent tabs sleep (they
    /// used to be exempt for the session's whole life) and the current one doesn't; `tabs` says which are asleep.
    func testUntouchedAgentTabsSleepUnderTheBudgetButNotTheCurrentOne() async throws {
        realDriverRig()
        AgentSleepRules.untouchedSeconds = 0.3
        defer { resetSleepRules() }
        let session = try await openAgentSession("Sleep Agent")
        let first = try await driveTab(session)
        var others: [WebKitTab] = []
        for _ in 0..<3 { others.append(try await driveTab(session)) }
        // The agent works in the first tab again: it is the current one.
        _ = try await session.perform(driveStep(.read, tab: first))
        XCTAssertEqual(session.currentTabID, first.id)
        XCTAssertEqual(first.state.agentAwakeUntil, .distantFuture)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(others.allSatisfy { $0.state.agentAllowsSleep() }, "untouched tabs are no longer held")

        smallBudget()
        let shown = AgentSessionManager.shared.shownTabIDs()
        let slept = await waitUntil(timeout: 8) {
            others.filter { !$0.isLoaded }.count >= others.filter { !shown.contains($0.id) }.count - 1
        }
        XCTAssertTrue(slept, "untouched agent tabs slept under the budget: \(others.map(\.isLoaded))")
        XCTAssertTrue(first.isLoaded, "the session's current tab stays awake")
        XCTAssertFalse(BackgroundTabBudget.shared.sleeps.contains { $0.itemID == first.id })
        XCTAssertTrue(others.contains { !$0.isLoaded }, "at least one agent tab slept")

        let result = try await session.perform(AgentStep(tool: .tabs))
        guard case .tabs(let list) = result else { return XCTFail("tabs answers a list") }
        let asleep = Set(list.filter { $0.isAsleep == true }.map(\.tab))
        XCTAssertEqual(asleep, Set(others.filter { !$0.isLoaded }.map { AgentTabID($0.id) }))
        let text = AgentBridgeFormat.blocks(for: result, tool: .tabs, inline: false, allowsResources: false) { $0 }
        XCTAssertTrue("\(text)".contains("asleep"), "the tabs output says which tabs sleep: \(text)")
    }

    /// Acting on a slept tab wakes it: an old ref is stale with a message saying the tab slept, a fresh read works,
    /// and a click on the fresh ref acts on the page.
    func testActingOnASleptAgentTabWakesItAndOldRefsAreStale() async throws {
        realDriverRig()
        AgentSleepRules.untouchedSeconds = 0.2
        defer { resetSleepRules() }
        let session = try await openAgentSession("Sleep Agent")
        let sleeper = try await driveTab(session)
        let oldRef = try await driveRef("button", "Change", in: sleeper)
        let other = try await driveTab(session)
        _ = try await session.perform(driveStep(.read, tab: other))
        try await Task.sleep(for: .milliseconds(300))
        // The sleep itself through the same path the budget uses.
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let item = try XCTUnwrap(workspace.items.values.first { $0.id == sleeper.id })
        let slept = await withCheckedContinuation { continuation in
            workspace.sleepBackgroundTab(item) { continuation.resume(returning: $0) }
        }
        if !slept, AgentSessionManager.shared.shownTabIDs().contains(sleeper.id) {
            throw XCTSkip("the agent window shows this tab, so it may not sleep")
        }
        XCTAssertTrue(slept, "an untouched agent tab may sleep")
        XCTAssertFalse(sleeper.isLoaded)

        let woken = AgentDriver.shared.wokenTabs
        await expectFailure(performTask(session, driveStep(.click, tab: sleeper, ref: oldRef)), .staleRef)
        XCTAssertEqual(AgentDriver.shared.wokenTabs, woken + 1, "the call woke the tab")
        XCTAssertTrue(sleeper.isLoaded)
        XCTAssertEqual(session.currentTabID, sleeper.id)
        do {
            _ = try await AgentDriver.shared.resolve(AgentRef(rawValue: oldRef), in: sleeper)
            XCTFail("an old ref is stale")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .staleRef)
            XCTAssertTrue(error.message.contains("slept"), error.message)
        }
        let fresh = try await driveRef("button", "Change", in: sleeper)
        _ = try await session.perform(driveStep(.click, tab: sleeper, ref: fresh))
        let out = try await pageString(sleeper, "document.getElementById('out').textContent")
        XCTAssertTrue(out?.hasPrefix("changed") == true, "the click acted on the woken page: \(out ?? "nil")")
    }
}
