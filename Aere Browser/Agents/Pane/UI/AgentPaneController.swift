//
//  AgentPaneController.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) One browser window's Agent pane: opening / closing it (⇧⌘A, View ▸ Agent Pane, the Command
//  Bar, the monitor's Expand / Take over), the chat it holds, the composer (files from + / ⌘U / paste / drop, a picked
//  selection, the model and options menus), the permission card, Esc, and other agents' sessions as condensed rows.
//  (2026-12-12) Pages the agent works on are tabs in this window's sidebar (marked as the agent's), not a Watch tab in
//  the pane. The chat can also be a tab of its own (full width, `openAsTab`), reopens the last chat where it left off
//  (`AgentPaneLastChat`), and lists the agent's own earlier chats (the history button; the agent lists them, not Aere).
//
//  Rules: a private window has no pane (refused with a page notice); nothing starts until the pane is open AND the
//  person picks an agent; with Agents off the pane only says so; closing the chat, the pane or the window, or turning
//  Agents off, closes the agent's process, revokes its MCP key and closes its session.
//

import AereAgentKit
import AppKit
import Foundation
import UniformTypeIdentifiers
import WebKit

@MainActor
final class AgentPaneController {
    private(set) weak var browser: BrowserWindowController?
    private(set) var view: AgentPaneView?
    /// (Project Spaces, step 1) Every chat of this window, oldest first. They keep working while another is on screen
    /// (and while the pane is put away); idle ones rest.
    private(set) var chats: [AgentPaneChat] = []
    /// The chat on screen (nil: the agent picker, for a new chat).
    private(set) var chat: AgentPaneChat?
    /// (Project Spaces, step 1) Chats one window holds at most.
    static var maxChats = 8
    /// (Project Spaces, step 1) Where the next chat works (the picker's "Work in").
    private(set) var nextWorkplace: AgentChatWorkplace = .none
    /// What the picker found out about its folder (a git project, a plain folder, no git).
    private var nextFolderKind: AgentWorktrees.FolderKind?
    private var folderCheckGeneration = 0
    /// (Project Spaces, step 2) The project Space whose folder the picker shows (nil: an ordinary Space's).
    private var pickerProjectSpaceID: UUID?
    /// The project folder the picker was set to for `pickerProjectSpaceID` (a changed folder shows again).
    private var pickerProjectFolder: URL?
    private(set) var chipsOn: Set<AgentPaneChipKind> = []
    /// Text picked on a page with the selection popup's agent button, sent with the next message.
    private(set) var pickedSelection: AgentPanePickedSelection?
    /// (2026-12-12) The chat is a tab of the window (full width) instead of beside the page.
    private(set) var isInTab = false
    /// (Project Spaces "Flip side") The chat fills the window because a project's Agents side asked for it (the "desk"),
    /// not because the person placed it as a tab: where the pane opens next time is unchanged, and leaving the Agents
    /// side puts it away.
    private(set) var isDesk = false
    /// The desk took the chat from beside the page: leaving the Agents side puts it back there (not away).
    private var deskWasBeside = false
    /// The last chat was offered for reopening once since the pane opened (New Chat then shows the picker).
    private var offeredLastChat = false
    /// The agent's earlier chats listed in the history menu (menu row id → the chat).
    private var historyRows: [String: AgentChatSessionSummary] = [:]
    private var historyPage: AgentChatSessionPage?
    private var historyError: String?
    private var historyLoading = false
    /// Bumped by every load and every reset, so a late answer for an earlier chat is dropped.
    private var historyGeneration = 0
    private var externalRows: [AgentSessionID: AgentPaneExternalRow] = [:]
    private var externalHistory: [AgentSessionID: [String]] = [:]
    private var nextExternalIndex = 0
    private var observers: [NSObjectProtocol] = []
    private var statusTimer: Timer?
    private var isSending = false
    private var choicesGeneration = 0

    // Counters (tests).
    private(set) var refusedOpens = 0
    private(set) var sentMessages = 0
    private(set) var escCancels = 0

    init(browser: BrowserWindowController) {
        self.browser = browser
        Self.register(self)
    }

    // MARK: Registry

    private struct Weak { weak var controller: AgentPaneController? }
    private static var controllers: [Weak] = []

    static var all: [AgentPaneController] {
        controllers = controllers.filter { $0.controller != nil }
        return controllers.compactMap(\.controller)
    }

    private static func register(_ controller: AgentPaneController) {
        controllers = controllers.filter { $0.controller != nil }
        controllers.append(Weak(controller: controller))
    }

    /// The pane controller of the window whose chat owns `session`.
    static func owner(of session: AgentSessionID) -> AgentPaneController? {
        all.first { controller in controller.chats.contains { $0.openSessionID == session } }
    }

    // MARK: Open / close

    var isOpen: Bool { view != nil && (isInTab || browser?.rootView.agentPane === view) }

    /// ⇧⌘A / View ▸ Agent Pane / the Command Bar / the sidebar footer's Agent button. A chat that is a tab is shown
    /// (or, when it is already in front, the page under it comes back).
    func toggle() {
        if isInTab, let browser {
            if browser.isShowingAgentChat { browser.leaveAgentChatTab() } else { browser.showAgentChatTab() }
            return
        }
        if isOpen { putAway(animated: true) } else { open(animated: true) }
    }

    /// Whether another window's chat has the agent session `id`, or is starting on it.
    static func sessionInUse(_ id: String, besides me: AgentPaneController) -> Bool {
        all.contains { other in other !== me && other.chatHolding(id) != nil }
    }

    /// This window's chat that holds the agent session `id` (starting on it, live, or resting with it).
    func chatHolding(_ id: String) -> AgentPaneChat? {
        chats.first { chat in
            // (Review) Only a chat that is starting, live or resting holds its session; a failed or closed one doesn't.
            switch chat.phase {
            case .idle, .starting, .ready, .waiting, .running, .resting: break
            case .failed, .closed: return false
            }
            return chat.agentSessionID == id || (chat.agentSessionID == nil && chat.resume?.id == id)
        }
    }

    /// Where the chat opened last (`side` / `tab`), kept for the next time.
    static let placementKey = "aere.agentPane.placement"

    /// Opens the pane (refused in a private window). Returns false when refused.
    @discardableResult
    func open(animated: Bool, asDesk: Bool = false) -> Bool {
        guard let browser else { return false }
        guard !browser.isIncognito else {
            refusedOpens += 1
            browser.rootView.pageNotice.show("The Agent pane isn't available in private windows.", kind: .problem)
            return false
        }
        if isOpen {
            if isInTab, !browser.isShowingAgentChat { browser.showAgentChatTab() }
            return true
        }
        let pane = view ?? makeView()
        view = pane
        AgentPaneButton.noteOpened()
        startObserving()
        let placedAsTab = AereSettings.shared.defaults.string(forKey: Self.placementKey) == "tab"
        if placedAsTab || asDesk {
            isInTab = true
            isDesk = asDesk && !placedAsTab
            deskWasBeside = false
            pane.isInTab = true
            browser.rootView.sidebar.agentButton.isPaneOpen = true
            browser.showAgentChatTab()
        } else {
            let root = browser.rootView
            root.agentPaneWidth = AereSettings.shared.agentPaneWidth
            root.setAgentPane(pane, animated: animated)
            root.sidebar.agentButton.isPaneOpen = true
        }
        refreshAll()
        return true
    }

