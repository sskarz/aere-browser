//
//  AgentPaneComposer.swift
//  Aere Browser
//
//  (Agent pane redesign, "Notebook") The composer card at the bottom of the chat (`aere.agentPane.composerCard`):
//
//      [ file chips + context tokens ]            files attached / what goes with the message ("This page ×")
//      [ Ask Claude Code…               ]          the message (`aere.agentPane.composer`)
//      (+) [✳ Claude Code ⌄] [Opus 4.5 ⌄] [Auto ⌄] [Think: high ⌄]                                       (↑)
//
//  (2026-12-16, owner's ask) Exactly four choices: the agent (`aere.agentPane.agentChip`), its model
//  (`aere.agentPane.modelChip`), its permission level (`aere.agentPane.permissions`) and its thinking level
//  (`aere.agentPane.options`). The agent chip's menu picks the agent of a new chat, or continues a chat in a new one with
//  another agent. The model chip reads the agent's own list ("Default model" until it is known). Folders aren't chips:
//  a project's folders (and whether each thread gets its own copy) are set in the project's Context tab / Edit project
//  sheet, like Claude Projects; a chat outside a project picks its folder from + → Folder before its first message, and
//  the header line under the title says where it works. Chips that don't fit on one line go on to a second.
//
//  + (`aere.agentPane.add`) opens the add menu: a row of icons (Files ⌘U, Photos, Screenshot) and what goes with the
//  message (`aere.agentPane.chip.<kind>`: This page, All tabs, History). The model, permissions and thinking chips show
//  only what the agent itself offers (ACP session config options, Codex's model list); an agent that offers none of one
//  shows no chip for it. Files also come in by paste (⌘V of files or a picture) and by dropping
//  them on the pane. Every control is an AppKit view tests press with real clicks.
//

import AppKit
import Foundation
import SwiftUI

/// The message field: several lines; Return sends, ⇧Return (or ⌥Return) makes a new line (in a list, the next item:
/// `ListContinuation`); ⌘V of files or a picture attaches them instead of pasting text, and (2026-12-17) ⌘V of long text
/// (a terminal's output, a log) folds into a "Pasted text" chip, like Claude Code's `[Pasted text #1 +42 lines]`: the
/// agent still gets every word.
final class AgentPaneComposerTextView: NSTextView {
    var onSubmit: (() -> Void)?
    /// ↓ in the empty field: to the Recent chats under it (false: there are none).
    var onLeaveDown: (() -> Bool)?
    /// Files or a picture pasted (the pasteboard is handed over; true when it was used).
    var onPasteFiles: ((NSPasteboard) -> Bool)?
    /// (2026-12-17) Long text pasted (`AgentPastedText.folds`): true when it became a chip.
    var onPasteLongText: ((String) -> Bool)?
    /// ⌘U: Photos and files…
    var onAttachShortcut: (() -> Void)?
    /// Where ⌘V reads from in tests, so they never touch the real clipboard (nil: the real one).
    var pasteboardOverride: NSPasteboard?
    var placeholder = "" { didSet { needsDisplay = true } }
    /// (PR agent commands) The keys a menu open over the field uses (the "/" commands): ↑ ↓ move, Tab fills in,
    /// Return fills in a highlighted row, Esc closes. True when the menu used the key (else it types or sends as usual).
    var onMenuKey: ((MenuKey) -> Bool)?
    enum MenuKey { case up, down, fill, accept, close }

    /// (2026-12-17, queueing) A harness's own key for writing while it works (`AgentPaneQueueKey`); true when used.
    var onQueueKey: ((AgentPaneQueueKey) -> Bool)?
    /// OpenCode's leader (⌃X) was pressed: the next Return queues.
    private var leaderAt: Date?

