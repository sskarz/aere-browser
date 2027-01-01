//
//  PhoneTopBarLayout.swift
//  AerePhoneKit
//
//  Pure vertical, horizontal, scrim, and occlusion-region geometry for the top bar row across:
//  - iPhone Duo Opened Portrait (flush or tight corner status cluster inside top safe area)
//  - iPhone Duo Opened Landscape & Cover Portrait (side strip; aligned to measured camera center when available, else a15 fallback)
//  - iPhone Duo Cover Landscape (side strip, compact height)
//  - Standard iPhone Portrait (Dynamic Island) & Landscape (compact height)
//

#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public enum PhoneTopBarLayout {
    public static let barHeight: CGFloat = 52
    public static let pillHeight: CGFloat = 46
    /// Minimum distance from the raw top edge of the screen to the top of the 52 pt bar row when aligned beside a Duo clock corner.
    /// Keeps the 46 pt pill (plus its 2.2 pt ink stroke) at least 11 pt from the bezel edge instead of clipping at y <= 0.
    public static let minCornerTopPadding: CGFloat = 8
    /// Minimum distance from the raw top edge when aligned to a measured side-strip camera hole (keeps the 46 pt pill >= 7 pt from bezel).
    public static let minStripTopPadding: CGFloat = 4
    /// Optical distance from the bottom edge (`maxY`) of a top-edge-flush Duo status corner safe-area region to the center of the status cluster
    /// (`2:11` + 40 pt ring with ~15 pt bottom clearance -> 15 + 20 = 35 pt, matching `midY = 48 pt` inside an 83 pt safe area).
    public static let cornerStatusBottomOffset: CGFloat = 35
    /// Threshold below which a corner occlusion region is considered flush with the top bezel edge (rather than tightly bounding the glyphs).
    public static let cornerFlushTopThreshold: CGFloat = 4
    /// Maximum bezel gap allowed when classifying a non-flush top-corner status glyph cluster (`minY >= 4`).
    public static let cornerTightEdgeThreshold: CGFloat = 36
    /// Maximum bottom Y for a non-flush top-corner status glyph cluster.
    public static let cornerTightMaxY: CGFloat = 120
    /// Minimum width distinguishing a corner status cluster (`2:11` + ring) from an isolated side camera cutout (~34×34 pt).
    public static let cornerStatusMinWidth: CGFloat = 60
    /// Maximum dimension for an isolated side camera cutout.
    public static let sideCameraMaxSide: CGFloat = 60
    /// Maximum bottom Y for an isolated side camera cutout.
    public static let sideCameraMaxY: CGFloat = 100
    /// Maximum distance from a horizontal bezel edge for an isolated side camera cutout.
    public static let sideCameraEdgeReach: CGFloat = 100
    /// Maximum gap between glyph frames that belong to one tight status cluster (clock + Wi-Fi/battery ring).
    /// Keeps an isolated camera cutout beside the status row (closed iPhone Duo) as its own cluster.
    public static let cornerTightClusterGap: CGFloat = 24
    /// Breathing room above the 52 pt bar row below a non-zero top safe-area inset (keeps the 46 pt pill 6 pt below a 59 pt Dynamic Island inset).
    public static let standardTopPadding: CGFloat = 3
    /// Top padding above the 52 pt bar row in compact landscape when `safeTop == 0` without a side strip (keeps the 46 pt pill 12 pt from bezel).
    public static let compactLandscapeTopPadding: CGFloat = 9
    /// Explicit a15 fallback top padding beside a Duo side strip in regular height when no camera cutout is reported (`midY = 37 pt`).
    public static let stripTopPadding: CGFloat = 11
    /// Explicit a15 fallback top padding beside a Duo side strip in compact height when no camera cutout is reported (`midY = 33 pt`).
    public static let stripCompactTopPadding: CGFloat = 7
    /// Minimum reserved height below `safeTop` when `!isOver`, preventing negative padding from collapsing `AtTop` to 0 pt.
    /// On Duo Open Portrait (`safeTop = 83`), yields `83 + 11 = 94 pt` initial content start so scrolled lines clear the pills cleanly.
    public static let minReservedHeight: CGFloat = 11
    /// Breathing room below the 52 pt bar row (9 pt below the centered 46 pt pill) when not pulled upward into the safe area.
    public static let contentBottomGap: CGFloat = 6
    /// Extra height of the soft paper-tone fade scrim extending past the reserved top-bar inset / controls.
    public static let scrimTail: CGFloat = 10
    /// Minimum edge margin beside the top-bar row.
    public static let edgePadding: CGFloat = 14
    /// Minimum center width left between leading and trailing pills before the title drops onto its own row below (`isFull`).
    public static let minTitleRoom: CGFloat = 170

    /// Parsed occlusion region in screen coordinates. `maxY` is explicitly distinct from `height` when `minY > 0` (including fractional origins).
    public struct CornerRegion: Equatable, Sendable {
        public let minY: CGFloat
        public let maxY: CGFloat
        public let width: CGFloat
        public let isLeading: Bool

        public init(minY: CGFloat, maxY: CGFloat, width: CGFloat, isLeading: Bool) {
            self.minY = minY
            self.maxY = maxY
            self.width = width
            self.isLeading = isLeading
        }

        public var height: CGFloat { max(0, maxY - minY) }
        public var centerY: CGFloat { (minY + maxY) / 2 }
    }

    /// Exact rendered geometry and stop positions for the top-bar paper-tone fade scrim.
    /// Anchored to raw screen `y = 0` via `topOffset` so it does not rely on `ignoresSafeArea` expanding upward from an inset,
    /// and keeps opacity `>= 0.90` strictly through the visible controls (and any extra subtitle row) before fading out.
    public struct ScrimGeometry: Equatable, Sendable {
        /// Total rendered height of the scrim from raw screen `y = 0` through the end of the fade tail.
        public let height: CGFloat
        /// Normalized gradient stop (0...1) where opacity stays at 0.90 right past the visible controls / subtitle before fading to 0.
        public let fadeStartStop: CGFloat
        /// Vertical offset from the enclosing inset's top (`y = safeTop`) to align the scrim top edge with raw screen `y = 0`.
        public let topOffset: CGFloat

        public init(height: CGFloat, fadeStartStop: CGFloat, topOffset: CGFloat) {
            self.height = height
            self.fadeStartStop = fadeStartStop
            self.topOffset = topOffset
        }

        /// Screen Y coordinate where the 0.90 opacity stop lands (strictly at or below the controls).
        public var fadeStartY: CGFloat { height * fadeStartStop }
    }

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

        /// Resulting bottom edge of the 52 pt bar in screen coordinates.
        public func barBottom(safeTop: CGFloat) -> CGFloat {
            barTop(safeTop: safeTop) + PhoneTopBarLayout.barHeight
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
        public func scrimBottomY(safeTop: CGFloat, isOver: Bool = false, extraContentBelow: CGFloat = 0) -> CGFloat {
            let safeTop = max(0, safeTop)
            return scrimGeometry(safeTop: safeTop, isOver: isOver, extraContentBelow: extraContentBelow).height
        }

        /// Computes exact scrim frame height, top offset, and point-anchored fade stop from the visible bar geometry.
        public func scrimGeometry(safeTop: CGFloat, isOver: Bool = false, extraContentBelow: CGFloat = 0) -> ScrimGeometry {
            let safeTop = max(0, safeTop)
            let controlsBottom = barBottom(safeTop: safeTop)
            let extra = max(0, extraContentBelow)
            let baseBottom = isOver ? controlsBottom : safeTop + totalReservedHeight
            let fadeStartY = extra > 0 ? max(controlsBottom, baseBottom + extra) : controlsBottom
            let totalHeight = max(controlsBottom, baseBottom + extra) + PhoneTopBarLayout.scrimTail
            let stop = totalHeight > 0 ? min(1, max(0, fadeStartY / totalHeight)) : 1
            return ScrimGeometry(height: totalHeight, fadeStartStop: stop, topOffset: -safeTop)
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

    /// Mirrors `phone/Shared/Panes.swift`'s `clockCorner` sourcing contract:
    /// 1. Prefers top-edge-flush corner safe areas (`minY < 4`, including fractional origins).
    /// 2. Falls back to tight top-corner status glyph clusters (`minY >= 4 && maxY < 120`, clustered within `cornerTightClusterGap`,
    ///    edge-anchored within 36 pt, cluster width >= 60 pt) so isolated side camera cutouts (~34×34 pt) are never treated as status
    ///    corners, and a closed iPhone Duo camera beside the status row is not swallowed into a fake corner.
    /// Rejects the centered Dynamic Island and full-width rotation-stale bars.
    private struct CornerMatch {
        let region: CornerRegion
        let isTight: Bool
    }

    private static func clusterGap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = max(0, max(a.minX, b.minX) - min(a.maxX, b.maxX))
        let dy = max(0, max(a.minY, b.minY) - min(a.maxY, b.maxY))
        return max(dx, dy)
    }

    private static func tightClusters(of frames: [CGRect]) -> [[CGRect]] {
        var clusters: [[CGRect]] = []
        for frame in frames {
            var touching: [Int] = []
            for (index, cluster) in clusters.enumerated() where cluster.contains(where: { clusterGap($0, frame) <= cornerTightClusterGap }) {
                touching.append(index)
            }
            if touching.isEmpty {
                clusters.append([frame])
                continue
            }
            var merged = [frame]
            for index in touching.reversed() {
                merged.append(contentsOf: clusters.remove(at: index))
            }
            clusters.append(merged)
        }
        return clusters
    }

    private static func cornerMatch(from occlusionFrames: [CGRect], in screenSize: CGSize) -> CornerMatch? {
        let frames = validFrames(from: occlusionFrames)
        let flush = frames.filter { $0.minY < cornerFlushTopThreshold }
        if let first = flush.first {
            let all = flush.reduce(first) { unionRect($0, $1) }
            let isLeading = all.minX < cornerFlushTopThreshold
            if isLeading || all.maxX > screenSize.width - cornerFlushTopThreshold,
               max(all.width, all.height) < min(screenSize.width, screenSize.height) / 2 {
                return CornerMatch(
                    region: CornerRegion(
                        minY: all.minY,
                        maxY: all.maxY,
                        width: isLeading ? all.maxX : screenSize.width - all.minX,
                        isLeading: isLeading
                    ),
                    isTight: false
                )
            }
        }
        let upper = frames.filter { $0.minY >= cornerFlushTopThreshold && $0.maxY < cornerTightMaxY }
        let half = screenSize.width / 2
        for isLeading in [true, false] {
            let side = upper.filter { isLeading ? $0.midX < half : $0.midX >= half }
            let clusters = tightClusters(of: side)
                .map { $0.reduce($0[0]) { unionRect($0, $1) } }
                .sorted { isLeading ? $0.minX < $1.minX : $0.maxX > $1.maxX }
            for all in clusters {
                let nearEdge = isLeading ? all.minX < cornerTightEdgeThreshold : all.maxX > screenSize.width - cornerTightEdgeThreshold
                guard nearEdge,
                      all.width >= cornerStatusMinWidth,
                      max(all.width, all.height) < min(screenSize.width, screenSize.height) / 2 else {
                    continue
                }
                return CornerMatch(
                    region: CornerRegion(
                        minY: all.minY,
                        maxY: all.maxY,
                        width: isLeading ? all.maxX : screenSize.width - all.minX,
                        isLeading: isLeading
                    ),
                    isTight: true
                )
            }
        }
        return nil
    }

    public static func cornerRegion(from occlusionFrames: [CGRect], in screenSize: CGSize) -> CornerRegion? {
        cornerMatch(from: occlusionFrames, in: screenSize)?.region
    }

    /// Mirrors `phone/Shared/Panes.swift`'s `duoCamera` sourcing contract:
    /// an isolated compact side-edge camera cutout (`minY >= 4`, `maxY < 100`, `< 60×60 pt`, within 100 pt of left/right bezel),
    /// excluding a rect that belongs to a *tight* status glyph cluster (a Wi-Fi ring without a flush corner). A flush corner keeps its
    /// camera cutout: a closed iPhone Duo has both the status row and the camera in the same corner.
    public static func sideCamera(from occlusionFrames: [CGRect], in screenSize: CGSize) -> CornerRegion? {
        let frames = validFrames(from: occlusionFrames)
        var statusRect: CGRect?
        if let status = cornerMatch(from: frames, in: screenSize), status.isTight {
            statusRect = CGRect(
                x: status.region.isLeading ? 0 : screenSize.width - status.region.width,
                y: status.region.minY,
                width: status.region.width,
                height: status.region.height
            )
        }
        guard let hole = frames.first(where: { rect in
            rect.minY >= cornerFlushTopThreshold
                && rect.maxY < sideCameraMaxY
                && rect.width < sideCameraMaxSide
                && rect.height < sideCameraMaxSide
                && (rect.maxX < sideCameraEdgeReach || rect.minX > screenSize.width - sideCameraEdgeReach)
                && statusRect.map { rectsIntersect($0, rect) } != true
        }) else {
            return nil
        }
        let isLeading = hole.midX < screenSize.width / 2
        return CornerRegion(
            minY: hole.minY,
            maxY: hole.maxY,
            width: isLeading ? hole.maxX : screenSize.width - hole.minX,
            isLeading: isLeading
        )
    }

    private static func isNullRect(_ r: CGRect) -> Bool {
        // CoreGraphics defines CGRect.null with +infinity origin sentinel (not -infinity, used by CGRect.infinite).
        r.origin.x == .infinity || r.origin.y == .infinity
    }

    private static func isInfiniteRect(_ r: CGRect) -> Bool {
        r == CGRect.infinite
    }

    private static func standardizedRect(_ r: CGRect) -> CGRect {
        guard !isNullRect(r), !isInfiniteRect(r) else { return r }
        let x = r.size.width < 0 ? r.origin.x + r.size.width : r.origin.x
        let y = r.size.height < 0 ? r.origin.y + r.size.height : r.origin.y
        return CGRect(x: x, y: y, width: abs(r.size.width), height: abs(r.size.height))
    }

    private static func validFrames(from occlusionFrames: [CGRect]) -> [CGRect] {
        occlusionFrames.compactMap { frame in
            guard !isNullRect(frame),
                  frame.origin.x.isFinite, frame.origin.y.isFinite,
                  frame.size.width.isFinite, frame.size.height.isFinite else { return nil }
            let rect = standardizedRect(frame)
            guard rect.size.width > 0, rect.size.height > 0,
                  rect.maxX.isFinite, rect.maxY.isFinite else { return nil }
            return rect
        }
    }

    private static func unionRect(_ a: CGRect, _ b: CGRect) -> CGRect {
        #if canImport(CoreGraphics)
        a.union(b)
        #else
        if isNullRect(a) { return standardizedRect(b) }
        if isNullRect(b) { return standardizedRect(a) }
        if isInfiniteRect(a) || isInfiniteRect(b) {
            return CGRect.infinite
        }
        let sa = standardizedRect(a), sb = standardizedRect(b)
        let minX = min(sa.origin.x, sb.origin.x)
        let minY = min(sa.origin.y, sb.origin.y)
        let maxX = max(sa.origin.x + sa.size.width, sb.origin.x + sb.size.width)
        let maxY = max(sa.origin.y + sa.size.height, sb.origin.y + sb.size.height)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        #endif
    }

    private static func rectsIntersect(_ a: CGRect, _ b: CGRect) -> Bool {
        #if canImport(CoreGraphics)
        a.intersects(b)
        #else
        if isNullRect(a) || isNullRect(b) { return false }
        let aInf = isInfiniteRect(a), bInf = isInfiniteRect(b)
        let sa = standardizedRect(a), sb = standardizedRect(b)
        let aEmpty = !aInf && (sa.size.width <= 0 || sa.size.height <= 0)
        let bEmpty = !bInf && (sb.size.width <= 0 || sb.size.height <= 0)
        if aEmpty || bEmpty { return false }
        if aInf || bInf { return true }
        return sa.origin.x < sb.origin.x + sb.size.width
            && sb.origin.x < sa.origin.x + sa.size.width
            && sa.origin.y < sb.origin.y + sb.size.height
            && sb.origin.y < sa.origin.y + sa.size.height
        #endif
    }

    /// Computes vertical placement for the 52 pt top bar row.
    /// - When `hasStrip == true`, locks to the measured `stripCenterY` (from `duoCamera`) when available, otherwise falls back to the
    ///   explicit `a15` posture constants (`stripTopPadding` / `stripCompactTopPadding`). Strip postures take precedence over `isBelow`
    ///   because there is no top-corner status cluster to drop below.
    /// - `rowMaxY` is the bottom edge (`maxY`) of the corner occlusion region in screen coordinates — never its height when `rowMinY > 0`.
    public static func placement(
        safeTop: CGFloat,
        rowMaxY: CGFloat?,
        rowMinY: CGFloat? = nil,
        rowCenterY: CGFloat? = nil,
        hasStrip: Bool,
        stripCenterY: CGFloat? = nil,
        isBelow: Bool,
        isCompactHeight: Bool = false
    ) -> Placement {
        let safeTop = max(0, safeTop)
        let fullReserved = barHeight + contentBottomGap
        if hasStrip {
            if let stripCenterY {
                let targetTop = max(minStripTopPadding, stripCenterY - barHeight / 2)
                let delta = targetTop - safeTop
                let up = delta < 0 ? -delta : 0
                let topPadding = delta > 0 ? delta : 0
                let barBottom = targetTop + barHeight
                let rawReserved = barBottom + contentBottomGap - (safeTop + topPadding)
                return Placement(up: up, topPadding: topPadding, reservedHeight: max(minReservedHeight, rawReserved))
            }
            let pad = isCompactHeight ? stripCompactTopPadding : stripTopPadding
            return Placement(up: 0, topPadding: pad, reservedHeight: fullReserved)
        }
        if isBelow {
            return Placement(up: 0, topPadding: 0, reservedHeight: fullReserved)
        }
        guard let rowMaxY, rowMaxY > 0 else {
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
            // Tight status glyph frame (e.g. `y = 28..68`): center directly on the measured bounds.
            targetCenterY = rowCenterY ?? ((rowMinY + rowMaxY) / 2)
        } else {
            // Flush top-corner safe area (e.g. `0..83` or fractional `1.5..83`): status glyphs sit near the lower portion of the corner.
            let rawCenter = rowCenterY ?? (((rowMinY ?? 0) + rowMaxY) / 2)
            let opticalCenter = rowMaxY - cornerStatusBottomOffset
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
