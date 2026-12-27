//
//  Steps.swift
//  Aere Agents
//
//  The to-do list an agent makes for itself: the step it is at, above the box, and all of them in a card.
//

import AereAgentKit
import SwiftUI

struct StepsChip: View {
    let steps: [RemoteStep]
    @Binding var setup: Setup?
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let done = steps.filter { $0.state == RemoteStep.done }.count, isDone = done == steps.count
        let now = isDone ? "Done" : (steps.first { $0.state == RemoteStep.now } ?? steps.first { $0.state != RemoteStep.done })?.text ?? ""
        Button { setup = setup == .steps ? nil : .steps } label: {
            HStack(spacing: 9) {
                UsageRing(full: Double(done) / Double(max(1, steps.count)), tone: .calm)
                Text(verbatim: now).lineLimit(1).contentTransition(.opacity)
                Text(verbatim: "\(done) of \(steps.count)").soft().lineLimit(1).fixedSize().contentTransition(.numericText())
            }
            .font(.system(.footnote, design: .rounded, weight: .heavy))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .onInk(corner: 13, shadow: 2.5)
            // As high as a finger needs it.
            .padding(.vertical, 4)
            .contentShape(.rect)
            .animation(Feel.quiet.moving(isCalm) ?? .fade, value: steps)
        }
        .buttonStyle(.press)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel("To-do list")
        .accessibilityValue("\(now), \(done) of \(steps.count)")
        .accessibilityHint("Shows every step")
    }
}

/// In the card. Only to read.
struct StepsOfChat: View {
    let steps: [RemoteStep]
    @ScaledMetric private var side = 20.0

    var body: some View {
        ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
            let isDone = step.state == RemoteStep.done, isNow = step.state == RemoteStep.now
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                ZStack {
                    // (It grows with the letters by itself.)
                    if isDone { PenMark(.check, side: 20, weight: 2.6).foregroundStyle(Color.good) }
                    else if isNow { Circle().strokeBorder(Color.ink, lineWidth: 2).overlay { Circle().fill(Color.signal).padding(side * 0.23) }.frame(width: side * 0.8, height: side * 0.8) }
                    else { Circle().strokeBorder(Color.inkSoft.opacity(0.55), lineWidth: 2).frame(width: side * 0.8, height: side * 0.8) }
                }
                .frame(width: side, height: side)
                .alignmentGuide(.firstTextBaseline) { [side] in $0[VerticalAlignment.center] + side * 0.3 }
                .transition(.opacity)
                Text(verbatim: step.text).fontWeight(isNow ? .bold : .regular).foregroundStyle(isDone ? Color.inkSoft : .ink).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 9)
            .animation(.fade, value: step)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(step.text)
            .accessibilityValue(isDone ? "Done" : isNow ? "Now" : "To do")
        }
    }
}
