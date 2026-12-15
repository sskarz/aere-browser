//
//  ArtifactSchemeHandler.swift
//  Aere Browser
//
//  (Agent experience PR C, 2026-12-15) Agent-made HTML is untrusted. The viewer and the artifact tab show it through
//  this sandbox:
//
//  - its own `aere-artifact://` scheme served from Aere's storage. Each view has its own handler bound to ONE artifact
//    version (host `<artifact-id>-v<n>`), so only that version's files resolve; `..`, links and absolute paths are
//    refused, and so is every other artifact. `aere-artifact://kit/notebook.css` is Aere's kit stylesheet.
//  - a Content-Security-Policy on every response (header, and a <meta> in HTML so it holds even if a header is
//    dropped): scripts, styles and fonts only from the page itself and a few CDNs; no fetch/XHR/WebSocket, frames,
//    form posts or base changes. A page can load common libraries but can never send data anywhere.
//  - the web view (`ArtifactWebView.configuration`) has a non-persistent data store, no Aere bridge or user scripts of
//    the page's, refuses navigation, popups and downloads, and asks for no camera, microphone or location.
//

import Foundation
import WebKit

@MainActor
final class ArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "aere-artifact"

    nonisolated static let csp = "default-src 'none'; "
        + "script-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net https://unpkg.com https://cdnjs.cloudflare.com; "
        + "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com https://cdn.jsdelivr.net aere-artifact://kit; "
        + "font-src 'self' data: https://fonts.gstatic.com; img-src 'self' data: blob:; media-src 'self' data: blob:; "
        + "connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'"

    let artifactID: UUID
    let version: Int
    let storage: URL
    private var stopped = Set<ObjectIdentifier>()

    init(artifactID: UUID, version: Int, storage: URL? = nil) {
        self.artifactID = artifactID
        self.version = version
        self.storage = storage ?? AereArtifacts.storage
    }

    /// The host of this handler's version, e.g. `3f2c…-v4`.
    nonisolated static func host(_ artifactID: UUID, version: Int) -> String { "\(artifactID.uuidString.lowercased())-v\(version)" }

    /// The address of a version's entry file.
    static func url(_ artifactID: UUID, version: Int, entry: String) -> URL {
        URL(string: "\(scheme)://\(host(artifactID, version: version))/\(entry.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry)")!
    }

    /// Which file a request asks for (nil: not one this view may load).
    nonisolated static func file(for url: URL, artifactID: UUID, version: Int) -> String? {
        guard url.scheme == scheme, url.host?.lowercased() == host(artifactID, version: version) else { return nil }
        // `url.path` is already percent-decoded; a decoded "..", "\" or "/" segment is refused.
        let path = String(url.path.drop { $0 == "/" })
        guard ArtifactFiles.isSafeRelative(path) else { return nil }
        return path
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url ?? URL(string: "about:blank")!
        let key = ObjectIdentifier(task)
        stopped.remove(key)
        if url.host?.lowercased() == "kit" {
            guard url.path == "/notebook.css" else { return fail(task, url) }
            return respond(task, url: url, data: Data(ArtifactKit.notebookCSS.utf8), mime: "text/css")
        }
        guard let file = Self.file(for: url, artifactID: artifactID, version: version) else { return fail(task, url) }
        let (artifactID, version, storage) = (artifactID, version, storage)
        Task { @MainActor in
            let data = await Task.detached(priority: .userInitiated) {
                ArtifactFiles.data(artifactID, version: version, file: file, storage: storage)
            }.value
            guard !self.stopped.contains(key) else { return }
            guard var data else { return self.fail(task, url) }
            let mime = Self.mime(for: file)
            if mime == "text/html" { data = Self.withCSPMeta(data) }
            if mime == "image/svg+xml" { data = Self.strippedSVG(data) }
            self.respond(task, url: url, data: data, mime: mime)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private func respond(_ task: any WKURLSchemeTask, url: URL, data: Data, mime: String) {
        let headers = ["Content-Type": mime + (mime.hasPrefix("text/") || mime == "image/svg+xml" ? "; charset=utf-8" : ""),
                       "Content-Length": String(data.count),
                       "Content-Security-Policy": Self.csp,
                       "X-Content-Type-Options": "nosniff",
                       "Cache-Control": "no-store"]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            return fail(task, url)
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: any WKURLSchemeTask, _ url: URL) {
        guard !stopped.contains(ObjectIdentifier(task)) else { return }
        if let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1",
                                          headerFields: ["Content-Type": "text/plain", "Content-Security-Policy": Self.csp]) {
            task.didReceive(response)
            task.didReceive(Data())
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.fileDoesNotExist))
        }
    }

    nonisolated static func mime(for file: String) -> String {
        switch (file as NSString).pathExtension.lowercased() {
        case "html", "htm": "text/html"
        case "css": "text/css"
        case "js", "mjs": "text/javascript"
        case "json": "application/json"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "woff2": "font/woff2"
        case "woff": "font/woff"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "mp4": "video/mp4"
        case "webm": "video/webm"
        case "mp3": "audio/mpeg"
        case "md", "mmd", "txt": "text/plain"
        default: "application/octet-stream"
        }
    }

    /// The page with Aere's CSP as its first <meta> (after <head>, or at the start of the document).
    nonisolated static func withCSPMeta(_ data: Data) -> Data {
        guard let html = String(data: data, encoding: .utf8) else { return data }
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">"
        if let head = html.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: meta, at: head.upperBound)
            return Data(copy.utf8)
        }
        if let doctype = html.range(of: "<!doctype[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: "<head>" + meta + "</head>", at: doctype.upperBound)
            return Data(copy.utf8)
        }
        return Data(("<head>" + meta + "</head>" + html).utf8)
    }

    /// An SVG shown as a diagram: scripts, event handlers and foreign objects removed.
    nonisolated static func strippedSVG(_ data: Data) -> Data {
        guard var text = String(data: data, encoding: .utf8) else { return Data() }
        for pattern in ["<script[\\s\\S]*?</script\\s*>", "<script[^>]*/>", "<foreignObject[\\s\\S]*?</foreignObject\\s*>",
                        "\\son[a-zA-Z]+\\s*=\\s*\"[^\"]*\"", "\\son[a-zA-Z]+\\s*=\\s*'[^']*'", "javascript:"] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return Data(text.utf8)
    }
}

