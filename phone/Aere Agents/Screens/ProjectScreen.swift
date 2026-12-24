//
//  ProjectScreen.swift
//  Aere Agents
//
//  A project: its coordinator's chat, and its threads.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ProjectScreen: View {
    private enum Tab: Hashable { case chat, threads }

    let link: PhoneLink
    let project: UUID
    @State private var tab = Tab.chat

    var body: some View {
        if let found = link.project(project) {
            Group {
                switch tab {
                case .chat: ChatView(link: link, project: project, chat: found.coordinator?.id, placeholder: "Message the coordinator")
                case .threads: ThreadsList(link: link, project: found) { tab = .chat }
                }
            }
            .motion(value: tab)
            .safeAreaInset(edge: .top, spacing: 0) {
                TitleLine(title: found.name, place: tab == .threads ? "threads" : link.name) {
                    if tab == .chat, let lead = found.coordinator?.id { StopButton(link: link, chat: lead) }
                    if tab == .threads { Button("Chat") { tab = .chat } } else if !found.threads.isEmpty {
                        Button(found.threads.count == 1 ? "1 Thread" : "\(found.threads.count) Threads") { tab = .threads }
                    }
                }
            }
            .navigationTitle(found.name)
            .toolbar(.hidden, for: .navigationBar)
        } else {
            GoneView(text: "This project isn\u{2019}t on \(link.name) any more.")
        }
    }
}

/// Only while something runs.
struct StopButton: View {
    let link: PhoneLink
    let chat: UUID
    @State private var isAsking = false
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        if link.chats[chat].map({ PhoneText.canStop($0.state) }) == true {
            Button("Stop") { isAsking = true }
                .disabled(isSending || !link.isOn)
                .confirmationDialog("Stop what it is doing?", isPresented: $isAsking, titleVisibility: .visible) {
                    Button("Stop") {
                        isSending = true
                        Task {
                            problem = await link.press { .stop(id: $0, chat: chat) }
                            isSending = false
                        }
                    }
                } message: { Text("It keeps what it did so far. You can write to it again.").foregroundStyle(Color.ink) }
                .alert("It may still be running", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(problem ?? "") }
                // (Red on iOS's grey can hardly be read, and nothing is lost by it.)
                .tint(.ink)
        }
    }
}

private struct ThreadsList: View {
    let link: PhoneLink
    let project: RemoteProject
    let toChat: () -> Void
    @State private var showsResolved = false

    private static let groups = [("needsYou", "Needs you"), ("review", "Ready for review"), ("working", "Working"), ("idle", "Idle")]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if let trouble = link.troubleText { TroubleView(link: link, text: trouble) }
                if project.threads.isEmpty { Text("No threads yet. The coordinator starts them for what you ask.").soft().padding(.top, 20) }
                ForEach(Self.groups, id: \.0) { key, title in group(title, project.threads.filter { $0.group == key }, isUrgent: key == "needsYou") }
                let resolved = project.threads.filter { thread in !Self.groups.contains { $0.0 == thread.group } }
                if !resolved.isEmpty {
                    DisclosureGroup(isExpanded: $showsResolved) { ForEach(resolved) { row($0) } } label: { Text("Resolved, \(resolved.count)").font(.small).soft() }.padding(.top, 14)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .motion(value: project.threads.map { $0.group + $0.id.uuidString })
        }
        // The bar's Back leads out of the project: from here that is one page too far.
        .safeAreaInset(edge: .bottom, spacing: 0) { FloatingBar { Button { toChat() } label: { BarMark(symbol: "chevron.left") }.buttonStyle(.plain).accessibilityLabel("Back to the chat"); Spacer() } }
        .onPaper()
    }

    @ViewBuilder private func group(_ title: String, _ threads: [RemoteThread], isUrgent: Bool) -> some View {
        if !threads.isEmpty {
            Text(title).font(.small).foregroundStyle(isUrgent ? Color.signal : .inkSoft).padding(.top, 12).accessibilityAddTraits(.isHeader)
            ForEach(threads) { row($0) }
        }
    }

    private func row(_ thread: RemoteThread) -> some View {
        NavigationLink(value: Page.chat(mac: link.id, project: project.id, thread.id)) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text([thread.label, thread.title].compactMap { $0 }.joined(separator: ", ")).bold().multilineTextAlignment(.leading)
                    Spacer()
                    if let since = thread.since { Text(since, format: .relative(presentation: .numeric, unitsStyle: .narrow)).font(.caption).soft() }
                    if thread.isUnseen == true { Circle().fill(Color.signal).frame(width: 8, height: 8).accessibilityLabel("New") }
                }
                if !thread.line.isEmpty { Text(thread.line).font(.subheadline).soft().lineLimit(2).multilineTextAlignment(.leading) }
            }
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
