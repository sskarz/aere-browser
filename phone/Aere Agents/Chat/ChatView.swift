//
//  ChatView.swift
//  Aere Agents
//
//  A chat with a project's coordinator or with a thread: what was said, what waits, and the box to write in.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ChatView: View {
    let link: PhoneLink
    let project: UUID
    /// Nil: nobody has written to this project's coordinator yet.
    let chat: UUID?
    let placeholder: String
    @Environment(AppModel.self) private var app

    private var shown: RemoteChat? { chat.flatMap { link.chats[$0] } }
    private var outgoing: [PhoneLink.Outgoing] { link.outgoing(project: project, chat: chat) }

    private var entries: [RemoteEntry] { PhoneText.shown(shown?.entries ?? []) }

    private static let all = "all", place = "place"
    /// How far down the reader was when earlier messages came in above. `number`: the same place may be meant twice.
    private struct Place: Equatable { var y: CGFloat = 0, number = 0 }
    @State private var place = Place()
    @State private var seen = Seen()
    /// Not observed: it changes with every frame of a scroll.
    private final class Seen {
        var top: CGFloat = 0
        /// Where the page ended before it last grew, and the lowest there was to see: without the keyboard.
        var end: CGFloat = 0, bottom: CGFloat = 0
        /// The first message there was when the page last changed its size.
        var first: Int?
    }

    var body: some View {
        // The box below stays with what is written there when the list is made anew.
        ZStack {
            ScrollViewReader { page in
                ScrollView {
                    // Not a lazy one: that guesses how tall what it hasn't drawn is, so after a very long answer the chat opened on an empty
                    // page. What comes at once is little (`PhoneLink.firstEntries`).
                    VStack(alignment: .leading, spacing: 15) {
                        if let chat {
                            if let shown { all(of: shown, chat) }
                            else if link.gone.contains(chat) { NoticeView(text: "This chat isn\u{2019}t on \(link.name) any more.") }
                            else if link.trouble == nil { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
                        } else if outgoing.isEmpty {
                            Text("Write what you want done. The coordinator starts threads for it on \(link.name).").soft().padding(.top, 20)
                        }
                        ForEach(outgoing) { OutgoingView(link: link, message: $0) }
                        // At the end: a chat opens at its newest line, and what is above that isn't on screen.
                        if let trouble = link.troubleText { TroubleView(link: link, text: trouble) }
                    }
                    // On a wide screen lines stay as long as they are good to read.
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(alignment: .top) { Color.clear.frame(height: 1).id(Self.place).padding(.top, place.y).accessibilityHidden(true) }
                    .id(Self.all)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { old, new in
                        seen.end = new.height == old.height ? new.maxY : old.maxY
                        // While it only scrolls nothing came, or it isn't laid out yet.
                        if seen.first != nil, new.height == old.height { return }
                        // Asked here: `onChange` of the messages comes only after this.
                        let first = entries.first?.id, was = seen.first
                        seen.first = first
                        guard let was, let first, first < was, new.height > old.height else { return }
                        place = Place(y: max(0, seen.top - old.minY) + new.height - old.height, number: place.number + 1)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { old, new in
                    seen.top = new.minY
                    seen.bottom = old.width == new.width ? max(seen.bottom, new.maxY) : new.maxY
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.top, for: .alignment)
                // Earlier ones came: what was at the top stays there.
                .onChange(of: place) { page.scrollTo(Self.place, anchor: .top) }
                // A question comes in below: to it, unless the person reads further up.
                .onChange(of: shown?.state.ask?.id) { if shown?.state.ask != nil, seen.end - seen.bottom < 150 { withAnimation { page.scrollTo(Self.all, anchor: .bottom) } } }
                // The line broke: said at the end, which the box and the keyboard may cover.
                .onChange(of: link.troubleText != nil) { if link.troubleText != nil { withAnimation { page.scrollTo(Self.all, anchor: .bottom) } } }
                // Sent from further up: to the new message.
                .onChange(of: outgoing.map(\.id)) { old, new in
                    if let last = new.last, !old.contains(last) { withAnimation { page.scrollTo(Self.all, anchor: .bottom) } }
                }
            }
            // A new one once its messages are there: the one that showed the wait ends up below them, on an empty page.
            .id(shown == nil)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let closed = shown?.state.closed { FloatingBar { BackMark(); Text(closed).font(.subheadline).soft().padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading) } }
            else { WriteBox(placeholder: placeholder, draft: Binding { link.draft(project: project, chat: chat) } set: { link.setDraft($0, project: project, chat: chat) }) { link.send($0, project: project, chat: chat) } }
        }
        .onPaper()
        .watching(chat, on: link)
        .onChange(of: shown?.state.isUnseen, initial: true) { if let chat { link.saySeen(chat) } }
    }

    @ViewBuilder private func all(of shown: RemoteChat, _ chat: UUID) -> some View {
        if (shown.hidden ?? 0) > 0 {
            Button(link.isFetching(chat) ? "Getting Them" : "Show Earlier") { link.showMore(chat) }.buttonStyle(.inkSmall).disabled(link.isFetching(chat) || !link.isOn).frame(maxWidth: .infinity)
        } else if shown.isCut {
            Text("Earlier messages are on \(link.name).").font(.small).soft().frame(maxWidth: .infinity)
        }
        ForEach(entries) { EntryView(entry: $0, link: link, project: project, chat: chat) }
        ForEach(Array(shown.state.waiting.enumerated()), id: \.offset) { _, text in
            Bubble(text: text).opacity(0.6)
            Text("Waits until the agent is free").font(.small).soft().frame(maxWidth: .infinity, alignment: .trailing)
        }
        if let ask = shown.state.ask {
            NeedCard(title: ask.question?.text ?? PhoneText.step(ask.tool), line: ask.holdsTurn == false ? "Asks you, and works on meanwhile" : "Waits for your answer") {
                app.path.append(.ask(mac: link.id, project: project, chat))
            }
        } else if let what = PhoneText.waitsAtTheMac(shown.state) {
            NeedNote(title: "Needs you on \(link.name)", line: what)
        } else if shown.state.status == "failed", shown.state.closed == nil {
            Text("Your next message starts the agent again.").font(.small).soft()
        } else if ["working", "starting", "waiting"].contains(shown.state.status), shown.entries.last?.activity?.isRunning != true {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(shown.state.line.isEmpty ? "Working" : shown.state.line)
            }
            .font(.subheadline)
            .soft()
        }
    }
}

