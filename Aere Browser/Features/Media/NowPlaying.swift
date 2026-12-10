//
//  NowPlaying.swift
//  Aere Browser
//
//  (M9) Media keys and Now Playing. The app-wide "active media tab" — the tab that most recently started
//  playing, in any window, Peek or Little Arc; it stays while paused and goes when its media does (navigated
//  away, element removed, tab hibernated or closed) — is published to MPNowPlayingInfoCenter: title and artist
//  (the page's Media Session metadata when it set some, else the page title and the site), album, artwork (the
//  site's favicon), playback state, elapsed time and duration when the page knows them.
//
//  MPRemoteCommandCenter's play / pause / toggle go through the same `window.__aereMedia` calls as the sidebar
//  mini-player. Next / previous track call the page's Media Session `nexttrack` / `previoustrack` handlers through
//  `navigator.mediaSession.callActionHandler` from Aere's isolated script world (the MediaSession object is shared
//  DOM, so its handlers run even though the page registered them in its own world). Where the engine doesn't
//  expose `callActionHandler` (`MediaState.supportsSessionActions` false) they are disabled. Nothing is injected
//  into the page world.
//
//  Incognito tabs are never published (Now Playing shows on the lock screen and in Control Center).
//
//  Under the XCTest host the controller talks to a recording sink instead of the system center: tests must not
//  take over the user's media keys or Now Playing widget. Hardware keys can't be pressed from a test; tests call
//  `perform(_:)` (what the system handler calls) and read the recorded dictionary.
//

import AppKit
import Foundation
import MediaPlayer

enum NowPlayingCommand: String, CaseIterable {
    case play, pause, togglePlayPause, nextTrack, previousTrack
}

/// Where Now Playing goes: the system (app) or a recorder (tests).
@MainActor
protocol NowPlayingSink: AnyObject {
    func publish(_ info: [String: Any]?, state: MPNowPlayingPlaybackState)
    func setEnabled(_ commands: Set<NowPlayingCommand>)
    func install(_ handler: @escaping @MainActor (NowPlayingCommand) -> MPRemoteCommandHandlerStatus)
}

@MainActor
final class NowPlayingController {
    let sink: NowPlayingSink
    /// The tab Now Playing shows (weak: a closed tab just disappears).
    private(set) weak var activeTab: WebKitTab?
    private var recency: [UUID: (tab: WeakTab, order: Int)] = [:]
    private var counter = 0
    private var installed = false
    /// (Tests) The last script result of a command ("play", "pause", "ok", "unsupported", ...).
    private(set) var lastCommandResult: String?

    private final class WeakTab {
        weak var tab: WebKitTab?
        init(_ tab: WebKitTab) { self.tab = tab }
    }

    init(sink: NowPlayingSink) {
        self.sink = sink
    }

    /// A tab's media changed (WebKitTabEngine.onMediaChange).
    func tabMediaDidChange(_ tab: WebKitTab) {
        if tab.profile.isIncognito || tab.isClosed || tab.state.media == nil {
            recency[tab.id] = nil
            if activeTab === tab || activeTab == nil { activeTab = bestCandidate() }
        } else if tab.state.media?.isPlaying == true {
            counter += 1
            recency[tab.id] = (WeakTab(tab), counter)
            activeTab = tab
        } else if recency[tab.id] == nil {
            counter += 1
            recency[tab.id] = (WeakTab(tab), counter)
            if activeTab == nil { activeTab = tab }
        }
        publish()
    }

    /// Republishes (e.g. the favicon arrived after playback started).
    func refresh() { publish() }

    /// Forgets everything (test session teardown).
    func reset() {
        recency.removeAll()
        activeTab = nil
        lastCommandResult = nil
        publish()
    }

    /// Playing tabs first, then the most recent with media.
    private func bestCandidate() -> WebKitTab? {
        let live = recency.values.compactMap { entry -> (WebKitTab, Int)? in
            guard let tab = entry.tab.tab, !tab.isClosed, tab.state.media != nil else { return nil }
            return (tab, entry.order)
        }
        let playing = live.filter { $0.0.state.media?.isPlaying == true }
        return (playing.isEmpty ? live : playing).max { $0.1 < $1.1 }?.0
    }

    // MARK: Publishing

