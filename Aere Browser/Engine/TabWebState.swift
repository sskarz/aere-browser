//
//  TabWebState.swift
//  Aere Browser
//
//  Per-tab observable web state. High-frequency WKWebView KVO (title, URL, progress, loading) lands here and
//  only here — never on app-wide arrays — so a loading page re-renders its own tab row, address pill and
//  progress line, not the whole sidebar.
//

import AppKit
import Foundation
import Observation

/// Why the last navigation failed, phrased for people.
nonisolated struct NavigationFailure: Equatable, Sendable {
    var title: String
    var message: String
    var failingURL: URL?
    var domain: String
    var code: Int
    /// (Pages 2026-12-13) For a certificate failure: what was wrong with it, filled in a moment after the failure (the
    /// certificate is checked off the main thread). Nil for every other failure, and until the check is done.
    var certificate: CertificateProblem?

    /// (Pages 2026-12-13) The failure is about the site's certificate (the card offers "Show details").
    var isCertificateFailure: Bool {
        domain == NSURLErrorDomain && NavigationFailure.certificateCodes.contains(code)
    }

    /// (Basics) A page was asked for and didn't come. Not a link no app opens: the page stays then.
    var isOfALoad: Bool { domain != Self.aereDomain }
    static let aereDomain = "AereNavigation"

    static let certificateCodes: Set<Int> = [NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
                                             NSURLErrorServerCertificateHasBadDate,
                                             NSURLErrorServerCertificateHasUnknownRoot,
                                             NSURLErrorServerCertificateNotYetValid]

    /// Builds a friendly failure for a WebKit/URL loading error, or nil when the error isn't worth showing
    /// (user cancelled, or a load interrupted because it turned into a download).
    static func from(_ error: Error, url: URL?) -> NavigationFailure? {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return nil }
        // (Pages 2026-12-13) The person left a sign-in sheet (Stop, Back, another address): nothing to report.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorUserCancelledAuthentication { return nil }
        // WebKitErrorFrameLoadInterruptedByPolicyChange (102) = the response became a download;
        // 204 = plug-in handled the load.
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204) { return nil }

        let failingURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? url
        let host = failingURL?.host() ?? failingURL?.absoluteString ?? "this page"
        let title: String
        let message: String
        switch (nsError.domain, nsError.code) {
        case (NSURLErrorDomain, NSURLErrorCannotConnectToHost):
            title = "Can't reach \(host)"
            message = "The server didn't answer. It may be down, or the address may be wrong."
        case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
            title = "Can't find \(host)"
            message = "Check the address for typos."
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet):
            title = "You're offline"
            message = "Aere couldn't connect to the internet. Check your Wi-Fi or network cable, then try again."
        case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
            // (Pages 2026-12-13) Not "offline": the network is there, but this connection dropped part-way.
            title = "The connection was lost"
            message = "The connection to \(host) dropped before the page finished loading. Try again."
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            title = "\(host) took too long"
            message = "The page didn't respond in time."
        case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed),
             (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
             (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid):
            title = "This connection isn't private"
            message = "Aere stopped loading \(host) because its certificate can't be trusted."
        default:
            title = "Can't open this page"
            message = nsError.localizedDescription
        }
        return NavigationFailure(title: title, message: message, failingURL: failingURL,
                                 domain: nsError.domain, code: nsError.code)
    }

    static func unsupportedScheme(_ url: URL) -> NavigationFailure {
        let scheme = url.scheme ?? url.absoluteString
        return NavigationFailure(title: "Can't open this link",
                                 message: "No app on this Mac opens “\(scheme):” links.",
                                 failingURL: url, domain: aereDomain, code: 1)
    }
}

/// A question a page is asking: a JavaScript dialog or a permission request. Shown inside the tab (never
/// app-modal) and resolved exactly once.
@MainActor
final class TabPrompt: Identifiable {
    enum Kind: Equatable {
        case alert
        case confirm
        case textInput(defaultText: String)
        case permission
        /// (M12e) "<host> wants to send notifications" (Allow / Don't Allow).
        case notificationPermission
        /// (M15 follow-up, #364) Back / Reload onto a form's result would send the form again (Resend / Cancel).
        case formResubmission
        /// (Pages 2026-12-13) The page's `beforeunload` handler asks before it goes (Leave / Stay).
        case beforeUnload
    }

    let id = UUID()
    let kind: Kind
    let title: String
    let message: String
    /// True when the user answered (a button), false when the prompt was cancelled by navigation/closing.
    private(set) var wasAnswered = false
    /// True when it went because its page did (it crashed): not the person's answer, and not another question in its place.
    private(set) var wentWithItsPage = false
    private var completion: ((_ accepted: Bool, _ text: String?) -> Void)?

