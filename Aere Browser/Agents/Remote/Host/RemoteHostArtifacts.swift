//
//  RemoteHostArtifacts.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) Gives a phone what the agents made (docs/features/artifacts.md, "On the iPhone"): only what a card in a chat it looks at
//  names or the list of an open project has, and each file as this Mac's own view gets it (`ArtifactSchemeHandler.served`). A phone renames and deletes one, and takes an older version again, as
//  the menus here do. What is in it only agents change.
//

import AereAgentKit
import AppKit
import Foundation

@MainActor
enum RemoteHostArtifacts {
    private nonisolated final class Kept: Sendable {
        let data: Data
        let type: String
        init(_ data: Data, _ type: String) { (self.data, self.type) = (data, type) }
    }
    /// A file goes in parts, and each part is of the same bytes: a version never changes.
    private static let files: NSCache<NSString, Kept> = {
        let files = NSCache<NSString, Kept>()
        files.totalCostLimit = 32 * 1024 * 1024
        return files
    }()
    /// A picture as it is drawn for the cards is 480 by 300, seldom more than this.
    private static let maxPictureBytes = 200 * 1024

    // MARK: The lists

    /// The projects that are open here, and the chats outside them. Nil: Aere hasn't read what there is yet, and says so when it has.
    static func lists() -> [UUID: [RemoteArtifactItem]]? {
        guard AereArtifacts.isLoaded else { return nil }
        let live = Set(ProjectSpaces.allChats.map(\.projectKey))
        var lists = Dictionary(uniqueKeysWithValues: AereProjects.allOpen().map { ($0.id, AereArtifacts.list(projectID: $0.id, profileID: $0.profileID)) })
        lists[RemoteWire.noProject] = profiles.flatMap { AereArtifacts.list(projectID: nil, profileID: $0) }.sorted { $0.updatedAt > $1.updatedAt }
        return lists.mapValues { list in
            list.map { artifact in
                RemoteArtifactItem(id: artifact.id, number: artifact.number, title: artifact.title, kind: artifact.kind.rawValue, version: artifact.latestVersion,
                                   by: String(ArtifactLook.maker(artifact, liveChats: live).dropFirst("by ".count)), chat: artifact.chatKey, changed: artifact.updatedAt,
                                   picture: ArtifactLook.thumbnailStamp(artifact))
            }
        }
    }

    private static var profiles: [UUID] { (AereAppController.shared.workspace?.visibleProfiles ?? []).map(\.id) }

    /// Such a list, and no chat.
    static func isList(_ place: UUID) -> Bool { place == RemoteWire.noProject || RemoteHostChats.isOpen(place) }

    private static func isListed(_ artifact: AereArtifact, in place: UUID) -> Bool {
        artifact.projectID.map { $0 == place } ?? (place == RemoteWire.noProject && profiles.contains(artifact.profileID))
    }

    // MARK: One of them

    /// `named`: the chat does name it, before anything of it is read. What changes from then on must be said.
    static func answer(_ ask: RemoteArtifactAsk, in chat: UUID, named: () -> Void = {}) async -> RemoteArtifact {
        let isListed = isList(chat)
        var tries = 0
        while !isListed, !isNamed(ask.artifact, in: chat) {
            guard RemoteHostMedia.isComing(chat) else { return RemoteArtifact(.missing) }
            tries += 1
            guard tries < 60 else { return RemoteArtifact(.later) }
            try? await Task.sleep(for: .milliseconds(300))
        }
        named()
        await AereArtifacts.waitUntilLoaded()
        guard let artifact = AereArtifacts.artifact(ask.artifact) else { return RemoteArtifact(AereArtifacts.isGone(ask.artifact) ? .gone : .later) }
        guard !isListed || Self.isListed(artifact, in: chat) else { return RemoteArtifact(.missing) }
        if let part = ask.part { return await give(part, of: artifact) }
        guard let version = AereArtifacts.version(artifact.latestVersion, of: artifact.id) else { return RemoteArtifact(.missing) }
        var out = RemoteArtifact(.here)
        (out.title, out.kind, out.version, out.file) = (artifact.title, artifact.kind.rawValue, version.version, version.entry)
        func view(_ version: AereArtifactVersion) -> String { artifact.kind == .page ? version.entry : ArtifactRender.viewFile }
        out.view = view(version)
        out.versions = AereArtifacts.versions(of: artifact.id).reversed().map {
            RemoteArtifactVersion(version: $0.version, by: $0.madeBy, note: $0.note, made: $0.createdAt, view: view($0), file: $0.entry)
        }
        out.picture = artifact.thumbnail.flatMap(small)
        let (id, number, storage) = (artifact.id, version.version, AereArtifacts.storage)
        out.isAlone = await Task.detached(priority: .userInitiated) { ArtifactFiles.list(id, version: number, storage: storage).count == 1 }.value
        return out
    }

