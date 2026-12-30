//
//  ScreenHands.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) The pointer and keys of a device that may use this Mac's screen (`RemoteScreenGrant.control`): what
//  `RemoteHandsRule` made of its words, as events of macOS. Each `ScreenShare` has its own, and lets go of everything when it ends.
//
//  Each event carries `mark`. A question about the devices themselves (who may come in, and what each may) takes no press that has it: a
//  device can't give itself more than the person here gave it.
//

import AereAgentKit
import AppKit
import Carbon.HIToolbox
import CoreGraphics

@MainActor
final class ScreenHands {
    /// "AereHand".
    nonisolated static let mark: Int64 = 0x4165_7265_4861_6E64

    /// macOS lets Aere press for somebody (Privacy & Security, Accessibility).
    static var isAllowed: Bool {
        if let system = MacScreen.systemForTests { return system.presses }
        // (Looked up at every word: macOS is asked once a second.)
        let now = ProcessInfo.processInfo.systemUptime
        if let known, now - known.at < 1 { return known.isAllowed }
        // (Not `CGPreflightPostEventAccess`: it keeps the answer Aere started with, whatever the person changes in System Settings meanwhile.)
        let isAllowed = AXIsProcessTrusted()
        let isNew = isAllowed && known?.isAllowed == false
        known = (now, isAllowed)
        if isNew { letGoOfLeftovers() }
        return isAllowed
    }
    private static var known: (at: TimeInterval, isAllowed: Bool)?
    /// macOS asks the person at this Mac, once while Aere runs: right after they allowed it, not when the device comes.
    /// (`CGRequestPostEventAccess` asks too, but leaves Aere out of what System Settings offers. After this it stands there, on macOS 27.3 behind the +.)
    private static var hasAsked = false
    static func askSystem() {
        guard !AereLaunchOptions.current.isXCTestHost, !isAllowed, !hasAsked else { return }
        hasAsked = true
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Whether a question about the devices themselves may be answered now. Not for a moment after a device did something here, whatever presses
    /// then: a script it started, VoiceOver, or the person's own click on what it moved the pointer to. While a device may use this screen, only this
    /// Mac's own mouse and keys count, not a press that a program makes.
    static var isPersonHere: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAct >= 2, !isFromAfar(NSApp.currentEvent) else { return false }
        guard MacScreen.shared.isUsed else { return true }
        guard let event = NSApp.currentEvent, now - event.timestamp < 1 else { return false }
        return [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp].contains(event.type)
    }
    private static var lastAct: TimeInterval = -10
    static func forgetForTests() { lastAct = -10 }
    static func crashForTests() { down = [:] }
    static func isFromAfar(_ event: NSEvent?) -> Bool { event?.cgEvent?.getIntegerValueField(.eventSourceUserData) == mark }

    /// (Tests) What would be done, instead of doing it.
    static var onAct: ((RemoteHandAct) -> Void)?

    // MARK: The person here goes first

    private static var personAt: TimeInterval = -10
    private static var watching: [Any] = []

