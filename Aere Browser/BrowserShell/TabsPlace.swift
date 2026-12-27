//
//  TabsPlace.swift
//  Aere Browser
//
//  (Tabs on top, docs/features/tabs-on-top.md) Where this Mac keeps its tabs: in the sidebar, left or right, or in two lines
//  across the top of the window. One setting for every window, not synced: it goes with the screen, not with the person.
//

import Foundation

nonisolated enum TabsPlace: String, CaseIterable, Sendable {
    case left, right, top

    var name: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .top: "Top"
        }
    }
    /// On its own in a menu.
    var menuName: String {
        switch self {
        case .left: "Tabs on the Left"
        case .right: "Tabs on the Right"
        case .top: "Tabs on Top"
        }
    }
}

extension AereSettings {
    /// Beside `sidebarOnRightKey`, which keeps the side the sidebar goes back to.
    static let tabsOnTopKey = "aere.layout.tabsOnTop"

    var tabsPlace: TabsPlace {
        if defaults.bool(forKey: Self.tabsOnTopKey) { return .top }
        return sidebarOnRight ? .right : .left
    }

    func setTabsPlace(_ place: TabsPlace) {
        guard place != tabsPlace else { return }
        AereMoveLog.note(.side)
        defaults.set(place == .top, forKey: Self.tabsOnTopKey)
        if place != .top { defaults.set(place == .right, forKey: Self.sidebarOnRightKey) }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// The sidebar's side the tabs go back to from the top.
    var tabsSide: TabsPlace { sidebarOnRight ? .right : .left }
}
