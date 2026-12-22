//
//  AereProjects.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14) Projects are labels, like Claude Projects: a name, an icon, the folders agents
//  may work in and the agent that coordinates them. They belong to a profile (every Space of it lists them on its
//  Agents side), not to a Space. Stored in AereStore (schema v31).
//
//  A project's threads are agent chats tagged with its id (`AgentPaneChat.projectSpaceID`, a name kept from Project
//  Spaces: a migrated project keeps its Space's id, so its threads, reports and muting carry over unchanged).
//
//  Where a thread works:
//    - no folder: the project's own empty scratch folder;
//    - one folder: that folder's own copy (git, by default) or the folder itself, as before;
//    - several: a workbench folder of its own holding a copy (git worktree) or a link per folder (`AgentWorkbench`).
//
//  Rules (owner): Aere provides only UI, skill and MCP; it never changes how a harness behaves, injects no prompts and
//  hard-codes no model names.
//

import AppKit
import Foundation

/// The 12 hand-drawn stamps a project can wear (drawn by `ProjectStampPainter`).
enum ProjectStamp: String, CaseIterable, Sendable {
    case star, rocket, leaf, bolt, heart, flag, book, pencil, flask, globe, moon, spiral

    var label: String {
        switch self {
        case .star: "Star"
        case .rocket: "Rocket"
        case .leaf: "Leaf"
        case .bolt: "Bolt"
        case .heart: "Heart"
        case .flag: "Flag"
        case .book: "Book"
        case .pencil: "Pencil"
        case .flask: "Flask"
        case .globe: "Globe"
        case .moon: "Moon"
        case .spiral: "Spiral"
        }
    }
}

/// The 6 inks a stamp comes in.
enum ProjectStampColor: String, CaseIterable, Sendable {
    case red, blue, moss, ochre, plum, ink

    var label: String {
        switch self {
        case .red: "Red"
        case .blue: "Blue"
        case .moss: "Moss"
        case .ochre: "Ochre"
        case .plum: "Plum"
        case .ink: "Ink"
        }
    }

    var swatch: AereTheme.Swatch {
        switch self {
        case .red: .init(light: 0xC22626, dark: 0xFF6B6B)
        case .blue: .init(light: 0x23439B, dark: 0x7C9BEA)
        case .moss: .init(light: 0x2C5C3B, dark: 0x7FBF8E)
        case .ochre: .init(light: 0xB7791F, dark: 0xF0B657)
        case .plum: .init(light: 0x7A2E6B, dark: 0xD38BC6)
        case .ink: AereTheme.Swatch.ink
        }
    }

    /// A migrated project Space's stamp wears its Space's colour.
    init(space theme: SpaceTheme) {
        switch theme {
        case .red: self = .red
        case .blue: self = .blue
        case .green: self = .moss
        case .paper, .ink: self = .ink
        }
    }
}

/// A project's icon: a stamp, or a picture the person dropped in (a small PNG).
enum ProjectIcon: Equatable, Sendable {
    case stamp(ProjectStamp, ProjectStampColor)
    case picture(Data)

    static let maxPictureSide: CGFloat = 128

    var stored: (icon: String, picture: Data?) {
        switch self {
        case .stamp(let shape, let color): ("stamp:\(shape.rawValue):\(color.rawValue)", nil)
        case .picture(let data): ("picture", data)
        }
    }

    init(stored icon: String, picture: Data?) {
        if icon == "picture", let picture, !picture.isEmpty {
            self = .picture(picture)
            return
        }
        let parts = icon.split(separator: ":").map(String.init)
        if parts.count == 3, parts[0] == "stamp", let shape = ProjectStamp(rawValue: parts[1]),
           let color = ProjectStampColor(rawValue: parts[2]) {
            self = .stamp(shape, color)
        } else {
            self = .stamp(.star, .ink)
        }
    }

    /// A picture made small (≤ 128 pt, PNG), or nil when it isn't one.
    static func picture(from image: NSImage) -> ProjectIcon? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, maxPictureSide / max(image.size.width, image.size.height))
        let size = NSSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        return .picture(data)
    }
}

/// One project of a profile.
struct AereProject: Equatable, Identifiable, Sendable {
    /// A folder agents may work in.
    struct Folder: Codable, Equatable, Sendable {
        enum Mode: String, Codable, Sendable {
            /// Each thread gets its own copy (a git worktree on its own branch). Git folders only.
            case ownCopy
            /// Threads work right in the folder.
            case inPlace
        }

