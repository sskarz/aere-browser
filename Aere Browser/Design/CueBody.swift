//
//  CueBody.swift
//  Aere Browser, Aere Agents (iPhone)
//
//  (2026-12-27, docs/features/cue-mascot.md) Cue's body: a sheet of paper that leans, bends, is squashed, turns over and folds an
//  ear, and eyes that say what he feels. Numbers only, on springs; `CueLayers` draws it and `CuePlay` moves it. Shared by the Mac
//  and the iPhone, in the units of the app's icon (`CueArt`): x from the middle of the card, y down from its top edge.
//

import CoreGraphics
import Foundation

/// What he shows while nothing else is going on.
struct CueFace: Equatable {
    /// He has no mouth: his eyes say it.
    enum Eyes: String, CaseIterable {
        case open, wide, flat, sad, tired, puzzled
        /// These are lines, not eyes.
        case shut, happy, squeezed, dizzy

        var isLine: Bool { [.shut, .happy, .squeezed, .dizzy].contains(self) }
        /// How far the lids are down, and how they slant (below 0: up in the middle, as a sad face).
        fileprivate var lids: CGFloat { switch self { case .flat: 0.55; case .sad: 0.46; case .tired: 0.74; default: 0 } }
        fileprivate var slant: CGFloat { self == .sad ? -0.66 : 0 }
    }

    /// The red mark at his corner.
    enum Mark { case bang, question }

    var eyes = Eyes.open
    /// How far he leans (degrees).
    var tilt: CGFloat = -6
    /// How far he hangs over (radians).
    var bend: CGFloat = 0
    /// How tall he makes himself: 1 is all of him.
    var squash: CGFloat = 1
    /// The red check on his card: something is done.
    var isStamped = false
    var mark: Mark?
    /// Words stand on his card.
    var hasWords = false
    /// A cloud beside him: he thinks.
    var thinks = false
    /// Sound comes to him from both sides.
    var hears = false
    /// The ink of his red line has run out.
    var isDry = false
    /// He isn't really here.
    var isPale = false
}

final class CueBody {
    enum Feel {
        /// He comes up, ducks, leans, and a mark lands on him: well past its place and back. A lid. What hangs from a finger. A sheet that
        /// bends, or hangs over. What is squashed. What slides along the edge.
        case hop, quiet, soft, eyes, lid, swing, bend, limp, squash, slide

        var numbers: (damping: Double, omega: Double) {
            switch self {
            case .hop: (0.5, 21)
            case .quiet: (0.86, 24)
            case .soft: (1, 9)
            case .eyes: (0.8, 26)
            case .lid: (1, 48)
            case .swing: (0.24, 10)
            case .bend: (0.2, 13)
            case .limp: (0.42, 8)
            case .squash: (0.26, 25)
            case .slide: (0.7, 13)
            }
        }
    }

    struct Spring {
        var value: CGFloat
        var target: CGFloat
        var speed: CGFloat = 0
        var feel: Feel

        init(_ value: CGFloat, _ feel: Feel) { (self.value, target, self.feel) = (value, value, feel) }

        var isStill: Bool { value == target && speed == 0 }

        mutating func set(_ value: CGFloat) { (self.value, target, speed) = (value, value, 0) }

        mutating func step(_ dt: TimeInterval) {
            guard !isStill else { return }
            let (damping, omega) = feel.numbers
            var left = min(dt, 0.064)
            while left > 1e-6 {
                let part = min(left, 0.004)
                speed += CGFloat((omega * omega * Double(target - value) - 2 * damping * omega * Double(speed)) * part)
                value += speed * CGFloat(part)
                left -= part
            }
            if abs(target - value) < 1e-3, abs(speed) < 1e-2 { set(target) }
        }
    }

    /// Everything of him that moves. `turn`: radians, half a turn shows his back. `lid`: 1 is open. `odd`: one eye larger than the other.
    enum Part: Int, CaseIterable {
        case tilt, bend, squash, turn, ear, lookX, lookY, lid, cap, slant, big, odd, stamp, mark, ink, pale, words, cloud, hear
    }

