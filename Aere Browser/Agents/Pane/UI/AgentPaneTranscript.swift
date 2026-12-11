//
//  AgentPaneTranscript.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui) The chat's transcript (`aere.agentPane.transcript`): the person's messages, the agent's text
//  as it streams, its thinking and tool calls condensed into one line per run ("Used 4 tools · thought 6 s",
//  `aere.agentPane.activity.<n>`, expandable to every tool's title, input and output), Aere's notices, and the plan as a
//  checklist (`aere.agentPane.plan`).
//
//  Rows are AppKit views stacked in a flipped document view. A flush from the chat updates only the rows that changed
//  and moves the ones below them (no full rebuild per chunk); the view follows the bottom while it is scrolled there.
//

import AereAgentKit
import AppKit
import Foundation

/// One transcript row.
class AgentPaneRowView: FlippedView {
    var entry: AgentPaneEntry
    var onHeightChange: (() -> Void)?

    init(entry: AgentPaneEntry) {
        self.entry = entry
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ entry: AgentPaneEntry) { self.entry = entry }
    func height(forWidth width: CGFloat) -> CGFloat { 0 }

    static func label(_ text: String, font: NSFont, swatch: AereTheme.Swatch = .ink, selectable: Bool = true) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        field.textColor = swatch.nsColor
        field.isSelectable = selectable
        field.drawsBackground = false
        field.lineBreakMode = .byWordWrapping
        field.refusesFirstResponder = !selectable
        return field
    }

    static func textHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
        guard !field.stringValue.isEmpty, width > 4 else { return 0 }
        let size = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 100_000)) ?? .zero
        return ceil(size.height)
    }
}

/// The person's message: a small card in paper, the context line under it.
final class AgentPaneUserRow: AgentPaneRowView {
    private let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13))
    private let context = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 10.5), swatch: .inkSecondary, selectable: false)
    private var cardRect: NSRect = .zero

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        [text, context].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    private func apply() {
        guard case .user(let message, let names) = entry.kind else { return }
        text.stringValue = message
        context.stringValue = names.map { "with \($0)" } ?? ""
        context.isHidden = names == nil
        ScribbleLabels.identify(self, "aere.agentPane.message.\(entry.id)", label: message)
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - 28 - AereTheme.shadowOffset
        var h = 10 + Self.textHeight(text, width: inner) + 10 + AereTheme.shadowOffset
        if !context.isHidden { h += 4 + Self.textHeight(context, width: inner) }
        return h
    }

    override func layout() {
        super.layout()
        let off = AereTheme.shadowOffset
        let inner = bounds.width - 28 - off
        let th = Self.textHeight(text, width: inner)
        cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: 10 + th + 10)
        text.frame = NSRect(x: 14, y: 10, width: inner, height: th)
        if !context.isHidden {
            context.frame = NSRect(x: 4, y: cardRect.maxY + off + 2, width: inner, height: Self.textHeight(context, width: inner))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: cardRect, seed: AereTheme.seed(for: "pane.user.\(entry.id)"), dark: dark,
                                     face: .paper, anchored: true)
    }
}

/// The agent's answer text, plain on the card.
final class AgentPaneAgentRow: AgentPaneRowView {
    let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13))

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        addSubview(text)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    private func apply() {
        guard case .agent(let value) = entry.kind else { return }
        if text.stringValue != value { text.stringValue = value }
        ScribbleLabels.identify(self, "aere.agentPane.reply.\(entry.id)", label: "Answer")
        setAccessibilityValue(value)
    }

    override func height(forWidth width: CGFloat) -> CGFloat { Self.textHeight(text, width: width - 4) + 2 }

    override func layout() {
        super.layout()
        text.frame = NSRect(x: 2, y: 0, width: bounds.width - 4, height: bounds.height)
    }
}

/// A line from Aere ("Stopped.").
final class AgentPaneNoticeRow: AgentPaneRowView {
    private let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary)

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        addSubview(text)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    private func apply() {
        guard case .notice(let value, let problem) = entry.kind else { return }
        text.stringValue = value
        text.textColor = (problem ? AereTheme.Swatch.accent : AereTheme.Swatch.inkSecondary).nsColor
        ScribbleLabels.identify(self, "aere.agentPane.notice.\(entry.id)", label: value)
        setAccessibilityValue(value)
    }

    override func height(forWidth width: CGFloat) -> CGFloat { Self.textHeight(text, width: width - 4) }

    override func layout() {
        super.layout()
        text.frame = NSRect(x: 2, y: 0, width: bounds.width - 4, height: bounds.height)
    }
}

