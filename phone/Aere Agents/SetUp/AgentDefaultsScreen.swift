//
//  AgentDefaultsScreen.swift
//  Aere Agents
//
//  (`a16` Option A, Global AI Agents page) Global default Coordinator & Threads pairing and per-harness model/effort
//  defaults synced with the connected Mac (`RemoteAgentSettings.projectDefaults`).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct AgentDefaultsScreen: View {
    let link: PhoneLink
    @State private var problem: String?
    @State private var pairingPicker: PairingAsk?
    @State private var roleModelPicker: RoleModelAsk?
    @State private var roleEffortPicker: RoleEffortAsk?
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.dynamicTypeSize) private var textSize

    private struct PairingAsk: Identifiable {
        let role: String
        let title: String
        var id: String { role }
    }

    private struct RoleModelAsk: Identifiable {
        let role: String
        let roleTitle: String
        let agentKind: String
        let agentName: String
        let option: RemoteOption
        let selected: String?
        var id: String { "\(role).\(agentKind)" }
    }

    private struct RoleEffortAsk: Identifiable {
        let role: String
        let roleTitle: String
        let agentKind: String
        let agentName: String
        let model: String
        let title: String
        let choices: [AgentModelEffort]
        let selected: String?
        var id: String { "\(role).\(agentKind).\(model)" }
    }

    private var agents: [RemoteAgent] {
        link.agentsInSettings.filter { link.takesSettings || link.needsSignIn($0.kind) }
    }

    /// Agents the host accepts for global Coordinator/Threads pairing (ready & signed in).
    private var pairingAgents: [RemoteAgent] {
        agents.filter { !link.isSignedOut($0.kind) && !link.needsSignIn($0.kind) }
    }

    var body: some View {
        let settings = link.shownSettings
        let defaults = settings?.projectDefaults
        SettingsPaper(title: "AI Agents") {
            if let trouble = link.troubleText {
                TroubleView(link: link, text: trouble).transition(.opacity)
            }
            if let defaults, !agents.isEmpty {
                pairingSection(defaults: defaults, settings: settings)
                    .disabled(!link.isOn)
                    .transition(.opacity)

                perAgentSection(defaults: defaults, settings: settings)
                    .disabled(!link.isOn)
                    .transition(.opacity)
            } else if link.isOn, settings != nil, defaults == nil {
                Text("Update Aere on \(link.name) to configure global AI Agents defaults here.")
                    .font(.subheadline)
                    .soft()
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onInk()
            } else if link.isOn || link.trouble == nil {
                LoopMark(side: 24)
                    .frame(maxWidth: .infinity, minHeight: 92)
                    .accessibilityLabel("Loading")
            }
        }
        .task { await link.followSettings() }
        .sheet(item: $pairingPicker) { ask in
            AgentDefaultsPairingSheet(
                title: ask.title,
                role: ask.role,
                agents: pairingAgents,
                selected: defaults?.agent(for: ask.role)
            ) { chosen in
                change(.defaultAgent(role: ask.role, agent: chosen))
            }
            .fontDesign(.rounded)
            .tint(.ink)
        }
        .sheet(item: $roleModelPicker) { ask in
            GroupedModelPickerSheet(
                title: "\(ask.agentName) \u{00B7} \(ask.roleTitle)",
                agentKind: ask.agentKind,
                option: ask.option,
                selected: ask.selected,
                allowsAutomatic: true
            ) { chosen in
                change(.defaultModel(role: ask.role, agent: ask.agentKind, value: chosen))
            }
            .fontDesign(.rounded)
            .tint(.ink)
        }
        .sheet(item: $roleEffortPicker) { ask in
            EffortPickerSheet(
                title: "\(ask.agentName) \u{00B7} \(ask.roleTitle) \(ask.title)",
                choices: ask.choices,
                selected: ask.selected
            ) { chosen in
                change(.defaultEffort(role: ask.role, agent: ask.agentKind, model: ask.model, value: chosen))
            }
            .fontDesign(.rounded)
            .tint(.ink)
        }
        .tells($problem)
    }

    // MARK: Project defaults pairing card

    private func pairingSection(defaults: RemoteAgentSettings.ProjectDefaults, settings: RemoteAgentSettings?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Project defaults")
                .font(.system(.subheadline, design: .rounded, weight: .heavy))
                .soft()
                .padding(.leading, 6)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 0) {
                pairingRow(role: "coordinator", title: "Coordinator", defaults: defaults, settings: settings)
                Rectangle().fill(Color.line).frame(height: 1.5)
                pairingRow(role: "thread", title: "Threads", defaults: defaults, settings: settings)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .onInk()
        }
    }

    private func pairingRow(role: String, title: String,
                            defaults: RemoteAgentSettings.ProjectDefaults,
                            settings: RemoteAgentSettings?) -> some View {
        let resolvedKind = defaults.resolvedAgent(for: role, fallback: agents.first?.kind)
        let agentRecord = resolvedKind.flatMap { settings?.agent($0) }
        let agentName = resolvedKind.flatMap { id in agents.first { $0.kind == id }?.name } ?? "Automatic"
        let isSameAsCoordinator = role == "thread" && defaults.threadAgent == nil
        let agentPillText = isSameAsCoordinator ? "Same" : agentName
        let roleInfo = agentRecord.map { ProjectModelCards.globalRole(role: role, agent: $0, defaults: defaults) }
        let savedModel = resolvedKind.flatMap { defaults.model(for: role, agent: $0) }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(verbatim: title).font(.subheadline.bold()).fixedSize()
                Spacer(minLength: 6)
                pairingPills(role: role, title: title, agentKind: resolvedKind, agentPillText: agentPillText,
                             agentName: agentName, roleInfo: roleInfo, savedModel: savedModel)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: title).font(.subheadline.bold())
                pairingPills(role: role, title: title, agentKind: resolvedKind, agentPillText: agentPillText,
                             agentName: agentName, roleInfo: roleInfo, savedModel: savedModel)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 50)
    }

    private func pairingPills(role: String, title: String, agentKind: String?, agentPillText: String,
                              agentName: String, roleInfo: ProjectModelCards.GlobalRoleInfo?,
                              savedModel: String?) -> some View {
        HStack(spacing: 6) {
            pillButton(identifier: "aere.settings.aiAgents.pairing.\(role).agent",
                       accessibilityLabel: "\(title) agent", value: agentPillText) {
                pairingPicker = PairingAsk(role: role, title: title)
            } label: {
                HStack(spacing: 5) {
                    if let agentKind { AgentMark(kind: agentKind, side: 15) }
                    Text(verbatim: agentPillText).lineLimit(1)
                }
            }

            if let info = roleInfo, let option = info.modelOption, !option.offered.isEmpty {
                pillButton(identifier: "aere.settings.aiAgents.pairing.\(role).model",
                           accessibilityLabel: "\(title) model", value: info.display.primary) {
                    roleModelPicker = RoleModelAsk(role: role, roleTitle: title, agentKind: info.agentKind,
                                                   agentName: agentName, option: option,
                                                   selected: savedModel)
                } label: {
                    HStack(spacing: 4) {
                        if info.display.isGo { OpenCodeGoBadge() }
                        Text(verbatim: info.display.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if info.hasEffort, let activeModel = info.activeModel, let effortTitle = info.effortTitle {
                    pillButton(identifier: "aere.settings.aiAgents.pairing.\(role).effort",
                               accessibilityLabel: "\(title) \(effortTitle)", value: info.selectedEffortName) {
                        roleEffortPicker = RoleEffortAsk(role: role, roleTitle: title, agentKind: info.agentKind,
                                                         agentName: agentName, model: activeModel,
                                                         title: effortTitle, choices: info.effortChoices,
                                                         selected: info.selectedEffort)
                    } label: {
                        Text(verbatim: info.selectedEffortName).lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: Per-agent default cards

    private func perAgentSection(defaults: RemoteAgentSettings.ProjectDefaults,
                                 settings: RemoteAgentSettings?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("PER AGENT")
                .font(.system(.caption, design: .rounded, weight: .heavy))
                .soft()
                .padding(.leading, 6)
                .accessibilityAddTraits(.isHeader)

            if horizontalSize == .regular && !textSize.isAccessibilitySize && agents.count > 1 {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .top),
                                    GridItem(.flexible(), spacing: 10, alignment: .top)],
                          spacing: 10) {
                    ForEach(agents) { agent in agentCard(agent, defaults: defaults, settings: settings) }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(agents) { agent in agentCard(agent, defaults: defaults, settings: settings) }
                }
            }
        }
    }

    private func agentCard(_ agent: RemoteAgent,
                           defaults: RemoteAgentSettings.ProjectDefaults,
                           settings: RemoteAgentSettings?) -> some View {
        let record = settings?.agent(agent.kind)
        let isSignedOut = link.isSignedOut(agent.kind)
        let hasModelOptions = record?.options.first { $0.kind == "model" }?.offered.isEmpty == false

        return VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: SettingsPage.agent(mac: link.id, agent.kind)) {
                HStack(spacing: 10) {
                    AgentMark(kind: agent.kind, side: 28)
                    Text(verbatim: agent.name)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isSignedOut ? Color.signal : .moss)
                            .frame(width: 6, height: 6)
                        Text(isSignedOut ? "Signed out" : "Ready")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(isSignedOut ? Color.signal : .moss)
                    }
                    PenMark(.next, side: 11, weight: 2.6).soft()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityIdentifier("aere.settings.aiAgents.agent.\(agent.kind)")

            if let record, hasModelOptions {
                VStack(alignment: .leading, spacing: 8) {
                    agentRoleRow(role: "coordinator", title: "COORDINATOR", roleTitle: "Coordinator",
                                 agent: agent, record: record, defaults: defaults)
                    agentRoleRow(role: "thread", title: "THREADS", roleTitle: "Threads",
                                 agent: agent, record: record, defaults: defaults)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onInk()
    }

    private func agentRoleRow(role: String, title: String, roleTitle: String,
                              agent: RemoteAgent, record: RemoteAgentSettings.Agent,
                              defaults: RemoteAgentSettings.ProjectDefaults) -> some View {
        let info = ProjectModelCards.globalRole(role: role, agent: record, defaults: defaults)
        let savedModel = defaults.model(for: role, agent: agent.kind)

        return HStack(spacing: 8) {
            Text(verbatim: title)
                .font(.system(.caption2, design: .rounded, weight: .heavy))
                .soft()
                .fixedSize()
            Spacer(minLength: 4)
            if let option = info.modelOption {
                pillButton(identifier: "aere.settings.aiAgents.\(agent.kind).\(role).model",
                           accessibilityLabel: "\(agent.name) \(roleTitle) model", value: info.display.primary) {
                    roleModelPicker = RoleModelAsk(role: role, roleTitle: roleTitle, agentKind: agent.kind,
                                                   agentName: agent.name, option: option, selected: savedModel)
                } label: {
                    HStack(spacing: 4) {
                        if info.display.isGo { OpenCodeGoBadge() }
                        Text(verbatim: info.display.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            if info.hasEffort, let activeModel = info.activeModel, let effortTitle = info.effortTitle {
                pillButton(identifier: "aere.settings.aiAgents.\(agent.kind).\(role).effort",
                           accessibilityLabel: "\(agent.name) \(roleTitle) \(effortTitle)", value: info.selectedEffortName) {
                    roleEffortPicker = RoleEffortAsk(role: role, roleTitle: roleTitle, agentKind: agent.kind,
                                                     agentName: agent.name, model: activeModel,
                                                     title: effortTitle, choices: info.effortChoices,
                                                     selected: info.selectedEffort)
                } label: {
                    Text(verbatim: info.selectedEffortName).lineLimit(1)
                }
            }
        }
    }

    private func pillButton<Label: View>(identifier: String, accessibilityLabel: String, value: String,
                                         action: @escaping () -> Void,
                                         @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                label()
                    .font(.caption.weight(.bold))
                PenMark(.down, side: 9, weight: 2.6).opacity(0.65)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.line, lineWidth: 1.5) }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.press)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }

    private func change(_ change: RemoteSettingChange) {
        Task { if let why = await link.change(change) { problem = why } }
    }
}

private struct AgentDefaultsPairingSheet: View {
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
