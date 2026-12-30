//
//  AgentPaneNewChat.swift
//  Aere Browser
//
//  (Agents redesign PR 2, "the agent is a chip, not a first step") What a new chat is made of, besides the composer:
//
//    • The agent it starts with (`AgentPaneAgentPicking`): the one used last (`AgentPaneLastAgent`) when it is ready,
//      else the first ready agent in the roster's order. Only agents that are ready to chat are ever offered: an agent
//      that isn't on this Mac, needs setting up or last failed because it was signed out (`AgentPaneSignInMemory`) is
//      left out. Setting agents up and signing in happens only in Settings ▸ AI Agents and onboarding.
//    • The heading over the box ("What should we work on?") and, when no agent is ready, one quiet line linking to
//      Settings ▸ AI Agents (`AgentPaneEmptyView`, in AgentPaneView.swift).
//    • "Recent" under the box (`AgentPaneRecentList`): this window's chats and the last few saved ones
//      (`AgentPaneRecentChats`), each with its agent's logo, title and state; a click reopens it. "Keep going" is the
//      top row.
//
//  Nothing here names a model or changes how an agent runs.
//
//  Identifiers (tests): the agent menu's rows `aere.agentPane.agent.<kind>`, the chip `aere.agentPane.agentChip`, the
//  Recent rows `aere.agentPane.recent.<n>`, the zero-ready line `aere.agentPane.noAgent`.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// Agents that just failed to start because they weren't signed in. The failed chat's agent menu leaves them out
/// (signing in happens in Settings). (PR 2 review) Kept in memory only, and forgotten when Settings ▸ AI Agents opens
/// (`offerAgain`), so an agent is never hidden for good. (Nightly review) Not when the pane looks for agents again (New
/// Chat, the pane opening): a signed-out agent used last would start, and fail, again every time.
/// Settings ▸ AI Agents shows each of them as signed out, with "Sign in…" (`signedOutInSettings`), until a chat with it
/// starts or the person signs in. (2026-12-16, real play-test) Claude Code starts a chat while signed out and only says so
/// when it gets a message, so for an agent that failed that way a start proves nothing: an answered message does.
@MainActor
enum AgentPaneSignInMemory {
    private static var kinds: Set<AgentPaneAgentKind> = []
    private static var settingsKinds: Set<AgentPaneAgentKind> = [] {
        didSet { if settingsKinds != oldValue { NotificationCenter.default.post(name: didChange, object: nil) } }
    }
    /// `signedOutInSettings` changed (an open Settings window draws its rows again).
    static let didChange = Notification.Name("aere.agentPane.signInMemory.didChange")
    /// The agent menu offers agents again that it had left out.
    static let didOfferAgain = Notification.Name("aere.agentPane.signInMemory.didOfferAgain")
    /// Agents whose MESSAGE failed because they're signed out.
    private static var failedOnMessage: Set<AgentPaneAgentKind> = []
    /// Signed-out agents that say so themselves (`heard`).
    private static var saidSignedOut: Set<AgentPaneAgentKind> = []

    static func load() -> Set<AgentPaneAgentKind> { kinds }

    /// (Nightly review) The agents whose Settings row says "Signed out" with a Sign in button.
    static var signedOutInSettings: Set<AgentPaneAgentKind> { settingsKinds }

    static func set(_ kind: AgentPaneAgentKind, needsSignIn: Bool) {
        if needsSignIn {
            kinds.insert(kind)
            settingsKinds.insert(kind)
        } else {
            kinds.remove(kind)
            settingsKinds.remove(kind)
            failedOnMessage.remove(kind)
            saidSignedOut.remove(kind)
        }
    }

    /// (2026-12-27) What `kind` itself answered when asked. Signed out and then signed in again, in a terminal say: it isn't signed out any
    /// more. Its "signed in" alone doesn't count: a sign-in the service refuses still looks like one to the agent. Nor does one that a phone
    /// began, until it is known whose account it is (`RemoteHostSignIns`).
    static func heard(_ kind: AgentPaneAgentKind, isSignedIn: Bool) {
        guard settingsKinds.contains(kind), !RemoteHostSignIns.shared.isUnsettled(kind) else { return }
        if !isSignedIn { saidSignedOut.insert(kind) } else if saidSignedOut.contains(kind) { set(kind, needsSignIn: false) }
    }

    /// Asks Claude Code or Codex whether it is signed in (the others can't say outside a chat), and hears the answer. When a chat finds it
    /// signed out, and whenever Settings comes to the front.
    static func ask(_ kind: AgentPaneAgentKind) {
        guard kind == .claude || kind == .codex, AereSettings.shared.agentsEnabled, let launcher = AgentPaneServices.launcher,
              AgentCredentials.isRealApp || !(launcher is AgentPaneLauncher) || AgentPaneServices.testSignInRoute != nil else { return }
        Task {
            guard let route = await launcher.signInRoute(kind), AereSettings.shared.agentsEnabled else { return }
            switch await RemoteHostSignIns.account(route) {
            case .signedOut?: heard(kind, isSignedIn: false)
            case .signedIn?: heard(kind, isSignedIn: true)
            case nil: break
            }
        }
    }