    /// While a device may use this screen: for a second after the person here moves the pointer, or presses, nothing else does. So they always
    /// get to Stop.
    static func watchPerson(_ isOn: Bool) {
        guard isOn == watching.isEmpty else { return }
        guard isOn else {
            watching.forEach(NSEvent.removeMonitor)
            watching = []
            return
        }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel]
        func see(_ event: NSEvent) {
            guard !isFromAfar(event) else { return }
            // (A mouse on an uneven table isn't the person.)
            if event.type == .mouseMoved, abs(event.deltaX) + abs(event.deltaY) < 3 { return }
            personAt = ProcessInfo.processInfo.systemUptime
        }
        watching = [NSEvent.addGlobalMonitorForEvents(matching: kinds) { event in MainActor.assumeIsolated { see(event) } },
                    NSEvent.addLocalMonitorForEvents(matching: kinds) { event in
                        MainActor.assumeIsolated { see(event) }
                        return event
                    }].compactMap { $0 }
    }

    // MARK: What a device does

    private var rule = RemoteHandsRule(), budget = RemoteHandsBudget()
    private var display: CGDirectDisplayID?
    private let source: CGEventSource? = {
        // (A state of its own: what the person here holds down isn't held for the device, nor the other way round.)
        let source = CGEventSource(stateID: .privateState)
        source?.userData = mark
        return source
    }()

    /// What it asked to copy. Nil: nothing was selected.
    var onCopied: ((String?) -> Void)?
    private var copying: Task<Void, Never>?
    /// What was on the clipboard when it came, or what it put there itself.
    private var board = NSPasteboard.general.changeCount

    /// `display`: the one it sees.
    func heed(_ hands: [RemoteHand], on display: CGDirectDisplayID) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - Self.personAt >= 1 else { return letGo() }
        // What was pressed on another display is let go there.
        if display != self.display { letGo() }
        self.display = display
        let size = CGDisplayBounds(display).size
        for hand in hands {
            // (Faster than any hand: this Mac's own work goes on.)
            guard budget.takes(hand, at: now) else { return letGo() }
            Self.lastAct = now
            rule.heed(hand, on: RemoteScreenSize(Int(size.width), Int(size.height))).forEach(act)
        }
        note()
    }

    func letGo() {
        copying?.cancel()
        copying = nil
        rule.letGo().forEach(act)
        note()
    }

    // MARK: After a crash

    /// Which buttons are down for the devices, and the four keys that go with others: an Aere that crashes can't let go of them, and macOS doesn't.
    private static let heldKey = "aere.screen.held"
    private static var down: [ObjectIdentifier: RemoteHandsHeld] = [:]
    private func note() {
        let id = ObjectIdentifier(self), now = rule.held
        guard now != Self.down[id] ?? RemoteHandsHeld() else { return }
        Self.down[id] = now.isEmpty ? nil : now
        // (Without macOS' yes nothing was let go: it stays noted until there is one.)
        guard Self.isAllowed else { return }
        let defaults = AereSettings.shared.defaults, all = Self.down.values
        guard !all.isEmpty else { return defaults.removeObject(forKey: Self.heldKey) }
        let held = RemoteHandsHeld(buttons: RemoteButton.allCases.filter { button in all.contains { $0.buttons.contains(button) } }, modifiers: all.reduce(into: []) { $0.formUnion($1.modifiers) })
        defaults.set(try? JSONEncoder().encode(held), forKey: Self.heldKey)
    }

    /// When Aere starts, or macOS allows it again: what was still held down is let go.
    static func letGoOfLeftovers() {
        let defaults = AereSettings.shared.defaults
        guard let data = defaults.data(forKey: heldKey), isAllowed, down.isEmpty else { return }
        defaults.removeObject(forKey: heldKey)
        guard let held = try? JSONDecoder().decode(RemoteHandsHeld.self, from: data) else { return }
        let hands = ScreenHands(), at = CGEvent(source: nil)?.location ?? .zero
        for button in held.buttons { hands.act(.button(button, isDown: false, count: 1, at: RemotePoint(at.x, at.y))) }
        hands.held = held.modifiers
        if !held.modifiers.isEmpty { hands.act(.modifiers([])) }
    }

    // MARK: As macOS has them

    private func act(_ act: RemoteHandAct) {
        if let onAct = Self.onAct { return onAct(act) }
        switch act {
        case .move(let point, let held):
            let kind: CGEventType = switch held { case nil: .mouseMoved; case .left: .leftMouseDragged; case .right: .rightMouseDragged; case .middle: .otherMouseDragged }
            post(CGEvent(mouseEventSource: source, mouseType: kind, mouseCursorPosition: place(point), mouseButton: Self.button(held ?? .left)))
        case .button(let button, let isDown, let count, let point):
            let kind: CGEventType = switch button {
            case .left: isDown ? .leftMouseDown : .leftMouseUp
            case .right: isDown ? .rightMouseDown : .rightMouseUp
            case .middle: isDown ? .otherMouseDown : .otherMouseUp
            }
            let event = CGEvent(mouseEventSource: source, mouseType: kind, mouseCursorPosition: place(point), mouseButton: Self.button(button))
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            if isDown { ScreenShareMarks.shared.makeWay(at: place(point)) }
            post(event)
        case .scroll(let x, let y):
            post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0))
        case .key(let key, let isDown): press(CGKeyCode(key), isDown)
        case .modifiers(let now): hold(now)
        case .text(let text): write(text)
        case .letter(let letter):
            // (No key writes it here: then it is only written.)
            guard let (key, needsShift) = Self.key(for: letter) else { return write(letter) }
            for isDown in [true, false] { press(key, isDown, needsShift ? .maskShift : []) }
        case .copy: copy()
        case .paste(let text, let yields):
            if !yields || NSPasteboard.general.changeCount == board {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                board = NSPasteboard.general.changeCount
            }
            command("v", kVK_ANSI_V)
        }
    }

    /// ⌘ and a letter, wherever it is on the keyboard here.
    private func command(_ letter: String, _ usual: Int) {
        let key = Self.key(for: letter)?.0 ?? CGKeyCode(usual)
        for isDown in [true, false] { press(key, isDown, .maskCommand) }
    }

    /// As the person would, with ⌘C, and only what is new on the clipboard after it.
    private func copy() {
        copying?.cancel()
        let before = NSPasteboard.general.changeCount
        command("c", kVK_ANSI_C)
        copying = Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                if NSPasteboard.general.changeCount != before { break }
            }
            guard let self else { return }
            copying = nil
            let new = NSPasteboard.general
            guard new.changeCount != before, !Self.isSecret(new) else { return onCopied?(nil) ?? () }
            onCopied?(new.string(forType: .string))
        }
    }

    /// A password, as password managers mark it (nspasteboard.org).
    static func isSecret(_ board: NSPasteboard) -> Bool { board.types?.contains { $0.rawValue == "org.nspasteboard.ConcealedType" } == true }

    private var held: RemoteModifiers = []
    private var flags: CGEventFlags {
        var flags: CGEventFlags = []
        for (one, flag, _) in Self.modifiers where held.contains(one) { flags.insert(flag) }
        return flags
    }
    private static let modifiers: [(RemoteModifiers, CGEventFlags, Int)] = [
        (.shift, .maskShift, kVK_Shift), (.control, .maskControl, kVK_Control), (.option, .maskAlternate, kVK_Option), (.command, .maskCommand, kVK_Command),
        (.function, .maskSecondaryFn, kVK_Function), (.capsLock, .maskAlphaShift, kVK_CapsLock),
    ]

    private func hold(_ now: RemoteModifiers) {
        for (one, _, key) in Self.modifiers where held.contains(one) != now.contains(one) {
            held.formSymmetricDifference(one)
            // (Caps lock is a state of this Mac's keyboard. Only what is written meanwhile has it.)
            if one != .capsLock { press(CGKeyCode(key), now.contains(one)) }
        }
    }

    private func press(_ key: CGKeyCode, _ isDown: Bool, _ more: CGEventFlags = []) {
        let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown)
        // The arrows and their neighbours come from a part of the keyboard that says so.
        let own: CGEventFlags = Self.isOnThePad.contains(Int(key)) ? [.maskNumericPad, .maskSecondaryFn] : []
        event?.flags = flags.union(more).union(own)
        send(event)
    }
    private static let isOnThePad: Set<Int> = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]

    private func write(_ text: String) {
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { [true, false].forEach { press(CGKeyCode(kVK_Return), $0) } }
            for (index, part) in line.split(separator: "\t", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { [true, false].forEach { press(CGKeyCode(kVK_Tab), $0) } }
                var rest = part[...]
                while !rest.isEmpty {
                    // An event holds twenty units, and no letter is cut in two.
                    var piece: [UniChar] = []
                    while let next = rest.first, piece.isEmpty || piece.count + next.utf16.count <= 20 {
                        piece += next.utf16
                        rest = rest.dropFirst()
                    }
                    for isDown in [true, false] {
                        let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                        event?.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
                        event?.flags = []
                        send(event)
                    }
                }
            }
        }
    }

    private func post(_ event: CGEvent?) {
        event?.flags = flags
        send(event)
    }

    private func send(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        event?.post(tap: .cghidEventTap)
    }

    private func place(_ point: RemotePoint) -> CGPoint {
        let origin = display.map { CGDisplayBounds($0).origin } ?? .zero
        return CGPoint(x: origin.x + point.x, y: origin.y + point.y)
    }

    private static func button(_ button: RemoteButton) -> CGMouseButton { switch button { case .left: .left; case .right: .right; case .middle: .center } }

    // MARK: Which key writes what here

    /// On the keyboard that is chosen at this Mac now.
    private static func key(for letter: String) -> (CGKeyCode, needsShift: Bool)? {
        // (With ⌘ held a Russian or Greek keyboard has the Latin letters: those are looked for in the one macOS would use.)
        let sources = [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()].compactMap { $0?.takeRetainedValue() }
        for source in sources { if let key = keys(of: source)[letter] { return key } }
        return nil
    }

    /// All that a keyboard writes, looked up once.
    private static var layouts: [String: [String: (CGKeyCode, needsShift: Bool)]] = [:]
    private static func keys(of source: TISInputSource) -> [String: (CGKeyCode, needsShift: Bool)] {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let name = TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
        if let there = layouts[name] { return there }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var keys: [String: (CGKeyCode, needsShift: Bool)] = [:]
        for needsShift in [false, true] {
            for key in 0..<UInt16(128) { if let letter = written(by: key, needsShift, data), keys[letter] == nil { keys[letter] = (key, needsShift) } }
        }
        layouts[name] = keys
        return keys
    }

    private static func written(by key: UInt16, _ withShift: Bool, _ layout: Data) -> String? {
        layout.withUnsafeBytes { bytes -> String? in
            guard let table = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var dead: UInt32 = 0, count = 0, letters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(table, key, UInt16(kUCKeyActionDown), withShift ? UInt32(shiftKey >> 8) & 0xFF : 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, letters.count, &count, &letters)
            return status == noErr && count > 0 ? String(utf16CodeUnits: letters, count: count) : nil
        }
    }
}
