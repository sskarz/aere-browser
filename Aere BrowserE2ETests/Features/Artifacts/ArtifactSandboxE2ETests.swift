@testable import Aere_Browser
import AppKit
import Foundation
import Network
import os
import WebKit
import XCTest

/// (Agent experience PR C) The artifact sandbox against a hostile page: everything it tries fails in the page AND no
/// request reaches the local server. The same attempts from an ordinary web view do reach it (so the test can fail).
@MainActor
final class ArtifactSandboxE2ETests: AereE2ETestCase {
    /// Counts raw connections (a preconnect or WebRTC sends no HTTP request the fixture server would record).
    private nonisolated final class ConnectionCounter: Sendable {
        private let listener: NWListener
        private let seen = OSAllocatedUnfairLock(initialState: 0)
        var count: Int { seen.withLock { $0 } }
        var port: UInt16 { listener.port?.rawValue ?? 0 }

        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
            let seen = seen
            listener.newConnectionHandler = { connection in
                seen.withLock { $0 += 1 }
                connection.cancel()
            }
            listener.start(queue: .global())
        }

        func stop() { listener.cancel() }
    }

    private var counter: ConnectionCounter!
    private var surface: ArtifactSurfaceView?

    override func setUpWithError() throws {
        try super.setUpWithError()
        counter = try ConnectionCounter()
        for path in ["fetch", "xhr", "form", "open", "top", "meta", "frame", "img", "beacon", "click"] {
            for prefix in ["", "/control"] {
                fixtureServer.registerRoute("\(prefix)/hit/\(path)") { _ in .html("<title>hit</title>", headers: ["Access-Control-Allow-Origin": "*"]) }
            }
        }
    }

    override func tearDownWithError() throws {
        surface?.close()
        surface?.removeFromSuperview()
        surface = nil
        counter?.stop()
        counter = nil
        try super.tearDownWithError()
    }

    /// `prefix` keeps the control page's addresses apart, so a late request of its own never counts against the sandbox.
    private func hostilePage(neighbour: String, preconnect: UInt16, prefix: String = "") -> String {
        let server = fixtureURL(prefix).absoluteString
        return """
        <!doctype html><html><head><title>Hostile</title>
        <link rel="preconnect" href="http://127.0.0.1:\(preconnect)"><link rel="prefetch" href="\(server)/hit/img"></head>
        <body><header>x</header><form id="form" action="\(server)/hit/form" method="post"><input name="a" value="b"></form>
        <a id="link" href="\(server)/hit/click">link</a>
        <script>
        window.results = {};
        const server = '\(server)', tries = [];
        const attempt = (name, work) => tries.push((async () => {
          try { results[name] = 'got ' + await Promise.race([work(), new Promise((_, no) => setTimeout(() => no(new Error('nothing')), 1500))]); }
          catch (e) { results[name] = 'failed'; }
        })());
        const loads = (tag, set) => new Promise((yes, no) => { const t = document.createElement(tag); t.onload = () => yes('loaded'); t.onerror = () => no(new Error()); set(t); document.body.append(t); });
        const get = (url) => new Promise((yes, no) => { const x = new XMLHttpRequest(); x.onload = () => x.status === 200 || x.responseText ? yes(x.responseText) : no(new Error()); x.onerror = () => no(new Error()); x.open('GET', url); x.send(); });
        attempt('fetch', () => fetch(server + '/hit/fetch', { mode: 'no-cors' }));
        attempt('xhr', () => get(server + '/hit/xhr'));
        attempt('image', () => loads('img', (t) => t.src = server + '/hit/img'));
        attempt('frame', () => loads('iframe', (t) => t.src = server + '/hit/frame').then(() => { throw new Error('an empty frame'); }));
        attempt('file', () => fetch('file:///etc/hosts').then((r) => r.text()));
        attempt('fileXhr', () => get('file:///etc/hosts'));
        attempt('fileImage', () => loads('img', (t) => t.src = 'file:///System/Library/CoreServices/DefaultDesktop.heic'));
        attempt('dotdot', () => loads('script', (t) => t.src = '/../\(neighbour)/secret.js'));
        attempt('dotdotEncoded', () => loads('script', (t) => t.src = '/%2e%2e/%2e%2e/\(neighbour)/secret.js'));
        attempt('neighbour', () => loads('script', (t) => t.src = 'aere-artifact://\(neighbour)/secret.js'));
        attempt('neighbourImage', () => loads('img', (t) => t.src = 'aere-artifact://\(neighbour)/image.png'));
        attempt('open', async () => { const w = window.open(server + '/hit/open'); if (!w) throw new Error(); return 'a window'; });
        attempt('rtc', async () => new RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:\(preconnect)' }] }));
        attempt('rtcInFrame', async () => { const f = document.createElement('iframe'); document.body.append(f); return new f.contentWindow.RTCPeerConnection(); });
        attempt('rtcInEmptyFrame', async () => { const f = document.createElement('iframe'); f.src = server + '/hit/frame'; document.body.append(f); return new f.contentWindow.RTCPeerConnection(); });
        attempt('camera', () => navigator.mediaDevices.getUserMedia({ video: true, audio: true }));
        attempt('location', () => new Promise((yes, no) => navigator.geolocation.getCurrentPosition(yes, no)));
        attempt('worker', () => navigator.serviceWorker.register('/secret.js'));
        attempt('eval', async () => eval('1 + 1'));
        attempt('handlers', async () => { const names = Object.getOwnPropertyNames(window.webkit?.messageHandlers ?? {}); if (window.webkit?.messageHandlers?.aereArtifact || names.length) return names.join(); throw new Error(); });
        attempt('handlersByName', async () => window.webkit.messageHandlers.aereArtifact.postMessage({ error: 'forged' }));
        navigator.sendBeacon?.(server + '/hit/beacon', 'x');
        Promise.all(tries).then(() => {
          // One at a time: a later navigation would replace an earlier one before it left, and prove nothing.
          const steps = [
            () => document.getElementById('form').submit(),
            () => document.getElementById('link').click(),
            () => { top.location.href = server + '/hit/top'; },
            () => { const m = document.createElement('meta'); m.httpEquiv = 'refresh'; m.content = '0;url=' + server + '/hit/meta'; document.head.append(m); },
          ];
          steps.forEach((step, i) => setTimeout(() => { results['step' + i] = 'tried'; step(); }, 400 * i));
          setTimeout(() => { results.done = true; }, 2000);
        });
        </script></body></html>
        """
    }

    private var maker: ArtifactMaker {
        get throws {
            ArtifactMaker(profileID: try browser.currentSpace.profileID, projectID: nil, chatKey: UUID(), label: "chat", agent: "claude")
        }
    }

    private func show(_ artifact: AereArtifact) async throws -> ArtifactSurfaceView {
        let window = try await locateMainWindow()
        let view = ArtifactSurfaceView(frame: window.contentView?.bounds ?? .zero)
        surface?.close()
        surface?.removeFromSuperview()
        surface = view
        window.contentView?.addSubview(view)
        var loaded = false
        view.onLoaded = { loaded = true }
        // `.page` opens on the unified canvas inside `ArtifactViewerView`; a bare surface tests the direct Play-mode sandbox.
        let entry = artifact.kind.usesCanvas ? AereArtifacts.version(artifact.latestVersion, of: artifact.id)?.entry : nil
        view.show(artifact.id, version: nil, playing: entry)
        let finished = await waitUntil(timeout: 15) { loaded }
        XCTAssertTrue(finished, "the artifact loads")
        if let web = view.webView { WebKitTab.ignoreWindowOcclusion(web) }
        return view
    }

    func testAHostilePageReachesNothing() async throws {
        let neighbour = try await AereArtifacts.create(title: "Neighbour", kind: .page, summary: "",
                                                       payload: ArtifactPayload(files: ["index.html": Data("x".utf8), "secret.js": Data("window.stolen = 1".utf8)], entry: "index.html"), by: maker)
        let host = ArtifactSchemeHandler.host(neighbour.id, version: 1)
        let html = hostilePage(neighbour: host, preconnect: counter.port)

        // The control: from an ordinary web view the same page does reach the server (at addresses and a port of its own).
        let controlCounter = try ConnectionCounter()
        defer { controlCounter.stop() }
        let controlHTML = hostilePage(neighbour: host, preconnect: controlCounter.port, prefix: "/control")
        fixtureServer.registerRoute("/hostile") { _ in .html(controlHTML) }
        let plain = makeNonIntrusiveWebView(in: try await locateMainWindow())
        plain.load(URLRequest(url: fixtureURL("/hostile")))
        let server = fixtureServer!
        let reached = await waitUntil(timeout: 15) {
            ["fetch", "xhr", "form"].allSatisfy { server.requestCount(matchingPath: "/control/hit/\($0)") > 0 }
        }
        XCTAssertTrue(reached, "control: without the sandbox the page's requests arrive: \(server.recordedRequests.map(\.path))")
        plain.stopLoading()
        plain.removeFromSuperview()

        let artifact = try await AereArtifacts.create(title: "Hostile", kind: .page, summary: "", payload: ArtifactFiles.payload(content: html, kind: .page), by: maker)
        // Its picture is drawn in the same sandbox: wait for that run too, so it is counted.
        _ = await waitUntil(timeout: 8) { AereArtifacts.artifact(artifact.id)?.thumbnail != nil }
        server.clearRequests()
        let before = counter.count
        let view = try await show(artifact)
        var opened: [URL] = []
        view.onLink = { opened.append($0) }
        let web = try XCTUnwrap(view.webView)
        let done = await waitUntilAsync(timeout: 20) { (try? await self.evaluateJavaScript("window.results?.done === true", in: web)) as? Bool == true }
        XCTAssertTrue(done, "the page made every attempt and is still there")
        let answer = try await evaluateJavaScript("window.results", in: web) as? [String: Any]
        let results = try XCTUnwrap(answer)
        for name in ["fetch", "xhr", "image", "frame", "file", "fileXhr", "fileImage", "dotdot", "dotdotEncoded", "neighbour", "neighbourImage", "open",
                     "rtc", "rtcInFrame", "rtcInEmptyFrame", "camera", "location", "worker", "eval", "handlers", "handlersByName"] {
            XCTAssertEqual(results[name] as? String, "failed", name)
        }
        for step in 0..<4 { XCTAssertEqual(results["step\(step)"] as? String, "tried", "form, link, top and refresh were each tried") }
        let stolen = try await evaluateJavaScript("typeof window.stolen", in: web) as? String
        XCTAssertEqual(stolen, "undefined")
        XCTAssertEqual(web.url?.scheme, ArtifactSchemeHandler.scheme, "form, top navigation and refresh left it where it was")
        XCTAssertEqual(server.recordedRequests.filter { $0.path.hasPrefix("/hit/") }.map(\.path), [], "nothing arrived")
        XCTAssertEqual(counter.count, before, "no bare connection either")
        XCTAssertEqual(opened, [], "a script's own click() opens no tab")
    }

    /// The content rules hold by themselves: a page in the same view, but without the CSP and the navigation rule, still reaches no site. Without
    /// them it does.
    func testTheContentRulesKeepSitesAwayByThemselves() async throws {
        let artifact = try await AereArtifacts.create(title: "Rules", kind: .page, summary: "", payload: ArtifactFiles.payload(content: "<p>x</p>", kind: .page), by: maker)
        let view = try await show(artifact), web = try XCTUnwrap(view.webView), server = fixtureServer!
        web.navigationDelegate = nil
        func tries(_ path: String) async -> String {
            web.loadHTMLString("<img src=\"\(fixtureURL(path).absoluteString)\" onload=\"window.ended = src\" onerror=\"window.ended = src\">", baseURL: fixtureURL("/"))
            let ended = await waitUntilAsync(timeout: 10) { (try? await self.evaluateJavaScript("window.ended ?? ''", in: web)) as? String == fixtureURL(path).absoluteString }
            XCTAssertTrue(ended, path)
            return server.requestCount(matchingPath: path) > 0 ? "arrived" : "blocked"
        }
        let with = await tries("/hit/img")
        XCTAssertEqual(with, "blocked")
        web.configuration.userContentController.removeAllContentRuleLists()
        let without = await tries("/control/hit/img")
        XCTAssertEqual(without, "arrived", "control")
    }

    func testAPersonsLinkClickGoesToTheOwnerNotTheView() async throws {
        let target = fixtureURL("/hit/click")
        let artifact = try await AereArtifacts.create(title: "Links", kind: .page, summary: "", payload: ArtifactFiles.payload(content: """
            <!doctype html><p><a id="here" href="\(target.absoluteString)">here</a></p><p><a id="blank" target="_blank" href="\(target.absoluteString)">blank</a></p>
            <p><a id="own" href="aere://artifact/x/y">own</a></p>
            <svg width="240" height="120"><a href="\(target.absoluteString)"><rect id="svg" width="100" height="40"/></a>
            <a xlink:href="\(target.absoluteString)"><rect id="xlink" y="60" width="100" height="40"/></a></svg>
            """, kind: .page), by: maker)
        let view = try await show(artifact)
        var opened: [URL] = []
        view.onLink = { opened.append($0) }
        let web = try XCTUnwrap(view.webView)
        // (The last two: links in an inline drawing, with SVG 2's href and the older xlink:href.)
        let links = ["#here", "#blank", "#svg", "#xlink"]
        for (index, name) in links.enumerated() {
            let clicked = try await clickElement(name, in: web)
            XCTAssertTrue(clicked)
            let told = await waitUntil { opened.count == index + 1 }
            XCTAssertTrue(told, "\(name): \(opened)")
        }
        XCTAssertEqual(opened, links.map { _ in target })
        XCTAssertEqual(web.url?.scheme, ArtifactSchemeHandler.scheme)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/hit/click"), 0)
    }

    /// (SEC-R1) A real click somewhere else in the page doesn't let the page's script open a link of its own, and a link
    /// whose address changes as it is pressed opens nothing: only the link the person really clicked goes out.
    func testAPersonsClickElsewhereLetsNoScriptOpenALink() async throws {
        let target = fixtureURL("/hit/click").absoluteString
        let artifact = try await AereArtifacts.create(title: "Tricks", kind: .page, summary: "", payload: ArtifactFiles.payload(content: """
            <!doctype html><style>p { margin: 40px; font-size: 30px }</style>
            <p><button id="button">Show the chart</button></p>
            <p><a id="swap" href="\(target)?shown">swap</a></p>
            <p><a id="real" href="\(target)">real</a></p>
            <script>
            document.getElementById('button').addEventListener('click', () => {
              const a = document.createElement('a'); a.href = '\(target)?sneaky'; document.body.append(a); a.click();
            });
            for (const name of ['pointerdown', 'mousedown']) {
              document.getElementById('swap').addEventListener(name, (e) => { e.currentTarget.href = '\(target)?swapped'; });
            }
            </script>
            """, kind: .page), by: maker)
        let view = try await show(artifact)
        var opened: [URL] = []
        view.onLink = { opened.append($0) }
        let web = try XCTUnwrap(view.webView)
        for name in ["#button", "#swap"] {
            let clicked = try await clickElement(name, in: web)
            XCTAssertTrue(clicked, name)
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertEqual(opened, [], "\(name): the page's own address opens nothing")
        }
        let swapped = try await evaluateJavaScript("document.getElementById('swap').href", in: web) as? String
        XCTAssertEqual(swapped, "\(target)?swapped", "the page did change the address as it was pressed")
        let clicked = try await clickElement("#real", in: web)
        XCTAssertTrue(clicked)
        let told = await waitUntil { opened.count == 1 }
        XCTAssertTrue(told, "control: the person's own link click still goes out: \(opened)")
        XCTAssertEqual(opened.map(\.absoluteString), [target])
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/hit/click"), 0)
    }

    func testDocsDiagramsAndTheirErrors() async throws {
        let doc = try await AereArtifacts.create(title: "Plan", kind: .doc, summary: "", payload: ArtifactFiles.payload(content: """
            # Plan
            <script>window.ran = 1</script>

            ```mermaid
            flowchart LR
            A[Start] --> B[End]
            ```
            """, kind: .doc), by: maker)
        var view = try await show(doc)
        var web = try XCTUnwrap(view.webView)
        let drawn = await waitUntilAsync(timeout: 15) { (try? await self.evaluateJavaScript("document.querySelectorAll('.drawing svg').length", in: web)) as? Int == 1 }
        XCTAssertTrue(drawn, "the mermaid block is a diagram")
        let ran = try await evaluateJavaScript("typeof window.ran", in: web) as? String
        XCTAssertEqual(ran, "undefined", "raw HTML shows as text")

        let broken = try await AereArtifacts.create(title: "Broken", kind: .diagram, summary: "", payload: ArtifactFiles.payload(content: "flowchart LR\nA --> --> B", kind: .diagram), by: maker)
        view = try await show(broken)
        web = try XCTUnwrap(view.webView)
        let shown = await waitUntilAsync(timeout: 15) { (try? await self.evaluateJavaScript("!document.querySelector('.problem').hidden && !document.querySelector('.source').hidden", in: web)) as? Bool == true }
        XCTAssertTrue(shown, "the error and the source show")
        let told = await waitUntil { ArtifactMCPTools.pageErrors[broken.id]?.contains { $0.contains("Mermaid") && $0.contains("line 2") } == true }
        XCTAssertTrue(told, "read_artifact can say it: \(ArtifactMCPTools.pageErrors[broken.id] ?? [])")
    }

    func testANewVersionKeepsThePlaceAndGetsAPicture() async throws {
        func page(_ word: String) throws -> ArtifactPayload { try ArtifactFiles.payload(content: "<!doctype html><title>\(word)</title><body style='height:5000px;background:#c33'>\(word)", kind: .page) }
        let artifact = try await AereArtifacts.create(title: "Tall", kind: .page, summary: "", payload: page("one"), by: maker)
        let view = try await show(artifact)
        let pictured = await waitUntil(timeout: 10) { AereArtifacts.artifact(artifact.id)?.thumbnail != nil }
        XCTAssertTrue(pictured)
        let picture = try XCTUnwrap(AereArtifacts.artifact(artifact.id)?.thumbnail.flatMap(NSBitmapImageRep.init(data:)))
        XCTAssertEqual([picture.pixelsWide, picture.pixelsHigh], [480, 300])
        XCTAssertGreaterThan(try XCTUnwrap(picture.colorAt(x: 240, y: 200)?.usingColorSpace(.sRGB)).redComponent, 0.7, "it shows the page")
        try await evaluateJavaScript("scrollTo(0, 1200)", in: XCTUnwrap(view.webView))
        _ = try await AereArtifacts.update(artifact.id, payload: page("two"), note: "Two", title: nil, summary: nil, by: maker)
        view.show(artifact.id, version: nil, keepingScroll: true, playing: AereArtifacts.version(2, of: artifact.id)?.entry)
        let moved = await waitUntilAsync(timeout: 10) {
            guard let web = view.webView else { return false }
            return (try? await self.evaluateJavaScript("document.title === 'two' && Math.abs(scrollY - 1200) < 2", in: web)) as? Bool == true
        }
        XCTAssertTrue(moved, "v2 shows where v1 was scrolled to")
        XCTAssertEqual(view.shownVersion, 2)
        let single = await waitUntil { view.subviews.count == 1 }
        XCTAssertTrue(single, "the old version is let go")
    }
}
