//
//  RemoteScreen.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) A Mac's screen on another of the person's devices, over a stream of its own (RemoteBytes.swift): what the
//  two say about it, how its pictures travel, and how many may be on their way. Nothing here needs a screen, so all of it is tested on Linux
//  too; taking the pictures is `MacScreen`'s, showing them `RemoteScreenSamples`'.
//
//  A picture is H.264. Most say only what changed since the one before, so none may be left out once it is made: when the line is slow, fewer
//  are made (`RemoteScreenPace`), and what is seen is late by one way there and not by a queue.
//

import Foundation

nonisolated public struct RemoteScreenSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int, height: Int
    public init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
    }

    /// It is said by the other side. In pixels.
    public var bounded: RemoteScreenSize { RemoteScreenSize(min(max(width, 160), 5_120), min(max(height, 160), 5_120)) }

    /// As much of `room` as something of this shape can fill, never larger than it is itself. Even numbers: H.264 has no others.
    public func fitted(in room: RemoteScreenSize) -> RemoteScreenSize {
        guard width > 0, height > 0 else { return RemoteScreenSize(2, 2) }
        let scale = min(1, Double(room.width) / Double(width), Double(room.height) / Double(height))
        func even(_ side: Int) -> Int { max(2, Int((Double(side) * scale / 2).rounded()) * 2) }
        return RemoteScreenSize(even(width), even(height))
    }
}

/// What a device wants to see, as `what` of a stream of the kind `.screen`.
nonisolated public struct RemoteScreenOpening: Codable, Equatable, Sendable {
    /// The most pixels it can show.
    public var room: RemoteScreenSize
    /// One of `RemoteDisplay.id`; nil: the main one.
    public var display: Int?
    public init(room: RemoteScreenSize, display: Int? = nil) {
        self.room = room
        self.display = display
    }
}

nonisolated public struct RemoteDisplay: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    /// "Studio Display".
    public var name: String
    /// In points, as its Mac counts them.
    public var size: RemoteScreenSize
    public init(id: Int, name: String, size: RemoteScreenSize) {
        self.id = id
        self.name = name
        self.size = size
    }
}

/// Why there is nothing to see now. The stream stays, and pictures come once there is.
nonisolated public enum RemoteScreenAway: String, Codable, Equatable, Sendable {
    /// Behind the log-in window. Aere can't see that, nor type a password there.
    case locked
    /// macOS hasn't allowed Aere to see the screen. Only somebody at that Mac can.
    case notAllowedThere
    /// No display is connected, or it is switched off.
    case noDisplay
    /// The picture was lost; that Mac tries again.
    case broken

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .broken
    }
}

nonisolated public enum RemoteScreenWord: Codable, Equatable, Sendable {
    /// To that Mac: another size to fill, or another display.
    case room(RemoteScreenSize)
    case show(Int)
    /// To that Mac: what came can't be drawn. A whole picture, please.
    case again
    /// To that Mac: what the device does with its pointer and keys (RemoteHands.swift).
    case hands([RemoteHand])
    /// To the device: which there are, and which one it sees.
    case displays([RemoteDisplay], shown: Int?)
    /// To the device: nothing to see, or (nil) there is again.
    case away(RemoteScreenAway?)
    /// To the device: whether what it does arrives.
    case control(RemoteControlState)
    /// To the device, which asked for it (`RemoteHand.copy`): what was selected, in parts (`RemoteClip`). Nothing: nothing was.
    case copied(String, isLast: Bool)
    /// To the device: somebody at that Mac pressed Stop. It ends the stream.
    case stopped
}

