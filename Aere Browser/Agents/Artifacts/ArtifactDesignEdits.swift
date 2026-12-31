//
//  ArtifactDesignEdits.swift
//  Aere Browser
//
//  What the person changes on a design's canvas (docs/features/designs.md), saved. All of one sitting is one version, "6 changes" by you: it
//  begins with the first change after somebody else's version, and ends when an agent saves, after ten minutes without a change, or when
//  the design is closed. An agent that draws a design frame by frame in one turn makes one version too.
//  What the person types in a doc is saved the same way: its Markdown is the change's `design`.
//

import AereAgentKit
import Foundation

@MainActor
enum ArtifactDesignEdits {
    /// Without a change for this long, the next one begins a new version.
    static var sittingEnds: TimeInterval = 10 * 60

    private struct Sitting {
        var version: Int
        var steps: Int
        var last: Date
    }

    private static var sittings: [UUID: Sitting] = [:]

    static func resetForTests() {
        sittings = [:]
        turns = [:]
        persons = [:]
        seen = [:]
        readRanges = [:]
        sittingEnds = 10 * 60
    }

    /// The person closed the design: what they change next is a new version.
    static func endSitting(_ id: UUID) { sittings[id] = nil }

    static func note(_ steps: Int) -> String { steps <= 1 ? "1 change" : "\(steps) changes" }

    /// Saves what changed on a canvas. `base` is the design.json it was showing, `known` the sha of the version it was showing, `steps` how many
    /// changes it is (an undo takes one off). `isAlone`: nobody else saved since, so that canvas shows what is stored now.
    static func save(_ id: UUID, _ change: ArtifactDesign.Change, steps: Int, base: Data?, known: String,
                     from view: AnyObject) async throws -> (version: AereArtifactVersion, isAlone: Bool) {
        try await AereArtifacts.serially(id) {
            guard let artifact = AereArtifacts.artifact(id) else { throw ArtifactRefusal(AereArtifacts.goneText(id)) }
            guard let latest = AereArtifacts.version(artifact.latestVersion, of: id) else { throw ArtifactRefusal("\(artifact.handle)'s files are missing.") }
            let now = Date()
            let sitting = sittings[id].flatMap { $0.version == latest.version && now.timeIntervalSince($0.last) < sittingEnds ? $0 : nil }
            let storage = AereArtifacts.storage
            await learn(id)
            let isDoc = artifact.kind == .doc
            let (payload, changed) = try await Task.detached(priority: .userInitiated) {
                let old = try ArtifactFiles.payload(of: id, version: latest.version, entry: latest.entry, storage: storage)
                let files = isDoc ? typed(change.design, base: base, in: old) : ArtifactDesign.applying(change, base: base, to: old.files)
                let entry = artifact.kind.isDesign ? ArtifactDesign.file : latest.entry
                return (ArtifactPayload(files: files, entry: entry), different(old.files, files))
            }.value
            let isAlone = latest.sha256 == known
            let count = max(0, sitting?.steps ?? 0) + steps
            let done = try await AereArtifacts.updateNow(id, payload: payload, note: note(count), title: nil, summary: nil, by: .person(for: artifact),
                                                         into: sitting?.version, origin: isAlone ? view : nil)
            switch done {
            case .saved(_, let number):
                sittings[id] = Sitting(version: number, steps: count, last: now)
                changedByPerson(changed, of: id, version: number)
                guard let row = AereArtifacts.version(number, of: id) else { throw ArtifactRefusal(AereArtifacts.goneText(id)) }
                return (row, isAlone)
            case .unchanged:
                if sitting != nil { sittings[id]?.last = now }
                return (latest, isAlone)
            }
        }
    }

