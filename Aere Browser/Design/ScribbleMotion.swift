//
//  ScribbleMotion.swift
//  Aere Browser
//
//  Scribble easing helpers, ported from Aere's ScribbleKit/ScribbleAnimations (used by the drawn mark).
//
//  Motion hygiene (a browser runs all day): animations cap at ≤ 30 fps, pause when not visible, and draw the
//  composed final frame when Reduce Motion is on (system setting or the `--reduce-motion` launch flag).
//  Continuous motion is only for loading and brief one-shots.
//

import Foundation

nonisolated enum ScribbleEase {
    /// 0…1 progress of a segment starting at `start`, lasting `duration`, eased in-out.
    static func segment(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        smooth(min(1, max(0, (t - start) / duration)))
    }

    /// Linear 0…1 progress (pen speed is roughly constant while drawing).
    static func linear(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        min(1, max(0, (t - start) / duration))
    }

    static func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
    static func easeOut(_ x: Double) -> Double { 1 - (1 - x) * (1 - x) }
}