/// One picture.
nonisolated public struct RemotePicture: Equatable, Sendable {
    /// It needs none before it.
    public var isWhole: Bool
    public var size: RemoteScreenSize
    /// H.264's units, without lengths or start codes. A whole one has its two sets of parameters first.
    public var units: [Data]
    public init(isWhole: Bool, size: RemoteScreenSize, units: [Data]) {
        self.isWhole = isWhole
        self.size = size
        self.units = units
    }

    public static let maxBytes = 12 * 1_024 * 1_024
    /// An encoder makes a handful.
    static let maxUnits = 256
    static let headBytes = 9

    /// As it travels: how long the rest is (4 bytes), whole or not (1), width and height (2 each), then each unit behind its length (4).
    public var data: Data {
        let length = units.reduce(0) { $0 + 4 + $1.count }
        var data = Data(capacity: Self.headBytes + length)
        data.append(big: UInt32(length))
        data.append(isWhole ? 1 : 0)
        data.append(big: UInt16(clamping: size.width))
        data.append(big: UInt16(clamping: size.height))
        for unit in units {
            data.append(big: UInt32(unit.count))
            data.append(unit)
        }
        return data
    }

    /// The parameters a decoder needs before anything else; nil where they aren't all there.
    public var parameters: (sequence: Data, picture: Data)? {
        guard let sequence = units.first(where: { Self.kind($0) == 7 }), let picture = units.first(where: { Self.kind($0) == 8 }) else { return nil }
        return (sequence, picture)
    }
    /// The picture itself, each unit behind its length, as Apple's decoder takes it.
    public var slices: Data {
        var data = Data()
        for unit in units where ![7, 8, 9].contains(Self.kind(unit)) {
            data.append(big: UInt32(unit.count))
            data.append(unit)
        }
        return data
    }
    private static func kind(_ unit: Data) -> UInt8 { (unit.first ?? 0) & 31 }

    /// Units behind their lengths, as Apple's encoder gives them. Nil: they aren't.
    public static func units(of data: Data) -> [Data]? {
        var units: [Data] = [], rest = data[...]
        while !rest.isEmpty {
            guard let length = rest.big(UInt32.self).map(Int.init), length > 0, length <= rest.count - 4, units.count < maxUnits else { return nil }
            units.append(Data(rest.dropFirst(4).prefix(length)))
            rest = rest.dropFirst(4 + length)
        }
        return units
    }
}

/// Pictures out of the bytes of a stream, however they were cut on the way.
nonisolated public struct RemotePictureReader {
    private var rest = Data()
    /// What came is no picture: nothing after it can be read.
    public private(set) var isBroken = false
    public init() {}

    public mutating func take(_ data: Data) -> [RemotePicture] {
        guard !isBroken else { return [] }
        rest.append(data)
        var found: [RemotePicture] = []
        while let length = rest.big(UInt32.self).map(Int.init) {
            guard length <= RemotePicture.maxBytes else { return broken(found) }
            let end = RemotePicture.headBytes + length
            guard rest.count >= end else { break }
            let head = rest.prefix(RemotePicture.headBytes)
            guard let width = head.dropFirst(5).big(UInt16.self), let height = head.dropFirst(7).big(UInt16.self),
                  width > 0, height > 0, width <= 5_120, height <= 5_120,
                  let units = RemotePicture.units(of: Data(rest.dropFirst(RemotePicture.headBytes).prefix(length))), !units.isEmpty else { return broken(found) }
            found.append(RemotePicture(isWhole: head.dropFirst(4).first == 1, size: RemoteScreenSize(Int(width), Int(height)), units: units))
            rest = Data(rest.dropFirst(end))
        }
        return found
    }

    private mutating func broken(_ found: [RemotePicture]) -> [RemotePicture] {
        isBroken = true
        rest = Data()
        return found
    }
}

nonisolated private extension Data {
    mutating func append(big number: some FixedWidthInteger) { Swift.withUnsafeBytes(of: number.bigEndian) { append(contentsOf: $0) } }
    /// Its first bytes; nil: too few.
    func big<Number: FixedWidthInteger>(_ type: Number.Type) -> Number? {
        let size = MemoryLayout<Number>.size
        guard count >= size else { return nil }
        return prefix(size).reduce(Number(0)) { $0 << 8 | Number(truncatingIfNeeded: $1) }
    }
}

