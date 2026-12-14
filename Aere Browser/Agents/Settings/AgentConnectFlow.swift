//
//  AgentConnectFlow.swift
//  Aere Browser
//
//  (2026-12-12, Sanskar: "instead of having users connect a harness manually, auto detect what harnesses are available
//  and have them automatically connected … this should be a user choice in onboarding") One connect, shared by
//  Settings ▸ AI Agents ("Your agents") and the onboarding agents step:
//    - `connect(_:using:)` sets Aere up in the agent (its MCP entry) and adds Aere's browsing skill where it takes one;
//    - `autoConnect` (`aere.agents.autoConnect`, ON unless the person said otherwise): every agent found on this Mac is
//      connected without a press. Choosing "Let me pick" in onboarding turns it off, so an agent they left out isn't
//      connected behind their back later.
//  Connecting only adds Aere's own entry and skill; it never changes how the agent behaves (no flags, no settings).
//

import Foundation

@MainActor
enum AgentConnectFlow {
    static let autoConnectKey = "aere.agents.autoConnect"

    /// Connect every agent found on this Mac without a press (default on).
    static var autoConnect: Bool {
        get { AereSettings.shared.defaults.object(forKey: autoConnectKey) as? Bool ?? true }
        set {
            AereSettings.shared.defaults.set(newValue, forKey: autoConnectKey)
            NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
        }
    }

    /// (2026-12-14) Whether agents are connected (and skills added) without a press in this copy: the person's choice,
    /// and only in the Release app from a lasting place (`AgentConnectPolicy`). A Dev or /tmp build never rewrites the
    /// person's agent settings by itself.
    static var connectsAutomatically: Bool { autoConnect && AgentConnectPolicy.current.mayConnectAutomatically }

    /// Connects `target` and adds its skill. Throws when connecting failed; returns a problem when only the skill
    /// couldn't be added (the agent is connected all the same).
    static func connect(_ target: AgentConnectTarget, using connectors: any AgentConnecting) async throws -> String? {
        // (2026-12-14) A copy in a temporary folder never points an agent at itself (it would lose Aere once deleted).
        guard AgentConnectPolicy.current.mayWriteAgentSettings else {
            throw AgentError(code: .unsupported, message: AgentConnectPolicy.temporaryCopyMessage,
                             nextStep: AgentConnectPolicy.temporaryCopyNextStep)
        }
        let preview = try await connectors.preview(target)
        if !preview.isAlreadyConnected { try await connectors.apply(preview) }
        do {
            _ = try await connectors.installSkill(for: target)
            return nil
        } catch {
            return describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        // (2026-12-14) An `AgentError` (e.g. "This copy of Aere runs from a temporary folder…") says its own sentence;
        // before, it showed as "The operation couldn't be completed. (Aere_Browser.AgentError error 1.)".
        let text = (error as? AgentError)?.description ?? (error as? LocalizedError)?.errorDescription
            ?? (error as NSError).localizedDescription
        return String(text.prefix(200))
    }

    /// Agents auto-connected (or tried) this launch: each is tried once, so a failure isn't retried in a loop.
    static var autoTried: Set<AgentConnectTarget> = []
    static func resetForTests() { autoTried = [] }
}
