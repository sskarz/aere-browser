//
//  AgentClientTokens.swift
//  Aere Browser
//
//  (M18 review round 2026-12-11, #1660) Who an outside agent is, in a form it can't choose: Settings ▸ Agents ▸
//  Connect makes a random key (32 bytes from `SecRandomCopyBytes`, `aere_<base64url>`) and writes it into a file of its
//  own in Aere's folder; the agent's MCP entry (`env.AERE_CLIENT_TOKEN`) and the command-line wrapper next to its skill
//  only say where that file is (`AgentKeyFile`, 2026-12-24); the `aere` helper reads it and sends the key in its hello. Aere keeps only the key's SHA-256 (`agent:<hex>` = the client id) with the name Connect gave it, in the
//  launch's defaults suite (`aere.agents.bridge.clientTokens`), never the key itself. A client with a known key is
//  "verified": its name comes from here, and "Always" on the consent card is stored under its client id. A client
//  without one (or with an unknown one) is unverified: it names itself, sees the card every time and can't be
//  answered "Always".
//
//  Connecting the same agent again (same target, same way in) makes a new key and drops the old one with its
//  "Always" answer. Same-user programs can read the key's file; the key separates agents that
//  were set up from programs that only claim a name, not the user's own programs from each other (the store is
//  writable by them too, docs/features/m18-agent-bridge.md).
//

import AereAgentKit
import CryptoKit
import Foundation
import Security

@MainActor
final class AgentClientTokens {
    /// What Connect wrote a key for.
    struct Entry: Equatable, Sendable {
        /// Who the agent is: `agent:<SHA-256 of its first key, hex>`. A key Aere renews by itself keeps it, so "Always", open
        /// sessions and cards go on.
        var clientID: String
        /// For people: "Claude Code", "Codex (aere command line)", …
        var name: String
        /// `AgentConnectTarget.rawValue` (or a test's own label).
        var target: String
        /// `mcp` (the agent's MCP entry) or `cli` (the command-line wrapper).
        var via: String
        /// `agent:<SHA-256 of this key, hex>`.
        var keyID = ""
        /// Set once `renew` gave the agent another key; this one works until the next launch (`dropReplaced`).
        var replacedAt: Date? = nil
    }

    static let shared = AgentClientTokens()
    static let storeKey = "aere.agents.bridge.clientTokens"
    /// The environment variable the helper reads (and removes from its own environment at once).
    nonisolated static let environmentName = "AERE_CLIENT_TOKEN"
    nonisolated static let clientIDPrefix = "agent:"

    private init() {}

    private var defaults: UserDefaults { AereSettings.shared.defaults }

    // MARK: Keys

