//
//  UpdateStep.swift
//  Aere Agents
//
//  (Update from the phone, 2026-12-26) A newer Aere on a Mac, on that Mac's card in "Your Macs": now, or once its agents are done
//  (docs/features/iphone-app.md). Each step takes the place of the one before, and the card grows or shrinks to it.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct UpdateStep: View {
    let link: PhoneLink
    private enum Asks { case no, yes, pressed }
    /// The person pressed "Update now" and sees what that ends. After "Stop and update" once more, if something new is there.
    @State private var asks = Asks.no
    @Environment(AppModel.self) private var app

    private enum Step: Equatable { case none, ready, busy, ends, waits, needsYou, goes, done }

    private var step: Step {
        switch link.updateCard {
        case nil: .none
        case .goes: .goes
        case .done: .done
        case .ready where link.updateIsInNobodysWay: .ready
        case .ready: asks == .no ? .busy : .ends
        case .waits: asks == .yes && !link.updateIsInNobodysWay ? .ends : link.update?.asking?.isEmpty == false ? .needsYou : .waits
        }
    }
    private var newer: RemoteUpdate.Version? {
        switch link.updateCard {
        case .ready(let version), .waits(let version), .goes(let version, _), .done(let version): version
        case nil: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if step != .none {
                ZStack(alignment: .topLeading) { content.id(step).transition(.inTurn) }
            }
            if let problem = link.updateProblem, step != .goes, step != .done {
                Text(problem).font(.subheadline).foregroundStyle(Color.signal).fixedSize(horizontal: false, vertical: true).transition(.opacity)
            }
            ForEach(link.updatableAgents) { AgentUpdateRow(link: link, agent: $0).transition(.opacity) }
        }
        .motion(value: step)
        .motion(value: link.updateProblem)
        .motion(value: link.updatableAgents)
        .motion(value: link.update?.stops.count)
        .onChange(of: step) { _, now in if [.done, .none, .ready].contains(now) || asks == .pressed && [.waits, .needsYou].contains(now) { asks = .no } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch step {
            case .none: EmptyView()
            case .ready:
                title
                main("Update", .get) { link.updateNow() }
            case .busy:
                title
                if let count = link.update?.stops.count, count > 0 {
                    main(count == 1 ? "Update when 1 agent is done" : "Update when \(count) agents are done", .clock) { link.updateWhenDone() }
                } else { main("Update when it isn\u{2019}t in use", .clock) { link.updateWhenDone() } }
                line("Update now", .get) { asks = .yes }
            case .ends:
                let chats = link.update?.stops ?? []
                Text(chats.isEmpty || link.updateEnds.contains(.person) ? "Before you update" : "Updating now stops these").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(chats) { chat in
                    Button { app.open(chat, on: link) } label: { row(chat) }.buttonStyle(.pressRow)
                }
                ForEach(link.updateEnds, id: \.self) { other in
                    if let words = link.updateWouldEnd(other) { Text(words).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading) }
                }
                if link.updateEndsMore { Text("Something else that is open there").frame(maxWidth: .infinity, minHeight: 30, alignment: .leading) }
                main(chats.isEmpty ? "Update anyway" : "Stop and update", .get) {
                    asks = .pressed
                    link.updateNow()
                }
                line("Not now", .close) { asks = .no }
            case .waits:
                title
                said(.clock, link.updateWaitsFor)
                if !link.updateIsInNobodysWay { line("Update now", .get) { asks = .yes } } else { line("Update now", .get) { link.updateNow() } }
                line("Cancel", .close) { link.dontUpdate() }
            case .needsYou:
                title
                said(.ask, "An agent needs you first")
                if let chat = link.update?.asking?.first { main(chat.title, .next) { app.open(chat, on: link) } }
                line("Update now", .get) { asks = .yes }
                line("Cancel", .close) { link.dontUpdate() }
            case .goes: UpdateBar(progress: progress)
            case .done: said(.check, newer?.name ?? "Up to date")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var progress: Double { if case .goes(_, let progress) = link.updateCard { progress } else { 1 } }

    private var title: some View {
        Text("\(newer?.name ?? "A newer Aere") is ready").font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func said(_ icon: PenIcon, _ words: String) -> some View {
        HStack(spacing: 9) {
            PenMark(icon, side: 18).foregroundStyle(Color.signal)
            Text(words).bold()
        }
        .frame(minHeight: 30)
        .accessibilityElement(children: .combine)
    }

    private func main(_ words: String, _ icon: PenIcon, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 9) {
                Text(words)
                PenMark(icon, side: 17, weight: 2.8)
            }
        }
        .buttonStyle(.inkPrimary)
    }

    private func line(_ words: String, _ icon: PenIcon, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 9) {
                Text(words).frame(maxWidth: .infinity, alignment: .leading)
                PenMark(icon, side: 15, weight: 2.6).soft()
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.pressRow)
    }

    private func row(_ chat: RemoteUpdate.Chat) -> some View {
        HStack(spacing: 11) {
            AgentMark(kind: chat.agent)
            Text(chat.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if link.update?.asking?.contains(chat) == true { PenMark(.ask, side: 15).foregroundStyle(Color.signal) } else { LoopMark(side: 15).accessibilityHidden(true) }
        }
        .frame(minHeight: 44)
    }
}

/// How far it is. The ink never goes back.
private struct UpdateBar: View {
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        Capsule().fill(Color.ink.opacity(0.16))
            .overlay(alignment: .leading) {
                GeometryReader { place in Capsule().fill(Color.signal).frame(width: max(8, place.size.width * min(1, progress))) }
            }
            .frame(height: 8)
            .padding(.vertical, 6)
            .animation(isCalm ? .fade : Feel.soft.animation, value: progress)
            .accessibilityElement()
            .accessibilityLabel("Updating")
            .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
    }
}

/// One of its agents with a newer version.
private struct AgentUpdateRow: View {
    let link: PhoneLink
    let agent: RemoteUpdate.Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 11) {
                AgentMark(kind: agent.id)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name)
                    Text(agent.version).font(.small).soft().monospacedDigit().contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                ZStack(alignment: .trailing) {
                    if agent.isUpdating == true { LoopMark(side: 20).accessibilityLabel("Updating").transition(.inTurn) }
                    else if agent.newer != nil { Button("Update") { link.updateAgent(agent.id) }.buttonStyle(.inkSmall).accessibilityLabel("Update \(agent.name)").transition(.inTurn) }
                    else if agent.problem == nil { PenMark(.check, side: 20).foregroundStyle(Color.signal).transition(.inTurn) }
                }
                .frame(minHeight: 44)
            }
            if let problem = agent.problem { Text(problem).font(.subheadline).foregroundStyle(Color.signal).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// At the end of a chat, in place of "Can't reach": what is sent now waits for that Mac. Then, for a moment, what it runs.
struct UpdateLine: View {
    let link: PhoneLink
    /// Nil: it is still away.
    let done: String?

    /// Nil: nothing to say in a chat.
    init?(_ link: PhoneLink) {
        self.link = link
        if case .done(let version) = link.updateCard { done = version.name ?? "Up to date" }
        else if link.isAwayForUpdate { done = nil }
        else { return nil }
    }

    var body: some View {
        HStack(spacing: 8) {
            if let done {
                PenMark(.check, side: 15).foregroundStyle(Color.signal).accessibilityHidden(true)
                Text(done)
            } else {
                LoopMark(side: 15).accessibilityHidden(true)
                Text("\(link.name) is updating")
            }
        }
        .contentTransition(.opacity)
        .font(.small).soft()
        .accessibilityElement(children: .combine)
    }
}