    private static func isNamed(_ artifact: UUID, in chat: UUID) -> Bool {
        func names(_ card: AgentPaneCard) -> Bool { if case .artifact(let one) = card.kind { one.artifact == artifact } else { false } }
        switch RemoteHostChats.find(chat) {
        case .live(let chat): return chat.entries.contains { if case .card(let card) = $0.kind { names(card) } else { false } }
        case .saved(let record): return ProjectChatStore.kinds(record.entries).contains { if case .card(let card) = $0.kind { names(card) } else { false } }
        // (What Aere's own copy shows of it, when its agent can't open it.)
        case .asleep: return (RemoteHostProjects.copy(of: chat) ?? []).contains { RemoteIn.card($0).map(names) ?? false }
        case nil: return false
        }
    }

    private static func small(_ picture: Data) -> Data? {
        guard picture.count > maxPictureBytes else { return picture }
        return NSBitmapImageRep(data: picture)?.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    private static func give(_ part: RemoteArtifactAsk.Part, of artifact: AereArtifact) async -> RemoteArtifact {
        guard part.file.utf8.count <= 1_024, part.from >= 0, let version = AereArtifacts.version(part.version, of: artifact.id) else { return RemoteArtifact(.missing) }
        let key = "\(artifact.id)|\(version.sha256)|\(part.file)" as NSString  // (a design's version may be written again)
        var file = files.object(forKey: key)
        if file == nil {
            let (id, number, kind, entry, name, storage) = (artifact.id, version.version, artifact.kind, version.entry, part.file, AereArtifacts.storage)
            file = await Task.detached(priority: .userInitiated) {
                if name == ArtifactRules.kitName { return Kept(Data(ArtifactKit.notebookCSS.utf8), "text/css") }
                return ArtifactSchemeHandler.served(name, of: id, version: number, kind: kind, entry: entry, storage: storage).map { Kept($0.data, $0.mime) }
            }.value
            if let file { files.setObject(file, forKey: key, cost: file.data.count) }
        }
        guard let file, part.from <= file.data.count else { return RemoteArtifact(.missing) }
        var out = RemoteArtifact(.here)
        let start = file.data.startIndex + part.from
        out.part = .init(from: part.from, total: file.data.count, type: file.type, data: Data(file.data[start..<min(file.data.endIndex, start + RemoteWire.maxPartBytes)]))
        return out
    }

    // MARK: Changes

    /// Nil: done, here or before it was asked. Nothing is asked here and there is no Undo: the person is somewhere else, so the phone asks.
    static func make(_ edit: RemoteArtifactEdit, of id: UUID, in project: UUID) async -> String? {
        await AereArtifacts.waitUntilLoaded()
        guard isList(project) else { return RemoteHostActions.noProject }
        // (Asked once more after Aere here was started again.)
        if case .duplicate(let new) = edit, AereArtifacts.artifact(new) != nil { return nil }
        guard let artifact = AereArtifacts.artifact(id), isListed(artifact, in: project) else {
            return edit == .delete && AereArtifacts.isGone(id) ? nil : "That artifact was deleted."
        }
        switch edit {
        case .rename(let name):
            let name = AgentAttentionCaption.singleLine(name, limit: ArtifactLimits.titleCharacters)
            guard !name.isEmpty else { return "It needs a name." }
            if name != artifact.title { AereArtifacts.rename(id, to: name) }
        case .delete: AereArtifacts.delete(id)
        case .makeLatest(let version):
            guard version != artifact.latestVersion else { return nil }
            do { _ = try await AereArtifacts.makeLatest(id, version: version, by: .person(for: artifact)) }
            catch { return (error as? ArtifactRefusal)?.text ?? error.localizedDescription }
        case .duplicate(let new):
            guard let newest = AereArtifacts.version(artifact.latestVersion, of: id) else { return "Its files are missing on that Mac." }
            do { _ = try await AereArtifacts.duplicate(artifact, newest, as: new) }
            catch { return (error as? ArtifactRefusal)?.text ?? error.localizedDescription }
        }
        return nil
    }

    static func resetForTests() { files.removeAllObjects() }
}