        var path: String
        var mode: Mode
        /// A git project when it was added (decides whether "own copy" is offered).
        var isGit: Bool

        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
        var name: String { FileManager.default.displayName(atPath: path) }
    }

    var id: UUID
    var profileID: UUID
    var name: String
    var icon: ProjectIcon
    var folders: [Folder]
    /// The agent that coordinates (today: the coordinator's agent). Threads can use any agent.
    var coordinator: AgentPaneAgentKind?
    var isArchived = false
    var sortOrder = 0
    var createdAt = Date()

    var record: ProjectRecord {
        let stored = icon.stored
        let folders = (try? JSONEncoder().encode(self.folders)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return ProjectRecord(id: id, profileID: profileID, name: name, icon: stored.icon, picture: stored.picture,
                             folders: folders, coordinator: coordinator?.rawValue, isArchived: isArchived,
                             showsFinished: false, sortOrder: sortOrder, createdAt: createdAt)
    }

    init(id: UUID = UUID(), profileID: UUID, name: String, icon: ProjectIcon, folders: [Folder],
         coordinator: AgentPaneAgentKind?) {
        self.id = id
        self.profileID = profileID
        self.name = name
        self.icon = icon
        self.folders = folders
        self.coordinator = coordinator
    }

    init(record: ProjectRecord) {
        id = record.id
        profileID = record.profileID
        name = record.name
        icon = ProjectIcon(stored: record.icon, picture: record.picture)
        folders = (record.folders.data(using: .utf8).flatMap { try? JSONDecoder().decode([Folder].self, from: $0) } ?? [])
            .filter { $0.path.hasPrefix("/") }
        coordinator = record.coordinator.flatMap(AgentPaneAgentKind.init(rawValue:))
        isArchived = record.isArchived
        sortOrder = record.sortOrder
        createdAt = record.createdAt
    }

    /// The folder of a one-folder project (nil with none or several).
    var singleFolder: Folder? { folders.count == 1 ? folders[0] : nil }

    /// "~/GitHub/aere-browser", "2 folders", "No folder · scratch".
    var folderLine: String {
        switch folders.count {
        case 0: "No folder · a scratch folder"
        case 1: ProjectSpaces.shortPath(folders[0].url)
        default: "\(folders.count) folders · " + folders.map(\.name).joined(separator: ", ")
        }
    }
}

@MainActor
enum AereProjects {
    /// [Space id: project id]: the project a Space's Agents side has open (migrated project Spaces open on theirs).
    static let openInKey = "aere.projects.openIn"

    private(set) static var all: [UUID: AereProject] = [:]
    private static weak var store: AereStore?
    /// (2026-12-16) The store's projects were read (and its project Spaces moved over).
    private(set) static var isLoaded = false

    // MARK: Reading

    static func project(_ id: UUID?) -> AereProject? { id.flatMap { hidden.contains($0) ? nil : all[$0] } }

    /// (Agent experience PR B) Projects deleted in the last 8 s (Undo): in memory only, out of every list and page.
    private(set) static var hidden: Set<UUID> = []

    static func setHidden(_ id: UUID, _ isHidden: Bool) {
        if isHidden { hidden.insert(id) } else { hidden.remove(id) }
        ProjectSpaces.changed()
    }

    /// (2026-12-16) Every profile's projects that aren't archived (or being deleted).
    static func allOpen() -> [AereProject] {
        all.values.filter { !$0.isArchived && !hidden.contains($0.id) }.sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
    }

    /// A profile's projects in their order (archived ones only with `archived`).
    static func list(profileID: UUID, archived: Bool = false) -> [AereProject] {
        all.values.filter { $0.profileID == profileID && $0.isArchived == archived && !hidden.contains($0.id) }
            .sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
    }

    /// A project of `profileID` that already has `folder` (symlinks resolved: /tmp and /private/tmp match).
    static func project(with folder: URL, profileID: UUID) -> AereProject? {
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return list(profileID: profileID).first { project in
            project.folders.contains { $0.url.standardizedFileURL.resolvingSymlinksInPath().path == path }
        }
    }

    // MARK: Changing

    @discardableResult
    static func create(name: String, icon: ProjectIcon, folders: [AereProject.Folder], coordinator: AgentPaneAgentKind?,
                       profileID: UUID, id: UUID = UUID()) -> AereProject {
        var project = AereProject(id: id, profileID: profileID, name: clean(name), icon: icon, folders: folders,
                                  coordinator: coordinator)
        project.sortOrder = (list(profileID: profileID).map(\.sortOrder).max() ?? -1) + 1
        all[project.id] = project
        store?.saveProject(project.record)
        ProjectSpaces.forgetFolderKinds()
        ProjectSpaces.changed()
        return project
    }

