//
//  ArtifactSurfaceView.swift
//  Aere Browser
//
//  (Agent experience PR C) Shows one version of an artifact in the sandbox (`ArtifactWebView`): a page, a doc, a diagram
//  or an image. Only the content: the toolbar around it is `ArtifactViewerView`'s. Used beside the chat and in a tab.
//
//  Aere's own script (errors, the link under the pointer) runs in a content world of its own, with its message handler
//  there too: the page can't see or call either. Light and dark follow the view's appearance, as in any WKWebView.
//

import AppKit
import WebKit

@MainActor
final class ArtifactSurfaceView: NSView, WKNavigationDelegate, WKUIDelegate {
    private(set) var artifactID: UUID?
    private(set) var shownVersion: Int?
    /// The sandboxed view (nil: nothing shown yet). A new one is made for each version.
    private(set) var webView: WKWebView?
    /// A link in the artifact was clicked: the owner opens it in a normal tab.
    var onLink: ((URL) -> Void)?
    /// The address under the pointer (nil: none), for the status bar.
    var onHoverLink: ((URL?) -> Void)?
    /// The version finished loading.
    var onLoaded: (() -> Void)?
    /// Console errors the shown version logged (also kept in `ArtifactMCPTools.pageErrors`).
    var onErrors: (([String]) -> Void)?
    /// (PR D) A sandboxed view was made, its page or size changed, and where the comments' pins are on its page now.
    var onWebView: ((WKWebView) -> Void)?
    var onLayout: (() -> Void)?
    var onPins: (([Any]) -> Void)?
    /// The width the page is laid out at, scaled down to fit (nil: the view's own width).
    var layoutWidth: CGFloat? { didSet { needsLayout = true } }
    /// The person's own zoom (⌘+ and ⌘−), over that.
    var zoom: Double = 1 { didSet { if zoom != oldValue { needsLayout = true } } }

    func stepZoom(_ direction: Int) -> Double {
        zoom = Workspace.zoomStep(direction, from: zoom)
        return zoom
    }

    private var handler: ArtifactSchemeHandler?
    private var errors: [String] = []
    /// The version shown before, kept on top until the new one has loaded (no flash of paper on a live update).
    private var previous: WKWebView?
    /// (PR D) The page on screen isn't `webView` yet.
    var isReplacing: Bool { previous != nil }
    private var scroll: CGPoint?
    private var loading = 0

    override var isFlipped: Bool { true }

