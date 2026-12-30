//
//  KeyedItemList.swift
//  Aere Browser
//
//  (Managing things, docs/design/managing-things.md) The lists in Settings and on its cards, all with one way to pick a row:
//
//  - `KeyedItemView` is a row: a click (or ↑ ↓) puts the keyboard on it, and the focus line round it says so. ⌫ removes it,
//    Return or a double-click renames it, or opens its editor where it has no name, Space does its switch, a right-click
//    shows its menu. Only while the row itself has the keyboard: never while a field is typed in, or while one of its own
//    buttons has the keyboard.
//  - `KeyedItemList` is the rows in order. It keeps the line on its row when the list is made again. A row that was removed
//    hands it to the one that took its place, and only to one of the same kind: ⌫ on the last "never saved" site must not
//    leave the keyboard on a password.
//  - `RemovedPlaces` remembers where removed items were, so Undo puts several back in their order, whichever comes first.
//  - `ItemUndoToast.show(_:in:undo:)`: the Undo toast in any window (Settings has no page card).
//

import AppKit

class KeyedItemView: ScribbleDrawnView {
    /// The same for the same item when its list is made again.
    let itemID: String
    /// What sort of item it is, in a list that shows several.
    let itemKind: String
    /// Opens or edits it.
    var onOpen: (() -> Void)?
    /// For one with a name of its own to change.
    var onRename: (() -> Void)?
    /// Removes it (at once with Undo, or the question).
    var onDelete: (() -> Void)?
    /// Its switch.
    var onSpace: (() -> Void)?
    var itemMenu: (() -> ItemMenu)?
    fileprivate(set) weak var list: KeyedItemList?

    init(itemID: String, kind: String = "") {
        self.itemID = itemID
        itemKind = kind
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { list != nil }

    override func menu(for event: NSEvent) -> NSMenu? { itemMenu?().build() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty { (onRename ?? onOpen)?() }
    }

    /// Puts the row round `rect` of its list view with room for the focus line, and lets what is in it keep the list view's own
    /// coordinates (for a list that lays its labels and buttons out itself).
    func cover(_ rect: NSRect, outset: NSSize = NSSize(width: 8, height: 3)) {
        frame = rect.insetBy(dx: -outset.width, dy: -outset.height)
        setBoundsOrigin(frame.origin)
        if list?.mark.superview === self { list?.mark.mark(self) }
    }

    override func becomeFirstResponder() -> Bool {
        list?.mark.mark(self)
        // (A row of a list just made again has no place yet.)
        if bounds.isEmpty { scrollsOnceLaidOut = true; needsLayout = true } else { scrollToVisible(bounds) }
        return true
    }

    private var scrollsOnceLaidOut = false

    override func layout() {
        super.layout()
        guard scrollsOnceLaidOut, !bounds.isEmpty else { return }
        scrollsOnceLaidOut = false
        scrollToVisible(bounds)
    }

    override func resignFirstResponder() -> Bool {
        if list?.mark.superview === self { list?.mark.removeFromSuperview() }
        return true
    }

    override func keyDown(with event: NSEvent) {
        // (A key that a button or a field in the row leaves alone comes up here.)
        guard window?.firstResponder === self else { return super.keyDown(with: event) }
        if ItemRowKeys(open: onOpen, rename: onRename, delete: onDelete).handle(event) { return }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 125: list?.move(from: self, by: 1)
        case 126: list?.move(from: self, by: -1)
        case 49 where onSpace != nil: if !event.isARepeat { onSpace?() }
        case 53 where list?.onEscape != nil: list?.onEscape?()
        default: super.keyDown(with: event)
        }
    }
}

@MainActor
final class KeyedItemList {
    let mark: ItemFocusMark
    private(set) var items: [KeyedItemView] = []
    /// Esc on a row (a card closes; nil: the window decides).
    var onEscape: (() -> Void)?
    /// ↑ on the first row (back to the search field).
    var onLeaveTop: (() -> Void)?

    /// `markIdentifier` names the focus line ("aere.passwords.focusMark").
    init(markIdentifier: String) { mark = ItemFocusMark(identifier: markIdentifier) }

    /// The row with the keyboard.
    var focusedItem: KeyedItemView? { items.first { $0.window != nil && $0.window?.firstResponder === $0 } }

    /// Makes the list again: `rebuild` takes the old rows away and answers the new ones, already in their list view. The
    /// keyboard stays with its row (see `successor`); a list that didn't have it doesn't take it.
    func update(_ rebuild: () -> [KeyedItemView]) {
        let old = items
        let focused = focusedItem
        let window = focused?.window
        items = rebuild()
        for item in items { item.list = self }
        guard let focused, let window, let index = old.firstIndex(where: { $0 === focused }) else { return }
        let next = Self.successor(of: index, in: old.map { ($0.itemID, $0.itemKind) }, among: items.map { ($0.itemID, $0.itemKind) })
        guard let next else {
            // Nothing of its kind is left: the keyboard is on no row, so a second ⌫ does nothing.
            if window.firstResponder === focused { window.makeFirstResponder(nil) }
            return
        }
        window.makeFirstResponder(items[next])
    }

