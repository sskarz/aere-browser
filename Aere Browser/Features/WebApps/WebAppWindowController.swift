//
//  WebAppWindowController.swift
//  Aere Browser
//
//  (Apps 2026-12-10) A web app's own window (Safari 17 web apps / Chrome "Install as app"): no sidebar, no address
//  field, no Command Bar; a slim Scribble title strip (`aere.webAppTitleStrip`) with the Scribble traffic lights,
//  back / forward / reload and the app's name, painted in the app's theme colour (ink or paper text, whichever has the
//  higher contrast on it). The tab uses the app's profile (its website data store), so signing in once in the browser
//  signs in the app. The window's frame is remembered per app (`aere.webApps.frame.<id>`, clamped to the screens).
//
//  Leaving the scope: a link click outside it opens in the browser (WebAppCenter's click listener, Air Traffic Control
//  first); new-window links in the scope load here, outside it go to the browser; redirects and script navigations stay
//  here (sign-in pages), and the strip then names the host the page is on (`aere.webApp.scopeHost`), as Chrome does.
//
//  Keys in the window: ⌘R reload, ⌘[ / ⌘] back / forward, ⌘W closes the window, ⇧⌘C copies the page address, ⌘+ /
//  ⌘− / ⌘0 zoom; ⌘L opens the page shown in the browser ("Open in Aere"); ⌘T does nothing here (an app window has no
//  tabs); everything else goes to the menus as usual.
//

import AppKit
import Foundation
import SwiftUI
import WebKit

/// The app window: titled (rounded corners, shadow, resizing, full screen) with a hidden title bar.
final class WebAppWindow: NSWindow {
    /// Key presses the window handles itself (before the menus and the focused page).
    var keyHandler: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, keyHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The standard close button is hidden, so the default `performClose` would beep: ⌘W and File ▸ Close Window
    /// close the window directly (asking the delegate first).
    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) == false { return }
        close()
    }

    override func noResponder(for eventSelector: Selector) {
        // An unhandled key beeps through AereSound (counted, not played, under tests).
        if eventSelector == #selector(NSResponder.keyDown(with:)) {
            AereSound.beep()
            return
        }
        super.noResponder(for: eventSelector)
    }
}

@MainActor
final class WebAppWindowController: NSWindowController, NSWindowDelegate, TabHost {
    private(set) var app: WebAppRecord
    let workspace: Workspace
    let tab: BrowserTabHandle
    private let isTesting: Bool
    private let rootView: WebAppRootView
    private var binding: ObservationLoop?
    private var isClosing = false
    var onClose: ((WebAppWindowController) -> Void)?

    /// Keys the window swallowed with nothing to do (⌘T), for tests.
    private(set) var ignoredKeys = 0
    /// Pages handed to the browser with ⌘L.
    private(set) var openedInBrowser: [URL] = []

    static let defaultSize = NSSize(width: 980, height: 720)

