//
//  ItemRemoval.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) Removing an item, the same everywhere:
//
//  - `BrowserWindowController.showUndoToast(_:undo:)`: "Deleted …  [Undo · 8]" at the bottom of the page card. Removing is
//    instant; the toast offers to take it back for `ItemUndo.seconds`. Several stack, each with its own Undo.
//    `showUndoToastAsync` is the same for an undo that has to wait for the store.
//  - `ScribbleDrawnButton.removesAtOnce`: set it on the button that does so, or a double-click removes two rows.
//  - `ItemDeleteConfirm`: "Delete …?  [Cancel] [Delete]" in a small popover at the item, only where Undo is impossible.
//

import AppKit

/// How long every Undo is offered (the one place it is set).
@MainActor
enum ItemUndo {
    static let standardSeconds: TimeInterval = 8
    /// Tests shorten or lengthen it and put `standardSeconds` back.
    static var seconds: TimeInterval = standardSeconds
}

/// "Deleted Trips   [Show in Finder] [Undo · 8]"
final class ItemUndoToast: UndoToastView {
    static let standardIdentifier = "aere.undoToast"
    /// Its place from the bottom (a second one within the 8 s stacks above the first).
    fileprivate(set) var row = 0
    static let rowHeight: CGFloat = 58
    /// At most this many at once; the oldest makes room.
    static let most = 3
    /// The item it can bring back, for an owner that has to take the toast away when the item comes back another way.
    var itemID: UUID?

    /// Its own id is `identifier`, its Undo's `undoIdentifier` (nil: `<identifier>.undo`).
    convenience init(identifier: String = ItemUndoToast.standardIdentifier, undoIdentifier: String? = nil, label: String = "Deleted") {
        self.init(identifier: identifier, label: label, undoIdentifier: undoIdentifier ?? "\(identifier).undo", seedName: identifier)
    }

    /// Shows it at the bottom of `anchor` for `ItemUndo.seconds`, counting down ("Undo · 8", "Undo · 7", …).
    func offer(_ message: String, in host: NSView, anchor: NSRect) {
        let seconds = ItemUndo.seconds
        undoTitle = "Undo · \(Int(seconds.rounded()))"
        present(message, seconds: seconds, in: host, anchor: anchor)
        let start = Date()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.superview != nil else { return timer.invalidate() }
                self.undoTitle = "Undo · \(max(0, Int((seconds - Date().timeIntervalSince(start)).rounded(.up))))"
            }
        }
    }
}

extension BrowserWindowController {
    /// One extra button before Undo ("Show in Finder").
    typealias UndoToastLink = (title: String, identifier: String, action: () -> Void)

    /// The Undo toasts on screen in this window, newest last.
    var undoToasts: [ItemUndoToast] { rootView.subviews.compactMap { $0 as? ItemUndoToast } }

    /// "<message>  [Undo · 8]" at the bottom of the page card, after something was removed.
    ///
    /// `undo` puts it back and answers whether it could (false: the window says "Already deleted"). Whoever removed the
    /// item finishes the removal itself when the time is up.
    @discardableResult
    func showUndoToast(_ message: String, identifier: String = ItemUndoToast.standardIdentifier, undoIdentifier: String? = nil,
                       link: UndoToastLink? = nil, undo: @escaping () -> Bool) -> ItemUndoToast {
        let toast = offerUndoToast(message, identifier: identifier, undoIdentifier: undoIdentifier, link: link)
        toast.onUndo = { [weak self, weak toast] in
            toast?.removeFromSuperview()
            if undo() { self?.libraryCard?.takeBackNotice(message) } else { self?.sayAlreadyDeleted() }
        }
        return toast
    }

    /// The same for an item whose way back takes a moment (it is read from the store first).
    @discardableResult
    func showUndoToastAsync(_ message: String, identifier: String = ItemUndoToast.standardIdentifier, undoIdentifier: String? = nil,
                       link: UndoToastLink? = nil, undo: @escaping () async -> Bool) -> ItemUndoToast {
        let toast = offerUndoToast(message, identifier: identifier, undoIdentifier: undoIdentifier, link: link)
        toast.onUndo = { [weak self, weak toast] in
            toast?.removeFromSuperview()
            Task { if await undo() { self?.libraryCard?.takeBackNotice(message) } else { self?.sayAlreadyDeleted() } }
        }
        return toast
    }

