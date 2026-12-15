//
//  AppSignInWindowController.swift
//  Aere Browser
//
//  Sign-in Slip (2026-12-14): the small window an app's sign-in opens in. A paper slip with a plain title ("Signing in
//  to <site>", the site on screen now), the page's site with a lock (read like the address pill: the page on screen,
//  never a pending address), which app was in front when it opened ("Started while Slack was in front. Aere can't tell
//  which app asked": macOS doesn't say, so the slip never claims it), a Cancel button, and the page itself. No "Visit
//  anyway" past a bad certificate in a slip or its pop-ups (nightly 2026-12-15, SEC-W1). It has one tab of its own (no sidebar
//  row, no history entries, never agent-controlled) on the person's normal profile, or on a non-persistent store when
//  the app asked for a private sign-in.
//
//  The sign-in ends in exactly one of these ways, each answering the app once (`AppSignInFinish`):
//    • the page (any main-frame navigation: link, script, form, server redirect, a pop-up's first address) reaches the
//      app's callback address → the app gets that whole address, the slip closes;
//    • Cancel, ⌘W or closing the window → the app gets "cancelled" (`.canceledLogin`). Esc is left to the page (a site's
//      menu, an autofill list, stopping a load), never a way out;
//    • the app (or macOS) cancels the request → the slip closes.
//
//  Pop-ups a sign-in page opens (Google's or Apple's own sign-in windows, which talk back through `window.opener`) open
//  as small windows of the slip, with the page that opened them; the callback is watched in them too. They close with
//  the slip.
//

import AppKit
import Foundation

