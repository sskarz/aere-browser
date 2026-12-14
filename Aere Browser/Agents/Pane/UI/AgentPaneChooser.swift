//
//  AgentPaneChooser.swift
//  Aere Browser
//
//  (2026-12-13, Sanskar picked design B "Pick up where you left off" for the agent picker.) The pane's chooser:
//
//    • `AgentPaneChooserHero`: one big card for the agent used last, with "Keep going" (reopens the last chat, when the
//      agent can) and "New chat". Shown only when that agent is ready.
//    • `AgentPaneChooserRow`: every other agent as a slim card row (the whole row is the button), with its logo, name,
//      one plain status line and its next step on the right: an arrow (ready), "Sign in" (signed out) or "Set it up"
//      (not on this Mac yet; the row is dashed and the logo faded).
//    • (2026-12-13, agent lists) `AgentPaneChooserNoChatRow`: an agent Aere knows but can't run chats for (Cursor), in
//      its place in the roster's order, with its state and why it can't be picked ("Cursor can browse with Aere, but
//      Aere can't run its chats yet."). Row status lines are the roster's (`AereAgentState.line`), the same words
//      Settings ▸ AI Agents ▸ "Your agents" shows; only "Signed out" and setup progress are the pane's own.
//
//  Nothing here names a model or changes how an agent runs: the rows only show what detection found.
//
//  Identifiers (tests): every agent's start button stays `aere.agentPane.agent.<kind>` (the hero's "New chat", or the
//  row), its status line under trouble `aere.agentPane.agentReason.<kind>`; "Keep going" is `aere.agentPane.resumeLast`.
//  An agent without chats: `aere.agentPane.agent.<roster raw>` (value "noChat"), its line `aere.agentPane.agentReason.<raw>`.
//

import AppKit
import SwiftUI

/// The agent used last, as the chooser's big card shows it.
struct AgentPaneChooserLast: Equatable {
    var kind: AgentPaneAgentKind
    /// One line under the name ("Last chat: “Fix the login form” · 2 h ago", "You used it last time.").
    var detail: String
    /// "Keep going" shows (its last chat can be reopened and no other window is using it).
    var canResume: Bool
}

/// What an agent's row asks for next.
enum AgentPaneChooserStep: Equatable {
    case start
    case signIn
    case setUp
    /// Not ready and nothing one press can fix (the status line says why).
    case unavailable

    static func of(_ choice: AgentPaneAgentChoice, signedOut: Bool) -> AgentPaneChooserStep {
        if choice.isAvailable { return signedOut ? .signIn : .start }
        return choice.needsSetup ? .setUp : .unavailable
    }
}

/// Agents that last failed to start because they weren't signed in, until one of their chats starts (kept across
/// launches, so the chooser can say "Signed out" before the next try).
enum AgentPaneSignInMemory {
    static let defaultsKey = "aere.agentPane.needsSignIn"

    @MainActor
    static func load() -> Set<AgentPaneAgentKind> {
        let raw = AereSettings.shared.defaults.stringArray(forKey: defaultsKey) ?? []
        return Set(raw.prefix(16).compactMap(AgentPaneAgentKind.init(rawValue:)))
    }

    @MainActor
    static func set(_ kind: AgentPaneAgentKind, needsSignIn: Bool) {
        var kinds = load()
        guard kinds.contains(kind) != needsSignIn else { return }
        if needsSignIn { kinds.insert(kind) } else { kinds.remove(kind) }
        AereSettings.shared.defaults.set(kinds.map(\.rawValue).sorted(), forKey: defaultsKey)
    }
}

/// The agent whose chat started last (any agent; the last chat itself is only kept for agents that can reopen it).
enum AgentPaneLastAgent {
    static let defaultsKey = "aere.agentPane.lastAgent"

    @MainActor
    static func load() -> AgentPaneAgentKind? {
        AereSettings.shared.defaults.string(forKey: defaultsKey).flatMap(AgentPaneAgentKind.init(rawValue:))
    }

    @MainActor
    static func save(_ kind: AgentPaneAgentKind) {
        AereSettings.shared.defaults.set(kind.rawValue, forKey: defaultsKey)
    }
}

// MARK: - The big card