/// A message that isn't on the Mac yet.
private struct OutgoingView: View {
    let link: PhoneLink
    let message: PhoneLink.Outgoing

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Bubble(text: message.text).opacity(message.problem == nil ? 0.6 : 1)
            if let problem = message.problem {
                Text(problem).font(.small).foregroundStyle(Color.signal).multilineTextAlignment(.trailing)
                HStack(spacing: 9) {
                    Button("Remove") { link.discard(message.id) }.buttonStyle(.inkSmall)
                    Button("Edit") { link.edit(message.id) }.buttonStyle(.inkSmall)
                    if !message.isTooLong { Button("Send Again") { link.sendAgain(message.id) }.buttonStyle(.inkSmall) }
                }
            } else {
                Text("Sending to \(link.name)").font(.small).soft()
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct WriteBox: View {
    let placeholder: String
    /// Kept by the link: this view comes and goes with the page.
    @Binding var draft: String
    let send: (String) -> Void
    @FocusState private var isWriting: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.hidesBack) private var hidesBack
    /// One line of writing: what is beside it is as high, so that it stands in its middle at any size of letters.
    @ScaledMetric(relativeTo: .body) private var line = 22.0
    private var tall: CGFloat { max(Floating.height, line + 22) }

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        FloatingBar(isWriting: isWriting) {
            BackMark(height: tall)
            TextField(placeholder, text: $draft, prompt: Text(placeholder).foregroundStyle(Color.inkSoft), axis: .vertical).lineLimit(1...(height == .compact ? 3 : 8)).focused($isWriting)
                // Made anew for another size of letters: it kept the height it had for larger ones.
                .id(textSize)
                .onChange(of: textSize) { if isWriting { Task { isWriting = true } } }
                .padding(.vertical, 11).frame(maxWidth: .infinity, minHeight: Floating.height, alignment: .leading).padding(.leading, hidesBack ? 18 : 2)
                // Above and below the line too.
                .contentShape(.rect).onTapGesture { isWriting = true }
            Button {
                send(draft)
                draft = ""
            } label: {
                if isEmpty { BarMark(symbol: "arrow.up", height: tall) } else {
                    Image(systemName: "arrow.up").font(.body.bold()).foregroundStyle(Color.card).frame(width: 36, height: 36).background(Color.ink, in: .circle)
                        // (Its circle doesn't grow.)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: 48, height: tall).contentShape(.rect)
                }
            }
            .buttonStyle(.plain)
            .disabled(isEmpty)
            .accessibilityLabel("Send")
        }
        // Left in the field, iOS brings the keyboard back with this page, but over the bar: nothing makes room for it then.
        .onChange(of: app.path) { isWriting = false }
    }
}

extension View {
    /// Keeps `chat` coming from the Mac while this is on screen.
    func watching(_ chat: UUID?, on link: PhoneLink) -> some View { modifier(Watching(chat: chat, link: link)) }
}

private struct Watching: ViewModifier {
    let chat: UUID?
    let link: PhoneLink
    @State private var watched: UUID?
    @State private var isOnScreen = false

    func body(content: Content) -> some View {
        content
            .onAppear { isOnScreen = true; change(to: chat) }
            .onDisappear { isOnScreen = false; change(to: nil) }
            // The coordinator's chat is there once its first message arrived.
            .onChange(of: chat) { if isOnScreen { change(to: chat) } }
            // Set up again with this page open: the new line hasn't been asked for it.
            .onChange(of: ObjectIdentifier(link)) {
                watched = nil
                if isOnScreen { change(to: chat) }
            }
    }

    private func change(to new: UUID?) {
        guard watched != new else { return }
        let old = watched
        watched = new
        // The new one first: a page of the same chat may be taking over.
        if let new { link.watch(new) }
        if let old { link.unwatch(old) }
    }
}
