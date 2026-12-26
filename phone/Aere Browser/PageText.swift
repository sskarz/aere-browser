//
//  PageText.swift
//  Aere Browser (iPhone)
//
//  How large a site's text is, and a page as a PDF or on paper.
//

import AereBrowserKit
import Foundation
import UIKit
import WebKit

/// Each site has its own. Those of private tabs are only in memory.
final class TextSizes {
    static let steps = [75, 85, 100, 115, 130, 150, 175, 200]
    private static let key = "browser.textSizes"
    private let isDemo: Bool
    private var kept: [String: Int]
    private var hidden: [String: Int] = [:]

    init(isDemo: Bool) {
        self.isDemo = isDemo
        kept = isDemo ? [:] : UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Int] ?? [:]
    }

    func of(_ url: URL?, isPrivate: Bool) -> Int {
        guard let host = url?.host() else { return 100 }
        return (isPrivate ? hidden[host] : nil) ?? kept[host] ?? 100
    }

    func set(_ size: Int, for url: URL?, isPrivate: Bool) {
        guard let host = url?.host() else { return }
        if isPrivate { hidden[host] = size } else {
            kept[host] = size == 100 ? nil : size
            keep()
        }
    }

    func forget() {
        kept = [:]
        hidden = [:]
        keep()
    }
    func forget(where isOne: (String) -> Bool) {
        kept = kept.filter { !isOne($0.key) }
        keep()
    }
    func forgetPrivate() { hidden = [:] }

    private func keep() { if !isDemo { UserDefaults.standard.set(kept, forKey: Self.key) } }
}

extension TabPage {
    /// Only the text: the page stays as wide as the screen. (An inline value goes before what the site says itself.)
    static let textScript = """
        const style = document.documentElement.style;
        if (size === 100) style.removeProperty("-webkit-text-size-adjust"); else style.setProperty("-webkit-text-size-adjust", size + "%", "important");
        """

    var canShrinkText: Bool { textSize > TextSizes.steps.first! }
    var canGrowText: Bool { textSize < TextSizes.steps.last! }

    /// The next one up or down. 0: as the site has it.
    func stepText(_ way: Int) {
        let new = way == 0 ? 100 : way > 0 ? TextSizes.steps.first { $0 > textSize } : TextSizes.steps.last { $0 < textSize }
        if let new { setText(new) }
    }

    func savePDF() {
        // It is one already: the file itself, with its own name and pages.
        if kindOfFile == "application/pdf", let url = web.backForwardList.currentItem?.url { return fetch(url) }
        let name = PhonePageRules.title(web.title?.isEmpty == false ? web.title! : PhonePageRules.shownHost(url))
        // (As it was made, for paper.)
        let turnBack = turnOff()
        web.createPDF(configuration: WKPDFConfiguration()) { [weak self] result in
            turnBack()
            guard case .success(let data) = result, self?.keepFile(data, named: name) == true else { return self?.say("This page can\u{2019}t be saved") ?? () }
        }
    }

    /// Once the menu is gone: while the page still gets its room back, WebKit prints a long one as empty sheets.
    func printPage() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let web = self?.web, web.window != nil else { return }
            let printer = UIPrintInteractionController.shared, info = UIPrintInfo.printInfo()
            info.jobName = web.title ?? ""
            info.outputType = .general
            printer.printInfo = info
            printer.printFormatter = web.viewPrintFormatter()
            printer.present(animated: true)
        }
    }
}
