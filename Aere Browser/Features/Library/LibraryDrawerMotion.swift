//
//  LibraryDrawerMotion.swift
//  Aere Browser
//
//  (2026-12-14, Library drawer) "Page lift + Ink in": how the Library drawer opens, switches sections and closes, as
//  the owner approved it in the mockup. All of it is Core Animation on the render server (CABasicAnimation with a
//  start offset, `strokeEnd` for ink), never a timer per frame; an idle drawer ticks nothing.
//
//  Open (~0.5 s): the sidebar's tab list lifts off its edge and turns away like a notebook page (a picture of it, turned
//  in perspective to `pageAngle` and faded); the drawer slides in 18 pt from its edge and fades in; the rail's icons
//  draw themselves stroke by stroke, top to bottom; the red loop draws round the chosen section; the title's ink wave
//  draws; the rows rise 8 pt and fade in, staggered.
//  Switch: the loop draws round the new section, the wave draws again, the new rows rise in.
//  Close (~0.6 s; back arrow, Esc, ⇧⌘L, the footer's Library button, a click outside): the rows sink and fade, the
//  loop and the wave un-ink, the drawer slides out and fades, the tab page turns back in. Only then does the drawer
//  leave the window (`OverlayChoreography.playExit`).
//  Reduce Motion: cross-fades only (the drawer and the tab list), the ink already drawn. Without motion (a window that
//  isn't on screen, the test host without `AereMotion.durationOverride`) everything changes at once.
//
//  The model values are set to the end state first (AereMotion's rule), so a run cut short (`finish`, a window that
//  went away) leaves the final picture, never a half one.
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

/// The picture of the sidebar's tab list that turns away while the drawer opens (and back while it closes).
final class LibraryPageLiftView: NSView {
    private let image: NSImage
    /// The page turns on its trailing edge (a sidebar on the right) instead of its leading one.
    let trailing: Bool

    init(image: NSImage, trailing: Bool) {
        self.image = image
        self.trailing = trailing
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
        identifier = NSUserInterfaceItemIdentifier("aere.library.pageLift")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The page turned `degrees` about its hinge edge, in perspective about its middle.
    func turned(_ degrees: CGFloat) -> CATransform3D {
        let w = bounds.width, h = bounds.height
        let pivot = trailing ? w : 0
        var m = CATransform3DMakeTranslation(-pivot, -h / 2, 0)
        m = CATransform3DConcat(m, CATransform3DMakeRotation(degrees * .pi / 180 * (trailing ? -1 : 1), 0, 1, 0))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / AereMotion.Timing.LibraryDrawer.perspective
        m = CATransform3DConcat(m, perspective)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(pivot, h / 2, 0))
    }
}

extension LibraryCard: OverlayChoreography {
    private typealias T = AereMotion.Timing.LibraryDrawer

    /// Whether (and how) the drawer animates now: nil = at once.
    private var motionPlan: AereMotion.Plan? { AereMotion.plan(.overlayIn, window: window) }

    /// The vertical sign of "down" for a view's own layer in its superlayer (layer trees may or may not be flipped).
    private static func downSign(_ view: NSView) -> CGFloat {
        guard let layer = view.layer, let superview = view.superview else { return 1 }
        let modelY = layer.frame.minY
        let flippedY = superview.isFlipped ? view.frame.minY : superview.bounds.height - view.frame.maxY
        return abs(modelY - flippedY) < 0.5 ? 1 : -1
    }

    private static func translation(x: CGFloat = 0, y: CGFloat = 0) -> NSValue {
        NSValue(caTransform3D: CATransform3DMakeTranslation(x, y, 0))
    }

    // MARK: Page lift

