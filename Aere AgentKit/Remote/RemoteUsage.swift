//
//  RemoteUsage.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-25) What an agent says about its usage, for the phone (docs/features/inkwell.md, "On the iPhone"), and the words for it
//  that both use. Only numbers, the names of limits and the plan's: never an account, an address or anything it is signed in with.
//

import Foundation

nonisolated public struct RemoteUsage: Codable, Equatable, Sendable {
    /// `RemoteAgent.kind`.
    public var agent: String
    /// Nil: what it says about the plan, which is the same in all its chats.
    public var chat: UUID?
    /// How full that chat is, 0 to 1. Nil: it hasn't said.
    public var full: Double?
    /// "Claude Max".
    public var plan: String?
    /// Empty: it has none, or doesn't say.
    public var limits: [Limits]
    /// That Mac is asking the agent now: this comes again.
    public var isComing: Bool?
    /// Its person has to sign in on that Mac first.
    public var needsSignIn: Bool?
    // Of a chat (another kind of report leaves them out, as does an Aere before beta 55):
    /// The last reply's tokens, and the whole chat's.
    public var reply: Tokens?
    public var whole: Tokens?
    /// What the chat cost ("$0.06"), or at API rates on a plan that doesn't charge it.
    public var spent: String?
    public var atRates: String?
    /// The account's last days, the oldest first.
    public var days: [Day]?
    /// Cumulative normalized token totals for this chat (nil from older Macs or before any tokens/turns).
    public var sessionTokens: TokenTotals?
    /// Cumulative normalized token totals across this chat's project (nil outside projects or from older Macs).
    public var projectTokens: TokenTotals?

    /// Normalized cumulative token totals across turns, sessions, harnesses, and models without double-counting cached or thought tokens.
    public struct TokenTotals: Codable, Equatable, Sendable {
        public static let zero = TokenTotals()
        public static let maxModels = 32

        /// Total tokens (normalized: non-cached input + cacheRead + cacheWrite + output).
        public var total: Int
        /// Non-cached ("new") input tokens.
        public var input: Int
        /// Written output tokens (includes thinking/reasoning when reported).
        public var output: Int
        /// Input tokens read from cache.
        public var cacheRead: Int
        /// Input tokens written to cache.
        public var cacheWrite: Int
        /// Subset of `output` spent thinking/reasoning, when reported.
        public var thought: Int?
        /// Completed turns where token counts were omitted or reported as zero (e.g. local models, unsolicited wakeups).
        public var unreportedTurns: Int
        /// Breakdown keyed by harness (`RemoteAgent.kind`) and model name, largest total first.
        public var byModel: [ModelEntry]?

        public struct ModelEntry: Codable, Equatable, Sendable, Identifiable {
            public var agent: String
            public var model: String
            public var total: Int
            public var input: Int
            public var output: Int
            public var cacheRead: Int
            public var cacheWrite: Int
            public var id: String { "\(agent)::\(model)" }

            public init(agent: String, model: String, total: Int, input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
                self.agent = agent
                self.model = model
                self.total = total
                self.input = input
                self.output = output
                self.cacheRead = cacheRead
                self.cacheWrite = cacheWrite
            }
        }

        public init(total: Int = 0, input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0,
                    thought: Int? = nil, unreportedTurns: Int = 0, byModel: [ModelEntry]? = nil) {
            self.total = max(0, total)
            self.input = max(0, input)
            self.output = max(0, output)
            self.cacheRead = max(0, cacheRead)
            self.cacheWrite = max(0, cacheWrite)
            self.thought = thought.map { max(0, $0) }
            self.unreportedTurns = max(0, unreportedTurns)
            self.byModel = byModel.flatMap { $0.isEmpty ? nil : Self.sortedModels($0) }
        }

        public var cached: Int { cacheRead + cacheWrite }
        public var isEmpty: Bool {
            total == 0 && input == 0 && output == 0 && cacheRead == 0 && cacheWrite == 0 && unreportedTurns == 0
        }

        /// Converts raw `AgentChatUsage.Tokens` using `shape` so cached and reasoning tokens are never double-counted.
        public static func from(_ tokens: AgentChatUsage.Tokens, models: [AgentChatUsage.ModelTokens] = [],
                                agent: String, model: String? = nil, unreportedTurns: Int = 0) -> TokenTotals {
            let cacheRead = max(0, tokens.cacheRead ?? 0)
            let cacheWrite = max(0, tokens.cacheWrite ?? 0)
            let normalizedInput: Int
            let normalizedOutput: Int
            switch tokens.shape {
            case .cacheInsideInput:
                normalizedInput = tokens.newInput ?? max(0, (tokens.input ?? 0) - cacheRead - cacheWrite)
                normalizedOutput = max(0, tokens.output ?? 0)
            case .cacheBesideInput:
                normalizedInput = max(0, tokens.input ?? 0)
                normalizedOutput = max(0, tokens.output ?? 0)
            case .thoughtBesideOutput:
                normalizedInput = max(0, tokens.input ?? 0)
                normalizedOutput = max(0, (tokens.output ?? 0) + (tokens.thought ?? 0))
            case nil:
                normalizedInput = max(0, tokens.input ?? 0)
                normalizedOutput = max(0, tokens.output ?? 0)
            }
            let entries: [ModelEntry]?
            if !models.isEmpty {
                entries = mergeModels(models.map { row in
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
            return TokenTotals(total: tokens.total, input: normalizedInput, output: normalizedOutput,
                               cacheRead: cacheRead, cacheWrite: cacheWrite, thought: tokens.thought,
                               unreportedTurns: unreportedTurns, byModel: entries)
        }

        public static func + (lhs: TokenTotals, rhs: TokenTotals) -> TokenTotals {
            let thought: Int?
            if let lt = lhs.thought, let rt = rhs.thought { thought = lt + rt }
            else { thought = lhs.thought ?? rhs.thought }
            let combinedModels = mergeModels((lhs.byModel ?? []) + (rhs.byModel ?? []))
            return TokenTotals(total: lhs.total + rhs.total,
                               input: lhs.input + rhs.input,
                               output: lhs.output + rhs.output,
                               cacheRead: lhs.cacheRead + rhs.cacheRead,
                               cacheWrite: lhs.cacheWrite + rhs.cacheWrite,
                               thought: thought,
                               unreportedTurns: lhs.unreportedTurns + rhs.unreportedTurns,
                               byModel: combinedModels.isEmpty ? nil : combinedModels)
        }

        public static func sum(_ list: [TokenTotals]) -> TokenTotals {
            list.reduce(.zero, +)
        }

        private static func mergeModels(_ entries: [ModelEntry]) -> [ModelEntry] {
            var merged: [String: ModelEntry] = [:]
            for entry in entries where entry.total > 0 || entry.input > 0 || entry.output > 0 || entry.cacheRead > 0 || entry.cacheWrite > 0 {
                if var existing = merged[entry.id] {
                    existing.total += entry.total
                    existing.input += entry.input
                    existing.output += entry.output
                    existing.cacheRead += entry.cacheRead
                    existing.cacheWrite += entry.cacheWrite
                    merged[entry.id] = existing
                } else {
                    merged[entry.id] = entry
                }
            }
            return sortedModels(Array(merged.values))
        }

        private static func sortedModels(_ entries: [ModelEntry]) -> [ModelEntry] {
            Array(entries.sorted { ($0.total, $1.agent, $1.model) > ($1.total, $0.agent, $0.model) }.prefix(maxModels))
        }

        /// Nil when all turns reported accurately (zero clutter).
        public var unreportedNote: String? {
            guard unreportedTurns > 0 else { return nil }
            return "\(unreportedTurns) \(unreportedTurns == 1 ? "turn" : "turns") unreported"
        }

        /// Compact right-hand value for rows: "1.2M" or "1.2M · 1 turn unreported" (never adds noise when unreportedTurns == 0).
        public var compactValue: String {
            if total == 0, let note = unreportedNote { return note }
            let base = RemoteUsageText.count(total)
            if let note = unreportedNote { return "\(base) \u{B7} \(note)" }
            return base
        }

        /// Normalized breakdown parts for subtitles: "In 12k · Cache read 80k · Cache write 2k · Out 6k".
        public var breakdownLine: String? {
            let parts = [
                input > 0 ? "In \(RemoteUsageText.count(input))" : nil,
                cacheRead > 0 ? "Cache read \(RemoteUsageText.count(cacheRead))" : nil,
                cacheWrite > 0 ? "Cache write \(RemoteUsageText.count(cacheWrite))" : nil,
                output > 0 ? "Out \(RemoteUsageText.count(output))" : nil,
            ].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " \u{B7} ")
        }
    }

    /// What tokens went to, as the agent counts them. A part it doesn't report is nil.
    public struct Tokens: Codable, Equatable, Sendable {
        public var total: Int
        public var cacheRead: Int?
        public var cacheWrite: Int?
        public var newInput: Int?
        /// In place of `newInput` from an agent whose counts don't add up in a known way.
        public var input: Int?
        public var answer: Int?
        public var thinking: Int?
        public var models: [Model]?

        public struct Model: Codable, Equatable, Sendable {
            public var name: String
            public var total: Int
            public init(name: String, total: Int) {
                self.name = name
                self.total = total
            }
        }

        public init(total: Int, cacheRead: Int? = nil, cacheWrite: Int? = nil, newInput: Int? = nil, input: Int? = nil, answer: Int? = nil, thinking: Int? = nil, models: [Model]? = nil) {
            self.total = total
            self.cacheRead = cacheRead
            self.cacheWrite = cacheWrite
            self.newInput = newInput
            self.input = input
            self.answer = answer
            self.thinking = thinking
            self.models = models
        }

        public struct Part: Equatable, Identifiable, Sendable {
            public enum Kind: String, CaseIterable, Sendable { case cacheRead, cacheWrite, newInput, input, answer, thinking }
            public var kind: Kind
            public var count: Int
            public var id: Kind { kind }
            /// The agent wrote it; the rest is what it read.
            public var isWritten: Bool { kind == .answer || kind == .thinking }
            public var name: String {
                switch kind {
                case .cacheRead: "Read from cache"
                case .cacheWrite: "Written to cache"
                case .newInput: "New input"
                case .input: "Input"
                case .answer: "Answer"
                case .thinking: "Thinking"
                }
            }
        }

        /// The parts there are, in the order they are shown.
        public var parts: [Part] {
            zip(Part.Kind.allCases, [cacheRead, cacheWrite, newInput, input, answer, thinking]).compactMap { kind, count in
                count.flatMap { $0 > 0 ? Part(kind: kind, count: $0) : nil }
            }
        }
        /// They are all of it, each counted once: a bar can be drawn of them.
        public var addsUp: Bool { !parts.isEmpty && parts.reduce(0) { $0 + $1.count } == total }

        /// Where each part of the bar starts and how wide it is: `gap` between two, and never too narrow to see (`least`). One with
        /// nothing in it has no width and no gap.
        public static func spots(_ shares: [Double], in width: Double, gap: Double = 2, least: Double = 5) -> [(start: Double, width: Double)] {
            let shown = shares.filter { $0 > 0 }
            var room = max(0, width - gap * Double(max(0, shown.count - 1))), sum = shown.reduce(0, +), small = Set<Double>()
            // What the narrowest ones get more is taken from the rest.
            for share in shown.sorted() where sum > 0 && share / sum * room < least && small.count < shown.count - 1 {
                small.insert(share)
                room -= least
                sum -= share
            }
            var x = 0.0
            return shares.map { share in
                guard share > 0 else { return (x, 0) }
                let part = small.contains(share) ? least : sum > 0 ? share / sum * room : 0
                defer { x += part + gap }
                return (x, part)
            }
        }
    }

    public struct Day: Codable, Equatable, Sendable {
        /// "2026-12-25".
        public var date: String
        public var tokens: Int
        public init(date: String, tokens: Int) {
            self.date = date
            self.tokens = tokens
        }
    }

    /// Which tokens are shown.
    public enum Span: String, Sendable { case reply, whole }

    /// The ones there are.
    public var spans: [Span] { (reply == nil ? [] : [.reply]) + (whole == nil ? [] : [.whole]) }
    /// `wanted`, or the other when the agent doesn't report that.
    public func span(_ wanted: Span) -> Span? { spans.contains(wanted) ? wanted : spans.first }
    public func tokens(_ span: Span) -> Tokens? { span == .reply ? reply : whole }
    /// There is more to say than the total.
    public var hasDetails: Bool { [reply, whole].contains { $0?.parts.isEmpty == false || $0?.models?.isEmpty == false } || atRates != nil || days?.isEmpty == false || spans.count > 1 }

    /// One allowance: the plan's, or that of one model.
    public struct Limits: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String?
        public var meters: [Meter]
        public init(id: String, name: String? = nil, meters: [Meter]) {
            self.id = id
            self.name = name
            self.meters = meters
        }
    }

    public struct Meter: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        /// "5-hour limit".
        public var name: String
        /// How much of it is used, 0 to 1. Nil: only `text` says something.
        public var used: Double?
        /// What it says besides ("$12.40 of $50.00").
        public var text: String?
        public var resetsAt: Date?
        /// Nothing is left of it.
        public var isReached: Bool?
        public init(id: String, name: String, used: Double? = nil, text: String? = nil, resetsAt: Date? = nil, isReached: Bool? = nil) {
            self.id = id
            self.name = name
            self.used = used
            self.text = text
            self.resetsAt = resetsAt
            self.isReached = isReached
        }

        /// It has begun anew since the agent said this, so what was used says nothing any more.
        public func isOver(_ now: Date = Date()) -> Bool { resetsAt.map { $0 <= now } ?? false }
        public func tone(_ now: Date = Date()) -> RemoteUsageText.Tone { isOver(now) ? .calm : RemoteUsageText.tone(used ?? 0, isReached: isReached == true) }

        /// "31% used", "$12.40 of $50.00".
        public func line(_ now: Date = Date()) -> String {
            guard !isOver(now) else { return "" }
            let parts = [used.map { "\(RemoteUsageText.percent($0)) used" }, text, used == nil && isReached == true ? "limit reached" : nil]
            return parts.compactMap { $0 }.joined(separator: " \u{B7} ")
        }
        /// "resets 4:10 PM".
        public func resets(_ now: Date = Date()) -> String? { RemoteUsageText.resets(resetsAt, now: now) }
    }

    public init(agent: String, chat: UUID? = nil, full: Double? = nil, plan: String? = nil, limits: [Limits] = [], isComing: Bool? = nil, needsSignIn: Bool? = nil,
                sessionTokens: TokenTotals? = nil, projectTokens: TokenTotals? = nil) {
        self.agent = agent
        self.chat = chat
        self.full = full
        self.plan = plan
        self.limits = limits
        self.isComing = isComing
        self.needsSignIn = needsSignIn
        self.sessionTokens = sessionTokens
        self.projectTokens = projectTokens
    }

    /// Of the limit that has the least left.
    public func tone(_ now: Date = Date()) -> RemoteUsageText.Tone { limits.flatMap(\.meters).map { $0.tone(now) }.max() ?? .calm }
}

