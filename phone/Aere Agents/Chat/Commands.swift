//
//  Commands.swift
//  Aere Agents
//
//  "/" in a message box: the agent's commands and skills, as its Mac says them (`RemoteAgentCommand`). One that its terminal does itself ("/model",
//  "/new") the app does, with what it has for that. All others go to the agent as they are written.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

extension AppModel {
    /// Its Mac, and the chat. A project's coordinator may not be there yet.
    private func place(of box: MessageBox) -> (link: PhoneLink, project: UUID, chat: UUID?)? {
        switch box {
        case .new: addressee.flatMap { shown[$0.mac] }.map { ($0, RemoteWire.noProject, nil) }
        case .newProject: nil
        case .thread(let mac, let project): shown[mac].map { ($0, project, nil) }
        case .chat(let mac, let project, let chat): shown[mac].map { ($0, project, chat ?? $0.project(project)?.coordinator?.id) }
        }
    }

    func words(in box: MessageBox) -> String {
        guard case .chat(let mac, let project, let chat) = box else { return self[box].text }
        return shown[mac]?.draft(project: project, chat: chat) ?? ""
    }

    func setWords(_ words: String, in box: MessageBox) {
        if case .chat(let mac, let project, let chat) = box { shown[mac]?.setDraft(words, project: project, chat: chat) } else { self[box].text = words }
    }

    /// Whoever was picked to take over the chat of this box: from then on it is about that one.
    private func nextAgent(in box: MessageBox) -> Addressee? { if case .chat = box { nextAgent(of: place(of: box)?.chat) } else { nil } }

    private func commands(in box: MessageBox) -> [RemoteAgentCommand] {
        guard let place = place(of: box) else { return [] }
        if case .chat = box, nextAgent(in: box) == nil { return place.chat.map { place.link.commands(in: $0) } ?? [] }
        return if case .agent(_, let kind)? = nextAgent(in: box) ?? addressee(in: box) { place.link.commands(for: kind) } else { [] }
    }

    /// Those that can be done here.
    func offeredCommands(in box: MessageBox) -> [RemoteAgentCommand] {
        commands(in: box).filter { command in !command.isUnknown && command.does.map { $0 != .help && does($0, in: box) } != false }
    }

    private func does(_ act: RemoteAgentCommand.Act, in box: MessageBox) -> Bool {
        guard let place = place(of: box) else { return false }
        let link = place.link
        switch act {
        case .help: return true
        case .model, .permissions, .options: return option(for: act, in: box) != nil
        case .attach: return link.takesFiles
        case .accounts, .tools: return false
        case .newChat, .earlierChats, .usage, .status, .rename, .copy, .close: break
        }
        guard case .chat = box, let chat = place.chat else { return false }
        return switch act {
        case .newChat: place.project == RemoteWire.noProject || link.startsThreads
        case .usage, .status: link.saysUsage
        case .rename: link.mayEdit(chat) && link.project(place.project)?.coordinator?.id != chat
        case .copy: lastAnswer(of: chat, on: link) != nil
        case .close: place.project == RemoteWire.noProject && link.mayEdit(chat)
        default: true
        }
    }

    private func option(for act: RemoteAgentCommand.Act, in box: MessageBox) -> RemoteOption? {
        guard let place = place(of: box) else { return nil }
        let next = nextAgent(in: box)
        let all = if next != nil { options(in: box, of: next) } else if case .chat = box { place.link.isOn ? place.chat.flatMap { place.link.options(in: $0) } ?? [] : [] } else { options(in: box) }
        return all.first { $0.kind == (act == .model ? "model" : act == .permissions ? "mode" : "thought_level") }
    }

    private func lastAnswer(of chat: UUID, on link: PhoneLink) -> String? { link.chats[chat]?.entries.last { $0.kind == "agent" && !$0.text.isEmpty }?.text }

    /// What the list over the box shows.
    func foundCommands(in box: MessageBox) -> [RemoteAgentCommand] { PhoneCommands.found(PhoneCommands.query(words(in: box)) ?? "", in: offeredCommands(in: box)) }

    /// A real keyboard's keys in a message box. While the list is over it they go through that, as on the Mac: Return takes the one the arrows
    /// are on, and sends without one. Tab takes the first then.
    func press(_ key: BoxKey, in box: MessageBox, setup: Setup?, open: (Setup?) -> Void, send: () -> Void) -> Bool {
        if key == .send {
            send()
            return true
        }
        guard setup == .commands else { return false }
        let found = foundCommands(in: box), at = found.first { $0.name == keyedCommand }
        switch key {
        case .down: keyedCommand = PhoneCommands.next(after: at?.name, by: 1, in: found)
        case .up: keyedCommand = PhoneCommands.next(after: at?.name, by: -1, in: found)
        case .take, .fill:
            guard let command = at ?? (key == .fill ? found.first : nil) else { return false }
            keyedCommand = nil
            take(command, in: box, open: open)
        case .close: open(nil)
        case .send: break
        }
        return true
    }

    /// From the list. `open`: a card over the box.
    func take(_ command: RemoteAgentCommand, in box: MessageBox, open: (Setup?) -> Void) {
        guard let act = command.does else {
            setWords("/\(command.name) ", in: box)
            return open(nil)
        }
        setWords("", in: box)
        open(nil)
        run(act, "", in: box, open: open)
    }

