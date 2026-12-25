//
//  AgentChatTitle.swift
//  Aere Browser
//
//  (2026-12-25, docs/features/agent-chats-and-folders.md) What a chat is called. The best name there is wins: the one the
//  person gave it, the title its agent gives it, a short one from the Mac's on-device model, else the first words of its
//  first message. Aere never asks an agent for a title or starts it differently to get one: agents that name their sessions
//  say so by themselves.
//

import Foundation
import FoundationModels

nonisolated enum AgentChatTitle {
    /// Where a name comes from, the best last.
    enum Source: Int, Comparable {
        case words, onDevice, agent, person
        static func < (a: Source, b: Source) -> Bool { a.rawValue < b.rawValue }
    }

    static let maxCharacters = 80
    /// A message this short is its own title.
    static let shortWords = 5
    static let maxWords = 9
    /// The longest one made of a message's first words.
    private static let maxWordCharacters = 60

    // MARK: The first words

    /// How people start a request, before what it is about. The longer of two that start alike comes first.
    private static let openings: [[String]] = [
        "i would like you to", "i would like to", "i'd like you to", "i'd like to", "i want you to", "i want to", "i need you to",
        "i need to", "i need", "i want", "can you help me", "could you help me", "can you", "could you", "would you", "will you",
        "can we", "could we", "we need to", "we should", "you should", "help me to", "help me", "with this", "find me", "let's", "lets", "let us",
        "go ahead and", "please", "pls", "hey", "hi", "hello", "ok", "okay", "so", "and", "also", "now", "just", "to",
    ].map { $0.split(separator: " ").map(String.init) }

    /// Words a title doesn't end with when it is cut.
    private static let loose: Set<String> = ["a", "an", "the", "and", "or", "but", "of", "to", "for", "in", "on", "at", "by", "with", "from",
                                             "into", "that", "which", "is", "are", "my", "our", "your", "its", "this", "as", "if", "so", "about", "me", "it"]

    /// Words that start a part before the request: "With the shell, copy…", "In the header, make…".
    private static let leadIns: Set<String> = ["with", "using", "in", "on", "at", "for", "from", "if", "when", "after", "before", "since"]

    /// The name of a chat that starts with `message`: a short message as it is, else what it asks for, in a few words.
    static func words(of message: String) -> String {
        // (2026-12-25) A chat that goes on from another keeps its name.
        if let title = EarlierChats.title(in: message) { return AgentAttentionCaption.singleLine(title, limit: maxCharacters) }
        // Code marks (`cart.py`) read as noise in a title: agents write them a lot.
        let line = AgentAttentionCaption.singleLine(message.replacingOccurrences(of: "`", with: ""), limit: 600)
        var words = line.split(separator: " ").map(String.init)
        let whole = AgentAttentionCaption.singleLine(line, limit: maxCharacters)
        guard words.count > shortWords else { return whole }
        // ("Can you find the best deal?" → "The best deal": no question any more.)
        var isAsked = true
        while let opening = openings.first(where: { starts(words, with: $0) }), words.count > opening.count + 1 {
            words.removeFirst(opening.count)
            isAsked = false
        }
        var title: [String] = [], isCut = false
        var isLeadIn = words.first.map { leadIns.contains($0.lowercased()) } ?? false
        for word in words.map(site) {
            guard title.count < maxWords, (title + [word]).joined(separator: " ").count <= maxWordCharacters else { isCut = true; break }
            title.append(word)
            // One sentence, or as much of it as says something ("With the shell," doesn't yet).
            guard let end = word.last, ".,?!;:".contains(end) else { continue }
            // (A longer opening has the request in it: "On mobile fix the header, it…")
            if title.count > 2, !(isLeadIn && end == "," && title.count < 5) { break }
            isLeadIn = false
        }
        if isCut { while title.count > 2, let last = title.last, loose.contains(last.lowercased()) { title.removeLast() } }
        let text = title.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: isAsked ? " .,;:!" : " .,;:!?"))
        return text.isEmpty ? whole : capitalized(text)
    }

    /// "https://www.example.com/a/b" → "example.com".
    private static func site(_ word: String) -> String {
        guard word.contains("://"), let host = URL(string: word)?.host() else { return word }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func starts(_ words: [String], with opening: [String]) -> Bool {
        words.count > opening.count && zip(words, opening).allSatisfy { word, part in
            word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: ",.!:")) == part
        }
    }

    /// "find the…" → "Find the…"; "iPhone cases", "/review the page" and "npm test" stay.
    private static func capitalized(_ text: String) -> String {
        guard let word = text.split(separator: " ").first, word.allSatisfy({ $0.isLowercase || "-'\u{2019}".contains($0) }),
              word.contains(where: { "aeiouy".contains($0) || !$0.isASCII }) else { return text }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    // MARK: The agent's

    /// `title` as the agent gave it, or nil when it says nothing: a placeholder ("New session - 2026-12-25T…"), the first
    /// message again, or the name of the chat's own copy of a folder.
    @MainActor
    static func fromAgent(_ title: String, agentName: String, message: String?) -> String? {
        let line = AgentAttentionCaption.singleLine(title, limit: maxCharacters)
        guard !line.isEmpty, !AgentPaneChat.isCopyName(line, agentName: agentName), !isPlaceholder(line) else { return nil }
        if let message, repeats(line, message) { return nil }
        return line
    }

    /// "New session", "Untitled chat 3", "New session - 2026-12-25T…", not "New chat button does nothing".
    static func isPlaceholder(_ line: String) -> Bool {
        line.range(of: #"^(new|untitled) (session|chat|conversation|thread)([\s\-–—:#(]*\d.*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The title is only the start of a longer message.
    private static func repeats(_ title: String, _ message: String) -> Bool {
        func plain(_ text: String) -> String {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        let title = plain(title), message = plain(String(message.prefix(1_000)))
        return title.split(separator: " ").count > shortWords && message.hasPrefix(title)
    }

    // MARK: The on-device model's

    /// The model's answer as a title, or nil: it must be a few words, about the message, and name nothing the message doesn't.
    static func fromModel(_ answer: String, message: String) -> String? {
        let line = AgentAttentionCaption.singleLine(answer).trimmingCharacters(in: CharacterSet(charactersIn: " .!…\"'“”‘’"))
        guard line.count <= 60, !line.contains(where: { "`\\<>{}[]|*_#;\n".contains($0) }), !line.contains(". ") else { return nil }
        var words = line.split(separator: " ").map(String.init)
        guard (2...8).contains(words.count) else { return nil }
        let known = Set(AwayPhrase.parts(of: message))
        // "Fix The Login Page" is a heading, not four names.
        let long = words.dropFirst().filter { $0.count > 3 }
        if long.count > 1, long.allSatisfy({ $0.first?.isUppercase == true }) {
            for index in words.indices.dropFirst() where words[index].dropFirst().allSatisfy({ !$0.isUppercase && !$0.isNumber }) && !message.contains(words[index]) {
                words[index] = words[index].lowercased()
            }
        }
        for (index, word) in words.enumerated() {
            for part in AwayPhrase.parts(of: word, lowercased: false) where !known.contains(part.lowercased()) {
                let rest = index == 0 ? part.dropFirst() : part[...]
                if rest.contains(where: { $0.isNumber || $0.isUppercase }) { return nil }
            }
        }
        let stems = Set(known.compactMap(AwayPhrase.stem))
        guard words.contains(where: { AwayPhrase.parts(of: $0).contains { AwayPhrase.stem($0).map(stems.contains) ?? false } }) else { return nil }
        return capitalized(words.joined(separator: " "))
    }
}

// MARK: - The on-device model

/// The model's whole answer.
@Generable
nonisolated struct ChatTitleAnswer {
    @Guide(description: "The title: 2 to 6 plain words that say what the message is about. No quotes, no full stop.")
    var title: String
}

extension AITask {
    static let chatTitle = AITask(id: "chatTitle",
        instructions: "You are a helpful assistant inside a web browser, running on the user's Mac. The user sent a message to an AI "
            + "agent. Give their conversation a short title, in the language of the message, such as \"Best deal on a keyboard\" or "
            + "\"Fix the login page\". Only the title: never answer the message.",
        permissiveGuardrails: true, maxResponseTokens: 30)
}

@MainActor
enum AgentChatTitles {
    /// Waiting its turn included.
    static var timeout: TimeInterval = 8
    static let maxMessage = 700

    /// A title for a chat that starts with `message`; nil: none (AI or its switch is off, no model, too late, not usable).
    static func ask(about message: String) async -> String? {
        let service = AereAppController.shared.aiService
        guard canAsk, service.refusal(for: .chatTitles, isIncognito: false) == nil else { return nil }
        let text = AgentAttentionCaption.singleLine(message, limit: maxMessage)
        let answer = try? await service.generate(request(for: text), as: ChatTitleAnswer.self)
        return answer.flatMap { AgentChatTitle.fromModel($0.title, message: text) }
    }

    static var canAsk: Bool { AereSettings.shared.aiFeatureEnabled(.chatTitles) }

    static func request(for message: String) -> AIRequest {
        AIRequest(feature: .chatTitles, task: .chatTitle,
                  prompt: AIPrompt("Give the conversation that starts with this message a title of 2 to 6 words.",
                                   untrusted: [AIUntrustedBlock(label: "message", text: message)]),
                  priority: .automatic, deadline: Date().addingTimeInterval(timeout))
    }

    // MARK: Agents that name their chats

    /// The agents that were seen to name a chat by themselves: a new chat with one waits for its title a little.
    private static let key = "aere.agentPane.agentsThatNameChats"

    static func namesChats(_ kind: AgentPaneAgentKind) -> Bool {
        AereSettings.shared.defaults.stringArray(forKey: key)?.contains(kind.rawValue) ?? false
    }

    static func named(_ kind: AgentPaneAgentKind) {
        guard !namesChats(kind) else { return }
        AereSettings.shared.defaults.set((AereSettings.shared.defaults.stringArray(forKey: key) ?? []) + [kind.rawValue], forKey: key)
    }

    static func resetForTests() { AereSettings.shared.defaults.removeObject(forKey: key) }
}
