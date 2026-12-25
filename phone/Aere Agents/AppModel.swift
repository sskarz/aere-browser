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

    var mac: UUID {
        switch self {
        case .project(let mac, _), .chat(let mac, _, _): mac
        }
    }

    var project: UUID {
        switch self {
        case .project(_, let project), .chat(_, let project, _): project
        }
    }
}

/// What an agent asks, over whatever page the person is on.
struct Asking: Hashable {
    var mac: UUID
    var project: UUID
    var chat: UUID
    /// What it grows out of, in `Places`.
    var place = ""
}

enum Sheet: Identifiable, Hashable {
    case setUp, macs
    var id: Self { self }
}

struct ProjectID: Hashable, Codable {
    var mac: UUID
    var project: UUID
}

/// A message to a project's coordinator that isn't sent yet (`Composer`).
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
    var asking: Asking?
    /// The bar at the bottom of the first page is open for writing.
    private(set) var isWriting = false
    let places = Places()
    let deck = NeedDeck()
    let coach = Coach()
    /// Counts the presses on what needs the person. The page they lead to may be on screen already, with the question before this one.
    private(set) var opened = 0
    /// An alert may take its page away, and iOS may end the app in the middle of a word. What is written to the pretend Mac isn't kept.
    var message = NewMessage() { didSet { if demo == nil, message != oldValue { keepMessage() } } }
    private static let messageKey = "newMessage", lastKey = "newMessage.lastProject"

    var shown: PhoneMacs { demo ?? macs }
    var hasProjects: Bool { shown.links.contains { !$0.projects.isEmpty } }
    /// Its card is over what it is about: the first page, or a question that is open. That one starts below it.
    var showsCoach: Bool { asking == nil ? path.isEmpty : coach.isRunning && coach.move?.id != "write" }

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

    private var projects: [ProjectID] { shown.links.flatMap { link in link.projects.map { ProjectID(mac: link.id, project: $0.id) } } }

    func write() {
        guard !isWriting else { return }
        bringMessageBack()
        asking = nil
        let all = projects
        if let picked = message.to, !all.contains(picked) { message.to = nil }
        // What is written already may have been for one that is gone: that one isn't swapped.
        if message.to == nil, message.isEmpty {
            let last = demo == nil ? UserDefaults.standard.data(forKey: Self.lastKey).flatMap { try? JSONDecoder().decode(ProjectID.self, from: $0) } : nil
            message.to = last.flatMap { all.contains($0) ? $0 : nil } ?? all.first
        }
        isWriting = true
        coach.did("write")
    }

    /// What was written stays, and is there the next time.
    func stopWriting() {
        isWriting = false
        if message.isEmpty { message = NewMessage() }
    }

    func sendMessage() {
        guard let to = message.to, !message.isEmpty, let link = shown[to.mac], let project = link.project(to.project) else { return }
        link.send(message.text, project: to.project, chat: project.coordinator?.id)
        if demo == nil { UserDefaults.standard.set(try? JSONEncoder().encode(to), forKey: Self.lastKey) }
        message = NewMessage()
        isWriting = false
        path = [.project(mac: to.mac, to.project)]
    }

    /// When it is written in, not when the app starts: for an alert iOS can start it before anything can be read.
    private func bringMessageBack() {
        guard demo == nil, message.text.isEmpty, let data = UserDefaults.standard.data(forKey: Self.messageKey), let kept = try? JSONDecoder().decode(NewMessage.self, from: data) else { return }
        message = kept
    }

    // MARK: Looking around first

    func lookAround() {
        startOver()
        demo = PhoneDemo.macs()
        message = NewMessage()
        demo?.wake()
    }

    func stopLookingAround() {
        startOver()
        demo?.sleep()
        message = NewMessage()
        demo = nil
        macs.wake()
    }

    private func startOver() {
        path = []
        asking = nil
        isWriting = false
        coach.stop()
        deck.clear()
    }

    /// Tried in the app itself. `hasQuestions`: the pretend Mac's agents ask something, a real one's may not.
    func teach(hasQuestions: Bool) {
        let asks = [Coach.Move(id: "answer", words: "An agent asks. Tap an answer."), .init(id: "review", words: "Bigger questions open up first."), .init(id: "allow", words: "Read it, then allow it once.")]
        coach.run((hasQuestions ? asks : []) + [.init(id: "write", words: "Tell an agent something.")], after: 1.4)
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
        case "ask", "question": if let need = shown.needs.first(where: { ($0.projectID == project.id) == (name == "ask") }) { open(need) }
        case "write": write()
        case "setUp": sheet = .setUp
        case "macs": sheet = .macs
        default: break
        }
    }
    #endif

    /// A tap on an alert. The question asks the Mac itself and says so if it is over; its chat is behind it.
    func open(_ alert: PhoneAlert?) {
        if demo != nil { stopLookingAround() }
        sheet = nil
        asking = nil
        isWriting = false
        coach.stop()
        AgentsFirstRun.shared.giveWay(self)
        guard let alert, let place = macs.place(of: alert) else { path = []; return }
        path = [place.link.project(place.project).map { page(of: place.chat, in: $0, on: place.link.id) } ?? .chat(mac: place.link.id, project: place.project, place.chat)]
        ask(Asking(mac: place.link.id, project: place.project, chat: place.chat))
    }

    func ask(_ asking: Asking) {
        opened += 1
        stopWriting()
        self.asking = asking
        coach.did("review")
    }

    func isShowing(_ chat: UUID?) -> Bool {
        if let asking { return asking.chat == chat }
        return if case .chat(_, _, let shown) = path.last { shown == chat } else { false }
    }

    /// From the first page.
    func open(_ need: PhoneNeed) {
        // What isn't a question stands in the chat: why it stopped, what its browser waits for.
        if need.isQuestion { ask(Asking(mac: need.mac, project: need.projectID, chat: need.thread.id, place: NeedDeck.place(need.id))) }
        else { path = [need.project.map { page(of: need.thread.id, in: $0, on: need.mac) } ?? .chat(mac: need.mac, project: need.projectID, need.thread.id)] }
    }

    /// Where a message is that didn't arrive.
    func open(_ message: PhoneLink.Outgoing, on link: PhoneLink) {
        if let project = link.project(message.project) { path = [message.chat.map { page(of: $0, in: project, on: link.id) } ?? .project(mac: link.id, project.id)] }
        else if let chat = message.chat { path = [.chat(mac: link.id, project: message.project, chat)] }
    }

    func page(of chat: UUID, in project: RemoteProject, on mac: UUID) -> Page {
        chat == project.coordinator?.id ? .project(mac: mac, project.id) : .chat(mac: mac, project: project.id, chat)
    }
}
