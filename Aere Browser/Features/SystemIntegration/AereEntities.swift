//
//  AereEntities.swift
//  Aere Browser
//
//  (Gap round 2026-12-10) The Space and Tab entities Shortcuts / Siri / Spotlight see. Both are backed by the live
//  persistent Workspace; suggestions are the front window's profile only, a stored id still resolves in any profile
//  (a saved Shortcut keeps working), and an incognito window's tabs and Spaces are not in this workspace at all.
//

import AppIntents
import Foundation

nonisolated struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Space")
    static let defaultQuery = SpaceEntityQuery()

    let id: UUID
    let name: String
    let profileName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(profileName)")
    }
}

nonisolated struct TabEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tab")
    static let defaultQuery = TabEntityQuery()

    let id: UUID
    let title: String
    let address: String
    let spaceName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(spaceName) · \(address)")
    }
}

@MainActor
enum EntityLookup {
    static let tabLimit = 50

    static func entity(for space: Space, in workspace: Workspace) -> SpaceEntity {
        SpaceEntity(id: space.id, name: space.name, profileName: workspace.profile(space.profileID)?.name ?? "")
    }

    static func spaces(ids: [UUID]? = nil, matching text: String? = nil) -> [SpaceEntity] {
        guard let workspace = SystemIntegration.shared.workspace else { return [] }
        if let ids { return ids.compactMap { workspace.space($0) }.map { entity(for: $0, in: workspace) } }
        let profileID = SystemIntegration.shared.currentProfileID
        var list = workspace.visibleSpaces.filter { profileID == nil || $0.profileID == profileID }
        if let text, !text.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(text) } }
        return list.map { entity(for: $0, in: workspace) }
    }

    static func entity(for item: SidebarItem, in workspace: Workspace) -> TabEntity {
        let space = item.spaceID.flatMap { workspace.space($0) }
        return TabEntity(id: item.id, title: item.displayTitle, address: item.tab?.state.url?.absoluteString ?? item.url?.absoluteString ?? "",
                         spaceName: space?.name ?? "Favorites")
    }

    /// Open tabs (every section; Easels, Notes and folders are not tabs), most recently used first, ≤ `tabLimit`.
    static func tabs(ids: [UUID]? = nil, matching text: String? = nil) -> [TabEntity] {
        guard let workspace = SystemIntegration.shared.workspace else { return [] }
        if let ids {
            return ids.compactMap { workspace.items[$0] }.filter { $0.kind == .tab }.map { entity(for: $0, in: workspace) }
        }
        let profileID = SystemIntegration.shared.currentProfileID
        var items = workspace.items.values.filter { $0.kind == .tab && (profileID == nil || $0.profileID == profileID) }
        if let text, !text.isEmpty {
            items = items.filter {
                $0.displayTitle.localizedCaseInsensitiveContains(text)
                    || ($0.tab?.state.url ?? $0.url)?.absoluteString.localizedCaseInsensitiveContains(text) == true
            }
        }
        items.sort { $0.lastActiveAt > $1.lastActiveAt }
        return items.prefix(tabLimit).map { entity(for: $0, in: workspace) }
    }
}

nonisolated struct SpaceEntityQuery: EnumerableEntityQuery, EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [SpaceEntity] {
        await MainActor.run { EntityLookup.spaces(ids: identifiers) }
    }
    func suggestedEntities() async throws -> [SpaceEntity] { await MainActor.run { EntityLookup.spaces() } }
    func allEntities() async throws -> [SpaceEntity] { await MainActor.run { EntityLookup.spaces() } }
    func entities(matching string: String) async throws -> [SpaceEntity] {
        await MainActor.run { EntityLookup.spaces(matching: string) }
    }
}

nonisolated struct TabEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [TabEntity] {
        await MainActor.run { EntityLookup.tabs(ids: identifiers) }
    }
    func suggestedEntities() async throws -> [TabEntity] { await MainActor.run { EntityLookup.tabs() } }
    func entities(matching string: String) async throws -> [TabEntity] {
        await MainActor.run { EntityLookup.tabs(matching: string) }
    }
}
