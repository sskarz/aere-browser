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
//  (2026-12-12) "<Agent> wants to search your history" (`.history`, the `history` tool) has the same three answers:
//  Allow = this session, Always allow = remembered under the reserved key `AgentOrigin.historyKey(profileID:)`.
//
//  (Simpler card, Sanskar 2026-12-12) Three answers only: Deny · Always allow · Allow (`aere.agentGrant.deny`,
//  `…always`, `…allow`). Allow lets the agent read and act on the site until its chat (session) ends (a checkout: this
//  order); Always allow keeps that for the site. An upload has neither: this file, this once. The old Once / This task /
//  This session picker and the Read vs Read-and-act split are gone; the hard blocks (password, card and code fields)
//  still apply whatever the answer. `answer(_:)` gives any answer directly (tests of the gate's finer levels).
//

import AereAgentKit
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
    /// (2026-12-12) Search the user's browsing history (the `history` tool). Its grant key is `AgentOrigin.historyKey(profileID:)`.
    case history
    /// (2026-12-12, review) Read the user's own page on an origin (the `page` tool), read only. Its grant key is
    /// `AgentOrigin.pageKey(origin, profileID:)`.
    case userPage(origin: String)
    /// (2026-12-22) Open a shop's checkout, for this order only (`AgentSafety+Checkout.swift`). Never "Always allow".
    case checkout(origin: String)
    /// (2026-12-23) Let agents of another Mac of the person's (`name`) use this browser, first for this page (`RemoteGuests`).
    case machine(origin: String, name: String)

    /// (2026-12-23) Put a file (its full path) into a page, this once. Never "Always allow".
    case upload(origin: String, file: String)

    var origin: String {
        switch self {
        case .open(let origin), .act(let origin), .download(let origin, _), .checkout(let origin), .machine(let origin, _), .upload(let origin, _): origin
        case .history: AgentOrigin.history
        case .userPage(let origin): AgentOrigin.pagePrefix + origin  // display form; the stored key adds the profile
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

/// A question over the whole window that only its buttons answer: the grant card, the consent card (`AgentConsentCardView`)
/// and another Mac's (`RemoteAllowCardView`).
class AgentAskingCardView: ScribbleDrawnView {
    /// How long a card ignores its buttons after it appeared.
    class var guardDelay: TimeInterval { 0.5 }
    var underlinesTitle: Bool { true }

    private let cardID: String
    /// Presses ignored because they came too soon (tests).
    private(set) var ignoredPresses = 0
    private var shownAt = ProcessInfo.processInfo.systemUptime
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    var cardRect: NSRect = .zero

    init(cardID: String) {
        self.cardID = cardID
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setText(title: String, message: String) {
        ScribbleLabels.identify(self, cardID, label: title)
        setAccessibilityValue(title)
        titleLabel.stringValue = title
        titleLabel.font = AereTheme.nsTitleFont(size: 16, weight: .bold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.maximumNumberOfLines = 3
        messageLabel.stringValue = message
        messageLabel.font = AereTheme.nsBodyFont(size: 12)
        messageLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(_ button: ScribbleNSButton, _ title: String, _ identifier: String,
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

    /// The card moved under the pointer (another window): its buttons wait again, as on a new card.
    func restartGuard() { shownAt = ProcessInfo.processInfo.systemUptime }

    /// Another card may be right under this one, also of another kind: the second press of a double-click isn't an answer to that one.
    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        guard newSuperview !== superview else { return }
        superview?.subviews.forEach { if $0 !== self { ($0 as? AgentAskingCardView)?.restartGuard() } }
    }

    var isGuardOver: Bool { ProcessInfo.processInfo.systemUptime - shownAt >= Self.guardDelay }

    var acceptsAnswer: Bool {
        guard isGuardOver else {
            ignoredPresses += 1
            return false
        }
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard cardRect.insetBy(dx: -4, dy: -4).contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: cardID)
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
        guard underlinesTitle else { return }
        let title = titleLabel.frame
        let underlineWidth = min(title.width, titleLabel.attributedStringValue.size().width + 6)
        ctx.addPath(ScribblePen.underline(in: CGRect(x: title.minX - 2, y: title.maxY - 1, width: underlineWidth, height: 6), seed: seed).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker)
        ctx.strokePath()
    }
}

final class AgentGrantCardView: AgentAskingCardView {
    /// How long a card ignores its buttons after it appeared (tests lower it, never below zero).
    nonisolated(unsafe) static var answerGuardDelay: TimeInterval = 0.5
    override class var guardDelay: TimeInterval { answerGuardDelay }

    let question: AgentGrantQuestion
    let agentName: String
    var onAnswer: ((AgentGrantAnswer) -> Void)?
    var ignoredEarlyPresses: Int { ignoredPresses }
    private let detailLabel = NSTextField(labelWithString: "")
    private let denyButton = ScribbleNSButton(frame: .zero)
    private let alwaysButton = ScribbleNSButton(frame: .zero)
    private let allowButton = ScribbleNSButton(frame: .zero)
    private let showButton = ScribbleNSButton(frame: .zero)
    /// (2026-12-23) A checkout asked about in another window than its page has "Show page": the person can look at the order
    /// before they answer (its tab comes in front, and the card with it).
    var onShowPage: (() -> Void)?
    var offersShowPage = false { didSet { showButton.isHidden = !offersShowPage } }

    static let cardWidth: CGFloat = 400
    static let alwaysNote = "Always allow is for every agent on this Mac."

    /// (Lend a tab) `offersAlways` false: no "Always allow" (a card about a tab the person lent, whose answers last for the
    /// session at most).
    init(question: AgentGrantQuestion, agentName: String, offersAlways: Bool = true) {
        self.question = question
        self.agentName = agentName
        super.init(cardID: "aere.agentGrantCard")
        // A site of another Mac is at a port of Aere's here: "localhost:3000 on Mac mini".
        var elsewhere = RemotePages.shared.shownHost(of: URL(string: question.origin))
        // Asked before that site has a port here.
        if elsewhere == nil, case .machine(let origin, let name) = question, let port = URL(string: origin).flatMap(RemotePort.local) {
            elsewhere = "localhost:\(port) on \(name)"
        }
        var host = elsewhere ?? AgentOrigin.display(question.origin)
        if case .userPage(let origin) = question { host = AgentOrigin.display(origin) }
        // "Claude Code on Mac mini wants to open localhost:3000": the Mac's name once.
        if elsewhere != nil, let on = host.range(of: " on "), agentName.hasSuffix(host[on.lowerBound...]) { host.removeSubrange(on.lowerBound...) }
        let title: String
        var message: String
        switch question {
        case .open:
            title = "\(agentName) wants to open \(host)"
            message = "It can read the page and click, type and submit there. It never types into password, card or code fields."
        case .act:
            title = "\(agentName) wants to act on \(host)"
            message = "Acting lets it click, type and submit on this site. It never types into password, card or code fields."
        case .download(_, let file):
            title = "\(agentName) wants to download \(file)"
            message = "The file is saved to your Downloads folder, like any download."
        case .machine(_, let name):
            title = "Let \(name)\u{2019}s agents use this browser?"
            message = "\(agentName) wants to open \(host), in a marked tab of its own without any of your sign-ins. It can read, click and type there. "
                + "Always allow is for every agent on \(name); they still ask about sites you haven\u{2019}t allowed."
        case .history:
            title = "\(agentName) wants to search your history"
            message = "It can see the titles and addresses of pages you visited and when you visited them."
        case .userPage:
            title = "\(agentName) wants to read your page on \(host)"
            message = "It can read the text of the page you have open there. It can't click or type on it."
        case .upload(_, let file):
            title = "\(agentName) wants to upload “\(Self.fileName(file, limit: 48))” to \(host)"
            message = "\(host) gets a copy of this file from \(Self.folderName(file)). Allow covers this file, this once."
        case .checkout:
            title = "\(agentName) wants to check out on \(host)"
            message = "Allow covers this one order: it can fill in the checkout and place the order. It never types into password, card or code fields."
        }
        // (2026-12-23) It is kept for the site, not for the agent the title names.
        switch question {
        case .open, .act, .history, .userPage: if offersAlways { message += " " + Self.alwaysNote }
        case .download, .upload, .checkout, .machine: break
        }
        setText(title: title, message: message)
        switch question {
        case .history: detailLabel.stringValue = "Your browsing history"
        case .userPage(let origin): detailLabel.stringValue = origin
        default: detailLabel.stringValue = elsewhere ?? question.origin
        }
        detailLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        [titleLabel, messageLabel, detailLabel].forEach(addSubview)

        configure(denyButton, "Deny", "aere.agentGrant.deny", .secondary, #selector(denyPressed))
        if case .download = question {
            configure(allowButton, "Download", "aere.agentGrant.allow", .primary, #selector(downloadPressed))
        } else if case .upload = question {
            configure(allowButton, "Allow", "aere.agentGrant.allow", .primary, #selector(uploadPressed))
        } else {
            if case .checkout = question {
                configure(showButton, "Show page", "aere.agentGrant.showPage", .secondary, #selector(showPagePressed))
                showButton.isHidden = true
            } else if offersAlways {
                configure(alwaysButton, "Always allow", "aere.agentGrant.always", .secondary, #selector(alwaysPressed))
            }
            configure(allowButton, "Allow", "aere.agentGrant.allow", .primary, #selector(allowPressed))
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func denyPressed() { if acceptsAnswer { onAnswer?(.deny) } }
    /// Read and act until the agent's chat ends.
    @objc private func allowPressed() { if acceptsAnswer { onAnswer?(.allow(level: .act, scope: .session)) } }
    /// Read and act on this site from now on.
    @objc private func alwaysPressed() { if acceptsAnswer { onAnswer?(.allow(level: .act, scope: .folder)) } }
    @objc private func showPagePressed() { if acceptsAnswer { onShowPage?() } }
    @objc private func downloadPressed() { if acceptsAnswer { onAnswer?(.allow(level: .read, scope: .once)) } }

    @objc private func uploadPressed() { if acceptsAnswer { onAnswer?(.allow(level: .act, scope: .once)) } }

    /// The name of the file at `path` for a card: one line with no bidi or control characters, and its ending always shown.
    nonisolated static func fileName(_ path: String, limit: Int = 80) -> String {
        let name = AgentUntrustedText.line((path as NSString).lastPathComponent, limit: 1000)
        guard name.count > limit else { return name.isEmpty ? "a file" : name }
        let end = limit * 2 / 5
        return "\(name.prefix(limit - 1 - end))…\(name.suffix(end))"
    }

    /// The folder of the file at `path`, as the person knows it ("~/Documents/Taxes").
    nonisolated static func folderName(_ path: String) -> String {
        let folder = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        let line = AgentUntrustedText.line(folder, limit: 2000)
        return line.count > 240 ? "\(line.prefix(120))…\(line.suffix(119))" : line
    }

    /// Gives `answer` as if a button said it (past the guard). Tests use it for the gate's finer levels (read only,
    /// once, this task) that the card no longer offers.
    func answer(_ answer: AgentGrantAnswer) { onAnswer?(answer) }

    override func layout() {
        super.layout()
        let width = min(Self.cardWidth, max(280, bounds.width - 48))
        let inner = width - 48
        titleLabel.preferredMaxLayoutWidth = inner
        messageLabel.preferredMaxLayoutWidth = inner
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let messageHeight = messageLabel.sizeThatFits(NSSize(width: inner, height: 200)).height
        let buttonHeight = allowButton.intrinsicContentSize.height
        let height: CGFloat = 24 + titleHeight + 8 + messageHeight + 6 + 18 + 18 + buttonHeight + 22
        cardRect = NSRect(x: (bounds.width - width) / 2 - AereTheme.shadowOffset / 2, y: 52, width: width, height: height)
        var cursor = cardRect.minY + 24
        titleLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: titleHeight)
        cursor += titleHeight + 8
        messageLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: messageHeight)
        cursor += messageHeight + 6
        detailLabel.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: inner, height: 18)
        cursor += 18 + 18
        // Deny on the left; Always allow and Allow (the primary) on the right.
        var right = cardRect.maxX - 24
        let allowSize = allowButton.intrinsicContentSize
        allowButton.frame = NSRect(x: right - max(allowSize.width, 84), y: cursor, width: max(allowSize.width, 84),
                                   height: allowSize.height)
        right = allowButton.frame.minX - 8
        if alwaysButton.superview != nil {
            let size = alwaysButton.intrinsicContentSize
            alwaysButton.frame = NSRect(x: right - size.width, y: cursor, width: size.width, height: size.height)
        }
        if showButton.superview != nil {
            let size = showButton.intrinsicContentSize
            showButton.frame = NSRect(x: right - size.width, y: cursor, width: size.width, height: size.height)
        }
        let denySize = denyButton.intrinsicContentSize
        denyButton.frame = NSRect(x: cardRect.minX + 24, y: cursor, width: max(denySize.width, 72), height: denySize.height)
        needsDisplay = true
    }
}

// MARK: - Presenting and queueing

@MainActor
final class AgentGrantPresenter {
    /// Unanswered after this long = deny.
    nonisolated(unsafe) static var answerTimeout: TimeInterval = 120
    static let maxQueued = 8
    /// Questions one tab's page may have waiting of its own (`Asker.page`).
    static let maxPerPage = 2
    /// (Your Machines, step 4b) Questions of other Macs' agents, and of their pages, that wait at a time: this Mac's own have the rest.
    static let maxOfGuests = 4

    /// Who is behind a question, in the order they come up.
    enum Asker: Int, CaseIterable {
        /// An agent's call asks for itself, before it does anything (`ask`).
        case call
        /// A page asks while a call works on its tab, or just after.
        case pageInCall
        /// (Your Machines, step 4b) The two above, of another Mac's agent: this Mac's own come first.
        case guest
        /// A page asks by itself.
        case page
    }

    private struct Pending {
        var question: AgentGrantQuestion
        var session: AgentSessionID
        var agentName: String
        weak var tab: WebKitTab?
        var resume: (AgentGrantAnswer) -> Void
        var offersAlways = true
        var from: Asker
        var isGuests = false
        /// The question is about the tab's own page (`enqueue`).
        var holdsCall = true
        /// (Lend a tab, review 2) The tab was the session's when the question was asked (the person's front tab of a
        /// `page` question isn't): if it no longer is when its turn comes (taken back, the session let it go), the
        /// question is refused instead of shown.
        var tabWasSessions = false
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
    /// The window the card is in is closing: the card goes to another one instead of with it.
    private var hostWatch: NSObjectProtocol?
    private weak var closing: BrowserWindowController?
    /// Cards shown (tests).
    private(set) var shownCount = 0
    /// Questions refused because the queue was full (tests).
    private(set) var overflowDenials = 0

    var pendingCount: Int { queue.count + (current == nil ? 0 : 1) }

    /// Asks the user. Resolves with the answer; `.deny` for a full queue, a missing window, a closed tab or a timeout.
    /// `endsWithCall`: the answer is kept nowhere, so when the call that asked is cancelled the card goes with it (an Allow
    /// would do nothing). Any other card stays: its answer is a grant the agent's next try finds.
    func ask(_ question: AgentGrantQuestion, tab: WebKitTab?, session: any AgentSessionContext,
             offersAlways: Bool = true, endsWithCall: Bool = false) async -> AgentGrantAnswer {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enqueue(question, tab: tab, session: session.id, agent: session.agent.displayName,
                        from: .call, offersAlways: offersAlways, token: token) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            // On the main actor, so after the question is in the queue also when the call was cancelled before it asked.
            if endsWithCall { Task { @MainActor [weak self] in self?.withdraw(token) } }
        }
    }

    /// The question `token` is about nothing any more: it is denied, on screen or waiting.
    private func withdraw(_ token: UUID) {
        if let index = queue.firstIndex(where: { $0.token == token }) {
            queue.remove(at: index).resume(.deny)
        } else {
            finish(token: token, .deny)
        }
    }

    /// Nil: nobody answered (the time ran out, there is no window for the card or too many wait, the question was withdrawn).
    func askPerson(_ question: AgentGrantQuestion, session: any AgentSessionContext) async -> AgentGrantAnswer? {
        await withCheckedContinuation { continuation in
            enqueue(question, tab: nil, session: session.id, agent: session.agent.displayName, from: .call) { [weak self] answer in
                continuation.resume(returning: answer != .deny || self?.isPressed == true ? answer : nil)
            }
        }
    }
    /// The answer being handed over is a button the person pressed.
    private var isPressed = false

    /// Callback form (the gate's `askUser`).
    /// `holdsCall`: the agent's call waits for this answer (a download's or a pop-up's card doesn't hold one), so the
    /// time counts as the session waiting on the person (`AgentUserWait`, left out of a script's time limit).
    /// `from` left out: a page's question, `.pageInCall` when a call on the tab is running or just ended. The card is in the
    /// window the person looks at, except a `.page` one: that is in its tab's window.
    /// `offersAlways` false: the card has no "Always allow" (a tab the person lent).
    func enqueue(_ question: AgentGrantQuestion, tab: WebKitTab?, session: AgentSessionID, agent: String,
                 holdsCall: Bool = true, from: Asker? = nil, offersAlways: Bool = true, token: UUID = UUID(),
                 resume: @escaping (AgentGrantAnswer) -> Void) {
        var from = from ?? (AgentAttentionCall.isBehindWhatHappens(in: tab) ? .pageInCall : .page)
        let isGuests = AgentSessionDirectory.session(session)?.guestOf != nil
        if isGuests, from != .page { from = .guest }
        let ofGuests = queue.filter(\.isGuests).count + (current?.isGuests == true ? 1 : 0)
        // Only a call's own questions can fill the queue: one of a page's goes for a question that comes before it, and one
        // tab's page has two of its own waiting at most.
        let isFromSamePage = { (asked: Pending) in asked.from == .page && asked.tab != nil && asked.tab?.id == tab?.id }
        let ofThisPage = queue.filter(isFromSamePage).count + (current.map(isFromSamePage) == true ? 1 : 0)
        let outranked = queue.count >= Self.maxQueued ? queue.lastIndex { $0.from.rawValue > from.rawValue } : nil
        let isFull = queue.count >= Self.maxQueued && outranked == nil
        guard !isFull, from != .page || ofThisPage < Self.maxPerPage, !isGuests || ofGuests < Self.maxOfGuests else {
            overflowDenials += 1
            return resume(.deny)
        }
        var dropped: Pending?
        if let outranked {
            dropped = queue.remove(at: outranked)
            overflowDenials += 1
        }
        defer { dropped?.resume(.deny) }
        // (2026-12-18, card waits) The session waits on the person from now until the answer (any way it comes): a
        // script's time limit leaves this out (`AgentUserWait`).
        let waitToken = holdsCall ? AgentUserWait.shared.begin(AgentUserWait.key(session: session)) : nil
        let tabToken = holdsCall ? tab.map { AgentUserWait.shared.begin(AgentUserWait.key(tab: $0.id)) } : nil
        let answered: (AgentGrantAnswer) -> Void = { answer in
            if let waitToken { AgentUserWait.shared.end(waitToken) }
            if let tabToken { AgentUserWait.shared.end(tabToken) }
            resume(answer)
        }
        let pending = Pending(question: question, session: session, agentName: agent, tab: tab, resume: answered,
                              offersAlways: offersAlways, from: from, isGuests: isGuests, holdsCall: holdsCall,
                              tabWasSessions: tab?.state.agentControl?.sessionID == session, token: token)
        queue.append(pending)
        putFirstThingsFirst()
        showNextIfNeeded()
    }

    /// The first in `Asker`'s order comes first, also before one that is up (that one goes back in the queue).
    private func putFirstThingsFirst() {
        sortQueue()
        guard let shown = current, let first = queue.first, first.from.rawValue < shown.from.rawValue else { return }
        takeDown()
        queue.insert(shown, at: queue.firstIndex { $0.from.rawValue >= shown.from.rawValue } ?? queue.count)
    }

    private func sortQueue() {
        queue = Asker.allCases.flatMap { asker in queue.filter { $0.from == asker } }
    }

    /// (2026-12-23) An agent's call works on `tab` now. What its page asked before about itself matters to that call (a
    /// `navigate` waits for it), so it comes to the person too, with its full time; a question of the call's own goes before it.
    func agentCalls(on tab: UUID) {
        let isPages = { (asked: Pending) in asked.holdsCall && asked.from == .page && asked.tab?.id == tab }
        let isShown = current.map(isPages) == true
        guard isShown || queue.contains(where: isPages) else { return }
        for index in queue.indices where isPages(queue[index]) { queue[index].from = queue[index].isGuests ? .guest : .pageInCall }
        if isShown {
            let isGuests = current?.isGuests == true
            current?.from = isGuests ? .guest : .pageInCall
            startTimeout()
        }
        putFirstThingsFirst()
        placeAgain()
        showNextIfNeeded()
    }

    private func startTimeout() {
        timeout?.cancel()
        guard let token = current?.token else { return }
        let work = DispatchWorkItem { [weak self] in self?.finish(token: token, .deny) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTimeout, execute: work)
    }

    /// The window the question is put in. (2026-12-23) When an agent asks: the window the person is looking
    /// at. It was the tab's own, and the agent window opens behind the person's windows and never comes forward by itself:
    /// a card in it waited unseen until its 120 s were up and the answer was no (a checkout in the benchmark). The card says
    /// which agent and site. A question a page asks by itself, with no agent at work, stays with its tab: a page
    /// can't put questions over the person's own.
    private func controller(for next: Pending) -> BrowserWindowController? {
        // (Your Machines, step 3) A window that is put away only when no open one will do: the person wouldn't see the card.
        let all = AereAppController.shared.browserControllers.filter { !$0.workspace.isIncognito && $0 !== closing }
        let open = all.filter { $0.putAway == nil }
        let controllers = open.isEmpty ? all : open
        let home = homeController(for: next.tab, among: controllers)
        guard next.from != .page else { return home }
        let windows = AgentSessionManager.shared.windows
        if let front = AereAppController.shared.currentBrowser, controllers.contains(where: { $0 === front }),
           front.window?.isMiniaturized == false, !windows.isAgentWindow(front) || Self.isLookedAt(front) { return front }
        if let home, !windows.isAgentWindow(home), Self.isOnScreen(home) { return home }
        return controllers.first { !windows.isAgentWindow($0) && Self.isOnScreen($0) } ?? home
    }

    private static func isLookedAt(_ controller: BrowserWindowController) -> Bool {
        controller.window?.isKeyWindow == true || controller.window?.isMainWindow == true
            || AereAppController.shared.frontBrowserForTests === controller
    }

    private static func isOnScreen(_ controller: BrowserWindowController) -> Bool {
        controller.window?.isVisible == true && controller.window?.isMiniaturized == false
    }

    /// The person went to another window, or the card's window closes: the card goes where they are, and its buttons wait
    /// again (it may come up under the pointer).
    func placeAgain() {
        guard let card = shownCard, let current, let host = controller(for: current), host.window != nil else { return }
        guard card.window !== host.window else {
            card.offersShowPage = current.tab.map { host.selectedTabID != $0.id } ?? false  // another tab was selected
            return
        }
        card.removeFromSuperview()
        AgentBridgeConsent.shared.restartCardGuard()
        place(card, in: host)
        card.restartGuard()
    }

    private func place(_ card: AgentGrantCardView, in host: BrowserWindowController) {
        card.offersShowPage = current?.tab.map { host.selectedTabID != $0.id } ?? false
        card.frame = host.rootView.bounds
        host.rootView.addSubview(card, positioned: .above, relativeTo: nil)
        card.needsLayout = true
        card.layoutSubtreeIfNeeded()
        stopWatchingHost()
        guard let window = host.window else { return }
        hostWatch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak host] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.closing = host
                self.placeAgain()
                self.closing = nil
            }
        }
    }

    private func stopWatchingHost() {
        if let hostWatch { NotificationCenter.default.removeObserver(hostWatch) }
        hostWatch = nil
    }

    private func homeController(for tab: WebKitTab?, among controllers: [BrowserWindowController]) -> BrowserWindowController? {
        if let tab {
            if let shown = controllers.first(where: { $0.selectedTabID == tab.id }) { return shown }
            // Not selected anywhere: the window on its Space (the agent window), before any window that knows the tab.
            if let there = controllers.first(where: { c in c.workspace.items[tab.id].map { c.workspace.isItem($0, visibleIn: c.currentSpace) } ?? false }) {
                return there
            }
            if let owner = controllers.first(where: { $0.workspace.items[tab.id] != nil }) { return owner }
        }
        return controllers.first
    }

    private func showNextIfNeeded() {
        guard current == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        if let tab = next.tab, tab.isClosed { next.resume(.deny); return showNextIfNeeded() }
        // (Lend a tab, review 2) Queued on a tab of the session's that it no longer controls (the person took it back).
        if next.tabWasSessions, next.tab?.state.agentControl?.sessionID != next.session {
            next.resume(.deny)
            return showNextIfNeeded()
        }
        guard let host = controller(for: next), host.window != nil else {
            next.resume(.deny)
            return showNextIfNeeded()
        }
        let card = AgentGrantCardView(question: next.question, agentName: next.agentName, offersAlways: next.offersAlways)
        let token = next.token
        card.onAnswer = { [weak self] answer in self?.finish(token: token, answer, isPressed: true) }
        card.onShowPage = { [weak self] in
            guard let current = self?.current, current.token == token, let tab = current.tab else { return }
            AgentMonitorController.expandHandler(AgentMonitorExpandRequest(sessionID: current.session, tabID: tab.id, fromTakeOver: false))
        }
        current = next
        shownCard = card
        place(card, in: host)
        shownCount += 1
        // (M18b) The session waits for the user while its card is on screen.
        attentionToken = AgentAttentionModel.shared.needsYou(next.session, AgentAttentionModel.note(for: next.question))
        startTimeout()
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

    private func finish(token: UUID, _ answer: AgentGrantAnswer, isPressed: Bool = false) {
        guard let done = current, done.token == token else { return }
        takeDown()
        self.isPressed = isPressed
        done.resume(answer)
        self.isPressed = false
        showNextIfNeeded()
    }

    /// The card goes, with everything that belongs to it; its question is the caller's to answer or to queue again.
    private func takeDown() {
        guard let done = current else { return }
        current = nil
        timeout?.cancel()
        timeout = nil
        if let watched = watcher { watched.tab.unwatchClose(watched.token) }
        watcher = nil
        stopWatchingHost()
        shownCard?.onAnswer = nil
        shownCard?.removeFromSuperview()
        shownCard = nil
        if let attentionToken { AgentAttentionModel.shared.clear(attentionToken, session: done.session) }
        attentionToken = nil
        AgentBridgeConsent.shared.restartCardGuard()  // that kind of card may have been under this one
    }

    /// The session ended or its task ended: its cards and queued questions are denied.
    func cancel(session: AgentSessionID) {
        let (mine, rest) = (queue.filter { $0.session == session }, queue.filter { $0.session != session })
        queue = rest
        mine.forEach { $0.resume(.deny) }
        if let current, current.session == session { finish(token: current.token, .deny) }
    }

    /// The agent of `session` has gone (its connection takes no more calls): its questions about uploads are denied.
    func withdrawUploads(session: AgentSessionID) {
        for asked in queue + [current].compactMap({ $0 }) where asked.session == session {
            if case .upload = asked.question { withdraw(asked.token) }
        }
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
