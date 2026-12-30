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
    }

    private(set) var shown: Shown?
    let coordinator = RemoteChatView(isThread: false)
    let thread = RemoteChatView(isThread: true)
    let list = RemoteThreadList(frame: .zero)
    let banner = RemoteBannerView(frame: .zero)
    private let stamp = ProjectIconView(frame: .zero)
    private let nameLabel = NSTextField(labelWithString: "")
    let machineChip = RemoteMachineChip()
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
    var onOpenLink: ((URL) -> Void)?
    var onNotice: ((String) -> Void)?
    /// Something was copied: good news, unlike `onNotice`.
    var onCopied: ((String) -> Void)?
    var onHelp: ((RemoteTroubleText.Help, UUID) -> Void)?
    /// Another thread is open, or none.
    var onThread: (() -> Void)?
    /// The page has nothing to show and goes.
    var onLeave: (() -> Void)?

    static let headerHeight: CGFloat = ProjectPageHeaderView.height
    static let panelWidth: CGFloat = ProjectThreadsPanel.snugWidth
    static let narrow: CGFloat = 760

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.remote.page", label: "Project on another Mac")
        nameLabel.font = AereTheme.nsTitleFont(size: 17, weight: .semibold)
        nameLabel.textColor = AereTheme.Swatch.ink.nsColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        ScribbleLabels.identify(nameLabel, "aere.remote.page.name")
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
        list.onOpen = { [weak self] id in self?.openThread(id) }
        list.onChip = { [weak self] chip in self?.chipPressed(chip) }
        for chat in [coordinator, thread] {
            chat.onOpenThread = { [weak self] id in self?.openThread(id) }
            let works = chat === thread ? threadWorksChip : worksChip
            chat.onMachines = { [weak chat, weak works] machines in works?.show(machines) { chat?.stopWork(on: $0) } }
            chat.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
            chat.onNotice = { [weak self] text in self?.onNotice?(text) }
        }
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
<<<<<<< HEAD
        [coordinator, list, thread, banner, stamp, chatLogo, nameLabel, machineChip, machineIcon, folderButton, threadsButton, terminalButton, screenTab, terminalTab, zoomButton, displaysButton, controlButton, fullButton, backButton, threadLogo, threadLabel, terminal].forEach(addSubview)
=======
        [coordinator, list, thread, banner, stamp, chatLogo, nameLabel, machineChip, worksChip, threadWorksChip, machineIcon, folderButton, threadsButton, terminalButton, backButton, threadLogo, threadLabel, terminal].forEach(addSubview)
