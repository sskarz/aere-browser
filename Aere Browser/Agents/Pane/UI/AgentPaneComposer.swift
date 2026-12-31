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
//  a project's folders (and whether each thread gets its own copy) are set in the project's settings / Edit project
//  sheet, like Claude Projects; a chat outside a project picks its folder from + → Folder before its first message, and
//  the header line under the title says where it works. Chips that don't fit on one line go on to a second.
//
//  + (`aere.agentPane.add`) opens the add menu: a row of icons (Files ⌘U, Photos, Screenshot) and what goes with the
//  message (`aere.agentPane.chip.<kind>`: This page, All tabs, History). The model, permissions and thinking chips show
//  only what the agent itself offers (ACP session config options, Codex's model list); an agent that offers none of one
//  shows no chip for it. Files also come in by paste (⌘V of files or a picture) and by dropping
//  them on the pane. Every control is an AppKit view tests press with real clicks.
//

import AereAgentKit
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
    /// (Beta 60, a6 Option A) Esc clears an attached reply quote bar when no menu is open.
    var onClearReply: (() -> Bool)?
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
        if event.keyCode == 53, modifiers.isEmpty, !hasMarkedText(), onClearReply?() == true { return }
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
        let isNewlineModifier = !modifiers.isDisjoint(with: [.shift, .option]) && modifiers.isDisjoint(with: [.command, .control])
        if isReturn, isNewlineModifier, !hasMarkedText() {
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

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return super.insertNewlineIgnoringFieldEditor(sender) }
        insertNewlineContinuingList()
    }

    override func insertLineBreak(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return super.insertLineBreak(sender) }
        insertNewlineContinuingList()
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

    /// Where something is being typed, in `view`: the caret of a box with words and the keyboard in it.
    func caret(in view: NSView) -> CGPoint? {
        guard !string.isEmpty, let window, window.firstResponder === self else { return nil }
        let onScreen = firstRect(forCharacterRange: NSRange(location: selectedRange().upperBound, length: 0), actualRange: nil)
        guard onScreen.height > 0 else { return nil }
        let rect = window.convertFromScreen(onScreen)
        return view.convert(CGPoint(x: rect.midX, y: rect.midY), from: nil)
    }
}

/// A round button with a drawn glyph: + (add), ↑ (send, ink), ■ (stop, red ring).
final class AgentPaneRoundButton: ScribbleDrawnButton {
    enum Glyph { case plus, send, stop }
    var glyph: Glyph { didSet { needsDisplay = true } }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    static let side: CGFloat = 32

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
        let circle = bounds.insetBy(dx: 1, dy: 1).offsetBy(dx: lift, dy: lift)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "round")
        ctx.saveGState()
        if !isEnabled { ctx.setAlpha(0.35) }
        switch glyph {
        case .plus:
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
            ScribbleStop.draw(ctx, circle: circle, seed: seed, dark: dark, hovering: isHovering && isEnabled)
        }
        ctx.restoreGState()
    }
}

