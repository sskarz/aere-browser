//
//  AgentPaneDeferredClient.swift
//  Aere Browser
//
//  (M18 Phase 5, acp-client) The client `AgentPaneLaunching.makeClient` hands out. `makeClient` is synchronous, but what a
//  launch needs is not: a stored key lives in the Keychain behind a confirmation, and the agent's working folder is a
//  fresh temporary one. So the launch is worked out when the chat starts (`start()`), the real client (`ACPClient` /
//  `CodexAppServerClient`) is made then, and its events are passed on. `close()` ends the real client, then runs the
//  cleanup (an agent's temporary folder is removed). Nothing runs before `start()`: no process, no Keychain read.
//

import AereAgentKit
import Foundation

nonisolated final class AgentPaneDeferredClient: AgentChatClient, @unchecked Sendable {
    /// The real client and what to do once it is closed.
    struct Resolved: Sendable {
        var client: any AgentChatClient
        var cleanup: @Sendable () -> Void
    }

    let events: AsyncStream<AgentChatEvent>
    private let continuation: AsyncStream<AgentChatEvent>.Continuation
    private let resolve: @Sendable () async throws -> Resolved
    private let lock = NSLock()
    private var inner: (any AgentChatClient)?
    private var cleanup: (@Sendable () -> Void)?
    private var pump: Task<Void, Never>?
    private var finished = false
    private var closedBeforeStart = false

    init(resolve: @escaping @Sendable () async throws -> Resolved) {
        self.resolve = resolve
        var captured: AsyncStream<AgentChatEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        continuation = captured
    }

    deinit {
        pump?.cancel()
        cleanup?()
        finish(status: nil)
    }

    private func finish(status: Int32?) {
        let first = lock.withLock { () -> Bool in
            if finished { return false }
            finished = true
            return true
        }
        guard first else { return }
        continuation.yield(.exited(status))
        continuation.finish()
    }

    private var current: (any AgentChatClient)? { lock.withLock { inner } }

    /// (Review) The real client's promise, once it is known (a turn only starts after `start()` resolved it). Without
    /// this the wrapper said false for every real agent and the first turn fell back to the quiet-hop guess.
    var sendsTurnEnded: Bool { current?.sendsTurnEnded ?? false }

    /// (Project Spaces, step 1) The real client's program, once started.
    var processIdentifier: Int32? { current?.processIdentifier }

    func start() async throws -> AgentChatAgentInfo { try await start { try await $0.start() } }

    func startForSessions() async throws -> AgentChatAgentInfo { try await start { try await $0.startForSessions() } }

    private func start(_ run: (any AgentChatClient) async throws -> AgentChatAgentInfo) async throws -> AgentChatAgentInfo {
        if lock.withLock({ closedBeforeStart }) { throw AgentChatError.closed }
        let resolved: Resolved
        do {
            resolved = try await resolve()
        } catch {
            finish(status: nil)
            throw error
        }
        // (#1721) close() ran while the launch was being worked out (a Keychain read can take a while): start nothing.
        let abandoned = lock.withLock { () -> Bool in
            if closedBeforeStart { return true }
            inner = resolved.client
            cleanup = resolved.cleanup
            return false
        }
        if abandoned {
            resolved.cleanup()
            finish(status: nil)
            throw AgentChatError.closed
        }
        let continuation = continuation
        let source = resolved.client.events
        pump = Task { [weak self] in
            for await event in source {
                if case .exited(let status) = event {
                    self?.finish(status: status)
                } else {
                    continuation.yield(event)
                }
            }
            self?.finish(status: nil)
        }
        return try await run(resolved.client)
    }

    func newSession(_ options: AgentChatSessionOptions) async throws -> String {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        return try await client.newSession(options)
    }

    func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        return try await client.prompt(content)
    }

    /// (2026-12-17, queueing) Play-test: without this the protocol's default refused every steer, so messages written
    /// while the agent worked only went after the turn.
    func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome {
        guard let client = current else { return .noTurnRunning }
        return await client.steer(content)
    }

    func allowHeld(_ approval: Data) async throws {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        try await client.allowHeld(approval)
    }

    func tell(_ words: String) async throws {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        try await client.tell(words)
    }

    func hasCommandsRunning() async -> Bool? { await current?.hasCommandsRunning() }

    func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {
        await current?.respond(to: requestID, with: answer)
    }

    func cancel() async {
        await current?.cancel()
    }

    func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        return try await client.setConfigOption(id, value: value)
    }

    func changeFolders(_ folders: [URL]) async throws -> AgentChatFolderChange {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        return try await client.changeFolders(folders)
    }

    func listSessions(cursor: String?) async throws -> AgentChatSessionPage {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        return try await client.listSessions(cursor: cursor)
    }

    func deleteSession(_ id: String) async throws {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        try await client.deleteSession(id)
    }

    func loadSession(_ id: String, cwd: String?, options: AgentChatSessionOptions) async throws -> String {
        guard let client = current else { throw AgentChatError.notReady("The agent hasn't started yet.") }
        // (Session history) An Aere chat's own folder that is gone is made again for the reopened session
        // (`AgentChatResumeFolder`). (2026-12-25) It goes again only when nothing is in it: what the agent makes there is the chat's.
        let remade = cwd.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }.flatMap { folder in
            AgentChatResumeFolder.isAereChatFolder(folder) && !FileManager.default.fileExists(atPath: folder.path) ? folder : nil
        }
        let loaded: String
        do {
            loaded = try await client.loadSession(id, cwd: cwd, options: options)
        } catch {
            if let remade { rmdir(remade.path) }
            throw error
        }
        if let remade {
            lock.withLock {
                let earlier = cleanup
                cleanup = {
                    earlier?()
                    rmdir(remade.path)
                }
            }
        }
        return loaded
    }

    func sessionWorkingDirectory() async -> String? {
        await current?.sessionWorkingDirectory()
    }

    /// (Review, resting) Hands over what `close()` would clean up (the temporary folder), so a resting chat keeps its
    /// files and removes them only when it really ends.
    func takeCleanup() -> (@Sendable () -> Void)? {
        lock.withLock {
            let value = cleanup
            cleanup = nil
            return value
        }
    }

    func close() async {
        lock.withLock { closedBeforeStart = true }
        if let client = current { await client.close() }
        await pump?.value
        let done = lock.withLock { () -> (@Sendable () -> Void)? in
            let value = cleanup
            cleanup = nil
            return value
        }
        done?()
        finish(status: nil)
    }
}
