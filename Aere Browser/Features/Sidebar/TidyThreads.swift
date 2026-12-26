//
//  TidyThreads.swift
//  Aere Browser
//
//  (Ink Threads, 2026-12-18; Sanskar's pick of the mockups in the project files' tab-grouping-motion/) Group Tabs shows
//  its work while it works, instead of only saying "Grouping…":
//
//  - "Today"'s red underline becomes the ink trail (`InkFeedLayer`, the agents' working mark) while the run goes
//    (`SectionHeaderView.setWorking`, driven by `SidebarView.setTidy`).
//  - As the planner finds tabs that belong together (`TidyProgress.related`, embedding clusters, near-instant), a faint
//    ink thread ties them in the left margin of the Today list. When the model names a group (`.named`), its thread
//    inks in and a red bead runs along it once. A group named without a thread before (the model-only pipelines) draws
//    straight in ink.
//  - When the plan goes in, the threads let go (fade), the rows glide into their folders a little slower than an
//    ordinary change (`Timing.TidyThreads.rows`), each new folder's name is typed in behind the red caret, and a tick
//    with the Sort Lines sparkle shows beside "Today" for a moment.
//  - When nothing goes in (cancelled, timed out, refused, the tabs changed meanwhile), the threads untangle (un-draw) and
//    nothing moves.
//
//  The threads are hints only: what is applied is still the planner's validated outcome. Core Animation only, and only
//  while a run is on screen. No motion under the XCTest host unless `AereMotion.durationOverride` > 0, nor while the
//  window is off screen; Reduce Motion: the threads appear and go without drawing, no bead, no typing, the tick only
//  fades, and the header keeps today's "Grouping…" label.
//

import AppKit
import QuartzCore

/// The threads between related tabs of the Today list while Group Tabs works. It sits over the Today section's rows
/// (the margin left of their icons) and takes no clicks.
final class TidyThreadsView: NSView {
    /// What the run found, in sidebar item ids.
    enum Progress: Equatable {
        struct Group: Equatable {
            var name: String
            var ids: [UUID]
        }
        case related([[UUID]])
        case named([Group])

        init(_ progress: TidyProgress, itemIDs: [String: UUID]) {
            switch progress {
            case .related(let sets):
                self = .related(sets.map { $0.compactMap { itemIDs[$0] } })
            case .named(let groups):
                self = .named(groups.map { Group(name: $0.name, ids: $0.ids.compactMap { itemIDs[$0] }) })
            }
        }
    }

    private final class Strand {
        var ids: Set<UUID>
        var name: String?
        let lane: Int
        let shape: CAShapeLayer
        /// The thread's spine (where the bead runs), as last laid out.
        var spine: CGPath?
        /// Its beads still running (they go with the thread).
        var beads: [CALayer] = []
        /// When it was added (a thread younger than its draw goes without a fade).
        let born = CACurrentMediaTime()
        /// When its inking (draw + bead) is over (media time; 0 = nothing playing).
        var inkedUntil: CFTimeInterval = 0

        init(ids: Set<UUID>, name: String?, lane: Int, shape: CAShapeLayer) {
            self.ids = ids
            self.name = name
            self.lane = lane
            self.shape = shape
        }
    }

    typealias T = AereMotion.Timing.TidyThreads

    weak var sidebar: SidebarView?
    private var threads: [Strand] = []
    private var lanesUsed = 0
    /// Layers leaving (fading or un-drawing), removed by their timer.
    private var leaving: [CALayer] = []
    /// Set by `willApply`: the next row blend uses the tidy's longer glide (until `rowBlendDeadline`).
    private var rowBlendDeadline: Date?
    /// Folders the tidy made whose names are still to be typed in (until `pendingDeadline`).
    private var pendingFolders: Set<UUID> = []
    private var pendingDeadline: Date?

