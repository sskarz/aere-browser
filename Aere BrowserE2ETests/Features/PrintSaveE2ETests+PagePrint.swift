//
//  PrintSaveE2ETests+PagePrint.swift
//  Aere BrowserE2ETests
//
//  (Sanskar 2026-12-29) A page's own Print button did nothing in Aere: nobody answered WebKit's
//  `window.print()`. Real clicks here; the jobs are saved as PDFs, no print window shows.
//

@testable import Aere_Browser
import AppKit
import PDFKit
import WebKit
import XCTest

@MainActor
extension PrintSaveE2ETests {
    private func registerPrintingPages() {
        let frame = fixtureServer.secondaryBaseURL.absoluteString + "/qa/printing-frame"
        fixtureServer.registerRoute("/qa/printing-frame") { _ in
            .html("<!doctype html><title>In</title><button id='in' onclick='print()'>Print</button><p>QAONLYFRAME</p>")
        }
        fixtureServer.registerRoute("/qa/printing") { _ in
            .html("""
            <!doctype html><title>Printing</title>
            <style>button { display: block; margin: 12px; width: 160px; height: 32px; } @media print { .screen { display: none } }</style>
            <button id="print">Print</button><button id="twice">Twice</button><button id="frame">Frame</button><button id="pdf">PDF</button>
            <p>QAPRINTINGPAGE</p><p class="screen">QASCREEN</p>
            <iframe id="f" src="\(frame)" width="300" height="100"></iframe>
            <script>
              let done = 0;
              const say = () => { document.title = 'Done ' + (++done); };
              document.getElementById('print').onclick = () => { print(); say(); };
              document.getElementById('twice').onclick = () => { print(); print(); print(); say(); };
              document.getElementById('pdf').onclick = () => {
                const frame = document.createElement('iframe');
                frame.style.cssText = 'width: 200px; height: 200px';
                frame.onload = () => { frame.contentWindow.print(); say(); };
                frame.src = '/qa/printed.pdf';
                document.body.append(frame);
              };
            </script>
            """)
        }
        fixtureServer.registerRoute("/qa/invoice") { _ in
            .html("""
            <!doctype html><title>Invoice</title><button id="print">Print</button><p id="p">QASCREEN</p>
            <script>
              document.getElementById('print').onclick = () => { p.textContent = 'QAINVOICE'; print(); p.textContent = 'QASCREEN'; };
              const frame = document.createElement('iframe');
              frame.onload = () => { document.title = 'Shown'; };
              frame.src = '/qa/printed.pdf';
              document.body.append(frame);
            </script>
            """)
        }
        fixtureServer.registerRoute("/qa/print-view") { _ in
            .html("<!doctype html><title>View</title><p>QAPRINTVIEW</p><script>onload = () => setTimeout(() => { print(); print(); document.title = 'Viewed'; }, 100);</script>")
        }
    }

    func testAPagesOwnPrintButtonPrintsThePageAFrameAndAPDF() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPrintingPages()
        let browser = try browser
        let engine = try engine
        answerPanels(engine)
        let tab = try await openTabAndWait(fixtureURL("/qa/printing"))
        let web = try webView(of: tab)

        // The page, with its print CSS. Its script goes on once the printing is over.
        var count = browser.pageOutputCount
        var clicked = try await clickElement("#print", in: web)
        XCTAssertTrue(clicked)
        var outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        let page = try XCTUnwrap(pdf(outputFolder.appendingPathComponent("print-1.pdf")))
        XCTAssertTrue(page.text.contains("QAPRINTINGPAGE") && !page.text.contains("QASCREEN"), page.text)
        var went = await waitUntil { tab.state.title == "Done 1" }
        XCTAssertTrue(went, "the page isn't held after its print")
        XCTAssertEqual(engine.printRequests.last?.tabID, tab.id)

        // One press, three prints: one window.
        let jobs = engine.printRequests.count
        count = browser.pageOutputCount
        clicked = try await clickElement("#twice", in: web)
        XCTAssertTrue(clicked)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        went = await waitUntil { tab.state.title == "Done 2" }
        XCTAssertTrue(went)
        XCTAssertEqual(engine.printRequests.count, jobs + 1)

        // A frame of another site prints itself alone.
        count = browser.pageOutputCount
        let corner = try await visibleCenter(of: "#f", in: web)
        let middle = try XCTUnwrap(corner)
        // (Its button is at the frame's top left: 300 × 100 with a 2 pt border.)
        driver.clickDirectly(web, at: web.convert(NSPoint(x: middle.x - 125, y: middle.y - 32), to: nil))
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        let framed = try XCTUnwrap(pdf(outputFolder.appendingPathComponent("print-3.pdf")))
        XCTAssertTrue(framed.text.contains("QAONLYFRAME") && !framed.text.contains("QAPRINTINGPAGE"), framed.text)

