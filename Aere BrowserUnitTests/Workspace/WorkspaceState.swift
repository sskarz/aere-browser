@testable import Aere_Browser
import Foundation

/// Everything about a `Workspace` a person would miss if it changed by itself, as plain values: taken before and after an
/// action, or before a quit and after the next launch, and compared.
struct WorkspaceState: Equatable {
    struct Item: Equatable {
        var id: UUID
        var kind: SidebarItemKind
        var section: SidebarSection
        var profileID: UUID
        var spaceID: UUID?
        var parentID: UUID?
        /// Pinned and favorite: the address it is pinned at. Nil for a Today tab, whose address is its page.
        var home: URL?
        /// The page it shows, or will show when it loads again.
        var page: URL?
        var title: String
        var isExpanded: Bool
    }

    /// A list of rows: the top of a section or the inside of a folder.
    struct Container: Hashable {
        var section: SidebarSection
        var owner: UUID?  // the Space; the profile for favorites
        var parentID: UUID?
    }

    struct Split: Equatable {
        var id: UUID
        var spaceID: UUID
        var itemIDs: [UUID]
        var layout: String
        var fractions: [Double]
    }

    struct SpaceInfo: Equatable {
        var id: UUID
        var name: String
        var theme: String
        var profileID: UUID
        var selectedItemID: UUID?
    }

    struct ProfileInfo: Equatable {
        var id: UUID
        var name: String
    }

    var profiles: [ProfileInfo]
    var spaces: [SpaceInfo]
    var items: [UUID: Item]
    var order: [Container: [UUID]]
    var splits: [Split]
    var lastSpaceID: UUID?

    init(_ workspace: Workspace) {
        profiles = workspace.profiles.map { ProfileInfo(id: $0.id, name: $0.name) }
        spaces = workspace.spaces.map {
            SpaceInfo(id: $0.id, name: $0.name, theme: $0.theme.rawValue, profileID: $0.profileID, selectedItemID: $0.selectedItemID)
        }
        items = workspace.items.mapValues { item in
            let saved = item.interactionState.flatMap { try? JSONDecoder().decode(FakeTab.History.self, from: $0) }?.current
            return Item(id: item.id, kind: item.kind, section: item.section, profileID: item.profileID, spaceID: item.spaceID,
                        parentID: item.parentID, home: item.section == .today ? nil : item.url,
                        page: item.tab?.state.url ?? saved ?? item.url, title: item.title, isExpanded: item.isExpanded)
        }
        // The order the sidebar shows (`Workspace.ordered`): the sort number, then the age.
        let rows = workspace.items.values.sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
        order = Dictionary(grouping: rows) {
            Container(section: $0.section, owner: $0.section == .favorite ? $0.profileID : $0.spaceID, parentID: $0.parentID)
        }.mapValues { $0.map(\.id) }
        splits = workspace.splitGroups.map {
            Split(id: $0.id, spaceID: $0.spaceID, itemIDs: $0.itemIDs, layout: $0.layout.rawValue,
                  fractions: $0.fractions.map { ($0 * 1_000_000).rounded() / 1_000_000 })
        }
        lastSpaceID = workspace.lastSpaceID
    }

    func container(of id: UUID) -> Container? {
        items[id].map {
            Container(section: $0.section, owner: $0.section == .favorite ? $0.profileID : $0.spaceID, parentID: $0.parentID)
        }
    }

    /// The rows next to and including `id`, in order.
    func siblings(of id: UUID) -> [UUID] { container(of: id).flatMap { order[$0] } ?? [] }

    func children(of id: UUID) -> [UUID] { items.values.filter { $0.parentID == id }.map(\.id) }

    /// `id` and everything inside it.
    func tree(_ id: UUID) -> Set<UUID> { children(of: id).reduce(into: [id]) { $0.formUnion(tree($1)) } }
}