    /// A new key: 32 random bytes, base64url without padding, prefixed `aere_`.
    nonisolated static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed (\(status))")
        let text = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "aere_" + text
    }

    /// A key as sent by a helper: `aere_` + 20–100 base64url characters, else nil (treated as no key).
    nonisolated static func validated(_ token: String?) -> String? {
        guard let token, token.hasPrefix("aere_") else { return nil }
        let body = token.dropFirst(5)
        guard (20...100).contains(body.count),
              body.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return token
    }

    /// `agent:<hex SHA-256 of the key>`.
    nonisolated static func clientID(forToken token: String) -> String {
        clientIDPrefix + SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The client id of what an agent's settings hold: a key, or where one is (`AgentKeyFile`). Only for text from those
    /// settings: what a client sends must be the key itself.
    nonisolated static func clientID(inSettings value: String) -> String? {
        AgentKeyFile.key(from: value).map(clientID(forToken:))
    }

    /// True for `agent:` + 64 lower-case hex characters (the only client ids "Always" may be stored under).
    nonisolated static func isTokenClientID(_ id: String) -> Bool {
        guard id.hasPrefix(clientIDPrefix) else { return false }
        let hex = id.dropFirst(clientIDPrefix.count)
        return hex.count == 64 && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    // MARK: The store

    var entries: [Entry] {
        let raw = defaults.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        return raw.compactMap { id, value in
            guard Self.isTokenClientID(id), let name = value["name"] as? String else { return nil }
            return Entry(clientID: value["agent"] as? String ?? id, name: name, target: value["target"] as? String ?? "",
                         via: value["via"] as? String ?? "mcp", keyID: id,
                         replacedAt: (value["replacedAt"] as? Double).map(Date.init(timeIntervalSince1970:)))
        }.sorted { $0.keyID < $1.keyID }
    }

    /// The entry a helper's key belongs to, or nil (no key, a malformed one, or one Aere never issued / dropped).
    func entry(forToken token: String?) -> Entry? {
        guard let token = Self.validated(token) else { return nil }
        let id = Self.clientID(forToken: token)
        return entries.first { $0.keyID == id }
    }

    /// The entry behind what an agent's settings hold (`clientID(inSettings:)`), or nil.
    func entry(inSettings value: String?) -> Entry? {
        guard let id = value.flatMap(Self.clientID(inSettings:)) else { return nil }
        return entries.first { $0.keyID == id }
    }

    /// Key ids of the live keys of `target`, for "is it connected" checks off the main actor.
    func keyIDs(target: String, via: String) -> Set<String> {
        Set(entries.filter { $0.target == target && $0.via == via }.map(\.keyID))
    }

    /// Remembers `token` for `target` / `via` under `name`. The previous key of the same target and way in is dropped
    /// with its "Always" answer (reconnecting rotates the key). Call only after the key was written where the agent
    /// reads it. `file`: where the key is kept, deleted with it.
    @discardableResult
    func register(token: String, name: String, target: String, via: String, file: URL? = nil) -> Entry {
        for old in Set(entries.filter { $0.target == target && $0.via == via }.map(\.clientID)) { revoke(clientID: old) }
        let raw = defaults.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        return store(token: token, name: name, target: target, via: via, file: file, agent: nil, in: raw)
    }

    /// Another key for an agent that stays who it is: Aere changed the key by itself, in the agent's settings or in its file.
    /// An agent that is open still has the old one in memory, so that one works until the next launch.
    func renew(with token: String, name: String, target: String, via: String, file: URL) {
        let mine = entries.filter { $0.target == target && $0.via == via }
        var raw = defaults.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        for old in mine where old.replacedAt == nil { raw[old.keyID]?["replacedAt"] = Date().timeIntervalSince1970 }
        store(token: token, name: name, target: target, via: via, file: file, agent: mine.first?.clientID, in: raw)
    }

    @discardableResult
    private func store(token: String, name: String, target: String, via: String, file: URL?, agent: String?, in raw: [String: [String: Any]]) -> Entry {
        var raw = raw
        let id = Self.clientID(forToken: token)
        var stored: [String: Any] = ["name": name, "target": target, "via": via, "created": Date().timeIntervalSince1970]
        if let file { stored["file"] = file.path }
        if let agent { stored["agent"] = agent }
        raw[id] = stored
        defaults.set(raw, forKey: Self.storeKey)
        return Entry(clientID: agent ?? id, name: name, target: target, via: via, keyID: id)
    }

    /// Drops the keys an earlier launch renewed, except those an agent's settings hold (`inUse`): it wrote them back.
    /// `unread`: agents whose settings couldn't be read, so theirs stay for now.
    func dropReplaced(before date: Date, inUse: Set<String>, exceptOf unread: Set<String>) {
        var raw = defaults.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        let dropped = entries.filter { entry in entry.replacedAt.map { $0 < date } == true && !inUse.contains(entry.keyID) && !unread.contains(entry.target) }
        guard !dropped.isEmpty else { return }
        for entry in dropped { raw[entry.keyID] = nil }
        defaults.set(raw, forKey: Self.storeKey)
    }

    /// Drops an agent's keys (it becomes unverified) and its "Always" answer.
    func revoke(clientID: String) {
        var raw = defaults.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        let dropped = entries.filter { $0.clientID == clientID }
        guard !dropped.isEmpty else { return }
        for entry in dropped {
            Self.deleteFile(of: entry.keyID, raw[entry.keyID])
            raw[entry.keyID] = nil
        }
        defaults.set(raw, forKey: Self.storeKey)
        AgentBridgeConsent.shared.forget(clientID: clientID)
        Self.endConnections(of: [clientID])
    }

    /// Deletes the file a dropped key was kept in, unless it holds a newer one by now.
    private static func deleteFile(of clientID: String, _ stored: [String: Any]?) {
        guard let path = stored?["file"] as? String else { return }
        let file = URL(fileURLWithPath: path)
        if Self.clientID(inSettings: AgentKeyFile.value(for: file)) == clientID { try? FileManager.default.removeItem(at: file) }
    }

    /// (Agents redesign PR 1) Targets Aere no longer connects. Their keys had no row left to disconnect them, so they
    /// are dropped at launch (with their "Always" answers): the agent becomes unverified and meets the consent card.
    /// The agents' own files are not touched.
    static let retiredTargets: Set<String> = ["cursor"]

    /// Drops every key of a retired target; returns how many were dropped. Cheap and idempotent, so it runs each launch.
    @discardableResult
    func revokeRetiredTargets() -> Int {
        let retired = entries.filter { Self.retiredTargets.contains($0.target) }
        for entry in retired { revoke(clientID: entry.clientID) }
        return retired.count
    }

    /// (Review round QA, #1656) A dropped key (rotated by Connect, or revoked) stops working at once, not only for
    /// the next connection: MCP connections that came in with it are closed (their sessions end) and its command-line
    /// session ends.
    static func endConnections(of clientIDs: Set<String>) {
        guard !clientIDs.isEmpty else { return }
        for server in AgentMCPServer.liveServers where server.client.map({ clientIDs.contains($0.clientID) }) == true {
            server.endConnection()
        }
        AgentBridgeCLI.shared.closeSessions(clientIDs: clientIDs)
    }
}
