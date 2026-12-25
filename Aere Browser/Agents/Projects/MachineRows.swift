//
//  MachineRows.swift
//  Aere Browser
//
//  (Your Machines, 2026-12-24, docs/features/your-machines.md) What shows on the Agents side that projects and chats are on a
//  machine: the ink line down its rows, the chevron beside its name, and the curtain its rows close and open behind.
//

import AppKit
import Foundation
import QuartzCore
import SwiftUI

// MARK: - What is folded

/// The machines whose rows are folded away on the Agents side, in every window and after a relaunch.
@MainActor
enum MachineFolds {
    static let key = "aere.machines.folded"
    /// This Mac, which has no id among the others.
    static let thisMac = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    private static var ids: [String] { AereSettings.shared.defaults.stringArray(forKey: key) ?? [] }

    static func contains(_ machine: UUID) -> Bool { ids.contains(machine.uuidString) }

    /// False: it was so already.
    @discardableResult
    static func set(_ machine: UUID, folded: Bool) -> Bool {
        guard contains(machine) != folded else { return false }
        // Machines that were removed go from the list with the next change.
        let known = Set(([thisMac] + RemoteMachines.shared.list.map(\.id)).map(\.uuidString))
        AereSettings.shared.defaults.set(ids.filter { $0 != machine.uuidString && known.contains($0) } + (folded ? [machine.uuidString] : []), forKey: key)
        return true
    }

    /// Something was opened or started there: it is to be seen.
    static func unfold(_ machine: UUID) {
        if set(machine, folded: false) { ProjectSpaces.changed() }
    }
}

/// Rows under a machine's name that come and go together.
enum MachinePart: Hashable {
    /// All of them.
    case body(UUID)
    /// The chats behind "Show more".
    case rest(UUID)

    var machine: UUID {
        switch self {
        case .body(let id), .rest(let id): id
        }
    }
}

// MARK: - The line

/// The piece of a machine's line beside one of its rows. The pieces meet, so the line is as long as the rows are, also while
/// they move. Dashed: that machine can't be reached now.
final class MachineLineView: FlippedDrawnView {
    /// Under the middle of the machine's picture.
    static let x: CGFloat = 17
    /// How far its rows stand in.
    static let indent: CGFloat = 21

    private let bend: CGFloat
    private let isDashed: Bool
    /// How far above the row it starts, and whether the line ends beside it.
    private var gap: CGFloat = 0, isLast = false

    init(seed: Int, isDashed: Bool) {
        bend = ScribblePen.jitter(seed, 3) * 0.9
        self.isDashed = isDashed
        super.init(frame: .zero)
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Beside the row whose top is at `y`. (A point longer than the way to the next one: no seam shows while they move.)
    func stand(at y: CGFloat, gap: CGFloat, isLast: Bool) {
        if self.gap != gap || self.isLast != isLast { needsDisplay = true }
        (self.gap, self.isLast) = (gap, isLast)
        frame = NSRect(x: 0, y: y - gap, width: Self.indent, height: gap + ProjectSectionView.rowStep + 1)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let step = ProjectSectionView.rowStep, end = isLast ? gap + step - 4 : bounds.height
        // Both ends stand straight at `x`, whatever the pieces next to this one do.
        let points = stride(from: 0, through: end + 3, by: 4).map { y -> CGPoint in
            let y = min(y, end), part = max(0, y - gap) / step
            return CGPoint(x: Self.x + bend * pow(sin(.pi * min(1, part)), 2), y: y)
        }
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.thread.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(1.9)
        ctx.setLineCap(isLast || isDashed ? .round : .butt)
        // (Four to a row, from the middle of a gap to the middle of a gap.)
        let dash = step / 4
        if isDashed { ctx.setLineDash(phase: (5.5 - gap + 10 * dash).truncatingRemainder(dividingBy: dash), lengths: [2.5, dash - 2.5]) }
        ctx.strokePath()
    }
}

// MARK: - The chevron

/// A small chevron that turns as what it stands for opens and closes.
final class InkChevronView: FlippedDrawnView {
    enum Way { case down, right, up }

    static let side: CGFloat = 14
    private let mark = ToastMotion.shapeLayer(stroke: nil, width: 1.6)
    let rest: CGFloat

