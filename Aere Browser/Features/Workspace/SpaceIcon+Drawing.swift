//
//  SpaceIcon+Drawing.swift
//  Aere Browser
//
//  A Space's hand-drawn ink icon (47 cohesive vector icons + legacy aliases) or emoji, drawn cleanly in AppKit.
//

import AppKit

extension SpaceIcon {
    private static var cachedPaths: [String: CGPath] = [:]
    private static var tinted: [String: NSImage] = [:]
    /// Icons kept before the cache starts over.
    private static let tintedLimit = 256

    private static func remember(_ image: NSImage, for key: String) {
        if tinted.count >= tintedLimit { tinted.removeAll(keepingCapacity: true) }
        tinted[key] = image
    }

    /// A Space's look, used by callers that show a Space dot or tinted icon chip.
    struct Look: Hashable {
        let color: SpaceColor?
        let theme: SpaceTheme
    }

    /// Draws the icon centred in `rect` in the current (possibly flipped) graphics context.
    /// Hand-drawn ink symbols use consistent rounded pen strokes matching `a20` v3; emojis keep their own colours.
    static func draw(_ value: String, in rect: CGRect, dark: Bool, emphasis: CGFloat = 1, look: Look? = nil,
                     strokeColor: CGColor? = nil, strokeWidth: CGFloat = 2.05) {
        if let name = symbolName(of: value), let path = cgPath(for: name) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let box: CGFloat = 24
            let scale = min(rect.width, rect.height) / box
            let tx = rect.midX - box * scale / 2
            let ty = rect.midY - box * scale / 2
            ctx.saveGState()
            ctx.setAlpha(emphasis)
            if let look, let fill = fillColors(look, dark: dark), let first = fill.first, look.color != nil || look.theme != .ink {
                // (#1408) Fill the icon disc with the Space's colour or multi-stop gradient under the crisp ink stroke.
                let disc = rect.insetBy(dx: -rect.width * 0.08, dy: -rect.height * 0.08)
                ctx.saveGState()
                ctx.addEllipse(in: disc)
                ctx.clip()
                ctx.setAlpha(emphasis * 0.85)
                if fill.count == 1 || CGColorSpace(name: CGColorSpace.sRGB) == nil {
                    ctx.setFillColor(first.cgColor)
                    ctx.fill(disc)
                } else if let space = CGColorSpace(name: CGColorSpace.sRGB),
                          let gradient = CGGradient(colorsSpace: space, colors: fill.map(\.cgColor) as CFArray,
                                                    locations: fill.indices.map { CGFloat($0) / CGFloat(fill.count - 1) }) {
                    ctx.drawLinearGradient(gradient, start: CGPoint(x: disc.minX, y: disc.minY),
                                           end: CGPoint(x: disc.maxX, y: disc.maxY),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
                ctx.restoreGState()
            }
            ctx.translateBy(x: tx, y: ty)
            ctx.scaleBy(x: scale, y: scale)
            ctx.addPath(path)
            ctx.setStrokeColor(strokeColor ?? AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(strokeWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            ctx.restoreGState()
            return
        }
        // Fallback for non-ink system symbol (not expected for stored Space icons) or emoji.
        if let name = symbolName(of: value),
           let image = symbolImage(name, size: rect.height * 0.8, dark: dark) {
            let size = image.size
            let target = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
                                height: size.height)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: emphasis, respectFlipped: true, hints: nil)
        } else {
            let font = NSFont.systemFont(ofSize: rect.height * 0.74)
            let text = value as NSString
            let size = text.size(withAttributes: [.font: font])
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                      withAttributes: [.font: font])
        }
    }

    /// Cached 24 × 24 `CGPath` parsed from `SpaceIcon.svgPaths`.
    static func cgPath(for name: String) -> CGPath? {
        guard let id = inkID(for: name), let data = svgPaths[id] else { return nil }
        if let cached = cachedPaths[id] { return cached }
        let path = parseSVGPath(data)
        cachedPaths[id] = path
        return path
    }

    /// Renders a hand-drawn ink icon into an `NSImage` (used by Command Bar & tests).
    static func symbolImage(_ name: String, size: CGFloat, dark: Bool) -> NSImage? {
        let id = inkID(for: name) ?? name
        let key = "ink|\(id)|\(Int(size.rounded()))|\(dark)"
        if let cached = tinted[key] { return cached }
        guard let path = cgPath(for: name) else {
            // Fallback to SF Symbol only if somehow unknown.
            let config = NSImage.SymbolConfiguration(pointSize: max(6, size), weight: .medium)
            guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
                return nil
            }
            let color = AereTheme.Swatch.ink.resolved(dark: dark)
            let image = NSImage(size: base.size, flipped: false) { rect in
                base.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            remember(image, for: key)
            return image
        }
        let side = max(8, size)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let scale = min(rect.width, rect.height) / 24
            ctx.saveGState()
            ctx.translateBy(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
            ctx.scaleBy(x: scale, y: scale)
            ctx.addPath(path)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(2.05)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            ctx.restoreGState()
            return true
        }
        remember(image, for: key)
        return image
    }