    /// A doc's files with what the person typed, and what was saved by somebody else since `base`.
    private nonisolated static func typed(_ text: Data, base: Data?, in old: ArtifactPayload) -> [String: Data] {
        var files = old.files
        func words(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
        files[old.entry] = if let base, let theirs = files[old.entry], theirs != base { Data(ArtifactDoc.merged(base: words(base), mine: words(text), theirs: words(theirs)).utf8) } else { text }
        return files
    }

    // MARK: Agents

    /// The turn in which a chat last saved a design, and the version that made.
    private static var turns: [UUID: (chat: UUID, began: Date, version: Int)] = [:]

    /// The version this turn of the chat's already made of the design (nil: none yet, or not a design).
    static func version(of artifact: AereArtifact, in chat: UUID, turn began: Date?) -> Int? {
        guard artifact.kind.usesCanvas, let turn = turns[artifact.id], turn.chat == chat, turn.began == began else { return nil }
        return turn.version
    }

    /// Its agent is at it in this very turn.
    static func isBeingDrawn(_ artifact: AereArtifact) -> Bool {
        guard artifact.kind.usesCanvas, let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == artifact.chatKey }), chat.isBusy else { return false }
        return version(of: artifact, in: artifact.chatKey, turn: chat.turnStartedAt) == artifact.latestVersion
    }

    /// A turn of `chat` ended: a design it drew in it is done, which a phone that shows it is told.
    static func turnEnded(_ chat: AgentPaneChat) {
        guard let began = chat.turnStartedAt else { return }
        for (id, turn) in turns where turn.chat == chat.projectKey && turn.began == began { RemoteHost.shared.artifactChanged(id) }
    }

    static func saved(_ artifact: AereArtifact, version: Int, by chat: UUID, turn began: Date?) {
        guard artifact.kind.usesCanvas else { return }
        if let began { turns[artifact.id] = (chat, began, version) }
    }

    // MARK: The person's changes an agent hasn't seen

    /// The files the person changed last, each with a count that goes up, and the newest version of theirs that is in it.
    private static var persons: [UUID: (version: Int, files: [String: Int], count: Int)] = [:]
    /// What each chat has read of those: the count of a file it has seen.
    private static var seen: [String: [String: Int]] = [:]
    /// Merged character ranges read per `artifact|chat|file`, keyed by version, version digest, exact file SHA-256,
    /// person-change revision, and character count so same-turn coalesced overwrites never combine across contents.
    private static var readRanges: [String: (version: Int, versionSHA: String, fileSHA: String, change: Int, total: Int, ranges: [Range<Int>])] = [:]

    private static func changedByPerson(_ files: [String], of id: UUID, version: Int) {
        var known = persons[id] ?? (version: 0, files: [:], count: 0)
        known.count += 1
        for file in files { known.files[file] = known.count }
        known.version = max(known.version, version)
        persons[id] = known
    }

    private nonisolated static func different(_ old: [String: Data], _ new: [String: Data]) -> [String] {
        Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
    }

    /// Versions of the person's that weren't saved here: from before Aere started, or an older one made the newest.
    private static func learn(_ id: UUID) async {
        let rows = AereArtifacts.versions(of: id).sorted { $0.version < $1.version }, known = persons[id]?.version ?? 0
        guard let newest = rows.lastIndex(where: { $0.madeByAgent.isEmpty }), rows[newest].version > known else { return }
        var first = newest
        while first > 0, rows[first - 1].madeByAgent.isEmpty, rows[first - 1].version > known { first -= 1 }
        let (last, before, storage) = (rows[newest], first > 0 ? rows[first - 1] : nil, AereArtifacts.storage)
        let changed = await Task.detached(priority: .userInitiated) {
            func files(_ row: AereArtifactVersion?) -> [String: Data] {
                row.flatMap { try? ArtifactFiles.payload(of: id, version: $0.version, entry: $0.entry, storage: storage).files } ?? [:]
            }
            return different(files(before), files(last))
        }.value
        guard (persons[id]?.version ?? 0) < last.version else { return }
        changedByPerson(changed, of: id, version: last.version)
    }

    /// Captures the person-change revision and manifest digest for `file` before a disk read so concurrent edits
    /// cannot be falsely marked seen.
    static func revision(of artifact: AereArtifact, version: Int, file: String) async -> (change: Int, versionSHA: String)? {
        guard artifact.kind.isTypedIn, version == AereArtifacts.artifact(artifact.id)?.latestVersion else { return nil }
        await learn(artifact.id)
        guard let versionSHA = AereArtifacts.version(version, of: artifact.id)?.sha256 else { return nil }
        return (persons[artifact.id]?.files[file] ?? 0, versionSHA)
    }

    /// Records that `chat` read character slice `offset..<end` of `total` in `file` (digest `fileSHA`) at `version`.
    /// Marks `file` seen as soon as merged slices of the exact same saved revision cover `0..<total`, revalidating
    /// revision and version digest after any suspension so stale reads never overwrite newer seen counters.
    static func recordRead(_ artifact: AereArtifact, version: Int, file: String, fileSHA: String,
                           offset: Int, end: Int, total: Int,
                           expectedRevision: (change: Int, versionSHA: String)?, by chat: UUID) async {
        guard artifact.kind.isTypedIn, version == AereArtifacts.artifact(artifact.id)?.latestVersion else { return }
        let (id, storage) = (artifact.id, AereArtifacts.storage)
        await learn(id)
        guard let known = persons[id],
              version == AereArtifacts.artifact(id)?.latestVersion,
              let currentVersionSHA = AereArtifacts.version(version, of: id)?.sha256 else { return }
        let currentRevision = known.files[file] ?? 0
        if let expectedRevision {
            guard currentRevision == expectedRevision.change, currentVersionSHA == expectedRevision.versionSHA else { return }
        }
        let clampedStart = max(0, min(offset, total))
        let clampedEnd = max(clampedStart, min(end, total))
        let key = "\(id)|\(chat)|\(file)"
        var merged: [Range<Int>]
        if let existing = readRanges[key],
           existing.version == version,
           existing.versionSHA == currentVersionSHA,
           existing.fileSHA == fileSHA,
           existing.change == currentRevision,
           existing.total == total {
            merged = mergeRanges(existing.ranges + (clampedStart < clampedEnd ? [clampedStart..<clampedEnd] : []))
        } else {
            merged = clampedStart < clampedEnd ? [clampedStart..<clampedEnd] : []
        }
        readRanges[key] = (version, currentVersionSHA, fileSHA, currentRevision, total, merged)
        let isCovered = total == 0 || (merged.count == 1 && merged[0] == 0..<total)
        guard isCovered else { return }
        let capturedFiles = known.files
        var files = [file]
        if file == ArtifactDesign.file {
            let there = Set(await Task.detached { ArtifactFiles.list(id, version: version, storage: storage).map(\.path) }.value)
            guard version == AereArtifacts.artifact(id)?.latestVersion,
                  AereArtifacts.version(version, of: id)?.sha256 == currentVersionSHA else { return }
            files += capturedFiles.keys.filter { !there.contains($0) }
        }
        let seenKey = "\(id)|\(chat)"
        for covered in files {
            guard let rev = capturedFiles[covered], (persons[id]?.files[covered] ?? 0) == rev else { continue }
            if (seen[seenKey]?[covered] ?? 0) < rev {
                seen[seenKey, default: [:]][covered] = rev
            }
        }
    }

    /// Merges overlapping or adjacent integer ranges into sorted disjoint ranges.
    nonisolated static func mergeRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
        let sorted = ranges.filter { $0.lowerBound < $0.upperBound }.sorted { $0.lowerBound < $1.lowerBound }
        var out: [Range<Int>] = []
        for range in sorted {
            if let last = out.last, range.lowerBound <= last.upperBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    /// The chat reads `file` of the design. (Before the file itself is: a change that comes in between counts as not seen.) Its design.json also
    /// says which pages are gone. A file that `read_artifact` cuts isn't seen: the person's words may be in the rest.
    static func read(_ artifact: AereArtifact, version: Int, file: String, by chat: UUID) async {
        guard artifact.kind.isTypedIn, version == AereArtifacts.artifact(artifact.id)?.latestVersion else { return }
        let (id, storage) = (artifact.id, AereArtifacts.storage)
        await learn(id)
        guard let known = persons[id] else { return }
        guard await cut([file], of: id, version: version, storage: storage).isEmpty else { return }
        var files = [file]
        if file == ArtifactDesign.file {
            let there = Set(await Task.detached { ArtifactFiles.list(id, version: version, storage: storage).map(\.path) }.value)
            files += known.files.keys.filter { !there.contains($0) }
        }
        for file in files { seen["\(id)|\(chat)", default: [:]][file] = known.files[file] }
    }

    /// Which of the files are longer than an answer of `read_artifact`.
    private static func cut(_ files: [String], of id: UUID, version: Int, storage: URL) async -> [String] {
        await Task.detached {
            files.filter { file in
                guard let data = ArtifactFiles.data(id, version: version, file: file, storage: storage), data.count > ArtifactLimits.readCharacters else { return false }
                return (String(data: data, encoding: .utf8)?.count ?? 0) > ArtifactLimits.readCharacters
            }
        }.value
    }

    /// Why the chat can't replace `file` of the design now, or all of it (nil; `isPage`: its only page). Nil: it can. The person changed it, and the agent hasn't looked since.
    /// (Within `AereArtifacts.serially`: nothing of the person's lands after it.)
    static func unseen(_ artifact: AereArtifact, file: String? = nil, isPage: Bool = false, by chat: UUID) async -> String? {
        guard artifact.kind.isTypedIn else { return nil }
        await learn(artifact.id)
        guard let known = persons[artifact.id] else { return nil }
        let had = seen["\(artifact.id)|\(chat)"] ?? [:]
        // (A doc is its text: a picture beside it isn't read.)
        let file = artifact.kind == .doc ? AereArtifacts.version(artifact.latestVersion, of: artifact.id)?.entry : file
        let new = known.files.filter { (had[$0.key] ?? 0) < $0.value && (file ?? $0.key) == $0.key && !(isPage && file == nil && $0.key == ArtifactDesign.file) }.keys.sorted()
        guard !new.isEmpty else { return nil }
        let long = await cut(new, of: artifact.id, version: artifact.latestVersion, storage: AereArtifacts.storage)
        if artifact.kind == .doc {
            return "The person changed \(artifact.handle). " + (long.isEmpty ? "Read it again with read_artifact." : "It is too long to be read whole, but edit_artifact can change it.")
        }
        let what = "The person changed \(new.prefix(12).joined(separator: ", ")) in \(artifact.handle)."
        if long.isEmpty { return "\(what) Read \(new.count == 1 ? "it" : "each of them") again with read_artifact and file (design.json says which pages are gone)." }
        let rest = new.filter { !long.contains($0) }.prefix(12).joined(separator: ", ")
        return what + (rest.isEmpty ? "" : " Read again with read_artifact and file: \(rest).")
            + " Too long to be read whole, but edit_artifact can change: \(long.prefix(12).joined(separator: ", "))."
    }
}
