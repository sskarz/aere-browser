//
//  RemoteHostOptions.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) Model, mode and thinking of a chat, for the phone that picks them (docs/features/iphone-app.md). The lists are the
//  agent's own: for a new chat the one it sent last (`AgentPaneOptionsMemory`), for one that is there what its chips show here.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostOptions {
    /// `usual`: also the mode that chats begun here start in, where a phone has to be asked first (`RemoteOption.usual`).
    static func wire(_ options: [AgentChatConfigOption], of kind: AgentPaneAgentKind, usual saysUsual: Bool = false) -> [RemoteOption] {
        let agent = kind, permission = AgentPanePermissionDefault.option(in: options)?.id
        let usual = AgentPanePermissionDefault.option(in: AgentPaneOptionsMemory.predicted(for: kind, mustAsk: true))?.currentValue
        return options.compactMap { option in
            guard option.isBoolean || !option.choices.isEmpty else { return nil }
            let line = option.description.map { AgentAttentionCaption.singleLine($0, limit: 160) }
            if option.isBoolean {
                let value = option.currentValue == "true" ? "true" : "false"
                let choices = [RemoteOption.Choice(value: "false", name: "Off"), RemoteOption.Choice(value: "true", name: "On")]
                return RemoteOption(id: option.id, name: option.name, kind: "option", value: value, choices: choices, isBoolean: true, line: line)
            }
            let rawCategory = option.category?.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind: String
            if option.isModel {
                kind = "model"
            } else if option.id == permission {
                kind = "mode"
            } else if let rawCategory, !rawCategory.isEmpty, rawCategory != "mode" {
                kind = rawCategory
            } else {
                kind = "option"
            }
            var choices = option.grouped.prefix(RemoteOption.maxChoices).map { choice in
                RemoteOption.Choice(value: choice.value, name: choice.name, line: choice.description.map { AgentAttentionCaption.singleLine($0, limit: 160) }, group: choice.group,
                                    onlyThere: kind != "mode" || AgentPanePermissionDefault.mayBePickedFromAfar(choice, usual: usual) ? nil : true, pay: choice.pay,
                                    supportedEfforts: choice.supportedEfforts, defaultEffort: choice.defaultEffort)
            }
            // What it is on is never the one that was left out.
            if !choices.contains(where: { $0.value == option.currentValue }) {
                choices.insert(RemoteOption.Choice(value: option.currentValue, name: option.currentName, onlyThere: kind == "mode" ? true : nil, pay: option.currentPay), at: 0)
            }
            let here = saysUsual && kind == "mode" ? usualOnlyHere(of: agent, in: option) : nil
            return RemoteOption(id: option.id, name: option.name, kind: kind, value: option.currentValue, choices: choices, usual: here, line: line)
        }
    }

    /// The mode the person's new chats with this agent start in, if it is one that a phone's don't start in by themselves.
    static func usualOnlyHere(of kind: AgentPaneAgentKind, in option: AgentChatConfigOption) -> String? {
        let usual = AgentPanePermissionDefault.usual(for: kind, in: option)
        return usual == AgentPanePermissionDefault.usual(for: kind, in: option, mustAsk: true) ? nil : usual
    }

    /// Why a new chat can't be set up like that. What it offers may have changed since the phone heard it: without a model that is gone it only
    /// answers differently, but without the mode the person picked it could do more than they meant.
    /// `isSure`: the person was warned of a mode that may ask nothing.
    static func problem(with picks: [String: String], isSure: Bool, in offered: [RemoteOption], agent: String) -> String? {
        for option in offered { if let value = picks[option.id], option.takes(value), !RemotePhoneLimits.mayPick(value, for: option, isSure: isSure) { return RemotePhoneLimits.onlyOnTheMac } }
        let isModeGone = if let mode = offered.first(where: { $0.kind == "mode" }) { picks[mode.id].map { !mode.takes($0) } ?? false }
            else { picks.keys.contains { id in !offered.contains { $0.id == id } } }
        return isModeGone ? "\(agent) doesn\u{2019}t offer that mode any more. Pick again in a new chat." : nil
    }

    // MARK: An agent nobody opened here yet

    /// Being asked what they offer, or about to be.
    private(set) static var asking: Set<AgentPaneAgentKind> = []
    /// Their unseen chat is open, or about to be: longer than `asking`, while one hasn't said what pays yet.
    private(set) static var open: Set<AgentPaneAgentKind> = []
    private static var toAsk: [AgentPaneAgentChoice] = []
    private static var tries: [AgentPaneAgentKind: (times: Int, last: Date)] = [:]
    /// Those that said they aren't signed in.
    private static var signedOut: Set<AgentPaneAgentKind> = []
    /// Last time a silent TTL refresh attempted each harness (prevents repeated background spawns).
    private static var lastRefreshAttempt: [AgentPaneAgentKind: Date] = [:]
    static let refreshCooldown: TimeInterval = 60
    /// (Tests) Off there, so that no agent starts that the test didn't start.
    static var asksInTests = false

    /// Aere knows what an agent offers from its last chat here. One that never had a chat on this Mac left the phone with nothing to pick, so it
    /// is started once for its list, two at a time, and closed again with nothing said.
    static func askAgents() async {
        guard asksInTests || !AereBuildIdentity.isTestProcess, let profile = RemoteHostProjects.profile, isDeviceHere else { return }
        // Reading a saved key puts macOS' Touch ID question on this Mac's screen, where nobody may be. OpenCode's list without it would be
        // another one, so that is left to its first chat.
        let readsKeys = await AgentPaneLauncher.readsSavedKeys(profileID: profile)
        let new = RemoteHostProjects.ready.filter { shouldAsk($0.kind) && !asking.contains($0.kind) && !($0.kind == .opencode && readsKeys) }
        guard !new.isEmpty else { return }
        asking.formUnion(new.map(\.kind))
        open.formUnion(new.map(\.kind))
        toAsk += new
        RemoteHost.shared.projectsChanged()
        let second = Task { await askNext(profile) }
        await askNext(profile)
        await second.value
    }

    private static var isDeviceHere: Bool { !RemoteHost.shared.connections.isEmpty }

    /// A list without models is one that came incomplete (Codex' just after the Mac woke). Three tries an hour: some agent may have none
    /// to list, and this Mac may have been without internet.
    private static func shouldAsk(_ kind: AgentPaneAgentKind) -> Bool {
        guard !AgentPaneOptionsMemory.last(for: kind).contains(where: \.isModel) else { return false }
        return tries[kind].map { Date().timeIntervalSince($0.last) > ($0.times < 3 ? 60 : 3600) } ?? true
    }

    private static func askNext(_ profile: UUID) async {
        while !toAsk.isEmpty {
            let choice = toAsk.removeFirst()
            // Nobody waits for it any more, or somebody opened a chat with it meanwhile.
            if isDeviceHere, shouldAsk(choice.kind) { await ask(choice, profile: profile) }
            asking.remove(choice.kind)
            open.remove(choice.kind)
            RemoteHost.shared.projectsChanged()
        }
    }

    private static func ask(_ choice: AgentPaneAgentChoice, profile: UUID) async {
        let times = tries[choice.kind]?.times ?? 0
        tries[choice.kind] = (times < 3 ? times + 1 : 1, Date())
        let chat = await startUnseen(choice, profile: profile)
        // The list comes right behind, if it has one, and the modes may come after the models.
        let end = Date().addingTimeInterval(5)
        func isWhole() -> Bool { chat.configOptions.contains(where: \.isModel) && AgentPanePermissionDefault.option(in: chat.configOptions) != nil }
        while chat.phase == .ready, !isWhole(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        // What pays comes a moment later, or never: the list is there meanwhile.
        if isWhole(), asking.remove(choice.kind) != nil { RemoteHost.shared.projectsChanged() }
        while chat.phase == .ready, AgentPaneOptionsMemory.saysPayLater(choice.kind), isWhole(), !chat.hasSaidWhoPays, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        if AgentPaneSignInMemory.signedOutInSettings.contains(choice.kind) { signedOut.insert(choice.kind) }
        chat.close()
    }

    /// Aere's copy of this agent is another version now, which may list other models: it is asked once more, so that they show in new chats,
    /// projects and on phones before anybody opens one.
    static func askAgain(_ kind: AgentPaneAgentKind) async {
        guard asksInTests || !AereBuildIdentity.isTestProcess, !AgentPaneOptionsMemory.last(for: kind).isEmpty, let profile = RemoteHostProjects.profile,
              let choice = await AgentPaneServices.launcher?.choices().first(where: { $0.kind == kind && $0.isAvailable }) else { return }
        await ask(choice, profile: profile)
        RemoteHost.shared.projectsChanged()
    }

    /// In no window's list: nobody here sees it. It is ready when this returns, or won't be.
    static func startUnseen(_ choice: AgentPaneAgentChoice, profile: UUID) async -> AgentPaneChat {
        let chat = AgentPaneChat(choice: choice, model: choice.models.first)
        chat.homeWindow = RemoteHostActions.pane(for: nil, opensWindow: false)?.browser
        chat.profileID = profile
        chat.isOnlyRead = true
        chat.isUnseen = true
        Task { await chat.start() }
        let end = Date().addingTimeInterval(60)
        while [.idle, .starting].contains(chat.phase), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        return chat
    }

    /// Clears retry backoff, refresh cooldown, and signed-out tracking for `kind` so the next probe runs immediately.
    static func resetRetries(for kind: AgentPaneAgentKind) {
        tries[kind] = nil
        lastRefreshAttempt[kind] = nil
        signedOut.remove(kind)
    }

    /// Returns the subset of `kinds` eligible for a silent background TTL refresh right now.
    /// Excludes signed-out agents, agents already being probed, fresh caches, and those inside `refreshCooldown`.
    static func staleKinds(from kinds: [AgentPaneAgentKind],
                           olderThan ttl: TimeInterval = AgentPaneOptionsMemory.defaultStaleAfter,
                           now: Date = Date()) -> [AgentPaneAgentKind] {
        kinds.filter { kind in
            guard !asking.contains(kind),
                  !AgentPaneSignInMemory.signedOutInSettings.contains(kind),
                  AgentPaneOptionsMemory.isStale(for: kind, olderThan: ttl, now: now) else { return false }
            if let last = lastRefreshAttempt[kind], now.timeIntervalSince(last) < refreshCooldown { return false }
            return true
        }
    }

    /// Silent, throttled background refresh for ready harnesses whose cached options are stale (catches external
    /// CLI sign-ins like `claude login`, `codex login`, `agy acp --login`, `opencode auth login` without reading
    /// any harness config/secret files). Respects `readsSavedKeys` and never spawns processes in XCTest.
    static func refreshStaleAgents(olderThan ttl: TimeInterval = AgentPaneOptionsMemory.defaultStaleAfter,
                                   now: Date = Date()) {
        guard AereSettings.shared.agentsEnabled else { return }
        guard asksInTests || !AereBuildIdentity.isTestProcess, let profile = RemoteHostProjects.profile else { return }
        let candidates = ProjectSpaces.availableKinds.map(Array.init) ?? RemoteHostProjects.ready.map(\.kind)
        let stale = staleKinds(from: candidates, olderThan: ttl, now: now)
        guard !stale.isEmpty else { return }
        for kind in stale {
            lastRefreshAttempt[kind] = now
            asking.insert(kind)
            open.insert(kind)
        }
        Task {
            defer {
                for kind in stale {
                    asking.remove(kind)
                    open.remove(kind)
                }
                broadcastOptions()
            }
            let readsKeys = await AgentPaneLauncher.readsSavedKeys(profileID: profile)
            let choices = await AgentPaneServices.launcher?.choices() ?? []
            for kind in stale {
                guard !(kind == .opencode && readsKeys),
                      !AgentPaneSignInMemory.signedOutInSettings.contains(kind),
                      let choice = choices.first(where: { $0.kind == kind && $0.isAvailable }) else { continue }
                await ask(choice, profile: profile)
                broadcastOptions()
            }
        }
    }

    /// Seeds retry state (tests).
    static func recordRetryForTests(_ kind: AgentPaneAgentKind, times: Int, last: Date = Date(), isSignedOut: Bool = false) {
        tries[kind] = (times, last)
        if isSignedOut { signedOut.insert(kind) }
    }

    static func retryCount(for kind: AgentPaneAgentKind) -> Int { tries[kind]?.times ?? 0 }

    /// Broadcasts the current option lists and settings to every connected Mac or iPhone.
    static func broadcastOptions() {
        for connection in RemoteHost.shared.connections where connection.device != nil {
            connection.sayOptionsOfNewChats()
            connection.saySettings()
        }
        RemoteHost.shared.projectsChanged()
    }

    /// Who is signed in changed on this Mac: the phones hear which agents there are, and one that is signed in now is asked at once.
    static func signInsChanged() {
        for kind in signedOut.subtracting(AgentPaneSignInMemory.signedOutInSettings) {
            resetRetries(for: kind)
            AgentPaneOptionsMemory.forget(of: kind)
        }
        broadcastOptions()
        guard !RemoteHost.shared.connections.isEmpty else { return }
        Task {
            await RemoteHostProjects.lookForAgents()
            await askAgents()
        }
    }

    /// Sign-ins for `kind` changed (e.g. OpenCode Go connected or disconnected): drop the stale cached model list,
    /// reset retry state, immediately re-probe live models (without requiring a dummy chat), and broadcast updates.
    static func signInsChanged(for kind: AgentPaneAgentKind) {
        resetRetries(for: kind)
        AgentPaneOptionsMemory.forget(of: kind)
        broadcastOptions()
        guard asksInTests || !AereBuildIdentity.isTestProcess, let profile = RemoteHostProjects.profile else { return }
        guard !asking.contains(kind) else { return }
        asking.insert(kind)
        open.insert(kind)
        Task {
            defer {
                asking.remove(kind)
                open.remove(kind)
                broadcastOptions()
            }
            await RemoteHostProjects.lookForAgents()
            let readsKeys = await AgentPaneLauncher.readsSavedKeys(profileID: profile)
            guard !(kind == .opencode && readsKeys) else { return }
            var found = RemoteHostProjects.ready.first(where: { $0.kind == kind })
            if found == nil {
                found = await AgentPaneServices.launcher?.choices().first(where: { $0.kind == kind && $0.isAvailable })
            }
            guard let choice = found else { return }
            guard shouldAsk(kind) else { return }
            broadcastOptions()
            await ask(choice, profile: profile)
        }
    }

    static func resetForTests() {
        asking = []
        open = []
        toAsk = []
        tries = [:]
        lastRefreshAttempt = [:]
        signedOut = []
        asksInTests = false
    }

    static func setUp(_ chat: AgentPaneChat, with picks: [String: String], from offered: [RemoteOption]) {
        chat.isBegunElsewhere = true
        for option in offered { if let value = picks[option.id], option.takes(value) { set(value, for: option, in: chat) } }
    }

    private static func set(_ value: String, for option: RemoteOption, in chat: AgentPaneChat) {
        chat.setOption(option.id, value: value)
        if option.kind == "mode" { chat.mustStart(in: value) }
    }

    /// As picked in the chat's own chips. Answered once the agent has taken it, so that a message sent right after it goes with it.
    static func pick(_ value: String, for id: String, isSure: Bool, in chat: AgentPaneChat) async -> String? {
        guard let option = wire(chat.shownOptions, of: chat.choice.kind).first(where: { $0.id == id }), option.takes(value) else { return "This chat doesn\u{2019}t offer that any more." }
        guard RemotePhoneLimits.mayPick(value, for: option, isSure: isSure) else { return RemotePhoneLimits.onlyOnTheMac }
        // As long as an agent may take for it.
        let end = Date().addingTimeInterval(35)
        func isSet() -> Bool { chat.shownOptions.first { $0.id == id }?.currentValue == value }
        // One change at a time.
        while chat.changingOption != nil, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        if !isSet() { set(value, for: option, in: chat) }
        while chat.changingOption != nil, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        RemoteHost.shared.connections.filter { $0.watches(chat.projectKey) }.forEach { $0.sayOptions(of: chat.projectKey) }
        // The next chat with this agent may start with it too.
        RemoteHost.shared.projectsChanged()
        return isSet() ? nil : "\(option.name) couldn\u{2019}t be changed right now."
    }
}
