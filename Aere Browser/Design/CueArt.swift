//
//  CueArt.swift
//  Aere Browser, Aere Agents (iPhone)
//
//  (docs/features/cue-mascot.md) Cue's lines, from the Aere Agents icon.
//

import CoreGraphics

/// His lines, in the icon's own units: x from the middle of the card, y down from its top edge.
enum CueArt {
    static let size = CGSize(width: 79, height: 96)
    static let radius: CGFloat = 11.6
    static let outline: CGFloat = 5.8
    static let ruleY: CGFloat = 18
    static let ruleWidth: CGFloat = 6.6
    static let eyeX: CGFloat = 15.6
    static let eyeY: CGFloat = 42.4
    static let eye = CGSize(width: 9.8, height: 12.6)
    /// The light in his eyes: its radius, and where it sits from the middle of the eye.
    static let glint: CGFloat = 4.8
    static let glintAt = CGPoint(x: 2.4, y: -4.4)
    /// He leans round this point, low on the card.
    static let pivotY: CGFloat = 56
    static let shadowOffset: CGFloat = 4.5
    static let markPoint = CGPoint(x: 37, y: 4)
    static let stampPoint = CGPoint(x: 31, y: 63)

    static var card: CGPath {
        CGPath(roundedRect: CGRect(x: -size.width / 2, y: 0, width: size.width, height: size.height), cornerWidth: radius,
               cornerHeight: radius, transform: nil)
    }

    static var rule: CGPath { line([CGPoint(x: -37.5, y: ruleY), CGPoint(x: 37.5, y: ruleY)]) }

    static func ellipse(_ radii: CGSize) -> CGPath {
        CGPath(ellipseIn: CGRect(x: -radii.width, y: -radii.height, width: 2 * radii.width, height: 2 * radii.height), transform: nil)
    }

    /// An eye shut: resting on its line, or arched when he is happy. From the middle of the eye.
    static func shutEye(happy: Bool) -> CGPath {
        let path = CGMutablePath(), y: CGFloat = happy ? 3 : 0
        path.move(to: CGPoint(x: -9, y: y))
        path.addQuadCurve(to: CGPoint(x: 9, y: y), control: CGPoint(x: 0, y: y + (happy ? -15 : 10)))
        return path
    }

    /// The left one; the right one is its mirror image.
    static var squeezedEye: CGPath { line([CGPoint(x: -8, y: -7), CGPoint(x: 6, y: 0), CGPoint(x: -8, y: 7)]) }

    static var dizzyEye: CGPath {
        line((0...40).map { step in
            let part = CGFloat(step) / 40, angle = part * 4.6 * .pi, far = 1 + 10.5 * part
            return CGPoint(x: far * cos(angle), y: far * sin(angle))
        })
    }

    /// Where the cloud floats, and the cloud: two puffs that lead to it, and itself. (Beside him: over him are the last words of the chat.)
    static let cloudPoint = CGPoint(x: 90, y: 32)
    static var cloud: CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: -43, y: 14, width: 8, height: 8))
        path.addEllipse(in: CGRect(x: -34, y: 5, width: 11, height: 11))
        func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
        }
        path.move(to: CGPoint(x: -20, y: -2))
        curve(-28, -8, -24, -20, -13, -19)
        curve(-9, -30, 9, -31, 14, -21)
        curve(26, -24, 33, -9, 24, -2)
        curve(24, 9, 9, 12, 3, 6)
        curve(-5, 13, -18, 9, -20, -2)
        path.closeSubpath()
        return path
    }

    static var z: CGPath { line([CGPoint(x: -7, y: -7), CGPoint(x: 7, y: -7), CGPoint(x: -7, y: 7), CGPoint(x: 7, y: 7)]) }

    static var check: CGPath { line([CGPoint(x: -7.5, y: 0.5), CGPoint(x: -2, y: 6.5), CGPoint(x: 8, y: -6)]) }

    static var bang: CGPath {
        let path = CGMutablePath()
        path.addPath(line([CGPoint(x: 0, y: -8), CGPoint(x: 0, y: 1.5)]))
        path.addPath(line([CGPoint(x: 0, y: 8), CGPoint(x: 0, y: 8.1)]))
        return path
    }

    static var question: CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -5, y: -4.5))
        path.addCurve(to: CGPoint(x: 5, y: -4.5), control1: CGPoint(x: -5, y: -11), control2: CGPoint(x: 5, y: -11))
        path.addCurve(to: CGPoint(x: 0, y: 2.5), control1: CGPoint(x: 5, y: -1), control2: CGPoint(x: 0, y: -1))
        path.addPath(line([CGPoint(x: 0, y: 8.5), CGPoint(x: 0, y: 8.6)]))
        return path
    }

    private static func line(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        return path
    }
}
