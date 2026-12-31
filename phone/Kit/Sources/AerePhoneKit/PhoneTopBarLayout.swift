//
//  PhoneTopBarLayout.swift
//  AerePhoneKit
//
//  Pure vertical and horizontal placement math for the top bar row across:
//  - iPhone Duo Opened Portrait (corner status cluster inside top-right safe area)
//  - iPhone Duo Opened Landscape & Cover Portrait (side strip, regular height)
//  - iPhone Duo Cover Landscape (side strip, compact height)
//  - Standard iPhone Portrait (Dynamic Island) & Landscape (compact height)
//

import CoreGraphics

public enum PhoneTopBarLayout {
    public static let barHeight: CGFloat = 52
    public static let pillHeight: CGFloat = 46
    /// Minimum distance from the raw top edge of the screen to the top of the 52 pt bar row when aligned beside a Duo clock corner.
    /// Keeps the 46 pt pill (plus its 2.2 pt ink stroke) at least 11 pt from the bezel edge instead of clipping at y <= 0.
    public static let minCornerTopPadding: CGFloat = 8
    /// Optical distance from the bottom of a top-edge-flush Duo status corner safe-area region to the center of the status cluster
    /// (`2:11` + 40 pt ring with ~15 pt bottom clearance -> 15 + 20 = 35 pt, matching `midY = 48 pt` inside an 83 pt safe area).
    public static let cornerStatusBottomOffset: CGFloat = 35
    /// Threshold below which a corner occlusion region is considered flush with the top bezel edge (rather than tightly bounding the glyphs).
    public static let cornerFlushTopThreshold: CGFloat = 4
    /// Breathing room above the 52 pt bar row below a non-zero top safe-area inset (keeps the 46 pt pill 6 pt below a 59 pt Dynamic Island inset).
    public static let standardTopPadding: CGFloat = 3
    /// Top padding above the 52 pt bar row in compact landscape when `safeTop == 0` without a side strip (keeps the 46 pt pill 12 pt from bezel).
    public static let compactLandscapeTopPadding: CGFloat = 9
    /// Top padding above the 52 pt bar row beside a Duo side strip in regular height (aligns 46 pt pill to `y = 14..60`, `midY = 37 pt`).
    public static let stripTopPadding: CGFloat = 11
    /// Top padding above the 52 pt bar row beside a Duo side strip in compact height (aligns 46 pt pill to `y = 10..56`, `midY = 33 pt`).
    public static let stripCompactTopPadding: CGFloat = 7
    /// Minimum reserved height below `safeTop` when `!isOver`, preventing negative padding from collapsing `AtTop` to 0 pt.
    /// On Duo Open Portrait (`safeTop = 83`), yields `83 + 11 = 94 pt` initial content start so scrolled lines clear the pills cleanly.
    public static let minReservedHeight: CGFloat = 11
    /// Breathing room below the 52 pt bar row (9 pt below the centered 46 pt pill) when not pulled upward into the safe area.
    public static let contentBottomGap: CGFloat = 6
    /// Extra height of the soft paper-tone fade scrim extending past the reserved top-bar inset.
    public static let scrimTail: CGFloat = 10
    /// Minimum edge margin beside the top-bar row.
    public static let edgePadding: CGFloat = 14
    /// Minimum center width left between leading and trailing pills before the title drops onto its own row below (`isFull`).
    public static let minTitleRoom: CGFloat = 170

    public struct Placement: Equatable, Sendable {
        /// Distance to pull the bar upward above `safeTop` (0 when moving downward or staying at `safeTop`).
        public let up: CGFloat
        /// Distance to push the bar downward below `safeTop` (0 when pulled upward or flush with `safeTop`).
        public let topPadding: CGFloat
        /// Non-collapsing layout height reserved below `safeTop + topPadding` for the bar row when `!isOver`.
        public let reservedHeight: CGFloat

        public init(up: CGFloat, topPadding: CGFloat, reservedHeight: CGFloat? = nil) {
            self.up = up
            self.topPadding = topPadding
            self.reservedHeight = max(
                PhoneTopBarLayout.minReservedHeight,
                reservedHeight ?? (PhoneTopBarLayout.barHeight + PhoneTopBarLayout.contentBottomGap)
            )
        }

        /// Resulting top edge of the 52 pt bar in screen coordinates.
        public func barTop(safeTop: CGFloat) -> CGFloat {
            safeTop - up + topPadding
        }

        /// Resulting vertical center of the 52 pt bar (and its centered 46 pt pills) in screen coordinates.
        public func barCenterY(safeTop: CGFloat) -> CGFloat {
            barTop(safeTop: safeTop) + PhoneTopBarLayout.barHeight / 2
        }