/// The slip's window. A panel so it doesn't become the main window over the person's browser windows.
final class AppSignInPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// NSPanel closes itself on Esc (`cancelOperation`); a sign-in leaves Esc to the page and never ends on it.
    override func cancelOperation(_ sender: Any?) {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class AppSignInWindowController: NSWindowController, NSWindowDelegate, TabHost {
    let request: AppSignInRequesting
    let appName: String?
    let workspace: Workspace
    let tab: BrowserTabHandle
    /// The profile the slip's tab uses (a throwaway private one for a private sign-in).
    let profile: TabProfile
    let finish: AppSignInFinish
    private let isTesting: Bool
    private let rootView = AppSignInRootView(isPopup: false)
    private var binding: ObservationLoop?
    /// Pop-up windows the sign-in page opened, oldest first.
    private(set) var popups: [AppSignInPopupController] = []
    private var isClosing = false

    var requestID: UUID { request.requestID }
    var isPrivate: Bool { request.shouldUseEphemeralSession }

    var onFinish: ((AppSignInWindowController, AppSignInFinish.Outcome) -> Void)?
    var onClose: ((AppSignInWindowController) -> Void)?

    /// The plain title: the site on screen (nightly 2026-12-15, SEC-W3: it follows the page, so a redirect elsewhere
    /// can't keep the first site's name).
    static func title(host: String) -> String {
        host.isEmpty ? "Signing in for an app" : "Signing in to \(host)"
    }

    /// The hint under the title: the app that was in front when the request came (nil: none, or Aere itself). macOS
    /// doesn't say which app asked, and a background app can start a sign-in while another is in front, so (nightly
    /// 2026-12-15, SEC-W3) the hint says so rather than reading as "this app is asking".
    static func appHint(appName: String?) -> String? {
        guard let appName else { return nil }
        let name = PageText.singleLine(appName, limit: 60)
        return name.isEmpty ? nil : "Started while \(name) was in front. Aere can't tell which app asked."
    }

    /// What the site row and lock show, read like the address pill (nightly 2026-12-15, SEC-W2): the page on screen
    /// (`shownURL`), never an address a page started loading that hasn't arrived, and the lock from the tab's security
    /// (a certificate exception or mixed content is "not secure") once a page is on screen. No lock over a failure card
    /// (a bad certificate, an unreachable site).
    static func siteRow(state: TabWebState, fallback: URL?) -> (url: URL?, isSecure: Bool) {
        let shown = state.shownURL ?? fallback
        if state.navigationFailure != nil { return (shown, false) }
        let onScreen = state.currentItemURL != nil
        return (shown, onScreen ? state.security == .secure : shown?.scheme?.lowercased() == "https")
    }

    /// A pop-up's title: never the page's own title (a page could call itself "Signing in to accounts.google.com" in
    /// Aere's chrome), only the site on screen (nightly 2026-12-15, SEC-W3).
    static func popupTitle(host: String) -> String {
        host.isEmpty ? "Sign-in window" : "Sign-in window: \(host)"
    }

    init(request: AppSignInRequesting, appName: String?, workspace: Workspace, space: Space, options: AereLaunchOptions) {
        self.request = request
        self.appName = appName
        self.workspace = workspace
        self.finish = AppSignInFinish(request)
        isTesting = options.isXCTestHost
        if request.shouldUseEphemeralSession {
            // Its own non-persistent store (the engine makes one per profile id), released when the slip closes.
            profile = TabProfile(id: UUID(), dataStoreID: nil, isIncognito: true)
        } else {
            profile = workspace.profile(space.profileID)?.tabProfile
                ?? TabProfile(id: space.profileID, dataStoreID: nil, isIncognito: false)
        }
        tab = workspace.engine.makeTab(id: UUID(), profile: profile, spaceID: space.id, url: nil, title: "",
                                       interactionState: nil, load: false)

        let panel = AppSignInPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
                                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier("aere.appSignInWindow")
        panel.setAccessibilityIdentifier("aere.appSignInWindow")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isRestorable = false
        panel.minSize = NSSize(width: 400, height: 420)
        panel.backgroundColor = AereTheme.Swatch.paper.nsColor
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(kind)?.isHidden = true
        }
        if options.isXCTestHost { panel.animationBehavior = .none }
        panel.contentView = rootView
        super.init(window: panel)
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.cancelByPerson() }
        tab.host = self

        let host = URLDisplay.host(of: request.url)
        let title = Self.title(host: host)
        panel.title = title
        rootView.titleLabel.stringValue = title
        rootView.appHint = Self.appHint(appName: appName)
        rootView.isPrivate = request.shouldUseEphemeralSession
        rootView.cancelButton.target = self
        rootView.cancelButton.action = #selector(cancelAction)
        rootView.pane.show(tab: tab)

        if let webTab = tab as? WebKitTab {
            webTab.opensNewWindowsInPlace = false
            webTab.mainFrameAddressTaker = { [weak self] url in self?.take(url) ?? false }
            webTab.load(request.url, fromExtension: false, headers: AppSignInHeaders.allowed(request.additionalHeaderFields))
        } else {
            tab.load(request.url)
        }

        binding = ObservationLoop { [weak self] in
            guard let self else { return }
            let row = Self.siteRow(state: self.tab.state, fallback: self.request.url)
            let host = URLDisplay.host(of: row.url)
            let title = Self.title(host: host)
            if self.rootView.titleLabel.stringValue != title {
                self.rootView.titleLabel.stringValue = title
                self.window?.title = title
            }
            self.rootView.siteLabel.stringValue = host
            self.rootView.isSecure = row.isSecure
            self.rootView.needsLayout = true
            self.rootView.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the slip in front (under the test host: behind everything, Aere never activated).
    func present(cascadingFrom previous: NSWindow?) {
        guard let window else { return }
        if let previous {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: previous.frame.minX, y: previous.frame.maxY)))
        } else {
            window.center()
        }
        if isTesting {
            window.orderBack(nil)
            if NSApp.isActive { NSApp.deactivate() }
        } else {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(tab.contentView)
        }
    }

    // MARK: Ways out

    /// Every main-frame address of the slip's pages comes here first. True = don't load it.
    func take(_ url: URL) -> Bool {
        if finish.isFinished { return true }
        guard request.callback.matches(url) else { return false }
        if finish.complete(with: url), let outcome = finish.outcome { onFinish?(self, outcome) }
        // Not inside WebKit's callback: the decision is answered first, then the window goes.
        DispatchQueue.main.async { [weak self] in self?.window?.close() }
        return true
    }

    @objc private func cancelAction() { cancelByPerson() }

    /// Cancel, ⌘W or the window closing.
    func cancelByPerson() {
        if let outcome = finish.cancelAndReport() { onFinish?(self, outcome) }
        window?.close()
    }

    /// The app or macOS cancelled the request: close without asking anything.
    func cancelFromSystem() {
        if let outcome = finish.cancelAndReport() { onFinish?(self, outcome) }
        window?.close()
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard !isClosing else { return }
        isClosing = true
        if let outcome = finish.cancelAndReport() { onFinish?(self, outcome) }
        binding?.cancel()
        binding = nil
        for popup in popups { popup.closeWithSlip() }
        popups.removeAll()
        (tab as? WebKitTab)?.mainFrameAddressTaker = nil
        rootView.pane.detachAll()
        tab.close()
        // A private sign-in's store goes with it: nothing it collected outlives the slip.
        if profile.isIncognito { workspace.engine.releaseProfile(profile.id) }
        onClose?(self)
    }

    // MARK: TabHost (pages of the slip and its pop-ups)

    func tab(_ tab: BrowserTabHandle, didOpen newTab: BrowserTabHandle, inBackground: Bool) {
        guard !isClosing, !finish.isFinished else { return newTab.close() }
        // A ⌘-click from a sign-in page has nowhere to go but a pop-up of its own too.
        newTab.host = self
        (newTab as? WebKitTab)?.mainFrameAddressTaker = { [weak self] url in self?.take(url) ?? false }
        let popup = AppSignInPopupController(tab: newTab, isTesting: isTesting)
        popup.onClose = { [weak self] closed in self?.popups.removeAll { $0 === closed } }
        popups.append(popup)
        if newTab.state.url == nil, newTab.isLoaded == false { newTab.wake() }
        popup.present(over: window)
    }

    func tabDidRequestClose(_ tab: BrowserTabHandle) {
        // A pop-up closing itself (window.close() after it signed in) closes only that pop-up; the slip's own page
        // closing itself cancels the sign-in.
        if let popup = popups.first(where: { $0.tab === tab }) {
            popup.window?.close()
        } else if tab === self.tab {
            cancelByPerson()
        }
    }

    func tabDidFinishNavigation(_ tab: BrowserTabHandle) {}
    func tabDidChangeTitle(_ tab: BrowserTabHandle) {}
    /// ⇧-click: no Peek over a sign-in; the link opens in place.
    func tab(_ tab: BrowserTabHandle, didRequestPeek url: URL) { tab.load(url) }

    func tab(_ tab: BrowserTabHandle, rememberedDecisionFor permission: SitePermission, origin: String) -> Bool? { nil }
}

