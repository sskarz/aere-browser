//
//  RemoteLinkCore.swift
//  AereAgentKit
//
//  Shared pure-Swift remote client core for `PhoneLink` (iOS), `RemoteMachineLink` (macOS),
//  and `aere-linux` (`RemoteCapabilities` wire parity). Zero UI/Observation imports; Linux Swift 6.2 safe.
//

import Foundation

// MARK: - Capabilities (wire-identical bitset replacing 24 Bool? fields on RemoteProjects)

nonisolated public enum RemoteCapability: String, CaseIterable, Sendable {
    case opensPorts, looksForAgents, takesPicks, takesEdits, takesPins, takesFiles, startsThreads, makesProjects
    case changesProjects, setsUpProjects, showsMedia, showsArtifacts, listsArtifacts, changesDesigns, saysUsage
    case keepsNotes, switchesAgents, switchesProjectAgents, makesFolders, takesFreeModes, takesSettings
    case takesFolders, macSharesAll, pinsArtifacts

    public var bit: UInt32 {
        guard let index = Self.allCases.firstIndex(of: self) else { return 0 }
        return UInt32(1) << UInt32(index)
    }
}

nonisolated public struct RemoteCapabilities: OptionSet, Equatable, Hashable, Sendable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init(_ capabilities: [RemoteCapability]) { rawValue = capabilities.reduce(0) { $0 | $1.bit } }

    public static let opensPorts = Self(rawValue: RemoteCapability.opensPorts.bit)
    public static let looksForAgents = Self(rawValue: RemoteCapability.looksForAgents.bit)
    public static let takesPicks = Self(rawValue: RemoteCapability.takesPicks.bit)
    public static let takesEdits = Self(rawValue: RemoteCapability.takesEdits.bit)
    public static let takesPins = Self(rawValue: RemoteCapability.takesPins.bit)
    public static let takesFiles = Self(rawValue: RemoteCapability.takesFiles.bit)
    public static let startsThreads = Self(rawValue: RemoteCapability.startsThreads.bit)
    public static let makesProjects = Self(rawValue: RemoteCapability.makesProjects.bit)
    public static let changesProjects = Self(rawValue: RemoteCapability.changesProjects.bit)
    public static let setsUpProjects = Self(rawValue: RemoteCapability.setsUpProjects.bit)
    public static let showsMedia = Self(rawValue: RemoteCapability.showsMedia.bit)
    public static let showsArtifacts = Self(rawValue: RemoteCapability.showsArtifacts.bit)
    public static let listsArtifacts = Self(rawValue: RemoteCapability.listsArtifacts.bit)
    public static let changesDesigns = Self(rawValue: RemoteCapability.changesDesigns.bit)
    public static let saysUsage = Self(rawValue: RemoteCapability.saysUsage.bit)
    public static let keepsNotes = Self(rawValue: RemoteCapability.keepsNotes.bit)
    public static let switchesAgents = Self(rawValue: RemoteCapability.switchesAgents.bit)
    public static let switchesProjectAgents = Self(rawValue: RemoteCapability.switchesProjectAgents.bit)
    public static let makesFolders = Self(rawValue: RemoteCapability.makesFolders.bit)
    public static let takesFreeModes = Self(rawValue: RemoteCapability.takesFreeModes.bit)
    public static let takesSettings = Self(rawValue: RemoteCapability.takesSettings.bit)
    public static let takesFolders = Self(rawValue: RemoteCapability.takesFolders.bit)
    public static let macSharesAll = Self(rawValue: RemoteCapability.macSharesAll.bit)
    public static let pinsArtifacts = Self(rawValue: RemoteCapability.pinsArtifacts.bit)

    /// Capabilities advertised by a current Mac host (excluding dynamic `looksForAgents`).
    public static let macHost: Self = [
        .opensPorts, .takesPicks, .takesEdits, .takesPins, .takesFiles, .startsThreads,
        .makesProjects, .changesProjects, .setsUpProjects, .showsMedia, .showsArtifacts,
        .listsArtifacts, .changesDesigns, .saysUsage, .keepsNotes, .switchesAgents,
        .switchesProjectAgents, .makesFolders, .takesFreeModes, .takesSettings,
        .takesFolders, .macSharesAll, .pinsArtifacts,
    ]
    public static let linuxHost: Self = [.opensPorts]

    public func contains(_ capability: RemoteCapability) -> Bool { rawValue & capability.bit != 0 }
    public mutating func set(_ capability: RemoteCapability, _ enabled: Bool) {
        if enabled { rawValue |= capability.bit } else { rawValue &= ~capability.bit }
    }
}

