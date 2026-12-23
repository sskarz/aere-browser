//
//  AgentDriverFeature.swift
//  Aere Browser
//
//  Entry point of the agent driver (slot 1): perception in the `aere-agent` world (`AgentDriver`, `AgentPageFeature`,
//  docs/features/m18-agent-driver.md) and, from the actions stream, actions, waits and developer data.
//
//  Called once at launch by `AgentsFeature.install()`. Cheap only: it registers the page feature (which adds nothing
//  to a tab until that tab is agent-controlled and attached) and fills `AgentServices.shared.driver`. Nothing runs
//  while no tab is attached.
//

import Foundation
import WebKit

@MainActor
enum AgentDriverFeature {
    static func install() {
        AerePageFeatures.register(AgentPageFeature.shared)
        // (Actions stream) probes / waits / developer data in the agent world, the console capture in the page world,
        // and the upload answer for agent tabs (never the real open panel).
        AgentPageFeature.extraAgentWorldSources = [AgentActionScript.source, AgentTargetScript.source, AgentDevDataScript.agentSource]
        // (Review round 2026-12-11, #1697) Only the developer data runs in child frames from document start.
        AgentPageFeature.allFramesAgentWorldSources = [AgentDevDataScript.agentSource]
        AgentPageFeature.pageWorldScripts = [AgentPageWorldScript(source: AgentDevDataScript.pageSource, forMainFrameOnly: false)]
        AgentDriverHooks.openPanel = { tab, parameters, frame, completion in
            AgentDriver.shared.answerOpenPanel(tab, parameters: parameters, site: AgentDriver.normalizedOrigin(frame.securityOrigin),
                                               completion: completion)
            return true
        }
        AgentServices.shared.driver = AgentDriver.shared
        // (Integration) Settings ▸ Agents' console switch: applies to the next document, disarms the current capture.
        AgentDriver.shared.observeConsoleSetting()
    }
}
