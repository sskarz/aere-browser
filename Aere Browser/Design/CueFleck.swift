//
//  CueFleck.swift
//  Aere Browser, Aere Agents (iPhone)
//
//  (docs/features/cue-mascot.md) What flies off Cue: ticks of ink, the lines of speed behind him, a z, bits of paper. Each knows
//  where it is at any moment; `CueLayers` draws it, and it is gone by itself.
//

import CoreGraphics
import Foundation

struct CueFleck: Identifiable {
    enum Ink { case ink, paper, red }

    enum Kind {
        /// A tick of ink that flies `reach.lowerBound` to `reach.upperBound` away, at an angle (radians).
        case tick(angle: CGFloat, reach: ClosedRange<CGFloat>)
        /// A line of speed behind him: `length` long, trailing off to the left (-1) or to the right (1).
        case dash(toward: CGFloat, length: CGFloat)
        case z
        case paper(speed: CGPoint, turns: CGFloat, start: CGFloat)
    }

    let id: Int
    let kind: Kind
    let ink: Ink
    let from: CGPoint
    /// Of him, when it flew off.
    let scale: CGFloat
    let start: TimeInterval

    var length: TimeInterval {
        switch kind {
        case .tick: 0.36
        case .dash: 0.38
        case .z: 2.3
        case .paper: 2.3
        }
    }

    func isOver(at now: TimeInterval) -> Bool { now - start >= length }

    /// A line from one point to the other (a tick, a dash), or its own shape at `to`.
    struct Shown {
        var from: CGPoint
        var to: CGPoint
        var angle: CGFloat = 0
        var size = CGPoint(x: 1, y: 1)
        var opacity: CGFloat = 1
    }

    /// Nil: not yet, or not any more.
    func shown(at now: TimeInterval) -> Shown? {
        let t = CGFloat(now - start), p = t / CGFloat(length)
        guard p >= 0, p < 1 else { return nil }
        let ahead = 1 - pow(1 - p, 3), behind = p * p
        switch kind {
        case .tick(let angle, let reach):
            func at(_ part: CGFloat) -> CGPoint {
                let far = reach.lowerBound + (reach.upperBound - reach.lowerBound) * part
                return CGPoint(x: from.x + far * cos(angle), y: from.y + far * sin(angle))
            }
            return Shown(from: at(behind), to: at(max(behind + 0.02, ahead)))
        case .dash(let way, let long):
            return Shown(from: CGPoint(x: from.x + way * long * behind, y: from.y), to: CGPoint(x: from.x + way * long * max(behind + 0.02, ahead), y: from.y))
        case .z:
            let at = CGPoint(x: from.x + (26 + 22 * p + 5 * sin(p * 8)) * scale, y: from.y - (6 + 48 * p) * scale), size = scale * (0.6 + 0.55 * p)
            return Shown(from: at, to: at, angle: 0.17 * sin(p * 6), size: CGPoint(x: size, y: size), opacity: min(1, p * 5) * min(1, (1 - p) * 3))
        case .paper(let speed, let turns, let first):
            // Up and out, then down no faster than paper falls.
            let falls: CGFloat = 150, pull: CGFloat = 620, sails = max(0, (falls - speed.y) / pull)
            let down = t < sails ? speed.y * t + pull * t * t / 2 : speed.y * sails + pull * sails * sails / 2 + falls * (t - sails)
            let at = CGPoint(x: from.x + speed.x * (1 - exp(-1.6 * t)) / 1.6 + 6 * sin(t * 6 + first), y: from.y + down)
            return Shown(from: at, to: at, angle: first + turns * t, size: CGPoint(x: max(0.12, abs(cos(t * 7 + first))), y: 1), opacity: min(1, (CGFloat(length) - t) * 2))
        }
    }
}
