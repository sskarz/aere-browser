@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// (M18b, stream monitor-user-like) End to end, as a user sees it: the built `aere` helper (MCP and the command line)
/// → the app's socket → real sessions, real safety and the real grant card → the REAL driver (`AgentDriver.shared`) on a
/// fixture page whose live web view sits in the monitor's lens (`AgentMonitorController.enabledUnderTests`), with the
/// attention marks, the tab-row dot, the Dock badge and the notification (recording seam, Aere "not in front") following.
/// Nothing here feeds `AgentMonitorCenter` by hand except the incognito guard. Helpers are prefixed `e2e`.
/// Snapshots: `agent-monitor-e2e-<state>.png` in the slot's snapshot folder.
extension AgentMonitorE2ETests {
    // MARK: Rig

    /// One test's bridge state (helpers started, the temp HOME they run in), torn down by the rig's teardown block.
    @MainActor
    final class E2EBridge {
        let home: URL
        var helpers: [BridgeHelperProcess] = []
        var recorder = AgentMonitorStateRecorder()
        /// (#1660) Connect keys by agent name (remembered as "Always"); "cli" is the command line's.
        var keys: [String: String] = [:]
        init(home: URL) { self.home = home }
    }

    var e2eSocketPath: String { AereAppController.shared.launchOptions.agentSocketPath }
    var e2ePageURL: String { fixtureURL(AgentMonitorE2EPages.page).absoluteString }


