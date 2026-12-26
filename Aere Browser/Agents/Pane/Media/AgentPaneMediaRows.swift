//
//  AgentPaneMediaRows.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) Where the pictures, videos and sounds of one answer stand: one picture alone, several in rows of one
//  height, what isn't shown as a line. In a file of its own because the iPhone app stands them the same way: nothing of the Mac app here.
//

import Foundation

nonisolated struct AgentPaneMediaRows: Equatable {
    /// How one stands: a picture of this size, or a line this wide.
    enum Shape: Equatable, Sendable {
        case picture(CGSize)
        case line(CGFloat)
    }

    static let gap: CGFloat = 8
    var lineHeight: CGFloat = 44
    /// Of a picture that stands alone.
    var most = CGSize(width: 520, height: 400)

    func frames(_ shapes: [Shape], width: CGFloat) -> [CGRect] {
        let width = max(40, width)
        let pictures = shapes.filter { if case .picture = $0 { true } else { false } }.count
        let row: CGFloat = width < 420 ? 130 : 180
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, tallest: CGFloat = 0
        for shape in shapes {
            let size: CGSize
            switch shape {
            case .line(let wide): size = CGSize(width: min(width, max(120, wide)), height: lineHeight)
            case .picture(let own):
                let own = CGSize(width: max(1, own.width), height: max(1, own.height))
                if pictures == 1 {
                    let scale = min(1, min(width, most.width) / own.width, most.height / own.height)
                    size = CGSize(width: max(28, (own.width * scale).rounded()), height: max(28, (own.height * scale).rounded()))
                } else {
                    // (Cut at the sides rather than a sliver or a banner.)
                    let height = min(row, max(28, own.height))
                    size = CGSize(width: min(width, 360, max(height * 0.6, (own.width / own.height * height).rounded())), height: height)
                }
            }
            if x > 0, x + size.width > width { x = 0; y += tallest + Self.gap; tallest = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + Self.gap
            tallest = max(tallest, size.height)
        }
        return frames
    }
}
