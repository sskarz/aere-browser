//
//  WebKitTab.swift
//  Aere Browser
//
//  A tab backed by one long-lived WKWebView (created lazily, released while hibernated), plus its
//  web-compatibility delegates:
//    • WKNavigationDelegate — external schemes, downloads (attachment / unshowable MIME / <a download>),
//      ⌘-click to background tab, friendly failures, crash detection.
//    • WKUIDelegate — window.open / target=_blank → related tab (keeps window.opener for OAuth), window.close,
//      alert/confirm/prompt shown inside the tab, <input type=file>, camera/microphone permission.
//  KVO on the web view feeds TabWebState; values are only written when they change, so observers of a
//  property don't wake for unrelated KVO traffic (estimatedProgress fires many times per load).
//

import AppKit
import Foundation
import ObjectiveC
import WebKit

@MainActor
final class WebKitTab: NSObject, BrowserTabHandle {
    let id: UUID
    let profile: TabProfile
    let state = TabWebState()
    /// Nil while the tab is hibernated or was restored at launch and not selected yet.
    private(set) var webView: WKWebView?
    var openerID: UUID?
    /// (Your Machines) The page of another Mac that opened this tab's window, until its first address is decided.
    fileprivate var openedByPage: URL?
    /// (Basics) A link dragged from `page` to the sidebar opens in this tab.
    func isOpened(by page: URL?) {
        if RemotePages.shared.site(of: page) != nil { openedByPage = page }
    }
    /// The address a page of another Mac leads to is being looked up: its load starts in a moment.
    fileprivate(set) var isFollowingToOtherMac = false {
        didSet { if oldValue, !isFollowingToOtherMac { AgentTabEvents.signal(id) } }
    }
    /// (Your Machines) Redirects from one server of another Mac to the next.
    private var otherMacHops = RemotePages.Hops()
    /// (Your Machines) The main frame's address that was let through last: what a redirect leads away from.
    private var lastAllowedAddress: URL?
    weak var host: TabHost?
    /// (2026-12-13, tests) Plain cross-site link clicks this (pinned) tab sent to Peek instead of following.
    private(set) var pinnedLinkPeeks = 0
    /// Peek and Little Arc: window.open / target=_blank load in this tab instead of opening another one.
    var opensNewWindowsInPlace = false
    /// (Sign-in Slip, 2026-12-14) Asked first about every address this tab's main frame is about to load (a link, a script,
    /// a form, a server redirect, a new window's first address), whatever its scheme. True = the owner took the address
    /// (an app's sign-in finishing at its callback) and the tab must not load it. Nil for every other tab.
    var mainFrameAddressTaker: ((URL) -> Bool)?
    /// (Nightly 2026-12-15, SEC-W1) No "Visit anyway" past a bad certificate: an agent's tab, or a sign-in slip's page
    /// (the slip and its pop-ups have a `mainFrameAddressTaker`).
    var refusesCertificateBypass: Bool { isAgentControlled || mainFrameAddressTaker != nil }
    /// (Sign-in Slip) Headers the first request of `load(_:fromExtension:headers:)` carried. A server redirect would carry
    /// them on (the network copies a request's headers to its redirect), so the first redirect is loaded again without
    /// them; then this is cleared. Only the first page gets an app's headers.
    private var firstLoadHeaderNames: Set<String> = []
    /// (Managing things) What this document was allowed to use, by the origin that asked (the page's, or a frame's).
    private(set) var grantedOrigins: [SitePermission: Set<String>] = [:]
    /// The link under the last right-click (reported by AerePageScript), for "Open Link in Peek".
    private(set) var contextLinkURL: URL?
    /// (Basics) The picture under it, for "Copy Image Address".
    private(set) var contextImageURL: URL?
    func forgetContextTarget() { (contextLinkURL, contextImageURL) = (nil, nil) }
    /// (M16d) The link the pointer is over (from WebKit's native hover callback), for modifier-key changes.
    private(set) var hoveredLinkURL: URL?
    /// (Basics 2) The pane that shows the page says where the link goes.
    weak var linkPane: TabPaneView?
    private func pointer(on link: URL?) {
        // (A pane it has left shows another tab by now.)
        if let linkPane, linkPane.hostedTab === self { linkPane.pointer(on: link) }
    }
    /// (M6) Content blocking can be off per Space; moving the tab re-applies the rule lists.
    var spaceID: UUID? {
        didSet {
            if oldValue != spaceID, webView != nil { engine?.contentConfigurator?.tabDidChangeSpace(self) }
        }
    }

    private(set) weak var engine: WebKitTabEngine?
    /// (Pages 2026-12-13) Saved logins, for the HTTP sign-in sheet.
    var passwordManager: PasswordManager? { engine?.passwords }
    private var observations: [NSKeyValueObservation] = []
    /// (M13a) WebKit's `_isPlayingAudio` for the live web view (nil without one, or without that property).
    private var playingAudioObserver: PlayingAudioObserver?
    /// The last URL the user typed/picked for this tab; lets that navigation hand off to other apps.
    private var userInitiatedURL: URL?
    /// (SEC-W1) Set when that URL came from an extension (`tabs.update`, `tabs.create`), not the user. It still counts
    /// as the tab's own address, but never as typed: another app's scheme always asks first.
    private var extensionRequestedURL: URL?
    /// Saved back/forward list for the next `wake()` (hibernation or session restore).
    private(set) var savedInteractionState: Data?
    /// The page that was restored from `savedInteractionState` doesn't count as a new history visit.
    private var isRestoringSession = false
    /// (2026-12-13, sites that stopped loading) The restored page has committed. From then on the restore is over for
    /// everything but the history check at its finish: a later main-frame navigation (a sign-in form, a Cloudflare
    /// check's POST, a link) is the page's or the user's own and is never treated as the restore.
    private var restoreDidCommit = false
    /// The restore's own navigation is still on its way (not committed yet).
    private var isRestoreLoadPending: Bool { isRestoringSession && !restoreDidCommit }
    /// (Bundle fixes 2026-12-13, review of #78) Tests: the restore's own navigation is still on its way.
    var restoreLoadIsPending: Bool { isRestoreLoadPending }
    /// (Bundle fixes 2026-12-13) Each wake starts a new restore; a decision of an older one never ends a newer one.
    private var restoreSerial = 0
    /// (Bundle fixes 2026-12-13) The decision below cancels the restore's navigation only to carry it on another way
    /// (show the committed page instead of a download, an upgraded or cleaned address): the restore isn't over.
    private var restoreContinuesAfterCancel = false
    /// (#518) The last addresses this tab's navigations handed to a download (newest last, at most 8).
    private(set) var downloadedNavigationURLs: [URL] = []
    /// (2026-12-22) The answer just now is a text file for the agent to read (`AgentNavigationHooks.openAsText`, once its bytes come).
    private(set) var textFileURL: URL?
    /// Downloads started from WebKit's right-click menu (Download Image / Linked File / Video) in this tab.
    private(set) var contextMenuDownloads = 0
    /// (EN-5) Whether the person or the page starts a download, and the ones a card asks about.
    var downloadStarts = PageDownloadStarts()
    var downloadsWaitingForAnswer: [@MainActor (Bool) -> Void] = []
    /// Which of the page's own `window.print()` calls are answered, and how many there were (tests).
    var pagePrints = PagePrints()
    var pagePrintAsks = 0
    /// When a PDF came into a frame of this page (uptime), until one is printed.
    var framedPDFAt: TimeInterval?
    /// The addresses whose page turned out to be a PDF. (Kept: Back may bring one without asking the server.)
    private var pdfAddresses: Set<String> = []
    var showsPDF: Bool { webView?.url.map { pdfAddresses.contains(Self.withoutFragment($0)) } ?? false }
    private static func withoutFragment(_ url: URL) -> String { String(url.absoluteString.prefix { $0 != "#" }) }
    /// (Idle tabs) The downloads this page started (newest last, at most 8); see `hasDownloadInProgress`.
    private var pageDownloads: [DownloadItem] = []
    /// (#518) Addresses a restored session must not load: WebKit's `interactionState` also carries the pending
    /// (provisional) URL, so a page reopened while a download was starting would load the download again.
    var restoreSkipsURLs: Set<URL> = []
    /// (M15a QA, #312) Form resubmissions a session restore tried and was refused (tests).
    private(set) var refusedRestoredFormResubmissions = 0
    /// (M7) The page's scroll offset, read just before it hibernates. A restored `interactionState` brings back
    /// the back/forward list but not the current page's offset, so it is reapplied when the woken page finishes
    /// loading (only if it is still the same URL).
    private var scrollBeforeHibernation: (url: URL?, offset: CGPoint)?
    private var pendingScrollRestore: (url: URL?, offset: CGPoint)?
    private(set) var isClosed = false
    /// (M18 review round, #1646) One-shot callbacks run at the end of `close()`: the agent driver's waits and page calls
    /// and a grant card about this tab end at once instead of polling `isClosed`.
    private var closeWatchers: [UUID: @MainActor () -> Void] = [:]
    /// (M12d) Bumped on every main-frame commit: async work for one document (language detection, translation)
    /// checks it before writing anything.
    private(set) var documentSerial = 0
    /// (2026-12-18, quick settle) When a navigation of the main frame to another document was last ALLOWED (not a
    /// download, a refusal or a request still waiting on a card). The agent driver's settle reads it: the request and
    /// its (synchronous) allow reach here before the page's own settle answer, so an action that started a navigation
    /// without any sign the page can see (`location.assign`, `form.submit()`, a jump menu) isn't answered as if
    /// nothing happened. A held request is the card waits' business (`awaitPageQuestions`), not this.
    private(set) var mainFrameNavigationAllowedAt: Date? {
        didSet { AgentTabEvents.signal(id) }  // wakes a settle racing this tab
    }
    /// (M12e) The `Notification.permission` baked into this tab's page-world shim (see NotificationBake).
    var notificationBake: NotificationBake?
    /// (M7) Page-initiated top-level navigations to file: / data: that were refused.
    private(set) var blockedNavigationCount = 0
    /// (M7) Popups refused because the page opened too many at once (see `allowPopup`).
    private(set) var blockedPopupCount = 0
    /// Every `createWebViewWith:` WebKit asked this tab for (tests).
    private(set) var popupRequestCount = 0
    /// (#363) What WebKit said about the last one's opener (tests).
    private(set) var lastPopupKeptOpener: Bool?
    /// (#364) "Resend the form?" cards shown, and resends the user allowed (tests).
    private(set) var formResubmitPromptCount = 0
    /// (Security audit 2026-12-12, EN-1) "Open in <app>?" cards shown for links a page handed to another app (tests).
    private(set) var externalAppPromptCount = 0
    /// (M18) The last main-frame address the gate already answered in the policy callback (a server redirect to it is
    /// not asked twice).
    private var lastGatedRedirectURL: URL?
    /// (2026-12-18, redirects) The method of the last main-frame request the gate saw (a server redirect seen only in
    /// `didReceiveServerRedirect` after a POST is refused rather than asked), and the card that
    /// redirect is waiting on (nil once a newer navigation started: a late Allow then loads nothing).
    private var lastGatedMainFrameMethod: String?
    private var pendingRedirectAsk: UUID?
    private(set) var formResubmissionsAllowed = 0
    private var recentPopups: [Date] = []
    /// (2026-12-10 round 2) Windows the page opened on its own and the site's answer refused (`PopupBlocker`).
    private(set) var popupsBlockedWithoutGesture = 0
    /// Windows opened on their own because the site is allowed to.
    private(set) var popupsAllowedBySite = 0
    /// The page's "Pop-up blocked" notice (one per page; nil when nothing was blocked since the last commit).
    private(set) var popupNotice: PopupBlockedNotice?
    /// "Open It": the one window the next `createWebViewWith` may open without a gesture (address, until).
    private var openOncePopup: (url: URL, until: TimeInterval)?
    /// (Basics) "Open … in New Tab" was just chosen in the right-click menu: WebKit asks for that window as if the page had
    /// opened it by itself.
    private var menuOpen: (url: URL?, until: TimeInterval)?
    /// `url`: what the item opens, where it is known.
    func noteOpenedFromMenu(_ url: URL?) { menuOpen = (url, ProcessInfo.processInfo.systemUptime + 2) }

    private func consumeMenuOpen(_ url: URL?) -> Bool {
        guard let open = menuOpen else { return false }
        if ProcessInfo.processInfo.systemUptime <= open.until, let expected = open.url, expected != url { return false }
        menuOpen = nil
        return ProcessInfo.processInfo.systemUptime <= open.until
    }

    /// (Basics) The page in front is a PDF, whatever is on its way (`showsPDF` is about the address).
    var isShowingPDF: Bool {
        webView?.backForwardList.currentItem.map { pdfAddresses.contains(Self.withoutFragment($0.url)) } ?? false
    }
    /// (M7) JavaScript dialogs shown by the current page, and whether the user blocked the rest.
    private(set) var dialogsShownOnPage = 0
    private(set) var dialogsBlocked = false
    /// (Pages 2026-12-13) A close of this tab waiting for the page's `beforeunload` answer (WebKitTab+BeforeUnload).
    var pendingCloseRequest: TabCloseRequest?
    /// (Decisions 2026-12-13) A quit or window close waiting on the "Leave this page?" that reload / navigation put on
    /// screen (no close request behind it): called with the answer (WebKitTab+BeforeUnload).
    var leaveAnswerWaiters: [@MainActor (LeaveAnswer) -> Void] = []
    /// A `_tryClose` WebKit hasn't answered yet: its `webViewDidClose` is that answer, never the page's window.close(),
    /// even when the request already ended (timed out, or answered by "Leave").
    var awaitingTryClose = false
    /// "Leave this page?" questions that came on screen: a Delete sees by it that a page asked again.
    var leaveQuestionsShown = 0
    /// The last of those the person answered with Leave (which one, and when): a Delete doesn't ask that again.
    var lastLeave: (question: Int, at: TimeInterval)?
    /// Close requests the page had to answer, and "Leave this page?" questions WebKit asked (tests).
    var closeRequestsAsked = 0
    var beforeUnloadAsks = 0
    /// Questions let through without asking because nobody pressed or typed in the page (tests).
    var beforeUnloadSkippedWithoutInput = 0
    /// (Pages 2026-12-13) HTTP sign-in (WebKitTab+Challenges): challenges waiting while a saved login is looked up, a
    /// "Remember in Passwords" login waiting for the site's answer, the user name typed per protection space.
    var httpAuthLookup: (key: String, waiting: [(HTTPAuthPrompt.Answer) -> Void])?
    var pendingHTTPLoginSave: HTTPLoginSave?
    /// (Bundle fixes 2026-12-13) The last page and frame load addresses (and which of them were server redirects): a
    /// challenge for one of them may offer "Remember in Passwords" (its answer reaches the navigation delegate).
    var recentLoads: [(url: URL, at: Date)] = []
    /// The main frame's current load: its address and the server redirects it followed, in order.
    var mainFrameLoadChain: [URL] = []
    var lastHTTPAuthUsername: [String: String] = [:]
    /// Protection spaces the person cancelled: answered like Cancel until they load something themselves.
    var cancelledHTTPAuthSpaces: Set<String> = []
    /// Sign-in sheets shown, and challenges answered without asking after too many failures (tests).
    var httpAuthSheetsShown = 0
    var httpAuthGaveUp = 0
    /// (Bundle fixes 2026-12-13) Restores ended because their first main-frame decision wasn't "allow" (tests).
    private(set) var restoresEndedByDecision = 0

    /// At most this many popups per `popupBurstInterval` seconds per tab. WebKit already refuses window.open
    /// without a user gesture (`javaScriptCanOpenWindowsAutomatically = false`), but one gesture (or script run
    /// from a click handler) could otherwise open hundreds of tabs.
    static let maxPopupBurst = 4
    static let popupBurstInterval: TimeInterval = 2
    /// From the second dialog on a page, the dialog card offers "Block Dialogs" (an alert loop's way out).
    static let dialogsBeforeBlockOffer = 2

