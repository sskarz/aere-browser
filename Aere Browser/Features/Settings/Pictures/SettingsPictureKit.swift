//
//  SettingsPictureKit.swift
//  Aere Browser
//
//  (Settings redesign, docs/design/settings-redesign) The small drawing kit behind the moving pictures in Settings. A picture
//  is 320 × 190, y down, and made of a few kinds of parts: boxes, dots, pen lines, words, a small browser window with tabs, a
//  pointer, a key. Every part is a shape layer, so a picture is sharp at any size and costs the app nothing while it moves:
//  the render server plays it.
//
//  Each part is drawn where it belongs in the finished, still picture. A part that moves is given moments ("from 0 to 18 % of
//  the loop at home, from 34 to 68 % over there"); between two moments it glides. Under Reduce Motion the moments are left
//  out and what is on screen is the finished picture. The drawings themselves are in SettingsPictures+….swift.
//

import AppKit
import QuartzCore

/// Where a part is and how it looks at a moment.
struct PicturePose {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    /// In degrees, clockwise.
    var turn: CGFloat = 0
    var opacity: CGFloat = 1
    /// How much of a pen line is drawn, from 0 to 1.
    var drawn: CGFloat = 1

    static let home = PicturePose()
    static let gone = PicturePose(opacity: 0)

    static func at(_ x: CGFloat, _ y: CGFloat, scale: CGFloat = 1, turn: CGFloat = 0, opacity: CGFloat = 1) -> PicturePose {
        PicturePose(x: x, y: y, scaleX: scale, scaleY: scale, turn: turn, opacity: opacity)
    }
    static func scaled(_ scale: CGFloat, opacity: CGFloat = 1) -> PicturePose { .at(0, 0, scale: scale, opacity: opacity) }
    static func wide(_ scale: CGFloat) -> PicturePose { PicturePose(scaleX: scale) }
    static func tall(_ scale: CGFloat, opacity: CGFloat = 1) -> PicturePose { PicturePose(scaleY: scale, opacity: opacity) }
    static func turned(_ degrees: CGFloat) -> PicturePose { PicturePose(turn: degrees) }
    static func opacity(_ opacity: CGFloat) -> PicturePose { PicturePose(opacity: opacity) }
    static func drawn(_ part: CGFloat, opacity: CGFloat = 1) -> PicturePose { PicturePose(opacity: opacity, drawn: part) }
}

/// A pose held for a part of the loop, in percent.
struct PictureMoment {
    let from: Double
    let to: Double
    let pose: PicturePose

    init(_ from: Double, _ to: Double, _ pose: PicturePose) {
        self.from = from
        self.to = to
        self.pose = pose
    }

    init(_ at: Double, _ pose: PicturePose) { self.init(at, at, pose) }
}

/// How a part moves between two moments.
enum PictureEase {
    /// Quick off, soft landing.
    case settle
    case linear
    /// A hand moving a pointer.
    case hand
    case fall
    case sway
    case steps(Int)

    var function: CAMediaTimingFunction {
        switch self {
        case .settle: CAMediaTimingFunction(controlPoints: 0.3, 0.8, 0.3, 1)
        case .linear, .steps: CAMediaTimingFunction(name: .linear)
        case .hand: CAMediaTimingFunction(controlPoints: 0.45, 0.05, 0.25, 1)
        case .fall: CAMediaTimingFunction(controlPoints: 0.5, 0, 0.8, 0.5)
        case .sway: CAMediaTimingFunction(name: .easeInEaseOut)
        }
    }
}

/// How a shape is filled and outlined.
struct PictureLook {
    var fill: AereTheme.Swatch?
    var line: AereTheme.Swatch?
    var width: CGFloat = 0
    var opacity: CGFloat = 1

