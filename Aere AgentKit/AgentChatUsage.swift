//
//  AgentChatUsage.swift
//  AereAgentKit
//
//  (Inkwell, 2026-12-16) What a chat's agent itself says about its usage: how full the chat's context is, what the
//  session cost, the tokens of the last reply (and of the whole chat when the agent keeps that total), and the account's
//  plan limits. Only what the agent reports: nothing is estimated, and a part the agent doesn't report stays nil, so
//  the pane leaves it out. Aere never reads an agent's credentials or calls a provider itself.
//
//  Sources:
//  - ACP `session/update` `usage_update` {used, size, cost?{amount, currency}, cumulativeUsage?} (context and cost;
//    Claude Code, OpenCode, Antigravity), the `usage` of `session/prompt`'s answer (the turn's tokens) and its
//    `_meta.quota.model_usage` (Claude Code / codex-acp: the turn's tokens by model).
//  - ACP `quota/status` / `quota/status_update` {pools:[{poolId, label, state, meters:[{meterId, label, usedPercent,
//    used, limit, unit, resetsAt, status}]}]} (Claude Code's plan limits), only from an agent that advertises
//    `agentCapabilities.quota`; `auth/status` {accounts:[{label, active, _meta.claudeCode.kind}]} names the account.
//  - Codex app-server `thread/tokenUsage/updated` {tokenUsage:{total, last, modelContextWindow}} and
//    `account/rateLimits/read` / `account/rateLimits/updated` {rateLimits:{limitId, limitName, primary/secondary:
//    {usedPercent, windowDurationMins, resetsAt}, credits, planType}}. The last reply is how much `total` grew in its
//    turn. `account/usage/read` {dailyUsageBuckets:[{startDate, tokens}]}: the account's tokens, day by day.
//
//  - OpenCode's own local service, `/api/experimental/usage/limits` {go: {rolling, weekly, monthly: {percent, limited,
//    resetsAt}}}: the Go plan (`OpenCodeGoLook`).
//
//  Token fields differ between agents: some count cached input inside `inputTokens` (ACP, OpenAI), others beside it
//  (Anthropic), and OpenCode counts thinking beside the output. `Tokens.shape` works out which from the total, and
//  nothing is derived when the counts don't add up in a known way.
//

import Foundation

