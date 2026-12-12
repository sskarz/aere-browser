//
//  AgentPaneController.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) One browser window's Agent pane: opening / closing it (⇧⌘A, View ▸ Agent Pane, the Command
//  Bar, the monitor's Expand / Take over), the chat it holds, the context chips, the permission card, Esc, the Watch
//  tab (the agent tab's live web view, borrowed from the agent window's pane and given back), and other agents'
//  sessions as condensed rows.
//
//  Rules: a private window has no pane (refused with a page notice); nothing starts until the pane is open AND the
//  person picks an agent; with Agents off the pane only says so; closing the chat, the pane or the window, or turning
//  Agents off, closes the agent's process, revokes its MCP key and closes its session.
//

import AereAgentKit
import AppKit
import Foundation
import WebKit

@MainActor
final class AgentPaneController {
    private(set) weak var browser: BrowserWindowController?
    private(set) var view: AgentPaneView?
    private(set) var chat: AgentPaneChat?
    private(set) var choices: [AgentPaneAgentChoice] = []
    private(set) var chipsOn: Set<AgentPaneChipKind> = [.page]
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
        for (_, chip) in pane.chipButtons {
            chip.target = self
            chip.action = #selector(chipPressed(_:))
        }
        pane.composer.onSubmit = { [weak self] in self?.sendFromComposer() }
        pane.composer.delegate = composerDelegate
        composerDelegate.onChange = { [weak pane] in pane?.composerDidChange() }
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
            MainActor.assumeIsolated { self?.refreshSessions() }
        })
        observers.append(center.addObserver(forName: AgentSessionDirectory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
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
            pane.unavailableLabel.stringValue = "Agents are switched off. Turn them on to chat with a coding agent (Claude Code, Codex, Gemini CLI or Copilot) here. It's the same switch as Settings ▸ Agents ▸ Let coding agents use Aere."
            pane.titleLabel.stringValue = "Agent"
            pane.statusLabel.stringValue = "off"
            pane.setExternalRows([])
            refreshChips()
            return
        }
        pane.offersTurnOn = false
        if let chat {
            pane.mode = .chat
            pane.titleLabel.stringValue = chat.choice.displayName
            pane.transcript.reload(chat.entries)
            pane.plan.show(chat.plan)
        } else {
            pane.mode = .chooser
            pane.titleLabel.stringValue = "Agent"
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
        case .running:
            pane.statusLabel.stringValue = "working · \(Self.elapsed(chat?.turnStartedAt))"
            pane.composer.placeholder = "Ask \(name)…"
        case .failed(let why):
            pane.statusLabel.stringValue = AgentAttentionCaption.singleLine(why, limit: 60)
            pane.composer.placeholder = "Start a new chat to try again"
        case .closed:
            pane.statusLabel.stringValue = "ended"
        }
        pane.statusLabel.setAccessibilityValue(statusValue)
        pane.sendButton.isEnabled = chat?.phase == .ready
        if running, statusTimer == nil {
            statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPhase() }
            }
        } else if !running {
            statusTimer?.invalidate()
            statusTimer = nil
        }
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
                // Installed, but something only the person can give is still missing (Gemini's API key).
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
        refreshSessions()
    }

    private func chatChanged(_ change: AgentPaneChat.Change) {
        guard let pane = view, let chat else { return }
        switch change {
        case .entries(let indexes):
            pane.transcript.apply(chat.entries, changed: indexes)
        case .reloaded:
            pane.transcript.reload(chat.entries)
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
        }
    }

    // MARK: Sending

    @objc private func sendPressed() { sendFromComposer() }
    @objc private func stopPressed() { cancelTurn() }

    /// Return in the composer / Send.
    func sendFromComposer() {
        guard let pane = view, let chat, let browser, !isSending else { return }
        let text = pane.composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, chat.phase == .ready else { return }
        isSending = true
        let chips = visibleChips.filter { chipsOn.contains($0) }
        let embedded = chat.agentInfo?.acceptsEmbeddedContext ?? false
        Task { [weak self, weak chat, weak browser] in
            guard let browser else { return }
            let gathered = await AgentPaneContext.gather(Set(chips), from: browser, agent: chat?.choice.kind ?? .claude,
                                                         embedded: embedded)
            guard let self else { return }
            self.isSending = false
            guard let chat, chat === self.chat, chat.phase == .ready else { return }
            if chat.send(text, context: gathered.blocks, contextNames: gathered.names) {
                self.sentMessages += 1
                if let session = chat.openSessionID {
                    AgentPaneContext.audit(gathered, session: session, agentName: chat.choice.displayName)
                }
                self.view?.composer.string = ""
                self.view?.composerDidChange()
                self.chipsOn = self.chipsOn.filter { !$0.isOneShot }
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
        guard isOpen, let pane = view, let chat, chat.isRunning else { return false }
        let responder = browser?.window?.firstResponder as? NSView
        let focused = responder.map { $0.isDescendant(of: pane) } ?? false
        guard focused || pane.permissionCard != nil else { return false }
        escCancels += 1
        chat.cancel()
        return true
    }

    // MARK: Chips

    /// The chips this pane offers now (history only when allowed for the chat's agent).
    var visibleChips: [AgentPaneChipKind] {
        var kinds: [AgentPaneChipKind] = [.page, .pageText, .selection, .tabs]
        if let kind = chat?.choice.kind, AgentPaneContext.historyAllowed(for: kind) { kinds.append(.history) }
        return kinds
    }

    @objc private func chipPressed(_ sender: ScribbleNSButton) {
        guard let pane = view, let kind = pane.chipButtons.first(where: { $0.value === sender })?.key else { return }
        if chipsOn.contains(kind) { chipsOn.remove(kind) } else { chipsOn.insert(kind) }
        refreshChips()
    }

    private func refreshChips() {
        guard let pane = view else { return }
        let visible = visibleChips
        let on = chipsOn.intersection(visible)
        var hint: String
        if on.isEmpty {
            hint = "Sends only what you type"
        } else if on == [.page] {
            hint = "Sends this tab's title + address"
        } else {
            hint = "Sends " + AgentPaneChipKind.allCases.filter { on.contains($0) }.map { $0.title.lowercased() }.joined(separator: ", ")
        }
        if browser?.isIncognito == true { hint = "Nothing from private windows" }
        pane.setChips(visible: visible, on: on, hint: hint)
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
        let candidate = watchTabID ?? chatAgentTabID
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
        if let id = watchTabID ?? chatAgentTabID {
            watch(tabID: id, session: watchSessionID ?? chat?.openSessionID)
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
