//
//  AgentMonitorPanel.swift
//  Aere Browser
//
//  (M18b, stream monitor-view) The floating agent monitor: a non-activating panel (never key, never main, never
//  activates Aere) with one Scribble card (agent name + colour dot, fold, the live lens of the agent's tab inside a
//  ring in the session's colour, one-line step caption, Take over / Pause / Stop / Expand, thumbnails when several
//  sessions run) or, folded, a pill. The lens area is view-only: `sendEvent` swallows every press, scroll, gesture and
//  key, so nothing a person does over the monitor reaches the page. Presses in the first 0.5 s after the panel appeared
//  or its layout changed (fold, thumbnails, another session) are ignored (clickjacking guard, like the grant card).
//
//  Ids: `aere.agentMonitor` (panel), `.card`, `.lens`, `.viewport`, `.face`, `.ring`, `.name`, `.caption`, `.takeOver`,
//  `.pause`, `.stop`, `.expand`, `.fold`, `.pill`, `.thumbnail.<n>` (0-based, start order), `.cursor`.
//

import AppKit
import Foundation
import SwiftUI

extension AereMotion.Timing {
    /// The monitor appearing (alpha) in the real app; instant under tests and Reduce Motion.
    static let agentMonitorIn: TimeInterval = 0.14
    /// Folding to the pill / unfolding (frame change, bottom-right corner fixed); instant under tests and Reduce Motion.
    static let agentMonitorFold: TimeInterval = 0.16
}

@MainActor
enum AgentMonitorLayout {
    static let cardWidth: CGFloat = 340
    static let pad: CGFloat = 12
    static let headerHeight: CGFloat = 30
    static var viewportWidth: CGFloat { cardWidth - 2 * pad }
    static let captionHeight: CGFloat = 18
    static let buttonHeight: CGFloat = 28
    static let buttonGap: CGFloat = 6
    static let thumbnailSize = NSSize(width: 72, height: 58)
    static let thumbnailGap: CGFloat = 6
    /// Thumbnails wrap into rows of this many (the card is 340 pt wide) and stop at `maxThumbnails`.
    static var thumbnailsPerRow: Int { max(1, Int((viewportWidth + thumbnailGap) / (thumbnailSize.width + thumbnailGap))) }
    static let maxThumbnails = 12
    static let pillSize = NSSize(width: 230, height: 38)
    /// The fold button, top-right of the card (card coordinates, flipped).
    static var foldButtonFrame: NSRect { NSRect(x: cardWidth - pad - 28 + 4, y: 4, width: 28, height: 28) }
    /// (2026-12-12) Attention's header mark (working / done / failed) sits just left of Fold, centred on the header line.
    /// It used to be drawn over Fold, so the working mark's loops and Fold's bar mixed into one broken picture.
    static func headerMarkFrame(size: CGFloat) -> NSRect {
        let fold = foldButtonFrame
        return NSRect(x: fold.minX - 2 - size, y: (fold.midY - size / 2).rounded(), width: size, height: size)
    }
    /// The widest header mark (the done tick); the agent's name stops before it.
    static let headerMarkMaxSize: CGFloat = 24
    /// Room kept at the pill's right end for its small mark, so the caption never runs under it.
    static let pillMarkSize: CGFloat = 14
    static let pillMarkInset: CGFloat = 8
    /// Margin from the screen's visible frame (bottom-right corner).
    static let screenMargin: CGFloat = 16
    /// How tall the card gets once the agent has a page (one session, the tallest viewport).
    static var tallestCardHeight: CGFloat {
        headerHeight + 6 + (viewportWidth * 0.8).rounded() + 9 + captionHeight + 6 + buttonHeight + pad + 2 + AereTheme.shadowOffset
    }

    /// Where the panel (`size`, with `outset` around the card) starts: the bottom-right corner of `visible`, or just left
    /// of an open Agent pane there when there's room.
    static func startOrigin(size: NSSize, outset: CGFloat, in visible: NSRect, panes: [NSRect]) -> NSPoint {
        var x = visible.maxX - screenMargin - size.width + outset
        let y = visible.minY + screenMargin - outset
        // (2026-12-23) The first card often has no page yet and is a third as tall: it fitted under the pane, then grew up
        // over the question in it, whose Allow couldn't be pressed. The place is chosen for the card it will become.
        let height = max(size.height, tallestCardHeight + 2 * outset)
        // (2026-12-14) Not over an open Agent pane on the side (it covered the permission card's buttons and the composer).
        // Right to left, so a move past one pane is checked against the panes further left.
        for pane in panes.sorted(by: { $0.maxX > $1.maxX }) {
            guard NSRect(x: x, y: y, width: size.width, height: height).intersects(pane) else { continue }
            let left = pane.minX - screenMargin - size.width + outset
            if left >= visible.minX { x = left }
        }
        return NSPoint(x: x, y: y)
    }
    /// The viewport's height / width: the page's own aspect, clamped.
    static func viewportAspect(for pageSize: NSSize?) -> CGFloat {
        guard let size = pageSize, size.width >= 2, size.height >= 2 else { return 0.625 }
        return min(max(size.height / size.width, 0.5), 0.8)
    }

