//
//  AgentBridgeConsent.swift
//  Aere Browser
//
//  (M18 Phase 3, socket-mcp) "<Agent> wants to use Aere": the card the user answers before an outside agent gets a
//  session. Allow once = this connection (MCP) or this command-line session; Always = remembered in the launch's
//  defaults suite (`aere.agents.bridge.allowedClients`, client id → name) so later connections skip the card; Deny =
//  this connection. 120 s unanswered = deny, Agents off = deny and the card goes.
//
//  (#1660) Only a verified client (one that sent a key Connect issued, `AgentClientTokens`) can be answered "Always",
//  and "Always" is stored under its key's client id (`agent:<sha256 hex>`), never under a name a program chose. An
//  unverified client sees the card every time, its title marks the name as unchecked and there is no Always button.
//  Questions of one verified client share one card; the queue holds at most `maxQueued` questions of unverified
//  clients and at most `maxPerUnverifiedName` of them with the same name (more are denied at once, #1666); a verified
//  client is never refused for a full queue and goes before the unverified questions still waiting (#1657). Entries of the old
//  name-keyed format are dropped at launch (`dropLegacyAllowedClients`).
//

import AppKit
import Foundation
import SwiftUI

@MainActor
final class AgentBridgeConsent {
    enum Answer: String, Sendable { case once, always, deny }

    static let shared = AgentBridgeConsent()
    static let allowedClientsKey = "aere.agents.bridge.allowedClients"
    /// Unanswered after this long = deny (tests shorten it).
    static var answerTimeout: TimeInterval = 120

    /// Who asks: a verified client's id and name come from `AgentClientTokens`; an unverified one's id is unique to
    /// its connection / invocation and its name is what it claimed (cleaned).
    struct Requester: Sendable {
        var clientID: String
        var displayName: String
        var verified: Bool
        /// The program that started the helper, as Aere worked it out (`AgentBridgeCaller.summary`).
        var startedBy: String?
    }

    /// At most this many questions of unverified clients wait (the shown one included); more are denied at once.
    static var maxQueued = 8
    /// At most this many questions of unverified clients with the same name wait at once.
    static var maxPerUnverifiedName = 2

    private struct Question {
        var requester: Requester
        var clientID: String { requester.clientID }
        var displayName: String { requester.displayName }
        var waiters: [UUID: CheckedContinuation<Answer, Never>] = [:]
    }

    /// Questions in order; the first one is on screen.
    private var queue: [Question] = []
    private(set) var shownCard: AgentConsentCardView?
    private var timeout: DispatchWorkItem?
    private var observer: NSObjectProtocol?
    /// Cards shown (tests).
    private(set) var shownCount = 0
    /// Answers given, in order (tests).
    private(set) var answers: [(clientID: String, name: String, answer: Answer)] = []
    /// Questions denied at once because the queue was full (tests).
    private(set) var refusedQuestions = 0
    /// Questions waiting, the shown one included.
    var queuedCount: Int { queue.count }

    private init() {}

    // MARK: Remembered clients

    private var defaults: UserDefaults { AereSettings.shared.defaults }

    /// Clients the user allowed with Always (client id `agent:<hex>` → name shown). Entries of any other shape are
    /// ignored (and dropped at launch).
    var allowedClients: [String: String] {
        ((defaults.dictionary(forKey: Self.allowedClientsKey) as? [String: String]) ?? [:])
            .filter { AgentClientTokens.isTokenClientID($0.key) }
    }

    /// (#1660) Launch: "Always" answers stored under a client's self-declared name (before keys existed) are dropped;
    /// those agents meet the card again until they are connected through Settings ▸ Agents ▸ Connect. Returns how many.
    @discardableResult
    func dropLegacyAllowedClients() -> Int {
        guard let stored = defaults.dictionary(forKey: Self.allowedClientsKey) else { return 0 }
        let kept = (stored as? [String: String] ?? [:]).filter { AgentClientTokens.isTokenClientID($0.key) }
        let dropped = stored.count - kept.count
        guard dropped > 0 else { return 0 }
        defaults.set(kept, forKey: Self.allowedClientsKey)
        return dropped
    }

    func forget(clientID: String) {
        var clients = allowedClients
        clients[clientID] = nil
        defaults.set(clients, forKey: Self.allowedClientsKey)
        NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
    }

    private func remember(clientID: String, displayName: String) {
        guard AgentClientTokens.isTokenClientID(clientID) else { return }
        var clients = allowedClients
        clients[clientID] = displayName
        defaults.set(clients, forKey: Self.allowedClientsKey)
        NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
    }

    // MARK: Asking