    static func update(_ project: AereProject) {
        guard all[project.id] != nil else { return }
        var project = project
        project.name = clean(project.name)
        guard all[project.id] != project else { return }
        // (Nightly review B8) A folder added, removed or changed: its git check runs again.
        if all[project.id]?.folders != project.folders { ProjectSpaces.forgetFolderKinds() }
        all[project.id] = project
        store?.saveProject(project.record)
        ProjectSpaces.changed()
    }

    static func edit(_ id: UUID, _ change: (inout AereProject) -> Void) {
        guard var project = all[id] else { return }
        change(&project)
        update(project)
    }

    /// Removes a project, its saved chats and its settings. (Agent experience PR B) "Delete Project…" calls this once
    /// its 8 s Undo is over (`ProjectDeletion.finish`).
    static func delete(_ id: UUID) {
        all[id] = nil
        hidden.remove(id)
        store?.deleteProject(id: id)
        // (PR 97 review) Its chats end; its saved chats, its "without asking" rules and its inbox go with it.
        ProjectChatStore.removeAll(in: id)
        for chat in ProjectSpaces.allChats where chat.projectSpaceID == id && chat.phase != .closed {
            ProjectSpaces.controller(of: chat)?.closeChat(chat, ask: false, reselect: false)
        }
        ProjectCoordinator.forget(id)
        ProjectInbox.forget(id)
        // (Project memory) Its notes too.
        ProjectMemoryTool.forget(id)
        // (Project tools) And its own tools, with their keys.
        ProjectKit.forget(id)
        // (Play-test) And its rows in the recent chats, or they would show up among the chats outside projects.
        AgentPaneRecentChats.forget { $0.spaceID == id }
        ProjectSpaces.changed()
    }

    static func clean(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return trimmed.isEmpty ? "Untitled project" : String(trimmed.prefix(80))
    }

    // MARK: Open in a Space

    static func openProject(in spaceID: UUID) -> UUID? {
        let map = AereSettings.shared.defaults.dictionary(forKey: openInKey) as? [String: String] ?? [:]
        return map[spaceID.uuidString].flatMap(UUID.init(uuidString:))
    }

    static func setOpenProject(_ projectID: UUID?, in spaceID: UUID) {
        var map = AereSettings.shared.defaults.dictionary(forKey: openInKey) as? [String: String] ?? [:]
        guard map[spaceID.uuidString] != projectID?.uuidString else { return }
        map[spaceID.uuidString] = projectID?.uuidString
        AereSettings.shared.defaults.set(map, forKey: openInKey)
        ProjectSpaces.changed()
    }

    // MARK: Scratch folders

    /// (Tests) Scratch folders go here instead.
    static var scratchRootOverride: URL?

    private static var scratchRoot: URL {
        scratchRootOverride ?? AgentWorktrees.root.deletingLastPathComponent().appendingPathComponent("scratch", isDirectory: true)
    }

