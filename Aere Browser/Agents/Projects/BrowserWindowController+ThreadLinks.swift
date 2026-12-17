//
//  BrowserWindowController+ThreadLinks.swift
//  Aere Browser
//
//  (2026-12-16, thread links like Claude Projects) A thread's link in an agent's answer opens that thread the way its
//  row in the Threads panel does: in the panel beside the coordinator chat (a saved one is reopened where it left off).
//

import AppKit

extension BrowserWindowController {
    func openThreadLink(_ key: UUID) {
        if ProjectSpaces.allChats.contains(where: { $0.projectKey == key && $0.phase != .closed }) {
            openThreadsPanelRow(.live(key))
        } else if ProjectChatStore.record(key) != nil, !ProjectDeletion.isHidden(thread: key) {
            openThreadsPanelRow(.saved(key))
        } else {
            rootView.pageNotice.show("That thread was deleted.", kind: .problem)
        }
    }
}
