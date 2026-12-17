@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 integration) Settings ▸ Agents ▸ Active sessions: the per-session `run` permission (guarded card) and upload
/// folders (folder hook instead of an open panel), real sessions from `AgentSessionManager`, real `AgentSafety`.
extension AgentSettingsE2ETests {
    private func activeSessionsRig() async throws -> (AgentSessionID, AgentSessionID) {
        AgentSessionsFeature.resetForTests()
        addTeardownBlock { @MainActor in AgentSessionsFeature.resetForTests() }
        AereSettings.shared.setAgentsEnabled(true)
        let provider = try XCTUnwrap(AgentServices.shared.sessions)
        let first = try await provider.openSession(for: .test("Claude Code")).id
        let second = try await provider.openSession(for: .test("Codex")).id
        return (first, second)
    }

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aere-agent-uploads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    func testActiveSessionsListAndRunPermissionNeedsGuardedCard() async throws {
        AgentSettingsHooks.answerDelay = 0.3
        let (first, second) = try await activeSessionsRig()
        let (window, _) = openAgentsSettings()
        let page = try page(in: window)
        page.layoutSubtreeIfNeeded()

        XCTAssertFalse(isShown("aere.settings.agents.activeSessionsEmpty", in: window))
        XCTAssertEqual(agentValue("aere.settings.agents.session.0", in: window), first.rawValue)
        XCTAssertEqual(agentText("aere.settings.agents.session.0", in: window), "Claude Code")
        XCTAssertEqual(agentValue("aere.settings.agents.session.1", in: window), second.rawValue)
        XCTAssertEqual(agentValue("aere.settings.agents.sessionRun.0", in: window), "off")
        XCTAssertFalse(isShown("aere.settings.agents.sessionRevoke.0", in: window), "nothing to revoke yet")
        XCTAssertFalse(AgentSafety.isRunAllowed(for: first))

        // Allow run… opens the guarded card; a press inside the guard does nothing.
        press("aere.settings.agents.sessionRun.0", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.runCard", in: window))
        XCTAssertEqual(page.activeSessions.pendingRunSession, first)
        press("aere.settings.agents.runAllow", in: window)
        XCTAssertEqual(page.activeSessions.runCard.ignoredPresses, 1)
        XCTAssertFalse(AgentSafety.isRunAllowed(for: first), "a press inside the guard never allows run")
        // Cancel (after the guard) leaves it off.
        await pause(0.4)
        press("aere.settings.agents.runCancel", in: window)
        XCTAssertFalse(isShown("aere.settings.agents.runCard", in: window))
        XCTAssertFalse(AgentSafety.isRunAllowed(for: first))

        // Allow after the guard: on for that session only.
        press("aere.settings.agents.sessionRun.0", in: window)
        await pause(0.4)
        press("aere.settings.agents.runAllow", in: window)
        XCTAssertTrue(AgentSafety.isRunAllowed(for: first))
        XCTAssertFalse(AgentSafety.isRunAllowed(for: second))
        XCTAssertEqual(agentValue("aere.settings.agents.sessionRun.0", in: window), "on")
        XCTAssertEqual(agentValue("aere.settings.agents.sessionRun.1", in: window), "off")
        XCTAssertTrue(isShown("aere.settings.agents.sessionRevoke.0", in: window))

        // A second Allow press with no card open changes nothing; Stop run takes it back at once (no card).
        press("aere.settings.agents.runAllow", in: window)
        press("aere.settings.agents.sessionRun.0", in: window)
        XCTAssertFalse(AgentSafety.isRunAllowed(for: first))
        XCTAssertFalse(isShown("aere.settings.agents.runCard", in: window))

        // A card left open for a session that then ends: Allow does nothing, the card goes.
        press("aere.settings.agents.sessionRun.1", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.runCard", in: window))
        AgentServices.shared.sessions?.closeSession(second)
        await pause(0.4)
        press("aere.settings.agents.runAllow", in: window)
        XCTAssertFalse(AgentSafety.isRunAllowed(for: second))
        XCTAssertFalse(isShown("aere.settings.agents.runCard", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.session.1", in: window), "the ended session is gone")

        // Agents off: the list empties and nothing can be pressed.
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.session.0", in: window))
    }

    func testActiveSessionsUploadFoldersAddListAndRevoke() async throws {
        let (first, second) = try await activeSessionsRig()
        let folder = try tempFolder()
        var asked: [AgentSessionID] = []
        AgentSettingsHooks.chooseUploadFolder = { session in asked.append(session); return folder }
        let (window, _) = openAgentsSettings()
        try page(in: window).layoutSubtreeIfNeeded()
        XCTAssertEqual(agentValue("aere.settings.agents.sessionFolders.0", in: window), "")

        press("aere.settings.agents.sessionAddFolder.0", in: window)
        XCTAssertEqual(asked, [first])
        XCTAssertEqual(AgentSafety.uploadFolders(forSession: first), [folder])
        XCTAssertTrue(AgentSafety.uploadFolders(forSession: second).isEmpty, "only that session")
        XCTAssertEqual(agentValue("aere.settings.agents.sessionFolders.0", in: window), folder.path)
        XCTAssertTrue(isShown("aere.settings.agents.sessionRevoke.0", in: window))

        // The same folder twice is one grant; a cancelled panel changes nothing; a file is refused with a note.
        press("aere.settings.agents.sessionAddFolder.0", in: window)
        XCTAssertEqual(AgentSafety.uploadFolders(forSession: first), [folder])
        AgentSettingsHooks.chooseUploadFolder = { _ in nil }
        press("aere.settings.agents.sessionAddFolder.0", in: window)
        XCTAssertEqual(AgentSafety.uploadFolders(forSession: first), [folder])
        let file = folder.appendingPathComponent("note.txt")
        try Data("x".utf8).write(to: file)
        AgentSettingsHooks.chooseUploadFolder = { _ in file }
        press("aere.settings.agents.sessionAddFolder.1", in: window)
        XCTAssertTrue(AgentSafety.uploadFolders(forSession: second).isEmpty)
        XCTAssertEqual(agentValue("aere.settings.agents.sessionProblem", in: window), "Choose a folder that exists.")

        // Revoke takes back run and every folder of that session.
        AgentSafety.setRunAllowed(true, for: first)
        try page(in: window).activeSessions.render()
        let row = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.sessionRow.0", in: window) as? KeyedItemView)
        let menu = try XCTUnwrap(row.itemMenu?().build())
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.own, .delete]), [])
        XCTAssertNotNil(menu.item(withIdentifier: "aere.menu.agentSession.addFolder"))
        XCTAssertTrue(window.makeFirstResponder(row))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertTrue(AgentSafety.uploadFolders(forSession: first).isEmpty)
        XCTAssertFalse(AgentSafety.isRunAllowed(for: first))
        XCTAssertEqual(agentValue("aere.settings.agents.sessionFolders.0", in: window), "")
        XCTAssertFalse(isShown("aere.settings.agents.sessionRevoke.0", in: window))

        // Closing a session drops what it was given (memory only).
        AgentSettingsHooks.chooseUploadFolder = { _ in folder }
        press("aere.settings.agents.sessionAddFolder.0", in: window)
        XCTAssertEqual(AgentSafety.uploadFolders(forSession: first), [folder])
        AgentServices.shared.sessions?.closeSession(first)
        XCTAssertTrue(AgentSafety.uploadFolders(forSession: first).isEmpty, "ended with the session")
        XCTAssertEqual(agentValue("aere.settings.agents.session.0", in: window), second.rawValue)
    }
}
