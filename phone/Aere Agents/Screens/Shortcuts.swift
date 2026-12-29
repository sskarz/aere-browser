//
//  Shortcuts.swift
//  Aere Agents
//
//  What a real keyboard's shortcuts do wherever the person is. Those of a box, a card or a question are where these are
//  (docs/features/iphone-app.md, "A real keyboard").
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct Shortcuts: View {
    private let app = AppModel.shared

    var body: some View {
        // What lies over the pages has its own.
        if app.asking == nil, app.held == nil, !app.shown.links.isEmpty {
            ShortcutKey(name: "New Chat", key: "n") {
                app.newChat()
                app.write()
            }
            if let on = app.path.last, on.project != RemoteWire.noProject, app.shown[on.mac]?.startsThreads == true {
                ShortcutKey(name: "New Thread", key: "n", with: [.command, .shift]) { app.newThread() }
            }
            ShortcutKey(name: "Search", key: "f") { if app.acts.contains(where: { $0.id == .find }) { app.searchesPage = true } else { app.search() } }
            ShortcutKey(name: "Search Everything", key: "k") { app.search() }
            ShortcutKey(name: "Chats", key: "1") { app.pick(.chats) }
            ShortcutKey(name: "Projects", key: "2") { app.pick(.projects) }
            ShortcutKey(name: "Needs You", key: "3") { app.pick(.needs) }
            ShortcutKey(name: "Your Macs", key: ",") { app.showMacs() }
            if !app.path.isEmpty { ShortcutKey(name: "Back", key: "[") { app.goBack() } }
            if let close { ShortcutKey(name: "Close", key: .escape, with: [], action: close) }
        }
    }

    /// The nearest thing there is to close. (The card over a chat's box closes itself.)
    private var close: (() -> Void)? {
        if app.setup != nil { return { app.setup = nil } }
        if app.isSearching, app.isWide { return { Keyboard.putAway() } }
        if app.isSideOut, !app.isWide { return { app.toggleSide() } }
        if app.searchesPage { return { app.searchesPage = false } }
        return app.isWriting || app.writer != nil ? { Keyboard.putAway() } : nil
    }
}

extension AppModel {
    /// Nobody writes anywhere, and nothing lies over the page: Return is for the page's own box.
    var isAtRest: Bool { !isWriting && writer == nil && setup == nil && asking == nil && held == nil && naming == nil && !isSearching && !searchesPage && (isWide || !isSideOut) && AgentsFirstRun.shared.run == nil }
}