    private var springs: [Spring] = Part.allCases.map { part in
        switch part {
        case .tilt: Spring(CueFace().tilt, .hop)
        case .bend: Spring(0, .bend)
        case .squash: Spring(1, .squash)
        case .lookX, .lookY: Spring(0, .eyes)
        case .lid: Spring(1, .lid)
        case .big: Spring(1, .hop)
        case .ear, .odd, .stamp, .mark, .cloud: Spring(0, .hop)
        case .ink: Spring(1, .soft)
        case .turn, .cap, .slant, .pale, .words, .hear: Spring(0, .quiet)
        }
    }

    /// Changes are there at once (no motion, or Reduce Motion).
    var snaps = false
    private(set) var eyes = CueFace.Eyes.open
    var badge = CueFace.Mark.bang

    subscript(part: Part) -> CGFloat { springs[part.rawValue].value }
    func target(_ part: Part) -> CGFloat { springs[part.rawValue].target }
    var isStill: Bool { springs.allSatisfy(\.isStill) }

    func go(_ part: Part, to value: CGFloat, _ feel: Feel? = nil) {
        if let feel { springs[part.rawValue].feel = feel }
        if snaps { springs[part.rawValue].set(value) } else { springs[part.rawValue].target = value }
    }

    func set(_ part: Part, to value: CGFloat) { springs[part.rawValue].set(value) }
    /// A push: it goes off and comes back.
    func kick(_ part: Part, _ speed: CGFloat) { if !snaps { springs[part.rawValue].speed += speed } }

    func step(_ dt: TimeInterval) { for index in springs.indices { springs[index].step(dt) } }

    /// Everything is where it is going.
    func settle() { for index in springs.indices { springs[index].set(springs[index].target) } }

    func show(_ new: CueFace.Eyes) {
        eyes = new
        go(.lid, to: new.isLine ? 0 : 1)
        go(.cap, to: new.lids)
        go(.slant, to: new.slant)
        go(.big, to: new == .wide ? 1.2 : 1)
        go(.odd, to: new == .puzzled ? 1 : 0)
    }

    func look(_ x: CGFloat, _ y: CGFloat) {
        go(.lookX, to: min(1, max(-1, x)))
        go(.lookY, to: min(1, max(-1, y)))
    }

    // MARK: Where the card is

    /// The point he leans round is this far over his foot.
    private static let pivot = CueArt.size.height - CueArt.pivotY

    /// How the card stands now. A bent card lies along an arc, so it stays as long as it is.
    struct Stand {
        private let height: CGFloat, wide: CGFloat, facing: CGFloat, bend: CGFloat, lean: CGFloat
        /// How wide and high things on it look.
        let scale: CGPoint
        /// He turns his back.
        var isBack: Bool { facing < 0 }
        /// 0 while he is seen from the side, to 1.
        var front: CGFloat { max(0, facing) }

        fileprivate init(_ body: CueBody) {
            let squash = min(1.6, max(0.3, body[.squash]))
            wide = 1 + (1 - squash) * 0.7
            facing = cos(body[.turn])
            height = CueArt.size.height * squash
            bend = body[.bend]
            lean = body[.tilt] * .pi / 180
            scale = CGPoint(x: wide * max(0.05, abs(facing)), y: squash)
        }

        /// A point of the card.
        func callAsFunction(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let across = x * wide * (abs(facing) < 0.05 ? 0.05 : facing), along = (CueArt.size.height - y) / CueArt.size.height, angle = bend * along
            var at: CGPoint
            if abs(bend) < 0.02 {
                at = CGPoint(x: bend * along * along * height / 2, y: -height * along)
            } else {
                let radius = height / bend
                at = CGPoint(x: radius * (1 - cos(angle)), y: -radius * sin(angle))
            }
            at.x += across * cos(angle)
            at.y += across * sin(angle) + CueBody.pivot
            return CGPoint(x: at.x * cos(lean) - at.y * sin(lean), y: at.x * sin(lean) + at.y * cos(lean) + CueArt.pivotY)
        }

        /// How a thing at this height is turned (radians).
        func angle(_ y: CGFloat) -> CGFloat { lean + bend * (CueArt.size.height - y) / CueArt.size.height }
    }

    var stand: Stand { Stand(self) }

