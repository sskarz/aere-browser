//
//  AgentPaneOptionsMemory.swift
//  Aere Browser
//
//  (Instant agent switch, owner request 2026-12-16) Switching agents in the chat box used to leave the model, permission
//  and thinking chips empty ("Default model", nothing else) for the second or two the agent takes to start and list its
//  settings, then they popped in. Aere still never has its own list of an agent's models or modes: it keeps the list the
//  agent itself sent last time (per agent, in Aere's settings) and shows it straight away, with the person's remembered
//  picks and Settings' permission default already applied, exactly as the chat will look once the agent answers. The
//  agent's live list replaces it the moment it arrives. An agent never seen before still starts with "Default model".
//

import AereAgentKit
import Foundation

enum AgentPaneOptionsMemory {
    /// Posted on the main actor when an agent's cached options list changes or is cleared.
    static let didChange = Notification.Name("aere.agentPane.optionsMemory.didChange")

    /// Monotonic per-harness invalidation counter. In-flight probes capture this before starting so a stale
    /// pre-invalidation response can never overwrite a cleared cache or fresh timestamp after sign-in/sign-out.
    private static var generations: [AgentPaneAgentKind: Int] = [:]
    static func generation(for kind: AgentPaneAgentKind) -> Int { generations[kind] ?? 0 }

    /// In-process live model snapshots observed during THIS app run (never loaded from persistent defaults).
    private static var liveSnapshots: [AgentPaneAgentKind: (options: [AgentChatConfigOption], observedAt: Date, generation: Int)] = [:]
    /// In-process live per-model effort observations observed during THIS app run, independently timestamped & generation-tagged.
    private static var liveModelEfforts: [AgentPaneAgentKind: [String: (option: AgentChatConfigOption?, observedAt: Date, generation: Int)]] = [:]

    static func key(_ kind: AgentPaneAgentKind) -> String { "aere.agentPane.lastOptions.\(kind.rawValue)" }
    static func modelEffortsKey(_ kind: AgentPaneAgentKind) -> String { "aere.agentPane.modelEfforts.\(kind.rawValue)" }
    static func defaultEffortValuesKey(_ kind: AgentPaneAgentKind) -> String { "aere.agentPane.defaultModelEfforts.\(kind.rawValue)" }
    static func fetchedAtKey(_ kind: AgentPaneAgentKind) -> String { "aere.agentPane.optionsFetchedAt.\(kind.rawValue)" }

    /// How long cached harness options are treated as fresh before a silent background refresh runs
    /// (catches external CLI sign-ins without reading any harness auth/config files).
    static let defaultStaleAfter: TimeInterval = 300

    /// A bound on what is kept per agent (an agent listing hundreds of models still fits; anything past it isn't kept).
    static let maxBytes = 64 * 1024

    private struct Stored: Codable {
        struct Choice: Codable {
            var value: String
            var name: String
            var description: String?
            var group: String?
            var supportedEfforts: [AgentModelEffort]?
            var defaultEffort: String?
        }
        var id: String
        var name: String
        var category: String?
        var description: String?
        var currentValue: String
        var choices: [Choice]
        var isBoolean: Bool

        init(_ option: AgentChatConfigOption) {
            id = option.id
            name = option.name
            category = option.category
            description = option.description
            currentValue = option.currentValue
            choices = option.choices.map {
                .init(value: $0.value, name: $0.name, description: $0.description, group: $0.group,
                      supportedEfforts: $0.supportedEfforts, defaultEffort: $0.defaultEffort)
            }
            isBoolean = option.isBoolean
        }

        var option: AgentChatConfigOption {
            AgentChatConfigOption(
                id: id, name: name, category: category, description: description,
                currentValue: currentValue,
                choices: choices.map {
                    .init(value: $0.value, name: $0.name, description: $0.description, group: $0.group,
                          supportedEfforts: $0.supportedEfforts, defaultEffort: $0.defaultEffort)
                },
                isBoolean: isBoolean
            )
        }
    }

