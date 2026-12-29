//
//  PageLook.swift
//  Aere Browser
//
//  Web pages follow Aere's own look, System, Light or Dark (Settings ▸ Appearance), also those made in only one of the
//  two. docs/features/page-look.md has the research, what was measured and what isn't covered.
//
//  Which look a page gets (`wanted`): the site's own answer (`site_settings.force_dark`: 1 dark, 0 light; "Dark
//  Appearance for This Site"), else Aere's look while "Websites match" is on. nil: the page is left as it is. Sites on
//  this Mac (localhost) are left alone too: whoever makes a page wants to see their own colours. An answer still counts,
//  also on a page that asks to stay as it is ("only light"), which nothing else changes.
//
//  How, in this order:
//  1. The web view's appearance: a site with both looks shows the right one (`prefers-color-scheme`).
//  2. Dark, macOS 27.3 on: WebKit's Adaptive Dark Mode, the engine behind Safari's. It leaves pages that are dark
//     already alone and only ever darkens. `PageLookScript` helps it with blue links it leaves too dark to read.
//  3. Light, and dark on an older macOS: `PageLookScript`, on WebKit's colour filter (Mail's dark mode). Both work while
//     WebKit draws: no second picture of the page, nothing for the page's own styles to notice, photos stay as they are.
//  Every change is live, without a reload.
//

import AppKit
import Foundation
import ObjectiveC
import WebKit

