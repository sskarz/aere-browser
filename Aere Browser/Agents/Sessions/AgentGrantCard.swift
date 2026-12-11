//
//  AgentGrantCard.swift
//  Aere Browser
//
//  (M18 Phase 2, grants-enforcement) The guarded grant card (`aere.agentGrantCard`): "<Agent> wants to open <host>" /
//  "…to act on <host>" / "…to download <file>". The ONLY place a grant can come from besides the user typing an
//  address. Drawn by Aere in the agent tab's window, never by the page, never a web view.
//
//  Guards (as the password save prompt, lessons #155 / #186): presses are ignored for the first `answerGuardDelay`
//  seconds of every card (a new card in the queue is a new view with its own clock, so a card swapped under the
//  pointer ignores the press), no Return / Esc default, never first responder. One card at a time, at most 8 queued,
//  an unanswered card is a deny after `answerTimeout` seconds, closing the tab / session denies.
//

import AppKit
import Foundation
import SwiftUI

nonisolated enum AgentGrantQuestion: Equatable, Sendable {
    /// Read (or read and act) on an origin the agent has no grant for.
    case open(origin: String)
    /// Act on an origin the agent may already read.
    case act(origin: String)
    /// A download from an origin.
    case download(origin: String, fileName: String)

    var origin: String {
        switch self {
        case .open(let origin), .act(let origin), .download(let origin, _): origin
        }
    }
}

nonisolated enum AgentGrantAnswer: Equatable, Sendable {
    case deny
    case allow(level: AgentGrantLevel, scope: AgentGrantScope)

    /// "read" / "act" / "deny" for the audit log.
    var auditWord: String {
        switch self {
        case .deny: "deny"
        case .allow(let level, _): level.rawValue
        }
    }
}

final class AgentGrantCardView: ScribbleDrawnView {
    /// How long a card ignores its buttons after it appeared (tests lower it, never below zero).
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5

    let question: AgentGrantQuestion
    let agentName: String
    var onAnswer: ((AgentGrantAnswer) -> Void)?
    /// Presses ignored because they came too soon (tests).
    private(set) var ignoredEarlyPresses = 0
    private(set) var selectedScope: AgentGrantScope = .task { didSet { updateScopeButtons() } }

    private let shownAt = ProcessInfo.processInfo.systemUptime
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let scopeContainer = NSView()
    private var scopeButtons: [(scope: AgentGrantScope, button: ScribbleNSButton)] = []
    private let denyButton = ScribbleNSButton(frame: .zero)
    private let readButton = ScribbleNSButton(frame: .zero)
    private let actButton = ScribbleNSButton(frame: .zero)
    private var cardRect: NSRect = .zero

    static let cardWidth: CGFloat = 400

