//
//  SidebarRowRename.swift
//  Aere Browser
//
//  (Managing things) Typing a new name over a sidebar row's title. Every row that can be renamed uses this one box: a folder
//  (pinned or in Today, and one the person just made), a Sketchbook, a tab.
//  `BrowserWindowController.beginRenaming(_:)` starts it and takes the answer.
//

import AppKit

/// A row whose name can be typed over.
@MainActor
protocol InlineRenamableRow: NSView {
    /// `done` gets the typed text, or nil for Escape.
    func beginInlineRename(_ done: @escaping (String?) -> Void)
}

typealias SidebarRenamableRow = SidebarDraggable & InlineRenamableRow

@MainActor
final class SidebarRowRename: NSObject, NSTextFieldDelegate {
    static let fieldIdentifier = "aere.sidebarRenameField"
    private(set) var box: ScribbleFieldBox?
    private var covered: [NSView] = []
    private var done: ((String?) -> Void)?
    private var clickMonitor: Any?
    var isActive: Bool { box != nil }

    /// Whether the window's keyboard is in such a box.
    static func isTyping(in window: NSWindow?) -> Bool {
        guard let editor = window?.firstResponder as? NSTextView else { return false }
        return (editor.delegate as? NSTextField)?.identifier?.rawValue == fieldIdentifier
    }

    /// Puts `name` in an editable box on `row` with all of it selected, so typing replaces it; `covered` is hidden meanwhile.
    /// Return or a click anywhere else keeps what was typed, Escape keeps the old name (`done` gets nil). The row places
    /// `box` in its layout.
    func begin(on row: NSView, name: String, placeholder: String, covering covered: [NSView], _ done: @escaping (String?) -> Void) {
        guard box == nil, let window = row.window else { return }
        let box = ScribbleFieldBox(identifier: Self.fieldIdentifier, placeholder: placeholder)
        box.field.font = AereTheme.nsBodyFont(size: 13, weight: .medium)
        box.field.stringValue = name
        box.field.delegate = self
        self.box = box
        self.done = done
        self.covered = covered.filter { !$0.isHidden }
        self.covered.forEach { $0.isHidden = true }
        row.addSubview(box)
        row.needsLayout = true
        row.layoutSubtreeIfNeeded()
        window.makeFirstResponder(box.field)
        box.field.currentEditor()?.selectAll(nil)
        // A press anywhere outside the box (another row, the page, the toolbar) ends the rename keeping the text;
        // sidebar rows don't take first responder, so the field wouldn't notice on its own.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let box = self.box else { return }
                let inside = event.window === box.window
                    && box.bounds.contains(box.convert(event.locationInWindow, from: nil))
                if !inside { self.end(commit: true) }
            }
            return event
        }
    }

    /// Ends the rename (no-op when none is running): `commit` hands the typed text on, otherwise nil.
    /// `fromEndEditing`: called from the field's own end of editing (it is giving up the focus already; the box is
    /// removed a turn later, not under its own callback). `deferDone`: the answer goes out a turn later (the row is
    /// being taken out of the sidebar, in the middle of the sidebar's own rebuild).
    func end(commit: Bool, fromEndEditing: Bool = false, deferDone: Bool = false) {
        guard let box else { return }
        let text = box.field.stringValue
        self.box = nil
        let done = done
        self.done = nil
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        box.field.delegate = nil
        let row = box.superview
        if fromEndEditing {
            box.isHidden = true
            DispatchQueue.main.async { box.removeFromSuperview() }
        } else {
            if let editor = box.field.currentEditor(), box.window?.firstResponder === editor { box.window?.makeFirstResponder(nil) }
            box.removeFromSuperview()
        }
        covered.forEach { $0.isHidden = false }
        covered = []
        row?.needsLayout = true
        let answer = commit ? text : nil
        if deferDone {
            DispatchQueue.main.async { done?(answer) }
        } else {
            done?(answer)
        }
    }

    /// The row is leaving its window (a Space switch, its item deleted): what was typed so far is kept.
    func rowWillMove(to window: NSWindow?) {
        if window == nil { end(commit: true, deferDone: true) }
    }

    /// Whether a click that hit `view` is for the box (to move the caret or select), not for the row.
    func takes(_ view: NSView) -> Bool { box.map(view.isDescendant(of:)) ?? false }

    func controlTextDidEndEditing(_ obj: Notification) { end(commit: true, fromEndEditing: true) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)): end(commit: false)
        case #selector(NSResponder.insertNewline(_:)): end(commit: true)
        default: return false
        }
        return true
    }
}
