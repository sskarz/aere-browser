//
//  RemoteHostSignIns.swift
//  Aere Browser
//
//  (iPhone, 2026-12-26) An agent's sign-in here ended, and its person signs it in again from their phone
//  (docs/features/agent-sign-in-from-iphone.md). As in the sign-in sheet, the agent signs itself in; only the ways that finish on another
//  device are used, and no page opens on this Mac:
//    • Claude Code: `auth login --claudeai`, which prints an address and takes the code its page gives;
//    • Antigravity: `agy login --no-browser`, the same way;
//    • Codex: `account/login/start` with a one-time code (`CodexAccount.signInWithCode`);
//    • OpenCode: the ways of its accounts that show a one-time code (ChatGPT, GitHub Copilot).
//
//  What a phone may do here:
//    • only an agent that was signed in on this Mac before, and wasn't signed out here on purpose;
//    • only pages of `RemoteSignInPages`;
//    • where the agent says whose account it is (Claude Code, Codex), another one than before is signed out again. Of the account only a
//      salted hash and a shortened form are kept.
//  Neither the address nor a code is logged or kept.
//

import AereAgentKit
import CryptoKit
import Foundation

@MainActor
final class RemoteHostSignIns {
    static let shared = RemoteHostSignIns()
    private init() {}

    // MARK: What is known of an agent's sign-in

    /// An agent that was signed in here.
    struct Known: Codable, Equatable {
        /// The person signed it out on this Mac: it isn't signed in again from elsewhere.
        var isSignedOutHere = false
        var salt: String?
        var account: String?
        /// "sa\u{2026}@example.com"
        var shortened: String?
        var endsAt: Date?
        /// A phone's person was on the sign-in page, and whose account it is now wasn't looked at since.
        var isUnchecked: Bool?
        /// It was signed out when last heard of: Aere may have started again since (`AgentPaneSignInMemory` forgets it then).
        var isOut: Bool?

        mutating func set(_ email: String) {
            let salt = self.salt ?? UUID().uuidString
            (self.salt, account, shortened) = (salt, Self.hash(email, salt), RemoteSignInPages.shortened(email))
        }
        /// Nil: it isn't known whose it was.
        func isSame(_ email: String) -> Bool? { account.flatMap { account in salt.map { Self.hash(email, $0) == account } } }

