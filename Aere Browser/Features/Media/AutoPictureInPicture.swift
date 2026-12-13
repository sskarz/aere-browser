//
//  AutoPictureInPicture.swift
//  Aere Browser
//
//  (M13b) Auto picture-in-picture (Arc's "automatic PiP"): when a tab with a playing video stops being shown in a
//  window — another tab selected, another Space, a Split View pane taken away — that video pops out into the
//  floating MiniplayerPanel (default) or native System PiP when `aere.media.useNativePiP` is enabled; when the
//  window shows the tab again, the video returns cleanly into the page. Settings ▸ Browsing switch
//  `aere.media.autoPictureInPicture` (on by default).
//

import AppKit
import Foundation

@MainActor
final class AutoPictureInPicture {
    static let useNativePiPKey = "aere.media.useNativePiP"

    /// Optional fallback preference to route pop-outs through native WebKit System PiP instead of MiniplayerPanel.
    static var useNativePiP: Bool {
        get { UserDefaults.standard.bool(forKey: useNativePiPKey) }
        set { UserDefaults.standard.set(newValue, forKey: useNativePiPKey) }
    }

    /// Floating miniplayer: WebKit's own video-only container in Aere's panel (PiP build 2026-12-08), crop lens +
    /// scoped style sheet as the fallback.
    let miniplayer = MiniplayerController()

    /// Host callbacks wired by BrowserWindowController so custom floating miniplayers can jump back to a tab,
    /// restore a reparented WKWebView into its TabPaneView, and read the browser window's NSScreen.
    var onJumpToTab: ((UUID) -> Void)? {
        didSet { miniplayer.onJumpToTab = onJumpToTab }
    }
    var onRestoreTabView: ((UUID) -> Void)? {
        didSet { miniplayer.onRestoreTabView = onRestoreTabView }
    }
    var hostWindowProvider: (() -> NSWindow?)? {
        didSet { miniplayer.hostWindowProvider = hostWindowProvider }
    }

    struct Event: Equatable {
        enum Kind: String { case enter, exit }
        let kind: Kind
        let itemID: UUID
        /// The page's answer to an enter request ("ok", "no-video", "error:<name>"); nil until it answers.
        var result: String?
    }

    /// The items the window showed at the last update.
    private(set) var displayed: Set<UUID> = []
    /// Tabs this window put into PiP / miniplayer that haven't been shown again.
    private(set) var poppedOut: Set<UUID> = []
    /// Every enter / exit request, oldest first (tests and diagnostics).
    private(set) var events: [Event] = []
    /// Tabs a close was sent to, oldest first (tests).
    private(set) var closeRequests: [UUID] = []

