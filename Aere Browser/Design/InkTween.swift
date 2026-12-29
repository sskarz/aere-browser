//
//  InkTween.swift
//  Aere Browser
//
//  (2026-12-27) A number that goes to its new value with Ink spring's calm feel (`InkSettle.Feel.quiet`), for what is drawn by hand and
//  can't be moved as a layer: a menu that grows as a part of it unfolds, a bar whose parts change. AereMotion's rules hold: at once in
//  the test host, with Reduce Motion and in a window nobody sees; and it ends on time even when the display never ticks.
//

import AppKit
import QuartzCore

@MainActor
final class InkTween: NSObject {
    private(set) var value: CGFloat
    private(set) var target: CGFloat
    var isMoving: Bool { link != nil }
    /// After every change of `value`.
    var onStep: (() -> Void)?

    private var edge = SplitSpringMath.Edge(from: 0, to: 0)
    private var began: CFTimeInterval = 0
    private var length: TimeInterval = 0
    private var link: CADisplayLink?
    private var run = 0

    init(_ value: CGFloat) { (self.value, target) = (value, value) }

    /// Goes there from where it is, at the speed it has. `host`: the view it is drawn in.
    func go(to new: CGFloat, in host: NSView) {
        guard new != target else { return }
        let now = CACurrentMediaTime(), speed = isMoving ? edge.velocity(at: now - began) : 0
        target = new
        link?.invalidate()
        link = nil
        run += 1
        guard let plan = ToastMotion.plan(for: host), !plan.reduced, !host.isHiddenOrHasHiddenAncestor else { return step(to: new) }
        edge = InkSettle.Feel.quiet.edge(from: value, to: new, velocity: speed)
        began = now
        length = AereMotion.durationOverride ?? InkSettle.Feel.quiet.length
        let link = host.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let mine = run
        DispatchQueue.main.asyncAfter(deadline: .now() + length + AereMotion.Timing.safetyMargin) { [weak self] in
            MainActor.assumeIsolated { if let self, self.run == mine { self.finish() } }
        }
    }

    func finish() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        step(to: target)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let gone = CACurrentMediaTime() - began
        if gone >= length { finish() } else { step(to: edge.value(at: gone)) }
    }

    private func step(to new: CGFloat) {
        value = new
        onStep?()
    }
}
