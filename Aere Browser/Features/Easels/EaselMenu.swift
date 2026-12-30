//
//  EaselMenu.swift
//  Aere Browser
//
//  (Easel canvas round, M14) Menu state while an Easel or a note is selected. Neither has a page, so the items that act on the
//  page of the selected tab (Reload, Back, Print, Save Page As, Copy URL, Translate, Mute, the Split layouts, …) are
//  disabled.
//  SwiftUI's `.commands` read `PageMenuModel`; the live `NSMenuItem`s are also set directly (a menu item is only
//  rebuilt when the menu opens, so a script, VoiceOver or a test reading the menu bar sees the right state at once).
//

import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class PageMenuModel {
    static let shared = PageMenuModel()
    /// The page of the selected tab can be acted on (false while an Easel or a note is selected).
    private(set) var pageActionsEnabled = true

    /// Titles of the menu items that act on the selected page.
    static let pageItemTitles: Set<String> = Set([
        "Reload Page", "Stop Loading", "Back", "Forward", "Save Page As…", "Export as PDF…", "Print…", "Copy URL",
        TranslationMenuModel.translateTitle, TranslationMenuModel.showOriginalTitle, "Back to Pinned URL",
        "Mute or Unmute Tab", "Split Side by Side", "Split Stacked", "Split Grid",
        "Find on Page…", "Find Next", "Find Previous", "Reload Ignoring Cache",
        "Summarise Page", "Listen to Page", "Highlight Selection", "Add to Reading List",
    ] + AppCommand.selectedPageCommands.map(\.menuTitle))

    /// The ones that keep something of the page: off in a private window too.
    static let keepingItemTitles: Set<String> = ["Add to Reading List", "Add to Dock…"]

    /// Whether the item `title` is on. nil: it isn't about the page, and this leaves it alone.
    static func isOn(_ title: String, pageActionsEnabled: Bool, isPrivate: Bool) -> Bool? {
        guard pageItemTitles.contains(title) else { return nil }
        return pageActionsEnabled && !(isPrivate && keepingItemTitles.contains(title))
    }

    func apply(pageActionsEnabled enabled: Bool) {
        if pageActionsEnabled != enabled { pageActionsEnabled = enabled }
        syncMenuBar()
    }

    /// Sets the live menu items' enabled state from the model.
    func syncMenuBar() {
        guard let mainMenu = NSApp?.mainMenu else { return }
        let isPrivate = AereAppController.shared.currentBrowser?.isIncognito == true
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu {
                    walk(submenu)
                } else if let isOn = Self.isOn(item.title, pageActionsEnabled: pageActionsEnabled, isPrivate: isPrivate) {
                    item.isEnabled = isOn
                }
            }
        }
        walk(mainMenu)
    }

    /// The enabled state the menu bar shows for `title` right now (nil when the item doesn't exist: the test host may
    /// have no main menu).
    func menuItemIsEnabled(_ title: String) -> Bool? {
        guard let mainMenu = NSApp?.mainMenu else { return nil }
        var found: Bool?
        func walk(_ menu: NSMenu) {
            for item in menu.items where found == nil {
                if let submenu = item.submenu { walk(submenu) } else if item.title == title { found = item.isEnabled }
            }
        }
        walk(mainMenu)
        return found
    }
}

extension BrowserWindowController {
    /// Tells the menu bar what this window's selection allows (only while it is the window the menu acts on).
    func updatePageMenu() {
        validatePageAI()
        guard AereAppController.shared.currentBrowser === self else { return }
        PageMenuModel.shared.apply(pageActionsEnabled: !hasNoPageSelected)
        RecentPagesMenu.shared.follow(self)
    }
}
