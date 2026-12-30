//
//  AgentPaneMenu.swift
//  Aere Browser
//
//  (Agent pane redesign) The pane's own pop-up menus: the add menu (+), the model menu and the options menu. A paper
//  card that rises from its button inside the pane (`aere.agentPane.menu`), not an NSMenu: tests press its rows with
//  real clicks, and it looks like the rest of Aere. A click outside it, Esc, or picking a row that isn't a toggle
//  closes it. Rows: section headings, plain actions, choices with a red tick on the current one, toggles that stay open
//  (page context), and tiles: a row of small drawn icons with a word under each (the add menu's Files · Images ·
//  Folder: smaller and quicker to read than a list). A menu can open another in its place, which has a way back at its top
//  (`addHead`): the folders behind Folder, and a folder's own page. The usage menu has one row that unfolds what is under it
//  (`fold`, `AgentUsageDetailsView`).
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

struct AgentPaneMenuItem {
    enum Kind { case heading, action, choice, toggle, note, tile, meter, separator, fold, usage, folder }
    var kind: Kind
    /// The row's identifier (`aere.agentPane.add.files`, `aere.agentPane.option.model.2`); headings have none.
    var id: String
    var title: String
    var detail: String?
    var shortcut: String?
    /// Choice: the current one. Toggle: on.
    var isOn = false
    var isEnabled = true
    /// Tile: its icon. A choice or action: before the title (a choice's tick is at the right then).
    var glyph: ScribbleGlyph?
    /// The tooltip, when it says more than `detail`.
    var help: String?
    /// (Agents redesign PR 2) An agent's logo before the title (the agent menu).
    var logo: AgentBrandLogo?
    /// (Inkwell) Meter: the words on the right ("31% used · resets 4:10 PM"), the bar under the row (0…1, nil: none) and
    /// the bar's colour.
    var value: String?
    var fraction: Double?
    var tone: AereTheme.Swatch = .ink
    /// (Permission modes) A few quiet words at the right, or a button there (`onUse`).
    var tag: String?
    var use: String?
    /// The current choice is known by the row's face, not by a tick: something else stands at the right.
    var isLitWhenOn = false
    /// The symbol and the words in red.
    var isRed = false
    /// A heading over models: what pays for them. A model: that it costs nothing, where the others there do.
    var pay: AgentPay?

    /// Who models come from, and what pays for them.
    static func models(of name: String, pay: AgentPay?) -> AgentPaneMenuItem {
        var item = heading(name)
        item.pay = pay
        return item
    }

    /// Folder: `isOn`, the chat has it, and it opens a page of its own. It waits for the agent's answer to be done.
    var isWaiting = false
    /// Tile: how many the chat has (`isWaiting`: one of them waits).
    var badge: Int?

    /// Usage: what the fold over it shows when it is open.
    var usage: RemoteUsage?
    var span = RemoteUsage.Span.reply
    /// It is set off from what is over it by a line. An action: with an arrow at its end, since it goes somewhere.
    var isApart = false

    /// A row that unfolds the `usage` under it.
    static func fold(_ id: String, _ title: String, value: String, isOpen: Bool, usage: RemoteUsage, span: RemoteUsage.Span) -> [AgentPaneMenuItem] {
        var fold = AgentPaneMenuItem(kind: .fold, id: id, title: title, isOn: isOpen, isApart: true)
        fold.value = value
        return [fold, AgentPaneMenuItem(kind: .usage, id: "", title: "", usage: usage, span: span)]
    }

    static func meter(_ id: String, _ title: String, value: String, fraction: Double?, tone: AereTheme.Swatch) -> AgentPaneMenuItem {
        var item = AgentPaneMenuItem(kind: .meter, id: id, title: title)
        item.value = value
        item.fraction = fraction.map { min(1, max(0, $0)) }
        item.tone = tone
        return item
    }

    static func tile(_ id: String, _ title: String, glyph: ScribbleGlyph, help: String, isEnabled: Bool = true) -> AgentPaneMenuItem {
        AgentPaneMenuItem(kind: .tile, id: id, title: title, detail: help, isEnabled: isEnabled, glyph: glyph)
    }

    static let separator = AgentPaneMenuItem(kind: .separator, id: "", title: "")
    static func heading(_ title: String) -> AgentPaneMenuItem { AgentPaneMenuItem(kind: .heading, id: "", title: title) }
    static func note(_ title: String) -> AgentPaneMenuItem { AgentPaneMenuItem(kind: .note, id: "", title: title) }
}

