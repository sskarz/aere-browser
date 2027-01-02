//
//  AgentPaneTranscript.swift
//  Aere Browser
//
//  (M18 Phase 5, pane-ui; redesigned "Notebook") The chat's transcript (`aere.agentPane.transcript`): the person's
//  messages as right-hand bubbles with their files, the agent's answers drawn as Markdown (headings, lists, code with
//  highlighting and Copy, tables, links), its tool calls as a hand-drawn trail of steps (`aere.agentPane.activity.<n>`,
//  each step expandable to its input, output and diffs), Aere's notices, the working mark while a turn runs
//  (`aere.agentPane.working`), and the plan as a checklist (`aere.agentPane.plan`).
//
//  Rows are AppKit views stacked in a flipped document view. A flush from the chat updates only the rows that changed
//  and moves the ones below them (no full rebuild per chunk); the view follows the bottom while it is scrolled there.
//  A chat that comes in makes only the rows round what is in view; the others wait (`AgentPaneWaitingRow`) until the reader
//  comes near them (`makeNear`, docs/features/long-chats.md).
//

import AereAgentKit
import AppKit
import Foundation
import Quartz

/// One transcript row.
class AgentPaneRowView: FlippedView {
    var entry: AgentPaneEntry
    var onHeightChange: (() -> Void)?
    /// (2026-12-22) How the chat is drawn; the transcript measures the row again after it sets it.
    var style = AgentPaneStyle.side {
        didSet {
            guard style != oldValue else { return }
            // (The transcript measures every row after this: none asks for it in between.)
            let told = onHeightChange
            onHeightChange = nil
            restyle()
            onHeightChange = told
        }
    }

    init(entry: AgentPaneEntry) {
        self.entry = entry
        super.init(frame: .zero)
    }

    /// Draws the row again in its new `style`.
    func restyle() {
        needsLayout = true
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ entry: AgentPaneEntry) { self.entry = entry }
    func height(forWidth width: CGFloat) -> CGFloat { 0 }
    /// Where in the row something is.
    var wordsRect: NSRect { bounds }

    /// Briefly pulses the `a9` ink-wash highlight (soft wash + 3pt left edge bar, ~1.9s) over this row after jumping from a reply tether (respects Reduce Motion).
    func pulseHighlight() {
        wantsLayer = true
        guard let layer else { return }
        layer.sublayers?.removeAll { $0.name == "aere.replyHighlightWash" || $0.name == "aere.replyHighlightEdge" }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let accent = AereTheme.Swatch.accent.resolved(dark: dark)

        let wash = CALayer()
        wash.name = "aere.replyHighlightWash"
        wash.backgroundColor = accent.withAlphaComponent(dark ? 0.12 : 0.085).cgColor
        wash.cornerRadius = 8
        wash.frame = bounds.insetBy(dx: -8, dy: -4)
        wash.opacity = 1
        layer.insertSublayer(wash, at: 0)

        let edge = CALayer()
        edge.name = "aere.replyHighlightEdge"
        edge.backgroundColor = accent.withAlphaComponent(dark ? 0.72 : 0.65).cgColor
        edge.cornerRadius = 1.5
        edge.frame = CGRect(x: -8, y: 2, width: 3, height: max(8, bounds.height - 4))
        edge.opacity = 1
        layer.addSublayer(edge)

        if AereTheme.reduceMotion {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                wash.removeFromSuperlayer()
                edge.removeFromSuperlayer()
            }
            return
        }

        let curve = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            wash.removeFromSuperlayer()
            edge.removeFromSuperlayer()
        }

        let washOpacity = CAKeyframeAnimation(keyPath: "opacity")
        washOpacity.values = [0.0, 1.0, 1.0, 0.0]
        washOpacity.keyTimes = [0.0, 0.12, 0.58, 1.0]
        washOpacity.duration = 1.9
        washOpacity.timingFunction = curve
        washOpacity.isRemovedOnCompletion = true
        wash.add(washOpacity, forKey: "aere.replyHighlight")
        wash.opacity = 0

        let edgeOpacity = CAKeyframeAnimation(keyPath: "opacity")
        edgeOpacity.values = [0.0, 1.0, 1.0, 0.0]
        edgeOpacity.keyTimes = [0.0, 0.12, 0.58, 1.0]
        edgeOpacity.duration = 1.9
        edgeOpacity.timingFunction = curve
        edgeOpacity.isRemovedOnCompletion = true

        let edgeScale = CAKeyframeAnimation(keyPath: "transform.scale.y")
        edgeScale.values = [0.3, 1.0, 1.0, 0.95]
        edgeScale.keyTimes = [0.0, 0.12, 0.58, 1.0]
        edgeScale.duration = 1.9
        edgeScale.timingFunction = curve
        edgeScale.isRemovedOnCompletion = true

        edge.add(edgeOpacity, forKey: "aere.replyHighlightEdgeOpacity")
        edge.add(edgeScale, forKey: "aere.replyHighlightEdgeScale")
        edge.opacity = 0
        CATransaction.commit()
    }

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