    /// Where the keyboard goes when the row at `index` of `old` was on it: the same item, else the one of its kind that took
    /// its place, else that kind's last. nil: none of its kind is left.
    static func successor(of index: Int, in old: [(id: String, kind: String)], among new: [(id: String, kind: String)]) -> Int? {
        let was = old[index]
        if let same = new.firstIndex(where: { $0 == was }) { return same }
        let place = old[..<index].count { $0.kind == was.kind }
        let sameKind = new.indices.filter { new[$0].kind == was.kind }
        return sameKind.isEmpty ? nil : sameKind[min(place, sameKind.count - 1)]
    }

    func move(from item: KeyedItemView, by step: Int) {
        guard let index = items.firstIndex(where: { $0 === item }) else { return }
        if index + step < 0 { return onLeaveTop?() ?? () }
        guard items.indices.contains(index + step) else { return }
        item.window?.makeFirstResponder(items[index + step])
    }

    /// Puts the keyboard on the first row (↓ in the search field above it). False: there is none.
    @discardableResult
    func focusFirst() -> Bool {
        guard let first = items.first, let window = first.window else { return false }
        return window.makeFirstResponder(first)
    }

    /// Puts the keyboard on the item, if it is listed.
    @discardableResult
    func focus(_ itemID: String) -> Bool {
        guard let item = items.first(where: { $0.itemID == itemID }), let window = item.window else { return false }
        return window.makeFirstResponder(item)
    }
}

/// Where removed items of an ordered list were. (An index alone puts two items back the wrong way round when they are undone in
/// the order they were deleted.)
nonisolated struct RemovedPlaces<ID: Hashable> {
    /// The list with the removed ones still in it.
    private var order: [ID] = []

    /// Call before `id` goes from `list`.
    mutating func note(_ id: ID, in list: [ID]) {
        let listed = Set(list)
        var merged = list
        for (index, gone) in order.enumerated() where !listed.contains(gone) {
            let before = order[..<index].reversed().lazy.compactMap { merged.firstIndex(of: $0) }.first
            merged.insert(gone, at: before.map { $0 + 1 } ?? 0)
        }
        order = merged
    }

    /// Where `id` goes back into `list`: after the nearest one that was before it and is still there.
    func place(of id: ID, in list: [ID]) -> Int {
        guard let index = order.firstIndex(of: id) else { return list.count }
        return order[..<index].reversed().lazy.compactMap { list.firstIndex(of: $0) }.first.map { $0 + 1 } ?? 0
    }
}

extension ItemUndoToast {
    /// "<message>  [Undo · 8]" in `window`: a browser window's own place for it, else the bottom of the window (Settings).
    ///
    /// `undo` puts the item back and answers whether it could; if not, `failure` says why.
    @discardableResult
    static func show(_ message: String, in window: NSWindow?, failure: @escaping @autoclosure () -> String = "Already deleted",
                     undo: @escaping () -> Bool) -> ItemUndoToast? {
        if let browser = window?.windowController as? BrowserWindowController {
            return browser.showUndoToast(message) { [weak browser] in
                if undo() { return true }
                let reason = failure()
                guard reason != "Already deleted" else { return false }
                browser?.rootView.pageNotice.show(reason, kind: .info)
                return true
            }
        }
        guard let host = window?.contentView else { return nil }
        let toast = place(message, in: host)
        toast.onUndo = { [weak toast, weak host] in
            toast?.removeFromSuperview()
            guard !undo() else { return }
            say(failure(), in: host?.window)
        }
        return toast
    }

    /// The same place, with something to know and nothing to undo. It takes the place of the one before it.
    static func say(_ message: String, in window: NSWindow?) {
        if let browser = window?.windowController as? BrowserWindowController { return browser.rootView.pageNotice.show(message, kind: .info) }
        guard let host = window?.contentView else { return }
        toasts(in: window).filter { $0.undoTitle == "OK" }.forEach { $0.removeFromSuperview() }
        let notice = ItemUndoToast()
        notice.undoTitle = "OK"
        notice.playsUndoFlourish = false
        notice.onUndo = { [weak notice] in notice?.removeFromSuperview() }
        notice.present(message, seconds: ItemUndo.seconds, in: host, anchor: host.bounds)
    }

    /// The toasts in a window without a page card, newest last.
    static func toasts(in window: NSWindow?) -> [ItemUndoToast] { window?.contentView?.subviews.compactMap { $0 as? ItemUndoToast } ?? [] }

    private static func place(_ message: String, in host: NSView) -> ItemUndoToast {
        let shown = host.subviews.compactMap { $0 as? ItemUndoToast }
        shown.dropLast(most - 1).forEach { $0.removeFromSuperview() }
        // The lowest place no other toast is in.
        let taken = host.subviews.compactMap { $0 as? ItemUndoToast }.map(\.frame)
        let toast = ItemUndoToast()
        for row in 0..<most {
            var anchor = host.bounds
            anchor.size.height -= CGFloat(row) * rowHeight
            let middle = NSPoint(x: anchor.midX, y: anchor.maxY - rowHeight / 2)
            if row < most - 1, taken.contains(where: { $0.contains(middle) }) { continue }
            toast.offer(message, in: host, anchor: anchor)
            // (It stays at the bottom when a change of page changes the window's height.)
            toast.autoresizingMask = [host.isFlipped ? .minYMargin : .maxYMargin, .minXMargin, .maxXMargin]
            break
        }
        return toast
    }
}
