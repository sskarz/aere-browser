//
//  PhoneDemo.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) A Mac that isn't there: "Look Around First" shows the app with it before anything is set up, and the
//  screens are tested with it. It speaks the real handshake and the real wire, so the app doesn't know the difference. Nothing
//  leaves the phone.
//

import AereAgentKit
import AereAlertKit
import Foundation

public final class PhoneDemo: @unchecked Sendable {
    private static let project = UUID(), bakery = UUID(), server = UUID()
    private static let lead = UUID(), t3 = UUID(), t4 = UUID(), bakeryLead = UUID()

    private let queue = DispatchQueue(label: "aere.phone.demo")
    private let identity = RemoteIdentity()
    // From here on only on `queue`.
    private var streams: [UUID: RemoteStream]
    private var line: Line?
    private var isInstalled = false, isRefused = false, isAnswered = false

    @MainActor public static func macs() -> PhoneMacs {
        let demo = PhoneDemo(), keys = InMemoryPhoneKeys(), key = RemoteSSHKey()
        let route = RemoteOwnKeyRoute(user: "demo", addresses: ["demo.invalid"], hostKey: key.publicLine)
        let mac = PhoneMac(name: "Mac mini", host: demo.identity.id, route: route)
        _ = keys.save(key.secret, as: mac.keyName)
        return PhoneMacs([mac], world: PhoneWorld(keys: keys, name: "iPhone") { _, _ in Line(demo) })
    }

    private init() { streams = Self.chats().mapValues { RemoteStream($0) } }

    // MARK: What is on it

