//
//  AgentSignInSheet.swift
//  Aere Browser
//
//  (2026-12-16, "Make agent sign-in feel like a normal sign-in") Signing an agent in from Settings ▸ AI Agents ("Sign
//  in…") happens in this sheet, never in Terminal. Before, Aere wrote a `Sign in to <Agent>.command` script and opened
//  it in Terminal, which looked like something was happening behind the person's back.
//
//  The sheet (`aere.agentSignIn`, 420 pt, mockup /agent-sign-in/signin-*.png) goes through four stages, its accessibility
//  value says which: `asking` ("Asking Antigravity how it signs in…"), `choose` (one button per way the agent offers,
//  `aere.agentSignIn.method.<n>`; the agent's own recommendation is primary, see `Stage.choose`), `waiting` ("Finish in your browser", the agent's
//  one-time code when it printed one (`aere.agentSignIn.code`), "Open the sign-in page" (`aere.agentSignIn.openAgain`)
//  once the address is known, and a "Paste a code" box (`aere.agentSignIn.paste` + `aere.agentSignIn.sendCode`) when the
//  sign-in may give one), then `done` ("You're signed in", the account when the agent says it, `aere.agentSignIn.account`,
//  and Done) or `failed` (why, Try again). Cancel (Esc) stops the sign-in and ends whatever it started.
//
//  Every sign-in is the agent's own (`AgentSignInRoute`, from `AgentPaneLaunching.signInRoute`):
//    • Claude Code, Antigravity, GitHub Copilot: ACP (`AgentACPSignIn`). The methods are the agent's own; an "agent"
//      method is `authenticate` (Antigravity's "Continue with Google": agy opens Google's page itself); a terminal method
//      is its own login program run out of sight (`AgentLoginCommand`: Claude Code's `auth login`, `copilot login`).
//      The agents' own API-key methods are left out: "Use an API key" is Aere's (below).
//    • Codex: `codex app-server` account calls (`CodexAccount.signInWithChatGPT`), what the "ChatGPT plan" line does.
//    • OpenCode: its own local sign-in service (`OpenCodeSignInServer`): one button per provider it can sign in to, its own
//      account first and the only one that can be primary (2026-12-27: it was whichever came first by name, DigitalOcean).
//  (2026-12-29) Claude Code, Codex and Antigravity have one more button, "Use an API key" (`AgentOwnKey`): stage `key`, a secure field
//  (`aere.agentSignIn.key`) with "Check and Add" (`aere.agentSignIn.addKey`), and "Save Anyway" (`aere.agentSignIn.saveKeyAnyway`) where the
//  service couldn't be asked.
//  Aere never reads or stores the agent's sign-in: the agent keeps it where it always does.
//

import AereAgentKit
import AppKit
import Foundation

/// How the sign-in sheet reaches an agent.
nonisolated enum AgentSignInRoute: Sendable {
    /// An ACP agent's own program, as its chats run it.
    case acp(AgentChatLaunch)
    /// `codex app-server`, for Codex's own account calls.
    case codex(AgentChatLaunch)
    /// OpenCode's program and environment, for its local sign-in service.
    case openCode(program: URL, environment: [String: String], workingDirectory: URL)
}

@MainActor
final class AgentSignInSheetController: NSObject {
    /// The sheet that is open (at most one). Strong: nothing else keeps the controller alive while its sheet shows (the
    /// panel holds only the view, whose callbacks are weak); `finish` lets it go.
    private(set) static var current: AgentSignInSheetController?
    /// (Tests) Addresses the sheet asked to open; in tests nothing is opened in a real browser. Not kept in the real app.
    private(set) static var openedURLs: [URL] = []
    static func resetForTests() { openedURLs = [] }

    /// One way to sign in, as a button.
    enum Choice {
        case acp(AgentSignInMethod)
        case codexChatGPT
        case openCode(OpenCodeSignInChoice, signedIn: Bool)
        /// An API key of the person's own (`AgentOwnKey`).
        case ownKey
    }

    enum Stage: Equatable {
        case asking(String)
        /// `primary`: the button that looks like the answer and takes Return. Nil: none does.
        case choose(intro: String, titles: [String], primary: Int?)
        case waiting(Waiting)
        case key(problem: String, mayInsist: Bool, isChecking: Bool)
        case done(account: String?)
        case failed(String)

        var name: String {
            switch self {
            case .asking: "asking"
            case .choose: "choose"
            case .waiting: "waiting"
            case .key: "key"
            case .done: "done"
            case .failed: "failed"
            }
        }
    }

    struct Waiting: Equatable {
        var text: String
        var hint: String?
        var code: String?
        var address: URL?
        var acceptsPaste = false
    }

    let kind: AgentPaneAgentKind
    let agentName: String
    let view: AgentSignInSheetView
    private var panel: NSPanel?
    private var done: ((Bool) -> Void)?
    private var route: AgentSignInRoute?
    private var choices: [Choice] = []
    private var task: Task<Void, Never>?
    /// A pasted code on its way to OpenCode (ended with the rest by `stop`).
    private var codeTask: Task<Void, Never>?
    /// The agent finished signing in (Cancel while Aere still asks who it is still counts as signed in).
    private var didSignIn = false
    /// With a key of the person's own, not with an account.
    private var usedKey = false
    /// OpenCode sign-ins that failed in this sheet ("<integration>/<method>"): Try again offers that provider's next way.
    private var failedOpenCodeWays: Set<String> = []
    /// The OpenCode providers as last read (to tell whether a failed provider has another way).
    private var openCodeIntegrations: [OpenCodeIntegration] = []
    private var parentCloseObserver: NSObjectProtocol?
    private var command: AgentLoginCommand?
    private var openCode: OpenCodeSignInServer?
    private var openCodeAttempt: OpenCodeSignInAttempt?
    /// Whether the agent can say who is signed in (ACP `auth.status`).
    private var reportsAccount = false
    private(set) var stage: Stage = .asking("") {
        didSet {
            if case .done = stage { didSignIn = true }
            view.show(stage, agent: agentName, kind: kind)
        }
    }

