//
//  ArtifactDrawing.swift
//  Aere Browser
//
//  An artifact drawn where nobody sees it, in the same sandbox as on screen: a frame of a design as the real page it is, a whole canvas, or
//  a page. For an agent that looks its work over (`read_artifact` with `picture`), and for the pictures and PDFs the person saves
//  (`ArtifactDesignExport`). With what is plainly wrong on the page, said in words.
//

import AereAgentKit
import AppKit
import WebKit

@MainActor
final class ArtifactDrawing: NSObject, WKNavigationDelegate {
    /// A page taller than this is cut.
    static let tallest: CGFloat = 8_000
    static let board = CGSize(width: 1_600, height: 1_000)
    /// For all of it: a page whose script never ends answers nothing.
    static var limit: Duration = .seconds(20)

    private let handler: ArtifactSchemeHandler
    private let view: WKWebView
    /// The frame has a height of its own: no more than that shows.
    private let height: CGFloat?
    private(set) var problems: [String] = []
    private var loaded: CheckedContinuation<Bool, Never>?
    private var ends: ContinuousClock.Instant?

    /// `file`: a frame of a design (nil: its canvas). The width is the frame's own; a page's is 1,280.
    init(_ artifact: AereArtifact, _ row: AereArtifactVersion, file: String? = nil, design: ArtifactDesign? = nil) {
        let frame = design?.frames.first { $0.file == file }
        let isBoard = artifact.kind.usesCanvas && file == nil
        handler = ArtifactSchemeHandler(artifactID: artifact.id, version: row.version, kind: artifact.kind, entry: row.entry, page: file)
        height = frame?.height.map { CGFloat($0) }
        let size = isBoard ? Self.board : CGSize(width: CGFloat(frame?.width ?? 1_280), height: min(height ?? 900, Self.tallest))
        let configuration = ArtifactWebView.configuration(handler)
        view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        super.init()
        ArtifactPageWatcher.install(in: configuration.userContentController, error: { [weak self] text in
            guard let self, self.problems.count < ArtifactPageErrors.most, !self.problems.contains(text) else { return }
            self.problems.append(text)
        })
        view.appearance = NSAppearance(named: .aqua)
        view.navigationDelegate = self
    }