    /// `content` fitted (aspect-fit, centred) into `box`.
    static func fit(_ content: NSSize, in box: NSRect) -> NSRect {
        guard content.width > 0, content.height > 0, box.width > 0, box.height > 0 else { return box }
        let scale = min(box.width / content.width, box.height / content.height)
        let size = NSSize(width: content.width * scale, height: content.height * scale)
        return NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// (#1643) True when `image` is one flat colour (a page snapshotted before it painted, or an empty one): drawn down
    /// to 12 × 12 sRGB pixels, every channel within 3 / 255 of the first pixel's.
    static func isBlank(_ image: NSImage) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return true }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return true }
        for index in stride(from: 4, to: pixels.count, by: 4) {
            for channel in 0..<4 where abs(Int(pixels[index + channel]) - Int(pixels[channel])) > 3 { return false }
        }
        return true
    }
}

// MARK: - Panel

@MainActor
final class AgentMonitorPanel: NSPanel {
    let root = AgentMonitorRootView()
    let card = AgentMonitorCardView()
    let pill = AgentMonitorPillView()
    /// Attention's marks over the card and over the pill (one per surface).
    let cardOverlay: AgentAttentionOverlayView
    let pillOverlay: AgentAttentionOverlayView
    /// The margin left around the card / pill for the marks (`type(of: overlay).outset`).
    let outset: CGFloat

    private(set) var isFolded = false
    /// Presses before this uptime are ignored.
    private(set) var pressGuardUntil: TimeInterval = 0
    /// Tests: presses dropped by the guard; events over the lens (or keys / scrolls) the panel swallowed.
    private(set) var ignoredPresses = 0
    private(set) var swallowedPageEvents = 0
    private var swallowingClick = false

    init(isTesting: Bool) {
        cardOverlay = AgentMonitorFactory.makeAttentionOverlay()
        pillOverlay = AgentMonitorFactory.makeAttentionOverlay()
        outset = max(0, type(of: cardOverlay).outset)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = !isTesting
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = !isTesting
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isRestorable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        if isTesting {
            level = .normal
            animationBehavior = .none
        } else {
            level = .floating
            animationBehavior = .none
        }
        identifier = NSUserInterfaceItemIdentifier("aere.agentMonitor")
        setAccessibilityIdentifier("aere.agentMonitor")
        setAccessibilityLabel("Agent monitor")
        contentView = root
        root.addSubview(card)
        root.addSubview(pill)
        for overlay in [cardOverlay, pillOverlay] {
            overlay.autoresizingMask = []
            root.addSubview(overlay)
        }
        pill.isHidden = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Screen rects of the Agent panes open on the side of visible windows (not as a tab: then the pane is the page).
    static func openAgentPaneRects() -> [NSRect] {
        AgentPaneController.all.compactMap { controller in
            guard let view = controller.view, let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor, !view.isInTab else { return nil }
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
    }

    /// Starts the press guard (the panel appeared or its buttons moved).
    func armPressGuard() {
        pressGuardUntil = ProcessInfo.processInfo.systemUptime + AgentMonitorController.pressGuardSeconds
    }

    var acceptsPresses: Bool { ProcessInfo.processInfo.systemUptime >= pressGuardUntil }

    /// Sizes the panel for the card (or the pill) keeping its bottom-right corner where it is (first time: the screen's
    /// bottom-right corner).
    func layoutSurface(folded: Bool, animated: Bool, firstPlacement: Bool) {
        isFolded = folded
        let surface = folded ? pill.frame.size : card.frame.size
        let size = NSSize(width: surface.width + 2 * outset + AereTheme.shadowOffset,
                          height: surface.height + 2 * outset + AereTheme.shadowOffset)
        let origin: NSPoint
        if firstPlacement {
            let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            origin = AgentMonitorLayout.startOrigin(size: size, outset: outset, in: visible, panes: Self.openAgentPaneRects())
        } else {
            origin = NSPoint(x: frame.maxX - size.width, y: frame.minY)
        }
        let target = NSRect(origin: origin, size: size)
        card.isHidden = folded
        pill.isHidden = !folded
        let place = {
            self.card.setFrameOrigin(NSPoint(x: self.outset, y: self.outset))
            self.pill.setFrameOrigin(NSPoint(x: self.outset, y: self.outset))
            self.cardOverlay.frame = NSRect(origin: .zero, size: size)
            self.pillOverlay.frame = NSRect(origin: .zero, size: size)
        }
        if animated, target.size != frame.size {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = AereMotion.Timing.agentMonitorFold
                context.timingFunction = AereMotion.Curve.fastStart.timingFunction
                self.animator().setFrame(target, display: true)
            }
            root.frame = NSRect(origin: .zero, size: size)
            place()
        } else if frame != target {
            setFrame(target, display: true)
            root.frame = NSRect(origin: .zero, size: size)
            place()
        } else {
            place()
        }
    }

    /// The card's box in each overlay's coordinates (the marks go around it).
    var cardRectInOverlay: NSRect { cardOverlay.convert(card.bounds, from: card) }
    var pillRectInOverlay: NSRect { pillOverlay.convert(pill.bounds, from: pill) }

    // MARK: Events: view-only page, guarded presses

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .keyUp, .flagsChanged, .scrollWheel, .magnify, .rotate, .swipe, .smartMagnify, .gesture,
             .beginGesture, .endGesture, .pressure:
            // Never key, so keys shouldn't come; scrolls and gestures over the monitor never reach the page.
            swallowedPageEvents += 1
            return
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if !acceptsPresses {
                ignoredPresses += 1
                swallowingClick = true
                return
            }
            if !isFolded, isOverViewport(event) {
                swallowedPageEvents += 1
                swallowingClick = true
                return
            }
            swallowingClick = false
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            if swallowingClick {
                swallowingClick = false
                return
            }
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if swallowingClick { return }
        default:
            break
        }
        super.sendEvent(event)
    }

    private func isOverViewport(_ event: NSEvent) -> Bool {
        let viewport = card.viewport
        // (2026-12-18) A hidden lens (no tab) is not there: presses on the caption / thumbnails under it go through.
        guard !viewport.isHidden else { return false }
        let point = viewport.convert(event.locationInWindow, from: nil)
        return viewport.bounds.contains(point)
    }
}

