//
//  AgentServices.swift
//  Aere Browser
//
//  (M18 Phase 0) The one place the agent areas meet. `AgentsFeature.install()` runs once at launch (from
//  `AereAppController.init`) and calls each area's entry point; each area puts its implementation into a slot of
//  `AgentServices.shared`.
//
//  The off rule (owner, 2026-12-10): while `AereSettings.shared.agentsEnabled` is false nothing of Agents runs — no
//  timers, no page scripts, no socket, no observers that do work. `install()` may only register cheap things (a
//  settings observer, an `AerePageFeature` whose `userScripts` returns [] for tabs that aren't agent-controlled, hook
//  closures that check `TabWebState.agentControl` first). Starting the socket, creating the agent profile and anything
//  else waits for `agentsEnabledDidChange` with `true`.
//

import Foundation

@MainActor
final class AgentServices {
    static let shared = AgentServices()

    /// Agents/Driver.
    var driver: (any AgentDriving)?
    /// Agents/Sessions.
    var sessions: (any AgentSessionProviding)?
    /// Agents/Bridge (used by Settings ▸ Agents).
    var connectors: (any AgentConnecting)?
    /// Agents/Sessions (grants, read-only).
    var policy: (any AgentPolicyReading)?
    /// Agents/Sessions (folder grants, edited only from Settings ▸ Agents).
    var grantEditor: (any AgentGrantEditing)?
    /// Agents/Sessions (the activity log, read / export / clear).
    var audit: (any AgentAuditReading)?

    /// Settings ▸ Agents' master switch (`aere.agents.enabled`, off by default).
    var isEnabled: Bool { AereSettings.shared.agentsEnabled }

    private init() {}
}

@MainActor
enum AgentsFeature {
    private(set) static var isInstalled = false

    /// Called once at launch. Each entry point lives in its owner's folder.
    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        AgentDriverFeature.install()
        AgentSessionsFeature.install()
        AgentBridgeFeature.install()
        AgentSettingsFeature.install()
    }
}
