@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) The docked pane as a person meets it: ⇧⌘A opens it beside the page card, the divider resizes
/// it by a real drag (the page keeps its minimum), a double click resets it, it follows the sidebar's side and the
/// collapsed sidebar, it animates in on the display link, private windows refuse it and with Agents off it starts
/// nothing. Snapshots: `agent-pane-*.png` in the slot's snapshot folder.
extension AgentPaneE2ETests {
    private func doubleClick(at point: NSPoint, in window: NSWindow) {
        window.layoutIfNeeded()
        let uptime = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.02)] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: uptime + offset,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 2,
                                              clickCount: 2, pressure: type == .leftMouseDown ? 1 : 0) {
                window.sendEvent(event)
            }
        }
    }

    func testPaneDocksBesideTheCardResizesAndCloses() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let root = controller.rootView
        root.layoutSubtreeIfNeeded()
        let cardBefore = root.container.frame
        let webView = try XCTUnwrap((controller.selectedTab as? WebKitTab)?.webView)

        // ⇧⌘A opens it (no chat, no process yet).
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertTrue(controller.isAgentPaneOpen)
        let pane = try paneView(controller)
        root.layoutSubtreeIfNeeded()
        let off = AereTheme.shadowOffset
        XCTAssertEqual(pane.frame.width, AgentPaneWidth.default + off, accuracy: 0.5)
        XCTAssertEqual(pane.frame.minX, root.container.frame.maxX - off + BrowserRootView.outerEdge, accuracy: 0.5,
                       "the pane sits right of the page card with the 8 pt edge")
        XCTAssertEqual(root.container.frame.width, cardBefore.width - AgentPaneWidth.default - BrowserRootView.outerEdge,
                       accuracy: 1, "the page card narrows by the pane and the gap")
        XCTAssertEqual(pane.frame.minY, root.container.frame.minY, accuracy: 0.5, "same height as the card")
        XCTAssertEqual(webView.frame.width, root.container.primaryPane.bounds.width, accuracy: 1, "the page fits its card")
        XCTAssertTrue(rig.launcher.clients.isEmpty, "opening the pane starts nothing")
        XCTAssertTrue(AgentSessionManager.shared.sessions.isEmpty)
        XCTAssertEqual(controller.agentPaneController.statusValue, "choose")
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        let codex = try paneFind("aere.agentPane.agent.codex", in: window)
        XCTAssertEqual(codex.accessibilityValue() as? String, "unavailable")
        let reason = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.codex", in: window) as? NSTextField)
        XCTAssertTrue(reason.stringValue.contains("Not on this Mac"), "an unavailable agent says why: \(reason.stringValue)")
        await paneSnapshot(window, "agent-pane-chooser")

        // A real drag on the divider widens it; the setting follows.
        let divider = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.divider", in: window) as? AgentPaneDivider)
        XCTAssertFalse(divider.isHidden)
        let start = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        driver.dragPath(from: start, to: NSPoint(x: start.x - 80, y: start.y), steps: 8, in: window)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.effectiveAgentPaneWidth, AgentPaneWidth.default + 80, accuracy: 1)
        XCTAssertEqual(AereSettings.shared.agentPaneWidth, AgentPaneWidth.default + 80, accuracy: 1)
        XCTAssertEqual(divider.dragCount, 1)
        XCTAssertEqual(webView.frame.width, root.container.primaryPane.bounds.width, accuracy: 1, "the page follows")

        // Far past the limits: the page keeps its minimum.
        let again = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        driver.dragPath(from: again, to: NSPoint(x: again.x - 3000, y: again.y), steps: 6, in: window)
        root.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(root.container.frame.width - off, SidebarWidth.minimumPageWidth - 1)
        XCTAssertLessThanOrEqual(root.effectiveAgentPaneWidth, AgentPaneWidth.maximum)

        // Double click resets.
        let reset = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        doubleClick(at: reset, in: window)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(divider.resetCount, 1)
        XCTAssertEqual(root.effectiveAgentPaneWidth, AgentPaneWidth.default, accuracy: 0.5)
        XCTAssertNil(AereSettings.shared.defaults.object(forKey: AereSettings.agentPaneWidthKey), "the default isn't stored")

        // Collapsed sidebar: the card fills the window's left, the pane stays on the right.
        setCollapsedEverywhere(true)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.container.frame.minX, BrowserRootView.outerEdge, accuracy: 0.5)
        XCTAssertEqual(pane.frame.minX, root.container.frame.maxX - off + BrowserRootView.outerEdge, accuracy: 0.5)
        XCTAssertFalse(root.settledCardRect.intersects(pane.frame.insetBy(dx: 2, dy: 2)), "the card and the pane don't overlap")
        await paneSnapshot(window, "agent-pane-collapsed-sidebar")
        setCollapsedEverywhere(false)

        // Sidebar on the right: the pane moves to the left of the card.
        AereSettings.shared.setSidebarOnRight(true)
        addTeardownBlock { MainActor.assumeIsolated { AereSettings.shared.setSidebarOnRight(false) } }
        _ = await waitUntil(timeout: 2) { root.isSidebarOnRight }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(root.isAgentPaneOnLeft)
        XCTAssertEqual(pane.frame.maxX - off + BrowserRootView.outerEdge, root.container.frame.minX, accuracy: 0.5,
                       "the pane sits left of the card")
        AereSettings.shared.setSidebarOnRight(false)
        _ = await waitUntil(timeout: 2) { !root.isSidebarOnRight }

        // ⇧⌘A again closes it; the card gets its width back.
        XCTAssertTrue(panePressShortcut(in: window))
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.isAgentPaneOpen)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane", in: window))
        XCTAssertEqual(root.container.frame, cardBefore)
    }

    func testPaneShortcutIsRebindableAndInTheCommandBar() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        XCTAssertEqual(AereSettings.shared.shortcuts.combos(for: .toggleAgentPane), [KeyCombo("a", [.command, .shift])])
        XCTAssertEqual(BrowserShortcut.toggleAgentPane.section, .layout)
        // The Command Bar's "Agent Pane".
        try runCommand("Agent Pane", in: controller)
        XCTAssertTrue(controller.isAgentPaneOpen)
        try runCommand("Agent Pane", in: controller)
        XCTAssertFalse(controller.isAgentPaneOpen)
        // Rebound to ⌃⌘A: the old key does nothing, the new one opens it; Settings shows the new key.
        let shortcuts = AereSettings.shared.shortcuts
        addTeardownBlock { MainActor.assumeIsolated { AereSettings.shared.shortcuts.reset(.toggleAgentPane) } }
        XCTAssertNil(shortcuts.bind(KeyCombo("a", [.command, .control]), to: .toggleAgentPane))
        panePressShortcut(in: window)
        XCTAssertFalse(controller.isAgentPaneOpen)
        driver.sendKeyEquivalent(characters: "a", modifierFlags: [.command, .control], keyCode: 0, in: window)
        XCTAssertTrue(controller.isAgentPaneOpen)
        let section = AgentsPaneSection()
        XCTAssertEqual(section.shortcutLabel.stringValue, "Open or close it with \(KeyCombo("a", [.command, .control]).display)")
    }

    func testPaneOpenAndCloseAnimateWithTheCard() async throws {
        _ = paneRig()
        let (controller, _) = try paneWindow()
        let root = controller.rootView
        root.layoutSubtreeIfNeeded()
        let cardBefore = root.container.frame.width
        BrowserRootView.sidebarAnimationOverride = 0.19
        BrowserRootView.holdsAgentPaneClock = true
        controller.openAgentPane(animated: true)
        XCTAssertTrue(root.isAgentPaneMoving)
        root.advanceAgentPane(toFraction: 0.5)
        let mid = root.container.frame.width
        XCTAssertLessThan(mid, cardBefore - 10, "half way, the card has given up part of its width")
        XCTAssertGreaterThan(mid, cardBefore - AgentPaneWidth.default - BrowserRootView.outerEdge + 10)
        let divider = try XCTUnwrap(root.agentPaneDivider as AgentPaneDivider?)
        XCTAssertTrue(divider.isHidden, "no handle while it moves")
        root.advanceAgentPane(toFraction: 1)
        XCTAssertFalse(root.isAgentPaneMoving)
        XCTAssertEqual(root.agentPaneMotionsStarted, root.agentPaneMotionsFinished)
        XCTAssertEqual(root.container.frame.width, cardBefore - AgentPaneWidth.default - BrowserRootView.outerEdge, accuracy: 1)
        // A close interrupted by a second toggle lands where it was going, nothing left behind.
        controller.toggleAgentPane()
        XCTAssertTrue(root.isAgentPaneMoving)
        root.advanceAgentPane(toFraction: 0.3)
        controller.toggleAgentPane()
        XCTAssertTrue(controller.isAgentPaneOpen)
        root.landAgentPaneMotion()
        XCTAssertFalse(root.hasAgentPaneClock)
        XCTAssertEqual(root.container.frame.width, cardBefore - AgentPaneWidth.default - BrowserRootView.outerEdge, accuracy: 1)
        controller.agentPaneController.close(animated: false)
        XCTAssertEqual(root.container.frame.width, cardBefore, accuracy: 0.5)
    }

    func testPaneRefusedInPrivateWindowsAndOffWithAgentsOff() async throws {
        let rig = paneRig(agentsOn: false)
        let (controller, window) = try paneWindow()

        // Agents off: the pane opens but only says so; picking is impossible and nothing runs.
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        XCTAssertEqual(pane.mode, .unavailable)
        let note = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.unavailable", in: window) as? NSTextField)
        XCTAssertTrue(note.stringValue.contains("switched off"))
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.agent.claude", in: window))
        XCTAssertEqual(controller.agentPaneAvailability.reason, "Agents are off in Settings ▸ Agents")
        XCTAssertTrue(rig.launcher.clients.isEmpty)
        XCTAssertTrue(AgentSessionManager.shared.sessions.isEmpty)
        await paneSnapshot(window, "agent-pane-agents-off")

        // Turning Agents on while it is open offers the agents.
        AereSettings.shared.setAgentsEnabled(true)
        _ = await waitUntil(timeout: 3) { pane.mode == .chooser && !pane.chooserButtons.isEmpty }
        XCTAssertEqual(pane.mode, .chooser)

        // A private window refuses the pane (its pages are never context).
        let incognito = AereAppController.shared.openIncognitoWindow()
        addTeardownBlock { MainActor.assumeIsolated { incognito.window?.close() } }
        XCTAssertFalse(incognito.toggleAgentPane())
        XCTAssertFalse(incognito.isAgentPaneOpen)
        XCTAssertEqual(incognito.agentPaneController.refusedOpens, 1)
        XCTAssertFalse(incognito.agentPaneAvailability.enabled)
        if let privateWindow = incognito.window {
            XCTAssertFalse(panePressShortcut(in: privateWindow) && incognito.isAgentPaneOpen)
            XCTAssertNil(driver.findView(identifier: "aere.agentPane", in: privateWindow))
        }
    }
}