    /// What is written is a command that the app does itself: done, and nothing is sent. What comes along with the message stays.
    func runsCommand(in box: MessageBox, open: (Setup?) -> Void) -> Bool {
        guard let (command, words) = PhoneCommands.command(words(in: box), in: commands(in: box)), command.act != nil else { return false }
        guard let act = command.does, does(act, in: box) else {
            let isInChat = if case .chat = box { true } else { false }
            editProblem = switch command.does {
            case .accounts, .tools, nil: "/\(command.name) works only on your Mac."
            case .model, .permissions, .options, .attach: "/\(command.name) can\u{2019}t be done right now."
            default: isInChat ? "/\(command.name) can\u{2019}t be done right now." : "/\(command.name) needs a chat."
            }
            return true
        }
        // Words it has no use for aren't lost.
        let isUsed = switch act {
        case .rename, .newChat, .help: true
        case .model, .permissions, .options: option(for: act, in: box).flatMap { PhoneCommands.choice(words, of: $0) } != nil
        default: false
        }
        setWords(isUsed ? "" : words, in: box)
        open(nil)
        run(act, words, in: box, open: open)
        return true
    }

    /// The command's name as the agent spells it.
    func spelled(_ text: String, in box: MessageBox) -> String { PhoneCommands.spelled(text, in: commands(in: box)) }

    private func run(_ act: RemoteAgentCommand.Act, _ words: String, in box: MessageBox, open: (Setup?) -> Void) {
        guard let (link, project, chat) = place(of: box) else { return }
        switch act {
        case .model, .permissions, .options:
            guard let option = option(for: act, in: box), let choice = PhoneCommands.choice(words, of: option) else { return open(act == .permissions ? .mode : .who) }
            let next = nextAgent(in: box)
            if let chat, next == nil { link.pick(choice.value, for: option.id, in: chat) } else { pick(choice.value, for: option.id, of: next, in: box) }
        case .attach: open(.add)
        case .usage, .status: open(.usage)
        case .help:
            setWords("/" + words.prefix { !$0.isWhitespace }.drop { $0 == "/" }, in: box)
            open(.commands)
        case .newChat:
            // (The keyboard goes with the page.)
            bringMessageBack()
            let new = project == RemoteWire.noProject ? MessageBox.new : .thread(mac: link.id, project: project)
            if new == .new { newChat(on: link, like: chat) } else {
                // With the agent of this one, as a chat outside projects.
                let to = chat.flatMap { link.chats[$0]?.state.agent ?? link.thread($0)?.agent }.map { Addressee.agent(mac: link.id, $0) }
                if self[new].isEmpty, let to, addressees(in: new).contains(to) { self[new].addressee = to }
                newThread(of: project, on: link.id)
            }
            if !words.isEmpty {
                holdAddressee(in: new)
                self[new].text = [self[new].text, words].filter { !$0.isEmpty }.joined(separator: "\n\n")
                // What was to go along goes with the words.
                let files = files(in: box)
                if !files.isEmpty, files.count <= room(in: new) {
                    setFiles(self.files(in: new) + files, in: new)
                    setFiles([], in: box)
                }
            }
        case .earlierChats:
            Keyboard.putAway()
            if project != RemoteWire.noProject { showThreads(of: project, on: link.id) } else if !hasSide { toggleSide() }
        case .rename:
            guard let chat else { return }
            if words.isEmpty { startNaming(Naming(chat: chat, place: .top), link.thread(chat)?.title ?? "") } else { edit(chat, .rename(words), on: link) }
        case .copy:
            guard let answer = chat.flatMap({ lastAnswer(of: $0, on: link) }) else { return }
            UIPasteboard.general.string = answer
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            AccessibilityNotification.Announcement("Copied").post()
        case .close: if let chat { edit(chat, .close, on: link) }
        case .accounts, .tools: break
        }
    }
}

extension View {
    /// The list opens over the box while a "/" and nothing more than a word is in it.
    func offersCommands(in box: MessageBox, isWriting: Bool, setup: Binding<Setup?>) -> some View { modifier(OffersCommands(box: box, isWriting: isWriting, setup: setup)) }
}

private struct OffersCommands: ViewModifier {
    let box: MessageBox
    let isWriting: Bool
    @Binding var setup: Setup?
    private let app = AppModel.shared

    func body(content: Content) -> some View {
        // (They may come only now: that Mac was still being reached.)
        let query = PhoneCommands.query(app.words(in: box)), hasAny = query != nil && !app.offeredCommands(in: box).isEmpty
        content
            .onChange(of: query) { follow(query, hasAny) }
            .onChange(of: hasAny) { follow(query, hasAny) }
            .onChange(of: isWriting) { if isWriting { follow(query, hasAny) } else if setup != .commands { tidy(query) } }
            // (Only what is there can be meant.)
            .onChange(of: setup == .commands) { app.keyedCommand = nil }
            .onChange(of: setup) { old, new in if old == .commands, new == nil, !isWriting { tidy(query) } }
    }

    private func follow(_ query: String?, _ hasAny: Bool) {
        if query == nil { if setup == .commands { setup = nil } } else if setup == nil, isWriting, hasAny { setup = .commands }
    }

    /// Closed with nothing picked: a "/" alone goes too.
    private func tidy(_ query: String?) { if query == "" { app.setWords("", in: box) } }
}
