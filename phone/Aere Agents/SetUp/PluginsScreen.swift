//
//  PluginsScreen.swift
//  Aere Agents
//
//  (Plugins & Skills, 2026-12-29) What each agent on one Mac has for all of its chats (docs/features/agent-plugins.md): the agents across the top,
//  then plugins, skills and helper agents. Switched, updated and removed here. Adding, and signing in to one, is the Mac's to do.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

/// In a Mac's card.
struct PluginsRow: View {
    let link: PhoneLink

    var body: some View {
        if link.pluginAgents?.isEmpty == false {
            NavigationLink(value: NotesPage.plugins(mac: link.id)) {
                HStack(spacing: 11) {
                    PenMark(.plug, side: 20)
                    Text("Plugins & Skills").frame(maxWidth: .infinity, alignment: .leading)
                    PenMark(.next, side: 13, weight: 2.8).soft()
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
        }
    }
}

struct PluginsScreen: View {
    let link: PhoneLink
    /// The one that was looked at last, on any Mac.
    @AppStorage("pluginAgent") private var picked = ""
    /// What the new version of one does by itself, before it goes in.
    @State private var updating: Updating?
    @State private var removing: RemotePlugins.Item?
    @State private var problem: String?
    @Environment(\.accessibilityReduceMotion) private var isCalm

    private struct Updating { let item: RemotePlugins.Item, agent: String, version: String, does: String }

    private var agents: [RemoteAgent] { link.pluginAgents ?? [] }
    private var agent: RemoteAgent? { agents.first { $0.kind == picked } ?? agents.first { one in link.agents?.contains { $0.kind == one.kind } == true } ?? agents.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Plugins & Skills").font(.display).fontDesign(.serif).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader).padding(.leading, 6).padding(.bottom, 14)
                if let trouble = link.troubleText { TroubleView(link: link, text: trouble).padding(.bottom, 14) }
                if let agent {
                    AgentTabs(agents: agents, picked: agent.kind) { picked = $0 }
                    // (Each its own: one agent's rows don't turn into another's.)
                    list(of: agent).id(agent.kind).transition(.opacity)
                }
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(18)
            .padding(.bottom, 40)
            .animation(.fade, value: agent?.kind)
        }
        .onPaper()
        .navigationTitle(link.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: agent?.kind) { if let agent { await link.followPlugins(of: agent.kind) } }
        // (Behind it, so that only the question's button is in ink.)
        .background {
            Color.clear.alert("Update \(updating?.item.name ?? "") to \(updating?.version ?? "")?", isPresented: Binding { updating != nil } set: { if !$0 { updating = nil } }, presenting: updating) { one in
                Button("Update") { update(one.item, of: one.agent, to: one.version, knows: one.does) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: $0.does) }
                .inkQuestion()
        }
        .background {
            Color.clear.alert("Remove \(removing?.name ?? "") from \(agent?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { item in
                Button("Remove") { if let agent { remove(item, of: agent.kind) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: goes($0)) }
                .inkQuestion()
        }
        .background {
            Color.clear.alert("That didn\u{2019}t work", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(verbatim: problem ?? "") }.inkQuestion()
        }
    }

    @ViewBuilder private func list(of agent: RemoteAgent) -> some View {
        let look = link.plugins(of: agent.kind)
        VStack(alignment: .leading, spacing: 0) {
            if let look, look.isLoading != true {
                if let problem = look.problem { note(problem) }
                else if look.items.isEmpty { note("Nothing yet") }
                else {
                    ForEach([("Plugins", RemoteKitGroup.plugin), ("Skills", .skill), ("Helper agents", .helper)], id: \.1) { title, group in
                        KitGroup(title: title, items: look.items.filter { $0.group == group }) { row($0, of: agent) }
                    }
                    .disabled(!link.isFresh)
                }
            } else if link.troubleText == nil { LoopMark(side: 30).frame(maxWidth: .infinity, minHeight: 200).accessibilityLabel("Loading").transition(.opacity) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // From the last time that Mac was there.
        .opacity(link.isFresh ? 1 : 0.6)
        .animation(.fade, value: link.isFresh)
        .animation(.fade, value: look?.isLoading)
        .animation(Feel.quiet.moving(isCalm) ?? .fade, value: look?.items.map(\.id))
    }

    private func note(_ words: String) -> some View { Text(verbatim: words).soft().multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 200).transition(.opacity) }

    private func row(_ item: RemotePlugins.Item, of agent: RemoteAgent) -> some View {
        KitRow(link: link, picture: item.picture, name: item.name, isDim: item.isOn == false) { KitLine(text: item.line, isProblem: item.isProblem == true) } end: {
            if item.needsSignIn == true { Text("Sign in").font(.small).foregroundStyle(Color.signal).fixedSize().accessibilityLabel("Sign in on the Mac") }
            if item.isBusy == true { LoopMark(side: 17).accessibilityLabel("Working").transition(.opacity) }
            else if let version = item.newer { Button("Update") { update(item, of: agent.kind, to: version) }.buttonStyle(.inkSmall).accessibilityLabel("Update \(item.name)").transition(.opacity) }
            if let isOn = item.isOn { KitSwitch(name: item.name, isOn: isOn) { on in work { await link.turnPlugin(on, item.id, of: agent.kind) } } }
        }
        .animation(.fade, value: item.isBusy)
        .animation(.fade, value: item.newer)
        .contextMenu { if item.removal != nil { Button("Remove", systemImage: "trash", role: .destructive) { removing = item } } }
        .accessibilityElement(children: .contain)
        .accessibilityActions { if item.removal != nil { Button("Remove") { removing = item } } }
    }

    private func goes(_ item: RemotePlugins.Item) -> String {
        guard let removal = item.removal else { return "" }
        return [removal.isToTrash ? "It goes to the Trash on \(link.name)." : "", removal.others.isEmpty ? "" : "\(removal.others.formatted(.list(type: .and))) will be without it too."].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func update(_ item: RemotePlugins.Item, of agent: String, to version: String, knows: String? = nil) {
        Task {
            switch await link.updatePlugin(item.id, of: agent, to: version, knows: knows) {
            case .done: break
            case .asks(let does): updating = Updating(item: item, agent: agent, version: version, does: does)
            case .failed(let why): problem = why
            }
        }
    }

    private func remove(_ item: RemotePlugins.Item, of agent: String) { work { await link.removePlugin(item.id, of: agent) } }

    private func work(_ press: @escaping () async -> String?) { Task { if let why = await press() { problem = why } } }
}

/// The agents, side by side.
private struct AgentTabs: View {
    let agents: [RemoteAgent]
    let picked: String
    let pick: (String) -> Void
    @Namespace private var card
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        HStack(spacing: 4) {
            ForEach(agents) { agent in
                let isPicked = agent.kind == picked
                Button { pick(agent.kind) } label: {
                    VStack(spacing: 5) {
                        AgentMark(kind: agent.kind, side: 22)
                        Text(verbatim: agent.name).font(.system(.caption, design: .rounded, weight: isPicked ? .heavy : .semibold)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(isPicked ? Color.ink : .inkSoft)
                    }
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .background { if isPicked { InkSurface(corner: 13, shadow: 3).matchedGeometryEffect(id: "card", in: card) } }
                    .contentShape(.rect)
                }
                .buttonStyle(.press)
                .accessibilityAddTraits(isPicked ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(Feel.panel.moving(isCalm) ?? .fade, value: picked)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent")
    }
}
