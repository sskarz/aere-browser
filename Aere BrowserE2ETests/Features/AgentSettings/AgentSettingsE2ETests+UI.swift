@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 4, settings-ui stream) The page, detection against fake CLIs on a fake PATH, Connect, the consent card,
/// sites and audit log, the console capture switch, the onboarding row. Real `Process` runs of fake CLIs and shells, real
/// presses through the in-process driver, real relaunches for persistence. Nothing touches the real PATH, shell, HOME,
/// agents' config folders, the Keychain or the network.
extension AgentSettingsE2ETests {
    // MARK: Hooks and helpers

    func resetUIStreamHooks() {
        AgentSettingsHooks.resetForTests()
        AgentServices.shared.connectors = nil
        AgentServices.shared.grantEditor = nil
        AgentServices.shared.audit = nil
        AgentsInstalledSection.staleAfter = 30
        for window in uiWindows { window.orderOut(nil) }
        uiWindows = []
        for fake in uiFakeCLIs { fake.cleanup() }
        uiFakeCLIs = []
    }

    func makeFakeCLIs() throws -> AgentFakeCLIs {
        let fake = try AgentFakeCLIs()
        uiFakeCLIs.append(fake)
        return fake
    }

    /// The Settings window's tabs view on the Agents tab (the same hierarchy the real window has: sidebar, scroll view, page).
    /// (Settings redesign) `advanced` shows the sections behind "Show advanced settings" (most of these tests use them);
    /// the choice is in the session's own isolated defaults.
    func openAgentsSettings(dark: Bool = false, advanced: Bool = true) -> (NSWindow, AereSettingsTabsView) {
        AereSettings.shared.setSelectedSettingsTab("agents")
        AereSettings.shared.defaults.set(advanced, forKey: AgentsSettingsPageView.showAdvancedKey)
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size(for: "agents")))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        uiWindows.append(window)
        return (window, view)
    }

    func closeUIWindows() {
        for window in uiWindows { window.orderOut(nil); window.contentView = nil }
        uiWindows = []
    }

    func agentValue(_ id: String, in window: NSWindow) -> String? {
        driver.findView(identifier: id, in: window)?.accessibilityValue() as? String
    }

    func agentText(_ id: String, in window: NSWindow) -> String? {
        (driver.findView(identifier: id, in: window) as? NSTextField)?.stringValue
    }

    /// Present and not hidden (a hidden card or note is not "shown").
    func isShown(_ id: String, in window: NSWindow) -> Bool {
        guard let view = driver.findView(identifier: id, in: window) else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    func page(in window: NSWindow) throws -> AgentsSettingsPageView {
        try XCTUnwrap(driver.findView(identifier: "aere.settings.page.agents", in: window) as? AgentsSettingsPageView)
    }

    func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: The page

    /// The page, its ids, defaults, section order, scrolling and the master switch.
    ///
    /// Guards: #1500, #1501.
    func testPageIdsDefaultsOrderAndMasterSwitch() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let launchesBefore = AgentDetector.launchCount
        let settings = AereSettings.shared
        XCTAssertFalse(settings.agentsEnabled)
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        XCTAssertNil(settings.agentsSignedInConsentAt)
        XCTAssertTrue(AereSettings.shared.agentsConsoleCapture, "Console capture is on by default")
        XCTAssertEqual(AereSettings.agentsConsoleCaptureKey, "aere.agents.consoleCapture")

        let (window, tabs) = openAgentsSettings(advanced: false)
        // (Settings redesign) Advanced sections are hidden by default: out of the view tree until the button is pressed.
        XCTAssertEqual(driver.findView(identifier: "aere.settings.agents.advancedToggle", in: window)?.accessibilityValue() as? String, "hidden")
        for id in ["installed", "activeSessions", "allowedClients", "audit", "console"] {
            XCTAssertNil(driver.findView(identifier: "aere.settings.agents.\(id)", in: window), "\(id) is hidden by default")
        }
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.agents.connect", in: window))
        // OpenRouter, API keys and the local model are advanced too; only the ChatGPT sign-in (on the Codex row) stays.
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.apiKeys", in: window), "API keys are hidden by default")
        for option in ["anthropic", "openai", "gemini", "openrouterKey", "local"] {
            XCTAssertNil(driver.findView(identifier: "aere.settings.agents.account.\(option).field", in: window), option)
        }
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.agents.account.chatgpt.connect", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.account.openrouter.connect", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.accounts.caption", in: window), "No profile caption on the main page")
        XCTAssertNil(try page(in: window).apiKeys, "Nothing about the keys is loaded before advanced settings are shown")
        press("aere.settings.agents.advancedToggle", in: window)
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.agents.account.anthropic.field", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.settings.agents.advancedToggle", in: window)?.accessibilityValue() as? String, "shown")
        XCTAssertTrue(AereSettings.shared.defaults.bool(forKey: AgentsSettingsPageView.showAdvancedKey), "The choice is remembered")
        tabs.layoutSubtreeIfNeeded()
        // The Agents tab is the last of the sidebar and pressing it shows the page.
        XCTAssertEqual(AereSettingsTabsView.pages.last?.id, "agents")
        AereSettings.shared.setSelectedSettingsTab("general")
        press("aere.settings.tab.agents", in: window)
        tabs.finishTransition()
        tabs.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabs.selectedPageID, "agents")

        let ids = [
            "aere.settings.page.agents", "aere.settings.agents.enabled", "aere.settings.agents.note",
            "aere.settings.agents.installed", "aere.settings.agents.detectRefresh", "aere.settings.agents.detectStatus",
            "aere.settings.agents.detectNote",
            "aere.settings.agents.connect", "aere.settings.agents.connectUnavailable",
            "aere.settings.agents.accounts",
            "aere.settings.agents.profile", "aere.settings.agents.profileNote", "aere.settings.agents.signedInSessions",
            "aere.settings.agents.sites", "aere.settings.agents.sitesUnavailable",
            "aere.settings.agents.activeSessions", "aere.settings.agents.allowedClients",
            "aere.settings.agents.audit", "aere.settings.agents.auditUnavailable",
            "aere.settings.agents.console", "aere.settings.agents.consoleCapture", "aere.settings.agents.consoleNote",
        ] + AgentDetector.programNames.map { "aere.settings.agents.detected.\($0)" }
        for id in ids { XCTAssertNotNil(driver.findView(identifier: id, in: window), "Missing \(id) while agents are off") }

        // Defaults: master off, signed-in off, console on; nothing detected, nothing started.
        XCTAssertFalse(try toggle("aere.settings.agents.enabled", in: window).isOn)
        XCTAssertFalse(try toggle("aere.settings.agents.signedInSessions", in: window).isOn)
        XCTAssertTrue(try toggle("aere.settings.agents.consoleCapture", in: window).isOn)
        for name in AgentDetector.programNames {
            XCTAssertEqual(agentValue("aere.settings.agents.detected.\(name)", in: window), "unknown", name)
        }
        XCTAssertEqual(AgentDetector.launchCount, launchesBefore, "No process starts while agents are off")
        // The sections are dimmed and their controls off while agents are off.
        XCTAssertFalse((driver.findView(identifier: "aere.settings.agents.detectRefresh", in: window) as? NSButton)?.isEnabled ?? true)
        XCTAssertFalse(try toggle("aere.settings.agents.signedInSessions", in: window).isEnabled)
        XCTAssertTrue(try toggle("aere.settings.agents.enabled", in: window).isEnabled)
        // The note says, in plain words, that what agents read goes to their AI service.
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.note", in: window)).contains("goes to the AI service"))

        // Section order, top to bottom.
        let page = try page(in: window)
        let order = ["connect", "sites", "permissions", "profile", "pane", "monitor", "advancedToggle", "apiKeys", "console", "installed", "activeSessions",
                     "allowedClients", "audit"]
            .map { "aere.settings.agents.\($0)" }
        var lastY: CGFloat = -1   // strictly increasing except where a section has no height yet
        for id in order {
            let view = try XCTUnwrap(driver.findView(identifier: id, in: window), id)
            let y = page.convert(view.bounds, from: view).minY
            XCTAssertGreaterThanOrEqual(y, lastY, "\(id) comes after the section above it (the Accounts placeholder has no height yet)")
            lastY = y
        }
        // The page is a scroll view's document and as tall as its content (the window can be shorter).
        let scroller = try XCTUnwrap(driver.findView(identifier: "aere.settings.pageScroll.agents", in: window) as? NSScrollView)
        XCTAssertTrue(scroller.documentView === page)
        // The page's new height reaches the scroll view on the next turn of the run loop (AgentsSettingsPageView.layout).
        await pause(0.1)
        tabs.layoutSubtreeIfNeeded()
        let audit = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.audit", in: window))
        XCTAssertGreaterThanOrEqual(page.frame.height, page.convert(audit.bounds, from: audit).maxY)

        // The master switch: a real press turns Agents on (sections wake up), another turns them off.
        press("aere.settings.agents.enabled", in: window)
        XCTAssertTrue(settings.agentsEnabled)
        XCTAssertTrue(try toggle("aere.settings.agents.signedInSessions", in: window).isEnabled)
        press("aere.settings.agents.enabled", in: window)
        XCTAssertFalse(settings.agentsEnabled)
        XCTAssertFalse(try toggle("aere.settings.agents.signedInSessions", in: window).isEnabled)
        // Dark appearance lays out the same ids.
        let (dark, _) = openAgentsSettings(dark: true)
        XCTAssertNotNil(driver.findView(identifier: "aere.settings.agents.sites", in: dark))
    }

    // MARK: Detection

    /// Fake CLIs found through a fake login shell: found / missing / not executable / hanging `--version`, the shell's
    /// arguments, the refresh button, and the UI never waiting for a hung program.
    ///
    /// Guards: #1502, #1503.
    func testDetectionFindsMissingAndHangingProgramsThroughTheLoginShell() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let cli = try makeFakeCLIs()
        let extra = cli.root.appendingPathComponent("bin2")
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        try cli.install("claude", version: "2.1.0")
        try cli.install("codex", version: "0.5.1")
        try cli.installHanging("agy")
        try cli.installNotExecutable("copilot")
        try cli.install("claude-agent-acp", version: "0.9.0", in: extra)
        // codex-acp is nowhere. A relative PATH entry and a dead one are skipped.
        let shell = try cli.shell(path: "relative/dir:/nonexistent-folder:\(cli.bin.path):\(extra.path)")
        AgentSettingsHooks.detectorEnvironment = cli.environment(shell: shell, versionTimeout: 0.6)
        AereSettings.shared.setAgentsEnabled(true)

        let started = Date()
        let launchesBefore = AgentDetector.launchCount
        let (window, _) = openAgentsSettings()
        var status = agentValue("aere.settings.agents.detectStatus", in: window)
        XCTAssertEqual(status, "checking", "Detection starts when the page is shown with agents on")
        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude", in: window), "checking")
        let done = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "done" }
        status = agentValue("aere.settings.agents.detectStatus", in: window)
        XCTAssertTrue(done, "Status \(status ?? "nil")")
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "The hanging --version is killed after its timeout, not waited for")

        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude", in: window), "found:\(cli.bin.path)/claude")
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.detected.claude", in: window)).contains("claude 2.1.0"))
        XCTAssertEqual(agentValue("aere.settings.agents.detected.codex", in: window), "found:\(cli.bin.path)/codex")
        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude-agent-acp", in: window), "found:\(extra.path)/claude-agent-acp")
        XCTAssertEqual(agentValue("aere.settings.agents.detected.codex-acp", in: window), "missing")
        XCTAssertEqual(agentValue("aere.settings.agents.detected.copilot", in: window), "missing", "A file that isn't executable isn't a program")
        // A program whose --version hangs is found, without a version, and says so. (Antigravity's `agy`, which
        // replaced Gemini CLI: no "API key only" any more, it signs in with Google itself.)
        XCTAssertEqual(agentValue("aere.settings.agents.detected.agy", in: window), "found:\(cli.bin.path)/agy")
        let agy = try XCTUnwrap(agentText("aere.settings.agents.detected.agy", in: window))
        XCTAssertTrue(agy.contains("version didn't answer"), agy)
        XCTAssertFalse(agy.contains("API key only"), agy)
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.detected.gemini", in: window), "Gemini CLI is gone")
        // The shell was asked as a login shell for its PATH.
        let args = try XCTUnwrap(cli.recordedShellArguments)
        XCTAssertTrue(args.hasPrefix("-l -c"), args)
        XCTAssertTrue(args.contains("$PATH"), args)
        XCTAssertGreaterThan(AgentDetector.launchCount, launchesBefore)

        // "Check again" runs it again.
        let before = AgentDetector.launchCount
        press("aere.settings.agents.detectRefresh", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.detectStatus", in: window), "checking")
        let again = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "done" }
        XCTAssertTrue(again)
        XCTAssertGreaterThan(AgentDetector.launchCount, before)
        // The UI stays free while a program hangs: the run loop turned many times during the wait above, and a removed
        // program shows as missing at the next check.
        try FileManager.default.removeItem(at: cli.bin.appendingPathComponent("codex"))
        press("aere.settings.agents.detectRefresh", in: window)
        _ = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "done" }
        XCTAssertEqual(agentValue("aere.settings.agents.detected.codex", in: window), "missing")
    }

    /// The detector on its own: a shell that fails, doesn't exist or hangs; fallback folders; versions optional.
    ///
    /// Guards: #1502, #1504.
    func testDetectorSurvivesFailingMissingAndHangingShells() async throws {
        relaunchSession(storageID: nil)
        let cli = try makeFakeCLIs()
        try cli.install("claude", version: "3.0.0")
        // A shell that exits 3: the PATH can't be read, the fallback folders are searched instead.
        let failing = try await AgentDetector.detect(cli.environment(shell: cli.failingShell(status: 3), fallback: [cli.bin.path]))
        XCTAssertNil(failing.loginPath)
        XCTAssertTrue(try XCTUnwrap(failing.shellProblem).contains("status 3"), failing.shellProblem ?? "")
        XCTAssertEqual(failing.program("claude")?.path, "\(cli.bin.path)/claude")
        XCTAssertEqual(failing.program("claude")?.version, "claude 3.0.0")
        XCTAssertNil(failing.program("codex")?.path)
        // No fallback: everything is missing, nothing crashes.
        let empty = try await AgentDetector.detect(cli.environment(shell: cli.failingShell(), fallback: []))
        XCTAssertTrue(empty.programs.allSatisfy { !$0.isFound })
        XCTAssertEqual(empty.programs.map(\.name), AgentDetector.programNames)
        // A shell that doesn't exist.
        let gone = await AgentDetector.detect(cli.environment(shell: URL(fileURLWithPath: "/nonexistent/shell"), fallback: []))
        XCTAssertTrue(try XCTUnwrap(gone.shellProblem).contains("Couldn't start your shell"), gone.shellProblem ?? "")
        // A shell that hangs is killed at its timeout.
        let started = Date()
        let hung = try await AgentDetector.detect(cli.environment(shell: cli.hangingShell(), shellTimeout: 0.5, fallback: []))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertTrue(try XCTUnwrap(hung.shellProblem).contains("too long"), hung.shellProblem ?? "")
        // Versions are optional.
        var env = try cli.environment(shell: cli.shell(path: cli.bin.path))
        env.checksVersions = false
        let plain = await AgentDetector.detect(env)
        XCTAssertEqual(plain.program("claude")?.path, "\(cli.bin.path)/claude")
        XCTAssertNil(plain.program("claude")?.version)
        // `resolve` only takes absolute, executable, regular files.
        XCTAssertEqual(AgentDetector.resolve("claude", inPath: "rel:\(cli.bin.path)"), "\(cli.bin.path)/claude")
        XCTAssertNil(AgentDetector.resolve("claude", inPath: "rel:/nonexistent"))
        XCTAssertNil(AgentDetector.resolve("bin", inPath: cli.root.path), "A directory isn't a program")

        // On the page: a failing shell shows "shellFailed" and the fallback result, and the UI isn't blocked.
        AgentSettingsHooks.detectorEnvironment = try cli.environment(shell: cli.failingShell(), fallback: [cli.bin.path])
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let finished = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "shellFailed" }
        XCTAssertTrue(finished)
        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude", in: window), "found:\(cli.bin.path)/claude")
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.detectStatus", in: window)).contains("status 3"))
    }

    /// The off rule: no process, no connector call, no grants read while agents are off; turning it on starts them;
    /// turning it off while a check runs drops its answer.
    ///
    /// Guards: #1505.
    func testNothingRunsWhileAgentsAreOff() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let cli = try makeFakeCLIs()
        try cli.install("claude")
        AgentSettingsHooks.detectorEnvironment = try cli.environment(shell: cli.shell(path: cli.bin.path))
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        let source = FakeGrantsSource(grants: [AgentStoredGrant(profileID: UUID(), origin: "https://a.example", level: .read,
                                                                 createdAt: Date(), expiresAt: nil)])
        source.install()
        let launches = AgentDetector.launchCount

        let (window, _) = openAgentsSettings()
        await pause(0.8)
        press("aere.settings.agents.detectRefresh", in: window)   // disabled while off
        await pause(0.3)
        XCTAssertEqual(AgentDetector.launchCount, launches)
        XCTAssertEqual(connector.targetsCalls, 0)
        XCTAssertEqual(source.grantCalls, 0)
        XCTAssertEqual(source.auditCalls, 0)
        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude", in: window), "unknown")

        // On: everything wakes up.
        press("aere.settings.agents.enabled", in: window)
        let found = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detected.claude", in: window)?.hasPrefix("found:") == true }
        XCTAssertTrue(found)
        let loaded = await waitUntil(timeout: 5) { connector.targetsCalls >= 1 && source.grantCalls >= 1 && source.auditCalls >= 1 }
        XCTAssertTrue(loaded)
        // Off again: the rows go back to unknown.
        press("aere.settings.agents.enabled", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude", in: window), "unknown")

        // Off while a check is running: its answer is dropped.
        closeUIWindows()
        AgentSettingsHooks.detectorEnvironment = try cli.environment(shell: cli.hangingShell(), shellTimeout: 1.2)
        AereSettings.shared.setAgentsEnabled(true)
        let (second, _) = openAgentsSettings()
        XCTAssertEqual(agentValue("aere.settings.agents.detectStatus", in: second), "checking")
        AereSettings.shared.setAgentsEnabled(false)
        await pause(2)
        XCTAssertEqual(agentValue("aere.settings.agents.detectStatus", in: second), "idle")
        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude", in: second), "unknown")
    }

    // MARK: Connect

    /// (Play-test, beta 25) Codex's settings say "connected" but Codex itself isn't on this Mac: its row says "Not set
    /// up yet", never "✓ Connected" above the sign-in's "Set up Codex first".
    func testCodexConnectedButNotInstalledIsNotShownAsConnected() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentServices.shared.connectors = FakeAgentConnector()   // Codex: installed folder + connected config
        AgentConnectFlow.autoConnect = false
        AgentsConnectSection.checksProgramInTests = true
        AgentPaneServices.testChoicesOverride = [AgentPaneLauncher.installChoice(.codex, "Codex")]
        defer {
            AgentsConnectSection.checksProgramInTests = false
            AgentPaneServices.testChoicesOverride = nil
        }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let shown = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "notInstalled" }
        XCTAssertTrue(shown, agentValue("aere.settings.agents.connectStatus.codex", in: window) ?? "nil")
    }

    /// (Settings redesign 2026-12-11) One press of Connect previews and applies, then installs Aere's skill where the agent
    /// takes one. A connected agent shows no Connect button and gets a missing skill by itself; an agent that isn't on this
    /// Mac has no button. Errors show as the message; no connector → a note.
    ///
    /// Guards: #1506, #1507.
    func testConnectOnePressConnectsAndInstallsTheSkill() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        AgentConnectFlow.autoConnect = false   // presses Connect itself (automatic connecting has its own test)
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let loaded = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "connected" }
        XCTAssertTrue(loaded)
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.claudeCode", in: window), "notConnected")
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.cursor", in: window), "notFound")
        XCTAssertFalse(isShown("aere.settings.agents.connectUnavailable", in: window))
        // Connected and not-on-this-Mac agents have no button; a not-connected one has one.
        XCTAssertFalse(isShown("aere.settings.agents.connect.codex", in: window), "No Connect on a connected agent")
        XCTAssertFalse(isShown("aere.settings.agents.connect.cursor", in: window), "No Connect on an agent that isn't here")
        XCTAssertTrue(isShown("aere.settings.agents.connect.claudeCode", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.installSkill.codex", in: window), "No Install skill button")
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.connectCard", in: window), "No preview card")
        // (Settings redesign) Agents not on this Mac are one quiet line; Codex's row carries its ChatGPT sign-in.
        // (Agent lists) Every agent has its row; one that isn't here says so (no separate "Not on this Mac" line).
        XCTAssertTrue(isShown("aere.settings.agents.connectStatus.cursor", in: window), "Every agent has its row")
        XCTAssertEqual(agentText("aere.settings.agents.connectStatus.cursor", in: window), "Not on this Mac yet")
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.connectMissing", in: window))
        XCTAssertTrue(isShown("aere.settings.agents.account.chatgpt.connect", in: window), "Sign in with ChatGPT is on the Codex row")
        let codexName = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connectStatus.codex", in: window))
        let chatGPT = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.account.chatgpt.connect", in: window))
        XCTAssertLessThan(chatGPT.convert(chatGPT.bounds, to: nil).maxY, codexName.convert(codexName.bounds, to: nil).minY,
                          "The ChatGPT line sits right under the Codex row")
        // Codex is connected and takes a skill it doesn't have yet: the page adds it by itself, once.
        let autoSkill = await waitUntil(timeout: 5) { connector.skills == [.codex] }
        XCTAssertTrue(autoSkill, "skills: \(connector.skills)")
        XCTAssertTrue(connector.applied.isEmpty)

        // One press: preview, apply, skill; the row turns Connected and its button goes away.
        press("aere.settings.agents.connect.claudeCode", in: window)
        let connected = await waitUntil(timeout: 5) {
            self.agentValue("aere.settings.agents.connectStatus.claudeCode", in: window) == "connected"
        }
        XCTAssertTrue(connected)
        XCTAssertEqual(connector.previewed.last, .claudeCode)
        XCTAssertEqual(connector.applied.map(\.target), [.claudeCode])
        XCTAssertEqual(connector.skills, [.codex, .claudeCode])
        XCTAssertTrue(try XCTUnwrap(agentValue("aere.settings.agents.connectMessage", in: window)).contains("Claude Code is connected"))
        XCTAssertFalse(isShown("aere.settings.agents.connect.claudeCode", in: window))
        let reread = await waitUntil(timeout: 5) { connector.targetsCalls >= 2 }
        XCTAssertTrue(reread, "The statuses are read again after connecting")
        await pause(0.3)
        XCTAssertEqual(connector.skills, [.codex, .claudeCode], "The skill isn't installed twice")

        // A failed apply is a message; no skill; the button stays for another try.
        closeUIWindows()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: true, isConnected: false)
        }
        connector.skillsPresent = []
        let skillsBefore = connector.skills.count
        connector.applyError = FakeAgentConnector.Failure(errorDescription: "disk full")
        let (second, _) = openAgentsSettings()
        _ = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.connect.antigravity", in: second) }
        press("aere.settings.agents.connect.antigravity", in: second)
        let failed = await waitUntil(timeout: 5) { (self.agentValue("aere.settings.agents.connectMessage", in: second) ?? "").contains("disk full") }
        XCTAssertTrue(failed)
        XCTAssertEqual(connector.skills.count, skillsBefore, "No skill for an agent that didn't connect")
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.antigravity", in: second), "notConnected")
        XCTAssertTrue(isShown("aere.settings.agents.connect.antigravity", in: second))
        connector.applyError = nil

        // A failed preview is a message too, and nothing is applied.
        let appliedBefore = connector.applied.count
        connector.previewError = FakeAgentConnector.Failure(errorDescription: "no config folder")
        press("aere.settings.agents.connect.antigravity", in: second)
        let message = await waitUntil(timeout: 5) { (self.agentValue("aere.settings.agents.connectMessage", in: second) ?? "").contains("no config folder") }
        XCTAssertTrue(message)
        XCTAssertEqual(connector.applied.count, appliedBefore)
        connector.previewError = nil

        // Connected, but the skill can't be written: connected all the same, and the message says what failed.
        connector.skillError = FakeAgentConnector.Failure(errorDescription: "read-only folder")
        press("aere.settings.agents.connect.antigravity", in: second)
        let skillFailed = await waitUntil(timeout: 5) { (self.agentValue("aere.settings.agents.connectMessage", in: second) ?? "").contains("read-only folder") }
        XCTAssertTrue(skillFailed)
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.antigravity", in: second), "connected")
        connector.skillError = nil

        // Already set up in the agent: no write, but the skill is still added.
        connector.alreadyConnected = true
        let applied = connector.applied.count
        press("aere.settings.agents.connect.claudeCode", in: second)
        let done = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.claudeCode", in: second) == "connected" }
        XCTAssertTrue(done)
        XCTAssertEqual(connector.applied.count, applied)
        XCTAssertEqual(connector.skills.last, .claudeCode)
        // An agent without a skills folder connects without a skill.
        connector.alreadyConnected = false
        let skillCount = connector.skills.count
        press("aere.settings.agents.connect.cursor", in: second)
        let cursor = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.cursor", in: second) == "connected" }
        XCTAssertTrue(cursor)
        XCTAssertEqual(connector.skills.count, skillCount)

        // No connector in this build: a note, no buttons.
        closeUIWindows()
        AgentServices.shared.connectors = nil
        let (other, _) = openAgentsSettings()
        XCTAssertTrue(isShown("aere.settings.agents.connectUnavailable", in: other))
        XCTAssertFalse(isShown("aere.settings.agents.connect.claudeCode", in: other))
        XCTAssertEqual(agentText("aere.settings.agents.connectUnavailable", in: other), "Connecting agents isn't available in this build.")
    }

    // MARK: Signed-in sessions consent

    /// The switch stays off until Agree; the card ignores presses for 0.5 s; Cancel and Esc leave it off; Agree stores the
    /// time and it survives a relaunch with the same storage; turning off clears it.
    ///
    /// Guards: #1508.
    func testSignedInSessionsConsentCard() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        AereSettings.shared.setAgentsEnabled(true)
        let settings = AereSettings.shared
        var (window, _) = openAgentsSettings()
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
        // Turning it on shows the card and changes nothing.
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.consentCard", in: window))
        XCTAssertFalse(try toggle("aere.settings.agents.signedInSessions", in: window).isOn)
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.consentCard", in: window) as? AgentsInlineCardView)
        let body = card.bodyLabel.stringValue
        XCTAssertTrue(body.contains("act as you on the sites you grant"), body)
        XCTAssertTrue(body.contains("Each site still needs its own grant"), body)
        // Agree at once: ignored. Cancel at once: ignored too.
        press("aere.settings.agents.consentAgree", in: window)
        press("aere.settings.agents.consentCancel", in: window)
        XCTAssertEqual(card.ignoredPresses, 2)
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        XCTAssertTrue(isShown("aere.settings.agents.consentCard", in: window))
        // Cancel after the guard: off, card gone.
        await pause(0.65)
        press("aere.settings.agents.consentCancel", in: window)
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        XCTAssertNil(settings.agentsSignedInConsentAt)
        // Esc cancels.
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.consentCard", in: window))
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        // Agree after the guard.
        let before = Date()
        press("aere.settings.agents.signedInSessions", in: window)
        await pause(0.65)
        press("aere.settings.agents.consentAgree", in: window)
        XCTAssertTrue(settings.agentsUseSignedInSessions)
        let at = try XCTUnwrap(settings.agentsSignedInConsentAt)
        XCTAssertGreaterThanOrEqual(at.timeIntervalSince1970, before.timeIntervalSince1970 - 1)
        XCTAssertLessThanOrEqual(at.timeIntervalSinceNow, 1)
        XCTAssertTrue(try toggle("aere.settings.agents.signedInSessions", in: window).isOn)
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.consentInfo", in: window)).contains("You agreed on"))

        // Persisted across a relaunch with the same storage.
        closeUIWindows()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertTrue(AereSettings.shared.agentsUseSignedInSessions)
        let restored = try XCTUnwrap(AereSettings.shared.agentsSignedInConsentAt)
        XCTAssertEqual(restored.timeIntervalSince1970, at.timeIntervalSince1970, accuracy: 0.001)
        (window, _) = openAgentsSettings()
        XCTAssertTrue(try toggle("aere.settings.agents.signedInSessions", in: window).isOn)
        // Turning it off needs no card and forgets the time.
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
        XCTAssertFalse(AereSettings.shared.agentsUseSignedInSessions)
        XCTAssertNil(AereSettings.shared.agentsSignedInConsentAt)
        XCTAssertEqual(agentText("aere.settings.agents.consentInfo", in: window), "")
        // Turning Agents off dismisses a card that was open.
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.consentCard", in: window))
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
    }

    // MARK: Console capture

    /// The console switch is on by default, lives under `aere.agents.consoleCapture`, and sticks across a relaunch.
    ///
    /// Guards: #1509.
    func testConsoleCaptureSwitchPersists() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        AereSettings.shared.setAgentsEnabled(true)
        var (window, _) = openAgentsSettings()
        XCTAssertTrue(try toggle("aere.settings.agents.consoleCapture", in: window).isOn)
        XCTAssertNil(AereSettings.shared.defaults.object(forKey: "aere.agents.consoleCapture"), "Nothing is stored for the default")
        press("aere.settings.agents.consoleCapture", in: window)
        XCTAssertFalse(try toggle("aere.settings.agents.consoleCapture", in: window).isOn)
        XCTAssertEqual(AereSettings.shared.defaults.object(forKey: "aere.agents.consoleCapture") as? Bool, false)
        XCTAssertFalse(AereSettings.shared.agentsConsoleCapture)
        closeUIWindows()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertFalse(AereSettings.shared.agentsConsoleCapture)
        (window, _) = openAgentsSettings()
        XCTAssertFalse(try toggle("aere.settings.agents.consoleCapture", in: window).isOn)
        press("aere.settings.agents.consoleCapture", in: window)
        XCTAssertTrue(AereSettings.shared.agentsConsoleCapture)
        // A fresh storage starts on again.
        closeUIWindows()
        relaunchSession(storageID: nil)
        XCTAssertTrue(AereSettings.shared.agentsConsoleCapture)
    }

    // MARK: Sites and audit log

    /// Grants: rows, level / expiry edits, two-press remove, adding a typed origin; and without a source a note.
    ///
    /// Guards: #1510.
    func testSitesGrantsEditRemoveAndAdd() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let profile = UUID()
        let source = FakeGrantsSource(grants: [
            AgentStoredGrant(profileID: profile, origin: "https://b.example", level: .act,
                             createdAt: Date(), expiresAt: Date().addingTimeInterval(3 * 86_400)),
            AgentStoredGrant(profileID: profile, origin: "https://a.example", level: .read, createdAt: Date(), expiresAt: nil),
        ])
        source.install()
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let loaded = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.grant.1", in: window) }
        XCTAssertTrue(loaded)
        XCTAssertFalse(isShown("aere.settings.agents.sitesUnavailable", in: window))
        XCTAssertEqual(agentValue("aere.settings.agents.grant.0", in: window), "https://a.example")
        XCTAssertEqual(agentValue("aere.settings.agents.grant.1", in: window), "https://b.example")
        XCTAssertEqual(pickerItems("aere.settings.agents.grantLevel.0", in: window),
                       ["aere.settings.agents.grantLevel.0.read", "aere.settings.agents.grantLevel.0.act"])
        XCTAssertEqual(pickerItems("aere.settings.agents.grantExpiry.0", in: window).count, 4)

        // Edit the level and the expiry.
        try choose("aere.settings.agents.grantLevel.0.act", inPicker: "aere.settings.agents.grantLevel.0", in: window)
        let leveled = await waitUntil(timeout: 5) { source.stored.first { $0.origin == "https://a.example" }?.level == .act }
        XCTAssertTrue(leveled)
        XCTAssertEqual(source.updates.last?.0, "https://a.example")
        try choose("aere.settings.agents.grantExpiry.0.week", inPicker: "aere.settings.agents.grantExpiry.0", in: window)
        let expires = await waitUntil(timeout: 5) { source.stored.first { $0.origin == "https://a.example" }?.expiresAt != nil }
        XCTAssertTrue(expires)
        let week = try XCTUnwrap(source.stored.first { $0.origin == "https://a.example" }?.expiresAt)
        XCTAssertEqual(week.timeIntervalSinceNow, 7 * 86_400, accuracy: 60)
        try choose("aere.settings.agents.grantExpiry.0.never", inPicker: "aere.settings.agents.grantExpiry.0", in: window)
        let never = await waitUntil(timeout: 5) { source.stored.first { $0.origin == "https://a.example" }?.expiresAt == nil }
        XCTAssertTrue(never)

        // Remove takes two presses.
        press("aere.settings.agents.grantRemove.1", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.grantRemove.1", in: window), "armed")
        XCTAssertTrue(source.removed.isEmpty)
        press("aere.settings.agents.grantRemove.1", in: window)
        let removed = await waitUntil(timeout: 5) { source.removed == ["https://b.example"] }
        XCTAssertTrue(removed)
        let gone = await waitUntil(timeout: 5) { !self.isShown("aere.settings.agents.grant.1", in: window) }
        XCTAssertTrue(gone)

        // Adding by typing an origin: normalised; bad input shows a problem and adds nothing.
        let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.grantAddField", in: window) as? NSTextField)
        field.stringValue = "Example.COM:443/some/path?x=1"
        press("aere.settings.agents.grantAdd", in: window)
        let added = await waitUntil(timeout: 5) { source.added.count == 1 }
        XCTAssertTrue(added)
        XCTAssertEqual(source.added.first?.0, "https://example.com")
        XCTAssertEqual(source.added.first?.1, .read)
        field.stringValue = "not a site!"
        press("aere.settings.agents.grantAdd", in: window)
        XCTAssertNotNil(bannerMessage("aere.settings.agents.grantAddProblem", in: window))
        XCTAssertEqual(source.added.count, 1)
        try choose("aere.settings.agents.grantAddLevel.act", inPicker: "aere.settings.agents.grantAddLevel", in: window)
        field.stringValue = "http://localhost:8080"
        press("aere.settings.agents.grantAdd", in: window)
        let second = await waitUntil(timeout: 5) { source.added.count == 2 }
        XCTAssertTrue(second)
        XCTAssertEqual(source.added.last?.0, "http://localhost:8080")
        XCTAssertEqual(source.added.last?.1, .act)
        XCTAssertNil(bannerMessage("aere.settings.agents.grantAddProblem", in: window))

        // Origins typed by users.
        XCTAssertEqual(AgentSettingsOrigin.normalize("example.com"), "https://example.com")
        XCTAssertEqual(AgentSettingsOrigin.normalize("HTTP://Example.com:80/x"), "http://example.com")
        XCTAssertNil(AgentSettingsOrigin.normalize("https://user:pw@example.com:8443"), "Credentials in an origin are refused, not dropped")
        XCTAssertNil(AgentSettingsOrigin.normalize("javascript:alert(1)"))
        XCTAssertNil(AgentSettingsOrigin.normalize("file:///etc/passwd"))
        XCTAssertNil(AgentSettingsOrigin.normalize("two words"))
        XCTAssertNil(AgentSettingsOrigin.normalize(""))

        // Without a source the section says so.
        closeUIWindows()
        AgentServices.shared.grantEditor = nil
        AgentServices.shared.audit = nil
        let (other, _) = openAgentsSettings()
        XCTAssertTrue(isShown("aere.settings.agents.sitesUnavailable", in: other))
        XCTAssertFalse(isShown("aere.settings.agents.grantAdd", in: other))
        XCTAssertTrue(isShown("aere.settings.agents.auditUnavailable", in: other))
    }

    /// The audit log: newest first, filter by agent, export JSON and CSV to a file, clear takes two presses.
    ///
    /// Guards: #1510, #1511.
    func testAuditLogFilterExportAndClear() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(_ minute: Double, _ agent: String, _ tool: String, _ origin: String?, _ outcome: String, _ detail: String? = nil) -> AgentAuditEntry {
            AgentAuditEntry(id: nil, profileID: UUID(), sessionID: AgentSessionID(rawValue: "s-\(agent)"), agent: agent,
                            at: base.addingTimeInterval(minute * 60), tool: AgentTool(rawValue: tool) ?? .read, origin: origin,
                            action: detail ?? "", decision: outcome, grantScope: nil)
        }
        let source = FakeGrantsSource(audit: [
            entry(1, "claude", "read", "https://a.example", "ok"),
            entry(2, "codex", "navigate", "https://b.example", "ok"),
            entry(3, "claude", "type", "https://a.example", "ok", "typed 12 chars (text)"),
            entry(4, "codex", "click", "https://b.example", "denied", "=HYPERLINK(\"http://evil.example\")"),
            entry(5, "claude", "fill", "https://a.example", "ok", "typed 8 chars, a \"quoted\", cell"),
        ])
        source.install()
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let loaded = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.auditRow.4", in: window) }
        XCTAssertTrue(loaded)
        // Newest first; typed text never appears, only its length.
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.auditRow.0", in: window)).contains("claude · fill"))
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.auditRow.4", in: window)).contains("claude · read"))
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.auditRow.2", in: window)).contains("typed 12 chars (text)"))
        XCTAssertFalse(isShown("aere.settings.agents.auditEmpty", in: window))

        // Filter by agent.
        XCTAssertEqual(Set(pickerItems("aere.settings.agents.auditFilter", in: window)),
                       ["aere.settings.agents.auditFilter.all", "aere.settings.agents.auditFilter.agent.claude",
                        "aere.settings.agents.auditFilter.agent.codex"])
        try choose("aere.settings.agents.auditFilter.agent.codex", inPicker: "aere.settings.agents.auditFilter", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.auditRow.1", in: window))
        XCTAssertFalse(isShown("aere.settings.agents.auditRow.2", in: window))
        XCTAssertTrue(try XCTUnwrap(agentText("aere.settings.agents.auditRow.0", in: window)).contains("codex · click"))

        // Export through the hook: the whole log as JSON Lines (from the store), then the filtered view as CSV.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-audit-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var asked: [String] = []
        AgentSettingsHooks.exportDestination = { name in asked.append(name); return folder.appendingPathComponent(name) }
        press("aere.settings.agents.auditExportJSON", in: window)
        let jsonURL = folder.appendingPathComponent("aere-agent-audit.jsonl")
        let written = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: jsonURL.path) }
        XCTAssertTrue(written)
        XCTAssertEqual(source.exports, 1)
        let lines0 = try String(contentsOf: jsonURL, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines0.count, 5, "JSON Lines: one entry per line, the whole log (not the filtered view)")
        let objects = try lines0.map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        XCTAssertEqual(Set(objects.compactMap { $0["agent"] as? String }), ["claude", "codex"])
        XCTAssertEqual(objects.first { $0["tool"] as? String == "navigate" }?["origin"] as? String, "https://b.example")
        XCTAssertTrue(try XCTUnwrap(agentValue("aere.settings.agents.auditExportStatus", in: window)).contains("aere-agent-audit.jsonl"))
        try choose("aere.settings.agents.auditFilter.all", inPicker: "aere.settings.agents.auditFilter", in: window)
        press("aere.settings.agents.auditExportCSV", in: window)
        let csv = try String(contentsOf: folder.appendingPathComponent("aere-agent-audit.csv"), encoding: .utf8)
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.first, "time,agent,session,tool,origin,outcome,detail")
        XCTAssertEqual(lines.count, 6)
        XCTAssertTrue(csv.contains("'=HYPERLINK"), "A formula in a cell is made harmless")
        XCTAssertFalse(csv.contains(",=HYPERLINK"))
        XCTAssertTrue(csv.contains("\"typed 8 chars, a \"\"quoted\"\", cell\""), "Commas and quotes are escaped")
        XCTAssertEqual(asked, ["aere-agent-audit.jsonl", "aere-agent-audit.csv"])
        XCTAssertEqual(AgentAuditExport.cell("plain"), "plain")
        XCTAssertEqual(AgentAuditExport.cell("-1"), "'-1")

        // Clear takes two presses.
        press("aere.settings.agents.auditClear", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.auditClear", in: window), "armed")
        XCTAssertEqual(source.cleared, 0)
        press("aere.settings.agents.auditClear", in: window)
        let cleared = await waitUntil(timeout: 5) { source.cleared == 1 }
        XCTAssertTrue(cleared)
        XCTAssertEqual(source.clearedSince.count, 1)
        XCTAssertNil(source.clearedSince[0] ?? nil, "Clear all: the whole log, not from a date")
        let empty = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.auditEmpty", in: window) }
        XCTAssertTrue(empty)
        XCTAssertFalse(isShown("aere.settings.agents.auditRow.0", in: window))
    }

    // MARK: Onboarding row

    /// The onboarding row: off by default, a note that says what it does, and Agents on only on finishing with the toggle
    /// on (Settings doesn't open since 2026-12-12).
    ///
    /// Guards: #1511.
    func testOnboardingRowBehaviour() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        func host(_ row: AgentsOnboardingRow) -> NSWindow {
            let height = row.height(forWidth: 420)
            row.view.frame = NSRect(x: 0, y: 0, width: 420, height: height)
            let window = NSWindow(contentRect: row.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = row.view
            window.orderBack(nil)
            row.view.layoutSubtreeIfNeeded()
            uiWindows.append(window)
            return window
        }
        let row = AgentsOnboardingRow.makeRow()
        let window = host(row)
        XCTAssertGreaterThan(row.height(forWidth: 420), 40)
        XCTAssertFalse(row.isOn, "Off by default")
        XCTAssertEqual(row.toggle.accessibilityLabel(), "Use your coding agents in Aere")
        XCTAssertNotNil(driver.findView(identifier: "aere.onboarding.agentsToggle", in: window))
        let note = try XCTUnwrap(agentText("aere.onboarding.agentsNote", in: window))
        XCTAssertTrue(note.contains("finds the agents on this Mac"), note)
        XCTAssertTrue(note.contains("only get the sites you allow"), note)
        XCTAssertEqual(agentValue("aere.onboarding.agentsToggle", in: window), "off")

        // Finished with the toggle off, or skipped with it on: nothing happens.
        row.onboardingDidFinish(completed: true)
        XCTAssertFalse(AereSettings.shared.agentsEnabled)
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "No Settings window")
        press("aere.onboarding.agentsToggle", in: window)
        XCTAssertTrue(row.isOn)
        XCTAssertEqual(agentValue("aere.onboarding.agentsToggle", in: window), "on")
        row.onboardingDidFinish(completed: false)
        XCTAssertFalse(AereSettings.shared.agentsEnabled, "Skipping onboarding turns nothing on")
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "No Settings window")
        XCTAssertNotEqual(AereSettings.shared.selectedSettingsTab, "agents")
        // Finished with it on: Agents on. (2026-12-12) Settings doesn't open: the tour's agents step connected them.
        row.onboardingDidFinish(completed: true)
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
        XCTAssertNotEqual(AereSettings.shared.selectedSettingsTab, "agents")
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "No Settings window")
        // Nothing else was switched on by it.
        XCTAssertFalse(AereSettings.shared.agentsUseSignedInSessions)
    }
}
