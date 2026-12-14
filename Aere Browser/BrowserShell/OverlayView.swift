//
//  OverlayView.swift
//  Aere Browser
//
//  In-window "sheets" and "popovers": a Scribble card laid over the browser's root view, either centered
//  over a paper scrim (Profiles manager) or anchored next to the control that opened it (Space editor,
//  archive drawer, profile switcher).
//
//  Why not NSPopover / beginSheet: both create separate windows whose ordering we can't pin behind the
//  user's apps under the test host, and sheet animations crawl on occluded windows (lesson 18). An overlay
//  is just more views in the same window: no ordering, no animation, and E2E tests find its controls with
//  the same in-process TestDriver lookups as the rest of the chrome.
//

import AppKit

/// (2026-12-14, Library drawer) A card that plays its own entrance and exit instead of the overlay fade. The root view
/// calls `playEntrance` once the card is laid out in the window, and on dismissal `playExit`, which must call `done`
/// exactly once when the card may leave the window (at once when nothing animates). `landMotion` ends anything in
/// flight at its final state (the window went away).
@MainActor
protocol OverlayChoreography: AnyObject {
    func playEntrance()
    func playExit(_ done: @escaping () -> Void)
    func landMotion()
}

/// The card itself. Subclasses add controls and lay them out inside `contentRect`.
class OverlayCardView: ScribbleDrawnView, NSTextFieldDelegate {
    let titleLabel: NSTextField
    var onCancel: (() -> Void)?
    /// Return in a text field of the card.
    var onSubmit: (() -> Void)?

    static let padding: CGFloat = 20

    init(identifier: String, title: String) {
        titleLabel = ScribbleLabels.title(title)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // Clicks on the card never fall through to the page.
    override func mouseDown(with event: NSEvent) {}

    /// Called once when the card leaves the window (dismissed, replaced, or the Space changed).
    func overlayDidDismiss() {}

    /// (#480) How the card blends in and out: a Peek is bigger and scales more (AereMotion `peekIn` / `peekOut`).
    var blendsAsPeek: Bool { false }
    /// (#480) The scale the card grows from when it appears (and shrinks to when it goes).
    var entryScale: CGFloat { blendsAsPeek ? 0.94 : 0.96 }

    /// Size of the whole view (card face + checker shadow) for an available width.
    func preferredSize(maxWidth: CGFloat) -> NSSize { NSSize(width: min(360, maxWidth), height: 200) }

    /// The card's face (the shadow is drawn below-right of it).
    var faceRect: NSRect {
        let off = AereTheme.shadowOffset
        return NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2)
    }

    /// Where subclasses put their controls: below the title, inside the padding.
    var contentRect: NSRect {
        let face = faceRect
        let top = titleLabel.frame.maxY + 14
        return NSRect(x: face.minX + Self.padding, y: top, width: face.width - 2 * Self.padding,
                      height: face.maxY - Self.padding - top)
    }

    override func layout() {
        super.layout()
        let face = faceRect
        let height = titleLabel.fittingSize.height
        titleLabel.frame = NSRect(x: face.minX + Self.padding, y: face.minY + 16, width: face.width - 2 * Self.padding,
                                  height: height)
    }

    func focus(_ view: NSView) {
        DispatchQueue.main.async { [weak self, weak view] in
            guard let view, let window = self?.window else { return }
            // (#489) A card dismissed before this ran is a fading ghost now: it must not take the keyboard.
            if (self?.superview as? OverlayView)?.isOutgoing == true { return }
            window.makeFirstResponder(view)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?()
            return true
        default:
            return false
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "overlay")
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: seed, dark: dark)
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: titleLabel.attributedStringValue.size().width,
                                          seed: seed, dark: dark)
    }
}

/// Full-window layer holding one card. Clicking outside the card dismisses it.
final class OverlayView: ScribbleDrawnView {
    enum Placement {
        /// Centered over a paper scrim (sheet).
        case centered
        /// Next to `anchor` (root-view coordinates), opening above it if there's room.
        case anchored(NSRect)
        /// (2026-12-14) A drawer over the sidebar's column: full height minus `inset`, from the window's leading edge
        /// (`trailing`: its right edge, for a sidebar on the right). No scrim: the page stays in view beside it.
        case drawer(trailing: Bool, inset: CGFloat)
    }

    let card: OverlayCardView
    let placement: Placement
    var onDismiss: (() -> Void)?
    /// (#480) The card was dismissed and is fading out: it takes no clicks, is hidden from accessibility and from
    /// the test driver's lookups, and goes when its animation ends.
    private(set) var isOutgoing = false

    func markOutgoing() {
        isOutgoing = true
        setAccessibilityHidden(true)
        // (#489) Nothing in a fading card can take the keyboard (a field's own delayed focus, a click race).
        func refuse(_ view: NSView) {
            (view as? NSControl)?.refusesFirstResponder = true
            view.subviews.forEach(refuse)
        }
        refuse(card)
        card.onCancel = nil
        onDismiss = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { isOutgoing ? nil : super.hitTest(point) }

    init(card: OverlayCardView, placement: Placement, identifier: String = "aere.overlay") {
        self.card = card
        self.placement = placement
        super.init(frame: .zero)
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        addSubview(card)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The backdrop dismisses on the first click, even while the window is inactive.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !card.frame.contains(point) { onDismiss?() }
    }

    override func layout() {
        super.layout()
        let margin: CGFloat = 16
        let size = card.preferredSize(maxWidth: max(200, bounds.width - 2 * margin))
        let width = min(size.width, bounds.width - 2 * margin)
        let height = min(size.height, bounds.height - 2 * margin)
        var origin: NSPoint
        switch placement {
        case .centered:
            origin = NSPoint(x: (bounds.width - width) / 2, y: max(margin, (bounds.height - height) * 0.32))
        case .drawer(let trailing, let inset):
            let drawerWidth = min(size.width, bounds.width - 2 * inset)
            let drawerHeight = max(0, bounds.height - 2 * inset)
            card.frame = NSRect(x: trailing ? bounds.width - inset - drawerWidth : inset, y: inset, width: drawerWidth,
                                height: drawerHeight)
            return
        case .anchored(let anchor):
            // (M13a) A control in the right half (a sidebar on the right) gets the card's right edge on its own,
            // so the card opens toward the page instead of running off the window.
            let preferredX = anchor.midX > bounds.midX ? anchor.maxX - width : anchor.minX
            let x = min(max(margin, preferredX), bounds.width - width - margin)
            if anchor.minY - height - 6 >= margin {
                origin = NSPoint(x: x, y: anchor.minY - height - 6)
            } else {
                origin = NSPoint(x: x, y: min(anchor.maxY + 6, bounds.height - height - margin))
            }
        }
        card.frame = NSRect(origin: origin, size: NSSize(width: width, height: height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard case .centered = placement, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark).copy(alpha: 0.78)!)
        ctx.fill(bounds)
    }
}
