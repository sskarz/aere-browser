//
//  WorkLine.swift
//  Aere Agents
//
//  (2026-12-27) The end of a chat while its agent works, as on the Mac (`AgentPaneWorkingView`): the pen runs, a phrase written by hand
//  changes every few seconds, and beside it in plain words what the agent does and for how long.
//

import AerePhoneKit
import SwiftUI

struct WorkLine: View {
    let work: PhoneWork
    /// When the turn began.
    let began: Date?
    @State private var phrase = Self.next(after: [])
    @State private var last: [String] = []
    @ScaledMetric(relativeTo: .body) private var size = 17.0

    var body: some View {
        switch work {
        case .waits(let words): WorkingLine(text: words).font(.subheadline).soft().frame(minHeight: 34)
        case .turn(let what):
            HStack(spacing: 10) {
                InkLine(color: .ink, line: 2.2).frame(width: 44, height: 16)
                    .overlay(alignment: .trailing) { Circle().fill(Color.signal).frame(width: 6, height: 6).offset(x: 3) }
                Text(phrase).font(.custom("Noteworthy-Bold", fixedSize: size)).lineLimit(1).fixedSize().contentTransition(.opacity)
                TimelineView(.periodic(from: began ?? .now, by: 1)) { time in
                    let clock = PhoneWork.clock(time.date.timeIntervalSince(began ?? time.date))
                    ViewThatFits(in: .horizontal) {
                        Text("\(what) \u{00B7} \(clock)")
                        Text(clock)
                    }
                    .lineLimit(1)
                }
                .font(.small.monospacedDigit()).soft()
            }
            // (By hand the line is wider than the words: at the largest letters it would leave the page.)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .animation(.easeInOut(duration: 0.35), value: phrase)
            .accessibilityElement()
            .accessibilityLabel(what.prefix(1).uppercased() + what.dropFirst())
            .accessibilityIdentifier("working")
            .task {
                while (try? await Task.sleep(for: .seconds(AgentPaneWorkingWords.holdSeconds))) != nil {
                    last = (last + [phrase]).suffix(8)
                    phrase = Self.next(after: last)
                }
            }
        }
    }

    /// One that leaves room for what stands beside it.
    private static func next(after last: [String]) -> String {
        for _ in 0..<20 {
            let phrase = AgentPaneWorkingWords.next(avoiding: last)
            if phrase.count <= 18 { return phrase }
        }
        return "Inking\u{2026}"
    }
}
