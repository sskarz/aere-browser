//
//  MediaControlsView.swift
//  Aere Browser
//
//  The sidebar mini-player / media card (M5): when a tab you aren't looking at has media (playing, or paused from
//  here), a small card above the sidebar footer shows its title (click to jump to the tab), mute, and Picture in
//  Picture enter/exit. State comes from AerePageScript's media reports (TabWebState.media); the buttons run
//  `window.__aereMedia` in Aere's script world — plain DOM media calls, no private API. Exiting PiP uses
//  WKWebView.closeAllMediaPresentations.
//
//  (Media controls 2026-12-13) A transport row under the title: previous track, skip back 10 s, play / pause, skip
//  forward 10 s, next track. Previous / next show only where the page offers track changes
//  (`MediaState.offersTrackChange`); the skips only where the media can seek. Under it a timeline (the miniplayer's
//  Scribble scrubber) with the elapsed and remaining time, kept moving between the page's reports by extrapolating
//  `MediaState.elapsed()`. A live stream shows "Live" instead of a timeline (skips stay inside its seekable window,
//  never past the live edge).
//

import AppKit
import Foundation

final class MediaControlsView: NSView {
    let titleButton = NSButton(title: "", target: nil, action: nil)
    let playPauseButton = ScribbleIconButton(glyph: .pause, identifier: "aere.mediaPlayPauseButton", label: "Pause")
    let muteButton = ScribbleIconButton(glyph: .speaker, identifier: "aere.mediaMuteButton", label: "Mute")
    let pipButton = ScribbleIconButton(glyph: .pip, identifier: "aere.mediaPiPButton", label: "Picture in Picture")
    let exitPiPButton = ScribbleIconButton(glyph: .pipExit, identifier: "aere.mediaExitPiPButton",
                                           label: "Exit Picture in Picture")
    let previousTrackButton = ScribbleIconButton(glyph: .previousTrack, identifier: "aere.mediaPreviousTrackButton",
                                                 label: "Previous Track")
    let nextTrackButton = ScribbleIconButton(glyph: .nextTrack, identifier: "aere.mediaNextTrackButton",
                                             label: "Next Track")
    let skipBackButton = MiniplayerSkipButton(direction: .backward, identifier: "aere.mediaSkipBackButton",
                                              label: "Skip Back 10 Seconds")
    let skipForwardButton = MiniplayerSkipButton(direction: .forward, identifier: "aere.mediaSkipForwardButton",
                                                 label: "Skip Forward 10 Seconds")
    let timeline = MiniplayerScrubBarView(identifier: "aere.mediaTimeline", label: "Timeline")
    let elapsedLabel = ScribbleLabels.body("0:00", size: 10.5, swatch: .inkSecondary, weight: .medium)
    let remainingLabel = ScribbleLabels.body("-0:00", size: 10.5, swatch: .inkSecondary, weight: .medium)
    let liveLabel = ScribbleLabels.body("Live", size: 11, swatch: .inkSecondary, weight: .semibold)

    var onSelect: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onMute: (() -> Void)?
    var onPiP: (() -> Void)?
    var onExitPiP: (() -> Void)?
    /// Skip by ± seconds.
    var onSkip: ((Double) -> Void)?
    /// Seek to a time (seconds).
    var onSeek: ((Double) -> Void)?
    /// Previous (false) / next (true) track.
    var onChangeTrack: ((Bool) -> Void)?

    /// The media last applied (its time is extrapolated between reports).
    private(set) var media: MediaState?
    /// A seek the timeline asked for, and when: shown until the page reports after it, so the thumb doesn't jump back
    /// to the position before the seek in between.
    private var pendingSeek: (seconds: Double, at: TimeInterval)?
    private var clockTimer: Timer?
    /// How often the elapsed time and the timeline move while playing.
    static let clockTick: TimeInterval = 0.5

    private static let rowHeight: CGFloat = 26
    private static let transportHeight: CGFloat = 28
    private static let timelineHeight: CGFloat = 18
    private static let padding: CGFloat = 5

    /// The card's height for `media` (the timeline row only when there is a timeline or a live stream).
    static func height(for media: MediaState?) -> CGFloat {
        var height = padding + rowHeight + 2 + transportHeight + padding + AereTheme.compactShadowOffset
        if let media, media.hasTimeline || media.isLive { height += timelineHeight + 2 }
        return height
    }

