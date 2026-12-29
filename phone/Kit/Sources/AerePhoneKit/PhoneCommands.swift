//
//  PhoneCommands.swift
//  AerePhoneKit
//
//  What is typed after "/": which commands it could be, and whether it is one the app does itself (`RemoteAgentCommand.Act`).
//

import AereAgentKit
import Foundation

public extension RemoteAgentCommand {
    /// What the app does for it. Nil: it goes to the agent.
    var does: Act? { act.flatMap(Act.init(rawValue:)) }
    /// A newer Aere's, which nothing here can do.
    var isUnknown: Bool { act != nil && does == nil }

    /// Its name and the others it has.
    fileprivate var names: [String] { ([name] + (aliases ?? [])).map { $0.lowercased() } }
}

public enum PhoneCommands {
    /// The word after "/", while that is all there is. "" right after the "/".
    public static func query(_ text: String) -> String? {
        guard text.first == "/" else { return nil }
        let word = text.dropFirst()
        return word.contains { $0.isWhitespace || $0 == "/" } ? nil : word.lowercased()
    }

    /// Those that begin with it first, then those that have it further in ("debug" finds "engineering:debug").
    public static func found(_ query: String, in all: [RemoteAgentCommand]) -> [RemoteAgentCommand] {
        guard !query.isEmpty else { return all }
        let front = all.filter { $0.names.contains { $0.hasPrefix(query) } }, names = Set(front.map(\.name))
        return front + all.filter { !names.contains($0.name) && $0.names.contains { $0.contains(query) } }
    }

    /// Where an arrow key goes from `name` in what was found, by one: not past the ends. From none to the first, or the last.
    public static func next(after name: String?, by step: Int, in found: [RemoteAgentCommand]) -> String? {
        guard !found.isEmpty else { return nil }
        guard let at = found.firstIndex(where: { $0.name == name }) else { return (step > 0 ? found.first : found.last)?.name }
        return found[min(found.count - 1, max(0, at + step))].name
    }

    /// The command a message is, and what follows its name. Nil: it is a message like any other ("/usr/bin is empty").
    public static func command(_ text: String, in all: [RemoteAgentCommand]) -> (command: RemoteAgentCommand, words: String)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "/" else { return nil }
        let word = text.dropFirst().prefix { !$0.isWhitespace }
        // (The agent's own come first: its name wins.)
        guard !word.isEmpty, let command = all.first(where: { $0.names.contains(word.lowercased()) }) else { return nil }
        return (command, text.dropFirst(1 + word.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The same message with the command's name as the agent spells it: a phone's keyboard begins with a capital.
    public static func spelled(_ text: String, in all: [RemoteAgentCommand]) -> String {
        guard let command = command(text, in: all)?.command, command.act == nil, let start = text.firstIndex(of: "/") else { return text }
        return "/" + command.name + text[start...].dropFirst().drop { !$0.isWhitespace }
    }

    /// The choice somebody means who types "/model opus": by its name or value, whole, from its start, or anywhere in it.
    public static func choice(_ words: String, of option: RemoteOption) -> RemoteOption.Choice? {
        let wanted = words.lowercased(), all = option.choices.filter { $0.onlyThere != true }
        guard !wanted.isEmpty else { return nil }
        return all.first { $0.value.lowercased() == wanted || $0.name.lowercased() == wanted }
            ?? all.first { $0.name.lowercased().hasPrefix(wanted) || $0.value.lowercased().hasPrefix(wanted) }
            ?? all.first { $0.name.lowercased().contains(wanted) || $0.value.lowercased().contains(wanted) }
    }
}
