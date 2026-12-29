//
//  AgentOpenCodeEnvironment.swift
//  AereAgentKit
//
//  (2026-12-13, OpenCode) What Aere adds to OpenCode's environment so the keys and the local model saved in Settings ▸
//  AI Agents ▸ Advanced ▸ "Other AI services" reach it, using only what OpenCode itself documents:
//
//    • API keys: OpenCode reads each provider's own variable (ANTHROPIC_API_KEY, OPENAI_API_KEY, GEMINI_API_KEY,
//      OPENROUTER_API_KEY; the names models.dev lists for those providers). A key saved in Aere is added only when the
//      person's own environment doesn't already set that variable: what their Terminal has always wins (1:1 parity).
//    • Local model: OpenCode finds Ollama (127.0.0.1:11434) and LM Studio (127.0.0.1:1234) on their usual addresses by
//      itself, so those need nothing. Another address is handed over in OPENCODE_CONFIG_CONTENT, OpenCode's documented
//      "inline config" variable, as that provider's base URL only (Sanskar's pick, 2026-12-13: at launch, no files).
//      Nothing is written to disk and the rest of OpenCode's own config still applies. OpenCode merges inline config
//      last, so it would win over a base URL in the person's own files: when they set OPENCODE_CONFIG_CONTENT or
//      OPENCODE_CONFIG themselves, Aere adds nothing. (A base URL only in ~/.config/opencode is overridden for chats
//      started in Aere, which is what saving an address in Aere asks for.)
//
//    • (Agents redesign PR 1) A key for that address (servers such as vLLM or LiteLLM), only when one was saved: the
//      inline config names a variable in the provider's `env` list (OpenCode's documented way to give a provider its
//      key) and that variable holds the key. With no key saved, the inline config is exactly what it was before.
//
//    • (Project skills and instructions, 2026-12-22) What a project has of its own, added to whatever that variable holds
//      (`adding`): one more folder in the inline config's `skills`, one more file in its `instructions`, and the servers
//      turned off for the project in its `mcp.servers`, the skills in its `permissions`.
//
//  The keys are in OpenCode's environment, so the commands it runs can read them too, exactly like a key exported in
//  the person's shell profile.
//
//  Never a flag, a model name or a prompt of Aere's own: the owner's rule (Aere is only the UI) holds. The instructions are
//  the person's own words for the project, unchanged (Sanskar's pick, 2026-12-22).
//

import Foundation