/// One pressable row.
final class AgentPaneMenuRow: ScribbleDrawnButton {
    /// A row that stands for something with a menu of its own (a chat in the History).
    var itemMenu: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { itemMenu?() }
    /// The button at the right was pressed.
    var onUse: (() -> Void)?
    private var useButton: ScribbleNSButton?
    var item: AgentPaneMenuItem {
        didSet {
            if oldValue.use != item.use { showUse() }
            if oldValue.tag != item.tag || oldValue.use != item.use { measuredWidth = nil }
            // (Review) Only what `wordsWidth` reads clears the memo: a row reused while the person types keeps it.
            if oldValue.kind != item.kind || oldValue.title != item.title || oldValue.detail != item.detail
                || oldValue.shortcut != item.shortcut || (oldValue.logo == nil) != (item.logo == nil)
                || oldValue.value != item.value || oldValue.pay != item.pay { measuredWidth = nil }
            if item.kind == .heading || item.pay != oldValue.pay { setAccessibilityLabel(headingWords) }
            isEnabled = item.isEnabled
            if item.kind == .choice || item.kind == .toggle { setAccessibilityValue(item.isOn ? "on" : "off") }
            if item.kind == .meter { setAccessibilityValue(item.value) }
            if item.kind == .fold { sayFold() }
            if item.kind == .folder || item.kind == .tile { sayFolder() }
            if item.kind == .folder, oldValue.isWaiting, !item.isWaiting, item.isOn { ink() }
            toolTip = item.help ?? item.detail
            needsDisplay = true
        }
    }
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    /// (PR agent commands) The row the arrow keys are on (the "/" menu): drawn like a hovered row, and selected for
    /// VoiceOver.
    var isKeyed = false {
        didSet {
            guard isKeyed != oldValue else { return }
            setAccessibilitySelected(isKeyed)
            needsDisplay = true
        }
    }
    /// Fold: how far it is open (0…1); its arrow turns with it.
    var unfolded: CGFloat = 0 { didSet { if unfolded != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    /// (Perf) `wordsWidth`, measured once per item.
    private var measuredWidth: CGFloat?

    init(item: AgentPaneMenuItem) {
        self.item = item
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        isEnabled = item.isEnabled
        ScribbleLabels.identify(self, item.id, label: item.title)
        if item.kind == .choice || item.kind == .toggle {
            setAccessibilityValue(item.isOn ? "on" : "off")
        }
        if item.kind == .meter { setAccessibilityValue(item.value) }
        if item.kind == .heading || item.pay != nil { setAccessibilityLabel(headingWords) }
        if item.kind == .fold { sayFold() }
        if item.kind == .folder || item.kind == .tile { sayFolder() }
        toolTip = item.help ?? item.detail
        if item.kind == .separator { setAccessibilityElement(false) }
        showUse()
    }

    private func showUse() {
        useButton?.removeFromSuperview()
        useButton = nil
        guard let words = item.use else { return }
        let button = ScribbleNSButton(frame: .zero)
        button.look = .flat
        button.titleSize = 11
        button.title = words
        button.refusesFirstResponder = true
        ScribbleLabels.identify(button, item.id + ".use", label: "\(words): \(item.title)")
        button.target = self
        button.action = #selector(usePressed)
        addSubview(button)
        useButton = button
        needsLayout = true
        guard window != nil, !AereTheme.reduceMotion else { return }
        button.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            button.animator().alphaValue = 1
        }
    }

    @objc private func usePressed() { onUse?() }

    /// (VoiceOver doesn't look inside a button: the row has the one in it as an action.)
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let words = item.use else { return nil }
        return [NSAccessibilityCustomAction(name: words) { [weak self] in
            self?.usePressed()
            return self != nil
        }]
    }

    override func layout() {
        super.layout()
        guard let useButton else { return }
        let size = useButton.intrinsicContentSize, height = min(liftsButton ? 19 : 24, size.height)
        useButton.frame = NSRect(x: bounds.width - 8 - size.width, y: liftsButton ? 3 : (bounds.height - height) / 2, width: size.width, height: height)
    }

    /// In a narrow pane the button stands beside the title alone, so that the line below it is whole.
    var liftsButton: Bool {
        guard useButton != nil, let detail = item.detail else { return false }
        return 40 + ceil((detail as NSString).size(withAttributes: [.font: Self.detailFont]).width) + trailing > bounds.width
    }

