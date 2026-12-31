//
//  ThreadScreen.swift
//  Aere Agents
//
//  One of a project's threads, or a chat outside projects.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct ThreadScreen: View {
    let link: PhoneLink
    let project: UUID
    let chat: UUID
    private let app = AppModel.shared
    @State private var showTasksSheet = false

    var body: some View {
        let thread = link.thread(chat), state = link.chats[chat]?.state
        let title = thread?.title ?? state?.title ?? "Chat"
        let isPlain = project == RemoteWire.noProject
        let mark = isPlain ? PageMark.agent(thread?.agent ?? state?.agent ?? "") : .thread(thread?.group ?? "idle")
        let tasks = isPlain ? [] : resolvedTasks(for: state)
        let isPinned = thread?.isPinned == true
        let isResolved = thread?.group == "resolved"
        let projectName = isPlain ? nil : link.project(project)?.name
        let canEdit = !isPlain && link.mayEdit(chat)
        let canPin = !isPlain && link.mayPin(chat)
        let sourcePage = Page.chat(mac: link.id, project: project, chat)
        ChatView(link: link, project: project, chat: chat, placeholder: "Reply")
            .safeAreaInset(edge: .top, spacing: 0) {
                if isPlain {
                    TopLine(title: title, mark: mark, rename: app.naming == Naming(chat: chat, place: .top) ? { app.rename(chat, $0, on: link) } : nil) {
                        thread.map { app.acts(for: $0, of: project, on: link, in: .top) } ?? []
                    }
                    .works(link, chat)
                } else {
                    ThreadTopBar(
                        projectName: projectName,
                        title: title,
                        mark: mark,
                        threadLabel: thread?.label,
                        isPinned: isPinned,
                        isResolved: isResolved,
                        tasks: tasks,
                        canEdit: canEdit,
                        canPin: canPin,
                        machineName: link.name,
                        isOnline: link.isOn,
                        hasTerminal: link.hasTerminal,
                        hasScreen: link.hasScreen,
                        rename: app.naming == Naming(chat: chat, place: .top) ? { app.rename(chat, $0, on: link) } : nil,
                        works: (link, chat),
                        showTasksSheet: $showTasksSheet,
                        onTogglePin: { app.edit(chat, .pin(!isPinned), on: link) },
                        onCopyID: { if let label = thread?.label { UIPasteboard.general.string = label } },
                        onRename: { app.startNaming(Naming(chat: chat, place: .top), title) },
                        onToggleResolve: { app.edit(chat, isResolved ? .reopen : .resolve, on: link) },
                        onOpenTerminal: { app.press(tool: .terminal, from: sourcePage) },
                        onOpenScreen: { app.press(tool: .screen, from: sourcePage) },
                        acts: { thread.map { app.acts(for: $0, of: project, on: link, in: .top) } ?? [] }
                    )
                }
            }
            .sheet(isPresented: $showTasksSheet) {
                ThreadTasksSheet(tasks: tasks, threadTitle: title)
            }
            .onChange(of: chat) {
                showTasksSheet = false
            }
            .onChange(of: tasks.isEmpty) {
                if tasks.isEmpty { showTasksSheet = false }
            }
            // Gone while its name is typed over.
            .onChange(of: thread == nil) {
                guard thread == nil, app.naming == Naming(chat: chat, place: .top) else { return }
                Keyboard.putAway()
                app.endNaming()
            }
            .navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
    }
}
