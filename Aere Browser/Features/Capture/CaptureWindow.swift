//
//  CaptureWindow.swift
//  Aere Browser
//
//  (Capture snapping, whole window) The region picker covers the whole window, not only the page: outside the page
//  it outlines the window's own parts (the sidebar, a tab, the toolbar, a button, …), ↑ from any part reaches the
//  page as shown and then the whole window, and a drag may reach past the page.
//
//  A part of the window is any view under the pointer, and each view around it, that is one of:
//  - a web view (a page as shown: "page"),
//  - a control (a button, a field),
//  - a view Aere names (`aere.*` identifiers: the sidebar, a tab row, the toolbar, a Split View pane, …),
//  - the root view (the whole window: "window"),
//  that is visible, at least `CaptureSnapRules.minimumSide` points on a side, and not the same box as the part inside
//  it. The capture picker's own layer is never hit.
//
//  Pictures of the window are drawn by AppKit (`cacheDisplay`), at the window's backing scale. AppKit can't draw
//  WebKit's pages (they are painted in another process), so each visible web view's own snapshot
//  (`takeSnapshot`) stands in front of it while the window is drawn and is taken away at once (lesson #63, as in the
//  E2E harness's composed snapshots). No Screen Recording permission is needed: it is all Aere's own window.
//

import AppKit
import WebKit

/// A part of the browser window the picker can snap to: its visible rectangle in the root view (top-left origin).
struct CaptureWindowPart: Equatable {
    var rect: NSRect
    var label: String
}

@MainActor
enum CaptureWindowParts {
    /// The longest a page may take to give its snapshot for a window capture (a page held in a JavaScript dialog never
    /// paints): it is then drawn as AppKit has it.
    static let snapshotTimeout: TimeInterval = 1.5

