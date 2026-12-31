//
//  AgentPanePermissionHistoryRow.swift
//  Aere Browser
//
//  (Beta 60, a8 Option A) Quiet ~22 pt Whisper Fold Line for resolved permission history entries in the chat
//  transcript (`Allowed once`, `Always allowed in this project`, `Denied`, `Taken back`). Consecutive resolved
//  approvals fold together under the first entry's row. Expanding reveals a compact audit detail box.
//  Active pending permission cards (`AgentPanePermissionCard`) are never touched here.
//

import AereAgentKit
import AppKit

final class AgentPanePermissionHistoryRow: AgentPaneRowView {
    let toggle = NSButton(title: "", target: nil, action: nil)
    private let details = FlippedDrawnView(frame: .zero)
    private var detailRows: [(badge: NSTextField, text: NSTextField, link: AgentPaneLinkButton?)] = []
    private var localExpanded: Bool?

    /// All consecutive resolved items represented by this row (1 for a standalone item, N for a folded run).
    var group: [PermissionHistory.Item] = [] {
        didSet {
            guard group != oldValue else { return }
            apply()
        }
    }

    /// True when this row is folded under an earlier row in the same consecutive run.
    var isFoldedIntoGroup = false {
        didSet {
            guard isFoldedIntoGroup != oldValue else { return }
            isHidden = isFoldedIntoGroup
            toggle.isHidden = isFoldedIntoGroup
            if isFoldedIntoGroup { details.isHidden = true }
            needsLayout = true
        }
    }

    /// Transcript memory for keeping expanded audit rows across rebuilds.
    weak var memory: AgentPaneExpansionMemory? {
        didSet { apply(); onHeightChange?() }
    }

    var onOpenThread: ((UUID) -> Void)?

    private var userExpanded: Bool? {
        get { memory?.openPermissionHistory.contains(entry.id) == true ? true : localExpanded }
        set {
            localExpanded = newValue
            if newValue == true { memory?.openPermissionHistory.insert(entry.id) }
            else { memory?.openPermissionHistory.remove(entry.id) }
        }
    }

    var isExpanded: Bool { userExpanded ?? false }
    static let lineHeight: CGFloat = 22
    private var headHeight: CGFloat { isFoldedIntoGroup ? 0 : style.room(Self.lineHeight) }

    /// Displayed items (falls back to this row's own item when laid out standalone in tests).
    var effectiveItems: [PermissionHistory.Item] {
        if !group.isEmpty { return group }
        return Self.item(for: entry).map { [$0] } ?? []
    }

    /// Decision badges in the expanded audit detail view (tests).
    var detailBadges: [NSTextField] { detailRows.map(\.badge) }

    /// Converts a resolved permission history entry into a `PermissionHistory.Item`, or nil for any other entry (including active pending prompts).
    static func item(for entry: AgentPaneEntry) -> PermissionHistory.Item? {
        switch entry.kind {
        case .card(let card):
            guard case .permission(let thread, let title, _, let tool, let kind, _, let answer?) = card.kind else { return nil }
            return PermissionHistory.item(id: entry.id, thread: thread, threadTitle: title, tool: tool, toolKind: kind, answer: answer)
        case .notice(let text, false):
            return PermissionHistory.item(fromNotice: text, id: entry.id)
        default:
            return nil
        }
    }

