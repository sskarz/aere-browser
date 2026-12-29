//
//  AgentBridgeFeature.swift
//  Aere Browser
//
//  (M18 Phase 3) Entry point of the front doors (slot 3): the socket server (`AereLaunchOptions.agentSocketPath`), MCP
//  and the command line through the `aere` helper (`Server/`, `MCP/`, `CLI/`, `Consent/`), and one-click setup for coding
//  agents (`Connect/`, which fills `AgentServices.shared.connectors`). Calls sessions only.
//
//  The off rule: `install()` only adds one observer of `AereSettings.agentsEnabledDidChange`. The socket exists only
//  while Settings ▸ Agents is on; idle, it is one listening descriptor with a read source (no timers, no polling).
//  Turning Agents off removes the socket file, closes every connection (their sessions end) and denies waiting consent
//  cards.
//

import AereAgentKit
import Foundation
import OSLog

@MainActor
enum AgentBridgeFeature {
    private static var observer: NSObjectProtocol?
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "agent-bridge")
    /// The last start failure (tests, diagnostics).
    private(set) static var lastStartError: String?

    static func install() {
        // (#1660) "Always" answers stored under a self-declared name (before Connect keys) are dropped at launch.
        AgentBridgeConsent.shared.dropLegacyAllowedClients()
        // (Agents redesign PR 1) Keys Aere once gave Cursor stop being trusted.
        AgentClientTokens.shared.revokeRetiredTargets()
        #if AERE_DEV
        // (Dev only) `--agent-grant-origins=` for the agent benchmark: reads the keys only when the switch was given.
        AgentLaunchGrants.installAtLaunch()
        #endif
        // (Phase 5) The Agent pane's launch side: closure slots only, nothing runs until a chat starts.
        AgentPaneLauncher.install()
        guard observer == nil else { return }
        // One-click setup for Settings ▸ Agents ▸ Connect (stream connect-setup). Cheap: nothing runs until a method is called.
        if AgentServices.shared.connectors == nil { AgentServices.shared.connectors = AgentConnector.makeDefault() }
        observer = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                          queue: .main) { note in
            let on = note.userInfo?["enabled"] as? Bool ?? false
            MainActor.assumeIsolated { on ? start() : stop() }
        }
        // Already on at launch: start once the app has finished setting up this launch.
        if AereSettings.shared.agentsEnabled {
            DispatchQueue.main.async { MainActor.assumeIsolated { if AereSettings.shared.agentsEnabled { start() } } }
        }
    }

    /// Listens on this launch's socket (restarts if the launch's path changed, e.g. a new test session).
    static func start() {
        // Also here: a launch's defaults may be read after install (test sessions switch suites).
        AgentBridgeConsent.shared.dropLegacyAllowedClients()
        AgentClientTokens.shared.revokeRetiredTargets()
        // (2026-12-14) An agent left pointing at a deleted or temporary copy of Aere is pointed back here (Release only).
        AgentConnectRepair.runAtLaunchIfNeeded()
        let path = AereAppController.shared.launchOptions.agentSocketPath
        do {
            try AgentBridgeServer.shared.start(path: path)
            lastStartError = nil
            RemoteAwake.shared.follow()
            OpensAtLogin.follow()
            RemoteHostAlerts.shared.follow()
            RemoteSetupHost.shared.cleanUpAtLaunch()
        } catch {
            lastStartError = "\(error)"
            log.error("Agent socket didn't start: \(String(describing: error), privacy: .public)")
        }
        // (Your Machines) The other Macs in the list. Needs no socket of this one.
        RemoteDirectCenter.shared.follow()
        RemoteMachines.shared.follow()
        AgentMachineWork.shared.follow()
        RemoteHostWork.shared.follow()
    }

    static func stop() {
        AgentMachineWork.shared.endAll()
        RemoteHost.shared.endAll(.agentsOff)
        RemoteMachines.shared.follow()
        RemoteDirectCenter.shared.follow()
        RemoteDirectCenter.shared.closeAll()
        RemoteAwake.shared.follow()
        OpensAtLogin.follow()
        RemoteHostAlerts.shared.follow()
        AgentBridgeServer.shared.stop()
        AgentBridgeCLI.shared.closeAll()
        AgentBridgeConsent.shared.denyAll()
        // (#1720) Agents off: the Agent pane's chat keys are revoked and the agent programs it started are ended.
        AgentPaneKeys.shared.revokeAll()
        AgentPaneLauncher.shared.closeAllClients()
    }

    /// Tests: socket closed, counters, consent, command-line sessions and their overrides reset (Agents left as they are).
    static func resetForTests() {
        AgentMachineWork.shared.resetForTests()
        RemoteHost.shared.resetForTests()
        RemoteSetupHost.shared.resetForTests()
        RemoteMachines.shared.resetForTests()
        AgentBridgeServer.shared.resetForTests()
        AgentBridgeCLI.shared.resetForTests()
        AgentBridgeConsent.shared.resetForTests()
        lastStartError = nil
    }
}
