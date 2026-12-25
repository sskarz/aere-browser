//
//  Cue.swift
//  Aere Agents (iPhone)
//
//  (New look, 2026-12-25) Cue, the index card on the app's icon (Brand, "Cue"). It looks at what needs the person.
//

import Foundation
import SwiftUI

/// Up to where the machine before it hides it: its middle is at that edge.
struct CueMark: View {
    /// Where it looks, -1 to 1 each way.
    var look = CGSize.zero
    var isShut = false
    var blinks = false
    @State private var isBlinking = false
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack {
            CueCard().stroke(Color.ink, style: StrokeStyle(lineWidth: 50, lineJoin: .round)).opacity(0.35).offset(x: 40, y: 26)
            CueCard().fill(Color.card)
            Path { $0.addLines([CGPoint(x: 96.7, y: 547.6), CGPoint(x: 856.5, y: 467.7)]) }.stroke(Color.signal, lineWidth: 66)
            CueCard().stroke(Color.ink, style: StrokeStyle(lineWidth: 58, lineJoin: .round))
            eye(347, 766.6)
            eye(657.3, 734)
        }
        .frame(width: 1014, height: 1800)
        .animation(isCalm ? nil : Feel.soft.animation, value: look)
        .animation(.easeOut(duration: 0.25), value: isShut)
        .accessibilityHidden(true)
        .task(id: blinks && !isShut && !isCalm) {
            guard blinks, !isShut, !isCalm else { return }
            while (try? await Task.sleep(for: .seconds(.random(in: 2.4...5)))) != nil {
                withAnimation(.easeIn(duration: 0.07)) { isBlinking = true }
                try? await Task.sleep(for: .milliseconds(110))
                withAnimation(.easeOut(duration: 0.12)) { isBlinking = false }
            }
        }
    }

    private func eye(_ x: CGFloat, _ y: CGFloat) -> some View {
        ZStack {
            Ellipse().fill(Color.ink).frame(width: 196, height: 252).rotationEffect(.degrees(-6)).position(x: x, y: y)
            Circle().fill(Color.card).frame(width: 96, height: 96).position(x: x + 19.3, y: y - 46.3)
        }
        .scaleEffect(y: isShut || isBlinking ? 0.1 : 1, anchor: UnitPoint(x: x / 1014, y: y / 1800))
        .offset(x: look.width * 58, y: look.height * 58)
    }
}

nonisolated private struct CueCard: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            func to(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
            func turn(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
            }
            path.move(to: CGPoint(x: 180.4, y: 357.8))
            to(735.3, 299.5)
            turn(799, 292.8, 856.1, 339, 862.8, 402.7)
            to(938.9, 1126.7)
            turn(945.6, 1190.4, 899.4, 1247.5, 835.6, 1254.2)
            to(280.7, 1312.5)
            turn(217, 1319.2, 159.9, 1273, 153.2, 1209.3)
            to(77.1, 485.3)
            turn(70.4, 421.6, 116.6, 364.5, 180.4, 357.8)
            path.closeSubpath()
        }
    }

    /// Its middle at 512, 525, where the tangle has it.
    static let up: CGFloat = 281
    static let outline: [CGPoint] = {
        let path = CueCard().path(in: .zero), last = Double(OpeningLine.count - 1)
        return (0..<OpeningLine.count).map { index in
            let at = path.trimmedPath(from: 0, to: max(0.0001, Double(index) / last)).currentPoint ?? CGPoint(x: 180.4, y: 357.8)
            return CGPoint(x: at.x, y: at.y - up)
        }
    }()
}

/// The first page of Aere Agents: a tangle that turns out to be Cue.
struct CueOpening: View {
    let isShown: Bool
    @State private var drawn = 0.0
    @State private var untangled = 0.0
    @State private var isAwake = false
    @State private var look = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack {
            OpeningLine(untangled: untangled, goal: CueCard.outline).trim(from: 0, to: drawn).stroke(Color.ink, style: StrokeStyle(lineWidth: 17 + 41 * untangled, lineCap: .round, lineJoin: .round)).opacity(isAwake ? 0 : 1)
            CueMark(look: look, blinks: isShown).position(x: 507, y: 900 - CueCard.up).opacity(isAwake ? 1 : 0)
        }
        .frame(width: 1024, height: 930)
        .scaleEffect(isShown ? 0.25 : 0.1)
        .position(x: isShown ? 180 : 250, y: isShown ? 190 : 96)
        .opacity(isShown ? 1 : 0)
        .onAppear {
            guard isShown, !isCalm else { return (drawn, untangled, isAwake) = (1, 1, true) }
            withAnimation(.easeInOut(duration: 1.15)) { drawn = 1 }
            withAnimation(.timingCurve(0.6, 0, 0.2, 1, duration: 1.1).delay(1.05)) { untangled = 1 }
            withAnimation(.easeOut(duration: 0.3).delay(1.95)) { isAwake = true }
        }
        .task {
            guard isShown, !isCalm else { return }
            for (seconds, way) in [(2.5, CGSize(width: 0.8, height: 0.9)), (1.2, .zero), (2.6, CGSize(width: -0.9, height: 0.2)), (1, .zero)] {
                guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                look = way
            }
        }
    }
}