    static func filled(_ fill: AereTheme.Swatch, opacity: CGFloat = 1) -> Self { Self(fill: fill, opacity: opacity) }
    static func outlined(_ fill: AereTheme.Swatch, _ width: CGFloat) -> Self { Self(fill: fill, line: .ink, width: width) }
    static func pen(_ line: AereTheme.Swatch, _ width: CGFloat, opacity: CGFloat = 1) -> Self { Self(line: line, width: width, opacity: opacity) }

    static let card = outlined(.settingsCard, 1.5)
    static let page = outlined(.settingsCard, 1.3)
    static let chosen = outlined(.settingsCard, 1.2)
    static let ink = filled(.ink)
    static let red = filled(.accent)
    /// A line of text, a picture on a page, and a chosen row.
    static let words = filled(.pictureLine)
    static let area = filled(.settingsField)
    static let field = Self(fill: .settingsPaper, line: .pictureLine, width: 1.2)
    static let link = filled(.pictureLink)
    static let highlight = filled(.pictureHighlight, opacity: 0.65)
    static let thin = pen(.ink, 1.3)
    static let line = pen(.ink, 1.5)
    static let thick = pen(.ink, 2.4)
    static let redLine = pen(.accent, 1.9)
    static let redMark = pen(.accent, 2.4)
    static let stamp = Self(fill: .settingsCard, line: .accent, width: 1.9)
    static let pointer = Self(fill: .ink, line: .settingsCard, width: 1.2)
    static let nib = Self(fill: .accent, line: .settingsCard, width: 1.2)
    /// A video, dark in light and dark alike.
    static let video = outlined(.pictureVideo, 1.6)
}

/// The lettering of a picture.
enum PictureLettering {
    case body, big, trail, small, tab, onInk, heading, onAd

    @MainActor var font: NSFont {
        switch self {
        case .body: AereTheme.nsBodyFont(size: 11, weight: .semibold)
        case .big: AereTheme.nsBodyFont(size: 13.5, weight: .bold)
        case .trail: AereTheme.nsBodyFont(size: 12, weight: .semibold)
        case .small: AereTheme.nsBodyFont(size: 10.5, weight: .semibold)
        case .tab: AereTheme.nsBodyFont(size: 10, weight: .semibold)
        case .onInk: AereTheme.nsBodyFont(size: 10.5, weight: .bold)
        case .heading: AereTheme.nsTitleFont(size: 12)
        case .onAd: AereTheme.nsBodyFont(size: 11, weight: .bold)
        }
    }

    var color: AereTheme.Swatch {
        switch self {
        case .body, .big, .tab, .heading: .ink
        case .trail, .small: .settingsInkSecondary
        case .onInk: .settingsCard
        case .onAd: .pictureVideo
        }
    }
}

// MARK: - A part

/// One part of a picture. `box` is its place in the picture; its own drawing and the parts in it use the picture's coordinates.
final class PictureLayer: CAShapeLayer {
    private(set) var box = CGRect.zero
    private var motions: [CAKeyframeAnimation] = []

    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Pictures never fade between values by themselves.
    override func action(forKey event: String) -> (any CAAction)? { nil }

    func place(_ box: CGRect, pivot: CGPoint?) {
        self.box = box
        bounds = box
        let point = pivot ?? CGPoint(x: box.midX, y: box.midY)
        anchorPoint = CGPoint(x: box.width > 0 ? (point.x - box.minX) / box.width : 0.5, y: box.height > 0 ? (point.y - box.minY) / box.height : 0.5)
        position = point
    }

    /// The still picture's pose.
    func pose(_ pose: PicturePose, look: CGFloat = 1) {
        for (path, value) in Self.tracks { if path != "opacity" { setValue(value(pose), forKeyPath: path) } }
        opacity = Float(pose.opacity * look)
    }

    private static let tracks: [(path: String, value: (PicturePose) -> CGFloat)] = [
        ("transform.translation.x", { $0.x }), ("transform.translation.y", { $0.y }),
        ("transform.scale.x", { $0.scaleX }), ("transform.scale.y", { $0.scaleY }),
        ("transform.rotation.z", { $0.turn * .pi / 180 }), ("opacity", { $0.opacity }), ("strokeEnd", { $0.drawn }),
    ]

