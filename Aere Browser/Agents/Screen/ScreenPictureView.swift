//
//  ScreenPictureView.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Another Mac's screen as `ScreenPanel` shows it, and, where that Mac allows it, this Mac's pointer and keyboard
//  on it. A press on the picture gives it the keyboard too, with every shortcut (`BrowserWindow` asks `takes` first), and a press beside it takes
//  it back. Only ⌃⌘F stays here, so that full screen has a way out.
//
//  Closer, the picture moves along with the pointer: at an edge of the page is that edge of the screen.
//

import AereAgentKit
import AppKit

final class ScreenPictureView: NSView {
    let canvas = RemoteScreenCanvas()
    /// What the person does on it.
    var onHand: ((RemoteHand) -> Void)?
    /// The pointer and keys here are that Mac's.
    var isInUse = false {
        didSet {
            guard isInUse != oldValue else { return }
            if !isInUse {
                letGo()
                if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            }
            window?.invalidateCursorRects(for: self)
        }
    }
    private var modifiers: RemoteModifiers = [], keys: Set<Int> = [], buttons: [RemoteButton] = [], last = RemotePoint(0, 0)
    private var observer: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(canvas.layer)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.layer.frame = bounds
        CATransaction.commit()
    }

    // MARK: The pointer

    /// Where it is on that display. As far across what is seen as across all of it.
    private func place(_ event: NSEvent) -> RemotePoint {
        guard let scroll = enclosingScrollView, scroll.bounds.width > 0, scroll.bounds.height > 0 else { return last }
        let point = scroll.convert(event.locationInWindow, from: nil), y = scroll.isFlipped ? point.y : scroll.bounds.height - point.y
        last = RemotePoint(min(max(point.x / scroll.bounds.width, 0), 1), min(max(y / scroll.bounds.height, 0), 1))
        let seen = scroll.documentVisibleRect.size
        if seen.width < bounds.width - 0.5 || seen.height < bounds.height - 0.5 {
            scroll.contentView.scroll(to: NSPoint(x: last.x * (bounds.width - seen.width), y: last.y * (bounds.height - seen.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        return last
    }

    /// False: it isn't in use, and the event is this Mac's.
    private func moves(_ event: NSEvent) -> Bool {
        guard isInUse else { return false }
        onHand?(.move(place(event)))
        return true
    }

    private func press(_ button: RemoteButton, _ isDown: Bool, _ event: NSEvent) -> Bool {
        guard isInUse || buttons.contains(button) else { return false }
        if isDown {
            window?.makeFirstResponder(self)
            buttons.append(button)
        } else { buttons.removeAll { $0 == button } }
        follow(event)
        onHand?(.button(button, isDown: isDown, count: event.clickCount, at: place(event)))
        return true
    }

    override func mouseMoved(with event: NSEvent) { if !moves(event) { super.mouseMoved(with: event) } }
    override func mouseDragged(with event: NSEvent) { if !moves(event) { super.mouseDragged(with: event) } }
    override func rightMouseDragged(with event: NSEvent) { if !moves(event) { super.rightMouseDragged(with: event) } }
    override func otherMouseDragged(with event: NSEvent) { if !moves(event) { super.otherMouseDragged(with: event) } }
    override func mouseDown(with event: NSEvent) { if !press(.left, true, event) { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) { if !press(.left, false, event) { super.mouseUp(with: event) } }
    override func rightMouseDown(with event: NSEvent) { if !press(.right, true, event) { super.rightMouseDown(with: event) } }
    override func rightMouseUp(with event: NSEvent) { if !press(.right, false, event) { super.rightMouseUp(with: event) } }
    override func otherMouseDown(with event: NSEvent) { if event.buttonNumber != 2 || !press(.middle, true, event) { super.otherMouseDown(with: event) } }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber != 2 || !press(.middle, false, event) { super.otherMouseUp(with: event) } }

    private var rest = CGSize.zero
    override func scrollWheel(with event: NSEvent) {
        guard isInUse else { return super.scrollWheel(with: event) }
        // (A wheel counts lines, a trackpad points.)
        let times: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
        rest.width += event.scrollingDeltaX * times
        rest.height += event.scrollingDeltaY * times
        let (x, y) = (rest.width.rounded(.towardZero), rest.height.rounded(.towardZero))
        guard x != 0 || y != 0 else { return }
        rest = CGSize(width: rest.width - x, height: rest.height - y)
        onHand?(.scroll(x: x, y: y))
    }

    /// A dot: the pointer that counts is in the picture, with that Mac's own shape.
    private static let dot: NSCursor = {
        let image = NSImage(size: NSSize(width: 7, height: 7), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(ovalIn: rect).fill()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 3.5, y: 3.5))
    }()
    override func resetCursorRects() { if isInUse { addCursorRect(visibleRect, cursor: Self.dot) } }

    // MARK: The keyboard

    override var acceptsFirstResponder: Bool { isInUse }
    override func becomeFirstResponder() -> Bool {
        hasKeyboard = true
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        letGo()
        hasKeyboard = false
        return super.resignFirstResponder()
    }
    private(set) var hasKeyboard = false { didSet { if hasKeyboard != oldValue { onKeyboard?() } } }
    var onKeyboard: (() -> Void)?

    func isPressed(_ event: NSEvent) -> Bool {
        guard let scroll = enclosingScrollView, !scroll.isHiddenOrHasHiddenAncestor else { return false }
        return scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = window.map { NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: $0, queue: .main) { [weak self] _ in
            // (⌘⇥: this Mac hears of ⌘ being let go in another app only.)
            MainActor.assumeIsolated { self?.letGo() }
        } }
    }

    /// The keyboard is that Mac's: true, and the event is done with. Asked before any shortcut of Aere's own.
    func takes(_ event: NSEvent) -> Bool {
        guard isInUse, window?.firstResponder === self else { return false }
        switch event.type {
        case .flagsChanged: follow(event)
        case .keyDown:
            let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard event.keyCode != 3 || held != [.command, .control] else { return false }
            follow(event)
            if held == .command, !event.isARepeat, clipboard(event.charactersIgnoringModifiers) { return true }
            let key = Int(event.keyCode)
            onHand?(.key(key, isDown: true))
            // macOS doesn't say when a key is let go while ⌘ is held.
            if held.contains(.command) { onHand?(.key(key, isDown: false)) } else { keys.insert(key) }
        case .keyUp:
            let key = Int(event.keyCode)
            if keys.remove(key) != nil { onHand?(.key(key, isDown: false)) }
        default: return false
        }
        return true
    }

    /// Of this Mac's clipboard, what that one's has too, or needn't have. Nil: it was copied before the person came here.
    private var board: Int?

    /// ⌘C and ⌘V work over both clipboards: what is copied there is here too, and what was copied here last is pasted there.
    private func clipboard(_ letter: String?) -> Bool {
        let mine = NSPasteboard.general
        switch letter {
        case "c":
            // What comes of it, a picture too, is newer than what is here.
            board = mine.changeCount
            onHand?(.copy)
            return true
        case "x":
            board = mine.changeCount
            return false
        case "v":
            guard mine.changeCount != board, let text = mine.string(forType: .string), let parts = RemoteClip.parts(text) else { return false }
            // (A password is only written: it doesn't stay on that Mac's clipboard.)
            if ScreenHands.isSecret(mine) {
                onHand?(.modifiers([]))
                RemoteHand.texts(text).forEach { onHand?($0) }
                onHand?(.modifiers(modifiers))
                return true
            }
            for (index, part) in parts.enumerated() { onHand?(.paste(part, isLast: index == parts.count - 1, yields: board == nil)) }
            board = mine.changeCount
            return true
        default: return false
        }
    }

    func copied(_ text: String?) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        board = NSPasteboard.general.changeCount
    }

    private func follow(_ event: NSEvent) {
        var now: RemoteModifiers = []
        for (flag, one) in [(NSEvent.ModifierFlags.shift, RemoteModifiers.shift), (.control, .control), (.option, .option), (.command, .command), (.capsLock, .capsLock)] where event.modifierFlags.contains(flag) { now.insert(one) }
        guard now != modifiers else { return }
        modifiers = now
        onHand?(.modifiers(now))
    }

    /// Nothing stays held down there.
    private func letGo() {
        keys.forEach { onHand?(.key($0, isDown: false)) }
        buttons.forEach { onHand?(.button($0, isDown: false, count: 1, at: last)) }
        if !modifiers.isEmpty { onHand?(.modifiers([])) }
        (keys, buttons, modifiers) = ([], [], [])
    }
}
