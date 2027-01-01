//
//  RemoteProjectView.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) A project that lives on another Mac, as a page of this window: its header with
//  "On Mac mini", its coordinator's chat, and its threads beside it; a thread opens in the list's place. While that Mac can't
//  be reached everything stays readable under a line that says how old it is.
//
//  (2026-12-23) Also a chat there outside projects, alone on the page (`Shown.isPlain`), and a new one: its folder is picked beside its
//  name, its agent in its box, and it starts there with the first message.
//
//  (Screen and terminal, 2026-12-29) Terminals there under a project's or a chat's page, and that Mac's own page (`Shown.isMachine`) with all
//  of its terminals.
//
//    `aere.remote.page`, `.folder` (a new chat's), `.machine` ("On Mac mini"), `.needsYou`, `.threads` (narrow windows), `.threadList`,
//    `.row.<n>`, `.back`, `.banner`, `.banner.help`, `.terminal`
//

import AereAgentKit
import AppKit
import Foundation

final class RemoteProjectView: FlippedDrawnView {
    struct Shown: Equatable {
        var machine: UUID
        var project: UUID
        /// The thread open in the list's place.
        var thread: UUID?
        /// `thread` is a chat that starts with its first message.
        var isNew = false
        /// That machine itself: its screen, or its terminals.
        var isMachine = false
        var showsScreen = false
        /// A chat outside projects: `thread` is all there is.
        var isPlain: Bool { project == RemoteWire.noProject && !isMachine }
        /// A new plain chat continuing from another chat with another agent.
        var goesOnFrom: UUID?
        var initialAgent: RemoteAgent?
    }

    enum PanelTab: Equatable { case threads, context }

    private(set) var shown: Shown?
    private var selectionGeneration = 0
    private weak var openSettingsCard: RemoteProjectSettingsCard?
    private func invalidateOpenSettingsCardIfNeeded() {
        guard let card = openSettingsCard else { return }
        if !card.matches(machine: shown?.machine, project: shown?.project, link: link) {
            selectionGeneration += 1
            card.invalidate()
            openSettingsCard = nil
        }
    }
    private(set) var panelTab: PanelTab = .threads
    let coordinator = RemoteChatView(isThread: false)
    let thread = RemoteChatView(isThread: true)
    let list = RemoteThreadList(frame: .zero)
    let contextView = RemoteContextView(frame: .zero)
    let artifactViewer = ArtifactViewerView(place: .besideChat)
    private(set) var isArtifactOpen = false
    let newThreadCard = ProjectNewThreadCard(frame: .zero)
    let banner = RemoteBannerView(frame: .zero)
    private let stamp = ProjectIconView(frame: .zero)
    let nameButton = ProjectHeaderTitleButton(identifier: "aere.remote.page.nameButton", label: "Project menu")
    private let nameLabel = NSTextField(labelWithString: "")
    let machineChip = RemoteMachineChip()
    let needsYouPill = ProjectNeedsYouPill(frame: .zero)
    let usageButton = AgentInkwellButton(identifier: "aere.remote.page.usage")
    let threadUsageButton = AgentInkwellButton(identifier: "aere.remote.page.threadUsage")
    let panelShowButton = ProjectPanelToggleButton(identifier: "aere.remote.page.panelShow")
    let threadsTab = ProjectPanelTabButton(title: "Threads", identifier: "aere.remote.page.tab.threads")
    let contextTab = ProjectPanelTabButton(title: "Context", identifier: "aere.remote.page.tab.context")
    let newThreadButton = ScribbleIconButton(glyph: .plus, identifier: "aere.remote.page.newThread", label: "New thread")
    let expandButton = ScribbleIconButton(glyph: .expand, identifier: "aere.remote.page.expand", label: "Fill the page")
    let panelButton = ProjectPanelToggleButton(identifier: "aere.remote.page.panel")
    let threadMenuButton = ScribbleIconButton(glyph: .more, identifier: "aere.remote.page.threadMenu", label: "Thread menu")
    let threadTasksPill = ProjectThreadTasksPill(frame: .zero)
    private let threadPinBadge = NSImageView()
    private var threadTasksPopover: NSPopover?
    private var threadTasksPopoverView: ProjectThreadTasksPopoverView?
    /// The Macs the chat's agent works on from there, and the thread's.
    let worksChip = AgentMachineChip(identifier: "aere.remote.page.works"), threadWorksChip = AgentMachineChip(identifier: "aere.remote.page.threadWorks")
    var machineLabel: NSTextField { machineChip.label }
    private let chatLogo = AgentBrandLogoView(logo: nil, size: 20)
    /// A new chat's folder there.
    let folderButton = ScribbleMenuButton.flat(identifier: "aere.remote.page.folder", title: "No Folder")
    private var looker: RemoteFolderLooker?
    private let threadLabel = NSTextField(labelWithString: "")
    private let threadLogo = AgentBrandLogoView(logo: nil, size: 18)
    let backButton = ScribbleIconButton(glyph: .back, identifier: "aere.remote.back", label: "Back to the threads")
    private(set) var threadsButton: ScribbleNSButton!
    let terminalButton = ScribbleIconButton(glyph: .terminal, identifier: "aere.remote.page.terminal", label: "Terminal")
    let terminal = TerminalDrawer(frame: .zero)
    /// All of a machine's terminals, on its own page.
    private(set) var machinePanel: TerminalPanel?
    /// Its screen, there too.
    private(set) var screenPanel: ScreenPanel?
    let screenTab = ProjectPanelTabButton(title: "Screen", identifier: "aere.remote.page.tab.screen")
    let terminalTab = ProjectPanelTabButton(title: "Terminal", identifier: "aere.remote.page.tab.terminal")
    let zoomButton = ScribbleIconButton(glyph: .magnifier, identifier: "aere.screen.zoom", label: "Zoom")
    let displaysButton = ScribbleIconButton(glyph: .displays, identifier: "aere.screen.displays", label: "Other Display")
    let controlButton = ScribbleIconButton(glyph: .hand, identifier: "aere.screen.control", label: "Control")
    let fullButton = ScribbleIconButton(glyph: .expand, identifier: "aere.screen.full", label: "Full Screen")
    private let machineIcon = RemoteMachineIconView(.mac, width: 26)
    /// A narrow window shows the chat or the panel, not both.
    private var showsPanelInNarrow = false
    private var offersTerminal = false
    private(set) var isPanelShown = true
    private(set) var isPanelExpanded = false
    private var showsNewThread = false
    private var remoteObservers: [NSObjectProtocol] = []
    var onOpenLink: ((URL) -> Void)?
    var onNotice: ((String) -> Void)?
    /// Something was copied: good news, unlike `onNotice`.
    var onCopied: ((String) -> Void)?
    var onHelp: ((RemoteTroubleText.Help, UUID) -> Void)?
    /// Another thread is open, or none.
    var onThread: (() -> Void)?
    /// Plain chat wants to continue in a new chat with another agent.
    var onContinue: ((UUID, UUID, RemoteAgent) -> Void)?
    /// The page has nothing to show and goes.
    var onLeave: (() -> Void)?
    /// Opens a remote artifact in its own tab (`machine`, `project`, `artifact`).
    var onOpenArtifactInTab: ((UUID, UUID, UUID) -> Void)?
    /// Presents `RemoteProjectSettingsCard` in the host window's overlay.
    var onPresentSettings: ((OverlayCardView) -> Void)?

