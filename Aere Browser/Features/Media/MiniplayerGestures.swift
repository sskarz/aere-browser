//
//  MiniplayerGestures.swift
//  Aere Browser
//
//  Pure physics and geometry helpers for the floating MiniplayerPanel: 50 ms velocity buffer,
//  multi-monitor throw projection and corner snapping, elastic screen-edge rubber-banding, and
//  aspect-ratio-locked resize math with outer-corner pinning or cursor-anchor preservation.
//

import CoreGraphics
import Foundation

nonisolated enum MiniplayerCorner: String, CaseIterable, Equatable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

/// Sliding-window velocity estimator over recent pan samples.
nonisolated struct VelocityBuffer: Equatable, Sendable {
    struct Sample: Equatable, Sendable {
        let timestamp: TimeInterval
        let dx: CGFloat
        let dy: CGFloat
    }

    static let defaultWindow: TimeInterval = 0.050
    static let minimumDuration: TimeInterval = 0.008

    let window: TimeInterval
    private(set) var samples: [Sample] = []

    init(window: TimeInterval = defaultWindow) {
        self.window = max(Self.minimumDuration, window.isFinite ? window : Self.defaultWindow)
    }

    mutating func append(dx: CGFloat, dy: CGFloat, at timestamp: TimeInterval) {
        guard timestamp.isFinite, dx.isFinite, dy.isFinite else { return }
        if let last = samples.last, timestamp < last.timestamp {
            samples.removeAll()
        }
        samples.append(Sample(timestamp: timestamp, dx: dx, dy: dy))
        prune(olderThan: timestamp - window)
    }

    mutating func clear() {
        samples.removeAll()
    }

    /// Computes `(vx, vy)` in points per second over samples within `window` of `endTimestamp`.
    func velocity(at endTimestamp: TimeInterval? = nil) -> CGVector {
        guard let last = samples.last else { return .zero }
        let reference = endTimestamp ?? last.timestamp
        guard reference.isFinite else { return .zero }
        let cutoff = reference - window
        let active = samples.filter { $0.timestamp >= cutoff }
        guard let first = active.first, let activeLast = active.last else { return .zero }
        guard reference - activeLast.timestamp <= window else { return .zero }

        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for sample in active {
            sumX += sample.dx
            sumY += sample.dy
        }
        let dt = max(Self.minimumDuration, reference - first.timestamp)
        let vx = sumX / CGFloat(dt)
        let vy = sumY / CGFloat(dt)
        guard vx.isFinite, vy.isFinite else { return .zero }
        return CGVector(dx: vx, dy: vy)
    }

    private mutating func prune(olderThan cutoff: TimeInterval) {
        samples.removeAll { $0.timestamp < cutoff }
    }
}