    private func sayAlreadyDeleted() { rootView.pageNotice.show("Already deleted", kind: .info) }

    private func offerUndoToast(_ message: String, identifier: String, undoIdentifier: String?, link: UndoToastLink?) -> ItemUndoToast {
        let toast = ItemUndoToast(identifier: identifier, undoIdentifier: undoIdentifier)
        if let link { toast.addLink(link.title, identifier: link.identifier, action: link.action) }
        var anchor = rootView.toastAnchor
        // Deleting many quickly never covers the page, or goes off the top of a small page card.
        let most = min(ItemUndoToast.most, max(1, Int(anchor.height / ItemUndoToast.rowHeight)))
        undoToasts.dropLast(most - 1).forEach { $0.removeFromSuperview() }
        // (Tidy Tabs' and the other toasts with an Undo sit in the first place.)
        let taken = Set(rootView.subviews.compactMap { $0 as? UndoToastView }.map { ($0 as? ItemUndoToast)?.row ?? 0 })
        toast.row = (0...).first { !taken.contains($0) } ?? 0
        // (A message box can have grown or shrunk since the others came.)
        for other in undoToasts { other.frame.origin.y = (anchor.maxY - CGFloat(other.row) * ItemUndoToast.rowHeight - other.frame.height - 16).rounded() }
        anchor.size.height -= CGFloat(toast.row) * ItemUndoToast.rowHeight
        toast.offer(message, in: rootView, anchor: anchor)
        return toast
    }
}

/// What is in the popover. It takes Esc itself: a key a popover leaves alone goes on to the view it hangs on, and the
/// card there would close.
private final class ItemDeleteConfirmView: FlippedView {
    var onEscape: (() -> Void)?
    /// What a long question scrolls in.
    weak var longText: NSScrollView?

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onEscape?()
        case 125 where longText != nil: moveText(by: 45)
        case 126 where longText != nil: moveText(by: -45)
        default: super.keyDown(with: event)
        }
    }
    private func moveText(by distance: CGFloat) {
        guard let longText else { return }
        let clip = longText.contentView
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: distance)).origin)
        longText.reflectScrolledClipView(clip)
    }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    /// An ink outline inside the popover's round corners, or a paper question on a paper card has no edge.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        AereTheme.Swatch.ink.nsColor.setStroke()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 14.5, yRadius: 14.5)
        outline.lineWidth = 1.5
        outline.stroke()
    }
}

/// Under a popover's own view: paper, arrow and all.
final class ItemDeleteConfirmPaper: NSView {
    override func draw(_ dirtyRect: NSRect) {
        AereTheme.Swatch.card.nsColor.setFill()
        bounds.fill()
    }

    /// Paper, arrow and all, not see-through: on a light page its edge was lost. `view` is what the popover that is up shows.
    static func lay(under view: NSView) {
        guard let content = view.window?.contentView, let frame = content.superview else { return }
        let paper = ItemDeleteConfirmPaper(frame: frame.bounds)
        paper.autoresizingMask = [.width, .height]
        frame.addSubview(paper, positioned: .below, relativeTo: content)
    }
}

/// "Delete t3? Its chat goes; its artifacts stay.  [Cancel] [Delete]" in a small popover at the item. The question says
/// in plain words what goes and what stays.
///
/// It hangs on the card (or the window) the item is in, not on the item's own view: a list that is made again while the
/// question is up must not pull it away. So `onDelete` finds its item by id and does nothing when the item is gone.
@MainActor
final class ItemDeleteConfirm: NSObject {
    let view: FlippedView
    let questionLabel: NSTextField
    let cancelButton: ScribbleNSButton
    let deleteButton: ScribbleNSButton
    var onDelete: (() -> Void)?
    private var popover: NSPopover?
    /// What the popover hangs on.
    private weak var host: NSView?
    /// The item's view and what it was in when it was asked: the host is above all of these.
    private let askedIn = NSHashTable<NSView>.weakObjects()
    /// When the event came that the popover closed itself on.
    private var closedByEventAt: TimeInterval?