/// Option A · Ink Tether (`a9`): quiet 1-line plain-text excerpt with a delicate hand-drawn curved ink connector
/// sitting above a sent user message bubble. Frameless, zero `"Replying to <name>:"` boilerplate.
final class AgentPaneQuoteChipView: FlippedDrawnView {
    let reply: AgentMessageReply
    private let textLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12, weight: .medium), swatch: .inkSecondary, selectable: false)
    var onPress: (() -> Void)?
    /// Whether the referenced message still exists and is reachable in the transcript (`false` renders the trimmed state).
    var isTargetAvailable: Bool {
        didSet {
            guard isTargetAvailable != oldValue else { return }
            if !isTargetAvailable { isHovering = false }
            updateAccessibility()
            applyText()
            window?.invalidateCursorRects(for: self)
            needsLayout = true
            needsDisplay = true
        }
    }
    /// Mirrors the tether horizontally for rare agent-originated replies aligned on the left edge.
    var alignsLeft = false {
        didSet {
            guard alignsLeft != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }
    private var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            applyText()
            needsLayout = true
            needsDisplay = true
        }
    }
    private var trackingArea: NSTrackingArea?
    private let accessibilityID: String
    var style = AgentPaneStyle.side {
        didSet {
            guard style.scale != oldValue.scale else { return }
            applyText()
            needsLayout = true
            needsDisplay = true
        }
    }

    private var brandLogo: AgentBrandLogo? { AgentBrandLogo.forAgent(reply.speaker) }
    var arrowSize: NSSize {
        NSSize(
            width: style.room(CGFloat(AgentMessageReply.InkTetherLayout.arrowWidth)),
            height: style.room(CGFloat(AgentMessageReply.InkTetherLayout.arrowHeight))
        )
    }
    private var markSide: CGFloat { style.room(13) }
    var trailingInset: CGFloat { style.room(CGFloat(AgentMessageReply.InkTetherLayout.trailingInset)) }
    private let hoverSlack: CGFloat = 2

    init(reply: AgentMessageReply, identifier: String) {
        self.reply = reply.sanitized()
        self.accessibilityID = identifier
        self.isTargetAvailable = self.reply.isNavigable
        super.init(frame: .zero)
        textLabel.maximumNumberOfLines = 1
        textLabel.lineBreakMode = .byTruncatingTail
        addSubview(textLabel)
        updateAccessibility()
        applyText()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func updateAccessibility() {
        let speaker = reply.speaker.isEmpty ? "message" : reply.speaker
        let label = isTargetAvailable
            ? "Replying to \(speaker): \(reply.excerpt)"
            : "Replying to \(speaker): \(reply.excerpt), trimmed"
        ScribbleLabels.identify(self, accessibilityID, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(isTargetAvailable ? .button : .group)
        setAccessibilityHelp(isTargetAvailable ? "Jump to referenced message" : nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyText()
        needsDisplay = true
    }

    private func applyText() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let attr = NSMutableAttributedString()
        let color: NSColor = if !isTargetAvailable {
            AereTheme.Swatch.inkFaint.resolved(dark: dark)
        } else if isHovering {
            AereTheme.Swatch.ink.resolved(dark: dark)
        } else {
            AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        }
        attr.append(NSAttributedString(string: reply.excerpt, attributes: [
            .font: AereTheme.nsBodyFont(size: style.sized(12), weight: .medium),
            .foregroundColor: color,
        ]))
        if !isTargetAvailable {
            let baseItalic = AereTheme.nsBodyFont(size: style.sized(11))
            let italicFont = NSFontManager.shared.convert(baseItalic, toHaveTrait: .italicFontMask)
            attr.append(NSAttributedString(string: " \u{00B7} trimmed", attributes: [
                .font: italicFont,
                .foregroundColor: AereTheme.Swatch.inkFaint.resolved(dark: dark).withAlphaComponent(0.78),
            ]))
        }
        textLabel.attributedStringValue = attr
    }

    func preferredWidth(maxWidth: CGFloat) -> CGFloat {
        let markWidth = brandLogo == nil ? 0 : (markSide + 5.5)
        let textWidth = ceil(textLabel.attributedStringValue.size().width) + 6
        let natural = hoverSlack + trailingInset + arrowSize.width + 6 + markWidth + textWidth
        let minimum = min(maxWidth, trailingInset + arrowSize.width + 24)
        return min(maxWidth, max(minimum, natural))
    }

    var preferredHeight: CGFloat { arrowSize.height }

    override func layout() {
        super.layout()
        let textH = ceil(textLabel.attributedStringValue.size().height)
        let arrowW = arrowSize.width
        let markW = brandLogo == nil ? 0 : (markSide + 5.5)
        let shiftX: CGFloat = (isHovering && isTargetAvailable && !AereTheme.reduceMotion) ? (alignsLeft ? 2 : -2) : 0
        let textY = max(0, bounds.height - style.room(9) - textH)
        let availableTextW = max(0, bounds.width - hoverSlack - trailingInset - arrowW - 6 - markW)
        if alignsLeft {
            let x = trailingInset + arrowW + 6 + markW + shiftX
            textLabel.frame = NSRect(x: x, y: textY, width: availableTextW, height: textH)
        } else {
            let x = max(hoverSlack, bounds.width - trailingInset - arrowW - 6 - availableTextW) + shiftX
            textLabel.frame = NSRect(x: x, y: textY, width: availableTextW, height: textH)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isTargetAvailable { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { if isTargetAvailable { isHovering = true } }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if isTargetAvailable, bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isTargetAvailable else { return false }
        onPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let hoverLift: CGFloat = (isHovering && isTargetAvailable && !AereTheme.reduceMotion) ? -1.5 : 0
        let shiftX: CGFloat = (isHovering && isTargetAvailable && !AereTheme.reduceMotion) ? (alignsLeft ? 2 : -2) : 0
        let arrowW = arrowSize.width
        let arrowH = arrowSize.height
        let textH = ceil(textLabel.attributedStringValue.size().height)

        // Agent brand mark beside the excerpt (grayscale & muted when trimmed).
        if let logo = brandLogo {
            let side = markSide
            let markY = max(0, bounds.height - style.room(9) - (textH + side) / 2)
            let markX: CGFloat = alignsLeft
                ? trailingInset + arrowW + 6 + shiftX
                : max(0, textLabel.frame.minX - side - 5.5)
            let logoRect = CGRect(x: markX, y: markY, width: side, height: side)
            if isTargetAvailable {
                ctx.saveGState()
                ctx.setAlpha(0.9)
                logo.draw(in: logoRect, ctx: ctx, dark: dark)
                ctx.restoreGState()
            } else {
                ctx.saveGState()
                let seed = AereTheme.seed(for: "aere.logo.\(logo.rawValue)") &+ 3
                ctx.addPath(logo.path(in: logoRect, seed: seed))
                let faint = AereTheme.Swatch.inkFaint.cgColor(dark: dark)
                ctx.setFillColor(faint.copy(alpha: 0.45) ?? faint)
                ctx.fillPath(using: .evenOdd)
                ctx.restoreGState()
            }
        }

        // Delicate hand-drawn curved ink connector (`a9` Option A, viewBox 24x25).
        let sx = arrowW / CGFloat(AgentMessageReply.InkTetherLayout.arrowWidth)
        let sy = arrowH / CGFloat(AgentMessageReply.InkTetherLayout.arrowHeight)
        let originX: CGFloat = alignsLeft ? trailingInset : bounds.width - trailingInset - arrowW
        let originY: CGFloat = bounds.height - arrowH + hoverLift

        ctx.saveGState()
        ctx.translateBy(x: originX, y: originY)
        if alignsLeft {
            ctx.translateBy(x: arrowW, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }

        let curve = CGMutablePath()
        curve.move(to: CGPoint(x: 2.2 * sx, y: 7.2 * sy))
        curve.addCurve(
            to: CGPoint(
                x: CGFloat(AgentMessageReply.InkTetherLayout.stemEndX) * sx,
                y: CGFloat(AgentMessageReply.InkTetherLayout.stemEndY) * sy
            ),
            control1: CGPoint(x: 12.2 * sx, y: 6.5 * sy),
            control2: CGPoint(x: 17.8 * sx, y: 9.6 * sy)
        )
        ctx.addPath(curve)
        ctx.setLineWidth(CGFloat(AgentMessageReply.InkTetherLayout.curveLineWidth))
        ctx.setLineCap(.round)

        if isTargetAvailable {
            let strokeBase = isHovering
                ? AereTheme.Swatch.accent.cgColor(dark: dark)
                : AereTheme.Swatch.inkSecondary.cgColor(dark: dark)
            let lineAlpha: CGFloat = isHovering ? 1.0 : 0.62
            ctx.setStrokeColor(strokeBase.copy(alpha: lineAlpha) ?? strokeBase)
            ctx.strokePath()

            let tip = CGMutablePath()
            tip.move(to: CGPoint(x: 5.6 * sx, y: 4.4 * sy))
            tip.addLine(to: CGPoint(x: CGFloat(AgentMessageReply.InkTetherLayout.tipVertexX) * sx, y: 7.3 * sy))
            tip.addLine(to: CGPoint(x: 5.3 * sx, y: 10.2 * sy))
            ctx.addPath(tip)
            ctx.setLineWidth(CGFloat(AgentMessageReply.InkTetherLayout.tipLineWidth))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let tipAlpha: CGFloat = isHovering ? 1.0 : 0.65
            ctx.setStrokeColor(strokeBase.copy(alpha: tipAlpha) ?? strokeBase)
            ctx.strokePath()
        } else {
            ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.setLineDash(phase: 0, lengths: [2.5, 3.5])
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// Subtle hover pill button ("Reply") revealed when pointing at a chat message on Mac (`a6` Option A).
final class AgentPaneReplyHoverButton: ScribbleDrawnButton {
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    init(identifier: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 52, height: 20))
        isBordered = false
        title = "Reply"
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        toolTip = "Reply to this message"
        ScribbleLabels.identify(self, identifier, label: "Reply")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor((isHovering ? AereTheme.Swatch.hover : AereTheme.Swatch.card).cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.5) ?? AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.strokePath()
        let label = "\u{21A9} Reply" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 10.5, weight: .medium),
            .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ]
        let size = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }
}

/// The person's message: a flat bubble on the right (in a project's chats, in its colour), the files that went with it
/// above, and the context line under it.
final class AgentPaneUserRow: AgentPaneRowView {
    private let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13.5))
    private let context = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary, selectable: false)
    private(set) var quoteChip: AgentPaneQuoteChipView?
    /// Exposed for unit tests to verify raw reply prefix stripping in the visible bubble.
    var shownBubbleText: String { text.stringValue }
    /// Referenced entry ID when an ink tether is shown on this row.
    var replyTargetID: Int? { quoteChip?.reply.messageID }
    /// Updates whether the referenced entry is currently present/visible in the transcript.
    func setTargetAvailable(_ available: Bool) { quoteChip?.isTargetAvailable = available }
    private lazy var replyButton = AgentPaneReplyHoverButton(identifier: "aere.agentPane.replyButton.\(entry.id)")
    private var hoverArea: NSTrackingArea?
    private var isRowHovered = false {
        didSet {
            guard isRowHovered != oldValue else { return }
            replyButton.isHidden = !isRowHovered || !canReply
        }
    }
    private var files: [AgentPaneFileChip] = []
    private(set) var bubbleRect: NSRect = .zero
    /// (2026-12-17) "Show all 87 lines" / "Show less" under a long message (`AgentPastedText.folded`).
    let moreButton = NSButton(title: "", target: nil, action: nil)
    private var moreHeight: CGFloat { style.room(18) }
    /// Whether the message shows folded (false: short, or the person opened it).
    private(set) var isFolded = false
    private var isLong = false
    /// Which long messages the person opened, so a row made again keeps it.
    var memory: AgentPaneExpansionMemory? {
        didSet { apply() }
    }

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        moreButton.isBordered = false
        moreButton.alignment = .left
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        moreButton.refusesFirstResponder = true
        moreButton.isHidden = true
        replyButton.target = self
        replyButton.action = #selector(replyPressed)
        [text, context, moreButton, replyButton].forEach(addSubview)
        apply()
    }

    private func displayResolution(for raw: String) -> (reply: AgentMessageReply?, body: String) {
        if entry.hasWireEnvelope {
            return AgentMessageReply.resolveForDisplay(text: raw, replyTo: entry.replyTo)
        }
        guard let safe = entry.replyTo?.sanitized() else { return (nil, raw) }
        return (safe.excerpt.isEmpty ? nil : safe, raw)
    }

    private var canReply: Bool {
        guard case .user(let msg, _) = entry.kind else { return false }
        return !AgentMessageReply.clean(displayResolution(for: msg).body).isEmpty
    }

    @objc private func replyPressed() {
        guard case .user(let msg, _) = entry.kind else { return }
        let body = displayResolution(for: msg).body
        let excerpt = AgentMessageReply.clean(body)
        guard !excerpt.isEmpty else { return }
        let speaker = entry.from.flatMap { isForwarded ? nil : AgentPaneChat.plainSource($0) } ?? "You"
        let reply = AgentMessageReply(messageID: entry.id, speaker: speaker, excerpt: excerpt)
        (enclosingScrollView as? AgentPaneTranscriptView)?.onReply?(reply)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&hoverArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isRowHovered = true }
    override func mouseExited(with event: NSEvent) { isRowHovered = false }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard canReply else { return super.menu(for: event) }
        let menu = NSMenu()
        menu.addAction("Reply", "aere.menu.reply") { [weak self] in self?.replyPressed() }
        return menu
    }

    override func restyle() {
        super.restyle()
        apply()
    }

    @objc private func morePressed() {
        unfolding { fold() }
    }

    private func fold() {
        let open = isFolded
        if open { memory?.openMessages.insert(entry.id) } else { memory?.openMessages.remove(entry.id) }
        openedHere = open
        apply()
        onHeightChange?()
        // (Play-test) Folding a long message again keeps its top in view, not the place its "Show less" was.
        if !open { scrollToVisible(NSRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, 120))) }
    }

    /// Opened without a memory (tests make rows alone).
    private var openedHere = false
    /// The text last folded, and its fold.
    private var lastFold: (full: String, fold: (shown: String, hiddenLines: Int)?)?

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    private func apply() {
        guard case .user(let message, let names) = entry.kind else { return }
        // (PR 97 review) Exactly the text the agent got (an agent's message starts with Aere's "From …" line).
        // (Aere's thread updates are a quiet line: `ProjectNoteLineRow`.)
        // (Play-test 2026-12-29) Of one from another project the words alone, and who wrote under them: Aere's line above it is long, and
        // is there for the agent.
        let outsider = entry.from.flatMap(ProjectOutsider.init)
        let resolved = displayResolution(for: message)
        let full = outsider == nil ? AgentPaneChat.sentText(resolved.body, from: entry.from) : resolved.body
        let sanitizedReply = resolved.reply
        if quoteChip?.reply != sanitizedReply {
            quoteChip?.removeFromSuperview()
            quoteChip = nil
            if let reply = sanitizedReply, !reply.excerpt.isEmpty {
                let chip = AgentPaneQuoteChipView(reply: reply, identifier: "aere.agentPane.quote.\(entry.id)")
                chip.style = style
                chip.alignsLeft = isFromAgent
                if reply.isNavigable {
                    chip.onPress = { [weak self] in
                        (self?.enclosingScrollView as? AgentPaneTranscriptView)?.scrollToAndHighlight(messageID: reply.messageID)
                    }
                }
                addSubview(chip, positioned: .above, relativeTo: text)
                quoteChip = chip
            }
        } else {
            quoteChip?.style = style
            quoteChip?.alignsLeft = isFromAgent
        }
        // (2026-12-17) A long message (a pasted terminal output, a log) shows its first lines and "Show all".
        // (Perf) Folded once per text: `apply` runs again on every update and memory change.
        let fold: (shown: String, hiddenLines: Int)?
        if let last = lastFold, last.full == full {
            fold = last.fold
        } else {
            fold = AgentPastedText.folded(full)
            lastFold = (full, fold)
        }
        isLong = fold != nil
        isFolded = fold != nil && !(memory?.openMessages.contains(entry.id) ?? openedHere)
        let shown = isFolded ? fold?.shown ?? full : full
        // (Clicking into styled words keeps their line spacing.)
        text.allowsEditingTextAttributes = true
        text.attributedStringValue = isFromAgent
            ? AgentPaneMarkdownStyle.attributed(shown, fontSize: style.bodySize, color: .ink, style: style)
            : style.plain(shown)
        context.font = AereTheme.nsBodyFont(size: style.noteSize)
        moreButton.isHidden = !isLong
        if let fold {
            let hidden = fold.hiddenLines
            let title = isFolded ? (hidden > 1 ? "Show \(hidden) more lines" : "Show all") : "Show less"
            moreButton.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: AereTheme.nsBodyFont(size: style.sized(12.5), weight: .semibold), .foregroundColor: AereTheme.Swatch.accent.nsColor,
            ])
            ScribbleLabels.identify(moreButton, "aere.agentPane.message.\(entry.id).more", label: title)
        }
        // (Project Spaces, step 3) Who sent it, under the bubble, when the bubble doesn't already start with it.
        // (2026-12-17) The person's own message forwarded by the coordinator: "Forwarded by the coordinator · also in t5".
        let fromLine: String? = isForwarded
            ? (["Forwarded by the coordinator"] + (entry.alsoIn.isEmpty ? [] : ["also in " + entry.alsoIn.joined(separator: ", ")]))
                .joined(separator: " · ")
            : outsider.map { "From \($0.name)" + ($0.mayAnswer ? " · may be answered without asking" : "") }
            ?? (AgentPaneChat.isAgentSource(entry.from) ? nil : entry.from.map { "From \($0)" })
        context.stringValue = [fromLine, names.map { "with \($0)" }].compactMap { $0 }.joined(separator: " · ")
        context.isHidden = context.stringValue.isEmpty
        context.setAccessibilityIdentifier(entry.from == nil ? nil : "aere.agentPane.messageFrom.\(entry.id)")
        let wantsFiles = entry.attachments
        let filesChanged = files.map(\.attachment) != wantsFiles
            || zip(files, wantsFiles).contains { ($0.attachment.thumbnail == nil) != ($1.thumbnail == nil) }
        if filesChanged {
            files.forEach { $0.removeFromSuperview() }
            let transcript = enclosingScrollView as? AgentPaneTranscriptView
            files = wantsFiles.enumerated().map { index, file in
                let chip = AgentPaneFileChip(attachment: file, identifier: "aere.agentPane.sentFile.\(entry.id).\(index)", removable: false)
                if file.isRemote {
                    chip.onPreview = { [weak transcript] attachment, view in transcript?.onPreviewFile?(attachment, view) }
                }
                addSubview(chip)
                return chip
            }
        }
        files.forEach { $0.style = style }
        // (PR 97 review) A message from another agent (or Aere) isn't the person's: its own look and label.
        ScribbleLabels.identify(self, "aere.agentPane.message.\(entry.id)",
                                label: isForwarded ? message : entry.from.map { "From \(AgentPaneChat.plainSource($0))" } ?? message)
        setAccessibilityValue(full)
        needsLayout = true
    }

    /// (2026-12-17) The person's own words, forwarded by the coordinator: drawn as theirs.
    var isForwarded: Bool { entry.from == AgentPaneChat.forwardedSource }

    /// Sent by another agent (the coordinator, a thread) or by Aere, not typed by the person: drawn on the left, flat.
    var isFromAgent: Bool { entry.from != nil && !isForwarded }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        let maxText = width * style.bubbleFraction - 2 * style.bubblePad.width
        // The cell's own one-line width (its insets and line padding included), so a short message stays on one line.
        let unbounded = NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let natural = ceil(text.cell?.cellSize(forBounds: unbounded).width ?? text.attributedStringValue.size().width) + 1
        let button = isLong ? ceil(moreButton.attributedTitle.size().width) + 8 : 0
        return max(20, min(maxText, max(natural, button)))
    }

    private func filesHeight(_ width: CGFloat) -> CGFloat {
        guard !files.isEmpty else { return 0 }
        return AgentPaneFileChip.flow(files, width: width * style.bubbleFraction, alignRight: true, origin: .zero, apply: false) + 6
    }

    private var tetherGap: CGFloat { style.room(CGFloat(AgentMessageReply.InkTetherLayout.bubbleGap)) }
    private var plainTetherGap: CGFloat { style.room(CGFloat(AgentMessageReply.InkTetherLayout.plainBodyGap)) }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let tw = textWidth(width)
        var h = filesHeight(width)
        let hasBubble = !text.stringValue.isEmpty
        if let quoteChip { h += quoteChip.preferredHeight + (hasBubble ? tetherGap : plainTetherGap) }
        if hasBubble {
            h += 2 * style.bubblePad.height + Self.textHeight(text, width: tw) + (isLong ? moreHeight : 0)
        }
        if !context.isHidden { h += contextGap + contextHeight }
        return h
    }

    private let contextGap: CGFloat = 6
    private var contextHeight: CGFloat { style.room(17) }

    override func layout() {
        super.layout()
        let width = bounds.width
        let pad = style.bubblePad
        var y: CGFloat = 0
        if !files.isEmpty {
            let left = width - width * style.bubbleFraction
            let h = AgentPaneFileChip.flow(files, width: width * style.bubbleFraction, alignRight: true, origin: NSPoint(x: left, y: 0),
                                           apply: true)
            y = h + 6
        }
        let hasBubble = !text.stringValue.isEmpty
        if let quoteChip {
            let maxTetherWidth = max(0, width - (isFromAgent ? 0 : min(28, width * 0.15)))
            let qw = min(width, quoteChip.preferredWidth(maxWidth: maxTetherWidth))
            let qh = quoteChip.preferredHeight
            quoteChip.frame = NSRect(x: isFromAgent ? 0 : max(0, width - qw), y: y, width: qw, height: qh)
            y += qh + (hasBubble ? tetherGap : plainTetherGap)
        }
        let tw = textWidth(width)
        let th = Self.textHeight(text, width: tw)
        if !text.stringValue.isEmpty {
            let bw = tw + 2 * pad.width
            let more = isLong ? moreHeight : 0
            bubbleRect = NSRect(x: isFromAgent ? 0 : width - bw, y: y, width: bw, height: th + 2 * pad.height + more)
            text.frame = NSRect(x: bubbleRect.minX + pad.width, y: y + pad.height, width: tw, height: th)
            moreButton.frame = NSRect(x: bubbleRect.minX + pad.width - 2, y: y + pad.height + th + 1, width: tw + 4, height: moreHeight)
            y = bubbleRect.maxY
        } else {
            bubbleRect = .zero
        }
        if !context.isHidden {
            let cw = min(width, ceil(context.attributedStringValue.size().width) + 4)
            context.frame = NSRect(x: isFromAgent ? 2 : width - cw, y: y + contextGap, width: cw, height: contextHeight)
        }
        if !bubbleRect.isEmpty {
            let rx = isFromAgent ? min(width - 52, bubbleRect.maxX + 6) : max(0, bubbleRect.minX - 58)
            replyButton.frame = NSRect(x: rx, y: bubbleRect.minY + 4, width: 52, height: 20)
        }
        needsDisplay = true
    }

    override var wordsRect: NSRect {
        (files.map(\.frame) + [bubbleRect, context.isHidden ? .zero : context.frame]).filter { !$0.isEmpty }.reduce(.null) { $0.union($1) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bubbleRect.width > 0 else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let radius = min(style.bubbleRadius, bubbleRect.height / 2)
        ctx.addPath(CGPath(roundedRect: bubbleRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(isFromAgent ? AereTheme.Swatch.field.cgColor(dark: dark) : style.bubbleFill(dark: dark))
        ctx.fillPath()
    }
}

/// (2026-12-17, forwarded messages, like Claude Projects) A message another agent sent this chat (the coordinator's
/// brief or note, a thread's question): the agent got it, the chat doesn't show it. Only a thread's first message, when
/// the coordinator started it with nothing of the person's, leaves one quiet line: "Started by the coordinator".
/// Identifier `aere.agentPane.relay.<entry id>` (only while it shows its line).
final class AgentPaneRelayRow: AgentPaneRowView {
    private let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary, selectable: false)
    /// The chat's first message: the line shows.
    var isStart = false {
        didSet { if isStart != oldValue { apply() } }
    }

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        text.alignment = .center
        text.maximumNumberOfLines = 1
        text.lineBreakMode = .byTruncatingTail
        addSubview(text)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    /// What the line says (nil: nothing shows).
    var line: String? {
        guard isStart else { return nil }
        return entry.from == "the coordinator's plan" ? "Started from the coordinator's plan" : "Started by the coordinator"
    }

    private func apply() {
        text.stringValue = line ?? ""
        isHidden = line == nil
        setAccessibilityElement(line != nil)
        if let line {
            ScribbleLabels.identify(self, "aere.agentPane.relay.\(entry.id)", label: line)
            setAccessibilityValue(line)
        } else {
            setAccessibilityIdentifier(nil)
        }
        // (The transcript measures it again where it sets `isStart`.)
        needsLayout = true
    }

    override func restyle() {
        super.restyle()
        text.font = AereTheme.nsBodyFont(size: style.noteSize)
    }

    override func height(forWidth width: CGFloat) -> CGFloat { line == nil ? 0 : style.room(Self.lineHeight) }
    static let lineHeight: CGFloat = 22

    override func layout() {
        super.layout()
        text.frame = NSRect(x: 0, y: 2, width: bounds.width, height: style.room(18))
    }
}

/// A file in the composer (removable, `×`) or on a sent message: a thumbnail for an image, else a page glyph, the
/// name and its size. Clicking an image or local file opens it in Quick Look (`onPreview` handles remote attachments).
final class AgentPaneFileChip: FlippedDrawnView, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var attachment: AgentPaneAttachment {
        didSet {
            if (oldValue.thumbnail == nil) != (attachment.thumbnail == nil) || oldValue.thumbnail !== attachment.thumbnail {
                let showsLabels = !attachment.isImage || attachment.thumbnail == nil
                name.isHidden = !showsLabels
                detail.isHidden = !showsLabels
                if showsLabels, name.superview == nil { [name, detail].forEach(addSubview) }
                needsLayout = true
                needsDisplay = true
                superview?.needsLayout = true
            }
        }
    }
    let removeButton = NSButton(title: "", target: nil, action: nil)
    private let name = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold), selectable: false)
    private let detail = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 10.5), swatch: .inkSecondary, selectable: false)
    var onRemove: ((UUID) -> Void)?
    /// Called instead of opening the local file directly (used for attachments hosted on another Mac).
    var onPreview: ((AgentPaneAttachment, AgentPaneFileChip) -> Void)? {
        didSet {
            setAccessibilityRole(isPreviewable ? .button : .group)
            setAccessibilityHelp(isPreviewable ? "Preview" : nil)
        }
    }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    static let height: CGFloat = 40
    /// How big the chat round it is drawn.
    var style = AgentPaneStyle.side {
        didSet {
            guard style.scale != oldValue.scale else { return }
            name.font = AereTheme.nsBodyFont(size: style.sized(11.5), weight: .semibold)
            detail.font = AereTheme.nsBodyFont(size: style.sized(10.5))
            needsLayout = true
            needsDisplay = true
        }
    }

    init(attachment: AgentPaneAttachment, identifier: String, removable: Bool) {
        self.attachment = attachment
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: attachment.chipTitle)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(attachment.isPastedText ? "\(attachment.chipTitle), \(attachment.chipDetail)" : attachment.name)
        name.stringValue = attachment.chipTitle
        name.lineBreakMode = .byTruncatingMiddle
        name.maximumNumberOfLines = 1
        detail.stringValue = attachment.chipDetail
        detail.maximumNumberOfLines = 1
        toolTip = attachment.isPastedText ? Self.pastedPreview(attachment) : attachment.name
        if !attachment.isImage || attachment.thumbnail == nil { [name, detail].forEach(addSubview) }
        if removable {
            removeButton.isBordered = false
            removeButton.attributedTitle = NSAttributedString(string: "×", attributes: [
                .font: AereTheme.nsBodyFont(size: 12, weight: .heavy), .foregroundColor: AereTheme.Swatch.onInk.nsColor,
            ])
            removeButton.target = self
            removeButton.action = #selector(removePressed)
            removeButton.refusesFirstResponder = true
            removeButton.wantsLayer = true
            removeButton.layer?.cornerRadius = 8
            removeButton.layer?.backgroundColor = AereTheme.Swatch.ink.nsColor.cgColor
            ScribbleLabels.identify(removeButton, identifier + ".remove", label: "Remove \(attachment.chipTitle)")
            addSubview(removeButton)
        }
        if isPreviewable {
            setAccessibilityRole(.button)
            setAccessibilityHelp("Preview")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var hasLocalFile: Bool {
        !attachment.isRemote && FileManager.default.fileExists(atPath: attachment.fileURL.path)
    }

    var isPreviewable: Bool {
        !attachment.isPastedText && (onPreview != nil || hasLocalFile)
    }

    func preview() {
        guard isPreviewable else { return }
        if let onPreview {
            onPreview(attachment, self)
            return
        }
        guard hasLocalFile, window != nil, let panel = QLPreviewPanel.shared() else { return }
        window?.makeFirstResponder(self)
        if panel.isVisible, panel.dataSource === self {
            panel.orderOut(nil)
        } else {
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override var acceptsFirstResponder: Bool { hasLocalFile && !attachment.isPastedText }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool {
        guard isPreviewable else { return false }
        preview()
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isPreviewable { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { if isPreviewable { isHovering = true } }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func mouseDown(with event: NSEvent) { if !isPreviewable { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) {
        if isPreviewable, bounds.contains(convert(event.locationInWindow, from: nil)) {
            preview()
        } else {
            super.mouseUp(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isPreviewable else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Quick Look", action: #selector(quickLookMenu), keyEquivalent: "").target = self
        if attachment.isImage, hasLocalFile {
            menu.addItem(withTitle: "Copy", action: #selector(copyImageMenu), keyEquivalent: "").target = self
        }
        if hasLocalFile {
            menu.addItem(withTitle: "Save As\u{2026}", action: #selector(saveAsMenu), keyEquivalent: "").target = self
        }
        return menu
    }

    @objc private func quickLookMenu() { preview() }
    @objc private func copyImageMenu() {
        guard let image = NSImage(contentsOf: attachment.fileURL) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
    @objc private func saveAsMenu() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.name
        let save: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let dest = panel.url, let self else { return }
            let fm = FileManager.default
            let temp = dest.deletingLastPathComponent().appendingPathComponent(".aere-save-\(UUID().uuidString)-\(dest.lastPathComponent)")
            defer { try? fm.removeItem(at: temp) }
            do {
                try fm.copyItem(at: self.attachment.fileURL, to: temp)
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: temp)
                } else {
                    try fm.moveItem(at: temp, to: dest)
                }
            } catch {
                // Keep the original destination untouched on failure.
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: save) } else { save(panel.runModal()) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self else { return }
        endPreviewPanelControl(panel)
        panel.orderOut(nil)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { hasLocalFile && !attachment.isPastedText }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { hasLocalFile ? 1 : 0 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        AgentPaneQuickLookItem(attachment.fileURL, title: attachment.name)
    }
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        window.map { $0.convertToScreen(convert(bounds, to: nil)) } ?? .zero
    }

    var preferredWidth: CGFloat {
        if attachment.isImage, attachment.thumbnail != nil { return style.room(54) }
        let text = max(name.attributedStringValue.size().width, detail.attributedStringValue.size().width)
        return min(style.room(180), ceil(text) + style.room(40))
    }

    @objc private func removePressed() { onRemove?(attachment.id) }

    /// (2026-12-17) A pasted text's first lines, for its chip's tooltip.
    static func pastedPreview(_ file: AgentPaneAttachment) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file.fileURL) else { return file.chipTitle }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 2000)) ?? Data(), as: UTF8.self)
        let lines = head.components(separatedBy: "\n").prefix(8).map { String($0.prefix(120)) }
        return lines.joined(separator: "\n") + ((file.pastedLines ?? 0) > 8 ? "\n…" : "")
    }

    override func layout() {
        super.layout()
        let left = style.room(28), width = bounds.width - style.room(34)
        name.frame = NSRect(x: left, y: style.room(5), width: width, height: style.room(15))
        detail.frame = NSRect(x: left, y: style.room(21), width: width, height: style.room(13))
        removeButton.frame = NSRect(x: bounds.width - 12, y: -5, width: 16, height: 16)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        removeButton.layer?.backgroundColor = AereTheme.Swatch.ink.nsColor.cgColor
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil)
        if attachment.isImage, let thumbnail = attachment.thumbnail {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            // Aspect-fill the thumbnail.
            let size = thumbnail.size
            let scale = max(box.width / max(1, size.width), box.height / max(1, size.height))
            let drawn = NSRect(x: box.midX - size.width * scale / 2, y: box.midY - size.height * scale / 2,
                               width: size.width * scale, height: size.height * scale)
            thumbnail.draw(in: drawn, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            ctx.restoreGState()
            if isHovering {
                ctx.addPath(path)
                ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
                ctx.setLineWidth(1.6)
                ctx.strokePath()
            }
        } else {
            ctx.addPath(path)
            ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
            ctx.fillPath()
            // A page with a folded corner.
            ctx.scaleBy(x: style.scale, y: style.scale)
            let page = CGMutablePath()
            page.move(to: CGPoint(x: 10, y: 9))
            page.addLine(to: CGPoint(x: 17, y: 9))
            page.addLine(to: CGPoint(x: 21, y: 13))
            page.addLine(to: CGPoint(x: 21, y: 31))
            page.addLine(to: CGPoint(x: 10, y: 31))
            page.closeSubpath()
            page.move(to: CGPoint(x: 17, y: 9))
            page.addLine(to: CGPoint(x: 17, y: 13))
            page.addLine(to: CGPoint(x: 21, y: 13))
            if attachment.isPastedText {
                // Lines of text on the page.
                for y in [17.0, 21.0, 25.0] {
                    page.move(to: CGPoint(x: 12.5, y: y))
                    page.addLine(to: CGPoint(x: y == 25 ? 16.5 : 18.5, y: y))
                }
            }
            ctx.addPath(page)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
    }

    /// Lays `chips` out in rows `width` wide (right-aligned for sent messages). Returns the height used.
    @discardableResult
    static func flow(_ chips: [AgentPaneFileChip], width: CGFloat, alignRight: Bool, origin: NSPoint, apply: Bool) -> CGFloat {
        var rows: [[AgentPaneFileChip]] = [[]]
        var x: CGFloat = 0
        for chip in chips {
            let w = min(width, chip.preferredWidth)
            if x > 0, x + w > width { rows.append([]); x = 0 }
            rows[rows.count - 1].append(chip)
            x += w + 6
        }
        var y = origin.y
        let height = (chips.first?.style ?? .side).room(Self.height)
        for row in rows where !row.isEmpty {
            let total = row.reduce(CGFloat(0)) { $0 + min(width, $1.preferredWidth) + 6 } - 6
            var cx = alignRight ? origin.x + width - total : origin.x
            for chip in row {
                let w = min(width, chip.preferredWidth)
                if apply { chip.frame = NSRect(x: cx, y: y, width: w, height: height) }
                cx += w + 6
            }
            y += height + 6
        }
        return y - origin.y - 6
    }
}

/// The agent's answer, drawn as Markdown (`AgentPaneMarkdownView`).
final class AgentPaneAgentRow: AgentPaneRowView {
    let markdown = AgentPaneMarkdownView(frame: .zero)
    private lazy var replyButton = AgentPaneReplyHoverButton(identifier: "aere.agentPane.replyButton.\(entry.id)")
    private var hoverArea: NSTrackingArea?
    private var isRowHovered = false {
        didSet {
            guard isRowHovered != oldValue else { return }
            replyButton.isHidden = !isRowHovered || !canReply
        }
    }
    var onOpenLink: ((URL) -> Void)? {
        get { markdown.onOpenLink }
        set { markdown.onOpenLink = newValue }
    }

    init(entry: AgentPaneEntry, linkContext: AgentPaneLinkContext? = nil, mediaDesk: AgentPaneMediaDesk? = nil, style: AgentPaneStyle = .side) {
        super.init(entry: entry)
        self.style = style
        markdown.style = style
        markdown.mediaDesk = mediaDesk
        addSubview(markdown)
        replyButton.target = self
        replyButton.action = #selector(replyPressed)
        addSubview(replyButton)
        // (2026-12-16) Set before the first drawing (the answer is styled once). A thread's or PR's link drawn again
        // (its state changed) can change the answer's height.
        markdown.linkContext = linkContext
        markdown.onRedrawn = { [weak self] in self?.onHeightChange?() }
        apply()
    }

    private var canReply: Bool {
        !entry.isStreaming && !AgentMessageReply.clean(markdown.plainText).isEmpty
    }

    @objc private func replyPressed() {
        let excerpt = AgentMessageReply.clean(markdown.plainText)
        guard !excerpt.isEmpty else { return }
        let speaker = (enclosingScrollView as? AgentPaneTranscriptView)?.agentName ?? "Agent"
        let reply = AgentMessageReply(messageID: entry.id, speaker: speaker, excerpt: excerpt)
        (enclosingScrollView as? AgentPaneTranscriptView)?.onReply?(reply)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&hoverArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isRowHovered = true }
    override func mouseExited(with event: NSEvent) { isRowHovered = false }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard canReply else { return super.menu(for: event) }
        let menu = NSMenu()
        menu.addAction("Reply", "aere.menu.reply") { [weak self] in self?.replyPressed() }
        return menu
    }

    override convenience init(entry: AgentPaneEntry) { self.init(entry: entry, linkContext: nil) }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    override func restyle() {
        super.restyle()
        markdown.style = style
    }

    /// (2026-12-16) Whether the last text shown was a streaming answer's (its last words may still be fading in).
    private var wasStreaming = false
    private var hasShown = false

    private func apply() {
        guard case .agent(let value) = entry.kind else { return }
        // (Smooth streaming) While the answer streams, no half-parsed Markdown and new words fade in; the update that
        // finishes it (the held-back end appears) fades in too.
        // A row made for an answer already well under way (the chat was opened again mid-answer) shows what is
        // there at once; only what comes after fades.
        markdown.fadesNewText = (entry.isStreaming || wasStreaming) && (hasShown || value.utf16.count < 400)
        markdown.isStreaming = entry.isStreaming
        markdown.show(entry.isStreaming ? AgentPaneStreamingMarkdown.settled(value) : value)
        wasStreaming = entry.isStreaming
        hasShown = true
        ScribbleLabels.identify(self, "aere.agentPane.reply.\(entry.id)", label: "Answer")
        setAccessibilityValue(value)
    }

    /// The answer's raw text (tests, accessibility).
    var text: String { markdown.plainText }

    /// (2026-12-29) Written while other threads still worked: the passing note above opens it (`ProjectNoteLineRow.answers`), and it
    /// takes no room while it is folded.
    var isPartOfNote = false { didSet { if isPartOfNote != oldValue { isHidden = isFolded } } }
    private(set) var isOpen = false
    private var isFolded: Bool { isPartOfNote && !isOpen }
    /// The transcript's memory of what the person opened (set right after the row is made).
    weak var memory: AgentPaneExpansionMemory? {
        didSet {
            isOpen = memory?.activities[entry.id] ?? isOpen
            isHidden = isFolded
        }
    }

    /// The person opened or folded it.
    func setOpen(_ open: Bool) {
        memory?.activities[entry.id] = open
        guard open != isOpen else { return }
        isOpen = open
        isHidden = isFolded
        onHeightChange?()
    }

    /// How wide the answer is in a row `width` wide.
    private func textWidth(_ width: CGFloat) -> CGFloat { min(width - 4, style.readingWidth) }

    override func height(forWidth width: CGFloat) -> CGFloat { isFolded ? 0 : markdown.height(forWidth: textWidth(width)) + 2 }

    override func layout() {
        super.layout()
        guard !isFolded else { return }
        markdown.frame = NSRect(x: 2, y: 0, width: textWidth(bounds.width), height: bounds.height - 2)
        replyButton.frame = NSRect(x: max(0, bounds.width - 54), y: 2, width: 52, height: 20)
    }
}

/// A line from Aere ("Stopped."): small, with a red bar when it is a problem.
final class AgentPaneNoticeRow: AgentPaneRowView {
    private let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12.5), swatch: .inkSecondary)
    /// (Agents redesign PR 2) A notice that sends the person to Settings ▸ AI Agents (an agent that isn't signed in)
    /// links there; the chat never signs anyone in itself.
    let settingsLink = AgentPaneLinkButton(frame: .zero)
    /// (PR agent commands) Under "Your message wasn't sent": starts the agent again with the words in the box.
    let retryLink = AgentPaneLinkButton(frame: .zero)
    /// What Try again does (the transcript's `onTryAgain`); nil: no link (a pane that can't start the chat again).
    var onTryAgain: (() -> Void)? { didSet { apply() } }

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        addSubview(text)
        settingsLink.title = "Open \(AgentPaneChat.settingsPlace)"
        settingsLink.target = self
        settingsLink.action = #selector(settingsPressed)
        settingsLink.isHidden = true
        addSubview(settingsLink)
        retryLink.title = "Try again"
        retryLink.target = self
        retryLink.action = #selector(retryPressed)
        retryLink.isHidden = true
        addSubview(retryLink)
        apply()
    }

    @objc private func settingsPressed() { AgentPaneController.openAgentSettings() }
    @objc private func retryPressed() { onTryAgain?() }

    /// The link under the line, if any (one at most).
    private var link: AgentPaneLinkButton? { !settingsLink.isHidden ? settingsLink : !retryLink.isHidden ? retryLink : nil }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    override func restyle() {
        super.restyle()
        text.font = AereTheme.nsBodyFont(size: style.noteSize)
        for link in [settingsLink, retryLink] { link.textSize = style.sized(11.5) }
    }

    /// The line is about the person's message right above it ("Stopped."): it stands under it, at the right. Not a problem's:
    /// it can run over several lines.
    var isUnderMessage = false {
        didSet {
            guard isUnderMessage != oldValue else { return }
            text.alignment = isUnderMessage ? .right : .natural
            needsLayout = true
            needsDisplay = true
        }
    }
    private var textX: CGFloat { isProblem ? 14 : isUnderMessage ? 0 : 2 }

    /// (Play-test) A saved chat's steps, back as one line: part of the answer under it, not a word about the message above.
    var isSavedSteps: Bool {
        if case .notice(let value, _) = entry.kind { value.hasPrefix(ProjectChatStore.savedStepsPrefix) } else { false }
    }

    /// It has the red bar before its words.
    private(set) var isProblem = false

    private func apply() {
        guard case .notice(let value, let problem) = entry.kind else { return }
        isProblem = problem
        text.stringValue = value
        text.textColor = (problem ? AereTheme.Swatch.accent : AereTheme.Swatch.inkSecondary).nsColor
        ScribbleLabels.identify(self, "aere.agentPane.notice.\(entry.id)", label: value)
        setAccessibilityValue(value)
        settingsLink.isHidden = !value.contains(AgentPaneChat.settingsPlace)
        ScribbleLabels.identify(settingsLink, "aere.agentPane.notice.\(entry.id).settings", label: settingsLink.title)
        retryLink.isHidden = value != AgentPaneChat.unsentNotice || onTryAgain == nil || !settingsLink.isHidden
        ScribbleLabels.identify(retryLink, "aere.agentPane.notice.\(entry.id).tryAgain", label: "Try again")
        needsLayout = true
        needsDisplay = true
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        max(style.room(16), Self.textHeight(text, width: width - textX - 4)) + (link == nil ? 0 : style.room(22))
    }

    override func layout() {
        super.layout()
        let linkHeight: CGFloat = link == nil ? 0 : style.room(22)
        text.frame = NSRect(x: textX, y: 0, width: bounds.width - textX - 4, height: bounds.height - linkHeight)
        if let link {
            let width = min(bounds.width - textX - 4, link.textWidth + 4)
            link.frame = NSRect(x: isUnderMessage ? bounds.width - 4 - width : textX, y: bounds.height - style.room(19), width: width, height: style.room(18))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isProblem, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 4, y: 3))
        ctx.addLine(to: CGPoint(x: 4, y: min(bounds.height - 3, style.room(13))))
        ctx.strokePath()
    }
}

