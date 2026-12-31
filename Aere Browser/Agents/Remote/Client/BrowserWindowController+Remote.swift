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
    /// The machines whose chats are all listed in this window's sidebar.
    fileprivate(set) var showsAllChats: Set<UUID> = []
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
        section.onOpenRemoteProject = { [weak self] machine, project in
            self?.leaveLibrary()
            self?.openRemoteProject(project, on: machine)
        }
        section.onMachine = { [weak self] machine in self?.machinePressed(machine) }
        section.onFold = { [weak self] machine in self?.foldMachine(machine, !MachineFolds.contains(machine)) }
        section.onShowMore = { [weak self] machine in
            guard let self else { return }
            self.remote.showsAllChats.formSymmetricDifference([machine])
            self.reloadSidebar()
        }
        section.machineMenu = { [weak self] machine in self?.machineItemMenu(machine)?.build() }
        section.remoteProjectMenu = { [weak self] machine, project in
            self?.remoteProjectItemMenu(project, on: machine).build()
        }
        section.onOpenRemoteChat = { [weak self] machine, chat in
            self?.leaveLibrary()
            self?.openRemote(.init(machine: machine, project: RemoteWire.noProject, thread: chat))
        }
        section.onMachinePlus = { [weak self] machine, button in
            self?.machinePlusMenu(machine).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        }
        section.onMachineTerminal = { [weak self] machine in self?.openMachineTerminal(machine) }
        section.onMachineScreen = { [weak self] machine in self?.openMachineScreen(machine) }
        remote.observer = NotificationCenter.default.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow else { return }
                if var open = self.remote.open, RemoteMachines.shared.machine(open.machine) == nil {
                    if let again = RemoteMachines.shared.successors[open.machine], RemoteMachines.shared.machine(again) != nil {
                        // It was set up again: the same project, over the new connection.
                        open.machine = again
                        self.remote.open = open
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
        guard isShowingAgentChat else {
            // (A design's tools are pressed there too.)
            guard let viewer = (selectedTab as? ArtifactTab)?.viewer, viewer.window === window, let tools = viewer.toolsPlace else { return [] }
            return [viewer.convert(tools, to: rootView)]
        }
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
        openRemote(.init(machine: machine, project: project, thread: thread))
    }

    func openRemote(_ shown: RemoteProjectView.Shown) {
        guard projectSide != nil, RemoteMachines.shared.machine(shown.machine) != nil else { return }
        commandBar.dismiss()
        if hasAgentPaneController { agentPaneController.forgetChatOnItsWay() }
        // First nothing is open, so that bringing the Agents side up doesn't bring the last one back.
        remote.open = nil
        if projectSide == .tabs || !isShowingAgentChat { setProjectSide(.agents) }
        if !isShowingAgentChat { showAgentChatTab() }
        remote.open = shown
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
        view.onOpenArtifactInTab = { [weak self] machine, project, artifact in
            self?.openAereAddress(ArtifactAddress.remoteURL(machine: machine, project: project, artifact: artifact))
        }
        view.onPresentSettings = { [weak self] card in self?.presentCard(card, .centered) }
        view.onNotice = { [weak self] text in self?.rootView.pageNotice.show(text, kind: .problem) }
        view.onCopied = { [weak self] text in self?.rootView.pageNotice.show(text, kind: .saved) }
        view.onLeave = { [weak self] in self?.leaveRemoteProject() }
        view.onHelp = { [weak self] help, machine in self?.helpMachine(machine, help) }
        view.onContinue = { [weak self] machine, chat, agent in
            self?.openRemote(.init(machine: machine, project: RemoteWire.noProject, thread: UUID(), isNew: true, goesOnFrom: chat, initialAgent: agent))
        }
        view.onThread = { [weak self] in
            guard let self, let shown = self.remote.view?.shown else { return }
            self.remote.open = shown
            // A new chat that started has its row lit.
            if shown.isPlain { self.reloadSidebar() }
        }
        remote.view = view
        return view
    }

    /// (Without making the page.)
    var remoteTerminalPanels: (drawer: TerminalPanel?, page: TerminalPanel?) { (remote.view?.terminal.panel, remote.view?.machinePanel) }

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

    /// Folds what is on a machine (`MachineFolds.thisMac`: this one) under its name, or shows it again.
    func foldMachine(_ id: UUID, _ folded: Bool) {
        guard MachineFolds.set(id, folded: folded) else { return }
        reloadSidebar()
        // The other windows.
        ProjectSpaces.changed()
    }

    /// What was pressed that isn't folding: what is wrong with it, or a name with nothing under it.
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
        var open: [ItemMenu.Action] = [.init("Try Again", "aere.menu.machine.connect", isEnabled: !isOn) { RemoteMachines.shared.link(id)?.connect() }]
        if case .trouble(let trouble)? = RemoteMachines.shared.link(id)?.state, let help = RemoteTroubleText(trouble, machine: machine).help, help != .tryAgain {
            open.insert(.init(help.title, "aere.menu.machine.help") { [weak self] in self?.helpMachine(id, help) }, at: 0)
        }
        func action(_ title: String, _ name: String, _ press: @escaping () -> Void) -> ItemMenu.Entry { .action(.init(title, "aere.menu.machine.\(name)", isEnabled: isOn, press)) }
        var own: [ItemMenu.Entry] = []
        if MachineAccess.isOffered(.screen, by: id) { own.append(action("Screen", "screen") { [weak self] in self?.openMachineScreen(id) }) }
        if MachineAccess.isOffered(.terminal, by: id) { own.append(action("Terminal", "terminal") { [weak self] in self?.openMachineTerminal(id) }) }
        if machine.isLinux != true { own.append(action("New Chat", "newChat") { [weak self] in self?.newRemoteChat(on: id) }) }
        own.append(action("New Project\u{2026}", "newProject") { [weak self] in self?.newProject(on: id) })
        own.append(.action(.init("Your Machines Settings\u{2026}", "aere.menu.machine.settings") { RemoteSettings.open() }))
        return ItemMenu(
            open: open,
            own: own,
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
            case .trouble(let trouble): RemoteTroubleText.short(trouble, machine: machine)
            case .off, nil: "not connected"
            }
            let projects = (link?.shownProjects ?? (machine.projects ?? []).map { RemoteProject(id: $0.id, name: $0.name, icon: $0.icon) }).map { project in
                ProjectSectionModel.ProjectRow(id: project.id, name: project.name, icon: RemoteIn.icon(project.icon), needsYou: link?.isOn == true ? project.needsYou : 0,
                                               isOpen: open?.machine == machine.id && open?.project == project.id)
            }
            // Those that wait for the person first, then those used last (it sends the ones open there before the others; without a
            // time, from an older Aere: just opened there).
            let chats = (link?.chatList ?? []).sorted { ($0.group == "needsYou" ? 1 : 0, $0.since ?? .distantFuture) > ($1.group == "needsYou" ? 1 : 0, $1.since ?? .distantFuture) }.map { chat in
                ProjectSectionModel.MachineChat(id: chat.id, title: chat.title, agent: chat.agent, at: chat.since, needsYou: link?.isOn == true && chat.group == "needsYou",
                                                isOpen: open?.machine == machine.id && open?.isPlain == true && open?.thread == chat.id)
            }
            return .init(id: machine.id, name: machine.name, isOn: link?.isOn ?? false, status: status, kind: machine.shownKind, projects: projects, chats: chats,
                         hasPlus: link?.isOn == true, hasTerminal: link?.isOn == true && MachineAccess.isOffered(.terminal, by: machine.id),
                         hasScreen: link?.isOn == true && MachineAccess.isOffered(.screen, by: machine.id),
                         isOpen: open?.machine == machine.id && open?.isMachine == true, isFolded: MachineFolds.contains(machine.id), showsAll: remote.showsAllChats.contains(machine.id))
        }
    }

    // MARK: What is made, renamed and removed there from here

    /// An Aere there from before that says no agents: then only opening is left.
    func remoteProjectItemMenu(_ project: UUID, on machine: UUID) -> ItemMenu {
        var menu = ItemMenu(open: [.init("Open Project", "aere.menu.remote.open") { [weak self] in self?.openRemoteProject(project, on: machine) }])
        guard let link = RemoteMachines.shared.link(machine), link.agents != nil else { return menu }
        menu.rename = .init("Rename\u{2026}", "aere.menu.remote.rename", isEnabled: link.isOn) { [weak self] in self?.renameRemoteProject(project, on: machine) }
        menu.delete = [.init("Remove Project\u{2026}", "aere.menu.remote.remove", isEnabled: link.isOn) { [weak self] in self?.removeRemoteProject(project, on: machine) }]
        return menu
    }

    /// Makes what the New project sheet says on its machine and opens it. `done`: what that machine said against it.
    func makeRemoteProject(_ result: ProjectSheetResult, done: @escaping (String?) -> Void) {
        guard let id = result.machine, let link = RemoteMachines.shared.link(id) else { return done("That machine isn\u{2019}t in your list any more.") }
        let before = Set(link.shownProjects.map(\.id)), name = result.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // One it has. Its own choice otherwise.
        let agent = link.agents?.first { $0.kind == result.coordinator?.rawValue }?.kind
        link.press({ .project(id: $0, .add(folder: result.remoteFolder ?? "", name: name, agent: agent, icon: RemoteOut.icon(result.icon))) }, done: { [weak self] problem in
            done(problem)
            guard problem == nil, let self, !self.isClosingWindow else { return }
            // Its list with the new one in it comes right after.
            Task { @MainActor [weak self] in
                for _ in 0..<50 {
                    guard let self, !self.isClosingWindow else { return }
                    let new = link.shownProjects.filter { !before.contains($0.id) }
                    if let made = new.first(where: { $0.name == name }) ?? new.first {
                        MachineFolds.unfold(id)
                        return self.openRemoteProject(made.id, on: id)
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        })
    }

    /// A chat outside projects there. It starts with its first message.
    func newRemoteChat(on id: UUID) {
        guard let machine = RemoteMachines.shared.machine(id) else { return }
        if let problem = RemotePlaces.place(machine).problem {
            RemotePlaces.lookForAgents(on: id)
            return rootView.pageNotice.show(problem, kind: .problem)
        }
        MachineFolds.unfold(id)
        openRemote(.init(machine: id, project: RemoteWire.noProject, thread: UUID(), isNew: true))
    }

    /// What the + of a machine's heading offers.
    func machinePlusMenu(_ id: UUID) -> NSMenu {
        let menu = NSMenu()
        // A chat of a Linux machine belongs to a project.
        if RemoteMachines.shared.machine(id)?.isLinux != true {
            menu.addAction("New Chat", "aere.menu.machine.newChat") { [weak self] in self?.newRemoteChat(on: id) }
        }
        menu.addAction("New Project\u{2026}", "aere.menu.machine.newProject") { [weak self] in self?.newProject(on: id) }
        return menu
    }

    private func renameRemoteProject(_ project: UUID, on id: UUID) {
        guard let window, let link = RemoteMachines.shared.link(id), let name = link.project(project)?.name else { return }
        RemoteSettings.askName("Rename \(name)", note: "It is called that on \(link.name) and on every device that opens it.", name: name, in: window) { [weak self] name in
            self?.changeRemoteProject(.rename(project: project, name: name), on: link)
        }
    }

    private func removeRemoteProject(_ project: UUID, on id: UUID) {
        guard let link = RemoteMachines.shared.link(id), let known = link.project(project) else { return }
        let section = rootView.sidebar.projectSection
        // Words from that Mac (`AgentPaneController.folderLine`).
        let stays = known.folderLine.hasPrefix("No folder") ? "" : " The folder, its branches and copies with unsaved work stay."
        ItemDeleteConfirm.ask("Remove \(known.name)? Its chats go from \(link.name).\(stays)",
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
