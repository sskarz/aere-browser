@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18b finish) The row dot of an ended session that still needs the person (#1641), finished entries leaving on
/// schedule with their thumbnails, no blank thumbnail, same-name sessions told apart (#1643, #1644), and an ended
/// session's card offering only Take over and Expand (#1642).
extension AgentMonitorE2ETests {
    // MARK: Helpers

    func finishRowDots(tab: UUID) -> [AgentAttentionRowDot] {
        rowDots().compactMap { $0 as? AgentAttentionRowDot }.filter { $0.tabID == tab && $0.window != nil }
    }

    func finishRowSlots() -> [NSView] {
        guard let window = AgentSessionManager.shared.windows.controllers.first?.window else { return [] }
        return driver.findViews(identifier: "aere.agentSlot.row", in: window).filter { $0.superview != nil }
    }

    func finishRowRings() -> [NSView] {
        guard let window = AgentSessionManager.shared.windows.controllers.first?.window else { return [] }
        return driver.findViews(identifier: AgentMarking.ringRowID, in: window)
    }

    func finishThumbnails(_ panel: AgentMonitorPanel) -> [AgentMonitorThumbnailView] {
        panel.card.thumbnails
    }

    // MARK: #1641 row dot

    /// The agent exits mid hand-over: the tab leaves agent control (its ring goes) but the row keeps its red dot until
    /// the person looks (a real click on Take over in the monitor); then the dot and the row's slot go.
    func testFinishEndedNeedsYouKeepsTheRowDotUntilThePersonLooks() async throws {
        let bridge = try await e2eRig()
        AgentAttentionModel.idleDoneDelay = 1
        var expanded: [AgentMonitorExpandRequest] = []
        AgentMonitorController.expandHandler = { expanded.append($0) }
        let client = try await e2eMCP(bridge)
        _ = try await e2eCall(client, "navigate", ["url": e2ePageURL])
        let session = try XCTUnwrap(e2eSession("Claude Code"))
        let tab = try XCTUnwrap(session.liveTabs.last)
        let panel = try await monitorViewPanel()
        _ = client.send("tools/call", ["name": "handoff", "arguments": [:] as [String: Any]])
        _ = await waitUntil(timeout: 5) { self.needsYou(AgentMonitorCenter.shared.entry(for: session.id))?.kind == .handoff }
        _ = await waitUntil(timeout: 3) { !self.finishRowDots(tab: tab.id).isEmpty }
        XCTAssertEqual(finishRowDots(tab: tab.id).count, 1, "needs you: the row has the red dot")
        XCTAssertFalse(finishRowRings().isEmpty, "and the agent ring")

        // The agent exits mid hand-over.
        client.helper.closeInput()
        client.helper.terminateIfRunning()
        _ = await waitUntil(timeout: 10) { session.isClosed }
        XCTAssertTrue(session.isClosed)
        XCTAssertNil(tab.state.agentControl, "the tab left agent control")
        _ = await waitUntil(timeout: 3) { self.finishRowRings().isEmpty }
        XCTAssertTrue(finishRowRings().isEmpty, "the ring goes with the agent's control")
        // Past every timer: the dot stays.
        try await Task.sleep(for: .seconds(3))
        XCTAssertTrue(AgentAttentionModel.shared.isWaitingForLook(session.id))
        XCTAssertTrue(AgentAttentionModel.shared.isWaitingForLook(tab: tab.id))
        let dots = finishRowDots(tab: tab.id)
        XCTAssertEqual(dots.count, 1, "the ended session still needs the person: the row keeps its red dot")
        XCTAssertEqual(dots.first?.accessibilityValue() as? String, "needs you")
        if let window = AgentSessionManager.shared.windows.controllers.first?.window {
            await saveComposedSnapshot(window: window, "agent-monitor-finish-row-dot-ended")
        }

        // The person looks: a real click on Take over.
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.takeOver", in: panel), in: panel)
        XCTAssertEqual(expanded.last?.tabID, tab.id)
        XCTAssertEqual(AgentMonitorCenter.shared.entry(for: session.id)?.state, .done)
        _ = await waitUntil(timeout: 3) { self.finishRowDots(tab: tab.id).isEmpty && self.finishRowSlots().isEmpty }
        XCTAssertTrue(finishRowDots(tab: tab.id).isEmpty, "looked: the dot goes")
        XCTAssertTrue(finishRowSlots().isEmpty, "and the kept row slot with it")
        XCTAssertFalse(AgentAttentionModel.shared.isWaitingForLook(tab: tab.id))
    }

    /// A tab that leaves agent control while its live session still needs the person loses its dot (only an ENDED
    /// session's need keeps it), and nothing keeps a slot once the entry is gone.
    func testFinishRowDotIsKeptOnlyForAnEndedSessionsNeed() async throws {
        attentionRig()
        let session = try await openAttentionSession()
        let tab = try await attentionTab(session)
        _ = try await session.perform(step(.handoff))
        _ = await waitUntil(timeout: 3) { !self.finishRowDots(tab: tab.id).isEmpty }
        XCTAssertEqual(finishRowDots(tab: tab.id).count, 1)
        XCTAssertFalse(AgentAttentionModel.shared.isWaitingForLook(tab: tab.id), "the session is live")
        tab.state.agentControl = nil
        _ = await waitUntil(timeout: 3) { self.finishRowSlots().isEmpty }
        XCTAssertTrue(finishRowDots(tab: tab.id).isEmpty)
        XCTAssertTrue(finishRowSlots().isEmpty, "a live session's tab keeps no slot after it leaves agent control")
    }

    // MARK: #1643 / #1644 thumbnails

    /// Three sessions of the same agent: names told apart in start order; the done one leaves at 6 s and the failed one
    /// at 20 s (the defaults), each taking its thumbnail along; a closed tab's thumbnail shows "No page".
    func testFinishFinishedEntriesLeaveOnScheduleAndSameNamesAreToldApart() async throws {
        let fake = attentionRig()
        AgentMonitorController.enabledUnderTests = true
        addTeardownBlock { @MainActor in AgentMonitorController.enabledUnderTests = false }
        XCTAssertEqual(AgentAttentionModel.doneRemovalDelay, 6)
        XCTAssertEqual(AgentAttentionModel.failedRemovalDelay, 20)
        let done = try await openAttentionSession("claude-code")
        let failed = try await openAttentionSession("claude-code")
        let working = try await openAttentionSession("claude-code")
        _ = try await attentionTab(done)
        let failedTab = try await attentionTab(failed)
        _ = try await attentionTab(working)
        let panel = try await monitorViewPanel()
        _ = await waitUntil { self.finishThumbnails(panel).count == 3 }
        XCTAssertEqual(finishThumbnails(panel).map { $0.accessibilityLabel() ?? "" },
                       ["claude-code", "claude-code · 2", "claude-code · 3"], "same-name sessions numbered in start order")
        // The drawn label keeps the number when the name is cut.
        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 10, weight: .semibold)]
        let cut = AgentMonitorThumbnailView.fitted("claude-code-long-agent-name · 2", width: 60, attributes: attributes)
        XCTAssertTrue(cut.hasSuffix("… · 2"), cut)
        XCTAssertLessThanOrEqual(NSAttributedString(string: cut, attributes: attributes).size().width, 60)
        let name = try XCTUnwrap(driver.findView(identifier: "aere.agentMonitor.name", in: panel) as? NSTextField)
        XCTAssertEqual(name.stringValue, "claude-code · 3", "the shown (newest) session's name carries its number")

        // Done at t0; failed (closed mid-call) right after.
        _ = try await done.perform(step(.read))
        AgentSessionManager.shared.closeSession(done.id)
        let doneAt = Date()
        XCTAssertEqual(entry(done)?.state, .done)
        fake.holdsSeconds = 3
        let callsBefore = fake.calls.count
        let held = stepAsync(failed, step(.read))
        _ = await waitUntil(timeout: 3) { fake.calls.count > callsBefore }
        AgentSessionManager.shared.closeSession(failed.id)
        let failedAt = Date()
        guard case .failed? = entry(failed)?.state else { return XCTFail("failed: \(String(describing: entry(failed)))") }
        _ = try? await held.value
        fake.holdsSeconds = 0

        // The failed session's tab closes: its thumbnail shows "No page", never a blank picture.
        let workspace = try XCTUnwrap(AereAppController.shared.openWorkspaces.first { $0.items[failedTab.id] != nil })
        workspace.closeItem(failedTab.id)
        _ = await waitUntil(timeout: 3) { self.finishThumbnails(panel).count == 3 && self.finishThumbnails(panel)[1].showsNoPage }
        XCTAssertTrue(finishThumbnails(panel)[1].showsNoPage, "a closed tab's thumbnail shows the no-page face")
        XCTAssertNil(finishThumbnails(panel)[1].image)
        await monitorViewSnapshot(panel, "finish-thumbnails-no-page")

        // Done: still there just before 6 s, gone shortly after.
        try await Task.sleep(for: .seconds(max(0, 5.2 - Date().timeIntervalSince(doneAt))))
        XCTAssertNotNil(entry(done), "done stays for its 6 s")
        let doneGone = await waitUntil(timeout: 3) { self.entry(done) == nil }
        XCTAssertTrue(doneGone)
        XCTAssertLessThan(Date().timeIntervalSince(doneAt), 7.5, "done removed on schedule")
        _ = await waitUntil { self.finishThumbnails(panel).count == 2 }
        XCTAssertEqual(finishThumbnails(panel).map { $0.accessibilityLabel() ?? "" }, ["claude-code", "claude-code · 2"],
                       "the leftover thumbnail went with its entry; numbering follows")

        // Failed: still there just before 20 s, gone shortly after; then no strip.
        try await Task.sleep(for: .seconds(max(0, 19 - Date().timeIntervalSince(failedAt))))
        XCTAssertNotNil(entry(failed), "failed stays for its 20 s")
        let failedGone = await waitUntil(timeout: 3) { self.entry(failed) == nil }
        XCTAssertTrue(failedGone)
        XCTAssertLessThan(Date().timeIntervalSince(failedAt), 21.5, "failed removed on schedule")
        _ = await waitUntil { self.finishThumbnails(panel).isEmpty }
        XCTAssertTrue(finishThumbnails(panel).isEmpty, "one session left: no strip")
        XCTAssertEqual(name.stringValue, "claude-code", "a name used once has no number")
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
    }

    /// A still that comes back one flat colour (a page with nothing painted) is never shown: "No page" instead.
    func testFinishABlankStillShowsTheNoPageFace() async throws {
        let white = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let painted = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            NSColor.black.setFill(); NSRect(x: 5, y: 5, width: 20, height: 10).fill(); return true
        }
        XCTAssertTrue(AgentMonitorLayout.isBlank(white))
        XCTAssertFalse(AgentMonitorLayout.isBlank(painted))

        attentionRig()
        fixtureServer.registerRoute("/att/blank") { _ in
            .html("<!doctype html><html><head><title>Blank</title><style>html,body{background:#fff;margin:0}</style></head><body></body></html>")
        }
        AgentMonitorController.enabledUnderTests = true
        addTeardownBlock { @MainActor in AgentMonitorController.enabledUnderTests = false }
        let first = try await openAttentionSession("Codex")
        _ = try await attentionTab(first)
        let second = try await openAttentionSession("Claude Code")
        let blankTab = try await attentionTab(second, "/att/blank")
        let panel = try await monitorViewPanel()
        _ = await waitUntil(timeout: 5) { self.monitor.lentWebView === blankTab.webView }
        _ = await waitUntil(timeout: 8) { self.finishThumbnails(panel).count == 2 && self.finishThumbnails(panel)[1].showsNoPage }
        let thumb = try XCTUnwrap(finishThumbnails(panel).last)
        XCTAssertGreaterThanOrEqual(monitor.thumbnailSnapshotCount, 1, "the blank page's still was taken")
        XCTAssertTrue(thumb.showsNoPage, "a white still shows the no-page face")
        XCTAssertNil(thumb.image, "never a blank picture")
        // A blank still is tried again a bounded number of times (a page that hadn't painted yet), never in a loop.
        // (A still in flight isn't pending work: wait past every retry at its 1 s throttle.)
        try await Task.sleep(for: .seconds(Double(AgentMonitorController.blankThumbnailRetries) * 1.0 + 2.5))
        let settled = await waitUntil(timeout: 4) { !self.monitor.hasPendingThumbnailWork }
        XCTAssertTrue(settled, "the retries end")
        let count = monitor.thumbnailSnapshotCount
        XCTAssertLessThanOrEqual(count, 1 + AgentMonitorController.blankThumbnailRetries + 1)
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertEqual(monitor.thumbnailSnapshotCount, count, "no retry loop on a blank still")
        XCTAssertFalse(monitor.hasPendingThumbnailWork)
        XCTAssertTrue(thumb.showsNoPage)
        await monitorViewSnapshot(panel, "finish-thumbnail-blank")
    }

    // MARK: #1642 ended card

    /// After the session has ended the card shows only Take over and Expand (no Pause / Resume, no Stop); Expand still
    /// works by a real click, and the change of buttons re-arms the press guard.
    func testFinishAnEndedSessionsCardOffersOnlyTakeOverAndExpand() async throws {
        _ = monitorViewRig()
        var expanded: [AgentMonitorExpandRequest] = []
        AgentMonitorController.expandHandler = { expanded.append($0) }
        let (session, tab) = try await monitorViewSession("Claude Code")
        monitorViewFeed(session, tab: tab, caption: "Reading the page")
        let panel = try await monitorViewPanel()
        let card = panel.card
        XCTAssertFalse(card.isEnded)
        XCTAssertFalse(card.pauseButton.isHidden)
        XCTAssertFalse(card.stopButton.isHidden)
        await monitorViewWaitForPresses(panel)

        AgentSessionManager.shared.closeSession(session.id)
        monitorViewFeed(session, tab: tab, caption: "Done", state: .done)
        _ = await waitUntil { card.isEnded }
        XCTAssertTrue(card.isEnded)
        XCTAssertTrue(card.pauseButton.isHidden, "no Pause / Resume after the session ended")
        XCTAssertTrue(card.stopButton.isHidden, "no Stop after the session ended")
        XCTAssertFalse(card.pauseButton.isEnabled)
        XCTAssertFalse(card.stopButton.isEnabled)
        XCTAssertFalse(card.takeOverButton.isHidden)
        XCTAssertFalse(card.expandButton.isHidden)
        XCTAssertTrue(card.takeOverButton.isEnabled && card.expandButton.isEnabled)
        XCTAssertEqual(card.takeOverButton.frame.width, card.expandButton.frame.width, accuracy: 0.5)
        XCTAssertGreaterThan(card.expandButton.frame.minX, card.takeOverButton.frame.maxX, "side by side")
        XCTAssertFalse(panel.acceptsPresses, "the buttons moved: the press guard re-arms")
        await monitorViewSnapshot(panel, "finish-ended-buttons")

        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.expand", in: panel), in: panel)
        XCTAssertEqual(expanded.last, AgentMonitorExpandRequest(sessionID: session.id, tabID: tab.id, fromTakeOver: false))
        // (2026-12-12) The expanded tab is in front of the person: the monitor hides until they look away.
        XCTAssertTrue(monitor.isHiddenWhileViewed)
        monitor.endExpansionForTests()
        _ = await waitUntil { panel.isVisible }
        XCTAssertTrue(panel.isVisible, "back once the person looks away")
        await monitorViewWaitForPresses(panel)
        monitorViewClick(try monitorViewButton("aere.agentMonitor.takeOver", in: panel), in: panel)
        XCTAssertEqual(expanded.last, AgentMonitorExpandRequest(sessionID: session.id, tabID: tab.id, fromTakeOver: true))
    }
}
