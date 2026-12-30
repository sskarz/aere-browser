//
//  FreeMode.swift
//  Aere Agents
//
//  (2026-12-29) Before an agent is put in a mode in which it never asks: what that means, and a yes of the phone's owner. The Mac takes such a
//  mode from a phone only with this (`RemotePhoneLimits.mayPick`, docs/features/iphone-app.md).
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

/// The mode somebody pressed, and what happens once they are sure.
struct FreeMode: Identifiable {
    let id = UUID()
    let link: PhoneLink
    /// The agent's name.
    let agent: String
    /// The mode's value and name, or those of an answer that leads to it.
    let value: String
    let name: String
    /// What was pressed: a mode; the answer to a plan, whose words say more than the mode's name; or "Always allow", which is about one thing.
    enum Way { case mode, plan, forGood }
    var way = Way.mode
    /// Another Mac, where "Always allow" lets the agents of every chat work.
    var machine: String?
    let act: () -> Void

    /// What the agent may do then. One that Aere doesn't know may be anything.
    var words: String {
        if let machine { return "Agents on \(link.name) won\u{2019}t ask you again before they work on \(machine)." }
        if way == .forGood { return "\(agent) won\u{2019}t ask you about this again, and does it on \(link.name) by itself." }
        return AgentModeLook(value: value, name: name) == .free ? "\(agent) can change and delete anything on \(link.name) without asking." : "\(agent) may do things on \(link.name) without asking."
    }
}

extension View {
    func warns(of mode: Binding<FreeMode?>) -> some View { sheet(item: mode) { FreeModeSheet(mode: $0).fontDesign(.rounded).tint(.ink) }.coversPages(mode.wrappedValue != nil) }
}

private struct FreeModeSheet: View {
    let mode: FreeMode
    private let app = AppModel.shared
    @State private var tall: CGFloat = 320
    @State private var isConfirming = false
    @State private var isSure = false
    @State private var problem: String?
    @AppStorage(Owner.key) private var asksOwner = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 13) {
                ModeMark(look: .free, side: 42).foregroundStyle(Color.signal).padding(.top, 6)
                Text(verbatim: title).font(.display).fontDesign(.serif).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(verbatim: mode.words).fixedSize(horizontal: false, vertical: true)
                if let problem { Text(verbatim: problem).font(.subheadline.bold()).foregroundStyle(Color.signal).fixedSize(horizontal: false, vertical: true).transition(.opacity) }
                VStack(spacing: 4) {
                    Button { confirm() } label: {
                        HStack(spacing: 10) {
                            if asksOwner { PenMark(.face, side: 21) }
                            Text(verbatim: mode.way == .mode ? "Use \(RemoteOption.short(mode.name))" : mode.name)
                        }
                        .frame(minHeight: 26)
                    }
                    .buttonStyle(.inkPrimary).disabled(isConfirming)
                    Button { dismiss() } label: { Text("Not Now").frame(maxWidth: .infinity) }.buttonStyle(.word)
                }
                .padding(.top, 6)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .motion(value: problem)
        .presentationDetents([.height(tall)])
        .presentationDragIndicator(.hidden)
        .presentationBackground(Color.card)
        // Once it is gone: what a Mac that refuses says comes over the page below, and can't while this one is still there.
        .onDisappear { if isSure { mode.act() } }
    }

    private var title: String {
        switch mode.way {
        case .mode: "\(RemoteOption.short(mode.name))?"
        case .plan: "Without asking you?"
        case .forGood: "Always allow this?"
        }
    }

    private func confirm() {
        guard Owner.isAsked else { return done() }
        isConfirming = true
        Task {
            defer { isConfirming = false }
            switch await Owner.confirm(mode.machine.map { "Let agents on \(mode.link.name) work on \($0) without asking" } ?? "Let \(mode.agent) work on \(mode.link.name) without asking") {
            case .yes: done()
            case .no: break
            // (Nothing real happens on the pretend Mac.)
            case .noPasscode where app.demo != nil: done()
            case .noPasscode: problem = "This iPhone has no passcode, so anyone holding it could do this. Set one in Settings first."
            }
        }
    }

    private func done() {
        isSure = true
        dismiss()
    }
}
