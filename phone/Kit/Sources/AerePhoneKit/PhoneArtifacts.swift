//
//  PhoneArtifacts.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-25) What the agents of one Mac made, as far as this phone shows it (docs/features/artifacts.md, "On the iPhone"). A card
//  asks what it is, and the page that shows it asks for each file its view loads. Nothing is kept once nobody looks at the chat. Of a project's list
//  (`PhoneLink.artifacts(of:)`) those seen last stay, so that it is whole when the person comes back to it.
//

import AereAgentKit
import Foundation
import Observation

public struct PhoneArtifactFile: Sendable {
    public let data: Data
    /// "text/html"
    public let type: String
    /// `RemoteArtifact.stamp` of the version it is from.
    public let stamp: String?
}

@MainActor @Observable
public final class PhoneArtifact: Identifiable {
    public nonisolated let id: UUID
    /// Or the project whose list has it.
    nonisolated let chat: UUID
    /// As that Mac last said. Nil: it hasn't yet.
    public private(set) var about: RemoteArtifact?
    /// The host thumbnail stamp that `about?.picture` belongs to (0: none / unknown).
    public private(set) var pictureStamp: Int = 0
    /// The person deleted it. (`about` is what it was.)
    public private(set) var isGone = false
    /// That Mac was asked and said nothing of it.
    public private(set) var isSilent = false

    @ObservationIgnored private weak var artifacts: PhoneArtifacts?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var looksAgain = false
    @ObservationIgnored private var knownListStamp: Int?
    @ObservationIgnored private var pictureGeneration = 0

    init(_ id: UUID, in chat: UUID, of artifacts: PhoneArtifacts) {
        self.id = id
        self.chat = chat
        self.artifacts = artifacts
    }

    /// Asks what it is by now.
    public func look() async {
        if let looking {
            // (What is on its way may be from before the change.)
            looksAgain = true
            return await looking.value
        }
        let task = Task {
            repeat {
                looksAgain = false
                await ask()
            } while looksAgain && !Task.isCancelled
            // (Here, not after the wait for it: who asks in between would wait for a look that is over.)
            looking = nil
        }
        looking = task
        await task.value
    }

    /// Keeps thumbnail state aligned with the host's latest project-list stamp, evicting stale v1 bytes immediately.
    public func syncListItem(_ item: RemoteArtifactItem) {
        let hadStamp = knownListStamp
        knownListStamp = item.picture
        if item.picture == 0 {
            if about?.picture != nil || pictureStamp != 0 || hadStamp != 0 {
                pictureGeneration += 1
                pictureStamp = 0
                if about?.picture != nil { about?.picture = nil }
            }
        } else if pictureStamp != item.picture && (hadStamp != item.picture || about?.picture != nil) {
            pictureGeneration += 1
            pictureStamp = 0
            if about?.picture != nil { about?.picture = nil }
        }
    }

    fileprivate func invalidateForRemoval() {
        pictureGeneration += 1
        knownListStamp = nil
        pictureStamp = 0
        if about?.picture != nil { about?.picture = nil }
    }

    private func ask() async {
        isSilent = false
        let generation = pictureGeneration
        let expectedStamp = knownListStamp
        let answer = await artifacts?.ask(RemoteArtifactAsk(id), in: chat)
        switch answer?.state {
        case .here:
            guard var reply = answer else { return }
            if generation != pictureGeneration {
                // List state changed or cleared while this response was in flight; drop stale reply and re-fetch.
                looksAgain = true
                return
            } else if let expectedStamp, expectedStamp == 0 {
                reply.picture = nil
                pictureStamp = 0
            } else {
                pictureStamp = reply.picture != nil ? (expectedStamp ?? pictureStamp) : 0
            }
            if about != reply { about = reply }
            isGone = false
        case .gone:
            pictureGeneration += 1
            pictureStamp = 0
            isGone = true
        case .missing, .later, nil: isSilent = true
        }
    }

    /// Nil: there is no such file, or the caller was cancelled. While that Mac can't be reached it waits, and goes on where it was.
    public func file(_ name: String, version: Int) async -> PhoneArtifactFile? {
        guard let artifacts else { return nil }
        let known = about?.version == version ? about?.stamp : about?.versions?.first { $0.version == version }?.stamp
        if let kept = artifacts.kept(name, of: id, version, known) { return kept }
        let isOwn = name.hasPrefix(".")
        var data = Data(), stamp: String?
        var generation = artifacts.ownGeneration
        while !Task.isCancelled {
            guard let answer = await artifacts.ask(RemoteArtifactAsk(id, part: .init(version: version, file: name, from: data.count)), in: chat), answer.state != .later else {
                try? await Task.sleep(for: .seconds(0.5 * artifacts.second))
                continue
            }
            // A host update came back while this was on its way: start over with the new build's bytes.
            if isOwn, generation != artifacts.ownGeneration {
                data = Data()
                stamp = nil
                generation = artifacts.ownGeneration
                continue
            }
            // The version was written again meanwhile (a design's).
            if !data.isEmpty, answer.stamp != stamp {
                data = Data()
                continue
            }
            stamp = answer.stamp
            guard let part = answer.part, part.from == data.count, part.total <= PhoneArtifacts.maxFileBytes, !part.data.isEmpty || part.total == data.count else { return nil }
            data.append(part.data)
            guard data.count >= part.total else { continue }
            let file = PhoneArtifactFile(data: data, type: part.type, stamp: stamp)
            artifacts.keep(file, name, of: id, version)
            return file
        }
        return nil
    }
}

