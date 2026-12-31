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
    /// What a design's canvas says (docs/features/designs.md).
    var onCanvas: ((ArtifactCanvas, [String: Any]) -> Void)?
    var onCanvasProblem: ((String) -> Void)?
    /// A design is played: the frame on screen now (its file).
    var onPlayed: ((String) -> Void)?
    /// The content of the version on screen: a design's version may be written again.
    private(set) var shownHash: String?
    /// The frame of a design that is played (its file), nil: its canvas.
    private(set) var playing: String?
    /// The canvas on screen; nil where there is none.
    private(set) var canvas: ArtifactCanvas?
    /// The canvas of a design, slides, or unified page, which has a zoom of its own (a doc one types in has none).
    var design: ArtifactCanvas? { currentKind.usesCanvas ? canvas : nil }
    /// Where the canvas before was, and what was picked there: the new one begins with it.
    private(set) var carried: Any?
    /// The width the page is laid out at, scaled down to fit (nil: the view's own width).
    var layoutWidth: CGFloat? { didSet { needsLayout = true } }
    /// The person's own zoom (⌘+ and ⌘−), over that.
    var zoom: Double = 1 { didSet { if zoom != oldValue { needsLayout = true } } }

    func stepZoom(_ direction: Int) -> Double {
        zoom = Workspace.zoomStep(direction, from: zoom)
        return zoom
    }

    /// The page is as wide as the view, however wide that is: a slide on a whole screen.
    var fillsWidth = false

    private var handler: ArtifactSchemeHandler?
    private var remoteHandler: RemoteArtifactSchemeHandler?
    private var remoteStore: RemoteArtifactStore?
    private var remotePlace: UUID?
    private var remoteRow: AereArtifactVersion?
    private var remoteKind: ArtifactKind?
    private var currentKind: ArtifactKind { handler?.kind ?? remoteHandler?.kind ?? .page }
    private var currentViewURL: URL? { handler?.viewURL ?? remoteHandler?.viewURL }
    private func playedFile(_ url: URL?) -> String? { handler?.played(url) ?? remoteHandler?.played(url) }
    private var errors: [String] = []
    /// The version shown before, kept on top until the new one has loaded (no flash of paper on a live update).
    private var previous: WKWebView?
    /// (PR D) The page on screen isn't `webView` yet.
    var isReplacing: Bool { previous != nil }
    private var scroll: CGPoint?
    private var loading = 0
    /// When a canvas whose process ended was begun again.
    private var restarts: [Date] = []

    override var isFlipped: Bool { true }

    /// Shows `version` (nil: the latest). `keepingScroll`: where the shown version was scrolled to is kept.
    /// `playing`: a design's or page's frame, as the real page it is.
    func show(_ id: UUID, version: Int?, keepingScroll: Bool = false, playing file: String? = nil) {
        guard let artifact = AereArtifacts.artifact(id), let row = AereArtifacts.version(version ?? artifact.latestVersion, of: id) else { return }
        remoteStore = nil
        remotePlace = nil
        remoteRow = nil
        remoteKind = nil
        beginShow(id: id, title: artifact.title, kind: artifact.kind, row: row, keepingScroll: keepingScroll, playing: file, remote: nil, place: nil)
    }

    /// Shows one version of a remote Mac's artifact in the same sandboxed canvas/viewer pipeline.
    func showRemote(_ id: UUID, title: String, kind: ArtifactKind, row: AereArtifactVersion, store: RemoteArtifactStore, place: UUID,
                    keepingScroll: Bool = false, playing file: String? = nil) {
        remoteStore = store
        remotePlace = place
        remoteRow = row
        remoteKind = kind
        beginShow(id: id, title: title, kind: kind, row: row, keepingScroll: keepingScroll, playing: file, remote: store, place: place)
    }

    private func beginShow(id: UUID, title: String, kind: ArtifactKind, row: AereArtifactVersion, keepingScroll: Bool, playing file: String?,
                           remote: RemoteArtifactStore?, place: UUID?) {
        let keeps = keepingScroll && artifactID == id
        loading += 1
        let round = loading
        nextPage = file
        if !keeps { carried = nil }
        guard keeps, let old = webView else {
            return load(id: id, title: title, kind: kind, row: row, replacing: nil, scroll: nil, remote: remote, place: place)
        }
        if let canvas {
            // (What was changed on it a moment ago is said first.)
            canvas.call("aereCanvas.flush(); return aereCanvas.view()") { [weak self] view in
                guard let self, round == self.loading else { return }
                self.carried = view ?? self.carried
                self.startAfterScroll(round, id: id, title: title, kind: kind, row: row, old: old, at: nil, remote: remote, place: place)
            }
        } else {
            old.evaluateJavaScript("[scrollX, scrollY]", in: nil, in: ArtifactPageWatcher.world) { [weak self] result in
                let at = (try? result.get()) as? [Double]
                // (From Play back to the canvas: that has a place of its own.)
                let isSame = (file != nil) == (self?.playing != nil)
                self?.startAfterScroll(round, id: id, title: title, kind: kind, row: row, old: old,
                                       at: at.flatMap { $0.count == 2 && isSame ? CGPoint(x: $0[0], y: $0[1]) : nil }, remote: remote, place: place)
            }
        }
        // A page stuck in a loop never answers: go on without its place.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.startAfterScroll(round, id: id, title: title, kind: kind, row: row, old: old, at: nil, remote: remote, place: place)
        }
    }

    private var nextPage: String?

    /// The version on screen was written again, or is another one now, with what this canvas shows.
    func adopt(_ row: AereArtifactVersion) {
        guard row.artifactID == artifactID else { return }
        (shownVersion, shownHash) = (row.version, row.sha256)
    }

    private var started = 0
    private func startAfterScroll(_ round: Int, id: UUID, title: String, kind: ArtifactKind, row: AereArtifactVersion, old: WKWebView, at: CGPoint?,
                                  remote: RemoteArtifactStore?, place: UUID?) {
        guard round == loading, started != round else { return }
        started = round
        load(id: id, title: title, kind: kind, row: row, replacing: old, scroll: at, remote: remote, place: place)
    }

    private func load(id: UUID, title: String, kind: ArtifactKind, row: AereArtifactVersion, replacing old: WKWebView?, scroll at: CGPoint?,
                      remote: RemoteArtifactStore?, place: UUID?) {
        dropPrevious()
        if let old {
            (previous, previousCanvas) = (old, canvas)
        } else {
            leave(webView, canvas)
        }
        canvas = nil
        scroll = at
        artifactID = id
        shownVersion = row.version
        shownHash = row.sha256
        playing = kind.usesCanvas ? nextPage : nil
        errors = []
        if remote == nil { ArtifactPageErrors.begin(id, version: row.version) }
        let configuration: WKWebViewConfiguration
        let viewURL: URL
        if let remote, let place {
            let remoteHandler = RemoteArtifactSchemeHandler(artifactID: id, version: row.version, place: place, store: remote,
                                                            kind: kind, entry: row.entry, page: playing, ownOnly: !kind.usesCanvas)
            self.handler = nil
            self.remoteHandler = remoteHandler
            configuration = ArtifactWebView.configuration(remoteHandler)
            viewURL = remoteHandler.viewURL
        } else {
            let handler = ArtifactSchemeHandler(artifactID: id, version: row.version, kind: kind, entry: row.entry, page: playing)
            self.remoteHandler = nil
            self.handler = handler
            configuration = ArtifactWebView.configuration(handler)
            viewURL = handler.viewURL
        }
        let view = ArtifactPageView(frame: bounds, configuration: configuration)
        ArtifactPageWatcher.install(in: configuration.userContentController, error: { [weak self, weak view] text in
            guard let self, let view, view === self.webView else { return }
            self.note(text)
        }, hover: { [weak self] url in self?.onHoverLink?(url) }, clicked: { [weak self, weak view] url in
            guard let self, let view, view === self.webView else { return }
            self.trustedClick = (url, Date())
        }, goes: { [weak self, weak view] url in
            guard let self, let view, view === self.webView, self.playedFile(url) != nil else { return }
            view.load(URLRequest(url: url))
        })
        if kind.isTypedIn, playing == nil {
            // The canvas (and a doc's page) is Aere's own page, and no script of the design's runs in it: this is no door for what an agent made.
            let canvas = ArtifactCanvas(row, view: view, remote: remote, remotePlace: place, remoteKind: kind)
            canvas.heard = { [weak self, weak canvas] message in
                guard let self, let canvas, canvas === self.canvas else { return }
                self.onCanvas?(canvas, message)
            }
            canvas.onProblem = { [weak self] in self?.onCanvasProblem?($0) }
            configuration.userContentController.add(ArtifactCanvasListener { [weak canvas] in canvas?.hear($0) }, contentWorld: .page, name: "aereCanvas")
            self.canvas = canvas
        }
        ArtifactCommentScript.install(in: configuration.userContentController) { [weak self, weak view] places in
            guard let self, let view, view === self.webView else { return }
            self.onPins?(places)
        }
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsMagnification = !kind.usesCanvas
        view.allowsLinkPreview = false
        ScribbleLabels.identify(view, "aere.artifact.surface", label: title)
        webView = view
        addSubview(view, positioned: .below, relativeTo: old)
        needsLayout = true
        onWebView?(view)
        ArtifactWebView.load(viewURL, in: view)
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
        // (Who was typing in it goes on typing.)
        if let previous, let webView, let window, (window.firstResponder as? NSView)?.isDescendant(of: previous) == true { window.makeFirstResponder(webView) }
        dropPrevious()
    }

    private var previousCanvas: ArtifactCanvas?

    private func dropPrevious() {
        leave(previous, previousCanvas)
        (previous, previousCanvas) = (nil, nil)
    }

    /// A canvas goes once it told what was changed on it last; anything else at once.
    private func leave(_ view: WKWebView?, _ canvas: ArtifactCanvas?) {
        guard let canvas, let view, canvas.view === view, canvas.isReady else { return drop(view) }
        view.isHidden = true
        canvas.heard = nil
        // (`canvas` and this view stay until then.)
        canvas.leave { [self] in
            drop(view)
            withExtendedLifetime(canvas) {}
        }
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
        dropPrevious()
        leave(webView, canvas)
        canvas = nil
        (webView, handler, remoteHandler, remoteStore, remotePlace, remoteRow, remoteKind, artifactID, shownVersion, shownHash, playing, scroll) = (nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil)
        carried = nil
        errors = []
    }

    override func layout() {
        super.layout()
        defer { onLayout?() }
        let own = design == nil ? zoom : 1
        for view in [previous, webView].compactMap({ $0 }) {
            guard let wide = layoutWidth, wide > 0, bounds.width > 0 else {
                view.pageZoom = own
                view.frame = bounds
                continue
            }
            // Zooming out gives the page a `wide` viewport in fewer points.
            let width = fillsWidth ? bounds.width : min(bounds.width, wide)
            view.pageZoom = width / wide * own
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
        if webView === self.webView,
           ArtifactWebView.allows(action, viewURL: currentViewURL, played: { playedFile($0) }, allowsSrcdoc: canvas != nil && currentKind.usesCanvas) {
            return decisionHandler(.allow)
        }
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

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === self.webView, let file = playedFile(webView.url) { onPlayed?(file) }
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
        settle()
        // The canvas begins again, with what is stored. (What was told is saved either way.)
        restarts = restarts.filter { Date().timeIntervalSince($0) < 60 }
        if canvas != nil, let artifactID, restarts.count < 3 {
            restarts.append(Date())
            if let remoteStore, let remotePlace, let remoteRow, let remoteKind {
                return showRemote(artifactID, title: remoteStore.artifactModel(artifactID)?.title ?? "Artifact", kind: remoteKind, row: remoteRow, store: remoteStore, place: remotePlace)
            }
            return show(artifactID, version: shownVersion)
        }
        note("The page stopped (it used too much memory or crashed).")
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
    private let goes: (URL) -> Void

    private init(error: @escaping (String) -> Void, hover: @escaping (URL?) -> Void, clicked: @escaping (URL?) -> Void, goes: @escaping (URL) -> Void) {
        self.error = error
        self.hover = hover
        self.clicked = clicked
        self.goes = goes
    }

    static func install(in controller: WKUserContentController, error: @escaping (String) -> Void, hover: @escaping (URL?) -> Void = { _ in },
                        clicked: @escaping (URL?) -> Void = { _ in }, goes: @escaping (URL) -> Void = { _ in }) {
        controller.add(ArtifactPageWatcher(error: error, hover: hover, clicked: clicked, goes: goes), contentWorld: world, name: "aereArtifact")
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
        } else if let url = body["goes"].flatMap(URL.init(string:)) {
            goes(url)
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
        // (A design that is played) What isn't a link and leads to another frame all the same.
        const goes = !href && e.type === 'click' && e.target?.closest?.('[data-goes-to]')?.getAttribute('data-goes-to');
        if (goes) try { webkit.messageHandlers.aereArtifact.postMessage({ goes: new URL(goes, document.baseURI).href }); } catch {}
      };
      addEventListener('click', click, true);
      addEventListener('auxclick', click, true);
    })();
    """
}

/// Hears a design's canvas.
final class ArtifactCanvasListener: NSObject, WKScriptMessageHandler {
    private let heard: ([String: Any]) -> Void
    init(_ heard: @escaping ([String: Any]) -> Void) { self.heard = heard }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        heard(body)
    }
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
