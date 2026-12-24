//
//  TidyTabsPlanner.swift
//  Aere Browser
//
//  (M16b) Turns a list of `TidyTab`s into a validated `TidyPlan` with the on-device model.
//
//  One call when the list fits (the model's context holds the instructions, the schema, the tab lines AND the answer, so
//  the answer's size is budgeted too). More tabs than fit, or than `maxTabsPerCall` (which keeps one answer short), are
//  split into even batches, each a call of its own; groups with the same name (case-insensitive) are then merged in
//  code, and one MERGE call looks at what is left (each batch's groups as one line with a few sample titles, plus the
//  tabs no batch grouped) and decides which belong together. The result is validated as a whole, like the mod's.
//
//  The app runs `.auto`: tabs clustered by embedding in code, one call names the clusters, one refine call places the
//  leftovers; without embedding assets, vocabulary-then-assign (one call fits) or groups (batches + merge). Every path
//  ends in the same validation, so no plan reaches the sidebar that the mod would have refused. (The other strategies
//  the draft and the quality rounds measured were removed on 2026-12-09; docs/features/m16-tidy-tabs.md has their numbers.)
//
//  Calls are capped (`maxCalls`), share one deadline, and run at the `userBatch` priority. Titles, hosts and ids are
//  untrusted data in a labelled block (`AIPrompt`); nothing else about a tab is ever sent.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Foundation
import FoundationModels

/// The pipelines `.auto` chooses between (tests may pin one).
nonisolated enum TidyStrategy: String, Sendable, CaseIterable {
    /// The mod's partition, but the model lists only the groups; the ungrouped tabs are computed (complete by construction).
    /// Batches + a merge call when the list doesn't fit one call.
    case groups
    /// Categories first (one cheap call), then every tab is assigned one of those names or none (names consistent by construction).
    case vocab
    /// The shipped default: `.embedRefine` when the embedder has assets, else `.vocab` when the list fits one call (measured
    /// best), else `.groups` (`.vocab` takes one assignment call per batch and was slower at 120 tabs for no better quality).
    case auto
    /// Tabs clustered by embedding similarity in code, one model call names the clusters, then a refine call offers the
    /// named groups to the tabs left over. Falls back like `.auto` without embedding assets.
    case embedRefine
}

/// (Ink Threads, 2026-12-18) What a run knows so far, reported as it learns it, so the sidebar can show the grouping live.
/// Hints only: the plan that is applied is still the validated outcome, and a run that fails moves nothing.
nonisolated enum TidyProgress: Equatable, Sendable {
    /// Tabs that look like they belong together (ids), before the model has named them (embedding clusters).
    case related([[String]])
    /// Every group named so far, with its tabs (cumulative: each report replaces the one before).
    case named([TidyGroup])
}

@MainActor
final class TidyTabsPlanner {
    struct Outcome {
        var plan: TidyPlan
        /// Model calls made (every attempt counts).
        var calls: Int
        var batches: Int
        var usedMergePass: Bool
    }

    /// One answer stays short: at most this many tabs per call (the owner's mod sends hundreds to a big cloud model; the
    /// on-device model's answers get slower and less reliable the longer they are).
    static var maxTabsPerCall = 40
    /// Total model calls of one run.
    static var maxCalls = 10
    /// A split after an invalid answer goes this deep.
    static let maxSplitDepth = 2
    /// Quality tests only: told why an answer was rejected (the validation error and the raw answer). Never set in the app.
    /// Quality tests only: forces every tidy task's use case (nil keeps each task's own).
    static var useCaseOverride: AIUseCase?
    static var rejectionHook: ((String, String) -> Void)?
    /// The cosine threshold (of mean-centred vectors) for clustering.
    static var clusterThreshold: Float = 0.20
    /// (#1415) Below this many tabs `.auto` lets the model read every tab (vocabulary + assignment) instead of clustering
    /// embeddings first: meaning alone misses what a person groups by site or product (account.apple.com and
    /// developer.apple.com scored −0.11 after centring on the owner's Today, measured with the real embedder), and with no
    /// cluster the model was never asked. One call's worth of tabs is cheap for the model.
    static var embedMinimumTabs = 12
    /// Tests turn the embedding path off to exercise the model-only pipeline.
    static var usesEmbeddings = true
    /// The embedder the embedding pipeline uses (nil: it falls back to the model-only pipeline).
    var embedder: PageEmbedder?
    /// (Ink Threads) Told what the run has found so far (main actor; never after the run was cancelled).
    var onProgress: ((TidyProgress) -> Void)?

