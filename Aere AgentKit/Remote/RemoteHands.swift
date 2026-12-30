//
//  RemoteHands.swift
//  AereAgentKit
//
//  (Screen and terminal, 2026-12-29) A pointer and keys on another Mac's screen, from the device that looks at it: words on the stream its
//  pictures come on (RemoteScreen.swift). They need a yes of their own there (`RemoteScreenGrant.control`), asked for at every one of them.
//
//    `RemoteHands` (on the device) sends them, never more than the line takes: on a slow one the pointer jumps, and nothing comes late.
//    `RemoteHandsRule` (on that Mac) makes what they mean of them, knows what is held down, and lets go of it when the device is gone.
//
//  Nothing here needs a screen, so all of it is tested on Linux too. Doing it is `ScreenHands`'.
//

import Foundation

/// A place on the display it sees, from 0, 0 at the top left to 1, 1.
nonisolated public struct RemotePoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double, y: Double
    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

nonisolated public enum RemoteButton: String, Codable, Equatable, Hashable, CaseIterable, Sendable { case left, right, middle }

nonisolated public struct RemoteModifiers: OptionSet, Codable, Equatable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = Self(rawValue: 1), control = Self(rawValue: 2), option = Self(rawValue: 4), command = Self(rawValue: 8), capsLock = Self(rawValue: 16), function = Self(rawValue: 32)
    public static let all: Self = [.shift, .control, .option, .command, .capsLock, .function]
}

nonisolated public enum RemoteHand: Codable, Equatable, Sendable {
    case move(RemotePoint)
    /// `count`: 2 for the second press of a double click.
    case button(RemoteButton, isDown: Bool, count: Int, at: RemotePoint)
    /// In points; up and left are more than 0, as an event of macOS has it.
    case scroll(x: Double, y: Double)
    /// A key of a Mac's keyboard by its number, whatever is printed on it there.
    case key(Int, isDown: Bool)
    /// What is held from now on.
    case modifiers(RemoteModifiers)
    /// Written: by a phone's keyboard, by voice. It has no keys.
    case text(String)
    /// The key that writes this on that Mac's keyboard, once, with what is held: ⌘ and "c".
    case letter(String)
    /// Copy what is selected there, and send it here (`RemoteScreenWord.copied`).
    case copy
    /// What this device's clipboard has, for that Mac's, and pasted there. In parts (`RemoteClip`). `yields`: unless something was copied
    /// there since the device came, which is newer.
    case paste(String, isLast: Bool, yields: Bool)

    public static let maxText = 2_000
    /// As much of a text as a word is sure to take, as it travels (`weight`).
    static let part = 4_000

    /// How much of a word it takes: some letters are written out there.
    static func weight(_ letter: Unicode.Scalar) -> Int { letter.value < 0x20 || letter == "\"" || letter == "\\" ? 6 : UTF8.width(letter) }
    var weight: Int { switch self { case .text(let text), .paste(let text, _, _): text.unicodeScalars.reduce(0) { $0 + Self.weight($1) }; default: 0 } }

    /// A text in as many hands as it takes. No letter is cut in two.
    public static func texts(_ text: String) -> [RemoteHand] {
        var parts: [RemoteHand] = [], part = "", letters = 0, weight = 0
        for letter in text {
            let more = letter.unicodeScalars.reduce(0) { $0 + Self.weight($1) }
            // (A letter with a thousand accents is none.)
            guard more <= Self.part else { continue }
            if letters == maxText || weight + more > Self.part {
                parts.append(.text(part))
                (part, letters, weight) = ("", 0, 0)
            }
            part.append(letter)
            (letters, weight) = (letters + 1, weight + more)
        }
        return part.isEmpty ? parts : parts + [.text(part)]
    }
}

