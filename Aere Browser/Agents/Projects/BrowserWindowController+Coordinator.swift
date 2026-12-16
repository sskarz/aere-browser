//
//  BrowserWindowController+Coordinator.swift
//  Aere Browser
//
//  (Agents redesign PR 4, 2026-12-14) The window's side of a project's coordinator: the threads panel's rows, and
//  changing the coordinator's agent (it carries on with a summary, like Switch agent). (Agent experience PR A) What
//  threads may do without asking moved to the panel's Context tab (BrowserWindowController+ProjectPage.swift).
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// A threads panel row: a running thread opens; one asleep since Aere restarted is reopened (with its history).
    func openThreadsPanelRow(_ id: ProjectThreadsModel.RowID) {
        switch id {
        case .live(let key):
            guard let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key }) else { return }
            openProjectThread(ObjectIdentifier(chat))
        case .saved(let key):
            guard !ProjectDeletion.isHidden(thread: key), let record = ProjectChatStore.record(key) else { return }
            let pane = agentPaneController
            let isFull = pane.chats.count >= AgentPaneController.maxChats
            if pane.reopenProjectChat(record, shows: true) == nil {
                if isFull, pane.chats.count >= AgentPaneController.maxChats { return }  // (the window said so)
                rootView.pageNotice.show("\(AereAgent(kind: record.kind).displayName) isn't set up on this Mac any more, so that thread can't be reopened.",
                                         kind: .problem)
            } else if record.resolved, var reopened = ProjectChatStore.record(record.key) {
                // Resolved: it comes back as it was (the person asked for it again).
                reopened.resolved = false
                ProjectChatStore.save(reopened)
            }
            refreshProjectDesk()
        }
    }
}
