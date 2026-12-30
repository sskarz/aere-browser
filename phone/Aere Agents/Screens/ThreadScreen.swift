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

struct ThreadScreen: View {
    let link: PhoneLink
    let project: UUID
    let chat: UUID
    private let app = AppModel.shared

    var body: some View {
        let thread = link.thread(chat), state = link.chats[chat]?.state
        let title = thread?.title ?? state?.title ?? "Chat"
        let mark = project == RemoteWire.noProject ? PageMark.agent(thread?.agent ?? state?.agent ?? "") : .thread(thread?.group ?? "idle")
        ChatView(link: link, project: project, chat: chat, placeholder: "Reply")
            .safeAreaInset(edge: .top, spacing: 0) {
                TopLine(title: title, mark: mark, rename: app.naming == Naming(chat: chat, place: .top) ? { app.rename(chat, $0, on: link) } : nil) {
                    thread.map { app.acts(for: $0, of: project, on: link, in: .top) } ?? []
                }
                .works(link, chat)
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
