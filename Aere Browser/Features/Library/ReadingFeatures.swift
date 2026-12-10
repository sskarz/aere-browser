//
//  ReadingFeatures.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) The one launch call for the reading features: Listen to Page, Reading List and
//  Highlights each register their page script / page right-click items (chained after the shell's
//  `WebKitTab.pageMenuDecorator`). `AereAppController.init` calls this right after it sets the decorator; each
//  install is idempotent, so tests that call the single installs first are unaffected.
//

import Foundation

@MainActor
enum ReadingFeatures {
    static func install() {
        ListenToPageFeature.install()
        ReadingListFeature.install()
        HighlightsFeature.install()
    }
}
