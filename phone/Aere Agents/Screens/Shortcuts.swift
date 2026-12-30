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
        if !app.isCovered, !app.shown.links.isEmpty {
            ShortcutKey(name: "New Chat", key: "n") {
                guard app.writes != .new || !app.isOnTop(.new) else { return }
                app.newChat()
                // (Once the other box is done with its keyboard.)
                Task { app.write() }
            }
            if !app.hasSideOver {
                if let on = app.path.last, on.project != RemoteWire.noProject, app.shown[on.mac]?.startsThreads == true {
                    ShortcutKey(name: "New Thread", key: "n", with: [.command, .shift]) {
                        app.newThread(of: on.project, on: on.mac)
                        Task { app.write(in: .thread(mac: on.mac, project: on.project)) }
                    }
                }
                if !app.path.isEmpty { ShortcutKey(name: "Back", key: "[") { app.goBack() } }
            }
            ShortcutKey(name: "Search", key: "f") { if !app.hasSideOver, app.acts.contains(where: { $0.id == .find }) { app.searchesPage = true } else { app.search() } }
            ShortcutKey(name: "Search Everything", key: "k") { app.search() }
            ShortcutKey(name: "Chats", key: "1") { app.pick(.chats) }
            ShortcutKey(name: "Projects", key: "2") { app.pick(.projects) }
            ShortcutKey(name: "Needs You", key: "3") { app.pick(.needs) }
            ShortcutKey(name: "Close", key: .escape, with: [], action: close)
            TextStepKeys()
        }
    }

    /// The nearest thing there is to close. One key for all of it: of two with the same iOS takes either.
    private func close() {
        if Keyboard.isComposing { return }
        if let card = app.openCard { return card.close() }
        if app.setup != nil { return app.setup = nil }
        if app.hasSideOver { return app.toggleSide() }
        if app.searchesPage { return app.searchesPage = false }
        Keyboard.putAway()
    }
}

/// ⌘, is iOS's own for the app's page in Settings, and opens that wherever ours isn't there: so it is taken in its place, and always there.
struct SettingsKey: Commands {
    private let app = AppModel.shared

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings") { if !app.isCovered, !app.shown.links.isEmpty { app.showSettings() } }.keyboardShortcut(",")
        }
    }
}

extension View {
    /// While iOS asks something over a page (`alert`), the shortcuts would act behind it, and take Esc from it.
    func coversPages(_ isAsking: Bool) -> some View { modifier(CoversPages(isAsking: isAsking)) }
}

private struct CoversPages: ViewModifier {
    let isAsking: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isAsking, initial: true) { note(isAsking) }
            .onDisappear { note(false) }
    }

    private func note(_ isAsking: Bool) {
        let app = AppModel.shared
        guard isAsking != app.alerts.contains(id) else { return }
        if isAsking { app.alerts.insert(id) } else { app.alerts.remove(id) }
    }
}

extension AppModel {
    /// Something lies over the pages: their shortcuts would act behind it.
    var isCovered: Bool { !alerts.isEmpty || asking != nil || held != nil || sheet != nil || editProblem != nil || picksFrom != nil || AgentsFirstRun.shared.run != nil }
    /// The sidebar in front of the page.
    var hasSideOver: Bool { isSideOut && !isWide }

    /// This box is on the page that is seen, or on the one beside it.
    func isOnTop(_ box: MessageBox) -> Bool {
        guard !isCovered, !hasSideOver else { return false }
        let pages = [path.last, panel.flatMap { _ in self.pages(of: tab).last }]
        switch box {
        case .new: return tab == .chats && path.isEmpty
        case .newProject: if case .newProject? = path.last { return true } else { return false }
        case .thread(let mac, let project): return path.last == .newThread(mac: mac, project)
        case .chat(let mac, let project, let chat):
            let id = chat ?? shown[mac]?.project(project)?.coordinator?.id
            return pages.contains { page in
                switch page {
                case .chat(mac, project, let one)?: one == id
                case .project(mac, project)?: chat == nil
                default: false
                }
            }
        }
    }

    /// After Return on a real keyboard: nothing came over the box, and no name is written instead.
    func goesOnWriting(in box: MessageBox, setup: Setup?) -> Bool { isOnTop(box) && (setup == nil || setup == .commands) && naming == nil }

    /// Nobody writes anywhere: Return is for the page's own box.
    func isAtRest(at box: MessageBox) -> Bool { isOnTop(box) && !isWriting && writer == nil && setup == nil && openCard == nil && naming == nil && !isSearching && !searchesPage }
}