    /// Cached per-model effort entry for ACP harnesses that advertise different effort options depending on the active model.
    /// `option == nil` explicitly records that the harness advertised NO effort option for that model.
    private struct StoredModelEffort: Codable {
        var option: Stored?
    }

    /// Keeps `options` as the list `kind` last sent (nothing for an empty list). `asDefaults`: its current values are the
    /// agent's own defaults (a fresh session's first list); otherwise (a chat's picks, a reopened session) the values
    /// kept earlier stay, so one chat's mode or model never shows as the next chat's. Such a list can leave out the modes at
    /// first (they stay as they were), and a mode that never asks is never taken for the agent's default.
    static func remember(_ options: [AgentChatConfigOption], for kind: AgentPaneAgentKind, asDefaults: Bool = true,
                         expectedGeneration: Int? = nil) {
        if let expectedGeneration, expectedGeneration != generation(for: kind) { return }
        guard !options.isEmpty else { return }
        let paid = options.first(where: \.isModel)?.choices.compactMap { choice in choice.pay.map { (choice.value, $0) } } ?? []
        // (Codex says it with its list, or it isn't known.)
        if !paid.isEmpty || !saysPayLater(kind) { pays[kind] = Dictionary(paid, uniquingKeysWith: { first, _ in first }) }
        _ = followsSignIns
        // Capture the incoming active model & effort BEFORE `asDefaults: false` restores previous defaults.
        let incomingModel = options.first(where: \.isModel)
        let incomingEffort = options.first(where: \.isEffort)
        var options = options
        if !asDefaults {
            let before = last(for: kind), mode = AgentPanePermissionDefault.option(in: options)
            let earlier = Dictionary(before.map { ($0.id, $0.currentValue) }, uniquingKeysWith: { first, _ in first })
            options = options.map { option in
                var kept = option
                if let value = earlier[option.id], isValid(value, for: option) {
                    kept.currentValue = value
                } else if option.id == mode?.id, AgentPanePermissionDefault.reopened(option.currentValue, in: option) == nil {
                    kept.currentValue = AgentPanePermissionDefault.ask.match(option) ?? option.currentValue
                }
                return kept
            }
            if mode == nil, let known = AgentPanePermissionDefault.option(in: before) { options.append(known) }
        }
        let stored = options.map(Stored.init)
        guard let data = try? JSONEncoder().encode(stored), data.count <= maxBytes else { return }
        let defaults = AereSettings.shared.defaults
        var didChangeAny = false
        if defaults.data(forKey: key(kind)) != data {
            defaults.set(data, forKey: key(kind))
            read[kind] = nil
            didChangeAny = true
        }
        // Record freshness timestamp even when the live list matches what was cached, so background TTL
        // refresh doesn't re-probe unnecessarily. Only stamp when the list actually includes models.
        let observedAt = Date()
        let currentGen = generation(for: kind)
        if options.contains(where: \.isModel) {
            defaults.set(observedAt, forKey: fetchedAtKey(kind))
            liveSnapshots[kind] = (options, observedAt, currentGen)
        }
        // Record per-model effort option (or its explicit absence) for harnesses that update effort options per active model.
        if let incomingModel, !incomingModel.currentValue.isEmpty,
           incomingModel.choices.first(where: { $0.value == incomingModel.currentValue })?.supportedEfforts == nil {
            liveModelEfforts[kind, default: [:]][incomingModel.currentValue] = (incomingEffort, observedAt, currentGen)
            if rememberEffort(incomingEffort, for: kind, model: incomingModel.currentValue) { didChangeAny = true }
            // Only record a harness-reported DEFAULT effort for this model from a fresh session (`asDefaults == true`),
            // never from a user's custom chat pick.
            if asDefaults, let incomingEffort, !incomingEffort.currentValue.isEmpty {
                rememberDefaultEffortValue(incomingEffort.currentValue, for: kind, model: incomingModel.currentValue)
            }
        }
        if didChangeAny {
            NotificationCenter.default.post(name: didChange, object: kind.rawValue)
        }
    }

