//
//  AgentAccountsSectionView.swift
//  Aere Browser
//
//  (M18 Phase 4) The ChatGPT sign-in of Settings ▸ AI Agents, drawn as one compact line ("ChatGPT plan · Not signed in
//  [Sign In]") under the Codex row of "Your agents" (`aere.settings.agents.accounts`). The page embeds it through
//  init(frame:), refresh(), height(forWidth:), onNeedsRelayout. (2026-12-13) That line is Codex's own account: its status
//  comes from Codex (`account/read`), Sign In runs Codex's own browser sign-in and Sign Out is `account/logout`; nothing
//  is kept in Aere's Keychain for it.
//  (Agents redesign, PR 1) The "Other AI services" part (OpenRouter, API keys, local model) is gone: "Your own keys"
//  (AgentKeysSectionView) replaced it.
//
//  Ids (all AppKit, so tests find and press them):
//    aere.settings.agents.accounts                    the section
//    aere.settings.agents.account.chatgpt             the line
//      .title  .status (accessibility help = connected | notConnected | waiting | checking | notInstalled | unknown |
//               apiKey | other | signingOut | agentsOff)  .problem
//      .connect   (Sign In; its title is Cancel and its value "waiting" while the browser is open; Try Again after a failed check)
//      .remove    (Sign Out: two presses, value "armed")
//
import AereAgentKit
import AppKit
import Foundation

final class AgentAccountsSectionView: NSView {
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
        var remove: ScribbleNSButton!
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

    private var rows: [Row] = []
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

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.agents.accounts", label: "ChatGPT plan")
        if let option = AgentAccountCatalog.options.first(where: { $0.kind == .signInChatGPT }) { buildRow(option) }
        if let row = rows.first {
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
        let button = ScribbleNSButton.make(option.actionTitle, identifier: base + ".connect", style: .secondary,
                                           target: self, action: #selector(connectPressed(_:)))
        row.connect = button
        addSubview(button)
        row.remove = ScribbleNSButton.make("Remove", identifier: base + ".remove", style: .secondary, target: self,
                                           action: #selector(removePressed(_:)))
        addSubview(row.remove)
        rows.append(row)
        apply(row)
    }

    private func row(forControl sender: NSView) -> Row? {
        guard let id = sender.identifier?.rawValue else { return nil }
        return rows.first { id.hasPrefix("aere.settings.agents.account.\($0.option.id).") }
    }

    // MARK: - Loading

    /// Asks Codex again (at most every `codexRefreshInterval`).
    /// Tests: how many times `refresh()` ran.
    private(set) var refreshCount = 0

    func refresh() { refresh(forceCodex: false) }

    private func refresh(forceCodex: Bool) {
        refreshCount += 1
        // The ChatGPT line is Codex's own account: nothing of it is in Aere's Keychain.
        refreshCodex(force: forceCodex)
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
        if window != nil { refreshCodex(force: false) }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshCodex(force: false)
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

    private func apply(_ row: Row) { applyCodex(row) }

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
        guard let row = row(forControl: sender) else { return }
        let profileID = UUID()
        if let task = row.task {
            task.cancel()
            return
        }
        if codexCheckFailed {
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

    @objc private func removePressed(_ sender: NSControl) {
        guard let row = row(forControl: sender) else { return }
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

    private func plan(width: CGFloat, applying: Bool) -> CGFloat { planCompact(width: width, applying: applying) }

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
