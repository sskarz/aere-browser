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
    /// The owner is asked for.
    @State private var isConfirming = false
    /// An answer after which the agent never asks was pressed.
    @State private var warning: FreeMode?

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
        .warns(of: $warning)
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
                    let fallbackID = AgentQuestionReferences.sameTurnArtifactID(in: link.chats[chat]?.entries ?? [])
                    let linked = AgentQuestionReferences.linkedArtifact(for: question, in: link.artifacts(of: project), fallbackID: fallbackID)
                    QuestionView(question: question, options: shown.options, isOff: isOff, phase: phase, fits: fits,
                                 linkedArtifact: linked, threadTitle: questionThreadTitle,
                                 kept: link.answer(to: shown, in: chat), keep: { link.setAnswer(.init(picked: $0, words: $1), to: shown, in: chat) },
                                 answer: { option, words in answer(option, words, as: option == AgentChatQuestion.skipID ? AgentChatQuestion.skipID : "send") },
                                 move: { back in send(as: back ? "back" : "keep", isGiven: !back) { .move(id: $0, chat: chat, request: shown.id, back: back) } },
                                 openArtifact: { id in
                                     close()
                                     app.open(artifact: id, in: chat, of: project, on: link.id)
                                 },
                                 viewThread: {
                                     close()
                                     if let proj = link.project(project) {
                                         app.show([app.page(of: chat, in: proj, on: link.id)])
                                     } else {
                                         app.show([.chat(mac: link.id, project: project, chat)])
                                     }
                                 })
                } else {
                    PermissionView(ask: PhoneAsk(shown, takesLasting: link.takesFreeModes), agent: agent, place: PhoneText.place(of: link.chats[chat]?.state, line: link.project(project)?.folderLine, on: link.name), isOff: isOff, phase: phase, fits: fits,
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

    private var agent: String { link.chats[chat]?.state.agentName ?? "The agent" }

    private var questionThreadTitle: String? {
        if let proj = link.project(project), proj.coordinator?.id == chat { return nil }
        guard let thread = link.thread(chat) else { return nil }
        let parts = [thread.label, thread.title].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func allow(_ option: RemoteAsk.Option) {
        // "Always allow in this project" is host-gated and project-scoped; confirm via `Owner.isAsked` identically to Allow Once.
        if !PhoneAsk.isAlwaysInProject(option) {
            // What comes after a plan may be a mode in which the agent never asks, and anything else may be allowed for good.
            let isPlan = shown?.tool.plan != nil
            if isPlan ? AgentModeLook(value: option.id, name: option.name) == .free : PhoneAsk.lasts(option) {
                let asked = shown?.id
                return warning = FreeMode(link: link, agent: agent, value: option.id, name: option.name, way: isPlan ? .plan : .forGood, machine: shown?.machine.map(PhoneText.visible)) { if !isOver, shown?.id == asked { answer(option.id, nil, as: option.id) } }
            }
        }
        guard Owner.isAsked else { return answer(option.id, nil, as: option.id) }
        // (A key that is held down comes again and again.)
        guard !isConfirming else { return }
        isConfirming = true
        let asked = shown?.id
        Task {
            defer { isConfirming = false }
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
        guard Owner.isAsked else { return send() }
        guard !isConfirming else { return }
        isConfirming = true
        Task {
            defer { isConfirming = false }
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
        send(as: button) { PhoneAsk.answerRequest(id: $0, chat: chat, ask: shown, optionID: option, words: words) }
    }

    private func send(as button: String, isGiven: Bool = true, _ make: @escaping (String) -> RemoteRequest) {
        guard phase == .asking, !isOver else { return }
        phase = .sending(button)
        problem = nil
        let isNo = shown?.question?.change != nil ? button == AgentChatQuestion.skipID : shown?.question == nil && !(shown.map { PhoneAsk($0, takesLasting: link.takesFreeModes).allows(button) } ?? false)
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
    let agent: String
    let place: String
    let isOff: Bool
    let phase: AskScreen.Phase
    let fits: AskFits
    let allow: (RemoteAsk.Option) -> Void
    let deny: (RemoteAsk.Option) -> Void
    @AppStorage(Owner.key) private var asksOwner = true
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 0) {
            scroll
            if !size.isAccessibilitySize { AskBar(wraps: ask.allowButtons.count + ask.denyOptions.count > 3 || ask.alwaysInProject != nil) { buttons }.disabled(isOff).measured { fits.buttons = $0 } }
        }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                Text(verbatim: ask.heading(agent)).font(.display).fontDesign(.serif).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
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
                if ask.allow.isEmpty, !ask.isCut { Text("This can only be allowed on the Mac.").font(.subheadline.bold()).foregroundStyle(Color.signal) }
                if ask.isCut {
                    Label("This is only the start of it. Read the rest and allow it on the Mac.", systemImage: "scissors").font(.subheadline.bold()).foregroundStyle(Color.signal)
                }
                if let why = ask.why {
                    Text(verbatim: "\u{201C}\(why)\u{201D}").accessibilityLabel("In its own words: \(why)")
                }
                Text(verbatim: "On \(place)").font(.subheadline.bold()).soft()
                // Large letters: buttons that stay would leave no room to read.
                if size.isAccessibilitySize { VStack(spacing: 6) { buttons }.disabled(isOff).onAppear { fits.buttons = 0 } }
            }
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .measured { fits.content = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        // There is more of it below.
        .scrollIndicatorsFlash(trigger: fits.isAtRest)
        .scrollIndicatorsFlash(onAppear: true)
    }

    @ViewBuilder private var buttons: some View {
        let once = ask.allow.filter { !PhoneAsk.lasts($0) }
        ForEach(ask.allowButtons, id: \.id) { option in
            let isAlwaysInProject = PhoneAsk.isAlwaysInProject(option)
            // For good is the second thing to press, in the agent's own words: they say how far it goes.
            let isLast = isAlwaysInProject || (PhoneAsk.lasts(option) && !ask.isPlan), isOnly = !isLast && once.count == 1
            let button = Button { allow(option) } label: { AskButton(key: option.id, words: isOnly && !ask.isPlan && ask.machine == nil ? (ask.isHeld ? option.name.capitalized : "Allow Once") : option.name, icon: asksOwner ? .face : nil, phase: phase, color: isLast ? .ink : .card) }
                .buttonStyle(InkButton(isPrimary: !isLast)).keyboardShortcut(isOnly && (!ask.isPlan || ask.allow.count == 1) ? KeyboardShortcut(.return, modifiers: .command) : nil).place(isAlwaysInProject ? "always in project" : isLast ? "allow for good" : "allow")
            if isAlwaysInProject {
                button.accessibilityIdentifier("aere.ask.alwaysInProject")
            } else {
                button
            }
        }
        ForEach(Array(ask.denyOptions.enumerated()), id: \.offset) { _, option in
            let trimmed = option.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = ask.isPlan || ask.denyOptions.count > 1 ? trimmed : "Don\u{2019}t Allow"
            Button { deny(option) } label: { AskButton(key: option.id, words: name.isEmpty ? "Don\u{2019}t Allow" : name, phase: phase, color: .signal, isNo: true).frame(maxWidth: .infinity) }.buttonStyle(.word)
        }
    }
}

private struct QuestionView: View {
    let question: AgentChatQuestion
    let options: [RemoteAsk.Option]
    let isOff: Bool
    let phase: AskScreen.Phase
    let fits: AskFits
    /// Option A linked artifact detected from the question (nil if none).
    var linkedArtifact: AgentQuestionArtifact?
    /// Origin thread title for the quiet bottom footer bar (nil outside a thread).
    var threadTitle: String?
    /// What was picked and written before, on this page or before it was left.
    let kept: PhoneLink.Answer?
    let keep: (Set<Int>, String) -> Void
    /// An option's id, or words.
    let answer: (String?, [String]?) -> Void
    let move: (_ back: Bool) -> Void
    var openArtifact: ((UUID) -> Void)?
    var viewThread: (() -> Void)?
    @State private var picked: Set<Int> = []
    @State private var words = ""
    @State private var clamp = AgentQuestionText.ClampState()
    @FocusState private var isWriting: Bool
    /// Around the number of a choice.
    @ScaledMetric(relativeTo: .footnote) private var markSide = 28.0
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var verticalSize

    private var hasAnswer: Bool { !picked.isEmpty || !ownWords.isEmpty }
    private var ownWords: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// One thing is the answer: the choice, while there is one. What was written stays, and counts again without it.
    private var wordsCount: Bool { question.multiSelect || picked.isEmpty }
    private var isCompactHeight: Bool { verticalSize == .compact }
    private var displayText: String { AgentQuestionText.compact(question.text) }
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
                ClampedQuestionText(
                    text: displayText,
                    font: displayText.count < 90 ? .display : .title3.bold(),
                    fontDesign: displayText.count < 90 ? .serif : .rounded,
                    toggleFont: .subheadline.weight(.bold),
                    resetID: question.text,
                    clamp: $clamp
                )
                if let source = question.source { Label("\(source) asks this, not the agent itself", systemImage: "exclamationmark.bubble").font(.subheadline).foregroundStyle(Color.signal) }
                if let linkedArtifact, let openArtifact {
                    QuestionArtifactChip(artifact: linkedArtifact, isCompact: isCompactHeight) { openArtifact(linkedArtifact.id) }
                }
                ForEach(Array(question.options.enumerated()), id: \.offset) { index, choice in choiceRow(index, choice) }
                if question.allowsOther {
                    VStack(alignment: .leading, spacing: 6) {
                        WritingBox(hint: question.options.isEmpty ? "Your answer" : "Something else", text: typed, lines: (textSize.isAccessibilitySize || !question.options.isEmpty ? 1 : 3)...8, isSecret: question.isSecret, isWriting: $isWriting, send: { if !isOff, hasAnswer { send() } })
                            .opacity(wordsCount || ownWords.isEmpty ? 1 : 0.7)
                    }
                    .padding(.top, 4)
                }
                if isCompactHeight, let threadTitle, let viewThread {
                    QuestionThreadFooter(threadTitle: threadTitle, action: viewThread)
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
            VStack(spacing: 0) {
                AskBar {
                    Button(action: send) { AskButton(key: "send", words: "Send Answer", phase: phase) }.buttonStyle(.inkPrimary).keyboardShortcut(isWriting ? nil : .defaultAction).disabled(!hasAnswer)
                    HStack(spacing: 10) {
                        if question.canGoBack { Button { move(true) } label: { AskButton(key: "back", words: "Back", phase: phase, color: .signal).frame(maxWidth: .infinity) }.buttonStyle(.word).accessibilityLabel("Previous Question") }
                        if question.wasAnswered { Button { move(false) } label: { AskButton(key: "keep", words: "Keep My Answer", phase: phase, color: .signal).frame(maxWidth: .infinity) }.buttonStyle(.word) }
                        else if options.contains(where: { $0.id == AgentChatQuestion.skipID }) { Button { answer(AgentChatQuestion.skipID, nil) } label: { AskButton(key: AgentChatQuestion.skipID, words: "Skip", phase: phase, color: .signal).frame(maxWidth: .infinity) }.buttonStyle(.word) }
                    }
                }
                .disabled(isOff)
                if !isCompactHeight, let threadTitle, let viewThread {
                    QuestionThreadFooter(threadTitle: threadTitle, action: viewThread)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                        .background(Color.card)
                }
            }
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
        // The numbers they have on the page.
        .background { if !isWriting, !isOff { ForEach(question.options.indices.prefix(9), id: \.self) { index in ShortcutKey(name: question.options[index].shownLabel, key: KeyEquivalent(Character("\(index + 1)")), with: []) { pick(index) } } } }
        .onChange(of: picked) { keep(picked, words) }
        .onChange(of: words) { keep(picked, words) }
    }

    private func choiceRow(_ index: Int, _ choice: AgentChatQuestion.Choice) -> some View {
        let isOn = picked.contains(index)
        return Button { pick(index) } label: {
            HStack(spacing: 13) {
                Text("\(index + 1)").font(.small).foregroundStyle(isOn ? Color.card : .ink).frame(width: markSide, height: markSide)
                    .background(isOn ? Color.ink : .clear, in: .rect(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(isOn ? Color.ink : .line, lineWidth: 1.6) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(BlocksView.inlineMarkdown(choice.shownLabel)).bold()
                    let detail = [choice.isRecommended ? "Recommended." : nil, choice.detail].compactMap { $0 }.joined(separator: " ")
                    if !detail.isEmpty { Text(BlocksView.inlineMarkdown(detail, role: .subheadline)).font(.subheadline).soft() }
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

    private func pick(_ index: Int) {
        if question.multiSelect { picked.formSymmetricDifference([index]) } else { picked = picked.contains(index) ? [] : [index] }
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
    /// Scroll sideways in compact height when more than 3 buttons appear so none get crushed.
    var wraps = false
    @ViewBuilder var content: Content
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        // On its side a phone has no room for buttons on top of each other.
        Group {
            if height == .compact {
                if wraps {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) { content.fixedSize(horizontal: true, vertical: false) }
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                } else {
                    HStack(spacing: 10) { content }
                }
            } else {
                VStack(spacing: 4) { content }
            }
        }
            .dynamicTypeSize(...(height == .compact ? DynamicTypeSize.xxxLarge : .accessibility5))
            .padding(EdgeInsets(top: 8, leading: 18, bottom: 12, trailing: 18))
            .frame(maxWidth: .infinity)
            .background(Color.card)
            // What goes on below it fades out: there is more than shows.
            .background(alignment: .top) {
                LinearGradient(colors: [.card.opacity(0), .card], startPoint: .top, endPoint: .bottom).frame(height: Self.fade).offset(y: -Self.fade).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
    private static var fade: CGFloat { 22 }
}

/// Renders question text clamped to 2 lines when it actually overflows at the current width and Dynamic Type size,
/// exposing a `More…` / `Less` toggle only when measured overflow exists (never relying on a character-count guess).
struct ClampedQuestionText: View {
    let text: String
    let font: Font
    var fontDesign: Font.Design?
    var toggleFont: Font = .subheadline.weight(.bold)
    var resetID: String?
    var onTextTap: (() -> Void)?
    @Binding var clamp: AgentQuestionText.ClampState
    @State private var fullHeight: CGFloat = 0
    @State private var clampedHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private var overflows: Bool {
        AgentQuestionText.overflowsTwoLines(fullHeight: Double(fullHeight), clampedHeight: Double(clampedHeight))
    }

    var body: some View {
        let base = Text(BlocksView.inlineMarkdown(text, role: fontDesign == .serif ? .titleSerif : .title))
            .font(font)
            .fontDesign(fontDesign)
            .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let onTextTap {
                    base
                        .lineLimit(clamp.isExpanded ? nil : AgentQuestionText.clampedLines)
                        .contentShape(.rect)
                        .onTapGesture(perform: onTextTap)
                } else {
                    base
                        .lineLimit(clamp.isExpanded ? nil : AgentQuestionText.clampedLines)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) {
                base
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    .hidden()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .background(alignment: .topLeading) {
                base
                    .lineLimit(AgentQuestionText.clampedLines)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { clampedHeight = $0 }
                    .hidden()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityAddTraits(.isHeader)

            if overflows {
                Button(clamp.toggleTitle) {
                    withAnimation(isCalm ? .fade : .easeInOut(duration: 0.18)) { clamp.toggle() }
                }
                .font(toggleFont)
                .foregroundStyle(Color.signal)
                .buttonStyle(.press)
                .accessibilityLabel(clamp.toggleAccessibilityLabel)
            }
        }
        .onChange(of: resetID) { clamp = AgentQuestionText.ClampState() }
        .onChange(of: text) { clamp = AgentQuestionText.ClampState() }
    }
}

/// Option A compact inline artifact chip (`a4` v4) shared by `AskScreen` and `NeedsScreen`.
struct QuestionArtifactChip: View {
    let artifact: AgentQuestionArtifact
    var isCompact = false
    let open: () -> Void

    private var icon: PenIcon {
        switch artifact.kind.lowercased() {
        case "image": .picture
        case "design", "slides": .grid
        case "doc": .note
        default: .file
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: isCompact ? 8 : 10) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.paper)
                    .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.line, lineWidth: 1) }
                    .overlay { PenMark(icon, side: isCompact ? 13 : 16).foregroundStyle(Color.ink) }
                    .frame(width: isCompact ? 28 : 42, height: isCompact ? 24 : 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: artifact.chipTitle)
                        .font(.system(isCompact ? .caption : .subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    if !isCompact {
                        Text(verbatim: artifact.metaLine)
                            .font(.caption.weight(.semibold))
                            .soft()
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Open ↗")
                    .font(.system(.caption, design: .rounded, weight: .bold))
                    .foregroundStyle(Color.card)
                    .padding(.horizontal, isCompact ? 8 : 10)
                    .frame(height: isCompact ? 24 : 28)
                    .background(Color.ink, in: .rect(cornerRadius: 8, style: .continuous))
            }
            .padding(.horizontal, isCompact ? 8 : 10)
            .padding(.vertical, isCompact ? 5 : 8)
            .background {
                RoundedRectangle(cornerRadius: isCompact ? 10 : 13, style: .continuous)
                    .fill(Color.ink.opacity(0.05))
                    .overlay {
                        RoundedRectangle(cornerRadius: isCompact ? 10 : 13, style: .continuous)
                            .strokeBorder(Color.ink, lineWidth: 1.5)
                    }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pressRow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(artifact.spokenLabel)
        .accessibilityHint("Opens the artifact")
        .accessibilityAddTraits(.isButton)
    }
}

/// Quiet hairline bottom footer bar on question cards (`From <thread title>    View thread ↗`).
struct QuestionThreadFooter: View {
    let threadTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.line)
                .frame(height: 1)
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    Text("From ").soft()
                    Text(verbatim: threadTitle).fontWeight(.bold).foregroundStyle(Color.ink)
                }
                .font(.caption)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text("View thread").foregroundStyle(Color.ink)
                        Text("↗").foregroundStyle(Color.signal)
                    }
                    .font(.system(.caption, design: .rounded, weight: .bold))
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityLabel("View thread \(threadTitle)")
            }
            .padding(.top, 4)
        }
    }
}