    init(kind: AgentPaneAgentKind) {
        self.kind = kind
        agentName = AereAgent(kind: kind).displayName
        view = AgentSignInSheetView(kind: kind)
        super.init()
        view.onChoice = { [weak self] index in self?.choose(index) }
        view.onCancel = { [weak self] in self?.cancelPressed() }
        view.onDone = { [weak self] in self?.finish(signedIn: true) }
        view.onTryAgain = { [weak self] in self?.load() }
        view.onOpenAgain = { [weak self] in self?.openAgain() }
        view.onAddKey = { [weak self] key, isSure in self?.addKey(key, isSure: isSure) }
        view.onSendCode = { [weak self] code in self?.sendCode(code) }
    }

    /// Opens the sheet on `window` for `kind`; `done(signedIn)` when it closes. A sheet already open is brought forward.
    @discardableResult
    static func present(_ kind: AgentPaneAgentKind, in window: NSWindow, done: @escaping (Bool) -> Void) -> AgentSignInSheetController {
        if let current {
            if let panel = current.panel, panel.sheetParent != nil {
                panel.makeKeyAndOrderFront(nil)
                return current
            }
            // Its Settings window closed under it: end that sign-in before starting another.
            current.finish(signedIn: false)
        }
        let controller = AgentSignInSheetController(kind: kind)
        controller.begin(in: window, done: done)
        return controller
    }

