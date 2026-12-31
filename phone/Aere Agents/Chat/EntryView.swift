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
import UIKit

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
    @Environment(\.onReply) private var onReply
    @Environment(\.highlightedEntryID) private var highlightedEntryID
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private var media: ChatMedia { ChatMedia(link: link, chat: chat) }
    private var isHighlighted: Bool { highlightedEntryID == entry.id }

    private func makeReply(speaker: String, text: String) -> AgentMessageReply? {
        let excerpt = AgentMessageReply.clean(text)
        guard !excerpt.isEmpty else { return nil }
        return AgentMessageReply(messageID: entry.id, speaker: speaker, excerpt: excerpt)
    }

    private func replyActs(speaker: String, text: String) -> [HoldAct] {
        var list: [HoldAct] = []
        if let onReply, let reply = makeReply(speaker: speaker, text: text) {
            list.append(HoldAct(name: "Reply", icon: .undo) { onReply(reply) })
        }
        return list + app.acts(for: text)
    }

    var body: some View {
        let content = entryBody
        content
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.signal.opacity(0.11))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -4)
                        .transition(.opacity)
                }
            }
            .animation(isCalm ? nil : .easeInOut(duration: 0.25), value: isHighlighted)
    }

    @ViewBuilder private var entryBody: some View {
        switch entry.kind {
        case "user":
            if let before = PhoneText.agentBefore(entry) {
                let shown = link.chats[chat]
                PickUpLine(before: before, now: PhoneText.agentAfter(entry, in: shown?.entries ?? [], now: shown?.state.agentName),
                           told: PhoneText.pickUp(entry)?.rows() ?? [], earlier: shown?.state.earlier.map { .chat(mac: link.id, project: RemoteWire.noProject, $0) })
            } else if let from = entry.from, from != PhoneChatRow.forwarded {
                let speaker = RemoteEntry.senderName(from)
                VStack(alignment: .leading, spacing: 4) {
                    Text("From \(speaker)").font(.small).soft()
                    BlocksView(text: entry.text) { replyActs(speaker: speaker, text: entry.text) }
                }
                .swipeToReply(enabled: onReply != nil) {
                    if let reply = makeReply(speaker: speaker, text: entry.text) { onReply?(reply) }
                }
            } else {
                let sent = media.isShown ? entry.media ?? [] : []
                let note = ([entry.context].compactMap { $0 } + PhoneText.files(of: entry, showsMedia: media.isShown)).joined(separator: ", ")
                let bodyText = entry.replyTo?.displayText(from: entry.text) ?? entry.text
                VStack(alignment: .trailing, spacing: 8) {
                    if !sent.isEmpty { MediaView(names: sent.map(PhoneMediaName.init), from: media, isTrailing: true).padding(.leading, 50) }
                    if sent.isEmpty || !entry.text.isEmpty || !note.isEmpty {
                        Bubble(
                            text: entry.text,
                            note: note,
                            replyTo: entry.replyTo,
                            onReply: onReply.flatMap { callback in
                                makeReply(speaker: "You", text: bodyText).map { reply in { callback(reply) } }
                            }
                        )
                    }
                    if entry.from != nil { Text("Forwarded by the coordinator").font(.small).soft() }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        case "agent":
            let speaker = link.chats[chat]?.state.agentName ?? "Agent"
            let streaming = entry.isStreaming ?? false
            BlocksView(text: entry.text, isStreaming: streaming, media: media) {
                streaming ? app.acts(for: entry.text) : replyActs(speaker: speaker, text: entry.text)
            }
            .swipeToReply(enabled: !streaming && onReply != nil) {
                if let reply = makeReply(speaker: speaker, text: entry.text) { onReply?(reply) }
            }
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
    /// (Beta 60, a6 Option A) Triggered when replying to a specific message.
    @Entry var onReply: ((AgentMessageReply) -> Void)?
    /// (Beta 60, a6 Option A) Triggered when tapping a quote chip to scroll & highlight the referenced message.
    @Entry var onJumpToMessage: ((Int) -> Void)?
    /// (Beta 60, a6 Option A) Entry ID briefly highlighted after jumping from a quote chip.
    @Entry var highlightedEntryID: Int?
}

extension View {
    /// Subtle horizontal swipe-to-reply gesture that yields to vertical scrolling.
    fileprivate func swipeToReply(enabled: Bool, action: @escaping () -> Void) -> some View {
        modifier(SwipeToReply(enabled: enabled, action: action))
    }
}

private struct SwipeToReply: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    @State private var offset: CGFloat = 0
    @State private var fired = false
    @Environment(\.accessibilityReduceMotion) private var isCalm

    func body(content: Content) -> some View {
        content
            .offset(x: isCalm ? 0 : offset)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        guard enabled else { return }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > abs(dy) * 1.6, dx > 0 else { return }
                        offset = min(48, dx * 0.65)
                        if dx >= 56, !fired {
                            fired = true
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                    }
                    .onEnded { _ in
                        if fired { action() }
                        fired = false
                        withAnimation(isCalm ? nil : .spring(response: 0.28, dampingFraction: 0.8)) {
                            offset = 0
                        }
                    }
            )
    }
}

/// What the person wrote, on paper in the project's color as on the Mac. A long one is folded.
struct Bubble: View {
    let text: String
    var note = ""
    /// Optional quote chip shown above the bubble (`a6` Option A).
    var replyTo: AgentMessageReply? = nil
    /// Triggered by Reply in the hold menu or swipe-to-reply.
    var onReply: (() -> Void)? = nil
    /// What holding it offers. Nil or empty: what every message does.
    var acts: (() -> [HoldAct])?
    @State private var isOpen = false
    private let app = AppModel.shared
    @Environment(\.stampColor) private var stamp
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @Environment(\.unfolding) private var unfolding
    @Environment(\.chatRow) private var chatRow
    @Environment(\.onJumpToMessage) private var onJumpToMessage

    private func unfold() {
        // Opened it goes on where the button was. Folded its beginning has to come up: the button stood below all of it.
        if let chatRow { unfolding?.starts?(chatRow, isOpen) }
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isOpen.toggle() }
    }

    var body: some View {
        let safeReply = replyTo?.sanitized()
        let shownBody = safeReply?.displayText(from: text) ?? text
        let folded = PhoneText.folded(shownBody)
        VStack(alignment: .trailing, spacing: 5) {
            if let safeReply, !safeReply.excerpt.isEmpty {
                let chip = HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.signal)
                        .frame(width: 2.5, height: 14)
                    Text(safeReply.speaker.isEmpty ? "Message" : safeReply.speaker)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    Text(safeReply.excerpt)
                        .font(.caption)
                        .foregroundStyle(Color.inkSoft)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.ink.opacity(scheme == .dark ? 0.1 : 0.05), in: .rect(cornerRadius: 8, style: .continuous))
                if safeReply.isNavigable {
                    Button { onJumpToMessage?(safeReply.messageID) } label: {
                        chip.contentShape(.rect)
                    }
                    .buttonStyle(.press)
                    .accessibilityLabel("Replying to \(safeReply.speaker): \(safeReply.excerpt)")
                    .accessibilityHint("Jumps to referenced message")
                } else {
                    chip
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Replying to \(safeReply.speaker): \(safeReply.excerpt)")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if !shownBody.isEmpty { Text(verbatim: isOpen ? shownBody : folded?.shown ?? shownBody).lineSpacing(3) }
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
                if !own.isEmpty { return own }
                var list: [HoldAct] = []
                if let onReply { list.append(HoldAct(name: "Reply", icon: .undo) { onReply() }) }
                return list + app.acts(for: shownBody)
            }
            .swipeToReply(enabled: onReply != nil) { onReply?() }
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
