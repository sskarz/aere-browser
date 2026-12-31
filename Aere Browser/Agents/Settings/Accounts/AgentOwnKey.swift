//
//  AgentOwnKey.swift
//  Aere Browser
//
//  (2026-12-29, Sanskar: "some people may use the other harnesses with api keys") An API key of the person's own for Claude Code, Codex or
//  Antigravity: another way to be signed in to that agent, beside its subscription. Each takes it in the way it documents, tried with the real
//  programs (docs/features/own-api-keys.md):
//
//    • Codex (0.180.0) keeps it itself: `account/login/start` {type: "apiKey"}, what `codex login --with-api-key` does. It takes the place of
//      the ChatGPT sign-in, and nothing of it is in Aere.
//    • Claude Code (adapter 0.120.1) reads ANTHROPIC_API_KEY when it starts, before its own sign-in. It has no way to keep a pasted key.
//    • Antigravity (1.5.32) takes it in its ACP sign-in `gemini-api-key` (`AgentChatLaunch.signInKey`), for as long as it runs. The variable
//      alone does nothing there.
//
//  For the last two Aere keeps the key in the Keychain, one for each agent on this Mac, and hands it over at every start. Their own sign-in
//  stays, and counts again once the key is removed. The key is read without a question, as the agents' own sign-ins are: a chat may start
//  while nobody sits here. OpenCode has keys of its own, one for each service ("Your own keys", `AgentOpenCodeEnvironment`).
//

import AereAgentKit
import Foundation

nonisolated enum AgentOwnKey {
    /// An agent got a key, another one or none, here or from a phone. `object`: its `AgentPaneAgentKind.rawValue`.
    static let didChange = Notification.Name("aere.agentOwnKey.didChange")

    /// The agents that take one, as Settings lists them.
    static let kinds: [AgentPaneAgentKind] = [.claude, .codex, .antigravity]

    /// Whose key it takes.
    static func service(of kind: AgentPaneAgentKind) -> AgentKeyService? {
        switch kind {
        case .claude: .anthropic
        case .codex: .openai
        case .antigravity: .gemini
        case .copilot, .opencode: nil
        }
    }

    /// Aere keeps it and hands it over at each start.
    static func isHandedOver(to kind: AgentPaneAgentKind) -> Bool { kind == .claude || kind == .antigravity }

    /// The variable the agent reads it from; nil: it goes another way.
    static func variable(of kind: AgentPaneAgentKind) -> String? { kind == .claude ? AgentProvider.anthropic.apiKeyEnvironmentVariable : nil }

    /// The person's own environment names what pays already. That wins, as in Terminal.
    static func isDecided(for kind: AgentPaneAgentKind, by environment: [String: String]) -> Bool {
        kind == .claude && ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"].contains { environment[$0]?.isEmpty == false }
    }
}

/// What the person has to know before they paste one: who is charged, and what becomes of the sign-in there is.
enum AgentOwnKeyWords {
    static func about(_ kind: AgentPaneAgentKind) -> String {
        guard let service = AgentOwnKey.service(of: kind)?.provider.displayName else { return "" }
        let name = AereAgent(kind: kind).displayName
        return kind == .codex ? "\(service) charges you for each use. Codex keeps the key, and signs out of ChatGPT."
            : "\(service) charges you for each use. The key stays in your Keychain, and \(name)’s own sign-in waits until you remove it."
    }
}

extension AgentCredentials {
    /// The listing of `kind`'s own key: no secret. Codex keeps its own (`codexAccount`).
    func ownKeyInfo(of kind: AgentPaneAgentKind) async -> AgentAccountInfo? {
        guard AgentOwnKey.isHandedOver(to: kind) else { return nil }
        let account = AgentAccountCatalog.account(ofAgent: kind.rawValue)
        return await accounts(profileID: AgentAccountCatalog.thisMac).first { $0.account == account }
    }

    func ownKey(of kind: AgentPaneAgentKind) async -> String? {
        guard AgentOwnKey.isHandedOver(to: kind), let service = AgentOwnKey.service(of: kind) else { return nil }
        let account = AgentAccountCatalog.account(ofAgent: kind.rawValue)
        let key = await store.credential(provider: service.provider, account: account, profileID: AgentAccountCatalog.thisMac)?.secret
        return key?.isEmpty == false ? key : nil
    }

