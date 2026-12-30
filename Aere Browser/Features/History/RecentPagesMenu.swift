//
//  RecentPagesMenu.swift
//  Aere Browser
//
//  (Basics 2) History ▸ Recently Visited: the last pages of the profile in front, the newest first. Nothing in a private window.
//  SwiftUI builds the items when the menu opens. What is in the menu bar until then is kept right too (lesson 141): a page that
//  was just cleared isn't read there by VoiceOver or found by the Help menu's search. docs/features/browser-basics.md
//

import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class RecentPagesMenu {
    static let shared = RecentPagesMenu()
    static let limit = 12

    struct Page: Equatable {
        let url: URL
        var title: String

        /// A website names its page: never like one of Aere's own items, which are found by their titles (`ShortcutMenuModel`,
        /// `PageMenuModel`). The mark at the end can't be seen.
        var menuTitle: String {
            let name = PageText.singleLine(title, limit: 60)
            return (name.isEmpty ? URLDisplay.host(of: url) : name) + RecentPagesMenu.mark
        }
    }
    static let mark = "\u{200B}"

    private(set) var pages: [Page] = [] { didSet { if pages != oldValue { syncMenuBar() } } }
    @ObservationIgnored private weak var workspace: Workspace?
    @ObservationIgnored private var profileID: UUID?
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var isOld = false

    /// The window in front, or its profile, may be another one now.
    func follow(_ browser: BrowserWindowController?) {
        let new = browser.flatMap { $0.workspace.isIncognito ? nil : $0 }
        guard new?.workspace !== workspace || new?.currentSpace.profileID != profileID else { return }
        (workspace, profileID) = (new?.workspace, new?.currentSpace.profileID)
        pages = []
        read()
    }

    func visited(_ url: URL, title: String, profileID: UUID, in workspace: Workspace) {
        guard shows(profileID, in: workspace) else { return }
        isOld = isReading
        let known = pages.first { $0.url == url }?.title ?? ""
        pages = Array(([Page(url: url, title: title.isEmpty ? known : title)] + pages.filter { $0.url != url }).prefix(Self.limit))
    }

    func named(_ url: URL, title: String, profileID: UUID, in workspace: Workspace) {
        guard shows(profileID, in: workspace), !title.isEmpty, let index = pages.firstIndex(where: { $0.url == url }) else { return }
        isOld = isReading
        pages[index].title = title
    }

    /// Pages were deleted, brought back or imported.
    func historyChanged(profileID: UUID, in workspace: Workspace) {
        if shows(profileID, in: workspace) { read() }
    }

    private func shows(_ profileID: UUID, in workspace: Workspace) -> Bool { workspace === self.workspace && profileID == self.profileID }

    private func read() {
        guard let workspace, let profileID else { return }
        // (What changed while the store was asked isn't in its answer.)
        guard !isReading else {
            isOld = true
            return
        }
        isReading = true
        isOld = false
        Task {
            let hits = await workspace.historyEntries(profileID: profileID, limit: Self.limit)
            isReading = false
            guard shows(profileID, in: workspace), !isOld else { return read() }
            pages = hits.map { Page(url: $0.url, title: $0.title) }
            // Their icons are read from the disk now, not when the menu opens.
            for page in pages { _ = icon(of: page) }
        }
    }

    private var iconRevision = 0

    func iconsArrived() {
        guard !pages.isEmpty else { return }
        iconRevision += 1
        syncMenuBar()
    }

    func icon(of page: Page) -> NSImage? {
        _ = iconRevision
        guard let workspace, let profile = profileID.flatMap(workspace.profile(_:))?.tabProfile,
              let icon = workspace.engine.favicon(for: page.url, profile: profile)?.copy() as? NSImage else { return nil }
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    /// By its place: an item that SwiftUI hasn't built anew yet opens the page it names.
    func open(_ index: Int) {
        guard pages.indices.contains(index), let browser = AereAppController.shared.currentBrowser, browser.workspace === workspace else { return }
        browser.dismissOverlay()
        _ = browser.openTab(url: pages[index].url)
    }

    /// The items the menu bar has now, in their order. (SwiftUI's next build gives the same titles.)
    private func syncMenuBar() {
        let items = NSApp?.mainMenu?.items.lazy.compactMap(\.submenu).first { $0.title == "History" }?.items.filter { $0.title.hasSuffix(Self.mark) } ?? []
        for (index, item) in items.enumerated() {
            let page = pages.indices.contains(index) ? pages[index] : nil
            item.title = page?.menuTitle ?? Self.mark
            item.image = page.flatMap { icon(of: $0) ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil) }
        }
    }
}
