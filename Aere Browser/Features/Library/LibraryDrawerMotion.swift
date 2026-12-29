//
//  LibraryDrawerMotion.swift
//  Aere Browser
//
//  (2026-12-27, docs/features/library-push.md) How the Library opens, switches sections and closes. It replaced the page turn
//  of 2026-12-14.
//
//  Open (~0.3 s): the drawer comes in at the window's edge and pushes the sidebar and the page aside (LibraryPush.swift);
//  the red loop draws itself round the chosen section and the title's ink wave draws.
//  Switch: the old list goes, the new one comes up into its place, the loop glides to the new section, the wave draws again.
//  Close (back arrow, Esc, ⇧⌘L, the shelf button, a click on the page): the same push the other way. Only then does the
//  drawer leave the window (`OverlayChoreography.playExit`). Asked for again meanwhile, a new drawer takes over from there.
//  Reduce Motion: everything is pushed aside at once and the drawer fades in; it fades out and everything is back. Without
//  motion (a window that isn't on screen, the test host without `AereMotion.durationOverride`) all of it is at once.
//
//  The ink is Core Animation on the render server; the model values are set to the end state first (AereMotion's rule), so a
//  run cut short leaves the final picture. An idle drawer ticks nothing.
//

import AppKit
import QuartzCore

/// One choreographed run: animations with their own start offsets, finished together (by a timer at the end of the
/// longest one, or at once by `finish`).
@MainActor
final class LibraryDrawerRun: AereMotion.Choreography {
    private var added: [(layer: CALayer, key: String)] = []
    private var onFinish: (() -> Void)?
    private var timer: DispatchWorkItem?
    private(set) var isFinished = false
    private var longest: TimeInterval = 0
    private static var counter = 0

    init(onFinish: (() -> Void)? = nil) {
        self.onFinish = onFinish
    }

    /// Animates `keyPath` of `layer` from `from` to `to` (also written to the model) over `duration`, `delay` in.
    func add(_ layer: CALayer, _ keyPath: String, from: Any, to: Any, duration: TimeInterval, delay: TimeInterval = 0,
             curve: AereMotion.Curve = .fastStart) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(to, forKeyPath: keyPath)
        CATransaction.commit()
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = curve.timingFunction
        animation.fillMode = .backwards
        if delay > 0 { animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay }
        Self.counter += 1
        let key = "aere.libraryDrawer.\(keyPath).\(Self.counter)"
        layer.add(animation, forKey: key)
        added.append((layer, key))
        longest = max(longest, delay + duration)
    }

    /// Arms the finishing timer (call after the last `add`). Under `AereMotion.holdsClock` (tests) it waits for
    /// `AereMotion.finishAll` / `advanceAll(toFraction: 1)` instead.
    func start() {
        AereMotion.register(self)
        guard !AereMotion.holdsClock else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finish() } }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + longest + 0.02, execute: work)
    }

    /// Lands at the end state (the model values are already there). Safe to call any number of times.
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        AereMotion.unregister(self)
        timer?.cancel()
        timer = nil
        for (layer, key) in added { layer.removeAnimation(forKey: key) }
        added = []
        let done = onFinish
        onFinish = nil
        done?()
    }
}

extension LibraryCard: OverlayChoreography {
    private typealias T = AereMotion.Timing.LibraryDrawer

    /// Whether (and how) the drawer animates now: nil = at once.
    var motionPlan: AereMotion.Plan? { AereMotion.plan(.overlayIn, window: window) }

    /// The whole card (its paper, the rail, the pane) fades as one picture.
    private func fade(_ run: LibraryDrawerRun, from: Float, to: Float) {
        wantsLayer = true
        fadesAsOne()
        if let layer { run.add(layer, "opacity", from: from, to: to, duration: T.reducedFade, curve: .linear) }
    }

    private func draw(_ shape: CAShapeLayer, over duration: TimeInterval, after delay: TimeInterval = 0, in run: LibraryDrawerRun) {
        run.add(shape, "strokeEnd", from: CGFloat(0), to: CGFloat(1), duration: duration, delay: delay)
    }

    // MARK: Open

