//
//  PeekCard.swift
//  Aere Browser
//
//  Peek (M5): a link opened in a large in-window card over the current page instead of a new tab. The card
//  hosts its own tab (own WKWebView, own back/forward list) on the Space's profile data store, so it sees
//  the same cookies as the page it came from. Esc, a click on the backdrop, ⌘W or the close button discard
//  it; "Expand to Tab" moves the same live web view into Today (no reload).
//

import AppKit
import Foundation

/// The overlay card. Its tab is shown in a TabPaneView, so crash/error/dialog notices work as in a tab.
final class PeekCard: OverlayCardView {
    let backButton = ScribbleIconButton(glyph: .back, identifier: "aere.peekBackButton", label: "Back")
    let forwardButton = ScribbleIconButton(glyph: .forward, identifier: "aere.peekForwardButton", label: "Forward")
    let expandButton = ScribbleIconButton(glyph: .expand, identifier: "aere.peekExpandButton", label: "Expand to Tab")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.peekCloseButton", label: "Close Fold")
    /// (Peek summary) Summarises the peeked page inside this card; offered only while AI and Summarise are on.
    let summaryButton = ScribbleIconButton(glyph: .sparkle, identifier: "aere.peekSummaryButton", label: "Summarise Page")
    let pane = TabPaneView()
    /// (M9) The peeked page's site icon, left of the title.
    let favicon = FaviconView(identifier: "aere.peekFavicon")

    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onExpand: (() -> Void)?
    var onClose: (() -> Void)?
    var onSummarise: (() -> Void)?
    /// The card left the window (any reason).
    var onDismissed: (() -> Void)?

    private var binding: ObservationLoop?
    /// (Peek summary) The panel under the page while a summary is shown.
    private(set) var summaryPanel: PeekSummaryPanel?
    private var summaryRun: AereMotion.Run?
    static let summaryPanelHeight: CGFloat = 200

