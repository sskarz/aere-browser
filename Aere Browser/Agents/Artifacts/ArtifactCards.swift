//
//  ArtifactCards.swift
//  Aere Browser
//
//  (Agent experience PR C, 2026-12-15) The cards artifacts show as in a chat: "Making “Title”…" while create_artifact
//  runs, then the saved card (or why it was refused), a small card per update, and "a4 · Title was deleted" once the
//  person deleted it. This file is what isn't a view:
//
//  - `ArtifactCard`, what a card keeps (saved with a project chat's transcript);
//  - `ArtifactCardTicket`, one tool call's card: every way out of the call ends it, so no card is left being made;
//  - finding the agent's own line for that call (each harness names MCP tools its own way), which the card takes the
//    place of in "Used N tools" (`AgentPaneChat.showArtifactCard`);
//  - the coordinator's side: the same card "from t3", and one line in its thread-update note.
//
//  The row is `ArtifactCardRow`.
//

import AereAgentKit
import AppKit
import CryptoKit
import Foundation

/// What an artifact's card in a chat keeps. Deleted isn't a state of its own: the row asks `AereArtifacts`, so an Undo
/// brings the card back.
nonisolated struct ArtifactCard: Equatable, Codable, Sendable {
    enum State: String, Codable, Sendable { case making, saved, updated, refused }

    var state: State
    var artifact: UUID?
    /// "a4" (empty while it is made).
    var handle = ""
    var title: String
    var kind: ArtifactKind?
    var version = 0
    /// "t3" or "coordinator"; empty in a chat outside projects.
    var by = ""
    /// What changed (an update), or the sentence the agent got (refused).
    var note = ""
    /// The coordinator's card of something a thread made ("from t3").
    var isFromThread = false
    /// Refused because the storage is full: the card has Manage….
    var isStorageFull = false
    /// Decoded from another Mac's transcript (`RemoteIn.entry`): never consult local `AereArtifacts` for its state.
    var isRemote: Bool?

    /// "Page · v2 · by t3".
    var meta: String {
        var parts = [kind?.label ?? "Artifact"]
        if version > 0 { parts.append("v\(version)") }
        if !by.isEmpty { parts.append((isFromThread ? "from " : "by ") + by) }
        return parts.joined(separator: " · ")
    }

    /// What VoiceOver reads.
    func spoken(isGone: Bool) -> String {
        if isGone { return "\(handle), \(title) was deleted" }
        let who = by.isEmpty ? "" : (isFromThread ? ", from " : ", by ") + by
        return switch state {
        case .making: "Making \(title), \((kind?.label ?? "artifact").lowercased())\(who)"
        case .saved: "Artifact \(handle), \(title), \((kind?.label ?? "artifact").lowercased()), version \(version)\(who)"
        case .updated: "Updated artifact \(handle), \(title), to version \(version)\(who)" + (note.isEmpty ? "" : ". \(note)")
        case .refused: "Couldn't save \(title). \(note)"
        }
    }
}

/// The agent's own tool call a card stands for, as far as Aere's side of the call knows it.
nonisolated struct ArtifactToolCall: Equatable, Sendable {
    var tool: String
    /// Arguments that tell two calls of the same tool apart ("title", "artifact"), as the agent gave them.
    var hints: [String: String]
    var cardID: UUID
}

// MARK: - One call's card

/// The card of one create_artifact, update_artifact or edit_artifact call.
@MainActor
struct ArtifactCardTicket {
    private let chat: AgentPaneChat
    private let call: ArtifactToolCall
    private let card: ArtifactCard

    /// `card` shows now when it's being made; an update's shows only once it is saved or refused.
    init(_ chat: AgentPaneChat, tool: String, arguments: [String: Any], card: ArtifactCard) {
        self.chat = chat
        self.card = card
        var hints: [String: String] = [:]
        for key in ["title", "artifact"] { hints[key] = arguments[key] as? String }
        call = ArtifactToolCall(tool: tool, hints: hints, cardID: UUID())
        if card.state == .making { chat.showArtifactCard(card, for: call) }
    }

