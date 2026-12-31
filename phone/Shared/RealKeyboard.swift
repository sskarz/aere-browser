//
//  RealKeyboard.swift
//  For both iPhone apps. Aere Browser's shortcuts are its own (`HardwareKeys.swift`).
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
    /// `.take` first. It never makes a line by itself.) `isWriting`: the field's own. `stays`: whether the writing goes on after Return did what it does.
    func realKeys(_ isWriting: FocusState<Bool>.Binding, stays: @escaping () -> Bool = { false }, _ act: @escaping (BoxKey) -> Bool) -> some View {
        modifier(RealKeys(isWriting: isWriting, stays: stays, act: act))
    }
}

private struct RealKeys: ViewModifier {
    let isWriting: FocusState<Bool>.Binding
    let stays: () -> Bool
    let act: (BoxKey) -> Bool
    @State private var last = Last()
    private final class Last { var isLine = false }

    func body(content: Content) -> some View {
        content.onKeyPress(keys: [.return, .downArrow, .upArrow, .tab, .escape], phases: [.down, .repeat]) { press in
            // What is being put together, in Japanese for one, isn't written yet: the key is for that.
            guard !Keyboard.isComposing else { return .ignored }
            if press.key == .return {
                Keyboard.dropPrediction()
                last.isLine = !press.modifiers.isDisjoint(with: [.shift, .option]) && press.modifiers.isDisjoint(with: [.command, .control])
            }
            let isPlain = press.modifiers.isDisjoint(with: [.shift, .option, .control, .command])
            let does: (BoxKey) -> KeyPress.Result = { act($0) ? .handled : .ignored }
            switch press.key {
            case .return:
                if last.isLine {
                    guard Keyboard.insertLine() else {
                        last.isLine = false
                        return .ignored
                    }
                    return .handled
                }
                guard press.modifiers.isDisjoint(with: [.command, .control]) else { return .ignored }
                if press.phase == .down, !act(.take) { _ = act(.send) }
                return .handled
            case .downArrow where isPlain: return does(.down)
            case .upArrow where isPlain: return does(.up)
            case .tab where isPlain: return does(.fill)
            case .escape where isPlain: return does(.close)
            default: return .ignored
            }
        }
        // iOS ends the writing with every real Return, also one that was handled above. The next letters would be lost.
        .onSubmit {
            if last.isLine || stays() { isWriting.wrappedValue = true }
            last.isLine = false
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
    static var field: UIView? {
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

    /// Inserts a literal newline only into the focused, editable multiline `UITextView` (letting UIKit run its
    /// normal editing/delegate path, and reporting `true` only when the edit actually took effect).
    @discardableResult
    static func insertLine() -> Bool {
        guard !isComposing, let textView = field as? UITextView, textView.isEditable else { return false }
        let beforeText = textView.text ?? ""
        let beforeRange = textView.selectedRange
        textView.insertText("\n")
        let afterText = textView.text ?? ""
        let afterRange = textView.selectedRange
        let movedPastReplacedNewline = beforeRange.length > 0 && afterRange.length == 0 && afterRange.location == beforeRange.location + 1
        let inserted = afterText != beforeText || movedPastReplacedNewline
        guard inserted else { return false }
        textView.scrollRangeToVisible(afterRange)
        return true
    }
}
