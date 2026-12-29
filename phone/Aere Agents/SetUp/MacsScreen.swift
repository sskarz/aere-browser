//
//  MacsScreen.swift
//  Aere Agents
//
//  The Macs this iPhone was let in by: add one, take one off, and the notes of each (`NotesScreen`).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct MacsScreen: View {
    private let app = AppModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var removing: PhoneLink?
    @State private var pages = Self.first
    @State private var deleted = DeletedNote()
    /// Where it starts, for pictures (`AppModel.show`).
    static var first: [NotesPage] = []

    /// (The pretend one only for pictures: there this page isn't offered.)
    private var links: [PhoneLink] { app.shown.links }

    private func state(of link: PhoneLink) -> String {
        if link.isUpdating, link.trouble == nil { return "Updating" }
        if link.isUpdateLate, !link.isOn, !link.isOffline { return "Not back yet" }
        guard link.isOn else { return link.troubleText?.title ?? "Connecting" }
        return ["Connected", link.update?.running.name].compactMap(\.self).joined(separator: " \u{00B7} ")
    }

    var body: some View {
        NavigationStack(path: $pages) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(links) { link in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(link.name).bold()
                                    HStack(spacing: 6) {
                                        Text(state(of: link)).font(.subheadline).soft().contentTransition(.opacity)
                                        if link.trouble == nil, link.isUpdating || !link.isOn { LoopMark(side: 13).frame(height: 0).accessibilityHidden(true) }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if link.isOn, link.hasTerminal {
                                    Button { app.openTerminal(on: link.id) } label: { PenMark(.terminal, side: 22).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect) }
                                        .buttonStyle(.press).accessibilityLabel("Terminal on \(link.name)").transition(.opacity)
                                }
                                Button("Remove") { removing = link }.buttonStyle(.inkSmall)
                            }
                            if let trouble = link.troubleText { TroubleHelp(link: link, text: trouble) }
                            if link.hasUpdateToShow { UpdateStep(link: link).transition(.opacity) }
                            if case .waiting(let code) = link.state { AskedAnew(link: link, code: code) }
                            NotesRow(link: link)
                            AlertSwitch(link: link)
                        }
                        .padding(14)
                        .onInk()
                        .motion(value: link.trouble == nil)
                        .motion(value: link.isOn && link.hasTerminal)
                        .motion(value: link.hasUpdateToShow)
                        // (An older Aere there would never answer.)
                        .task(id: link.isOn && link.update != nil && !link.isUpdating) { link.lookForUpdate() }
                    }
                    if links.contains(where: \.hasTerminal) { TerminalGuard().padding(14).onInk() }
                    Text("Lost this iPhone? Take it off in Aere on each Mac: Settings, Your Machines.").font(.subheadline).soft().padding(.top, 6)
                    Text("Aere Agents \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))").font(.caption).soft()
                }
                .padding(18)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { BottomBar { Button("Connect Another Mac") { app.sheet = .setUp }.buttonStyle(.inkPrimary) } }
            .onPaper()
            .navigationTitle("Your Macs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            // (Behind it, so that only the question's button is in ink.)
            .background {
                Color.clear.alert("Take \(removing?.name ?? "") off this iPhone?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { link in
                    Button("Remove") { app.goHome(); Alerts.shared.restIfUnused(but: link); app.macs.remove(link) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in Text("To shut this iPhone out there too, take it off in Aere: Settings, Your Machines.") }
                    .inkQuestion()
            }
            .navigationDestination(for: NotesPage.self) { page in
                switch page {
                case .notes(let mac): if let link = links.first(where: { $0.id == mac }) { NotesScreen(link: link, deleted: deleted, pages: $pages) }
                case .note(let mac, let draft, let by): if let link = links.first(where: { $0.id == mac }) { NoteScreen(link: link, deleted: deleted, draft: draft, by: by) }
                }
            }
        }
    }
}
