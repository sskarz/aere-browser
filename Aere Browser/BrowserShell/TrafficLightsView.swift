//
//  TrafficLightsView.swift
//  Aere Browser
//
//  Scribble window controls replacing the hidden standard buttons. Each is a real NSButton that calls the
//  window directly (close via windowShouldClose: → close(), miniaturize(_:), zoom(_:)). The perform…
//  variants can't be used: they "click" the standard button, and with that button hidden they just beep.
//  Idle they are three inked circles; hovering the group fills close with the cursor red and shows the
//  glyphs. Option-click on zoom toggles full screen.
//

import AppKit
import SwiftUI

final class TrafficLightButton: ScribbleDrawnButton {
    enum Kind: String { case close, minimize, zoom }

    let kind: Kind
    var isGroupHovered = false { didSet { needsDisplay = true } }

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        let identifier: String
        let label: String
        switch kind {
        case .close: identifier = "aere.closeWindowButton"; label = "Close"
        case .minimize: identifier = "aere.minimizeWindowButton"; label = "Minimize"
        case .zoom: identifier = "aere.zoomWindowButton"; label = "Zoom"
        }
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(label)
        toolTip = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        target = self
        action = #selector(performWindowAction)
    }

    @objc func performWindowAction() {
        guard let window else { return }
        switch kind {
        case .close:
            if window.delegate?.windowShouldClose?(window) ?? true { window.close() }
        case .minimize:
            window.miniaturize(nil)
        case .zoom:
            if NSEvent.modifierFlags.contains(.option) {
                window.toggleFullScreen(nil)
            } else {
                window.zoom(nil)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let active = window?.isMainWindow ?? true || isGroupHovered
        let seed = AereTheme.seed(for: kind.rawValue)
        let circle = bounds.insetBy(dx: 1.2, dy: 1.2)
        let loop = ScribblePen.loop(in: circle, seed: seed, extraTurn: 0.08, tilt: 0, drift: 0.02, wobble: 0.02).cgPath

        let fill: AereTheme.Swatch
        if isGroupHovered {
            fill = kind == .close ? .accent : .ink
        } else {
            fill = .card
        }
        ctx.addEllipse(in: circle)
        ctx.setFillColor(fill.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(loop)
        ctx.setStrokeColor((active ? AereTheme.Swatch.ink : .inkFaint).cgColor(dark: dark))
        ctx.setLineWidth(1.3)
        ctx.strokePath()

        guard isGroupHovered else { return }
        let glyphRect = circle.insetBy(dx: 3.2, dy: 3.2)
        let glyph = CGMutablePath()
        switch kind {
        case .close:
            glyph.move(to: CGPoint(x: glyphRect.minX, y: glyphRect.minY))
            glyph.addLine(to: CGPoint(x: glyphRect.maxX, y: glyphRect.maxY))
            glyph.move(to: CGPoint(x: glyphRect.maxX, y: glyphRect.minY))
            glyph.addLine(to: CGPoint(x: glyphRect.minX, y: glyphRect.maxY))
        case .minimize:
            glyph.move(to: CGPoint(x: glyphRect.minX - 0.5, y: glyphRect.midY))
            glyph.addLine(to: CGPoint(x: glyphRect.maxX + 0.5, y: glyphRect.midY))
        case .zoom:
            glyph.move(to: CGPoint(x: glyphRect.minX - 0.5, y: glyphRect.midY))
            glyph.addLine(to: CGPoint(x: glyphRect.maxX + 0.5, y: glyphRect.midY))
            glyph.move(to: CGPoint(x: glyphRect.midX, y: glyphRect.minY - 0.5))
            glyph.addLine(to: CGPoint(x: glyphRect.midX, y: glyphRect.maxY + 0.5))
        }
        ctx.addPath(glyph)
        ctx.setStrokeColor(AereTheme.Swatch.onInk.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

final class TrafficLightsView: NSView {
    let closeButton = TrafficLightButton(kind: .close)
    let minimizeButton = TrafficLightButton(kind: .minimize)
    let zoomButton = TrafficLightButton(kind: .zoom)
    private var trackingArea: NSTrackingArea?
    private var observers: [NSObjectProtocol] = []

    static let buttonSize: CGFloat = 14
    static let spacing: CGFloat = 8
    static var fittingWidth: CGFloat { buttonSize * 3 + spacing * 2 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("aere.trafficLights")
        setAccessibilityIdentifier("aere.trafficLights")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Window controls")
        [closeButton, minimizeButton, zoomButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let size = Self.buttonSize
        let y = (bounds.height - size) / 2
        for (index, button) in [closeButton, minimizeButton, zoomButton].enumerated() {
            button.frame = NSRect(x: CGFloat(index) * (size + Self.spacing), y: y, width: size, height: size)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard let window else { return }
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.subviews.forEach { $0.needsDisplay = true }
                }
            })
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeAlways)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        [closeButton, minimizeButton, zoomButton].forEach { $0.isGroupHovered = hovered }
    }
}
