//
//  EntryView.swift
//  Aere Agents
//
//  One entry of a chat: a message, an answer, the steps an agent took, one of Aere's cards.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct EntryView: View {
    let entry: RemoteEntry
    let link: PhoneLink
    let project: UUID
    let chat: UUID
    @Environment(AppModel.self) private var app

    private var media: ChatMedia { ChatMedia(link: link, chat: chat) }

    var body: some View {
        switch entry.kind {
        case "user":
            if let agent = PhoneText.agentBefore(entry) { FromEarlier(agent: agent, text: entry.text, link: link, chat: chat) }
            else if let label = PhoneText.thread(sending: entry) { FromThread(label: label, text: entry.text, link: link) }
            else if let from = entry.from {
                VStack(alignment: .leading, spacing: 4) {
                    Text("From \(from)").font(.small).soft()
                    BlocksView(text: entry.text) { app.acts(for: entry.text) }
                }
            } else {
                let sent = media.isShown ? entry.media ?? [] : []
                let note = ([entry.context].compactMap { $0 } + PhoneText.files(of: entry, showsMedia: media.isShown)).joined(separator: ", ")
                VStack(alignment: .trailing, spacing: 8) {
                    if !sent.isEmpty { MediaView(names: sent.map(PhoneMediaName.init), from: media, isTrailing: true).padding(.leading, 50) }
                    if sent.isEmpty || !entry.text.isEmpty || !note.isEmpty { Bubble(text: entry.text, note: note) }
                }
            }
        case "agent": BlocksView(text: entry.text, isStreaming: entry.isStreaming ?? false, media: media) { app.acts(for: entry.text) }
        case "activity": ActivityView(entry: entry, media: media)
        case "card":
            if let card = RemoteCard(entry) { CardView(card: card, words: entry.text, link: link, project: project, chat: chat) } else { NoticeView(text: entry.text) }
        // A notice, and anything a newer Aere adds: its words.
        default: NoticeView(text: entry.text, isProblem: entry.isProblem ?? false)
        }
    }
}

/// What a thread wrote to the coordinator. The Mac's line for it (`ProjectNoteLine`).
private struct FromThread: View {
    let label: String
    let text: String
    let link: PhoneLink
    @State private var isOpen = false
    @Environment(\.refs) private var refs

    var body: some View {
        let thread = refs.thread(label), all = PhoneText.visible(text), line = RemoteNames.oneLine(all)
        Text(QuietLine.text([(thread.flatMap(link.thread)?.title ?? label, thread), (": \(isOpen ? all : line)", nil)]))
            .font(.subheadline).soft().lineLimit(isOpen || line == all ? nil : 4).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            // (A press on the name opens the thread.)
            .onTapGesture { if isOpen || line != all { withAnimation(.snappy) { isOpen.toggle() } } }
            .accessibilityAction(named: isOpen ? "Show less" : "Show the whole message") { isOpen.toggle() }
    }
}

/// The chat went on from one with another agent: the way there. Where that one is gone, what the agent was told about it.
struct FromEarlier: View {
    let agent: String
    let text: String
    let link: PhoneLink
    let chat: UUID
    @State private var isOpen = false
    @Environment(AppModel.self) private var app

    var body: some View {
        let earlier = link.chats[chat]?.state.earlier ?? link.earlier(of: chat)?.chat
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if let earlier { app.path.append(.chat(mac: link.id, project: RemoteWire.noProject, earlier)) } else { withAnimation(.snappy) { isOpen.toggle() } }
            } label: {
                HStack(spacing: 8) {
                    if let kind = link.agents?.first(where: { $0.name == agent })?.kind { AgentMark(kind: kind, side: 17) }
                    Text("From your chat with \(agent)").multilineTextAlignment(.leading)
                    PenMark(.next, side: 12, weight: 2.8).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.press)
            .accessibilityHint(earlier != nil ? "Opens it" : isOpen ? "Hides what the agent was told" : "Shows what the agent was told")
            .frame(maxWidth: .infinity)
            if isOpen, earlier == nil { BlocksView(text: text) }
        }
        .font(.subheadline)
        .soft()
    }
}

