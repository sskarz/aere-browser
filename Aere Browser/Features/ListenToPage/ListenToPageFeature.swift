//
//  ListenToPageFeature.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) Launch wiring for Listen to Page: one idempotent `install()` that registers the page
//  feature (it hears main-frame commits, so a navigation of the tab being read ends the session; it adds no script and
//  no message handler) and chains the page right-click decorator ("Listen to Page" / "Pause Listening" /
//  "Stop Listening").
//

import AppKit
import WebKit

@MainActor
enum ListenToPageFeature {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        AerePageFeatures.register(ListenPageFeature.shared)
        let previous = WebKitTab.pageMenuDecorator
        WebKitTab.pageMenuDecorator = { tab, menu in
            previous?(tab, menu)
            ListenToPage.decoratePageMenu(menu, for: tab)
        }
    }
}

/// Hears commits only: Listen reads the page through `WebKitTab.evaluateInAereWorld` (Reader's extraction and the
/// rendered-text walk), so it needs no user script of its own.
@MainActor
final class ListenPageFeature: AerePageFeature {
    static let shared = ListenPageFeature()

    func install(in controller: WKUserContentController, for tab: WebKitTab) {}
    func userScripts(for tab: WebKitTab, url: URL?) -> [WKUserScript] { [] }
    func pageDidCommit(tab: WebKitTab) { ListenToPage.shared.tabDidCommit(tab) }
}
