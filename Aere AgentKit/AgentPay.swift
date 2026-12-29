//
//  AgentPay.swift
//  AereAgentKit
//
//  (2026-12-27) What pays for a chat: a plan, an API key or a balance. It stands on the model in the message box and over the models it goes
//  for, on the Mac and the iPhone (docs/features/what-pays.md). Only what the agent itself says, or what is known from which variables it was
//  started with. Where neither says it, nothing is shown. Never any part of a key.
//

import Foundation

nonisolated public struct AgentPay: Codable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        /// A subscription.
        case plan
        /// An API key: whoever it belongs to pays for each reply.
        case key
        /// An account that is charged for what is used.
        case balance
        /// Costs nothing.
        case free
    }
    /// `Kind`. A newer Aere may say another one.
    public var kind: String
    /// "Go plan", "API key".
    public var name: String
    /// Where a key comes from: "From your shell".
    public var source: String?

    public init(_ kind: Kind, _ name: String, source: String? = nil) {
        self.kind = kind.rawValue
        self.name = name
        self.source = source
    }

    public var isKey: Bool { kind == Kind.key.rawValue }
    public var isFree: Bool { kind == Kind.free.rawValue }
    /// Charged for what is used, however.
    public var isPerUse: Bool { isKey || kind == Kind.balance.rawValue }

    public static let fromShell = "From your shell"
    public static let savedInAere = "Saved in Aere"
    public static let savedInOpenCode = "Saved in OpenCode"
    public static let savedInCodex = "Saved in Codex"

    /// What stands over models that come together: what pays for those that cost something.
    public static func shared(_ pays: [AgentPay?]) -> AgentPay? {
        let known = pays.compactMap { $0 }, charged = known.filter { !$0.isFree }
        guard known.count == pays.count, let first = charged.first ?? known.first else { return nil }
        return charged.allSatisfy { $0 == first } ? first : nil
    }
}
