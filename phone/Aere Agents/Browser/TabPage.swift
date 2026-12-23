//
//  TabPage.swift
//  Aere Agents
//
//  (iPhone browser) One tab's web page: WebKit, and what it asks of the app. Only what Apple documents, so that the App Store takes it.
//

import AereBrowserKit
import Foundation
import Observation
import UIKit
import WebKit

@Observable
final class TabPage: NSObject {
    /// The tab's.
    let id: UUID
    /// Whose cookies and sign-ins it uses.
    let website: UUID
    @ObservationIgnored let web: WKWebView
    @ObservationIgnored private weak var model: BrowserModel?
    @ObservationIgnored var used = Date()
    /// The tab whose page opened this one.
    @ObservationIgnored var opener: UUID?

    private(set) var url: URL?
    private(set) var progress = 0.0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var problem: PhonePageRules.Problem?
    /// What the page asks with a box of its own.
    private(set) var question: Question?
    /// A file that arrived, to be kept or sent on.
    var file: DownloadedFile?

    struct Question: Identifiable {
        enum Kind { case alert, confirm, prompt(String), leave(URL) }
        let id = UUID()
        let kind: Kind
        let title: String
        let text: String
        /// Called once, whatever happens. Nil: the person said no.
        let answer: (String?) -> Void
    }

    struct DownloadedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    /// A page was asked for and hasn't answered yet: until then the old one is on screen.
    @ObservationIgnored private var isOnItsWay = false
    @ObservationIgnored private var failed: URL?
    @ObservationIgnored private var hasCrashed = false
    @ObservationIgnored private var lastCrash = Date.distantPast
    @ObservationIgnored private var visited: URL?
    @ObservationIgnored private var downloads: [ObjectIdentifier: URL] = [:]

    init(id: UUID, website: UUID, model: BrowserModel, configuration given: WKWebViewConfiguration? = nil) {
        self.id = id
        self.website = website
        self.model = model
        let configuration = given ?? WKWebViewConfiguration()
        if given == nil {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: website)
            // Sites that look for Safari's name give others an old page. It is WebKit, as Safari is.
            configuration.applicationNameForUserAgent = "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Mobile/15E148 Safari/604.1"
            configuration.allowsInlineMediaPlayback = true
            configuration.defaultWebpagePreferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP
        }
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsLinkPreview = true
        #if DEBUG
        web.isInspectable = true
        #endif
        let pull = UIRefreshControl()
        pull.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        web.scrollView.refreshControl = pull
        watch(\.url)
        watch(\.title)
        watch(\.isLoading)
        watch(\.estimatedProgress)
        watch(\.canGoBack)
        watch(\.canGoForward)
    }

    private func watch<Value>(_ path: KeyPath<WKWebView, Value>) {
        watching.append(web.observe(path) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } })
    }

    private func refresh() {
        isLoading = web.isLoading
        progress = web.estimatedProgress
        canGoBack = web.canGoBack
        canGoForward = web.canGoForward
        if !isLoading { web.scrollView.refreshControl?.endRefreshing() }
        // Until the new page is there, the old one's address stays: a page could otherwise show itself under an address that never answers.
        guard !isOnItsWay else { return }
        url = web.url
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let model else { return }
        let title = web.title.flatMap { $0.isEmpty ? nil : $0 }
        model.browser.change { $0.moved(id, to: url, title: title) }
        guard let profile = model.sidebar[id].flatMap({ model.sidebar.profile(of: $0) })?.id else { return }
        if visited != url, !isLoading {
            visited = url
            model.browser.store.visited(url, title: title ?? "", profile: profile)
        } else if visited == url, let title {
            model.browser.store.name(url, title, profile: profile)
        }
    }

    // MARK: Going

    func load(_ url: URL) {
        problem = nil
        failed = nil
        self.url = url
        web.load(URLRequest(url: url))
    }

    func reload() {
        if let failed { load(failed) } else if web.url == nil, let url { load(url) } else { web.reload() }
        problem = nil
    }

    /// It is on screen again. iOS may have ended it meanwhile.
    func showAgain() {
        guard hasCrashed else { return }
        hasCrashed = false
        reload()
    }

    /// The tab is closed or its page isn't kept.
    func end() {
        answer(nil)
        watching = []
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.removeFromSuperview()
    }

    // MARK: Questions

    private func ask(_ kind: Question.Kind, title: String, text: String) async -> String? {
        // One box at a time, and only for the page that is on screen: another one can't talk over it.
        guard question == nil, model?.page === self else { return nil }
        return await withCheckedContinuation { done in
            question = Question(kind: kind, title: title, text: text) { done.resume(returning: $0) }
        }
    }

    func answer(_ text: String?) {
        let asked = question
        question = nil
        asked?.answer(text)
    }

    private func host(of frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin.host
        return origin.isEmpty ? "This page" : origin
    }

    private func fail(_ error: any Error) {
        isOnItsWay = false
        let error = error as NSError
        // (WebKit's own errors have the same numbers in another domain; those are "it became a download" and "stopped by us".)
        let isNetwork = error.domain == NSURLErrorDomain
        let address = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? web.url ?? url
        guard isNetwork, let problem = PhonePageRules.problem(code: error.code, host: PhonePageRules.shownHost(address)) else { return refresh() }
        failed = address
        url = address
        self.problem = problem
        refreshStateOnly()
    }

    private func refreshStateOnly() {
        isLoading = web.isLoading
        canGoBack = web.canGoBack
        canGoForward = web.canGoForward
        web.scrollView.refreshControl?.endRefreshing()
    }
}

