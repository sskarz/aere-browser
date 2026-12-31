//
//  AgentPayReading.swift
//  AereAgentKit
//
//  (2026-12-27) How each agent says what pays for a chat (`AgentPay`; docs/features/what-pays.md).
//

import Foundation

nonisolated extension AgentPay {
    static func apiKey(_ source: String?) -> AgentPay { AgentPay(.key, "API key", source: source) }

    // MARK: Claude Code

    /// Claude Code's `auth/status`. `variables`: the names of those it was started with; `saved`: those that hold a key saved in Aere.
    static func claude(_ answer: Any?, variables: Set<String>, saved: Set<String> = []) -> AgentPay? {
        guard let account = AgentChatUsageParsing.activeAccount(answer), let meta = (account["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any],
              let kind = meta["kind"] as? String else { return nil }
        let label = AgentChatUsageParsing.line(account["label"], limit: 40), detail = meta["detail"] as? String ?? account["description"] as? String
        let token = "ANTHROPIC_AUTH_TOKEN", key = "ANTHROPIC_API_KEY"
        switch kind {
        case "account":
            // It calls a token from the environment a "Claude subscription", whoever it is for (adapter 0.120.1).
            if detail == "OAuth token", variables.contains(token) { return AgentPay(.key, "Token", source: fromShell) }
            guard let label, label.hasPrefix("Claude "), label != "Claude subscription" else { return AgentPay(.plan, "Subscription") }
            return AgentPay(.plan, label.dropFirst("Claude ".count) + " plan")
        case "api_key":
            if detail == token { return AgentPay(.key, "Token", source: variables.contains(token) ? fromShell : nil) }
            return apiKey(variables.contains(key) && [key, "env"].contains(detail) ? (saved.contains(key) ? savedInAere : fromShell) : nil)
        // Amazon's, Google's or a company's own.
        case "external", "gateway": return label.map { AgentPay(.balance, $0) }
        default: return nil
        }
    }

    // MARK: Codex

    /// Codex's `account/read`. Its own sign-in is all that counts: a key in the environment is left alone (0.180.0).
    static func codex(_ answer: [String: Any]?) -> AgentPay? {
        guard let account = answer?["account"] as? [String: Any] else { return nil }
        switch account["type"] as? String {
        case "chatgpt":
            let plan = AgentChatUsageParsing.codexPlanName(account["planType"] as? String)
            return AgentPay(.plan, plan.map { $0.hasPrefix("ChatGPT ") ? String($0.dropFirst("ChatGPT ".count)) : $0 } ?? "ChatGPT plan")
        // Codex keeps it itself, wherever it was typed in.
        case "apiKey": return apiKey(savedInCodex)
        default: return nil
        }
    }

    // MARK: Antigravity

    /// "Google AI Pro" → "AI Pro".
    static func antigravity(tier: String) -> AgentPay { AgentPay(.plan, tier.hasPrefix("Google ") ? String(tier.dropFirst("Google ".count)) : tier) }
}

// MARK: - OpenCode

/// What pays in OpenCode goes by who a model comes from: the start of its id ("opencode-go/glm-5.3-fast").
nonisolated public struct OpenCodePay: Equatable, Sendable {
    /// By provider.
    var providers: [String: AgentPay] = [:]
    /// Models that cost nothing.
    var free: Set<String> = []
    /// OpenCode's own that cost something.
    private var charged: Set<String> = []
    /// Settings' local model has a key: it may be anybody's server.
    private var hasLocalKey = false

    static let goID = "opencode-go", ownID = "opencode"
    /// They run on a computer of the person's.
    private static let local: Set<String> = ["ollama", "lmstudio"]

    static func provider(of model: String) -> String? { model.firstIndex(of: "/").map { String(model[..<$0]) } }

    func pay(for model: String) -> AgentPay? {
        guard let provider = Self.provider(of: model) else { return nil }
        if Self.local.contains(provider) { return hasLocalKey ? .apiKey(AgentPay.savedInAere) : providers[provider] ?? AgentPay(.free, "Local") }
        if provider == Self.goID { return AgentPay(.plan, "Go plan") }
        if free.contains(model) { return AgentPay(.free, "Free") }
        // (Some of its models are free: without a price it isn't known.)
        return provider != Self.ownID || charged.contains(model) ? providers[provider] : nil
    }

    /// `/api/integration` and `/api/model`. Of a provider's connections the first is the one OpenCode uses (2.6.7): the newest sign-in or
    /// key it keeps, then the environment. `saved`: the variables Aere added from Settings.
    init(integrations: [[String: Any]], models: [[String: Any]], saved: Set<String>, hasLocalKey: Bool = false) {
        self.hasLocalKey = hasLocalKey
        for entry in integrations.prefix(2000) {
            guard let id = entry["id"] as? String, let first = (entry["connections"] as? [[String: Any]])?.first else { continue }
            providers[id] = Self.pay(first, of: id, saved: saved)
        }
        for model in models.prefix(5000) {
            // (Others say 0 for what a plan covers.)
            guard let provider = model["providerID"] as? String, [Self.ownID, "openrouter"].contains(provider), let id = model["id"] as? String,
                  let costs = model["cost"] as? [[String: Any]], !costs.isEmpty else { continue }
            let isFree = costs.allSatisfy { ($0["input"] as? NSNumber)?.doubleValue == 0 && ($0["output"] as? NSNumber)?.doubleValue == 0 }
            if isFree { free.insert(provider + "/" + id) } else if provider == Self.ownID { charged.insert(provider + "/" + id) }
        }
    }

    private static func pay(_ connection: [String: Any], of provider: String, saved: Set<String>) -> AgentPay? {
        // Its key and its account are both charged to the same balance.
        if provider == ownID { return AgentPay(.balance, "Balance") }
        switch (connection["type"] as? String, connection["method"] as? String) {
        case ("env"?, _): return .apiKey((connection["name"] as? String).map { saved.contains($0) ? AgentPay.savedInAere : AgentPay.fromShell })
        case ("credential"?, "key"?): return .apiKey(AgentPay.savedInOpenCode)
        case ("credential"?, "oauth"?):
            let plans = ["openai": "ChatGPT plan", "github-copilot": "Copilot plan", "google-ai-plan": "Google AI plan", "xai": "SuperGrok plan"]
            return plans[provider].map { AgentPay(.plan, $0) } ?? AgentPay(.balance, "Account")
        default: return nil
        }
    }
}

// MARK: - On the models

nonisolated extension AgentChatConfigOption {
    /// With what pays on every model.
    func paid(_ pay: (String) -> AgentPay?) -> AgentChatConfigOption {
        guard isModel else { return self }
        var option = self
        for index in option.choices.indices { option.choices[index].pay = pay(option.choices[index].value) }
        return option
    }

    public var currentPay: AgentPay? { choices.first { $0.value == currentValue }?.pay }

    /// The choices under who they come from: "OpenCode Go / GLM 5.3" is "GLM 5.3" under "OpenCode Go". As they are where the agent grouped
    /// them itself, or their names don't say.
    public var grouped: [Choice] {
        guard isModel, choices.contains(where: { $0.name.contains(" / ") }), !choices.contains(where: { $0.group != nil }) else { return choices }
        var order: [String] = [], groups: [String: [Choice]] = [:]
        for choice in choices {
            var choice = choice
            if let cut = choice.name.range(of: " / ") {
                choice.group = String(choice.name[..<cut.lowerBound])
                choice.name = String(choice.name[cut.upperBound...])
            }
            // (Those without come first: they would stand under another one's heading.)
            let group = choice.group ?? ""
            if groups[group] == nil { if group.isEmpty { order.insert(group, at: 0) } else { order.append(group) } }
            groups[group, default: []].append(choice)
        }
        return order.flatMap { groups[$0] ?? [] }
    }

    /// Groups model choices for Settings and Project menus, putting **`OpenCode Go`** above **`Free`** and then
    /// remaining providers in order. Recognizes `opencode-go/*` model ids even when the harness omits a group label.
    public struct MenuGroup: Equatable, Sendable {
        public var title: String?
        public var isGo: Bool
        public var choices: [Choice]
    }

    public static func isGoModel(value: String, group: String? = nil) -> Bool {
        value.hasPrefix("\(OpenCodePay.goID)/") || group?.localizedCaseInsensitiveCompare("OpenCode Go") == .orderedSame
    }

    public static func menuGroupRank(_ title: String?) -> Int {
        guard let title, !title.isEmpty else { return 3 }
        if title.localizedCaseInsensitiveCompare("OpenCode Go") == .orderedSame { return 0 }
        if title.localizedCaseInsensitiveCompare("Free") == .orderedSame { return 1 }
        return 2
    }

    /// Cleanly grouped choices for model pickers (Settings ▸ AI Agents, Project ▸ General, and iOS).
    public var menuGroups: [MenuGroup] {
        guard isModel else { return [MenuGroup(title: nil, isGo: false, choices: choices)] }
        var order: [String] = []
        var byKey: [String: (title: String?, choices: [Choice])] = [:]
        for var choice in grouped {
            var title = choice.group?.trimmingCharacters(in: .whitespacesAndNewlines)
            if title?.isEmpty == true { title = nil }
            if title == nil {
                if Self.isGoModel(value: choice.value, group: nil) {
                    title = "OpenCode Go"
                } else if choice.pay?.kind == "free" {
                    title = "Free"
                }
            }
            choice.group = title
            let key = title?.lowercased() ?? ""
            if byKey[key] == nil {
                order.append(key)
                byKey[key] = (title, [])
            }
            byKey[key]?.choices.append(choice)
        }
        let sorted = order.enumerated().sorted { lhs, rhs in
            let leftRank = Self.menuGroupRank(byKey[lhs.element]?.title)
            let rightRank = Self.menuGroupRank(byKey[rhs.element]?.title)
            return leftRank == rightRank ? lhs.offset < rhs.offset : leftRank < rightRank
        }
        return sorted.compactMap { _, key in
            guard let entry = byKey[key], !entry.choices.isEmpty else { return nil }
            let isGo = entry.title?.localizedCaseInsensitiveCompare("OpenCode Go") == .orderedSame
            return MenuGroup(title: entry.title, isGo: isGo, choices: entry.choices)
        }
    }
}

nonisolated public extension RemoteOption {
    struct MenuGroup: Equatable, Sendable {
        public var title: String?
        public var isGo: Bool
        public var choices: [Choice]
        public init(title: String?, isGo: Bool, choices: [Choice]) {
            self.title = title
            self.isGo = isGo
            self.choices = choices
        }
    }

    static func isGoModel(_ choice: Choice) -> Bool {
        AgentChatConfigOption.isGoModel(value: choice.value, group: choice.group)
    }

    /// Groups choices for iOS menus/sheets with **`OpenCode Go`** above **`Free`**.
    /// `excludingEmpty`: skips the leading `""` "Automatic / default" choice when grouping models under providers.
    func menuGroups(of choices: [Choice]) -> [MenuGroup] {
        var order: [String] = []
        var byKey: [String: (title: String?, choices: [Choice])] = [:]
        for choice in choices {
            var title = choice.group?.trimmingCharacters(in: .whitespacesAndNewlines)
            if title?.isEmpty == true { title = nil }
            if title == nil {
                if Self.isGoModel(choice) {
                    title = "OpenCode Go"
                } else if choice.pay?.kind == "free" {
                    title = "Free"
                }
            }
            let key = title?.lowercased() ?? ""
            if byKey[key] == nil {
                order.append(key)
                byKey[key] = (title, [])
            }
            byKey[key]?.choices.append(choice)
        }
        let sorted = order.enumerated().sorted { lhs, rhs in
            let leftRank = AgentChatConfigOption.menuGroupRank(byKey[lhs.element]?.title)
            let rightRank = AgentChatConfigOption.menuGroupRank(byKey[rhs.element]?.title)
            return leftRank == rightRank ? lhs.offset < rhs.offset : leftRank < rightRank
        }
        return sorted.compactMap { _, key in
            guard let entry = byKey[key], !entry.choices.isEmpty else { return nil }
            let isGo = entry.title?.localizedCaseInsensitiveCompare("OpenCode Go") == .orderedSame
            return MenuGroup(title: entry.title, isGo: isGo, choices: entry.choices)
        }
    }
}
