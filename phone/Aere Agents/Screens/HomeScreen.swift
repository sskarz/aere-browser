//
//  HomeScreen.swift
//  Aere Agents
//
//  What needs the person first, answered right there, then the projects (docs/features/iphone-look.md).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.topRow) private var row
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        // Without a Mac the first run is over it.
        Group { if app.shown.links.isEmpty { Color.clear.onPaper() } else { list } }
            .toolbar(.hidden, for: .navigationBar)
    }

    /// (Also behind a page that lies over it: it would move while that one comes.)
    private var isUnderCoach: Bool { app.coach.move != nil && (app.showsCoach || !app.path.isEmpty) }

    private var list: some View {
        let macs = app.shown, deck = app.deck
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HomeTop()
                ForEach(macs.links) { MacTrouble(link: $0) }
                AlertOffer()
                ForEach(deck.cards) { card in
                    if let link = macs[card.need.mac] {
                        NeedCard(need: card.need, link: link, isTicked: deck.ticked.contains(card.need.id), isNo: deck.refused.contains(card.need.id)).padding(.bottom, 17).transition(isCalm ? AnyTransition.opacity : AnyTransition(SlidesOff()))
                    }
                }
                ForEach(macs.links) { UndeliveredRows(link: $0) }
                ForEach(macs.links) { Projects(link: $0, isOnly: macs.links.count == 1) }
            }
            .padding(.horizontal, 14)
            .padding(.top, row?.taken == 0 ? 14 : 6)
            // Under the card that shows a move.
            .padding(.top, isUnderCoach ? 66 : 0)
            .padding(.bottom, 22)
            .animation(Feel.far.moving(isCalm) ?? .fade, value: deck.cards)
            .animation(Feel.far.moving(isCalm) ?? .fade, value: isUnderCoach)
            .motion(value: macs.links.map { "\($0.trouble == nil)\($0.projects.count)\($0.undelivered.count)" })
        }
        .startsAtTop(row)
        .refreshable { macs.wake(); try? await Task.sleep(for: .seconds(1)) }
        .overlay(alignment: .top) { if row?.taken != 0 { ClockFade() } }
        .overlay { ComposerVeil() }
        .safeAreaInset(edge: .bottom, spacing: 0) { Composer() }
        .background { PaperDots().ignoresSafeArea() }
        .onPaper()
        .onChange(of: macs.needs, initial: true) { deck.look(at: macs.needs) }
    }
}

/// A card that was answered goes to the side.
private struct SlidesOff: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase.isIdentity ? 1 : 0).offset(x: phase == .didDisappear ? 90 : 0, y: phase == .willAppear ? 24 : 0).rotationEffect(.degrees(phase == .didDisappear ? 3 : 0))
    }
}

// MARK: - The top

/// How things stand, in words and as a drawing.
private struct HomeTop: View {
    @Environment(AppModel.self) private var app
    @Environment(\.topRow) private var row
    @Environment(\.dynamicTypeSize) private var textSize

    private static let numbers = ["One thing needs", "Two things need", "Three things need", "Four things need", "Five things need", "Six things need", "Seven things need", "Eight things need", "Nine things need"]

    private var isWorking: Bool { app.shown.links.contains { link in link.isFresh && link.projects.contains { $0.isWorking } } }
    private var isAway: Bool { app.shown.links.allSatisfy { $0.trouble != nil } }
    private var title: String {
        let count = app.deck.count, links = app.shown.links
        if count > 0 { return count <= Self.numbers.count ? "\(Self.numbers[count - 1]) you" : "\(count) things need you" }
        if isAway { return links.count == 1 ? "\(links[0].name) is away" : "Your Macs are away" }
        if !links.contains(where: \.isFresh) { return "One moment" }
        return isWorking ? "Nothing needs you" : "All quiet"
    }

    var body: some View {
        // The list beside a page on an open iPhone Duo is too narrow for words and drawing.
        ViewThatFits(in: .horizontal) {
            top(hasDrawing: !textSize.isAccessibilitySize).frame(minWidth: 326, idealWidth: 326)
            top(hasDrawing: false)
        }
        .padding(.leading, 8)
        .padding(.trailing, row?.isLeading == false ? row?.taken ?? 0 : 0)
        .padding(.bottom, 20)
        .animation(.fade, value: title)
    }