// MARK: - Where it goes

extension TabPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.shouldPerformDownload { return (.download, preferences) }
        // (No target: a new window. `createWebViewWith` decides about that one.)
        switch PhonePageRules.answer(for: action.request.url, isMainFrame: action.targetFrame?.isMainFrame ?? true, isTouched: action.navigationType == .linkActivated) {
        case .load: return (.allow, preferences)
        case .refuse: return (.cancel, preferences)
        case .ask(let url):
            // Answered at once: the page doesn't wait for the person.
            Task { await self.leave(to: url) }
            return (.cancel, preferences)
        }
    }

    private func leave(to url: URL) async {
        let words = PhonePageRules.question(for: url, from: web.url)
        guard await ask(.leave(url), title: words.title, text: words.detail) != nil else { return }
        if await !UIApplication.shared.open(url) { model?.say("No app on this iPhone opens that") }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let isFile = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        return isFile || !response.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isOnItsWay = true
        problem = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isOnItsWay = false
        failed = nil
        problem = nil
        // A box of the page that is gone.
        answer(nil)
        refresh()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { refresh() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { fail(error) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        answer(nil)
        // Once by itself. A page that ends again within a minute would go on doing so.
        if model?.page === self, UIApplication.shared.applicationState == .active {
            if Date().timeIntervalSince(lastCrash) > 60 { reload() } else {
                failed = web.url ?? url
                problem = PhonePageRules.Problem(title: "This page keeps stopping", detail: "It may need more memory than this iPhone has free.")
            }
            lastCrash = Date()
        } else { hasCrashed = true }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
}

// MARK: - What it asks

extension TabPage: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        switch PhonePageRules.answer(for: action.request.url ?? URL(string: "about:blank"), isMainFrame: true, isTouched: action.navigationType == .linkActivated) {
        case .load: return model?.makePage(for: configuration, from: self)?.web
        case .refuse: return nil
        case .ask(let url):
            Task { await self.leave(to: url) }
            return nil
        }
    }

    func webViewDidClose(_ webView: WKWebView) {
        // Only a window a page opened may be closed by a page.
        guard let opener else { return }
        let wasShown = model?.page === self
        model?.close(id)
        if wasShown, model?.sidebar[opener] != nil { model?.show(opener) }
        model?.dismissNote()
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(.alert, title: "\(host(of: frame)) says", text: PhonePageRules.dialog(message))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(.confirm, title: "\(host(of: frame)) asks", text: PhonePageRules.dialog(message)) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await ask(.prompt(defaultText ?? ""), title: "\(host(of: frame)) asks", text: PhonePageRules.dialog(prompt))
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement element: WKContextMenuElementInfo, completionHandler: @escaping @MainActor @Sendable (UIContextMenuConfiguration?) -> Void) {
        guard let url = element.linkURL, PhonePageRules.answer(for: url, isMainFrame: true, isTouched: false) == .load else { return completionHandler(nil) }
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            let open = UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.square.on.square")) { _ in self?.model?.open(url, behind: true) }
            return UIMenu(children: [open] + suggested)
        })
    }
}

// MARK: - Files

extension TabPage: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        // A folder of its own: two files may have one name, and WebKit doesn't write over one.
        let folder = URL.temporaryDirectory.appending(path: "downloads/\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let name = (suggestedFilename as NSString).lastPathComponent
        let file = folder.appending(path: name.isEmpty || name == ".." ? "File" : name, directoryHint: .notDirectory)
        downloads[ObjectIdentifier(download)] = file
        model?.say("Getting \(file.lastPathComponent)")
        isOnItsWay = false
        refresh()
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        guard let model else { return }
        if model.page === self, model.screen == .page { model.dismissNote(); file = DownloadedFile(url: url); return }
        model.say("\(url.lastPathComponent) is here", button: "Show") { [weak self] in
            guard let self else { return }
            model.show(id)
            file = DownloadedFile(url: url)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let name = downloads.removeValue(forKey: ObjectIdentifier(download))?.lastPathComponent
        model?.say("\(name ?? "The file") didn\u{2019}t arrive", detail: "Try again from the page.")
    }
}
