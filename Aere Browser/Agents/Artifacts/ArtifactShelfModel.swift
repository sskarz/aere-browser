//
//  ArtifactShelfModel.swift
//  Aere Browser
//
//  (Agent experience PR C) What the threads panel lists of a project's artifacts, as plain values: one `ArtifactListItem`
//  per artifact, the newest change first, with its search text folded once. The shelf, the grid ("All ›") and the rows'
//  "▤ 2" chips all read it. Built once per refresh (`ProjectThreadsModel.build`): one pass over the project's artifacts,
//  no picture is decoded and no thread looks for its own artifacts.
//

import Foundation

struct ArtifactListItem: Equatable, Identifiable {
    var id: UUID
    var number: Int
    var title: String
    var kind: ArtifactKind
    var version: Int
    var updatedAt: Date
    /// The making chat's `projectKey` (a thread row's key).
    var chatKey: UUID
    /// "coordinator", "t3" or "chat".
    var madeBy: String
    /// "by t3", "by t3 (deleted)".
    var maker: String
    /// Changes with the thumbnail (0: none yet), so a card redraws when its picture arrives.
    var thumbnail = 0
    /// (Roomier project page) Its thread finished and wasn't looked at since: the card says "New".
    var isNew = false
    /// Pinned as a living foundation (sorted first on the shelf, grid, and `list_artifacts`).
    var isPinned = false
    /// "a4 pricing page", folded.
    private(set) var searchText: String

    init(id: UUID, number: Int, title: String, kind: ArtifactKind, version: Int, updatedAt: Date, chatKey: UUID, madeBy: String,
         maker: String? = nil, thumbnail: Int = 0, isPinned: Bool = false) {
        self.id = id
        self.number = number
        self.title = title
        self.kind = kind
        self.version = version
        self.updatedAt = updatedAt
        self.chatKey = chatKey
        self.madeBy = madeBy
        self.maker = maker ?? "by \(madeBy)"
        self.thumbnail = thumbnail
        self.isPinned = isPinned
        searchText = ProjectThreadsSearch.fold("a\(number) \(title)")
    }

    /// "a4".
    var handle: String { "a\(number)" }

    /// What VoiceOver reads: "Artifact a4, Pricing page, page, version 3, by t3".
    var spoken: String {
        "Artifact \(handle), \(title), \(kind.rawValue), version \(version), \(maker)"
            + (isPinned ? ", pinned" : "")
            + (isNew ? ", new" : "")
    }
}

struct ArtifactShelfModel: Equatable {
    var projectID: UUID?
    /// The newest change first.
    private(set) var items: [ArtifactListItem] = []

    init(projectID: UUID? = nil, items: [ArtifactListItem] = []) {
        self.projectID = projectID
        self.items = items.sorted(by: Self.newestFirst)
    }

    static func newestFirst(_ a: ArtifactListItem, _ b: ArtifactListItem) -> Bool {
        if a.isPinned != b.isPinned { return a.isPinned }
        return a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : a.number > b.number
    }

    var isEmpty: Bool { items.isEmpty }

    /// The artifacts made by `chats` (threads that finished and weren't looked at) are new to the person.
    mutating func markNew(madeBy chats: Set<UUID>) {
        for index in items.indices { items[index].isNew = chats.contains(items[index].chatKey) }
    }

    /// The artifacts whose title or id has every word of `query` (all of them when it is empty), from one chat
    /// (`chat`) when a thread's chip filters the shelf.
    func matching(_ query: String, chat: UUID? = nil) -> [ArtifactListItem] {
        let words = ProjectThreadsSearch.words(query)
        return items.filter { item in
            (chat == nil || item.chatKey == chat) && ProjectThreadsSearch.matches(item.searchText, words: words)
        }
    }

    /// The grid's list: the search, then Kind and Made by (nil: any).
    func matching(_ query: String, kind: ArtifactKind?, madeBy: String?) -> [ArtifactListItem] {
        matching(query).filter { (kind == nil || $0.kind == kind) && (madeBy == nil || $0.madeBy == madeBy) }
    }

    /// Who made something here, for the grid's Made by menu: the coordinator, then the threads by number.
    var makers: [String] {
        func rank(_ maker: String) -> Int { maker == "coordinator" ? -1 : Int(maker.dropFirst()) ?? .max }
        return Set(items.map(\.madeBy)).sorted { (rank($0), $0) < (rank($1), $1) }
    }

    /// What an agent did since `old`: artifacts that weren't there, and ones with a newer version. Nothing when the
    /// project changed, and nothing new when many arrive at once (the store's list was read).
    func changes(since old: ArtifactShelfModel) -> (new: Set<UUID>, updated: Set<UUID>) {
        guard projectID != nil, projectID == old.projectID else { return ([], []) }
        let before = Dictionary(old.items.map { ($0.id, $0.version) }, uniquingKeysWith: { first, _ in first })
        var new = Set<UUID>(), updated = Set<UUID>()
        for item in items {
            if let version = before[item.id] {
                if item.version > version { updated.insert(item.id) }
            } else {
                new.insert(item.id)
            }
        }
        return (new.count > Self.arrivalsShown ? [] : new, updated)
    }

    static let arrivalsShown = 3

    /// Project `projectID`'s artifacts as they are now.
    @MainActor
    static func build(projectID: UUID) -> ArtifactShelfModel {
        guard let profileID = AereProjects.project(projectID)?.profileID else { return ArtifactShelfModel(projectID: projectID) }
        let list = AereArtifacts.list(projectID: projectID, profileID: profileID)
        guard !list.isEmpty else { return ArtifactShelfModel(projectID: projectID) }
        let live = Set(ProjectSpaces.allChats.map(\.projectKey))
        return ArtifactShelfModel(projectID: projectID, items: list.map { artifact in
            ArtifactListItem(id: artifact.id, number: artifact.number, title: artifact.title, kind: artifact.kind,
                             version: artifact.latestVersion, updatedAt: artifact.updatedAt, chatKey: artifact.chatKey,
                             madeBy: artifact.madeBy, maker: ArtifactLook.maker(artifact, liveChats: live),
                             thumbnail: ArtifactLook.thumbnailStamp(artifact), isPinned: artifact.pinned)
        })
    }

    // MARK: Folding

    /// Projects whose shelf is folded: a dictionary by project id (it goes with the project when that is deleted).
    static let foldedKey = "aere.projects.shelfFolded"

    @MainActor
    static func isFolded(_ projectID: UUID?) -> Bool {
        guard let projectID else { return false }
        return AereSettings.shared.defaults.dictionary(forKey: foldedKey)?[projectID.uuidString] as? Bool ?? false
    }

    @MainActor
    static func setFolded(_ folded: Bool, for projectID: UUID?) {
        guard let projectID else { return }
        var map = AereSettings.shared.defaults.dictionary(forKey: foldedKey) ?? [:]
        map[projectID.uuidString] = folded ? true : nil
        AereSettings.shared.defaults.set(map, forKey: foldedKey)
    }
}