/// Thinking and tools, one line ("› Used 4 tools · thought 6 s"); a click opens one line per tool and the thought.
final class AgentPaneActivityRow: AgentPaneRowView {
    let toggle = ScribbleNSButton(frame: .zero)
    private let details = AgentPaneRowView.label("", font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                                                 swatch: .inkSecondary)
    private(set) var isExpanded = false
    /// Output and input are cut to this many characters per tool in the expanded view.
    static let maxPartLength = 600

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        toggle.style = .secondary
        toggle.isBordered = false
        toggle.target = self
        toggle.action = #selector(toggled)
        toggle.refusesFirstResponder = true
        toggle.seed = AereTheme.seed(for: "pane.activity.\(entry.id)")
        ScribbleLabels.identify(toggle, "aere.agentPane.activity.\(entry.id)", label: "Activity")
        details.isHidden = true
        ScribbleLabels.identify(details, "aere.agentPane.activityDetails.\(entry.id)", label: "Tool calls")
        [toggle, details].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    var activity: AgentPaneActivity? {
        if case .activity(let value) = entry.kind { return value }
        return nil
    }

    private func apply() {
        guard let activity else { return }
        let title = (isExpanded ? "⌄ " : "› ") + activity.summary
        if toggle.title != title { toggle.title = title }
        toggle.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        details.isHidden = !isExpanded
        if isExpanded { details.stringValue = Self.describe(activity) }
    }

    static func describe(_ activity: AgentPaneActivity) -> String {
        var lines: [String] = []
        if activity.droppedTools > 0 {
            lines.append("… \(activity.droppedTools) earlier tool call\(activity.droppedTools == 1 ? "" : "s") not shown")
        }
        if !activity.thought.isEmpty {
            lines.append("thought  " + AgentAttentionCaption.singleLine(activity.thought, limit: maxPartLength))
        }
        for call in activity.tools {
            let mark: String
            switch call.status {
            case .pending: mark = "○"
            case .inProgress: mark = "▸"
            case .completed: mark = "✓"
            case .failed: mark = "✗"
            }
            let kind = call.kind.isEmpty ? "tool" : call.kind
            lines.append("\(mark) \(kind)  \(AgentAttentionCaption.singleLine(call.title, limit: 160))")
            if let detail = call.detail, !detail.isEmpty {
                lines.append("    in:  " + AgentAttentionCaption.singleLine(detail, limit: maxPartLength))
            }
            if let output = call.output, !output.isEmpty {
                lines.append("    out: " + AgentAttentionCaption.singleLine(output, limit: maxPartLength))
            }
        }
        return lines.joined(separator: "\n")
    }

    @objc private func toggled() {
        isExpanded.toggle()
        apply()
        onHeightChange?()
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        var h: CGFloat = 24
        if isExpanded { h += 4 + Self.textHeight(details, width: width - 16) + 4 }
        return h
    }

    override func layout() {
        super.layout()
        let size = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: 0, y: 0, width: min(bounds.width, size.width + 4), height: 24)
        if isExpanded {
            details.frame = NSRect(x: 12, y: 28, width: bounds.width - 16, height: Self.textHeight(details, width: bounds.width - 16))
        }
    }
}

/// The scrolling transcript.
final class AgentPaneTranscriptView: NSScrollView {
    private let document = FlippedView()
    private(set) var rows: [AgentPaneRowView] = []
    private var heights: [CGFloat] = []
    private var laidOutWidth: CGFloat = 0
    /// Row relayouts (tests: a streamed chunk relays out one row, not all).
    private(set) var measuredRows = 0
    static let rowGap: CGFloat = 10
    static let inset: CGFloat = 14

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        horizontalScrollElasticity = .none
        documentView = document
        ScribbleLabels.identify(self, "aere.agentPane.transcript", label: "Conversation")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var isAtBottom: Bool {
        let visible = contentView.documentVisibleRect
        return visible.maxY >= document.frame.height - 24
    }

    /// Replaces every row (a different chat).
    func reload(_ entries: [AgentPaneEntry]) {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        heights = []
        apply(entries, changed: IndexSet(integersIn: 0..<entries.count))
    }

    /// Updates the rows at `changed` (appending new ones) and moves the rest.
    func apply(_ entries: [AgentPaneEntry], changed: IndexSet) {
        let follow = isAtBottom || rows.isEmpty
        let width = rowWidth
        for index in changed.sorted() where index < entries.count {
            let entry = entries[index]
            if index < rows.count, Self.sameKind(rows[index].entry.kind, entry.kind) {
                rows[index].update(entry)
            } else if index < rows.count {
                rows[index].removeFromSuperview()
                rows[index] = makeRow(entry)
            } else {
                while rows.count < index { rows.append(makeRow(entries[rows.count])); heights.append(0) }
                rows.append(makeRow(entry))
                heights.append(0)
            }
            heights[index] = rows[index].height(forWidth: width)
            measuredRows += 1
        }
        place()
        if follow { scrollToBottom() }
    }

