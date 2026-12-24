//
//  AppModel.swift
//  Aere Agents
//

import AereAgentKit
import AereAlertKit
import AerePhoneKit
import Foundation
import Network
import Observation
import UIKit

enum Page: Hashable {
    case project(mac: UUID, UUID)
    case chat(mac: UUID, project: UUID, UUID)
    /// What the agent in this chat asks.
    case ask(mac: UUID, project: UUID, UUID)

    var mac: UUID {
        switch self {
        case .project(let mac, _), .chat(let mac, _, _), .ask(let mac, _, _): mac
        }
    }

    var project: UUID {
        switch self {
        case .project(_, let project), .chat(_, let project, _), .ask(_, let project, _): project
        }
    }
}

enum Sheet: Identifiable, Hashable {
    case setUp
    /// Nil: the person picks the project.
    case write(to: ProjectID?)
    case macs
    var id: Self { self }
}

struct ProjectID: Hashable, Codable {
    var mac: UUID
    var project: UUID
}

/// A message to a project's coordinator that isn't sent yet (`WriteScreen`).
struct NewMessage: Codable, Equatable {
    var text = ""
    /// Nil: the person picks the project.
    var to: ProjectID?
    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

@Observable
final class AppModel {
    /// One for the app: iOS starts it for an alert before there is a screen.
    static let shared = AppModel()

    let macs: PhoneMacs
    /// The pretend Mac, while the person looks around with it.
    private(set) var demo: PhoneMacs?
    var path: [Page] = []
    var sheet: Sheet?
    /// Counts the presses on what needs the person. The page they lead to may be on screen already, with the question before this one.
    private(set) var opened = 0
    /// An alert may take its page away, and iOS may end the app in the middle of a word. What is written to the pretend Mac isn't kept.
    var message = NewMessage() { didSet { if demo == nil, message != oldValue { keepMessage() } } }
    private static let messageKey = "newMessage"

    var shown: PhoneMacs { demo ?? macs }

    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var extraTime = UIBackgroundTaskIdentifier.invalid

    private init() {
        let folder = URL.applicationSupportDirectory.appending(path: "Aere Agents", directoryHint: .isDirectory)
        let keys = KeychainPhoneKeys(service: (Bundle.main.bundleIdentifier ?? "AereAgents") + ".macs")
        macs = PhoneMacs(file: folder.appending(path: "macs.json"), world: PhoneWorld(keys: keys, alertKeys: KeychainPhoneKeys(service: PhoneAlertKeys.service, group: PhoneAlertKeys.accessGroup), name: UIDevice.current.name))
        if UserDefaults.standard.bool(forKey: "demo") { demo = PhoneDemo.macs() }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification).map({ _ in () }) { self?.macs.readAgain() }
        }
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "page") { Task { await show(name) } }
        #endif
        Task { [weak self] in
            // Wi-Fi to cellular, Tailscale on or off: the old lines are most likely dead.
            for await path in NWPathMonitor() { self?.macs.networkChanged(isOffline: path.status == .unsatisfied) }
        }
    }

    // MARK: The app comes and goes

    func wake() {
        leaving?.cancel()
        leaving = nil
        endExtraTime()
        shown.wake()
    }

    /// iOS stops the app a moment after this. What the person just pressed gets the time to arrive.
    func leave() {
        extraTime = UIApplication.shared.beginBackgroundTask { [weak self] in self?.left() }
        leaving = Task { [weak self] in
            await self?.shown.finishPresses(within: 20)
            if !Task.isCancelled { self?.left() }
        }
    }

    private func left() {
        leaving?.cancel()
        leaving = nil
        shown.sleep()
        endExtraTime()
    }

    private func endExtraTime() {
        UIApplication.shared.endBackgroundTask(extraTime)
        extraTime = .invalid
    }

    // MARK: A message that is being written

    private func keepMessage() {
        UserDefaults.standard.set(message.text.isEmpty ? nil : try? JSONEncoder().encode(message), forKey: Self.messageKey)
    }

    /// When its page opens, not when the app starts: for an alert iOS can start it before anything can be read.
    func bringMessageBack() {
        guard demo == nil, message.text.isEmpty, let data = UserDefaults.standard.data(forKey: Self.messageKey), let kept = try? JSONDecoder().decode(NewMessage.self, from: data) else { return }
        message = kept
    }

    // MARK: Looking around first

    func lookAround() {
        path = []
        demo = PhoneDemo.macs()
        message = NewMessage()
        demo?.wake()
    }

    func stopLookingAround() {
        path = []
        demo?.sleep()
        message = NewMessage()
        demo = nil
        macs.wake()
    }

    #if DEBUG
    /// `-demo YES -page ask`: straight to a page, for pictures of each without a hand on the screen.
    private func show(_ name: String) async {
        try? await Task.sleep(for: .seconds(1))
        guard let link = shown.links.first, let project = link.projects.first else {
            if name == "setUp" { sheet = .setUp }
            return
        }
        switch name {
        case "project": path = [.project(mac: link.id, project.id)]
        case "chat": if let thread = project.threads.first { path = [.chat(mac: link.id, project: project.id, thread.id)] }
        case "ask", "question": if let need = shown.needs.first(where: { ($0.project.id == project.id) == (name == "ask") }) { open(need) }
        case "write": sheet = .write(to: nil)
        case "setUp": sheet = .setUp
        case "macs": sheet = .macs
        default: break
        }
    }
    #endif

    /// A tap on an alert. The page asks the Mac itself and says so if the question is over.
    func open(_ alert: PhoneAlert?) {
        if demo != nil { stopLookingAround() }
        sheet = nil
        AgentsFirstRun.shared.giveWay(self)
        guard let alert, let place = macs.place(of: alert) else { path = []; return }
        opened += 1
        path = [.ask(mac: place.link.id, project: place.project, place.chat)]
    }

    func isShowing(_ chat: UUID?) -> Bool {
        switch path.last {
        case .chat(_, _, let shown), .ask(_, _, let shown): shown == chat
        case .project, nil: false
        }
    }

    /// From the list of Macs, which on an open iPhone Duo stands beside the page this replaces.
    func open(_ need: PhoneNeed) {
        opened += 1
        // What isn't a question stands in the chat: why it stopped, what its browser waits for.
        path = [need.isQuestion ? .ask(mac: need.mac, project: need.project.id, need.thread.id) : page(of: need.thread.id, in: need.project, on: need.mac)]
    }

    /// Where a message is that didn't arrive.
    func open(_ message: PhoneLink.Outgoing, on link: PhoneLink) {
        if let project = link.project(message.project) { path = [message.chat.map { page(of: $0, in: project, on: link.id) } ?? .project(mac: link.id, project.id)] }
        else if let chat = message.chat { path = [.chat(mac: link.id, project: message.project, chat)] }
    }

    private func page(of chat: UUID, in project: RemoteProject, on mac: UUID) -> Page {
        chat == project.coordinator?.id ? .project(mac: mac, project.id) : .chat(mac: mac, project: project.id, chat)
    }
}