/// The panel's content view: the card / pill plus attention's overlays (click-through).
@MainActor
final class AgentMonitorRootView: FlippedView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizesSubviews = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

// MARK: - Buttons that work at the first click (the panel is never key; the app may be inactive)

@MainActor
final class AgentMonitorButton: ScribbleNSButton {
    var onPress: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // No AppKit tracking loop (it would wait for events in a run-loop mode): press on down, act on an up inside.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isHighlighted = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        isHighlighted = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isHighlighted = false
        if inside, isEnabled { onPress?() }
    }

    @objc private func pressed() { onPress?() }
}

@MainActor
final class AgentMonitorIconButton: ScribbleIconButton {
    var onPress: (() -> Void)?

    override init(glyph: ScribbleGlyph, identifier: String, label: String) {
        super.init(glyph: glyph, identifier: identifier, label: label)
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // No AppKit tracking loop (it would wait for events in a run-loop mode): press on down, act on an up inside.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isHighlighted = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        isHighlighted = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isHighlighted = false
        if inside, isEnabled { onPress?() }
    }

    @objc private func pressed() { onPress?() }
}

// MARK: - Card

@MainActor
final class AgentMonitorCardView: FlippedView {
    static let seed = AereTheme.seed(for: "agentMonitorCard")

    let nameLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    let foldButton = AgentMonitorIconButton(glyph: .minimize, identifier: "aere.agentMonitor.fold",
                                            label: "Fold the agent monitor")
    let viewport = AgentMonitorViewportView()
    let ring = AgentMonitorRingView()
    let captionLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let takeOverButton = AgentMonitorButton(frame: .zero)
    let pauseButton = AgentMonitorButton(frame: .zero)
    let stopButton = AgentMonitorButton(frame: .zero)
    let expandButton = AgentMonitorButton(frame: .zero)
    /// (#1642) The shown session has ended: Pause / Resume and Stop are hidden.
    private(set) var isEnded = false
    /// The shown session has a tab of its own to show in the lens (see `layout`).
    private(set) var hasPage = true
    /// What the caption line says instead of the step (see `message(for:)`).
    private var message: String?
    private(set) var thumbnails: [AgentMonitorThumbnailView] = []
    private var colorHex = "#2F6FDE"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizesSubviews = false
        ScribbleLabels.identify(self, "aere.agentMonitor.card", label: "Agent monitor")
        ScribbleLabels.identify(nameLabel, "aere.agentMonitor.name")
        nameLabel.lineBreakMode = .byTruncatingTail
        ScribbleLabels.identify(captionLabel, "aere.agentMonitor.caption")
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.maximumNumberOfLines = 1
        captionLabel.cell?.usesSingleLineMode = true
        takeOverButton.title = "Take over"
        pauseButton.title = "Pause"
        stopButton.title = "Stop"
        stopButton.style = .primary
        expandButton.title = "Expand"
        for button in [takeOverButton, pauseButton, stopButton, expandButton] { button.labelInset = 7 }
        ScribbleLabels.identify(takeOverButton, "aere.agentMonitor.takeOver", label: "Take over from the agent")
        ScribbleLabels.identify(pauseButton, "aere.agentMonitor.pause", label: "Pause the agent")
        ScribbleLabels.identify(stopButton, "aere.agentMonitor.stop", label: "Stop the agent")
        ScribbleLabels.identify(expandButton, "aere.agentMonitor.expand", label: "Show the agent's tab")
        for view in [nameLabel, foldButton, viewport, ring, captionLabel, takeOverButton, pauseButton, stopButton,
                     expandButton] as [NSView] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Lays the card out for a viewport of `aspect` (height / width) and `thumbnailCount` thumbnails (none below 2).
    /// `hasPage` false (2026-12-18, owner): the session has no tab of its own (it only looks at the person's tabs or page,
    /// or hasn't opened one yet): no lens box and no buttons (each needs a tab), just the name and the caption, or
    /// `message` (`message(for:)`) in the caption's place, on more lines when one is too short for it.
    /// Returns true when the buttons moved (the press guard re-arms).
    @discardableResult
    func layout(aspect: CGFloat, thumbnailCount: Int, ended: Bool = false, hasPage: Bool = true, message: String? = nil) -> Bool {
        let pad = AgentMonitorLayout.pad
        let width = AgentMonitorLayout.cardWidth
        let inner = AgentMonitorLayout.viewportWidth
        let nameX = pad + 16
        let nameEnd = AgentMonitorLayout.headerMarkFrame(size: AgentMonitorLayout.headerMarkMaxSize).minX - 6
        nameLabel.frame = NSRect(x: nameX, y: 9, width: max(0, nameEnd - nameX), height: 18)
        foldButton.frame = AgentMonitorLayout.foldButtonFrame
        let viewportRect = NSRect(x: pad, y: AgentMonitorLayout.headerHeight + 6, width: inner,
                                  height: (inner * aspect).rounded())
        viewport.frame = viewportRect
        ring.frame = viewportRect.insetBy(dx: -4, dy: -4)
        viewport.isHidden = !hasPage
        ring.isHidden = !hasPage
        setMessage(message)
        captionLabel.frame = NSRect(x: pad + 2, y: hasPage ? viewportRect.maxY + 9 : AgentMonitorLayout.headerHeight + 4,
                                    width: inner - 4, height: captionHeight(width: inner - 4))
        let buttonsY = captionLabel.frame.maxY + 6
        let gap = AgentMonitorLayout.buttonGap
        // (#1642, owner's default) After the session ended only Take over and Expand are left (nothing to pause or stop).
        let endedChanged = ended != isEnded || hasPage != self.hasPage
        isEnded = ended
        self.hasPage = hasPage
        let shown = !hasPage ? [] : ended ? [takeOverButton, expandButton] : [takeOverButton, pauseButton, stopButton, expandButton]
        var x = pad
        for (button, buttonWidth) in zip(shown, buttonWidths(shown, room: inner - CGFloat(shown.count - 1) * gap)) {
            button.frame = NSRect(x: x, y: buttonsY, width: buttonWidth, height: AgentMonitorLayout.buttonHeight)
            x += buttonWidth + gap
        }
        pauseButton.isHidden = ended || !hasPage
        stopButton.isHidden = ended || !hasPage
        takeOverButton.isHidden = !hasPage
        expandButton.isHidden = !hasPage
        var bottom = hasPage ? buttonsY + AgentMonitorLayout.buttonHeight : captionLabel.frame.maxY
        let count = thumbnailCount >= 2 ? thumbnailCount : 0
        let changed = count != thumbnails.count
        while thumbnails.count > count { thumbnails.removeLast().removeFromSuperview() }
        while thumbnails.count < count {
            let view = AgentMonitorThumbnailView(index: thumbnails.count)
            addSubview(view)
            thumbnails.append(view)
        }
        if count > 0 {
            bottom += 10
            let size = AgentMonitorLayout.thumbnailSize
            let perRow = AgentMonitorLayout.thumbnailsPerRow
            for (index, view) in thumbnails.enumerated() {
                let column = index % perRow
                let row = index / perRow
                view.frame = NSRect(x: pad + CGFloat(column) * (size.width + AgentMonitorLayout.thumbnailGap),
                                    y: bottom + CGFloat(row) * (size.height + AgentMonitorLayout.thumbnailGap),
                                    width: size.width, height: size.height)
            }
            let rows = (thumbnails.count + perRow - 1) / perRow
            bottom += CGFloat(rows) * size.height + CGFloat(rows - 1) * AgentMonitorLayout.thumbnailGap
        }
        let height = bottom + pad + 2
        let newSize = NSSize(width: width + AereTheme.shadowOffset, height: height + AereTheme.shadowOffset)
        let moved = changed || endedChanged || frame.size != newSize
        setFrameSize(newSize)
        needsDisplay = true
        return moved
    }

