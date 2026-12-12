@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) OPT-IN: the Agent pane with the owner's REAL Codex (`codex app-server`, model gpt-6-luna,
/// signed in with their own account), driven the way a person does: ⇧⌘A, a click on Codex, typed questions + Return.
/// Codex reaches Aere only through the chat's own MCP key (the built `aere` helper); grant cards are answered by real
/// clicks (Read; "Read and act" only on Wikipedia, for its search box). Read-only: no project folder, an empty temporary
/// working folder, no `CODEX_HOME`, nothing written to `~/.codex`; no sign-ins, no forms except Wikipedia's search box,
/// cookie banners never accepted. Prints one `PANE-REAL-UI` line per scenario.
///
///     TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 2 --wait --real-sites \
///       -only-testing:"Aere BrowserE2ETests/AgentPaneE2ETests/testRealPaneCodexFixture" \
///       -only-testing:"Aere BrowserE2ETests/AgentPaneE2ETests/testRealPaneCodexRealSites"
extension AgentPaneE2ETests {
    private static let realPageHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>Pane Real Fixture</title></head><body>
    <h1>Shipping notes</h1><p>The secret word for today is <b>PELICAN</b>.</p>
    <ul><li>Crates: 14</li><li>Pallets: 3</li></ul></body></html>
    """

    /// The pane's slots: the real launcher and keys, a Codex choice pinned to gpt-6-luna, every chat started as the
    /// real `codex app-server` in an empty temporary folder. Returns nil (skip) without the opt-in or the program.
    private func realCodexPaneSetup(scratch: AgentPaneScratch) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_AGENTS"] == "1",
                          "Real agents are opt-in: run with TEST_RUNNER_AERE_REAL_AGENTS=1.")
        guard let codex = RealAgentLocator.find("codex", overrideKey: "AERE_REAL_AGENTS_CODEX_PATH") else {
            throw XCTSkip("codex isn't installed")
        }
        fixtureServer.registerRoute("/pane/real") { _ in .html(Self.realPageHTML) }
        try await startAgentsForPane(scratch: scratch)
        AgentPaneLauncher.install()
        AgentGrantCardView.answerGuardDelay = 0.5  // real guard: the clicks below wait for it
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil,
                                 models: ["gpt-6-luna"]),
        ]
        let env = ["HOME": RealAgentLocator.realHome, "USER": NSUserName(), "LOGNAME": NSUserName(), "TERM": "dumb",
                   "LANG": "en_US.UTF-8",
                   "PATH": "\(URL(fileURLWithPath: codex).deletingLastPathComponent().path):/usr/bin:/bin:/usr/sbin:/sbin"]
        AgentPaneServices.testLaunchOverride = { _ in
            AgentChatLaunch(protocolKind: .codexAppServer, executable: URL(fileURLWithPath: codex), arguments: ["app-server"],
                            environment: env, workingDirectory: scratch.folder)
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneFeature.resetForTests()
                AgentPaneServices.resetForTests()
                AgentWatchMode.resetForTests()
            }
        }
    }

    /// Answers what the run asks, with real clicks: Aere's grant cards (Read; act only where `actHost` allows) and the
    /// pane's permission card (allow once for Aere's own tools, reject anything else). Counts what it answered.
    @MainActor
    private final class RealPaneAnswerer {
        var actHost: String?
        private(set) var grantsRead = 0, grantsAct = 0, grantsDenied = 0, permissionsAllowed = 0, permissionsRejected = 0
        private var task: Task<Void, Never>?

        func start(_ test: AgentPaneE2ETests, controller: BrowserWindowController) {
            task = Task { @MainActor [weak self, weak test] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let self, let test else { return }
                    self.step(test, controller: controller)
                }
            }
        }

        func stop() { task?.cancel() }

        private var cardSeenAt: [ObjectIdentifier: Date] = [:]

        /// True once a card has been up longer than its press guard (a click before that is ignored by design).
        private func settled(_ card: NSView) -> Bool {
            let id = ObjectIdentifier(card)
            let seen = cardSeenAt[id] ?? Date()
            cardSeenAt[id] = seen
            return Date().timeIntervalSince(seen) > 0.7
        }

        private func click(_ view: NSView, test: AgentPaneE2ETests) {
            guard let window = view.window else { return }
            window.layoutIfNeeded()
            test.driver.clickInWindow(at: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), in: window)
        }

        private func step(_ test: AgentPaneE2ETests, controller: BrowserWindowController) {
            if let card = AgentSafety.shared?.presenter.shownCard as? AgentGrantCardView, let window = card.window,
               settled(card) {
                let host = URL(string: card.question.origin)?.host ?? card.question.origin
                if let read = test.driver.findViews(identifier: "aere.agentGrant.allow", in: window).first {
                    click(read, test: test)
                    grantsRead += 1
                } else if let actHost, host == actHost || host.hasSuffix("." + actHost),
                          let act = test.driver.findViews(identifier: "aere.agentGrant.act", in: window).first {
                    click(act, test: test)
                    grantsAct += 1
                } else if let deny = test.driver.findViews(identifier: "aere.agentGrant.deny", in: window).first {
                    click(deny, test: test)
                    grantsDenied += 1
                }
            }
            if let pane = controller.agentPaneController.view, let card = pane.permissionCard,
               let request = controller.agentPaneController.chat?.pendingPermission, settled(card) {
                let text = (request.toolCall.title + " " + (request.toolCall.detail ?? "") + " " + request.toolCall.kind).lowercased()
                let aereTool = text.contains("aere") || text.contains("mcp")
                let wanted = aereTool ? "allow_once" : "reject_once"
                if let cardWindow = card.window,
                   let button = test.driver.findViews(identifier: "aere.agentPane.permission.\(wanted)", in: cardWindow).first {
                    click(button, test: test)
                    if aereTool { permissionsAllowed += 1 } else { permissionsRejected += 1 }
                }
            }
        }
    }

    /// Opens the pane by ⇧⌘A and starts Codex by a click. Skips when Codex isn't signed in.
    private func realOpenCodex(_ controller: BrowserWindowController, window: NSWindow) async throws {
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 5) { pane.chooserButtons.contains { $0.choice.kind == .codex } }
        paneClick(try paneFind("aere.agentPane.agent.codex", in: window), in: window)
        _ = await waitUntil(timeout: 60) {
            switch controller.agentPaneController.chat?.phase {
            case .ready?, .failed?: return true
            default: return false
            }
        }
        if case .failed = controller.agentPaneController.chat?.phase {
            let text = paneTranscriptText(controller)
            if text.lowercased().contains("sign") || text.lowercased().contains("log in") {
                throw XCTSkip("codex isn't signed in: \(text)")
            }
            XCTFail("Codex didn't start: \(text)")
        }
    }

    /// One scenario: type the question, wait for the turn, return (reply since the question, seconds, tool calls).
    private func realAsk(_ question: String, controller: BrowserWindowController, window: NSWindow,
                         timeout: TimeInterval = 240) async throws -> (reply: String, seconds: Double, tools: Int, ended: Bool) {
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let firstNew = chat.entries.count
        let started = Date()
        try await paneSend(question, controller: controller, window: window)
        let ended = await paneWaitTurn(controller, timeout: timeout)
        if !ended { chat.cancel(); _ = await paneWaitTurn(controller, timeout: 10) }
        let newEntries = chat.entries.dropFirst(firstNew)
        var reply = "", tools = 0
        for entry in newEntries {
            switch entry.kind {
            case .agent(let text): reply += text + "\n"
            case .activity(let activity): tools += activity.tools.count
            case .notice(let text, _): reply += "[" + text + "]\n"
            case .user: break
            }
        }
        return (reply, Date().timeIntervalSince(started), tools, ended)
    }

    private func report(_ scenario: String, pass: Bool, _ result: (reply: String, seconds: Double, tools: Int, ended: Bool),
                        _ answerer: RealPaneAnswerer) {
        let oneLine = result.reply.replacingOccurrences(of: "\n", with: " ").prefix(140)
        print("PANE-REAL-UI \(scenario) \(pass ? "pass" : "fail") seconds=\(String(format: "%.1f", result.seconds)) "
              + "toolCalls=\(result.tools) ended=\(result.ended) grantsRead=\(answerer.grantsRead) grantsAct=\(answerer.grantsAct) "
              + "grantsDenied=\(answerer.grantsDenied) permissionsAllowed=\(answerer.permissionsAllowed) "
              + "permissionsRejected=\(answerer.permissionsRejected) reply=\"\(oneLine)\"")
    }

    /// Snapshots land in the slot's snapshot folder (`/tmp/aere-e2e-snapshots[-slotN]/`).
    private func saveRealShot(_ window: NSWindow, _ name: String) async {
        await paneSnapshot(window, name)
    }

    func testRealPaneCodexFixture() async throws {
        let scratch = try makeScratch()
        try await realCodexPaneSetup(scratch: scratch)
        let (controller, window) = try paneWindow()
        try await realOpenCodex(controller, window: window)
        let answerer = RealPaneAnswerer()
        answerer.start(self, controller: controller)
        defer { answerer.stop() }
        let url = fixtureURL("/pane/real").absoluteString
        let result = try await realAsk("Use the aere browser tools to open \(url) and tell me the secret word written on that page. "
                                       + "Answer with the word only.", controller: controller, window: window)
        let pass = result.ended && result.reply.uppercased().contains("PELICAN")
        report("fixture-secret-word", pass: pass, result, answerer)
        XCTAssertTrue(pass, paneTranscriptText(controller))
        XCTAssertGreaterThan(result.tools, 0, "Codex used tools (condensed in the pane)")
        XCTAssertGreaterThan(fixtureServer.requestCount(matchingPath: "/pane/real"), 0, "the page was loaded by Aere")
        let sessionID = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        let entries = await paneAuditEntries()
        XCTAssertTrue(entries.contains { $0.sessionID == sessionID && $0.tool == .navigate }, "the navigation is the chat's")
        await saveRealShot(window, "agent-pane-real-codex-fixture")
        controller.agentPaneController.close(animated: false)
        _ = await waitUntil(timeout: 5) { AgentServices.shared.sessions?.openSessionIDs.isEmpty ?? true }
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 0, "the chat's key is revoked")
    }

    func testRealPaneCodexRealSites() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_SITES"] == "1",
                          "Real sites are opt-in too: add --real-sites (TEST_RUNNER_AERE_REAL_SITES=1).")
        let scratch = try makeScratch()
        try await realCodexPaneSetup(scratch: scratch)
        let (controller, window) = try paneWindow()
        try await realOpenCodex(controller, window: window)
        let answerer = RealPaneAnswerer()
        answerer.start(self, controller: controller)
        defer { answerer.stop() }

        // Wikipedia: its search box only (the one form allowed).
        answerer.actHost = "wikipedia.org"
        let wiki = try await realAsk("Use the aere browser tools: open https://en.wikipedia.org/ , type WebKit into the "
                                     + "site's own search box and submit it, then tell me in one short sentence what WebKit "
                                     + "is according to the article. Don't sign in or accept any cookie banner.",
                                     controller: controller, window: window)
        let wikiPass = wiki.ended && (wiki.reply.lowercased().contains("engine") || wiki.reply.lowercased().contains("browser"))
        report("wikipedia-search", pass: wikiPass, wiki, answerer)
        answerer.actHost = nil

        // Hacker News front page, read only. Its top story is checked against the page itself.
        let hn = try await realAsk("Use the aere browser tools to open https://news.ycombinator.com/ and tell me the "
                                   + "title of the top story on the front page. Reply with the title only.",
                                   controller: controller, window: window)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)])
        var topTitle: String?
        if let tab = session.liveTabs.first(where: { $0.state.url?.host?.contains("ycombinator") == true }), let webView = tab.webView {
            topTitle = try? await evaluateJavaScript("document.querySelector('.titleline a')?.textContent ?? ''", in: webView) as? String
        }
        let hnPass = hn.ended && !(topTitle ?? "").isEmpty
            && hn.reply.lowercased().contains(String((topTitle ?? "").lowercased().prefix(25)))
        report("hackernews-top-story", pass: hnPass, hn, answerer)
        print("PANE-REAL-UI hackernews-page-top=\"\(topTitle ?? "?")\"")

        // (2026-12-12) The agent's live tab is a tab of this window: select it to watch.
        await saveRealShot(window, "agent-pane-real-codex-chat")
        if let id = controller.agentPaneController.chat?.openSessionID,
           let agentTab = AgentSessionManager.shared.sessions[id]?.liveTabs.last, controller.workspace.items[agentTab.id] != nil {
            controller.selectTab(id: agentTab.id)
            _ = await waitUntil(timeout: 3) { agentTab.webView?.window === window }
            await saveRealShot(window, "agent-pane-real-codex-agent-tab")
        }
        XCTAssertTrue(wikiPass, "Wikipedia: \(wiki.reply)")
        XCTAssertTrue(hnPass, "Hacker News: \(hn.reply) vs page \(topTitle ?? "?")")
        controller.agentPaneController.close(animated: false)
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 0)
    }
}