    private func report(_ progress: TidyProgress) {
        guard !Task.isCancelled else { return }
        onProgress?(progress)
    }

    let service: AIService
    let isIncognito: Bool
    let deadline: Date
    var strategy: TidyStrategy
    /// A batch of fewer tabs than this that came back invalid isn't split again.
    private let minimumSplit = 8
    private(set) var calls = 0
    /// Answers that passed the mod's checks as they came, passed after `TidyPlanRepair`, and failed (counts, for the quality
    /// numbers).
    private(set) var strictAnswers = 0
    private(set) var repairedAnswers = 0
    private(set) var rejectedAnswers = 0
    /// Repair near-miss answers (on; the measurements switch it off to see the strict rate).
    var repairs = true
    private(set) var contextSize: Int

    init(service: AIService, isIncognito: Bool, deadline: Date, strategy: TidyStrategy = .groups) {
        self.service = service
        self.isIncognito = isIncognito
        self.deadline = deadline
        self.strategy = strategy
        contextSize = service.contextSize
    }

    // MARK: Run

    func plan(for tabs: [TidyTab], hadExistingGroups: Bool) async throws -> Outcome {
        guard !tabs.isEmpty else { return Outcome(plan: TidyPlan(groups: [], ungrouped: []), calls: 0, batches: 0, usedMergePass: false) }
        let ids = tabs.map(\.id)
        contextSize = service.contextSize
        let configured = strategy
        defer { strategy = configured }
        var canEmbed = false
        if Self.usesEmbeddings, let embedder {
            // (A status check looks at the model files: off the main actor.)
            canEmbed = await Task.detached(priority: .userInitiated) { embedder.status == .ready }.value
        }
        if strategy == .embedRefine, !canEmbed { strategy = .auto }
        if strategy == .auto {
            // The shipped default: tabs clustered by meaning in code, one call names the clusters, one places the leftovers.
            // Without embedding assets (or with embeddings off) the earlier pipeline: vocabulary + assignment, or batches.
            if canEmbed, tabs.count >= Self.embedMinimumTabs {
                strategy = .embedRefine
            } else {
                strategy = tabs.count <= Self.maxTabsPerCall ? .vocab : .groups
            }
        }
        switch strategy {
        case .embedRefine:
            return try await planEmbed(tabs, hadExistingGroups: hadExistingGroups)
        case .vocab, .auto:
            return try await planVocab(tabs, hadExistingGroups: hadExistingGroups)
        case .groups:
            let batches = await split(lines: tabs.map(\.line), task: .tidyGroups)
            var parts: [TidyPlan] = []
            for range in batches {
                let slice = Array(tabs[range])
                parts.append(try await partition(slice, depth: 0, hadExistingGroups: batches.count == 1 ? hadExistingGroups : false))
                report(.named(Self.coalesce(parts, order: ids).groups))
            }
            var combined = Self.coalesce(parts, order: ids)
            var merged = false
            if batches.count > 1, !combined.groups.isEmpty || combined.ungrouped.count > 1 {
                // A merge call that fails (invalid answer) keeps the parts as they are; only cancelling / the deadline stop the run.
                do {
                    if let better = try await mergePass(combined, tabs: tabs) {
                        combined = better
                        merged = true
                    }
                } catch AIFailure.malformedOutput {}
            }
            let validated = try Self.finish(combined, ids: ids, hadExistingGroups: hadExistingGroups)
            return Outcome(plan: validated, calls: calls, batches: batches.count, usedMergePass: merged)
        }
    }

    private func tuned(_ task: AITask) -> AITask {
        var task = task
        if let useCase = Self.useCaseOverride { task.useCase = useCase }
        return task
    }

    private static func finish(_ plan: TidyPlan, ids: [String], hadExistingGroups: Bool) throws -> TidyPlan {
        // (#1415) No groups is an answer ("these tabs don't share a topic"), not a malformed one: the command applies
        // nothing and says so. Only a plan that groups something is validated (dissolving every existing folder included).
        if plan.groups.isEmpty { return TidyPlan(groups: [], ungrouped: ids) }
        do { return try TidyPlanValidator.validate(plan, ids: ids, hadExistingGroups: hadExistingGroups) }
        catch { throw AIFailure.malformedOutput }
    }

