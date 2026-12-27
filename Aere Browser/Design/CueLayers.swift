//
//  CueLayers.swift
//  Aere Browser, Aere Agents (iPhone)
//
//  (2026-12-27, docs/features/cue-mascot.md) Cue drawn: a `CueBody` as shape layers, in his own units, and what flies off him. The
//  layers keep the last drawing, so he is drawn again only when something of him moves. What goes on for long (he reads, he thinks)
//  is a `Loop`: an animation the render server runs on its own, on top of how he stands.
//

import CoreGraphics
import Foundation
import QuartzCore

final class CueLayers {
    struct Inks {
        var ink: CGColor
        var paper: CGColor
        var red: CGColor
        /// Per point.
        var pixels: CGFloat
        /// Fills a shape as the shadow of Aere's cards (nil: he casts none). In points.
        var shadow: ((CGContext, CGPath) -> Void)?
    }

    /// What goes on by itself until it is told to stop. His eyes go on from `restingLook`.
    enum Loop {
        /// Sways, half asleep.
        case sway
        /// Writes down what he hears.
        case hear
        /// Turns round, thinking (the voice helper, too small for a cloud).
        case turn
        /// Blinks now and then.
        case blink
        /// His eyes follow a pen that runs left and right (`penPeriod`).
        case followPen
        /// He reads line by line.
        case read
        /// He looks about, and the dots in the cloud hop.
        case think
        /// He writes his card full, once.
        case write

        /// (Nil: wherever he looks.)
        var restingLook: CGPoint? {
            switch self {
            case .followPen: CGPoint(x: 0, y: 0.85)
            case .read: CGPoint(x: 0, y: -0.5)
            case .think: CGPoint(x: 0.4, y: -0.85)
            case .write: CGPoint(x: 0, y: 0.95)
            case .sway, .hear, .turn, .blink: nil
            }
        }
    }

    /// One run of the pen along an edge and back.
    static let penPeriod: TimeInterval = 3.9
    /// Where on its way the pen is now: one clock for the pen and the eyes that follow it.
    static var penOffset: TimeInterval { CACurrentMediaTime().truncatingRemainder(dividingBy: penPeriod) }
    static let blinkLength: TimeInterval = 0.17
    static let writeLength: TimeInterval = 4

    /// All of him.
    let root = CALayer()
    private let swaying = CALayer()
    private let card = CALayer()
    private let shadow = CALayer()
    private let sheet = CAShapeLayer()
    private let rule = CueLayers.line(CueArt.ruleWidth, cap: .butt)
    private let border = CueLayers.line(CueArt.outline)
    private let ear = CueLayers.line(5.2)
    private let words = CueLayers.line(3.6)
    private let sounds = [CueLayers.line(4.2), CueLayers.line(4.2)]
    private let cloud = CALayer()
    private let puffs = CAShapeLayer()
    private let dots = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
    private let eyes = [Eye(), Eye()]
    private let stamp = CueLayers.line(5)
    private let check = CueLayers.line(5)
    private let badge = CueLayers.line(5)
    private let badgeMark = CueLayers.line(5.5)

    private struct Eye {
        let place = CALayer(), open = CALayer(), ball = CAShapeLayer(), glint = CAShapeLayer(), lid = CAShapeLayer()
        let lidLine = CueLayers.line(4.6), shut = CueLayers.line(5)
    }

    var inks: Inks? { didSet { drawn = nil } }
    /// What the card looked like when it was drawn last.
    private var drawn: (outline: [CGPoint], scale: CGFloat)?

    private static func line(_ width: CGFloat, cap: CAShapeLayerLineCap = .round) -> CAShapeLayer {
        let line = CAShapeLayer()
        (line.fillColor, line.lineWidth, line.lineCap, line.lineJoin) = (nil, width, cap, .round)
        return line
    }