    private static func entry(_ id: Int, _ kind: String, _ text: String) -> RemoteEntry { RemoteEntry(id: id, kind: kind, text: text) }
    private static func activity(_ id: Int, _ steps: String..., isRunning: Bool = false) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "activity", text: isRunning ? "" : steps.joined(separator: ", "))
        entry.activity = RemoteActivity(tools: steps.enumerated().map { index, step in
            RemoteTool(id: "\(id).\(index)", title: step, kind: "other", status: isRunning && index == steps.count - 1 ? "inProgress" : "completed")
        }, isRunning: isRunning)
        return entry
    }

    private static func chats() -> [UUID: RemoteChat] {
        func chat(_ id: UUID, _ project: UUID, _ title: String, isLead: Bool = false, status: String, _ entries: [RemoteEntry]) -> RemoteChat {
            RemoteChat(id: id, project: project, revision: 1,
                       state: RemoteChatState(title: title, agent: "claude", agentName: "Claude Code", isCoordinator: isLead, status: status), entries: entries)
        }
        var t4 = chat(Self.t4, project, "New photo grid", status: "needsYou", [
            entry(1, "user", "The grid loads full-size photos. Make small ones once and show those."),
            activity(2, "Read 6 files", "Changed PhotoGrid.tsx and thumbs.ts"),
            entry(3, "agent", "Resizing in the browser is slow. The **sharp** package makes the small photos when the site is built:\n\n- 214 photos, once\n- about 40 KB each instead of 3 MB"),
        ])
        t4.entries[0].from = "the coordinator"
        var tool = RemoteTool(id: "install", title: "npm install sharp", kind: "execute", status: "pending")
        tool.detail = #"{"command":"npm install sharp","description":"Install the sharp package"}"#
        t4.state.ask = RemoteAsk(id: "perm-demo-1", tool: tool, options: [
            .init(id: "always", name: "Always Allow", kind: "allow_always"), .init(id: "once", name: "Allow", kind: "allow_once"), .init(id: "no", name: "Reject", kind: "reject_once"),
        ])
        var bakery = chat(bakeryLead, Self.bakery, "Bakery app", isLead: true, status: "needsYou", [
            entry(1, "user", "Let people order bread for the next morning."),
            entry(2, "agent", "The order page works. One thing is yours to decide before I go on."),
        ])
        let question = AgentChatQuestion(text: "How should orders be paid?", options: [
            .init(label: "Pay at pickup (Recommended)", detail: "Ready today."), .init(label: "Card online", detail: "Needs a payment account first."),
        ], allowsOther: true)
        bakery.state.ask = RemoteAsk(id: "q-demo-1", tool: RemoteTool(id: "q", title: "Question", kind: "other", status: "pending"),
                                     options: [.init(id: "choice.0", name: "Pay at pickup (Recommended)", kind: "allow_once"), .init(id: "choice.1", name: "Card online", kind: "allow_once"),
                                               .init(id: AgentChatQuestion.skipID, name: "Skip", kind: "reject_once")], question: question)
        return [
            lead: chat(lead, project, "Field Notes", isLead: true, status: "ready", [
                entry(1, "user", "Fix the login test and make the photo grid faster. Two threads is fine."),
                activity(2, "Started t3 and t4"),
                entry(3, "agent", "t3 fixed the login test. It expected yesterday\u{2019}s date. All 42 tests pass.\n\nt4 is on the photo grid and asks you something."),
            ]),
            t3: chat(t3, project, "Fix the login test", status: "ready", [
                entry(1, "user", "The login test fails since this morning. Find out why and fix it."),
                activity(2, "Read login.test.ts", "Ran the tests"),
                entry(3, "agent", "The test compared with a fixed date. It takes today\u{2019}s now:\n\n```ts\nconst today = new Date().toISOString().slice(0, 10)\nexpect(session.day).toBe(today)\n```\n\nAll 42 tests pass."),
            ]),
            Self.t4: t4, bakeryLead: bakery,
        ]
    }

    private func projects() -> RemoteProjects {
        func thread(_ id: UUID, _ label: String?, _ title: String, _ group: String, _ line: String, minutes: Double) -> RemoteThread {
            RemoteThread(id: id, label: label, title: title, agent: "claude", agentName: "Claude Code", group: group, line: line, since: Date().addingTimeInterval(-60 * minutes))
        }
        let asks = !isInstalled && !isRefused
        return RemoteProjects([
            RemoteProject(id: Self.project, name: "Field Notes", icon: "stamp:leaf:moss", folderLine: "field-notes, own copy per thread", needsYou: asks ? 1 : 0,
                          coordinator: thread(Self.lead, nil, "Field Notes", "idle", "t3 fixed the login test.", minutes: 12),
                          threads: [thread(Self.t4, "t4", "New photo grid", asks ? "needsYou" : "working", asks ? "Asks: npm install sharp" : isInstalled ? "Making small photos" : "Looking for another way", minutes: 2),
                                    thread(Self.t3, "t3", "Fix the login test", "review", "All 42 tests pass", minutes: 50)]),
            RemoteProject(id: Self.bakery, name: "Bakery app", icon: "stamp:heart:ochre", folderLine: "bakery", needsYou: isAnswered ? 0 : 1,
                          coordinator: thread(Self.bakeryLead, nil, "Bakery app", isAnswered ? "working" : "needsYou", isAnswered ? "Building the order page" : "How should orders be paid?", minutes: 9)),
            RemoteProject(id: Self.server, name: "Home server", icon: "stamp:bolt:blue", folderLine: "home-server"),
        ])
    }

    // MARK: What it does

    private func take(_ request: RemoteRequest) {
        switch request {
        case .ping: line?.send(.pong)
        case .watch(let id, _, let most):
            guard let chat = streams[id]?.chat else { line?.send(.gone(chat: id)); return }
            line?.send(.chat(most.map { chat.ending($0) } ?? chat))
        case .send(let press, let project, let chat, let text):
            done(press)
            let key = chat ?? [Self.project: Self.lead, Self.bakery: Self.bakeryLead][project] ?? Self.lead
            say(text, kind: "user", in: key)
            work(in: key, step: "Reading your message", then: "Got it. This Mac is only here to look around with: on yours, an agent would start now.")
        case .answer(let press, let chat, _, let option, _):
            done(press)
            guard streams[chat]?.chat.state.ask != nil else { return }
            if chat == Self.t4 { if option == "once" { isInstalled = true } else { isRefused = true } } else { isAnswered = true }
            change(chat) { $0.state.ask = nil }
            line?.send(.projects(projects()))
            if chat == Self.bakeryLead { work(in: chat, step: "Building the order page", then: "Thanks. The order page follows your answer now.") }
            else if isInstalled { work(in: chat, step: "Installing sharp", then: "Installed. Making 214 small photos now.") }
            else { work(in: chat, step: "Looking for another way", then: "Fine, without the package. I\u{2019}ll make them with a small script of our own.") }
        case .stop(let press, let chat):
            done(press)
            change(chat) { $0.state.status = "ready"; if $0.entries.last?.kind == "activity" { $0.entries[$0.entries.count - 1].activity?.isRunning = false } }
        default: if let press = request.pressID { done(press) }
        }
    }

    private func done(_ press: String) { line?.send(.done(id: press, problem: nil)) }

    private func change(_ id: UUID, _ body: (inout RemoteChat) -> Void) {
        guard var next = streams[id]?.chat else { return }
        body(&next)
        if let change = streams[id]?.update(to: next) { line?.send(.changed(change)) }
    }

    private func say(_ text: String, kind: String, in id: UUID) {
        change(id) { $0.entries.append(Self.entry(($0.entries.last?.id ?? 0) + 1, kind, text)) }
    }

    private func work(in id: UUID, step: String, then text: String) {
        change(id) {
            $0.state.status = "working"
            $0.entries.append(Self.activity(($0.entries.last?.id ?? 0) + 1, step, isRunning: true))
        }
        queue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, streams[id]?.chat.state.status == "working" else { return }
            change(id) { chat in
                for index in chat.entries.indices where chat.entries[index].activity?.isRunning == true {
                    chat.entries[index].activity?.isRunning = false
                    chat.entries[index].text = step
                }
                chat.state.status = "ready"
            }
            say(text, kind: "agent", in: id)
        }
    }

    private final class Line: PhonePipe, @unchecked Sendable {
        let events: AsyncStream<PhonePipeEvent>
        private let out: AsyncStream<PhonePipeEvent>.Continuation
        private let demo: PhoneDemo
        private var shake: RemoteHostHandshake
        private var isIn = false
        private var number = 0

        init(_ demo: PhoneDemo) {
            self.demo = demo
            (events, out) = AsyncStream.makeStream(of: PhonePipeEvent.self)
            shake = RemoteHostHandshake(identity: demo.identity, name: "Mac mini")
            out.yield(.opened)
        }

        func send(_ event: RemoteEvent) {
            number += 1
            out.yield(.line(RemoteWire.line(RemoteNumbered(n: number, event: event))))
        }

        func send(_ line: Data) {
            demo.queue.async { [self] in
                if isIn { return RemoteWire.read(RemoteRequest.self, from: line).map(demo.take) ?? () }
                guard let greeting = RemoteWire.read(RemoteGreeting.self, from: line) else { return }
                switch shake.receive(greeting) {
                case .send(let next): out.yield(.line(RemoteWire.line(next)))
                case .refuse(let why): out.yield(.line(RemoteWire.line(RemoteGreeting.refused(why))))
                case .proved:
                    isIn = true
                    demo.line = self
                    out.yield(.line(RemoteWire.line(RemoteGreeting.welcome(app: "demo"))))
                    send(.projects(demo.projects()))
                }
            }
        }

        func close() { out.finish() }
    }
}