        private static func hash(_ email: String, _ salt: String) -> String {
            SHA256.hash(data: Data((salt + email.trimmingCharacters(in: .whitespaces).lowercased()).utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    static let knownKey = "aere.remote.agentSignIns"
    /// It is offered this long before a sign-in ends.
    static let soon: TimeInterval = 3 * 86_400
    static let lookEvery: TimeInterval = 3_600
    /// Everything a sign-in may take: as long as the agents' own codes last.
    static var longest: TimeInterval = 900
    /// Until the agent has named its page.
    static var longestStart: TimeInterval = 60
    /// Begun by one device within `triesTime`.
    static let maxTries = 8
    static let triesTime: TimeInterval = 600

    private var loaded: [String: Known]?
    private var defaults: UserDefaults { AereSettings.shared.defaults }
    private(set) var known: [String: Known] {
        get {
            if let loaded { return loaded }
            let read = defaults.data(forKey: Self.knownKey).flatMap { try? JSONDecoder().decode([String: Known].self, from: $0) } ?? [:]
            loaded = read
            return read
        }
        set {
            guard newValue != known else { return }
            loaded = newValue
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.knownKey)
        }
    }

    /// It answered a message, so it is signed in.
    func worked(_ kind: AgentPaneAgentKind) {
        // (A chat that still runs can answer after the person signed its agent out here.)
        guard RemoteSignInPages.knows(kind.rawValue), known[kind.rawValue]?.isSignedOutHere != true else { return }
        if known[kind.rawValue] == nil { known[kind.rawValue] = Known() }
        known[kind.rawValue]?.isOut = nil
        // Whose it is has to be known before it ends.
        if saysWhose(kind), known[kind.rawValue]?.account == nil, RemoteHost.shared.devices.contains(where: \.isPhone) { look() }
    }
    private func saysWhose(_ kind: AgentPaneAgentKind) -> Bool { kind == .claude || kind == .codex }

    /// The person signed it in on this Mac, maybe as somebody else.
    func signedInHere(_ kind: AgentPaneAgentKind) {
        guard RemoteSignInPages.knows(kind.rawValue) else { return }
        stop(kind)
        known[kind.rawValue] = Known()
        lookedAt[kind] = nil
        RemoteHost.shared.projectsChanged()
        if RemoteHost.shared.connections.contains(where: \.isPhone) { look() }
    }

    /// It is signed in with a key of the person's own now, or not any more (`AgentOwnKey`), from this Mac or a phone. Whose account it was
    /// before stays known: a sign-in from a phone is still compared with that one. A key is nobody's account: an agent that had none here, or
    /// that the person signed out, isn't signed in from elsewhere once the key is gone.
    func keyChanged(_ kind: AgentPaneAgentKind) {
        guard RemoteSignInPages.knows(kind.rawValue) else { return }
        stop(kind)
        if known[kind.rawValue] == nil { known[kind.rawValue] = Known(isSignedOutHere: true) } else { known[kind.rawValue]?.endsAt = nil }
        lookedAt[kind] = nil
        RemoteHost.shared.projectsChanged()
        guard !RemoteHost.shared.connections.isEmpty else { return }
        // (It may be one more that is ready.)
        Task {
            await RemoteHostProjects.lookForAgents()
            await RemoteHostKeys.look()
        }
    }

    func signedOutHere(_ kind: AgentPaneAgentKind) {
        guard RemoteSignInPages.knows(kind.rawValue) else { return }
        stop(kind)
        known[kind.rawValue] = Known(isSignedOutHere: true)
        // An answer from before (`look`) is about the account that is gone.
        lookedAt[kind] = nil
        RemoteHost.shared.projectsChanged()
    }

    /// The person signed it out here, and it is signed in again: in a terminal, say.
    func isBackHere(_ kind: AgentPaneAgentKind) {
        if known[kind.rawValue]?.isSignedOutHere == true { signedInHere(kind) }
    }

    /// The first device came since Aere started: what was signed out before still is, until it answers or somebody signs it in.
    func recall() {
        for kind in AgentPaneAgentKind.allCases where known[kind.rawValue].map({ $0.isOut == true && !$0.isSignedOutHere }) == true { AgentPaneSignInMemory.stillSignedOut(kind) }
        remember()
    }

    private var signedOut: Set<AgentPaneAgentKind> = []

    /// Who is signed in changed on this Mac.
    func remember() {
        let now = AgentPaneSignInMemory.signedOutInSettings, back = signedOut.subtracting(now), isNew = !now.isSubset(of: signedOut)
        signedOut = now
        // Before the chat's line about it: a phone shows its message as one that waits then, and not in between as one that failed.
        if isNew { RemoteHost.shared.sayProjects() }
        // (Not from within a chat that has just answered.)
        if !back.isEmpty { Task { RemoteHostActions.sendWhatWaited(for: back) } }
        for kind in AgentPaneAgentKind.allCases where known[kind.rawValue] != nil { known[kind.rawValue]?.isOut = AgentPaneSignInMemory.signedOutInSettings.contains(kind) ? true : nil }
    }

    /// What the phones are told (`RemoteProjects.signIns`).
    var offers: [RemoteSignInOffer] {
        AgentPaneAgentKind.allCases.compactMap { kind in
            guard let it = known[kind.rawValue], !it.isSignedOutHere else { return nil }
            let name = AereAgent(kind: kind).displayName
            if AgentPaneSignInMemory.signedOutInSettings.contains(kind) { return RemoteSignInOffer(agent: kind.rawValue, name: name) }
            guard let endsAt = it.endsAt, endsAt.timeIntervalSinceNow < Self.soon else { return nil }
            return RemoteSignInOffer(agent: kind.rawValue, name: name, endsAt: endsAt)
        }
    }

    private var lookedAt: [AgentPaneAgentKind: Date] = [:]
    private(set) var looking: Task<Void, Never>?
    /// A phone signs an agent in, or whose account it is is being looked at.
    var isBusy: Bool { !checking.isEmpty || runs.values.contains { !$0.step.isOver } }
    /// A phone began to sign it in, and whose account it is now isn't known yet.
    func isUnsettled(_ kind: AgentPaneAgentKind) -> Bool { isBeingSignedIn(kind) || known[kind.rawValue]?.isUnchecked == true }
    func isBeingSignedIn(_ kind: AgentPaneAgentKind) -> Bool { checking.contains(kind) || runs[kind].map { !$0.step.isOver } ?? false }

    /// A phone came: whose the agents' accounts are, and how long they are signed in. Asks nothing of a model.
    func look() {
        guard looking == nil, AgentPaneServices.testSignInRoute != nil || !AereBuildIdentity.isTestProcess else { return }
        let due = [AgentPaneAgentKind.claude, .codex].filter { kind in
            if isBeingSignedIn(kind) { return false }
            if known[kind.rawValue]?.isUnchecked == true { return true }
            return !AgentPaneSignInMemory.signedOutInSettings.contains(kind) && lookedAt[kind].map { Date().timeIntervalSince($0) >= Self.lookEvery } ?? true
        }
        guard !due.isEmpty else { return }
        looking = Task {
            for kind in due {
                lookedAt[kind] = Date()
                guard let route = await AgentPaneServices.launcher?.signInRoute(kind) else { continue }
                if known[kind.rawValue]?.isUnchecked == true, case .fine(_?, _) = await check(kind, route, of: nil), lookedAt[kind] != nil { AgentPaneSignInMemory.set(kind, needsSignIn: false) }
                let found = await Self.account(route)
                // Somebody signs it in right now, or out.
                guard case .signedIn(let email, let endsAt)? = found, !isBeingSignedIn(kind), lookedAt[kind] != nil,
                      known[kind.rawValue]?.isUnchecked != true, known[kind.rawValue]?.isSignedOutHere != true || email != nil else { continue }
                var it = known[kind.rawValue] ?? Known()
                it.isSignedOutHere = false
                if let email { it.set(email) }
                it.endsAt = endsAt
                known[kind.rawValue] = it
            }
            looking = nil
            RemoteHost.shared.projectsChanged()
        }
    }

    /// Of Claude Code or Codex. Nil: it doesn't say.
    static func account(_ route: AgentSignInRoute) async -> ClaudeCodeAccount? {
        switch route {
        case .acp(let launch): return await ClaudeCodeAccount.read(launch: launch)
        case .codex(let launch):
            switch try? await CodexAccount.read(launch: launch) {
            case .signedOut?: return .signedOut
            case .chatGPT(let email, _)?: return .signedIn(email: email, endsAt: nil)
            case .apiKey?, .other?: return .signedIn(email: nil, endsAt: nil)
            case nil: return nil
            }
        case .openCode: return nil
        }
    }

    /// Being looked at after a phone's sign-in.
    private var checking: Set<AgentPaneAgentKind> = []

    private enum Checked {
        case fine(email: String?, endsAt: Date?)
        case signedOut
        /// It doesn't say whose it is now, and it was somebody's before.
        case unknown
        case other(was: String?, now: String, isOut: Bool)
    }

    /// Whose account it is after somebody signed in from a phone, or began to. Another one than was signed in here before is signed out again.
    /// `run`: whose end this is.
    private func check(_ kind: AgentPaneAgentKind, _ route: AgentSignInRoute, of run: Run?) async -> Checked {
        checking.insert(kind)
        defer { checking.remove(kind) }
        func settled() {
            // Another one began meanwhile and showed its page: that one is still to be looked at.
            if let now = runs[kind], now !== run, now.page != nil, !now.step.isOver { return }
            known[kind.rawValue]?.isUnchecked = nil
        }
        var found = await Self.account(route)
        if found == nil {
            try? await Task.sleep(for: .seconds(1))
            found = await Self.account(route)
        }
        // Looked at again the next time a phone comes.
        let hadAccount = known[kind.rawValue]?.account != nil
        guard let found else { return hadAccount ? .unknown : .fine(email: nil, endsAt: nil) }
        guard case .signedIn(let email, let endsAt) = found else {
            settled()
            return .signedOut
        }
        if email == nil, hadAccount { return .unknown }
        guard let email, let was = known[kind.rawValue], was.isSame(email) == false else {
            settled()
            return .fine(email: email, endsAt: endsAt)
        }
        let isOut = switch route {
        case .acp(let launch): (try? await AgentACPSignIn.signOut(launch: launch)) != nil
        case .codex(let launch): (try? await CodexAccount.signOut(launch: launch)) != nil
        case .openCode: false
        }
        if isOut { settled() }
        // (Claude Code starts chats also when it is signed out: that a chat started says nothing.)
        AgentPaneSignInMemory.messageNeedsSignIn(kind)
        return .other(was: was.shortened, now: email, isOut: isOut)
    }

    // MARK: Signing in

    private final class Run {
        let id: UUID, kind: AgentPaneAgentKind, device: String
        var step = RemoteSignIn.Step.starting
        var task: Task<Void, Never>?
        var watch: Task<Void, Never>?
        var limit: Task<Void, Never>?
        var command: AgentLoginCommand?
        var server: OpenCodeSignInServer?
        var attempt: OpenCodeSignInAttempt?
        var ways: [String: OpenCodeSignInChoice] = [:]
        /// As shown before the person sent a code.
        var page: RemoteSignIn.Page?
        /// The agent says it is signed in. From here on it goes to its end, whatever the phone does: a wrong account must not stay.
        var isIn = false
        var route: AgentSignInRoute?

        init(_ id: UUID, _ kind: AgentPaneAgentKind, _ device: String) {
            self.id = id
            self.kind = kind
            self.device = device
        }
        var wire: RemoteSignIn { RemoteSignIn(run: id, agent: kind.rawValue, step: step) }
    }

    /// One for each agent. One that is over stays until its device has surely heard of it.
    private var runs: [AgentPaneAgentKind: Run] = [:]
    private var tries: [String: [Date]] = [:]

    /// How far a phone's sign-in of `kind` is, as the phone was told.
    func state(of kind: AgentPaneAgentKind) -> RemoteSignIn? { runs[kind]?.wire }

    /// A press on `device`. Nil: taken; the rest comes as `RemoteEvent.signIn`.
    func take(_ ask: RemoteSignInAsk, run id: UUID, from device: String) -> String? {
        if case .start(let agent) = ask { return start(agent, run: id, from: device) }
        // It ran out, or Aere was started again meanwhile.
        guard let run = runs.values.first(where: { $0.id == id && $0.device == device }) else { return ask == .stop ? nil : Self.isOver }
        switch ask {
        case .stop:
            end(run)
            runs[run.kind] = nil
        case .pick(let way):
            guard case .choose = run.step, let choice = run.ways[way] else { return Self.isOver }
            say(.starting, of: run)
            run.task = Task { await self.openCode(choice, run) }
        case .code(let text):
            let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard case .page(let page) = run.step, page.takesCode, !code.isEmpty, code.count <= RemoteSignInAsk.maxCodeCharacters, !code.contains(where: \.isNewline) else { return Self.isOver }
            say(.checking, of: run)
            hand(code, to: run)
        case .start: break
        }
        return nil
    }

    private static let didntFinish = "The sign-in didn\u{2019}t finish."
    private static let isOver = "That sign-in is over. Start it again."

    private func start(_ agent: String, run id: UUID, from device: String) -> String? {
        guard let kind = AgentPaneAgentKind(rawValue: agent), let offer = offers.first(where: { $0.agent == agent }) else { return "That agent can only be signed in on the Mac itself." }
        guard AgentSignInSheetController.current?.kind != kind else { return "\(offer.name) is being signed in on that Mac right now." }
        guard !checking.contains(kind) else { return "\(offer.name) isn\u{2019}t done with the last sign-in yet. Try again in a moment." }
        guard !AgentUpdates.running.contains(kind) else { return "\(offer.name) is being updated. Try again in a moment." }
        let now = Date(), recent = tries[device, default: []].filter { now.timeIntervalSince($0) < Self.triesTime }
        guard recent.count < Self.maxTries else { return "That was tried many times just now. Wait a few minutes." }
        tries[device] = recent + [now]
        if let earlier = runs[kind] {
            end(earlier)
            if earlier.device != device { say(.failed("\(offer.name) is being signed in from another phone."), of: earlier) }
        }
        let run = Run(id, kind, device)
        runs[kind] = run
        say(.starting, of: run)
        run.limit = Task { [weak self, weak run] in
            try? await Task.sleep(for: .seconds(Self.longestStart))
            if !Task.isCancelled, let self, let run, run.step == .starting, run.ways.isEmpty { self.fail(run, "\(offer.name) didn\u{2019}t name its sign-in page.") }
            try? await Task.sleep(for: .seconds(max(0, Self.longest - Self.longestStart)))
            if !Task.isCancelled, let self, let run, !run.step.isOver { self.fail(run, "The sign-in took too long.") }
        }
        run.task = Task { await self.begin(run) }
        return nil
    }

    private func begin(_ run: Run) async {
        guard let route = await AgentPaneServices.launcher?.signInRoute(run.kind) else { return fail(run, "\(name(run)) isn\u{2019}t set up on that Mac any more.") }
        guard isOn(run) else { return }
        run.route = route
        switch (route, run.kind) {
        case (.acp(let launch), .claude):
            let offer = try? await AgentACPSignIn.offer(launch: launch)
            guard isOn(run) else { return }
            guard case .command(let program, let arguments)? = offer?.methods.first(where: { $0.id == "claude-ai-login" })?.kind else { return fail(run, Self.tooOld(name(run))) }
            // The page is for the phone. (Claude Code opens it with this program, where one is named.)
            var quiet = launch
            quiet.environment["BROWSER"] = "/usr/bin/true"
            await command(program, arguments, base: quiet, route: route, run)
        case (.acp(let launch), .antigravity): await command(launch.executable, ["login", "--no-browser"], base: launch, route: route, run)
        case (.codex(let launch), _): await codex(launch, run)
        case (.openCode(let program, let environment, let folder), _): await openCode(OpenCodeSignInServer(program: program, environment: environment, workingDirectory: folder), run)
        default: fail(run, Self.tooOld(name(run)))
        }
    }

    /// The agent's own login program: an address out, a code in.
    private func command(_ program: URL, _ arguments: [String], base: AgentChatLaunch, route: AgentSignInRoute, _ run: Run) async {
        let agent = run.kind.rawValue
        let command = AgentLoginCommand(executable: program, arguments: arguments, base: base) { RemoteSignInPages.mayOpen($0, for: agent) }
        run.command = command
        guard (try? command.start()) != nil else { return fail(run, "\(name(run))\u{2019}s sign-in couldn\u{2019}t start.") }
        run.watch = Task { [weak self, weak run] in
            for await update in command.updates {
                guard let self, let run, self.isOn(run) else { return }
                switch update {
                case .address(let url): self.show(RemoteSignIn.Page(address: url, takesCode: true), run)
                case .reply(let words):
                    guard var page = run.page, run.step == .checking else { continue }
                    page.said = words
                    self.say(.page(page), of: run)
                // Its page gives the code.
                case .code: break
                }
            }
        }
        let status = await command.finish()
        guard isOn(run) else { return }
        guard status == 0 else {
            // (Antigravity ends at a wrong code, with an OAuth error for a last line.)
            if run.step == .checking { return fail(run, "\(name(run)) didn\u{2019}t take that code.") }
            let line = command.lastOutputLine
            return fail(run, line.isEmpty || AgentLoginCommand.address(in: line) != nil ? Self.didntFinish : line)
        }
        say(.checking, of: run)
        // Antigravity doesn't say whose it is.
        guard run.kind == .claude else { return done(run, email: nil) }
        await compare(route, run)
    }

    private func codex(_ launch: AgentChatLaunch, _ run: Run) async {
        do {
            _ = try await CodexAccount.signInWithCode(launch: launch, timeout: Self.longest) { [weak self] url, code in
                await self?.show(RemoteSignIn.Page(address: url, code: code), run)
            }
            guard isOn(run) else { return }
            say(.checking, of: run)
            await compare(.codex(launch), run)
        } catch { fail(run, error) }
    }

    private func compare(_ route: AgentSignInRoute, _ run: Run) async {
        run.isIn = true
        switch await check(run.kind, route, of: run) {
        case .fine(let email, let endsAt): done(run, email: email, endsAt: endsAt)
        case .signedOut: finish(run, .failed(Self.didntFinish))
        case .unknown:
            AgentPaneSignInMemory.messageNeedsSignIn(run.kind)
            finish(run, .failed("\(name(run)) doesn\u{2019}t say which account it is signed in with now. Try again in a moment."))
        case .other(let was, let now, true): finish(run, .otherAccount(was: was, now: now))
        case .other(_, let now, false):
            finish(run, .failed("\(name(run)) is signed in as \(now) now, not as before, and couldn\u{2019}t be signed out again. Sign it out on that Mac."))
        }
    }

    // MARK: OpenCode

    private func openCode(_ server: OpenCodeSignInServer, _ run: Run) async {
        run.server = server
        do {
            try await server.start()
            let accounts = try await server.integrations()
            guard isOn(run) else { return }
            let ways = Self.ways(accounts)
            guard let first = ways.first else { return fail(run, "None of OpenCode\u{2019}s accounts can be signed in from here.") }
            if ways.count == 1 { return await openCode(first.way, run) }
            run.ways = Dictionary(ways.map { ($0.choice.id, $0.way) }) { one, _ in one }
            say(.choose(ways.map(\.choice)), of: run)
        } catch OpenCodeSignInError.unsupported {
            fail(run, Self.tooOld("OpenCode"))
        } catch { fail(run, error) }
    }

    /// The ways that give a one-time code, one for each account: of those that were signed in here, where there are any.
    static func ways(_ accounts: [OpenCodeIntegration]) -> [(choice: RemoteSignIn.Choice, way: OpenCodeSignInChoice)] {
        let all = accounts.compactMap { account -> (account: OpenCodeIntegration, way: OpenCodeSignInChoice)? in
            let byCode = account.choices.filter { way in
                let label = way.label.lowercased()
                return label.contains("headless") || label.contains("device code") || account.id == "github-copilot"
            }
            return (byCode.first { !$0.label.lowercased().contains("legacy") } ?? byCode.first).map { (account, $0) }
        }
        let had = all.filter(\.account.signedIn)
        return (had.isEmpty ? all : had).map { (RemoteSignIn.Choice(id: $0.account.id, name: $0.account.name.isEmpty ? $0.account.id : $0.account.name), $0.way) }
    }

    private func openCode(_ way: OpenCodeSignInChoice, _ run: Run) async {
        guard let server = run.server else { return }
        do {
            let attempt = try await server.begin(way)
            guard isOn(run) else { return await server.cancel(attempt) }
            run.attempt = attempt
            let code = AgentLoginCommand.code(in: attempt.instructions)
            guard code != nil || attempt.mode == .code else { return fail(run, "This account can only be signed in on the Mac itself.") }
            show(RemoteSignIn.Page(address: attempt.url, code: code, takesCode: attempt.mode == .code), run)
            while isOn(run) {
                try await Task.sleep(for: .seconds(1))
                switch try await server.status(attempt) {
                case .pending: continue
                case .complete:
                    run.attempt = nil
                    return done(run, email: nil)
                case .failed(let why):
                    run.attempt = nil
                    return fail(run, why.isEmpty ? Self.didntFinish : why)
                case .expired:
                    run.attempt = nil
                    return fail(run, "The sign-in page ran out.")
                }
            }
        } catch { fail(run, error) }
    }

    // MARK: Steps

    private func name(_ run: Run) -> String { AereAgent(kind: run.kind).displayName }
    private static func tooOld(_ name: String) -> String { "This \(name) can\u{2019}t be signed in from here. Update it on that Mac." }
    private func isOn(_ run: Run) -> Bool { runs[run.kind] === run && !run.step.isOver }

    private func show(_ page: RemoteSignIn.Page, _ run: Run) {
        guard isOn(run), run.page == nil else { return }
        guard RemoteSignInPages.mayOpen(page.address, for: run.kind.rawValue) else { return fail(run, "\(name(run)) named a page Aere doesn\u{2019}t know, so it wasn\u{2019}t opened.") }
        run.page = page
        if [.claude, .codex].contains(run.kind) { known[run.kind.rawValue]?.isUnchecked = true }
        say(.page(page), of: run)
    }

    private func hand(_ code: String, to run: Run) {
        if let command = run.command {
            // Its pipe may hold up whoever writes.
            Task.detached {
                guard !command.send(code: code) else { return }
                await self.fail(run, "The sign-in stopped before the code arrived.")
            }
        } else if let server = run.server, let attempt = run.attempt {
            Task { do { try await server.complete(attempt, code: code) } catch { fail(run, error) } }
        }
    }

    private func say(_ step: RemoteSignIn.Step, of run: Run) {
        run.step = step
        for connection in RemoteHost.shared.connections where connection.device == run.device { connection.send(.signIn(run.wire)) }
    }

    private func done(_ run: Run, email: String?, endsAt: Date? = nil) {
        // (Also where the phone gave it up meanwhile: it is signed in now.)
        var it = known[run.kind.rawValue] ?? Known()
        guard !it.isSignedOutHere else { return finish(run, .failed(Self.didntFinish)) }
        if let email { it.set(email) }
        it.endsAt = endsAt
        known[run.kind.rawValue] = it
        run.task = Task {
            // A key it had, and that was refused maybe, would still count. Before anything that waited is sent.
            await AgentCredentials.shared.forgetOwnKey(of: run.kind)
            AgentPaneSignInMemory.set(run.kind, needsSignIn: false)
            guard self.isOn(run) else { return RemoteHost.shared.projectsChanged() }
            // The phone sends what waited as soon as it hears of it: the agent has to be among the ready ones by then.
            await RemoteHostProjects.lookForAgents()
            guard self.isOn(run) else { return }
            self.finish(run, .done(account: email))
        }
    }

    private func fail(_ run: Run, _ error: Error) {
        switch error {
        case AgentSignInError.cancelled, is CancellationError: fail(run, "The sign-in was stopped.")
        case AgentSignInError.timedOut: fail(run, "The sign-in took too long.")
        case AgentSignInError.denied(let why) where !why.isEmpty, AgentSignInError.badResponse(let why) where !why.isEmpty, OpenCodeSignInError.badResponse(let why) where !why.isEmpty: fail(run, why)
        default: fail(run, Self.didntFinish)
        }
    }

    private func fail(_ run: Run, _ why: String) {
        guard isOn(run), !run.isIn else { return }
        finish(run, .failed(String(why.prefix(300))))
    }

    private func finish(_ run: Run, _ step: RemoteSignIn.Step) {
        guard isOn(run) else { return }
        end(run)
        say(step, of: run)
        RemoteHost.shared.projectsChanged()
    }

    /// Ends whatever it started. The agent may have been signed in at the last moment: whose account it is, is looked at all the same.
    private func end(_ run: Run) {
        run.limit?.cancel()
        run.watch?.cancel()
        if !run.isIn { run.task?.cancel() }
        let (command, server, attempt) = (run.command, run.server, run.attempt)
        (run.command, run.server, run.attempt) = (nil, nil, nil)
        let kind = run.kind, route = run.isIn || known[kind.rawValue]?.isUnchecked != true ? nil : run.route
        if route != nil { checking.insert(kind) }
        Task {
            await command?.cancel()
            if let attempt { await server?.cancel(attempt) }
            await server?.close()
            if let route { _ = await check(kind, route, of: run) }
        }
    }

    /// A phone that comes back hears how far its sign-ins are.
    func sayAgain(to connection: RemoteHostConnection) {
        for run in runs.values where run.device == connection.device { connection.send(.signIn(run.wire)) }
    }

    /// The person signs it in or out on this Mac.
    func stop(_ kind: AgentPaneAgentKind) {
        guard let run = runs[kind], !run.isIn else { return }
        fail(run, "\(name(run)) is being signed in on that Mac.")
        runs[kind] = nil
    }

    /// Those of a device that may not come in any more; nil: all.
    func stopAll(of device: String? = nil) {
        for run in runs.values where device == nil || run.device == device {
            end(run)
            runs[run.kind] = nil
        }
        if let device { tries[device] = nil }
    }

    func resetForTests() {
        stopAll()
        tries = [:]
        lookedAt = [:]
        checking = []
        looking?.cancel()
        looking = nil
        loaded = nil
        signedOut = []
        (Self.longest, Self.longestStart) = (900, 60)
        defaults.removeObject(forKey: Self.knownKey)
    }
}
