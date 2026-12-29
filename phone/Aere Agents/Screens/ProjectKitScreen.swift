//
//  ProjectKitScreen.swift
//  Aere Agents
//
//  (Plugins & Skills, 2026-12-29) What a project's chats work with, as its Context tab has it on the Mac: what is only in this project, and what its
//  agents have for every chat, each with an off for this project. A new one, and signing in to one, is the Mac's to do.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

/// In a project's settings.
struct ProjectKitRow: View {
    let link: PhoneLink
    let project: UUID
    let settings: RemoteProjectSettings
    private let app = AppModel.shared

    var body: some View {
        let parts = settings.parts ?? [], count = parts.count { $0.isOn } + (settings.agentItems ?? []).count { $0.isOn != false }, hasProblem = parts.contains { $0.isProblem == true }
        if !parts.isEmpty || settings.agentItems?.isEmpty == false {
            Button { app.showKit(of: project, on: link.id) } label: {
                HStack(spacing: 11) {
                    PenMark(.plug, side: 21)
                    Text("Plugins and skills").bold().frame(maxWidth: .infinity, alignment: .leading)
                    if hasProblem { NeedDot() }
                    Text(verbatim: "\(count)").soft().monospacedDigit().contentTransition(.numericText())
                    PenMark(.next, side: 13, weight: 2.8).soft()
                }
                .frame(minHeight: 50)
                .contentShape(.rect)
                .animation(.fade, value: count)
            }
            .buttonStyle(.pressRow)
            .accessibilityValue(hasProblem ? "One needs you" : "\(count) on")
        }
    }
}

struct ProjectKitScreen: View {
    let link: PhoneLink
    let project: UUID
    /// What was just pressed here, until that Mac has said how it is: on, off, or (nil) removed.
    @State private var wanted: [String: Bool?] = [:]
    @State private var presses: [String: Int] = [:]
    @State private var isSilent = false
    private let app = AppModel.shared
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private var isThere: Bool { link.isOn && link.mayChange(project: project) }

    var body: some View {
        if link.project(project) != nil {
            let settings = link.setups[project]
            ListPage(title: "Plugins and skills") {
                VStack(alignment: .leading, spacing: 0) {
                    MacTrouble(link: link, isInUse: true)
                    if let settings {
                        let parts = (settings.parts ?? []).filter { !isRemoved($0.id) }, items = settings.agentItems ?? []
                        KitGroup(title: "Only in this project", items: parts, row: part).disabled(!isThere)
                        KitGroup(title: "From your agents", items: items, row: agentItem).disabled(!isThere)
                        if settings.isReadingAgentItems == true { LoopMark(side: 24).frame(maxWidth: .infinity, minHeight: 92).accessibilityLabel("Loading").transition(.opacity) }
                        else if parts.isEmpty, items.isEmpty { Text("Nothing yet").soft().frame(maxWidth: .infinity, minHeight: 200).transition(.opacity) }
                    } else if isSilent, isThere {
                        Button("Try Again") { Task { await look() } }.buttonStyle(.inkSmall).frame(maxWidth: .infinity, minHeight: 92).transition(.opacity)
                    } else if link.isOn || link.trouble == nil {
                        LoopMark(side: 24).frame(maxWidth: .infinity, minHeight: 92).accessibilityLabel("Loading").transition(.opacity)
                    }
                }
                .animation(.fade, value: settings == nil)
                .animation(.fade, value: isSilent)
                .animation(.fade, value: settings?.isReadingAgentItems)
                .animation(Feel.quiet.moving(isCalm) ?? .fade, value: "\(settings?.parts?.map(\.id) ?? []) \(settings?.agentItems?.map(\.id) ?? []) \(wanted.filter { $0.value == nil }.keys.sorted())")
            }
            .onAppear { link.beginSettings(of: project) }
            .onDisappear { link.endSettings(of: project) }
            // Again when that Mac is back.
            .task(id: isThere) { if isThere { await look() } }
        } else { GoneView(text: link.goneText(of: project)) }
    }

    private func look() async {
        isSilent = false
        let answer = await link.settings(of: project)
        if !Task.isCancelled { isSilent = answer == nil }
    }

    private func isRemoved(_ id: String) -> Bool { if case .some(.none) = wanted[id] { true } else { false } }

    /// Here at once. What that Mac made of it takes its place.
    private func press(_ id: String, _ now: Bool?, _ send: @escaping () async -> String?) {
        let number = presses[id, default: 0] + 1
        presses[id] = number
        wanted.updateValue(now, forKey: id)
        Task {
            let problem = await send()
            if let problem { app.editProblem = problem }
            _ = await link.settings(of: project)
            // (Pressed again meanwhile: that one's to say.)
            if presses[id] == number { wanted.removeValue(forKey: id) }
        }
    }

    private func part(_ part: RemoteProjectSettings.Part) -> some View {
        let isOn = (wanted[part.id] ?? part.isOn) ?? part.isOn
        return KitRow(link: link, picture: part.picture ?? .init(part.kind == "skill" ? .skill : part.kind == "tool" ? .plug : .letter), name: part.name, isDim: !isOn) {
            KitLine(text: part.line, isProblem: part.isProblem == true)
        } end: {
            KitSwitch(name: part.name, isOn: isOn) { on in press(part.id, on) { await link.change(part: part.id, of: project, .turn(on: on)) } }
        }
        .holds {
            guard isThere else { return [] }
            return [HoldAct(name: "Remove", icon: .bin, question: "Remove \u{201C}\(app.short(part.name))\u{201D} from this project?" + (part.kind == "skill" ? "" : " Its keys and sign-in go too.")) {
                press(part.id, nil) { await link.change(part: part.id, of: project, .remove) }
            }]
        }
    }

    private func agentItem(_ item: RemoteProjectSettings.AgentItem) -> some View {
        let isOn = item.isOn.map { (wanted[item.id] ?? $0) ?? $0 }
        return KitRow(link: link, picture: item.picture, name: item.name, isDim: isOn == false) {
            HStack(spacing: 6) { ForEach(item.agents, id: \.self) { agent in AgentMark(kind: agent, side: 14).opacity(isOn != false && item.without.contains(agent) ? 0.35 : 1) } }
                .frame(minHeight: 17)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.agents.compactMap { kind in link.pluginAgents?.first { $0.kind == kind }?.name }.formatted(.list(type: .and)))
        } end: {
            if let isOn { KitSwitch(name: item.name, isOn: isOn) { on in press(item.id, on) { await link.turn(agentItem: item.id, on, in: project) } } }
            else { Text("Always on").font(.small).soft().fixedSize() }
        }
    }
}

extension AppModel {
    func showKit(of project: UUID, on mac: UUID) {
        let page = Page.projectKit(mac: mac, project)
        guard path.last != page else { return }
        stopWriting()
        path.append(page)
    }
}