// MARK: - Link state & reconnect policy

nonisolated public enum RemoteLinkState: Equatable, Sendable {
    case off, connecting(isAgain: Bool), waiting(code: String), on, trouble(RemoteTrouble)

    public var isOn: Bool { self == .on }
    public var isConnecting: Bool {
        switch self {
        case .connecting: true
        case .off, .waiting, .on, .trouble: false
        }
    }
    public var trouble: RemoteTrouble? {
        switch self {
        case .trouble(let why): why
        case .off, .connecting, .waiting, .on: nil
        }
    }
}

nonisolated public enum RemoteReconnectPolicy: Equatable, Sendable {
    case mac, phone(isUpdating: Bool)

    public func triesAgain(_ trouble: RemoteTrouble, hasSeen: Bool, isSetup: Bool, isUpdateRestart: Bool = false) -> Bool {
        if isSetup { return false }
        if case .phone = self {
            return switch trouble {
            case .hostKeyChanged, .remoteLoginOff, .tryLater: hasSeen
            case .other: isUpdateRestart
            case .unreachable, .unknownName, .keyRefused, .firstConnection, .tailscaleCheck, .aereMissing,
                 .aereMissingOnLinux, .aereNotOpen, .nothingAnswers, .hostNeedsUpdate, .thisMacNeedsUpdate,
                 .sharingOff, .agentsOff, .denied, .unanswered, .notLooking, .localNetworkOff, .offline,
                 .removed, .otherMachine, .lost: isUpdateRestart || trouble.triesAgain
            }
        }
        if trouble.triesAgain { return true }
        guard hasSeen else { return false }
        return switch trouble {
        case .hostKeyChanged, .remoteLoginOff, .tryLater, .other: true
        case .unreachable, .unknownName, .keyRefused, .firstConnection, .tailscaleCheck, .aereMissing,
             .aereMissingOnLinux, .aereNotOpen, .nothingAnswers, .hostNeedsUpdate, .thisMacNeedsUpdate,
             .sharingOff, .agentsOff, .denied, .unanswered, .notLooking, .localNetworkOff, .offline,
             .removed, .otherMachine, .lost: false
        }
    }

    public func retryDelay(attempt: Int) -> TimeInterval {
        let clamped = max(0, attempt)
        return switch self {
        case .phone(let isUpdating): clamped == 0 ? 0.3 : min(isUpdating ? 3 : 60, Double(1 << min(clamped, 6)))
        case .mac: min(300, Double(1 << min(clamped, 9)))
        }
    }
}

// MARK: - Sequence tracking, chat watches, and delta application

nonisolated public struct RemoteWireSession: Sendable {
    public private(set) var expected = 1
    public private(set) var watching: [UUID: Int] = [:]
    public var chats: [UUID: RemoteChat] = [:]
    public var gone: Set<UUID> = []

    public init() {}
    public mutating func resetSequence() { expected = 1 }

    public mutating func decode(_ line: Data, onGap: ([UUID]) -> Void) -> RemoteEvent? {
        guard let numbered = RemoteWire.read(RemoteNumbered.self, from: line) else { return nil }
        if numbered.n != expected, !watching.isEmpty { onGap(Array(watching.keys)) }
        expected = numbered.n + 1
        return numbered.event
    }

    @discardableResult
    public mutating func watch(_ chat: UUID) -> Bool {
        let next = (watching[chat] ?? 0) + 1
        watching[chat] = next
        return next == 1
    }

    @discardableResult
    public mutating func unwatch(_ chat: UUID) -> Bool {
        guard let count = watching[chat] else { return false }
        if count > 1 { watching[chat] = count - 1; return false }
        watching[chat] = nil
        chats[chat] = nil
        gone.remove(chat)
        return true
    }

    public func isWatching(_ chat: UUID) -> Bool { watching[chat] != nil }

    @discardableResult
    public mutating func receive(_ chat: RemoteChat) -> Bool {
        guard watching[chat.id] != nil else { return false }
        gone.remove(chat.id)
        chats[chat.id] = chat
        return true
    }

    public enum DeltaOutcome: Sendable { case ignored, applied(RemoteChat), needsResync(UUID) }

    public mutating func apply(_ change: RemoteChatChange) -> DeltaOutcome {
        guard watching[change.chat] != nil else { return .ignored }
        guard var chat = chats[change.chat], chat.apply(change) else { return .needsResync(change.chat) }
        chats[change.chat] = chat
        return .applied(chat)
    }

    public mutating func markGone(_ chat: UUID) {
        chats[chat] = nil
        gone.insert(chat)
    }
}