    private func top(hasDrawing: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.display).fontDesign(.serif).lineSpacing(-3).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                if app.demo == nil { macs } else {
                    Button("Connect Your Mac") { AgentsFirstRun.shared.connect(app) }.buttonStyle(.inkSmall).lineLimit(1).fixedSize().padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hasDrawing { HomeMac(needs: app.deck.count, isWorking: isWorking, isAway: isAway) }
        }
    }

    private var macs: some View {
        Button { app.sheet = .macs } label: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(app.shown.links) { link in
                    HStack(spacing: 8) {
                        if !link.isFresh, link.trouble == nil { LoopMark(side: 13) } else { Circle().fill(link.isFresh ? Color.good : .line).frame(width: 9, height: 9) }
                        Text(link.name).font(.subheadline.bold()).lineLimit(1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(link.name), \(link.isFresh ? "connected" : link.trouble == nil ? "connecting" : "away")")
                }
            }
            .soft()
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityHint("Your Macs")
    }
}

/// The phone, the Mac, and Cue behind it: up while something needs the person, and its eyes are on it. Loops run along the cord only while an agent works.
struct HomeMac: View {
    let needs: Int
    let isWorking: Bool
    let isAway: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private static let size = CGSize(width: 132, height: 118)

    var body: some View {
        let pen = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
        ZStack {
            CueMark(look: needs > 0 ? CGSize(width: -0.7, height: 0.8) : CGSize(width: 0, height: 0.3), isShut: isAway, blinks: true)
                .scaleEffect(0.058).position(x: 85, y: needs > 0 ? 39 : 57)
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isAway ? Color.line : .pictureBlue).stroke(Color.ink, style: pen).frame(width: 82, height: 54).position(x: 83, y: 69)
            Path { path in
                path.addLines([CGPoint(x: 75, y: 96), CGPoint(x: 73, y: 107), CGPoint(x: 93, y: 107), CGPoint(x: 91, y: 96)])
                path.move(to: CGPoint(x: 65, y: 108))
                path.addLine(to: CGPoint(x: 101, y: 108))
            }
            .fill(Color.card).stroke(Color.ink, style: pen)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !isWorking || isCalm)) { time in
                Cord(curl: isAway ? 0 : isWorking ? 1 : 0.22, run: (time.date.timeIntervalSinceReferenceDate / 1.6).truncatingRemainder(dividingBy: 1))
                    .stroke(Color.signal.opacity(isAway ? 0.35 : 1), style: .init(lineWidth: 3.2, lineCap: .round))
            }
            RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Color.pictureCoral).stroke(Color.ink, lineWidth: 3.6).frame(width: 21, height: 37).position(x: 14.5, y: 92.5)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(isCalm ? .fade : Feel.panel.animation, value: needs > 0)
        .animation(isCalm ? .fade : Feel.soft.animation, value: isWorking)
        .animation(.fade, value: isAway)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// From the phone to the Mac's foot. `run`: how far its loops are along, in loops.
