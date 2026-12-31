//
//  PhoneLink+AgentDefaults.swift
//  AerePhoneKit
//
//  (`a16` Option A) Capability check for global AI Agents project defaults and pure grouping logic that turns flat
//  `RemoteProjectSettings.models` + `modelEfforts` wire entries into visual Coordinator + per-harness Thread role cards
//  with zero hardcoded model or effort names.
//

import AereAgentKit
import Foundation

extension PhoneLink {
    /// True when this Mac supports settings and mirrors global Coordinator/Threads defaults (`projectDefaults`).
    /// Older Macs omit `projectDefaults` and degrade gracefully.
    public var hasProjectDefaults: Bool {
        takesSettings && shownSettings?.projectDefaults != nil
    }

    /// Global Coordinator/Threads defaults mirrored from this Mac, or `nil` on older Macs.
    public var projectDefaults: RemoteAgentSettings.ProjectDefaults? {
        shownSettings?.projectDefaults
    }
}

/// Pure representation of a project's Models section or a harness's global role defaults (`a16` Option A).
nonisolated public struct ProjectModelCards: Equatable, Sendable {
    /// Parsed display label for a live model choice (zero hardcoded model names).
    public struct DisplayModel: Equatable, Sendable {
        /// Subtle leading chip (`"Auto"`, `"OpenCode Go"`, or provider name), if applicable.
        public var badge: String?
        /// Primary single-line model label with trailing parentheticals stripped.
        public var primary: String
        /// True when the model belongs to OpenCode Go (styled with the Go accent).
        public var isGo: Bool

        public init(badge: String? = nil, primary: String, isGo: Bool = false) {
            self.badge = badge
            self.primary = primary
            self.isGo = isGo
        }

        /// Parses a live wire `RemoteOption.Choice` into a compact badge + model name.
        public static func parse(value: String, choice: RemoteOption.Choice?, fallbackName: String? = nil) -> DisplayModel {
            guard let choice else {
                if value.isEmpty {
                    return DisplayModel(badge: "Auto", primary: fallbackName ?? "Automatic", isGo: false)
                }
                let isGo = AgentModelMenuOrdering.isGoModel(value: value, group: nil)
                let cleaned = stripParenthetical(value)
                if let slash = cleaned.range(of: " / ", options: .backwards) {
                    let provider = String(cleaned[..<slash.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let name = String(cleaned[slash.upperBound...]).trimmingCharacters(in: .whitespaces)
                    return DisplayModel(badge: isGo ? "OpenCode Go" : (provider.isEmpty ? nil : provider),
                                        primary: name.isEmpty ? cleaned : name,
                                        isGo: isGo)
                }
                return DisplayModel(badge: isGo ? "OpenCode Go" : nil, primary: cleaned.isEmpty ? value : cleaned, isGo: isGo)
            }

            if choice.value.isEmpty {
                let raw = choice.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.hasPrefix("Automatic ("), raw.hasSuffix(")") {
                    let inner = String(raw.dropFirst("Automatic (".count).dropLast()).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty {
                        return DisplayModel(badge: "Auto", primary: inner, isGo: false)
                    }
                }
                if raw.caseInsensitiveCompare("Automatic") == .orderedSame {
                    return DisplayModel(badge: "Auto", primary: "Automatic", isGo: false)
                }
                let lower = raw.lowercased()
                if lower.hasPrefix("same as other "), lower.hasSuffix(" chats") {
                    return DisplayModel(badge: nil, primary: "Same as other chats", isGo: false)
                }
                return DisplayModel(badge: nil, primary: raw.isEmpty ? (fallbackName ?? "Automatic") : raw, isGo: false)
            }

            let isGo = RemoteOption.isGoModel(choice)
            let cleaned = stripParenthetical(choice.name)
            if let slash = cleaned.range(of: " / ", options: .backwards) {
                let provider = String(cleaned[..<slash.lowerBound]).trimmingCharacters(in: .whitespaces)
                let modelName = String(cleaned[slash.upperBound...]).trimmingCharacters(in: .whitespaces)
                return DisplayModel(badge: isGo ? "OpenCode Go" : (provider.isEmpty ? nil : provider),
                                    primary: modelName.isEmpty ? cleaned : modelName,
                                    isGo: isGo)
            }

            let groupTitle = choice.group?.trimmingCharacters(in: .whitespacesAndNewlines)
            let badge: String? = isGo ? "OpenCode Go" : (groupTitle?.isEmpty == false ? groupTitle : nil)
            return DisplayModel(badge: badge, primary: cleaned.isEmpty ? choice.name : cleaned, isGo: isGo)
        }

        private static func stripParenthetical(_ name: String) -> String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasSuffix(")") else { return trimmed }
            var depth = 0
            var index = trimmed.endIndex
            while index > trimmed.startIndex {
                index = trimmed.index(before: index)
                let ch = trimmed[index]
                if ch == ")" {
                    depth += 1
                } else if ch == "(" {
                    depth -= 1
                    if depth == 0 {
                        // Only strip a balanced trailing group preceded by whitespace.
                        guard index > trimmed.startIndex else { return trimmed }
                        let before = trimmed.index(before: index)
                        guard trimmed[before].isWhitespace else { return trimmed }
                        let head = String(trimmed[..<before]).trimmingCharacters(in: .whitespaces)
                        guard !head.isEmpty else { return trimmed }
                        var prefixOpen = 0
                        for prefixChar in head {
                            if prefixChar == "(" { prefixOpen += 1 }
                            else if prefixChar == ")" {
                                prefixOpen -= 1
                                if prefixOpen < 0 { return trimmed }
                            }
                        }
                        return prefixOpen == 0 ? head : trimmed
                    }
                }
            }
            return trimmed
        }
    }

    /// Paired live effort control embedded directly inside a role card.
    public struct Effort: Equatable, Sendable, Identifiable {
        public var optionID: String
        public var model: String
        public var title: String
        /// Nil means the harness's `"Default"`.
        public var selected: String?
        /// Non-empty live effort choices reported by the harness.
        public var choices: [AgentModelEffort]

        public var id: String { "\(optionID).\(model)" }

        public var selectedName: String {
            guard let selected, let match = choices.first(where: { $0.value == selected }) else { return "Default" }
            return match.name
        }

        /// Inline segmented bar holds `"Default"` + up to 3 live choices cleanly on iPhone / Duo cover.
        public var usesInlineBar: Bool {
            choices.count <= 3
        }

        public init(optionID: String, model: String, title: String, selected: String?, choices: [AgentModelEffort]) {
            self.optionID = optionID
            self.model = model
            self.title = title
            self.selected = selected
            self.choices = choices
        }
    }

    /// One visual role card (Coordinator hero card or a per-harness Thread card).
    public struct Card: Equatable, Sendable, Identifiable {
        public var option: RemoteOption
        /// `"coordinator"` or `"thread"`.
        public var role: String
        /// `RemoteAgent.kind`.
        public var agentKind: String
        public var agentName: String
        /// True for the active default Threads harness.
        public var isPrimary: Bool
        public var display: DisplayModel
        /// Non-nil only when the active model advertises live effort options.
        public var effort: Effort?

        public var id: String { option.id }

        public init(option: RemoteOption, role: String, agentKind: String, agentName: String,
                    isPrimary: Bool, display: DisplayModel, effort: Effort?) {
            self.option = option
            self.role = role
            self.agentKind = agentKind
            self.agentName = agentName
            self.isPrimary = isPrimary
            self.display = display
            self.effort = effort
        }
    }

    /// Resolved display + live effort info for one global role row on `AgentDefaultsScreen`.
    public struct GlobalRoleInfo: Equatable, Sendable {
        public var agentKind: String
        public var display: DisplayModel
        public var activeModel: String?
        public var modelOption: RemoteOption?
        public var effortTitle: String?
        public var effortChoices: [AgentModelEffort]
        public var selectedEffort: String?

        public var hasEffort: Bool { !effortChoices.isEmpty && activeModel != nil }
        public var selectedEffortName: String {
            guard let selectedEffort, let match = effortChoices.first(where: { $0.value == selectedEffort }) else { return "Default" }
            return match.name
        }

        public init(agentKind: String, display: DisplayModel, activeModel: String?, modelOption: RemoteOption?,
                    effortTitle: String?, effortChoices: [AgentModelEffort], selectedEffort: String?) {
            self.agentKind = agentKind
            self.display = display
            self.activeModel = activeModel
            self.modelOption = modelOption
            self.effortTitle = effortTitle
            self.effortChoices = effortChoices
            self.selectedEffort = selectedEffort
        }
    }

    public var isCustomized: Bool
    /// True when the current host can reset every active override (modern `resetModels`, or legacy entries with exact model IDs).
    public var canReset: Bool
    public var coordinator: Card?
    public var threads: [Card]

    public var primaryThread: Card? {
        threads.first(where: \.isPrimary) ?? threads.first
    }

    /// Ordered agent kinds to show in the compact collapsed `"Using AI Agents defaults"` icon stack.
    public var summaryAgents: [String] {
        var result: [String] = []
        if let coord = coordinator?.agentKind { result.append(coord) }
        if let thread = primaryThread?.agentKind, !result.contains(thread) { result.append(thread) }
        return result
    }

    /// Compact summary line for the collapsed default card (e.g. `"Antigravity · Codex"` or `"Antigravity · Automatic"`).
    public var summaryText: String {
        guard let coord = coordinator else {
            return primaryThread?.agentName ?? ""
        }
        guard let thread = primaryThread else {
            return coord.agentName
        }
        if coord.agentKind == thread.agentKind {
            return "\(coord.agentName) \u{00B7} \(thread.display.primary)"
        }
        return "\(coord.agentName) \u{00B7} \(thread.agentName)"
    }

    public init(isCustomized: Bool, canReset: Bool = true, coordinator: Card?, threads: [Card]) {
        self.isCustomized = isCustomized
        self.canReset = canReset
        self.coordinator = coordinator
        self.threads = threads
    }

    /// Groups flat wire `RemoteProjectSettings.models` + `modelEfforts` into Coordinator + per-harness Thread cards.
    /// Slots listed in `pendingModelOptions` suppress their previous effort option until a matching snapshot arrives.
    public static func from(settings: RemoteProjectSettings, agents: [RemoteAgent] = [],
                            threadAgent: String? = nil, pendingModelOptions: Set<String> = []) -> ProjectModelCards {
        let namesByKind = Dictionary(agents.map { ($0.kind, $0.name) }, uniquingKeysWith: { first, _ in first })
        let hasCustomEffort = settings.modelEfforts?.values.contains { !$0.value.isEmpty } == true
        let isCustomized = settings.usesCustomModels
            ?? (settings.models.contains { !$0.value.isEmpty } || hasCustomEffort)
        let hasUnclearableLegacyEffort = settings.usesCustomModels == nil && (settings.modelEfforts?.values.contains {
            !$0.value.isEmpty && ($0.line?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        } ?? false)
        let canReset = settings.usesCustomModels != nil || !hasUnclearableLegacyEffort

        var coordinatorCard: Card?
        var threadOptions: [(option: RemoteOption, kind: String)] = []

        for option in settings.models {
            guard let (role, kind) = splitSlot(option.id) else { continue }
            let suppressEffort = pendingModelOptions.contains(option.id)
            if role == "coordinator", coordinatorCard == nil {
                coordinatorCard = makeCard(option: option, role: role, kind: kind, namesByKind: namesByKind,
                                           isPrimary: true, modelEfforts: suppressEffort ? nil : settings.modelEfforts)
            } else if role == "thread" {
                threadOptions.append((option, kind))
            }
        }

        let explicitPrimaryID = threadAgent.flatMap { wanted in
            threadOptions.first { $0.kind == wanted }?.option.id
        }
        let primaryID = explicitPrimaryID ?? threadOptions.first?.option.id

        let threadCards = threadOptions.map { entry in
            let suppressEffort = pendingModelOptions.contains(entry.option.id)
            return makeCard(option: entry.option, role: "thread", kind: entry.kind, namesByKind: namesByKind,
                            isPrimary: entry.option.id == primaryID, modelEfforts: suppressEffort ? nil : settings.modelEfforts)
        }

        return ProjectModelCards(isCustomized: isCustomized, canReset: canReset,
                                 coordinator: coordinatorCard, threads: threadCards)
    }

    /// Resolves live effort choices advertised by a harness for `modelValue` (never hardcoded).
    public static func liveEffort(for modelValue: String?, in modelOption: RemoteOption,
                                  allOptions: [RemoteOption]) -> (name: String, choices: [AgentModelEffort])? {
        let effortOption = allOptions.first(where: \.isEffort)
        let resolved = modelValue ?? modelOption.value
        if let choice = modelOption.choices.first(where: { $0.value == resolved }),
           let supported = choice.supportedEfforts {
            guard !supported.isEmpty else { return nil }
            return (effortOption?.name ?? "Reasoning", supported)
        }
        guard resolved == modelOption.value, let effortOption else { return nil }
        let offered = offeredChoices(of: effortOption)
        guard !offered.isEmpty else { return nil }
        return (effortOption.name, offered.map {
            AgentModelEffort(value: $0.value, name: $0.name, description: $0.line)
        })
    }

    /// Builds resolved model + effort state for a global Coordinator/Threads default slot.
    /// Prefers exact host-resolved `resolvedModels` + `roleEfforts`; on older hosts that omit them, avoids guessing
    /// effort for Automatic or unavailable picks so writes can never target the wrong model.
    public static func globalRole(role: String, agent: RemoteAgentSettings.Agent,
                                  defaults: RemoteAgentSettings.ProjectDefaults) -> GlobalRoleInfo {
        let slot = "\(role).\(agent.kind)"
        let modelOption = agent.options.first { $0.kind == "model" }
        let modelChoices = modelOption.map(offeredChoices(of:)) ?? []
        let picked = defaults.model(for: role, agent: agent.kind)
        let validPickedChoice = picked.flatMap { value in modelChoices.first { $0.value == value } }

        // Modern host supplies exact per-role resolved model ID and matching effort option.
        if let resolvedModels = defaults.resolvedModels {
            let resolvedModel = resolvedModels[slot].flatMap { $0.isEmpty ? nil : $0 }
            let resolvedChoice = resolvedModel.flatMap { value in modelChoices.first { $0.value == value } }
            let display: DisplayModel
            if let picked, let validPickedChoice {
                display = DisplayModel.parse(value: picked, choice: validPickedChoice)
            } else if let resolvedChoice {
                let parsed = DisplayModel.parse(value: resolvedChoice.value, choice: resolvedChoice)
                display = DisplayModel(badge: "Auto", primary: parsed.primary, isGo: parsed.isGo)
            } else if let resolvedModel {
                display = DisplayModel.parse(value: resolvedModel, choice: nil)
            } else {
                display = DisplayModel(badge: nil, primary: "Automatic", isGo: false)
            }
            guard let resolvedModel,
                  let effortOpt = defaults.roleEfforts?[slot],
                  effortOpt.line == resolvedModel else {
                return GlobalRoleInfo(agentKind: agent.kind, display: display, activeModel: resolvedModel,
                                      modelOption: modelOption, effortTitle: nil, effortChoices: [], selectedEffort: nil)
            }
            let liveChoices = effortOpt.choices.filter { !$0.value.isEmpty }.map {
                AgentModelEffort(value: $0.value, name: $0.name, description: $0.line)
            }
            guard !liveChoices.isEmpty else {
                return GlobalRoleInfo(agentKind: agent.kind, display: display, activeModel: resolvedModel,
                                      modelOption: modelOption, effortTitle: nil, effortChoices: [], selectedEffort: nil)
            }
            let saved = effortOpt.value.isEmpty ? nil : effortOpt.value
            let selected = saved.flatMap { val in liveChoices.contains { $0.value == val } ? val : nil }
            return GlobalRoleInfo(agentKind: agent.kind, display: display, activeModel: resolvedModel,
                                  modelOption: modelOption, effortTitle: effortOpt.name,
                                  effortChoices: liveChoices, selectedEffort: selected)
        }

        // Legacy host compatibility fallback: only show effort when an explicit saved pick is offered with its own
        // per-model `supportedEfforts`. Never guess from the ordinary new-chat model.
        let display: DisplayModel
        if let picked, let validPickedChoice {
            display = DisplayModel.parse(value: picked, choice: validPickedChoice)
        } else if let picked {
            display = DisplayModel.parse(value: picked, choice: nil)
        } else {
            display = DisplayModel(badge: nil, primary: "Automatic", isGo: false)
        }
        guard let picked, !picked.isEmpty,
              let validPickedChoice,
              let supported = validPickedChoice.supportedEfforts,
              !supported.isEmpty else {
            return GlobalRoleInfo(agentKind: agent.kind, display: display, activeModel: validPickedChoice?.value,
                                  modelOption: modelOption, effortTitle: nil, effortChoices: [], selectedEffort: nil)
        }
        let effortTitle = agent.options.first(where: \.isEffort)?.name ?? "Reasoning"
        let selected = defaults.effort(for: role, agent: agent.kind, model: picked)
            .flatMap { saved in supported.contains { $0.value == saved } ? saved : nil }
        return GlobalRoleInfo(agentKind: agent.kind, display: display, activeModel: picked,
                              modelOption: modelOption, effortTitle: effortTitle,
                              effortChoices: supported, selectedEffort: selected)
    }

    private static func makeCard(option: RemoteOption, role: String, kind: String,
                                 namesByKind: [String: String], isPrimary: Bool,
                                 modelEfforts: [String: RemoteOption]?) -> Card {
        let agentName = namesByKind[kind] ?? fallbackAgentName(for: option, role: role, kind: kind)
        let display = DisplayModel.parse(value: option.value, choice: option.choice, fallbackName: "Automatic")
        let effort: Effort? = {
            guard let effortOpt = modelEfforts?[option.id],
                  let model = effortOpt.line, !model.isEmpty else { return nil }
            let liveChoices = effortOpt.choices.filter { !$0.value.isEmpty }.map {
                AgentModelEffort(value: $0.value, name: $0.name, description: $0.line)
            }
            guard !liveChoices.isEmpty else { return nil }
            let selected = effortOpt.value.isEmpty ? nil
                : (liveChoices.contains { $0.value == effortOpt.value } ? effortOpt.value : nil)
            return Effort(optionID: option.id, model: model, title: effortOpt.name, selected: selected, choices: liveChoices)
        }()
        return Card(option: option, role: role, agentKind: kind, agentName: agentName,
                    isPrimary: isPrimary, display: display, effort: effort)
    }

    private static func fallbackAgentName(for option: RemoteOption, role: String, kind: String) -> String {
        if role == "thread" {
            let trimmed = option.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasSuffix(" threads") {
                let prefix = String(trimmed.dropLast(" threads".count)).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty { return prefix }
            }
        }
        return kind.prefix(1).uppercased() + kind.dropFirst()
    }

    private static func offeredChoices(of option: RemoteOption) -> [RemoteOption.Choice] {
        option.choices.filter { $0.onlyThere != true || $0.value == option.value }
    }

    private static func splitSlot(_ id: String) -> (role: String, kind: String)? {
        let parts = id.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, (parts[0] == "coordinator" || parts[0] == "thread"), !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }
}
