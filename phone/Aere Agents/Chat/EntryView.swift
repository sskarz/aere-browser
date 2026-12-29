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
    /// "Stopped." right below what the person wrote.
    var isUnder = false
    /// The steps under way: the line at the end of the chat says them.
    var isLive = false
    private let app = AppModel.shared

    private var media: ChatMedia { ChatMedia(link: link, chat: chat) }

    var body: some View {
        switch entry.kind {
        case "user":
            if let before = PhoneText.agentBefore(entry) {
                let shown = link.chats[chat]
                PickUpLine(before: before, now: PhoneText.agentAfter(entry, in: shown?.entries ?? [], now: shown?.state.agentName),
                           told: PhoneText.pickUp(entry)?.rows() ?? [], earlier: shown?.state.earlier.map { .chat(mac: link.id, project: RemoteWire.noProject, $0) })
            } else if let from = entry.from, from != PhoneChatRow.forwarded {
                VStack(alignment: .leading, spacing: 4) {
                    Text("From \(RemoteEntry.senderName(from))").font(.small).soft()
                    BlocksView(text: entry.text) { app.acts(for: entry.text) }
                }
            } else {
                let sent = media.isShown ? entry.media ?? [] : []
                let note = ([entry.context].compactMap { $0 } + PhoneText.files(of: entry, showsMedia: media.isShown)).joined(separator: ", ")
                VStack(alignment: .trailing, spacing: 8) {
                    if !sent.isEmpty { MediaView(names: sent.map(PhoneMediaName.init), from: media, isTrailing: true).padding(.leading, 50) }
                    if sent.isEmpty || !entry.text.isEmpty || !note.isEmpty { Bubble(text: entry.text, note: note) }
                    if entry.from != nil { Text("Forwarded by the coordinator").font(.small).soft() }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        case "agent": BlocksView(text: entry.text, isStreaming: entry.isStreaming ?? false, media: media) { app.acts(for: entry.text) }
        case "activity": ActivityView(entry: entry, media: media, isLive: isLive)
        case "card":
            if let card = RemoteCard(entry) { CardView(card: card, words: entry.text, link: link, project: project, chat: chat) } else { NoticeView(text: entry.text) }
        // With the air a line of steps has: the space around it is the same.
        case "notice" where PhoneText.savedSteps(entry) != nil: NoticeView(text: entry.text).padding(.vertical, NoteLine.air)
        // A notice, and anything a newer Aere adds: its words.
        default: NoticeView(text: entry.text, isProblem: entry.isProblem ?? false, isUnder: isUnder)
        }
    }
}

extension EnvironmentValues {
    /// The entries whose steps are open in this chat.
    @Entry var openSteps: Binding<Set<Int>> = .constant([])
    /// The color of the project's stamp. Nil: it has none, or this is no project.
    @Entry var stampColor: Color?
}

/// What the person wrote, on paper in the project's color as on the Mac. A long one is folded.
struct Bubble: View {
    let text: String
    var note = ""
    /// What holding it offers. Nil or empty: what every message does.
    var acts: (() -> [HoldAct])?
    @State private var isOpen = false
    private let app = AppModel.shared
    @Environment(\.stampColor) private var stamp
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.unfolding) private var unfolding
    @Environment(\.chatRow) private var chatRow

    private func unfold() {
        // Opened it goes on where the button was. Folded its beginning has to come up: the button stood below all of it.
        if let chatRow { unfolding?.starts?(chatRow, isOpen) }
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isOpen.toggle() }
    }

    var body: some View {
        let folded = PhoneText.folded(text)
        VStack(alignment: .leading, spacing: 6) {
            if !text.isEmpty { Text(verbatim: isOpen ? text : folded?.shown ?? text).lineSpacing(3) }
            if let folded {
                Button { unfold() } label: {
                    Text(isOpen ? "Show less" : folded.hiddenLines > 0 ? "Show \(folded.hiddenLines) more \(folded.hiddenLines == 1 ? "line" : "lines")" : "Show all").frame(minHeight: 44).contentShape(.rect)
                }
                // (The bubble's own edge is room enough around the words.)
                .buttonStyle(.press).font(.small).soft().padding(.vertical, -8)
            }
            if !note.isEmpty { Label(note, systemImage: "paperclip").font(.small).soft().lineLimit(2) }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .foregroundStyle(Color.ink)
        .background((stamp ?? .ink).opacity(stamp == nil ? (scheme == .dark ? 0.12 : 0.07) : scheme == .dark ? 0.2 : 0.09), in: .rect(cornerRadius: 18, style: .continuous))
        .holds {
            let own = acts?() ?? []
            return own.isEmpty ? app.acts(for: text) : own
        }
        .padding(.leading, 44)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct NoticeView: View {
    let text: String
    var isProblem = false
    var isUnder = false
    var body: some View {
        Text(verbatim: text).font(.subheadline).foregroundStyle(isProblem ? Color.signal : .inkSoft).multilineTextAlignment(isUnder ? .trailing : .leading).frame(maxWidth: .infinity, alignment: isUnder ? .trailing : .leading)
    }
}

/// The steps in one line; a press shows each. It stands still: what works is said at the end of the chat, and while that is these steps,
/// here is only their list.
private struct ActivityView: View {
    let entry: RemoteEntry
    let media: ChatMedia
    let isLive: Bool
    @Environment(\.openSteps) private var openSteps
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.unfolding) private var unfolding
    @Environment(\.chatRow) private var chatRow

    private var tools: [RemoteTool] { entry.activity?.tools ?? [] }
    private var isOpen: Bool { openSteps.wrappedValue.contains(entry.id) }
    /// Nothing of it worked. (A plan the person said no to is no failure.)
    private var isFailure: Bool { !tools.isEmpty && tools.allSatisfy { $0.status == "failed" } && tools.contains(where: \.isFailure) }

    private func unfold() {
        guard !tools.isEmpty else { return }
        if let chatRow { unfolding?.starts?(chatRow, !isOpen) }
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { openSteps.wrappedValue.formSymmetricDifference([entry.id]) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !isLive { line.transition(.opacity) }
            if isOpen, !tools.isEmpty {
                StepsView(steps: [entry], media: media)
                    .padding(.leading, 14)
                    .overlay(alignment: .leading) { Capsule().fill(Color.inkSoft.opacity(0.35)).frame(width: 1.4) }
                    .padding(.leading, 5)
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        .font(.subheadline)
        .soft()
        .animation(.fade, value: PhoneText.activity(entry))
        .animation(.fade, value: isLive)
    }

    private var line: some View {
        Button { unfold() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if !tools.isEmpty { PenMark(.next, side: 12, weight: 2.8).rotationEffect(.degrees(isOpen ? 90 : 0)).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 } }
                Text(PhoneText.activity(entry)).multilineTextAlignment(.leading).lineLimit(isOpen ? nil : 2).contentTransition(.opacity)
            }
            .foregroundStyle(isFailure ? Color.signal : .inkSoft)
            .padding(.vertical, NoteLine.air)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .allowsHitTesting(!tools.isEmpty)
        .accessibilityRemoveTraits(tools.isEmpty ? .isButton : [])
        .accessibilityHint(tools.isEmpty ? "" : isOpen ? "Hides the steps" : "Shows the steps")
    }
}

/// All the steps of these entries, below each other, and what the agent wrote between them.
struct StepsView: View {
    let steps: [RemoteEntry]
    let media: ChatMedia

    var body: some View {
        ForEach(steps) { entry in
            VStack(alignment: .leading, spacing: 9) {
                if let saved = PhoneText.savedSteps(entry) { Text(verbatim: PhoneText.visible(saved)) }
                if let dropped = entry.activity?.dropped, dropped > 0 { Text("\(dropped) earlier steps are on the Mac") }
                let tools = entry.activity?.tools ?? []
                // (A helper's own steps stand under it.)
                ForEach(AgentStepWords.ordered(tools).map { tools[$0] }) { tool in
                    StepView(tool: tool, media: media).padding(.leading, tool.helper == nil || tool.helper == tool.id ? 0 : 16)
                }
                if entry.kind == "agent" { BlocksView(text: entry.text, isStreaming: entry.isStreaming ?? false, media: media) { AppModel.shared.acts(for: entry.text) } }
            }
        }
    }
}

private struct StepView: View {
    let tool: RemoteTool
    let media: ChatMedia

    var body: some View {
        let opened = PhoneText.opened(tool)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // (A ring as on the Mac's trail: this one still runs. It stands still, only the line at the end moves.)
                if tool.tense == .runs { Circle().stroke(Color.signal, lineWidth: 1.6).frame(width: 7, height: 7).accessibilityHidden(true).transition(.opacity) }
                Text(verbatim: opened.line).foregroundStyle(tool.isFailure ? Color.signal : .inkSoft)
                if let seconds = AgentStepWords.seconds(of: [tool]) { Text(AgentStepWords.clock(seconds)).monospacedDigit().font(.small).fixedSize() }
            }
            .contentTransition(.opacity)
            .animation(.fade, value: tool.status)
            if let words = opened.handedOn { Text(verbatim: words).foregroundStyle(Color.ink).textSelection(.enabled) }
            if let call = opened.call {
                Text(verbatim: call).font(.system(.caption, design: .monospaced)).fontDesign(.monospaced).lineLimit(4).textSelection(.enabled)
            }
            ForEach(Array((tool.changes ?? []).enumerated()), id: \.offset) { _, change in
                DiffView(path: change.path, lines: PhoneDiffLine.lines(change), most: 30)
            }
            if let output = opened.output {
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
