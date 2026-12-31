//
//  AgentPaneQueue.swift
//  Aere Browser
//
//  (2026-12-17, thread "Add message queueing and interrupt to agent chats") Writing to an agent while it works, the way
//  that agent's own terminal does it. Each harness has its own keys and rules, and Aere follows each one
//  (Sanskar: "the UX needs to be the exact same as harnesses across all harness options"):
//
//    Claude Code   Return queues. A queued message reaches Claude at its next step (after the tool calls that run), in
//                  the same turn; when the turn ends first, it goes out as the next message. ⌃Return sends what is
//                  queued now (the turn stops, they go next). Esc stops the turn and what is queued goes at once.
//                  ↑ on the box's first line takes every queued message back into the box (one per line, before what
//                  is typed). Source: code.claude.com/docs/en/interactive-mode ("Queue messages while Claude works").
//    Codex         Return steers: the message goes into the running turn now. Tab queues it for after the turn.
//                  Esc stops the turn, and what was queued (and steers Codex hadn't read yet) comes back into the box,
//                  not sent. ⌥↑ takes the last queued message back. Source: codex-rs/tui chatwidget input_queue.rs /
//                  input_restore.rs ("restore them into the composer … rather than auto-submitting").
//    OpenCode      Return steers; ⌃X then Return queues for later; ⌃U takes the last queued prompt back; Esc stops.
//                  Source: opencode.ai/docs/tui, docs/cli/keybinds (`prompt.queue` <leader>return, `queued_prompt.undo`).
//    Antigravity   The CLI's own "Queued Messages" setting (`queuedMessages` in its settings.json): "Queue" (default)
//                  holds a message until the turn ends, "Send Immediately" joins the turn after the current step;
//                  ⌥M sends the other way. ↑ takes the queued messages back. Esc stops; queued ones then run at once.
//                  Source: Antigravity CLI CHANGELOG (1.5.x).
//    Copilot       Return steers; ⌃Return (or ⌃Q) queues for after the task. Esc twice stops; queued prompts run next.
//                  Source: docs.github.com copilot-cli steer-agents, cancel-and-roll-back.
//
//  An agent that can't take a message into a running turn (its protocol has no way) gets it after the turn instead,
//  and the pane says so on the queued row.
//

import AppKit
import Foundation
import SwiftUI
import AereAgentKit

/// When a message written during a turn reaches the agent.
enum AgentPaneQueueDelivery: Equatable {
    /// Into the turn that runs (steering): the agent reads it at its next step.
    case intoTurn
    /// After the turn ends, as the next message.
    case afterTurn
}

/// A key the box reacts to while the agent works.
enum AgentPaneQueueKey: Equatable {
    case returnKey            // Return
    case controlReturn        // ⌃Return
    case tab                  // Tab
    case leader               // ⌃X (OpenCode's leader key): the next Return is `leaderReturn`
    case leaderReturn         // ⌃X, then Return
    case controlQ             // ⌃Q
    case optionM              // ⌥M
    case upOnFirstLine        // ↑ with the caret on the box's first line
    case optionUp             // ⌥↑
    case controlU             // ⌃U
}

/// One harness's rules for writing while it works (see the file header).
struct AgentPaneQueueStyle: Equatable {
    /// What Return does while the agent works.
    var returnDelivers: AgentPaneQueueDelivery
    /// The harness's other send key(s): they deliver the other way.
    var otherWayKeys: [AgentPaneQueueKey]
    /// The key that sends every queued message now (the turn stops, they go next). Claude Code's ⌃Return.
    var sendNowKey: AgentPaneQueueKey?
    /// The key that takes queued messages back into the box, and whether it takes all of them or only the last.
    var takeBackKey: AgentPaneQueueKey
    var takeBackTakesAll: Bool
    /// After Esc / Stop: queued messages go at once (true), or come back into the box unsent (false, Codex).
    var sendsQueuedAfterStop: Bool
    /// Esc must be pressed twice (within half a second) to stop, as in that harness's terminal.
    var escapeTwiceToStop: Bool
    /// Messages still queued when a turn ends go together as one message (Claude Code, Antigravity), or one per turn
    /// (Codex, OpenCode, Copilot).
    var sendsQueuedTogether: Bool
    /// (Claude Code) A message for the turn waits in Aere until the agent is between steps (a tool runs), as Claude Code
    /// holds it in its own queue until then; until it is handed over it can still be taken back.
    var waitsForAStep: Bool
    /// How the pane names the two ways on the queued rows and in the hint.
    var intoTurnWord: String
    var afterTurnWord: String

