//
//  LittleArcWindowController.swift
//  Aere Browser
//
//  Little Arc (M5): a compact floating window for a link opened from another app (or ⌥⌘N). It has its own
//  tab with no sidebar item: address field, back/forward, copy URL, close, and "Open in <Space>" with a Space
//  picker. Opening in a Space moves the live web view into that Space's Today list in a browser window
//  (creating one if none is open); closing the window discards the tab.
//
//  The tab uses the profile of the Space it would open in. Picking a Space with a different profile can't
//  keep the live page (each profile has its own website data store, fixed when the web view is made), so
//  promotion then reopens the page in the target Space with its back/forward list and (M15a) a banner,
//  `aere.profileReloadNotice`, saying it was loaded again in the other profile.
//

import AppKit
import Foundation

/// The Little Arc window. A panel, so it floats above browser windows without becoming the main window.
final class LittleArcPanel: NSPanel {
    /// Under tests AppKit's "no responder for this key" beep is counted by AereSound instead of played.
    override func noResponder(for eventSelector: Selector) {
        if AereSound.isSilenced, eventSelector == #selector(NSResponder.keyDown(with:)) {
            AereSound.beep()
            return
        }
        super.noResponder(for: eventSelector)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// (M13b) ⇧⌘C (or its custom binding) copies this window's page, before a focused web field sees the key.
    var onCopyURL: (() -> Void)?
    /// (Basics) Back, forward, reload and stop are about this window's page. Left to the menus they did it to the main window's.
    var onPageKey: ((BrowserShortcut) -> Void)?
    /// ⌘+ (1), ⌘− (−1), ⌘0 (0).
    var onZoom: ((Int) -> Void)?

    /// The shortcuts this window answers itself. (Lesson #2223) ⌘W has to be one: left to the menus, Close Tab goes to the
    /// main window (a panel is never main) and closed a tab there, with this window in front.
    private func handle(_ event: NSEvent) -> Bool {
        switch BrowserShortcut.match(event) {
        case .copyURL:
            guard let onCopyURL else { return false }
            onCopyURL()
        case .back?, .forward?, .reload?, .hardReload?, .stop?:
            guard let onPageKey, let shortcut = BrowserShortcut.match(event) else { return false }
            onPageKey(shortcut)
        case .zoomIn: onZoom?(1)
        case .zoomOut: onZoom?(-1)
        case .zoomReset: onZoom?(0)
        case .closeTab, .closeWindow:
            // (Held down, it closes this window only, not what comes to the front after it.)
            if !event.isARepeat { performClose(nil) }
        default:
            return false
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    /// (M13b QA, #235) A shortcut rebound to a ⌃ key (no ⌘) isn't a key equivalent: catch it before the focused page
    /// sees it, as `BrowserWindow.sendEvent` does for browser windows.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command), handle(event) {
            return
        }
        // (Basics) A mouse's side buttons, as in a browser window.
        if [.otherMouseDown, .otherMouseUp, .otherMouseDragged].contains(event.type), let step = BrowserWindow.historyStep(forButton: event.buttonNumber) {
            if event.type == .otherMouseDown { onPageKey?(step) }
            return
        }
        super.sendEvent(event)
    }

    /// (Basics) ⌘← and ⌘→ the page had no use for.
    override func keyDown(with event: NSEvent) {
        guard BrowserWindow.isAtPage(firstResponder), let step = BrowserWindow.historyStep(for: event) else { return super.keyDown(with: event) }
        if !event.isARepeat { onPageKey?(step) }
    }

    override func cancelOperation(_ sender: Any?) {
        if !BrowserWindow.stopsLoading(in: firstResponder) { super.cancelOperation(sender) }
    }

    /// The standard close button is hidden, so the default `performClose` would only beep.
    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) == false { return }
        close()
    }
}

