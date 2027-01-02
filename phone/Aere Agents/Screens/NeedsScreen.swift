//
//  NeedsScreen.swift
//  Aere Agents
//
//  What needs the person, answered right there (docs/features/iphone-look.md).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct NeedsScreen: View {
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let macs = app.shown, deck = app.deck
        ListPage(title: app.needsSomething ? "Needs you" : "Nothing needs you") {
            VStack(alignment: .leading, spacing: 0) {
                AlertOffer()
                ForEach(macs.links.flatMap { link in link.signInsShown.map { Signing(link: link, agent: $0) } }) { one in
                    SignInCard(link: one.link, agent: one.agent).padding(.bottom, 17).transition(isCalm ? AnyTransition.opacity : AnyTransition(SlidesOff()))
                }
                ForEach(deck.cards) { card in
                    if let link = macs[card.need.mac] {
                        NeedCard(need: card.need, link: link, isTicked: deck.ticked.contains(card.need.id), isNo: deck.refused.contains(card.need.id)).padding(.bottom, 17).transition(isCalm ? AnyTransition.opacity : AnyTransition(SlidesOff()))
                    }
                }
                ForEach(macs.links) { UndeliveredRows(link: $0) }
            }
            .animation(Feel.far.moving(isCalm) ?? .fade, value: deck.cards)
            .animation(Feel.far.moving(isCalm) ?? .fade, value: macs.links.map(\.signInsShown))
            .motion(value: macs.links.map(\.undelivered.count))
        }
    }
}

/// An agent of a Mac that has to be signed in again.
private struct Signing: Identifiable {
    let link: PhoneLink
    let agent: String
    var id: String { "\(link.id) \(agent)" }
}

/// A card that was answered goes to the side.
private struct SlidesOff: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase.isIdentity ? 1 : 0).offset(x: phase == .didDisappear ? 90 : 0, y: phase == .willAppear ? 24 : 0).rotationEffect(.degrees(phase == .didDisappear ? 3 : 0))
    }
}

/// A short question is answered right here. Anything else opens out of this card.
private struct NeedCard: View {
    let need: PhoneNeed
    let link: PhoneLink
    let isTicked: Bool
    /// The person said no. (Given to it, so that a card on its way out keeps it.)
    var isNo = false
    @State private var picked: String?
    @State private var problem: String?
    @State private var clamp = AgentQuestionText.ClampState()
    /// What came up under a finger isn't answered by it.
    @State private var isReady = false
    /// It stays on the card while that is ticked and goes.
    @State private var ask: RemoteAsk?
    private let app = AppModel.shared
    @Environment(\.dynamicTypeSize) private var textSize