    private static func sameKind(_ a: AgentPaneEntry.Kind, _ b: AgentPaneEntry.Kind) -> Bool {
        switch (a, b) {
        case (.user, .user), (.agent, .agent), (.activity, .activity), (.notice, .notice): return true
        default: return false
        }
    }

    private func makeRow(_ entry: AgentPaneEntry) -> AgentPaneRowView {
        let row: AgentPaneRowView
        switch entry.kind {
        case .user: row = AgentPaneUserRow(entry: entry)
        case .agent: row = AgentPaneAgentRow(entry: entry)
        case .activity: row = AgentPaneActivityRow(entry: entry)
        case .notice: row = AgentPaneNoticeRow(entry: entry)
        }
        row.onHeightChange = { [weak self, weak row] in
            guard let self, let row, let index = self.rows.firstIndex(where: { $0 === row }) else { return }
            self.heights[index] = row.height(forWidth: self.rowWidth)
            self.place()
        }
        document.addSubview(row)
        return row
    }

    private var rowWidth: CGFloat { max(60, contentSize.width - 2 * Self.inset) }

    private func place() {
        let width = rowWidth
        var y: CGFloat = Self.inset
        for (index, row) in rows.enumerated() {
            let frame = NSRect(x: Self.inset, y: y, width: width, height: heights[index])
            if row.frame != frame { row.frame = frame }
            y += heights[index] + Self.rowGap
        }
        let height = max(contentSize.height, y + Self.inset - Self.rowGap)
        let size = NSSize(width: contentSize.width, height: height)
        if document.frame.size != size { document.frame = NSRect(origin: .zero, size: size) }
    }

    func scrollToBottom() {
        let y = max(0, document.frame.height - contentSize.height)
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }

    override func layout() {
        super.layout()
        let width = rowWidth
        guard abs(width - laidOutWidth) > 0.5 else { return }
        laidOutWidth = width
        let follow = isAtBottom
        heights = rows.map { $0.height(forWidth: width) }
        place()
        if follow { scrollToBottom() }
    }

    /// The activity row of entry `id` (tests).
    func activityRow(_ id: Int) -> AgentPaneActivityRow? {
        rows.first { $0.entry.id == id } as? AgentPaneActivityRow
    }
}

/// The plan as a checklist ("Plan · 2 of 4"), shown while the agent has one.
final class AgentPanePlanView: FlippedDrawnView {
    private let header = AgentPaneRowView.label("", font: AereTheme.nsTitleFont(size: 12, weight: .bold), selectable: false)
    private var lines: [NSTextField] = []
    private var entries: [AgentChatPlanEntry] = []
    private var cardRect: NSRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(header)
        ScribbleLabels.identify(self, "aere.agentPane.plan", label: "Plan")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ entries: [AgentChatPlanEntry]) {
        self.entries = entries
        lines.forEach { $0.removeFromSuperview() }
        lines = entries.prefix(12).map { entry in
            let mark: String
            switch entry.status {
            case .completed: mark = "☑"
            case .inProgress: mark = "▸"
            case .pending: mark = "☐"
            }
            let field = AgentPaneRowView.label("\(mark) \(AgentAttentionCaption.singleLine(entry.content, limit: 160))",
                                               font: AereTheme.nsBodyFont(size: 12),
                                               swatch: entry.status == .completed ? .inkSecondary : .ink, selectable: false)
            if entry.status == .inProgress { field.textColor = AereTheme.Swatch.accent.nsColor }
            addSubview(field)
            return field
        }
        let done = entries.filter { $0.status == .completed }.count
        header.stringValue = "Plan · \(done) of \(entries.count)"
        setAccessibilityValue("\(done)/\(entries.count)")
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !entries.isEmpty else { return 0 }
        let inner = width - 24 - AereTheme.shadowOffset
        return 10 + 16 + 4 + lines.reduce(0) { $0 + AgentPaneRowView.textHeight($1, width: inner) + 2 } + 10 + AereTheme.shadowOffset
    }

    override func layout() {
        super.layout()
        let off = AereTheme.shadowOffset
        cardRect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        let inner = bounds.width - 24 - off
        header.frame = NSRect(x: 12, y: 10, width: inner, height: 16)
        var y: CGFloat = 30
        for line in lines {
            let h = AgentPaneRowView.textHeight(line, width: inner)
            line.frame = NSRect(x: 12, y: y, width: inner, height: h)
            y += h + 2
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !entries.isEmpty else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: cardRect, seed: AereTheme.seed(for: "aere.agentPane.plan"), dark: dark,
                                     offset: 0, face: .paper, anchored: true)
    }
}