/// The settings every artifact view uses.
@MainActor
enum ArtifactWebView {
    /// A fresh configuration for one view of one version: its own non-persistent data store and scheme handler.
    static func configuration(_ handler: ArtifactSchemeHandler) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: ArtifactSchemeHandler.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        return configuration
    }

    /// Whether a navigation may happen inside the view: only its own first load (and same-document jumps).
    /// Everything else (a link click) is opened by the caller in a normal tab after showing its address.
    static func allows(_ action: WKNavigationAction, handler: ArtifactSchemeHandler) -> Bool {
        guard let url = action.request.url else { return false }
        if action.targetFrame?.isMainFrame == false { return false }
        if url.scheme == ArtifactSchemeHandler.scheme,
           ArtifactSchemeHandler.file(for: url, artifactID: handler.artifactID, version: handler.version) != nil,
           action.navigationType == .other || action.navigationType == .reload {
            return true
        }
        return url.absoluteString == "about:blank"
    }
}

/// (Agent experience PR C) `aere-artifact://kit/notebook.css`: Aere's notebook look for agent pages, built from
/// `AereTheme`'s swatches so it can't drift.
enum ArtifactKit {
    nonisolated static var notebookCSS: String {
        func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
        typealias S = AereTheme.Swatch
        func vars(_ pick: (S) -> UInt32) -> String {
            """
              --aere-paper: \(hex(pick(S.paper)));
              --aere-card: \(hex(pick(S.card)));
              --aere-ink: \(hex(pick(S.ink)));
              --aere-ink-2: \(hex(pick(S.inkSecondary)));
              --aere-ink-faint: \(hex(pick(S.inkFaint)));
              --aere-accent: \(hex(pick(S.accent)));
              --aere-dots: \(hex(pick(S.dots)));
              --aere-radius: 10px;
              --aere-shadow: 4px 4px 0 \(hex(pick(S.ink)));
            """
        }
        return """
        /* Aere kit: notebook.css (served by Aere; values from AereTheme). */
        :root {
        \(vars(\.light))
          color-scheme: light dark;
          --aere-font: -apple-system, "SF Pro Text", system-ui, sans-serif;
          --aere-mono: ui-monospace, "SF Mono", Menlo, monospace;
        }
        @media (prefers-color-scheme: dark) {
          :root {
        \(vars(\.dark))
          }
        }
        html { background: var(--aere-paper); color: var(--aere-ink); font-family: var(--aere-font); }
        .aere-dots {
          background-color: var(--aere-paper);
          background-image: radial-gradient(var(--aere-dots) 1px, transparent 1.2px);
          background-size: 18px 18px;
        }
        .aere-card {
          background: var(--aere-card); color: var(--aere-ink);
          border: 1.5px solid var(--aere-ink); border-radius: var(--aere-radius);
          box-shadow: var(--aere-shadow); padding: 16px 18px;
        }
        .aere-button {
          display: inline-flex; align-items: center; gap: 6px; cursor: pointer;
          font: 600 13px/1 var(--aere-font); color: var(--aere-ink); background: var(--aere-card);
          border: 1.5px solid var(--aere-ink); border-radius: 999px; padding: 7px 14px;
          box-shadow: 2px 2px 0 var(--aere-ink);
        }
        .aere-button:active { transform: translate(2px, 2px); box-shadow: none; }
        .aere-button.primary { background: var(--aere-ink); color: var(--aere-paper); }
        .aere-chip {
          display: inline-flex; align-items: center; gap: 4px; font: 500 11px/1 var(--aere-font);
          color: var(--aere-ink-2); border: 1px solid var(--aere-ink-faint); border-radius: 999px; padding: 3px 8px;
        }
        .aere-accent { color: var(--aere-accent); }
        h1, h2, h3 { color: var(--aere-ink); }
        a { color: var(--aere-accent); }
        hr { border: 0; border-top: 1px solid var(--aere-ink-faint); }
        """
    }
}