    /// Moves through `moments` in a loop of `length` seconds.
    func move(_ moments: [PictureMoment], length: TimeInterval, ease: PictureEase, look: CGFloat = 1) {
        guard let first = moments.first, let last = moments.last else { return }
        var stops: [(Double, PicturePose)] = first.from > 0 ? [(0, first.pose)] : []
        for moment in moments {
            stops.append((moment.from / 100, moment.pose))
            if moment.to > moment.from { stops.append((moment.to / 100, moment.pose)) }
        }
        if last.to < 100 { stops.append((1, last.pose)) }
        for (path, value) in Self.tracks {
            let factor = path == "opacity" ? look : 1
            let values = stops.map { value($0.1) * factor }
            guard Set(values).count > 1 else { continue }
            let motion = CAKeyframeAnimation(keyPath: path)
            if case .steps(let count) = ease, let from = values.first, let to = values.last {
                motion.calculationMode = .discrete
                motion.values = (0..<count).map { from + (to - from) * CGFloat($0) / CGFloat(count) }
                motion.keyTimes = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
            } else {
                motion.values = values
                motion.keyTimes = stops.map { NSNumber(value: $0.0) }
                motion.timingFunctions = Array(repeating: ease.function, count: stops.count - 1)
            }
            add(motion, lasting: length)
        }
    }

    func add(_ motion: CAKeyframeAnimation, lasting length: TimeInterval) {
        motion.duration = length
        motion.repeatCount = .infinity
        motion.isRemovedOnCompletion = false
        motions.append(motion)
    }

    private var inner: [PictureLayer] { ((sublayers ?? []) + (mask.map { [$0] } ?? [])).compactMap { $0 as? PictureLayer } }

    /// Starts the loop, this part and every part in it.
    func start() {
        for motion in motions { add(motion, forKey: motion.keyPath) }
        inner.forEach { $0.start() }
    }

    /// Back to the still picture; nothing is left running.
    func stop() {
        removeAllAnimations()
        inner.forEach { $0.stop() }
    }

    /// Holds the picture as it is at a part of the loop, without anything running (to look at one moment of it).
    func freeze(at part: Double) {
        for motion in motions {
            guard let path = motion.keyPath, let times = motion.keyTimes?.map(\.doubleValue), let values = motion.values as? [CGFloat],
                  let next = times.firstIndex(where: { $0 > part }), next > 0 else { continue }
            if motion.calculationMode == .discrete {
                setValue(values[next - 1], forKeyPath: path)
            } else {
                let share = CGFloat((part - times[next - 1]) / (times[next] - times[next - 1]))
                setValue(values[next - 1] + (values[next] - values[next - 1]) * share, forKeyPath: path)
            }
        }
        inner.forEach { $0.freeze(at: part) }
    }

    var isMoving: Bool { !(animationKeys() ?? []).isEmpty || inner.contains(where: \.isMoving) }
    /// Whether the picture moves at all.
    var hasMotion: Bool { !motions.isEmpty || inner.contains(where: \.hasMotion) }
}

@resultBuilder
enum PictureParts {
    static func buildExpression(_ part: PictureLayer) -> [PictureLayer] { [part] }
    static func buildExpression(_ parts: [PictureLayer]) -> [PictureLayer] { parts }
    static func buildBlock(_ parts: [PictureLayer]...) -> [PictureLayer] { parts.flatMap { $0 } }
    static func buildArray(_ parts: [[PictureLayer]]) -> [PictureLayer] { parts.flatMap { $0 } }
    static func buildOptional(_ parts: [PictureLayer]?) -> [PictureLayer] { parts ?? [] }
    static func buildEither(first: [PictureLayer]) -> [PictureLayer] { first }
    static func buildEither(second: [PictureLayer]) -> [PictureLayer] { second }
}

// MARK: - The kit

