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
//    form posts or base changes. A page can load common libraries, and its only requests go to
//    those CDNs (a page could still put text in the address of one; the approved CSP allows that).
//  - the web view (`ArtifactWebView.configuration`) has a non-persistent data store and no bridge an agent's page can reach (Aere's
//    own pages, a design's canvas and a doc the person types in, tell what they do: `ArtifactCanvas`),
//    refuses navigation, popups and downloads, and gives no camera, microphone or location. A CSP doesn't cover WebRTC,
//    preconnect or WebTransport (tried 2026-12-14: both of the first reached a local server), so those WebKit features
//    are off. Content rules (`siteRules`) keep every site but the CDNs away once more, also where neither has a say.
//  - docs, diagrams and images are shown by Aere's own HTML (`ArtifactRender`), served here under dot names, with stricter rules
//    (`ArtifactRules.ownCSP`).
//

import AereAgentKit
import Foundation
import WebKit

@MainActor
final class ArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = ArtifactRules.scheme
    nonisolated static let csp = ArtifactRules.csp

    /// The CSP's sites again as WebKit's content rules: everything else is blocked.
    nonisolated static let siteRules = ArtifactRules.siteRules

    let artifactID: UUID
    let version: Int
    let storage: URL
    let kind: ArtifactKind
    let entry: String
    /// The frame of a design that is played (its file), instead of the canvas.
    let page: String?
    private var stopped = Set<ObjectIdentifier>()

    init(artifactID: UUID, version: Int, kind: ArtifactKind = .page, entry: String = "index.html", page: String? = nil, storage: URL? = nil) {
        self.artifactID = artifactID
        self.version = version
        self.kind = kind
        self.entry = entry
        self.page = page
        self.storage = storage ?? AereArtifacts.storage
    }

    /// The host of this handler's version, e.g. `3f2c…-v4`.
    nonisolated static func host(_ artifactID: UUID, version: Int) -> String { ArtifactRules.host(artifactID, version: version) }

    /// The address of a version's entry file.
    nonisolated static func url(_ artifactID: UUID, version: Int, entry: String) -> URL {
        ArtifactRules.url(artifactID, version: version, file: entry)!
    }

    /// The one address this view may load.
    var viewURL: URL { page.map { Self.url(artifactID, version: version, entry: $0) } ?? ArtifactRender.viewURL(artifactID, version: version, kind: kind, entry: entry) }

    /// The design's own page at `url`, while one is played: from one frame to the next.
    func played(_ url: URL?) -> String? {
        guard page != nil, let url, let file = Self.file(for: url, artifactID: artifactID, version: version), ArtifactDesign.isFile(file) else { return nil }
        return file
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
        if url.host?.lowercased() == ArtifactRules.kit {
            guard url.path == "/" + ArtifactRules.kitFile else { return fail(task, url) }
            return respond(task, url: url, data: Data(ArtifactKit.notebookCSS.utf8), mime: "text/css")
        }
        guard let file = Self.file(for: url, artifactID: artifactID, version: version) else { return fail(task, url) }
        let (artifactID, version, storage, kind, entry) = (artifactID, version, storage, kind, entry)
        Task { @MainActor in
            let found = await Task.detached(priority: .userInitiated) {
                Self.served(file, of: artifactID, version: version, kind: kind, entry: entry, storage: storage)
            }.value
            // (The task is kept until here, so no other one can have its key.)
            guard self.stopped.remove(key) == nil else { return }
            guard let found else { return self.fail(task, url) }
            self.respond(task, url: url, data: found.data, mime: found.mime)
        }
    }

    /// What a view gets for `file`, here and on a phone (`RemoteHostArtifacts`): made safe, or written by Aere. Nil: there is no such file.
    nonisolated static func served(_ file: String, of artifactID: UUID, version: Int, kind: ArtifactKind, entry: String, storage: URL) -> (data: Data, mime: String)? {
        let mime = mime(for: file)
        switch file {
        case ArtifactRender.scriptFile: return (Data(ArtifactRender.script.utf8), mime)
        case ArtifactRender.mermaidFile: return ArtifactRender.mermaidSource.map { ($0, mime) }
        case ArtifactRender.canvasFile: return ArtifactRender.canvasSource.map { ($0, mime) }
        case ArtifactRender.canvasStyleFile: return ArtifactRender.canvasStyle.map { ($0, mime) }
        case ArtifactRender.docFile: return ArtifactRender.docSource.map { ($0, mime) }
        case ArtifactRules.designFile where kind == .doc:
            guard let data = ArtifactFiles.data(artifactID, version: version, file: entry, storage: storage) else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            return (try? JSONEncoder().encode(RemoteDesignState(doc: text, html: ArtifactRender.docHTML(text)))).map { ($0, "application/json") }
        case ArtifactRules.designFile where kind.usesCanvas:
            let raw = ArtifactFiles.design(of: artifactID, version: version, storage: storage)
            let files = kind == .page ? ArtifactDesign.files(forPage: raw, entry: entry) : raw
            return files[entry] == nil && raw[entry] == nil ? nil : (try? JSONEncoder().encode(RemoteDesignState(files))).map { ($0, "application/json") }
        case ArtifactRender.viewFile where kind.usesCanvas:
            let raw = ArtifactFiles.design(of: artifactID, version: version, storage: storage)
            let files = kind == .page ? ArtifactDesign.files(forPage: raw, entry: entry) : raw
            guard files[entry] != nil || raw[entry] != nil else { return nil }
            return (withCSPMeta(Data(ArtifactRender.canvasHTML(files).utf8), ArtifactRules.canvasCSP(artifact: artifactID, version: version)), mime)
        case ArtifactRender.viewFile:
            guard !kind.usesCanvas, let data = ArtifactFiles.data(artifactID, version: version, file: entry, storage: storage) else { return nil }
            // (The header has the wider rules: where there are two, only what both let through is.)
            return (withCSPMeta(Data(ArtifactRender.viewHTML(kind: kind, entry: entry, data: data).utf8), ArtifactRules.ownCSP), mime)
        default:
            guard let data = ArtifactFiles.data(artifactID, version: version, file: file, storage: storage) else { return nil }
            if mime == "text/html" {
                // (A frame of a design or page, played: as its dials stand.)
                let dials = kind.usesCanvas ? ArtifactDesign(reading: ArtifactFiles.data(artifactID, version: version, file: ArtifactDesign.file, storage: storage)).dialledHTML : ""
                return isWideText(data) ? (data, "text/plain") : (withCSPMeta(data, then: dials), mime)
            }
            return (mime == "image/svg+xml" ? strippedSVG(data) : data, mime)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    private func respond(_ task: any WKURLSchemeTask, url: URL, data: Data, mime: String) {
        var headers = ArtifactRules.headers(type: mime, bytes: data.count)
        if kind.usesCanvas, url.path == "/\(ArtifactRender.viewFile)" {
            headers["Content-Security-Policy"] = ArtifactRules.canvasCSP(artifact: artifactID, version: version)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            return fail(task, url)
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: any WKURLSchemeTask, _ url: URL) {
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

    /// The page with Aere's CSP as its first element: right after a leading doctype (so it keeps standards mode), else
    /// at the very start. Never looks for <head>: one in a comment or a <header> would fool it, and the parser opens the
    /// head for a leading <meta> by itself.
    /// Whatever the encoding: the bytes of the <meta> read the same in all that a page can be shown in (the header says
    /// UTF-8, which only a UTF-16 or UTF-32 mark overrules: such a file is served as plain text).
    /// `then`: HTML of Aere's own that goes right after it.
    nonisolated static func withCSPMeta(_ data: Data, _ csp: String = csp, then more: String = "") -> Data {
        inserting("<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">" + more, in: data)
    }

    /// HTML of Aere's own at the very start of a page, after its doctype.
    nonisolated static func inserting(_ more: String, in data: Data) -> Data {
        guard !isWideText(data) else { return data }
        var html = [UInt8](data)
        if html.starts(with: [0xEF, 0xBB, 0xBF]) { html.removeFirst(3) }  // a byte order mark: the charset is in the header
        html.insert(contentsOf: Array(more.utf8), at: doctypeEnd(html))
        return Data(html)
    }

    /// Starts with the byte order mark of UTF-16 or UTF-32.
    nonisolated static func isWideText(_ data: Data) -> Bool {
        let start = [UInt8](data.prefix(4))
        return start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF]) || start == [0x00, 0x00, 0xFE, 0xFF]
    }

    /// Where a leading doctype (after spaces and comments) ends; 0: there is none. Comments end where the HTML parser
    /// ends them (`<!-->` is a whole one), so nothing the page holds is ever taken for part of a comment. One pass.
    nonisolated private static func doctypeEnd(_ html: [UInt8]) -> Int {
        var at = 0
        while true {
            while at < html.count, [0x20, 0x09, 0x0A, 0x0C, 0x0D].contains(html[at]) { at += 1 }
            if html.matches("<!--", at: at) {
                var end = at + 2
                while end < html.count, !html.matches("-->", at: end), end < at + 4 || !html.matches("--!>", at: end) { end += 1 }
                guard end < html.count else { return 0 }
                at = end + (html.matches("-->", at: end) ? 3 : 4)
            } else if html.matches("<!doctype", at: at) {
                return html[at...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 } ?? 0
            } else {
                return 0
            }
        }
    }

    /// An SVG shown as a diagram: scripts, event handlers and foreign objects removed (it is only ever an `<img>`, which
    /// runs nothing; this is the second lock), whatever their namespace prefix, and `javascript:` addresses, also written
    /// with character entities. One pass, so no file can make it slow.
    nonisolated static func strippedSVG(_ data: Data) -> Data {
        guard String(data: data, encoding: .utf8) != nil else { return Data() }
        let svg = [UInt8](data)
        var kept: [UInt8] = []
        kept.reserveCapacity(svg.count)
        var at = 0
        var unclosed = Set<UInt8>()  // a quote that has no partner further on
        while at < svg.count {
            let byte = svg[at]
            if byte == UInt8(ascii: "<"), let name = ["script", "foreignobject"].first(where: { svg.matches($0, at: svg.localName(at + 1)) }) {
                guard let tagEnd = svg[at...].firstIndex(of: UInt8(ascii: ">")) else { break }
                at = tagEnd + 1
                kept.append(0x20)  // so what stood around it doesn't become a tag of its own
                if svg[tagEnd - 1] == UInt8(ascii: "/") { continue }
                // Up to its closing tag; with none, the rest of the file goes.
                while at < svg.count, !(svg.matches("</", at: at) && svg.matches(name, at: svg.localName(at + 2))) { at += 1 }
                at = svg[at...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 } ?? svg.count
                continue
            }
            if svg.isSpace(at), let end = handlerEnd(svg, at, &unclosed) {
                at = end
                continue
            }
            if let end = svg.scriptAddressEnd(at) {
                kept += Array("removed:".utf8)
                at = end
                continue
            }
            kept.append(byte)
            at += 1
        }
        return Data(kept)
    }

    /// Where the event handler (` onload="…"`) that starts with the space at `start` ends.
    nonisolated private static func handlerEnd(_ svg: [UInt8], _ start: Int, _ unclosed: inout Set<UInt8>) -> Int? {
        guard svg.matches("on", at: start + 1) else { return nil }
        var at = start + 3
        let name = at
        while at < svg.count, (0x61...0x7A).contains(svg[at] | 0x20) { at += 1 }
        guard at > name else { return nil }
        while svg.isSpace(at) { at += 1 }
        guard at < svg.count, svg[at] == UInt8(ascii: "=") else { return nil }
        at += 1
        while svg.isSpace(at) { at += 1 }
        guard at < svg.count, svg[at] == UInt8(ascii: "\"") || svg[at] == UInt8(ascii: "'"), !unclosed.contains(svg[at]) else { return nil }
        let quote = svg[at]
        guard let end = svg[(at + 1)...].firstIndex(of: quote) else {
            unclosed.insert(quote)
            return nil
        }
        return end + 1
    }
}

/// The settings every artifact view uses.
@MainActor
enum ArtifactWebView {
    /// A fresh configuration for one view of one version: its own non-persistent data store and scheme handler.
    static func configuration(_ handler: any WKURLSchemeHandler) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: ArtifactSchemeHandler.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        shutOffSideChannels(configuration)
        return configuration
    }

    private static var rules: WKContentRuleList?

    /// Loads `url` once `ArtifactSchemeHandler.siteRules` are on `view`. (If they can't be made, on a full disk, it shows with the
    /// CSP and the switches alone, and the next load tries again. Nothing in a page can bring that about.)
    static func load(_ url: URL, in view: WKWebView) {
        func go(_ view: WKWebView) {
            // (One that was let go meanwhile stays empty.)
            guard view.navigationDelegate != nil else { return }
            if let rules { view.configuration.userContentController.add(rules) }
            view.load(URLRequest(url: url))
        }
        guard rules == nil else { return go(view) }
        Task { @MainActor [weak view] in
            let root = AereAppController.shared.launchOptions.isolatedStorageRoot.appendingPathComponent("ArtifactRules", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if let made = try? await WKContentRuleListStore(url: root)?.compileContentRuleList(forIdentifier: "aere-artifacts", encodedContentRuleList: ArtifactSchemeHandler.siteRules) {
                rules = made
            }
            if let view { go(view) }
        }
    }

    /// WebKit features that reach the network without asking the CSP.
    static let sideChannels: Set<String> = ["PeerConnectionEnabled", "WebTransportEnabled", "LinkPreconnect", "LinkPreconnectEarlyHintsEnabled",
                                            "LinkPrefetchEnabled", "SpeculationRulesPrefetchEnabled"]

    private static func shutOffSideChannels(_ configuration: WKWebViewConfiguration) {
        let preferences = configuration.preferences
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        if WKPreferences.responds(to: list), preferences.responds(to: set),
           let features = WKPreferences.perform(list)?.takeUnretainedValue() as? [NSObject] {
            typealias Setter = @convention(c) (NSObject, Selector, Bool, NSObject) -> Void
            let setter = unsafeBitCast(preferences.method(for: set), to: Setter.self)
            for feature in features where sideChannels.contains(feature.value(forKey: "key") as? String ?? "") { setter(preferences, set, false, feature) }
        }
        // Should a later WebKit drop those switches: a page's frames still get no WebRTC.
        configuration.userContentController.addUserScript(WKUserScript(source: ArtifactRules.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }

    /// Whether a navigation may happen inside the view: only its own first load and jumps inside that document.
    /// Everything else (a link click) is opened by the caller in a normal tab after showing its address.
    static func allows(_ action: WKNavigationAction, handler: ArtifactSchemeHandler) -> Bool {
        allows(action, viewURL: handler.viewURL, played: { handler.played($0) })
    }

    static func allows(_ action: WKNavigationAction, viewURL: URL?, played: (URL?) -> String?, allowsSrcdoc: Bool = false) -> Bool {
        guard let viewURL, let url = action.request.url, !action.shouldPerformDownload else { return false }
        if allowsSrcdoc,
           action.targetFrame?.isMainFrame == false,
           action.sourceFrame.isMainFrame,
           action.navigationType == .other,
           url.absoluteString == "about:srcdoc" {
            return true
        }
        guard action.targetFrame?.isMainFrame == true else { return false }
        return url.absoluteString.prefix { $0 != "#" } == viewURL.absoluteString || played(url) != nil
    }

    /// The links that may leave the sandbox (in a normal tab, or the mail app).
    nonisolated static func opensOutside(_ url: URL) -> Bool { ArtifactRules.opensOutside(url) }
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

private extension [UInt8] {
    /// Whether `word` (ASCII, lowercase) stands at `index`, in any case.
    nonisolated func matches(_ word: String, at index: Int) -> Bool {
        guard index >= 0, index + word.utf8.count <= count else { return false }
        var at = index
        for byte in word.utf8 {
            let here = self[at]
            guard here == byte || ((0x41...0x5A).contains(here) && here | 0x20 == byte) else { return false }
            at += 1
        }
        return true
    }

    /// Where the name of a tag that starts at `index` goes on after its namespace prefix ("svg:script").
    nonisolated func localName(_ index: Int) -> Int {
        var at = index, name = index
        while at < count, !isSpace(at), ![UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "/"), UInt8(ascii: "="), UInt8(ascii: "&")].contains(self[at]) {
            if self[at] == UInt8(ascii: ":") { name = at + 1 }
            at += 1
        }
        return name
    }

    /// Where "javascript:" that starts at `index` ends: in any case, with letters written as character entities, and with
    /// the tabs and line breaks an address may hold. Nil: something else stands there.
    nonisolated func scriptAddressEnd(_ index: Int) -> Int? {
        var at = index, isFirst = true
        for letter in "javascript:".utf8 {
            while true {
                guard at < count else { return nil }
                let (value, next) = self[at] == UInt8(ascii: "&") ? entity(at) : (UInt32(self[at]), at + 1)
                at = next
                if [0x09, 0x0A, 0x0D].contains(value), !isFirst { continue }
                guard value == UInt32(letter) || ((0x41...0x5A).contains(value) && value | 0x20 == UInt32(letter)) else { return nil }
                break
            }
            isFirst = false
        }
        return at
    }

    /// The character the entity at `index` (an "&") stands for and where it ends; the "&" itself when it is none.
    nonisolated private func entity(_ index: Int) -> (value: UInt32, end: Int) {
        for (name, value) in [("&colon;", UInt32(0x3A)), ("&tab;", 0x09), ("&newline;", 0x0A)] where matches(name, at: index) {
            return (value, index + name.utf8.count)
        }
        guard index + 1 < count, self[index + 1] == UInt8(ascii: "#") else { return (0x26, index + 1) }
        var at = index + 2
        let isHex = at < count && self[at] | 0x20 == UInt8(ascii: "x")
        if isHex { at += 1 }
        var value: UInt32 = 0
        let digits = at
        while at < count, let digit = Character(UnicodeScalar(self[at])).hexDigitValue, isHex || digit < 10 {
            value = Swift.min(value * (isHex ? 16 : 10) + UInt32(digit), 0x11_0000)
            at += 1
        }
        guard at > digits else { return (0x26, index + 1) }
        return (value, at < count && self[at] == UInt8(ascii: ";") ? at + 1 : at)
    }

    nonisolated func isSpace(_ index: Int) -> Bool { index < count && [0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D].contains(self[index]) }
}
