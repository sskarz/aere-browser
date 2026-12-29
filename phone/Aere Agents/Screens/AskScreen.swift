//
//  AskScreen.swift
//  Aere Agents
//
//  What an agent waits for: something it wants to be allowed, or its own question. What is on screen stays what is answered:
//  when the agent asks something else meanwhile, the card says so instead of changing under the person's finger.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct AskScreen: View {
    /// `sending`: which button was pressed.
    enum Phase: Equatable { case asking, sending(String), done(String) }

    let link: PhoneLink
    let project: UUID
    let chat: UUID
    let fits: AskFits
    let close: () -> Void
    private let app = AppModel.shared
    @State private var shown: RemoteAsk?
    @State private var phase = Phase.asking
    @State private var problem: String?
    /// A press meant for the page before this one doesn't count.
    @State private var isReady = false

    private var current: RemoteAsk? { link.chats[chat]?.state.ask }
    private var isOver: Bool { link.chats[chat] != nil && current?.id != shown?.id && phase == .asking }

    var body: some View {
        VStack(spacing: 0) {
            head
            if isOver, shown != nil { over.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fits.notice = $0 }.onDisappear { fits.notice = 0 } }
            if let problem {
                Text(problem).font(.subheadline.bold()).foregroundStyle(Color.signal).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fits.notice = $0 }.onDisappear { fits.notice = 0 }
            }
            asking
        }
        .watching(chat, on: link)
        .onChange(of: current, initial: true) { _, new in
            guard let new else { return }
            if shown == nil || (follows(new) && phase != .asking) { show(new) }
        }
        // Its card was pressed in the list beside this page.
        .onChange(of: app.opened) { if phase == .asking, isOver, let current { show(current) } }
        .task(id: shown?.id) {
            isReady = false
            try? await Task.sleep(for: .milliseconds(500))
            isReady = !Task.isCancelled
        }
        .onChange(of: phase) { if case .sending = phase { fits.isSending = true } else { fits.isSending = false } }
        .sensoryFeedback(trigger: phase) { _, new in if case .done = new { .success } else { nil } }
        .sensoryFeedback(.error, trigger: problem) { _, new in new != nil }
    }

    private var head: some View {
        let project = link.project(project), isLead = project?.coordinator?.id == chat
        return HStack(spacing: 9) {
            if let project { ProjectMark(stored: project.icon, side: 28) } else { AgentMark(kind: link.thread(chat)?.agent ?? "", side: 22).frame(minWidth: 28) }
            Text(verbatim: (isLead ? project?.name : link.thread(chat)?.title) ?? link.name).font(.subheadline.weight(.heavy)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            Button(action: close) { PenMark(.close, side: 19).frame(width: 44, height: 44) }.buttonStyle(.press).foregroundStyle(Color.ink).accessibilityLabel("Close")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .frame(height: AskFits.head)
    }

    /// Answered, or something else is asked by now.
    private var over: some View {
        HStack(spacing: 10) {
            Text(current == nil ? "Not needed any more" : "It asks something else now").bold().frame(maxWidth: .infinity, alignment: .leading)
            if let current { Button("Show It") { show(current) }.buttonStyle(.inkSmall) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    /// The next question of the same form comes up by itself.
    private func follows(_ new: RemoteAsk) -> Bool { shown?.form != nil && shown?.form == new.form && shown?.id != new.id }

    private func show(_ ask: RemoteAsk) {
        shown = ask
        phase = .asking
        problem = nil
    }

    @ViewBuilder private var asking: some View {
        if let shown {
            let isOff = isOver || !isReady || phase != .asking
            Group {
                if let change = shown.question?.change {
                    ChangeAskView(change: change, isOff: isOff, phase: phase, fits: fits, yes: approve, no: { answer(AgentChatQuestion.skipID, nil, as: AgentChatQuestion.skipID) })
                } else if let question = shown.question {
                    QuestionView(question: question, options: shown.options, isOff: isOff, phase: phase, fits: fits,
                                 kept: link.answer(to: shown, in: chat), keep: { link.setAnswer(.init(picked: $0, words: $1), to: shown, in: chat) },
                                 answer: { option, words in answer(option, words, as: option == AgentChatQuestion.skipID ? AgentChatQuestion.skipID : "send") },
                                 move: { back in send(as: back ? "back" : "keep", isGiven: !back) { .move(id: $0, chat: chat, request: shown.id, back: back) } })
                } else {
                    PermissionView(ask: PhoneAsk(shown), place: PhoneText.place(of: link.chats[chat]?.state, line: link.project(project)?.folderLine, on: link.name), isOff: isOff, phase: phase, fits: fits,
                                   allow: { option in allow(option) }, deny: { option in answer(option.id, nil, as: option.id) })
                }
            }
            .id(shown.id)
            .transition(.opacity)
        } else if link.chats[chat] != nil || link.gone.contains(chat) {
            // (Its alert came late.)
            Text("Not needed any more").font(.headline2).fontDesign(.serif).soft().frame(maxWidth: .infinity).padding(.vertical, 54).measured { fits.content = $0 }
        } else if let trouble = link.troubleText {
            TroubleView(link: link, text: trouble).padding(18).measured { fits.content = $0 }
        } else {
            LoopMark(side: 34).frame(maxWidth: .infinity).padding(.vertical, 60).measured { fits.content = $0 }
        }
    }

    private func allow(_ option: RemoteAsk.Option) {
        let asked = shown?.id
        Task {
            switch await Owner.confirm("Allow this on \(link.name)") {
            // While the phone looked at the person's face the agent may have moved on.
            case .yes: if !isOver, shown?.id == asked { answer(option.id, nil, as: option.id) }
            case .no: break
            // (Nothing real happens on the pretend Mac.)
            case .noPasscode where app.demo != nil: answer(option.id, nil, as: option.id)
            case .noPasscode: problem = "This iPhone has no passcode, so anyone holding it could allow this. Set one in Settings first."
            }
        }
    }

    /// A change to its project, with the keys it needs.
    private func approve(_ keys: [String: String]) {
        let asked = shown?.id
        func send() {
            guard let shown, shown.id == asked else { return }
            self.send(as: ChangeAskView.yes) { .approve(id: $0, chat: chat, request: shown.id, keys: keys) }
        }
        Task {
            switch await Owner.confirm("Allow this on \(link.name)") {
            case .yes: if !isOver { send() }
            case .no: break
            case .noPasscode where app.demo != nil: send()
            case .noPasscode: problem = "This iPhone has no passcode, so anyone holding it could allow this. Set one in Settings first."
            }
        }
    }

    private func answer(_ option: String?, _ words: [String]?, as button: String) {
        guard let shown else { return }
        send(as: button) { .answer(id: $0, chat: chat, request: shown.id, option: option, words: words) }
    }

    private func send(as button: String, isGiven: Bool = true, _ make: @escaping (String) -> RemoteRequest) {
        guard phase == .asking, !isOver else { return }
        phase = .sending(button)
        problem = nil
        let isNo = shown?.question?.change != nil ? button == AgentChatQuestion.skipID : shown?.question == nil && !(shown.map { PhoneAsk($0).allow.contains { $0.id == button } } ?? false)
        let asked = shown?.id, given = isGiven ? shown : nil
        app.deck.hold(chat)
        Task {
            let failed = await link.press(make)
            // At once: the next question may be on screen already.
            if failed == nil, let given { link.setAnswer(nil, to: given, in: chat) }
            // What comes after it is said a moment later: the next question of a form, or nothing.
            let end = Date().addingTimeInterval(2)
            while failed == nil, shown?.id == asked, current?.id == asked, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
            guard shown?.id == asked, phase == .sending(button) else { return }
            if let failed {
                app.deck.release(chat)
                (phase, problem) = (.asking, failed)
                return
            }
            if let current, follows(current) { return show(current) }
            // Only looked at another one: nothing was answered.
            guard isGiven else {
                app.deck.release(chat)
                return phase = .asking
            }
            phase = .done(button)
            app.coach.did("allow")
            app.coach.did("answer")
            // The tick is drawn, then it goes back into its card, which is ticked too.
            try? await Task.sleep(for: .milliseconds(620))
            // (The form's next question can come late: that one stays.)
            guard shown?.id == asked, phase == .done(button) else { return }
            app.deck.tick(chat, for: 1.2, isNo: isNo)
            close()
        }
    }
}

extension View {
    fileprivate func measured(_ action: @escaping (CGFloat) -> Void) -> some View { onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) } }
}

/// What a button says, or how far its press is.
struct AskButton: View {
    let key: String
    let words: String
    var icon: PenIcon?
    let phase: AskScreen.Phase
    var color = Color.card
    /// It says no: that gets no tick.
    var isNo = false

    var body: some View {
        HStack(spacing: 11) {
            switch phase {
            case .sending(key): LoopMark(side: 21, color: color)
            case .done(key) where isNo: PenMark(.close, side: 19)
            case .done(key): DrawnTick(isOn: true, color: color, side: 26)
            default: if let icon { PenMark(icon, side: 22) }
            }
            Text(words)
        }
        .frame(minHeight: 28)
        .animation(.fade, value: phase)
        .accessibilityValue(phase == .sending(key) ? "Sending" : phase == .done(key) ? "Done" : "")
    }
}

private struct PermissionView: View {
    let ask: PhoneAsk
    let place: String
    let isOff: Bool
    let phase: AskScreen.Phase
    let fits: AskFits
    let allow: (RemoteAsk.Option) -> Void
    let deny: (RemoteAsk.Option) -> Void
    /// The end of what it wants was on screen once: only then it can be allowed.
    @State private var isRead = false
    @State private var isAtEnd = false
    @State private var seen = Seen()
    /// Where the next press of "Show More" goes: how far down the page.
    @State private var next: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        // The buttons stand below the page, not over it: what they cover would count as seen.
        // (The reader lays what is in it on top of each other.)
        ScrollViewReader { page in
            VStack(spacing: 0) {
                scroll
                    // Once the mark is where it goes.
                    .onChange(of: next) { go(on: page) }
                if !size.isAccessibilitySize { AskBar { buttons { if seen.next == next { go(on: page) } else { next = seen.next } } }.disabled(isOff).measured { fits.buttons = $0 } }
            }
        }
    }

    private static let next = "next"
    private func go(on page: ScrollViewProxy) { withAnimation { page.scrollTo(Self.next, anchor: .top) } }

    /// Where the page's text starts and the buttons begin, on the screen. Not observed: it changes with every frame of a scroll.
    private final class Seen {
        var top: CGFloat = 0, bottom: CGFloat = 0
        /// Two lines above the last one that was seen, so that nothing goes by unread.
        var next: CGFloat { max(1, bottom - top - 48) }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                Text("Let it \(ask.verb)?").font(.display).fontDesign(.serif).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(ask.parts.enumerated()), id: \.offset) { _, part in
                        switch part {
                        case .code(let text): CodeView(text: text)
                        case .change(let path, let lines): DiffView(path: path, lines: lines)
                        case .plan(let text): BlocksView(text: text, showsAll: true)
                        case .note(let text): Text(verbatim: text).font(.subheadline)
                        }
                    }
                }
                Color.clear.frame(height: 1).accessibilityHidden(true).onScrollVisibilityChange(threshold: 1) { isAtEnd = $0 }
                    // While the card still grows nobody has read anything.
                    .onChange(of: isAtEnd && fits.isAtRest, initial: true) { if isAtEnd, fits.isAtRest { isRead = true } }
                if ask.allow.isEmpty, !ask.isCut { Text("This can only be allowed on the Mac.").font(.subheadline.bold()).foregroundStyle(Color.signal) }
                if ask.isCut {
                    Label("This is only the start of it. Read the rest and allow it on the Mac.", systemImage: "scissors").font(.subheadline.bold()).foregroundStyle(Color.signal)
                }
                if let why = ask.why {
                    Text(verbatim: "\u{201C}\(why)\u{201D}").accessibilityLabel("In its own words: \(why)")
                }
                Text(verbatim: "On \(place)").font(.subheadline.bold()).soft()
                // Large letters: buttons that stay would leave no room to read.
                if size.isAccessibilitySize { VStack(spacing: 6) { buttons {} }.disabled(isOff).onAppear { fits.buttons = 0 } }
            }
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .measured { fits.content = $0 }
            .background(alignment: .top) { Color.clear.frame(height: 1).id(Self.next).padding(.top, next).accessibilityHidden(true) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { seen.top = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { seen.bottom = $0 }
    }

    @ViewBuilder private func buttons(showMore: @escaping () -> Void) -> some View {
        if !ask.allow.isEmpty, !isRead, !isAtEnd, !size.isAccessibilitySize {
            Button("Show More", action: showMore).buttonStyle(.inkPrimary)
        } else {
            ForEach(ask.allow, id: \.id) { option in
                Button { allow(option) } label: { AskButton(key: option.id, words: ask.allow.count == 1 && !ask.isPlan ? "Allow Once" : option.name, icon: .face, phase: phase) }.buttonStyle(.inkPrimary).disabled(!isRead && !size.isAccessibilitySize).place("allow")
            }
        }
        if let option = ask.deny { Button { deny(option) } label: { AskButton(key: option.id, words: ask.isPlan ? option.name : "Don\u{2019}t Allow", phase: phase, color: .signal, isNo: true).frame(maxWidth: .infinity) }.buttonStyle(.word) }
    }
}