    /// Shows `version` (nil: the latest). `keepingScroll`: where the shown version was scrolled to is kept.
    func show(_ id: UUID, version: Int?, keepingScroll: Bool = false) {
        guard let artifact = AereArtifacts.artifact(id), let row = AereArtifacts.version(version ?? artifact.latestVersion, of: id) else { return }
        let keeps = keepingScroll && artifactID == id
        loading += 1
        let round = loading
        guard keeps, let old = webView else { return load(artifact, row, replacing: nil, scroll: nil) }
        old.evaluateJavaScript("[scrollX, scrollY]", in: nil, in: ArtifactPageWatcher.world) { [weak self] result in
            let at = (try? result.get()) as? [Double]
            self?.startAfterScroll(round, artifact, row, old, at.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil })
        }
        // A page stuck in a loop never answers: go on without its place.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.startAfterScroll(round, artifact, row, old, nil)
        }
    }

    private var started = 0
    private func startAfterScroll(_ round: Int, _ artifact: AereArtifact, _ row: AereArtifactVersion, _ old: WKWebView, _ at: CGPoint?) {
        guard round == loading, started != round else { return }
        started = round
        load(artifact, row, replacing: old, scroll: at)
    }

    private func load(_ artifact: AereArtifact, _ row: AereArtifactVersion, replacing old: WKWebView?, scroll at: CGPoint?) {
        drop(previous)
        previous = old
        if old == nil { drop(webView) }
        scroll = at
        artifactID = artifact.id
        shownVersion = row.version
        errors = []
        ArtifactPageErrors.begin(artifact.id, version: row.version)
        let handler = ArtifactSchemeHandler(artifactID: artifact.id, version: row.version, kind: artifact.kind, entry: row.entry)
        let configuration = ArtifactWebView.configuration(handler)
        let view = ArtifactPageView(frame: bounds, configuration: configuration)
        ArtifactPageWatcher.install(in: configuration.userContentController, error: { [weak self, weak view] text in
            guard let self, let view, view === self.webView else { return }
            self.note(text)
        }, hover: { [weak self] url in self?.onHoverLink?(url) }, clicked: { [weak self, weak view] url in
            guard let self, let view, view === self.webView else { return }
            self.trustedClick = (url, Date())
        })
        ArtifactCommentScript.install(in: configuration.userContentController) { [weak self, weak view] places in
            guard let self, let view, view === self.webView else { return }
            self.onPins?(places)
        }
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsMagnification = artifact.kind != .page
        view.allowsLinkPreview = false
        ScribbleLabels.identify(view, "aere.artifact.surface", label: artifact.title)
        self.handler = handler
        webView = view
        addSubview(view, positioned: .below, relativeTo: old)
        needsLayout = true
        onWebView?(view)
        ArtifactWebView.load(handler.viewURL, in: view)
        if old != nil {
            // A page that never finishes loading still replaces the old version.
            let round = loading
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.loading == round else { return }
                self.settle()
            }
        }
    }

    private func note(_ text: String) {
        guard let artifactID, let shownVersion, errors.count < ArtifactPageErrors.most, !errors.contains(text) else { return }
        errors.append(text)
        ArtifactPageErrors.add(text, to: artifactID, version: shownVersion)
        onErrors?(errors)
    }

    /// The new version takes the old one's place, scrolled to where that was.
    private func settle() {
        if let at = scroll, let webView {
            webView.evaluateJavaScript("scrollTo({left: \(at.x), top: \(at.y), behavior: 'instant'})", in: nil, in: ArtifactPageWatcher.world, completionHandler: nil)
        }
        scroll = nil
        drop(previous)
        previous = nil
    }

    private func drop(_ view: WKWebView?) {
        guard let view else { return }
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.removeFromSuperview()
    }

    /// Stops and lets go of the sandboxed view.
    func close() {
        loading += 1
        drop(previous)
        drop(webView)
        (previous, webView, handler, artifactID, shownVersion, scroll) = (nil, nil, nil, nil, nil, nil)
        errors = []
    }

    override func layout() {
        super.layout()
        defer { onLayout?() }
        for view in [previous, webView].compactMap({ $0 }) {
            guard let wide = layoutWidth, wide > 0, bounds.width > 0 else {
                view.pageZoom = zoom
                view.frame = bounds
                continue
            }
            // Zooming out gives the page a `wide` viewport in fewer points.
            let width = min(bounds.width, wide)
            view.pageZoom = width / wide * zoom
            view.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: 0, width: width, height: bounds.height)
        }
    }

    // MARK: The sandbox's answers

    /// The link the person's own last click (or Return) landed on, as Aere's watcher saw it (`isTrusted`): '' and nil
    /// for a click on anything that is not a link.
    private var trustedClick: (url: URL?, at: Date)?

    /// Opens `url` outside only when the person just clicked that very link: a script's own `click()` is not a click, and
    /// neither is a real click somewhere else in the page (its handler could `click()` a link of its own).
    private func follow(_ url: URL?, in webView: WKWebView) {
        guard let url, ArtifactWebView.opensOutside(url), (webView as? ArtifactPageView)?.takeGesture() == true else { return }
        let click = trustedClick
        trustedClick = nil
        guard let click, Date().timeIntervalSince(click.at) < 1, click.url?.absoluteString == url.absoluteString else { return }
        onLink?(url)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if webView === self.webView, let handler, ArtifactWebView.allows(action, handler: handler) { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        if action.navigationType == .linkActivated, webView === self.webView { follow(action.request.url, in: webView) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated { follow(action.request.url, in: webView) }  // target="_blank"
        return nil
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        settle()
        onLoaded?()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard webView === self.webView else { return }
        settle()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        note("The page stopped (it used too much memory or crashed).")
        settle()
    }
}

/// The sandbox's web view: remembers the person's last real click or key press, and offers no menu item that would
/// load, open or save something outside the sandbox.
final class ArtifactPageView: WKWebView {
    private var gesture: Date?

    /// (PR D) While the person comments, the page gets no pointer events: the clicks go to the comments' overlay, and
    /// WebKit's own tracking would still tell the page about hovering. Scrolling goes on. (Without this WebKit switch the
    /// page only notices the pointer moving: the overlay keeps its clicks either way.)
    func setIgnoresPointer(_ ignores: Bool) {
        let set = NSSelectorFromString("_setIgnoresNonWheelEvents:")
        guard responds(to: set) else { return }
        typealias Setter = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(method(for: set), to: Setter.self)(self, set, ignores)
    }

    /// Whether the person clicked or pressed a key just now (once per press).
    func takeGesture() -> Bool {
        defer { gesture = nil }
        return gesture.map { Date().timeIntervalSince($0) < 1 } ?? false
    }

    override func mouseUp(with event: NSEvent) { gesture = Date(); super.mouseUp(with: event) }
    override func otherMouseUp(with event: NSEvent) { gesture = Date(); super.otherMouseUp(with: event) }
    override func keyDown(with event: NSEvent) {
        if ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers) { gesture = Date() }
        super.keyDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items {
            let name = item.identifier?.rawValue ?? ""
            if ["OpenLinkInNewWindow", "OpenImageInNewWindow", "OpenMediaInNewWindow", "OpenFrameInNewWindow", "Download", "Reload",
                "GoBack", "GoForward"].contains(where: name.contains) { menu.removeItem(item) }
        }
    }
}