    /// Schemes WebKit renders itself; everything else is handed to another app (or refused).
    static let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "javascript",
                                          "webkit-extension"]

    /// True while this tab's live `WKWebView` is reparented into a floating miniplayer panel (never hibernate).
    var isHostedInMiniplayer = false {
        // (#2343) Its web view may have been in no view all along (the video alone was in the panel).
        didSet { if oldValue, !isHostedInMiniplayer { AereAppController.shared.pageMayBeFree(self) } }
    }
    /// Extension base origin (`webkit-extension://<uuid>`) bound to the current `webView`, or nil for normal tabs.
    private var boundExtensionOrigin: String?
    /// (Privacy 2026-12-10) The one main-frame rewrite per navigation (tracking parameters, `$removeparam`, HTTPS-First).
    let privacyNavigation = PrivacyNavigation()

    /// An unloaded tab: only state (URL, title) until `wake()`/`load(_:)`.
    init(id: UUID, engine: WebKitTabEngine, profile: TabProfile, url: URL?, title: String, interactionState: Data?) {
        self.id = id
        self.engine = engine
        self.profile = profile
        savedInteractionState = interactionState
        super.init()
        state.url = url
        state.title = title
        state.isHibernated = true
        state.favicon = engine.favicons.image(for: url, profile: profile)
    }

    /// (M9) Set by FaviconStore when the icon for this tab's origin arrives.
    func setFavicon(_ image: NSImage?) {
        guard state.favicon !== image else { return }
        state.favicon = image
        // (M9) Now Playing shows the favicon as artwork.
        if state.media != nil { engine?.onMediaChange?(self) }
    }

    /// A popup tab built on the configuration WebKit handed to `createWebViewWith:` (keeps window.opener).
    init(id: UUID, engine: WebKitTabEngine, profile: TabProfile, spaceID: UUID?,
         relatedConfiguration: WKWebViewConfiguration) {
        self.id = id
        self.engine = engine
        self.profile = profile
        self.spaceID = spaceID
        super.init()
        PageLook.separatePreferences(of: relatedConfiguration)
        installWebView(configuration: relatedConfiguration, url: nil)
    }

    var contentView: NSView? { webView }
    var isLoaded: Bool { webView != nil }

    /// Applied to the web view now and whenever a new one is created (wake after hibernation).
    var pageZoom: Double = 1 {
        didSet {
            if let webView, webView.pageZoom != pageZoom { webView.pageZoom = pageZoom }
        }
    }

    // MARK: Lifecycle

    /// (M17 pass 2) The live web view's preferences (refresh-rate changes are applied here), nil while unloaded.
    var webPreferences: WKPreferences? { webView?.configuration.preferences }

    /// (M18) Rebuilds this tab's user scripts (`AerePageFeatures.refreshUserScripts(of:)`).
    func rebuildPageFeatureScripts() {
        engine?.contentConfigurator?.rebuildUserScripts(of: self)
    }

    /// `url`: the page it is made for.
    private func installWebView(configuration: WKWebViewConfiguration, url: URL?) {
        let webView = AereWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        webView.tab = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // (Ink Nudge) WebKit's own swipe, for a page outside the page card (Paper Plane, Peek). In the card Aere draws the
        // swipe itself (HistorySwipeController): `TabPaneView` turns this off while it hosts the web view.
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        webView.identifier = NSUserInterfaceItemIdentifier("aere.webView")
        webView.pageZoom = pageZoom
        if AereLaunchOptions.current.isNonIntrusiveTesting { Self.ignoreWindowOcclusion(webView) }
        self.webView = webView
        // A page's own window without an address keeps the look of the page that writes it.
        if let url { PageLook.prepare(self, destination: url) }
        if state.isHibernated { state.isHibernated = false }
        startObserving()
        // (M13a) Sound: WebKit's "playing audio" flag, and the tab's mute carried over to a new web view.
        playingAudioObserver = PlayingAudioObserver(webView: webView) { [weak self] playing in
            guard let self, !self.isClosed else { return }
            self.assign(\.isPlayingAudio, playing)
        }
        assign(\.reportsPlayingAudio, playingAudioObserver != nil)
        if state.isAudioMuted { applyAudioMute() }
    }

    // MARK: Sound (M13a)

    func setAudioMuted(_ muted: Bool) {
        guard !isClosed else { return }
        if muted != state.isAudioMuted { Self.extensionEvents?.tab(self, didChange: .muted) }
        assign(\.isAudioMuted, muted)
        applyAudioMute()
    }

    /// WebKit's page mute when it has one; otherwise the page script mutes the main frame's media elements (and
    /// does again when the page reports unmuted media while the tab is muted).
    private func applyAudioMute() {
        guard let webView else { return }
        if PageAudio.setPageMuted(state.isAudioMuted, in: webView) { return }
        callInAereWorld("return window.__aereMedia ? window.__aereMedia.setMuted(muted) : null;",
                        arguments: ["muted": state.isAudioMuted])
    }

    /// (M13a, tests) The web view's `_WKMediaMutedState` bits (nil without a web view or the private API).
    var pageMutedState: UInt? { webView.flatMap(PageAudio.mutedState(of:)) }

    /// Pages that must keep running while their window is covered: agents' tabs, extension pages, and non-intrusive
    /// test runs (#159). The test runs' windows are ordered behind the user's apps on purpose, so they
    /// are usually fully occluded, and WebKit treats a page in an occluded window as hidden: `visibilityState`
    /// "hidden", DOM timers throttled to about one a second, `requestAnimationFrame` never called. Every test would
    /// then depend on what happens to be on the owner's screen. WKWebView's private `_windowOcclusionDetectionEnabled`
    /// (what WebKit's own API tests switch off) makes visibility depend only on the view being in a visible window
    /// and not hidden, so a background tab (not in a window) is still hidden. Checked with `responds(to:)`.
    static func ignoreWindowOcclusion(_ webView: WKWebView) {
        guard webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) else { return }
        webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
    }

    func wake() {
        guard webView == nil, !isClosed, let engine else { return }
        if savedInteractionState != nil || state.url != nil { state.wokeFromSleep = true }
        installWebView(configuration: engine.makeConfiguration(for: self), url: state.url)
        // (Learn Aere) A practice page is written by the app; WebKit would ask the network for its saved one.
        if let url = state.url, PracticePage.isPractice(url, profileID: profile.id) {
            savedInteractionState = nil
            load(url)
        } else if let saved = savedInteractionState {
            savedInteractionState = nil
            isRestoringSession = true
            restoreDidCommit = false
            restoreSerial += 1
            webView?.interactionState = saved
            // (Basics) A tab whose first address never opened has no page to bring back: it stood there white. It is tried again.
            if let webView, let url = state.url, webView.backForwardList.currentItem == nil, !webView.isLoading {
                isRestoringSession = false
                load(url)
                triesAgain = true
            }
        } else if let url = state.url {
            load(url)
        }
    }

    /// (Basics) The load that `wake` began for a tab without a page. Nobody asked for it just now, so a file is asked about first:
    /// it may have been downloaded before.
    private var triesAgain = false

    /// The last address of this tab became a download.
    private var endedAsDownload = false

    /// (Basics) Nothing but a download came of this tab.
    var hadOnlyADownload: Bool {
        guard endedAsDownload, !isAgentControlled, let webView = webView as? AereWebView else { return false }
        return webView.backForwardList.currentItem == nil && !webView.hasCommittedPage
    }

    func captureInteractionState() -> Data? {
        if let webView { return webView.interactionState as? Data }
        return savedInteractionState
    }

    func checkCanHibernate(_ completion: @escaping @MainActor (Bool) -> Void) {
        checkCanHibernate(allowingSilentPlayback: false, completion)
    }

    /// `allowingSilentPlayback` (Dog-ear, the idle rules only): media WebKit reports as playing doesn't keep the tab
    /// awake when WebKit says nothing is heard and the page muted its players (`Workspace.isMutedByThePageAndUnheard`; a muted
    /// autoplay preview). Playback Aere can't see (a frame, an embed) keeps it awake. Memory pressure and
    /// the archive keep the stricter answer.
    private func checkCanHibernate(allowingSilentPlayback: Bool, _ completion: @escaping @MainActor (Bool) -> Void) {
        // (M18, review round #1696) An agent tab sleeps only once its session's hold has passed (not while a call runs on
        // it, nor while it is the session's current tab), and never while its web view is in a visible window (the
        // monitor's lens, the off-screen input host, a window that shows it).
        guard let webView, !isClosed, !isHostedInMiniplayer, state.pendingPrompt == nil, state.agentAllowsSleep(),
              !(state.agentControl != nil && webView.shownWindow?.isVisible == true) else {
            completion(false)
            return
        }
        // Never cut off a call or a recording.
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return completion(false) }
        webView.requestMediaPlaybackState { [weak self] playback in
            guard let self else { return completion(false) }
            @MainActor func proceed() {
                let url = self.state.url
                self.callInAereWorld("return [window.scrollX, window.scrollY];") { [weak self] value in
                    if let pair = value as? [NSNumber], pair.count == 2 {
                        self?.scrollBeforeHibernation = (url, CGPoint(x: pair[0].doubleValue, y: pair[1].doubleValue))
                    }
                    completion(true)
                }
            }
            guard playback == .playing else { return proceed() }
            guard allowingSilentPlayback, Workspace.isMutedByThePageAndUnheard(self.state), !self.isHostedInMiniplayer,
                  self.state.media?.isInPictureInPicture != true else { return completion(false) }
            // The page's own player plays, muted by the page, and WebKit hears nothing: a muted autoplay preview.
            if Workspace.isSilentForSure(self.state) { return proceed() }
            // Every player of the page looks paused, yet WebKit says playing: WebKit paused a muted autoplay video itself
            // once the tab was hidden (it still answers .playing), or a frame plays. Only the first may sleep: every
            // player in the page is muted, none in PiP, and the page has no frame that could hold one.
            self.callInAereWorld(Self.onlyMutedPagePlayersScript) { value in
                guard (value as? NSNumber)?.boolValue == true else { return completion(false) }
                proceed()
            }
        }
    }

    /// (Dog-ear) True when the page (main frame) has players, all muted, none in Picture in Picture, and no frame or
    /// embed (whose players Aere can't see). Only a boolean comes back.
    static let onlyMutedPagePlayersScript = """
        const players = Array.from(document.querySelectorAll('audio, video'));
        if (players.length === 0 || document.pictureInPictureElement) { return false; }
        if (document.querySelector('iframe, frame, object, embed')) { return false; }
        return players.every((el) => el.muted && el.webkitPresentationMode !== 'picture-in-picture');
        """

    /// (Idle tabs) `checkCanHibernate`, plus what the background-tab budget and the glance rule never cut off: a download
    /// this page started that is still running, and a page holding text the user typed (see `dirtyFormScript`). Answers
    /// `false` for either; the 30-minute sweep asks it too.
    func checkCanSleep(_ completion: @escaping @MainActor (Bool) -> Void) {
        guard !hasDownloadInProgress else { return completion(false) }
        checkCanHibernate(allowingSilentPlayback: true) { [weak self] allowed in
            guard allowed, let self, self.webView != nil else { return completion(false) }
            // Only a boolean comes back: the values typed are never read out of the page.
            self.callInAereWorld(Self.dirtyFormScript) { [weak self] value in
                guard (value as? NSNumber)?.boolValue != true else { return completion(false) }
                guard let self, let web = self.webView as? AereWebView else { return completion(true) }
                // What the card shows when the tab wakes, until its page is there.
                SleepPictures.shared.take(of: web, for: self.id, url: self.state.url) { [weak self] in completion(self?.hasDownloadInProgress != true) }
            }
        }
    }

    /// (Idle tabs) True while a download this tab's page started is running (the download outlives nothing: it is
    /// WebKit's, tied to this web view).
    var hasDownloadInProgress: Bool { pageDownloads.contains { $0.status == .inProgress } }

    private func trackPageDownload() {
        guard let item = engine?.downloads.items.last else { return }
        pageDownloads.removeAll { $0.status != .inProgress }
        pageDownloads.append(item)
        if pageDownloads.count > 8 { pageDownloads.removeFirst() }
    }

    /// (Idle tabs) Whether any text field, text area, select, checkbox, radio button or file input of the main frame
    /// differs from what the page itself put there (`defaultValue`, `defaultChecked`, `defaultSelected`). Runs in the
    /// aere world, answers with one boolean, and reads values only to compare them. Range / colour / hidden / button
    /// inputs are skipped: their default and live values differ without the user typing anything. Rich-text editors
    /// (contenteditable): only the focused one holding text counts. Same-origin frames are looked at (4 deep); cross-origin frames cannot be.
    static let dirtyFormScript = """
    const texts = new Set(['text','search','email','url','tel','password','number','date','datetime-local','month','week','time','']);
    function dirty(doc, depth) {
        for (const el of doc.querySelectorAll('input,textarea,select')) {
            if (el.disabled) continue;
            if (el.tagName === 'SELECT') {
                for (const o of el.options) if (o.selected !== o.defaultSelected) return true;
                continue;
            }
            if (el.tagName === 'TEXTAREA') { if (el.value !== el.defaultValue) return true; continue; }
            const t = (el.type || '').toLowerCase();
            if (t === 'checkbox' || t === 'radio') { if (el.checked !== el.defaultChecked) return true; continue; }
            if (t === 'file') { if (el.files && el.files.length) return true; continue; }
            if (texts.has(t) && el.value !== el.defaultValue) return true;
        }
        // A rich-text editor cannot be compared with a default: the one holding the focus with text in it counts.
        const active = doc.activeElement;
        if (active && active.isContentEditable && (active.textContent || '').trim().length > 0) return true;
        if (depth < 4) {
            for (const frame of doc.querySelectorAll('iframe,frame')) {
                let inner = null;
                try { inner = frame.contentDocument; } catch (e) { inner = null; }
                if (inner && dirty(inner, depth + 1)) return true;
            }
        }
        return false;
    }
    return dirty(document, 0);
    """

    func hibernate() {
        guard let webView, !isClosed else { return }
        // A restore that hadn't finished ends with the web view: a later wake sets it again, a load doesn't.
        isRestoringSession = false
        restoreDidCommit = false
        pendingScrollRestore = scrollBeforeHibernation.flatMap { $0.url == state.url ? $0 : nil }
        scrollBeforeHibernation = nil
        savedInteractionState = webView.interactionState as? Data
        tearDownWebView()
        assign(\.isLoading, false)
        assign(\.estimatedProgress, 0)
        state.isHibernated = true
    }

    /// `closingPage`: the tab itself is closing (not hibernating or swapping web views), so WebKit is told to close
    /// the page at once instead of whenever the web view is finally freed.
    private func tearDownWebView(closingPage: Bool = false) {
        // (Pages 2026-12-13) A sign-in sheet's challenge goes with its page (hibernation included).
        abandonHTTPAuth()
        stopRequestedAt = nil
        allowedLoadWaitsSince = nil
        privacyNavigation.reset()
        popupNotice = nil
        openOncePopup = nil
        observations.removeAll()
        playingAudioObserver?.invalidate()
        playingAudioObserver = nil
        assign(\.isPlayingAudio, false)
        dismissPasswordSuggestions()
        // (M12e) The page stops listening for notification events.
        engine?.notifications?.tabDidLoseDocument(self)
        // (M12d) The page (and its translation) goes with the web view.
        engine?.translation?.tabDidLoseDocument(self)
        guard let webView else { return }
        // Its answer to a close goes with it.
        awaitingTryClose = false
        // (Closed-tab audio, 2026-12-12) Releasing a WKWebView does not stop its sound: the page keeps playing until
        // WebKit frees it, and anything still holding it (a picture-in-picture presentation, a pending script reply,
        // a fading tab-switch ghost) keeps it alive. So the page is silenced before it goes.
        // (2026-12-14, owner's report) A page in element fullscreen (a video's full-screen button, then ⌘W) lives in
        // WebKit's own full-screen window on its own macOS Space, with WebKit's placeholder left in the card. Pulling
        // the web view out of that window and closing the page at once left WebKit's exit half done: a stuck
        // full-screen Space and the placeholder covering the card. Read before `silence`, which starts the exit.
        let simulatedFullscreen = Self.elementFullscreenOverride[id] == true  // (tests)
        let leavingFullscreen = webView.fullscreenState != .notInFullscreen || simulatedFullscreen
        Self.silence(webView)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        if !leavingFullscreen { webView.removeFromSuperview() }
        (webView as? AereWebView)?.tab = nil
        self.webView = nil
        setMedia(nil)
        if leavingFullscreen {
            // WebKit takes the page out of fullscreen first (it puts the web view back in place of its placeholder),
            // then the page goes.
            Self.finishTeardownAfterLeavingFullscreen(webView, closingPage: closingPage, simulated: simulatedFullscreen)
        } else if closingPage {
            Self.closePage(of: webView)
        }
    }

    /// Web views of gone tabs that WebKit is still taking out of element fullscreen, kept until it has.
    private static var webViewsLeavingFullscreen: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// Gone pages on their way out of fullscreen, until macOS is back from the full-screen Space (`FullscreenExitWatch`).
    private static var settlingFullscreenExits = 0

    /// How long a gone tab's page may take to leave fullscreen before it is removed anyway (the exit animation
    /// takes about half a second), and how long after that macOS may take to come back to the browser's Space.
    static var fullscreenExitTimeout: TimeInterval = 3
    static var fullscreenSpaceReturnTimeout: TimeInterval = 2

    /// Whether a gone tab's page is still leaving element fullscreen, or macOS is still coming back from its Space:
    /// until then the browser window is not "away from the screen" (else the next tab's video would pop into the
    /// miniplayer for a moment).
    static var isClosedPageLeavingFullscreen: Bool { !webViewsLeavingFullscreen.isEmpty || settlingFullscreenExits > 0 }

    /// Waits for `webView` (already silenced, cut off from its tab, `closeAllMediaPresentations` sent) to be out of
    /// element fullscreen, then takes it out of the card and closes its page. `simulated`: a test's forced fullscreen
    /// (the real web view never entered WebKit's window), which only the timeout ends.
    private static func finishTeardownAfterLeavingFullscreen(_ webView: WKWebView, closingPage: Bool, simulated: Bool) {
        let key = ObjectIdentifier(webView)
        guard webViewsLeavingFullscreen[key] == nil else { return }
        // Listening for the Space change starts now: macOS may switch back during WebKit's exit animation.
        let watch = FullscreenExitWatch()
        let finish: @MainActor () -> Void = {
            guard let observation = webViewsLeavingFullscreen.removeValue(forKey: key) else { return }
            observation.invalidate()
            webView.removeFromSuperview()
            webView.isHidden = false
            if closingPage { closePage(of: webView) }
            watch.pageIsOut()
        }
        // On the next turn: WebKit may report the state before it has put the web view back in place of its
        // placeholder in the card. Hidden at once, so the gone page never shows over the next tab meanwhile.
        let finishSoon: @MainActor () -> Void = {
            webView.isHidden = true
            DispatchQueue.main.async { MainActor.assumeIsolated { finish() } }
        }
        webViewsLeavingFullscreen[key] = webView.observe(\.fullscreenState, options: [.new]) { webView, _ in
            MainActor.assumeIsolated {
                if webView.fullscreenState == .notInFullscreen { finishSoon() }
            }
        }
        // Already out (WebKit's close can end fullscreen at once).
        if !simulated, webView.fullscreenState == .notInFullscreen { return finishSoon() }
        DispatchQueue.main.asyncAfter(deadline: .now() + fullscreenExitTimeout) {
            MainActor.assumeIsolated { finish() }
        }
    }

    /// One gone page's way out of fullscreen: counts in `isClosedPageLeavingFullscreen` from the close until the page
    /// is out and macOS has switched back from the full-screen Space (or `fullscreenSpaceReturnTimeout` after the
    /// page is out), then lets browser windows re-read their place on the screen.
    @MainActor
    private final class FullscreenExitWatch {
        private var token: NSObjectProtocol?
        private var spaceChanged = false
        private var pageOut = false
        private var ended = false

        init() {
            WebKitTab.settlingFullscreenExits += 1
            token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.spaceChanged = true
                    self?.endIfSettled()
                }
            }
        }

        func pageIsOut() {
            pageOut = true
            endIfSettled()
            // Kept alive by this closure until then.
            DispatchQueue.main.asyncAfter(deadline: .now() + WebKitTab.fullscreenSpaceReturnTimeout) {
                MainActor.assumeIsolated { self.end() }
            }
        }

        private func endIfSettled() {
            if pageOut, spaceChanged { end() }
        }

        private func end() {
            guard !ended else { return }
            ended = true
            if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
            token = nil
            WebKitTab.settlingFullscreenExits -= 1
            NotificationCenter.default.post(name: WebKitTab.elementFullscreenDidChange, object: nil)
        }
    }

    /// Stops every sound and video of `webView` and leaves picture in picture: WebKit's page mute (also covers Web
    /// Audio), pause, and suspension so the page can't start playing again before it goes.
    static func silence(_ webView: WKWebView) {
        PageAudio.setPageMuted(true, in: webView)
        webView.pauseAllMediaPlayback(completionHandler: nil)
        webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        webView.closeAllMediaPresentations { }
    }

    private static let closePageSelector = NSSelectorFromString("_close")

    /// Closes the page in its web process now (WKWebView's private `_close`, what Safari does when a tab closes),
    /// instead of when the last reference to the web view goes. Looked up first; without it `silence` still holds.
    static func closePage(of webView: WKWebView) {
        guard webView.responds(to: closePageSelector),
              let method = class_getInstanceMethod(type(of: webView), closePageSelector) else { return }
        typealias Close = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(method_getImplementation(method), to: Close.self)(webView, closePageSelector)
    }

    // MARK: Commands

    func load(_ requested: URL) {
        load(requested, fromExtension: false)
    }

    /// `fromExtension`: an extension asked for this address (SEC-W1), so a scheme of another app asks first.
    func load(_ requested: URL, fromExtension: Bool) {
        load(requested, fromExtension: fromExtension, headers: [:])
    }

    /// (Sign-in Slip) `headers` go on this first request only (an app's sign-in may ask for some); the redirects and
    /// pages after it never carry them.
    func load(_ requested: URL, fromExtension: Bool, headers: [String: String]) {
        // (M7) Script URLs never come in through the address path (see AddressResolver).
        guard !isClosed, requested.scheme?.lowercased() != "javascript" else { return }
        // (Agent experience PR C) Aere's own addresses never reach WebKit: the window opens them in their own tab.
        guard !ArtifactAddress.isAere(requested) else {
            blockedNavigationCount += 1
            return
        }
        // (Privacy) Typed text without a scheme whose host fell back to http earlier goes straight to http.
        let url = privacyNavigation.addressToLoad(requested, tab: self)
        if webView == nil {
            wakeForNavigation(to: url)
        } else {
            swapWebViewIfExtensionOriginChanged(for: url)
        }
        guard let webView else { return }
        endPendingRestoreForUsersNavigation()
        stopRequestedAt = nil
        // (#364) A new address answers a waiting "Resend the form?" with Cancel.
        if state.pendingPrompt?.kind == .formResubmission { cancelPendingPrompt() }
        // (Pages 2026-12-13) And a sign-in sheet is left: its challenge is cancelled.
        abandonHTTPAuth()
        pendingHTTPLoginSave = nil
        cancelledHTTPAuthSpaces.removeAll()
        userInitiatedURL = url
        downloadStarts.willLoadAddress()
        extensionRequestedURL = fromExtension ? url : nil
        (triesAgain, endedAsDownload) = (false, false)
        firstLoadHeaderNames = []
        state.navigationFailure = nil
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            var request = URLRequest(url: url)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            firstLoadHeaderNames = Set(headers.keys)
            // (Learn Aere) The pages of the practice window are Aere's own.
            if let html = PracticePage.html(for: url, profileID: profile.id) {
                webView.loadSimulatedRequest(request, responseHTML: html)
                return
            }
            let navigation = webView.load(request)
            privacyNavigation.userDidLoad(url, navigation: navigation, tab: self)
        }
    }

    /// Creates the web view for an explicit navigation, keeping the saved back/forward list underneath it.
    private func wakeForNavigation(to url: URL) {
        guard webView == nil, let engine else { return }
        pendingScrollRestore = nil
        SleepPictures.shared.drop(id)
        boundExtensionOrigin = Self.extensionOrigin(of: url)
        installWebView(configuration: engine.makeConfiguration(for: self, initialURL: url), url: url)
        if let saved = savedInteractionState, boundExtensionOrigin == nil {
            savedInteractionState = nil
            webView?.interactionState = saved
        }
    }

    private static func extensionOrigin(of url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "webkit-extension", let host = url.host?.lowercased() else {
            return nil
        }
        return "webkit-extension://\(host)"
    }

    /// Swaps `webView` when crossing into/out of a `webkit-extension://` origin so WebKit receives the owning
    /// `WKWebExtensionContext.webViewConfiguration` (otherwise WebKit cancels the navigation).
    @discardableResult
    private func swapWebViewIfExtensionOriginChanged(for url: URL) -> Bool {
        let needed = Self.extensionOrigin(of: url)
        guard needed != boundExtensionOrigin, let engine else { return false }
        // Not into the view of a page that is leaving or only kept ready: the new one belongs in no window yet. Nor into
        // WebKit's full-screen window, which goes with the old page (#2432).
        let staysOut = webView?.superview is PassthroughView || webView?.fullscreenState != .notInFullscreen
        let superview = staysOut ? nil : webView?.superview
        let frame = webView?.frame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        tearDownWebView()
        boundExtensionOrigin = needed
        installWebView(configuration: engine.makeConfiguration(for: self, initialURL: url), url: url)
        if let newView = webView, let superview {
            newView.frame = frame
            newView.autoresizingMask = [.width, .height]
            superview.addSubview(newView)
        } else {
            AereAppController.shared.pageMayBeFree(self)
        }
        return true
    }

    /// (Ink Nudge) Called once, at the next main-frame commit (a back / forward swipe's snapshot waits for it).
    private var commitWaiters: [UUID: @MainActor () -> Void] = [:]

    /// (Ink Nudge) Calls `block` once, when the next main-frame navigation commits; the token takes it back.
    @discardableResult
    func notifyOnNextCommit(_ block: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        commitWaiters[token] = block
        return token
    }

    func cancelCommitNotice(_ token: UUID) { commitWaiters[token] = nil }

    /// (Bundle fixes 2026-12-13) An address the person typed, or their Back / Forward, while a restore hasn't committed
    /// yet replaces it: never treated as the restore (privacy decision, form resend, History). After the commit the
    /// next real load ends it anyway (`didStartProvisionalNavigation`).
    private func endPendingRestoreForUsersNavigation() {
        guard isRestoreLoadPending else { return }
        isRestoringSession = false
        restoreDidCommit = false
    }

    func goBack() {
        endPendingRestoreForUsersNavigation()
        stopRequestedAt = nil
        abandonHTTPAuth()
        cancelledHTTPAuthSpaces.removeAll()
        if state.isBackToPageUnderFailure {
            state.navigationFailure = nil
            return syncState()
        }
        guard webView?.canGoBack == true else { return }
        leaveFailure()
        webView?.goBack()
    }

    /// (Basics) A step within the same page (`#there`, `pushState`) starts no load that would take the card away.
    private func leaveFailure() {
        guard state.navigationFailure != nil else { return }
        state.navigationFailure = nil
        syncState()
    }

    /// (Basics) Straight to a page of the list the Back and Forward buttons show.
    func go(to item: WKBackForwardListItem) {
        endPendingRestoreForUsersNavigation()
        stopRequestedAt = nil
        abandonHTTPAuth()
        cancelledHTTPAuthSpaces.removeAll()
        leaveFailure()
        webView?.go(to: item)
    }

    func goForward() {
        endPendingRestoreForUsersNavigation()
        stopRequestedAt = nil
        abandonHTTPAuth()
        cancelledHTTPAuthSpaces.removeAll()
        guard webView?.canGoForward == true else { return }
        leaveFailure()
        webView?.goForward()
    }

    func reload() { reload(ignoringCache: false) }

    /// (Basics) `ignoringCache`: everything from the server again, where there is a page that could be loaded again.
    func reload(ignoringCache: Bool) {
        stopRequestedAt = nil
        abandonHTTPAuth()
        cancelledHTTPAuthSpaces.removeAll()
        guard let webView else { return wake() }
        if state.isCrashed {
            recoverFromCrash()
        } else if let failed = state.navigationFailure?.failingURL, webView.url == nil || state.navigationFailure != nil {
            load(failed)
        } else if let url = webView.url, PracticePage.isPractice(url, profileID: profile.id) {
            load(url)
        } else if webView.url == nil, !webView.isLoading, let current = webView.backForwardList.currentItem,
                  state.url == nil || state.url == current.url {
            // A woken tab was stopped before its page arrived. It keeps its Back and Forward. (Another address typed meanwhile is loaded below.)
            webView.go(to: current)
        } else if webView.url == nil, !webView.isLoading, let url = state.url ?? userInitiatedURL {
            // The tab's first page was stopped before it arrived: WebKit has nothing to reload.
            load(url)
        } else if ignoringCache {
            webView.reloadFromOrigin()
        } else {
            webView.reload()
        }
    }

    /// (M10) A `stopLoading()` that arrives while WebKit is still waiting for this delegate's navigation policy
    /// decision is lost: the decision then allows the load, which hangs with `isLoading` stuck at true and no
    /// provisional navigation (⌘. right after a load began did nothing, and later stops did nothing either). The
    /// stop is remembered and the pending navigation is cancelled when its policy is asked for
    /// (`docs/bugs-and-lessons.md` #96). Any new navigation from the user, or the load ending, forgets it.
    private var stopRequestedAt: Date?

    /// When a main-frame load was allowed that hasn't started yet. WebKit still asks its network process, or starts a web
    /// process, and a `stopLoading()` in that moment is lost for good: no start, no failure, `isLoading` stays true. So the
    /// stop waits for the start (`docs/bugs-and-lessons.md` #2381).
    private var allowedLoadWaitsSince: Date?

    /// A load ended. It may be the page before, whose end is reported while the stopped load is still on its way.
    private func forgetStopIfNothingLoads() {
        guard webView?.isLoading != true else { return }
        stopRequestedAt = nil
        allowedLoadWaitsSince = nil
    }

    func stopLoading() {
        abandonHTTPAuth()
        guard let webView else { return }
        stopRequestedAt = webView.isLoading ? Date() : nil
        privacyNavigation.userStopped()   // (Privacy QA #1163) ⌘. ends an HTTPS-First attempt: no fallback load afterwards
        if let requested = stopRequestedAt, let allowed = allowedLoadWaitsSince, requested.timeIntervalSince(allowed) < 5 {
            // `didStartProvisionalNavigation` stops it. Not every allowed load starts ("Stay" on "Leave this page?", a page that
            // takes the navigation over), and then the stop is meant for what is still loading.
            Task { [weak self, weak webView] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let webView, self.webView === webView, self.stopRequestedAt == requested else { return }
                self.allowedLoadWaitsSince = nil
                webView.stopLoading()
            }
            return
        }
        webView.stopLoading()
    }

    func recoverFromCrash() {
        state.isCrashed = false
        state.navigationFailure = nil
        guard let webView else { return wake() }
        if let url = webView.url ?? state.url, PracticePage.isPractice(url, profileID: profile.id) {
            load(url)
        } else if webView.url != nil {
            webView.reload()
        } else if let url = userInitiatedURL {
            load(url)
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        // (Pages 2026-12-13) A close request waiting on the page: the tab went, so it may go (a window-close or quit
        // waiting on it moves on). Before the prompt is cancelled, so that doesn't count as Stay.
        let closeRequest = pendingCloseRequest
        pendingCloseRequest = nil
        closeRequest?.drop()
        cancelPendingPrompt()
        // A sign-in sheet's challenge is cancelled.
        abandonHTTPAuth()
        pendingHTTPLoginSave = nil
        // (M12c) An unanswered "Save password?" goes with the tab (nothing saved).
        state.passwordOffer?.respond(.dismissed)
        state.passwordOffer = nil
        dismissPasswordSuggestions()
        // (M12f) Likewise an unanswered "Save this address?".
        state.addressOffer?.respond(.dismissed)
        state.addressOffer = nil
        dismissAddressSuggestions()
        // (M12e) Its notifications leave Notification Center with it.
        engine?.notifications?.tabDidClose(self)
        // (M15b) Extensions hear tabs.onRemoved.
        Self.extensionEvents?.tabWillClose(self)
        tearDownWebView(closingPage: true)
        SleepPictures.shared.drop(id)
        savedInteractionState = nil
        host = nil
        // (M18b) The agent monitor drops this tab's thumbnail picture.
        AgentMarkingHooks.tabDidClose?(id)
        let watchers = closeWatchers
        closeWatchers.removeAll()
        for watcher in watchers.values { watcher() }
    }

    /// (M18 review round, #1646) Calls `body` once when the tab closes; nil (and `body` never called) when it already
    /// has. Pass the token to `unwatchClose` when the wait ends first.
    @discardableResult
    func watchClose(_ body: @escaping @MainActor () -> Void) -> UUID? {
        guard !isClosed else { return nil }
        let token = UUID()
        closeWatchers[token] = body
        return token
    }

    func unwatchClose(_ token: UUID?) {
        if let token { closeWatchers[token] = nil }
    }

    /// Tests: close callbacks still registered (a wait that ended must leave none).
    var closeWatcherCount: Int { closeWatchers.count }

    // MARK: Page script (AerePageScript)

    /// `frameOrigin` is the sending frame's security origin as WebKit reports it (`PasswordPolicy.origin`), never
    /// a value the page supplied.
    func didReceivePageMessage(_ body: [String: Any], isMainFrame: Bool, frameOrigin: String? = nil) {
        guard !isClosed, isMainFrame else { return }
        switch body["kind"] as? String {
        case "loginSubmitted":
            // (M12c) Untrusted page values: a password of bounded length (never cut), a cleaned user name.
            guard let origin = frameOrigin, let password = body["password"] as? String, !password.isEmpty,
                  password.count <= PasswordPolicy.maxPasswordLength,
                  let username = PasswordPolicy.cleanUsername(body["username"] as? String ?? "") else { return }
            engine?.passwords?.tab(self, didSubmitLogin: username, password: password, origin: origin)
        case "loginFieldFocused":
            guard let origin = frameOrigin, let sequence = body["seq"] as? Int, let rect = Self.rect(body["rect"]) else { return }
            loginFocusSequence = sequence
            engine?.passwords?.tab(self, didFocusLoginFieldAt: rect, origin: origin, sequence: sequence,
                                   isNewPassword: body["field"] as? String == "newPassword")
        case "loginFieldMoved":
            guard let sequence = body["seq"] as? Int, let rect = Self.rect(body["rect"]),
                  var suggestions = state.passwordSuggestions, suggestions.focusSequence == sequence else { return }
            suggestions.fieldRect = rect
            state.passwordSuggestions = suggestions
        case "loginFieldBlur", "loginFieldKey":
            guard let sequence = body["seq"] as? Int, loginFocusSequence == sequence else { return }
            loginFocusSequence = nil
            dismissPasswordSuggestions()
        case "addressFieldFocused":
            // (M12f) The field kind is checked against the known kinds; the rect is bounded.
            guard let origin = frameOrigin, let sequence = body["seq"] as? Int, let rect = Self.rect(body["rect"]),
                  let kind = (body["field"] as? String).flatMap(AddressFieldKind.init(rawValue:)),
                  let document = body["doc"] as? String, !document.isEmpty, document.count <= 64 else { return }
            addressFocusSequence = sequence
            engine?.addresses?.tab(self, didFocusAddressField: kind, at: rect, origin: origin, sequence: sequence,
                                   document: document)
        case "addressFieldMoved":
            guard let sequence = body["seq"] as? Int, let rect = Self.rect(body["rect"]),
                  var suggestions = state.addressSuggestions, suggestions.focusSequence == sequence else { return }
            suggestions.fieldRect = rect
            state.addressSuggestions = suggestions
        case "addressFieldBlur", "addressFieldKey":
            guard let sequence = body["seq"] as? Int, addressFocusSequence == sequence else { return }
            addressFocusSequence = nil
            dismissAddressSuggestions()
        case "addressSubmitted":
            // (M12f) Untrusted page values: known kinds only, at most `maxSubmittedFields`, each cleaned and bounded
            // (a too-long value is dropped, never cut).
            guard let origin = frameOrigin else { return }
            var fields: [AddressFieldKind: String] = [:]
            if let raw = body["fields"] as? [String: Any] {
                for (key, value) in raw.prefix(AddressPolicy.maxSubmittedFields) {
                    guard let kind = AddressFieldKind(rawValue: key), let text = value as? String,
                          let cleaned = kind == .street ? AddressPolicy.cleanStreet(text) : AddressPolicy.cleanLine(text),
                          !cleaned.isEmpty else { continue }
                    fields[kind] = cleaned
                }
            }
            engine?.addresses?.tab(self, didSubmitAddress: fields, optOut: body["optOut"] as? Bool == true, origin: origin)
        case "translateMore":
            // (M12d) Text the page added while translated (untrusted: the manager bounds and validates it).
            guard let session = body["session"] as? Int else { return }
            engine?.translation?.tab(self, didAddText: body["items"], session: session)
        case "translateLimit":
            guard let session = body["session"] as? Int else { return }
            engine?.translation?.tabReachedDynamicLimit(self, session: session)
        case "contextLink":
            contextLinkURL = (body["href"] as? String).flatMap(URL.init(string:))
            contextImageURL = (body["image"] as? String).flatMap(URL.init(string:))
        case "icons":
            // (M9) Untrusted page text: bounded count and lengths; FaviconStore only fetches http(s).
            guard let pageURL = webView?.url ?? state.url, let raw = body["icons"] as? [[String: Any]] else { return }
            // (Learn Aere) A practice page asks the network for nothing, its icon included (`PracticePage.icon`).
            guard !PracticePage.isPractice(pageURL, profileID: profile.id) else { return }
            let icons = raw.prefix(16).compactMap { entry -> DeclaredIcon? in
                guard let href = entry["href"] as? String, !href.isEmpty, href.utf8.count <= 2048 else { return nil }
                func text(_ key: String) -> String { String((entry[key] as? String ?? "").prefix(64)) }
                return DeclaredIcon(href: href, rel: text("rel"), sizes: text("sizes"), type: text("type"))
            }
            engine?.favicons.pageReportedIcons(Array(icons), pageURL: pageURL, profile: profile)
        case "media":
            guard body["present"] as? Bool == true else {
                setMedia(nil)
                return
            }
            func text(_ key: String) -> String { PageText.singleLine(String((body[key] as? String ?? "").prefix(400)), limit: 200) }
            func seconds(_ key: String) -> Double? {
                guard let value = body[key] as? Double, value.isFinite, value >= 0, value < 1e7 else { return nil }
                return value
            }
            // (M13a) Without WebKit's page mute, a muted tab mutes media the page (re)starts unmuted.
            if state.isAudioMuted, body["muted"] as? Bool == false, let webView, !PageAudio.canMutePage(webView) {
                applyAudioMute()
            }
            setMedia(MediaState(isPlaying: body["playing"] as? Bool ?? false, isMuted: body["muted"] as? Bool ?? false,
                                isInPictureInPicture: body["pip"] as? Bool ?? false,
                                hasVideo: body["video"] as? Bool ?? false,
                                allowsPictureInPicture: body["pipAllowed"] as? Bool ?? false,
                                sessionTitle: text("sessionTitle"), sessionArtist: text("sessionArtist"),
                                sessionAlbum: text("sessionAlbum"),
                                supportsSessionActions: body["sessionActions"] as? Bool ?? false,
                                currentTime: seconds("currentTime"), duration: seconds("duration"),
                                canAutoPictureInPicture: body["autoPiP"] as? Bool ?? false,
                                isLive: body["live"] as? Bool ?? false,
                                canSeek: body["canSeek"] as? Bool ?? false,
                                playbackRate: (body["rate"] as? Double).map { $0.isFinite ? min(16, max(0, $0)) : 1 } ?? 1,
                                offersTrackChange: body["sessionTracks"] as? Bool ?? false,
                                reportedAt: ProcessInfo.processInfo.systemUptime))
        default:
            break
        }
    }

    // MARK: Passwords (M12c)

    /// The page script's number for the login field that has focus (nil after a blur or a new page).
    private(set) var loginFocusSequence: Int?

    /// A field box `[x, y, width, height]` in CSS pixels, if it is a sane one.
    private static func rect(_ value: Any?) -> CGRect? {
        guard let numbers = value as? [NSNumber], numbers.count == 4 else { return nil }
        let v = numbers.map(\.doubleValue)
        guard v.allSatisfy({ $0.isFinite && abs($0) < 1e6 }), v[2] >= 0, v[3] >= 0 else { return nil }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }

    func dismissPasswordSuggestions() {
        if state.passwordSuggestions != nil { state.passwordSuggestions = nil }
    }

    // MARK: Addresses (M12f)

    /// The page script's number for the address field that has focus (nil after a blur or a new page).
    private(set) var addressFocusSequence: Int?

    func dismissAddressSuggestions() {
        if state.addressSuggestions != nil { state.addressSuggestions = nil }
    }

    /// An address suggestion of `suggestions` (the card the user chose from) was chosen (click or Return): fill it.
    /// (M12f QA, #174) Only while the tab still shows suggestions for that same field of that same document: a
    /// card left over from a page that went (or a field that lost focus) never fills the page that came next.
    func chooseAddressSuggestion(_ address: SavedAddress, from suggestions: AddressSuggestions) {
        guard !isClosed else { return }
        guard let manager = engine?.addresses, let current = state.addressSuggestions, current.isSameFocus(as: suggestions),
              current.addresses.contains(where: { $0.id == address.id }) else {
            dismissAddressSuggestions()
            return
        }
        manager.fill(address, for: suggestions, in: self)
    }

    /// A suggestion was chosen (click or Return): fill it.
    func choosePasswordSuggestion(_ login: SavedLogin) {
        guard !isClosed else { return }
        if let passwords = engine?.passwords {
            if login.isStrongPasswordRow { passwords.fillStrongPassword(in: self) } else { passwords.fill(login, in: self) }
        } else {
            dismissPasswordSuggestions()
        }
    }

    /// The web view lost keyboard focus or left its window: the suggestion card goes.
    func webViewDidLoseFocus() {
        dismissPasswordSuggestions()
        dismissAddressSuggestions()
    }

    private func setMedia(_ media: MediaState?) {
        guard state.media != media else { return }
        state.media = media
        host?.tabMediaDidChange(self)
        engine?.onMediaChange?(self)
    }

    /// (M6) A PNG of the visible page, `width` points wide (Easel web clips); nil if there's no page.
    func snapshot(width: CGFloat, completion: @escaping @MainActor (Data?) -> Void) {
        guard let webView else { return completion(nil) }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Double(width))
        webView.takeSnapshot(with: configuration) { image, _ in
            MainActor.assumeIsolated {
                let data = image.flatMap { image -> Data? in
                    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
                    return bitmap.representation(using: .png, properties: [:])
                }
                completion(data)
            }
        }
    }

    /// Runs `body` (an async function body) in Aere's script world, where `window.__aereMedia` lives. (M12c)
    /// `arguments` are passed as JavaScript values (never spliced into the source).
    func callInAereWorld(_ body: String, arguments: [String: Any] = [:], completion: (@MainActor (Any?) -> Void)? = nil) {
        guard let webView else {
            completion?(nil)
            return
        }
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: AerePageScript.world) { result in
            MainActor.assumeIsolated { completion?(try? result.get()) }
        }
    }

    /// (M12d) `callInAereWorld`, awaited.
    func evaluateInAereWorld(_ body: String, arguments: [String: Any] = [:]) async -> Any? {
        await withCheckedContinuation { continuation in
            callInAereWorld(body, arguments: arguments) { value in continuation.resume(returning: value) }
        }
    }

    /// Leaves Picture in Picture (and element full screen) for this page.
    func closeMediaPresentations() {
        webView?.closeAllMediaPresentations { }
    }

    /// (#2432) Ends the page's full screen as Esc does: WebKit then gives the page back in its own time.
    func leaveElementFullscreen() {
        callInAereWorld("document.webkitExitFullscreen();")
    }

    /// (2026-12-09) The shell's own page items (Add Page to Easel, Boost This Site…), set by `AereAppController` so the
    /// engine knows no window type.
    static var pageMenuDecorator: ((WebKitTab, NSMenu) -> Void)?

    /// Adds "Open Link in Peek" right after WebKit's "Open Link in New Window" (only over a web link), plus any
    /// context-menu items from active web extensions.
    func decorateContextMenu(_ menu: NSMenu) {
        decorateWebKitItems(of: menu)
        defer {
            Self.pageMenuDecorator?(self, menu)
            appendExtensionMenuItems(to: menu)
        }
        guard let url = contextLinkURL, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              menu.item(withIdentifier: "aere.menu.openLinkInPeek") == nil else { return }
        let item = ClosureMenuItem(title: "Open Link in a Fold", identifier: "aere.menu.openLinkInPeek") { [weak self] in
            self?.requestPeekFromMenu(url)
        }
        let anchor = menu.items.firstIndex { $0.identifier?.rawValue == AereWebView.openLinkInNewWindowIdentifier }
        menu.insertItem(item, at: anchor.map { $0 + 1 } ?? 0)
        // (M16d) "Preview Link" right after it (its card says why when AI can't run).
        if profile.guest == nil, menu.item(withIdentifier: "aere.menu.previewLink") == nil {
            let preview = ClosureMenuItem(title: "Preview Link", identifier: "aere.menu.previewLink") { [weak self] in
                self?.requestLinkPreview(url)
            }
            menu.insertItem(preview, at: menu.index(of: item) + 1)
        }
    }

    private func appendExtensionMenuItems(to menu: NSMenu) {
        guard let items = engine?.contentConfigurator?.extensionMenuItems(for: self), !items.isEmpty else { return }
        menu.addItem(.separator())
        for item in items { menu.addItem(item) }
    }

    func requestLinkPreview(_ url: URL) {
        guard !isClosed else { return }
        host?.tab(self, didRequestLinkPreview: url)
    }

    // MARK: Link hover (M16d)

    /// What WebKit's private hover callback reports (`_webView:mouseDidMoveOverElement:withFlags:userInfo:`), and what the
    /// view's modifier-key changes report: the link under the pointer (nil: none) and the modifiers. The page can't
    /// cause either: both come from native events.
    func handleLinkHover(url: URL?, flags: NSEvent.ModifierFlags) {
        guard !isClosed else { return }
        pointer(on: url)
        // (Your Machines, step 4b) Nothing is fetched for a link of another Mac's agent.
        guard profile.guest == nil else { return }
        hoveredLinkURL = url
        host?.tab(self, didHoverLink: url, modifiers: flags)
    }

    /// ⇧ (or another modifier) went down or up while this page had the keyboard.
    func webViewModifiersChanged(_ flags: NSEvent.ModifierFlags) {
        guard !isClosed, let url = hoveredLinkURL else { return }
        host?.tab(self, didHoverLink: url, modifiers: flags)
    }

    /// (Your Machines) The menu has the link as the page wrote it: on a page of another Mac "localhost" is that Mac, not this one.
    private func requestPeekFromMenu(_ url: URL) {
        guard case .move(let machine, let port, _) = RemotePages.shared.follow(url, from: webView?.url, after: .init(), isRedirect: false) else {
            return requestPeek(url)
        }
        if let session = state.agentControl?.sessionID, !RemoteGuests.shared.mayOpen(port, for: session) { return }
        Task { @MainActor [weak self] in
            guard let here = await RemotePages.shared.moved(url, to: port, of: machine) else { return }
            self?.requestPeek(here)
        }
    }

    func requestPeek(_ url: URL) {
        guard !isClosed else { return }
        // (Your Machines, step 4b) A Peek has the person's sign-ins and no permission gate: a page of another Mac's agent gets a
        // tab of the same session.
        if profile.guest != nil, let engine, let host { return openInNewTab(url, isBehind: false, engine: engine, host: host) }
        host?.tab(self, didRequestPeek: url)
    }

    /// Shift alone on a link click means Peek (⇧⌘ still opens a foreground tab).
    private static func isPeekClick(_ action: WKNavigationAction) -> Bool {
        action.navigationType == .linkActivated
            && action.modifierFlags.intersection([.shift, .command, .option, .control]) == .shift
            && action.buttonNumber != 4
    }

    // MARK: Site permissions (M5)

    static func originString(_ origin: WKSecurityOrigin) -> String {
        let scheme = origin.protocol.lowercased()
        let host = origin.host.contains(":") ? "[\(origin.host)]" : origin.host
        return origin.port > 0 ? "\(scheme)://\(host):\(origin.port)" : "\(scheme)://\(host)"
    }

    /// The one path every camera / microphone / location request takes: a remembered deny refuses at once, a
    /// remembered allow for everything asked grants at once, otherwise the tab shows its permission card and
    /// the answer is remembered for the origin.
    func handlePermissionRequest(_ permissions: [SitePermission], origin: String, displayHost: String,
                                 decisionHandler answer: @escaping @MainActor (Bool) -> Void) {
        let decisionHandler: @MainActor (Bool) -> Void = { [weak self] granted in
            if granted { for permission in permissions { self?.grantedOrigins[permission, default: []].insert(origin) } }
            answer(granted)
        }
        let remembered = permissions.map { host?.tab(self, rememberedDecisionFor: $0, origin: origin) }
        if remembered.contains(where: { $0 == false }) { return decisionHandler(false) }
        if !permissions.isEmpty, remembered.allSatisfy({ $0 == true }) { return decisionHandler(true) }
        let what = permissions.map { $0.label.lowercased() }.joined(separator: " and ")
        let name = displayHost.isEmpty ? "This page" : displayHost
        var prompt: TabPrompt!
        prompt = TabPrompt(kind: .permission, title: "Allow \(what)?",
                           message: "“\(name)” wants to use your \(what). Aere remembers your answer for this site.") {
            [weak self] ok, _ in
            guard let self else { return decisionHandler(false) }
            self.finishPrompt(prompt)
            if prompt.wasAnswered {
                for permission in permissions { self.host?.tab(self, remember: ok, for: permission, origin: origin) }
            }
            decisionHandler(ok)
        }
        present(prompt)
    }

    /// (Managing things) The camera or the microphone was taken back for `origin` (the page's, or a frame's in it): WebKit
    /// ends the page's recording and forgets that it was allowed, so the page has to ask again. No reload needed.
    /// WebKit has one camera and one microphone state for the whole tab: when a frame's origin is taken back, the page and the
    /// other frames stop too (and may ask again).
    func withdraw(_ permission: SitePermission, origin: String) {
        guard let webView, grantedOrigins[permission]?.contains(origin) == true || Workspace.origin(of: webView.url) == origin else { return }
        switch permission {
        case .camera: webView.setCameraCaptureState(.none)
        case .microphone: webView.setMicrophoneCaptureState(.none)
        default: return
        }
        grantedOrigins[permission]?.remove(origin)
    }

    // MARK: Website notifications (M12e)

    var notificationManager: NotificationManager? { engine?.notifications }

    /// A real mouse or key press reached this tab's web view in the last `seconds`.
    func hasRecentUserActivation(within seconds: TimeInterval) -> Bool {
        guard let last = (webView as? AereWebView)?.lastUserInputAt else { return false }
        return ProcessInfo.processInfo.systemUptime - last <= seconds
    }

    /// "<host> wants to send notifications" with Allow / Don't Allow, in this tab. `completion(allowed, answered)`:
    /// `answered` is false when the prompt went without an answer (navigation, tab closed, another dialog).
    func presentNotificationPrompt(displayHost: String, completion: @escaping @MainActor (Bool, Bool) -> Void) {
        let name = displayHost.isEmpty ? "This page" : displayHost
        var prompt: TabPrompt!
        prompt = TabPrompt(kind: .notificationPermission, title: "\(name) wants to send notifications",
                           message: "They appear in Notification Center, even while this tab is in the background. "
                               + "Aere remembers your answer for this site; change it in Site Settings.") { [weak self] ok, _ in
            self?.finishPrompt(prompt)
            completion(ok, prompt.wasAnswered)
        }
        present(prompt)
    }

    /// Re-bakes the shim for the document about to load from `url` when its permission differs from the baked one
    /// (the user scripts change before the response is allowed, so the new document starts with them).
    private func prepareNotificationShim(for url: URL?) {
        guard let manager = engine?.notifications, let webView, !profile.isIncognito else { return }
        let bake = manager.bake(for: self, url: url)
        guard bake != notificationBake else { return }
        let controller = webView.configuration.userContentController
        // (M12e QA, #161) A popup shares its opener's controller, so the bake is the controller's: every tab on it
        // now has this one (else the other tab would think its own bake is still installed).
        for tab in engine?.openTabs ?? [] where tab.webView?.configuration.userContentController === controller {
            tab.notificationBake = bake
        }
        notificationBake = bake
        engine?.rebuildUserScripts(of: self, controller: controller)
    }

    // MARK: Find in page (M5)

    /// Counts matches of `text` in the page's visible text (WKFindResult only says whether there is one). Nil for a PDF, whose
    /// text only WebKit has.
    func countMatches(of text: String, caseSensitive: Bool, completion: @escaping @MainActor (Int?) -> Void) {
        guard !text.isEmpty else { return completion(0) }
        guard !isShowingPDF else { return completion(nil) }
        callInAereWorld("""
            const haystack = caseSensitive ? (document.body ? document.body.innerText : '')
                                           : (document.body ? document.body.innerText : '').toLocaleLowerCase();
            const needle = caseSensitive ? text : text.toLocaleLowerCase();
            let count = 0, index = haystack.indexOf(needle);
            while (index !== -1) { count += 1; index = haystack.indexOf(needle, index + needle.length); }
            return count;
            """, arguments: ["text": text, "caseSensitive": caseSensitive]) { value in completion((value as? Int) ?? 0) }
    }

    /// Selects and scrolls to the next (or previous) match; wraps around.
    func find(_ text: String, backwards: Bool, caseSensitive: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        guard let webView, !text.isEmpty else { return completion(false) }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = caseSensitive
        configuration.wraps = true
        webView.find(text, configuration: configuration) { result in
            MainActor.assumeIsolated { completion(result.matchFound) }
        }
    }

    func clearFindSelection() {
        // In Aere's world: the page world's `getSelection` can be replaced by the page (and would see the call).
        callInAereWorld("window.getSelection().removeAllRanges();")
    }

    // MARK: Reader (M5)

    /// The page looks like an article: an <article> / main with real prose, or several long paragraphs.
    private func detectReaderAvailability() {
        guard webView != nil else { return }
        callInAereWorld(ReaderExtraction.availabilityScript) { [weak self] value in
            guard let self, !self.isClosed else { return }
            self.assign(\.isReaderAvailable, (value as? Bool) ?? false)
        }
    }

    /// (M14) The page's `<link rel="alternate" type="application/rss+xml | atom+xml">`, read in the "aere" world (never
    /// the page's own): the first address that is a valid http(s) link. Powers "Make Live Folder from This Page".
    private func detectFeed() {
        guard webView != nil, !profile.isIncognito else { return }
        callInAereWorld(Self.feedDiscoveryScript) { [weak self] value in
            guard let self, !self.isClosed else { return }
            let candidates = (value as? [String]) ?? []
            let base = self.state.url
            self.assign(\.discoveredFeedURL, candidates.lazy.compactMap { LiveFeedText.link($0, relativeTo: base) }.first)
        }
    }

    static let feedDiscoveryScript = """
    const found = [];
    for (const link of document.querySelectorAll('link[rel~="alternate" i]')) {
      const type = (link.getAttribute('type') || '').toLowerCase().split(';')[0].trim();
      const href = link.getAttribute('href');
      if (href && (type === 'application/rss+xml' || type === 'application/atom+xml')) {
        try { found.push(new URL(href, document.baseURI).href); } catch (e) {}
        if (found.length >= 5) break;
      }
    }
    return found;
    """

    func extractReaderContent(completion: @escaping @MainActor (ReaderContent?) -> Void) {
        callInAereWorld(ReaderExtraction.extractionScript) { value in
            completion((value as? [String: Any]).flatMap(ReaderContent.init(json:)))
        }
    }

    // MARK: Web Inspector (M5)

    /// Opens Web Inspector for this page. There is no public API to open it (only `isInspectable`, which
    /// lets Safari's Develop menu attach), so this uses WebKit's `_inspector` object when it exists, checked
    /// with `responds(to:)` at every step. Under tests the request is only recorded.
    @discardableResult
    func showWebInspector() -> Bool {
        guard let webView, !isClosed else { return false }
        if engine?.isTesting == true {
            engine?.inspectorRequests.append(id)
            return true
        }
        let inspectorSelector = NSSelectorFromString("_inspector")
        guard webView.responds(to: inspectorSelector),
              let inspector = webView.perform(inspectorSelector)?.takeUnretainedValue() as? NSObject else { return false }
        let show = NSSelectorFromString("show")
        guard inspector.responds(to: show) else { return false }
        inspector.perform(show)
        return true
    }

    // MARK: State

    private func startObserving() {
        guard let webView else { return }
        let sync: (WKWebView, Any) -> Void = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.syncState() }
        }
        observations = [
            webView.observe(\.url, options: [.new]) { sync($0, $1) },
            webView.observe(\.title, options: [.new]) { sync($0, $1) },
            webView.observe(\.isLoading, options: [.new]) { sync($0, $1) },
            webView.observe(\.estimatedProgress, options: [.new]) { sync($0, $1) },
            webView.observe(\.canGoBack, options: [.new]) { sync($0, $1) },
            webView.observe(\.canGoForward, options: [.new]) { sync($0, $1) },
            webView.observe(\.hasOnlySecureContent, options: [.new]) { sync($0, $1) },
            // (2026-12-11, fullscreen fix) A page going into / out of element fullscreen (a video's full-screen
            // button) moves its web view into WebKit's own full-screen window on another macOS Space; the browser
            // window re-reads whether it is "away from the screen" (BrowserWindowController+ScreenPresence.swift).
            webView.observe(\.fullscreenState, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    NotificationCenter.default.post(name: Self.elementFullscreenDidChange, object: self)
                    // (#2432) The card may have shown another tab meanwhile, so WebKit had no place to put the page back.
                    AereAppController.shared.pageMayBeFree(self)
                }
            },
        ]
        syncState()
    }

    /// Posted (object: the tab) when the page enters or leaves element fullscreen.
    static let elementFullscreenDidChange = Notification.Name("AereWebKitTabElementFullscreenDidChange")

    /// (Tests) Forces a tab's element-fullscreen state; tests never put a real full-screen window on the owner's
    /// desktop (it takes a whole macOS Space).
    static var elementFullscreenOverride: [UUID: Bool] = [:]

    /// Whether the page is in (or entering / leaving) element fullscreen: its web view is then in WebKit's own
    /// full-screen window, not in this tab's pane.
    var isInElementFullscreen: Bool {
        if let forced = Self.elementFullscreenOverride[id] { return forced }
        guard !isClosed, let webView else { return false }
        return webView.fullscreenState != .notInFullscreen
    }

    /// The page uses the camera or the microphone.
    var isRecording: Bool {
        guard !isClosed, let webView else { return false }
        return webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none
    }

    /// The address changed and the host hasn't heard of it.
    private var hasUnreportedMove = false
    /// (2026-12-23) The page whose own title `state.title` is; nil while it is a restored one.
    private var titledURL: URL?

    private func syncState() {
        guard !isClosed, let webView else { return }
        let oldTitle = state.title
        // Keep the known title (restored session, reload) until the page reports its own; a different URL
        // with no title yet shows none.
        let sameDocument = webView.url == nil || webView.url == state.url
        // Page titles are untrusted: one line, no bidi overrides, bounded length (PageText).
        let pageTitle = webView.title.map { PageText.singleLine($0) }
        // (2026-12-23) `url` is the next page's address before that page is there, so a page without a title (a CSV or JSON
        // address) looked like the same document and kept the last page's. Once it has loaded it has none.
        let isTitled = pageTitle?.isEmpty == false
        // (2026-12-24) While the next page commits, the list is already at it and `title` still the last page's ("can go back"
        // turns on in between, for the second page of a tab): the title a loading tab had before says nothing about the page.
        if isTitled, titledURL == nil || !webView.isLoading || pageTitle != state.title {
            titledURL = webView.backForwardList.currentItem?.url ?? webView.url
        }
        let lastsOn = webView.isLoading || titledURL == nil || webView.url == nil || titledURL == webView.url
        let title = isTitled ? pageTitle ?? "" : sameDocument && lastsOn ? state.title : ""
        let newURL = webView.url ?? state.url
        // (M15b) What extensions hear through tabs.onUpdated.
        var changed: WKWebExtension.TabChangedProperties = []
        if newURL != state.url {
            changed.insert(.URL)
            hasUnreportedMove = true
        }
        if title != state.title { changed.insert(.title) }
        if webView.isLoading != state.isLoading { changed.insert(.loading) }
        if Workspace.origin(of: newURL) != Workspace.origin(of: state.url) {
            // (M9) Another site: its own icon if known, else the badge until the page reports one.
            setFavicon(engine?.favicons.image(for: newURL, profile: profile))
        }
        assign(\.url, newURL)
        assign(\.title, title)
        let file = isTitled ? nil : webView.backForwardList.currentItem?.url
        let fileName = file.flatMap { isShowingPDF || $0.isFileURL ? PageText.singleLine($0.lastPathComponent) : nil } ?? ""
        assign(\.fileName, ["", "/"].contains(fileName) ? nil : fileName)
        assign(\.isLoading, webView.isLoading)
        assign(\.estimatedProgress, webView.estimatedProgress)
        assign(\.canGoBack, webView.canGoBack)
        assign(\.canGoForward, webView.canGoForward)
        assign(\.hasOnlySecureContent, webView.hasOnlySecureContent)
        assign(\.currentItemInitialURL, webView.backForwardList.currentItem?.initialURL)
        let shownAddress = state.currentItemURL
        assign(\.currentItemURL, webView.backForwardList.currentItem?.url)
        if state.agentControl != nil, state.currentItemURL != shownAddress { AgentNavigationHooks.addressDidChange?(self) }
        // (EN-3) WebKit's `url` is already a pending navigation's address while the old page is still on screen. Unless
        // the user asked for that address, the chrome keeps naming the page on screen until the new one commits (only
        // when the site would change: a same-site load shows its address at once, as before).
        // A typed "example.com" comes back from WebKit as "https://example.com/", so the user's address is matched by site.
        let pending = webView.url
        let onScreen = state.currentItemURL
        let pendingSite = Workspace.origin(of: pending)
        let userAsked = pending == userInitiatedURL || (pendingSite != nil && pendingSite == Workspace.origin(of: userInitiatedURL))
        assign(\.urlIsUncommittedPageNavigation, pending != nil && pending != onScreen && !userAsked
               && (onScreen == nil || pendingSite == nil || pendingSite != Workspace.origin(of: onScreen)))
        if state.title != oldTitle, !state.isLoading, !state.title.isEmpty {
            host?.tabDidChangeTitle(self)
        }
        // Back, Forward and a typed #fragment change the address while the tab counts as loading, so this waits for the end.
        // After a real load it fires too; `tabDidFinishNavigation` follows at once and takes its place.
        if hasUnreportedMove, !state.isLoading {
            hasUnreportedMove = false
            host?.tabDidMoveWithinPage(self)
        }
        if !changed.isEmpty { Self.extensionEvents?.tab(self, didChange: changed) }
    }

    private func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<TabWebState, Value>, _ value: Value) {
        if state[keyPath: keyPath] != value { state[keyPath: keyPath] = value }
    }

    func present(_ prompt: TabPrompt) {
        state.pendingPrompt?.resolve(accepted: false)
        state.pendingPrompt = prompt
    }

    /// Answers the waiting prompt (if any) with Cancel and takes it down.
    func cancelPendingPrompt(withItsPage: Bool = false) {
        state.pendingPrompt?.resolve(accepted: false, withItsPage: withItsPage)
        state.pendingPrompt = nil
    }

    func finishPrompt(_ prompt: TabPrompt) {
        if state.pendingPrompt === prompt { state.pendingPrompt = nil }
    }

    /// True for the navigation that restored a saved session (not a new visit).
    func consumeSessionRestoreFlag() -> Bool {
        defer { isRestoringSession = false; restoreDidCommit = false }
        return isRestoringSession
    }
}

