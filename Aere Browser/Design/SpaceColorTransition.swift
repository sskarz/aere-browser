//
//  SpaceColorTransition.swift
//  Aere Browser
//
//  (M15a) The crossfade between two Space looks (a preset theme or a custom colour blend), as Arc and Zen fade the
//  window's colour when you switch Spaces or pick a colour. The new look is painted at once; the old one is painted
//  over it with an alpha that eases from 1 to 0 over `duration` (a token in `AereMotion.Timing`), ticked by a timer at ≤ 30 fps.
//  - Reduce Motion, a window that isn't on screen, and the XCTest host (unless `animatesUnderTests`) finish at once:
//    no timer, no frames.
//  - Only a Space switch or an applied colour (preset, hex, eyedropper, Esc back to the old one) fades. Dragging a
//    dot on the pad previews without a fade (it would trail the pointer).
//  Root view, sidebar and bezel read `from` / `alpha` while drawing (`BrowserRootView.showSpaceLook`).
//

import AppKit
import Foundation

/// A Space's look: its preset theme and, when set, its custom colour (which wins).
struct SpaceLook: Equatable {
    var theme: SpaceTheme
    var color: SpaceColor?
}

@MainActor
final class SpaceColorTransition {
    /// (Tests) Run real fades under the XCTest host. Off by default: the suite finishes them at once.
    static var animatesUnderTests = false
    /// (Tests)
    var now: () -> Date = { Date() }

    static let duration: TimeInterval = AereMotion.Timing.spaceColorFade
    static let framesPerSecond: Double = 30

    /// The look fading out, while a fade runs.
    private(set) var from: SpaceLook?
    /// The old look's opacity (1 → 0).
    private(set) var alpha: CGFloat = 0
    var isRunning: Bool { timer != nil }

    /// (Tests) Fades asked for, those finished at once, and frames drawn by the timer.
    private(set) var startedCount = 0
    private(set) var instantCount = 0
    private(set) var frameCount = 0

    /// Called on every frame and when a fade ends (redraw).
    var onFrame: (() -> Void)?

    private var timer: Timer?
    private var startedAt: Date = .distantPast

    /// True when fades finish at once for this window.
    static func isInstant(in window: NSWindow?) -> Bool {
        if AereTheme.reduceMotion { return true }
        if AereLaunchOptions.current.isXCTestHost { return !animatesUnderTests }
        guard let window else { return true }
        return !window.isVisible || !window.occlusionState.contains(.visible)
    }

    /// Fades `old` out over whatever is painted now.
    func start(from old: SpaceLook, in window: NSWindow?) {
        startedCount += 1
        if Self.isInstant(in: window) {
            instantCount += 1
            finish()
            return
        }
        // A fade that is still running hands over: the look it was fading to is now the one fading out.
        from = old
        alpha = 1
        startedAt = now()
        timer?.invalidate()
        let timer = Timer(timeInterval: 1 / Self.framesPerSecond, repeats: true) { [weak self] timer in
            // (M15a QA, #309) Gone without `finish()`: stop, or the timer would tick for nothing forever.
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        onFrame?()
    }

    /// Ends a running fade at once (window closing, occluded).
    func finish() {
        timer?.invalidate()
        timer = nil
        from = nil
        alpha = 0
        onFrame?()
    }

    private func tick() {
        let t = min(1, now().timeIntervalSince(startedAt) / Self.duration)
        frameCount += 1
        if t >= 1 {
            finish()
            return
        }
        // Ease-out (`softStart`): the old look lets go at once, then settles (no slow ease-in); gentler than `fastStart` because only ~6 frames are drawn.
        let eased = AereMotion.Curve.softStart.value(at: t)
        alpha = CGFloat(1 - eased)
        onFrame?()
    }
}
