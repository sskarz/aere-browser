//
//  AgentMarking.swift
//  Aere Browser
//
//  (M18 Phase 2, stream sessions-profile) What people see while an agent drives a tab, drawn into the click-through
//  `AgentDecorationSlot`s the shell adds to the tab row, the page card and the address pill:
//    row  → a hand-drawn ring in the session's colour                  (`aere.agentRing.row`)
//    card → a ring around the page + a chip "<Agent> is browsing" with Take over / Give back and Stop
//           (`aere.agentRing.card`, `aere.agentChip`, `aere.agentTakeOver` / `aere.agentGiveBack`, `aere.agentStop`)
//    pill → nothing (2026-12-12: its caption covered the address and the pill's buttons; the card's chip and the row's
//           ring already say who has the tab)
//    cursor → an arrow the driver shows where it acts, gone after ~0.6 s   (`aere.agentCursor`)
//  Decorators are called on every state change, so each one updates what is there instead of adding again.
//

import AppKit
import Foundation
import SwiftUI

@MainActor
enum AgentMarking {
    static let ringRowID = "aere.agentRing.row"
    static let ringCardID = "aere.agentRing.card"
    static let chipID = "aere.agentChip"
    static let chipLabelID = "aere.agentChipLabel"
    static let takeOverID = "aere.agentTakeOver"
    static let giveBackID = "aere.agentGiveBack"
    static let stopID = "aere.agentStop"
    static let pillCaptionID = "aere.agentPillCaption"
    static let cursorID = "aere.agentCursor"
    /// How long the cursor stays after the driver last showed it.
    static let cursorLifetime: TimeInterval = 0.6

    static func install() {
        AgentMarkingHooks.decorateRow = { slot, state in decorateRow(slot, state) }
        AgentMarkingHooks.decorateCard = { slot, state in decorateCard(slot, state) }
        AgentMarkingHooks.decoratePill = { slot, state in decoratePill(slot, state) }
        AgentMarkingHooks.drawCursor = { slot, point in drawCursor(slot, at: point) }
        AgentMarkingHooks.keepRowSlot = { tabID in AgentAttentionModel.shared.isWaitingForLook(tab: tabID) }
    }

    static func resetForTests() {
        AgentMarkingHooks.keepRowSlot = { tabID in AgentAttentionModel.shared.isWaitingForLook(tab: tabID) }
    }

    static func caption(for state: AgentControlState) -> String {
        if state.isPaused { return "Paused — you have control" }
        return state.isIdle ? "\(state.agentName)'s tab" : "\(state.agentName) is browsing"
    }

    static func color(_ hex: String) -> NSColor {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return AereTheme.Swatch.ink.nsColor }
        return AereTheme.Swatch.make(value)
    }

    // MARK: Decorators

    private static func subview<V: NSView>(_ type: V.Type, id: String, in slot: NSView, make: () -> V) -> V {
        if let found = slot.subviews.first(where: { $0.identifier?.rawValue == id }) as? V { return found }
        let view = make()
        view.identifier = NSUserInterfaceItemIdentifier(id)
        view.frame = slot.bounds
        slot.addSubview(view)
        return view
    }

    private static func clear(_ slot: AgentDecorationSlot) {
        for view in slot.subviews { view.removeFromSuperview() }
    }

    private static func decorateRow(_ slot: AgentDecorationSlot, _ state: AgentControlState?) {
        guard let state else {
            // (#1641) The session ended while it needed the person: only the red dot stays (the ring goes).
            guard AgentMarkingHooks.keepRowSlot?(slot.tabID) == true else { return clear(slot) }
            for view in slot.subviews where view.identifier?.rawValue != AgentAttentionRowDot.identifierValue {
                view.removeFromSuperview()
            }
            return
        }
        let ring = subview(AgentRingView.self, id: ringRowID, in: slot) { AgentRingView(radius: 8, lineWidth: 2.5, seed: 11) }
        ring.apply(state)
        // (M18b) A red dot while the session needs the user.
        let tabID = slot.tabID
        let dot = subview(AgentAttentionRowDot.self, id: AgentAttentionRowDot.identifierValue, in: slot) { AgentAttentionRowDot(tabID: tabID) }
        dot.sessionID = state.sessionID
        dot.place(in: slot.bounds)
    }

    private static func decorateCard(_ slot: AgentDecorationSlot, _ state: AgentControlState?) {
        guard let state else { return clear(slot) }
        // Between tasks the page is the person's again: no ring, no "is browsing" chip (the tab row keeps its ring).
        if state.isIdle, !state.isPaused { return clear(slot) }
        let ring = subview(AgentRingView.self, id: ringCardID, in: slot) { AgentRingView(radius: 14, lineWidth: 3, seed: 23) }
        ring.apply(state)
        let tabID = slot.tabID
        let chip = subview(AgentChipView.self, id: chipID, in: slot) { AgentChipView(tabID: tabID) }
        chip.apply(state, slotBounds: slot.bounds)
    }

    /// (2026-12-12) Draws nothing: the caption laid over the address pill hid the address and its buttons ("Paused —
    /// you have control" over google.com). The page card's chip says the same, with Give back and Stop.
    private static func decoratePill(_ slot: AgentDecorationSlot, _ state: AgentControlState?) {
        clear(slot)
    }

    // MARK: Cursor

    private static func drawCursor(_ slot: AgentDecorationSlot, at point: CGPoint) {
        let tab = AgentTabLookup.tab(AgentTabID(slot.tabID))
        let hex = tab?.state.agentControl?.colorHex ?? "#2F6FDE"
        let cursor = subview(AgentCursorView.self, id: cursorID, in: slot) { AgentCursorView() }
        cursor.colorHex = hex
        cursor.show(at: point)
        AgentMonitorCenter.shared.cursor(at: point, tabID: slot.tabID)
    }
}

