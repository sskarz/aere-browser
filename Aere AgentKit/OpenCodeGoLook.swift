//
//  OpenCodeGoLook.swift
//  AereAgentKit
//
//  (2026-12-29) How much of OpenCode's Go plan is used (docs/features/inkwell.md). Over ACP it doesn't say, so its own local service is asked, as
//  for who pays (`OpenCodePayLook`): started, asked, ended. OpenCode asks its website with its own sign-in; Aere sees only the numbers.
//

import Foundation

nonisolated public struct OpenCodeGoPlan: Equatable, Sendable {
    /// Nil: no Go plan, or OpenCode can't say.
    public var pool: AgentChatUsage.Pool?
    /// OpenCode only says it of the account it is signed in to.
    public var hasAccount = false
    /// It isn't signed in to one, though that sign-in ended or Go's key is kept: somebody may miss the limits.
    public var needsAccount = false

    /// For a chat on one of its models.
    var pools: [AgentChatUsage.Pool] {
        if let pool { return [pool] }
        return !hasAccount ? [.init(id: AgentChatUsageParsing.openCodeGoID, label: AgentChatUsageParsing.openCodeGoName, description: "Sign in to OpenCode to see its limits.")] : []
    }
}

public actor OpenCodeGoLook {
    public static let shared = OpenCodeGoLook()
    /// Every chat on Go asks after each reply, and each look starts OpenCode for a moment.
    static let keptFor: TimeInterval = 180
    /// One that didn't answer (no internet) may the next time.
    private static let failureKeptFor: TimeInterval = 60

    private struct Case: Hashable {
        var program: String
        var home: String?
    }
    private var known: [Case: (plan: OpenCodeGoPlan?, began: Date)] = [:]
    private var looking: [Case: (look: Task<OpenCodeGoPlan?, Never>, began: Date)] = [:]
    /// A look that began before a sign-in doesn't count.
    private var turn = 0

    public init() {}

    /// (Tests) Optional override replacing `OpenCodeSignInServer` inside the detached task.
    private var processStarterForTests: (@Sendable (URL, [String: String], URL?) async -> OpenCodeGoPlan?)?
    /// (Tests) Optional suspension point inside the detached task right before the `canStart` launch gate.
    private var beforeLaunchForTests: (@Sendable () async -> Void)?

    public func configureForTests(processStarter: (@Sendable (URL, [String: String], URL?) async -> OpenCodeGoPlan?)? = nil,
                                  beforeLaunch: (@Sendable () async -> Void)? = nil) {
        processStarterForTests = processStarter
        beforeLaunchForTests = beforeLaunch
    }

    /// Nil: it didn't answer, so what it said before stands. `since`: what it said before then is too old.
    /// `canStart`: checked before scheduling AND inside the detached task right before launching OpenCode.
    public func plan(program: URL, environment: [String: String], workingDirectory: URL?, since: Date = .distantPast,
                     canStart: (@Sendable () -> Bool)? = nil) async -> OpenCodeGoPlan? {
        if let canStart, !canStart() { return nil }
        let asked = Case(program: program.path, home: environment["HOME"])
        while true {
            if let canStart, !canStart() { return nil }
            if let known = known[asked], Date().timeIntervalSince(known.began) < (known.plan == nil ? Self.failureKeptFor : Self.keptFor), known.plan == nil || known.began >= since { return known.plan }
            let turn = turn
            let isNew = looking[asked] == nil
            let starter = processStarterForTests
            let beforeLaunch = beforeLaunchForTests
            let now = looking[asked] ?? (Task.detached {
                if let beforeLaunch { await beforeLaunch() }
                if let canStart, !canStart() { return nil }
                if let starter { return await starter(program, environment, workingDirectory) }
                let server = OpenCodeSignInServer(program: program, environment: environment, workingDirectory: workingDirectory)
                var plan: OpenCodeGoPlan?
                if canStart?() != false {
                    plan = try? await {
                        try await server.start()
                        return try await server.goPlan()
                    }()
                }
                await server.close()
                return plan
            }, Date())
            looking[asked] = now
            let found = await now.look.value
            guard turn == self.turn else { continue }
            if looking[asked]?.look == now.look {
                looking[asked] = nil
                // Never cache a cancelled probe's nil result (would suppress legitimate retries after sign-in).
                if canStart?() != false { known[asked] = (found, now.began) }
            }
            if let canStart, !canStart() { return nil }
            // (One that was already running may have asked before `since`.)
            if found == nil || isNew || now.began >= since { return found }
        }
    }

    func forget() {
        turn += 1
        known = [:]
        looking = [:]
    }
}