    /// What `body` makes, or a refusal once the time is up.
    private func inTime<T>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let now = ContinuousClock.now, end = max(ends ?? now + Self.limit, now + min(Self.limit, .seconds(3)))
        ends = end
        return try await withCheckedThrowingContinuation { continuation in
            var isOver = false
            func finish(_ result: Result<T, any Error>) {
                guard !isOver else { return }
                isOver = true
                continuation.resume(with: result)
            }
            let work = Task { @MainActor in
                do { finish(.success(try await body())) } catch { finish(.failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(until: end, clock: .continuous)
                work.cancel()
                finish(.failure(ArtifactRefusal("It took too long: something on the page doesn’t end.")))
            }
        }
    }

    /// Loads it, waits until it stands, and gives it the height of what is on it.
    func stand() async throws { try await inTime { try await self.standing() } }

    private func standing() async throws {
        let done = await withCheckedContinuation { continuation in
            loaded = continuation
            ArtifactWebView.load(handler.viewURL, in: view)
        }
        guard done else { throw ArtifactRefusal("It didn't load.") }
        let isPage = handler.page != nil
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(isPage ? 300 : 50))  // (a page gets a moment for its scripts and fonts)
            if isPage { break }
            let ready = try? await view.evaluateJavaScript("document.documentElement.dataset.aereReady ?? ''", in: nil, contentWorld: ArtifactPageWatcher.world)
            if ready as? String == "1" { break }
        }
        guard !(handler.kind.usesCanvas && handler.page == nil) else { return }
        // (Where scroll bars always show, one would make a tall page narrower than its frame.)
        _ = try? await view.evaluateJavaScript(Self.noBars, in: nil, contentWorld: ArtifactPageWatcher.world)
        if let found = try? await view.evaluateJavaScript(Self.look, in: nil, contentWorld: ArtifactPageWatcher.world) as? [String] {
            problems += found.map { AgentAttentionCaption.singleLine($0, limit: 200) }.prefix(20)
        }
        guard height == nil,
              let tall = try? await view.evaluateJavaScript("Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)", in: nil,
                                                            contentWorld: ArtifactPageWatcher.world) as? NSNumber else { return }
        view.frame.size.height = min(Self.tallest, max(200, CGFloat(tall.doubleValue)))
        try await Task.sleep(for: .milliseconds(120))
    }

    /// `width`: of the picture, in pixels (nil: two for each point).
    func png(width: CGFloat? = nil) async throws -> Data {
        let configuration = WKSnapshotConfiguration()
        let wide = (width ?? view.bounds.width * 2) / (NSScreen.main?.backingScaleFactor ?? 2)
        configuration.snapshotWidth = NSNumber(value: Double(wide))
        let view = view
        let image = try await inTime { try await view.takeSnapshot(configuration: configuration) }
        guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) else { throw ArtifactRefusal("The picture couldn’t be made.") }
        return png
    }

    func pdf() async throws -> Data {
        let view = view
        return try await inTime { try await WebKitTab.createPDF(view, rect: view.bounds) }
    }

    /// The words on a slide, for a file where they can be changed. They are gone from the page then: what is drawn next is what stands behind them.
    func takeWords() async throws -> [SlidesFile.Words] {
        guard let script = Self.words else { throw ArtifactRefusal("The words couldn’t be read.") }
        let view = view
        let said = try await inTime { try await view.evaluateJavaScript(script, in: nil, contentWorld: ArtifactPageWatcher.world) as? String }
        guard let said, let words = try? JSONDecoder().decode([SlidesFile.Words].self, from: Data(said.utf8)) else { throw ArtifactRefusal("The words couldn’t be read.") }
        return words
    }

    private static let words = Bundle.main.url(forResource: "slide-words", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    func end() {
        finish(false)
        view.stopLoading()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    private func finish(_ isLoaded: Bool) {
        loaded?.resume(returning: isLoaded)
        loaded = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // (Only itself: a page that goes somewhere by itself stays.)
        decisionHandler(ArtifactWebView.allows(action, handler: handler) && loaded != nil ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }

    static let noBars = #"""
    (() => {
      const style = document.createElement('style');
      style.textContent = 'html::-webkit-scrollbar, body::-webkit-scrollbar { display: none }';
      document.documentElement.append(style);
      return true;
    })()
    """#

    // MARK: What is plainly wrong

    /// Pictures that didn't come, a page wider than it should be, words that are cut off, too pale or too small.
    static let look = #"""
    (() => {
      const said = [], say = (text) => { if (said.length < 20 && !said.includes(text)) said.push(text); };
      const name = (el) => {
        const words = (el.innerText || el.getAttribute('aria-label') || el.getAttribute('alt') || '').trim().replace(/\s+/g, ' ').slice(0, 40);
        return `<${el.localName}${el.id ? '#' + el.id : ''}>` + (words ? ` "${words}"` : '');
      };
      const wide = document.documentElement.clientWidth;
      if (document.documentElement.scrollWidth > wide + 1) say(`The page is ${document.documentElement.scrollWidth} px wide in a frame of ${wide} px: something sticks out at the right.`);
      for (const img of document.images) if (!img.complete || !img.naturalWidth) say(`This picture doesn't show: ${(img.getAttribute('src') || 'no address').slice(0, 80)}`);
      const rgb = (text) => { const n = (text.match(/[\d.]+/g) || []).map(Number); return text.startsWith('rgb') && n.length > 2 ? [n[0], n[1], n[2], n[3] ?? 1] : null; };
      const light = ([r, g, b]) => { const [x, y, z] = [r, g, b].map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }); return 0.2126 * x + 0.7152 * y + 0.0722 * z; };
      const behind = (el) => {
        for (let at = el; at; at = at.parentElement) {
          const style = getComputedStyle(at), colour = rgb(style.backgroundColor);
          if (style.backgroundImage !== 'none') return null;
          if (colour && colour[3] > 0.99) return colour;
          if (colour && colour[3] > 0) return null;
        }
        return [255, 255, 255, 1];
      };
      let seen = 0;
      for (const el of document.body ? document.body.querySelectorAll('*') : []) {
        if (++seen > 4000) break;
        const own = [...el.childNodes].some((node) => node.nodeType === 3 && node.data.trim());
        if (!own) continue;
        const style = getComputedStyle(el), box = el.getBoundingClientRect();
        if (!box.width || !box.height || style.visibility === 'hidden' || +style.opacity < 0.1) continue;
        if (parseFloat(style.fontSize) < 9) say(`Very small words (${style.fontSize}): ${name(el)}`);
        if (style.overflowX !== 'visible' && style.textOverflow !== 'ellipsis' && !['auto', 'scroll'].includes(style.overflowX) && el.scrollWidth > el.clientWidth + 2) say(`Words are cut off: ${name(el)}`);
        const ink = rgb(style.color), paper = behind(el);
        if (ink && ink[3] > 0.99 && paper) {
          const [a, b] = [light(ink), light(paper)], contrast = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
          if (contrast < 3) say(`Hard to read (contrast ${contrast.toFixed(1)}): ${name(el)}`);
        }
      }
      return said;
    })()
    """#

    /// Broken intra-design link targets in `file` (raw target strings, capped at 10).
    nonisolated static func brokenLinkTargets(_ files: [String: Data], in file: String) -> [String] {
        guard let page = files[file].map({ String(decoding: $0, as: UTF8.self) }) else { return [] }
        let folder = file.contains("/") ? String(file[..<file.lastIndex(of: "/")!]) + "/" : ""
        let base = URL(string: "http://design/\(folder)")
        var loose: [String] = []
        for match in page.matches(of: #/(?:href|data-goes-to)\s*=\s*["']([^"'#?:]+\.html?)["'#?]/#) {
            let target = String(match.1)
            if target.hasPrefix("//") { continue }
            let path = (URL(string: target, relativeTo: base)?.standardized.path ?? "").dropFirst()
            if files[String(path)] == nil, !loose.contains(target) { loose.append(target) }
        }
        return Array(loose.prefix(10))
    }

    /// A design's links to frames that aren't there.
    nonisolated static func looseEnds(_ files: [String: Data], in file: String) -> [String] {
        brokenLinkTargets(files, in: file).map { "A link leads to \($0), which isn't in the design." }
    }
}
