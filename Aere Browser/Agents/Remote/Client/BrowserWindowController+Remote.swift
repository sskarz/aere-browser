//
//  BrowserWindowController+Remote.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) Projects of other Macs in a window: their rows under this Mac's own on the Agents side,
//  and the page of the one that is open (`RemoteProjectView`), in the place of this Mac's chat. Opening anything of this Mac's
//  on the Agents side, the Tabs side or another Space puts the page away.
//

import AereAgentKit
import AppKit
import Foundation

/// A window's page of a project on another Mac.
@MainActor
final class RemoteWindowState {
    fileprivate(set) var open: RemoteProjectView.Shown?
    /// The Space it was opened in.
    fileprivate(set) var space: UUID?
    fileprivate(set) var view: RemoteProjectView?
    fileprivate var observer: NSObjectProtocol?
}

extension BrowserWindowController {
    /// The page card shows a project of another Mac.
    var isShowingRemoteProject: Bool {
        remote.open != nil && remote.space == currentSpace.id && projectSide == .agents && isShowingAgentChat
    }

    func installRemoteProjects() {
        guard !isIncognito else { return }
        RemoteHost.shared.windowsChanged()
        rootView.chatControls = { [weak self] in self?.chatControlsOnCard ?? [] }
        let section = rootView.sidebar.projectSection
        section.onOpenRemoteProject = { [weak self] machine, project in self?.openRemoteProject(project, on: machine) }
        section.onMachine = { [weak self] machine in self?.machinePressed(machine) }
        section.machineMenu = { [weak self] machine in self?.machineItemMenu(machine)?.build() }
        section.remoteProjectMenu = { [weak self] machine, project in
            ItemMenu(open: [.init("Open Project", "aere.menu.remote.open") { self?.openRemoteProject(project, on: machine) }]).build()
        }
        remote.observer = NotificationCenter.default.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow else { return }
                if let open = self.remote.open, RemoteMachines.shared.machine(open.machine) == nil {
                    if let again = RemoteMachines.shared.successors[open.machine], RemoteMachines.shared.machine(again) != nil {
                        // It was set up again: the same project, over the new connection.
                        self.remote.open = .init(machine: again, project: open.project, thread: open.thread)
                        self.remote.view?.show(self.remote.open)
                    } else {
                        // It was taken off the list.
                        self.leaveRemoteProject()
                    }
                }
                self.reloadSidebar()
                if self.isShowingRemoteProject { self.remote.view?.refresh() }
            }
        }
    }

    /// What the person presses in the chats on the page card (message box, questions), in the root view's coordinates: a notice
    /// at the card's bottom stands above it.
    var chatControlsOnCard: [NSRect] {
        guard isShowingAgentChat else { return [] }
        // Where they are now, also in the pass that moves them.
        rootView.container.layoutSubtreeIfNeeded()
        var parts: [(view: NSView, rect: NSRect)] = []
        if isShowingRemoteProject {
            for chat in [remotePage.coordinator, remotePage.thread] { parts.append((chat, chat.controlsRect)) }
        } else if hasAgentPaneController {
            for pane in [agentPaneController.view, agentPaneController.threadPane?.view].compactMap({ $0 }) { parts.append((pane, pane.controlsRect)) }
        }
        return parts.filter { $0.view.window === window && !$0.view.isHiddenOrHasHiddenAncestor }.map { $0.view.convert($0.rect, to: rootView) }
    }

    func openRemoteProject(_ project: UUID, on machine: UUID, thread: UUID? = nil) {
        guard projectSide != nil, RemoteMachines.shared.machine(machine) != nil else { return }
        commandBar.dismiss()
        // First nothing is open, so that bringing the Agents side up doesn't bring the last one back.
        remote.open = nil
        if projectSide == .tabs || !isShowingAgentChat { setProjectSide(.agents) }
        if !isShowingAgentChat { showAgentChatTab() }
        remote.open = .init(machine: machine, project: project, thread: thread)
        remote.space = currentSpace.id
        remotePage.show(remote.open)
        reloadSidebar()
        refreshSelection()
        remotePage.focus()
    }

    /// This Mac's own chat or page comes back.
    func leaveRemoteProject() {
        guard remote.open != nil else { return }
        let wasShown = isShowingRemoteProject
        remote.open = nil
        remote.space = nil
        // Nothing of it is asked for any more.
        remote.view?.show(nil)
        guard wasShown else { return }
        reloadSidebar()
        refreshSelection()
    }

    var remotePage: RemoteProjectView {
        if let view = remote.view { return view }
        let view = RemoteProjectView(frame: .zero)
        view.onOpenLink = { [weak self] url in
            guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
            if scheme == "mailto" { NSWorkspace.shared.open(url) } else { self?.openRemoteLink(url) }
        }
        view.onNotice = { [weak self] text in self?.rootView.pageNotice.show(text, kind: .problem) }
        view.onCopied = { [weak self] text in self?.rootView.pageNotice.show(text, kind: .saved) }
        view.onHelp = { [weak self] help, machine in self?.helpMachine(machine, help) }
        view.onThread = { [weak self] in
            guard let self, let shown = self.remote.view?.shown else { return }
            self.remote.open = shown
        }
        remote.view = view
        return view
    }

    /// A link in a chat of another Mac. "localhost:3000" there is a site of that Mac's.
    private func openRemoteLink(_ url: URL) {
        guard let machine = remote.open?.machine else {
            openTab(url: url, inBackground: false)
            return
        }
        Task { @MainActor [weak self] in
            let answer = await RemotePages.shared.open(url, from: machine)
            guard let self, !self.isClosingWindow else { return }
            switch answer {
            case .asItIs: self.openTab(url: url, inBackground: false)
            case .open(let moved): self.openTab(url: moved, inBackground: false)
            case .problem(let words): self.rootView.pageNotice.show(words, kind: .problem)
            }
        }
    }

    /// The window is closing.
    func endRemoteProjects() {
        RemoteHost.shared.windowsChanged()
        remote.observer.map(NotificationCenter.default.removeObserver)
        remote.observer = nil
        remote.open = nil
        remote.view?.show(nil)
        remote.view = nil
    }

    // MARK: A Mac's row

    private func machinePressed(_ id: UUID) {
        guard let machine = RemoteMachines.shared.machine(id), let link = RemoteMachines.shared.link(id) else { return }
        guard case .trouble(let trouble) = link.state else { return RemoteSettings.open() }
        helpMachine(id, RemoteTroubleText(trouble, name: machine.name, usesOwnKey: machine.ownKey != nil).help)
    }

    private func helpMachine(_ id: UUID, _ help: RemoteTroubleText.Help) {
        switch help {
        case .tryAgain: RemoteMachines.shared.link(id)?.connect()
        case .guide: RemoteJoinGuide.show(in: window, again: RemoteMachines.shared.machine(id))
        case .open(let url): openTab(url: url, inBackground: false)
        }
    }

    func machineItemMenu(_ id: UUID) -> ItemMenu? {
        guard let machine = RemoteMachines.shared.machine(id) else { return nil }
        let isOn = RemoteMachines.shared.link(id)?.isOn ?? false
        return ItemMenu(
            open: [.init("Try Again", "aere.menu.machine.connect", isEnabled: !isOn) { RemoteMachines.shared.link(id)?.connect() }],
            own: [.action(.init("Your Machines Settings\u{2026}", "aere.menu.machine.settings") { RemoteSettings.open() })],
            rename: .init("Rename\u{2026}", "aere.menu.machine.rename") { [weak self] in RemoteSettings.rename(machine, in: self?.window) },
            delete: [.init("Remove \(machine.name)\u{2026}", "aere.menu.machine.remove") { [weak self] in
                guard let self else { return }
                RemoteSettings.remove(machine, at: self.rootView.sidebar.projectSection.machineRow(id) ?? self.rootView.sidebar.projectSection)
            }])
    }

    /// The rows for the sidebar. `space`'s own open one is lit.
    func remoteMachineRows(in space: Space) -> [ProjectSectionModel.MachineGroup] {
        guard AereSettings.shared.agentsEnabled, !isIncognito else { return [] }
        let open = isShowingRemoteProject && space.id == currentSpace.id ? remote.open : nil
        return RemoteMachines.shared.list.map { machine in
            let link = RemoteMachines.shared.link(machine.id)
            let status: String = switch link?.state {
            case .on: ""
            case .connecting(let isAgain): isAgain ? "connecting again\u{2026}" : "connecting\u{2026}"
            // The number first: it is what the person compares, and a narrow row cuts the end off.
            case .waiting(let code): "\(code) \u{00B7} press Allow there"
            case .trouble(let trouble) where trouble.triesAgain: "not reachable"
            case .trouble: "needs a look"
            case .off, nil: "not connected"
            }
            let projects = (link?.shownProjects ?? (machine.projects ?? []).map { RemoteProject(id: $0.id, name: $0.name, icon: $0.icon) }).map { project in
                ProjectSectionModel.ProjectRow(id: project.id, name: project.name, icon: RemoteIn.icon(project.icon), needsYou: link?.isOn == true ? project.needsYou : 0,
                                               isOpen: open?.machine == machine.id && open?.project == project.id)
            }
            return .init(id: machine.id, name: machine.name, isOn: link?.isOn ?? false, status: status, projects: projects)
        }
    }
}