    init(kind: Kind, title: String, message: String, completion: @escaping (_ accepted: Bool, _ text: String?) -> Void) {
        self.kind = kind
        self.title = title
        self.message = message
        self.completion = completion
    }

    /// (M7) Set on repeated JavaScript dialogs: "Block Dialogs" answers this one (cancel) and every later
    /// dialog of the page.
    var blockHandler: (() -> Void)?
    var offersBlock: Bool { blockHandler != nil }

    func blockFurtherDialogs() {
        blockHandler?()
        resolve(accepted: false, answered: true)
    }

    func resolve(accepted: Bool, text: String? = nil, answered: Bool = false, withItsPage: Bool = false) {
        if completion != nil { (wasAnswered, wentWithItsPage) = (answered, withItsPage) }
        let completion = completion
        self.completion = nil
        completion?(accepted, text)
    }
}

/// (M12d) One tab's translation. Reset when a new document commits (navigating away ends a translation).
nonisolated struct PageTranslationState: Equatable, Sendable {
    enum Phase: String, Sendable {
        /// The page as the site wrote it.
        case original
        case translating
        case translated
        /// The last attempt failed (or was refused); the page shows its original text.
        case failed
    }

    var phase: Phase = .original
    var source: String?
    var target: String?
    /// The status line (`aere.translateStatus`).
    var message = ""
    /// Strings translated so far and found on the first pass.
    var done = 0
    var total = 0
    /// Strings the page added while translated that were translated too.
    var dynamicDone = 0

    var isActive: Bool { phase == .translating || phase == .translated }
}