    init(app: WebAppRecord, workspace: Workspace, profile: TabProfile, tabID: UUID, options: AereLaunchOptions) {
        self.app = app
        self.workspace = workspace
        isTesting = options.isNonIntrusiveTesting || options.isXCTestHost
        tab = workspace.engine.makeTab(id: tabID, profile: profile, spaceID: nil, url: app.startURL, title: app.name,
                                       interactionState: nil, load: true)
        rootView = WebAppRootView(name: app.name, themeColor: app.themeColor)
        let window = WebAppWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier("aere.webAppWindow")
        window.setAccessibilityIdentifier("aere.webAppWindow")
        window.setAccessibilityValue(app.id.uuidString)
        window.title = app.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 300)
        window.backgroundColor = AereTheme.Swatch.paper.nsColor
        window.tabbingMode = .disallowed
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        if isTesting {
            window.animationBehavior = .none
            window.isRestorable = false
        }
        window.contentView = rootView
        super.init(window: window)
        window.delegate = self
        window.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        tab.host = self
        rootView.pane.show(tab: tab)
        rootView.backButton.target = self
        rootView.backButton.action = #selector(backAction)
        rootView.forwardButton.target = self
        rootView.forwardButton.action = #selector(forwardAction)
        rootView.reloadButton.target = self
        rootView.reloadButton.action = #selector(reloadAction)
        restoreFrame()
        binding = ObservationLoop { [weak self] in
            guard let self else { return }
            let state = self.tab.state
            self.rootView.backButton.isEnabled = state.canGoBack
            self.rootView.forwardButton.isEnabled = state.canGoForward
            self.rootView.setOutsideHost(self.hostOutsideScope(state.url))
            self.window?.title = state.title.isEmpty ? self.app.name : "\(self.app.name) — \(state.title)"
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The host the page is on when it is outside the app's scope (nil inside it).
    func hostOutsideScope(_ url: URL?) -> String? {
        guard let url, WebAppManifestParser.isWeb(url), !WebAppManifestParser.isWithin(url, scope: app.scope) else { return nil }
        return url.host(percentEncoded: false)
    }

    /// Shows the window: in front in the app, behind everything (never activating) under the test host.
    func present() {
        guard let window else { return }
        if isTesting {
            window.orderBack(nil)
            if NSApp.isActive { NSApp.deactivate() }
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    /// The renamed app (name in the strip and the window title).
    func appDidChange(_ record: WebAppRecord) {
        app = record
        rootView.setName(record.name)
        window?.title = record.name
    }

    /// Closes without saving the frame (the app was removed).
    func closeQuietly() {
        isClosing = true
        window?.close()
    }

    var titleStrip: WebAppTitleStripView { rootView.strip }

    // MARK: Frame memory

    private func restoreFrame() {
        guard let window else { return }
        let screens = WindowRestore.currentScreens
        if let saved = AereSettings.shared.defaults.string(forKey: WebAppCenter.frameKey(app.id)) {
            let frame = NSRectFromString(saved)
            if frame.width > 0, frame.height > 0 {
                window.setFrame(screens.isEmpty ? frame : WindowRestore.clamped(frame, screens: screens), display: false)
                return
            }
        }
        window.center()
    }

    private func saveFrame() {
        guard !isClosing, let window, !window.styleMask.contains(.fullScreen) else { return }
        AereSettings.shared.defaults.set(NSStringFromRect(window.frame), forKey: WebAppCenter.frameKey(app.id))
    }

    // MARK: Keys

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let shortcut = BrowserShortcut.match(event) else { return false }
        switch shortcut {
        case .reload: tab.reload()
        case .back: tab.goBack()
        case .forward: tab.goForward()
        case .closeTab, .closeWindow: window?.performClose(nil)
        case .copyURL: copyURL()
        case .zoomIn: tab.pageZoom = min(3, tab.pageZoom + 0.1)
        case .zoomOut: tab.pageZoom = max(0.5, tab.pageZoom - 0.1)
        case .zoomReset: tab.pageZoom = 1
        case .openLocation: openPageInBrowser()
        case .newTab:
            ignoredKeys += 1
        default:
            return false
        }
        return true
    }

    /// ⌘L: the page shown, as a tab in the browser (the app window stays).
    func openPageInBrowser() {
        guard let url = Workspace.pageOnScreenURL(of: tab) ?? tab.state.url, WebAppManifestParser.isWeb(url) else { return }
        openedInBrowser.append(url)
        WebAppCenter.shared.openInBrowser(url, from: app)
    }

    private func copyURL() {
        guard let url = tab.state.url else { return AereSound.beep() }
        URLCopier.copy(url, profile: tab.profile)
    }

    @objc private func backAction() { tab.goBack() }
    @objc private func forwardAction() { tab.goForward() }
    @objc private func reloadAction() { tab.reload() }

    // MARK: NSWindowDelegate

    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) {
        if window?.inLiveResize != true { saveFrame() }
    }

    func windowWillClose(_ notification: Notification) {
        saveFrame()
        isClosing = true
        binding?.cancel()
        binding = nil
        rootView.pane.detachAll()
        tab.close()
        onClose?(self)
    }

    // MARK: TabHost (the tab has no sidebar item)

    func tab(_ tab: BrowserTabHandle, didOpen newTab: BrowserTabHandle, inBackground: Bool) {
        // A script popup: once WebKit has given it an address, it loads here (in the scope) or in the browser.
        let app = self.app
        func settle(_ attempt: Int) {
            let url = (newTab as? WebKitTab)?.webView?.url ?? newTab.state.url
            if let url, WebAppManifestParser.isWeb(url) {
                newTab.close()
                if WebAppManifestParser.isWithin(url, scope: app.scope) {
                    self.tab.load(url)
                } else {
                    WebAppCenter.shared.openInBrowser(url, from: app)
                }
            } else if attempt < 10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { settle(attempt + 1) }
            } else {
                newTab.close()
            }
        }
        settle(0)
    }