/// What the person wrote.
struct Bubble: View {
    let text: String
    var note = ""
    /// What holding it offers. Nil or empty: what every message does.
    var acts: (() -> [HoldAct])?
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(verbatim: text)
            if !note.isEmpty { Label(note, systemImage: "paperclip").font(.small).opacity(0.75).lineLimit(2) }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .foregroundStyle(Color.card)
        .background(Color.ink, in: shape)
        .holds {
            let own = acts?() ?? []
            return own.isEmpty ? app.acts(for: text) : own
        }
        .padding(.leading, 50)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 17, bottomLeadingRadius: 17, bottomTrailingRadius: 5, topTrailingRadius: 16, style: .continuous)
    }
}

struct NoticeView: View {
    let text: String
    var isProblem = false
    var body: some View {
        Text(verbatim: text).font(.subheadline).foregroundStyle(isProblem ? Color.signal : .inkSoft).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The steps in one line; a press shows each.
private struct ActivityView: View {
    let entry: RemoteEntry
    let media: ChatMedia
    @State private var isOpen = false

    private var tools: [RemoteTool] { entry.activity?.tools ?? [] }
    private var isRunning: Bool { entry.activity?.isRunning ?? false }
    /// Nothing of it worked, or the person said no (to a plan: no failure either): no check mark then.
    private var mark: PenIcon {
        guard !tools.isEmpty, tools.allSatisfy({ $0.status == "failed" }) else { return .check }
        return tools.contains(where: \.isFailure) ? .close : .stop
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { isOpen.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if isRunning { LoopMark(side: 15).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 } } else { PenMark(mark, side: 15, weight: 2.8).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 } }
                    Text(PhoneText.activity(entry)).multilineTextAlignment(.leading).lineLimit(isOpen ? nil : 2)
                    if !tools.isEmpty { PenMark(.next, side: 12, weight: 2.8).rotationEffect(.degrees(isOpen ? 90 : 0)).alignmentGuide(.firstTextBaseline) { $0[.bottom] } }
                }
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(tools.isEmpty)
            .accessibilityHint(tools.isEmpty ? "" : isOpen ? "Hides the steps" : "Shows the steps")
            if isOpen {
                VStack(alignment: .leading, spacing: 9) {
                    if let dropped = entry.activity?.dropped, dropped > 0 { Text("\(dropped) earlier steps are on the Mac") }
                    ForEach(tools) { StepView(tool: $0, media: media) }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Color.line).frame(width: 2) }
            }
        }
        .font(.subheadline)
        .soft()
    }
}

private struct StepView: View {
    let tool: RemoteTool
    let media: ChatMedia

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(PhoneText.step(tool)).foregroundStyle(tool.isFailure ? Color.signal : .inkSoft)
            if tool.title != PhoneText.step(tool), !tool.title.isEmpty {
                Text(verbatim: tool.title).font(.system(.caption, design: .monospaced)).fontDesign(.monospaced).lineLimit(4).textSelection(.enabled)
            }
            ForEach(Array((tool.changes ?? []).enumerated()), id: \.offset) { _, change in
                DiffView(path: change.path, lines: PhoneDiffLine.lines(change), most: 30)
            }
            if let output = PhoneText.output(tool) {
                Text(verbatim: output).font(.system(.caption, design: .monospaced)).fontDesign(.monospaced).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(11).background(Color.codeBack, in: .rect(cornerRadius: 11))
                    .accessibilityLabel("It printed: \(output)")
            }
            if media.isShown, let made = tool.media, !made.isEmpty { MediaView(names: made.map(PhoneMediaName.init), from: media) }
        }
    }
}

/// `most`: only so many lines, for a step that is over. Nil: all of it.
struct DiffView: View {
    let path: String
    let lines: [PhoneDiffLine]
    var most: Int?

    var body: some View {
        let shown = lines.prefix(most ?? .max)
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: path).font(.system(.caption, design: .monospaced, weight: .bold)).fontDesign(.monospaced)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(line.kind == .added ? "+" : line.kind == .removed ? "\u{2212}" : " ").accessibilityLabel(line.kind == .added ? "Added" : line.kind == .removed ? "Removed" : "")
                        Text(verbatim: line.text.isEmpty ? " " : line.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(line.kind == .added ? Color.good : line.kind == .removed ? .signal : .inkSoft)
                }
                if shown.count < lines.count { Text("\(lines.count - shown.count) more lines on the Mac").font(.small) }
            }
            .font(.system(.caption, design: .monospaced)).fontDesign(.monospaced)
            .padding(11)
            .background(Color.codeBack, in: .rect(cornerRadius: 11))
        }
    }
}