    /// What the tag or the button takes at the right.
    private var trailing: CGFloat {
        if let useButton { return useButton.intrinsicContentSize.width + 12 }
        return item.tag.map { ceil(($0 as NSString).size(withAttributes: [.font: Self.detailFont]).width) + 14 } ?? 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func sayFolder() {
        if item.kind == .tile {
            setAccessibilityValue(item.badge)
        } else {
            setAccessibilityValue(item.isWaiting ? "waiting" : item.isOn ? "on" : "off")
        }
    }

    /// The folder that waited has joined: its tick is drawn, and the dashes go.
    private var inking = InkTween(1)

    private func ink() {
        inking = InkTween(0)
        inking.onStep = { [weak self] in self?.needsDisplay = true }
        inking.go(to: 1, in: self)
    }

    private func sayFold() {
        setAccessibilityValue(item.value)
        setAccessibilityExpanded(item.isOn)
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static let titleFont = AereTheme.nsBodyFont(size: 12.5, weight: .medium)
    static let detailFont = AereTheme.nsBodyFont(size: 10.5)
    static let noteFont = AereTheme.nsBodyFont(size: 10.5)

    static let payTitleFont = AereTheme.nsBodyFont(size: 12.5, weight: .semibold)

    private var headingWords: String { [item.title, item.pay?.name, item.pay?.source].compactMap { $0 }.joined(separator: ", ") }

    /// The width the row's words need (`AgentPaneMenuView.preferredWidth`; not for tiles).
    var wordsWidth: CGFloat {
        if let measuredWidth { return measuredWidth }
        let width: CGFloat
        if item.kind == .meter || item.kind == .fold {
            let value = ((item.value ?? "") as NSString).size(withAttributes: [.font: AereTheme.nsBodyFont(size: 11.5)]).width
            width = (item.title as NSString).size(withAttributes: [.font: Self.titleFont]).width + value + 40
        } else if item.kind == .heading, let pay = item.pay {
            let source = pay.source.map { ($0 as NSString).size(withAttributes: [.font: Self.detailFont]).width + 16 } ?? 0
            width = (item.title as NSString).size(withAttributes: [.font: Self.payTitleFont]).width + 8 + AgentPayTag.width(pay) + source + 24
        } else {
            let title = (item.title as NSString).size(withAttributes: [.font: Self.titleFont]).width
            let detail = item.kind == .toggle ? 0
                : item.detail.map { ($0 as NSString).size(withAttributes: [.font: Self.detailFont]).width } ?? 0
            let shortcut: CGFloat = item.shortcut == nil ? 0 : 44
            width = max(title + shortcut, detail) + 44 + (item.logo == nil ? 0 : 26) + (item.glyph == nil ? 0 : 20) + trailing
                + (item.pay.map { AgentPayTag.width($0) + 10 } ?? 0) + (item.kind == .folder && item.isOn ? 16 : 0)
        }
        measuredWidth = width
        return width
    }

    /// (Perf) A row kept for the same item in a menu's new rows: as a new row would be (not hovered, not keyed).
    /// Its tracking area is made again too, so the pointer over it counts as entering it, as over a new row.
    func resetForReuse() {
        isHovering = false
        isKeyed = false
        updateTrackingAreas()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        switch item.kind {
        case .heading: return item.pay == nil ? 24 : 30
        case .separator: return 9
        case .note:
            // (Agents redesign PR 2) Notes wrap (the agent menu's footnote is two lines).
            let rect = (item.title as NSString).boundingRect(with: NSSize(width: max(40, width - 20), height: 200),
                                                             options: [.usesLineFragmentOrigin], attributes: [.font: Self.noteFont])
            return max(22, ceil(rect.height) + 10)
        case .tile: return 52
        case .meter: return item.fraction == nil ? 24 : 32
        case .fold: return 36
        case .folder: return 30
        case .action where item.isApart: return 36
        case .toggle: return 28   // (2026-12-12) one line; what it sends is the tooltip
        default: return item.detail == nil ? 28 : 40
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
        // (Scrolled away from under a pointer that rests, it isn't told that the pointer left. `visibleRect` alone is the
        // whole list's: a view that doesn't clip can show more than its bounds.)
        if isHovering, let window,
           !visibleRect.intersection(bounds).contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { isHovering = false }
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if item.kind == .heading, let pay = item.pay {
            drawPayHeading(pay, ctx, dark: dark)
            return
        }
        if item.kind == .heading {
            let cut = NSMutableParagraphStyle()
            cut.lineBreakMode = .byTruncatingTail
            (item.title.uppercased() as NSString).draw(
                with: NSRect(x: 10, y: 8, width: max(0, bounds.width - 20), height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [.font: AereTheme.nsBodyFont(size: 10, weight: .bold), .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
                             .kern: 0.6, .paragraphStyle: cut])
            return
        }
        if item.kind == .separator {
            ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: dark))
            ctx.fill(CGRect(x: 8, y: 4, width: max(0, bounds.width - 16), height: 1))
            return
        }
        if item.kind == .note {
            (item.title as NSString).draw(with: NSRect(x: 10, y: 4, width: max(0, bounds.width - 20), height: bounds.height - 6),
                                          options: [.usesLineFragmentOrigin], attributes: [
                .font: Self.noteFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ])
            return
        }
        if item.kind == .tile {
            drawTile(ctx, dark: dark)
            return
        }
        if item.kind == .meter {
            drawMeter(ctx, dark: dark)
            return
        }
        if item.isApart {
            ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: dark))
            ctx.fill(CGRect(x: 10, y: 2, width: max(0, bounds.width - 20), height: 1))
        }
        let isLit = item.isLitWhenOn && item.isOn
        if ((isHovering || isHighlighted || isKeyed) && isEnabled) || isLit {
            let box = item.isApart ? CGRect(x: 3, y: 5, width: max(0, bounds.width - 6), height: bounds.height - 7) : bounds.insetBy(dx: 3, dy: 1)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor((isLit ? AereTheme.Swatch.field : .paper).cgColor(dark: dark))
            ctx.fillPath()
        }
        if item.kind == .fold { return drawFold(ctx, dark: dark) }
        if item.kind == .folder { return drawFolder(ctx, inked: min(1, max(0, inking.value)), dark: dark) }
        let ink = (!isEnabled ? AereTheme.Swatch.inkFaint : item.isRed ? .accent : .ink).resolved(dark: dark)
        if item.isApart { drawArrow(ctx, turned: 0, dark: dark) }
        var x: CGFloat = 10
        if item.kind == .choice || item.kind == .toggle {
            // A box for toggles, room for a tick for choices.
            let mark = CGRect(x: item.glyph == nil ? 10 : bounds.width - 24, y: 8, width: 12, height: 12)
            if item.kind == .toggle {
                ctx.addPath(CGPath(roundedRect: mark, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
                ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
                ctx.setLineWidth(1.2)
                ctx.strokePath()
            }
            if item.isOn, !item.isLitWhenOn {
                ctx.addPath(ScribblePen.checkmark(in: mark.insetBy(dx: -1, dy: -1), seed: AereTheme.seed(for: item.id)).cgPath)
                ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.setLineWidth(2)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            }
            x = 30
        }
        if let glyph = item.glyph {
            // (With words at the right the symbol stands in the middle of its row, as they do.)
            let box = item.isLitWhenOn ? CGRect(x: 8, y: (bounds.height - 18) / 2, width: 18, height: 18) : CGRect(x: 9, y: 6, width: 15, height: 15)
            ctx.addPath(glyph.path(in: box, seed: AereTheme.seed(for: item.id)))
            ctx.setStrokeColor((!isEnabled ? AereTheme.Swatch.inkFaint : item.isRed ? .accent : item.isLitWhenOn ? .ink : .inkSecondary).cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            x = 30
        }
        if let logo = item.logo {
            logo.draw(in: CGRect(x: x, y: item.detail == nil ? 6 : 10, width: 18, height: 18), ctx: ctx, dark: dark)
            x += 26
        }
        let shortcutWidth: CGFloat = item.shortcut.map { ($0 as NSString).size(withAttributes: [.font: Self.detailFont]).width + 14 }
            ?? item.pay.map { AgentPayTag.width($0) + 10 } ?? (item.isLitWhenOn ? trailing : item.glyph != nil && item.isOn ? 18 : 0)
        let titleRect = NSRect(x: x, y: item.isApart ? 11 : 6, width: max(0, bounds.width - x - (item.isApart ? 28 : 10) - shortcutWidth), height: 17)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (item.title as NSString).draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: item.kind == .choice && item.isOn ? AereTheme.nsBodyFont(size: 12.5, weight: .semibold) : Self.titleFont,
            .foregroundColor: ink, .paragraphStyle: style,
        ])
        if let detail = item.detail, item.kind != .toggle {
            let rect = NSRect(x: x, y: 22, width: max(0, bounds.width - x - 10 - (liftsButton ? 0 : trailing)), height: 14)
            (detail as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
                .font: Self.detailFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark), .paragraphStyle: style,
            ])
        }
        if let pay = item.pay { AgentPayTag.draw(pay, at: CGPoint(x: bounds.width - 10 - AgentPayTag.width(pay), y: 14), ctx, dark: dark) }
        if let tag = item.tag, item.use == nil {
            let size = (tag as NSString).size(withAttributes: [.font: Self.detailFont])
            (tag as NSString).draw(at: NSPoint(x: bounds.width - 12 - size.width, y: (bounds.height - size.height) / 2), withAttributes: [
                .font: Self.detailFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ])
        }
        if let shortcut = item.shortcut {
            let size = (shortcut as NSString).size(withAttributes: [.font: Self.detailFont])
            (shortcut as NSString).draw(at: NSPoint(x: bounds.width - 10 - size.width, y: 8), withAttributes: [
                .font: Self.detailFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
            ])
        }
    }
}