    /// The parts of the window at `point` (root view coordinates), innermost first, ending with the whole window.
    /// The view under the point is the one a click would reach (the window's own hit testing, with `picker` letting
    /// it through).
    static func parts(at point: NSPoint, in root: NSView, skipping picker: CaptureOverlayView?) -> [CaptureWindowPart] {
        guard root.bounds.contains(point) else { return [] }
        picker?.passesHitTests = true
        let hit = root.hitTest(root.superview.map { root.convert(point, to: $0) } ?? point)
        picker?.passesHitTests = false
        var parts: [CaptureWindowPart] = []
        var view = hit
        // Inside a web view: the web view (its own views are WebKit's).
        if let inner = view, let web = webView(around: inner, below: root) { view = web }
        while let current = view, current !== root {
            if let label = label(of: current) {
                let rect = shown(current, in: root).intersection(root.bounds)
                let side = CGFloat(CaptureSnapRules.minimumSide)
                if rect.width >= side, rect.height >= side, !rect.isNull,
                   !parts.contains(where: { sameBox($0.rect, rect) }) {
                    parts.append(CaptureWindowPart(rect: rect, label: label))
                }
            }
            view = current.superview
        }
        // The window's named regions around the point (the sidebar, the toolbar) count even where their empty space
        // lets clicks through to what is behind; parts stay innermost (smallest) first.
        for region in root.subviews where !region.isHidden && region.alphaValue > 0.01 && region !== picker {
            guard let label = label(of: region), region is NSControl || isRegion(region),
                  region.frame.contains(point) else { continue }
            let rect = shown(region, in: root).intersection(root.bounds)
            let side = CGFloat(CaptureSnapRules.minimumSide)
            guard !rect.isNull, rect.width >= side, rect.height >= side,
                  !parts.contains(where: { sameBox($0.rect, rect) }) else { continue }
            parts.append(CaptureWindowPart(rect: rect, label: label))
        }
        parts.sort { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
        // At most `maximumLevels`, always ending with the whole window.
        let window = CaptureWindowPart(rect: root.bounds, label: "window")
        parts.removeAll { sameBox($0.rect, window.rect) }
        if parts.count >= CaptureSnapRules.maximumLevels { parts = Array(parts.prefix(CaptureSnapRules.maximumLevels - 1)) }
        parts.append(window)
        return parts
    }

    /// What can be seen of `view`, in `root`: its visible rect cut to its own bounds (a view that doesn't clip its
    /// drawing reports a visible rect reaching past them).
    private static func shown(_ view: NSView, in root: NSView) -> NSRect {
        view.convert(view.bounds.intersection(view.visibleRect), to: root).intersection(root.bounds)
    }

    /// A named view that is a region of the window, not a helper drawn over it (shadows, drop zones, handles).
    private static func isRegion(_ view: NSView) -> Bool {
        guard let identifier = view.identifier?.rawValue else { return false }
        return !["Shadow", "Drop", "Indicator", "Handle", "Notice", "Tag", "Offer"].contains { identifier.contains($0) }
    }

    private static func webView(around view: NSView, below root: NSView) -> WKWebView? {
        var current: NSView? = view
        while let candidate = current, candidate !== root {
            if let web = candidate as? WKWebView { return web }
            current = candidate.superview
        }
        return nil
    }

    /// What a view is, as a part ("page", "button", "sidebar", …), or nil when it isn't one.
    static func label(of view: NSView) -> String? {
        if view is WKWebView { return "page" }
        if let identifier = view.identifier?.rawValue, identifier.hasPrefix("aere.") {
            // "aere.tabRow.<id>" → "tabRow".
            let name = identifier.dropFirst("aere.".count).split(separator: ".").first.map(String.init) ?? ""
            if !name.isEmpty { return name }
        }
        if let control = view as? NSControl {
            if let field = control as? NSTextField, !field.isEditable, !field.isSelectable { return nil }
            return view is NSButton ? "button" : "control"
        }
        return nil
    }

    static func sameBox(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    /// `rect` of the window (root view coordinates) as it is on screen, pages included, at the window's backing scale.
    static func render(_ rect: CGRect, of root: NSView) async throws -> RenderedCapture {
        root.layoutSubtreeIfNeeded()
        let area = rect.standardized.intersection(root.bounds).integral
        guard !area.isNull, area.width >= CaptureImage.minimumRegion, area.height >= CaptureImage.minimumRegion else {
            throw CaptureError.tooSmall
        }
        // Every page shown in the area, with its own picture (AppKit can't draw it).
        var webViews: [WKWebView] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else { return }
            if let web = view as? WKWebView {
                let onScreen = shown(web, in: root)
                if web.bounds.width > 1, web.bounds.height > 1, onScreen.intersects(area) { webViews.append(web) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        var pictures: [(web: WKWebView, image: NSImage)] = []
        for web in webViews {
            if let image = await snapshot(of: web) { pictures.append((web, image)) }
        }
        root.layoutSubtreeIfNeeded()
        // Each picture stands in front of its page only while AppKit draws the window (same pixels: nothing moves).
        var stands: [NSImageView] = []
        for (web, image) in pictures {
            guard let superview = web.superview, web.window === root.window, !web.isHiddenOrHasHiddenAncestor else { continue }
            let stand = NSImageView(frame: web.frame)
            stand.image = image
            stand.imageScaling = .scaleAxesIndependently
            stand.autoresizingMask = []
            superview.addSubview(stand, positioned: .above, relativeTo: web)
            stands.append(stand)
        }
        defer { stands.forEach { $0.removeFromSuperview() } }
        guard let rep = root.bitmapImageRepForCachingDisplay(in: area) else {
            throw CaptureError.failed("The window couldn't be drawn.")
        }
        root.cacheDisplay(in: area, to: rep)
        stands.forEach { $0.removeFromSuperview() }
        stands.removeAll()
        guard let image = rep.cgImage else { throw CaptureError.failed("The window couldn't be drawn.") }
        let box = WindowPicture(image: image)
        guard let rendered = await Task.detached(priority: .userInitiated, operation: { CaptureImage.encode(box.image) }).value else {
            throw CaptureError.failed("The picture couldn't be saved as a PNG.")
        }
        return rendered
    }

    /// The web view's whole picture, or nil after `snapshotTimeout`.
    private static func snapshot(of web: WKWebView) async -> NSImage? {
        await withCheckedContinuation { continuation in
            let once = SnapshotAnswer(continuation)
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = true
            web.takeSnapshot(with: configuration) { image, _ in once.resume(image) }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(snapshotTimeout * 1_000_000_000))
                once.resume(nil)
            }
        }
    }
}

/// Resumes a snapshot's continuation once: with the picture or, after the timeout, with nothing.
@MainActor
private final class SnapshotAnswer {
    private var continuation: CheckedContinuation<NSImage?, Never>?
    init(_ continuation: CheckedContinuation<NSImage?, Never>) { self.continuation = continuation }
    func resume(_ image: NSImage?) {
        continuation?.resume(returning: image)
        continuation = nil
    }
}

private nonisolated struct WindowPicture: @unchecked Sendable {
    let image: CGImage
}
