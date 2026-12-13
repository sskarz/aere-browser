//
//  AgentAccountsSectionView.swift
//  Aere Browser
//
//  (M18 Phase 4) Settings ▸ Agents ▸ "Accounts and keys". Owned by the credentials stream; the page
//  (`AgentsSettingsPageView`, settings-ui stream) embeds it only through this interface:
//    init(frame:), refresh(), height(forWidth:), onNeedsRelayout.
//  (Settings redesign 2026-12-11) The page shows it in two parts. `init(frame:)` (part `.chatGPT`) is the ChatGPT
//  sign-in alone, drawn as one compact line ("ChatGPT plan · Not signed in   [Sign In]") under the Codex row of
//  "Your agents" (`aere.settings.agents.accounts`). (2026-12-13) That line is Codex's own account: its status comes from
//  Codex (`account/read`), Sign In runs Codex's own browser sign-in and Sign Out is `account/logout`; nothing is kept
//  in Aere's Keychain for it. `init(frame:part: .keys)` is "Other AI services"
//  (`aere.settings.agents.apiKeys`): the profile caption and Claude / Copilot notes, Connect OpenRouter, the API keys
//  and the local model, shown only under "Show advanced settings" (out of the view tree, never refreshed, while hidden).
//
//  Ids (all AppKit, so tests find and press them):
//    aere.settings.agents.accounts                    the section
//    aere.settings.agents.accounts.caption            "Accounts for the profile “<name>”…" (accessibility help = profile name)
//    aere.settings.agents.accounts.claudeNote / .copilotNote / .openCodeNote
//    aere.settings.agents.account.<option>            the row (<option>: chatgpt, openrouter, anthropic, openai, gemini,
//                                                     openrouterKey, local)
//      .title  .detail  .status (accessibility help = connected | notConnected | waiting; the ChatGPT line also
//               checking | notInstalled | unknown | apiKey | other | signingOut)  .problem
//      .connect   (browser sign-ins; its title is Cancel and its value "waiting" while the browser is open)
//      .field     (API keys: a secure field; local model: the base URL)  .save  .remove (two presses, value "armed")
//      .preset.<ollama|lmstudio>  (local model address presets)
//  A secret is never in a label, value, help or tooltip: a saved key shows its last four characters only, and the key
//  field is cleared as soon as the key is saved.
//

import AereAgentKit
import AppKit
import Foundation

final class AgentAccountsSectionView: NSView, NSTextFieldDelegate {
    /// The page calls this after its own layout changes; the section calls `onNeedsRelayout` when its height changes.
    var onNeedsRelayout: (() -> Void)?
    /// (2026-12-12) The OpenAI mark before "ChatGPT plan".
    private let chatGPTLogo = AgentBrandLogoView(logo: .openai, size: 18)

    private final class Row {
        let option: AgentAccountOption
        let title: NSTextField
        let detail = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary)
        let status = ScribbleLabels.body("", size: 12, swatch: .inkSecondary, weight: .semibold)
        let problem = ScribbleLabels.body("", size: 11.5, swatch: .accent)
        var connect: ScribbleNSButton?
        var save: ScribbleNSButton?
        var remove: ScribbleNSButton!
        var keyBox: AgentSecretFieldBox?
        var urlBox: ScribbleFieldBox?
        var presets: [(AgentLocalModelPreset, ScribbleNSButton)] = []
        var task: Task<Void, Never>?
        /// (ChatGPT line) Codex is signing out.
        var signingOut = false
        var armed = false
        var armTimer: Timer?