// MARK: - Ring

/// A hand-drawn ring around its host in the session's colour; never takes a click.
final class AgentRingView: NSView {
    private let radius: CGFloat
    private let lineWidth: CGFloat
    private let seed: Int
    private var colorHex = "#2F6FDE"
    private var isPaused = false

    init(radius: CGFloat, lineWidth: CGFloat, seed: Int) {
        self.radius = radius
        self.lineWidth = lineWidth
        self.seed = seed
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The ring's colour and whether it is faded (the user has control).
    var value: String { "\(colorHex)\(isPaused ? ":paused" : "")" }

    func apply(_ state: AgentControlState) {
        guard colorHex != state.colorHex || isPaused != state.isPaused else { return }
        colorHex = state.colorHex
        isPaused = state.isPaused
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: lineWidth / 2 + 0.5, dy: lineWidth / 2 + 0.5)
        let path = ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, wobble: 0.6, outline: true, anchored: true)
        ctx.addPath(path.cgPath)
        ctx.setStrokeColor(AgentMarking.color(colorHex).withAlphaComponent(isPaused ? 0.45 : 0.95).cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if isPaused { ctx.setLineDash(phase: 0, lengths: [8, 6]) }
        ctx.strokePath()
    }
}

// MARK: - Chip (caption + Take over / Give back + Stop)

final class AgentChipButton: ScribbleNSButton {
    var onPress: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed() { onPress?() }
}