/// One of the box's choices, opens a menu: "Opus 4.5 ⌄", "Think: high ⌄". Plain words with a soft face under the pointer.
final class AgentPanePillButton: ScribbleDrawnButton {
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    /// Keeps its face while its menu is open.
    var isOpen = false { didSet { if isOpen != oldValue { needsDisplay = true } } }
    /// (Agents redesign PR 2) A logo before the label (the agent chip).
    var logo: AgentBrandLogo? { didSet { if logo != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    /// (Permission modes) A symbol before the label, not when it is short. The whole of it red for a mode that asks nothing.
    var glyph: ScribbleGlyph? { didSet { if glyph != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var isRed = false { didSet { if isRed != oldValue { needsDisplay = true } } }
    /// What it says when the bar has no room for all four choices on one line ("High" for "Think: high", a model without its
    /// provider). One with a logo shows the logo alone. The whole words stay in the tooltip and for VoiceOver.
    var shortTitle: String? { didSet { if shortTitle != oldValue { needsDisplay = true } } }
    /// What pays, on a model: always whole, also where its name is cut.
    var pay: AgentPay? { didSet { if pay != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    /// Set by the box, from the room it has.
    fileprivate(set) var isShort = false { didSet { if isShort != oldValue { needsDisplay = true } } }
    /// Stands closer to the next one, where even the short words are a little too wide.
    fileprivate(set) var isTight = false { didSet { if isTight != oldValue { needsDisplay = true } } }
    /// "…" while a change is on its way to the agent.
    var isBusy = false { didSet { if isBusy != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    var style = AgentPaneStyle.side { didSet { if style.kind != oldValue.kind { invalidateIntrinsicContentSize(); needsDisplay = true } } }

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

    /// From the edge to the words (or the logo), and between the parts.
    private func side(tight: Bool) -> CGFloat { style.kind == .page ? (tight ? 5 : 9) : tight ? 3.5 : 5 }
    private func partGap(tight: Bool) -> CGFloat { style.kind == .page ? (tight ? 4 : 6) : tight ? 3 : 4 }
    private static let chevronWidth: CGFloat = 8
    private static let logoSide: CGFloat = 16

    private func words(short: Bool, countingBusy: Bool = true) -> String {
        let words = !short ? title : logo != nil ? "" : shortTitle ?? title
        return isBusy && countingBusy ? "\(words)…" : words
    }

    /// The width it wants, with all its words or `short`.
    func width(short: Bool, tight: Bool = false, countingBusy: Bool = true) -> CGFloat {
        let shown = words(short: short, countingBusy: countingBusy), side = side(tight: tight), partGap = partGap(tight: tight)
        let text = shown.isEmpty ? 0 : ceil((shown as NSString).size(withAttributes: [.font: style.pillFont]).width) + 1 + partGap
        return 2 * side + (logo == nil && (glyph == nil || short) ? 0 : Self.logoSide + partGap) + text + payWidth(tight: tight) + Self.chevronWidth
    }

    fileprivate func payWidth(tight: Bool) -> CGFloat { pay.map { AgentPayTag.width($0) + partGap(tight: tight) + 1 } ?? 0 }

    override var intrinsicContentSize: NSSize { NSSize(width: width(short: false), height: style.pillHeight) }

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
        if isHovering || isOpen || isHighlighted {
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil))
            ctx.setFillColor((isOpen ? AereTheme.Swatch.field : .hover).cgColor(dark: dark))
            ctx.fillPath()
        }
        let side = side(tight: isTight), partGap = partGap(tight: isTight)
        let face: AereTheme.Swatch = !isEnabled ? .inkFaint : isRed ? .accent : .ink
        var x = side
        if let logo {
            logo.draw(in: CGRect(x: x, y: (bounds.height - Self.logoSide) / 2, width: Self.logoSide, height: Self.logoSide), ctx: ctx, dark: dark)
            x += Self.logoSide + partGap
        } else if let glyph, !isShort {
            let box = CGRect(x: x, y: (bounds.height - Self.logoSide) / 2, width: Self.logoSide, height: Self.logoSide)
            ctx.addPath(glyph.path(in: box, seed: AereTheme.seed(for: glyph.rawValue)))
            ctx.setStrokeColor(face.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            x += Self.logoSide + partGap
        }
        let shown = words(short: isShort)
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.pillFont, .foregroundColor: face.resolved(dark: dark), .paragraphStyle: cut,
        ]
        let size = (shown as NSString).size(withAttributes: attributes)
        let right = bounds.width - side - Self.chevronWidth
        let tag = payWidth(tight: isTight), room = max(0, right - partGap - tag - x)
        (shown as NSString).draw(with: NSRect(x: x, y: (bounds.height - size.height) / 2, width: room, height: size.height),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        if let pay { AgentPayTag.draw(pay, at: CGPoint(x: x + min(room, ceil(size.width)) + partGap + 1, y: bounds.height / 2), ctx, dark: dark) }
        drawChevron(ctx, at: CGPoint(x: right, y: bounds.height / 2 - 1.5), dark: dark)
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
}

/// A context token in the composer ("This tab ×"): what goes with the next message. × turns it off.
final class AgentPaneTokenView: FlippedDrawnView {
    let kind: AgentPaneChipKind
    let removeButton = NSButton(title: "", target: nil, action: nil)
    private let text = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12, weight: .medium), selectable: false)
    var onRemove: ((AgentPaneChipKind) -> Void)?
    static let height: CGFloat = 24

    init(kind: AgentPaneChipKind, title: String? = nil) {
        self.kind = kind
        super.init(frame: .zero)
        let title = title ?? kind.title
        text.stringValue = title
        text.lineBreakMode = .byTruncatingTail
        text.maximumNumberOfLines = 1
        addSubview(text)
        ScribbleLabels.identify(self, "aere.agentPane.token.\(kind.rawValue)", label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        removeButton.isBordered = false
        removeButton.attributedTitle = NSAttributedString(string: "×", attributes: [
            .font: AereTheme.nsBodyFont(size: 12, weight: .bold), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        removeButton.target = self
        removeButton.action = #selector(removePressed)
        removeButton.refusesFirstResponder = true
        ScribbleLabels.identify(removeButton, "aere.agentPane.token.\(kind.rawValue).remove", label: "Don't send \(title)")
        addSubview(removeButton)
        toolTip = Self.help(kind)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func help(_ kind: AgentPaneChipKind) -> String {
        kind == .part ? "What you picked goes with the next message" : "Sends the text you picked on the page with the next message"
    }

    var preferredWidth: CGFloat { ceil(text.attributedStringValue.size().width) + 47 }

    @objc private func removePressed() { onRemove?(kind) }

    override func layout() {
        super.layout()
        text.frame = NSRect(x: 23, y: 4, width: max(0, bounds.width - 42), height: 17)
        removeButton.frame = NSRect(x: bounds.width - 19, y: 4, width: 14, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        AgentPaneStyle.drawField(ctx, bounds, radius: 7, dark: dark)
        if kind == .part {
            // A corner of a frame, picked.
            let g = CGRect(x: 8, y: 7, width: 10, height: 10)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.stroke(g.insetBy(dx: 1, dy: 1))
            return
        }
        // A tiny glyph: three lines of text for the picked selection.
        let g = CGRect(x: 8, y: 7, width: 10, height: 10)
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

/// (Beta 60, a6 Option A) Attached Quote Bar docked inside the composer above the text input when replying to a message.
final class AgentPaneReplyBarView: FlippedDrawnView {
    private let speakerLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5, weight: .semibold), swatch: .ink, selectable: false)
    private let excerptLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 11.5), swatch: .inkSecondary, selectable: false)
    let clearButton = NSButton(title: "", target: nil, action: nil)
    var onClear: (() -> Void)?

    var style = AgentPaneStyle.side {
        didSet {
            guard style.scale != oldValue.scale else { return }
            speakerLabel.font = AereTheme.nsBodyFont(size: style.sized(11.5), weight: .semibold)
            excerptLabel.font = AereTheme.nsBodyFont(size: style.sized(11.5))
            needsLayout = true
        }
    }

    var replyTo: AgentMessageReply? {
        didSet {
            guard replyTo != oldValue else { return }
            apply()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        speakerLabel.maximumNumberOfLines = 1
        speakerLabel.lineBreakMode = .byTruncatingTail
        excerptLabel.maximumNumberOfLines = 1
        excerptLabel.lineBreakMode = .byTruncatingTail
        clearButton.isBordered = false
        clearButton.attributedTitle = NSAttributedString(string: "\u{00D7}", attributes: [
            .font: AereTheme.nsBodyFont(size: 13, weight: .bold),
            .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
        ])
        clearButton.target = self
        clearButton.action = #selector(clearPressed)
        clearButton.refusesFirstResponder = true
        clearButton.toolTip = "Cancel reply (Esc)"
        ScribbleLabels.identify(self, "aere.agentPane.replyBar", label: "Replying to message")
        ScribbleLabels.identify(clearButton, "aere.agentPane.replyBar.clear", label: "Cancel reply")
        [speakerLabel, excerptLabel, clearButton].forEach(addSubview)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func clearPressed() { onClear?() }

    private func apply() {
        guard let replyTo = replyTo?.sanitized() else {
            isHidden = true
            speakerLabel.stringValue = ""
            excerptLabel.stringValue = ""
            return
        }
        isHidden = false
        speakerLabel.stringValue = replyTo.speaker.isEmpty ? "Message" : replyTo.speaker
        excerptLabel.stringValue = replyTo.excerpt
        setAccessibilityValue("\(speakerLabel.stringValue): \(replyTo.excerpt)")
        needsLayout = true
        needsDisplay = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        replyTo == nil ? 0 : style.room(32)
    }

    override func layout() {
        super.layout()
        guard replyTo != nil else { return }
        let clearW: CGFloat = 22
        let left: CGFloat = 10
        let available = max(20, bounds.width - left - clearW - 6)
        let speakerW = min(available * 0.4, ceil(speakerLabel.attributedStringValue.size().width) + 4)
        let midY = floor((bounds.height - style.room(16)) / 2)
        speakerLabel.frame = NSRect(x: left, y: midY, width: speakerW, height: style.room(16))
        excerptLabel.frame = NSRect(x: left + speakerW + 6, y: midY, width: max(0, available - speakerW - 6), height: style.room(16))
        clearButton.frame = NSRect(x: bounds.width - clearW - 2, y: floor((bounds.height - 20) / 2), width: clearW, height: 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard replyTo != nil, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        AgentPaneStyle.drawField(ctx, bounds, radius: 8, dark: dark)
        let bar = CGRect(x: 3, y: 6, width: 2.5, height: max(4, bounds.height - 12))
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 1.25, cornerHeight: 1.25, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
    }
}

/// The composer card.
final class AgentPaneComposerView: FlippedDrawnView {
    let scroll = NSScrollView()
    let textView: AgentPaneComposerTextView
    let replyBar = AgentPaneReplyBarView(frame: .zero)
    let addButton = AgentPaneRoundButton(glyph: .plus, identifier: "aere.agentPane.add", label: "Add files, images or folders")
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
    private var tokenPart: String?
    /// Something waits in the box: words, files, or a picked selection.
    var hasContent: Bool { !textView.string.isEmpty || !fileChips.isEmpty || !tokens.isEmpty || replyBar.replyTo != nil }
    var onRemoveFile: ((UUID) -> Void)? { didSet { fileChips.forEach { $0.onRemove = onRemoveFile } } }
    var onRemoveToken: ((AgentPaneChipKind) -> Void)?
    var replyTo: AgentMessageReply? {
        get { replyBar.replyTo }
        set {
            guard replyBar.replyTo != newValue else { return }
            replyBar.replyTo = newValue
            needsLayout = true
            superview?.needsLayout = true
        }
    }
    var onClearReply: (() -> Void)? {
        get { replyBar.onClear }
        set { replyBar.onClear = newValue }
    }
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

    /// How the chat it belongs to is drawn. The box has the one hand-drawn outline there is; its choices have none.
    var style = AgentPaneStyle.side {
        didSet {
            guard !style.isSameSize(as: oldValue) else { return }
            textView.font = style.composerFont
            replyBar.style = style
            for pill in [agentButton, modelButton, permissionButton, optionsButton] { pill.style = style }
            needsLayout = true
            needsDisplay = true
            superview?.needsLayout = true
        }
    }

    /// The box's measures.
    private struct Metrics {
        var left: CGFloat = 18
        var right: CGFloat = 12
        var top: CGFloat = 11  // (the text has 4 of its own)
        /// The buttons' line, to the box's edge, and one more line of choices.
        var bar: CGFloat = 8 + 34 + 11
        var line: CGFloat = 34
        /// From the top of that line to its buttons and choices.
        var buttonY: CGFloat = 8
        var pillY: CGFloat = 9
        /// The round buttons, and how far past the text's left edge + starts.
        var side: CGFloat = 34
        var addSide: CGFloat = 32
        var outdent: CGFloat = 8
        var afterAdd: CGFloat = 2
        var pillGap: CGFloat = 2
        /// Between the choices and Send or Stop.
        var beforeAction: CGFloat = 8
        var radius: CGFloat = 17
        var stroke: CGFloat = 1.9

        init(_ style: AgentPaneStyle) {
            if style.kind != .page { afterAdd = 0; pillGap = 0 }
            guard style.kind == .side else { return }
            left = 15
            right = 9
            top = 8
            bar = 8 + 32 + 9
            line = 32
            side = 32
            addSide = 30
            outdent = 7
            beforeAction = 4
            radius = 15
            stroke = 1.8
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
        textView.font = style.composerFont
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
        [replyBar, scroll, addButton, agentButton, modelButton, permissionButton, optionsButton, hint, sendButton, stopButton].forEach(addSubview)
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

    /// `part`: what is picked on a design, by its name.
    func setTokens(_ kinds: [AgentPaneChipKind], part: String? = nil) {
        let part = kinds.contains(.part) ? part : nil
        guard kinds != tokens.map(\.kind) || part != tokenPart else { return }
        tokenPart = part
        tokens.forEach { $0.removeFromSuperview() }
        tokens = kinds.map { kind in
            let token = AgentPaneTokenView(kind: kind, title: kind == .part ? part : nil)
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
        let scrolls = needed > maxTextHeight + 0.5
        if scroll.hasVerticalScroller != scrolls { scroll.hasVerticalScroller = scrolls }
        return min(maxTextHeight, max(style.room(22), needed))
    }

    private var maxTextHeight: CGFloat { style.room(160) }

    private func attachmentsHeight(_ width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        let replyHeight = replyBar.height(forWidth: width)
        if replyHeight > 0 {
            if apply { replyBar.frame = NSRect(x: metrics.left, y: metrics.top + y, width: width, height: replyHeight) }
            y += replyHeight + 6
        }
        if !fileChips.isEmpty {
            y += AgentPaneFileChip.flow(fileChips, width: width, alignRight: false, origin: NSPoint(x: metrics.left, y: metrics.top + y + 4),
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

    /// Send shows beside Stop.
    private var showsBoth: Bool { isTurnRunning && offersSendWhileRunning }

    /// Where the choices start in the bar, and the most they may reach.
    private func barRoom(width: CGFloat) -> (start: CGFloat, end: CGFloat) {
        let m = metrics
        // Without a + (a chat on another machine) they begin where it would.
        return (m.left - m.outdent + (addButton.isHidden ? 0 : m.addSide + m.afterAdd), width - AereTheme.compactShadowOffset - m.right - m.side - m.beforeAction)
    }

    /// The four choices as the bar shows them: line by line, each with its width.
    private struct BarPlan {
        var short: [AgentPanePillButton] = []
        var isTight = false
        var lines: [[(pill: AgentPanePillButton, width: CGFloat)]] = [[]]
    }

    /// The least a model is cut to: some of its name, and what pays for it.
    private func leastModelWidth(tight: Bool) -> CGFloat { 64 + modelButton.payWidth(tight: tight) }

    /// The choices say less so that they stay on one line: first the thinking level ("High"), then the agent (its logo), then
    /// the model (without its provider), then what it may do ("Ask", without its symbol). Still too wide, they stand closer together, then the model alone is cut. Under
    /// `leastModelWidth` they take a second line, still in short words, never a third. The "…" of a choice that is changing
    /// never counts: it takes the room there is. Whether it is one line or two is decided with Send's place beside Stop kept
    /// free, so the box is as high while the agent works, with and without Send, as before.
    private func barPlan(width: CGFloat) -> BarPlan {
        let pills = pills, room = barRoom(width: width), gap = metrics.pillGap
        guard !pills.isEmpty else { return BarPlan() }
        let whole = room.end - room.start, besideStop = whole - metrics.side - 6
        let last = isTurnRunning ? besideStop : whole
        func total(_ pills: [AgentPanePillButton], _ short: [AgentPanePillButton], tight: Bool = false) -> CGFloat {
            pills.reduce(CGFloat(pills.count - 1) * gap) { $0 + $1.width(short: short.contains($1), tight: tight, countingBusy: false) }
        }
        let steps: [[AgentPanePillButton]] = [[], [optionsButton], [optionsButton, agentButton], [optionsButton, agentButton, modelButton],
                                              [optionsButton, agentButton, modelButton, permissionButton]]
        let short = steps[4]
        func least(_ pills: [AgentPanePillButton], tight: Bool = false) -> CGFloat {
            total(pills, short, tight: tight)
                - (pills.contains(modelButton) ? max(0, modelButton.width(short: true, tight: tight, countingBusy: false) - leastModelWidth(tight: tight)) : 0)
        }
        func line(_ pills: [AgentPanePillButton], _ short: [AgentPanePillButton], tight: Bool = false,
                  in space: CGFloat) -> [(pill: AgentPanePillButton, width: CGFloat)] {
            var line = pills.map { (pill: $0, width: $0.width(short: short.contains($0), tight: tight)) }
            var over = line.reduce(CGFloat(line.count - 1) * gap) { $0 + $1.width } - space
            if over > 0, let model = line.firstIndex(where: { $0.pill === modelButton }) {
                let cut = min(over, max(0, line[model].width - leastModelWidth(tight: tight)))
                line[model].width -= cut
                over -= cut
            }
            // (A choice that is changing on a full line, or a very long permission or thinking level: the widest give way.)
            // (Of the model what pays stays whole.)
            func room(_ at: Int) -> CGFloat { line[at].width - 40 - (line[at].pill === modelButton ? modelButton.payWidth(tight: tight) : 0) }
            while over > 0.5, let widest = line.indices.max(by: { room($0) < room($1) }), room(widest) > 0 {
                let next = line.indices.filter { $0 != widest }.map(room).max() ?? 0
                let cut = min(over, max(min(1, room(widest)), room(widest) - max(next, 0)))
                line[widest].width -= cut
                over -= cut
            }
            return line
        }
        if pills.count == 1 || least(pills, tight: true) <= besideStop {
            if let step = steps.first(where: { total(pills, $0) <= last }) { return BarPlan(short: step, lines: [line(pills, step, in: last)]) }
            return BarPlan(short: short, isTight: true, lines: [line(pills, short, tight: true, in: last)])
        }
        // As many as fit on the first line, best with the model's name whole. (Send is beside the last one only.)
        let first = whole + metrics.side + metrics.beforeAction
        let splits = (1..<pills.count).reversed()
        let split = splits.first { total(Array(pills[..<$0]), short) <= first && total(Array(pills[$0...]), short) <= besideStop }
            ?? splits.first { least(Array(pills[..<$0])) <= first && least(Array(pills[$0...])) <= besideStop } ?? min(2, pills.count - 1)
        return BarPlan(short: short, lines: [line(Array(pills[..<split]), short, in: first), line(Array(pills[split...]), short, in: last)])
    }

    private func barHeight(width: CGFloat) -> CGFloat {
        metrics.bar + CGFloat(max(0, barPlan(width: width).lines.count - 1)) * metrics.line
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
        let (start, end) = barRoom(width: bounds.width)
        let right = bounds.width - off - m.right
        let action = isTurnRunning ? stopButton : sendButton
        let both = showsBoth
        sendButton.isHidden = isTurnRunning && !both
        stopButton.isHidden = !isTurnRunning
        let room = end - (both ? side + 6 : 0)
        let plan = barPlan(width: bounds.width), lines = plan.lines
        pills.forEach { pill in
            pill.isShort = plan.short.contains(pill)
            pill.isTight = plan.isTight
        }
        var x = start
        for (index, line) in lines.enumerated() {
            x = start
            for (pill, w) in line {
                pill.frame = NSRect(x: x, y: barTop + m.pillY + CGFloat(index) * m.line, width: w, height: style.pillHeight)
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
