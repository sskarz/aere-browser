//
//  TerminalScreenView.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) One terminal on screen. SwiftTerm draws it and turns keys into what a shell reads (`vendor/SwiftTerm`);
//  what comes and goes is the stream's (`RemoteTerminalReader`), whether the shell runs here or on another Mac. It takes the terminal up again
//  by itself after the line was gone.
//
//  Several devices may look at one: it has the size of the one that is used, and this one takes it when it gets the keyboard.
//
//    `aere.terminal.screen`
//

import AereAgentKit
import AppKit
import SwiftTerm

final class TerminalScreenView: FlippedDrawnView, TerminalViewDelegate {
    let id: UUID
    private let source: any TerminalSource
    private let chat: UUID?, project: UUID?
    let reader = RemoteTerminalReader()
    private let screen: InkTerminalView
    /// It is there on its Mac: from now on it is taken up, never made anew.
    private var isKnown: Bool
    /// Its size is another device's.
    private var isForeign = false
    /// What SwiftTerm says now isn't the person's: it answers what a program asked, or was given a size.
    private var isFeeding = false, isFollowing = false
    private var said: RemoteTerminalSize?
    private var saysSize = false, looksAgain = false
    /// One that was there already began long ago.
    private let began: Date

    /// Its shell ended. `atOnce`: before anybody can have wanted that, so there is something to read.
    var onExit: ((_ atOnce: Bool) -> Void)?
    /// It isn't there any more.
    var onGone: (() -> Void)?
    /// It couldn't be opened: there are too many.
    var onRefused: ((RemoteBytesProblem) -> Void)?
    var onLink: ((URL) -> Void)?