nonisolated public struct AgentChatUsage: Sendable, Equatable {
    /// One set of token counts, as the agent reported them (nil: not reported).
    public struct Tokens: Sendable, Equatable {
        public var total: Int
        public var input: Int?
        public var output: Int?
        /// Part of `output`: thinking / reasoning.
        public var thought: Int?
        public var cacheRead: Int?
        public var cacheWrite: Int?

        public init(total: Int, input: Int? = nil, output: Int? = nil, thought: Int? = nil, cacheRead: Int? = nil, cacheWrite: Int? = nil) {
            self.total = total
            self.input = input
            self.output = output
            self.thought = thought
            self.cacheRead = cacheRead
            self.cacheWrite = cacheWrite
        }

        /// How the agent's counts add up (agents differ), worked out from the total. Nil: they don't add up in a known
        /// way, so nothing is derived from them.
        public enum Shape: Sendable, Equatable {
            /// ACP / OpenAI: `input` holds the cache counts, `output` holds the thinking; total = input + output.
            case cacheInsideInput
            /// Anthropic: `input` is only the new input, the cache counts sit beside it; total = all four.
            case cacheBesideInput
            /// OpenCode: thinking sits beside `output` too; total = input + output + thought + both cache counts.
            case thoughtBesideOutput
        }

        public var shape: Shape? {
            guard let input, let output else { return nil }
            let cache = (cacheRead ?? 0) + (cacheWrite ?? 0)
            if total == input + output { return .cacheInsideInput }
            if total == input + output + cache { return .cacheBesideInput }
            if let thought, thought > 0, total == input + output + thought + cache { return .thoughtBesideOutput }
            return nil
        }

        /// Input that came neither from nor into the cache (the same whether the agent counts cached input inside
        /// `input` or beside it). Nil when the counts don't add up in a known way.
        public var newInput: Int? {
            guard let input, let shape else { return nil }
            switch shape {
            case .cacheInsideInput: return max(0, input - (cacheRead ?? 0) - (cacheWrite ?? 0))
            case .cacheBesideInput, .thoughtBesideOutput: return input
            }
        }

        /// The thinking is counted inside `output` (true), beside it (false), or it's not known (nil).
        public var thoughtInsideOutput: Bool? {
            guard let shape else { return nil }
            return shape != .thoughtBesideOutput
        }

        /// The share of the input that was read from the cache (0…1), when the counts add up in a known way.
        public var cacheShare: Double? {
            guard let read = cacheRead, let input, let shape else { return nil }
            let allInput = shape == .cacheInsideInput ? input : input + read + (cacheWrite ?? 0)
            return allInput > 0 ? min(1, Double(read) / Double(allInput)) : nil
        }

        /// What a running total gained since it was `earlier`. Nil: nothing, or a count went back (it isn't the same total).
        public func gained(since earlier: Tokens) -> Tokens? {
            guard total > earlier.total else { return nil }
            var gained = Tokens(total: total - earlier.total)
            for part in [\Tokens.input, \.output, \.thought, \.cacheRead, \.cacheWrite] {
                guard let now = self[keyPath: part] else { continue }
                let was = earlier[keyPath: part] ?? 0
                guard now >= was else { return nil }
                gained[keyPath: part] = now - was
            }
            return gained
        }
    }

    public struct ModelTokens: Sendable, Equatable {
        public var model: String
        public var tokens: Tokens
        public init(model: String, tokens: Tokens) { self.model = model; self.tokens = tokens }
    }

    /// One day of the account, in all its chats.
    public struct Day: Sendable, Equatable {
        /// "2026-12-25", as the agent says it.
        public var date: String
        public var tokens: Int
        public init(date: String, tokens: Int) { self.date = date; self.tokens = tokens }
    }

    /// One limit of a plan (a 5-hour window, a weekly window, a spend cap).
    public struct Meter: Sendable, Equatable {
        public var id: String
        public var label: String
        /// 0…100.
        public var usedPercent: Double?
        public var used: Double?
        public var limit: Double?
        /// What's left (a balance), when the agent reports that instead of (or beside) `used`.
        public var remaining: Double?
        public var unit: String?
        public var resetsAt: Date?
        /// `ok`, `warning`, `exceeded` (or nil).
        public var status: String?
        /// A value with no bar (Codex's credit balance).
        public var text: String?

        public init(id: String, label: String, usedPercent: Double? = nil, used: Double? = nil, limit: Double? = nil, remaining: Double? = nil,
                    unit: String? = nil, resetsAt: Date? = nil, status: String? = nil, text: String? = nil) {
            self.id = id
            self.label = label
            self.usedPercent = usedPercent
            self.used = used
            self.limit = limit
            self.remaining = remaining
            self.unit = unit
            self.resetsAt = resetsAt
            self.status = status
            self.text = text
        }
    }

    /// One allowance (a plan, a model's weekly allowance, extra usage).
    public struct Pool: Sendable, Equatable {
        public var id: String
        public var label: String?
        public var description: String?
        /// `available`, `exhausted`, `unavailable` (or nil).
        public var state: String?
        public var meters: [Meter]

        public init(id: String, label: String? = nil, description: String? = nil, state: String? = nil, meters: [Meter] = []) {
            self.id = id
            self.label = label
            self.description = description
            self.state = state
            self.meters = meters
        }
    }

    /// Tokens in the chat's context now, and the model's window.
    public var contextUsed: Int?
    public var contextSize: Int?
    /// What the session cost so far, as the agent counts it.
    public var cost: Double?
    public var costCurrency: String?
    /// The last reply's tokens (the `session/prompt` answer).
    public var lastTurn: Tokens?
    public var lastTurnModels: [ModelTokens] = []
    /// The whole chat's tokens, only when the agent keeps that total (ACP `cumulativeUsage`, Codex `total`).
    public var chatTotal: Tokens?
    public var chatTotalModels: [ModelTokens] = []
    /// The account's last days, the oldest first.
    public var days: [Day] = []
    /// The account's limits (in the agent's order).
    public var pools: [Pool] = []
    /// `pools` is empty because none count for this chat (OpenCode on a model that isn't its Go plan's), not because nothing was said yet.
    public var hasNoPools = false
    /// The account the agent uses ("Claude Max", "Anthropic API key").
    public var accountLabel: String?
    /// The agent said the account is a subscription (true) or pays per token (false); nil: it didn't say.
    public var isSubscription: Bool?

    public init() {}

    /// Nothing reported yet.
    public var isEmpty: Bool { self == AgentChatUsage() }

    /// How full the context is (0…1), when both counts are known.
    public var contextFraction: Double? {
        guard let used = contextUsed, let size = contextSize, size > 0 else { return nil }
        return min(1, max(0, Double(used) / Double(size)))
    }

    /// The agent reported limits to show.
    public var hasLimits: Bool { pools.contains { !$0.meters.isEmpty || $0.description != nil } }

    /// When a plan that is used up can be used again (`distantFuture`: the agent didn't say). Nil: none is.
    public var spentUntil: Date? {
        let spent = pools.filter { pool in pool.state == "exhausted" || pool.meters.contains { $0.status == "exceeded" } }
        guard !spent.isEmpty else { return nil }
        return spent.flatMap(\.meters).filter { $0.status == "exceeded" }.compactMap(\.resetsAt).max() ?? .distantFuture
    }

    /// This report with the parts it hasn't reported yet taken from `earlier`: a woken chat's new agent process starts
    /// with nothing, and its first reports are partial (an account, a plan), so the chat keeps what it knew until the
    /// agent reports it afresh.
    public func filled(from earlier: AgentChatUsage) -> AgentChatUsage {
        var merged = self
        if merged.contextUsed == nil { merged.contextUsed = earlier.contextUsed }
        if merged.contextSize == nil { merged.contextSize = earlier.contextSize }
        if merged.cost == nil { merged.cost = earlier.cost; merged.costCurrency = earlier.costCurrency }
        if merged.lastTurn == nil { merged.lastTurn = earlier.lastTurn; merged.lastTurnModels = earlier.lastTurnModels }
        if merged.chatTotal == nil { merged.chatTotal = earlier.chatTotal; merged.chatTotalModels = earlier.chatTotalModels }
        if merged.days.isEmpty { merged.days = earlier.days }
        if merged.pools.isEmpty, !merged.hasNoPools { merged.pools = earlier.pools }
        if merged.accountLabel == nil { merged.accountLabel = earlier.accountLabel }
        if merged.isSubscription == nil, !merged.hasNoPools { merged.isSubscription = earlier.isSubscription }
        return merged
    }

    /// What is kept from before the agent woke (`filled`), now that it ended a turn. When the chat's total grew and the agent didn't say
    /// by how much in that turn, the reply from before is not the last one any more.
    public func afterTurn(total: Tokens?, was: Tokens?) -> AgentChatUsage {
        guard lastTurn != nil, let total, total != was else { return self }
        var left = self
        (left.lastTurn, left.lastTurnModels) = (nil, [])
        return left
    }

    /// `self` (what a chat knew before its agent restarted) less every part `reported` covers: once the new agent has
    /// reported a part, its own value (even a later nil) stands.
    public func dropping(whatIsIn reported: AgentChatUsage) -> AgentChatUsage {
        var left = self
        if reported.contextUsed != nil { left.contextUsed = nil }
        if reported.contextSize != nil { left.contextSize = nil }
        if reported.cost != nil { left.cost = nil; left.costCurrency = nil }
        if reported.lastTurn != nil { left.lastTurn = nil; left.lastTurnModels = [] }
        if reported.chatTotal != nil { left.chatTotal = nil; left.chatTotalModels = [] }
        if !reported.days.isEmpty { left.days = [] }
        if !reported.pools.isEmpty || reported.hasNoPools { left.pools = [] }
        if reported.accountLabel != nil { left.accountLabel = nil }
        if reported.isSubscription != nil || reported.hasNoPools { left.isSubscription = nil }
        return left
    }
}