        init(option: AgentAccountOption) {
            self.option = option
            title = ScribbleLabels.body(option.title, size: 13, swatch: .ink, weight: .semibold)
            detail.stringValue = option.detail
            detail.lineBreakMode = .byWordWrapping
            detail.maximumNumberOfLines = 0
            problem.lineBreakMode = .byWordWrapping
            problem.maximumNumberOfLines = 0
            status.alignment = .right
        }
    }

    /// Which rows this section holds.
    enum Part {
        /// Sign in with ChatGPT, one compact line (the Codex row on the main page).
        case chatGPT
        /// The profile caption and notes, Connect OpenRouter, API keys and the local model (advanced).
        case keys
    }

    let part: Part
    private let headerLabel: NSTextField
    private let captionLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private let claudeNote = ScribbleLabels.body(AgentAccountCatalog.claudeNote, size: 11.5, swatch: .inkSecondary)
    private let copilotNote = ScribbleLabels.body(AgentAccountCatalog.copilotNote, size: 11.5, swatch: .inkSecondary)
    /// (2026-12-13) Who uses the keys and the local model below: OpenCode.
    private let openCodeNote = ScribbleLabels.body(AgentAccountCatalog.openCodeNote, size: 11.5, swatch: .inkSecondary)
    private var rows: [Row] = []
    private var target: AgentCredentials.Target?
    private var accounts: [AgentAccountInfo] = []
    private var loadGeneration = 0
    /// (Part `.chatGPT`) What Codex said about its account; nil until the first answer.
    private var codexLookup: AgentCredentials.CodexAccountLookup?
    private var codexGeneration = 0
    private var codexReadAt: Date?
    /// A window becoming key re-asks Codex at most this often (each ask starts `codex app-server` briefly).
    static var codexRefreshInterval: TimeInterval = 5
    /// (Polish 2026-12-13) How long one ask may take before the line gives up with "Couldn't check your plan" and a
    /// Try Again button (finding Codex reads the login shell, and Codex itself can hang: the line said "Checking…"
    /// forever). Tests lower it.
    static var codexCheckTimeout: TimeInterval = 10
    /// (Polish 2026-12-13) The last ask couldn't run because Agents are off (the line says so instead of "Checking…").
    private var codexWaitsForAgents = false
    private var observer: NSObjectProtocol?
    /// How long the first Remove press stays armed.
    static var armSeconds: TimeInterval = 4

    override convenience init(frame frameRect: NSRect) { self.init(frame: frameRect, part: .chatGPT) }

    init(frame frameRect: NSRect, part: Part) {
        self.part = part
        let title = part == .chatGPT ? "ChatGPT plan" : "Other AI services"
        headerLabel = ScribbleLabels.body(title, size: 15, swatch: .ink, weight: .semibold)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, part == .chatGPT ? "aere.settings.agents.accounts" : "aere.settings.agents.apiKeys",
                                label: title)
        if part == .keys {
            ScribbleLabels.identify(captionLabel, "aere.settings.agents.accounts.caption")
            ScribbleLabels.identify(claudeNote, "aere.settings.agents.accounts.claudeNote")
            ScribbleLabels.identify(copilotNote, "aere.settings.agents.accounts.copilotNote")
            ScribbleLabels.identify(openCodeNote, "aere.settings.agents.accounts.openCodeNote")
            for label in [captionLabel, claudeNote, copilotNote, openCodeNote] {
                label.lineBreakMode = .byWordWrapping
                label.maximumNumberOfLines = 0
            }
            [captionLabel, claudeNote, copilotNote, openCodeNote].forEach(addSubview)
        }
        if part == .keys { addSubview(headerLabel) }
        for option in AgentAccountCatalog.options where Self.part(of: option) == part { buildRow(option) }
        if part == .chatGPT, let row = rows.first {
            // One line under the Codex row: "(logo) ChatGPT plan · Not signed in   [Sign In]".
            addSubview(chatGPTLogo)
            row.title.stringValue = "ChatGPT plan"
            row.title.font = AereTheme.nsBodyFont(size: 12.5, weight: .medium)
            row.detail.isHidden = true
            row.status.alignment = .left
            row.status.font = AereTheme.nsBodyFont(size: 12.5)
        }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.window != nil { self?.refresh() } }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The part of the page an account option belongs to.
    static func part(of option: AgentAccountOption) -> Part {
        switch option.kind {
        case .signInChatGPT: .chatGPT
        case .connectOpenRouter, .apiKey, .localModel: .keys
        }
    }

    deinit {
        MainActor.assumeIsolated {
            observer.map(NotificationCenter.default.removeObserver)
            for row in rows { row.task?.cancel(); row.armTimer?.invalidate() }
        }
    }

    override var isFlipped: Bool { true }

    // MARK: - Building

    private func buildRow(_ option: AgentAccountOption) {
        let row = Row(option: option)
        let base = "aere.settings.agents.account.\(option.id)"
        ScribbleLabels.identify(row.title, base + ".title")
        ScribbleLabels.identify(row.detail, base + ".detail")
        ScribbleLabels.identify(row.status, base + ".status")
        ScribbleLabels.identify(row.problem, base + ".problem")
        row.status.setAccessibilityElement(true)
        row.problem.setAccessibilityElement(true)
        [row.title, row.detail, row.status, row.problem].forEach(addSubview)
        switch option.kind {
        case .signInChatGPT, .connectOpenRouter:
            let button = ScribbleNSButton.make(option.actionTitle, identifier: base + ".connect",
                                               style: part == .chatGPT ? .secondary : .primary,
                                               target: self, action: #selector(connectPressed(_:)))
            row.connect = button
            addSubview(button)
        case .apiKey:
            let box = AgentSecretFieldBox(identifier: base + ".field", placeholder: "Paste a key")
            box.field.delegate = self
            row.keyBox = box
            row.save = makeSave(option, base: base)
            addSubview(box)
        case .localModel:
            let box = ScribbleFieldBox(identifier: base + ".field", placeholder: "http://127.0.0.1:11434")
            box.field.delegate = self
            row.urlBox = box
            row.save = makeSave(option, base: base)
            addSubview(box)
            for preset in AgentAccountCatalog.localPresets {
                let button = ScribbleNSButton.make(preset.title, identifier: base + ".preset.\(preset.id)", style: .secondary,
                                                   target: self, action: #selector(presetPressed(_:)))
                row.presets.append((preset, button))
                addSubview(button)
            }
        }
        row.remove = ScribbleNSButton.make("Remove", identifier: base + ".remove", style: .secondary, target: self,
                                           action: #selector(removePressed(_:)))
        addSubview(row.remove)
        rows.append(row)
        apply(row)
    }

    private func makeSave(_ option: AgentAccountOption, base: String) -> ScribbleNSButton {
        let button = ScribbleNSButton.make(option.actionTitle, identifier: base + ".save", style: .primary, target: self,
                                           action: #selector(savePressed(_:)))
        addSubview(button)
        return button
    }

    private func row(forControl sender: NSView) -> Row? {
        guard let id = sender.identifier?.rawValue else { return nil }
        return rows.first { id.hasPrefix("aere.settings.agents.account.\($0.option.id).") }
    }

    // MARK: - Loading

    /// Re-reads the profile and its stored accounts (no secrets are read).
    /// Tests: how many times `refresh()` ran.
    private(set) var refreshCount = 0

    func refresh() { refresh(forceCodex: false) }

    private func refresh(forceCodex: Bool) {
        refreshCount += 1
        if part == .chatGPT {
            // The ChatGPT line is Codex's own account: nothing of it is in Aere's Keychain.
            refreshCodex(force: forceCodex)
            return
        }
        let newTarget = AgentCredentials.shared.target()
        if newTarget != target {
            for row in rows { row.armed = false; clearProblem(row) }
        }
        target = newTarget
        if let target {
            captionLabel.stringValue = "For the profile “\(target.name)” (the one in your front window). Each profile keeps its own accounts."
        } else {
            captionLabel.stringValue = "Open a browser window to choose a profile; accounts belong to a profile."
        }
        captionLabel.setAccessibilityHelp(target?.name ?? "")
        loadGeneration += 1
        let generation = loadGeneration
        guard let target else {
            accounts = []
            rows.forEach(apply)
            needsLayout = true
            onNeedsRelayout?()
            return
        }
        Task { [weak self] in
            let list = await AgentCredentials.shared.accounts(profileID: target.id)
            guard let self, generation == self.loadGeneration else { return }
            self.accounts = list
            self.rows.forEach(self.apply)
        }
    }

    /// Asks Codex who is signed in: only while the line is on screen in a window and Agents are on (each ask starts
    /// Codex briefly, and nothing agent-related runs before that), not while a sign-in runs, and at most every
    /// `codexRefreshInterval` unless forced.
    private func refreshCodex(force: Bool) {
        let agentsOn = AereSettings.shared.agentsEnabled || !AgentCredentials.isRealApp
        if codexWaitsForAgents != !agentsOn {
            codexWaitsForAgents = !agentsOn
            rows.forEach(apply)
        }
        guard rows.first?.task == nil, !(rows.first?.signingOut ?? false), window != nil, !isHiddenOrHasHiddenAncestor,
              agentsOn else { return }
        if !force, let codexReadAt, Date().timeIntervalSince(codexReadAt) < Self.codexRefreshInterval { return }
        codexReadAt = Date()
        codexGeneration += 1
        let generation = codexGeneration
        let timeout = Self.codexCheckTimeout
        Task { [weak self] in
            let lookup = await Self.codexAccount(within: timeout) { [weak self] late in
                // A slow but working Codex: its real answer still replaces "Couldn't check your plan".
                guard let self, generation == self.codexGeneration, case .state = late else { return }
                self.codexLookup = late
                self.rows.forEach(self.apply)
                self.onNeedsRelayout?()
            }
            guard let self, generation == self.codexGeneration else { return }
            self.codexLookup = lookup
            self.rows.forEach(self.apply)
            self.onNeedsRelayout?()
        }
    }

    /// (Polish 2026-12-13) Codex's answer, or `.failed` once `timeout` passes, so the line never stays on "Checking…".
    /// The ask keeps running after the timeout (Codex's own steps may take 20 s each); an answer that arrives later goes
    /// to `late` instead.
    static func codexAccount(within timeout: TimeInterval,
                             late: @escaping @MainActor (AgentCredentials.CodexAccountLookup) -> Void = { _ in })
        async -> AgentCredentials.CodexAccountLookup {
        let answer = CodexCheckAnswer()
        return await withCheckedContinuation { (continuation: CheckedContinuation<AgentCredentials.CodexAccountLookup, Never>) in
            answer.continuation = continuation
            let timer = Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(0, timeout)))
                guard !Task.isCancelled else { return }
                answer.finish(.failed("Couldn't check your plan"))
            }
            Task { @MainActor in
                let lookup = await AgentCredentials.shared.codexAccount()
                timer.cancel()
                if !answer.finish(lookup) { late(lookup) }
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // (Polish 2026-12-13) A line first shown in an already-key window got no key-window notification to start its ask.
        if window != nil, part == .chatGPT { refreshCodex(force: false) }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if part == .chatGPT { refreshCodex(force: false) }
    }

    private func applyCodex(_ row: Row) {
        let busy = row.task != nil
        var signedIn = false
        let value: String
        let text: String
        if row.signingOut {
            value = "signingOut"
            text = "Signing out…"
        } else if busy {
            value = "waiting"
            text = "Waiting for the browser…"
        } else {
            switch codexLookup {
            case nil where codexWaitsForAgents:
                value = "agentsOff"
                text = "Turn on Agents to check"
            case nil:
                value = "checking"
                text = "Checking…"
            case .notInstalled?:
                value = "notInstalled"
                text = "Set up Codex first"
            case .failed?:
                // (Polish 2026-12-13) Plain words, and the button becomes Try Again.
                value = "unknown"
                text = "Couldn't check your plan"
            case .state(let state)?:
                switch state {
                case .chatGPT(let email, _):
                    value = "connected"
                    signedIn = true
                    text = email.map { "Signed in as \($0)" } ?? "Signed in"
                case .apiKey:
                    value = "apiKey"
                    text = "Codex uses an API key"
                case .other:
                    value = "other"
                    text = "Codex is signed in another way"
                case .signedOut:
                    value = "notConnected"
                    text = "Not signed in"
                }
            }
        }
        row.status.stringValue = text
        row.status.setAccessibilityHelp(value)
        let retry = !busy && !row.signingOut && codexCheckFailed
        let buttonTitle = busy ? "Cancel" : retry ? "Try Again" : row.option.actionTitle
        row.connect?.title = buttonTitle
        row.connect?.setAccessibilityLabel(buttonTitle)
        row.connect?.setAccessibilityValue(busy ? "waiting" : retry ? "retry" : "")
        // Signed in: Sign Out takes the button's place. Codex not set up: nothing to sign in to yet.
        row.connect?.isHidden = (signedIn || row.signingOut) && !busy
        // (Polish 2026-12-13) With Agents off nothing agent-related runs, a sign-in included.
        row.connect?.isEnabled = busy || (codexLookup != .notInstalled && !(codexLookup == nil && codexWaitsForAgents))
        row.remove.isHidden = !signedIn || busy
        row.remove.isEnabled = !row.signingOut
        row.remove.title = row.armed ? "Press again to sign out" : "Sign Out"
        row.remove.setAccessibilityLabel(row.remove.title)
        row.remove.setAccessibilityValue(row.armed ? "armed" : "")
        needsLayout = true
    }

    /// The last ask failed or timed out (the ChatGPT line offers Try Again).
    private var codexCheckFailed: Bool {
        if case .failed? = codexLookup { return true }
        return false
    }

    private func apply(_ row: Row) {
        if row.option.kind == .signInChatGPT { applyCodex(row); return }
        let info = AgentCredentials.shared.info(for: row.option, in: accounts)
        let busy = row.task != nil
        let connected = info != nil
        let value: String
        let text: String
        if busy {
            value = "waiting"
            text = "Waiting for the browser…"
        } else if let info {
            value = "connected"
            switch row.option.kind {
            case .signInChatGPT:
                text = info.metadata["email"].map { "Signed in as \($0)" } ?? "Signed in"
            case .connectOpenRouter:
                text = "Connected, key " + AgentAccountCatalog.masked(hint: info.metadata["hint"])
            case .apiKey:
                text = "Key " + AgentAccountCatalog.masked(hint: info.metadata["hint"])
            case .localModel:
                text = info.metadata["baseURL"] ?? "Saved"
            }
        } else {
            value = "notConnected"
            text = target == nil ? "No profile" : (row.option.kind == .signInChatGPT ? "Not signed in" : "Not connected")
        }
        row.status.stringValue = text
        row.status.setAccessibilityHelp(value)
        row.connect?.title = busy ? "Cancel" : row.option.actionTitle
        row.connect?.setAccessibilityLabel(busy ? "Cancel" : row.option.actionTitle)
        row.connect?.setAccessibilityValue(busy ? "waiting" : "")
        row.connect?.isEnabled = target != nil
        row.save?.isEnabled = target != nil && !busy
        row.keyBox?.field.isEnabled = target != nil
        row.urlBox?.field.isEnabled = target != nil
        row.remove.isHidden = !connected || busy
        row.remove.title = row.armed ? "Press again to remove" : "Remove"
        row.remove.setAccessibilityLabel(row.remove.title)
        row.remove.setAccessibilityValue(row.armed ? "armed" : "")
        if row.option.kind == .localModel, !(row.urlBox?.field.currentEditor() != nil), let url = info?.metadata["baseURL"],
           row.urlBox?.field.stringValue.isEmpty == true {
            row.urlBox?.field.stringValue = url
        }
        needsLayout = true
    }

    private func setProblem(_ text: String, for row: Row) {
        row.problem.stringValue = text
        row.problem.isHidden = text.isEmpty
        needsLayout = true
        onNeedsRelayout?()
    }

    private func clearProblem(_ row: Row) {
        guard !row.problem.stringValue.isEmpty else { return }
        setProblem("", for: row)
    }

    // MARK: - Actions

    @objc private func connectPressed(_ sender: NSControl) {
        // Codex's own sign-in belongs to Codex, not to a profile: it works without a browser window too.
        guard let row = row(forControl: sender),
              let profileID = target?.id ?? (row.option.kind == .signInChatGPT ? UUID() : nil) else { return }
        if let task = row.task {
            task.cancel()
            return
        }
        if row.option.kind == .signInChatGPT, codexCheckFailed {
            // (Polish 2026-12-13) Try Again: ask Codex once more, now.
            clearProblem(row)
            codexLookup = nil
            refresh(forceCodex: true)
            apply(row)
            return
        }
        clearProblem(row)
        row.armed = false
        let option = row.option
        row.task = Task { [weak self] in
            let problem = await AgentCredentials.shared.connect(option, profileID: profileID)
            guard let self else { return }
            row.task = nil
            if let problem, !Task.isCancelled || problem != AgentCredentials.message(for: .cancelled) { self.setProblem(problem, for: row) }
            self.refresh(forceCodex: true)
        }
        apply(row)
    }

    @objc private func savePressed(_ sender: NSControl) {
        guard let row = row(forControl: sender), let target else { return }
        clearProblem(row)
        row.armed = false
        let option = row.option
        let keyBox = row.keyBox
        let urlBox = row.urlBox
        let typed = keyBox?.field.stringValue ?? urlBox?.field.stringValue ?? ""
        Task { [weak self] in
            let problem: String?
            if option.kind == .localModel {
                problem = await AgentCredentials.shared.saveLocalModel(typed, option: option, profileID: target.id)
            } else {
                problem = await AgentCredentials.shared.saveKey(typed, option: option, profileID: target.id)
            }
            guard let self else { return }
            if let problem { self.setProblem(problem, for: row); return }
            keyBox?.field.stringValue = ""
            self.refresh()
        }
    }

    @objc private func presetPressed(_ sender: NSControl) {
        guard let row = row(forControl: sender), let id = sender.identifier?.rawValue,
              let preset = row.presets.first(where: { id.hasSuffix(".preset.\($0.0.id)") })?.0 else { return }
        row.urlBox?.field.stringValue = preset.url
        clearProblem(row)
    }

    @objc private func removePressed(_ sender: NSControl) {
        guard let row = row(forControl: sender),
              let profileID = target?.id ?? (row.option.kind == .signInChatGPT ? UUID() : nil) else { return }
        row.armTimer?.invalidate()
        if !row.armed {
            row.armed = true
            row.armTimer = Timer.scheduledTimer(withTimeInterval: Self.armSeconds, repeats: false) { [weak self, weak row] _ in
                MainActor.assumeIsolated {
                    guard let self, let row else { return }
                    row.armed = false
                    self.apply(row)
                }
            }
            apply(row)
            return
        }
        row.armed = false
        let option = row.option
        if option.kind == .signInChatGPT {
            clearProblem(row)
            row.signingOut = true
            Task { [weak self] in
                let problem = await AgentCredentials.shared.signOutOfCodex()
                guard let self else { return }
                row.signingOut = false
                if let problem { self.setProblem(problem, for: row) } else { self.codexLookup = .state(.signedOut) }
                self.refresh(forceCodex: true)
                self.apply(row)
            }
            apply(row)
            return
        }
        Task { [weak self] in
            await AgentCredentials.shared.remove(option, profileID: profileID)
            self?.refresh()
        }
        apply(row)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let id = field.identifier?.rawValue,
              let row = rows.first(where: { id.hasPrefix("aere.settings.agents.account.\($0.option.id).") }) else { return }
        clearProblem(row)
    }

    // MARK: - Layout

    func height(forWidth width: CGFloat) -> CGFloat { ceil(plan(width: width, applying: false)) }

    override func layout() {
        super.layout()
        let before = bounds.height
        let needed = plan(width: bounds.width, applying: true)
        if abs(needed - before) > 0.5, window != nil { onNeedsRelayout?() }
    }

    private func wrapHeight(_ label: NSTextField, width: CGFloat) -> CGFloat {
        label.preferredMaxLayoutWidth = width
        return ceil(label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    private func plan(width: CGFloat, applying: Bool) -> CGFloat {
        if part == .chatGPT { return planCompact(width: width, applying: applying) }
        func put(_ view: NSView, _ frame: NSRect) { if applying { view.frame = frame } }
        var y: CGFloat = 0
        let headerHeight = ceil(headerLabel.fittingSize.height)
        put(headerLabel, NSRect(x: 0, y: y, width: width, height: headerHeight))
        y += headerHeight + 4
        if part == .keys {
            let captionHeight = wrapHeight(captionLabel, width: width)
            put(captionLabel, NSRect(x: 0, y: y, width: width, height: captionHeight))
            y += captionHeight + 6
            for note in [claudeNote, copilotNote, openCodeNote] {
                let height = wrapHeight(note, width: width)
                put(note, NSRect(x: 0, y: y, width: width, height: height))
                y += height + 3
            }
        }
        y += 8
        // (Settings redesign 2026-12-11) The accounts sit in two columns on a wide page, so the list isn't one long column.
        let columns = width >= 600 ? 2 : 1
        let gap: CGFloat = 32
        let columnWidth = floor((width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        var index = 0
        while index < rows.count {
            var bottom = y
            for column in 0..<columns where index + column < rows.count {
                let x = CGFloat(column) * (columnWidth + gap)
                bottom = max(bottom, y + planRow(rows[index + column], x: x, y: y, width: columnWidth, applying: applying))
            }
            y = bottom
            index += columns
        }
        return y
    }

    /// The ChatGPT sign-in as one line: "ChatGPT plan", its status, the button at the right; a problem below.
    private func planCompact(width: CGFloat, applying: Bool) -> CGFloat {
        func put(_ view: NSView, _ frame: NSRect) { if applying { view.frame = frame } }
        guard let row = rows.first else { return 0 }
        // (2026-12-12) Roomy: a full-height button in the same column as the agents' Connect buttons, the text centred
        // on it, the OpenAI mark first.
        let buttonHeight = row.connect?.intrinsicContentSize.height ?? (30 + AereTheme.shadowOffset)
        let lineHeight = max(36, buttonHeight + 2)
        var right = width
        if let connect = row.connect, !connect.isHidden {
            let size = connect.intrinsicContentSize
            let w = max(size.width, 104)
            put(connect, NSRect(x: right - w, y: (lineHeight - size.height) / 2, width: w, height: size.height))
            right -= w + 12
        }
        if !row.remove.isHidden {
            let w = row.remove.intrinsicContentSize.width
            put(row.remove, NSRect(x: right - w, y: (lineHeight - buttonHeight) / 2, width: w, height: buttonHeight))
            right -= w + 10
        }
        put(chatGPTLogo, NSRect(x: 0, y: (lineHeight - 18) / 2, width: 18, height: 18))
        let titleX: CGFloat = 26
        let titleWidth = ceil(row.title.fittingSize.width)
        let titleHeight = ceil(row.title.fittingSize.height)
        put(row.title, NSRect(x: titleX, y: (lineHeight - titleHeight) / 2, width: titleWidth, height: titleHeight))
        let statusX = titleX + titleWidth + 10
        put(row.status, NSRect(x: statusX, y: (lineHeight - titleHeight) / 2, width: max(40, right - statusX), height: titleHeight))
        var y = lineHeight
        if !row.problem.stringValue.isEmpty {
            let height = wrapHeight(row.problem, width: width)
            put(row.problem, NSRect(x: 0, y: y + 2, width: width, height: height))
            row.problem.isHidden = false
            y += height + 4
        } else {
            row.problem.isHidden = true
        }
        return y
    }

    /// Lays out one account at (`x`, `y`), `width` wide; returns its height (with the gap below it).
    private func planRow(_ row: Row, x x0: CGFloat, y y0: CGFloat, width: CGFloat, applying: Bool) -> CGFloat {
        func put(_ view: NSView, _ frame: NSRect) { if applying { view.frame = frame } }
        var y = y0
        let statusWidth = min(130, width * 0.4)
        let titleHeight = ceil(row.title.fittingSize.height)
        put(row.title, NSRect(x: x0, y: y, width: width - statusWidth - 8, height: titleHeight))
        put(row.status, NSRect(x: x0 + width - statusWidth, y: y, width: statusWidth, height: titleHeight))
        y += titleHeight + 2
        let detailHeight = wrapHeight(row.detail, width: width)
        put(row.detail, NSRect(x: x0, y: y, width: width, height: detailHeight))
        y += detailHeight + 6
        // Controls row; Remove goes on its own line when it doesn't fit beside them.
        let controlHeight: CGFloat = 30 + AereTheme.shadowOffset
        let showsRemove = !row.remove.isHidden
        let removeWidth = row.remove.title == "Remove" ? row.remove.intrinsicContentSize.width : 170
        var x = x0
        if let connect = row.connect {
            let size = connect.intrinsicContentSize
            put(connect, NSRect(x: x, y: y, width: max(size.width, 110), height: size.height))
            x += max(size.width, 110) + 10
        } else if let save = row.save {
            let saveWidth = max(save.intrinsicContentSize.width, 96)
            let boxWidth = max(120, width - saveWidth - 10)
            let box: NSView = row.keyBox ?? row.urlBox!
            put(box, NSRect(x: x0, y: y, width: boxWidth, height: 32))
            x = x0 + boxWidth + 10
            put(save, NSRect(x: x, y: y, width: saveWidth, height: save.intrinsicContentSize.height))
            x += saveWidth + 10
        }
        if showsRemove, x + removeWidth > x0 + width {
            y += controlHeight + 2
            x = x0
        }
        put(row.remove, NSRect(x: x, y: y, width: removeWidth, height: controlHeight))
        y += controlHeight + 2
        if !row.presets.isEmpty {
            var px = x0
            for (_, button) in row.presets {
                let size = button.intrinsicContentSize
                put(button, NSRect(x: px, y: y, width: size.width, height: size.height))
                px += size.width + 8
            }
            y += (row.presets.first?.1.intrinsicContentSize.height ?? 30) + 2
        }
        if !row.problem.stringValue.isEmpty {
            let height = wrapHeight(row.problem, width: width)
            put(row.problem, NSRect(x: x0, y: y, width: width, height: height))
            row.problem.isHidden = false
            y += height + 2
        } else {
            row.problem.isHidden = true
        }
        return y + 14 - y0
    }
}

/// A Scribble box around a secure text field: what is typed shows as dots, and an accessibility reader never gets it.
final class AgentSecretFieldBox: ScribbleDrawnView {
    let field = NSSecureTextField(string: "")

    init(identifier: String, placeholder: String) {
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 14), multiline: false, placeholder: placeholder)
        ScribbleLabels.identify(field, identifier, label: placeholder)
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = field.fittingSize.height
        field.frame = NSRect(x: 10, y: (bounds.height - height) / 2, width: bounds.width - 20, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1), seed: AereTheme.seed(for: field.identifier?.rawValue ?? "field"),
                                     dark: dark, radius: 8, offset: 0, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
    }
}

/// (Polish 2026-12-13) Resumes one Codex account check once: with Codex's answer or the timeout's, whichever is first.
@MainActor
private final class CodexCheckAnswer {
    var continuation: CheckedContinuation<AgentCredentials.CodexAccountLookup, Never>?

    /// True when this answer was the first (it resumed the wait).
    @discardableResult
    func finish(_ lookup: AgentCredentials.CodexAccountLookup) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        continuation.resume(returning: lookup)
        return true
    }
}
