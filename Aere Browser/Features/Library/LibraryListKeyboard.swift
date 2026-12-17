//
//  LibraryListKeyboard.swift
//  Aere Browser
//
//  (Managing things) The keyboard in a `LibraryListView` (the Library's sections, the History card, a page's Highlights):
//  one entry has the mark, the arrows move it, Return opens it, ⌫ removes it with Undo.
//
//  The search field keeps the keyboard until the person goes to the list: ↓ or Tab in the field, or a press on an entry that
//  only selects it. So ⌫ is about an entry only while a mark says which, and never about one while a search is typed. ↑ on
//  the first entry, or Tab, goes back to the field.
//

import AppKit

/// An entry whose name can be typed over in its place.
@MainActor
protocol LibraryRenamableEntry: NSView {
    var rename: SidebarRowRename { get }
    /// `done` gets the typed name, or nil for Escape.
    func beginRename(_ name: String, _ done: @escaping (String?) -> Void)
}

final class LibraryListKeyboard: NSView {
    private unowned let list: LibraryListView
    private let mark: ItemFocusMark
    /// The entry the keys act on, and its place (for when it goes).
    private(set) var entryID: String?
    private(set) var index = 0
    /// Only `focus` lets it in: AppKit must not pick it by itself when the view with the keyboard goes. ⌫ would then be about
    /// an entry nobody chose.
    private var isEntering = false
    /// Back to the search field.
    var onLeave: (() -> Void)?
    var onEscape: (() -> Void)?
    /// The mark is on entry `index` now (a capture shows larger).
    var onMove: ((Int) -> Void)?

    init(list: LibraryListView, identifier: String) {
        self.list = list
        mark = ItemFocusMark(identifier: "\(identifier).focusMark")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "\(identifier).keyboard")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isFocused: Bool { window?.firstResponder === self }

    override var acceptsFirstResponder: Bool { isEntering }
    override var canBecomeKeyView: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// ↓ or Tab in the search field goes to the list. With Keyboard Navigation on in System Settings Tab goes from control to
    /// control, as anywhere.
    static func enters(on command: Selector) -> Bool {
        command == #selector(NSResponder.moveDown(_:))
            || command == #selector(NSResponder.insertTab(_:)) && !NSApp.isFullKeyboardAccessEnabled
    }

    /// Puts the keyboard on entry `index` (nil: where it was last, else the first one). False: the list has none.
    @discardableResult
    func focus(on index: Int? = nil) -> Bool {
        guard let start = index ?? self.entryID.flatMap(list.index(ofEntry:)) ?? list.entry(from: 0, by: 1) else { return false }
        if !isFocused {
            isEntering = true
            window?.makeFirstResponder(self)
            isEntering = false
            guard isFocused else { return false }
        }
        show(start)
        return true
    }

    override func resignFirstResponder() -> Bool {
        mark.removeFromSuperview()
        return true
    }

    /// A new search or another section: the next ↓ starts at the top.
    func forget() {
        entryID = nil
        index = 0
        mark.removeFromSuperview()
    }

    /// The list has other entries: the mark stays on its entry, or goes to the one that took its place. With none left
    /// nothing is marked, and ⌫ does nothing.
    func entriesDidChange() {
        guard let entryID else { return }
        if let place = list.index(ofEntry: entryID) {
            index = place
        } else if let next = list.entry(from: index, by: 1) ?? list.entry(from: list.count - 1, by: -1) {
            index = next
            self.entryID = list.entryID?(next)
            if isFocused { onMove?(next) }
        } else {
            forget()
        }
    }

    /// The marked entry's view was built (again).
    func cellsDidChange() {
        guard isFocused, entryID != nil, let cell = list.cells[index] else { return mark.removeFromSuperview() }
        mark.mark(cell)
    }

    private func show(_ index: Int) {
        self.index = index
        entryID = list.entryID?(index)
        onMove?(index)
        list.scrollToEntry(index)
        cellsDidChange()
        if let cell = list.cells[index] { NSAccessibility.post(element: cell, notification: .focusedUIElementChanged) }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if event.keyCode == 53 { onEscape?(); return }
        if event.keyCode == 48 { onLeave?(); return }  // Tab, ⇧Tab
        guard entryID != nil else {
            // The last one went.
            guard plain, event.keyCode == 125 || event.keyCode == 126 else { return super.keyDown(with: event) }
            if !focus() { onLeave?() }
            return
        }
        let keys = list.keysForEntry?(index) ?? ItemRowKeys()
        let press = keys.press(keyCode: event.keyCode, modifiers: event.modifierFlags)
        if keys.handle(event) {
            // What went may have put another page in front, which takes the keyboard: the next entry is next, as in any list.
            if press == .delete, !isFocused, !isHiddenOrHasHiddenAncestor, window != nil {
                isEntering = true
                window?.makeFirstResponder(self)
                isEntering = false
                cellsDidChange()
            }
            return
        }
        guard plain, (123...126).contains(event.keyCode) else { return super.keyDown(with: event) }
        if let next = step(event.keyCode) { show(next) } else if event.keyCode == 126 { onLeave?() }
    }

    private func step(_ keyCode: UInt16) -> Int? {
        let columns = list.columns
        switch keyCode {
        case 125:  // ↓
            guard index + columns >= list.count else { return list.entry(from: index + columns, by: 1) }
            // From above a short last row to its end.
            return columns > 1 && index / columns < (list.count - 1) / columns ? list.count - 1 : nil
        case 126: return list.entry(from: index - columns, by: -1)
        case 123: return columns > 1 ? list.entry(from: index - 1, by: -1) : nil
        case 124: return columns > 1 ? list.entry(from: index + 1, by: 1) : nil
        default: return nil
        }
    }
}