>>>>>>> origin/main
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: What it shows

    func show(_ new: Shown?) {
        if new?.project != shown?.project { showsPanelInNarrow = false }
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
    }

    private var link: RemoteMachineLink? { shown.flatMap { RemoteMachines.shared.link($0.machine) } }

    func refresh() {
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
        nameLabel.stringValue = project?.name ?? "This project isn\u{2019}t there any more"
        machineChip.toolTip = "This project\u{2019}s agents and files are on \(name)."
        setAccessibilityLabel("\(nameLabel.stringValue), on \(name)")
        coordinator.show(project == nil ? nil : .init(machine: shown.machine, project: shown.project, chat: project?.coordinator?.id, isCoordinator: true), link: link)
        let open = shown.thread.flatMap { id in project?.threads.first { $0.id == id } }
        thread.show(shown.thread.map { .init(machine: shown.machine, project: shown.project, chat: $0, isCoordinator: false) }, link: link)
        threadLabel.stringValue = open?.title ?? (shown.thread == nil ? "Threads" : "Thread")
        threadLogo.logo = open.flatMap { AgentBrandLogo.forAgent($0.agent) }
        list.show(project?.threads ?? [])
        let waiting = project?.threads.filter { $0.group == "needsYou" }.count ?? 0
        threadsButton.title = waiting > 0 ? "Threads \u{00B7} \(waiting) need you" : "Threads"
        banner.show(link: link, name: name, machine: machine)
        needsLayout = true
        needsDisplay = true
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
    isolated deinit { sources.forEach { $0.0.removeObserver($0.1) } }

    private func terminalScope(_ shown: Shown) -> TerminalPanel.Scope {
        let page = TerminalPanel.Page(machine: shown.machine, id: shown.isPlain ? shown.thread : shown.project)
        guard !shown.isPlain else { return .init(page: page, chats: Set([shown.thread].compactMap { $0 }), chat: shown.thread) }
        let project = link?.project(shown.project), coordinator = project?.coordinator?.id
        return .init(page: page, chats: Set((project?.threads.map(\.id) ?? []) + [coordinator].compactMap { $0 }), chat: shown.thread ?? coordinator, project: shown.project)
    }

    private func refreshTerminal(_ shown: Shown) {
        let has = !shown.isMachine && !shown.isNew
        let machine = shown.machine
        terminalButton.isHidden = !has || !MachineAccess.isOffered(.terminal, by: machine)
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
        coordinator.show(.init(machine: shown.machine, project: shown.project, chat: shown.thread, isCoordinator: false, isNew: shown.isNew), link: link)
        thread.show(nil, link: nil)
        list.show([])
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
    private var panelX: CGFloat { isAlone ? bounds.width : isNarrow ? 0 : bounds.width - Self.panelWidth }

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
        let showsPanel = !isAlone && (!isNarrow || showsPanelInNarrow), showsChat = isAlone || !isNarrow || !showsPanelInNarrow
        let chatRight = isNarrow ? bounds.width : panelX
        stamp.frame = NSRect(x: 20, y: 17, width: 22, height: 22)
        chatLogo.frame = NSRect(x: 21, y: 18, width: 20, height: 20)
        machineIcon.frame = NSRect(x: 18, y: 17, width: 26, height: 23)
        machineIcon.isHidden = !isMachine
        threadsButton.isHidden = isAlone || !isNarrow || showsPanelInNarrow
        folderButton.isHidden = shown?.isNew != true
        let folderWidth = folderButton.isHidden ? 0 : min(220, ceil(folderButton.intrinsicContentSize.width))
        if !folderButton.isHidden { folderButton.frame = NSRect(x: chatRight - 16 - folderWidth, y: 14, width: folderWidth, height: 28) }
        var buttonWidth = threadsButton.isHidden ? folderWidth : ceil(threadsButton.intrinsicContentSize.width)
        if !threadsButton.isHidden { threadsButton.frame = NSRect(x: chatRight - 16 - buttonWidth, y: 15, width: buttonWidth, height: 26) }
        if showsChat, !terminalButton.isHidden {
            let x = chatRight - 14 - (buttonWidth == 0 ? 0 : buttonWidth + 8) - 28
            terminalButton.frame = NSRect(x: x, y: 14, width: 28, height: 28)
            buttonWidth = chatRight - 16 - x
        } else { terminalButton.frame = .zero }
        let room = max(40, chatRight - 52 - 20 - buttonWidth)
        let nameWidth = min(ceil(nameLabel.attributedStringValue.size().width) + 6, room * 0.6)
        nameLabel.frame = NSRect(x: 52, y: 16, width: nameWidth, height: 24)
        machineChip.frame = NSRect(x: 52 + nameWidth + 10, y: 15, width: min(machineChip.intrinsicContentSize.width, max(0, room - nameWidth - 10 - (worksChip.hasMachines ? AgentMachineChip.compactWidth + 6 : 0))), height: RemoteMachineChip.height)
        // (Its place is known before: the name and the machine's chip keep theirs.)
        let worksX = machineChip.frame.maxX + 6, worksRoom = chatRight - 20 - buttonWidth - worksX
        worksChip.isCompact = worksRoom < worksChip.preferredWidth
        worksChip.isHidden = !worksChip.hasMachines || !showsChat || isMachine || worksRoom < AgentMachineChip.compactWidth
        worksChip.frame = NSRect(x: worksX, y: 16, width: worksChip.isCompact ? AgentMachineChip.compactWidth : worksChip.preferredWidth, height: AgentMachineChip.height)
        for view in [nameLabel, machineChip] as [NSView] { view.isHidden = !showsChat || (isMachine && view === machineChip) }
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
        let isThreadOpen = !isAlone && shown?.thread != nil
        backButton.isHidden = !showsPanel || (!isThreadOpen && !isNarrow)
        threadLogo.isHidden = !showsPanel || threadLogo.logo == nil
        threadLabel.isHidden = !showsPanel
        list.isHidden = !showsPanel || isThreadOpen
        thread.isHidden = !showsPanel || !isThreadOpen
        guard showsPanel else { return }
        var x = panelX + 12
        if !backButton.isHidden { backButton.frame = NSRect(x: x, y: 14, width: 28, height: 28); x += 34 }
        if !threadLogo.isHidden { threadLogo.frame = NSRect(x: x, y: 19, width: 18, height: 18); x += 26 }
        threadWorksChip.isCompact = true
        threadWorksChip.isHidden = !threadWorksChip.hasMachines || !showsPanel || !isThreadOpen
        let chipRoom = threadWorksChip.isHidden ? 0 : AgentMachineChip.compactWidth + 6
        threadWorksChip.frame = NSRect(x: bounds.width - 16 - AgentMachineChip.compactWidth, y: 16, width: AgentMachineChip.compactWidth, height: AgentMachineChip.height)
        threadLabel.frame = NSRect(x: x, y: 19, width: max(0, bounds.width - x - 16 - chipRoom), height: 18)
        let panel = NSRect(x: panelX, y: top, width: bounds.width - panelX, height: max(0, bounds.height - top))
        list.frame = panel
        thread.frame = panel
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        if !isNarrow, !isAlone {
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fill(NSRect(x: panelX, y: 0, width: bounds.width - panelX, height: bounds.height))
            ctx.move(to: CGPoint(x: panelX + 0.5, y: 0))
            ctx.addLine(to: CGPoint(x: panelX + 0.5, y: bounds.height))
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
        guard bounds.width > 30, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ScribbleFlat.fill(ctx, face, .card, dark: dark)
        ScribbleFlat.stroke(ctx, face, .inkFaint, width: 1.3, dark: dark)
    }
}

/// The threads of a project on another Mac: the threads panel's own headings and rows, to look at and open.
final class RemoteThreadList: FlippedView {
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let empty = SettingsText.wrapping(ScribbleLabels.body("Threads the coordinator starts show up here.", size: 12.5))
    private(set) var rows: [ProjectThreadsRowView] = []
    private var headings: [ProjectThreadsHeadingView] = []
    private var threads: [RemoteThread] = []
    private var folded: Set<ProjectThreadsModel.Group> = [.resolved]
    /// The person folded or unfolded Resolved.
    private var choseResolved = false
    /// Headings and rows from top to bottom.
    private var pieces: [NSView] = []
    /// The questions whose ring was drawn already.
    private var ringed: Set<String> = []
    var onOpen: ((UUID) -> Void)?
    var onChip: ((ProjectThreadsRowView.Chip) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.remote.page.threadList", label: "Threads")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = document
        empty.alignment = .center
        [scroll, empty].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ threads: [RemoteThread]) {
        guard threads != self.threads || pieces.isEmpty else { return }
        self.threads = threads
        rebuild()
    }

    private func rebuild() {
        pieces.forEach { $0.removeFromSuperview() }
        pieces = []
        var oldRows = rows
        rows = []
        headings = []
        let model = ProjectThreadsModel(rows: threads.map { RemoteIn.row($0, isSelected: false) })
        for group in ProjectThreadsModel.Group.allCases {
            let inGroup = model.rows(in: group)
            guard !inGroup.isEmpty else { continue }
            // Resolved opens by itself when it is all there is, as in the panel here.
            let isFolded = folded.contains(group) && (group != .resolved || choseResolved || model.rows.contains { $0.group != .resolved })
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
                view.configure(row, identifier: "aere.remote.page.row.\(rows.count)", query: "", ring: ring)
                view.onOpen = { [weak self] in self?.onOpen?(row.id.key) }
                view.onChip = { [weak self] chip in self?.onChip?(chip) }
                rows.append(view)
                pieces.append(view)
            }
        }
        pieces.forEach(document.addSubview)
        empty.isHidden = !threads.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = scroll.contentSize.width
        var y: CGFloat = 6
        for piece in pieces {
            let height = (piece as? ProjectThreadsRowView).map { ProjectThreadsRowView.height(for: $0.row, width: width) } ?? ProjectThreadsHeadingView.height
            piece.frame = NSRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 12, scroll.contentSize.height))
        empty.frame = NSRect(x: 30, y: 60, width: max(0, bounds.width - 60), height: 40)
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