    static func of(_ kind: AgentPaneAgentKind, antigravitySendsImmediately: Bool = AgentPaneQueueSettings.antigravitySendsImmediately()) -> AgentPaneQueueStyle {
        switch kind {
        case .claude:
            return AgentPaneQueueStyle(returnDelivers: .intoTurn, otherWayKeys: [], sendNowKey: .controlReturn,
                                       takeBackKey: .upOnFirstLine, takeBackTakesAll: true, sendsQueuedAfterStop: true,
                                       escapeTwiceToStop: false, sendsQueuedTogether: true, waitsForAStep: true,
                                       intoTurnWord: "Queued", afterTurnWord: "Queued")
        case .codex:
            return AgentPaneQueueStyle(returnDelivers: .intoTurn, otherWayKeys: [.tab], sendNowKey: nil,
                                       takeBackKey: .optionUp, takeBackTakesAll: false, sendsQueuedAfterStop: false,
                                       escapeTwiceToStop: false, sendsQueuedTogether: false, waitsForAStep: false,
                                       intoTurnWord: "Steering", afterTurnWord: "Queued")
        case .opencode:
            return AgentPaneQueueStyle(returnDelivers: .intoTurn, otherWayKeys: [.leaderReturn], sendNowKey: nil,
                                       takeBackKey: .controlU, takeBackTakesAll: false, sendsQueuedAfterStop: true,
                                       escapeTwiceToStop: false, sendsQueuedTogether: false, waitsForAStep: false,
                                       intoTurnWord: "Steering", afterTurnWord: "Queued")
        case .antigravity:
            return AgentPaneQueueStyle(returnDelivers: antigravitySendsImmediately ? .intoTurn : .afterTurn,
                                       otherWayKeys: [.optionM], sendNowKey: nil,
                                       takeBackKey: .upOnFirstLine, takeBackTakesAll: true, sendsQueuedAfterStop: true,
                                       escapeTwiceToStop: false, sendsQueuedTogether: true, waitsForAStep: false,
                                       intoTurnWord: "Sending now", afterTurnWord: "Queued")
        case .copilot:
            return AgentPaneQueueStyle(returnDelivers: .intoTurn, otherWayKeys: [.controlReturn, .controlQ], sendNowKey: nil,
                                       takeBackKey: .upOnFirstLine, takeBackTakesAll: true, sendsQueuedAfterStop: true,
                                       escapeTwiceToStop: true, sendsQueuedTogether: false, waitsForAStep: false,
                                       intoTurnWord: "Steering", afterTurnWord: "Queued")
        }
    }

    /// The way `key` sends while the agent works (nil: the key doesn't send).
    func delivery(for key: AgentPaneQueueKey) -> AgentPaneQueueDelivery? {
        if key == .returnKey { return returnDelivers }
        if otherWayKeys.contains(key) { return returnDelivers == .intoTurn ? .afterTurn : .intoTurn }
        return nil
    }

    /// (Play-test) The keys beyond Return, for the box's placeholder while the agent works (the bar's hint had no
    /// room beside the four chips and was cut off): "tab queues", "⌃return sends now", "esc esc stops".
    var keysHint: String {
        var parts: [String] = []
        if let other = otherWayKeys.first {
            parts.append("\(Self.symbol(other)) \(returnDelivers == .intoTurn ? "queues" : "sends now")")
        }
        if sendNowKey != nil { parts.append("⌃return sends now") }
        if escapeTwiceToStop { parts.append("esc esc stops") }
        return parts.joined(separator: " · ")
    }

    static func symbol(_ key: AgentPaneQueueKey) -> String {
        switch key {
        case .returnKey: "return"
        case .controlReturn: "⌃return"
        case .tab: "tab"
        case .leader: "⌃X"
        case .leaderReturn: "⌃X return"
        case .controlQ: "⌃Q"
        case .optionM: "⌥M"
        case .upOnFirstLine: "↑"
        case .optionUp: "⌥↑"
        case .controlU: "⌃U"
        }
    }
}

/// Reads harness settings that change how queueing works (read-only; Aere never writes them).
enum AgentPaneQueueSettings {
    /// (Tests) Replaces the file read.
    nonisolated(unsafe) static var antigravityOverride: Bool?

    /// Antigravity CLI's own "Queued Messages" setting: `"queuedMessages": "send-immediately"` in
    /// ~/.gemini/antigravity-cli/settings.json. The default ("queue") holds messages until the turn ends.
    static func antigravitySendsImmediately(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        if let antigravityOverride { return antigravityOverride }
        let file = home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count < 1_000_000,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (object["queuedMessages"] as? String)?.lowercased() == "send-immediately"
    }
}

