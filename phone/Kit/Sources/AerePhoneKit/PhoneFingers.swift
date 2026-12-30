//
//  PhoneFingers.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-29) What fingers and keys on the phone mean on the Mac whose screen it shows (`RemoteHand`). A finger is where
//  it touches, as on an iPhone, and never a pointer that has to be pushed there:
//
//    a tap            a click there; two are a double click
//    a drag           what is under it scrolls, and rolls on
//    hold, then drag  a drag, with the button down
//    hold, or two     the other button's click
//    fingers
//    the pad          as a Mac's trackpad: the pointer goes on from where it is
//    the row's keys   ⌃ ⌥ ⌘ are held for what comes next, and only for that
//    a real keyboard  its keys, by where they are: that Mac says what they write
//
//  Seeing the fingers is the app's (ScreenFingers.swift). Nothing here needs a phone, so it is tested on Linux.
//

import AereAgentKit
import Foundation
import Observation

/// Keys by their number on a Mac.
nonisolated public enum MacKey: Int, Sendable {
    case `return` = 36, tab = 48, delete = 51, escape = 53, left = 123, right = 124, down = 125, up = 126
}

@MainActor @Observable
public final class PhoneFingers {
    /// The phone's keyboard is wanted.
    public var isWriting = false
    /// A Mac's whole keyboard is on the page: the phone's isn't needed.
    public var hasMacKeys = false
    /// Those drawn on the phone, held for what comes next.
    private let modifiers = PhoneModifiers()
    public var held: RemoteModifiers { modifiers.held }
    @ObservationIgnored private let send: (RemoteHand) -> Void
    /// What the phone's keyboard writes in.
    @ObservationIgnored public private(set) var typing = PhoneTyping()
    @ObservationIgnored private var isTyping = false
    /// It is another text now.
    @ObservationIgnored public var onForget: (() -> Void)?
    @ObservationIgnored private var idle: Task<Void, Never>?
    /// So long after the last letter it is forgotten: it may have been a password.
    @ObservationIgnored var rests = Duration.seconds(30)
    /// Down on a real keyboard, by its own numbers.
    @ObservationIgnored private var keys: Set<Int> = []
    @ObservationIgnored private var modifierKeys: Set<Int> = []
    @ObservationIgnored private var hasCaps = false
    @ObservationIgnored private var repeating: Task<Void, Never>?
    @ObservationIgnored var first = Duration.milliseconds(420)
    @ObservationIgnored var next = Duration.milliseconds(55)
    /// What that Mac was told is held.
    @ObservationIgnored private var told: RemoteModifiers = []
    @ObservationIgnored private var lastTap: (at: Date, finger: CGPoint, place: RemotePoint, count: Int)?
    /// Where the pointer is, as far as this device knows.
    @ObservationIgnored public private(set) var pointer = RemotePoint(0.5, 0.5)
    /// Less than a point, not scrolled yet.
    @ObservationIgnored private var rest = (x: 0.0, y: 0.0)
    /// The button is down there.
    @ObservationIgnored private var dragged: RemotePoint?

    init(say: @escaping (RemoteHand) -> Void) { send = say }

    /// Whatever isn't more of the same writing may have put that Mac's cursor somewhere else.
    private func say(_ hand: RemoteHand) {
        if !isTyping { forget() }
        send(hand)
    }

    private func forget() {
        idle?.cancel()
        guard !typing.isEmpty else { return }
        typing.forget()
        onForget?()
    }

    private func move(_ place: RemotePoint) {
        pointer = place
        say(.move(place))
    }

    // MARK: Fingers

    /// `finger`: where it was on the phone, in points. Two taps are never at quite the same place.
    public func tap(_ place: RemotePoint, finger: CGPoint, at now: Date = .now) {
        var place = place, count = 1
        if let last = lastTap, now.timeIntervalSince(last.at) < 0.4, hypot(finger.x - last.finger.x, finger.y - last.finger.y) < 26 {
            count = last.count % 3 + 1
            place = last.place
        }
        lastTap = (now, finger, place, count)
        click(.left, place, count)
    }

    public func tapWithTwo(_ place: RemotePoint) { click(.right, place, 1) }

    private func click(_ button: RemoteButton, _ place: RemotePoint, _ count: Int) {
        with(held) {
            move(place)
            say(.button(button, isDown: true, count: count, at: place))
            say(.button(button, isDown: false, count: count, at: place))
        }
    }