    /// target=_blank and ⌘-click links: in the scope they load here, outside it they go to the browser.
    func tab(_ tab: BrowserTabHandle, routesNewTabLinkTo url: URL) -> Bool {
        guard WebAppManifestParser.isWeb(url) else { return false }
        if WebAppManifestParser.isWithin(url, scope: app.scope) {
            self.tab.load(url)
        } else {
            WebAppCenter.shared.openInBrowser(url, from: app)
        }
        return true
    }

    func tabDidRequestClose(_ tab: BrowserTabHandle) { window?.close() }
    func tabDidFinishNavigation(_ tab: BrowserTabHandle) {}
    func tabDidChangeTitle(_ tab: BrowserTabHandle) {}
    /// ⇧-click (Peek) has no card here: the link opens in the browser.
    func tab(_ tab: BrowserTabHandle, didRequestPeek url: URL) { WebAppCenter.shared.openInBrowser(url, from: app) }

    func tabDidCommitNavigation(_ tab: BrowserTabHandle) {
        let zoom = workspace.pageZoom(for: tab.state.url, profileID: app.profileID)
        if tab.pageZoom != zoom { tab.pageZoom = zoom }
    }

    func tab(_ tab: BrowserTabHandle, rememberedDecisionFor permission: SitePermission, origin: String) -> Bool? {
        workspace.permissionDecision(permission, origin: origin, profileID: app.profileID)
    }

    func tab(_ tab: BrowserTabHandle, remember decision: Bool, for permission: SitePermission, origin: String) {
        workspace.setPermissionDecision(decision, for: permission, origin: origin, profileID: app.profileID)
    }
}

/// The window's content: the title strip on top, the page under it.
final class WebAppRootView: ScribbleDrawnView {
    let strip: WebAppTitleStripView
    let pane = TabPaneView()
    var backButton: ScribbleIconButton { strip.backButton }
    var forwardButton: ScribbleIconButton { strip.forwardButton }
    var reloadButton: ScribbleIconButton { strip.reloadButton }