    init(tab: BrowserTabHandle) {
        super.init(identifier: "aere.peekOverlay", title: "Fold")
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        for (button, action) in [(backButton, #selector(backAction)), (forwardButton, #selector(forwardAction)),
                                 (expandButton, #selector(expandAction)), (closeButton, #selector(closeAction))] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        summaryButton.target = self
        summaryButton.action = #selector(summariseAction)
        summaryButton.isHidden = true
        summaryButton.toolTip = "Summarise Page (⌥⌘S)"
        summaryButton.setAccessibilityValue("hidden")
        addSubview(summaryButton)
        pane.identifier = NSUserInterfaceItemIdentifier("aere.peekContent")
        pane.wantsLayer = true
        pane.layer?.cornerRadius = 6
        pane.layer?.masksToBounds = true
        addSubview(pane)
        addSubview(favicon)
        pane.show(tab: tab)
        binding = ObservationLoop { [weak self, weak tab] in
            guard let self, let tab else { return }
            let state = tab.state
            self.titleLabel.stringValue = state.displayTitle
            if self.favicon.image !== state.shownIcon {
                self.favicon.image = state.shownIcon
                self.needsLayout = true
            }
            self.setAccessibilityLabel("Fold: \(state.displayTitle)")
            self.backButton.isEnabled = state.offersBack
            self.forwardButton.isEnabled = state.canGoForward
            self.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var blendsAsPeek: Bool { true }

    /// Nearly the whole window: Peek is for reading, not a popover.
    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let available = superview?.bounds.height ?? 800
        // Whole points (#1760): a page a fraction of a point wide never shows WebKit's back / forward swipe snapshots.
        return NSSize(width: max(360, (maxWidth * 0.9).rounded(.down)), height: available.rounded(.down))
    }

    override func layout() {
        super.layout()
        let face = faceRect
        let size: CGFloat = 28
        var x = face.maxX - Self.padding - size
        for button in [closeButton, expandButton, forwardButton, backButton, summaryButton] where !button.isHidden {
            button.frame = NSRect(x: x, y: face.minY + 12, width: size, height: size)
            x -= size + 4
        }
        var title = titleLabel.frame
        if favicon.image != nil {
            // The icon takes the title's place; the title moves right by its width.
            favicon.frame = NSRect(x: title.minX, y: title.midY - 9, width: 18, height: 18)
            title.origin.x = favicon.frame.maxX + 7
        }
        title.size.width = max(40, x - title.minX - 8)
        titleLabel.frame = title
        let top = max(titleLabel.frame.maxY, closeButton.frame.maxY) + 10
        var bottom = face.maxY - 10
        if let panel = summaryPanel {
            // The page gives the panel a fixed band once, at open (and takes it back once, at close).
            let height = min(Self.summaryPanelHeight, max(0, ((bottom - top) * 0.45).rounded()))
            panel.frame = NSRect(x: face.minX + 10, y: bottom - height, width: face.width - 20, height: height)
            bottom -= height + 8
        }
        pane.frame = NSIntegralRect(NSRect(x: face.minX + 10, y: top, width: face.width - 20, height: max(0, bottom - top)))
    }

    /// The button follows the Settings switches (hidden in a private window, as the address pill's glyph is).
    func setSummaryOffered(_ offered: Bool) {
        guard summaryButton.isHidden == offered else { return }
        summaryButton.isHidden = !offered
        summaryButton.setAccessibilityValue(offered ? "offered" : "hidden")
        needsLayout = true
    }

    /// Shows `content` (a `SummaryCard` in embedded mode) in a panel under the page; replaces any earlier one.
    func showSummary(_ content: SummaryCard, onClose close: @escaping () -> Void) {
        hideSummary()
        let panel = PeekSummaryPanel(content: content)
        panel.onClose = close
        content.onCancel = close
        summaryPanel = panel
        addSubview(panel)
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let plan = AereMotion.plan(.findBarIn, window: window) {
            panel.wantsLayer = true
            if let layer = panel.layer {
                summaryRun = AereMotion.start(.findBarIn, plan: plan,
                                              steps: [.init(layer: layer, keyPath: "opacity", from: Float(0), to: Float(1))])
            }
        }
    }

    /// Removes the panel at once (nothing is left running or fading).
    func hideSummary() {
        summaryRun?.finish()
        summaryRun = nil
        guard let panel = summaryPanel else { return }
        summaryPanel = nil
        panel.removeFromSuperview()
        needsLayout = true
    }

    override func overlayDidDismiss() {
        hideSummary()
        binding?.cancel()
        binding = nil
        pane.detachAll()
        onDismissed?()
    }

    /// Esc closes the summary panel first, then the Peek.
    override func cancelOperation(_ sender: Any?) {
        if let panel = summaryPanel { panel.onClose?() } else { onClose?() }
    }

    @objc private func backAction() { onBack?() }
    @objc private func forwardAction() { onForward?() }
    @objc private func expandAction() { onExpand?() }
    @objc private func closeAction() { onClose?() }
    @objc private func summariseAction() { onSummarise?() }
}

/// (Peek summary) The band under a Peek's page that holds the embedded Summary content (`aere.peekSummary`).
final class PeekSummaryPanel: ScribbleDrawnView {
    let content: SummaryCard
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.peekSummaryClose", label: "Close Summary")
    var onClose: (() -> Void)?

    init(content: SummaryCard) {
        self.content = content
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.peekSummary", label: "Summary of the peeked page")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        wantsLayer = true
        layer?.masksToBounds = true
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        addSubview(content)
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let size: CGFloat = 26
        closeButton.frame = NSRect(x: bounds.maxX - size - 8, y: 8, width: size, height: size)
        content.frame = NSRect(x: 8, y: 4, width: max(0, bounds.width - size - 24), height: max(0, bounds.height - 8))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 2, dy: 2), seed: AereTheme.seed(for: "aere.peekSummary"),
                                     dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    @objc private func closeClicked() { onClose?() }
}

/// One open Peek: owns the card and the tab until it is expanded into Today or discarded. It is the tab's
/// host while peeking, so popups and nested Peeks load in place instead of creating sidebar items.
@MainActor
final class PeekSession: TabHost {
    let tab: BrowserTabHandle
    /// The sidebar item the link came from (Expand puts the new tab right after it).
    let sourceItemID: UUID?
    let card: PeekCard
    private(set) var isExpanded = false
    var onRequestClose: (() -> Void)?
    /// Another page came in.
    var onCommit: ((BrowserTabHandle) -> Void)?
    /// (Beta 26 review) A Peek opened by a plain click in a pinned tab on a sign-in link: the sites (registrable
    /// domains) of that tab's pinned address and page (`PeekSession.signInReturnSites`; empty when the link doesn't
    /// name the pinned site as where to come back, and for every other Peek). When the Peek's page heads back to one of
    /// them, the pinned tab takes over (`onReturnToSource`): a GET is handed over before it is sent (the URL); anything
    /// else (a form post the site answered with a page) is let through and the pinned tab loads its page again (nil),
    /// as the sign-in is now in the shared cookies. The handler answers false when it couldn't (the pinned tab is
    /// gone): the Peek then shows the address itself.
    var returnSites: Set<String> = []
    var onReturnToSource: ((URL?) -> Bool)?
    private(set) var handedBack = false
    /// The hand-over failed: the Peek goes on as an ordinary one.
    private var handBackFailed = false

    init(tab: BrowserTabHandle, sourceItemID: UUID?) {
        self.tab = tab
        self.sourceItemID = sourceItemID
        card = PeekCard(tab: tab)
        (tab as? WebKitTab)?.opensNewWindowsInPlace = true
        (tab as? WebKitTab)?.downloadStarts.openedByPress()
        card.onBack = { [weak tab] in tab?.goBack() }
        card.onForward = { [weak tab] in tab?.goForward() }
    }

    /// Hands the tab over (Expand to Tab): the session no longer closes it.
    func releaseTab() -> BrowserTabHandle {
        isExpanded = true
        (tab as? WebKitTab)?.opensNewWindowsInPlace = false
        return tab
    }

    /// The card went away: a tab that wasn't expanded is discarded.
    func finish() {
        if !isExpanded { tab.close() }
    }

    // MARK: TabHost

    func tab(_ tab: BrowserTabHandle, didOpen newTab: BrowserTabHandle, inBackground: Bool) {
        // ⌘-click inside Peek: keep reading in the card.
        let url = newTab.state.url
        newTab.close()
        if let url { follow(url) }
    }

    /// A link pressed in the card.
    private func follow(_ url: URL) {
        (tab as? WebKitTab)?.downloadStarts.openedByPress()
        tab.load(url)
    }

    func tabDidRequestClose(_ tab: BrowserTabHandle) { onRequestClose?() }
    /// (Basics 2) The browser window under it shows the file coming.
    func tabHadOnlyADownload(_ tab: BrowserTabHandle) { onRequestClose?() }
    func tabDidFinishNavigation(_ tab: BrowserTabHandle) {}
    func tabDidChangeTitle(_ tab: BrowserTabHandle) {}
    func tab(_ tab: BrowserTabHandle, didRequestPeek url: URL) { follow(url) }

    func tab(_ tab: BrowserTabHandle, takesMainFrameNavigationTo url: URL, method: String) -> Bool {
        guard tab === self.tab, method == "GET", returnsToSource(url) else { return false }
        // Handed over already (the card is fading out): a page retrying the way back is stopped, not loaded here.
        if handedBack { return true }
        handBack(url)
        return true
    }

    func tabDidCommitNavigation(_ tab: BrowserTabHandle) {
        onCommit?(tab)
        guard tab === self.tab, !handedBack, let url = tab.state.url, returnsToSource(url) else { return }
        handBack(nil)
    }

    private func returnsToSource(_ url: URL) -> Bool {
        guard !isExpanded, !handBackFailed, onReturnToSource != nil, !returnSites.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host(), !host.isEmpty else {
            return false
        }
        return returnSites.contains(SiteIdentity.site(ofHost: host))
    }

    /// (Beta 26 review) The pinned tab's sites a Peek of `link` hands back to: only when `link` is a sign-in start that
    /// names one of them as where to come back (a query value that is an address on that site, as OAuth's
    /// `redirect_uri` or a `return_to` does), and never the link's own site. A pinned Gmail tab's Peek of an article
    /// whose "Sign in with Google" goes to accounts.google.com is therefore left alone.
    nonisolated static func signInReturnSites(link: URL, pinnedPages: [URL?]) -> Set<String> {
        func site(_ url: URL?) -> String? {
            guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host(),
                  !host.isEmpty else { return nil }
            return SiteIdentity.site(ofHost: host)
        }
        var sites = Set(pinnedPages.compactMap(site))
        if let own = site(link) { sites.remove(own) }
        let named = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?
            .compactMap { $0.value.flatMap(URL.init(string:)).flatMap(site) } ?? []
        return sites.intersection(named)
    }

    /// After WebKit has its answer (never tear the Peek down inside its own navigation callback).
    private func handBack(_ url: URL?) {
        handedBack = true
        let handler = onReturnToSource
        DispatchQueue.main.async { [weak self] in
            guard handler?(url) != true, let self else { return }
            self.handBackFailed = true
            if let url { self.tab.load(url) }
        }
    }
}
