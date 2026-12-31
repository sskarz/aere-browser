//
//  AgentSettingsScreen.swift
//  Aere Agents
//
//  (2026-12-29) One agent on one Mac, in Settings: how its new chats begin, who it is signed in as, and the person's own keys. All of it is
//  what that Mac says of it (`RemoteAgentSettings`), nothing here knows a model or a mode.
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

    var body: some View {
        let agent = link.shownSettings?.agent(kind), options = agent?.options ?? [], name = agent?.name ?? app.name(of: .agent(mac: link.id, kind))
        let signsIn = link.needsSignIn(kind) || link.signIn(of: kind) != nil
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
        .tells($problem)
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
                // (An agent may offer hundreds.)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(found.enumerated()), id: \.element.value) { index, choice in
                        let isNew = index == 0 || found[index - 1].group != choice.group
                        if isNew, let group = choice.group, !group.isEmpty { Text(verbatim: group).font(.system(.footnote, design: .rounded, weight: .heavy)).soft().padding(.top, 14).padding(.bottom, 2).accessibilityAddTraits(.isHeader) }
                        else if index > 0 { Rectangle().fill(Color.line).frame(height: 1.5) }
                        SettingsChoice(name: choice.name, line: choice.line, isPicked: choice.value == option.value) { EmptyView() } action: { set(choice.value, for: option) }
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
