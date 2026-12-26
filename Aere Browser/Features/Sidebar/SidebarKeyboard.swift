//
//  SidebarKeyboard.swift
//  Aere Browser
//
//  (Managing things) The keyboard in the sidebar, as in Finder's: the arrow keys walk the rows, Return renames, ⌫ deletes,
//  ⌘↓ or Space opens, Esc goes back to the page.
//
//  A click never brings the keyboard here. Clicking a tab shows its page and the page has the keys, as it always had, so
//  ⌫ and typing in a page, a note, a Sketchbook, the address field or a name being typed can't reach a row. The sidebar has
//  the keys only while `SidebarKeyboard` is the window's first responder, and a mark round one row says so. It gets there by
//  Go to Sidebar (⌃⌘S, View menu, Command Bar) and no other way, not even by Tab.
//

import AppKit

/// Holds the keyboard for the whole sidebar (the rows themselves never do). It has no look and takes no clicks; its mark sits on
/// the row the keys act on.
final class SidebarKeyboard: NSView {
    private unowned let sidebar: SidebarView
    private let mark = ItemFocusMark(identifier: "aere.sidebarFocusMark")
    /// The row, tile or dot the keys act on, and its place among the others (for when it goes).
    private(set) var target: SidebarMenuTarget?
    private var index = 0
    /// Only `focus` lets it in: AppKit must not pick it by itself, as it picks the first view of the Tab order when a window
    /// opens or the view with the keyboard goes (with the Mac's Keyboard navigation on). ⌫ would then be about a row.
    private var isEntering = false
    /// One of the row's keys is doing its work, which may take the keyboard to another page for a moment.
    private var isActing = false
    /// Esc: the keyboard goes back to the page.
    var onLeave: (() -> Void)?
    /// The sidebar got the keyboard (true) or lost it: a hidden sidebar that came out for it stays while it has it.
    var onFocusChange: ((Bool) -> Void)?

