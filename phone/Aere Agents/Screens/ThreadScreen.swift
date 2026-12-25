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

    var body: some View {
        let thread = link.thread(chat), state = link.chats[chat]?.state
        let title = thread?.title ?? state?.title ?? "Chat"
        ChatView(link: link, project: project, chat: chat, placeholder: "Reply")
            .safeAreaInset(edge: .top, spacing: 0) { TopLine(title: title, mark: project == RemoteWire.noProject ? .agent(thread?.agent ?? state?.agent ?? "") : .thread(thread?.group ?? "idle")) }
            .navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
    }
}
