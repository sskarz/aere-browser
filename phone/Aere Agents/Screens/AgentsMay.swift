//
//  AgentsMay.swift
//  Aere Agents
//
//  (2026-12-29, docs/features/project-changes.md) In a project's settings: whether its agents may change it, and what they changed, each
//  with its way back. As on the Mac, under Allowed.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct AgentsMay: View {
    let link: PhoneLink
    let project: UUID
    let settings: RemoteProjectSettings
    /// As `ProjectSettingsScreen.change`: here at once, and then on that Mac.
    let change: ((inout RemoteProjectSettings) -> Void, @escaping () async -> String?) -> Void
    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var isCalm
    private typealias Rule = RemoteProjectSettings.AgentsMay

    var body: some View {
        // (One from a newer Mac asks.)
        let rule = settings.agentsMay.flatMap(Rule.init(rawValue:)) ?? .ask
        VStack(alignment: .leading, spacing: 0) {
            heading("Agents may change this project")
            Button {
                Keyboard.putAway()
                withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isOpen.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text(rule.name).bold().contentTransition(.opacity).frame(maxWidth: .infinity, alignment: .leading)
                    PenMark(.down, side: 12, weight: 3).rotationEffect(.degrees(isOpen ? 180 : 0)).opacity(0.7)
                }
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.pressRow)
            .accessibilityLabel("Agents may change this project")
            .accessibilityValue(rule.name)
            .accessibilityHint(isOpen ? "Hides the choices" : "Shows the choices")
            if isOpen {
                ForEach(Rule.allCases, id: \.self) { one in
                    Button { pick(one, now: rule) } label: {
                        HStack(spacing: 12) {
                            Text(one.name).frame(maxWidth: .infinity, alignment: .leading)
                            DrawnTick(isOn: one == rule, side: 20)
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 4)
                        .frame(minHeight: 46)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.pressRow)
                    .accessibilityAddTraits(one == rule ? .isSelected : [])
                }
                .transition(.opacity)
            }
            if let changes = settings.changes, !changes.isEmpty {
                heading("Changed by agents").padding(.top, 26)
                ForEach(changes) { row($0) }
            }
        }
    }

    private func heading(_ words: String) -> some View {
        Text(words).font(.system(.subheadline, design: .rounded, weight: .heavy)).soft().padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }

    private func row(_ one: RemoteProjectSettings.AgentChange) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: one.title).bold().lineLimit(2)
                Text(verbatim: "\(one.by) \u{00B7} \(PhoneText.ago(one.date))").font(.subheadline).soft().lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .opacity(one.isUndone ? 0.6 : 1)
            .accessibilityElement(children: .combine)
            Button(one.isUndone ? "Put Back" : "Undo") {
                let send = {
                    change({ settings in
                        if let index = settings.changes?.firstIndex(where: { $0.id == one.id }) { settings.changes?[index].isUndone = !one.isUndone }
                    }, { await link.change(agentChange: one.id, of: project, isUndone: !one.isUndone) })
                }
                // (Put back, its program runs again.)
                if one.isUndone { ifOwner(send) } else { send() }
            }
            .buttonStyle(.word)
            .accessibilityLabel("\(one.isUndone ? "Put back" : "Undo") \(one.title)")
        }
        .animation(.fade, value: one.isUndone)
    }

    private func pick(_ rule: RemoteProjectSettings.AgentsMay, now: RemoteProjectSettings.AgentsMay) {
        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isOpen = false }
        guard rule != now else { return }
        let send = { change({ $0.agentsMay = rule.rawValue }, { await link.change(agentsMay: rule, of: project) }) }
        // (The one that asks the person less.)
        if rule == .alone { ifOwner(send) } else { send() }
    }

    private func ifOwner(_ send: @escaping () -> Void) {
        guard AppModel.shared.demo == nil, Owner.isAsked else { return send() }
        Task {
            switch await Owner.confirm("Allow this on \(link.name)") {
            case .yes: send()
            case .no: break
            case .noPasscode: AppModel.shared.editProblem = "This iPhone has no passcode, so anyone holding it could allow this. Set one in Settings first."
            }
        }
    }
}