/// Multi-monitor corner snapping and screen-edge rubber-banding in AppKit (`+Y`-up) screen space.
nonisolated enum MiniplayerSnapper {
    struct SnapTarget: Equatable, Sendable {
        let corner: MiniplayerCorner
        let screenIndex: Int
        let frame: CGRect
    }

    static let defaultPadding: CGFloat = 20
    static let projectionTime: CGFloat = 0.18
    static let defaultResistance: CGFloat = 0.55

    static func isValidScreenRect(_ rect: CGRect) -> Bool {
        !rect.isNull
            && !rect.isEmpty
            && rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width > 0
            && rect.size.height > 0
    }

    private static func sanitizedPadding(_ padding: CGFloat) -> CGFloat {
        (padding.isFinite && padding >= 0) ? padding : defaultPadding
    }

    static func cornerFrame(
        corner: MiniplayerCorner,
        panelSize: CGSize,
        in visibleFrame: CGRect,
        padding: CGFloat = defaultPadding
    ) -> CGRect {
        let safePadding = sanitizedPadding(padding)
        let safeWidth = (panelSize.width.isFinite && panelSize.width > 0) ? panelSize.width : 240
        let safeHeight = (panelSize.height.isFinite && panelSize.height > 0) ? panelSize.height : 135
        let safeSize = CGSize(width: safeWidth, height: safeHeight)
        let origin: CGPoint
        switch corner {
        case .topLeft:
            origin = CGPoint(x: visibleFrame.minX + safePadding, y: visibleFrame.maxY - safePadding - safeSize.height)
        case .topRight:
            origin = CGPoint(
                x: visibleFrame.maxX - safePadding - safeSize.width,
                y: visibleFrame.maxY - safePadding - safeSize.height
            )
        case .bottomLeft:
            origin = CGPoint(x: visibleFrame.minX + safePadding, y: visibleFrame.minY + safePadding)
        case .bottomRight:
            origin = CGPoint(
                x: visibleFrame.maxX - safePadding - safeSize.width,
                y: visibleFrame.minY + safePadding
            )
        }
        return CGRect(origin: origin, size: safeSize)
    }

    static func snapTarget(
        panelSize: CGSize,
        currentCenter: CGPoint,
        velocity: CGVector,
        screens: [CGRect],
        padding: CGFloat = defaultPadding
    ) -> SnapTarget? {
        guard !screens.isEmpty,
              panelSize.width.isFinite, panelSize.height.isFinite,
              panelSize.width > 0, panelSize.height > 0,
              currentCenter.x.isFinite, currentCenter.y.isFinite
        else { return nil }

        let safePadding = sanitizedPadding(padding)
        let vx = velocity.dx.isFinite ? velocity.dx : 0
        let vy = velocity.dy.isFinite ? velocity.dy : 0
        let targetCenter = CGPoint(
            x: currentCenter.x + vx * projectionTime,
            y: currentCenter.y + vy * projectionTime
        )

        var best: SnapTarget?
        var bestDistance = CGFloat.greatestFiniteMagnitude

        for (index, visibleFrame) in screens.enumerated() where isValidScreenRect(visibleFrame) {
            for corner in MiniplayerCorner.allCases {
                let candidate = cornerFrame(corner: corner, panelSize: panelSize, in: visibleFrame, padding: safePadding)
                let dist = hypot(candidate.midX - targetCenter.x, candidate.midY - targetCenter.y)
                if dist.isFinite, dist < bestDistance {
                    bestDistance = dist
                    best = SnapTarget(corner: corner, screenIndex: index, frame: candidate)
                }
            }
        }
        return best
    }

    /// Applies smooth asymptotic elastic resistance when dragging past the bounding edges of `screens`.
    static func rubberBandedOrigin(
        proposed: CGPoint,
        size: CGSize,
        screens: [CGRect],
        resistance: CGFloat = defaultResistance
    ) -> CGPoint {
        let validScreens = screens.filter { isValidScreenRect($0) }
        guard !validScreens.isEmpty,
              proposed.x.isFinite, proposed.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0
        else { return proposed }

        let union = validScreens.reduce(into: CGRect.null) { $0 = $0.union($1) }
        let minOriginX = union.minX
        let maxOriginX = max(union.minX, union.maxX - size.width)

        let coeff = min(0.95, max(0.05, resistance.isFinite ? resistance : defaultResistance))
        let maxXDrift = max(24, size.width * 0.40)
        let maxYDrift = max(24, size.height * 0.40)

        let x: CGFloat
        if proposed.x < minOriginX {
            x = minOriginX - asymptoticOffset(overshoot: minOriginX - proposed.x, limit: maxXDrift, coeff: coeff)
        } else if proposed.x > maxOriginX {
            x = maxOriginX + asymptoticOffset(overshoot: proposed.x - maxOriginX, limit: maxXDrift, coeff: coeff)
        } else {
            x = proposed.x
        }

        // Determine vertical bounds from screens overlapping the panel horizontally (or nearest horizontally).
        let panelMinX = x
        let panelMaxX = x + size.width
        let overlapping = validScreens.filter { $0.maxX > panelMinX && $0.minX < panelMaxX }
        let verticalScreens: [CGRect]
        if !overlapping.isEmpty {
            verticalScreens = overlapping
        } else if let nearest = validScreens.min(by: { a, b in
            horizontalDistance(from: panelMinX...panelMaxX, to: a) < horizontalDistance(from: panelMinX...panelMaxX, to: b)
        }) {
            verticalScreens = [nearest]
        } else {
            verticalScreens = validScreens
        }

        let verticalUnion = verticalScreens.reduce(into: CGRect.null) { $0 = $0.union($1) }
        let minOriginY = verticalUnion.minY
        let maxOriginY = max(verticalUnion.minY, verticalUnion.maxY - size.height)

        let y: CGFloat
        if proposed.y < minOriginY {
            y = minOriginY - asymptoticOffset(overshoot: minOriginY - proposed.y, limit: maxYDrift, coeff: coeff)
        } else if proposed.y > maxOriginY {
            y = maxOriginY + asymptoticOffset(overshoot: proposed.y - maxOriginY, limit: maxYDrift, coeff: coeff)
        } else {
            y = proposed.y
        }

        return CGPoint(x: x, y: y)
    }

    private static func asymptoticOffset(overshoot: CGFloat, limit: CGFloat, coeff: CGFloat) -> CGFloat {
        guard overshoot > 0 else { return 0 }
        return (overshoot * coeff * limit) / (limit + overshoot * coeff)
    }

    private static func horizontalDistance(from range: ClosedRange<CGFloat>, to rect: CGRect) -> CGFloat {
        if range.upperBound < rect.minX { return rect.minX - range.upperBound }
        if range.lowerBound > rect.maxX { return range.lowerBound - rect.maxX }
        return 0
    }
}

