//
//  AgentPaneController.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) One browser window's Agent pane: opening / closing it (⇧⌘A, View ▸ Agent Pane, the Command
//  Bar, the monitor's Expand / Take over), the chat it holds, the composer (files from + / ⌘U / paste / drop, a page
//  screenshot, the page context tokens, the model and options menus), the permission card, Esc, the Watch tab (the
//  agent tab's live web view, borrowed from the agent window's pane and given back), and other agents' sessions as
//  condensed rows.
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
    private(set) var chat: AgentPaneChat?
    private(set) var choices: [AgentPaneAgentChoice] = []
    private(set) var chipsOn: Set<AgentPaneChipKind> = [.page]
    /// Text picked on a page with the selection popup's agent button, sent with the next message.
    private(set) var pickedSelection: AgentPanePickedSelection?
    /// The page whose text this chat already has (This page sends a page's text once, then only its title and address).
    private var pageTextSentFor: String?
    /// The agent tab the Watch tab shows (nil = no Watch tab).
    private(set) var watchTabID: UUID?
    private(set) var watchSessionID: AgentSessionID?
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
        all.first { $0.chat?.openSessionID == session }
    }

    // MARK: Open / close

    var isOpen: Bool { view != nil && browser?.rootView.agentPane === view }

    /// ⇧⌘A / View ▸ Agent Pane / the Command Bar / the sidebar footer's Agent button.
    func toggle() {
        if isOpen { close(animated: true) } else { open(animated: true) }
    }

    /// Opens the pane (refused in a private window). Returns false when refused.
    @discardableResult
    func open(animated: Bool) -> Bool {
        guard let browser else { return false }
        guard !browser.isIncognito else {
            refusedOpens += 1
            browser.rootView.pageNotice.show("The Agent pane isn't available in private windows.", kind: .problem)
            return false
        }
        if isOpen { return true }
        let pane = view ?? makeView()
        view = pane
        let root = browser.rootView
        root.agentPaneWidth = AereSettings.shared.agentPaneWidth
        root.setAgentPane(pane, animated: animated)
        root.sidebar.agentButton.isPaneOpen = true
        AgentPaneButton.noteOpened()
        startObserving()
        refreshAll()
        return true
    }

    /// Closes the pane and ends its chat (the agent's process, key and session).
    func close(animated: Bool) {
        guard let browser, view != nil else { return }
        stopWatching()
        endChat()
        stopObserving()
        if let pane = view, browser.window?.firstResponder.map({ ($0 as? NSView)?.isDescendant(of: pane) ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        browser.rootView.setAgentPane(nil, animated: animated)
        browser.rootView.sidebar.agentButton.isPaneOpen = false
        view = nil
        externalRows = [:]
        nextExternalIndex = 0
        watchTitleLoop?.cancel()
        watchTitleLoop = nil
        watchTitleTabID = nil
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
        pane.chatTab.target = self
        pane.chatTab.action = #selector(chatTabPressed)
        pane.watchTab.target = self
        pane.watchTab.action = #selector(watchTabPressed)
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
        pane.transcript.onOpenLink = { [weak self] url in self?.openLink(url) }
        return pane
    }

    private let composerDelegate = ComposerDelegate()

    private final class ComposerDelegate: NSObject, NSTextViewDelegate {
        var onChange: (() -> Void)?
        func textDidChange(_ notification: Notification) { onChange?() }
    }

    @objc private func closePressed() { close(animated: true) }

    /// (2026-12-11) The off note's "Turn on Agents": the same switch as Settings ▸ Agents. The pane follows through
    /// `agentsEnabledChanged` (the chooser appears).
    @objc private func turnOnPressed() {
        AereSettings.shared.setAgentsEnabled(true)
        refreshAll()
    }

    @objc private func newChatPressed() {
        stopWatching()
        endChat()
        refreshAll()
    }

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
        if !on {
            stopWatching()
            endChat()
        }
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
        } else {
            pane.mode = .chooser
            pane.titleLabel.stringValue = "Agent"
            pane.headerLogo.logo = nil
            loadChoices()
        }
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
            guard let self, self.choicesGeneration == generation else { return }
            self.applyChoices(list)
        }
    }

    private func applyChoices(_ list: [AgentPaneAgentChoice]) {
        choices = list
        guard let pane = view else { return }
        pane.setChoices(list, target: self, action: #selector(agentPicked(_:)))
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
        if wasRunning, !running, let id = chat?.openSessionID {
            // The turn ended: the agent's tab stops saying it is browsing until the next call.
            AgentSessionManager.shared.sessions[id]?.setIdle(true)
        }
        wasRunning = running
        pane.isTurnRunning = running
        let name = chat?.choice.displayName ?? "the agent"
        switch chat?.phase {
        case nil: pane.statusLabel.stringValue = AereSettings.shared.agentsEnabled ? "choose an agent" : "off"
        case .idle, .starting:
            pane.statusLabel.stringValue = "starting…"
            pane.composer.placeholder = "Starting \(name)…"
        case .ready:
            pane.statusLabel.stringValue = "ready"
            pane.composer.placeholder = "Ask \(name)…"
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
        pane.sendButton.isEnabled = chat?.phase == .ready
        refreshWorking()
        refreshEmpty()
        if running, statusTimer == nil {
            statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPhase() }
            }
        } else if !running {
            statusTimer?.invalidate()
            statusTimer = nil
        }
    }

    private var wasRunning = false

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
        startChat(match.choice)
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
            let list = await launcher.choices()
            guard self.chat == nil else { return }
            self.applyChoices(list)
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

    /// Starts a chat with `choice` (closing any chat first).
    func startChat(_ choice: AgentPaneAgentChoice, model: String? = nil) {
        endChat()
        let chat = AgentPaneChat(choice: choice, model: model ?? choice.models.first)
        self.chat = chat
        chipsOn = [.page]
        pageTextSentFor = nil
        if pickedSelection != nil { chipsOn.insert(.selection) }
        chat.onChange = { [weak self, weak chat] change in
            guard let self, let chat, chat === self.chat else { return }
            self.chatChanged(change)
        }
        refreshAll()
        view.map { browserWindowFocus($0.composer) }
        Task { await chat.start() }
    }

    private func browserWindowFocus(_ view: NSView) {
        guard let window = browser?.window else { return }
        window.makeFirstResponder(view)
    }

    /// Ends the chat (idempotent).
    func endChat() {
        guard let chat else { return }
        if let session = chat.openSessionID, session == watchSessionID { stopWatching() }
        chat.onChange = nil
        chat.close()
        self.chat = nil
        // (#1748) The header's clock stops with the chat: with Agents switched off mid-turn `refreshAll` returns before
        // `refreshPhase`, and the 1 s timer used to tick on in an idle pane.
        statusTimer?.invalidate()
        statusTimer = nil
        view?.setPermissionCard(nil)
        view?.isTurnRunning = false
        view?.plan.show([])
        view?.closeMenu()
        view?.transcript.setWorking(phrase: nil, seconds: nil)
        view?.composerCard.setFiles([])
        refreshSessions()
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
            if let request = chat.pendingPermission {
                if pane.permissionCard?.request.id != request.id {
                    let card = AgentPanePermissionCard(request: request, agentName: chat.choice.displayName)
                    // (#1739) The answer names its own question: a card that was replaced never answers the next one.
                    let requestID = request.id
                    card.onAnswer = { [weak self, weak chat] option in
                        guard let self, let chat, chat === self.chat else { return }
                        chat.answerPermission(requestID: requestID, optionID: option)
                    }
                    pane.setPermissionCard(card)
                    if isWatching { setWatching(false) }
                }
            } else {
                pane.setPermissionCard(nil)
            }
            refreshWorking()
        }
    }

    /// The working mark under the last row: what the agent does now and the seconds so far.
    private func refreshWorking() {
        guard let pane = view else { return }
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
        guard !text.isEmpty || hasFiles, chat.phase == .ready else { return }
        if text.isEmpty { text = chat.attachments.pending.count == 1 ? "Take a look at this file." : "Take a look at these files." }
        pane.closeMenu()
        isSending = true
        let chips = visibleChips.filter { chipsOn.contains($0) }
        let embedded = chat.agentInfo?.acceptsEmbeddedContext ?? false
        // This page: the text goes with the first message about a page, then again only when the page changed.
        let pageKey = (browser.selectedTab as? WebKitTab).flatMap { AgentPaneContext.cleaned($0.state.currentItemURL ?? $0.state.url, dropQuery: false) }
        let sendsText = pageKey != nil && pageKey != pageTextSentFor
        let picked = pickedSelection
        Task { [weak self, weak chat, weak browser] in
            guard let browser else { return }
            let gathered = await AgentPaneContext.gather(Set(chips), from: browser, agent: chat?.choice.kind ?? .claude,
                                                         embedded: embedded, pageText: sendsText, selection: picked)
            guard let self else { return }
            self.isSending = false
            guard let chat, chat === self.chat, chat.phase == .ready else { return }
            if chat.send(text, context: gathered.blocks, contextNames: gathered.names) {
                self.sentMessages += 1
                if let session = chat.openSessionID {
                    AgentPaneContext.audit(gathered, session: session, agentName: chat.choice.displayName)
                }
                self.view?.composer.string = ""
                self.view?.composer.needsDisplay = true
                self.view?.composerDidChange()
                self.chipsOn = self.chipsOn.filter { !$0.isOneShot }
                if chips.contains(.page), sendsText { self.pageTextSentFor = pageKey }
                if chips.contains(.selection) { self.pickedSelection = nil }
                self.refreshChips()
            }
        }
    }

    /// Esc / Stop.
    func cancelTurn() {
        guard let chat, chat.isRunning else { return }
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
        guard isOpen, let pane = view, let chat, chat.isRunning else { return false }
        let responder = browser?.window?.firstResponder as? NSView
        let focused = responder.map { $0.isDescendant(of: pane) } ?? false
        guard focused || pane.permissionCard != nil else { return false }
        escCancels += 1
        chat.cancel()
        return true
    }

    // MARK: Chips

    /// The chips this pane offers now (history only when allowed for the chat's agent; the selection only while one
    /// was picked on the page).
    var visibleChips: [AgentPaneChipKind] {
        var kinds: [AgentPaneChipKind] = [.page]
        if pickedSelection != nil { kinds.append(.selection) }
        kinds.append(.tabs)
        if let kind = chat?.choice.kind, AgentPaneContext.historyAllowed(for: kind) { kinds.append(.history) }
        return kinds
    }

    /// The chips the add menu lists (the selection comes from the page's selection popup instead).
    var menuChips: [AgentPaneChipKind] { visibleChips.filter { $0 != .selection } }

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

    /// Turns one kind of page context on or off (the add menu's toggles).
    func toggleChip(_ kind: AgentPaneChipKind) {
        guard visibleChips.contains(kind) else { return }
        if chipsOn.contains(kind) { chipsOn.remove(kind) } else { chipsOn.insert(kind) }
        refreshChips()
    }

    /// The composer: files waiting, context tokens, the hint, the model and options pills.
    private func refreshChips() {
        guard let pane = view else { return }
        let card = pane.composerCard
        let visible = visibleChips
        let on = chipsOn.intersection(visible)
        card.setTokens(visible.filter { on.contains($0) })
        card.setFiles(chat?.attachments.pending ?? [])
        var hint = ""
        if on.isEmpty, chat?.attachments.pending.isEmpty ?? true { hint = "only what you type" }
        if browser?.isIncognito == true { hint = "nothing from private windows" }
        card.hint.stringValue = hint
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
        default: items = optionsMenuItems(); anchor = pane.composerCard.optionsButton
        }
        if openMenuName == name, let menu = pane.popUpMenu {
            menu.setItems(items)
            pane.needsLayout = true
            return
        }
        let menu = AgentPaneMenuView(name: name, items: items)
        menu.onPick = { [weak self] item in self?.menuPicked(item) }
        pane.openMenu(menu, from: anchor)
        openMenuName = name
    }

    /// (2026-12-12) Compact: a row of icons to add things, then what goes with the message, one line each.
    private func addMenuItems() -> [AgentPaneMenuItem] {
        let canAdd = (chat?.attachments.pending.count ?? 0) < AgentPaneAttachmentStore.maxFiles
        let images = chat?.agentInfo?.acceptsImages ?? true
        let agent = chat?.choice.displayName ?? "This agent"
        let canShoot = canAdd && browser?.isIncognito != true && browser?.selectedTab is WebKitTab
        var items: [AgentPaneMenuItem] = [
            .tile("aere.agentPane.add.files", "Files", glyph: .note, help: "Attach files (⌘U)", isEnabled: canAdd),
            .tile("aere.agentPane.add.photos", "Photos", glyph: .photo,
                  help: images ? "Attach photos" : "\(agent) gets the photo's path, not the picture", isEnabled: canAdd),
            .tile("aere.agentPane.add.screenshot", "Screenshot", glyph: .screenshot, help: "A picture of this page as you see it",
                  isEnabled: canShoot),
            .heading("Send with the message"),
        ]
        if browser?.isIncognito == true {
            items.append(.note("Nothing is sent from private windows."))
        }
        for kind in menuChips {
            items.append(AgentPaneMenuItem(kind: .toggle, id: kind.identifier, title: kind.title, detail: AgentPaneTokenView.help(kind),
                                           isOn: chipsOn.contains(kind)))
        }
        return items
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
        case "aere.agentPane.add.screenshot":
            pane.closeMenu()
            attachScreenshot()
        default:
            if item.id.hasPrefix("aere.agentPane.command.") {
                let name = String(item.id.dropFirst("aere.agentPane.command.".count))
                pane.closeMenu()
                pane.composer.string = "/\(name) "
                pane.composer.needsDisplay = true
                pane.composerDidChange()
                browserWindowFocus(pane.composer)
                return
            }
            if let kind = AgentPaneChipKind.allCases.first(where: { $0.identifier == item.id }) {
                toggleChip(kind)
                reopenMenu("add")  // toggles keep the menu open
            } else if let pick = menuChoices[item.id] {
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

    /// + ▸ Screenshot of this page: the visible page as a PNG.
    func attachScreenshot() {
        guard let browser, !browser.isIncognito, let tab = browser.selectedTab as? WebKitTab else { return }
        let host = tab.state.url?.host() ?? "page"
        tab.snapshot(width: 1440) { [weak self] data in
            guard let self, let chat = self.chat, chat.phase != .closed else { return }
            guard let data else {
                self.browser?.rootView.pageNotice.show("Couldn't take a screenshot of this page.", kind: .problem)
                return
            }
            do {
                try chat.attachments.add(data: data, name: "Screenshot of \(AgentPaneAttachmentStore.cleanName(host)).png", mimeType: "image/png")
            } catch {
                self.browser?.rootView.pageNotice.show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, kind: .problem)
            }
            self.refreshChips()
        }
    }

    /// The empty chat's suggestion: sent as typed, with this tab.
    private func sendSuggestion(_ prompt: String) {
        guard let pane = view, chat?.phase == .ready else { return }
        chipsOn.insert(.page)
        pane.composer.string = prompt
        sendFromComposer()
    }

    // MARK: Other agents' sessions + the Watch tab

    private func refreshSessions() {
        guard let pane = view else { return }
        guard AereSettings.shared.agentsEnabled else {
            pane.setExternalRows([])
            pane.showsTabs = false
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
        // The Watch tab: the watched tab while it lives, else the chat's current agent tab.
        if let watched = watchTabID, AgentTabLookup.tab(AgentTabID(watched)).map({ $0.isClosed }) ?? true {
            stopWatching()
        }
        // (2026-12-12) Watching this chat's agent and it moved to another tab (a page "in a new tab", in the agent window
        // behind the others): Watch moves with it, and the page it left goes home.
        if pane.isWatching, watchFollowsChat, let current = chatAgentTabID, let watched = watchTabID, watched != current,
           watch(tabID: current, session: chat?.openSessionID) {
            return   // `watch` refreshed the pane
        }
        let candidate = watchCandidate
        pane.showsTabs = candidate != nil
        if let id = candidate, let tab = AgentTabLookup.tab(AgentTabID(id)) {
            // Follows the page's title as it changes (one observation of that tab's state).
            if watchTitleTabID != id {
                watchTitleLoop?.cancel()
                watchTitleTabID = id
                watchTitleLoop = ObservationLoop { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.applyWatchTitle(tab.state.title)
                }
            }
        } else {
            watchTitleLoop?.cancel()
            watchTitleLoop = nil
            watchTitleTabID = nil
        }
    }

    private var watchTitleLoop: ObservationLoop?
    private var watchTitleTabID: UUID?

    private func applyWatchTitle(_ pageTitle: String) {
        guard let pane = view else { return }
        let title = AgentAttentionCaption.singleLine(pageTitle.isEmpty ? "Agent tab" : pageTitle, limit: 36)
        guard pane.watchTab.title != title else { return }
        pane.watchTab.title = title
        pane.watchTab.setAccessibilityLabel(title)
        pane.needsLayout = true
    }

    /// True when the Watch tab shows this chat's own agent (not another agent's session picked from its row).
    private var watchFollowsChat: Bool { watchSessionID == nil || watchSessionID == chat?.openSessionID }

    /// The tab the Watch chip names and a press shows: another agent's tab picked from its row while it lives; for this
    /// chat's agent, the tab it works in now (it moves on to new tabs), else the one watched last.
    var watchCandidate: UUID? {
        watchFollowsChat ? (chatAgentTabID ?? watchTabID) : (watchTabID ?? chatAgentTabID)
    }

    /// The chat's agent tab (its current one, else its newest).
    var chatAgentTabID: UUID? {
        guard let id = chat?.openSessionID, let session = AgentSessionManager.shared.sessions[id] else { return nil }
        let live = session.liveTabs
        if let current = session.currentTabID, live.contains(where: { $0.id == current }) { return current }
        return live.last?.id
    }

    private func sessionID(of row: NSView?) -> AgentSessionID? {
        externalRows.first { row?.isDescendant(of: $0.value) ?? false }?.key
    }

    @objc private func externalWatchPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        watch(tabID: tab, session: id)
    }

    @objc private func externalTakeOverPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        AgentSessionManager.shared.takeOver(tab: tab)
        watch(tabID: tab, session: id)
    }

    @objc private func externalStopPressed(_ sender: NSView) {
        guard let id = sessionID(of: sender), let tab = AgentMonitorCenter.shared.entry(for: id)?.tabID else { return }
        AgentSessionManager.shared.stop(tab: tab)
    }

    @objc private func chatTabPressed() { setWatching(false) }

    @objc private func watchTabPressed() {
        if let id = watchCandidate {
            watch(tabID: id, session: watchFollowsChat ? chat?.openSessionID : watchSessionID)
        }
    }

    var isWatching: Bool { view?.isWatching ?? false }

    /// Shows `tabID`'s live page in the Watch tab (borrowed from wherever it is; never reloaded). False when it can't.
    @discardableResult
    func watch(tabID: UUID, session: AgentSessionID?) -> Bool {
        guard let pane = view, let tab = AgentTabLookup.tab(AgentTabID(tabID)), !tab.isClosed,
              !tab.profile.isIncognito, !(browser?.isIncognito ?? true) else { return false }
        if watchTabID != tabID { stopWatching() }
        // (#1743) Another window's pane watching the same tab gives it back first: one borrower at a time, and the web
        // view always goes home to the agent window's pane, never to a pane that only borrowed it.
        for other in Self.all where other !== self && other.watchTabID == tabID { other.stopWatching() }
        // The monitor's lens gives the web view back to its pane first (the lens and the pane never both hold it).
        AgentMonitorController.shared.releaseLens(tabID: tabID)
        watchTabID = tabID
        watchSessionID = session
        if tab.state.isHibernated || tab.webView == nil { tab.wake() }
        // (#1744) The tab closing while watched ends Watch at once (it used to leave an empty Watch tab and a stale
        // lending record until some session change came by).
        if watchCloseTab !== tab {
            watchCloseTab?.unwatchClose(watchCloseToken)
            watchCloseTab = tab
            watchCloseToken = tab.watchClose { [weak self] in
                guard let self, self.watchTabID == tabID else { return }
                self.watchCloseTab = nil
                self.watchCloseToken = nil
                self.stopWatching()
                self.refreshSessions()
            }
        }
        pane.watchPane.borrow(tab)
        pane.isWatching = true
        pane.showsTabs = true
        refreshSessions()
        AgentMonitorController.shared.refreshFromPane()
        return true
    }

    /// Back to the Chat tab: the web view returns to its pane.
    func setWatching(_ on: Bool) {
        if on { watchTabPressed(); return }
        guard let pane = view, pane.isWatching else { return }
        pane.watchPane.returnBorrowed()
        pane.isWatching = false
        AgentMonitorController.shared.refreshFromPane()
    }

    private weak var watchCloseTab: WebKitTab?
    private var watchCloseToken: UUID?
    /// Close watchers this pane holds (tests: none after Watch ends).
    var watchCloseRegistrations: Int { watchCloseToken == nil ? 0 : 1 }

    func stopWatching() {
        watchCloseTab?.unwatchClose(watchCloseToken)
        watchCloseTab = nil
        watchCloseToken = nil
        if let pane = view, pane.isWatching || pane.watchPane.holdsBorrowedTab {
            pane.watchPane.returnBorrowed()
            pane.isWatching = false
            AgentMonitorController.shared.refreshFromPane()
        }
        watchTabID = nil
        watchSessionID = nil
    }

    /// The web view the Watch tab holds now (tests).
    var watchedWebView: WKWebView? { view?.watchPane.hostedWebView }
}