extension RemoteUsage.TokenTotals {
    /// Converts raw `AgentChatUsage.Tokens` using `shape` so cached and reasoning tokens are never double-counted.
    /// When `shape` is unrecognized, preserves only the reported grand total and omits ambiguous categories.
    public static func from(_ tokens: AgentChatUsage.Tokens, models: [AgentChatUsage.ModelTokens] = [],
                            agent: String, model: String? = nil, unreportedTurns: Int = 0) -> RemoteUsage.TokenTotals {
        let normalizedInput: Int
        let normalizedOutput: Int
        let cacheRead: Int
        let cacheWrite: Int
        let normalizedThought: Int?
        switch tokens.shape {
        case .cacheInsideInput:
            cacheRead = max(0, tokens.cacheRead ?? 0)
            cacheWrite = max(0, tokens.cacheWrite ?? 0)
            normalizedInput = tokens.newInput ?? max(0, (tokens.input ?? 0) - cacheRead - cacheWrite)
            normalizedOutput = max(0, tokens.output ?? 0)
            normalizedThought = tokens.thought.flatMap { $0 >= 0 && $0 <= normalizedOutput ? $0 : nil }
        case .cacheBesideInput:
            cacheRead = max(0, tokens.cacheRead ?? 0)
            cacheWrite = max(0, tokens.cacheWrite ?? 0)
            normalizedInput = max(0, tokens.input ?? 0)
            normalizedOutput = max(0, tokens.output ?? 0)
            normalizedThought = tokens.thought.flatMap { $0 >= 0 && $0 <= normalizedOutput ? $0 : nil }
        case .thoughtBesideOutput:
            cacheRead = max(0, tokens.cacheRead ?? 0)
            cacheWrite = max(0, tokens.cacheWrite ?? 0)
            normalizedInput = max(0, tokens.input ?? 0)
            let thought = max(0, tokens.thought ?? 0)
            normalizedOutput = max(0, (tokens.output ?? 0) + thought)
            normalizedThought = thought
        case nil:
            // Unrecognized shape: parts may overlap (e.g. partial report with cache inside input), so keep only total.
            normalizedInput = 0
            normalizedOutput = 0
            cacheRead = 0
            cacheWrite = 0
            normalizedThought = nil
        }
        let entries: [ModelEntry]?
        if !models.isEmpty {
            entries = Self.mergeModels(models.map { row in
                let sub = from(row.tokens, agent: agent, model: row.model)
                return ModelEntry(agent: agent, model: row.model, total: sub.total, input: sub.input,
                                  output: sub.output, cacheRead: sub.cacheRead, cacheWrite: sub.cacheWrite)
            })
        } else if let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty, tokens.total > 0 {
            entries = [ModelEntry(agent: agent, model: model, total: tokens.total, input: normalizedInput,
                                  output: normalizedOutput, cacheRead: cacheRead, cacheWrite: cacheWrite)]
        } else {
            entries = nil
        }
        return RemoteUsage.TokenTotals(total: tokens.total, input: normalizedInput, output: normalizedOutput,
                                       cacheRead: cacheRead, cacheWrite: cacheWrite, thought: normalizedThought,
                                       unreportedTurns: unreportedTurns, byModel: entries)
    }
}

