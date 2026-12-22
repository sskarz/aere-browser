//
//  ProjectToolSignIn.swift
//  Aere Browser
//
//  (Project sign-in, 2026-12-22) The person's sign-ins to a project's tools at web addresses: one account for each tool of each
//  project, so two projects can use the same service as two people. How a sign-in works is `ProjectToolOAuth`; this keeps them.
//
//    - It starts only with a press of Sign In. The service's page opens in a tab of Aere.
//    - All of it is in the Keychain (`ProjectToolKeyPart.signIn`), and leaves it with the tool. `tools.json` says only that there
//      is one (`ProjectTool.SignIn`).
//    - What renews it never leaves Aere. The helper that talks to the tool gets the token of the moment, and asks for the next
//      when that one is refused. One renewal at a time for each tool: a service gives each renewal key out once, so two at once
//      would end the sign-in.
//

import AereAgentKit
import Foundation

@MainActor
enum ProjectToolSignIn {
    /// (Tests) Stands in for the whole of it.
    static var testSignIn: ((URL) async throws -> ProjectToolAccount)?

    private static var running: [UUID: (attempt: UUID, task: Task<ProjectToolAccount, any Error>)] = [:]
    private static var renewals: [UUID: Task<ProjectToolAccount, any Error>] = [:]
    /// Renewed, but not in the Keychain: it couldn't be written, or the tool was just taken out (Undo has it then).
    private static var held: [UUID: ProjectToolAccount] = [:]

    /// The page is open, and the person hasn't finished.
    static func isRunning(_ id: UUID) -> Bool { running[id] != nil }

    static func cancel(_ id: UUID) { running[id]?.task.cancel() }

    /// The address the tool is at, as it is reached.
    private static func address(of tool: ProjectTool, in project: UUID) async -> URL? {
        guard tool.isWeb, let keys = tool.keyNames.isEmpty ? [:] : await ProjectKit.keys.keys(of: tool.id, project: project),
              case .web(let url, _, _)? = tool.launch(keys: keys, searchPath: nil) else { return nil }
        return url
    }

    /// Signs in to a tool of the project, from the press to the Keychain. `open` shows the page. Throws `ProjectToolSignInError`.
    static func run(_ id: UUID, in project: UUID, open: @escaping @MainActor @Sendable (URL) -> Void) async throws {
        guard let tool = ProjectKit.tool(id, in: project), let address = await address(of: tool, in: project) else {
            throw ProjectToolSignInError.failed("Aere couldn’t read where this tool is.")
        }
        cancel(id)
        let attempt = UUID(), wanted = tool.signIn
        let old = await account(of: id, in: project).flatMap { $0 }
        let task = Task<ProjectToolAccount, any Error> {
            if let testSignIn { return try await testSignIn(address) }
            return try await ProjectToolOAuth.signIn(to: address, challenge: .init(metadata: wanted?.metadata, scope: wanted?.scope),
                                                     keeping: old?.scope) { url in await open(url) }
        }
        running[id] = (attempt, task)
        ProjectSpaces.changed()
        defer {
            if running[id]?.attempt == attempt { running[id] = nil }
            ProjectSpaces.changed()
        }
        let made = try await task.value
        // (That took as long as the person took.)
        func isStill() -> Bool { ProjectKit.tool(id, in: project).map { $0.target == tool.target && $0.plugin == tool.plugin } ?? false }
        await settle(id)
        guard isStill(), running[id]?.attempt == attempt else {
            await ProjectToolOAuth.end(made)
            throw ProjectToolSignInError.failed("The tool changed while you were signing in. Try again.")
        }
        guard await ProjectKit.keys.save(made.fields, of: id, project: project, part: .signIn) else {
            await ProjectToolOAuth.end(made)
            throw ProjectToolSignInError.failed(ProjectKit.keyFailure)
        }
        held[id] = nil
        guard isStill() else {
            await ProjectKit.keys.save([:], of: id, project: project, part: .signIn)
            throw ProjectToolSignInError.failed("The tool changed while you were signing in. Try again.")
        }
        ProjectKit.noteSignedIn(id, in: project)
        if let old { Task { await ProjectToolOAuth.end(old) } }
    }