    init(name: String, themeColor: String?) {
        strip = WebAppTitleStripView(name: name, themeColor: themeColor)
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("aere.webAppContent")
        pane.identifier = NSUserInterfaceItemIdentifier("aere.webAppPage")
        addSubview(pane)
        addSubview(strip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func setName(_ name: String) { strip.setName(name) }
    func setOutsideHost(_ host: String?) { strip.setOutsideHost(host) }

    override func layout() {
        super.layout()
        strip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: WebAppTitleStripView.height)
        pane.frame = NSRect(x: 0, y: WebAppTitleStripView.height, width: bounds.width,
                            height: max(0, bounds.height - WebAppTitleStripView.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        AereTheme.Swatch.paper.nsColor.setFill()
        dirtyRect.fill()
    }
}

/// The slim strip: traffic lights, back / forward / reload, the app's name (and the host when outside the scope),
/// filled with the theme colour; a hand-drawn ink line along its bottom edge.
final class WebAppTitleStripView: ScribbleDrawnView {
    static let height: CGFloat = 40

    let trafficLights = TrafficLightsView()
    let backButton = ScribbleIconButton(glyph: .back, identifier: "aere.webApp.back", label: "Back")
    let forwardButton = ScribbleIconButton(glyph: .forward, identifier: "aere.webApp.forward", label: "Forward")
    let reloadButton = ScribbleIconButton(glyph: .reload, identifier: "aere.webApp.reload", label: "Reload")
    private let nameLabel = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private let hostLabel = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary)
    /// The fill (the app's theme colour), nil = paper.
    let fill: NSColor?
    /// Text drawn on the fill: ink or paper, whichever contrasts more.
    let usesLightText: Bool

    init(name: String, themeColor: String?) {
        fill = themeColor.flatMap { Self.color(fromHex: $0) }
        usesLightText = fill.map { Self.prefersLightText(on: $0) } ?? false
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.webAppTitleStrip", label: name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(themeColor ?? "paper")
        ScribbleLabels.identify(nameLabel, "aere.webApp.name")
        ScribbleLabels.identify(hostLabel, "aere.webApp.scopeHost")
        nameLabel.lineBreakMode = .byTruncatingTail
        hostLabel.lineBreakMode = .byTruncatingMiddle
        hostLabel.isHidden = true
        setName(name)
        if fill != nil {
            // Fixed colours on a fixed fill (the theme colour doesn't follow the appearance).
            let text = usesLightText ? NSColor.white : AereTheme.Swatch.make(AereTheme.Swatch.ink.light)
            nameLabel.textColor = text
            hostLabel.textColor = text.withAlphaComponent(0.8)
            let appearance = NSAppearance(named: usesLightText ? .darkAqua : .aqua)
            [backButton, forwardButton, reloadButton].forEach { $0.appearance = appearance }
        }
        [trafficLights, backButton, forwardButton, reloadButton, nameLabel, hostLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    var name: String { nameLabel.stringValue }
    var outsideHost: String? { hostLabel.isHidden ? nil : hostLabel.stringValue }

    func setName(_ name: String) {
        nameLabel.stringValue = name
        setAccessibilityLabel(name)
        needsLayout = true
    }

    func setOutsideHost(_ host: String?) {
        guard (host ?? "") != hostLabel.stringValue || hostLabel.isHidden != (host == nil) else { return }
        hostLabel.stringValue = host ?? ""
        hostLabel.isHidden = host == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let midY = bounds.height / 2
        trafficLights.frame = NSRect(x: 14, y: midY - 7, width: TrafficLightsView.fittingWidth, height: 14)
        let size: CGFloat = 26
        backButton.frame = NSRect(x: trafficLights.frame.maxX + 14, y: midY - size / 2, width: size, height: size)
        forwardButton.frame = backButton.frame.offsetBy(dx: size + 2, dy: 0)
        reloadButton.frame = forwardButton.frame.offsetBy(dx: size + 2, dy: 0)
        let x = reloadButton.frame.maxX + 12
        let nameHeight = nameLabel.fittingSize.height
        if hostLabel.isHidden {
            nameLabel.frame = NSRect(x: x, y: midY - nameHeight / 2, width: max(0, bounds.width - x - 14), height: nameHeight)
        } else {
            let nameWidth = min(nameLabel.fittingSize.width, (bounds.width - x - 14) * 0.6)
            nameLabel.frame = NSRect(x: x, y: midY - nameHeight / 2, width: max(0, nameWidth), height: nameHeight)
            let hostHeight = hostLabel.fittingSize.height
            let hostX = nameLabel.frame.maxX + 10
            hostLabel.frame = NSRect(x: hostX, y: midY - hostHeight / 2, width: max(0, bounds.width - hostX - 14), height: hostHeight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if let fill {
            fill.setFill()
            bounds.fill()
        } else {
            ScribbleTexture.fillPaper(ctx, rect: bounds, dark: dark, scale: window?.backingScaleFactor ?? 2)
        }
        let y = bounds.height - 1.5
        let points = ScribblePen.linePoints(from: CGPoint(x: 0, y: y), to: CGPoint(x: bounds.width, y: y),
                                            seed: AereTheme.seed(for: "webApp.strip"), wobble: 0.5)
        ctx.addPath(ScribblePen.curve(through: points).cgPath)
        let ink = fill == nil ? AereTheme.Swatch.ink.cgColor(dark: dark)
            : (usesLightText ? NSColor.white.withAlphaComponent(0.85).cgColor : AereTheme.Swatch.make(AereTheme.Swatch.ink.light).cgColor)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }

    static func color(fromHex hex: String) -> NSColor? {
        guard hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return AereTheme.Swatch.make(value)
    }

    /// WCAG relative luminance of an sRGB colour.
    static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 1 }
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
    }

    static func contrast(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// White text on `fill` when it contrasts more than ink.
    static func prefersLightText(on fill: NSColor) -> Bool {
        let l = luminance(fill)
        let ink = luminance(AereTheme.Swatch.make(AereTheme.Swatch.ink.light))
        return contrast(l, 1) > contrast(l, ink)
    }
}
