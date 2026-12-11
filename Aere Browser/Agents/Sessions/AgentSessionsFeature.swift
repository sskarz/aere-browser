//
//  AgentSessionsFeature.swift
//  Aere Browser
//
//  (M18 Phase 2) Entry point of agent sessions and safety (slot 2). Two halves, each in its own files:
//    - sessions (`AgentSessionManager`, `AgentSession`, the Agent profile, marking, take over / pause / stop): fills
//      `AgentServices.shared.sessions`, sets `AgentMarkingHooks` and `AgentInputHooks.userInput` / `.stopRequested`;
//    - safety (`AgentSafety`: grants, the guarded grant card, the navigation gate, hard blocks, strict mode, the audit
//      log): fills `AgentServices.shared.policy` and `AgentSafetyServices.checker`, sets `AgentNavigationHooks`.
//  They meet only through `AgentSessionContracts.swift`.
//
//  Called once at launch by `AgentsFeature.install()`. While `AereSettings.shared.agentsEnabled` is false nothing may
//  run: register only cheap things here and start real work on `AereSettings.agentsEnabledDidChange`.
//

import Foundation

@MainActor
enum AgentSessionsFeature {
    static func install() {
        AgentSessionManager.install()
        AgentSafety.install()
        // (M18b) The agent monitor and its attention signals (Agents/Monitor/).
        AgentAttentionFeature.install()
        AgentMonitorPanelFeature.install()
        // (M18 Phase 5) The Agent pane (Agents/Pane/UI/).
        AgentPaneFeature.install()
    }

    /// Tests: closes every session, drops in-memory grants / cards / state and re-sets the hooks as `install()` left
    /// them (call from `tearDownWithError`).
    static func resetForTests() {
        // (M18 Phase 5) Panes first: their chats close their sessions before the manager drops the rest.
        AgentPaneFeature.resetForTests()
        AgentSessionManager.resetForTests()
        AgentSafety.resetForTests()
        AgentMonitorPanelFeature.resetForTests()
        AgentAttentionFeature.resetForTests()
        AgentMonitorCenter.shared.resetForTests()
        AgentWatchMode.resetForTests()
    }
}
