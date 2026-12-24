//
//  AskScreen.swift
//  Aere Agents
//
//  What an agent waits for: something it wants to be allowed, or its own question. What is on screen stays what is answered:
//  when the agent asks something else meanwhile, the page says so instead of changing under the person's finger.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct AskScreen: View {
    private enum Phase: Equatable { case asking, sending, done(problem: String?) }

    let link: PhoneLink
    let project: UUID
    let chat: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @State private var shown: RemoteAsk?
    @State private var phase = Phase.asking
    @State private var said = ""
    /// A press meant for the page before this one doesn't count.
    @State private var isReady = false

    private var current: RemoteAsk? { link.chats[chat]?.state.ask }
    private var isOver: Bool { link.chats[chat] != nil && current?.id != shown?.id }
    private var who: String {
        let thread = link.thread(chat)
        return thread?.label ?? (link.chats[chat]?.state.isCoordinator == true ? "the coordinator" : thread?.title ?? "it")
    }

    var body: some View {
        Group {
            switch phase {
            case .sending: SentView(link: link, isThere: false, problem: nil, line: said) {}
            case .done(let problem): SentView(link: link, isThere: problem == nil, problem: problem, line: said) { if problem == nil { dismiss() } else { phase = .asking } }
            case .asking: asking
            }
        }
        .motion(value: phase)
        .safeAreaInset(edge: .top, spacing: 0) {
            TitleLine(title: link.project(project)?.name ?? link.name, place: link.project(project)?.coordinator?.id == chat ? link.name : link.thread(chat)?.title ?? link.name, hasBack: true) {}
        }
        .onPaper()
        .toolbar(.hidden, for: .navigationBar)
        .watching(chat, on: link)
        .onChange(of: current, initial: true) { _, new in
            guard let new else { return }
            if shown == nil || (follows(new) && phase != .asking) { show(new) }
        }
        // Its card was pressed in the list beside this page.
        .onChange(of: app.opened) { if phase != .sending, isOver, let current { show(current) } }
        .task(id: shown?.id) {
            isReady = false
            try? await Task.sleep(for: .milliseconds(500))
            isReady = !Task.isCancelled
        }
        .sensoryFeedback(trigger: phase) { _, new in
            guard case .done(let problem) = new else { return nil }
            return problem == nil ? .success : .error
        }
    }

    /// The next question of the same form comes up by itself.
    private func follows(_ new: RemoteAsk) -> Bool { shown?.form != nil && shown?.form == new.form && shown?.id != new.id }

    private func show(_ ask: RemoteAsk) {
        shown = ask
        phase = .asking
    }

    @ViewBuilder private var asking: some View {
        if let shown {
            let isOff = isOver || !isReady
            Group {
                if let question = shown.question {
                    QuestionView(question: question, options: shown.options, who: who, goesOn: shown.holdsTurn == false, isOff: isOff,
                                 kept: link.answer(to: shown, in: chat), keep: { link.setAnswer(.init(picked: $0, words: $1), to: shown, in: chat) },
                                 answer: { option, words in answer(option, words, option == AgentChatQuestion.skipID ? "It goes on without your answer." : "It goes on with your answer.") },
                                 move: { back in send("", isGiven: !back) { .move(id: $0, chat: chat, request: shown.id, back: back) } })
                        .id(shown.id)
                } else {
                    PermissionView(ask: PhoneAsk(shown, mac: link.name), who: who, place: link.project(project)?.folderLine ?? "", isOff: isOff,
                                   allow: { option in allow(option) }, deny: { option in answer(option.id, nil, "It knows, and looks for another way.") })
                        .id(shown.id)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if isOver {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(current == nil ? "This was answered, or isn\u{2019}t needed any more." : "It asks something else now.").bold()
                        if let current { Button("Show It") { show(current) }.buttonStyle(.inkSmall) }
                    }
                    .padding(15).frame(maxWidth: .infinity, alignment: .leading).paperCard(.signal).padding(.horizontal, 18).padding(.bottom, 8).background(Color.paper)
                }
            }
        } else if link.chats[chat] != nil || link.gone.contains(chat) {
            VStack(spacing: 16) {
                Text("Nothing waits for you here any more.").soft()
                NavigationLink("Open the Chat", value: Page.chat(mac: link.id, project: project, chat)).buttonStyle(.inkSmall)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let trouble = link.troubleText {
            VStack { TroubleView(link: link, text: trouble); Spacer() }.padding(18)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func allow(_ option: RemoteAsk.Option) {
        Task {
            switch await Owner.confirm("Allow this on \(link.name)") {
            // While the phone looked at the person's face the agent may have moved on.
            case .yes: if !isOver { answer(option.id, nil, "It is working again.") }
            case .no: break
            case .noPasscode: said = ""; phase = .done(problem: "This iPhone has no passcode, so anyone holding it could allow this. Set one in Settings first.")
            }
        }
    }

    private func answer(_ option: String?, _ words: [String]?, _ line: String) {
        guard let shown else { return }
        send(line) { .answer(id: $0, chat: chat, request: shown.id, option: option, words: words) }
    }

    private func send(_ line: String, isGiven: Bool = true, _ make: @escaping (String) -> RemoteRequest) {
        guard phase == .asking, !isOver else { return }
        said = line
        phase = .sending
        let asked = shown?.id, given = isGiven ? shown : nil
        Task {
            let problem = await link.press(make)
            // At once: the next question may be on screen already.
            if problem == nil, let given { link.setAnswer(nil, to: given, in: chat) }
            // What comes after it is said a moment later: the next question of a form, or nothing.
            let end = Date().addingTimeInterval(2)
            while problem == nil, shown?.id == asked, current?.id == asked, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
            guard shown?.id == asked, phase == .sending else { return }
            if problem == nil, let current, follows(current) { show(current) } else { phase = .done(problem: problem) }
        }
    }
}

private struct PermissionView: View {
    let ask: PhoneAsk
    let who: String
    let place: String
    let isOff: Bool
    let allow: (RemoteAsk.Option) -> Void
    let deny: (RemoteAsk.Option) -> Void
    /// The end of what it wants was on screen once: only then it can be allowed.
    @State private var isRead = false
    @State private var seen = Seen()
    /// Where the next press of "Show More" goes: how far down the page.
    @State private var next: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        // The buttons stand below the page, not over it: what they cover would count as seen.
        VStack(spacing: 0) {
            ScrollViewReader { page in
                scroll
                    // Once the mark is where it goes.
                    .onChange(of: next) { go(on: page) }
                if !size.isAccessibilitySize { BottomBar { buttons { if seen.next == next { go(on: page) } else { next = seen.next } } }.disabled(isOff) }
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
                Text("Let \(who) \(ask.verb)?").font(.display).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 9) {
                    Text(ask.lead).font(.small).soft()
                    ForEach(Array(ask.parts.enumerated()), id: \.offset) { _, part in
                        switch part {
                        case .code(let text): CodeView(text: text)
                        case .change(let path, let lines): DiffView(path: path, lines: lines)
                        case .note(let text): Text(verbatim: text).font(.subheadline)
                        // As it was written: drawn as a page, a table or a link would leave things out.
                        case .plan(let text): CodeView(text: text)
                        }
                    }
                }
                Color.clear.frame(height: 1).accessibilityHidden(true).onScrollVisibilityChange(threshold: 1) { if $0 { isRead = true } }
                if ask.isCut {
                    Label("This is only the start of it. Read the rest and allow it on the Mac.", systemImage: "scissors").font(.subheadline.bold()).foregroundStyle(Color.signal)
                }
                if let why = ask.why {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Why, in its own words").font(.small).soft()
                        Text(verbatim: "\u{201C}\(why)\u{201D}")
                    }
                }
                if !place.isEmpty { HStack(alignment: .firstTextBaseline, spacing: 14) { Text("Where").soft(); Text(verbatim: place).bold() }.font(.subheadline) }
                // Large letters: buttons that stay would leave no room to read.
                if size.isAccessibilitySize { VStack(spacing: 10) { buttons {} }.disabled(isOff) }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) { Color.clear.frame(height: 1).id(Self.next).padding(.top, next).accessibilityHidden(true) }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { seen.top = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { seen.bottom = $0 }
    }

    @ViewBuilder private func buttons(showMore: @escaping () -> Void) -> some View {
        if !ask.allow.isEmpty, !isRead, !size.isAccessibilitySize {
            Button("Show More", action: showMore).buttonStyle(.inkPrimary)
        } else {
            ForEach(ask.allow, id: \.id) { option in
                Button { allow(option) } label: { Label(ask.allow.count == 1 ? "Allow Once" : option.name, systemImage: "faceid") }.buttonStyle(.inkPrimary)
            }
        }
        if let option = ask.deny { Button("Don\u{2019}t Allow") { deny(option) }.buttonStyle(.ink) }
        if ask.hasMoreOnTheMac, !ask.isCut {
            Text("\u{201C}Always allow\u{201D} can only be set on the Mac.").font(.small).soft().fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct QuestionView: View {
    let question: AgentChatQuestion
    let options: [RemoteAsk.Option]
    let who: String
    let goesOn: Bool
    let isOff: Bool
    /// What was picked and written before, on this page or before it was left.
    let kept: PhoneLink.Answer?
    let keep: (Set<Int>, String) -> Void
    /// An option's id, or words.
    let answer: (String?, [String]?) -> Void
    let move: (_ back: Bool) -> Void
    @State private var picked: Set<Int> = []
    @State private var words = ""
    @FocusState private var isWriting: Bool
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
                if let position = question.position { Text("Question \(position.index + 1) of \(position.count)").font(.small).soft() }
                Text(verbatim: question.text).font(question.text.count < 90 ? .display : .title3.bold()).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if let source = question.source { Label("\(source) asks this, not the agent itself", systemImage: "exclamationmark.bubble").font(.subheadline).foregroundStyle(Color.signal) }
                if goesOn { Text("It goes on with other work while it waits.").font(.subheadline).soft() }
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, choice in choiceRow(index, choice) }
                if question.allowsOther {
                    VStack(alignment: .leading, spacing: 6) {
                        if !question.options.isEmpty { Text("Or say it your way").font(.subheadline).soft() }
                        Group {
                            let hint = Text("Your answer").foregroundStyle(Color.inkSoft)
                            if question.isSecret { SecureField("Your answer", text: typed, prompt: hint) } else {
                                TextField("Your answer", text: typed, prompt: hint, axis: .vertical).lineLimit((textSize.isAccessibilitySize ? 1 : 3)...8)
                            }
                        }
                        .focused($isWriting)
                        .padding(13)
                        .opacity(wordsCount ? 1 : 0.45)
                        .paperCard(corner: 14)
                        .keptInSight(while: isWriting)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar {
                Button("Send Answer", action: send).buttonStyle(.inkPrimary).disabled(picked.isEmpty && ownWords.isEmpty)
                HStack(spacing: 10) {
                    if question.canGoBack { Button("Back") { move(true) }.buttonStyle(.ink) }
                    if question.wasAnswered { Button("Keep My Answer") { move(false) }.buttonStyle(.ink) }
                    else if options.contains(where: { $0.id == AgentChatQuestion.skipID }) { Button("Skip") { answer(AgentChatQuestion.skipID, nil) }.buttonStyle(.ink) }
                }
            }
            .disabled(isOff)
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
                Text("\(index + 1)").font(.small).foregroundStyle(isOn ? Color.card : .ink).frame(width: 28, height: 28)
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
            .paperCard(isOn ? .ink : nil, corner: 15)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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

/// "Sending to Mac mini", then "Mac mini has it": it counts only once that Mac says so.
struct SentView: View {
    let link: PhoneLink
    let isThere: Bool
    let problem: String?
    let line: String
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var isStill
    @State private var turns = 0.0

    var body: some View {
        VStack(spacing: 13) {
            ZStack {
                Circle().trim(from: 0, to: isThere || problem != nil ? 1 : 0.7).stroke(isThere ? Color.good : .signal, style: .init(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(turns))
                if isThere { Image(systemName: "checkmark").font(.largeTitle.bold()).foregroundStyle(Color.good) }
                if problem != nil { Image(systemName: "exclamationmark").font(.largeTitle.bold()).foregroundStyle(Color.signal) }
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)
            Text(isThere ? "\(link.name) has it" : problem != nil ? "That didn\u{2019}t go through" : "Sending to \(link.name)").font(.display)
            Text(problem ?? (isThere ? line : "It counts only once your Mac says so.")).soft()
        }
        .multilineTextAlignment(.center)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isThere || problem != nil { BottomBar { Button(isThere ? "Done" : "Back", action: close).buttonStyle(.inkPrimary) } }
        }
        .onAppear { if !isStill { withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { turns = 360 } } }
        .accessibilityElement(children: .contain)
    }
}
