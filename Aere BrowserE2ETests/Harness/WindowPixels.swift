@testable import Aere_Browser
import AppKit
import WebKit
import XCTest

/// What a window shows, as pixels: web views' own pictures stand in for them (a plain capture leaves them blank).
/// (Moved here 2026-12-17 from the Space switch tests, for the project page slide test.)
extension AereE2ETestCase {
    /// Puts each visible web view's own picture right above it, so that what is drawn over the page stays on top. The caller
    /// takes the views away again.
    func showWebPictures(in content: NSView) async -> [NSView] {
        var webViews: [WKWebView] = []
        func walk(_ view: NSView) {
            if let web = view as? WKWebView {
                if !web.isHiddenOrHasHiddenAncestor, web.bounds.width > 1, web.bounds.height > 1 { webViews.append(web) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(content)
        var stand: [NSView] = []
        for web in webViews {
            guard let superview = web.superview, let image = await snapshotImage(of: web) else { continue }
            let imageView = NSImageView(frame: web.frame)
            imageView.image = image
            imageView.imageScaling = .scaleAxesIndependently
            superview.addSubview(imageView, positioned: .above, relativeTo: web)
            stand.append(imageView)
        }
        return stand
    }

    func composedWindow(_ window: NSWindow) async throws -> NSBitmapImageRep {
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let stand = await showWebPictures(in: content)
        defer { stand.forEach { $0.removeFromSuperview() } }
        return try XCTUnwrap(driver.captureBitmap(for: content))
    }

    /// The points of a `columns` x `rows` grid over `rect` (window content coordinates, flipped like the root) whose colour
    /// differs by more than `tolerance` in any channel between two frames.
    func changedSamples(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in rect: NSRect, of content: NSView,
                        columns: Int = 24, rows: Int = 32, tolerance: Int = 36) -> Int {
        changedPoints(a, b, in: rect, of: content, columns: columns, rows: rows, tolerance: tolerance).count
    }

    /// The changed grid points themselves (content coordinates), for saying where something changed.
    func changedPoints(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in rect: NSRect, of content: NSView,
                       columns: Int = 24, rows: Int = 32, tolerance: Int = 36) -> [NSPoint] {
        let scale = CGFloat(a.pixelsWide) / content.bounds.width
        var changed: [NSPoint] = []
        for yi in 0..<rows {
            for xi in 0..<columns {
                let x = rect.minX + rect.width * (CGFloat(xi) + 0.5) / CGFloat(columns)
                let y = rect.minY + rect.height * (CGFloat(yi) + 0.5) / CGFloat(rows)
                let py = content.isFlipped ? y : content.bounds.height - y
                guard let ca = driver.srgbColor(in: a, x: Int(x * scale), y: Int(py * scale)),
                      let cb = driver.srgbColor(in: b, x: Int(x * scale), y: Int(py * scale)) else { continue }
                let d = max(abs(ca.redComponent - cb.redComponent), abs(ca.greenComponent - cb.greenComponent),
                            abs(ca.blueComponent - cb.blueComponent))
                if d * 255 > CGFloat(tolerance) { changed.append(NSPoint(x: x, y: y)) }
            }
        }
        return changed
    }

    /// What is at each of `points` (content coordinates) in `content`: the deepest view's class and the nearest
    /// identified ancestor ("Class@id"), counted, for a metric line.
    func describeViews(at points: [NSPoint], in content: NSView) -> String {
        var counts: [String: Int] = [:]
        for point in points {
            let inSuper = content.superview.map { content.convert(point, to: $0) } ?? point
            var view = content.hitTest(inSuper)
            let leaf = view.map { String(describing: type(of: $0)) } ?? "nil"
            var id = ""
            while let current = view, id.isEmpty {
                id = current.accessibilityIdentifier()
                if id.isEmpty { id = current.identifier?.rawValue ?? "" }
                view = current.superview
            }
            counts["\(leaf)@\(id)", default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }.map { "\($0.key)x\($0.value)" }.joined(separator: ",")
    }
}