    /// (2026-12-26) What a card without a page says in its caption line while the session needs the person or failed:
    /// attention's note card has no page to lie on there, and lay over the caption with the caption's ends sticking out.
    static func message(for entry: AgentMonitorEntry) -> String? {
        guard entry.tabID == nil else { return nil }
        switch entry.state {
        case .needsYou(let need): return displayText(need.note, limit: 300)
        case .failed(let reason): return displayText(reason, limit: 300)
        case .working, .done: return nil
        }
    }

    private func setMessage(_ message: String?) {
        guard message != self.message else { return }
        self.message = message
        let isMessage = message != nil
        captionLabel.font = AereTheme.nsBodyFont(size: 12, weight: isMessage ? .semibold : .regular)
        captionLabel.textColor = (isMessage ? AereTheme.Swatch.ink : .inkSecondary).nsColor
        captionLabel.cell?.usesSingleLineMode = !isMessage
        captionLabel.maximumNumberOfLines = isMessage ? 0 : 1
        captionLabel.lineBreakMode = isMessage ? .byWordWrapping : .byTruncatingTail
    }

    private func captionHeight(width: CGFloat) -> CGFloat {
        let oneLine = AgentMonitorLayout.captionHeight
        guard let message, let font = captionLabel.font else { return oneLine }
        // A label keeps 2 pt free on each side of its text. The text is short (60 to 80 characters), so all of it shows.
        let text = NSAttributedString(string: message, attributes: [.font: font])
            .boundingRect(with: NSSize(width: width - 4, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(oneLine, ceil(text.height) + 2)
    }

    /// (2026-12-18) The button row's widths, filling `room`. Equal widths when every label fits on one line that way;
    /// otherwise each button gets what its label needs plus an equal share of what is left, so "Take over" and "Expand"
    /// never wrap onto two lines (equal quarters of the 340 pt card were too narrow for them). Pause is measured with
    /// "Resume" too, so nothing moves when it flips. If even that can't fit, the labels step down a point at a time.
    private func buttonWidths(_ buttons: [AgentMonitorButton], room: CGFloat) -> [CGFloat] {
        guard !buttons.isEmpty else { return [] }
        func needed(_ button: AgentMonitorButton) -> CGFloat {
            let titles = button === pauseButton ? ["Pause", "Resume", button.title] : [button.title]
            return titles.map { Self.oneLineWidth(of: button, for: $0) }.max() ?? 0
        }
        var titleSize: CGFloat = 13
        var needs: [CGFloat] = []
        while true {
            for button in buttons where button.titleSize != titleSize { button.titleSize = titleSize }
            needs = buttons.map(needed)
            if needs.reduce(0, +) <= room || titleSize <= 11 { break }
            titleSize -= 1
        }
        let equal = floor(room / CGFloat(buttons.count))
        var widths: [CGFloat]
        // Equal when that already fits, and (never expected) when even the smallest labels can't fit: wrapping beats
        // running off the card.
        if needs.allSatisfy({ $0 <= equal }) || needs.reduce(0, +) > room {
            widths = Array(repeating: equal, count: buttons.count)
        } else {
            let spare = max(0, room - needs.reduce(0, +))
            widths = needs.map { floor($0 + spare / CGFloat(buttons.count)) }
        }
        // The last button ends at the row's right edge (rounding never leaves a ragged gap).
        widths[widths.count - 1] = max(widths[widths.count - 1], room - widths.dropLast().reduce(0, +))
        return widths
    }

    /// (Perf, n8) `oneLineWidth` is pure in the label and the button's title size, style and inset, and every monitor
    /// refresh measured the same few labels again (6-18 times): each width is measured once.
    private struct LabelWidthKey: Hashable {
        var title: String, titleSize: CGFloat, style: ScribbleNSButton.Style, labelInset: CGFloat
    }
    private static var labelWidths: [LabelWidthKey: CGFloat] = [:]

    private static func oneLineWidth(of button: AgentMonitorButton, for title: String) -> CGFloat {
        let key = LabelWidthKey(title: title, titleSize: button.titleSize, style: button.style, labelInset: button.labelInset)
        if let known = labelWidths[key] { return known }
        let width = button.oneLineWidth(for: title)
        if labelWidths.count > 256 { labelWidths.removeAll(keepingCapacity: true) }
        labelWidths[key] = width
        return width
    }

    /// The card's face (without the checker shadow).
    var faceRect: NSRect {
        NSRect(x: 1, y: 1, width: bounds.width - AereTheme.shadowOffset - 2, height: bounds.height - AereTheme.shadowOffset - 2)
    }

    /// One line of text safe to draw: control, bidi and zero-width characters dropped (line breaks become spaces), cut at
    /// `limit` characters. The agent writes these strings; nothing of them may reorder or hide the buttons' labels.
    static func displayText(_ raw: String, limit: Int) -> String {
        var out = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x0A, 0x0D, 0x09, 0x2028, 0x2029: out.append(" ")
            case 0x00...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0x061C, 0xFEFF: continue
            default: out.append(scalar)
            }
        }
        return String(String(out).prefix(limit))
    }

