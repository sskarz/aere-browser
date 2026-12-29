//
//  WorkLine.swift
//  Aere Agents
//
//  (2026-12-27, docs/features/agent-step-line.md) The end of a chat while its agent works, as on the Mac (`AgentPaneWorkingView`): the pen
//  runs, and beside it one sentence says what the agent does and for how long. A press opens the steps above it.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct WorkLine: View {
    let work: PhoneWork
    /// Whether the steps are open. Nil: there are none to open.
    var isOpen: Bool?
    var press: () -> Void = {}

    var body: some View {
        switch work {
        case .waits(let words): WorkingLine(text: words).font(.subheadline).soft().frame(minHeight: 44)
        case .turn(let work, let what): TurnLine(work: work, what: what, isOpen: isOpen, press: press)
        }
    }
}

private struct TurnLine: View {
    let work: AgentStepLine.Work
    let what: String
    let isOpen: Bool?
    let press: () -> Void
    @State private var line = AgentStepLine()
    @State private var shown: AgentStepLine.Shown?
    @State private var clock: String?
    @State private var last: [String] = []
    /// `what`, as it was when the words came: "Working" would flash up before a step is named.
    @State private var inShort = ""
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private var isStill: Bool { shown?.isStill ?? false }
    /// At the largest letters the pen's own hand would leave the page: there it says in plain words what it does.
    private var isByHand: Bool { shown?.isByHand == true && !textSize.isAccessibilitySize }
    private var opens: Bool { isOpen != nil && !isStill }

    var body: some View {
        Button(action: press) {
            HStack(spacing: 10) {
                InkLine(color: .ink, line: 2.2, isStill: isStill).frame(width: 44, height: 16)
                    .overlay(alignment: .trailing) { Circle().fill(Color.signal).frame(width: 6, height: 6).offset(x: 3) }
                HStack(spacing: 4) {
                    words
                    Group {
                        if let clock { Text(clock).monospacedDigit().font(.small).fixedSize().padding(.leading, 2).transition(.opacity) }
                        if opens { PenMark(.next, side: 12, weight: 2.8).rotationEffect(.degrees(isOpen == true ? 90 : 0)).padding(.leading, 2).transition(.opacity) }
                    }
                    // (They stand behind the new words at once: sliding there they went through the old ones.)
                    .animation(nil, value: [shown?.sentence ?? "", clock == nil ? "" : "clock"])
                }
                .foregroundStyle(isByHand || isStill ? Color.ink : .inkSoft)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .allowsHitTesting(opens)
        .accessibilityRemoveTraits(opens ? [] : .isButton)
        // VoiceOver hears what the agent does, not the playful words nor the ticking seconds.
        .accessibilityLabel(said)
        .accessibilityHint(!opens ? "" : isOpen == true ? "Hides the steps" : "Shows the steps")
        .accessibilityIdentifier("working")
        .onAppear { _ = look(isFirst: true) }
        .task(id: work) {
            while !Task.isCancelled {
                let again = look()
                try? await Task.sleep(for: .seconds(max(0.02, again.timeIntervalSinceNow)))
            }
        }
    }

    private var said: String { shown.map { $0.isByHand ? AgentStepWords.capitalized(inShort) : $0.sentence } ?? "" }

    @ViewBuilder private var words: some View {
        if let shown {
            if isByHand {
                Slot(text: shown.verb).font(.custom("Noteworthy-Bold", size: 17, relativeTo: .body)).fontDesign(nil).fixedSize(horizontal: true, vertical: false)
            } else if textSize.isAccessibilitySize {
                // (Always as high as two lines: the page above it would go up and down with every sentence.)
                ZStack(alignment: .leading) {
                    Text(verbatim: "A\nA").hidden().accessibilityHidden(true)
                    if shown.more > 0 {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: [shown.verb, shown.rest].filter { !$0.isEmpty }.joined(separator: " ")).lineLimit(1)
                            Text(shown.others(isShort: true)).lineLimit(1).minimumScaleFactor(0.6)
                        }
                    } else {
                        Text(said).lineLimit(2).multilineTextAlignment(.leading).contentTransition(.opacity)
                    }
                }
                .padding(.bottom, 6)
            } else {
                // The start stays while only the name after it changes. Where there is little room "the web for" goes, and a long name is cut.
                // (With others beside it there can be room for a letter or two of the name: one text then, cut at its end.)
                let isWhole = shown.more > 0
                let start = [shown.verb, width == .regular ? shown.link : "", isWhole ? shown.rest : ""].filter { !$0.isEmpty }.joined(separator: " ")
                if !start.isEmpty { Slot(text: start).fixedSize(horizontal: !isWhole && !shown.rest.isEmpty, vertical: false).layoutPriority(1) }
                if !isWhole, !shown.rest.isEmpty { Slot(text: shown.rest) }
                // (How many more there are stays whole: the name is cut.)
                if shown.more > 0 { Slot(text: shown.others(isShort: width != .regular)).fixedSize().layoutPriority(2).transition(.opacity).animation(nil, value: shown.sentence) }
            }
        }
    }

    /// Says when to look again.
    private func look(isFirst: Bool = false) -> Date {
        let now = Date()
        let (new, again) = line.look(at: now, work, holding: AgentPaneWorkingWords.holdSeconds) {
            let next = Self.next(after: last)
            last = (last + [next]).suffix(8)
            return next
        }
        if new != shown || what != "working" { inShort = what }
        let time = new.clock(at: now)
        if new != shown || (time == nil) != (clock == nil) {
            withAnimation(isFirst ? nil : isCalm ? .fade : .easeOut(duration: 0.24)) { (shown, clock) = (new, time) }
        } else if time != clock {
            clock = time
        }
        return again
    }

    /// One that leaves room for what stands beside it.
    private static func next(after last: [String]) -> String {
        for _ in 0..<20 {
            let phrase = AgentPaneWorkingWords.next(avoiding: last)
            if phrase.count <= 22 { return phrase }
        }
        return "Inking\u{2026}"
    }
}

/// Words that change in their place: the old ones go up and fade, the new ones come in from below.
private struct Slot: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        ZStack(alignment: .leading) {
            Text(verbatim: text).lineLimit(1).truncationMode(.tail).id(text)
                .transition(isCalm ? .opacity : .asymmetric(insertion: .offset(y: 9).combined(with: .opacity), removal: .offset(y: -9).combined(with: .opacity).animation(.easeOut(duration: 0.12))))
        }
    }
}
