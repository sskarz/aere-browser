//
//  MiniplayerController.swift
//  Aere Browser
//
//  Coordinates floating MiniplayerPanel presentation for a background WebKitTab.
//
//  (PiP build 2026-12-08, #964–#969; docs/features/pip-zen-2026-12-08.md) The panel shows ONLY the video:
//  - A (default): WebKit's own video-only container (`VideoOnlyPresentation`): the page's chosen video enters
//    WebKit's picture-in-picture presentation and the container WebKit builds lands in the panel. The web view never
//    moves (it stays in its tab host), so no page content can appear in the panel.
//  - Fallback when A is unavailable, fails or times out: the crop lens of the fix round (#910–#929: the LIVE web view
//    in the panel's lens at its pane size, cropped to the video) PLUS a scoped user style sheet hiding everything
//    but the video (`VideoOnlyStyleSheet`), removed exactly on return.
//  One read-only probe in the "aere" content world finds the video and the playback state; the poll re-reads it
//  every 0.25 s. HUD & gesture media controls go through `window.__aereMedia` (aere world). Every exit (Back to Tab,
//  close keeping audio, the page leaving picture in picture, navigation, tab closed, window teardown, app quit)
//  ends the presentation and leaves the page untouched.
//

import AppKit
import os
import WebKit

private let miniplayerReturnLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "media")

nonisolated struct MiniplayerMediaState: Equatable, Sendable {
    var isPlaying: Bool = true
    var isMuted: Bool = false
    var volume: Double = 1.0
    var currentTime: Double = 0
    var duration: Double = 0
    /// (Media controls 2026-12-13) A live stream: no timeline, skips stay inside the seekable window.
    var isLive: Bool = false
    /// The video can seek (a finite duration, or a live stream's seekable window).
    var canSeek: Bool = true
    /// The page offers previous / next track (`MediaState.offersTrackChange`).
    var offersTrackChange: Bool = false
}

@MainActor
final class MiniplayerController {
    static let pollInterval: TimeInterval = 0.25

    let panel: MiniplayerPanel

    private(set) var hostedItemID: UUID?
    private(set) weak var hostedTab: WebKitTab?
    private(set) var pendingItemID: UUID?
    private(set) var generation: UInt64 = 0
    private(set) var lastMediaState = MiniplayerMediaState()

    private weak var previousTabPane: TabPaneView?
    /// A web view moved into the panel before the probe answered (its item id is `pendingItemID`).
    private weak var stagedTab: WebKitTab?
    private var stagedItemID: UUID?
    private var hostedTabObserver: ObservationLoop?
    private var pollTimer: Timer?
    private var observedTabAudioMuted = false

    /// How the hosted (or staged) video is shown.
    enum Presentation: String { case none, videoOnly, lens }
    private(set) var presentation: Presentation = .none
    /// The live technique-A session (WebKit's container in the panel).
    private(set) var videoOnlySession: VideoOnlyPresentation.Session?
    /// A session being ended: the panel stays up until WebKit dismisses it (or `closeCap` passes).
    private(set) var closingVideoOnlySession: VideoOnlyPresentation.Session?
    private var closingTimer: Timer?
    /// The fallback's style sheet (B) and the web view it is scoped to.
    private(set) var styleSheet: VideoOnlyStyleSheet?
    private weak var styleSheetWebView: WKWebView?
    /// Why the last pop-out used the fallback (nil when A was used); tests and diagnostics.
    private(set) var lastFallbackReason: String?
    /// Every technique-A session ending seen by this controller, oldest first (tests).
    private(set) var videoOnlyEndings: [VideoOnlyPresentation.EndReason] = []

    /// How long WebKit gets to hand over its container before the fallback is used.
    static let defaultVideoOnlyTimeout: TimeInterval = 1.5
    /// (Tests) Shorter to force a time-out; reset in tearDown.
    static var videoOnlyTimeout: TimeInterval = defaultVideoOnlyTimeout
    /// How long a closing panel waits for WebKit to dismiss before its host is taken down anyway.
    static let closeCap: TimeInterval = 1.5
    /// The web view whose technique-A session ended last, and when: WebKit puts the video back inline a moment
    /// after it dismisses, so for that long the page still reads "picture in picture" (#965).
    private weak var recentlyEndedWebView: WKWebView?
    private var recentlyEndedAt: TimeInterval = -.infinity
    /// The page still said "in picture in picture" when our session ended (WebKit's report of the exit not in yet).
    /// If it didn't, a later "in picture in picture" is a new entry of the page's own, not ours.
    private var recentlyEndedWithPageInPiP = false
    /// The tab whose video the live A session shows.
    private weak var videoOnlyTab: WebKitTab?

    var isPollingActive: Bool { pollTimer?.isValid == true }
    nonisolated(unsafe) private var terminateObserver: NSObjectProtocol?

    var onJumpToTab: ((UUID) -> Void)?
    var onRestoreTabView: ((UUID) -> Void)?
    var onDidCloseKeepingAudio: ((UUID) -> Void)?
    var onDidReplaceHostedTab: ((UUID) -> Void)?
    /// (PiP build) A video-only presentation has ended (WebKit put the video back inline), next turn.
    var onVideoOnlyPresentationEnded: (() -> Void)?
    /// (2026-12-14) The miniplayer let go of its video (any way: back to the tab, ×, Minimize, the tab shown again).
    /// The media card follows it ("Close Miniplayer" turns back into Picture in Picture). Called in the next turn.
    var onDidLetGo: (() -> Void)?
    var hostWindowProvider: (() -> NSWindow?)?

    var isPresented: Bool { panel.isVisible && hostedItemID != nil }
    var activeOrPendingItemID: UUID? { hostedItemID ?? pendingItemID }

