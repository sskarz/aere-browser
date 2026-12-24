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
            self?.remoteProjectItemMenu(project, on: machine).build()
        }
        section.onNewRemoteProject = { [weak self] machine in self?.newRemoteProject(on: machine) }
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
        // Without a button it comes back by itself: trying now does no harm.
        helpMachine(id, RemoteTroubleText(trouble, machine: machine).help ?? .tryAgain)
    }

    private func helpMachine(_ id: UUID, _ help: RemoteTroubleText.Help) {
        switch help {
        case .tryAgain, .askAgain: RemoteMachines.shared.link(id)?.connect()
        case .guide: RemoteJoinGuide.show(in: window, again: RemoteMachines.shared.machine(id))
        case .open(let url): openTab(url: url, inBackground: false)
        case .connect, .update, .localNetwork, .tailscale: RemoteSettings.help(help, in: window)
        }
    }

    func machineItemMenu(_ id: UUID) -> ItemMenu? {
        guard let machine = RemoteMachines.shared.machine(id) else { return nil }
        let isOn = RemoteMachines.shared.link(id)?.isOn ?? false
        return ItemMenu(
            open: [.init("Try Again", "aere.menu.machine.connect", isEnabled: !isOn) { RemoteMachines.shared.link(id)?.connect() }],
            own: (RemoteMachines.shared.link(id)?.agents == nil ? [] : [
                .action(.init("New Project\u{2026}", "aere.menu.machine.newProject", isEnabled: isOn) { [weak self] in self?.newRemoteProject(on: id) }),
            ]) + [.action(.init("Your Machines Settings\u{2026}", "aere.menu.machine.settings") { RemoteSettings.open() })],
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
            case .waiting(let code): "\(code) \u{00B7} " + (machine.isLinux == true ? "aere devices allow" : "press Allow there")
            case .trouble(let trouble) where trouble.triesAgain: "not reachable"
            case .trouble: "needs a look"
            case .off, nil: "not connected"
            }
            let projects = (link?.shownProjects ?? (machine.projects ?? []).map { RemoteProject(id: $0.id, name: $0.name, icon: $0.icon) }).map { project in
                ProjectSectionModel.ProjectRow(id: project.id, name: project.name, icon: RemoteIn.icon(project.icon), needsYou: link?.isOn == true ? project.needsYou : 0,
                                               isOpen: open?.machine == machine.id && open?.project == project.id)
            }
            return .init(id: machine.id, name: machine.name, isOn: link?.isOn ?? false, status: status, projects: projects,
                         makesProjects: link?.isOn == true && link?.agents != nil)
        }
    }

    // MARK: Projects on a machine without a screen

    /// On another Mac projects are made, renamed and removed at that Mac; a Linux machine has only this one for it.
    func remoteProjectItemMenu(_ project: UUID, on machine: UUID) -> ItemMenu {
        var menu = ItemMenu(open: [.init("Open Project", "aere.menu.remote.open") { [weak self] in self?.openRemoteProject(project, on: machine) }])
        guard let link = RemoteMachines.shared.link(machine), link.agents != nil else { return menu }
        menu.rename = .init("Rename\u{2026}", "aere.menu.remote.rename", isEnabled: link.isOn) { [weak self] in self?.renameRemoteProject(project, on: machine) }
        menu.delete = [.init("Remove Project\u{2026}", "aere.menu.remote.remove", isEnabled: link.isOn) { [weak self] in self?.removeRemoteProject(project, on: machine) }]
        return menu
    }

    /// Asks for a folder there and for an agent. `problem`: what that machine said to the last try.
    func newRemoteProject(on id: UUID, folder: String = "", agent: String? = nil, problem: String? = nil) {
        guard let window, let link = RemoteMachines.shared.link(id), let agents = link.agents else { return }
        guard !agents.isEmpty else {
            // The person may have installed one since: that machine looks again.
            return link.press({ .project(id: $0, .lookForAgents) }, done: { [weak self] failed in
                guard let self, !self.isClosingWindow else { return }
                if link.agents?.isEmpty == false { return self.newRemoteProject(on: id, folder: folder, agent: agent, problem: problem) }
                self.rootView.pageNotice.show(failed ?? "Aere found no agent on \(link.name) yet. Install one there and sign in to it, then try again.", kind: .problem)
            })
        }
        let form = RemoteProjectForm(agents: agents, folder: folder, agent: agent)
        let alert = NSAlert()
        alert.messageText = "New project on \(link.name)"
        alert.informativeText = problem ?? "Which folder there should its agents work in?"
        alert.accessoryView = form
        alert.addButton(withTitle: "Make Project")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = form.folder
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.makeRemoteProject(folder: form.folder.stringValue, agent: form.picked, on: id) }
        }
    }

    func makeRemoteProject(folder: String, agent: String?, on id: UUID) {
        guard let link = RemoteMachines.shared.link(id) else { return }
        let folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty else { return newRemoteProject(on: id, agent: agent, problem: "Type a folder on \(link.name), such as ~/code/app.") }
        let before = Set(link.shownProjects.map(\.id))
        link.press({ .project(id: $0, .add(folder: folder, name: nil, agent: agent)) }, done: { [weak self] problem in
            guard let self, !self.isClosingWindow else { return }
            if let problem { return self.newRemoteProject(on: id, folder: folder, agent: agent, problem: problem) }
            // Its list with the new one in it comes right after.
            Task { @MainActor [weak self] in
                for _ in 0..<50 {
                    guard let self, !self.isClosingWindow else { return }
                    if let new = link.shownProjects.first(where: { !before.contains($0.id) }) { return self.openRemoteProject(new.id, on: id) }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        })
    }

    private func renameRemoteProject(_ project: UUID, on id: UUID) {
        guard let window, let link = RemoteMachines.shared.link(id), let name = link.project(project)?.name else { return }
        RemoteSettings.askName("Rename \(name)", note: "It is called that on \(link.name) and on every device that opens it.", name: name, in: window) { [weak self] name in
            self?.changeRemoteProject(.rename(project: project, name: name), on: link)
        }
    }

    private func removeRemoteProject(_ project: UUID, on id: UUID) {
        guard let link = RemoteMachines.shared.link(id), let name = link.project(project)?.name else { return }
        let section = rootView.sidebar.projectSection
        ItemDeleteConfirm.ask("Remove \(name)? Its chats go from \(link.name). The folder, its branches and copies with unsaved work stay.",
                              identifier: "aere.remote.removeConfirm", deleteTitle: "Remove", at: section.remoteProjectRow(project, on: id) ?? section) { [weak self] in
            self?.changeRemoteProject(.remove(project: project), on: link)
        }
    }

    private func changeRemoteProject(_ change: RemoteProjectChange, on link: RemoteMachineLink) {
        link.press({ .project(id: $0, change) }, done: { [weak self] problem in
            guard let problem, let self, !self.isClosingWindow else { return }
            self.rootView.pageNotice.show(problem, kind: .problem)
        })
    }
}

/// A folder there, and which agent the project starts with.
final class RemoteProjectForm: NSView {
    let folder: NSTextField
    private let agents: [RemoteAgent]
    private let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26))

    init(agents: [RemoteAgent], folder path: String, agent: String?) {
        self.agents = agents
        folder = NSTextField(string: path)
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 60))
        folder.frame = NSRect(x: 0, y: 34, width: 280, height: 24)
        folder.placeholderString = "~/code/app"
        folder.setAccessibilityIdentifier("aere.remote.new.folder")
        folder.setAccessibilityLabel("Folder")
        picker.addItems(withTitles: agents.map(\.name))
        picker.selectItem(at: agents.firstIndex { $0.kind == agent } ?? 0)
        picker.setAccessibilityIdentifier("aere.remote.new.agent")
        picker.setAccessibilityLabel("Agent")
        [folder, picker].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var picked: String? { agents.indices.contains(picker.indexOfSelectedItem) ? agents[picker.indexOfSelectedItem].kind : nil }
}
