//
//  AgentPaneButton.swift
//  Aere Browser
//
//  The sidebar footer's Agents button (`aere.agentPaneButton`), at the left end of the footer's one row: Cue looking over an
//  edge (`CueButtonView` has what he does for the pointer, a press, the open pane and what the agents are doing). A click does
//  what ⇧⌘A does. Accessibility value "open" / "closed"; what waits for the person is its help.
//
//  (2026-12-11, owner: "there is no button that is obvious to me on how to spawn the ai agent stuff") Until the pane has been
//  opened once (`aere.agentPane.everOpened`), he says hello once per launch, in the first window that shows him: he comes up,
//  looks round and goes down again. Reduce Motion and the XCTest host never start it. (2026-12-24, owner) Until then the
//  mark was "Ink tap", a dot and a red stroke.
//

import AppKit

final class AgentPaneButton: ScribbleIconButton {
    static let everOpenedKey = "aere.agentPane.everOpened"

    /// The pane is open in this button's window.
    var isPaneOpen = false {
        didSet {
            guard isPaneOpen != oldValue else { return }
            setAccessibilityValue(isPaneOpen ? "open" : "closed")
            if isPaneOpen { stopHello() }
            peek.isSelected = isPaneOpen
        }
    }

    let peek = CueButtonView()
    /// Tests: whether the hello is running.
    var isSayingHello: Bool { hello != nil }
    private var hello: DispatchWorkItem?
    private static var saidHelloThisLaunch = false

    init() {
        super.init(glyph: .agent, identifier: "aere.agentPaneButton", label: "Agent")
        toolTip = "Ask an agent (⇧⌘A)"
        setAccessibilityValue("closed")
        addSubview(peek)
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
        if AereBuildIdentity.isXCTestHostProcess { return false }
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

    /// Comes up, looks left and right, blinks, and goes down again.
    private func startHello() {
        guard !Self.saidHelloThisLaunch, hello == nil, window?.isVisible == true, !isHiddenOrHasHiddenAncestor, !isPaneOpen else { return }
        Self.saidHelloThisLaunch = true
        sayHello([(0, { $0.isHovered = true }), (0.5, { $0.figure.look(-1, 0) }), (0.55, { $0.figure.look(1, 0) }),
                  (0.55, { $0.figure.look(0, 0); $0.figure.blink() }), (0.6, { _ in })])
    }

    private func sayHello(_ steps: [(wait: TimeInterval, move: (CueButtonView) -> Void)]) {
        guard let step = steps.first else { return stopHello() }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.motionAllowed else { self?.stopHello(); return }
                // (The pointer is there: he is with the person already.)
                if !self.isHovering { step.move(self.peek) }
                self.sayHello(Array(steps.dropFirst()))
            }
        }
        hello = work
        DispatchQueue.main.asyncAfter(deadline: .now() + step.wait, execute: work)
    }

    private func stopHello() {
        guard hello != nil else { return }
        hello?.cancel()
        hello = nil
        peek.isHovered = isHovering
    }

    // MARK: What the agents are doing

    private var lastFinish: Date?
    private var waiting = 0

    /// (An agent that has just finished makes him happy for a moment.)
    func show(_ agents: ProjectSectionModel.Agents) {
        peek.agents = agents.needYou > 0 ? .needYou : agents.isWorking ? .working : .resting
        if agents.needYou != waiting {
            waiting = agents.needYou
            setAccessibilityHelp(waiting > 0 ? "\(waiting) waiting for you" : toolTip)
        }
        guard let finish = agents.lastFinish, finish > lastFinish ?? .distantPast else { return }
        lastFinish = finish
        if Date().timeIntervalSince(finish) < CueButtonView.happyLength { peek.celebrate() }
    }

    // MARK: The pointer

    override func refreshHoverForCapture() {
        super.refreshHoverForCapture()
        if isHovering { hello?.cancel(); hello = nil }
        if hello == nil { peek.isHovered = isHovering && isEnabled }
    }

    override var isEnabled: Bool { didSet { peek.isEnabled = isEnabled } }

    override func layout() {
        super.layout()
        peek.frame = NSRect(x: ((bounds.width - CuePeek.box.width) / 2).rounded(), y: ((bounds.height - CuePeek.box.height) / 2).rounded(),
                            width: CuePeek.box.width, height: CuePeek.box.height)
    }

    /// Cue is the whole of it. (AppKit draws a button again whenever its press begins, ends or leaves it.)
    override func draw(_ dirtyRect: NSRect) { peek.isPressed = isHighlighted }
}