    /// `joins`: it went into a version that has its card in this turn already, which says so now.
    func saved(_ artifact: AereArtifact, version: Int, isUpdate: Bool, note: String, joins: Bool = false) {
        var card = card
        card.state = isUpdate ? .updated : .saved
        card.artifact = artifact.id
        card.handle = artifact.handle
        card.title = artifact.title
        card.kind = artifact.kind
        card.version = version
        card.note = isUpdate ? note : ""
        if joins, chat.refreshArtifactCard(card) { return }
        chat.showArtifactCard(card, for: call)
        ArtifactCards.tellCoordinator(chat, card)
    }

    func refused(_ why: String) {
        var card = card
        card.state = .refused
        card.note = why
        card.isStorageFull = why == AereArtifacts.storageFull
        chat.showArtifactCard(card, for: call)
    }
}

// MARK: - Rules

@MainActor
enum ArtifactCards {
    nonisolated static let makerTools: Set<String> = ["create_artifact", "update_artifact", "edit_artifact"]
    nonisolated static let interrupted = "It stopped before this was saved."

    // MARK: The agent's line for a call

    /// The artifact tool `call` is, when its whole name is that tool's, in any harness's form: "mcp__aere__create_artifact",
    /// "aere.create_artifact", "aere_create_artifact", "create_artifact (aere MCP Server)", "MCP Tool create_artifact",
    /// maybe with its arguments after it. Only ever used to hide a line Aere shows a card for; a command, edit or fetch
    /// is never taken for one.
    nonisolated static func tool(of call: AgentChatToolCall) -> String? {
        guard !["edit", "delete", "move", "fetch"].contains(call.kind.lowercased()) else { return nil }
        // (Cheap first) Every form names the tool, in the title or in the input: most calls stop here.
        guard call.title.range(of: "_artifact", options: .caseInsensitive) != nil
                || call.detail?.range(of: "_artifact", options: .caseInsensitive) != nil else { return nil }
        let title = call.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = toolPattern,
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let name = Range(match.range(at: 2), in: title) else {
            // A title in words, the name in the input ({"ServerName": "aere", "ToolName": "create_artifact", …}).
            guard let object = AgentPanePermissionText.strictJSONObject(call.detail ?? ""),
                  (object["ServerName"] as? String)?.hasPrefix("aere") == true,
                  let named = (object["ToolName"] as? String)?.lowercased(), makerTools.contains(named) else { return nil }
            return named
        }
        // Antigravity marks its MCP calls "execute": then only its own form counts, never a shell command of that name.
        if call.kind.lowercased() == "execute", match.range(at: 1).location == NSNotFound { return nil }
        return title[name].lowercased()
    }