extension AgentPaneMenuRow {
    /// "Anthropic [API key]      From your shell"
    fileprivate func drawPayHeading(_ pay: AgentPay, _ ctx: CGContext, dark: Bool) {
        let middle: CGFloat = 17, tag = AgentPayTag.width(pay), cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        let title = item.title as NSString, source = (pay.source ?? "") as NSString
        let bold: [NSAttributedString.Key: Any] = [.font: Self.payTitleFont, .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark), .paragraphStyle: cut]
        let small: [NSAttributedString.Key: Any] = [.font: Self.detailFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark)]
        let size = title.size(withAttributes: bold), sourceSize = source.size(withAttributes: small)
        let width = min(ceil(size.width), max(0, bounds.width - 28 - tag))
        title.draw(with: NSRect(x: 10, y: middle - size.height / 2, width: width, height: size.height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: bold)
        AgentPayTag.draw(pay, at: CGPoint(x: 18 + width, y: middle), ctx, dark: dark)
        // (Where the menu is too narrow for it, VoiceOver still says it.)
        guard 18 + width + tag + 8 + sourceSize.width <= bounds.width - 10 else { return }
        source.draw(at: NSPoint(x: bounds.width - 10 - sourceSize.width, y: middle - sourceSize.height / 2), withAttributes: small)
    }

    /// One of the chat's folders: a tick, its name, how it is worked in and an arrow, in dashes while it waits. Another folder: where it is.
    fileprivate func drawFolder(_ ctx: CGContext, inked: CGFloat, dark: Bool) {
        let middle = bounds.midY, dashes = item.isWaiting ? 1 : item.isOn ? 1 - inked : 0
        if dashes > 0 {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 5, dy: 2), cornerWidth: 7, cornerHeight: 7, transform: nil))
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.resolved(dark: dark).withAlphaComponent(dashes).cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 4])
            ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if item.isOn, !item.isWaiting {
            ctx.saveGState()
            ctx.addPath(ScribblePen.checkmark(in: CGRect(x: 10, y: middle - 7, width: 14, height: 14), seed: AereTheme.seed(for: item.id)).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.setLineWidth(2)
            if inked < 1 { ctx.setLineDash(phase: 0, lengths: [max(0.01, 26 * inked), 60]) }
            ctx.strokePath()
            ctx.restoreGState()
        } else {
            ctx.addPath(ScribbleGlyph.folder.path(in: CGRect(x: 10, y: middle - 7.5, width: 15, height: 15), seed: AereTheme.seed(for: item.title)))
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.3)
            ctx.strokePath()
        }
        if item.isOn { drawArrow(ctx, turned: 0, at: CGPoint(x: bounds.width - 16, y: middle), dark: dark) }
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingTail
        let end = bounds.width - (item.isOn ? 28 : 12), title = item.title as NSString, tag = (item.tag ?? "") as NSString
        let bold: [NSAttributedString.Key: Any] = [.font: Self.titleFont, .paragraphStyle: cut,
                                                   .foregroundColor: (item.isWaiting ? AereTheme.Swatch.inkSecondary : .ink).resolved(dark: dark)]
        let small: [NSAttributedString.Key: Any] = [.font: Self.detailFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark), .paragraphStyle: cut]
        let size = title.size(withAttributes: bold), tagSize = tag.size(withAttributes: small)
        // (The name goes first. Where a folder is gets what that leaves, how it is worked in is always whole.)
        let room = max(0, end - 32), tagWidth = item.isOn ? ceil(tagSize.width) : min(ceil(tagSize.width), max(room * 0.35, room - ceil(size.width) - 12))
        title.draw(with: NSRect(x: 32, y: middle - size.height / 2, width: max(0, room - (tagWidth > 0 ? tagWidth + 12 : 0)), height: size.height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: bold)
        tag.draw(with: NSRect(x: end - tagWidth, y: middle - tagSize.height / 2, width: tagWidth, height: tagSize.height),
                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: small)
    }

    /// A small arrow at the row's end: to the right, or turned that far (clockwise on screen).
    private func drawArrow(_ ctx: CGContext, turned angle: CGFloat, at place: CGPoint? = nil, dark: Bool) {
        let middle = place ?? CGPoint(x: bounds.width - 16, y: 5 + (bounds.height - 7) / 2)
        ctx.saveGState()
        ctx.translateBy(x: middle.x, y: middle.y)
        ctx.rotate(by: angle)
        ScribbleFlat.stroke(ctx, ScribbleChevronShape(seed: 31).path(in: CGRect(x: -2.4, y: -4.5, width: 4.8, height: 9)).cgPath, .inkSecondary, width: 1.6, dark: dark)
        ctx.restoreGState()
    }

    /// Its name, the number that stands for all of it, and an arrow: down, and up once it is open.
    fileprivate func drawFold(_ ctx: CGContext, dark: Bool) {
        let value = (item.value ?? "") as NSString, valueFont = AereTheme.nsBodyFont(size: 11.5)
        let width = ceil(value.size(withAttributes: [.font: valueFont]).width)
        (item.title as NSString).draw(at: NSPoint(x: 10, y: 11), withAttributes: [
            .font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ])
        value.draw(at: NSPoint(x: bounds.width - 28 - width, y: 12), withAttributes: [
            .font: valueFont, .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ])
        drawArrow(ctx, turned: .pi / 2 - .pi * min(1, max(0, unfolded)), dark: dark)
    }

    /// (Inkwell) A meter: its words, the value on the right, and a thin bar under them.
    fileprivate func drawMeter(_ ctx: CGContext, dark: Bool) {
        let secondary = AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        let valueFont = AereTheme.nsBodyFont(size: 11.5)
        let value = (item.value ?? "") as NSString
        let titleFont = AereTheme.nsBodyFont(size: 12.5)
        let titleWidth = ceil((item.title as NSString).size(withAttributes: [.font: titleFont]).width)
        // The value may take what its name leaves free: a narrow pane has room for "24% used · resets Sat 5:36 PM".
        let valueWidth = min(max(bounds.width * 0.62, bounds.width - 26 - titleWidth), ceil(value.size(withAttributes: [.font: valueFont]).width))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (item.title as NSString).draw(with: NSRect(x: 10, y: 4, width: max(0, bounds.width - 26 - valueWidth), height: 17),
                                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: titleFont, .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark), .paragraphStyle: style,
        ])
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        right.lineBreakMode = .byTruncatingTail   // How much is used comes first, and stays.
        right.allowsDefaultTighteningForTruncation = true
        value.draw(with: NSRect(x: bounds.width - 10 - valueWidth, y: 5, width: valueWidth, height: 16),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: valueFont, .foregroundColor: secondary, .paragraphStyle: right,
        ])
        guard let fraction = item.fraction else { return }
        let track = CGRect(x: 10, y: 23, width: max(0, bounds.width - 20), height: 5)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fillPath()
        if fraction > 0 {
            let fill = CGRect(x: track.minX, y: track.minY, width: max(track.height, track.width * CGFloat(fraction)), height: track.height)
            ctx.addPath(CGPath(roundedRect: fill, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            ctx.setFillColor(item.tone.cgColor(dark: dark))
            ctx.fillPath()
        }
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(0.9)
        ctx.strokePath()
    }

    /// How many, in a small red ring; in dashes while one waits.
    private func drawBadge(_ count: Int, at middle: CGPoint, _ ctx: CGContext, dark: Bool) {
        let words = "\(count)" as NSString
        let font: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 9.5, weight: .bold), .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
        let size = words.size(withAttributes: font), width = max(15, ceil(size.width) + 8)
        let ring = CGRect(x: middle.x - width / 2, y: middle.y - 7.5, width: width, height: 15)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: ring, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: dark))
        ctx.setStrokeColor((item.isWaiting ? AereTheme.Swatch.inkSecondary : .accent).cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        if item.isWaiting { ctx.setLineDash(phase: 0, lengths: [3, 3]) }
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()
        words.draw(at: NSPoint(x: ring.midX - size.width / 2, y: ring.midY - size.height / 2), withAttributes: font)
    }

    /// A tile: a hand-drawn icon in a soft box, its word under it.
    fileprivate func drawTile(_ ctx: CGContext, dark: Bool) {
        let box = bounds.insetBy(dx: 3, dy: 2)
        if (isHovering || isHighlighted) && isEnabled {
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil))
            ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
            ctx.fillPath()
        }
        let ink = (isEnabled ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint).cgColor(dark: dark)
        if let glyph = item.glyph {
            let icon = CGRect(x: box.midX - 13, y: box.minY + 3, width: 26, height: 26)
            ctx.addPath(glyph.path(in: icon, seed: AereTheme.seed(for: item.id)))
            ctx.setStrokeColor(ink)
            ctx.setLineWidth(1.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            if let badge = item.badge { drawBadge(badge, at: CGPoint(x: icon.maxX + 1, y: icon.minY + 5), ctx, dark: dark) }
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        (item.title as NSString).draw(with: NSRect(x: box.minX, y: box.minY + 31, width: box.width, height: 15),
                                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: AereTheme.nsBodyFont(size: 11, weight: .medium),
            .foregroundColor: (isEnabled ? AereTheme.Swatch.ink : AereTheme.Swatch.inkFaint).resolved(dark: dark),
            .paragraphStyle: style,
        ])
    }
}

