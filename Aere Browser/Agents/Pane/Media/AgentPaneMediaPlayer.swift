//
//  AgentPaneMediaPlayer.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) Plays a video or a sound in its tile once the person pressed it: WebKit's own player, which
//  reads every format a page can play. A page of its own with nothing in it but the player: no scripts, nothing kept, no
//  cookies. One plays at a time.
//

import AereAgentKit
import AppKit
import WebKit

/// There is nothing to scroll in the player's page, and WebKit keeps the wheel to itself all the same.
private final class ScrollsTheChat: WKWebView {
    override func scrollWheel(with event: NSEvent) { superview?.scrollWheel(with: event) }
}

final class AgentPaneMediaPlayer: NSView, WKNavigationDelegate {
    private static weak var playing: AgentPaneMediaPlayer?

    /// It can't be played.
    var onFailure: (() -> Void)?
    /// Another one plays now.
    var onStop: (() -> Void)?
    private let page: WKWebView
    /// Holds the page and the file it may read, and nothing else.
    private var folder: URL?
    private var watch: Task<Void, Never>?
    private var isStopped = false

    init(_ source: URL, type: AgentMediaType, dark: Bool) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = type.kind == .video
        page = ScrollsTheChat(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        page.navigationDelegate = self
        page.underPageBackgroundColor = type.kind == .video ? .black : AereTheme.Swatch.field.nsColor
        page.setAccessibilityIdentifier("aere.agentPane.media.player")
        addSubview(page)
        Self.playing?.stop()
        Self.playing = self
        watch = Task { [weak self] in
            let ready = await Task.detached(priority: .userInitiated) { Self.ready(source, type: type, dark: dark) }.value
            guard let self, !self.isStopped, let ready else {
                if case .page(let page)? = ready { try? FileManager.default.removeItem(at: page.deletingLastPathComponent()) }
                self?.fail()
                return
            }
            switch ready {
            case .page(let file):
                self.folder = file.deletingLastPathComponent()
                self.page.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
            case .text(let html): self.page.loadHTMLString(html, baseURL: nil)
            }
            await self.watchForFailure()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        watch?.cancel()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    static func stopAll() { playing?.stop() }

    private func stop() {
        guard !isStopped else { return }
        isStopped = true
        watch?.cancel()
        page.pauseAllMediaPlayback(completionHandler: nil)
        page.loadHTMLString("", baseURL: nil)
        if Self.playing === self { Self.playing = nil }
        removeFromSuperview()
        onStop?()
    }

    private func fail() {
        guard !isStopped else { return }
        onFailure?()
        stop()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopSoon() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        stopSoon()
    }

    /// Its row went or was folded, or the pane closed: no sound from a chat nobody sees. (Not while AppKit walks the views.)
    private func stopSoon() {
        guard !isStopped else { return }
        page.pauseAllMediaPlayback(completionHandler: nil)
        Task { self.stop() }
    }

    override func layout() {
        super.layout()
        page.frame = bounds
    }

    nonisolated static let folderPrefix = "aere-player-"

    private nonisolated enum Ready: Sendable {
        case page(URL)
        case text(String)
    }

    /// WebKit asks for it itself, so the name is looked up first: never this Mac or its network.
    nonisolated static func mayAsk(_ source: URL) -> Bool {
        LinkSafety.refusal(for: source).map { $0 == .actionLike } ?? true && source.host().map(LinkSafety.resolvesToPublicAddresses) == true
    }

    /// What the player loads; nil when it may not or can't.
    private nonisolated static func ready(_ source: URL, type: AgentMediaType, dark: Bool) -> Ready? {
        if source.isFileURL { return stage(source, type: type, dark: dark).map(Ready.page) }
        guard mayAsk(source) else { return nil }
        return .text(html(source.absoluteString, type: type, dark: dark))
    }

    /// A folder with the player's page and the file beside it: all that WebKit may read. The page's address.
    private nonisolated static func stage(_ source: URL, type: AgentMediaType, dark: Bool) -> URL? {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        let name = "media." + type.fileExtension
        let copy = folder.appendingPathComponent(name), page = folder.appendingPathComponent("player.html")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // (Another name for the same file; on another disk a copy.)
            do { try files.linkItem(at: source, to: copy) } catch { try files.copyItem(at: source, to: copy) }
            try Data(html(name, type: type, dark: dark).utf8).write(to: page)
            return page
        } catch {
            try? files.removeItem(at: folder)
            return nil
        }
    }

    nonisolated static func html(_ address: String, type: AgentMediaType, dark: Bool) -> String {
        let safe = address.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        let tag = type.kind == .audio ? "audio" : "video"
        let ground = type.kind == .video ? "#000" : String(format: "#%06X", AereTheme.Swatch.field.hex(dark: dark))
        return """
        <!doctype html><meta charset="utf-8"><meta name="referrer" content="no-referrer">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src file: https:\(LinkSafety.loopbackAllowedForTests ? " http:" : ""); style-src 'unsafe-inline'">
        <style>:root{color-scheme:\(dark ? "dark" : "light")}html,body{margin:0;height:100%;overflow:hidden;background:\(ground)}
        video,audio{display:block;width:100%;height:100%}</style><\(tag) id="m" src="\(safe)" controls autoplay playsinline></\(tag)>
        """
    }

    /// Looks for a while whether the player gave up (the page has no scripts to say so).
    private func watchForFailure() async {
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, !isStopped else { return }
            let state = try? await page.evaluateJavaScript("(() => { const m = document.getElementById('m'); return !m ? 0 : m.error ? 2 : m.readyState > 0 ? 1 : 0 })()",
                                                           in: nil, contentWorld: .defaultClient) as? Int
            if state == 1 { return }
            if state == 2 { return fail() }
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Only the page made here.
        let url = action.request.url
        let isOwn = url?.absoluteString == "about:blank" || (url?.isFileURL == true && url?.lastPathComponent == "player.html")
        decisionHandler(isOwn && action.targetFrame?.isMainFrame == true && !action.shouldPerformDownload ? .allow : .cancel)
    }
}
