//
//  SpringClock.swift
//  Aere Browser
//
//  (2026-12-27) The display link behind a spring that moves views' real frames (the Library's push, the downloads menu
//  growing out of its note): it hands out how much time went by, and ends by itself when the window draws no frames.
//  `AereMotion.holdsClock` (tests) leaves it to `advance(by:)`.
//

import AppKit
import QuartzCore

@MainActor
final class SpringClock: NSObject, AereMotion.Choreography {
    /// A frame that comes late moves things no further than this.
    static let longestStep: TimeInterval = 1.0 / 30

    private let onStep: (TimeInterval) -> Void
    private let onEnd: () -> Void
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval?
    private var generation = 0
    private(set) var isRunning = false
    /// Whether the display link is attached (tests: none at rest).
    var hasLink: Bool { link != nil }

    /// `onStep` gets the seconds since the step before; `onEnd` lands everything, when the clock is told to finish.
    init(onStep: @escaping (TimeInterval) -> Void, onEnd: @escaping () -> Void) {
        self.onStep = onStep
        self.onEnd = onEnd
    }

    /// Runs until `stop()`, and finishes by itself after `limit` (the display link of a covered window may never tick).
    func start(in view: NSView?, limit: TimeInterval) {
        stop()
        isRunning = true
        AereMotion.register(self)
        guard !AereMotion.holdsClock, let view else { return }
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { [weak self] in
            MainActor.assumeIsolated {
                if self?.generation == generation { self?.finish() }
            }
        }
    }

    func stop() {
        generation += 1
        link?.invalidate()
        link = nil
        lastTick = nil
        guard isRunning else { return }
        isRunning = false
        AereMotion.unregister(self)
    }

    func finish() {
        guard isRunning else { return }
        stop()
        onEnd()
    }

    func advance(by seconds: TimeInterval) {
        if isRunning { onStep(seconds) }
    }

    @objc private func tick(_ link: CADisplayLink) {
        // (The first frames of an opening come late, what opens is just being built: the spring waits for them.)
        let step = lastTick.map { min(link.timestamp - $0, Self.longestStep) } ?? 0
        lastTick = link.timestamp
        if step > 0 { advance(by: step) }
    }
}
