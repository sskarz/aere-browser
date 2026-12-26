//
//  AgentPaneDrafts.swift
//  Aere Browser
//
//  (2026-12-22, Sanskar: "all the text i had there in the chatbox unsent is gone … it should be saved even if not sent")
//  What is typed in the pane's box and not sent belongs to the chat it was typed for. The box is one view that shows one
//  chat after another and is thrown away when the pane is put away (the Tabs side, ×, another Space), so its words are put
//  by whenever the chat on screen changes or the box goes, and come back with that chat:
//
//    • a chat that was talked in keeps its own words (`AgentPaneChat.unsentDraft`), also while its Undo shows. Closed and
//      opened again (⇧⌘T, Recent, History), it has them back (`closed`, by the agent's id of the chat);
//    • the new chat box ends when the pane is put away, so its words and files wait in the window for the next one (a plain
//      chat's picked folder with them): one place for plain chats, one for each project's new thread;
//    • a project's coordinator is one per project, whichever chat it is now (another agent, a new one, an Undo).
//
//  Only in memory, never on disk: what isn't sent goes when Aere quits. A thread in the project's panel has a box of its own
//  (`AgentPaneController.showThread`).
//

import AppKit
import Foundation

/// Whose words are in the pane's box.
nonisolated enum AgentPaneDraftPlace: Equatable {
    case chat(AgentPaneChat)
    case box(AgentPaneDrafts.Box)

    static func == (a: AgentPaneDraftPlace, b: AgentPaneDraftPlace) -> Bool {
        switch (a, b) {
        case (.chat(let a), .chat(let b)): a === b
        case (.box(let a), .box(let b)): a == b
        default: false
        }
    }
}

/// One window's unsent words and files that don't belong to a chat that is still there.
@MainActor
final class AgentPaneDrafts {
    nonisolated enum Box: Hashable {
        /// The new chat box (`project`: that project's new thread).
        case newChat(project: UUID?)
        case coordinator(project: UUID)
        /// The page of a saved chat that is on its way (`chatOnItsWay`), by its session.
        case opening(String)
    }

    private var words: [Box: String] = [:]
    private var files: [Box: [AgentPaneCarriedFiles]] = [:]
    /// The folder picked for what waits in the plain new chat box.
    var folder: (url: URL, mode: AgentChatWorkplace.Mode)?

    func hasDraft(in box: Box) -> Bool { words[box] != nil || files[box]?.isEmpty == false }
    var isEmpty: Bool { words.isEmpty && files.values.allSatisfy(\.isEmpty) }

    /// `text` as a draft: nil when there is nothing in it.
    nonisolated static func draft(_ text: String) -> String? {
        text.contains { !$0.isWhitespace } ? text : nil
    }

    func keep(_ text: String, in place: AgentPaneDraftPlace) {
        let draft = Self.draft(text)
        switch place {
        case .chat(let chat): chat.unsentDraft = draft
        case .box(let box): words[box] = draft
        }
    }

    /// The words kept for `place`; they are the box's from now on.
    func take(_ place: AgentPaneDraftPlace) -> String? {
        switch place {
        case .chat(let chat):
            defer { chat.unsentDraft = nil }
            return chat.unsentDraft
        case .box(let box):
            return words.removeValue(forKey: box)
        }
    }

    /// `text` goes in front of what waits in `box`.
    func add(_ text: String, to box: Box) {
        guard let draft = Self.draft(text) else { return }
        words[box] = words[box].map { draft + "\n\n" + $0 } ?? draft
    }

    /// They join the files that wait in `box` already.
    func keep(_ carried: AgentPaneCarriedFiles?, in box: Box) {
        guard let carried else { return }
        files[box, default: []].append(carried)
    }

    func takeFiles(_ box: Box) -> [AgentPaneCarriedFiles] { files.removeValue(forKey: box) ?? [] }

    /// The window closes: nothing will take them.
    func drop() {
        files.values.joined().forEach { $0.discard() }
        files = [:]
        words = [:]
        folder = nil
    }

    // MARK: Before Aere restarts by itself

    /// Something somebody typed or attached for an agent is only in memory: put by here, or in a box on or off the screen (another
    /// Mac's chat has the same box).
    static func somethingIsUnsent(in windows: [NSWindow], controllers: [AgentPaneController]) -> Bool {
        // (A closed chat's words don't hold an update up for good.)
        if closed.values.contains(where: { -$0.at.timeIntervalSinceNow < 24 * 3600 }) || ProjectSpaces.allChats.contains(where: { $0.unsentDraft != nil || !$0.attachments.pending.isEmpty }) { return true }
        if controllers.contains(where: \.keepsUnsentWords) { return true }
        func isTyped(_ view: NSView) -> Bool {
            if let box = view as? AgentPaneComposerTextView { return draft(box.string) != nil }
            return view.subviews.contains(where: isTyped)
        }
        return windows.contains { $0.contentView.map(isTyped) ?? false }
    }

    // MARK: Closed chats

    private static var closed: [String: (words: String, at: Date)] = [:]

    private static func key(_ kind: AgentPaneAgentKind, _ sessionID: String) -> String { "\(kind.rawValue)|\(sessionID)" }

    /// `chat` was closed: its words wait until it is opened again, in any window.
    static func chatClosed(_ chat: AgentPaneChat) {
        guard let draft = chat.unsentDraft, let id = chat.listedSessionID else { return }
        chat.unsentDraft = nil
        closed[key(chat.choice.kind, id)] = (draft, Date())
    }

    static func takeClosed(_ sessionID: String, kind: AgentPaneAgentKind) -> String? {
        closed.removeValue(forKey: key(kind, sessionID))?.words
    }

    /// The chat was deleted for good.
    static func forgetClosed(_ sessionID: String, kind: AgentPaneAgentKind) { closed[key(kind, sessionID)] = nil }

    static func resetForTests() { closed = [:] }
}
