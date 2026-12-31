//
//  SettingsSections.swift
//  Aere Browser
//
//  (Settings redesign) The sections of the Settings window, in the sidebar's order, and the pages that open from one of them.
//

import AppKit

extension AereSettingsTabsView {
    /// The sidebar, top to bottom. Sync is only there in a copy of Aere that can sync.
    static var pages: [Page] { SyncCenter.shared == nil ? everyMacPages : pagesWithSync }

    private static let pagesWithSync: [Page] = {
        var pages = everyMacPages
        let sync = Page(id: "sync", title: "Sync", group: .browser, icon: .sync) { SyncSettingsView(frame: .zero) }
        pages.insert(sync, at: pages.firstIndex { $0.id == "appearance" } ?? pages.endIndex)
        return pages
    }()

    private static let everyMacPages: [Page] = [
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
        Page(id: "plugins", title: "Plugins & Skills", group: .smartHelp, icon: .puzzle) { AgentPluginsPage(frame: .zero) },
        Page(id: "machines", title: "Your Machines", group: .smartHelp, icon: .machines) { RemoteSettingsView(frame: .zero) },
    ]

    /// Pages that open from a section.
    static let subpages: [Page] = [
        // (Managing things) What each website may do, and the data it keeps.
        Page(id: "websiteList", title: "All Websites", group: .web, icon: .globe, parent: "websites") { WebsitesSettingsView(frame: .zero) },
        // (Plugins & Skills) What an agent's marketplace has, and one plugin.
        Page(id: "pluginMarket", title: "Marketplace", group: .smartHelp, icon: .puzzle, parent: "plugins", isSearched: false) { AgentPluginMarketPage(frame: .zero) },
        Page(id: "plugin", title: "Plugin", group: .smartHelp, icon: .puzzle, parent: "plugins", isSearched: false) { AgentPluginPage(frame: .zero) },
        // (Usage) Plan usage and cumulative token totals across all agents (local + remote Macs).
        Page(id: "usage", title: "Usage", group: .smartHelp, icon: .chart, parent: "agents") { AgentUsageSettingsPageView(frame: .zero) },
    ]

    private static func pane(_ group: AereSettingsPaneView.Group, _ section: SettingsSectionGroup, _ icon: SettingsIcon?) -> Page {
        Page(id: group.rawValue, title: group.title, group: section, icon: icon) { AereSettingsPaneView(group: group) }
    }
}
