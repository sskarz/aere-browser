//
//  PinnedHome.swift
//  Aere Browser
//
//  (M13a) Arc's pinned-tab "home": a pinned tab keeps the URL it was pinned with (`SidebarItem.url`). Once it has
//  navigated away, its row shows a hand-drawn "/" after the icon; clicking the icon (or "Back to Pinned URL" in
//  the row's menu or the Command Bar) loads the home URL again in the same tab.
//
//  What counts as "navigated away" (docs/features/m13a-sidebar-and-layout.md):
//    • URLs are compared as scheme + host (lower-cased) + port (80/443 dropped) + path + query. The fragment, the
//      user and password, an empty path vs "/", and one trailing "/" don't count.
//    • A page reached by server redirects from the home URL is still home: the current back/forward entry's
//      `initialURL` (what was requested) is compared too, so a pinned "https://mail.example" that lands on
//      "https://mail.example/u/0/inbox" shows no "/".
//    • Only http, https and file pages are compared. about:blank (before or between pages) never shows the marker;
//      any other page (data:, blob:) is away, but can't become the home (M13a QA, #198).
//

import AppKit
import Foundation
import SwiftUI

nonisolated enum PinnedHome {
    /// The comparable form of `url`, or nil when it isn't an http/https/file URL.
    static func normalized(_ url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        let host = (components.encodedHost ?? "").lowercased()
        var port = components.port
        if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) { port = nil }
        var path = components.percentEncodedPath
        if path.isEmpty { path = "/" }
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let query = components.percentEncodedQuery.flatMap { $0.isEmpty ? nil : "?" + $0 } ?? ""
        return "\(scheme)://\(host)\(port.map { ":\($0)" } ?? "")\(path)\(query)"
    }

    /// True when a tab whose home is `home` shows `current` (first requested as `initial`) and that isn't home.
    static func isAway(current: URL?, initial: URL?, home: URL?) -> Bool {
        guard let home, let homeKey = normalized(home), let current else { return false }
        guard let currentKey = normalized(current) else {
            // (M13a QA, #198) A page that isn't a web page (data:, blob:) is somewhere else too; only about: (a tab
            // before its first page, or between pages) isn't.
            guard let scheme = current.scheme?.lowercased(), !scheme.isEmpty else { return false }
            return scheme != "about"
        }
        if currentKey == homeKey { return false }
        if let initial, normalized(initial) == homeKey { return false }
        return true
    }
}

/// The "/" after a pinned row's icon: covers the icon and the slash, so clicking the icon goes back to the
/// pinned URL (Arc's behaviour). Hidden while the tab is at home. `aere.tabHomeButton.<id>`.
final class PinnedHomeButton: ScribbleDrawnButton {
    private var isHovering = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?
    /// Where the row draws its icon (this view's coordinates); the slash goes right after it.
    var iconRect = NSRect(x: 4, y: 7, width: 18, height: 18) { didSet { needsDisplay = true } }

    init(tabID: UUID) {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        let id = "aere.tabHomeButton.\(tabID.uuidString)"
        ScribbleLabels.identify(self, id, label: "Back to Pinned URL")
        setAccessibilityValue("away")
        toolTip = "Back to Pinned URL"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }

    /// The pointer is over the view, whether or not it lights up (it doesn't under a capture picker's veil).
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    /// Lights up while the pointer is over it, except while a capture picker is up in its window.
    func refreshHoverForCapture() { isHovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "home")
        if isHovering || isHighlighted {
            // A faint ring around the icon: "this goes somewhere".
            ctx.addPath(ScribblePen.loop(in: iconRect.insetBy(dx: -3, dy: -3), seed: seed, extraTurn: 0.08, tilt: 0,
                                         drift: 0.02, wobble: 0.04).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1)
            ctx.strokePath()
        }
        // The slash: one hand-drawn stroke leaning right, in secondary ink (not the accent).
        let top = CGPoint(x: iconRect.maxX + 9, y: iconRect.minY + 1)
        let bottom = CGPoint(x: iconRect.maxX + 4, y: iconRect.maxY - 1)
        let points = ScribblePen.linePoints(from: top, to: bottom, seed: seed, wobble: 0.35, step: 4)
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}