    /// The user's answer for `requester` (at once when a verified client is remembered). Cancelling the calling task
    /// withdraws its question.
    func request(_ requester: Requester) async -> Answer {
        guard AereSettings.shared.agentsEnabled else { return .deny }
        if requester.verified, allowedClients[requester.clientID] != nil { return .always }
        observeAgentsSwitch()
        // (2026-12-18, card waits) The client waits on the person while its card is queued or shown (`AgentUserWait`).
        let waitToken = AgentUserWait.shared.begin(AgentUserWait.key(client: requester.clientID))
        defer { AgentUserWait.shared.end(waitToken) }
        let token = UUID()
        let clientID = requester.clientID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Answer, Never>) in
                if Task.isCancelled { return continuation.resume(returning: .deny) }
                if requester.verified, let index = queue.firstIndex(where: { $0.clientID == clientID }) {
                    queue[index].waiters[token] = continuation
                    return
                }
                var question = Question(requester: requester)
                question.waiters[token] = continuation
                // (Review round QA, #1657) A client with a Connect key is never refused because the queue is full
                // (unverified programs could fill it with made-up names and keep an approved agent out), and its
                // question goes before the unverified ones still waiting. Keyed questions are few: one per key.
                if requester.verified {
                    let firstUnverified = queue.indices.first { $0 > 0 && !queue[$0].requester.verified } ?? queue.endIndex
                    queue.insert(question, at: max(firstUnverified, min(1, queue.count)))
                    return showNextIfNeeded()
                }
                let sameName = queue.filter { !$0.requester.verified && $0.displayName == requester.displayName }.count
                let unverified = queue.filter { !$0.requester.verified }.count
                guard unverified < Self.maxQueued, sameName < Self.maxPerUnverifiedName else {
                    refusedQuestions += 1
                    return continuation.resume(returning: .deny)
                }
                queue.append(question)
                showNextIfNeeded()
            }
        } onCancel: {
            Task { @MainActor in AgentBridgeConsent.shared.withdraw(token: token, clientID: clientID) }
        }
    }

    /// One waiter left: its continuation answers deny; a question nobody waits for any more goes (card too).
    private func withdraw(token: UUID, clientID: String) {
        guard let index = queue.firstIndex(where: { $0.clientID == clientID }),
              let continuation = queue[index].waiters.removeValue(forKey: token) else { return }
        continuation.resume(returning: .deny)
        if queue[index].waiters.isEmpty {
            if index == 0, shownCard != nil {
                finishCurrent(.deny, record: false)
            } else {
                queue.remove(at: index)
            }
        }
    }

    private func observeAgentsSwitch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                          queue: .main) { note in
            let on = note.userInfo?["enabled"] as? Bool ?? false
            MainActor.assumeIsolated { if !on { AgentBridgeConsent.shared.denyAll() } }
        }
    }

    /// Agents went off (or a test ends): every question is a deny, the card goes.
    func denyAll() {
        while !queue.isEmpty {
            if shownCard != nil { finishCurrent(.deny, record: false) } else { resolve(queue.removeFirst(), .deny) }
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func host() -> BrowserWindowController? {
        let app = AereAppController.shared
        if let current = app.currentBrowser, !current.isIncognito, current.window != nil { return current }
        if let other = app.openBrowserControllers.first(where: { !$0.isIncognito && $0.window != nil }) { return other }
        return app.openBrowserWindow()
    }

    private func showNextIfNeeded() {
        guard shownCard == nil, let question = queue.first else { return }
        guard let host = host(), host.window != nil else {
            resolve(queue.removeFirst(), .deny)
            return showNextIfNeeded()
        }
        let card = AgentConsentCardView(agentName: question.displayName, verified: question.requester.verified,
                                        startedBy: question.requester.startedBy)
        let clientID = question.clientID
        card.onAnswer = { [weak self] answer in
            guard let self, self.queue.first?.clientID == clientID else { return }
            self.finishCurrent(answer, record: true)
        }
        card.frame = host.rootView.bounds
        host.rootView.addSubview(card, positioned: .above, relativeTo: nil)
        card.needsLayout = true
        card.layoutSubtreeIfNeeded()
        shownCard = card
        shownCount += 1
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.shownCard === card else { return }
                self.finishCurrent(.deny, record: true)
            }
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTimeout, execute: work)
    }

    /// (2026-12-23) A permission card that lay over this one is gone: a second click must not land on these buttons.
    func restartCardGuard() { shownCard?.restartGuard() }

    private func finishCurrent(_ answer: Answer, record: Bool) {
        timeout?.cancel()
        timeout = nil
        shownCard?.onAnswer = nil
        shownCard?.removeFromSuperview()
        shownCard = nil
        AgentSafety.shared?.presenter.shownCard?.restartGuard()
        guard !queue.isEmpty else { return }
        let question = queue.removeFirst()
        if record { answers.append((question.clientID, question.displayName, answer)) }
        if answer == .always, question.requester.verified { remember(clientID: question.clientID, displayName: question.displayName) }
        resolve(question, answer)
        showNextIfNeeded()
    }

    private func resolve(_ question: Question, _ answer: Answer) {
        for continuation in question.waiters.values { continuation.resume(returning: answer) }
    }

    /// Tests: every question denied, counters cleared, timeout back to 120 s.
    func resetForTests() {
        denyAll()
        shownCount = 0
        answers = []
        refusedQuestions = 0
        Self.answerTimeout = 120
        Self.maxQueued = 8
        Self.maxPerUnverifiedName = 2
        AgentConsentCardView.answerGuardDelay = 0.5
    }
}

