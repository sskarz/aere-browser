//
//  PageOutput.swift
//  Aere Browser
//
//  (M12b) Getting a page out of the browser: printing (WKWebView.printOperation), Export as PDF
//  (WKWebView.createPDF, the whole page cut into paper-shaped pages), Save Page As (WKWebView.createWebArchiveData,
//  a .webarchive) and the save panel those and "Ask where to save each download" share.
//
//  Under the test host no panel ever shows and nothing reaches a printer: `savePanelResponder` answers save
//  panels (no responder = cancelled) and `printResponder` turns a print job into a PDF file at a temp path
//  (no responder = the job is only recorded).
//

import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers
import WebKit

/// One save panel the browser wants to show.
struct SavePanelRequest: Equatable {
    enum Purpose: String, Equatable {
        case pdf
        case webArchive
        case download
        /// (M14 Capture) A capture saved as a PNG.
        case capture
        /// (Agent experience PR C) An artifact's Share ▾ Save as….
        case artifact
    }

    var purpose: Purpose
    /// The name the panel starts with (already sanitized).
    var suggestedFilename: String
    /// Empty = any type (downloads).
    var allowedContentTypes: [UTType]
    /// The folder the panel opens in (nil = the panel's own last folder).
    var directory: URL?
    var title: String
}

/// One print job the browser wants to run (what the test hook sees).
struct PrintJobRequest: Equatable {
    var tabID: UUID
    var title: String
    var url: URL?
}

/// Why a page couldn't be printed or saved; the message is what the page notice says.
enum PageOutputError: Error, Equatable {
    /// No web page: the start page, an Easel, an empty tab.
    case noPage
    /// An Easel is selected.
    case easel
    /// about:, data:, blob: … pages.
    case unsupportedPage
    /// The page's web content process crashed.
    case crashed
    /// Another export of this window hasn't finished.
    case busy
    /// (M12b QA) The tab went to another page (or reloaded) while its PDF was being made (#122).
    case pageChanged
    /// WebKit or the file system refused.
    case failed(String)

    func message(for action: PageOutputAction) -> String {
        switch self {
        case .noPage: "There's no page to \(action.verb) here."
        case .easel: "Sketchbooks can't be \(action.pastParticiple) yet."
        case .unsupportedPage: "This page can't be \(action.pastParticiple)."
        case .crashed: "This page crashed. Reload it, then try again."
        case .busy: "Still saving the last one…"
        case .pageChanged: "The page changed while it was being \(action.pastParticiple). Try again."
        case .failed(let reason): "\(action.failurePrefix): \(reason)"
        }
    }
}

enum PageOutputAction: String {
    case print, exportPDF, savePageAs

    var verb: String {
        switch self {
        case .print: "print"
        case .exportPDF: "export as a PDF"
        case .savePageAs: "save"
        }
    }

    /// (M12b QA) "Couldn't export this page as a PDF", not "Couldn't export as a PDF this page".
    var failurePrefix: String {
        switch self {
        case .print: "Couldn't print this page"
        case .exportPDF: "Couldn't export this page as a PDF"
        case .savePageAs: "Couldn't save this page"
        }
    }

    var pastParticiple: String {
        switch self {
        case .print: "printed"
        case .exportPDF: "exported as a PDF"
        case .savePageAs: "saved"
        }
    }
}

enum PageOutput {
    /// Pages a PDF export is cut into at most (an endless page stops there).
    static let maxPDFPages = 200
    /// Schemes whose pages can be printed and saved.
    static let supportedSchemes: Set<String> = ["http", "https", "file"]