    /// The point of the card under a point of the drawing (near enough: without the bend).
    func under(_ point: CGPoint) -> CGPoint {
        let lean = -self[.tilt] * .pi / 180, x = point.x, y = point.y - CueArt.pivotY
        return CGPoint(x: min(CueArt.size.width / 2, max(-CueArt.size.width / 2, x * cos(lean) - y * sin(lean))),
                       y: min(CueArt.size.height, max(0, x * sin(lean) + y * cos(lean) + CueArt.pivotY)))
    }

    /// What he hears, on one side of him (-1 or 1).
    func soundLine(_ stand: Stand, _ side: CGFloat) -> (from: CGPoint, by: CGPoint, to: CGPoint) {
        let x = side * (CueArt.size.width / 2 + 9)
        return (stand(x, 31), stand(x + side * 9, 48), stand(x, 65))
    }

    // MARK: His lines

    /// How much of his corner folds down as an ear.
    static let ear: CGFloat = 27

    private static func corner(_ x: CGFloat, _ y: CGFloat, from degrees: CGFloat) -> [CGPoint] {
        (0...8).map { step in
            let angle = (degrees + 11.25 * CGFloat(step)) * .pi / 180
            return CGPoint(x: x + CueArt.radius * cos(angle), y: y + CueArt.radius * sin(angle))
        }
    }

    private static func between(_ a: CGPoint, _ b: CGPoint, _ count: Int) -> [CGPoint] {
        (1...count).map { step in
            let part = CGFloat(step) / CGFloat(count + 1)
            return CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part)
        }
    }

    /// Round the card from its top left corner, close enough together to bend.
    private static let sides: [CGPoint] = {
        let w = CueArt.size.width / 2, h = CueArt.size.height, r = CueArt.radius
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        return between(at(-w + r, 0), at(w - r, 0), 3) + corner(w - r, r, from: 270) + between(at(w, r), at(w, h - r), 8) + corner(w - r, h - r, from: 0)
            + between(at(w - r, h), at(-w + r, h), 3) + corner(-w + r, h - r, from: 90) + between(at(-w, h - r), at(-w, r), 8)
    }()
    private static let whole = sides + corner(-CueArt.size.width / 2 + CueArt.radius, CueArt.radius, from: 180)
    private static let folded: [CGPoint] = {
        let left = -CueArt.size.width / 2
        return [CGPoint(x: left + ear, y: 0)] + sides.filter { !($0.x < left + ear + 1 && $0.y < 1) && !($0.x < left + 1 && $0.y < ear) } + [CGPoint(x: left, y: ear)]
    }()

    private var isEared: Bool { self[.ear] > 0.02 && cos(self[.turn]) >= 0 }

    /// The card as it stands, all round.
    func outline(_ stand: Stand) -> [CGPoint] { (isEared ? Self.folded : Self.whole).map { stand($0.x, $0.y) } }

    /// The corner that is folded down.
    func earLine(_ stand: Stand) -> [CGPoint] {
        guard isEared else { return [] }
        let left = -CueArt.size.width / 2, fold = min(1.15, self[.ear])
        return [stand(left + Self.ear, 0), stand(left + Self.ear * fold, Self.ear * fold), stand(left, Self.ear)]
    }

    /// The red line, as far as its ink goes.
    func ruleLine(_ stand: Stand) -> [CGPoint] {
        let ink = min(1, max(0, self[.ink]))
        guard ink > 0.02, !stand.isBack else { return [] }
        let start = isEared ? -CueArt.size.width / 2 + Self.ear - 16 : -37.5, end = start + (37.5 - start) * ink
        return (0...6).map { stand(start + (end - start) * CGFloat($0) / 6, CueArt.ruleY) }
    }

    /// What he writes: short words, so that it doesn't read as a mouth. On his back is what he wrote before.
    func wordLines(_ stand: Stand) -> [[CGPoint]] {
        let rows: [(y: CGFloat, words: [ClosedRange<Int>])] = stand.isBack
            ? [(26, [0...16, 23...41, 48...58]), (42, [0...41, 48...58]), (58, [0...24, 31...44]), (74, [0...13, 20...33, 40...52])]
            : self[.words] > 0.02 ? [(69, [0...13, 20...33, 40...52]), (82, [0...21, 28...39])] : []
        return rows.flatMap { row in
            row.words.map { word in word.map { stand(-26 + CGFloat($0), row.y + 2 * sin(CGFloat($0) / 9 * 2 * .pi)) } }
        }
    }
}