/// The menu card.
final class AgentPaneMenuView: FlippedDrawnView {
    let name: String
    private(set) var rows: [AgentPaneMenuRow] = []
    private let scroll = NSScrollView()
    private let content = FlippedView()
    /// Narrows the rows as it is typed in (`addSearch`); the arrow keys, Return and Esc work from it.
    private(set) var searchBox: ScribbleFieldBox?
    private var onSearch: ((String) -> Void)?
    private static let searchRoom: CGFloat = 40
    /// The way back to the menu it opened from, and what this one is of (`addHead`).
    private(set) var backButton: ScribbleIconButton?
    private var headLabel: NSTextField?
    private var onBack: (() -> Void)?
    /// Esc goes back too (else it closes the menu).
    var escapes: (() -> Void)?
    private var headRoom: CGFloat { searchBox == nil && backButton == nil ? 0 : Self.searchRoom }
    /// Rows that changed places glide there (`glideFrom`: where they stood), and new ones fade in.
    private var gliding = InkTween(1)
    private var glideFrom: [ObjectIdentifier: CGFloat] = [:]
    var onPick: ((AgentPaneMenuItem) -> Void)?
    /// The button of a row (`AgentPaneMenuItem.use`).
    var onUse: ((AgentPaneMenuItem) -> Void)?
    /// The right-click menu of a row.
    var rowMenu: ((AgentPaneMenuRow) -> NSMenu?)?
    static let maxHeight: CGFloat = 380
    /// (Inkwell) What is under the `fold` row, and how far that is open.
    private(set) var details: AgentUsageDetailsView?
    private let unfolding = InkTween(0)
    /// It unfolds after a press: what comes is scrolled into view, in a pane too short for all of it.
    private var isRevealing = false
    var onSpan: ((RemoteUsage.Span) -> Void)?