    /// "<title>.<ext>" made safe for a file name (the same rules as downloads: no path separators, control or
    /// bidi characters, leading dots; ≤ 255 bytes). An empty title falls back to the host, then "Untitled".
    nonisolated static func suggestedFilename(title: String, url: URL?, pathExtension ext: String) -> String {
        var base = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = url?.host() ?? "" }
        if base.isEmpty { base = "Untitled" }
        // "report.pdf" exported as PDF stays "report.pdf".
        if base.lowercased().hasSuffix("." + ext.lowercased()) { base = String(base.dropLast(ext.count + 1)) }
        var name = DownloadCenter.sanitizedFilename(base + "." + ext)
        if name == ext || name == "download" || name.hasPrefix(".") { name = "Untitled." + ext }
        if !name.lowercased().hasSuffix("." + ext.lowercased()) { name += "." + ext }
        // (M12b QA) A title of only invisible characters (zero-width spaces and joiners, combining marks) would
        // make a name that looks like ".pdf".
        let visible = name.dropLast(ext.count + 1).unicodeScalars.contains { scalar in
            let category = scalar.properties.generalCategory
            return !scalar.properties.isWhitespace && !scalar.properties.isDefaultIgnorableCodePoint
                && ![.format, .control, .nonspacingMark, .enclosingMark, .spacingMark].contains(category)
        }
        if !visible { name = "Untitled." + ext }
        return name
    }

    /// The height of one PDF page for content `width` wide: the shape of the default paper (Letter if unknown).
    static func pageHeight(forWidth width: CGFloat) -> CGFloat {
        let paper = NSPrintInfo.shared.paperSize
        guard paper.width > 0, paper.height > 0 else { return width * 11 / 8.5 }
        return (width * paper.height / paper.width).rounded()
    }

    /// The size of the page a `createPDF` without a rect rendered: its width, and the heights of all its PDF pages
    /// added up. WebKit cuts a page taller than 14 400 pt (the PDF page-size limit) into several PDF pages, so the
    /// first page alone is only the top of a long page (#121).
    nonisolated static func renderedPageSize(of data: Data) -> CGSize? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              document.numberOfPages > 0 else { return nil }
        var size = CGSize.zero
        for index in 1...document.numberOfPages {
            guard let box = document.page(at: index)?.getBoxRect(.mediaBox) else { continue }
            size.width = max(size.width, box.width)
            size.height += box.height
        }
        return size
    }

    /// Where to cut a page `totalHeight` tall into pages at most `pageHeight` tall: the slices' (top, bottom).
    /// A cut never goes through a line of text or a small picture (`boxes`, each (top, bottom) in the same units).
    /// It goes in the middle of the lowest real gap between boxes in the lower half of the page (#124): WebKit paints
    /// every line that touches a slice's edge into that slice (clipped), so a cut on the edge two lines share puts one
    /// of them in both pages' text. With no gap there (one long paragraph), it moves up to the top of whatever it
    /// would cross; never above half a page (one box taller than that is cut, like a print would). At most
    /// `maxPages` slices.
    nonisolated static func pageSlices(totalHeight: CGFloat, pageHeight: CGFloat, boxes: [(top: CGFloat, bottom: CGFloat)],
                                       maxPages: Int) -> [(top: CGFloat, bottom: CGFloat)] {
        guard totalHeight > 0, pageHeight > 0, maxPages > 0 else { return [] }
        // The free gaps between boxes (no box covers them), wider than `minimumGap`.
        let minimumGap: CGFloat = 2
        var gaps: [(start: CGFloat, end: CGFloat)] = []
        var reach: CGFloat = 0
        for box in boxes.filter({ $0.bottom > $0.top }).sorted(by: { $0.top < $1.top }) {
            if box.top - reach >= minimumGap { gaps.append((reach, box.top)) }
            reach = max(reach, box.bottom)
        }
        if totalHeight - reach >= minimumGap { gaps.append((reach, totalHeight)) }

        var slices: [(top: CGFloat, bottom: CGFloat)] = []
        var top: CGFloat = 0
        while top < totalHeight - 0.5, slices.count < maxPages {
            let limit = top + pageHeight
            guard limit < totalHeight - 0.5 else {
                slices.append((top, totalHeight))
                break
            }
            let lowest = top + pageHeight / 2
            // The lowest gap reaching into [lowest, limit]: its middle, kept inside that range.
            var cut: CGFloat?
            for gap in gaps where gap.end > lowest && gap.start < limit {
                let candidate = min(max((gap.start + gap.end) / 2, max(gap.start, lowest)), min(gap.end, limit))
                if candidate > (cut ?? -.infinity) { cut = candidate }
            }
            if cut == nil {
                // No gap: up to the top of whatever the limit crosses (lines that touch share that edge).
                var edge = limit
                var moved = true
                while moved {
                    moved = false
                    let crossing = boxes.filter { $0.top < edge - 0.5 && $0.bottom > edge + 0.5 }
                    if let highest = crossing.map(\.top).min(), highest < edge {
                        edge = highest
                        moved = true
                    }
                }
                cut = edge < lowest ? limit : edge
            }
            slices.append((top, cut!))
            top = cut!
        }
        return slices
    }

    /// Single-page PDFs joined into one document (PDFKit keeps the pages' text and links). A page shorter than
    /// `pageHeight` gets blank paper below it, so every page has the paper's shape.
    static func merge(_ pages: [Data], title: String, pageHeight: CGFloat) -> Data? {
        let output = PDFDocument()
        for data in pages {
            guard let document = PDFDocument(data: data) else { return nil }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                let box = page.bounds(for: .mediaBox)
                if box.height < pageHeight - 0.5 {
                    // PDF space grows upwards: extend the box below the content.
                    page.setBounds(CGRect(x: box.minX, y: box.maxY - pageHeight, width: box.width, height: pageHeight),
                                   for: .mediaBox)
                    page.setBounds(page.bounds(for: .mediaBox), for: .cropBox)
                }
                output.insert(page, at: output.pageCount)
            }
        }
        guard output.pageCount > 0 else { return nil }
        output.documentAttributes = [PDFDocumentAttribute.titleAttribute: title, PDFDocumentAttribute.creatorAttribute: "Aere"]
        return output.dataRepresentation()
    }
}