// MARK: - Idempotent outgoing press queue

@MainActor
public final class RemotePressQueue {
    public enum Delivery: Equatable, Sendable { case queued, sent }
    private struct Entry { var request: RemoteRequest; var at: Date; var delivery: Delivery; var done: (String?) -> Void }

    public static let lifetime: TimeInterval = 120
    public static let unsureProblem = "The connection dropped, so it may not have arrived. Look at the chat before you try again."
    private var entries: [String: Entry] = [:]
    public private(set) var order: [String] = []
    public init() {}
    public var isEmpty: Bool { order.isEmpty }

    public func enqueue(id: String, request: RemoteRequest, delivery: Delivery, now: Date = Date(), done: @escaping (String?) -> Void) {
        entries[id] = Entry(request: request, at: now, delivery: delivery, done: done)
        order.append(id)
    }

    public func contains(where predicate: (RemoteRequest) -> Bool) -> Bool { entries.values.contains { predicate($0.request) } }

    public func finish(_ id: String, problem: String?) {
        order.removeAll { $0 == id }
        entries.removeValue(forKey: id)?.done(problem)
    }

    public func finishAll(keepsUnsent predicate: ((RemoteRequest) -> Bool)? = nil, unsent: String, unsure: String = RemotePressQueue.unsureProblem) {
        for id in order {
            guard let entry = entries[id] else { continue }
            if let predicate, entry.delivery == .queued, predicate(entry.request) { continue }
            finish(id, problem: entry.delivery == .sent ? unsure : unsent)
        }
    }

    public func drop(where predicate: (RemoteRequest) -> Bool) {
        for id in order where entries[id].map({ predicate($0.request) }) ?? true { finish(id, problem: nil) }
    }

    public func dropExpired(now: Date = Date(), scale: Double = 1, unsent: String, unsure: String = RemotePressQueue.unsureProblem) {
        let maxAge = Self.lifetime * scale
        for id in order {
            guard let entry = entries[id] else { finish(id, problem: unsent); continue }
            if now.timeIntervalSince(entry.at) >= maxAge { finish(id, problem: entry.delivery == .sent ? unsure : unsent) }
        }
    }

    public func markSentAndResend(_ send: (RemoteRequest) -> Void) {
        for id in order {
            guard var entry = entries[id] else { continue }
            entry.delivery = .sent
            entries[id] = entry
            send(entry.request)
        }
    }
}

// MARK: - Unified one-shot RPC ask table

@MainActor
public final class RemoteAskTable<Value: Sendable> {
    private struct Entry { var tag: UUID?; var timeout: Task<Void, Never>?; var reply: (Value) -> Void }
    private var entries: [String: Entry] = [:]
    public init() {}

    public func register(id: String = UUID().uuidString, tag: UUID? = nil, timeoutSeconds: Double, fallback: Value, send: (String) -> Void, done: @escaping (Value) -> Void) {
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            if !Task.isCancelled { self?.resolve(id, with: fallback) }
        }
        entries[id] = Entry(tag: tag, timeout: task, reply: done)
        send(id)
    }

    public func ask(id: String = UUID().uuidString, tag: UUID? = nil, timeoutSeconds: Double, fallback: Value, send: (String) -> Void) async -> Value {
        await withCheckedContinuation { continuation in
            register(id: id, tag: tag, timeoutSeconds: timeoutSeconds, fallback: fallback, send: send) { continuation.resume(returning: $0) }
        }
    }

    @discardableResult
    public func resolve(_ id: String, with value: Value) -> Bool {
        guard let entry = entries.removeValue(forKey: id) else { return false }
        entry.timeout?.cancel()
        entry.reply(value)
        return true
    }

    public func cancelTagged(_ tag: UUID, with fallback: Value) {
        for id in entries.compactMap({ $0.value.tag == tag ? $0.key : nil }) { resolve(id, with: fallback) }
    }

    public func cancelAll(with fallback: Value) {
        let pending = entries
        entries = [:]
        for entry in pending.values { entry.timeout?.cancel(); entry.reply(fallback) }
    }
}

