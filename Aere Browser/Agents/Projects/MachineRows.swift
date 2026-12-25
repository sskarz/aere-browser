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

/// A small chevron that turns as what it stands for opens and closes. (Drawn, not a shape layer: pictures of rows have it, too.)
final class InkChevronView: FlippedDrawnView {
    enum Way { case down, right, up }

    static let side: CGFloat = 14
    private let seed: Int
    let rest: CGFloat

    init(_ way: Way, seed: Int) {
        rest = switch way { case .down: 0; case .right: -.pi / 2; case .up: .pi }
        self.seed = seed
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// How far it is turned on screen now.
    var angle: CGFloat { rest + (InkSettle.turned(self)) }

    func turn(from angle: CGFloat, in run: InkSettle) { run.turn(self, by: angle - rest) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.rotate(by: rest)
        let path = CGMutablePath()
        ScribblePen.stroke(path, CGPoint(x: -4, y: -2), CGPoint(x: 0, y: 2), seed: seed)
        ScribblePen.stroke(path, CGPoint(x: 0, y: 2), CGPoint(x: 4, y: -2), seed: seed &+ 1)
        ctx.addPath(path)
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

// MARK: - The curtain

/// Rows that go or come together don't fade one over the other: what stands under them closes over them like a curtain, or
/// uncovers them. Before the change `begin`, after it (laid out) `settle`. Reduce Motion: there is none, rows only fade.
///
/// Only what is in sight counts: of a part of a thousand rows the edge goes as far as the list is high, and what stands under it goes
/// along (`way`), not the whole distance.
@MainActor
final class MachineCurtain {
    private struct Roll {
        let picture: InkPicture
        /// What is pictured.
        let rect: NSRect
        /// Where the part starts.
        let top: CGFloat
        let opening: InkGhostView
        /// How much of it opens out of sight.
        let past: CGFloat
    }

    private var rolls: [MachinePart: Roll] = [:]
    private var run: InkSettle?
    private var next: InkSettle?
    /// What this change moves: from where, and the picture of what closes (`top`: where the part starts, maybe above what is in sight).
    private var starts: [MachinePart: InkSettle.Place] = [:]
    private var closing: [MachinePart: (picture: InkPicture, rect: NSRect, top: CGFloat, above: CGFloat)] = [:]
    /// The parts that closed: how high they were (0: closing already), and how much of that was in sight and above it.
    private var closed: [(top: CGFloat, height: CGFloat, seen: CGFloat, above: CGFloat)] = []
    private(set) var moving: Set<MachinePart> = []

    /// Whether a row of `part` is behind the curtain in this change.
    func covers(_ part: MachinePart?) -> Bool { part.map { moving.contains($0) || moving.contains(.body($0.machine)) } ?? false }

    /// Something opens that is longer than what is in sight.
    var opensPastView: Bool { run?.isFinished == false && rolls.values.contains { $0.past > 0.5 } }

    /// The parts of `was` that aren't there after the change, without those inside another.
    static func gone(_ was: [MachinePart: NSRect], will: Set<MachinePart>) -> [NSRect] {
        was.filter { part, _ in !will.contains(part) && (part == .body(part.machine) || will.contains(.body(part.machine))) }.map(\.value)
    }

    /// The list changes at once.
    func finish() {
        run?.finish()
        (rolls, moving) = ([:], [])
    }

    /// `was`: the parts that are open, and where; `will`: those that are after the change; `seen`: what of `host` is in sight.
    func begin(in host: NSView, was: [MachinePart: NSRect], will: Set<MachinePart>, seen: NSRect) {
        (starts, closing, closed, moving, next) = ([:], [:], [], [], nil)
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
            if let whole = was[part] {
                let rect = whole.intersection(seen), above = min(whole.height, max(0, seen.minY - whole.minY))
                closed.append((whole.minY, whole.height, rect.height, above))
                if rect.height >= 1, let picture = InkPicture(of: host, rect: rect) { closing[part] = (picture, rect, whole.minY, above) }
            } else if let roll = going[part] {
                closing[part] = (roll.picture, roll.rect, roll.top, 0)
                closed.append((roll.top, 0, roll.rect.height, 0))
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
                roll(part, shut.picture, shut.rect, top: shut.top, above: shut.above, opens: false, in: host, next)
            } else if let whole = now[part], case let rect = whole.intersection(seen), rect.height >= 1, let picture = InkPicture(of: host, rect: rect) {
                let rows = views(part)
                rows.forEach { $0.alphaValue = 0 }
                next.then { rows.forEach { $0.alphaValue = 1 } }
                roll(part, picture, rect, top: rect.minY, past: whole.height - rect.height, opens: true, in: host, next)
            }
        }
        (starts, closing, self.next) = ([:], [:], nil)
        run = next
        next.start()
    }

    /// How far from its new `frame` a view that was at `place` starts and ends, after `settle`: with the edge of what opens or
    /// closes over it.
    func way(from place: InkSettle.Place, to frame: NSRect) -> (from: CGFloat, to: CGFloat) {
        let shut = closed.filter { $0.top < place.frame.minY - 0.5 }, way = place.shown.minY - frame.minY - shut.reduce(0) { $0 + $1.above }
        // (Out of sight, all of it.)
        let past = rolls.values.filter { $0.top < frame.minY - 0.5 }.reduce(0) { $0 + $1.past }
        // (What else went or came, a name for one, counts whole.)
        let elsewhere = place.frame.minY - frame.minY - shut.reduce(0) { $0 + $1.height }
        return (shut.isEmpty ? way : min(way, shut.reduce(0) { $0 + $1.seen } + elsewhere), -past)
    }

    /// The picture stands still behind an opening whose lower edge goes with what stands under it. (A part that closes and began
    /// above what is in sight: the list goes back by that much, `ProjectSectionView.takeCutAbove`, so it closes at its top.)
    private func roll(_ part: MachinePart, _ picture: InkPicture, _ rect: NSRect, top: CGFloat, above: CGFloat = 0, past: CGFloat = 0, opens: Bool, in host: NSView, _ run: InkSettle) {
        let open = NSRect(x: rect.minX, y: top, width: rect.width, height: rect.height), shut = open.offsetBy(dx: 0, dy: -rect.height)
        let opening = InkGhostView(opening: opens ? open : shut)
        guard let ghost = picture.ghost(rect, frame: NSRect(x: 0, y: opens ? 0 : rect.height, width: rect.width, height: rect.height)) else { return }
        opening.addSubview(ghost)
        host.addSubview(opening, positioned: .below, relativeTo: host.subviews.first)
        // (On from where the edge is, also when more or less of it is pictured now.)
        let place = starts[part], edge = place.map { $0.shown.maxY - above - rect.height }
        let from = min(max(edge ?? (opens ? shut.minY : open.minY), shut.minY), open.minY)
        let shift = from - opening.frame.minY, speed = place?.speed.dy ?? 0
        run.keep(opening)
        run.glide(opening, by: CGVector(dx: 0, dy: shift), speed: CGVector(dx: 0, dy: speed))
        run.glide(ghost, by: CGVector(dx: 0, dy: -shift), speed: CGVector(dx: 0, dy: -speed))
        rolls[part] = Roll(picture: picture, rect: rect, top: top, opening: opening, past: past)
    }
}