// MARK: - Tool trail

/// A spinning red arc (Core Animation: no timer on the main thread). Under Reduce Motion it stays where it is and fades a
/// little, on and on: a ring that does nothing at all looks stuck.
///
/// Which of the two it is follows the setting while it is on screen. It once asked only when it came into its window, so a ring
/// made under Reduce Motion stood still for as long as its page lived, also after Settings was closed and opened again.
final class AgentPaneSpinnerView: NSView {
    /// How it shows that work goes on.
    enum Motion: String { case spin, fade }

    private let arc = CAShapeLayer()
    private var windowObserver: NSObjectProtocol?
    private var settingsObservers: [(NotificationCenter, NSObjectProtocol)] = []
    /// What runs now (tests).
    var motion: Motion? { [Motion.spin, .fade].first { arc.animation(forKey: $0.rawValue) != nil } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(arc)
        arc.fillColor = nil
        arc.lineWidth = 1.8
        arc.lineCap = .round
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { stopListening() }

    override func layout() {
        super.layout()
        arc.frame = bounds
        let r = min(bounds.width, bounds.height) / 2 - 1.5
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: max(1, r), startAngle: 0, endAngle: .pi * 1.4, clockwise: false)
        arc.path = path
        arc.strokeColor = AereTheme.Swatch.accent.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopListening()
        if let window {
            // A closed, minimised or covered window keeps its views: nothing runs in there until it can be seen again.
            windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateMotion() }
            }
            for (center, name) in [(NotificationCenter.default, AereSettings.didChangeNotification),
                                   (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)] {
                settingsObservers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateMotion() }
                }))
            }
        }
        updateMotion()
    }

    private func stopListening() {
        windowObserver.map(NotificationCenter.default.removeObserver)
        windowObserver = nil
        settingsObservers.forEach { $0.removeObserver($1) }
        settingsObservers = []
    }

    override func viewDidHide() { super.viewDidHide(); updateMotion() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateMotion() }

    private func updateMotion() {
        // Test windows never come on screen.
        let isSeen = window.map { $0.occlusionState.contains(.visible) || AereLaunchOptions.current.isXCTestHost } ?? false
        let wanted: Motion? = !isSeen || isHiddenOrHasHiddenAncestor ? nil : AereTheme.reduceMotion ? .fade : .spin
        guard motion != wanted else { return }
        [Motion.spin, .fade].forEach { arc.removeAnimation(forKey: $0.rawValue) }
        guard let wanted else { return }
        let run: CABasicAnimation
        switch wanted {
        case .spin:
            run = CABasicAnimation(keyPath: "transform.rotation.z")
            run.fromValue = 0
            run.toValue = -2 * Double.pi
            run.duration = 0.9
        case .fade:
            run = CABasicAnimation(keyPath: "opacity")
            run.fromValue = 1
            run.toValue = 0.3
            run.duration = 1
            run.autoreverses = true
            run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        }
        run.repeatCount = .infinity
        arc.add(run, forKey: wanted.rawValue)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// Which trails and steps the person opened or folded, by entry id, so a row that is made again (the chat was
/// trimmed or shown afresh) keeps them. One per transcript, emptied when it shows a different chat.
final class AgentPaneExpansionMemory {
    var activities: [Int: Bool] = [:]
    var openSteps: Set<String> = []
    /// (2026-12-17) Long messages of the person's opened with "Show all".
    var openMessages: Set<Int> = []
    /// (Question card) "You answered" cards the person folded.
    var foldedAnswers: Set<Int> = []
    /// (2026-12-27) "Codex picks up" lines opened to what it was told.
    var openPickUps: Set<Int> = []
    /// (Beta 60, a7 Option B) Folded away catch-up pills opened to their bullet breakdown.
    var openAway: Set<Int> = []
    /// (Beta 60, a8 Option A) Whisper Fold Lines for resolved permission history opened to their audit rows.
    var openPermissionHistory: Set<Int> = []
    /// (a19 Option A) Expanded Ink Relay Capsules and their selected inspector tab.
    var openRelays: Set<Int> = []
    var relayInspectorTab: [Int: CoordinatorRelay.Tab] = [:]
    func clear() { activities = [:]; openSteps = []; openMessages = []; foldedAnswers = []; openPickUps = []; openAway = []; openPermissionHistory = []; openRelays = []; relayInspectorTab = [:] }
}

/// One step of the trail: a dot on the line while it runs (a red ring) or when it failed (red), the verb, the call's title; a click shows its input, output and file changes.
final class AgentPaneToolStepView: FlippedDrawnView {
    private(set) var call: AgentChatToolCall
    let header = NSButton(title: "", target: nil, action: nil)
    /// How long it took, or has run.
    let time = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12), swatch: .inkSecondary, selectable: false)
    private let body = AgentPaneTextBlockView()
    /// (Plan card) The plan the step asked to approve, drawn like an answer above the rest.
    private var planView: AgentPaneMarkdownView?
    /// (Media in chats) The pictures, videos and sounds of its result, above the rest.
    private(set) var mediaView: AgentPaneMediaView?
    private(set) var isExpanded = false
    var onHeightChange: (() -> Void)?
    /// The person opened (true) or folded (false) this step.
    var onToggle: ((Bool) -> Void)?
    var style = AgentPaneStyle.side {
        didSet {
            guard !style.isSameSize(as: oldValue) else { return }
            time.font = AereTheme.nsBodyFont(size: style.sized(12))
            apply()
        }
    }
    private var headerHeight: CGFloat { style.room(22) }
    /// The open step's text (tests).
    var bodyText: String { body.isHidden ? "" : (planView.map { $0.renderedText + "\n" } ?? "") + body.string }

    init(call: AgentChatToolCall, identifier: String) {
        self.call = call
        super.init(frame: .zero)
        header.isBordered = false
        header.alignment = .left
        header.target = self
        header.action = #selector(toggled)
        header.refusesFirstResponder = true
        header.lineBreakMode = .byTruncatingTail
        ScribbleLabels.identify(header, identifier, label: call.title)
        body.isHidden = true
        [header, time, body].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ call: AgentChatToolCall) {
        guard call != self.call else { return }
        self.call = call
        apply()
    }

    private var hasDetails: Bool {
        !(call.detail ?? "").isEmpty || !(call.output ?? "").isEmpty || !call.diffs.isEmpty || literal != nil || call.plan != nil || !call.media.isEmpty
    }

    /// The call as the agent sent it, when the sentence doesn't already say it (shown first in the details; worked
    /// out once per change of the call).
    private var literal: String?

    private func apply() {
        // (2026-12-14) A call of Aere's own tools reads as what it does ("Aere  open a page · https://…").
        // (Friendly steps, 2026-12-16) Any other call reads as a sentence ("Showed free disk space"); a command's own
        // text follows faint, and the call as sent is in the details.
        let aereLine = AgentPanePermissionText.stepLine(call)
        literal = aereLine == nil && call.plan == nil ? AgentPaneToolText.literal(for: call) : nil
        let title = NSMutableAttributedString()
        let failedColor = AereTheme.Swatch.accent.nsColor
        // Grey, like the line that opens the steps.
        let size = style.stepSize
        let ink = AereTheme.Swatch.inkSecondary.nsColor
        if let aereLine {
            title.append(NSAttributedString(string: "Aere  ", attributes: [
                .font: AereTheme.nsBodyFont(size: size, weight: .medium), .foregroundColor: ink,
            ]))
            title.append(NSAttributedString(string: AgentAttentionCaption.singleLine(aereLine, limit: 160), attributes: [
                .font: AereTheme.nsBodyFont(size: size),
                .foregroundColor: call.isFailure ? failedColor : ink,
            ]))
        } else {
            title.append(NSAttributedString(string: AgentPaneToolText.line(for: call), attributes: [
                .font: AereTheme.nsBodyFont(size: size),
                .foregroundColor: call.isFailure ? failedColor : ink,
            ]))
            // A command Aere read itself follows its sentence, faint (the agent's own words need no subtitle).
            if call.kind == "execute", call.summary == nil, let command = literal {
                title.append(NSAttributedString(string: "   " + AgentAttentionCaption.singleLine(command, limit: 160), attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: style.sized(11.5), weight: .regular), .foregroundColor: ink,
                ]))
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: title.length))
        header.attributedTitle = title
        header.setAccessibilityLabel(title.string.trimmingCharacters(in: .whitespaces))
        header.setAccessibilityValue(call.status.rawValue)
        tick()
        if isExpanded { showDetails() }
        needsDisplay = true
        needsLayout = true
    }

    /// Its seconds, once there are enough to say. (Not of one that waits for the person or never ran.)
    func tick(now: Date = Date()) {
        let seconds = [.waits, .refused].contains(call.tense) ? nil : call.began.map { Int((call.ended ?? (call.isOpen ? now : $0)).timeIntervalSince($0)) }
        let words = seconds.flatMap { Double($0) < AgentStepLine.clockFrom ? nil : AgentStepWords.clock($0) } ?? ""
        guard words != time.stringValue else { return }
        time.stringValue = words
        needsLayout = true
    }

    private func showDetails() {
        body.show(details())
        showMedia()
        guard let plan = call.plan else {
            planView?.removeFromSuperview()
            planView = nil
            return
        }
        let view = planView ?? AgentPaneMarkdownView(frame: .zero)
        view.showsAll = true
        if planView == nil {
            planView = view
            view.onOpenLink = { [weak self] url in self?.body.onOpenLink?(url) }
            addSubview(view)
        }
        view.style = style
        view.show(AgentPaneChat.displayText(plan))
        view.isHidden = !isExpanded
    }

    private func showMedia() {
        let items = AgentPaneMediaDesk.items(of: call)
        guard !items.isEmpty || mediaView != nil else { return }
        let view = mediaView ?? AgentPaneMediaView(frame: .zero)
        if mediaView == nil {
            mediaView = view
            view.onOpenLink = { [weak self] url in
                (self?.enclosingScrollView as? AgentPaneTranscriptView)?.onOpenLink?(url)
            }
            view.onHeightChange = { [weak self] in self?.needsLayout = true }
            addSubview(view)
        }
        view.isHidden = !isExpanded
        view.scale = style.scale
        view.show(items)
    }

    /// Input, output and file changes as mono text (a diff's lines in red / green).
    private func details() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let mono = NSFont.monospacedSystemFont(ofSize: style.sized(11.5), weight: .regular)
        func add(_ label: String, _ text: String, color: AereTheme.Swatch = .inkSecondary) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(NSAttributedString(string: label + "\n", attributes: [
                .font: AereTheme.nsBodyFont(size: style.sized(11.5), weight: .semibold), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ]))
            out.append(NSAttributedString(string: text, attributes: [.font: mono, .foregroundColor: color.nsColor]))
        }
        if let literal { add(call.kind == "execute" ? "Command" : "Step", literal) }
        // (Play-test) A shell step's input is its command again (shown above): left out.
        // (Security review N5, SEC-E3) Only when the input's command is exactly the one shown above: a command longer than
        // the title's 300 characters (or an input that isn't whole JSON) keeps its Input, which says when it is cut itself.
        let inputRepeatsCommand = call.kind == "execute" && literal.map { AgentPaneToolText.inputRepeats($0, detail: call.detail) } == true
        if call.plan != nil {
            let rest = AgentPanePlanText.rest(call)
            if !rest.isEmpty { add("Input", rest) }
        } else if let detail = call.detail, !detail.isEmpty, !inputRepeatsCommand {
            add("Input", AgentPaneToolText.shownInput(detail, limit: AgentPaneActivityRow.maxPartLength * 2))
        }
        if let output = call.output.map(AgentPaneToolText.withoutFences), !output.isEmpty {
            let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
            let shown = lines.prefix(24).joined(separator: "\n") + (lines.count > 24 ? "\n… \(lines.count - 24) more lines" : "")
            add("Output", String(shown.prefix(4000)))
        }
        for diff in call.diffs.prefix(4) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(NSAttributedString(string: (diff.path as NSString).lastPathComponent + "\n", attributes: [
                .font: AereTheme.nsBodyFont(size: style.sized(11.5), weight: .semibold), .foregroundColor: AereTheme.Swatch.ink.nsColor,
            ]))
            out.append(AgentPaneDiffText.render(diff, font: mono))
        }
        return out
    }

    @objc private func toggled() {
        guard hasDetails else { return }
        unfolding(body) {
            setExpanded(!isExpanded)
            onToggle?(isExpanded)
            onHeightChange?()
        }
    }

    /// Opens or folds the step without telling anyone (a remade row restoring the person's choice).
    func setExpanded(_ open: Bool) {
        guard open != isExpanded, !open || hasDetails else { return }
        isExpanded = open
        body.isHidden = !isExpanded
        planView?.isHidden = !isExpanded
        mediaView?.isHidden = !isExpanded
        if isExpanded { showDetails() }
        header.setAccessibilityValue(isExpanded ? "expanded" : call.status.rawValue)
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        var h = headerHeight
        if isExpanded { h += 4 + mediaHeight(width - 22) + planHeight(width - 22) + body.height(forWidth: width - 22) + 10 }
        return h
    }

    /// The pictures and the space under them.
    private func mediaHeight(_ width: CGFloat) -> CGFloat {
        guard let height = mediaView?.height(forWidth: width), height > 0 else { return 0 }
        return height + 8
    }

    /// The plan and the space under it.
    private func planHeight(_ width: CGFloat) -> CGFloat {
        planView.map { $0.height(forWidth: width) + (body.string.isEmpty ? 0 : style.blockGap) } ?? 0
    }

    override func layout() {
        super.layout()
        // The seconds stand right after the words, which are cut before them.
        let clock = time.stringValue.isEmpty ? 0 : ceil(time.attributedStringValue.size().width) + 6
        let room = bounds.width - (clock > 0 ? clock + 6 : 0)
        header.frame = NSRect(x: 0, y: 2, width: clock > 0 ? min(room, ceil(header.attributedTitle.size().width) + 6) : room, height: style.room(18))
        time.frame = NSRect(x: header.frame.maxX + 4, y: 3, width: clock, height: style.room(16))
        if isExpanded {
            let width = bounds.width - 22, media = mediaHeight(width), top = headerHeight + 6 + media, plan = planHeight(width)
            mediaView?.frame = NSRect(x: 10, y: headerHeight + 6, width: width, height: max(0, media - 8))
            planView?.frame = NSRect(x: 10, y: top, width: width, height: planView?.height(forWidth: width) ?? 0)
            body.frame = NSRect(x: 10, y: top + plan, width: width, height: body.height(forWidth: width))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, isExpanded else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = NSRect(x: 2, y: headerHeight + 1, width: bounds.width - 4, height: bounds.height - headerHeight - 3)
        AgentPaneStyle.drawField(ctx, box, radius: 10, dark: dark)
    }
}