    private var newest: RemoteAsk? { link.chats[need.id]?.state.ask }
    private var linkedArtifact: AgentQuestionArtifact? {
        guard let question = ask?.question else { return nil }
        let fallbackID = AgentQuestionReferences.sameTurnArtifactID(in: link.chats[need.id]?.entries ?? [])
        return AgentQuestionReferences.linkedArtifact(for: question, in: link.artifacts(of: need.projectID), fallbackID: fallbackID)
    }
    private var threadFooterTitle: String? {
        guard need.isQuestion, ask?.question != nil else { return nil }
        let parts = [need.thread.label, need.thread.title].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    private var compactQuestionText: String {
        AgentQuestionText.compact(ask?.question?.text ?? (need.thread.line.isEmpty ? need.thread.title : need.thread.line))
    }

    /// Few and short, and nothing else to say about them.
    private var choices: [(id: String, choice: AgentChatQuestion.Choice)] {
        guard let ask, ask.form == nil, let question = ask.question, question.change == nil, question.position == nil, !question.multiSelect, question.source == nil, question.text.count < 160, (2...3).contains(question.options.count),
              question.options.allSatisfy({ $0.shownLabel.count <= 34 && ($0.detail ?? "").count <= 60 }) else { return [] }
        let all = question.options.enumerated().map { (id: "choice.\($0.offset)", choice: $0.element) }
        return all.allSatisfy { one in ask.options.contains { $0.id == one.id } } ? all : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { app.open(need) } label: {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 9) {
                        if let project = need.project { ProjectMark(stored: project.icon, side: 28) } else { AgentMark(kind: need.thread.agent, side: 22).frame(minWidth: 28) }
                        // Under each other in large letters: beside each other the name was cut.
                        let row = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 9))
                        row {
                            Text(need.project?.name ?? need.thread.title).font(.subheadline.weight(.heavy)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            if let since = need.thread.since { TimelineView(.everyMinute) { _ in Text(PhoneText.ago(since)).font(.small).soft() }.opacity(isTicked ? 0 : 1) }
                        }
                    }
                    if ask?.question == nil {
                        title.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityHint(need.isQuestion ? "Shows exactly what it asks" : "Opens its chat")
            if ask?.question != nil {
                ClampedQuestionText(
                    text: compactQuestionText,
                    font: .headline,
                    toggleFont: .caption.weight(.bold),
                    resetID: ask?.id,
                    onTextTap: { app.open(need) },
                    clamp: $clamp
                )
                .padding(.top, 9)
            }
            if let linkedArtifact {
                QuestionArtifactChip(artifact: linkedArtifact) {
                    app.open(artifact: linkedArtifact.id, in: need.id, of: need.projectID, on: need.mac)
                }
                .padding(.top, 10)
            }
            answers.padding(.top, 13)
            if let threadFooterTitle {
                QuestionThreadFooter(threadTitle: threadFooterTitle) {
                    app.show([need.project.map { app.page(of: need.thread.id, in: $0, on: need.mac) } ?? .chat(mac: need.mac, project: need.projectID, need.thread.id)])
                }
                .padding(.top, 10)
            }
            if let problem { Text(problem).font(.subheadline).foregroundStyle(Color.signal).padding(.top, 10) }
        }
        .padding(EdgeInsets(top: 13, leading: 14, bottom: 14, trailing: 14))
        .overlay(alignment: .topTrailing) {
            ZStack {
                DrawnTick(isOn: isTicked && !isNo)
                if isTicked, isNo { PenMark(.close, side: 21).foregroundStyle(Color.ink).transition(.scale(scale: 0.5).combined(with: .opacity)) }
            }
            .padding(.top, 8).padding(.trailing, 14)
            .animation(.fade, value: isTicked)
        }
        .onInk()
        .place(NeedDeck.place(need.id))
        .disabled(isTicked || picked != nil)
        .watching(need.id, on: link)
        .onChange(of: newest, initial: true) { _, new in if let new, picked == nil, !isTicked { ask = new } }
        // The Mac may still have it when the tick is gone: then it can be answered again.
        .onChange(of: isTicked) {
            guard !isTicked else { return }
            picked = nil
            if let newest { ask = newest }
        }
        .animation(.fade, value: ask?.id)
        .onChange(of: ask?.id) { clamp = AgentQuestionText.ClampState() }
        .task(id: ask?.id) {
            isReady = false
            try? await Task.sleep(for: .milliseconds(500))
            isReady = !Task.isCancelled
        }
        .sensoryFeedback(.success, trigger: isTicked) { _, isTicked in isTicked }
    }