// MARK: - Tab

extension WebKitTab {
    /// Why this tab can't be printed or saved right now, or nil if it can.
    var pageOutputProblem: PageOutputError? {
        guard webView != nil, !isClosed, let url = state.url else { return .noPage }
        if state.isCrashed { return .crashed }
        guard let scheme = url.scheme?.lowercased(), PageOutput.supportedSchemes.contains(scheme) else {
            return url.absoluteString == "about:blank" ? .noPage : .unsupportedPage
        }
        return nil
    }

    /// A finished PDF export: the file's data, and whether a page taller than `PageOutput.maxPDFPages` sheets was
    /// cut off there.
    struct PDFExport {
        var data: Data
        var pageCount: Int
        var isCapped: Bool
    }

    /// The whole page as a PDF: WebKit renders the full page (not just the viewport); a page taller than one sheet
    /// of the default paper is rendered again slice by slice (`WKPDFConfiguration.rect`) and the slices joined, so
    /// the result has paper-shaped pages with real text. The document is marked first and checked after every
    /// slice, so a page that navigates away meanwhile is refused instead of mixed into the file (#122).
    func makePDF() async throws -> PDFExport {
        if let problem = pageOutputProblem { throw problem }
        guard let webView else { throw PageOutputError.noPage }
        // No mark if Aere's script world can't run here: then the page is cut at fixed heights, unchecked.
        let token = await beginCaptureMark(Self.exportMark)
        let whole = try await Self.createPDF(webView, rect: nil)
        // All of WebKit's pages, not just the first: a page over 14 400 pt comes back as several (#121).
        guard let size = PageOutput.renderedPageSize(of: whole), size.width > 0, size.height > 0 else {
            throw PageOutputError.failed("WebKit made an empty PDF.")
        }
        let sliceHeight = PageOutput.pageHeight(forWidth: size.width)
        guard size.height > sliceHeight * 1.02 else { return PDFExport(data: whole, pageCount: 1, isCapped: false) }
        // Cut between lines (#119): the page's line boxes, scaled from CSS pixels to the PDF's units.
        guard let boxes = await lineBoxes(in: webView, pdfHeight: size.height, token: token) else {
            throw stoppedError()
        }
        let cuts = PageOutput.pageSlices(totalHeight: size.height, pageHeight: sliceHeight, boxes: boxes,
                                         maxPages: PageOutput.maxPDFPages)
        var slices: [Data] = []
        for slice in cuts {
            if isClosed || state.isCrashed { throw stoppedError() }
            // Whole units, rounded down the page: WebKit renders a fractional rect edge so that a sliver of the
            // line above a cut leaks onto the next page where lines touch (wrapped text, zoomed pages; #124).
            let top = slice.top.rounded(.up), bottom = min(size.height, slice.bottom.rounded(.up))
            let rect = CGRect(x: 0, y: top, width: size.width, height: bottom - top)
            slices.append(try await Self.createPDF(webView, rect: rect))
            // The slice is of the page that was marked only if the mark is still there after it (#122).
            guard await captureMarkHolds(token, mark: Self.exportMark) else { throw stoppedError() }
        }
        guard let merged = PageOutput.merge(slices, title: state.displayTitle, pageHeight: sliceHeight) else {
            throw PageOutputError.failed("The PDF pages couldn't be joined.")
        }
        let isCapped = (cuts.last?.bottom ?? size.height) < size.height - 0.5
        return PDFExport(data: merged, pageCount: cuts.count, isCapped: isCapped)
    }