nonisolated public enum RemoteUsageText {
    public enum Tone: Int, Comparable, Sendable {
        /// `low`: from 80%. `out`: from 95%, or none is left.
        case calm, low, out
        public static func < (a: Tone, b: Tone) -> Bool { a.rawValue < b.rawValue }
    }

    public static func tone(_ fraction: Double, isReached: Bool = false) -> Tone { isReached || fraction >= 0.95 ? .out : fraction >= 0.8 ? .low : .calm }

    /// 950, 84k, 1.2M (tokens).
    public static func count(_ n: Int) -> String {
        switch n {
        case ..<1_000: "\(n)"
        case ..<9_950: short(Double(n) / 1_000, digits: 1) + "k"
        case ..<999_500: "\(Int((Double(n) / 1_000).rounded()))k"
        case ..<9_995_000: short(Double(n) / 1_000_000, digits: 2) + "M"
        case ..<999_950_000: short(Double(n) / 1_000_000, digits: 1) + "M"
        default: short(Double(n) / 1_000_000_000, digits: 2) + "B"
        }
    }

    /// Without zeros at its end.
    public static func short(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// "Today", "Yesterday", "Dec 25".
    public static func day(_ date: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard parts.count == 3, let day = gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return date }
        // (An agent may count in another time zone, where tomorrow has begun.)
        switch gregorian.dateComponents([.day], from: day, to: gregorian.startOfDay(for: now)).day ?? 0 {
        case ...0: return "Today"
        case 1: return "Yesterday"
        default:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.timeZone = gregorian.timeZone
            formatter.dateFormat = "MMM d"
            return formatter.string(from: day)
        }
    }

    public static func percent(_ fraction: Double) -> String {
        let value = fraction * 100
        if value > 0 && value < 1 { return "<1%" }
        // Never "100%" before it is.
        if value < 100 && value >= 99 { return "99%" }
        return "\(Int(value.rounded()))%"
    }

    /// The same words with fewer steps: what grows with every line an agent writes isn't sent each time.
    public static func inSteps(_ fraction: Double) -> Double {
        let value = min(1, max(0, fraction)) * 100
        if value > 0 && value < 1 { return 0.005 }
        if value < 100 && value >= 99 { return 0.99 }
        return value.rounded() / 100
    }

    /// Agents send a window's end a second or so either side of it.
    public static func toTheMinute(_ date: Date) -> Date { Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded() * 60) }

    /// "resets 4:10 PM" today or tomorrow before this hour, "resets Mon 9 AM" within six days, else "resets Jan 27" (a monthly limit); nil when past or unknown.
    public static func resets(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let date = date.map(toTheMinute), date > now else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = calendar.timeZone
        let minutes = calendar.component(.minute, from: date)
        if date.timeIntervalSince(now) < 20 * 3600 {
            formatter.dateFormat = minutes == 0 ? "h a" : "h:mm a"
        } else if date.timeIntervalSince(now) < 6 * 86400 {
            formatter.dateFormat = minutes == 0 ? "EEE h a" : "EEE h:mm a"
        } else {
            formatter.dateFormat = "MMM d"
        }
        return "resets " + formatter.string(from: date)
    }
}

