//
//  RemoteTerminal.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) A terminal of one Mac on another device. The shell belongs to the Mac it runs on
//  (`TerminalRoom`): it goes on when the device sleeps or loses its line, and the device takes it up again where it was. What the
//  shell writes is numbered by its bytes, so nothing is missed and nothing comes twice; and what is kept of it is limited, so a
//  program that writes without end fills no memory.
//

import Foundation

/// One terminal, as lists show it.
nonisolated public struct RemoteTerminal: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// The program in front, "zsh" or "npm".
    public var name: String
    /// "~/code/app": where it was opened.
    public var folder: String
    /// The chat it was opened from, and the project that is of (one nobody has written in yet has no chat).
    public var chat: UUID?
    public var project: UUID?
    public var began: Date
    /// Something else than its shell runs in it.
    public var isBusy: Bool
    public init(id: UUID, name: String, folder: String, chat: UUID? = nil, project: UUID? = nil, began: Date = Date(), isBusy: Bool = false) {
        self.id = id
        self.name = name
        self.folder = folder
        self.chat = chat
        self.project = project
        self.began = began
        self.isBusy = isBusy
    }

    /// What another machine lists: each once, and no more than a page can show.
    public static func list(_ said: [RemoteTerminal]) -> [RemoteTerminal] {
        var known: Set<UUID> = []
        return said.prefix(200).filter { known.insert($0.id).inserted }
    }
}

nonisolated public struct RemoteTerminalSize: Codable, Equatable, Hashable, Sendable {
    public var columns: Int, rows: Int
    public init(_ columns: Int, _ rows: Int) {
        self.columns = columns
        self.rows = rows
    }
    /// One a program can work with, whatever a device says.
    public var bounded: Self { Self(min(1_000, max(10, columns)), min(500, max(3, rows))) }
}

/// (`RemoteBytesMessage.open`'s `what`) Which one, or a new one.
nonisolated public struct RemoteTerminalOpening: Codable, Equatable, Sendable {
    /// Made by the device, so that one asked for twice is opened once.
    public var terminal: UUID
    /// A new one starts in the folder that this chat works in, or else in this project's. Neither: in the person's home.
    public var chat: UUID?
    public var project: UUID?
    /// It is to be there already.
    public var isKnown: Bool
    public var size: RemoteTerminalSize
    /// The device has everything up to here on screen (`RemoteTerminalReader.have`). Nil: nothing.
    public var have: Int?
    public init(terminal: UUID, chat: UUID? = nil, project: UUID? = nil, isKnown: Bool = false, size: RemoteTerminalSize, have: Int? = nil) {
        self.terminal = terminal
        self.chat = chat
        self.project = project
        self.isKnown = isKnown
        self.size = size
        self.have = have
    }
}

/// What travels beside the bytes (`RemoteBytesMessage.word`).
nonisolated public enum RemoteTerminalWord: Codable, Equatable, Sendable {
    /// From the device: its window has this size, and the person works there now. To it: another one's has, so lines break as there.
    case size(RemoteTerminalSize)
    /// From the device: the person closed it, and what runs in it ends.
    case close
    /// To the device: the bytes that follow begin here. Where that isn't what it has, it begins with an empty screen, and with `modes` first.
    /// Up to `live` it was written before: a program that asked its terminal something in there waits for no answer any more.
    case from(Int, modes: String, live: Int)
    /// To the device: whether it is the one in use. When several look at a terminal, only that one answers what a program asks it.
    case inUse(Bool)
    /// To the device: its shell ended by itself.
    case ended(code: Int32?)
}