    init(panel: MiniplayerPanel? = nil) {
        let resolvedPanel = panel ?? MiniplayerPanel()
        self.panel = resolvedPanel
        resolvedPanel.onClose = { [weak self] in
            self?.closeAndPause()
        }
        resolvedPanel.onMinimize = { [weak self] in
            self?.minimizeKeepingPlayback()
        }
        resolvedPanel.onBackToTab = { [weak self] in
            self?.returnToTab()
        }
        resolvedPanel.onPlayPause = { [weak self] in
            self?.togglePlayPause()
        }
        resolvedPanel.onSkipBack = { [weak self] in
            self?.skip(by: -MediaTransport.skipInterval)
        }
        resolvedPanel.onSkipForward = { [weak self] in
            self?.skip(by: MediaTransport.skipInterval)
        }
        resolvedPanel.onMute = { [weak self] in
            self?.toggleMute()
        }
        resolvedPanel.onChangeTrack = { [weak self] next in
            self?.changeTrack(next: next)
        }
        resolvedPanel.onSeekFraction = { [weak self] fraction in
            self?.seek(toFraction: fraction)
        }
        resolvedPanel.onAdjustVolume = { [weak self] delta in
            self?.adjustVolume(delta: delta)
        }
        // (#954) The interception is installed and verified before anything can ask WebKit for picture in picture;
        // under the XCTest host every unclaimed presentation is then swallowed (no system PiP window).
        VideoOnlyPresentation.install()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tearDown() }
        }
    }

    deinit {
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
    }

    /// The miniplayer owns `tab`'s picture-in-picture presentation (live, being claimed or being ended): nobody else
    /// may enter or close native picture in picture for it.
    func ownsPictureInPicture(of tab: WebKitTab) -> Bool {
        guard let webView = tab.webView else { return false }
        if let session = videoOnlySession, !session.isEnded, session.webView === webView { return true }
        if let session = closingVideoOnlySession, !session.isEnded, session.webView === webView { return true }
        return presentation == .videoOnly && stagedTab === tab && VideoOnlyPresentation.shared.hasPendingClaim
    }

    /// `tab`'s picture in picture is (or was a moment ago) the miniplayer's own: the page's "in picture in picture"
    /// flag must not stop the next pop-out (a return to the tab followed at once by leaving it again).
    func pictureInPictureIsOurs(of tab: WebKitTab) -> Bool {
        guard let webView = tab.webView else { return false }
        if let session = videoOnlySession, !session.isEnded, session.webView === webView { return true }
        if presentation == .videoOnly, stagedTab === tab, VideoOnlyPresentation.shared.hasPendingClaim { return true }
        // While we are still giving the video back (closing session) the page's flag is left alone: a person's own
        // picture in picture can't be told from ours there, and "already in picture in picture" wins (#232). Once
        // WebKit has dismissed ours, a flag the page hasn't withdrawn yet is ours for a moment (#965).
        guard webView === recentlyEndedWebView else { return false }
        if tab.state.media?.isInPictureInPicture != true {
            // The page has reported the exit: from now on its picture in picture is its own.
            recentlyEndedWebView = nil
            return false
        }
        guard recentlyEndedWithPageInPiP else { return false }
        return ProcessInfo.processInfo.systemUptime - recentlyEndedAt < Self.closeCap + 0.5
    }

    /// The page of the tab showing `webView` reports "in picture in picture" (true when that tab is unknown: the
    /// report may be stale, the safe side for #965).
    private func pageReportsPictureInPicture(_ webView: WKWebView?) -> Bool {
        guard let webView else { return true }
        let tab = [videoOnlyTab, hostedTab, stagedTab].compactMap { $0 }.first { $0.webView === webView }
        return tab.map { $0.state.media?.isInPictureInPicture == true } ?? true
    }

    /// Runs `body` once WebKit has finished putting `webView`'s video back inline after an earlier session (at most
    /// `closeCap`): a new picture-in-picture request made while WebKit is still leaving the old one is dropped.
    private func whenPreviousPresentationEnded(of webView: WKWebView, _ body: @escaping @MainActor () -> Void) {
        let deadline = ProcessInfo.processInfo.systemUptime + Self.closeCap
        func check() {
            let closing = closingVideoOnlySession.map { !$0.isEnded && $0.webView === webView } ?? false
            let active = webView.responds(to: Self.isPictureInPictureActiveSelector)
                && (webView.value(forKey: "_isPictureInPictureActive") as? Bool) == true
            if (!closing && !active) || ProcessInfo.processInfo.systemUptime >= deadline {
                body()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { check() } }
        }
        check()
    }

    private static let isPictureInPictureActiveSelector = NSSelectorFromString("_isPictureInPictureActive")

    /// Moves `tab`'s live `WKWebView` into the panel at once (so the page stays in a visible window — no hidden gap
    /// in which WebKit could pause or throttle it), then asks the page where its video is (read-only probe) and
    /// shows that crop. A monotonic `generation` guard makes stale replies no-ops: a tab shown again, closed or
    /// superseded meanwhile has already been put back by whoever bumped the generation.
    func enter(
        itemID: UUID,
        tab: WebKitTab,
        shouldContinue: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (String) -> Void
    ) {
        if hostedItemID == itemID, hostedTab === tab, panel.isVisible {
            generation &+= 1
            pendingItemID = nil
            tab.isHostedInMiniplayer = true
            panel.present(relativeTo: hostWindowProvider?())
            startPolling()
            refreshMediaState()
            completion("ok")
            return
        }

        if let previousID = hostedItemID, previousID != itemID {
            restoreAndDetach(notifyRestoreView: false, immediate: true)
            onDidReplaceHostedTab?(previousID)
        } else if let pendingID = pendingItemID, pendingID != itemID {
            restoreAndDetach(notifyRestoreView: false, immediate: true)
            onDidReplaceHostedTab?(pendingID)
        } else if stagedTab != nil, stagedTab !== tab {
            restoreAndDetach(notifyRestoreView: false, immediate: true)
        }

        generation &+= 1
        let token = generation
        pendingItemID = itemID
        let initialDocumentSerial = tab.documentSerial
        lastFallbackReason = nil

        // A (default): the panel appears at once with an empty (black) video host; the web view stays where it is.
        // Fallback: stage the web view into the lens in this same turn (#915). Neither while the tab's own pane still
        // shows it in a window.
        if shouldContinue(), !tab.isClosed, let webView = tab.webView, !Self.isShownByItsPane(webView) {
            stagedTab = tab
            stagedItemID = itemID
            tab.isHostedInMiniplayer = true
            let availability = VideoOnlyPresentation.install()
            if availability.isAvailable {
                presentation = .videoOnly
                panel.removeVideoOnlyHost() // a closing session's host goes with it (ends it at once)
                panel.prepareVideoOnly(aspectRatio: panel.videoAspectRatio)
                panel.installVideoOnlyHost()
            } else {
                presentation = .lens
                lastFallbackReason = availability.description
                panel.removeVideoOnlyHost()
                panel.attach(webView: webView, aspectRatio: panel.videoAspectRatio,
                             fallbackSize: hostWindowProvider?()?.contentView?.bounds.size)
            }
            panel.present(relativeTo: hostWindowProvider?())
        }

        tab.callInAereWorld(Self.probeScript, arguments: ["fresh": true, "pinPiP": false]) { [weak self, weak tab] result in
            guard let self else { return }
            let probe = Probe(result)
            let status = probe.status ?? (result as? String) ?? "error:none"

            guard let tab,
                  token == self.generation,
                  status == "ok",
                  shouldContinue(),
                  !tab.isClosed,
                  tab.documentSerial == initialDocumentSerial,
                  let webView = tab.webView
            else {
                if token == self.generation {
                    // Nothing to show: put a staged web view back (it is out of any pane: the tab isn't shown).
                    self.restoreAndDetach(notifyRestoreView: false)
                }
                let navigated = tab.map { $0.documentSerial != initialDocumentSerial } ?? false
                let reportedStatus = (status == "ok" && navigated) ? "error:navigated" : status
                completion(reportedStatus)
                return
            }

            let wantsVideoOnly = self.presentation == .videoOnly
                || (self.presentation == .none && VideoOnlyPresentation.install().isAvailable)
            if wantsVideoOnly, !Self.isShownByItsPane(webView) {
                self.panel.installVideoOnlyHost()
                self.presentation = .videoOnly
                self.stagedTab = tab
                self.stagedItemID = itemID
                tab.isHostedInMiniplayer = true
                self.panel.prepareVideoOnly(aspectRatio: probe.aspect ?? self.panel.videoAspectRatio)
                if !self.panel.isVisible || self.panel.alphaValue < 1 { self.panel.present(relativeTo: self.hostWindowProvider?()) }
                // (#965) Back to the tab and away again at once: WebKit may still be leaving the last presentation.
                self.whenPreviousPresentationEnded(of: webView) { [weak self, weak tab] in
                guard let self else { return }
                guard token == self.generation, let tab, !tab.isClosed, tab.webView === webView else {
                    // Superseded meanwhile: whoever moved on already reset the panel.
                    let navigated = tab.map { $0.documentSerial != initialDocumentSerial } ?? false
                    completion(navigated ? "error:navigated" : "ok")
                    return
                }
                let host = self.panel.videoOnlyHostView ?? self.panel.installVideoOnlyHost()
                VideoOnlyPresentation.shared.enter(webView: webView, host: host, timeout: Self.videoOnlyTimeout) {
                    [weak self, weak tab] outcome in
                    guard let self else { return }
                    let navigated = tab.map { $0.documentSerial != initialDocumentSerial } ?? false
                    // As the probe's own stale answers always did: the page's answer, or "error:navigated".
                    let staleAnswer = navigated ? "error:navigated" : "ok"
                    let stillWanted = token == self.generation && shouldContinue() && !navigated
                        && tab.map { !$0.isClosed && $0.webView === webView } == true
                    switch outcome {
                    case let .success(session):
                        guard stillWanted, let tab else {
                            // Superseded while WebKit presented: whoever moved on already reset the panel.
                            VideoOnlyPresentation.shared.exit(session)
                            if session.host === self.panel.videoOnlyHostView, self.hostedItemID == nil, self.pendingItemID == nil {
                                self.panel.removeVideoOnlyHost()
                            }
                            if token == self.generation { self.restoreAndDetach(notifyRestoreView: false, immediate: true) }
                            completion(staleAnswer)
                            return
                        }
                        self.finishHosting(itemID: itemID, tab: tab, session: session, probe: probe,
                                           expectedDocumentSerial: initialDocumentSerial)
                        completion("ok")
                    case let .failure(failure):
                        guard stillWanted, let tab, !Self.isShownByItsPane(webView) else {
                            if token == self.generation { self.restoreAndDetach(notifyRestoreView: false, immediate: true) }
                            completion(staleAnswer)
                            return
                        }
                        // (#966) A failed: the crop lens with the scoped style sheet, so the panel still shows only
                        // the video.
                        self.lastFallbackReason = failure.description
                        self.presentation = .lens
                        self.panel.removeVideoOnlyHost()
                        self.panel.attach(webView: webView, aspectRatio: probe.aspect ?? self.panel.videoAspectRatio,
                                          fallbackSize: self.hostWindowProvider?()?.contentView?.bounds.size)
                        self.finishHosting(itemID: itemID, tab: tab, session: nil, probe: probe,
                                           expectedDocumentSerial: initialDocumentSerial)
                        completion("ok")
                    }
                }
                }
                return
            }
            if self.presentation == .videoOnly {
                // The video-only host isn't there (shouldn't happen) or the pane took the web view back: fall back.
                self.lastFallbackReason = "no-host"
                self.presentation = .lens
                self.panel.removeVideoOnlyHost()
            }
            self.finishHosting(itemID: itemID, tab: tab, session: nil, probe: probe,
                               expectedDocumentSerial: initialDocumentSerial)
            completion("ok")
        }
    }

    /// The probe answered and the video is shown (A: `session`; fallback: the lens + style sheet).
    private func finishHosting(itemID: UUID, tab: WebKitTab, session: VideoOnlyPresentation.Session?, probe: Probe,
                               expectedDocumentSerial: Int) {
        guard let webView = tab.webView else { return }
        pendingItemID = nil
        stagedTab = nil
        stagedItemID = nil
        hostedItemID = itemID
        hostedTab = tab
        tab.isHostedInMiniplayer = true
        if let session {
            presentation = .videoOnly
            videoOnlySession = session
            videoOnlyTab = tab
            session.onEnd = { [weak self, weak session] reason in
                guard let self, let session else { return }
                self.videoOnlyDidEnd(session, reason: reason)
            }
            if let aspect = probe.aspect { panel.adoptVideoAspectRatio(aspect) }
        } else {
            presentation = .lens
            if webView.superview !== panel.lensView || panel.hostedWebView !== webView {
                self.panel.attach(webView: webView, aspectRatio: probe.aspect ?? self.panel.videoAspectRatio,
                                  fallbackSize: self.hostWindowProvider?()?.contentView?.bounds.size)
            } else if let aspect = probe.aspect {
                self.panel.adoptVideoAspectRatio(aspect)
            }
            applyGeometry(probe, webView: webView)
            applyStyleSheet(probe.selector, to: webView)
        }
        if !panel.isVisible || panel.alphaValue < 1 {  // (2026-12-17) a slide's return may have left it clear
            panel.present(relativeTo: hostWindowProvider?())
        }
        observeHostedTab(tab, expectedDocumentSerial: expectedDocumentSerial)
        if let snapshot = probe.media {
            applyPolledState(snapshot, tab: tab)
        }
        startPolling()
    }

    /// WebKit ended a technique-A session.
    private func videoOnlyDidEnd(_ session: VideoOnlyPresentation.Session, reason: VideoOnlyPresentation.EndReason) {
        videoOnlyEndings.append(reason)
        if let webView = session.webView {
            recentlyEndedWebView = webView
            recentlyEndedAt = ProcessInfo.processInfo.systemUptime
            recentlyEndedWithPageInPiP = pageReportsPictureInPicture(webView)
        }
        DispatchQueue.main.async { [weak self] in self?.onVideoOnlyPresentationEnded?() }
        if session === videoOnlySession {
            // While we were showing it: the page left picture in picture, navigated, its video went away, its process
            // ended. The panel closes; the page keeps playing (or not) as WebKit left it inline.
            closeKeepingAudio()
            return
        }
        guard session === closingVideoOnlySession else { return }
        closingVideoOnlySession = nil
        closingTimer?.invalidate()
        closingTimer = nil
        finishClosingPanelIfIdle()
    }

    /// A closing panel goes away once nothing else is shown or pending in it.
    private func finishClosingPanelIfIdle() {
        guard hostedItemID == nil, pendingItemID == nil, stagedTab == nil else { return }
        panel.removeVideoOnlyHost()
        panel.dismiss()
    }

    /// Ends a technique-A session. `immediate`: the host goes now (tab closed, replaced, teardown: WebKit is told to
    /// come back inline and the container leaves at once, #957 / #958). Otherwise the panel stays until WebKit
    /// dismisses (Back to Tab, close keeping audio, shown again), at most `closeCap`.
    private func endVideoOnly(_ session: VideoOnlyPresentation.Session, immediate: Bool, exitDelay: TimeInterval = 0) {
        if session.isEnded {
            finishClosingPanelIfIdle()
            return
        }
        if immediate {
            VideoOnlyPresentation.shared.exit(session)
            if !session.isEnded, session.host === panel.videoOnlyHostView {
                panel.removeVideoOnlyHost() // ends it as `containerRemoved` → WebKit closes its presentation
            }
            finishClosingPanelIfIdle()
            return
        }
        closingVideoOnlySession = session
        panel.endInteraction()
        closingTimer?.invalidate()
        if exitDelay > 0 {
            // (2026-12-17) The panel was just hidden: WebKit takes the video once that is on screen. Ended meanwhile
            // (shown again, torn down): nothing to ask.
            // Counted from the next turn, after this one's commit (no flush mid-claim: it would show a half-built slide).
            DispatchQueue.main.async { [weak session] in
                DispatchQueue.main.asyncAfter(deadline: .now() + exitDelay) { [weak session] in
                    guard let session, !session.isEnded else { return }
                    miniplayerReturnLog.debug("return exit after hide")
                    VideoOnlyPresentation.shared.exit(session)
                }
            }
        } else {
            VideoOnlyPresentation.shared.exit(session)
            guard !session.isEnded else { return }
        }
        closingTimer = Timer.scheduledTimer(withTimeInterval: Self.closeCap, repeats: false) { [weak self, weak session] _ in
            MainActor.assumeIsolated {
                guard let self, let session, session === self.closingVideoOnlySession else { return }
                self.closingVideoOnlySession = nil
                self.closingTimer = nil
                if !session.isEnded, session.host === self.panel.videoOnlyHostView {
                    self.panel.removeVideoOnlyHost()
                }
                self.finishClosingPanelIfIdle()
            }
        }
    }

    /// (B, fallback only) The scoped style sheet follows the chosen video's structural selector.
    private func applyStyleSheet(_ selector: String?, to webView: WKWebView) {
        guard presentation == .lens else {
            removeStyleSheet()
            return
        }
        guard let selector, VideoOnlyStyleSheet.isSafeSelector(selector) else {
            removeStyleSheet()
            return
        }
        if let styleSheet, !styleSheet.isRemoved, styleSheet.selector == selector, styleSheetWebView === webView { return }
        removeStyleSheet()
        styleSheet = VideoOnlyStyleSheet.apply(selector: selector, to: webView)
        styleSheetWebView = styleSheet == nil ? nil : webView
    }

    private func removeStyleSheet() {
        styleSheet?.remove()
        styleSheet = nil
        styleSheetWebView = nil
    }

    /// The web view is in a tab pane that is in a window (its tab is on screen there): never take it.
    private static func isShownByItsPane(_ webView: WKWebView) -> Bool {
        webView.superview is TabPaneView && webView.window != nil
    }

    /// Closes the miniplayer panel and silently restores the `WKWebView` and DOM to the background tab
    /// without pausing `<video>` or switching away from the current tab.
    func closeKeepingAudio() {
        let itemID = hostedItemID ?? pendingItemID
        restoreAndDetach(notifyRestoreView: false)
        if let itemID {
            onDidCloseKeepingAudio?(itemID)
        }
    }

    /// (2026-12-09) The × button: the video stops (pauses) and the panel closes. Minimize keeps it playing.
    func closeAndPause() {
        if let tab = hostedTab, !tab.isClosed, tab.webView != nil {
            tab.callInAereWorld(Self.pauseScript) { _ in }
        }
        closeKeepingAudio()
    }

    /// Tabs whose playback a minimize keeps going, until `minimizeResumeWindow` has passed.
    private var minimizeResumes: [ObjectIdentifier: TimeInterval] = [:]
    /// Ending WebKit's presentation can pause the video on its way back inline (as closing system picture in picture
    /// does); for this long after a minimize a pause that isn't the user's is undone.
    static let minimizeResumeWindow: TimeInterval = 1.6
    /// Number of resume calls a minimize sent (tests).
    private(set) var minimizeResumeCalls = 0

    /// (2026-12-09) The minimize button: the panel goes, the media keeps playing in its (background) tab, and the
    /// sidebar mini-player still controls it. Nothing re-opens the panel until the tab is left again while playing.
    func minimizeKeepingPlayback() {
        guard let tab = hostedTab ?? stagedTab, !tab.isClosed else {
            closeKeepingAudio()
            return
        }
        // Both the HUD's last poll and the page's own report must say playing (a paused video is never started).
        let wasPlaying = lastMediaState.isPlaying && (tab.state.media?.isPlaying ?? true)
        closeKeepingAudio()
        guard wasPlaying else { return }
        let key = ObjectIdentifier(tab)
        let deadline = ProcessInfo.processInfo.systemUptime + Self.minimizeResumeWindow
        minimizeResumes[key] = deadline
        for delay in [0.0, 0.35, 0.8, Self.minimizeResumeWindow] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak tab] in
                guard let self, let tab, !tab.isClosed, tab.webView != nil, !tab.isHostedInMiniplayer,
                      self.minimizeResumes[key] == deadline else { return }
                if delay >= Self.minimizeResumeWindow { self.minimizeResumes[key] = nil }
                self.minimizeResumeCalls += 1
                tab.callInAereWorld(Self.resumeIfPausedScript) { _ in }
            }
        }
    }

    /// Restores the `WKWebView` and DOM cleanly and jumps back to the hosted tab.
    func returnToTab() {
        guard let itemID = hostedItemID ?? pendingItemID else { return }
        if presentation == .videoOnly {
            // A: show the tab first (the page is visible again), then end the presentation; the panel goes when
            // WebKit has put the video back inline.
            onJumpToTab?(itemID)
            if hostedItemID == itemID || pendingItemID == itemID {
                restoreAndDetach(notifyRestoreView: false)
            }
            return
        }
        restoreAndDetach(notifyRestoreView: false)
        onJumpToTab?(itemID)
    }

    /// Dismisses an active or pending miniplayer session for `itemID` (e.g. when the tab is displayed again).
    /// `hidesFirst` (2026-12-17, a Space slide's return): the panel goes clear at once and WebKit is asked for the video
    /// one frame after this turn commits (`hideSettle`), once the clear panel is on screen, so its hand-over (a black frame in the panel)
    /// is never seen; the page still gets its video about as early as without it (a 60 ms fade first left the page
    /// sliding in on WebKit's "playing in picture in picture" placeholder; giving it back in the same turn as the hide
    /// still showed the black frame).
    func dismiss(itemID: UUID, restoreTabViewIfNeeded: Bool, hidesFirst: Bool = false) {
        var hid = false
        if hidesFirst, hostedItemID == itemID, videoOnlySession != nil, panel.isVisible {
            panel.endInteraction()
            panel.hideAtOnce()
            hid = true
        }
        miniplayerReturnLog.debug("return hidesFirst=\(hidesFirst) hid=\(hid) alpha=\(self.panel.alphaValue) visible=\(self.panel.isVisible)")
        if pendingItemID == itemID, hostedItemID != itemID {
            restoreAndDetach(notifyRestoreView: restoreTabViewIfNeeded)
            return
        }
        guard hostedItemID == itemID else { return }
        restoreAndDetach(notifyRestoreView: restoreTabViewIfNeeded, exitDelay: hid ? Self.hideSettle : 0)
    }


    /// How long a slide's return waits after hiding the panel before WebKit is asked for the video: one 60 Hz frame.
    static let hideSettle: TimeInterval = 1.0 / 60

    /// Forgets `id` (e.g. tab closed, unloaded, or moved to another window).
    func forget(_ id: UUID) {
        // (#957) Tab closed: end WebKit's presentation now, before the tab's web view goes.
        if pendingItemID == id, hostedItemID != id {
            restoreAndDetach(notifyRestoreView: false, immediate: true)
            return
        }
        guard hostedItemID == id else { return }
        restoreAndDetach(notifyRestoreView: false, immediate: true)
    }

    /// Tears down any active or pending miniplayer session when the owning browser window closes (or the app quits).
    func tearDown() {
        stopPolling()
        restoreAndDetach(notifyRestoreView: false, immediate: true)
        if let closing = closingVideoOnlySession {
            closingVideoOnlySession = nil
            closingTimer?.invalidate()
            closingTimer = nil
            endVideoOnly(closing, immediate: true)
        }
        panel.removeVideoOnlyHost()
        panel.dismiss()
    }

    // MARK: - Media Controls & Live Polling

    func togglePlayPause() {
        guard let tab = hostedTab, !tab.isClosed, tab.webView != nil else { return }
        let token = generation
        tab.callInAereWorld(Self.togglePlayPauseScript) { [weak self, weak tab] result in
            guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
            self.applyPolledState(result, tab: tab)
        }
    }

    func skip(by deltaSeconds: Double) {
        guard deltaSeconds.isFinite, let tab = hostedTab, !tab.isClosed, tab.webView != nil else { return }
        let token = generation
        tab.callInAereWorld(Self.skipScript, arguments: ["delta": deltaSeconds]) { [weak self, weak tab] result in
            guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
            self.applyPolledState(result, tab: tab)
        }
    }

    func seek(toFraction fraction: Double) {
        guard fraction.isFinite, let tab = hostedTab, !tab.isClosed, tab.webView != nil else { return }
        let clamped = min(1.0, max(0.0, fraction))
        if lastMediaState.duration > 0 {
            lastMediaState.currentTime = lastMediaState.duration * clamped
            panel.hudContainer.apply(lastMediaState)
        }
        let token = generation
        tab.callInAereWorld(Self.seekFractionScript, arguments: ["fraction": clamped]) { [weak self, weak tab] result in
            guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
            self.applyPolledState(result, tab: tab)
        }
    }

    /// (Media controls 2026-12-13) The page's Media Session previous / next track handler.
    func changeTrack(next: Bool) {
        guard let tab = hostedTab, !tab.isClosed, tab.webView != nil else { return }
        let token = generation
        MediaTransport.changeTrack(tab, next: next) { [weak self, weak tab] _ in
            guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
            self.refreshMediaState()
        }
    }

    func toggleMute() {
        guard let tab = hostedTab, !tab.isClosed, tab.webView != nil else { return }
        let token = generation
        if tab.state.isAudioMuted {
            tab.setAudioMuted(false)
            lastMediaState.isMuted = false
            panel.hudContainer.apply(lastMediaState)
            tab.callInAereWorld(Self.setMutedScript, arguments: ["muted": false]) { [weak self, weak tab] result in
                guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
                self.applyPolledState(result, tab: tab)
            }
            return
        }
        let nextMuted = !(lastMediaState.isMuted || (tab.state.media?.isMuted ?? false))
        lastMediaState.isMuted = nextMuted
        panel.hudContainer.apply(lastMediaState)
        tab.callInAereWorld(Self.setMutedScript, arguments: ["muted": nextMuted]) { [weak self, weak tab] result in
            guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
            self.applyPolledState(result, tab: tab)
        }
    }

    func adjustVolume(delta: CGFloat) {
        guard delta.isFinite, let tab = hostedTab, !tab.isClosed, tab.webView != nil else { return }
        let safeDelta = Double(delta)
        if safeDelta > 0, tab.state.isAudioMuted {
            tab.setAudioMuted(false)
        }
        let token = generation
        tab.callInAereWorld(Self.adjustVolumeScript, arguments: ["delta": safeDelta]) { [weak self, weak tab] result in
            guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
            self.applyPolledState(result, tab: tab)
        }
    }

    /// One read-only probe: playback state for the HUD and where the video is now (the crop follows it). A video
    /// that is gone closes the panel and keeps the audio playing in the background tab.
    func refreshMediaState() {
        guard let tab = hostedTab, !tab.isClosed, tab.webView != nil else { return }
        let token = generation
        let pinPiP = presentation == .videoOnly
        tab.callInAereWorld(Self.probeScript, arguments: ["fresh": false, "pinPiP": pinPiP]) { [weak self, weak tab] result in
            guard let self, let tab, token == self.generation, self.hostedTab === tab else { return }
            let probe = Probe(result)
            guard probe.status == "ok" else {
                if result != nil { self.closeKeepingAudio() }
                return
            }
            if self.presentation == .videoOnly {
                if let aspect = probe.aspect { self.panel.adoptVideoAspectRatio(aspect) }
            } else if let webView = tab.webView, webView.superview === self.panel.lensView {
                if let aspect = probe.aspect { self.panel.adoptVideoAspectRatio(aspect) }
                self.applyGeometry(probe, webView: webView)
                self.applyStyleSheet(probe.selector, to: webView)
            }
            if let snapshot = probe.media {
                self.applyPolledState(snapshot, tab: tab)
            }
        }
    }

    /// The probe's answer, parsed defensively (the page can't reach the aere world, but numbers are still checked).
    struct Probe {
        var status: String?
        /// The visible part of the video's picture, page CSS px relative to the viewport; nil when none is visible.
        var visibleRect: CGRect?
        var viewportWidth: CGFloat?
        var aspect: CGFloat?
        var media: [String: Any]?
        /// The chosen video's structural selector for the fallback style sheet (nil: none can be built).
        var selector: String?

        init(_ result: Any?) {
            guard let dict = result as? [String: Any] else { return }
            status = dict["status"] as? String
            if let numbers = dict["visible"] as? [NSNumber], numbers.count == 4 {
                let values = numbers.map { CGFloat($0.doubleValue) }
                if values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 {
                    visibleRect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
                }
            }
            if let width = (dict["innerWidth"] as? NSNumber).map({ CGFloat($0.doubleValue) }), width.isFinite, width > 0 {
                viewportWidth = width
            }
            if let value = (dict["aspect"] as? NSNumber).map({ CGFloat($0.doubleValue) }), value.isFinite, value > 0 {
                aspect = value
            }
            media = dict["media"] as? [String: Any]
            selector = dict["selector"] as? String
        }
    }

    /// Maps the probe's CSS rect into the web view's frame space (points = CSS px × the page's scale) and crops.
    private func applyGeometry(_ probe: Probe, webView: WKWebView) {
        guard let visible = probe.visibleRect, let cssWidth = probe.viewportWidth else {
            panel.setCrop(nil)
            return
        }
        let scale = webView.bounds.width / cssWidth
        guard scale.isFinite, scale > 0 else { return }
        let crop = CGRect(x: visible.minX * scale, y: visible.minY * scale,
                          width: visible.width * scale, height: visible.height * scale)
            .intersection(CGRect(origin: .zero, size: webView.frame.size))
        panel.setCrop(crop.isNull || crop.isEmpty ? nil : crop)
    }

    private func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.isPresented else {
                    timer.invalidate()
                    return
                }
                self.refreshMediaState()
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func applyPolledState(_ result: Any?, tab: WebKitTab) {
        guard let dict = result as? [String: Any] else { return }
        let paused = dict["paused"] as? Bool ?? true
        let ended = dict["ended"] as? Bool ?? false
        let domMuted = dict["muted"] as? Bool ?? false
        let rawVolume = (dict["volume"] as? NSNumber)?.doubleValue ?? lastMediaState.volume
        let rawCurrent = (dict["currentTime"] as? NSNumber)?.doubleValue ?? 0
        let rawDuration = (dict["duration"] as? NSNumber)?.doubleValue ?? 0

        let nextState = MiniplayerMediaState(
            isPlaying: !paused && !ended,
            isMuted: domMuted || tab.state.isAudioMuted,
            volume: rawVolume.isFinite ? min(1, max(0, rawVolume)) : 1,
            currentTime: rawCurrent.isFinite && rawCurrent >= 0 ? rawCurrent : 0,
            duration: rawDuration.isFinite && rawDuration > 0 ? rawDuration : 0,
            isLive: dict["live"] as? Bool ?? false,
            canSeek: dict["canSeek"] as? Bool ?? (rawDuration.isFinite && rawDuration > 0),
            offersTrackChange: tab.state.media.map { $0.supportsSessionActions && $0.offersTrackChange } ?? false
        )
        lastMediaState = nextState
        panel.hudContainer.apply(nextState)
    }

    private func observeHostedTab(_ tab: WebKitTab, expectedDocumentSerial: Int) {
        hostedTabObserver?.cancel()
        observedTabAudioMuted = tab.state.isAudioMuted
        hostedTabObserver = ObservationLoop { [weak self, weak tab] in
            guard let self, let tab, self.hostedTab === tab else { return }
            let state = tab.state
            _ = state.currentItemURL
            _ = state.url
            _ = state.media
            _ = state.isCrashed
            _ = state.isHibernated
            _ = state.isLoading
            if tab.isClosed || tab.webView == nil || state.isCrashed || state.isHibernated
                || tab.documentSerial != expectedDocumentSerial
            {
                self.closeKeepingAudio()
            } else if state.isAudioMuted {
                self.observedTabAudioMuted = true
                if !self.lastMediaState.isMuted {
                    self.lastMediaState.isMuted = true
                    self.panel.hudContainer.apply(self.lastMediaState)
                }
            } else if self.observedTabAudioMuted {
                self.observedTabAudioMuted = false
                self.lastMediaState.isMuted = state.media?.isMuted ?? false
                self.panel.hudContainer.apply(self.lastMediaState)
                self.refreshMediaState()
            }
        }
    }

    /// Ends a hosted or staged session: the web view leaves the lens with the frame size it always had (its pane
    /// takes it back as is). Nothing in the page is restored because nothing in it was changed.
    private func restoreAndDetach(notifyRestoreView: Bool, immediate: Bool = false, exitDelay: TimeInterval = 0) {
        generation &+= 1
        stopPolling()
        hostedTabObserver?.cancel()
        hostedTabObserver = nil
        observedTabAudioMuted = false
        let itemID = hostedItemID ?? stagedItemID ?? pendingItemID
        let tab = hostedTab ?? stagedTab
        let prevPane = previousTabPane
        let session = videoOnlySession
        pendingItemID = nil
        hostedItemID = nil
        hostedTab = nil
        stagedTab = nil
        stagedItemID = nil
        previousTabPane = nil
        videoOnlySession = nil
        presentation = .none
        lastMediaState = MiniplayerMediaState()
        if itemID != nil {
            DispatchQueue.main.async { [weak self] in self?.onDidLetGo?() }
        }

        // B goes first (exactly what was added is removed), then a claim WebKit hasn't answered is withdrawn.
        removeStyleSheet()
        VideoOnlyPresentation.shared.cancelPendingClaim()
        if let session {
            endVideoOnly(session, immediate: immediate, exitDelay: exitDelay)
        } else if closingVideoOnlySession == nil || immediate {
            panel.removeVideoOnlyHost()
            panel.dismiss()
        }
        panel.detachWebView()

        guard let tab else { return }
        tab.isHostedInMiniplayer = false
        // (#923) Its pane may already hold the web view again: AppKit's hidden-ancestor flag can be stale (see
        // `MiniplayerPanel.repairStaleHiddenFlag`), now or a turn later when the pane has laid it out.
        if let webView = tab.webView {
            MiniplayerPanel.repairStaleHiddenFlag(of: webView)
            DispatchQueue.main.async { [weak webView] in
                if let webView { MiniplayerPanel.repairStaleHiddenFlag(of: webView) }
            }
        }
        if notifyRestoreView, let itemID, tab.webView?.superview == nil {
            onRestoreTabView?(itemID)
            if let webView = tab.webView, webView.superview == nil,
               let prevPane, prevPane.hostedTab === tab
            {
                prevPane.show(tab: tab)
            }
        }
    }

    // MARK: - Page Scripts ("aere" content world)

    private static let videoLookupJS = """
      const media = () => Array.from(document.querySelectorAll('audio, video'));
      const audible = (m) => !m.paused && !m.ended && !m.muted && m.volume > 0;
      const pipCandidate = () => media().find((m) => m.tagName === 'VIDEO' && audible(m) && !m.disablePictureInPicture)
        || media().find((m) => m.tagName === 'VIDEO' && !m.paused && !m.disablePictureInPicture)
        || media().find((m) => m.tagName === 'VIDEO' && !m.disablePictureInPicture) || null;
      const chosen = () => {
        const s = window.__aereMiniplayer;
        const v = s && s.ref ? s.ref.deref() : null;
        return v && v.isConnected ? v : null;
      };
      const targetVideo = () => chosen() || pipCandidate();
      // (Media controls 2026-12-13) A live stream's seekable window ([start, end]) or null.
      const seekRange = (v) => {
        try {
          const r = v.seekable;
          if (!r || r.length === 0) { return null; }
          const start = r.start(0), end = r.end(r.length - 1);
          return isFinite(start) && isFinite(end) && end > start ? [start, end] : null;
        } catch (e) { return null; }
      };
      const snapshot = (v) => {
        if (!v) { return null; }
        const finite = isFinite(v.duration) && v.duration > 0;
        return {
          paused: !!v.paused,
          ended: !!v.ended,
          muted: !!v.muted,
          volume: isFinite(v.volume) ? v.volume : 1,
          currentTime: isFinite(v.currentTime) ? v.currentTime : 0,
          duration: isFinite(v.duration) ? v.duration : 0,
          live: v.duration === Infinity || (isNaN(v.duration) && v.readyState >= 1),
          canSeek: finite || !!seekRange(v)
        };
      };
    """

    /// (2026-12-09) Pauses the miniplayer's video (the × button).
    static let pauseScript = """
    return (() => {
    \(videoLookupJS)
      const v = targetVideo();
      if (window.__aereMedia && typeof window.__aereMedia.pause === 'function') { window.__aereMedia.pause(); }
      if (v && !v.paused) { v.pause(); }
      return true;
    })();
    """

    /// (2026-12-09) Minimize: a video that was playing and is paused now gets play() again.
    static let resumeIfPausedScript = """
    return (() => {
    \(videoLookupJS)
      const v = targetVideo();
      if (!v || !v.paused || v.ended) { return false; }
      if (window.__aereMedia && typeof window.__aereMedia.play === 'function') { window.__aereMedia.play(); }
      if (v.paused) { v.play().catch(() => {}); }
      return true;
    })();
    """

    static let togglePlayPauseScript = """
    return (() => {
    \(videoLookupJS)
      const v = targetVideo();
      if (!v) { return null; }
      if (window.__aereMedia && typeof window.__aereMedia.toggle === 'function') {
        window.__aereMedia.toggle(v);
      } else if (v.paused) {
        v.play().catch(() => {});
      } else {
        v.pause();
      }
      if (window.__aereMedia && typeof window.__aereMedia.report === 'function') {
        window.__aereMedia.report();
      }
      return snapshot(v);
    })();
    """

    static let skipScript = """
    return (() => {
    \(videoLookupJS)
      const v = targetVideo();
      if (!v) { return null; }
      const dur = isFinite(v.duration) && v.duration > 0 ? v.duration : 0;
      const cur = isFinite(v.currentTime) && v.currentTime >= 0 ? v.currentTime : 0;
      // (Media controls 2026-12-13) Moves only inside the seekable window when there is one: never past a live edge
      // (also a live player's that reports a large finite duration).
      const range = seekRange(v);
      if (dur <= 0 && !range) { return snapshot(v); }
      const next = range ? Math.min(range[1], Math.max(range[0], cur + delta)) : Math.min(dur, Math.max(0, cur + delta));
      v.currentTime = next;
      if (window.__aereMedia && typeof window.__aereMedia.report === 'function') {
        window.__aereMedia.report();
      }
      return snapshot(v);
    })();
    """

    static let seekFractionScript = """
    return (() => {
    \(videoLookupJS)
      const v = targetVideo();
      if (!v) { return null; }
      const dur = isFinite(v.duration) && v.duration > 0 ? v.duration : 0;
      if (dur > 0) {
        const clamped = Math.min(1, Math.max(0, fraction));
        v.currentTime = dur * clamped;
      }
      if (window.__aereMedia && typeof window.__aereMedia.report === 'function') {
        window.__aereMedia.report();
      }
      return snapshot(v);
    })();
    """

    static let setMutedScript = """
    return (() => {
    \(videoLookupJS)
      const v = targetVideo();
      if (!v) { return null; }
      if (window.__aereMedia && typeof window.__aereMedia.setMuted === 'function') {
        window.__aereMedia.setMuted(muted);
      } else {
        v.muted = !!muted;
      }
      return snapshot(v);
    })();
    """

    static let adjustVolumeScript = """
    return (() => {
    \(videoLookupJS)
      const v = targetVideo();
      if (!v) { return null; }
      const cur = isFinite(v.volume) ? v.volume : 1;
      const next = Math.min(1, Math.max(0, cur + delta));
      v.volume = next;
      if (delta > 0 && next > 0) {
        v.muted = false;
      }
      if (window.__aereMedia && typeof window.__aereMedia.report === 'function') {
        window.__aereMedia.report();
      }
      return snapshot(v);
    })();
    """

    /// (#910) The one read-only look at the page. Chooses the video (`AerePageScript.pipCandidate` priority) when
    /// `fresh` or when the chosen one left the document, remembers it in the aere world only (a WeakRef; the page
    /// world can't see it), records `__aereMedia.lastPiPCandidate`, and answers where the video's picture is:
    /// the content box with `object-fit` / `object-position` applied, clipped to the element and to the viewport
    /// (CSS px, viewport-relative). It writes nothing to the DOM, never scrolls and never resizes anything.
    static let probeScript = """
    return (() => {
    \(videoLookupJS)
      const state = window.__aereMiniplayer || (window.__aereMiniplayer = { ref: null });
      let el = fresh ? null : chosen();
      // (PiP build) While WebKit shows the video in the panel (technique A), the panel's video is the one in picture in
      // picture: the HUD acts on it.
      const inPiP = document.pictureInPictureElement;
      if (!fresh && pinPiP && inPiP && inPiP.tagName === 'VIDEO') {
        el = inPiP;
        state.ref = new WeakRef(el);
      } else if (el && el.paused && media().some((m) => m !== el && m.tagName === 'VIDEO' && audible(m) && !m.disablePictureInPicture)) {
        // (#922) The chosen video is paused while another one plays with sound (a playlist's next element, an ad in
        // its own element): follow the one that plays. A muted loop playing next to a video the person paused doesn't.
        el = null;
      }
      if (!el) {
        el = pipCandidate();
        state.ref = el ? new WeakRef(el) : null;
        if (el && window.__aereMedia) { window.__aereMedia.lastPiPCandidate = el.id || el.currentSrc || 'video'; }
      }
      if (!el) {
        return { status: media().some((m) => m.tagName === 'VIDEO') ? 'error:InvalidStateError' : 'no-video' };
      }
      const vw = window.innerWidth, vh = window.innerHeight;
      const box = el.getBoundingClientRect();
      const cs = getComputedStyle(el);
      const k = el.offsetWidth > 0 ? box.width / el.offsetWidth : 1;
      const px = (name) => (parseFloat(cs[name]) || 0) * k;
      const content = {
        x: box.left + px('borderLeftWidth') + px('paddingLeft'),
        y: box.top + px('borderTopWidth') + px('paddingTop'),
        w: box.width - px('borderLeftWidth') - px('borderRightWidth') - px('paddingLeft') - px('paddingRight'),
        h: box.height - px('borderTopWidth') - px('borderBottomWidth') - px('paddingTop') - px('paddingBottom')
      };
      let pic = { x: content.x, y: content.y, w: content.w, h: content.h };
      const iw = el.videoWidth, ih = el.videoHeight;
      if (iw > 0 && ih > 0 && content.w > 0 && content.h > 0) {
        const fit = cs.objectFit || 'fill';
        let w = content.w, h = content.h;
        if (fit === 'contain' || fit === 'scale-down') {
          const s = Math.min(content.w / iw, content.h / ih);
          w = iw * s; h = ih * s;
          if (fit === 'scale-down' && s > k) { w = iw * k; h = ih * k; }
        } else if (fit === 'cover') {
          const s = Math.max(content.w / iw, content.h / ih);
          w = iw * s; h = ih * s;
        } else if (fit === 'none') {
          w = iw * k; h = ih * k;
        }
        const parts = String(cs.objectPosition || '50% 50%').split(/\\s+/);
        const place = (token, free) => {
          if (!token) { return free / 2; }
          if (token.endsWith('%')) { return free * (parseFloat(token) || 0) / 100; }
          if (token.endsWith('px')) { return (parseFloat(token) || 0) * k; }
          return free / 2;
        };
        pic = { x: content.x + place(parts[0], content.w - w), y: content.y + place(parts[1], content.h - h), w, h };
      }
      const left = Math.max(pic.x, content.x, 0), top = Math.max(pic.y, content.y, 0);
      const right = Math.min(pic.x + pic.w, content.x + content.w, vw);
      const bottom = Math.min(pic.y + pic.h, content.y + content.h, vh);
      const shown = right - left > 0.5 && bottom - top > 0.5 && cs.visibility !== 'hidden';
      let aspect = 16 / 9;
      if (iw > 0 && ih > 0) { aspect = iw / ih; } else if (box.width > 0 && box.height > 0) { aspect = box.width / box.height; }
      if (!isFinite(aspect) || aspect <= 0) { aspect = 16 / 9; }
      // (Fallback B) The video's structural path for the scoped style sheet; none inside a shadow root.
      let selector = null;
      if (el.getRootNode() === document) {
        const steps = [];
        let node = el, ok = true;
        while (node && node !== document.documentElement) {
          const parent = node.parentElement;
          if (!parent) { ok = false; break; }
          steps.unshift((node === el ? 'video' : '*') + ':nth-child(' + (Array.prototype.indexOf.call(parent.children, node) + 1) + ')');
          node = parent;
        }
        if (ok && steps.length) { selector = ':root > ' + steps.join(' > '); }
      }
      return {
        status: 'ok',
        visible: shown ? [left, top, right - left, bottom - top] : null,
        innerWidth: vw,
        innerHeight: vh,
        aspect: Math.min(3.0, Math.max(0.4, aspect)),
        media: snapshot(el),
        selector
      };
    })();
    """
}
