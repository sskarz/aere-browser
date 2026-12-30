//
//  ChangeAskView.swift
//  Aere Agents
//
//  (2026-12-29, docs/features/project-changes.md) An agent wants a tool or a skill for its project, or other instructions or models. All of
//  what a yes does is on the page, as on the Mac's card (`AgentProjectChangeCard`), with a field for each key a tool needs. A key goes
//  to that Mac with the yes and is kept nowhere here.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ChangeAskView: View {
    let change: AgentProjectChange
    let isOff: Bool
    let phase: AskScreen.Phase
    let fits: AskFits
    let yes: ([String: String]) -> Void
    let no: () -> Void
    /// What `AskScreen` calls its two buttons.
    static let yes = "yes"
    @State private var keys: [String: String] = [:]
    @AppStorage(Owner.key) private var asksOwner = true

    private var typed: [String: String] {
        Dictionary(change.keys.map { ($0, (keys[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        WritingPage {
            VStack(alignment: .leading, spacing: 15) {
                Text(verbatim: change.question).font(.display).fontDesign(.serif).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if let tool = change.tool {
                    CodeView(text: tool.target)
                    if tool.isProgram { Text("A program that runs on your Mac").font(.subheadline).soft() }
                    ForEach(tool.keys, id: \.self) { name in KeyField(name: name, hint: change.hint(forKey: name), text: Binding { keys[name] ?? "" } set: { keys[name] = $0 }) }
                }
                if let skill = change.skill {
                    Text(verbatim: skill.summary)
                    Text(verbatim: skill.text).font(.subheadline).soft()
                }
                if let instructions = change.instructions {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Instructions").font(.subheadline).soft()
                        ForEach(Array(instructions.shortLines.enumerated()), id: \.offset) { _, one in line(one) }
                    }
                }
                ForEach(Array((change.models ?? []).enumerated()), id: \.offset) { _, model in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: model.title).font(.subheadline).soft()
                        Text("\(Text(verbatim: model.old).strikethrough().foregroundStyle(Color.signal))  \u{2192}  \(Text(verbatim: model.new).bold())")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(model.title) \(model.new) instead of \(model.old)")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fits.content = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        // There may be more of it than shows.
        .scrollIndicatorsFlash(onAppear: true)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AskBar {
                Button { yes(typed) } label: { AskButton(key: Self.yes, words: change.yes, icon: asksOwner ? .face : nil, phase: phase) }.buttonStyle(.inkPrimary).disabled(typed.values.contains(""))
                Button(action: no) { AskButton(key: AgentChatQuestion.skipID, words: change.no, phase: phase, color: .signal, isNo: true).frame(maxWidth: .infinity) }.buttonStyle(.word)
            }
            .disabled(isOff)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fits.buttons = $0 }
        }
    }

    @ViewBuilder private func line(_ line: AgentProjectChange.Line) -> some View {
        // (An empty line that comes or goes is a change too.)
        let words = Text(verbatim: line.text.isEmpty ? " " : line.text)
        switch line.kind {
        case .same: words.soft()
        case .gone: words.strikethrough().foregroundStyle(Color.signal).accessibilityLabel("Goes: \(line.text)")
        case .new: words.bold().accessibilityLabel("New: \(line.text)")
        }
    }
}

private struct KeyField: View {
    let name: String
    let hint: String
    @Binding var text: String
    @FocusState private var isWriting: Bool

    var body: some View {
        WritingBox(hint: hint, text: $text, lines: 1...1, isSecret: true, isWriting: $isWriting, place: "key.\(name)", send: { isWriting = false }).textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}
