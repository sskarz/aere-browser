//
//  PageParts.swift
//  Aere Browser (iPhone)
//
//  "Hide a Part": what the person presses on the page is crossed out and gone, for good on this site (`PhoneParts`). As with the text's size, what
//  is hidden in a private tab is forgotten with it.
//

import AereBrowserKit
import UIKit
import WebKit

@MainActor
final class HiddenParts {
    private static let key = "browser.hiddenParts"
    private let isDemo: Bool
    private var kept: PhoneParts
    private var hidden = PhoneParts()

    init(isDemo: Bool) {
        self.isDemo = isDemo
        kept = isDemo ? PhoneParts() : UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(PhoneParts.self, from: $0) } ?? PhoneParts()
    }

    /// In a private tab also what was hidden outside of one.
    func on(_ url: URL?, isPrivate: Bool) -> PhoneParts {
        guard isPrivate else { return kept }
        var all = kept
        for part in hidden.of(url) { all.hide(part, on: url) }
        return all
    }

    func change(isPrivate: Bool, _ how: (inout PhoneParts) -> Void) {
        if isPrivate { how(&hidden) } else {
            how(&kept)
            keep()
        }
    }

    func forget(where isOne: (String) -> Bool = { _ in true }) {
        kept.forget(where: isOne)
        hidden.forget(where: isOne)
        keep()
    }
    func forgetPrivate() { hidden = PhoneParts() }

    private func keep() { if !isDemo, let data = try? JSONEncoder().encode(kept) { UserDefaults.standard.set(data, forKey: Self.key) } }
}

extension TabPage {
    private var site: URL? { web.backForwardList.currentItem?.url }
    private var parts: PhoneParts { model?.parts.on(site, isPrivate: isPrivate) ?? PhoneParts() }

    var canHideParts: Bool { problem == nil && reader == nil && !isFile && PhonePageRules.isSite(url) }
    var hasHiddenParts: Bool { parts.hasAny(on: site) }

    func startHiding() {
        guard canHideParts, !isHiding else { return }
        web.endEditing(true)
        stopReading()
        stopAsking()
        stopMarking()
        (isHiding, justHidden) = (true, [])
        Task { _ = await run("window.aereParts?.start(color, calm)", ["color": "rgb(\(penRed))", "calm": UIAccessibility.isReduceMotionEnabled]) }
    }

    func stopHiding() {
        guard isHiding else { return }
        (isHiding, justHidden) = (false, [])
        Task { _ = await run("window.aereParts?.stop()") }
    }

    /// The page crossed it out.
    func hid(_ news: Any) {
        guard let part = PhonePart(news) else { return }
        model?.parts.change(isPrivate: isPrivate) { $0.hide(part, on: site) }
        if isHiding { justHidden.append(part) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: "Hidden")
    }

    func unhide() {
        guard let part = justHidden.popLast() else { return }
        model?.parts.change(isPrivate: isPrivate) { $0.show(part, on: site) }
        writeParts("show")
    }

    /// All of those on this page, and of the site's on every page.
    func showHiddenParts() {
        let site = site, isPrivate = isPrivate, kept = model?.parts.on(site, isPrivate: false).of(site) ?? [], all = parts.of(site)
        let path = site?.path(percentEncoded: true)
        func isHere(_ part: PhonePart) -> Bool { part.path == nil || part.path == path }
        let gone = all.filter(isHere)
        guard !gone.isEmpty else { return }
        for part in gone { set(part, isHidden: false, on: site, isPrivate: isPrivate) }
        writeParts("show")
        model?.say(gone.count == 1 ? "The hidden part is back" : "\(gone.count) hidden parts are back", button: "Undo") { [weak self] in
            guard let self else { return }
            for part in gone { set(part, isHidden: true, on: site, isPrivate: !kept.contains(part)) }
            writeParts()
            model?.dismissNote()
        }
    }

    /// (What a private tab brings back was maybe hidden outside of it.)
    private func set(_ part: PhonePart, isHidden: Bool, on site: URL?, isPrivate: Bool) {
        if isHidden { model?.parts.change(isPrivate: isPrivate) { $0.hide(part, on: site) } } else {
            model?.parts.change(isPrivate: false) { $0.show(part, on: site) }
            if isPrivate { model?.parts.change(isPrivate: true) { $0.show(part, on: site) } }
        }
    }

    /// What the site has now. The page is there already: one that comes back with Back is as it was left.
    func writeParts(_ how: String = "write") {
        let list = parts.of(site).map(\.forScript)
        Task { _ = await run("window.aereParts?.\(how)(list)", ["list": list]) }
    }

    /// For the start of the page that is on its way.
    func partsScript(for url: URL?) -> WKUserScript? {
        model?.parts.on(url, isPrivate: isPrivate).script(for: url).map { WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .corner) }
    }
}

final class PartMessages: NSObject, WKScriptMessageHandler {
    private weak var page: TabPage?
    init(page: TabPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        page?.hid(message.body)
    }
}