    static let headerHeight: CGFloat = ProjectPageHeaderView.height
    static let panelWidth: CGFloat = ProjectThreadsPanel.snugWidth
    static let narrow: CGFloat = 760

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.remote.page", label: "Project on another Mac")
        nameButton.titleFont = AereTheme.nsTitleFont(size: 17, weight: .semibold)
        nameButton.underlined = true
        nameButton.onPress = { [weak self] in self?.projectMenuPressed() }
        ScribbleLabels.identify(nameButton.label, "aere.remote.page.name")
        nameLabel.font = AereTheme.nsTitleFont(size: 17, weight: .semibold)
        nameLabel.textColor = AereTheme.Swatch.ink.nsColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        ScribbleLabels.identify(nameLabel, "aere.remote.page.plainName")
        folderButton.usePopUpLook()
        folderButton.menuProvider = { [weak self] in self?.folderMenu() ?? NSMenu() }
        coordinator.onStarted = { [weak self] chat in
            guard let self, var next = self.shown, next.isNew, next.thread == chat else { return }
            next.isNew = false
            self.shown = next
            self.refresh()
            self.onThread?()
        }
        threadLabel.font = AereTheme.nsBodyFont(size: 14, weight: .semibold)
        threadLabel.textColor = AereTheme.Swatch.ink.nsColor
        threadLabel.lineBreakMode = .byTruncatingTail
        ScribbleLabels.identify(threadLabel, "aere.remote.page.threadTitle")
        backButton.target = self
        backButton.action = #selector(backPressed)
        backButton.toolTip = "Back to the threads (Esc)"
        threadsButton = ScribbleNSButton.flat("Threads", identifier: "aere.remote.page.threads", target: self, action: #selector(threadsPressed))
        threadsTab.onPress = { [weak self] in self?.selectPanelTab(.threads) }
        contextTab.onPress = { [weak self] in self?.selectPanelTab(.context) }
        newThreadButton.toolTip = "New thread"
        newThreadButton.target = self
        newThreadButton.action = #selector(newThreadPressed)
        expandButton.toolTip = "Fill the page"
        expandButton.target = self
        expandButton.action = #selector(expandPressed)
        panelButton.isOn = true
        panelButton.target = self
        panelButton.action = #selector(panelTogglePressed)
        panelShowButton.isOn = false
        panelShowButton.target = self
        panelShowButton.action = #selector(panelTogglePressed)
        threadMenuButton.toolTip = "Thread menu"
        threadMenuButton.target = self
        threadMenuButton.action = #selector(threadMenuPressed)
        usageButton.onPress = { [weak self] view in self?.coordinator.toggleUsageMenu(from: view) }
        threadUsageButton.onPress = { [weak self] view in self?.thread.toggleUsageMenu(from: view) }
        threadPinBadge.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
        threadPinBadge.contentTintColor = AereTheme.Swatch.accent.nsColor
        threadPinBadge.imageScaling = .scaleProportionallyDown
        threadPinBadge.isHidden = true
        threadTasksPill.onPress = { [weak self] _ in self?.toggleRemoteTasksPopover() }
        threadTasksPill.onSizeChanged = { [weak self] in self?.needsLayout = true }
        newThreadCard.isHidden = true
        newThreadCard.onCancel = { [weak self] in self?.showsNewThread = false; self?.needsLayout = true }
        newThreadCard.onStart = { [weak self] kind, task in self?.startRemoteThread(kind, task: task) }
        contextView.onOpenArtifact = { [weak self] item in self?.openArtifact(item.id, title: item.title) }
        contextView.onOpenSettings = { [weak self] section, writes in self?.presentProjectSettings(section: section, writes: writes) }
        contextView.onNotice = { [weak self] text in self?.onNotice?(text) }
        contextView.onSaved = { [weak self] text in self?.onCopied?(text) }
        needsYouPill.onPress = { [weak self] in self?.needsYouPressed() }
        list.onOpen = { [weak self] id in self?.openThread(id) }
        list.onChip = { [weak self] chip in self?.chipPressed(chip) }
        list.onOpenArtifact = { [weak self] item in self?.openArtifact(item.id, title: item.title) }
        list.onOpenArtifactInTab = { [weak self] item in
            guard let self, let shown = self.shown else { return }
            let place = shown.isPlain ? (shown.thread ?? RemoteWire.noProject) : shown.project
            self.onOpenArtifactInTab?(shown.machine, place, item.id)
        }
        list.onNewThread = { [weak self] in self?.newThreadPressed() }
        list.rowMenu = { [weak self] thread in self?.threadMenu(for: thread) }
        artifactViewer.isHidden = true
        artifactViewer.topBarHeight = Self.headerHeight
        artifactViewer.onClose = { [weak self] in self?.closeArtifactViewer() }
        artifactViewer.onOpenInTab = { [weak self] id in
            guard let self, let shown = self.shown else { return }
            let place = shown.isPlain ? (shown.thread ?? RemoteWire.noProject) : shown.project
            self.onOpenArtifactInTab?(shown.machine, place, id)
        }
        artifactViewer.onRemoteOpenLink = { [weak self] url in self?.onOpenLink?(url) }
        artifactViewer.onRemoteNotice = { [weak self] text, kind in
            if kind == .saved { self?.onCopied?(text) } else { self?.onNotice?(text) }
        }
        artifactViewer.onRemoteDeleted = { [weak self] in self?.closeArtifactViewer() }
        for chat in [coordinator, thread] {
            chat.onOpenThread = { [weak self] id in self?.openThread(id) }
            let works = chat === thread ? threadWorksChip : worksChip
            chat.onMachines = { [weak chat, weak works] machines in works?.show(machines) { chat?.stopWork(on: $0) } }
            let ring = chat === thread ? threadUsageButton : usageButton
            chat.onUsageChanged = { [weak self, weak ring] usage, limits in
                ring?.show(remote: usage, limits: limits)
                self?.needsLayout = true
            }
            if chat === thread {
                chat.onTasksChanged = { [weak self] tasks in
                    guard let self else { return }
                    self.threadTasksPill.update(tasks: tasks)
                    if tasks.isEmpty {
                        self.closeRemoteTasksPopover()
                    } else if let view = self.threadTasksPopoverView, let popover = self.threadTasksPopover, popover.isShown {
                        view.update(tasks: tasks, threadTitle: self.threadLabel.stringValue)
                        popover.contentSize = view.frame.size
                    }
                    self.needsLayout = true
                }
            }
            chat.onOpenArtifact = { [weak self] id, title in self?.openArtifact(id, title: title) }
            chat.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
            chat.onNotice = { [weak self] text in self?.onNotice?(text) }
        }
        coordinator.onContinue = { [weak self] chat, agent in
            guard let self, let machine = self.shown?.machine else { return }
            self.onContinue?(machine, chat, agent)
        }
        remoteObservers.append(NotificationCenter.default.addObserver(forName: RemoteMachineLink.artifactsDidChange, object: nil, queue: .main) { [weak self] note in
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let link = self.link, sender == ObjectIdentifier(link), let project = self.shown?.project else { return }
                self.list.showArtifacts(link.artifacts[project] ?? [])
            }
        })
        terminalButton.toolTip = "Terminal"
        terminalButton.target = self
        terminalButton.action = #selector(terminalPressed)
        screenTab.onPress = { [weak self] in self?.showPart(screen: true) }
        terminalTab.onPress = { [weak self] in self?.showPart(screen: false) }
        for (button, action) in [(zoomButton, #selector(zoomPressed)), (displaysButton, #selector(displaysPressed)), (controlButton, #selector(controlPressed)), (fullButton, #selector(fullPressed))] {
            button.toolTip = button.accessibilityLabel()
            button.target = self
            button.action = action
        }
        terminal.onHeight = { [weak self] in self?.needsLayout = true }
        terminal.onLeave = { [weak self] in self?.focus() }
        terminal.onLink = { [weak self] url in self?.onOpenLink?(url) }
        terminal.onNotice = { [weak self] text in self?.onNotice?(text) }
        banner.onHelp = { [weak self] help in
            guard let self, let machine = self.shown?.machine else { return }
            self.onHelp?(help, machine)
        }
        followThisMac()
        [coordinator, list, contextView, newThreadCard, thread, banner, stamp, chatLogo, nameButton, nameLabel, machineChip, needsYouPill, usageButton, worksChip, panelShowButton, threadWorksChip, threadUsageButton, threadTasksPill, threadMenuButton, threadsTab, contextTab, newThreadButton, expandButton, panelButton, machineIcon, folderButton, threadsButton, terminalButton, screenTab, terminalTab, zoomButton, displaysButton, controlButton, fullButton, backButton, threadLogo, threadPinBadge, threadLabel, terminal, artifactViewer].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: What it shows

    func show(_ new: Shown?) {
        let changedTarget = new?.machine != shown?.machine
            || new?.project != shown?.project
            || new?.isPlain != shown?.isPlain
            || new?.isMachine != shown?.isMachine
        if changedTarget {
            selectionGeneration += 1
            openSettingsCard?.invalidate()
            openSettingsCard = nil
            showsPanelInNarrow = false
            isPanelExpanded = false
            expandButton.glyph = .expand
            expandButton.toolTip = "Fill the page"
            expandButton.setAccessibilityLabel("Fill the page")
            panelTab = .threads
            showsNewThread = false
            closeArtifactViewer()
        }
        if new?.isNew == true, new?.thread != shown?.thread, let machine = new?.machine {
            coordinator.folder = nil
            let looker = RemoteFolderLooker(machine: machine)
            looker.look(nil)
            self.looker = looker
        } else if new?.isNew != true {
            looker = nil
        }
        shown = new
        refresh()
        if new?.isNew == true, let initial = new?.initialAgent { coordinator.pick(agent: initial) }
    }

    private var link: RemoteMachineLink? { shown.flatMap { RemoteMachines.shared.link($0.machine) } }

    func refresh() {
        invalidateOpenSettingsCardIfNeeded()
        guard let shown else {
            coordinator.show(nil, link: nil)
            thread.show(nil, link: nil)
            terminal.forget()
            dropMachine()
            return
        }
        let link = link, machine = RemoteMachines.shared.machine(shown.machine)
        let name = machine?.name ?? "that Mac"
        machineChip.show(machine?.shownKind ?? .mac, "On \(name)")
        refreshTerminal(shown)
        guard !shown.isMachine else { return refreshMachine(name: name, machine: machine) }
        dropMachine()
        guard !shown.isPlain else { return refreshPlain(shown, link: link, name: name, machine: machine) }
        chatLogo.logo = nil
        let project = link?.project(shown.project)
        let icon = RemoteIn.icon(project?.icon)
        stamp.icon = icon
        let tint: ProjectStampColor? = if case .stamp(_, let color) = icon { color } else { nil }
        coordinator.tint = tint
        thread.tint = tint
        nameButton.title = project?.name ?? "This project isn\u{2019}t there any more"
        nameLabel.stringValue = nameButton.title
        machineChip.toolTip = "This project\u{2019}s agents and files are on \(name)."
        setAccessibilityLabel("\(nameButton.title), on \(name)")
        coordinator.show(project == nil ? nil : .init(machine: shown.machine, project: shown.project, chat: project?.coordinator?.id, isCoordinator: true), link: link)
        let open = shown.thread.flatMap { id in project?.threads.first { $0.id == id } }
        thread.show(shown.thread.map { .init(machine: shown.machine, project: shown.project, chat: $0, isCoordinator: false) }, link: link)
        let previousThread = threadLabel.stringValue
        threadLabel.stringValue = open?.title ?? (shown.thread == nil ? "Threads" : "Thread")
        threadLogo.logo = open.flatMap { AgentBrandLogo.forAgent($0.agent) }
        threadPinBadge.isHidden = open?.isPinned != true
        let activeTasks = open == nil ? [] : thread.tasks
        threadTasksPill.update(tasks: activeTasks)
        if activeTasks.isEmpty {
            closeRemoteTasksPopover()
        } else if let view = threadTasksPopoverView, let popover = threadTasksPopover, popover.isShown, previousThread != threadLabel.stringValue {
            view.update(tasks: activeTasks, threadTitle: threadLabel.stringValue)
            popover.contentSize = view.frame.size
        }
        threadsTab.isSelected = panelTab == .threads
        contextTab.isSelected = panelTab == .context
        list.canStartThread = link?.isOn == true
        list.show(project?.threads ?? [])
        list.bindArtifacts(store: link.map(RemoteArtifactStore.store(for:)), project: shown.project)
        list.showArtifacts(link?.artifacts[shown.project] ?? [])
        contextView.show(machine: shown.machine, project: shown.project, link: link)
        let waiting = project?.threads.filter { $0.group == "needsYou" }.count ?? 0
        needsYouPill.count = waiting
        threadsButton.title = waiting > 0 ? "Threads \u{00B7} \(waiting) need you" : "Threads"
        banner.show(link: link, name: name, machine: machine)
        needsLayout = true
        needsDisplay = true
    }

    // MARK: Panel tabs, new thread, artifacts & menus

    private func selectPanelTab(_ tab: PanelTab) {
        panelTab = tab
        if tab == .context {
            showsNewThread = false
            contextView.reload()
        }
        threadsTab.isSelected = panelTab == .threads
        contextTab.isSelected = panelTab == .context
        needsLayout = true
        needsDisplay = true
    }

    @objc private func newThreadPressed() {
        guard let link, link.isOn else { return }
        if panelTab != .threads { selectPanelTab(.threads) }
        showsNewThread.toggle()
        if showsNewThread {
            let kinds = (link.agents ?? []).compactMap { AgentPaneAgentKind(rawValue: $0.kind) }
            let preferred = shown.flatMap { link.project($0.project)?.threadAgent }.flatMap(AgentPaneAgentKind.init(rawValue:)) ?? kinds.first
            newThreadCard.prepare(agents: kinds, chosen: preferred)
            window?.makeFirstResponder(newThreadCard.taskField)
        }
        needsLayout = true
    }

    private func startRemoteThread(_ kind: AgentPaneAgentKind, task: String) {
        guard let shown, let link else { return }
        showsNewThread = false
        needsLayout = true
        let key = UUID()
        link.press({ .newChat(id: $0, chat: key, folder: nil, agent: kind.rawValue, text: task, setup: nil, files: nil, project: shown.project) }) { [weak self] problem in
            if let problem { self?.onNotice?(problem); return }
            Task { @MainActor [weak self] in
                for _ in 0..<50 {
                    guard let self, self.shown?.project == shown.project else { return }
                    if link.project(shown.project)?.threads.contains(where: { $0.id == key }) == true {
                        self.openThread(key)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    private func openArtifact(_ id: UUID, title: String?) {
        guard let link, let shown else { return }
        let place = shown.isPlain ? (shown.thread ?? RemoteWire.noProject) : shown.project
        let store = RemoteArtifactStore.store(for: link)
        isArtifactOpen = true
        artifactViewer.isHidden = false
        artifactViewer.showRemote(id, in: place, store: store)
        needsLayout = true
        needsDisplay = true
    }

    func closeArtifactViewer() {
        guard isArtifactOpen else { return }
        isArtifactOpen = false
        artifactViewer.isHidden = true
        artifactViewer.surface.close()
        needsLayout = true
        needsDisplay = true
    }

    @objc private func expandPressed() {
        isPanelExpanded.toggle()
        expandButton.glyph = isPanelExpanded ? .collapse : .expand
        let label = isPanelExpanded ? "Show beside the coordinator" : "Fill the page"
        expandButton.toolTip = label
        expandButton.setAccessibilityLabel(label)
        needsLayout = true
        needsDisplay = true
    }

    @objc private func panelTogglePressed() {
        if isNarrow {
            showsPanelInNarrow.toggle()
        } else {
            isPanelShown.toggle()
            if !isPanelShown { isPanelExpanded = false; expandButton.glyph = .expand }
        }
        panelButton.isOn = isNarrow ? showsPanelInNarrow : isPanelShown
        needsLayout = true
        needsDisplay = true
    }

    func presentProjectSettings(section: ProjectSettingsCard.Section = .general, writes: Bool = false) {
        guard let shown, !isAlone, let link else { return }
        guard link.capabilities.contains(.macSharesAll) else {
            onNotice?("Update Aere on \(link.name) to view and edit project settings.")
            return
        }
        openSettingsCard?.invalidate()
        let expectedGen = selectionGeneration
        let targetMachine = shown.machine
        let targetProject = shown.project
        let targetLinkID = ObjectIdentifier(link)
        let card = RemoteProjectSettingsCard(project: targetProject, link: link, section: section, writes: writes)
        card.isParentCurrent = { [weak self] in
            guard let self else { return false }
            return self.selectionGeneration == expectedGen
                && self.shown?.machine == targetMachine
                && self.shown?.project == targetProject
                && self.link.map(ObjectIdentifier.init) == targetLinkID
        }
        card.onNotice = { [weak self] text in
            guard let self, self.selectionGeneration == expectedGen else { return }
            self.onNotice?(text)
        }
        card.onSaved = { [weak self] text in
            guard let self, self.selectionGeneration == expectedGen else { return }
            self.onCopied?(text)
        }
        openSettingsCard = card
        onPresentSettings?(card)
    }

    @objc private func needsYouPressed() {
        isPanelShown = true
        showsPanelInNarrow = true
        if panelTab != .threads { selectPanelTab(.threads) }
        if let shown, let firstWaiting = link?.project(shown.project)?.threads.first(where: { $0.group == "needsYou" }) {
            openThread(firstWaiting.id)
        } else {
            needsLayout = true
            needsDisplay = true
        }
    }

    @objc private func projectMenuPressed() {
        guard let shown, let link, let project = link.project(shown.project) else { return }
        let targetMachine = shown.machine
        let targetProject = project.id
        let targetLinkID = ObjectIdentifier(link)
        let targetGen = selectionGeneration
        func isCurrent() -> Bool {
            self.selectionGeneration == targetGen
                && self.shown?.machine == targetMachine
                && self.shown?.project == targetProject
                && self.link.map(ObjectIdentifier.init) == targetLinkID
        }
        func runProjectPress(_ make: @escaping (String) -> RemoteRequest, success: String? = nil) {
            guard isCurrent(), link.isOn else { return }
            link.press(make) { [weak self] problem in
                guard let self, isCurrent() else { return }
                if let problem { self.onNotice?(problem) } else if let success { self.onCopied?(success) }
            }
        }
        let isOnline = link.isOn
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Project Settings\u{2026}", "aere.menu.remote.page.settings") { [weak self] in
            guard let self, isCurrent() else { return }
            self.presentProjectSettings(section: .general, writes: false)
        }
        let muted = project.isMuted == true
        let muteItem = menu.addAction(muted ? "Unmute Notifications" : "Mute Notifications", "aere.menu.remote.page.mute") {
            runProjectPress({ .project(id: $0, .mute(project: targetProject, !muted)) })
        }
        muteItem.isEnabled = isOnline
        let renameItem = menu.addAction("Rename\u{2026}", "aere.menu.remote.page.rename") { [weak self] in
            guard let self, isCurrent(), let window = self.window else { return }
            RemoteSettings.askName("Rename \(project.name)", note: "On \(link.name).", name: project.name, in: window) { newName in
                runProjectPress({ .project(id: $0, .rename(project: targetProject, name: newName)) })
            }
        }
        renameItem.isEnabled = isOnline
        menu.addItem(.separator())
        let archiveItem = menu.addAction("Archive", "aere.menu.remote.page.archive") {
            runProjectPress({ .project(id: $0, .archive(project: targetProject)) }, success: "Archived on \(link.name)")
        }
        archiveItem.isEnabled = isOnline
        let removeItem = menu.addAction("Remove Project\u{2026}", "aere.menu.remote.page.remove") { [weak self] in
            guard let self, isCurrent() else { return }
            ItemDeleteConfirm.ask("Remove \(project.name)? Its chats go from \(link.name).", identifier: "aere.remote.page.removeConfirm", deleteTitle: "Remove", at: self.nameButton) {
                runProjectPress({ .project(id: $0, .remove(project: targetProject)) })
            }
        }
        removeItem.isEnabled = isOnline
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: nameButton.bounds.maxY + 4), in: nameButton)
    }

    @objc private func threadMenuPressed() {
        guard let shown, let threadID = shown.thread, let item = link?.project(shown.project)?.threads.first(where: { $0.id == threadID }),
              let menu = threadHeaderMenu(for: item) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: threadMenuButton.bounds.maxY + 4), in: threadMenuButton)
    }

    /// Focused `a10` v3 remote thread header overflow menu:
    /// strictly title header, Tasks (when tasks exist), Pin/Unpin (when host advertises `takesPins`), Copy ID,
    /// Rename thread, and Resolve/Reopen thread. Row-only actions (`Open`, `Bring In…`, `Delete Thread…`) stay on `threadMenu(for:)`.
    func threadHeaderMenu(for item: RemoteThread) -> NSMenu? {
        guard let link, link.isOn else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let header = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.identifier = NSUserInterfaceItemIdentifier("aere.thread.menu.header")
        menu.addItem(header)
        if !threadTasksPill.tasks.isEmpty {
            let progress = AgentTaskItem.progress(in: threadTasksPill.tasks)
            menu.addAction("Tasks · \(progress.menuSubtitle)", "aere.thread.menu.tasks") { [weak self] in
                self?.toggleRemoteTasksPopover()
            }
        }
        menu.addItem(.separator())
        if link.capabilities.contains(.takesPins) {
            let isPinned = item.isPinned == true
            menu.addAction(isPinned ? "Unpin" : "Pin", "aere.menu.remote.thread.pin") { [weak self] in
                link.press({ .edit(id: $0, chat: item.id, .pin(!isPinned)) }) { problem in if let problem { self?.onNotice?(problem) } }
            }
        }
        if let label = item.label, !label.isEmpty {
            menu.addAction("Copy ID", "aere.menu.remote.thread.copyID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(label, forType: .string)
            }
        }
        menu.addAction("Rename thread", "aere.menu.remote.thread.rename") { [weak self] in
            guard let self, let window = self.window else { return }
            RemoteSettings.askName("Rename Thread", note: "It is called that on \(link.name).", name: item.title, in: window) { newName in
                link.press({ .edit(id: $0, chat: item.id, .rename(newName)) }) { problem in
                    if let problem { self.onNotice?(problem) }
                }
            }
        }
        menu.addItem(.separator())
        if item.group == "resolved" {
            menu.addAction("Reopen thread", "aere.menu.remote.thread.reopen") { [weak self] in
                link.press({ .edit(id: $0, chat: item.id, .reopen) }) { problem in if let problem { self?.onNotice?(problem) } }
            }
        } else {
            menu.addAction("Resolve thread", "aere.menu.remote.thread.resolve") { [weak self] in
                link.press({ .edit(id: $0, chat: item.id, .resolve) }) { problem in if let problem { self?.onNotice?(problem) } }
            }
        }
        return menu
    }

    private func threadMenu(for item: RemoteThread) -> NSMenu? {
        guard let link, link.isOn else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Open", "aere.menu.remote.thread.open") { [weak self] in self?.openThread(item.id) }
        if link.capabilities.contains(.takesPins) {
            let isPinned = item.isPinned == true
            menu.addAction(isPinned ? "Unpin" : "Pin", "aere.menu.remote.thread.pin") { [weak self] in
                link.press({ .edit(id: $0, chat: item.id, .pin(!isPinned)) }) { problem in if let problem { self?.onNotice?(problem) } }
            }
        }
        if let label = item.label, !label.isEmpty {
            menu.addAction("Copy ID", "aere.menu.remote.thread.copyID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(label, forType: .string)
            }
        }
        menu.addAction("Rename\u{2026}", "aere.menu.remote.thread.rename") { [weak self] in
            guard let self, let window = self.window else { return }
            RemoteSettings.askName("Rename Thread", note: "It is called that on \(link.name).", name: item.title, in: window) { newName in
                link.press({ .edit(id: $0, chat: item.id, .rename(newName)) }) { problem in
                    if let problem { self.onNotice?(problem) }
                }
            }
        }
        if item.group == "resolved" {
            menu.addAction("Reopen", "aere.menu.remote.thread.reopen") { [weak self] in
                link.press({ .edit(id: $0, chat: item.id, .reopen) }) { problem in if let problem { self?.onNotice?(problem) } }
            }
        } else {
            menu.addAction("Resolve", "aere.menu.remote.thread.resolve") { [weak self] in
                link.press({ .edit(id: $0, chat: item.id, .resolve) }) { problem in if let problem { self?.onNotice?(problem) } }
            }
        }
        if let merge = item.merge {
            menu.addAction("Bring In to \(merge.into)\u{2026}", "aere.menu.remote.thread.bringIn") { [weak self] in
                guard let self, let window = self.window else { return }
                let alert = NSAlert()
                alert.messageText = "Bring in \u{201C}\(item.title)\u{201D} to \(merge.into)?"
                alert.informativeText = merge.asks ?? "\(merge.commits) commit\(merge.commits == 1 ? "" : "s") on \(link.name)."
                alert.addButton(withTitle: "Bring In")
                alert.addButton(withTitle: "Cancel")
                alert.beginSheetModal(for: window) { response in
                    guard response == .alertFirstButtonReturn else { return }
                    MainActor.assumeIsolated {
                        link.press({ .edit(id: $0, chat: item.id, .bringIn(into: merge.into, commit: merge.commit)) }) { problem in
                            if let problem { self.onNotice?(problem) } else { self.onCopied?("Brought in to \(merge.into)") }
                        }
                    }
                }
            }
        }
        menu.addItem(.separator())
        menu.addAction("Delete Thread\u{2026}", "aere.menu.remote.thread.delete") { [weak self] in
            guard let self, let window = self.window else { return }
            let alert = NSAlert()
            alert.messageText = "Delete \u{201C}\(item.title)\u{201D}?"
            alert.informativeText = "It is removed from \(link.name). Uncommitted work in its copy stays."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            alert.beginSheetModal(for: window) { response in
                guard response == .alertFirstButtonReturn else { return }
                MainActor.assumeIsolated {
                    link.press({ .edit(id: $0, chat: item.id, .delete) }) { problem in
                        if let problem { self.onNotice?(problem) }
                        else if self.shown?.thread == item.id { self.openThread(nil) }
                    }
                }
            }
        }
        return menu
    }

    // MARK: Remote tasks popover

    private func toggleRemoteTasksPopover() {
        if let popover = threadTasksPopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard !threadTasksPill.tasks.isEmpty else { return }
        let view = ProjectThreadTasksPopoverView(tasks: threadTasksPill.tasks, threadTitle: threadLabel.stringValue)
        let vc = NSViewController()
        vc.view = view
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = vc
        popover.contentSize = view.frame.size
        popover.delegate = self
        popover.show(relativeTo: threadTasksPill.bounds, of: threadTasksPill, preferredEdge: .maxY)
        threadTasksPopover = popover
        threadTasksPopoverView = view
        threadTasksPill.isExpanded = true
    }

    private func closeRemoteTasksPopover() {
        threadTasksPopover?.performClose(nil)
        threadTasksPopover = nil
        threadTasksPopoverView = nil
        threadTasksPill.isExpanded = false
    }

    // MARK: Terminals

    /// Something else is in this page's place: the terminals ask for Touch ID again when it is back.
    private var isPutAway = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else {
            if isPutAway { refresh() }
            return isPutAway = false
        }
        // (It may only change its place.)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window == nil else { return }
                self.isPutAway = true
                self.leaveMachines()
            }
        }
    }

    private func leaveMachines() {
        terminal.panel?.leave()
        machinePanel?.leave()
        screenPanel?.leave()
    }

    /// Nobody sees this page any more, though it keeps its place: this Mac is locked, asleep or another person's, or the window was put away
    /// while agents work on.
    func closeUp() {
        openSettingsCard?.invalidate()
        openSettingsCard = nil
        leaveMachines()
        refresh()
    }

    private var sources: [(NotificationCenter, NSObjectProtocol)] = []
    private func followThisMac() {
        func on(_ center: NotificationCenter, _ names: [Notification.Name]) {
            for name in names {
                sources.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.closeUp() } }))
            }
        }
        on(DistributedNotificationCenter.default(), [PrivateLockController.screenLockedNotification, PrivateLockController.screensaverStartedNotification])
        on(NSWorkspace.shared.notificationCenter, [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification])
    }
    isolated deinit {
        sources.forEach { $0.0.removeObserver($0.1) }
        remoteObservers.forEach(NotificationCenter.default.removeObserver)
    }

    private func terminalScope(_ shown: Shown) -> TerminalPanel.Scope {
        let page = TerminalPanel.Page(machine: shown.machine, id: shown.isPlain ? shown.thread : shown.project)
        guard !shown.isPlain else { return .init(page: page, chats: Set([shown.thread].compactMap { $0 }), chat: shown.thread) }
        let project = link?.project(shown.project), coordinator = project?.coordinator?.id
        return .init(page: page, chats: Set((project?.threads.map(\.id) ?? []) + [coordinator].compactMap { $0 }), chat: shown.thread ?? coordinator, project: shown.project)
    }

    private func refreshTerminal(_ shown: Shown) {
        let has = !shown.isMachine && !shown.isNew
        let machine = shown.machine
        offersTerminal = has && MachineAccess.isOffered(.terminal, by: machine)
        terminalButton.isHidden = !offersTerminal
        terminal.show(has ? terminalScope(shown).page : nil, scope: { terminalScope(shown) }, source: { MachineTerminals(machine) })
    }

    @objc private func terminalPressed() {
        guard let shown, !shown.isMachine else { return }
        terminal.toggle(scope: terminalScope(shown)) { MachineTerminals(shown.machine) }
    }

    /// That machine's own page.
    private func refreshMachine(name: String, machine: RemoteMachine?) {
        guard let shown else { return }
        nameLabel.stringValue = name
        machineIcon.kind = machine?.shownKind ?? .mac
        machineIcon.isOn = link?.isOn == true
        setAccessibilityLabel(name)
        coordinator.show(nil, link: nil)
        thread.show(nil, link: nil)
        list.show([])
        // One machine's page is left for another's: Touch ID was for that one.
        if let machinePanel, machinePanel.scope.page.machine != shown.machine { dropMachinePanel() }
        if let screenPanel, screenPanel.machine != shown.machine { dropScreenPanel() }
        screenTab.isSelected = shown.showsScreen
        terminalTab.isSelected = !shown.showsScreen
        // (The one that isn't in front keeps its place, and that this person was let in.)
        machinePanel?.isHidden = shown.showsScreen
        screenPanel?.isHidden = !shown.showsScreen
        if shown.showsScreen { refreshScreen(shown.machine) } else { refreshTerminals(shown.machine) }
        needsLayout = true
        needsDisplay = true
    }

    private func refreshScreen(_ machine: UUID) {
        if let screenPanel, screenPanel.machine == machine { return screenPanel.isActive ? () : screenPanel.comeBack() }
        dropScreenPanel()
        let panel = ScreenPanel(machine)
        panel.onNotice = { [weak self] text in self?.onNotice?(text) }
        panel.onNotUnlocked = { [weak self] in self?.onLeave?() }
        panel.onDisplays = { [weak self] in self?.needsLayout = true }
        addSubview(panel)
        screenPanel = panel
    }

    private func refreshTerminals(_ machine: UUID) {
        screenPanel?.rest()
        let scope = TerminalPanel.Scope(page: .init(machine: machine))
        if let machinePanel, machinePanel.scope == scope {
            if !machinePanel.isActive { machinePanel.show(machinePanel.source, scope: scope) }
        } else {
            dropMachinePanel()
            let panel = TerminalPanel(MachineTerminals(machine), scope: scope)
            panel.onLink = { [weak self] url in self?.onOpenLink?(url) }
            panel.onNotice = { [weak self] text in self?.onNotice?(text) }
            panel.onNotUnlocked = { [weak self] in self?.onLeave?() }
            addSubview(panel)
            machinePanel = panel
        }
    }

    /// Asks for what is needed before.
    func comeUpMachine() { if shown?.showsScreen == true { screenPanel?.comeUp() } else { machinePanel?.comeUp() } }

    private func showPart(screen: Bool) {
        guard var next = shown, next.isMachine, next.showsScreen != screen else { return }
        next.showsScreen = screen
        shown = next
        refresh()
        layoutSubtreeIfNeeded()
        InkSettleFade.comeIn(screen ? screenPanel ?? self : machinePanel ?? self)
        comeUpMachine()
        onThread?()
    }

    @objc private func controlPressed() { screenPanel?.toggleControl() }
    @objc private func zoomPressed() { screenPanel?.toggleZoom() }
    @objc private func fullPressed() { window?.toggleFullScreen(nil) }
    @objc private func displaysPressed() {
        guard let sight = screenPanel?.sight else { return }
        let menu = NSMenu()
        for (index, display) in sight.displays.enumerated() {
            menu.addAction(display.name, "aere.menu.screen.display.\(index)") { [weak sight] in sight?.show(display.id) }.state = display.id == sight.shown ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: displaysButton.bounds.maxY + 4), in: displaysButton)
    }

    private func dropMachine() {
        dropMachinePanel()
        dropScreenPanel()
    }

    private func dropScreenPanel() {
        screenPanel?.leave()
        screenPanel?.removeFromSuperview()
        screenPanel = nil
    }

    private func dropMachinePanel() {
        machinePanel?.leave()
        machinePanel?.removeFromSuperview()
        machinePanel = nil
    }

    /// A chat outside projects.
    private func refreshPlain(_ shown: Shown, link: RemoteMachineLink?, name: String, machine: RemoteMachine?) {
        let row = link?.chatList?.first { $0.id == shown.thread }, chat = shown.thread.flatMap { link?.chats[$0] }
        // What it was called stays while that machine is away.
        let title = row?.title ?? chat?.state.title ?? (shown.isNew ? "New chat" : nameLabel.stringValue.isEmpty || nameLabel.stringValue == "New chat" ? "Chat" : nameLabel.stringValue)
        nameLabel.stringValue = title
        chatLogo.logo = (row?.agent ?? chat?.state.agent).flatMap { AgentBrandLogo.forAgent($0) }
        machineChip.toolTip = "This chat\u{2019}s agent and files are on \(name)."
        setAccessibilityLabel("\(title), on \(name)")
        coordinator.tint = nil
        coordinator.show(.init(machine: shown.machine, project: shown.project, chat: shown.thread, isCoordinator: false, isNew: shown.isNew, goesOnFrom: shown.goesOnFrom), link: link)
        thread.show(nil, link: nil)
        list.show([])
        list.bindArtifacts(store: nil, project: RemoteWire.noProject)
        list.showArtifacts([])
        contextView.show(machine: nil, project: nil, link: nil)
        folderButton.title = coordinator.folder?.name ?? "No Folder"
        banner.show(link: link, name: name, machine: machine)
        needsLayout = true
        needsDisplay = true
    }

    /// Where a new chat works: a folder used there last, any other, or none.
    func folderMenu() -> NSMenu {
        let menu = NSMenu(), picked = coordinator.folder
        func pick(_ folder: RemoteFolders.Folder?) {
            coordinator.folder = folder
            refresh()
            focus()
        }
        menu.addAction("No Folder", "aere.menu.remote.folder.none") { pick(nil) }.state = picked == nil ? .on : .off
        var folders = Array((looker?.folders?.recent ?? []).prefix(6))
        if let picked, !folders.contains(where: { $0.path == picked.path }) { folders.insert(picked, at: 0) }
        for (index, folder) in folders.enumerated() {
            let item = menu.addAction(folder.name, "aere.menu.remote.folder.\(index)") { pick(folder) }
            item.state = folder.path == picked?.path ? .on : .off
            item.toolTip = looker?.short(folder.path) ?? folder.path
        }
        menu.addItem(.separator())
        menu.addAction("Choose Another Folder\u{2026}", "aere.menu.remote.folder.other") { [weak self] in
            guard let self, let window = self.window, let machine = self.shown?.machine else { return }
            RemoteFolderSheet.show(for: machine, in: window, at: picked.map { ($0.path as NSString).deletingLastPathComponent }) { pick($0) }
        }
        return menu
    }

    func openThread(_ id: UUID?) {
        guard shown?.isPlain != true, shown?.isMachine != true else { return }
        guard var next = shown, next.thread != id else {
            if id != nil { showsPanelInNarrow = true; needsLayout = true }
            return
        }
        if let id {
            // The coordinator's own chat is here already.
            guard link?.project(next.project)?.coordinator?.id != id else { return }
            // (2026-12-24) "Wrote to <project>: …": another project's coordinator, on a page of its own.
            if let other = link?.shownProjects.first(where: { $0.coordinator?.id == id }) {
                onNotice?("That went to \u{201C}\(other.name)\u{201D}. Open that project to read it.")
                return
            }
            guard link?.project(next.project)?.threads.contains(where: { $0.id == id }) == true else {
                onNotice?("That thread isn\u{2019}t on \(link?.name ?? "that Mac") any more.")
                return
            }
        }
        let hadKeyboard = thread.hasKeyboard
        next.thread = id
        shown = next
        if id != nil { showsPanelInNarrow = true }
        refresh()
        layoutSubtreeIfNeeded()
        if id != nil { thread.focus() } else if hadKeyboard { coordinator.focus() }
        onThread?()
    }

    /// What hangs under a thread's line: its pull request opens here, its branch is copied, as in the panel of a project here.
    private func chipPressed(_ chip: ProjectThreadsRowView.Chip) {
        switch chip {
        case .pullRequest(let pull): if let url = pull.url { onOpenLink?(url) }
        case .branch(let branch):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(branch, forType: .string)
            onCopied?("Copied \(branch)")
        // These stay on their own Mac.
        case .artifacts, .picture: break
        }
    }

    /// Esc, ⌘[: the innermost thing closes. False: nothing was open.
    func back() -> Bool {
        if isArtifactOpen {
            if artifactViewer.playing != nil { artifactViewer.endPlay(); return true }
            if artifactViewer.isRenaming { artifactViewer.endRename(commit: false); return true }
            closeArtifactViewer()
            return true
        }
        if isAlone { return false }
        if shown?.thread != nil { openThread(nil); return true }
        if isNarrow, showsPanelInNarrow { threadsPressed(); return true }
        return false
    }

    @objc private func backPressed() { _ = back() }
    @objc private func threadsPressed() {
        showsPanelInNarrow.toggle()
        needsLayout = true
        layoutSubtreeIfNeeded()
        if !showsPanelInNarrow { coordinator.focus() }
    }

    /// "Field Notes, on Mac mini", for the window.
    var title: String { isMachine ? nameLabel.stringValue : nameLabel.stringValue.isEmpty ? "Aere" : "\(nameLabel.stringValue), \(machineLabel.stringValue.replacingOccurrences(of: "On ", with: "on ", options: .anchored))" }

    func focus() {
        if isMachine { return shown?.showsScreen == true ? () : machinePanel?.focus() ?? () }
        shown?.isPlain != true && shown?.thread != nil && !thread.isHidden ? thread.focus() : coordinator.focus()
    }

    // MARK: Layout

    private var isPlain: Bool { shown?.isPlain == true }
    private var isMachine: Bool { shown?.isMachine == true }
    /// Nothing beside it.
    private var isAlone: Bool { isPlain || isMachine }
    private var isNarrow: Bool { bounds.width < Self.narrow }
    private var panelX: CGFloat {
        if isAlone || !isPanelShown { return bounds.width }
        if isNarrow || isPanelExpanded { return 0 }
        return bounds.width - Self.panelWidth
    }

    /// "Mac mini  Screen  Terminal", and at the right what the screen can be told.
    private func layoutMachineHeader() {
        let offersBoth = isMachine && shown.map { MachineAccess.isOffered(.screen, by: $0.machine) && MachineAccess.isOffered(.terminal, by: $0.machine) } == true
        var x = nameLabel.frame.maxX + 18
        for tab in [screenTab, terminalTab] {
            tab.isHidden = !offersBoth
            tab.frame = NSRect(x: x, y: 13, width: tab.preferredWidth, height: 30)
            x += tab.preferredWidth + 16
        }
        let sight = isMachine && shown?.showsScreen == true ? screenPanel?.sight : nil, isLive = sight?.state == .live
        fullButton.isHidden = !isLive
        zoomButton.isHidden = !isLive
        controlButton.isHidden = !isLive
        controlButton.glyphColor = screenPanel?.isInUse == true ? .accent : .ink
        controlButton.setAccessibilityValue(screenPanel?.isInUse == true ? "On" : "Off")
        displaysButton.isHidden = !isLive || (sight?.displays.count ?? 0) < 2
        var right = bounds.width - 14
        for button in [fullButton, displaysButton, zoomButton, controlButton] where !button.isHidden {
            button.frame = NSRect(x: right - 28, y: 14, width: 28, height: 28)
            right -= 34
        }
    }

    override func layout() {
        super.layout()
        let header = Self.headerHeight
        let showsPanel = !isAlone && (isNarrow ? showsPanelInNarrow : isPanelShown)
        let showsChat = isAlone || (isNarrow ? !showsPanelInNarrow : !(isPanelShown && isPanelExpanded))
        let chatRight = isNarrow ? bounds.width : panelX
        stamp.frame = NSRect(x: 20, y: 15, width: 26, height: 26)
        chatLogo.frame = NSRect(x: 21, y: 18, width: 20, height: 20)
        machineIcon.frame = NSRect(x: 18, y: 17, width: 26, height: 23)
        machineIcon.isHidden = !isMachine
        threadsButton.isHidden = isAlone || !isNarrow || showsPanelInNarrow
        folderButton.isHidden = shown?.isNew != true
        let folderWidth = folderButton.isHidden ? 0 : min(220, ceil(folderButton.intrinsicContentSize.width))
        if !folderButton.isHidden { folderButton.frame = NSRect(x: chatRight - 16 - folderWidth, y: 14, width: folderWidth, height: 28) }
        var buttonWidth = threadsButton.isHidden ? folderWidth : ceil(threadsButton.intrinsicContentSize.width)
        if !threadsButton.isHidden { threadsButton.frame = NSRect(x: chatRight - 16 - buttonWidth, y: 15, width: buttonWidth, height: 26) }
        panelShowButton.isHidden = !showsChat || isAlone || isNarrow || isPanelShown
        if !panelShowButton.isHidden {
            let x = chatRight - 14 - (buttonWidth == 0 ? 0 : buttonWidth + 8) - 28
            panelShowButton.frame = NSRect(x: x, y: 14, width: 28, height: 28)
            buttonWidth = chatRight - 16 - x
        }
        terminalButton.isHidden = !showsChat || !offersTerminal
        if !terminalButton.isHidden {
            let x = chatRight - 14 - (buttonWidth == 0 ? 0 : buttonWidth + 8) - 28
            terminalButton.frame = NSRect(x: x, y: 14, width: 28, height: 28)
            buttonWidth = chatRight - 16 - x
        }
        let showUsage = showsChat && !isMachine && usageButton.hasUsage
        usageButton.isHidden = !showUsage
        if showUsage {
            let roomBeforeUsage = chatRight - 14 - (buttonWidth == 0 ? 0 : buttonWidth + 8) - 54 - 20
            usageButton.isCompact = roomBeforeUsage - usageButton.preferredWidth < 180
            let uw = usageButton.isCompact ? AgentInkwellButton.compactWidth : usageButton.preferredWidth
            let x = chatRight - 14 - (buttonWidth == 0 ? 0 : buttonWidth + 8) - uw
            usageButton.frame = NSRect(x: x, y: 16, width: uw, height: 24)
            buttonWidth = chatRight - 16 - x
        }
        let showNeedsYou = showsChat && !isAlone && !isNarrow && needsYouPill.count > 0
        needsYouPill.isHidden = !showNeedsYou
        if showNeedsYou {
            let pw = needsYouPill.preferredWidth
            let x = chatRight - 14 - (buttonWidth == 0 ? 0 : buttonWidth + 8) - pw
            needsYouPill.frame = NSRect(x: x, y: 15, width: pw, height: 26)
            buttonWidth = chatRight - 16 - x
        }
        let room = max(40, chatRight - 56 - 20 - buttonWidth)
        let titleWidth = isAlone
            ? min(ceil(nameLabel.attributedStringValue.size().width) + 6, room * 0.6)
            : min(nameButton.preferredWidth, room * 0.6)
        nameButton.frame = NSRect(x: 54, y: 14, width: titleWidth, height: 28)
        nameLabel.frame = NSRect(x: 52, y: 16, width: titleWidth, height: 24)
        let titleMaxX = isAlone ? nameLabel.frame.maxX : nameButton.frame.maxX
        machineChip.frame = NSRect(x: titleMaxX + 10, y: 15, width: min(machineChip.intrinsicContentSize.width, max(0, chatRight - 20 - buttonWidth - (titleMaxX + 10) - (worksChip.hasMachines ? AgentMachineChip.compactWidth + 6 : 0))), height: RemoteMachineChip.height)
        // (Its place is known before: the name and the machine's chip keep theirs.)
        let worksX = machineChip.frame.maxX + 6, worksRoom = chatRight - 20 - buttonWidth - worksX
        worksChip.isCompact = worksRoom < worksChip.preferredWidth
        worksChip.isHidden = !worksChip.hasMachines || !showsChat || isMachine || worksRoom < AgentMachineChip.compactWidth
        worksChip.frame = NSRect(x: worksX, y: 16, width: worksChip.isCompact ? AgentMachineChip.compactWidth : worksChip.preferredWidth, height: AgentMachineChip.height)
        nameButton.isHidden = !showsChat || isAlone
        nameLabel.isHidden = !showsChat || !isAlone
        machineChip.isHidden = !showsChat || isMachine
        stamp.isHidden = !showsChat || isAlone
        chatLogo.isHidden = !showsChat || !isPlain || chatLogo.logo == nil
        var top = header
        // (That machine's own page says it in the terminal's place.)
        banner.isHidden = !banner.hasText || isMachine
        if !banner.isHidden {
            let height = banner.height(forWidth: bounds.width)
            banner.frame = NSRect(x: 0, y: top, width: bounds.width, height: height)
            top += height
        }
        for panel in [machinePanel, screenPanel] as [NSView?] { panel?.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top)) }
        layoutMachineHeader()
        let below = showsChat ? terminal.height(in: max(0, bounds.height - top)) : 0
        terminal.frame = NSRect(x: 0, y: bounds.height - below, width: chatRight, height: below)
        coordinator.isHidden = !showsChat || isMachine
        coordinator.frame = NSRect(x: 0, y: top, width: chatRight, height: max(0, bounds.height - top - below))
        let isThreadOpen = !isAlone && shown?.thread != nil && panelTab == .threads
        let showsTabs = showsPanel && !isThreadOpen
        backButton.isHidden = !showsPanel || (!isThreadOpen && !(isNarrow && panelTab == .threads))
        threadLogo.isHidden = !isThreadOpen || threadLogo.logo == nil
        threadLabel.isHidden = !isThreadOpen
        threadPinBadge.isHidden = !isThreadOpen || link?.project(shown?.project ?? UUID())?.threads.first(where: { $0.id == shown?.thread })?.isPinned != true
        threadTasksPill.isHidden = !isThreadOpen || threadTasksPill.tasks.isEmpty
        threadsTab.isHidden = !showsTabs
        contextTab.isHidden = !showsTabs
        panelButton.isHidden = !showsPanel
        expandButton.isHidden = !showsPanel || isNarrow
        newThreadButton.isHidden = !showsTabs || link?.isOn != true
        threadMenuButton.isHidden = !isThreadOpen
        threadUsageButton.isHidden = !isThreadOpen || !threadUsageButton.hasUsage
        list.isHidden = !showsPanel || isThreadOpen || panelTab != .threads
        contextView.isHidden = !showsPanel || isThreadOpen || panelTab != .context
        newThreadCard.isHidden = !showsPanel || isThreadOpen || panelTab != .threads || !showsNewThread
        thread.isHidden = !showsPanel || !isThreadOpen
        guard showsPanel else { return }
        var rightEdge = bounds.width - 14
        if !panelButton.isHidden {
            panelButton.isOn = true
            panelButton.frame = NSRect(x: rightEdge - 28, y: 14, width: 28, height: 28)
            rightEdge -= 36
        }
        if !expandButton.isHidden {
            expandButton.frame = NSRect(x: rightEdge - 28, y: 14, width: 28, height: 28)
            rightEdge -= 36
        }
        var x = panelX + 12
        if !backButton.isHidden { backButton.frame = NSRect(x: x, y: 14, width: 28, height: 28); x += 34 }
        if showsTabs {
            threadsTab.frame = NSRect(x: x, y: 13, width: threadsTab.preferredWidth, height: 30)
            x += threadsTab.preferredWidth + 16
            contextTab.frame = NSRect(x: x, y: 13, width: contextTab.preferredWidth, height: 30)
            newThreadButton.frame = NSRect(x: rightEdge - 28, y: 14, width: 28, height: 28)
        } else {
            if !threadLogo.isHidden { threadLogo.frame = NSRect(x: x, y: 19, width: 18, height: 18); x += 26 }
            if !threadMenuButton.isHidden {
                threadMenuButton.frame = NSRect(x: rightEdge - 28, y: 14, width: 28, height: 28)
                rightEdge -= 32
            }
            if !threadUsageButton.isHidden {
                threadUsageButton.isCompact = rightEdge - x - threadUsageButton.preferredWidth < 140
                let uw = threadUsageButton.isCompact ? AgentInkwellButton.compactWidth : threadUsageButton.preferredWidth
                threadUsageButton.frame = NSRect(x: rightEdge - uw, y: 16, width: uw, height: 24)
                rightEdge -= uw + 6
            }
            threadWorksChip.isCompact = true
            threadWorksChip.isHidden = !threadWorksChip.hasMachines || !showsPanel || !isThreadOpen
            if !threadWorksChip.isHidden {
                threadWorksChip.frame = NSRect(x: rightEdge - AgentMachineChip.compactWidth, y: 16, width: AgentMachineChip.compactWidth, height: AgentMachineChip.height)
                rightEdge -= AgentMachineChip.compactWidth + 6
            }
            if !threadTasksPill.isHidden {
                let maxPill = max(ProjectThreadTasksPill.minWidth, min(ProjectThreadTasksPill.maxWidth, rightEdge - x - 90))
                let pillWidth = min(threadTasksPill.preferredWidth, maxPill)
                if pillWidth >= ProjectThreadTasksPill.minWidth {
                    threadTasksPill.frame = NSRect(x: rightEdge - pillWidth, y: 14, width: pillWidth, height: ProjectThreadTasksPill.height)
                    rightEdge -= pillWidth + 8
                }
            }
            if !threadPinBadge.isHidden {
                threadPinBadge.frame = NSRect(x: x, y: 22, width: 12, height: 12)
                x = threadPinBadge.frame.maxX + 5
            }
            threadLabel.frame = NSRect(x: x, y: 19, width: max(0, rightEdge - x - 6), height: 18)
        }
        var panelTop = top
        if !newThreadCard.isHidden {
            let h = newThreadCard.preferredHeight
            newThreadCard.frame = NSRect(x: panelX + 12, y: panelTop + 8, width: max(120, bounds.width - panelX - 24), height: h)
            panelTop += h + 12
        }
        let viewerWidth = isArtifactOpen && !isMachine ? ProjectDeskView.viewerWidth(desk: bounds.width, window: window?.frame.width ?? bounds.width) : 0
        let viewerCoversChat = isArtifactOpen && viewerWidth >= bounds.width - 1
        artifactViewer.isHidden = !isArtifactOpen || isMachine
        if !artifactViewer.isHidden {
            artifactViewer.coversChat = viewerCoversChat
            artifactViewer.topBarHeight = Self.headerHeight
            artifactViewer.frame = NSRect(x: bounds.width - viewerWidth, y: 0, width: viewerWidth, height: bounds.height)
        }
        let panel = NSRect(x: panelX, y: panelTop, width: bounds.width - panelX, height: max(0, bounds.height - panelTop))
        list.frame = panel
        contextView.frame = NSRect(x: panelX, y: top, width: bounds.width - panelX, height: max(0, bounds.height - top))
        thread.frame = NSRect(x: panelX, y: top, width: bounds.width - panelX, height: max(0, bounds.height - top))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        if !isNarrow, !isAlone, isPanelShown {
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fill(NSRect(x: panelX, y: 0, width: bounds.width - panelX, height: bounds.height))
            if !isPanelExpanded {
                ctx.move(to: CGPoint(x: panelX + 0.5, y: 0))
                ctx.addLine(to: CGPoint(x: panelX + 0.5, y: bounds.height))
            }
        }
        ctx.move(to: CGPoint(x: 0, y: Self.headerHeight - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: Self.headerHeight - 0.5))
        ctx.strokePath()
    }
}