    /// The caret is on the box's first line (where ↑ takes queued messages back, as in Claude Code).
    var caretOnFirstLine: Bool {
        let caret = selectedRange().location
        let length = (string as NSString).length
        guard caret > 0, length > 0, let layout = layoutManager else { return true }
        let first = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let rect: NSRect
        if caret >= length, !layout.extraLineFragmentRect.isEmpty {
            rect = layout.extraLineFragmentRect
        } else {
            rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: min(caret, length - 1)), effectiveRange: nil)
        }
        return abs(rect.minY - first.minY) < 1
    }

    /// The queue key `event` is, if any.
    private func queueKey(_ event: NSEvent, isReturn: Bool, modifiers: NSEvent.ModifierFlags) -> AgentPaneQueueKey? {
        let letter = event.charactersIgnoringModifiers?.lowercased()
        if isReturn, modifiers == .control { return .controlReturn }
        if event.keyCode == 48, modifiers.isEmpty { return .tab }
        if modifiers == .control, letter == "x" { return .leader }
        if modifiers == .control, letter == "q" { return .controlQ }
        if modifiers == .control, letter == "u" { return .controlU }
        if modifiers == .option, letter == "m" { return .optionM }
        if event.keyCode == 126, modifiers == .option { return .optionUp }
        if event.keyCode == 126, modifiers.isEmpty, caretOnFirstLine { return .upOnFirstLine }
        return nil
    }

    /// (Play-test) ⌃Return can come as a key equivalent before `keyDown` (a real key press opened the field's menu
    /// instead of sending the queue): it is taken here first while the agent works.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if event.type == .keyDown, modifiers == .control, event.keyCode == 36 || event.keyCode == 76, !hasMarkedText(),
           window?.firstResponder === self, onQueueKey?(.controlReturn) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if modifiers.isEmpty, !hasMarkedText(), let onMenuKey {
            let key: MenuKey? = switch event.keyCode {
            case 126: .up
            case 125: .down
            case 48: .fill
            case 53: .close
            case 36, 76: .accept
            default: nil
            }
            if let key, onMenuKey(key) { return }
        }
        if let onQueueKey, !hasMarkedText() {
            if let leaderAt {
                self.leaderAt = nil
                if Date().timeIntervalSince(leaderAt) < 2, isReturn, modifiers.isEmpty, onQueueKey(.leaderReturn) { return }
            }
            if let key = queueKey(event, isReturn: isReturn, modifiers: modifiers), onQueueKey(key) {
                if key == .leader { leaderAt = Date() }
                return
            }
        }
        if isReturn, modifiers.isEmpty, !hasMarkedText() {
            onSubmit?()
            return
        }
        if isReturn, modifiers == .shift || modifiers == .option {
            insertNewlineContinuingList()
            return
        }
        if event.keyCode == 125, modifiers.isEmpty, string.isEmpty, !hasMarkedText(), onLeaveDown?() == true { return }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "u", let onAttachShortcut {
            onAttachShortcut()
            return
        }
        super.keyDown(with: event)
    }

    static func hasFiles(_ board: NSPasteboard) -> Bool {
        board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    // Files dropped on the field attach (the text view would otherwise type their paths).
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.hasFiles(sender.draggingPasteboard) && onPasteFiles != nil ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.hasFiles(sender.draggingPasteboard) && onPasteFiles != nil ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if Self.hasFiles(sender.draggingPasteboard), let onPasteFiles { return onPasteFiles(sender.draggingPasteboard) }
        return super.performDragOperation(sender)
    }

    /// (2026-12-17, PR 182 review) Files or a picture (a screenshot copied with ⌃⇧⌘4, an image copied in Preview) that
    /// the Edit menu checks on every validation: the pasteboard's types only, never its data (no read, so no
    /// paste-privacy prompt while the menu is merely checked).
    static func mayAttach(_ board: NSPasteboard) -> Bool {
        let types = Set(board.types ?? [])
        let attachable: Set<NSPasteboard.PasteboardType> = [.fileURL, .png, .tiff, .pdf,
                                                            NSPasteboard.PasteboardType("public.jpeg"),
                                                            NSPasteboard.PasteboardType("public.heic")]
        return !types.isDisjoint(with: attachable) || types.contains { NSImage.imageTypes.contains($0.rawValue) }
    }

    override func paste(_ sender: Any?) { pasteFromBoard(sender) }

    override func pasteAsPlainText(_ sender: Any?) { pasteFromBoard(sender) }

    private func pasteFromBoard(_ sender: Any?) {
        let board = pasteboardOverride ?? .general
        // Text wins when there is text (copying from a web page puts both text and a picture on the pasteboard).
        let text = board.string(forType: .string) ?? ""
        let hasFiles = Self.hasFiles(board)
        // (PR 182 review) Text that is only blanks or an object mark (an image-only selection) counts as no text.
        let noText = !text.contains { !$0.isWhitespace && $0 != "\u{FFFC}" }
        if hasFiles || noText, onPasteFiles?(board) == true { return }
        // (2026-12-17) Long text folds into a chip (not while typing in another language's marked text).
        if !hasMarkedText(), AgentPastedText.folds(text, into: string), onPasteLongText?(text) == true { return }
        if let pasteboardOverride { _ = readSelection(from: pasteboardOverride, type: .string); return }
        super.pasteAsPlainText(sender)
    }

    /// (2026-12-17, Sanskar's bug) ⌘V of a screenshot did nothing: a plain-text view's Edit ▸ Paste is only on when
    /// the pasteboard has text, so the menu (and ⌘V with it) was off and `paste(_:)` was never called. A picture or
    /// files turn it on when this field can attach them.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let canRun = validateUndo(item) { return canRun }
        return pasteAttaches(item.action) || super.validateUserInterfaceItem(item)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let canRun = validateUndo(menuItem) { return canRun }
        return pasteAttaches(menuItem.action) || super.validateMenuItem(menuItem)
    }

    // MARK: Undo

    /// (2026-12-22) The box's own undo stack. The window's is shared by its other text fields and pages: when the box goes on
    /// to another chat its steps are dropped (`AgentPaneController.fillBox`), and only its own may be.
    private let boxUndoManager = UndoManager()

    override var undoManager: UndoManager? { boxUndoManager }

    /// Edit ▸ Undo / Redo with the box focused (the window's go to the window's own manager).
    @objc func undo(_ sender: Any?) { if boxUndoManager.canUndo { boxUndoManager.undo() } }
    @objc func redo(_ sender: Any?) { if boxUndoManager.canRedo { boxUndoManager.redo() } }

    /// Whether Undo / Redo can run now (nil: another command).
    private func validateUndo(_ item: any NSValidatedUserInterfaceItem) -> Bool? {
        let isUndo = item.action == #selector(undo(_:))
        guard isUndo || item.action == #selector(redo(_:)) else { return nil }
        (item as? NSMenuItem)?.title = isUndo ? boxUndoManager.undoMenuItemTitle : boxUndoManager.redoMenuItemTitle
        return isUndo ? boxUndoManager.canUndo : boxUndoManager.canRedo
    }

    /// Paste is on because what's on the pasteboard attaches (tests: `pasteboardOverride`).
    func pasteAttaches(_ action: Selector?) -> Bool {
        guard action == #selector(paste(_:)) || action == #selector(pasteAsPlainText(_:)), isEditable, onPasteFiles != nil else {
            return false
        }
        return Self.mayAttach(pasteboardOverride ?? .general)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        // One line, cut with dots: a Mac's name in it can be long.
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? AereTheme.nsBodyFont(size: 13),
            .foregroundColor: AereTheme.Swatch.inkFaint.nsColor, .paragraphStyle: style,
        ]
        let inset = textContainerInset
        let x = inset.width + (textContainer?.lineFragmentPadding ?? 0)
        // All the height there is: a name in another script can be taller than this font.
        let room = NSRect(x: x, y: inset.height, width: max(0, bounds.width - 2 * x), height: max(24, bounds.height - inset.height))
        (placeholder as NSString).draw(in: room, withAttributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

/// A round button with a drawn glyph: + (add), ↑ (send, ink), ■ (stop, red ring).
final class AgentPaneRoundButton: ScribbleDrawnButton {
    enum Glyph { case plus, send, stop }
    var glyph: Glyph { didSet { needsDisplay = true } }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    static let side: CGFloat = 28
    /// (2026-12-22) On a project's page: + is a plain plus with a soft face under the pointer, and the face fills the button.
    var isRoomy = false { didSet { if isRoomy != oldValue { needsDisplay = true } } }

    init(glyph: Glyph, identifier: String, label: String) {
        self.glyph = glyph
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        ScribbleLabels.identify(self, identifier, label: label)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }
    override var isEnabled: Bool { didSet { if isEnabled != oldValue { needsDisplay = true } } }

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
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let lift: CGFloat = isHighlighted ? 1 : (isHovering && isEnabled ? -0.5 : 0)
        let edge: CGFloat = isRoomy ? 1 : 2
        let circle = bounds.insetBy(dx: edge, dy: edge).offsetBy(dx: lift, dy: lift)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "round")
        ctx.saveGState()
        if !isEnabled { ctx.setAlpha(0.35) }
        switch glyph {
        case .plus where isRoomy:
            if isHovering || isHighlighted {
                ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil))
                ctx.setFillColor(AereTheme.Swatch.hover.cgColor(dark: dark))
                ctx.fillPath()
            }
            let c = CGPoint(x: bounds.midX, y: bounds.midY)
            ctx.move(to: CGPoint(x: c.x - 6.5, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + 6.5, y: c.y))
            ctx.move(to: CGPoint(x: c.x, y: c.y - 6.5)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + 6.5))
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.7)
            ctx.setLineCap(.round)
            ctx.strokePath()
        case .plus:
            let ring = ScribblePen.loop(in: circle.insetBy(dx: 1, dy: 1), seed: seed, extraTurn: 0.05, tilt: 0, drift: 0.02).cgPath
            if isHovering { ctx.addEllipse(in: circle); ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark)); ctx.fillPath() }
            ctx.addPath(ring)
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
            let c = CGPoint(x: circle.midX, y: circle.midY)
            ctx.move(to: CGPoint(x: c.x - 5, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + 5, y: c.y))
            ctx.move(to: CGPoint(x: c.x, y: c.y - 5)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + 5))
            ctx.setLineWidth(1.8)
            ctx.setLineCap(.round)
            ctx.strokePath()
        case .send:
            ctx.addEllipse(in: circle)
            ctx.setFillColor(ink)
            ctx.fillPath()
            let c = CGPoint(x: circle.midX, y: circle.midY)
            let arrow = CGMutablePath()
            arrow.move(to: CGPoint(x: c.x, y: c.y + 6))
            arrow.addLine(to: CGPoint(x: c.x, y: c.y - 5.5))
            arrow.move(to: CGPoint(x: c.x - 5, y: c.y - 0.5))
            arrow.addLine(to: CGPoint(x: c.x, y: c.y - 5.5))
            arrow.addLine(to: CGPoint(x: c.x + 5, y: c.y - 0.5))
            ctx.addPath(arrow)
            ctx.setStrokeColor(AereTheme.Swatch.onInk.cgColor(dark: dark))
            ctx.setLineWidth(2)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            if isHighlighted {
                ctx.addPath(ScribblePen.loop(in: circle.insetBy(dx: -3, dy: -3), seed: seed).cgPath)
                ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.setLineWidth(AereTheme.marker)
                ctx.strokePath()
            }
        case .stop:
            ctx.addEllipse(in: circle)
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(ScribblePen.loop(in: circle, seed: seed, extraTurn: 0.08, tilt: 0, drift: 0.03).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(2)
            ctx.strokePath()
            let square = CGRect(x: circle.midX - 4.5, y: circle.midY - 4.5, width: 9, height: 9)
            ctx.addPath(CGPath(roundedRect: square, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.setFillColor(ink)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }
}

/// A small pill that opens a menu: "Opus 4.5 ⌄", "Think: high ⌄".
final class AgentPanePillButton: ScribbleDrawnButton {
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    /// Drawn with a red loop while its menu is open.
    var isOpen = false { didSet { if isOpen != oldValue { needsDisplay = true } } }
    /// (Agents redesign PR 2) A logo before the label (the agent chip).
    var logo: AgentBrandLogo? { didSet { if logo != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    private var logoWidth: CGFloat { logo == nil ? 0 : 18 }
    /// "…" while a change is on its way to the agent.
    var isBusy = false { didSet { if isBusy != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    static let height: CGFloat = 24
    /// (2026-12-22) On a project's page the pill is plain words with a soft face under the pointer, no outline.
    var style = AgentPaneStyle.compact { didSet { if style.kind != oldValue.kind { invalidateIntrinsicContentSize(); needsDisplay = true } } }

    init(identifier: String, label: String) {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        ScribbleLabels.identify(self, identifier, label: label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    private var labelFont: NSFont {
        switch style.kind {
        case .compact: AereTheme.nsBodyFont(size: 11.5, weight: .semibold)
        case .page: AereTheme.nsBodyFont(size: 13.5, weight: .medium)
        case .panel: AereTheme.nsBodyFont(size: 13, weight: .medium)
        }
    }
    /// Roomy: from the edge to the words (or the logo), and between the parts.
    private var side: CGFloat { style.kind == .panel ? 5 : 9 }
    private var partGap: CGFloat { style.kind == .panel ? 4 : 6 }
    private static let chevronWidth: CGFloat = 8
    private static let logoSide: CGFloat = 16
    private var shown: String { isBusy ? "\(title)…" : title }

    override var intrinsicContentSize: NSSize {
        let w = ceil((shown as NSString).size(withAttributes: [.font: labelFont]).width)
        if style.isRoomy {
            return NSSize(width: 2 * side + (logo == nil ? 0 : Self.logoSide + partGap) + w + 1 + partGap + Self.chevronWidth, height: 32)
        }
        return NSSize(width: w + 30 + logoWidth, height: Self.height)
    }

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
        if style.isRoomy { return drawRoomy(ctx, dark: dark) }
        let box = bounds.insetBy(dx: 1, dy: 1.5)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "pill")
        let shape = ScribblePen.roughRoundedRect(box, radius: box.height / 2, seed: seed, wobble: 0.4, outline: true).cgPath
        if isHovering || isOpen || isHighlighted {
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fillPath()
        }
        ctx.addPath(shape)
        ctx.setStrokeColor((isOpen ? AereTheme.Swatch.accent : AereTheme.Swatch.inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(isOpen ? 1.6 : 1.2)
        ctx.strokePath()
        let color = (isEnabled ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint).resolved(dark: dark)
        // Cut with "…" before the chevron when the bar gives the pill less than its natural width.
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: color, .paragraphStyle: style]
        let size = (shown as NSString).size(withAttributes: attributes)
        if let logo {
            logo.draw(in: CGRect(x: 8, y: (bounds.height - 14) / 2, width: 14, height: 14), ctx: ctx, dark: dark)
        }
        let textRect = NSRect(x: 10 + logoWidth, y: (bounds.height - size.height) / 2, width: max(0, bounds.width - 30 - logoWidth),
                              height: size.height)
        (shown as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        drawChevron(ctx, at: CGPoint(x: bounds.width - 15, y: bounds.height / 2 - 1.5), dark: dark)
    }

    /// `point`: the chevron's left end.
    private func drawChevron(_ ctx: CGContext, at point: CGPoint, dark: Bool) {
        ctx.move(to: point)
        ctx.addLine(to: CGPoint(x: point.x + 3.5, y: point.y + 3.5))
        ctx.addLine(to: CGPoint(x: point.x + 7, y: point.y))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    private func drawRoomy(_ ctx: CGContext, dark: Bool) {
        if isHovering || isOpen || isHighlighted {
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.setFillColor((isOpen ? AereTheme.Swatch.field : .hover).cgColor(dark: dark))
            ctx.fillPath()
        }
        var x = side
        if let logo {
            logo.draw(in: CGRect(x: x, y: (bounds.height - Self.logoSide) / 2, width: Self.logoSide, height: Self.logoSide), ctx: ctx, dark: dark)
            x += Self.logoSide + partGap
        }
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: labelFont, .foregroundColor: (isEnabled ? AereTheme.Swatch.ink : .inkFaint).resolved(dark: dark), .paragraphStyle: cut,
        ]
        let size = (shown as NSString).size(withAttributes: attributes)
        let right = bounds.width - side - Self.chevronWidth
        (shown as NSString).draw(with: NSRect(x: x, y: (bounds.height - size.height) / 2, width: max(0, right - partGap - x), height: size.height),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        drawChevron(ctx, at: CGPoint(x: right, y: bounds.height / 2 - 1.5), dark: dark)
    }
}

/// A context token in the composer ("This tab ×"): what goes with the next message. × turns it off.
final class AgentPaneTokenView: FlippedDrawnView {
    let kind: AgentPaneChipKind
    let removeButton = NSButton(title: "", target: nil, action: nil)
    private let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11, weight: .semibold), selectable: false)
    var onRemove: ((AgentPaneChipKind) -> Void)?
    static let height: CGFloat = 22

    init(kind: AgentPaneChipKind) {
        self.kind = kind
        super.init(frame: .zero)
        text.stringValue = kind.title
        text.maximumNumberOfLines = 1
        addSubview(text)
        ScribbleLabels.identify(self, "aere.agentPane.token.\(kind.rawValue)", label: kind.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        removeButton.isBordered = false
        removeButton.attributedTitle = NSAttributedString(string: "×", attributes: [
            .font: AereTheme.nsBodyFont(size: 12, weight: .bold), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        removeButton.target = self
        removeButton.action = #selector(removePressed)
        removeButton.refusesFirstResponder = true
        ScribbleLabels.identify(removeButton, "aere.agentPane.token.\(kind.rawValue).remove", label: "Don't send \(kind.title)")
        addSubview(removeButton)
        toolTip = Self.help(kind)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func help(_ kind: AgentPaneChipKind) -> String {
        "Sends the text you picked on the page with the next message"
    }

    var preferredWidth: CGFloat { ceil(text.attributedStringValue.size().width) + 44 }

    @objc private func removePressed() { onRemove?(kind) }

    override func layout() {
        super.layout()
        text.frame = NSRect(x: 22, y: 3, width: max(0, bounds.width - 40), height: 16)
        removeButton.frame = NSRect(x: bounds.width - 18, y: 3, width: 14, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 0.75, dy: 0.75)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.1)
        ctx.strokePath()
        // A tiny glyph: three lines of text for the picked selection.
        let g = CGRect(x: 7, y: 6, width: 10, height: 10)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        for i in 0..<3 {
            let y = g.minY + 1.5 + CGFloat(i) * 3.5
            ctx.move(to: CGPoint(x: g.minX, y: y))
            ctx.addLine(to: CGPoint(x: g.maxX - (i == 2 ? 3 : 0), y: y))
        }
        ctx.strokePath()
    }
}

/// The composer card.
final class AgentPaneComposerView: FlippedDrawnView {
    let scroll = NSScrollView()
    let textView: AgentPaneComposerTextView
    let addButton = AgentPaneRoundButton(glyph: .plus, identifier: "aere.agentPane.add", label: "Add files or photos")
    /// (Agents redesign PR 2) The chat's agent.
    let agentButton = AgentPanePillButton(identifier: "aere.agentPane.agentChip", label: "Agent")
    let modelButton = AgentPanePillButton(identifier: "aere.agentPane.modelChip", label: "Model")
    let permissionButton = AgentPanePillButton(identifier: "aere.agentPane.permissions", label: "Permissions")
    let optionsButton = AgentPanePillButton(identifier: "aere.agentPane.options", label: "Options")
    let sendButton = AgentPaneRoundButton(glyph: .send, identifier: "aere.agentPane.send", label: "Send")
    let stopButton = AgentPaneRoundButton(glyph: .stop, identifier: "aere.agentPane.stop", label: "Stop (esc)")
    let hint = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 10), swatch: .inkFaint, selectable: false)
    private(set) var fileChips: [AgentPaneFileChip] = []
    private(set) var tokens: [AgentPaneTokenView] = []
    /// Something waits in the box: words, files, or a picked selection.
    var hasContent: Bool { !textView.string.isEmpty || !fileChips.isEmpty || !tokens.isEmpty }
    var onRemoveFile: ((UUID) -> Void)? { didSet { fileChips.forEach { $0.onRemove = onRemoveFile } } }
    var onRemoveToken: ((AgentPaneChipKind) -> Void)?
    var isTurnRunning = false { didSet { if isTurnRunning != oldValue { needsLayout = true } } }
    /// (2026-12-17) While the agent works and the box has something: Send (it queues or steers) shows beside Stop.
    var offersSendWhileRunning = false { didSet { if offersSendWhileRunning != oldValue { needsLayout = true } } }
    /// A file is being dragged over the pane: the card shows "Drop to attach".
    var isDropTarget = false { didSet { if isDropTarget != oldValue { needsDisplay = true } } }
    /// (Agent experience PR A) The project is archived: the composer is off (its chat stays readable).
    var isArchivedOff = false {
        didSet {
            guard isArchivedOff != oldValue else { return }
            textView.isEditable = !isArchivedOff
            sendButton.isEnabled = !isArchivedOff
            addButton.isEnabled = !isArchivedOff
            alphaValue = isArchivedOff ? 0.55 : 1
            if isArchivedOff, window?.firstResponder === textView { window?.makeFirstResponder(nil) }
            needsDisplay = true
        }
    }

    /// (2026-12-22) How the chat it belongs to is drawn: on a project's page the box has more room and its choices no outlines
    /// (the box keeps its own: the one hand-drawn line on the page).
    var style = AgentPaneStyle.compact {
        didSet {
            guard style.kind != oldValue.kind else { return }
            textView.font = AereTheme.nsBodyFont(size: style.isRoomy ? 15 : 13)
            for pill in [agentButton, modelButton, permissionButton, optionsButton] { pill.style = style }
            for button in [addButton, sendButton, stopButton] { button.isRoomy = style.isRoomy }
            needsLayout = true
            needsDisplay = true
            superview?.needsLayout = true
        }
    }

    /// The box's measures.
    private struct Metrics {
        var left: CGFloat = 10
        var right: CGFloat = 10
        var top: CGFloat = 10
        /// The buttons' line, to the box's edge, and one more line of choices.
        var bar: CGFloat = 38
        var line: CGFloat = AgentPanePillButton.height + 6
        /// From the top of that line to its buttons and choices.
        var buttonY: CGFloat = 7
        var pillY: CGFloat = 9
        /// The round buttons, and how far past the text's edges they start and end.
        var side: CGFloat = AgentPaneRoundButton.side
        var addSide: CGFloat = AgentPaneRoundButton.side
        var pillHeight: CGFloat = AgentPanePillButton.height
        var outdent: CGFloat = 4
        var actionOutdent: CGFloat = 4
        var afterAdd: CGFloat = 6
        var pillGap: CGFloat = 6
        var radius: CGFloat = 12
        var stroke: CGFloat = AereTheme.line * 0.9

        init(_ style: AgentPaneStyle) {
            guard style.isRoomy else { return }
            left = 18
            right = 12
            top = 11  // (the text has 4 of its own)
            bar = 8 + 34 + 11
            line = 34
            buttonY = 8
            pillY = 9
            side = 34
            addSide = 32
            pillHeight = 32
            outdent = 8
            actionOutdent = 0
            afterAdd = style.kind == .panel ? 0 : 2
            pillGap = style.kind == .panel ? 0 : 2
            radius = 17
            stroke = 1.9
        }
    }
    private var metrics: Metrics { Metrics(style) }

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        textView = AgentPaneComposerTextView(frame: .zero, textContainer: container)
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.agentPane.composerCard", label: "Message composer")

        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = AereTheme.nsBodyFont(size: 13)
        textView.textColor = AereTheme.Swatch.ink.nsColor
        textView.insertionPointColor = AereTheme.Swatch.accent.nsColor
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        ScribbleLabels.identify(textView, "aere.agentPane.composer", label: "Message")
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        hint.alignment = .right
        hint.maximumNumberOfLines = 1
        ScribbleLabels.identify(hint, "aere.agentPane.chipHint", label: "What goes with the message")
        [scroll, addButton, agentButton, modelButton, permissionButton, optionsButton, hint, sendButton, stopButton].forEach(addSubview)
        agentButton.isHidden = true
        modelButton.isHidden = true
        permissionButton.isHidden = true
        optionsButton.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Content

    func setFiles(_ files: [AgentPaneAttachment]) {
        let ids = files.map(\.id)
        guard ids != fileChips.map(\.attachment.id) else { return }
        fileChips.forEach { $0.removeFromSuperview() }
        fileChips = files.enumerated().map { index, file in
            let chip = AgentPaneFileChip(attachment: file, identifier: "aere.agentPane.file.\(index)", removable: true)
            chip.onRemove = onRemoveFile
            addSubview(chip)
            return chip
        }
        needsLayout = true
    }

    func setTokens(_ kinds: [AgentPaneChipKind]) {
        guard kinds != tokens.map(\.kind) else { return }
        tokens.forEach { $0.removeFromSuperview() }
        tokens = kinds.map { kind in
            let token = AgentPaneTokenView(kind: kind)
            token.onRemove = { [weak self] kind in self?.onRemoveToken?(kind) }
            addSubview(token)
            return token
        }
        needsLayout = true
    }

    // MARK: Layout

    private func textHeight(_ width: CGFloat) -> CGFloat {
        guard let lm = textView.layoutManager, let container = textView.textContainer else { return 22 }
        if abs(container.size.width - width) > 0.5 { container.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        lm.ensureLayout(for: container)
        let needed = lm.usedRect(for: container).height + 8
        // (2026-12-16) The scroll bar only when the message is taller than the box: with `autohidesScrollers` alone it
        // flashed over the empty box after a relaunch (laid out once before the field had its width).
        let scrolls = needed > Self.maxTextHeight + 0.5
        if scroll.hasVerticalScroller != scrolls { scroll.hasVerticalScroller = scrolls }
        return min(Self.maxTextHeight, max(22, needed))
    }

    private static let maxTextHeight: CGFloat = 160

    private func attachmentsHeight(_ width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        if !fileChips.isEmpty {
            y += AgentPaneFileChip.flow(fileChips, width: width, alignRight: false, origin: NSPoint(x: metrics.left, y: metrics.top + 4),
                                        apply: apply) + 6
        }
        if !tokens.isEmpty {
            var x: CGFloat = 0
            var rowY = y
            for token in tokens {
                let w = min(width, token.preferredWidth)
                if x > 0, x + w > width { x = 0; rowY += AgentPaneTokenView.height + 5 }
                if apply { token.frame = NSRect(x: metrics.left + x, y: metrics.top + rowY, width: w, height: AgentPaneTokenView.height) }
                x += w + 5
            }
            y = rowY + AgentPaneTokenView.height + 6
        }
        return y
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let m = metrics
        let inner = max(40, width - m.left - m.right - AereTheme.compactShadowOffset)
        return m.top + attachmentsHeight(inner, apply: false) + textHeight(inner) + barHeight(width: width) + AereTheme.compactShadowOffset
    }

    /// The chips in the bar, in order (hidden ones left out).
    private var pills: [AgentPanePillButton] {
        [agentButton, modelButton, permissionButton, optionsButton].filter { !$0.isHidden }
    }

    /// (Agents redesign PR 2) The chips line by line: the first line starts after +, every line ends before Send.
    private func barLines(width: CGFloat) -> [[AgentPanePillButton]] {
        let m = metrics
        let start = m.left - m.outdent + m.addSide + m.afterAdd
        let right = width - AereTheme.compactShadowOffset - m.right + m.actionOutdent - m.side - 8
        var lines: [[AgentPanePillButton]] = [[]]
        var x = start
        for pill in pills {
            let w = pill.intrinsicContentSize.width
            if !lines[lines.count - 1].isEmpty, x + w > right {
                lines.append([])
                x = start
            }
            lines[lines.count - 1].append(pill)
            x += w + m.pillGap
        }
        return lines
    }

    private func barHeight(width: CGFloat) -> CGFloat {
        metrics.bar + CGFloat(max(0, barLines(width: width).count - 1)) * metrics.line
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let m = metrics
        let inner = max(40, bounds.width - m.left - m.right - off)
        let y = m.top + attachmentsHeight(inner, apply: true)
        let th = textHeight(inner)
        scroll.frame = NSRect(x: m.left - 2, y: y, width: inner + 4, height: th)
        textView.frame.size.width = scroll.contentSize.width
        let barTop = bounds.height - off - barHeight(width: bounds.width)
        let side = m.side
        addButton.frame = NSRect(x: m.left - m.outdent, y: barTop + m.buttonY + floor((side - m.addSide) / 2), width: m.addSide, height: m.addSide)
        let start = addButton.frame.maxX + m.afterAdd
        let right = bounds.width - off - m.right + m.actionOutdent
        let action = isTurnRunning ? stopButton : sendButton
        let both = isTurnRunning && offersSendWhileRunning
        sendButton.isHidden = isTurnRunning && !both
        stopButton.isHidden = !isTurnRunning
        let room = right - side - 8 - (both ? side + 6 : 0)
        // (Agents redesign PR 2) Chips that don't fit go on to the next line (full labels; no short ones).
        let lines = barLines(width: bounds.width)
        var x = start
        for (index, line) in lines.enumerated() {
            x = start
            for pill in line {
                let w = min(pill.intrinsicContentSize.width, max(40, room - x))
                pill.frame = NSRect(x: x, y: barTop + m.pillY + CGFloat(index) * m.line, width: w, height: m.pillHeight)
                x += w + m.pillGap
            }
        }
        let lastLineY = barTop + CGFloat(max(0, lines.count - 1)) * m.line + m.buttonY
        action.frame = NSRect(x: right - side, y: lastLineY, width: side, height: side)
        if both { sendButton.frame = NSRect(x: right - 2 * side - 6, y: lastLineY, width: side, height: side) }
        let hintWidth = max(0, room - x)
        hint.isHidden = hintWidth < 50 || hint.stringValue.isEmpty
        hint.frame = NSRect(x: x, y: lastLineY + floor(side / 2) - 6, width: hintWidth, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let rect = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        let seed = AereTheme.seed(for: "aere.agentPane.composerCard")
        ScribbleCardPainter.drawCard(ctx, rect: rect, seed: seed, dark: dark, radius: metrics.radius, offset: off,
                                     lineWidth: metrics.stroke)
        if isDropTarget {
            let inner = rect.insetBy(dx: 5, dy: 5)
            ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark).copy(alpha: 0.08) ?? AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(1.6)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            let text = "Drop to attach" as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: AgentPaneWorkingView.handFont,
                                                             .foregroundColor: AereTheme.Swatch.accent.resolved(dark: dark)]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: inner.midX - size.width / 2, y: inner.minY + 8), withAttributes: attributes)
        }
    }
}