/// The card (`aere.agentConsentCard`), drawn like the grant card: a Scribble card over the window's root view, presses
/// ignored for its first 0.5 s, no Return / Esc default, never first responder.
final class AgentConsentCardView: ScribbleDrawnView {
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5
    static let cardWidth: CGFloat = 400

    let agentName: String
    /// The name came with a key Connect issued (else the program chose it, and there is no Always).
    let isVerified: Bool
    var onAnswer: ((AgentBridgeConsent.Answer) -> Void)?
    /// Presses ignored because they came too soon (tests).
    private(set) var ignoredPresses = 0

    private var shownAt = ProcessInfo.processInfo.systemUptime
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let originLabel = NSTextField(wrappingLabelWithString: "")
    private let denyButton = ScribbleNSButton(frame: .zero)
    private let onceButton = ScribbleNSButton(frame: .zero)
    private let alwaysButton = ScribbleNSButton(frame: .zero)
    private var cardRect: NSRect = .zero

    init(agentName: String, verified: Bool = false, startedBy: String? = nil) {
        self.agentName = agentName
        self.isVerified = verified
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        let title = verified ? "\(agentName) wants to use Aere" : "\u{201C}\(agentName)\u{201D} (unverified name) wants to use Aere"
        ScribbleLabels.identify(self, "aere.agentConsentCard", label: title)
        setAccessibilityValue(title)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsTitleFont(size: 16, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = 3
        ScribbleLabels.identify(titleLabel, "aere.agentConsentTitle", label: title)
        messageLabel.stringValue = "It gets its own browser tabs and can see the titles and addresses of your open tabs. "
            + "Aere still asks before it opens or acts on a site or reads your page or history, and "
            + "it never types into password, card or code fields."
        messageLabel.font = AereTheme.nsBodyFont(size: 12)
        messageLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        let who = verified
            ? "Set up from Settings > Agents > Connect."
            : "The program chose this name and Aere can't check it. Connect the agent from Settings > Agents to make it known."
        originLabel.stringValue = who + (startedBy.map { " Started by \($0)." } ?? "")
        originLabel.font = AereTheme.nsBodyFont(size: 11)
        originLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        ScribbleLabels.identify(originLabel, "aere.agentConsentOrigin", label: originLabel.stringValue)
        originLabel.setAccessibilityValue(originLabel.stringValue)
        [titleLabel, messageLabel, originLabel].forEach(addSubview)
        configure(denyButton, "Deny", "aere.agentConsent.deny", .secondary, #selector(denyPressed))
        configure(onceButton, "Allow once", "aere.agentConsent.once", .secondary, #selector(oncePressed))
        configure(alwaysButton, "Always", "aere.agentConsent.always", .primary, #selector(alwaysPressed))
        // Nothing to remember an unverified client by.
        alwaysButton.isHidden = !verified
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

    func restartGuard() { shownAt = ProcessInfo.processInfo.systemUptime }

    private var acceptsAnswer: Bool {
        guard ProcessInfo.processInfo.systemUptime - shownAt >= Self.answerGuardDelay else {
            ignoredPresses += 1
            return false
        }
        return true
    }

    @objc private func denyPressed() { if acceptsAnswer { onAnswer?(.deny) } }
    @objc private func oncePressed() { if acceptsAnswer { onAnswer?(.once) } }
    @objc private func alwaysPressed() { if isVerified, acceptsAnswer { onAnswer?(.always) } }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard cardRect.insetBy(dx: -4, dy: -4).contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let width = min(Self.cardWidth, max(280, bounds.width - 48))
        let inner = width - 48
        titleLabel.preferredMaxLayoutWidth = inner
        messageLabel.preferredMaxLayoutWidth = inner
        originLabel.preferredMaxLayoutWidth = inner
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let messageHeight = messageLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let originHeight = originLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let buttonHeight = alwaysButton.intrinsicContentSize.height
        let height: CGFloat = 24 + titleHeight + 8 + messageHeight + 6 + originHeight + 18 + buttonHeight + 22
        cardRect = NSRect(x: (bounds.width - width) / 2 - AereTheme.shadowOffset / 2, y: 52, width: width, height: height)
        var cursor = cardRect.minY + 24
        titleLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: titleHeight)
        cursor += titleHeight + 8
        messageLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: messageHeight)
        cursor += messageHeight + 6
        originLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: originHeight)
        cursor += originHeight + 18
        var right = cardRect.maxX - 24
        for button in [alwaysButton, onceButton] where !button.isHidden {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: right - size.width, y: cursor, width: size.width, height: size.height)
            right = button.frame.minX - 8
        }
        let denySize = denyButton.intrinsicContentSize
        denyButton.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: denySize.width, height: denySize.height)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.agentConsentCard")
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