// MARK: - Newline-delimited wire framing

nonisolated public struct RemoteLineBuffer: Sendable {
    private var rest = Data()
    private var isTooLong = false
    private let maxBytes: Int

    public init(maxBytes: Int = RemoteWire.maxLineBytes) { self.maxBytes = maxBytes }

    /// Appends raw transport bytes, emitting each complete non-empty line under `maxBytes`.
    /// Returns `true` if trailing partial bytes remain buffered.
    @discardableResult
    public mutating func feed(_ bytes: some Collection<UInt8>, onLine: (Data) -> Void) -> Bool {
        var start = bytes.startIndex
        while let end = bytes[start...].firstIndex(of: 0x0A) {
            rest.append(contentsOf: bytes[start..<end])
            if !isTooLong, !rest.isEmpty, rest.count <= maxBytes { onLine(rest) }
            rest = Data()
            isTooLong = false
            start = bytes.index(after: end)
        }
        guard !isTooLong else { return false }
        let tail = bytes[start...]
        rest.append(contentsOf: tail)
        if rest.count > maxBytes { rest = Data(); isTooLong = true }
        return !tail.isEmpty
    }
}

// MARK: - Optimistic edits & artifact sorting

nonisolated public struct RemotePendingEdits<Edit: Sendable>: Sendable {
    public struct Item: Sendable { public let what: Edit; public let number: Int }
    private var byID: [UUID: [Item]] = [:]
    private var counter = 0
    public init() {}
    public var isEmpty: Bool { byID.isEmpty }
    public var keys: Dictionary<UUID, [Item]>.Keys { byID.keys }
    public subscript(_ id: UUID) -> [Item] { byID[id] ?? [] }

    @discardableResult
    public mutating func append(_ edit: Edit, for id: UUID) -> Int {
        counter += 1
        byID[id, default: []].append(Item(what: edit, number: counter))
        return counter
    }

    public mutating func remove(for id: UUID, where isOver: (Item) -> Bool) {
        guard let kept = byID[id]?.filter({ !isOver($0) }) else { return }
        byID[id] = kept.isEmpty ? nil : kept
    }
}

nonisolated public enum RemoteEditOverlay {
    public enum ChatEditKind: CaseIterable, Sendable { case name, pin, state }

    public static func kind(of edit: RemoteChatEdit) -> ChatEditKind {
        switch edit {
        case .rename: .name
        case .pin: .pin
        case .resolve, .reopen, .close, .delete, .bringIn: .state
        }
    }

    public static func apply(_ edits: [RemoteChatEdit], to row: RemoteThread) -> RemoteThread? {
        var row = row
        for edit in edits {
            switch edit {
            case .rename(let title): row.title = title
            case .resolve: (row.group, row.isUnseen, row.question) = ("resolved", nil, nil)
            case .reopen: row.group = "idle"
            case .pin(let pinned): row.isPinned = pinned ? true : nil
            case .close, .delete: return nil
            case .bringIn: break
            }
        }
        return row
    }

    public static func isSettled(_ edit: RemoteChatEdit, on row: RemoteThread?) -> Bool {
        switch edit {
        case .rename(let title): row?.title == title
        case .resolve: row?.group == "resolved"
        case .reopen: row.map { $0.group != "resolved" } ?? false
        case .pin(let pinned): (row?.isPinned == true) == pinned
        case .close, .delete: row == nil
        case .bringIn: true
        }
    }

    public static func sortedArtifacts(_ items: [RemoteArtifactItem]) -> [RemoteArtifactItem] {
        items.sorted { a, b in
            a.isPinned != b.isPinned ? a.isPinned : (a.changed != b.changed ? a.changed > b.changed : a.number > b.number)
        }
    }

    public static func apply(_ edits: [RemoteArtifactEdit], to item: RemoteArtifactItem) -> RemoteArtifactItem? {
        var item = item
        for edit in edits {
            switch edit {
            case .rename(let title): item.title = title
            case .delete: return nil
            case .pin(let isPinned): item.pinned = isPinned ? true : nil
            case .makeLatest, .duplicate, .design: break
            }
        }
        return item
    }
}
