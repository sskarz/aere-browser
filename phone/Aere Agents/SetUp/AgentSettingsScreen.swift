//
//  AgentSettingsScreen.swift
//  Aere Agents
//
//  (2026-12-29; `a2` Option A, 2026-12-30) One agent on one Mac, in Settings: how its new chats begin, its default
//  Coordinator / Threads project models (with grouped OpenCode Go above Free), who it is signed in as, and the person's
//  own keys. All of it is what that Mac says of it (`RemoteAgentSettings`), nothing here knows a model or a mode.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct AgentSettingsScreen: View {
    let link: PhoneLink
    /// `RemoteAgent.kind`.
    let kind: String
    private let app = AppModel.shared
    @State private var problem: String?
    @State private var warning: FreeMode?
    @State private var keyAsk: KeyAsk?
    @State private var rolePicker: RoleModelAsk?
    @State private var effortPicker: RoleEffortAsk?

    var body: some View {
        let agent = link.shownSettings?.agent(kind), options = agent?.options ?? [], name = agent?.name ?? app.name(of: .agent(mac: link.id, kind))
        let signsIn = link.needsSignIn(kind) || link.signIn(of: kind) != nil
        let modelOption = options.first { $0.kind == "model" }
        let defaults = link.shownSettings?.projectDefaults
        SettingsPaper(title: name) {
            HStack(spacing: 14) {
                AgentMark(kind: kind, side: 38).frame(minWidth: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).font(.headline2).fontDesign(.serif)
                    Text(verbatim: "On \(link.name)").font(.subheadline).soft()
                }
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine)
            if let trouble = link.troubleText { TroubleView(link: link, text: trouble).transition(.opacity) }
            if signsIn { SignInCard(link: link, agent: kind).transition(.opacity) }
            if let defaults, let modelOption, !modelOption.offered.isEmpty {
                SettingsGroup(title: "Project defaults") {
                    roleRow(role: "coordinator", title: "Coordinator", agentName: name, modelOption: modelOption, allOptions: options, defaults: defaults)
                    if let effort = effortRowModel(role: "coordinator", title: "Coordinator", agentName: name, modelOption: modelOption, allOptions: options, defaults: defaults) {
                        effortRow(effort)
                    }
                    roleRow(role: "thread", title: "Threads", agentName: name, modelOption: modelOption, allOptions: options, defaults: defaults)
                    if let effort = effortRowModel(role: "thread", title: "Threads", agentName: name, modelOption: modelOption, allOptions: options, defaults: defaults) {
                        effortRow(effort)
                    }
                }
                .disabled(!link.isOn)
                .transition(.opacity)
            }
            if !options.isEmpty {
                let uses = options.filter { $0.kind != "mode" }
                if !uses.isEmpty { SettingsGroup(title: "New chats use") { ForEach(uses) { self.use($0) } }.disabled(!link.isOn).transition(.opacity) }
                if let mode = options.first(where: { $0.kind == "mode" }) { modes(of: mode, keepsOwn: agent?.keepsOwnMode == true, name: name).disabled(!link.isOn).transition(.opacity) }
            } else if !signsIn, link.troubleText == nil, app.looksForOptions(of: .agent(mac: link.id, kind)) {
                LoopMark(side: 26).frame(maxWidth: .infinity, minHeight: 92).accessibilityLabel("Loading").transition(.opacity)
            } else if agent == nil, link.isOn, link.shownSettings != nil {
                Text("It isn\u{2019}t on that Mac any more.").soft().frame(maxWidth: .infinity, minHeight: 92).transition(.opacity)
            }
            if let keys = agent?.keys {
                if keys.isSignIn == true { account(keys, name: name).transition(.opacity) } else { self.keys(keys, name: name).transition(.opacity) }
            }
        }
        .motion(value: signsIn)
        .motion(value: link.troubleText == nil)
        .motion(value: link.isSignedOut(kind))
        .motion(value: options.map(\.id))
        .motion(value: agent?.keys)
        .task { await link.followSettings() }
        .warns(of: $warning)
        .sheet(item: $keyAsk) { KeySheet(ask: $0).fontDesign(.rounded).tint(.ink) }
        .sheet(item: $rolePicker) { ask in
            GroupedModelPickerSheet(
                title: "\(ask.agentName) \u{00B7} \(ask.roleTitle)",
                agentKind: kind,
                option: ask.option,
                selected: ask.selected,
                allowsAutomatic: true
            ) { chosen in
                setDefaultModel(chosen, role: ask.role)
            }
            .fontDesign(.rounded)
            .tint(.ink)
        }
        .sheet(item: $effortPicker) { ask in
            EffortPickerSheet(
                title: "\(ask.agentName) \u{00B7} \(ask.roleTitle) \(ask.name)",
                choices: ask.choices,
                selected: ask.selected
            ) { chosen in
                setDefaultEffort(chosen, role: ask.role, model: ask.model)
            }
            .fontDesign(.rounded)
            .tint(.ink)
        }
        .tells($problem)
    }

    // MARK: Project role defaults (`a2` Option A)

    private struct RoleModelAsk: Identifiable {
        let role: String
        let roleTitle: String
        let agentName: String
        let option: RemoteOption
        let selected: String?
        var id: String { role }
    }

    private struct RoleEffortAsk: Identifiable {
        let role: String
        let roleTitle: String
        let agentName: String
        let model: String
        let name: String
        let choices: [AgentModelEffort]
        let selected: String?
        var id: String { "\(role).\(model)" }
    }

    private func roleRow(role: String, title: String, agentName: String, modelOption: RemoteOption, allOptions: [RemoteOption], defaults: RemoteAgentSettings.ProjectDefaults) -> some View {
        let picked = defaults.model(for: role, agent: kind)
        let choice = picked.flatMap { value in modelOption.offered.first { $0.value == value } }
        let label = choice.map { RemoteOption.short($0.name) } ?? "Automatic"
        let isGo = choice.map(RemoteOption.isGoModel) ?? false
        return Button {
            rolePicker = RoleModelAsk(role: role, roleTitle: title, agentName: agentName, option: modelOption, selected: picked)
        } label: {
            ModelSummaryLine(title: title, value: label, isGo: isGo)
        }
        .buttonStyle(.pressRow)
    }

    private func effortRowModel(role: String, title: String, agentName: String, modelOption: RemoteOption, allOptions: [RemoteOption], defaults: RemoteAgentSettings.ProjectDefaults) -> RoleEffortAsk? {
        let activeModel = defaults.model(for: role, agent: kind) ?? modelOption.value
        guard let live = liveEffort(for: activeModel, in: modelOption, allOptions: allOptions) else { return nil }
        let saved = defaults.effort(for: role, agent: kind, model: activeModel)
            .flatMap { val in live.choices.contains { $0.value == val } ? val : nil }
        return RoleEffortAsk(role: role, roleTitle: title, agentName: agentName, model: activeModel,
                             name: live.name, choices: live.choices, selected: saved)
    }

    private func effortRow(_ ask: RoleEffortAsk) -> some View {
        let valueLabel = ask.selected.flatMap { val in ask.choices.first { $0.value == val }?.name } ?? "Default"
        return Button {
            effortPicker = ask
        } label: {
            ModelSummaryLine(title: "\(ask.roleTitle) \(ask.name)", value: valueLabel)
        }
        .buttonStyle(.pressRow)
    }

    private func setDefaultModel(_ value: String?, role: String) {
        Task {
            if let why = await link.change(.defaultModel(role: role, agent: kind, value: value)) {
                problem = why
            }
        }
    }

    private func setDefaultEffort(_ value: String?, role: String, model: String) {
        Task {
            if let why = await link.change(.defaultEffort(role: role, agent: kind, model: model, value: value)) {
                problem = why
            }
        }
    }

    // MARK: How its new chats begin

    @ViewBuilder private func use(_ option: RemoteOption) -> some View {
        if option.isBoolean == true {
            if option.canToggleBoolean {
                Toggle(option.name, isOn: Binding { option.value == "true" } set: { set($0 ? "true" : "false", for: option) })
                    .bold().frame(minHeight: 50)
                    .accessibilityHint(option.line ?? "")
            }
        } else if option.kind == "thought_level", option.offered.count > 1 {
            ThinkLine(option: option) { set($0, for: option) }.padding(.horizontal, -9)
        } else if option.kind == "model", option.offered.count <= 6 {
            ForEach(option.offered) { choice in SettingsChoice(name: RemoteOption.short(choice.name), line: choice.line, isPicked: choice.value == option.value) { EmptyView() } action: { set(choice.value, for: option) } }
        } else {
            NavigationLink(value: SettingsPage.option(mac: link.id, agent: kind, option.id)) { SettingsLine(name: option.name, note: option.displayValue) { EmptyView() } }.buttonStyle(.pressRow)
        }
    }

    private func modes(of option: RemoteOption, keepsOwn: Bool, name: String) -> some View {
        SettingsGroup(title: "New chats start in") {
            ForEach(option.choices) { choice in
                let look = AgentModeLook(value: choice.value, name: choice.name), isPicked = !keepsOwn && choice.value == option.value
                let isFree = choice.onlyThere == true && !isPicked, isThere = isFree && !link.takesFreeModes
                SettingsChoice(name: RemoteOption.short(choice.name), line: isThere ? "Only on the Mac" : choice.line, isPicked: isPicked) { ModeMark(look: look ?? .asks, side: 24).opacity(look == nil ? 0 : 1) } action: {
                    guard !isPicked else { return }
                    guard isFree else { return set(choice.value, for: option) }
                    warning = FreeMode(link: link, agent: name, value: choice.value, name: choice.name) { set(choice.value, for: option, isSure: true) }
                }
                .foregroundStyle(look == .free ? Color.signal : .ink)
                .disabled(isThere)
            }
            SettingsChoice(name: "\(name)\u{2019}s own default", isPicked: keepsOwn) { PenMark(.gear, side: 22).frame(minWidth: 24) } action: { if !keepsOwn { set(nil, for: option) } }
        }
    }

    private func set(_ value: String?, for option: RemoteOption, isSure: Bool = false) {
        Task { problem = await app.setUsual(value, for: option, of: kind, on: link, isSure: isSure) ?? problem }
    }

    // MARK: Its account and keys

    /// An agent has one account, or a key in its place.
    private func account(_ keys: RemoteKeys, name: String) -> some View {
        SettingsGroup(title: "Account") {
            if let key = keys.kept.first { self.key(key, in: keys, name: name, called: "Your API key") } else {
                if !link.isSignedOut(kind) { SettingsLine(name: "Signed in", note: link.usage(of: kind)?.plan, leads: false) { PenMark(.check, side: 20) } }
                // (Otherwise its card is above, with Sign In.)
                else if link.signInOffer(kind) == nil, link.isFresh { SettingsLine(name: "Signed out", note: "Sign in on the Mac", leads: false) { AgentMark(kind: kind, side: 20) } }
                if let service = keys.offered.first { add("Use an API Key", KeyAsk(link: link, kind: kind, agent: name, keys: keys, service: service)) }
            }
        }
    }

    private func keys(_ keys: RemoteKeys, name: String) -> some View {
        SettingsGroup(title: keys.profile.map { "Your keys in \($0)" } ?? "Your keys") {
            ForEach(keys.kept) { self.key($0, in: keys, name: name, called: $0.name) }
            if !keys.offered.isEmpty { add("Add a Key", KeyAsk(link: link, kind: kind, agent: name, keys: keys)) }
        }
    }

    private func key(_ service: RemoteKeys.Service, in keys: RemoteKeys, name: String, called: String) -> some View {
        Button { keyAsk = KeyAsk(link: link, kind: kind, agent: name, keys: keys, service: service) } label: {
            SettingsLine(name: called, note: service.problem ?? service.shown, needsLook: service.problem != nil) { PenMark(service.isAddress == true ? .house : .key, side: 20) }
        }
        .buttonStyle(.pressRow)
        .disabled(!link.isOn)
    }

    private func add(_ words: String, _ ask: KeyAsk) -> some View {
        Button { keyAsk = ask } label: { SettingsLine(name: words, leads: false) { PenMark(.plus, side: 20) } }.buttonStyle(.pressRow).disabled(!link.isOn)
    }
}

