//
//  AgentModelPairing.swift
//  Aere AgentKit
//
//  (Project models, 2026-12-22) The models a project uses while its setting says Automatic: the agent's biggest model for
//  the coordinator, a smaller one for its threads (owner's request).
//
//  Read from the list the agent itself sent, every time a chat starts, so nothing here names a version: when an agent
//  lists a newer model of a family, or a new family at the top, the next chat uses it with no update of Aere. What the
//  real agents send (probed 2026-12-22):
//    - Claude Code: an alias per family, biggest first, with a line on what each is for ("Most efficient for simpler tasks").
//    - Codex: every version, newest first in each family, with a line each; old ones say "Previous generation" or "Legacy".
//    - Antigravity: every version, biggest first, and no lines at all: only its families' names say which are small.
//
//  The rules, in order:
//    1. Rows that aren't one model ("Default", "Auto", an orchestrator) and old generations don't count.
//    2. Of a family ("GPT Sol", "Gemini Neon") only its newest version counts.
//    3. Families the owner never wants picked for them (`neverAutomatic`) don't count. A person can still pick them.
//    4. Coordinator: the first model that isn't a small one. Threads: the first small one, else the next one down.
//

import Foundation

nonisolated public enum AgentModelPairing {
    public struct Pair: Sendable, Equatable {
        /// Values of the agent's model setting.
        public var coordinator: String
        public var thread: String
        public init(coordinator: String, thread: String) {
            self.coordinator = coordinator
            self.thread = thread
        }
    }

    /// Never picked by Aere (owner, 2026-12-22: "excluding astra and fable"); the person can pick them.
    static let neverAutomatic: Set<String> = ["astra", "fable"]

    /// Words in a model's name that say it is one of its maker's smaller ones. Families, never versions. Needed where the
    /// agent says nothing else about its models (Antigravity); a small family not listed here is found by its line.
    static let smallNames: Set<String> = ["sonnet", "haiku", "terra", "luna", "helium", "hydrogen", "flash", "mini", "nano", "lite", "small"]

    /// Words in a model's line that say the same.
    static let smallWords = ["efficient", "simpler", "easier", "lighter", "affordable", "quick answers"]

    /// Rows that stand for something else than one model.
    static let notModels: Set<String> = ["default", "auto", "automatic", "orchestrator"]

    private struct Model {
        var value: String
        var family: String
        var version: [Int]
        var isSmall: Bool
        var isNeverAutomatic: Bool
    }

    /// The pair for `option` (the agent's model setting). Nil when it lists nothing Aere may pick.
    public static func automatic(from option: AgentChatConfigOption) -> Pair? {
        var newest: [Model] = []
        for choice in option.choices {
            guard let model = model(choice) else { continue }
            if let index = newest.firstIndex(where: { $0.family == model.family }) {
                // The family keeps its place in the list; the same version again (another effort) changes nothing.
                if isOlder(newest[index].version, than: model.version) { newest[index] = model }
            } else {
                newest.append(model)
            }
        }
        let usable = newest.filter { !$0.isNeverAutomatic }
        guard let coordinator = usable.first(where: { !$0.isSmall }) ?? usable.first else { return nil }
        let others = usable.filter { $0.family != coordinator.family }
        let below = usable.drop { $0.family != coordinator.family }.dropFirst().first
        let thread = others.first(where: \.isSmall) ?? below ?? coordinator
        return Pair(coordinator: coordinator.value, thread: thread.value)
    }

    private static func model(_ choice: AgentChatConfigOption.Choice) -> Model? {
        let line = (choice.description ?? "").lowercased()
        guard !line.hasPrefix("legacy"), !line.hasPrefix("previous generation") else { return nil }
        // "Gemini 4 Neon (High)": what is in brackets is a note (an effort, "recommended"), not the model.
        let name = choice.name.lowercased().replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
        let words = name.split { !($0.isLetter || $0.isNumber || $0 == ".") }.map(String.init)
        guard !words.isEmpty, notModels.isDisjoint(with: words) else { return nil }
        let versionWord = words.first(where: isVersion)
        let family = words.filter { !isVersion($0) }
        let version = (versionWord ?? "").split(separator: ".").compactMap { Int($0) }
        return Model(value: choice.value, family: family.joined(separator: " "), version: version,
                     isSmall: !smallNames.isDisjoint(with: family) || smallWords.contains(where: line.contains),
                     isNeverAutomatic: !neverAutomatic.isDisjoint(with: family))
    }

    /// "6", "6.2"
    private static func isVersion(_ word: String) -> Bool {
        word.contains(where: \.isNumber) && word.allSatisfy { $0.isNumber || $0 == "." }
    }

    /// 6 < 6.1 < 6.10
    static func isOlder(_ a: [Int], than b: [Int]) -> Bool {
        for index in 0..<max(a.count, b.count) {
            let (x, y) = (index < a.count ? a[index] : 0, index < b.count ? b[index] : 0)
            if x != y { return x < y }
        }
        return false
    }
}