    private static func rememberEffort(_ effort: AgentChatConfigOption?, for kind: AgentPaneAgentKind, model: String) -> Bool {
        let defaults = AereSettings.shared.defaults
        var map = (defaults.data(forKey: modelEffortsKey(kind)).flatMap { try? JSONDecoder().decode([String: StoredModelEffort].self, from: $0) }) ?? [:]
        let next = StoredModelEffort(option: effort.map(Stored.init))
        let existing = map[model]
        let existingJSON = existing.flatMap { try? JSONEncoder().encode($0) }
        let nextJSON = try? JSONEncoder().encode(next)
        guard existingJSON != nextJSON else { return false }
        map[model] = next
        guard let encoded = try? JSONEncoder().encode(map), encoded.count <= maxBytes else { return false }
        defaults.set(encoded, forKey: modelEffortsKey(kind))
        return true
    }

    private static func rememberDefaultEffortValue(_ value: String, for kind: AgentPaneAgentKind, model: String) {
        let defaults = AereSettings.shared.defaults
        var map = (defaults.dictionary(forKey: defaultEffortValuesKey(kind)) as? [String: String]) ?? [:]
        guard map[model] != value else { return }
        map[model] = value
        defaults.set(map, forKey: defaultEffortValuesKey(kind))
    }

    /// Returns the harness-reported default effort value specifically confirmed for `(kind, model)`
    /// (from per-model metadata or a fresh `asDefaults: true` observation on that exact model ID), or `nil`.
    static func confirmedDefaultEffort(for kind: AgentPaneAgentKind, model: String) -> String? {
        guard !model.isEmpty else { return nil }
        if let choice = last(for: kind).first(where: \.isModel)?.choices.first(where: { $0.value == model }),
           let supported = choice.supportedEfforts {
            guard !supported.isEmpty, let def = choice.defaultEffort, supported.contains(where: { $0.value == def }) else { return nil }
            return def
        }
        let map = AereSettings.shared.defaults.dictionary(forKey: defaultEffortValuesKey(kind)) as? [String: String]
        return map?[model]
    }

    /// Returns the observed ACP per-model effort entry for `(kind, model)`:
    /// - `nil`: never observed for this model
    /// - `.some(nil)`: explicitly observed with no effort option for this model
    /// - `.some(.some(option))`: observed with that exact effort option
    static func observedEffort(for kind: AgentPaneAgentKind, model: String) -> AgentChatConfigOption?? {
        guard let data = AereSettings.shared.defaults.data(forKey: modelEffortsKey(kind)),
              let map = try? JSONDecoder().decode([String: StoredModelEffort].self, from: data),
              let recorded = map[model] else { return nil }
        guard let option = recorded.option?.option, !option.choices.isEmpty else { return .some(nil) }
        return .some(option)
    }

    /// Returns the live effort/thinking option advertised by `kind` for `model`, or `nil` if unsupported or unobserved.
    /// Never invents or hardcodes effort choices, and never inherits another model's effort choices for an unobserved model.
    static func effortOption(for kind: AgentPaneAgentKind, model: String?) -> AgentChatConfigOption? {
        let options = last(for: kind)
        let modelOption = options.first(where: \.isModel)
        let resolvedModel = (model?.isEmpty == false ? model : nil) ?? modelOption?.currentValue
        let baseEffort = options.first(where: \.isEffort)

        // 1. Per-model capabilities reported directly on the model choice (e.g. Codex `supportedReasoningEfforts`).
        if let resolvedModel,
           let choice = modelOption?.choices.first(where: { $0.value == resolvedModel }),
           let supported = choice.supportedEfforts {
            guard !supported.isEmpty else { return nil }
            let defaultVal = choice.defaultEffort.flatMap { def in supported.contains { $0.value == def } ? def : nil } ?? supported[0].value
            return AgentChatConfigOption(
                id: baseEffort?.id ?? CodexAppServerClient.effortOptionID,
                name: baseEffort?.name ?? "Reasoning",
                category: baseEffort?.category ?? "thought_level",
                currentValue: defaultVal,
                choices: supported.map { .init(value: $0.value, name: $0.name, description: $0.description) }
            )
        }

        // 2. Per-model effort option observed from a live ACP session for this exact model.
        if let resolvedModel, let recorded = observedEffort(for: kind, model: resolvedModel) {
            return recorded
        }

        // 3. Fallback to the harness's last live advertised effort option ONLY when either no specific model was
        // requested, or the requested model positively matches a non-empty cached active model ID.
        if let requested = model, !requested.isEmpty {
            guard let activeModel = modelOption?.currentValue, !activeModel.isEmpty, requested == activeModel else {
                return nil
            }
        }
        guard let baseEffort, !baseEffort.choices.isEmpty else { return nil }
        return baseEffort
    }