    func apply(_ entry: AgentMonitorEntry) {
        if colorHex != entry.colorHex {
            colorHex = entry.colorHex
            needsDisplay = true
        }
        ring.colorHex = entry.colorHex
        let name = Self.displayText(entry.agentName, limit: 80)
        if nameLabel.stringValue != name {
            nameLabel.stringValue = name
            nameLabel.setAccessibilityLabel(name)
        }
        let caption = message ?? Self.displayText(entry.caption, limit: 300)
        if captionLabel.stringValue != caption {
            captionLabel.stringValue = caption
            captionLabel.setAccessibilityLabel(caption)
            captionLabel.toolTip = caption
        }
        let pauseTitle = entry.isPaused ? "Resume" : "Pause"
        if pauseButton.title != pauseTitle {
            pauseButton.title = pauseTitle
            pauseButton.setAccessibilityLabel(entry.isPaused ? "Give control back to the agent" : "Pause the agent")
        }
        pauseButton.setAccessibilityValue(entry.isPaused ? "paused" : "running")
        let hasTab = entry.tabID != nil
        takeOverButton.isEnabled = hasTab
        expandButton.isEnabled = hasTab
        pauseButton.isEnabled = hasTab && !isEnded
        stopButton.isEnabled = hasTab && !isEnded
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard faceRect.contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let face = faceRect
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: AereTheme.cornerRadius,
                                                  seed: Self.seed, wobble: 0.6, outline: false, anchored: true)
        ScribbleTexture.fillChecker(ctx, area: shadow.cgPath, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell)
        let body = ScribblePen.roughRoundedRect(face, radius: AereTheme.cornerRadius, seed: Self.seed, wobble: 0.6,
                                                outline: false, anchored: true)
        ctx.addPath(body.cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        let outline = ScribblePen.roughRoundedRect(face.insetBy(dx: 0.5, dy: 0.5), radius: AereTheme.cornerRadius,
                                                   seed: Self.seed, wobble: 0.6, outline: true, anchored: true)
        ctx.addPath(outline.cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        // The session's colour dot before the name.
        let dot = NSRect(x: AgentMonitorLayout.pad + 1, y: 13, width: 10, height: 10)
        ctx.setFillColor(AgentMarking.color(colorHex).cgColor)
        ctx.fillEllipse(in: dot)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: dot)
    }
}

