//
//  RemoteDirectLine.swift
//  AereAgentKit
//
//  (Your Machines, simpler, 2026-12-23) One direct connection between two Macs as the rest of Aere uses it: a socket, sealed
//  (`RemoteSecureLine`), with room for both directions of use at once. On `use` this Mac is the client of the other; on
//  `onTheirs` the other is this one's. Each is what an SSH connection was: its own handshake, then its own lines. One can end
//  and begin again while the other goes on.
//
//  No timers and no network in here: the app gives it a socket, decides who may do what, and closes it when it isn't needed.
//

import Foundation

@MainActor
public protocol RemoteDirectSocket: AnyObject {
    var onData: ((Data) -> Void)? { get set }
    /// The other side closed it, or it broke. Not after `close()`.
    var onEnd: (() -> Void)? { get set }
    func send(_ data: Data)
    /// What was sent before still goes out.
    func close()
}

@MainActor
public final class RemoteDirectLine {
    public enum Said: Equatable, Sendable {
        case line(Data)
        /// The other side ended this use, or the whole line is over.
        case end
    }
    public enum End: Equatable, Sendable {
        case closed
        case problem(RemoteSecureLine.Problem)
    }

    public let side: RemoteSecureLine.Side
    /// `RemoteDirectWord.connects` was said on it.
    public var isToConnect = false
    /// It comes from another machine of this person's own: Tailscale's name for that. Nil: it doesn't, or nobody knows. The app finds out.
    public var ownMachine: String?
    /// How often the other side asked something before it was known who it is. The app counts.
    public var asks = 0
    /// The other Mac's key, once a handshake on this line proved it. The app sets it, and with it the line takes whole chats.
    public var peer: String? { didSet { if peer != nil { secure.isTrusted = true } } }

    public var onOpen: (() -> Void)?
    public var onWord: ((RemoteDirectWord) -> Void)?
    /// Something came in, also when it is only a part of a long line.
    public var onData: (() -> Void)?
    /// What the other Mac asks of this one.
    public var onTheirs: ((Said) -> Void)?
    /// Once, when the line is over for any reason but `close()`; after each use was told.
    public var onEnd: ((End) -> Void)?

    private var secure: RemoteSecureLine
    private let socket: any RemoteDirectSocket
    private var mine: ((Said) -> Void)?
    /// This use's number, and whether the other side has begun it too.
    private var use = 0, isBegun = false
    /// The other Mac has begun on its channel and hasn't ended it.
    private var isAnswering = false
    private var isOver = false

    public init(_ side: RemoteSecureLine.Side, socket: any RemoteDirectSocket) {
        self.side = side
        self.socket = socket
        secure = RemoteSecureLine(side)
    }

    public var isOpen: Bool { !isOver && secure.isOpen }
    public var binding: String? { secure.binding }
    public var isUsed: Bool { mine != nil }
    /// By either Mac.
    public var isInUse: Bool { mine != nil || isAnswering }

    public func start() {
        socket.onData = { [weak self] data in self?.take(data) }
        socket.onEnd = { [weak self] in self?.end(.closed) }
        if side == .dials { socket.send(secure.opening) }
    }

    private func take(_ data: Data) {
        guard !isOver else { return }
        onData?()
        let wasOpen = secure.isOpen
        do {
            if let answer = try secure.take(data) { socket.send(answer) }
            if !wasOpen, secure.isOpen { onOpen?() }
            while !isOver, let frame = try secure.next() { hear(frame) }
        } catch let problem as RemoteSecureLine.Problem {
            socket.close()
            end(.problem(problem))
        } catch {
            socket.close()
            end(.problem(.broken))
        }
    }

    private func hear(_ frame: RemoteSecureLine.Frame) {
        if frame.kind == .begin { return begin(frame) }
        let said: Said = frame.kind == .end ? .end : .line(frame.payload)
        switch frame.channel {
        case .word:
            if case .line(let data) = said, let word = RemoteWire.read(RemoteDirectWord.self, from: data) { onWord?(word) }
        case myChannel:
            guard isBegun, let hears = mine else { return }
            if said == .end { mine = nil }
            hears(said)
        case .asks, .back:
            guard isAnswering else { return }
            isAnswering = said != .end
            onTheirs?(said)
        }
    }

    private func begin(_ frame: RemoteSecureLine.Frame) {
        if frame.channel == myChannel {
            if mine != nil, frame.payload == Data(String(use).utf8) { isBegun = true }
        } else if frame.channel == theirChannel, frame.payload.count <= 20 {
            if isAnswering { onTheirs?(.end) }
            isAnswering = true
            send(frame)
        }
    }

    private func end(_ why: End) {
        guard !isOver else { return }
        isOver = true
        let hears = mine
        mine = nil
        hears?(.end)
        if isAnswering {
            isAnswering = false
            onTheirs?(.end)
        }
        onEnd?(why)
    }

    /// Nobody here is told: whoever closes it knows.
    public func close() {
        guard !isOver else { return }
        isOver = true
        mine = nil
        isAnswering = false
        socket.close()
    }

    // MARK: Saying something

    private var myChannel: RemoteSecureLine.Channel { side == .dials ? .asks : .back }
    private var theirChannel: RemoteSecureLine.Channel { side == .dials ? .back : .asks }

    private func send(_ frame: RemoteSecureLine.Frame) {
        guard !isOver, let bytes = secure.seal(frame) else { return }
        socket.send(bytes)
    }

    public func say(_ word: RemoteDirectWord) { send(.init(.word, .line, RemoteWire.line(word))) }

    /// From now on this Mac is the other's client on this line. False: it already is, or the line isn't open.
    public func use(_ hear: @escaping (Said) -> Void) -> Bool {
        guard isOpen, mine == nil else { return false }
        mine = hear
        use += 1
        isBegun = false
        send(.init(myChannel, .begin, Data(String(use).utf8)))
        return true
    }
    public func ask(_ line: Data) { if mine != nil { send(.init(myChannel, .line, line)) } }
    public func endUse() {
        guard mine != nil else { return }
        mine = nil
        send(.init(myChannel, .end))
    }

    public func answer(_ line: Data) { if isAnswering { send(.init(theirChannel, .line, line)) } }
    public func endAnswering() {
        guard isAnswering else { return }
        isAnswering = false
        send(.init(theirChannel, .end))
    }
}
