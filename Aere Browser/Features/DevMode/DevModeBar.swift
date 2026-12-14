//
//  DevModeBar.swift
//  Aere Browser
//
//  (2026-12-10) The strip under the address pill on a developer page: the port in a small inked box and four
//  quick actions drawn as Scribble glyphs. Hidden on every other page. (The pill itself keeps its lock and Site
//  Settings button and its fit rules; the strip is a row of its own so a long address never pushes them out.)
//

import AppKit
import SwiftUI

enum DevModeAction: String, CaseIterable {
    case inspector, hardReload, capture, copyURL

    var identifier: String {
        switch self {
        case .inspector: "aere.devMode.inspector"
        case .hardReload: "aere.devMode.hardReload"
        case .capture: "aere.devMode.capture"
        case .copyURL: "aere.devMode.copyURL"
        }
    }

    var label: String {
        switch self {
        case .inspector: "Web Inspector"
        case .hardReload: "Reload Ignoring Cache"
        case .capture: "Capture Region"
        case .copyURL: "Copy URL"
        }
    }
}

/// A quick action's button: its own hand-drawn glyph (the shared glyph set has no inspector or viewfinder).
final class DevModeActionButton: ScribbleIconButton {
    let devAction: DevModeAction
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(action: DevModeAction) {
        self.devAction = action
        super.init(glyph: .reload, identifier: action.identifier, label: action.label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // (#1143) `ScribbleIconButton` already keeps the one hover area (`updateTrackingAreas` → `refreshHoverArea`);
    // a second area here was added again after every resize. The overrides below only note the hover.
    /// (2026-12-14) Like every hover view of the window: no highlight under a capture picker's veil.
    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); pointerInside = true; refreshOwnHover() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); pointerInside = false; refreshOwnHover() }
    override func refreshHoverForCapture() {
        super.refreshHoverForCapture()
        refreshOwnHover()
    }
    private func refreshOwnHover() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }

    private func glyphPath(in r: CGRect) -> CGPath {
        let path = CGMutablePath()
        let s = min(r.width, r.height)
        switch devAction {
        case .inspector:
            // "</>": two angle brackets and a slash.
            let h = s * 0.2, w = s * 0.14
            ScribblePen.stroke(path, CGPoint(x: r.midX - s * 0.12, y: r.midY - h), CGPoint(x: r.midX - s * 0.12 - w, y: r.midY), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: r.midX - s * 0.12 - w, y: r.midY), CGPoint(x: r.midX - s * 0.12, y: r.midY + h), seed: seed &+ 1)
            ScribblePen.stroke(path, CGPoint(x: r.midX + s * 0.12, y: r.midY - h), CGPoint(x: r.midX + s * 0.12 + w, y: r.midY), seed: seed &+ 2)
            ScribblePen.stroke(path, CGPoint(x: r.midX + s * 0.12 + w, y: r.midY), CGPoint(x: r.midX + s * 0.12, y: r.midY + h), seed: seed &+ 3)
            ScribblePen.stroke(path, CGPoint(x: r.midX + s * 0.05, y: r.midY - h * 1.1), CGPoint(x: r.midX - s * 0.05, y: r.midY + h * 1.1), seed: seed &+ 4)
        case .hardReload:
            // The reload arrow with a bar under it ("not from the cache").
            path.addPath(ScribbleGlyph.reload.path(in: r.offsetBy(dx: 0, dy: -s * 0.06), seed: seed))
            ScribblePen.stroke(path, CGPoint(x: r.midX - s * 0.2, y: r.midY + s * 0.36), CGPoint(x: r.midX + s * 0.2, y: r.midY + s * 0.36), seed: seed &+ 5)
        case .capture:
            // A viewfinder: four corners.
            let box = r.insetBy(dx: s * 0.24, dy: s * 0.24)
            let c = s * 0.16
            for (i, corner) in [(box.minX, box.minY, 1.0, 1.0), (box.maxX, box.minY, -1.0, 1.0),
                                (box.minX, box.maxY, 1.0, -1.0), (box.maxX, box.maxY, -1.0, -1.0)].enumerated() {
                ScribblePen.stroke(path, CGPoint(x: corner.0, y: corner.1), CGPoint(x: corner.0 + c * corner.2, y: corner.1), seed: seed &+ i * 2)
                ScribblePen.stroke(path, CGPoint(x: corner.0, y: corner.1), CGPoint(x: corner.0, y: corner.1 + c * corner.3), seed: seed &+ i * 2 &+ 1)
            }
        case .copyURL:
            path.addPath(ScribbleGlyph.copy.path(in: r, seed: seed))
        }
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let box = bounds.insetBy(dx: 2, dy: 2).offsetBy(dx: sink, dy: sink)
        if (hovering || isHighlighted) && isEnabled {
            ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 7, seed: seed, wobble: 0.5, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.45)!)
            ctx.fillPath()
        }
        ctx.addPath(glyphPath(in: box))
        ctx.setStrokeColor((isEnabled ? glyphColor : .inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// The port in a small inked box (`aere.devModePortBadge`, value = the port).
final class DevModePortBadgeView: ScribbleDrawnView {
    private(set) var port: Int?
    private var text = ""

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.devModePortBadge", label: "Port")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue("")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static let font = AereTheme.nsBodyFont(size: 12, weight: .semibold)

    var idealWidth: CGFloat {
        port == nil ? 0 : ((text as NSString).size(withAttributes: [.font: Self.font]).width + 18).rounded(.up)
    }

    func setPort(_ port: Int?) {
        guard port != self.port else { return }
        self.port = port
        text = port.map { ":\($0)" } ?? ""
        isHidden = port == nil
        setAccessibilityValue(port.map(String.init) ?? "")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard port != nil, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = bounds.insetBy(dx: 1, dy: 2)
        let seed = AereTheme.seed(for: "devModePort")
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 7, seed: seed, wobble: 0.4, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 7, seed: seed, wobble: 0.4, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.hairline)
        ctx.strokePath()
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2), withAttributes: attributes)
    }
}

/// The strip (`aere.devModeBar`, value "developer" while it shows).
final class DevModeBarView: NSView {
    static let height: CGFloat = 30
    var onAction: ((DevModeAction) -> Void)?
    let portBadge = DevModePortBadgeView()
    let buttons: [DevModeActionButton] = DevModeAction.allCases.map { DevModeActionButton(action: $0) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.devModeBar", label: "Developer tools")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue("developer")
        addSubview(portBadge)
        for button in buttons {
            button.target = self
            button.action = #selector(pressed(_:))
            button.lineWidth = 1.4
            addSubview(button)
        }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    @objc private func pressed(_ sender: DevModeActionButton) { onAction?(sender.devAction) }

    override func layout() {
        super.layout()
        // The buttons keep the strip's right end; the badge takes what is left (never past its own text, and at
        // the narrowest sidebar a five-digit port gets less room, not the buttons' place).
        let buttonsWidth = CGFloat(buttons.count) * 28
        let buttonsStart = max(4, bounds.width - 4 - buttonsWidth)
        let badgeWidth = min(portBadge.idealWidth, max(0, buttonsStart - 4 - 4))
        portBadge.frame = NSRect(x: 4, y: 0, width: badgeWidth, height: bounds.height)
        var x = buttonsStart
        for button in buttons {
            button.frame = NSRect(x: x, y: (bounds.height - 28) / 2, width: 28, height: 28)
            x += 28
        }
    }
}