/// Draws the parts of one picture, in light or dark, looping every `length` seconds.
@MainActor
struct PictureKit {
    static let size = CGSize(width: 320, height: 190)
    let dark: Bool
    let length: TimeInterval
    var scale: CGFloat = 2

    // MARK: Shapes

    private func shape(_ path: CGPath, box: CGRect, _ look: PictureLook) -> PictureLayer {
        let layer = PictureLayer()
        layer.contentsScale = scale
        layer.path = path
        layer.fillColor = look.fill?.cgColor(dark: dark)
        layer.strokeColor = look.line?.cgColor(dark: dark)
        layer.lineWidth = look.width
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.opacity = Float(look.opacity)
        layer.place(box, pivot: nil)
        return layer
    }

    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ look: PictureLook, _ radius: CGFloat = 3) -> PictureLayer {
        let rect = CGRect(x: x, y: y, width: w, height: h), corner = min(radius, w / 2, h / 2)
        return shape(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil), box: rect, look)
    }

    func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ look: PictureLook) -> PictureLayer { oval(x, y, radius, radius, look) }

    func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ look: PictureLook) -> PictureLayer {
        let rect = CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)
        return shape(CGPath(ellipseIn: rect, transform: nil), box: rect, look)
    }

    /// A line or an outline written as SVG path data.
    func pen(_ data: String, _ look: PictureLook = .line) -> PictureLayer {
        let path = PicturePath.path(data)
        return shape(path, box: path.boundingBoxOfPath, look)
    }

    /// The checkered shadow under a card.
    func shadow(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> PictureLayer {
        let layer = PictureLayer(), rect = CGRect(x: x, y: y, width: w, height: h)
        layer.place(rect, pivot: nil)
        layer.contentsScale = scale
        let image = NSImage(size: rect.size, flipped: false) { [dark] area in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ScribbleTexture.fillChecker(ctx, area: CGPath(roundedRect: area, cornerWidth: radius, cornerHeight: radius, transform: nil),
                                         color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: 1.5)
            return true
        }
        layer.contents = image.layerContents(forContentsScale: scale)
        return layer
    }

    /// A card with its shadow.
    func card(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, lift: CGFloat = 4) -> [PictureLayer] {
        [shadow(x + lift, y + lift, w, h, radius), box(x, y, w, h, .card, radius)]
    }

    // MARK: Words

    /// Real words, standing on `y`.
    func text(_ x: CGFloat, _ y: CGFloat, _ string: String, _ lettering: PictureLettering = .body, align: NSTextAlignment = .left,
              size: CGFloat? = nil) -> PictureLayer {
        text(x, y, string, lettering, align: align, size: size).layer
    }

    private func text(_ x: CGFloat, _ y: CGFloat, _ string: String, _ lettering: PictureLettering, align: NSTextAlignment,
                      size: CGFloat?) -> (layer: PictureLayer, line: CTLine, left: CGFloat) {
        let base = lettering.font, font = size.map { NSFont(descriptor: base.fontDescriptor, size: $0) ?? base } ?? base
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let left = align == .center ? x - width / 2 : align == .right ? x - width : x
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0, let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as? NSFont else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &places)
            for (glyph, place) in zip(glyphs, places) {
                let turn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: left + place.x, ty: y - place.y)
                CTFontCreatePathForGlyph(runFont, glyph, [turn]).map { path.addPath($0) }
            }
        }
        return (shape(path, box: CGRect(x: left, y: y - ascent, width: width, height: ascent + descent), .filled(lettering.color)), line, left)
    }

    /// Words that are typed letter by letter from `from` to `to` percent of the loop.
    func typed(_ x: CGFloat, _ y: CGFloat, _ string: String, _ from: Double, _ to: Double, _ lettering: PictureLettering = .body) -> PictureLayer {
        let (layer, line, left) = text(x, y, string, lettering, align: .left, size: nil)
        let area = layer.box.insetBy(dx: 0, dy: -4), count = string.count
        let cover = box(left, area.minY, area.width + 4, area.height, .ink, 0)
        cover.place(cover.box, pivot: CGPoint(x: left, y: area.midY))
        let motion = CAKeyframeAnimation(keyPath: "transform.scale.x")
        motion.calculationMode = .discrete
        motion.values = (0...count).map { letters -> CGFloat in
            guard letters < count else { return 1 }
            let index = string.utf16.distance(from: string.startIndex, to: string.index(string.startIndex, offsetBy: letters))
            return max(0.0001, CTLineGetOffsetForStringIndex(line, index, nil) / cover.box.width)
        }
        motion.keyTimes = ([0] + (1...count).map { (from + (to - from) * Double($0) / Double(count)) / 100 } + [1]).map { NSNumber(value: $0) }
        cover.add(motion, lasting: length)
        layer.mask = cover
        return layer
    }

    /// A line of text too small to read.
    func rule(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 4, _ look: PictureLook = .words) -> PictureLayer { box(x, y, w, h, look, h / 2) }

    /// Lines of text under each other.
    func rules(_ x: CGFloat, _ y: CGFloat, _ widths: [CGFloat], gap: CGFloat = 11, _ h: CGFloat = 4) -> [PictureLayer] {
        widths.enumerated().map { rule(x, y + CGFloat($0) * gap, $1, h) }
    }

    // MARK: Movement

    /// Parts that move together. `pivot`: what they grow from and turn about (their middle unless given).
    func group(pivot: CGPoint? = nil, still: PicturePose = .home, _ moments: [PictureMoment] = [], ease: PictureEase = .settle,
               @PictureParts _ parts: () -> [PictureLayer]) -> PictureLayer {
        let layer = PictureLayer(), parts = parts()
        layer.place(parts.reduce(CGRect.null) { $0.union($1.box) }, pivot: pivot)
        parts.forEach(layer.addSublayer)
        layer.pose(still)
        layer.move(moments, length: length, ease: ease)
        return layer
    }

    /// A pen line that draws itself.
    func drawing(_ data: String, look: PictureLook = .redMark, still: PicturePose = .home, _ moments: [PictureMoment]) -> PictureLayer {
        let layer = pen(data, look)
        layer.opacity = Float(still.opacity * look.opacity)
        layer.strokeEnd = still.drawn
        layer.move(moments, length: length, ease: .settle, look: look.opacity)
        return layer
    }

    /// The whole picture fades in at the start of the loop and out at its end.
    func scene(@PictureParts _ parts: () -> [PictureLayer]) -> PictureLayer {
        group([.init(0, .gone), .init(4, 96, .home), .init(100, .gone)], ease: .linear, parts)
    }

    /// Only the part of the picture inside a rounded box.
    func clipped(_ rect: CGRect, _ radius: CGFloat, @PictureParts _ parts: () -> [PictureLayer]) -> PictureLayer {
        let layer = PictureLayer()
        layer.place(rect, pivot: nil)
        parts().forEach(layer.addSublayer)
        layer.cornerRadius = radius
        layer.masksToBounds = true
        return layer
    }

    /// Shows from `at` percent on.
    func appears(_ at: Double) -> [PictureMoment] { [.init(0, at, .gone), .init(at + 4, 100, .home)] }
    /// Drops in from just above.
    func drops(_ at: Double) -> [PictureMoment] { [.init(0, at, .at(0, -6, opacity: 0)), .init(at + 5, 100, .home)] }

    // MARK: Things in a browser

    /// A small browser window: its Space's colour, the sidebar `side` wide and the page. `inner` is drawn over it, `over` under the page.
    func window(_ x: CGFloat = 24, _ y: CGFloat = 14, _ w: CGFloat = 268, _ h: CGFloat = 156, side: CGFloat = 64, color: AereTheme.Swatch = .pictureCoral,
                page: AereTheme.Swatch = .settingsCard, over: [PictureLayer] = [], @PictureParts _ inner: () -> [PictureLayer]) -> [PictureLayer] {
        var parts = [shadow(x + 4, y + 5, w, h, 10), box(x, y, w, h, .outlined(color, 1.6), 10)] + over
        parts += (0..<3).map { dot(x + 9 + CGFloat($0) * 7, y + 10, 2.2, .filled(.settingsCard, opacity: 0.85)) }
        parts.append(box(x + side, y + 4, w - side - 4, h - 8, .outlined(page, 1.3), 7))
        return parts + inner()
    }

    enum TabIcon { case round, square }

    /// A tab in the sidebar.
    func tab(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 52, chosen: Bool = false, icon: TabIcon = .round, line: CGFloat? = nil, name: String? = nil) -> PictureLayer {
        group {
            box(x, y, w, 15, chosen ? .chosen : PictureLook(), 5)
            icon == .round ? dot(x + 8, y + 7.5, 3, .thin) : box(x + 5, y + 4.5, 6, 6, .thin, 1.5)
            if let name { text(x + 15, y + 11.3, name, .tab) } else { rule(x + 15, y + 5.7, line ?? w - 24, 3.6, .filled(.ink, opacity: 0.62)) }
        }
    }

    /// The three Spaces at the foot of the sidebar, or one of them.
    func space(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: AereTheme.Swatch) -> PictureLayer { dot(x, y, radius, .outlined(color, 1.2)) }

    /// A pointer going from place to place; a click is a moment at 0.8 of its size.
    func pointer(_ moments: [PictureMoment]) -> PictureLayer {
        group(pivot: .zero, still: moments.last?.pose ?? .home, moments, ease: .hand) { pen("M0 0V13L3.3 10.1 5.5 15 8 13.9 5.8 9.2H10.2Z", .pointer) }
    }

    /// A key; pressed from `down` to `up` percent of the loop.
    func key(_ x: CGFloat, _ y: CGFloat, _ label: String, _ w: CGFloat = 24, down: Double? = nil) -> [PictureLayer] {
        let press: [PictureMoment] = down.map { [.init(0, $0, .home), .init($0 + 3, .at(0, 3)), .init($0 + 10, 100, .home)] } ?? []
        return [shadow(x, y + 3, w, 22, 6), group(press) {
            box(x, y, w, 22, .card, 6)
            text(x + w / 2, y + 15, label, align: .center)
        }]
    }

    /// The Command Bar.
    func bar(_ y: CGFloat, _ h: CGFloat = 34, x: CGFloat = 30, _ w: CGFloat = 260) -> [PictureLayer] { card(x, y, w, h, 11) }

    /// Its list, dropping in.
    func list(_ y: CGFloat, _ h: CGFloat, _ at: Double, x: CGFloat = 30, _ w: CGFloat = 260) -> PictureLayer { group(drops(at)) { card(x, y, w, h, 11) } }

    /// A row of it.
    func result(_ y: CGFloat, _ string: String, _ tag: String? = nil, at: Double, chosen: Bool = false) -> PictureLayer {
        group(drops(at)) {
            if chosen { box(38, y, 244, 22, .area, 6) }
            dot(52, y + 11, 4, .line)
            text(64, y + 15, string)
            if let tag { text(272, y + 15, tag, .small, align: .right) }
        }
    }

    func check(_ x: CGFloat, _ y: CGFloat) -> [PictureLayer] { [dot(x, y, 8, .stamp), pen("M\(x - 3.6) \(y + 0.2)l2.7 2.9 4.8-5.6", .redLine)] }

    /// A magnifier.
    func magnifier(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat = 5) -> [PictureLayer] {
        [dot(x, y, radius, .line), pen("M\(x + radius - 1) \(y + radius - 1)l4 4")]
    }

    /// An agent's pen nib, its tip at the origin.
    func nib(still: PicturePose, _ moments: [PictureMoment]) -> PictureLayer {
        group(pivot: .zero, still: still, moments) { pen("M0 0l4.2 11.5 3.2-1.4 5.3 5.3 2.7-2.7-5.3-5.3 1.4-3.2Z", .nib) }
    }

    /// A small button with a word on it.
    func button(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ label: String, filled: Bool = false, _ lettering: PictureLettering? = nil) -> [PictureLayer] {
        [box(x, y, w, h, filled ? .ink : .card, filled ? 6 : 5), text(x + w / 2, y + h / 2 + 3.7, label, lettering ?? (filled ? .onInk : .small), align: .center)]
    }
}

