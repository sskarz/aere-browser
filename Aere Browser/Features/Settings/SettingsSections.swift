//
//  SettingsSections.swift
//  Aere Browser
//
//  (Settings redesign) The sections of the Settings window, in the sidebar's order, and the pages that open from one of them.
//

import AppKit

extension AereSettingsTabsView {
    /// The sidebar, top to bottom.
    static let pages: [Page] = [
        pane(.about, .about, nil),
        pane(.general, .browser, .gear),
        pane(.appearance, .browser, .window),
        pane(.tabs, .browser, .tabs),
        pane(.search, .browser, .magnifier),
        Page(id: "shortcuts", title: "Shortcuts", group: .browser, icon: .keyboard) { ShortcutsEditorView(frame: .zero) },
        pane(.privacy, .web, .lock),
        pane(.passwords, .web, .key),
        pane(.media, .web, .film),
        pane(.websites, .web, .globe),
        Page(id: "ai", title: "On-Device AI", group: .smartHelp, icon: .sparkle) { AISettingsPageView(frame: .zero) },
        Page(id: "agents", title: "AI Agents", group: .smartHelp, icon: .terminal) { AgentsSettingsPage.makeView() },
    ]

    /// Pages that open from a section.
    static let subpages: [Page] = [
        // (Managing things) What each website may do, and the data it keeps.
        Page(id: "websiteList", title: "All Websites", group: .web, icon: .globe, parent: "websites") { WebsitesSettingsView(frame: .zero) },
    ]

    private static func pane(_ group: AereSettingsPaneView.Group, _ section: SettingsSectionGroup, _ icon: SettingsIcon?) -> Page {
        Page(id: group.rawValue, title: group.title, group: section, icon: icon) { AereSettingsPaneView(group: group) }
    }
}