/// Aere's look, Settings ▸ Appearance.
nonisolated enum AereLook: String, CaseIterable, Sendable {
    case system, light, dark

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

extension AereSettings {
    static let lookKey = "aere.look"
    static let websitesMatchLookKey = "aere.look.websitesMatch"

    var look: AereLook {
        get { defaults.string(forKey: Self.lookKey).flatMap(AereLook.init(rawValue:)) ?? .system }
        set {
            defaults.set(newValue.rawValue, forKey: Self.lookKey)
            AereAppController.applyAppearance(AereLaunchOptions.current.interfaceStyle)
        }
    }

    /// Websites made in only one look are shown in Aere's. Default on.
    var websitesMatchLook: Bool {
        get { defaults.object(forKey: Self.websitesMatchLookKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.websitesMatchLookKey); PrivacySiteSettings.globalDidChange() }
    }
}

@MainActor
enum PageLook {
    enum Look: String {
        case light, dark
        var appearance: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
    }

    /// Shown behind a page that turns dark until it is there, so the wait isn't white.
    static let underPageColor = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.07, alpha: 1)

    final class State {
        /// Whether the next document is matched (set at each main-frame navigation decision).
        var bake = false
        /// Whether that is the person's own answer for the site.
        var isChosen = false
        /// The page on screen asks to be in this look only ("only light"), and is until the person chooses the other. With its
        /// site: the tab's address may be the next page's already.
        var keeps: (look: Look, site: String)?
        /// It is to stay light, so Adaptive Dark Mode is off for the whole tab, and nothing is there for the script to help with
        /// in its frames.
        var framesRest = false
        /// Counts navigation decisions (a cancelled one only restores the look if no newer decision came).
        var generation = 0
        /// A back / forward navigation: the page may come from the history cache with the script state it had when it
        /// was left, so the current answer is sent to it once it commits.
        var reconcileOnCommit = false
        /// Adaptive Dark Mode was switched while the tab had pages: those in its history cache still have the look they
        /// were left in.
        var switchedAdaptive = false
        var originalBackground: NSColor?
        weak var coveredWeb: WKWebView?
        /// The page's own frames, which said hello (a script can't reach a frame of another site by itself).
        var frames: [WKFrameInfo] = []
    }

    private static var stateKey = 0

    static func state(of tab: WebKitTab) -> State {
        if let state = objc_getAssociatedObject(tab, &stateKey) as? State { return state }
        let state = State()
        objc_setAssociatedObject(tab, &stateKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    // MARK: Which look

    /// Aere's own look now.
    static var appLook: Look { AereTheme.Swatch.isDark(NSApp.effectiveAppearance) ? .dark : .light }

    /// Tests: their pages are all on this Mac.
    static var includesLocalSites = false

    nonisolated static func isLocal(_ url: URL?) -> Bool {
        guard let host = url?.host()?.lowercased() else { return false }
        return host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "0.0.0.0"
            || host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) == "::1"
    }

    /// The look of a site without an answer; nil: as its makers drew it.
    static func standard(for url: URL?) -> Look? {
        guard PrivacySiteSettings.siteKey(for: url) != nil, AereSettings.shared.websitesMatchLook,
              includesLocalSites || !isLocal(url) else { return nil }
        return appLook
    }

    static func answer(_ tab: WebKitTab, url: URL?) -> Look? {
        PrivacySiteSettings.current?.value(.forceDark, profile: tab.profile, url: url)?.flag.map { $0 ? .dark : .light }
    }

    static func wanted(_ tab: WebKitTab, url: URL?) -> Look? { answer(tab, url: url) ?? standard(for: url) }

    // MARK: Navigation

    /// Main-frame navigation decision: bakes the destination's answer for the script rebuild that follows and gives the
    /// web view its look before the new page starts to load. An address that isn't a website's (a file, an extension's
    /// page) switches everything off. `loadsPage`: false for a jump within the page, which nothing would uncover.
    static func prepare(_ tab: WebKitTab, destination url: URL?, isHistoryNavigation: Bool = false, loadsPage: Bool = true) {
        let state = state(of: tab)
        state.generation &+= 1
        state.reconcileOnCommit = isHistoryNavigation
        apply(to: tab, url: url)
        guard isDark(tab, url: url) else { return uncover(tab) }
        if loadsPage { cover(tab) }
    }

    /// (QA) A decision that never commits (a download, a cancelled or failed load) leaves the page on screen: its own
    /// answer is applied again, so the web view's look and the next script rebuild's bake are not the destination's.
    static func restoreCurrentPage(_ tab: WebKitTab) {
        guard let web = tab.webView else { return }
        state(of: tab).reconcileOnCommit = false
        apply(to: tab, url: web.url)
        uncover(tab)
    }

    /// A load ended (failed, or became a download) without a new page: restores the look once nothing else is loading
    /// (a failure reported because a newer navigation took over must not undo that navigation's look).
    static func navigationEndedWithoutCommit(_ tab: WebKitTab) {
        DispatchQueue.main.async { [weak tab] in
            guard let tab, !tab.isClosed, let web = tab.webView, !web.isLoading else { return }
            restoreCurrentPage(tab)
        }
    }

    /// A back / forward page committed: it may be the cached page with the script state it was left in.
    static func didCommit(_ tab: WebKitTab) {
        let state = state(of: tab)
        state.frames = []
        // Another page of the same site most likely asks for the same, and soon says so itself.
        if keeps(tab, url: tab.webView?.url) == nil { state.keeps = nil }
        applyAdaptive(to: tab, url: tab.webView?.url)
        guard state.reconcileOnCommit else { return }
        state.reconcileOnCommit = false
        tab.callInAereWorld(source(for: state))
        // WebKit draws a cached page again only when the switch changes while it is on screen.
        guard hasAdaptiveDarkMode, state.switchedAdaptive, let web = tab.webView else { return }
        let preferences = web.configuration.preferences, on = wantsAdaptive(tab, url: web.url)
        set(adaptiveDarkMode, !on, in: preferences)
        set(adaptiveDarkMode, on, in: preferences)
    }

    private static func source(for state: State, inFrame: Bool = false) -> String {
        PageLookScript.source(on: state.bake && !(inFrame && state.framesRest), isChosen: state.isChosen, makesDark: !hasAdaptiveDarkMode)
    }

    /// From the page's script: its page `keeps` a look, or a frame has loaded (or came back with its page from the
    /// history), with the script `on` or not.
    static func heard(_ news: [String: Any], in frame: WKFrameInfo, of tab: WebKitTab) {
        if let keeps = news["keeps"] as? String {
            guard frame.isMainFrame else { return }
            // (Not its origin: a page its server puts in a sandbox has none.)
            let url = frame.request.url, site = PrivacySiteSettings.siteKey(for: url), state = state(of: tab), rested = state.framesRest
            state.keeps = Look(rawValue: keeps).flatMap { look in site.map { (look: look, site: $0) } }
            applyAdaptive(to: tab, url: url)
            if state.framesRest != rested { for each in state.frames { run(in: each, of: tab) } }
            // (The next page may be on its way already.)
            if site == PrivacySiteSettings.siteKey(for: address(of: tab)), !isDark(tab, url: url) { uncover(tab) }
        } else if let on = news["on"] as? Bool {
            frameSaidHello(tab, frame: frame, on: on, isChosen: news["chosen"] as? Bool ?? false)
        }
    }

    private static func frameSaidHello(_ tab: WebKitTab, frame: WKFrameInfo, on: Bool, isChosen: Bool) {
        let state = state(of: tab)
        // A frame that loads again and again (an ad) is here each time: the oldest go first.
        if state.frames.count >= 300 { state.frames.removeFirst() }
        state.frames.append(frame)
        let isOn = state.bake && !state.framesRest
        if on != isOn || isChosen != (isOn && state.isChosen) { run(in: frame, of: tab) }
    }

    private static func run(in frame: WKFrameInfo, of tab: WebKitTab) {
        tab.webView?.callAsyncJavaScript(source(for: state(of: tab), inFrame: true), in: frame, in: AerePageScript.world) { [weak tab] result in
            // The frame is gone.
            guard case .failure = result else { return }
            MainActor.assumeIsolated { if let tab { state(of: tab).frames.removeAll { $0 === frame } } }
        }
    }

    /// The page is there: what it doesn't paint shows WebKit's own ground again.
    static func didFinish(_ tab: WebKitTab) { uncover(tab) }

    /// The settings, the site's answer or the Mac's look changed: the page on screen follows, live.
    static func refresh(_ tab: WebKitTab) {
        guard let web = tab.webView, PrivacySiteSettings.siteKey(for: web.url ?? tab.state.url) != nil else { return }
        let state = state(of: tab), before = (state.bake, state.isChosen)
        apply(to: tab, url: web.url ?? tab.state.url)
        // A page that was never matched has nothing to switch off.
        if state.bake || before.0 {
            tab.callInAereWorld(source(for: state))
            for frame in state.frames { run(in: frame, of: tab) }
        }
        if before != (state.bake, state.isChosen) { tab.rebuildPageFeatureScripts() }
    }

    /// Adds the document-start script (`url`: the first page of a new web view, else what the last decision baked).
    static func addScript(in controller: WKUserContentController, for tab: WebKitTab, url: URL? = nil) {
        let on = url.map { wanted(tab, url: $0) != nil } ?? state(of: tab).bake
        let isChosen = url.map { answer(tab, url: $0) != nil } ?? state(of: tab).isChosen
        controller.addUserScript(WKUserScript(source: PageLookScript.source(on: on, isChosen: isChosen, makesDark: !hasAdaptiveDarkMode),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: false, in: AerePageScript.world))
    }

    // MARK: Applying

    private static func apply(to tab: WebKitTab, url: URL?) {
        let answer = answer(tab, url: url), look = answer ?? standard(for: url), state = state(of: tab)
        (state.bake, state.isChosen) = (look != nil, answer != nil)
        guard let web = tab.webView else { return }
        // Only an answer needs an appearance of its own: the others have Aere's already, and follow it.
        web.appearance = answer?.appearance
        set(colorFilter, look != nil, in: web.configuration.preferences)
        applyAdaptive(to: tab, url: url)
    }

    /// Not for a page that is to stay light: WebKit leaves the colours of one that says "only light" alone, but not its own
    /// under them (the ground, words and buttons without a colour), so its words would be white on white.
    private static func wantsAdaptive(_ tab: WebKitTab, url: URL?) -> Bool {
        hasAdaptiveDarkMode && wanted(tab, url: url) == .dark && isDark(tab, url: url)
    }

    private static func applyAdaptive(to tab: WebKitTab, url: URL?) {
        guard let web = tab.webView else { return }
        let state = state(of: tab), adaptive = wantsAdaptive(tab, url: url)
        // The page on the screen stays light until the next one, of another site, is there.
        if adaptive, state.keeps?.look == .light, keeps(tab, url: url) == nil { return }
        state.framesRest = hasAdaptiveDarkMode && !adaptive && wanted(tab, url: url) == .dark
        if web.url != nil, WebKitTabEngine.isFeatureOn(adaptiveDarkMode, in: web.configuration.preferences) == !adaptive { state.switchedAdaptive = true }
        set(adaptiveDarkMode, adaptive, in: web.configuration.preferences)
    }

    private static func set(_ feature: NSObject?, _ on: Bool, in preferences: WKPreferences) {
        if WebKitTabEngine.isFeatureOn(feature, in: preferences) != on { WebKitTabEngine.setFeature(feature, on, in: preferences) }
    }

    /// A page's own window or tab gets its opener's configuration, and with it the very same preferences: switches of its
    /// own, or one page would change the look of the other.
    static func separatePreferences(of configuration: WKWebViewConfiguration) {
        guard let preferences = (configuration.preferences as AnyObject as? NSCopying)?.copy(with: nil) as? WKPreferences else { return }
        configuration.preferences = preferences
    }

    private static func cover(_ tab: WebKitTab) {
        guard let web = tab.webView else { return }
        let state = state(of: tab)
        if state.coveredWeb !== web {
            state.originalBackground = web.restingBackground
            state.coveredWeb = web
        }
        web.restingBackground = underPageColor
    }

    /// Its page turns dark and isn't there yet.
    static func waitsDark(_ tab: WebKitTab) -> Bool { tab.webView.map { state(of: tab).coveredWeb === $0 } ?? false }

    private static func uncover(_ tab: WebKitTab) {
        let state = state(of: tab)
        guard let web = tab.webView, state.coveredWeb === web else { return }
        web.restingBackground = state.originalBackground
        state.coveredWeb = nil
    }

    /// WebKit's feature switches (`_features`), by their keys.
    private static let colorFilter = WebKitTabEngine.webKitFeature("ColorFilterEnabled")
    private static let adaptiveDarkMode = WebKitTabEngine.webKitFeature("AXCustomColorModeEnabled")

    /// Safari's Adaptive Dark Mode came with macOS 27.3; before it the switch may be there and do nothing. (Tests turn it
    /// off to see what an older macOS gets.)
    static var hasAdaptiveDarkMode: Bool = {
        guard #available(macOS 27.3, *) else { return false }
        return adaptiveDarkMode != nil
    }()

    // MARK: Entry points (View menu and Command Bar "Dark Appearance for This Site")

    static func tab(in window: BrowserWindowController) -> WebKitTab? {
        guard let tab = window.selectedTab as? WebKitTab,
              PrivacySiteSettings.siteKey(for: tab.webView?.url ?? tab.state.url) != nil else { return nil }
        return tab
    }

    /// Whether the selected tab's site is shown dark (nil: no web page selected, the menu item is disabled).
    static func isDark(in window: BrowserWindowController) -> Bool? {
        tab(in: window).map { isDark($0, url: address(of: $0)) }
    }

    private static func address(of tab: WebKitTab) -> URL? { tab.webView?.url ?? tab.state.url }

    /// What the tab's page at `url` insists on.
    private static func keeps(_ tab: WebKitTab, url: URL?) -> Look? {
        state(of: tab).keeps.flatMap { $0.site == PrivacySiteSettings.siteKey(for: url) ? $0.look : nil }
    }

    /// Whether `url` is shown dark in the tab: by the site's answer, else by what the page itself insists on, else as Aere is.
    static func isDark(_ tab: WebKitTab, url: URL?) -> Bool {
        (answer(tab, url: url) ?? keeps(tab, url: url) ?? standard(for: url)) == .dark
    }

    /// The person's answer for the site of `url`. What the tab's page has without one isn't kept as an answer.
    static func choose(dark: Bool, for tab: WebKitTab, url: URL?) {
        guard let settings = PrivacySiteSettings.current else { return }
        guard let look = keeps(tab, url: url), let site = PrivacySiteSettings.siteKey(for: url) else {
            return settings.setFlag(dark, .forceDark, profile: tab.profile, url: url)
        }
        settings.set(dark == (look == .dark) ? nil : .flag(dark), .forceDark, profileID: tab.profile.id, site: site, isIncognito: tab.profile.isIncognito)
    }

    /// Turns the selected tab's site to the other look; false when no web page is selected.
    @discardableResult
    static func toggle(in window: BrowserWindowController) -> Bool {
        guard let tab = tab(in: window), PrivacySiteSettings.current != nil else { return false }
        let url = address(of: tab)
        choose(dark: !isDark(tab, url: url), for: tab, url: url)
        return true
    }
}