/// Those of one Mac.
@MainActor
public final class PhoneArtifacts {
    private struct Key: Hashable {
        /// Nil: Aere's own, the same for all of them.
        var artifact: UUID?
        var version: Int
        var name: String
        /// Nil: an Aere there from before stamps, where a version never changes.
        var stamp: String?
        init(_ name: String, of artifact: UUID, _ version: Int, _ stamp: String?) {
            let isOwn = name == ArtifactRules.mermaidFile
            (self.artifact, self.version, self.name, self.stamp) = (isOwn ? nil : artifact, isOwn ? 0 : version, name, isOwn ? nil : stamp)
        }
    }

    private weak var link: PhoneLink?
    private var items: [UUID: [UUID: PhoneArtifact]] = [:]
    /// Those of the lists, the one seen last at the end.
    private var seen: [(id: UUID, project: UUID)] = []
    static let mostSeen = 80
    private var files: [(key: Key, file: PhoneArtifactFile)] = []
    /// So that what is said comes through.
    private let lane = PhoneMedia.Lane(4)

    static let maxFileBytes = 30 * 1024 * 1024
    /// Of the files that are kept, so that one that is opened again is there at once.
    static let maxBytes = 40 * 1024 * 1024

    init(_ link: PhoneLink) { self.link = link }

    public func item(_ id: UUID, in chat: UUID) -> PhoneArtifact {
        sees(id, in: chat)
        if let item = items[chat]?[id] { return item }
        let item = PhoneArtifact(id, in: chat, of: self)
        items[chat, default: [:]][id] = item
        return item
    }

    private func sees(_ id: UUID, in project: UUID) {
        guard link?.artifacts(of: project).contains(where: { $0.id == id }) == true else { return }
        seen.removeAll { $0.id == id && $0.project == project }
        seen.append((id, project))
        guard seen.count > Self.mostSeen else { return }
        let old = seen.removeFirst()
        items[old.project]?[old.id] = nil
    }

    /// What one that is shared is called.
    public nonisolated static func fileName(_ title: String, _ ending: String) -> String {
        let plain = String(title.map { "/:\\\n\r".contains($0) ? " " : $0 }.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return "\(plain.isEmpty ? "Artifact" : plain).\(ending)"
    }

    // MARK: From the link

    func changed(_ id: UUID) {
        for item in items.values.compactMap({ $0[id] }) { Task { await item.look() } }
    }

    /// A project's list is another one: what was seen of it is asked for again where it changed.
    func changed(in project: UUID, from old: [RemoteArtifactItem], to new: [RemoteArtifactItem]) {
        let had = Dictionary(old.map { ($0.id, $0) }) { $1 }, has = Dictionary(new.map { ($0.id, $0) }) { $1 }
        let changedIDs = Set(had.keys).union(has.keys).filter { had[$0] != has[$0] }
        for id in changedIDs {
            for item in items.values.compactMap({ $0[id] }) {
                if let next = has[id] { item.syncListItem(next) } else { item.invalidateForRemoval() }
                Task { await item.look() }
            }
        }
    }

    /// The line is back.
    func lookAgain(_ chat: UUID) { for item in (items[chat] ?? [:]).values { Task { await item.look() } } }

    /// After reconnecting, refreshes any tracked project-list artifact whose metadata or thumbnail is missing or stale.
    func lookAgainMissingThumbnails() {
        guard let link else { return }
        for (project, byID) in items {
            let list = Dictionary(link.artifacts(of: project).map { ($0.id, $0) }) { $1 }
            for (id, item) in byID {
                guard let entry = list[id] else { continue }
                item.syncListItem(entry)
                let needsPicture = entry.picture != 0 && item.pictureStamp != entry.picture
                if item.about == nil || needsPicture {
                    Task { await item.look() }
                }
            }
        }
    }

    /// Nobody looks at the chat any more.
    func leaves(_ chat: UUID) {
        forget(chat)
        items[chat] = nil
    }

    /// The chat was deleted: a page of it that is still open says so.
    func forget(_ chat: UUID) {
        guard let its = items[chat] else { return }
        files.removeAll { one in one.key.artifact.map { its[$0] != nil } ?? false }
    }

    /// Incremented whenever `forgetOwn()` drops host-built files, so in-flight fetches restart instead of caching stale bytes.
    private(set) var ownGeneration = 0

    /// Aere's own files (`.aere-…`) come from the host's build, not the artifact version: after it updates, ask it again.
    func forgetOwn() {
        ownGeneration += 1
        files.removeAll { $0.key.name.hasPrefix(".") }
    }

    var second: Double { link?.second ?? 1 }

    func ask(_ ask: RemoteArtifactAsk, in chat: UUID) async -> RemoteArtifact? { await lane.pass { await link?.artifact(ask, in: chat) } }

    // MARK: What is here

    fileprivate func kept(_ name: String, of artifact: UUID, _ version: Int, _ stamp: String?) -> PhoneArtifactFile? {
        let key = Key(name, of: artifact, version, stamp)
        return files.first { $0.key == key }?.file
    }

    fileprivate func keep(_ file: PhoneArtifactFile, _ name: String, of artifact: UUID, _ version: Int) {
        let key = Key(name, of: artifact, version, file.stamp)
        // (What the version was before is of no use.)
        files.removeAll { $0.key == key || ($0.key.artifact == key.artifact && $0.key.version == key.version && $0.key.stamp != key.stamp) }
        files.append((key, file))
        var bytes = files.reduce(0) { $0 + $1.file.data.count }
        while bytes > Self.maxBytes, files.count > 1 { bytes -= files.removeFirst().file.data.count }
    }
}

extension PhoneMedia.Lane {
    func pass<T>(_ work: () async -> T) async -> T {
        if places > 0 { places -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        let result = await work()
        if let next = waiting.popLast() { next.resume() } else { places += 1 }
        return result
    }
}