/// Monotonic cumulative token ledger for one chat, safe across process restarts, session resumes, agent switches,
/// late cumulative snapshots, missing cumulative snapshots, per-turn-only agents, and zero-reporting turns.
nonisolated public struct AgentChatTokenLedger: Codable, Equatable, Sendable {
    /// Totals banked from prior sessions (e.g. before an agent switch) plus confirmed `unreportedTurns`.
    public var base: RemoteUsage.TokenTotals
    /// Session ID associated with the active session fields below (prevents double-counting on resume).
    public var sessionID: String?
    /// Latest cumulative snapshot reported by `sessionID` (replaced monotonically, never added).
    public var current: RemoteUsage.TokenTotals?
    /// Per-turn reports accumulated for `sessionID` before a cumulative snapshot caught up to them.
    public var sessionTurnDeltas: RemoteUsage.TokenTotals?
    /// Baseline cumulative snapshot when a turn-only report arrived after cumulative mode started without matching growth.
    public var pendingCumulativeBaseline: RemoteUsage.TokenTotals?
    /// Turn-only deltas received after `pendingCumulativeBaseline`, awaiting a catching-up cumulative snapshot.
    public var pendingTurnDelta: RemoteUsage.TokenTotals?
    /// Whether the active session ever emitted a cumulative `chatTotal`.
    public var usesCumulative: Bool
    /// Active-session total watermark recorded at the start of the current turn (`beginTurn()`).
    public var turnStartSessionTotal: Int?

    public init(base: RemoteUsage.TokenTotals = .zero, sessionID: String? = nil,
                current: RemoteUsage.TokenTotals? = nil, sessionTurnDeltas: RemoteUsage.TokenTotals? = nil,
                pendingCumulativeBaseline: RemoteUsage.TokenTotals? = nil, pendingTurnDelta: RemoteUsage.TokenTotals? = nil,
                usesCumulative: Bool = false, turnStartSessionTotal: Int? = nil) {
        self.base = base
        self.sessionID = sessionID
        self.current = current
        self.sessionTurnDeltas = sessionTurnDeltas
        self.pendingCumulativeBaseline = pendingCumulativeBaseline
        self.pendingTurnDelta = pendingTurnDelta
        self.usesCumulative = usesCumulative
        self.turnStartSessionTotal = turnStartSessionTotal
    }

    /// Marks the start of a new turn so partial late cumulative catch-ups cannot hide the new turn's uncovered delta.
    public mutating func beginTurn() {
        turnStartSessionTotal = activeSessionTotal.total
    }

    private var activeSessionTotal: RemoteUsage.TokenTotals {
        let estimatedFromPending: RemoteUsage.TokenTotals? = {
            guard let pendingTurnDelta, !pendingTurnDelta.isEmpty else { return nil }
            let baseline = pendingCumulativeBaseline ?? current ?? .zero
            return baseline + pendingTurnDelta
        }()
        let candidates = [current, sessionTurnDeltas, estimatedFromPending].compactMap { $0 }.filter { !$0.isEmpty }
        guard let best = candidates.max(by: { $0.total < $1.total }) else { return .zero }
        return best
    }

    public var isEmpty: Bool { base.isEmpty && activeSessionTotal.isEmpty }

    public var total: RemoteUsage.TokenTotals {
        let session = activeSessionTotal
        return session.isEmpty ? base : base + session
    }

    /// Moves the reconciled active session total into `base` when starting a genuinely different session or agent.
    public mutating func bankCurrent(newSessionID: String?) {
        let session = activeSessionTotal
        if !session.isEmpty {
            base = base + session
        }
        self.current = nil
        self.sessionTurnDeltas = nil
        self.pendingCumulativeBaseline = nil
        self.pendingTurnDelta = nil
        self.sessionID = newSessionID
        self.usesCumulative = false
        self.turnStartSessionTotal = nil
    }

    /// Records a cumulative `chatTotal` snapshot (`AgentChatUsage.chatTotal`).
    /// Returns true when the visible ledger total changed.
    @discardableResult
    public mutating func recordCumulative(_ tokens: AgentChatUsage.Tokens, models: [AgentChatUsage.ModelTokens] = [],
                                          agent: String, model: String? = nil, sessionID incomingSession: String? = nil) -> Bool {
        guard tokens.total > 0 else { return false }
        let before = total
        let incoming = RemoteUsage.TokenTotals.from(tokens, models: models, agent: agent, model: model)
        if let incomingSession, !incomingSession.isEmpty {
            if let existing = sessionID, !existing.isEmpty, existing != incomingSession {
                bankCurrent(newSessionID: incomingSession)
            } else {
                sessionID = incomingSession
            }
        }
        usesCumulative = true
        // Monotonic per session: resuming a saved session must never lower or double-count totals.
        if let existing = current, incoming.total < existing.total {
            return total != before
        }
        current = incoming
        // Reconcile pre-cumulative same-session turn deltas once the cumulative snapshot catches up.
        if let turns = sessionTurnDeltas, incoming.total >= turns.total {
            sessionTurnDeltas = nil
        }
        // Reconcile pending post-cumulative turn-only deltas once cumulative catches up.
        if let pending = pendingTurnDelta {
            let expected = (pendingCumulativeBaseline ?? .zero).total + pending.total
            if incoming.total >= expected {
                pendingTurnDelta = nil
                pendingCumulativeBaseline = nil
            }
        }
        return total != before
    }

    /// Finalizes a completed turn:
    /// - For cumulative agents when `cumulativeGrew == true`, does not double-add `turnTokens`.
    /// - For cumulative agents when `cumulativeGrew == false` and a fresh positive `turnTokens` arrived, tracks it
    ///   as a pending delta on top of `pendingCumulativeBaseline ?? current` until a later cumulative snapshot catches up.
    /// - For per-turn-only agents, adds `turnTokens` into `sessionTurnDeltas` (separate from `base` so a late first
    ///   cumulative snapshot reconciles without double-counting).
    /// - If a real turn finished with zero reported token activity, increments `unreportedTurns`.
    @discardableResult
    public mutating func finishTurn(agent: String, model: String? = nil, sessionID incomingSession: String? = nil,
                                    turnTokens: AgentChatUsage.Tokens? = nil, turnModels: [AgentChatUsage.ModelTokens] = [],
                                    cumulativeGrew: Bool, countsIfUnreported: Bool = true) -> Bool {
        if let incomingSession, !incomingSession.isEmpty {
            if let existing = sessionID, !existing.isEmpty, existing != incomingSession {
                bankCurrent(newSessionID: incomingSession)
            } else if sessionID == nil {
                sessionID = incomingSession
            }
        }
        if usesCumulative {
            let explicitWatermark = turnStartSessionTotal
            let watermark = explicitWatermark ?? activeSessionTotal.total
            turnStartSessionTotal = nil
            if let turnTokens, turnTokens.total > 0 {
                let delta = RemoteUsage.TokenTotals.from(turnTokens, models: turnModels, agent: agent, model: model)
                let expectedTotal = watermark + delta.total
                let currentTotal = current?.total ?? 0
                if expectedTotal <= currentTotal {
                    // Cumulative snapshot already covers this turn completely.
                    if let pending = pendingTurnDelta,
                       currentTotal >= (pendingCumulativeBaseline ?? .zero).total + pending.total {
                        pendingTurnDelta = nil
                        pendingCumulativeBaseline = nil
                    }
                    return false
                }
                let uncovered = expectedTotal - currentTotal
                if currentTotal == watermark || (pendingCumulativeBaseline != nil && currentTotal == pendingCumulativeBaseline?.total) {
                    // Snapshot did not move during this turn (or across consecutive missing turns): keep full normalized breakdown.
                    if pendingCumulativeBaseline == nil { pendingCumulativeBaseline = current }
                    pendingTurnDelta = (pendingTurnDelta ?? .zero) + delta
                } else {
                    // Snapshot partially caught up mid-turn: preserve exact grand total without guessing category splits.
                    pendingCumulativeBaseline = current
                    pendingTurnDelta = RemoteUsage.TokenTotals(total: uncovered)
                }
                return true
            }
            if cumulativeGrew, explicitWatermark.map({ (current?.total ?? 0) > $0 }) ?? true {
                return false
            }
            if countsIfUnreported {
                base.unreportedTurns += 1
                return true
            }
            return false
        }
        turnStartSessionTotal = nil
        if let turnTokens, turnTokens.total > 0 {
            let delta = RemoteUsage.TokenTotals.from(turnTokens, models: turnModels, agent: agent, model: model)
            sessionTurnDeltas = (sessionTurnDeltas ?? .zero) + delta
            return true
        }
        if countsIfUnreported {
            base.unreportedTurns += 1
            return true
        }
        return false
    }
}

