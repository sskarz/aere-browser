//
//  DuplicateTab.swift
//  Aere Browser
//
//  (2026-12-10) Duplicate Tab: a copy of a tab, with its back / forward list, opened right after it and selected.
//
//  The copy is a new tab built from the original's WebKit interaction state (the same data hibernation and session
//  restore use), so Back goes where the original's Back goes and the copy shows the page the original shows. A
//  hibernated original hands over its saved state without waking. Where the copy goes: right after the original
//  when that is a Today tab of the Space in front (inside its Today folder, like a link opened from it); a pinned
//  tab or favorite keeps its pin and its copy is an ordinary Today tab at the top (Zen does the same: a pin is a
//  place, not a page). Easels and Notes are not duplicated. Incognito works inside the window's own workspace.
//

import Foundation

extension Workspace {
    /// The copy of tab item `id` in `space` (its profile's), or nil if `id` isn't a tab of that profile.
    @discardableResult
    func duplicateTab(_ id: UUID, in space: Space) -> SidebarItem? {
        guard let item = items[id], item.kind == .tab, item.profileID == space.profileID else { return nil }
        let handle = item.tab
        // The committed page, never a navigation still pending (#518); the saved list covers an unloaded tab.
        let url = handle.flatMap(Workspace.pageOnScreenURL(of:)) ?? handle?.state.url ?? item.url
        let state = handle?.captureInteractionState() ?? item.interactionState
        let opener = item.section == .today && item.spaceID == space.id ? item.id : nil
        let copy = openTab(url: url, in: space, after: opener, interactionState: state)
        copy.title = handle?.state.pageTitle ?? item.displayTitle
        return copy
    }
}

extension BrowserWindowController {
    /// Duplicates tab `id` and selects the copy. Returns the copy's id (nil: not a tab of this window's profile).
    @discardableResult
    func duplicateTab(id: UUID) -> UUID? {
        guard let copy = workspace.duplicateTab(id, in: currentSpace) else { return nil }
        selectTab(id: copy.id)
        return copy.id
    }

    /// The command / shortcut: duplicates the selected tab (an Easel or Note is never duplicated).
    func duplicateSelectedTab() {
        guard let id = selectedItemID, workspace.items[id]?.kind == .tab else { return }
        duplicateTab(id: id)
    }
}