/// Resolves live effort choices advertised by the harness for `modelValue` (never hardcoded).
/// Returns `nil` when the model explicitly advertises no effort options (`[]`), or when `modelValue`
/// is an unobserved model other than the active model.
func liveEffort(for modelValue: String?, in modelOption: RemoteOption, allOptions: [RemoteOption]) -> (name: String, choices: [AgentModelEffort])? {
    let effortOption = allOptions.first(where: \.isEffort)
    let resolved = modelValue ?? modelOption.value
    if let choice = modelOption.choices.first(where: { $0.value == resolved }),
       let supported = choice.supportedEfforts {
        guard !supported.isEmpty else { return nil }
        return (effortOption?.name ?? "Reasoning", supported)
    }
    guard resolved == modelOption.value, let effortOption, !effortOption.offered.isEmpty else { return nil }
    return (effortOption.name, effortOption.offered.map { AgentModelEffort(value: $0.value, name: $0.name, description: $0.line) })
}

/// Bottom-sheet picker displaying `"Default"` + the harness's exact live effort labels (never hardcoded).
struct EffortPickerSheet: View {
    let title: String
    let choices: [AgentModelEffort]
    let selected: String?
    let onPick: (String?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                SettingsGroup {
                    SettingsChoice(name: "Default", isPicked: selected == nil) { EmptyView() } action: {
                        onPick(nil)
                        dismiss()
                    }
                    ForEach(choices) { choice in
                        SettingsChoice(name: choice.name, line: choice.description, isPicked: choice.value == selected) { EmptyView() } action: {
                            onPick(choice.value)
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

/// Subtle **`Go`** pill badge matching `d.html` Option A.
struct OpenCodeGoBadge: View {
    var body: some View {
        Text("Go")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .foregroundStyle(Color.web)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.web.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.web.opacity(0.32), lineWidth: 1) }
            .fixedSize()
    }
}

/// Adaptive row for model pickers (stacks cleanly on narrow iPhone Duo cover screen).
struct ModelSummaryLine: View {
    let title: String
    let value: String
    var isGo = false
    var agentKind: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(verbatim: title).bold().fixedSize()
                Spacer(minLength: 6)
                valueStack
                PenMark(.next, side: 12, weight: 2.8).soft()
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: title).bold()
                    Spacer(minLength: 4)
                    PenMark(.next, side: 12, weight: 2.8).soft()
                }
                valueStack
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 50)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var valueStack: some View {
        HStack(spacing: 5) {
            if let agentKind { AgentMark(kind: agentKind, side: 15) }
            if isGo { OpenCodeGoBadge() }
            Text(verbatim: value).font(.subheadline).soft().lineLimit(1)
        }
    }
}