/// "On Mac mini", with that machine's picture.
final class RemoteMachineChip: FlippedDrawnView {
    let label = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .medium)
    private let icon = RemoteMachineIconView(.mac, width: 20)
    static let height: CGFloat = 26

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        ScribbleLabels.identify(label, "aere.remote.page.machine")
        [icon, label].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ kind: RemoteMachineKind, _ text: String) {
        icon.kind = kind
        label.stringValue = text
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: ceil(label.attributedStringValue.size().width) + 48, height: Self.height) }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 9, y: 4, width: 20, height: 17)
        label.frame = NSRect(x: 34, y: 5, width: max(0, bounds.width - 34 - 8), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let faceRect = bounds.insetBy(dx: 1, dy: 1)
        guard bounds.width > 30, ScribblePen.isFiniteRect(faceRect), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: faceRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ScribbleFlat.fill(ctx, face, .card, dark: dark)
        ScribbleFlat.stroke(ctx, face, .inkFaint, width: 1.3, dark: dark)
    }
}

/// The threads of a project on another Mac: the threads panel's own headings, search, real `ArtifactShelfView` / grid and rows, to look at, manage and open.
final class RemoteThreadList: FlippedView, NSTextFieldDelegate {
    private let searchBox = ProjectSearchBox(frame: .zero)
    let filterButton = ProjectFilterButton(identifier: "aere.remote.page.filter", label: "Filter threads")
    let shelf = ArtifactShelfView(frame: .zero)
    let gridHeader = ArtifactGridHeaderView()
    let gridFilterBar = ArtifactGridFilterBar()
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let emptyView = ProjectThreadsEmptyView()
    private let noMatchView = ProjectThreadsNoMatchView()
    private(set) var rows: [ProjectThreadsRowView] = []
    private(set) var showsGrid = false
    private var gridFilters = ArtifactGridFilters()
    private var gridRows: [ArtifactGridRowView] = []
    private var headings: [ProjectThreadsHeadingView] = []
    private var threads: [RemoteThread] = []
    private var artifacts: [RemoteArtifactItem] = []
    private var shelfModel = ArtifactShelfModel()
    private var remoteStore: RemoteArtifactStore?
    private var remoteProjectID: UUID = RemoteWire.noProject
    private var thumbObserver: NSObjectProtocol?
    private var query = ""
    private var filter: ProjectThreadsModel.Filter = .everything
    private var folded: Set<ProjectThreadsModel.Group> = [.resolved]
    /// The person folded or unfolded Resolved.
    private var choseResolved = false
    /// Headings, shelf, grid rows and thread rows from top to bottom.
    private var pieces: [NSView] = []
    /// The questions whose ring was drawn already.
    private var ringed: Set<String> = []
    var canStartThread = true { didSet { if canStartThread != oldValue { emptyView.button.isEnabled = canStartThread } } }
    var onOpen: ((UUID) -> Void)?
    var onChip: ((ProjectThreadsRowView.Chip) -> Void)?
    var onOpenArtifact: ((RemoteArtifactItem) -> Void)?
    var onOpenArtifactInTab: ((RemoteArtifactItem) -> Void)?
    var onNewThread: (() -> Void)?
    var rowMenu: ((RemoteThread) -> NSMenu?)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.remote.page.threadList", label: "Threads")
        searchBox.field.delegate = self
        searchBox.onClear = { [weak self] in self?.clearSearchAndFilter() }
        filterButton.onPress = { [weak self] view in
            guard let self else { return }
            self.filterMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
        }
        shelf.onOpen = { [weak self] id in self?.openArtifact(id: id) }
        shelf.menuProvider = { [weak self] id, card in self?.artifactMenu(for: id, card: card) }
        shelf.imageProvider = { [weak self] id in self?.artifactImage(for: id) }
        shelf.onAll = { [weak self] in
            guard let self else { return }
            self.showsGrid = true
            self.gridFilters = ArtifactGridFilters()
            self.rebuild()
        }
        shelf.onFold = { [weak self] in
            guard let self, self.query.isEmpty else { return }
            let next = !ArtifactShelfModel.isFolded(self.remoteProjectID)
            ArtifactShelfModel.setFolded(next, for: self.remoteProjectID)
            self.rebuild()
        }
        gridHeader.backButton.onPress = { [weak self] in
            guard let self else { return }
            self.showsGrid = false
            self.rebuild()
        }
        gridFilterBar.kindChip.onPress = { [weak self] view in self?.popKindMenu(from: view) }
        gridFilterBar.makerChip.onPress = { [weak self] view in self?.popMakerMenu(from: view) }
        emptyView.onNewThread = { [weak self] in self?.onNewThread?() }
        noMatchView.onClear = { [weak self] in self?.clearSearchAndFilter() }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = document
        [searchBox, filterButton, gridHeader, gridFilterBar, scroll, emptyView, noMatchView].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        thumbObserver.map(NotificationCenter.default.removeObserver)
    }

    func bindArtifacts(store: RemoteArtifactStore?, project: UUID) {
        remoteProjectID = project
        guard remoteStore !== store else { return }
        thumbObserver.map(NotificationCenter.default.removeObserver)
        remoteStore = store
        thumbObserver = store.map { store in
            NotificationCenter.default.addObserver(forName: RemoteArtifactStore.thumbnailsChanged, object: store, queue: .main) { [weak self] note in
                let changedProject = note.userInfo?["project"] as? UUID
                MainActor.assumeIsolated {
                    guard let self, changedProject == nil || changedProject == self.remoteProjectID else { return }
                    self.shelf.refreshCards()
                    self.gridRows.forEach { $0.cards.forEach { $0.needsDisplay = true } }
                }
            }
        }
    }

    private func artifactImage(for id: UUID) -> NSImage? {
        remoteStore?.picture(for: id, in: remoteProjectID)
    }

    private func openArtifact(id: UUID) {
        guard let item = artifacts.first(where: { $0.id == id }) else { return }
        onOpenArtifact?(item)
    }

    private func artifactMenu(for id: UUID, card: NSView) -> NSMenu? {
        guard let item = artifacts.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        menu.addAction("Open", "aere.menu.remote.artifact.open") { [weak self] in self?.onOpenArtifact?(item) }
        menu.addAction("Open in Tab", "aere.menu.remote.artifact.openInTab") { [weak self] in self?.onOpenArtifactInTab?(item) }
        if let store = remoteStore {
            menu.addItem(.separator())
            if store.canPinArtifacts {
                let pinned = item.isPinned
                menu.addAction(pinned ? "Unpin" : "Pin", "aere.menu.remote.artifact.pin") { [weak self] in
                    guard let self else { return }
                    Task { @MainActor in
                        if let problem = await store.setPinned(id, !pinned, in: self.remoteProjectID) {
                            let alert = NSAlert()
                            alert.messageText = pinned ? "Couldn’t Unpin Artifact" : "Couldn’t Pin Artifact"
                            alert.informativeText = problem
                            alert.addButton(withTitle: "OK")
                            if let window = self.window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
                        }
                    }
                }
            }
            menu.addAction("Rename\u{2026}", "aere.menu.remote.artifact.rename") { [weak self] in
                guard let self, let window = self.window else { return }
                RemoteSettings.askName("Rename Artifact", note: "It is called that on \(store.machineName).", name: item.title, in: window) { newName in
                    Task { @MainActor in _ = await store.rename(id, to: newName, in: self.remoteProjectID) }
                }
            }
            menu.addAction("Delete Artifact\u{2026}", "aere.menu.remote.artifact.delete") { [weak self] in
                guard let self, let window = self.window else { return }
                let alert = NSAlert()
                alert.messageText = "Delete \u{201C}\(item.title)\u{201D}?"
                alert.informativeText = "It and all of its versions are removed from \(store.machineName)."
                alert.addButton(withTitle: "Delete")
                alert.addButton(withTitle: "Cancel")
                alert.alertStyle = .warning
                alert.beginSheetModal(for: window) { response in
                    if response == .alertFirstButtonReturn {
                        Task { @MainActor in _ = await store.delete(id, in: self.remoteProjectID) }
                    }
                }
            }
        }
        return menu
    }

    private func popKindMenu(from view: NSView) {
        let menu = NSMenu()
        menu.addAction("All", "aere.menu.artifacts.kind.all") { [weak self] in self?.gridFilters.kind = nil; self?.rebuild() }.state = gridFilters.kind == nil ? .on : .off
        menu.addItem(.separator())
        for kind in ArtifactKind.allCases {
            menu.addAction(kind.label, "aere.menu.artifacts.kind.\(kind.rawValue)") { [weak self] in self?.gridFilters.kind = kind; self?.rebuild() }
                .state = gridFilters.kind == kind ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
    }

    private func popMakerMenu(from view: NSView) {
        let menu = NSMenu()
        menu.addAction("Anyone", "aere.menu.artifacts.madeBy.all") { [weak self] in self?.gridFilters.madeBy = nil; self?.rebuild() }.state = gridFilters.madeBy == nil ? .on : .off
        menu.addItem(.separator())
        for maker in shelfModel.makers {
            menu.addAction(maker, "aere.menu.artifacts.madeBy.\(maker)") { [weak self] in self?.gridFilters.madeBy = maker; self?.rebuild() }
                .state = gridFilters.madeBy == maker ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
    }

    func show(_ threads: [RemoteThread]) {
        guard threads != self.threads || pieces.isEmpty else { return }
        self.threads = threads
        rebuild()
    }

    func showArtifacts(_ items: [RemoteArtifactItem]) {
        let nextModel = ArtifactShelfModel(projectID: remoteProjectID, items: items.map { entry in
            ArtifactListItem(
                id: entry.id,
                number: entry.number,
                title: entry.title,
                kind: ArtifactKind(rawValue: entry.kind) ?? .page,
                version: entry.version,
                updatedAt: entry.changed,
                chatKey: entry.chat,
                madeBy: entry.by,
                maker: entry.by.isEmpty ? "on \(remoteStore?.machineName ?? "other Mac")" : "by \(entry.by)",
                thumbnail: entry.picture,
                isPinned: entry.isPinned
            )
        })
        guard items != artifacts || nextModel != shelfModel else { return }
        artifacts = items
        shelfModel = nextModel
        if items.isEmpty { showsGrid = false }
        rebuild()
    }

    func controlTextDidChange(_ obj: Notification) {
        query = searchBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        searchBox.refresh()
        rebuild()
    }

    private func clearSearchAndFilter() {
        searchBox.field.stringValue = ""
        query = ""
        filter = .everything
        filterButton.isOn = false
        searchBox.refresh()
        rebuild()
    }

    private func setFilter(_ next: ProjectThreadsModel.Filter) {
        filter = next
        filterButton.isOn = next != .everything
        rebuild()
    }

    private func filterMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String, _ value: ProjectThreadsModel.Filter) {
            menu.addAction(title, "aere.menu.remote.threads.filter.\(key)") { [weak self] in self?.setFilter(value) }
                .state = self.filter == value ? .on : .off
        }
        add("Everything", "everything", .everything)
        menu.addItem(.separator())
        add("New Since You Looked", "unread", .unread)
        add("With a Pull Request", "pullRequest", .withPullRequest)
        add("With an Artifact", "artifact", .withArtifact)
        var seen: Set<String> = []
        let agents: [(AgentPaneAgentKind, String)] = threads.compactMap { thread in
            guard let kind = AgentPaneAgentKind(rawValue: thread.agent), seen.insert(thread.agent).inserted else { return nil }
            return (kind, thread.agentName)
        }
        if agents.count > 1 {
            menu.addItem(.separator())
            for (kind, name) in agents { add(name, "agent.\(kind.rawValue)", .agent(kind)) }
        }
        return menu
    }

    private func rebuild() {
        pieces.forEach { $0.removeFromSuperview() }
        pieces = []
        var oldRows = rows
        var oldGridRows = gridRows
        rows = []
        gridRows = []
        headings = []

        if showsGrid {
            let found = shelfModel.matching(query, kind: gridFilters.kind, madeBy: gridFilters.madeBy)
            gridHeader.show(count: found.count, bytes: 0)
            gridFilterBar.show(gridFilters)
            for index in stride(from: 0, to: found.count, by: ArtifactGridRowView.columns) {
                let slice = Array(found[index..<min(index + ArtifactGridRowView.columns, found.count)])
                let row = oldGridRows.popLast() ?? ArtifactGridRowView()
                row.configure(slice, query: query, imageProvider: { [weak self] id in self?.artifactImage(for: id) },
                              onOpen: { [weak self] id in self?.openArtifact(id: id) },
                              menu: { [weak self] id, card in self?.artifactMenu(for: id, card: card) })
                gridRows.append(row)
                pieces.append(row)
            }
            pieces.forEach(document.addSubview)
            emptyView.isHidden = true
            let isFiltered = !query.isEmpty || !gridFilters.isEmpty
            noMatchView.isHidden = !found.isEmpty || !isFiltered
            if isFiltered { noMatchView.show(query.isEmpty ? "this filter" : query) }
            needsLayout = true
            return
        }

        let needle = query.lowercased()
        let matchingArtifacts = shelfModel.matching(query)
        let showsShelf = !matchingArtifacts.isEmpty && filter == .everything
        if showsShelf {
            let foldedShelf = ArtifactShelfModel.isFolded(remoteProjectID)
            shelf.show(ArtifactShelfState(items: matchingArtifacts, isFolded: foldedShelf, madeBy: nil, query: query))
            pieces.append(shelf)
        }

        let artifactChats = Set(artifacts.map(\.chat))
        let filtered = threads.filter { thread in
            switch filter {
            case .everything: true
            case .unread: thread.isUnseen == true
            case .withPullRequest: !(thread.pulls ?? []).isEmpty
            case .withArtifact: artifactChats.contains(thread.id)
            case .agent(let kind): thread.agent == kind.rawValue
            }
        }
        let shown = needle.isEmpty ? filtered : filtered.filter {
            $0.title.lowercased().contains(needle)
                || ($0.label?.lowercased().contains(needle) ?? false)
                || $0.agentName.lowercased().contains(needle)
                || $0.line.lowercased().contains(needle)
                || ($0.branch?.lowercased().contains(needle) ?? false)
        }
        let byID = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let model = ProjectThreadsModel(rows: shown.map { RemoteIn.row($0, isSelected: false) })
        for group in ProjectThreadsModel.Group.allCases {
            let inGroup = model.rows(in: group)
            guard !inGroup.isEmpty else { continue }
            // Resolved opens by itself when it is all there is, or while searching.
            let isFolded = needle.isEmpty && filter == .everything && folded.contains(group) && (group != .resolved || choseResolved || model.rows.contains { $0.group != .resolved })
            let heading = ProjectThreadsHeadingView()
            heading.configure(group: group, count: inGroup.count, folded: isFolded)
            heading.onPress = { [weak self] in
                guard let self else { return }
                if isFolded { self.folded.remove(group) } else { self.folded.insert(group) }
                if group == .resolved { self.choseResolved = true }
                self.rebuild()
            }
            headings.append(heading)
            pieces.append(heading)
            guard !isFolded else { continue }
            for var row in inGroup {
                // Each asks this Mac's `gh`, from the budget that links in answers have too, and all rows here are made at once.
                if rows.count >= ProjectThreadsModel.maxAsked { row.pullRequests = [] }
                let view = oldRows.popLast() ?? ProjectThreadsRowView()
                var ring = ProjectThreadsRowView.Ring.none
                if row.group == .needsYou { ring = ringed.insert(row.question ?? row.id.key.uuidString).inserted ? .play : .still }
                view.configure(row, identifier: "aere.remote.page.row.\(rows.count)", query: query, ring: ring)
                view.onOpen = { [weak self] in self?.onOpen?(row.id.key) }
                view.onChip = { [weak self] chip in self?.onChip?(chip) }
                view.menuProvider = byID[row.id.key].map { item in { [weak self] in self?.rowMenu?(item) } }
                rows.append(view)
                pieces.append(view)
            }
        }
        pieces.forEach(document.addSubview)
        let isFiltered = !needle.isEmpty || filter != .everything
        emptyView.isHidden = !shown.isEmpty || isFiltered || showsShelf
        noMatchView.isHidden = !shown.isEmpty || !isFiltered || showsShelf
        if isFiltered { noMatchView.show(needle.isEmpty ? "this filter" : query) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 12
        let side = ProjectFilterButton.side
        let searchHeight = ProjectSearchBox.height
        gridHeader.isHidden = !showsGrid
        gridFilterBar.isHidden = !showsGrid
        filterButton.isHidden = showsGrid
        var top: CGFloat = 12
        if showsGrid {
            gridHeader.frame = NSRect(x: pad, y: top, width: max(60, bounds.width - 2 * pad), height: ArtifactGridHeaderView.height)
            top += ArtifactGridHeaderView.height + 8
        }
        searchBox.frame = NSRect(x: pad, y: top, width: max(60, bounds.width - 2 * pad - (showsGrid ? 0 : side + 2)), height: searchHeight)
        if !showsGrid {
            filterButton.frame = NSRect(x: searchBox.frame.maxX + 8, y: searchBox.frame.midY - side / 2, width: side, height: side)
        }
        top += searchHeight + 4
        if showsGrid {
            top += 4
            gridFilterBar.frame = NSRect(x: pad, y: top, width: max(60, bounds.width - 2 * pad), height: ArtifactGridFilterBar.height)
            top += ArtifactGridFilterBar.height + 8
        }
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        let width = scroll.contentSize.width
        var y: CGFloat = 6
        for piece in pieces {
            let height: CGFloat
            if let row = piece as? ProjectThreadsRowView {
                height = ProjectThreadsRowView.height(for: row.row, width: width)
            } else if piece is ArtifactShelfView {
                height = ArtifactShelfView.height(for: shelf.state)
            } else if piece is ArtifactGridRowView {
                height = ArtifactGridRowView.height(width: width)
            } else {
                height = ProjectThreadsHeadingView.height
            }
            piece.frame = NSRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 12, scroll.contentSize.height))
        emptyView.frame = NSRect(x: 0, y: top + 16, width: bounds.width, height: 140)
        noMatchView.frame = NSRect(x: 0, y: top + 28, width: bounds.width, height: 120)
    }
}

