//
//  RemoteAlert.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-23) "An agent needs you", from a Mac to a locked phone (docs/features/iphone-app.md, "Alerts"). It goes through
//  the person's own iCloud, so it is sealed first: only the phones it is for can read it, each with a key it got over its own
//  line to that Mac. Whatever carries it sees sealed bytes under names that say nothing, so another carrier could take its place.
//
//  When one goes out is `RemoteAlertPlan`'s to say. How: `RemoteHostAlerts` on the Mac, the notification extension on the phone.
//

#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation

nonisolated public struct RemoteAlert: Codable, Equatable, Sendable {
    /// "Codex needs your approval"
    public var title: String
    /// "It wants to run a command in “New grid”."
    public var line: String
    /// Nil: only a try.
    public var project: UUID?
    public var chat: UUID?
    /// The question it is about, and its option that says no, if it has one.
    public var ask: String?
    public var deny: String?
    /// Explicit host verdict that the notification shows all material approval context needed for `Allow Once` (never raw commands/inputs).
    /// `nil` (older hosts) or `false` requires opening the app to review.
    public var quickAllow: Bool?
    /// Explicit flag indicating the notification summary or underlying request was shortened/truncated.
    /// `nil` (older hosts) or `true` requires opening the app to review.
    public var isTruncated: Bool?
    public var at: Date

    public init(
        title: String,
        line: String,
        project: UUID? = nil,
        chat: UUID? = nil,
        ask: String? = nil,
        deny: String? = nil,
        quickAllow: Bool? = nil,
        isTruncated: Bool? = nil,
        at: Date = Date()
    ) {
        self.title = title
        self.line = line
        self.project = project
        self.chat = chat
        self.ask = ask
        self.deny = deny
        self.quickAllow = quickAllow
        self.isTruncated = isTruncated
        self.at = at
    }

    public static let maxTitleCharacters = 80
    public static let maxLineCharacters = 240
    /// Explicitly typed tool kinds whose lock-screen notification carries all material approval context.
    /// Intentionally empty today: every current agent permission (including `other` and unknown title-only actions) omits
    /// material context from the notification summary and must be reviewed in the app.
    public static let quickAllowToolKinds: Set<String> = []
}

/// One alert as it is carried: sealed for each phone it is for, under the name of that phone's key. All in one, because iCloud
/// rings every iPhone of the person for every alert, whoever it was written for: one alert is one ring on each.
nonisolated public struct RemoteAlertPost: Codable, Equatable, Sendable {
    public var sealed: [String: Data]

    public init(sealed: [String: Data]) { self.sealed = sealed }

    /// Nil: it couldn't be sealed for anybody.
    public init?(_ alert: RemoteAlert, for keys: [RemoteAlertKey], id: String) {
        sealed = Dictionary(keys.compactMap { key in key.seal(alert, id: id).map { (key.name, $0) } }, uniquingKeysWith: { first, _ in first })
        if sealed.isEmpty { return nil }
    }
}

/// What one phone opens a Mac's alerts with.
nonisolated public struct RemoteAlertKey: Codable, Equatable, Sendable {
    public var secret: Data
    public init(secret: Data) { self.secret = secret }

    /// Says nothing about the key. An alert is addressed to it, and the phone finds the key by it.
    public var name: String { SHA256.hash(data: Data("aere-alert-name ".utf8) + secret).prefix(8).map { String(format: "%02x", $0) }.joined() }

    /// All alerts are a multiple of this long, so their length says little.
    static let block = 256

    /// `id`: what it is carried under. The same bytes under another name don't open.
    public func seal(_ alert: RemoteAlert, id: String) -> Data? {
        var plain = RemoteWire.line(alert)
        plain.append(Data(repeating: 0x20, count: Self.block - plain.count % Self.block))
        return try? ChaChaPoly.seal(plain, using: SymmetricKey(data: secret), authenticating: Data(id.utf8)).combined
    }

    public func open(_ sealed: Data, id: String) -> RemoteAlert? {
        guard let box = try? ChaChaPoly.SealedBox(combined: sealed),
              let plain = try? ChaChaPoly.open(box, using: SymmetricKey(data: secret), authenticating: Data(id.utf8)) else { return nil }
        return RemoteWire.read(RemoteAlert.self, from: plain)
    }
}

extension RemoteIdentity {
    /// The key of one phone's alerts from this Mac: always the same for that phone, and nothing more to keep.
    nonisolated public func alertKey(for device: String) -> RemoteAlertKey {
        let code = HMAC<SHA256>.authenticationCode(for: Data("aere-alert \(device)".utf8), using: SymmetricKey(data: secret))
        return RemoteAlertKey(secret: Data(code))
    }

