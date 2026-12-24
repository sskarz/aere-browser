//
//  PhoneReading.swift
//  AereBrowserKit
//
//  (iPhone browser) The page has the whole screen. Its bar gives way while the person reads down, and is back when they turn around.
//

import Foundation

public nonisolated struct PhoneReading: Equatable, Sendable {
    /// Only the site's name is left of the bar.
    public private(set) var isReading = false
    private var last = 0.0
    /// Where the finger turned around the last time.
    private var turn = 0.0

    /// This far in one direction means it. Less is a finger that rests.
    private static let way = 24.0
    /// A page that is hardly longer than the screen has nothing to gain.
    private static let shortest = 160.0

    public init() {}

    /// `offset`: from the page's top. `end`: how far it can go. `isTouched`: a finger moved it, or it still rolls from one. A page that scrolls
    /// by itself doesn't move the bar.
    public mutating func moved(to offset: Double, end: Double, isTouched: Bool) {
        guard end >= Self.shortest, offset > 8 else { return show(at: offset) }
        // Past the end it springs back, which isn't turning around.
        let offset = min(offset, end)
        guard isTouched else { (last, turn) = (offset, offset); return }
        if (offset - last) * (last - turn) < 0 { turn = last }
        last = offset
        if offset - turn > Self.way { isReading = true } else if turn - offset > Self.way { isReading = false }
    }

    /// The bar is back: another page, or the person pressed the name.
    public mutating func show() { show(at: last) }

    private mutating func show(at offset: Double) { (isReading, last, turn) = (false, offset, offset) }
}