    /// Why an export stopped midway: the tab closed, crashed, or its page changed.
    private func stoppedError() -> PageOutputError {
        if isClosed { return .noPage }
        if state.isCrashed { return .crashed }
        return .pageChanged
    }

    /// The export's document mark (`beginCaptureMark`), also read by the line-box script.
    private static let exportMark = "__aereExportMark"

    /// Every line of text (and every picture under 400 px tall) as (top, bottom) in the PDF's units, read in
    /// Aere's script world (the page can't see or change it). Empty if the script fails: the page is then cut
    /// at fixed heights. Nil if the document isn't the one marked with `token` any more (#122).
    private func lineBoxes(in webView: WKWebView, pdfHeight: CGFloat, token: String?) async -> [(top: CGFloat, bottom: CGFloat)]? {
        let script = """
        if (token !== null && window.__aereExportMark !== token) return [-1];
        const out = [];
        const root = document.body || document.documentElement;
        const sy = window.scrollY;
        if (root) {
          const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          const range = document.createRange();
          let node, count = 0;
          while ((node = walker.nextNode()) && count < 40000) {
            if (!node.nodeValue || !node.nodeValue.trim()) continue;
            range.selectNodeContents(node);
            for (const r of range.getClientRects()) {
              if (r.width > 0 && r.height > 0) { out.push(r.top + sy, r.bottom + sy); count++; }
            }
          }
          for (const el of document.querySelectorAll('img, svg, video, canvas, iframe, input, button, textarea, select')) {
            const r = el.getBoundingClientRect();
            if (r.width > 0 && r.height > 0 && r.height < 400) out.push(r.top + sy, r.bottom + sy);
          }
        }
        const height = Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0);
        return [height].concat(out);
        """
        let values: [Double] = await withCheckedContinuation { continuation in
            webView.callAsyncJavaScript(script, arguments: ["token": token ?? NSNull()], in: nil, in: AerePageScript.world) { result in
                let numbers = ((try? result.get()) as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
                continuation.resume(returning: numbers)
            }
        }
        if values.first == -1 { return nil }
        guard let cssHeight = values.first, cssHeight > 0, values.count >= 3 else { return [] }
        let scale = pdfHeight / CGFloat(cssHeight)
        return stride(from: 1, to: values.count - 1, by: 2).map {
            (top: CGFloat(values[$0]) * scale, bottom: CGFloat(values[$0 + 1]) * scale)
        }
    }

    /// WebKit's PDF of `rect` (nil: the whole page). Empty data fails with `emptyMessage`.
    static func createPDF(_ webView: WKWebView, rect: CGRect?, emptyMessage: String = "WebKit made an empty PDF.") async throws -> Data {
        let configuration = WKPDFConfiguration()
        if let rect { configuration.rect = rect }
        return try await webKitData(emptyMessage: emptyMessage) {
            webView.createPDF(configuration: configuration, completionHandler: $0)
        }
    }

    /// The page as WebKit web archive data (main resource + subresources).
    func makeWebArchive() async throws -> Data {
        if let problem = pageOutputProblem { throw problem }
        guard let webView else { throw PageOutputError.noPage }
        return try await Self.webKitData(emptyMessage: "WebKit made an empty archive.") {
            webView.createWebArchiveData(completionHandler: $0)
        }
    }

    /// The data a WebKit call hands its completion handler; empty data or an error is `PageOutputError.failed`.
    private static func webKitData(emptyMessage: String,
                                   _ start: (@escaping @MainActor @Sendable (Result<Data, any Error>) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            start { result in
                switch result {
                case .success(let data) where !data.isEmpty: continuation.resume(returning: data)
                case .success: continuation.resume(throwing: PageOutputError.failed(emptyMessage))
                case .failure(let error): continuation.resume(throwing: PageOutputError.failed(error.localizedDescription))
                }
            }
        }
    }

    /// WebKit's print operation for this page: fitted to the paper's width, paginated top to bottom.
    func makePrintOperation() throws -> NSPrintOperation {
        if let problem = pageOutputProblem { throw problem }
        guard let webView else { throw PageOutputError.noPage }
        let operation = webView.printOperation(with: Self.pagePrintInfo(margin: showsPDF ? 0 : nil))
        operation.jobTitle = state.displayTitle
        return operation
    }

    /// `margin`: on every side. A PDF gets none: it has its own, and WebKit prints it as large as it is, cut off at the
    /// margins given here. Nil: the Mac's usual ones.
    static func pagePrintInfo(margin: CGFloat? = nil) -> NSPrintInfo {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        if let margin {
            info.leftMargin = margin
            info.rightMargin = margin
            info.topMargin = margin
            info.bottomMargin = margin
        }
        return info
    }
}

// MARK: - Engine: save panels and print jobs

extension WebKitTabEngine {
    /// Asks where to save. Under tests `savePanelResponder` answers (none = cancelled); in the app an
    /// NSSavePanel shows as a sheet on `window` (or on its own when there's no window).
    func presentSavePanel(_ request: SavePanelRequest, for window: NSWindow?,
                          completion: @escaping @MainActor (URL?) -> Void) {
        savePanelRequests.append(request)
        if let savePanelDeferredResponder {
            savePanelDeferredResponder(request, completion)
            return
        }
        if let savePanelResponder {
            completion(savePanelResponder(request))
            return
        }
        guard !isTesting else {
            completion(nil)
            return
        }
        let panel = NSSavePanel()
        panel.title = request.title
        panel.nameFieldStringValue = request.suggestedFilename
        if !request.allowedContentTypes.isEmpty { panel.allowedContentTypes = request.allowedContentTypes }
        if let directory = request.directory { panel.directoryURL = directory }
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated { completion(response == .OK ? panel.url : nil) }
        }
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    /// Runs a print job for `tab` on `window`. In the app WebKit's operation runs with the print panel as a sheet;
    /// under tests `printResponder` gives a file and the job is saved there as a PDF with no panels (no
    /// responder = only recorded). `completion` gets whether the job ran.
    func runPrint(_ operation: NSPrintOperation, request: PrintJobRequest, on window: NSWindow,
                  completion: @escaping @MainActor (Bool) -> Void) {
        printRequests.append(request)
        if isTesting {
            guard let destination = printResponder?(request) else {
                completion(false)
                return
            }
            let info = operation.printInfo
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = destination
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
        } else {
            operation.showsPrintPanel = true
            operation.showsProgressPanel = true
        }
        PrintRunner.run(operation, for: window, completion: completion)
    }
}

/// Keeps itself alive until AppKit reports that a print operation run as a window-modal finished.
private final class PrintRunner: NSObject {
    private static var running: Set<PrintRunner> = []
    private let completion: @MainActor (Bool) -> Void

    private init(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
    }

    static func run(_ operation: NSPrintOperation, for window: NSWindow, completion: @escaping @MainActor (Bool) -> Void) {
        let runner = PrintRunner(completion: completion)
        running.insert(runner)
        // Never `run()`: it blocks the main thread while WebKit renders the pages in the web process, and the job
        // never finishes (#118). The window-modal form keeps the main thread running.
        operation.runModal(for: window, delegate: runner, didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
                           contextInfo: nil)
    }

    @objc private func printOperationDidRun(_ operation: NSPrintOperation, success: Bool,
                                            contextInfo: UnsafeMutableRawPointer?) {
        Self.running.remove(self)
        completion(success)
    }
}
