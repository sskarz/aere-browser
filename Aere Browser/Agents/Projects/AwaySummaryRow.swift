//
//  AwaySummaryRow.swift
//  Aere Browser
//
//  (Beta 60, a7 Option B) Folded Away Catch-Up Pill: replaces the dense away-summary block with a compact centered
//  pill ("3 updates while away · 2 h ▾") that stays out of the way by default and expands smoothly on click into a
//  scannable bulleted breakdown of what each thread did while away.
//
//  Identifiers: the row `aere.card.<entry id>`, the pill `aere.card.<entry id>.pill`, bullet thread links
//  `aere.card.<entry id>.thread.<n>`, and "+N more" `aere.card.<entry id>.more`.
//

import AereAgentKit
import AppKit

final class AwaySummaryRow: AgentPaneRowView {
    /// What `onAction` gets for a thread's words: "thread.<its key>", and for "+5 more".
    static let threadAction = "thread."
    static let moreAction = "more"
    static let maxShownBullets = 8

    var onAction: ((AgentPaneCard, String) -> Void)?
    let pill = AwayCatchUpPillButton(frame: .zero)
    private let listView = FlippedDrawnView(frame: .zero)
    private var bulletViews: [AwayBulletRowView] = []
    private var moreButton: AgentPaneLinkButton?
    private var summary: AwaySummary?
    private var localExpanded = false

    weak var memory: AgentPaneExpansionMemory? {
        didSet { apply(); onHeightChange?() }
    }

    var isExpanded: Bool {
        get { memory?.openAway.contains(entry.id) == true || localExpanded }
        set {
            localExpanded = newValue
            if newValue { memory?.openAway.insert(entry.id) }
            else { memory?.openAway.remove(entry.id) }
        }
    }

    /// Concise text shown on the folded pill (tests & accessibility).
    var title: String { summary?.pillTitle ?? "" }
    /// Clickable links inside the expanded bullet breakdown (tests).
    var threadLinks: [NSButton] { bulletViews.map(\.button) }

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        pill.target = self
        pill.action = #selector(pillPressed)
        listView.isHidden = true
        [pill, listView].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) {
        let old = self.entry
        super.update(entry)
        if old != entry { apply() }
    }

    override func restyle() {
        super.restyle()
        pill.scale = style.scale
        apply()
    }

    func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        apply()
        onHeightChange?()
    }

    @objc private func pillPressed() {
        unfolding(listView) { setExpanded(!isExpanded) }
    }

    private func apply() {
        guard case .card(let card) = entry.kind, case .away(let summary) = card.kind else { return }
        self.summary = summary
        pill.scale = style.scale
        pill.configure(title: summary.pillTitle, needsAttention: summary.needsAttention, isExpanded: isExpanded)
        ScribbleLabels.identify(self, "aere.card.\(entry.id)", label: summary.pillTitle)
        ScribbleLabels.identify(pill, "aere.card.\(entry.id).pill", label: summary.pillTitle)
        pill.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        setAccessibilityElement(false)
        rebuildBullets(summary)
        listView.isHidden = !isExpanded
        needsLayout = true
        needsDisplay = true
    }

    private func rebuildBullets(_ summary: AwaySummary) {
        bulletViews.forEach { $0.removeFromSuperview() }
        bulletViews = []
        moreButton?.removeFromSuperview()
        moreButton = nil
        guard isExpanded else { return }
        let bullets = summary.bullets
        let shown = Array(bullets.prefix(Self.maxShownBullets))
        for (index, bullet) in shown.enumerated() {
            let row = AwayBulletRowView(bullet: bullet, scale: style.scale, identifier: "aere.card.\(entry.id).thread.\(index + 1)")
            row.onPress = { [weak self] in
                guard let self, case .card(let card) = self.entry.kind else { return }
                self.onAction?(card, Self.threadAction + bullet.thread.uuidString)
            }
            listView.addSubview(row)
            bulletViews.append(row)
        }
        let remaining = bullets.count - shown.count
        if remaining > 0 {
            let button = AgentPaneLinkButton(frame: .zero)
            button.title = "+\(remaining) more"
            button.textSize = style.sized(12)
            button.target = self
            button.action = #selector(morePressed)
            ScribbleLabels.identify(button, "aere.card.\(entry.id).more", label: "Show \(remaining) more thread\(remaining == 1 ? "" : "s")")
            listView.addSubview(button)
            moreButton = button
        }
    }

    @objc private func morePressed() {
        guard case .card(let card) = entry.kind else { return }
        onAction?(card, Self.moreAction)
    }

    private func listHeight(forWidth width: CGFloat) -> CGFloat {
        guard isExpanded, !bulletViews.isEmpty else { return 0 }
        let inner = max(60, min(width, 520) - 28)
        var h: CGFloat = 10
        for row in bulletViews { h += row.height(forWidth: inner) + 6 }
        if moreButton != nil { h += style.room(20) + 2 }
        return h + 6
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let pillH = pill.preferredHeight
        guard isExpanded else { return pillH }
        return pillH + 8 + listHeight(forWidth: width)
    }

    override func layout() {
        super.layout()
        let width = max(60, bounds.width)
        let pillSize = NSSize(width: min(width, pill.preferredWidth), height: pill.preferredHeight)
        pill.frame = NSRect(x: floor((width - pillSize.width) / 2), y: 0, width: pillSize.width, height: pillSize.height)
        guard isExpanded else { return }
        let cardW = min(width, 520)
        let cardX = floor((width - cardW) / 2)
        let lh = listHeight(forWidth: width)
        listView.frame = NSRect(x: cardX, y: pillSize.height + 8, width: cardW, height: lh)
        let inner = max(40, cardW - 28)
        var y: CGFloat = 10
        for row in bulletViews {
            let rh = row.height(forWidth: inner)
            row.frame = NSRect(x: 14, y: y, width: inner, height: rh)
            y += rh + 6
        }
        if let moreButton {
            let mw = moreButton.textWidth + 4
            moreButton.frame = NSRect(x: 24, y: y, width: mw, height: style.room(18))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isExpanded, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        AgentPaneStyle.drawField(ctx, listView.frame, radius: 12, dark: dark)
    }
}

