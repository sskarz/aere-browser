//
//  ScreenShareMarks.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) While another device looks at a display of this Mac: a red line all round it, and at its top a pill
//  with that device's name and Stop. Over every app and in every Space. The device itself doesn't see them (`windows`).
//
//    `aere.screenShare.pill`, `aere.screenShare.stop`
//

import AereAgentKit
import AppKit
import SwiftUI

@MainActor
final class ScreenShareMarks {
    static let shared = ScreenShareMarks()

    private var lines: [CGDirectDisplayID: NSPanel] = [:]
    private var pills: [String: NSPanel] = [:]
    private var onStop: ((String) -> Void)?
    private var madeWayAt: TimeInterval = -10

    /// What the camera leaves out.
    var windows: Set<CGWindowID> { Set((Array(lines.values) + Array(pills.values)).map { CGWindowID($0.windowNumber) }) }

    /// The person at this Mac sees that this one looks. Without that no picture goes out.
    func shows(_ share: ScreenShare) -> Bool {
        pills[share.device]?.isVisible == true && share.screen?.displayID.map { lines[$0]?.isVisible == true } == true
    }

    /// A device presses where a pill is, which it doesn't see: the press goes to what is under it. Only for a moment, for Stop belongs to the
    /// person here. `point`: from the top left of the main display, as macOS counts for events.
    func makeWay(at point: CGPoint) {
        // (Not again and again: Stop has to be there for the person.)
        let now = ProcessInfo.processInfo.systemUptime
        guard now - madeWayAt > 1.6 else { return }
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        for pill in pills.values where !pill.ignoresMouseEvents && pill.frame.contains(NSPoint(x: point.x, y: height - point.y)) {
            madeWayAt = now
            pill.ignoresMouseEvents = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak pill] in
                // (One that leaves stays that way.)
                MainActor.assumeIsolated { if let self, let pill, self.pills.values.contains(where: { $0 === pill }) { pill.ignoresMouseEvents = false } }
            }
        }
    }

    /// Before a camera starts, so that it can leave them out.
    func show(_ shares: [ScreenShare], onStop: @escaping (String) -> Void) {
        self.onStop = onStop
        let screens = NSScreen.screens
        var shown: [(share: ScreenShare, screen: NSScreen)] = []
        for share in shares { if let screen = share.screen ?? screens.first { shown.append((share, screen)) } }

        let displays = Set(shown.compactMap(\.screen.displayID))
        for (id, line) in lines where !displays.contains(id) {
            leave(line)
            lines[id] = nil
        }
        for id in displays {
            guard let screen = screens.first(where: { $0.displayID == id }) else { continue }
            let line = lines[id] ?? {
                let panel = panel(ScreenLineView(frame: NSRect(origin: .zero, size: screen.frame.size)))
                panel.ignoresMouseEvents = true
                lines[id] = panel
                come(panel, from: screen.frame)
                return panel
            }()
            if line.frame != screen.frame { line.setFrame(screen.frame, display: true) }
            if !line.isVisible { line.orderFrontRegardless() }
        }

        let devices = Set(shown.map(\.share.device))
        for (device, pill) in pills where !devices.contains(device) {
            leave(pill)
            pills[device] = nil
        }
        var below: [CGDirectDisplayID: CGFloat] = [:]
        for (share, screen) in shown {
            let id = screen.displayID ?? 0
            let known = pills[share.device], view = known?.contentView as? ScreenPillView ?? ScreenPillView(share.name) { [weak self, device = share.device] in self?.onStop?(device) }
            let size = view.intrinsicContentSize, down = below[id, default: 10]
            below[id] = down + size.height + 6
            let place = NSRect(x: (screen.visibleFrame.midX - size.width / 2).rounded(), y: screen.visibleFrame.maxY - down - size.height, width: size.width, height: size.height)
            if let known {
                if known.frame != place { known.setFrame(place, display: true) }
                if !known.isVisible { known.orderFrontRegardless() }
            } else {
                let panel = panel(view)
                pills[share.device] = panel
                come(panel, from: place, by: 14)
            }
        }
    }

    private func panel(_ view: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        // They stay when Aere is hidden.
        panel.canHide = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    private func come(_ panel: NSPanel, from place: NSRect, by down: CGFloat = 0) {
        let isCalm = AereTheme.reduceMotion
        panel.alphaValue = 0
        panel.setFrame(isCalm ? place : place.offsetBy(dx: 0, dy: down), display: true)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(place, display: true)
        }
    }

    private func leave(_ panel: NSPanel) {
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } })
    }
}

/// The line round the display.
private final class ScreenLineView: FlippedView {
    static let width: CGFloat = 3
    override func draw(_ dirtyRect: NSRect) {
        AereTheme.Swatch.accent.nsColor.setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: Self.width / 2, dy: Self.width / 2))
        path.lineWidth = Self.width
        path.stroke()
    }
}

/// "Sam's iPhone", and Stop.
final class ScreenPillView: FlippedDrawnView {
    private let label: NSTextField
    private let stop = StopButton(frame: .zero)
    /// (The first press counts, whichever app is in front.)
    private final class StopButton: ScribbleNSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    private let onStop: () -> Void

    init(_ name: String, onStop: @escaping () -> Void) {
        self.onStop = onStop
        label = NSTextField(labelWithString: name)
        label.font = AereTheme.nsBodyFont(size: 12.5, weight: .semibold)
        label.textColor = AereTheme.Swatch.ink.nsColor
        label.lineBreakMode = .byTruncatingMiddle
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.screenShare.pill", label: "\(name) sees this screen")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        stop.title = "Stop"
        stop.style = .primary
        stop.seed = AereTheme.seed(for: "aere.screenShare.stop")
        ScribbleLabels.identify(stop, "aere.screenShare.stop", label: "Stop")
        stop.target = self
        stop.action = #selector(stopPressed)
        addSubview(label)
        addSubview(stop)
        frame.size = intrinsicContentSize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func stopPressed() { onStop() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 16 + min(240, ceil(label.intrinsicContentSize.width)) + 12 + stop.intrinsicContentSize.width + 8, height: stop.intrinsicContentSize.height + 14)
    }

    override func layout() {
        super.layout()
        let button = stop.intrinsicContentSize, text = label.intrinsicContentSize
        stop.frame = NSRect(x: bounds.width - 8 - button.width, y: (bounds.height - button.height) / 2, width: button.width, height: button.height)
        label.frame = NSRect(x: 16, y: (bounds.height - text.height) / 2, width: stop.frame.minX - 12 - 16, height: text.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: (bounds.height - 4) / 2, seed: AereTheme.seed(for: "aere.screenShare.pill"), wobble: 0.5, outline: true).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.drawPath(using: .fillStroke)
    }
}
