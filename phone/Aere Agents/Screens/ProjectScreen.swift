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
                case .threads: ThreadsList(link: link, project: found)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("Show", selection: $tab) {
                    Text("Chat").tag(Tab.chat)
                    Text(found.threads.isEmpty ? "Threads" : "Threads, \(found.threads.count)").tag(Tab.threads)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Color.paper)
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(found.name)
            .toolbar {
                ToolbarItem(placement: .principal) { PageTitle(title: found.name, line: "On \(link.name)") }
                if tab == .chat, let lead = found.coordinator?.id { ToolbarItem(placement: .topBarTrailing) { StopButton(link: link, chat: lead) } }
            }
        } else {
            GoneView(text: "This project isn\u{2019}t on \(link.name) any more.")
        }
    }
}

struct PageTitle: View {
    let title: String
    let line: String
    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(.headline, design: .serif, weight: .bold)).italic().lineLimit(1)
            Text(line).font(.caption.weight(.semibold)).soft().lineLimit(1)
        }
        .accessibilityElement(children: .combine)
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
        if let status = link.chats[chat]?.state.status, ["working", "needsYou"].contains(status) {
            Button("Stop") { isAsking = true }
                .disabled(isSending || !link.isOn)
                .confirmationDialog("Stop what it is doing?", isPresented: $isAsking, titleVisibility: .visible) {
                    Button("Stop", role: .destructive) {
                        isSending = true
                        Task {
                            problem = await link.press { .stop(id: $0, chat: chat) }
                            isSending = false
                        }
                    }
                } message: { Text("It keeps what it did so far. You can write to it again.") }
                .alert("It may still be running", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(problem ?? "") }
        }
    }
}

private struct ThreadsList: View {
    let link: PhoneLink
    let project: RemoteProject
    @State private var showsResolved = false

    private static let groups = [("needsYou", "Needs you"), ("review", "Ready for review"), ("working", "Working"), ("idle", "Idle")]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if let trouble = link.troubleText { TroubleView(text: trouble) { link.wake() } }
                if project.threads.isEmpty { Text("No threads yet. The coordinator starts them for what you ask.").soft().padding(.top, 20) }
                ForEach(Self.groups, id: \.0) { key, title in group(title, project.threads.filter { $0.group == key }, isUrgent: key == "needsYou") }
                let resolved = project.threads.filter { thread in !Self.groups.contains { $0.0 == thread.group } }
                if !resolved.isEmpty {
                    DisclosureGroup(isExpanded: $showsResolved) { ForEach(resolved) { row($0) } } label: { Text("Resolved, \(resolved.count)").font(.small).soft() }.padding(.top, 14)
                }
            }
            .padding(18)
        }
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
