//
//  RemoteBytes.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) Plain bytes between two of the person's devices, beside the chats and on the same encrypted
//  line: a terminal, that Mac's screen, a program there. Nothing is opened to the network for them. Several streams run at once;
//  whoever sends waits while the other side is slow; each direction ends by itself.
//
//  What a stream is for is its kind, and each kind has a yes of its own on the Mac it is opened on (`RemoteGrants`), which being
//  connected never includes. The Mac asks itself for that yes at every message, not only at the first (`RemoteBytesDesk`).
//
//  Sites (RemotePort.swift) are older and stay as they are: a Mac from before this one knows them.
//

import Foundation

/// What a stream is for.
nonisolated public enum RemoteBytesKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case terminal, screen
    /// An agent's `ssh` (RemoteWork.swift).
    case ssh

    /// How much of one stream may be under way. A terminal's little: what the person types is answered behind it.
    public var window: Int {
        switch self {
        case .terminal: 128 * 1_024
        case .screen: 1_024 * 1_024
        case .ssh: 512 * 1_024
        }
    }
}

/// What either side says about one stream.
nonisolated public enum RemoteBytesMessage: Codable, Equatable, Sendable {
    /// Only from the one that opens it, first. `kind`: a `RemoteBytesKind`, or one that only a newer Aere knows. `what`: what to open, as the
    /// kind's own JSON.
    case open(kind: String, what: String)
    case bytes(Data)
    /// Something of the kind's own that isn't part of the bytes (the size of a window), as JSON. In order with them.
    case word(String)
    /// This much of what it was sent is through, so as much more may come.
    case took(Int)
    /// Nothing more comes from this side. `problem`: the stream is over, in both directions.
    case shut(problem: RemoteBytesProblem?)
}

nonisolated public enum RemoteBytesProblem: String, Codable, Equatable, Sendable, Error {
    /// The person at that Mac hasn't allowed this device this, or not any more.
    case notAllowed
    /// Not something that can be opened, or it didn't work.
    case refused
    /// As many as there may be are open there.
    case tooMany
    /// Somebody at that Mac pressed Stop, a moment ago.
    case stopped
    /// What it was opened for isn't there (any more).
    case nothingThere
    case lost

    /// One a newer Aere may say.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .lost
    }

    /// For the person who wanted a terminal.
    public var text: String { self == .tooMany ? "No more terminals can be open there. Close one first." : "That terminal didn\u{2019}t open. Try again." }
}

nonisolated public enum RemoteBytes {
    /// Streams one device may have open together.
    public static let maxStreams = 32
    /// What travels in one line, so that a chat's next words fit between two.
    public static let maxPiece = 32 * 1_024
    public static let maxWord = 16 * 1_024
    /// Words that wait for room on one stream. More, and nobody is listening there.
    public static let maxWaitingWords = 512
    /// For all streams of a connection together. One that has nothing under way may always send a piece.
    public static let lineWindow = 1_536 * 1_024
}

/// One end of a stream. Whoever has something to send looks at `hasRoom`, and goes on at `onRoom`.
@MainActor
public final class RemoteBytesEnd {
    public let kind: RemoteBytesKind
    /// `through` is called once the bytes are where they belong: until then they count against the sender's room.
    public var onBytes: ((_ data: Data, _ through: @escaping () -> Void) -> Void)?
    public var onWord: ((String) -> Void)?
    /// There is room again after there was none.
    public var onRoom: (() -> Void)?
    /// Some of what was sent is through there (`underWay`).
    public var onTook: (() -> Void)?
    /// The other side has said all it had to say. This one may go on.
    public var onFinish: (() -> Void)?
    /// Once, when both sides are done or it broke; not after `end()`.
    public var onEnd: ((RemoteBytesProblem?) -> Void)?