/// A file change as text: removed lines red, added lines green-ish ink (codex sends a unified diff as `newText`).
@MainActor
enum AgentPaneDiffText {
    static func render(_ diff: AgentChatDiff, font: NSFont, maxLines: Int = 30) -> NSAttributedString {
        let added = NSColor(srgbRed: 0.18, green: 0.55, blue: 0.27, alpha: 1)
        let addedDark = NSColor(srgbRed: 0.55, green: 0.91, blue: 0.6, alpha: 1)
        let addColor = NSColor(name: nil) { AereTheme.Swatch.isDark($0) ? addedDark : added }
        var lines: [(String, NSColor)] = []
        let newLines = diff.newText.components(separatedBy: "\n")
        if diff.isPatch {
            for line in newLines {
                if line.hasPrefix("+") { lines.append((line, addColor)) }
                else if line.hasPrefix("-") { lines.append((line, AereTheme.Swatch.accent.nsColor)) }
                else if !line.isEmpty, !line.hasPrefix(" ") { lines.append((line, AereTheme.Swatch.inkSecondary.nsColor)) }
                else { lines.append((" " + line.dropFirst(), AereTheme.Swatch.inkSecondary.nsColor)) }
            }
        } else {
            let old = (diff.oldText ?? "").components(separatedBy: "\n")
            // Shared lines at the start and end are context; the middle is what changed.
            var start = 0
            while start < old.count, start < newLines.count, old[start] == newLines[start] { start += 1 }
            var endOld = old.count, endNew = newLines.count
            while endOld > start, endNew > start, old[endOld - 1] == newLines[endNew - 1] { endOld -= 1; endNew -= 1 }
            if diff.oldText != nil {
                for line in old[start..<endOld] { lines.append(("- " + line, AereTheme.Swatch.accent.nsColor)) }
            }
            for line in newLines[start..<endNew] { lines.append(("+ " + line, addColor)) }
        }
        let out = NSMutableAttributedString()
        for (i, line) in lines.prefix(maxLines).enumerated() {
            out.append(NSAttributedString(string: (i > 0 ? "\n" : "") + String(line.0.prefix(400)),
                                          attributes: [.font: font, .foregroundColor: line.1]))
        }
        if lines.count > maxLines {
            out.append(NSAttributedString(string: "\n… \(lines.count - maxLines) more lines",
                                          attributes: [.font: font, .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor]))
        }
        return out
    }
}