private struct QuestionView: View {
    let question: AgentChatQuestion
    let options: [RemoteAsk.Option]
    let isOff: Bool
    let phase: AskScreen.Phase
    let fits: AskFits
    /// What was picked and written before, on this page or before it was left.
    let kept: PhoneLink.Answer?
    let keep: (Set<Int>, String) -> Void
    /// An option's id, or words.
    let answer: (String?, [String]?) -> Void
    let move: (_ back: Bool) -> Void
    @State private var picked: Set<Int> = []
    @State private var words = ""
    @FocusState private var isWriting: Bool
    /// Around the number of a choice.
    @ScaledMetric(relativeTo: .footnote) private var markSide = 28.0
    @Environment(\.dynamicTypeSize) private var textSize

    private var ownWords: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// One thing is the answer: the choice, while there is one. What was written stays, and counts again without it.
    private var wordsCount: Bool { question.multiSelect || picked.isEmpty }
    private var typed: Binding<String> {
        Binding { words } set: { new in
            guard new != words else { return }
            words = new
            if !question.multiSelect, !ownWords.isEmpty { picked = [] }
        }
    }

    var body: some View {
        WritingPage {
            VStack(alignment: .leading, spacing: 13) {
                if let position = question.position { Text("\(position.index + 1) of \(position.count)").font(.small).soft().accessibilityLabel("Question \(position.index + 1) of \(position.count)") }
                Text(verbatim: question.text).font(question.text.count < 90 ? .display : .title3.bold()).fontDesign(question.text.count < 90 ? .serif : .rounded).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if let source = question.source { Label("\(source) asks this, not the agent itself", systemImage: "exclamationmark.bubble").font(.subheadline).foregroundStyle(Color.signal) }
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, choice in choiceRow(index, choice) }
                if question.allowsOther {
                    VStack(alignment: .leading, spacing: 6) {
                        WritingBox(hint: question.options.isEmpty ? "Your answer" : "Something else", text: typed, lines: (textSize.isAccessibilitySize || !question.options.isEmpty ? 1 : 3)...8, isSecret: question.isSecret, isWriting: $isWriting)
                            .opacity(wordsCount || ownWords.isEmpty ? 1 : 0.7)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .measured { fits.content = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AskBar {
                Button(action: send) { AskButton(key: "send", words: "Send Answer", phase: phase) }.buttonStyle(.inkPrimary).disabled(picked.isEmpty && ownWords.isEmpty)
                HStack(spacing: 10) {
                    if question.canGoBack { Button { move(true) } label: { AskButton(key: "back", words: "Back", phase: phase, color: .signal).frame(maxWidth: .infinity) }.buttonStyle(.word).accessibilityLabel("Previous Question") }
                    if question.wasAnswered { Button { move(false) } label: { AskButton(key: "keep", words: "Keep My Answer", phase: phase, color: .signal).frame(maxWidth: .infinity) }.buttonStyle(.word) }
                    else if options.contains(where: { $0.id == AgentChatQuestion.skipID }) { Button { answer(AgentChatQuestion.skipID, nil) } label: { AskButton(key: AgentChatQuestion.skipID, words: "Skip", phase: phase, color: .signal).frame(maxWidth: .infinity) }.buttonStyle(.word) }
                }
            }
            .disabled(isOff)
            .measured { fits.buttons = $0 }
        }
        .onAppear {
            if let kept {
                picked = kept.picked.filter { question.options.indices.contains($0) }
                words = kept.words
                return
            }
            let earlier = question.earlierAnswer ?? []
            picked = Set(question.options.indices.filter { earlier.contains(question.options[$0].label) })
            if question.allowsOther { words = earlier.filter { answer in !question.options.contains { $0.label == answer } }.joined(separator: "\n") }
        }
        .onChange(of: picked) { keep(picked, words) }
        .onChange(of: words) { keep(picked, words) }
    }

    private func choiceRow(_ index: Int, _ choice: AgentChatQuestion.Choice) -> some View {
        let isOn = picked.contains(index)
        return Button {
            if question.multiSelect { picked.formSymmetricDifference([index]) } else { picked = isOn ? [] : [index] }
        } label: {
            HStack(spacing: 13) {
                Text("\(index + 1)").font(.small).foregroundStyle(isOn ? Color.card : .ink).frame(width: markSide, height: markSide)
                    .background(isOn ? Color.ink : .clear, in: .rect(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(isOn ? Color.ink : .line, lineWidth: 1.6) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: choice.shownLabel).bold()
                    let detail = [choice.isRecommended ? "Recommended." : nil, choice.detail].compactMap { $0 }.joined(separator: " ")
                    if !detail.isEmpty { Text(verbatim: detail).font(.subheadline).soft() }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(13)
            .background { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(isOn ? Color.ink.opacity(0.06) : .clear).strokeBorder(isOn ? Color.ink : .line, lineWidth: 2) }
            .animation(.fade, value: isOn)
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func send() {
        // One choice and nothing else is the agent's own option; anything more goes as words, as from a card on the Mac.
        if picked.count == 1, let index = picked.first, !question.multiSelect, options.contains(where: { $0.id == "choice.\(index)" }) {
            return answer("choice.\(index)", nil)
        }
        answer(nil, picked.sorted().map { question.options[$0].label } + (ownWords.isEmpty || !wordsCount ? [] : [ownWords]))
    }
}

/// Its buttons, at the bottom of the card.
struct AskBar<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        // On its side a phone has no room for buttons on top of each other.
        let layout = height == .compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 4))
        layout { content }
            .dynamicTypeSize(...(height == .compact ? DynamicTypeSize.xxxLarge : .accessibility5))
            .padding(EdgeInsets(top: 8, leading: 18, bottom: 12, trailing: 18))
            .frame(maxWidth: .infinity)
            .background(Color.card)
    }
}
