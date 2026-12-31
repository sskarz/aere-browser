//
//  Workspace+Sync.swift
//  Aere Browser
//
//  (Sync) The sidebar as sync sees it, and a plan for the sidebar carried out. Only what is the person's own and the same on
//  every Mac: profiles, Spaces, pinned tabs, folders and Favorites. Never the Agent profile, an agent's tabs, Today (the other
//  devices only get a list of it, `syncOpenTabs`),
//  Sketchbooks or Live Folders with their rows, and never which website data a profile uses. A note's text syncs (`SyncMacShelf`),
//  its place in the sidebar doesn't.
//

import AppKit
import Foundation

/// A pinned tab, a folder or a Favorite as another Mac has it.
struct SyncedItem {
    var id: UUID
    var kind: SidebarItemKind
    var section: SidebarSection
    var profileID: UUID?
    var spaceID: UUID?
    var parentID: UUID?
    var url: URL?
    var title: String
}

extension Workspace {
    /// Everything of the sidebar that syncs, a list's things in its order.
    func syncEntities() -> [SyncEntity] {
        let titles = TabTitleCenter.center(for: self)
        var result: [SyncEntity] = visibleProfiles.map { profile in
            SyncEntity(kind: .profile, id: profile.id.uuidString, fields: ["name": profile.name], list: SyncKind.profile.rawValue)
        }
        /// Children by where they are, so a big sidebar is walked once.
        var held: [String: [SidebarItem]] = [:]
        for item in items.values where item.section != .today {
            held["\(item.section == .favorite ? item.profileID : item.spaceID ?? item.profileID)|\(item.parentID?.uuidString ?? "")", default: []].append(item)
        }
        func children(_ holder: UUID, _ parentID: UUID?) -> [SidebarItem] {
            (held["\(holder)|\(parentID?.uuidString ?? "")"] ?? []).sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
        }
        func add(_ item: SidebarItem, list: String) -> Bool {
            var fields: [String: String?] = [
                "section": item.section.rawValue, "type": item.kind.rawValue, "title": SharedSpaceText.line(item.title),
                "space": item.section == .favorite ? nil : item.spaceID?.uuidString,
                "profile": item.section == .favorite ? item.profileID.uuidString : nil, "parent": item.parentID?.uuidString,
            ]
            if item.kind == .tab {
                guard item.dataProfileID == nil, let url = item.url.flatMap({ SharedSpaceText.address($0.absoluteString) }) else { return false }
                fields["url"] = url.absoluteString
                if titles.shouldSyncName(of: item.id, profile: item.profileID) { fields["name"] = titles.name(of: item.id) }
            }
            result.append(SyncEntity(kind: .item, id: item.id.uuidString, fields: fields, list: list))
            return true
        }
        for space in visibleSpaces {
            var fields: [String: String?] = ["name": space.name, "profile": space.profileID.uuidString, "theme": space.theme.rawValue,
                                             "color": space.color?.encoded]
            if spaceIconsAreRead { fields["icon"] = space.icon }
            let isUntouched = space.name == "Home" && space.theme == .paper && space.color == nil && space.icon == nil
            result.append(SyncEntity(kind: .space, id: space.id.uuidString, fields: fields, list: SyncKind.space.rawValue,
                                     isShipped: isUntouched && !items.values.contains { $0.spaceID == space.id && ($0.kind != .tab || $0.url != nil) }))
            func walk(_ parentID: UUID?) {
                for item in children(space.id, parentID) {
                    switch item.kind {
                    case .tab: _ = add(item, list: "pinned|\(space.id)|\(parentID?.uuidString ?? "")")
                    case .folder where !liveFolders.isLiveFolder(item.id):
                        if add(item, list: "pinned|\(space.id)|\(parentID?.uuidString ?? "")") { walk(item.id) }
                    case .folder, .note, .easel: break
                    }
                }
            }
            walk(nil)
        }
        for profile in visibleProfiles {
            for item in children(profile.id, nil) where item.kind == .tab && item.section == .favorite { _ = add(item, list: "favorite|\(profile.id)") }
        }
        return result
    }

    /// What the person has open in Today, the one used last first, for their other devices (`SyncOpenTabs`). `agentTabs`: not theirs.
    func syncOpenTabs(besides agentTabs: Set<UUID>) -> [SyncTab] {
        let spaces = Set(visibleSpaces.map(\.id)), titles = TabTitleCenter.center(for: self)
        let open = items.values.filter { item in
            item.section == .today && item.kind == .tab && item.dataProfileID == nil && item.spaceID.map(spaces.contains) == true && !agentTabs.contains(item.id)
        }
        return open.sorted { ($0.lastActiveAt, $0.id.uuidString) > ($1.lastActiveAt, $1.id.uuidString) }.compactMap { item in
            guard let url = item.url, let space = item.spaceID else { return nil }
            return SyncTab(address: url.absoluteString, title: titles.name(of: item.id) ?? item.title, space: space.uuidString)
        }
    }