    /// Tries `raw` with its service, then `kind` is signed in with it.
    func addOwnKey(_ raw: String, of kind: AgentPaneAgentKind, saveAnyway: Bool = false) async -> AddOutcome {
        guard let service = AgentOwnKey.service(of: kind) else { return .notSaved("This agent can\u{2019}t use an API key.") }
        let name = AereAgent(kind: kind).displayName
        if kind == .codex {
            if let problem = await checked(raw, service: service, saveAnyway: saveAnyway).problem { return problem }
            guard let launch = await codexLaunch() else { return .notSaved("Set up Codex first, then add a key.") }
            if Task.isCancelled { return .cancelled }
            do {
                try await CodexAccount.signIn(launch: launch, key: AgentAccountCatalog.cleanedKey(raw))
            } catch AgentSignInError.badResponse(let why) where !why.isEmpty {
                return .notSaved(why)
            } catch {
                return .notSaved("\(name) didn\u{2019}t take the key. Try again.")
            }
        } else {
            let outcome = await addKeyOutcome(raw, service: service, profileID: AgentAccountCatalog.thisMac,
                                              account: AgentAccountCatalog.account(ofAgent: kind.rawValue), saveAnyway: saveAnyway)
            guard outcome == .saved else { return outcome }
        }
        AgentPaneSignInMemory.set(kind, needsSignIn: false)
        keyChanged(kind)
        return .saved
    }

    /// True: it is gone. Codex is signed out then; the others go on with their own sign-in.
    func removeOwnKey(of kind: AgentPaneAgentKind) async -> Bool {
        guard let service = AgentOwnKey.service(of: kind) else { return false }
        var didSignOut = false
        if kind == .codex {
            // Signed in with ChatGPT meanwhile: that stays. No answer isn't one: it may still have the key.
            guard case .state(let state) = await codexAccount() else { return false }
            guard state == .apiKey else { return true }
            guard let launch = await codexLaunch(), (try? await CodexAccount.signOut(launch: launch)) != nil else { return false }
            RemoteHostOptions.markExplicitSignOut(.codex, true)
            AgentPaneSignInMemory.set(.codex, needsSignIn: true)
            didSignOut = true
        } else {
            _ = await store.remove(provider: service.provider, account: AgentAccountCatalog.account(ofAgent: kind.rawValue), profileID: AgentAccountCatalog.thisMac)
            if await ownKeyInfo(of: kind) != nil { return false }
            // It may never have had an account. (Antigravity doesn't say, only when a chat starts.)
            if kind == .claude, let route = await AgentPaneServices.launcher?.signInRoute(kind), await RemoteHostSignIns.account(route) == .signedOut {
                RemoteHostOptions.markExplicitSignOut(kind, true)
                AgentPaneSignInMemory.set(kind, needsSignIn: true)
                didSignOut = true
            }
        }
        keyChanged(kind, reProbe: !didSignOut)
        return true
    }

    /// The person signed `kind` in with an account on its page, here or from their phone: that one is to pay from now on.
    func forgetOwnKey(of kind: AgentPaneAgentKind) async {
        guard let info = await ownKeyInfo(of: kind) else { return }
        _ = await store.remove(provider: info.provider, account: info.account, profileID: AgentAccountCatalog.thisMac)
        AgentPaneOptionsMemory.forget(of: kind)
        RemoteHostOptions.signInsChanged(for: kind)
        NotificationCenter.default.post(name: AgentOwnKey.didChange, object: kind.rawValue)
        // (Not waited for: Codex is asked too, and the person is waiting.)
        Task { await RemoteHostKeys.look() }
    }

    private func keyChanged(_ kind: AgentPaneAgentKind, reProbe: Bool = true) {
        AgentPaneOptionsMemory.forget(of: kind)
        if reProbe {
            RemoteHostOptions.signInsChanged(for: kind)
        } else {
            RemoteHostOptions.broadcastOptions()
        }
        RemoteHostSignIns.shared.keyChanged(kind)
        NotificationCenter.default.post(name: AgentOwnKey.didChange, object: kind.rawValue)
    }

    /// The agents' own keys as rows of "Your own keys". `codex`: what Codex says about its account, where somebody asked it already.
    func ownKeyRows(codex: CodexAccountState?) async -> [KeyRow] {
        var rows: [KeyRow] = []
        for kind in AgentOwnKey.kinds {
            guard let service = AgentOwnKey.service(of: kind) else { continue }
            if kind == .codex {
                guard codex == .apiKey else { continue }
                rows.append(KeyRow(service: service, info: AgentAccountInfo(provider: service.provider, account: AgentAccountCatalog.account(ofAgent: kind.rawValue),
                                                                            expiresAt: nil, scopes: [], metadata: [:], hasRefreshToken: false), agent: kind))
            } else if let info = await ownKeyInfo(of: kind) {
                rows.append(KeyRow(service: service, info: info, agent: kind))
            }
        }
        return rows
    }
}
