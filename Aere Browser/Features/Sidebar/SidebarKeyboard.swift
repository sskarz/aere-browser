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
//  Go to Sidebar (⌃⌘S, View menu, Command Bar), or by Tab when the Mac's Keyboard navigation is on.
//

import AppKit
import SwiftUI

/// Holds the keyboard for the whole sidebar (the rows themselves never do). It has no look and takes no clicks; its mark sits on
/// the row the keys act on.
final class SidebarKeyboard: NSView {
    private unowned let sidebar: SidebarView
    private let mark = SidebarFocusMark()
    /// The row, tile or dot the keys act on, and its place among the others (for when it goes).
    private(set) var target: SidebarMenuTarget?
    private var index = 0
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

    /// Takes the keyboard, with the mark on `target`, or where it was last, or on what is selected.
    func focus(on target: SidebarMenuTarget? = nil) {
        if let target { self.target = target }
        window?.makeFirstResponder(self)
    }

    override var acceptsFirstResponder: Bool { !isHiddenOrHasHiddenAncestor }
    // Tab stops here only with Keyboard navigation, as at any button; otherwise Tab goes on as before.
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled && super.canBecomeKeyView }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func becomeFirstResponder() -> Bool {
        let stops = stops
        let selected = sidebar.content.selectedID.map(SidebarMenuTarget.item)
        guard let start = [target, selected].compactMap({ $0 }).first(where: stops.contains) ?? stops.first else { return false }
        onFocusChange?(true)
        show(start)
        return true
    }

    override func resignFirstResponder() -> Bool {
        mark.removeFromSuperview()
        onFocusChange?(false)
        return true
    }

    /// The sidebar's rows changed: the mark stays on its row, or goes to the one that took its place.
    func rowsDidChange() {
        guard isFocused else { return }
        let stops = stops
        if let target, stops.contains(target) {
            show(target, scrolls: false)
        } else if stops.isEmpty {
            onLeave?()
        } else {
            show(stops[min(index, stops.count - 1)])
        }
    }

    /// Everything with a mark, from top to bottom.
    private var stops: [SidebarMenuTarget] { tiles + rows + dots }
    private var tiles: [SidebarMenuTarget] { sidebar.favoritesGrid.isHidden ? [] : sidebar.favoritesGrid.tiles.map { .item($0.dragItemID) } }
    private var rows: [SidebarMenuTarget] {
        (sidebar.pinnedRows + sidebar.todayRows).filter { !$0.isHiddenOrHasHiddenAncestor }
            .compactMap { ($0 as? SidebarDraggable).map { .item($0.dragItemID) } }
    }
    private var dots: [SidebarMenuTarget] { sidebar.spaceDots.filter { !$0.isHidden }.map { .space($0.entry.id) } }

    private func show(_ target: SidebarMenuTarget, scrolls: Bool = true) {
        guard let view = sidebar.view(for: target) else { return }
        self.target = target
        index = stops.firstIndex(of: target) ?? 0
        if mark.superview !== view {
            mark.removeFromSuperview()
            view.addSubview(mark)
        }
        mark.frame = view.bounds
        mark.autoresizingMask = [.width, .height]
        if scrolls {
            view.scrollToVisible(view.bounds)
            NSAccessibility.post(element: view, notification: .focusedUIElementChanged)
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let target else { return super.keyDown(with: event) }
        let keys = sidebar.keysProvider?(target) ?? ItemRowKeys()
        let press = keys.press(keyCode: event.keyCode, modifiers: event.modifierFlags)
        if keys.handle(event) {
            // What went may have put another page in front, which takes the keyboard: the next row is next, as in a list.
            if press == .delete, !isFocused, !hasSomethingOver { focus() }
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
        case 125: return at(rows, row + 1) ?? dots.first { (sidebar.view(for: $0) as? SpaceDotButton)?.isCurrent == true } ?? dots.first
        default: return nil
        }
    }

    private func fold(_ keyCode: UInt16) {
        guard let target, let folder = sidebar.view(for: target) as? FolderRowView, folder.isExpanded == (keyCode == 123) else { return }
        sidebar.press(target)
    }
}

/// The line round what the keys act on.
private final class SidebarFocusMark: ScribbleDrawnView {
    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.sidebarFocusMark")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1.5, dy: 1.5), radius: 9, seed: AereTheme.seed(for: "sidebarFocus"),
                                                 wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.marker * 0.8)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}