    /// Pictures the sidebar's tab list into a page over it and hides the real list (nil: nothing to lift: a folded
    /// sidebar, no list, a list under another drawer's page already).
    private func liftPage() -> LibraryPageLiftView? {
        guard pageLift == nil, let list = pageSource?(), let overlay = superview, list.window === window,
              !list.isHiddenOrHasHiddenAncestor, list.alphaValue > 0.5, list.bounds.width > 1, list.bounds.height > 1,
              let rep = list.bitmapImageRepForCachingDisplay(in: list.bounds) else { return nil }
        list.cacheDisplay(in: list.bounds, to: rep)
        let image = NSImage(size: list.bounds.size)
        image.addRepresentation(rep)
        let page = LibraryPageLiftView(image: image, trailing: opensFromTrailingEdge)
        page.frame = overlay.convert(list.bounds, from: list)
        overlay.addSubview(page, positioned: .below, relativeTo: self)
        page.layoutSubtreeIfNeeded()
        list.alphaValue = 0
        liftedList = list
        pageLift = page
        return page
    }

    /// The tab list is back: its picture goes and the real list shows again.
    func restorePage() {
        liftedList?.alphaValue = 1
        liftedList = nil
        pageLift?.removeFromSuperview()
        pageLift = nil
    }

    // MARK: Open

    func playEntrance() {
        motionRun?.finish()
        guard let plan = motionPlan else {
            entrancesPlayed += 1
            return
        }
        wantsLayer = true
        fadesAsOne()
        layoutSubtreeIfNeeded()
        superview?.layoutSubtreeIfNeeded()
        entrancesPlayed += 1
        let run = LibraryDrawerRun { [weak self] in self?.motionRun = nil }
        motionRun = run
        let slide = (opensFromTrailingEdge ? 1 : -1) * T.slide
        let page = liftPage()
        if plan.reduced {
            if let face = layer { run.add(face, "opacity", from: Float(0), to: Float(1), duration: T.reducedFade, curve: .linear) }
            if let pageLayer = page?.layer {
                run.add(pageLayer, "opacity", from: Float(1), to: Float(0), duration: T.reducedFade, curve: .linear)
            }
            run.start()
            lastMotion = .reducedIn
            return
        }
        if let page, let pageLayer = page.layer {
            run.add(pageLayer, "transform", from: AereMotion.identityTransform,
                    to: NSValue(caTransform3D: page.turned(T.pageAngle)), duration: T.pageTurn, curve: .easeInOut)
            run.add(pageLayer, "opacity", from: Float(1), to: Float(0), duration: T.pageTurn, curve: .easeInOut)
        }
        if let face = layer {
            run.add(face, "transform", from: Self.translation(x: slide), to: AereMotion.identityTransform, duration: T.drawerIn,
                    delay: T.drawerInDelay)
            run.add(face, "opacity", from: Float(0), to: Float(1), duration: T.drawerIn, delay: T.drawerInDelay)
        }
        for (index, tab) in railTabs.enumerated() {
            let delay = T.iconStart + T.iconStagger * Double(index)
            run.add(tab.glyphShape, "strokeEnd", from: CGFloat(0), to: CGFloat(1), duration: T.iconDraw, delay: delay)
            if let label = tab.label.layer {
                run.add(label, "opacity", from: Float(0), to: Float(1), duration: T.iconDraw, delay: delay + 0.08)
            }
        }
        let iconsDone = T.iconStart + T.iconStagger * Double(max(0, railTabs.count - 1))
        run.add(rail.loopShape, "strokeEnd", from: CGFloat(0), to: CGFloat(1), duration: T.loopDraw, delay: min(iconsDone, 0.2))
        run.add(waveShape, "strokeEnd", from: CGFloat(0), to: CGFloat(1), duration: T.waveDraw, delay: T.waveDelay)
        riseRows(run, start: T.rowStart)
        run.start()
        lastMotion = .in
    }

    /// The rows in view rise and fade in, staggered from `start`.
    func riseRows(_ run: LibraryDrawerRun, start: TimeInterval) {
        for (index, cell) in list.cellsInOrder.enumerated() {
            cell.wantsLayer = true
            guard let layer = cell.layer else { continue }
            let delay = start + T.rowStagger * Double(min(index, T.rowStaggerCount))
            run.add(layer, "transform", from: Self.translation(y: Self.downSign(cell) * T.rowRiseDistance),
                    to: AereMotion.identityTransform, duration: T.rowRise, delay: delay)
            run.add(layer, "opacity", from: Float(0), to: Float(1), duration: T.rowRise, delay: delay)
        }
    }

