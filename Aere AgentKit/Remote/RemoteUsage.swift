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

    public init(agent: String, chat: UUID? = nil, full: Double? = nil, plan: String? = nil, limits: [Limits] = [], isComing: Bool? = nil, needsSignIn: Bool? = nil) {
        self.agent = agent
        self.chat = chat
        self.full = full
        self.plan = plan
        self.limits = limits
        self.isComing = isComing
        self.needsSignIn = needsSignIn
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

    /// "resets 4:10 PM" today or tomorrow before this hour, else "resets Mon 9 AM"; nil when past or unknown.
    public static func resets(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let date = date.map(toTheMinute), date > now else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = calendar.timeZone
        let minutes = calendar.component(.minute, from: date)
        if date.timeIntervalSince(now) < 20 * 3600 {
            formatter.dateFormat = minutes == 0 ? "h a" : "h:mm a"
        } else {
            formatter.dateFormat = minutes == 0 ? "EEE h a" : "EEE h:mm a"
        }
        return "resets " + formatter.string(from: date)
    }
}