/// Compact rounded pill for the folded away catch-up state.
final class AwayCatchUpPillButton: ScribbleDrawnButton {
    var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    private var pillText = ""
    private var needsAttention = false
    private var isExpanded = false
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var isFlipped: Bool { true }

    func configure(title: String, needsAttention: Bool, isExpanded: Bool) {
        self.pillText = title
        self.needsAttention = needsAttention
        self.isExpanded = isExpanded
        needsDisplay = true
    }

    private var pillFont: NSFont { AereTheme.nsBodyFont(size: 12 * scale, weight: .semibold) }
    var preferredHeight: CGFloat { (28 * scale).rounded() }
    var preferredWidth: CGFloat {
        let textW = ceil((pillText as NSString).size(withAttributes: [.font: pillFont]).width)
        let dotW: CGFloat = needsAttention ? 12 : 0
        return 14 + dotW + textW + 18 + 12
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let action, target != nil else { return false }
        return sendAction(action, to: target)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let radius = bounds.height / 2
        let path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor((isHovering || isExpanded ? AereTheme.Swatch.hover : AereTheme.Swatch.field).cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: isExpanded ? 0.55 : 0.35) ?? AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()

        var x: CGFloat = 14
        if needsAttention {
            let dot = CGRect(x: x, y: (bounds.height - 6) / 2, width: 6, height: 6)
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillEllipse(in: dot)
            x += 12
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: pillFont,
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ]
        let size = (pillText as NSString).size(withAttributes: attrs)
        let chevron = isExpanded ? "\u{25BE}" : "\u{25B8}"
        let chevAttrs: [NSAttributedString.Key: Any] = [
            .font: pillFont,
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ]
        let chevSize = (chevron as NSString).size(withAttributes: chevAttrs)
        let room = max(0, bounds.width - x - chevSize.width - 18)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        var drawAttrs = attrs
        drawAttrs[.paragraphStyle] = paragraph
        (pillText as NSString).draw(with: NSRect(x: x, y: (bounds.height - size.height) / 2, width: room, height: size.height),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: drawAttrs)
        (chevron as NSString).draw(at: NSPoint(x: bounds.width - 12 - chevSize.width, y: (bounds.height - chevSize.height) / 2), withAttributes: chevAttrs)
    }
}

/// Transparent overlay button that still responds reliably to VoiceOver presses.
private final class BulletButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let action, target != nil else { return false }
        return sendAction(action, to: target)
    }
}

/// One clickable bullet row in the expanded catch-up breakdown.
private final class AwayBulletRowView: FlippedDrawnView {
    let bullet: AwaySummary.Bullet
    let button = BulletButton(title: "", target: nil, action: nil)
    private let textLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), selectable: false)
    private let scale: CGFloat
    var onPress: (() -> Void)?
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    init(bullet: AwaySummary.Bullet, scale: CGFloat, identifier: String) {
        self.bullet = bullet
        self.scale = scale
        super.init(frame: .zero)
        let attr = NSMutableAttributedString()
        let boldFont = AereTheme.nsBodyFont(size: 12.5 * scale, weight: .semibold)
        let bodyFont = AereTheme.nsBodyFont(size: 12.5 * scale)
        let stateColor: NSColor = bullet.state == .waiting || bullet.state == .failed
            ? AereTheme.Swatch.accent.nsColor
            : AereTheme.Swatch.ink.nsColor
        attr.append(NSAttributedString(string: bullet.stateWord, attributes: [.font: boldFont, .foregroundColor: stateColor]))
        if !bullet.label.isEmpty {
            attr.append(NSAttributedString(string: " \u{00B7} \(bullet.label)", attributes: [.font: boldFont, .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor]))
        }
        let cleanDetail = AgentMessageReply.stripMarkdown(bullet.detail)
        attr.append(NSAttributedString(string: " \u{2014} \(cleanDetail)", attributes: [.font: bodyFont, .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor]))
        textLabel.attributedStringValue = attr
        textLabel.maximumNumberOfLines = 2
        textLabel.lineBreakMode = .byTruncatingTail
        button.isBordered = false
        button.isTransparent = true
        button.title = ""
        button.target = self
        button.action = #selector(pressed)
        button.refusesFirstResponder = true
        ScribbleLabels.identify(button, identifier, label: bullet.accessibilityLine)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        [textLabel, button].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed() { onPress?() }

    func height(forWidth width: CGFloat) -> CGFloat {
        max((18 * scale).rounded(), AgentPaneRowView.textHeight(textLabel, width: max(40, width - 16)))
    }

    override func layout() {
        super.layout()
        let th = height(forWidth: bounds.width)
        textLabel.frame = NSRect(x: 14, y: 0, width: max(40, bounds.width - 14), height: th)
        button.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isHovering {
            ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: -4, dy: -2), cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.hover.cgColor(dark: dark))
            ctx.fillPath()
        }
        let dotSwatch: AereTheme.Swatch = bullet.state == .waiting || bullet.state == .failed ? .accent : .inkSecondary
        let dot = CGRect(x: 2, y: 6, width: 5.5, height: 5.5)
        ctx.setFillColor(dotSwatch.cgColor(dark: dark))
        ctx.fillEllipse(in: dot)
    }
}
