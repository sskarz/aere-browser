//
//  RemoteHostUsage.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) How much of each agent's plan is used, for the phone (docs/features/inkwell.md, "On the iPhone"). The same numbers the
//  Inkwell menu shows, from whichever chat here heard them last. An agent nobody used for a while is asked itself, out of sight and with
//  nothing said to a model.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostUsage {
    /// Posted whenever cached plan usage, asking state, or sign-in status changes (observed by local Mac `All agents` UI).
    static let didChange = Notification.Name("aere.remoteHostUsage.didChange")

    private struct Known {
        var plan: String?
        var limits: [RemoteUsage.Limits]
        var at: Date
        /// It would say them of an account it isn't signed in to (`OpenCodeGoPlan.needsAccount`).
        var needsAccount = false
    }
    private static var known: [AgentPaneAgentKind: Known] = [:]
    /// Being asked, or about to be.
    private static var asking: Set<AgentPaneAgentKind> = []
    private static var toAsk: [AgentPaneAgentChoice] = []
    private static var askedAt: [AgentPaneAgentKind: Date] = [:]
    /// True while a local Mac `All agents` view requested usage (so `askNext` proceeds even with zero remote connections).
    private static var localDemand = false
    /// (Tests) Off there, as `RemoteHostOptions.asksInTests`.
    static var asksInTests = false

    // MARK: What travels

    /// Without the account. What an agent calls it is the plan's name only with these two; another's may be a person's.
    static func wire(_ usage: AgentChatUsage, of kind: AgentPaneAgentKind) -> (plan: String?, limits: [RemoteUsage.Limits]) {
        let limits = usage.pools.filter { !$0.meters.isEmpty }.map { pool in
            RemoteUsage.Limits(id: pool.id, name: pool.label, meters: pool.meters.map { meter in
                RemoteUsage.Meter(id: meter.id, name: meter.label, used: meter.usedPercent.map { $0 / 100 }, text: AgentInkwell.amounts(meter),
                                  resetsAt: meter.resetsAt.map(RemoteUsageText.toTheMinute), isReached: meter.status == "exceeded" ? true : nil)
            })
        }
        let isPlan = kind == .antigravity || (kind == .claude && usage.isSubscription == true)
        return (usage.accountLabel.flatMap { isPlan && !$0.contains("@") ? $0 : nil }, limits)
    }

    /// Nil: nothing is known, and nobody is asking.
    static func limits(of kind: AgentPaneAgentKind) -> RemoteUsage? {
        let isSignedOut = AgentPaneSignInMemory.signedOutInSettings.contains(kind)
            || RemoteHostOptions.explicitlySignedOut.contains(kind)
            || known[kind]?.needsAccount == true
        guard known[kind] != nil || asking.contains(kind) || isSignedOut else { return nil }
        return RemoteUsage(agent: kind.rawValue, plan: known[kind]?.plan, limits: isSignedOut ? [] : (known[kind]?.limits ?? []),
                           isComing: asking.contains(kind) && !isSignedOut ? true : nil, needsSignIn: isSignedOut ? true : nil)
    }

    /// Always returns a snapshot for `All agents` UI (even when nothing has been reported yet).
    static func snapshot(of kind: AgentPaneAgentKind) -> RemoteUsage {
        limits(of: kind) ?? RemoteUsage(agent: kind.rawValue)
    }

    /// A chat's agent `reported` this; `before` is what that chat knew. What only came along unchanged may be older than what another chat heard.
    static func heard(_ reported: AgentChatUsage, before: AgentChatUsage, from kind: AgentPaneAgentKind) {
        // It pays by use now: the plan's limits are another account's.
        if reported.isSubscription == false, before.isSubscription != false, known[kind]?.limits.isEmpty == false { forget(kind); return say() }
        guard reported.pools != before.pools || reported.accountLabel != before.accountLabel else { return }
        let now = wire(reported, of: kind)
        guard !now.limits.isEmpty else { return }
        // The plan's name may come after its limits.
        known[kind] = Known(plan: reported.accountLabel == nil ? known[kind]?.plan : now.plan, limits: now.limits, at: Date())
        say()
    }

    /// Known to have none, so that the phones take theirs away too. It may be asked again at once.
    private static func forget(_ kind: AgentPaneAgentKind) { (known[kind], askedAt[kind]) = (Known(plan: nil, limits: [], at: .distantPast), nil) }

    private static func say() {
        RemoteHost.shared.connections.forEach { $0.sayLimits() }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    // MARK: Asking

    static func shouldAsk(_ kind: AgentPaneAgentKind) -> Bool {
        guard !asking.contains(kind),
              !AgentPaneSignInMemory.signedOutInSettings.contains(kind),
              !RemoteHostOptions.explicitlySignedOut.contains(kind) else { return false }
        // Antigravity keeps a file of every session it opens. A little less than the phone's five minutes: its next question would come too early.
        let wait: TimeInterval = (kind == .antigravity ? 900 : 300) - 60
        return [known[kind]?.at, askedAt[kind]].compactMap { $0 }.max().map { Date().timeIntervalSince($0) >= wait } ?? true
    }

    /// The person looks at usage (on a phone, another Mac, or locally in `All agents`).
    static func askAgents(forLocalUI: Bool = false) async {
        if forLocalUI { localDemand = true }
        // It just started here.
        if RemoteHostProjects.agents == nil { await RemoteHostProjects.lookForAgents() }
        guard asksInTests || !AereBuildIdentity.isTestProcess, let profile = RemoteHostProjects.profile else { return say() }
        let new = RemoteHostProjects.ready.filter { shouldAsk($0.kind) }
        asking.formUnion(new.map(\.kind))
        toAsk += new
        say()
        guard !new.isEmpty else { return }
        // Two at a time.
        let second = Task { await askNext(profile) }
        await askNext(profile)
        await second.value
        if forLocalUI && toAsk.isEmpty { localDemand = false }
    }

    private static func askNext(_ profile: UUID) async {
        while !toAsk.isEmpty {
            let choice = toAsk.removeFirst()
            if localDemand || !RemoteHost.shared.connections.isEmpty { await ask(choice, profile: profile) }
            asking.remove(choice.kind)
            say()
        }
    }

    private static func ask(_ choice: AgentPaneAgentChoice, profile: UUID) async {
        guard !AgentPaneSignInMemory.signedOutInSettings.contains(choice.kind),
              !RemoteHostOptions.explicitlySignedOut.contains(choice.kind) else { return }
        if choice.kind == .opencode { return await askOpenCode() }
        // It is being started for what it offers: never twice at once.
        while RemoteHostOptions.open.contains(choice.kind) { try? await Task.sleep(for: .milliseconds(200)) }
        guard !AgentPaneSignInMemory.signedOutInSettings.contains(choice.kind),
              !RemoteHostOptions.explicitlySignedOut.contains(choice.kind) else { return }
        let start = Date()
        askedAt[choice.kind] = start
        let chat = await RemoteHostOptions.startUnseen(choice, profile: profile)
        // It comes right behind (`heard`). Antigravity opens another session for it first.
        let end = Date().addingTimeInterval(choice.kind == .antigravity ? 30 : 12)
        while chat.phase == .ready, chat.usage.isSubscription != false, known[choice.kind].map({ $0.at < start }) ?? true, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        // The plan's name may come after its limits.
        if chat.phase == .ready, chat.usage.accountLabel == nil { try? await Task.sleep(for: .milliseconds(300)) }
        chat.close()
    }

    /// Without a chat: that would read the person's saved keys, which puts a Touch ID question on this Mac's screen.
    private static func askOpenCode() async {
        askedAt[.opencode] = Date()
        guard case .openCode(let program, let environment, let folder)? = await AgentPaneServices.launcher?.signInRoute(.opencode),
              let plan = await OpenCodeGoLook.shared.plan(program: program, environment: environment, workingDirectory: folder) else { return }
        var usage = AgentChatUsage()
        usage.pools = plan.pool.map { [$0] } ?? []
        known[.opencode] = Known(plan: nil, limits: wire(usage, of: .opencode).limits, at: Date(), needsAccount: plan.needsAccount)
    }

    /// One of OpenCode's accounts was added or taken away: its plan may be another one now.
    static func openCodeAccountsChanged() {
        forget(.opencode)
        askAgain()
    }

    /// Whoever signs in next may be somebody else.
    static func signInsChanged() {
        AgentPaneSignInMemory.signedOutInSettings.forEach(forget)
        askAgain()
    }

    private static func askAgain() {
        say()
        guard RemoteHost.shared.connections.contains(where: \.looksAtUsage) else { return }
        Task {
            await RemoteHostProjects.lookForAgents()
            await askAgents()
        }
    }

    static func resetForTests() {
        known = [:]
        asking = []
        toAsk = []
        askedAt = [:]
        localDemand = false
        asksInTests = false
    }
}
