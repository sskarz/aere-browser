//
//  ListenPlayerView.swift
//  Aere Browser
//
//  (Reading round 2026-12-10, Listen to Page) The small Scribble player card at the bottom of the page card:
//  previous paragraph, play / pause, next paragraph, the page's title and where the reading is, speed, voice, close.
//  It stays while the user switches tabs (the session keeps speaking) and goes when the session ends.
//
//  Ids: `aere.listenPlayer` (value "preparing" / "playing" / "paused"), `aere.listenBack`, `aere.listenPlayPause`,
//  `aere.listenForward`, `aere.listenTitle`, `aere.listenProgress`, `aere.listenSpeed` (items `aere.listenSpeed.<x>`,
//  e.g. `aere.listenSpeed.1.5`), `aere.listenVoice` (items `aere.listenVoice.<voice identifier>`), `aere.listenClose`.
//

import AppKit

final class ListenPlayerView: NSView {
    static let identifier = "aere.listenPlayer"
    static let size = NSSize(width: 500, height: 64)

    let backButton = ScribbleIconButton(glyph: .back, identifier: "aere.listenBack", label: "Previous Paragraph")
    let playPauseButton = ScribbleIconButton(glyph: .pause, identifier: "aere.listenPlayPause", label: "Pause")
    let forwardButton = ScribbleIconButton(glyph: .forward, identifier: "aere.listenForward", label: "Next Paragraph")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.listenClose", label: "Stop Listening")
    let speedButton = ScribbleMenuButton(identifier: "aere.listenSpeed", title: "1×")
    let voiceButton = ScribbleMenuButton(identifier: "aere.listenVoice", title: "Voice")
    private let titleLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)
    private let progressLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private weak var controller: ListenToPage?
    private var binding: ObservationLoop?
    private var frameObserver: NSObjectProtocol?
    private var cardFrameObserver: NSObjectProtocol?

    init(controller: ListenToPage) {
        self.controller = controller
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        ScribbleLabels.identify(self, Self.identifier, label: "Listen to Page")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(titleLabel, "aere.listenTitle")
        ScribbleLabels.identify(progressLabel, "aere.listenProgress")
        for label in [titleLabel, progressLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.isSelectable = false
        }
        backButton.target = self
        backButton.action = #selector(backPressed)
        playPauseButton.target = self
        playPauseButton.action = #selector(playPausePressed)
        forwardButton.target = self
        forwardButton.action = #selector(forwardPressed)
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        speedButton.menuProvider = { [weak self] in self?.speedMenu() ?? NSMenu() }
        voiceButton.menuProvider = { [weak self] in self?.voiceMenu() ?? NSMenu() }
        [backButton, playPauseButton, forwardButton, titleLabel, progressLabel, speedButton, voiceButton, closeButton]
            .forEach(addSubview)
        binding = ObservationLoop { [weak self] in self?.update() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // Clicks on the card never fall through to the page.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        frameObserver = nil
        if let cardFrameObserver { NotificationCenter.default.removeObserver(cardFrameObserver) }
        cardFrameObserver = nil
        guard let superview else {
            binding?.cancel()
            return
        }
        superview.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: superview,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        if let root = superview as? BrowserRootView {
            root.container.postsFrameChangedNotifications = true
            cardFrameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: root.container,
                                                                       queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            }
        }
    }

    /// Bottom centre of the page card, inside the window.
    func place() {
        guard let root = superview as? BrowserRootView else { return }
        let card = root.settledCardRect
        let width = min(Self.size.width, max(260, card.width - 28))
        let x = card.midX - width / 2
        let y = root.isFlipped ? card.maxY - Self.size.height - 16 : card.minY + 16
        let placed = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: Self.size.height)
        guard placed != frame else { return }
        frame = placed
        needsLayout = true
        needsDisplay = true
    }

    // MARK: State

    private func update() {
        guard let controller else { return }
        let status = controller.status
        setAccessibilityValue(status.rawValue)
        let playing = status == .playing
        playPauseButton.glyph = playing || status == .preparing ? .pause : .play
        let label = playing ? "Pause" : "Play"
        playPauseButton.setAccessibilityLabel(label)
        playPauseButton.toolTip = label
        playPauseButton.isEnabled = status != .preparing
        backButton.isEnabled = controller.plan != nil
        forwardButton.isEnabled = controller.canSkipForward
        titleLabel.stringValue = controller.plan?.title.isEmpty == false ? controller.plan!.title : controller.title
        if let plan = controller.plan {
            let paragraph = controller.currentSentence.map { $0.paragraph + 1 } ?? 1
            var text = "Paragraph \(paragraph) of \(plan.paragraphs.count)"
            if controller.isPausedByMute { text += " · paused while the tab is muted" }
            progressLabel.stringValue = text
        } else {
            progressLabel.stringValue = "Getting the page ready…"
        }
        speedButton.title = ListenSpeed.label(controller.speed)
        let voice = controller.voices.first { $0.identifier == controller.voiceIdentifier }
        voiceButton.title = voice?.name ?? "Default Voice"
        needsLayout = true
    }

    private func speedMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for value in ListenSpeed.all {
            let item = ClosureMenuItem(title: ListenSpeed.label(value), identifier: "aere.listenSpeed.\(String(format: "%g", value))") {
                ListenToPage.shared.setSpeed(value)
            }
            item.state = value == controller?.speed ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func voiceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let voices = controller?.voices ?? []
        if voices.isEmpty {
            let none = NSMenuItem(title: "No voices installed for this language", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for voice in voices {
            let item = ClosureMenuItem(title: "\(voice.name) (\(voice.language))", identifier: "aere.listenVoice.\(voice.identifier)") {
                ListenToPage.shared.setVoice(voice.identifier)
            }
            item.state = voice.identifier == controller?.voiceIdentifier ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Actions

    @objc private func backPressed() { controller?.skipBack() }
    @objc private func playPausePressed() { controller?.togglePlayPause() }
    @objc private func forwardPressed() { controller?.skipForward() }
    @objc private func closePressed() { controller?.stop(.closed) }

    // MARK: Layout and drawing

    private var face: NSRect {
        let off = AereTheme.compactShadowOffset
        return NSRect(x: 1.5, y: 1.5, width: bounds.width - off - 3, height: bounds.height - off - 3)
    }

    override func layout() {
        super.layout()
        let face = face
        let midY = face.midY
        var x = face.minX + 12
        for button in [backButton, playPauseButton, forwardButton] {
            button.frame = NSRect(x: x, y: midY - 14, width: 28, height: 28)
            x += 32
        }
        closeButton.frame = NSRect(x: face.maxX - 10 - 28, y: midY - 14, width: 28, height: 28)
        var right = closeButton.frame.minX - 8
        let voiceWidth = min(130, max(70, voiceButton.intrinsicContentSize.width))
        voiceButton.frame = NSRect(x: right - voiceWidth, y: midY - 13, width: voiceWidth, height: 26)
        right = voiceButton.frame.minX - 6
        let speedWidth = max(44, speedButton.intrinsicContentSize.width)
        speedButton.frame = NSRect(x: right - speedWidth, y: midY - 13, width: speedWidth, height: 26)
        right = speedButton.frame.minX - 10
        let textX = x + 6
        let textWidth = max(0, right - textX)
        let titleHeight = titleLabel.fittingSize.height
        let progressHeight = progressLabel.fittingSize.height
        let top = midY - (titleHeight + progressHeight + 1) / 2
        titleLabel.frame = NSRect(x: textX, y: top, width: textWidth, height: titleHeight)
        progressLabel.frame = NSRect(x: textX, y: top + titleHeight + 1, width: textWidth, height: progressHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleCardPainter.drawCard(ctx, rect: face, seed: AereTheme.seed(for: Self.identifier), dark: dark,
                                     radius: AereTheme.compactCornerRadius, offset: AereTheme.compactShadowOffset)
    }
}