    /// The colours a look fills with: the Space's colours (stronger than its pale chrome), or the preset face.
    /// Nil for the ink theme (an ink fill under an ink outline would be a blot).
    static func fillColors(_ look: Look, dark: Bool) -> [SpaceRGB]? {
        if let color = look.color {
            return zip(color.tints(dark: dark), color.stops).map { tint, stop in
                tint.mixed(with: SpaceColor.dotColor(stop, dark: dark), 0.75)
            }
        }
        if look.theme == .ink { return nil }
        guard let rgb = look.theme.face.resolved(dark: dark).usingColorSpace(.sRGB) else { return nil }
        return [SpaceRGB(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent)]
    }

    // MARK: - Minimal SVG Path Parser (M, L, H, V, C, A circular, Z — mirrors phone/Shared/Ink.swift)

    private enum SVGCommand: Character {
        case move = "M", line = "L", horiz = "H", vert = "V", curve = "C", arc = "A"
    }

    private static func parseSVGPath(_ data: String) -> CGPath {
        let path = CGMutablePath()
        var at = CGPoint.zero
        var start = CGPoint.zero
        var command: SVGCommand? = .move
        var numbers: [CGFloat] = []

        func step() {
            guard let active = command else { return }
            func pt(_ i: Int) -> CGPoint { CGPoint(x: numbers[i], y: numbers[i + 1]) }
            switch active {
            case .move:
                guard numbers.count == 2 else { return }
                at = pt(0)
                start = at
                path.move(to: at)
                command = .line
            case .line:
                guard numbers.count == 2 else { return }
                at = pt(0)
                path.addLine(to: at)
            case .horiz:
                guard numbers.count == 1 else { return }
                at.x = numbers[0]
                path.addLine(to: at)
            case .vert:
                guard numbers.count == 1 else { return }
                at.y = numbers[0]
                path.addLine(to: at)
            case .curve:
                guard numbers.count == 6 else { return }
                let end = pt(4)
                path.addCurve(to: end, control1: pt(0), control2: pt(2))
                at = end
            case .arc:
                guard numbers.count == 7 else { return }
                let end = pt(5)
                addCircularArc(path, from: at, to: end, radius: numbers[0],
                               isLarge: numbers[3] != 0, isClockwise: numbers[4] != 0)
                at = end
            }
            numbers.removeAll(keepingCapacity: true)
        }

        var token = ""
        func flush() {
            if let value = Double(token) {
                numbers.append(CGFloat(value))
                step()
            }
            token.removeAll(keepingCapacity: true)
        }

        for ch in data {
            if ch >= "0" && ch <= "9" {
                token.append(ch)
            } else if ch == "." {
                if token.contains(".") { flush() }
                token.append(ch)
            } else if ch == "-" {
                if !token.isEmpty { flush() }
                token.append(ch)
            } else if ch == " " || ch == "," || ch == "\n" || ch == "\t" {
                flush()
            } else if ch == "Z" || ch == "z" {
                flush()
                path.closeSubpath()
                at = start
            } else {
                flush()
                command = SVGCommand(rawValue: ch)
                numbers.removeAll(keepingCapacity: true)
            }
        }
        flush()
        return path
    }

    private static func addCircularArc(_ path: CGMutablePath, from: CGPoint, to: CGPoint, radius: CGFloat,
                                       isLarge: Bool, isClockwise: Bool) {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let half = hypot(dx, dy) / 2
        guard half > 0 else { return }
        let r = max(radius, half)
        let rise = sqrt(max(0, r * r - half * half)) * (isLarge == isClockwise ? -1 : 1)
        let center = CGPoint(x: (from.x + to.x) / 2 - dy / (2 * half) * rise,
                             y: (from.y + to.y) / 2 + dx / (2 * half) * rise)
        let startAngle = atan2(from.y - center.y, from.x - center.x)
        let endAngle = atan2(to.y - center.y, to.x - center.x)
        // Core Graphics in a flipped (y-down) coordinate space matches SVG sweep direction directly with clockwise: !isClockwise.
        path.addArc(center: center, radius: r, startAngle: startAngle, endAngle: endAngle, clockwise: !isClockwise)
    }
}
