//
//  TerminalScreen.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) One terminal of a Mac on the phone's screen. SwiftTerm draws it and turns keys into what a shell reads
//  (`vendor/SwiftTerm`); what comes and goes is the stream's (`PhoneTerminal`). As `TerminalScreenView` on the Mac: a program there can't put
//  anything on the clipboard or read it, only web pages open from it, and a paste stays a paste.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftTerm
import SwiftUI
import UIKit

/// Keys that a phone's keyboard hasn't got.
enum TerminalKey: Hashable {
    case esc, tab, up, down, left, right, enter, delete, backTab
    case letter(String)
}

final class TerminalScreen: UIView, @preconcurrency TerminalViewDelegate {
    private weak var terminal: PhoneTerminal?
    private let view: InkTerminal
    /// What SwiftTerm says now isn't the person's: it answers what a program asked.
    private var isFeeding = false
    private var saysSize = false
    private var rang = Date.distantPast
    var onLink: ((URL) -> Void)?
    /// Ctrl is held for the next key, or not any more.
    var onControl: ((Bool) -> Void)?

    init(_ terminal: PhoneTerminal) {
        self.terminal = terminal
        let font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13.5, weight: .regular), maximumPointSize: 24)
        view = InkTerminal(frame: CGRect(x: 0, y: 0, width: 320, height: 320), font: font)
        super.init(frame: .zero)
        backgroundColor = UIColor(hex: TerminalInk.paper)
        view.terminalDelegate = self
        view.nativeBackgroundColor = UIColor(hex: TerminalInk.paper)
        view.nativeForegroundColor = UIColor(hex: TerminalInk.ink)
        view.caretColor = UIColor(hex: TerminalInk.caret)
        view.selectedTextBackgroundColor = UIColor(hex: TerminalInk.picked)
        view.selectedTextForegroundColor = UIColor(hex: TerminalInk.ink)
        view.installColors(TerminalInk.colors.map { SwiftTerm.Color(red8: UInt16($0 >> 16 & 255), green8: UInt16($0 >> 8 & 255), blue8: UInt16($0 & 255)) })
        // As on the Mac: ⌥ types what it types elsewhere.
        view.optionAsMetaKey = false
        // Aere has a row of its own over the keyboard (`TerminalKeys`).
        view.inputAccessoryView = nil
        view.keyboardAppearance = .dark
        view.keyboardDismissMode = .interactive
        // (Also with less than a screen of text: else there is nothing to pull the keyboard down with.)
        view.alwaysBounceVertical = true
        view.contentInsetAdjustmentBehavior = .never
        view.accessibilityIdentifier = "terminal.screen"
        view.accessibilityLabel = "Terminal"
        view.onFocus = { [weak self] in self?.use() }
        view.onPaste = { [weak self] in self?.paste($0) }
        view.onLaidOut = { [weak self] in self?.laidOut() }
        addSubview(view)
        NotificationCenter.default.addObserver(self, selector: #selector(controlWasUsed), name: Notification.Name("SwiftTerm.TerminalView.controlModifierReset"), object: view)

        view.getTerminal().takeNoPictures()

        let reader = terminal.reader
        reader.onBytes = { [weak self] in self?.feed(ArraySlice($0)) }
        reader.onReset = { [weak self] in self?.feed(ArraySlice("\u{1B}c\u{1B}[3J".utf8)) }
        reader.onSize = { [weak self] in self?.follow($0) }
        reader.onUse = { [weak self] isInUse in if isInUse { self?.use() } }
        // (Its clock would keep the view for ever.)
        terminal.onOwnSize = { [weak self] in if let self, let fits = self.terminal?.fits { resize(fits) } }
        terminal.onDrop = { [weak self] in self?.view.updateUiClosed() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func feed(_ bytes: ArraySlice<UInt8>) {
        isFeeding = true
        view.feed(byteArray: bytes)
        isFeeding = false
    }

    // MARK: Its size

    override func layoutSubviews() {
        super.layoutSubviews()
        let place = bounds.inset(by: UIEdgeInsets(top: 4, left: 14, bottom: 2, right: 6))
        // (Before it has a place on the page there is none for a single line.)
        guard place.width > 60, place.height > 30, view.frame != place else { return }
        view.frame = place
    }

    private var size: RemoteTerminalSize { RemoteTerminalSize(view.getTerminal().cols, view.getTerminal().rows) }

    /// While the keyboard comes and the phone turns: not at every step.
    private func laidOut() {
        guard let terminal, bounds.width > 0 else { return }
        guard terminal.fits != nil else { return terminal.fit(size) }
        guard !saysSize else { return }
        saysSize = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            saysSize = false
            self.terminal?.fit(size)
        }
    }

    /// Another device uses it: lines break as they do there.
    private func follow(_ size: RemoteTerminalSize) {
        terminal?.follows(size)
        resize(size)
    }

    /// The person works here now.
    private func use() { if let terminal, terminal.use(), let fits = terminal.fits { resize(fits) } }

    private func resize(_ size: RemoteTerminalSize) {
        guard size != self.size else { return }
        view.getTerminal().resize(cols: size.columns, rows: size.rows)
        view.setNeedsDisplay()
    }

    // MARK: The person

    /// (An empty view in the keyboard's place: a hardware keyboard still types.)
    var hasMacKeys = false {
        didSet {
            guard hasMacKeys != oldValue else { return }
            view.inputView = hasMacKeys ? UIView() : nil
            if view.isFirstResponder { view.reloadInputViews() }
        }
    }

    func focus() { _ = view.becomeFirstResponder() }

    /// `more`: held on a Mac's keyboard on the page. (The row's own ctrl is SwiftTerm's.)
    func press(_ key: TerminalKey, with more: RemoteModifiers = []) {
        // As every terminal says it: 2 is ⇧, 5 is ctrl, 6 both.
        let number = 1 + (more.contains(.shift) ? 1 : 0) + (more.contains(.control) ? 4 : 0)
        func arrow(_ letter: String) { type(number > 1 ? "\u{1B}[1;\(number)\(letter)" : "\u{1B}" + (view.getTerminal().applicationCursor ? "O" : "[") + letter) }
        switch key {
        case .esc: type("\u{1B}")
        case .tab: type("\t")
        case .backTab: type("\u{1B}[Z")
        case .enter: type("\r")
        case .delete: type("\u{7F}")
        case .up: arrow("A")
        case .down: arrow("B")
        case .right: arrow("C")
        case .left: arrow("D")
        // As from the keyboard, with ctrl.
        case .letter(let letter):
            if more.contains(.control) { view.controlModifier = true }
            view.insertText(letter)
            // (Also where there is no such key with ctrl.)
            if more.contains(.control) { holdControl(false) }
        }
    }

    private func type(_ text: String) {
        view.controlModifier = false
        view.send(txt: text)
    }

    func holdControl(_ isHeld: Bool) {
        view.controlModifier = isHeld
        onControl?(isHeld)
    }

    @objc private func controlWasUsed() { onControl?(false) }

    private func paste(_ text: String) {
        use()
        view.send(data: ArraySlice(TerminalInk.paste(text, isMarked: view.getTerminal().bracketedPasteMode)))
    }

    // MARK: What SwiftTerm says

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if isFeeding { terminal?.reader.answer(Data(data)); return }
        use()
        terminal?.type(Data(data))
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) { if let url = TerminalInk.link(link) { onLink?(url) } }

    func bell(source: TerminalView) {
        guard view.isFirstResponder, Date().timeIntervalSince(rang) > 1 else { return }
        rang = Date()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // What a program asks of the app around it. Its name and folder come from its Mac; the clipboard is the person's.
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// SwiftTerm's view, with a paste of Aere's own.
private final class InkTerminal: TerminalView {
    var onFocus: (() -> Void)?
    var onPaste: ((String) -> Void)?
    /// It has a size, or another one.
    var onLaidOut: (() -> Void)?
    private var laid = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laid else { return }
        laid = bounds.size
        onLaidOut?()
    }

    override func becomeFirstResponder() -> Bool {
        let has = super.becomeFirstResponder()
        if has { onFocus?() }
        return has
    }

    override func paste(_ sender: Any?) { if let text = UIPasteboard.general.string { onPaste?(text) } }
}

extension UIColor {
    convenience init(hex: Int) { self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
}

/// It keeps what scrolled by while another terminal is in front.
struct TerminalBox: UIViewRepresentable {
    let terminal: PhoneTerminal
    let onLink: (URL) -> Void
    /// A Mac's keyboard is on the page: the phone's doesn't come.
    let hasMacKeys: Bool
    let onControl: (Bool) -> Void

    static func screen(of terminal: PhoneTerminal) -> TerminalScreen {
        if let there = terminal.screen as? TerminalScreen { return there }
        let new = TerminalScreen(terminal)
        terminal.screen = new
        return new
    }

    func makeUIView(context: Context) -> TerminalHolder { TerminalHolder() }

    func updateUIView(_ holder: TerminalHolder, context: Context) {
        let screen = Self.screen(of: terminal)
        screen.onLink = onLink
        screen.onControl = onControl
        screen.hasMacKeys = hasMacKeys
        holder.show(screen)
    }
}

final class TerminalHolder: UIView {
    private weak var shown: UIView?

    func show(_ screen: UIView) {
        guard shown !== screen || screen.superview !== self else { return }
        shown?.removeFromSuperview()
        shown = screen
        addSubview(screen)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shown?.frame = bounds
    }
}