/// Shared indicator model for the header usage ring (Option A: Concentric Twin Rings).
///
/// - Dual-window plans (5-hour + weekly): outer ring = 5-hour window, inner ring = weekly window.
///   Readout shows 5-hour % by default, switching to weekly % when weekly is >= 80% and tighter than 5-hour.
/// - Single-window plans (only 5-hour, only weekly, or another single percentage window): one full ring.
/// - No plan limit (API key, local model, or usage unavailable): falls back to the chat's context window ring.
nonisolated public struct RemoteUsageIndicator: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            case fiveHour
            case weekly
            case other
        }

        public var kind: Kind
        public var label: String
        public var shortLabel: String
        /// Clamped to 0…1.
        public var fraction: Double
        public var isReached: Bool

        public init(kind: Kind, label: String, shortLabel: String, fraction: Double, isReached: Bool = false) {
            self.kind = kind
            self.label = label
            self.shortLabel = shortLabel
            self.fraction = RemoteUsageIndicator.clamp(fraction)
            self.isReached = isReached
        }

        public var tone: RemoteUsageText.Tone {
            RemoteUsageText.tone(fraction, isReached: isReached)
        }
    }

    public enum Mode: Equatable, Sendable {
        case dual(outer: Window, inner: Window)
        case single(Window)
        case context(fraction: Double)
        case none
    }

    public struct Ring: Equatable, Sendable {
        public var fraction: Double
        public var tone: RemoteUsageText.Tone

        public init(fraction: Double, tone: RemoteUsageText.Tone) {
            self.fraction = RemoteUsageIndicator.clamp(fraction)
            self.tone = tone
        }
    }

    public var mode: Mode

    public init(mode: Mode) {
        self.mode = mode
    }

    public static func clamp(_ value: Double) -> Double {
        if value.isNaN { return 0 }
        return min(1, max(0, value))
    }

    /// Builds the indicator from plan limit groups and the chat's optional context fraction (0…1).
    public static func make(limits: [RemoteUsage.Limits], contextFraction: Double?, now: Date = Date()) -> RemoteUsageIndicator {
        var fiveHour: Window?
        var weekly: Window?
        var other: Window?

        for group in limits {
            for meter in group.meters {
                let over = meter.isOver(now)
                let fraction: Double
                let reached: Bool
                if over {
                    // Only numeric percentage meters reset to a 0% ring; an expired nonnumeric meter is skipped.
                    guard meter.used != nil else { continue }
                    fraction = 0
                    reached = false
                } else if let used = meter.used {
                    fraction = clamp(used)
                    reached = meter.isReached == true
                } else if meter.isReached == true {
                    fraction = 1
                    reached = true
                } else {
                    continue
                }
                let classified = classify(id: meter.id, name: meter.name)
                let candidate = Window(kind: classified.kind, label: meter.name, shortLabel: classified.shortLabel, fraction: fraction, isReached: reached)
                switch candidate.kind {
                case .fiveHour: fiveHour = tightest(fiveHour, candidate)
                case .weekly: weekly = tightest(weekly, candidate)
                case .other: other = tightest(other, candidate)
                }
            }
        }

        if let outer = fiveHour, let inner = weekly {
            // Promote another percentage allowance (e.g. monthly) only when it is warning/exhausted and tighter than both twin windows.
            let tightestTwin = urgencyKey(inner) > urgencyKey(outer) ? urgencyKey(inner) : urgencyKey(outer)
            if let other, other.tone != .calm, urgencyKey(other) > tightestTwin {
                return RemoteUsageIndicator(mode: .single(other))
            }
            return RemoteUsageIndicator(mode: .dual(outer: outer, inner: inner))
        }
        if let main = fiveHour ?? weekly {
            if let other, other.tone != .calm, urgencyKey(other) > urgencyKey(main) {
                return RemoteUsageIndicator(mode: .single(other))
            }
            return RemoteUsageIndicator(mode: .single(main))
        }
        if let other {
            return RemoteUsageIndicator(mode: .single(other))
        }
        if let contextFraction {
            return RemoteUsageIndicator(mode: .context(fraction: clamp(contextFraction)))
        }
        return RemoteUsageIndicator(mode: .none)
    }

    /// Earliest future reset time among percentage/reached plan meters after `now` (for scheduling idle header refreshes).
    public static func nextReset(in limits: [RemoteUsage.Limits], after now: Date) -> Date? {
        limits.lazy
            .flatMap(\.meters)
            .filter { $0.used != nil || $0.isReached == true }
            .compactMap(\.resetsAt)
            .filter { $0 > now }
            .min()
    }

    public var isDual: Bool {
        if case .dual = mode { return true }
        return false
    }

    public var hasValue: Bool {
        if case .none = mode { return false }
        return true
    }

    public var outerRing: Ring? {
        switch mode {
        case .dual(let outer, _): Ring(fraction: outer.fraction, tone: outer.tone)
        case .single(let window): Ring(fraction: window.fraction, tone: window.tone)
        case .context(let fraction): Ring(fraction: fraction, tone: RemoteUsageText.tone(fraction))
        case .none: nil
        }
    }

    public var innerRing: Ring? {
        if case .dual(_, let inner) = mode {
            return Ring(fraction: inner.fraction, tone: inner.tone)
        }
        return nil
    }

    /// Whether the numeric readout switches from the outer 5-hour window to the inner weekly window.
    public static func showsInnerAsPrimary(outer: Window, inner: Window) -> Bool {
        guard inner.tone != .calm else { return false }
        return urgencyKey(inner) > urgencyKey(outer)
    }

    public var primaryFraction: Double? {
        switch mode {
        case .dual(let outer, let inner): Self.showsInnerAsPrimary(outer: outer, inner: inner) ? inner.fraction : outer.fraction
        case .single(let window): window.fraction
        case .context(let fraction): fraction
        case .none: nil
        }
    }

    public var primaryTone: RemoteUsageText.Tone {
        switch mode {
        case .dual(let outer, let inner): Self.showsInnerAsPrimary(outer: outer, inner: inner) ? inner.tone : outer.tone
        case .single(let window): window.tone
        case .context(let fraction): RemoteUsageText.tone(fraction)
        case .none: .calm
        }
    }

    /// Short readout next to the ring ("28%", "91%", or "Usage" when nothing numeric is known).
    public var labelText: String {
        primaryFraction.map(RemoteUsageText.percent) ?? "Usage"
    }

    /// Concise VoiceOver / accessibility value describing every shown window.
    public var accessibilityValue: String {
        switch mode {
        case .dual(let outer, let inner):
            return "\(Self.capitalized(outer.shortLabel)) \(Self.spoken(outer)), \(inner.shortLabel) \(Self.spoken(inner))"
        case .single(let window):
            return "\(Self.capitalized(window.shortLabel)) \(Self.spoken(window))"
        case .context(let fraction):
            return "\(RemoteUsageText.percent(fraction)) full"
        case .none:
            return "Usage"
        }
    }

    public func tooltip(contextFraction: Double? = nil) -> String {
        switch mode {
        case .dual, .single:
            if let contextFraction {
                return "\(accessibilityValue) \u{B7} Context \(RemoteUsageText.percent(Self.clamp(contextFraction)))"
            }
            return accessibilityValue
        case .context(let fraction):
            return "Context \(RemoteUsageText.percent(fraction)) full"
        case .none:
            return "How full this chat is, and your limits"
        }
    }

    private static func spoken(_ window: Window) -> String {
        if window.isReached && window.fraction < 1 {
            return "limit reached"
        }
        return RemoteUsageText.percent(window.fraction)
    }

    private static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static func urgencyKey(_ window: Window) -> (RemoteUsageText.Tone, Int, Double) {
        (window.tone, window.isReached ? 1 : 0, window.fraction)
    }

    private static func tightest(_ current: Window?, _ candidate: Window) -> Window {
        guard let current else { return candidate }
        return urgencyKey(candidate) > urgencyKey(current) ? candidate : current
    }

    private static func classify(id: String, name: String) -> (kind: Window.Kind, shortLabel: String) {
        let lowerID = id.lowercased()
        let lowerName = name.lowercased()
        let both = "\(lowerID) \(lowerName)"
        if lowerID == "rolling"
            || lowerID == "5h"
            || both.contains("5-hour")
            || both.contains("5 hour")
            || both.contains("five-hour")
            || both.contains("five hour")
            || both.contains("five_hour")
        {
            return (.fiveHour, "5-hour")
        }
        if lowerID == "week"
            || lowerID == "7d"
            || both.contains("weekly")
            || both.contains("7-day")
            || both.contains("7 day")
            || both.contains("seven-day")
            || both.contains("seven day")
            || both.contains("seven_day")
        {
            return (.weekly, "weekly")
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let short: String
        if trimmed.lowercased().hasSuffix(" limit") {
            let base = String(trimmed.dropLast(" limit".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            short = base.isEmpty ? "limit" : base.lowercased()
        } else if !trimmed.isEmpty {
            short = trimmed.lowercased()
        } else {
            short = "limit"
        }
        return (.other, short)
    }
}