    /// The height the sidebar gives this card now.
    var preferredHeight: CGFloat { Self.height(for: media) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.mediaControlsBar", label: "Now Playing")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        titleButton.isBordered = false
        titleButton.alignment = .left
        titleButton.lineBreakMode = .byTruncatingTail
        titleButton.focusRingType = .none
        titleButton.target = self
        titleButton.action = #selector(selectAction)
        ScribbleLabels.identify(titleButton, "aere.mediaControlsTitle", label: "Go to Tab")
        for (button, action) in [(playPauseButton, #selector(playPauseAction)), (muteButton, #selector(muteAction)),
                                 (pipButton, #selector(pipAction)), (exitPiPButton, #selector(exitPiPAction)),
                                 (previousTrackButton, #selector(previousTrackAction)),
                                 (nextTrackButton, #selector(nextTrackAction)),
                                 (skipBackButton, #selector(skipBackAction)),
                                 (skipForwardButton, #selector(skipForwardAction))] {
            button.target = self
            button.action = action
        }
        skipBackButton.digitSize = 7
        skipForwardButton.digitSize = 7
        timeline.onSeekFraction = { [weak self] fraction in
            guard let self, let media = self.media, media.hasTimeline, let duration = media.duration else { return }
            let seconds = duration * min(1, max(0, fraction))
            self.showTime(seconds, of: duration)
            self.pendingSeek = (seconds, ProcessInfo.processInfo.systemUptime)
            self.onSeek?(seconds)
        }
        timeline.onScrubStateChanged = { [weak self] _ in self?.updateClockTimer() }
        for (label, identifier) in [(elapsedLabel, "aere.mediaElapsedTime"), (remainingLabel, "aere.mediaRemainingTime"),
                                    (liveLabel, "aere.mediaLiveLabel")] {
            ScribbleLabels.identify(label, identifier)
        }
        elapsedLabel.alignment = .left
        remainingLabel.alignment = .right
        liveLabel.alignment = .center
        liveLabel.setAccessibilityLabel("Live stream")
        [titleButton, playPauseButton, muteButton, pipButton, exitPiPButton, previousTrackButton, skipBackButton,
         skipForwardButton, nextTrackButton, timeline, elapsedLabel, remainingLabel, liveLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Shows `media`. `pictureInPictureIsOurs`: the page's picture in picture is the miniplayer's own presentation,
    /// not Apple's window. `inMiniplayer`: Aere's miniplayer is showing this video now.
    func apply(title: String, media: MediaState, pictureInPictureIsOurs: Bool = false, inMiniplayer: Bool = false) {
        self.media = media
        titleButton.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: AereTheme.nsBodyFont(size: 12.5, weight: .medium), .foregroundColor: AereTheme.Swatch.ink.nsColor,
        ])
        titleButton.setAccessibilityValue(title)
        playPauseButton.glyph = media.isPlaying ? .pause : .play
        playPauseButton.setAccessibilityLabel(media.isPlaying ? "Pause" : "Play")
        playPauseButton.setAccessibilityValue(media.isPlaying ? "playing" : "paused")
        muteButton.glyph = media.isMuted ? .speakerMuted : .speaker
        muteButton.setAccessibilityLabel(media.isMuted ? "Unmute" : "Mute")
        muteButton.setAccessibilityValue(media.isMuted ? "muted" : "unmuted")
        // (Media controls 2026-12-13, #1901) The miniplayer shows a video through WebKit's picture-in-picture mode, so
        // the page reports picture in picture while the miniplayer is up. That is not Apple's PiP window (#1901).
        // (2026-12-14) Picture in Picture opens Aere's own miniplayer; while the miniplayer shows the video the card
        // offers "Close Miniplayer" (the video goes back into its tab, still playing), and only a page in Apple's own
        // window (its own PiP button) gets "Exit Picture in Picture".
        let inSystemPiP = media.isInPictureInPicture && !pictureInPictureIsOurs && !inMiniplayer
        let offersExit = inSystemPiP || inMiniplayer
        pipButton.isHidden = !media.allowsPictureInPicture || offersExit
        exitPiPButton.isHidden = !offersExit
        let exitLabel = inMiniplayer ? "Close Miniplayer" : "Exit Picture in Picture"
        exitPiPButton.setAccessibilityLabel(exitLabel)
        exitPiPButton.toolTip = exitLabel
        let tracks = media.supportsSessionActions && media.offersTrackChange
        previousTrackButton.isHidden = !tracks
        nextTrackButton.isHidden = !tracks
        skipBackButton.isHidden = !media.canSeek
        skipForwardButton.isHidden = !media.canSeek
        let timed = media.hasTimeline
        timeline.isHidden = !timed
        elapsedLabel.isHidden = !timed
        remainingLabel.isHidden = !timed
        liveLabel.isHidden = !media.isLive || timed
        if let seek = pendingSeek, media.reportedAt > seek.at { pendingSeek = nil }
        if timed, let duration = media.duration, !timeline.isScrubbing {
            showTime(shownElapsed(media) ?? 0, of: duration)
        }
        setAccessibilityValue(media.isPlaying ? "playing" : "paused")
        updateClockTimer()
        needsLayout = true
        needsDisplay = true
    }

    /// The timeline and the two times for `seconds` of `duration`.
    private func showTime(_ seconds: Double, of duration: Double) {
        let elapsed = min(max(0, seconds), duration)
        timeline.update(currentTime: elapsed, duration: duration)
        elapsedLabel.stringValue = MediaTransport.clock(elapsed)
        remainingLabel.stringValue = MediaTransport.remaining(elapsed, of: duration)
        elapsedLabel.setAccessibilityValue(elapsedLabel.stringValue)
        remainingLabel.setAccessibilityValue(remainingLabel.stringValue)
    }

    /// The clock runs only while the card is in a window and shown, with media playing on a timeline (and not while
    /// scrubbing).
    private func updateClockTimer() {
        let wanted = window != nil && !isHidden && media?.isPlaying == true && media?.hasTimeline == true
            && !timeline.isScrubbing
        if wanted, clockTimer == nil {
            let timer = Timer(timeInterval: Self.clockTick, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { return timer.invalidate() }  // the card went away
                    self.tick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            clockTimer = timer
        } else if !wanted, let timer = clockTimer {
            timer.invalidate()
            clockTimer = nil
        }
    }

    private func tick() {
        guard let media, media.hasTimeline, let duration = media.duration, !timeline.isScrubbing,
              !isHiddenOrHasHiddenAncestor else { return }
        showTime(shownElapsed(media) ?? 0, of: duration)
    }

    /// The elapsed time to show: the page's, moved on since its report, or a timeline seek it hasn't reported yet.
    private func shownElapsed(_ media: MediaState) -> Double? {
        guard let seek = pendingSeek else { return media.elapsed() }
        let rate = media.isPlaying ? media.playbackRate : 0
        return seek.seconds + max(0, ProcessInfo.processInfo.systemUptime - seek.at) * rate
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateClockTimer()
    }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { updateClockTimer() } }
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let pad = Self.padding
        let size: CGFloat = 26
        // Row 1: title, then mute and Picture in Picture on the right.
        let rowY = pad
        var x = bounds.width - off - 6 - size
        for button in [exitPiPButton, pipButton, muteButton] where !button.isHidden {
            button.frame = NSRect(x: x, y: rowY, width: size, height: size)
            x -= size + 2
        }
        let height = titleButton.fittingSize.height
        titleButton.frame = NSRect(x: 10, y: rowY + (Self.rowHeight - height) / 2, width: max(20, x + size - 12),
                                   height: height)
        // Row 2: the transport, centred.
        let transportY = rowY + Self.rowHeight + 2
        let transport = [previousTrackButton, skipBackButton, playPauseButton, skipForwardButton, nextTrackButton]
            .filter { !$0.isHidden }
        let side = Self.transportHeight
        let gap: CGFloat = 6
        let total = CGFloat(transport.count) * side + CGFloat(max(0, transport.count - 1)) * gap
        var tx = ((bounds.width - off) - total) / 2
        for button in transport {
            button.frame = NSRect(x: tx, y: transportY, width: side, height: side)
            tx += side + gap
        }
        // Row 3: elapsed | timeline | remaining, or "Live".
        let lineY = transportY + side + 2
        let labelWidth: CGFloat = 42
        let labelHeight = elapsedLabel.fittingSize.height
        let labelY = lineY + (Self.timelineHeight - labelHeight) / 2
        elapsedLabel.frame = NSRect(x: 10, y: labelY, width: labelWidth, height: labelHeight)
        remainingLabel.frame = NSRect(x: bounds.width - off - 10 - labelWidth, y: labelY, width: labelWidth,
                                      height: labelHeight)
        timeline.frame = NSRect(x: elapsedLabel.frame.maxX, y: lineY,
                                width: max(20, remainingLabel.frame.minX - elapsedLabel.frame.maxX),
                                height: Self.timelineHeight)
        let liveHeight = liveLabel.fittingSize.height
        liveLabel.frame = NSRect(x: 10, y: lineY + (Self.timelineHeight - liveHeight) / 2,
                                 width: max(20, bounds.width - off - 20), height: liveHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let off = AereTheme.compactShadowOffset
        ScribbleCardPainter.drawCard(ctx, rect: NSRect(x: 1, y: 1, width: bounds.width - off - 2, height: bounds.height - off - 2),
                                     seed: AereTheme.seed(for: "mediaControls"), dark: dark, offset: off)
    }

    @objc private func selectAction() { onSelect?() }
    @objc private func playPauseAction() { onPlayPause?() }
    @objc private func muteAction() { onMute?() }
    @objc private func pipAction() { onPiP?() }
    @objc private func exitPiPAction() { onExitPiP?() }
    @objc private func previousTrackAction() { onChangeTrack?(false) }
    @objc private func nextTrackAction() { onChangeTrack?(true) }
    @objc private func skipBackAction() { onSkip?(-MediaTransport.skipInterval) }
    @objc private func skipForwardAction() { onSkip?(MediaTransport.skipInterval) }
}