    static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    private static let inset = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 4)

    init(_ id: UUID, source: any TerminalSource, chat: UUID?, project: UUID? = nil, isKnown: Bool, frame: NSRect) {
        self.id = id
        self.source = source
        self.chat = chat
        self.project = project
        self.isKnown = isKnown
        began = isKnown ? .distantPast : Date()
        screen = InkTerminalView(frame: Self.inner(NSRect(origin: .zero, size: frame.size)), font: Self.font)
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.terminal.screen", label: "Terminal")
        screen.terminalDelegate = self
        screen.nativeBackgroundColor = Self.color(TerminalInk.paper)
        screen.nativeForegroundColor = Self.color(TerminalInk.ink)
        screen.caretColor = Self.color(TerminalInk.caret)
        screen.selectedTextBackgroundColor = Self.color(TerminalInk.picked)
        screen.selectedTextForegroundColor = Self.color(TerminalInk.ink)
        screen.installColors(TerminalInk.colors.map { SwiftTerm.Color(red8: UInt16($0 >> 16 & 255), green8: UInt16($0 >> 8 & 255), blue8: UInt16($0 & 255)) })
        // As in Terminal: ⌥ types what it types elsewhere (a @ or a { on many keyboards).
        screen.optionAsMetaKey = false
        screen.onFocus = { [weak self] in self?.use() }
        screen.onPaste = { [weak self] text in self?.paste(text) }
        addSubview(screen)
        screen.getTerminal().takeNoPictures()
        reader.onBytes = { [weak self] data in
            guard let self else { return }
            isFeeding = true
            screen.feed(byteArray: ArraySlice(data))
            isFeeding = false
        }
        reader.onReset = { [weak self] in
            guard let self else { return }
            isFeeding = true
            screen.feed(text: "\u{1B}c\u{1B}[3J")
            isFeeding = false
        }
        reader.onSize = { [weak self] size in self?.follow(size) }
        reader.onUse = { [weak self] isInUse in if isInUse { self?.use() } }
        reader.onExit = { [weak self] _ in
            guard let self else { return }
            onExit?(Date().timeIntervalSince(began) < 3)
        }
        reader.onLost = { [weak self] problem in self?.lost(problem) }
        takeUp()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { reader.leave() }

    static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private static func inner(_ bounds: NSRect) -> NSRect {
        NSRect(x: inset.left, y: inset.top, width: max(80, bounds.width - inset.left - inset.right), height: max(40, bounds.height - inset.top - inset.bottom))
    }

    // MARK: The stream

    private var size: RemoteTerminalSize { RemoteTerminalSize(screen.getTerminal().cols, screen.getTerminal().rows).bounded }

    /// The line is there (again).
    func takeUp() {
        guard !isClosing, !reader.isOn, !reader.hasExited, source.obstacle == nil else { return }
        // (Who opens it uses it, so its lines break as they do here.)
        if isForeign { takeOwnSize() }
        guard let end = source.open(RemoteTerminalOpening(terminal: id, chat: chat, project: project, isKnown: isKnown, size: size, have: reader.have)) else { return }
        said = size
        reader.take(up: end)
    }

    /// It was listed by its Mac.
    func isListed() { isKnown = true }

    private func lost(_ problem: RemoteBytesProblem?) {
        switch problem {
        case .nothingThere: onGone?()
        case .refused? where !isKnown, .tooMany? where !isKnown: onRefused?(problem ?? .refused)
        default:
            // What stands in the way says so on the page. Without anything it was only this stream.
            guard !looksAgain else { return }
            looksAgain = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated {
                    self?.looksAgain = false
                    self?.takeUp()
                }
            }
        }
    }

    /// Ends what runs in it.
    func close() {
        isClosing = true
        reader.close()
    }
    private var isClosing = false

    // MARK: Its size

    /// Another device uses it: lines break as they do there.
    private func follow(_ size: RemoteTerminalSize) {
        guard size != self.size else { return }
        isForeign = true
        isFollowing = true
        screen.getTerminal().resize(cols: size.columns, rows: size.rows)
        isFollowing = false
        screen.needsDisplay = true
    }

    /// The person works here now.
    private func use() {
        guard isForeign || !reader.isInUse else { return }
        takeOwnSize()
        said = size
        reader.resize(size)
    }

    private func takeOwnSize() {
        isForeign = false
        // (It looks at how much fits, and says so when that is something else.)
        isFollowing = true
        screen.setFrameSize(screen.frame.size)
        isFollowing = false
    }

    override func layout() {
        super.layout()
        let place = Self.inner(bounds)
        if screen.frame != place { screen.frame = place }
    }

    /// While a window is being resized: not at every step.
    private func saySize() {
        guard !saysSize else { return }
        saysSize = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saysSize = false
                guard self.size != self.said, !self.isForeign else { return }
                self.said = self.size
                self.reader.resize(self.size)
            }
        }
    }

    // MARK: The person

    var hasKeyboard: Bool { window?.firstResponder === screen }
    func focus() { window?.makeFirstResponder(screen) }

    private func paste(_ text: String) {
        use()
        screen.send(data: ArraySlice(TerminalInk.paste(text, isMarked: screen.getTerminal().bracketedPasteMode)))
    }

    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
        if isFeeding { return reader.answer(Data(data)) }
        use()
        reader.type(Data(data))
    }

    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
        guard !isFollowing else { return }
        isForeign = false
        saySize()
    }

    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {
        if let url = TerminalInk.link(link) { onLink?(url) }
    }

    // What a program asks of the app around it. Its name and folder come from its Mac; the clipboard is the person's.
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {}
    func clipboardRead(source: SwiftTerm.TerminalView) -> Data? { nil }
    func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
    func bell(source: SwiftTerm.TerminalView) { if hasKeyboard { NSSound.beep() } }

    override func draw(_ dirtyRect: NSRect) {
        Self.color(TerminalInk.paper).setFill()
        bounds.fill()
    }
}

/// SwiftTerm's view, with a paste of Aere's own.
final class InkTerminalView: SwiftTerm.TerminalView {
    var onFocus: (() -> Void)?
    var onPaste: ((String) -> Void)?

    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            super.hasFocus = newValue
            if newValue { onFocus?() }
        }
    }

    override func paste(_ sender: Any) {
        if let text = NSPasteboard.general.string(forType: .string) { onPaste?(text) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        return menu
    }
}