// MARK: - Viewport, lens, face, ring, cursor

/// The page area: clips the lens, shows the face when there is no live page, hosts the cursor. View-only: it takes
/// every press itself (and the panel swallows them before that), so nothing reaches the web view inside.
@MainActor
final class AgentMonitorViewportView: FlippedView {
    let lens = AgentMonitorLensView()
    let faceLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizesSubviews = false
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        ScribbleLabels.identify(self, "aere.agentMonitor.viewport", label: "Agent's page (view only)")
        ScribbleLabels.identify(faceLabel, "aere.agentMonitor.face")
        faceLabel.alignment = .center
        faceLabel.isHidden = true
        lens.alphaValue = 1
        addSubview(lens)
        addSubview(faceLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    // View-only: presses end here.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    func showFace(_ text: String?) {
        faceLabel.stringValue = text ?? ""
        faceLabel.setAccessibilityLabel(text)
        faceLabel.isHidden = text == nil
        let height: CGFloat = 18
        faceLabel.frame = NSRect(x: 8, y: (bounds.height - height) / 2, width: bounds.width - 16, height: height)
        layer?.backgroundColor = AereTheme.Swatch.paper.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = AereTheme.Swatch.paper.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

/// The clipping lens the lent web view lives in (the miniplayer's crop-lens approach): frame = the page fitted into
/// the viewport, bounds = the whole web view rect, so AppKit scales the page's coordinates (no layer transform, no
/// resize). Never hit-tested, never draws. Tells its owner when something else takes the web view out of it.
@MainActor
final class AgentMonitorLensView: FlippedView {
    /// Called when a subview is about to leave the lens (the agent window's pane taking its web view back).
    var onSubviewLeaving: ((NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        autoresizesSubviews = false
        identifier = NSUserInterfaceItemIdentifier("aere.agentMonitor.lens")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        onSubviewLeaving?(subview)
    }
}

/// The ring in the session's colour around the lens. Click-through.
@MainActor
final class AgentMonitorRingView: NSView {
    var colorHex = "#2F6FDE" {
        didSet {
            guard colorHex != oldValue else { return }
            setAccessibilityValue(colorHex)
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("aere.agentMonitor.ring")
        setAccessibilityIdentifier("aere.agentMonitor.ring")
        setAccessibilityValue(colorHex)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ring = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 10,
                                                seed: AereTheme.seed(for: "agentMonitorRing"), wobble: 0.5,
                                                outline: true, anchored: true)
        ctx.addPath(ring.cgPath)
        ctx.setStrokeColor(AgentMarking.color(colorHex).cgColor)
        ctx.setLineWidth(3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// The agent's pen nib (the page's cursor, smaller) drawn over the lens at the point the driver showed it, gone after
/// `AgentMarking.cursorLifetime`.
@MainActor
final class AgentMonitorCursorView: NSView {
    var colorHex = "#2F6FDE" { didSet { needsDisplay = true } }
    private var fadeTimer: Timer?
    /// Tests: where the tip was drawn last, in the viewport's coordinates.
    private(set) var tip: CGPoint = .zero
    /// The nib's writing tip inside this 20 × 24 view (the nib rises up and to the right of it).
    private static let tipInLocal = CGPoint(x: 2, y: 22.5)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 24))
        identifier = NSUserInterfaceItemIdentifier("aere.agentMonitor.cursor")
        setAccessibilityIdentifier("aere.agentMonitor.cursor")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(at point: CGPoint) {
        tip = point
        frame = NSRect(x: point.x - Self.tipInLocal.x, y: point.y - Self.tipInLocal.y, width: 20, height: 24)
        alphaValue = 1
        setAccessibilityValue("\(Int(point.x.rounded())),\(Int(point.y.rounded()))") // `point` is finite and bounded (the controller clamps it)
        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: AgentMarking.cursorLifetime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        }
    }

    override func removeFromSuperview() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        super.removeFromSuperview()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.translateBy(x: Self.tipInLocal.x, y: Self.tipInLocal.y)
        let scale: CGFloat = 0.72
        ctx.addPath(AgentNib.outline(scale: scale))
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(AgentNib.outline(scale: scale))
        ctx.addPath(AgentNib.slit(scale: scale))
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.addPath(AgentNib.hole(scale: scale))
        ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(AgentNib.tip(scale: scale))
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
    }
}

// MARK: - Thumbnails

/// One session in the strip: colour ring, a still of its page (refreshed on entry changes, throttled), its name.
/// Pressing it switches the lens to that session's tab.
@MainActor
final class AgentMonitorThumbnailView: NSView {
    let index: Int
    var onPress: (() -> Void)?
    private(set) var image: NSImage?
    private var colorHex = "#2F6FDE"
    private var name = ""
    private(set) var isSelected = false
    /// (#1643) The session's page is gone (tab closed, no web view) or its still came back one flat colour: the
    /// thumbnail shows "No page" instead of a blank picture.
    private(set) var showsNoPage = false

    init(index: Int) {
        self.index = index
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.agentMonitor.thumbnail.\(index)")
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ entry: AgentMonitorEntry, image: NSImage?, selected: Bool, noPage: Bool = false) {
        let shownName = AgentMonitorCardView.displayText(entry.agentName, limit: 80)
        let image = noPage ? nil : image
        let changed = entry.colorHex != colorHex || shownName != name || image !== self.image || selected != isSelected
            || noPage != showsNoPage
        colorHex = entry.colorHex
        name = shownName
        self.image = image
        isSelected = selected
        showsNoPage = noPage
        toolTip = noPage ? "\(shownName): no page" : shownName
        setAccessibilityLabel(shownName)
        setAccessibilityValue(selected ? "selected" : "")
        if changed { needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    /// (#1644) A name that doesn't fit is cut in its agent part, so the session number ("· 2") always shows.
    static func fitted(_ name: String, width: CGFloat, attributes: [NSAttributedString.Key: Any]) -> String {
        func fits(_ text: String) -> Bool { NSAttributedString(string: text, attributes: attributes).size().width <= width }
        guard !fits(name) else { return name }
        let parts = name.components(separatedBy: " · ")
        guard parts.count >= 2, let number = parts.last, Int(number) != nil else { return name }
        var base = parts.dropLast().joined(separator: " · ")
        let suffix = "… · \(number)"
        while !base.isEmpty, !fits(base + suffix) { base.removeLast() }
        return base + suffix
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 2, dy: 2)
        let picture = NSRect(x: box.minX + 2, y: box.minY + 2, width: box.width - 4, height: box.height - 18)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(picture)
        if let image {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: picture).addClip()
            image.draw(in: AgentMonitorLayout.fit(image.size, in: picture), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            // No still yet (its page isn't in a window until the lens shows it), or (#1643) no page at all.
            let hint = NSAttributedString(string: showsNoPage ? "No page" : "…", attributes: [
                .font: AereTheme.nsBodyFont(size: showsNoPage ? 10 : 14, weight: .semibold),
                .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ])
            let size = hint.size()
            hint.draw(at: NSPoint(x: picture.midX - size.width / 2, y: picture.midY - size.height / 2))
        }
        let ring = ScribblePen.roughRoundedRect(box, radius: 7, seed: AereTheme.seed(for: "agentMonitorThumb\(index)"),
                                                wobble: 0.5, outline: true, anchored: true)
        ctx.addPath(ring.cgPath)
        ctx.setStrokeColor(AgentMarking.color(colorHex).cgColor)
        ctx.setLineWidth(isSelected ? 3 : 1.6)
        ctx.strokePath()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 10, weight: isSelected ? .semibold : .regular),
            .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ]
        let text = NSAttributedString(string: Self.fitted(name, width: box.width - 8, attributes: attributes),
                                      attributes: attributes)
        text.draw(with: NSRect(x: box.minX + 4, y: box.maxY - 15, width: box.width - 8, height: 13),
                  options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
    }
}

// MARK: - Pill

/// The folded monitor: a small card with the colour dot, the agent's name and the step caption. Pressing it unfolds.
@MainActor
final class AgentMonitorPillView: NSView {
    var onPress: (() -> Void)?
    let label = ScribbleLabels.body("", size: 12, swatch: .ink, weight: .medium)
    private var colorHex = "#2F6FDE"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        ScribbleLabels.identify(self, "aere.agentMonitor.pill", label: "Show the agent monitor")
        setAccessibilityRole(.button)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        let size = AgentMonitorLayout.pillSize
        setFrameSize(NSSize(width: size.width + AereTheme.shadowOffset, height: size.height + AereTheme.shadowOffset))
        let markRoom = AgentMonitorLayout.pillMarkSize + AgentMonitorLayout.pillMarkInset + 6
        label.frame = NSRect(x: 30, y: (size.height - 16) / 2, width: size.width - 30 - markRoom, height: 16)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return faceRect.contains(local) ? self : nil
    }

    var faceRect: NSRect {
        NSRect(x: 1, y: 1, width: bounds.width - AereTheme.shadowOffset - 2, height: bounds.height - AereTheme.shadowOffset - 2)
    }

    func apply(_ entry: AgentMonitorEntry) {
        let agent = AgentMonitorCardView.displayText(entry.agentName, limit: 80)
        let caption = AgentMonitorCardView.displayText(entry.caption, limit: 300)
        let text = caption.isEmpty ? agent : "\(agent) · \(caption)"
        if label.stringValue != text {
            label.stringValue = text
            label.setAccessibilityLabel(text)
            setAccessibilityValue(text)
        }
        if colorHex != entry.colorHex {
            colorHex = entry.colorHex
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if faceRect.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.shadowOffset
        let face = faceRect
        let seed = AereTheme.seed(for: "agentMonitorPill")
        let radius = face.height / 2
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: off, dy: off), radius: radius, seed: seed, wobble: 0.5,
                                                  outline: false, anchored: true)
        ScribbleTexture.fillChecker(ctx, area: shadow.cgPath, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                    cell: AereTheme.checkerCell)
        let body = ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.5, outline: false,
                                                anchored: true)
        ctx.addPath(body.cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        let ring = ScribblePen.roughRoundedRect(face.insetBy(dx: 0.5, dy: 0.5), radius: radius, seed: seed, wobble: 0.5,
                                                outline: true, anchored: true)
        ctx.addPath(ring.cgPath)
        ctx.setStrokeColor(AgentMarking.color(colorHex).cgColor)
        ctx.setLineWidth(2.5)
        ctx.strokePath()
        let dot = NSRect(x: 12, y: face.midY - 5, width: 10, height: 10)
        ctx.setFillColor(AgentMarking.color(colorHex).cgColor)
        ctx.fillEllipse(in: dot)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: dot)
    }
}