// MARK: - WKNavigationDelegate

extension WebKitTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler originalHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // (Bundle fixes 2026-12-13, review of #78) A restore whose first main-frame decision isn't "allow" (cancelled by
        // a stop, the agent gate, a Peek, a download…) never starts, commits, fails or finishes, so nothing else would end
        // it; and the person's own link or form is never the restore.
        restoreContinuesAfterCancel = false
        let restoreAware = restoreAwareDecisionHandler(navigationAction, originalHandler)
        let decisionHandler: @MainActor (WKNavigationActionPolicy) -> Void
        // The page on screen, not `webView.url`: that is already the new address while a load of Aere's own is on its way.
        if navigationAction.targetFrame?.isMainFrame == true,
           Self.loadsNewDocument(navigationAction, current: webView.backForwardList.currentItem?.url) {
            if !navigationAction.shouldPerformDownload {
                downloadStarts.decides(redirect: AgentNavigationHooks.isRedirect(navigationAction),
                                       history: [.backForward, .reload].contains(navigationAction.navigationType),
                                       pressed: PopupBlocker.isUserInitiated(navigationAction, in: webView),
                                       lastPress: (webView as? AereWebView)?.lastUserInputAt)
            }
            decisionHandler = { [weak self] policy in
                // A redirect belongs to a load that has started, and no other start follows.
                self?.allowedLoadWaitsSince = policy == .allow && !AgentNavigationHooks.isRedirect(navigationAction) ? Date() : nil
                if policy == .allow {
                    if !AgentNavigationHooks.isRedirect(navigationAction) { self?.downloadStarts.wasAllowed() }
                    self?.mainFrameNavigationAllowedAt = Date()
                    self?.lastAllowedAddress = navigationAction.request.url
                    RemotePages.shared.visits(navigationAction.request.url)
                }
                restoreAware(policy)
            }
        } else {
            if navigationAction.targetFrame?.isMainFrame == true { downloadStarts.staysOnPage() }
            decisionHandler = restoreAware
        }
        // (Sign-in Slip) An app's sign-in ends at its callback address: the slip takes it before anything else looks at
        // it (a custom scheme would otherwise be offered to another app, an https one loaded). A new window's first
        // address (no target frame yet) counts too.
        if let taker = mainFrameAddressTaker, navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url, taker(url) {
            return decisionHandler(.cancel)
        }
        // (Sign-in Slip) The first page's redirect is loaded again without the app's extra headers.
        // The first decision is the headed request itself; only its redirect is reloaded. (The action's request doesn't
        // show the copied headers; the redirect would still send them.)
        if !firstLoadHeaderNames.isEmpty, navigationAction.targetFrame?.isMainFrame == true,
           AgentNavigationHooks.isRedirect(navigationAction), let url = navigationAction.request.url {
            firstLoadHeaderNames = []
            decisionHandler(.cancel)
            downloadStarts.carriesOn()
            webView.load(URLRequest(url: url))
            return
        }
        // (Bundle fixes 2026-12-13) A page or frame load (HTTP sign-in: `noteLoadForHTTPAuth`).
        noteLoadForHTTPAuth(navigationAction.request.url, mainFrame: navigationAction.targetFrame?.isMainFrame == true,
                            redirect: AgentNavigationHooks.isRedirect(navigationAction))
        // (M18) An agent-controlled tab asks Agents/Sessions' gate first (every frame, every redirect); other tabs
        // go straight on.
        if AgentNavigationHooks.applies(to: self) {
            // (Your Machines, step 4b) On a page that comes from another Mac "localhost" is that Mac, not this one: the gate is
            // asked about the address it has here.
            let isJustStopped = stopRequestedAt.map { Date().timeIntervalSince($0) < 2 } ?? false
            if !isJustStopped, !navigationAction.shouldPerformDownload, followsToOtherMac(webView, navigationAction, decisionHandler) {
                lastGatedRedirectURL = navigationAction.request.url
                return
            }
            let request = agentRequest(for: navigationAction)
            if request.isMainFrame {
                lastGatedRedirectURL = request.url
                lastGatedMainFrameMethod = request.httpMethod
                pendingRedirectAsk = nil
            }
            AgentNavigationHooks.resolve(request, in: self) { [weak self] allowed in
                guard allowed, let self, !self.isClosed else { return decisionHandler(.cancel) }
                self.decideNavigationActionPolicy(webView, navigationAction, decisionHandler)
            }
            return
        }
        decideNavigationActionPolicy(webView, navigationAction, decisionHandler)
    }

    /// The person's own navigation (a link they clicked, a form they sent): never the restore's.
    private static func isUsersOwnNavigation(_ action: WKNavigationAction) -> Bool {
        action.navigationType == .linkActivated || action.navigationType == .formSubmitted
    }

    /// (Quick settle) Whether a main-frame navigation action loads a new document: everything except a plain GET to the
    /// same address with only the fragment changed (`#section` links). Reloads, resubmissions and back/forward always
    /// count, even to the same address.
    static func loadsNewDocument(_ action: WKNavigationAction, current: URL?) -> Bool {
        switch action.navigationType {
        case .reload, .formResubmitted, .backForward: return true
        default: break
        }
        guard (action.request.httpMethod ?? "GET").uppercased() == "GET" else { return true }
        return !isSameDocument(action.request.url, current)
    }

    /// The same address with only the fragment changed.
    nonisolated static func isSameDocument(_ target: URL?, _ current: URL?) -> Bool {
        guard let target, let current, target.fragment != nil,
              var a = URLComponents(url: target, resolvingAgainstBaseURL: false),
              var b = URLComponents(url: current, resolvingAgainstBaseURL: false) else { return false }
        a.fragment = nil
        b.fragment = nil
        return a == b
    }

    /// (Bundle fixes 2026-12-13, review of #78) Wraps the decision of a main-frame navigation while a restore is on its
    /// way: anything but `.allow` ends the restore (unless the decision carries it on itself), and the person's own link
    /// or form ends it at once.
    private func restoreAwareDecisionHandler(_ action: WKNavigationAction,
                                             _ handler: @escaping @MainActor (WKNavigationActionPolicy) -> Void)
        -> @MainActor (WKNavigationActionPolicy) -> Void {
        guard isRestoreLoadPending, action.targetFrame?.isMainFrame ?? true else { return handler }
        // (A link opening a new window, no target frame yet, leaves this tab's restore alone.)
        if Self.isUsersOwnNavigation(action), action.targetFrame != nil {
            isRestoringSession = false
            restoreDidCommit = false
            return handler
        }
        let serial = restoreSerial
        return { [weak self] policy in
            if let self {
                let continues = self.restoreContinuesAfterCancel
                self.restoreContinuesAfterCancel = false
                if policy != .allow, !continues, self.restoreSerial == serial, self.isRestoreLoadPending {
                    self.isRestoringSession = false
                    self.restoreDidCommit = false
                    self.restoresEndedByDecision += 1
                }
            }
            handler(policy)
        }
    }

    /// (M18) The gate's question for a navigation action of this (agent-controlled) tab.
    private func agentRequest(for action: WKNavigationAction) -> AgentNavigationRequest {
        let url = action.request.url
        let scheme = url?.scheme?.lowercased() ?? ""
        let kind: AgentNavigationKind
        if action.shouldPerformDownload {
            kind = .download
        } else if !scheme.isEmpty, !Self.webSchemes.contains(scheme) {
            kind = .externalScheme
        } else if AgentNavigationHooks.isRedirect(action) {
            kind = .redirect
        } else if action.navigationType == .formSubmitted || action.navigationType == .formResubmitted {
            kind = .formSubmission
        } else {
            kind = .navigation
        }
        return AgentNavigationRequest(kind: kind, url: url, pageURL: state.currentItemURL ?? webView?.url,
                                      isMainFrame: action.targetFrame?.isMainFrame ?? true,
                                      sourceFrame: action.sourceFrame, targetFrame: action.targetFrame,
                                      navigationType: action.navigationType, httpMethod: action.request.httpMethod,
                                      userInitiated: AgentNavigationHooks.isUserInitiated(action))
    }

    /// (M18) The gate's question for a new window / tab this (agent-controlled) tab opens; false = don't open it.
    private func agentAllowsPopup(_ action: WKNavigationAction) -> Bool {
        guard AgentNavigationHooks.applies(to: self) else { return true }
        var request = agentRequest(for: action)
        request.kind = .popup
        // (Your Machines) "localhost" on a page of another Mac: asked about by the address it has here.
        if let here = request.url.flatMap({ RemotePages.shared.address(of: $0, on: webView?.url) }) { request.url = here }
        return AgentNavigationHooks.resolveNow(request, in: self)
    }

    /// (M18) A tab opened from an agent-controlled tab belongs to the same session.
    private func inheritAgentControl(to child: WebKitTab) {
        guard let control = state.agentControl else { return }
        child.state.agentControl = control
        AgentNavigationHooks.tabDidOpenChild?(self, child)
    }

    /// ⌘-click: a tab beside this one.
    func openInNewTab(_ url: URL, isBehind: Bool, engine: WebKitTabEngine, host: TabHost) {
        // (M15b) Air Traffic Control may send a link to another site elsewhere.
        if !isAgentControlled, host.tab(self, routesNewTabLinkTo: url) { return }
        let newTab = engine.makeTab(url: url, profile: profile, spaceID: spaceID)
        if let child = newTab as? WebKitTab {
            child.openerID = id
            child.downloadStarts.openedByPress()
            inheritAgentControl(to: child)
        }
        host.tab(self, didOpen: newTab, inBackground: isBehind)
    }

    /// (Your Machines, step 4) A page that comes from another Mac leads to a server there by that Mac's own "localhost": a
    /// link, a redirect, or the first address of a window it opened. True: handled here.
    private func followsToOtherMac(_ webView: WKWebView, _ action: WKNavigationAction,
                                   _ decisionHandler: @MainActor (WKNavigationActionPolicy) -> Void) -> Bool {
        guard action.targetFrame?.isMainFrame == true else { return false }
        let opener = openedByPage
        openedByPage = nil
        let isRedirect = AgentNavigationHooks.isRedirect(action)
        guard (action.request.httpMethod ?? "GET").uppercased() == "GET", action.navigationType == .linkActivated || isRedirect || opener != nil,
              let target = action.request.url else { return false }
        // (#2366) At a redirect `webView.url` is the redirect's own address already.
        let current = opener ?? (isRedirect ? lastAllowedAddress : nil) ?? webView.url
        switch RemotePages.shared.follow(target, from: current, after: otherMacHops, isRedirect: isRedirect) {
        case .asItIs: return false
        case .stuck(let page):
            decisionHandler(.cancel)
            otherMacHops = .init()
            if let current { webView.loadSimulatedRequest(URLRequest(url: current), responseHTML: page) }
        case .move(let machine, let port, let hops):
            decisionHandler(.cancel)
            otherMacHops = hops
            let flags = action.modifierFlags, isClick = action.navigationType == .linkActivated && opener == nil
            let isPeek = isClick && Self.isPeekClick(action), isNewTab = isClick && (flags.contains(.command) || action.buttonNumber == 4)
            if isPeek || isNewTab, !agentAllowsPopup(action) { return true }
            if let session = state.agentControl?.sessionID, !RemoteGuests.shared.mayOpen(port, for: session) {
                AgentSafety.shared?.noteMainFrameDenial(self, reason: "this chat shows pages of too many servers there already")
                return true
            }
            isFollowingToOtherMac = true
            Task { @MainActor [weak self, weak webView] in
                let url = await RemotePages.shared.moved(target, to: port, of: machine)
                defer { self?.isFollowingToOtherMac = false }
                guard let url, let self, !self.isClosed else { return }
                if isPeek, self.host != nil { return self.requestPeek(url) }
                if isNewTab, let engine = self.engine, let host = self.host {
                    return self.openInNewTab(url, isBehind: !flags.contains(.shift), engine: engine, host: host)
                }
                self.downloadStarts.carriesOn()
                webView?.load(URLRequest(url: url))
            }
        }
        return true
    }

    private func decideNavigationActionPolicy(_ webView: WKWebView, _ navigationAction: WKNavigationAction,
                                              _ decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // (Agent experience PR C) A page can't open Aere's own addresses (a link, a script, a redirect, a frame), nor
        // offer them to another app.
        if ArtifactAddress.isAere(navigationAction.request.url) {
            blockedNavigationCount += 1
            return decisionHandler(.cancel)
        }
        if let requested = stopRequestedAt, navigationAction.targetFrame?.isMainFrame ?? true {
            stopRequestedAt = nil
            // A link the user clicks after stopping is a new request, never the stopped one.
            if navigationAction.navigationType != .linkActivated, navigationAction.navigationType != .formSubmitted,
               Date().timeIntervalSince(requested) < 2 {
                decisionHandler(.cancel)
                syncState()
                return
            }
        }
        if navigationAction.shouldPerformDownload {
            let name = navigationAction.request.url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0.lastPathComponent : nil }
            let frame: WKFrameInfo? = navigationAction.sourceFrame
            return mayStartDownload(isMainLoad: false, pressed: PopupBlocker.isUserInitiated(navigationAction, in: webView),
                                    name: name, from: frame?.securityOrigin.host) {
                decisionHandler($0 ? .download : .cancel)
            }
        }
        if followsToOtherMac(webView, navigationAction, decisionHandler) { return }
        // (#518) A restored session's pending URL that became a download in the old tab: show the committed page.
        if isRestoreLoadPending, !restoreSkipsURLs.isEmpty, navigationAction.targetFrame?.isMainFrame ?? true,
           !Self.isUsersOwnNavigation(navigationAction),
           let url = navigationAction.request.url, restoreSkipsURLs.contains(url) {
            restoreSkipsURLs = []
            restoreContinuesAfterCancel = webView.backForwardList.currentItem != nil
            decisionHandler(.cancel)
            if let current = webView.backForwardList.currentItem { webView.go(to: current) } else { isRestoringSession = false }
            return
        }
        // (M15a QA, #312) A restored back/forward list whose current page was a form's result (POST) would send the
        // form again on its own: a page reopened in another profile, a relaunch, a woken tab. Load the address
        // instead (a GET, no form data); sending a form again is only ever the user's Back or Reload.
        // WebKit on macOS 27 asks for that restore as a `.backForward` navigation whose request is the POST (older
        // WebKit said `.formResubmitted`); allowing it ended in a cancelled load and a waiting "Resend the form?" card
        // with no page at all, so the request's method counts too.
        let resendsForm = navigationAction.navigationType == .formResubmitted
            || navigationAction.request.httpMethod?.uppercased() == "POST"
        if isRestoreLoadPending, resendsForm, !Self.isUsersOwnNavigation(navigationAction),
           navigationAction.targetFrame?.isMainFrame ?? true, let url = navigationAction.request.url {
            decisionHandler(.cancel)
            isRestoringSession = false
            refusedRestoredFormResubmissions += 1
            webView.load(URLRequest(url: url))
            return
        }
        // (M15 follow-up, #364) WKWebView sends a form again on Reload (any `.formResubmitted` action the delegate
        // allows) without asking; Safari asks first. So does Aere: a "Resend the form?" card in the tab, and the
        // navigation waits for the answer (Cancel, a new page or closing the tab cancels it).
        if navigationAction.navigationType == .formResubmitted, navigationAction.targetFrame?.isMainFrame ?? true {
            formResubmitPromptCount += 1
            let host = URLDisplay.host(of: navigationAction.request.url)
            var prompt: TabPrompt!
            prompt = TabPrompt(kind: .formResubmission, title: "Resend the form?",
                               message: "This page was the result of a form you sent"
                                   + (host.isEmpty ? "" : " to \(host)")
                                   + ". Showing it again sends the form again, which may repeat what it did "
                                   + "(an order, a payment, a post).") { [weak self] resend, _ in
                self?.finishPrompt(prompt)
                if resend { self?.formResubmissionsAllowed += 1 }
                decisionHandler(resend ? .allow : .cancel)
                if !resend { self?.syncState() }
            }
            present(prompt)
            return
        }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        if Self.webSchemes.contains(scheme) {
            // A page can't take the whole tab to a local file or a data: document on its own (link, script,
            // redirect or popup): only an address the user typed, history navigation in this tab, or a file
            // page moving to another file may (M7 hardening).
            if isMainFrame, scheme == "file" || scheme == "data", url != userInitiatedURL,
               navigationAction.navigationType != .backForward, navigationAction.navigationType != .reload,
               !(scheme == "file" && webView.url?.isFileURL == true) {
                decisionHandler(.cancel)
                blockedNavigationCount += 1
                return
            }
            // ⇧-click on a link → Peek (an overlay card on the same profile), handled by the host.
            if isMainFrame || mayLeaveItsFrame(navigationAction, in: webView), Self.isPeekClick(navigationAction), host != nil, ["http", "https"].contains(scheme) {
                decisionHandler(.cancel)
                if agentAllowsPopup(navigationAction) { requestPeek(url) }
                return
            }
            // ⌘-click / middle-click on a link → background tab (⇧ brings it forward), like Safari.
            let flags = navigationAction.modifierFlags
            if navigationAction.navigationType == .linkActivated, isMainFrame || mayLeaveItsFrame(navigationAction, in: webView),
               flags.contains(.command) || navigationAction.buttonNumber == 4,
               let engine, let host {
                decisionHandler(.cancel)
                // (M18) An agent-controlled tab's new tabs are gated and stay in its session (no ATC routing).
                guard agentAllowsPopup(navigationAction) else { return }
                openInNewTab(url, isBehind: !flags.contains(.shift), engine: engine, host: host)
                return
            }
            // (2026-12-13) A plain click in a pinned tab or Favorite on a link to another site opens it in Peek; the
            // pinned tab stays (Features/Peek/PinnedLinkPeek.swift). Modifier clicks, target=_blank, script
            // navigations, redirects and forms never get here or are left alone.
            if isMainFrame, !isAgentControlled, let host, PinnedLinkPeek.isPlainLinkClick(navigationAction, in: webView),
               PinnedLinkPeek.leavesSite(url, from: state.currentItemURL ?? webView.url),
               host.tab(self, peeksCrossSiteLinkTo: url) {
                decisionHandler(.cancel)
                pinnedLinkPeeks += 1
                return
            }
            // (Beta 26 review) A Peek opened from a pinned tab gives a navigation back to the pinned tab's own site
            // (the end of a "Sign in with …" flow, a redirect included) to the pinned tab, before it is sent: a
            // one-time sign-in code is used once, by the tab that should be signed in.
            if isMainFrame, navigationAction.targetFrame != nil, ["http", "https"].contains(scheme), let host,
               host.tab(self, takesMainFrameNavigationTo: url,
                        method: (navigationAction.request.httpMethod ?? "GET").uppercased()) {
                decisionHandler(.cancel)
                return
            }
            // Crossing into/out of a `webkit-extension://` origin requires swapping to the owning extension's
            // `WKWebExtensionContext.webViewConfiguration`.
            // (Security audit 2026-12-12) A web page may only take the tab to an extension page that extension
            // lists as web-accessible for that page's site: the reissued load below is browser-initiated, so
            // WebKit's own check would not apply. Typed addresses, back/forward, reload and extension pages
            // (an extension opening its own pages) are unchanged.
            if isMainFrame, Self.extensionOrigin(of: url) != nil, Self.extensionOrigin(of: url) != boundExtensionOrigin,
               boundExtensionOrigin == nil, url != userInitiatedURL,
               navigationAction.navigationType != .backForward, navigationAction.navigationType != .reload,
               engine?.contentConfigurator?.extensionPageIsWebAccessible(url, fromPage: webView.url, profile: profile) != true {
                decisionHandler(.cancel)
                blockedNavigationCount += 1
                return
            }
            if isMainFrame, swapWebViewIfExtensionOriginChanged(for: url) {
                decisionHandler(.cancel)
                downloadStarts.carriesOn()
                self.webView?.load(URLRequest(url: url))
                return
            }
            // (Privacy 2026-12-10) One rewrite per navigation: tracking parameters (Aere's list + the filter lists'
            // `$removeparam`) and http → https (HTTPS-First). See Features/Privacy/HTTPSUpgrade/PrivacyNavigation.swift.
            // Not a new-window action (no target frame yet): WebKit asks the opener first, and cancelling here would
            // load the page in the opener; the new tab's own first decision cleans / upgrades it.
            if isMainFrame, navigationAction.targetFrame != nil, ["http", "https"].contains(scheme) {
                switch privacyNavigation.decide(navigationAction, url: url, tab: self,
                                                restoring: isRestoreLoadPending && !Self.isUsersOwnNavigation(navigationAction),
                                                removeParam: { [weak self] in
                                                    guard let self else { return nil }
                                                    return self.engine?.contentConfigurator?.cleanedNavigationURL(for: $0, in: self)
                                                }) {
                case .proceed:
                    break
                case .rewrite(let request):
                    // The rewritten load (cleaned / upgraded address) is the restore's, carried on.
                    restoreContinuesAfterCancel = isRestoreLoadPending
                    decisionHandler(.cancel)
                    downloadStarts.carriesOn()
                    privacyNavigation.perform(request, replacing: url, in: self)
                    return
                case .waitForSettings(let settings):
                    Task { [weak self] in
                        await settings.whenLoaded()
                        guard let self, !self.isClosed else { return decisionHandler(.cancel) }
                        self.decideNavigationActionPolicy(webView, navigationAction, decisionHandler)
                    }
                    return
                }
            }
            if isMainFrame {
                engine?.contentConfigurator?.tab(self, willNavigateTo: url)
            }
            decisionHandler(.allow)
            return
        }

        // Not a web scheme: hand it to another app, but only for clicks or addresses the user typed, so a
        // page can't launch apps on its own.
        decisionHandler(.cancel)
        guard isMainFrame || navigationAction.navigationType == .linkActivated else { return }
        // (SEC-W1) An address an extension loaded is not typed: it can only ask.
        let fromExtension = isMainFrame && extensionRequestedURL != nil && url == extensionRequestedURL
        let typed = isMainFrame && url == userInitiatedURL && !fromExtension
        let userAsked = typed || fromExtension || navigationAction.navigationType == .linkActivated
        guard userAsked else { return }
        guard let engine, let appName = engine.externalAppName(for: url) else {
            state.navigationFailure = .unsupportedScheme(url)
            return
        }
        // (Security audit 2026-12-12, EN-1) A link the page offers (any frame, a script's `a.click()` included) can
        // start another app with arguments the page chose (`ssh:`, `smb:`, `vnc:`, `facetime:`, `itms-services:`, a
        // custom scheme of an installed app). Like Safari, only an address the user typed (and plain `mailto:`) opens
        // at once; a page's link needs a real gesture and then asks first, in the tab, with the app named.
        // (SEC-W5) `mailto:` from a page opens at once only with a real gesture (a script's `a.click()` in any frame,
        // an ad iframe's included, is refused like any other scheme).
        if typed || (scheme == "mailto" && !fromExtension && PopupBlocker.isUserInitiated(navigationAction, in: webView)) {
            _ = engine.openExternally(url)
            return
        }
        // (SEC-W1) An extension never opens another app on its own; the person is asked first, every time.
        if fromExtension {
            extensionRequestedURL = nil
            confirmOpenExternally(url, appName: appName, from: nil, byExtension: true)
            return
        }
        guard PopupBlocker.isUserInitiated(navigationAction, in: webView) else {
            blockedNavigationCount += 1
            return
        }
        confirmOpenExternally(url, appName: appName, from: navigationAction.sourceFrame)
    }

    /// (EN-1) "Open “<App>”?" for a link a page asked to hand to another app. Nothing is remembered; a new page, another
    /// card or closing the tab answers it with Don't Allow.
    private func confirmOpenExternally(_ url: URL, appName: String, from frame: WKFrameInfo?, byExtension: Bool = false) {
        let frameHost = frame?.securityOrigin.host ?? ""
        let name = frameHost.isEmpty ? (state.pageHost.isEmpty ? "This page" : state.pageHost) : frameHost
        let who = byExtension ? "An extension" : "“\(name)”"
        let scheme = PageText.singleLine(url.scheme ?? "", limit: 40)
        let app = PageText.singleLine(appName, limit: 80)
        externalAppPromptCount += 1
        var prompt: TabPrompt!
        prompt = TabPrompt(kind: .permission, title: "Open “\(app)”?",
                           message: "\(who) wants to open a “\(scheme):” link in \(app).") { [weak self] ok, _ in
            guard let self else { return }
            self.finishPrompt(prompt)
            guard ok, prompt.wasAnswered, !self.isClosed else { return }
            _ = self.engine?.openExternally(url)
        }
        present(prompt)
    }

    /// Private WKNavigationDelegate callback: a content rule list performed an action. Only blocked loads are
    /// counted (the count in the Content Blocking card); WebKit calls this only if the delegate responds to it.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String,
                 performedAction action: NSObject, forURL url: URL) {
        guard BlockedContentCounter.isBlockedLoad(action) else { return }
        engine?.contentConfigurator?.tab(self, contentRuleListBlocked: url)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame { textFileURL = nil }
        let isPDF = navigationResponse.response.mimeType == "application/pdf"
        if Self.becomesDownload(navigationResponse) {
            // The page stays, and shows no PDF.
        } else if !navigationResponse.isForMainFrame {
            if isPDF { framedPDFAt = PageDownloadStarts.uptime }
        } else if let address = navigationResponse.response.url.map(Self.withoutFragment) {
            if isPDF { pdfAddresses.insert(address) } else { pdfAddresses.remove(address) }
        }
        // (M18) In an agent-controlled tab a response that would become a download asks the gate (downloads ask).
        if AgentNavigationHooks.applies(to: self), Self.becomesDownload(navigationResponse) {
            // (2026-12-22) A text file the agent opened on a site it may read (a CSV export) is shown, not saved.
            if navigationResponse.isForMainFrame, AgentNavigationHooks.openAsText != nil,
               AgentNavigationHooks.showsAsText?(self, navigationResponse.response.url, navigationResponse.response.mimeType) == true {
                textFileURL = navigationResponse.response.url
                return decideNavigationResponsePolicy(navigationResponse, decisionHandler)
            }
            let request = AgentNavigationRequest(kind: .download, url: navigationResponse.response.url,
                                                 pageURL: state.currentItemURL ?? webView.url,
                                                 isMainFrame: navigationResponse.isForMainFrame, sourceFrame: nil,
                                                 targetFrame: nil, navigationType: nil, httpMethod: nil,
                                                 userInitiated: false)
            AgentNavigationHooks.resolve(request, in: self) { [weak self] allowed in
                guard allowed, let self, !self.isClosed else { return decisionHandler(.cancel) }
                self.decideNavigationResponsePolicy(navigationResponse, decisionHandler)
            }
            return
        }
        decideNavigationResponsePolicy(navigationResponse, decisionHandler)
    }

    /// A response `decideNavigationResponsePolicy` turns into a download: an unshowable type, or
    /// `Content-Disposition: attachment` in any frame. (Google Docs fetches its PDF in a hidden frame: shown there,
    /// nobody saw it.)
    private static func becomesDownload(_ response: WKNavigationResponse) -> Bool {
        if !response.canShowMIMEType { return true }
        guard let http = response.response as? HTTPURLResponse,
              let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() else { return false }
        return disposition.hasPrefix("attachment")
    }

    /// (M18) A server redirect of an agent-controlled tab's main frame that WebKit didn't put through the policy
    /// callback (`_isRedirect`) is asked here; a refusal stops the load.
    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        // (Bundle fixes 2026-12-13) The main frame's redirect target is part of the same load (HTTP sign-in).
        noteLoadForHTTPAuth(webView.url, mainFrame: true, redirect: true)
        // (Sign-in Slip) A redirect WebKit didn't put through the policy callback can still be the app's callback.
        if let taker = mainFrameAddressTaker, let url = webView.url, taker(url) {
            webView.stopLoading()
            return
        }
        // (Sign-in Slip) Nor would it have dropped the app's extra headers: load it again without them.
        if !firstLoadHeaderNames.isEmpty, let url = webView.url {
            firstLoadHeaderNames = []
            webView.stopLoading()
            downloadStarts.carriesOn()
            webView.load(URLRequest(url: url))
            return
        }
        guard AgentNavigationHooks.applies(to: self) else { return }
        let url = webView.url
        if let url, url == lastGatedRedirectURL { return }
        let request = AgentNavigationRequest(kind: .redirect, url: url, pageURL: state.currentItemURL,
                                             isMainFrame: true, sourceFrame: nil, targetFrame: nil,
                                             navigationType: nil, httpMethod: nil, userInitiated: false)
        // The hop's own method isn't known here: after a POST (a 307 may repeat it) another site is refused, not asked.
        let afterPost = lastGatedMainFrameMethod.map { !["GET", "HEAD"].contains($0.uppercased()) } ?? false
        // (2026-12-18, redirects) A hop to another site asks on a card: WebKit goes on loading meanwhile, so the load
        // stops while the card is up and starts again at the hop's address on Allow (the grant now covers it).
        // (Review) The hop is loaded as the page's (not as typed by the person), and only if nothing navigated since.
        let ask = UUID()
        var asked = false
        AgentNavigationHooks.resolve(request, in: self, mayAsk: !afterPost, willAsk: { [weak self, weak webView] in
            asked = true
            self?.pendingRedirectAsk = ask
            webView?.stopLoading()
        }) { [weak self, weak webView] allowed in
            guard let self, !self.isClosed else { return }
            if asked {
                let current = self.pendingRedirectAsk == ask
                if current { self.pendingRedirectAsk = nil }
                if allowed, current, let url, let webView { webView.load(URLRequest(url: url)) } else { self.syncState() }
                return
            }
            guard !allowed else { return }
            webView?.stopLoading()
            self.syncState()
        }
    }

    private func decideNavigationResponsePolicy(_ navigationResponse: WKNavigationResponse,
                                                _ decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        // (Pages 2026-12-13) A "Remember in Passwords" sign-in is saved once the site answers its load below 400.
        // (Bundle fixes 2026-12-13) Before the download return: a download's 403 drops the save too.
        noteResponseForHTTPLogin(navigationResponse.response, isForMainFrame: navigationResponse.isForMainFrame)
        // (Bundle fixes 2026-12-13) A page or frame that asks to always be visited securely (HSTS).
        noteStrictTransport(navigationResponse.response)
        if Self.becomesDownload(navigationResponse) {
            let main = navigationResponse.isForMainFrame
            // (Privacy) An upgraded https load got its answer: no fallback to http while a card waits.
            if main { privacyNavigation.didReceiveFile() }
            let isUnasked = main && triesAgain
            if main { triesAgain = false }
            return mayStartDownload(isMainLoad: main, pressed: false, isUnasked: isUnasked, name: navigationResponse.response.suggestedFilename,
                                    from: navigationResponse.response.url?.host()) {
                decisionHandler($0 ? .download : .cancel)
            }
        }
        if navigationResponse.isForMainFrame {
            // (M12e) The next document's Notification.permission, before it starts.
            prepareNotificationShim(for: navigationResponse.response.url)
            // (Privacy) An upgraded https load got its answer (no fallback timer any more).
            privacyNavigation.didReceiveResponse(navigationResponse.response.url)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        navigationDidBecome(download, url: navigationAction.request.url)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        PageLook.navigationEndedWithoutCommit(self)
        // (2026-12-22) The agent's text file: never one of the person's downloads.
        if let url = textFileURL, url == navigationResponse.response.url, let open = AgentNavigationHooks.openAsText {
            textFileURL = nil
            open(self, download, navigationResponse.response)
            return
        }
        navigationDidBecome(download, url: navigationResponse.response.url)
    }

    /// WebKit's private callback for a download started from its own right-click menu ("Download Image",
    /// "Download Linked File", "Download Video"). WebKit only hands such a download to the navigation delegate through
    /// this method; without it the download has no delegate and nothing is ever saved (the owner's report, 2026-12-12:
    /// "Download Image" did nothing on any site). A `data:` or `blob:` image (Google Images' thumbnails) is recorded
    /// as coming from the page it was on: its own address is the whole file, or means nothing outside the page.
    @objc(_webView:contextMenuDidCreateDownload:)
    func webView(_ webView: WKWebView, contextMenuDidCreate download: WKDownload) {
        guard !isClosed else { return download.cancel(nil) }
        contextMenuDownloads += 1
        let original = download.originalRequest?.url
        let inline = ["data", "blob"].contains(original?.scheme?.lowercased() ?? "")
        engine?.downloads.track(download, sourceURL: inline ? (state.url ?? webView.url) : original, profile: profile,
                                pageURL: state.currentItemURL)
        trackPageDownload()
    }

    private func navigationDidBecome(_ download: WKDownload, url: URL?) {
        engine?.downloads.track(download, sourceURL: url, profile: profile, pageURL: state.currentItemURL)
        trackPageDownload()
        if let url {
            downloadedNavigationURLs.removeAll { $0 == url }
            downloadedNavigationURLs.append(url)
            if downloadedNavigationURLs.count > 8 { downloadedNavigationURLs.removeFirst() }
        }
        endedAsDownload = true
        leaveIfOnlyADownload()
    }

    /// (Asked when the download begins and when WebKit ends the load, whichever comes last.)
    private func leaveIfOnlyADownload() {
        guard hadOnlyADownload else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.isClosed, self.hadOnlyADownload, self.webView?.isLoading == false else { return }
            self.host?.tabHadOnlyADownload(self)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // (2026-12-13) A new main-frame load after the restored page committed replaces it: the restore is over (it used to
        // stay set until a finish that might never come, so the next pages were left out of History). Only a load that
        // really started counts: not a new window, a fragment move, a download or a cancelled decision, which leave the
        // restored page on screen and still to be skipped by History at its finish.
        if restoreDidCommit {
            isRestoringSession = false
            restoreDidCommit = false
        }
        state.navigationFailure = nil
        state.isCrashed = false
        allowedLoadWaitsSince = nil
        privacyNavigation.note("start")
        // Stopped before it could start. What the user asked for since then has forgotten the stop.
        if stopRequestedAt != nil { webView.stopLoading() }
        syncState()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // (Sign-in Slip) The headed first page committed without a redirect: nothing left to strip.
        firstLoadHeaderNames = []
        menuOpen = nil
        triesAgain = false
        grantedOrigins = [:]
        state.navigationFailure = nil
        if isRestoringSession { restoreDidCommit = true }
        (webView as? AereWebView)?.pageDidCommit()  // before the commit's waiters run
        if let web = webView as? AereWebView, web.wakeCover == nil {
            // Out of sight: a picture of it from before is old now. Not when the tab was left while it woke: nobody has seen
            // the page since, and one that wasn't seen gives no picture of its own (at another address it is of no use).
            if !web.waitsBehindCover || !SleepPictures.shared.has(id, at: webView.url) { SleepPictures.shared.drop(id) }
            web.waitsBehindCover = false
        }
        // (Pages 2026-12-13) A sign-in sheet still up belongs to a load that is over; a host whose certificate the
        // person accepted anyway is "Not secure" in the address bar.
        abandonHTTPAuth()
        let committed = webView.url
        state.usesCertificateException = committed?.scheme?.lowercased() == "https"
            && CertificateExceptions.hasException(profileID: profile.id, host: committed?.host(), port: committed?.port)
        // (Ink Nudge) A back / forward swipe's snapshot waits for this page.
        let commitWaiters = self.commitWaiters
        self.commitWaiters.removeAll()
        commitWaiters.values.forEach { $0() }
        // (Privacy) Upgraded / fell back to http (`state.httpsUpgradeStatus`).
        privacyNavigation.didCommit(navigation, tab: self)
        PageLook.didCommit(self)
        // (M16d) The link under the pointer belonged to the old page.
        pointer(on: nil)
        if hoveredLinkURL != nil { handleLinkHover(url: nil, flags: []) }
        restoreSkipsURLs = []
        // A new page gets its own dialog allowance (and the block, like Safari's, ends with the page).
        dialogsShownOnPage = 0
        dialogsBlocked = false
        setMedia(nil)
        if state.isReaderAvailable { state.isReaderAvailable = false }
        if state.discoveredFeedURL != nil { state.discoveredFeedURL = nil }
        // (M12c) Login-field suggestions belong to the page; a save offer belongs to the tab and stays.
        loginFocusSequence = nil
        dismissPasswordSuggestions()
        // (M12f) Address suggestions too; an address save offer stays with the tab.
        addressFocusSequence = nil
        dismissAddressSuggestions()
        // (M12d) Navigating away ends a translation; the new page's language is detected when it loads.
        documentSerial += 1
        engine?.translation?.tabDidCommit(self)
        // The blocked-request count describes the page on screen: it restarts when a new page commits.
        engine?.contentConfigurator?.tabDidCommitMainFrame(self)
        // (M12e QA, #160) A gesture belongs to the document it was made on.
        (webView as? AereWebView)?.forgetUserInput()
        if downloadStarts.isPersonsLoad { pagePrints.personOpenedPage() }
        framedPDFAt = nil
        downloadStarts.pageDidCommit()
        // (2026-12-10 round 2) The "Pop-up blocked" notice belongs to the page that opened the windows.
        if popupNotice != nil {
            popupNotice = nil
            PopupBlocker.showNotice(nil, in: self)
        }
        // A permission question belongs to the page that asked; a new page cancels it (not remembered).
        if let kind = state.pendingPrompt?.kind, [.permission, .notificationPermission, .formResubmission].contains(kind) {
            cancelPendingPrompt()
        }
        syncState()
        // (M15a) The "reloaded in another profile" banner ends with the page it describes.
        if let notice = state.profileMoveNotice, !notice.describes(state.url) { state.profileMoveNotice = nil }
        host?.tabDidCommitNavigation(self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        forgetStopIfNothingLoads()
        syncState()
        if let restore = pendingScrollRestore {
            pendingScrollRestore = nil
            if restore.url == webView.url, restore.offset != .zero {
                // WebKit may still reset the restored page to the top after didFinish (its own scroll restore
                // runs with layout), so the offset is applied again a little later — only while the page is still
                // at the top, so a scroll the user already made is never undone.
                let (x, y) = (restore.offset.x, restore.offset.y)
                callInAereWorld("""
                    const apply = () => { if (window.scrollX === 0 && window.scrollY === 0) window.scrollTo(\(x), \(y)); };
                    apply();
                    for (const delay of [50, 200, 500]) setTimeout(apply, delay);
                    """)
            }
        }
        PageLook.didFinish(self)
        detectReaderAvailability()
        detectFeed()
        engine?.translation?.tabDidFinishLoading(self)
        host?.tabDidFinishNavigation(self)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isRestoringSession = false
        restoreDidCommit = false
        restoreSkipsURLs = []
        PageLook.navigationEndedWithoutCommit(self)
        // (Privacy) An upgraded https load that failed falls back to http instead of showing the error.
        firstLoadHeaderNames = []
        if privacyNavigation.didFailProvisional(navigation, error: error, tab: self) { return }
        // (Sign-in Slip) The last chance for a callback address WebKit refused to load ("unsupported URL").
        if let taker = mainFrameAddressTaker,
           let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL, taker(url) {
            abandonHTTPAuth()
            syncState()
            return
        }
        abandonHTTPAuth()
        handleFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // The restored page failed after it committed: no finish will consume the restore flag.
        isRestoringSession = false
        restoreDidCommit = false
        PageLook.navigationEndedWithoutCommit(self)
        handleFailure(error)
    }

    private func handleFailure(_ error: Error) {
        forgetStopIfNothingLoads()
        syncState()
        leaveIfOnlyADownload()
        if var failure = NavigationFailure.from(error, url: userInitiatedURL ?? webView?.url) {
            if let why = RemotePages.shared.whyOff(failure.failingURL) { (failure.title, failure.message) = why }
            state.navigationFailure = failure
            if failure.isCertificateFailure { inspectCertificate(of: error, for: failure) }
        }
    }

    /// (Pages 2026-12-13) Reads what is wrong with the certificate of a failed load (off the main thread) and adds it to
    /// the card, if the card still shows that failure. Not in an agent's tab (no "Visit anyway" there).
    private func inspectCertificate(of error: Error, for failure: NavigationFailure) {
        guard !isAgentControlled, let trust = CertificateInspector.trust(in: error),
              let host = failure.failingURL?.host(), !host.isEmpty else { return }
        let box = SendableTrust(trust: trust)
        let port = failure.failingURL?.port ?? 443
        Task { [weak self] in
            guard var problem = await CertificateInspector.inspect(box, host: host) else { return }
            guard let self, !self.isClosed, var shown = self.state.navigationFailure,
                  shown.failingURL == failure.failingURL, shown.code == failure.code else { return }
            // (Bundle fixes 2026-12-13) Exceptions are per port; an HSTS host gets no "Visit anyway".
            problem.port = port
            problem.isStrictTransport = StrictTransportHosts.current.isStrict(host: host, profileID: self.profile.id)
            shown.certificate = problem
            self.state.navigationFailure = shown
        }
    }

    /// (Pages 2026-12-13) "Visit anyway (not safe)": this host's certificate (exactly the one shown) is accepted in this
    /// profile on this port until Aere quits, and the page loads again. Never for an agent's tab, a withdrawn certificate
    /// or (Bundle fixes 2026-12-13) a host that must always be visited securely (HSTS, checked again here), nor
    /// (Nightly 2026-12-15, SEC-W1) a sign-in slip's page, where a password is typed for an app. Returns whether it
    /// went ahead.
    @discardableResult
    func visitDespiteCertificate() -> Bool {
        guard !refusesCertificateBypass, let failure = state.navigationFailure, let problem = failure.certificate,
              let url = failure.failingURL, problem.reason != .revoked, !problem.isStrictTransport,
              !StrictTransportHosts.current.isStrict(host: problem.host, profileID: profile.id) else { return false }
        CertificateExceptions.allow(profileID: profile.id, host: problem.host, port: url.port ?? problem.port,
                                    leafSHA256: problem.leafSHA256)
        load(url)
        return true
    }

    /// (Bundle fixes 2026-12-13) Records an https response's `Strict-Transport-Security` header, unless the connection
    /// was one the person accepted despite its certificate (RFC 6797 §8.1: a header over a bad connection is ignored).
    private func noteStrictTransport(_ response: URLResponse) {
        guard let http = response as? HTTPURLResponse, let url = http.url, url.scheme?.lowercased() == "https",
              let header = http.value(forHTTPHeaderField: "Strict-Transport-Security"),
              !CertificateExceptions.hasException(profileID: profile.id, host: url.host(), port: url.port) else { return }
        StrictTransportHosts.current.record(header: header, for: url, profileID: profile.id, persistent: !profile.isIncognito)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Only this tab's WebContent process died; the app and other tabs keep running. Show the crash
        // card instead of WebKit's silent auto-reload, so a page that crashes on load can't loop.
        cancelPendingPrompt(withItsPage: true)
        stopRequestedAt = nil
        allowedLoadWaitsSince = nil
        engine?.notifications?.tabDidLoseDocument(self)
        // (M12d) The crashed page's translation is gone; a reload starts in the original.
        documentSerial += 1
        engine?.translation?.tabDidLoseDocument(self)
        state.isCrashed = true
        syncState()
        state.isLoading = false
    }
}

// MARK: - WKUIDelegate

extension WebKitTab: WKUIDelegate {
    /// (M16d) WebKit's private hover callback (the optional `_webView:mouseDidMoveOverElement:withFlags:userInfo:` of
    /// `WKUIDelegatePrivate`; WebKit only calls it because the delegate responds to the selector). The hit-test result's
    /// `absoluteLinkURL` is read behind `responds(to:)`; a WebKit without it just gives no previews.
    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func aereWebView(_ webView: WKWebView, mouseDidMoveOverElement element: AnyObject?, withFlags flags: NSEvent.ModifierFlags,
                     userInfo: Any?) {
        var link: URL?
        if let element = element as? NSObject, element.responds(to: NSSelectorFromString("absoluteLinkURL")) {
            link = element.value(forKey: "absoluteLinkURL") as? URL
        }
        handleLinkHover(url: link, flags: flags)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        popupRequestCount += 1
        lastPopupKeptOpener = Self.opensWithOpener(navigationAction)
        guard let engine, let host, !isClosed else { return nil }
        // (Agent experience PR C) Nor open them in a new window.
        if ArtifactAddress.isAere(navigationAction.request.url) {
            blockedNavigationCount += 1
            return nil
        }
        // (M18) Pop-ups of an agent-controlled tab are gated (and answered at once: WebKit waits for no card here).
        guard agentAllowsPopup(navigationAction) else { return nil }
        if let url = navigationAction.request.url, Self.isPeekClick(navigationAction),
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            requestPeek(url)
            return nil
        }
        let isPersons = consumeMenuOpen(navigationAction.request.url) || PopupBlocker.isUserInitiated(navigationAction, in: webView)
        // (2026-12-10 round 2) A window the page opens on its own needs the site's permission (`PopupBlocker`).
        if !consumeOpenOncePopup(navigationAction.request.url) {
            let decision = PopupBlocker.decide(
                userInitiated: isPersons,
                answer: PopupSiteSettings.current.answer(profile: profile, url: popupPageURL))
            switch decision {
            case .userInitiated: break
            case .allowedBySite: popupsAllowedBySite += 1
            case .blockQuietly, .blockAndNotify:
                popupsBlockedWithoutGesture += 1
                notePopupBlocked(navigationAction.request.url, notify: decision == .blockAndNotify)
                return nil
            }
        }
        guard allowPopup() else { return nil }
        // (M15b) A target=_blank link (not a script's window.open, which may need its opener) can be routed by Air
        // Traffic Control to another Space or Little Arc.
        // (M15 follow-up, #363) Not a `rel="opener"` link: the new page keeps `window.opener`, so it is tied to this one
        // and opens next to it like a script popup.
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
           !opensNewWindowsInPlace, Self.opensWithOpener(navigationAction) != true, !isAgentControlled,
           host.tab(self, routesNewTabLinkTo: url) {
            return nil
        }
        if opensNewWindowsInPlace {
            // Peek / Little Arc have no tab strip: the new window's page replaces this one.
            if isPersons { downloadStarts.openedByPress() }
            webView.load(navigationAction.request)
            return nil
        }
        let child = engine.makeRelatedTab(configuration: configuration, opener: self)
        if isPersons { child.downloadStarts.openedByPress() }
        inheritAgentControl(to: child)
        // (Your Machines) Its first address may mean the other Mac this page comes from.
        if RemotePages.shared.site(of: webView.url) != nil { child.openedByPage = webView.url }
        host.tab(self, didOpen: child, inBackground: false)
        return child.webView
    }

    /// (#363) Whether the page WebKit is about to create keeps `window.opener` (private `_hasOpener`, guarded): false for
    /// a plain `target=_blank` link (noopener since WebKit 2019), true for `rel="opener"` and script popups; nil when
    /// WebKit doesn't say.
    static func opensWithOpener(_ action: WKNavigationAction) -> Bool? {
        let selector = NSSelectorFromString("_hasOpener")
        guard action.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(action.method(for: selector), to: Getter.self)(action, selector)
    }

    // MARK: Pop-ups per site (2026-12-10 round 2)

    /// The page whose site answers for its windows: the page on screen (not a pending navigation's address).
    private var popupPageURL: URL? { state.currentItemURL ?? webView?.url ?? state.url }

    private func notePopupBlocked(_ url: URL?, notify: Bool) {
        guard notify else { return }
        let notice = popupNotice ?? PopupBlockedNotice(pageURL: popupPageURL)
        popupNotice = notice
        notice.recordBlock(url)
        PopupBlocker.showNotice(notice, in: self)
    }

    /// The notice's "Allow Pop-ups": the site's answer becomes Allow (memory only in incognito); the banner goes.
    func allowPopups(for notice: PopupBlockedNotice) {
        PopupSiteSettings.current.set(.allow, profile: profile, url: notice.pageURL)
        endPopupNotice(notice)
    }

    /// The notice's "Open It": the last blocked window, once, as an Aere pop-up tab of this page (opened from the
    /// "aere" world so WebKit builds it on this page's configuration and `window.opener` is kept). If that fails, a
    /// plain new tab.
    func openBlockedPopupOnce(_ url: URL, notice: PopupBlockedNotice) {
        guard let url = PopupBlocker.openableURL(url), webView != nil, !isClosed else { return }
        endPopupNotice(notice)
        openOncePopup = (url, ProcessInfo.processInfo.systemUptime + 2)
        let requestsBefore = popupRequestCount
        callInAereWorld("return window.open(url, '_blank') ? true : false;", arguments: ["url": url.absoluteString]) {
            [weak self] opened in
            guard let self, !self.isClosed else { return }
            self.openOncePopup = nil
            guard (opened as? Bool) != true, self.popupRequestCount == requestsBefore, let engine = self.engine,
                  let host = self.host else { return }
            let tab = engine.makeTab(url: url, profile: self.profile, spaceID: self.spaceID)
            host.tab(self, didOpen: tab, inBackground: false)
        }
    }

    /// The notice's "Dismiss": hidden for the rest of this page (later blocks are still counted, quietly).
    func dismissPopupNotice(_ notice: PopupBlockedNotice) {
        notice.isDismissed = true
        PopupBlocker.showNotice(nil, in: self)
    }

    private func endPopupNotice(_ notice: PopupBlockedNotice) {
        guard popupNotice === notice else { return PopupBlocker.showNotice(nil, in: self) }
        popupNotice = nil
        PopupBlocker.showNotice(nil, in: self)
    }

    /// True (and used up) when `url` is the window "Open It" just asked for.
    private func consumeOpenOncePopup(_ url: URL?) -> Bool {
        guard let pending = openOncePopup else { return false }
        guard ProcessInfo.processInfo.systemUptime <= pending.until else {
            openOncePopup = nil
            return false
        }
        guard let url, url == pending.url else { return false }
        openOncePopup = nil
        return true
    }

    /// Rate limit for popups (window.open, target=_blank): `maxPopupBurst` per `popupBurstInterval`.
    private func allowPopup() -> Bool {
        let now = Date()
        recentPopups.removeAll { now.timeIntervalSince($0) >= Self.popupBurstInterval }
        guard recentPopups.count < Self.maxPopupBurst else {
            blockedPopupCount += 1
            return false
        }
        recentPopups.append(now)
        return true
    }

    /// Shows a JavaScript dialog as a tab prompt, unless the user blocked this page's dialogs (then it is
    /// answered at once with `blockedAnswer`). From the second dialog of a page on, the card offers
    /// "Block Dialogs", so `while (true) alert()` can always be escaped.
    private func presentDialog(kind: TabPrompt.Kind, title: String, message: String,
                               blockedAnswer: () -> Void,
                               completion: @escaping (_ accepted: Bool, _ text: String?) -> Void) {
        if dialogsBlocked {
            blockedAnswer()
            return
        }
        dialogsShownOnPage += 1
        var prompt: TabPrompt!
        prompt = TabPrompt(kind: kind, title: PageText.singleLine(title, limit: 120),
                           message: PageText.dialogMessage(message)) { [weak self] ok, text in
            self?.finishPrompt(prompt)
            completion(ok, text)
        }
        if dialogsShownOnPage >= Self.dialogsBeforeBlockOffer {
            prompt.blockHandler = { [weak self] in self?.dialogsBlocked = true }
        }
        present(prompt)
    }

    func webViewDidClose(_ webView: WKWebView) {
        // (Pages 2026-12-13) The answer to `requestClose` (`_tryClose`), not the page calling window.close().
        if closeRequestDidSucceed() { return }
        host?.tabDidRequestClose(self)
    }

    private func origin(of frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        if !origin.host.isEmpty { return origin.host }
        return state.pageHost.isEmpty ? "This page" : state.pageHost
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        presentDialog(kind: .alert, title: "\(origin(of: frame)) says", message: message,
                      blockedAnswer: { completionHandler() }) { _, _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        presentDialog(kind: .confirm, title: "\(origin(of: frame)) asks", message: message,
                      blockedAnswer: { completionHandler(false) }) { ok, _ in completionHandler(ok) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt promptText: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        presentDialog(kind: .textInput(defaultText: String((defaultText ?? "").prefix(PageText.maxDialogMessageLength))),
                      title: "\(origin(of: frame)) asks", message: promptText,
                      blockedAnswer: { completionHandler(nil) }) { ok, text in completionHandler(ok ? (text ?? "") : nil) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        guard let engine else { return completionHandler(nil) }
        // (M18) Uploads in an agent-controlled tab are answered by the driver (granted folders only).
        if isAgentControlled, let answer = AgentDriverHooks.openPanel,
           answer(self, parameters, frame, completionHandler) { return }
        engine.presentOpenPanel(parameters, for: webView.shownWindow, completion: completionHandler)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let permissions: [SitePermission]
        switch type {
        case .camera: permissions = [.camera]
        case .microphone: permissions = [.microphone]
        case .cameraAndMicrophone: permissions = [.camera, .microphone]
        @unknown default: permissions = [.camera, .microphone]
        }
        handlePermissionRequest(permissions, origin: Self.originString(origin), displayHost: origin.host) { [weak self] granted in
            // (2026-12-11) A page allowed to capture is a call: its media may play (Google Meet's "Camera is starting").
            if granted, let self { AutoplayApplier.allowPlaybackForCapture(in: self) }
            decisionHandler(granted ? .grant : .deny)
        }
    }

    @available(macOS 27.0, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        handlePermissionRequest([.location], origin: Self.originString(origin), displayHost: origin.host) { granted in
            decisionHandler(granted ? .grant : .deny)
        }
    }
}

