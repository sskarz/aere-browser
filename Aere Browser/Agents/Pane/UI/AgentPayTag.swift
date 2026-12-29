//
//  AgentPayTag.swift
//  Aere Browser
//
//  (2026-12-27) The small tag that says what pays for a model (`AgentPay`): on the model in the message box and over the models in its menu.
//  Told apart by shape as well as words: a key is filled and has a key on it, a balance has a dashed line, what is free has none.
//

import AereAgentKit
import AppKit

enum AgentPayTag {
    static let height: CGFloat = 18
    private static var font: NSFont { AereTheme.nsBodyFont(size: 11, weight: .semibold) }
    private static let keySide: CGFloat = 11

    static func width(_ pay: AgentPay) -> CGFloat {
        let words = ceil((pay.name as NSString).size(withAttributes: [.font: font]).width)
        return words + (pay.isFree ? 0 : 12) + (pay.isKey ? keySide + 3 : 0)
    }

    /// `point`: its left end, halfway down.
    static func draw(_ pay: AgentPay, at point: CGPoint, _ ctx: CGContext, dark: Bool) {
        let box = CGRect(x: point.x, y: point.y - height / 2, width: width(pay), height: height)
        let ink = AereTheme.Swatch.ink, words: AereTheme.Swatch = pay.isKey ? .card : pay.isFree ? .inkSecondary : .ink
        var x = box.minX
        ctx.saveGState()
        if !pay.isFree {
            x += 6
            ctx.addPath(CGPath(roundedRect: pay.isKey ? box : box.insetBy(dx: 0.7, dy: 0.7), cornerWidth: 7, cornerHeight: 7, transform: nil))
            if pay.isKey {
                ctx.setFillColor(ink.cgColor(dark: dark))
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(ink.cgColor(dark: dark))
                ctx.setLineWidth(1.3)
                if pay.isPerUse { ctx.setLineDash(phase: 0, lengths: [3, 2.2]) }
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
        if pay.isKey {
            drawKey(CGRect(x: x, y: box.midY - keySide / 2, width: keySide, height: keySide), ctx, words.cgColor(dark: dark))
            x += keySide + 3
        }
        let text = pay.name as NSString, attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: words.resolved(dark: dark)]
        text.draw(at: NSPoint(x: x, y: box.midY - text.size(withAttributes: attributes).height / 2), withAttributes: attributes)
    }

    /// The iPhone's (`PenIcon.key`): a ring, its stem and one tooth.
    private static func drawKey(_ rect: CGRect, _ ctx: CGContext, _ color: CGColor) {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + y / 24 * rect.height) }
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        let corner = at(3, 10.5), side = rect.width * 10 / 24
        ctx.addEllipse(in: CGRect(x: corner.x, y: corner.y, width: side, height: side))
        for (from, to) in [(at(11.5, 12), at(20.5, 3.5)), (at(16.5, 7.3), at(19.5, 10.3))] {
            ctx.move(to: from)
            ctx.addLine(to: to)
        }
        ctx.strokePath()
        ctx.restoreGState()
    }
}
