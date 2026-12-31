//
//  RemoteMapping.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) Between the app's chat types and the wire's (`RemoteWire`, docs/features/
//  your-machines.md). Out: only what the person's own screen would show. A coordinator's private note to a thread, folder
//  paths of a project and files stay on this Mac (a phone may ask for the pictures a chat shows: `RemoteHostMedia`). In: the same types the transcript and the cards already draw, so another
//  Mac's chat looks like one here.
//

import AereAgentKit
import Foundation

// MARK: - Out (the Mac the project lives on)

@MainActor
enum RemoteOut {
    static func entry(_ entry: AgentPaneEntry) -> RemoteEntry {
        switch entry.kind {
        case .user(let text, let context):
            var out = RemoteEntry(id: entry.id, kind: "user", text: text)
            out.context = context
            out.from = entry.from
            out.replyTo = entry.replyTo
            if entry.replyTo != nil { out.hasReplyEnvelope = entry.hasWireEnvelope }
            if entry.foldsAnswer { out.foldsAnswer = true }
            if !entry.attachments.isEmpty {
                out.files = entry.attachments.map(\.name)
                out.media = RemoteHostMedia.names(of: entry.attachments)
            }
            return out
        case .agent(let text):
            var out = RemoteEntry(id: entry.id, kind: "agent", text: text)
            if entry.isStreaming { out.isStreaming = true }
            if entry.isOnCard { out.isOnCard = true }
            return out
        case .activity(let activity):
            var out = RemoteEntry(id: entry.id, kind: "activity", text: activity.summary)
            out.activity = RemoteActivity(tools: activity.tools.map(step), dropped: activity.droppedTools, thought: activity.thought,
                                          // A thought that goes on is counted there; sent every second it would never be quiet.
                                          thoughtSeconds: activity.thoughtEnded == nil ? nil : activity.thoughtSeconds,
                                          isRunning: activity.isRunning)
            // The running line's seconds change by themselves: it is made there from the parts.
            if activity.isRunning { out.text = "" }
            return out
        case .notice(let text, let isProblem):
            var out = RemoteEntry(id: entry.id, kind: "notice", text: text)
            if isProblem { out.isProblem = true }
            return out
        case .card(let card):
            var out = RemoteEntry(id: entry.id, kind: "card", text: words(of: card))
            out.card = (try? encoder.encode(card)).flatMap { String(data: $0, encoding: .utf8) }
            return out
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // The same card is always the same text: a change is found by comparing.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// A card in words, for an Aere that can't draw this kind yet.
    static func words(of card: AgentPaneCard) -> String {
        switch card.kind {
        case .threadStarted(_, let label, _, let title): "Started \(label.isEmpty ? "a thread" : label) · \(title)"
        case .asked(_, let name, let text): "Wrote to \(name): \(text)"
        case .forwarded(_, let name): "Forwarded your message to \(name)"
        case .reportedBack: "Reported back"
        case .report(_, let from, let text): "\(from): \(text)"
        case .permission(_, let title, _, let tool, _, _, let answer): "\(title) asks: \(tool)" + (answer.map { " · \($0)" } ?? "")
        case .plan(let items): "Plan: " + items.map(\.title).joined(separator: ", ")
        case .ended(_, let from, let text, let how): "\(how) · \(from): \(text)"
        case .away(let summary): summary.text
        case .catchUp(let lines, _): lines.joined(separator: "\n")
        case .question(_, let title, _, let question, let answer): "\(title) asks: \(question.text)" + (answer.map { " · \($0)" } ?? "")
        case .artifact(let artifact):
            switch artifact.state {
            case .making: "Making \(artifact.title)"
            case .saved: "Made \(artifact.title)"
            case .updated: "Updated \(artifact.title)"
            case .refused: "Couldn\u{2019}t save \(artifact.title). \(artifact.note)"
            }
        case .projectServers(_, let servers, _): "This folder's MCP servers: " + servers.map(\.shownName).joined(separator: ", ")
        case .answered(_, let answers): answers.map { "\($0.topic): \($0.line)" }.joined(separator: "\n")
        case .projectChange(_, _, let words, _): words
        }
    }

    /// One of a chat's steps, with the words this Mac's own chat has for it.
    static func step(_ call: AgentChatToolCall) -> RemoteTool {
        var tool = Self.tool(call)
        // (A plan has words of its own there.)
        guard call.plan == nil else { return tool }
        // While somebody looks at a chat, all of its steps go through here many times a second.
        var hasher = Hasher()
        for part in [call.title, call.kind, call.status.rawValue, call.permission?.rawValue, call.summary, call.detail, tool.words] { hasher.combine(part) }
        hasher.combine(call.paths)
        hasher.combine(call.wasStopped)
        hasher.combine(call.isHelper)
        for change in call.diffs { hasher.combine(change.path) }
        let key = hasher.finalize()
        if let known = lines[key] {
            tool.line = known
        } else {
            let line = AgentPanePermissionText.stepLine(call).map { "Aere: " + AgentAttentionCaption.singleLine($0, limit: 160) } ?? AgentPaneToolText.line(for: call)
            if lines.count >= 20_000 { lines = [:] }
            lines[key] = line
            tool.line = line
        }
        return tool
    }
    /// By what they are made of.
    private static var lines: [Int: String] = [:]

    static func tool(_ call: AgentChatToolCall) -> RemoteTool {
        var tool = RemoteTool(id: call.id, title: call.title, kind: call.kind, status: call.status.rawValue)
        tool.permission = call.permission?.rawValue
        tool.detail = call.detail
        tool.output = call.output
        tool.summary = call.summary
        tool.plan = call.plan
        tool.words = ProjectToolNames.words(for: call)
        tool.said = AgentPanePermissionText.stepWords(call)
        tool.take(began: call.began, ended: call.ended)
        if call.wasStopped { tool.stopped = true }
        if call.isHelper { tool.isAgent = true }
        tool.helper = call.helper
        if !call.paths.isEmpty { tool.paths = call.paths }
        tool.media = RemoteHostMedia.names(of: call)
        if !call.diffs.isEmpty { tool.changes = call.diffs.map { .init(path: $0.path, old: $0.oldText, new: $0.newText, isPatch: $0.isPatch ? true : nil) } }
        return tool
    }

    static func ask(_ request: AgentChatPermissionRequest, holdsTurn: Bool = true, folder: String? = nil, offersAlways: Bool = false) -> RemoteAsk {
        var ask = RemoteAsk(id: request.id, tool: tool(request.toolCall), options: request.options.map { .init(id: $0.id, name: $0.name, kind: $0.kind) },
                            question: request.question, form: request.form)
        if !holdsTurn { ask.holdsTurn = false }
        if request.isHeld { ask.isHeld = true }
        if offersAlways { ask.offersAlways = true }
        ask.machine = request.machine
        ask.tool.input = request.toolCall.input
        if RemoteAskText.isHere(ask.tool.input ?? ask.tool.detail, folder: folder) { ask.isHere = true }
        if request.toolCall.isInputCut || request.toolCall.areChangesCut { ask.tool.isCut = true }
        ask.tool.putPlanInDetail()
        return ask
    }

    static func status(_ kind: AgentPaneChatStatus.Kind) -> String { kind == .needsYou ? "needsYou" : kind.rawValue }

    static func icon(_ icon: ProjectIcon) -> String? {
        let stored = icon.stored
        // A picture is at most 128 points (`ProjectIcon.maxPictureSide`); an odd big one stays here.
        guard (stored.picture?.count ?? 0) <= 100_000 else { return nil }
        return stored.icon + (stored.picture.map { "\n" + $0.base64EncodedString() } ?? "")
    }

    /// How many of a thread's pull requests its line shows on another Mac.
    static let maxPulls = 5

    static func thread(_ row: ProjectThreadsModel.Row) -> RemoteThread {
        var thread = RemoteThread(id: row.id.key, label: row.threadID, title: row.name, agent: row.kind.rawValue, agentName: row.agentName,
                                  group: row.group.key, line: row.line, since: row.since, question: row.question)
        if row.isUnread { thread.isUnseen = true }
        if row.isPinned { thread.isPinned = true }
        thread.branch = row.branch
        let pulls = row.pullRequests.compactMap { $0.url?.absoluteString }.prefix(maxPulls)
        if !pulls.isEmpty { thread.pulls = Array(pulls) }
        let states = pulls.map { URL(string: $0).flatMap(AereInlineRefs.pull(in:)).flatMap(AerePullRequests.info)?.state?.rawValue ?? "" }
        if states.contains(where: { !$0.isEmpty }) { thread.pullStates = states }
        thread.merge = ProjectThreadMerge.offer(of: row.id.key)
        return thread
    }
}

// MARK: - In (the Mac looking at it)

@MainActor
enum RemoteIn {
    /// (nil: a status this version doesn't know.)
    static func status(_ word: String) -> AgentPaneChatStatus.Kind? { word == "needsYou" ? .needsYou : .init(rawValue: word) }

    /// `clock`: how far this Mac's is ahead of that machine's.
    static func entry(_ remote: RemoteEntry, clock: TimeInterval = 0) -> AgentPaneEntry {
        let kind: AgentPaneEntry.Kind
        switch remote.kind {
        case "user":
            // Keep remote media attachments (`aere-file:<uuid>`) as real chips so thumbnails load and open in Quick Look;
            // only flatten non-media file names into the context line.
            let validMedia = (remote.media ?? []).filter { $0.target.hasPrefix(RemoteMediaName.sentScheme) }
            let mediaNames = Set(validMedia.map(\.words))
            let otherFiles = (remote.files ?? []).filter { !mediaNames.contains($0) }.joined(separator: ", ")
            let context = [remote.context, otherFiles].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            kind = .user(text: remote.text, context: context.isEmpty ? nil : context)
        case "agent": kind = .agent(text: remote.text)
        case "activity": kind = .activity(activity(remote.activity ?? RemoteActivity(), clock: clock))
        case "card":
            if let card = card(remote) {
                if case .artifact(var artifact) = card.kind {
                    artifact.isRemote = true
                    kind = .card(AgentPaneCard(id: card.id, kind: .artifact(artifact)))
                } else {
                    kind = .card(card)
                }
            } else {
                kind = .notice(text: remote.text, isProblem: false)
            }
        // "notice", and anything a newer Aere adds: its words.
        default: kind = .notice(text: remote.text, isProblem: remote.isProblem ?? false)
        }
        var entry = AgentPaneEntry(id: remote.id, kind: kind)
        entry.from = remote.from
        entry.replyTo = remote.replyTo
        entry.hasWireEnvelope = remote.hasReplyEnvelope ?? (remote.replyTo != nil)
        entry.joinedTurn = remote.from == RemoteEntry.cardAnswers
        entry.isStreaming = remote.isStreaming ?? false
        entry.isOnCard = remote.isOnCard ?? false
        entry.foldsAnswer = remote.foldsAnswer ?? false
        if remote.kind == "user", let media = remote.media, !media.isEmpty {
            entry.attachments = media.filter { $0.target.hasPrefix(RemoteMediaName.sentScheme) }.map { item in
                let rawID = String(item.target.dropFirst(RemoteMediaName.sentScheme.count))
                let id = UUID(uuidString: rawID) ?? UUID()
                let name = item.words.isEmpty ? "Image" : item.words
                let mime = AgentPaneAttachmentStore.mimeType(forName: name)
                return AgentPaneAttachment(id: id, name: name, mimeType: mime, byteCount: 0,
                                           fileURL: URL(fileURLWithPath: "/nonexistent"), thumbnail: nil, remoteTarget: item.target)
            }
        }
        return entry
    }

    static func card(_ remote: RemoteEntry) -> AgentPaneCard? {
        remote.card.flatMap { try? JSONDecoder().decode(AgentPaneCard.self, from: Data($0.utf8)) }
    }

    static func activity(_ remote: RemoteActivity, clock: TimeInterval = 0) -> AgentPaneActivity {
        var activity = AgentPaneActivity(tools: remote.tools.map { tool($0, clock: clock) }, droppedTools: max(0, remote.dropped), thought: remote.thought)
        activity.isRunning = remote.isRunning
        if let seconds = remote.thoughtSeconds {
            // Only how long it took matters; the two Macs' clocks don't.
            let end = Date(timeIntervalSinceReferenceDate: 0)
            activity.thoughtStarted = end.addingTimeInterval(-Double(min(max(0, seconds), 86_400)))
            activity.thoughtEnded = end
        }
        return activity
    }

    static func tool(_ remote: RemoteTool, clock: TimeInterval = 0) -> AgentChatToolCall {
        var call = AgentChatToolCall(id: remote.id, title: remote.title, kind: remote.kind,
                                     status: AgentChatToolStatus(rawValue: remote.status) ?? .inProgress, detail: remote.detail, output: remote.output,
                                     diffs: (remote.changes ?? []).map { AgentChatDiff(path: $0.path, oldText: $0.old, newText: $0.new, isPatch: $0.isPatch == true) },
                                     paths: remote.paths ?? [], summary: remote.summary)
        call.permission = remote.permission.flatMap(AgentChatToolPermission.init)
        call.plan = remote.plan
        (call.began, call.ended) = (remote.began?.addingTimeInterval(clock), remote.ended?.addingTimeInterval(clock))
        call.wasStopped = remote.stopped == true
        (call.isHelper, call.helper) = (remote.isHelper, remote.helper)
        call.words = remote.words.map { AgentAttentionCaption.singleLine($0, limit: 160) }.flatMap { $0.isEmpty ? nil : $0 }
        return call
    }

    static func ask(_ remote: RemoteAsk) -> AgentChatPermissionRequest {
        var remote = remote
        if !remote.tool.takePlanFromDetail() {
            // Nothing half shown can be allowed.
            remote.tool.plan = nil
            remote.tool.detail = "This plan is too long to show here. Read and answer it on that Mac."
            remote.options = []
        }
        var request = AgentChatPermissionRequest(id: remote.id, toolCall: tool(remote.tool),
                                                 options: remote.options.map { .init(id: $0.id, name: $0.name, kind: $0.kind) },
                                                 question: remote.question, form: remote.form)
        request.isHeld = remote.isHeld == true
        request.machine = remote.machine.map { AgentAttentionCaption.singleLine($0, limit: 80) }
        return request
    }

    static func icon(_ text: String?) -> ProjectIcon {
        guard let text else { return ProjectIcon(stored: "", picture: nil) }
        let parts = text.split(separator: "\n", maxSplits: 1).map(String.init)
        return ProjectIcon(stored: parts.first ?? "", picture: parts.count > 1 ? Data(base64Encoded: parts[1]) : nil)
    }

    /// Nil: an agent this Aere doesn't know.
    static func agent(_ raw: String) -> AgentPaneAgentKind? { AgentPaneAgentKind(rawValue: raw) }

    static func row(_ thread: RemoteThread, isSelected: Bool) -> ProjectThreadsModel.Row {
        let group = ProjectThreadsModel.Group.allCases.first { $0.key == thread.group } ?? .idle
        // One it doesn't know is drawn as Claude's row would be, by its own name.
        var row = ProjectThreadsModel.Row(id: .live(thread.id), kind: agent(thread.agent) ?? .claude, threadID: thread.label, name: thread.title,
                                          agentName: thread.agentName, line: thread.line, since: thread.since, group: group,
                                          question: thread.question, isSelected: isSelected)
        row.isUnread = thread.isUnseen ?? false
        row.isPinned = thread.isPinned == true
        row.branch = thread.branch.map { AgentAttentionCaption.singleLine($0, limit: 200) }.flatMap { $0.isEmpty ? nil : $0 }
        // Only what is a pull request's address, written anew from its parts: a press opens it here.
        row.pullRequests = (thread.pulls ?? []).prefix(RemoteOut.maxPulls).compactMap { text in
            guard let url = URL(string: text), let pull = AereInlineRefs.pull(in: url) else { return nil }
            return .init(number: pull.number, url: pull.url)
        }
        return row
    }
}
