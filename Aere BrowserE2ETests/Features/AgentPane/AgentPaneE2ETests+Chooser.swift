@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13, design B "Pick up where you left off") The agent chooser: a big card for the agent used last, a slim
/// row for every other agent with its one next step (start, sign in, set up), and the "Signed out" memory.
/// Snapshots: `agent-pane-chooser-b*.png`.
extension AgentPaneE2ETests {
    private func chooserChoices() -> [AgentPaneAgentChoice] {
        [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .antigravity, displayName: "Antigravity", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: false,
                                 unavailableReason: "Not on this Mac yet. Press to install it (one time, a few minutes)", models: [],
                                 needsSetup: true, setupInstallsAgent: true),
        ]
    }

    func testChooserShowsLastAgentCardAndRowsForTheRest() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chooserChoices()
        AgentPaneLastChat.clear()
        AgentPaneLastAgent.save(.claude)
        AgentPaneSignInMemory.set(.antigravity, needsSignIn: true)
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneLastChat.clear() } }
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 4 }
        XCTAssertEqual(pane.chooserButtons.count, 4)

        // The big card: Claude Code, used last; no last chat to reopen, so just "New chat".
        XCTAssertFalse(pane.chooserHero.isHidden)
        XCTAssertTrue(pane.chooserTitle.isHidden, "the card replaces the Pick an agent heading")
        XCTAssertEqual(pane.chooserHero.nameLabel.stringValue, "Claude Code")
        XCTAssertEqual(pane.chooserHero.detailLabel.stringValue, "You used it last time.")
        XCTAssertTrue(pane.resumeLastButton.isHidden)
        let newChat = try XCTUnwrap(try paneFind("aere.agentPane.agent.claude", in: window) as? ScribbleNSButton)
        XCTAssertTrue(newChat === pane.chooserHero.newChatButton)
        XCTAssertEqual(newChat.title, "New chat")

        // Rows for the others, in order, with their next step.
        XCTAssertEqual(pane.chooserRows.map(\.choice.kind), [.codex, .antigravity, .copilot])
        XCTAssertEqual(pane.chooserRows.map(\.step), [.start, .signIn, .setUp])
        XCTAssertFalse(pane.chooserSwitchCaption.isHidden)
        XCTAssertFalse(pane.chooserFootnote.isHidden, "an agent Aere can install: the footnote says Aere sets it up")
        let signedOut = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.antigravity", in: window) as? NSTextField)
        XCTAssertEqual(signedOut.stringValue, "Signed out")
        let missing = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.copilot", in: window) as? NSTextField)
        XCTAssertTrue(missing.stringValue.contains("Press to install"), missing.stringValue)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.agentReason.codex", in: window), "a ready row has no reason")
        // Rows sit below the card, one under the other, inside the pane.
        pane.layoutSubtreeIfNeeded()
        var lastBottom = pane.chooserHero.frame.maxY
        for row in pane.chooserRows {
            XCTAssertGreaterThan(row.frame.minY, lastBottom)
            XCTAssertGreaterThanOrEqual(row.frame.height, AgentPaneChooserRow.minHeight)
            lastBottom = row.frame.maxY
        }
        XCTAssertLessThanOrEqual(lastBottom, pane.chooser.bounds.height)
        await paneSnapshot(window, "agent-pane-chooser-b-light")
        await paneSnapshot(window, "agent-pane-chooser-b-dark")

        // Signed out: a click on the row opens the agent's sign-in (when Aere can) instead of starting a chat.
        rig.launcher.signInOpens = true
        paneClick(try paneFind("aere.agentPane.agent.antigravity", in: window), in: window)
        XCTAssertEqual(rig.launcher.signIns, [.antigravity])
        XCTAssertTrue(rig.launcher.clients.isEmpty)
        XCTAssertTrue(signedOut.stringValue.hasPrefix("Finish signing in"), signedOut.stringValue)
        XCTAssertFalse(AgentPaneSignInMemory.load().contains(.antigravity))

        // The next click starts it.
        paneClick(try paneFind("aere.agentPane.agent.antigravity", in: window), in: window)
        let started = await waitUntil(timeout: 3) { rig.launcher.clients.count == 1 }
        XCTAssertTrue(started)
        XCTAssertEqual(rig.launcher.clients.first?.kind, .antigravity)
        let ready = await waitUntil(timeout: 3) { controller.agentPaneController.statusValue == "ready" }
        XCTAssertTrue(ready)
        XCTAssertEqual(AgentPaneLastAgent.load(), .antigravity, "the agent whose chat started becomes the last one")
    }

    func testChooserWithoutALastAgentShowsTheHeadingAndOnlyRows() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = Array(chooserChoices().prefix(2))
        AgentPaneLastChat.clear()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        XCTAssertTrue(pane.chooserHero.isHidden)
        XCTAssertFalse(pane.chooserTitle.isHidden)
        XCTAssertTrue(pane.chooserSwitchCaption.isHidden)
        XCTAssertTrue(pane.chooserFootnote.isHidden, "nothing to install, no footnote")
        XCTAssertEqual(pane.chooserRows.map(\.choice.kind), [.claude, .codex])
        paneClick(try paneFind("aere.agentPane.agent.codex", in: window), in: window)
        let started = await waitUntil(timeout: 3) { rig.launcher.clients.count == 1 }
        XCTAssertTrue(started)
    }

    func testLastChatLineSaysTitleAndWhen() {
        var last = AgentPaneLastChat(kind: .claude, sessionID: "s", cwd: nil, title: "Compare three laptops")
        XCTAssertEqual(AgentPaneController.lastChatLine(last), "Last chat: \u{201C}Compare three laptops\u{201D}")
        let now = Date()
        last.savedAt = now.addingTimeInterval(-5)
        XCTAssertEqual(AgentPaneController.lastChatLine(last, now: now), "Last chat: \u{201C}Compare three laptops\u{201D} · just now")
        last.title = nil
        last.savedAt = now.addingTimeInterval(-7200)
        let line = AgentPaneController.lastChatLine(last, now: now)
        XCTAssertTrue(line.hasPrefix("Your last chat · "), line)
        XCTAssertTrue(line.contains("2"), line)
    }
}
