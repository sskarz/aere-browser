//
//  AgentPaneButton.swift
//  Aere Browser
//
//  (2026-12-11, owner: "there is no button that is obvious to me on how to spawn the ai agent stuff") The sidebar
//  footer's Agent button (`aere.agentPaneButton`), at the left end of the footer's one row: Aere's "Ink tap" mark, a
//  dot and the red wavy stroke it starts (2026-12-13 footer redesign; before that a pen nib, which stays as the
//  agent's cursor in the page). A click does what ⇧⌘A does. While the pane is open a red hand-drawn underline sits
//  under it (accessibility value "open" / "closed").
//
//  Until the pane has been opened once (`aere.agentPane.everOpened`), the button says hello once per launch, in the
//  first window that shows it: the mark boils (its scribble is redrawn with a new seed a few times a second) and pops, for about
//  two seconds, then it goes still. Reduce Motion and the XCTest host never start it.
//

import AppKit
import QuartzCore
import SwiftUI

final class AgentPaneButton: ScribbleIconButton {
    static let everOpenedKey = "aere.agentPane.everOpened"

    /// The pane is open in this button's window.
    var isPaneOpen = false {
        didSet {
            guard isPaneOpen != oldValue else { return }
            setAccessibilityValue(isPaneOpen ? "open" : "closed")
            glyphColor = isPaneOpen ? .ink : .inkSecondary
            if isPaneOpen { stopHello() }
            needsDisplay = true
        }
    }

    /// Tests: whether the hello is running.
    var isSayingHello: Bool { helloTimer != nil }
    private var helloTimer: Timer?
    private var helloStart: CFTimeInterval = 0
    private var baseSeed = 0
    private static var saidHelloThisLaunch = false
    static let helloDuration: CFTimeInterval = 2.2

    init() {
        super.init(glyph: .agent, identifier: "aere.agentPaneButton", label: "Agent")
        baseSeed = seed
        toolTip = "Ask an agent (⇧⌘A)"
        glyphColor = .inkSecondary
        setAccessibilityValue("closed")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// (2026-12-13 play-test) Opening the pane does real work on the main thread (it builds the pane and may start the
    /// agent), so a synchronous accessibility press ran past the client's timeout and VoiceOver reported an error
    /// although the pane opened. The press is answered at once and the click runs on the next turn.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.performClick(nil) }
        }
        return true
    }

    /// Records that the pane was opened at least once (the hello stops for good).
    static func noteOpened() {
        UserDefaults.standard.set(true, forKey: everOpenedKey)
    }

    private var motionAllowed: Bool {
        if AereTheme.reduceMotion { return false }
        if AereLaunchOptions.current.isUITesting { return false }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { stopHello(); return }
        guard !Self.saidHelloThisLaunch, motionAllowed, !UserDefaults.standard.bool(forKey: Self.everOpenedKey) else { return }
        // A beat after the window appears, so it reads as a wave rather than part of the launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            MainActor.assumeIsolated { self?.startHello() }
        }
    }

    private func startHello() {
        guard !Self.saidHelloThisLaunch, helloTimer == nil, window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
              !isPaneOpen else { return }
        Self.saidHelloThisLaunch = true
        helloStart = CACurrentMediaTime()
        // Line boil at ~8 fps (hand-drawn animation runs "on twos"), cheaper than a 30 fps clock.
        let timer = Timer(timeInterval: 1.0 / 8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickHello() }
        }
        RunLoop.main.add(timer, forMode: .common)
        helloTimer = timer
        tickHello()
    }

    private func tickHello() {
        let t = CACurrentMediaTime() - helloStart
        guard t < Self.helloDuration, motionAllowed else { stopHello(); return }
        seed = baseSeed &+ Int(t * 8) &+ 1
        needsDisplay = true
    }

    private func stopHello() {
        helloTimer?.invalidate()
        helloTimer = nil
        if seed != baseSeed { seed = baseSeed }
        needsDisplay = true
    }

    /// The mark's red stroke, in the same box the glyph is drawn in (`ScribbleIconButton.draw`).
    private func inkTip(_ ctx: CGContext) {
        let sink: CGFloat = isHighlighted ? 1 : 0
        let box = bounds.insetBy(dx: Self.glyphInset, dy: Self.glyphInset).offsetBy(dx: sink, dy: sink)
        ctx.addPath(ScribbleGlyph.agentTip(in: box, seed: seed))
        let swatch = isEnabled ? AereTheme.Swatch.accent : AereTheme.Swatch.inkFaint
        ctx.setFillColor(swatch.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fillPath()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return super.draw(dirtyRect) }
        if let helloTimer, helloTimer.isValid {
            // The mark pops: the whole glyph swells a little and settles (scale about the centre).
            let t = CACurrentMediaTime() - helloStart
            let wave = sin(min(1, t / Self.helloDuration) * .pi * 3) * (1 - t / Self.helloDuration)
            let scale = 1 + 0.12 * CGFloat(max(0, wave))
            ctx.saveGState()
            ctx.translateBy(x: bounds.midX, y: bounds.midY)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -bounds.midX, y: -bounds.midY)
            super.draw(dirtyRect)
            inkTip(ctx)
            ctx.restoreGState()
        } else {
            super.draw(dirtyRect)
            inkTip(ctx)
        }
        guard isPaneOpen else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let mark = NSRect(x: bounds.minX + 6, y: bounds.maxY - 4, width: bounds.width - 12, height: 3)
        ctx.addPath(ScribblePen.underline(in: mark, seed: baseSeed &+ 5).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}
