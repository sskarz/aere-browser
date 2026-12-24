//
//  Tip.swift
//  Aere for iPhone, both apps
//
//  (First run, 2026-12-24) One line over the bar about what to press next, with a loop drawn around it. It is there once, until it was
//  used or closed.
//

import Foundation
import SwiftUI

/// Kept as "is still to be shown", from the end of the first run on. Who didn't see that sees no tip.
enum Tip: String {
    case tabs = "tip.tabs", message = "tip.message"

    var words: String {
        switch self {
        case .tabs: "Tabs and Spaces are in here."
        case .message: "Tell an agent what to do here."
        }
    }

    func start() { UserDefaults.standard.set(true, forKey: rawValue) }
    func end() { UserDefaults.standard.removeObject(forKey: rawValue) }
}

struct TipLine: View {
    let tip: Tip
    /// Something else has the person's eyes: it waits.
    var waits = false
    var alignment = Alignment.leading
    @AppStorage private var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(_ tip: Tip, waits: Bool = false, alignment: Alignment = .leading) {
        self.tip = tip
        self.waits = waits
        self.alignment = alignment
        _isOn = AppStorage(wrappedValue: false, tip.rawValue)
    }

    var body: some View {
        ZStack {
            if isOn, !waits {
                HStack(spacing: 4) {
                    Text(tip.words).font(.subheadline.bold())
                    Button { tip.end() } label: { Image(systemName: "xmark").font(.footnote.weight(.heavy)).frame(width: 44, height: 44).contentShape(.rect) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close the tip")
                }
                .foregroundStyle(Color.paper)
                .padding(.leading, 17)
                .padding(.trailing, 4)
                .background(Color.ink, in: .drawn(17))
                .frame(maxWidth: Floating.widest, alignment: alignment)
                .padding(.horizontal, 14)
                .transition(isCalm ? .opacity : .opacity.combined(with: .offset(y: 9)))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.35).delay(isOn && !waits ? 0.4 : 0), value: isOn && !waits)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

extension View {
    /// A loop of the red pen around what the tip is about.
    func looped(by tip: Tip, waits: Bool = false) -> some View { modifier(Looped(tip: tip, waits: waits)) }
}

private struct Looped: ViewModifier {
    let waits: Bool
    @AppStorage private var isOn: Bool
    @State private var drawn = 0.0
    @Environment(\.accessibilityReduceMotion) private var isCalm

    init(tip: Tip, waits: Bool) {
        self.waits = waits
        _isOn = AppStorage(wrappedValue: false, tip.rawValue)
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                PenLoop().trim(from: 0, to: drawn).stroke(Color.signal, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .padding(-4)
                    .opacity(isOn && !waits ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: isOn && !waits, initial: true) { _, isShown in
                guard isShown else { return withAnimation(.easeOut(duration: 0.2)) { drawn = 0 } }
                withAnimation(isCalm ? nil : .easeInOut(duration: 0.7).delay(0.5)) { drawn = 1 }
            }
    }
}

/// Not quite closed, and not quite round.
nonisolated private struct PenLoop: Shape {
    func path(in rect: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        return Path { path in
            path.move(to: at(0.66, 0.07))
            path.addCurve(to: at(0.02, 0.5), control1: at(0.34, -0.05), control2: at(0.02, 0.12))
            path.addCurve(to: at(0.5, 0.97), control1: at(0.02, 0.82), control2: at(0.25, 0.99))
            path.addCurve(to: at(0.96, 0.46), control1: at(0.78, 0.95), control2: at(0.98, 0.76))
            path.addCurve(to: at(0.43, 0.08), control1: at(0.94, 0.17), control2: at(0.73, 0.03))
        }
    }
}
