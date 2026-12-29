//
//  OpenCodePayLook.swift
//  AereAgentKit
//
//  (2026-12-27) Who pays for OpenCode's models (docs/features/what-pays.md). Over ACP it doesn't say, so its own local service is asked, as
//  the sign-in sheet does: started with what the chat was started with, two questions, and ended. One look serves every chat that starts
//  within ten minutes, and it is done again when somebody signs in or out here.
//

import Foundation

public actor OpenCodePayLook {
    public static let shared = OpenCodePayLook()
    /// Posted on the main thread.
    public nonisolated static let signInsDidChange = Notification.Name("AereOpenCodeSignInsDidChange")
    static let keptFor: TimeInterval = 600
    /// One that didn't answer may the next time.
    private static let failureKeptFor: TimeInterval = 60

    /// What the answer hangs on. The names of the variables, never what they say.
    private struct Case: Hashable {
        var program: String
        var home: String?
        var variables: Set<String>
        var saved: Set<String>
    }
    /// `pay` nil: this OpenCode can't say (one before 2.0).
    private var known: [Case: (pay: OpenCodePay?, at: Date)] = [:]
    private var looking: [Case: Task<OpenCodePay?, Never>] = [:]
    /// A look that began before a sign-in doesn't count.
    private var turn = 0
    private var followers: [ObjectIdentifier: @Sendable () async -> Void] = [:]

    func pay(for launch: AgentChatLaunch) async -> OpenCodePay? {
        while true {
            let asked = Case(program: launch.executable.path, home: launch.environment["HOME"], variables: launch.setVariables, saved: launch.savedKeyVariables)
            if let known = known[asked], Date().timeIntervalSince(known.at) < (known.pay == nil ? Self.failureKeptFor : Self.keptFor) { return known.pay }
            let turn = turn
            let look = looking[asked] ?? Task.detached {
                let server = OpenCodeSignInServer(program: launch.executable, environment: launch.environment, workingDirectory: launch.workingDirectory)
                let pay = try? await { try await server.start(); return try await server.pay(saved: launch.savedKeyVariables) }()
                await server.close()
                return pay
            }
            looking[asked] = look
            let found = await look.value
            guard turn == self.turn else { continue }
            looking[asked] = nil
            known[asked] = (found, Date())
            return found
        }
    }

    func forget() {
        turn += 1
        known = [:]
        looking = [:]
    }

    /// Every chat that is open hears of it.
    func signInsChanged() async {
        forget()
        await OpenCodeGoLook.shared.forget()
        await MainActor.run { NotificationCenter.default.post(name: Self.signInsDidChange, object: nil) }
        for tell in followers.values { await tell() }
    }

    func follow(_ id: ObjectIdentifier, _ changed: @escaping @Sendable () async -> Void) { followers[id] = changed }
    func unfollow(_ id: ObjectIdentifier) { followers[id] = nil }
}
