//
//  KeySheet.swift
//  Aere Agents
//
//  (2026-12-29) A key of the person's own for an agent on a Mac (docs/features/own-api-keys.md). It goes to that Mac once, which tries it and
//  keeps it: it is written down nowhere here, and can't be read again from here.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct KeyAsk: Identifiable {
    let id = UUID()
    let link: PhoneLink
    /// `RemoteAgent.kind`, and what it is called.
    let kind: String
    let agent: String
    let keys: RemoteKeys
    /// Nil: the person picks one of those it doesn't have yet.
    var service: RemoteKeys.Service?
}

struct KeySheet: View {
    let ask: KeyAsk
    private let app = AppModel.shared
    @State private var picked: RemoteKeys.Service?
    @State private var key = ""
    @State private var address = ""
    @State private var problem: String?
    /// That Mac couldn't find out whether it works.
    @State private var mayInsist = false
    @State private var isBusy = false
    @State private var isRemoving = false
    @State private var asksToRemove = false
    @State private var isDone = false
    @State private var tall: CGFloat = 360
    @FocusState private var focus: Field?
    @AppStorage(Owner.key) private var asksOwner = true
    @Environment(\.dismiss) private var dismiss
    private enum Field { case address, key }

    private var service: RemoteKeys.Service? { ask.service ?? picked }