@MainActor
final class LittleArcWindowController: NSWindowController, NSWindowDelegate, TabHost, NSTextFieldDelegate {
    let workspace: Workspace
    let tab: BrowserTabHandle
    private(set) var targetSpaceID: UUID
    /// True once the tab moved into a Space (closing the window then keeps it).
    private(set) var isPromoted = false
    /// (M15a) The promotion went to another profile's Space, so the page was loaded again there.
    private(set) var reloadedInOtherProfile = false
    private let isTesting: Bool
    private var searchTemplate: String { AereSettings.shared.searchTemplate }
    private let rootView = LittleArcRootView()
    private var binding: ObservationLoop?
    /// Runs while the window waits to close behind a download.
    private var leaving: ObservationLoop?

    /// Where "Copy URL" writes. Under tests a private named pasteboard, never the user's clipboard.
    let pasteboard: NSPasteboard

    var onClose: ((LittleArcWindowController) -> Void)?

    var targetSpace: Space? { workspace.space(targetSpaceID) }

    /// (M15 follow-up, #361) Opened from an incognito window: the tab uses that window's non-persistent data store
    /// and private extension controller (its incognito profile), nothing is recorded, and "Open in" only reaches
    /// that incognito window. It closes with the last window of its incognito workspace.
    var isPrivate: Bool { workspace.isIncognito }

