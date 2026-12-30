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
    /// `automatically`: nobody pressed Connect, so an agent the person disconnected is left alone. A press forgets that.
    static func connect(_ target: AgentConnectTarget, using connectors: any AgentConnecting, automatically: Bool = false) async throws -> String? {
        // (2026-12-14) A copy in a temporary folder never points an agent at itself (it would lose Aere once deleted).
        guard AgentConnectPolicy.current.mayWriteAgentSettings else {
            throw AgentError(code: .unsupported, message: AgentConnectPolicy.temporaryCopyMessage,
                             nextStep: AgentConnectPolicy.temporaryCopyNextStep)
        }
        // (Review) Pressed in another window while a Disconnect runs: it looks at the agent's files only once that is done, or it
        // would find the entry that is about to go and add a skill to an agent that isn't connected.
        while let running = disconnecting[target] { await running.task.value }
        let wasDisconnected = disconnected.contains(target)
        if automatically, wasDisconnected { throw isDisconnected(target) }
        disconnected.remove(target)
        do {
            let preview = try await connectors.preview(target)
            // (Review) Disconnected meanwhile: what comes last counts, and nothing is written after it.
            guard !disconnected.contains(target) else { throw isDisconnected(target) }
            if !preview.isAlreadyConnected { try await connectors.apply(preview) }
        } catch {
            if wasDisconnected { disconnected.insert(target) }
            throw error
        }
        guard !disconnected.contains(target) else { throw isDisconnected(target) }
        do {
            _ = try await connectors.installSkill(for: target)
            return nil
        } catch {
            return describe(error)
        }
    }

    static func isDisconnected(_ target: AgentConnectTarget) -> AgentError {
        AgentError(code: .invalidArguments, message: "\(target.displayName) was disconnected, so Aere added nothing to it.",
                   nextStep: "Press Connect to connect it again.")
    }

    /// The next agent "Connect agents automatically" may connect: on this Mac (`isHere`, the roster's word), not connected, not
    /// tried yet this launch and not disconnected by the person.
    static func nextToConnect(_ statuses: [AgentConnectTarget: AgentConnectTargetStatus], isHere: (AgentConnectTarget) -> Bool) -> AgentConnectTarget? {
        guard connectsAutomatically else { return nil }
        let left = disconnected
        return AgentConnectTarget.allCases.first { target in
            guard let status = statuses[target], status.isInstalled, !status.isConnected else { return false }
            return isHere(target) && !autoTried.contains(target) && !left.contains(target)
        }
    }

    // MARK: Skills for a chat

    /// A chat in Aere starts: its agent gets the skills about artifacts and (in a project) projects. The tools say by themselves
    /// how to use them, the skills only add detail, so an agent the person disconnected doesn't get them back.
    @discardableResult
    static func addChatSkills(for kind: AgentPaneAgentKind, inProject: Bool) -> Task<Void, Never>? {
        if let target = AereAgent.allCases.first(where: { $0.paneKind == kind })?.connectTarget, disconnected.contains(target) { return nil }
        let remembers = !inProject && AereSettings.shared.agentsRemember
        let hasOtherMacs = AgentMachineWork.isUsual && AgentMachineWork.shared.line != nil
        return Task.detached(priority: .utility) {
            ArtifactSkill.file.install(for: kind)
            if inProject { ProjectSkill.install(for: kind) }
            if remembers { ChatMemorySkill.file.install(for: kind) }
            if hasOtherMacs { OtherMacsSkill.install(for: kind) }
        }
    }

    // MARK: Disconnect

    static let disconnectedKey = "aere.agents.disconnected"

    /// (Managing things) Agents the person disconnected: "Connect agents automatically" leaves them alone until they are
    /// connected again by a press.
    static var disconnected: Set<AgentConnectTarget> {
        get { Set((AereSettings.shared.defaults.stringArray(forKey: disconnectedKey) ?? []).compactMap(AgentConnectTarget.init)) }
        set {
            guard newValue != disconnected else { return }
            if newValue.isEmpty { return AereSettings.shared.defaults.removeObject(forKey: disconnectedKey) }
            AereSettings.shared.defaults.set(newValue.map(\.rawValue).sorted(), forKey: disconnectedKey)
        }
    }

    /// (A chat in Aere has a key of its own, `AgentPaneKeys`, so it isn't part of this.)
    /// What disconnecting does, asked first: the agent's key is thrown away and what it is doing in Aere ends, so there is
    /// nothing an Undo could bring back exactly. Connecting again is one press.
    static func disconnectQuestion(_ name: String) -> String {
        "Disconnect \(name)? Aere takes its own entry and skills out of \(name)’s settings; everything else there stays. "
            + "What it is doing in Aere from outside stops, and it can’t use Aere from there until you connect it again. "
            + "Chats with it in Aere still work."
    }

    /// For an agent that isn't connected but still has something of Aere's (`AgentConnectTargetStatus.hasLeftovers`).
    static func leftoversQuestion(_ name: String) -> String {
        "Remove what Aere added to \(name)? It isn’t connected, but an entry, a skill or a key from Aere is still there. "
            + "Everything else in \(name)’s settings stays, and chats with it in Aere still work."
    }

    /// Takes out what `connect` put in. Throws when the entry couldn't go; returns what the person should know about a skill.
    static func disconnect(_ target: AgentConnectTarget, using connectors: any AgentConnecting) async throws -> String? {
        // (Review) Noted first: a repair, a skill or an automatic connect that comes by meanwhile then leaves it alone.
        let wasDisconnected = disconnected.contains(target)
        disconnected.insert(target)
        let id = UUID()
        var result: Result<String?, any Error> = .success(nil)
        let task = Task {
            do { result = .success(try await connectors.disconnect(target)) } catch {
                if !wasDisconnected { disconnected.remove(target) }
                result = .failure(error)
            }
            // (Before anyone who waits for it goes on.)
            if disconnecting[target]?.id == id { disconnecting[target] = nil }
        }
        disconnecting[target] = (id, task)
        await task.value
        return try result.get()
    }

    /// The Disconnect that runs for each agent.
    private static var disconnecting: [AgentConnectTarget: (id: UUID, task: Task<Void, Never>)] = [:]

    static func describe(_ error: Error) -> String {
        // (2026-12-14) An `AgentError` (e.g. "This copy of Aere runs from a temporary folder…") says its own sentence;
        // before, it showed as "The operation couldn't be completed. (Aere_Browser.AgentError error 1.)".
        let text = (error as? AgentError)?.description ?? (error as? LocalizedError)?.errorDescription
            ?? (error as NSError).localizedDescription
        return String(text.prefix(320))
    }

    /// Agents auto-connected (or tried) this launch: each is tried once, so a failure isn't retried in a loop.
    static var autoTried: Set<AgentConnectTarget> = []
    static func resetForTests() { autoTried = [] }
}