    init() {
        root.addSublayer(swaying)
        // (He leans and turns round this point.)
        swaying.position = CGPoint(x: 0, y: CueArt.pivotY)
        card.position = CGPoint(x: 0, y: -CueArt.pivotY)
        swaying.addSublayer(card)
        puffs.path = CueArt.cloud
        puffs.lineWidth = 4.5
        puffs.lineJoin = .round
        cloud.addSublayer(puffs)
        for (index, dot) in dots.enumerated() {
            dot.path = CueArt.ellipse(CGSize(width: 3.4, height: 3.4))
            dot.position = CGPoint(x: -9 + 11 * CGFloat(index), y: -8)
            cloud.addSublayer(dot)
        }
        for layer in [sounds[0], sounds[1], cloud, shadow, sheet, rule, words, border, ear] { card.addSublayer(layer) }
        for eye in eyes {
            eye.ball.path = CueArt.ellipse(CueArt.eye)
            eye.glint.path = CueArt.ellipse(CGSize(width: CueArt.glint, height: CueArt.glint))
            eye.open.addSublayer(eye.ball)
            eye.open.addSublayer(eye.glint)
            for layer in [eye.open, eye.lid, eye.lidLine, eye.shut] { eye.place.addSublayer(layer) }
            card.addSublayer(eye.place)
        }
        stamp.path = CueArt.ellipse(CGSize(width: 17, height: 17))
        check.path = CueArt.check
        stamp.addSublayer(check)
        badge.path = CueArt.ellipse(CGSize(width: 16, height: 16))
        badge.addSublayer(badgeMark)
        card.addSublayer(stamp)
        card.addSublayer(badge)
    }

    // MARK: Drawing

    private func color() {
        guard let inks else { return }
        for fills in [sheet, puffs, ear, stamp] + eyes.flatMap({ [$0.glint, $0.lid] }) { fills.fillColor = inks.paper }
        for fills in dots + eyes.map(\.ball) { fills.fillColor = inks.ink }
        for strokes in [border, ear, puffs] + eyes.flatMap({ [$0.lidLine, $0.shut] }) { strokes.strokeColor = inks.ink }
        words.strokeColor = inks.ink.copy(alpha: 0.6)
        for strokes in [rule, stamp, check] + sounds { strokes.strokeColor = inks.red }
        (badge.fillColor, badge.strokeColor, badgeMark.strokeColor) = (inks.red, inks.paper, inks.paper)
        func sharpen(_ layer: CALayer) {
            if layer !== shadow, layer.contentsScale != inks.pixels { layer.contentsScale = inks.pixels }
            layer.sublayers?.forEach(sharpen)
        }
        sharpen(root)
    }

    /// `scale`: of the icon's size, on screen. `now`: his clock (what is dizzy goes round).
    func draw(_ body: CueBody, scale: CGFloat, now: TimeInterval) {
        guard inks != nil, scale > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if drawn == nil { color() }
        let stand = body.stand, outline = body.outline(stand)
        if drawn.map({ $0.outline != outline || $0.scale != scale }) ?? true {
            drawn = (outline, scale)
            let path = Self.path(outline, closed: true)
            sheet.path = path
            border.path = path
            drawShadow(outline, isBack: stand.isBack, scale)
        }
        Self.put(Self.path(body.earLine(stand), closed: true), in: ear)
        Self.put(Self.path(body.ruleLine(stand)), in: rule)
        let lines = CGMutablePath()
        for word in body.wordLines(stand) { lines.addLines(between: word) }
        Self.put(lines, in: words)
        words.opacity = stand.isBack ? 1 : Float(min(1, max(0, body[.words])))
        for (index, eye) in eyes.enumerated() { draw(eye, side: index == 0 ? -1 : 1, body, stand, now) }

        // What is on the card turns away with it.
        let front = min(1, stand.front * 1.4)
        place(stamp, CueArt.stampPoint, turned: -8 * .pi / 180, size: body[.stamp] * front, stand)
        badgeMark.path = body.badge == .bang ? CueArt.bang : CueArt.question
        place(badge, CueArt.markPoint, turned: 0, size: body[.mark] * front, stand)
        let puffed = body[.cloud]
        cloud.isHidden = puffed < 0.02
        if puffed >= 0.02 {
            cloud.position = stand(CueArt.cloudPoint.x, CueArt.cloudPoint.y)
            cloud.transform = Self.flat(puffed, puffed)
        }
        let hears = min(1, max(0, body[.hear]))
        for (sound, side) in zip(sounds, [CGFloat(-1), 1]) {
            sound.isHidden = hears < 0.02
            guard hears >= 0.02 else { continue }
            let arc = body.soundLine(stand, side), path = CGMutablePath()
            path.move(to: arc.from)
            path.addQuadCurve(to: arc.to, control: arc.by)
            sound.path = path
            sound.opacity = Float(hears)
        }
        root.opacity = Float(1 - 0.5 * min(1, max(0, body[.pale])))
    }