final class AgentChipView: NSView {
    let tabID: UUID
    private let label = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .semibold)
    private let primary = AgentChipButton(frame: .zero)
    private let stopButton = AgentChipButton(frame: .zero)
    private var state: AgentControlState?

    init(tabID: UUID) {
        self.tabID = tabID
        super.init(frame: .zero)
        ScribbleLabels.identify(label, AgentMarking.chipLabelID)
        label.lineBreakMode = .byClipping
        primary.style = .secondary
        stopButton.style = .primary
        stopButton.title = "Stop"
        ScribbleLabels.identify(stopButton, AgentMarking.stopID, label: "Stop the agent")
        primary.onPress = { [weak self] in
            guard let self, let state = self.state else { return }
            MainActor.assumeIsolated {
                if state.isPaused { AgentSessionManager.shared.giveBack(tab: tabID) }
                else { AgentSessionManager.shared.takeOver(tab: tabID) }
            }
        }
        stopButton.onPress = { MainActor.assumeIsolated { AgentSessionManager.shared.stop(tab: tabID) } }
        for view in [label, primary, stopButton] { addSubview(view) }
        autoresizingMask = [.minXMargin, .maxXMargin]
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Only the buttons take clicks; the chip itself lets them through to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || hit === label ? nil : hit
    }

    func apply(_ state: AgentControlState, slotBounds: NSRect) {
        self.state = state
        label.stringValue = AgentMarking.caption(for: state)
        label.setAccessibilityLabel(label.stringValue)
        let paused = state.isPaused
        primary.title = paused ? "Give back" : "Take over"
        ScribbleLabels.identify(primary, paused ? AgentMarking.giveBackID : AgentMarking.takeOverID,
                                label: paused ? "Give control back to the agent" : "Take over from the agent")
        let size = contentSize
        frame = NSRect(x: ((slotBounds.width - size.width) / 2).rounded(), y: 10, width: size.width, height: size.height)
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }

    private var labelWidth: CGFloat { ceil(label.attributedStringValue.size().width) + 2 }

    private var contentSize: NSSize {
        let off = AereTheme.shadowOffset
        let width = 14 + labelWidth + 10 + primary.intrinsicContentSize.width + 6 + stopButton.intrinsicContentSize.width + 8
        return NSSize(width: width, height: 36 + off)
    }

    override func layout() {
        super.layout()
        let off = AereTheme.shadowOffset
        let height = bounds.height - off
        label.frame = NSRect(x: 14, y: (height - 16) / 2, width: labelWidth, height: 16)
        var x = label.frame.maxX + 10
        let primarySize = primary.intrinsicContentSize
        primary.frame = NSRect(x: x, y: (height - primarySize.height + off) / 2, width: primarySize.width,
                               height: primarySize.height)
        x = primary.frame.maxX + 6
        let stopSize = stopButton.intrinsicContentSize
        stopButton.frame = NSRect(x: x, y: (height - stopSize.height + off) / 2, width: stopSize.width, height: stopSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let face = CGRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: 12, seed: 41, wobble: 0.5,
                                                  outline: false)
        ScribbleTexture.fillChecker(ctx, area: shadow.cgPath, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell)
        let body = ScribblePen.roughRoundedRect(face, radius: 12, seed: 41, wobble: 0.5, outline: false)
        ctx.addPath(body.cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        let ring = ScribblePen.roughRoundedRect(face, radius: 12, seed: 41, wobble: 0.5, outline: true)
        ctx.addPath(ring.cgPath)
        ctx.setStrokeColor(AgentMarking.color(state?.colorHex ?? "#2F6FDE").cgColor)
        ctx.setLineWidth(2)
        ctx.strokePath()
    }
}

// MARK: - Pill caption

final class AgentCaptionField: NSTextField {
    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = true
        font = AereTheme.nsBodyFont(size: 11, weight: .semibold)
        lineBreakMode = .byTruncatingTail
        alignment = .center
        autoresizingMask = [.minXMargin, .height]
        wantsLayer = true
        layer?.cornerRadius = 6
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply(_ state: AgentControlState, slotBounds: NSRect) {
        stringValue = AgentMarking.caption(for: state)
        setAccessibilityLabel(stringValue)
        textColor = AereTheme.Swatch.ink.nsColor
        backgroundColor = AgentMarking.color(state.colorHex).withAlphaComponent(0.22)
        let width = min(slotBounds.width, ceil(attributedStringValue.size().width) + 20)
        frame = NSRect(x: slotBounds.width - width - 4, y: 3, width: width, height: max(slotBounds.height - 6, 14))
    }
}

// MARK: - Cursor

/// The agent's pointer: a small arrow in the session's colour that stays ~0.6 s after the driver last showed it, then
/// fades (an instant removal under Reduce Motion and the test host). Never takes a click.
final class AgentCursorView: NSView {
    var colorHex = "#2F6FDE" { didSet { needsDisplay = true } }
    private var fadeTimer: Timer?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 24))
        autoresizingMask = []
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(at point: CGPoint) {
        frame = NSRect(x: point.x - 2, y: point.y - 2, width: 20, height: 24)
        alphaValue = 1
        setAccessibilityValue("\(Int(point.x)),\(Int(point.y))")
        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: AgentMarking.cursorLifetime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fade() }
        }
    }

    private func fade() {
        fadeTimer = nil
        if AereLaunchOptions.current.isXCTestHost || AereTheme.reduceMotion {
            removeFromSuperview()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        })
    }

    override func removeFromSuperview() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        super.removeFromSuperview()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 2, y: 2))
        path.addLine(to: CGPoint(x: 2, y: 19))
        path.addLine(to: CGPoint(x: 7, y: 14.5))
        path.addLine(to: CGPoint(x: 11, y: 22))
        path.addLine(to: CGPoint(x: 14, y: 20.5))
        path.addLine(to: CGPoint(x: 10, y: 13))
        path.addLine(to: CGPoint(x: 16.5, y: 13))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.setFillColor(AgentMarking.color(colorHex).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(1.4)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}
