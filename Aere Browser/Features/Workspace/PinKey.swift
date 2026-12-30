//
//  PinKey.swift
//  Aere Browser
//
//  (Basics 2) ⌘D, where other browsers keep a page as a bookmark: the tab in front is pinned, and pressed again it goes back to
//  Today. A page in a Fold becomes a tab first. Pressed on a pinned tab by mistake, nothing is lost: the next press puts it back in
//  its folder, at its place, with the page it had been pinned at. docs/features/browser-basics.md
//

import AppKit
import Foundation

/// Where a tab was before ⌘D unpinned it.
struct UnpinnedPlace {
    let id: UUID, spaceID: UUID?, folder: UUID?, index: Int?, home: URL?, title: String
    /// What the tab showed: a tab that went on to another page is pinned there, at the end, like any other.
    let shown: URL?
}

extension Workspace {
    func placeInPinned(of item: SidebarItem) -> UnpinnedPlace {
        let row = children(section: .pinned, parentID: item.parentID, spaceID: item.spaceID, profileID: item.profileID)
        return UnpinnedPlace(id: item.id, spaceID: item.spaceID, folder: item.parentID, index: row.firstIndex { $0 === item },
                             home: item.url, title: item.title, shown: item.tab?.state.url)
    }

    /// False: that place is gone, or the tab has gone on since.
    func pinAgain(_ place: UnpinnedPlace, in space: Space) -> Bool {
        guard let item = items[place.id], item.section == .today, item.spaceID == space.id, place.spaceID == space.id,
              item.tab?.state.url == place.shown else { return false }
        if let folder = place.folder {
            guard let folder = items[folder], folder.kind == .folder, folder.section == .pinned, folder.spaceID == space.id else { return false }
        }
        // (The sidebar is told once its home page is right again: the row has the way back there.)
        move(place.id, to: .pinned, parentID: place.folder, index: place.index, in: space, notifying: false)
        let isBack = item.section == .pinned
        if isBack, item.kind == .tab { (item.url, item.title) = (place.home, place.title) }
        save([item])
        notify()
        return isBack
    }
}

extension BrowserWindowController {
    /// A Favorite stays one: it is kept already, and it is in every Space.
    func togglePin() {
        guard !isShowingAgentChat, !isShowingLearn, !isShowingRemoteProject else { return AereSound.beep() }
        if peek != nil {
            let before = selectedItemID
            expandPeek()
            guard selectedItemID != before else { return AereSound.beep() }
        } else if rootView.overlay != nil {
            return AereSound.beep()
        }
        guard let id = selectedItemID, let item = workspace.items[id], item.section != .favorite else { return AereSound.beep() }
        if item.section == .today {
            if let place = unpinnedPlace, place.id == id, workspace.pinAgain(place, in: currentSpace) {} else { pinFromMenu(id) }
            unpinnedPlace = nil
        } else {
            unpinnedPlace = workspace.placeInPinned(of: item)
            workspace.unpin(id, to: currentSpace)
            openAgentTabsFolder(ifHolding: id)
        }
        // Nobody sees the row move.
        if isSidebarCollapsed {
            CopiedToastView.show(item.section == .today ? "Unpinned" : "Pinned", detail: item.displayTitle, in: rootView, anchor: rootView.seenPage)
        }
    }
}
