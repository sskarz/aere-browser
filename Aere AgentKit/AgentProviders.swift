//
//  AgentProviders.swift
//  AereAgentKit
//
//  (M18 Phase 4) Which providers Aere can hold a credential for, and the catalogue Settings ▸ Agents ▸ Accounts draws.
//  Provider names, environment variable names and endpoints live here and nowhere under "Aere Browser/" (the app's
//  Accounts view reads display strings from `AgentAccountCatalog`; tools/ai-guard.sh keeps the on-device AI code apart).
//

import Foundation

/// A credential's owner. The raw value is part of the Keychain account (`<provider>:<account>`): never rename one.
nonisolated public enum AgentProvider: String, CaseIterable, Codable, Sendable {
    case chatgpt
    case openai
    case anthropic
    case gemini
    case openrouter
    case localModel = "local"

    public var displayName: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Gemini"
        case .openrouter: "OpenRouter"
        case .localModel: "Local model"
        }
    }

    /// The variable an agent program reads its API key from (nil: no key, or the provider signs in another way).
    public var apiKeyEnvironmentVariable: String? {
        switch self {
        case .openai: "OPENAI_API_KEY"
        case .anthropic: "ANTHROPIC_API_KEY"
        case .gemini: "GEMINI_API_KEY"
        case .openrouter: "OPENROUTER_API_KEY"
        case .chatgpt, .localModel: nil
        }
    }
}

/// How one row of the Accounts section behaves.
nonisolated public enum AgentAccountKind: String, Sendable {
    /// Sign in through the browser (loopback + PKCE); stores access and refresh tokens.
    case signInChatGPT
    /// Connect through the browser (PKCE); stores the key it mints.
    case connectOpenRouter
    /// The user pastes a key.
    case apiKey
    /// A base URL on this Mac (or the LAN), no key.
    case localModel
}

nonisolated public struct AgentAccountOption: Sendable, Identifiable, Hashable {
    /// Stable id used in `aere.settings.agents.account.<id>`.
    public let id: String
    public let provider: AgentProvider
    public let kind: AgentAccountKind
    public let title: String
    public let detail: String
    /// The Connect / Save button's title.
    public let actionTitle: String
}

nonisolated public struct AgentLocalModelPreset: Sendable, Hashable {
    public let id: String
    public let title: String
    public let url: String
}

nonisolated public enum AgentAccountCatalog {
    /// The account name used for every provider (one account per provider per profile).
    public static let defaultAccount = "default"

    public static let options: [AgentAccountOption] = [
        AgentAccountOption(id: "chatgpt", provider: .chatgpt, kind: .signInChatGPT, title: "Sign in with ChatGPT",
                           detail: "Uses your ChatGPT plan for Codex. A browser tab opens; Aere never sees your password.",
                           actionTitle: "Sign In"),
        AgentAccountOption(id: "openrouter", provider: .openrouter, kind: .connectOpenRouter, title: "Connect OpenRouter",
                           detail: "Mints a key for Aere with a $10 limit that expires in 30 days. You can change both on OpenRouter.",
                           actionTitle: "Connect"),
        AgentAccountOption(id: "anthropic", provider: .anthropic, kind: .apiKey, title: "Anthropic API key",
                           detail: "Claude Code signs in by itself, so Aere needs no key for it. Add a key only to use the API instead.",
                           actionTitle: "Save Key"),
        AgentAccountOption(id: "openai", provider: .openai, kind: .apiKey, title: "OpenAI API key",
                           detail: "For OpenAI models through the API.", actionTitle: "Save Key"),
        AgentAccountOption(id: "gemini", provider: .gemini, kind: .apiKey, title: "Gemini API key",
                           detail: "A Google AI Studio or Vertex AI key.", actionTitle: "Save Key"),
        AgentAccountOption(id: "openrouterKey", provider: .openrouter, kind: .apiKey, title: "OpenRouter API key",
                           detail: "A key you made yourself, instead of Connect.", actionTitle: "Save Key"),
        AgentAccountOption(id: "local", provider: .localModel, kind: .localModel, title: "Local model",
                           detail: "A model running on this Mac. No key is needed.", actionTitle: "Save"),
    ]

    public static func option(id: String) -> AgentAccountOption? { options.first { $0.id == id } }

    /// The account name of an option: the API-key row of OpenRouter is a second account of that provider.
    public static func account(for option: AgentAccountOption) -> String {
        option.id == "openrouterKey" ? "key" : defaultAccount
    }

    /// The accounts that may hold `provider`'s API key, in the order they are tried (OpenRouter: the key Connect made,
    /// then one pasted by hand).
    public static func keyAccounts(for provider: AgentProvider) -> [String] {
        var names: [String] = []
        for option in options where option.provider == provider && (option.kind == .apiKey || option.kind == .connectOpenRouter) {
            let name = account(for: option)
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    public static let claudeNote = "Claude: uses your installed Claude Code. There is no sign-in button, because Claude Code signs itself in."
    public static let copilotNote = "Copilot: uses the sign-in of its own command line tool (run its login once in Terminal)."
    public static let openCodeNote = "OpenCode: uses the keys and the local model saved here (it and the commands it runs can read those keys), and finds Ollama or LM Studio on this Mac by itself."

    public static let localPresets: [AgentLocalModelPreset] = [
        AgentLocalModelPreset(id: "ollama", title: "Ollama", url: "http://127.0.0.1:11434"),
        AgentLocalModelPreset(id: "lmstudio", title: "LM Studio", url: "http://127.0.0.1:1234"),
    ]

    // MARK: - Keys

    public static let maxKeyLength = 512

    /// Light shape validation of a pasted key: a message when it is wrong, nil when it looks fine. Never says anything
    /// that contains the key.
    public static func problem(withKey raw: String, for provider: AgentProvider) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return "Paste a key first." }
        if key.count > maxKeyLength { return "That is too long to be a key." }
        if key.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control }) {
            return "A key has no spaces or line breaks."
        }
        if key.unicodeScalars.contains(where: { !$0.isASCII }) { return "A key uses only plain letters and digits." }
        if key.count < 16 { return "That is too short to be a key." }
        switch provider {
        case .anthropic where !key.hasPrefix("sk-ant-"): return "An Anthropic key starts with sk-ant-."
        case .openrouter where !key.hasPrefix("sk-or-"): return "An OpenRouter key starts with sk-or-."
        case .openai where !key.hasPrefix("sk-"): return "An OpenAI key starts with sk-."
        default: return nil
        }
    }

    public static func cleanedKey(_ raw: String) -> String { raw.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What is shown of a saved key: the last four characters only ("••••c3d4"). (Nightly security review) Nothing for a
    /// key under 16 characters: the hint sits in a Keychain attribute any program can read, and four characters of a
    /// short key give most of it away.
    public static func hint(forKey key: String) -> String { key.count >= 16 ? String(key.suffix(4)) : "" }

    /// (Nightly security review) The shortest key an "Other" server's key may be (shorter is too easy to guess).
    public static let minimumServerKeyLength = 8

    public static func masked(hint: String?) -> String { "••••" + (hint ?? "") }

    // MARK: - Local models

    /// http(s) base URL with a host, a port in 1…65535 when given, no credentials, query or fragment; a trailing "/" dropped. Nil otherwise.
    public static func normalizedLocalURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 512, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host(percentEncoded: true), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65_535).contains($0) }) ?? true else { return nil }
        var text2 = url.absoluteString
        while text2.hasSuffix("/") { text2.removeLast() }
        return URL(string: text2)
    }
}
