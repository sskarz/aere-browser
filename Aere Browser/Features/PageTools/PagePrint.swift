//
//  PagePrint.swift
//  Aere Browser
//
//  (Sanskar 2026-12-29) A page's own Print button: `window.print()`, in the page, a frame or a PDF in a frame.
//  (Google Docs sends a PDF to save instead, as it does in Safari.) WebKit hands it only to a private delegate method and prints a single frame only through a private
//  call; a WebKit without them does nothing here, as before, and ⌘P still prints the page.
//
//  WebKit holds the page's script until it is told that the printing is over, so every way out calls `completionHandler`.
//

import AppKit
import WebKit

extension WebKitTab {
    /// `pdfFirstPageSize`: zero unless the frame shows a PDF.
    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func aereWebView(_ webView: WKWebView, printFrame frame: AnyObject?, pdfFirstPageSize: CGSize,
                     completionHandler: @escaping @MainActor () -> Void) {
        pagePrintAsks += 1
        let lastPress = (webView as? AereWebView)?.lastUserInputAt
        guard let frame, pagePrintWindow != nil, pagePrints.mayPrint(lastPress: lastPress) else {
            return completionHandler()
        }
        // Sites print a PDF as soon as its frame has loaded. WebKit reads it a moment later, and not at all while the page
        // is held: the paper would be blank. So the page goes on, and the print comes after it.
        let isPDFPage = showsPDF
        let mayBePDF = isPDFPage || PagePrints.mayBePDF(at: framedPDFAt, lastPress: lastPress)
        if pdfFirstPageSize != .zero || mayBePDF { framedPDFAt = nil }
        if pdfFirstPageSize == .zero, mayBePDF {
            completionHandler()
            let page = documentSerial
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.documentSerial == page else { return }
                // (Nobody says which frame of a page this is. A PDF loses less than printers do, and a page isn't printed to the edge.)
                self.printFrame(frame, with: Self.pagePrintInfo(margin: isPDFPage ? 0 : 18)) { [weak self] in self?.pagePrints.ended() }
            }
            return
        }
        let info = Self.pagePrintInfo(margin: pdfFirstPageSize == .zero ? nil : 0)
        if pdfFirstPageSize.width > pdfFirstPageSize.height { info.orientation = .landscape }
        printFrame(frame, with: info) { [weak self] in
            self?.pagePrints.ended()
            completionHandler()
        }
    }

    /// The window a page may open the print window on. An agent's page has nobody to answer it; one whose dialogs the person
    /// blocked can't open this one either.
    private var pagePrintWindow: NSWindow? {
        guard !isClosed, !state.isCrashed, !dialogsBlocked, !isAgentControlled || AgentSafety.shared?.isPersonBrowsing(self) == true,
              let window = webView?.shownWindow, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
              (window.windowController as? BrowserWindowController)?.isSavingPage != true else { return nil }
        return window
    }

    /// `done`: once, on every way out.
    private func printFrame(_ frame: AnyObject, with info: NSPrintInfo, done: @escaping @MainActor () -> Void) {
        guard let engine, let webView, let window = pagePrintWindow,
              let operation = Self.printOperation(for: frame, of: webView, with: info) else { return done() }
        operation.jobTitle = state.displayTitle
        let request = PrintJobRequest(tabID: id, title: state.displayTitle, url: state.url)
        if let browser = window.windowController as? BrowserWindowController {
            browser.runPrint(operation, request: request, engine: engine) { _ in done() }
        } else {
            engine.runPrint(operation, request: request, on: window) { _ in done() }
        }
    }

    private static func printOperation(for frame: AnyObject, of webView: WKWebView, with info: NSPrintInfo) -> NSPrintOperation? {
        let selector = NSSelectorFromString("_printOperationWithPrintInfo:forFrame:")
        guard webView.responds(to: selector) else { return nil }
        return webView.perform(selector, with: info, with: frame)?.takeUnretainedValue() as? NSPrintOperation
    }
}