/// How many pictures may be on their way, and how good they may be. It knows only when each was sent and when it was there.
///
/// Where one had to wait for the one before, the time between the two says what the line carries (`carries`). The quickest answer, without that,
/// is what the way itself takes. So many are under way as fill it, plus one, and each is small enough to be through quickly.
nonisolated public struct RemoteScreenPace: Sendable {
    /// Pictures in a second.
    public static let most = 60.0
    public static let least: Double = 300_000
    /// How long one may take on the line itself. More, and a move of the pointer is seen late.
    static let step: TimeInterval = 0.035
    /// Bits in a second, for the encoder, which shares them out to `most` pictures.
    public private(set) var rate: Double
    public private(set) var bestRate: Double
    private var sent: [(bytes: Int, end: Int, at: TimeInterval)] = []
    private var total = 0
    private var ways: [(at: TimeInterval, took: TimeInterval)] = []
    private var loads: [(at: TimeInterval, bits: Double)] = []
    private var lastTook: TimeInterval?
    private var changedAt: TimeInterval = 0

    public init(pixels: Int) {
        bestRate = Self.best(pixels)
        rate = min(bestRate, 6_000_000)
    }

    /// Text on a Mac's screen looks right from about here on.
    private static func best(_ pixels: Int) -> Double { min(24_000_000, max(3_000_000, Double(pixels) * 5)) }

    /// The pictures have another size now.
    public mutating func fit(pixels: Int) {
        bestRate = Self.best(pixels)
        rate = min(rate, bestRate)
    }

    public var underWay: Int { sent.count }
    /// What the way there and back takes; nil: nothing came back yet.
    public var way: TimeInterval? { ways.map(\.took).min() }
    /// Bits in a second; nil: more than was asked of it. (Not the most of them: after a gap several answers come at once.)
    public var carries: Double? { loads.isEmpty ? nil : loads.map(\.bits).sorted()[loads.count / 2] }

    public var mayGo: Bool {
        guard let way else { return sent.isEmpty }
        let each = max(1 / Self.most, carries.map { rate / Self.most / $0 } ?? 0)
        return sent.count < min(12, 1 + Int((way / each).rounded(.up)))
    }

    public mutating func send(_ bytes: Int, at now: TimeInterval) {
        total += bytes
        sent.append((bytes, total, now))
    }

    /// `underWay`: bytes that aren't there yet. True: `rate` is another.
    public mutating func took(underWay: Int, at now: TimeInterval) -> Bool {
        let before = rate
        while let first = sent.first, first.end <= total - underWay {
            sent.removeFirst()
            learn(first.bytes, sentAt: first.at, now)
        }
        return abs(rate - before) > before * 0.05
    }

    private mutating func learn(_ bytes: Int, sentAt: TimeInterval, _ now: TimeInterval) {
        let bits = Double(bytes) * 8, took = max(0.001, now - sentAt)
        loads.removeAll { now - $0.at > 3 }
        // It lay behind the one before. (A small one says nothing of the line: that its answer came a little late looks the same.)
        if let way, let lastTook, bits >= rate / Self.most / 2, sentAt <= lastTook - way {
            loads.append((now, bits / max(0.000_1, now - lastTook)))
            if loads.count > 31 { loads.removeFirst() }
        }
        lastTook = now
        let old = way
        ways.removeAll { now - $0.at > 10 }
        ways.append((now, max(0.001, took - (carries.map { bits / $0 } ?? 0))))
        if ways.count > 600 { ways.removeFirst() }

        if let carries, rate > carries * Self.step * Self.most {
            rate = max(Self.least, carries * Self.step * Self.most)
            changedAt = now
        } else if now - changedAt > max(0.2, took * 2) {
            // Not at every picture: what is under way was made at the rate before.
            if carries == nil, let old, took > old + 0.15 {
                rate = max(Self.least, rate * 0.7)
            } else if took < (old ?? 0) + 0.1, rate < bestRate {
                rate = min(bestRate, carries.map { min(rate * 1.15, $0 * Self.step * Self.most) } ?? rate * 1.15)
            } else { return }
            changedAt = now
        }
    }
}

