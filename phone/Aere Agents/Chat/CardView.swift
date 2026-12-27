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
    @Environment(AppModel.self) private var app
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        switch card.kind {
        case .started(let thread, let label, let title):
            Button { app.openThread(thread, of: project, on: link.id) } label: {
                HStack(spacing: 12) {
                    if !label.isEmpty { Text(label).font(.footnote.weight(.heavy)).padding(.horizontal, 7).padding(.vertical, 3).background(Color.ink.opacity(0.09), in: .rect(cornerRadius: 7, style: .continuous)) }
                    Text(title).bold().multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    state(of: thread)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .frame(minHeight: 50)
                .background { RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.card).strokeBorder(Color.line, lineWidth: 2) }
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
        case .report(let thread, let from, let text, let how):
            VStack(alignment: .leading, spacing: 8) {
                Text(how.map { "\(from), \($0.lowercased())" } ?? from).font(.small).soft()
                BlocksView(text: text)
                if let thread { Button("Open Thread") { app.openThread(thread, of: project, on: link.id) }.buttonStyle(.inkSmall) }
            }
            .padding(15)
            .paperCard()
        case .permission(let thread, let title, let tool, let answer): waiting(thread, title, tool, answer)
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
        case .wrote(let thread, let name, let text):
            Text(QuietLine.text([(text == nil ? "Forwarded your message to " : "Wrote to ", nil), (name, link.thread(thread) == nil ? nil : thread), (text.map { ": \($0)" } ?? "", nil)]))
                .font(.subheadline).soft().lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
        case .other: NoticeView(text: words)
        }
    }

    @ViewBuilder private func waiting(_ thread: UUID, _ title: String, _ what: String, _ answer: String?) -> some View {
        if let answer {
            NoticeView(text: "\(title): \(what)\n\(answer)")
        } else {
            AskCard(title: title, line: what, asking: Asking(mac: link.id, project: project, chat: thread, place: "card \(card.id)"))
        }
    }

    /// How that thread is now, not when it was started. That it works is said in the lists: here only the chat's own work moves.
    @ViewBuilder private func state(of thread: UUID) -> some View {
        switch link.isFresh ? link.thread(thread)?.group : nil {
        case "needsYou": NeedDot()
        case "review": PenMark(.check, side: 18).foregroundStyle(Color.good)
        default: PenMark(.next, side: 14).opacity(0.5)
        }
    }

    private func plan(_ steps: [RemoteCard.Step]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Its plan").font(.small).soft()
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title).bold()
                        Text(step.task).font(.subheadline).soft()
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

/// Quiet words, some of which open a thread.
enum QuietLine {
    static func text(_ pieces: [(words: String, thread: UUID?)]) -> AttributedString {
        pieces.reduce(into: AttributedString()) { line, piece in
            var words = AttributedString(piece.words)
            if let thread = piece.thread { make(&words, PhoneRefs.address(of: thread)) }
            line.append(words)
        }
    }

    static func make(_ words: inout AttributedString, _ address: URL?) {
        words.link = address
        words.foregroundColor = Color.ink
        words.underlineStyle = .single
    }
}

/// What is new since the person was last at that Mac: a wavy line across the chat, and below it what the threads did.
private struct AwayLine: View {
    let summary: AwaySummary
    @State private var showsAll = false
    @Environment(\.refs) private var refs
    @Environment(\.openURL) private var openURL
    private static let most = 4, all = URL(string: "aere-all:")

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 13) {
                wave
                Text("New \u{00B7} you were away \(summary.away)").font(.system(.footnote, design: .rounded, weight: .heavy)).foregroundStyle(Color.signal).fixedSize()
                wave
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityAddTraits(.isHeader)
            Text(line).font(.subheadline).soft().multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .environment(\.openURL, OpenURLAction { url in
            if url == Self.all { withAnimation(.fade) { showsAll = true } } else { openURL(url) }
            return .handled
        })
    }

    private var line: AttributedString {
        summary.pieces(showing: showsAll ? .max : Self.most).reduce(into: AttributedString()) { line, piece in
            var words = AttributedString(piece.string)
            switch piece {
            case .bold: words.inlinePresentationIntent = .stronglyEmphasized
            case .text: break
            // (One that was deleted since is only words.)
            case .part(let part, _): if refs.has(part.thread) { QuietLine.make(&words, PhoneRefs.address(of: part.thread)) }
            case .more: QuietLine.make(&words, Self.all)
            }
            line.append(words)
        }
    }

    private var wave: some View { Wave().stroke(Color.signal.opacity(0.7), style: .init(lineWidth: 1.6, lineCap: .round)).frame(height: 8).accessibilityHidden(true) }
}

/// A pen line that goes up and down in even waves.
nonisolated private struct Wave: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            guard rect.width > 8 else { return }
            let count = max(1, (rect.width / 7).rounded()), step = rect.width / count
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            for wave in 0..<Int(count) {
                let x = rect.minX + CGFloat(wave) * step
                path.addQuadCurve(to: CGPoint(x: x + step, y: rect.midY), control: CGPoint(x: x + step / 2, y: rect.midY + (wave.isMultiple(of: 2) ? -4 : 4)))
            }
        }
    }
}

/// Something waits for the person; a press shows all of it.
struct AskCard: View {
    let title: String
    let line: String
    let asking: Asking
    @Environment(AppModel.self) private var app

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
        .accessibilityHint("Needs you. Shows exactly what it asks")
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