    func begin(in window: NSWindow, done: @escaping (Bool) -> Void) {
        self.done = done
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: AgentSignInSheetView.width, height: 240),
                            styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = view
        panel.isReleasedWhenClosed = false
        // A sheet doesn't take its window's look by itself: Settings in dark mode gets a dark sheet.
        panel.appearance = window.effectiveAppearance
        self.panel = panel
        Self.current = self
        RemoteHostSignIns.shared.stop(kind)
        // Settings closed under the sheet: end the sign-in and everything it started.
        parentCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                                     queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(signedIn: self?.didSignIn ?? false) }
        }
        view.onResize = { [weak self] in self?.fitPanel() }
        load()
        window.beginSheet(panel)
    }

    private func fitPanel() {
        guard let panel else { return }
        let size = NSSize(width: AgentSignInSheetView.width, height: view.fittingHeight())
        if panel.contentRect(forFrameRect: panel.frame).size != size { panel.setContentSize(size) }
    }

    // MARK: Asking the agent

    /// Asks the agent how it signs in (again, after Try again).
    func load() {
        stop()
        choices = []
        (didSignIn, usedKey) = (false, false)
        stage = .asking("Asking \(agentName) how it signs in…")
        task = Task { [weak self] in
            guard let self else { return }
            guard let launcher = AgentPaneServices.launcher, let route = await launcher.signInRoute(self.kind) else {
                self.stage = .failed("\(self.agentName) isn't set up on this Mac yet. Set it up first, then sign in.")
                return
            }
            guard !Task.isCancelled else { return }
            self.route = route
            await self.readChoices(route)
        }
    }

    private func readChoices(_ route: AgentSignInRoute) async {
        switch route {
        case .acp(let launch):
            do {
                let offer = try await AgentACPSignIn.offer(launch: launch)
                guard !Task.isCancelled else { return }
                reportsAccount = offer.reportsAccount
                let methods = Self.usable(offer.methods, environment: launch.environment)
                let hasKey = await AgentCredentials.shared.ownKeyInfo(of: kind) != nil
                guard !Task.isCancelled else { return }
                guard !methods.isEmpty else {
                    stage = .failed("\(agentName) didn't offer a way to sign in from Aere. Update it, then try again.")
                    return
                }
                choices = methods.map { .acp($0) }
                offerChoices(intro: hasKey ? "\(agentName) uses your API key. Sign in with an account, and it uses that one from then on." : Self.intro(kind),
                             titles: methods.map { Self.title(for: $0, kind: kind) })
            } catch {
                guard !Task.isCancelled else { return }
                stage = .failed("Aere couldn't ask \(agentName) how it signs in. Try again in a moment.")
            }
        case .codex:
            choices = [.codexChatGPT]
            offerChoices(intro: Self.intro(kind), titles: ["Sign in with ChatGPT"])
        case .openCode(let program, let environment, let folder):
            stage = .asking("Starting OpenCode's sign-in…")
            let server = OpenCodeSignInServer(program: program, environment: environment, workingDirectory: folder)
            openCode = server
            do {
                try await server.start()
                let integrations = try await server.integrations()
                guard !Task.isCancelled else { return }
                openCodeIntegrations = integrations
                let picks = Self.openCodePicks(integrations, skipping: failedOpenCodeWays)
                guard !picks.isEmpty else {
                    stage = .failed("OpenCode didn't offer any accounts to sign in to. Keys go under Your own keys below.")
                    return
                }
                choices = picks.map { .openCode($0.choice, signedIn: $0.signedIn) }
                stage = .choose(intro: Self.intro(kind), titles: picks.map { $0.title }, primary: Self.openCodePrimary(picks.map { ($0.choice, $0.signedIn) }))
            } catch OpenCodeSignInError.unsupported {
                guard !Task.isCancelled else { return }
                stage = .failed("This OpenCode is too old to sign in from Aere. Update OpenCode, then try again.")
            } catch {
                guard !Task.isCancelled else { return }
                stage = .failed("OpenCode's sign-in didn't start. Try again in a moment.")
            }
        }
    }

    /// The agent's own ways, and after them a key of the person's own where the agent takes one.
    private func offerChoices(intro: String, titles: [String]) {
        var titles = titles
        if AgentOwnKey.service(of: kind) != nil {
            choices.append(.ownKey)
            titles.append("Use an API key")
        }
        stage = .choose(intro: intro, titles: titles, primary: 0)
    }

    /// The methods worth a button: no API-key methods, ways that paste a code last. Antigravity's Gemini Enterprise
    /// method opens no page: it needs a Google Cloud project and credentials already on this Mac, and fails at once
    /// without them (agy 1.5.29), so it is offered only when the person's environment names a project.
    static func usable(_ methods: [AgentSignInMethod], environment: [String: String] = [:]) -> [AgentSignInMethod] {
        let hasCloudProject = !(environment["GOOGLE_CLOUD_PROJECT"] ?? "").isEmpty
        let kept = methods.filter { !$0.isKeyMethod && ($0.id != "agent-platform" || hasCloudProject) }
        let byCode = kept.filter { isPasteCode($0) }
        return kept.filter { !isPasteCode($0) } + byCode
    }

    /// A method its agent describes as signing in from a terminal by pasting a code (works without a browser here).
    static func isPasteCode(_ method: AgentSignInMethod) -> Bool {
        let words = (method.name + " " + (method.detail ?? "")).lowercased()
        return words.contains("terminal") || words.contains("paste")
    }

    /// A button's words: the agent's own name for the method, in plain words where it talks about a terminal.
    static func title(for method: AgentSignInMethod, kind: AgentPaneAgentKind) -> String {
        if kind == .copilot, method.id == "copilot-login" { return "Continue with GitHub" }
        if isPasteCode(method) { return "Sign in with a code instead" }
        let detail = method.detail.flatMap { detail -> String? in
            // "Use Anthropic Console (API usage billing)" → "API usage billing".
            // Only a note that ends the description ("… (formerly Vertex AI) with …" is part of a sentence).
            guard detail.hasSuffix(")"), let open = detail.lastIndex(of: "(") else { return nil }
            let inside = detail[detail.index(after: open)..<detail.index(before: detail.endIndex)].trimmingCharacters(in: .whitespaces)
            return inside.isEmpty || inside.count > 40 ? nil : inside
        }
        return detail.map { "\(method.name) · \($0)" } ?? method.name
    }

    static func intro(_ kind: AgentPaneAgentKind) -> String {
        switch kind {
        case .antigravity: "Antigravity needs you signed in to your Google account before it can chat."
        case .claude: "Claude Code needs you signed in. Pick how you pay for Claude."
        case .copilot: "GitHub Copilot needs you signed in to your GitHub account."
        case .codex: "Codex uses your ChatGPT plan."
        case .opencode: "OpenCode works with local models and your own keys already. Sign in to add an account you pay for."
        }
    }

    /// OpenCode's own account, unless it is signed in already. Every other provider is the person's to pick.
    static func openCodePrimary(_ picks: [(choice: OpenCodeSignInChoice, signedIn: Bool)]) -> Int? {
        picks.firstIndex { $0.choice.integrationID == OpenCodeIntegration.ownID && !$0.signedIn }
    }

    /// One button per OpenCode provider: its first browser sign-in that isn't marked legacy, signed-in ones marked. A way
    /// that already failed in this sheet (`skipping`, "<integration>/<method>") gives its place to the provider's next way
    /// (2026-12-16: OpenCode's newer "Sign in with ChatGPT" got a 400 from OpenAI for a free plan; its older one works).
    static func openCodePicks(_ integrations: [OpenCodeIntegration], skipping: Set<String> = [])
        -> [(choice: OpenCodeSignInChoice, title: String, signedIn: Bool)] {
        integrations.compactMap { integration in
            let untried = integration.choices.filter { !skipping.contains("\($0.integrationID)/\($0.methodID)") }
            func notLegacy(_ list: [OpenCodeSignInChoice]) -> [OpenCodeSignInChoice] { list.filter { !$0.label.lowercased().contains("legacy") } }
            guard let choice = notLegacy(untried).first ?? untried.first ?? notLegacy(integration.choices).first
                    ?? integration.choices.first else { return nil }
            // "(legacy)" is OpenCode's note for itself; the button needn't say it.
            let own = choice.label.replacingOccurrences(of: "(legacy)", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespaces)
            let label = own.lowercased().contains(integration.name.lowercased()) || integration.name.isEmpty
                ? own : "\(integration.name) · \(own)"
            return (choice, integration.isWorking ? "\(label) ✓" : label, integration.isWorking)
        }
    }

    // MARK: Signing in

    private func choose(_ index: Int) {
        guard case .choose = stage, choices.indices.contains(index), let route else { return }
        let choice = choices[index]
        stop(keepOpenCode: true)
        switch (choice, route) {
        case (.acp(let method), .acp(let launch)):
            switch method.kind {
            case .agent: runAgentMethod(method, launch: launch)
            case .command(let executable, let arguments): runCommand(executable: executable, arguments: arguments, launch: launch)
            }
        case (.codexChatGPT, .codex(let launch)):
            runCodex(launch)
        case (.openCode(let pick, _), .openCode):
            runOpenCode(pick)
        case (.ownKey, _):
            stage = .key(problem: "", mayInsist: false, isChecking: false)
        default:
            stage = .failed("That way to sign in isn't available any more. Try again.")
        }
    }

    /// Tried with its service first. The field keeps what was pasted until it is taken.
    private func addKey(_ key: String, isSure: Bool) {
        guard panel != nil, case .key(_, _, false) = stage else { return }
        stage = .key(problem: "", mayInsist: false, isChecking: true)
        task = Task { [weak self, kind] in
            let outcome = await AgentCredentials.shared.addOwnKey(key, of: kind, saveAnyway: isSure)
            guard let self, !Task.isCancelled else { return }
            switch outcome {
            case .saved:
                self.usedKey = true
                self.stage = .done(account: "With your API key")
            case .notSaved(let why): self.stage = .key(problem: why, mayInsist: false, isChecking: false)
            case .unsure(let why): self.stage = .key(problem: why, mayInsist: true, isChecking: false)
            case .cancelled: self.stage = .key(problem: "", mayInsist: false, isChecking: false)
            }
        }
    }

    private var browserHint: String? {
        switch kind {
        case .antigravity: "Google may ask you to make sure you downloaded Antigravity from Google. That's Google's usual check for Antigravity: press Sign in."
        default: nil
        }
    }

    /// The agent signs in by itself (`authenticate`): it opens its own page in the browser.
    private func runAgentMethod(_ method: AgentSignInMethod, launch: AgentChatLaunch) {
        stage = .waiting(Waiting(text: "\(agentName) opened its sign-in page in your browser. Sign in there, then come back.", hint: browserHint))
        task = Task { [weak self] in
            do {
                try await AgentACPSignIn.authenticate(launch: launch, methodID: method.id)
                await self?.signedIn(launch: launch)
            } catch {
                self?.failed(error)
            }
        }
    }

    /// The agent's own login program, out of sight: its address and code show here, a pasted code goes to it.
    private func runCommand(executable: URL, arguments: [String], launch: AgentChatLaunch) {
        let command = AgentLoginCommand(executable: executable, arguments: arguments, base: launch)
        self.command = command
        stage = .waiting(Waiting(text: "Sign in on the page in your browser, then come back. If it didn't open by itself, press Open the sign-in page.",
                                 hint: browserHint, acceptsPaste: true))
        do {
            try command.start()
        } catch {
            self.command = nil
            stage = .failed("\(agentName)'s sign-in couldn't start. Try again.")
            return
        }
        let updates = command.updates
        let watcher = Task { [weak self] in
            for await update in updates {
                guard let self, self.command === command, case .waiting(var waiting) = self.stage else { return }
                switch update {
                case .address(let url): if Self.isOpenable(url) { waiting.address = url }
                case .code(let code): waiting.code = code
                case .reply(let words): waiting.hint = words
                }
                self.stage = .waiting(waiting)
            }
        }
        task = Task { [weak self] in
            let status = await command.finish()
            watcher.cancel()
            guard let self, !Task.isCancelled, self.command === command else { return }
            self.command = nil
            if status == 0 {
                await self.signedIn(launch: launch)
            } else {
                let line = command.lastOutputLine
                self.stage = .failed(line.isEmpty ? "The sign-in didn't finish. Try again." : "The sign-in didn't finish: \(line)")
            }
        }
    }

    private func runCodex(_ launch: AgentChatLaunch) {
        stage = .waiting(Waiting(text: "Sign in with ChatGPT in your browser, then come back."))
        task = Task { [weak self] in
            do {
                let account = try await CodexAccount.signInWithChatGPT(launch: launch, openURL: { [weak self] url in
                    await self?.openCodexPage(url)
                })
                guard let self, !Task.isCancelled else { return }
                if case .chatGPT(let email, _) = account { self.stage = .done(account: email) } else { self.stage = .done(account: nil) }
            } catch {
                self?.failed(error)
            }
        }
    }

    /// Codex gave its sign-in address: open it, and offer it again in the sheet.
    private func openCodexPage(_ url: URL) {
        guard case .waiting(var waiting) = stage, Self.isOpenable(url) else { return }
        Self.open(url)
        waiting.address = url
        stage = .waiting(waiting)
    }

    private func runOpenCode(_ pick: OpenCodeSignInChoice) {
        guard let server = openCode else { stage = .failed("OpenCode's sign-in stopped. Try again."); return }
        stage = .waiting(Waiting(text: "Opening the sign-in page…"))
        task = Task { [weak self] in
            do {
                let attempt = try await server.begin(pick)
                guard let self, !Task.isCancelled else { return }
                self.openCodeAttempt = attempt
                Self.open(attempt.url)
                self.stage = .waiting(Waiting(text: "Sign in on the page in your browser, then come back.",
                                              hint: attempt.instructions.isEmpty ? nil : attempt.instructions,
                                              code: AgentLoginCommand.code(in: attempt.instructions),
                                              address: Self.isOpenable(attempt.url) ? attempt.url : nil,
                                              acceptsPaste: attempt.mode == .code || attempt.acceptsPaste))
                let deadline = Date().addingTimeInterval(AgentACPSignIn.signInTimeout)
                while !Task.isCancelled, Date() < deadline {
                    try await Task.sleep(for: .seconds(1))
                    switch try await server.status(attempt) {
                    case .pending: continue
                    case .complete:
                        self.openCodeAttempt = nil
                        self.stage = .done(account: nil)
                        return
                    case .failed(let why):
                        self.openCodeAttempt = nil
                        let said = why.hasSuffix(".") ? why : why + "."
                        self.stage = .failed("The sign-in didn't finish: \(said)" + self.openCodeFailed(pick))
                        return
                    case .expired:
                        self.openCodeAttempt = nil
                        self.stage = .failed("The sign-in page expired. Try again.")
                        return
                    }
                }
                if !Task.isCancelled { self.failed(AgentSignInError.timedOut) }
            } catch {
                self?.failed(error)
            }
        }
    }

    /// Remembers a failed OpenCode way; the words that say Try again offers the provider's other way, when it has one.
    private func openCodeFailed(_ pick: OpenCodeSignInChoice) -> String {
        failedOpenCodeWays.insert("\(pick.integrationID)/\(pick.methodID)")
        guard let integration = openCodeIntegrations.first(where: { $0.id == pick.integrationID }),
              integration.choices.contains(where: { !failedOpenCodeWays.contains("\($0.integrationID)/\($0.methodID)") }) else { return "" }
        return " Press Try again to use \(integration.name)'s other way to sign in."
    }

    private func sendCode(_ code: String) {
        guard case .waiting = stage else { return }
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, case .waiting(var waiting) = stage, command != nil || (openCode != nil && openCodeAttempt != nil) else { return }
        if let command {
            waiting.hint = "Checking the code…"   // then the agent's own answer, when it keeps waiting
            stage = .waiting(waiting)
            // (Nightly review) Never on the main actor: the pipe write blocks while the program doesn't read its stdin
            // (`AgentChatProcess.queueWrite`), and only `stop` from here could end that. A cancel ends the program, and
            // the write with it.
            codeTask?.cancel()
            codeTask = Task { [weak self] in
                let sent = await Task.detached { command.send(code: text) }.value
                guard !sent, !Task.isCancelled, let self, self.command === command, case .waiting = self.stage else { return }
                self.stage = .failed("\(self.agentName)'s sign-in stopped before the code arrived. Try again.")
            }
            return
        }
        if let server = openCode, let attempt = openCodeAttempt {
            // OpenCode answers through the attempt's status (checked every second): finished or failed.
            waiting.hint = "Checking the code…"
            stage = .waiting(waiting)
            codeTask?.cancel()
            codeTask = Task { [weak self] in
                do {
                    try await server.complete(attempt, code: text)
                } catch {
                    guard let self, self.openCodeAttempt?.attemptID == attempt.attemptID else { return }
                    self.failed(error)
                }
            }
        }
    }

    private func openAgain() {
        guard case .waiting(let waiting) = stage, let address = waiting.address else { return }
        Self.open(address)
    }

    /// (Nightly security SEC-F1) Whether Aere may open `url` as a sign-in page: https, or plain http only on this Mac
    /// (a login program's own local page, 127.0.0.1 / localhost / ::1). A sign-in address comes from what an agent or
    /// its login program printed: a plain-http page on another host would send the sign-in in the clear, and any other
    /// scheme (file:, javascript:, an app's own) is never opened from here.
    static func isOpenable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    /// Opens a sign-in address in the person's default browser (only in the real app; tests record it).
    static func open(_ url: URL) {
        guard isOpenable(url) else { return }
        guard AgentCredentials.isRealApp else {
            openedURLs.append(url)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func signedIn(launch: AgentChatLaunch) async {
        guard !Task.isCancelled else { return }
        didSignIn = true
        // The account the person just picked is to pay, not the key they gave it before.
        await AgentCredentials.shared.forgetOwnKey(of: kind)
        guard !Task.isCancelled else { return }
        stage = .asking("Checking with \(agentName)…")
        let account = reportsAccount ? await AgentACPSignIn.account(launch: launch) : nil
        guard !Task.isCancelled else { return }
        let line = account.map { account in account.email.map { "\(account.label) · \($0)" } ?? account.label }
        stage = .done(account: line)
    }

    private func failed(_ error: Error) {
        guard !Task.isCancelled else { return }
        switch error {
        case AgentSignInError.cancelled: return
        case AgentSignInError.timedOut: stage = .failed("The sign-in took too long, so Aere stopped waiting. Try again.")
        case AgentSignInError.denied(let why), AgentSignInError.badResponse(let why):
            stage = .failed(why.isEmpty ? "The sign-in didn't finish. Try again." : "The sign-in didn't finish: \(why)")
        case OpenCodeSignInError.badResponse(let why): stage = .failed("OpenCode couldn't finish the sign-in: \(why)")
        default: stage = .failed("The sign-in didn't finish. Try again.")
        }
    }

    // MARK: Closing

    private func cancelPressed() {
        if case .done = stage { finish(signedIn: true) } else { finish(signedIn: didSignIn) }
    }

    /// Stops what the sheet started (the agent's sign-in, its login program, OpenCode's service unless `keepOpenCode`).
    private func stop(keepOpenCode: Bool = false) {
        task?.cancel()
        task = nil
        if let command {
            self.command = nil
            Task { await command.cancel() }
        }
        codeTask?.cancel()
        codeTask = nil
        if let server = openCode {
            let attempt = openCodeAttempt
            openCodeAttempt = nil
            let closing = !keepOpenCode
            if closing { openCode = nil }
            // In order: the attempt is deleted before the server ends (a request after `close` is refused, never sent).
            if attempt != nil || closing {
                Task {
                    if let attempt { await server.cancel(attempt) }
                    if closing { await server.close() }
                }
            }
        }
    }

    func finish(signedIn: Bool) {
        stop()
        if let parentCloseObserver {
            NotificationCenter.default.removeObserver(parentCloseObserver)
            self.parentCloseObserver = nil
        }
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
        panel?.orderOut(nil)
        panel = nil
        if Self.current === self { Self.current = nil }
        // (A key says nothing of whose account a phone may sign in with: `keyChanged`.)
        if signedIn, !usedKey { RemoteHostSignIns.shared.signedInHere(kind) }
        let done = self.done
        self.done = nil
        done?(signedIn)
    }
}

// MARK: - The sheet's view

final class AgentSignInSheetView: FlippedDrawnView, NSTextFieldDelegate {
    static let width: CGFloat = 420
    static let padding: CGFloat = 24

    var onChoice: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?
    var onTryAgain: (() -> Void)?
    var onOpenAgain: (() -> Void)?
    var onSendCode: ((String) -> Void)?
    /// The key, and whether to keep it though its service couldn't be asked.
    var onAddKey: ((String, Bool) -> Void)?
    var onResize: (() -> Void)?

    private let kind: AgentPaneAgentKind
    private let logo: AgentBrandLogoView
    let titleLabel = ScribbleLabels.body("", size: 19, swatch: .ink, weight: .bold)
    let messageLabel = AgentsLayout.valueLabel("", size: 13.5, swatch: .ink)
    let hintLabel = AgentsLayout.valueLabel("", size: 12.5, swatch: .inkSecondary)
    let codeLabel = AgentsLayout.valueLabel("", size: 26, swatch: .ink, weight: .bold)
    let accountLabel = AgentsLayout.valueLabel("", size: 13.5, swatch: .ink, weight: .semibold)
    let trustLabel = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary)
    let pasteField = NSTextField(string: "")
    let keyField = NSSecureTextField(string: "")
    let addKeyButton = ScribbleNSButton.make("Check and Add", identifier: "aere.agentSignIn.addKey", style: .primary, target: nil, action: nil)
    let saveKeyAnywayButton = ScribbleNSButton.make("Save Anyway", identifier: "aere.agentSignIn.saveKeyAnyway", target: nil, action: nil)
    private(set) var methodButtons: [ScribbleNSButton] = []
    let openAgainButton = ScribbleNSButton.make("Open the sign-in page", identifier: "aere.agentSignIn.openAgain", target: nil, action: nil)
    let sendCodeButton = ScribbleNSButton.make("Send code", identifier: "aere.agentSignIn.sendCode", target: nil, action: nil)
    let cancelButton = ScribbleNSButton.make("Cancel", identifier: "aere.agentSignIn.cancel", target: nil, action: nil)
    let doneButton = ScribbleNSButton.make("Done", identifier: "aere.agentSignIn.done", style: .primary, target: nil, action: nil)
    let tryAgainButton = ScribbleNSButton.make("Try again", identifier: "aere.agentSignIn.tryAgain", style: .primary, target: nil, action: nil)
    private var stageName = "asking"
    private var showsInk = false
    private var showsCheck = false
    private var pasteBox: NSRect = .zero
    private var codeBox: NSRect = .zero
    private var keyBox: NSRect = .zero
    private var inkRect: NSRect = .zero
    private var checkRect: NSRect = .zero

    init(kind: AgentPaneAgentKind) {
        self.kind = kind
        logo = AgentBrandLogoView(logo: AereAgent(kind: kind).logo, size: 30)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 240))
        ScribbleLabels.identify(self, "aere.agentSignIn", label: "Sign in to \(AereAgent(kind: kind).displayName)")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        AgentsLayout.wrap(titleLabel)
        for (label, id) in [(messageLabel, "aere.agentSignIn.message"), (hintLabel, "aere.agentSignIn.hint"),
                            (codeLabel, "aere.agentSignIn.code"), (accountLabel, "aere.agentSignIn.account")] {
            AgentsLayout.wrap(label)
            AgentsLayout.expose(label, id)
        }
        ScribbleLabels.identify(titleLabel, "aere.agentSignIn.title")
        codeLabel.font = NSFont.monospacedSystemFont(ofSize: 26, weight: .bold)
        codeLabel.alignment = .center
        codeLabel.isSelectable = true
        AgentsLayout.wrap(trustLabel)
        trustLabel.stringValue = "You sign in on the provider's own page. \(AereAgent(kind: kind).displayName) keeps you signed in; Aere never sees your password."
        ScribbleLabels.identify(trustLabel, "aere.agentSignIn.trust")
        ScribbleLabels.makePlain(pasteField, font: AereTheme.nsBodyFont(size: 13), multiline: false, placeholder: "Got a code? Paste it here")
        ScribbleLabels.identify(pasteField, "aere.agentSignIn.paste", label: "Code from the sign-in page")
        pasteField.delegate = self
        pasteField.target = self
        pasteField.action = #selector(sendPressed)
        let prefix = AgentOwnKey.service(of: kind)?.keyPrefix ?? ""
        ScribbleLabels.makePlain(keyField, font: AereTheme.nsBodyFont(size: 13), multiline: false, placeholder: prefix.isEmpty ? "Paste a key" : "Paste a key (it starts with \(prefix))")
        ScribbleLabels.identify(keyField, "aere.agentSignIn.key", label: "API key")
        keyField.delegate = self
        keyField.target = self
        keyField.action = #selector(addKeyPressed)
        // Only Return adds it, not leaving the field or closing the sheet.
        keyField.cell?.sendsActionOnEndEditing = false
        addKeyButton.target = self
        addKeyButton.action = #selector(addKeyPressed)
        saveKeyAnywayButton.target = self
        saveKeyAnywayButton.action = #selector(saveKeyAnywayPressed)
        openAgainButton.target = self
        openAgainButton.action = #selector(openAgainPressed)
        sendCodeButton.target = self
        sendCodeButton.action = #selector(sendPressed)
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        doneButton.target = self
        doneButton.action = #selector(donePressed)
        tryAgainButton.target = self
        tryAgainButton.action = #selector(tryAgainPressed)
        [logo, titleLabel, messageLabel, hintLabel, codeLabel, accountLabel, trustLabel, pasteField, openAgainButton,
         sendCodeButton, cancelButton, doneButton, tryAgainButton, keyField, addKeyButton, saveKeyAnywayButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func accessibilityValue() -> Any? { stageName }

    // MARK: Showing a stage

    func show(_ stage: AgentSignInSheetController.Stage, agent: String, kind: AgentPaneAgentKind) {
        stageName = stage.name
        methodButtons.forEach { $0.removeFromSuperview() }
        methodButtons = []
        let hidden: [NSView] = [hintLabel, codeLabel, accountLabel, trustLabel, pasteField, openAgainButton, sendCodeButton,
                                doneButton, tryAgainButton, keyField, addKeyButton, saveKeyAnywayButton]
        hidden.forEach { $0.isHidden = true }
        cancelButton.isHidden = false
        cancelButton.title = "Cancel"
        showsInk = false
        showsCheck = false
        switch stage {
        case .asking(let text):
            set(titleLabel, "Sign in to \(agent)")
            set(messageLabel, text)
            showsInk = true
        case .choose(let intro, let titles, let primary):
            set(titleLabel, "Sign in to \(agent)")
            set(messageLabel, intro)
            for (index, title) in titles.enumerated() {
                let button = ScribbleNSButton.make(title, identifier: "aere.agentSignIn.method.\(index)",
                                                   style: index == primary ? .primary : .secondary, target: self, action: #selector(methodPressed(_:)))
                button.tag = index
                if index == primary { button.keyEquivalent = "\r" }
                methodButtons.append(button)
                addSubview(button)
            }
            trustLabel.isHidden = false
        case .waiting(let waiting):
            set(titleLabel, "Finish in your browser")
            set(messageLabel, waiting.text)
            showsInk = true
            if let hint = waiting.hint {
                set(hintLabel, hint)
                hintLabel.isHidden = false
            }
            if let code = waiting.code {
                set(codeLabel, code)
                codeLabel.isHidden = false
            }
            openAgainButton.isHidden = waiting.address == nil
            pasteField.isHidden = !waiting.acceptsPaste
            sendCodeButton.isHidden = !waiting.acceptsPaste
        case .key(let problem, let mayInsist, let isChecking):
            set(titleLabel, "Use \(agent) with your API key")
            set(messageLabel, AgentOwnKeyWords.about(kind))
            showsInk = isChecking
            if !problem.isEmpty {
                set(hintLabel, problem)
                hintLabel.isHidden = false
            }
            for view in [keyField, addKeyButton] as [NSControl] {
                view.isHidden = false
                view.isEnabled = !isChecking
            }
            saveKeyAnywayButton.isHidden = !mayInsist
        case .done(let account):
            set(titleLabel, "You're signed in")
            set(messageLabel, "\(agent) is ready. Start a new chat with it.")
            showsCheck = true
            if let account {
                set(accountLabel, account)
                accountLabel.isHidden = false
            }
            doneButton.isHidden = false
            cancelButton.isHidden = true
        case .failed(let why):
            set(titleLabel, "Sign in to \(agent)")
            set(messageLabel, why)
            tryAgainButton.isHidden = false
            cancelButton.title = "Close"
        }
        if stageName != "key" { keyField.stringValue = "" }
        needsLayout = true
        needsDisplay = true
        layoutSubtreeIfNeeded()
        onResize?()
        // The one button the stage is about takes Return; the paste box takes the focus while it shows.
        if !pasteField.isHidden { window?.makeFirstResponder(pasteField) }
        else if !keyField.isHidden { if keyField.isEnabled { window?.makeFirstResponder(keyField) } }
        else if !methodButtons.isEmpty {
            // Without a primary one no button gets the focus ring either: it would look picked.
            window?.makeFirstResponder(methodButtons.first { $0.keyEquivalent == "\r" })
        }
        else if !doneButton.isHidden { window?.makeFirstResponder(doneButton) }
        doneButton.keyEquivalent = doneButton.isHidden ? "" : "\r"
        tryAgainButton.keyEquivalent = tryAgainButton.isHidden ? "" : "\r"
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private func set(_ label: NSTextField, _ text: String) {
        label.stringValue = text
        if let label = label as? AgentsValueLabel { label.expose(value: text) }
        label.setAccessibilityLabel(text)
    }

    // MARK: Actions

    @objc private func methodPressed(_ sender: NSButton) { onChoice?(sender.tag) }
    @objc private func cancelPressed() { onCancel?() }
    @objc private func donePressed() { onDone?() }
    @objc private func tryAgainPressed() { onTryAgain?() }
    @objc private func openAgainPressed() { onOpenAgain?() }
    @objc private func addKeyPressed() { addKey(isSure: false) }
    @objc private func saveKeyAnywayPressed() { addKey(isSure: true) }
    private func addKey(isSure: Bool) {
        guard !keyField.isHidden, keyField.isEnabled else { return }
        onAddKey?(keyField.stringValue, isSure)
    }
    @objc private func sendPressed() {
        let text = pasteField.stringValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pasteField.stringValue = ""
        onSendCode?(text)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCancel?()
            return true
        }
        return false
    }

    // MARK: Layout

    func fittingHeight() -> CGFloat { layoutContent(width: Self.width, apply: false) }

    override func layout() {
        super.layout()
        _ = layoutContent(width: bounds.width, apply: true)
    }

    @discardableResult
    private func layoutContent(width: CGFloat, apply: Bool) -> CGFloat {
        let pad = Self.padding
        let inner = width - 2 * pad
        var y: CGFloat = pad
        func put(_ view: NSView, _ rect: NSRect) { if apply { view.frame = rect } }
        put(logo, NSRect(x: pad, y: y, width: 30, height: 30))
        let titleHeight = max(26, AgentsLayout.height(of: titleLabel, width: inner - 42))
        put(titleLabel, NSRect(x: pad + 42, y: y + (30 - min(titleHeight, 30)) / 2, width: inner - 42, height: titleHeight))
        y += max(30, titleHeight) + 14
        let messageHeight = AgentsLayout.height(of: messageLabel, width: inner)
        put(messageLabel, NSRect(x: pad, y: y, width: inner, height: messageHeight))
        y += messageHeight + 12
        if showsInk {
            if apply { inkRect = NSRect(x: pad, y: y, width: inner * 0.7, height: 34) }
            y += 44
        } else if apply { inkRect = .zero }
        if showsCheck {
            if apply { checkRect = NSRect(x: pad, y: y, width: 46, height: 46) }
            y += 58
        } else if apply { checkRect = .zero }
        if !codeLabel.isHidden {
            let box = NSRect(x: pad, y: y, width: inner, height: 54)
            if apply { codeBox = box }
            put(codeLabel, NSRect(x: pad + 8, y: y + 12, width: inner - 16, height: 32))
            y += 54 + 12
        } else if apply { codeBox = .zero }
        if !hintLabel.isHidden {
            let height = AgentsLayout.height(of: hintLabel, width: inner)
            put(hintLabel, NSRect(x: pad, y: y, width: inner, height: height))
            y += height + 12
        }
        if !accountLabel.isHidden {
            let height = max(20, AgentsLayout.height(of: accountLabel, width: inner))
            put(accountLabel, NSRect(x: pad, y: y, width: inner, height: height))
            y += height + 12
        }
        let buttonHeight: CGFloat = 30 + AereTheme.shadowOffset
        for button in methodButtons {
            put(button, NSRect(x: pad, y: y, width: inner, height: buttonHeight))
            y += buttonHeight + 8
        }
        if !methodButtons.isEmpty { y += 4 }
        if !openAgainButton.isHidden {
            let w = max(200, openAgainButton.intrinsicContentSize.width)
            put(openAgainButton, NSRect(x: pad, y: y, width: w, height: buttonHeight))
            y += buttonHeight + 12
        }
        if !pasteField.isHidden {
            let sendWidth = max(96, sendCodeButton.intrinsicContentSize.width)
            let box = NSRect(x: pad, y: y, width: inner - sendWidth - 10, height: buttonHeight - AereTheme.shadowOffset)
            if apply { pasteBox = box }
            put(pasteField, box.insetBy(dx: 10, dy: 6))
            put(sendCodeButton, NSRect(x: width - pad - sendWidth, y: y, width: sendWidth, height: buttonHeight))
            y += buttonHeight + 12
        } else if apply { pasteBox = .zero }
        if !keyField.isHidden {
            let box = NSRect(x: pad, y: y, width: inner, height: buttonHeight - AereTheme.shadowOffset)
            if apply { keyBox = box }
            put(keyField, box.insetBy(dx: 10, dy: 6))
            y += buttonHeight + 12
        } else if apply { keyBox = .zero }
        if !trustLabel.isHidden {
            let height = AgentsLayout.height(of: trustLabel, width: inner)
            put(trustLabel, NSRect(x: pad, y: y, width: inner, height: height))
            y += height + 14
        }
        y += 6
        // The stage's main button at the right, Cancel / Close to its left.
        var right = width - pad
        for button in [doneButton, tryAgainButton, addKeyButton, saveKeyAnywayButton] where !button.isHidden {
            let w = max(100, button.intrinsicContentSize.width)
            put(button, NSRect(x: right - w, y: y, width: w, height: buttonHeight))
            right -= w + 12
        }
        if !cancelButton.isHidden {
            let w = max(90, cancelButton.intrinsicContentSize.width)
            put(cancelButton, NSRect(x: right - w, y: y, width: w, height: buttonHeight))
        }
        y += buttonHeight + pad - 4
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if inkRect != .zero {
            // A line of ink being written: the agent is working on it.
            let r = inkRect
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(2.6)
            ctx.move(to: CGPoint(x: r.minX + 2, y: r.midY + 6))
            ctx.addCurve(to: CGPoint(x: r.minX + r.width * 0.33, y: r.midY - 2),
                         control1: CGPoint(x: r.minX + r.width * 0.12, y: r.minY), control2: CGPoint(x: r.minX + r.width * 0.2, y: r.maxY))
            ctx.addCurve(to: CGPoint(x: r.minX + r.width * 0.7, y: r.midY + 2),
                         control1: CGPoint(x: r.minX + r.width * 0.46, y: r.minY - 6), control2: CGPoint(x: r.minX + r.width * 0.55, y: r.maxY + 4))
            ctx.addCurve(to: CGPoint(x: r.maxX - 8, y: r.midY - 6),
                         control1: CGPoint(x: r.minX + r.width * 0.82, y: r.minY), control2: CGPoint(x: r.maxX - 20, y: r.midY + 6))
            ctx.strokePath()
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillEllipse(in: CGRect(x: r.maxX - 12, y: r.midY - 11, width: 9, height: 9))
        }
        if checkRect != .zero {
            let r = checkRect.insetBy(dx: 2, dy: 2)
            let green = NSColor(srgbRed: dark ? 0.42 : 0.18, green: dark ? 0.8 : 0.49, blue: dark ? 0.56 : 0.31, alpha: 1).cgColor
            ctx.setStrokeColor(green)
            ctx.setLineWidth(2.4)
            ctx.strokeEllipse(in: r)
            ctx.setLineWidth(3)
            ctx.move(to: CGPoint(x: r.minX + r.width * 0.28, y: r.midY + 1))
            ctx.addLine(to: CGPoint(x: r.minX + r.width * 0.44, y: r.minY + r.height * 0.68))
            ctx.addLine(to: CGPoint(x: r.minX + r.width * 0.74, y: r.minY + r.height * 0.32))
            ctx.strokePath()
        }
        for box in [pasteBox, codeBox, keyBox] where box != .zero {
            ScribbleCardPainter.drawCard(ctx, rect: box.insetBy(dx: 1, dy: 1), seed: box == codeBox ? 31 : 32, dark: dark, radius: 8,
                                         offset: 0, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.4)
        }
    }
}
