//
//  BrowserWindowController+Terminal.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Terminals in a window: this Mac's under a project's or a chat's page, and another Mac's as a page of
//  its own (`RemoteProjectView`, which also has the ones under a project there).
//

import AereAgentKit
import AppKit
import Foundation

extension BrowserWindowController {
    func wireTerminal(_ desk: ProjectDeskView) {
        desk.terminal.onLink = { [weak self] url in self?.openTab(url: url, inBackground: false) }
        desk.terminal.onNotice = { [weak self] text in self?.rootView.pageNotice.show(text, kind: .problem) }
        desk.terminal.onLeave = { [weak self] in if self?.hasAgentPaneController == true { self?.agentPaneController.focusComposer() } }
        desk.header.onTerminal = { [weak self] in self?.toggleTerminal() }
    }

    /// The page the desk shows: the open project, or a chat outside projects that has begun.
    private var terminalPage: TerminalPanel.Page? {
        guard showsProjectDesk, !isIncognito else { return nil }
        if showsProjectPage { return openProjectID.map { .init(id: $0) } }
        guard openProjectID == nil, let chat = agentPaneController.chat, chat.projectSpaceID == nil, !chat.isNewChat else { return nil }
        return .init(id: chat.projectKey)
    }

    private func terminalScope(_ page: TerminalPanel.Page) -> TerminalPanel.Scope {
        guard let project = openProjectID, page.id == project else { return .init(page: page, chats: page.id.map { [$0] }, chat: page.id) }
        let coordinator = ProjectDeletion.coordinatorKey(in: project)
        return .init(page: page, chats: ProjectDeletion.threadKeys(in: project).union([coordinator].compactMap { $0 }),
                     chat: projectPageThread?.projectKey ?? agentPaneController.chat?.projectKey ?? coordinator, project: project)
    }

    /// The page, or what is on it, changed.
    func refreshTerminal(_ desk: ProjectDeskView) {
        let page = terminalPage
        if hasAgentPaneController { agentPaneController.view?.offersTerminal = page != nil && !showsProjectPage }
        desk.terminal.show(page, scope: { page.map(terminalScope) ?? .init(page: .init(), chats: []) }, source: { OwnTerminals() })
    }

    func toggleTerminal() {
        guard let page = terminalPage, let desk = projectDeskStorage else { return }
        desk.terminal.show(page, scope: { terminalScope(page) }, source: { OwnTerminals() })
        desk.terminal.toggle(scope: terminalScope(page)) { OwnTerminals() }
    }

    /// The terminals of another Mac, in the place of its projects.
    func openMachineTerminal(_ machine: UUID) {
        openRemote(.init(machine: machine, project: RemoteWire.noProject, isMachine: true))
        remotePage.comeUpMachine()
    }

    /// Its screen, there too.
    func openMachineScreen(_ machine: UUID) {
        openRemote(.init(machine: machine, project: RemoteWire.noProject, isMachine: true, showsScreen: true))
        remotePage.comeUpMachine()
    }

    /// The panel whose terminal has the keyboard.
    private var typedTerminal: TerminalPanel? {
        [projectDeskStorage?.terminal.panel, remoteTerminalPanels.drawer, remoteTerminalPanels.page].compactMap { $0 }.first { $0.window === window && $0.hasKeyboard }
    }

    /// Esc, and whatever else Aere takes for itself only where nobody types into a shell.
    var isTypingInTerminal: Bool { typedTerminal != nil }

    /// ⌘W in a terminal is that terminal's.
    func closeTypedTerminal() -> Bool { typedTerminal?.closeSelected() ?? false }
}