    // Counters (tests).
    private(set) var drawnCount = 0
    private(set) var inkedCount = 0
    private(set) var untangleCount = 0
    private(set) var letGoCount = 0
    private(set) var typedFolders: [UUID] = []
    /// Folders whose name typing actually played (motion on).
    private(set) var typingPlayed: [UUID] = []
    /// Runs whose plan waited for the threads to finish inking (motion on).
    private(set) var settleCount = 0
    /// Threads shown now, and how many of them are named.
    var threadCount: Int { threads.count }
    var namedCount: Int { threads.filter { $0.name != nil }.count }
    /// The tabs each thread ties now, and its name.
    var shownThreads: [(name: String?, ids: Set<UUID>)] { threads.map { ($0.name, $0.ids) } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.actions = ToastMotion.noActions
        ScribbleLabels.identify(self, "aere.tidyThreads", label: "Tabs that belong together")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    /// Animations play only on screen, outside the XCTest host (unless a test asks), and not under Reduce Motion.
    private var animates: Bool { sidebar?.isAcross != true && ToastMotion.plan(for: self).map { !$0.reduced } ?? false }

    private var dark: Bool { AereTheme.Swatch.isDark(effectiveAppearance) }

    // MARK: Progress

    func show(_ progress: Progress) {
        // (Tabs on top) There is no margin beside the tabs to draw threads in: the button and the tabs' own glide show it.
        guard sidebar?.isAcross != true else { return }
        switch progress {
        case .related(let sets):
            let wanted = sets.map { Set($0) }.filter { $0.count >= 2 }
            // Unnamed threads the run no longer reports go; named ones stay.
            for thread in threads where thread.name == nil && !wanted.contains(thread.ids) { remove(thread, untangle: false) }
            for ids in wanted where !threads.contains(where: { $0.ids == ids }) { add(ids: ids, name: nil) }
        case .named(let groups):
            for group in groups {
                let ids = Set(group.ids)
                guard ids.count >= 2 else { continue }
                let key = group.name.lowercased()
                if let thread = threads.first(where: { $0.name?.lowercased() == key }) {
                    thread.ids = ids
                } else if let thread = bestUnnamed(for: ids) {
                    thread.ids = ids
                    thread.name = group.name
                    layout(thread)  // the bead runs the thread as it is now
                    ink(thread, delay: 0)
                } else {
                    add(ids: ids, name: group.name)
                }
            }
            // Reports are cumulative: a named thread no longer reported (merged or renamed) goes, and so does a faint
            // one whose tabs are all in named groups now (two clusters given the same name).
            let names = Set(groups.filter { Set($0.ids).count >= 2 }.map { $0.name.lowercased() })
            let covered = Set(groups.flatMap(\.ids))
            for thread in threads {
                if let name = thread.name, !names.contains(name.lowercased()) {
                    remove(thread, untangle: false)
                } else if thread.name == nil, thread.ids.isSubset(of: covered) {
                    remove(thread, untangle: false)
                }
            }
        }
        isHidden = threads.isEmpty && leaving.isEmpty
        updateAccessibility()
        sidebar?.keepTidyThreadsOnTop()
        layoutThreads()
    }

    /// The unnamed thread sharing the most tabs with a named group (it becomes that group's thread).
    private func bestUnnamed(for ids: Set<UUID>) -> Strand? {
        threads.filter { $0.name == nil }
            .map { ($0, $0.ids.intersection(ids).count) }
            .filter { $0.1 > 0 }
            .max { $0.1 < $1.1 }?.0
    }

    private func add(ids: Set<UUID>, name: String?) {
        let shape = ToastMotion.shapeLayer(stroke: nil, width: T.lineWidth)
        let thread = Strand(ids: ids, name: name, lane: lanesUsed % T.lanes.count, shape: shape)
        lanesUsed += 1
        threads.append(thread)
        layer?.addSublayer(shape)
        style(thread)
        layout(thread)
        drawnCount += 1
        guard animates else {
            if name != nil { inkedCount += 1 }
            return
        }
        ToastMotion.add(ToastMotion.basic("strokeEnd", from: 0, to: 1, duration: T.draw, timing: ToastMotion.easeOut),
                        to: shape, key: "aere.tidyThreads.draw")
        if name != nil {
            inkedCount += 1
            bead(along: thread, delay: T.draw * 0.8)
            thread.inkedUntil = CACurrentMediaTime() + T.draw * 0.8 + T.bead
        }
    }

    private func ink(_ thread: Strand, delay: TimeInterval) {
        inkedCount += 1
        let from = thread.shape.strokeColor
        style(thread)
        guard animates else { return }
        ToastMotion.add(ToastMotion.basic("strokeColor", from: from, to: thread.shape.strokeColor, duration: T.ink),
                        to: thread.shape, key: "aere.tidyThreads.ink", delay: delay)
        bead(along: thread, delay: delay)
        thread.inkedUntil = CACurrentMediaTime() + delay + T.bead
    }

    /// A red bead runs the thread once (its group was just named).
    private func bead(along thread: Strand, delay: TimeInterval) {
        guard let spine = thread.spine, let host = layer else { return }
        let dot = ToastMotion.dotLayer(center: .zero, radius: T.beadRadius, color: AereTheme.Swatch.accent.cgColor(dark: dark))
        dot.opacity = 0
        let run = CAKeyframeAnimation(keyPath: "position")
        run.path = spine
        run.duration = T.bead
        run.calculationMode = .paced
        run.timingFunction = ToastMotion.easeInOut
        ToastMotion.add(run, to: dot, key: "aere.tidyThreads.bead", delay: delay, unseenUntilStart: true)
        let show = CAKeyframeAnimation(keyPath: "opacity")
        show.values = [1, 1, 0]
        show.keyTimes = [0, 0.8, 1]
        show.duration = T.bead
        ToastMotion.add(show, to: dot, key: "aere.tidyThreads.beadFade", delay: delay, unseenUntilStart: true)
        ToastMotion.addTemporary(dot, to: host, lifetime: delay + T.bead)
        thread.beads.append(dot)
    }

    private func remove(_ thread: Strand, untangle: Bool) {
        threads.removeAll { $0 === thread }
        for bead in thread.beads {
            bead.removeAllAnimations()
            bead.removeFromSuperlayer()
        }
        thread.beads = []
        let shape = thread.shape
        // Without motion, or still drawing itself (it came in with the run's last answer): it goes at once, no flicker.
        guard animates, CACurrentMediaTime() - thread.born >= T.draw else {
            shape.removeAllAnimations()
            shape.removeFromSuperlayer()
            return
        }
        leaving.append(shape)
        if untangle {
            let now = shape.presentation()?.strokeEnd ?? shape.strokeEnd
            shape.strokeEnd = 0
            ToastMotion.add(ToastMotion.basic("strokeEnd", from: now, to: 0, duration: T.untangle, timing: ToastMotion.easeIn),
                            to: shape, key: "aere.tidyThreads.untangle")
        } else {
            let now = shape.presentation()?.opacity ?? shape.opacity
            shape.opacity = 0
            ToastMotion.add(ToastMotion.basic("opacity", from: now, to: 0, duration: T.letGo, timing: ToastMotion.easeIn),
                            to: shape, key: "aere.tidyThreads.letGo")
        }
        let duration = untangle ? T.untangle : T.letGo
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) { [weak self, weak shape] in
            MainActor.assumeIsolated {
                guard let shape else { return }
                shape.removeAllAnimations()
                shape.removeFromSuperlayer()
                self?.leaving.removeAll { $0 === shape }
            }
        }
    }

