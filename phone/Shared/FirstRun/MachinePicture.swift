//
//  MachinePicture.swift
//  Aere for iPhone, both apps
//
//  (First run, 2026-12-24) The pictures of Your Machines on the Mac (`RemoteMachinePicture`), line for line: a Mac mini looks like a Mac
//  mini on both.
//

import Foundation
import SwiftUI

/// The same words as `RemoteMachineKind`, which only Aere Agents has.
nonisolated enum MachineKind: String, CaseIterable, Sendable {
    case mac, iMac, macMini, macBook, macStudio, macPro, linux, phone

    /// By what the person's Mac is called, for as long as nothing better is known: "Mac mini", "Sam's MacBook Pro".
    init(named name: String?) {
        let name = (name ?? "").lowercased().filter { !$0.isWhitespace }
        let all: [(String, MachineKind)] = [("macbook", .macBook), ("macmini", .macMini), ("macstudio", .macStudio), ("imac", .iMac), ("macpro", .macPro)]
        self = all.first { name.contains($0.0) }?.1 ?? .mac
    }
}

struct MachinePicture: View {
    /// The drawing's own size. Larger ones are scaled, so that they can grow and shrink.
    static let size = CGSize(width: 46, height: 40)

    let kind: MachineKind
    /// How thick its lines are, in the drawing's own size.
    var line: CGFloat = 1.7

    var body: some View {
        ZStack {
            ForEach(Array(Self.parts(kind).enumerated()), id: \.offset) { _, part in
                if let fill = part.fill { part.shape.fill(fill) }
                if part.hasLine { part.shape.stroke(Color.ink, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)) }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
    }

    /// The middle of what is drawn, and where it stands, from the top.
    static func middle(_ kind: MachineKind) -> CGFloat {
        switch kind {
        case .macMini: 21.75
        case .macBook: 20.75
        case .phone: 19.5
        case .macPro: 18.9
        default: 19.75
        }
    }
    static func foot(_ kind: MachineKind) -> CGFloat {
        switch kind {
        case .macMini: 31.5
        case .macBook, .macStudio: 34.5
        case .macPro, .linux, .phone: 36
        case .iMac, .mac: 35
        }
    }

    private struct Part {
        var shape: PenShape
        var fill: Color?
        var hasLine = true
    }

    /// `fill` nil: only its line.
    private static func pen(_ fill: Color? = nil, _ draw: @escaping @Sendable (inout Path) -> Void) -> Part { Part(shape: PenShape(draw: draw), fill: fill) }

    private static func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat, _ fill: Color) -> Part {
        pen(fill) { $0.addRoundedRect(in: CGRect(x: x, y: y, width: width, height: height), cornerSize: CGSize(width: radius, height: radius), style: .circular) }
    }

    private static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Part {
        var part = pen(.ink) { $0.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)) }
        part.hasLine = false
        return part
    }

    /// Lines from point to point.
    private static func lines(_ all: [(CGFloat, CGFloat)]..., fill: Color? = nil, isClosed: Bool = false) -> Part {
        let all = all.map { $0.map { CGPoint(x: $0.0, y: $0.1) } }
        return pen(fill) { path in
            for one in all {
                path.addLines(one)
                if isClosed { path.closeSubpath() }
            }
        }
    }

    private static func parts(_ kind: MachineKind) -> [Part] {
        switch kind {
        case .iMac, .mac:
            [box(5, 4, 36, 24, 3, .pictureBlue), lines([(5, 23), (41, 23)], [(20, 28), (19, 35), (27, 35), (26, 28)], [(15, 35.5), (31, 35.5)])]
        case .macBook:
            [pen(.pictureCoral) { $0.addPath(UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2, style: .circular).path(in: CGRect(x: 7, y: 7, width: 32, height: 21))) },
             lines([(3, 31.5), (43, 31.5), (41.5, 34.5), (4.5, 34.5)], fill: .card, isClosed: true),
             pen { path in
                 path.move(to: CGPoint(x: 19.5, y: 31.5))
                 path.addCurve(to: CGPoint(x: 26.5, y: 31.5), control1: CGPoint(x: 20, y: 32.7), control2: CGPoint(x: 26, y: 32.7))
             }]
        case .macMini:
            [box(6, 12, 34, 17, 5, .pictureMoss), lines([(6, 24), (40, 24)], [(11, 29), (11, 31.5), (35, 31.5), (35, 29)]), dot(12, 20, 1.4), dot(34, 26.5, 0.9)]
        case .macStudio:
            [box(7, 5, 32, 27, 5, .pictureHighlight), lines([(7, 26), (39, 26)], [(12, 32), (12, 34.5), (34, 34.5), (34, 32)]), dot(13, 21, 1.3), dot(18, 21, 1.3)]
        // (One with Linux isn't found from here. It gets a box as well.)
        case .macPro, .linux:
            [box(12, 4, 22, 29, 4, .pictureGray), lines([(15, 4), (15, 1.8), (31, 1.8), (31, 4)], [(15, 33), (15, 36)], [(31, 33), (31, 36)])]
                + [11, 17, 23].flatMap { y in [18, 23, 28].map { x in dot(x, y + 1, 1.5) } }
        case .phone: [box(14, 3, 18, 33, 5, .pictureBlue), lines([(20.5, 7), (25.5, 7)])]
        }
    }
}

nonisolated private struct PenShape: Shape {
    let draw: @Sendable (inout Path) -> Void
    func path(in rect: CGRect) -> Path {
        var path = Path()
        draw(&path)
        return path
    }
}
