//
//  ArtifactDesignComments.swift
//  Aere Browser
//
//  Comments on a design (docs/features/designs.md): one pin on a frame or a part of it, one message to the chat beside the design, and what
//  its agent said to it on the same pin, until the person resolves it. The answer is read from the chat, so every agent gives one without a
//  tool of its own, also to a question it answers without changing anything.
//

import AereAgentKit
import Foundation

/// Where on a design a comment is, and what became of it (`ArtifactCommentAnchor.design`).
nonisolated struct ArtifactDesignPlace: Codable, Equatable, Sendable {
    /// The frame's id.
    var frame: String
    var frameName: String?
    var file: String?
    /// "Button on Checkout".
    var name: String
    var kind: String?
    var words: String?
    var selector: String?
    /// Where in the part, and where in the frame (that is where the pin stands once the part is gone): 0…1 across and down.
    var at: [Double]
    var on: [Double]
    var answer: String?
    var by: String?
    /// Why it has to be sent again.
    var problem: String?

    /// From a phone.
    init?(_ part: RemoteDesignPart) {
        var told = part.told
        (told["at"], told["on"]) = (part.at, part.on)
        self.init(told)
    }

    /// `it.draft` in canvas-hands.js.
    init?(_ told: [String: Any]) {
        func text(_ key: String, _ most: Int = 200) -> String? {
            (told[key] as? String).map { AgentAttentionCaption.singleLine($0, limit: most) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let frame = text("frame", 80), let name = text("name", 80) else { return nil }
        self.frame = frame
        self.name = name
        (frameName, file, kind, words, selector) = (text("frameName", 80), text("file"), text("kind", 40), text("words"), text("selector", 400))
        at = ArtifactCommentAnchor.numbers(told["at"], count: 2, within: 0...1) ?? [0.5, 0.5]
        on = ArtifactCommentAnchor.numbers(told["on"], count: 2, within: 0...1) ?? [0.5, 0.5]
    }

    /// As the canvas tells what is picked.
    var told: [String: Any] {
        ["name": name, "frame": frame, "frameName": frameName, "file": file, "kind": kind, "words": words, "selector": selector].compactMapValues { $0 }
    }
}

nonisolated extension RemoteDesignPart {
    /// As the canvas here tells it.
    var told: [String: Any] {
        ["name": name, "frame": frame, "frameName": frameName, "file": file, "kind": kind, "words": words, "selector": selector].compactMapValues { $0 }
    }
}

@MainActor
enum ArtifactDesignComments {
    /// Sent and not answered yet: the chat, and in it the comments with their artifact and the message's words.
    private static var waiting: [UUID: [UUID: (artifact: UUID, text: String, before: Int)]] = [:]
    static let answerCharacters = 600

    static func resetForTests() { waiting = [:] }

    enum AddOutcome: Equatable {
        case added(ArtifactComment)
        case full
        case empty
        case notLoaded
    }

    /// Waits for persisted comments to finish loading before allocating a number, so a new design comment
    /// never reuses a persisted `.done` number during a delayed or failed store read.
    static func addLoaded(_ place: ArtifactDesignPlace, _ text: String, to artifact: AereArtifact, version: Int) async -> AddOutcome {
        await ArtifactComments.load(artifact.id)?.value
        guard ArtifactComments.isReady(artifact.id) else { return .notLoaded }
        guard ArtifactComments.open(artifact.id).count < ArtifactComments.most else { return .full }
        guard let added = add(place, text, to: artifact, version: version) else { return .empty }
        return .added(added)
    }

    /// Nil: there are too many, or it says nothing.
    static func add(_ place: ArtifactDesignPlace, _ text: String, to artifact: AereArtifact, version: Int) -> ArtifactComment? {
        let open = ArtifactComments.open(artifact.id)
        guard open.count < ArtifactComments.most else { return nil }
        var anchor = ArtifactCommentAnchor()
        anchor.design = place
        let number = ArtifactComments.nextNumber(artifact.id)
        anchor.number = number
        let comment = ArtifactComments.add(anchor, body: text, to: artifact.id, version: version)
        if comment != nil { ArtifactComments.recordNumber(number, of: artifact.id) }
        return comment
    }

    /// As `it.comments` in canvas.js takes them.
    static func shown(_ artifact: UUID) -> [RemoteDesignComment] {
        ArtifactComments.open(artifact).compactMap { comment in
            guard let place = comment.anchor.design else { return nil }
            return RemoteDesignComment(id: comment.id, number: comment.anchor.number ?? 1, state: comment.state == .draft ? "open" : place.answer == nil ? "sent" : "answered",
                                       text: comment.body, frame: place.frame, selector: place.selector, at: place.at, on: place.on, answer: place.answer, by: place.by,
                                       problem: place.problem)
        }
    }

    /// The same for JavaScript.
    static func told(_ artifact: UUID) -> [Any] {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(shown(artifact)))) as? [Any] ?? []
    }

    /// "Comment 3 on a7: make it red"
    static func message(_ comment: ArtifactComment, on artifact: AereArtifact) -> String {
        "Comment \(comment.anchor.number ?? 1) on \(artifact.handle): \(comment.body)"
    }

    static func send(_ id: UUID, of artifact: AereArtifact, pane: AgentPaneController, fromAfar: Bool = false) {
        guard let comment = ArtifactComments.comment(id, of: artifact.id), comment.state == .draft, let place = comment.anchor.design else { return }
        let text = message(comment, on: artifact)
        ArtifactComments.change(id, of: artifact.id) {
            $0.state = .sent
            $0.anchor.sentAt = Date()
            $0.anchor.design?.problem = nil
        }
        Task { @MainActor in
            let why = await ArtifactCommentSending.say(text, about: AgentPanePickedPart(place.told, of: artifact), of: artifact, pane: pane, fromAfar: fromAfar) { chat in
                expect(id, of: artifact.id, as: text, in: chat)
            }
            if let why { comeBack(id, of: artifact.id, why) }
        }
    }

    /// The comment goes to `chat` as `text`: what the chat says to that is its answer. (It may have been sent there before.)
    static func expect(_ id: UUID, of artifact: UUID, as text: String, in chat: AgentPaneChat) {
        waiting[chat.projectKey, default: [:]][id] = (artifact, text, rows(text, in: chat.entries).count)
        ArtifactComments.change(id, of: artifact) { $0.anchor.to = chat.projectKey }
    }

    private static func comeBack(_ id: UUID, of artifact: UUID, _ why: String) {
        forget(id)
        ArtifactComments.change(id, of: artifact) {
            guard $0.state == .sent, $0.anchor.design?.answer == nil else { return }
            $0.comeBack()
            $0.anchor.design?.problem = why
        }
    }

    static func forget(_ id: UUID) {
        for key in waiting.keys { waiting[key]?[id] = nil }
        waiting = waiting.filter { !$0.value.isEmpty }
    }

    /// A turn of `chat` ended, or the chat did: what it was sent has its answer, or didn't get one.
    static func turnEnded(_ chat: AgentPaneChat) {
        guard let sent = waiting[chat.projectKey] else { return }
        let agent = chat.choice.displayName
        for (id, comment) in sent {
            switch outcome(of: comment.text, in: chat.entries, queued: chat.personQueue.items.map(\.text), before: comment.before) {
            case .answered(let answer):
                forget(id)
                ArtifactComments.change(id, of: comment.artifact) {
                    $0.anchor.design?.answer = answer
                    $0.anchor.design?.by = agent
                }
            case .waits where !chat.hasFailed && chat.phase != .closed: break
            // (Its agent was asleep, and first had to hear what was said before.)
            case .unanswered where chat.hasMessageWaiting && !chat.hasFailed && chat.phase != .closed: break
            case .waits, .unanswered: comeBack(id, of: comment.artifact, "\(agent) stopped before it answered.")
            // (Taken back into the message box, or the chat couldn't start.)
            case .gone: comeBack(id, of: comment.artifact, "\(agent) didn’t get it.")
            }
        }
    }

    enum Outcome: Equatable { case answered(String), unanswered, waits, gone }

    /// What a chat has to `message`: the last the agent said to it before the person wrote again, else the last it said after it. One it
    /// read while it worked stands below what it said meanwhile, so that is its answer.
    /// `before`: as many rows said the same when it was sent; they are no news.
    static func outcome(of message: String, in entries: [AgentPaneEntry], queued: [String], before: Int = 0) -> Outcome {
        func said(_ rows: ArraySlice<AgentPaneEntry>) -> String? {
            for entry in rows.reversed() { if case .agent(let text) = entry.kind, let answer = answer(text) { return answer } }
            return nil
        }
        func isPersons(_ entry: AgentPaneEntry) -> Bool { if case .user = entry.kind { true } else { false } }
        let asked = rows(message, in: entries)
        guard asked.count > before, let row = asked.last else {
            return queued.contains { $0.contains(message) } ? .waits : .gone
        }
        let after = entries[(row + 1)...]
        if let answer = said(after.prefix { !isPersons($0) }) ?? said(after) { return .answered(answer) }
        // Nothing below it. A turn that failed says why there.
        if after.contains(where: { if case .notice(_, true) = $0.kind { true } else { false } }) { return .unanswered }
        // (Read with a step of the turn that ended: only then does an answer stand right above it.)
        let above = entries[..<row], start = above.lastIndex(where: { !isPersons($0) }) ?? 0
        if case .agent(let text)? = above.isEmpty ? nil : above[start].kind, start > 0, let answer = answer(text), after.isEmpty { return .answered(answer) }
        return .unanswered
    }

    private static func rows(_ message: String, in entries: [AgentPaneEntry]) -> [Int] {
        entries.indices.filter { if case .user(let text, _) = entries[$0].kind { text.contains(message) } else { false } }
    }

    /// Its first paragraph, without Markdown's marks.
    static func answer(_ text: String) -> String? {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n").first ?? ""
        let plain = first.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        let line = AgentAttentionCaption.singleLine(plain, limit: answerCharacters)
        return line.isEmpty ? nil : line
    }
}