/// A pop-up window of a sign-in page: its site and a Close button over the page.
@MainActor
final class AppSignInPopupController: NSWindowController, NSWindowDelegate {
    let tab: BrowserTabHandle
    private let isTesting: Bool
    private let rootView = AppSignInRootView(isPopup: true)
    private var binding: ObservationLoop?
    private var closedWithSlip = false
    var onClose: ((AppSignInPopupController) -> Void)?

    init(tab: BrowserTabHandle, isTesting: Bool) {
        self.tab = tab
        self.isTesting = isTesting
        let panel = AppSignInPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600),
                                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier("aere.appSignInPopup")
        panel.setAccessibilityIdentifier("aere.appSignInPopup")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isRestorable = false
        panel.minSize = NSSize(width: 360, height: 360)
        panel.backgroundColor = AereTheme.Swatch.paper.nsColor
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(kind)?.isHidden = true
        }
        if isTesting { panel.animationBehavior = .none }
        panel.contentView = rootView
        super.init(window: panel)
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.window?.close() }
        rootView.appHint = nil
        rootView.cancelButton.target = self
        rootView.cancelButton.action = #selector(closeAction)
        rootView.pane.show(tab: tab)
        binding = ObservationLoop { [weak self] in
            guard let self else { return }
            let row = AppSignInWindowController.siteRow(state: self.tab.state, fallback: nil)
            let host = URLDisplay.host(of: row.url)
            let title = AppSignInWindowController.popupTitle(host: host)
            self.rootView.titleLabel.stringValue = title
            self.window?.title = title
            self.rootView.siteLabel.stringValue = host
            self.rootView.isSecure = row.isSecure
            self.rootView.needsLayout = true
            self.rootView.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func present(over parent: NSWindow?) {
        guard let window else { return }
        if let parent {
            window.setFrameTopLeftPoint(NSPoint(x: parent.frame.minX + 36, y: parent.frame.maxY - 36))
        } else {
            window.center()
        }
        if isTesting {
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func closeAction() { window?.close() }

    /// The slip closed: the pop-up goes with it.
    func closeWithSlip() {
        closedWithSlip = true
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        binding?.cancel()
        binding = nil
        (tab as? WebKitTab)?.mainFrameAddressTaker = nil
        rootView.pane.detachAll()
        tab.close()
        if !closedWithSlip { onClose?(self) }
    }
}

/// Paper, the title, the site row (lock + host, "Private" when the app asked for a private sign-in), Cancel, and the
/// page card.
final class AppSignInRootView: ScribbleDrawnView {
    let titleLabel = ScribbleLabels.title("", size: 17)
    let siteLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    let privateLabel = ScribbleLabels.body("Private sign-in: no cookies or site data are kept", size: 11, swatch: .inkSecondary)
    let hintLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    var appHint: String? {
        didSet {
            hintLabel.stringValue = appHint ?? ""
            hintLabel.isHidden = appHint == nil
            needsLayout = true
        }
    }
    let lockIcon = GlyphView(glyph: .lock)
    let cancelButton: ScribbleNSButton
    let pane = TabPaneView()
    let isPopup: Bool
    var isPrivate = false { didSet { privateLabel.isHidden = !isPrivate; needsLayout = true } }
    var isSecure = true {
        didSet {
            lockIcon.glyph = isSecure ? .lock : .openLock
            lockIcon.setAccessibilityLabel(isSecure ? "Secure connection" : "Not secure")
        }
    }

    init(isPopup: Bool) {
        self.isPopup = isPopup
        cancelButton = ScribbleNSButton.make(isPopup ? "Close" : "Cancel",
                                             identifier: isPopup ? "aere.appSignInPopupCloseButton" : "aere.appSignInCancelButton",
                                             target: nil, action: nil)
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(isPopup ? "aere.appSignInPopupContent" : "aere.appSignInContent")
        ScribbleLabels.identify(titleLabel, isPopup ? "aere.appSignInPopupTitle" : "aere.appSignInTitle")
        ScribbleLabels.identify(siteLabel, isPopup ? "aere.appSignInPopupSite" : "aere.appSignInSite")
        ScribbleLabels.identify(privateLabel, "aere.appSignInPrivateNote")
        ScribbleLabels.identify(hintLabel, isPopup ? "aere.appSignInPopupHint" : "aere.appSignInAppHint")
        hintLabel.isHidden = true
        ScribbleLabels.identify(lockIcon, "aere.appSignInLock")
        titleLabel.lineBreakMode = .byTruncatingTail
        siteLabel.lineBreakMode = .byTruncatingMiddle
        privateLabel.isHidden = true
        pane.identifier = NSUserInterfaceItemIdentifier(isPopup ? "aere.appSignInPopupPage" : "aere.appSignInPage")
        pane.wantsLayer = true
        pane.layer?.cornerRadius = 6
        pane.layer?.masksToBounds = true
        lockIcon.setAccessibilityElement(true)
        lockIcon.setAccessibilityRole(.image)
        lockIcon.setAccessibilityLabel("Secure connection")
        [titleLabel, siteLabel, hintLabel, privateLabel, lockIcon, cancelButton, pane].forEach(addSubview)
    }

    override init(frame frameRect: NSRect) { fatalError("use init(isPopup:)") }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        let inset: CGFloat = 16, top: CGFloat = 26
        let cancelSize = cancelButton.intrinsicContentSize
        cancelButton.frame = NSRect(x: bounds.width - inset - cancelSize.width, y: top, width: cancelSize.width,
                                    height: cancelSize.height)
        let titleHeight = titleLabel.intrinsicContentSize.height
        titleLabel.frame = NSRect(x: inset, y: top, width: cancelButton.frame.minX - 12 - inset, height: titleHeight)
        let rowY = titleLabel.frame.maxY + 4
        lockIcon.frame = NSRect(x: inset, y: rowY + 1, width: 14, height: 14)
        // The whole row up to Cancel (a body label's intrinsic width can be short of its text: "127.0.…").
        let siteWidth = cancelButton.frame.minX - 12 - lockIcon.frame.maxX - 6
        siteLabel.frame = NSRect(x: lockIcon.frame.maxX + 6, y: rowY, width: max(0, siteWidth), height: 16)
        var pageTop = max(siteLabel.frame.maxY, cancelButton.frame.maxY) + 12
        var noteY = siteLabel.frame.maxY + 4
        for note in [hintLabel, privateLabel] where !note.isHidden {
            note.frame = NSRect(x: inset, y: noteY, width: bounds.width - 2 * inset, height: 15)
            noteY = note.frame.maxY + 2
            pageTop = max(pageTop, note.frame.maxY + 10)
        }
        pane.frame = NSRect(x: inset, y: pageTop, width: bounds.width - 2 * inset - AereTheme.shadowOffset,
                            height: max(0, bounds.height - inset - AereTheme.shadowOffset - pageTop))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleTexture.fillPaper(ctx, rect: dirtyRect, dark: dark, scale: window?.backingScaleFactor ?? 2)
        ScribbleCardPainter.drawCard(ctx, rect: pane.frame.insetBy(dx: -1, dy: -1), seed: AereTheme.seed(for: "appSignIn"),
                                     dark: dark)
    }
}
