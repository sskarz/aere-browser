//
//  RemoteHostArtifacts.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) Gives a phone what the agents made (docs/features/artifacts.md, "On the iPhone"): only what a card in a chat it looks at
//  names or the list of an open project has, and each file as this Mac's own view gets it (`ArtifactSchemeHandler.served`). A phone renames and
//  deletes one, and takes an older version again, as the menus here do. A design is also changed and commented on there, as on the canvas here
//  (docs/features/designs.md); what is in the others only agents change.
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
    /// A file goes in parts, and each part is of the same bytes: what is in a version has its own sha.
    private static let files: NSCache<NSString, Kept> = {
        let files = NSCache<NSString, Kept>()
        files.totalCostLimit = 32 * 1024 * 1024
        return files
    }()
    /// The change of a phone's that made a design's newest version what it is, where nothing else did.
    private static var changes: [UUID: (sha: String, change: UUID)] = [:]
    /// Designs a phone's change is being saved to: what they are is said once it is known whose change it was.
    private static var saving = Set<UUID>()
    /// Who changes a design from afar (`ArtifactDesignEdits.save` leaves out the canvas that did).
    private final class Afar {}
    private static let afar = Afar()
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
                                   picture: ArtifactLook.thumbnailStamp(artifact), pinned: artifact.pinned ? true : nil, profileID: artifact.profileID)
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
        return await look(artifact.id)
    }

    /// What it is by now.
    static func look(_ id: UUID) async -> RemoteArtifact {
        while saving.contains(id) { try? await Task.sleep(for: .milliseconds(20)) }
        guard let artifact = AereArtifacts.artifact(id) else { return RemoteArtifact(.gone) }
        guard let version = AereArtifacts.version(artifact.latestVersion, of: artifact.id) else { return RemoteArtifact(.missing) }
        var out = RemoteArtifact(.here)
        (out.title, out.kind, out.version, out.file) = (artifact.title, artifact.kind.rawValue, version.version, version.entry)
        func view(_ version: AereArtifactVersion) -> String { ArtifactRender.viewFile }
        out.view = view(version)
        out.versions = AereArtifacts.versions(of: artifact.id).reversed().map {
            RemoteArtifactVersion(version: $0.version, by: $0.madeBy, note: $0.note, made: $0.createdAt, view: view($0), file: $0.entry, stamp: $0.sha256)
        }
        out.stamp = version.sha256
        if artifact.kind == .doc {
            out.isTypedIn = true
            out.change = changes[artifact.id].flatMap { $0.sha == version.sha256 ? $0.change : nil }
        }
        if artifact.kind.usesCanvas {
            await ArtifactComments.load(artifact.id)?.value
            out.comments = ArtifactDesignComments.shown(artifact.id)
            out.change = changes[artifact.id].flatMap { $0.sha == version.sha256 ? $0.change : nil }
            out.isWorking = ArtifactDesignEdits.isBeingDrawn(artifact)
        }
        out.picture = artifact.thumbnail.flatMap(small)
        out.pinned = artifact.pinned ? true : nil
        let (number, storage, stamp) = (version.version, AereArtifacts.storage, version.sha256)
        let entry = version.entry, kind = artifact.kind
        let spec = artifact.projectID.flatMap { ArtifactSpecStore.spec(for: $0, kind: kind) }
        out.isAlone = await Task.detached(priority: .userInitiated) { ArtifactFiles.list(id, version: number, storage: storage).count == 1 }.value
        if let spec, spec.hasChecklist {
            out.coverage = await Task.detached(priority: .utility) { () -> RemoteArtifactCoverage? in
                guard let payload = try? ArtifactFiles.payload(of: id, version: number, entry: entry, storage: storage) else { return nil }
                return ArtifactSpecEvaluator.evaluate(spec, kind: kind, payload: payload).remote(version: number, stamp: stamp)
            }.value
        }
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
            if let format = ArtifactRules.format(ofExport: name) {
                file = await export(artifact, version, format)
            } else {
                file = await Task.detached(priority: .userInitiated) {
                    if name == ArtifactRules.kitName { return Kept(Data(ArtifactKit.notebookCSS.utf8), "text/css") }
                    return ArtifactSchemeHandler.served(name, of: id, version: number, kind: kind, entry: entry, storage: storage).map { Kept($0.data, $0.mime) }
                }.value
            }
            if let file { files.setObject(file, forKey: key, cost: file.data.count) }
        }
        guard let file, part.from <= file.data.count else { return RemoteArtifact(.missing) }
        var out = RemoteArtifact(.here)
        out.stamp = version.sha256
        let start = file.data.startIndex + part.from
        out.part = .init(from: part.from, total: file.data.count, type: file.type, data: Data(file.data[start..<min(file.data.endIndex, start + RemoteWire.maxPartBytes)]))
        return out
    }

    /// A design as a file for others, made here: only this Mac can draw it without the canvas around it.
    private static func export(_ artifact: AereArtifact, _ version: AereArtifactVersion, _ name: String) async -> Kept? {
        let formats: [String: (ArtifactExport.Format, String)] = ["pdf": (.pdf, "application/pdf"), "png": (.png, "image/png"), "zip": (.zip, "application/zip"),
                                                                  "pptx": (.powerPoint, "application/vnd.openxmlformats-officedocument.presentationml.presentation")]
        guard artifact.kind.isDesign, let (format, type) = formats[name], ArtifactExport.formats(artifact, version: version, fileCount: 1).contains(format) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        do { try await ArtifactDesignExport.write(artifact, version, as: format, frame: nil, to: url) } catch { return nil }
        return (try? Data(contentsOf: url)).map { Kept($0, type) }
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
        case .design(let edit):
            let isOfADoc = switch edit {
            case .change, .say: artifact.kind == .doc
            default: false
            }
            guard artifact.kind.usesCanvas || isOfADoc else { return "That isn’t a design." }
            return await make(edit, on: artifact)
        case .pin(let isPinned):
            AereArtifacts.setPinned(id, isPinned)
        }
        return nil
    }

    private static func make(_ edit: RemoteDesignEdit, on artifact: AereArtifact) async -> String? {
        let id = artifact.id
        if case .change(let change) = edit { return await save(change, to: id) }
        if case .resolveComment(let comment) = edit {
            await ArtifactComments.load(id)?.value
            ArtifactComments.remove([comment], of: id)
            return nil
        }
        guard let pane = RemoteHostActions.pane(for: artifact.projectID) else { return RemoteHostActions.noWindow }
        switch edit {
        case .change, .resolveComment: break
        case .say(let text, let part):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            guard text.count <= RemoteWire.maxMessageCharacters else { return "That message is too long." }
            return await ArtifactCommentSending.say(text, about: part.flatMap { AgentPanePickedPart($0.told, of: artifact) }, of: artifact, pane: pane, fromAfar: true)
        case .comment(let text, let part):
            guard let place = ArtifactDesignPlace(part) else { return "That isn’t on the design any more." }
            await ArtifactComments.load(id)?.value
            guard let added = ArtifactDesignComments.add(place, text, to: artifact, version: artifact.latestVersion) else {
                return "A design holds \(ArtifactComments.most) comments at most. Resolve some first."
            }
            ArtifactDesignComments.send(added.id, of: artifact, pane: pane, fromAfar: true)
        case .sendComment(let comment):
            await ArtifactComments.load(id)?.value
            ArtifactDesignComments.send(comment, of: artifact, pane: pane, fromAfar: true)
        case .build(let files, let number, let agent):
            let storage = AereArtifacts.storage
            let all = await Task.detached { ArtifactDesign(reading: ArtifactFiles.data(id, version: number, file: ArtifactDesign.file, storage: storage)).frames }.value
            let frames = all.filter { files.contains($0.file) }
            guard !frames.isEmpty else { return "Those frames aren’t in the design any more." }
            let project = AereProjects.project(artifact.projectID)
            let kind = agent.flatMap { AgentPaneAgentKind(rawValue: $0) } ?? project.flatMap { ProjectModels.threadAgent(of: $0) } ?? AgentPaneLastAgent.load()
            guard project == nil || kind != nil else { return "No agent is ready on that Mac. Set one up there first." }
            _ = await pane.findAgents(within: ArtifactCommentSending.findTimeout)
            let choice = ArtifactBuildChoice(frames: frames, project: project?.id, agent: project == nil ? nil : kind)
            if case .failure(let refusal) = await choice.start(artifact, version: number, isAll: frames.count == all.count, pane: pane, fromAfar: true) { return refusal.text }
        }
        return nil
    }

    static func save(_ change: RemoteDesignEdit.Change, to id: UUID) async -> String? {
        // (Its answer got lost, and it was asked once more.)
        if changes[id]?.change == change.id { return nil }
        var files: [String: Data?] = change.files.mapValues { Data($0.utf8) }
        for file in change.gone { files.updateValue(nil, forKey: file) }
        while !saving.insert(id).inserted { try? await Task.sleep(for: .milliseconds(20)) }
        defer { saving.remove(id) }
        do {
            let (version, isAlone) = try await ArtifactDesignEdits.save(id, .init(design: Data(change.design.utf8), files: files), steps: max(-1_000, min(1_000, change.steps)),
                                                                        base: change.base.map { Data($0.utf8) }, known: change.on, from: afar)
            changes[id] = isAlone ? (version.sha256, change.id) : nil
            return nil
        } catch { return (error as? ArtifactRefusal)?.text ?? error.localizedDescription }
    }

    static func resetForTests() {
        files.removeAllObjects()
        (changes, saving) = ([:], [])
    }
}