    /// What is under it scrolls from now on.
    public func scrolls(at place: RemotePoint) {
        rest = (0, 0)
        move(place)
    }
    /// By that much, in points of the display. (An event of macOS has whole ones.)
    public func scroll(x: Double, y: Double) {
        rest = (rest.x + x, rest.y + y)
        let whole = (x: rest.x.rounded(.towardZero), y: rest.y.rounded(.towardZero))
        guard whole.x != 0 || whole.y != 0 else { return }
        rest = (rest.x - whole.x, rest.y - whole.y)
        say(.scroll(x: whole.x, y: whole.y))
    }

    /// On the pad: from where the pointer is, further the faster the finger is. `speed`: in points of the phone, in a second.
    public func push(x: Double, y: Double, speed: Double, on display: RemoteScreenSize, holds: Bool = false) {
        // (Two taps with a way between them are two clicks.)
        lastTap = nil
        let gain = 1.1 + min(max(speed, 0) / 420, 2.6)
        func along(_ now: Double, _ by: Double, _ size: Int) -> Double { min(max(now + by * gain / Double(max(size, 1)), 0), 1) }
        let place = RemotePoint(along(pointer.x, x, display.width), along(pointer.y, y, display.height))
        if holds { drag(from: pointer, to: place) } else { move(place) }
    }

    /// A held finger moves: the first time it takes hold of what is there.
    public func drag(from start: RemotePoint, to place: RemotePoint) {
        if dragged == nil {
            tell(held.union(pressed))
            move(start)
            say(.button(.left, isDown: true, count: 1, at: start))
        }
        dragged = place
        move(place)
    }

    /// The held finger is gone. It didn't move: the other button's click.
    public func letGo(_ place: RemotePoint) {
        guard dragged != nil else { return click(.right, place, 1) }
        drop()
    }

    /// Something came between: what was dragged is let go, and nothing else happens.
    public func drop() {
        guard let dragged else { return }
        say(.button(.left, isDown: false, count: 1, at: dragged))
        self.dragged = nil
        modifiers.wereUsed()
        tell(pressed)
    }

    // MARK: The two clipboards

    /// False: there is nothing in it, or far too much.
    public func paste(_ text: String) -> Bool {
        guard let parts = RemoteClip.parts(text) else { return false }
        for (index, part) in parts.enumerated() { say(.paste(part, isLast: index == parts.count - 1, yields: false)) }
        return true
    }

    public func copy() { say(.copy) }

    // MARK: Keys

    /// One of the row's: held, or not any more.
    public func hold(_ modifier: RemoteModifiers) { modifiers.tap(modifier) }

    /// Under a finger it is held as long as that is there. That Mac hears of it with the first thing it is for.
    public func down(_ modifier: RemoteModifiers, by finger: AnyHashable) { modifiers.down(modifier, by: finger) }
    public func up(_ finger: AnyHashable, isCancelled: Bool = false) {
        modifiers.up(finger, isCancelled: isCancelled)
        // (With the button down it stays for the whole drag.)
        if dragged == nil { tell(pressed) }
    }
    /// The keys they are on went away.
    public func forgetHeld() {
        modifiers.reset()
        if dragged == nil { tell(pressed) }
    }

    /// `more`: what was held as it was pressed, for a key that goes on by itself.
    public func press(_ key: MacKey, with more: RemoteModifiers? = nil) {
        with(more ?? held) { [true, false].forEach { say(.key(key.rawValue, isDown: $0)) } }
    }

    /// From the phone's own keyboard, or by voice.
    public func type(_ text: String, with more: RemoteModifiers? = nil) {
        let more = more ?? held
        switch text {
        case "": return
        case "\n": return press(.return, with: more)
        case "\t": return press(.tab, with: more)
        default: break
        }
        if !more.isEmpty, text.count == 1 {
            with(more) { say(.letter(text)) }
        } else {
            RemoteHand.texts(text).forEach(say)
            modifiers.wereUsed()
        }
    }

    /// The phone's keyboard puts this in the place of that much of what it wrote (`PhoneTyping`).
    public func write(_ text: String, in range: Range<Int>) {
        // (With ⌘ it is no writing.)
        guard held.isEmpty, text != "\n", text != "\t" else { return text.isEmpty ? press(.delete) : type(text) }
        let number = typing.number, (deletes, letters) = typing.change(range, to: text)
        isTyping = true
        defer { isTyping = false }
        for _ in 0..<deletes { press(.delete) }
        type(letters)
        if typing.number != number { onForget?() }
        idle?.cancel()
        idle = Task { [weak self, rests] in
            try? await Task.sleep(for: rests)
            if !Task.isCancelled { self?.forget() }
        }
    }

