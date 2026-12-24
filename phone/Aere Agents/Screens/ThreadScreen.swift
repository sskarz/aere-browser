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
        let thread = link.thread(chat), place = link.project(project)?.name ?? link.name
        let title = thread?.title ?? link.chats[chat]?.state.title ?? "Thread"
        ChatView(link: link, project: project, chat: chat, placeholder: "Message \(thread?.label ?? "it")")
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .principal) { PageTitle(title: title, line: thread?.label.map { "\($0) in \(place)" } ?? place) }
                ToolbarItem(placement: .topBarTrailing) { StopButton(link: link, chat: chat) }
            }
    }
}