    /// A longer question scrolls: the popover has to fit on a small screen.
    static let mostTextHeight: CGFloat = 330

    /// The last one asked. (Tests) Nothing pops up in a test: press `confirm()` or `cancel()` on it.
    private(set) static var last: ItemDeleteConfirm?

    /// `identifier` names the popover; its buttons are `<identifier>.cancel` and `<identifier>.confirm`.
    /// `destructive`: the confirm button is red (false: an ordinary primary button, for a confirm that removes nothing).
    init(question: String, identifier: String = "aere.itemDelete", deleteTitle: String = "Delete", destructive: Bool = true) {
        let view = ItemDeleteConfirmView(frame: NSRect(x: 0, y: 0, width: 300, height: 92))
        self.view = view
        questionLabel = ScribbleLabels.body(question, size: 13, swatch: .ink, weight: .semibold)
        questionLabel.maximumNumberOfLines = 0  // what goes and what stays is never cut off
        questionLabel.lineBreakMode = .byWordWrapping
        questionLabel.cell?.wraps = true
        questionLabel.attributedStringValue = Self.styled(question, like: questionLabel)
        cancelButton = .make("Cancel", identifier: "\(identifier).cancel", target: nil, action: nil)
        deleteButton = .make(deleteTitle, identifier: "\(identifier).confirm", style: .primary, target: nil, action: nil)
        if destructive { deleteButton.faceSwatch = .accent }
        super.init()
        view.onEscape = { [weak self] in self?.withdraw() }
        ScribbleLabels.identify(view, identifier, label: question)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        [questionLabel, cancelButton, deleteButton].forEach(view.addSubview)
        func textHeight(_ width: CGFloat) -> CGFloat {
            max(18, ceil(questionLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 100_000)).height ?? 34))
        }
        questionLabel.frame = NSRect(x: 14, y: 14, width: 272, height: textHeight(272))
        if questionLabel.frame.height > Self.mostTextHeight {
            // A long one scrolls, with a scroller that always shows: nobody says yes to lines they don't know are there.
            let scroll = NSScrollView(frame: NSRect(x: 14, y: 14, width: 278, height: Self.mostTextHeight))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = false
            scroll.scrollerStyle = .legacy
            // (`contentSize` still is the one without a scroller here.)
            let width = scroll.frame.width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) - 6
            questionLabel.frame = NSRect(x: 0, y: 0, width: width, height: textHeight(width))
            scroll.documentView = questionLabel
            view.addSubview(scroll)
            view.longText = scroll
        }
        let h = 28 + AereTheme.compactShadowOffset
        let y = (view.longText?.frame ?? questionLabel.frame).maxY + 14
        let deleteWidth = max(80, ceil(deleteButton.intrinsicContentSize.width) + 12)
        deleteButton.frame = NSRect(x: 300 - 14 - deleteWidth, y: y, width: deleteWidth, height: h)
        cancelButton.frame = NSRect(x: deleteButton.frame.minX - 8 - 80, y: y, width: 80, height: h)
        view.frame.size.height = y + h + 10
    }

    /// Asks at `anchor` (or at `rect` in it); `onDelete` runs on Delete only.
    static func ask(_ question: String, identifier: String = "aere.itemDelete", deleteTitle: String = "Delete", destructive: Bool = true,
                    at anchor: NSView, rect: NSRect? = nil, onDelete: @escaping () -> Void) {
        let confirm = ItemDeleteConfirm(question: question, identifier: identifier, deleteTitle: deleteTitle, destructive: destructive)
        confirm.onDelete = onDelete
        confirm.show(relativeTo: rect ?? anchor.bounds, of: anchor)
    }

    func show(relativeTo anchor: NSView) { show(relativeTo: anchor.bounds, of: anchor) }

    /// The question itself in bold ink; what goes and what stays after it in the lighter one, so a long one reads at a glance.
    static func styled(_ question: String, like label: NSTextField) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSMutableAttributedString(string: question, attributes: [
            .font: label.font ?? AereTheme.nsBodyFont(size: 13, weight: .semibold),
            .foregroundColor: AereTheme.Swatch.ink.nsColor, .paragraphStyle: paragraph,
        ])
        // The last one: an item's own name may hold a question mark. Nothing after the question: all of it is the question.
        if !question.hasSuffix("?"), let end = question.range(of: "? ", options: .backwards)?.upperBound {
            text.addAttributes([.font: AereTheme.nsBodyFont(size: 12, weight: .regular),
                                .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor],
                               range: NSRange(end..., in: question))
        }
        return text
    }

    func show(relativeTo rect: NSRect, of anchor: NSView) {
        if Self.last !== self { Self.last?.withdraw() }
        Self.last = self
        let host = Self.host(of: anchor)
        self.host = host
        askedIn.removeAllObjects()
        var asker: NSView? = anchor
        while let view = asker, view !== host {
            askedIn.add(view)
            asker = view.superview
        }
        guard !AereLaunchOptions.current.isXCTestHost, anchor.window != nil else { return }
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        // Not the popover's see-through look: it blends text into what is behind, and "Delete" went grey. On both, so
        // paper and text still agree when the Mac turns dark with the question up.
        let look = NSAppearance(named: AereTheme.Swatch.isDark(host.effectiveAppearance) ? .darkAqua : .aqua)
        view.appearance = look
        popover.appearance = look
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        self.popover = popover
        popover.show(relativeTo: host.convert(rect, from: anchor), of: host, preferredEdge: host.isFlipped ? .maxY : .minY)
        ItemDeleteConfirmPaper.lay(under: view)
        // Esc is the question's while it is up, not the card's under it.
        view.window?.makeKey()
        view.window?.makeFirstResponder(view)
    }

    /// The card over the page `anchor` is in, else its window's content.
    private static func host(of anchor: NSView) -> NSView {
        var view: NSView? = anchor
        while let current = view {
            if current is OverlayCardView { return current }
            view = current.superview
        }
        return anchor.window?.contentView ?? anchor
    }

    /// Still waiting for an answer (a click elsewhere closes the popover: that is a no).
    private var isOpen: Bool {
        guard onDelete != nil else { return false }
        return AereLaunchOptions.current.isXCTestHost || popover?.isShown == true
    }

    /// Whether a question waits for its answer in `window`.
    static func isAsking(in window: NSWindow) -> Bool { last.map { $0.isOpen && $0.host?.window === window } ?? false }

    /// Esc while the window, not the popover, has the keyboard: closes only the question. False: none is up in `window`.
    static func escape(in window: NSWindow?) -> Bool {
        guard let last, last.isOpen, let window, last.host?.window === window else { return false }
        last.withdraw()
        return true
    }

    /// A click in `window` beside the question answers no and does nothing else: it must not also close the card under it
    /// or press what it landed on. True: the click was that one.
    static func takesClick(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let last, last.host?.window === window else { return false }
        guard isAnswer(clickAt: event.timestamp, closedAt: last.closedByEventAt, isOpen: last.isOpen) else { return false }
        last.withdraw()
        return true
    }

    /// Whether a click at `clickAt` is the one that answers the question: it is still up, or its popover closed itself on
    /// this very click already.
    nonisolated static func isAnswer(clickAt: TimeInterval, closedAt: TimeInterval?, isOpen: Bool) -> Bool {
        isOpen || closedAt == clickAt
    }

    /// What `view` shows goes (a card closes, a settings section shows another profile): a question asked in it goes too,
    /// unanswered.
    static func withdraw(askedIn view: NSView) {
        guard let last else { return }
        if last.askedIn.contains(view) || last.host.map({ $0 === view || $0.isDescendant(of: view) }) == true { last.withdraw() }
    }

    private func withdraw() {
        onDelete = nil
        popover?.close()
    }

    @objc private func cancelPressed() { withdraw() }
    /// Once: a second press while the popover fades deletes nothing more.
    @objc private func deletePressed() {
        let delete = onDelete
        withdraw()
        delete?()
    }

    /// (Tests) Presses Delete.
    func confirm() { deletePressed() }
    /// (Tests) Presses Cancel.
    func cancel() { cancelPressed() }
}

extension ItemDeleteConfirm: NSPopoverDelegate {
    func popoverWillClose(_ notification: Notification) {
        onDelete = nil
        closedByEventAt = NSApp.currentEvent?.timestamp
    }
}