/// (On that Mac) Nobody's hands are as fast as a program.
nonisolated public struct RemoteHandsBudget: Sendable {
    public static let most = 600.0, inASecond = 300.0
    private var left = Self.most, at: TimeInterval?

    public init() {}

    /// False: far too much.
    public mutating func takes(_ hand: RemoteHand, at now: TimeInterval) -> Bool {
        left = min(Self.most, left + max(0, now - (at ?? now)) * Self.inASecond)
        at = now
        // (What is written takes a key for every few letters; a clipboard is only put down.)
        let cost = if case .paste = hand { 4.0 } else { 1 + Double(hand.weight) / 40 }
        guard left >= cost else { return false }
        left -= cost
        return true
    }
}

/// Text from one clipboard to the other, only when the person says so. Longer than a word takes: in parts.
nonisolated public struct RemoteClip: Sendable {
    /// Letters of UTF-8. A clipboard may have a whole book.
    public static let most = 200_000
    private var text = "", isTooLong = false

    public init() {}

    /// Nil: there is nothing, or too much of it.
    public static func parts(_ text: String) -> [String]? {
        guard !text.isEmpty, text.utf8.count <= most else { return nil }
        var parts: [String] = [], now = "", bytes = 0
        for one in text.unicodeScalars {
            let size = RemoteHand.weight(one)
            if bytes + size > RemoteHand.part {
                parts.append(now)
                (now, bytes) = ("", 0)
            }
            now.unicodeScalars.append(one)
            bytes += size
        }
        return parts + [now]
    }

    /// All of it, once its last part is here.
    public mutating func take(_ part: String, isLast: Bool) -> String? {
        if isTooLong || text.utf8.count + part.utf8.count > Self.most { (text, isTooLong) = ("", true) } else { text += part }
        guard isLast else { return nil }
        defer { (text, isTooLong) = ("", false) }
        return text.isEmpty ? nil : text
    }
}

/// Whether what this device does with the pointer and keys arrives there.
nonisolated public enum RemoteControlState: String, Codable, Equatable, Sendable {
    /// It only looks.
    case off
    case on
    /// macOS hasn't allowed Aere to press for somebody. Only a person at that Mac can.
    case notAllowedThere

    public init(from decoder: any Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .off }
}

/// (On the device) What it does, on its way there. While one word is under way, the moves that follow become one.
@MainActor
public final class RemoteHands {
    /// Words under way at a time.
    private static let most = 3
    private let say: ([RemoteHand]) -> Void
    private var waiting: [RemoteHand] = []
    private var underWay = 0

    public init(say: @escaping ([RemoteHand]) -> Void) { self.say = say }

    public func does(_ hand: RemoteHand) {
        switch (waiting.last, hand) {
        case (.move?, .move): waiting[waiting.count - 1] = hand
        case (.scroll(let x, let y)?, .scroll(let moreX, let moreY)): waiting[waiting.count - 1] = .scroll(x: x + moreX, y: y + moreY)
        case (.modifiers?, .modifiers): waiting[waiting.count - 1] = hand
        default: waiting.append(hand)
        }
        go()
    }

    /// One word is through there.
    public func took() {
        underWay = max(0, underWay - 1)
        go()
    }

    /// The stream is another one, or none: what was on its way is nobody's.
    public func startOver() {
        waiting = []
        underWay = 0
    }

    private func go() {
        while underWay < Self.most, !waiting.isEmpty {
            // (A long text goes by itself: a word has a limit.)
            var part: [RemoteHand] = [], bytes = 0
            while let next = waiting.first, part.count < 64 {
                let size = next.weight
                guard part.isEmpty || bytes + size < 6_000 else { break }
                bytes += size
                part.append(waiting.removeFirst())
            }
            underWay += 1
            say(part)
        }
    }
}

/// (On that Mac) What is to be done, in points of the display from its top left.
nonisolated public enum RemoteHandAct: Equatable, Sendable {
    /// `held`: it drags.
    case move(RemotePoint, held: RemoteButton?)
    case button(RemoteButton, isDown: Bool, count: Int, at: RemotePoint)
    case scroll(x: Int, y: Int)
    case key(Int, isDown: Bool)
    case modifiers(RemoteModifiers)
    case text(String)
    case letter(String)
    case copy
    case paste(String, yields: Bool)
}

