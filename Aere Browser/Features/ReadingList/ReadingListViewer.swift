//
//  ReadingListViewer.swift
//  Aere Browser
//
//  (2026-12-10 round 2) The saved copy of a Reading List page, shown when the live page can't be reached (no network,
//  the server doesn't answer, the name doesn't resolve, it timed out). A large in-window card over the page card
//  (`aere.readingListViewer`), like Peek, with a "Saved copy · <date>" line (`aere.readingListViewerNotice`), a
//  Try Again button (`aere.readingListTryAgain`: reloads the live page in the tab) and a close button.
//
//  The copy is untrusted page content, so the card's web view is its own and locked down:
//    • JavaScript off (`allowsContentJavaScript = false`): the archived page's scripts never run;
//    • a `.nonPersistent()` data store: it never sees the site's cookies or storage, and keeps nothing;
//    • no pop-ups, media only on a click, no element full screen;
//    • a click on a link never navigates the card: an http(s) link opens as a normal tab, anything else is dropped.
//  The archive is loaded from memory (`load(_:mimeType:"application/x-webarchive"…)`), read off the main actor.
//

import AppKit
import WebKit

final class ReadingListViewerCard: OverlayCardView, ZoomingCard {
    func stepZoom(_ direction: Int) -> Double {
        let next = Workspace.zoomStep(direction, from: webView.pageZoom)
        webView.pageZoom = next
        return next
    }

    let webView: WKWebView
    let noticeLabel: NSTextField
    private(set) var tryAgainButton: ScribbleNSButton!
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.readingListViewerClose", label: "Close Saved Copy")
    var onTryAgain: (() -> Void)?
    var onClose: (() -> Void)?
    /// An http(s) link the reader clicked in the copy.
    var onOpenLink: ((URL) -> Void)?
    /// The card left the window (any reason).
    var onDismissed: (() -> Void)?
    private let policy: ReadingListViewerPolicy

    /// The copy finished loading (tests).
    var didFinishLoading: Bool { policy.didFinish }
    /// Navigations the card refused (tests).
    var refusedNavigations: [URL] { policy.refused }
    var allowedMainLoads: [URL] { policy.allowedMainLoads }

    init(record: ReadingListRecord, archive: Data, savedAt: Date) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        policy = ReadingListViewerPolicy()
        let notice = "Saved copy · \(savedAt.formatted(date: .abbreviated, time: .shortened))"
        noticeLabel = ScribbleLabels.body(notice, size: 12, swatch: .inkSecondary, weight: .medium)
        super.init(identifier: "aere.readingListViewer", title: record.title)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        ScribbleLabels.identify(noticeLabel, "aere.readingListViewerNotice")
        noticeLabel.setAccessibilityElement(true)
        noticeLabel.setAccessibilityValue(notice)
        tryAgainButton = .make("Try Again", identifier: "aere.readingListTryAgain", target: self, action: #selector(tryAgainPressed))
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        webView.identifier = NSUserInterfaceItemIdentifier("aere.readingListViewerPage")
        webView.setAccessibilityIdentifier("aere.readingListViewerPage")
        webView.wantsLayer = true
        webView.layer?.cornerRadius = 6
        webView.layer?.masksToBounds = true
        policy.pageHost = record.pageURL?.host()
        policy.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
        webView.navigationDelegate = policy
        webView.uiDelegate = policy
        [noticeLabel, tryAgainButton, closeButton, webView].forEach(addSubview)
        // The original address resolves the copy's relative links; the archive holds the page, and a click never
        // navigates the card. (A resource the archive lacks is still asked for from the network, without cookies: a
        // content rule list that blocks it also blocks the archive's own stylesheets and pictures, QA #1367.)
        webView.load(archive, mimeType: "application/x-webarchive", characterEncodingName: "utf-8",
                     baseURL: record.pageURL ?? URL(string: "about:blank")!)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var blendsAsPeek: Bool { true }

    override func overlayDidDismiss() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        onDismissed?()
    }

    @objc private func tryAgainPressed() { onTryAgain?() }
    @objc private func closePressed() { onClose?() }

    /// Nearly the whole window, like Peek.
    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let available = superview?.bounds.height ?? 800
        return NSSize(width: max(360, maxWidth * 0.9), height: available)
    }

    override func layout() {
        super.layout()
        let face = faceRect
        let size: CGFloat = 28
        closeButton.frame = NSRect(x: face.maxX - Self.padding - size, y: face.minY + 12, width: size, height: size)
        let tryAgain = tryAgainButton.intrinsicContentSize
        tryAgainButton.frame = NSRect(x: closeButton.frame.minX - 8 - tryAgain.width, y: face.minY + 12 + (size - tryAgain.height) / 2,
                                      width: tryAgain.width, height: tryAgain.height)
        var title = titleLabel.frame
        title.size.width = max(40, tryAgainButton.frame.minX - title.minX - 12)
        titleLabel.frame = title
        let noticeTop = max(titleLabel.frame.maxY, closeButton.frame.maxY) + 6
        noticeLabel.frame = NSRect(x: face.minX + Self.padding, y: noticeTop, width: face.width - 2 * Self.padding, height: 16)
        let top = noticeLabel.frame.maxY + 8
        webView.frame = NSRect(x: face.minX + 10, y: top, width: face.width - 20, height: max(0, face.maxY - 10 - top))
    }
}

/// The card web view's navigation and UI delegate: the archive's own load is allowed, every later main-frame
/// navigation is refused (a link opens as a tab instead), and no window is ever made.
final class ReadingListViewerPolicy: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// The copy's own address. Loading the archive is one main-frame navigation to the page's address (measured);
    /// until it has finished, only that (or about:blank / non-web addresses WebKit uses for archive data) may load.
    var pageHost: String?
    /// The main-frame loads let through (tests).
    private(set) var allowedMainLoads: [URL] = []
    private(set) var didFinish = false
    private(set) var refused: [URL] = []
    var onOpenLink: ((URL) -> Void)?

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let isMain = navigationAction.targetFrame?.isMainFrame ?? true
        // Only the first one: a hostile copy's meta refresh (or anything else started before the load ends) must not
        // be taken for the archive's own load (QA #1367).
        if isMain, !didFinish, allowedMainLoads.isEmpty, navigationAction.navigationType == .other,
           let url = navigationAction.request.url, Self.isArchiveLoad(url, pageHost: pageHost) {
            allowedMainLoads.append(url)
            return decisionHandler(.allow)
        }
        // The archive's own frames load as part of it; a click in any frame is a link to open elsewhere.
        if !isMain, navigationAction.navigationType == .other {
            return decisionHandler(.allow)
        }
        if let url = navigationAction.request.url {
            refused.append(url)
            if navigationAction.navigationType == .linkActivated, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                onOpenLink?(url)
            }
        }
        decisionHandler(.cancel)
    }

    /// The archive's own load: about:blank, a non-web address WebKit uses for archive data, or the page's host.
    static func isArchiveLoad(_ url: URL, pageHost: String?) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if url.absoluteString == "about:blank" || !["http", "https"].contains(scheme) { return scheme != "javascript" }
        return pageHost != nil && url.host()?.lowercased() == pageHost?.lowercased()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinish = true
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A target="_blank" link: open it as a tab (http(s) only); never a window from the copy.
        if let url = navigationAction.request.url {
            refused.append(url)
            if navigationAction.navigationType == .linkActivated, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                onOpenLink?(url)
            }
        }
        return nil
    }
}