// MARK: - Paths

/// Path data as SVG writes it: M L H V C Q T A Z, in capitals from the picture's corner, in small letters from the pen.
enum PicturePath {
    static func path(_ data: String) -> CGPath {
        let path = CGMutablePath()
        var numbers: [CGFloat] = [], command: Character = "M", start = CGPoint.zero, bend: CGPoint?
        var at = CGPoint.zero

        func run() {
            let relative = command.isLowercase, kind = Character(command.uppercased())
            var left = numbers[...]
            func next() -> CGFloat { left.popFirst() ?? 0 }
            func point() -> CGPoint {
                let x = next(), y = next()
                return relative ? CGPoint(x: at.x + x, y: at.y + y) : CGPoint(x: x, y: y)
            }
            var isFirst = true
            repeat {
                var turn: CGPoint?
                switch kind {
                case "M" where isFirst: at = point(); start = at; path.move(to: at)
                case "M", "L": at = point(); path.addLine(to: at)
                case "H": at.x = next() + (relative ? at.x : 0); path.addLine(to: at)
                case "V": at.y = next() + (relative ? at.y : 0); path.addLine(to: at)
                case "C": let a = point(), b = point(), end = point(); path.addCurve(to: end, control1: a, control2: b); at = end
                case "Q": let a = point(), end = point(); path.addQuadCurve(to: end, control: a); turn = a; at = end
                case "T":
                    let a = bend.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at, end = point()
                    path.addQuadCurve(to: end, control: a); turn = a; at = end
                case "A":
                    let radius = next(); _ = next(); _ = next()
                    let isLong = next() != 0, isClockwise = next() != 0, end = point()
                    arc(path, from: at, to: end, radius: radius, isLong: isLong, isClockwise: isClockwise)
                    at = end
                case "Z": path.closeSubpath(); at = start
                default: left = []
                }
                bend = turn
                isFirst = false
            } while !left.isEmpty
            numbers = []
        }

        var number = "", hasCommand = false
        func endNumber() { if let value = Double(number) { numbers.append(CGFloat(value)) }; number = "" }
        for character in data {
            if character.isLetter {
                endNumber()
                if hasCommand { run() }
                command = character
                hasCommand = true
            } else if character == "-" {
                endNumber()
                number = "-"
            } else if character == ".", number.contains(".") {
                endNumber()
                number = "."
            } else if character.isNumber || character == "." {
                number.append(character)
            } else {
                endNumber()
            }
        }
        endNumber()
        if hasCommand { run() }
        return path
    }

    private static func arc(_ path: CGMutablePath, from a: CGPoint, to b: CGPoint, radius: CGFloat, isLong: Bool, isClockwise: Bool) {
        let dx = b.x - a.x, dy = b.y - a.y, distance = hypot(dx, dy)
        guard distance > 0 else { return }
        let r = max(radius, distance / 2), rise = sqrt(max(0, r * r - distance * distance / 4)) * (isLong == isClockwise ? -1 : 1)
        let center = CGPoint(x: (a.x + b.x) / 2 - dy / distance * rise, y: (a.y + b.y) / 2 + dx / distance * rise)
        // (y is down here, so what CoreGraphics calls counter-clockwise looks clockwise.)
        path.addArc(center: center, radius: r, startAngle: atan2(a.y - center.y, a.x - center.x), endAngle: atan2(b.y - center.y, b.x - center.x),
                    clockwise: !isClockwise)
    }
}