/// The card for the agent used last: caption, logo, name, one line about the last chat, and its buttons.
final class AgentPaneChooserHero: FlippedView {
    let caption = AgentPaneRowView.label("PICK UP WHERE YOU LEFT OFF", font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy),
                                         swatch: .accent, selectable: false)
    let logo = AgentBrandLogoView(logo: nil, size: 44)
    let nameLabel = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 20, weight: .bold), selectable: false)
    let detailLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    let resumeButton = ScribbleNSButton(frame: .zero)
    let newChatButton = ScribbleNSButton(frame: .zero)
    private var kind: AgentPaneAgentKind?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        caption.setAccessibilityElement(false)
        resumeButton.title = "Keep going"
        resumeButton.style = .primary
        resumeButton.refusesFirstResponder = true
        ScribbleLabels.identify(resumeButton, "aere.agentPane.resumeLast", label: "Keep going with your last chat")
        newChatButton.title = "New chat"
        newChatButton.refusesFirstResponder = true
        [caption, logo, nameLabel, detailLabel, resumeButton, newChatButton].forEach(addSubview)
        ScribbleLabels.identify(self, "aere.agentPane.lastAgentCard", label: "Pick up where you left off")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ last: AgentPaneChooserLast, choice: AgentPaneAgentChoice, signedOut: Bool, canResume: Bool) {
        kind = last.kind
        logo.logo = AgentBrandLogo.forAgent(last.kind.rawValue)
        nameLabel.stringValue = choice.displayName
        detailLabel.stringValue = signedOut ? "Signed out. Sign in to keep going." : last.detail
        detailLabel.textColor = (signedOut ? AereTheme.Swatch.warningText : AereTheme.Swatch.inkSecondary).nsColor
        // Its identifier only while it explains trouble (tests look reasons up by kind).
        if signedOut {
            ScribbleLabels.identify(detailLabel, "aere.agentPane.agentReason.\(last.kind.rawValue)", label: detailLabel.stringValue)
        } else {
            clearIdentifier(detailLabel)
            detailLabel.setAccessibilityLabel(detailLabel.stringValue)
        }
        resumeButton.isHidden = !(canResume && last.canResume) || signedOut
        newChatButton.title = signedOut ? "Sign in" : "New chat"
        newChatButton.style = resumeButton.isHidden ? .primary : .secondary
        newChatButton.isEnabled = true
        newChatButton.seed = AereTheme.seed(for: "aere.agentPane.agent.\(last.kind.rawValue)")
        resumeButton.seed = AereTheme.seed(for: "aere.agentPane.resume.\(last.kind.rawValue)")
        ScribbleLabels.identify(newChatButton, "aere.agentPane.agent.\(last.kind.rawValue)",
                                label: signedOut ? "Sign in to \(choice.displayName)" : "New chat with \(choice.displayName)")
        newChatButton.setAccessibilityValue("available")
        isHidden = false
        needsLayout = true
        needsDisplay = true
    }

    /// Hidden (no last agent): its buttons and line give up their agent identifiers, so tests find the rows.
    func hide() {
        isHidden = true
        kind = nil
        clearIdentifier(newChatButton)
        clearIdentifier(detailLabel)
    }

    private func clearIdentifier(_ view: NSView) {
        view.identifier = nil
        view.setAccessibilityIdentifier(nil)
    }

    /// Left edge of the name and line, and their width, inside a card `width` wide (the same in measuring and layout).
    private static func textMetrics(width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let faceWidth = width - AereTheme.shadowOffset - 3
        let x = 1.5 + 18 + 44 + 14
        return (x, max(10, 1.5 + faceWidth - 18 - x))
    }

    /// The card's height at `width` (the card face plus its shadow).
    func height(for width: CGFloat) -> CGFloat {
        let text = Self.textMetrics(width: width).width
        let detail = max(14, AgentPaneRowView.textHeight(detailLabel, width: text))
        let title = max(24, AgentPaneRowView.textHeight(nameLabel, width: text))
        return 1.5 + 18 + 14 + 12 + max(44, title + 2 + detail) + 14 + 34 + 18 + AereTheme.shadowOffset + 1.5
    }

    override func layout() {
        super.layout()
        let face = faceRect
        var y = face.minY + 18
        let x = face.minX + 18
        let inner = face.width - 36
        caption.frame = NSRect(x: x, y: y, width: inner, height: 14)
        y += 14 + 12
        let (textX, textWidth) = Self.textMetrics(width: bounds.width)
        let th = max(24, AgentPaneRowView.textHeight(nameLabel, width: textWidth))
        let dh = max(14, AgentPaneRowView.textHeight(detailLabel, width: textWidth))
        let block = max(44, th + 2 + dh)
        logo.frame = NSRect(x: x, y: y + (block - 44) / 2, width: 44, height: 44)
        let textTop = y + (block - (th + 2 + dh)) / 2
        nameLabel.frame = NSRect(x: textX, y: textTop, width: textWidth, height: th)
        detailLabel.frame = NSRect(x: textX, y: textTop + th + 2, width: textWidth, height: dh)
        y += block + 14
        var bx = x
        for button in [resumeButton, newChatButton] where !button.isHidden {
            let size = button.intrinsicContentSize
            let width = max(0, min(max(size.width + 24, 110), inner - (bx - x)))
            button.frame = NSRect(x: bx, y: y, width: width, height: size.height)
            bx += width + 10
        }
    }

    private var faceRect: CGRect {
        let off = AereTheme.shadowOffset
        return CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: AereTheme.seed(for: "aere.agentPane.hero.\(kind?.rawValue ?? "")"),
                                     dark: dark, radius: 14, anchored: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - A row

/// (2026-12-13, agent lists) One agent as a slim card: logo, name, one status line and its next step on the right. The
/// chat rows (`AgentPaneChooserRow`) and the rows of agents Aere can't run chats for (`AgentPaneChooserNoChatRow`) are
/// drawn alike, in the roster's order, so the chooser lists every agent Settings lists.
class AgentPaneChooserCard: ScribbleNSButton {
    let agent: AereAgent
    /// The roster's state (the same words Settings shows); nil when it isn't known.
    let agentState: AereAgentState?
    fileprivate(set) var step: AgentPaneChooserStep
    let statusLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    static let minHeight: CGFloat = 56
    private static let logoSize: CGFloat = 30

    fileprivate init(agent: AereAgent, state: AereAgentState?, step: AgentPaneChooserStep, seedKey: String) {
        self.agent = agent
        self.agentState = state
        self.step = step
        super.init(frame: .zero)
        title = ""
        seed = AereTheme.seed(for: "aere.agentPane.agent.\(seedKey)")
        statusLabel.setAccessibilityElement(false)
        addSubview(statusLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var displayName: String { agent.displayName }

    /// Whether the status line explains trouble (it is then the choice's "reason" for tests and VoiceOver).
    var showsReason: Bool { step != .start }

    fileprivate func applyStep(line: String) {
        statusLabel.stringValue = line
        statusLabel.textColor = (step == .signIn ? AereTheme.Swatch.warningText : AereTheme.Swatch.inkSecondary).nsColor
        statusLabel.font = AereTheme.nsBodyFont(size: 11.5, weight: step == .signIn ? .bold : .regular)
        isEnabled = step != .unavailable
        let action = switch step {
        case .start: "Start a chat with"
        case .signIn: "Sign in to"
        case .setUp: "Set up"
        case .unavailable: "Unavailable:"
        }
        setAccessibilityHelp("\(statusLabel.stringValue). \(action) \(displayName)")
        needsLayout = true
        needsDisplay = true
    }

    /// Replaces the status line ("Setting up…", why a setup failed) and enables or disables the row.
    func setNote(_ text: String, enabled: Bool) {
        statusLabel.stringValue = text
        statusLabel.setAccessibilityLabel(text)
        statusLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        statusLabel.font = AereTheme.nsBodyFont(size: 11.5)
        setAccessibilityHelp(text)
        isEnabled = enabled
        needsLayout = true
        needsDisplay = true
    }

    /// The trailing step's label, or nil for the arrow.
    private var stepTitle: String? {
        switch step {
        case .start, .unavailable: nil
        case .signIn: "Sign in"
        case .setUp: "Set it up"
        }
    }

    private var stepFont: NSFont { AereTheme.nsBodyFont(size: 12, weight: .bold) }

    private var stepWidth: CGFloat {
        guard let stepTitle else { return step == .start ? 18 : 0 }
        return ceil((stepTitle as NSString).size(withAttributes: [.font: stepFont]).width) + 24
    }

    private var textX: CGFloat { 14 + Self.logoSize + 12 }
    private func textWidth(in width: CGFloat) -> CGFloat { max(20, width - textX - 14 - stepWidth - 10) }

    func height(for width: CGFloat) -> CGFloat {
        let status = AgentPaneRowView.textHeight(statusLabel, width: textWidth(in: width))
        return max(Self.minHeight, 11 + 18 + status + 11)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.minHeight) }

    override func layout() {
        super.layout()
        let width = textWidth(in: bounds.width)
        let status = AgentPaneRowView.textHeight(statusLabel, width: width)
        let top = (bounds.height - (18 + status)) / 2
        statusLabel.frame = NSRect(x: textX, y: top + 18, width: width, height: status)
    }

    /// The label is drawn on the button, so every click inside lands on the row.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let face = bounds.insetBy(dx: 1.5, dy: 1.5)
        let missing = step == .setUp || step == .unavailable
        let lifted = hovering && isEnabled && !isHighlighted

        // A lifted row shows a small checker shadow; a pressed one sits flat on paper.
        if lifted {
            let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: 2.5, dy: 2.5), radius: 12, seed: seed, wobble: 0.6,
                                                      outline: false).cgPath
            ScribbleTexture.fillChecker(ctx, area: shadow, color: ink, cell: AereTheme.checkerCell)
        }
        let body = ScribblePen.roughRoundedRect(face, radius: 12, seed: seed, wobble: 0.6, outline: false).cgPath
        ctx.addPath(body)
        ctx.setFillColor((isHighlighted ? AereTheme.Swatch.paper : AereTheme.Swatch.card).cgColor(dark: dark))
        ctx.fillPath()
        ctx.saveGState()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 12, seed: seed, wobble: 0.6, outline: true).cgPath)
        ctx.setStrokeColor(missing ? AereTheme.Swatch.inkSecondary.cgColor(dark: dark) : ink)
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if missing { ctx.setLineDash(phase: 0, lengths: [5, 5]) }
        ctx.strokePath()
        ctx.restoreGState()

        // Logo (faded when it isn't on this Mac yet).
        let logoRect = CGRect(x: 14, y: (bounds.height - Self.logoSize) / 2, width: Self.logoSize, height: Self.logoSize)
        if let mark = agent.logo {
            ctx.saveGState()
            if missing { ctx.setAlpha(0.45) }
            mark.draw(in: logoRect, ctx: ctx, dark: dark)
            ctx.restoreGState()
        }

        // Name.
        let nameAttributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 14, weight: .heavy), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
        let statusHeight = AgentPaneRowView.textHeight(statusLabel, width: textWidth(in: bounds.width))
        let top = (bounds.height - (18 + statusHeight)) / 2
        let nameRect = CGRect(x: textX, y: top, width: textWidth(in: bounds.width), height: 18)
        (displayName as NSString).draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                             attributes: nameAttributes)

        // The next step on the right.
        let right = bounds.maxX - 14
        if let stepTitle {
            let pill = CGRect(x: right - stepWidth, y: bounds.midY - 14, width: stepWidth, height: 28)
            let solid = step == .setUp
            let pillPath = ScribblePen.roughRoundedRect(pill, radius: 14, seed: seed &+ 5, wobble: 0.5, outline: false).cgPath
            ctx.addPath(pillPath)
            ctx.setFillColor(solid ? ink : AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(pill, radius: 14, seed: seed &+ 5, wobble: 0.5, outline: true).cgPath)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: stepFont,
                .foregroundColor: (solid ? AereTheme.Swatch.onInk : AereTheme.Swatch.ink).resolved(dark: dark)]
            let size = (stepTitle as NSString).size(withAttributes: attributes)
            (stepTitle as NSString).draw(at: CGPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2),
                                         withAttributes: attributes)
        } else if step == .start {
            let arrow = CGRect(x: right - 16, y: bounds.midY - 8, width: 16, height: 16)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: arrow.minX + 1, y: arrow.midY))
            path.addLine(to: CGPoint(x: arrow.maxX - 1, y: arrow.midY + 0.4))
            path.move(to: CGPoint(x: arrow.maxX - 6, y: arrow.minY + 2.5))
            path.addLine(to: CGPoint(x: arrow.maxX - 1, y: arrow.midY + 0.4))
            path.addLine(to: CGPoint(x: arrow.maxX - 6.5, y: arrow.maxY - 2.5))
            ctx.addPath(path)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(2)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
    }
}

