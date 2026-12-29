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
            if !agents.isEmpty {
                SettingsGroup(title: "Agents") {
                    ForEach(agents) { agent in
                        NavigationLink(value: SettingsPage.agent(mac: link.id, agent.kind)) {
                            SettingsLine(name: agent.name, note: link.isSignedOut(agent.kind) ? "Signed out" : settings?.agent(agent.kind)?.usual, needsLook: link.needsSignIn(agent.kind)) { AgentMark(kind: agent.kind, side: 24) }
                        }
                        .buttonStyle(.pressRow)
                    }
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
                        AtOnce(settings: settings) { change(.atOnce($0)) }.disabled(!link.isOn)
                    }
                }
                .transition(.opacity)
            }
            SettingsGroup(title: "Aere") {
                if let version = link.update?.running.name { SettingsLine(name: link.hasUpdateToShow ? "Version" : "Up to date", note: version, leads: false) { PenMark(link.hasUpdateToShow ? .get : .check, side: 20) } }
                if app.demo == nil {
                    Button { asksToRemove = true } label: { SettingsLine(name: "Remove This Mac", leads: false) { PenMark(.close, side: 18) } }.buttonStyle(.pressRow)
                }
            }
        }
        .motion(value: trouble == nil)
        .motion(value: link.hasUpdateToShow)
        .motion(value: agents.map(\.id))
        .motion(value: settings == nil)
        .motion(value: link.isWaiting)
        .motion(value: link.update == nil)
        .task { await link.followSettings() }
        // (An older Aere there would never answer.)
        .task(id: link.isOn && link.update != nil && !link.isUpdating) { link.lookForUpdate() }
        .onChange(of: link.shownNotes?.isOn) { if link.shownNotes?.isOn == remembers { remembers = nil } }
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

extension RemoteAgentSettings.Agent {
    /// "Opus 5 · Auto": what its new chats start with.
    var usual: String? {
        let model = options.first { $0.kind == "model" }?.choice?.name, mode = keepsOwnMode == true ? nil : options.first { $0.kind == "mode" }?.choice?.name
        let parts = [model, mode].compactMap { $0.map(RemoteOption.short) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}

/// How many agents work there at the same time. The others wait for their turn.
private struct AtOnce: View {
    let settings: RemoteAgentSettings
    let pick: (Int?) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let now = settings.limit, isLarge = textSize.isAccessibilitySize, row = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        row {
            VStack(alignment: .leading, spacing: 0) {
                Text("Agents at once").bold()
                if settings.atOnce == nil { Text("Automatic").font(.subheadline).soft().transition(.opacity) } else {
                    // The way back to what the Mac finds right by itself.
                    Button("Use Automatic (\(settings.automatic))") { pick(nil) }.font(.subheadline.bold()).foregroundStyle(Color.signal).buttonStyle(.press).frame(minHeight: 30).contentShape(.rect).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                step(.minus, "Fewer", now - 1)
                Text(verbatim: "\(now)").font(.digits).monospacedDigit().contentTransition(.numericText(value: Double(now))).frame(minWidth: 32)
                step(.plus, "More", now + 1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Agents at once")
            .accessibilityValue("\(now)")
            .accessibilityAdjustableAction { way in
                let next = way == .increment ? now + 1 : now - 1
                if (1...RemoteAgentSettings.mostAtOnce).contains(next) { pick(next) }
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 60)
        .animation(.fade, value: settings.atOnce)
        .sensoryFeedback(.selection, trigger: now)
    }

    private func step(_ icon: PenIcon, _ name: String, _ next: Int) -> some View {
        Button { pick(next) } label: { PenMark(icon, side: 18, weight: 2.8).frame(width: 44, height: 44).contentShape(.rect) }
            .buttonStyle(.press).disabled(!(1...RemoteAgentSettings.mostAtOnce).contains(next)).accessibilityLabel(name)
    }
}
