//
//  TextSteps.swift
//  Aere Agents
//
//  ⌘+, ⌘− and ⌘0 of a real keyboard: larger and smaller words than iOS has them, in all of the app, kept
//  (docs/features/zoom.md). Without a keyboard iOS' own text size does it, which can be set for one app.
//

import SwiftUI

@MainActor @Observable
final class TextSteps {
    static let shared = TextSteps()
    private static let key = "textSteps"

    /// How many sizes above (or below) that of iOS.
    private(set) var steps = UserDefaults.standard.integer(forKey: TextSteps.key) {
        didSet { UserDefaults.standard.set(steps, forKey: Self.key) }
    }
    /// That of iOS.
    fileprivate var usual = DynamicTypeSize.large

    static func size(_ steps: Int, from usual: DynamicTypeSize) -> DynamicTypeSize {
        let all = DynamicTypeSize.allCases, place = all.firstIndex(of: usual) ?? 0
        return all[min(max(place + min(max(steps, -all.count), all.count), 0), all.count - 1)]
    }

    /// One larger (1) or smaller (−1), or as iOS has it (0).
    func step(_ way: Int) {
        let all = DynamicTypeSize.allCases
        guard way != 0, let place = all.firstIndex(of: usual), let now = all.firstIndex(of: Self.size(steps, from: usual)) else { return steps = 0 }
        steps = min(max(now + way, 0), all.count - 1) - place
    }
}

private struct HasTextSteps: ViewModifier {
    @Environment(\.dynamicTypeSize) private var usual
    private let text = TextSteps.shared

    func body(content: Content) -> some View {
        content
            .dynamicTypeSize(TextSteps.size(text.steps, from: usual))
            .onChange(of: usual, initial: true) { text.usual = usual }
    }
}

extension View {
    func hasTextSteps() -> some View { modifier(HasTextSteps()) }
}

struct TextStepKeys: View {
    private let text = TextSteps.shared

    var body: some View {
        ShortcutKey(name: "Larger Text", key: "=") { text.step(1) }
        // (⇧⌘=, and a "+" with a key of its own.)
        ShortcutKey(name: "Larger Text", key: "=", with: [.command, .shift]) { text.step(1) }
        ShortcutKey(name: "Larger Text", key: "+") { text.step(1) }
        ShortcutKey(name: "Smaller Text", key: "-") { text.step(-1) }
        ShortcutKey(name: "Usual Text Size", key: "0") { text.step(0) }
    }
}