        // A PDF in a frame, as soon as the frame has loaded: it printed blank, because WebKit reads the PDF a moment later.
        let body = blackPDF("QAPDFMARK")
        fixtureServer.registerRoute("/qa/printed.pdf") { _ in LocalHTTPFixtureServer.HTTPResponse(contentType: "application/pdf", body: body) }
        count = browser.pageOutputCount
        clicked = try await clickElement("#pdf", in: web)
        XCTAssertTrue(clicked)
        outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        let printed = try XCTUnwrap(pdf(outputFolder.appendingPathComponent("print-4.pdf")))
        XCTAssertTrue(printed.text.contains("QAPDFMARK") && !printed.text.contains("QAPRINTINGPAGE"), printed.text)
        XCTAssertTrue(isInked(outputFolder.appendingPathComponent("print-4.pdf"), at: 30), "cut off at the margins")

        // ⌘P on a PDF in its own tab: all of it, up to the edge. (WebKit reads it a moment after the page has come.)
        let own = try browser.openTab(url: fixtureURL("/qa/printed.pdf"))
        let came = await waitUntil { (own as? WebKitTab)?.showsPDF == true && !own.state.isLoading }
        XCTAssertTrue(came)
        var isWhole = false
        for job in 5...12 where !isWhole {
            count = browser.pageOutputCount
            browser.printPage()
            outcome = await waitForOutcome(after: count, in: browser)
            XCTAssertEqual(outcome, .printed)
            isWhole = isInked(outputFolder.appendingPathComponent("print-\(job).pdf"), at: 6)
        }
        XCTAssertTrue(isWhole, "cut off at the margins")
    }

    /// A page beside a PDF changes itself for its print and back again: it has to be held meanwhile.
    func testAPageThatShowsAPDFIsHeldWhileItPrintsItself() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPrintingPages()
        let body = blackPDF("QAPDFMARK")
        fixtureServer.registerRoute("/qa/printed.pdf") { _ in LocalHTTPFixtureServer.HTTPResponse(contentType: "application/pdf", body: body) }
        let browser = try browser
        answerPanels(try engine)
        let tab = try await openTabAndWait(fixtureURL("/qa/invoice"))
        let shown = await waitUntil { tab.state.title == "Shown" }
        XCTAssertTrue(shown)
        XCTAssertNotNil((tab as? WebKitTab)?.framedPDFAt)
        let count = browser.pageOutputCount
        let clicked = try await clickElement("#print", in: try webView(of: tab))
        XCTAssertTrue(clicked)
        let outcome = await waitForOutcome(after: count, in: browser)
        XCTAssertEqual(outcome, .printed)
        let page = try XCTUnwrap(pdf(outputFolder.appendingPathComponent("print-1.pdf")))
        XCTAssertTrue(page.text.contains("QAINVOICE") && !page.text.contains("QASCREEN"), page.text)
    }

    /// One black page of paper with a word on it.
    private func blackPDF(_ word: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.setFillColor(.black)
        context.fill(box)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (word as NSString).draw(at: NSPoint(x: 200, y: 400), withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.white])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Whether the first page is black `inset` points from its left edge and from its top.
    private func isInked(_ url: URL, at inset: Int) -> Bool {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return false }
        let size = page.bounds(for: .mediaBox).size
        guard let picture = page.thumbnail(of: size, for: .mediaBox).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) else { return false }
        let scale = CGFloat(picture.pixelsWide) / size.width
        func isBlack(_ x: CGFloat, _ y: CGFloat) -> Bool {
            (picture.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1) < 0.3
        }
        return isBlack(CGFloat(inset), size.height / 2) && isBlack(size.width / 2, CGFloat(inset))
    }

    /// A page that prints as it opens gets one window, and isn't held when nobody prints (the job is cancelled).
    func testAPrintViewPrintsOnceByItself() async throws {
        try freshOutputFolder()
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPrintingPages()
        let engine = try engine
        engine.printResponder = nil
        let jobs = engine.printRequests.count
        let tab = try browser.openTab(url: fixtureURL("/qa/print-view"))
        let viewed = await waitUntil { tab.state.title == "Viewed" }
        XCTAssertTrue(viewed)
        XCTAssertEqual(engine.printRequests.count, jobs + 1)
        XCTAssertEqual((tab as? WebKitTab)?.pagePrintAsks, 2)
    }
}