    /// What a Space has that no other Mac has in it, so whoever deletes the Space elsewhere doesn't see it. (A note is there too,
    /// but in which Space it is only this Mac knows.) `besides`: notes that were deleted there with it.
    func syncOnlyHere(in spaceID: UUID, besides goneNotes: Set<String> = []) -> (notes: Int, sketchbooks: Int, liveFolders: Int) {
        let held = items.values.filter { $0.spaceID == spaceID && !($0.kind == .note && goneNotes.contains($0.id.uuidString)) }
        return (held.count { $0.kind == .note }, held.count { $0.kind == .easel }, held.count { $0.kind == .folder && liveFolders.isLiveFolder($0.id) })
    }

    /// Carries out what a plan says about the sidebar, as one change for the windows.
    func applySync(_ plan: SyncPlan) {
        func ids(_ list: String) -> [UUID] { (plan.lists[list] ?? []).compactMap(UUID.init(uuidString:)) }
        performBatch {
            for _ in 0..<2 {
                // Twice: two Spaces may have swapped names, and a name is free only once the other one has let go of it.
                for put in plan.puts {
                    guard let id = UUID(uuidString: put.id) else { continue }
                    switch put.kind {
                    case .profile: syncPutProfile(id, name: put["name"])
                    case .space:
                        guard let profileID = put["profile"].flatMap(UUID.init(uuidString:)) else { continue }
                        syncPutSpace(id, name: put["name"], profileID: profileID, theme: put["theme"].flatMap(SpaceTheme.init(rawValue:)) ?? .paper,
                                     color: SpaceColor.decode(put["color"]))
                    default: break
                    }
                }
            }
            for put in plan.puts where put.kind == .space && put.fields["icon"] != nil {
                if let id = UUID(uuidString: put.id) { updateSpaceIcon(id, icon: put["icon"]) }
            }
            let items = plan.puts.filter { $0.kind == .item }.compactMap(SyncedItem.init)
            syncPutItems(items)
            let titles = TabTitleCenter.center(for: self)
            for put in plan.puts where put.kind == .item && put.fields["name"] != nil {
                guard let id = UUID(uuidString: put.id), self.items[id]?.kind == .tab else { continue }
                let name = put["name"].map { SharedSpaceText.line($0) }.flatMap { $0.isEmpty ? nil : $0 }
                if titles.name(of: id) != name { titles.setName(name, of: id) }
            }
            if plan.lists[SyncKind.profile.rawValue] != nil { syncArrangeProfiles(ids(SyncKind.profile.rawValue)) }
            if plan.lists[SyncKind.space.rawValue] != nil { syncArrangeSpaces(ids(SyncKind.space.rawValue)) }
            for list in plan.lists.keys {
                let parts = list.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2, let holder = UUID(uuidString: parts[1]) else { continue }
                if parts[0] == "favorite" {
                    syncArrange(ids(list), section: .favorite, parentID: nil, spaceID: nil, profileID: holder)
                } else if parts.count == 3, let space = space(holder) {
                    syncArrange(ids(list), section: .pinned, parentID: UUID(uuidString: parts[2]), spaceID: holder, profileID: space.profileID)
                }
            }
            for removal in plan.removals {
                guard let id = UUID(uuidString: removal.id) else { continue }
                switch removal.kind {
                case .item: syncRemoveItem(id)
                case .space: syncRemoveSpace(id)
                default: break  // a profile stays: its sign-ins, history and passwords are only on this Mac
                }
            }
        }
        // Names are kept by profile, and a tab may have changed its profile. A window sees to it too, when there is one.
        let titles = TabTitleCenter.center(for: self)
        titles.sync()
        // Written at once: the names are taken as agreed from here on.
        if plan.puts.contains(where: { $0.kind == .item && $0.fields["name"] != nil }) { titles.flush() }
    }
}

extension SyncedItem {
    /// Nil for what Aere wouldn't make itself. What comes from iCloud is checked like a shared Space.
    init?(_ entity: SyncEntity) {
        guard entity.kind == .item, let id = UUID(uuidString: entity.id), let kind = entity["type"].flatMap(SidebarItemKind.init(rawValue:)),
              kind == .tab || kind == .folder, let section = entity["section"].flatMap(SidebarSection.init(rawValue:)), section != .today else { return nil }
        self.id = id
        self.kind = kind
        self.section = section
        profileID = entity["profile"].flatMap(UUID.init(uuidString:))
        spaceID = entity["space"].flatMap(UUID.init(uuidString:))
        parentID = entity["parent"].flatMap(UUID.init(uuidString:))
        url = kind == .tab ? entity["url"].flatMap(SharedSpaceText.address) : nil
        title = SharedSpaceText.line(entity["title"] ?? "")
        if kind == .folder, title.isEmpty { title = "Folder" }
    }
}