// MARK: - Reading ACP

nonisolated public enum AgentChatUsageParsing {
    static let maxPools = 12
    static let maxMeters = 12
    static let maxModels = 8
    static let maxDays = 14

    /// A JSON true/false (`value is Bool` also matches a decoded 0 or 1, which would drop real counts).
    private static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID()
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, !isBool(number) {
            let double = number.doubleValue
            guard double.isFinite, double >= 0, double < 1e15 else { return nil }
            return Int(double)
        }
        if let string = value as? String, let double = Double(string), double.isFinite, double >= 0, double < 1e15 { return Int(double) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, !isBool(number) {
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let string = value as? String, let double = Double(string), double.isFinite { return double }
        return nil
    }

    static func line(_ value: Any?, limit: Int = 80) -> String? {
        guard let string = value as? String else { return nil }
        let text = AgentChatText.line(string)
        guard !text.isEmpty else { return nil }
        return String(text.prefix(limit))
    }

    /// ACP `Usage` {totalTokens, inputTokens?, outputTokens?, thoughtTokens?, cachedReadTokens?, cachedWriteTokens?}.
    public static func acpTokens(_ value: Any?) -> AgentChatUsage.Tokens? {
        guard let object = value as? [String: Any] else { return nil }
        let input = int(object["inputTokens"])
        let output = int(object["outputTokens"])
        let read = int(object["cachedReadTokens"])
        let write = int(object["cachedWriteTokens"])
        // Required by the spec; an agent that leaves it out gets it from the parts it sent.
        guard let total = int(object["totalTokens"]) ?? (input.flatMap { i in output.map { i + $0 } }) else { return nil }
        return AgentChatUsage.Tokens(total: total, input: input, output: output, thought: int(object["thoughtTokens"]),
                                     cacheRead: read, cacheWrite: write)
    }

    /// The shape codex-acp and claude-agent-acp put in `_meta.quota` ({totalTokens, inputTokens, cachedInputTokens,
    /// cachedWriteTokens, outputTokens, reasoningOutputTokens}), and Codex's own `TokenUsageBreakdown`.
    public static func codexTokens(_ value: Any?) -> AgentChatUsage.Tokens? {
        guard let object = value as? [String: Any], let total = int(object["totalTokens"]) else { return nil }
        let thought = int(object["reasoningOutputTokens"])
        return AgentChatUsage.Tokens(total: total, input: int(object["inputTokens"]), output: int(object["outputTokens"]),
                                     thought: thought == 0 ? nil : thought,
                                     cacheRead: int(object["cachedInputTokens"]),
                                     cacheWrite: int(object["cachedWriteTokens"]) ?? int(object["cacheWriteInputTokens"]))
    }

    /// Applies a `usage_update` (a patch: a field it leaves out keeps its value; `cost`/`cumulativeUsage` null clear).
    public static func applyUsageUpdate(_ update: [String: Any], to usage: inout AgentChatUsage) {
        if let used = int(update["used"]) { usage.contextUsed = used }
        if let size = int(update["size"]), size > 0 { usage.contextSize = size }
        if update.keys.contains("cost") {
            if let cost = update["cost"] as? [String: Any], let amount = double(cost["amount"]), amount >= 0 {
                usage.cost = amount
                usage.costCurrency = line(cost["currency"], limit: 12)
            } else if update["cost"] is NSNull {
                usage.cost = nil
                usage.costCurrency = nil
            }
        }
        if update.keys.contains("cumulativeUsage") {
            let total = acpTokens(update["cumulativeUsage"])
            usage.chatTotal = total.flatMap { $0.total > 0 ? $0 : nil }
            let rows = (update["cumulativeUsage"] as? [String: Any])?["models"] as? [[String: Any]] ?? []
            usage.chatTotalModels = usage.chatTotal == nil ? [] : largestFirst(rows.compactMap { row in
                guard let model = line(row["model"], limit: 60), let tokens = acpTokens(row["usage"]), tokens.total > 0 else { return nil }
                return AgentChatUsage.ModelTokens(model: model, tokens: tokens)
            })
        }
    }

    /// Extracts a fresh positive turn usage report from `session/prompt`'s answer (`nil` when omitted or zero).
    public static func promptAnswerTokens(_ answer: [String: Any]) -> (tokens: AgentChatUsage.Tokens?, models: [AgentChatUsage.ModelTokens]) {
        guard let turn = acpTokens(answer["usage"]), turn.total > 0 else { return (nil, []) }
        let rows = ((answer["_meta"] as? [String: Any])?["quota"] as? [String: Any])?["model_usage"] as? [[String: Any]] ?? []
        let models = largestFirst(rows.compactMap { row in
            guard let model = line(row["model"], limit: 60), let tokens = codexTokens(row["token_count"]), tokens.total > 0 else { return nil }
            return AgentChatUsage.ModelTokens(model: model, tokens: tokens)
        })
        return (turn, models)
    }

    /// Applies `session/prompt`'s answer: its `usage` (the turn) and the by-model rows of `_meta.quota`. A turn that used
    /// no tokens (Claude Code answers its own `/context` without the model, and reports zeros) isn't a reply: the last
    /// real one stays.
    public static func applyPromptAnswer(_ answer: [String: Any], to usage: inout AgentChatUsage) {
        let fresh = promptAnswerTokens(answer)
        guard let turn = fresh.tokens else { return }
        usage.lastTurn = turn
        usage.lastTurnModels = fresh.models
    }

    /// The model that did most of the work first: Claude Code names the small one that only wrote the chat's title first.
    private static func largestFirst(_ models: [AgentChatUsage.ModelTokens]) -> [AgentChatUsage.ModelTokens] {
        Array(models.sorted { ($0.tokens.total, $1.model) > ($1.tokens.total, $0.model) }.prefix(maxModels))
    }

    /// ACP `QuotaStatusResponse` / `quota/status_update` {pools:[…]}: replaces the pools.
    public static func quotaPools(_ value: Any?) -> [AgentChatUsage.Pool]? {
        guard let object = value as? [String: Any], let pools = object["pools"] as? [[String: Any]] else { return nil }
        return pools.prefix(maxPools).compactMap { pool in
            guard let id = line(pool["poolId"]) else { return nil }
            let meters: [AgentChatUsage.Meter] = (pool["meters"] as? [[String: Any]] ?? []).prefix(maxMeters).compactMap { meter in
                guard let id = line(meter["meterId"]) else { return nil }
                let percent = double(meter["usedPercent"]).map { min(100, max(0, $0)) }
                return AgentChatUsage.Meter(id: id, label: line(meter["label"]) ?? id, usedPercent: percent,
                                            used: double(meter["used"]), limit: double(meter["limit"]), remaining: double(meter["remaining"]),
                                            unit: line(meter["unit"], limit: 12), resetsAt: isoDate(meter["resetsAt"]),
                                            status: line(meter["status"], limit: 20))
            }
            return AgentChatUsage.Pool(id: id, label: line(pool["label"]), description: line(pool["description"], limit: 120),
                                       state: line(pool["state"], limit: 20), meters: meters)
        }
    }

    /// ACP `auth/status` {state, accounts:[{label, active, _meta:{claudeCode:{kind}}}]}: the active account's label and
    /// whether it's a subscription (Claude Code says `kind` "account" for a plan, "api_key" for a key).
    public static func account(_ value: Any?) -> (label: String?, isSubscription: Bool?) {
        guard let account = activeAccount(value) else { return (nil, nil) }
        let kind = ((account["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any])?["kind"] as? String
        let subscription: Bool? = switch kind { case "account": true; case "api_key": false; default: nil }
        return (line(account["label"], limit: 40), subscription)
    }

    /// The active account; a lone account that doesn't say either way counts as active. Never an inactive one.
    static func activeAccount(_ value: Any?) -> [String: Any]? {
        guard let accounts = (value as? [String: Any])?["accounts"] as? [[String: Any]] else { return nil }
        let lone = accounts.count == 1 && accounts[0]["active"] == nil ? accounts.first : nil
        return accounts.first { ($0["active"] as? Bool) == true } ?? lone
    }

    static func isoDate(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    // MARK: Antigravity

    /// (2026-12-18) Antigravity has no `quota/status`; its own `/usage` command (agy 1.5.31+, advertised in
    /// `available_commands_update`) answers, with no model call, in markdown:
    ///
    ///     ### Quota
    ///     - **Gemini Models**
    ///       - Weekly Limit Remaining: 74% (resets 2026-12-21 13:01 PST)
    ///       - Five Hour Limit Remaining: 96% (resets 2026-12-18 15:24 PST)
    ///
    /// One pool per model group, one meter per limit (what's used = 100 − what's left). Nil when there's no quota section
    /// in a shape this knows, so a changed answer shows nothing rather than something wrong.
    public static func antigravityQuota(_ text: String) -> [AgentChatUsage.Pool]? {
        guard text.utf8.count <= 64 * 1024 else { return nil }
        var pools: [AgentChatUsage.Pool] = []
        var inQuota = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                inQuota = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() == "quota"
                continue
            }
            guard inQuota else { continue }
            if let name = antigravityGroup(line) {
                guard pools.count < maxPools else { break }
                pools.append(AgentChatUsage.Pool(id: slug(name), label: name))
            } else if let meter = antigravityMeter(line), !pools.isEmpty, pools[pools.count - 1].meters.count < maxMeters {
                pools[pools.count - 1].meters.append(meter)
            }
        }
        let shown = pools.filter { !$0.meters.isEmpty }
        return shown.isEmpty ? nil : shown.map { pool in
            var pool = pool
            if pool.meters.contains(where: { $0.status == "exceeded" }) { pool.state = "exhausted" }
            return pool
        }
    }

    /// "- **Gemini Models**" → "Gemini Models" (a top-level bullet only).
    static func antigravityGroup(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("- **"), trimmed.hasSuffix("**"), trimmed.count > 6 else { return nil }
        return self.line(String(trimmed.dropFirst(4).dropLast(2)), limit: 60)
    }

    /// "  - Weekly Limit Remaining: 74% (resets 2026-12-21 13:01 PST)" → a "Weekly limit" meter at 26% used.
    static func antigravityMeter(_ line: String) -> AgentChatUsage.Meter? {
        guard line.first == " " || line.first == "\t" else { return nil }
        var rest = Substring(line.trimmingCharacters(in: .whitespaces))
        guard rest.hasPrefix("- "), let colon = rest.firstIndex(of: ":") else { return nil }
        rest = rest.dropFirst(2)
        let name = String(rest[rest.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
        var value = rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        var resets: Date?
        if let open = value.range(of: "(resets "), value.hasSuffix(")") {
            resets = antigravityDate(String(value[open.upperBound..<value.index(before: value.endIndex)]))
            value = String(value[..<open.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard value.hasSuffix("%"), let left = Double(value.dropLast()), left.isFinite, !name.isEmpty else { return nil }
        let remaining = min(100, max(0, left))
        var label = name
        if label.lowercased().hasSuffix(" remaining") { label = String(label.dropLast(" remaining".count)) }
        let words = label.lowercased()
        let friendly: String
        switch words {
        case "five hour limit", "5 hour limit", "5-hour limit": friendly = "5-hour limit"
        case "weekly limit": friendly = "Weekly limit"
        case "daily limit": friendly = "Daily limit"
        default: friendly = words.prefix(1).uppercased() + words.dropFirst()
        }
        guard let text = self.line(friendly, limit: 40) else { return nil }
        return AgentChatUsage.Meter(id: slug(name), label: text, usedPercent: 100 - remaining, remaining: nil, resetsAt: resets,
                                    status: remaining <= 0 ? "exceeded" : nil)
    }

    /// "2026-12-21 13:01 PST" (agy prints the Mac's own zone).
    static func antigravityDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        for format in ["yyyy-MM-dd HH:mm zzz", "yyyy-MM-dd HH:mm:ss zzz"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        // A zone abbreviation the formatter doesn't know ("CET", "AEDT"): it's the Mac's own zone, so read it in that.
        if let space = trimmed.lastIndex(of: " ") {
            formatter.timeZone = .current
            for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss"] {
                formatter.dateFormat = format
                if let date = formatter.date(from: String(trimmed[..<space])) { return date }
            }
        }
        return isoDate(trimmed)
    }

    private static func slug(_ name: String) -> String {
        String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(60))
    }

    /// `session/new`'s `_meta.antigravity.tier.name` ("Google AI Pro"): the plan the chat runs on.
    public static func antigravityTier(_ answer: [String: Any]) -> String? {
        let tier = ((answer["_meta"] as? [String: Any])?["antigravity"] as? [String: Any])?["tier"] as? [String: Any]
        return line(tier?["name"], limit: 40)
    }

    // MARK: OpenCode

    static let openCodeGoID = "opencode-go", openCodeGoName = "Go plan"

    /// `/api/experimental/usage/limits`' `data`. Nil without a Go plan. (Its `budgets` are what a company allows a member to spend: not shown.)
    static func openCodeGo(_ data: Any?) -> AgentChatUsage.Pool? {
        guard let go = (data as? [String: Any])?["go"] as? [String: Any] else { return nil }
        // `rolling` is five hours, says OpenCode's own usage page.
        let meters = [("rolling", "5-hour limit"), ("weekly", "Weekly limit"), ("monthly", "Monthly limit")].compactMap { id, name -> AgentChatUsage.Meter? in
            guard let window = go[id] as? [String: Any], let percent = double(window["percent"]) else { return nil }
            let resets = double(window["resetsAt"]).flatMap { $0 > 0 && $0 < 1e14 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
            return AgentChatUsage.Meter(id: id, label: name, usedPercent: min(100, max(0, percent)), resetsAt: resets, status: window["limited"] as? Bool == true ? "exceeded" : nil)
        }
        guard !meters.isEmpty else { return nil }
        return AgentChatUsage.Pool(id: openCodeGoID, label: openCodeGoName, state: meters.contains { $0.status == "exceeded" } ? "exhausted" : nil, meters: meters)
    }

    // MARK: Codex

    /// `thread/tokenUsage/updated`'s `tokenUsage`: the context is the last request's tokens in the model's window (as
    /// Codex's own status line counts it); the chat total is `total`.
    public static func applyCodexTokenUsage(_ tokenUsage: [String: Any], to usage: inout AgentChatUsage) {
        if let last = codexTokens(tokenUsage["last"]) { usage.contextUsed = last.total }
        if let window = int(tokenUsage["modelContextWindow"]), window > 0 { usage.contextSize = window }
        if let total = codexTokens(tokenUsage["total"]) { usage.chatTotal = total }
    }

    /// `account/usage/read`'s answer: the last `maxDays` days up to today, or to yesterday while it has said nothing of today. Codex leaves out the days without use (seen live: six weeks in 14
    /// buckets), so those come as 0. None before the first day it has.
    public static func codexDays(_ answer: [String: Any], now: Date = Date(), timeZone: TimeZone = .current) -> [AgentChatUsage.Day] {
        // (The days are only counted through here, in a time zone where each has 24 hours.)
        let style = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day(), day: TimeInterval = 86_400
        var known: [String: Int] = [:]
        for bucket in answer["dailyUsageBuckets"] as? [[String: Any]] ?? [] {
            guard let date = line(bucket["startDate"], limit: 10), date.split(separator: "-").map(\.count) == [4, 2, 2], (try? style.parse(date)) != nil, let tokens = int(bucket["tokens"]) else { continue }
            known[date] = tokens
        }
        let today = now.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
        guard let start = try? style.parse(today) else { return [] }
        // (It may count in another time zone, where tomorrow has begun, or today hasn't. Later than that is no day of use.)
        let tomorrow = start.addingTimeInterval(day).formatted(style), yesterday = start.addingTimeInterval(-day).formatted(style)
        known = known.filter { $0.key <= tomorrow }
        guard let first = known.keys.min(), let last = known.keys.max().map({ max($0, yesterday) }), let end = try? style.parse(last) else { return [] }
        let days = (0..<maxDays).reversed().map { end.addingTimeInterval(-Double($0) * day).formatted(style) }.filter { $0 >= first }.map { AgentChatUsage.Day(date: $0, tokens: known[$0] ?? 0) }
        return days.contains { $0.tokens > 0 } ? days : []
    }

    /// Codex's plan names (`planType`), in words.
    static func codexPlanName(_ plan: String?) -> String? {
        guard let plan, !plan.isEmpty, plan != "unknown" else { return nil }
        let names = ["free": "Free", "go": "Go", "plus": "Plus", "pro": "Pro", "team": "Team", "business": "Business",
                     "enterprise": "Enterprise", "edu": "Edu"]
        return "ChatGPT \(names[plan.lowercased()] ?? plan.capitalized) plan"
    }

    /// "5-hour limit", "Weekly limit" from a window's length in minutes.
    public static func windowName(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Limit" }
        switch minutes {
        case 10_080: return "Weekly limit"
        case 1_440: return "Daily limit"
        case 43_200...44_640: return "Monthly limit"
        default:
            if minutes % 1_440 == 0 { return "\(minutes / 1_440)-day limit" }
            if minutes % 60 == 0 { return "\(minutes / 60)-hour limit" }
            return "\(minutes)-minute limit"
        }
    }

    /// Codex says its balance with ten decimals ("120.5000000000").
    private static func twoDigits(_ number: String) -> String {
        guard number.contains("."), let value = Double(number), value.isFinite else { return number }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        return text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    /// One Codex `RateLimitSnapshot` as a pool (nil when it carries nothing to show).
    public static func codexPool(_ snapshot: [String: Any], fallbackID: String = "codex") -> AgentChatUsage.Pool? {
        let id = line(snapshot["limitId"]) ?? fallbackID
        var meters: [AgentChatUsage.Meter] = []
        for key in ["primary", "secondary"] {
            guard let window = snapshot[key] as? [String: Any], let percent = double(window["usedPercent"]) else { continue }
            let minutes = int(window["windowDurationMins"])
            let resets = double(window["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
            meters.append(AgentChatUsage.Meter(id: key, label: windowName(minutes), usedPercent: min(100, max(0, percent)),
                                               resetsAt: resets, status: percent >= 100 ? "exceeded" : nil))
        }
        if let credits = snapshot["credits"] as? [String: Any], (credits["hasCredits"] as? Bool) == true {
            let text = (credits["unlimited"] as? Bool) == true ? "Unlimited" : line(credits["balance"], limit: 20).map(twoDigits)
            if let text { meters.append(AgentChatUsage.Meter(id: "credits", label: "Credits", text: text)) }
        }
        guard !meters.isEmpty else { return nil }
        let name = line(snapshot["limitName"]) ?? codexPlanName(snapshot["planType"] as? String)
        let reached = snapshot["rateLimitReachedType"] is String
        return AgentChatUsage.Pool(id: id, label: name, state: reached ? "exhausted" : nil, meters: meters)
    }

    /// `account/rateLimits/read`'s answer: every bucket (`rateLimitsByLimitId`), else the single `rateLimits`.
    public static func codexRateLimits(_ answer: [String: Any]) -> [AgentChatUsage.Pool] {
        let plan = ((answer["rateLimits"] as? [String: Any])?["planType"] as? String)
        var pools: [AgentChatUsage.Pool] = []
        if let byID = answer["rateLimitsByLimitId"] as? [String: Any], !byID.isEmpty {
            // The main `codex` bucket first, the rest by name.
            for key in byID.keys.sorted(by: { ($0 == "codex" ? 0 : 1, $0) < ($1 == "codex" ? 0 : 1, $1) }).prefix(maxPools) {
                guard var snapshot = byID[key] as? [String: Any] else { continue }
                if snapshot["planType"] == nil, key == "codex" { snapshot["planType"] = plan }
                if let pool = codexPool(snapshot, fallbackID: key) { pools.append(pool) }
            }
        } else if let single = answer["rateLimits"] as? [String: Any], let pool = codexPool(single) {
            pools.append(pool)
        }
        return pools
    }

    /// `account/rateLimits/updated` (sparse): merged into the bucket it names (the main one when it names none).
    public static func mergeCodexRateLimits(_ update: [String: Any], into pools: inout [AgentChatUsage.Pool]) {
        let id = line(update["limitId"]) ?? "codex"
        guard let fresh = codexPool(update, fallbackID: id) else { return }
        guard let index = pools.firstIndex(where: { $0.id == id }) else {
            if pools.count < maxPools { pools.append(fresh) }
            return
        }
        var pool = pools[index]
        for meter in fresh.meters {
            if let at = pool.meters.firstIndex(where: { $0.id == meter.id }) { pool.meters[at] = meter } else { pool.meters.append(meter) }
        }
        if fresh.label != nil { pool.label = fresh.label }
        if update.keys.contains("rateLimitReachedType") { pool.state = fresh.state }
        pools[index] = pool
    }
}