    /// A key of a real keyboard, by the number that every keyboard has for it (USB HID). False: that Mac has none like it.
    @discardableResult
    public func key(_ usage: Int, isDown: Bool, hasCaps: Bool = false) -> Bool {
        self.hasCaps = hasCaps
        if Self.modifiers[usage] != nil || usage == Self.capsLock {
            if usage != Self.capsLock { if isDown { modifierKeys.insert(usage) } else { modifierKeys.remove(usage) } }
            tell(pressed)
            return true
        }
        guard let key = Self.macKeys[usage] else { return false }
        repeating?.cancel()
        if isDown {
            tell(pressed.union(held))
            say(.key(key, isDown: true))
            modifiers.wereUsed()
            // iOS doesn't always say when a key is let go while ⌘ is held.
            if told.contains(.command) {
                say(.key(key, isDown: false))
                tell(pressed)
            } else {
                keys.insert(usage)
                goOn(key)
            }
        } else if keys.remove(usage) != nil {
            say(.key(key, isDown: false))
            tell(pressed)
        }
        return true
    }

    /// A real keyboard on a phone says only once that a key is down; a Mac hears it again and again.
    private func goOn(_ key: Int) {
        repeating = Task { [weak self, first, next] in
            try? await Task.sleep(for: first)
            while !Task.isCancelled, let self {
                say(.key(key, isDown: true))
                try? await Task.sleep(for: next)
            }
        }
    }

    /// The keyboard is somebody else's now, or nobody looks any more.
    public func letGoOfAll() {
        repeating?.cancel()
        forget()
        drop()
        for usage in keys.sorted() { if let key = Self.macKeys[usage] { say(.key(key, isDown: false)) } }
        (keys, modifierKeys, hasCaps, lastTap) = ([], [], false, nil)
        modifiers.reset()
        tell([])
    }

    /// The stream is another one: that Mac let go of everything by itself.
    func startOver() {
        repeating?.cancel()
        (keys, modifierKeys, told, hasCaps, lastTap, dragged) = ([], [], [], false, nil, nil)
        forget()
        modifiers.reset()
    }

    /// Down on the real keyboard, or still under a finger.
    private var pressed: RemoteModifiers { modifierKeys.reduce(into: modifiers.stays.union(hasCaps ? .capsLock : [])) { $0.formUnion(Self.modifiers[$1] ?? []) } }

    private func with(_ more: RemoteModifiers, _ act: () -> Void) {
        tell(pressed.union(more))
        act()
        modifiers.wereUsed()
        tell(pressed)
    }

    private func tell(_ now: RemoteModifiers) {
        guard now != told else { return }
        told = now
        say(.modifiers(now))
    }

    private static let capsLock = 0x39
    private static let modifiers: [Int: RemoteModifiers] = [0xE0: .control, 0xE1: .shift, 0xE2: .option, 0xE3: .command, 0xE4: .control, 0xE5: .shift, 0xE6: .option, 0xE7: .command]
    /// USB's numbers in order, and a Mac's for each.
    private static let macKeys: [Int: Int] = {
        let rows: [(Int, [Int])] = [
            // a to z
            (0x04, [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]),
            // 1 to 0
            (0x1E, [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]),
            // return, escape, delete, tab, space, - = [ ] \ and its other place, ; ' ` , . /
            (0x28, [36, 53, 51, 48, 49, 27, 24, 33, 30, 42, 42, 41, 39, 50, 43, 47, 44]),
            // F1 to F15
            (0x3A, [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113]),
            // help, home, page up, forward delete, end, page down, right, left, down, up
            (0x49, [114, 115, 116, 117, 119, 121, 124, 123, 125, 126]),
            // the number pad: clear / * - + enter, 1 to 9, 0 and the point, and the key beside the left shift
            (0x53, [71, 75, 67, 78, 69, 76, 83, 84, 85, 86, 87, 88, 89, 91, 92, 82, 65, 10]),
            (0x67, [81]),
        ]
        return Dictionary(uniqueKeysWithValues: rows.flatMap { first, keys in keys.enumerated().map { (first + $0.offset, $0.element) } })
    }()
}