    // MARK: Budgeting

    /// Index ranges, in order and of about equal size, such that each batch's call fits the context window: instructions,
    /// the schema (about 4 tokens per id), the lines, and the answer (about 10 tokens per id plus a fixed part).
    func split(lines: [String], task: AITask) async -> [Range<Int>] {
        guard !lines.isEmpty else { return [] }
        let instructions = await service.tokenCount(task.instructions + "\n\n" + AIPrompt.dataWarning)
        let available = max(200, contextSize - instructions - AITokenBudget.defaultSafetyMargin - 60)
        let fixed = 150 + 220
        let perItem = 14
        let costs = lines.map { AITokenBudget.estimateTokens($0) + 1 + perItem }
        // The most tabs one call could take from the start, to know how many batches the whole list needs.
        var maxFit = 1
        var sum = fixed
        for (index, cost) in costs.enumerated() {
            sum += cost
            if sum > available { break }
            maxFit = index + 1
        }
        let perCall = max(1, min(Self.maxTabsPerCall, maxFit))
        let count = Int((Double(lines.count) / Double(perCall)).rounded(.up))
        let size = Int((Double(lines.count) / Double(count)).rounded(.up))
        var ranges: [Range<Int>] = []
        var start = 0
        while start < lines.count {
            // Even batches, but never past what fits (long titles make a batch shorter).
            var end = min(lines.count, start + size)
            var cost = fixed + costs[start..<end].reduce(0, +)
            while end - start > 1, cost > available {
                end -= 1
                cost -= costs[end]
            }
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }

    // MARK: Partition calls

    private func requestPartition(lines: [String], ids: [String], task: AITask, trusted: String, label: String,
                                  hadExistingGroups: Bool) async throws -> TidyPlan {
        try Task.checkCancellation()
        calls += 1
        guard calls <= Self.maxCalls else { throw AIFailure.failed("tooManyCalls") }
        let schema: GenerationSchema
        do { schema = try TidySchema.groupsOnly(ids: ids) } catch { throw AIFailure.failed("schema") }
        let request = AIRequest(feature: .tidyTabs, task: tuned(task),
                                prompt: AIPrompt(trusted, untrusted: [AIUntrustedBlock(label: label, text: lines.joined(separator: "\n"))]),
                                priority: .userBatch, isIncognito: isIncognito, deadline: deadline,
                                maxResponseTokens: min(task.maxResponseTokens, 12 * ids.count + 250))
        let content = try await service.generate(request, schema: schema)
        let raw = content.jsonString
        // The mod's strict check first; then the same check on a repaired near miss (what the on-device model gets wrong).
        do {
            let plan = try TidyPlanValidator.decodeGroupsOnly(json: raw, ids: ids)
            // (#1415) "No groups" is an answer: nothing moves (so no existing folder is dissolved) and the command says so.
            if plan.groups.isEmpty { strictAnswers += 1; return TidyPlan(groups: [], ungrouped: ids) }
            let valid = try TidyPlanValidator.validate(plan, ids: ids, hadExistingGroups: hadExistingGroups)
            // The prompt forbids catch-all groups; a valid answer that has one still goes through the repair (which drops it).
            if valid.groups.contains(where: { TidyPlanRepair.isCatchAll($0.name) || TidyPlanRepair.isRunaway($0, among: ids.count) }) {
                throw TidyPlanError.badName
            }
            strictAnswers += 1
            return valid
        } catch {
            Self.rejectionHook?("\(error)", raw)
            if repairs, let groups = TidyPlanRepair.looseGroups(json: raw),
               let valid = try? TidyPlanValidator.validate(TidyPlanRepair.repair(groups, ids: ids), ids: ids,
                                                           hadExistingGroups: hadExistingGroups) {
                repairedAnswers += 1
                return valid
            }
            rejectedAnswers += 1
            throw AIFailure.malformedOutput
        }
    }

    /// The mod's call for one batch; an invalid answer for a batch of eight or more is retried as two halves.
    private func partition(_ tabs: [TidyTab], depth: Int, hadExistingGroups: Bool) async throws -> TidyPlan {
        do {
            return try await requestPartition(lines: tabs.map(\.line), ids: tabs.map(\.id), task: .tidyGroups,
                                              trusted: TidyPrompt.partitionTask, label: "tabs", hadExistingGroups: hadExistingGroups)
        } catch AIFailure.malformedOutput where tabs.count >= minimumSplit && depth < Self.maxSplitDepth
            && calls + 2 <= Self.maxCalls {
            let middle = tabs.count / 2
            let first = try await partition(Array(tabs[..<middle]), depth: depth + 1, hadExistingGroups: false)
            let second = try await partition(Array(tabs[middle...]), depth: depth + 1, hadExistingGroups: false)
            return Self.coalesce([first, second], order: tabs.map(\.id))
        }
    }

    // MARK: Merge pass

    private struct Unit {
        var id: String
        var line: String
        var members: [String]
    }

    private func mergePass(_ combined: TidyPlan, tabs: [TidyTab]) async throws -> TidyPlan? {
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        var groupUnits: [Unit] = []
        for (index, group) in combined.groups.enumerated() {
            let samples = group.ids.prefix(3).compactMap { byID[$0]?.title }.map { String($0.prefix(40)) }.joined(separator: "; ")
            let unitID = "g\(index)"
            groupUnits.append(Unit(id: unitID, line: "\(unitID) | \(group.name) (\(group.ids.count) tabs) | \(samples)", members: group.ids))
        }
        // Only the groups are offered (measured: with the loose tabs too, the small model invents groups out of them and
        // repeats units). Tabs left over stay ungrouped.
        for candidate in [groupUnits] {
            guard candidate.count >= 2 else { continue }
            let ranges = await split(lines: candidate.map(\.line), task: .tidyGroupsMerge)
            guard ranges.count == 1, calls < Self.maxCalls else { continue }
            let plan = try await requestPartition(lines: candidate.map(\.line), ids: candidate.map(\.id), task: .tidyGroupsMerge,
                                                  trusted: TidyPrompt.mergeTask, label: "units", hadExistingGroups: false)
            let members = Dictionary(uniqueKeysWithValues: candidate.map { ($0.id, $0.members) })
            var groups: [TidyGroup] = []
            var consumed = Set<String>()
            for group in plan.groups {
                groups.append(TidyGroup(name: group.name, ids: group.ids.flatMap { members[$0] ?? [] }))
                consumed.formUnion(group.ids)
            }
            // A group unit the model left alone stays the group it was; a tab unit stays ungrouped.
            for unit in candidate where !consumed.contains(unit.id) {
                if let index = Int(unit.id.dropFirst()), unit.id.hasPrefix("g"), combined.groups.indices.contains(index) {
                    groups.append(combined.groups[index])
                }
            }
            let grouped = Set(groups.flatMap(\.ids))
            let ungrouped = combined.ungrouped.filter { !grouped.contains($0) }
            return Self.coalesce([TidyPlan(groups: groups, ungrouped: ungrouped)], order: tabs.map(\.id))
        }
        return nil
    }

    // MARK: Code-side merging

    /// The parts as one plan: groups with the same name (case-insensitive) become one, a tab that ends up in a group is
    /// no longer ungrouped, groups keep their first appearance's order, and `order` orders the ungrouped tabs.
    static func coalesce(_ parts: [TidyPlan], order: [String]) -> TidyPlan {
        var groups: [TidyGroup] = []
        var index: [String: Int] = [:]
        var grouped = Set<String>()
        for part in parts {
            for group in part.groups {
                let key = group.name.lowercased()
                let fresh = group.ids.filter { grouped.insert($0).inserted }
                if let at = index[key] {
                    groups[at].ids.append(contentsOf: fresh)
                } else if !fresh.isEmpty {
                    index[key] = groups.count
                    groups.append(TidyGroup(name: group.name, ids: fresh))
                }
            }
        }
        let ungrouped = Set(parts.flatMap(\.ungrouped)).subtracting(grouped)
        return TidyPlan(groups: groups, ungrouped: order.filter { ungrouped.contains($0) })
    }

    // MARK: Vocabulary then assign

    /// A category name from the model: one line, at most 24 characters, never a catch-all or "none".
    static func categoryNames(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for item in raw {
            let name = TidyText.shortened(TidyText.collapsed(item))
            guard !name.isEmpty, !TidyPlanRepair.isCatchAll(name), name.lowercased() != "none",
                  seen.insert(topicKey(name)).inserted else { continue }
            names.append(name)
        }
        return Array(names.prefix(10))
    }

    /// At most 40 lines, evenly spread, for the vocabulary call.
    static func sample(_ lines: [String], limit: Int = 40) -> [String] {
        guard lines.count > limit else { return lines }
        return (0..<limit).map { lines[$0 * lines.count / limit] }
    }

    private func vocabulary(for tabs: [TidyTab]) async throws -> [String] {
        try Task.checkCancellation()
        calls += 1
        guard calls <= Self.maxCalls else { throw AIFailure.failed("tooManyCalls") }
        let schema: GenerationSchema
        do { schema = try TidySchema.vocabulary() } catch { throw AIFailure.failed("schema") }
        let lines = Self.sample(tabs.map(\.line))
        let request = AIRequest(feature: .tidyTabs, task: tuned(.tidyVocab),
                                prompt: AIPrompt(TidyPrompt.vocabTask, untrusted: [AIUntrustedBlock(label: "tabs", text: lines.joined(separator: "\n"))]),
                                priority: .userBatch, isIncognito: isIncognito, deadline: deadline,
                                maxResponseTokens: AITask.tidyVocab.maxResponseTokens)
        let content = try await service.generate(request, schema: schema)
        Self.rejectionHook?("vocabAnswer", content.jsonString)
        guard let data = content.jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["categories"] as? [Any] else { throw AIFailure.malformedOutput }
        return Self.categoryNames(list.compactMap { $0 as? String })
    }

    /// One assignment call: id -> category (only valid ids and categories; the first answer for an id wins).
    private func assignments(_ tabs: [TidyTab], among categories: [String], task: AITask, instructions: String, categoryLabel: String,
                             categoryLines: String) async throws -> [String: String] {
        try Task.checkCancellation()
        calls += 1
        guard calls <= Self.maxCalls else { throw AIFailure.failed("tooManyCalls") }
        let ids = tabs.map(\.id)
        let allowed = categories + ["none"]
        let schema: GenerationSchema
        do { schema = try TidySchema.assignments(ids: ids, categories: allowed) } catch { throw AIFailure.failed("schema") }
        let request = AIRequest(feature: .tidyTabs, task: tuned(task),
                                prompt: AIPrompt(instructions, untrusted: [
                                    AIUntrustedBlock(label: "tabs", text: tabs.map(\.line).joined(separator: "\n")),
                                    AIUntrustedBlock(label: categoryLabel, text: categoryLines),
                                ]),
                                priority: .userBatch, isIncognito: isIncognito, deadline: deadline,
                                maxResponseTokens: min(task.maxResponseTokens, 16 * ids.count + 100))
        let content = try await service.generate(request, schema: schema)
        Self.rejectionHook?("assignAnswer", content.jsonString)
        guard let data = content.jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["assignments"] as? [Any] else { rejectedAnswers += 1; throw AIFailure.malformedOutput }
        let validIDs = Set(ids)
        let validCategories = Set(categories)
        var result: [String: String] = [:]
        for case let entry as [String: Any] in list {
            guard let id = entry["id"] as? String, let category = entry["category"] as? String, validIDs.contains(id),
                  validCategories.contains(category), result[id] == nil else { continue }
            result[id] = category
        }
        strictAnswers += 1
        return result
    }

    private func planVocab(_ tabs: [TidyTab], hadExistingGroups: Bool) async throws -> Outcome {
        let ids = tabs.map(\.id)
        let names = try await vocabulary(for: tabs)
        guard names.count >= 1 else {
            return Outcome(plan: try Self.finish(TidyPlan(groups: [], ungrouped: ids), ids: ids, hadExistingGroups: hadExistingGroups),
                           calls: calls, batches: 0, usedMergePass: false)
        }
        let batches = await split(lines: tabs.map(\.line), task: .tidyAssign)
        var assigned: [String: String] = [:]
        func groupsSoFar() -> [TidyGroup] {
            var members: [String: [String]] = [:]
            for tab in tabs { if let category = assigned[tab.id], category != "none" { members[category, default: []].append(tab.id) } }
            return names.compactMap { name in members[name].flatMap { $0.count >= 2 ? TidyGroup(name: name, ids: $0) : nil } }
        }
        for range in batches {
            let slice = Array(tabs[range])
            let answer = try await assignments(slice, among: names, task: .tidyAssign, instructions: TidyPrompt.assignTask,
                                               categoryLabel: "categories", categoryLines: names.joined(separator: "\n"))
            assigned.merge(answer) { first, _ in first }
            report(.named(groupsSoFar()))
        }
        let groups = groupsSoFar()
        let grouped = Set(groups.flatMap(\.ids))
        let plan = TidyPlan(groups: groups, ungrouped: ids.filter { !grouped.contains($0) })
        return Outcome(plan: try Self.finish(plan, ids: ids, hadExistingGroups: hadExistingGroups), calls: calls, batches: batches.count,
                       usedMergePass: false)
    }

    // MARK: Embeddings

    /// Unit vectors for every tab (nil where the embedder gave none), computed off the main actor in chunks so a cancel lands.
    private func embeddings(_ texts: [String]) async throws -> [[Float]?] {
        guard let embedder else { return texts.map { _ in nil } }
        var result: [[Float]?] = []
        var start = 0
        while start < texts.count {
            try Task.checkCancellation()
            guard Date() < deadline else { throw AIFailure.timedOut }
            let chunk = Array(texts[start..<min(texts.count, start + 16)])
            let vectors = await Task.detached(priority: .userInitiated) { chunk.map { embedder.embed($0)?.values } }.value
            result += vectors
            start += 16
        }
        return result
    }

    /// Cluster in code, name with one model call (batched only when the cluster lines don't fit one call), then the refine
    /// call for the tabs left over.
    private func planEmbed(_ tabs: [TidyTab], hadExistingGroups: Bool) async throws -> Outcome {
        let ids = tabs.map(\.id)
        let vectors = try await embeddings(tabs.map { TidyClustering.text(for: $0) })
        let present = vectors.indices.filter { vectors[$0] != nil }
        let centred = TidyClustering.centered(present.map { vectors[$0]! })
        let threshold = Self.clusterThreshold
        let maximum = max(10, min(tabs.count / 2, 30))
        let clusters = await Task.detached(priority: .userInitiated) {
            TidyClustering.cluster(centred, threshold: threshold, maximumSize: maximum)
        }.value.map { $0.map { present[$0] } }
        guard !clusters.isEmpty else {
            // (#1415) Nothing close by meaning: let the model read the tabs when they fit one call, rather than ending
            // with no model call at all.
            if tabs.count <= Self.maxTabsPerCall { return try await planVocab(tabs, hadExistingGroups: hadExistingGroups) }
            return Outcome(plan: try Self.finish(TidyPlan(groups: [], ungrouped: ids), ids: ids, hadExistingGroups: hadExistingGroups),
                           calls: calls, batches: 0, usedMergePass: false)
        }
        report(.related(clusters.filter { $0.count >= 2 }.map { $0.map { ids[$0] } }))
        let units = clusters.enumerated().map { index, members -> (id: String, members: [Int], line: String) in
            let shown = members.prefix(clusters.count > 12 ? 3 : 5).map { index -> String in
                let tab = tabs[index]
                let title = String(tab.title.prefix(60))
                return tab.host.isEmpty ? title : "\(title) (\(tab.host))"
            }.joined(separator: "; ")
            return ("c\(index)", members, "c\(index) | \(members.count) tabs | \(shown)")
        }
        let ranges = await split(lines: units.map(\.line), task: .tidyName)
        var names: [String: String] = [:]
        // Same name (by `topicKey`) = one group; "none", catch-alls and unknown ids dissolve.
        func named() -> [TidyGroup] {
            var order: [String] = []
            var spelling: [String: String] = [:]
            var members: [String: [String]] = [:]
            for unit in units {
                guard let raw = names[unit.id] else { continue }
                let name = TidyText.shortened(TidyText.collapsed(raw))
                guard !name.isEmpty, !TidyPlanRepair.isCatchAll(name), name.lowercased() != "none" else { continue }
                let key = Self.topicKey(name)
                if members[key] == nil { order.append(key); spelling[key] = name }
                members[key, default: []] += unit.members.map { ids[$0] }
            }
            return order.compactMap { key -> TidyGroup? in
                guard let list = members[key], list.count >= 2 else { return nil }
                return TidyGroup(name: spelling[key] ?? key, ids: list)
            }
        }
        for range in ranges {
            names.merge(try await clusterNames(Array(units[range]).map { ($0.id, $0.line) })) { first, _ in first }
            report(.named(named()))
        }
        let groups = named()
        let grouped = Set(groups.flatMap(\.ids))
        var plan = TidyPlan(groups: groups, ungrouped: ids.filter { !grouped.contains($0) })
        if !plan.groups.isEmpty, !plan.ungrouped.isEmpty {
            do { plan = try await refinePass(plan, tabs: tabs) } catch AIFailure.malformedOutput {}
        }
        return Outcome(plan: try Self.finish(plan, ids: ids, hadExistingGroups: hadExistingGroups), calls: calls,
                       batches: ranges.count, usedMergePass: false)
    }

    private func clusterNames(_ units: [(String, String)]) async throws -> [String: String] {
        try Task.checkCancellation()
        calls += 1
        guard calls <= Self.maxCalls else { throw AIFailure.failed("tooManyCalls") }
        let ids = units.map(\.0)
        let schema: GenerationSchema
        do { schema = try TidySchema.clusterNames(ids: ids) } catch { throw AIFailure.failed("schema") }
        let request = AIRequest(feature: .tidyTabs, task: tuned(.tidyName),
                                prompt: AIPrompt(TidyPrompt.nameTask, untrusted: [AIUntrustedBlock(label: "clusters", text: units.map(\.1).joined(separator: "\n"))]),
                                priority: .userBatch, isIncognito: isIncognito, deadline: deadline,
                                maxResponseTokens: min(AITask.tidyName.maxResponseTokens, 24 * ids.count + 100))
        let content = try await service.generate(request, schema: schema)
        Self.rejectionHook?("nameAnswer", content.jsonString)
        guard let data = content.jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["clusters"] as? [Any] else { rejectedAnswers += 1; throw AIFailure.malformedOutput }
        let valid = Set(ids)
        var result: [String: String] = [:]
        for case let entry as [String: Any] in list {
            guard let id = entry["id"] as? String, let name = entry["name"] as? String, valid.contains(id), result[id] == nil else { continue }
            result[id] = name
        }
        strictAnswers += 1
        return result
    }

    // MARK: Refine

    /// Offers the groups to the tabs no group took; a tab only moves into an existing group, never into a new one.
    private func refinePass(_ plan: TidyPlan, tabs: [TidyTab]) async throws -> TidyPlan {
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        let names = plan.groups.map(\.name)
        let groupLines = plan.groups.map { group -> String in
            let samples = group.ids.prefix(3).compactMap { byID[$0]?.title }.map { String($0.prefix(40)) }.joined(separator: "; ")
            return "\(group.name) (\(group.ids.count) tabs) | \(samples)"
        }.joined(separator: "\n")
        let left = plan.ungrouped.compactMap { byID[$0] }
        var groups = plan.groups
        var moved = Set<String>()
        let ranges = await split(lines: left.map(\.line), task: .tidyRefine)
        for range in ranges {
            guard calls < Self.maxCalls else { break }
            let answer = try await assignments(Array(left[range]), among: names, task: .tidyRefine, instructions: TidyPrompt.refineTask,
                                               categoryLabel: "groups", categoryLines: groupLines)
            for (id, name) in answer where name != "none" {
                if let index = groups.firstIndex(where: { $0.name == name }) { groups[index].ids.append(id); moved.insert(id) }
            }
        }
        return TidyPlan(groups: groups, ungrouped: plan.ungrouped.filter { !moved.contains($0) })
    }

    // MARK: Names

    /// A topic's words as a comparison key: lower case, letters and digits, a trailing plural "s" dropped.
    static func topicKey(_ topic: String) -> String {
        let words = TidyText.collapsed(topic).lowercased().split { !($0.isLetter || $0.isNumber) }.map { word -> String in
            var word = String(word)
            if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { word.removeLast() }
            return word
        }
        return words.joined(separator: " ")
    }
}
