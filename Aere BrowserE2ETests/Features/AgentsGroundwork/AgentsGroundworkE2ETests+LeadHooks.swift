@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18, Lead requests of the safety area) Core additions (`AgentDriving.target` / `read(…allowedFrameOrigins:)`
/// defaults, grant editing and audit slots) and the hooks in Lead files: the user's typed address, content rule lists
/// rebuilt, Clear Browsing Data's "Agent activity log", the background agent window, hidden profiles never saved or
/// restored.
extension AgentsGroundworkE2ETests {
    /// A driver that implements only the old three-argument `read` shape through the new requirement: the protocol's
    /// convenience `read(_:mode:ref:)` passes nil (every frame), and `target` fails closed until a driver describes refs.
    private final class RecordingDriver: AgentDriving {
        var frameFilters: [Set<String>?] = []
        var uploadFolders: (@MainActor (AgentTabID) -> [URL])?
        private func no() -> AgentError { AgentError(code: .unsupported, message: "stub", nextStep: nil) }
        func attach(_ tab: AgentTabID) async throws {}
        func detach(_ tab: AgentTabID) async {}
        func read(_ tab: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?, allowedFrameOrigins: Set<String>?)
            async throws -> AgentSnapshot {
            frameFilters.append(allowedFrameOrigins)
            return AgentSnapshot(text: "", revision: 1, mode: mode, baseRevision: nil)
        }
        func find(_ tab: AgentTabID, query: String, allowedFrameOrigins: Set<String>?) async throws -> AgentSnapshot { throw no() }
        func click(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentActionReply { throw no() }
        func type(_ tab: AgentTabID, ref: AgentRef, text: String, submit: Bool) async throws -> AgentActionReply { throw no() }
        func fill(_ tab: AgentTabID, fields: [AgentFillField]) async throws -> AgentActionReply { throw no() }
        func select(_ tab: AgentTabID, ref: AgentRef, values: [String]) async throws -> AgentActionReply { throw no() }
        func key(_ tab: AgentTabID, _ key: String) async throws -> AgentActionReply { throw no() }
        func scroll(_ tab: AgentTabID, ref: AgentRef?, direction: AgentScrollDirection, amount: Double?) async throws
            -> AgentActionReply { throw no() }
        func wait(_ tab: AgentTabID, for condition: AgentWaitCondition, timeout: TimeInterval) async throws
            -> AgentActionReply { throw no() }
        func screenshot(_ tab: AgentTabID, ref: AgentRef?, boxes: Bool) async throws -> AgentScreenshot { throw no() }
        func batch(_ tab: AgentTabID, steps: [AgentStep], allowedFrameOrigins: Set<String>?) async throws -> AgentActionReply { throw no() }
        func console(_ tab: AgentTabID, since: Int?) async throws -> AgentLogPage { throw no() }
        func network(_ tab: AgentTabID, since: Int?) async throws -> AgentLogPage { throw no() }
        func inspect(_ tab: AgentTabID, ref: AgentRef) async throws -> String { throw no() }
        func run(_ tab: AgentTabID, js: String) async throws -> String { throw no() }
    }

    private final class StubSafety: AgentGrantEditing, AgentAuditReading {
        var grants: [AgentStoredGrant] = []
        var cleared: [Date?] = []
        func storedGrants(profileID: UUID?) async -> [AgentStoredGrant] { grants.filter { profileID == nil || $0.profileID == profileID } }
        func setStoredGrant(_ grant: AgentStoredGrant) async {
            grants.removeAll { $0.origin == grant.origin && $0.profileID == grant.profileID }
            grants.append(grant)
        }
        func removeStoredGrant(origin: String, profileID: UUID) async {
            grants.removeAll { $0.origin == origin && $0.profileID == profileID }
        }
        func auditEntries(profileID: UUID?, before: Date?, limit: Int) async -> [AgentAuditEntry] { [] }
        func exportAudit(profileID: UUID?) async -> Data { Data() }
        func clearAudit(since: Date?) async { cleared.append(since) }
    }

    /// Core additions: the frame filter reaches the driver (nil from the old call shape), `target` fails closed by
    /// default, the target types round-trip as JSON, and the grant editor / audit slots work through `AgentServices`.
    func testCoreTargetFrameFilterAndSettingsSlots() async throws {
        let driver = RecordingDriver()
        let tab = AgentTabID(UUID())
        _ = try await driver.read(tab, mode: .text, ref: nil)
        _ = try await driver.read(tab, mode: .text, ref: nil, allowedFrameOrigins: ["https://a.example"])
        XCTAssertEqual(driver.frameFilters, [nil, ["https://a.example"]])
        do {
            _ = try await driver.target(tab, ref: AgentRef(rawValue: "e1"))
            XCTFail("the default target fails closed")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .unsupported)
        }
        let info = AgentTargetInfo(ref: AgentRef(rawValue: "e2"), frameOrigin: "https://pay.example", isMainFrame: false,
                                   fieldKind: .card)
        let decoded = try JSONDecoder().decode(AgentTargetInfo.self, from: JSONEncoder().encode(info))
        XCTAssertEqual(decoded, info)
        XCTAssertEqual(AgentFieldKind(rawValue: "oneTimeCode"), .oneTimeCode)

        let services = AgentServices.shared
        let (oldEditor, oldAudit) = (services.grantEditor, services.audit)
        defer { services.grantEditor = oldEditor; services.audit = oldAudit }
        let safety = StubSafety()
        services.grantEditor = safety
        services.audit = safety
        let profile = UUID()
        try await services.grantEditor?.setStoredGrant(AgentStoredGrant(profileID: profile, origin: "https://a.example",
                                                                    level: .read, createdAt: Date(), expiresAt: nil))
        try await services.grantEditor?.setStoredGrant(AgentStoredGrant(profileID: profile, origin: "https://a.example",
                                                                    level: .act, createdAt: Date(), expiresAt: nil))
        let listed = await services.grantEditor?.storedGrants(profileID: profile)
        XCTAssertEqual(listed?.map(\.level), [.act])
        await services.grantEditor?.removeStoredGrant(origin: "https://a.example", profileID: profile)
        let empty = await services.grantEditor?.storedGrants(profileID: nil)
        XCTAssertEqual(empty?.count, 0)
        // With no `clearAgentActivity` override, Clear Browsing Data's hook goes to the audit slot.
        await AgentDataHooks.clear(since: nil)
        XCTAssertEqual(safety.cleared.count, 1)
    }

    /// Choosing an address in the Command Bar for the current tab tells safety, only for an agent-controlled tab, and
    /// before the load; a rebuild of the tab's content rule lists calls `contentRuleListsDidReset` for agent tabs only.
    func testUserTypedAddressAndRuleListResetHooks() async throws {
        let browser = try self.browser
        let opened = try await openTabAndWait(fixtureURL("/agents/page"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        var typed: [URL] = []
        AgentNavigationHooks.userTypedAddress = { hookTab, url in
            XCTAssertTrue(hookTab === tab)
            XCTAssertNotEqual(hookTab.state.url, url, "called before the load")
            typed.append(url)
        }
        var resets: [WKUserContentController] = []
        AgentNavigationHooks.contentRuleListsDidReset = { _, controller in resets.append(controller) }

        // A normal tab: no calls.
        browser.showCommandBar(.currentTab)
        try typeInCommandBar(fixtureURL("/agents/other").absoluteString)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        _ = await waitForLoad(of: tab, title: "Agent Other")
        XCTAssertTrue(typed.isEmpty)
        XCTAssertTrue(resets.isEmpty, "\(resets.count)")

        tab.state.agentControl = control()
        browser.showCommandBar(.currentTab)
        let target = fixtureURL("/agents/page")
        try typeInCommandBar(target.absoluteString)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let loaded = await waitForLoad(of: tab, title: "Agent Page")
        XCTAssertTrue(loaded)
        XCTAssertEqual(typed.map(\.path), ["/agents/page"])
        let controller = try XCTUnwrap(tab.webView?.configuration.userContentController)
        XCTAssertFalse(resets.isEmpty, "the main-frame navigation rebuilt the lists")
        XCTAssertTrue(resets.allSatisfy { $0 === controller })
        print("AGENT-METRIC rule-list-resets-per-navigation=\(resets.count)")
        tab.state.agentControl = nil
    }

    /// Clear Browsing Data: the "Agent activity log" row shows only while agents are on, is unticked by default, and
    /// clears the log for the chosen range only when ticked (also on its own).
    func testClearBrowsingDataAgentActivity() async throws {
        let browser = try self.browser
        let window = try XCTUnwrap(browser.window)
        var cleared: [Date?] = []
        AgentDataHooks.clearAgentActivity = { cleared.append($0) }

        AgentDataHooks.showsAgentActivityOption = { false }
        browser.showClearBrowsingData()
        XCTAssertNil(driver.findView(identifier: "aere.clearData.agentActivity", in: window), "hidden while agents are off")
        browser.dismissOverlay()

        AgentDataHooks.showsAgentActivityOption = { true }
        browser.showClearBrowsingData()
        var card = try XCTUnwrap(driver.findView(identifier: "aere.clearDataCard", in: window) as? ClearBrowsingDataCard)
        let row = try toggle("aere.clearData.agentActivity", in: window)
        XCTAssertFalse(row.isOn, "unticked by default")
        card.clearButton.performClick(nil)
        var done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData
            && self.driver.findView(identifier: "aere.clearDataCard", in: window) == nil }
        XCTAssertTrue(done)
        XCTAssertTrue(cleared.isEmpty, "not ticked: the log stays")

        browser.showClearBrowsingData()
        card = try XCTUnwrap(driver.findView(identifier: "aere.clearDataCard", in: window) as? ClearBrowsingDataCard)
        try choose("aere.clearDataRange.today", inPicker: "aere.clearDataRange", in: window)
        for id in ["aere.clearDataHistory", "aere.clearDataSiteData", "aere.clearDataCache"] {
            let box = try toggle(id, in: window)
            if box.isOn { box.performClick(nil) }
        }
        XCTAssertFalse(card.clearButton.isEnabled, "nothing ticked")
        try toggle("aere.clearData.agentActivity", in: window).performClick(nil)
        XCTAssertTrue(card.clearButton.isEnabled, "the log alone can be cleared")
        card.clearButton.performClick(nil)
        done = await waitUntil(timeout: 10) { !browser.isClearingBrowsingData
            && self.driver.findView(identifier: "aere.clearDataCard", in: window) == nil }
        XCTAssertTrue(done)
        XCTAssertEqual(cleared.count, 1)
        XCTAssertEqual(cleared.first ?? nil, Calendar.current.startOfDay(for: Date()), "the range's start")
    }

    /// The agent window never takes focus or loads the Space's selection; windows on a hidden (Agent) profile are
    /// neither saved nor restored, so an agent window open at quit doesn't come back as a normal window.
    func testBackgroundWindowAndHiddenProfileWindowsNotRestored() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        let workspace = try self.workspace
        let app = AereAppController.shared
        let main = try self.browser
        let home = main.currentSpace
        let (agent, agentSpace) = try workspace.createProfileWithSpace(name: "Agent")
        workspace.setAgentProfile(agent.id)
        let keyBefore = NSApp.keyWindow
        let count = app.browserControllers.count

        let background = try XCTUnwrap(app.openBackgroundBrowserWindow(spaceID: agentSpace.id))
        let window = try XCTUnwrap(background.window)
        XCTAssertEqual(background.currentSpaceID, agentSpace.id)
        XCTAssertEqual(app.browserControllers.count, count + 1)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(window.isMainWindow)
        XCTAssertFalse(window.isRestorable)
        XCTAssertTrue(NSApp.keyWindow === keyBefore, "the key window is unchanged")
        XCTAssertFalse(NSApp.isActive)
        XCTAssertNil(app.openBackgroundBrowserWindow(spaceID: UUID()), "no window for an unknown Space")

        // Saved: only the normal window, also when the agent window is the one closing last.
        app.saveWindowSession()
        var saved = try await XCTUnwrap(app.store).storedWindows()
        XCTAssertEqual(saved.map(\.spaceID), [home.id])
        app.saveWindowSession(closing: background)
        saved = try await XCTUnwrap(app.store).storedWindows()
        XCTAssertEqual(saved.map(\.spaceID), [home.id])

        // A record of the hidden Space (written before the profile was hidden) is skipped at restore.
        let record = try XCTUnwrap(background.windowRecord())
        let restored = app.restoreWindows([record])
        XCTAssertTrue(restored.isEmpty, "a hidden profile's window is not restored")

        _ = relaunchSession(storageID: storage)
        XCTAssertFalse(app.browserControllers.contains { $0.currentSpaceID == agentSpace.id })
        XCTAssertTrue(app.browserControllers.contains { $0.currentSpaceID == home.id })
    }

    // MARK: Settings area requests (R1–R4)

    private final class StubOnboardingRow: OnboardingExtraRow {
        static var finished: [Bool] = []
        let view: NSView = {
            let view = NSView(frame: .zero)
            view.identifier = NSUserInterfaceItemIdentifier("aere.test.onboardingExtraRow")
            return view
        }()
        func height(forWidth width: CGFloat) -> CGFloat { 44 }
        func onboardingDidFinish(completed: Bool) { Self.finished.append(completed) }
    }

    /// R2: the console capture switch defaults on and posts the settings notification; R3: deleting a profile tells the
    /// agent areas (incognito never does).
    func testConsoleCaptureKeyAndProfileDeletedHook() async throws {
        let settings = AereSettings.shared
        XCTAssertEqual(AereSettings.agentsConsoleCaptureKey, "aere.agents.consoleCapture")
        XCTAssertTrue(settings.agentsConsoleCapture, "on by default")
        var posts = 0
        let observer = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: settings,
                                                              queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        settings.setAgentsConsoleCapture(false)
        XCTAssertFalse(settings.agentsConsoleCapture)
        XCTAssertEqual(settings.defaults.object(forKey: "aere.agents.consoleCapture") as? Bool, false)
        settings.setAgentsConsoleCapture(false)
        XCTAssertEqual(posts, 1, "no post without a change")
        settings.setAgentsConsoleCapture(true)
        XCTAssertTrue(settings.agentsConsoleCapture)

        var deleted: [UUID] = []
        let installed = AgentProfileHooks.profileWasDeleted  // the app's own, set once at launch: later tests need it back
        AgentProfileHooks.profileWasDeleted = { deleted.append($0) }
        defer { AgentProfileHooks.profileWasDeleted = installed }
        let workspace = try self.workspace
        let (profile, _) = try workspace.createProfileWithSpace(name: "Gone")
        var finished = false
        try workspace.deleteProfile(profile.id) { _ in finished = true }
        _ = await waitUntil(timeout: 10) { finished }
        XCTAssertEqual(deleted, [profile.id])
    }

    /// R4: a registered extra row appears in Customize under the AI note, inside the panel, and hears the end of
    /// onboarding: skipped = false, finished = true.
    func testOnboardingExtraRow() async throws {
        let before = OnboardingCustomizePanel.extraRowFactories
        OnboardingCustomizePanel.extraRowFactories = before + [{ StubOnboardingRow() }]
        StubOnboardingRow.finished = []
        defer {
            OnboardingCustomizePanel.extraRowFactories = before
            StubOnboardingRow.finished = []
        }

        var controller = try launchOnboarding(scene: "customize")
        settle(controller)
        let panel = controller.customizePanel
        panel.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(panel.extraRows.last?.view)
        XCTAssertTrue(row.superview === panel)
        XCTAssertEqual(row.frame.height, 44)
        XCTAssertEqual(row.frame.minX, panel.preview.frame.minX, "in the preview's column")
        XCTAssertGreaterThanOrEqual(row.frame.minY, panel.preview.frame.maxY + 12, "under the preview")
        XCTAssertLessThanOrEqual(row.frame.maxY, panel.bounds.height, "inside the panel")
        XCTAssertLessThanOrEqual(panel.defaultBrowserNote.frame.maxY, panel.bounds.height, "the form still fits")
        print("AGENT-METRIC onboarding-row-bottom=\(row.frame.maxY) form-bottom=\(panel.defaultBrowserNote.frame.maxY) "
              + "panel-height=\(panel.bounds.height) preview-height=\(panel.preview.frame.height)")
        controller.skip()
        _ = try await completeExit(controller)
        XCTAssertEqual(StubOnboardingRow.finished, [false])

        controller = try launchOnboarding(scene: "done")
        settle(controller)
        controller.finish(.finished)
        _ = try await completeExit(controller)
        XCTAssertEqual(StubOnboardingRow.finished, [false, true])
    }
}
