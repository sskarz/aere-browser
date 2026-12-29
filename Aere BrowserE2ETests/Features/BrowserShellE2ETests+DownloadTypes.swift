//
//  BrowserShellE2ETests+DownloadTypes.swift
//  Aere BrowserE2ETests
//
//  (2026-12-12, owner's report) Right-click ▸ Download Image did nothing on any site (Google Images first): WebKit hands
//  a download started from its own menu to the navigation delegate only through `_webView:contextMenuDidCreateDownload:`,
//  which Aere didn't implement, so the download had no delegate and nothing was saved. These tests choose WebKit's real
//  menu items after a real right-click (http, data: and blob: images, a linked file, a video), and download every
//  common kind of file by navigation, `<a download>` and `Content-Disposition`, checking each file's bytes on disk.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension BrowserShellE2ETests {
    /// A 1×1 PNG (the bytes every image route and the data: / blob: images carry).
    nonisolated static let downloadTypesPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// The bytes of each file the fixture routes serve (path → (content type, file name in Content-Disposition, body)).
    nonisolated static let downloadTypesFiles: [String: (type: String, attachment: String?, body: Data)] = [
        "/dl/photo.png": ("image/png", nil, downloadTypesPNG),
        "/dl/report.pdf": ("application/pdf", "report.pdf", Data("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".utf8)),
        "/dl/archive.zip": ("application/zip", nil, Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18))),
        "/dl/clip.mp4": ("video/mp4", "clip.mp4", LocalHTTPFixtureServer.sampleMP4),
        "/dl/tone.wav": ("audio/wav", "tone.wav", LocalHTTPFixtureServer.toneWAV),
        "/dl/data.json": ("application/json", "data.json", Data("{\"aere\":true}\n".utf8)),
        "/dl/setup.dmg": ("application/x-apple-diskimage", nil, Data((0..<4096).map { UInt8(truncatingIfNeeded: $0) })),
        "/dl/noname": ("image/jpeg", "photo", Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0, 1, 0xFF, 0xD9])),
        "/dl/notes.txt": ("text/plain; charset=utf-8", "notes.txt", Data("aere notes\n".utf8)),
    ]

    func registerDownloadTypeRoutes() {
        for (path, file) in Self.downloadTypesFiles {
            fixtureServer.registerRoute(path) { _ in
                var headers: [String: String] = [:]
                if let name = file.attachment { headers["Content-Disposition"] = "attachment; filename=\"\(name)\"" }
                return LocalHTTPFixtureServer.HTTPResponse(contentType: file.type, headers: headers, body: file.body)
            }
        }
        let png = Self.downloadTypesPNG.base64EncodedString()
        fixtureServer.registerRoute("/dl/page") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Download Types</title>
            <style>img, video { width: 120px; height: 120px; display: block; margin: 8px; } a { display: block; margin: 8px; }</style>
            </head><body>
              <img id="http-img" src="/dl/photo.png" alt="http">
              <img id="data-img" src="data:image/png;base64,\(png)" alt="data">
              <img id="blob-img" alt="blob">
              <a id="file-link" href="/dl/notes.txt">notes</a>
              <video id="video" src="/media/sample.mp4" muted playsinline></video>
              <a id="data-anchor" download="table.csv" href="data:text/csv;charset=utf-8,a%2Cb%0A1%2C2%0A">csv</a>
              <a id="blob-anchor" download="export.json">blob export</a>
              <div id="ready">NOT-READY</div>
              <script>
                const bytes = Uint8Array.from(atob('\(png)'), (c) => c.charCodeAt(0));
                const img = document.getElementById('blob-img');
                img.onload = () => { document.getElementById('ready').textContent = 'READY'; };
                img.src = URL.createObjectURL(new Blob([bytes], { type: 'image/png' }));
                document.getElementById('blob-anchor').href =
                  URL.createObjectURL(new Blob(['{"blob":1}'], { type: 'application/json' }));
              </script>
            </body></html>
            """)
        }
    }

    /// A real right-click on `selector`, then WebKit's own menu item `identifier` chosen while the menu is open (as a
    /// person picks it). Returns the titles of the menu's items (empty when no menu opened).
    @discardableResult
    func chooseWebKitMenuItem(_ identifier: String, on selector: String, in webView: WKWebView) async throws -> [String] {
        let center = try await visibleCenter(of: selector, in: webView)
        let point = try XCTUnwrap(center, "No visible \(selector)")
        let window = try XCTUnwrap(webView.window)
        var titles: [String] = []
        var opened = false
        var closed = false
        var endObserver: NSObjectProtocol?
        AereWebView.menuOpenedObserver = { menu in
            opened = true
            titles = menu.items.map(\.title)
            endObserver = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification,
                                                                 object: menu, queue: nil) { _ in closed = true }
            let item = menu.item(withIdentifier: identifier)
            RunLoop.main.perform(inModes: [.eventTracking, .modalPanel, .default]) {
                if let item, let owner = item.menu { owner.performActionForItem(at: owner.index(of: item)) }
                menu.cancelTracking()
            }
        }
        defer {
            AereWebView.menuOpenedObserver = nil
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        }
        let location = webView.convert(point, to: nil)
        let uptime = ProcessInfo.processInfo.systemUptime
        for (type, offset) in [(NSEvent.EventType.rightMouseDown, 0.0), (.rightMouseUp, 0.05)] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: uptime + offset, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 1, clickCount: 1,
                                                 pressure: type == .rightMouseDown ? 1 : 0) else { continue }
            if type == .rightMouseDown { webView.rightMouseDown(with: event) } else { webView.rightMouseUp(with: event) }
            if type == .rightMouseDown { _ = await waitUntil(timeout: 5) { opened } }
        }
        XCTAssertTrue(opened, "WebKit opened its right-click menu over \(selector)")
        // The menu is still tracking when it opens (the test's tasks run inside its event loop): wait for it to close,
        // or WebKit ignores the next right-click.
        if opened {
            let didClose = await waitUntil(timeout: 5) { closed }
            XCTAssertTrue(didClose, "WebKit's right-click menu over \(selector) closed")
        }
        return titles
    }

    /// Waits for the newest download to finish and returns its file (nil on failure, with the reason asserted).
    func finishedDownload(after count: Int, in downloads: DownloadCenter, _ what: String,
                          timeout: TimeInterval = 10) async -> DownloadItem? {
        let done = await waitUntil(timeout: timeout) {
            downloads.items.count > count && downloads.items[count].status != .inProgress
        }
        guard done, downloads.items.count > count else {
            XCTFail("\(what): no download finished (items: \(downloads.items.map(\.displayName)))")
            return nil
        }
        let item = downloads.items[count]
        XCTAssertEqual(item.status, .finished, "\(what): \(item.status)")
        return item.status == .finished ? item : nil
    }

    func assertDownloaded(_ item: DownloadItem?, named name: String, bytes: Data, _ what: String) throws {
        guard let item else { return }
        XCTAssertEqual(item.filename, name, what)
        let destination = try XCTUnwrap(item.destination, what)
        XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL.path,
                       AereAppController.shared.launchOptions.downloadsDirectory.standardizedFileURL.path, what)
        XCTAssertEqual(try Data(contentsOf: destination), bytes, "\(what): the file on disk is the whole file")
    }

    /// Right-click ▸ Download Image (an http image, a data: image like Google Images' thumbnails, a blob: image),
    /// ▸ Download Linked File and ▸ Download Video all save the file.
    func testRightClickDownloadImageLinkedFileAndVideoSaveTheFile() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerDownloadTypeRoutes()
        let browser = try browser
        let downloads = browser.engine.downloads
        let tab = try await openTabAndWait(fixtureURL("/dl/page"))
        let webView = try webView(of: tab)
        let ready = await waitUntilAsync {
            (try? await self.evaluateJavaScript("document.getElementById('ready').textContent", in: webView)) as? String == "READY"
        }
        XCTAssertTrue(ready, "The blob: image loaded")

        var count = downloads.items.count
        let titles = try await chooseWebKitMenuItem("WKMenuItemIdentifierDownloadImage", on: "#http-img", in: webView)
        XCTAssertTrue(titles.contains("Download Image"), "WebKit offers Download Image: \(titles)")
        try assertDownloaded(await finishedDownload(after: count, in: downloads, "http image"),
                             named: "photo.png", bytes: Self.downloadTypesPNG, "http image")
        XCTAssertEqual(downloads.items.last?.sourceURL?.path(), "/dl/photo.png")

        count = downloads.items.count
        try await chooseWebKitMenuItem("WKMenuItemIdentifierDownloadImage", on: "#data-img", in: webView)
        try assertDownloaded(await finishedDownload(after: count, in: downloads, "data: image"),
                             named: "image.png", bytes: Self.downloadTypesPNG, "data: image")
        XCTAssertEqual(downloads.items.last?.sourceURL?.path(), "/dl/page",
                       "A data: image is recorded as coming from its page, not its whole data: address")

        count = downloads.items.count
        try await chooseWebKitMenuItem("WKMenuItemIdentifierDownloadImage", on: "#blob-img", in: webView)
        let blobImage = await finishedDownload(after: count, in: downloads, "blob: image")
        // "image.png" is the data: image's by now: the blob: one takes the next free name.
        try assertDownloaded(blobImage, named: "image (2).png", bytes: Self.downloadTypesPNG, "blob: image")
        XCTAssertEqual(blobImage?.sourceURL?.path(), "/dl/page")

        count = downloads.items.count
        try await chooseWebKitMenuItem("WKMenuItemIdentifierDownloadLinkedFile", on: "#file-link", in: webView)
        try assertDownloaded(await finishedDownload(after: count, in: downloads, "linked file"),
                             named: "notes.txt", bytes: Self.downloadTypesFiles["/dl/notes.txt"]!.body, "linked file")

        count = downloads.items.count
        try await chooseWebKitMenuItem("WKMenuItemIdentifierDownloadMedia", on: "#video", in: webView)
        try assertDownloaded(await finishedDownload(after: count, in: downloads, "video"),
                             named: "sample.mp4", bytes: LocalHTTPFixtureServer.sampleMP4, "video")

        XCTAssertEqual((tab as? WebKitTab)?.contextMenuDownloads, 5)
        XCTAssertEqual(tab.state.title, "Download Types", "The page stays put")
        XCTAssertNil(tab.state.navigationFailure)
        downloads.clearInactive()
    }

    /// Every common kind of file downloads by navigation (a type WebKit can't show, or Content-Disposition:
    /// attachment), and `<a download>` saves data: and blob: files; a name without an extension gets its type's.
    func testEveryFileTypeDownloadsWithItsBytesAndName() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerDownloadTypeRoutes()
        let browser = try browser
        let downloads = browser.engine.downloads
        let tab = try await openTabAndWait(fixtureURL("/dl/page"))
        let webView = try webView(of: tab)

        let expected: [(path: String, name: String)] = [
            ("/dl/report.pdf", "report.pdf"), ("/dl/archive.zip", "archive.zip"), ("/dl/clip.mp4", "clip.mp4"),
            ("/dl/tone.wav", "tone.wav"), ("/dl/data.json", "data.json"), ("/dl/setup.dmg", "setup.dmg"),
            ("/dl/noname", "photo.jpg"), ("/dl/notes.txt", "notes.txt"),
        ]
        for (path, name) in expected {
            let count = downloads.items.count
            tab.load(fixtureURL(path))
            try assertDownloaded(await finishedDownload(after: count, in: downloads, path),
                                 named: name, bytes: Self.downloadTypesFiles[path]!.body, path)
        }
        _ = await waitForLoad(of: tab, title: "Download Types")
        XCTAssertEqual(tab.state.title, "Download Types", "Downloads never replace the page")

        var count = downloads.items.count
        let clickedData = try await clickElement("#data-anchor", in: webView)
        XCTAssertTrue(clickedData, "Clicked #data-anchor")
        try assertDownloaded(await finishedDownload(after: count, in: downloads, "<a download> data:"),
                             named: "table.csv", bytes: Data("a,b\n1,2\n".utf8), "<a download> data:")

        count = downloads.items.count
        let clickedBlob = try await clickElement("#blob-anchor", in: webView)
        XCTAssertTrue(clickedBlob, "Clicked #blob-anchor")
        try assertDownloaded(await finishedDownload(after: count, in: downloads, "<a download> blob:"),
                             named: "export.json", bytes: Data("{\"blob\":1}".utf8), "<a download> blob:")
        downloads.clearInactive()
    }

    /// (Sanskar 2026-12-29) A site's own export sends the file into a hidden frame (Google Docs' PDF). A PDF, a video or a
    /// text WebKit could show there is saved like any other attachment; one that isn't an attachment stays in its frame.
    func testAFileSentIntoAHiddenFrameIsSaved() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerDownloadTypeRoutes()
        fixtureServer.registerRoute("/dl/shown.pdf") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/pdf", headers: [:], body: Self.downloadTypesFiles["/dl/report.pdf"]!.body)
        }
        fixtureServer.registerRoute("/dl/export") { _ in
            .html("""
            <!doctype html><title>Export</title>
            <style>button { display: block; margin: 12px; width: 160px; height: 32px; }</style>
            <button id="pdf">PDF</button><button id="txt">Text</button><button id="shown">Show</button>
            <script>
              function send(address) {
                const frame = document.createElement('iframe');
                frame.style.display = 'none';
                frame.onload = () => { document.title = 'Loaded ' + address; };
                frame.src = address;
                document.body.append(frame);
              }
              // (An export takes its time: the frame comes well after the press.)
              document.getElementById('pdf').onclick = () => setTimeout(() => send('/dl/report.pdf'), 1500);
              document.getElementById('txt').onclick = () => send('/dl/notes.txt');
              document.getElementById('shown').onclick = () => send('/dl/shown.pdf');
            </script>
            """)
        }
        let downloads = try browser.engine.downloads
        let tab = try await openTabAndWait(fixtureURL("/dl/export"))
        let webView = try webView(of: tab)
        for (button, path, name) in [("#pdf", "/dl/report.pdf", "report.pdf"), ("#txt", "/dl/notes.txt", "notes.txt")] {
            let count = downloads.items.count
            let clicked = try await clickElement(button, in: webView)
            XCTAssertTrue(clicked, "Clicked \(button)")
            try assertDownloaded(await finishedDownload(after: count, in: downloads, path),
                                 named: name, bytes: Self.downloadTypesFiles[path]!.body, path)
            XCTAssertNil(tab.state.pendingPrompt, "the person pressed for it: no question")
        }
        XCTAssertNil(tab.state.navigationFailure)

        let count = downloads.items.count
        let clicked = try await clickElement("#shown", in: webView)
        XCTAssertTrue(clicked)
        let shown = await waitUntil { tab.state.title == "Loaded /dl/shown.pdf" }
        XCTAssertTrue(shown, "a PDF that isn't an attachment is the frame's")
        XCTAssertEqual(downloads.items.count, count)
        downloads.clearInactive()
    }

    /// A frame may send one by itself, too: that is asked about like any other.
    func testAFileAFrameSendsByItselfAsksFirst() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerDownloadTypeRoutes()
        fixtureServer.registerRoute("/dl/framed") { _ in
            .html("<!doctype html><title>Framed</title><iframe src=\"/dl/report.pdf\"></iframe>")
        }
        let browser = try browser
        let downloads = browser.engine.downloads
        let count = downloads.items.count
        // (Not `openTabAndWait`: the page isn't done loading while the question waits.)
        let tab = browser.openTab(url: fixtureURL("/dl/framed"))
        let asked = await waitUntil { tab.state.pendingPrompt != nil }
        XCTAssertTrue(asked)
        XCTAssertEqual(tab.state.pendingPrompt?.title, "Download “report.pdf”?")
        tab.state.pendingPrompt?.resolve(accepted: false, answered: true)
        let loaded = await waitUntil { !tab.state.isLoading && tab.state.title == "Framed" }
        XCTAssertTrue(loaded, "the page goes on without the file")
        XCTAssertEqual(downloads.items.count, count)
    }

    /// (Owner 2026-12-24) A file nobody asked for: the page starts it itself, by a timer. Aere asks, once for all of them.
    func testADownloadThePageStartsItselfAsksFirst() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerDownloadTypeRoutes()
        fixtureServer.registerRoute("/dl/pushy") { _ in
            .html("""
            <!doctype html><title>Pushy</title><a id="a" download="table.csv" href="data:text/csv,a%2Cb">csv</a>
            <script>
              setTimeout(() => { location.href = '/dl/setup.dmg'; }, 300);
              setTimeout(() => document.getElementById('a').click(), 900);
            </script>
            """)
        }
        let downloads = try browser.engine.downloads
        let count = downloads.items.count
        let tab = try await openTabAndWait(fixtureURL("/dl/pushy"))
        var asked = await waitUntil { tab.state.pendingPrompt != nil }
        XCTAssertTrue(asked)
        XCTAssertEqual(tab.state.pendingPrompt?.kind, .permission)
        XCTAssertEqual(tab.state.pendingPrompt?.title, "Download “setup.dmg”?")
        try await Task.sleep(for: .milliseconds(1200))
        tab.state.pendingPrompt?.resolve(accepted: false, answered: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(tab.state.pendingPrompt, "one question for both")
        XCTAssertFalse(downloads.items.dropFirst(count).contains { $0.status == .finished })
        XCTAssertEqual(tab.state.title, "Pushy")

        let before = downloads.items.count
        tab.load(fixtureURL("/dl/pushy"))
        asked = await waitUntil { tab.state.pendingPrompt != nil }
        XCTAssertTrue(asked, "a new visit asks again")
        tab.state.pendingPrompt?.resolve(accepted: true, answered: true)
        _ = await finishedDownload(after: before, in: downloads, "allowed")
        downloads.clearInactive()
    }

    /// The name rules on their own (no WebKit): data: / blob: files WebKit calls "Unknown", and missing extensions.
    func testDownloadFilenameForInlineFilesAndMissingExtensions() throws {
        func response(_ mime: String?, _ url: String) -> URLResponse {
            URLResponse(url: URL(string: url)!, mimeType: mime, expectedContentLength: 1, textEncodingName: nil)
        }
        let data = URL(string: "data:image/jpeg;base64,AAAA")
        XCTAssertEqual(DownloadCenter.filename(suggested: "Unknown", response: response("image/jpeg", "data:image/jpeg;base64,AAAA"),
                                               requestURL: data), "image.jpeg")
        XCTAssertEqual(DownloadCenter.filename(suggested: "Unknown.png", response: response("image/png", "blob:https://a.test/1"),
                                               requestURL: URL(string: "blob:https://a.test/1")), "image.png")
        XCTAssertEqual(DownloadCenter.filename(suggested: "download", response: response("application/pdf", "blob:https://a.test/2"),
                                               requestURL: URL(string: "blob:https://a.test/2")), "download.pdf")
        XCTAssertEqual(DownloadCenter.filename(suggested: "table.csv", response: response("text/csv", "data:text/csv,a"),
                                               requestURL: URL(string: "data:text/csv,a")), "table.csv", "A name the page gave stays")
        XCTAssertEqual(DownloadCenter.filename(suggested: "photo", response: response("image/jpeg", "https://a.test/p"),
                                               requestURL: URL(string: "https://a.test/p")), "photo.jpeg")
        XCTAssertEqual(DownloadCenter.filename(suggested: "blob", response: response("application/octet-stream", "https://a.test/b"),
                                               requestURL: URL(string: "https://a.test/b")), "blob", "No guess for raw bytes")
        XCTAssertEqual(DownloadCenter.filename(suggested: "Unknown", response: response(nil, "https://a.test/u"),
                                               requestURL: URL(string: "https://a.test/u")), "Unknown",
                       "An http file named Unknown by its server keeps it")
    }
}
