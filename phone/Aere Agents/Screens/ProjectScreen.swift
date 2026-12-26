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
    @Environment(AppModel.self) private var app

    var body: some View {
        if let found = link.project(project) {
            ChatView(link: link, project: project, chat: found.coordinator?.id, placeholder: "Message the coordinator")
                .safeAreaInset(edge: .top, spacing: 0) { 
                    TopLine(title: found.name, mark: .project(found.icon), rename: app.naming == Naming(chat: project, place: .top) ? { app.rename(project: project, $0, on: link) } : nil) { app.acts(for: found, on: link, in: .top) }
                }
                .navigationTitle(found.name)
                .toolbar(.hidden, for: .navigationBar)
        } else {
            GoneView(text: "This project isn\u{2019}t on \(link.name) any more.")
        }
    }
}