/// A message the person wrote while the agent worked, not yet read by the agent.
struct AgentPaneQueuedMessage: Equatable, Identifiable {
    enum State: Equatable {
        /// Aere holds it: it can still be taken back, edited or removed.
        case held
        /// (Review) On its way to the agent: the steer hasn't been answered yet. Never sent again, nor read, until it is.
        case steering
        /// Handed to the agent for this turn (steered); it hasn't read it yet. It can't be taken back any more.
        case handedOver
    }

    let id: Int
    var text: String
    var files: [AgentPaneAttachment]
    /// What went with it from the pane (a picked selection) and its chip names.
    var context: [AgentChatContent] = []
    var contextNames: String?
    var delivery: AgentPaneQueueDelivery
    var state: State = .held
    /// (Nightly SEC-G3) What the person typed, when pasted text joined it (`AgentPaneEntry.typed`).
    var typed: String?
    /// Written on another device: it never goes into this Mac's box by itself.
    var isFromAfar = false
    /// The `ask_person` question it is the answer to.
    var answers: AgentChatQuestion?
    /// Optional reference to an earlier message in the same chat (`a6` Option A).
    var replyTo: AgentMessageReply?
}

/// The person's queue in one chat: pure state, kept by `AgentPaneChat` (unit tested on its own).
struct AgentPaneMessageQueue: Equatable {
    private(set) var items: [AgentPaneQueuedMessage] = []
    private var nextID = 1
    static let maxItems = 20

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }
    var held: [AgentPaneQueuedMessage] { items.filter { $0.state == .held } }
    var handedOver: [AgentPaneQueuedMessage] { items.filter { $0.state == .handedOver } }
    var steering: [AgentPaneQueuedMessage] { items.filter { $0.state == .steering } }
    func contains(_ id: Int) -> Bool { items.contains { $0.id == id } }

    /// On its way to the agent (a steer was asked for; no answer yet).
    mutating func markSteering(_ ids: [Int]) {
        for index in items.indices where ids.contains(items[index].id) { items[index].state = .steering }
    }

    /// The held messages that go as the next message (in order); what is on its way or handed over stays.
    mutating func takeHeldForSending() -> [AgentPaneQueuedMessage] {
        let taken = held
        items.removeAll { $0.state == .held }
        return taken
    }

    /// The messages take back would take (every held one, or the last), without taking them.
    func peekTakeBack(all: Bool) -> [AgentPaneQueuedMessage] {
        all ? held : (items.last { $0.state == .held }).map { [$0] } ?? []
    }

    /// Moves a held message to the front (its row's Send now, for harnesses that send one per turn).
    mutating func moveToFront(_ id: Int) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.state == .held }) else { return }
        items.insert(items.remove(at: index), at: 0)
    }

    /// Adds a message; nil when the queue is full.
    @discardableResult
    mutating func add(_ text: String, files: [AgentPaneAttachment], context: [AgentChatContent] = [], contextNames: String? = nil,
                      delivery: AgentPaneQueueDelivery, typed: String? = nil, isFromAfar: Bool = false, answers: AgentChatQuestion? = nil,
                      replyTo: AgentMessageReply? = nil) -> AgentPaneQueuedMessage? {
        guard items.count < Self.maxItems else { return nil }
        var item = AgentPaneQueuedMessage(id: nextID, text: text, files: files, context: context, contextNames: contextNames,
                                          delivery: delivery)
        item.typed = typed
        item.isFromAfar = isFromAfar
        item.answers = answers
        item.replyTo = replyTo
        nextID += 1
        items.append(item)
        return item
    }

    mutating func markHandedOver(_ ids: [Int]) {
        for index in items.indices where ids.contains(items[index].id) { items[index].state = .handedOver }
    }

    /// Back to held (the agent refused the steer, or no turn ran any more).
    mutating func markHeld(_ ids: [Int]) {
        for index in items.indices where ids.contains(items[index].id) { items[index].state = .held }
    }

    /// Removes and returns everything (oldest first).
    mutating func takeAll(where isWanted: (AgentPaneQueuedMessage) -> Bool = { _ in true }) -> [AgentPaneQueuedMessage] {
        defer { items.removeAll(where: isWanted) }
        return items.filter(isWanted)
    }

    /// Removes and returns the held messages that go after the turn (or every held one, `all`).
    mutating func takeHeld(all: Bool) -> [AgentPaneQueuedMessage] {
        let taken = items.filter { $0.state == .held && (all || $0.delivery == .afterTurn) }
        let ids = Set(taken.map(\.id))
        items.removeAll { ids.contains($0.id) }
        return taken
    }

    /// The held messages waiting to go into the running turn.
    var heldForTheTurn: [AgentPaneQueuedMessage] { items.filter { $0.state == .held && $0.delivery == .intoTurn } }

    /// Take back: every held message (`all`), or the last one. Handed-over messages stay (the agent has them).
    mutating func takeBack(all: Bool) -> [AgentPaneQueuedMessage] {
        if all { return takeHeld(all: true) }
        guard let last = items.lastIndex(where: { $0.state == .held }) else { return [] }
        return [items.remove(at: last)]
    }

    mutating func setDelivery(_ delivery: AgentPaneQueueDelivery, for ids: [Int]) {
        for index in items.indices where ids.contains(items[index].id) { items[index].delivery = delivery }
    }

    mutating func removeHandedOver(_ ids: [Int]) {
        items.removeAll { ids.contains($0.id) && $0.state == .handedOver }
    }

    /// Puts a message back at the front (it couldn't go after all).
    mutating func putFront(_ message: AgentPaneQueuedMessage) {
        items.removeAll { $0.id == message.id }
        items.insert(message, at: 0)
    }

    @discardableResult
    mutating func remove(_ id: Int) -> AgentPaneQueuedMessage? {
        guard let index = items.firstIndex(where: { $0.id == id && $0.state == .held }) else { return nil }
        return items.remove(at: index)
    }

    /// Selects the next batch to deliver from `all`: quoted replies always go standalone so quotes are never dropped
    /// or misattributed across a merged batch.
    static func nextBatch(from all: [AgentPaneQueuedMessage], sendsTogether: Bool, isResting: Bool) -> [AgentPaneQueuedMessage] {
        guard let first = all.first else { return [] }
        guard sendsTogether, first.replyTo == nil else { return [first] }
        let unquoted = all.prefix { $0.replyTo == nil }
        return Array(isResting ? unquoted.prefix { $0.isFromAfar == first.isFromAfar } : unquoted)
    }

    /// The text taken-back messages put in the box: one per line, before what is typed there (`typedLast`), or after
    /// what already waits to go back (`typedLast` false: `typed` is that earlier text).
    static func draft(_ taken: [AgentPaneQueuedMessage], before typed: String, typedLast: Bool = true) -> String {
        let mine = taken.map(\.text)
        let lines = typed.isEmpty ? mine : (typedLast ? mine + [typed] : [typed] + mine)
        return lines.joined(separator: "\n")
    }
}