/// What a terminal wrote, the last of it.
nonisolated public struct RemoteTerminalLog: Sendable {
    /// Numbers of bytes since the terminal began: the first that is kept, and the next that comes.
    public private(set) var start = 0, end = 0
    private var chunks: [Data] = []
    private let most: Int
    /// The state the terminal was in at `start`.
    private var modes = RemoteTerminalModes()
    private static let chunk = 64 * 1_024

    public init(most: Int = 2 * 1_024 * 1_024) { self.most = most }

    public mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        end += data.count
        if let last = chunks.last, last.count + data.count <= Self.chunk { chunks[chunks.count - 1].append(data) } else { chunks.append(Data(data)) }
        while end - start > most, chunks.count > 1 {
            let gone = chunks.removeFirst()
            modes.read(gone)
            start += gone.count
        }
    }

    /// Some of what follows `place`. Nil: that is gone, or nothing follows.
    public func piece(from place: Int, most: Int = RemoteBytes.maxPiece) -> Data? {
        guard place >= start, place < end else { return nil }
        var at = end
        for chunk in chunks.reversed() {
            at -= chunk.count
            guard place >= at else { continue }
            let from = chunk.startIndex + (place - at)
            return Data(chunk[from..<min(chunk.endIndex, from + most)])
        }
        return nil
    }

    /// Where a device begins that has everything up to `have`, and what puts an empty screen in the state the terminal was in there.
    public func beginning(for have: Int?) -> (place: Int, modes: String) {
        if let have, have >= start, have <= end { return (have, "") }
        guard start > 0 else { return (0, "") }
        // At a line's start: not in the middle of a letter or a command.
        var state = modes, place = start
        if let head = piece(from: start, most: 8 * 1_024), let line = head.firstIndex(of: 0x0A) {
            let skipped = head[...line]
            state.read(Data(skipped))
            place += skipped.count
        }
        return (place, state.text)
    }
}

/// The switches a program sets in a terminal that a screen drawn from the middle would miss: the second screen that editors use, a hidden
/// cursor, the mouse, marked pastes.
nonisolated struct RemoteTerminalModes: Equatable, Sendable {
    private static let kept: Set<Int> = [1, 7, 25, 47, 1_000, 1_002, 1_003, 1_004, 1_006, 1_047, 1_049, 2_004]
    private var switches: [Int: Bool] = [:]
    /// Of `ESC [ ? 1 ; 2 h`, which may come in parts.
    private enum Place { case text, escape, bracket, numbers }
    private var place = Place.text
    private var numbers: [Int] = []

    mutating func read(_ data: Data) {
        for byte in data {
            switch place {
            case .text: if byte == 0x1B { place = .escape }
            case .escape:
                switch byte {
                case UInt8(ascii: "["): place = .bracket
                // Everything as at the start.
                case UInt8(ascii: "c"): switches = [:]; place = .text
                case 0x1B: break
                default: place = .text
                }
            case .bracket:
                guard byte == UInt8(ascii: "?") else { place = byte == 0x1B ? .escape : .text; continue }
                place = .numbers
                numbers = [0]
            case .numbers:
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"):
                    numbers[numbers.count - 1] = min(100_000, numbers[numbers.count - 1] * 10 + Int(byte - UInt8(ascii: "0")))
                case UInt8(ascii: ";") where numbers.count < 16: numbers.append(0)
                case UInt8(ascii: "h"), UInt8(ascii: "l"):
                    for number in numbers where Self.kept.contains(number) { switches[number] = byte == UInt8(ascii: "h") }
                    place = .text
                case 0x1B: place = .escape
                default: place = .text
                }
            }
        }
    }

    var text: String { switches.sorted { $0.key < $1.key }.map { "\u{1B}[?\($0.key)\($0.value ? "h" : "l")" }.joined() }
}

/// (On the Mac it runs on) One device's look at a terminal: what it hasn't got yet goes out as fast as it takes it. One that is slower than
/// the program misses what isn't kept any more and goes on with what is; the program never waits for it.
@MainActor
public final class RemoteTerminalViewer {
    public let end: RemoteBytesEnd
    private var place: Int

