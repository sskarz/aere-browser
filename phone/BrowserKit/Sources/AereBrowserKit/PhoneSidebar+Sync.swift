//
//  PhoneSidebar+Sync.swift
//  AereBrowserKit
//
//  (iPhone browser) The phone's sidebar as sync sees it, and a plan carried out: the phone's side of `Workspace+Sync` on the Mac. Never what is
//  open in Today, a folder that fills itself, and never which website data a profile uses.
//

import Foundation

extension PhoneSidebar {
    /// Everything that syncs, a list's things in its order, a folder before what is in it.
    nonisolated func syncEntities() -> [SyncEntity] {
        var result = profiles.map { SyncEntity(kind: .profile, id: $0.id.uuidString, fields: ["name": $0.name], list: SyncKind.profile.rawValue) }
        for space in spaces {
            result.append(SyncEntity(kind: .space, id: space.id.uuidString,
                                     fields: ["name": space.name, "profile": space.profile.uuidString, "theme": space.theme, "color": space.color, "icon": space.icon],
                                     list: SyncKind.space.rawValue, isShipped: isUntouched(space)))
        }
        // By where they are, so that a big sidebar is walked once.
        let inside = Dictionary(grouping: items.filter { $0.section == .pinned }) { "\($0.space?.uuidString ?? "")|\($0.parent?.uuidString ?? "")" }
        func walk(_ space: UUID, _ parent: UUID?) {
            let place = "\(space.uuidString)|\(parent?.uuidString ?? "")"
            // A folder that fills itself stays on this phone, as it stays on a Mac.
            for item in inside[place] ?? [] where item.feed == nil {
                result.append(entity(item, list: "pinned|" + place))
                if item.kind == .folder { walk(space, item.id) }
            }
        }
        for space in spaces { walk(space.id, nil) }
        for profile in profiles { for item in favorites(of: profile.id) { result.append(entity(item, list: "favorite|\(profile.id.uuidString)")) } }
        return result + choices.syncEntities()
    }

    private nonisolated func entity(_ item: PhoneItem, list: String) -> SyncEntity {
        var fields: [String: String?] = ["section": item.section.rawValue, "type": item.kind.rawValue, "title": SharedSpaceText.line(item.title),
                                         "space": item.space?.uuidString, "profile": item.profile?.uuidString, "parent": item.parent?.uuidString]
        if item.kind == .tab {
            // One that couldn't be read isn't known, which is something else than "it has none": iCloud keeps the one it has.
            if let url = item.url { fields["url"] = url.absoluteString }
            fields["name"] = .some(item.name)
        }
        return SyncEntity(kind: .item, id: item.id.uuidString, fields: fields, list: list)
    }

    nonisolated mutating func apply(_ plan: SyncPlan) {
        func ids(_ list: String) -> [UUID] { (plan.lists[list] ?? []).compactMap(UUID.init(uuidString:)) }
        // Twice: two Spaces may have swapped names, and a name is free only once the other one has let go of it.
        for _ in 0..<2 {
            for put in plan.puts {
                guard let id = UUID(uuidString: put.id) else { continue }
                switch put.kind {
                case .profile: putProfile(id, name: put["name"])
                case .space:
                    guard let profile = put["profile"].flatMap(UUID.init(uuidString:)) else { continue }
                    putSpace(PhoneSpace(id: id, name: put["name"] ?? "", profile: profile, theme: put["theme"] ?? "paper", color: put["color"], icon: put["icon"]))
                default: break
                }
            }
        }
        for put in plan.puts where put.kind == .item { if let item = PhoneItem(put) { putItem(item) } }
        if plan.lists[SyncKind.profile.rawValue] != nil { arrangeProfiles(ids(SyncKind.profile.rawValue)) }
        if plan.lists[SyncKind.space.rawValue] != nil { arrangeSpaces(ids(SyncKind.space.rawValue)) }
        for list in plan.lists.keys {
            let parts = list.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, let holder = UUID(uuidString: parts[1]) else { continue }
            if parts[0] == "favorite" {
                arrange(ids(list)) { $0.section == .favorite && $0.profile == holder }
            } else if parts.count == 3 {
                let folder = UUID(uuidString: parts[2])
                arrange(ids(list)) { $0.section == .pinned && $0.space == holder && $0.parent == folder }
            }
        }
        for removal in plan.removals {
            guard let id = UUID(uuidString: removal.id) else { continue }
            switch removal.kind {
            case .item: removeItem(id)
            case .space: removeSpace(id)
            default: break  // a profile stays: its sign-ins are only on this phone
            }
        }
        // (After the Spaces, which Flight Paths name.)
        choices.apply(plan)
    }
}

extension PhoneItem {
    /// Nil for what Aere wouldn't make itself. What comes from iCloud is checked like a shared Space.
    nonisolated init?(_ entity: SyncEntity) {
        guard entity.kind == .item, let id = UUID(uuidString: entity.id), let kind = entity["type"].flatMap(Kind.init(rawValue:)),
              let section = entity["section"].flatMap(Section.init(rawValue:)), section != .today else { return nil }
        let title = SharedSpaceText.line(entity["title"] ?? "")
        self.init(id: id, kind: kind, section: section, profile: section == .favorite ? entity["profile"].flatMap(UUID.init(uuidString:)) : nil,
                  space: section == .pinned ? entity["space"].flatMap(UUID.init(uuidString:)) : nil,
                  parent: section == .pinned ? entity["parent"].flatMap(UUID.init(uuidString:)) : nil,
                  url: kind == .tab ? entity["url"].flatMap(SharedSpaceText.address) : nil, title: title.isEmpty && kind == .folder ? "Folder" : title,
                  name: entity["name"].map { SharedSpaceText.line($0) }.flatMap { $0.isEmpty ? nil : $0 }, used: .distantPast)
    }
}