    var body: some View {
        ScrollView {
            ZStack(alignment: .top) {
                if let service { page(of: service).transition(.inTurn) } else { choices.transition(.inTurn) }
            }
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .motion(value: service?.id)
        .motion(value: problem)
        .presentationDetents([.height(tall)])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Color.card)
        .interactiveDismissDisabled(isBusy)
        .sensoryFeedback(.success, trigger: isDone)
        .onDisappear { key = "" }
        .background {
            Color.clear.alert(service?.isAddress == true ? "Remove this server?" : "Remove this key?", isPresented: $asksToRemove) {
                Button("Remove") { remove() }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: ask.keys.isSignIn == true ? "New chats go by \(ask.agent)\u{2019}s own sign-in, if it has one." : "\(ask.agent) can\u{2019}t use \(service.map { $0.isAddress == true ? "it" : $0.name } ?? "it") any more.") }
                .inkQuestion()
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            title("Add a key").padding(.bottom, 8)
            ForEach(ask.keys.offered) { service in
                Button { picked = service } label: { SettingsLine(name: service.name) { PenMark(service.isAddress == true ? .house : .key, side: 20) } }.buttonStyle(.pressRow)
            }
            Button { dismiss() } label: { Text("Not Now").frame(maxWidth: .infinity) }.buttonStyle(.word).padding(.top, 6)
        }
    }

    private func title(_ words: String) -> some View {
        Text(verbatim: words).font(.display).fontDesign(.serif).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
    }

    private func page(of service: RemoteKeys.Service) -> some View {
        let isAddress = service.isAddress == true, isKept = service.shown != nil, isOnlyThere = service.isOnlyThere == true
        return VStack(spacing: 13) {
            PenMark(isAddress ? .house : .key, side: 34).padding(.top, 6)
            title(isAddress ? "Your own server" : ask.keys.isSignIn == true ? "\(ask.agent) with your API key" : "Your \(service.name) key")
            if let shown = service.shown { Text(verbatim: service.problem.map { "\(shown) \u{00B7} \($0)" } ?? shown).font(.subheadline).foregroundStyle(service.problem == nil ? Color.inkSoft : .signal).multilineTextAlignment(.center).privacySensitive() }
            if !isOnlyThere {
                if let words = words(about: service) { Text(verbatim: words).font(.subheadline).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
                VStack(spacing: 10) {
                    if isAddress {
                        field { TextField("Address", text: $address, prompt: prompt("http://192.168.1.20:11434")).keyboardType(.URL).focused($focus, equals: .address).submitLabel(.next).onSubmit { focus = .key } }
                    }
                    field { SecureField("Key", text: $key, prompt: prompt(isAddress ? "Key, if it wants one" : isKept ? "Paste a new key" : "Paste your key")).focused($focus, equals: .key).submitLabel(.done).onSubmit { if isReady { put(service) } } }
                }
                .disabled(isBusy)
            }
            if let problem { Text(verbatim: problem).font(.subheadline.bold()).foregroundStyle(Color.signal).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).transition(.opacity) }
            VStack(spacing: 4) {
                if !isOnlyThere {
                    Button { put(service) } label: {
                        HStack(spacing: 10) {
                            if isBusy { LoopMark(side: 20) } else if asksOwner { PenMark(.face, side: 21) }
                            Text(isRemoving ? "Removing" : isBusy ? "Checking" : isKept ? "Check and Change" : "Check and Add").contentTransition(.opacity)
                        }
                        .frame(minHeight: 26)
                    }
                    .buttonStyle(.inkPrimary).disabled(isBusy || !isReady)
                    if mayInsist { Button { put(service, isSure: true) } label: { Text("Save Anyway").frame(maxWidth: .infinity) }.buttonStyle(.word).disabled(isBusy || !isReady).transition(.opacity) }
                }
                if isKept { Button { asksToRemove = true } label: { Text("Remove").frame(maxWidth: .infinity) }.buttonStyle(.word).disabled(isBusy) }
                Button { dismiss() } label: { Text(isOnlyThere ? "Close" : "Not Now").frame(maxWidth: .infinity) }.buttonStyle(.word).disabled(isBusy)
            }
            .padding(.top, 4)
        }
        .onChange(of: key + "\n" + address) { (problem, mayInsist) = (nil, false) }
    }

    /// Who is charged, what becomes of the account it has, and that somebody may be needed at the Mac.
    private func words(about service: RemoteKeys.Service) -> String? {
        if ask.keys.isSignIn == true {
            let charged = "\(service.name) charges you for each use."
            if let account = service.endsSignIn { return "\(charged) \(ask.agent) signs out of \(account)." }
            return service.shown == nil ? charged : nil
        }
        return service.isAddress == true ? nil : "\(ask.link.name) may ask for Touch ID there when \(ask.agent) starts with it."
    }

    private var isReady: Bool { !(service?.isAddress == true ? address : key).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func prompt(_ words: String) -> Text { Text(verbatim: words).foregroundStyle(Color.inkSoft) }

    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        content().autocorrectionDisabled().textInputAutocapitalization(.never).privacySensitive()
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .onInk()
    }

    private func put(_ service: RemoteKeys.Service, isSure: Bool = false) {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines), place = address.trimmingCharacters(in: .whitespacesAndNewlines)
        send(.put(agent: ask.kind, service: service.id, key: typed.isEmpty ? nil : typed, address: service.isAddress == true ? place : nil, isSure: isSure ? true : nil), why: "Give \(ask.agent) this key on \(ask.link.name)")
    }

    private func remove() {
        guard let service else { return }
        send(.remove(agent: ask.kind, service: service.id), why: "Remove this key on \(ask.link.name)")
    }

    private func send(_ change: RemoteKeyChange, why: String) {
        guard !isBusy else { return }
        Keyboard.putAway()
        isBusy = true
        if case .remove = change { isRemoving = true }
        Task {
            defer { (isBusy, isRemoving) = (false, false) }
            if Owner.isAsked {
                switch await Owner.confirm(why) {
                case .yes: break
                case .no: return
                // (Nothing real happens on the pretend Mac.)
                case .noPasscode where app.demo != nil: break
                case .noPasscode: return problem = "This iPhone has no passcode, so anyone holding it could do this. Set one in Settings first."
                }
            }
            let answer = await ask.link.change(change)
            guard let words = answer.problem else {
                key = ""
                isDone = true
                return dismiss()
            }
            (problem, mayInsist) = (words, answer.mayInsist == true)
        }
    }
}
