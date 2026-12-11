//
//  PixelAlignment.swift
//  Aere Browser
//
//  (#1760) Page-card geometry in whole points. WebKit shows a back / forward swipe snapshot only when the snapshot's
//  size equals the web view's size, and it captures the snapshot from the window on whole points: a web view
//  801.66 pt wide (from a dragged sidebar width such as 280.34 pt) or even 801.5 pt (whole pixels on a 2× screen)
//  never matched, and every swipe slid in a blank page. Measured: 801.66 and 801.5 → no snapshot, 802 → snapshot.
//

import AppKit

extension NSView {
    /// `value` rounded to a whole point, the grid WebKit's swipe snapshots are taken on.
    func swipeAligned(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return value }
        return value.rounded()
    }
}