    @ViewBuilder private var title: some View {
        if let ask, ask.question == nil {
            let asked = PhoneAsk(ask)
            VStack(alignment: .leading, spacing: 9) {
                Text(verbatim: asked.isHeld ? PhoneText.waiting(ask, agent: need.thread.agentName).title : asked.heading()).font(.headline)
                if case .code(let text)? = asked.machine == nil ? asked.parts.first : asked.parts.last {
                    Text(verbatim: text).font(.code).fontDesign(.monospaced).lineLimit(textSize.isAccessibilitySize ? 4 : 2).truncationMode(.tail).padding(.horizontal, 10).padding(.vertical, 7).background(Color.ink.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
                }
            }
        } else {
            Text(BlocksView.inlineMarkdown(compactQuestionText, role: .headline))
                .font(.headline)
                .lineLimit(ask?.question != nil ? clamp.lineLimit : (textSize.isAccessibilitySize ? 6 : 4))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var answers: some View {
        if choices.isEmpty || ask == nil {
            Button(!need.isQuestion ? "Open" : ask != nil && ask?.question == nil ? "Look at It" : "Answer") { app.open(need) }.buttonStyle(AnswerButton(isPicked: true)).place("look \(need.id)")
        } else if let ask {
            // Numbered, as where the whole question is.
            VStack(spacing: 7) {
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, one in
                    let detail = [one.choice.isRecommended ? "Recommended" : nil, one.choice.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
                    Button { answer(one.id, to: ask) } label: {
                        HStack(spacing: 11) {
                            Text("\(index + 1)").font(.small).opacity(0.68).frame(minWidth: 16).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(BlocksView.inlineMarkdown(one.choice.shownLabel))
                                if !detail.isEmpty { Text(BlocksView.inlineMarkdown(detail, role: .caption)).font(.caption.bold()).opacity(0.68) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if picked == one.id, !isTicked { LoopMark(side: 16, color: .card) }
                        }
                    }
                    .buttonStyle(AnswerButton(isPicked: picked == one.id, isRow: true))
                    // A finger that is down on one question never lands on the next one.
                    .id("\(ask.id) \(one.id)")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .place("answers \(need.id)")
            .disabled(!isReady)
        }
    }

    /// `ask`: the one that was on the card when it was pressed.
    private func answer(_ option: String, to ask: RemoteAsk) {
        guard picked == nil, isReady, self.ask?.id == ask.id, newest?.id == ask.id else { return }
        picked = option
        problem = nil
        app.deck.hold(need.id)
        Task {
            problem = await link.press { .answer(id: $0, chat: need.id, request: ask.id, option: option, words: nil) }
            guard problem == nil else {
                picked = nil
                return app.deck.release(need.id)
            }
            link.setAnswer(nil, to: ask, in: need.id)
            app.deck.tick(need.id)
            app.coach.did("answer")
        }
    }
}

struct AnswerButton: ButtonStyle {
    /// Filled with ink.
    var isPicked = false
    /// One of a list, its words at the left.
    var isRow = false
    @Environment(\.accessibilityReduceMotion) private var isCalm

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded, weight: .heavy))
            .multilineTextAlignment(isRow ? .leading : .center)
            .padding(.horizontal, isRow ? 14 : 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: .infinity)
            .foregroundStyle(isPicked ? Color.card : .ink)
            .background(isPicked ? Color.ink : Color.line.opacity(0.6), in: .rect(cornerRadius: 13, style: .continuous))
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed && !isCalm ? 0.96 : 1)
            .animation(isCalm ? .fade : Feel.panel.animation, value: configuration.isPressed)
            .animation(.fade, value: isPicked)
    }
}

/// Messages that didn't arrive: nobody would look for them in their chats.
private struct UndeliveredRows: View {
    let link: PhoneLink
    /// Its project is gone, so there is no page that could show it.
    @State private var lost: PhoneLink.Outgoing?
    private let app = AppModel.shared

    var body: some View {
        if !link.undelivered.isEmpty { PenHeading(text: "Not sent").padding(.leading, 6).padding(.top, 6).padding(.bottom, 9) }
        ForEach(link.undelivered) { message in
            let project = link.project(message.project), isPlain = message.project == RemoteWire.noProject
            Button { if project == nil, !isPlain { lost = message } else { app.open(message, on: link) } } label: {
                HStack(spacing: 13) {
                    if isPlain { AgentMark(kind: message.chat.flatMap { link.thread($0)?.agent } ?? "", side: 26).frame(minWidth: 38) } else { ProjectMark(stored: project?.icon, side: 38) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project?.name ?? (isPlain ? message.chat.flatMap { link.thread($0)?.title } ?? "New chat" : "A project that is gone")).bold().lineLimit(1)
                        Text(message.text).font(.subheadline).soft().lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    NeedDot()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 62)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.pressRow)
            .accessibilityHint("Shows it, to send it again or remove it")
            .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { app.takeBack(message, on: link) } }
            .alert("Its project is gone", isPresented: Binding { lost?.id == message.id } set: { if !$0 { lost = nil } }) {
                Button("Copy") { UIPasteboard.general.string = message.text; link.discard(message.id) }
                Button("Remove") { link.discard(message.id) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: message.text) }
            .inkQuestion()
            .coversPages(lost?.id == message.id)
        }
    }
}
