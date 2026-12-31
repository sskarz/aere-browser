//
//  PhoneTopBarLayout.swift
//  AerePhoneKit
//
//  Pure vertical placement math for the top bar row across regular iPhones, Duo opened vertical (corner clock/Wi-Fi), and Duo vertical strip.
//

import CoreGraphics

public enum PhoneTopBarLayout {
    public static let barHeight: CGFloat = 52
    public static let pillHeight: CGFloat = 46
    /// Minimum distance from the raw top edge of the screen to the top of the 52 pt bar row when aligned beside a Duo clock corner.
    /// Keeps the 46 pt pill (plus its 2.2 pt ink stroke) at least 11 pt from the bezel edge instead of clipping at y <= 0.
    public static let minCornerTopPadding: CGFloat = 8
    /// Breathing room below the top safe-area inset on regular iPhones and Duo vertical-strip postures.
    public static let standardTopPadding: CGFloat = 6

    public struct Placement: Equatable, Sendable {
        /// Distance to pull the bar upward above `safeTop` (0 when moving downward or staying at `safeTop`).
        public let up: CGFloat
        /// Distance to push the bar downward below `safeTop` (0 when pulled upward or flush with `safeTop`).
        public let topPadding: CGFloat

        public init(up: CGFloat, topPadding: CGFloat) {
            self.up = up
            self.topPadding = topPadding
        }

        /// Resulting top edge of the 52 pt bar in screen coordinates.
        public func barTop(safeTop: CGFloat) -> CGFloat {
            safeTop - up + topPadding
        }

        /// Resulting vertical center of the 52 pt bar (and its centered 46 pt pills) in screen coordinates.
        public func barCenterY(safeTop: CGFloat) -> CGFloat {
            barTop(safeTop: safeTop) + PhoneTopBarLayout.barHeight / 2
        }
    }

    public static func placement(
        safeTop: CGFloat,
        rowHeight: CGFloat?,
        rowCenterY: CGFloat? = nil,
        hasStrip: Bool,
        isBelow: Bool
    ) -> Placement {
        if hasStrip {
            return Placement(up: 0, topPadding: standardTopPadding)
        }
        if isBelow {
            return Placement(up: 0, topPadding: 0)
        }
        guard let rowHeight, rowHeight > 0 else {
            return Placement(up: 0, topPadding: standardTopPadding)
        }
        let targetCenterY = rowCenterY ?? (rowHeight / 2)
        let targetTop = max(minCornerTopPadding, targetCenterY - barHeight / 2)
        let delta = targetTop - safeTop
        if delta < 0 {
            return Placement(up: -delta, topPadding: 0)
        }
        return Placement(up: 0, topPadding: delta)
    }
}
