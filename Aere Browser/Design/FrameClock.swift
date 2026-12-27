//
//  FrameClock.swift
//  Aere Browser
//
//  Runs a change of real frames (a page has to be laid out on the way, a layer's transform won't do) over a display link, and
//  ends it on time where the link never ticks: an occluded window.
//

import AppKit

@MainActor
final class FrameClock: NSObject {
    private var link: CADisplayLink?
    private var generation = 0
    private var start: CFTimeInterval = 0
    private var duration: TimeInterval = 0
    private var step: ((CGFloat) -> Void)?
    private var onEnd: (() -> Void)?
    var isRunning: Bool { step != nil }

    /// `step` gets 0...1. One that is running gives way where it is, without its end.
    func start(on view: NSView, duration: TimeInterval, step: @escaping (CGFloat) -> Void, onEnd: @escaping () -> Void) {
        link?.invalidate()
        generation += 1
        (self.duration, self.step, self.onEnd) = (max(0.01, duration), step, onEnd)
        start = CACurrentMediaTime()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let own = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + AereMotion.Timing.safetyMargin) { [weak self] in
            MainActor.assumeIsolated { if self?.generation == own { self?.finish() } }
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let fraction = CGFloat((CACurrentMediaTime() - start) / duration)
        if fraction >= 1 { finish() } else { step?(max(0, fraction)) }
    }

    /// Lands it at its end.
    func finish() {
        guard let step else { return }
        let end = onEnd
        clear()
        step(1)
        end?()
    }

    /// Ends it where it is.
    func stop() {
        guard isRunning else { return }
        let end = onEnd
        clear()
        end?()
    }

    private func clear() {
        generation += 1
        link?.invalidate()
        (link, step, onEnd) = (nil, nil, nil)
    }
}