/// Thinking and tools between two pieces of answer: a header with what the steps did ("Ran 2 commands, read a file · 1:12") and, once
/// the person opens it, a trail of steps. While the agent is at them the one line under the chat is their header (`isInLine`).
final class AgentPaneActivityRow: AgentPaneRowView {
    let toggle = NSButton(title: "", target: nil, action: nil)
    /// The open trail (`aere.agentPane.activityDetails.<id>`, its value = every step as text).
    let details = FlippedView()
    private let thought = AgentPaneTextBlockView()
    private let moreLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11), swatch: .inkSecondary, selectable: false)
    private(set) var steps: [AgentPaneToolStepView] = []
    /// nil until the person clicks. Kept in `memory` too, so a remade row stays as the person left it.
    private var localExpanded: Bool?
    private var userExpanded: Bool? {
        get { memory?.activities[entry.id] ?? localExpanded }
        set { localExpanded = newValue; memory?.activities[entry.id] = newValue }
    }
    /// The transcript's memory of opened trails and steps (set right after the row is made).
    weak var memory: AgentPaneExpansionMemory? {
        didSet { apply(); onHeightChange?() }
    }
    /// Output and input are cut to this many characters per tool in the text of `details`.
    static let maxPartLength = 600
    /// Steps drawn (older ones are counted on one line).
    static let maxSteps = 60
    static let headerHeight: CGFloat = 22

    override init(entry: AgentPaneEntry) {
        super.init(entry: entry)
        toggle.isBordered = false
        toggle.alignment = .left
        toggle.target = self
        toggle.action = #selector(toggled)
        toggle.refusesFirstResponder = true
        ScribbleLabels.identify(toggle, Self.toggleID(entry.id), label: "Activity")
        ScribbleLabels.identify(details, "aere.agentPane.activityDetails.\(entry.id)", label: "Tool calls")
        details.setAccessibilityElement(true)
        details.setAccessibilityRole(.group)
        details.addSubview(thought)
        details.addSubview(moreLabel)
        [toggle, details].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func update(_ entry: AgentPaneEntry) { super.update(entry); apply() }

    var activity: AgentPaneActivity? {
        if case .activity(let value) = entry.kind { return value }
        return nil
    }

    var isExpanded: Bool { userExpanded ?? false }

    /// (Roomier project page) The passing note right by it opens these steps ("Fix the footer · 2 steps",
    /// `ProjectNoteLineRow.steps`): the row has no line of its own, and takes no room while they are folded.
    var isPartOfNote = false {
        didSet {
            guard isPartOfNote != oldValue else { return }
            let own = Self.toggleID(entry.id)
            ScribbleLabels.identify(toggle, isPartOfNote ? own + ".inNote" : own)
            showHead()
        }
    }
    /// The agent is at these steps: the line under the chat says which, and opens them.
    var isInLine = false { didSet { if isInLine != oldValue { showHead() } } }
    private func showHead() {
        toggle.isHidden = headHeight == 0
        needsLayout = true
        needsDisplay = true
    }
    static func toggleID(_ entry: Int) -> String { "aere.agentPane.activity.\(entry)" }
    private var headHeight: CGFloat { isPartOfNote || isInLine ? 0 : style.room(Self.headerHeight) }
    /// There is something to open.
    var hasTrail: Bool { stepCount > 0 || activity?.thought.isEmpty == false }

    /// The seconds of what still runs.
    func tick() { if isExpanded { for step in steps where step.call.isOpen { step.tick() } } }

    /// "2 steps" (after a note's words); what it did when that was no step ("Thought for 6 s").
    var shortTitle: String {
        guard let activity else { return "" }
        let count = activity.tools.count + activity.droppedTools
        return count == 0 ? activity.summary : "\(count) step\(count == 1 ? "" : "s")"
    }
    var stepCount: Int { activity.map { $0.tools.count + $0.droppedTools } ?? 0 }

    /// The person opened or folded the steps.
    func setOpen(_ open: Bool) {
        let was = isExpanded
        userExpanded = open
        guard open != was else { return }
        apply()
        onHeightChange?()
    }

    override func restyle() {
        super.restyle()
        steps.forEach { $0.style = style }
        moreLabel.font = AereTheme.nsBodyFont(size: style.sized(11))
        apply()
    }

    private func apply() {
        guard let activity else { return }
        let title = activity.summary
        let chevron = isExpanded ? "⌄  " : "›  "
        toggle.attributedTitle = NSAttributedString(string: chevron + title, attributes: [
            .font: AereTheme.nsBodyFont(size: style.stepSize),
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        toggle.setAccessibilityValue(isExpanded ? "expanded" : "collapsed")
        toggle.setAccessibilityLabel(title)
        details.isHidden = !isExpanded
        details.setAccessibilityValue(Self.describe(activity))
        guard isExpanded else { return }
        // Thought (first lines, italic).
        if activity.thought.isEmpty {
            thought.isHidden = true
        } else {
            thought.isHidden = false
            let seconds = activity.thoughtSeconds.map { "Thought for \($0) s" } ?? "Thinking"
            let thoughtFont = AereTheme.nsBodyFont(size: style.noteSize)
            let text = NSMutableAttributedString(string: seconds + "\n", attributes: [
                .font: AereTheme.nsBodyFont(size: style.noteSize, weight: .medium), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ])
            let body = AgentAttentionCaption.withoutMarks(AgentAttentionCaption.singleLine(activity.thought, limit: Self.maxPartLength))
            text.append(NSAttributedString(string: body, attributes: [
                .font: NSFont(descriptor: thoughtFont.fontDescriptor.withSymbolicTraits(.italic), size: style.noteSize) ?? thoughtFont,
                .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ]))
            thought.show(text)
        }
        // Steps (the newest `maxSteps`).
        let shown = Array(activity.tools.suffix(Self.maxSteps))
        let hidden = activity.droppedTools + (activity.tools.count - shown.count)
        moreLabel.isHidden = hidden == 0
        moreLabel.stringValue = "… \(hidden) earlier step\(hidden == 1 ? "" : "s")"
        var next: [AgentPaneToolStepView] = []
        for i in AgentStepWords.ordered(shown) {
            let call = shown[i]
            if let existing = steps.first(where: { $0.call.id == call.id }) {
                existing.update(call)
                next.append(existing)
            } else {
                let identifier = "aere.agentPane.tool.\(entry.id).\(i)"
                let step = AgentPaneToolStepView(call: call, identifier: identifier)
                step.style = style
                step.onHeightChange = { [weak self] in self?.onHeightChange?() }
                step.onToggle = { [weak self] open in
                    if open { self?.memory?.openSteps.insert(identifier) } else { self?.memory?.openSteps.remove(identifier) }
                }
                if memory?.openSteps.contains(identifier) == true { step.setExpanded(true) }
                details.addSubview(step)
                next.append(step)
            }
        }
        for old in steps where !next.contains(where: { $0 === old }) { old.removeFromSuperview() }
        steps = next
        details.needsDisplay = true
        needsLayout = true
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
            case _ where call.wasRefused: mark = "–"
            case .pending: mark = "○"
            case .inProgress: mark = "▸"
            case .completed: mark = "✓"
            case .failed: mark = call.isFailure ? "✗" : "–"
            }
            let kind = call.kind.isEmpty ? "tool" : call.kind
            // (Friendly steps) VoiceOver reads the step's sentence, then the call as sent.
            let literal = AgentPaneToolText.literal(for: call).map { "  (\($0))" } ?? ""
            lines.append("\(mark) \(AgentPaneToolText.line(for: call))\(literal)")
            if let plan = call.plan {
                lines.append("    plan: " + AgentAttentionCaption.singleLine(plan, limit: maxPartLength))
            }
            if let detail = call.detail, !detail.isEmpty {
                lines.append("    in:  " + AgentAttentionCaption.singleLine(detail, limit: maxPartLength))
            }
            if let output = call.output, !output.isEmpty {
                lines.append("    out: " + AgentAttentionCaption.singleLine(output, limit: maxPartLength))
            }
        }
        return lines.joined(separator: "\n")
    }

    @objc func toggled() { unfolding(details) { setOpen(!isExpanded) } }

    private let trailX: CGFloat = 7
    private var trailInset: CGFloat { style.room(style.kind == .side ? 22 : 28) }
    /// A helper's own steps stand under it.
    private func indent(_ step: AgentPaneToolStepView) -> CGFloat {
        step.call.helper.map { helper in steps.contains { $0.call.id == helper && $0 !== step } } == true ? style.room(20) : 0
    }

    private func detailsHeight(_ width: CGFloat) -> CGFloat {
        let inner = width - trailInset
        var h: CGFloat = 2
        if !thought.isHidden { h += thought.height(forWidth: inner) + 8 }
        if !moreLabel.isHidden { h += style.room(16) }
        for step in steps { h += step.height(forWidth: inner - indent(step)) + 4 }
        return h
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        var h = headHeight
        if isExpanded { h += detailsHeight(width) }
        return h
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        toggle.frame = NSRect(x: 0, y: 2, width: width, height: style.room(18))
        guard isExpanded else { return }
        let inner = width - trailInset
        details.frame = NSRect(x: 0, y: headHeight, width: width, height: detailsHeight(width))
        var y: CGFloat = 2
        if !thought.isHidden {
            let h = thought.height(forWidth: inner)
            thought.frame = NSRect(x: trailInset, y: y, width: inner, height: h)
            y += h + 8
        }
        if !moreLabel.isHidden {
            moreLabel.frame = NSRect(x: trailInset, y: y, width: inner, height: style.room(14))
            y += style.room(16)
        }
        for step in steps {
            let shift = indent(step), h = step.height(forWidth: inner - shift)
            step.frame = NSRect(x: trailInset + shift, y: y, width: inner - shift, height: h)
            y += h + 4
        }
        details.needsDisplay = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, isExpanded, !steps.isEmpty || !thought.isHidden else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let top = headHeight + 2
        let bottom = details.frame.maxY - 6
        // The trail: a plain rule.
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.move(to: CGPoint(x: trailX, y: top))
        ctx.addLine(to: CGPoint(x: trailX, y: bottom))
        ctx.strokePath()
        // A dot by a step that runs (a red ring) or failed (red).
        for step in steps where step.call.isFailure || step.call.runs {
            let center = CGPoint(x: trailX, y: details.frame.minY + step.frame.minY + style.room(11))
            let dot = CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9)
            ctx.setFillColor(style.ground.cgColor(dark: dark))
            ctx.fillEllipse(in: dot)
            if step.call.isFailure {
                ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.fillEllipse(in: dot.insetBy(dx: 0.5, dy: 0.5))
            } else {
                ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.setLineWidth(1.6)
                ctx.strokeEllipse(in: dot)
            }
        }
    }
}

// MARK: - The whole chat