    /// What paid for each model when a chat last heard it. Kept only while Aere runs: whose turn it is to pay may change meanwhile.
    private static var pays: [AgentPaneAgentKind: [String: AgentPay]] = [:]

    /// Who says it a moment after the list.
    static func saysPayLater(_ kind: AgentPaneAgentKind) -> Bool { [.claude, .opencode].contains(kind) }

    /// It doesn't hold any more, and nobody knows yet what does.
    static func forgetPay(of kind: AgentPaneAgentKind) { pays[kind] = nil }

    /// Clears pay tags, cached models, per-model effort cache, and `fetchedAt` for `kind` so the next probe
    /// fetches live options (works uniformly for every harness: Claude Code, Codex, Antigravity, OpenCode, Copilot).
    static func forget(of kind: AgentPaneAgentKind) {
        generations[kind, default: 0] += 1
        forgetPay(of: kind)
        read[kind] = nil
        liveSnapshots[kind] = nil
        liveModelEfforts[kind] = nil
        let defaults = AereSettings.shared.defaults
        let hadData = defaults.data(forKey: key(kind)) != nil
            || defaults.data(forKey: modelEffortsKey(kind)) != nil
            || defaults.dictionary(forKey: defaultEffortValuesKey(kind)) != nil
            || defaults.object(forKey: fetchedAtKey(kind)) != nil
        defaults.removeObject(forKey: key(kind))
        defaults.removeObject(forKey: modelEffortsKey(kind))
        defaults.removeObject(forKey: defaultEffortValuesKey(kind))
        defaults.removeObject(forKey: fetchedAtKey(kind))
        if hadData { NotificationCenter.default.post(name: didChange, object: kind.rawValue) }
    }

    /// When `kind`'s cached model list was last fetched live (`nil` for pre-TTL caches or after invalidation).
    static func fetchedAt(for kind: AgentPaneAgentKind) -> Date? {
        AereSettings.shared.defaults.object(forKey: fetchedAtKey(kind)) as? Date
    }

    /// True when `kind` has no cached model list, no recorded `fetchedAt`, or its cache is older than `ttl`.
    static func isStale(for kind: AgentPaneAgentKind, olderThan ttl: TimeInterval = defaultStaleAfter, now: Date = Date()) -> Bool {
        guard last(for: kind).contains(where: \.isModel), let fetched = fetchedAt(for: kind) else { return true }
        return now.timeIntervalSince(fetched) >= ttl
    }

    /// Returns the in-process live options snapshot for `kind` observed in THIS app run (never persisted from an earlier
    /// launch), if and only if it is within `ttl` and matches the current generation.
    static func liveOptions(for kind: AgentPaneAgentKind,
                            olderThan ttl: TimeInterval = defaultStaleAfter,
                            now: Date = Date()) -> [AgentChatConfigOption]? {
        guard let snapshot = liveSnapshots[kind],
              snapshot.generation == generation(for: kind),
              now.timeIntervalSince(snapshot.observedAt) < ttl,
              snapshot.options.contains(where: \.isModel) else { return nil }
        return snapshot.options
    }