/// Aere's eyes on an artifact's page, in a content world of their own: errors, the link under the pointer, and the link
/// the person really clicked.
final class ArtifactPageWatcher: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "aere-artifact")
    private let error: (String) -> Void
    private let hover: (URL?) -> Void
    private let clicked: (URL?) -> Void

    private init(error: @escaping (String) -> Void, hover: @escaping (URL?) -> Void, clicked: @escaping (URL?) -> Void) {
        self.error = error
        self.hover = hover
        self.clicked = clicked
    }

    static func install(in controller: WKUserContentController, error: @escaping (String) -> Void, hover: @escaping (URL?) -> Void = { _ in },
                        clicked: @escaping (URL?) -> Void = { _ in }) {
        controller.add(ArtifactPageWatcher(error: error, hover: hover, clicked: clicked), contentWorld: world, name: "aereArtifact")
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: String] else { return }
        if let text = body["error"] {
            let line = AgentAttentionCaption.singleLine(text, limit: 300)
            if !line.isEmpty { error(line) }
        } else if let address = body["hover"] {
            hover(URL(string: address).flatMap { ArtifactWebView.opensOutside($0) ? $0 : nil })
        } else if let address = body["clicked"] {
            clicked(URL(string: address))
        }
    }

    private static let script = """
    (() => {
      let sent = 0, over = '';
      const post = (text) => { if (sent++ < 40) webkit.messageHandlers.aereArtifact.postMessage({ error: String(text).slice(0, 600) }); };
      addEventListener('error', (e) => {
        const t = e.target;
        if (t && t !== window && t.tagName) return post("Couldn't load " + (t.currentSrc || t.src || t.href || t.tagName.toLowerCase()).slice(0, 200));
        if (/^(Error: )?Mermaid: /.test(e.message)) return post(e.message.replace(/^Error: /, ''));
        post(e.message + (e.lineno ? ' (line ' + e.lineno + ')' : ''));
      }, true);
      addEventListener('unhandledrejection', (e) => post('Unhandled rejection: ' + (e.reason?.message ?? e.reason)));
      addEventListener('securitypolicyviolation', (e) => post("Blocked by Aere's sandbox: " + e.effectiveDirective + ' ' + e.blockedURI.slice(0, 200)), true);
      addEventListener('mouseover', (e) => {
        const now = e.target?.closest?.('a[href]')?.href ?? '';
        if (typeof now === 'string' && now !== over) webkit.messageHandlers.aereArtifact.postMessage({ hover: over = now });
      }, true);
      document.addEventListener('mouseleave', () => { if (over) webkit.messageHandlers.aereArtifact.postMessage({ hover: over = '' }); });
      // The person's own clicks only (a page can't fake isTrusted, and this listener runs before any of the page's).
      // A link whose address changed after the press began, or after the status line showed it, is not the one they
      // chose: no link is reported then.
      let pressed = '';
      const linkOf = (e) => {
        const el = (e.composedPath?.() ?? [e.target]).find(n => n instanceof Element && n.matches?.('a[*|href], area[href]'));  // *|: also a drawing's xlink:href
        if (!el) return '';
        const raw = typeof el.href === 'string' ? el.href : (el.href?.baseVal ?? el.getAttribute('href') ?? el.getAttribute('xlink:href'));
        try { return raw ? new URL(raw, document.baseURI).href : ''; } catch { return ''; }
      };
      addEventListener('pointerdown', (e) => { if (e.isTrusted) { pressed = linkOf(e); over = pressed; } }, true);
      const click = (e) => {
        if (!e.isTrusted) return;
        let href = linkOf(e);
        if (e.detail > 0 && (href !== pressed || (over && href !== over))) href = '';
        pressed = '';
        webkit.messageHandlers.aereArtifact.postMessage({ clicked: href });
      };
      addEventListener('click', click, true);
      addEventListener('auxclick', click, true);
    })();
    """
}

/// Which version `ArtifactMCPTools.pageErrors` speaks of: only the latest one's errors are kept, each once.
@MainActor
enum ArtifactPageErrors {
    static let most = 20
    private static var versions: [UUID: Int] = [:]

    static func begin(_ id: UUID, version: Int) {
        guard AereArtifacts.artifact(id)?.latestVersion == version, versions[id] != version else { return }
        versions[id] = version
        ArtifactMCPTools.pageErrors[id] = nil
    }

    /// The artifact was deleted: a view still showing it adds nothing more.
    static func forget(_ id: UUID) {
        versions[id] = nil
        ArtifactMCPTools.pageErrors[id] = nil
    }

    static func add(_ text: String, to id: UUID, version: Int) {
        guard versions[id] == version else { return }
        var list = ArtifactMCPTools.pageErrors[id] ?? []
        guard list.count < most, !list.contains(text) else { return }
        list.append(text)
        ArtifactMCPTools.pageErrors[id] = list
    }
}
