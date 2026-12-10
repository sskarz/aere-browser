//
//  SharedSpaceBuilder.swift
//  Aere Browser
//
//  (2026-12-10) What a Space, a pinned folder or a Split View shares: titles and web addresses only (http / https,
//  credentials dropped). Favorites (they belong to the profile), Easels, Notes and Live Folder feeds are not part of it.
//

import Foundation

extension Workspace {
    /// The shareable address of a tab item: the page on screen when the tab is loaded, else its saved address.
    private func sharedAddress(of item: SidebarItem) -> URL? {
        let raw = item.tab.flatMap(Workspace.pageOnScreenURL(of:)) ?? item.url
        return raw.flatMap { SharedSpaceText.address($0.absoluteString) }
    }

    private func sharedNode(_ item: SidebarItem) -> SharedSpaceNode? {
        guard item.kind == .tab, let url = sharedAddress(of: item) else { return nil }
        let title = SharedSpaceText.line(item.displayTitle)
        return .tab(title.isEmpty ? (url.host() ?? "Untitled") : title, url)
    }

    /// The nodes of a pinned container. Folders nest at most `SharedSpaceLimits.maxFolderDepth` deep; the contents of
    /// deeper ones join their parent.
    private func sharedPinnedNodes(parentID: UUID?, in space: Space, depth: Int) -> [SharedSpaceNode] {
        var result: [SharedSpaceNode] = []
        for item in children(section: .pinned, parentID: parentID, spaceID: space.id, profileID: space.profileID) {
            switch item.kind {
            case .tab:
                if let node = sharedNode(item) { result.append(node) }
            case .folder:
                let inner = sharedPinnedNodes(parentID: item.id, in: space, depth: depth + 1)
                if depth + 1 > SharedSpaceLimits.maxFolderDepth {
                    result += inner
                } else {
                    result.append(.folder(SharedSpaceText.line(item.title).isEmpty ? "Folder" : SharedSpaceText.line(item.title), inner))
                }
            case .easel, .note:
                break
            }
        }
        return result
    }

    private func sharedTodayNodes(in space: Space) -> [SharedSpaceNode] {
        var result: [SharedSpaceNode] = []
        for item in children(section: .today, parentID: nil, spaceID: space.id, profileID: space.profileID) {
            switch item.kind {
            case .tab:
                if let node = sharedNode(item) { result.append(node) }
            case .folder:
                let inner = children(section: .today, parentID: item.id, spaceID: space.id, profileID: space.profileID)
                    .compactMap(sharedNode)
                result.append(.folder(SharedSpaceText.line(item.title).isEmpty ? "Folder" : SharedSpaceText.line(item.title), inner))
            case .easel, .note:
                break
            }
        }
        return result
    }

    func sharedSpaceDocument(for space: Space) -> SharedSpaceDocument {
        SharedSpaceDocument(kind: .space, name: space.name, icon: space.icon, theme: space.theme.rawValue,
                            color: space.color?.encoded,
                            pinned: sharedPinnedNodes(parentID: nil, in: space, depth: 0),
                            today: sharedTodayNodes(in: space))
    }

    func sharedFolderDocument(folderID: UUID) -> SharedSpaceDocument? {
        guard let folder = items[folderID], folder.kind == .folder, let space = folder.spaceID.flatMap(space(_:)) else { return nil }
        let nodes: [SharedSpaceNode]
        if folder.section == .pinned {
            nodes = sharedPinnedNodes(parentID: folderID, in: space, depth: 1)
        } else {
            nodes = children(section: .today, parentID: folderID, spaceID: space.id, profileID: space.profileID).compactMap(sharedNode)
        }
        return SharedSpaceDocument(kind: .folder, name: SharedSpaceText.line(folder.title), pinned: nodes)
    }

    func sharedSplitDocument(groupID: UUID) -> SharedSpaceDocument? {
        guard let group = splitGroup(groupID) else { return nil }
        let panes = group.itemIDs.compactMap { items[$0] }.compactMap(sharedNode)
        guard panes.count >= 2 else { return nil }
        return SharedSpaceDocument(kind: .split, name: "Split View", today: panes, splitLayout: group.layout.rawValue)
    }
}
