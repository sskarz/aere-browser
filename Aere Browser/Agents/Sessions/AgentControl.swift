//
//  AgentControl.swift
//  Aere Browser
//
//  (M18 Phase 2, stream sessions-profile) Take over, give back and stop. A real mouse or key press in an agent tab
//  pauses it (the user has control; the agent's calls fail with `.paused`); two Esc presses within 0.8 s, ⌘. and the
//  chip's Stop button stop the whole session (task ends, waiting calls return at once). Give back clears the pause.
//  The driver's own synthetic events are wrapped in `AgentInputHooks.deliveringAgentInput` and never count.
//

import AppKit
import Foundation

@MainActor
final class AgentControl {
    /// Two Esc presses within this many seconds stop the agent.
    static let doubleEscapeWindow: TimeInterval = 0.8

    /// Uptime of each tab's last Esc press.
    private var lastEscape: [UUID: TimeInterval] = [:]
    /// Tests: the clock for the double-Esc rule.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    func escapePressed(on tab: UUID) -> Bool {
        let now = uptime()
        defer { lastEscape[tab] = now }
        guard let last = lastEscape[tab], now - last <= Self.doubleEscapeWindow else { return false }
        lastEscape[tab] = nil
        return true
    }

    func forgetEscape(on tab: UUID) { lastEscape[tab] = nil }

    func reset() {
        lastEscape = [:]
        uptime = { ProcessInfo.processInfo.systemUptime }
    }
}

extension AgentSessionManager {
    /// A real press reached an agent tab's web view (`AgentInputHooks.userInput`). (Lend a tab, review 3) The person
    /// has control from then on (`AgentControlState.personHasControl`), also on a tab the agent had already paused
    /// itself (`handoff`).
    func userDidInput(_ tab: WebKitTab, _ input: AgentInputHooks.Input) {
        guard let session = session(for: tab) else { return }
        switch input {
        case .mouse, .key:
            control.forgetEscape(on: tab.id)
            session.takeOver(tab.id, byPerson: true)
        case .escape:
            if control.escapePressed(on: tab.id) {
                session.stop()
            } else {
                session.takeOver(tab.id, byPerson: true)
            }
        }
    }

    /// ⌘. in a window whose focused tab is agent-controlled: stops the agent unless the user already has control (then ⌘.
    /// stops the page as usual).
    func stopRequested(_ tab: BrowserTabHandle) -> Bool {
        guard let session = session(for: tab), tab.state.agentControl?.isPaused == false else { return false }
        session.stop()
        return true
    }

    /// The Take over / Pause buttons (the tab's mark, the monitor, the pane): the person takes over.
    func takeOver(tab tabID: UUID) {
        guard let tab = AgentTabLookup.tab(AgentTabID(tabID)), let session = session(for: tab) else { return }
        session.takeOver(tabID, byPerson: true)
    }

    func giveBack(tab tabID: UUID) {
        guard let tab = AgentTabLookup.tab(AgentTabID(tabID)), let session = session(for: tab) else { return }
        session.giveBack(tabID)
    }

    func stop(tab tabID: UUID) {
        guard let tab = AgentTabLookup.tab(AgentTabID(tabID)), let session = session(for: tab) else { return }
        session.stop()
    }
}
