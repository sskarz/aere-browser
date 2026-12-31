//
//  MacScreen.swift
//  Aere Agents
//
//  (2026-12-29) One of the Macs in Settings: what is the matter with it, a newer Aere for it, its agents, and what all of them may do. As
//  Settings, AI Agents says it there.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct MacScreen: View {
    let link: PhoneLink
    /// It was taken off this iPhone.
    let isGone: () -> Void
    private let app = AppModel.shared
    @State private var asksToRemove = false
    @State private var problem: String?
    /// What the switch was just set to, until that Mac says so.
    @State private var remembers: Bool?
    @State private var pairingPicker: PairingAsk?
    @Environment(\.horizontalSizeClass) private var horizontalSize

    private struct PairingAsk: Identifiable {
        let role: String
        let title: String
        var id: String { role }
    }

    var body: some View {
        let settings = link.shownSettings, trouble = link.troubleText
        SettingsPaper(title: link.name) {
            HStack(spacing: 14) {
                MacMark(link: link, side: 44, hasLamp: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: link.name).font(.headline2).fontDesign(.serif)
                    HStack(spacing: 6) {
                        Text(verbatim: link.stateText).font(.subheadline).soft().contentTransition(.opacity)
                        if link.isComing { LoopMark(side: 13).frame(height: 0).accessibilityHidden(true) }
                    }
                }
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine)
            if trouble != nil || link.isWaiting || link.hasUpdateToShow {
                VStack(alignment: .leading, spacing: 12) {
                    if let trouble { TroubleHelp(link: link, text: trouble) }
                    if link.hasUpdateToShow { UpdateStep(link: link).transition(.opacity) }
                    if case .waiting(let code) = link.state { AskedAnew(link: link, code: code) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onInk()
                .transition(.opacity)
            }
            if let defaults = settings?.projectDefaults, !agents.isEmpty {
                SettingsGroup(title: "Projects") {
                    pairingRow(role: "coordinator", title: "Coordinator", defaults: defaults, settings: settings)
                    pairingRow(role: "thread", title: "Threads", defaults: defaults, settings: settings)
                }
                .disabled(!link.isOn)
                .transition(.opacity)
            }
            if !agents.isEmpty || hasPlugins {
                if horizontalSize == .regular, !agents.isEmpty, settings?.projectDefaults != nil {
                    // Duo opened / wide canvas: adaptive 2×2 grid of compact agent tiles (`d.html` frame 3).
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Your agents")
                            .font(.system(.subheadline, design: .rounded, weight: .heavy))
                            .soft()
                            .padding(.leading, 6)
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(agents) { agent in agentTile(agent, settings: settings) }
                        }
                        if hasPlugins {
                            SettingsGroup {
                                NavigationLink(value: SettingsPage.plugins(mac: link.id)) {
                                    SettingsLine(name: "Plugins & Skills") { PenMark(.plug, side: 20) }
                                }
                                .buttonStyle(.pressRow)
                            }
                        }
                    }
                    .transition(.opacity)
                } else {
                    SettingsGroup(title: "Your agents") {
                        ForEach(agents) { agent in
                            NavigationLink(value: SettingsPage.agent(mac: link.id, agent.kind)) {
                                SettingsLine(name: agent.name, note: link.isSignedOut(agent.kind) ? "Signed out" : settings?.agent(agent.kind)?.usual, needsLook: link.needsSignIn(agent.kind)) { AgentMark(kind: agent.kind, side: 24) }
                            }
                            .buttonStyle(.pressRow)
                        }
                        if hasPlugins { NavigationLink(value: SettingsPage.plugins(mac: link.id)) { SettingsLine(name: "Plugins & Skills") { PenMark(.plug, side: 20) } }.buttonStyle(.pressRow) }
                    }
                    .transition(.opacity)
                }
            }
            if link.isOn, link.hasScreen || link.hasTerminal {
                SettingsGroup {
                    if link.hasScreen { Button { app.openScreen(of: link.id) } label: { SettingsLine(name: "Screen") { PenMark(.screen, side: 22) } }.buttonStyle(.pressRow) }
                    if link.hasTerminal { Button { app.openTerminal(on: link.id) } label: { SettingsLine(name: "Terminal") { PenMark(.terminal, side: 22) } }.buttonStyle(.pressRow) }
                }
                .transition(.opacity)
            }
            if link.keepsNotes || settings != nil {
                SettingsGroup(title: "What agents can do") {
                    if link.keepsNotes {
                        Toggle("Remember across chats", isOn: Binding { remembers ?? link.shownNotes?.isOn ?? true } set: { remember($0) }).bold().frame(minHeight: 50).disabled(!link.isOn || link.shownNotes == nil)
                        NotesRow(link: link)
                    }
                    if let settings {
                        Toggle("Answer your other projects", isOn: Binding { settings.answersProjects } set: { change(.answersProjects($0)) }).bold().frame(minHeight: 50).disabled(!link.isOn)
                    }
                }
                .transition(.opacity)
            }
            // (The pretend Mac has neither.)
            if link.update != nil || app.demo == nil {
                SettingsGroup(title: "Aere") {
                    if let version = link.update?.running.name { SettingsLine(name: link.hasUpdateToShow ? "Version" : "Up to date", note: version, leads: false) { PenMark(link.hasUpdateToShow ? .get : .check, side: 20) } }
                    if app.demo == nil {
                        Button { asksToRemove = true } label: { SettingsLine(name: "Remove This Mac", leads: false) { PenMark(.close, side: 18) } }.buttonStyle(.pressRow)
                    }
                }
            }
        }
        .motion(value: trouble == nil)
        .motion(value: link.hasUpdateToShow)
        .motion(value: agents.map(\.id))
        .motion(value: hasPlugins)
        .motion(value: settings == nil)
        .motion(value: link.isWaiting)
        .motion(value: link.isOn && (link.hasScreen || link.hasTerminal))
        .motion(value: link.update == nil)
        .task { await link.followSettings() }
        // (An older Aere there would never answer.)
        .task(id: link.isOn && link.update != nil && !link.isUpdating) { link.lookForUpdate() }
        .onChange(of: link.shownNotes?.isOn) { if link.shownNotes?.isOn == remembers { remembers = nil } }
        .sheet(item: $pairingPicker) { ask in
            ProjectPairingSheet(
                title: ask.title,
                role: ask.role,
                agents: agents,
                selected: settings?.projectDefaults?.agent(for: ask.role)
            ) { chosen in
                change(.defaultAgent(role: ask.role, agent: chosen))
            }
            .fontDesign(.rounded)
            .tint(.ink)
        }
        .tells($problem)
        .background {
            Color.clear.alert("Take \(link.name) off this iPhone?", isPresented: $asksToRemove) {
                Button("Remove") {
                    isGone()
                    app.goHome()
                    Alerts.shared.restIfUnused(but: link)
                    app.macs.remove(link)
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("To shut this iPhone out there too, take it off in Aere: Settings, Your Machines.") }
                .inkQuestion()
        }
    }

    /// Of an older Aere only those that have to be signed in: it says nothing more about them.
    private var agents: [RemoteAgent] { link.agentsInSettings.filter { link.takesSettings || link.needsSignIn($0.kind) } }

    private var hasPlugins: Bool { link.pluginAgents?.isEmpty == false }

    private func pairingRow(role: String, title: String, defaults: RemoteAgentSettings.ProjectDefaults, settings: RemoteAgentSettings?) -> some View {
        let kind = defaults.resolvedAgent(for: role, fallback: agents.first?.kind)
        let agentName = kind.flatMap { id in agents.first { $0.kind == id }?.name } ?? "Automatic"
        let modelOption = kind.flatMap { settings?.agent($0)?.options.first { $0.kind == "model" } }
        let modelPick = kind.flatMap { defaults.model(for: role, agent: $0) }
        let choice = modelPick.flatMap { val in modelOption?.offered.first { $0.value == val } }
        let baseName = choice.map { RemoteOption.short($0.name) } ?? agentName
        let activeModel = modelPick ?? modelOption?.value
        let effortLabel: String? = {
            guard let kind, let activeModel, let modelOption,
                  let saved = defaults.effort(for: role, agent: kind, model: activeModel),
                  let live = liveEffort(for: activeModel, in: modelOption, allOptions: settings?.agent(kind)?.options ?? []) else { return nil }
            return live.choices.first { $0.value == saved }?.name
        }()
        let display = effortLabel.map { "\(baseName) \u{00B7} \($0)" } ?? baseName
        let isGo = choice.map(RemoteOption.isGoModel) ?? false
        return Button { pairingPicker = PairingAsk(role: role, title: title) } label: {
            ModelSummaryLine(title: title, value: display, isGo: isGo, agentKind: kind)
        }
        .buttonStyle(.pressRow)
    }

    private func agentTile(_ agent: RemoteAgent, settings: RemoteAgentSettings?) -> some View {
        let defaults = settings?.projectDefaults
        let modelOption = settings?.agent(agent.kind)?.options.first { $0.kind == "model" }
        func label(for role: String) -> (text: String, isGo: Bool) {
            let pick = defaults?.model(for: role, agent: agent.kind)
            guard let choice = pick.flatMap({ val in modelOption?.offered.first { $0.value == val } }) else {
                return ("Automatic", false)
            }
            let base = RemoteOption.short(choice.name)
            let effortLabel: String? = {
                guard let modelOption,
                      let saved = defaults?.effort(for: role, agent: agent.kind, model: choice.value),
                      let live = liveEffort(for: choice.value, in: modelOption, allOptions: settings?.agent(agent.kind)?.options ?? []) else { return nil }
                return live.choices.first { $0.value == saved }?.name
            }()
            return (effortLabel.map { "\(base) \u{00B7} \($0)" } ?? base, RemoteOption.isGoModel(choice))
        }
        let coord = label(for: "coordinator")
        let thread = label(for: "thread")
        return NavigationLink(value: SettingsPage.agent(mac: link.id, agent.kind)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    AgentMark(kind: agent.kind, side: 20)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: agent.name).font(.subheadline.bold()).lineLimit(1)
                        Text(link.isSignedOut(agent.kind) ? "Signed out" : "Ready")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(link.isSignedOut(agent.kind) ? Color.signal : .moss)
                    }
                    Spacer(minLength: 0)
                    PenMark(.next, side: 11, weight: 2.6).soft()
                }
                VStack(alignment: .leading, spacing: 4) {
                    tileLine("Coordinator", coord.text, isGo: coord.isGo)
                    tileLine("Threads", thread.text, isGo: thread.isGo)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onInk()
        }
        .buttonStyle(.pressRow)
    }

    private func tileLine(_ role: String, _ value: String, isGo: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: role).font(.caption2.weight(.semibold)).soft()
            HStack(spacing: 4) {
                if isGo { OpenCodeGoBadge() }
                Text(verbatim: value).font(.caption.weight(.semibold)).lineLimit(1)
            }
        }
    }

    private func change(_ change: RemoteSettingChange) { Task { if let why = await link.change(change) { problem = why } } }

    private func remember(_ on: Bool) {
        remembers = on
        Task {
            let why = await link.setRemembering(on)
            // (Pressed again meanwhile: that one's to say.)
            guard remembers == on else { return }
            if why != nil || link.shownNotes?.isOn == on { remembers = nil }
            problem = why
        }
    }
}

private struct ProjectPairingSheet: View {
    let title: String
    let role: String
    let agents: [RemoteAgent]
    let selected: String?
    let onPick: (String?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                SettingsGroup {
                    SettingsChoice(name: role == "coordinator" ? "Automatic" : "Same as Coordinator", isPicked: selected == nil) { EmptyView() } action: {
                        onPick(nil)
                        dismiss()
                    }
                    ForEach(agents) { agent in
                        SettingsChoice(name: agent.name, isPicked: selected == agent.kind) { AgentMark(kind: agent.kind, side: 22) } action: {
                            onPick(agent.kind)
                            dismiss()
                        }
                    }
                }
                .padding(18)
            }
            .onPaper()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

extension RemoteAgentSettings.Agent {
    /// "Opus 5 · Auto": what its new chats start with.
    var usual: String? {
        let model = options.first { $0.kind == "model" }?.choice?.name, mode = keepsOwnMode == true ? nil : options.first { $0.kind == "mode" }?.choice?.name
        let parts = [model, mode].compactMap { $0.map(RemoteOption.short) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}