    fileprivate var onSay: ((RemoteBytesMessage) -> Void)?
    fileprivate var whenOver: (() -> Void)?
    /// False while the streams of this line together have enough under way.
    fileprivate var lineHasRoom: () -> Bool = { true }
    /// Sent, and not through there.
    public private(set) var underWay = 0
    /// To be sent, once there is room.
    public var waiting: Int { queue.reduce(0) { $0 + $1.size } }
    /// Came in, and not through here.
    private var untaken = 0
    private var queue: [RemoteBytesMessage] = []
    private var saidShut = false, heardShut = false, wantsRoom = false
    public private(set) var isOver = false

    fileprivate init(_ kind: RemoteBytesKind) { self.kind = kind }

    /// What is sent while there is none waits here, so nothing gets lost; but it takes memory.
    public var hasRoom: Bool {
        guard !isOver, !saidShut else { return false }
        let has = queue.isEmpty && mayGo
        if !has { wantsRoom = true }
        return has
    }
    private var mayGo: Bool { underWay == 0 || underWay < kind.window && lineHasRoom() }

    // MARK: Saying something

    public func send(_ data: Data) {
        guard !saidShut, !isOver else { return }
        var rest = data[...]
        while !rest.isEmpty {
            queue.append(.bytes(Data(rest.prefix(RemoteBytes.maxPiece))))
            rest = rest.dropFirst(RemoteBytes.maxPiece)
        }
        flow()
    }

    /// Nothing for one that is too long: a word is a few numbers or a name.
    public func say(_ word: some Encodable) {
        let text = String(decoding: RemoteWire.line(word), as: UTF8.self)
        guard !saidShut, !isOver, text.utf8.count <= RemoteBytes.maxWord else { return }
        guard queue.count(where: { if case .word = $0 { true } else { false } }) < RemoteBytes.maxWaitingWords else {
            // (Not under the feet of whoever says it.)
            return DispatchQueue.main.async { MainActor.assumeIsolated { self.fail(.refused) } }
        }
        queue.append(.word(text))
        flow()
    }

    /// What wasn't sent yet isn't any more. The other side has a part of something then: only right before the end.
    public func dropWaiting() { queue.removeAll { if case .bytes = $0 { true } else { false } } }

    /// Nothing more comes from here. After what was sent before.
    public func finish() {
        guard !saidShut, !isOver else { return }
        saidShut = true
        queue.append(.shut(problem: nil))
        flow()
    }

    /// Over at once, in both directions. Whoever calls it isn't told by `onEnd`.
    public func end(_ problem: RemoteBytesProblem = .lost) {
        guard !isOver else { return }
        onSay?(.shut(problem: problem))
        over(nil, isTold: false)
    }

    fileprivate func flow() {
        while !isOver, let next = queue.first {
            if case .shut = next {} else if !mayGo { break }
            queue.removeFirst()
            underWay += next.size
            onSay?(next)
        }
        if saidShut, heardShut, queue.isEmpty { return over(nil) }
        guard wantsRoom, !isOver, !saidShut, queue.isEmpty, mayGo else { return }
        wantsRoom = false
        onRoom?()
    }

    // MARK: Hearing something

    fileprivate func hear(_ message: RemoteBytesMessage) {
        guard !isOver else { return }
        switch message {
        case .open: break
        case .took(let count):
            // A count it can't have taken changes nothing for the worse.
            underWay = max(0, underWay - max(0, count))
            onTook?()
        case .shut(let problem?): over(problem)
        case .shut(nil):
            guard !heardShut else { return }
            heardShut = true
            onFinish?()
            flow()
        case .bytes, .word:
            guard !heardShut else { return }
            let size = message.size
            untaken += size
            // It doesn't wait for its room: it would fill this device's memory.
            guard size <= RemoteBytes.maxPiece, untaken <= kind.window + 2 * RemoteBytes.maxPiece else { return fail(.refused) }
            if case .bytes(let data) = message, let onBytes {
                var isThrough = false
                onBytes(data) { [weak self] in
                    guard !isThrough else { return }
                    isThrough = true
                    self?.took(size)
                }
            } else {
                if case .word(let text) = message { onWord?(text) }
                took(size)
            }
        }
    }

    private func took(_ size: Int) {
        guard !isOver else { return }
        untaken -= size
        onSay?(.took(size))
    }