/// "Mac mini isn't reachable · This is how it looked at 4:12 PM."
final class RemoteBannerView: FlippedDrawnView {
    private let label = SettingsText.wrapping(ScribbleLabels.body("", size: 12.5, swatch: .ink))
    private(set) var button: ScribbleNSButton!
    private var help: RemoteTroubleText.Help = .tryAgain
    var onHelp: ((RemoteTroubleText.Help) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.remote.page.banner")
        ScribbleLabels.identify(label, "aere.remote.page.banner.text")
        button = ScribbleNSButton.flat("Try Again", identifier: "aere.remote.page.banner.help", target: self, action: #selector(pressed))
        [label, button].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var hasText: Bool { !label.stringValue.isEmpty }
    var text: String { label.stringValue }

    func show(link: RemoteMachineLink?, name: String, machine: RemoteMachine?) {
        var text = "", next: RemoteTroubleText.Help?
        let since = link?.staleSince.map { " This is how it looked at \($0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened))." } ?? ""
        switch link?.state {
        case .on: break
        case .waiting(let code): text = "\(name) asks its person to allow this Mac. Both show \(code)."
        case .connecting(let isAgain): text = (isAgain ? "Connecting to \(name) again\u{2026}" : "Connecting to \(name)\u{2026}") + since
        case .trouble(let trouble):
            let words = machine.map { RemoteTroubleText(trouble, machine: $0) } ?? RemoteTroubleText(trouble, name: name, usesOwnKey: false)
            // Agents work inside Aere: none of them goes on where it isn't open.
            let mayStillWork = trouble.triesAgain && trouble != .aereNotOpen
            text = words.title + "." + since + (since.isEmpty ? " " + words.detail : mayStillWork ? " Its agents may still be working." : " " + words.detail)
            next = words.help
        case .off, nil: text = "\(name) isn\u{2019}t connected."; next = .tryAgain
        }
        label.stringValue = text
        help = next ?? .tryAgain
        button.isHidden = next == nil
        button.title = help.title
        button.setAccessibilityLabel(help.title)
        needsLayout = true
    }

    @objc private func pressed() { onHelp?(help) }

    private var buttonWidth: CGFloat { button.isHidden ? 0 : ceil(button.intrinsicContentSize.width) + 12 }

    func height(forWidth width: CGFloat) -> CGFloat { max(40, SettingsText.height(label, max(60, width - 40 - buttonWidth)) + 20) }

    override func layout() {
        super.layout()
        let width = max(60, bounds.width - 40 - buttonWidth), height = SettingsText.height(label, width)
        label.frame = NSRect(x: 20, y: floor((bounds.height - height) / 2), width: width, height: height)
        if !button.isHidden { button.frame = NSRect(x: bounds.width - 20 - buttonWidth + 12, y: floor((bounds.height - 26) / 2), width: buttonWidth - 12, height: 26) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.rowPicked.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.fill(NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }
}

extension RemoteProjectView: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        threadTasksPopover = nil
        threadTasksPopoverView = nil
        threadTasksPill.isExpanded = false
    }
}