/// The scrolling transcript.
final class AgentPaneTranscriptView: NSScrollView {
    private let document = FlippedView()
    /// One for every entry; those the reader hasn't come near are `AgentPaneWaitingRow`s, which aren't in the window.
    private(set) var rows: [AgentPaneRowView] = []
    private var heights: [CGFloat] = []
    /// Trails and steps the person opened or folded (kept when rows are made again for the same chat).
    let expansion = AgentPaneExpansionMemory()
    private(set) var shownChat: ObjectIdentifier?
    /// (AgentPaneMotion.swift)
    var isSettling = false
    var rowMotion: InkSettle?
    var chatFade: InkSettle?
    /// The pane is about to give it another height because of what is typed: the rows don't trail behind.
    var staysStill = false
    private(set) var cameAt: TimeInterval = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cameAt = CACurrentMediaTime()
    }

    private var beforeResize: AgentPaneRowsBefore?
    private var laidOutWidth: CGFloat = 0
    /// Row relayouts (tests: a chat isn't drawn twice).
    private(set) var measuredRows = 0
    /// The Aere working mark below the last row while a turn runs.
    let working = AgentPaneWorkingView(frame: .zero)
    /// Opens a link from an answer (the controller opens it in a new tab).
    var onOpenLink: ((URL) -> Void)?
    /// Opens a remote attachment chip (`attachment.isRemote`) from another Mac.
    var onPreviewFile: ((AgentPaneAttachment, AgentPaneFileChip) -> Void)?
    /// (Beta 60, a6 Option A) User pressed Reply on a message row (hover button or context menu).
    var onReply: ((AgentMessageReply) -> Void)?
    /// (Beta 60, a8 Option A) User pressed "View thread" inside an expanded resolved permission audit row.
    var onOpenThread: ((UUID) -> Void)?
    /// (a19 Option A) Resolves live status for a thread referenced inside a coordinator Ink Relay Capsule.
    var threadStatus: ((UUID) -> CoordinatorRelay.ThreadStatus)?
    /// (a19 Option A) Optional handler to dock a coordinator Ink Relay Capsule into a side drawer.
    var onDockRelayDrawer: ((Int, CoordinatorRelay.Run, [Int: AgentPaneCard], [Int: [Int]]) -> Void)?
    /// (a19 Option A) Fired whenever active relay capsules change so a docked side drawer stays in sync or clears.
    var onRelayRunsUpdated: (([Int: (run: CoordinatorRelay.Run, cards: [Int: AgentPaneCard], attached: [Int: [Int]])]) -> Void)?
    /// (a19 Option A) Whether consecutive coordinator note rows collapse into an Ink Relay Capsule.
    var collapsesRelays = true

    /// Expands or collapses original `AgentPaneActivityRow` / `AgentPaneAgentRow` entries attached to a relay.
    func toggleRelayAttached(_ entryIDs: [Int], open: Bool) {
        let targetSet = Set(entryIDs)
        guard !targetSet.isEmpty else { return }
        arranging {
            for (idx, row) in rows.enumerated() where targetSet.contains(row.entry.id) {
                if let step = row as? AgentPaneActivityRow { step.setOpen(open) }
                else if let answer = row as? AgentPaneAgentRow { answer.setOpen(open) }
                heights[idx] = row.height(forWidth: rowWidth)
            }
            place()
        }
    }

    /// Recomputes relay capsules without rebuilding transcript rows (e.g. when a thread's status changes).
    func refreshRelays() {
        guard !hidesRelays, collapsesRelays, !rows.isEmpty else { return }
        let width = rowWidth
        let beforeHeights = heights
        arranging {
            syncRelayCapsules(width: width)
            if heights != beforeHeights { place() }
        }
    }
    /// (2026-12-16) Where the shown chat works: its answers draw threads and pull requests as live links. Set it with
    /// `setLinkContext` (before a reload, the rows about to go aren't drawn again).
    private(set) var linkContext: AgentPaneLinkContext?

    func setLinkContext(_ context: AgentPaneLinkContext?, updatingRows: Bool) {
        guard context != linkContext else { return }
        linkContext = context
        guard updatingRows else { return }
        for case let agent as AgentPaneAgentRow in rows { agent.markdown.linkContext = context }
    }
    /// (Media in chats) Where the shown chat's pictures come from; nil: another Mac's chat. Set with `setLinkContext`.
    var mediaDesk: AgentPaneMediaDesk?
    /// (PR 4) A button of one of Aere's cards (the controller acts on it).
    var onCardAction: ((AgentPaneCard, String) -> Void)?
    /// Live artifacts in the shown chat's scope so coordinator `Needs you` question cards can link `a2` references.
    var questionArtifacts: (() -> [AgentQuestionArtifact])?
    /// (PR agent commands) Try again under "Your message wasn't sent" (nil: the link doesn't show).
    var onTryAgain: (() -> Void)?
    /// (Review) The one notice that shows Try again: the chat's newest unsent notice while it has failed (nil: none).
    var tryAgainNoticeID: Int? {
        didSet {
            guard oldValue != tryAgainNoticeID else { return }
            for case let notice as AgentPaneNoticeRow in rows { setTryAgain(notice) }
        }
    }

    private func setTryAgain(_ notice: AgentPaneNoticeRow) {
        let shows = onTryAgain != nil && notice.entry.id == tryAgainNoticeID
        guard shows != (notice.onTryAgain != nil) else { return }
        notice.onTryAgain = shows ? { [weak self] in self?.onTryAgain?() } : nil
        notice.onHeightChange?()
    }
    /// (2026-12-14) A question card answered in the person's own words.
    var onCardWords: ((AgentPaneCard, [String]) -> Void)?
    /// (2026-12-16) Notes between the coordinator and its threads that came just now, with the row whose line has them.
    var onNotes: (([ProjectNoteLine.Thread], ProjectNoteLineRow) -> Void)?
    static let inset: CGFloat = 16
    /// (2026-12-16, project page like Claude Projects) Where the rows go across a scroll view wider than them: the
    /// wheel works, and the scroller sits, in the margins too. Nil: the whole width, inset.
    var column: Column? { didSet { if column != oldValue { needsLayout = true } } }
    struct Column: Equatable { var x: CGFloat; var width: CGFloat }
    /// (2026-12-25, docs/features/cue-mascot.md) The bottom of the view that is free under the last line: Cue stands there, over
    /// the chat, and `behind` of it is under the edge he looks over. Further up the chat is read there too.
    private(set) var foot: CGFloat = 0
    /// How far the chat goes under the edge of the box: what shows round its corner is the chat, not a cut.
    static let behind: CGFloat = 6
    /// Where the chat ends when its end is in view.
    var restingEnd: CGFloat { frame.maxY - foot }

    func place(_ frame: NSRect, foot: CGFloat, behind: CGFloat) {
        if foot != self.foot {
            willResize()
            self.foot = foot
            needsLayout = true
        }
        if scrollerInsets.bottom != behind { scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: behind, right: 0) }
        isPlacing = true
        self.frame = frame
        isPlacing = false
    }
    private var isPlacing = false

    /// The chat scrolled or was laid out, or the person selects words: something else may be behind Cue, or under the pointer.
    var onWordsMoved: (() -> Void)?
    var onSelecting: (() -> Void)?

    /// (Not while its frame changes: what is round it isn't there yet. The layout says it.)
    @objc private func scrolled() {
        guard !isPlacing else { return }
        // (The person scrolled: back at the same height later, that place isn't what they read.)
        if !isArranging, let heldPlace, abs(heldPlace.y - contentView.bounds.minY) >= 0.5 { self.heldPlace = nil }
        makeNear()
        onWordsMoved?()
    }

    /// Whether something of the chat is in `rect` of `view`.
    func hasWords(in rect: NSRect, of view: NSView) -> Bool {
        guard !isHidden else { return false }
        let spot = document.convert(rect, from: view)
        return (!working.isHidden && working.frame.intersects(spot)) || rows.contains { row in
            !row.isHidden && row.frame.height > 0 && row.frame.intersects(spot) && document.convert(row.wordsRect, from: row).intersects(spot)
        }
    }

    /// (2026-12-22, roomier project page) How the rows are drawn and how far apart they are.
    var style = AgentPaneStyle.side {
        didSet {
            guard style != oldValue else { return }
            // (From beside a page to the Agents side and back, the same view goes on: with the words that were read.)
            let atEnd = isAtBottom || rows.isEmpty
            let reading = stillHeld ?? (atEnd ? nil : readingPlace())
            let follow = atEnd && reading == nil
            arranging {
                rows.forEach { $0.style = style }
                relayCapsules.values.forEach { $0.style = style }
                working.style = style
                joinSteps()
                let width = rowWidth
                heights = rows.indices.map { rowHeight(at: $0, width: width) }
                place()
                if follow { scrollToBottom() } else if let reading { scroll(to: reading) }
            }
            makeNear(atEnd: follow)
        }
    }
    /// The rows from top to bottom, by their place in `rows`: a note's line stands above the steps it opens, also those
    /// from before it.
    private var order: [Int] = []
    /// (a19 Option A) Active Ink Relay Capsule views keyed by the lead note row's entry id.
    private var relayCapsules: [Int: ProjectRelayCapsuleRow] = [:]
    /// Lead entry IDs last published to `onRelayRunsUpdated`, preserved across `reload` so a reloaded
    /// transcript with zero runs still publishes `[:]` and clears any docked drawer.
    private var lastPublishedRelayLeadIDs: Set<Int> = []

    private func relayCapsule(at index: Int) -> ProjectRelayCapsuleRow? {
        guard rows.indices.contains(index) else { return nil }
        return relayCapsules[rows[index].entry.id]
    }

    private func rowHeight(at index: Int, width: CGFloat) -> CGFloat {
        if let capsule = relayCapsule(at: index) { return capsule.height(forWidth: width) }
        return rows[index].height(forWidth: width)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        horizontalScrollElasticity = .none
        documentView = document
        working.isHidden = true
        working.onPress = { [weak self] in
            self?.liveRow?.toggled()
            self?.sayWhetherOpen()
        }
        document.addSubview(working)
        ScribbleLabels.identify(self, "aere.agentPane.transcript", label: "Conversation")
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
        // VoiceOver was turned on while the chat is open: it needs every row.
        voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.makeNear() }
        }
    }
    private var voiceOver: NSKeyValueObservation?

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var isAtBottom: Bool {
        let visible = contentView.documentVisibleRect
        return visible.maxY >= document.frame.height - 24
    }

    /// Another agent has the chat now: what it said so far stays where it is, and the line that says so comes in under it.
    func goesOn(as chat: ObjectIdentifier) { goesOnAs = chat }
    private var goesOnAs: ObjectIdentifier?

    /// Replaces every row (a different chat, or the same one trimmed / shown again: then opened trails stay open).
    func reload(_ entries: [AgentPaneEntry], chat: ObjectIdentifier? = nil) {
        let goesOn = chat != nil && chat == goesOnAs && chat != shownChat
        goesOnAs = nil
        // (Going back takes the line away: that fades.)
        if goesOn, !rows.isEmpty, entries.count > rows.count, let last = entries.indices.last(where: { AgentPickUpRow.isPickUp(entries[$0]) }),
           last >= rows.count {
            shownChat = chat
            reload(Array(entries[..<last]), chat: chat)
            return apply(entries, changed: IndexSet(integersIn: last..<entries.count))
        }
        let leaving = chat == shownChat ? nil : chatLeaving()
        defer { if let leaving { fade(leaving) } }
        if chat != shownChat { expansion.clear() }
        drawn = chat == nil || chat != shownChat ? [:] : heightsNow()
        shownChat = chat
        isReloading = true
        arranging {
            rows.forEach { $0.removeFromSuperview() }
            relayCapsules.values.forEach { $0.removeFromSuperview() }
            relayCapsules = [:]
            rows = []
            heights = []
        }
        apply(entries, changed: IndexSet(integersIn: 0..<entries.count))
        isReloading = false
        drawn = [:]
    }
    /// While the same chat comes in again: how high its rows were, so that someone who reads further up finds their place.
    private var drawn: [Int: (entry: AgentPaneEntry, known: AgentPaneWaitingRow.Known)] = [:]

    private func heightsNow() -> [Int: (entry: AgentPaneEntry, known: AgentPaneWaitingRow.Known)] {
        let width = rowWidth
        var now: [Int: (entry: AgentPaneEntry, known: AgentPaneWaitingRow.Known)] = [:]
        for (row, height) in zip(rows, heights) { now[row.entry.id] = (row.entry, .init(width: width, style: style, height: height)) }
        return now
    }
    private var isReloading = false

    /// Updates the rows at `changed` (appending new ones) and moves the rest.
    func apply(_ entries: [AgentPaneEntry], changed: IndexSet) {
        if !isReloading, gains(entries, changed: changed) { settling { update(entries, changed: changed) } } else { update(entries, changed: changed) }
    }

    private func update(_ entries: [AgentPaneEntry], changed: IndexSet) {
        var follow = false
        arranging { follow = arrange(entries, changed: changed) }
        makeNear(atEnd: follow)
    }

    /// Returns whether the end stays in view.
    private func arrange(_ entries: [AgentPaneEntry], changed: IndexSet) -> Bool {
        // (Demo feedback 2026-12-12) A message the person just sent always brings the view down to it, even when an
        // opened tool step above had scrolled the bottom out of view.
        let sentNow = changed.contains { index in
            guard index >= rows.count, index < entries.count, case .user = entries[index].kind else { return false }
            // (Nobody sent Aere's note or another agent's message: they don't move the view.)
            // (Review) Nor does a forward: the person didn't send it from here.
            return !isNote(entries[index]) && entries[index].from != AgentPaneChat.forwardedSource && !hides(entries[index])
        }
        // (Review) "Started by …" only for the chat's real first message: none once earlier ones were trimmed away.
        firstMessage = entries.firstIndex { if case .user = $0.kind { true } else { false } }.flatMap { first in
            entries[..<first].contains { entry in
                guard case .notice(let text, _) = entry.kind else { return false }
                return text.hasPrefix(AgentPaneChat.trimmedNotePrefix) || ProjectChatStore.isTrimmedNotice(text)
                    || text.hasPrefix(RemoteChatView.cutNotePrefix)
            } ? nil : first
        }
        if entries.count != rows.count || changed.contains(where: { entries.indices.contains($0) && isNote(entries[$0]) }) { folded = hidesRelays ? [] : ProjectNoteLine.foldedAnswers(entries) }
        let known = rows.count
        var notesChanged = false
        var stepsChanged = false
        let follow = isAtBottom || rows.isEmpty || sentNow
        let width = rowWidth
        // (A chat that comes in: `makeNear` makes the rows it needs. A row or two that arrive are made here.)
        let waits = isReloading || entries.count - known > Self.fewestMade
        let held = follow || isReloading ? nil : rowInView()
        for index in changed.sorted() where index < entries.count {
            let entry = entries[index]
            if index >= rows.count || isNote(entry) { notesChanged = true }
            if case .activity = entry.kind { stepsChanged = true }
            if index < rows.count, let waiting = rows[index] as? AgentPaneWaitingRow {
                // (As it was: it keeps the height it is known to have.)
                if waiting.entry == entry, waiting.isStart == (hides(entry) && index == firstMessage), waiting.isPartOfNote == folded.contains(entry.id) { continue }
                rows[index] = waitingRow(entry, at: index)
            } else if index < rows.count, sameRow(rows[index].entry, entry) {
                rows[index].update(entry)
            } else if index < rows.count {
                rows[index].removeFromSuperview()
                rows[index] = makeRow(entry, before: index)
            } else {
                while rows.count < index {
                    let row = waits ? waitingRow(entries[rows.count], at: rows.count) : makeRow(entries[rows.count])
                    (row as? AgentPaneRelayRow)?.isStart = rows.count == firstMessage
                    rows.append(row)
                    heights.append(row.height(forWidth: width))
                }
                rows.append(waits ? waitingRow(entry, at: index) : makeRow(entry))
                heights.append(0)
            }
            (rows[index] as? AgentPaneRelayRow)?.isStart = index == firstMessage
            heights[index] = rows[index].height(forWidth: width)
            measuredRows += 1
        }
        namePickUps(in: entries)
        let arrived = notesChanged ? layOutNotes(entries, width: width, from: known) : []
        if notesChanged || stepsChanged || order.count != rows.count { joinSteps() }
        syncReplyTargets()
        place()
        if follow { scrollToBottom() } else if let held { keep(held) }
        guard !isReloading else { return follow }
        for (threads, row) in arrived { onNotes?(threads, row) }
        for case let row as AgentPickUpRow in rows.dropFirst(known) where !row.entry.isReplayed {
            row.layoutSubtreeIfNeeded()
            row.reveal()
        }
        return follow
    }

    // MARK: Only what is near is made

    /// The answers the passing notes open (`ProjectNoteLine.foldedAnswers`).
    private var folded: Set<Int> = []
    /// The place in `rows` of the chat's real first message, whose row says "Started by …".
    private var firstMessage: Int?
    /// A chat's last rows are always made (it has no size yet when it comes in).
    static let fewestMade = 12
    /// Rows, heights and places are being changed: what is near is looked at once they fit together again.
    private var isArranging = false

    private func arranging(_ change: () -> Void) {
        let was = isArranging
        isArranging = true
        change()
        isArranging = was
    }

    private func waitingRow(_ entry: AgentPaneEntry, at index: Int) -> AgentPaneWaitingRow {
        let before = drawn[entry.id]
        var isOpen = false
        let isFolded = folded.contains(entry.id)
        if case .activity = entry.kind { isOpen = expansion.activities[entry.id] ?? false }
        if isFolded { isOpen = expansion.activities[entry.id] ?? false }
        let row = AgentPaneWaitingRow(entry: entry, isNote: isNote(entry), isHidden: hides(entry),
                                      isStart: index == firstMessage, isOpen: isOpen, isPartOfNote: isFolded, known: before?.entry == entry ? before?.known : nil)
        row.style = style
        return row
    }

    /// Makes the rows in view and close to it, so that they are there before they scroll in. What is in view stays where it is
    /// (`atEnd`: the end does) while rows above it turn out higher or lower than they were taken for.
    private func makeNear(atEnd: Bool = false) {
        guard !isArranging else { return }
        arranging {
            while true {
                let near = waitingNear()
                guard !near.isEmpty else { break }
                // (A place that is held can be under the chat's end for now: the row in view isn't it then.)
                let reading = atEnd ? nil : stillHeld
                let held = atEnd || reading != nil ? nil : rowInView()
                make(near)
                place()
                if atEnd { scrollToBottom() } else if let reading { scroll(to: reading) } else if let held { keep(held) }
            }
        }
    }

    private func waitingNear() -> IndexSet {
        var near = IndexSet()
        let visible = contentView.documentVisibleRect
        let from = visible.minY - visible.height * 0.75, to = visible.maxY + visible.height * 0.75
        // (VoiceOver goes through the rows without scrolling to them first.)
        let all = NSWorkspace.shared.isVoiceOverEnabled
        for (index, row) in rows.enumerated() {
            guard let waiting = row as? AgentPaneWaitingRow, !near.contains(index) else { continue }
            // (One that took no room before, as part of a line above, can have its own now. What shows nothing isn't looked for.)
            guard all || index >= rows.count - Self.fewestMade || !waiting.isNothing && row.frame.maxY >= from && row.frame.minY <= to else { continue }
            // The notes and steps next to each other share a line: all of them or none.
            var first = index, last = index
            if sharesLine(index) {
                while first > 0, sharesLine(first - 1) { first -= 1 }
                while last + 1 < rows.count, sharesLine(last + 1) { last += 1 }
            }
            for index in first...last where rows[index] is AgentPaneWaitingRow { near.insert(index) }
        }
        return near
    }

    private func sharesLine(_ index: Int) -> Bool {
        switch rows[index] {
        case let waiting as AgentPaneWaitingRow: waiting.sharesLine
        case let relay as AgentPaneRelayRow: relay.line == nil
        case is ProjectNoteLineRow, is AgentPaneActivityRow, is AgentPanePermissionHistoryRow: true
        case let answer as AgentPaneAgentRow: folded.contains(answer.entry.id)
        default: false
        }
    }

    private func make(_ indexes: IndexSet) {
        let width = rowWidth
        var hasNotes = false, hasPickUps = false
        for index in indexes {
            let row = makeRow(rows[index].entry, before: index)
            (row as? AgentPaneRelayRow)?.isStart = index == firstMessage
            rows[index] = row
            heights[index] = row.height(forWidth: width)
            if row is ProjectNoteLineRow { hasNotes = true }
            if row is AgentPickUpRow { hasPickUps = true }
        }
        if hasPickUps { namePickUps(in: rows.map(\.entry)) }
        if hasNotes { _ = layOutNotes(rows.map(\.entry), width: width, from: rows.count) }
        joinSteps()
        syncReplyTargets()
    }

    /// Marks ink tethers as trimmed (non-navigable) whenever their target entry is absent or hidden.
    private func syncReplyTargets() {
        var visibleIDs = Set<Int>()
        for row in rows where !row.isHidden { visibleIDs.insert(row.entry.id) }
        for case let userRow as AgentPaneUserRow in rows {
            if let targetID = userRow.replyTargetID {
                userRow.setTargetAvailable(targetID >= 0 && visibleIDs.contains(targetID))
            }
        }
    }

    /// Gives each "Codex picks up" line that is made its agents.
    private func namePickUps(in entries: [AgentPaneEntry]) {
        for (index, agents) in AgentPickUpRow.agents(in: entries, now: agentName) where index < rows.count {
            (rows[index] as? AgentPickUpRow)?.agents = agents
        }
    }

    /// The first made row in view (a jump far up: whatever is at the top), and how far above the top it begins.
    private func rowInView() -> (index: Int, above: CGFloat, share: CGFloat?)? {
        let visible = contentView.documentVisibleRect
        var top: Int?
        for index in order.count == rows.count ? order : Array(rows.indices) where heights[index] > 0 && rows[index].frame.maxY > visible.minY {
            if rows[index].frame.minY >= visible.maxY { break }
            if !(rows[index] is AgentPaneWaitingRow) { return (index, visible.minY - rows[index].frame.minY, nil) }
            top = top ?? index
        }
        return top.map { index in
            let above = visible.minY - rows[index].frame.minY
            return (index, above, above > 0 ? above / heights[index] : nil)
        }
    }

    private func keep(_ held: (index: Int, above: CGFloat, share: CGFloat?)) {
        let was = contentView.bounds.minY, row = rows[held.index].frame
        // (Pulled past the top: it goes back by itself.)
        guard was >= 0 else { return }
        let y = min(max(0, row.minY + (held.share.map { $0 * row.height } ?? held.above)), max(0, document.frame.height - contentSize.height))
        guard abs(y - was) > 0.01 else { return }
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: y))
        reflectScrolledClipView(contentView)
        if let place = heldPlace, let row = place.row, abs(place.y - was) < 0.5 {
            heldPlace?.y = contentView.bounds.minY
            heldPlace?.rowY = row.frame.minY
        }
    }

    /// Gives each note row its line (or none, when a line above has it), and the threads of the entries from `known` on.
    private func layOutNotes(_ entries: [AgentPaneEntry], width: CGFloat, from known: Int) -> [([ProjectNoteLine.Thread], ProjectNoteLineRow)] {
        guard rows.contains(where: { $0 is ProjectNoteLineRow }) else { return [] }
        let lines = ProjectNoteLine.lines(entries) { [project = linkContext?.projectID] in project.map(AgentPaneThreadRefs.threads) ?? [:] }
        var arrived: [([ProjectNoteLine.Thread], ProjectNoteLineRow)] = []
        for (index, row) in rows.enumerated() {
            guard let row = row as? ProjectNoteLineRow else { continue }
            let line = lines[index]
            if row.line != line {
                row.line = line
                heights[index] = row.height(forWidth: width)
            }
            let new = (line?.threads ?? []).filter { thread in
                line?.kind != .caughtUp && entries[min(known, entries.count)...].contains { $0.id == thread.entry }
            }
            if !new.isEmpty { arrived.append((new, row)) }
        }
        return arrived
    }

    /// (Roomier project page) One grey line per answer: the steps next to a passing note are opened from its line, and
    /// "Stopped." right under the person's message stands with it.
    private func joinSteps() {
        order = Array(rows.indices)
        let width = rowWidth
        var run: [Int] = []
        let live = liveIndex
        for (index, row) in rows.enumerated() {
            guard let step = row as? AgentPaneActivityRow, step.isInLine != (index == live) || index == live && step.isPartOfNote else { continue }
            step.isInLine = index == live
            if step.isInLine { step.isPartOfNote = false }
            heights[index] = step.height(forWidth: width)
        }
        liveRow = live.flatMap { rows[$0] as? AgentPaneActivityRow }
        sayWhetherOpen()
        // (2026-12-29) A turn whose answer is folded: the first line of what it is about has its steps, until a card comes, and all it wrote.
        var first: ProjectNoteLineRow?, owner: ProjectNoteLineRow?
        var ownsSteps = false, passedFolded = false
        var held: [(line: ProjectNoteLineRow, steps: [AgentPaneActivityRow], answers: [AgentPaneAgentRow])] = []
        func hold(_ step: AgentPaneActivityRow? = nil, _ answer: AgentPaneAgentRow? = nil, by line: ProjectNoteLineRow) {
            if held.last?.line !== line { held.append((line, [], [])) }
            if let step { held[held.count - 1].steps.append(step) }
            if let answer { held[held.count - 1].answers.append(answer) }
        }
        func close() {
            defer { run = [] }
            let lead = run.first { (rows[$0] as? ProjectNoteLineRow)?.line != nil }
            let steps = run.compactMap { rows[$0] as? AgentPaneActivityRow }
            for index in run {
                if let step = rows[index] as? AgentPaneActivityRow, step.isPartOfNote != (lead != nil) {
                    step.isPartOfNote = lead != nil
                    heights[index] = step.height(forWidth: width)
                } else if let note = rows[index] as? ProjectNoteLineRow {
                    note.showSteps(index == lead ? steps : [])
                }
            }
            guard let lead, let first = run.first, first != lead else { return }
            order.replaceSubrange(first...lead, with: [lead] + Array(first..<lead))
        }
        var above: AgentPaneRowView?
        for (index, row) in rows.enumerated() {
            if case .user = row.entry.kind {
                let note = row as? ProjectNoteLineRow
                owner = note != nil && row.entry.foldsAnswer ? (note?.line == nil ? first : note) : nil
                ownsSteps = owner != nil
            }
            switch row {
            // (What the agent is at belongs to the line under the chat; once it is over it joins the note.)
            case is AgentPaneActivityRow where index == live: close()
            case let note as ProjectNoteLineRow:
                if let line = note.line {
                    // (The next note's, after a folded turn.)
                    if passedFolded { close() }
                    passedFolded = false
                    if first == nil, !line.isOutgoing { first = note }
                }
                run.append(index)
                if note.entry.from == AgentPaneChat.aereNoteSource {
                    first = nil
                    passedFolded = owner != nil
                }
            case let step as AgentPaneActivityRow:
                guard ownsSteps, let owner else { run.append(index); break }
                hold(step, by: owner)
                if !step.isPartOfNote {
                    step.isPartOfNote = true
                    heights[index] = step.height(forWidth: width)
                }
            case let answer as AgentPaneAgentRow where folded.contains(answer.entry.id):
                // (Its line can still wait to be made.)
                if let owner { hold(nil, answer, by: owner) }
                if !answer.isPartOfNote {
                    answer.isPartOfNote = true
                    heights[index] = answer.height(forWidth: width)
                }
            case let answer as AgentPaneAgentRow where answer.isPartOfNote:
                // (It stands by itself now: `ProjectInbox.tellWhatIsOwed`.)
                answer.isPartOfNote = false
                heights[index] = answer.height(forWidth: width)
                close()
                first = nil
                ownsSteps = false
            case let relay as AgentPaneRelayRow where relay.line == nil: continue
            case let waiting as AgentPaneWaitingRow where waiting.isNothing: continue
            default:
                close()
                first = nil
                ownsSteps = false
            }
            if let notice = row as? AgentPaneNoticeRow {
                let isUnder = !notice.isProblem && !notice.isSavedSteps && above.map { Self.kind(of: $0) == .person } ?? false
                if notice.isUnderMessage != isUnder {
                    notice.isUnderMessage = isUnder
                    heights[index] = notice.height(forWidth: width)
                }
            }
            above = row
        }
        close()
        for (line, steps, answers) in held { line.showSteps(line.steps + steps, line.answers + answers) }
        // (Beta 60, a8 Option A) Consecutive resolved permission history entries collapse into a single Whisper Fold Line.
        var permRun: [AgentPanePermissionHistoryRow] = []
        var permItems: [PermissionHistory.Item] = []
        func closePermRun() {
            guard !permRun.isEmpty else { return }
            defer { permRun = []; permItems = [] }
            let lead = permRun[0]
            if lead.isFoldedIntoGroup {
                lead.isFoldedIntoGroup = false
            }
            lead.group = permItems
            if let leadIndex = rows.firstIndex(where: { $0 === lead }) {
                heights[leadIndex] = lead.height(forWidth: width)
            }
            for other in permRun.dropFirst() {
                if !other.isFoldedIntoGroup {
                    other.isFoldedIntoGroup = true
                }
                if let otherIndex = rows.firstIndex(where: { $0 === other }) {
                    heights[otherIndex] = 0
                }
            }
        }
        for row in rows {
            switch row {
            case let perm as AgentPanePermissionHistoryRow:
                guard let item = AgentPanePermissionHistoryRow.item(for: perm.entry) else {
                    closePermRun()
                    continue
                }
                if let prev = permItems.last, !PermissionHistory.shouldFold(item, with: prev) {
                    closePermRun()
                }
                permRun.append(perm)
                permItems.append(item)
            case let relay as AgentPaneRelayRow where relay.line == nil:
                continue
            case let waiting as AgentPaneWaitingRow where waiting.isNothing:
                continue
            default:
                closePermRun()
            }
        }
        closePermRun()
        syncRelayCapsules(width: width)
    }

    /// (a19 Option A) Collapses consecutive coordinator `ProjectNoteLineRow`s into calm Ink Relay Capsules.
    private func syncRelayCapsules(width: CGFloat) {
        // Restore previously folded note rows before recomputing runs so breaks/updates unfold cleanly.
        for (index, row) in rows.enumerated() {
            if let note = row as? ProjectNoteLineRow, note.isFoldedIntoRelay {
                note.isFoldedIntoRelay = false
                heights[index] = note.height(forWidth: width)
            }
        }
        guard !hidesRelays, collapsesRelays, !rows.isEmpty else {
            relayCapsules.values.forEach { $0.removeFromSuperview() }
            relayCapsules = [:]
            if !lastPublishedRelayLeadIDs.isEmpty {
                lastPublishedRelayLeadIDs = []
                onRelayRunsUpdated?([:])
            }
            return
        }

        let visualOrder = order.count == rows.count ? order : Array(rows.indices)
        let projectScope = linkContext?.projectID?.uuidString
        var extracted: [Int: [CoordinatorRelay.Handoff]] = [:]
        var cardsByHandoffID: [Int: AgentPaneCard] = [:]
        var attachedEntriesByHandoffID: [Int: [Int]] = [:]
        var stepsByNoteEntryID: [Int: [AgentPaneActivityRow]] = [:]
        var answersByNoteEntryID: [Int: [AgentPaneAgentRow]] = [:]

        // First record each note row's real attached Activity/Answer rows so raw events preserve them.
        for index in visualOrder {
            guard let note = rows[index] as? ProjectNoteLineRow else { continue }
            if !note.steps.isEmpty { stepsByNoteEntryID[note.entry.id] = note.steps }
            if !note.answers.isEmpty { answersByNoteEntryID[note.entry.id] = note.answers }
        }

        // Extract from the RAW entry (`ProjectNoteLine.note(of:)`) instead of the lossy pre-merged
        // `note.line` so repeated same-kind reports from the same thread are never overwritten and
        // every event keeps its real transcript entry ID and order.
        for index in visualOrder {
            guard let note = rows[index] as? ProjectNoteLineRow,
                  let rawLine = ProjectNoteLine.note(of: note.entry) else { continue }
            // Skip Aere's duplicate `caughtUp` notice when `ProjectNoteLine.lines` already folded it.
            if rawLine.kind == .caughtUp, note.line == nil { continue }

            let attachedSteps = stepsByNoteEntryID[note.entry.id] ?? note.steps
            let attachedAnswers = answersByNoteEntryID[note.entry.id] ?? note.answers
            let attachedEntryIDs = attachedSteps.map(\.entry.id) + attachedAnswers.map(\.entry.id)
            let stepCount = attachedSteps.reduce(0) { $0 + $1.stepCount }
            let replyCount = attachedAnswers.count
            let metaParts = [
                stepCount > 0 ? "\(stepCount) step\(stepCount == 1 ? "" : "s")" : nil,
                replyCount > 0 ? (replyCount == 1 ? "reply" : "\(replyCount) replies") : nil,
            ].compactMap { $0 }
            let meta = metaParts.joined(separator: ", ")
            let foldedReplies = attachedAnswers.compactMap { row -> String? in
                guard case .agent(let text) = row.entry.kind else { return nil }
                return text
            }
            let foldedSteps = attachedSteps.compactMap { stepRow -> String? in
                guard let activity = stepRow.activity else { return nil }
                let titles = activity.tools.map(\.title).filter { !$0.isEmpty }
                if !titles.isEmpty { return titles.joined(separator: ", ") }
                return activity.summary
            }
            let direction: CoordinatorRelay.Direction = rawLine.isOutgoing ? .outgoing : .incoming
            let verb: String
            let outcome: CoordinatorRelay.ThreadStatus
            switch rawLine.kind {
            case .started: verb = "Started"; outcome = .done
            case .asked: verb = rawLine.threads.allSatisfy(\.label.isEmpty) ? "Wrote to" : "Asked"; outcome = .done
            case .forwarded: verb = "Forwarded"; outcome = .done
            case .caughtUp: verb = "Caught up on"; outcome = .done
            case .ended(let how):
                verb = ""
                if how == "Failed" { outcome = .failed }
                else if how == ProjectNoteLine.stuck { outcome = .stuck }
                else { outcome = .done }
            case .reported, .wrote, .told: verb = ""; outcome = .done
            }

            if rawLine.threads.isEmpty {
                let id = CoordinatorRelay.stableHandoffID(entryID: note.entry.id, offset: 0)
                if !attachedEntryIDs.isEmpty { attachedEntriesByHandoffID[id] = attachedEntryIDs }
                extracted[index] = [CoordinatorRelay.Handoff(
                    id: id,
                    entryID: note.entry.id,
                    direction: direction,
                    threadID: nil,
                    projectScope: projectScope,
                    label: "",
                    title: rawLine.kind == .caughtUp ? "its threads" : "Thread",
                    verb: verb,
                    detail: "",
                    meta: meta,
                    foldedReplies: foldedReplies,
                    foldedSteps: foldedSteps,
                    outcomeStatus: outcome
                )]
            } else {
                // Keep any resolved card metadata from `note.line` when matching by label.
                let resolvedByLabel: [String: ProjectNoteLine.Thread] = Dictionary(
                    (note.line?.threads ?? []).compactMap { t in t.label.isEmpty ? nil : (t.label, t) },
                    uniquingKeysWith: { first, _ in first }
                )
                extracted[index] = rawLine.threads.enumerated().map { offset, rawThread in
                    let id = CoordinatorRelay.stableHandoffID(entryID: note.entry.id, offset: offset)
                    let card = rawThread.card ?? resolvedByLabel[rawThread.label]?.card
                    if let card { cardsByHandoffID[id] = card }
                    if offset == 0, !attachedEntryIDs.isEmpty {
                        attachedEntriesByHandoffID[id] = attachedEntryIDs
                    }
                    let title = rawThread.plainName.isEmpty ? (resolvedByLabel[rawThread.label]?.plainName ?? rawThread.label) : rawThread.plainName
                    let detail: String
                    let trimmed = rawThread.words.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        detail = trimmed
                    } else if case .ended(let how) = rawLine.kind {
                        detail = how
                    } else {
                        detail = ""
                    }
                    return CoordinatorRelay.Handoff(
                        id: id,
                        entryID: note.entry.id,
                        direction: direction,
                        threadID: card?.noteThread,
                        projectScope: projectScope,
                        label: rawThread.label,
                        title: title,
                        verb: verb,
                        detail: detail,
                        meta: offset == 0 ? meta : "",
                        foldedReplies: offset == 0 ? foldedReplies : [],
                        foldedSteps: offset == 0 ? foldedSteps : [],
                        outcomeStatus: outcome
                    )
                }
            }
        }

        let segments = CoordinatorRelay.segment(
            visualOrder,
            minimumRun: CoordinatorRelay.defaultMinimumRun,
            handoffs: { extracted[$0] ?? [] },
            isTransparent: { index in
                let row = rows[index]
                if let note = row as? ProjectNoteLineRow { return note.line == nil }
                if let step = row as? AgentPaneActivityRow { return step.isPartOfNote }
                if let agent = row as? AgentPaneAgentRow { return agent.isPartOfNote }
                if let relay = row as? AgentPaneRelayRow { return relay.line == nil }
                if let waiting = row as? AgentPaneWaitingRow { return waiting.isNothing }
                return false
            },
            resolveStatus: { handoff in
                guard let tid = handoff.threadID else { return .done }
                return threadStatus?(tid) ?? .done
            },
            isCoordinatorActive: !working.isHidden
        )

        var activeLeadIDs = Set<Int>()
        var activeRuns: [Int: (run: CoordinatorRelay.Run, cards: [Int: AgentPaneCard], attached: [Int: [Int]])] = [:]
        var anyRunChanged = false
        for segment in segments {
            guard case .run(let positions, let run) = segment, let firstPos = positions.first else { continue }
            let rowIndices = positions.map { visualOrder[$0] }
            let leadIndex = visualOrder[firstPos]
            let leadRow = rows[leadIndex]
            let leadEntryID = leadRow.entry.id
            activeLeadIDs.insert(leadEntryID)

            var totalSteps = 0
            var totalReplies = 0
            for idx in rowIndices {
                guard let note = rows[idx] as? ProjectNoteLineRow else { continue }
                note.isFoldedIntoRelay = true
                heights[idx] = 0
                totalSteps += note.steps.reduce(0) { $0 + $1.stepCount }
                totalReplies += note.answers.count
            }
            let footerParts = [
                totalSteps > 0 ? "\(totalSteps) step\(totalSteps == 1 ? "" : "s")" : nil,
                totalReplies > 0 ? "\(totalReplies) \(totalReplies == 1 ? "reply" : "replies")" : nil,
            ].compactMap { $0 }
            let foldedText = footerParts.isEmpty ? "" : "Folded: " + footerParts.joined(separator: ", ")

            let runCards = run.handoffs.reduce(into: [Int: AgentPaneCard]()) { acc, handoff in
                if let card = cardsByHandoffID[handoff.id] { acc[handoff.id] = card }
            }
            let runAttached = run.handoffs.reduce(into: [Int: [Int]]()) { acc, handoff in
                if let ids = attachedEntriesByHandoffID[handoff.id] { acc[handoff.id] = ids }
            }
            activeRuns[leadEntryID] = (run, runCards, runAttached)

            let capsule: ProjectRelayCapsuleRow
            if let existing = relayCapsules[leadEntryID] {
                capsule = existing
            } else {
                capsule = ProjectRelayCapsuleRow(entry: leadRow.entry)
                capsule.onHeightChange = { [weak self, weak capsule] in
                    guard let self, let capsule,
                          let index = self.rows.firstIndex(where: { $0.entry.id == leadEntryID }) else { return }
                    let isAbove = capsule.frame.maxY <= self.contentView.bounds.minY
                    let follow = self.isAtBottom && (index == self.rows.count - 1 || isAbove)
                    let held = isAbove && !follow ? self.rowInView() : nil
                    self.heights[index] = capsule.height(forWidth: self.rowWidth)
                    self.arranging {
                        self.place()
                        if follow { self.scrollToBottom() } else if let held { self.keep(held) }
                    }
                    self.makeNear(atEnd: follow)
                }
                document.addSubview(capsule, positioned: .below, relativeTo: working)
                relayCapsules[leadEntryID] = capsule
                anyRunChanged = true
            }
            capsule.style = style
            if capsule.memory !== expansion { capsule.memory = expansion }
            capsule.onOpenThread = { [weak self] tid in self?.onOpenThread?(tid) }
            capsule.onOpenCard = { [weak self] card in self?.onCardAction?(card, "open") }
            capsule.onToggleAttached = { [weak self] entryIDs, open in
                self?.toggleRelayAttached(entryIDs, open: open)
            }
            capsule.onDockDrawer = onDockRelayDrawer.map { handler in { leadID, run, cards, attached in handler(leadID, run, cards, attached) } }
            let runChanged = capsule.run != run
                || capsule.cardsByHandoffID != runCards
                || capsule.attachedEntriesByHandoffID != runAttached
                || capsule.foldedStepsText != foldedText
            capsule.update(
                run: run,
                cardsByHandoffID: runCards,
                attachedEntriesByHandoffID: runAttached,
                foldedStepsText: foldedText
            )
            if runChanged { anyRunChanged = true }
            heights[leadIndex] = capsule.height(forWidth: width)
        }

        var removedAny = false
        for (entryID, capsule) in relayCapsules where !activeLeadIDs.contains(entryID) {
            capsule.removeFromSuperview()
            relayCapsules.removeValue(forKey: entryID)
            removedAny = true
        }
        if anyRunChanged || removedAny || activeLeadIDs != lastPublishedRelayLeadIDs {
            lastPublishedRelayLeadIDs = activeLeadIDs
            onRelayRunsUpdated?(activeRuns)
        }
    }

    /// The steps the agent is at: the last thing in the chat while the working line shows.
    private(set) weak var liveRow: AgentPaneActivityRow?
    private var liveIndex: Int? {
        guard !working.isHidden else { return nil }
        let last = rows.indices.last { index in
            switch rows[index] {
            case let relay as AgentPaneRelayRow: relay.line != nil
            case let waiting as AgentPaneWaitingRow: !waiting.isNothing
            default: true
            }
        }
        return last.flatMap { (rows[$0] as? AgentPaneActivityRow)?.activity?.isRunning == true ? $0 : nil }
    }

    private func sayWhetherOpen() { working.stepsAreOpen = liveRow.flatMap { $0.hasTrail ? $0.isExpanded : nil } }

    private static func kind(of row: AgentPaneRowView) -> AgentPaneStyle.Part {
        switch row {
        case let waiting as AgentPaneWaitingRow: waiting.part
        case let user as AgentPaneUserRow: user.isFromAgent ? .card : .person
        case is ProjectNoteLineRow, is AgentPaneActivityRow, is AgentPickUpRow, is AgentProjectChangeRow, is AgentPanePermissionHistoryRow: .line
        case is AgentPaneAgentRow: .answer
        case let notice as AgentPaneNoticeRow: notice.isSavedSteps ? .line : .small
        case is AwaySummaryRow, is AgentPaneRelayRow: .divider
        default: .card
        }
    }

    /// A note that is part of a line above takes no room, and neither do folded steps a note opens.
    private func takesNoRoom(_ index: Int) -> Bool {
        if relayCapsule(at: index) != nil { return false }
        guard heights[index] == 0 else { return false }
        let row = rows[index]
        return row is ProjectNoteLineRow || row is AgentPaneRelayRow || row is AgentPaneActivityRow || row is AgentPaneWaitingRow
            || (row as? AgentPaneAgentRow)?.isPartOfNote == true || (row as? AgentPanePermissionHistoryRow)?.isFoldedIntoGroup == true
    }

    private func sameRow(_ a: AgentPaneEntry, _ b: AgentPaneEntry) -> Bool {
        Self.sameKind(a.kind, b.kind) && isNote(a) == isNote(b) && hides(a) == hides(b)
            && AgentPickUpRow.isPickUp(a) == AgentPickUpRow.isPickUp(b)
    }

    /// The agent of the shown chat, as its line says it when it picked the chat up ("Codex picks up"). Set before `reload` / `apply`.
    var agentName: String?

    /// (2026-12-17, review) Whether messages between agents are left out: in threads and plain chats, not in the
    /// coordinator's chat (a thread's question there is a note's line). Set before `reload` / `apply`.
    var hidesRelays = true
    private func isNote(_ entry: AgentPaneEntry) -> Bool { ProjectNoteLine.isNote(entry, inCoordinator: !hidesRelays) }
    /// (Codex's questions) What a question card says already is left out everywhere.
    private func hides(_ entry: AgentPaneEntry) -> Bool {
        AgentPaneChat.isShownByCard(entry) || hidesRelays && AgentPaneChat.isHiddenRelay(entry)
    }

    private static func sameKind(_ a: AgentPaneEntry.Kind, _ b: AgentPaneEntry.Kind) -> Bool {
        switch (a, b) {
        case (.user, .user), (.agent, .agent), (.activity, .activity): return true
        case (.notice(let at, let ap), .notice(let bt, let bp)):
            let aPerm = !ap && PermissionHistory.item(fromNotice: at, id: 0) != nil
            let bPerm = !bp && PermissionHistory.item(fromNotice: bt, id: 0) != nil
            return aPerm == bPerm
        case (.card(let a), .card(let b)):
            return isArtifact(a) == isArtifact(b) && isAway(a) == isAway(b) && isAnswers(a) == isAnswers(b)
                && isChange(a) == isChange(b) && isResolvedPermission(a) == isResolvedPermission(b)
        default: return false
        }
    }

    private static func isResolvedPermission(_ card: AgentPaneCard) -> Bool {
        if case .permission(_, _, _, _, _, _, let answer) = card.kind { return answer != nil }
        return false
    }

    private static func isArtifact(_ card: AgentPaneCard) -> Bool { if case .artifact = card.kind { true } else { false } }
    private static func isAway(_ card: AgentPaneCard) -> Bool { if case .away = card.kind { true } else { false } }

    private static func isAnswers(_ card: AgentPaneCard) -> Bool { if case .answered = card.kind { true } else { false } }

    private static func isChange(_ card: AgentPaneCard) -> Bool { if case .projectChange = card.kind { true } else { false } }

    /// `index`: its place, when rows under it are there already.
    private func makeRow(_ entry: AgentPaneEntry, before index: Int? = nil) -> AgentPaneRowView {
        let row: AgentPaneRowView
        switch entry.kind {
        case _ where AgentPickUpRow.isPickUp(entry): row = AgentPickUpRow(entry: entry)
        case _ where isNote(entry):
            let note = ProjectNoteLineRow(entry: entry)
            note.onOpen = { [weak self] card in self?.onCardAction?(card, "open") }
            row = note
        case _ where hides(entry): row = AgentPaneRelayRow(entry: entry)
        case _ where AgentPanePermissionHistoryRow.isResolvedHistory(entry):
            let perm = AgentPanePermissionHistoryRow(entry: entry)
            perm.onOpenThread = { [weak self] thread in self?.onOpenThread?(thread) }
            row = perm
        case .user: row = AgentPaneUserRow(entry: entry)
        case .agent: row = AgentPaneAgentRow(entry: entry, linkContext: linkContext, mediaDesk: mediaDesk, style: style)
        case .activity: row = AgentPaneActivityRow(entry: entry)
        case .notice:
            let notice = AgentPaneNoticeRow(entry: entry)
            setTryAgain(notice)
            row = notice
        case .card(let shown) where Self.isArtifact(shown):
            let card = ArtifactCardRow(entry: entry)
            card.onAction = { [weak self] value, action in self?.onCardAction?(value, action) }
            row = card
        case .card(let shown) where Self.isAway(shown):
            let card = AwaySummaryRow(entry: entry)
            card.onAction = { [weak self] value, action in self?.onCardAction?(value, action) }
            row = card
        case .card(let shown) where Self.isAnswers(shown):
            row = AgentPaneAnswersRow(entry: entry)
        case .card(let shown) where Self.isChange(shown):
            let line = AgentProjectChangeRow(entry: entry)
            line.onUndo = { [weak self] value in self?.onCardAction?(value, RemoteCard.undo) }
            row = line
        case .card:
            let card = AgentPaneCardRow(entry: entry)
            card.questionArtifacts = { [weak self] in self?.questionArtifacts?() ?? [] }
            card.onAction = { [weak self] value, action in self?.onCardAction?(value, action) }
            card.onWords = { [weak self] value, words in self?.onCardWords?(value, words) }
            row = card
        }
        row.style = style
        row.onHeightChange = { [weak self, weak row] in
            guard let self, let row, let index = self.rows.firstIndex(where: { $0 === row }) else { return }
            // (One above what is in view, whose links got their state, say: nobody opened anything there.)
            let isAbove = row.frame.maxY <= self.contentView.bounds.minY
            let follow = self.isAtBottom && (index == self.rows.count - 1 || row === self.liveRow || isAbove)
            let held = isAbove && !follow ? self.rowInView() : nil
            self.heights[index] = row.height(forWidth: self.rowWidth)
            self.arranging {
                self.place()
                // A streaming last row keeps the bottom in view; opening a step higher up leaves the scroll where it is.
                if follow { self.scrollToBottom() } else if let held { self.keep(held) }
            }
            self.makeNear(atEnd: follow)
        }
        (row as? AgentPaneActivityRow)?.memory = expansion
        (row as? AgentPaneUserRow)?.memory = expansion
        (row as? AgentPickUpRow)?.memory = expansion
        (row as? AgentPaneAnswersRow)?.memory = expansion
        (row as? AwaySummaryRow)?.memory = expansion
        (row as? AgentPanePermissionHistoryRow)?.memory = expansion
        if let agent = row as? AgentPaneAgentRow {
            agent.memory = expansion
            agent.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
        }
        // (In the order they are read: VoiceOver and Tab go by it.)
        let below = index.flatMap { index in rows[(index + 1)...].first { $0.superview === document } }
        document.addSubview(row, positioned: .below, relativeTo: below ?? working)
        return row
    }

    /// (Media in chats) A row got another height while nobody touched it, at `y` in the document: the end stays in view, or else
    /// what the person reads.
    func remeasure(_ index: Int, from y: CGFloat) {
        let follow = isAtBottom, top = contentView.bounds.minY, before = heights[index]
        arranging {
            heights[index] = rows[index].height(forWidth: rowWidth)
            rows[index].needsLayout = true
            place()
            if follow { return scrollToBottom() }
            guard y < top else { return }
            contentView.scroll(to: NSPoint(x: 0, y: min(max(0, top + heights[index] - before), max(0, document.frame.height - contentSize.height))))
            reflectScrolledClipView(contentView)
        }
        makeNear(atEnd: follow)
    }

    private var rowX: CGFloat { column.map { max(0, $0.x) } ?? Self.inset }
    private var rowWidth: CGFloat {
        guard let column else { return max(60, contentSize.width - 2 * Self.inset) }
        return max(60, min(column.width, contentSize.width - rowX))
    }

    private func place() {
        let width = rowWidth, x = rowX
        var y = style.topInset
        var above: AgentPaneStyle.Part?
        // (Rows are being added: the order is made right after.)
        for index in order.count == rows.count ? order : Array(rows.indices) {
            let row = rows[index]
            let capsule = relayCapsule(at: index)
            let isEmpty = takesNoRoom(index)
            let part: AgentPaneStyle.Part = capsule != nil ? .line : Self.kind(of: row)
            if !isEmpty, let above { y += style.gap(from: above, to: part) }
            let frame = NSRect(x: x, y: y, width: width, height: heights[index])
            if row.frame != frame { row.frame = frame }
            if let capsule, capsule.frame != frame { capsule.frame = frame }
            if isEmpty { continue }
            y += heights[index]
            above = part
        }
        if !working.isHidden {
            if let above { y += style.gap(from: above, to: .card) }
            let frame = NSRect(x: x, y: y, width: width, height: working.height)
            if working.frame != frame { working.frame = frame }
            y += working.height
        }
        let height = max(contentSize.height, y + style.bottomInset + foot)
        let size = NSSize(width: contentSize.width, height: height)
        if document.frame.size != size { document.frame = NSRect(origin: .zero, size: size) }
    }

    func scrollToBottom() {
        arranging {
            let y = max(0, document.frame.height - contentSize.height)
            contentView.scroll(to: NSPoint(x: 0, y: y))
            reflectScrolledClipView(contentView)
        }
        heldPlace = nil
        heldBeforeResize = nil
        makeNear(atEnd: true)
    }

    /// Scrolls smoothly to the transcript entry matching `messageID` and pulses a brief highlight (respecting Reduce Motion).
    func scrollToAndHighlight(messageID: Int) {
        guard messageID >= 0, let index = rows.firstIndex(where: { $0.entry.id == messageID }) else { return }
        if rows[index] is AgentPaneWaitingRow {
            arranging {
                make(IndexSet(integer: index))
                place()
            }
        }
        let target = rows[index]
        guard !target.isHidden else { return }
        target.layoutSubtreeIfNeeded()
        let desired = target.frame.insetBy(dx: 0, dy: -24)
        let maxY = max(0, document.frame.height - contentSize.height)
        let centeredY = min(maxY, max(0, desired.midY - contentSize.height / 2))
        if AereTheme.reduceMotion {
            contentView.scroll(to: NSPoint(x: 0, y: centeredY))
            reflectScrolledClipView(contentView)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: centeredY))
            }
            reflectScrolledClipView(contentView)
        }
        target.pulseHighlight()
    }

    /// (2026-12-14) Whether the end was in view before the last change of size (a permission card or the plan coming
    /// up shrinks the transcript from below: the end stays in view, not under the card).
    private var followAfterResize: Bool?
    /// The place held then: the scroll view can move it when its height changes.
    private var heldBeforeResize: ReadingPlace?
    private var laidOutSize: NSSize = .zero
    private var laidOutX: CGFloat = 0
    private var laidOutFoot: CGFloat = 0

    override func setFrameSize(_ newSize: NSSize) {
        let heightChanges = newSize.height != frame.height
        if heightChanges { willResize() }
        super.setFrameSize(newSize)
        if heightChanges { needsLayout = true }
    }

    private func willResize() {
        if beforeResize == nil { beforeResize = rowsBeforeResize() }
        if followAfterResize == nil { followAfterResize = isAtBottom || rows.isEmpty }
        if heldBeforeResize == nil { heldBeforeResize = stillHeld }
    }

    override func layout() {
        super.layout()
        defer { onWordsMoved?() }
        let width = rowWidth
        let pending = followAfterResize
        followAfterResize = nil
        let held = heldBeforeResize ?? stillHeld
        heldBeforeResize = nil
        let before = beforeResize
        beforeResize = nil
        let size = contentSize
        // The same column somewhere else (the panel was dragged): the rows only move.
        let moved = abs(size.height - laidOutSize.height) > 0.5 || abs(size.width - laidOutSize.width) > 0.5 || rowX != laidOutX
            || foot != laidOutFoot
        laidOutSize = size
        laidOutX = rowX
        laidOutFoot = foot
        if abs(width - laidOutWidth) > 0.5 {
            laidOutWidth = width
            // (A place that was held comes first: narrower or in another style, what was read just above the end can be at it.)
            let atEnd = pending ?? isAtBottom
            let reading = held ?? (atEnd ? nil : readingPlace())
            let follow = atEnd && reading == nil
            arranging {
                heights = rows.indices.map { rowHeight(at: $0, width: width) }
                place()
                if follow { scrollToBottom() } else if let reading { scroll(to: reading) }
            }
            makeNear(atEnd: follow)
        } else if moved {
            arranging {
                place()
                if pending ?? false { scrollToBottom() }
            }
            makeNear(atEnd: pending ?? false)
            if let before { settle(from: before) }
        }
    }

    // MARK: Where the person reads, while the width changes

    /// The row at the top of what is in view and the words there: narrower rows above are higher, so the same distance
    /// from the top would be another place in the chat.
    private struct ReadingPlace {
        weak var row: AgentPaneRowView?
        /// How far into the row, as a share of its height (a row that isn't text there).
        var share: CGFloat
        /// Which part of an answer, and how far into it: an answer drawn in another style has new views.
        var block: (index: Int, share: CGFloat)?
        weak var text: AgentPaneTextBlockView?
        /// The first character of the line at the top, and how far that line is cut off.
        var character = 0
        var cut: CGFloat = 0
        /// Where this place was scrolled to, and where its row began then.
        var y: CGFloat
        var rowY: CGFloat = 0
        /// How high the row was: a share of it (no text there) is another place once it grew.
        var rowHeight: CGFloat = 0
    }
    private var heldPlace: ReadingPlace?

    /// The place held since the last change of width, unless the person scrolled or a row above grew since: a drag of the divider changes
    /// the width many times, and finding the line anew each time would creep up line by line.
    private var stillHeld: ReadingPlace? {
        guard let heldPlace, let row = heldPlace.row, row.superview === document, abs(heldPlace.y - contentView.bounds.minY) < 0.5,
              abs(heldPlace.rowY - row.frame.minY) < 0.5, heldPlace.text != nil || abs(heldPlace.rowHeight - row.frame.height) < 0.5 else { return nil }
        return heldPlace
    }

    private func readingPlace() -> ReadingPlace? {
        if let stillHeld { return stillHeld }
        let top = contentView.bounds.minY
        guard top > 0.5, let row = rows.filter({ $0.frame.height > 0 && $0.frame.maxY > top }).min(by: { $0.frame.minY < $1.frame.minY }) else { return nil }
        var place = ReadingPlace(row: row, share: (top - row.frame.minY) / row.frame.height, y: top)
        for (index, view) in ((row as? AgentPaneAgentRow)?.markdown.blockViews ?? []).enumerated() {
            let frame = view.convert(view.bounds, to: document)
            guard frame.height > 0, top < frame.maxY else { continue }
            place.block = (index, (top - frame.minY) / frame.height)
            break
        }
        if let text = textBlock(at: top, in: row), let layout = text.layoutManager, let container = text.textContainer, layout.numberOfGlyphs > 0 {
            let y = text.convert(NSPoint(x: 0, y: top), from: document).y
            let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
            var line = NSRange()
            let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
            place.text = text
            place.character = layout.characterIndexForGlyph(at: line.location)
            place.cut = y - rect.minY
        }
        return place
    }

    /// The answer's text at `y` (in the document); not the code in a block that scrolls by itself.
    private func textBlock(at y: CGFloat, in view: NSView) -> AgentPaneTextBlockView? {
        for child in view.subviews where !child.isHidden {
            let frame = child.convert(child.bounds, to: document)
            guard frame.minY <= y, y < frame.maxY, !(child is NSScrollView) else { continue }
            if let text = child as? AgentPaneTextBlockView { return text }
            if let text = textBlock(at: y, in: child) { return text }
        }
        return nil
    }

    private func scroll(to place: ReadingPlace) {
        guard let row = place.row, row.superview === document else { return }
        row.layoutSubtreeIfNeeded()
        var place = place
        var y = row.frame.minY + place.share * row.frame.height
        if let block = place.block, let views = (row as? AgentPaneAgentRow)?.markdown.blockViews, views.indices.contains(block.index) {
            let view = views[block.index], frame = view.convert(view.bounds, to: document)
            y = frame.minY + block.share * frame.height
            if place.text?.isDescendant(of: row) != true { place.text = view as? AgentPaneTextBlockView }
        }
        if let text = place.text, text.isDescendant(of: row), let layout = text.layoutManager, let storage = text.textStorage, place.character < storage.length {
            let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: place.character), effectiveRange: nil)
            y = text.convert(NSPoint(x: 0, y: line.minY + place.cut), to: document).y
        }
        contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), max(0, document.frame.height - contentSize.height))))
        reflectScrolledClipView(contentView)
        heldPlace = place
        heldPlace?.y = contentView.bounds.minY
        heldPlace?.rowY = row.frame.minY
        heldPlace?.rowHeight = row.frame.height
    }

    /// The line under the last row (nil hides it). `phrase`: what goes on, in short.
    func setWorking(_ work: AgentStepLine.Work?, phrase: String = "") {
        let follow = isAtBottom
        let hide = work == nil
        if let work { working.show(work, phrase: phrase) }
        rows.forEach { ($0 as? AgentPaneActivityRow)?.tick() }
        guard working.isHidden != hide else { return }
        settling(hide ? working : nil) {
            working.isHidden = hide
            arranging {
                joinSteps()
                place()
                if follow { scrollToBottom() }
            }
        }
    }

    /// (Question card) The "You answered" cards (tests).
    var answerRows: [AgentPaneAnswersRow] { rows.compactMap { $0 as? AgentPaneAnswersRow } }

    /// (2026-12-16) The note lines on show (tests).
    var noteRows: [ProjectNoteLineRow] { rows.compactMap { $0 as? ProjectNoteLineRow }.filter { $0.line != nil } }

    /// The lines where another agent picked the chat up (tests).
    var pickUpRows: [AgentPickUpRow] { rows.compactMap { $0 as? AgentPickUpRow } }

    /// (PR 4) The card rows (tests).
    var cardRows: [AgentPaneCardRow] { rows.compactMap { $0 as? AgentPaneCardRow } }

    /// (Agent experience PR C) The artifact cards' rows (tests).
    var artifactRows: [ArtifactCardRow] { rows.compactMap { $0 as? ArtifactCardRow } }

    /// The "While you were away" cards' rows (tests).
    var awayRows: [AwaySummaryRow] { rows.compactMap { $0 as? AwaySummaryRow } }

    /// The Whisper Fold Line rows for resolved permission history (tests).
    var permissionHistoryRows: [AgentPanePermissionHistoryRow] { rows.compactMap { $0 as? AgentPanePermissionHistoryRow } }

    /// The Ink Relay Capsule rows collapsing consecutive coordinator handoffs (tests).
    var relayCapsuleRows: [ProjectRelayCapsuleRow] {
        (order.count == rows.count ? order : Array(rows.indices)).compactMap { relayCapsule(at: $0) }
    }

    /// The activity row of entry `id` (tests).
    func activityRow(_ id: Int) -> AgentPaneActivityRow? {
        rows.first { $0.entry.id == id } as? AgentPaneActivityRow
    }
}