    private func place(_ layer: CALayer, _ point: CGPoint, turned: CGFloat, size: CGFloat, _ stand: CueBody.Stand) {
        layer.isHidden = size < 0.02
        guard size >= 0.02 else { return }
        layer.position = stand(point.x, point.y)
        layer.transform = Self.flat(size, size, turned: turned + stand.angle(point.y))
    }

    private func draw(_ eye: Eye, side: CGFloat, _ body: CueBody, _ stand: CueBody.Stand, _ now: TimeInterval) {
        eye.place.isHidden = stand.front < 0.1
        guard stand.front >= 0.1 else { return }
        let look = CGPoint(x: body[.lookX], y: body[.lookY]), lid = min(1, max(0, body[.lid])), isOpen = lid > 0.16
        eye.place.position = stand(side * CueArt.eyeX + Self.gaze * look.x, CueArt.eyeY + Self.gazeDown * look.y)
        eye.place.transform = Self.flat(stand.scale.x, 1 + (stand.scale.y - 1) * 0.6, turned: stand.angle(CueArt.eyeY))
        let cap = min(1, max(0, body[.cap])), hasLid = isOpen && cap > 0.06
        eye.open.isHidden = !isOpen
        eye.shut.isHidden = isOpen
        eye.lid.isHidden = !hasLid
        eye.lidLine.isHidden = !hasLid
        if isOpen {
            let odd = side * body[.odd]
            eye.open.transform = Self.flat(body[.big] * (1 - 0.2 * odd), body[.big] * lid * (1 - 0.24 * odd))
            eye.glint.position = Self.glint(look)
        } else {
            // (An open eye that blinks is a short line for a moment.)
            eye.shut.path = body.eyes.isLine ? Self.lines[body.eyes] : Self.lines[.shut]
            eye.shut.lineWidth = body.eyes == .dizzy ? 3.4 : 5
            let turned = body.eyes == .dizzy ? CGFloat((now * 9.6).truncatingRemainder(dividingBy: 2 * .pi)) * side : 0
            eye.shut.transform = Self.flat(body.eyes == .squeezed ? -side : 1, 1, turned: turned)
        }
        guard hasLid else { return }
        let y = -15 + 17 * cap, slant = -side * body[.slant] * 11, paper = CGMutablePath(), line = CGMutablePath()
        paper.addLines(between: [CGPoint(x: -13.5, y: -18), CGPoint(x: 13.5, y: -18), CGPoint(x: 13.5, y: y + slant), CGPoint(x: -13.5, y: y - slant)])
        paper.closeSubpath()
        line.addLines(between: [CGPoint(x: -10.5, y: y - 0.8 * slant), CGPoint(x: 10.5, y: y + 0.8 * slant)])
        eye.lid.path = paper
        eye.lidLine.path = line
    }

    private static let lines: [CueFace.Eyes: CGPath] = [.shut: CueArt.shutEye(happy: false), .happy: CueArt.shutEye(happy: true), .squeezed: CueArt.squeezedEye,
                                                        .dizzy: CueArt.dizzyEye]

    /// How far his eyes go when he looks as far as he can.
    private static let gaze: CGFloat = 5, gazeDown: CGFloat = 4.5
    private static func glint(_ look: CGPoint) -> CGPoint {
        CGPoint(x: CueArt.glintAt.x + 2.2 * look.x, y: CueArt.glintAt.y + (look.y > 0 ? 7 : 2) * look.y)
    }

    private static func put(_ path: CGPath, in layer: CAShapeLayer) {
        layer.isHidden = path.isEmpty
        if !path.isEmpty { layer.path = path }
    }