    /// (2026-12-25) `kind` isn't signed in, as Aere found out by itself: nobody tried to chat with it, so the agent menu keeps it, and says why
    /// once somebody does.
    static func foundSignedOut(_ kind: AgentPaneAgentKind) { settingsKinds.insert(kind) }

    /// It was signed out before Aere started again. The agent menu keeps it, as after `foundSignedOut`.
    static func stillSignedOut(_ kind: AgentPaneAgentKind) {
        // (Claude Code only says so at a message.)
        if kind == .claude { failedOnMessage.insert(kind) }
        settingsKinds.insert(kind)
    }

    /// A message to `kind` failed because it isn't signed in.
    static func messageNeedsSignIn(_ kind: AgentPaneAgentKind) {
        set(kind, needsSignIn: true)
        failedOnMessage.insert(kind)
        saidSignedOut.remove(kind)
    }

    /// A chat with `kind` started: it is signed in, unless it is an agent that only says so at the first message.
    static func chatStarted(_ kind: AgentPaneAgentKind) {
        if !failedOnMessage.contains(kind) { set(kind, needsSignIn: false) }
    }

    /// Settings ▸ AI Agents opened: the agent menu offers every agent again (Settings still shows who is signed out).
    static func offerAgain() {
        guard !kinds.isEmpty else { return }
        kinds = []
        NotificationCenter.default.post(name: didOfferAgain, object: nil)
    }

    static func clear() {
        kinds = []
        settingsKinds = []
        failedOnMessage = []
        saidSignedOut = []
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

/// Which agents the agent chip offers, which one a new chat starts with, and the plain line under each.
enum AgentPaneAgentPicking {
    /// The agents ready to chat, in the roster's order (the order Settings ▸ AI Agents lists them in).
    static func ready(_ choices: [AgentPaneAgentChoice], signedOut: Set<AgentPaneAgentKind>) -> [AgentPaneAgentChoice] {
        let order = AereAgent.allCases
        return choices.filter { $0.isAvailable && !signedOut.contains($0.kind) }.sorted { a, b in
            (order.firstIndex(of: AereAgent(kind: a.kind)) ?? .max) < (order.firstIndex(of: AereAgent(kind: b.kind)) ?? .max)
        }
    }

    /// The agent a new chat starts with: the one used last when it is ready, else the first ready one.
    static func defaultChoice(_ ready: [AgentPaneAgentChoice], last: AgentPaneAgentKind?) -> AgentPaneAgentChoice? {
        ready.first { $0.kind == last } ?? ready.first
    }

    /// One plain line under an agent in the menu: "Last used · ready", "Signs in with ChatGPT", "Ready", "Uses your
    /// keys or a local model".
    static func line(for kind: AgentPaneAgentKind, isLast: Bool) -> String {
        if isLast { return "Last used · ready" }
        switch kind {
        case .codex: return "Ready · your ChatGPT sign-in"
        case .antigravity: return "Ready · your Google account"
        case .copilot: return "Ready · your GitHub account"
        case .opencode: return "Your keys or a local model"
        default: return "Ready"
        }
    }

    static let pickFootnote = "Add more in Settings ▸ AI Agents."
    static let noAgentLine = "Add an agent in Settings ▸ AI Agents."
}

// MARK: - Recent

/// One row of "Recent": a chat of this window, or a saved one that can be reopened.
struct AgentPaneRecentItem: Equatable {
    enum Target: Equatable {
        /// A chat of this window (its index in the controller's chats).
        case open(ObjectIdentifier)
        /// A saved chat (`AgentPaneRecentChats`).
        case saved(AgentPaneLastChat)
    }
    var kind: AgentPaneAgentKind
    var title: String
    /// "Working · 4 min", "Ready to review ✓", "Yesterday".
    var state: String
    var target: Target

    /// The same for the same chat when the list is made again.
    @MainActor var key: String {
        let id: ProjectSectionModel.ChatRow.ID = switch target {
        case .open(let chat): .open(chat)
        case .saved(let saved): .recent(saved)
        }
        return ProjectSectionModel.ChatRow(id: id, kind: kind, title: title, at: .distantPast, needsYou: false, isSelected: false).key
    }

    /// "Today", "Yesterday", "3 days ago", "12 Dec" for a saved chat.
    static func day(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "Earlier" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2...6: return "\(days) days ago"
        default:
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate("d MMM")
            return formatter.string(from: date)
        }
    }
}

/// A Recent row: the agent's logo, the chat's title and its state on the right. The whole row is the button.
/// (Managing things) A click opens it; ↓ from the empty box comes here, then Return renames, ⌫ deletes and ⌘↓ or Space opens,
/// as in the sidebar.
final class AgentPaneRecentRow: KeyedItemView {
    let item: AgentPaneRecentItem
    private var isPressed = false { didSet { if isPressed != oldValue { needsDisplay = true } } }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    static let height: CGFloat = 40
    /// How big the chat round it is drawn.
    var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    private static let pad: CGFloat = 12
    private var titleX: CGFloat { Self.pad + 30 * scale }