    /// Something is wrong with it: both sides hear.
    fileprivate func fail(_ problem: RemoteBytesProblem) {
        guard !isOver else { return }
        onSay?(.shut(problem: problem))
        over(problem)
    }

    fileprivate func over(_ problem: RemoteBytesProblem?, isTold: Bool = true) {
        guard !isOver else { return }
        isOver = true
        queue = []
        underWay = 0
        let told = isTold ? onEnd : nil, gone = whenOver
        onSay = nil
        whenOver = nil
        onBytes = nil
        onWord = nil
        onRoom = nil
        onTook = nil
        onFinish = nil
        onEnd = nil
        gone?()
        told?(problem)
    }
}

extension RemoteBytesMessage {
    /// What it takes of the room.
    nonisolated var size: Int {
        switch self {
        case .bytes(let data): data.count
        case .word(let text): text.utf8.count
        case .open, .took, .shut: 0
        }
    }
}

/// All streams of one connection, on either side of it.
@MainActor
public final class RemoteBytesDesk {
    private var ends: [Int: RemoteBytesEnd] = [:]
    private let say: (Int, RemoteBytesMessage) -> Void
    private var last = 0

    /// (Where they are opened) Whether the person here allows this device that kind now. Asked at every message.
    public var mayUse: (RemoteBytesKind) -> Bool = { _ in false }
    /// Takes what was opened, or says why not.
    public var onOpen: ((_ end: RemoteBytesEnd, _ what: String) -> RemoteBytesProblem?)?

    public init(say: @escaping (Int, RemoteBytesMessage) -> Void) { self.say = say }

    public var count: Int { ends.count }
    public func count(of kind: RemoteBytesKind) -> Int { ends.values.count { $0.kind == kind } }

    /// Opens one on the other side. It can be written to at once.
    public func open(_ kind: RemoteBytesKind, _ what: some Encodable) -> RemoteBytesEnd {
        last += 1
        let end = add(RemoteBytesEnd(kind), as: last)
        say(last, .open(kind: kind.rawValue, what: String(decoding: RemoteWire.line(what), as: UTF8.self)))
        return end
    }

    /// The other side opened one, or says something about one that is open.
    public func hearOpener(_ message: RemoteBytesMessage, on stream: Int) {
        guard case .open(let name, let what) = message else {
            guard let end = ends[stream] else { return }
            guard mayUse(end.kind) else { return end.fail(.notAllowed) }
            return hear(message, on: stream)
        }
        guard ends[stream] == nil else { return }
        guard let kind = RemoteBytesKind(rawValue: name), what.utf8.count <= RemoteBytes.maxWord, ends.count < RemoteBytes.maxStreams, let onOpen else {
            return say(stream, .shut(problem: .refused))
        }
        guard mayUse(kind) else { return say(stream, .shut(problem: .notAllowed)) }
        let end = add(RemoteBytesEnd(kind), as: stream)
        if let problem = onOpen(end, what) { end.fail(problem) }
    }

    /// About one that was opened from here.
    public func hear(_ message: RemoteBytesMessage, on stream: Int) {
        ends[stream]?.hear(message)
        // Others may have waited for room on the line.
        if case .took = message { for end in ends.values { end.flow() } }
    }

    private func add(_ end: RemoteBytesEnd, as stream: Int) -> RemoteBytesEnd {
        ends[stream] = end
        end.onSay = { [weak self] in self?.say(stream, $0) }
        end.lineHasRoom = { [weak self] in self.map { $0.ends.values.reduce(0) { $0 + $1.underWay } < RemoteBytes.lineWindow } ?? false }
        end.whenOver = { [weak self] in self?.ends[stream] = nil }
        return end
    }

    /// The person took back their yes: those of that kind are over at once. Nil: all.
    public func endAll(_ kind: RemoteBytesKind? = nil, _ problem: RemoteBytesProblem) {
        for end in ends.values where kind == nil || end.kind == kind { end.fail(problem) }
    }

    /// The connection is gone: nothing can be said any more.
    public func lineEnded() {
        for end in ends.values { end.over(.lost) }
    }
}