    /// (2026-12-12) The chat becomes a tab of this window (its row at the top of Today, full width in the page card).
    /// The chat goes on; nothing restarts.
    func openAsTab(remember: Bool = true) {
        guard let browser, let pane = view, !isInTab else { return }
        if pane.window.map({ $0.firstResponder.map { ($0 as? NSView)?.isDescendant(of: pane) ?? false } ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        // No slide-out: the same view moves into the page card right away, and a landing motion would take it out again.
        browser.rootView.setAgentPane(nil, animated: false)
        isInTab = true
        pane.isInTab = true
        if remember {
            AereSettings.shared.defaults.set("tab", forKey: Self.placementKey)
        } else {
            isDesk = true
            deskWasBeside = true
        }
        browser.showAgentChatTab()
    }

    /// (Flip side) A project's Agents side shows a thread: the chat fills the page card (as a tab does), wherever the
    /// pane is placed otherwise. Opens the pane if it is closed; a chat already in a tab just comes to the front.
    func openAsDesk() {
        guard let browser else { return }
        if !isOpen {
            open(animated: false, asDesk: true)
        } else if !isInTab {
            openAsTab(remember: false)
        } else if !browser.isShowingAgentChat {
            browser.showAgentChatTab()
        }
    }

    /// (Flip side) The Agents side was left (the Tabs side, another Space): a chat shown there goes away (it keeps
    /// working; its thread's row brings it back). A chat the person placed as a tab stays.
    func leaveDesk() {
        guard isDesk else { return }
        guard deskWasBeside, let browser, let pane = view else { return dismissView(animated: false) }
        // (Review) The pane was open beside the page before the desk took it: it goes back there.
        isInTab = false
        isDesk = false
        deskWasBeside = false
        pane.isInTab = false
        if browser.window?.firstResponder.map({ ($0 as? NSView)?.isDescendant(of: pane) ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        browser.removeAgentChatTab()
        let root = browser.rootView
        root.agentPaneWidth = AereSettings.shared.agentPaneWidth
        root.setAgentPane(pane, animated: false)
    }

    /// (2026-12-12) The chat goes back beside the page; its tab row goes away. The chat goes on.
    func moveToSide() {
        guard let browser, let pane = view, isInTab else { return }
        isInTab = false
        isDesk = false
        deskWasBeside = false
        pane.isInTab = false
        AereSettings.shared.defaults.removeObject(forKey: Self.placementKey)
        browser.removeAgentChatTab()
        let root = browser.rootView
        root.agentPaneWidth = AereSettings.shared.agentPaneWidth
        root.setAgentPane(pane, animated: true)
        focusComposer()
    }

    /// The chat's tab row title: the agent's name, or "Agent" before one is picked.
    var tabTitle: String { chat?.choice.displayName ?? "Agent" }

    /// (Project Spaces, step 1) The pane's × and ⇧⌘A: chats that were talked in stay (they keep working, and rest when
    /// idle); empty ones end. With none left this is `close`.
    func putAway(animated: Bool) {
        for chat in chats where chat.isDisposableWhenEmpty { closeChat(chat, ask: false, reselect: false) }
        guard !chats.isEmpty else { return close(animated: animated) }
        if chat == nil || !chats.contains(where: { $0 === chat }) { chat = chats.last }
        dismissView(animated: animated)
    }

    /// Opens the pane on the agent picker for a new chat (a project's +): the saved last chat isn't reopened by itself,
    /// so the new chat is a thread of the project rather than the old chat in its old folder. (Play-test, 2026-12-13)
    func openForNewChat(animated: Bool) {
        offeredLastChat = true
        if !isOpen { open(animated: animated) }
        offeredLastChat = true
        select(nil)
    }

    /// Puts the focus in the message field (when the chat shows one).
    func focusComposer() {
        guard let pane = view, pane.mode == .chat, pane.window != nil else { return }
        browserWindowFocus(pane.composer)
    }

    /// Closes the pane and ends its chats (the agents' processes, keys and sessions).
    func close(animated: Bool) {
        endAllChats()
        dismissView(animated: animated)
    }

    /// Takes the pane away (the chats stay as they are).
    private func dismissView(animated: Bool) {
        guard let browser, view != nil else { return }
        stopObserving()
        if let pane = view, browser.window?.firstResponder.map({ ($0 as? NSView)?.isDescendant(of: pane) ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        if isInTab {
            isInTab = false
            isDesk = false
            deskWasBeside = false
            view?.isInTab = false
            view?.removeFromSuperview()
            browser.removeAgentChatTab()
        } else {
            browser.rootView.setAgentPane(nil, animated: animated)
        }
        browser.rootView.sidebar.agentButton.isPaneOpen = false
        view = nil
        externalRows = [:]
        nextExternalIndex = 0
        offeredLastChat = false
        resetHistory()
    }

    private func resetHistory() {
        historyPage = nil
        historyError = nil
        historyLoading = false
        historyGeneration += 1
    }

    /// The window is closing: no animation, everything ends.
    func windowWillClose() {
        close(animated: false)
    }

    private func makeView() -> AgentPaneView {
        let pane = AgentPaneView(frame: .zero)
        pane.closeButton.target = self
        pane.closeButton.action = #selector(closePressed)
        pane.turnOnButton.target = self
        pane.turnOnButton.action = #selector(turnOnPressed)
        pane.newChatButton.target = self
        pane.newChatButton.action = #selector(newChatPressed)
        pane.historyButton.target = self
        pane.historyButton.action = #selector(historyPressed)
        pane.placementButton.target = self
        pane.placementButton.action = #selector(placementPressed)
        pane.sendButton.target = self
        pane.sendButton.action = #selector(sendPressed)
        pane.stopButton.target = self
        pane.stopButton.action = #selector(stopPressed)
        let card = pane.composerCard
        card.addButton.target = self
        card.addButton.action = #selector(addPressed)
        card.modelButton.target = self
        card.modelButton.action = #selector(modelPressed)
        card.optionsButton.target = self
        card.optionsButton.action = #selector(optionsPressed)
        card.permissionButton.target = self
        card.permissionButton.action = #selector(permissionsPressed)
        card.onRemoveFile = { [weak self] id in
            self?.chat?.attachments.remove(id)
            self?.refreshChips()
        }
        card.onRemoveToken = { [weak self] kind in
            self?.chipsOn.remove(kind)
            if kind == .selection { self?.pickedSelection = nil }
            self?.refreshChips()
        }
        pane.composer.onSubmit = { [weak self] in self?.sendFromComposer() }
        pane.composer.onAttachShortcut = { [weak self] in self?.chooseFiles() }
        pane.composer.onPasteFiles = { [weak self] board in self?.attach(from: board) ?? false }
        pane.onDropFiles = { [weak self] board in self?.attach(from: board) ?? false }
        pane.onMenuClosed = { [weak self] in self?.openMenuName = nil }
        pane.composer.delegate = composerDelegate
        composerDelegate.onChange = { [weak self, weak pane] in
            pane?.composerDidChange()
            self?.refreshCommandMenu()
        }
        pane.empty.onSuggestion = { [weak self] prompt in self?.sendSuggestion(prompt) }
        // (Project Spaces, step 1) The chat strip, the folder line and "Work in".
        pane.chatStrip.onSelect = { [weak self] index in self?.selectChat(at: index) }
        pane.chatStrip.onMore = { [weak self] in self?.openChatsMenu() }
        pane.chatStrip.onClose = { [weak self] in self?.closeChatPressed() }
        pane.workplaceButton.target = self
        pane.workplaceButton.action = #selector(workplacePressed)
        let picker = pane.workplacePicker
        for (button, action) in [(picker.folderButton, #selector(workInPressed)), (picker.ownCopyButton, #selector(ownCopyPressed)),
                                 (picker.sameFolderButton, #selector(sameFolderPressed)),
                                 (picker.installToolsButton, #selector(installToolsPressed))] {
            button.target = self
            button.action = action
        }
        pane.transcript.onOpenLink = { [weak self] url in self?.openLink(url) }
        return pane
    }

    private let composerDelegate = ComposerDelegate()

    private final class ComposerDelegate: NSObject, NSTextViewDelegate {
        var onChange: (() -> Void)?
        func textDidChange(_ notification: Notification) { onChange?() }
    }

    @objc private func closePressed() { putAway(animated: true) }

    /// (2026-12-11) The off note's "Turn on Agents": the same switch as Settings ▸ Agents. The pane follows through
    /// `agentsEnabledChanged` (the chooser appears).
    @objc private func turnOnPressed() {
        AereSettings.shared.setAgentsEnabled(true)
        refreshAll()
    }

    /// (Project Spaces, step 1) New Chat: the picker for another chat. The chat on screen goes on in the strip (an
    /// empty one that isn't doing anything ends, as before).
    @objc private func newChatPressed() {
        offeredLastChat = true
        if let chat, chat.isDisposableWhenEmpty { closeChat(chat, ask: false, reselect: false) }
        select(nil)
    }

    @objc private func placementPressed() {
        if isInTab { moveToSide() } else { openAsTab() }
    }

    @objc private func historyPressed() { toggleMenu("history") }

    // MARK: Observing

    private func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AgentMonitorCenter.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSessions()
                self?.refreshPhase()
            }
        })
        observers.append(center.addObserver(forName: AgentSessionDirectory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSessions() }
        })
        // (Project Spaces, step 1) A slot freed or memory got tight: the waiting chats' places in line change.
        observers.append(center.addObserver(forName: AgentRunSlots.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPhase() }
        })
        observers.append(center.addObserver(forName: AgentSession.currentTabDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSessions() }
        })
        observers.append(center.addObserver(forName: AereSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshChips()
                self?.followSharedWidth()
            }
        })
    }

    /// (#1745) One width for every window: another window's drag or double click (the shared setting) moves this pane
    /// too (it used to change only when the pane was opened again). Not during this window's own drag.
    private func followSharedWidth() {
        guard isOpen, let root = browser?.rootView, !root.agentPaneDivider.isDragging else { return }
        root.agentPaneWidth = AereSettings.shared.agentPaneWidth
    }

    private func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        statusTimer?.invalidate()
        statusTimer = nil
    }

    // MARK: State → view

    /// Agents switched on / off (from `AgentPaneFeature`).
    func agentsEnabledChanged(_ on: Bool) {
        if !on { endAllChats() }
        if isOpen { refreshAll() }
    }

    func refreshAll() {
        guard let pane = view else { return }
        if !AereSettings.shared.agentsEnabled {
            pane.mode = .unavailable
            pane.offersTurnOn = true
            pane.unavailableLabel.stringValue = "Agents are switched off. Turn them on to chat with a coding agent (Claude Code, Codex, Antigravity or Copilot) here. It's the same switch as Settings ▸ AI Agents ▸ Let AI agents use Aere."
            pane.titleLabel.stringValue = "Agent"
            pane.headerLogo.logo = nil
            pane.statusLabel.stringValue = "off"
            pane.setExternalRows([])
            pane.showsChatStrip = false
            refreshChips()
            return
        }
        pane.offersTurnOn = false
        if let chat {
            pane.mode = .chat
            pane.titleLabel.stringValue = chat.choice.displayName
            pane.headerLogo.logo = AgentBrandLogo.forAgent(chat.choice.kind.rawValue)
            pane.transcript.reload(chat.entries, chat: ObjectIdentifier(chat))
            pane.plan.show(chat.plan)
            refreshEmpty()
            // (Play-test) A pane made again (put away, then reopened by a thread's row or the answer card) shows the
            // question its chat is waiting on: without this the chat said "waiting for you" with nothing to answer.
            showPermissionCard()
        } else {
            pane.mode = .chooser
            pane.titleLabel.stringValue = "Agent"
            pane.headerLogo.logo = nil
            refreshWorkplacePicker()
            loadChoices()
        }
        refreshStrip()
        browser?.agentChatTabTitleChanged()
        refreshPhase()
        refreshChips()
        refreshSessions()
    }

    private func loadChoices() {
        choicesGeneration += 1
        let generation = choicesGeneration
        if let override = AgentPaneServices.testChoicesOverride {
            applyChoices(override)
            return
        }
        guard let launcher = AgentPaneServices.launcher else {
            applyChoices([])
            return
        }
        Task { [weak self] in
            let list = await launcher.choices()
            // (2026-12-13, agent lists) The roster's states (the connector's too), so the rows say what Settings says.
            let listings = await AereAgentRoster.load(choices: list)
            guard let self, self.choicesGeneration == generation else { return }
            AereAgentRoster.lastSeen = listings
            self.applyChoices(list, listings: listings)
        }
    }