    init(workspace: Workspace, space: Space, url: URL?, options: AereLaunchOptions) {
        self.workspace = workspace
        targetSpaceID = space.id
        isTesting = options.isXCTestHost
        // Named per build and session: named pasteboards are system-wide, so parallel test runs would share one.
        pasteboard = options.isXCTestHost
            ? NSPasteboard(name: NSPasteboard.Name("\(AereBuildIdentity.current.testNamePrefix).test.\(UUID().uuidString)"))
            : .general
        let profile = workspace.profile(space.profileID)?.tabProfile
            ?? TabProfile(id: space.profileID, dataStoreID: nil, isIncognito: false)
        tab = workspace.engine.makeTab(url: url, profile: profile, spaceID: space.id)
        (tab as? WebKitTab)?.opensNewWindowsInPlace = true

        let panel = LittleArcPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier("aere.littleArcPanel")
        panel.setAccessibilityIdentifier("aere.littleArcPanel")
        panel.title = workspace.isIncognito ? "Paper Plane (Private)" : "Paper Plane"
        if workspace.isIncognito { panel.setAccessibilityValue("private") }
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 380, height: 360)
        panel.backgroundColor = AereTheme.Swatch.paper.nsColor
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(kind)?.isHidden = true
        }
        if options.isXCTestHost {
            panel.animationBehavior = .none
        } else {
            panel.level = .floating
        }
        panel.contentView = rootView
        super.init(window: panel)
        panel.delegate = self
        panel.onCopyURL = { [weak self] in self?.copyURL() }
        panel.onPageKey = { [weak self] shortcut in
            guard let tab = self?.tab else { return }
            switch shortcut {
            case .back: tab.goBack()
            case .forward: tab.goForward()
            case .stop: tab.stopLoading()
            case .hardReload: (tab as? WebKitTab)?.reload(ignoringCache: true)
            default: tab.reload()
            }
        }
        panel.onZoom = { [weak self] in self?.zoom($0) }
        tab.host = self

        rootView.addressBox.field.delegate = self
        rootView.addressBox.field.stringValue = url?.absoluteString ?? ""
        rootView.pane.show(tab: tab)
        rootView.backButton.target = self
        rootView.backButton.action = #selector(backAction)
        rootView.forwardButton.target = self
        rootView.forwardButton.action = #selector(forwardAction)
        rootView.copyButton.target = self
        rootView.copyButton.action = #selector(copyURLAction)
        rootView.closeButton.target = self
        rootView.closeButton.action = #selector(closeAction)
        rootView.spacePicker.target = self
        rootView.spacePicker.action = #selector(spacePickerAction)
        rootView.promoteButton.target = self
        rootView.promoteButton.action = #selector(promoteAction)
        updateSpaceLabels()
        binding = ObservationLoop { [weak self] in
            guard let self else { return }
            let state = self.tab.state
            let field = self.rootView.addressBox.field
            if field.currentEditor() == nil, let url = state.failedURL ?? state.url { field.stringValue = url.absoluteString }
            if self.rootView.favicon.image !== state.shownIcon {
                self.rootView.favicon.image = state.shownIcon
                self.rootView.needsLayout = true
            }
            self.rootView.backButton.isEnabled = state.offersBack
            self.rootView.forwardButton.isEnabled = state.canGoForward
            self.window?.title = state.displayTitle
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the window. Under the test host it stays behind everything and never activates the app.
    func present(relativeTo anchor: NSWindow?) {
        guard let window else { return }
        if let anchor {
            let frame = anchor.frame
            window.setFrameTopLeftPoint(NSPoint(x: frame.maxX - window.frame.width - 40, y: frame.maxY - 60))
        } else {
            window.center()
        }
        if isTesting {
            window.isRestorable = false
            window.orderBack(nil)
            if NSApp.isActive { NSApp.deactivate() }
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        if tab.state.url == nil { window.makeFirstResponder(rootView.addressBox.field) }
    }

    // MARK: Actions

    /// Loads typed text (address or search) in the Little Arc tab.
    func go(to text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = AddressResolver.url(from: trimmed) ?? AddressResolver.searchURL(for: trimmed, template: searchTemplate)
        else { return }
        tab.load(url)
        window?.makeFirstResponder(tab.contentView)
    }

    func selectSpace(_ id: UUID) {
        guard workspace.space(id) != nil else { return }
        targetSpaceID = id
        updateSpaceLabels()
    }

    /// The Space picker's menu (one `aere.littleArcSpaceOption.<name>` item per Space).
    func spaceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for space in workspace.visibleSpaces {
            menu.addAction(space.name, "aere.littleArcSpaceOption.\(space.name)") { [weak self] in
                self?.selectSpace(space.id)
            }
            menu.items.last?.state = space.id == targetSpaceID ? .on : .off
        }
        return menu
    }

    /// "Open in <Space>": the live tab becomes a Today tab of the target Space in a browser window.
    @discardableResult
    func promote() -> BrowserWindowController? {
        guard !isPromoted, let space = targetSpace else { return nil }
        let app = AereAppController.shared
        // (#361) A private Little Arc opens only into its own incognito window, never a new (normal) one.
        guard let browser = app.browserWindow(for: workspace) ?? (isPrivate ? nil : app.openBrowserWindow()) else {
            if isPrivate { AereSound.beep() }
            return nil
        }
        if browser.currentSpaceID != space.id { browser.switchToSpace(space.id) }
        isPromoted = true
        binding?.cancel()
        rootView.pane.detachAll()
        (tab as? WebKitTab)?.opensNewWindowsInPlace = false
        if let item = workspace.adoptTab(tab, in: space) {
            browser.showTabsSide(forOwnTab: item.id)
            browser.selectTab(id: item.id)
        } else {
            // (M15a) Another profile. WebKit can't move a live page between website data stores (a web view's
            // configuration, data store included, is fixed when it is made), so the page is loaded again in the
            // target profile with its back/forward list, and a banner says so.
            // (#518) The committed page, not a provisional URL (a download or a load still pending).
            let url = Workspace.pageOnScreenURL(of: tab) ?? tab.state.url
            let history = tab.captureInteractionState()
            let from = workspace.profile(tab.profile.id)?.name ?? "the other profile"
            let to = workspace.profile(space.profileID)?.name ?? "this profile"
            tab.close()
            let skips = Set((tab as? WebKitTab)?.downloadedNavigationURLs ?? [])
            let item = workspace.openTab(url: url, in: space, interactionState: history)
            (item.tab as? WebKitTab)?.restoreSkipsURLs = skips
            item.tab?.state.profileMoveNotice = ProfileMoveNotice(url: url, fromProfile: from, toProfile: to)
            reloadedInOtherProfile = true
            browser.showTabsSide(forOwnTab: item.id)
            browser.selectTab(id: item.id)
        }
        window?.close()
        if !isTesting {
            browser.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        return browser
    }

    private func updateSpaceLabels() {
        let name = targetSpace?.name ?? "Space"
        rootView.spacePicker.title = "\(name) ▾"
        // (Decisions 2026-12-13) A private window's Space is called "Private": "Open in Private Window" reads right.
        let destination = workspace.isIncognito ? "Private Window" : name
        rootView.promoteButton.title = "Open in \(destination)"
        rootView.promoteButton.setAccessibilityLabel("Open in \(destination)")
        rootView.needsLayout = true
    }

    @objc private func backAction() { tab.goBack() }
    @objc private func forwardAction() { tab.goForward() }

    @objc private func copyURLAction() { copyURL() }

    /// The Copy URL button, ⇧⌘C in this window, or Edit ▸ Copy URL while it is key: the page's address to this
    /// window's pasteboard, and (M13b) the "Copied" toast over the page.
    func copyURL() {
        let anchor = rootView.pane.frame
        guard let url = tab.state.failedURL ?? tab.state.url else {
            AereSound.beep()
            CopiedToastView.show("Nothing to copy", detail: "This page has no address.", success: false, in: rootView,
                                 anchor: anchor)
            return
        }
        let shared = URLCopier.shareable(url, profile: tab.profile)
        pasteboard.clearContents()
        pasteboard.setString(shared.absoluteString, forType: .string)
        CopiedToastView.show("Copied", detail: shared.absoluteString, in: rootView, anchor: anchor)
    }

    /// ⌘+ (1), ⌘− (−1), ⌘0 (0): the website's zoom, as in a browser window.
    func zoom(_ direction: Int) {
        guard let zoom = workspace.stepPageZoom(direction, of: tab) else { return AereSound.beep() }
        ZoomIndicatorView.show(zoom: zoom, in: rootView, over: rootView.pane.frame)
    }

    @objc private func closeAction() { window?.close() }
    @objc private func promoteAction() { promote() }

    @objc private func spacePickerAction() {
        let picker = rootView.spacePicker
        spaceMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: picker.bounds.maxY + 4), in: picker)
    }

    // MARK: NSTextFieldDelegate

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            go(to: rootView.addressBox.field.stringValue)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            rootView.addressBox.field.stringValue = tab.state.url?.absoluteString ?? ""
            window?.makeFirstResponder(tab.contentView)
            return true
        default:
            return false
        }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        binding?.cancel()
        binding = nil
        leaving?.cancel()
        leaving = nil
        if !isPromoted {
            rootView.pane.detachAll()
            tab.close()
        }
        if isTesting { pasteboard.releaseGlobally() }
        onClose?(self)
    }

    // MARK: TabHost (the tab has no sidebar item while it is here)

    func tab(_ tab: BrowserTabHandle, didOpen newTab: BrowserTabHandle, inBackground: Bool) {
        let url = newTab.state.url
        newTab.close()
        if let url { follow(url) }
    }

    /// A link pressed in the page.
    private func follow(_ url: URL) {
        (tab as? WebKitTab)?.downloadStarts.openedByPress()
        tab.load(url)
    }

    func tabDidRequestClose(_ tab: BrowserTabHandle) { window?.close() }

    /// (Basics 2) A file's address from another app: nothing is left to see here once the file has its place (until then the save
    /// panel may hang on this window). The browser window says how far it is.
    func tabHadOnlyADownload(_ tab: BrowserTabHandle) {
        leaving?.cancel()
        leaving = ObservationLoop { [weak self] in
            guard let self, let page = self.tab as? WebKitTab, !self.workspace.engine.downloads.isPlacing(from: page.webView) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.leaving != nil, !self.isPromoted else { return }
                self.leaving?.cancel()
                self.leaving = nil
                // (Another address was typed meanwhile.)
                guard page.hadOnlyADownload, !page.state.isLoading else { return }
                let app = AereAppController.shared
                // (One that is put away while agents work comes back.)
                if !self.isPrivate, !app.openBrowserControllers.contains(where: { $0.workspace === self.workspace }) { app.openBrowserWindow() }
                self.window?.close()
            }
        }
    }

    func tabDidCommitNavigation(_ tab: BrowserTabHandle) { workspace.applyPageZoom(to: tab) }
    func tabDidFinishNavigation(_ tab: BrowserTabHandle) {}
    func tabDidChangeTitle(_ tab: BrowserTabHandle) {}
    func tab(_ tab: BrowserTabHandle, didRequestPeek url: URL) { follow(url) }
}