    /// (Tests) Ask native WebKit PiP in a dry run and count closes instead of opening a real System PiP window.
    static var recordsInsteadOfPresenting = defaultRecordsInsteadOfPresenting
    /// Under the XCTest host no native System PiP window may open on the owner's desktop: native PiP requests are
    /// dry runs unless the run opts in with `TEST_RUNNER_AERE_REAL_PIP=1` (#241).
    static let defaultRecordsInsteadOfPresenting: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil && environment["AERE_REAL_PIP"] != "1"
    }()

    /// Tabs shown again before their enter request was answered.
    private var closeWhenAnswered: Set<UUID> = []
    /// (PiP build, #965) Tabs left while the miniplayer was still giving their video back: the page's "in picture in
    /// picture" flag is left alone then (#232), and they are asked again once that presentation has ended.
    private var retryAfterOwnClose: Set<UUID> = []
    private weak var lastWorkspace: Workspace?
    private var lastEnabled = false
    /// (#979, #981) Tabs left (or still away after the miniplayer's own presentation ended) while their page still
    /// read "in picture in picture". The page's "left picture in picture" report can arrive well after the switch on
    /// a loaded machine (it is sent from WebKit's leave events). No timer: a tab is followed until it is shown again,
    /// closed or forgotten, stops being a pop-out candidate (paused, no video…), or its page reports leaving, and
    /// then it pops out.
    private var watchedPagePiP: [UUID: ObservationLoop] = [:]

    init() {
        miniplayer.onDidCloseKeepingAudio = { [weak self] id in
            guard let self else { return }
            self.poppedOut.remove(id)
            self.closeWhenAnswered.remove(id)
            self.events.append(Event(kind: .exit, itemID: id, result: nil))
        }
        miniplayer.onDidReplaceHostedTab = { [weak self] oldID in
            guard let self else { return }
            self.poppedOut.remove(oldID)
            self.closeWhenAnswered.remove(oldID)
            self.events.append(Event(kind: .exit, itemID: oldID, result: nil))
        }
        miniplayer.onVideoOnlyPresentationEnded = { [weak self] in self?.retryLeftDuringOwnClose() }
    }

    /// Whether a tab's media should pop out when it is switched away from.
    /// `ownPictureInPicture`: the page's picture in picture is (or was a moment ago) the miniplayer's own
    /// video-only presentation, which doesn't count as "already in picture in picture" (#965).
    static func shouldPopOut(_ media: MediaState?, ownPictureInPicture: Bool = false) -> Bool {
        guard let media else { return false }
        return media.isPlaying && media.hasVideo && media.allowsPictureInPicture && media.canAutoPictureInPicture
            && (!media.isInPictureInPicture || ownPictureInPicture)
    }

    /// The window now shows `now` (selected tab, or every pane of its Split View).
    func update(displayed now: Set<UUID>, workspace: Workspace, enabled: Bool) {
        // (M13b QA, #233) A tab closed (or pinned tab unloaded) while popped out is forgotten.
        for id in poppedOut.union(closeWhenAnswered) where !Self.isLiveTab(id, in: workspace) {
            forget(id)
        }
        if let activeID = miniplayer.activeOrPendingItemID,
           (!Self.isLiveTab(activeID, in: workspace)
            || (miniplayer.hostedTab != nil && workspace.items[activeID]?.tab !== miniplayer.hostedTab))
        {
            forget(activeID)
        }

        let previous = displayed
        displayed = now
        guard previous != now else { return }
        for id in now where watchedPagePiP[id] != nil { stopWatchingPagePictureInPicture(id) }

        // Shown again: put the video back in the page. If the page hasn't answered the enter request yet, close
        // when it does (a close sent while PiP is still opening is dropped).
        for id in poppedOut where now.contains(id) {
            poppedOut.remove(id)
            events.append(Event(kind: .exit, itemID: id, result: nil))
            if events.contains(where: { $0.itemID == id && $0.kind == .enter && $0.result == nil }) {
                closeWhenAnswered.insert(id)
            } else {
                close(id, workspace: workspace)
            }
        }
        if let activeID = miniplayer.activeOrPendingItemID, now.contains(activeID), !poppedOut.contains(activeID) {
            miniplayer.dismiss(itemID: activeID, restoreTabViewIfNeeded: true)
        }

        lastWorkspace = workspace
        lastEnabled = enabled
        retryAfterOwnClose.formIntersection(Set(workspace.items.keys).subtracting(now))
        guard enabled else { return }
        for id in previous.subtracting(now) {
            guard let tab = workspace.items[id]?.tab as? WebKitTab else { continue }
            // (2026-12-11, fullscreen fix) A page in element fullscreen is on screen in WebKit's full-screen window;
            // popping its video out would throw it out of fullscreen.
            guard !tab.isInElementFullscreen else { continue }
            guard Self.shouldPopOut(tab.state.media, ownPictureInPicture: miniplayer.pictureInPictureIsOurs(of: tab)) else {
                var inline = tab.state.media
                inline?.isInPictureInPicture = false
                if miniplayer.ownsPictureInPicture(of: tab), Self.shouldPopOut(inline) {
                    retryAfterOwnClose.insert(id)
                } else if tab.state.media?.isInPictureInPicture == true, Self.shouldPopOut(inline) {
                    watchPagePictureInPicture(id, tab: tab)
                }
                continue
            }
            popOut(id, tab: tab, workspace: workspace)
        }
    }

    /// (#979, #981) Follows a tab whose pop-out was refused only because its page read "in picture in picture":
    /// once the page reports leaving it (and the video still plays), the tab pops out as if that had been known at
    /// the switch. While the page's own picture in picture stays on, nothing pops out (#232); the watch ends when
    /// the tab is shown, closed or forgotten, or stops being a candidate (a pause, no video, auto-PiP off).
    private func watchPagePictureInPicture(_ id: UUID, tab: WebKitTab) {
        stopWatchingPagePictureInPicture(id)
        watchedPagePiP[id] = ObservationLoop { [weak self, weak tab] in
            guard let self, let tab else { return }
            // Reading the state makes the loop run again on the page's next report.
            let media = tab.state.media
            var inline = media
            inline?.isInPictureInPicture = false
            let candidate = Self.shouldPopOut(inline)
            guard !candidate || media?.isInPictureInPicture != true else { return }
            // Decided in the next turn: the loop isn't cancelled from inside its own body.
            DispatchQueue.main.async { [weak self, weak tab] in
                guard let self, self.watchedPagePiP[id] != nil else { return }
                self.stopWatchingPagePictureInPicture(id)
                guard let tab, self.lastEnabled,
                      let workspace = self.lastWorkspace, Self.isLiveTab(id, in: workspace),
                      workspace.items[id]?.tab === tab, !self.displayed.contains(id), !self.poppedOut.contains(id)
                else { return }
                if self.miniplayer.ownsPictureInPicture(of: tab) {
                    // Our own presentation is still being given back: asked again when it has ended.
                    self.retryAfterOwnClose.insert(id)
                    return
                }
                guard Self.shouldPopOut(tab.state.media) else { return }
                self.popOut(id, tab: tab, workspace: workspace)
            }
        }
    }

    private func stopWatchingPagePictureInPicture(_ id: UUID) {
        watchedPagePiP.removeValue(forKey: id)?.cancel()
    }

    /// (#981, tests) Tabs left while the miniplayer was still giving their video back.
    var retryAfterOwnCloseIDs: Set<UUID> { retryAfterOwnClose }

    /// (#979, tests) Tabs followed for their page leaving its own picture in picture.
    var watchedPagePictureInPictureIDs: Set<UUID> { Set(watchedPagePiP.keys) }

    /// Once the miniplayer's previous presentation has ended, a tab left meanwhile and still away pops out.
    private func retryLeftDuringOwnClose() {
        let ids = retryAfterOwnClose
        retryAfterOwnClose = []
        guard lastEnabled, let workspace = lastWorkspace else { return }
        for id in ids where !displayed.contains(id) && !poppedOut.contains(id) {
            guard let tab = workspace.items[id]?.tab as? WebKitTab, Self.isLiveTab(id, in: workspace),
                  !miniplayer.ownsPictureInPicture(of: tab) else { continue }
            guard Self.shouldPopOut(tab.state.media, ownPictureInPicture: miniplayer.pictureInPictureIsOurs(of: tab)) else {
                // (#981) The page still reads "in picture in picture" after our presentation ended (its report is
                // late, past the moment it counts as ours): follow it until it reports leaving.
                var inline = tab.state.media
                inline?.isInPictureInPicture = false
                if tab.state.media?.isInPictureInPicture == true, Self.shouldPopOut(inline) {
                    watchPagePictureInPicture(id, tab: tab)
                }
                continue
            }
            popOut(id, tab: tab, workspace: workspace)
        }
    }

    private func popOut(_ id: UUID, tab: WebKitTab, workspace: Workspace) {
        poppedOut.insert(id)
        let index = events.count
        events.append(Event(kind: .enter, itemID: id, result: nil))

        if Self.useNativePiP {
            let request = Self.recordsInsteadOfPresenting ? "return await window.__aereMedia.enterPiP(true);"
                : "return await window.__aereMedia.enterPiP();"
            tab.callInAereWorld(request) { [weak self, weak workspace] result in
                guard let self, self.events.indices.contains(index) else { return }
                let answer = result as? String ?? "error:none"
                self.events[index].result = answer
                if answer != "ok" { self.poppedOut.remove(id) }
                if self.closeWhenAnswered.remove(id) != nil, answer == "ok", self.displayed.contains(id), let workspace {
                    self.close(id, workspace: workspace)
                }
            }
        } else {
            miniplayer.enter(
                itemID: id,
                tab: tab,
                shouldContinue: { [weak self, weak workspace] in
                    guard let self, let workspace else { return false }
                    return self.poppedOut.contains(id)
                        && !self.displayed.contains(id)
                        && Self.isLiveTab(id, in: workspace)
                },
                completion: { [weak self, weak workspace] answer in
                    guard let self, self.events.indices.contains(index) else { return }
                    self.events[index].result = answer
                    if answer != "ok" { self.poppedOut.remove(id) }
                    if self.closeWhenAnswered.remove(id) != nil, answer == "ok", self.displayed.contains(id), let workspace {
                        self.close(id, workspace: workspace)
                    }
                }
            )
        }
    }

    private static func isLiveTab(_ id: UUID, in workspace: Workspace) -> Bool {
        guard let tab = workspace.items[id]?.tab as? WebKitTab else { return false }
        return !tab.isClosed && tab.webView != nil
    }

    /// Closes `id`'s miniplayer or native PiP. WebKit drops a close that lands while the native PiP window
    /// is still animating in, so native PiP retries twice (0.6 s apart) while the tab stays shown.
    private func close(_ id: UUID, workspace: Workspace, attempt: Int = 0) {
        guard let tab = workspace.items[id]?.tab as? WebKitTab else { return }
        if attempt == 0 {
            closeRequests.append(id)
        }
        if miniplayer.activeOrPendingItemID == id {
            miniplayer.dismiss(
                itemID: id,
                restoreTabViewIfNeeded: displayed.contains(id)
            )
        }
        guard Self.useNativePiP || tab.state.media?.isInPictureInPicture == true else { return }
        guard !Self.recordsInsteadOfPresenting else { return }
        // (PiP build) The miniplayer's own video-only presentation (WebKit's PiP mode, shown in our panel) is ended by
        // the miniplayer; a native close here would race it.
        guard !miniplayer.ownsPictureInPicture(of: tab) else { return }
        tab.closeMediaPresentations()
        guard attempt < 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak workspace, weak tab] in
            guard let self, let workspace, let tab, self.displayed.contains(id), !self.poppedOut.contains(id),
                  tab.state.media?.isInPictureInPicture == true, !self.miniplayer.ownsPictureInPicture(of: tab) else { return }
            self.close(id, workspace: workspace, attempt: attempt + 1)
        }
    }

    /// The tab closed, unloaded, or moved to another window: forget it.
    func forget(_ id: UUID) {
        poppedOut.remove(id)
        closeWhenAnswered.remove(id)
        retryAfterOwnClose.remove(id)
        stopWatchingPagePictureInPicture(id)
        displayed.remove(id)
        miniplayer.forget(id)
    }

    /// Manual PiP / miniplayer toggle invoked from the sidebar mini-player button.
    func enterManual(itemID: UUID, workspace: Workspace, completion: ((String) -> Void)? = nil) {
        guard let tab = workspace.items[itemID]?.tab as? WebKitTab else {
            completion?("error:none")
            return
        }
        if Self.useNativePiP {
            let request = Self.recordsInsteadOfPresenting ? "return await window.__aereMedia.enterPiP(true);"
                : "return await window.__aereMedia.enterPiP();"
            tab.callInAereWorld(request) { result in
                completion?(result as? String ?? "error:none")
            }
        } else {
            miniplayer.enter(
                itemID: itemID,
                tab: tab,
                shouldContinue: { [weak self, weak workspace] in
                    guard let self, let workspace else { return false }
                    return !self.displayed.contains(itemID) && Self.isLiveTab(itemID, in: workspace)
                },
                completion: { result in
                    completion?(result)
                }
            )
        }
    }

    /// Items whose card PiP request is still running (hand-over from the miniplayer, then the page's answer).
    private var systemPictureInPictureInFlight: Set<UUID> = []

    /// (Media controls 2026-12-13, #1901) Apple's own picture-in-picture window for `itemID`'s video (the media card's
    /// Picture in Picture button), whatever `useNativePiP` says. If the miniplayer is showing that video it hands it
    /// over first: its presentation (WebKit's picture-in-picture mode, routed into our panel) ends keeping the video
    /// playing, and the request goes out once WebKit has put the video back inline (a request made while the old
    /// presentation is still ending is dropped). The answer is the page's ("ok", "no-video", "error:<name>"). Under
    /// the test host the request is the dry run (#241).
    func enterSystemPictureInPicture(itemID: UUID, workspace: Workspace, completion: ((String) -> Void)? = nil) {
        guard let tab = workspace.items[itemID]?.tab as? WebKitTab, tab.webView != nil else {
            completion?("error:none")
            return
        }
        if systemPictureInPictureInFlight.contains(itemID) { return }  // a second press during the hand-over
        systemPictureInPictureInFlight.insert(itemID)
        let finish: (String) -> Void = { [weak self] result in
            self?.systemPictureInPictureInFlight.remove(itemID)
            completion?(result)
        }
        let request = { [weak tab] in
            guard let tab, !tab.isClosed else {
                finish("error:none")
                return
            }
            // A presentation for this request is the person's, not a late one for the miniplayer (#1901).
            if let webView = tab.webView { VideoOnlyPresentation.shared.allowSystemPresentation(from: webView) }
            let script = Self.recordsInsteadOfPresenting ? "return await window.__aereMedia.enterPiP(true);"
                : "return await window.__aereMedia.enterPiP();"
            tab.callInAereWorld(script) { result in
                finish(result as? String ?? "error:none")
            }
        }
        guard miniplayer.activeOrPendingItemID == itemID || miniplayer.ownsPictureInPicture(of: tab) else {
            request()
            return
        }
        // The person chose Apple's window: the miniplayer lets go, and a later switch doesn't count as ours to close.
        poppedOut.remove(itemID)
        closeWhenAnswered.remove(itemID)
        retryAfterOwnClose.remove(itemID)
        stopWatchingPagePictureInPicture(itemID)
        miniplayer.handOff(tab: tab) { request() }
    }

    func exitManual(itemID: UUID, workspace: Workspace) {
        guard let tab = workspace.items[itemID]?.tab as? WebKitTab else { return }
        if miniplayer.activeOrPendingItemID == itemID {
            poppedOut.remove(itemID)
            closeWhenAnswered.remove(itemID)
            miniplayer.dismiss(itemID: itemID, restoreTabViewIfNeeded: displayed.contains(itemID))
        }
        if Self.useNativePiP || tab.state.media?.isInPictureInPicture == true, !miniplayer.ownsPictureInPicture(of: tab) {
            tab.closeMediaPresentations()
        }
    }

    /// Tears down any active floating miniplayer / PiP session when the owning browser window closes.
    func tearDownAll() {
        miniplayer.tearDown()
        poppedOut.removeAll()
        closeWhenAnswered.removeAll()
        retryAfterOwnClose.removeAll()
        for id in Array(watchedPagePiP.keys) { stopWatchingPagePictureInPicture(id) }
        displayed.removeAll()
    }
}