    /// Compiled once: `tool(of:)` runs for every step near a waiting card on every streamed tool event.
    private nonisolated static let toolPattern = try? NSRegularExpression(
        pattern: #"^(?:run(?:ning)? )?(mcp tool:? )?(?:[a-z0-9_.:/-]*aere[a-z0-9_]*(?:__|[_.:/-]| ))?(create_artifact|update_artifact|edit_artifact)(?:\s*[({].*)?$"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// How well the agent's `call` fits `wanted`: nil it isn't that call, 1 it may be (its input doesn't say), 2 it is.
    nonisolated static func fit(_ call: AgentChatToolCall, _ wanted: ArtifactToolCall) -> Int? {
        guard tool(of: call) == wanted.tool else { return nil }
        let detail = call.detail ?? ""
        var input = AgentPanePermissionText.jsonObject(in: detail) ?? AgentPanePermissionText.jsonObject(in: call.title)
        if let wrapped = input?["Arguments"] {
            input = wrapped as? [String: Any] ?? (wrapped as? String).flatMap(AgentPanePermissionText.jsonObject(in:))
        }
        var isExact = false
        for (key, value) in wanted.hints {
            if let input {
                guard let given = input[key] as? String else { continue }
                if given != value { return nil }
                isExact = true
            } else if let json = try? JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]) {
                // The client cut a long input short, so it isn't JSON any more: the value as it was written.
                let text = String(decoding: json.dropFirst().dropLast(), as: UTF8.self)
                if detail.contains("\"\(key)\":\(text)") || detail.contains("\"\(key)\": \(text)") { isExact = true }
            }
        }
        return isExact ? 2 : 1
    }

    /// The card a finished create_artifact, update_artifact or edit_artifact call of a replayed chat had: what its
    /// result says ("Saved a4 · …", v2), if this chat (or one it carries on from) made it and it is still there.
    static func replayed(_ call: AgentChatToolCall, chat: AgentPaneChat) -> ArtifactCard? {
        guard let tool = tool(of: call), call.status == .completed, let output = call.output, let maker = ArtifactMCPTools.maker(of: chat),
              let found = output.range(of: #"Saved a[0-9]+ [^\n]{0,400}?v[0-9]+"#, options: .regularExpression) else { return nil }
        let words = String(output[found])
        let handle = String(words.dropFirst("Saved ".count).prefix { $0 != " " })
        guard let version = Int(words.reversed().prefix { $0.isNumber }.reversed().map(String.init).joined()),
              let artifact = AereArtifacts.artifact(named: handle, projectID: maker.projectID, profileID: maker.profileID),
              artifact.chatKey == maker.chatKey || (maker.projectID == nil && EarlierChats.has(chat.projectKey)) else { return nil }
        return ArtifactCard(state: tool == "create_artifact" ? .saved : .updated, artifact: artifact.id, handle: handle, title: artifact.title,
                            kind: artifact.kind, version: version, by: by(maker),
                            note: tool == "create_artifact" ? "" : AereArtifacts.version(version, of: artifact.id)?.note ?? "")
    }

    /// A card read back from disk that was still being made: the call behind it is long over.
    static func settled(_ card: ArtifactCard, chat: AgentPaneChat) -> ArtifactCard {
        guard card.state == .making else { return card }
        var card = card
        if let made = AereArtifacts.all.values.first(where: { $0.chatKey == chat.projectKey && $0.title == card.title }) {
            (card.state, card.artifact, card.handle, card.version) = (.saved, made.id, made.handle, 1)
        } else {
            (card.state, card.note) = (.refused, interrupted)
        }
        return card
    }

    static func by(_ maker: ArtifactMaker) -> String { maker.projectID == nil ? "" : maker.label }

    /// A chat outside projects is made anew each time it is reopened; its artifacts are found by the agent's own session
    /// instead, which stays the same.
    nonisolated static func chatKey(_ kind: AgentPaneAgentKind, sessionID: String) -> UUID {
        let hash = Array(SHA256.hash(data: Data("\(kind.rawValue)|\(sessionID)".utf8)).prefix(16))
        return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    // MARK: Opening

    /// (Tests) Whether the chat's window is the one in front.
    static var isWindowInFront: (AgentPaneChat) -> Bool = { ProjectInbox.isAppActive() && ($0.homeWindow?.window?.isKeyWindow ?? false) }

    /// `open: true` shows the viewer only when the person is looking at this chat and it fills the window. Beside a page,
    /// or with another tab, chat or app in front, opening it would take them away from that: the card has Open.
    /// `byItself` (a new design; nobody asked for it to open): only beside the chat, and not over an artifact that is open already.
    static func open(_ id: UUID, from chat: AgentPaneChat, byItself: Bool = false) -> Bool {
        guard chat.isOnScreen(), isWindowInFront(chat), let window = chat.homeWindow, window.isShowingAgentChat else { return false }
        // (2026-12-16, review) A thread is open in the project's panel: the viewer would take its place, mid-sentence.
        guard window.agentPaneController.threadPane?.isChatInView != true else { return false }
        if byItself, !window.showsArtifactsBesideChat || window.artifactViewer != nil { return false }
        window.openArtifact(id)
        return true
    }

    // MARK: The coordinator

    /// A thread made or changed an artifact: the same card in the coordinator chat (kept while there is none), and one
    /// line in its next thread-update note.
    static func tellCoordinator(_ chat: AgentPaneChat, _ card: ArtifactCard) {
        guard let project = chat.projectSpaceID, !chat.isCoordinator else { return }
        var card = card
        card.isFromThread = true
        ProjectInbox.postArtifact(card, in: project)
        ProjectInbox.tellCoordinator(artifact: noteLine(card), in: project)
        ProjectInbox.noteAway(project, .artifact, thread: chat)
    }

    /// "- t3 made a4 · Pricing page (page, v1)". The title is the thread's words: one line, and the note goes inside
    /// the untrusted fence.
    nonisolated static func noteLine(_ card: ArtifactCard) -> String {
        let title = AgentAttentionCaption.singleLine(card.title, limit: ArtifactLimits.titleCharacters)
        return "- \(card.by) \(card.state == .updated ? "updated" : "made") \(card.handle) · \(title) (\(card.kind?.rawValue ?? "artifact"), v\(card.version))"
    }
}
