//
//  AgentInput.swift
//  Aere Browser
//
//  (M18 Phase 1, actions stream) Real input for agent tabs: `NSEvent`s handed straight to the tab's web view (the
//  way the E2E harness's `clickDirectly` / `pressKey` do, moved into the app). Every event the driver sends is wrapped
//  in `AgentInputHooks.deliveringAgentInput { … }`, so `AereWebView` doesn't count it as the user's press (a user press
//  pauses the agent).
//
//  Why `view.mouseDown(with:)` and not `window.sendEvent`: an inactive app or an ordered-back window drops the first
//  click as a "first mouse" (docs/bugs-and-lessons.md #36), and `performKeyEquivalent` would run Aere's own shortcuts
//  (⌘W closing the tab) for a key the agent meant for the page. Events go to the web view only; never `CGEvent`, never
//  the real mouse or keyboard.
//

import AppKit
import Foundation
import WebKit

@MainActor
enum AgentInput {
    /// A parsed `key` argument: `Enter`, `Escape`, `Meta+A`, `Shift+Tab`, `ArrowDown`, `a`, …
    struct Key: Equatable {
        var name: String
        var characters: String
        var keyCode: UInt16
        var modifiers: NSEvent.ModifierFlags
    }

    private static var eventNumber = 0
    private static func nextEventNumber() -> Int {
        eventNumber += 1
        return eventNumber
    }

    // MARK: Keys

    private static func functionKey(_ value: Int) -> String { String(UnicodeScalar(UInt16(value)).map(Character.init) ?? " ") }

    private static let named: [String: (code: UInt16, characters: String)] = [
        "enter": (36, "\r"), "return": (36, "\r"), "escape": (53, "\u{1b}"), "esc": (53, "\u{1b}"), "tab": (48, "\t"),
        "backspace": (51, "\u{7f}"), "delete": (117, functionKey(0xF728)), "space": (49, " "),
        "arrowup": (126, functionKey(0xF700)), "up": (126, functionKey(0xF700)),
        "arrowdown": (125, functionKey(0xF701)), "down": (125, functionKey(0xF701)),
        "arrowleft": (123, functionKey(0xF702)), "left": (123, functionKey(0xF702)),
        "arrowright": (124, functionKey(0xF703)), "right": (124, functionKey(0xF703)),
        "home": (115, functionKey(0xF729)), "end": (119, functionKey(0xF72B)),
        "pageup": (116, functionKey(0xF72C)), "pagedown": (121, functionKey(0xF72D)),
    ]