    private static func path(_ points: [CGPoint], closed: Bool = false) -> CGPath {
        let path = CGMutablePath()
        guard !points.isEmpty else { return path }
        path.addLines(between: points)
        if closed { path.closeSubpath() }
        return path
    }

    /// (Flat: a picture of the layers leaves out a transform that isn't.)
    private static func flat(_ x: CGFloat, _ y: CGFloat, turned: CGFloat = 0) -> CATransform3D {
        CATransform3DMakeAffineTransform(CGAffineTransform(rotationAngle: turned).scaledBy(x: x, y: y))
    }

    /// The checker shadow of Aere's cards, to the right of him and below, whichever way he is turned.
    private func drawShadow(_ outline: [CGPoint], isBack: Bool, _ scale: CGFloat) {
        guard let inks, let fill = inks.shadow else { return }
        let solid = Self.path(outline.indices.map { index in
            // (Up to the outside of his outline.)
            let before = outline[index == 0 ? outline.count - 1 : index - 1], after = outline[(index + 1) % outline.count], at = outline[index]
            let along = CGPoint(x: after.x - before.x, y: after.y - before.y), out = CueArt.outline / 2 / max(0.01, hypot(along.x, along.y)) * (isBack ? -1 : 1)
            return CGPoint(x: at.x + along.y * out, y: at.y - along.x * out)
        }, closed: true)
        let area = solid.boundingBoxOfPath
        let size = CGSize(width: ceil(area.width * scale * inks.pixels), height: ceil(area.height * scale * inks.pixels))
        guard size.width >= 1, size.height >= 1, size.width < 4096, size.height < 4096,
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: inks.pixels, y: inks.pixels)
        // (Its first row is at the top.)
        var down = CGAffineTransform(translationX: 0, y: size.height / inks.pixels).scaledBy(x: scale, y: -scale).translatedBy(x: -area.minX, y: -area.minY)
        if let shape = solid.copy(using: &down) { fill(context, shape) }
        shadow.contents = context.makeImage()
        shadow.frame = CGRect(x: area.minX + CueArt.shadowOffset, y: area.minY + CueArt.shadowOffset, width: size.width / inks.pixels / scale,
                              height: size.height / inks.pixels / scale)
    }

    // MARK: What goes on by itself

    private(set) var loop: Loop?
    private static let loopKey = "loop", joinKey = "join"
    private var looping: [CALayer] { [swaying, card, words] + sounds + dots + eyes.flatMap { [$0.place, $0.glint, $0.open] } }
    var isLooping: Bool { looping.contains { $0.animation(forKey: Self.loopKey) != nil } }

    /// Runs until it is taken away, at a rate that is easy on the battery.
    static func repeats(_ animation: CAAnimation) {
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    }

    static func keys(_ path: String, _ values: [CGFloat], at times: [Double]? = nil, _ length: TimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values.map { NSNumber(value: Double($0)) }
        animation.keyTimes = times?.map { NSNumber(value: $0) }
        animation.duration = length
        animation.calculationMode = .linear
        return animation
    }

    /// On top of how he stands, `length` for one round of all the values.
    private static func adds(_ path: String, _ values: [CGFloat], at times: [Double]? = nil, _ length: TimeInterval) -> CAKeyframeAnimation {
        let animation = keys(path, values, at: times, length)
        animation.isAdditive = true
        return animation
    }

    private static func wave(_ reach: CGFloat) -> [CGFloat] { (0...48).map { reach * CGFloat(sin(Double($0) / 48 * 2 * .pi)) } }

    /// His eyes go to each of `looks` (from `restingLook`), stay a while and go on.
    private func looks(_ looks: [CGPoint], _ length: TimeInterval) -> [(CALayer, CAKeyframeAnimation)] {
        var times: [Double] = [], path: [CGPoint] = []
        let part = 1 / Double(looks.count), quick = min(part / 2, 0.09 / length)
        for (index, look) in looks.enumerated() {
            times += [Double(index) * part + (index == 0 ? 0 : quick), Double(index + 1) * part]
            path += [look, look]
        }
        // (The way back is part of the last stop.)
        times[times.count - 1] = 1 - quick
        times.append(1)
        path.append(looks[0])
        return eyes.flatMap { eye in
            [(eye.place, Self.adds("position.x", path.map { Self.gaze * $0.x }, at: times, length)),
             (eye.place, Self.adds("position.y", path.map { Self.gazeDown * $0.y }, at: times, length)),
             (eye.glint, Self.adds("position.x", path.map { 2.2 * $0.x }, at: times, length)),
             (eye.glint, Self.adds("position.y", path.map { 2 * $0.y }, at: times, length))]
        }
    }

    func start(_ new: Loop) {
        guard loop != new || !isLooping else { return }
        stop()
        loop = new
        var runs: [(CALayer, CAKeyframeAnimation)] = []
        switch new {
        case .sway:
            runs = [(swaying, Self.keys("transform.rotation.z", Self.wave(2 * .pi / 180), 3.8))]
        case .hear:
            runs = [(words, Self.keys("strokeEnd", [0, 1, 1], at: [0, 0.75, 1], 1.7))]
                + sounds.map { ($0, Self.keys("opacity", [0.15, 1, 0.4, 0.9, 0.15], 0.9)) }
        case .turn:
            runs = [(card, Self.keys("transform.scale.x", [1, 0.06, 1, 1], at: [0, 0.25, 0.5, 1], 1.1))]
        case .blink:
            runs = eyes.map { ($0.open, Self.keys("transform.scale.y", [1, 1, 0.05, 1], at: [0, 0.92, 0.955, 1], 4.4)) }
        case .followPen:
            runs = eyes.flatMap { [($0.place, Self.adds("position.x", Self.wave(Self.gaze * 0.95), Self.penPeriod)), ($0.glint, Self.adds("position.x", Self.wave(2.2 * 0.95), Self.penPeriod))] }
        case .read:
            // Three lines, five words each.
            runs = looks((0..<3).flatMap { row in (0..<5).map { CGPoint(x: -0.95 + 0.475 * CGFloat($0), y: -0.35 + 0.35 * CGFloat(row)) } }, 4.05)
        case .think:
            runs = looks([CGPoint(x: 0.4, y: -0.1), CGPoint(x: 0.45, y: 0.05), CGPoint(x: -0.9, y: 0.05), CGPoint(x: 0.4, y: -0.1)], 6)
            for (index, dot) in dots.enumerated() {
                let hops = (0...24).map { step in -5 * max(0, CGFloat(sin(Double(step) / 24 * 2 * .pi - 0.9 * Double(index)))) }
                runs.append((dot, Self.adds("position.y", hops, 1.2)))
            }
        case .write:
            runs = [(words, Self.keys("strokeEnd", [0, 1], Self.writeLength)), (swaying, Self.keys("transform.rotation.z", (0...40).map { 0.028 * CGFloat(sin(Double($0) * 1.4)) }, Self.writeLength))]
                + looks((0..<2).flatMap { _ in (0..<6).map { CGPoint(x: -0.8 + 0.32 * CGFloat($0), y: 0) } }, Self.writeLength)
        }
        for (layer, animation) in runs {
            if new == .write { animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30) } else { Self.repeats(animation) }
            // (The pen may have been running for a while.)
            if new == .followPen { animation.timeOffset = Self.penOffset }
            // (Two of them can be on one layer.)
            let key = layer.animation(forKey: Self.loopKey) == nil ? Self.loopKey : Self.loopKey + (animation.keyPath ?? "")
            layer.add(animation, forKey: key)
        }
        // His eyes go there from where they look.
        if new == .followPen { join(from: { -$0 }) }
    }

    func stop() {
        guard let old = loop else { return }
        if old == .followPen { join(from: { $0 }) }
        loop = nil
        let turned = old == .sway ? (swaying.presentation()?.value(forKeyPath: "transform.rotation.z") as? NSNumber).map { CGFloat($0.doubleValue) } : nil
        for layer in looping { for key in layer.animationKeys() ?? [] where key.hasPrefix(Self.loopKey) { layer.removeAnimation(forKey: key) } }
        if let turned { swaying.add(Self.keys("transform.rotation.z", Self.eased(turned), 0.3), forKey: Self.joinKey) }
    }

    /// Where the pen has his eyes now, taken off (or kept) at first and less and less.
    private func join(from part: (CGFloat) -> CGFloat) {
        let wave = part(0.95 * CGFloat(sin(Self.penOffset / Self.penPeriod * 2 * .pi)))
        for eye in eyes {
            eye.place.add(Self.adds("position.x", Self.eased(Self.gaze * wave), 0.3), forKey: Self.joinKey)
            eye.glint.add(Self.adds("position.x", Self.eased(2.2 * wave), 0.3), forKey: Self.joinKey)
        }
    }

    private static func eased(_ from: CGFloat) -> [CGFloat] { (0...12).map { from * pow(1 - CGFloat($0) / 12, 3) } }

    /// Once, on top of what goes on.
    func blink() {
        for eye in eyes { eye.open.add(Self.keys("transform.scale.y", [1, 0.05, 0.05, 1], at: [0, 0.4, 0.55, 1], Self.blinkLength), forKey: "blink") }
    }
}

