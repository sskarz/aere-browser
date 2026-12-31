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
    /// Attribute-aware single-pass scan: ignores comments, `<script>`/`<style>` contents, and unrelated attributes
    /// such as `data-href`; accepts uppercase names and double-, single-, or unquoted values.
    nonisolated static func brokenLinkTargets(_ files: [String: Data], in file: String) -> [String] {
        guard let page = files[file].map({ String(decoding: $0, as: UTF8.self) }) else { return [] }
        let folder = file.contains("/") ? String(file[..<file.lastIndex(of: "/")!]) + "/" : ""
        let base = URL(string: "http://design/\(folder)")
        var loose: [String] = []
        var seen = Set<String>()
        let bytes = Array(page.utf8)
        let n = bytes.count
        var i = 0

        func isASCIIAlpha(_ b: UInt8) -> Bool { (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) }
        func isNameByte(_ b: UInt8) -> Bool { isASCIIAlpha(b) || (0x30...0x39).contains(b) || b == 0x2D || b == 0x5F || b == 0x3A }
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C }
        func lowerByte(_ b: UInt8) -> UInt8 { (0x41...0x5A).contains(b) ? b + 32 : b }
        func matchesLiteral(_ pos: Int, _ asciiLower: [UInt8]) -> Bool {
            guard pos + asciiLower.count <= n else { return false }
            for k in 0..<asciiLower.count where lowerByte(bytes[pos + k]) != asciiLower[k] { return false }
            return true
        }
        func skipUntilCloseTag(_ name: [UInt8]) {
            let needle = Array("</".utf8) + name
            while i < n {
                if bytes[i] == 0x3C, matchesLiteral(i, needle) {
                    let after = i + needle.count
                    if after >= n || isSpace(bytes[after]) || bytes[after] == 0x3E {
                        i = after
                        while i < n && bytes[i] != 0x3E { i += 1 }
                        if i < n { i += 1 }
                        return
                    }
                }
                i += 1
            }
        }
        func decodeHTMLEntities(_ text: String) -> String {
            guard text.contains("&") else { return text }
            var out = ""
            out.reserveCapacity(text.count)
            var idx = text.startIndex
            let maxNamedSpan = 8 // longest named entity decoded here is `quot` / `apos` (4 chars)
            while idx < text.endIndex {
                if text[idx] == "&" {
                    let afterAmp = text.index(after: idx)
                    if afterAmp < text.endIndex && text[afterAmp] == "#" {
                        var scan = text.index(after: afterAmp)
                        var isHex = false
                        if scan < text.endIndex && (text[scan] == "x" || text[scan] == "X") {
                            isHex = true
                            scan = text.index(after: scan)
                        }
                        let base: UInt32 = isHex ? 16 : 10
                        var code: UInt32 = 0
                        var digits = 0
                        var overflow = false
                        while scan < text.endIndex {
                            guard let digit = text[scan].hexDigitValue, UInt32(digit) < base else { break }
                            digits += 1
                            if !overflow {
                                let next = code &* base &+ UInt32(digit)
                                if code > 0x10FFFF / base || next > 0x10FFFF {
                                    overflow = true
                                } else {
                                    code = next
                                }
                            }
                            scan = text.index(after: scan)
                        }
                        if digits > 0 && !overflow && scan < text.endIndex && text[scan] == ";",
                           let scalar = Unicode.Scalar(code) {
                            out.append(Character(scalar))
                            idx = text.index(after: scan)
                            continue
                        }
                        // Preserve literal candidate and jump straight past scanned non-'&' chars (strictly O(n)).
                        out.append(contentsOf: text[idx..<scan])
                        idx = scan
                        continue
                    } else {
                        var scan = afterAmp
                        var steps = 0
                        var semi: String.Index?
                        while scan < text.endIndex && steps < maxNamedSpan {
                            let ch = text[scan]
                            if ch == ";" { semi = scan; break }
                            if ch == "&" || ch.isWhitespace { break }
                            scan = text.index(after: scan)
                            steps += 1
                        }
                        if let semi {
                            let decoded: String? = switch text[afterAmp..<semi] {
                            case "amp": "&"
                            case "lt": "<"
                            case "gt": ">"
                            case "quot": "\""
                            case "apos": "'"
                            default: nil
                            }
                            if let decoded {
                                out.append(decoded)
                                idx = text.index(after: semi)
                                continue
                            }
                        }
                        out.append(contentsOf: text[idx..<scan])
                        idx = scan
                        continue
                    }
                }
                out.append(text[idx])
                idx = text.index(after: idx)
            }
            return out
        }
        func recordTarget(_ rawBytes: ArraySlice<UInt8>) {
            guard loose.count < 10 else { return }
            let raw = decodeHTMLEntities(String(decoding: rawBytes, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = raw.split(whereSeparator: { $0 == "#" || $0 == "?" }).first.map(String.init) ?? ""
            guard !stripped.isEmpty, !stripped.hasPrefix("//"), !stripped.contains(":") else { return }
            let low = stripped.lowercased()
            guard low.hasSuffix(".html") || low.hasSuffix(".htm") else { return }
            let path = (URL(string: stripped, relativeTo: base)?.standardized.path ?? "").dropFirst()
            if files[String(path)] == nil, seen.insert(stripped).inserted {
                loose.append(stripped)
            }
        }

        let commentOpen = Array("<!--".utf8), commentClose = Array("-->".utf8)
        let rawTextTags: [[UInt8]] = [Array("script".utf8), Array("style".utf8), Array("textarea".utf8), Array("title".utf8)]
        while i < n && loose.count < 10 {
            guard bytes[i] == 0x3C else { i += 1; continue } // '<'
            if matchesLiteral(i, commentOpen) {
                i += 4
                while i + 2 < n && !(bytes[i] == commentClose[0] && bytes[i + 1] == commentClose[1] && bytes[i + 2] == commentClose[2]) { i += 1 }
                i = min(n, i + 3)
                continue
            }
            guard i + 1 < n else { break }
            let next = bytes[i + 1]
            if next == 0x2F || next == 0x21 || next == 0x3F { // '</', '<!', '<?'
                i += 2
                while i < n && bytes[i] != 0x3E { i += 1 }
                if i < n { i += 1 }
                continue
            }
            guard isASCIIAlpha(next) else { i += 1; continue }
            i += 1
            let tagStart = i
            while i < n && isNameByte(bytes[i]) { i += 1 }
            let tagName = bytes[tagStart..<i].map(lowerByte)
            let isLinkElement = tagName == [0x61] || tagName == Array("area".utf8) // <a>, <area>

            // Parse attributes until unquoted '>'
            var isSelfClosing = false
            while i < n && loose.count < 10 {
                while i < n && isSpace(bytes[i]) { i += 1 }
                guard i < n else { break }
                if bytes[i] == 0x3E { i += 1; break } // '>'
                if bytes[i] == 0x2F { // '/'
                    isSelfClosing = true
                    i += 1
                    continue
                }
                let attrStart = i
                while i < n && !isSpace(bytes[i]) && bytes[i] != 0x3D && bytes[i] != 0x3E && bytes[i] != 0x2F { i += 1 }
                guard i > attrStart else { i += 1; continue }
                let attrName = String(decoding: bytes[attrStart..<i].map(lowerByte), as: UTF8.self)
                while i < n && isSpace(bytes[i]) { i += 1 }
                guard i < n && bytes[i] == 0x3D else { continue } // boolean attribute
                i += 1
                while i < n && isSpace(bytes[i]) { i += 1 }
                guard i < n else { break }
                let valSlice: ArraySlice<UInt8>
                if bytes[i] == 0x22 || bytes[i] == 0x27 { // '"' or "'"
                    let quote = bytes[i]
                    i += 1
                    let valStart = i
                    while i < n && bytes[i] != quote { i += 1 }
                    valSlice = bytes[valStart..<i]
                    if i < n { i += 1 }
                } else {
                    let valStart = i
                    while i < n && !isSpace(bytes[i]) && bytes[i] != 0x3E { i += 1 }
                    valSlice = bytes[valStart..<i]
                }
                if attrName == "data-goes-to" || (attrName == "href" && isLinkElement) {
                    recordTarget(valSlice)
                }
            }
            if !isSelfClosing && rawTextTags.contains(tagName) {
                skipUntilCloseTag(tagName)
            }
        }
        return loose
    }

    /// A design's links to frames that aren't there.
    nonisolated static func looseEnds(_ files: [String: Data], in file: String) -> [String] {
        brokenLinkTargets(files, in: file).map { "A link leads to \($0), which isn't in the design." }
    }
}
