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
    @Environment(AppModel.self) private var app

    var body: some View {
        let thread = link.thread(chat), state = link.chats[chat]?.state
        // (Another agent goes on from here: its page is about to come.)
        let next = app.goingOn.flatMap { $0.chat == chat ? link.thread($0.next)?.agent : nil }
        let title = thread?.title ?? state?.title ?? "Chat"
        ChatView(link: link, project: project, chat: chat, placeholder: "Reply")
            .safeAreaInset(edge: .top, spacing: 0) { TopLine(title: title, mark: project == RemoteWire.noProject ? .agent(next ?? thread?.agent ?? state?.agent ?? "") : .thread(thread?.group ?? "idle")) }
            .navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
    }
}