    /// (2026-12-18) `folder` is a project's scratch folder: its name is only an id ("project-bf05bd2b-…"), so a chat
    /// working there shows no folder line.
    static func isScratchFolder(_ folder: URL) -> Bool {
        let folder = folder.standardizedFileURL
        return folder.lastPathComponent.hasPrefix("project-")
            && folder.deletingLastPathComponent().resolvingSymlinksInPath().path == scratchRoot.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The empty folder threads of a project with no folders share (made when first needed).
    static func scratchFolder(for project: AereProject) -> URL? {
        // Named by id only: renaming the project keeps its scratch folder.
        let folder = scratchRoot.appendingPathComponent("project-" + project.id.uuidString.lowercased(), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        return folder
    }

    // MARK: Loading and migration

    /// Reads the projects of `workspace`'s store, then moves its project Spaces over (once; see `migrate`).
    static func load(for workspace: Workspace) {
        guard !workspace.isIncognito, let store = workspace.store else { return }
        // (PR 3 review) Once per store, by identity (an address can come back after a store goes, as in a relaunch).
        guard store !== self.store else { return }
        all = [:]
        isLoaded = false
        self.store = store
        migrateRemovedModes()
        Task { @MainActor in
            for record in await store.projects() where all[record.id] == nil {
                all[record.id] = AereProject(record: record)
            }
            await migrate(workspace)
            if store === self.store { isLoaded = true }
            ProjectSpaces.changed()
        }
    }

    /// Every Space that was a project (schema v30 `spaces.project_folder`) becomes a project of its profile: its name,
    /// its folder with the copy mode it had, a stamp in its colour. The project keeps the Space's id, so the threads,
    /// reports, muting and Lead carry over; the Space stays an ordinary Space with its tabs, and its Agents side opens on
    /// the project. Idempotent: a Space whose project exists is only cleared, and the folder is cleared only after the
    /// project is saved.
    static func migrate(_ workspace: Workspace) async {
        guard let store = workspace.store else { return }
        let folders = await store.spaceProjectFolders()
        guard !folders.isEmpty else { return }
        for (spaceID, path) in folders.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard path.hasPrefix("/") else {
                store.setSpaceProjectFolder(spaceID: spaceID, path: nil)
                continue
            }
            if all[spaceID] == nil, let space = workspace.space(spaceID) {
                let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                // (Review) A folder that isn't there now (an unmounted disk) keeps the own-copy default it had as a git
                // project; a plain folder falls back to working in place when its thread starts.
                var isGit = !AgentWorkplaceMemory.isFolder(folder.path)
                if case .project = await AgentWorktrees.kind(of: folder) { isGit = true }
                // (Nightly review B7) A project Space started its threads with the copy mode last picked in "Work in"
                // (`AgentWorkplaceMemory.mode`, own copy unless "In this folder" was picked): the project keeps it.
                let mode: AereProject.Folder.Mode = isGit && AgentWorkplaceMemory.mode != .sameFolder ? .ownCopy : .inPlace
                let theme = space.theme
                create(name: space.name, icon: .stamp(.star, ProjectStampColor(space: theme)),
                       folders: [AereProject.Folder(path: folder.path, mode: mode, isGit: isGit)],
                       coordinator: ProjectSpaces.coordinator(in: spaceID)?.choice.kind ?? AgentPaneLastAgent.load(),
                       profileID: space.profileID, id: spaceID)
                if openProject(in: spaceID) == nil { setOpenProject(spaceID, in: spaceID) }
                AgentPaneLog.notice("Moved a project Space over to projects")
            }
            guard all[spaceID] != nil || workspace.space(spaceID) == nil else { continue }
            await store.projectsFlushed()
            // (PR 3 review) Saving is fire-and-forget: clear the Space's folder only once the project's row is there.
            guard await store.projects().contains(where: { $0.id == spaceID }) else {
                AgentPaneLog.notice("A project Space wasn't moved over yet; it will be tried again at the next launch")
                continue
            }
            store.setSpaceProjectFolder(spaceID: spaceID, path: nil)
        }
    }

    // MARK: One-time clean-up (Agent experience PR A, 2026-12-15)

    /// Guards the clean-up below (one run per Mac; the keys are app-wide defaults, not per profile).
    static let migratedV32Key = "aere.projects.migratedV32"
    /// Keys of the coordinator modes removed in PR A ("Starts threads" / "Plans first", "Tell it when threads finish").
    static let removedModeKeys = ["aere.projects.coordinatorMode", "aere.projects.coordinatorHears"]

    /// The coordinator always has `start_thread` and always hears about its threads now: the per-project switches go.
    /// A project that was "Plans first" gets `start_thread` back; nothing else about it changes.
    @discardableResult
    @MainActor static func migrateRemovedModes(_ given: UserDefaults? = nil) -> Bool {
        let defaults = given ?? AereSettings.shared.defaults
        guard !defaults.bool(forKey: migratedV32Key) else { return false }
        for key in removedModeKeys { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: migratedV32Key)
        AgentPaneLog.notice("Removed the old coordinator mode settings")
        return true
    }

    static func resetForTests() {
        AereSettings.shared.defaults.removeObject(forKey: openInKey)
        scratchRootOverride = nil
    }
}

/// (PR 3 review) Whether a project's folder is there, for the sidebar: answered from what was last seen, and looked at
/// again off the main thread (a folder on an unplugged or slow disk can't stall the window). A change redraws.
@MainActor
enum ProjectFolderPresence {
    private static var known: [String: Bool] = [:]
    private static var checking = Set<String>()

    /// Missing as last seen (unknown: not missing); starts a fresh look.
    static func isMissing(_ path: String) -> Bool {
        check(path)
        return known[path] == false
    }

    private static func check(_ path: String) {
        guard checking.insert(path).inserted else { return }
        Task.detached(priority: .utility) {
            var isDirectory: ObjCBool = false
            let present = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            await MainActor.run {
                checking.remove(path)
                guard known[path] != present else { return }
                let wasKnown = known[path] != nil
                known[path] = present
                if wasKnown || !present { ProjectSpaces.changed() }
            }
        }
    }
}
