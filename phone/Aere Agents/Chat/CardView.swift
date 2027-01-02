//
//  CardView.swift
//  Aere Agents
//
//  Aere's own cards in a chat (`RemoteCard`). A thread's question is only named here: it is read whole and answered on its own
//  card (`AskStage`).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct CardView: View {
    let card: RemoteCard
    /// The same in words, for a kind this app doesn't know.
    let words: String
    let link: PhoneLink
    let project: UUID
    let chat: UUID
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        switch card.kind {
        case .permission(let thread, let title, let tool, let answer, let isHeld): waiting(thread, title, isHeld ? "Held back: \(tool)" : tool, answer)
        case .question(let thread, let title, let question, let answer): waiting(thread, title, question.text, answer)
        case .plan(let steps): plan(steps)
        case .answered(let answers):
            VStack(alignment: .leading, spacing: 6) {
                Text("You answered").font(.small).soft()
                ForEach(Array(answers.enumerated()), id: \.offset) { _, answer in
                    Text(answer.topic).font(.subheadline).soft()
                    Text(answer.line).bold()
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
        case .artifact(let artifact): ArtifactRow(card: artifact, words: words, link: link, project: project, chat: chat)
        case .away(let summary): AwayLine(summary: summary)
        case .change(let words, let state): ChangeLine(words: words, state: state, link: link, chat: chat, card: card.id)
        // (What goes between the coordinator and its threads is a `NoteLine`.)
        case .started, .report, .wrote, .reportedBack, .other: NoticeView(text: words)
        }
    }

    @ViewBuilder private func waiting(_ thread: UUID, _ title: String, _ what: String, _ answer: String?) -> some View {
        if let answer {
            NoticeView(text: "\(title): \(what)\n\(answer)")
        } else {
            AskCard(title: title, line: what, asking: Asking(mac: link.id, project: project, chat: thread, place: "card \(card.id)"))
        }
    }

    private func plan(_ steps: [RemoteCard.Step]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Its plan").font(.small).soft()
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title).bold()
                        BlocksView(text: step.task).font(.subheadline).soft()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let started = step.started { Text(started).font(.small).soft() } else { Button("Start") { press(RemoteCard.start(index)) }.buttonStyle(.inkSmall) }
                }
            }
            if steps.filter({ $0.started == nil }).count > 1 { Button("Start All") { press(RemoteCard.startAll) }.buttonStyle(.inkPrimary) }
            if let problem { Text(problem).font(.subheadline).foregroundStyle(Color.signal) }
        }
        .padding(15)
        .paperCard()
        .disabled(isSending)
    }

    private func press(_ action: String) {
        isSending = true
        problem = nil
        Task {
            problem = await link.press { .card(id: $0, chat: chat, card: card.id, action: action, words: nil) }
            isSending = false
        }
    }
}

/// Words in a quiet line that open something.
enum QuietLine {
    static func make(_ words: inout AttributedString, _ address: URL?) {
        words.link = address
        words.foregroundColor = Color.ink
        words.underlineStyle = .single
    }
}

/// (Beta 60, a7 Option B) Compact Folded Away Catch-Up Pill that expands smoothly into a scannable bulleted breakdown.
private struct AwayLine: View {
    let summary: AwaySummary
    @State private var isExpanded = false
    @State private var showsAll = false
    @Environment(\.refs) private var refs
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var isCalm
    private static let maxBullets = 8