/// Grouped bottom-sheet model picker (`OpenCode Go` with `Go` pill above `Free`, matching `d.html`).
struct GroupedModelPickerSheet: View {
    let title: String
    let agentKind: String
    let option: RemoteOption
    let selected: String?
    var allowsAutomatic = false
    var automaticTitle = "Automatic"
    let onPick: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var words = ""

    var body: some View {
        let all = option.offered
        let wanted = words.trimmingCharacters(in: .whitespaces)
        let filtered = wanted.isEmpty ? all : all.filter {
            $0.name.localizedStandardContains(wanted) || $0.group?.localizedStandardContains(wanted) == true
        }
        let groups = option.menuGroups(of: filtered)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if all.count > 9 {
                        HStack(spacing: 9) {
                            PenMark(.search, side: 18).soft()
                            TextField("Search", text: $words, prompt: Text("Search").foregroundStyle(Color.inkSoft))
                                .submitLabel(.search)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)
                        .onInk()
                    }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if allowsAutomatic, wanted.isEmpty {
                            SettingsChoice(name: automaticTitle, isPicked: selected == nil) { EmptyView() } action: {
                                onPick(nil)
                                dismiss()
                            }
                            if !groups.isEmpty { Rectangle().fill(Color.line).frame(height: 1.5) }
                        }
                        ForEach(Array(groups.enumerated()), id: \.offset) { groupIndex, group in
                            if groupIndex > 0 {
                                Rectangle().fill(Color.line).frame(height: 1.5).padding(.vertical, 4)
                            }
                            if let header = group.title, !header.isEmpty {
                                HStack(spacing: 6) {
                                    Text(verbatim: header)
                                        .font(.system(.footnote, design: .rounded, weight: .heavy))
                                        .textCase(.uppercase)
                                        .soft()
                                    if group.isGo { OpenCodeGoBadge() }
                                }
                                .padding(.top, groupIndex == 0 && !allowsAutomatic ? 6 : 12)
                                .padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(group.choices) { choice in
                                SettingsChoice(name: choice.name, line: choice.line, isPicked: choice.value == selected) { EmptyView() } action: {
                                    onPick(choice.value)
                                    dismiss()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                    .onInk()
                }
                .padding(18)
            }
            .onPaper()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The choices of an option with many.
struct AgentOptionScreen: View {
    let link: PhoneLink
    let kind: String
    /// `RemoteOption.id`.
    let option: String
    private let app = AppModel.shared
    @State private var words = ""
    @State private var problem: String?

    var body: some View {
        let option = link.shownSettings?.agent(kind)?.options.first { $0.id == self.option }, all = option?.offered ?? []
        let wanted = words.trimmingCharacters(in: .whitespaces), found = wanted.isEmpty ? all : all.filter { $0.name.localizedStandardContains(wanted) || $0.group?.localizedStandardContains(wanted) == true }
        let groups = option?.menuGroups(of: found) ?? []
        SettingsPaper(title: option?.name ?? "") {
            if all.count > 9 {
                HStack(spacing: 9) {
                    PenMark(.search, side: 18).soft()
                    TextField("Search", text: $words, prompt: Text("Search").foregroundStyle(Color.inkSoft)).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .onInk()
            }
            if let option, !found.isEmpty {
                // (An agent may offer hundreds — grouped cleanly with OpenCode Go above Free.)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { groupIndex, group in
                        if groupIndex > 0 { Rectangle().fill(Color.line).frame(height: 1.5) }
                        if let title = group.title, !title.isEmpty {
                            HStack(spacing: 6) {
                                Text(verbatim: title).font(.system(.footnote, design: .rounded, weight: .heavy)).textCase(.uppercase).soft()
                                if group.isGo { OpenCodeGoBadge() }
                            }
                            .padding(.top, 14)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(Array(group.choices.enumerated()), id: \.element.value) { index, choice in
                            if index > 0 { Rectangle().fill(Color.line).frame(height: 1.5) }
                            SettingsChoice(name: choice.name, line: choice.line, isPicked: choice.value == option.value) { EmptyView() } action: { set(choice.value, for: option) }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 3)
                .onInk()
                .disabled(!link.isOn)
            } else if option != nil { Text("Nothing found").soft().frame(maxWidth: .infinity, minHeight: 92) } else if link.isOn, link.shownSettings != nil {
                Text("There is nothing to choose here now.").soft().multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 92)
            }
        }
        .task { await link.followSettings() }
        .tells($problem)
    }

    private func set(_ value: String, for option: RemoteOption) {
        Task { problem = await app.setUsual(value, for: option, of: kind, on: link) ?? problem }
    }
}

extension AppModel {
    /// What new chats with that agent start with there from now on. Returns why not.
    func setUsual(_ value: String?, for option: RemoteOption, of kind: String, on link: PhoneLink, isSure: Bool = false) async -> String? {
        if let why = await link.change(.usual(agent: kind, option: option.id, value: value, isSure: isSure ? true : nil)) { return why }
        usualChanged(value, for: option.id, of: kind, on: link.id, isSure: isSure)
        return nil
    }
}
