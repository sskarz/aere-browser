//
//  TerminalDrawer.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) The terminals of a chat or project, under its chat: they come up from the page's bottom edge and go
//  back there, and the line at their top is dragged for more or less of them. Each chat and project remembers whether its own are open for
//  as long as the window is there; what runs in them goes on either way.
//
//    `aere.terminal.drawer`, `aere.terminal.grip`
//

import AereAgentKit
import AppKit
import Foundation

final class TerminalDrawer: FlippedDrawnView {
    static let heightKey = "aere.terminal.height"
    static let least: CGFloat = 140
    static let line: CGFloat = 1

    /// The page it is on: a project, or a chat outside projects. Nil: there is none it could be on.
    private(set) var page: TerminalPanel.Page?
    private var openPages: Set<TerminalPanel.Page> = []
    private(set) var panel: TerminalPanel?
    private let grip = TerminalGripView(frame: .zero)
    private let rise = InkTween(0)
    private var wanted: CGFloat
    /// What it was when the grip was taken hold of.
    private var held: CGFloat = 0
    /// The room there was at the last layout.
    private var room: CGFloat = 0

    /// The page lays itself out again.
    var onHeight: (() -> Void)?
    /// It was opened or put away.
    var onOpen: (() -> Void)?
    /// The keyboard goes back to the chat.
    var onLeave: (() -> Void)?
    var onLink: ((URL) -> Void)?
    var onNotice: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        let kept = AereSettings.shared.defaults.double(forKey: Self.heightKey)
        wanted = kept > 0 ? CGFloat(kept) : 300
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.terminal.drawer")
        clipsToBounds = true
        isHidden = true
        grip.onHold = { [weak self] in if let self { self.held = self.full } }
        grip.onDrag = { [weak self] up in
            guard let self else { return }
            self.wanted = min(max(Self.least, self.held + up), max(Self.least, self.room * 0.75))
            AereSettings.shared.defaults.set(Double(self.wanted), forKey: Self.heightKey)
            self.onHeight?()
        }
        rise.onStep = { [weak self] in
            guard let self else { return }
            if self.rise.value <= 0.001, !self.isOpen { self.putAway() }
            self.onHeight?()
        }
        addSubview(grip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isOpen: Bool { page.map(openPages.contains) ?? false }
    var hasKeyboard: Bool { isOpen && panel?.hasKeyboard == true }

    /// How much of `room` it takes now, on its way too.
    func height(in room: CGFloat) -> CGFloat {
        self.room = room
        return isHidden ? 0 : (full * max(0, rise.value)).rounded()
    }
    private var full: CGFloat { min(wanted, max(Self.least, (room * 0.75).rounded())) }

    /// Another page, or the same one with other chats in it. `scope` and `source` are asked only while it is open there.
    func show(_ new: TerminalPanel.Page?, scope: () -> TerminalPanel.Scope, source: () -> any TerminalSource) {
        let isOther = new != page
        page = new
        guard isOpen else {
            guard isOther else { return }
            rise.go(to: 0, in: self)
            rise.finish()
            putAway()
            onHeight?()
            return
        }
        if isOther || panel == nil {
            makePanel(source(), scope())
            isHidden = false
            rise.go(to: 1, in: self)
            rise.finish()
            onHeight?()
        } else if let panel { panel.show(panel.source, scope: scope()) }
    }

    private func makePanel(_ source: any TerminalSource, _ scope: TerminalPanel.Scope) {
        if let panel { return panel.show(source, scope: scope) }
        let panel = TerminalPanel(source, scope: scope)
        panel.onClose = { [weak self] in self?.close() }
        panel.onEmpty = { [weak self] in self?.close() }
        panel.onNotUnlocked = { [weak self] in self?.close() }
        panel.onLink = { [weak self] url in self?.onLink?(url) }
        panel.onNotice = { [weak self] text in self?.onNotice?(text) }
        addSubview(panel, positioned: .below, relativeTo: grip)
        self.panel = panel
    }

    /// The button: opens it with a terminal in it, or puts it away.
    func toggle(scope: TerminalPanel.Scope, source: () -> any TerminalSource) {
        guard let page else { return }
        guard !isOpen else { return close() }
        openPages.insert(page)
        makePanel(source(), scope)
        isHidden = false
        superview?.layoutSubtreeIfNeeded()
        placePanel()
        panel?.comeUp()
        rise.go(to: 1, in: self)
        onHeight?()
        onOpen?()
    }

    func close() {
        guard let page, isOpen else { return }
        // (Or nobody has it: the terminal it was in just ended.)
        let hadKeyboard = panel?.hasKeyboard == true || window.map { $0.firstResponder === $0 } == true
        openPages.remove(page)
        rise.go(to: 0, in: self)
        if hadKeyboard { onLeave?() }
        onHeight?()
        onOpen?()
    }

    /// The page it was on is gone for good, or the whole window.
    func forget() {
        openPages = []
        page = nil
        rise.go(to: 0, in: self)
        rise.finish()
        putAway()
    }

    private func putAway() {
        isHidden = true
        panel?.leave()
    }

    private func placePanel() {
        panel?.frame = NSRect(x: 0, y: Self.line, width: bounds.width, height: max(0, full - Self.line))
    }

    override func layout() {
        super.layout()
        // At its full height from the start: a shell isn't told of every step on the way up.
        placePanel()
        grip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 7)
    }

    override func draw(_ dirtyRect: NSRect) {
        TerminalScreenView.color(TerminalInk.paper).setFill()
        bounds.fill()
        AereTheme.Swatch.rule.nsColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Self.line).fill()
    }
}

/// The line over the terminals, wide enough to get hold of.
private final class TerminalGripView: FlippedView {
    var onHold: (() -> Void)?
    /// How far up it was drawn since.
    var onDrag: ((CGFloat) -> Void)?
    private var from: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.terminal.grip", label: "Terminal height")
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func mouseDown(with event: NSEvent) {
        from = event.locationInWindow.y
        onHold?()
    }
    // (A window counts from its bottom.)
    override func mouseDragged(with event: NSEvent) { onDrag?(event.locationInWindow.y - from) }
}