    public init(_ end: RemoteBytesEnd, log: RemoteTerminalLog, have: Int?) {
        self.end = end
        place = 0
        begin(log, have)
    }

    private func begin(_ log: RemoteTerminalLog, _ have: Int?) {
        let beginning = log.beginning(for: have)
        place = beginning.place
        end.say(RemoteTerminalWord.from(place, modes: beginning.modes, live: log.end))
    }

    public func send(from log: RemoteTerminalLog) {
        while place < log.end, end.hasRoom {
            guard let piece = log.piece(from: place) else {
                begin(log, nil)
                continue
            }
            place += piece.count
            end.send(piece)
        }
    }

    /// Everything the terminal wrote is on its way.
    public func isDone(_ log: RemoteTerminalLog) -> Bool { place >= log.end }
}

/// (On the device) One terminal as its screen needs it, over as many lines as it takes.
@MainActor
public final class RemoteTerminalReader {
    /// Everything up to here is on screen.
    public private(set) var have: Int?
    /// For the screen: what the terminal wrote.
    public var onBytes: ((Data) -> Void)?
    /// The screen is to be empty, as a new one.
    public var onReset: (() -> Void)?
    public var onSize: ((RemoteTerminalSize) -> Void)?
    /// It is used from here again, or from another device now (`isInUse`).
    public var onUse: ((Bool) -> Void)?
    /// Its shell ended.
    public var onExit: ((Int32?) -> Void)?
    /// The stream is over, though the terminal may go on there. `take(up:)` with a new one goes on from here.
    public var onLost: ((RemoteBytesProblem?) -> Void)?
    private var end: RemoteBytesEnd?
    public private(set) var hasExited = false
    /// The terminal is used from here, and not from another device that looks at it too.
    public private(set) var isInUse = true
    /// What comes before this was written before.
    private var live = 0
    /// What is on its way to the screen now was written before.
    private var isOld = false

    public init() {}

    public var isOn: Bool { end?.isOver == false }

    public func take(up end: RemoteBytesEnd) {
        self.end?.end()
        self.end = end
        isInUse = true
        end.onBytes = { [weak self] data, through in
            guard let self else { return through() }
            let place = have ?? 0, old = min(data.count, max(0, live - place))
            have = place + data.count
            isOld = true
            if old > 0 { onBytes?(Data(data.prefix(old))) }
            isOld = false
            if old < data.count { onBytes?(old == 0 ? data : Data(data.dropFirst(old))) }
            through()
        }
        end.onWord = { [weak self] text in
            guard let self, let word = RemoteWire.read(RemoteTerminalWord.self, from: Data(text.utf8)) else { return }
            switch word {
            case .from(let place, let modes, let live):
                // (A number from another machine, and it is added to.)
                guard place >= 0, place <= live, live < 1 << 50 else { return }
                self.live = live
                guard place != have else { return }
                if have != nil { onReset?() }
                have = place
                if !modes.isEmpty { onBytes?(Data(modes.utf8)) }
            case .inUse(let isInUse):
                self.isInUse = isInUse
                onUse?(isInUse)
            case .size(let size): onSize?(size.bounded)
            case .ended(let code):
                hasExited = true
                onExit?(code)
            case .close: break
            }
        }
        end.onEnd = { [weak self] problem in
            guard let self else { return }
            self.end = nil
            if !hasExited { onLost?(problem) }
        }
    }

    /// What the person types or pastes.
    public func type(_ data: Data) { end?.send(data) }
    /// What the terminal itself says to a program that asked it something, in `onBytes`.
    public func answer(_ data: Data) { if isInUse, !isOld { end?.send(data) } }
    public func resize(_ size: RemoteTerminalSize) { end?.say(RemoteTerminalWord.size(size)) }
    /// The terminal is to end there.
    public func close() { end?.say(RemoteTerminalWord.close) }
    /// The page is gone here. The terminal goes on there.
    public func leave() {
        end?.end()
        end = nil
    }
}
