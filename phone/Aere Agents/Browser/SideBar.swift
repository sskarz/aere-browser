//
//  SideBar.swift
//  Aere Agents
//
//  (iPhone browser) The page's buttons where iOS puts them beside it: under the clock of an iPhone Duo. Everywhere else they are in `PageBar`.
//

import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI

extension View {
    @ViewBuilder func browserSideBar() -> some View {
        if #available(iOS 27.1, *) { modifier(SideBar()) } else { self }
    }
}

@available(iOS 27.1, *)
private struct SideBar: ViewModifier {
    @Environment(BrowserModel.self) private var model
    @Environment(AppModel.self) private var agents
    @Environment(\.barEdge) private var edge

    func body(content: Content) -> some View {
        content.toolbar {
            if edge != nil {
                if model.screen == .search {
                    ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { model.leaveSearch() }.tint(.ink) }
                } else if model.isOnTabs {
                    ToolbarItem(placement: .topBarTrailing) { Button("Settings", systemImage: "gearshape") { model.sheet = .settings }.tint(.ink) }
                    ToolbarItem(placement: .bottomBar) { Button("New Tab", systemImage: "plus") { model.newTab() }.tint(.ink) }.visibilityPriority(.high)
                } else {
                    // Where iOS has its own Back, and never in the menu.
                    ToolbarItem(placement: .cancellationAction) { Button("Back", systemImage: "chevron.left") { model.back() }.tint(.ink).disabled(!model.canGoBack) }
                    ToolbarItem(placement: .bottomBar) {
                        Button("Hand This Page to an Agent", systemImage: "cursorarrow") { model.sheet = .hand }.tint(.ink).badge(agents.shown.needs.count)
                    }
                    .visibilityPriority(.high)
                    ToolbarItem(placement: .bottomBar) { Button(model.tabsName, systemImage: "sidebar.left") { model.pressTabs() }.tint(.ink) }.visibilityPriority(.high)
                    if let page = model.page { ToolbarOverflowMenu { PageActions(page: page) } }
                }
            }
        }
    }
}