    /// `listings`: the roster with its states; nil merges `list` alone (no connector state).
    private func applyChoices(_ list: [AgentPaneAgentChoice], listings: [AereAgentListing]? = nil) {
        guard let pane = view else { return }
        // (2026-12-12) Opening the pane goes back to the last chat where it left off (once per opening; New Chat then
        // shows the picker), when its agent is still here.
        if !offeredLastChat, chat == nil, chats.isEmpty, settingUp == nil {
            offeredLastChat = true
            // Never a second process on a session another window's chat is using.
            if let last = AgentPaneLastChat.load(), let choice = list.first(where: { $0.kind == last.kind }), choice.isAvailable,
               !Self.sessionInUse(last.sessionID, besides: self) {
                startChat(choice, resume: last.resume, resumeIsLastChat: true)
                return
            }
        }
        let listings = listings ?? AereAgentRoster.mergeWithLastStatuses(list)
        pane.setChoices(list, listings: listings, last: chooserLast(in: list), signedOut: AgentPaneSignInMemory.load(), target: self,
                        action: #selector(agentPicked(_:)), resumeAction: #selector(resumeLastPicked(_:)))
        if let settingUp, let name = list.first(where: { $0.kind == settingUp })?.displayName {
            pane.setChoiceNote(settingUp, settingUpNote ?? "Setting up \(name)… this can take a minute.", buttonEnabled: false)
        }
        if list.isEmpty, chat == nil, pane.mode == .chooser {
            pane.statusLabel.stringValue = "no agents found"
        }
    }

    private func refreshPhase() {
        guard let pane = view else { return }
        let running = chat?.isRunning ?? false
        if wasRunning, !running, wasRunningChat === chat, let id = chat?.openSessionID {
            // The turn ended: the agent's tab stops saying it is browsing until the next call.
            AgentSessionManager.shared.sessions[id]?.setIdle(true)
        }
        wasRunning = running
        wasRunningChat = chat
        pane.isTurnRunning = chat?.isBusy ?? false
        pane.workplaceLine = chat?.workplace.line
        let name = chat?.choice.displayName ?? "the agent"
        switch chat?.phase {
        case nil: pane.statusLabel.stringValue = AereSettings.shared.agentsEnabled ? "choose an agent" : "off"
        case .idle, .starting:
            pane.statusLabel.stringValue = chat?.startingNote ?? "starting…"
            pane.composer.placeholder = "Starting \(name)…"
        case .ready:
            pane.statusLabel.stringValue = "ready"
            pane.composer.placeholder = "Ask \(name)…"
        case .waiting:
            pane.statusLabel.stringValue = AgentRunSlots.shared.isUnderPressure ? "waiting for memory" : "waiting for a free slot"
            pane.composer.placeholder = "Your message starts as soon as a slot is free…"
        case .resting:
            pane.statusLabel.stringValue = "resting"
            pane.composer.placeholder = "Ask \(name)… it picks up where it left off"
        case .running where isWaitingForYou:
            pane.statusLabel.stringValue = "waiting for you"
            pane.composer.placeholder = "Answer the card to let \(name) go on…"
        case .running:
            pane.statusLabel.stringValue = "working · \(Self.elapsed(chat?.turnStartedAt))"
            pane.composer.placeholder = "Steer \(name) after this turn…"
        case .failed(let why):
            pane.statusLabel.stringValue = AgentAttentionCaption.singleLine(why, limit: 60)
            pane.composer.placeholder = "Start a new chat to try again"
        case .closed:
            pane.statusLabel.stringValue = "ended"
        }
        pane.statusLabel.setAccessibilityValue(statusValue)
        pane.offersHistory = chat?.canListSessions ?? false
        pane.sendButton.isEnabled = chat?.phase == .ready || chat?.phase == .resting
        refreshWorking()
        refreshEmpty()
        refreshStrip()
        let ticking = running || chats.contains { $0.isRunning }
        if ticking, statusTimer == nil {
            statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPhase() }
            }
        } else if !ticking {
            statusTimer?.invalidate()
            statusTimer = nil
        }
    }

    private var wasRunning = false
    private weak var wasRunningChat: AgentPaneChat?
    /// The chats the open "Chats in this window" menu lists, in its order (a chat closing meanwhile doesn't shift a pick).
    private var chatsMenuChats: [AgentPaneChat] = []

    /// The chat's turn is held on the person: a site permission or download card (or a hand-off) waits for an answer.
    var isWaitingForYou: Bool {
        guard let chat, chat.isRunning, let id = chat.openSessionID else { return false }
        return AgentMonitorCenter.shared.entry(for: id)?.state.needsUser ?? false
    }

    /// The header's elapsed-time timer runs (tests: only during a turn).
    var isTicking: Bool { statusTimer != nil }
    /// Notification observers held (tests: none while the pane is closed).
    var isObserving: Bool { !observers.isEmpty }

    /// The status as one word (tests): off, choose, starting, ready, running, failed, ended.
    var statusValue: String {
        guard AereSettings.shared.agentsEnabled else { return "off" }
        switch chat?.phase {
        case nil: return "choose"
        case .idle, .starting: return "starting"
        case .ready: return "ready"
        case .waiting: return "waiting"
        case .resting: return "resting"
        case .running: return "running"
        case .failed: return "failed"
        case .closed: return "ended"
        }
    }

    static func elapsed(_ start: Date?) -> String {
        guard let start else { return "0:00" }
        let seconds = max(0, Int(Date().timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Chats

    @objc private func agentPicked(_ sender: ScribbleNSButton) {
        guard let pane = view, let match = pane.chooserButtons.first(where: { $0.button === sender }) else { return }
        if match.choice.needsSetup, !match.choice.isAvailable {
            setUpAndStart(match.choice)
            return
        }
        guard match.choice.isAvailable else { return }
        // (2026-12-13) "Signed out" is only what the row says: pressing it starts the chat, and if the agent still isn't
        // signed in, the chat's own failure opens its sign-in and says so.
        startChat(match.choice)
    }

    /// "Keep going": reopens the last chat with the agent on the chooser's big card.
    @objc private func resumeLastPicked(_ sender: ScribbleNSButton) {
        guard let pane = view, let last = AgentPaneLastChat.load(),
              let choice = pane.chooserButtons.first(where: { $0.choice.kind == last.kind })?.choice, choice.isAvailable,
              !Self.sessionInUse(last.sessionID, besides: self) else { return }
        // Already open in this window: go to it rather than start a second agent on the same session.
        if let open = chatHolding(last.sessionID) {
            select(open)
            return
        }
        startChat(choice, resume: last.resume)
    }

    /// The chooser's big card: the agent whose chat started last, when it's still here.
    private func chooserLast(in list: [AgentPaneAgentChoice]) -> AgentPaneChooserLast? {
        let lastChat = AgentPaneLastChat.load()
        guard let kind = AgentPaneLastAgent.load() ?? lastChat?.kind, list.contains(where: { $0.kind == kind && $0.isAvailable })
        else { return nil }
        guard let lastChat, lastChat.kind == kind else {
            return AgentPaneChooserLast(kind: kind, detail: "You used it last time.", canResume: false)
        }
        let canResume = !Self.sessionInUse(lastChat.sessionID, besides: self)  // open here: "Keep going" goes to it
        return AgentPaneChooserLast(kind: kind, detail: Self.lastChatLine(lastChat), canResume: canResume)
    }

    /// "Last chat: “Fix the login form” · 2 h ago" (the parts it knows).
    static func lastChatLine(_ last: AgentPaneLastChat, now: Date = Date()) -> String {
        var line = "Your last chat"
        if let title = last.title.map({ AgentAttentionCaption.singleLine($0, limit: 60) }), !title.isEmpty {
            line = "Last chat: \u{201C}\(title)\u{201D}"
        }
        if let saved = last.savedAt {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            let seconds = now.timeIntervalSince(saved)
            line += " · " + (seconds < 60 ? "just now" : formatter.localizedString(for: saved, relativeTo: now))
        }
        return line
    }

    /// The agent being set up right now (tests).
    private(set) var settingUp: AgentPaneAgentKind?

    /// (Agent setup) One press: sets the agent up (installs it, or Claude Code's chat adapter, and Node.js when the Mac
    /// has none new enough), then starts the chat. Progress shows under the button in plain words; a failure stays there
    /// in one sentence, and the button can be pressed again.
    func setUpAndStart(_ choice: AgentPaneAgentChoice) {
        guard settingUp == nil, AereSettings.shared.agentsEnabled, let launcher = AgentPaneServices.launcher else { return }
        settingUp = choice.kind
        let first = choice.setupInstallsAgent ? "Installing \(choice.displayName)… this can take a few minutes."
            : "Setting up \(choice.displayName)… this can take a minute."
        settingUpNote = first
        view?.setChoiceNote(choice.kind, first, buttonEnabled: false)
        view?.statusLabel.stringValue = choice.setupInstallsAgent ? "installing…" : "setting up…"
        Task { [weak self] in
            var failure: String?
            do {
                try await launcher.setUp(choice.kind) { [weak self] line in
                    guard let self, self.settingUp == choice.kind else { return }
                    self.settingUpNote = line
                    self.view?.setChoiceNote(choice.kind, line, buttonEnabled: false)
                }
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription
            }
            guard let self else { return }
            self.settingUp = nil
            self.settingUpNote = nil
            guard AereSettings.shared.agentsEnabled, self.chat == nil else { return }
            if let failure {
                self.view?.setChoiceNote(choice.kind, failure, buttonEnabled: true)
                self.refreshPhase()
                return
            }
            self.choicesGeneration += 1
            let generation = self.choicesGeneration
            let list = await launcher.choices()
            let listings = await AereAgentRoster.load(choices: list)
            guard self.chat == nil, self.choicesGeneration == generation else { return }
            AereAgentRoster.lastSeen = listings
            self.applyChoices(list, listings: listings)
            let now = list.first { $0.kind == choice.kind }
            if let now, now.isAvailable {
                self.startChat(now)
            } else if let now, !now.needsSetup, let reason = now.unavailableReason {
                // Installed, but something only the person can give is still missing.
                self.view?.setChoiceNote(choice.kind, "\(choice.displayName) is installed. \(reason).", buttonEnabled: false)
                self.refreshPhase()
            } else {
                self.view?.setChoiceNote(choice.kind, "Setup finished, but \(choice.displayName) still couldn't be found. Try again.",
                                         buttonEnabled: true)
                self.refreshPhase()
            }
        }
    }

    /// The progress line under the button of the agent being set up.
    private(set) var settingUpNote: String?

    /// Starts a chat with `choice` and shows it. (Project Spaces, step 1) Other chats of this window go on; an empty
    /// chat on screen that isn't doing anything gives way. `workplace`: where it works (nil: the picker's "Work in" for
    /// a new chat, or the reopened session's own folder).
    /// `resumeIsLastChat`: `resume` is the saved last chat, reopened on its own (a stale one quietly starts a new chat).
    @discardableResult
    func startChat(_ choice: AgentPaneAgentChoice, model: String? = nil, resume: AgentPaneResume? = nil,
                   resumeIsLastChat: Bool = false, workplace: AgentChatWorkplace? = nil,
                   project: AgentProjectStart? = nil, shows: Bool = true) -> AgentPaneChat? {
        // (Review) Never a Lead or a project's thread, or a chat with messages waiting to go.
        if shows, let current = chat, current.isDisposableWhenEmpty, current.projectSpaceID == nil {
            closeChat(current, ask: false, reselect: false)
        }
        offeredLastChat = true
        guard chats.count < Self.maxChats else {
            browser?.rootView.pageNotice.show("A window holds \(Self.maxChats) chats at most. Close one to start another.", kind: .problem)
            return nil
        }
        // (Project Spaces, step 2) A new chat in a project Space is a thread of the project: it works in the project's
        // folder, or (a git project, unless the picker says "In this folder") its own copy of it.
        if project == nil, resume == nil, workplace == nil, let space = browser?.currentSpace, let folder = space.projectFolder,
           AgentWorkplaceMemory.isFolder(folder.path) {
            // The picker's "In this folder" counts once it knows the folder (while it still looks, the project's default).
            let picked = workplacePickerIsChecking || pickerProjectSpaceID != space.id ? nil : nextWorkplace
            let start = AgentProjectStart(spaceID: space.id)
            Task { [weak self] in
                var (place, notice) = await ProjectSpaces.workplaceSaying(for: folder, ownCopy: picked?.mode != .sameFolder)
                if let picked, picked.mode == .sameFolder, let pickedFolder = picked.folder {
                    place = .sameFolder(pickedFolder)
                    notice = nil
                }
                if self?.startChat(choice, model: model, workplace: place, project: start, shows: shows) != nil, let notice {
                    self?.browser?.rootView.pageNotice.show(notice, kind: .info)
                }
            }
            return nil
        }
        // (Review) The picker still shows a project's folder after a switch to an ordinary Space: go back to the
        // remembered folder first, so a chat here never works in the project without being one of its threads.
        if workplace == nil, resume == nil { leaveProjectFolderOutsideProjects() }
        // (Review) Picked while "Work in" is still looking at its folder: wait for the answer, so a chat meant to have
        // its own copy never starts in the project itself. (The mode is remembered only when the person presses it.)
        if workplace == nil, resume == nil, workplacePickerIsChecking, let folder = nextWorkplace.folder {
            let wanted = AgentWorkplaceMemory.mode
            Task { [weak self] in
                let kind = await AgentWorktrees.kind(of: folder)
                guard let self else { return }
                var place = AgentChatWorkplace.sameFolder(folder)
                if case .project(let root) = kind, wanted == .ownCopy { place = .ownCopy(of: root) }
                self.startChat(choice, model: model, workplace: place, project: project, shows: shows)
            }
            return nil
        }
        let place = workplace ?? (resume != nil ? Self.workplace(forResumedFolder: resume?.cwd) : nextWorkplace)
        let chat = AgentPaneChat(choice: choice, model: model ?? choice.models.first, resume: resume,
                                 resumeIsLastChat: resumeIsLastChat, workplace: place)
        chat.homeWindow = browser
        if let project {
            chat.projectSpaceID = project.spaceID
            chat.isLead = project.isLead
            chat.startedByLead = project.startedByLead
            if !project.isLead { chat.projectThreadNumber = ProjectSpaces.nextThreadNumber(in: project.spaceID) }
            if let first = project.firstMessage { chat.deliver(first.text, from: first.from) }
        }
        chat.isOnScreen = { [weak self, weak chat] in
            guard let self, let chat else { return false }
            return chat === self.chat && self.isOpen && (self.browser?.window?.isVisible ?? false)
                && (!self.isInTab || (self.browser?.isShowingAgentChat ?? false))
        }
        chats.append(chat)
        chat.onChange = { [weak self, weak chat] change in
            guard let self, let chat else { return }
            if chat === self.chat { self.chatChanged(change) } else { self.otherChatChanged(chat, change) }
            if case .phase = change { ProjectSpaces.changed() } else if case .permission = change { ProjectSpaces.changed() }
        }
        if shows {
            select(chat)
            view.map { browserWindowFocus($0.composer) }
        } else {
            refreshStrip()
        }
        ProjectSpaces.changed()
        Task { await chat.start() }
        return chat
    }

    /// (Project Spaces, step 2) Shows `chat` in this window's pane (opening it, or its tab), waking it if it rests.
    func show(_ chat: AgentPaneChat) {
        guard chats.contains(where: { $0 === chat }) else { return }
        if isInTab, let browser {
            if !browser.isShowingAgentChat { browser.showAgentChatTab() }
        } else if !isOpen {
            open(animated: true)
        }
        if chat !== self.chat { select(chat) }
        chat.markSeen()
        if chat.phase == .resting { chat.wake() }
        focusComposer()
    }

    /// A reopened session works where it ran: its folder when that is a real one (not an Aere chat's temporary folder).
    /// (Playtest) A chat's own copy that was removed when it closed is made again at the same path (the agent keeps the
    /// session under that folder: anywhere else Claude Code answers "Resource not found").
    static func workplace(forResumedFolder cwd: String?) -> AgentChatWorkplace {
        if let cwd, cwd.hasPrefix("/"), !AgentWorkplaceMemory.isFolder(cwd) {
            let copy = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
            guard AgentWorktrees.isAereCopy(copy), !FileManager.default.fileExists(atPath: copy.path),
                  let project = AgentWorkplaceMemory.project(ofCopy: copy) else { return .none }
            var place = AgentChatWorkplace.ownCopy(of: project)
            place.remakeCopyAt = copy
            return place
        }
        guard let cwd, AgentWorkplaceMemory.isFolder(cwd) else { return .none }
        let url = URL(fileURLWithPath: cwd, isDirectory: true)
        if AgentChatResumeFolder.isAereChatFolder(url.standardizedFileURL) { return .none }
        return .sameFolder(url)
    }

    /// (Project Spaces, step 1) Shows `chat` (nil: the agent picker for a new chat). A resting chat stays resting until
    /// the person picks it in the strip or sends it a message.
    func select(_ chat: AgentPaneChat?) {
        if let chat, !chats.contains(where: { $0 === chat }) { return }
        let changed = chat !== self.chat
        self.chat = chat
        if changed {
            chipsOn = pickedSelection != nil && chat != nil ? [.selection] : []
            resetHistory()
            view?.closeMenu()
            view?.setPermissionCard(nil)
            view?.plan.show(chat?.plan ?? [])
            view?.transcript.setWorking(phrase: nil, seconds: nil)
            view?.composerCard.setFiles(chat?.attachments.pending ?? [])
        }
        refreshAll()
        showPermissionCard()
        if let chat, isOpen { chat.markSeen() }
        ProjectSpaces.changed()
    }

    /// A chip in the strip was pressed: that chat shows; a resting one picks up where it left off.
    func selectChat(at index: Int) {
        guard chats.indices.contains(index) else { return }
        let picked = chats[index]
        select(picked)
        if picked.phase == .resting { picked.wake() }
        focusComposer()
    }

    private func browserWindowFocus(_ view: NSView) {
        guard let window = browser?.window else { return }
        window.makeFirstResponder(view)
    }

    /// Ends the chat on screen (idempotent); the picker shows (or, with other chats, the newest of them).
    func endChat() {
        guard let chat else { return }
        closeChat(chat, ask: false)
    }

    /// (Project Spaces, step 1) Ends one chat: its process, key and session; its own copy goes when nothing in it
    /// changed (`ask`: the person is asked about uncommitted changes, else the copy is kept).
    func closeChat(_ chat: AgentPaneChat, ask: Bool, reselect: Bool = true) {
        guard let index = chats.firstIndex(where: { $0 === chat }) else { return }
        chats.remove(at: index)
        chat.onChange = nil
        chat.close()
        finishWorkplace(of: chat, ask: ask)
        if chat === self.chat {
            self.chat = nil
            // (#1748) The header's clock stops with the chat: with Agents switched off mid-turn `refreshAll` returns
            // before `refreshPhase`, and the 1 s timer used to tick on in an idle pane.
            statusTimer?.invalidate()
            statusTimer = nil
            view?.setPermissionCard(nil)
            view?.isTurnRunning = false
            view?.plan.show([])
            view?.closeMenu()
            view?.transcript.setWorking(phrase: nil, seconds: nil)
            view?.composerCard.setFiles([])
            if reselect, !chats.isEmpty {
                select(chats[min(index, chats.count - 1)])
            } else if view != nil {
                select(nil)
            }
        } else {
            refreshStrip()
        }
        refreshSessions()
        ProjectSpaces.changed()
    }

    /// Ends every chat of this window (the window closes, the pane closes, Agents are switched off).
    func endAllChats() {
        for chat in chats.reversed() { closeChat(chat, ask: false, reselect: false) }
        statusTimer?.invalidate()
        statusTimer = nil
    }

    /// The chat strip's × (the chat on screen).
    private func closeChatPressed() {
        guard let chat else { return }
        closeChat(chat, ask: true)
    }

    // MARK: Chats in this window (Project Spaces, step 1)

    /// Whether a chat waits on the person: its permission card, or a site / download card of its browser session.
    private func needsYou(_ chat: AgentPaneChat) -> Bool {
        if chat.pendingPermission != nil { return true }
        guard chat.isRunning, let id = chat.openSessionID else { return false }
        return AgentMonitorCenter.shared.entry(for: id)?.state.needsUser ?? false
    }

    func status(of chat: AgentPaneChat) -> AgentPaneChatStatus {
        AgentPaneChatStatus.of(chat, needsYou: needsYou(chat))
    }

    /// A chat's name in the strip: its first message, else the agent's name (numbered when several have none).
    func stripTitle(of chat: AgentPaneChat) -> String {
        if let title = chat.title, !title.isEmpty { return title }
        let same = chats.filter { $0.title == nil && $0.choice.kind == chat.choice.kind }
        guard same.count > 1, let n = same.firstIndex(where: { $0 === chat }) else { return chat.choice.displayName }
        return "\(chat.choice.displayName) \(n + 1)"
    }

    private func chipModel(_ chat: AgentPaneChat) -> AgentPaneChatChipModel {
        var details: [String] = []
        if let bytes = chat.memoryFootprint { details.append("Uses about \(AgentProcessMemory.text(bytes))") }
        if let line = chat.workplace.line { details.append(line) }
        return AgentPaneChatChipModel(kind: chat.choice.kind, title: stripTitle(of: chat), status: status(of: chat),
                                      isSelected: chat === self.chat, detail: details.isEmpty ? nil : details.joined(separator: " · "))
    }

    /// The strip shows whenever the window has a chat (its × is how a chat ends; New Chat keeps it going).
    private func refreshStrip() {
        guard let pane = view else { return }
        let shows = AereSettings.shared.agentsEnabled && !chats.isEmpty
        pane.showsChatStrip = shows
        if shows { pane.chatStrip.show(chats.map(chipModel)) }
    }

    /// A chat that isn't on screen changed: only its chip (and the window's clock) follow.
    private func otherChatChanged(_ chat: AgentPaneChat, _ change: AgentPaneChat.Change) {
        switch change {
        case .phase, .permission:
            refreshStrip()
            if chat.isRunning, statusTimer == nil, view != nil { refreshPhase() }
            // (Review) A turn in the background ended: its tabs stop saying the agent is browsing.
            if case .phase = change, !chat.isRunning, let id = chat.openSessionID {
                AgentSessionManager.shared.sessions[id]?.setIdle(true)
            }
        case .entries, .reloaded, .plan, .options: break
        }
    }

    /// "+N more": every chat of this window with its state; picking one shows it.
    private func chatsMenuItems() -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = [.heading("Chats in this window")]
        chatsMenuChats = chats
        for (index, chat) in chats.enumerated() {
            var item = AgentPaneMenuItem(kind: .choice, id: "aere.agentPane.chats.item.\(index)", title: stripTitle(of: chat),
                                         detail: status(of: chat).line)
            item.isOn = chat === self.chat
            items.append(item)
        }
        let slots = AgentRunSlots.shared
        items.append(.note("\(slots.limit) can work at once on this Mac. More wait their turn."))
        return items
    }

    private func openChatsMenu() {
        guard let pane = view else { return }
        if openMenuName == "chats" { pane.closeMenu(); return }
        let menu = AgentPaneMenuView(name: "chats", items: chatsMenuItems())
        menu.onPick = { [weak self] item in self?.menuPicked(item) }
        pane.openMenu(menu, from: pane.chatStrip.moreButton)
        openMenuName = "chats"
    }

    /// The folder line: the chat's folder (or copy) in Finder.
    @objc private func workplacePressed() {
        guard let folder = chat?.workplace.workingFolder else { return }
        revealedFolders += 1
        if Self.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
    }

    /// Folders shown in Finder from the folder line (tests), and whether Finder really opens (off under tests).
    private(set) var revealedFolders = 0
    static var testRevealsInFinder = true

    // MARK: Own copies when a chat ends (Project Spaces, step 1)

    /// Tests: the answer to "Keep this chat's copy?" (true = delete), instead of the sheet.
    static var testCopyAnswer: Bool?
    /// Copies kept when chats ended (tests; the last few only, so it never grows for a window's life).
    private(set) var keptCopies: [URL] = [] {
        didSet { if keptCopies.count > 20 { keptCopies.removeFirst(keptCopies.count - 20) } }
    }

    /// After a chat with its own copy ends: a copy with nothing in it goes (its branch too unless it has commits); one
    /// with uncommitted changes is kept, unless the person (asked, when `ask`) deletes it.
    private func finishWorkplace(of chat: AgentPaneChat, ask: Bool) {
        let workplace = chat.workplace
        guard workplace.mode == .ownCopy, let copy = workplace.copy else { return }
        // (Project Spaces, step 3) A chat it was handed to works on in the copy: it stays.
        if AgentPaneController.all.contains(where: { $0.chats.contains { $0 !== chat && $0.workplace.workingFolder?.standardizedFileURL == copy.standardizedFileURL } }) {
            keptCopies.append(copy)
            return
        }
        let name = workplace.folderName ?? "the project"
        // (Review) The copy is cleaned up even when this window is gone by the time git answers (window close);
        // only the notices and the test lists need the window.
        Task { [weak self] in
            // (Playtest) The agent ends first (SIGKILL after 2 s): a tool still writing as it closes can't change the
            // copy after it was found clean.
            await chat.waitForAgentToEnd(within: AgentChatProcess.terminateGraceSeconds + 1)
            let state = await AgentWorktrees.state(of: workplace)
            guard state.exists else { return }
            var delete = !state.hasUncommittedChanges
            if state.hasUncommittedChanges, ask {
                delete = await self?.askToDeleteCopy(workplace) ?? false
            }
            var removed = false
            var failed = false
            if delete {
                do {
                    removed = try await AgentWorktrees.removeCopy(workplace, discardChanges: state.hasUncommittedChanges)
                } catch {
                    failed = true
                }
            }
            guard let self else { return }
            if removed {
                if state.hasCommits, let branch = workplace.branch {
                    self.browser?.rootView.pageNotice.show("The chat's commits are kept on the branch \(branch) in \(name).", kind: .saved)
                }
            } else {
                self.keptCopies.append(copy)
                if failed {
                    self.browser?.rootView.pageNotice.show("The chat's copy couldn't be removed, so it's kept in \(copy.path).", kind: .problem)
                } else if !ask || delete {
                    self.browser?.rootView.pageNotice.show("The chat's copy has changes, so it's kept in \(copy.path).", kind: .saved)
                }
            }
        }
    }

    private func askToDeleteCopy(_ workplace: AgentChatWorkplace) async -> Bool {
        if let answer = Self.testCopyAnswer { return answer }
        guard let window = browser?.window else { return false }
        let alert = NSAlert()
        alert.messageText = "Keep this chat's copy?"
        let branch = workplace.branch.map { " on the branch \($0)" } ?? ""
        alert.informativeText = "Its copy of \(workplace.folderName ?? "the project")\(branch) has changes that aren't committed. Keep it to look at them later, or delete it with the changes."
        alert.addButton(withTitle: "Keep the Copy")
        let delete = alert.addButton(withTitle: "Delete the Copy")
        delete.hasDestructiveAction = true
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertSecondButtonReturn)
            }
        }
    }

    // MARK: "Work in" (Project Spaces, step 1)

    /// Tests: what the folder panel returns (the panel itself isn't shown).
    static var testFolderPanelResult: URL?

    /// The picker shows the folder the next chat works in (the last one picked, when it is still there).
    private func refreshWorkplacePicker() {
        guard let pane = view else { return }
        // (Project Spaces, step 2) In a project Space new chats are its threads: the picker shows the project's folder
        // (once per Space it is shown for; the person can still pick another mode). Back in an ordinary Space it shows
        // the folder picked last again.
        let space = browser?.currentSpace
        if let space, let project = space.projectFolder, AgentWorkplaceMemory.isFolder(project.path) {
            if pickerProjectSpaceID != space.id || pickerProjectFolder != project {
                pickerProjectSpaceID = space.id
                pickerProjectFolder = project
                setNextFolder(project, mode: AgentWorkplaceMemory.mode, remember: false)
                return
            }
        } else if pickerProjectSpaceID != nil {
            pickerProjectSpaceID = nil
            pickerProjectFolder = nil
            setNextFolder(AgentWorkplaceMemory.folder, mode: AgentWorkplaceMemory.mode, remember: false)
            return
        }
        if nextWorkplace.folder == nil || !AgentWorkplaceMemory.isFolder(nextWorkplace.folder?.path ?? "") {
            if let remembered = AgentWorkplaceMemory.folder {
                setNextFolder(remembered, mode: AgentWorkplaceMemory.mode)
                return
            }
            nextWorkplace = .none
            nextFolderKind = nil
        }
        var state = AgentPaneWorkplacePicker.State(folderName: nextWorkplace.folderName)
        switch nextFolderKind {
        case nil where nextWorkplace.folder != nil:
            state.checking = true
        case .project?:
            state.offersCopy = true
            state.ownCopy = nextWorkplace.mode == .ownCopy
            state.note = state.ownCopy ? "Its own copy keeps chats that run side by side from editing the same files."
                : "The agent works right in this folder, as it would in Terminal."
        case .plainFolder?:
            state.note = "The agent works right in this folder, as it would in Terminal."
        case .noGit?:
            state.note = "This is a git project. To give each chat its own copy, Aere needs Apple's developer tools (free, no password)."
            state.offersInstallTools = true
        default:
            state.note = "No folder: the agent starts in an empty folder of its own."
        }
        pane.workplacePicker.show(state)
    }

    /// Picks the folder (nil: no folder) the next chat works in; finds out whether it is a git project.
    func setNextFolder(_ folder: URL?, mode: AgentChatWorkplace.Mode? = nil, remember: Bool = true) {
        folderCheckGeneration += 1
        guard let folder else {
            nextWorkplace = .none
            nextFolderKind = nil
            if remember { AgentWorkplaceMemory.remember(folder: nil, mode: nil) }
            refreshWorkplacePicker()
            return
        }
        let wanted = mode ?? AgentWorkplaceMemory.mode
        nextWorkplace = .sameFolder(folder)
        nextFolderKind = nil
        if remember { AgentWorkplaceMemory.remember(folder: folder, mode: nil) }
        refreshWorkplacePicker()
        let generation = folderCheckGeneration
        Task { [weak self] in
            let kind = await AgentWorktrees.kind(of: folder)
            guard let self, generation == self.folderCheckGeneration else { return }
            self.nextFolderKind = kind
            if case .project(let root) = kind {
                // A copy is of the whole project (its top folder), whatever folder inside it was picked.
                self.nextWorkplace = wanted == .ownCopy ? .ownCopy(of: root) : .sameFolder(folder)
            }
            self.refreshWorkplacePicker()
        }
    }

    /// Whether the picker has found out what its folder is (tests).
    /// (Review) Outside a project Space, "Work in" goes back to the remembered folder if it still shows a project's.
    func leaveProjectFolderOutsideProjects() {
        guard pickerProjectSpaceID != nil, browser?.currentSpace.projectFolder == nil else { return }
        pickerProjectSpaceID = nil
        pickerProjectFolder = nil
        setNextFolder(AgentWorkplaceMemory.folder, mode: AgentWorkplaceMemory.mode, remember: false)
    }

    /// (Play-test) The window switched Space, or a Space became / stopped being / changed its project: a picker on
    /// screen follows at once (it used to keep showing the last Space's folder until the pane was reopened).
    func projectContextChanged() {
        guard let pane = view, pane.mode == .chooser else { return }
        refreshWorkplacePicker()
    }

    var workplacePickerIsChecking: Bool { nextWorkplace.folder != nil && nextFolderKind == nil }

    /// "Its own copy" / "In this folder".
    func setNextMode(_ mode: AgentChatWorkplace.Mode) {
        guard case .project(let root)? = nextFolderKind, let folder = nextWorkplace.folder else { return }
        nextWorkplace = mode == .ownCopy ? .ownCopy(of: root) : .sameFolder(folder)
        AgentWorkplaceMemory.remember(folder: folder, mode: mode)
        refreshWorkplacePicker()
    }

    @objc private func ownCopyPressed() { setNextMode(.ownCopy) }
    @objc private func sameFolderPressed() { setNextMode(.sameFolder) }

    @objc private func installToolsPressed() {
        installToolsPresses += 1
        guard !Self.testSkipsInstaller else { return }
        Task { [weak self] in
            let opened = await AgentWorktrees.installDeveloperTools()
            guard let self else { return }
            self.browser?.rootView.pageNotice.show(opened ? "Follow Apple's installer. When it's done, pick the folder again."
                                                   : "Apple's installer couldn't be opened.", kind: opened ? .saved : .problem)
        }
    }

    private(set) var installToolsPresses = 0
    static var testSkipsInstaller = false

    @objc private func workInPressed() {
        guard let pane = view else { return }
        if openMenuName == "workIn" { pane.closeMenu(); return }
        let menu = AgentPaneMenuView(name: "workIn", items: workInMenuItems())
        menu.onPick = { [weak self] item in self?.menuPicked(item) }
        pane.openMenu(menu, from: pane.workplacePicker.folderButton)
        openMenuName = "workIn"
    }

    private var recentFolderRows: [String: URL] = [:]

    private func workInMenuItems() -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = [.heading("Work in")]
        recentFolderRows = [:]
        let current = nextWorkplace.folder?.standardizedFileURL.path
        for (index, folder) in AgentWorkplaceMemory.recentFolders.enumerated() {
            let id = "aere.agentPane.workIn.recent.\(index)"
            recentFolderRows[id] = folder
            var item = AgentPaneMenuItem(kind: .choice, id: id, title: FileManager.default.displayName(atPath: folder.path),
                                         detail: (folder.path as NSString).abbreviatingWithTildeInPath)
            item.isOn = folder.standardizedFileURL.path == current
            items.append(item)
        }
        items.append(AgentPaneMenuItem(kind: .action, id: "aere.agentPane.workIn.choose", title: "Choose a folder…",
                                       detail: "A project or any folder on this Mac"))
        var none = AgentPaneMenuItem(kind: .choice, id: "aere.agentPane.workIn.none", title: "No folder",
                                     detail: "An empty folder of its own")
        none.isOn = current == nil
        items.append(none)
        return items
    }

    /// "Choose a folder…": a folder panel (a sheet on this window).
    func chooseFolder() {
        if let url = Self.testFolderPanelResult {
            setNextFolder(url)
            return
        }
        guard let window = browser?.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = "Choose the folder the agent works in"
        panel.prompt = "Work Here"
        if let folder = nextWorkplace.folder { panel.directoryURL = folder }
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel?.url else { return }
                self?.setNextFolder(url)
            }
        }
    }

    private func chatChanged(_ change: AgentPaneChat.Change) {
        guard let pane = view, let chat else { return }
        switch change {
        case .entries(let indexes):
            pane.transcript.apply(chat.entries, changed: indexes)
            refreshEmpty()
            refreshWorking()
        case .reloaded:
            pane.transcript.reload(chat.entries, chat: ObjectIdentifier(chat))
            refreshEmpty()
            refreshWorking()
        case .options:
            refreshChips()
            if let name = openMenuName, name != "add" { reopenMenu(name) }
        case .phase:
            refreshPhase()
            refreshSessions()
        case .plan:
            pane.plan.show(chat.plan)
            pane.needsLayout = true
        case .permission:
            showPermissionCard()
            refreshWorking()
            refreshStrip()
        }
    }

    /// The permission card of the chat on screen (its first waiting question), or none.
    private func showPermissionCard() {
        guard let pane = view else { return }
        guard let chat, let request = chat.pendingPermission else {
            pane.setPermissionCard(nil)
            return
        }
        guard pane.permissionCard?.request.id != request.id else { return }
        let card = AgentPanePermissionCard(request: request, agentName: chat.choice.displayName)
        // (#1739) The answer names its own question: a card that was replaced never answers the next one.
        let requestID = request.id
        card.onAnswer = { [weak self, weak chat] option in
            guard let self, let chat, chat === self.chat else { return }
            chat.answerPermission(requestID: requestID, optionID: option)
        }
        pane.setPermissionCard(card)
    }

    /// The working mark under the last row: what the agent does now and the seconds so far.
    private func refreshWorking() {
        guard let pane = view else { return }
        if let chat, chat.phase == .waiting {
            // (Project Spaces, step 1) The message waits for a slot.
            pane.transcript.setWorking(phrase: AgentRunSlots.shared.isUnderPressure ? "waiting for memory to free up"
                                       : "waiting for a free slot", seconds: nil, waiting: true)
            return
        }
        guard let chat, chat.isRunning else {
            pane.transcript.setWorking(phrase: nil, seconds: nil)
            return
        }
        if isWaitingForYou {
            pane.transcript.setWorking(phrase: "waiting for you", seconds: nil, waiting: true)
            return
        }
        let seconds = chat.turnStartedAt.map { max(0, Int(Date().timeIntervalSince($0))) }
        pane.transcript.setWorking(phrase: chat.workingLabel, seconds: seconds)
    }

    /// The empty chat's suggestions show until the first message.
    private func refreshEmpty() {
        guard let pane = view else { return }
        guard let chat else { pane.showsEmpty = false; return }
        pane.showsEmpty = chat.entries.isEmpty
        if pane.showsEmpty { pane.empty.show(agentName: chat.choice.displayName, canSend: chat.phase == .ready) }
    }

    /// A link in an answer opens in a new tab beside the chat (web and mail links only; the renderer drops the rest).
    func openLink(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        openedLinks += 1
        if scheme == "mailto" { NSWorkspace.shared.open(url); return }
        browser?.openTab(url: url, inBackground: false)
    }

    /// Links opened from answers (tests).
    private(set) var openedLinks = 0

    // MARK: Sending

    @objc private func sendPressed() { sendFromComposer() }
    @objc private func stopPressed() { cancelTurn() }

    /// Return in the composer / Send.
    func sendFromComposer() {
        guard let pane = view, let chat, let browser, !isSending else { return }
        var text = pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFiles = !chat.attachments.pending.isEmpty
        guard !text.isEmpty || hasFiles, chat.phase == .ready || chat.phase == .resting else { return }
        if text.isEmpty { text = chat.attachments.pending.count == 1 ? "Take a look at this file." : "Take a look at these files." }
        pane.closeMenu()
        // (2026-12-12) Only a picked selection goes with the message; the agent looks up the page, tabs and history
        // itself (MCP tools `page`, `browser`, `history`).
        let picked = chipsOn.contains(.selection) ? pickedSelection : nil
        let gathered = AgentPaneContext.gather(selection: picked, from: browser,
                                               embedded: chat.agentInfo?.acceptsEmbeddedContext ?? false)
        guard chat.send(text, context: gathered.blocks, contextNames: gathered.names) else { return }
        sentMessages += 1
        if let session = chat.openSessionID {
            AgentPaneContext.audit(gathered, session: session, agentName: chat.choice.displayName)
        }
        pane.composer.string = ""
        pane.composer.needsDisplay = true
        pane.composerDidChange()
        chipsOn = []
        if picked != nil { pickedSelection = nil }
        refreshChips()
    }

    /// Esc / Stop.
    func cancelTurn() {
        guard let chat, chat.isBusy else { return }
        chat.cancel()
    }

    /// Esc in this window: cancels a running turn when the pane has the focus or its permission card is up. True when
    /// it was used.
    func handleEscape() -> Bool {
        // An open menu closes first.
        if isOpen, let pane = view, pane.popUpMenu != nil {
            pane.closeMenu()
            return true
        }
        guard isOpen, let pane = view, let chat, chat.isBusy else { return false }
        let responder = browser?.window?.firstResponder as? NSView
        let focused = responder.map { $0.isDescendant(of: pane) } ?? false
        guard focused || pane.permissionCard != nil else { return false }
        escCancels += 1
        chat.cancel()
        return true
    }

    // MARK: Chips

    /// The context this pane offers now: only a selection picked with the selection popup's agent button.
    var visibleChips: [AgentPaneChipKind] { pickedSelection != nil ? [.selection] : [] }

    /// The selection popup's agent button: `text` (selected on `url`) goes with the next message. Opens the pane when it
    /// is closed and focuses the composer.
    func attachSelection(_ text: String, url: String, title: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, browser?.isIncognito != true else { return }
        pickedSelection = AgentPanePickedSelection(text: String(trimmed.prefix(AgentPaneContext.maxSelectionCharacters)),
                                                   url: url, title: title)
        chipsOn.insert(.selection)
        if !isOpen { _ = open(animated: true) }
        refreshChips()
        view.map { browserWindowFocus($0.composer) }
    }

    /// The composer: files waiting, context tokens, the hint, the model and options pills.
    private func refreshChips() {
        guard let pane = view else { return }
        let card = pane.composerCard
        let visible = visibleChips
        let on = chipsOn.intersection(visible)
        card.setTokens(visible.filter { on.contains($0) })
        card.setFiles(chat?.attachments.pending ?? [])
        card.hint.stringValue = ""
        // Model and options: only what the agent itself offers.
        if let model = chat?.modelOption, !model.choices.isEmpty {
            card.modelButton.isHidden = false
            card.modelButton.title = Self.shortName(model.currentName)
            card.modelButton.setAccessibilityValue(model.currentValue)
            card.modelButton.isBusy = chat?.changingOption == model.id
        } else {
            card.modelButton.isHidden = true
        }
        if let permission = chat?.permissionOption {
            card.permissionButton.isHidden = false
            card.permissionButton.title = Self.shortName(permission.currentName)
            card.permissionButton.compactTitle = Self.shortName(permission.currentName).components(separatedBy: " ").first
            card.permissionButton.setAccessibilityValue(permission.currentValue)
            card.permissionButton.isBusy = chat?.changingOption == permission.id
        } else {
            card.permissionButton.isHidden = true
        }
        let others = chat?.otherOptions.filter { $0.isBoolean || !$0.choices.isEmpty } ?? []
        if others.isEmpty {
            card.optionsButton.isHidden = true
        } else {
            card.optionsButton.isHidden = false
            card.optionsButton.title = others.prefix(2).map { Self.optionSummary($0) }.joined(separator: " · ")
            card.optionsButton.compactTitle = others.prefix(2).map { Self.shortName($0.currentName).lowercased() }.joined(separator: " · ")
            card.optionsButton.setAccessibilityValue(others.map { "\($0.id)=\($0.currentValue)" }.joined(separator: ","))
            card.optionsButton.isBusy = others.contains { chat?.changingOption == $0.id }
        }
        card.needsLayout = true
        pane.composerDidChange()
    }

    /// "Claude Opus 4.5 (recommended)" → "Claude Opus 4.5".
    static func shortName(_ name: String) -> String {
        var out = name
        if let paren = out.range(of: " (") { out = String(out[..<paren.lowerBound]) }
        return AgentAttentionCaption.singleLine(out, limit: 28)
    }

    /// "Thinking: high", "Ask first", "Fast: on".
    static func optionSummary(_ option: AgentChatConfigOption) -> String {
        if option.isBoolean { return "\(shortName(option.name)): \(option.currentValue == "true" ? "on" : "off")" }
        switch option.category {
        case "thought_level": return "Think: \(shortName(option.currentName).lowercased())"
        case "mode": return shortName(option.currentName)
        default: return "\(shortName(option.name)): \(shortName(option.currentName))"
        }
    }

    // MARK: Menus (add, model, options)

    /// The menu open now (`add`, `model`, `options`), nil when none (tests).
    private(set) var openMenuName: String?
    /// Choice rows of the open menu → (option, value).
    private var menuChoices: [String: (option: String, value: String)] = [:]

    @objc private func addPressed() { toggleMenu("add") }
    @objc private func modelPressed() { toggleMenu("model") }
    @objc private func optionsPressed() { toggleMenu("options") }
    @objc private func permissionsPressed() { toggleMenu("permissions") }

    private func toggleMenu(_ name: String) {
        if openMenuName == name { view?.closeMenu(); return }
        reopenMenu(name)
    }

    private func reopenMenu(_ name: String) {
        guard let pane = view, chat != nil else { return }
        let items: [AgentPaneMenuItem]
        let anchor: NSView
        switch name {
        case "add": items = addMenuItems(); anchor = pane.composerCard.addButton
        case "model": items = modelMenuItems(); anchor = pane.composerCard.modelButton
        case "permissions": items = permissionMenuItems(); anchor = pane.composerCard.permissionButton
        case "commands": items = commandMenuItems(); anchor = pane.composerCard
        case "history": items = historyMenuItems(); anchor = pane.historyButton
        default: items = optionsMenuItems(); anchor = pane.composerCard.optionsButton
        }
        if openMenuName == name, let menu = pane.popUpMenu {
            menu.setItems(items)
            // Re-sized now: the menu was sized for its earlier rows ("Asking…"), and a row past its old bottom
            // ("Show more") couldn't be clicked until the next layout.
            pane.placeMenu()
            menu.layoutSubtreeIfNeeded()
            return
        }
        let menu = AgentPaneMenuView(name: name, items: items)
        menu.onPick = { [weak self] item in self?.menuPicked(item) }
        pane.openMenu(menu, from: anchor)
        openMenuName = name
    }

    /// (2026-12-12) Files and photos only: the agent looks up the page, tabs and history itself.
    private func addMenuItems() -> [AgentPaneMenuItem] {
        let canAdd = (chat?.attachments.pending.count ?? 0) < AgentPaneAttachmentStore.maxFiles
        let images = chat?.agentInfo?.acceptsImages ?? true
        let agent = chat?.choice.displayName ?? "This agent"
        return [
            .tile("aere.agentPane.add.files", "Files", glyph: .note, help: "Attach files (⌘U)", isEnabled: canAdd),
            .tile("aere.agentPane.add.photos", "Photos", glyph: .photo,
                  help: images ? "Attach photos" : "\(agent) gets the photo's path, not the picture", isEnabled: canAdd),
        ]
    }

    private func modelMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        guard let option = chat?.modelOption else { return [] }
        var items: [AgentPaneMenuItem] = [.heading(option.name.isEmpty ? "Model" : option.name)]
        var group: String?
        for (index, choice) in option.choices.enumerated() {
            if let g = choice.group, g != group { items.append(.heading(g)); group = g }
            let id = "aere.agentPane.option.\(option.id).\(index)"
            menuChoices[id] = (option.id, choice.value)
            items.append(AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.description,
                                           isOn: choice.value == option.currentValue, isEnabled: chat?.changingOption == nil))
        }
        items.append(.note("Your pick is kept for \(chat?.choice.displayName ?? "this agent")'s next chats."))
        return items
    }

    // MARK: Slash commands (the agent's own, as in its terminal)

    /// The agent's commands that start with what's typed after "/" (nil when the message isn't a bare "/word").
    private var commandQuery: String? {
        guard let text = view?.composer.string, text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") else { return nil }
        return String(text.dropFirst()).lowercased()
    }

    private var matchingCommands: [AgentChatCommand] {
        guard let query = commandQuery else { return [] }
        return (chat?.commands ?? []).filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }.prefix(30).map { $0 }
    }

    /// Typing "/" lists the agent's own commands above the composer; a click fills the command in.
    private func refreshCommandMenu() {
        guard let pane = view else { return }
        let matches = matchingCommands
        if matches.isEmpty {
            if openMenuName == "commands" { pane.closeMenu() }
            return
        }
        if openMenuName == nil || openMenuName == "commands" { reopenMenu("commands") }
    }

    private func commandMenuItems() -> [AgentPaneMenuItem] {
        var items: [AgentPaneMenuItem] = [.heading("\(chat?.choice.displayName ?? "Agent") commands")]
        for command in matchingCommands {
            items.append(AgentPaneMenuItem(kind: .action, id: "aere.agentPane.command.\(command.name)", title: "/" + command.name,
                                           detail: command.description.isEmpty ? command.hint : command.description))
        }
        return items
    }

    private func permissionMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        guard let option = chat?.permissionOption else { return [] }
        var items: [AgentPaneMenuItem] = [.heading(option.name.isEmpty ? "Permissions" : option.name)]
        for (index, choice) in option.choices.enumerated() {
            let id = "aere.agentPane.option.\(option.id).\(index)"
            menuChoices[id] = (option.id, choice.value)
            items.append(AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.description,
                                           isOn: choice.value == option.currentValue, isEnabled: chat?.changingOption == nil))
        }
        let start = AgentPanePermissionDefault.current
        items.append(.note("For this chat. New chats start in \(start.title) (Settings ▸ AI Agents)."))
        return items
    }

    private func optionsMenuItems() -> [AgentPaneMenuItem] {
        menuChoices = [:]
        var items: [AgentPaneMenuItem] = []
        for option in chat?.otherOptions ?? [] {
            if option.isBoolean {
                let id = "aere.agentPane.option.\(option.id)"
                menuChoices[id] = (option.id, option.currentValue == "true" ? "false" : "true")
                items.append(AgentPaneMenuItem(kind: .toggle, id: id, title: option.name, detail: option.description,
                                               isOn: option.currentValue == "true", isEnabled: chat?.changingOption == nil))
                continue
            }
            guard !option.choices.isEmpty else { continue }
            items.append(.heading(Self.optionHeading(option)))
            for (index, choice) in option.choices.enumerated() {
                let id = "aere.agentPane.option.\(option.id).\(index)"
                menuChoices[id] = (option.id, choice.value)
                items.append(AgentPaneMenuItem(kind: .choice, id: id, title: choice.name, detail: choice.description,
                                               isOn: choice.value == option.currentValue, isEnabled: chat?.changingOption == nil))
            }
        }
        return items
    }

    static func optionHeading(_ option: AgentChatConfigOption) -> String {
        switch option.category {
        case "thought_level": return "Thinking"
        case "mode": return option.name.isEmpty ? "Mode" : option.name
        default: return option.name.isEmpty ? option.id : option.name
        }
    }

    private func menuPicked(_ item: AgentPaneMenuItem) {
        guard let pane = view else { return }
        switch item.id {
        case "aere.agentPane.add.files":
            pane.closeMenu()
            chooseFiles()
        case "aere.agentPane.add.photos":
            pane.closeMenu()
            chooseFiles(photosOnly: true)
        case "aere.agentPane.workIn.choose":
            pane.closeMenu()
            chooseFolder()
        case "aere.agentPane.workIn.none":
            pane.closeMenu()
            setNextFolder(nil)
        default:
            if let folder = recentFolderRows[item.id] {
                pane.closeMenu()
                setNextFolder(folder)
                return
            }
            if item.id.hasPrefix("aere.agentPane.chats.item."), let index = Int(item.id.dropFirst("aere.agentPane.chats.item.".count)) {
                pane.closeMenu()
                if chatsMenuChats.indices.contains(index), let picked = chats.firstIndex(where: { $0 === chatsMenuChats[index] }) {
                    selectChat(at: picked)
                }
                chatsMenuChats = []
                return
            }
            if let picked = historyRows[item.id] {
                pane.closeMenu()
                reopen(picked)
                return
            }
            if item.id == "aere.agentPane.history.more" {
                loadHistory(more: true)
                return
            }
            if item.id.hasPrefix("aere.agentPane.command.") {
                let name = String(item.id.dropFirst("aere.agentPane.command.".count))
                pane.closeMenu()
                pane.composer.string = "/\(name) "
                pane.composer.needsDisplay = true
                pane.composerDidChange()
                browserWindowFocus(pane.composer)
                return
            }
            if let pick = menuChoices[item.id] {
                chat?.setOption(pick.option, value: pick.value)
                if item.kind == .toggle { reopenMenu(openMenuName ?? "options") } else { pane.closeMenu() }
            }
        }
    }

    // MARK: Attachments

    /// Tests: what the file panel returns (the panel itself isn't shown).
    static var testFilePanelResult: [URL]?

    /// + ▸ Files (⌘U), or + ▸ Photos (`photosOnly`: the panel shows pictures only).
    func chooseFiles(photosOnly: Bool = false) {
        guard let chat, let window = browser?.window else { return }
        if let urls = Self.testFilePanelResult {
            attach(urls: urls)
            return
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        panel.message = photosOnly ? "Choose photos for \(chat.choice.displayName)" : "Choose files for \(chat.choice.displayName)"
        if photosOnly { panel.allowedContentTypes = [.image] }
        panel.prompt = "Attach"
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            MainActor.assumeIsolated {
                guard response == .OK, let urls = panel?.urls else { return }
                self?.attach(urls: urls)
            }
        }
    }

    /// Attaches files (copies them into the chat's own folder). Problems show as one notice.
    func attach(urls: [URL]) {
        // A chat that ended while the file panel was open has removed its folder: nothing is copied for it.
        guard let chat, chat.phase != .closed else { return }
        var problems: [String] = []
        for url in urls {
            do { try chat.attachments.add(fileURL: url) } catch {
                problems.append((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                if case AgentPaneAttachmentStore.Refusal.tooMany = error { break }
            }
        }
        if let first = problems.first { browser?.rootView.pageNotice.show(first, kind: .problem) }
        refreshChips()
        view.map { browserWindowFocus($0.composer) }
    }

    /// A paste or a drop: file URLs, else a picture. True when something was attached.
    @discardableResult
    func attach(from board: NSPasteboard) -> Bool {
        guard let chat, chat.phase != .closed else { return false }
        let found = AgentPaneAttachmentStore.readFiles(from: board)
        if !found.urls.isEmpty {
            attach(urls: found.urls)
            return true
        }
        guard !found.images.isEmpty else { return false }
        for (data, ext) in found.images {
            do {
                try chat.attachments.add(data: data, name: "Pasted image.\(ext)", mimeType: "image/\(ext)")
            } catch {
                browser?.rootView.pageNotice.show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, kind: .problem)
            }
        }
        refreshChips()
        return true
    }

    /// The empty chat's suggestion: sent as typed, with this tab.
    private func sendSuggestion(_ prompt: String) {
        guard let pane = view, chat?.phase == .ready else { return }
        pane.composer.string = prompt
        sendFromComposer()
    }

    // MARK: Other agents' sessions

    private func refreshSessions() {
        guard let pane = view else { return }
        guard AereSettings.shared.agentsEnabled else {
            pane.setExternalRows([])
            return
        }
        let mine = chat?.openSessionID
        let entries = AgentMonitorCenter.shared.entries
        var rows: [AgentPaneExternalRow] = []
        var seen = Set<AgentSessionID>()
        for entry in entries where entry.sessionID != mine {
            guard let session = AgentSessionManager.shared.sessions[entry.sessionID], session.agent.kind != .pane else { continue }
            seen.insert(entry.sessionID)
            let row: AgentPaneExternalRow
            if let existing = externalRows[entry.sessionID] {
                row = existing
            } else {
                // (#1746) A fresh number per row: `externalRows.count` reused the number of a row still shown once an
                // earlier row had gone, so two rows shared one id.
                row = AgentPaneExternalRow(sessionID: entry.sessionID, index: nextExternalIndex)
                nextExternalIndex += 1
                row.watchButton.target = self
                row.watchButton.action = #selector(externalWatchPressed(_:))
                row.takeOverButton.target = self
                row.takeOverButton.action = #selector(externalTakeOverPressed(_:))
                row.stopButton.target = self
                row.stopButton.action = #selector(externalStopPressed(_:))
                row.onToggle = { [weak self] in self?.refreshSessions() }
                externalRows[entry.sessionID] = row
            }
            let caption = AgentAttentionCaption.singleLine(entry.caption, limit: 80)
            var history = externalHistory[entry.sessionID] ?? []
            if !caption.isEmpty, history.last != caption {
                history.append(caption)
                if history.count > 20 { history.removeFirst(history.count - 20) }
                externalHistory[entry.sessionID] = history
            }
            let state: String
            switch entry.state {
            case .working: state = entry.isPaused ? "paused" : (caption.isEmpty ? "working" : caption)
            case .needsYou(let need): state = need.note.isEmpty ? "needs you" : need.note
            case .done: state = "done"
            case .failed(let reason): state = "failed: \(reason)"
            }
            row.show(summary: "\(AgentAttentionCaption.singleLine(entry.agentName, limit: 30)) · \(state)", history: history)
            row.watchButton.isHidden = entry.tabID == nil
            row.takeOverButton.isHidden = entry.tabID == nil
            rows.append(row)
        }
        for id in externalRows.keys where !seen.contains(id) {
            externalRows[id] = nil
            externalHistory[id] = nil
        }
        pane.setExternalRows(rows)
    }

    private func sessionID(of row: NSView?) -> AgentSessionID? {
        externalRows.first { row?.isDescendant(of: $0.value) ?? false }?.key
    }

    /// (2026-12-12) Another agent's tab: this window selects it when it is one of its tabs (an agent working in the
    /// person's own Space), else the monitor shows it where it lives.
    private func showAgentTab(_ tabID: UUID, session: AgentSessionID) {
        if let browser, let item = browser.workspace.items[tabID], browser.workspace.isItem(item, visibleIn: browser.currentSpace) {
            browser.selectTab(id: tabID)
            return
        }
        AgentMonitorController.shared.expandFromPane(tabID: tabID, session: session)
    }

    @objc private func externalWatchPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        showAgentTab(tab, session: id)
    }

    @objc private func externalTakeOverPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        AgentSessionManager.shared.takeOver(tab: tab)
        showAgentTab(tab, session: id)
    }

    @objc private func externalStopPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        AgentSessionManager.shared.stop(tab: tab)
    }

    // MARK: History (the agent's own earlier chats)

    /// The history menu: the agent's chats, newest first, as the agent lists them (loaded when the menu opens).
    private func historyMenuItems() -> [AgentPaneMenuItem] {
        historyRows = [:]
        let agent = chat?.choice.displayName ?? "The agent"
        var items: [AgentPaneMenuItem] = [.heading("\(agent) chats")]
        if historyPage == nil, !historyLoading { loadHistory(more: false) }
        if let historyError {
            items.append(.note(historyError))
            return items
        }
        guard let page = historyPage else {
            items.append(.note("Asking \(agent) for its chats…"))
            return items
        }
        if page.sessions.isEmpty { items.append(.note("No earlier chats yet.")) }
        let current = chat?.agentSessionID
        for (index, session) in page.sessions.enumerated() {
            let id = "aere.agentPane.history.\(index)"
            historyRows[id] = session
            let title = session.title.isEmpty ? "Untitled chat" : AgentAttentionCaption.singleLine(session.title, limit: 60)
            items.append(AgentPaneMenuItem(kind: .choice, id: id, title: title, detail: Self.historyDetail(session),
                                           isOn: session.id == current, isEnabled: session.id != current))
        }
        if page.nextCursor != nil {
            items.append(AgentPaneMenuItem(kind: .action, id: "aere.agentPane.history.more", title: historyLoading ? "Loading…" : "Show more",
                                           detail: nil))
        }
        return items
    }

    /// "2 h ago · ~/code/site" (the folder only when it isn't one of Aere's own temporary chat folders).
    static func historyDetail(_ session: AgentChatSessionSummary) -> String? {
        var parts: [String] = []
        if let date = session.updatedAt {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            parts.append(formatter.localizedString(for: date, relativeTo: Date()))
        }
        if let cwd = session.cwd, !AgentChatResumeFolder.isAereChatFolder(URL(fileURLWithPath: cwd)) {
            parts.append((cwd as NSString).abbreviatingWithTildeInPath)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Asks the agent for (more of) its chats; the open menu follows.
    private func loadHistory(more: Bool) {
        guard let chat, chat.canListSessions, !historyLoading else { return }
        let cursor = more ? historyPage?.nextCursor : nil
        if more, cursor == nil { return }
        historyLoading = true
        historyError = nil
        historyGeneration += 1
        let generation = historyGeneration
        Task { [weak self, weak chat] in
            guard let chat else { return }
            var page: AgentChatSessionPage?
            var failure: Error?
            do { page = try await chat.listSessions(cursor: cursor) } catch { failure = error }
            // A New Chat, a reopen or a close in the meantime started over (and reset `historyLoading`): drop this.
            guard let self, chat === self.chat, generation == self.historyGeneration else { return }
            self.historyLoading = false
            if let page {
                if more, let old = self.historyPage {
                    let known = Set(old.sessions.map(\.id))
                    self.historyPage = AgentChatSessionPage(sessions: old.sessions + page.sessions.filter { !known.contains($0.id) },
                                                            nextCursor: page.nextCursor)
                } else {
                    self.historyPage = page
                }
            } else if let failure {
                self.historyError = "Couldn't get the chats: \(AgentPaneChat.describe(failure, agent: chat.choice.displayName))"
            }
            if self.openMenuName == "history" { self.reopenMenu("history") }
        }
    }

    /// Picks an earlier chat: the agent starts again on it, its messages shown as they were.
    private func reopen(_ session: AgentChatSessionSummary) {
        guard let chat, let pane = view else { return }
        // (Project Spaces, step 1) Already open in this window: that chat shows.
        if let open = chatHolding(session.id) {
            if open !== chat { select(open) }
            return
        }
        // Never a second process on a session another window's chat is using (or is starting on).
        if Self.sessionInUse(session.id, besides: self) {
            pane.statusLabel.stringValue = "open in another window"
            browser?.rootView.pageNotice.show("That chat is open in another window.", kind: .problem)
            return
        }
        startChat(chat.choice, resume: AgentPaneResume(id: session.id, cwd: session.cwd, title: session.title))
    }
}

// MARK: - Feature

@MainActor
enum AgentPaneFeature {
    private static var observer: NSObjectProtocol?
    /// Under the XCTest host the monitor's Expand / Take over open the pane only when this is set.
    static var routesExpandUnderTests = false

    /// (Playtest) Aere quits: every agent program (pane chats, sign-ins) and its process group end now, synchronously
    /// (`AgentChatProcess.endAllNow`). Copies left behind are tidied at the next launch.
    static func endAgentsForQuit() {
        AgentChatProcess.endAllNow(grace: 0.5)
    }

    /// Called once from `AgentSessionsFeature.install()`: one settings observer, no work while Agents is off.
    static func install() {
        guard observer == nil else { return }
        // Files a crashed or force-quit run left behind for its chats.
        AgentPaneAttachmentStore.removeLeftovers()
        // (Project Spaces, step 1 follow-up) Copies a quit or crashed run left behind, once launch has settled. Not under
        // tests (they sweep their own copies folder on purpose).
        if !(AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting) {
            let launched = Date()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                _ = await sweepLeftoverCopies(madeBefore: launched)
            }
        }
        ProjectSpaces.install()
        observer = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                          queue: .main) { note in
            let on = (note.userInfo?["enabled"] as? Bool) ?? AereSettings.shared.agentsEnabled
            MainActor.assumeIsolated {
                for controller in AgentPaneController.all { controller.agentsEnabledChanged(on) }
            }
        }
    }

    /// The saved last chat's folder and every folder a chat works in (a chat reopened from history works in its old
    /// copy as "same folder"), standardized.
    private static func foldersInUse() -> Set<String> {
        var keeping = Set<String>()
        if let cwd = AgentPaneLastChat.load()?.cwd { keeping.insert(cwd) }
        for controller in AgentPaneController.all {
            for chat in controller.chats {
                for folder in [chat.workplace.copy, chat.workplace.workingFolder, chat.workplace.folder].compactMap({ $0 }) {
                    keeping.insert(folder.path)
                }
            }
        }
        return Set(keeping.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path })
    }

    /// (Project Spaces, step 1 follow-up) Removes copies no chat uses (the saved last chat's folder is kept).
    @discardableResult
    static func sweepLeftoverCopies(madeBefore: Date? = nil) async -> AgentWorktrees.SweepResult {
        // (Review) Copies made after launch belong to chats still starting: `madeBefore` leaves them alone. Folders in
        // use are read again before each removal (a chat reopened from history meanwhile works in its old copy).
        let result = await AgentWorktrees.sweepLeftoverCopies(keeping: foldersInUse(), madeBefore: madeBefore,
                                                              inUse: { path in
            await MainActor.run {
                AgentPaneFeature.foldersInUse().contains { $0 == path || $0.hasPrefix(path + "/") }
            }
        })
        if !result.removed.isEmpty {
            AgentPaneLog.notice("Removed \(result.removed.count) leftover copies; kept \(result.kept.count)")
        }
        return result
    }

    /// Tests: closes every pane and resets the hooks.
    static func resetForTests() {
        routesExpandUnderTests = false
        for controller in AgentPaneController.all { controller.close(animated: false) }
        AgentPaneChat.flushDelay = 1.0 / 60
        // (Smooth reveal) Off unless a test turns it on: most tests read an answer right after its chunks.
        AgentPaneChat.smoothReveal = false
        AgentPanePermissionCard.answerGuardDelay = 0.5
        BrowserRootView.holdsAgentPaneClock = false
        AgentPaneContext.resetForTests()
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneController.placementKey)
        // (Project Spaces, step 1)
        AgentPaneChat.restAfter = 600
        AgentPaneController.maxChats = 8
        AgentPaneController.testFolderPanelResult = nil
        AgentPaneController.testCopyAnswer = nil
        AgentPaneController.testRevealsInFinder = true
        AgentPaneController.testSkipsInstaller = false
        AgentRunSlots.shared.resetForTests()
        AgentWorkplaceMemory.resetForTests()
        AgentWorktrees.pretendNoGit = false
    }

    /// The monitor's Expand / Take over: the window that has the agent's tab in its sidebar selects it (opening the
    /// chat's pane when that window owns the chat). False when no window of the person's shows it (the monitor then
    /// does what it did before: brings the agent window in front).
    static func handleExpand(_ request: AgentMonitorExpandRequest) -> Bool {
        if AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting {
            guard routesExpandUnderTests else { return false }
        }
        // (2026-12-12) The agent's tab is a tab of one of the person's windows: that window selects it, with the chat.
        let windows = AereAppController.shared.browserControllers.filter {
            !$0.isIncognito && !AgentSessionManager.shared.windows.isAgentWindow($0)
        }
        let owner = AgentPaneController.owner(of: request.sessionID)?.browser
        let candidates = (owner.map { [$0] } ?? []) + windows
        guard let browser = candidates.first(where: { browser in
            browser.workspace.items[request.tabID].map { browser.workspace.isItem($0, visibleIn: browser.currentSpace) } ?? false
        }) else { return false }
        browser.selectTab(id: request.tabID)
        // Opened only when it isn't (in tab placement, `open` would put the chat over the tab just selected).
        if owner === browser, !browser.agentPaneController.isOpen { browser.agentPaneController.open(animated: true) }
        // (Project Spaces, step 1) The pane shows the chat whose tab it is.
        if owner === browser, let chat = browser.agentPaneController.chats.first(where: { $0.openSessionID == request.sessionID }),
           chat !== browser.agentPaneController.chat {
            browser.agentPaneController.select(chat)
        }
        if !(AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting), let window = browser.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return browser.selectedTabID == request.tabID
    }
}