    func playEntrance() {
        motionRun?.finish()
        entrancesPlayed += 1
        guard let plan = motionPlan else {
            push?.move(to: 1, animated: false)
            return
        }
        // (Asked for again while it was closing: it is on screen already, with its ink.)
        let isBack = (push?.place ?? 0) > 0.05
        push?.move(to: 1, animated: !plan.reduced)
        lastMotion = plan.reduced ? .reducedIn : .in
        let run = LibraryDrawerRun { [weak self] in self?.motionRun = nil }
        motionRun = run
        layoutSubtreeIfNeeded()
        if plan.reduced {
            fade(run, from: 0, to: 1)
        } else if !isBack {
            draw(rail.loopShape, over: T.ink, after: T.inkDelay, in: run)
            draw(waveShape, over: T.ink, after: T.inkDelay, in: run)
        }
        run.start()
    }

    // MARK: Switch

    /// What is on screen just before another section is chosen: the list's picture and the loop's place.
    struct SwitchStart {
        let list: InkGhostView?
        let loop: CGFloat?
    }

    func beginSwitch() -> SwitchStart? {
        guard motionPlan != nil else { return nil }
        switchSettle?.finish()
        let picture = list.isHidden ? nil : InkPicture(of: list)?.ghost(list.bounds, frame: list.frame)
        return SwitchStart(list: picture, loop: tabs[section]?.frame.midY)
    }

    /// Another section (or `isSection` false: another part of History) was chosen and is laid out.
    func playSwitch(from start: SwitchStart?, isSection: Bool = true) {
        guard let start, let settle = InkSettle(in: self) else { return }
        if let ghost = start.list {
            addSubview(ghost, positioned: .above, relativeTo: list)
            settle.leave(ghost, fade: T.listOut)
        }
        settle.arrive(list, from: CGVector(dx: 0, dy: T.listRise))
        for part in isSection ? partsOfSection : [emptyLabel] where !part.isHidden { settle.fadeIn(part) }
        if let from = start.loop, let to = tabs[section]?.frame.midY {
            settle.glide(rail.loop, by: CGVector(dx: 0, dy: from - to))
        }
        switchSettle = settle
        settle.then { [weak self, weak settle] in if self?.switchSettle === settle { self?.switchSettle = nil } }
        settle.start()
        guard isSection else { return }
        if !settle.reduced {
            let run = LibraryDrawerRun()
            draw(waveShape, over: T.switchWave, in: run)
            run.start()
        }
        switchesPlayed += 1
    }

    /// The create pill's words came or went (the window got wider or narrower): the one pill fades into the other, their right
    /// edges together. (A window that got narrower in one jump: the old pill would cover the title, so it goes at once.)
    func playCreate(from ghost: InkGhostView) {
        guard let settle = InkSettle(in: self) else { return }
        ghost.frame.origin = NSPoint(x: createButton.frame.maxX - ghost.frame.width, y: createButton.frame.minY)
        if ghost.frame.minX >= titleLabel.frame.minX + ceil(titleLabel.attributedStringValue.size().width) {
            addSubview(ghost, positioned: .above, relativeTo: createButton)
            settle.leave(ghost)
        }
        settle.fadeIn(createButton)
        createSettle = settle
        settle.then { [weak self, weak settle] in if self?.createSettle === settle { self?.createSettle = nil } }
        settle.start()
    }

    // MARK: Close

    func playExit(_ done: @escaping () -> Void) {
        motionRun?.finish()
        switchSettle?.finish()
        createSettle?.finish()
        exitsPlayed += 1
        guard let plan = motionPlan else {
            lastMotion = .none
            push?.move(to: 0, animated: false)
            return done()
        }
        guard plan.reduced else {
            lastMotion = .out
            guard let push else { return done() }
            return push.move(to: 0, animated: true, then: done)
        }
        lastMotion = .reducedOut
        let run = LibraryDrawerRun { [weak self] in
            self?.motionRun = nil
            self?.push?.move(to: 0, animated: false)
            done()
        }
        motionRun = run
        fade(run, from: 1, to: 0)
        run.start()
    }

    func landMotion() {
        motionRun?.finish()
        switchSettle?.finish()
        createSettle?.finish()
        push?.finish()
    }

    /// A translucent card would show its parts through each other: it fades as one picture.
    private func fadesAsOne() { layer?.allowsGroupOpacity = true }
}
