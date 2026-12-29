//
//  RealKeyboard.swift
//  For both iPhone apps; Aere Agents uses it.
//
//  A keyboard with keys, by Bluetooth or a cable: Return sends, Shift or Option with it makes a line, as on the Mac. The one on the screen isn't
//  meant by any of this: its Return makes a line, and Send is beside it.
//

import Foundation
import SwiftUI
import UIKit

/// What a key means in a box that is written in.
enum BoxKey {
    case send
    /// In a list that stands over the box: to the next one or the one before, take the one it is on, take it or the first, close it.
    case down, up, take, fill, close
}

extension View {
    /// On the field itself. `act` says whether it had a use for the key: one that nobody has does what it always does. (Return is asked for as
    /// `.take` first. It never makes a line by itself.)
    func realKeys(_ act: @escaping (BoxKey) -> Bool) -> some View {
        onKeyPress(keys: [.return, .downArrow, .upArrow, .tab, .escape], phases: [.down, .repeat]) { press in
            // What is being put together, in Japanese for one, isn't written yet: the key is for that.
            guard !Keyboard.isComposing else { return .ignored }
            if press.key == .return { Keyboard.dropPrediction() }
            let isPlain = press.modifiers.isDisjoint(with: [.shift, .option, .control, .command])
            func does(_ key: BoxKey) -> KeyPress.Result { act(key) ? .handled : .ignored }
            switch press.key {
            case .return:
                if !press.modifiers.isDisjoint(with: [.shift, .option]) {
                    // (By itself iOS ends the writing with it.)
                    Keyboard.insertLine()
                } else if press.phase == .down, !act(.take) { _ = act(.send) }
                return .handled
            case .downArrow where isPlain: return does(.down)
            case .upArrow where isPlain: return does(.up)
            case .tab where isPlain: return does(.fill)
            case .escape where isPlain: return does(.close)
            default: return .ignored
            }
        }
    }
}

/// Something a real keyboard's shortcut does that has no button on screen, or none that looks like it. Only while it is there.
struct ShortcutKey: View {
    let name: String
    let key: KeyEquivalent
    var with: EventModifiers = .command
    let action: () -> Void

    var body: some View { Button(name, action: action).keyboardShortcut(key, modifiers: with).buttonStyle(.plain).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true) }
}

extension View {
    /// Esc, for what lies over all pages.
    func closesByEscape(_ close: @escaping () -> Void) -> some View { background { ShortcutKey(name: "Close", key: .escape, with: [], action: close) } }
}

extension Keyboard {
    /// The field that is written in.
    private static var field: UIView? {
        UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.compactMap { KeyboardFinger.written(in: $0) }.first
    }

    /// (iOS's grey words ahead are marked the same way, in languages of Latin letters, where nothing is put together.)
    static var isComposing: Bool {
        guard let field, (field as? any UITextInput)?.markedTextRange != nil else { return false }
        return field.textInputMode?.primaryLanguage.map { !Locale.Language(identifier: $0).maximalIdentifier.contains("Latn") || $0.hasPrefix("vi") } ?? true
    }

    /// The grey words nobody typed.
    static func dropPrediction() {
        guard let field = field as? any UITextInput, field.markedTextRange != nil else { return }
        field.setMarkedText(nil, selectedRange: NSRange(location: 0, length: 0))
    }

    static func insertLine() { (field as? UITextView)?.insertText("\n") }
}
