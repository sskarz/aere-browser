@testable import Aere_Browser
import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers
import WebKit
import XCTest

///
/// ---- (consolidated: the former adversarial / QA class) ----
@MainActor
final class PrintSaveE2ETests: AereE2ETestCase {
    var outputFolder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        outputFolder = URL(fileURLWithPath: "/tmp/aere-m12bqa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        removeOutputFolder()
        try super.tearDownWithError()
    }

    func removeOutputFolder() {
        if let outputFolder, outputFolder.path.hasPrefix("/tmp/aere-m12bqa-") {
            // Read-only folders made by a test must be writable again before they can be removed.
            if let walker = FileManager.default.enumerator(atPath: outputFolder.path) {
                for case let path as String in walker {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                           ofItemAtPath: outputFolder.appendingPathComponent(path).path)
                }
            }
            try? FileManager.default.removeItem(at: outputFolder)
        }
    }

    /// Merged cases each start from an empty output folder, as a test of its own did (cases assert what is, and is
    /// not, left in it).
    func freshOutputFolder() throws {
        removeOutputFolder()
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
    }

    // MARK: Fixtures

    /// `/m12b/article?t=<title>&n=<paragraphs>`: a heading, a text field, `n` numbered paragraphs, a first and a
    /// last marker paragraph and an image (a subresource for the web archive).
    func registerArticle() {
        fixtureServer.registerRoute("/m12b/article") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let title = items.first { $0.name == "t" }?.value ?? "Article"
            let count = Int(items.first { $0.name == "n" }?.value ?? "") ?? 3
            let escaped = title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            let paragraphs = (1...max(1, count)).map {
                "<p>Paragraph \($0) of the fixture article about wombats, quokkas and bilbies, long enough to wrap.</p>"
            }.joined(separator: "\n")
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(escaped)</title></head>
            <body style="font: 16px Helvetica, sans-serif; margin: 24px">
              <h1>Fixture Heading</h1>
              <input id="field" type="text" style="font-size: 18px; width: 260px">
              <p id="first">M12BFIRSTMARKER</p>
              <img id="pic" src="/m12b/pixel.png" width="20" height="20" alt="">
              \(paragraphs)
              <p id="last">M12BLASTMARKER</p>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/m12b/pixel.png") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/png", body: Self.pixelPNG)
        }
    }

    static let pixelPNG: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }()

    func articleURL(_ title: String, paragraphs: Int = 3) -> URL {
        let encoded = title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Article"
        return fixtureURL("/m12b/article?t=\(encoded)&n=\(paragraphs)")
    }

    // MARK: Helpers

    var engine: WebKitTabEngine {
        get throws { try XCTUnwrap(try browser.engine as? WebKitTabEngine) }
    }

    /// Answers every save panel with `outputFolder/<name>` (nil = Cancel), and saves print jobs to
    /// `outputFolder/print-<n>.pdf`.
    func answerPanels(with name: ((SavePanelRequest) -> String?)? = { $0.suggestedFilename }) throws {
        let folder = outputFolder!
        try engine.savePanelResponder = { request in name?(request).map { folder.appendingPathComponent($0) } }
        var jobs = 0
        try engine.printResponder = { _ in
            jobs += 1
            return folder.appendingPathComponent("print-\(jobs).pdf")
        }
    }

    func filesInOutput() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: outputFolder.path)) ?? []).sorted()
    }

    func waitForOutcome(after count: Int, in browser: BrowserWindowController,
                                timeout: TimeInterval = 30) async -> PageOutputOutcome? {
        _ = await waitUntil(timeout: timeout) { browser.pageOutputCount > count && !browser.isSavingPage }
        return browser.pageOutputCount > count ? browser.lastPageOutput : nil
    }

    func pdfText(_ url: URL) -> (pages: Int, text: String, pageTexts: [String])? {
        guard let document = PDFDocument(url: url) else { return nil }
        let pages = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
        return (document.pageCount, document.string ?? "", pages)
    }

    /// A copy next to the snapshots, for looking at the output by eye.
    func keepForReview(_ file: URL, as name: String) {
        let target = Self.snapshotDirectory.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: file, to: target)
    }

    func notice(in window: NSWindow) -> PageNoticeView? {
        driver.findView(identifier: "aere.pageNotice", in: window) as? PageNoticeView
    }

    func menuItem(_ title: String) -> NSMenuItem? {
        func walk(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = walk(sub) { return found }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(walk)
    }

    func runMenuItem(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard NSApp.mainMenu?.items.isEmpty == false else { throw XCTSkip("The test host has no main menu") }
        guard let item = menuItem(title), let menu = item.menu else {
            XCTFail("No menu item \"\(title)\"", file: file, line: line)
            return
        }
        menu.update()
        XCTAssertTrue(item.isEnabled, "\"\(title)\" is enabled", file: file, line: line)
        menu.performActionForItem(at: menu.index(of: item))
    }

    /// Clicks into the page's field and types into it with real keys (shortcuts must still win over the page).
    func focusField(in tab: BrowserTabHandle, window: NSWindow) async throws {
        let web = try webView(of: tab)
        window.makeFirstResponder(web)
        let clicked = try await clickElement("#field", in: web)
        XCTAssertTrue(clicked)
        let focused = await waitUntilAsync(timeout: 3) {
            ((try? await self.js("document.activeElement && document.activeElement.id", in: tab)) as? String) == "field"
        }
        XCTAssertTrue(focused, "A real click focuses the page's field")
        driver.typeKeys("ab", in: window)
    }

    // MARK: Fixtures

    /// `/qa/article?t=<title>&n=<paragraphs>&tag=<word>`: a heading, a field, first/last markers and `n` numbered
    /// paragraphs, each "QAPARA<tag> n … QAEND<tag>" so a page can be checked for whole paragraphs.
    func registerRoutes() {
        fixtureServer.registerRoute("/qa/article") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let title = items.first { $0.name == "t" }?.value ?? "Article"
            let count = Int(items.first { $0.name == "n" }?.value ?? "") ?? 3
            let tag = items.first { $0.name == "tag" }?.value ?? "A"
            let escaped = title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            let paragraphs = (1...max(1, count)).map {
                "<p>QAPARA\(tag) \($0) of the adversarial article about wombats, quokkas and bilbies, long enough to wrap QAEND\(tag)</p>"
            }.joined(separator: "\n")
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(escaped)</title></head>
            <body style="font: 16px Helvetica, sans-serif; margin: 24px">
              <h1>QAHEAD\(tag)</h1>
              <input id="field" type="text">
              <p id="first">QAFIRST\(tag)</p>
              \(paragraphs)
              <p id="last">QALAST\(tag)</p>
            </body></html>
            """)
        }
        // Tall enough for more than 200 sheets: markers at the top and the bottom.
        fixtureServer.registerRoute("/qa/endless") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Endless</title></head>
            <body style="margin: 0; font: 16px Helvetica">
              <p>QAENDLESSTOP</p><div style="height: 320000px"></div><p>QAENDLESSBOTTOM</p>
            </body></html>
            """)
        }
        let tallPNG = Self.png(width: 8, height: 3000)
        fixtureServer.registerRoute("/qa/tall.png") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/png", body: tallPNG)
        }
        fixtureServer.registerRoute("/qa/huge") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Huge</title></head>
            <body style="margin: 20px; font: 16px Helvetica">
              <p>QAHUGEBEFORE</p>
              <p style="font-size: 18px; line-height: 3000px; margin: 0">QAHUGELINE</p>
              <img src="/qa/tall.png" width="40" height="3000" alt="">
              <p>QAHUGEAFTER</p>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/qa/empty") { _ in
            .html("<!doctype html><html><head><title>Empty</title></head><body></body></html>")
        }
        fixtureServer.registerRoute("/qa/inner") { request in
            let label = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "label" }?.value ?? "FRAME"
            return .html("<!doctype html><html><body style='font: 16px Helvetica'><p>\(label)</p></body></html>")
        }
        let crossOrigin = fixtureServer.secondaryBaseURL.absoluteString
        fixtureServer.registerRoute("/qa/frames") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Frames</title>
            <style>
              @media print { .screen-only { display: none } }
              @media screen { .print-only { display: none } }
            </style></head>
            <body style="font: 16px Helvetica; margin: 20px">
              <p>QAFRAMESTOP</p>
              <p class="screen-only">QASCREENONLY</p>
              <p class="print-only">QAPRINTONLY</p>
              <p>Wombat café naïve — 日本語のテキスト — العربية — Ελληνικά — Ünïcödé QAUNICODE</p>
              <iframe src="/qa/inner?label=QASAMEFRAME" width="300" height="80"></iframe>
              <iframe src="\(crossOrigin)/qa/inner?label=QACROSSFRAME" width="300" height="80"></iframe>
              <p>QAFRAMESBOTTOM</p>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/qa/churn") { _ in
            let paragraphs = (1...120).map { "<p>QAPARAC \($0) churning page text that keeps on moving about QAENDC</p>" }
                .joined(separator: "\n")
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Churn</title></head>
            <body style="font: 16px Helvetica; margin: 20px">
              <p id="first">QAFIRSTC</p><div id="box" style="height: 100px; background: #ddd"></div>
              \(paragraphs)
              <p id="last">QALASTC</p>
              <script>
                let i = 0;
                setInterval(() => {
                  const p = document.createElement('p');
                  p.textContent = 'QACHURN ' + (i++);
                  document.body.insertBefore(p, document.getElementById('last'));
                  document.getElementById('box').style.height = (100 + (i % 7) * 60) + 'px';
                }, 15);
              </script>
            </body></html>
            """)
        }
        let pixel = Self.png(width: 2, height: 2)
        fixtureServer.registerRoute("/qa/pic.png") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "image/png", body: pixel)
        }
        fixtureServer.registerRoute("/qa/style.css") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/css", body: Data("body { color: #123456 } /* QACSS */".utf8))
        }
        fixtureServer.registerRoute("/qa/app.js") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "text/javascript",
                                                body: Data("document.title = 'Rich Page'; /* QAJS */".utf8))
        }
        fixtureServer.registerRoute("/qa/rich") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Rich</title>
            <link rel="stylesheet" href="/qa/style.css"><script src="/qa/app.js"></script></head>
            <body><p>QARICHBODY</p><img src="/qa/pic.png" width="2" height="2" alt="">
            <iframe src="/qa/inner?label=QARICHFRAME" width="200" height="60"></iframe></body></html>
            """)
        }
        // Downloads: a body announced as 4 MB that stops after 64 KB (fails mid-stream), and a slow good one.
        let partial = Data(repeating: 0x41, count: 64 * 1024)
        fixtureServer.registerRoute("/qa/fail.bin") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                                                headers: ["Content-Disposition": "attachment; filename=\"fail.bin\""],
                                                body: partial, trickle: 0.6, chunks: 6, declaredLength: 4 * 1024 * 1024)
        }
        let good = Data((0..<(256 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        fixtureServer.registerRoute("/qa/good.bin") { request in
            let slow = request.query.contains("slow")
            return LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                                                       headers: ["Content-Disposition": "attachment; filename=\"good.bin\""],
                                                       body: good, trickle: slow ? 2.5 : 0, chunks: slow ? 25 : 1)
        }
    }

    static let goodBody = Data((0..<(256 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 7) })

    static func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    func qaArticleURL(_ title: String, paragraphs: Int = 3, tag: String = "A") -> URL {
        let encoded = title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Article"
        return fixtureURL("/qa/article?t=\(encoded)&n=\(paragraphs)&tag=\(tag)")
    }

    /// Every save panel answered with `outputFolder/<name>` (nil = Cancel); print jobs saved as `print-<n>.pdf`.
    func answerPanels(_ engine: WebKitTabEngine, with name: ((SavePanelRequest) -> String?)? = { $0.suggestedFilename }) {
        let folder = outputFolder!
        engine.savePanelDeferredResponder = nil
        engine.savePanelResponder = { request in name?(request).map { folder.appendingPathComponent($0) } }
        var jobs = 0
        engine.printResponder = { _ in
            jobs += 1
            return folder.appendingPathComponent("print-\(jobs).pdf")
        }
    }

    func files(in folder: URL? = nil) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: (folder ?? outputFolder).path)) ?? []).sorted()
    }

    func pdf(_ url: URL) -> (pages: Int, text: String, pageTexts: [String], boxes: [CGRect])? {
        guard let document = PDFDocument(url: url) else { return nil }
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0) }
        return (document.pageCount, document.string ?? "", pages.map { $0.string ?? "" }, pages.map { $0.bounds(for: .mediaBox) })
    }

    func occurrences(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    func pressPrint(in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "p", modifierFlags: .command, keyCode: 35, in: window))
    }

    func pressSavePageAs(in window: NSWindow) {
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "S", modifierFlags: [.command, .shift], keyCode: 1, in: window))
    }

    func setTitle(_ title: String, of tab: BrowserTabHandle) async throws -> String {
        let web = try webView(of: tab)
        let before = tab.state.title
        let result = try await web.callAsyncJavaScript("document.title = t; return document.title;", arguments: ["t": title],
                                                       in: nil, contentWorld: .page) as? String
        _ = await waitUntil(timeout: 3) { tab.state.title == (result ?? "") || tab.state.title != before }
        return tab.state.title
    }

    // MARK: Tests

    /// Print And Frames Print CSSAnd Non ASCIIText. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testPrintSavesThePageAsAPDFWithoutAnyPanel (casePrintSavesThePageAsAPDFWithoutAnyPanel)
    ///  - AdversarialPrintSaveE2ETests.testFramesPrintCSSAndNonASCIIText (caseFramesPrintCSSAndNonASCIIText)
    /// Guards lessons: #120. (class-wide ones included)
    func testPrintAndFramesPrintCSSAndNonASCIIText() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testPrintSavesThePageAsAPDFWithoutAnyPanel") { try await casePrintSavesThePageAsAPDFWithoutAnyPanel() }
        try await scenario("AdversarialPrintSaveE2ETests.testFramesPrintCSSAndNonASCIIText") { try await caseFramesPrintCSSAndNonASCIIText() }
    }

    // MARK: Print

    /// ⌘P from a focused page field, File ▸ Print… and the Command Bar each print the page; under tests the job
    /// is saved as a PDF holding the page's text, with no print or progress panel. Without the hook a job is only
    /// recorded.
    func casePrintSavesThePageAsAPDFWithoutAnyPanel() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerArticle()
        let browser = try browser
        let engine = try engine
        let tab = try await openTabAndWait(articleURL("Print Me"))
        try answerPanels()

        // ⌘P as a real key equivalent while the page's field has focus.
        try await focusField(in: tab, window: window)
        var count = browser.pageOutputCount
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "p", modifierFlags: .command, keyCode: 35, in: window))
        var outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        XCTAssertEqual(engine.printRequests.last?.tabID, tab.id)
        XCTAssertEqual(engine.printRequests.last?.title, "Print Me")
        let first = outputFolder.appendingPathComponent("print-1.pdf")
        let printed = try XCTUnwrap(pdfText(first), "The print job wrote a PDF")
        XCTAssertGreaterThanOrEqual(printed.pages, 1)
        XCTAssertTrue(printed.text.contains("M12BFIRSTMARKER"), printed.text.prefix(300).description)
        XCTAssertTrue(printed.text.contains("M12BLASTMARKER"))
        XCTAssertTrue(printed.text.contains("Fixture Heading"))
        keepForReview(first, as: "m12b-print.pdf")
        let typed = try await js("document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(typed, "ab", "⌘P typed nothing into the page")
        XCTAssertEqual(engine.savePanelRequests.count, 0, "Printing asks no save panel")
        XCTAssertFalse(browser.isSavingPage)
        XCTAssertNil(window.attachedSheet, "No sheet on the window")
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.className.contains("Print") }, "No print panel window")

        // File ▸ Print… and the Command Bar.
        count = browser.pageOutputCount
        try runMenuItem("Print…")
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed, "File ▸ Print…")
        XCTAssertEqual(menuItem("Print…")?.keyEquivalent, "p")
        count = browser.pageOutputCount
        try runCommand("print", in: browser)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed, "Command Bar ▸ Print")
        XCTAssertEqual(filesInOutput(), ["print-1.pdf", "print-2.pdf", "print-3.pdf"])

        // No hook: the job is recorded and nothing runs.
        engine.printResponder = nil
        count = browser.pageOutputCount
        let jobs = engine.printRequests.count
        XCTAssertTrue(browser.perform(.print))
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(engine.printRequests.count, jobs + 1)
        XCTAssertEqual(filesInOutput().count, 3, "Nothing new was written")
    }

    // MARK: 6. Frames, print CSS, non-ASCII text

    /// Print uses the page's print CSS and Export as PDF its screen CSS (the documented difference); both keep
    /// non-Latin text as real text; same- and cross-origin iframes are rendered.
    func caseFramesPrintCSSAndNonASCIIText() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        answerPanels(engine)
        let tab = try await openTabAndWait(fixtureURL("/qa/frames"))
        let framesLoaded = await waitUntilAsync(timeout: 10) {
            ((try? await self.js("Array.from(document.querySelectorAll('iframe')).length", in: tab)) as? Int) == 2
        }
        XCTAssertTrue(framesLoaded)
        _ = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: "/qa/inner") >= 2 }
        try await Task.sleep(for: .milliseconds(400))

        var count = browser.pageOutputCount
        browser.exportPDF()
        var outcome = await waitForOutcome(after: count, in: browser)
        let exported = try XCTUnwrap(pdf(outputFolder.appendingPathComponent("Frames.pdf")))
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("Frames.pdf")))
        count = browser.pageOutputCount
        pressPrint(in: window)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        let printed = try XCTUnwrap(pdf(outputFolder.appendingPathComponent("print-1.pdf")))

        print("M12BQA-METRIC frames export same=\(exported.text.contains("QASAMEFRAME")) cross=\(exported.text.contains("QACROSSFRAME")) print same=\(printed.text.contains("QASAMEFRAME")) cross=\(printed.text.contains("QACROSSFRAME"))")
        XCTAssertTrue(exported.text.contains("QASCREENONLY") && !exported.text.contains("QAPRINTONLY"),
                      "Export as PDF uses screen CSS")
        XCTAssertTrue(printed.text.contains("QAPRINTONLY") && !printed.text.contains("QASCREENONLY"), "Print uses print CSS")
        for doc in [exported, printed] {
            XCTAssertTrue(doc.text.contains("QAFRAMESTOP") && doc.text.contains("QAFRAMESBOTTOM"))
            for word in ["日本語のテキスト", "العربية", "Ελληνικά", "café", "naïve", "QAUNICODE"] {
                // PDFKit reads some CJK glyphs back as their Kangxi-radical twins (日 as U+2F47), so compare NFKC.
                XCTAssertTrue(doc.text.precomposedStringWithCompatibilityMapping.contains(word.precomposedStringWithCompatibilityMapping),
                              "\(word) is real text in the PDF")
            }
            XCTAssertTrue(doc.text.contains("QASAMEFRAME"), "The same-origin frame is rendered")
            XCTAssertTrue(doc.text.contains("QACROSSFRAME"), "The cross-origin frame (localhost vs 127.0.0.1) is rendered")
        }
    }

    /// Export As PDFLong Endless Changing And Zoomed Pages. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testExportAsPDFWritesTheWholeLongPageOnSeveralPages (caseExportAsPDFWritesTheWholeLongPageOnSeveralPages)
    ///  - AdversarialPrintSaveE2ETests.testEndlessHugeAndEmptyPages (caseEndlessHugeAndEmptyPages)
    ///  - AdversarialPrintSaveE2ETests.testChangingAndZoomedPagesExportCleanly (caseChangingAndZoomedPagesExportCleanly)
    /// Guards lessons: #119 #121.
    func testExportAsPDFLongEndlessChangingAndZoomedPages() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testExportAsPDFWritesTheWholeLongPageOnSeveralPages (#119)") { try await caseExportAsPDFWritesTheWholeLongPageOnSeveralPages() }
        try await scenario("AdversarialPrintSaveE2ETests.testEndlessHugeAndEmptyPages (#121)") { try await caseEndlessHugeAndEmptyPages() }
        try await scenario("AdversarialPrintSaveE2ETests.testChangingAndZoomedPagesExportCleanly") { try await caseChangingAndZoomedPagesExportCleanly() }
    }

    // MARK: Export as PDF

    /// Export as PDF renders the whole page (well past the viewport) onto several paper-shaped pages whose text
    /// runs in order; the save panel offers "<title>.pdf"; File ▸ Export as PDF… does the same.
    func caseExportAsPDFWritesTheWholeLongPageOnSeveralPages() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerArticle()
        let browser = try browser
        let engine = try engine
        let tab = try await openTabAndWait(articleURL("Long Article", paragraphs: 160))
        let viewport = try webView(of: tab).bounds.height
        let pageHeight = try await js("document.documentElement.scrollHeight", in: tab) as? Double ?? 0
        XCTAssertGreaterThan(pageHeight, viewport * 3, "The page is several viewports tall")
        try answerPanels()

        var count = browser.pageOutputCount
        try runCommand("export as pdf", in: browser)
        var outcome = await waitForOutcome(after: count, in: browser, timeout: 30)
        let file = outputFolder.appendingPathComponent("Long Article.pdf")
        XCTAssertEqual(outcome, .saved(file))
        let request = try XCTUnwrap(engine.savePanelRequests.last)
        XCTAssertEqual(request.purpose, .pdf)
        XCTAssertEqual(request.suggestedFilename, "Long Article.pdf")
        XCTAssertEqual(request.allowedContentTypes, [.pdf])
        let pdf = try XCTUnwrap(pdfText(file))
        XCTAssertGreaterThan(pdf.pages, 2, "A long page becomes several PDF pages (got \(pdf.pages))")
        XCTAssertLessThanOrEqual(pdf.pages, PageOutput.maxPDFPages)
        XCTAssertTrue(pdf.pageTexts.first?.contains("M12BFIRSTMARKER") == true, "The first page starts the article")
        XCTAssertTrue(pdf.pageTexts.last?.contains("M12BLASTMARKER") == true, "The last page ends it (past the viewport)")
        XCTAssertTrue(pdf.text.contains("Paragraph 80 of the fixture"), "The middle is there too")
        XCTAssertFalse(pdf.pageTexts.first?.contains("M12BLASTMARKER") == true, "Pages are slices, not copies")
        // No line is cut between two pages (#119): every paragraph on a page is whole, and each appears once.
        for (index, text) in pdf.pageTexts.enumerated() {
            XCTAssertEqual(text.components(separatedBy: "Paragraph ").count, text.components(separatedBy: "long enough to wrap.").count,
                           "Page \(index + 1) has only whole lines")
        }
        XCTAssertEqual(pdf.text.components(separatedBy: "long enough to wrap.").count - 1, 160, "Every paragraph once")
        XCTAssertEqual(pdf.text.components(separatedBy: "M12BLASTMARKER").count - 1, 1)
        for index in 0..<pdf.pages {
            let box = try XCTUnwrap(PDFDocument(url: file)?.page(at: index)?.bounds(for: .mediaBox))
            XCTAssertEqual(box.height / box.width, NSPrintInfo.shared.paperSize.height / NSPrintInfo.shared.paperSize.width,
                           accuracy: 0.02, "Page \(index + 1) has the paper's shape")
        }
        // Cut points: never inside a line, never above half a page, at most the page cap.
        let lines: [(top: CGFloat, bottom: CGFloat)] = stride(from: 0, to: 3000, by: 30).map { (CGFloat($0) + 5, CGFloat($0) + 25) }
        let slices = PageOutput.pageSlices(totalHeight: 3000, pageHeight: 1000, boxes: lines, maxPages: 200)
        XCTAssertEqual(slices.first?.top, 0)
        XCTAssertEqual(slices.last?.bottom, 3000)
        for slice in slices.dropLast() {
            XCTAssertFalse(lines.contains { $0.top < slice.bottom - 0.5 && $0.bottom > slice.bottom + 0.5 }, "Cut at \(slice.bottom)")
            XCTAssertGreaterThan(slice.bottom - slice.top, 500)
            XCTAssertLessThanOrEqual(slice.bottom - slice.top, 1000)
        }
        let tall = PageOutput.pageSlices(totalHeight: 3000, pageHeight: 1000, boxes: [(10, 2990)], maxPages: 200)
        XCTAssertEqual(tall.map(\.bottom), [1000, 2000, 3000], "One box taller than a page is cut")
        XCTAssertEqual(PageOutput.pageSlices(totalHeight: 1_000_000, pageHeight: 1000, boxes: [], maxPages: 200).count, 200)
        let document = try XCTUnwrap(PDFDocument(url: file))
        let firstBox = try XCTUnwrap(document.page(at: 0)?.bounds(for: .mediaBox))
        let paper = NSPrintInfo.shared.paperSize
        XCTAssertEqual(firstBox.height / firstBox.width, paper.height / paper.width, accuracy: 0.02, "Pages have the paper's shape")
        XCTAssertEqual(notice(in: window)?.message, "Saved “Long Article.pdf”")
        XCTAssertEqual(notice(in: window)?.isHidden, false)
        saveSnapshot(window: window, "m12b-export-saved-light")
        keepForReview(file, as: "m12b-export-long.pdf")

        // A short page stays one page; File ▸ Export as PDF…; a title with path characters makes a safe name.
        let short = try await openTabAndWait(articleURL("Q3: Report/Final"))
        XCTAssertEqual(browser.selectedTabID, short.id)
        count = browser.pageOutputCount
        try runMenuItem("Export as PDF…")
        outcome = await waitForOutcome(after: count, in: browser, timeout: 30)
        let safe = outputFolder.appendingPathComponent("Q3- Report-Final.pdf")
        XCTAssertEqual(outcome, .saved(safe), "File ▸ Export as PDF…")
        let shortPDF = try XCTUnwrap(pdfText(safe))
        XCTAssertEqual(shortPDF.pages, 1)
        XCTAssertTrue(shortPDF.text.contains("M12BLASTMARKER"))
        XCTAssertEqual(PageOutput.suggestedFilename(title: "", url: URL(string: "https://example.com/x"), pathExtension: "pdf"),
                       "example.com.pdf")
        XCTAssertEqual(PageOutput.suggestedFilename(title: "report.PDF", url: nil, pathExtension: "pdf"), "report.pdf")
        XCTAssertEqual(PageOutput.suggestedFilename(title: "...", url: nil, pathExtension: "pdf"), "Untitled.pdf")
        XCTAssertEqual(PageOutput.suggestedFilename(title: "evil\u{202E}fdp.exe", url: nil, pathExtension: "webarchive"),
                       "evilfdp.exe.webarchive")
        let long = PageOutput.suggestedFilename(title: String(repeating: "w", count: 400), url: nil, pathExtension: "webarchive")
        XCTAssertLessThanOrEqual(long.utf8.count, 255)
        XCTAssertTrue(long.hasSuffix(".webarchive"))
    }

    // MARK: 5. Endless, huge and empty pages

    /// A page taller than 200 sheets stops at 200 pages and the notice says so; a 3000-px line and a 3000-px image
    /// are exported (cut like a print would) with paper-shaped pages; an empty page gives one blank sheet.
    func caseEndlessHugeAndEmptyPages() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        answerPanels(engine)
        let paper = NSPrintInfo.shared.paperSize

        _ = try await openTabAndWait(fixtureURL("/qa/endless"))
        var count = browser.pageOutputCount
        let started = Date()
        browser.exportPDF()
        var outcome = await waitForOutcome(after: count, in: browser, timeout: 120)
        let seconds = Date().timeIntervalSince(started)
        let endless = outputFolder.appendingPathComponent("Endless.pdf")
        XCTAssertEqual(outcome, .saved(endless))
        let endlessDoc = try XCTUnwrap(pdf(endless))
        print("M12BQA-METRIC endless-export pages=\(endlessDoc.pages) seconds=\(String(format: "%.1f", seconds)) bytes=\((try? Data(contentsOf: endless).count) ?? 0)")
        XCTAssertEqual(endlessDoc.pages, PageOutput.maxPDFPages, "Capped at \(PageOutput.maxPDFPages) pages")
        XCTAssertTrue(endlessDoc.pageTexts.first?.contains("QAENDLESSTOP") == true)
        XCTAssertFalse(endlessDoc.text.contains("QAENDLESSBOTTOM"), "Past the cap is left out")
        let message = try XCTUnwrap(notice(in: window)?.message)
        XCTAssertEqual(message, "Saved “Endless.pdf” (the first \(PageOutput.maxPDFPages) pages)",
                       "The notice says the PDF stopped at the cap")
        XCTAssertLessThan(seconds, 90)

        // A long article past WebKit's 14 400 pt PDF page (#121): all of it, to the last line.
        let longTab = try await openTabAndWait(qaArticleURL("Very Long", paragraphs: 700, tag: "VL"))
        let longHeight = try await js("document.documentElement.scrollHeight", in: longTab) as? Double ?? 0
        XCTAssertGreaterThan(longHeight, 20_000, "Taller than one 14 400 pt PDF page")
        count = browser.pageOutputCount
        browser.exportPDF()
        outcome = await waitForOutcome(after: count, in: browser, timeout: 60)
        let veryLong = outputFolder.appendingPathComponent("Very Long.pdf")
        XCTAssertEqual(outcome, .saved(veryLong))
        let veryLongDoc = try XCTUnwrap(pdf(veryLong))
        print("M12BQA-METRIC very-long scrollHeight=\(Int(longHeight)) pages=\(veryLongDoc.pages)")
        XCTAssertEqual(occurrences("QAENDVL", in: veryLongDoc.text), 700, "Every paragraph, past 14 400 pt too")
        XCTAssertTrue(veryLongDoc.pageTexts.last?.contains("QALASTVL") == true, "The last line is on the last page")
        XCTAssertEqual(notice(in: window)?.message, "Saved “Very Long.pdf”")

        _ = try await openTabAndWait(fixtureURL("/qa/huge"))
        count = browser.pageOutputCount
        browser.exportPDF()
        outcome = await waitForOutcome(after: count, in: browser, timeout: 60)
        let huge = outputFolder.appendingPathComponent("Huge.pdf")
        XCTAssertEqual(outcome, .saved(huge))
        let hugeDoc = try XCTUnwrap(pdf(huge))
        print("M12BQA-METRIC huge-export pages=\(hugeDoc.pages)")
        XCTAssertGreaterThanOrEqual(hugeDoc.pages, 5, "6000 px of line and picture span several sheets")
        XCTAssertTrue(hugeDoc.text.contains("QAHUGEBEFORE") && hugeDoc.text.contains("QAHUGEAFTER"))
        XCTAssertEqual(occurrences("QAHUGELINE", in: hugeDoc.text), 1, "The tall line's text is there once")
        for (index, box) in hugeDoc.boxes.enumerated() {
            XCTAssertEqual(box.height / box.width, paper.height / paper.width, accuracy: 0.02, "Page \(index + 1) is paper-shaped")
        }
        XCTAssertEqual(notice(in: window)?.message, "Saved “Huge.pdf”", "No cap note under the cap")

        _ = try await openTabAndWait(fixtureURL("/qa/empty"))
        count = browser.pageOutputCount
        browser.exportPDF()
        outcome = await waitForOutcome(after: count, in: browser)
        let empty = outputFolder.appendingPathComponent("Empty.pdf")
        XCTAssertEqual(outcome, .saved(empty))
        XCTAssertEqual(pdf(empty)?.pages, 1)
        count = browser.pageOutputCount
        pressPrint(in: window)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        count = browser.pageOutputCount
        pressSavePageAs(in: window)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("Empty.webarchive")))
    }

    // MARK: 7. A page that keeps changing; a zoomed page

    /// A page that adds a paragraph and resizes a box every 15 ms still exports (bounded, readable, starts with its
    /// first line); a page zoomed to 150 % is cut between lines with every paragraph exactly once.
    func caseChangingAndZoomedPagesExportCleanly() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        answerPanels(engine)

        _ = try await openTabAndWait(fixtureURL("/qa/churn"))
        try await Task.sleep(for: .milliseconds(300))
        var count = browser.pageOutputCount
        browser.exportPDF()
        var outcome = await waitForOutcome(after: count, in: browser)
        let churn = outputFolder.appendingPathComponent("Churn.pdf")
        XCTAssertEqual(outcome, .saved(churn))
        let churnDoc = try XCTUnwrap(pdf(churn))
        XCTAssertGreaterThan(churnDoc.pages, 1)
        XCTAssertLessThanOrEqual(churnDoc.pages, PageOutput.maxPDFPages)
        XCTAssertTrue(churnDoc.pageTexts.first?.contains("QAFIRSTC") == true)
        let churnParagraphs = occurrences("QAENDC", in: churnDoc.text)
        print("M12BQA-METRIC churn pages=\(churnDoc.pages) paragraphs=\(churnParagraphs) of 120")

        for zoom in [1.5, 0.75] {
            let tab = try await openTabAndWait(qaArticleURL("Zoomed \(Int(zoom * 100))", paragraphs: 150, tag: "ZOOM"))
            tab.pageZoom = zoom
            try await Task.sleep(for: .milliseconds(400))
            count = browser.pageOutputCount
            browser.exportPDF()
            outcome = await waitForOutcome(after: count, in: browser)
            let file = outputFolder.appendingPathComponent("Zoomed \(Int(zoom * 100)).pdf")
            XCTAssertEqual(outcome, .saved(file))
            let doc = try XCTUnwrap(pdf(file))
            print("M12BQA-METRIC zoom=\(zoom) pages=\(doc.pages)")
            XCTAssertGreaterThan(doc.pages, 1)
            XCTAssertEqual(occurrences("QAENDZOOM", in: doc.text), 150, "Zoom \(zoom): every paragraph once")
            // Zoomed in, a paragraph wraps onto two lines and may continue on the next page; but no line is cut, so
            // every paragraph's words are all there once the pages are joined.
            let joined = doc.text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            for number in [1, 37, 75, 112, 150] {
                XCTAssertEqual(occurrences("QAPARAZOOM \(number) of the adversarial article about wombats, quokkas and bilbies, long enough to wrap QAENDZOOM", in: joined), 1,
                               "Zoom \(zoom): paragraph \(number) is whole")
            }
            let wholeParagraphs = occurrences("of the adversarial article about wombats, quokkas and bilbies, long enough to wrap QAENDZOOM", in: joined)
            XCTAssertEqual(wholeParagraphs, 150, "Zoom \(zoom): no line lost or cut at a page break")
            XCTAssertTrue(doc.pageTexts.last?.contains("QALASTZOOM") == true)
        }
    }

    /// Save Page As Writes AWeb Archive With Subresources And Frames. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testSavePageAsWritesAWebArchiveThatDecodes (caseSavePageAsWritesAWebArchiveThatDecodes)
    ///  - AdversarialPrintSaveE2ETests.testWebArchiveHoldsSubresourcesAndFrames (caseWebArchiveHoldsSubresourcesAndFrames)
    func testSavePageAsWritesAWebArchiveWithSubresourcesAndFrames() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testSavePageAsWritesAWebArchiveThatDecodes") { try await caseSavePageAsWritesAWebArchiveThatDecodes() }
        try await scenario("AdversarialPrintSaveE2ETests.testWebArchiveHoldsSubresourcesAndFrames") { try await caseWebArchiveHoldsSubresourcesAndFrames() }
    }

    // MARK: Save Page As

    /// ⇧⌘S from a focused page field writes a web archive that decodes, holds the page's HTML and its image.
    func caseSavePageAsWritesAWebArchiveThatDecodes() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerArticle()
        let browser = try browser
        let engine = try engine
        let url = articleURL("Archive Me")
        let tab = try await openTabAndWait(url)
        try answerPanels()
        try await focusField(in: tab, window: window)

        let count = browser.pageOutputCount
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "S", modifierFlags: [.command, .shift], keyCode: 1, in: window))
        let outcome = await waitForOutcome(after: count, in: browser)
        let file = outputFolder.appendingPathComponent("Archive Me.webarchive")
        XCTAssertEqual(outcome, .saved(file))
        XCTAssertEqual(engine.savePanelRequests.last?.purpose, .webArchive)
        XCTAssertEqual(engine.savePanelRequests.last?.allowedContentTypes, [.webArchive])
        let data = try Data(contentsOf: file)
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let main = try XCTUnwrap(plist["WebMainResource"] as? [String: Any], "A web archive has a main resource")
        let html = String(decoding: try XCTUnwrap(main["WebResourceData"] as? Data), as: UTF8.self)
        XCTAssertTrue(html.contains("M12BFIRSTMARKER") && html.contains("M12BLASTMARKER"), "The archive holds the page HTML")
        XCTAssertEqual(main["WebResourceURL"] as? String, url.absoluteString)
        let subresources = plist["WebSubresources"] as? [[String: Any]] ?? []
        XCTAssertTrue(subresources.contains { ($0["WebResourceURL"] as? String)?.hasSuffix("/m12b/pixel.png") == true },
                      "The page's image is archived too")
        let typed = try await js("document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(typed, "ab", "⇧⌘S typed nothing into the page")
        XCTAssertTrue(browser.isSidebarCollapsed == false, "⇧⌘S isn't ⌘S (the sidebar stays)")

        // File ▸ Save Page As… (⇧⌘S) and the Command Bar.
        XCTAssertEqual(menuItem("Save Page As…")?.keyEquivalent.lowercased(), "s")
        XCTAssertEqual(menuItem("Save Page As…")?.keyEquivalentModifierMask, [.command, .shift])
        try engine.savePanelResponder = { [folder = outputFolder!] _ in folder.appendingPathComponent("menu.webarchive") }
        var next = browser.pageOutputCount
        try runMenuItem("Save Page As…")
        var menuOutcome = await waitForOutcome(after: next, in: browser)
        XCTAssertEqual(menuOutcome, .saved(outputFolder.appendingPathComponent("menu.webarchive")))
        try engine.savePanelResponder = { [folder = outputFolder!] _ in folder.appendingPathComponent("bar.webarchive") }
        next = browser.pageOutputCount
        try runCommand("save page as", in: browser)
        menuOutcome = await waitForOutcome(after: next, in: browser)
        XCTAssertEqual(menuOutcome, .saved(outputFolder.appendingPathComponent("bar.webarchive")))
        XCTAssertEqual(filesInOutput(), ["Archive Me.webarchive", "bar.webarchive", "menu.webarchive"])

        // An open Peek is the page in front: it is the one saved (not the tab under it).
        try answerPanels()
        browser.showPeek(articleURL("Peeked Page"))
        let peekTab = try XCTUnwrap(browser.peek?.tab)
        let peekLoaded = await waitForLoad(of: peekTab, title: "Peeked Page")
        XCTAssertTrue(peekLoaded)
        next = browser.pageOutputCount
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "S", modifierFlags: [.command, .shift], keyCode: 1, in: window))
        menuOutcome = await waitForOutcome(after: next, in: browser)
        XCTAssertEqual(menuOutcome, .saved(outputFolder.appendingPathComponent("Peeked Page.webarchive")))
        XCTAssertNotNil(browser.peek, "The Fold stays open")
    }

    // MARK: 8. Web archives

    /// A page with a stylesheet, a script, an image and an iframe: the archive decodes and holds all of them (the
    /// frame as a subframe archive), and the page's script-set title names the file; a crashed page refuses.
    func caseWebArchiveHoldsSubresourcesAndFrames() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        answerPanels(engine)
        let tab = try await openTabAndWait(fixtureURL("/qa/rich"))
        _ = await waitUntil(timeout: 5) { tab.state.title == "Rich Page" }
        _ = await waitUntil(timeout: 5) { self.fixtureServer.requestCount(matchingPath: "/qa/inner") >= 1 }
        try await Task.sleep(for: .milliseconds(300))

        let count = browser.pageOutputCount
        pressSavePageAs(in: window)
        let outcome = await waitForOutcome(after: count, in: browser)
        let file = outputFolder.appendingPathComponent("Rich Page.webarchive")
        XCTAssertEqual(outcome, .saved(file))
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        let main = try XCTUnwrap(plist["WebMainResource"] as? [String: Any])
        XCTAssertTrue(String(decoding: try XCTUnwrap(main["WebResourceData"] as? Data), as: UTF8.self).contains("QARICHBODY"))
        let subresources = plist["WebSubresources"] as? [[String: Any]] ?? []
        let urls = subresources.compactMap { $0["WebResourceURL"] as? String }
        for path in ["/qa/style.css", "/qa/app.js", "/qa/pic.png"] {
            XCTAssertTrue(urls.contains { $0.hasSuffix(path) }, "\(path) archived (have \(urls))")
        }
        let css = subresources.first { ($0["WebResourceURL"] as? String)?.hasSuffix("/qa/style.css") == true }
        XCTAssertTrue((css?["WebResourceData"] as? Data).map { String(decoding: $0, as: UTF8.self).contains("QACSS") } == true)
        let frames = plist["WebSubframeArchives"] as? [[String: Any]] ?? []
        let frameHTML = frames.compactMap { (($0["WebMainResource"] as? [String: Any])?["WebResourceData"] as? Data) }
            .map { String(decoding: $0, as: UTF8.self) }
        XCTAssertTrue(frameHTML.contains { $0.contains("QARICHFRAME") }, "The iframe is a subframe archive")

        // The archive opens again in a tab (file: URL) with its text.
        let reopened = try await openTabAndWait(file)
        let text = try await js("document.body.innerText", in: reopened) as? String
        XCTAssertTrue(text?.contains("QARICHBODY") == true, "The saved archive opens in Aere")

        // A crashed web process: refused, nothing written.
        let pid = try XCTUnwrap(try webView(of: tab).value(forKey: "_webProcessIdentifier") as? Int32)
        browser.selectTab(id: tab.id)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        _ = await waitUntil(timeout: 10) { tab.state.isCrashed }
        let before = files()
        let crashCount = browser.pageOutputCount
        pressSavePageAs(in: window)
        let crashed = await waitForOutcome(after: crashCount, in: browser, timeout: 5)
        XCTAssertEqual(crashed, .refused(.crashed))
        XCTAssertEqual(files(), before)
    }

    /// Cancelling And Rapid Fire Panels Save The Right Page Once. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testCancellingTheSavePanelWritesNothing (caseCancellingTheSavePanelWritesNothing)
    ///  - AdversarialPrintSaveE2ETests.testRapidFireAndPendingPanelsSaveTheRightPageOnce (caseRapidFireAndPendingPanelsSaveTheRightPageOnce)
    func testCancellingAndRapidFirePanelsSaveTheRightPageOnce() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testCancellingTheSavePanelWritesNothing") { try await caseCancellingTheSavePanelWritesNothing() }
        try await scenario("AdversarialPrintSaveE2ETests.testRapidFireAndPendingPanelsSaveTheRightPageOnce") { try await caseRapidFireAndPendingPanelsSaveTheRightPageOnce() }
    }

    // MARK: Cancel

    /// Cancelling the save panel writes nothing and shows no notice; the next export still works.
    func caseCancellingTheSavePanelWritesNothing() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerArticle()
        let browser = try browser
        let engine = try engine
        _ = try await openTabAndWait(articleURL("Cancel Me"))
        try answerPanels(with: nil)

        for run in [{ browser.exportPDF() }, { browser.savePageAs() }] {
            let count = browser.pageOutputCount
            run()
            let outcome = await waitForOutcome(after: count, in: browser)
            XCTAssertEqual(outcome, .cancelled)
            XCTAssertFalse(browser.isSavingPage)
        }
        XCTAssertEqual(engine.savePanelRequests.map(\.purpose), [.pdf, .webArchive])
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(filesInOutput(), [], "Nothing written")
        XCTAssertEqual(notice(in: window)?.isHidden, true, "No notice for a cancelled panel")

        // No hook at all under tests = cancelled, never a real panel.
        engine.savePanelResponder = nil
        let count = browser.pageOutputCount
        browser.exportPDF()
        let outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(window.attachedSheet)

        // Busy: a second export while the first is still making its PDF is refused, and the first still lands.
        try answerPanels()
        let first = browser.pageOutputCount
        browser.exportPDF()
        XCTAssertTrue(browser.isSavingPage)
        browser.savePageAs()
        XCTAssertEqual(browser.lastPageOutput, .refused(.busy))
        _ = await waitUntil(timeout: 20) { !browser.isSavingPage }
        XCTAssertEqual(browser.lastPageOutput, .saved(outputFolder.appendingPathComponent("Cancel Me.pdf")))
        XCTAssertEqual(browser.pageOutputCount, first + 2)
        XCTAssertEqual(filesInOutput(), ["Cancel Me.pdf"])
    }

    // MARK: 3. Rapid fire and pending panels

    /// ⇧⌘S, ⌘P, Export and ⇧⌘S again while a save panel is still open are refused as busy (nothing else asked or
    /// printed); switching tabs before answering still saves the page that was asked for; ⌘P twice quickly prints
    /// once; switching tabs mid-export saves the original page.
    func caseRapidFireAndPendingPanelsSaveTheRightPageOnce() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        let alpha = try await openTabAndWait(qaArticleURL("Alpha", paragraphs: 3, tag: "ALPHA"))
        let bravo = try await openTabAndWait(qaArticleURL("Bravo", paragraphs: 3, tag: "BRAVO"))
        browser.selectTab(id: alpha.id)
        XCTAssertEqual(browser.selectedTabID, alpha.id)

        var pending: [(request: SavePanelRequest, answer: @MainActor (URL?) -> Void)] = []
        engine.savePanelDeferredResponder = { request, answer in pending.append((request, answer)) }
        engine.printResponder = { [folder = outputFolder!] _ in folder.appendingPathComponent("never.pdf") }

        pressSavePageAs(in: window)
        XCTAssertEqual(pending.count, 1)
        XCTAssertTrue(browser.isSavingPage)
        var count = browser.pageOutputCount
        pressSavePageAs(in: window)
        XCTAssertEqual(browser.lastPageOutput, .refused(.busy))
        pressPrint(in: window)
        XCTAssertEqual(browser.lastPageOutput, .refused(.busy))
        try runCommand("export as pdf", in: browser)
        XCTAssertEqual(browser.lastPageOutput, .refused(.busy))
        XCTAssertEqual(browser.pageOutputCount, count + 3)
        XCTAssertEqual(pending.count, 1, "No second panel while one is open")
        XCTAssertEqual(engine.printRequests.count, 0, "No print job while a panel is open")
        XCTAssertEqual(notice(in: window)?.message, "Still saving the last one…")

        // Switch to Bravo, then answer: Alpha (the page asked for) is saved.
        browser.selectTab(id: bravo.id)
        count = browser.pageOutputCount
        let first = pending.removeFirst()
        XCTAssertEqual(first.request.suggestedFilename, "Alpha.webarchive")
        first.answer(outputFolder.appendingPathComponent("first.webarchive"))
        var outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("first.webarchive")))
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: outputFolder.appendingPathComponent("first.webarchive")), format: nil) as? [String: Any])
        let main = try XCTUnwrap(plist["WebMainResource"] as? [String: Any])
        let html = String(decoding: try XCTUnwrap(main["WebResourceData"] as? Data), as: UTF8.self)
        XCTAssertTrue(html.contains("QAFIRSTALPHA"), "The page asked for was saved")
        XCTAssertFalse(html.contains("QAFIRSTBRAVO"))

        // A pending panel answered with Cancel: nothing written, no notice.
        pressSavePageAs(in: window)
        XCTAssertEqual(pending.count, 1)
        count = browser.pageOutputCount
        pending.removeFirst().answer(nil)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .cancelled)

        // A pending panel whose tab is closed before it's answered: a notice, no file.
        let doomed = try await openTabAndWait(qaArticleURL("Doomed", tag: "DOOMED"))
        browser.exportPDF()
        XCTAssertEqual(pending.count, 1)
        browser.closeTab(id: doomed.id)
        count = browser.pageOutputCount
        pending.removeFirst().answer(outputFolder.appendingPathComponent("doomed.pdf"))
        outcome = await waitForOutcome(after: count, in: browser)
        if case .saved(let url)? = outcome {
            // Saving the page the user asked for is fine too, as long as it is that page, whole.
            XCTAssertTrue(pdf(url)?.text.contains("QALASTDOOMED") == true, "A saved file is the closed page, whole")
        } else {
            XCTAssertEqual(outcome, .refused(.noPage))
            XCTAssertFalse(FileManager.default.fileExists(atPath: outputFolder.appendingPathComponent("doomed.pdf").path))
        }
        XCTAssertFalse(browser.isSavingPage)

        // ⌘P twice quickly: one print job, of the selected page.
        answerPanels(engine)
        browser.selectTab(id: bravo.id)
        count = browser.pageOutputCount
        pressPrint(in: window)
        pressPrint(in: window)
        _ = await waitUntil(timeout: 20) { !browser.isSavingPage && browser.pageOutputCount >= count + 2 }
        XCTAssertEqual(engine.printRequests.count, 1, "The second ⌘P while printing is refused")
        XCTAssertEqual(engine.printRequests.last?.tabID, bravo.id)
        XCTAssertEqual(browser.lastPageOutput, .printed)
        XCTAssertTrue(pdf(outputFolder.appendingPathComponent("print-1.pdf"))?.text.contains("QALASTBRAVO") == true)

        // Switch tabs mid-export: the long page asked for is the one saved, whole.
        let long = try await openTabAndWait(qaArticleURL("Long Alpha", paragraphs: 200, tag: "LONG"))
        count = browser.pageOutputCount
        browser.exportPDF()
        browser.selectTab(id: bravo.id)
        outcome = await waitForOutcome(after: count, in: browser)
        let file = outputFolder.appendingPathComponent("Long Alpha.pdf")
        XCTAssertEqual(outcome, .saved(file))
        let doc = try XCTUnwrap(pdf(file))
        XCTAssertEqual(occurrences("QAENDLONG", in: doc.text), 200, "Every paragraph of the page asked for, once")
        XCTAssertFalse(doc.text.contains("BRAVO"), "Nothing of the tab switched to")
        XCTAssertEqual(browser.selectedTabID, bravo.id)
        XCTAssertNotNil(long)
        XCTAssertEqual(notice(in: window)?.message, "Saved “Long Alpha.pdf”", "The notice shows in the window that asked")
    }

    /// Unsavable Pages Unwritable Destinations And Hostile Titles. Merged cases, run in order (each starts its own session):
    ///  - PrintSaveSmokeE2ETests.testPagesThatCantBeSavedShowANoticeAndWriteNothing (casePagesThatCantBeSavedShowANoticeAndWriteNothing)
    ///  - AdversarialPrintSaveE2ETests.testUnwritableDestinationsShowANoticeAndWriteNothing (caseUnwritableDestinationsShowANoticeAndWriteNothing)
    ///  - AdversarialPrintSaveE2ETests.testHostileTitlesBecomeSafeSingleFileNames (caseHostileTitlesBecomeSafeSingleFileNames)
    /// Guards lessons: #610.
    func testUnsavablePagesUnwritableDestinationsAndHostileTitles() async throws {
        try await scenario("PrintSaveSmokeE2ETests.testPagesThatCantBeSavedShowANoticeAndWriteNothing (#610)") { try await casePagesThatCantBeSavedShowANoticeAndWriteNothing() }
        try await scenario("AdversarialPrintSaveE2ETests.testUnwritableDestinationsShowANoticeAndWriteNothing") { try await caseUnwritableDestinationsShowANoticeAndWriteNothing() }
        try await scenario("AdversarialPrintSaveE2ETests.testHostileTitlesBecomeSafeSingleFileNames") { try await caseHostileTitlesBecomeSafeSingleFileNames() }
    }

    // MARK: Refusals

    /// The start page, about:blank, a data: page, an Easel and a crashed tab can't be printed or saved: a Scribble
    /// notice says why, no panel is asked for and no file is written.
    func casePagesThatCantBeSavedShowANoticeAndWriteNothing() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerArticle()
        let browser = try browser
        let engine = try engine
        try answerPanels()

        func expect(_ error: PageOutputError, _ action: PageOutputAction, file: StaticString = #filePath, line: UInt = #line) async {
            let count = browser.pageOutputCount
            switch action {
            case .print: XCTAssertTrue(driver.sendKeyEquivalent(characters: "p", modifierFlags: .command, keyCode: 35, in: window))
            case .exportPDF: browser.run(.exportPDF)
            case .savePageAs:
                XCTAssertTrue(driver.sendKeyEquivalent(characters: "S", modifierFlags: [.command, .shift], keyCode: 1, in: window))
            }
            let outcome = await waitForOutcome(after: count, in: browser, timeout: 5)
            XCTAssertEqual(outcome, .refused(error), "\(action)", file: file, line: line)
            XCTAssertEqual(notice(in: window)?.message, error.message(for: action), file: file, line: line)
            XCTAssertEqual(notice(in: window)?.isHidden, false, file: file, line: line)
            XCTAssertEqual(notice(in: window)?.kind, .problem, file: file, line: line)
        }

        // Start page (nothing selected).
        browser.deselectAll()
        XCTAssertNil(browser.selectedTab)
        for action in [PageOutputAction.print, .exportPDF, .savePageAs] { await expect(.noPage, action) }
        saveSnapshot(window: window, "m12b-refused-start-page-light")

        // about:blank and a data: page.
        let blank = browser.openTab(url: URL(string: "about:blank"))
        _ = await waitForLoad(of: blank)
        await expect(.noPage, .exportPDF)
        let data = browser.openTab(url: URL(string: "data:text/html,<title>Data</title><p>hi</p>"))
        _ = await waitForLoad(of: data)
        await expect(.unsupportedPage, .savePageAs)

        // An Easel. (Easel canvas round, owner's rule) Page keys do nothing on an Easel, quietly: no notice, no
        // outcome, no panel; only the ignore counter moves (#610).
        let easel = try XCTUnwrap(browser.newEasel())
        XCTAssertEqual(browser.selectedTabID, easel)
        let ignoredBefore = browser.ignoredPageRequests
        let outputsBefore = browser.pageOutputCount
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "p", modifierFlags: .command, keyCode: 35, in: window))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "S", modifierFlags: [.command, .shift], keyCode: 1, in: window))
        XCTAssertEqual(browser.ignoredPageRequests, ignoredBefore + 2, "⌘P and ⇧⌘S are ignored on a Sketchbook")
        XCTAssertEqual(browser.pageOutputCount, outputsBefore, "Nothing is printed or saved from a Sketchbook")

        // A crashed tab (its WebContent process killed).
        let tab = try await openTabAndWait(articleURL("Crash Me"))
        let pid = try XCTUnwrap(try webView(of: tab).value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        let crashed = await waitUntil(timeout: 10) { tab.state.isCrashed }
        XCTAssertTrue(crashed)
        await expect(.crashed, .exportPDF)
        await expect(.crashed, .print)
        await expect(.crashed, .savePageAs)

        XCTAssertEqual(engine.savePanelRequests.count, 0, "No save panel for a page that can't be saved")
        XCTAssertEqual(engine.printRequests.count, 0, "No print job either")
        XCTAssertEqual(filesInOutput(), [])
        XCTAssertNil(window.attachedSheet)

        // After a reload the same tab exports fine.
        tab.recoverFromCrash()
        _ = await waitUntil(timeout: 10) { !tab.state.isCrashed && !tab.state.isLoading && tab.isLoaded }
        let count = browser.pageOutputCount
        browser.exportPDF()
        let outcome = await waitForOutcome(after: count, in: browser, timeout: 20)
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("Crash Me.pdf")))
        XCTAssertEqual(notice(in: window)?.kind, .saved)
    }

    // MARK: 2. Destinations that can't be written

    /// A save-panel answer in a folder that doesn't exist, in a read-only folder, under a file, or naming an existing
    /// folder: a "Couldn't …" notice each time (never a crash or a silent nothing), nothing written, the folder kept,
    /// and the next export works.
    func caseUnwritableDestinationsShowANoticeAndWriteNothing() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        _ = try await openTabAndWait(qaArticleURL("Unwritable"))

        let readOnly = outputFolder.appendingPathComponent("read-only", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        let existingFolder = outputFolder.appendingPathComponent("Existing.pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: existingFolder, withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: existingFolder.appendingPathComponent("precious.txt"))
        let plainFile = outputFolder.appendingPathComponent("plain.txt")
        try Data("plain".utf8).write(to: plainFile)

        let destinations: [(String, URL)] = [
            ("missing folder", outputFolder.appendingPathComponent("no/such/folder/x.pdf")),
            ("read-only folder", readOnly.appendingPathComponent("x.pdf")),
            ("under a file", plainFile.appendingPathComponent("x.pdf")),
            ("an existing folder", existingFolder),
        ]
        for (label, destination) in destinations {
            for action in [PageOutputAction.exportPDF, .savePageAs] {
                engine.savePanelResponder = { _ in destination }
                let count = browser.pageOutputCount
                if action == .exportPDF { browser.exportPDF() } else { pressSavePageAs(in: window) }
                let outcome = await waitForOutcome(after: count, in: browser)
                guard case .refused(.failed(let reason))? = outcome else {
                    XCTFail("\(label) / \(action): expected a failure, got \(String(describing: outcome))")
                    continue
                }
                XCTAssertFalse(reason.isEmpty)
                let message = try XCTUnwrap(notice(in: window)?.message)
                XCTAssertEqual(message, PageOutputError.failed(reason).message(for: action))
                XCTAssertTrue(message.hasPrefix(action == .exportPDF ? "Couldn't export this page as a PDF" : "Couldn't save this page"),
                              "Readable message: \(message)")
                XCTAssertEqual(notice(in: window)?.kind, .problem)
                XCTAssertEqual(notice(in: window)?.isHidden, false)
                XCTAssertFalse(browser.isSavingPage)
            }
        }
        XCTAssertEqual(files(in: readOnly), [])
        XCTAssertEqual(files(in: existingFolder), ["precious.txt"], "The folder named as the destination is untouched")
        XCTAssertEqual(try String(contentsOf: plainFile, encoding: .utf8), "plain")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputFolder.appendingPathComponent("no").path))
        saveSnapshot(window: window, "m12b-qa-unwritable-notice-light")

        // The window isn't stuck: the next export lands.
        answerPanels(engine)
        let count = browser.pageOutputCount
        browser.exportPDF()
        let outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent("Unwritable.pdf")))
    }

    // MARK: 1. Hostile titles

    /// Page titles with path separators, `..`, leading dots, NUL and control characters, bidi overrides, invisible
    /// characters, 500 characters, emoji and RTL text: the suggested name is always one visible path component of at
    /// most 255 bytes ending in the right extension, and the file lands directly in the chosen folder.
    func caseHostileTitlesBecomeSafeSingleFileNames() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        answerPanels(engine)
        let bidi: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]

        func checkName(_ name: String, ext: String, for title: String, file: StaticString = #filePath, line: UInt = #line) {
            let shown = title.debugDescription.prefix(60)
            XCTAssertEqual((name as NSString).lastPathComponent, name, "One component for \(shown)", file: file, line: line)
            XCTAssertFalse(name.contains("/") || name.contains(":") || name.contains("\\"), "\(name) for \(shown)", file: file, line: line)
            XCTAssertFalse(name.hasPrefix("."), "Not hidden: \(name) for \(shown)", file: file, line: line)
            XCTAssertFalse(name.unicodeScalars.contains { $0.properties.generalCategory == .control || bidi.contains($0.value) },
                           "No control or bidi characters for \(shown)", file: file, line: line)
            XCTAssertLessThanOrEqual(name.utf8.count, 255, "≤ 255 bytes for \(shown)", file: file, line: line)
            XCTAssertTrue(name.hasSuffix("." + ext), "\(name) ends in .\(ext)", file: file, line: line)
            let base = String(name.dropLast(ext.count + 1))
            XCTAssertTrue(base.unicodeScalars.contains {
                !$0.properties.isWhitespace && $0.properties.generalCategory != .format
                    && $0.properties.generalCategory != .nonspacingMark && $0.properties.generalCategory != .enclosingMark
            }, "A visible name for \(shown): \(name.debugDescription)", file: file, line: line)
            XCTAssertNotEqual(base, "..", file: file, line: line)
        }

        let hostile = [
            "../../../../etc/passwd", "..", ".", "...", ".hidden", "/", ":", "\\", "a/b:c\\d", "~/Desktop/x",
            "nul\u{0}byte", "tab\tnew\nline\r", "\u{1}\u{2}\u{7F}", "evil\u{202E}fdp.exe", "\u{202E}", "\u{2066}x\u{2069}",
            "\u{200B}", "\u{200B}\u{200D}\u{FEFF}", "\u{301}\u{301}", "   ", "\u{3000}", "", "-", "line\u{2028}sep",
            String(repeating: "a", count: 500), String(repeating: "😀", count: 300), String(repeating: "👩‍👩‍👧‍👦", count: 80),
            String(repeating: "مرحبا ", count: 120), "Report.pdf.pdf", "x.webarchive", "CON", "  .pdf",
            String(repeating: "/", count: 300), String(repeating: ".", count: 300) + "x",
        ]
        for title in hostile {
            for ext in ["pdf", "webarchive"] {
                let name = PageOutput.suggestedFilename(title: title, url: nil, pathExtension: ext)
                checkName(name, ext: ext, for: title)
            }
        }
        // The host fallback can't be abused either (an IPv6 literal has colons).
        let v6 = PageOutput.suggestedFilename(title: "", url: URL(string: "http://[::1]:8080/x"), pathExtension: "pdf")
        checkName(v6, ext: "pdf", for: "[::1]")

        // Through real pages: the page sets a hostile title, ⇧⌘S and Export as PDF use it.
        let window = try mainWindow(of: browser)
        let tab = try await openTabAndWait(qaArticleURL("Plain"))
        for title in ["../../../evil:name/\u{202E}gpj.exe", "\u{0}\u{1}..", String(repeating: "Ω/", count: 300), "\u{200B}"] {
            let shown = try await setTitle(title, of: tab)
            var count = browser.pageOutputCount
            pressSavePageAs(in: window)
            var outcome = await waitForOutcome(after: count, in: browser)
            let archiveName = try XCTUnwrap(engine.savePanelRequests.last?.suggestedFilename)
            checkName(archiveName, ext: "webarchive", for: shown)
            XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent(archiveName)), "Saved for \(shown.debugDescription)")
            count = browser.pageOutputCount
            browser.exportPDF()
            outcome = await waitForOutcome(after: count, in: browser)
            let pdfName = try XCTUnwrap(engine.savePanelRequests.last?.suggestedFilename)
            checkName(pdfName, ext: "pdf", for: shown)
            XCTAssertEqual(outcome, .saved(outputFolder.appendingPathComponent(pdfName)))
        }
        // Everything is a direct child of the chosen folder (no folder was created by a name).
        var isDirectory: ObjCBool = false
        for name in files() {
            XCTAssertTrue(FileManager.default.fileExists(atPath: outputFolder.appendingPathComponent(name).path, isDirectory: &isDirectory))
            XCTAssertFalse(isDirectory.boolValue, "\(name) is a file")
        }
        XCTAssertGreaterThanOrEqual(files().count, 4)
    }
}

/// The rows a normal (non-incognito) window's downloads list shows (the same filter as the downloads card).
@MainActor
enum DownloadsListModelProbe {
    static func visibleInNormalWindow(_ center: DownloadCenter) -> [DownloadItem] {
        center.items.filter { !$0.isPrivate }
    }
}