/// Paper background, toolbar (address, back/forward, copy, close), the page card, and the Space row.
final class LittleArcRootView: ScribbleDrawnView {
    let backButton = ScribbleIconButton(glyph: .back, identifier: "aere.littleArcBackButton", label: "Back")
    let forwardButton = ScribbleIconButton(glyph: .forward, identifier: "aere.littleArcForwardButton", label: "Forward")
    let addressBox = ScribbleFieldBox(identifier: "aere.littleArcAddressInput", placeholder: "Search or enter address")
    let copyButton = ScribbleIconButton(glyph: .copy, identifier: "aere.littleArcCopyURLButton", label: "Copy URL")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.littleArcCloseButton", label: "Close")
    let pane = TabPaneView()
    /// (M9) The page's site icon, between the navigation buttons and the address.
    let favicon = FaviconView(identifier: "aere.littleArcFavicon")
    let spacePicker = ScribbleNSButton.make("Space ▾", identifier: "aere.littleArcSpacePicker", target: nil, action: nil)
    let promoteButton = ScribbleNSButton.make("Open in Space", identifier: "aere.littleArcPromoteButton", style: .primary,
                                              target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("aere.littleArcContent")
        pane.identifier = NSUserInterfaceItemIdentifier("aere.littleArcPage")
        pane.wantsLayer = true
        pane.layer?.cornerRadius = 6
        pane.layer?.masksToBounds = true
        [backButton, forwardButton, addressBox, copyButton, closeButton, pane, spacePicker, promoteButton, favicon]
            .forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12, size: CGFloat = 28
        let top: CGFloat = 10
        closeButton.frame = NSRect(x: bounds.width - inset - size, y: top, width: size, height: size)
        copyButton.frame = closeButton.frame.offsetBy(dx: -(size + 4), dy: 0)
        backButton.frame = NSRect(x: inset, y: top, width: size, height: size)
        forwardButton.frame = backButton.frame.offsetBy(dx: size + 2, dy: 0)
        var addressX = forwardButton.frame.maxX + 8
        if favicon.image != nil {
            favicon.frame = NSRect(x: addressX + 2, y: top + 5, width: 18, height: 18)
            addressX = favicon.frame.maxX + 8
        }
        addressBox.frame = NSRect(x: addressX, y: top - 2, width: copyButton.frame.minX - 8 - addressX, height: 32)
        let bottomHeight = promoteButton.intrinsicContentSize.height
        let bottomY = bounds.height - inset - bottomHeight
        let promoteWidth = promoteButton.intrinsicContentSize.width
        promoteButton.frame = NSRect(x: bounds.width - inset - promoteWidth, y: bottomY, width: promoteWidth,
                                     height: bottomHeight)
        let pickerWidth = spacePicker.intrinsicContentSize.width
        spacePicker.frame = NSRect(x: inset, y: bottomY, width: pickerWidth, height: bottomHeight)
        let pageTop = addressBox.frame.maxY + 10
        pane.frame = NSRect(x: inset, y: pageTop, width: bounds.width - 2 * inset - AereTheme.shadowOffset,
                            height: bottomY - 10 - pageTop)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ScribbleTexture.fillPaper(ctx, rect: dirtyRect, dark: dark, scale: window?.backingScaleFactor ?? 2)
        ScribbleCardPainter.drawCard(ctx, rect: pane.frame.insetBy(dx: -1, dy: -1), seed: AereTheme.seed(for: "littleArc"),
                                     dark: dark)
    }
}