/// What the page's media is doing, as reported by AerePageScript (M5 mini-player).
nonisolated struct MediaState: Equatable, Sendable {
    var isPlaying = false
    var isMuted = false
    var isInPictureInPicture = false
    var hasVideo = false
    /// A `<video>` that hasn't opted out with `disablepictureinpicture`.
    var allowsPictureInPicture = false
    /// (M9) Now Playing: the page's Media Session metadata (bounded, single-line), if it set any.
    var sessionTitle = ""
    var sessionArtist = ""
    var sessionAlbum = ""
    /// (M9) The engine lets native code invoke the page's Media Session actions (next / previous track).
    var supportsSessionActions = false
    /// (M9) Seconds, when known (reported on play / pause / seek, not continuously).
    var currentTime: Double?
    var duration: Double?
    /// (M13b QA, #232) A video plays with sound (not muted, volume above 0) and allows PiP: what auto-PiP takes.
    var canAutoPictureInPicture = false
    /// (Media controls 2026-12-13) A live stream (duration Infinity, or unknown after its metadata loaded): no
    /// timeline, and skipping forward stops at the live edge.
    var isLive = false
    /// The element can seek: a finite duration, or a seekable window (a live stream with a DVR window).
    var canSeek = false
    /// The element's playback rate (elapsed time is extrapolated from `currentTime` at `reportedAt`).
    var playbackRate: Double = 1
    /// Previous / next track are offered: the page keeps its own Media Session (it set metadata) and the engine can
    /// call its handlers. A guess, see lesson #1900: the page's registered handlers can't be read.
    var offersTrackChange = false
    /// System uptime when the page sent this report (when `currentTime` was read).
    var reportedAt: TimeInterval = 0

    /// The elapsed time now: `currentTime` moved on by the time since the report while playing, never past the end.
    func elapsed(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double? {
        guard let currentTime else { return nil }
        guard isPlaying, reportedAt > 0, playbackRate.isFinite, playbackRate > 0 else { return currentTime }
        let moved = currentTime + max(0, now - reportedAt) * playbackRate
        if let duration { return min(duration, moved) }
        return moved
    }

    /// A finite timeline to show and scrub (not live, the duration known, seekable).
    var hasTimeline: Bool { !isLive && canSeek && (duration ?? 0) > 0 }
}

/// (M15a) A page reopened in another profile (Little Arc's "Open in Space" for a Space of another profile): WebKit
/// can't move a live page between website data stores, so it was loaded again there. The tab shows a banner
/// (`aere.profileReloadNotice`) until it is dismissed or the tab commits another page.
nonisolated struct ProfileMoveNotice: Equatable, Sendable {
    let id = UUID()
    var url: URL?
    var fromProfile: String
    var toProfile: String

    var title: String { "Reloaded in \(toProfile)" }
    var message: String {
        "Pages can't move between profiles, so this one was loaded again in \(toProfile). Its address and back and "
            + "forward history came along; what you typed into the page and its sign-ins stayed in \(fromProfile)."
    }

    /// The notice belongs to the page it describes (same address, any fragment).
    func describes(_ other: URL?) -> Bool {
        func strip(_ url: URL?) -> String? {
            guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            parts.fragment = nil
            return parts.string
        }
        return strip(url) == strip(other)
    }
}

@MainActor
@Observable
final class TabWebState {
    enum Security: String {
        /// https with only secure subresources.
        case secure
        /// Plain http (or mixed content).
        case notSecure = "not-secure"
        /// Nothing loaded / about: / file:.
        case none
    }

    var url: URL?
    var title = ""
    var isLoading = false
    var estimatedProgress = 0.0
    var canGoBack = false
    var canGoForward = false
    var hasOnlySecureContent = false
    /// (Privacy 2026-12-10) What HTTPS-First did for the page on screen: `.upgraded` (asked for over http, loaded
    /// over https) or `.fellBack` (https failed or isn't offered; the page is plain http). Set at each commit.
    var httpsUpgradeStatus = HTTPSUpgradeStatus.none
    var isCrashed = false
    var navigationFailure: NavigationFailure?
    var pendingPrompt: TabPrompt?
    /// (Pages 2026-12-13) The site asks for a user name and password (HTTP Basic / Digest / NTLM): one sheet per tab.
    var httpAuthPrompt: HTTPAuthPrompt?
    /// (Pages 2026-12-13) The page on screen is from a host whose certificate the user chose to accept anyway ("Visit
    /// anyway"): the address bar says it isn't secure, whatever WebKit reports.
    var usesCertificateException = false
    /// No live web content: restored at launch and not selected yet, or hibernated to save memory.
    var isHibernated = false
    /// `wake()` gave a restored or hibernated tab its page back (selecting such a tab wakes it before it is shown).
    var wokeFromSleep = false
    /// Media on the page (nil when it has none). Cleared when a new document commits.
    var media: MediaState?
    /// (M13a) The person muted the tab: from its row or tile, the media card or the miniplayer (WebKit page mute: every
    /// frame, Web Audio included). It belongs to the tab, not the page: it stays across navigations and hibernation,
    /// until unmuted or closed.
    var isAudioMuted = false
    /// (M13a) WebKit reports the page making sound (any frame), when it has the private `_isPlayingAudio`
    /// (`reportsPlayingAudio`); see `isAudible`.
    var isPlayingAudio = false
    var reportsPlayingAudio = false
    /// (M13a) The URL the current back/forward entry was first requested with (before server redirects), so a
    /// pinned tab that loaded its home URL and was redirected still counts as at home (`PinnedHome`).
    var currentItemInitialURL: URL?
    /// (M13a QA, #199) The URL of the page on screen: the current back/forward entry's. While a navigation is only
    /// requested, `url` is already the new one (WebKit's provisional URL) but this is still the old page's.
    var currentItemURL: URL?
    /// (Security audit 2026-12-12, EN-3) True while `url` is a navigation the page itself started (link, script,
    /// redirect, a new window's first load) that hasn't committed. The chrome then names the page on screen
    /// (`shownURL`), so a page can't put another site's name and lock next to its own content by starting a load that
    /// never answers. Addresses the user typed or chose show at once, as before.
    var urlIsUncommittedPageNavigation = false
    /// The address the chrome names (pill, title fallback, lock): `url`, or while a page-started navigation is pending,
    /// the page on screen (nil for a new window that has shown nothing yet).
    var shownURL: URL? { failedURL ?? pageURL }
    /// The page in front, whatever failed over it: what asks, plays or is handed on is this page, never the address that failed
    /// (a page can choose that one, and goes on running under the card).
    private var pageURL: URL? { urlIsUncommittedPageNavigation ? currentItemURL : url }
    var pageHost: String { URLDisplay.host(of: pageURL) }
    /// (Basics) The address that didn't open, while its card stands over the page before: WebKit is back at that page's
    /// address by then, and a typo couldn't be corrected. Not while something else of that page stands there in place of the card.
    var failedURL: URL? {
        guard let failed = failedLoad?.failingURL, failed != url else { return nil }
        return failed
    }
    /// The failure whose card is what one sees of the tab.
    private var failedLoad: NavigationFailure? {
        guard pendingPrompt == nil, httpAuthPrompt == nil, !isCrashed, let failure = navigationFailure, failure.isOfALoad else { return nil }
        return failure
    }
    /// (Basics) Back leaves the card of a failed address for the page under it. WebKit's Back is about the page before that one.
    var isBackToPageUnderFailure: Bool { failedURL != nil && currentItemURL != nil }
    var offersBack: Bool { canGoBack || isBackToPageUnderFailure }
    /// The icon of the site the chrome names.
    var shownIcon: NSImage? { failedURL == nil ? favicon : nil }
    /// (Basics) A PDF or a file from this Mac without a title of its own: the file's name.
    var fileName: String?
    /// The page looks like an article (reader mode button enabled).
    var isReaderAvailable = false
    /// (M14) The page's RSS / Atom feed address (from its `<link rel="alternate">`), if it advertises a valid one.
    var discoveredFeedURL: URL?
    /// (M9) The site's icon (32 and 64 px), nil until one is known; views fall back to the letter badge.
    var favicon: NSImage?
    /// (M15a) This page was reopened in another profile (see `ProfileMoveNotice`).
    var profileMoveNotice: ProfileMoveNotice?
    /// (M12c) "Save password for …?" after a login form was submitted. Belongs to the tab, not the page: it
    /// stays across the navigation that follows the submit until it is answered (or the tab closes).
    var passwordOffer: PasswordSaveOffer?
    /// (M12c) Saved logins offered for the focused login field (the pane shows them under the field).
    var passwordSuggestions: PasswordSuggestions?
    /// (M12f) "Save this address?" after a form with an address was submitted (belongs to the tab, like
    /// `passwordOffer`).
    var addressOffer: AddressSaveOffer?
    /// (M12f) Saved addresses offered for the focused address field.
    var addressSuggestions: AddressSuggestions?
    /// (M18) Set while an agent session drives this tab (Agents/Sessions only; nil on every other tab). See
    /// `AgentControlState` and docs/features/m18-agents-groundwork.md for what it changes.
    var agentControl: AgentControlState?
    /// (M18 review round 2026-12-11, #1696) Until when an agent session keeps this tab awake (`.distantFuture` while a
    /// call runs on it or it is the session's current tab; a short grace after that; nil = no hold). Read by
    /// `agentAllowsSleep(now:)`; not observed (nothing draws it).
    @ObservationIgnored var agentAwakeUntil: Date?
    /// (M12d) The page's language (normalised: "fr", "zh-Hant"), from `<html lang>` or NLLanguageRecognizer once the
    /// page has loaded; nil until known (and for pages with too little text to tell).
    var pageLanguage: String?
    /// (M12d) Whether the page is translated, being translated, or failed, and what the translate card says.
    var translation = PageTranslationState()

    /// (M13a) Whether the page is making sound now: WebKit's own flag where it has one, else the page script's
    /// report of unmuted media playing (main frame only). A muted tab is never audible.
    var isAudible: Bool {
        if isAudioMuted { return false }
        if reportsPlayingAudio { return isPlayingAudio }
        return media.map { $0.isPlaying && !$0.isMuted } ?? false
    }

    /// (AI extras, Tidy Tab Titles) A shorter title for the chrome, shown only while the page's own title is still
    /// `source`, so a fresh page title wins as soon as it arrives; or the name the person gave the tab, which stays. Set and saved by `Features/AIExtras`; the engine
    /// never writes it, and `title` (history, saved sidebar title) always stays the page's real title.
    var titleOverride: TabTitleOverride?

    var displayTitle: String {
        if failedURL != nil, titleOverride?.isName != true { return displayHost.isEmpty ? "New Tab" : displayHost }
        return pageTitle
    }

    /// The name of the page in front (see `pageURL`).
    var pageTitle: String {
        if let titleOverride, titleOverride.isShown(over: title) { return titleOverride.title }
        if !title.isEmpty { return title }
        if let fileName { return fileName }
        return pageHost.isEmpty ? "New Tab" : pageHost
    }

    /// What the address pill shows: the host in its ASCII (punycode) form, never Unicode, so a homograph
    /// like "аpple.com" (Cyrillic а) reads "xn--pple-43d.com" and can't pass for the real site. User name and
    /// password in the URL are never shown. URLs without a host (data:, blob:, about:) show a short excerpt.
    var displayHost: String { URLDisplay.host(of: shownURL) }
    var security: Security {
        if let failedLoad { return failedLoad.isCertificateFailure ? .notSecure : .none }
        return switch shownURL?.scheme?.lowercased() {
        case "https": hasOnlySecureContent && !usesCertificateException ? .secure : .notSecure
        case "http": .notSecure
        default: .none
        }
    }
}

/// (AI extras, Tidy Tab Titles) A display title that replaces `TabWebState.title` in the chrome while the page's
/// title still equals `source`, or always when it is the name the person gave the tab (Rename Tab…).
nonisolated struct TabTitleOverride: Equatable, Sendable {
    var title: String
    var source: String
    var isName = false

    static func name(_ name: String) -> TabTitleOverride { .init(title: name, source: "", isName: true) }

    func isShown(over pageTitle: String) -> Bool { !title.isEmpty && (isName || source == pageTitle) }
}