    var body: some View {
        let bullets = summary.bullets
        let shown = showsAll ? bullets : Array(bullets.prefix(Self.maxBullets))
        let remaining = bullets.count - shown.count
        VStack(spacing: 8) {
            Button {
                withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    if summary.needsAttention {
                        Circle().fill(Color.signal).frame(width: 6, height: 6).accessibilityHidden(true)
                    }
                    Text(summary.pillTitle)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    PenMark(.next, side: 10, weight: 2.6)
                        .foregroundStyle(Color.inkSoft)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(Color.ink.opacity(0.06), in: .capsule)
                .overlay(Capsule().stroke(Color.inkSoft.opacity(isExpanded ? 0.35 : 0.2), lineWidth: 1))
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.press)
            .accessibilityLabel(summary.pillTitle)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? "Hides updates from while you were away" : "Shows updates from while you were away")

            if isExpanded {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(shown) { bullet in
                        let rowContent = HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle()
                                .fill(bullet.state == .waiting || bullet.state == .failed ? Color.signal : .inkSoft)
                                .frame(width: 5.5, height: 5.5)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                                .accessibilityHidden(true)
                            Text(bulletLine(bullet))
                                .font(.subheadline)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if refs.has(bullet.thread), let url = PhoneRefs.address(of: bullet.thread) {
                            Button { openURL(url) } label: { rowContent.contentShape(.rect) }
                                .buttonStyle(.pressRow)
                                .accessibilityLabel(bullet.accessibilityLine)
                        } else {
                            rowContent
                        }
                    }
                    if remaining > 0 {
                        Button("+\(remaining) more") {
                            withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { showsAll = true }
                        }
                        .font(.small.weight(.semibold))
                        .foregroundStyle(Color.signal)
                        .buttonStyle(.press)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperCard()
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func bulletLine(_ bullet: AwaySummary.Bullet) -> AttributedString {
        var result = AttributedString()
        var word = AttributedString(bullet.stateWord)
        word.inlinePresentationIntent = .stronglyEmphasized
        word.foregroundColor = bullet.state == .waiting || bullet.state == .failed ? Color.signal : Color.ink
        result.append(word)
        if !bullet.label.isEmpty {
            var label = AttributedString(" \u{00B7} \(bullet.label)")
            label.inlinePresentationIntent = .stronglyEmphasized
            label.foregroundColor = Color.inkSoft
            result.append(label)
        }
        var detail = AttributedString(" \u{2014} \(PhoneText.plainPreview(bullet.detail))")
        detail.foregroundColor = Color.inkSoft
        result.append(detail)
        return result
    }
}

/// (Beta 60, a8 Option A) Quiet single-line Whisper Fold Line for resolved permission history entries.
struct PermissionHistoryLine: View {
    let items: [PermissionHistory.Item]
    let link: PhoneLink
    let project: UUID
    @State private var isExpanded = false
    @Environment(\.refs) private var refs
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let hasDenial = PermissionHistory.hasDenial(in: items)
        let summary = PermissionHistory.summaryLine(for: items)
        let tone: Color = hasDenial ? Color.signal.opacity(0.88) : .inkSoft
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isExpanded.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(summary)
                        .font(.footnote.weight(hasDenial ? .medium : .regular))
                        .foregroundStyle(tone)
                        .lineLimit(1)
                    PenMark(.next, side: 9.5, weight: 2.6)
                        .foregroundStyle(tone)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 0.5 }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityLabel(summary)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? "Hides permission details" : "Shows permission details")

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.answer)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(item.decision == .denied ? Color.signal : .inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.detailLine)
                                .font(.footnote)
                                .foregroundStyle(Color.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let thread = item.thread, refs.has(thread), let url = PhoneRefs.address(of: thread) {
                                Button("View") { openURL(url) }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.signal)
                                    .buttonStyle(.press)
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperCard()
                .transition(.opacity)
            }
        }
    }
}

/// Something waits for the person; a press shows all of it.
struct AskCard: View {
    let title: String
    let line: String
    let asking: Asking
    private let app = AppModel.shared

    var body: some View {
        Button { app.ask(asking) } label: {
            HStack(spacing: 12) {
                NeedDot()
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.semibold)
                    if !line.isEmpty { Text(line).font(.subheadline).soft().lineLimit(3) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                PenMark(.next, side: 15).soft()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .onInk()
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .place(asking.place)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Needs you. Shows all of it")
    }
}

/// The same for what only the Mac can answer.
struct NeedNote: View {
    let title: String
    let line: String

    var body: some View {
        HStack(spacing: 12) {
            NeedDot()
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.semibold)
                Text(line).font(.subheadline).soft()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .onInk()
        .accessibilityElement(children: .combine)
    }
}