    init(sidebar: SidebarView) {
        self.sidebar = sidebar
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        ScribbleLabels.identify(self, "aere.sidebarKeyboard", label: "Sidebar")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isFocused: Bool { window != nil && window?.firstResponder === self }

    /// Takes the keyboard, with the mark on `target`, or where it was (back from a rename or a ⌫), or on what is selected.
    func focus(on target: SidebarMenuTarget? = nil) {
        if isFocused { if let target { show(target) } } else {
            if let target { self.target = target }
            isEntering = true
            window?.makeFirstResponder(self)
            isEntering = false
        }
    }

    /// Go to Sidebar. In an empty Space the mark is on its dot: the person came here, so there is something to see.
    /// The mark starts at the selected tab, never where it was the last time: the person may have been to other tabs since and
    /// come back, and ⌫ would be about a row they aren't looking at.
    func enter() {
        if !isFocused { target = nil }
        focus()
        if isFocused, target == nil, let dot = currentDot { show(dot) }
    }

    /// A row was pressed: with the keyboard in the sidebar the mark goes along, so ⌫ is never about another row than the one
    /// just clicked. (A tab's page takes the keyboard as the press ends.)
    func rowWasPressed(_ id: UUID) {
        if isFocused { show(.item(id)) }
    }

    override var acceptsFirstResponder: Bool { isEntering && !isHiddenOrHasHiddenAncestor }
    override var canBecomeKeyView: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func becomeFirstResponder() -> Bool {
        guard isEntering else { return false }  // (`makeFirstResponder` doesn't look at `acceptsFirstResponder`)
        onFocusChange?(true)
        let selected = sidebar.projectSection.selectedTarget ?? sidebar.content.selectedID.map(SidebarMenuTarget.item)
        target = [target, selected].compactMap { $0 }.first(where: stops.contains) ?? (tiles + rows).first
        if let target { show(target) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        mark.removeFromSuperview()
        onFocusChange?(false)
        return true
    }

    /// The sidebar's rows changed: the mark stays on its row, or goes to the one that took its place. It never goes from a row
    /// to a Space's dot: after the last row there is nothing for ⌫ to act on until an arrow key picks something.
    func rowsDidChange() {
        guard isFocused || isActing, let target else { return }
        if stops.contains(target) { return show(target, scrolls: false) }
        let others: [SidebarMenuTarget]
        if case .space = target { others = dots } else { others = tiles + rows }
        if others.isEmpty {
            self.target = nil
            mark.removeFromSuperview()
        } else {
            show(others[min(index, others.count - 1)])
        }
    }

    /// Everything with a mark, from top to bottom.
    private var stops: [SidebarMenuTarget] { tiles + rows + dots }
    private var tiles: [SidebarMenuTarget] { sidebar.favoritesGrid.isHidden ? [] : sidebar.favoritesGrid.tiles.filter { !$0.isHidden }.map { .item($0.dragItemID) } }
    private var rows: [SidebarMenuTarget] {
        sidebar.projectSection.targets + (sidebar.pinnedRows + sidebar.todayRows).filter { !$0.isHiddenOrHasHiddenAncestor }
            .compactMap { ($0 as? SidebarDraggable).map { .item($0.dragItemID) } }
    }
    private var dots: [SidebarMenuTarget] { sidebar.spaceDots.filter { !$0.isHidden }.map { .space($0.entry.id) } }

    private var currentDot: SidebarMenuTarget? { dots.first { (sidebar.view(for: $0) as? SpaceDotButton)?.isCurrent == true } ?? dots.first }

    private func show(_ target: SidebarMenuTarget, scrolls: Bool = true) {
        guard let view = sidebar.view(for: target) else { return }
        self.target = target
        if case .space = target { index = dots.firstIndex(of: target) ?? 0 } else { index = (tiles + rows).firstIndex(of: target) ?? 0 }
        mark.mark(view)
        if scrolls {
            view.scrollToVisible(view.bounds)
            NSAccessibility.post(element: view, notification: .focusedUIElementChanged)
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let target else {
            // Nothing is marked (the last row went): an arrow picks the first row, or the Space's dot.
            switch event.keyCode {
            case 53: onLeave?()
            case 125, 126: if let next = (tiles + rows).first ?? currentDot { show(next) }
            default: super.keyDown(with: event)
            }
            return
        }
        let keys = sidebar.keysProvider?(target) ?? ItemRowKeys()
        let press = keys.press(keyCode: event.keyCode, modifiers: event.modifierFlags)
        isActing = press == .delete
        let isHandled = keys.handle(event)
        isActing = false
        if isHandled {
            // What went may have put another page in front, which takes the keyboard: the next row is next, as in a list. (If it
            // is still there, its page asks "Leave this page?", and the keys are for the question.)
            if press == .delete, !isFocused, !hasSomethingOver, self.target != target { focus() }
            if !isFocused { mark.removeFromSuperview() }
            return
        }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, let next = step(event.keyCode, from: target) else {
            switch event.keyCode {
            case 53: onLeave?()
            case 49 where !event.isARepeat: keys.open?()
            case 123...126: break  // an arrow with nowhere to go
            default: super.keyDown(with: event)
            }
            return
        }
        if next == target { fold(event.keyCode) } else { show(next) }
    }

    /// A card, a question or a text field that came up has the keyboard now.
    private var hasSomethingOver: Bool {
        (window?.contentView as? BrowserRootView)?.overlay != nil || SidebarRowRename.isTyping(in: window)
    }

    /// Where an arrow key goes; `target` itself: → and ← on a folder.
    private func step(_ keyCode: UInt16, from target: SidebarMenuTarget) -> SidebarMenuTarget? {
        let columns = FavoritesGridView.columns
        func at(_ list: [SidebarMenuTarget], _ index: Int) -> SidebarMenuTarget? { list.indices.contains(index) ? list[index] : nil }
        let isFolder = sidebar.view(for: target) is FolderRowView
        if sidebar.isAcross {
            // First line, second line, the agents' column: → and ← along a line, ↓ and ↑ from one to the next.
            let column = sidebar.projectSection.targets
            let lines = [dots + tiles, sidebar.lineTargets, column]
            guard let line = lines.firstIndex(where: { $0.contains(target) }), let place = lines[line].firstIndex(of: target) else { return nil }
            if line == 2 {
                switch keyCode {
                case 125: return at(column, place + 1)
                case 126: return at(column, place - 1) ?? lines[1].first ?? currentDot
                default: return nil
                }
            }
            switch keyCode {
            case 123: return at(lines[line], place - 1)
            case 124: return at(lines[line], place + 1)
            case 126: return line == 1 ? currentDot : nil
            case 125:
                if line == 1 { return isFolder ? target : column.first }
                return selectedInLine ?? lines[1].first ?? column.first
            default: return nil
            }
        }
        if let column = tiles.firstIndex(of: target) {
            switch keyCode {
            case 123: return at(tiles, column - 1)
            case 124: return at(tiles, column + 1)
            case 126: return at(tiles, column - columns)
            case 125: return at(tiles, column + columns) ?? rows.first ?? dots.first
            default: return nil
            }
        }
        if let dot = dots.firstIndex(of: target) {
            switch keyCode {
            case 123: return at(dots, dot - 1)
            case 124: return at(dots, dot + 1)
            case 126: return rows.last ?? tiles.last
            default: return nil
            }
        }
        guard let row = rows.firstIndex(of: target) else { return nil }
        switch keyCode {
        case 123, 124: return isFolder ? target : nil
        case 126: return at(rows, row - 1) ?? tiles.last
        case 125: return at(rows, row + 1) ?? currentDot
        default: return nil
        }
    }

    private var selectedInLine: SidebarMenuTarget? {
        sidebar.content.selectedID.map(SidebarMenuTarget.item).flatMap { sidebar.lineTargets.contains($0) ? $0 : nil }
    }

    private func fold(_ keyCode: UInt16) {
        if sidebar.isAcross, let target { return sidebar.press(target) }
        guard let target, let folder = sidebar.view(for: target) as? FolderRowView, folder.isExpanded == (keyCode == 123) else { return }
        sidebar.press(target)
    }
}