/// Aspect-ratio-locked resize math for `MiniplayerPanel`.
nonisolated enum MiniplayerResizeMath {
    static let minViewportWidth: CGFloat = 240
    static let maxScreenWidthFraction: CGFloat = 0.65
    static let defaultPanelExtra: CGFloat = 8

    static func clampedAspectRatio(_ aspect: CGFloat) -> CGFloat {
        guard aspect.isFinite, aspect > 0 else { return 16.0 / 9.0 }
        return min(3.0, max(0.4, aspect))
    }

    static func maxViewportWidth(
        aspectRatio: CGFloat,
        visibleFrame: CGRect,
        padding: CGFloat = MiniplayerSnapper.defaultPadding,
        panelExtra: CGFloat = defaultPanelExtra
    ) -> CGFloat {
        guard MiniplayerSnapper.isValidScreenRect(visibleFrame) else {
            return minViewportWidth
        }
        let aspect = clampedAspectRatio(aspectRatio)
        let safePadding = (padding.isFinite && padding >= 0) ? padding : MiniplayerSnapper.defaultPadding
        let safeExtra = (panelExtra.isFinite && panelExtra >= 0) ? panelExtra : defaultPanelExtra
        let screenWidthCap = floor(visibleFrame.width * maxScreenWidthFraction)
        let maxPanelHeight = max(1, visibleFrame.height - 2 * safePadding)
        let maxViewportHeight = max(1, maxPanelHeight - safeExtra)
        let heightCap = floor(maxViewportHeight * aspect)
        let maxPanelWidth = max(1, visibleFrame.width - 2 * safePadding - safeExtra)
        let result = max(minViewportWidth, min(screenWidthCap, min(heightCap, maxPanelWidth)))
        return result.isFinite ? result : minViewportWidth
    }

    static func clampedViewportSize(
        proposedWidth: CGFloat,
        aspectRatio: CGFloat,
        visibleFrame: CGRect,
        padding: CGFloat = MiniplayerSnapper.defaultPadding,
        panelExtra: CGFloat = defaultPanelExtra
    ) -> CGSize {
        let aspect = clampedAspectRatio(aspectRatio)
        let maxWidth = maxViewportWidth(
            aspectRatio: aspect,
            visibleFrame: visibleFrame,
            padding: padding,
            panelExtra: panelExtra
        )
        let safeProposed: CGFloat
        if proposedWidth.isFinite {
            safeProposed = proposedWidth
        } else if proposedWidth == .infinity {
            safeProposed = maxWidth
        } else {
            safeProposed = minViewportWidth
        }
        let width = min(maxWidth, max(minViewportWidth, safeProposed))
        let height = max(1, width / aspect)
        return CGSize(width: width, height: height)
    }

    /// Computes the resized panel frame, pinning outer edges when docked or preserving the cursor anchor
    /// when floating and clamping within `visibleFrame`.
    static func resizedFrame(
        currentFrame: CGRect,
        proposedViewportWidth: CGFloat,
        aspectRatio: CGFloat,
        dockedCorner: MiniplayerCorner?,
        anchorInScreen: CGPoint?,
        visibleFrame: CGRect,
        padding: CGFloat = MiniplayerSnapper.defaultPadding,
        panelExtra: CGFloat = defaultPanelExtra,
        clampsWidth: Bool = true
    ) -> CGRect {
        let safeExtra = (panelExtra.isFinite && panelExtra >= 0) ? panelExtra : defaultPanelExtra
        // (#1608) A pinch's rubber band passes a width a little past the limits on purpose (`clampsWidth: false`).
        let viewport = clampsWidth || !(proposedViewportWidth.isFinite && proposedViewportWidth > 1)
            ? clampedViewportSize(
                proposedWidth: proposedViewportWidth,
                aspectRatio: aspectRatio,
                visibleFrame: visibleFrame,
                padding: padding,
                panelExtra: safeExtra
            )
            : CGSize(width: proposedViewportWidth, height: max(1, proposedViewportWidth / clampedAspectRatio(aspectRatio)))
        let panelSize = CGSize(width: viewport.width + safeExtra, height: viewport.height + safeExtra)
        let hasFiniteCurrent = !currentFrame.isNull
            && currentFrame.origin.x.isFinite
            && currentFrame.origin.y.isFinite
            && currentFrame.size.width.isFinite
            && currentFrame.size.height.isFinite
            && currentFrame.size.width > 0
            && currentFrame.size.height > 0
        let safeCurrent = hasFiniteCurrent
            ? currentFrame
            : CGRect(
                origin: MiniplayerSnapper.isValidScreenRect(visibleFrame) ? visibleFrame.origin : .zero,
                size: panelSize
            )

        if let corner = dockedCorner {
            let origin: CGPoint
            switch corner {
            case .topLeft:
                origin = CGPoint(x: safeCurrent.minX, y: safeCurrent.maxY - panelSize.height)
            case .topRight:
                origin = CGPoint(x: safeCurrent.maxX - panelSize.width, y: safeCurrent.maxY - panelSize.height)
            case .bottomLeft:
                origin = CGPoint(x: safeCurrent.minX, y: safeCurrent.minY)
            case .bottomRight:
                origin = CGPoint(x: safeCurrent.maxX - panelSize.width, y: safeCurrent.minY)
            }
            return clampedToVisibleFrame(CGRect(origin: origin, size: panelSize), visibleFrame: visibleFrame)
        }

        let fallbackAnchor = CGPoint(x: safeCurrent.midX, y: safeCurrent.midY)
        let anchor: CGPoint
        if let anchorInScreen, anchorInScreen.x.isFinite, anchorInScreen.y.isFinite {
            anchor = anchorInScreen
        } else {
            anchor = fallbackAnchor
        }
        let rawU = safeCurrent.width > 0 ? (anchor.x - safeCurrent.minX) / safeCurrent.width : 0.5
        let rawV = safeCurrent.height > 0 ? (anchor.y - safeCurrent.minY) / safeCurrent.height : 0.5
        let u = min(1, max(0, rawU.isFinite ? rawU : 0.5))
        let v = min(1, max(0, rawV.isFinite ? rawV : 0.5))
        let proposedOrigin = CGPoint(
            x: anchor.x - u * panelSize.width,
            y: anchor.y - v * panelSize.height
        )
        return clampedToVisibleFrame(CGRect(origin: proposedOrigin, size: panelSize), visibleFrame: visibleFrame)
    }

    // MARK: Rubber band (#1608)

    /// How far past a limit the band lets the card go, as a share of that limit, and how stiff it is (the classic
    /// `c·x·L / (L + c·x)`: follows the fingers at `c` near the limit, never reaches `L`).
    static let bandBelowFraction: CGFloat = 0.12
    static let bandAboveFraction: CGFloat = 0.08
    static let bandStiffness: CGFloat = 0.55
    /// The finger-driven (raw) width is kept within this many band lengths past a limit.
    static let bandReachLengths: CGFloat = 2

    static func band(_ excess: CGFloat, length: CGFloat) -> CGFloat {
        guard excess > 0, length > 0, excess.isFinite else { return 0 }
        return bandStiffness * excess * length / (length + bandStiffness * excess)
    }

    /// The width shown for a raw (finger-driven) width: itself inside the limits, rubber-banded past them.
    static func rubberBanded(_ raw: CGFloat, minWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        guard raw.isFinite else { return minWidth }
        if raw < minWidth { return minWidth - band(minWidth - raw, length: minWidth * bandBelowFraction) }
        if raw > maxWidth { return maxWidth + band(raw - maxWidth, length: maxWidth * bandAboveFraction) }
        return raw
    }

    static func rubberBandReach(minWidth: CGFloat, maxWidth: CGFloat) -> (low: CGFloat, high: CGFloat) {
        (minWidth - minWidth * bandBelowFraction * bandReachLengths,
         maxWidth + maxWidth * bandAboveFraction * bandReachLengths)
    }

    static func clampedToVisibleFrame(_ frame: CGRect, visibleFrame: CGRect) -> CGRect {
        guard MiniplayerSnapper.isValidScreenRect(visibleFrame),
              !frame.isNull,
              frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.width.isFinite,
              frame.height.isFinite
        else { return frame }
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - frame.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - frame.height)
        let x = min(max(frame.origin.x, visibleFrame.minX), maxX)
        let y = min(max(frame.origin.y, visibleFrame.minY), maxY)
        return CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
    }
}