    init(item: AgentPaneRecentItem, index: Int) {
        self.item = item
        super.init(itemID: item.key)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        ScribbleLabels.identify(self, "aere.agentPane.recent.\(index)", label: item.title)
        setAccessibilityValue(item.state)
        setAccessibilityHelp("Open this chat")
        toolTip = item.title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseDragged(with event: NSEvent) { isPressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }
    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
    func performClick(_ sender: Any?) { onOpen?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isHovering || isPressed {
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.hover.cgColor(dark: dark))
            ctx.fillPath()
        }
        let logo = 18 * scale
        let logoRect = CGRect(x: Self.pad, y: (bounds.height - logo) / 2, width: logo, height: logo)
        AgentBrandLogo.forAgent(item.kind.rawValue)?.draw(in: logoRect, ctx: ctx, dark: dark)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let stateAttributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 13 * scale),
                                                              .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark)]
        let stateWidth = min(bounds.width * 0.45, ceil((item.state as NSString).size(withAttributes: stateAttributes).width))
        let stateSize = (item.state as NSString).size(withAttributes: stateAttributes)
        (item.state as NSString).draw(with: NSRect(x: bounds.width - Self.pad - stateWidth, y: (bounds.height - stateSize.height) / 2,
                                                   width: stateWidth, height: stateSize.height),
                                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                      attributes: stateAttributes.merging([.paragraphStyle: style]) { $1 })
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 14 * scale, weight: .medium), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
                                                              .paragraphStyle: style]
        let titleHeight = (item.title as NSString).size(withAttributes: titleAttributes).height
        (item.title as NSString).draw(with: NSRect(x: titleX, y: (bounds.height - titleHeight) / 2,
                                                   width: max(0, bounds.width - titleX - Self.pad - stateWidth - 12), height: titleHeight),
                                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: titleAttributes)
    }
}

/// "Recent" (in a project: "Recent in <project>") under the new chat box.
final class AgentPaneRecentList: FlippedView {
    let caption = AgentPaneRowView.label("Recent", font: AereTheme.nsBodyFont(size: 13), swatch: .inkSecondary, selectable: false)
    private(set) var rows: [AgentPaneRecentRow] = []
    var onPick: ((AgentPaneRecentItem) -> Void)?
    /// What can be done with a row's chat (its right-click menu and its keys).
    var itemMenu: ((AgentPaneRecentRow) -> ItemMenu?)?
    let keyed = KeyedItemList(markIdentifier: "aere.agentPane.recentFocusMark")
    /// How big the chat round it is drawn.
    var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            caption.font = AereTheme.nsBodyFont(size: 13 * scale)
            rows.forEach { $0.scale = scale }
            needsLayout = true
        }
    }
    private var rowHeight: CGFloat { (AgentPaneRecentRow.height * scale).rounded() }
    private var captionHeight: CGFloat { (26 * scale).rounded() }
    /// Rows that fit (the rest aren't shown).
    var maxRows = 5 { didSet { if maxRows != oldValue { needsLayout = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.recent", label: "Recent chats")
        caption.maximumNumberOfLines = 1
        caption.lineBreakMode = .byTruncatingTail
        caption.setAccessibilityElement(false)
        addSubview(caption)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var items: [AgentPaneRecentItem] { rows.map(\.item) }

    func show(_ items: [AgentPaneRecentItem], projectName: String?) {
        caption.stringValue = projectName.map { "Recent in \($0)" } ?? "Recent"
        setAccessibilityLabel(projectName.map { "Recent in \($0)" } ?? "Recent chats")
        guard items != self.items else { return }
        keyed.update {
            rows.forEach { $0.removeFromSuperview() }
            rows = items.enumerated().map { index, item in
                let row = AgentPaneRecentRow(item: item, index: index)
                row.scale = scale
                row.onOpen = { [weak self] in self?.onPick?(item) }
                row.onSpace = row.onOpen
                row.itemMenu = { [weak self, weak row] in row.flatMap { self?.itemMenu?($0) } ?? ItemMenu() }
                row.onRename = { [weak row] in row?.itemMenu?().rename?.handler() }
                row.onDelete = { [weak row] in row?.itemMenu?().delete.last?.handler() }
                addSubview(row)
                return row
            }
            return rows
        }
        needsLayout = true
    }

    func height(forRows count: Int) -> CGFloat {
        count == 0 ? 0 : captionHeight + CGFloat(count) * rowHeight
    }

    var preferredHeight: CGFloat { height(forRows: min(rows.count, maxRows)) }

    override func layout() {
        super.layout()
        caption.frame = NSRect(x: 10, y: 0, width: bounds.width - 20, height: (18 * scale).rounded())
        var y = captionHeight
        for (index, row) in rows.enumerated() {
            row.isHidden = index >= maxRows
            guard !row.isHidden else { continue }
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            y += rowHeight
        }
    }
}