nonisolated public enum AgentOpenCodeEnvironment {
    /// The variable OpenCode reads inline config from.
    public static let inlineConfigVariable = "OPENCODE_CONFIG_CONTENT"
    /// The variable that holds the local address's key, named in the inline config's `env` (only when one was saved).
    public static let localKeyVariable = "AERE_LOCAL_MODEL_KEY"

    /// The local servers OpenCode knows by name.
    public enum LocalServer: String, Sendable, Equatable {
        case ollama
        case lmstudio

        /// The address OpenCode looks at by itself.
        public var defaultPort: Int {
            switch self {
            case .ollama: 11434
            case .lmstudio: 1234
            }
        }

        /// The server a saved address is most likely to be, from its port (Ollama's is the common one to move, onto
        /// another Mac on the network, so anything not LM Studio's port is read as Ollama).
        public static func guess(for url: URL) -> LocalServer {
            url.port == LocalServer.lmstudio.defaultPort ? .lmstudio : .ollama
        }
    }

    /// Providers whose saved key OpenCode can use, in the order they are read.
    public static let keyProviders: [AgentProvider] = [.anthropic, .openai, .gemini, .openrouter]

    /// Every variable OpenCode reads `provider`'s key from (models.dev's list): any of them set means the person's own
    /// key is there. Aere's saved key goes in the first.
    public static func keyVariables(for provider: AgentProvider) -> [String] {
        switch provider {
        case .gemini: ["GEMINI_API_KEY", "GOOGLE_GENERATIVE_AI_API_KEY", "GOOGLE_API_KEY"]
        default: provider.apiKeyEnvironmentVariable.map { [$0] } ?? []
        }
    }

    /// Variables that point OpenCode at the person's own config, which a local address from Aere must not override
    /// (inline config is merged last, over their files).
    public static let ownConfigVariables = [inlineConfigVariable, "OPENCODE_CONFIG"]

    /// The variables to add: `keys` (provider → saved key) for each provider whose variable `inherited` doesn't set,
    /// and the local model's address when OpenCode wouldn't find it by itself. `inherited` is never changed.
    public static func additions(inherited: [String: String], keys: [AgentProvider: String], localModel: URL?,
                                 localModelKey: String? = nil, server: LocalServer? = nil) -> [String: String] {
        var added: [String: String] = [:]
        for provider in missingKeyProviders(inherited: inherited) {
            guard let name = keyVariables(for: provider).first,
                  let key = keys[provider]?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
                  !key.contains("\0") else { continue }
            added[name] = key
        }
        let localKey = localModelKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let usableKey = !localKey.isEmpty && !localKey.contains("\0") && localKey.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 }
        if let localModel, ownConfigVariables.allSatisfy({ isUnset(inherited[$0]) }),
           let config = inlineConfig(for: localModel, server: server ?? LocalServer.guess(for: localModel),
                                     keyVariable: usableKey ? localKeyVariable : nil) {
            added[inlineConfigVariable] = config
            if usableKey { added[localKeyVariable] = localKey }
        }
        return added
    }

    /// (Project skills and instructions, 2026-12-22) `config` (what the inline config variable holds already: the person's own,
    /// or the local model's address) with what the chat's project has of its own: a folder of skills, a file of
    /// instructions, and the names of servers and skills to leave out. OpenCode adds the folders and files named here to the ones in the
    /// person's files (checked with 2.6.1). Nil when `config` can't be read as JSON: it is the person's, so it stays as it is.
    public static func adding(skills: URL?, instructions: URL?, hiding servers: [String], skills hiddenSkills: [String] = [], to config: String?) -> String? {
        var object: [String: Any] = [:]
        if let config, !isUnset(config) {
            guard let read = (try? JSONSerialization.jsonObject(with: Data(config.utf8))) as? [String: Any] else { return nil }
            object = read
        }
        for (key, place) in [("skills", skills), ("instructions", instructions)] {
            guard let place else { continue }
            guard let own = (object[key] ?? [Any]()) as? [Any] else { return nil }
            object[key] = own + [place.path]
        }
        if !servers.isEmpty {
            guard var mcp = (object["mcp"] ?? [String: Any]()) as? [String: Any],
                  var listed = (mcp["servers"] ?? [String: Any]()) as? [String: Any] else { return nil }
            // A whole entry: `disabled` alone doesn't count (checked with 2.6.1). It never runs, whatever kind the person's is.
            for name in servers { listed[name] = ["type": "local", "command": ["true"], "disabled": true] as [String: Any] }
            mcp["servers"] = listed
            object["mcp"] = mcp
        }
        if !hiddenSkills.isEmpty {
            // (The last rule that fits counts, and inline config comes last.)
            guard let rules = (object["permissions"] ?? [Any]()) as? [Any] else { return nil }
            object["permissions"] = rules + hiddenSkills.map { ["action": "skill", "resource": $0, "effect": "deny"] }
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// Variables Aere needs the saved keys for (the ones `inherited` doesn't set already): reading a key from the
    /// Keychain asks the person to confirm, so only these are read.
    public static func missingKeyProviders(inherited: [String: String]) -> [AgentProvider] {
        keyProviders.filter { provider in
            let names = keyVariables(for: provider)
            return !names.isEmpty && names.allSatisfy { isUnset(inherited[$0]) }
        }
    }

    /// Whether OpenCode finds `url` by itself (its usual address on this Mac).
    public static func isFoundByOpenCode(_ url: URL, server: LocalServer) -> Bool {
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        let local = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
        let path = url.path(percentEncoded: false)
        return local && url.scheme?.lowercased() == "http" && url.port == server.defaultPort
            && (path.isEmpty || path == "/" || path == "/v1" || path == "/v1/")
    }

    /// The inline config that points `server` at `url` (nil when OpenCode finds it by itself). The base URL ends in
    /// "/v1", as OpenCode's docs show it ("/v1" is added to whatever path was saved; Ollama and LM Studio both serve
    /// their OpenAI-style API there). The key shape, `providers.<id>.settings.baseURL`, is OpenCode 2.5.1's own (checked
    /// with `opencode debug config`, 2026-12-13).
    public static func inlineConfig(for url: URL, server: LocalServer, keyVariable: String? = nil) -> String? {
        guard !isFoundByOpenCode(url, server: server) else { return nil }
        var base = url.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        if !base.hasSuffix("/v1") { base += "/v1" }
        var provider: [String: Any] = ["settings": ["baseURL": base]]
        if let keyVariable { provider["env"] = [keyVariable] }
        let config: [String: Any] = ["providers": [server.rawValue: provider]]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func isUnset(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }
}