/// The plan as a checklist ("Plan · 2 of 4"), shown while the agent has one: a soft field, a ring before each step (ticked
/// when done, red for the one under way).
final class AgentPanePlanView: FlippedDrawnView {
    private let header = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 13, weight: .semibold), swatch: .inkSecondary, selectable: false)
    private var lines: [NSTextField] = []
    private var entries: [AgentChatPlanEntry] = []
    var style = AgentPaneStyle.side {
        didSet {
            guard !style.isSameSize(as: oldValue) else { return }
            header.font = AereTheme.nsBodyFont(size: style.sized(13), weight: .semibold)
            show(entries)
        }
    }
    private static let pad = NSSize(width: 16, height: 12)
    private var headerHeight: CGFloat { style.room(18) }
    private var textX: CGFloat { Self.pad.width + style.room(40 - Self.pad.width) }
    private static let lineGap: CGFloat = 5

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
            let font = AereTheme.nsBodyFont(size: style.tableSize, weight: entry.status == .inProgress ? .semibold : .regular)
            let field = AgentPaneRowView.label(AgentAttentionCaption.singleLine(entry.content, limit: 160), font: font,
                                               swatch: entry.status == .completed ? .inkSecondary : .ink, selectable: false)
            addSubview(field)
            return field
        }
        let done = entries.filter { $0.status == .completed }.count
        header.stringValue = "Plan · \(done) of \(entries.count)"
        setAccessibilityValue("\(done)/\(entries.count)")
        needsLayout = true
        needsDisplay = true
    }

    private func textWidth(_ width: CGFloat) -> CGFloat { max(40, width - textX - Self.pad.width) }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !entries.isEmpty else { return 0 }
        let inner = textWidth(width)
        return Self.pad.height + headerHeight + lines.reduce(0) { $0 + AgentPaneRowView.textHeight($1, width: inner) + Self.lineGap } + Self.pad.height
    }

    override func layout() {
        super.layout()
        let inner = textWidth(bounds.width)
        header.frame = NSRect(x: Self.pad.width - 2, y: Self.pad.height - 1, width: bounds.width - 2 * Self.pad.width, height: headerHeight)
        var y = Self.pad.height + headerHeight + Self.lineGap
        for line in lines {
            let h = AgentPaneRowView.textHeight(line, width: inner)
            line.frame = NSRect(x: textX - 2, y: y, width: inner, height: h)
            y += h + Self.lineGap
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !entries.isEmpty else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        AgentPaneStyle.drawField(ctx, bounds, dark: dark)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for (entry, line) in zip(entries, lines) {
            // In the middle of the step's first line.
            let middle = line.frame.minY + min(line.frame.height, style.tableSize + 4) / 2
            let side = style.sized(13), tick = style.scale
            let ring = CGRect(x: Self.pad.width + 0.5, y: middle - side / 2, width: side, height: side)
            let swatch: AereTheme.Swatch = entry.status == .inProgress ? .accent : .inkSecondary
            ctx.setStrokeColor(swatch.cgColor(dark: dark))
            ctx.setLineWidth(entry.status == .inProgress ? 1.9 : 1.3)
            ctx.strokeEllipse(in: ring)
            guard entry.status == .completed else { continue }
            ctx.move(to: CGPoint(x: ring.minX + 3.6 * tick, y: ring.midY + 0.3 * tick))
            ctx.addLine(to: CGPoint(x: ring.minX + 5.8 * tick, y: ring.midY + 2.5 * tick))
            ctx.addLine(to: CGPoint(x: ring.maxX - 3.4 * tick, y: ring.midY - 2.4 * tick))
            ctx.strokePath()
        }
    }
}
