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
            Button { app.path.append(.chat(mac: link.id, project: project, thread)) } label: {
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
            .opens(.chat(mac: link.id, project: project, thread))
        case .report(let thread, let from, let text, let how):
            VStack(alignment: .leading, spacing: 8) {
                Text(how.map { "\(from), \($0.lowercased())" } ?? from).font(.small).soft()
                BlocksView(text: text)
                if let thread { Button("Open Thread") { app.path.append(.chat(mac: link.id, project: project, thread)) }.buttonStyle(.inkSmall).opens(.chat(mac: link.id, project: project, thread)) }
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

    /// How that thread is now, not when it was started.
    @ViewBuilder private func state(of thread: UUID) -> some View {
        switch link.thread(thread)?.group {
        case "working": InkLine().frame(width: 44, height: 14)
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
