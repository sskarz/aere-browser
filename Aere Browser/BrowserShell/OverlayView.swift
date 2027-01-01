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

/// A card with a line for what went wrong; nil hides the line.
@MainActor
protocol ErrorLabelCard: NSView {
    var errorLabel: NSTextField { get }
}

extension ErrorLabelCard {
    func showError(_ message: String?) {
        errorLabel.stringValue = message ?? ""
        errorLabel.isHidden = message == nil
        needsLayout = true
        superview?.needsLayout = true  // the card's height follows the line
    }
}

extension NSView {
    /// What Tab stops at in here, top to bottom, then left to right. Not AppKit's own order: it only builds one for a window that
    /// has been key.
    var tabStops: [NSView] {
        var found: [NSView] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else { return }
            if view !== self, view.canBecomeKeyView, view.acceptsFirstResponder { found.append(view) }
            if view is NSTextField { return }
            view.subviews.forEach(walk)
        }
        walk(self)
        func place(_ view: NSView) -> (CGFloat, CGFloat) {
            let frame = view.convert(view.bounds, to: nil)
            return ((-frame.maxY / 8).rounded(), frame.minX)
        }
        return found.sorted { place($0) < place($1) }
    }

    /// The keyboard goes to the next of its `tabStops`, or the one before, and round at the ends.
    func moveFocus(forward: Bool) {
        let stops = tabStops
        guard let window, !stops.isEmpty else { return }
        let editor = (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil }
        let current = editor ?? window.firstResponder as? NSView
        let next = switch stops.firstIndex(where: { $0 === current }) {
        case let index?: (index + (forward ? 1 : stops.count - 1)) % stops.count
        case nil: forward ? 0 : stops.count - 1
        }
        window.makeFirstResponder(stops[next])
        stops.forEach { $0.needsDisplay = true }
    }
}

/// The card itself. Subclasses add controls and lay them out inside `contentRect`.
class OverlayCardView: ScribbleDrawnView, NSTextFieldDelegate {
    let titleLabel: NSTextField
    var onCancel: (() -> Void)?
    /// Return in a text field of the card.
    var onSubmit: (() -> Void)?

    static let padding: CGFloat = 20
    /// False: the card's name is only VoiceOver's (what is on it says what it is).
    var showsTitle = true { didSet { titleLabel.isHidden = !showsTitle; needsDisplay = true } }
    /// From the view's top to `contentRect`.
    var headHeight: CGFloat { showsTitle ? 16 + titleLabel.fittingSize.height + 14 : 16 }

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
    // The release too: AppKit gives one that nothing takes to the view beneath, and a click into a field of the card then
    // pressed what lay there (#2352). Every view that floats over others needs both.
    override func mouseUp(with event: NSEvent) {}
    /// (2026-12-16) Nor do right-clicks. AppKit gives a right-click that nothing under the pointer has a menu for to the view
    /// beneath, and that was the page: its menu (Reload, Add Page to Sketchbook) opened over the card. A row or a field
    /// with a menu of its own shows it before the click gets here. (The overlay under the card keeps them too; this one is
    /// for a card shown without it.)
    override func rightMouseDown(with event: NSEvent) {}

    /// A ⌃-click beside the card is a right-click on a Mac, so it does nothing (`OverlayView.mouseDown`). Not for a card shown only
    /// while ⌃ is held (the ⌃Tab switcher): there every click carries ⌃, and a click beside it cancels it.
    var controlClickIsRightClick: Bool { true }

    /// The page's notices stand over the card while it is up (it stays open for what it does).
    var showsNoticesAbove: Bool { false }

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
        let top = showsTitle ? titleLabel.frame.maxY + 14 : face.minY + 16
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

    /// Esc while the card has something half typed in its form (a rename, an edit): leaves the form and answers true; the card
    /// stays. The window asks this first, because its Esc comes before the field's.
    func leaveForm() -> Bool { false }
    /// A click beside the card doesn't close it this time.
    var staysForClickBeside: Bool { false }

    override func cancelOperation(_ sender: Any?) { if !leaveForm() { onCancel?() } }

    /// Tab goes round the card's own controls, never to one behind it.
    var keepsTabInside = false

    /// Whether `command` is Tab or ⇧Tab, and was done.
    func movesFocus(by command: Selector) -> Bool {
        let forward = command == #selector(NSResponder.insertTab(_:))
        guard keepsTabInside, forward || command == #selector(NSResponder.insertBacktab(_:)) else { return false }
        moveFocus(forward: forward)
        return true
    }