    // MARK: Switch

    /// A section was chosen: the loop draws round it, the wave draws again and the new rows rise in.
    func playSwitch() {
        guard let plan = motionPlan, !plan.reduced else { return }
        // An entrance still running keeps its own timing; only the rows and the loop restart.
        let run = LibraryDrawerRun()
        run.add(rail.loopShape, "strokeEnd", from: CGFloat(0), to: CGFloat(1), duration: T.loopDraw)
        run.add(waveShape, "strokeEnd", from: CGFloat(0), to: CGFloat(1), duration: T.waveDraw * 0.8)
        riseRows(run, start: T.switchRowStart)
        run.start()
        switchesPlayed += 1
    }

    // MARK: Close

    func playExit(_ done: @escaping () -> Void) {
        motionRun?.finish()
        exitsPlayed += 1
        guard let plan = motionPlan else {
            restorePage()
            lastMotion = .none
            done()
            return
        }
        fadesAsOne()
        let run = LibraryDrawerRun { [weak self] in
            self?.restorePage()
            self?.motionRun = nil
            done()
        }
        motionRun = run
        let page = pageLift ?? (plan.reduced ? nil : liftPage())
        if let page { page.layer?.opacity = 0 }
        if plan.reduced {
            if let face = layer { run.add(face, "opacity", from: Float(1), to: Float(0), duration: T.reducedFade, curve: .linear) }
            if let pageLayer = page?.layer {
                run.add(pageLayer, "opacity", from: Float(0), to: Float(1), duration: T.reducedFade, curve: .linear)
            }
            run.start()
            lastMotion = .reducedOut
            return
        }
        let slide = (opensFromTrailingEdge ? 1 : -1) * T.slide
        for cell in list.cellsInOrder {
            cell.wantsLayer = true
            guard let layer = cell.layer else { continue }
            run.add(layer, "transform", from: AereMotion.identityTransform,
                    to: Self.translation(y: Self.downSign(cell) * T.rowSinkDistance), duration: T.rowsOut, curve: .exit)
            run.add(layer, "opacity", from: Float(1), to: Float(0), duration: T.rowsOut, curve: .exit)
        }
        run.add(rail.loopShape, "strokeEnd", from: CGFloat(1), to: CGFloat(0), duration: T.unInk, curve: .exit)
        run.add(waveShape, "strokeEnd", from: CGFloat(1), to: CGFloat(0), duration: T.unInk, curve: .exit)
        if let face = layer {
            run.add(face, "transform", from: AereMotion.identityTransform, to: Self.translation(x: slide), duration: T.drawerOut,
                    delay: T.drawerOutDelay, curve: .exit)
            run.add(face, "opacity", from: Float(1), to: Float(0), duration: T.drawerOut, delay: T.drawerOutDelay, curve: .exit)
        }
        if let page, let pageLayer = page.layer {
            run.add(pageLayer, "transform", from: NSValue(caTransform3D: page.turned(T.pageAngle)), to: AereMotion.identityTransform,
                    duration: T.pageBack, delay: T.pageBackDelay, curve: .easeInOut)
            run.add(pageLayer, "opacity", from: Float(0), to: Float(1), duration: T.pageBack, delay: T.pageBackDelay,
                    curve: .easeInOut)
        }
        run.start()
        lastMotion = .out
    }

    /// (Play-test) The drawer fades as one picture: with group opacity its text and rows are composited with the
    /// face, so they can't look solid over a half-faded background while it opens or closes.
    private func fadesAsOne() {
        layer?.allowsGroupOpacity = true
    }

    func landMotion() {
        motionRun?.finish()
        restorePage()
    }
}
