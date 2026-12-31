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
    /// Thread-safe launch gate passed into detached probes (e.g. `OpenCodeGoLook`) so sign-out cancels right before spawn.
    final class ProbeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = true
        func cancel() { lock.lock(); open = false; lock.unlock() }
        var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return open }
    }

    private struct QueuedProbe {
        var choice: AgentPaneAgentChoice
        var forLocalUI: Bool
        var generation: Int
    }
    private static var known: [AgentPaneAgentKind: Known] = [:]
    /// Being asked, or about to be.
    private static var asking: Set<AgentPaneAgentKind> = []
    private static var toAsk: [QueuedProbe] = []
    private static var askedAt: [AgentPaneAgentKind: Date] = [:]
    /// Monotonic generation per harness, bumped whenever sign-out invalidates in-flight/queued probes.
    private static var probeGenerations: [AgentPaneAgentKind: Int] = [:]
    private static var generationGates: [AgentPaneAgentKind: ProbeGate] = [:]
    /// (Tests) Optional override for the OpenCode Go plan HTTP probe.
    static var openCodePlanProbe: ((URL, [String: String], URL?) async -> OpenCodeGoPlan?)?
    /// (Tests) Exposes whether any queued probe currently carries local UI demand.
    static var hasQueuedLocalDemandForTests: Bool { toAsk.contains(where: \.forLocalUI) }
    /// (Tests) Off there, as `RemoteHostOptions.asksInTests`.
    static var asksInTests = false

    private static func gate(for kind: AgentPaneAgentKind, generation: Int) -> ProbeGate {
        if let existing = generationGates[kind], existing.isOpen, probeGenerations[kind, default: 0] == generation {
            return existing
        }
        let fresh = ProbeGate()
        if !stillAllowed(kind, generation: generation) { fresh.cancel() }
        generationGates[kind] = fresh
        return fresh
    }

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
        let isSignedOut = isBlocked(kind) || known[kind]?.needsAccount == true
        guard known[kind] != nil || asking.contains(kind) || isSignedOut else { return nil }
        if isSignedOut {
            return RemoteUsage(agent: kind.rawValue, plan: nil, limits: [], isComing: nil, needsSignIn: true)
        }
        return RemoteUsage(agent: kind.rawValue, plan: known[kind]?.plan, limits: known[kind]?.limits ?? [],
                           isComing: asking.contains(kind) ? true : nil, needsSignIn: nil)
    }

    static func isBlocked(_ kind: AgentPaneAgentKind) -> Bool {
        AgentPaneSignInMemory.signedOutInSettings.contains(kind) || RemoteHostOptions.explicitlySignedOut.contains(kind)
    }

    static func stillAllowed(_ kind: AgentPaneAgentKind, generation: Int) -> Bool {
        !isBlocked(kind) && probeGenerations[kind, default: 0] == generation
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
        guard !asking.contains(kind), !isBlocked(kind) else { return false }
        // Antigravity keeps a file of every session it opens. A little less than the phone's five minutes: its next question would come too early.
        let wait: TimeInterval = (kind == .antigravity ? 900 : 300) - 60
        return [known[kind]?.at, askedAt[kind]].compactMap { $0 }.max().map { Date().timeIntervalSince($0) >= wait } ?? true
    }

    /// Invalidates queued/in-flight probes and clears cached account-derived usage when a harness is signed out.
    static func invalidateSignOut(_ kind: AgentPaneAgentKind) {
        probeGenerations[kind, default: 0] += 1
        generationGates.removeValue(forKey: kind)?.cancel()
        asking.remove(kind)
        toAsk.removeAll { $0.choice.kind == kind }
        forget(kind)
        say()
    }

    /// The person looks at usage (on a phone, another Mac, or locally in `All agents`).
    static func askAgents(forLocalUI: Bool = false) async {
        // It just started here.
        if RemoteHostProjects.agents == nil { await RemoteHostProjects.lookForAgents() }
        guard asksInTests || !AereBuildIdentity.isTestProcess, let profile = RemoteHostProjects.profile else { return say() }
        if forLocalUI {
            for index in toAsk.indices { toAsk[index].forLocalUI = true }
        }
        let new = RemoteHostProjects.ready.filter { shouldAsk($0.kind) }
        asking.formUnion(new.map(\.kind))
        for choice in new {
            toAsk.append(QueuedProbe(choice: choice, forLocalUI: forLocalUI, generation: probeGenerations[choice.kind, default: 0]))
        }
        say()
        guard !new.isEmpty else { return }
        // Two at a time.
        let second = Task { await askNext(profile) }
        await askNext(profile)
        await second.value
    }

    private static func askNext(_ profile: UUID) async {
        while !toAsk.isEmpty {
            let item = toAsk.removeFirst()
            let kind = item.choice.kind
            if (item.forLocalUI || !RemoteHost.shared.connections.isEmpty), stillAllowed(kind, generation: item.generation) {
                await ask(item.choice, profile: profile, generation: item.generation)
            }
            if probeGenerations[kind, default: 0] == item.generation { asking.remove(kind) }
            say()
        }
    }

    static func ask(_ choice: AgentPaneAgentChoice, profile: UUID, generation: Int? = nil) async {
        let gen = generation ?? probeGenerations[choice.kind, default: 0]
        guard stillAllowed(choice.kind, generation: gen) else { return }
        if choice.kind == .opencode { return await askOpenCode(generation: gen) }
        // It is being started for what it offers: never twice at once.
        while RemoteHostOptions.open.contains(choice.kind) {
            guard stillAllowed(choice.kind, generation: gen) else { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard stillAllowed(choice.kind, generation: gen) else { return }
        let start = Date()
        askedAt[choice.kind] = start
        let chat = await RemoteHostOptions.startUnseen(choice, profile: profile, canLaunch: { stillAllowed(choice.kind, generation: gen) })
        // It comes right behind (`heard`). Antigravity opens another session for it first.
        let end = Date().addingTimeInterval(choice.kind == .antigravity ? 30 : 12)
        while chat.phase == .ready, stillAllowed(choice.kind, generation: gen), chat.usage.isSubscription != false,
              known[choice.kind].map({ $0.at < start }) ?? true, Date() < end {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // The plan's name may come after its limits.
        if chat.phase == .ready, stillAllowed(choice.kind, generation: gen), chat.usage.accountLabel == nil {
            try? await Task.sleep(for: .milliseconds(300))
        }
        chat.close()
    }

    /// Without a chat: that would read the person's saved keys, which puts a Touch ID question on this Mac's screen.
    private static func askOpenCode(generation: Int) async {
        guard stillAllowed(.opencode, generation: generation) else { return }
        askedAt[.opencode] = Date()
        guard case .openCode(let program, let environment, let folder)? = await AgentPaneServices.launcher?.signInRoute(.opencode) else { return }
        // Re-check right at the last app-controlled boundary before calling the probe.
        guard stillAllowed(.opencode, generation: generation) else { return }
        let gate = gate(for: .opencode, generation: generation)
        let plan: OpenCodeGoPlan?
        if let openCodePlanProbe {
            plan = await openCodePlanProbe(program, environment, folder)
        } else {
            plan = await OpenCodeGoLook.shared.plan(program: program, environment: environment, workingDirectory: folder,
                                                    canStart: { gate.isOpen })
        }
        guard stillAllowed(.opencode, generation: generation), let plan else { return }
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
        AgentPaneSignInMemory.signedOutInSettings.union(RemoteHostOptions.explicitlySignedOut).forEach(invalidateSignOut)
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
        probeGenerations = [:]
        generationGates.values.forEach { $0.cancel() }
        generationGates = [:]
        openCodePlanProbe = nil
        asksInTests = false
    }
}
