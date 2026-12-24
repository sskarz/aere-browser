//
//  HandScreen.swift
//  Aere Agents
//
//  (iPhone browser) A page for an agent on the person's Mac: its address and what they write, nothing else of it.
//

import AereAgentKit
import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI

struct HandScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(AppModel.self) private var agents
    @Environment(\.dismiss) private var dismiss
    @State private var to: ProjectID?
    @State private var text = ""
    @FocusState private var isWriting: Bool

    private var links: [PhoneLink] { agents.shown.links.filter { !$0.projects.isEmpty } }
    private var message: String? { PhonePageRules.handOff(text, page: model.page?.url) }

    var body: some View {
        NavigationStack {
            Group { if agents.shown.links.isEmpty { noMac } else { form } }
                .onPaper()
                .navigationTitle("Hand to an Agent")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .interactiveDismissDisabled(!text.isEmpty)
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 10) {
                    SiteMark(url: model.page?.url)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.sidebar.selected?.shownTitle ?? "No page").bold().lineLimit(2)
                        Text(PhonePageRules.shownHost(model.page?.url)).font(.subheadline).soft().lineLimit(1)
                    }
                }
                if links.isEmpty { Text("Your Mac has no projects yet, or hasn\u{2019}t answered so far. Agents work in projects: make one in Aere on your Mac.") }
                ForEach(links) { link in
                    if links.count > 1 { Text("On \(link.name)").font(.small).soft() }
                    FlowRow(spacing: 8) {
                        ForEach(link.projects) { project in
                            let id = ProjectID(mac: link.id, project: project.id)
                            Button { to = id } label: {
                                HStack(spacing: 8) { ProjectMark(stored: project.icon, side: 24); Text(project.name).font(.subheadline.bold()) }
                                    .padding(.horizontal, 11).frame(minHeight: 44).paperCard(to == id ? .ink : .line, width: to == id ? 2 : 1.6, corner: 14).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(to == id ? .isSelected : [])
                        }
                    }
                }
                TextField("What should it do?", text: $text, axis: .vertical).lineLimit(3...10).padding(14).paperCard().focused($isWriting)
                Text("The work happens on your Mac. This iPhone sends only the address and what you wrote.").font(.subheadline).soft()
            }
            .padding(18)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar { Button(to.flatMap { agents.shown[$0.mac] }.map { "Send to \($0.name)" } ?? "Send", action: send).buttonStyle(.inkPrimary).disabled(to == nil || message == nil) }
        }
        .onAppear {
            // The only one there is needs no choice, and the one from the last time is likely.
            let all = links.flatMap { link in link.projects.map { ProjectID(mac: link.id, project: $0.id) } }
            if to == nil { to = all.count == 1 ? all.first : all.first { $0.project.uuidString == UserDefaults.standard.string(forKey: Self.lastKey) } }
            isWriting = true
        }
    }

    private static let lastKey = "browser.lastProject"

    private var noMac: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Agents work on your Mac").font(.headline2).fontDesign(.serif)
            Text("Connect it once, and you can hand any page to an agent there and read what it did here.").soft()
            Button("Set Up Your Mac") {
                model.afterSheet = { [model, agents] in
                    model.isShowingAgents = true
                    agents.sheet = .setUp
                }
                dismiss()
            }
            .buttonStyle(.inkPrimary)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func send() {
        guard let to, let message, let link = agents.shown[to.mac], let project = link.project(to.project) else { return }
        link.send(message, project: to.project, chat: project.coordinator?.id)
        UserDefaults.standard.set(to.project.uuidString, forKey: Self.lastKey)
        dismiss()
        // It may still be on its way: the project's page says when the Mac has it.
        model.say("On its way to \(project.name)", detail: "On \(link.name)", button: "Show") { [model, agents] in
            agents.path = [.project(mac: to.mac, to.project)]
            model.isShowingAgents = true
        }
    }
}