    static func isResolvedHistory(_ entry: AgentPaneEntry) -> Bool {
        item(for: entry) != nil
    }

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        toggle.isBordered = false
        toggle.alignment = .left
        toggle.target = self
        toggle.action = #selector(toggled)
        toggle.refusesFirstResponder = true
        ScribbleLabels.identify(toggle, "aere.permissionHistory.\(entry.id)", label: "Permission history")
        ScribbleLabels.identify(details, "aere.permissionHistory.\(entry.id).details", label: "Permission details")
        details.isHidden = true
        [toggle, details].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) {
        super.update(entry)
        apply()
    }

    override func restyle() {
        super.restyle()
        apply()
    }

    func setExpanded(_ expanded: Bool) {
        let was = isExpanded
        userExpanded = expanded
        guard expanded != was else { return }
        apply()
        onHeightChange?()
    }

    @objc func toggled() {
        unfolding(details) { setExpanded(!isExpanded) }
    }

    private func apply() {
        let items = effectiveItems
        guard !items.isEmpty else {
            toggle.isHidden = true
            details.isHidden = true
            return
        }
        toggle.isHidden = isFoldedIntoGroup
        let hasDenial = PermissionHistory.hasDenial(in: items)
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let color: NSColor = hasDenial
            ? AereTheme.Swatch.accent.resolved(dark: dark).withAlphaComponent(0.85)
            : AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        let summary = PermissionHistory.summaryLine(for: items)
        let chevron = isExpanded ? " \u{25BE}" : " \u{25B8}"
        let font = AereTheme.nsBodyFont(size: style.sized(11.5), weight: hasDenial ? .medium : .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        toggle.attributedTitle = NSAttributedString(string: summary + chevron, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ])
        toggle.setAccessibilityLabel(summary)
        toggle.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        ScribbleLabels.identify(self, "aere.permissionHistory.row.\(entry.id)", label: summary)
        setAccessibilityElement(false)
        rebuildDetailRows(items, dark: dark)
        details.isHidden = isFoldedIntoGroup || !isExpanded
        needsLayout = true
        needsDisplay = true
    }

    private func rebuildDetailRows(_ items: [PermissionHistory.Item], dark: Bool) {
        detailRows.forEach { $0.badge.removeFromSuperview(); $0.text.removeFromSuperview(); $0.link?.removeFromSuperview() }
        detailRows = []
        guard isExpanded else { return }
        let badgeFont = AereTheme.nsBodyFont(size: style.sized(11), weight: .semibold)
        let bodyFont = AereTheme.nsBodyFont(size: style.sized(11.5))
        for (index, item) in items.enumerated() {
            let swatch: AereTheme.Swatch = item.decision == .denied ? .accent : .inkSecondary
            let badge = AgentPaneRowView.label(item.answer, font: badgeFont, swatch: swatch, selectable: false)
            badge.maximumNumberOfLines = 0
            badge.lineBreakMode = .byWordWrapping
            let text = AgentPaneRowView.label(item.detailLine, font: bodyFont, swatch: .inkSecondary, selectable: true)
            text.maximumNumberOfLines = 0
            text.lineBreakMode = .byWordWrapping
            details.addSubview(badge)
            details.addSubview(text)
            var link: AgentPaneLinkButton?
            if let thread = item.thread {
                let button = AgentPaneLinkButton(frame: .zero)
                button.title = "View thread"
                button.textSize = style.sized(11)
                button.target = self
                button.action = #selector(viewThreadPressed(_:))
                button.tag = index
                ScribbleLabels.identify(button, "aere.permissionHistory.\(entry.id).view.\(index)", label: "View thread \(thread.uuidString)")
                details.addSubview(button)
                link = button
            }
            detailRows.append((badge, text, link))
        }
    }

    @objc private func viewThreadPressed(_ sender: NSButton) {
        let items = effectiveItems
        guard items.indices.contains(sender.tag), let thread = items[sender.tag].thread else { return }
        onOpenThread?(thread)
    }

    private struct DetailMetrics {
        let badgeWidth: CGFloat
        let badgeHeight: CGFloat
        let textWidth: CGFloat
        let textHeight: CGFloat
        let linkWidth: CGFloat
        let linkHeight: CGFloat
        let rowHeight: CGFloat
    }

    private func detailMetrics(for row: (badge: NSTextField, text: NSTextField, link: AgentPaneLinkButton?), width: CGFloat) -> DetailMetrics {
        let inner = max(40, width - 24)
        let badgeWidth = min(inner * 0.42, ceil(row.badge.attributedStringValue.size().width) + 6)
        let linkWidth = row.link.map { $0.textWidth + 4 } ?? 0
        let linkSpace = row.link == nil ? 0 : linkWidth + 10
        let textWidth = max(40, inner - badgeWidth - linkSpace - 10)
        let minHeight = style.room(16)
        let badgeHeight = max(minHeight, Self.textHeight(row.badge, width: badgeWidth))
        let textHeight = max(minHeight, Self.textHeight(row.text, width: textWidth))
        let linkHeight = row.link == nil ? 0 : minHeight
        let rowHeight = max(badgeHeight, textHeight, linkHeight)
        return DetailMetrics(badgeWidth: badgeWidth, badgeHeight: badgeHeight,
                             textWidth: textWidth, textHeight: textHeight,
                             linkWidth: linkWidth, linkHeight: linkHeight,
                             rowHeight: rowHeight)
    }

    private func detailsHeight(forWidth width: CGFloat) -> CGFloat {
        guard isExpanded, !detailRows.isEmpty else { return 0 }
        var h: CGFloat = 8
        for row in detailRows {
            h += detailMetrics(for: row, width: width).rowHeight + 6
        }
        return h + 2
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        guard !isFoldedIntoGroup else { return 0 }
        var h = headHeight
        if isExpanded { h += 4 + detailsHeight(forWidth: width) }
        return h
    }

    override func layout() {
        super.layout()
        guard !isFoldedIntoGroup else { return }
        let width = bounds.width
        let hh = headHeight
        toggle.frame = NSRect(x: 0, y: 1, width: width, height: max(0, hh - 2))
        guard isExpanded, !detailRows.isEmpty else { return }
        let dh = detailsHeight(forWidth: width)
        details.frame = NSRect(x: 0, y: hh + 4, width: width, height: dh)
        var y: CGFloat = 8
        for row in detailRows {
            let m = detailMetrics(for: row, width: width)
            row.badge.frame = NSRect(x: 12, y: y, width: m.badgeWidth, height: m.badgeHeight)
            row.text.frame = NSRect(x: 12 + m.badgeWidth + 8, y: y, width: m.textWidth, height: m.textHeight)
            if let link = row.link {
                link.frame = NSRect(x: width - 12 - m.linkWidth, y: y, width: m.linkWidth, height: m.linkHeight)
            }
            y += m.rowHeight + 6
        }
        details.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isFoldedIntoGroup, isExpanded, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        AgentPaneStyle.drawField(ctx, details.frame, radius: 10, dark: dark)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply()
    }
}
