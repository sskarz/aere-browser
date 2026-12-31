//
//  RemoteMachineIcon.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) A picture for each kind of machine: a MacBook looks like a MacBook, a Mac mini like a Mac mini.
//  In Settings, in the sidebar, where a new project is made and on the page of a project of another machine.
//

import AereAgentKit
import AppKit

enum RemoteMachinePicture {
    /// The drawing's own size.
    static let size = CGSize(width: 46, height: 40)

    private struct Part {
        var path: CGPath
        var fill: AereTheme.Swatch?
        var line: CGFloat = 1.7
    }

    /// Fills `rect`, keeping its proportions.
    static func draw(_ kind: RemoteMachineKind, in rect: CGRect, _ ctx: CGContext, dark: Bool) {
        guard ScribblePen.isFiniteRect(rect) else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2)
        ctx.scaleBy(x: scale, y: scale)
        // Small ones keep a line that can be seen.
        let thicker = max(1, 0.72 / scale)
        for part in parts(kind) {
            if let fill = part.fill { ScribbleFlat.fill(ctx, part.path, fill, dark: dark) }
            if part.line > 0 { ScribbleFlat.stroke(ctx, part.path, .ink, width: part.line * thicker, dark: dark) }
        }
    }

    private static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Part {
        Part(path: CGPath(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius), transform: nil), fill: .ink, line: 0)
    }

    private static func pen(_ data: String, _ fill: AereTheme.Swatch? = nil) -> Part { Part(path: PicturePath.path(data), fill: fill) }

    private static func parts(_ kind: RemoteMachineKind) -> [Part] {
        switch kind {
        // One this Aere has no picture of is most likely a laptop or a desktop with a screen: the screen says "a Mac".
        case .iMac, .mac: [Part(path: box(5, 4, 36, 24, 3), fill: .pictureBlue), pen("M5 23H41M20 28L19 35H27L26 28M15 35.5H31")]
        case .macBook: [pen("M9 7H37A2 2 0 0 1 39 9V28H7V9A2 2 0 0 1 9 7Z", .pictureCoral), pen("M3 31.5H43L41.5 34.5H4.5Z", .settingsCard), pen("M19.5 31.5C20 32.7 26 32.7 26.500 31.5")]
        case .macMini: [Part(path: box(6, 12, 34, 17, 5), fill: .pictureMoss), pen("M6 24H40M11 29V31.5H35V29"), dot(12, 20, 1.4), dot(34, 26.5, 0.9)]
        case .macStudio: [Part(path: box(7, 5, 32, 27, 5), fill: .pictureHighlight), pen("M7 26H39M12 32V34.5H34V32"), dot(13, 21, 1.3), dot(18, 21, 1.3)]
        case .macPro: [Part(path: box(12, 4, 22, 29, 4), fill: .settingsField), pen("M15 4V1.8H31V4M15 33V36M31 33V36")]
            + [11, 17, 23].flatMap { y in [18, 23, 28].map { x in dot(x, y + 1, 1.5) } }
        case .linux:
            [pen("M23 3.5C18 3.500 16 7 16 11.5C16 16.5 9.5 20.5 9.5 28C9.5 33 15.5 36 23 36C30.5 36 36.5 33 36.5 28C36.5 20.5 30 16.5 30 11.5C30 7 28 3.500 23 3.5Z", .settingsField),
             pen("M23 16C18 19 16 23 16.5 28C16.8 31 19.5 33 23 33C26.5 33 29.2 31 29.500 28C30 23 28 19 23 16Z", .settingsCard),
             pen("M19.8 13.3H26.2L23 16.8Z", .pictureHighlight), dot(20.3, 10, 1.3), dot(25.7, 10, 1.3)]
        case .phone: [Part(path: box(14, 3, 18, 33, 5), fill: .pictureBlue), pen("M20.5 7H25.5")]
        }
    }
}

/// The picture as a view. It says nothing to VoiceOver: the machine's name stands beside it.
final class RemoteMachineIconView: NSView {
    var kind: RemoteMachineKind { didSet { if kind != oldValue { needsDisplay = true } } }
    /// A green dot at its corner: it is connected.
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true } } }
    private let size: NSSize

    init(_ kind: RemoteMachineKind, width: CGFloat = 40) {
        self.kind = kind
        size = NSSize(width: width, height: (width * RemoteMachinePicture.size.height / RemoteMachinePicture.size.width).rounded())
        super.init(frame: NSRect(origin: .zero, size: size))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { size }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        RemoteMachinePicture.draw(kind, in: bounds, ctx, dark: dark)
        guard isOn else { return }
        let side: CGFloat = bounds.width < 30 ? 7 : 9
        let dot = CGPath(ellipseIn: CGRect(x: bounds.maxX - side - 1, y: bounds.maxY - side - 1, width: side, height: side), transform: nil)
        ScribbleFlat.fill(ctx, dot, .settingsTileMoss, dark: dark)
        ScribbleFlat.stroke(ctx, dot, .settingsCard, width: 1.6, dark: dark)
    }
}
