//
//  AgentChatMemory.swift
//  Aere Browser
//
//  (Managing things) What Aere itself remembers about the agents' chats, beside the few saved ones
//  (`AgentPaneRecentChats`). All are kept in Aere's defaults, per agent and bounded, and hold only the agent's id of the
//  chat (and the name the person gave it, its mode or its profile), never anything said in it:
//
//  - `AgentDeletedChats`: the chats the person deleted. An agent that can't delete its sessions (Antigravity) goes on listing
//    them, so every list in Aere leaves these out, also after a relaunch. Written when the delete is final: until then
//    `AgentChatRemoval.pending` hides the chat, and Undo has nothing to take back here.
//  - `AgentChatNames`: the names the person gave to chats, shown wherever a chat is listed (the agent's own list has only the
//    agent's title for it).
//  - `AgentChatModes`: the permission mode each chat was in last (`AgentPaneChat.keepMode`). An agent starts a reopened
//    session in its own default, so a chat that only planned would come back in Settings' mode for new chats, and act.
//  - `AgentChatProfiles`: whose logins each chat browses with (#2415). The agent's own list of its chats doesn't know.
//

import CryptoKit
import Foundation

/// One id list or map per agent in Aere's defaults.
@MainActor
enum AgentDeletedChats {
    static let defaultsKey = "aere.agentPane.deletedChats"
    /// The newest this many per agent (an id is 36 letters).
    static let maxKept = 1_000

    static func load() -> [String: [String]] {
        AereSettings.shared.defaults.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
    }

    static func contains(_ sessionID: String, kind: AgentPaneAgentKind) -> Bool {
        load()[kind.rawValue]?.contains(sessionID) ?? false
    }

    static func add(_ sessionID: String, kind: AgentPaneAgentKind) {
        guard !sessionID.isEmpty else { return }
        var all = load()
        var list = (all[kind.rawValue] ?? []).filter { $0 != sessionID }
        list.insert(sessionID, at: 0)
        all[kind.rawValue] = Array(list.prefix(maxKept))
        AereSettings.shared.defaults.set(all, forKey: defaultsKey)
    }

    static func clear() { AereSettings.shared.defaults.removeObject(forKey: defaultsKey) }
}

@MainActor
enum AgentChatNames {
    static let defaultsKey = "aere.agentPane.chatNames"
    static let maxKept = 300

    nonisolated private struct Entry: Codable {
        var kind: String
        var id: String
        var name: String
    }

    /// The last bytes read and what they say: every redraw of a list of chats asks.
    private static var read: (data: Data, names: [String: String])?

    private static func entries() -> [Entry] {
        guard let data = AereSettings.shared.defaults.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private static func key(_ kind: String, _ id: String) -> String { "\(kind)|\(id)" }

    /// The name the person gave the chat (nil: none).
    static func name(of sessionID: String, kind: AgentPaneAgentKind) -> String? {
        guard let data = AereSettings.shared.defaults.data(forKey: defaultsKey) else { return nil }
        if read?.data != data {
            read = (data, Dictionary(entries().map { (key($0.kind, $0.id), $0.name) }, uniquingKeysWith: { first, _ in first }))
        }
        return read?.names[key(kind.rawValue, sessionID)]
    }

    /// nil forgets it (the chat was deleted).
    static func set(_ name: String?, of sessionID: String, kind: AgentPaneAgentKind) {
        guard !sessionID.isEmpty else { return }
        let old = entries()
        var list = old.filter { $0.kind != kind.rawValue || $0.id != sessionID }
        if name == nil, list.count == old.count { return }
        if let name { list.insert(Entry(kind: kind.rawValue, id: sessionID, name: name), at: 0) }
        guard let data = try? JSONEncoder().encode(Array(list.prefix(maxKept))) else { return }
        AereSettings.shared.defaults.set(data, forKey: defaultsKey)
    }

    static func clear() { AereSettings.shared.defaults.removeObject(forKey: defaultsKey) }
}

/// One word per chat, the newest `maxKept` chats per agent.
@MainActor
struct AgentChatFacts {
    let defaultsKey: String
    let maxKept: Int

    /// Per agent, the one used last first: a chat's id and the word.
    private func load() -> [String: [[String]]] {
        AereSettings.shared.defaults.dictionary(forKey: defaultsKey) as? [String: [[String]]] ?? [:]
    }

    func value(of sessionID: String, kind: AgentPaneAgentKind) -> String? {
        load()[kind.rawValue]?.first { $0.count == 2 && $0[0] == sessionID }?[1]
    }

    /// nil forgets it (the chat was deleted).
    func set(_ value: String?, of sessionID: String, kind: AgentPaneAgentKind) {
        guard !sessionID.isEmpty else { return }
        var all = load()
        let old = all[kind.rawValue] ?? []
        var list = old.filter { $0.first != sessionID }
        if let value { list.insert([sessionID, value], at: 0) }
        guard list != old else { return }
        all[kind.rawValue] = Array(list.prefix(maxKept))
        AereSettings.shared.defaults.set(all, forKey: defaultsKey)
    }

    func clear() { AereSettings.shared.defaults.removeObject(forKey: defaultsKey) }
}

@MainActor
enum AgentChatModes {
    static let defaultsKey = "aere.agentPane.chatModes"
    /// More than Chats lists (`AgentPaneRecentChats.maxKept`), as projects' threads are among them: a listed chat without its
    /// mode would start in the one of Settings, which may ask less.
    private static let facts = AgentChatFacts(defaultsKey: defaultsKey, maxKept: AgentPaneRecentChats.maxKept * 2)

    /// The agent's own value for the mode.
    static func mode(of sessionID: String, kind: AgentPaneAgentKind) -> String? { facts.value(of: sessionID, kind: kind) }
    static func set(_ mode: String?, of sessionID: String, kind: AgentPaneAgentKind) { facts.set(mode, of: sessionID, kind: kind) }
    static func clear() { facts.clear() }
}

/// What a Codex chat was told last of the person's other Macs (`AgentMachineWork.codexLine`): a hash.
@MainActor
enum AgentChatMacs {
    static let defaultsKey = "aere.agentPane.chatMacs"
    private static let facts = AgentChatFacts(defaultsKey: defaultsKey, maxKept: AgentPaneRecentChats.maxKept * 2)

    private static func print(_ line: String) -> String { SHA256.hash(data: Data(line.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }

    static func knows(_ line: String, _ sessionID: String) -> Bool { facts.value(of: sessionID, kind: .codex) == print(line) }
    static func set(_ line: String?, of sessionID: String) { facts.set(line.map(print), of: sessionID, kind: .codex) }
    /// A session that takes the place of another before anything was said in it.
    static func move(_ sessionID: String, to other: String) {
        facts.set(facts.value(of: sessionID, kind: .codex), of: other, kind: .codex)
        facts.set(nil, of: sessionID, kind: .codex)
    }
    static func clear() { facts.clear() }
}

@MainActor
enum AgentChatProfiles {
    static let defaultsKey = "aere.agentPane.chatProfiles"
    private static let facts = AgentChatFacts(defaultsKey: defaultsKey, maxKept: AgentPaneRecentChats.maxKept * 2)

    static func profile(of sessionID: String, kind: AgentPaneAgentKind) -> UUID? {
        facts.value(of: sessionID, kind: kind).flatMap(UUID.init(uuidString:))
    }
    static func set(_ profileID: UUID?, of sessionID: String, kind: AgentPaneAgentKind) {
        facts.set(profileID?.uuidString, of: sessionID, kind: kind)
    }
    static func clear() { facts.clear() }
}
