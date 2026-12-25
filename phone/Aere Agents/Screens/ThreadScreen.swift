//
//  ThreadScreen.swift
//  Aere Agents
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
        let thread = link.thread(chat)
        let title = thread?.title ?? link.chats[chat]?.state.title ?? "Thread"
        ChatView(link: link, project: project, chat: chat, placeholder: "Message \(thread?.label ?? "it")")
            .safeAreaInset(edge: .top, spacing: 0) { TitleLine(title: title) { ProjectMark(stored: link.project(project)?.icon, side: 30) } trailing: { StopButton(link: link, chat: chat) } }
            .navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
    }
}