    /// What the names of this Mac's alerts start with, to find those left over from before Aere was closed.
    nonisolated public static func alertPrefix(of host: String) -> String {
        SHA256.hash(data: Data("aere-alert-host \(host)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() + "-"
    }
}

/// Whose iCloud a device uses, as a word that tells nobody who that is: both sides only compare it.
nonisolated public enum RemoteAlertAccount {
    public static func word(for user: String) -> String {
        SHA256.hash(data: Data("aere-alert-account \(user)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// Where the alerts lie in the person's private iCloud database. The Mac writes them, the phone's extension reads them.
    public static let container = "iCloud.com.sanskarthapa.Aere-Browser"
    public static let zone = "Alerts"
    public static let recordType = "AereAlert"
    /// The one field: a `RemoteAlertPost`.
    public static let field = "sealed"
}

/// Where a phone stands with a Mac's alerts. Sent to phones only, after the welcome and when it changed.
nonisolated public struct RemoteAlertOffer: Codable, Equatable, Sendable {
    /// False: that Aere can't send any (it was built without iCloud).
    public var isPossible: Bool
    /// The key, once this phone asked for them. Nil: off.
    public var key: RemoteAlertKey?
    /// The way they come. Nil: an Aere up to beta 55, which writes one for each phone.
    public var way: Int?

    /// A `RemoteAlertPost` in each record.
    public static let way = 2

    public init(isPossible: Bool, key: RemoteAlertKey? = nil, way: Int? = RemoteAlertOffer.way) {
        self.isPossible = isPossible
        self.key = key
        self.way = way
    }

    /// Whether alerts from there can get to this phone.
    public var arrives: Bool { isPossible && way == Self.way }
}

/// Which questions are worth an alert, and when. A person at the Mac, or with the chat open on another device, sees them there.
nonisolated public struct RemoteAlertPlan: Sendable {
    /// So long a question has to wait. Many are answered at once.
    public static let wait: TimeInterval = 10
    /// The same when the person is there.
    public static let waitWhenSeen: TimeInterval = 120
    /// How often it is looked at whether they still are.
    static let lookAgain: TimeInterval = 15
    /// An agent that asks and asks doesn't ring all night.
    public static let mostPerHour = 40

    /// One that didn't go out is tried again after so long.
    static let retry: TimeInterval = 60

    public struct Step: Equatable, Sendable {
        /// The questions to tell of now, with the alert's id.
        public var send: [String: String] = [:]
        /// Alerts whose question is over.
        public var withdraw: [String] = []
        /// When to look again. Nil: when something changes.
        public var next: Date?
    }

    private struct Ask {
        var since: Date
        /// Once it was tried. It stays the same for the next try: the first may have got through and only its answer lost.
        var alert: String?
        var isOut = false
        var notBefore: Date?
    }
    private var asks: [String: Ask] = [:]
    private var sent: [Date] = []
    private let prefix: String

    public init(prefix: String) { self.prefix = prefix }

    /// `waiting`: every question that waits now; `seen`: those the person most likely has before them.
    public mutating func update(waiting: Set<String>, seen: Set<String>, now: Date = Date()) -> Step {
        var step = Step()
        for (key, ask) in asks where !waiting.contains(key) {
            if let alert = ask.alert { step.withdraw.append(alert) }
            asks[key] = nil
        }
        sent.removeAll { now.timeIntervalSince($0) >= 3600 }
        for key in waiting.sorted() {
            let ask = asks[key] ?? Ask(since: now)
            asks[key] = ask
            guard !ask.isOut else { continue }
            func lookAt(_ time: Date) { step.next = min(step.next ?? time, time) }
            let due = max(ask.since.addingTimeInterval(seen.contains(key) ? Self.waitWhenSeen : Self.wait), ask.notBefore ?? .distantPast)
            guard now >= due else {
                lookAt(seen.contains(key) ? min(due, now.addingTimeInterval(Self.lookAgain)) : due)
                continue
            }
            if ask.alert == nil {
                guard sent.count < Self.mostPerHour else {
                    lookAt((sent.first ?? now).addingTimeInterval(3600))
                    continue
                }
                sent.append(now)
            }
            let id = ask.alert ?? prefix + UUID().uuidString.lowercased()
            asks[key]?.alert = id
            asks[key]?.isOut = true
            step.send[key] = id
        }
        step.withdraw.sort()
        return step
    }

    /// The alert didn't get out.
    public mutating func failed(_ alert: String, now: Date = Date()) {
        guard let key = asks.first(where: { $0.value.alert == alert })?.key else { return }
        asks[key]?.isOut = false
        asks[key]?.notBefore = now.addingTimeInterval(Self.retry)
    }
}
