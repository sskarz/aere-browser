//
//  MediaControlsView.swift
//  Aere Browser
//
//  The sidebar mini-player (M5): when a tab you aren't looking at has media (playing, or paused from here),
//  a small card above the sidebar footer shows its title (click to jump to the tab), play/pause, mute, and
//  Picture in Picture enter/exit. State comes from AerePageScript's media reports (TabWebState.media); the
//  buttons run `window.__aereMedia` in Aere's script world — plain DOM media calls, no private API. Exiting
//  PiP uses WKWebView.closeAllMediaPresentations.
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

    var onSelect: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onMute: (() -> Void)?
    var onPiP: (() -> Void)?
    var onExitPiP: (() -> Void)?

    static let height: CGFloat = 46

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
                                 (pipButton, #selector(pipAction)), (exitPiPButton, #selector(exitPiPAction))] {
            button.target = self
            button.action = action
        }
        [titleButton, playPauseButton, muteButton, pipButton, exitPiPButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func apply(title: String, media: MediaState) {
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
        pipButton.isHidden = !media.allowsPictureInPicture || media.isInPictureInPicture
        exitPiPButton.isHidden = !media.isInPictureInPicture
        setAccessibilityValue(media.isPlaying ? "playing" : "paused")
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let off = AereTheme.compactShadowOffset
        let size: CGFloat = 26
        let y = (bounds.height - off - size) / 2
        var x = bounds.width - off - 8 - size
        for button in [exitPiPButton, pipButton, muteButton, playPauseButton] where !button.isHidden {
            button.frame = NSRect(x: x, y: y, width: size, height: size)
            x -= size + 2
        }
        let height = titleButton.fittingSize.height
        titleButton.frame = NSRect(x: 10, y: (bounds.height - off - height) / 2, width: max(20, x - 10), height: height)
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
}