    /// Returns an in-process live per-model effort observation for `(kind, model)` from THIS app run,
    /// independently checked against `ttl` and the current generation.
    /// - `nil`: unobserved in this process, stale, or from an earlier generation
    /// - `.some(nil)`: freshly observed in this process with NO effort option for this model
    /// - `.some(.some(option))`: freshly observed in this process with that exact effort option
    static func liveObservedEffort(for kind: AgentPaneAgentKind,
                                   model: String,
                                   olderThan ttl: TimeInterval = defaultStaleAfter,
                                   now: Date = Date()) -> AgentChatConfigOption?? {
        guard let entry = liveModelEfforts[kind]?[model],
              entry.generation == generation(for: kind),
              now.timeIntervalSince(entry.observedAt) < ttl else { return nil }
        guard let option = entry.option, !option.choices.isEmpty else { return .some(nil) }
        return .some(option)
    }

    /// Sets `fetchedAt` directly (tests).
    static func setFetchedAtForTests(_ date: Date?, for kind: AgentPaneAgentKind) {
        let defaults = AereSettings.shared.defaults
        if let date {
            defaults.set(date, forKey: fetchedAtKey(kind))
            if let existing = liveSnapshots[kind] {
                liveSnapshots[kind] = (existing.options, date, existing.generation)
            }
        } else {
            defaults.removeObject(forKey: fetchedAtKey(kind))
            liveSnapshots[kind] = nil
        }
    }

    /// Sets or drops an in-process live model snapshot or per-model effort timestamp (tests).
    static func setLiveTimestampForTests(_ date: Date?, for kind: AgentPaneAgentKind, model: String? = nil) {
        if let model {
            guard let date else {
                liveModelEfforts[kind]?[model] = nil
                return
            }
            if let existing = liveModelEfforts[kind]?[model] {
                liveModelEfforts[kind]?[model] = (existing.option, date, existing.generation)
            }
            return
        }
        guard let date else {
            liveSnapshots[kind] = nil
            return
        }
        if let existing = liveSnapshots[kind] {
            liveSnapshots[kind] = (existing.options, date, existing.generation)
        }
    }

    /// Simulates an app restart by clearing in-process live snapshots while keeping persisted defaults intact (tests).
    static func dropLiveSnapshotsForTests() {
        liveSnapshots = [:]
        liveModelEfforts = [:]
    }

    /// Ensures sign-in change observers are registered before the first `remember` call in a launch.
    static func startFollowingSignIns() { _ = followsSignIns }

    private static var lastSignedOut: Set<AgentPaneAgentKind> = AgentPaneSignInMemory.signedOutInSettings