// MARK: - Before the edge

/// What of him is before the edge he looks over: his fingertips on it, and what flies off him. In the coordinates of the view.
final class CueFrontLayers {
    let root = CALayer()
    private let tips = CAShapeLayer()
    private var flying: [Int: CAShapeLayer] = [:]

    init() {
        tips.isHidden = true
        root.addSublayer(tips)
    }

    func draw(_ play: CuePlay, scale: CGFloat, _ inks: CueLayers.Inks) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let fingers = play.fingers
        tips.isHidden = fingers == nil
        if let fingers {
            let half = 5.4 * scale, over = 2 * scale * fingers.out, under = 11 * scale * fingers.out, path = CGMutablePath()
            for at in fingers.at {
                let height = max(2 * half, over + half + under)
                path.addRoundedRect(in: CGRect(x: at.x - half, y: at.y - over - half, width: 2 * half, height: height), cornerWidth: half, cornerHeight: half)
            }
            (tips.path, tips.fillColor, tips.strokeColor, tips.lineWidth, tips.contentsScale) = (path, inks.paper, inks.ink, 4.6 * scale, inks.pixels)
        }
        var gone = flying
        for fleck in play.flecks {
            gone[fleck.id] = nil
            let layer = flying[fleck.id] ?? make(fleck, inks)
            flying[fleck.id] = layer
            guard let shown = fleck.shown(at: play.now) else {
                layer.isHidden = true
                continue
            }
            layer.isHidden = false
            layer.opacity = Float(min(1, max(0, shown.opacity)))
            switch fleck.kind {
            case .tick, .dash:
                let path = CGMutablePath()
                path.addLines(between: [shown.from, shown.to])
                layer.path = path
            case .z, .paper:
                layer.position = shown.to
                layer.transform = CATransform3DMakeAffineTransform(CGAffineTransform(rotationAngle: shown.angle).scaledBy(x: shown.size.x, y: shown.size.y))
            }
        }
        for (id, layer) in gone {
            layer.removeFromSuperlayer()
            flying[id] = nil
        }
    }

    private func make(_ fleck: CueFleck, _ inks: CueLayers.Inks) -> CAShapeLayer {
        let layer = CAShapeLayer(), color = switch fleck.ink { case .ink: inks.ink; case .paper: inks.paper; case .red: inks.red }
        (layer.lineCap, layer.lineJoin, layer.contentsScale) = (.round, .round, inks.pixels)
        switch fleck.kind {
        case .tick, .dash:
            (layer.strokeColor, layer.fillColor, layer.lineWidth) = (color, nil, 3.4 * max(0.5, fleck.scale))
        case .z:
            (layer.path, layer.strokeColor, layer.fillColor, layer.lineWidth) = (CueArt.z, color, nil, 4)
        case .paper:
            let side = (5 + CGFloat(fleck.id % 5)) * max(0.5, fleck.scale)
            layer.path = CGPath(rect: CGRect(x: -side / 2, y: -side * 0.65, width: side, height: side * 1.3), transform: nil)
            (layer.fillColor, layer.strokeColor, layer.lineWidth) = (color, inks.ink, 1.4)
        }
        root.addSublayer(layer)
        return layer
    }
}