    /// Pages, the REAL driver, Agents on (the socket appears), a stored act grant on the primary fixture origin, the
    /// clients remembered as "Always", the monitor on under the test host, Aere "not in front", the grant card with its
    /// real 0.5 s guard. Everything is put back by a teardown block.
    func e2eRig(removalDelays: Bool = true) async throws -> E2EBridge {
        AgentMonitorE2EPages.register(on: fixtureServer)
        AgentBridgeFeature.resetForTests()
        XCTAssertTrue(AgentServices.shared.driver is AgentDriver,
                      "the real driver is installed: \(String(describing: AgentServices.shared.driver))")
        let home = URL(fileURLWithPath: "/tmp/aere-mon-e2e-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let bridge = E2EBridge(home: home)
        addTeardownBlock { @MainActor in
            bridge.recorder.stop()
            for helper in bridge.helpers { helper.terminateIfRunning() }
            AereSettings.shared.defaults.removeObject(forKey: AgentBridgeConsent.allowedClientsKey)
            AereSettings.shared.defaults.removeObject(forKey: AgentClientTokens.storeKey)
            AereSettings.shared.setAgentsEnabled(false)
            AgentBridgeFeature.resetForTests()
            AgentDriver.shared.resetForTests()
            AgentConsentCardView.answerGuardDelay = 0.5
            AgentGrantCardView.answerGuardDelay = 0.5
            AgentMonitorController.enabledUnderTests = false
            AgentMonitorController.pressGuardSeconds = 0.5
            AgentMonitorController.expandHandler = AgentMonitorController.bringAgentTabInFront
            AgentAttentionMarksView.animatesUnderTests = false
            AereSettings.shared.setAgentsShowMonitor(true)
            AereSettings.shared.setAlwaysReduceMotion(false)
            try? FileManager.default.removeItem(at: home)
        }
        AgentMonitorController.enabledUnderTests = true
        AgentAttentionSignals.isAppActive = { false }
        if removalDelays {
            AgentAttentionModel.doneRemovalDelay = 2
            AgentAttentionModel.failedRemovalDelay = 2
        }
        AgentConsentCardView.answerGuardDelay = 0.05
        AgentGrantCardView.answerGuardDelay = 0.5
        // Each agent has its own Connect key, remembered as "Always" (#1660).
        var allowed = AgentBridgeConsent.shared.allowedClients
        for (key, name, via) in [("Claude Code", "Claude Code", "mcp"), ("Codex", "Codex", "mcp"),
                                 ("cli", "Aere Browser Dev (aere command line)", "cli")] {
            let token = AgentClientTokens.newToken()
            let entry = AgentClientTokens.shared.register(token: token, name: name, target: "e2e-\(key)", via: via)
            bridge.keys[key] = token
            allowed[entry.clientID] = name
        }
        AereSettings.shared.defaults.set(allowed, forKey: AgentBridgeConsent.allowedClientsKey)
        AereSettings.shared.setAgentsEnabled(true)
        let up = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: self.e2eSocketPath) }
        XCTAssertTrue(up, "the socket appears (\(AgentBridgeFeature.lastStartError ?? "no error"))")
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let profile = try AgentProfile.ensure(in: workspace).profile.id
        let editor = try XCTUnwrap(AgentServices.shared.grantEditor, "safety fills the grant editor")
        try await editor.setStoredGrant(AgentStoredGrant(profileID: profile, origin: originA, level: .act, createdAt: Date(),
                                                         expiresAt: nil))
        // Nothing of the monitor exists before the first call.
        XCTAssertNil(monitor.panel, "no panel before a task")
        XCTAssertEqual(monitor.observerCount, 1, "only the center's observer")
        XCTAssertFalse(AgentMonitorCenter.shared.hasEntries)
        return bridge
    }

    func e2eEnvironment(_ bridge: E2EBridge) -> [String: String] {
        let launcher = bridge.home.appendingPathComponent("fake-launcher.sh")
        if !FileManager.default.fileExists(atPath: launcher.path) {
            try? "#!/bin/sh\nexit 0\n".write(to: launcher, atomically: true, encoding: .utf8)
            chmod(launcher.path, 0o755)
        }
        return ["HOME": bridge.home.path, "PATH": "/usr/bin:/bin", "AERE_SOCKET": e2eSocketPath,
                "AERE_HELPER_LAUNCHER": launcher.path, "AERE_HELPER_CONNECT_TIMEOUT": "5"]
    }

    func e2eHelper(_ bridge: E2EBridge, _ arguments: [String], key: String? = nil) throws -> BridgeHelperProcess {
        let url = AgentBridgePeerRule.embeddedHelperURL
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: url.path), "the helper is embedded")
        var environment = e2eEnvironment(bridge)
        environment[AgentClientTokens.environmentName] = bridge.keys[key ?? "cli"]
        let helper = BridgeHelperProcess(helper: url, arguments: arguments, environment: environment,
                                         directory: bridge.home)
        try helper.start()
        bridge.helpers.append(helper)
        return helper
    }

    /// `aere mcp` as `name` (remembered as "Always": no consent card), initialized.
    func e2eMCP(_ bridge: E2EBridge, name: String = "Claude Code") async throws -> BridgeMCPClient {
        let client = BridgeMCPClient(helper: try e2eHelper(bridge, ["mcp"], key: name))
        let reply = await client.initialize(name: name)
        XCTAssertNotNil(reply?["result"], "initialize answered: \(String(describing: reply))")
        return client
    }

    /// `aere <arguments>` to the end.
    func e2eCLI(_ bridge: E2EBridge, _ arguments: [String], timeout: TimeInterval = 60) async throws
        -> (stdout: String, stderr: String, code: Int32?) {
        let helper = try e2eHelper(bridge, arguments)
        helper.closeInput()
        _ = await waitUntil(timeout: timeout) { helper.exitCode != nil }
        try await Task.sleep(for: .milliseconds(80))
        return (helper.stdoutText, helper.stderrText, helper.exitCode)
    }

    /// A tool call that must answer (no JSON-RPC error, no timeout) and must not be a tool error.
    @discardableResult
    func e2eCall(_ client: BridgeMCPClient, _ tool: String, _ arguments: [String: Any] = [:],
                 file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        let result = await client.call(tool, arguments)
        let value = try XCTUnwrap(result, "\(tool) answered", file: file, line: line)
        XCTAssertFalse(value.isToolError, "\(tool): \(value.resultText)", file: file, line: line)
        return value.resultText
    }

    func e2eSession(_ name: String) -> AgentSession? {
        AgentSessionManager.shared.sessions.values.first { $0.agent.displayName == name }
    }

    /// The ref on the line `<ref> <role> "<name>"` of a snapshot.
    func e2eRef(_ role: String, _ name: String, in text: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = try! NSRegularExpression(pattern: #"(?m)^(?!- )[ +]*([a-z]+\d+) "# + role + #" ""# + escaped + #"""#)
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    func e2ePage(_ tab: WebKitTab, _ js: String) async throws -> Any? {
        let web = try XCTUnwrap(tab.webView)
        return try await evaluateJavaScript(js, in: web)
    }

    func e2eCounter(_ tab: WebKitTab, _ key: String) async throws -> Int {
        (try await monitorViewCounters(tab))[key] ?? -1
    }

    /// The tab is in the lens (the page the agent acts on is the one the monitor shows).
    func e2eWaitForLens(_ tab: WebKitTab, timeout: TimeInterval = 5) async -> Bool {
        await waitUntil(timeout: timeout) {
            guard let web = tab.webView else { return false }
            return self.monitor.lentWebView === web && web.superview === self.monitor.lensView && web.window is AgentMonitorPanel
        }
    }

    func e2eCaption(_ panel: AgentMonitorPanel) -> String { panel.card.captionLabel.stringValue }

    func e2eFace(_ panel: AgentMonitorPanel) -> String? {
        let face = panel.card.viewport.faceLabel
        return face.isHidden ? nil : face.stringValue
    }

    /// The identifiers of the attention marks visible over the card (or the pill when folded).
    func e2eVisibleMarks(_ panel: AgentMonitorPanel, folded: Bool = false) -> Set<String> {
        let overlay: NSView = folded ? panel.pillOverlay : panel.cardOverlay
        var ids = Set<String>()
        func walk(_ view: NSView) {
            if !view.isHidden, let id = view.identifier?.rawValue, id.hasPrefix("aere.agentAttention.") { ids.insert(id) }
            view.subviews.filter { !$0.isHidden }.forEach(walk)
        }
        if !overlay.isHidden { overlay.subviews.filter { !$0.isHidden }.forEach(walk) }
        return ids
    }

    func e2eMark(_ panel: AgentMonitorPanel, _ id: String, folded: Bool = false) -> NSView? {
        let overlay: NSView = folded ? panel.pillOverlay : panel.cardOverlay
        var found: NSView?
        func walk(_ view: NSView) {
            if found == nil, !view.isHidden, view.identifier?.rawValue == id { found = view; return }
            view.subviews.forEach(walk)
        }
        walk(overlay)
        return found
    }

    /// The monitor is never key or main and never activates Aere.
    func e2eAssertNeverFocused(_ panel: AgentMonitorPanel?, wasActive: Bool, file: StaticString = #filePath, line: UInt = #line) {
        guard let panel else { return }
        XCTAssertFalse(panel.isKeyWindow, "the monitor is never key", file: file, line: line)
        XCTAssertFalse(panel.isMainWindow, "the monitor is never main", file: file, line: line)
        XCTAssertFalse(panel.canBecomeKey || panel.canBecomeMain, file: file, line: line)
        XCTAssertFalse(NSApp.keyWindow === panel, file: file, line: line)
        XCTAssertEqual(NSApp.isActive, wasActive, "the monitor never activates Aere", file: file, line: line)
    }

    func e2eSnapshot(_ panel: AgentMonitorPanel, _ state: String) async {
        await saveComposedSnapshot(window: panel, "agent-monitor-e2e-\(state)")
    }

    /// The lens's page as a person sees it: the pixel at a fraction of the page (composed with the web view's own snapshot).
    func e2eLensPixel(_ panel: AgentMonitorPanel, fx: CGFloat, fy: CGFloat) async throws -> NSColor? {
        let lens = try XCTUnwrap(monitor.lensView)
        let size = lens.bounds.size
        let (bitmap, root) = try await monitorViewComposedBitmap(panel)
        return monitorViewPixel(bitmap, root, at: NSPoint(x: size.width * fx, y: size.height * fy), from: lens)
    }

    /// The agent window (the background window agent tabs live in).
    func e2eAgentWindow() throws -> NSWindow {
        try XCTUnwrap(AgentSessionManager.shared.windows.controllers.first?.window, "the agent window exists")
    }

    // MARK: 1. MCP: appear, lens, the real driver's actions through the lens, view-only, done

    /// Nothing before the first call; the first `navigate` brings the monitor with the live page in its lens (pixels
    /// match the page); the caption follows each step; the REAL driver's click (cursor drawn at the element's mapped point
    /// in the monitor), type, key, scroll and screenshot all work while the page sits in the panel, not the agent window;
    /// a person's click on the monitor's page never reaches the page; the client closing its session shows the tick,
    /// then the monitor goes and the page is back in its pane. The monitor is never key / main / active.
    func testEndToEndMCPSessionDrivesThePageInTheLens() async throws {
        let bridge = try await e2eRig()
        let wasActive = NSApp.isActive
        let client = try await e2eMCP(bridge)
        XCTAssertNil(monitor.panel, "connecting shows nothing: the monitor comes with the first call")
        XCTAssertFalse(AgentMonitorCenter.shared.hasEntries)

        // navigate: the monitor appears with the live page.
        let navigated = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        XCTAssertTrue(navigated.hasPrefix("ok navigate"), navigated)
        let session = try XCTUnwrap(e2eSession("Claude Code"), "the MCP session")
        let tab = try XCTUnwrap(session.liveTabs.last)
        let panel = try await monitorViewPanel()
        let lent = await e2eWaitForLens(tab)
        XCTAssertTrue(lent, "the agent tab's live web view is in the lens")
        XCTAssertEqual(e2eCaption(panel), "Opening 127.0.0.1")
        XCTAssertEqual(panel.card.nameLabel.stringValue, "Claude Code")
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.state, .working)
        XCTAssertTrue(e2eVisibleMarks(panel).contains("aere.agentAttention.mark"), "working: the window mark")
        e2eAssertNeverFocused(panel, wasActive: wasActive)
        let loadToken = try await e2ePage(tab, "document.getElementById('load-token').textContent") as? String
        let lentSize = try XCTUnwrap(tab.webView?.frame.size)
        let left = try await e2eLensPixel(panel, fx: 0.25, fy: 0.85)
        let right = try await e2eLensPixel(panel, fx: 0.75, fy: 0.85)
        XCTAssertTrue(AgentMonitorFixtures.isClose(left, to: AgentMonitorFixtures.red), "lens left is the page's red: \(String(describing: left))")
        XCTAssertTrue(AgentMonitorFixtures.isClose(right, to: AgentMonitorFixtures.blue), "lens right is the page's blue: \(String(describing: right))")
        await e2eSnapshot(panel, "working")

        // read: the caption follows; refs from the real snapshot.
        let read = try await e2eCall(client, "read")
        XCTAssertEqual(e2eCaption(panel), "Reading the page")
        let go = try XCTUnwrap(e2eRef("button", "Go", in: read), read)
        let name = try XCTUnwrap(e2eRef("textbox", "Name", in: read), read)
        _ = await e2eWaitForLens(tab)

        // click: the REAL driver's click lands on the button while the page is in the panel; the agent cursor shows in
        // the monitor at the element's mapped point.
        var cursorTips: [CGPoint] = []
        var cursorPoints: [CGPoint] = []
        let cursorObserver = NotificationCenter.default.addObserver(forName: AgentMonitorCenter.cursorNotification, object: nil,
                                                                    queue: .main) { note in
            let point = (note.userInfo?["point"] as? NSValue)?.pointValue
            MainActor.assumeIsolated {
                if let point { cursorPoints.append(point) }
                if let tip = AgentMonitorController.shared.visibleCursor?.tip { cursorTips.append(tip) }
            }
        }
        defer { NotificationCenter.default.removeObserver(cursorObserver) }
        let inLensBeforeClick = tab.webView?.window is AgentMonitorPanel
        XCTAssertTrue(inLensBeforeClick, "the page sits in the monitor when the agent clicks")
        let goCenter = try await e2ePage(tab, "(() => { const r = document.getElementById('go').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()") as? [Double]
        let downBefore = try await e2eCounter(tab, "down")
        let clicked = try await e2eCall(client, "click", ["ref": go])
        XCTAssertTrue(clicked.hasPrefix("ok click \(go)"), clicked)
        XCTAssertTrue(clicked.contains("Clicked 1"), "the diff shows the page's change: \(clicked)")
        let goCount = try await e2eCounter(tab, "go")
        let downAfter = try await e2eCounter(tab, "down")
        XCTAssertEqual(goCount, 1, "the button's own click handler ran once")
        XCTAssertEqual(downAfter, downBefore + 1)
        XCTAssertTrue(e2eCaption(panel).hasPrefix("Clicking"), e2eCaption(panel))
        XCTAssertEqual(e2eCaption(panel), "Clicking “Go”")
        let center = try XCTUnwrap(goCenter)
        let reported = try XCTUnwrap(cursorPoints.last, "the driver showed its cursor")
        XCTAssertEqual(reported.x, center[0], accuracy: 2, "cursor at the button (page x)")
        XCTAssertEqual(reported.y, center[1], accuracy: 2, "cursor at the button (page y)")
        let tip = try XCTUnwrap(cursorTips.last, "the monitor drew the agent cursor")
        let lens = try XCTUnwrap(monitor.lensView)
        let scale = lens.frame.width / max(lens.bounds.width, 1)
        XCTAssertEqual(tip.x, lens.frame.minX + center[0] * scale, accuracy: 1.5, "cursor tip at the mapped x")
        XCTAssertEqual(tip.y, lens.frame.minY + center[1] * scale, accuracy: 1.5, "cursor tip at the mapped y")
        if monitor.visibleCursor != nil { await e2eSnapshot(panel, "cursor") }

        // type + key: real key events into the page while it sits in the panel.
        _ = await e2eWaitForLens(tab)
        let typed = try await e2eCall(client, "type", ["ref": name, "text": "Ada"])
        XCTAssertTrue(typed.hasPrefix("ok type \(name)"), typed)
        XCTAssertEqual(e2eCaption(panel), "Typing into a field")
        XCTAssertFalse(e2eCaption(panel).contains("Ada"), "typed text never reaches the caption")
        let nameValue = try await e2ePage(tab, "document.getElementById('name').value") as? String
        XCTAssertEqual(nameValue, "Ada")
        _ = await e2eWaitForLens(tab)
        let keysBefore = try await e2eCounter(tab, "key")
        let key = try await e2eCall(client, "key", ["key": "Backspace"])
        XCTAssertTrue(key.hasPrefix("ok key"), key)
        let nameAfterKey = try await e2ePage(tab, "document.getElementById('name').value") as? String
        let keysAfter = try await e2eCounter(tab, "key")
        XCTAssertEqual(nameAfterKey, "Ad")
        XCTAssertGreaterThan(keysAfter, keysBefore)

        // scroll.
        _ = await e2eWaitForLens(tab)
        let scrolled = try await e2eCall(client, "scroll", ["direction": "down"])
        XCTAssertTrue(scrolled.hasPrefix("ok scroll"), scrolled)
        let scrollY = try await e2ePage(tab, "window.scrollY") as? Double ?? 0
        XCTAssertGreaterThan(scrollY, 0, "the page scrolled")

        // screenshot: a real picture of the page (red left, blue right) taken while it sits in the panel.
        _ = await e2eWaitForLens(tab)
        XCTAssertTrue(tab.webView?.window is AgentMonitorPanel)
        let shotReply = await client.call("screenshot")
        let shotResult = try XCTUnwrap(shotReply, "screenshot answered")
        XCTAssertFalse(shotResult.isToolError, shotResult.resultText)
        XCTAssertEqual(e2eCaption(panel), "Looking at the page")
        let uri = try XCTUnwrap(shotResult.blocks(ofType: "resource_link").first?["uri"] as? String, shotResult.resultText)
        let resource = await client.request("resources/read", ["uri": uri])
        let contents = ((resource?["result"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []
        let png = try XCTUnwrap((contents.first?["blob"] as? String).flatMap { Data(base64Encoded: $0) }, "a PNG blob")
        let shot = try XCTUnwrap(NSBitmapImageRep(data: png), "the PNG decodes")
        XCTAssertGreaterThan(shot.pixelsWide, 100)
        let shotLeft = driver.srgbColor(in: shot, x: shot.pixelsWide / 4, y: shot.pixelsHigh * 9 / 10)
        let shotRight = driver.srgbColor(in: shot, x: shot.pixelsWide * 3 / 4, y: shot.pixelsHigh * 9 / 10)
        XCTAssertTrue(AgentMonitorFixtures.isClose(shotLeft, to: AgentMonitorFixtures.red), "screenshot left: \(String(describing: shotLeft))")
        XCTAssertTrue(AgentMonitorFixtures.isClose(shotRight, to: AgentMonitorFixtures.blue), "screenshot right: \(String(describing: shotRight))")
        let shotAspect = Double(shot.pixelsWide) / Double(shot.pixelsHigh)
        let pageSize = try XCTUnwrap(tab.webView?.frame.size)
        XCTAssertEqual(shotAspect, Double(pageSize.width / pageSize.height), accuracy: 0.05,
                       "the whole page at its own size (the lens's scaling never reaches the picture)")

        // A person's click, scroll and key over the monitor's page never reach the page; the agent's did.
        _ = await e2eWaitForLens(tab)
        await monitorViewWaitForPresses(panel)
        let viewport = try monitorViewButton("aere.agentMonitor.viewport", in: panel)
        let before = try await monitorViewCounters(tab)
        let swallowed = panel.swallowedPageEvents
        let center2 = viewport.convert(NSPoint(x: viewport.bounds.midX, y: viewport.bounds.midY), to: nil)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            if let press = NSEvent.mouseEvent(with: type, location: center2, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.windowNumber, context: nil, eventNumber: 3, clickCount: 1, pressure: 1) {
                panel.sendEvent(press)
            }
        }
        if let keyEvent = NSEvent.keyEvent(with: .keyDown, location: center2, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil, characters: "x",
                                           charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7) {
            panel.sendEvent(keyEvent)
        }
        try await Task.sleep(for: .milliseconds(300))
        let after = try await monitorViewCounters(tab)
        XCTAssertEqual(after["down"], before["down"], "a person's press on the monitor never reaches the page")
        XCTAssertEqual(after["click"], before["click"])
        XCTAssertEqual(after["key"], before["key"], "a key over the monitor never reaches the page")
        XCTAssertGreaterThan(panel.swallowedPageEvents, swallowed)
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.isPaused, false, "the monitor's page area takes nothing over")
        let tokenAfter = try await e2ePage(tab, "document.getElementById('load-token').textContent") as? String
        XCTAssertEqual(tokenAfter, loadToken, "never reloaded while lent")
        e2eAssertNeverFocused(panel, wasActive: wasActive)

        // The client closes its session: the tick, then the monitor goes and the page is back in its pane.
        client.helper.closeInput()
        let done = await waitUntil(timeout: 10) { AgentMonitorCenter.shared.entry(for: session.id)?.state == .done }
        XCTAssertTrue(done, "the client closing its session is done: \(String(describing: AgentMonitorCenter.shared.entry(for: session.id)))")
        _ = await waitUntil(timeout: 2) { self.e2eVisibleMarks(panel).contains("aere.agentAttention.tick") }
        XCTAssertTrue(e2eVisibleMarks(panel).contains("aere.agentAttention.tick"), "the tick: \(e2eVisibleMarks(panel))")
        XCTAssertFalse(e2eVisibleMarks(panel).contains("aere.agentAttention.cross"))
        if let face = e2eFace(panel) { XCTAssertNotEqual(face, "Waiting for the page…", "a finished task's monitor doesn't say it waits") }
        await e2eSnapshot(panel, "done")
        let gone = await waitUntil(timeout: 6) { self.monitor.panel == nil }
        XCTAssertTrue(gone, "removed after the done delay")
        XCTAssertFalse(AgentMonitorCenter.shared.hasEntries)
        XCTAssertEqual(monitor.observerCount, 1, "zero cost again")
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
        let web = try XCTUnwrap(tab.webView)
        XCTAssertFalse(web.superview is AgentMonitorLensView)
        XCTAssertFalse(web.window is AgentMonitorPanel)
        // (#1632) The page was lent at the size its pane gives it: back in the pane, it is not laid out again.
        _ = await waitUntil(timeout: 3) { web.superview is TabPaneView }
        XCTAssertTrue(web.superview is TabPaneView, "back in the agent window's pane: \(String(describing: web.superview))")
        XCTAssertEqual(web.frame.size, lentSize, "the pane's size is the size the lens showed")
        XCTAssertEqual(bridge.recorder.sequence(session.id), ["working", "done"])
        XCTAssertTrue(bridge.recorder.lensShownWhileWorking.contains(session.id))
    }

    // MARK: 2. MCP: needs you (grant, handoff, password field), Take over, Stop

    /// A cross-origin navigate meets the real grant card: needs you (red circle, note "Needs you: allow localhost?",
    /// caret) over the monitor, red dot on the agent tab's row, badge "1", a notification (Aere not in front); a real
    /// click on the card after its guard → working, badge and notification gone. `handoff` → needs you; a real click on
    /// the monitor's Take over pauses, calls the Expand entry point and puts the page back in its pane; the chip's Give
    /// back → working. A refused password field → needs you. A real click on Stop ends the task (entry gone, no tick).
    func testEndToEndNeedsYouTakeOverAndStopThroughTheMonitor() async throws {
        let bridge = try await e2eRig()
        let wasActive = NSApp.isActive
        let system = try recording
        var expanded: [AgentMonitorExpandRequest] = []
        AgentMonitorController.expandHandler = { expanded.append($0) }
        let client = try await e2eMCP(bridge)
        _ = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        let session = try XCTUnwrap(e2eSession("Claude Code"))
        let tab = try XCTUnwrap(session.liveTabs.last)
        let panel = try await monitorViewPanel()
        _ = await e2eWaitForLens(tab)
        XCTAssertNil(system.badge)
        XCTAssertTrue(rowDots().isEmpty)

        // Grant card.
        let other = fixtureURL(AgentMonitorE2EPages.other, secondary: true).absoluteString
        let pending = client.send("tools/call", ["name": "navigate", "arguments": ["url": other]])
        _ = try await waitForGrantCard()
        let host = AgentOrigin.display(originB)
        let need = try XCTUnwrap(needsYou(AgentMonitorCenter.shared.entry(for: session.id)), "needs you while the card is up")
        XCTAssertEqual(need.kind, .grant)
        XCTAssertEqual(need.note, "Needs you: allow \(host)?")
        _ = await waitUntil(timeout: 2) { self.e2eVisibleMarks(panel).contains("aere.agentAttention.circle") }
        let marks = e2eVisibleMarks(panel)
        XCTAssertTrue(marks.isSuperset(of: ["aere.agentAttention.circle", "aere.agentAttention.note", "aere.agentAttention.caret"]),
                      "red circle, note and caret over the monitor: \(marks)")
        XCTAssertFalse(marks.contains("aere.agentAttention.mark"), "no working mark while it needs you")
        // (#1631) The note sits under the header: the agent's name and Fold stay readable.
        let noteFrame = try XCTUnwrap(e2eMark(panel, "aere.agentAttention.note")).frame
        let nameFrame = panel.card.nameLabel.convert(panel.card.nameLabel.bounds, to: panel.cardOverlay)
        let foldFrame = panel.card.foldButton.convert(panel.card.foldButton.bounds, to: panel.cardOverlay)
        XCTAssertFalse(noteFrame.intersects(nameFrame), "the note card leaves the agent's name visible: \(noteFrame) \(nameFrame)")
        XCTAssertFalse(noteFrame.intersects(foldFrame), "the note card leaves Fold visible")
        XCTAssertEqual(e2eMark(panel, "aere.agentAttention.circle")?.accessibilityValue() as? String, need.note)
        XCTAssertEqual(e2eMark(panel, "aere.agentAttention.note")?.accessibilityValue() as? String, need.note)
        XCTAssertEqual(rowDots().count, 1, "the agent tab's row has the red dot")
        XCTAssertEqual(system.badge, "1")
        XCTAssertEqual(system.posted.last?.title, "Claude Code needs you")
        XCTAssertEqual(system.posted.last?.body, need.note)
        XCTAssertEqual(system.current.count, 1)
        XCTAssertEqual(monitor.shownSessionID, session.id)
        e2eAssertNeverFocused(panel, wasActive: wasActive)
        await e2eSnapshot(panel, "needs-you-grant")
        await saveComposedSnapshot(window: try e2eAgentWindow(), "agent-monitor-e2e-tab-row-dot")

        try await pressGrantCard("aere.agentGrant.read", afterGuard: 0.6)
        let answeredReply = await client.response(pending, timeout: 15)
        let answered = try XCTUnwrap(answeredReply?["result"] as? [String: Any])
        XCTAssertFalse(answered.isToolError, answered.resultText)
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.state, .working)
        XCTAssertNil(system.badge, "badge cleared")
        XCTAssertTrue(system.current.isEmpty, "notification removed")
        XCTAssertEqual(system.removals.count, 1)
        XCTAssertTrue(rowDots().isEmpty)
        _ = await waitUntil(timeout: 2) { !self.e2eVisibleMarks(panel).contains("aere.agentAttention.circle") }
        XCTAssertFalse(e2eVisibleMarks(panel).contains("aere.agentAttention.circle"))
        _ = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        _ = await e2eWaitForLens(tab)

        // Handoff → needs you; the monitor's Take over (a real click).
        let handoff = client.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: session.id))?.kind == .handoff }
        let handNeed = try XCTUnwrap(needsYou(AgentMonitorCenter.shared.entry(for: session.id)))
        XCTAssertEqual(handNeed.note, "Needs you: log in or solve the check")
        XCTAssertEqual(rowDots().count, 1)
        XCTAssertEqual(system.badge, "1")
        await e2eSnapshot(panel, "needs-you-handoff")
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.takeOver", in: panel), in: panel)
        _ = await waitUntil(timeout: 2) { !expanded.isEmpty }
        XCTAssertEqual(expanded, [AgentMonitorExpandRequest(sessionID: session.id, tabID: tab.id, fromTakeOver: true)],
                       "Take over goes through the one Expand entry point")
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.isPaused, true)
        let web = try XCTUnwrap(tab.webView)
        XCTAssertTrue(web.superview is TabPaneView, "the page is back in its pane: \(String(describing: web.superview))")
        XCTAssertFalse(web.window is AgentMonitorPanel)
        // (2026-12-12, owner) The person is looking at the agent's page: the monitor hides until they look elsewhere.
        XCTAssertTrue(monitor.isHiddenWhileViewed)
        XCTAssertFalse(panel.isVisible)
        let window = try e2eAgentWindow()
        _ = await waitUntil(timeout: 3) { !self.driver.findViews(identifier: "aere.agentGiveBack", in: window).isEmpty }
        XCTAssertTrue(driver.pressElement(identifier: "aere.agentGiveBack", in: window), "the chip's Give back")
        _ = await client.response(handoff, timeout: 10)
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.state, .working)
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.isPaused, false)
        XCTAssertNil(system.badge)
        monitor.endExpansionForTests()  // the agent window stopped being looked at
        let back = await e2eWaitForLens(tab)
        XCTAssertTrue(back, "the lens takes the page again after the expansion")

        // A refused password field → needs you.
        let read = try await e2eCall(client, "read")
        let secret = try XCTUnwrap(e2eRef("textbox", "Secret", in: read), read)
        let refusedReply = await client.call("type", ["ref": secret, "text": "hunter2"])
        let refused = try XCTUnwrap(refusedReply)
        XCTAssertTrue(refused.isToolError, refused.resultText)
        XCTAssertTrue(refused.resultText.hasPrefix("blocked:"), refused.resultText)
        let pwEvents = try await e2eCounter(tab, "pw")
        XCTAssertEqual(pwEvents, 0, "no key reached the password field")
        let fieldNeed = try XCTUnwrap(needsYou(AgentMonitorCenter.shared.entry(for: session.id)))
        XCTAssertEqual(fieldNeed.kind, .blockedField)
        _ = await waitUntil(timeout: 2) { self.e2eMark(panel, "aere.agentAttention.note") != nil }
        XCTAssertEqual(e2eMark(panel, "aere.agentAttention.note")?.accessibilityValue() as? String, fieldNeed.note)
        XCTAssertEqual(rowDots().count, 1)
        await e2eSnapshot(panel, "needs-you-field")
        _ = try await e2eCall(client, "read")
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.state, .working)

        // Stop (a real click): the task ends, the entry goes at once, no tick; nothing of the monitor is left.
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.stop", in: panel), in: panel)
        XCTAssertNil(AgentMonitorCenter.shared.entry(for: session.id), "Stop removes the entry at once")
        XCTAssertNil(monitor.panel, "no entry, no monitor")
        XCTAssertEqual(monitor.observerCount, 1)
        XCTAssertFalse(web.superview is AgentMonitorLensView)
        let afterStopReply = await client.call("read")
        let afterStop = try XCTUnwrap(afterStopReply)
        XCTAssertTrue(afterStop.isToolError, "the stopped tab refuses the agent: \(afterStop.resultText)")
        XCTAssertNil(AgentMonitorCenter.shared.entry(for: session.id), "a refused retry shows nothing")
        XCTAssertEqual(bridge.recorder.sequence(session.id),
                       ["working", "needsYou(grant)", "working", "needsYou(handoff)", "working", "needsYou(blockedField)", "working"])
        XCTAssertFalse(bridge.recorder.sequence(session.id).contains("done"), "Stop shows no tick")
        XCTAssertNil(system.badge)
        XCTAssertTrue(system.current.isEmpty)
        XCTAssertEqual(expanded.count, 1)
    }

    // MARK: 3. Command line

    /// `aere navigate` / `read` / `click` / `key`: the monitor shows the command line's session with the page in its lens
    /// and the real click lands; when the task goes idle it is done (tick), then the monitor goes.
    func testEndToEndCommandLineSessionShowsAndFinishes() async throws {
        let bridge = try await e2eRig()
        AgentAttentionModel.idleDoneDelay = 3
        let navigate = try await e2eCLI(bridge, ["navigate", e2ePageURL])
        XCTAssertEqual(navigate.code, 0, navigate.stderr)
        XCTAssertTrue(navigate.stdout.hasPrefix("ok navigate"), navigate.stdout)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions.values.first, "the command line's session")
        let tab = try XCTUnwrap(session.liveTabs.last)
        let panel = try await monitorViewPanel()
        let lent = await e2eWaitForLens(tab)
        XCTAssertTrue(lent)
        XCTAssertEqual(panel.card.nameLabel.stringValue, AgentAttentionCaption.singleLine(session.agent.displayName, limit: 40))
        let read = try await e2eCLI(bridge, ["read"])
        XCTAssertEqual(read.code, 0, read.stderr)
        let go = try XCTUnwrap(e2eRef("button", "Go", in: read.stdout), read.stdout)
        _ = await e2eWaitForLens(tab)
        XCTAssertTrue(tab.webView?.window is AgentMonitorPanel)
        let click = try await e2eCLI(bridge, ["click", go])
        XCTAssertEqual(click.code, 0, click.stderr)
        XCTAssertTrue(click.stdout.contains("Clicked 1"), click.stdout)
        let cliGo = try await e2eCounter(tab, "go")
        XCTAssertEqual(cliGo, 1)
        XCTAssertEqual(e2eCaption(panel), "Clicking “Go”")
        await e2eSnapshot(panel, "cli-working")
        let done = await waitUntil(timeout: 8) { AgentMonitorCenter.shared.entry(for: session.id)?.state == .done }
        XCTAssertTrue(done, "an idle command-line task is done")
        XCTAssertTrue(e2eVisibleMarks(panel).contains("aere.agentAttention.tick"))
        await e2eSnapshot(panel, "cli-done")
        let gone = await waitUntil(timeout: 6) { self.monitor.panel == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(bridge.recorder.sequence(session.id), ["working", "done"])
        XCTAssertFalse(tab.webView?.superview is AgentMonitorLensView)
    }

    // MARK: 4. Failure

    /// The connection ending in the middle of a call: × with the reason over the monitor, then it goes.
    func testEndToEndConnectionLostMidCallFails() async throws {
        let bridge = try await e2eRig()
        let client = try await e2eMCP(bridge)
        _ = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        let session = try XCTUnwrap(e2eSession("Claude Code"))
        let panel = try await monitorViewPanel()
        _ = client.send("tools/call", ["name": "wait", "arguments": ["wait": ["kind": "text", "value": "Never shown"], "timeout": 20]])
        _ = await waitUntil(timeout: 5) { self.e2eCaption(panel) != "Opening 127.0.0.1" }
        try await Task.sleep(for: .milliseconds(300))
        client.helper.terminateIfRunning()
        let failed = await waitUntil(timeout: 10) {
            if case .failed = AgentMonitorCenter.shared.entry(for: session.id)?.state { return true }
            return false
        }
        XCTAssertTrue(failed, "failed: \(String(describing: AgentMonitorCenter.shared.entry(for: session.id)))")
        guard case .failed(let reason)? = AgentMonitorCenter.shared.entry(for: session.id)?.state else { return }
        XCTAssertEqual(reason, "The connection ended mid-task.")
        _ = await waitUntil(timeout: 2) { self.e2eVisibleMarks(panel).contains("aere.agentAttention.cross") }
        XCTAssertEqual(e2eMark(panel, "aere.agentAttention.cross")?.accessibilityValue() as? String, reason)
        XCTAssertEqual(e2eMark(panel, "aere.agentAttention.reason")?.accessibilityValue() as? String, reason)
        XCTAssertFalse(e2eVisibleMarks(panel).contains("aere.agentAttention.tick"))
        // (#1630) The reason is on a card of its own, under the header.
        let reasonFrame = try XCTUnwrap(e2eMark(panel, "aere.agentAttention.reason")).frame
        let nameFrame = panel.card.nameLabel.convert(panel.card.nameLabel.bounds, to: panel.cardOverlay)
        XCTAssertFalse(reasonFrame.intersects(nameFrame))
        XCTAssertGreaterThanOrEqual(reasonFrame.height, 28, "a note card, not a bare line")
        await e2eSnapshot(panel, "failed")
        let gone = await waitUntil(timeout: 6) { self.monitor.panel == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(bridge.recorder.sequence(session.id), ["working", "failed"])
    }

    // MARK: 5. Two sessions, fold, the setting

    /// Two MCP sessions: thumbnails in start order, a real click on one switches the lens; folding to the pill keeps the
    /// marks (folded: circle, no note card); the Settings switch off mid-task hides the monitor while the row dot, badge
    /// and notification still work; on again, it comes back with the page in its lens.
    func testEndToEndTwoSessionsFoldAndTheSettingsSwitch() async throws {
        let bridge = try await e2eRig()
        let system = try recording
        let claude = try await e2eMCP(bridge, name: "Claude Code")
        _ = try await e2eCall(claude, "navigate", ["url": e2ePageURL])
        let codex = try await e2eMCP(bridge, name: "Codex")
        _ = try await e2eCall(codex, "navigate", ["url": e2ePageURL])
        let first = try XCTUnwrap(e2eSession("Claude Code"))
        let second = try XCTUnwrap(e2eSession("Codex"))
        let firstTab = try XCTUnwrap(first.liveTabs.last)
        let secondTab = try XCTUnwrap(second.liveTabs.last)
        let panel = try await monitorViewPanel()
        XCTAssertEqual(monitor.shownSessionID, second.id, "the newest is shown")
        _ = await e2eWaitForLens(secondTab)
        XCTAssertEqual(panel.card.thumbnails.filter { !$0.isHidden }.count, 2)
        let thumb0 = try monitorViewButton("aere.agentMonitor.thumbnail.0", in: panel)
        XCTAssertEqual(thumb0.accessibilityLabel(), "Claude Code")
        await e2eSnapshot(panel, "thumbnails")
        await monitorViewWaitForPresses(panel)
        monitorViewClick(thumb0, in: panel)
        XCTAssertEqual(monitor.shownSessionID, first.id, "a real click on the thumbnail switches the lens")
        let switched = await e2eWaitForLens(firstTab)
        XCTAssertTrue(switched)
        XCTAssertFalse(secondTab.webView?.superview is AgentMonitorLensView, "the other page went back")
        _ = try await e2eCall(claude, "read")
        XCTAssertTrue(firstTab.webView?.window is AgentMonitorPanel, "the shown session's page is still in the lens")

        // Fold to the pill (a real click), then the first session needs the user: the pill carries the folded marks.
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.fold", in: panel), in: panel)
        XCTAssertTrue(monitor.isFolded)
        XCTAssertFalse(panel.pill.isHidden)
        XCTAssertTrue(e2eVisibleMarks(panel, folded: true).contains("aere.agentAttention.mark"), "working mark on the pill")
        let handoff = claude.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: first.id)) != nil }
        let folded = e2eVisibleMarks(panel, folded: true)
        XCTAssertTrue(folded.contains("aere.agentAttention.circle"), "the pill's red circle: \(folded)")
        XCTAssertFalse(folded.contains("aere.agentAttention.note"), "no note card on the pill")
        XCTAssertEqual(e2eMark(panel, "aere.agentAttention.circle", folded: true)?.accessibilityValue() as? String,
                       "Needs you: log in or solve the check")
        await e2eSnapshot(panel, "pill-needs-you")
        await monitorViewWaitForPresses(panel)
        monitorViewClick(panel.pill, in: panel)
        XCTAssertFalse(monitor.isFolded)

        // The Settings switch off mid-task: no monitor; the dot, badge and notification still follow the sessions.
        AereSettings.shared.setAgentsShowMonitor(false)
        _ = await waitUntil(timeout: 3) { self.monitor.panel == nil }
        XCTAssertNil(monitor.panel)
        XCTAssertFalse(firstTab.webView?.superview is AgentMonitorLensView)
        XCTAssertEqual(rowDots().count, 1)
        XCTAssertEqual(system.badge, "1")
        let codexHandoff = codex.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: second.id)) != nil }
        XCTAssertEqual(system.badge, "2", "the badge counts with the monitor off")
        XCTAssertEqual(system.current.count, 2, "notifications with the monitor off")
        XCTAssertEqual(rowDots().count, 2)
        XCTAssertNil(monitor.panel)
        AereSettings.shared.setAgentsShowMonitor(true)
        let panelBack = try await monitorViewPanel()
        let lensBack = await waitUntil(timeout: 5) {
            [firstTab, secondTab].contains { tab in tab.webView.map { $0.superview === self.monitor.lensView } ?? false }
        }
        XCTAssertTrue(lensBack, "on again: the monitor is back with a page in its lens")
        await e2eSnapshot(panelBack, "setting-back")
        for (session, request, client) in [(first, handoff, claude), (second, codexHandoff, codex)] {
            if let id = session.liveTabs.last?.id { session.giveBack(id) }
            _ = await client.response(request, timeout: 10)
        }
        XCTAssertNil(system.badge)
        XCTAssertTrue(system.current.isEmpty)
    }

    // MARK: 6. Reduce Motion

    /// Reduce Motion: the same marks (circle, note, caret), drawn finished; no draw-in, no blink: two frames a blink
    /// apart are identical. With motion, the same marks and the caret blinks.
    func testEndToEndReduceMotionKeepsTheMarksStill() async throws {
        let bridge = try await e2eRig()
        AgentAttentionMarksView.animatesUnderTests = true
        AereSettings.shared.setAlwaysReduceMotion(true)
        XCTAssertTrue(AereTheme.reduceMotion)
        let client = try await e2eMCP(bridge)
        _ = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        let session = try XCTUnwrap(e2eSession("Claude Code"))
        let tab = try XCTUnwrap(session.liveTabs.last)
        let panel = try await monitorViewPanel()
        let overlay = try XCTUnwrap(panel.cardOverlay as? AgentAttentionMarksView)
        XCTAssertFalse(overlay.isBoiling, "no boil under Reduce Motion")
        let handoff = client.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: session.id)) != nil }
        let still = e2eVisibleMarks(panel)
        XCTAssertTrue(still.isSuperset(of: ["aere.agentAttention.circle", "aere.agentAttention.note", "aere.agentAttention.caret"]), "\(still)")
        XCTAssertFalse(overlay.isDrawingIn)
        XCTAssertFalse(overlay.isBlinking)
        XCTAssertEqual(overlay.drawProgress, 1, "drawn finished")
        let frameA = try XCTUnwrap(driver.captureBitmap(for: overlay))
        try await Task.sleep(for: .milliseconds(700))
        let frameB = try XCTUnwrap(driver.captureBitmap(for: overlay))
        XCTAssertEqual(frameA.tiffRepresentation, frameB.tiffRepresentation, "still frames a blink apart are identical")
        await e2eSnapshot(panel, "reduce-motion-needs-you")

        // Motion on: same marks, the caret blinks.
        session.giveBack(tab.id)
        _ = await client.response(handoff, timeout: 10)
        AereSettings.shared.setAlwaysReduceMotion(false)
        let again = client.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: session.id)) != nil }
        XCTAssertEqual(e2eVisibleMarks(panel), still, "the same marks with motion")
        let blinking = await waitUntil(timeout: 2) { overlay.isBlinking }
        XCTAssertTrue(blinking, "the caret blinks with motion")
        session.giveBack(tab.id)
        _ = await client.response(again, timeout: 10)
    }

    // MARK: 7. Incognito

    /// A private window's tab is never offered to an agent (the agent's `tabs` doesn't list it), and an entry naming one
    /// (the guard) is never shown: no monitor.
    func testEndToEndIncognitoNeverShows() async throws {
        let bridge = try await e2eRig()
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateTab = try XCTUnwrap(incognito.openTab(url: fixtureURL(AgentMonitorE2EPages.other)) as? WebKitTab)
        _ = await waitUntil(timeout: 8) { privateTab.state.title == "Monitor Other" }
        let client = try await e2eMCP(bridge)
        let tabs = try await e2eCall(client, "tabs")
        XCTAssertFalse(tabs.contains(privateTab.id.uuidString), tabs)
        XCTAssertFalse(tabs.contains("Monitor Other"), "the private tab is not offered: \(tabs)")
        // The `tabs` call starts a task: the monitor shows the session with no page yet, never the private tab.
        let panel = try await monitorViewPanel()
        XCTAssertNil(monitor.lentWebView)
        XCTAssertEqual(e2eFace(panel), "Starting…")
        XCTAssertFalse(privateTab.webView?.superview is AgentMonitorLensView)
        let session = try XCTUnwrap(e2eSession("Claude Code"))
        AgentMonitorCenter.shared.upsert(AgentMonitorEntry(sessionID: session.id, agentName: "Claude Code", colorHex: session.colorHex,
                                                           tabID: privateTab.id, caption: "Reading the page", state: .working,
                                                           isPaused: false, startedAt: Date()))
        XCTAssertTrue(monitor.displayEntries().isEmpty, "an incognito tab's entry is never listed")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(monitor.panel, "no monitor for a private window")
        XCTAssertFalse(privateTab.webView?.superview is AgentMonitorLensView)
        AgentMonitorCenter.shared.remove(session.id)
        XCTAssertEqual(monitor.observerCount, 1)
    }
    // MARK: 8. Ended while it needed you (#1640)

    /// The agent hands the tab over and then exits: the monitor stays "needs you" (circle, note, row dot, badge; the
    /// row's agent ring goes) past the done and idle timers; only when the person looks (a real click on Take over) is it
    /// done: tick, the dot and the row's slot gone, then the monitor.
    func testEndToEndEndedWhileNeedingYouWaitsForTheUser() async throws {
        let bridge = try await e2eRig()
        let system = try recording
        var expanded: [AgentMonitorExpandRequest] = []
        AgentMonitorController.expandHandler = { expanded.append($0) }
        let client = try await e2eMCP(bridge)
        _ = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        let session = try XCTUnwrap(e2eSession("Claude Code"))
        let tab = try XCTUnwrap(session.liveTabs.last)
        let panel = try await monitorViewPanel()
        // Short only from here on: opening the panel after the navigate must not run into "done". The read arms the idle timer
        // that the hand-over must stop.
        AgentAttentionModel.idleDoneDelay = 1
        _ = try await e2eCall(client, "read")
        _ = client.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: session.id))?.kind == .handoff }
        XCTAssertNotNil(needsYou(AgentMonitorCenter.shared.entry(for: session.id)))
        _ = await waitUntil(timeout: 3) { !self.finishRowDots(tab: tab.id).isEmpty }
        XCTAssertEqual(finishRowDots(tab: tab.id).count, 1, "needs you: the row has the red dot")
        XCTAssertFalse(finishRowRings().isEmpty, "and the agent ring")

        // The agent exits mid hand-over.
        client.helper.closeInput()
        client.helper.terminateIfRunning()
        _ = await waitUntil(timeout: 10) { session.isClosed }
        XCTAssertTrue(session.isClosed, "the session ended")
        XCTAssertNil(tab.state.agentControl, "the tab left agent control")
        _ = await waitUntil(timeout: 3) { self.finishRowRings().isEmpty }
        XCTAssertTrue(finishRowRings().isEmpty, "the ring goes with the agent's control")
        // Past every timer (done 2 s, idle 1 s): still needs you.
        try await Task.sleep(for: .seconds(3.5))
        let need = try XCTUnwrap(needsYou(AgentMonitorCenter.shared.entry(for: session.id)), "still needs you after the agent left")
        XCTAssertEqual(need.kind, .handoff)
        XCTAssertTrue(AgentAttentionModel.shared.isWaitingForLook(session.id))
        XCTAssertTrue(AgentAttentionModel.shared.isWaitingForLook(tab: tab.id))
        XCTAssertTrue(monitor.panel === panel)
        let marks = e2eVisibleMarks(panel)
        XCTAssertTrue(marks.isSuperset(of: ["aere.agentAttention.circle", "aere.agentAttention.note", "aere.agentAttention.caret"]), "\(marks)")
        XCTAssertFalse(marks.contains("aere.agentAttention.tick"))
        XCTAssertEqual(e2eMark(panel, "aere.agentAttention.note")?.accessibilityValue() as? String, need.note)
        // (#1641) The tab row keeps its red dot (its slot is kept through `AgentMarkingHooks.keepRowSlot`); the
        // monitor, the badge and the notification stay too.
        XCTAssertEqual(rowDots().count, 1, "the row keeps its red dot")
        let dots = finishRowDots(tab: tab.id)
        XCTAssertEqual(dots.count, 1, "it is the ended session's own tab row")
        XCTAssertEqual(dots.first?.accessibilityValue() as? String, "needs you")
        XCTAssertEqual(system.badge, "1", "the badge stays")
        await e2eSnapshot(panel, "ended-needs-you")
        if let window = AgentSessionManager.shared.windows.controllers.first?.window {
            await saveComposedSnapshot(window: window, "agent-monitor-finish-row-dot-ended")
        }

        // The person looks: a real click on Open (the session is gone: nothing to take over).
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.open", in: panel), in: panel)
        XCTAssertEqual(expanded.last, AgentMonitorExpandRequest(sessionID: session.id, tabID: tab.id, fromTakeOver: false))
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.state, .done, "looking makes it done")
        XCTAssertFalse(AgentAttentionModel.shared.isWaitingForLook(session.id))
        XCTAssertFalse(AgentAttentionModel.shared.isWaitingForLook(tab: tab.id))
        // The expanded tab is in front of the person, so the monitor hid; they look away and it shows the tick.
        monitor.endExpansionForTests()
        _ = await waitUntil(timeout: 2) { self.e2eVisibleMarks(panel).contains("aere.agentAttention.tick") }
        XCTAssertTrue(e2eVisibleMarks(panel).contains("aere.agentAttention.tick"))
        XCTAssertNil(system.badge, "badge cleared")
        _ = await waitUntil(timeout: 3) { self.finishRowDots(tab: tab.id).isEmpty && self.finishRowSlots().isEmpty }
        XCTAssertTrue(finishRowDots(tab: tab.id).isEmpty, "looked: the dot goes")
        XCTAssertTrue(finishRowSlots().isEmpty, "and the kept row slot with it")
        await e2eSnapshot(panel, "ended-looked-done")
        let gone = await waitUntil(timeout: 6) { self.monitor.panel == nil }
        XCTAssertTrue(gone, "then the normal fade")
        XCTAssertEqual(AgentAttentionModel.shared.timerCount, 0)
        XCTAssertEqual(bridge.recorder.sequence(session.id), ["working", "needsYou(handoff)", "done"])
    }

    /// The same, folded: unfolding the pill (a real click) is looking.
    func testEndToEndEndedWhileNeedingYouUnfoldIsLooking() async throws {
        let bridge = try await e2eRig()
        let client = try await e2eMCP(bridge)
        _ = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        let session = try XCTUnwrap(e2eSession("Claude Code"))
        let panel = try await monitorViewPanel()
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.fold", in: panel), in: panel)
        XCTAssertTrue(monitor.isFolded)
        // Short only from here on: opening the panel after the navigate must not run into "done". The read arms the idle timer
        // that the hand-over must stop.
        AgentAttentionModel.idleDoneDelay = 1
        _ = try await e2eCall(client, "read")
        _ = client.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: session.id)) != nil }
        client.helper.terminateIfRunning()
        _ = await waitUntil(timeout: 10) { session.isClosed }
        try await Task.sleep(for: .seconds(3.5))
        XCTAssertNotNil(needsYou(AgentMonitorCenter.shared.entry(for: session.id)), "folded: still needs you")
        XCTAssertTrue(e2eVisibleMarks(panel, folded: true).contains("aere.agentAttention.circle"))
        await e2eSnapshot(panel, "ended-needs-you-pill")
        await monitorViewWaitForPresses(panel)
        monitorViewClick(panel.pill, in: panel)
        XCTAssertFalse(monitor.isFolded)
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.state, .done, "unfolding is looking")
        let gone = await waitUntil(timeout: 6) { self.monitor.panel == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(bridge.recorder.sequence(session.id), ["working", "needsYou(handoff)", "done"])
    }
}
