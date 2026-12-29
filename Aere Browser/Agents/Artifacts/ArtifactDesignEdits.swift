//
//  ArtifactDesignEdits.swift
//  Aere Browser
//
//  What the person changes on a design's canvas (docs/features/designs.md), saved. All of one sitting is one version, "6 changes" by you: it
//  begins with the first change after somebody else's version, and ends when an agent saves, after ten minutes without a change, or when
//  the design is closed. An agent that draws a design frame by frame in one turn makes one version too.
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
        seen = [:]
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
            let payload = try await Task.detached(priority: .userInitiated) {
                let old = try ArtifactFiles.payload(of: id, version: latest.version, entry: latest.entry, storage: storage)
                return ArtifactPayload(files: ArtifactDesign.applying(change, base: base, to: old.files), entry: ArtifactDesign.file)
            }.value
            let isAlone = latest.sha256 == known
            let count = max(0, sitting?.steps ?? 0) + steps
            let done = try await AereArtifacts.updateNow(id, payload: payload, note: note(count), title: nil, summary: nil, by: .person(for: artifact),
                                                         into: sitting?.version, origin: isAlone ? view : nil)
            switch done {
            case .saved(_, let number):
                sittings[id] = Sitting(version: number, steps: count, last: now)
                guard let row = AereArtifacts.version(number, of: id) else { throw ArtifactRefusal(AereArtifacts.goneText(id)) }
                return (row, isAlone)
            case .unchanged:
                if sitting != nil { sittings[id]?.last = now }
                return (latest, isAlone)
            }
        }
    }

    // MARK: Agents

    /// The turn in which a chat last saved a design, and the version that made.
    private static var turns: [UUID: (chat: UUID, began: Date, version: Int)] = [:]
    /// What each chat has read or written of a design last: a change of the person's it hasn't seen is never replaced.
    private static var seen: [String: String] = [:]

    /// The version this turn of the chat's already made of the design (nil: none yet, or not a design).
    static func version(of artifact: AereArtifact, in chat: UUID, turn began: Date?) -> Int? {
        guard artifact.kind == .design, let turn = turns[artifact.id], turn.chat == chat, turn.began == began else { return nil }
        return turn.version
    }

    /// Its agent is at it in this very turn.
    static func isBeingDrawn(_ artifact: AereArtifact) -> Bool {
        guard artifact.kind == .design, let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == artifact.chatKey }), chat.isBusy else { return false }
        return version(of: artifact, in: artifact.chatKey, turn: chat.turnStartedAt) == artifact.latestVersion
    }

    /// A turn of `chat` ended: a design it drew in it is done, which a phone that shows it is told.
    static func turnEnded(_ chat: AgentPaneChat) {
        guard let began = chat.turnStartedAt else { return }
        for (id, turn) in turns where turn.chat == chat.projectKey && turn.began == began { RemoteHost.shared.artifactChanged(id) }
    }

    static func saved(_ artifact: AereArtifact, version: Int, by chat: UUID, turn began: Date?) {
        guard artifact.kind == .design else { return }
        if let began { turns[artifact.id] = (chat, began, version) }
        read(artifact, version: version, by: chat)
    }

    static func read(_ artifact: AereArtifact, version: Int, by chat: UUID) {
        guard artifact.kind == .design, let row = AereArtifacts.version(version, of: artifact.id) else { return }
        seen["\(artifact.id)|\(chat)"] = row.sha256
    }

    /// Why the chat can't replace the design's files now (nil: it can): the person changed it, and the agent hasn't looked since.
    static func unseen(_ artifact: AereArtifact, by chat: UUID) -> String? {
        guard artifact.kind == .design, let latest = AereArtifacts.version(artifact.latestVersion, of: artifact.id), latest.madeByAgent.isEmpty,
              seen["\(artifact.id)|\(chat)"] != latest.sha256 else { return nil }
        return "The person changed \(artifact.handle) themself (v\(latest.version): \(latest.note)). Read it again with read_artifact, then change it so that theirs stays."
    }
}
