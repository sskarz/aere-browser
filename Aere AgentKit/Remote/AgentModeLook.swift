//
//  AgentModeLook.swift
//  AereAgentKit
//
//  (2026-12-27) How freely an agent works in one of its permission modes, as its symbol says it on the Mac and on the phone. The modes and
//  their names are the agent's own; this only reads them. One that says nothing Aere knows has no symbol.
//

import Foundation

nonisolated public enum AgentModeLook: String, CaseIterable, Sendable {
    /// Only looks and plans, or asks before every change.
    case reads
    /// Asks the person.
    case asks
    /// Changes files by itself.
    case edits
    /// Something other than the person looks at what is risky.
    case checks
    /// Asks nothing.
    case free

    /// Before the name of a mode the person made or Aere doesn't know (Codex's permission profiles): that says nothing of what it allows.
    public static let ownProfile = "profile:"

    /// `value` and `name`: the mode's, as the agent lists it.
    public init?(value: String, name: String) {
        if value.hasPrefix(Self.ownProfile) { return nil }
        let words = (value + " " + name).lowercased()
        func has(_ any: [String]) -> Bool { any.contains { words.contains($0) } }
        if has(["bypass", "autopilot", "yolo", "full", "danger", "never", "skip", "unrestricted"]) { self = .free }
        // (Claude Code's "Don't Ask" refuses what isn't allowed already.)
        else if has(["dont", "don't", "don\u{2019}t"]) { return nil }
        else if has(["plan", "read"]) { self = .reads }
        else if has(["accept", "edit"]) { self = .edits }
        else if has(["auto"]) { self = .checks }
        else if has(["default", "ask", "manual"]) { self = .asks }
        else { return nil }
    }

    /// Its symbol: an eye, a hand, a pen, a shield with a tick, an open lock (24 × 24, y down; M, L, C and Z).
    public var drawing: String {
        switch self {
        case .reads: "M2.5 12C5.3 7.6 8.4 5.6 12 5.6C15.6 5.6 18.7 7.6 21.5 12C18.7 16.4 15.6 18.4 12 18.4C8.4 18.4 5.3 16.4 2.5 12ZM12 9.1C13.6 9.1 14.9 10.4 14.9 12C14.9 13.6 13.6 14.9 12 14.9C10.4 14.9 9.1 13.6 9.1 12C9.1 10.4 10.4 9.1 12 9.1"
        case .asks: "M7.7 14.1L7.7 6.2C7.7 4.3 10.6 4.3 10.6 6.2L10.6 10.7M10.6 6.2L10.6 4.6C10.6 2.7 13.5 2.7 13.5 4.6L13.5 10.7M13.5 5.8C13.5 3.9 16.4 3.9 16.4 5.8L16.4 14C16.4 18 14.4 20.7 10.8 20.7C8.2 20.7 6.8 19.5 5.5 17.1L3.9 13.6C3.2 12.2 5 11.1 6 12.1L7.7 14.1"
        case .edits: "M5 19L6 15L16 5L19 8L9 18ZM14 7L17 10"
        case .checks: "M12 3L19.4 5.7L19.4 11.3C19.4 15.8 16.5 19.1 12 21C7.5 19.1 4.6 15.8 4.6 11.3L4.6 5.7ZM8.7 11.9C9.7 12.5 10.5 13.3 11.2 14.4C12.3 12 13.6 10.3 15.4 8.9"
        case .free: "M6 11L18 11C18.8 11 19.4 11.5 19.4 12.3L19.4 19C19.4 19.8 18.8 20.4 18 20.4L6 20.4C5.2 20.4 4.6 19.8 4.6 19L4.6 12.3C4.6 11.5 5.2 11 6 11M7.7 10.8L7.7 7.5C7.7 2.9 14.4 1.8 16 5.9M12 14.6L12 16.9"
        }
    }
}
