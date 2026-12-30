//
//  LinkAddress.swift
//  Aere Browser
//
//  (Basics 2) Where a link goes, in the corner of the page while the pointer is on it. Every pane that shows a page has it
//  (`TabPaneView`): tabs, a Split View, a Fold, a Paper Plane, a web app. It takes no click and steps aside when the pointer comes
//  near. docs/features/browser-basics.md
//

import AppKit
import Foundation

nonisolated enum LinkAddress {
    /// Nil: nothing a person could make use of (a script, Aere's own addresses). The website's real name stays in sight: no
    /// "bank.com@" before it, punycode as in the address bar, and when it is too long (`fits`) its end is kept.
    static func text(for url: URL, fits: (String) -> Bool = { _ in true }) -> String? {
        let scheme = url.scheme?.lowercased() ?? ""
        guard !scheme.isEmpty, !["javascript", "about"].contains(scheme), !scheme.hasPrefix("aere") else { return nil }
        let bare = URLDisplay.withoutCredentials(url)
        guard ["http", "https"].contains(scheme), let parts = URLComponents(url: bare, resolvingAgainstBaseURL: false),
              let host = parts.encodedHost, !host.isEmpty else { return cut(bare.absoluteString) }
        let start = scheme + "://", port = parts.port.map { ":\($0)" } ?? ""
        var name = URLDisplay.shortened(host: URLDisplay.asciiHost(host.lowercased())) { fits(start + $0 + port) }
        // One long name: its end is what says whose it is.
        if !fits(start + name + port) {
            if name.hasPrefix("…") { name.removeFirst() }
            while name.count > 1, !fits(start + "…" + name + port) { name.removeFirst() }
            name = "…" + name
        }
        let path = parts.percentEncodedPath == "/" ? "" : parts.percentEncodedPath
        let rest = path + (parts.percentEncodedQuery.map { "?" + $0 } ?? "") + (parts.percentEncodedFragment.map { "#" + $0 } ?? "")
        return start + name + port + readable(cut(rest))
    }

    private static func cut(_ text: String) -> String { text.count > 500 ? String(text.prefix(500)) + "…" : text }

    /// "/wiki/Z%C3%BCrich" as "/wiki/Zürich". Only letters and digits: a space, a mark that turns the direction of the text or a
    /// slash that is none stays as it was written.
    static func readable(_ text: String) -> String {
        guard text.contains("%") else { return text }
        var result = "", run = ""
        func endRun() {
            guard !run.isEmpty else { return }
            let letters = run.removingPercentEncoding
            result += letters.flatMap { $0.allSatisfy { $0.isLetter || $0.isNumber } ? $0 : nil } ?? run
            run = ""
        }
        var rest = text[...]
        while let first = rest.first {
            let code = rest.prefix(3)
            if first == "%", code.count == 3, let byte = UInt8(code.dropFirst(), radix: 16), byte >= 0x80 {
                run += code
                rest = rest.dropFirst(3)
            } else {
                endRun()
                result.append(first)
                rest = rest.dropFirst()
            }
        }
        endRun()
        return result
    }
}

/// The label, in a layer as large as the pane.
final class LinkAddressLayer: FlippedView {
    private final class Card: TransientCardView {
        override func draw(_ dirtyRect: NSRect) { drawCardFace(seed: "linkAddress") }
    }

    private let card = Card(identifier: "aere.linkAddress", label: "Link address")
    private let label = ScribbleLabels.body("", size: 11, swatch: .ink)
    /// The link under the pointer; the label follows a moment later, and goes a moment later.
    private var url: URL?
    private var change: DispatchWorkItem?
    private(set) var isShowing = false
    /// What it says (tests).
    var text: String { label.stringValue }
    var cardFrame: NSRect { card.frame }

    init() {
        super.init(frame: .zero)
        // The link says it already to VoiceOver.
        card.setAccessibilityElement(false)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        card.addSubview(label)
        addSubview(card)
        card.alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func pointer(on url: URL?) {
        if url == self.url { return isShowing ? place() : () }
        self.url = url
        change?.cancel()
        // From link to link it only changes what it says.
        if isShowing, url != nil { return update() }
        let work = DispatchWorkItem { [weak self] in self?.update() }
        change = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (url == nil ? 0.1 : 0.15), execute: work)
    }

    private func update() {
        let widest = bounds.width * 0.65 - Self.inset * 2
        let font = label.font ?? AereTheme.nsBodyFont(size: 11)
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 6 }
        guard let url, widest > 60, let text = LinkAddress.text(for: url, fits: { width($0) <= widest }) else { return show(false) }
        label.stringValue = text
        let height = label.fittingSize.height, off = AereTheme.compactShadowOffset
        card.setFrameSize(NSSize(width: min(width(text), widest) + Self.inset * 2 + off, height: height + 8 + off))
        label.frame = NSRect(x: Self.inset, y: 4, width: card.bounds.width - Self.inset * 2 - off, height: height)
        card.needsDisplay = true
        place()
        show(true)
    }

    private static let inset: CGFloat = 9

    /// Bottom left, and on the right while the pointer is there.
    private func place() {
        let size = card.frame.size, margin: CGFloat = 8
        var origin = NSPoint(x: margin, y: bounds.height - size.height - margin)
        if let window {
            let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if NSRect(origin: origin, size: size).insetBy(dx: -24, dy: -24).contains(pointer) { origin.x = max(margin, bounds.width - size.width - margin) }
        }
        card.setFrameOrigin(origin)
    }

    override func layout() {
        super.layout()
        if isShowing { place() }
    }

    private func show(_ shows: Bool) {
        guard shows != isShowing else { return }
        isShowing = shows
        if shows { card.isHidden = false }
        guard !AereTheme.reduceMotion else {
            card.alphaValue = shows ? 1 : 0
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = AereMotion.Timing.toastFade / 2
            card.animator().alphaValue = shows ? 1 : 0
        }
    }

    // MARK: The window goes to the back

    private var resigns: (any NSObjectProtocol)?

    /// Nobody says then that the pointer left the link.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resigns { NotificationCenter.default.removeObserver(resigns) }
        resigns = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointer(on: nil) }
            }
        }
    }
}
