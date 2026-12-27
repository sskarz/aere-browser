//
//  PickUpLine.swift
//  Aere Agents
//
//  (2026-12-27, docs/features/earlier-chat-and-memory.md) Where another agent picks a chat up, in one line as on the Mac
//  (`AgentPickUpRow`): the one before, a red pen stroke, the new one, "Codex picks up". Pressed, it opens to what the new one
//  was told.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct PickUpLine: View {
    let before: String?
    let now: String?
    var told: [(row: AgentPickUp.Row, text: String)] = []
    /// A Mac with an older Aere began a chat of its own for the new agent: the way to the one before.
    var earlier: Page?
    /// It comes right now: the pen draws itself.
    var isNew = false
    @State private var isOpen = false
    /// How far the pen is, whether the new agent's logo landed and the words stand.
    @State private var isDrawn = false
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.unfolding) private var unfolding
    @Environment(\.chatRow) private var chatRow

    private var opens: Bool { !told.isEmpty || earlier != nil }
    private var line: String { now.map(AgentPickUp.line) ?? "Picks up" }
    private var other: String? { before == now ? nil : before }
    private var isThere: Bool { !isNew || isDrawn }

    private func unfold() {
        if let chatRow { unfolding?.starts?(chatRow, !isOpen) }
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isOpen.toggle() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { unfold() } label: {
                HStack(spacing: 8) {
                    if let other, now != nil {
                        AgentMark(kind: other, side: 18)
                        Stroke().trim(from: 0, to: isThere ? 1 : 0).stroke(Color.signal, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .frame(width: 34, height: 14)
                            .animation(isCalm ? nil : .easeInOut(duration: 0.45).delay(0.1), value: isDrawn)
                    }
                    if let now {
                        AgentMark(kind: now, side: 18)
                            .scaleEffect(isThere || isCalm ? 1 : 0.2)
                            .opacity(isThere ? 1 : 0)
                            .animation(isCalm ? .fade : .spring(duration: 0.36, bounce: 0.45).delay(0.42), value: isDrawn)
                    }
                    HStack(spacing: 8) {
                        Text(line).fontWeight(.medium).multilineTextAlignment(.leading)
                        if opens { PenMark(.next, side: 12, weight: 2.8).rotationEffect(.degrees(isOpen ? 90 : 0)).soft().transition(.opacity) }
                    }
                    .offset(x: isThere || isCalm ? 0 : -6)
                    .opacity(isThere ? 1 : 0)
                    .animation(isCalm ? .fade : .easeOut(duration: 0.3).delay(0.5), value: isDrawn)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.press)
            .allowsHitTesting(opens)
            .accessibilityLabel(line + (other.map { " from \($0)" } ?? ""))
            .accessibilityHint(!opens ? "" : isOpen ? "Hides what it was told" : "Shows what it was told")
            .accessibilityIdentifier("pickUp")
            if isOpen { rows.transition(.opacity) }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        // (What it was told comes once its Mac says so.)
        .animation(.fade, value: opens)
        .task {
            // The page goes to it first.
            if isNew, !isCalm { try? await Task.sleep(for: .milliseconds(300)) }
            isDrawn = true
        }
    }

    private var rows: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
            ForEach(told.indices, id: \.self) { index in
                GridRow {
                    Text(told[index].row.label).soft()
                    Text(verbatim: told[index].text).lineLimit(4).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let earlier {
                Button("Open the Chat Before") { app.path.append(earlier) }.buttonStyle(.inkSmall)
            }
        }
        .padding(.leading, 14)
        .overlay(alignment: .leading) { Capsule().fill(Color.inkSoft.opacity(0.35)).frame(width: 1.4) }
        .padding(.leading, 8)
    }

    /// From one agent to the next, with a head like an arrow's: the Mac's `AgentPickUpStroke`.
    nonisolated private struct Stroke: Shape {
        func path(in rect: CGRect) -> Path {
            Path { pen in
                pen.move(to: CGPoint(x: 2, y: 8.5))
                pen.addCurve(to: CGPoint(x: 13, y: 7.5), control1: CGPoint(x: 7, y: 3), control2: CGPoint(x: 10, y: 4))
                pen.addCurve(to: CGPoint(x: 22.5, y: 7.5), control1: CGPoint(x: 16, y: 11), control2: CGPoint(x: 19, y: 11))
                pen.addCurve(to: CGPoint(x: 31.5, y: 7), control1: CGPoint(x: 24.5, y: 5.5), control2: CGPoint(x: 26.5, y: 6))
                pen.move(to: CGPoint(x: 27.5, y: 3.5))
                pen.addLine(to: CGPoint(x: 31.8, y: 7))
                pen.addLine(to: CGPoint(x: 27.3, y: 11))
            }
        }
    }
}