    /// (From a button or a switch: a field asks its delegate.)
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 48, modifiers.isSubset(of: .shift),
           movesFocus(by: modifiers.isEmpty ? #selector(NSResponder.insertTab(_:)) : #selector(NSResponder.insertBacktab(_:))) { return }
        super.keyDown(with: event)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            if !leaveForm() { onCancel?() }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?()
            return true
        default:
            return movesFocus(by: commandSelector)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "overlay")
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: seed, dark: dark)
        guard showsTitle else { return }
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
        /// As tall as the window, at its leading edge (`trailing`: its right edge, for a sidebar on the right), with the
        /// sidebar and the page pushed aside beside it (LibraryPush.swift: `drawerOffset`). No scrim.
        case drawer(trailing: Bool)
        /// Where the closure puts the card (the recent downloads menu at its button).
        case placed((OverlayCardView) -> Void)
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isOutgoing, let hit = super.hitTest(point) else { return nil }
        // (What is beside a drawer: this view itself. In the root view's coordinates, which it fills.)
        return hit === self && passesThrough(convert(point, from: superview)) ? nil : hit
    }

    /// Whether a click beside the card goes to what is there instead of closing the card (the sidebar beside a drawer).
    var passesThrough: (NSPoint) -> Bool = { _ in false }

    var isDrawer: Bool { if case .drawer = placement { true } else { false } }
    /// How far a drawer has the window's content pushed aside: it comes in at the edge by as much.
    var drawerOffset: CGFloat = 0 {
        didSet { if drawerOffset != oldValue, isDrawer { placeDrawer() } }
    }
    var drawerWidth: CGFloat = 0 {
        didSet { if drawerWidth != oldValue, isDrawer { placeDrawer() } }
    }

    private func placeDrawer() {
        guard case .drawer(let trailing) = placement else { return }
        card.frame = NSRect(x: trailing ? bounds.width + drawerOffset : drawerOffset - drawerWidth, y: 0, width: drawerWidth, height: bounds.height)
    }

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
        // A ⌃-click is a right-click on a Mac: beside the card it does nothing either (see `rightMouseDown`).
        if event.modifierFlags.contains(.control), card.controlClickIsRightClick { return }
        let point = convert(event.locationInWindow, from: nil)
        if !card.frame.contains(point), !card.staysForClickBeside { onDismiss?() }
    }
    override func mouseUp(with event: NSEvent) {}

    /// (2026-12-16) A right-click on the card or beside it does nothing: it never opens the menu of what is behind (the page, a
    /// sidebar row), which AppKit would hand it to, and (owner) it doesn't close the card either, so a stray two-finger tap keeps
    /// what is half typed. An Undo toast over the card that has no menu ends here too. A ⌃-click comes as `mouseDown`, which does the same.
    override func rightMouseDown(with event: NSEvent) {}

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
        case .drawer:
            return placeDrawer()
        case .placed(let place):
            // (On its way out it stays where it is.)
            if !isOutgoing { place(card) }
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
        let old = card.frame, place = InkSettle.place(of: card)
        let frame = NSRect(origin: origin, size: NSSize(width: width, height: height))
        if frame != old {
            card.frame = frame
            // The card's controls take their final frames now: a click or a test right after the card appears must
            // find them where they are drawn (the reader's Listen button was once hit over the address pill's lock
            // glyph). Only on a frame change: typing inside a card leaves its frame alone.
            card.needsLayout = true
            card.layoutSubtreeIfNeeded()
        }
        // The card grew or shrank with what is in it (not the window): it glides to where it now belongs.
        defer { laidOutSize = bounds.size }
        guard laidOutSize == bounds.size, old.origin != card.frame.origin, !isOutgoing, !isTyping, let run = InkSettle(in: self) else { return }
        run.take(over: settling)
        run.glide(card, from: place, keeping: .center)
        settling = run
        run.start()
    }

    /// The card follows what is typed in it: nothing trails behind the words.
    private var isTyping: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: card) == true && window?.firstResponder is NSText }
    private var laidOutSize = NSSize.zero
    private var settling: InkSettle?

    override func draw(_ dirtyRect: NSRect) {
        guard case .centered = placement, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark).copy(alpha: 0.78)!)
        ctx.fill(bounds)
    }
}
