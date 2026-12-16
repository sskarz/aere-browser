//
//  ItemRemoval.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) Removing an item, the same everywhere:
//
//  - `BrowserWindowController.showUndoToast(_:undo:)`: "Deleted …  [Undo · 8]" at the bottom of the page card. Removing is
//    instant; the toast offers to take it back for `ItemUndo.seconds`. Several stack, each with its own Undo.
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
    var row = 0
    static let rowHeight: CGFloat = 58

    /// Its own id is `identifier`, its Undo's `<identifier>.undo`.
    convenience init(identifier: String = ItemUndoToast.standardIdentifier, label: String = "Deleted") {
        self.init(identifier: identifier, label: label, undoIdentifier: "\(identifier).undo", seedName: identifier)
    }
}

extension BrowserWindowController {
    /// The Undo toasts on screen in this window, newest last.
    var undoToasts: [ItemUndoToast] { rootView.subviews.compactMap { $0 as? ItemUndoToast } }

    /// "<message>  [Undo · 8]" at the bottom of the page card, after something was removed.
    ///
    /// `undo` puts it back and answers whether it could (false: the window says "Already deleted"). `link` is one extra
    /// button before Undo ("Show in Finder"). Whoever removed the item finishes the removal itself when the time is up.
    @discardableResult
    func showUndoToast(_ message: String, identifier: String = ItemUndoToast.standardIdentifier,
                       link: (title: String, identifier: String, action: () -> Void)? = nil,
                       undo: @escaping () -> Bool) -> ItemUndoToast {
        let toast = ItemUndoToast(identifier: identifier)
        if let link { toast.addLink(link.title, identifier: link.identifier, action: link.action) }
        let taken = Set(undoToasts.map(\.row))
        toast.row = (0...).first { !taken.contains($0) } ?? 0
        let seconds = ItemUndo.seconds
        toast.undoTitle = "Undo · \(Int(seconds.rounded()))"
        var anchor = rootView.container.convert(rootView.container.cardRect, to: rootView)
        anchor.size.height -= CGFloat(toast.row) * ItemUndoToast.rowHeight
        toast.present(message, seconds: seconds, in: rootView, anchor: anchor)
        toast.onUndo = { [weak self, weak toast] in
            toast?.removeFromSuperview()
            if !undo() { self?.rootView.pageNotice.show("Already deleted", kind: .info) }
        }
        // "Undo · 8", "Undo · 7", …
        let start = Date()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak toast] timer in
            MainActor.assumeIsolated {
                guard let toast, toast.superview != nil else { return timer.invalidate() }
                toast.undoTitle = "Undo · \(max(0, Int((seconds - Date().timeIntervalSince(start)).rounded(.up))))"
            }
        }
        return toast
    }
}

/// "Delete t3? Its chat goes; its artifacts stay.  [Cancel] [Delete]" in a small popover at the item. The question says
/// in plain words what goes and what stays.
@MainActor
final class ItemDeleteConfirm: NSObject {
    let view: FlippedView
    let questionLabel: NSTextField
    let cancelButton: ScribbleNSButton
    let deleteButton: ScribbleNSButton
    var onDelete: (() -> Void)?
    private var popover: NSPopover?

    /// (Tests) The last one asked. In a test nothing pops up: press `confirm()` or `cancel()` on it.
    private(set) static var last: ItemDeleteConfirm?

    /// `identifier` names the popover; its buttons are `<identifier>.cancel` and `<identifier>.confirm`.
    init(question: String, identifier: String = "aere.itemDelete", deleteTitle: String = "Delete") {
        view = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 92))
        questionLabel = ScribbleLabels.body(question, size: 13, swatch: .ink, weight: .semibold)
        questionLabel.maximumNumberOfLines = 5
        questionLabel.lineBreakMode = .byWordWrapping
        questionLabel.cell?.wraps = true
        cancelButton = .make("Cancel", identifier: "\(identifier).cancel", target: nil, action: nil)
        deleteButton = .make(deleteTitle, identifier: "\(identifier).confirm", style: .primary, target: nil, action: nil)
        deleteButton.faceSwatch = .accent
        super.init()
        ScribbleLabels.identify(view, identifier, label: question)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)
        [questionLabel, cancelButton, deleteButton].forEach(view.addSubview)
        let textHeight = max(18, ceil(questionLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 272, height: 400)).height ?? 34))
        questionLabel.frame = NSRect(x: 14, y: 14, width: 272, height: textHeight)
        let h = 28 + AereTheme.compactShadowOffset
        let y = questionLabel.frame.maxY + 14
        let deleteWidth = max(80, ceil(deleteButton.intrinsicContentSize.width) + 12)
        deleteButton.frame = NSRect(x: 300 - 14 - deleteWidth, y: y, width: deleteWidth, height: h)
        cancelButton.frame = NSRect(x: deleteButton.frame.minX - 8 - 80, y: y, width: 80, height: h)
        view.frame.size.height = y + h + 10
    }

    /// Asks at `anchor` (or at `rect` in it); `onDelete` runs on Delete only.
    static func ask(_ question: String, identifier: String = "aere.itemDelete", deleteTitle: String = "Delete",
                    at anchor: NSView, rect: NSRect? = nil, onDelete: @escaping () -> Void) {
        let confirm = ItemDeleteConfirm(question: question, identifier: identifier, deleteTitle: deleteTitle)
        confirm.onDelete = onDelete
        confirm.show(relativeTo: rect ?? anchor.bounds, of: anchor)
    }

    func show(relativeTo anchor: NSView) { show(relativeTo: anchor.bounds, of: anchor) }

    func show(relativeTo rect: NSRect, of anchor: NSView) {
        Self.last = self
        guard !AereLaunchOptions.current.isXCTestHost, anchor.window != nil else { return }
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        self.popover = popover
        popover.show(relativeTo: rect, of: anchor, preferredEdge: .maxY)
    }

    @objc private func cancelPressed() { popover?.close() }
    @objc private func deletePressed() {
        popover?.close()
        onDelete?()
    }

    /// (Tests) Presses Delete.
    func confirm() { deletePressed() }
    /// (Tests) Presses Cancel.
    func cancel() { cancelPressed() }
}
