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
    private static let project = UUID(), bakery = UUID(), server = UUID(), recipes = UUID()
    private static let lead = UUID(), t3 = UUID(), t4 = UUID(), bakeryLead = UUID(), serverLead = UUID()
    private static let trip = UUID(), taxes = UUID(), fonts = UUID()

    private let queue = DispatchQueue(label: "aere.phone.demo")
    private let identity = RemoteIdentity()
    // From here on only on `queue`.
    private var streams: [UUID: RemoteStream]
    private var line: Line?
    private var isInstalled = false
    private let start = Date()
    /// Those outside projects, the one used last first, and since when.
    private var plain: [(id: UUID, since: Date)] = [(trip, 25.0), (taxes, 1_560), (fonts, 8_640)].map { ($0.0, Date().addingTimeInterval(-60 * $0.1)) }
    private var said: RemoteProjects?
    /// What the person did to them.
    private var names: [UUID: String] = [:]
    /// Projects made here, the newest first.
    private var made: [(id: UUID, name: String, folder: String, lead: UUID)] = []
    private var newFolders: [String] = []
    /// Threads that were started here, the newest first.
    private var threads: [(id: UUID, project: UUID)] = []
    private var resolved: Set<UUID> = []
    private var pinned: Set<UUID> = []
    private var muted: Set<UUID> = []
    private var isBroughtIn = false
    private var archived: Set<UUID> = [recipes]
    private var deleted: Set<UUID> = []
    private var icons: [UUID: String] = [:]
    private var artifacts = PhoneDemoArtifact.all(chat: trip, project: project, threads: (t4, t3))
    /// How the projects are set up, where that was changed.
    private var setups: [UUID: RemoteProjectSettings] = [:]
    /// What a new chat with each agent starts with, and what the chats are on.
    private var usual = ["claude": PhoneDemo.claude, "codex": PhoneDemo.codex, "opencode": PhoneDemo.openCode]
    /// (Whatever is typed here goes nowhere.)
    private var keys = [
        "claude": RemoteKeys(services: [.init(id: "anthropic", name: "Anthropic")], isSignIn: true),
        "codex": RemoteKeys(services: [.init(id: "openai", name: "OpenAI", endsSignIn: "ChatGPT")], isSignIn: true),
        "opencode": RemoteKeys(services: [.init(id: "openrouterKey", name: "OpenRouter", shown: "sk-or-\u{2026}9c1e"), .init(id: "anthropic", name: "Anthropic"), .init(id: "openai", name: "OpenAI"), .init(id: "gemini", name: "Google Gemini"), .init(id: "local", name: "Your own server", isAddress: true)]),
    ]
    /// Its Settings: what isn't in `usual`, and the modes in which an agent never asks that new chats there start in.
    private var settings = RemoteAgentSettings(agents: [], answersProjects: false, projectDefaults: .init(coordinatorAgent: "claude", threadAgent: "codex"))
    private var freeModes: [String: String] = [:]
    private var followsSettings = false
    private var picked: [UUID: [RemoteOption]] = [:]
    /// The pictures of websites that the person pressed.
    private var pressed: Set<String> = []
    #if DEBUG
    private var tries: [String: Int] = [:]
    private var answers = 0
    private var talksLong = false
    /// Of each chat: the words of a turn that was stopped, or that a new message ended, don't come any more.
    private var turns: [UUID: Int] = [:]
    #endif
    private var files: [UUID: (name: String, data: Data)] = [:]
    /// Nil: it says nothing about updates.
    private var update: RemoteUpdate?
    /// It restarts for one.
    private var isAway = false

    /// Those that have to be signed in again, and since when the others end.
    private var signedOut: [RemoteSignInOffer] = []
    private var signIn: RemoteSignIn?

    /// This phone was allowed its terminal.
    /// What the somebody at the pretend Mac allowed so far.
    private var given = RemoteGrants.none
    /// (Screen and terminal) Its screen, which the app draws: the picture is made with Apple's own encoder. Nil: it has none to offer.
    @MainActor public static var openScreen: ((RemoteBytesEnd, RemoteScreenOpening) -> Void)?
    /// Somebody there said yes to that.
    @MainActor public internal(set) static var mayControl = false
    @MainActor private lazy var terminals = PhoneDemoTerminals(folder: { [weak self] in self?.folder(of: $0) }, say: { [weak self] in
        self?.send(.stream($0, $1))
    }, saysList: { [weak self] in self?.send(.terminals($0)) })

    /// `everyKind`: with the chat that has every picture, video and sound there can be (`PhoneDemoKinds`, only in Debug builds).
    /// `hasUpdate`: with a newer Aere, and a newer Codex (the same). `signedOut`: with agents whose sign-in ended (the same). `talksLong`: an answer
    /// in a chat takes half a minute to come, with steps between its words (the same).
    @MainActor public static func macs(everyKind: Bool = false, hasUpdate: Bool = false, talksLong: Bool = false, signedOut: [RemoteSignInOffer] = []) -> PhoneMacs {
        let demo = PhoneDemo(), keys = InMemoryPhoneKeys(), key = RemoteSSHKey()
        #if DEBUG
        if hasUpdate {
            demo.update = RemoteUpdate(running: .init(name: "Beta 53", build: "1"), offer: .init(name: "Beta 54", build: "2"),
                                       agents: [.init(id: "codex", name: "Codex", version: "0.180.0", newer: "0.181.2")])
        }
        demo.signedOut = signedOut
        demo.talksLong = talksLong
        if everyKind {
            demo.streams[PhoneDemoKinds.chat] = RemoteStream(PhoneDemoKinds.talk())
            demo.plain.insert((PhoneDemoKinds.chat, Date()), at: 0)
        }
        #endif
        let route = RemoteOwnKeyRoute(user: "demo", addresses: ["demo.invalid"], hostKey: key.publicLine)
        let mac = PhoneMac(name: "Mac mini", host: demo.identity.id, route: route)
        _ = keys.save(key.secret, as: mac.keyName)
        return PhoneMacs([mac], world: PhoneWorld(keys: keys, name: "iPhone") { _, _ in Line(demo) })
    }

    private init() {
        streams = Self.chats().mapValues { chat in
            var chat = chat
            if chat.state.folders == nil { chat.state.folders = [] }
            return RemoteStream(chat)
        }
    }

    // MARK: What is on it

    private static let maxPlan = AgentPay(.plan, "Max plan"), plusPlan = AgentPay(.plan, "Plus plan")
    private static let claude = [
        RemoteOption(id: "model", name: "Model", kind: "model", value: "opus", choices: [
            .init(value: "fable", name: "Fable 5.2", pay: maxPlan), .init(value: "opus", name: "Opus 5.6", pay: maxPlan), .init(value: "sonnet", name: "Sonnet 5.6", pay: maxPlan),
            .init(value: "haiku", name: "Haiku 5.5", pay: maxPlan),
        ]),
        RemoteOption(id: "mode", name: "Mode", kind: "mode", value: "auto", choices: [
            .init(value: "auto", name: "Auto", line: "Works on its own, asks only when something is risky"), .init(value: "default", name: "Manual", line: "Asks before it changes or runs anything"),
            .init(value: "plan", name: "Plan", line: "Plans and reads, changes nothing"), .init(value: "bypass", name: "Bypass Permissions", line: "Never asks", onlyThere: true),
        ]),
        RemoteOption(id: "effort", name: "Think", kind: "thought_level", value: "medium", choices: [
            .init(value: "low", name: "Low"), .init(value: "medium", name: "Medium"), .init(value: "high", name: "High"), .init(value: "max", name: "Max"),
        ]),
    ]
    private static let codex = [
        RemoteOption(id: "model", name: "Model", kind: "model", value: "standard", choices: [
            .init(value: "standard", name: "GPT-6", pay: plusPlan), .init(value: "small", name: "GPT-6 Luna", pay: plusPlan),
        ]),
        RemoteOption(id: "mode", name: "Permissions", kind: "mode", value: "auto", choices: [
            .init(value: "read-only", name: "Read only", line: "Asks before any change"), .init(value: "ask", name: "Ask for approval", line: "Works in its folder, asks you for the rest"),
            .init(value: "auto", name: "Auto", line: "Works in its folder, Codex checks the rest"), .init(value: "full-access", name: "Full access", line: "Everything on this computer, never asks", onlyThere: true),
        ]),
    ]

    private static let agents = [("claude", "Claude Code"), ("codex", "Codex"), ("opencode", "OpenCode")]
    private static func name(of agent: String?) -> String { agents.first { $0.0 == agent }?.1 ?? "Claude Code" }
    private static let openCode = [
        RemoteOption(id: "model", name: "Model", kind: "model", value: "opencode/big-pickle", choices: [
            .init(value: "opencode/big-pickle", name: "OpenCode / Big Pickle"), .init(value: "openrouter/auto", name: "OpenRouter / Auto"),
        ]),
        RemoteOption(id: "mode", name: "Mode", kind: "mode", value: "build", choices: [.init(value: "plan", name: "Plan", line: "Changes nothing"), .init(value: "build", name: "Build", line: "Works as its own settings say")]),
    ]

    private static let home = "/Users/you"
    /// Folder by folder, with what is in it. Those that are git projects.
    private static let disk = ["": ["Desktop", "Documents", "Downloads", "Pictures", "code"], "code": ["bakery", "field-notes", "home-server"], "Documents": ["Letters", "Receipts"],
                               "Pictures": ["Garden", "Porto"]]
    private static let git: Set = ["code/bakery", "code/field-notes"]

    private static func folder(_ path: String) -> RemoteFolders.Folder {
        .init(path: home + "/" + path, name: path.split(separator: "/").last.map(String.init) ?? path, isGit: git.contains(path) ? true : nil)
    }

    /// `path`: whole.
    private static func inChat(_ path: String, ownCopy: Bool? = nil, waits: Bool = false, isFirst: Bool = false) -> RemoteChatFolder {
        let folder = folder(String(path.dropFirst(home.count + 1))), isGit = folder.isGit == true
        return RemoteChatFolder(path: path, name: folder.name, ownCopy: isGit ? ownCopy ?? true : nil, isOpen: isGit && !isFirst ? true : nil, waits: waits ? true : nil, isFirst: isFirst ? true : nil)
    }

    /// `new`: made from the phone.
    private static func folders(_ path: String?, with new: [String]) -> RemoteFolders {
        let whole = path.map { RemoteFolderLook.whole($0, home: home) } ?? home
        guard whole == home || whole.hasPrefix(home + "/") else { return RemoteFolders(path: whole, parent: home, folders: [], problem: "There is only a home folder on this Mac.") }
        let place = String(whole.dropFirst(home.count + 1)), parent = whole == home ? nil : (whole as NSString).deletingLastPathComponent
        return RemoteFolders(path: whole, parent: parent, recent: path == nil ? ["code/field-notes", "Documents/Receipts"].map(folder) : nil,
                             folders: ((disk[place] ?? []).map { folder(place.isEmpty ? $0 : place + "/" + $0) } + new.filter { ($0 as NSString).deletingLastPathComponent == whole }.map { folder(String($0.dropFirst(home.count + 1))) })
                                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    private static func entry(_ id: Int, _ kind: String, _ text: String, from: String? = nil) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: kind, text: text)
        entry.from = from
        return entry
    }
    /// One of Aere's cards, as the Mac sends it.
    private static func note(_ id: Int, _ kind: String, _ parts: [String: Any], _ words: String) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "card", text: words)
        entry.card = (try? JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "kind": [kind: parts]])).map { String(decoding: $0, as: UTF8.self) }
        return entry
    }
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
        t4.state.turnSeconds = 120
        (t4.state.folder, t4.state.isOwnCopy) = ("~/code/field-notes", true)
        var tool = RemoteTool(id: "install", title: "npm install sharp", kind: "execute", status: "pending")
        tool.detail = #"{"command":"npm install sharp","description":"Install the sharp package"}"#
        t4.state.ask = RemoteAsk(id: "perm-demo-1", tool: tool, options: [
            .init(id: "always", name: "Always allow npm install", kind: "allow_always"), .init(id: "once", name: "Allow", kind: "allow_once"), .init(id: "no", name: "Reject", kind: "reject_once"),
        ])
        var bakery = chat(bakeryLead, Self.bakery, "Bakery app", isLead: true, status: "needsYou", [
            entry(1, "user", "Let people order bread for the next morning."),
            entry(2, "agent", "The order page works. One thing is yours to decide before I go on."),
        ])
        bakery.state.turnSeconds = 540
        bakery.state.folder = "~/code/bakery"
        let question = AgentChatQuestion(text: "How should orders be paid?", options: [
            .init(label: "Pay at pickup (Recommended)", detail: "Ready today."), .init(label: "Card online", detail: "Needs a payment account first."),
        ], allowsOther: true)
        bakery.state.ask = RemoteAsk(id: "q-demo-1", tool: RemoteTool(id: "q", title: "Question", kind: "other", status: "pending"),
                                     options: [.init(id: "choice.0", name: "Pay at pickup (Recommended)", kind: "allow_once"), .init(id: "choice.1", name: "Card online", kind: "allow_once"),
                                               .init(id: AgentChatQuestion.skipID, name: "Skip", kind: "reject_once")], question: question)
        func inFolder(_ folder: String, _ chat: RemoteChat) -> RemoteChat {
            var chat = chat
            chat.state.folder = folder
            chat.state.folders = [Self.inChat(RemoteFolderLook.whole(folder, home: home), ownCopy: false, isFirst: true)]
            return chat
        }
        return [
            lead: chat(lead, project, "Field Notes", isLead: true, status: "ready", [
                entry(1, "user", "Fix the login test and make the photo grid faster. Two threads is fine."),
                activity(2, "Read the project"),
                note(3, "threadStarted", ["thread": t3.uuidString, "label": "t3", "agent": "claude", "title": "Fix the login test"], "Started t3"),
                note(4, "threadStarted", ["thread": Self.t4.uuidString, "label": "t4", "agent": "claude", "title": "New photo grid"], "Started t4"),
                entry(5, "agent", "I split this into two threads, so they can work side by side."),
                note(6, "asked", ["thread": Self.t4.uuidString, "name": "t4 \u{00B7} New photo grid", "text": "Keep the full-size photos for the page of a single one, please."], "Wrote to t4"),
                note(7, "report", ["thread": t3.uuidString, "from": "t3 \u{00B7} Fix the login test", "text": "The test compared with a fixed date and now takes today\u{2019}s. All 42 tests pass."], "t3 reported back"),
                activity(8, "Read login.test.ts", "Ran the tests"),
                entry(9, "agent", "t3 fixed the login test. It expected yesterday\u{2019}s date. All 42 tests pass.\n\nt4 is on the photo grid and asks you something."),
            ]),
            t3: chat(t3, project, "Fix the login test", status: "ready", [
                entry(1, "user", "Do this", from: PhoneChatRow.relay),
                entry(2, "user", "The login test fails since this morning. Find out why and fix it.", from: PhoneChatRow.forwarded),
                activity(3, "Read login.test.ts", "Ran the tests"),
                note(4, "reportedBack", ["at": Date(timeIntervalSinceNow: -3000).timeIntervalSinceReferenceDate], "Reported back"),
                entry(5, "agent", "The test compared with a fixed date. It takes today\u{2019}s now:\n\n```ts\nconst today = new Date().toISOString().slice(0, 10)\nexpect(session.day).toBe(today)\n```\n\nAll 42 tests pass."),
            ]),
            Self.t4: t4, bakeryLead: bakery,
            trip: chat(trip, RemoteWire.noProject, "A weekend in Porto", status: "ready", [
                entry(1, "user", "Plan two days in Porto, mostly on foot, with one rainy afternoon."),
                activity(2, "Searched the web", "Read 5 pages"),
                PhoneDemoArtifact.card(3),
                entry(4, "agent", "**Saturday:** Ribeira in the morning, then over the bridge to Gaia.\n\n![The bridge](\(PhoneDemoPictures.bridge))\n\n**Sunday:** Foz by the sea. If it rains, the Soares dos Reis museum is open until 18:00.\n\n![The museum\u{2019}s garden](\(PhoneDemoPictures.garden))"),
            ]),
            taxes: inFolder("~/Documents/Receipts", chat(taxes, RemoteWire.noProject, "Sort the receipts folder", status: "ready", [
                entry(1, "user", "Name the receipts in Downloads by date and shop."),
                activity(2, "Read 31 files", "Renamed 31 files"),
                entry(3, "agent", "All 31 have a name like `2026-03-14 Bakery.pdf` now. Two had no date, so I left them as they were."),
            ])),
            fonts: chat(fonts, RemoteWire.noProject, "Which font is on this poster?", status: "ready", [
                entry(1, "user", "Which font is in poster.png on the desktop?"),
                entry(2, "agent", "It looks like **Cooper Black**. The low, round lowercase letters give it away."),
            ]),
        ]
    }

    private func projects() -> RemoteProjects {
        /// As its chat is now. `asks`: what the line says while it waits for the person.
        func thread(_ id: UUID, _ title: String, label: String? = nil, asks: String = "", rests: String = "idle", minutes: Double) -> RemoteThread? {
            guard let chat = streams[id]?.chat else { return nil }
            let isWorking = chat.state.status == "working"
            let line = chat.state.ask != nil ? asks : isWorking ? chat.entries.last?.activity?.tools.last?.title ?? "" : chat.entries.last { $0.kind == "agent" }.map { RemoteNames.oneLine($0.text, limit: 90) } ?? ""
            var row = RemoteThread(id: id, label: label, title: names[id] ?? title, agent: chat.state.agent, agentName: chat.state.agentName,
                                group: resolved.contains(id) ? "resolved" : chat.state.ask != nil ? "needsYou" : isWorking ? "working" : rests,
                                line: line, since: start.addingTimeInterval(-60 * minutes), question: chat.state.ask.map { "\(id.uuidString)|\($0.id)" })
            if id == Self.t3, !isBroughtIn, !isWorking { row.merge = RemoteMerge(into: "main", commits: 2, commit: "2f1c") }
            if pinned.contains(id) { row.isPinned = true }
            return row
        }
        func project(_ id: UUID, _ name: String, _ icon: String, _ folder: String, _ lead: RemoteThread?, _ threads: [RemoteThread?] = []) -> RemoteProject {
            let new = self.threads.filter { $0.project == id }.map { one in
                var row = thread(one.id, streams[one.id]?.chat.state.title ?? "", minutes: 0)
                if let state = streams[one.id]?.chat.state {
                    row?.agent = state.agent
                    row?.agentName = state.agentName
                }
                return row
            }
            let threads = (new + threads).compactMap { $0 }
            return RemoteProject(id: id, name: names[id] ?? name, icon: icons[id] ?? icon, folderLine: folder, needsYou: ([lead].compactMap { $0 } + threads).filter { $0.group == "needsYou" }.count, coordinator: lead, threads: threads, isMuted: muted.contains(id) ? true : nil)
        }
        let all = (made.map { project($0.id, $0.name, "stamp:star:plum", $0.folder, thread($0.lead, $0.name, minutes: 0)) } + [
            project(Self.project, "Field Notes", "stamp:leaf:moss", "field-notes, own copy per thread", thread(Self.lead, "Field Notes", minutes: 12),
                    [thread(Self.t4, "New photo grid", label: "t4", asks: "Asks: npm install sharp", minutes: 2), thread(Self.t3, "Fix the login test", label: "t3", rests: "review", minutes: 50)]),
            project(Self.bakery, "Bakery app", "stamp:heart:ochre", "bakery", thread(Self.bakeryLead, "Bakery app", asks: "How should orders be paid?", minutes: 9)),
            project(Self.server, "Home server", "stamp:bolt:blue", "home-server", thread(Self.serverLead, "Home server", minutes: 0)),
            project(Self.recipes, "Recipe cards", "stamp:book:red", "Documents/Letters", nil),
        ]).filter { !deleted.contains($0.id) }
        return RemoteProjects(all.filter { !archived.contains($0.id) }, agents: Self.agents.map { RemoteAgent(kind: $0.0, name: $0.1) }, chats: plain.compactMap { one in
            guard let state = streams[one.id]?.chat.state, var row = thread(one.id, state.title, minutes: 0) else { return nil }
            (row.agent, row.agentName, row.since) = (state.agent, state.agentName, one.since)
            return row
        }, takesPicks: true, showsMedia: true, saysUsage: true, keepsNotes: true, switchesAgents: true, takesEdits: true, takesPins: true, takesFiles: true, startsThreads: true, makesProjects: true, changesProjects: true, showsArtifacts: true, listsArtifacts: true, setsUpProjects: true, archived: all.filter { archived.contains($0.id) }.map { RemoteProject(id: $0.id, name: $0.name, icon: $0.icon) }, signIns: signedOut, switchesProjectAgents: true, makesFolders: true, takesFreeModes: true, takesSettings: true, takesFolders: true, pluginAgents: PhoneDemoPlugins.agents)
    }

    // MARK: Another agent

    /// The line where it takes over, as a Mac writes it.
    private static func pickUp(from before: RemoteChat, id: Int, ending: String) -> RemoteEntry {
        func words(_ entry: RemoteEntry?) -> String? { entry.flatMap { $0.text.isEmpty ? nil : $0.text } }
        let asked = before.entries.filter { $0.kind == "user" && $0.from == nil }, first = words(asked.first), final = words(asked.last)
        var parts = [AgentPickUp.start + "\(before.state.title)\" (\(before.state.agentName))."]
        if let folder = before.state.folder { parts.append(AgentPickUp.workIn + folder + ".") }
        if let first { parts.append(AgentPickUp.asked + first) }
        if let final, final != first { parts.append(AgentPickUp.askedLast + final) }
        if let answer = words(before.entries.last { $0.kind == "agent" }) { parts.append(AgentPickUp.gotTo + answer) }
        // (As a Mac's note goes on: without it what follows was read as the end of the answer.)
        parts.append(AgentPickUp.summary + "Aere's earlier_chat tool has the whole earlier chat, word for word.")
        return entry(id, "user", (parts + [ending]).joined(separator: "\n\n"), from: "your chat with " + before.state.agentName)
    }

    /// A project's thread or its coordinator goes on with it, and stays the chat it is.
    private func handOn(_ chat: UUID, to next: RemoteNextAgent) {
        guard let before = streams[chat]?.chat, before.state.agent != next.agent else { return }
        picked[chat] = (usual[next.agent] ?? []).map { option in
            var option = option
            if let value = next.picks[option.id], option.takes(value) { option.value = value }
            return option
        }
        change(chat) {
            $0.entries.append(Self.pickUp(from: before, id: ($0.entries.map(\.id).max() ?? 0) + 1, ending: AgentPickUp.messageFollows))
            ($0.state.agent, $0.state.agentName) = (next.agent, Self.name(of: next.agent))
        }
        sayOptions(of: chat)
        sayProjects()
    }

    // MARK: Signing in

    private func take(_ ask: RemoteSignInAsk, run: UUID) {
        func say(_ step: RemoteSignIn.Step, after seconds: Double = 0) {
            queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, let now = signIn, now.run == run else { return }
                signIn?.step = step
                line?.send(.signIn(RemoteSignIn(run: run, agent: now.agent, step: step)))
                guard case .done = step else { return }
                signedOut.removeAll { $0.agent == now.agent }
                sayProjects()
            }
        }
        switch ask {
        case .start(let agent):
            signIn = RemoteSignIn(run: run, agent: agent, step: .starting)
            say(.starting)
            switch agent {
            case "codex": say(.page(.init(address: URL(string: "https://auth.openai.com/codex/device")!, code: "8F3C-2D91")), after: 0.8)
            case "opencode": say(.choose([.init(id: "openai", name: "OpenAI"), .init(id: "github-copilot", name: "GitHub Copilot")]), after: 0.8)
            case "antigravity": say(.page(.init(address: URL(string: "https://accounts.google.com/")!, takesCode: true)), after: 0.8)
            default: say(.page(.init(address: URL(string: "https://claude.ai/")!, takesCode: true)), after: 0.8)
            }
        case .pick(let one):
            say(.starting)
            say(.page(.init(address: URL(string: one == "openai" ? "https://auth.openai.com/codex/device" : "https://github.com/login/device")!, code: "5B7E-90AC")), after: 0.8)
        // What a test can write to see the other ends.
        case .code("other"): say(.otherAccount(was: "sa\u{2026}@example.com", now: "sam.work@example.com"), after: 0.8)
        case .code("wrong"):
            guard case .page(var page)? = signIn?.step else { return }
            say(.checking)
            page.said = "Invalid code. Please make sure the full code was copied."
            say(.page(page), after: 0.8)
        case .code:
            say(.checking)
            say(.done(account: "sam@example.com"), after: 1)
        case .stop: signIn = nil
        }
    }

    // MARK: Plugins

    private var kit = PhoneDemoPlugins()
    private var followedPlugins: String?
    private func sayPlugins() { if let followedPlugins { line?.send(.plugins(kit.look(at: followedPlugins))) } }

    private func look(at project: UUID) -> RemoteProjectSettings {
        var setup = setups[project] ?? Self.setup(of: project)
        setup.agentItems = kit.items(in: project)
        return setup
    }

    // MARK: Notes

    private static let owner = UUID()
    private var remembers = true
    private var followsNotes = false
    private var notes: [(note: RemoteNote, text: String, owner: UUID)] = [
        ("writing-style.md", "Writing style", "Short sentences, no exclamation marks. Sign as M.", "Claude Code", 0.6),
        ("photo-folders.md", "Photo folders", "Day first, then the camera, then the number.\n\nThe old names are kept in old-names.txt.", "Claude Code", 2),
        ("the-fan.md", "The fan", "It is loud when the backup runs at 11 PM. Nothing is broken.", "Codex", 50),
        ("garden.md", "Garden", "Two beds, 1.2 by 3 m. No mint: it takes over.", nil, 96),
        ("photos.md", "Photos", "The originals stay in photos/raw. Small ones are made when the site is built.", "Claude Code", 1),
    ].map { file, name, text, agent, hours in
        (RemoteNote(file: file, name: name, line: PhoneDemo.line(of: text), by: agent.map { "Saved by \($0)" } ?? "Saved by you", changed: Date().addingTimeInterval(-3600 * hours)), text, file == "photos.md" ? PhoneDemo.project : PhoneDemo.owner)
    }
    private var binned: [String: (note: RemoteNote, text: String, owner: UUID)] = [:]

    private static func line(of text: String) -> String { RemoteNames.oneLine(String(text.split(whereSeparator: \.isNewline).first ?? ""), limit: 150) }

    private func sayNotes() {
        func group(_ owner: UUID) -> RemoteNotes.Group { .init(id: owner, notes: notes.filter { $0.owner == owner }.map(\.note)) }
        if followsNotes { line?.send(.notes(RemoteNotes(isOn: remembers, groups: [group(Self.owner)], projects: projects().projects.map { group($0.id) }))) }
    }

    private func change(_ change: RemoteNoteChange) {
        switch change {
        case .remember(let on): remembers = on
        case .delete(_, let file):
            guard let index = notes.firstIndex(where: { $0.note.file == file }) else { break }
            binned[file] = notes.remove(at: index)
        case .putBack(_, let file):
            if let old = binned.removeValue(forKey: file) { notes.append(old) }
        case .save(let owner, let file, let name, let text, _):
            let name = name.isEmpty ? RemoteNames.oneLine(Self.line(of: text), limit: 40) : name
            notes.removeAll { $0.note.file == file }
            notes.append((RemoteNote(file: file ?? UUID().uuidString.lowercased() + ".md", name: name, line: Self.line(of: text), by: "Saved by you", changed: Date()), text, owner))
        }
        notes.sort { ($0.note.changed ?? .distantPast) > ($1.note.changed ?? .distantPast) }
        sayNotes()
    }

    private static func setup(of project: UUID) -> RemoteProjectSettings {
        func models(_ id: String, _ name: String, of options: [RemoteOption], itself: String) -> RemoteOption {
            RemoteOption(id: id, name: name, kind: "model", value: "", choices: [.init(value: "", name: itself)] + (options.first { $0.kind == "model" }?.choices ?? []))
        }
        var setup = RemoteProjectSettings(instructions: "Metric units. Ask before you add a package.", most: 4_000, models: [
            models("coordinator.claude", "Coordinator", of: claude, itself: "Automatic"),
            models("thread.claude", "Threads", of: claude, itself: "Automatic"), models("thread.codex", "Codex threads", of: codex, itself: "Automatic"),
        ], folders: [Self.project: ["code/field-notes"], bakery: ["code/bakery"], server: ["code/home-server"]][project, default: []].map(inProject), parts: project != Self.project ? [] : [
            .init(id: "tool.photos", kind: "tool", name: "Photo library", line: "Finds and sorts photos"),
            .init(id: "tool.map", kind: "tool", name: "Maps", line: "Not signed in", isProblem: true),
            .init(id: "skill.release-notes", kind: "skill", name: "release-notes", line: "Writes what is new for the people who use it", isOn: false),
        ], allowed: project != Self.project ? [] : [.init(id: "edit", name: "Edit files"), .init(id: "execute npm test", name: "Run npm test")])
        setup.agentsMay = RemoteProjectSettings.AgentsMay.ask.rawValue
        setup.usesCustomModels = false
        if project == Self.project {
            setup.changes = [.init(id: photosTool.id, title: "Photo library, a tool", by: "Claude Code", date: photosTool.date, isUndone: false)]
        }
        return setup
    }
    private static let photosTool = (id: UUID(), date: Date().addingTimeInterval(-7_200))

    private static func inProject(_ path: String) -> RemoteProjectSettings.Folder {
        let folder = folder(RemoteFolderLook.whole(path, home: home).replacingOccurrences(of: home + "/", with: ""))
        return .init(path: folder.path, name: folder.name, line: RemoteFolderLook.short((folder.path as NSString).deletingLastPathComponent, home: home), ownCopy: folder.isGit == true ? true : nil)
    }

    /// As a real Mac: also said without being asked for.
    private func setUp(_ project: UUID, _ change: (inout RemoteProjectSettings) -> Void) {
        var setup = setups[project] ?? Self.setup(of: project)
        change(&setup)
        setups[project] = setup
        line?.send(.projectSetup(project: project, look(at: project)))
    }

    // MARK: Usage

    private static func limits(of agent: String) -> RemoteUsage {
        func hours(_ hours: Double) -> Date { Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 / 600).rounded() + hours * 6) * 600) }
        func plan(_ name: String, _ short: Double, _ week: Double) -> RemoteUsage.Limits {
            .init(id: "plan", name: name, meters: [.init(id: "short", name: "5-hour limit", used: short, resetsAt: hours(2.5)), .init(id: "week", name: "Weekly limit", used: week, resetsAt: hours(76))])
        }
        return agent == "codex" ? RemoteUsage(agent: agent, limits: [plan("ChatGPT Plus plan", 0.84, 0.35)]) : RemoteUsage(agent: agent, plan: "Claude Max", limits: [plan("Plan usage", 0.31, 0.12)])
    }

    /// The more is said in it the fuller it is.
    private func sayUsage(of chat: UUID) {
        guard let chat = streams[chat]?.chat else { return }
        var usage = RemoteUsage(agent: chat.state.agent, chat: chat.id, full: min(0.96, 0.18 + 0.08 * Double(chat.entries.count)))
        let count = max(1, chat.entries.count)
        func tokens(_ times: Int, models: [RemoteUsage.Tokens.Model]? = nil) -> RemoteUsage.Tokens {
            let parts = [412_000, 18_400, 2_100, 4_300, 1_600].map { $0 * times }
            return .init(total: parts.reduce(0, +), cacheRead: parts[0], cacheWrite: parts[1], newInput: parts[2], answer: parts[3], thinking: parts[4], models: models)
        }
        usage.reply = tokens(1)
        usage.whole = tokens(count + 1)
        if chat.state.agent == "codex" {
            let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
            usage.days = [3.1, 0.8, 5.2, 6.4, 2.2, 1.1, 4.6, 7.3, 3.9, 5.8, 0.6, 2.7, 8.3, 4.2].enumerated().map { index, millions in
                .init(date: Date(timeIntervalSinceNow: Double(index - 13) * 86_400).formatted(day), tokens: Int(millions * 1_000_000))
            }
        } else { usage.atRates = String(format: "$%.2f", 0.41 * Double(count + 1)) }
        line?.send(.usage(usage))
    }

    /// The list goes out when something in it changed.
    private func sayProjects() {
        let now = projects()
        guard now != said else { return }
        said = now
        line?.send(.projects(now))
        sayArtifacts()
        sayUpdate()
    }

    private func sayArtifacts() {
        for project in [RemoteWire.noProject, Self.project] { line?.send(.artifacts(project: project, artifacts.filter { $0.project == project }.map(\.item))) }
    }

    // MARK: What it does

    private func take(_ request: RemoteRequest) {
        switch request {
        case .ping: line?.send(.pong)
        case .signIn(let press, let run, let ask):
            done(press)
            take(ask, run: run)
        case .watch(let id, _, let most):
            guard let chat = streams[id]?.chat else { line?.send(.gone(chat: id)); return }
            line?.send(.chat(most.map { chat.ending($0) } ?? chat))
            sayOptions(of: id)
            sayUsage(of: id)
        case .usage:
            line?.send(.usage(RemoteUsage(agent: "codex", isComing: true)))
            queue.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.line?.send(.usage(Self.limits(of: "codex"))) }
        case .notes(let follows):
            followsNotes = follows
            sayNotes()
        case .plugins(let agent):
            followedPlugins = agent
            sayPlugins()
        case .changePlugin(let press, let agent, let item, let change):
            let problem = kit.change(change, of: item, agent: agent)
            sayPlugins()
            line?.send(.done(id: press, problem: problem))
        case .note(let id, _, let file): line?.send(.note(id: id, text: notes.first { $0.note.file == file }?.text))
        case .changeNote(let press, let change):
            self.change(change)
            done(press)
        case .settings(let follows):
            followsSettings = follows
            saySettings()
        case .changeSetting(let press, let change):
            settings = settings.with(change)
            if case .usual(let agent, let id, let value, _) = change, let index = usual[agent]?.firstIndex(where: { $0.id == id }), let option = usual[agent]?[index] {
                let isFree = option.choices.contains { $0.value == value && $0.onlyThere == true }
                if option.kind == "mode" { freeModes[agent] = isFree ? value : nil }
                if isFree || value == nil { usual[agent]?[index].value = option.takes("auto") ? "auto" : option.value } else { usual[agent]?[index].value = value ?? option.value }
                sayUsual()
            }
            saySettings()
            done(press)
        case .changeKey(let id, let change):
            // As long as a service takes to try it.
            queue.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self else { return }
                line?.send(.keyChanged(id: id, self.change(change)))
                saySettings()
            }
        case .folders(let id, let path): line?.send(.folders(id: id, Self.folders(path, with: newFolders)))
        case .media(let id, let chat, let ask):
            if ask.press == .show { pressed.insert(ask.target) }
            #if DEBUG
            if chat == PhoneDemoKinds.chat {
                if ask.press == .again { tries[ask.target, default: 0] += 1 }
                guard let (media, wait) = PhoneDemoKinds.answer(ask, pressed: pressed, tries: tries[ask.target] ?? 0, answers: answers) else { return }
                return queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                    self?.line?.send(.media(id: id, media))
                    if ask.press == .show { self?.line?.send(.mediaChanged(chat: chat)) }
                }
            }
            #endif
            let answer = sent(ask) ?? PhoneDemoPictures.answer(ask, isPressed: pressed.contains(ask.target))
            // As long as a website takes.
            queue.asyncAfter(deadline: .now() + (ask.press == nil ? 0 : 0.8)) { [weak self] in self?.line?.send(.media(id: id, answer)) }
        case .artifact(let id, _, let ask): line?.send(.artifact(id: id, PhoneDemoArtifact.answer(ask, artifacts.first { $0.item.id == ask.artifact })))
        case .artifactEdit(let press, _, let id, let edit):
            switch edit {
            case .rename(let title): if let index = artifacts.firstIndex(where: { $0.item.id == id }) { artifacts[index].item.title = title }
            case .delete: artifacts.removeAll { $0.item.id == id }
            case .makeLatest, .design: break
            case .pin(let isPinned): if let index = artifacts.firstIndex(where: { $0.item.id == id }) { artifacts[index].item.pinned = isPinned ? true : nil }
            case .duplicate(let new): if let one = artifacts.first(where: { $0.item.id == id }) { artifacts.insert(one.copy(new, number: (artifacts.map(\.item.number).max() ?? 0) + 1), at: 0) }
            }
            sayArtifacts()
            line?.send(.artifactChanged(id))
            done(press)
        case .file(let id, let part):
            var one = files[part.file] ?? (part.name, Data())
            if part.from == one.data.count { one.data.append(part.data) }
            files[part.file] = one
            line?.send(.file(id: id, RemoteFileState(have: one.data.count)))
        case .option(let press, let chat, let option, let value, let isSure):
            var options = options(of: chat)
            if let index = options.firstIndex(where: { $0.id == option && $0.takes(value) && RemotePhoneLimits.mayPick(value, for: $0, isSure: isSure == true) }) { options[index].value = value }
            picked[chat] = options
            sayOptions(of: chat)
            done(press)
        case .chatFolder(let press, let chat, let path, let change):
            done(press)
            self.change(chat) { one in
                var folders = one.state.folders ?? []
                switch change {
                case .add: if !folders.contains(where: { $0.path == path }) { folders.append(Self.inChat(path, waits: one.state.status == "working")) }
                case .remove: folders.removeAll { $0.path == path && $0.isFirst != true }
                case .ownCopy(let isOwn): if let index = folders.firstIndex(where: { $0.path == path && $0.isOpen == true }) { folders[index].ownCopy = isOwn }
                }
                one.state.folders = folders
            }
        case .send(let press, let project, let chat, let text, let files, let next, _, _):
            done(press)
            if let next, let chat { handOn(chat, to: next) }
            if let chat, let index = plain.firstIndex(where: { $0.id == chat }) {
                plain.remove(at: index)
                plain.insert((chat, Date()), at: 0)
            }
            if let chat { resolved.remove(chat) }
            let new = made.first { $0.id == project }, key = chat ?? new?.lead ?? [Self.project: Self.lead, Self.bakery: Self.bakeryLead][project] ?? Self.serverLead
            if streams[key] == nil {
                streams[key] = RemoteStream(RemoteChat(id: key, project: project, revision: 1, state: RemoteChatState(title: projects().projects.first { $0.id == project }?.name ?? "", agent: "claude", agentName: "Claude Code", isCoordinator: true), entries: []))
                sayProjects()
            }
            say(text, kind: "user", with: files, in: key)
            #if DEBUG
            if key == PhoneDemoKinds.chat { return write(in: key) }
            if talksLong { return talk(in: key) }
            #endif
            work(in: key, step: "Reading your message", then: "Got it. This Mac is only here to look around with: on yours, an agent would start now.")
        case .project(let press, .add(let folder, let name, _, _, let id)):
            let id = id ?? UUID(), folder = (folder as NSString).lastPathComponent
            if !made.contains(where: { $0.id == id }) { made.insert((id, name ?? folder, folder, UUID()), at: 0) }
            done(press)
            sayProjects()
        case .project(let press, .makeFolder(let path)):
            let isNew = RemoteFolderLook.mayMake(path, home: Self.home) && !Self.folders((path as NSString).deletingLastPathComponent, with: newFolders).folders.contains { $0.path == path }
            if isNew { newFolders.append(path) }
            line?.send(.done(id: press, problem: isNew ? nil : "There is already something called \((path as NSString).lastPathComponent)."))
        case .project(let press, .rename(let id, let name)):
            names[id] = name
            done(press)
            sayProjects()
        case .project(let press, .mute(let id, let isMuted)):
            if isMuted { muted.insert(id) } else { muted.remove(id) }
            done(press)
            sayProjects()
        case .project(let press, .archive(let id)):
            archived.insert(id)
            done(press)
            sayProjects()
        case .project(let press, .instruct(let id, let text, _)):
            setUp(id) { $0.instructions = text }
            done(press)
        case .project(let press, .remove(let id)):
            deleted.insert(id)
            done(press)
            sayProjects()
        case .project(let press, .unarchive(let id)):
            archived.remove(id)
            done(press)
            sayProjects()
        case .project(let press, .icon(let id, let icon)):
            icons[id] = icon
            done(press)
            sayProjects()
        case .project(let press, .newCoordinator(_, let chat)):
            streams[chat] = nil
            line?.send(.gone(chat: chat))
            done(press)
            sayProjects()
        case .project(let press, .folder(let id, let path, let change)):
            setUp(id) { setup in
                switch change {
                case .add: if setup.folders?.contains(where: { $0.path == path }) == false { setup.folders?.append(Self.inProject(path)) }
                case .remove: setup.folders?.removeAll { $0.path == path }
                case .ownCopy(let isOwn): if let index = setup.folders?.firstIndex(where: { $0.path == path }) { setup.folders?[index].ownCopy = isOwn }
                }
            }
            done(press)
        case .project(let press, .part(let id, let part, let change)):
            setUp(id) { setup in
                guard let index = setup.parts?.firstIndex(where: { $0.id == part }) else { return }
                if case .turn(let isOn) = change { setup.parts?[index].isOn = isOn } else { setup.parts?.remove(at: index) }
            }
            done(press)
        case .project(let press, .agentItem(let id, let item, let isOn)):
            kit.turn(item, isOn, in: id)
            line?.send(.projectSetup(project: id, look(at: id)))
            done(press)
        case .project(let press, .disallow(let id, let rule)):
            setUp(id) { $0.allowed?.removeAll { $0.id == rule } }
            done(press)
        case .project(let press, .agentsMay(let id, let rule)):
            setUp(id) { $0.agentsMay = rule }
            done(press)
        case .project(let press, .agentChange(let id, let change, let isUndone)):
            setUp(id) { setup in if let index = setup.changes?.firstIndex(where: { $0.id == change }) { setup.changes?[index].isUndone = isUndone } }
            done(press)
        case .project(let press, .model(let id, let option, let value)):
            setUp(id) { setup in
                if let index = setup.models.firstIndex(where: { $0.id == option && $0.takes(value) }) {
                    setup.models[index].value = value
                    setup.usesCustomModels = setup.models.contains { !$0.value.isEmpty }
                }
            }
            done(press)
        case .project(let press, .modelEffort(let id, let option, _, let value)):
            setUp(id) { setup in
                if var effort = setup.modelEfforts?[option], effort.takes(value) {
                    effort.value = value
                    setup.modelEfforts?[option] = effort
                    setup.usesCustomModels = setup.models.contains { !$0.value.isEmpty }
                        || (setup.modelEfforts?.values.contains { !$0.value.isEmpty } ?? false)
                }
            }
            done(press)
        case .project(let press, .resetModels(let id)):
            setUp(id) { setup in
                for index in setup.models.indices { setup.models[index].value = "" }
                if var efforts = setup.modelEfforts {
                    for key in efforts.keys { efforts[key]?.value = "" }
                    setup.modelEfforts = efforts
                }
                setup.usesCustomModels = false
            }
            done(press)
        case .projectSettings(let id, let project): line?.send(.projectSettings(id: id, look(at: project)))
        case .newChat(let press, let chat, let folder, let agent, let text, let setup, let files, let project):
            done(press)
            guard streams[chat] == nil else { return }
            var state = RemoteChatState(title: RemoteNames.oneLine(text, limit: 60), agent: agent ?? "claude", agentName: Self.name(of: agent))
            if let folder {
                state.folder = RemoteFolderLook.short(RemoteFolderLook.whole(folder, home: Self.home), home: Self.home)
                if setup?.ownCopy == true { state.isOwnCopy = true }
            }
            let before = setup?.goesOnFrom.flatMap { streams[$0]?.chat }
            let first = folder.map { RemoteFolderLook.whole($0, home: Self.home) }
            state.folders = (first.map { [Self.inChat($0, ownCopy: setup?.ownCopy, isFirst: true)] } ?? []) + (setup?.folders ?? []).map { Self.inChat($0.path, ownCopy: $0.ownCopy) }
            if let before { (state.title, state.folder, state.isOwnCopy, state.folders) = (before.state.title, before.state.folder, before.state.isOwnCopy, before.state.folders) }
            let options = (usual[state.agent] ?? []).map { option in
                var option = option
                if let value = setup?.picks[option.id], option.takes(value) { option.value = value }
                return option
            }
            picked[chat] = options
            // As on a real Mac: the next one starts the same, but the mode is each chat's own.
            usual[state.agent] = zip(usual[state.agent] ?? [], options).map { $0.kind == "mode" ? $0 : $1 }
            sayUsual()
            saySettings()
            // As on a Mac: the chat goes on, with a line where the other agent takes over.
            var entries = before?.entries ?? []
            var last = entries.map(\.id).max() ?? 0
            if let before {
                last += 1
                entries.append(Self.pickUp(from: before, id: last, ending: AgentPickUp.personFollows))
            }
            entries.append(with(files, Self.entry(last + 1, "user", text)))
            streams[chat] = RemoteStream(RemoteChat(id: chat, project: project ?? RemoteWire.noProject, revision: 1, state: state, entries: entries))
            if let before { plain.removeAll { $0.id == before.id } }
            if let project { threads.insert((chat, project), at: 0) } else { plain.insert((chat, Date()), at: 0) }
            // It may be on screen already.
            streams[chat].map { line?.send(.chat($0.chat)) }
            sayOptions(of: chat)
            work(in: chat, step: before == nil ? "Reading your message" : "Looked up the earlier chat", then: "Hello! This Mac is only here to look around with: on yours, an agent would start now.")
        case .answer(let press, let chat, _, let option, _):
            done(press)
            guard streams[chat]?.chat.state.ask != nil else { return }
            isInstalled = chat == Self.t4 && ["once", "always"].contains(option)
            change(chat) { $0.state.ask = nil }
            if chat == Self.bakeryLead { work(in: chat, step: "Building the order page", then: "Thanks. The order page follows your answer now.") }
            else if isInstalled { work(in: chat, step: "Installing sharp", then: "Installed. Making 214 small photos now.") }
            else { work(in: chat, step: "Looking for another way", then: "Fine, without the package. I\u{2019}ll make them with a small script of our own.") }
        case .edit(let press, let chat, let edit):
            done(press)
            switch edit {
            case .rename(let name):
                names[chat] = name
                change(chat) { $0.state.title = name }
            case .resolve:
                resolved.insert(chat)
                change(chat) { $0.state.ask = nil; $0.state.status = "resting" }
            case .reopen:
                resolved.remove(chat)
                sayProjects()
            case .pin(let isPinned):
                if isPinned { pinned.insert(chat) } else { pinned.remove(chat) }
                sayProjects()
            case .bringIn:
                isBroughtIn = true
                sayProjects()
            case .close, .delete:
                streams[chat] = nil
                plain.removeAll { $0.id == chat }
                line?.send(.gone(chat: chat))
                sayProjects()
            }
        case .stopWork(let press, let chat, let machine):
            done(press)
            change(chat) { $0.state.machines?.removeAll { $0.id == machine }; if $0.state.machines?.isEmpty == true { $0.state.machines = nil } }
        case .stop(let press, let chat):
            done(press)
            #if DEBUG
            turns[chat, default: 0] += 1
            #endif
            // What it asked goes with the turn.
            change(chat) { $0.state.status = "ready"; $0.state.turnSeconds = nil; $0.state.ask = nil; if $0.entries.last?.kind == "activity" { $0.entries[$0.entries.count - 1].activity?.isRunning = false } }
        #if DEBUG
        case .update(let press, let ask):
            done(press)
            update(ask)
        #endif
        case .stream(let stream, let message): DispatchQueue.main.async { [self] in MainActor.assumeIsolated { terminals.hear(message, on: stream) } }
        case .askGrant(let press, let ask):
            done(press)
            // Somebody at the pretend Mac says yes.
            sayGrants(asking: ask)
            queue.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                guard let self else { return }
                given = given.adding(ask)
                sayGrants()
            }
        default: if let press = request.pressID { done(press) }
        }
    }

    /// Its terminals first, as a real one does.
    private func sayGrants(asking: RemoteGrantAsk? = nil) {
        let given = given
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                terminals.given = given
                Self.mayControl = given.screen == .control
                let list = terminals.list, may = given.terminal
                let state = RemoteGrantState(given, offers: Self.openScreen == nil ? [.terminal] : [.screen, .terminal], asking: asking)
                queue.async { [self] in
                    if may { line?.send(.terminals(list)) }
                    line?.send(.grants(state))
                }
            }
        }
    }

    private func send(_ event: RemoteEvent) { queue.async { [self] in line?.send(event) } }

    /// Where a chat works. (Asked from the main queue, which nothing here waits for.)
    private func folder(of chat: UUID) -> String? {
        queue.sync {
            streams[chat]?.chat.state.folder ?? projects().projects.first { $0.chats.contains { $0.id == chat } }?.folderLine.split(separator: ",").first.map { "~/code/" + $0 }
        }
    }

    private func options(of chat: UUID) -> [RemoteOption] { picked[chat] ?? usual[streams[chat]?.chat.state.agent ?? "claude"] ?? [] }
    private func sayOptions(of chat: UUID) { if let state = streams[chat]?.chat.state { line?.send(.options(RemoteOptions(agent: state.agent, chat: chat, options: options(of: chat)))) } }
    private func change(_ change: RemoteKeyChange) -> RemoteKeyAnswer {
        let (agent, id) = switch change { case .put(let agent, let id, _, _, _), .remove(let agent, let id): (agent, id) }
        guard var one = keys[agent]?.services.first(where: { $0.id == id }), let at = keys[agent]?.services.firstIndex(of: one) else { return RemoteKeyAnswer() }
        switch change {
        case .remove: (one.shown, one.problem) = (nil, nil)
        case .put(_, _, let key, let address, _):
            let begins = ["openrouterKey": "sk-or-", "anthropic": "sk-ant-", "openai": "sk-"][id] ?? ""
            if one.isAddress == true {
                guard let address, address.hasPrefix("http://") || address.hasPrefix("https://") else { return RemoteKeyAnswer(problem: "Use an address that starts with http:// or https://, like http://127.0.0.1:11434.") }
                one.shown = address
            } else {
                guard let key, key.count >= 16, key.hasPrefix(begins) else { return RemoteKeyAnswer(problem: begins.isEmpty ? "That is too short to be a key." : "A key of \(one.name) starts with \(begins).") }
                (one.shown, one.endsSignIn) = (agent == "codex" ? "Kept by Codex" : begins + "\u{2026}" + key.suffix(4), nil)
            }
        }
        keys[agent]?.services[at] = one
        return RemoteKeyAnswer()
    }
    private func saySettings() {
        guard followsSettings else { return }
        settings.agents = Self.agents.map { kind, name in
            RemoteAgentSettings.Agent(kind: kind, name: name, options: (usual[kind] ?? []).map { option in
                var option = option
                if option.kind == "mode", let free = freeModes[kind] { option.value = free }
                return option
            }, keepsOwnMode: settings.agent(kind)?.keepsOwnMode, keys: keys[kind])
        }
        line?.send(.settings(settings))
    }
    private func sayUsual() {
        for (agent, options) in usual {
            line?.send(.options(RemoteOptions(agent: agent, options: options.map { option in
                var option = option
                if option.kind == "mode" { option.usual = freeModes[agent] }
                return option
            })))
            line?.send(.commands(RemoteAgentCommands(agent: agent, commands: Self.commands)))
        }
    }
    private static let commands = [
        RemoteAgentCommand(name: "compact", line: "Shorten the conversation so far", hint: "[what to keep]"),
        RemoteAgentCommand(name: "review", line: "Review the changes in this folder"),
        RemoteAgentCommand(name: "release-notes", line: "Write what is new for the people who use it"),
        RemoteAgentCommand(name: "new", line: "Start a new chat here", act: .newChat, aliases: ["clear"]),
        RemoteAgentCommand(name: "model", line: "Choose the model", hint: "[model]", act: .model),
        RemoteAgentCommand(name: "usage", line: "Show your plan\u{2019}s usage", act: .usage),
        RemoteAgentCommand(name: "rename", line: "Rename this chat", hint: "<name>", act: .rename),
        RemoteAgentCommand(name: "copy", line: "Copy the last answer", act: .copy),
    ]

    private func sayUpdate() {
        guard var now = update else { return }
        if now.progress == nil, now.offer != nil {
            func those(_ status: String) -> [RemoteUpdate.Chat]? {
                let all = streams.values.map(\.chat).filter { $0.state.status == status }.sorted { $0.state.title < $1.state.title }
                return all.isEmpty ? nil : all.map { .init(id: $0.id, title: $0.state.title, agent: $0.state.agent) }
            }
            (now.working, now.asking) = (those("working"), those("needsYou"))
        }
        line?.send(.update(now))
    }

    #if DEBUG
    private func later(_ seconds: Double, _ body: @escaping @Sendable (PhoneDemo) -> Void) {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in self.map(body) }
    }

    /// It fetches, checks, quits and comes back.
    private func goUpdate() {
        update?.waits = nil
        for (seconds, progress) in [(0.1, 0.2), (0.8, 0.55), (1.6, 0.85)] { later(seconds) { $0.update?.progress = progress; $0.sayUpdate() } }
        later(2.2) { demo in
            demo.isAway = true
            if let new = demo.update?.offer { demo.update?.running = new }
            demo.update?.offer = nil
            demo.update?.progress = nil
            demo.line?.end(.lost)
            demo.line = nil
        }
        later(4) { $0.isAway = false }
    }

    private func update(_ ask: RemoteUpdateAsk) {
        guard update?.offer != nil || { if case .agent = ask { true } else { false } }() else { return }
        switch ask {
        case .look: break
        case .cancel: update?.waits = nil
        case .now: goUpdate()
        case .whenDone:
            update?.waits = true
            later(4) { if $0.update?.waits == true { $0.goUpdate() } }
        case .agent(let id):
            guard let place = update?.agents?.firstIndex(where: { $0.id == id }) else { return }
            update?.agents?[place].isUpdating = true
            later(2) { demo in
                if let new = demo.update?.agents?[place].newer { demo.update?.agents?[place].version = new }
                demo.update?.agents?[place].newer = nil
                demo.update?.agents?[place].isUpdating = nil
                demo.sayUpdate()
            }
        }
        sayUpdate()
    }
    #endif

    private func done(_ press: String) { line?.send(.done(id: press, problem: nil)) }

    private func change(_ id: UUID, _ body: (inout RemoteChat) -> Void) {
        guard var next = streams[id]?.chat else { return }
        body(&next)
        // Its answer is done: what waited is in.
        if next.state.status != "working", let folders = next.state.folders {
            next.state.folders = folders.map { folder in
                var folder = folder
                folder.waits = nil
                return folder
            }
        }
        if let change = streams[id]?.update(to: next) { line?.send(.changed(change)) }
        sayProjects()
    }

    private func say(_ text: String, kind: String, with files: [UUID]? = nil, in id: UUID) {
        change(id) { $0.entries.append(with(files, Self.entry(($0.entries.last?.id ?? 0) + 1, kind, text))) }
    }

    private func with(_ sent: [UUID]?, _ entry: RemoteEntry) -> RemoteEntry {
        let all = (sent ?? []).compactMap { id in files[id].map { (id, $0.name) } }
        guard !all.isEmpty else { return entry }
        var entry = entry
        entry.files = all.map(\.1)
        entry.media = all.filter { AgentMediaType(fileName: $0.1) != nil }.map { RemoteMediaName(target: RemoteMediaName.sentScheme + $0.0.uuidString, words: $0.1) }
        return entry
    }

    /// What the person sent here, as it came.
    private func sent(_ ask: RemoteMediaAsk) -> RemoteMedia? {
        guard ask.target.hasPrefix(RemoteMediaName.sentScheme), let id = UUID(uuidString: String(ask.target.dropFirst(RemoteMediaName.sentScheme.count))),
              let (name, data) = files[id], let type = AgentMediaType(fileName: name) else { return nil }
        var media = RemoteMedia(.here, type: type)
        media.bytes = data.count
        if let part = ask.part { media.part = .init(from: part.from, total: data.count, mark: "1", type: type, data: Data(data.dropFirst(part.from).prefix(RemoteWire.maxPartBytes))) }
        return media
    }

    #if DEBUG
    /// Word by word, as an agent does.
    private func write(in id: UUID) {
        answers += 1
        let words = PhoneDemoKinds.words(answers), number = (streams[id]?.chat.entries.last?.id ?? 0) + 1
        change(id) { $0.state.status = "working" }
        for (index, text) in words.enumerated() {
            queue.asyncAfter(deadline: .now() + 0.4 * Double(index + 1)) { [weak self] in
                self?.change(id) { chat in
                    if index == 0 { chat.entries.append(Self.entry(number, "agent", "")) }
                    guard let place = chat.entries.firstIndex(where: { $0.id == number }) else { return }
                    chat.entries[place].text = text
                    chat.entries[place].isStreaming = index == words.count - 1 ? nil : true
                    if index == words.count - 1 { chat.state.status = "ready" }
                }
            }
        }
    }

    /// As a real turn goes: steps, words that come a few at a time, more steps, more words.
    private func talk(in id: UUID) {
        let words = PhoneDemoKinds.long, turn = turns[id, default: 0] + 1
        turns[id] = turn
        var at = 0.0
        func then(after seconds: Double, _ body: @escaping @Sendable (inout RemoteChat) -> Void) {
            at += seconds
            queue.asyncAfter(deadline: .now() + at) { [weak self] in
                guard let self, turns[id] == turn else { return }
                change(id) { body(&$0) }
            }
        }
        then(after: 0) { chat in
            for index in chat.entries.indices {
                chat.entries[index].isStreaming = nil
                chat.entries[index].activity?.isRunning = false
            }
            chat.state.status = "working"
            chat.state.turnSeconds = 0
        }
        for _ in 0..<3 {
            for step in 1...3 {
                then(after: 0.9) { chat in
                    let last = chat.entries.last, isOn = last?.activity?.isRunning == true, number = (last?.id ?? 0) + (isOn ? 0 : 1)
                    let all = Self.activity(number, "Read Sources/App.swift", "Run swift test", "Edit Sources/Ink.swift")
                    var entry = all
                    entry.activity = RemoteActivity(tools: Array((all.activity?.tools ?? []).prefix(step)), isRunning: step < 3)
                    if isOn { chat.entries[chat.entries.count - 1] = entry } else { chat.entries.append(entry) }
                }
            }
            for count in stride(from: 6, through: words.count + 5, by: 6) {
                then(after: 0.12) { chat in
                    let last = chat.entries.last, isOn = last?.isStreaming == true
                    var entry = Self.entry((last?.id ?? 0) + (isOn ? 0 : 1), "agent", words.prefix(count).joined(separator: " "))
                    entry.isStreaming = count >= words.count ? nil : true
                    if isOn { chat.entries[chat.entries.count - 1] = entry } else { chat.entries.append(entry) }
                }
            }
        }
        then(after: 0.3) { chat in
            chat.state.status = "ready"
            chat.state.turnSeconds = nil
        }
    }
    #endif

    private func work(in id: UUID, step: String, then text: String) {
        change(id) {
            $0.state.status = "working"
            $0.state.turnSeconds = 0
            $0.state.steps = [RemoteStep("Read the message", state: RemoteStep.done), RemoteStep(step, state: RemoteStep.now), RemoteStep("Say what came of it")]
            $0.state.tasks = $0.state.steps.map(AgentTaskItem.fromRemoteSteps)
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
                chat.state.turnSeconds = nil
                chat.state.steps = chat.state.steps?.map { RemoteStep($0.text, state: RemoteStep.done) }
                chat.state.tasks = chat.state.steps.map(AgentTaskItem.fromRemoteSteps)
            }
            say(text, kind: "agent", in: id)
            sayUsage(of: id)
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
            out.yield(.opened(binding: nil))
            demo.queue.async { [self] in if demo.isAway { end(.unreachable) } }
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
                    demo.said = nil
                    demo.sayProjects()
                    demo.sayUsual()
                    send(.usage(PhoneDemo.limits(of: "claude")))
                    demo.sayUpdate()
                    DispatchQueue.main.async { [demo] in MainActor.assumeIsolated { demo.terminals.lineEnded() } }
                    demo.sayGrants()
                }
            }
        }

        func end(_ why: PhoneSSHEnd) {
            out.yield(.ended(why))
            out.finish()
        }

        func close() { out.finish() }
    }
}
