//
//  RemoteHostKeys.swift
//  Aere Browser
//
//  (iPhone, 2026-12-29) Settings ▸ AI Agents ▸ "Your own keys" for the phone: which there are, a new one, another one, none any more
//  (docs/features/iphone-app.md). A key only comes in: it is tried with its service, goes into this Mac's Keychain, and no phone ever gets one
//  back. OpenCode is the one agent that has any.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostKeys {
    /// As they were last read (listing them asks the person nothing). Nil: not yet.
    private static var shown: RemoteKeys?

    static func now(of kind: AgentPaneAgentKind) -> RemoteKeys? { kind == .opencode ? shown : nil }

    /// Reads them again, and tells the phones that look.
    static func look() async {
        // As the chats a phone begins here.
        guard let profile = RemoteHostProjects.profile else { return }
        let rows = await AgentCredentials.shared.keyRows(profileID: profile)
        let profiles = AereAppController.shared.workspace?.visibleProfiles ?? []
        shown = RemoteKeys(services: services(rows), profile: profiles.count > 1 ? profiles.first { $0.id == profile }?.name : nil)
        for connection in RemoteHost.shared.connections { connection.saySettings() }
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
        guard let profile = RemoteHostProjects.profile else { return .init(problem: "Aere has no window open on that Mac.") }
        let credentials = AgentCredentials.shared
        switch change {
        case .remove(let agent, let id):
            guard agent == AgentPaneAgentKind.opencode.rawValue, let service = AgentKeyService(rawValue: id) else { return .init(problem: notPossible) }
            await credentials.remove(service.option, profileID: profile)
            await look()
            // (It may have been gone already.)
            return .init(problem: shown?.kept.contains { $0.id == id } == true ? "It couldn\u{2019}t be removed." : nil)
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
            switch outcome {
            case .saved:
                await look()
                return .init()
            case .notSaved(let why): return .init(problem: why)
            case .unsure(let why): return .init(problem: why, mayInsist: true)
            case .cancelled: return .init(problem: "It wasn\u{2019}t saved.")
            }
        }
    }

    private static let notPossible = "That can\u{2019}t be set there."
}