    /// The Now Playing dictionary for `tab` (nil when it has no media).
    static func info(for tab: WebKitTab) -> [String: Any]? {
        guard let media = tab.state.media else { return nil }
        let state = tab.state
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: media.sessionTitle.isEmpty ? state.displayTitle : media.sessionTitle,
            MPMediaItemPropertyArtist: media.sessionArtist.isEmpty ? state.displayHost : media.sessionArtist,
            MPNowPlayingInfoPropertyPlaybackRate: media.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: NSNumber(value: (media.hasVideo ? MPNowPlayingInfoMediaType.video
                                                                : .audio).rawValue),
        ]
        if !media.sessionAlbum.isEmpty { info[MPMediaItemPropertyAlbumTitle] = media.sessionAlbum }
        if let elapsed = media.currentTime { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed }
        if let duration = media.duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let favicon = state.favicon {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: NSSize(width: 64, height: 64)) { _ in favicon }
        }
        return info
    }

    private func publish() {
        if !installed {
            installed = true
            sink.install { [weak self] command in self?.perform(command) ?? .noActionableNowPlayingItem }
        }
        guard let tab = activeTab, let media = tab.state.media, let info = Self.info(for: tab) else {
            sink.publish(nil, state: .stopped)
            sink.setEnabled([])
            return
        }
        sink.publish(info, state: media.isPlaying ? .playing : .paused)
        var enabled: Set<NowPlayingCommand> = [.play, .pause, .togglePlayPause]
        if media.supportsSessionActions { enabled.formUnion([.nextTrack, .previousTrack]) }
        sink.setEnabled(enabled)
    }

    // MARK: Commands

    /// Runs a remote command on the active media tab (what the system handlers call; tests call it directly).
    @discardableResult
    func perform(_ command: NowPlayingCommand, completion: (@MainActor (String?) -> Void)? = nil)
        -> MPRemoteCommandHandlerStatus {
        guard let tab = activeTab, let media = tab.state.media else {
            completion?(nil)
            return .noActionableNowPlayingItem
        }
        let script: String
        switch command {
        case .play: script = "return window.__aereMedia.play();"
        case .pause: script = "return window.__aereMedia.pause();"
        case .togglePlayPause: script = "return window.__aereMedia.toggle();"
        case .nextTrack, .previousTrack:
            guard media.supportsSessionActions else {
                completion?("unsupported")
                return .commandFailed
            }
            script = "return window.__aereMedia.sessionAction('\(command == .nextTrack ? "nexttrack" : "previoustrack")');"
        }
        tab.callInAereWorld(script) { [weak self] result in
            let text = result as? String
            self?.lastCommandResult = text
            completion?(text)
        }
        return .success
    }
}

// MARK: - Sinks

/// The real thing: MPNowPlayingInfoCenter + MPRemoteCommandCenter.
@MainActor
final class SystemNowPlayingSink: NowPlayingSink {
    private var handler: (@MainActor (NowPlayingCommand) -> MPRemoteCommandHandlerStatus)?

    func publish(_ info: [String: Any]?, state: MPNowPlayingPlaybackState) {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = state
    }

    func setEnabled(_ commands: Set<NowPlayingCommand>) {
        for command in NowPlayingCommand.allCases { Self.remote(command).isEnabled = commands.contains(command) }
    }

    func install(_ handler: @escaping @MainActor (NowPlayingCommand) -> MPRemoteCommandHandlerStatus) {
        self.handler = handler
        for command in NowPlayingCommand.allCases {
            Self.remote(command).addTarget { [weak self] _ in
                // MediaPlayer calls handlers on the main thread; anything else is answered later.
                guard Thread.isMainThread else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { _ = self?.handler?(command) } }
                    return .success
                }
                return MainActor.assumeIsolated { self?.handler?(command) ?? .noActionableNowPlayingItem }
            }
        }
    }

    private static func remote(_ command: NowPlayingCommand) -> MPRemoteCommand {
        let center = MPRemoteCommandCenter.shared()
        switch command {
        case .play: return center.playCommand
        case .pause: return center.pauseCommand
        case .togglePlayPause: return center.togglePlayPauseCommand
        case .nextTrack: return center.nextTrackCommand
        case .previousTrack: return center.previousTrackCommand
        }
    }
}

/// Tests: records what would have been published; never touches the system's Now Playing or media keys.
@MainActor
final class RecordingNowPlayingSink: NowPlayingSink {
    private(set) var nowPlayingInfo: [String: Any]?
    private(set) var playbackState: MPNowPlayingPlaybackState = .unknown
    private(set) var enabledCommands: Set<NowPlayingCommand> = []
    private(set) var publishCount = 0
    private(set) var handler: (@MainActor (NowPlayingCommand) -> MPRemoteCommandHandlerStatus)?

    func publish(_ info: [String: Any]?, state: MPNowPlayingPlaybackState) {
        nowPlayingInfo = info
        playbackState = state
        publishCount += 1
    }

    func setEnabled(_ commands: Set<NowPlayingCommand>) { enabledCommands = commands }

    func install(_ handler: @escaping @MainActor (NowPlayingCommand) -> MPRemoteCommandHandlerStatus) {
        self.handler = handler
    }
}