    /// `name` says which menu it is (`add`, `model`, `options`); the card's identifier is `aere.agentPane.menu`.
    init(name: String, items: [AgentPaneMenuItem]) {
        self.name = name
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.agentPane.menu", label: "Menu")
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityValue(name)
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        addSubview(scroll)
        unfolding.onStep = { [weak self] in self?.resized() }
        setItems(items)
    }

    /// Another height, as something in it unfolds: the pane makes room for it.
    private func resized() {
        rows.first { $0.item.kind == .fold }?.unfolded = unfolding.value
        needsLayout = true
        needsDisplay = true
        if let pane = superview as? AgentPaneView { pane.placeMenu() }
    }

    /// Takes the details out of `items`: they aren't a row that is pressed.
    private func showDetails(of items: [AgentPaneMenuItem]) -> [AgentPaneMenuItem] {
        if let item = items.first(where: { $0.kind == .usage }), let usage = item.usage {
            let view = details ?? AgentUsageDetailsView()
            if details == nil {
                details = view
                view.onSpan = { [weak self] in self?.onSpan?($0) }
                view.onResize = { [weak self] in self?.resized() }
                content.addSubview(view)
            }
            view.show(usage, span: item.span)
        } else {
            details?.removeFromSuperview()
            details = nil
        }
        let isOpen = details != nil && items.contains { $0.kind == .fold && $0.isOn }
        isRevealing = isOpen && (isRevealing || (unfolding.target == 0 && superview != nil))
        unfolding.go(to: isOpen ? 1 : 0, in: self)
        return items.filter { $0.kind != .usage }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setItems(_ items: [AgentPaneMenuItem]) {
        let items = showDetails(of: items)
        defer { rows.first { $0.item.kind == .fold }?.unfolded = unfolding.value }
        // The same rows (a toggle flipped, a choice changed): updated in place, so the menu doesn't flicker.
        if items.map(\.id) == rows.map(\.item.id), items.map(\.title) == rows.map(\.item.title) {
            // (What pays came: its heading is higher.)
            if zip(rows, items).contains(where: { ($0.item.pay == nil) != ($1.pay == nil) }) { needsLayout = true }
            for (row, item) in zip(rows, items) { row.item = item }
            return
        }
        // (Perf) Other rows: a row for the same item (its id, words and kind) is kept, so typing in the "/" menu makes
        // only the rows that are new (and measures only them).
        let old = rows
        var spare: [String: [AgentPaneMenuRow]] = [:]
        for row in old { spare[row.item.id, default: []].append(row) }
        rows = items.map { item in
            if var kept = spare[item.id],
               let at = kept.firstIndex(where: { $0.item.title == item.title && $0.item.detail == item.detail && $0.item.kind == item.kind }) {
                let row = kept.remove(at: at)
                spare[item.id] = kept
                row.resetForReuse()
                row.item = item
                return row
            }
            let row = AgentPaneMenuRow(item: item)
            if ![.heading, .note, .meter, .separator].contains(item.kind) {
                row.target = self
                row.action = #selector(rowPressed(_:))
                row.onUse = { [weak self, weak row] in if let row { self?.onUse?(row.item) } }
                row.itemMenu = { [weak self, weak row] in row.flatMap { self?.rowMenu?($0) } }
            }
            return row
        }
        // The rows in their order after anything else in the list, as removing the old ones and adding these did.
        let oldRows = Set(old.map { ObjectIdentifier($0) })
        // (What unfolds comes right after its row, for VoiceOver too.)
        let shown = rows.flatMap { row -> [NSView] in row.item.kind == .fold ? [row, details].compactMap { $0 } : [row] }
        content.subviews = content.subviews.filter { !oldRows.contains(ObjectIdentifier($0)) && $0 !== details } + shown
        for row in rows { row.alphaValue = 1 }
        // A folder came into the chat, or left it: it is seen going there.
        func picked(_ items: [AgentPaneMenuItem]) -> Set<String> { Set(items.filter { $0.kind == .folder && $0.isOn }.map(\.id)) }
        gliding.finish()
        if window != nil, !old.isEmpty, picked(old.map(\.item)) != picked(items) {
            glideFrom = Dictionary(old.map { (ObjectIdentifier($0), $0.frame.minY) }, uniquingKeysWith: { first, _ in first })
            gliding = InkTween(0)
            gliding.onStep = { [weak self] in self?.needsLayout = true }
            gliding.go(to: 1, in: self)
        }
        needsLayout = true
    }

    /// The row with identifier `id` (tests).
    func row(_ id: String) -> AgentPaneMenuRow? { rows.first { $0.item.id == id } }

    /// (PR agent commands) The row the arrow keys are on (nil: none), scrolled into view.
    private(set) var keyedID: String?

    func setKeyed(_ id: String?) {
        keyedID = id
        for row in rows { row.isKeyed = id != nil && row.item.id == id }
        guard let row = id.flatMap(row(_:)) else { return }
        layoutSubtreeIfNeeded()
        content.scrollToVisible(row.frame.insetBy(dx: 0, dy: -4))
        // VoiceOver hears the row the keys moved to.
        NSAccessibility.post(element: row, notification: .focusedUIElementChanged)
    }

    func addSearch(_ identifier: String, placeholder: String, _ changed: @escaping (String) -> Void) {
        let box = ScribbleFieldBox(identifier: identifier, placeholder: placeholder)
        box.field.delegate = self
        addSubview(box)
        searchBox = box
        onSearch = changed
        needsLayout = true
    }

    /// A way back beside the search field, or beside `title`.
    func addHead(_ title: String? = nil, back: @escaping () -> Void) {
        let button = ScribbleIconButton(glyph: .back, identifier: "aere.agentPane.menu.back", label: "Back")
        button.target = self
        button.action = #selector(backPressed)
        button.refusesFirstResponder = true
        addSubview(button)
        (backButton, onBack) = (button, back)
        if let title {
            let label = AgentPaneRowView.label(title, font: AereTheme.nsBodyFont(size: 12.5, weight: .semibold), swatch: .ink, selectable: false)
            label.lineBreakMode = .byTruncatingMiddle
            ScribbleLabels.identify(label, "aere.agentPane.menu.title", label: title)
            addSubview(label)
            headLabel = label
        }
        needsLayout = true
    }

    @objc private func backPressed() { onBack?() }

    /// The rows the keys go over.
    private var pickable: [AgentPaneMenuRow] {
        rows.filter { [.action, .choice, .toggle, .folder].contains($0.item.kind) && $0.item.isEnabled }
    }

    /// It opened where another menu was, under the pointer: the second press of a double click there was meant for that one.
    var tookAPlace = false

    @objc private func rowPressed(_ sender: AgentPaneMenuRow) {
        if tookAPlace, let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type), event.clickCount > 1 { return }
        onPick?(sender.item)
    }