    /// ANSI key codes of the characters agents type (lower-case form).
    private static let keyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
        ":": 41, "_": 27, "+": 24, "?": 44, "!": 18, "@": 19, "#": 20, "$": 21, "%": 23, "^": 22, "&": 26, "*": 28,
        "(": 25, ")": 29, "\"": 39, "<": 43, ">": 47, "{": 33, "}": 30, "|": 42, "~": 50,
    ]

    private static let shifted: Set<Character> = [":", "_", "+", "?", "!", "@", "#", "$", "%", "^", "&", "*", "(", ")", "\"", "<", ">", "{", "}", "|", "~"]

    /// Parses `"Meta+A"`, `"Shift+Tab"`, `"Enter"`, `"a"`; nil when the text isn't a key.
    static func parse(_ text: String) -> Key? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return nil }
        var modifiers: NSEvent.ModifierFlags = []
        var parts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "+" alone, or "Shift++": the last part is the plus sign itself.
        // "+" alone, or ends with "++" (the plus key itself); "Meta+" or "Shift+" with nothing after the last "+" is no key.
        if trimmed.hasSuffix("+") {
            guard trimmed == "+" || trimmed.hasSuffix("++") else { return nil }
            parts = Array(trimmed.dropLast().split(separator: "+", omittingEmptySubsequences: true).map(String.init)) + ["+"]
        }
        guard let main = parts.last, !main.isEmpty else { return nil }
        for modifier in parts.dropLast() {
            switch modifier.lowercased() {
            case "meta", "cmd", "command", "super": modifiers.insert(.command)
            case "shift": modifiers.insert(.shift)
            case "alt", "option", "opt": modifiers.insert(.option)
            case "control", "ctrl": modifiers.insert(.control)
            default: return nil
            }
        }
        if let entry = named[main.lowercased()] {
            return Key(name: main, characters: entry.characters, keyCode: entry.code, modifiers: modifiers)
        }
        guard main.count == 1, let character = main.first,
              !main.unicodeScalars.contains(where: { [.control, .format, .lineSeparator, .paragraphSeparator, .unassigned, .surrogate, .privateUse].contains($0.properties.generalCategory) })
        else { return nil }
        let lower = Character(character.lowercased())
        guard let code = keyCodes[lower] else {
            // A character with no ANSI key (é, 日): delivered as a key-less character.
            return Key(name: main, characters: main, keyCode: 0, modifiers: modifiers)
        }
        var flags = modifiers
        if character.isUppercase || shifted.contains(character) { flags.insert(.shift) }
        return Key(name: main, characters: main, keyCode: code, modifiers: flags)
    }

    /// Keys that would read or write the user's clipboard: never available to agents.
    static func isClipboardKey(_ key: Key) -> Bool {
        guard key.modifiers.contains(.command), key.name.count == 1 else { return false }
        return ["c", "x", "v"].contains(key.name.lowercased())
    }

    /// One key press (down, up) to the web view. ⌘A and ⌘Z also run the editing command (a plain key event doesn't
    /// reach the Edit menu's actions).
    static func press(_ key: Key, in webView: WKWebView) {
        guard let window = webView.window else { return }
        AgentInputHooks.deliveringAgentInput {
            if window.firstResponder !== webView { window.makeFirstResponder(webView) }
            let uptime = ProcessInfo.processInfo.systemUptime
            for (type, offset) in [(NSEvent.EventType.keyDown, 0.0), (.keyUp, 0.01)] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: key.modifiers,
                                                   timestamp: uptime + offset, windowNumber: window.windowNumber,
                                                   context: nil, characters: key.characters,
                                                   charactersIgnoringModifiers: key.characters.lowercased(),
                                                   isARepeat: false, keyCode: key.keyCode) else { continue }
                if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
            }
            if key.modifiers.contains(.command), key.name.count == 1 {
                switch key.name.lowercased() {
                case "a": NSApp.sendAction(#selector(NSText.selectAll(_:)), to: webView, from: nil)
                case "z": NSApp.sendAction(Selector(key.modifiers.contains(.shift) ? "redo:" : "undo:"), to: webView, from: nil)
                default: break
                }
            }
        }
    }

    // MARK: Mouse

    /// A real click (move, press, release) at `point` in the web view's own (flipped) coordinates.
    static func click(at point: CGPoint, in webView: WKWebView, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = webView.window else { return }
        let location = webView.convert(point, to: nil)
        AgentInputHooks.deliveringAgentInput {
            if window.firstResponder !== webView { window.makeFirstResponder(webView) }
            let uptime = ProcessInfo.processInfo.systemUptime
            if let moved = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: modifiers,
                                              timestamp: uptime, windowNumber: window.windowNumber, context: nil,
                                              eventNumber: nextEventNumber(), clickCount: 0, pressure: 0) {
                webView.mouseMoved(with: moved)
            }
            let number = nextEventNumber()
            for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.001), (.leftMouseUp, 0.05)] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
                                                     timestamp: uptime + offset, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: number, clickCount: 1,
                                                     pressure: type == .leftMouseDown ? 1 : 0) else { continue }
                if type == .leftMouseDown { webView.mouseDown(with: event) } else { webView.mouseUp(with: event) }
            }
        }
    }
}