    init(question: AgentGrantQuestion, agentName: String) {
        self.question = question
        self.agentName = agentName
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        let host = AgentOrigin.display(question.origin)
        let title: String
        let message: String
        switch question {
        case .open:
            title = "\(agentName) wants to open \(host)"
            message = "Read lets it look at the page. Read and act also lets it click, type and submit there."
        case .act:
            title = "\(agentName) wants to act on \(host)"
            message = "Acting lets it click, type and submit on this site. It never types into password, card or code fields."
        case .download(_, let file):
            title = "\(agentName) wants to download \(file)"
            message = "The file is saved to your Downloads folder, like any download."
        }
        ScribbleLabels.identify(self, "aere.agentGrantCard", label: title)
        setAccessibilityValue(title)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsTitleFont(size: 16, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = 3
        messageLabel.stringValue = message
        messageLabel.font = AereTheme.nsBodyFont(size: 12)
        messageLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.stringValue = question.origin
        detailLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        [titleLabel, messageLabel, detailLabel].forEach(addSubview)

        if case .download = question {
            configure(denyButton, "Deny", "aere.agentGrant.deny", .secondary, #selector(denyPressed))
            configure(actButton, "Download", "aere.agentGrant.allow", .primary, #selector(allowPressed))
        } else {
            configure(denyButton, "Deny", "aere.agentGrant.deny", .secondary, #selector(denyPressed))
            if case .open = question { configure(readButton, "Read", "aere.agentGrant.read", .secondary, #selector(readPressed)) }
            configure(actButton, "Read and act", "aere.agentGrant.act", .primary, #selector(actPressed))
            ScribbleLabels.identify(scopeContainer, "aere.agentGrant.scope", label: "How long")
            scopeContainer.setAccessibilityElement(true)
            scopeContainer.setAccessibilityRole(.radioGroup)
            addSubview(scopeContainer)
            for (scope, title) in [(AgentGrantScope.once, "Once"), (.task, "This task"), (.session, "This session"),
                                   (.folder, "Always")] {
                let button = ScribbleNSButton(frame: .zero)
                button.title = title
                button.style = .secondary
                let id = "aere.agentGrant.scope.\(scope == .folder ? "always" : scope.rawValue)"
                button.seed = AereTheme.seed(for: id)
                ScribbleLabels.identify(button, id, label: title)
                button.target = self
                button.action = #selector(scopePressed(_:))
                button.refusesFirstResponder = true
                scopeContainer.addSubview(button)
                scopeButtons.append((scope, button))
            }
            updateScopeButtons()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func configure(_ button: ScribbleNSButton, _ title: String, _ identifier: String,
                           _ style: ScribbleNSButton.Style, _ action: Selector) {
        button.title = title
        button.style = style
        button.seed = AereTheme.seed(for: identifier)
        ScribbleLabels.identify(button, identifier, label: title)
        button.target = self
        button.action = action
        button.refusesFirstResponder = true
        addSubview(button)
    }

    private func updateScopeButtons() {
        for (scope, button) in scopeButtons { button.isCircled = scope == selectedScope }
        scopeContainer.setAccessibilityValue(selectedScope == .folder ? "always" : selectedScope.rawValue)
    }

    /// Selects a duration programmatically (VoiceOver and tests use the buttons; this is for the guard-less default).
    var chosenScope: AgentGrantScope { selectedScope }

    private var acceptsAnswer: Bool {
        guard ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerGuardDelay else {
            ignoredEarlyPresses += 1
            return false
        }
        return true
    }

    @objc private func scopePressed(_ sender: ScribbleNSButton) {
        if let match = scopeButtons.first(where: { $0.button === sender }) { selectedScope = match.scope }
    }

    @objc private func denyPressed() { if acceptsAnswer { onAnswer?(.deny) } }
    @objc private func readPressed() { if acceptsAnswer { onAnswer?(.allow(level: .read, scope: selectedScope)) } }
    @objc private func actPressed() { if acceptsAnswer { onAnswer?(.allow(level: .act, scope: selectedScope)) } }
    @objc private func allowPressed() { if acceptsAnswer { onAnswer?(.allow(level: .read, scope: .once)) } }

    /// The card's face (tests click its buttons and check its place).
    var cardFrame: NSRect { cardRect }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard cardRect.insetBy(dx: -4, dy: -4).contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func mouseDown(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let width = min(Self.cardWidth, max(280, bounds.width - 48))
        let inner = width - 48
        titleLabel.preferredMaxLayoutWidth = inner
        messageLabel.preferredMaxLayoutWidth = inner
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let messageHeight = messageLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let buttonHeight = actButton.intrinsicContentSize.height
        let hasScope = !scopeButtons.isEmpty
        let scopeHeight: CGFloat = hasScope ? 30 : 0
        var height: CGFloat = 24 + titleHeight + 8 + messageHeight + 6 + 18
        if hasScope { height += 14 + scopeHeight }
        height += 18 + buttonHeight + 22
        cardRect = NSRect(x: (bounds.width - width) / 2 - AereTheme.shadowOffset / 2, y: 52, width: width, height: height)
        var cursor = cardRect.minY + 24
        titleLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: titleHeight)
        cursor += titleHeight + 8
        messageLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: messageHeight)
        cursor += messageHeight + 6
        detailLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: 18)
        cursor += 18
        if hasScope {
            cursor += 14
            scopeContainer.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: scopeHeight)
            var x: CGFloat = 0
            for (_, button) in scopeButtons {
                let size = button.intrinsicContentSize
                button.frame = NSRect(x: x, y: (scopeHeight - size.height) / 2, width: size.width, height: size.height)
                x += size.width + 6
            }
            cursor += scopeHeight
        }
        cursor += 18
        var right = cardRect.maxX - 24
        let actSize = actButton.intrinsicContentSize
        actButton.frame = NSRect(x: right - actSize.width, y: cursor, width: actSize.width, height: actSize.height)
        right = actButton.frame.minX - 8
        if readButton.superview != nil {
            let size = readButton.intrinsicContentSize
            readButton.frame = NSRect(x: right - size.width, y: cursor, width: size.width, height: size.height)
            right = readButton.frame.minX - 8
        }
        let denySize = denyButton.intrinsicContentSize
        denyButton.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: denySize.width, height: denySize.height)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.agentGrantCard")
        let off = AereTheme.shadowOffset
        let shadow = ScribblePen.roughRoundedRect(cardRect.offsetBy(dx: off, dy: off), radius: AereTheme.cornerRadius,
                                                  seed: seed, wobble: 0.6, outline: false).cgPath
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        ctx.addPath(ScribblePen.roughRoundedRect(cardRect, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.6, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(cardRect, radius: AereTheme.cornerRadius, seed: seed, wobble: 0.6, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()
        let title = titleLabel.frame
        let underlineWidth = min(title.width, titleLabel.attributedStringValue.size().width + 6)
        ctx.addPath(ScribblePen.underline(in: CGRect(x: title.minX - 2, y: title.maxY - 1, width: underlineWidth, height: 6), seed: seed).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.strokePath()
    }
}

// MARK: - Presenting and queueing

@MainActor
final class AgentGrantPresenter {
    /// Unanswered after this long = deny.
    nonisolated(unsafe) static var answerTimeout: TimeInterval = 120
    static let maxQueued = 8

    private struct Pending {
        var question: AgentGrantQuestion
        var session: AgentSessionID
        var agentName: String
        weak var tab: WebKitTab?
        var resume: (AgentGrantAnswer) -> Void
        var token = UUID()
    }

    private var queue: [Pending] = []
    private var current: Pending?
    private(set) var shownCard: AgentGrantCardView?
    /// (M18b) The attention need of the card on screen.
    private var attentionToken: UUID?
    private var timeout: DispatchWorkItem?
    /// (Review round, #1647) The shown card's tab-closed watch (`WebKitTab.watchClose`; was a 0.5 s timer).
    private var watcher: (tab: WebKitTab, token: UUID?)?
    /// Cards shown (tests).
    private(set) var shownCount = 0
    /// Questions refused because the queue was full (tests).
    private(set) var overflowDenials = 0

    var pendingCount: Int { queue.count + (current == nil ? 0 : 1) }

    /// Asks the user. Resolves with the answer; `.deny` for a full queue, a missing window, a closed tab or a timeout.
    func ask(_ question: AgentGrantQuestion, tab: WebKitTab?, session: any AgentSessionContext) async -> AgentGrantAnswer {
        await withCheckedContinuation { continuation in
            enqueue(question, tab: tab, session: session.id, agent: session.agent.displayName) { continuation.resume(returning: $0) }
        }
    }

    /// Callback form (the gate's `askUser`).
    func enqueue(_ question: AgentGrantQuestion, tab: WebKitTab?, session: AgentSessionID, agent: String,
                 resume: @escaping (AgentGrantAnswer) -> Void) {
        guard queue.count < Self.maxQueued else {
            overflowDenials += 1
            return resume(.deny)
        }
        queue.append(Pending(question: question, session: session, agentName: agent, tab: tab, resume: resume))
        showNextIfNeeded()
    }

    private func controller(for tab: WebKitTab?) -> BrowserWindowController? {
        let controllers = AereAppController.shared.browserControllers.filter { !$0.workspace.isIncognito }
        if let tab {
            if let shown = controllers.first(where: { $0.selectedTabID == tab.id }) { return shown }
            if let owner = controllers.first(where: { $0.workspace.items[tab.id] != nil }) { return owner }
        }
        return controllers.first
    }

    private func showNextIfNeeded() {
        guard current == nil, !queue.isEmpty else { return }
        var next = queue.removeFirst()
        if let tab = next.tab, tab.isClosed { next.resume(.deny); return showNextIfNeeded() }
        guard let host = controller(for: next.tab), host.window != nil else {
            next.resume(.deny)
            return showNextIfNeeded()
        }
        let card = AgentGrantCardView(question: next.question, agentName: next.agentName)
        let token = next.token
        card.onAnswer = { [weak self] answer in self?.finish(token: token, answer) }
        card.frame = host.rootView.bounds
        host.rootView.addSubview(card, positioned: .above, relativeTo: nil)
        card.needsLayout = true
        card.layoutSubtreeIfNeeded()
        current = next
        shownCard = card
        shownCount += 1
        // (M18b) The session waits for the user while its card is on screen.
        attentionToken = AgentAttentionModel.shared.needsYou(next.session, AgentAttentionModel.note(for: next.question))
        let work = DispatchWorkItem { [weak self] in self?.finish(token: token, .deny) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTimeout, execute: work)
        if let watched = watcher { watched.tab.unwatchClose(watched.token) }
        watcher = nil
        if let tab = next.tab {
            let closeToken = tab.watchClose { [weak self] in
                // Called from inside `close()`: answer on the next turn, as the timer did.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(token: token, .deny) } }
            }
            watcher = (tab, closeToken)
        }
    }

    private func finish(token: UUID, _ answer: AgentGrantAnswer) {
        guard let done = current, done.token == token else { return }
        current = nil
        timeout?.cancel()
        timeout = nil
        if let watched = watcher { watched.tab.unwatchClose(watched.token) }
        watcher = nil
        shownCard?.onAnswer = nil
        shownCard?.removeFromSuperview()
        shownCard = nil
        if let attentionToken { AgentAttentionModel.shared.clear(attentionToken, session: done.session) }
        attentionToken = nil
        done.resume(answer)
        showNextIfNeeded()
    }

    /// The session ended or its task ended: its cards and queued questions are denied.
    func cancel(session: AgentSessionID) {
        let (mine, rest) = (queue.filter { $0.session == session }, queue.filter { $0.session != session })
        queue = rest
        mine.forEach { $0.resume(.deny) }
        if let current, current.session == session { finish(token: current.token, .deny) }
    }

    /// The user took over (or stopped) `tab`: its card and queued questions are denied at once.
    func cancel(tab: UUID) {
        let (mine, rest) = (queue.filter { $0.tab?.id == tab }, queue.filter { $0.tab?.id != tab })
        queue = rest
        mine.forEach { $0.resume(.deny) }
        if let current, current.tab?.id == tab { finish(token: current.token, .deny) }
    }

    func cancelAll() {
        let all = queue
        queue = []
        all.forEach { $0.resume(.deny) }
        if let current { finish(token: current.token, .deny) }
    }

    func reset() {
        cancelAll()
        shownCount = 0
        overflowDenials = 0
    }
}
