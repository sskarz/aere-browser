//
//  PagePrinting.swift
//  Aere Browser (iPhone)
//
//  A page on paper: from the menu, with ⌘P, and with the page's own Print button (`PhonePrintScript`).
//

import AereBrowserKit
import UIKit
import WebKit

extension TabPage {
    /// Asked for by the person.
    func printPage() { printOut(web, title: web.title ?? "", isPages: false) }

    /// The page asked. Only the one on screen may, with nothing else open, and no more often than `PagePrints` lets it.
    func heardPrint(_ news: [String: Any], in frame: WKFrameInfo) {
        guard !isPrinting, mayAsk, reader == nil, !BrowserModel.isPresenting, prints.mayPrint(lastTap: news["pressed"] as? Bool == true ? tapped : nil) else { return }
        let title = web.title ?? ""
        if frame.isMainFrame { return printOut(web, title: title, isPages: true) }
        if let file = (news["pdf"] as? String).flatMap({ Data(base64Encoded: $0) }) { return printOut(nil, file: file, title: title, isPages: true) }
        guard let html = news["html"] as? String else { return }
        // The copy of a frame, as the page's own, with no script in it.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = web.configuration.websiteDataStore
        configuration.applicationNameForUserAgent = Self.agentName
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        blocking?.attach(to: configuration.userContentController)
        let copy = WKWebView(frame: web.bounds, configuration: configuration), address = frame.request.url
        copy.customUserAgent = web.customUserAgent
        copy.loadHTMLString(html, baseURL: ["http", "https"].contains(address?.scheme?.lowercased() ?? "") ? address : url)
        printOut(copy, title: title, isPages: true)
    }

    var isPrinting: Bool { printsSince != nil }

    /// `file`: a PDF, instead of a page. `isPages`: the page asked for it itself.
    private func printOut(_ paper: WKWebView?, file: Data? = nil, title: String, isPages: Bool) {
        guard !isPrinting else { return }
        let start = Date(), commit = commits
        printsSince = start
        Task {
            for _ in 0..<80 where isPages && paper?.isLoading == true { try? await Task.sleep(for: .milliseconds(100)) }
            // Once the menu is gone: while the page still gets its room back, WebKit prints a long one as empty sheets.
            try? await Task.sleep(for: .milliseconds(600))
            guard web.window != nil, !isPages || !BrowserModel.isPresenting && commits == commit else { return printed() }
            let printer = UIPrintInteractionController.shared, info = UIPrintInfo.printInfo()
            info.jobName = title
            info.outputType = .general
            printer.printInfo = info
            // (One and the same printer each time: the one takes the other's place.)
            if let file { printer.printingItem = file } else { printer.printFormatter = paper?.viewPrintFormatter() }
            // (The copy is there until then.)
            let isShown = printer.present(animated: true) { _, _, _ in withExtendedLifetime(paper) { self.printed() } }
            guard isShown else { return printed() }
            // iOS doesn't promise to say that its sheet is gone. (It may still draw the pages for a moment then.)
            repeat { try? await Task.sleep(for: .seconds(2)) } while BrowserModel.isPresenting
            try? await Task.sleep(for: .seconds(10))
            if printsSince == start { printed() }
        }
    }

    private func printed() {
        guard printsSince != nil else { return }
        printsSince = nil
        prints.ended()
        guard closesAfterPrint else { return }
        closesAfterPrint = false
        webViewDidClose(web)
    }
}

/// WebKit keeps whoever it tells, and a page keeps WebKit: so not the page itself.
final class PrintMessages: NSObject, WKScriptMessageHandler {
    private weak var page: TabPage?
    init(page: TabPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let news = message.body as? [String: Any] else { return }
        page?.heardPrint(news, in: message.frameInfo)
    }
}
