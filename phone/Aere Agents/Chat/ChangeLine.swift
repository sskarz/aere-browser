//
//  ChangeLine.swift
//  Aere Agents
//
//  (2026-12-29, docs/features/project-changes.md) What an agent changed about its project, in a quiet line of its chat, with Undo.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct ChangeLine: View {
    let words: String
    let state: AgentProjectChange.State
    let link: PhoneLink
    let chat: UUID
    let card: String
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(verbatim: words).foregroundStyle(state == .failed ? Color.signal : .inkSoft).contentTransition(.opacity).fixedSize(horizontal: false, vertical: true)
                if state == .working { LoopMark(side: 16).accessibilityHidden(true) }
                if state == .done {
                    Button("Undo", action: undo).buttonStyle(.word).opacity(isSending ? 0.4 : 1).disabled(isSending || !link.isOn).accessibilityLabel("Undo: \(words)").transition(.opacity)
                }
            }
            .frame(minHeight: 44)
            if let problem { Text(verbatim: problem).foregroundStyle(Color.signal).transition(.opacity) }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.fade, value: state)
        .animation(.fade, value: problem)
    }

    private func undo() {
        isSending = true
        problem = nil
        Task {
            problem = await link.press { .card(id: $0, chat: chat, card: card, action: RemoteCard.undo, words: nil) }
            isSending = false
        }
    }
}