/// (On the device) A Mac's screen as its page needs it.
@MainActor
public final class RemoteScreenReader {
    public var onPicture: ((RemotePicture) -> Void)?
    public var onDisplays: (([RemoteDisplay], Int?) -> Void)?
    public var onAway: ((RemoteScreenAway?) -> Void)?
    public var onControl: ((RemoteControlState) -> Void)?
    /// What was copied there, or nil. Only what this device asked for: no Mac writes on its clipboard by itself.
    public var onCopied: ((String?) -> Void)?
    private var clip = RemoteClip()
    /// Until when that Mac may answer: later it is an answer to nothing, over what the person copied here since.
    private var copyEnds: Date?
    public static let copyPatience: TimeInterval = 4
    /// Its pointer and keys there.
    public private(set) lazy var hands = RemoteHands { [weak self] in self?.end?.say(RemoteScreenWord.hands($0)) }
    /// The stream is over. `isStopped`: by somebody at that Mac.
    public var onLost: ((RemoteBytesProblem?, _ isStopped: Bool) -> Void)?
    private var end: RemoteBytesEnd?
    private var pictures = RemotePictureReader()
    /// Nothing can be drawn until a whole one comes.
    private var needsWhole = true
    private var askedAt: Date?, isAsking = false
    /// How often it may ask for one: each is many times larger than the others.
    private let patience: TimeInterval

    public init(patience: TimeInterval = 1) { self.patience = patience }
    public var isOn: Bool { end?.isOver == false }

    public func take(up end: RemoteBytesEnd) {
        self.end?.end()
        self.end = end
        pictures = RemotePictureReader()
        needsWhole = true
        askedAt = nil
        forget()
        end.onTook = { [weak self] in self?.hands.took() }
        end.onBytes = { [weak self] data, through in
            defer { through() }
            guard let self else { return }
            for picture in pictures.take(data) {
                if picture.isWhole { needsWhole = false }
                // (One got lost there, or this device threw it away.)
                if needsWhole { askForWhole() } else { onPicture?(picture) }
            }
            if pictures.isBroken { lost(.refused) }
        }
        end.onWord = { [weak self] text in
            guard let self, let word = RemoteWire.read(RemoteScreenWord.self, from: Data(text.utf8)) else { return }
            switch word {
            case .displays(let list, let shown):
                var known: Set<Int> = []
                onDisplays?(list.prefix(16).filter { known.insert($0.id).inserted }, shown)
            case .away(let why): onAway?(why)
            case .control(let state): onControl?(state)
            case .copied(let part, let isLast):
                guard let copyEnds, Date() < copyEnds else { return }
                let text = clip.take(part, isLast: isLast)
                // (A slow line: each part has its own time.)
                guard isLast else { return self.copyEnds = Date().addingTimeInterval(Self.copyPatience) }
                self.copyEnds = nil
                onCopied?(text)
            case .stopped: lost(nil, isStopped: true)
            case .room, .show, .again, .hands: break
            }
        }
        end.onEnd = { [weak self] problem in
            self?.end = nil
            self?.onLost?(problem, false)
        }
    }

    private func lost(_ problem: RemoteBytesProblem?, isStopped: Bool = false) {
        leave()
        onLost?(problem, isStopped)
    }

    public func fit(_ room: RemoteScreenSize) { end?.say(RemoteScreenWord.room(room)) }
    public func show(_ display: Int) { end?.say(RemoteScreenWord.show(display)) }
    /// What came couldn't be drawn.
    public func again() {
        needsWhole = true
        askForWhole()
    }

    /// Now, or as soon as it may.
    private func askForWhole() {
        guard !isAsking else { return }
        let wait = askedAt.map { patience - Date().timeIntervalSince($0) } ?? 0
        guard wait > 0 else {
            askedAt = Date()
            end?.say(RemoteScreenWord.again)
            return
        }
        isAsking = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self else { return }
            isAsking = false
            if needsWhole { askForWhole() }
        }
    }
    public func leave() {
        end?.end()
        end = nil
        forget()
    }

    private func forget() {
        hands.startOver()
        (clip, copyEnds) = (RemoteClip(), nil)
    }

    public func does(_ hand: RemoteHand) {
        if hand == .copy { (clip, copyEnds) = (RemoteClip(), Date().addingTimeInterval(Self.copyPatience)) }
        hands.does(hand)
    }
}
