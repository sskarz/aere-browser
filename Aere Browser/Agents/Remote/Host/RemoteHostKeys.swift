//
//  RemoteHostKeys.swift
//  Aere Browser
//
//  (iPhone, 2026-12-29) Settings ▸ AI Agents ▸ "Your own keys" for the phone: which there are, a new one, another one, none any more
//  (docs/features/iphone-app.md). A key only comes in: it is tried with its service, goes into this Mac's Keychain, and no phone ever gets one
//  back. OpenCode has one for each service; Claude Code, Codex and Antigravity are signed in with one (`AgentOwnKey`).
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostKeys {
    /// As they were last read (listing them asks the person nothing). Missing: not yet.
    private static var shown: [AgentPaneAgentKind: RemoteKeys] = [:]
    private static var isAsking = false, asksAgain = false
    /// Whose OpenCode keys the phones were shown: a press there means these, whatever window is used here meanwhile.
    private static var shownProfile: UUID?

    static func now(of kind: AgentPaneAgentKind) -> RemoteKeys? { shown[kind] }

    /// Reads them again, and tells the phones that look.
    static func look() async {
        guard !RemoteHost.shared.connections.isEmpty else { return }
        // As the chats a phone begins here.
        if let profile = RemoteHostProjects.profile {
            let rows = await AgentCredentials.shared.keyRows(profileID: profile)
            let profiles = AereAppController.shared.workspace?.visibleProfiles ?? []
            shownProfile = profile
            shown[.opencode] = RemoteKeys(services: services(rows), profile: profiles.count > 1 ? profiles.first { $0.id == profile }?.name : nil)
        }
        for kind in AgentOwnKey.kinds where AgentOwnKey.isHandedOver(to: kind) {
            let info = await AgentCredentials.shared.ownKeyInfo(of: kind)
            shown[kind] = signIn(kind, row: info.flatMap { info in AgentOwnKey.service(of: kind).map { .init(service: $0, info: info, agent: kind) } })
        }
        say()
        // Codex keeps its own, and has to be started to say so. One question at a time.
        asksAgain = isAsking
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        repeat {
            asksAgain = false
            let answer = await AgentCredentials.shared.codexAccount()
            shown[.codex] = if case .state(let state) = answer { codex(state) } else { nil }
        } while asksAgain
        say()
    }

    private static func say() {
        for connection in RemoteHost.shared.connections { connection.saySettings() }
    }

    static func codex(_ state: CodexAccountState) -> RemoteKeys {
        var keys = RemoteKeys(services: [.init(id: AgentKeyService.openai.rawValue, name: AgentKeyService.openai.title)], isSignIn: true)
        switch state {
        case .apiKey: keys.services[0].shown = "Kept by Codex"
        case .chatGPT: keys.services[0].endsSignIn = "ChatGPT"
        case .signedOut, .other: break
        }
        return keys
    }

    private static func signIn(_ kind: AgentPaneAgentKind, row: AgentCredentials.KeyRow?) -> RemoteKeys? {
        guard let service = AgentOwnKey.service(of: kind) else { return nil }
        return RemoteKeys(services: [.init(id: service.rawValue, name: service.title, shown: row?.shown, problem: row?.lastCheck.flatMap(problem))], isSignIn: true)
    }

    /// In the order of the Mac's own menu. A phone has no browser to connect OpenRouter in for this Mac, so there its key is pasted.
    static func services(_ rows: [AgentCredentials.KeyRow]) -> [RemoteKeys.Service] {
        [AgentKeyService.openrouter, .openrouterKey, .anthropic, .openai, .gemini, .local].compactMap { service in
            let row = rows.first { $0.service == service }
            switch service {
            case .openrouter where row == nil: return nil
            // Connected already: OpenCode takes that one first.
            case .openrouterKey where row == nil && rows.contains { $0.service == .openrouter }: return nil
            default: break
            }
            let name = switch service {
            case .openrouterKey: rows.contains { $0.service == .openrouter } ? service.title : AgentKeyService.openrouter.title
            case .local: row?.serverTitle ?? "Your own server"
            default: service.title
            }
            return .init(id: service.rawValue, name: name, shown: row?.shown, problem: row?.lastCheck.flatMap(problem),
                         isAddress: service == .local ? true : nil, isOnlyThere: service == .openrouter ? true : nil)
        }
    }

    private static func problem(_ result: AgentServiceCheckResult) -> String? {
        switch result {
        case .works, .models: nil
        case .refused: "Refused"
        case .notRunning: "Not running"
        case .problem: "Not checked"
        }
    }

    static func change(_ change: RemoteKeyChange) async -> RemoteKeyAnswer {
        if let answer = await changeSignIn(change) { return answer }
        guard let profile = shownProfile ?? RemoteHostProjects.profile else { return .init(problem: "Aere has no window open on that Mac.") }
        guard AereAppController.shared.workspace?.visibleProfiles.contains(where: { $0.id == profile }) != false else {
            await look()
            return .init(problem: "These keys\u{2019} profile isn\u{2019}t there any more.")
        }
        let credentials = AgentCredentials.shared
        switch change {
        case .remove(let agent, let id):
            guard agent == AgentPaneAgentKind.opencode.rawValue, let service = AgentKeyService(rawValue: id) else { return .init(problem: notPossible) }
            await credentials.remove(service.option, profileID: profile)
            await look()
            // (It may have been gone already.)
            return .init(problem: shown[.opencode]?.kept.contains { $0.id == id } == true ? "It couldn\u{2019}t be removed." : nil)
        case .put(let agent, let id, let key, let address, let isSure):
            guard agent == AgentPaneAgentKind.opencode.rawValue, let service = AgentKeyService(rawValue: id), service != .openrouter else { return .init(problem: notPossible) }
            let outcome: AgentCredentials.AddOutcome
            if service == .local {
                let was = await credentials.keyRows(profileID: profile).first { $0.service == .local }
                // At this Mac an empty field keeps the key that is saved. Reading it asks for Touch ID on this Mac's screen, where nobody may be.
                if key?.isEmpty != false, was?.info.metadata["hasKey"] == "1" { return .init(problem: "This server has a key. Paste it again too.") }
                let server = address.flatMap(AgentAccountCatalog.normalizedLocalURL).flatMap(AgentLocalServer.matching)
                outcome = await credentials.addAddressOutcome(address ?? "", label: server?.rawValue ?? "other", profileID: profile, key: key, saveAnyway: isSure == true)
            } else {
                outcome = await credentials.addKeyOutcome(key ?? "", service: service, profileID: profile, saveAnyway: isSure == true)
            }
            if outcome == .saved { await look() }
            return answer(outcome)
        }
    }

    private static func answer(_ outcome: AgentCredentials.AddOutcome) -> RemoteKeyAnswer {
        switch outcome {
        case .saved: .init()
        case .notSaved(let why): .init(problem: why)
        case .unsure(let why): .init(problem: why, mayInsist: true)
        case .cancelled: .init(problem: "It wasn\u{2019}t saved.")
        }
    }

    /// Of an agent that is signed in with its key. Nil: it isn't one.
    private static func changeSignIn(_ change: RemoteKeyChange) async -> RemoteKeyAnswer? {
        let (agent, id) = switch change {
        case .put(let agent, let id, _, _, _), .remove(let agent, let id): (agent, id)
        }
        guard let kind = AgentPaneAgentKind(rawValue: agent), let service = AgentOwnKey.service(of: kind) else { return nil }
        guard id == service.rawValue else { return .init(problem: notPossible) }
        guard AgentSignInSheetController.current?.kind != kind else { return .init(problem: "\(AereAgent(kind: kind).displayName) is being signed in on that Mac right now.") }
        // (Both read the keys again themselves: `RemoteHostSignIns.keyChanged`.)
        switch change {
        case .put(_, _, let key, _, let isSure): return answer(await AgentCredentials.shared.addOwnKey(key ?? "", of: kind, saveAnyway: isSure == true))
        case .remove: return .init(problem: await AgentCredentials.shared.removeOwnKey(of: kind) ? nil : "It couldn\u{2019}t be removed.")
        }
    }

    private static let notPossible = "That can\u{2019}t be set there."
}