    /// Forgets the sign-in here, and tells the service.
    static func signOut(of id: UUID, in project: UUID) async {
        cancel(id)
        await settle(id)
        let old = await account(of: id, in: project).flatMap { $0 }
        await ProjectKit.keys.save([:], of: id, project: project, part: .signIn)
        held[id] = nil
        ProjectKit.noteSignedOut(id, in: project)
        if let old { Task { await ProjectToolOAuth.end(old) } }
    }

    // MARK: Using it

    /// Nil: the Keychain can't be read. Nil inside: there is none.
    private static func account(of id: UUID, in project: UUID) async -> ProjectToolAccount?? {
        if let account = held[id] { return account }
        guard let fields = await ProjectKit.keys.keys(of: id, project: project, part: .signIn) else { return nil }
        return .some(ProjectToolAccount(fields: fields))
    }

    /// What the tool at `url` is reached with; nil: the person isn't signed in to it. Renews it when it is about to run out, or when it
    /// is the one the tool `refused`. Throws `ProjectToolSignInError`.
    static func account(for tool: ProjectTool, at url: URL, in project: UUID, refused: String? = nil) async throws -> ProjectToolAccount? {
        guard tool.signIn?.isDone == true else { return nil }
        guard let found = await account(of: tool.id, in: project) else {
            throw ProjectToolSignInError.failed("Aere couldn’t read your sign-in from your Keychain.")
        }
        // Never to another address than the one the person signed in to.
        guard let account = found, account.address == url.absoluteString else {
            ProjectKit.noteSignedOut(tool.id, in: project)
            return nil
        }
        let isRefused = account.stamp == refused, left = account.expiresAt?.timeIntervalSinceNow ?? .infinity
        guard isRefused || left < (account.refreshToken == nil ? 0 : 120) else { return account }
        do {
            return try await renewed(account, of: tool.id, in: project)
        } catch let error as ProjectToolSignInError {
            if case .signedOut = error {
                ProjectKit.noteSignedOut(tool.id, in: project)
                await ProjectKit.keys.save([:], of: tool.id, project: project, part: .signIn)
                held[tool.id] = nil
            } else if !isRefused, left > 0 {
                return account
            }
            throw error
        }
    }

    private static func renewed(_ account: ProjectToolAccount, of id: UUID, in project: UUID) async throws -> ProjectToolAccount {
        if let renewal = renewals[id] { return try await renewal.value }
        let task = Task<ProjectToolAccount, any Error> {
            defer { renewals[id] = nil }
            // (Another chat may have renewed it since it was read.)
            if let now = await self.account(of: id, in: project).flatMap({ $0 }), now.stamp != account.stamp { return now }
            let fresh = try await ProjectToolOAuth.renewed(account)
            // The old one is spent: this is the sign-in from now on, wherever it can be kept.
            held[id] = fresh
            if ProjectKit.tool(id, in: project) != nil, await ProjectKit.keys.save(fresh.fields, of: id, project: project, part: .signIn) {
                if ProjectKit.tool(id, in: project) != nil { held[id] = nil } else { await ProjectKit.keys.save([:], of: id, project: project, part: .signIn) }
            }
            return fresh
        }
        renewals[id] = task
        return try await task.value
    }

    /// Waits for a renewal that is on its way.
    private static func settle(_ id: UUID) async { _ = await renewals[id]?.result }

    // MARK: When the tool goes

    /// For Undo: the sign-in as the Keychain would have it. Nil: that can't be read.
    static func take(_ id: UUID, in project: UUID) async -> [String: String]? {
        cancel(id)
        await settle(id)
        guard let found = await account(of: id, in: project) else { return nil }
        held[id] = nil
        return found?.fields ?? [:]
    }

    static func resetForTests() {
        running.values.forEach { $0.task.cancel() }
        running = [:]
        renewals = [:]
        held = [:]
        testSignIn = nil
    }
}
