//
//  AgentPaneKeys.swift
//  Aere Browser
//
//  (M18 Phase 5, acp-client) Per-chat MCP keys for the Agent pane. The pane opens one `AgentSession` per chat and asks
//  for a key (`issueKey`); the launcher puts it in the chat's MCP entry (`AERE_CLIENT_TOKEN`), the `aere mcp` helper sends
//  it in its hello, and `AgentBridgeClient` attaches that connection to the chat's already open session (no consent
//  card: the person started the chat from Aere's own pane; the session's grants, safety and audit are unchanged). Keys
//  are memory only (never defaults, never disk, never logs), single-session, and the chat closing revokes them (open
//  connections end; the session is the pane's to close). A key that was revoked is refused by name ("this chat has
//  ended") instead of falling back to the normal consent path, so a stale helper can't turn into a fresh, unverified
//  client by accident; a key nobody issued is just no key.
//
//  A pane key is shaped like `AgentClientTokens` keys but is never looked up there (and Connect keys are never looked up
//  here): "Always" answers can't apply to a chat key and a chat key can't be "remembered".
//

import AereAgentKit
import CryptoKit
import Foundation

@MainActor
final class AgentPaneKeys: AgentPaneSessionKeying {
    static let shared = AgentPaneKeys()

    /// SHA-256 (hex) of a live key → its session. Only hashes are kept.
    private var liveByHash: [String: AgentSessionID] = [:]
    private var hashBySession: [AgentSessionID: String] = [:]
    private struct Agent { weak var client: (any AgentChatClient)? }
    private var agents: [AgentSessionID: Agent] = [:]
    /// Hashes of revoked keys (the last 2,000), so a stale helper gets a clear refusal.
    private var revoked: [String] = []
    private static let maxRevoked = 2000

    private init() {}

    private static func hash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: AgentPaneSessionKeying

    func issueKey(for session: AgentSessionID) -> String {
        if hashBySession[session] != nil { revokeKey(for: session) }
        let key = AgentClientTokens.newToken()
        let hash = Self.hash(key)
        liveByHash[hash] = session
        hashBySession[session] = hash
        return key
    }

    func session(forKey key: String?) -> AgentSessionID? {
        guard let key = AgentClientTokens.validated(key) else { return nil }
        return liveByHash[Self.hash(key)]
    }

    func noteAgent(_ client: (any AgentChatClient)?, of session: AgentSessionID) { agents[session] = Agent(client: client) }

    /// The program the session's key was made for, while it runs. Not only chats have one: the memory's tidy does too.
    func agentProcessIdentifier(of session: AgentSessionID) -> pid_t? {
        agents[session]?.client?.processIdentifier.flatMap { $0 > 0 ? $0 : nil }
    }

    func revokeKey(for session: AgentSessionID) {
        agents[session] = nil
        if let hash = hashBySession.removeValue(forKey: session) {
            liveByHash[hash] = nil
            revoked.append(hash)
            if revoked.count > Self.maxRevoked { revoked.removeFirst(revoked.count - Self.maxRevoked) }
        }
        for server in AgentMCPServer.liveServers where server.paneSessionID == session { server.endConnection() }
    }

    /// (#1720) Agents were switched off: every key is revoked (their connections end with the socket anyway).
    func revokeAll() {
        for session in Array(hashBySession.keys) { revokeKey(for: session) }
    }

    // MARK: The bridge's questions

    /// True when `key` is a key this launch issued (live or revoked).
    func isPaneKey(_ key: String?) -> Bool {
        guard let key = AgentClientTokens.validated(key) else { return false }
        let hash = Self.hash(key)
        return liveByHash[hash] != nil || revoked.contains(hash)
    }

    func isRevoked(_ key: String?) -> Bool {
        guard let key = AgentClientTokens.validated(key) else { return false }
        let hash = Self.hash(key)
        return liveByHash[hash] == nil && revoked.contains(hash)
    }

    /// Tests: how many keys are live.
    var liveKeyCount: Int { liveByHash.count }

    /// Tests: whether `session` holds a live key.
    func hasLiveKey(for session: AgentSessionID) -> Bool { hashBySession[session] != nil }

    func resetForTests() {
        for session in Array(hashBySession.keys) { revokeKey(for: session) }
        liveByHash = [:]
        hashBySession = [:]
        revoked = []
    }
}