    private func removeAll(untangle: Bool) {
        for thread in threads { remove(thread, untangle: untangle) }
        threads = []
        lanesUsed = 0
        isHidden = threads.isEmpty && leaving.isEmpty
        updateAccessibility()
        if !leaving.isEmpty {
            // Hidden once the last leaving layer has gone (it keeps drawing until then).
            DispatchQueue.main.asyncAfter(deadline: .now() + max(T.untangle, T.letGo) + 0.1) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.threads.isEmpty else { return }
                    self.isHidden = true
                }
            }
        }
    }

    // MARK: Endings

    /// The run ended without moving anything: the threads un-draw.
    func untangle() {
        rowBlendDeadline = nil
        pendingFolders = []
        guard !threads.isEmpty else { return }
        untangleCount += 1
        removeAll(untangle: true)
    }

    /// (Play-test finding, 2026-12-18) How long the plan should wait so the threads finish inking before the rows move.
    /// With fewer than 12 tabs the planner names its groups in the same answer that ends the run, so without this the
    /// threads drew and let go in the same moment and were never seen. 0 without motion (tests, Reduce Motion) and when
    /// every thread has finished already (the embedding pipeline names them a call earlier).
    func settleDelay() -> TimeInterval {
        guard animates else { return 0 }
        let now = CACurrentMediaTime()
        let left = threads.map { $0.inkedUntil - now }.max() ?? 0
        guard left > 0 else { return 0 }
        settleCount += 1
        return min(T.settleMaximum, left + T.settleHold)
    }

    /// The plan is about to go in: the threads let go where they are (before the rows move under them), and the rows'
    /// next blend is the tidy's glide.
    func willApply() {
        if !threads.isEmpty {
            letGoCount += 1
            removeAll(untangle: false)
        }
        rowBlendDeadline = Date().addingTimeInterval(1)
    }

    /// The sidebar asks once per row blend.
    func takeRowBlendDuration() -> TimeInterval? {
        guard let deadline = rowBlendDeadline else { return nil }
        rowBlendDeadline = nil
        return deadline > Date() ? T.rows : nil
    }

    /// The plan went in (the threads let go in `willApply`): the new folders' names are typed in as their rows appear, the done mark.
    func didApply(createdFolders: [UUID]) {
        pendingFolders = Set(createdFolders)
        pendingDeadline = Date().addingTimeInterval(1)
        playPendingFolders()
        sidebar?.playTidyDoneMark()
    }

    /// After every sidebar change: a new folder's row may have just appeared.
    func sidebarDidApply() {
        playPendingFolders()
    }

    private func playPendingFolders() {
        guard !pendingFolders.isEmpty else { return }
        guard let deadline = pendingDeadline, deadline > Date() else { pendingFolders = []; return }
        for case let folder as FolderRowView in sidebar?.todayRows ?? [] where pendingFolders.contains(folder.itemID) {
            pendingFolders.remove(folder.itemID)
            typedFolders.append(folder.itemID)
            if animates, TidyNameTyping.play(on: folder) { typingPlayed.append(folder.itemID) }
        }
    }

    // MARK: Layout

    /// Re-routes every thread to where its rows are now (no animation).
    func layoutThreads() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for thread in threads { layout(thread) }
        CATransaction.commit()
    }

    private func layout(_ thread: Strand) {
        thread.shape.frame = bounds
        // Where each tab's thread ends: just left of its icon, at the icon's middle (section coordinates).
        var anchors: [CGPoint] = []
        for case let row as TabRowView in sidebar?.todayRows ?? [] where thread.ids.contains(row.tab.id) && !row.isHidden {
            let face = row.faceRect
            anchors.append(CGPoint(x: row.frame.minX + face.minX + T.iconInset - T.gap, y: row.frame.minY + face.midY))
        }
        anchors.sort { $0.y < $1.y }
        guard anchors.count >= 2, let first = anchors.first, let last = anchors.last else {
            thread.shape.path = nil
            thread.spine = nil
            return
        }
        let x = T.lanes[thread.lane]
        let r = min(T.corner, (last.y - first.y) / 2)
        let spine = CGMutablePath()
        spine.move(to: first)
        spine.addLine(to: CGPoint(x: x + r, y: first.y))
        spine.addQuadCurve(to: CGPoint(x: x, y: first.y + r), control: CGPoint(x: x, y: first.y))
        spine.addLine(to: CGPoint(x: x, y: last.y - r))
        spine.addQuadCurve(to: CGPoint(x: x + r, y: last.y), control: CGPoint(x: x, y: last.y))
        spine.addLine(to: last)
        let path = CGMutablePath()
        path.addPath(spine)
        for anchor in anchors.dropFirst().dropLast() {
            path.move(to: CGPoint(x: x, y: anchor.y))
            path.addLine(to: anchor)
        }
        thread.shape.path = path
        thread.spine = spine
    }

    private func style(_ thread: Strand) {
        thread.shape.strokeColor = (thread.name == nil ? AereTheme.Swatch.inkFaint : AereTheme.Swatch.ink).cgColor(dark: dark)
    }

    private func restyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for thread in threads { style(thread) }
        CATransaction.commit()
    }

    private func updateAccessibility() {
        let named = namedCount
        setAccessibilityValue(threads.isEmpty ? nil : "\(threads.count) found, \(named) named")
    }
}