// MARK: - The queued rows above the box

/// The messages waiting for the agent, above the box, in grey (as Claude Code lists queued entries in grey until Claude
/// starts on them). A held row has Send now, Edit (back into the box) and ×; a row the agent already has says so.
final class AgentPaneQueueView: FlippedDrawnView {
    struct Row: Equatable {
        var id: Int
        var tag: String
        var text: String
        var files: Int
        var held: Bool
        /// False when the message has host-only context/files or was truncated and cannot be taken back into this box.
        var canEdit = true
    }

    private final class QueuedMessageRowView: NSView {
        let badge = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12), swatch: .inkSecondary, selectable: false)
        let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13, weight: .medium), selectable: false)
        let sendNow = AgentPaneLinkButton(frame: .zero)
        let edit = AgentPaneLinkButton(frame: .zero)
        let remove = AgentPaneLinkButton(frame: .zero)
        var row: Row
        var style = AgentPaneStyle.side {
            didSet {
                guard style.scale != oldValue.scale else { return }
                badge.font = AereTheme.nsBodyFont(size: style.sized(12))
                text.font = AereTheme.nsBodyFont(size: style.sized(13), weight: .medium)
                [sendNow, edit, remove].forEach { $0.textSize = style.sized(12.5) }
                needsLayout = true
            }
        }

        init(row: Row, index: Int) {
            self.row = row
            super.init(frame: .zero)
            for field in [badge, text] {
                field.maximumNumberOfLines = 1
                field.lineBreakMode = .byTruncatingTail
                field.cell?.truncatesLastVisibleLine = true
                addSubview(field)
            }
            sendNow.title = "Send now"
            edit.title = "Edit"
            remove.title = "×"
            [sendNow, edit, remove].forEach { $0.textSize = 12.5 }
            ScribbleLabels.identify(sendNow, "aere.agentPane.queue.\(index).sendNow", label: "Send this queued message now")
            ScribbleLabels.identify(edit, "aere.agentPane.queue.\(index).edit", label: "Put this queued message back in the box")
            ScribbleLabels.identify(remove, "aere.agentPane.queue.\(index).remove", label: "Remove this queued message")
            ScribbleLabels.identify(text, "aere.agentPane.queue.\(index).text", label: "Queued message")
            [sendNow, edit, remove].forEach(addSubview)
            apply(row)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override var isFlipped: Bool { true }

        func apply(_ row: Row) {
            self.row = row
            badge.stringValue = row.tag
            let files = row.files == 0 ? "" : (row.files == 1 ? "  · 1 file" : "  · \(row.files) files")
            text.stringValue = AgentAttentionCaption.singleLine(row.text, limit: 300) + files
            text.setAccessibilityValue(row.text)
            [sendNow, edit, remove].forEach { $0.isHidden = !row.held }
            if row.held { edit.isHidden = !row.canEdit }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let tagWidth = ceil((badge.stringValue as NSString).size(withAttributes: [.font: badge.font as Any]).width) + 6
            badge.frame = NSRect(x: 0, y: style.room(6), width: tagWidth, height: style.room(16))
            var right = bounds.width
            if row.held {
                let visible: [AgentPaneLinkButton] = row.canEdit ? [remove, edit, sendNow] : [remove, sendNow]
                for button in visible {
                    let w = button.textWidth + 4
                    right -= w
                    button.frame = NSRect(x: right, y: style.room(4), width: w, height: style.room(20))
                    right -= 8
                }
            }
            text.frame = NSRect(x: tagWidth + 4, y: style.room(5), width: max(0, right - tagWidth - 8), height: style.room(18))
        }
    }

    private var rowViews: [QueuedMessageRowView] = []
    private(set) var rows: [Row] = []
    var onSendNow: ((Int) -> Void)?
    var onEdit: ((Int) -> Void)?
    var onRemove: ((Int) -> Void)?
    /// How the chat is drawn.
    var style = AgentPaneStyle.side {
        didSet {
            guard style.scale != oldValue.scale else { return }
            rowViews.forEach { $0.style = style }
            needsLayout = true
        }
    }
    private var rowHeight: CGFloat { style.room(28) }
    private static let pad: CGFloat = 14

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.queue", label: "Queued messages")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ rows: [Row]) {
        guard rows != self.rows else { return }
        self.rows = rows
        if rowViews.count != rows.count {
            rowViews.forEach { $0.removeFromSuperview() }
            rowViews = rows.enumerated().map { index, row in
                let view = QueuedMessageRowView(row: row, index: index)
                view.style = style
                view.sendNow.target = self
                view.sendNow.action = #selector(sendNowPressed(_:))
                view.edit.target = self
                view.edit.action = #selector(editPressed(_:))
                view.remove.target = self
                view.remove.action = #selector(removePressed(_:))
                addSubview(view)
                return view
            }
        } else {
            for (view, row) in zip(rowViews, rows) { view.apply(row) }
        }
        isHidden = rows.isEmpty
        needsLayout = true
        superview?.needsLayout = true
    }

    private func id(of sender: NSView) -> Int? {
        rowViews.first { sender.isDescendant(of: $0) }?.row.id
    }

    @objc private func sendNowPressed(_ sender: NSButton) { if let id = id(of: sender) { onSendNow?(id) } }
    @objc private func editPressed(_ sender: NSButton) { if let id = id(of: sender) { onEdit?(id) } }
    @objc private func removePressed(_ sender: NSButton) { if let id = id(of: sender) { onRemove?(id) } }

    func height(forWidth width: CGFloat) -> CGFloat {
        rows.isEmpty ? 0 : CGFloat(rows.count) * rowHeight + 10
    }

    override func layout() {
        super.layout()
        for (index, view) in rowViews.enumerated() {
            view.frame = NSRect(x: Self.pad, y: 5 + CGFloat(index) * rowHeight, width: max(0, bounds.width - 2 * Self.pad), height: rowHeight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        AgentPaneStyle.drawField(ctx, bounds, radius: 12, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    /// The rows for a chat's queue, in its harness's words.
    static func rows(for queue: AgentPaneMessageQueue, style: AgentPaneQueueStyle, canSteer: Bool, agentName: String) -> [Row] {
        queue.items.map { item in
            let tag: String
            switch item.state {
            case .handedOver, .steering:
                tag = "Sent · \(agentName) reads it next"
            case .held:
                tag = item.delivery == .intoTurn && canSteer ? style.intoTurnWord : (item.delivery == .intoTurn ? "After this turn" : style.afterTurnWord)
            }
            return Row(id: item.id, tag: tag, text: item.text, files: item.files.count, held: item.state == .held)
        }
    }
}
