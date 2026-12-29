//
//  PageHandoff.swift
//  Aere Browser (iPhone)
//
//  (2026-12-26) Handoff, both ways: the page on screen is offered by the person's Mac, and one from there opens here. The kind of activity is Aere's own
//  (`HandoffPolicy` on the Mac has the same name for it): a device without Aere opens the address in its browser. Nothing of private tabs, and no page
//  that is only in the person's own network (`PhoneHandoff`).
//

import AereBrowserKit
import Foundation
import UIKit

final class PageHandoff {
    static let type = "com.sanskarthapa.aere-browser.page"

    struct Page: Equatable {
        let url: URL
        let title: String
    }

    private var activity: NSUserActivity?

    func offer(_ page: Page?) {
        guard let page else {
            activity?.invalidate()
            return activity = nil
        }
        // (Always a new one: iOS is slow to take another address for the same.)
        let new = NSUserActivity(activityType: Self.type)
        new.isEligibleForHandoff = true
        new.isEligibleForSearch = false
        new.isEligibleForPublicIndexing = false
        new.title = page.title
        new.webpageURL = page.url
        new.becomeCurrent()
        activity?.invalidate()
        activity = new
    }
}

extension BrowserModel {
    /// What the other devices offer.
    var offered: PageHandoff.Page? {
        guard !isDemo, !sidebar.isPrivate, let page, page.problem == nil, let url = PhoneHandoff.address(page.url) else { return nil }
        return .init(url: url, title: PhoneHandoff.title(sidebar[page.id].map { name(of: $0) } ?? ""))
    }

    /// A page from another device.
    func continues(_ activity: NSUserActivity) { if let url = activity.webpageURL { arrives(url) } }

    /// A link from another app (Aere is the iPhone's browser then) or a page from another device: exactly that address, at once. In a tab of its own, where a
    /// Flight Path says, and never among private ones.
    func arrives(_ url: URL) {
        guard PhonePageRules.isFromOutside(url) else { return }
        cameForLink = true
        if let firstRun, !firstRun.stepAside(for: url) { return }
        clearFront { [self] in
            if sidebar.isPrivate { go(to: sidebar.keptSpace.id) }
            browser.change { _ = $0.open(url, in: $0.path(for: url)?.id) }
            showSelected()
            screen = .page
        }
    }
}