// MARK: - Feature

@MainActor
enum AgentPaneFeature {
    private static var observer: NSObjectProtocol?
    /// Under the XCTest host the monitor's Expand / Take over open the pane only when this is set.
    static var routesExpandUnderTests = false

    /// Called once from `AgentSessionsFeature.install()`: one settings observer, no work while Agents is off.
    static func install() {
        guard observer == nil else { return }
        // Files a crashed or force-quit run left behind for its chats.
        AgentPaneAttachmentStore.removeLeftovers()
        observer = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                          queue: .main) { note in
            let on = (note.userInfo?["enabled"] as? Bool) ?? AereSettings.shared.agentsEnabled
            MainActor.assumeIsolated {
                for controller in AgentPaneController.all { controller.agentsEnabledChanged(on) }
            }
        }
    }

    /// Tests: closes every pane and resets the hooks.
    static func resetForTests() {
        routesExpandUnderTests = false
        for controller in AgentPaneController.all { controller.close(animated: false) }
        AgentPaneChat.flushDelay = 1.0 / 60
        AgentPanePermissionCard.answerGuardDelay = 0.5
        BrowserRootView.holdsAgentPaneClock = false
        AgentPaneContext.resetForTests()
    }

    /// The monitor's Expand / Take over: the session's chat in the pane of the person's front browser window (opening
    /// it) with the agent tab in the Watch tab. False when no window can show it (the monitor then does what it did
    /// before: brings the agent window in front).
    static func handleExpand(_ request: AgentMonitorExpandRequest) -> Bool {
        if AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting {
            guard routesExpandUnderTests else { return false }
        }
        let controller: AgentPaneController
        if let owner = AgentPaneController.owner(of: request.sessionID) {
            controller = owner
        } else {
            guard let browser = AgentSessionManager.shared.userBrowser(), !browser.isIncognito else { return false }
            controller = browser.agentPaneController
        }
        guard controller.open(animated: true) else { return false }
        let watched = controller.watch(tabID: request.tabID, session: request.sessionID)
        if !(AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting), let window = controller.browser?.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return watched
    }
}
