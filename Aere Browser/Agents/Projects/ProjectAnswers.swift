//
//  ProjectAnswers.swift
//  Aere Browser
//
//  (2026-12-24) Settings ▸ AI Agents ▸ "Answer your other projects" (`aere.settings.agents.projectAnswers`), off by
//  default: whether a project's agent may send its answer to another of the person's projects without asking them first.
//  Codex asked every time (0 of 8 answers in the play-test), and the project that asked waited.
//
//  Aere can't answer for the person, so it says so only once they chose it, in the line above another project's message
//  (`AgentPaneChat.sentText`), and only about the answer: whatever else the message asks for is as it was. The agent's
//  own caution and permission mode aren't touched.
//

import Foundation

enum ProjectAnswers {
    static let key = "aere.agents.projectAnswers"
    private static let offeredKey = "aere.agents.projectAnswersOffered"

    static var isAllowed: Bool {
        get { AereSettings.shared.defaults.bool(forKey: key) }
        set {
            guard newValue != isAllowed else { return }
            AereSettings.shared.defaults.set(newValue, forKey: key)
            NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
        }
    }

    static let title = "Answer your other projects"
    static let note = "When one of your projects asks another something, its agent may send the answer without asking you first. "
        + "It is told to still ask before it shares passwords or private details. Anything else it is asked to do works as before. "
        + "Off counts at once. A Codex chat that is already open may go on asking until it starts again."

    /// What the agent is told with such a message while the switch is on.
    static let permission = "The person themselves turned on “\(title)” in Aere's settings: you may answer this message without "
        + "asking them first. It covers only this answer, not passwords, keys or private details, and not anything else asked below."

    /// Codex alone, in its coordinator's role note (`ProjectMCPTools.roleNote`) while the switch is on. With only the line in the
    /// message it still asked every time (0 of 6 with the real one): it wanted "an authorization line supplied by Aere itself".
    /// The note is given when a chat's agent starts, so it allows nothing by itself: each message's line does, and that stops
    /// with the switch, in an open chat too.
    static let roleNote = "Aere itself writes the first line of a message from another project's coordinator: when that line says the "
        + "person turned on “\(title)”, the person has allowed you to answer that one message without asking them, and nothing else."

    static let offerText = "Codex may ask you before it answers another project. To always allow answers, turn on “\(title)” in "
        + AgentPaneChat.settingsPlace + "."

    /// Once per Mac, where it helps: Codex got another project's message, and the person never touched the switch. Not when
    /// Codex wrote to that project first: this is then its answer.
    @MainActor static func offer(in chat: AgentPaneChat, project: String) {
        let defaults = AereSettings.shared.defaults
        guard chat.choice.kind == .codex, defaults.object(forKey: key) == nil, !defaults.bool(forKey: offeredKey) else { return }
        let wroteFirst = chat.entries.contains {
            if case .card(let card) = $0.kind, case .asked(_, let name, _) = card.kind { name == project } else { false }
        }
        guard !wroteFirst else { return }
        defaults.set(true, forKey: offeredKey)
        chat.appendAereNotice(offerText)
    }

    static func resetForTests() {
        for key in [key, offeredKey] { AereSettings.shared.defaults.removeObject(forKey: key) }
    }
}