// MARK: - Typing a new folder's name

/// A new folder's name appears letter by letter behind the red caret (the text cursor Aere's red stands for), which
/// blinks twice and goes. A mask on the row's layer; nothing is redrawn, and the row is final underneath all along.
@MainActor
enum TidyNameTyping {
    typealias T = AereMotion.Timing.TidyThreads
    static let key = "aere.tidyThreads.type"

    /// Seconds the typing of `name` takes.
    static func duration(for name: String) -> TimeInterval {
        min(T.typeMaximum, max(T.typeMinimum, T.typePerLetter * Double(name.count)))
    }

    /// Where the text ends after each letter (0 first), clamped to `width`.
    static func stops(for name: String, font: NSFont, width: CGFloat) -> [CGFloat] {
        var stops: [CGFloat] = [0]
        var prefix = ""
        for letter in name {
            prefix.append(letter)
            stops.append(min(width, ceil((prefix as NSString).size(withAttributes: [.font: font]).width)))
        }
        return stops
    }

    /// Starts the typing; false when it can't (no layer, a typing already running, no name laid out yet).
    @discardableResult
    static func play(on row: FolderRowView) -> Bool {
        row.wantsLayer = true
        row.layoutSubtreeIfNeeded()
        guard let layer = row.layer, layer.mask == nil else { return false }
        let name = row.name
        // The text starts a little inside the label (the cell's padding).
        var frame = row.nameFrame
        let inset = row.nameTextInset
        frame.origin.x += inset
        frame.size.width -= inset
        guard !name.isEmpty, frame.width > 0 else { return false }
        let stops = stops(for: name, font: row.nameFont, width: frame.width)
        let duration = duration(for: name)
        let bounds = layer.bounds
        // Discrete keyframes: one more key time than values (each value holds until the next key time).
        let keyTimes = (0...stops.count).map { NSNumber(value: Double($0) / Double(stops.count)) }

        // The mask: everything left of the name, then the name as far as it is typed; all of the row once typed.
        let mask = ToastMotion.plainLayer()
        mask.frame = bounds
        let shown = ToastMotion.plainLayer()
        shown.backgroundColor = CGColor(gray: 0, alpha: 1)
        shown.anchorPoint = .zero
        shown.position = .zero
        shown.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        mask.addSublayer(shown)
        let widths = stops.dropLast().map { NSNumber(value: Double(frame.minX + $0)) } + [NSNumber(value: Double(bounds.width))]
        let reveal = CAKeyframeAnimation(keyPath: "bounds.size.width")
        reveal.values = widths
        reveal.keyTimes = keyTimes
        reveal.calculationMode = .discrete
        reveal.duration = duration
        ToastMotion.add(reveal, to: shown, key: key, delay: T.typeDelay)
        layer.mask = mask

        // The caret rides the end of the text, then blinks twice. It shows through its own strip of the mask.
        let caret = ToastMotion.plainLayer()
        caret.backgroundColor = AereTheme.Swatch.accent.cgColor(dark: AereTheme.Swatch.isDark(row.effectiveAppearance))
        caret.bounds = CGRect(x: 0, y: 0, width: T.caretWidth, height: min(16, frame.height))
        caret.anchorPoint = CGPoint(x: 0, y: 0.5)
        let caretY = row.isFlipped ? frame.midY : bounds.height - frame.midY
        caret.position = CGPoint(x: frame.minX + stops.last! + 1, y: caretY)
        let strip = ToastMotion.plainLayer()
        strip.backgroundColor = CGColor(gray: 0, alpha: 1)
        strip.bounds = caret.bounds
        strip.anchorPoint = caret.anchorPoint
        strip.position = caret.position
        mask.addSublayer(strip)
        let ride = CAKeyframeAnimation(keyPath: "position.x")
        ride.values = stops.map { NSNumber(value: Double(frame.minX + $0 + 1)) }
        ride.keyTimes = keyTimes
        ride.calculationMode = .discrete
        ride.duration = duration
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        let total = duration + T.caretBlink
        let typed = duration / total, beat = (1 - typed) / 5
        blink.values = [1, 0, 1, 0, 1, 0]
        blink.keyTimes = [0, typed, typed + beat, typed + 2 * beat, typed + 3 * beat, typed + 4 * beat, 1].map { NSNumber(value: $0) }
        blink.calculationMode = .discrete
        blink.duration = total
        caret.opacity = 0
        // The strip is in the mask's coordinates, which are the row layer's (the mask fills it).
        for target in [caret, strip] {
            ToastMotion.add(ride.copy() as! CAKeyframeAnimation, to: target, key: key + ".ride", delay: T.typeDelay)
        }
        ToastMotion.add(blink, to: caret, key: key + ".blink", delay: T.typeDelay, unseenUntilStart: true)
        ToastMotion.addTemporary(caret, to: layer, lifetime: T.typeDelay + duration + T.caretBlink)

        DispatchQueue.main.asyncAfter(deadline: .now() + T.typeDelay + duration + 0.05) { [weak layer, weak mask] in
            MainActor.assumeIsolated {
                guard let layer, let mask, layer.mask === mask else { return }
                layer.mask = nil
            }
        }
        return true
    }
}

