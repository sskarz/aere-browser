//
//  ProjectScreen.swift
//  Aere Agents
//
//  A project: its coordinator's chat. Its threads are a page of their own (`ThreadsScreen`).
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct ProjectScreen: View {
    let link: PhoneLink
    let project: UUID
    private let app = AppModel.shared

    var body: some View {
        if let found = link.project(project) {
            ChatView(link: link, project: project, chat: found.coordinator?.id, placeholder: "Message the coordinator")
                .safeAreaInset(edge: .top, spacing: 0) { 
                    TopLine(title: found.name, mark: .project(found.icon), rename: app.naming == Naming(chat: project, place: .top) ? { app.rename(project: project, $0, on: link) } : nil) { app.acts(for: found, on: link, in: .top) }
                        .works(link, found.coordinator?.id)
                }
                .navigationTitle(found.name)
                .toolbar(.hidden, for: .navigationBar)
        } else {
            GoneView(text: link.goneText(of: project))
        }
    }
}
