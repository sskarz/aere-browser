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
    private(set) var chat: AgentPaneChat?
    private(set) var chipsOn: Set<AgentPaneChipKind> = []
    /// Text picked on a page with the selection popup's agent button, sent with the next message.
    private(set) var pickedSelection: AgentPanePickedSelection?
    /// (2026-12-12) The chat is a tab of the window (full width) instead of beside the page.
    private(set) var isInTab = false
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
        all.first { $0.chat?.openSessionID == session }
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
        if isOpen { close(animated: true) } else { open(animated: true) }
    }

    /// Whether another window's chat has the agent session `id`, or is starting on it.
    static func sessionInUse(_ id: String, besides me: AgentPaneController) -> Bool {
        all.contains { other in
            guard other !== me, let chat = other.chat else { return false }
            // (Review) Only a chat that is starting or live holds its session; a failed or closed one doesn't.
            guard chat.phase == .starting || chat.phase == .ready || chat.phase == .running else { return false }
            return chat.agentSessionID == id || (chat.agentSessionID == nil && chat.resume?.id == id)
        }
    }

    /// Where the chat opened last (`side` / `tab`), kept for the next time.
    static let placementKey = "aere.agentPane.placement"

    /// Opens the pane (refused in a private window). Returns false when refused.
    @discardableResult
    func open(animated: Bool) -> Bool {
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
        if AereSettings.shared.defaults.string(forKey: Self.placementKey) == "tab" {
            isInTab = true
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
    func openAsTab() {
        guard let browser, let pane = view, !isInTab else { return }
        if pane.window.map({ $0.firstResponder.map { ($0 as? NSView)?.isDescendant(of: pane) ?? false } ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        // No slide-out: the same view moves into the page card right away, and a landing motion would take it out again.
        browser.rootView.setAgentPane(nil, animated: false)
        isInTab = true
        pane.isInTab = true
        AereSettings.shared.defaults.set("tab", forKey: Self.placementKey)
        browser.showAgentChatTab()
    }

    /// (2026-12-12) The chat goes back beside the page; its tab row goes away. The chat goes on.
    func moveToSide() {
        guard let browser, let pane = view, isInTab else { return }
        isInTab = false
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

    /// Puts the focus in the message field (when the chat shows one).
    func focusComposer() {
        guard let pane = view, pane.mode == .chat, pane.window != nil else { return }
        browserWindowFocus(pane.composer)
    }

    /// Closes the pane and ends its chat (the agent's process, key and session).
    func close(animated: Bool) {
        guard let browser, view != nil else { return }
        endChat()
        stopObserving()
        if let pane = view, browser.window?.firstResponder.map({ ($0 as? NSView)?.isDescendant(of: pane) ?? false }) == true {
            browser.window?.makeFirstResponder(nil)
        }
        if isInTab {
            isInTab = false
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
        offeredLastChat = true
        endChat()
        refreshAll()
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
        if !on { endChat() }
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
            guard let self, self.choicesGeneration == generation else { return }
            self.applyChoices(list)
        }
    }

    private func applyChoices(_ list: [AgentPaneAgentChoice]) {
        guard let pane = view else { return }
        // (2026-12-12) Opening the pane goes back to the last chat where it left off (once per opening; New Chat then
        // shows the picker), when its agent is still here.
        if !offeredLastChat, chat == nil, settingUp == nil {
            offeredLastChat = true
            // Never a second process on a session another window's chat is using.
            if let last = AgentPaneLastChat.load(), let choice = list.first(where: { $0.kind == last.kind }), choice.isAvailable,
               !Self.sessionInUse(last.sessionID, besides: self) {
                startChat(choice, resume: last.resume)
                return
            }
        }
        pane.setChoices(list, last: chooserLast(in: list), signedOut: AgentPaneSignInMemory.load(), target: self,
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
        pane.offersHistory = chat?.canListSessions ?? false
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
        // (2026-12-13) Signed out last time: open the agent's own sign-in when Aere can, else just try again (the chat
        // then says how to sign in).
        if AgentPaneSignInMemory.load().contains(match.choice.kind) {
            AgentPaneSignInMemory.set(match.choice.kind, needsSignIn: false)
            if let launcher = AgentPaneServices.launcher, launcher.openSignIn(match.choice.kind) {
                pane.setChoiceNote(match.choice.kind, "Finish signing in in the Terminal window Aere opened, then press here again.",
                                   buttonEnabled: true)
                return
            }
        }
        startChat(match.choice)
    }

    /// "Keep going": reopens the last chat with the agent on the chooser's big card.
    @objc private func resumeLastPicked(_ sender: ScribbleNSButton) {
        guard let pane = view, let last = AgentPaneLastChat.load(),
              let choice = pane.chooserButtons.first(where: { $0.choice.kind == last.kind })?.choice, choice.isAvailable,
              !Self.sessionInUse(last.sessionID, besides: self) else { return }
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
        let canResume = !Self.sessionInUse(lastChat.sessionID, besides: self)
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
    func startChat(_ choice: AgentPaneAgentChoice, model: String? = nil, resume: AgentPaneResume? = nil) {
        endChat()
        offeredLastChat = true
        let chat = AgentPaneChat(choice: choice, model: model ?? choice.models.first, resume: resume)
        chat.homeWindow = browser
        self.chat = chat
        chipsOn = []
        resetHistory()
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
        default:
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
                self.historyError = "Couldn't get the chats: \(AgentPaneChat.describe(failure))"
            }
            if self.openMenuName == "history" { self.reopenMenu("history") }
        }
    }

    /// Picks an earlier chat: the agent starts again on it, its messages shown as they were.
    private func reopen(_ session: AgentChatSessionSummary) {
        guard let chat, let pane = view else { return }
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
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneController.placementKey)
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
        if !(AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting), let window = browser.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return browser.selectedTabID == request.tabID
    }
}