/// One agent Aere can chat with. The whole row is the button.
final class AgentPaneChooserRow: AgentPaneChooserCard {
    let choice: AgentPaneAgentChoice

    init(choice: AgentPaneAgentChoice, signedOut: Bool, state: AereAgentState? = nil) {
        self.choice = choice
        let step = AgentPaneChooserStep.of(choice, signedOut: signedOut)
        super.init(agent: AereAgent(kind: choice.kind), state: state, step: step, seedKey: choice.kind.rawValue)
        applyStep(line: Self.line(choice, step: step, state: state))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var displayName: String { choice.displayName }

    /// The roster's status line (the words Settings shows for this agent), "Signed out" when its last start said so, and
    /// what the pane alone knows when the agent is here but something only the person can give is missing.
    static func line(_ choice: AgentPaneAgentChoice, step: AgentPaneChooserStep, state: AereAgentState?) -> String {
        if step == .signIn { return "Signed out" }
        guard let state, state.presence != .unknown else {
            return step == .start ? "Ready" : choice.unavailableReason ?? "Not available"
        }
        if step == .unavailable, state.isHere, let reason = choice.unavailableReason, !reason.isEmpty {
            return "\(state.line) · \(reason)"
        }
        return state.line
    }
}

/// (2026-12-13, agent lists) An agent Aere knows but whose chats it can't run (Cursor): listed all the same, with its
/// state and, in plain words, why it can't be picked. Not a button anyone can press.
final class AgentPaneChooserNoChatRow: AgentPaneChooserCard {
    init(agent: AereAgent, state: AereAgentState?) {
        super.init(agent: agent, state: state, step: .unavailable, seedKey: agent.rawValue)
        let limitation = agent.chatLimitation ?? "Aere can't run its chats yet."
        if let state, state.presence != .unknown {
            applyStep(line: "\(state.line) · \(limitation)")
        } else {
            applyStep(line: limitation)
        }
        statusLabel.setAccessibilityLabel(statusLabel.stringValue)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