// MARK: - The done mark beside "Today"

@MainActor
enum TidyDoneMark {
    typealias T = AereMotion.Timing.TidyThreads
    static let name = "aere.tidyDoneMark"

    /// A red tick writes itself just right of the underline, the Sort Lines sparkle pops beside it, and both fade.
    /// Reduce Motion: they fade in and out, already drawn.
    static func play(in host: CALayer, at origin: CGPoint, dark: Bool, reduced: Bool) {
        let accent = AereTheme.Swatch.accent.cgColor(dark: dark)
        let group = ToastMotion.plainLayer()
        group.name = name
        group.frame = CGRect(x: origin.x, y: origin.y - 10, width: 24, height: 20)
        let tick = ToastMotion.shapeLayer(stroke: accent, width: AereTheme.marker * 0.8)
        tick.frame = group.bounds
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1, y: 10))
        path.addLine(to: CGPoint(x: 5, y: 14.5))
        path.addLine(to: CGPoint(x: 12, y: 4.5))
        tick.path = path
        group.addSublayer(tick)
        let sparkle = ToastMotion.shapeLayer(stroke: nil, fill: accent, width: 0)
        sparkle.position = CGPoint(x: 17, y: 3)
        sparkle.path = ToastMotion.sparklePath(size: 3.4)
        group.addSublayer(sparkle)
        let total = T.markHold + T.markFade
        group.opacity = 0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [reduced ? 0 : 1, 1, 1, 0]
        fade.keyTimes = [0, NSNumber(value: (reduced ? AereMotion.reducedMaximum : 0.01) / total),
                         NSNumber(value: T.markHold / total), 1]
        fade.duration = total
        ToastMotion.add(fade, to: group, key: name + ".fade")
        if !reduced {
            ToastMotion.draw(tick, delay: 0, duration: T.tick, timing: ToastMotion.easeOut, key: name + ".tick")
            let pop = ToastMotion.spring("transform.scale", from: 0, to: 1, zeta: 0.5, omega: 26, duration: 0.45)
            ToastMotion.add(pop, to: sparkle, key: name + ".pop", delay: T.tick * 0.75)
        }
        ToastMotion.addTemporary(group, to: host, lifetime: total)
    }
}
