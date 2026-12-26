//
//  RemoteSignIn.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-26) Signing an agent in again from the phone, when its sign-in on a Mac ended and nobody is there
//  (docs/features/agent-sign-in-from-iphone.md). The agent on that Mac signs in, as it always does. The phone only opens the page the
//  agent names, in the system's own browser, and hands a code over in one direction or the other. The sign-in itself never travels.
//
//  A phone may start this, not choose it: only for an agent that was signed in on that Mac before.
//

import Foundation

/// An agent whose person can sign it in again from a phone (`RemoteProjects.signIns`).
nonisolated public struct RemoteSignInOffer: Codable, Equatable, Sendable, Identifiable {
    /// `RemoteAgent.kind`.
    public var agent: String
    public var name: String
    /// It is still signed in, and won't be from then on. Nil: it is signed out.
    public var endsAt: Date?
    public var id: String { agent }
    public init(agent: String, name: String, endsAt: Date? = nil) {
        self.agent = agent
        self.name = name
        self.endsAt = endsAt
    }
}

/// What the phone's person does.
nonisolated public enum RemoteSignInAsk: Codable, Equatable, Sendable {
    /// `agent`: one of `RemoteProjects.signIns`.
    case start(agent: String)
    /// One of `RemoteSignIn.Step.choose`.
    case pick(String)
    /// What the page gave them.
    case code(String)
    case stop

    /// Longer than any of the agents' codes.
    public static let maxCodeCharacters = 4_096
}

/// How far one sign-in is. Said again with every step, and once more to a phone that comes back.
nonisolated public struct RemoteSignIn: Codable, Equatable, Sendable {
    /// Made by the phone, one for each start.
    public var run: UUID
    /// `RemoteAgent.kind`.
    public var agent: String
    public var step: Step

    public enum Step: Codable, Equatable, Sendable {
        /// That Mac asks the agent.
        case starting
        /// The agent has accounts with several companies.
        case choose([Choice])
        /// The person's turn, on the agent's own page.
        case page(Page)
        /// The agent looks at the code, or Aere at the account.
        case checking
        /// `account`: whose it is, where the agent says so.
        case done(account: String?)
        /// It was another account than that Mac had, and was signed out again. `was`: shortened, "sa\u{2026}@example.com".
        case otherAccount(was: String?, now: String)
        case failed(String)

        /// Nothing comes after it.
        public var isOver: Bool {
            switch self {
            case .done, .otherAccount, .failed: true
            case .starting, .choose, .page, .checking: false
            }
        }
    }

    public struct Choice: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct Page: Codable, Equatable, Sendable {
        /// Only opened where `RemoteSignInPages` knows it.
        public var address: URL
        /// To be typed in there.
        public var code: String?
        /// The page gives a code, which that Mac waits for.
        public var takesCode: Bool
        /// What the agent said about the last code.
        public var said: String?
        public init(address: URL, code: String? = nil, takesCode: Bool = false, said: String? = nil) {
            self.address = address
            self.code = code
            self.takesCode = takesCode
            self.said = said
        }
    }

    public init(run: UUID, agent: String, step: Step) {
        self.run = run
        self.agent = agent
        self.step = step
    }
}

/// The only pages a sign-in opens, on both sides: what an agent printed is not believed by itself.
nonisolated public enum RemoteSignInPages {
    /// By `RemoteAgent.kind`. An agent that isn't here is signed in at the Mac.
    static let hosts: [String: Set<String>] = [
        "claude": ["claude.ai", "claude.com"],
        "codex": ["auth.openai.com"],
        "antigravity": ["accounts.google.com", "antigravity.google"],
        "opencode": ["auth.openai.com", "github.com"],
    ]
    /// Where ChatGPT's "Device code authorization" is, without which it takes no code.
    public static let chatGPTSettings = URL(string: "https://chatgpt.com/#settings/Security")!

    public static func knows(_ agent: String) -> Bool { hosts[agent] != nil }

    public static func mayOpen(_ url: URL, for agent: String) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return hosts[agent]?.contains(host) == true
    }

    /// Whether it asks for a code of ChatGPT's.
    public static func isChatGPT(_ url: URL) -> Bool { url.host?.lowercased() == "auth.openai.com" }

    /// "sam@example.com" as "sa\u{2026}@example.com": enough for its owner to know which one it was.
    public static func shortened(_ account: String) -> String {
        guard let at = account.lastIndex(of: "@") else { return String(account.prefix(2)) + "\u{2026}" }
        return String(account[..<at].prefix(2)) + "\u{2026}" + account[at...]
    }
}
