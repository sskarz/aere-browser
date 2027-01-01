@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-16, thread links and PR chips like Claude Projects) A thread or pull request the coordinator names in its
/// answer is a live link: the thread's state mark and title, opening it in the panel; the PR's real state mark, opening
/// the PR. The threads panel's PR chips show the same state.
extension AgentPaneE2ETests {
    private func linksRig() {
        // An earlier test's chip can still ask the real `gh` after its test ("no such PR"): no answer from before counts.
        AerePullRequests.resetForTests()
        let repo = AereInlineRefs.Repo(owner: "acme", name: "app")
        AereFolderRepos.testRepo = { _ in repo }
        AerePullRequests.testAnswer = { pull in
            AerePullRequests.Info(state: pull.number == 157 ? .merged : (pull.number == 158 ? .draft : nil), title: "A change",
                                  checkedAt: Date())
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                AereFolderRepos.resetForTests()
                AerePullRequests.resetForTests()
                AgentPaneInlineLinks.resetForTests()
            }
        }
    }

    private func drawnLinks(_ row: AgentPaneAgentRow) -> [String] {
        var out: [String] = []
        for case let block as AgentPaneTextBlockView in row.markdown.blockViews {
            guard let text = block.textStorage else { continue }
            text.enumerateAttribute(AgentPaneInlineLinks.drawnKey, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if let value = value as? String, out.last != value { out.append(value) }
            }
        }
        return out
    }

    func testTheCoordinatorsAnswerLinksItsThreadAndPullRequests() async throws {
        _ = paneRig()
        linksRig()
        let (controller, window, space, _) = try coordinatorProject("thread-links-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let started = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": "claude", "task": "Fix the footer",
                                                                                         "title": "Fix the footer"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready && coordinator.phase == .ready }
        let thread = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()

        // The fake agent answers "You said: …" with the person's words: Markdown like any agent's.
        XCTAssertTrue(coordinator.send("[Fix the footer](thread:t1) opened PR 157; PR 158 is a draft; t9 isn't a thread.",
                                       context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        let row = try XCTUnwrap(pane.transcript.rows.last as? AgentPaneAgentRow)
        let expected = ["thread:t1:idle", "pr:157:merged", "pr:158:draft"]
        let drawn = await waitUntil(timeout: 5) { self.drawnLinks(row) == expected }
        XCTAssertTrue(drawn, "\(drawnLinks(row))")

        // Clicking the thread's hairline tag link opens it in the panel; the coordinator stays.
        let block = try XCTUnwrap(row.markdown.blockViews.first as? AgentPaneTextBlockView)
        let storage = try XCTUnwrap(block.textStorage)
        var threadAt: Int?
        var threadAttachment: NSTextAttachment?
        storage.enumerateAttribute(AgentPaneInlineLinks.drawnKey, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value as? String == "thread:t1:idle" {
                threadAt = range.location
                threadAttachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment
                stop.pointee = true
            }
        }
        let at = try XCTUnwrap(threadAt, "thread hairline tag link")
        XCTAssertEqual(threadAttachment?.image?.accessibilityDescription, "Fix the footer, Idle thread")
        let link = try XCTUnwrap(storage.attribute(.link, at: at, effectiveRange: nil))
        XCTAssertTrue(block.textView(block, clickedOnLink: link, at: at))
        window.layoutIfNeeded()
        XCTAssertTrue(controller.agentPaneController.panelThread === thread)
        XCTAssertTrue(controller.agentPaneController.chat === coordinator)

        // A PR's link opens the PR in a tab.
        let tabs = controller.tabs.count
        var prFoundAt: Int?
        storage.enumerateAttribute(AgentPaneInlineLinks.drawnKey, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value as? String == "pr:157:merged" {
                prFoundAt = range.location
                stop.pointee = true
            }
        }
        let prAt = try XCTUnwrap(prFoundAt, "PR 157 drawn link")
        let prLink = try XCTUnwrap(storage.attribute(.link, at: prAt, effectiveRange: nil))
        XCTAssertTrue(block.textView(block, clickedOnLink: prLink, at: prAt))
        _ = await waitUntil(timeout: 3) { controller.tabs.count == tabs + 1 }
        XCTAssertEqual(controller.tabs.last?.state.url?.absoluteString, "https://github.com/acme/app/pull/157")
    }

    func testAThreadRowsPRChipShowsItsState() async throws {
        _ = paneRig()
        linksRig()
        let (controller, window, space, _) = try coordinatorProject("thread-chips-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let started = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": "claude", "task": "Opened PR #157"])
        XCTAssertFalse(started.isError, started.text)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.threads(in: space.id).first?.phase == .ready }
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let panel = controller.projectDesk.threadsPanel
        let ready = await waitUntil(timeout: 5) {
            controller.refreshProjectDesk()
            return panel.rows.first?.chipButtons.contains { $0.pullState == .merged } == true
        }
        XCTAssertTrue(ready, "the #157 chip of the thread (its answer says it) shows Merged")
        let chip = try XCTUnwrap(panel.rows.first?.chipButtons.first { $0.pullState == .merged })
        XCTAssertTrue(chip.toolTip?.contains("acme/app#157 · Merged") == true, chip.toolTip ?? "")
    }
}