    private static let followsSignIns: Void = {
        let center = NotificationCenter.default
        center.addObserver(forName: OpenCodePayLook.signInsDidChange, object: nil, queue: nil) { _ in
            let work: @MainActor () -> Void = {
                forget(of: .opencode)
                RemoteHostOptions.resetRetries(for: .opencode)
                RemoteHostOptions.broadcastOptions()
            }
            if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async { MainActor.assumeIsolated(work) } }
        }
        // General all-harness invalidation whenever ANY agent transitions signed-in ↔ signed-out.
        center.addObserver(forName: AgentPaneSignInMemory.didChange, object: nil, queue: nil) { _ in
            let work: @MainActor () -> Void = {
                let now = AgentPaneSignInMemory.signedOutInSettings
                let changed = lastSignedOut.symmetricDifference(now)
                lastSignedOut = now
                guard !changed.isEmpty else { return }
                for kind in changed {
                    if now.contains(kind) {
                        forget(of: kind)
                    } else {
                        RemoteHostOptions.markExplicitSignOut(kind, false)
                        RemoteHostOptions.resetRetries(for: kind)
                        RemoteHostOptions.signInsChanged(for: kind)
                    }
                }
                RemoteHostOptions.broadcastOptions()
            }
            if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async { MainActor.assumeIsolated(work) } }
        }
    }()

    /// `options` with that, until the agent has said it this time: the tag went and came back.
    static func paying(_ options: [AgentChatConfigOption], for kind: AgentPaneAgentKind) -> [AgentChatConfigOption] {
        guard let known = pays[kind], let at = options.firstIndex(where: \.isModel), !options[at].choices.contains(where: { $0.pay != nil }),
              !AgentPaneSignInMemory.signedOutInSettings.contains(kind) else { return options }
        var options = options
        for index in options[at].choices.indices { options[at].choices[index].pay = known[options[at].choices[index].value] }
        return options
    }

    /// Forgets every agent's list (tests).
    static func clear() {
        pays = [:]
        read = [:]
        generations = [:]
        liveSnapshots = [:]
        liveModelEfforts = [:]
        lastSignedOut = AgentPaneSignInMemory.signedOutInSettings
        for kind in AgentPaneAgentKind.allCases {
            AereSettings.shared.defaults.removeObject(forKey: key(kind))
            AereSettings.shared.defaults.removeObject(forKey: modelEffortsKey(kind))
            AereSettings.shared.defaults.removeObject(forKey: defaultEffortValuesKey(kind))
            AereSettings.shared.defaults.removeObject(forKey: fetchedAtKey(kind))
        }
    }

    /// The list `kind` last sent, as it was sent.
    static func last(for kind: AgentPaneAgentKind) -> [AgentChatConfigOption] {
        _ = followsSignIns
        guard let data = AereSettings.shared.defaults.data(forKey: key(kind)), data.count <= maxBytes else { return [] }
        if let read = read[kind], read.data == data { return read.options }
        guard let stored = try? JSONDecoder().decode([Stored].self, from: data) else { return [] }
        let options = stored.map(\.option)
        read[kind] = (data, options)
        return options
    }
    /// As last read: a connected phone hears of these with every change of a chat.
    private static var read: [AgentPaneAgentKind: (data: Data, options: [AgentChatConfigOption])] = [:]

    /// What a new chat with `kind` will show once the agent answers: its last list with the remembered picks (model,
    /// thinking…) and the permission mode new chats start in, then `picks` (made in this box before the agent answered).
    static func predicted(for kind: AgentPaneAgentKind, picks: [String: String] = [:], mustAsk: Bool = false) -> [AgentChatConfigOption] {
        var list = last(for: kind)
        guard !list.isEmpty else { return [] }
        let wanted = startingPicks(for: kind, in: list, mustAsk: mustAsk).merging(picks) { _, pick in pick }
        list = applying(wanted, to: list)
        return paying(list, for: kind)
    }

    /// The picks a new chat applies to the agent's first list: remembered model/thinking picks the agent still offers,
    /// and the mode this agent's new chats start in (as `AgentPaneChat` applies them).
    /// `mustAsk`: as in `AgentPanePermissionDefault.usual`.
    static func startingPicks(for kind: AgentPaneAgentKind, in options: [AgentChatConfigOption], mustAsk: Bool = false) -> [String: String] {
        let permission = AgentPanePermissionDefault.option(in: options)
        var wanted: [String: String] = [:]
        for option in options where option.id != permission?.id {
            guard let value = AereSettings.shared.defaults.string(forKey: AgentPaneChat.rememberedKey(kind, option.id)),
                  value != option.currentValue, isValid(value, for: option) else { continue }
            wanted[option.id] = value
        }
        if let permission, let value = AgentPanePermissionDefault.usual(for: kind, in: permission, mustAsk: mustAsk), value != permission.currentValue {
            wanted[permission.id] = value
        }
        return wanted
    }

    static func isValid(_ value: String, for option: AgentChatConfigOption) -> Bool {
        option.isBoolean ? (value == "true" || value == "false") : option.choices.contains { $0.value == value }
    }

    /// `options` with `values` as their current values (where the option takes them).
    static func applying(_ values: [String: String], to options: [AgentChatConfigOption]) -> [AgentChatConfigOption] {
        guard !values.isEmpty else { return options }
        return options.map { option in
            guard let value = values[option.id], isValid(value, for: option) else { return option }
            var changed = option
            changed.currentValue = value
            return changed
        }
    }
}