        /// Resulting top edge of a centered 46 pt pill in screen coordinates.
        public func pillTop(safeTop: CGFloat) -> CGFloat {
            barTop(safeTop: safeTop) + (PhoneTopBarLayout.barHeight - PhoneTopBarLayout.pillHeight) / 2
        }

        /// Total height reserved below `safeTop` when `!isOver`. Never collapses to 0.
        public var totalReservedHeight: CGFloat {
            topPadding + reservedHeight
        }

        /// Bottom edge of the soft fade scrim in screen coordinates.
        public func scrimBottomY(safeTop: CGFloat, isOver: Bool = false) -> CGFloat {
            let base = isOver ? safeTop + topPadding + PhoneTopBarLayout.barHeight : safeTop + totalReservedHeight
            return base + PhoneTopBarLayout.scrimTail
        }
    }

    public struct HorizontalClearance: Equatable, Sendable {
        public let leading: CGFloat
        public let trailing: CGFloat
        /// True when the space between leading and trailing pills is too tight for the title pill.
        public let isFull: Bool

        public init(leading: CGFloat, trailing: CGFloat, isFull: Bool) {
            self.leading = leading
            self.trailing = trailing
            self.isFull = isFull
        }
    }

    public static func placement(
        safeTop: CGFloat,
        rowHeight: CGFloat?,
        rowMinY: CGFloat? = nil,
        rowCenterY: CGFloat? = nil,
        hasStrip: Bool,
        isBelow: Bool,
        isCompactHeight: Bool = false
    ) -> Placement {
        let safeTop = max(0, safeTop)
        let fullReserved = barHeight + contentBottomGap
        if hasStrip {
            let pad = isCompactHeight ? stripCompactTopPadding : stripTopPadding
            return Placement(up: 0, topPadding: pad, reservedHeight: fullReserved)
        }
        if isBelow {
            return Placement(up: 0, topPadding: 0, reservedHeight: fullReserved)
        }
        guard let rowHeight, rowHeight > 0 else {
            let pad: CGFloat
            if safeTop > 0 {
                pad = standardTopPadding
            } else {
                pad = isCompactHeight ? compactLandscapeTopPadding : stripTopPadding
            }
            return Placement(up: 0, topPadding: pad, reservedHeight: fullReserved)
        }
        let targetCenterY: CGFloat
        if let rowMinY, rowMinY >= cornerFlushTopThreshold {
            // The system reported the tight glyph cluster frame itself rather than a top-edge-flush corner safe area.
            targetCenterY = rowCenterY ?? ((rowMinY + rowHeight) / 2)
        } else {
            // Flush top-corner safe area (e.g. Duo Open Portrait `0..83 pt`): status glyphs sit near the lower portion of the corner.
            let rawCenter = rowCenterY ?? (rowHeight / 2)
            let opticalCenter = rowHeight - cornerStatusBottomOffset
            targetCenterY = max(rawCenter, opticalCenter)
        }
        let targetTop = max(minCornerTopPadding, targetCenterY - barHeight / 2)
        let delta = targetTop - safeTop
        let up = delta < 0 ? -delta : 0
        let topPadding = delta > 0 ? delta : 0
        let barBottom = targetTop + barHeight
        let rawReserved = barBottom + contentBottomGap - (safeTop + topPadding)
        return Placement(up: up, topPadding: topPadding, reservedHeight: max(minReservedHeight, rawReserved))
    }

    /// Computes horizontal insets and `isFull` overflow flag so top-bar pills and titles clear both action pills and Duo corner status clusters.
    public static func horizontalClearance(
        paneWidth: CGFloat,
        hasStrip: Bool,
        cornerWidth: CGFloat,
        isCornerLeading: Bool,
        hasSidebar: Bool,
        leadingPillCount: Int,
        trailingActionCount: Int,
        isPanel: Bool,
        hasPanel: Bool
    ) -> HorizontalClearance {
        let hasRow = !hasStrip
        let clock = hasRow ? max(0, cornerWidth) : 0
        let after = (!isCornerLeading ? clock : 0) + (hasRow && trailingActionCount > 0 ? CGFloat(trailingActionCount) * 44 + 2 + edgePadding : 0)
        let trailing = after > 0 ? after + 9 : 0
        let leading: CGFloat
        if isPanel {
            leading = 0
        } else {
            let before = (isCornerLeading && !hasSidebar ? clock : 0) + (leadingPillCount > 0 ? CGFloat(leadingPillCount) * (pillHeight + 9) + 5 : 0)
            leading = before > 0 ? before + 9 : 0
        }
        let effectiveTrailing = (isPanel || !hasPanel) ? trailing : 0
        let isFull = !hasStrip && clock > 0 && paneWidth - max(edgePadding, leading) - max(edgePadding, effectiveTrailing) < minTitleRoom
        return HorizontalClearance(leading: leading, trailing: effectiveTrailing, isFull: isFull)
    }
}