    var preferredWidth: CGFloat {
        let tiles = CGFloat(rows.filter { $0.item.kind == .tile }.count)
        // (The rows are narrower than the card by its shadow and its edges.)
        let widest = max(rows.filter { $0.item.kind != .tile }.map(\.wordsWidth).max() ?? 160, details.map { $0.fullWidth + AereTheme.compactShadowOffset + 6 } ?? 0)
        // (Inkwell) The usage menu is a little wider: its rows carry words on both sides.
        let least: CGFloat = name == "usage" ? 280 : searchBox != nil || backButton != nil ? 264 : 200
        return min(name == "usage" ? 340 : name == "permissions" ? 430 : 320, max(tiles > 0 ? 70 * tiles + 14 : 0, max(least, ceil(widest))))
    }

    private var contentHeight: CGFloat { placed(width: 200, apply: false) + 5 }

    /// (Inkwell) The usage menu is read, not picked from: it takes the height its rows need at the width they get (the
    /// pane still bounds it), so Details doesn't end in the middle with nothing to say there's more.
    func height(forWidth width: CGFloat) -> CGFloat {
        let inset: CGFloat = 6  // the scroll view sits 3 pt inside the card
        guard name == "usage" else {
            // (Without the inset every menu was 6 pt short of its rows: a Mac that always shows scroll bars drew one over them.)
            return min(Self.maxHeight, contentHeight + inset) + headRoom + AereTheme.compactShadowOffset
        }
        return placed(width: width - AereTheme.compactShadowOffset - inset, apply: false) + 5 + inset + AereTheme.compactShadowOffset
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let card = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        let inside = card.insetBy(dx: 3, dy: 3), head = headRoom, start: CGFloat = backButton == nil ? 8 : 38
        backButton?.frame = NSRect(x: 8, y: 9, width: 28, height: 28)
        searchBox?.frame = NSRect(x: start, y: 8, width: card.width - start - 8, height: 30)
        headLabel?.frame = NSRect(x: start + 2, y: 15, width: card.width - start - 12, height: 17)
        scroll.frame = NSRect(x: inside.minX, y: inside.minY + head, width: inside.width, height: max(0, inside.height - head))
        func place(_ width: CGFloat) { content.frame = NSRect(x: 0, y: 0, width: width, height: placed(width: width, apply: true) + 5) }
        let width = scroll.contentSize.width
        place(width)
        // With a mouse the scroller takes room of its own, and only once the rows are too many: it would stand on their ends.
        if scroll.contentSize.width != width { place(scroll.contentSize.width) }
        showPicked()
        if isRevealing, let details, let fold = rows.first(where: { $0.item.kind == .fold }) {
            // Its end, but never past the row that was pressed.
            let room = scroll.contentSize.height, top = fold.frame.minY, bottom = min(details.frame.maxY, top + room)
            content.scrollToVisible(NSRect(x: 0, y: max(top, bottom - room), width: 1, height: min(room, bottom - top)))
            isRevealing = unfolding.isMoving
        }
        // (Inkwell) In a pane too short for all of it, the scroller shows for a moment: there's more below.
        if name == "usage", !unfolding.isMoving, content.frame.height > scroll.contentSize.height + 1, flashedHeight != content.frame.height {
            flashedHeight = content.frame.height
            scroll.flashScrollers()
        }
    }