nonisolated private struct Cord: Shape {
    var curl: Double
    let run: Double
    var animatableData: Double {
        get { curl }
        set { curl = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let k = curl * 0.42, start = CGPoint(x: 26, y: 92), end = CGPoint(x: 65, y: 108), middle = CGPoint(x: 45.5 + k * 16, y: 122)
        return Path { path in
            for step in 0...90 {
                let t = Double(step) / 90, u = 1 - t, round = 15 * k * sin(.pi * t), angle = t * 11 * .pi - run * 2 * .pi
                let x = u * u * start.x + 2 * u * t * middle.x + t * t * end.x + round * sin(angle), y = u * u * start.y + 2 * u * t * middle.y + t * t * end.y - round * (1 - cos(angle)) * 0.9
                if step == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
        }
    }
}

/// Only while something is wrong with it.
private struct MacTrouble: View {
    let link: PhoneLink

    var body: some View {
        if let trouble = link.troubleText { TroubleView(link: link, text: trouble).padding(.bottom, 17) }
        // It doesn't know this iPhone any more and asks its person anew.
        if case .waiting(let code) = link.state {
            VStack(alignment: .leading, spacing: 10) {
                Text("Press Allow on \(link.name) if it shows this number.").font(.headline)
                DigitsView(code: code)
            }
            .padding(15)
            .onInk()
            .padding(.bottom, 17)
        }
    }
}

// MARK: - What needs the person

/// A short question is answered right here. Anything else opens out of this card.
private struct NeedCard: View {
    let need: PhoneNeed
    let link: PhoneLink
    let isTicked: Bool
    /// The person said no. (Given to it, so that a card on its way out keeps it.)
    var isNo = false
    @State private var picked: String?
    @State private var problem: String?
    /// What came up under a finger isn't answered by it.
    @State private var isReady = false
    /// It stays on the card while that is ticked and goes.
    @State private var ask: RemoteAsk?
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.isInList) private var isInList

    private var newest: RemoteAsk? { link.chats[need.id]?.state.ask }

    /// Few and short, and nothing else to say about them.
    private var choices: [(id: String, choice: AgentChatQuestion.Choice)] {
        guard let ask, ask.form == nil, let question = ask.question, question.position == nil, !question.multiSelect, question.source == nil, question.text.count < 160, (2...3).contains(question.options.count),
              question.options.allSatisfy({ $0.shownLabel.count <= 34 && ($0.detail ?? "").count <= 60 }) else { return [] }
        let all = question.options.enumerated().map { (id: "choice.\($0.offset)", choice: $0.element) }
        return all.allSatisfy { one in ask.options.contains { $0.id == one.id } } ? all : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { app.open(need) } label: {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 9) {
                        ProjectMark(stored: need.project?.icon, side: 28)
                        Text(need.project?.name ?? need.thread.title).font(.subheadline.weight(.heavy)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if let since = need.thread.since { TimelineView(.everyMinute) { _ in Text(PhoneText.ago(since)).font(.small).soft() }.opacity(isTicked ? 0 : 1) }
                    }
                    title.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityHint(need.isQuestion ? "Shows exactly what it asks" : "Opens its chat")
            answers.padding(.top, 13)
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
                Text("Let it \(asked.verb)?").font(.headline)
                if case .code(let text)? = asked.parts.first {
                    Text(verbatim: text).font(.code).fontDesign(.monospaced).lineLimit(2).truncationMode(.tail).padding(.horizontal, 10).padding(.vertical, 7).background(Color.ink.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
                }
            }
        } else {
            // What can be answered here is here to its last word.
            Text(verbatim: ask?.question?.text ?? (need.thread.line.isEmpty ? need.thread.title : need.thread.line)).font(.headline).lineLimit(!choices.isEmpty ? nil : textSize.isAccessibilitySize ? 6 : 4).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var answers: some View {
        if choices.isEmpty || ask == nil {
            Button(!need.isQuestion ? "Open" : ask != nil && ask?.question == nil ? "Look at It" : "Answer") { app.open(need) }.buttonStyle(AnswerButton(isPicked: true)).place("look \(need.id)")
        } else if let ask {
            let isTall = textSize.isAccessibilitySize || isInList || choices.count > 2 || choices.contains { $0.choice.shownLabel.count > 18 }
            let layout = isTall ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 9))
            layout {
                ForEach(choices, id: \.id) { one in
                    let detail = [one.choice.isRecommended ? "Recommended" : nil, one.choice.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
                    Button { answer(one.id, to: ask) } label: {
                        HStack(spacing: 9) {
                            VStack(spacing: 1) {
                                Text(verbatim: one.choice.shownLabel)
                                if !detail.isEmpty { Text(verbatim: detail).font(.caption.bold()).opacity(0.68) }
                            }
                            if picked == one.id, !isTicked { LoopMark(side: 16, color: .card) }
                        }
                    }
                    .buttonStyle(AnswerButton(isPicked: picked == one.id))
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
    @Environment(\.accessibilityReduceMotion) private var isCalm

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded, weight: .heavy))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 50, maxHeight: .infinity)
            .foregroundStyle(isPicked ? Color.card : .ink)
            .background { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(isPicked ? Color.ink : .clear).strokeBorder(Color.ink, lineWidth: 2) }
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed && !isCalm ? 0.96 : 1)
            .animation(isCalm ? .fade : Feel.panel.animation, value: configuration.isPressed)
            .animation(.fade, value: isPicked)
    }
}

// MARK: - Projects

/// Messages that didn't arrive: nobody would look for them in their chats.
private struct UndeliveredRows: View {
    let link: PhoneLink
    /// Its project is gone, so there is no page that could show it.
    @State private var lost: PhoneLink.Outgoing?
    @Environment(AppModel.self) private var app

    var body: some View {
        if !link.undelivered.isEmpty { PenHeading(text: "Not sent").padding(.leading, 8).padding(.top, 6).padding(.bottom, 9) }
        ForEach(link.undelivered) { message in
            let project = link.project(message.project), isPlain = message.project == RemoteWire.noProject
            Button { if project == nil, !isPlain { lost = message } else { app.open(message, on: link) } } label: {
                HStack(spacing: 13) {
                    ProjectMark(stored: project?.icon, side: 38)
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
            .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { link.discard(message.id) } }
            .alert("Its project is gone", isPresented: Binding { lost?.id == message.id } set: { if !$0 { lost = nil } }) {
                Button("Copy") { UIPasteboard.general.string = message.text; link.discard(message.id) }
                Button("Remove") { link.discard(message.id) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: message.text) }
            .inkQuestion()
        }
    }
}

private struct Projects: View {
    let link: PhoneLink
    /// With several Macs each has its name over its projects.
    let isOnly: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        PenHeading(text: isOnly ? "Projects" : link.name).padding(.leading, 8).padding(.top, 8).padding(.bottom, 10)
        ForEach(link.projects) { project in
            let page = Page.project(mac: link.id, project.id)
            Button { app.stopWriting(); app.path = [page] } label: { ProjectRow(project: project, isFresh: link.isFresh, isShown: isShown(project)) }.buttonStyle(.pressRow)
                .opens(page)
                .accessibilityAddTraits(isShown(project) ? .isSelected : [])
        }
        .opacity(link.isFresh ? 1 : 0.6)
        if link.isFresh, link.projects.isEmpty { Text("Make one in Aere on \(link.name).").font(.subheadline).soft().padding(.horizontal, 10) }
    }

    /// Its page is beside this list, on an open iPhone Duo.
    private func isShown(_ project: RemoteProject) -> Bool { app.path.first.map { $0.mac == link.id && $0.project == project.id } ?? false }
}

extension RemoteProject {
    var isWorking: Bool { chats.contains { $0.group == "working" } }
    /// Of the chat that matters most right now.
    var newest: String {
        let line = (chats.first { $0.group == "needsYou" } ?? chats.first { $0.group == "working" } ?? coordinator ?? threads.first)?.line ?? ""
        return line.isEmpty && isWorking ? "Working" : line
    }
}

private struct ProjectRow: View {
    let project: RemoteProject
    let isFresh: Bool
    let isShown: Bool
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.isInList) private var isInList

    var body: some View {
        let isLarge = textSize.isAccessibilitySize, needs = project.chats.contains { $0.group == "needsYou" }, line = project.newest
        HStack(spacing: 13) {
            ProjectMark(stored: project.icon, side: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).bold().lineLimit(isLarge ? 2 : 1)
                if !line.isEmpty { Text(verbatim: line).font(.subheadline).soft().lineLimit(isLarge ? 2 : 1).id(line).transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .trailing) {
                if isFresh, project.isWorking { InkLine().frame(width: 44, height: 14).transition(.opacity) }
                else if needs { NeedDot().transition(.scale.combined(with: .opacity)) }
                else if !isInList { PenMark(.next, side: 15).opacity(0.5).transition(.opacity) }
            }
        }
        .animation(.easeOut(duration: 0.26), value: line)
        .animation(Feel.panel.animation, value: "\(needs)\(project.isWorking)")
        .multilineTextAlignment(.leading)
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 62)
        .background { if isShown { InkSurface(corner: 15, shadow: 0) } }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(needs ? "Needs you" : project.isWorking ? "Working" : "")
    }
}