/// (On that Mac) What a device holds down there now.
nonisolated public struct RemoteHandsHeld: Codable, Equatable, Sendable {
    public var buttons: [RemoteButton] = [], modifiers: RemoteModifiers = []
    public var isEmpty: Bool { buttons.isEmpty && modifiers.isEmpty }
    public init(buttons: [RemoteButton] = [], modifiers: RemoteModifiers = []) { (self.buttons, self.modifiers) = (buttons, modifiers) }
}

/// (On that Mac) The other side may say anything: numbers that are none, a button that is let go twice, a key that stays down for ever.
nonisolated public struct RemoteHandsRule: Sendable {
    public private(set) var modifiers: RemoteModifiers = []
    private var buttons: [RemoteButton] = [], keys: [Int] = []
    private var place = RemotePoint(0, 0)
    private var clip = RemoteClip()

    public init() {}

    /// What stays down on that Mac when nobody lets go of it.
    public var held: RemoteHandsHeld { RemoteHandsHeld(buttons: buttons, modifiers: modifiers) }
    public var holdsSomething: Bool { !buttons.isEmpty || !keys.isEmpty || !modifiers.isEmpty }

    /// `size`: the display's, in points.
    public mutating func heed(_ hand: RemoteHand, on size: RemoteScreenSize) -> [RemoteHandAct] {
        switch hand {
        case .move(let point):
            guard let to = Self.place(point, size) else { return [] }
            place = to
            return [.move(to, held: buttons.first)]
        case .button(let button, let isDown, let count, let point):
            guard let to = Self.place(point, size), buttons.contains(button) != isDown else { return [] }
            place = to
            if isDown { buttons.append(button) } else { buttons.removeAll { $0 == button } }
            return [.button(button, isDown: isDown, count: min(max(count, 1), 3), at: to)]
        case .scroll(let x, let y):
            guard x.isFinite, y.isFinite else { return [] }
            func bounded(_ way: Double) -> Int { Int(min(max(way, -4_000), 4_000).rounded()) }
            let (x, y) = (bounded(x), bounded(y))
            return x == 0 && y == 0 ? [] : [.scroll(x: x, y: y)]
        case .key(let key, let isDown):
            guard (0..<128).contains(key) else { return [] }
            // Down again while it is held is what a keyboard does by itself.
            if isDown { if !keys.contains(key) { keys.append(key) } } else {
                guard keys.contains(key) else { return [] }
                keys.removeAll { $0 == key }
            }
            return [.key(key, isDown: isDown)]
        case .modifiers(let new):
            let new = new.intersection(.all)
            guard new != modifiers else { return [] }
            modifiers = new
            return [.modifiers(new)]
        case .text(let text):
            let kept = String(text.prefix(RemoteHand.maxText)).replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
            guard !kept.isEmpty else { return [] }
            return [.text(String(String.UnicodeScalarView(kept)))]
        case .letter(let letter):
            guard letter.count == 1, letter.utf8.count <= 16, letter.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }) else { return [] }
            return [.letter(letter)]
        case .copy: return [.copy]
        case .paste(let part, let isLast, let yields): return clip.take(part, isLast: isLast).map { [.paste($0, yields: yields)] } ?? []
        }
    }

    /// The device is gone, or may not any more: nothing stays held down.
    public mutating func letGo() -> [RemoteHandAct] {
        var acts: [RemoteHandAct] = buttons.map { .button($0, isDown: false, count: 1, at: place) } + keys.map { .key($0, isDown: false) }
        if !modifiers.isEmpty { acts.append(.modifiers([])) }
        (buttons, keys, modifiers, clip) = ([], [], [], RemoteClip())
        return acts
    }

    private static func place(_ point: RemotePoint, _ size: RemoteScreenSize) -> RemotePoint? {
        guard point.x.isFinite, point.y.isFinite, size.width > 0, size.height > 0 else { return nil }
        // (The last point there is, not the first beside it.)
        return RemotePoint(min(max(point.x, 0), 1) * Double(size.width - 1), min(max(point.y, 0), 1) * Double(size.height - 1))
    }
}