    init(_ way: Way, seed: Int) {
        rest = switch way { case .down: 0; case .right: -.pi / 2; case .up: .pi }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        let path = CGMutablePath()
        ScribblePen.stroke(path, CGPoint(x: -4, y: -2), CGPoint(x: 0, y: 2), seed: seed)
        ScribblePen.stroke(path, CGPoint(x: 0, y: 2), CGPoint(x: 4, y: -2), seed: seed &+ 1)
        mark.path = path
        mark.transform = CATransform3DMakeRotation(rest, 0, 0, 1)
        layer?.addSublayer(mark)
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// How far it is turned on screen now.
    var angle: CGFloat {
        guard mark.animation(forKey: InkSettle.turnKey) != nil, let shown = mark.presentation()?.value(forKeyPath: "transform.rotation.z") as? NSNumber else { return rest }
        return CGFloat(shown.doubleValue)
    }

    func turn(from angle: CGFloat, in run: InkSettle) { run.turn(mark, from: angle, to: rest) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        mark.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() { mark.strokeColor = AereTheme.Swatch.inkSecondary.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)) }
}

// MARK: - The curtain

/// Rows that go or come together don't fade one over the other: what stands under them closes over them like a curtain, or
/// uncovers them. Before the change `begin`, after it (laid out) `settle`. Reduce Motion: there is none, rows only fade.
@MainActor
final class MachineCurtain {
    private struct Roll {
        let picture: InkPicture
        let rect: NSRect
        let opening: InkGhostView
    }

    private var rolls: [MachinePart: Roll] = [:]
    private var run: InkSettle?
    private var next: InkSettle?
    /// What this change moves: from where, and the picture of what closes.
    private var starts: [MachinePart: InkSettle.Place] = [:]
    private var closing: [MachinePart: (picture: InkPicture, rect: NSRect)] = [:]
    private(set) var moving: Set<MachinePart> = []

    /// Whether a row of `part` is behind the curtain in this change.
    func covers(_ part: MachinePart?) -> Bool { part.map { moving.contains($0) || moving.contains(.body($0.machine)) } ?? false }

    /// The list changes at once.
    func finish() {
        run?.finish()
        (rolls, moving) = ([:], [])
    }

    /// `was`: the parts that are open, and where; `will`: those that are after the change; `seen`: what of `host` is in sight.
    func begin(in host: NSView, was: [MachinePart: NSRect], will: Set<MachinePart>, seen: NSRect) {
        (starts, closing, moving, next) = ([:], [:], [], nil)
        let going = run?.isFinished == false ? rolls : [:]
        guard !going.isEmpty || Set(was.keys) != will else { return }
        let places = going.mapValues { InkSettle.place(of: $0.opening) }
        // (Its rows are there again: they are pictured below.)
        run?.finish()
        rolls = [:]
        guard let next = InkSettle(in: host), !next.reduced else { return }
        var parts = Set(was.keys).symmetricDifference(will).union(going.keys)
        parts = parts.filter { $0 == .body($0.machine) || !parts.contains(.body($0.machine)) }
        for part in parts where !will.contains(part) {
            if let rect = was[part]?.intersection(seen), rect.height >= 1, let picture = InkPicture(of: host, rect: rect) {
                closing[part] = (picture, rect)
            } else if was[part] == nil, let roll = going[part] {
                closing[part] = (roll.picture, roll.rect)
            }
        }
        self.next = next
        moving = parts
        starts = places
    }

    /// `now`: the parts that are open, and where; `views`: the rows of one, in `host`.
    func settle(in host: NSView, now: [MachinePart: NSRect], seen: NSRect, views: (MachinePart) -> [NSView]) {
        guard let next else { return }
        for part in moving {
            if let shut = closing[part] {
                roll(part, shut.picture, shut.rect, opens: false, in: host, next)
            } else if let rect = now[part]?.intersection(seen), rect.height >= 1, let picture = InkPicture(of: host, rect: rect) {
                let rows = views(part)
                rows.forEach { $0.alphaValue = 0 }
                next.then { rows.forEach { $0.alphaValue = 1 } }
                roll(part, picture, rect, opens: true, in: host, next)
            }
        }
        (starts, closing, self.next) = ([:], [:], nil)
        run = next
        next.start()
    }

    /// The picture stands still behind an opening whose lower edge goes with what stands under it.
    private func roll(_ part: MachinePart, _ picture: InkPicture, _ rect: NSRect, opens: Bool, in host: NSView, _ run: InkSettle) {
        let shut = rect.offsetBy(dx: 0, dy: -rect.height), opening = InkGhostView(opening: opens ? rect : shut)
        guard let ghost = picture.ghost(rect, frame: NSRect(x: 0, y: opens ? 0 : rect.height, width: rect.width, height: rect.height)) else { return }
        opening.addSubview(ghost)
        host.addSubview(opening, positioned: .below, relativeTo: host.subviews.first)
        let place = starts[part], from = min(max(place?.shown.minY ?? (opens ? shut.minY : rect.minY), shut.minY), rect.minY)
        let shift = from - opening.frame.minY, speed = place?.speed.dy ?? 0
        run.keep(opening)
        run.glide(opening, by: CGVector(dx: 0, dy: shift), speed: CGVector(dx: 0, dy: speed))
        run.glide(ghost, by: CGVector(dx: 0, dy: -shift), speed: CGVector(dx: 0, dy: -speed))
        rolls[part] = Roll(picture: picture, rect: rect, opening: opening)
    }
}