    private var flashedHeight: CGFloat = 0
    private var hasShownPicked = false

    /// A long list opens at what is picked, with the heading that says what pays for it.
    private func showPicked() {
        guard name == "model", !hasShownPicked, scroll.contentSize.height > 60, let at = rows.firstIndex(where: { $0.item.kind == .choice && $0.item.isOn }) else { return }
        hasShownPicked = true
        let row = rows[at].frame, top = rows[...at].last { $0.item.kind == .heading }?.frame.minY ?? row.minY
        content.scrollToVisible(row.maxY - top <= scroll.contentSize.height ? NSRect(x: 0, y: top, width: 1, height: row.maxY - top) : row)
    }

    /// Lays the rows out top to bottom (tiles next to each other in one row); returns the bottom.
    @discardableResult
    private func placed(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 5
        var index = 0
        while index < rows.count {
            let row = rows[index]
            if row.item.kind == .tile {
                var run: [AgentPaneMenuRow] = []
                while index < rows.count, rows[index].item.kind == .tile { run.append(rows[index]); index += 1 }
                let h = row.height(forWidth: width)
                let w = (width - 8) / CGFloat(run.count)
                if apply { for (i, tile) in run.enumerated() { tile.frame = NSRect(x: 4 + CGFloat(i) * w, y: y, width: w, height: h) } }
                y += h + 2
                continue
            }
            let h = row.height(forWidth: width)
            if apply {
                let gone = min(1, max(0, gliding.value)), from = glideFrom[ObjectIdentifier(row)]
                row.frame = NSRect(x: 0, y: gone < 1 ? from.map { $0 + (y - $0) * gone } ?? y : y, width: width, height: h)
                if from == nil, !glideFrom.isEmpty { row.alphaValue = gone }
            }
            y += h
            index += 1
            if row.item.kind == .fold, let details {
                let open = min(1, max(0, unfolding.value)), h = details.height(forWidth: width) * open
                if apply {
                    details.frame = NSRect(x: 0, y: y, width: width, height: h)
                    details.alphaValue = open
                    details.isHidden = open == 0
                }
                y += h
            }
        }
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        let card = NSRect(x: 0, y: 0, width: bounds.width - off, height: bounds.height - off)
        ScribbleCardPainter.drawCard(ctx, rect: card, seed: AereTheme.seed(for: "aere.agentPane.menu.\(name)"), dark: dark,
                                     radius: 10, offset: off, lineWidth: AereTheme.line * 0.9)
    }
}

extension AgentPaneMenuView: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        setKeyed(nil)
        onSearch?(searchBox?.field.stringValue ?? "")
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let ids = pickable.map(\.item.id), index = keyedID.flatMap { ids.firstIndex(of: $0) }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            if !ids.isEmpty { setKeyed(ids[index.map { min(ids.count - 1, $0 + 1) } ?? 0]) }
        case #selector(NSResponder.moveUp(_:)):
            if !ids.isEmpty { setKeyed(ids[index.map { max(0, $0 - 1) } ?? ids.count - 1]) }
        case #selector(NSResponder.insertNewline(_:)):
            // (The first one found, once something was typed.)
            let isTyped = !(searchBox?.field.stringValue.isEmpty ?? true)
            guard let row = keyedID.flatMap(row(_:)) ?? (isTyped ? pickable.first : nil) else { break }
            onPick?(row.item)
        case #selector(NSResponder.cancelOperation(_:)):
            if let escapes { escapes() } else { (superview as? AgentPaneView)?.closeMenu() }
        default: return false
        }
        return true
    }
}

/// Catches a click outside the open menu (closes it). Clear; covers the pane under the menu.
final class AgentPaneMenuShield: NSView {
    var onClick: (() -> Void)?
    /// The open menu may be shorter than the one it took the place of: the second press of a double click there lands here.
    var isUnderATakenPlace = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if isUnderATakenPlace, event.clickCount > 1 { return }
        onClick?()
    }
    override func mouseUp(with event: NSEvent) {}
    override var mouseDownCanMoveWindow: Bool { false }
}
