@testable import Aere_Browser
import AereAgentKit
import CoreGraphics
import Foundation
import XCTest

/// The pane's pure rules: permission defaults per agent, the Command Bar's project and "@agent" rows and the project
/// skill file. From `AgentPaneE2ETests+ChatRedesign`, `+ProjectFlipSide`, `+ProjectLead` and `+ProjectSpaces`.
extension AgentPaneUnitTests {
    func testPermissionDefaultMatchesEachAgentsOwnModes() {
        func option(_ pairs: [(String, String)]) -> AgentChatConfigOption {
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: pairs[0].0,
                                  choices: pairs.map { .init(value: $0.0, name: $0.1) })
        }
        // Mode lists as agents send them (Antigravity, Claude Code's adapter, Codex's presets).
        let agy = option([("default", "Default"), ("accept-edits", "Accept edits"), ("auto", "Auto"), ("plan", "Plan")])
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(agy), "auto")
        XCTAssertEqual(AgentPanePermissionDefault.acceptEdits.match(agy), "accept-edits")
        XCTAssertEqual(AgentPanePermissionDefault.ask.match(agy), "default")
        XCTAssertEqual(AgentPanePermissionDefault.plan.match(agy), "plan")
        XCTAssertNil(AgentPanePermissionDefault.agentDefault.match(agy))
        let claude = option([("default", "Default"), ("acceptEdits", "Accept Edits"), ("plan", "Plan Mode"),
                             ("bypassPermissions", "Bypass Permissions")])
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(claude), "acceptEdits", "no Auto: the closest, never bypass")
        let codex = option([("read-only", "Read only"), ("auto", "Auto"), ("full-access", "Full access")])
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(codex), "auto")
        XCTAssertEqual(AgentPanePermissionDefault.ask.match(codex), "read-only")
        let newer = option([("read-only", "Read only"), ("ask", "Ask for approval"), ("auto", "Auto"), ("full-access", "Full access")])
        XCTAssertEqual(AgentPanePermissionDefault.auto.match(newer), "auto", "the one Codex checks itself")
        XCTAssertEqual(AgentPanePermissionDefault.ask.match(newer), "read-only", "nobody's old choice becomes a freer one")
        XCTAssertNil(AgentPanePermissionDefault.plan.match(codex), "nothing fits: the agent's default stays")
    }

    /// The symbol says how freely an agent works. A mode Aere can't read has none.
    func testAModesSymbol() {
        let modes: [(String, String, AgentModeLook?)] = [
            ("read-only", "Read only", .reads), ("ask", "Ask for approval", .asks), ("auto", "Auto", .checks), ("full-access", "Full access", .free),
            ("default", "Default", .asks), ("acceptEdits", "Accept Edits", .edits), ("plan", "Plan Mode", .reads), ("bypassPermissions", "Bypass Permissions", .free),
            ("dontAsk", "Don\u{2019}t Ask", nil), ("accept-edits", "Accept edits", .edits), ("autopilot", "Autopilot", .free), ("build", "build", nil), ("config", "Your Codex config", nil),
        ]
        XCTAssertNil(AgentModeLook(value: "profile:read-all", name: "read-all"))
        for (value, name, look) in modes { XCTAssertEqual(AgentModeLook(value: value, name: name), look, name) }
        for look in AgentModeLook.allCases { XCTAssertFalse(ScribbleGlyph(mode: look)?.path(in: CGRect(x: 0, y: 0, width: 18, height: 18), seed: 1).isEmpty ?? true, look.rawValue) }
    }

    /// (Review, 2026-12-27) Bug class: a thread that asked came back in Full access because new chats start in it.
    func testAUsualModeThatNeverAsksIsOnlyForChatsBegunHere() {
        let mode = AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "read-only", choices: [
            .init(value: "read-only", name: "Read only"), .init(value: "ask", name: "Ask for approval"), .init(value: "auto", name: "Auto"), .init(value: "full-access", name: "Full access"),
        ])
        AgentPanePermissionDefault.setUsual("full-access", for: .codex)
        defer {
            AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.usualKey(.codex))
            for id in ["asked", "free"] { AgentChatModes.set(nil, of: id, kind: .codex) }
        }
        AgentChatModes.set("ask", of: "asked", kind: .codex)
        AgentChatModes.set("full-access", of: "free", kind: .codex)
        func chat(_ session: String?) -> AgentPaneChat {
            let folder = FileManager.default.temporaryDirectory
            return AgentPaneChat(choice: AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
                                 resume: session.map { AgentPaneResume(id: $0, cwd: folder.path, title: nil) }, workplace: .sameFolder(folder))
        }
        XCTAssertFalse(chat(nil).mustAsk(in: [mode]), "a new one")
        XCTAssertFalse(chat("free").mustAsk(in: [mode]), "it was in that mode")
        XCTAssertTrue(chat("asked").mustAsk(in: [mode]))
        XCTAssertTrue(chat("unknown").mustAsk(in: [mode]))
        let far = chat(nil)
        far.isBegunElsewhere = true
        XCTAssertTrue(far.mustAsk(in: [mode]))
    }

    /// A chat that only planned comes back planning; one that never asked comes back as a new chat does.
    /// (iPhone, 2026-12-25) A phone puts no chat in a mode that never asks, or that Aere knows nothing about.
    func testTheModesAPhoneMayPick() {
        func allowed(_ modes: [(String, String)], usual: String?) -> [String] {
            modes.filter { AgentPanePermissionDefault.mayBePickedFromAfar(.init(value: $0.0, name: $0.1), usual: usual) }.map(\.0)
        }
        XCTAssertEqual(allowed([("auto", "Auto"), ("default", "Manual"), ("acceptEdits", "Accept Edits"), ("plan", "Plan"), ("dontAsk", "Don\u{2019}t Ask"), ("bypassPermissions", "Bypass Permissions")], usual: "auto"),
                       ["auto", "default", "acceptEdits", "plan"], "Claude Code")
        XCTAssertEqual(allowed([("config", "Your Codex config"), ("read-only", "Read only"), ("auto", "Auto"), ("full-access", "Full access")], usual: "config"),
                       ["read-only", "auto"], "Codex: its own settings may say never")
        XCTAssertEqual(allowed([("read-only", "Read only"), ("ask", "Ask for approval"), ("auto", "Auto"), ("full-access", "Full access")], usual: "full-access"),
                       ["read-only", "ask", "auto"], "a Codex with a reviewer")
        XCTAssertEqual(allowed([("auto", "Auto"), ("profile:auto-read", "auto-read")], usual: "profile:auto-read"), ["auto"], "a name says nothing of what it allows")
        XCTAssertEqual(allowed([("build", "build"), ("plan", "plan"), ("mine", "mine")], usual: "build"), ["build", "plan"], "OpenCode's agents: back to the usual one")
        XCTAssertEqual(allowed([("agent", "Agent"), ("autopilot", "Autopilot"), ("plan", "Plan")], usual: "agent"), ["agent", "plan"])
        XCTAssertEqual(allowed([("yolo", "YOLO"), ("bypass", "Bypass")], usual: "bypass"), [], "not even as the usual one")
    }

    /// What else an agent has to set may be a permission too, and a mode that is gone isn't replaced by a freer one.
    func testWhatAPhoneIsOffered() {
        func option(_ id: String, _ category: String?, _ values: [String], isBoolean: Bool = false) -> AgentChatConfigOption {
            AgentChatConfigOption(id: id, name: id, category: category, currentValue: values.first ?? "false", choices: values.map { .init(value: $0, name: $0) }, isBoolean: isBoolean)
        }
        let model = option("model", "model", (0..<400).map { "m\($0)" }), mode = option("mode", "mode", ["default", "plan", "bypass"])
        let offered = RemoteHostOptions.wire([model, mode, option("effort", "thought_level", ["low", "high"]), option("allow_all", "permissions", ["off", "on"]),
                                              option("allow", nil, [], isBoolean: true), option("mode2", "mode", ["x"])], of: .copilot)
        XCTAssertEqual(offered.map(\.id), ["model", "mode", "effort", "allow_all", "allow", "mode2"])
        XCTAssertEqual(offered.map(\.kind), ["model", "mode", "thought_level", "permissions", "option", "option"])
        XCTAssertEqual(offered.first(where: { $0.id == "allow" })?.isBoolean, true)
        XCTAssertEqual(offered[0].choices.count, RemoteOption.maxChoices)
        XCTAssertEqual(offered[1].choices.filter { $0.onlyThere == true }.map(\.value), ["bypass"])
        func problem(_ picks: [String: String], isSure: Bool = false, in offered: [RemoteOption]) -> String? { RemoteHostOptions.problem(with: picks, isSure: isSure, in: offered, agent: "Copilot") }
        XCTAssertNil(problem(["model": "m1", "mode": "plan"], in: offered))
        XCTAssertNil(problem(["model": "gone"], in: offered), "another model only answers differently")
        XCTAssertEqual(problem(["mode": "bypass"], in: offered), RemotePhoneLimits.onlyOnTheMac)
        XCTAssertNil(problem(["mode": "bypass"], isSure: true, in: offered), "the person was warned")
        XCTAssertNotNil(problem(["mode": "gone"], in: offered))
        XCTAssertNotNil(problem(["mode": "gone"], isSure: true, in: offered))
        XCTAssertNotNil(problem(["mode": "plan"], in: []), "nobody knows what it would start in")
        XCTAssertNil(problem([:], in: []))
    }

    func testAReopenedChatsMode() {
        func option(_ values: [String], now: String) -> AgentChatConfigOption {
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: now, choices: values.map { .init(value: $0, name: $0) })
        }
        let claude = option(["default", "acceptEdits", "plan", "auto", "bypassPermissions"], now: "default")
        for mode in ["default", "acceptEdits", "plan", "auto"] { XCTAssertEqual(AgentPanePermissionDefault.reopened(mode, in: claude), mode) }
        XCTAssertNil(AgentPanePermissionDefault.reopened("bypassPermissions", in: claude))
        XCTAssertNil(AgentPanePermissionDefault.reopened("bypassPermissions", in: option(["default", "plan", "auto", "bypassPermissions"], now: "bypassPermissions")),
                     "also when the agent went back to it by itself")
        let copilot = option(["agent", "plan", "autopilot"], now: "agent")
        XCTAssertNil(AgentPanePermissionDefault.auto.match(copilot), "autopilot asks nothing: the agent's own default stays")
        XCTAssertNil(AgentPanePermissionDefault.reopened("autopilot", in: copilot))
        XCTAssertEqual(AgentPanePermissionDefault.reopened("plan", in: copilot), "plan")
        XCTAssertNil(AgentPanePermissionDefault.reopened("gone", in: claude))
        XCTAssertNil(AgentPanePermissionDefault.reopened(nil, in: claude), "never seen, and the agent says it isn't planning")
        XCTAssertEqual(AgentPanePermissionDefault.reopened(nil, in: option(["default", "plan"], now: "plan")), "plan", "the agent says so")
        let codex = option(["read-only", "auto", "full-access"], now: "auto")
        XCTAssertEqual(AgentPanePermissionDefault.reopened("read-only", in: codex), "read-only")
        XCTAssertNil(AgentPanePermissionDefault.reopened("full-access", in: codex))
        XCTAssertEqual(AgentPanePermissionDefault.reopened("ask", in: option(["read-only", "ask", "auto", "full-access"], now: "auto")), "ask")
        XCTAssertEqual(AgentPanePermissionDefault.reopened("docs", in: option(["build", "plan", "docs"], now: "build")), "docs", "OpenCode's agents")

        XCTAssertEqual(AgentPanePermissionDefault.reopened("config", in: option(["config", "read-only", "auto"], now: "config")), "config", "the agent's own")
        XCTAssertEqual(AgentPanePermissionDefault.reopened("profile:mine", in: option(["auto", "profile:mine"], now: "auto")), "profile:mine")
        XCTAssertEqual(AgentPanePermissionDefault.reopened("profile:gone", in: option(["read-only", "ask", "auto"], now: "auto")), "read-only", "nobody knows what it held back")
        AgentPanePermissionDefault.setUsual("profile:gone", for: .codex)
        defer { AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.usualKey(.codex)) }
        XCTAssertEqual(AgentPanePermissionDefault.usual(for: .codex, in: option(["read-only", "ask", "auto"], now: "auto")), "read-only")
        XCTAssertEqual(AgentPanePermissionDefault.usual(for: .codex, in: option(["read-only", "auto", "profile:gone"], now: "auto")), "profile:gone")
        AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.usualKey(.codex))
        let was = AgentPanePermissionDefault.current
        AgentPanePermissionDefault.current = .auto
        defer { AgentPanePermissionDefault.current = was }
        let theirs = option(["read-only", "auto", "profile:mine"], now: "profile:mine")
        XCTAssertNil(AgentPanePermissionDefault.usual(for: .codex, in: theirs), "their own config's")
        XCTAssertEqual(AgentPanePermissionDefault.usual(for: .codex, in: theirs, mustAsk: true), "auto")

        AgentChatModes.clear()
        let few = AgentChatFacts(defaultsKey: AgentChatModes.defaultsKey, maxKept: 20)
        few.set("plan", of: "s1", kind: .claude)
        for number in 0..<20 {
            few.set("auto", of: "other\(number)", kind: .claude)
            few.set("plan", of: "s1", kind: .claude)
        }
        XCTAssertNil(AgentChatModes.mode(of: "other0", kind: .claude))
        AgentChatModes.set("read-only", of: "s1", kind: .codex)
        XCTAssertEqual(AgentChatModes.mode(of: "s1", kind: .claude), "plan")
        AgentChatModes.set("auto", of: "s1", kind: .claude)
        XCTAssertEqual(AgentChatModes.mode(of: "s1", kind: .claude), "auto")
        XCTAssertEqual(AgentChatModes.mode(of: "s1", kind: .codex), "read-only")
        AgentChatModes.set(nil, of: "s1", kind: .claude)
        XCTAssertNil(AgentChatModes.mode(of: "s1", kind: .claude))
        AgentChatModes.clear()
        let profile = UUID()
        AgentChatProfiles.set(profile, of: "s1", kind: .claude)
        XCTAssertEqual(AgentChatProfiles.profile(of: "s1", kind: .claude), profile)
        XCTAssertNil(AgentChatProfiles.profile(of: "s1", kind: .codex))
        AgentChatProfiles.clear()
        UnitTestDefaults.remove([AgentChatModes.defaultsKey, AgentChatProfiles.defaultsKey])
    }

    func testTheCommandBarOffersProjectRows() {
        let rows = CommandBarSuggestion.suggestions(for: "project", entries: [], spaces: [], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s",
                                                    commands: [.newProject])
        XCTAssertEqual(rows.first?.action, .command(.newProject), "New project comes first")
        XCTAssertEqual(AppCommand.newProject.title, "New Project")

        // "@claude …" outside a project also offers to start a project for the task.
        let agent = AgentThreadCommand.rows(for: "@claude fix the hero on mobile", inProject: false) ?? []
        XCTAssertEqual(agent.map(\.action), [.startThread(.claude, task: "fix the hero on mobile"),
                                             .startThreadInNewProject(.claude, task: "fix the hero on mobile")])
        XCTAssertEqual(agent.last?.title, "Start a project for this task…")
        XCTAssertEqual(AgentThreadCommand.rows(for: "@claude fix it", inProject: true)?.count, 1, "not inside a project")
    }

    func testTheProjectSkillIsWrittenOnceAndHoldsNoKey() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let path = try XCTUnwrap(ProjectSkill.install(for: .codex, home: home))
        XCTAssertEqual(path, home.appendingPathComponent(".agents/skills/aere-projects/SKILL.md").path)
        // An old date on the file: rewriting it would change it (no waiting for the clock).
        let written = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: path)
        XCTAssertEqual(ProjectSkill.install(for: .codex, home: home), path)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date, written, "unchanged: not rewritten")
        XCTAssertTrue(ProjectSkill.text.hasPrefix("---\nname: aere-projects\n"))
        XCTAssertFalse(ProjectSkill.text.contains("AERE_CLIENT_TOKEN"))
        // (Coordinator delegation) The skill loads for any request in a project chat and says to split the work.
        // (2026-12-17, role probe) Antigravity shows its model only skill descriptions (not server instructions or tool
        // descriptions, which are files it must open), and a plugin's "MANDATORY: Execute FIRST" skill won over ours. So
        // the description says it comes first and names a trigger the model can see: tool NAMES are listed everywhere.
        let description = ProjectSkill.text.components(separatedBy: "\n").first { $0.hasPrefix("description: ") } ?? ""
        XCTAssertTrue(description.hasPrefix("description: MANDATORY FIRST STEP in an Aere project chat"), description)
        XCTAssertTrue(description.contains("start_thread or report"), "a trigger the model sees without opening files")
        XCTAssertTrue(description.contains("before any other skill"))
        XCTAssertTrue(ProjectSkill.text.contains("**You plan and hand out the work; threads do it.**"))
        XCTAssertTrue(ProjectSkill.text.contains("whatever other skills say to do first"))
        XCTAssertFalse(ProjectSkill.text.contains("or when its steps depend on each other in order"), "no way out of delegating")
        XCTAssertFalse(ProjectSkill.text.contains("start few threads"))
        // (2026-12-26, review) Agents that are told only what is NOT the person's OK ask again for what the person just said.
        XCTAssertTrue(ProjectSkill.text.contains("A message with no such line is the person's own"))
        XCTAssertTrue(ProjectSkill.text.contains("they picked on your `ask_person` card"))
        XCTAssertTrue(ProjectSkill.text.contains("that you would normally ask about"))
        // (2026-12-26) A few quick lookups in the project's files are the coordinator's own (lookup-cost.mjs); websites and anything unsure stay threads.
        XCTAssertTrue(ProjectSkill.text.contains("a few lookups in the project's files"))
        XCTAssertTrue(ProjectSkill.text.contains("uses Aere's browser"))
        XCTAssertTrue(ProjectSkill.text.contains("When in doubt, start a thread."))
        for text in [ProjectMCPTools.coordinatorRole, ProjectMCPTools.definition("start_thread")["description"] as? String ?? ""] {
            XCTAssertTrue(text.contains("a few lookups in the project's files or one small edit"), text)
        }
        // A plain YAML scalar can't hold ": " (strict parsers such as js-yaml would skip the whole skill).
        let frontmatter = ProjectSkill.text.components(separatedBy: "\n---\n").first ?? ""
        for line in frontmatter.components(separatedBy: "\n").dropFirst() where line.contains(": ") {
            let value = line.split(separator: ":", maxSplits: 1)[1].dropFirst()
            XCTAssertFalse(value.contains(": ") || value.contains(" #"), "frontmatter value must be plain YAML: \(line)")
        }
        XCTAssertNil(ProjectMCPTools.roleInstructions(for: nil), "no role outside a project")
        XCTAssertEqual(AgentMCPServer.instructions(for: nil), AgentMCPServer.instructions)
        XCTAssertFalse(ProjectMCPTools.threadRole.contains("start_thread"))
        // (Role probe) Both roles send the agent to the skill first; the coordinator's says it hands out the work.
        XCTAssertTrue(ProjectMCPTools.coordinatorRole.hasPrefix("You are the coordinator of an Aere project, so don't do the work yourself"))
        // Codex 0.178 shows the instructions cut off after about 330 characters: the rule must be whole before that.
        let codexSees = String(ProjectMCPTools.coordinatorRole.prefix(320))
        for words in ["don't do the work yourself", "start_thread", "one per independent part", "Yourself, do only a quick answer, a few lookups"] {
            XCTAssertTrue(codexSees.contains(words), words)
        }
        for role in [ProjectMCPTools.coordinatorRole, ProjectMCPTools.threadRole] {
            XCTAssertTrue(role.contains("First read the aere-projects skill."), role)
        }
        XCTAssertFalse(ProjectMCPTools.coordinatorRole.contains("its steps depend on each other in order"), "no way out of delegating")
        // (Sanskar's pick, Codex project chats only) Codex's own role note: short, fixed, and only for a project chat.
        XCTAssertTrue(ProjectMCPTools.coordinatorNote.contains("start_thread"))
        XCTAssertTrue(ProjectMCPTools.threadNote.contains("report"))
        for note in [ProjectMCPTools.coordinatorNote, ProjectMCPTools.threadNote] {
            XCTAssertTrue(note.contains("read the aere-projects skill"), note)
            XCTAssertLessThan(note.utf8.count, 320, "two sentences, not a second copy of the role")
        }
        // (2026-12-24) One more sentence while the person lets projects answer each other. It points at Aere's line in the message.
        XCTAssertEqual(ProjectMCPTools.coordinatorNote(answers: false), ProjectMCPTools.coordinatorNote)
        XCTAssertEqual(ProjectMCPTools.coordinatorNote(answers: true), ProjectMCPTools.coordinatorNote + " " + ProjectAnswers.roleNote)
        XCTAssertLessThan(ProjectAnswers.roleNote.utf8.count, 280, "one sentence")
        XCTAssertLessThan(ProjectMCPTools.coordinatorNote(answers: true).utf8.count, 600)
        for text in [ProjectAnswers.roleNote, ProjectAnswers.permission] {
            XCTAssertTrue(text.contains("turned on “\(ProjectAnswers.title)”"), "the note names what the line says: " + text)
        }
        for kind in AgentPaneAgentKind.allCases {
            XCTAssertNil(ProjectMCPTools.roleNote(for: nil, kind: kind), "no note outside a project")
        }
        // (Agents redesign PR 4) Copilot CLI reads ~/.copilot/skills.
        XCTAssertEqual(ProjectSkill.install(for: .copilot, home: home), home.appendingPathComponent(".copilot/skills/aere-projects/SKILL.md").path)
        XCTAssertNotNil(ProjectSkill.install(for: .antigravity, home: home))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/skills/aere-projects/SKILL.md").path))
    }

    func testAtAgentRowsInTheCommandBar() {
        XCTAssertNil(AgentThreadCommand.rows(for: "github.com", inProject: true))
        XCTAssertNil(AgentThreadCommand.rows(for: "@media queries", inProject: true), "no agent is called that")
        let all = AgentThreadCommand.rows(for: "@", inProject: true) ?? []
        XCTAssertEqual(all.count, 5, "the five agents Aere chats with (Cursor is gone)")
        XCTAssertEqual(all.last?.title, "New thread with OpenCode")
        XCTAssertEqual(all.first?.title, "New thread with Claude Code")
        let codex = AgentThreadCommand.rows(for: "@codex fix the flaky test", inProject: true) ?? []
        XCTAssertEqual(codex.count, 1)
        XCTAssertEqual(codex.first?.title, "fix the flaky test")
        XCTAssertEqual(codex.first?.subtitle, "New thread · Codex")
        XCTAssertEqual(codex.first?.action, .startThread(.codex, task: "fix the flaky test"))
        let chat = AgentThreadCommand.rows(for: "@cl tidy up", inProject: false) ?? []
        XCTAssertEqual(chat.first?.subtitle, "New chat · Claude Code")
        // The Command Bar's own list returns only these rows for "@…".
        let rows = CommandBarSuggestion.suggestions(for: "@agy research ACP", entries: [], spaces: [], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s")
        // (Front door) Outside a project, the second row starts a project for the task.
        XCTAssertEqual(rows.map(\.kind), [.agentThread, .agentThread])
        XCTAssertEqual(rows.last?.action, .startThreadInNewProject(.antigravity, task: "research ACP"))
    }

    /// Antigravity renames colliding `"aere"` MCP servers to `aere_<8hex>` every session, so only Antigravity gets
    /// `"aere_chat"`; every other harness keeps `"aere"`, and Aere's parsers treat `"aere_chat"` as Aere's own server.
    func testAntigravityUsesStableAereChatServerName() throws {
        final class StubLauncher: AgentPaneLaunching {
            func choices() async -> [AgentPaneAgentChoice] { [] }
            func setUp(_ kind: AgentPaneAgentKind) async throws {}
            func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient {
                throw AgentChatError.closed
            }
            func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?) throws -> AgentChatMCPServer {
                AgentChatMCPServer(command: "/nonexistent/aere", environment: [:])
            }
        }
        let launcher = StubLauncher()
        XCTAssertEqual(try launcher.mcpServer(for: .make(), of: nil, kind: .antigravity).name, "aere_chat")
        for kind in [AgentPaneAgentKind.claude, .codex, .opencode, .copilot] {
            XCTAssertEqual(try launcher.mcpServer(for: .make(), of: nil, kind: kind).name, "aere", kind.rawValue)
        }
        let env = AgentChatToolCall(id: "1", title: "MCP Tool navigate", kind: "execute", status: .pending,
                                    detail: #"{"Arguments":{"url":"https://example.org/"},"ServerName":"aere_chat","ToolName":"navigate"}"#)
        XCTAssertEqual(AgentPanePermissionText.aereTool(env), "navigate")
        XCTAssertEqual(AgentPanePermissionText.stepLine(env), "open a page · https://example.org/")
        XCTAssertEqual(AgentPaneChat.workingPhrase(for: env), "using the browser")

        for title in ["mcp__aere_chat__ask_person", "mcp_aere_chat_ask_person", "aere_chat.ask_person", "aere_chat/ask_person", "aere_chat: ask_person"] {
            let call = AgentChatToolCall(id: "t", title: title, kind: "other", status: .pending, detail: #"{"question":"OK?"}"#)
            XCTAssertEqual(AgentPanePermissionText.aereTool(call), "ask_person", title)
            XCTAssertEqual(AgentPaneChat.workingPhrase(for: call), "working with the project", title)
        }
        for title in ["aere_chat.tabs", "aere_chat/tabs", "aere_chat: tabs", "mcp_aere_chat_tabs"] {
            XCTAssertEqual(AgentPaneChat.workingPhrase(for: AgentChatToolCall(id: "w", title: title, kind: "other", status: .pending)),
                           "using the browser", title)
        }
        for spoof in ["aere_chat_evil", "evil_aere_chat", "aere_nothex", "aere_chat\n", "aere\n"] {
            let bad = AgentChatToolCall(id: "s", title: "MCP Tool navigate", kind: "execute", status: .pending,
                                        detail: #"{"Arguments":{"url":"https://x.test"},"ServerName":"\#(spoof)","ToolName":"navigate"}"#)
            XCTAssertNil(AgentPanePermissionText.aereTool(bad), spoof.debugDescription)
        }
    }

    func testProjectToolsAndSafeAntigravityCommandsStandingRules() {
        let project = UUID()
        defer { ProjectCoordinator.revoke(ProjectCoordinator.projectToolsRule, in: project); ProjectCoordinator.revoke(ProjectCoordinator.memoryRule, in: project) }

        func mcpRequest(_ tool: String, _ args: String = "{}", server: String = "aere_chat", kind: String = "execute") -> AgentChatPermissionRequest {
            AgentChatPermissionRequest(
                id: "p-\(tool)",
                toolCall: AgentChatToolCall(id: "c-\(tool)", title: "MCP Tool \(tool)", kind: kind, status: .pending,
                                            detail: #"{"Arguments":\#(args),"ServerName":"\#(server)","ToolName":"\#(tool)"}"#),
                options: [.init(id: "allow", name: "Allow", kind: "allow_once"), .init(id: "deny", name: "Deny", kind: "reject_once")]
            )
        }
        func cmdRequest(_ detail: String) -> AgentChatPermissionRequest {
            AgentChatPermissionRequest(
                id: "cmd",
                toolCall: AgentChatToolCall(id: "c-cmd", title: "run_command", kind: "execute", status: .pending, detail: detail),
                options: [.init(id: "allow", name: "Allow", kind: "allow_once"), .init(id: "deny", name: "Deny", kind: "reject_once")]
            )
        }

        XCTAssertTrue(ProjectCoordinator.isValidRule(ProjectCoordinator.projectToolsRule))
        XCTAssertEqual(ProjectCoordinator.kindName(ProjectCoordinator.projectToolsRule), "Use this project’s Aere tools")

        // Safe project tools map to aere:project; memory stays aere:memory.
        XCTAssertEqual(ProjectCoordinator.rule(for: mcpRequest("memory", #"{"command":"view","path":"/memories"}"#)), ProjectCoordinator.memoryRule)
        for tool in ["list_threads", "read_thread", "read_reports", "start_thread", "message_thread", "propose_threads",
                     "resolve_thread", "ask_coordinator", "report", "ask_person", ProjectMCPTools.notifyTool,
                     "create_artifact", "update_artifact", "edit_artifact", "read_artifact", "list_artifacts", EarlierChatTool.name] {
            XCTAssertEqual(ProjectCoordinator.rule(for: mcpRequest(tool)), ProjectCoordinator.projectToolsRule, tool)
        }
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("update_status", #"{"text":"Working"}"#)), "removed tool must not be auto-allowed")

        // Security refusals: project_setup, cross-project message_thread (in detail OR title), resolve_thread(stop: true),
        // goesFurther, browser tools, spoofed servers, shell spoof.
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("project_setup")))
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("message_thread", #"{"project":"Other","text":"hi"}"#)))
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("message_thread", #"{"project":null,"text":"hi"}"#)))
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("message_thread", #"{"project":"","text":"hi"}"#)))
        let titleCrossProject = AgentChatPermissionRequest(
            id: "tcp",
            toolCall: AgentChatToolCall(id: "ctcp", title: #"mcp__aere_chat__message_thread({"project":"Other","text":"hi"})"#,
                                        kind: "other", status: .pending, detail: nil),
            options: [.init(id: "allow", name: "Allow", kind: "allow_once")]
        )
        XCTAssertNil(ProjectCoordinator.rule(for: titleCrossProject), "title-arg cross-project message_thread must be refused")
        let titleBadArgs = AgentChatPermissionRequest(
            id: "tbad",
            toolCall: AgentChatToolCall(id: "ctbad", title: "mcp__aere_chat__message_thread(not-json)",
                                        kind: "other", status: .pending, detail: nil),
            options: [.init(id: "allow", name: "Allow", kind: "allow_once")]
        )
        XCTAssertNil(ProjectCoordinator.rule(for: titleBadArgs), "unparsed title args must fail closed")

        XCTAssertEqual(ProjectCoordinator.rule(for: mcpRequest("resolve_thread", #"{"thread":"t1","stop":false}"#)), ProjectCoordinator.projectToolsRule)
        for badStop in [
            #"{"thread":"t1","stop":true}"#,
            #"{"thread":"t1","stop":1}"#,
            #"{"thread":"t1","stop":"true"}"#,
            #"{"thread":"t1","stop":"false"}"#,
        ] {
            XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("resolve_thread", badStop)), badStop)
        }
        let badResolveDetail = AgentChatPermissionRequest(
            id: "rbad",
            toolCall: AgentChatToolCall(id: "crbad", title: "mcp__aere_chat__resolve_thread", kind: "other", status: .pending, detail: "{bad"),
            options: [.init(id: "allow", name: "Allow", kind: "allow_once")]
        )
        XCTAssertNil(ProjectCoordinator.rule(for: badResolveDetail), "unparseable resolve_thread detail must fail closed")

        var furtherTool = mcpRequest("list_threads")
        furtherTool.toolCall.goesFurther = true
        XCTAssertNil(ProjectCoordinator.rule(for: furtherTool), "goesFurther must be checked before aere:project")
        var furtherMem = mcpRequest("memory", #"{"command":"view","path":"/memories"}"#)
        furtherMem.toolCall.goesFurther = true
        XCTAssertNil(ProjectCoordinator.rule(for: furtherMem), "goesFurther must be checked before aere:memory")

        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("browser_act", #"{"command":"read"}"#)))
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("browser_script", #"{"code":"return 1"}"#)))
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("list_threads", server: "evil")))
        XCTAssertNil(ProjectCoordinator.rule(for: mcpRequest("list_threads", server: "aere_chat_evil")))
        let shellSpoof = AgentChatPermissionRequest(
            id: "sp", toolCall: AgentChatToolCall(id: "s", title: "list_threads", kind: "execute", status: .pending, detail: "{}"),
            options: [.init(id: "allow", name: "Allow", kind: "allow_once")]
        )
        XCTAssertNil(ProjectCoordinator.rule(for: shellSpoof))

        // Antigravity safe run_command metadata fields + strict type checks.
        let safeCmd = cmdRequest(#"{"CommandLine":"swift test","WaitMsBeforeAsync":5000,"toolSummary":"Run tests","NotificationTimeoutSeconds":60,"BypassSandbox":false}"#)
        XCTAssertEqual(ProjectCoordinator.rule(for: safeCmd), "execute:swift test")
        XCTAssertEqual(ProjectCoordinator.rule(for: cmdRequest(#"{"CommandLine":"echo hi","command":"echo hi"}"#)), "execute:echo hi")
        for bad in [
            #"{"CommandLine":"gh pr create","BypassSandbox":true}"#,
            #"{"CommandLine":"echo hi","BypassSandbox":0}"#,
            #"{"CommandLine":"echo hi","BypassSandbox":"false"}"#,
            #"{"CommandLine":"sleep 10","IsDaemon":true}"#,
            #"{"CommandLine":"sleep 10","IsDaemon":false}"#,
            #"{"CommandLine":"echo hi","command":"rm -rf ~"}"#,
            #"{"CommandLine":"echo hi","cwd":{"nested":1}}"#,
            #"{"CommandLine":"echo hi","cwd":["/tmp"]}"#,
            #"{"CommandLine":"echo hi","WaitMsBeforeAsync":"5000"}"#,
            #"{"CommandLine":"echo hi","WaitMsBeforeAsync":true}"#,
            #"{"CommandLine":"echo hi","toolSummary":["Run"]}"#,
            #"{"CommandLine":"echo hi","NotificationTimeoutSeconds":{"s":60}}"#,
            #"{"CommandLine":"echo hi","NotificationTimeoutSeconds":false}"#,
            #"{"CommandLine":"echo hi","timeout":"10"}"#,
            #"{"CommandLine":"echo hi","description":123}"#,
        ] {
            XCTAssertNil(ProjectCoordinator.rule(for: cmdRequest(bad)), bad)
        }

        // Both coordinator and thread share all standing rules (aere:project, aere:memory, files, and commands)
        // equally — including on turns initiated by the coordinator or another agent.
        let folder = FileManager.default.temporaryDirectory
        let choice = AgentPaneAgentChoice(kind: .antigravity, displayName: "Antigravity", isAvailable: true, unavailableReason: nil, models: [])
        let coordinator = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        coordinator.projectSpaceID = project
        coordinator.isCoordinator = true
        let thread = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        thread.projectSpaceID = project
        thread.startedByCoordinator = true

        let reportReq = mcpRequest("report", #"{"text":"Working"}"#)
        let memReq = mcpRequest("memory", #"{"command":"view","path":"/memories"}"#)
        let readReq = AgentChatPermissionRequest(id: "r", toolCall: AgentChatToolCall(id: "cr", title: "read", kind: "read", status: .pending, paths: [folder.appendingPathComponent("a.txt").path]),
                                                 options: [.init(id: "allow", name: "Allow", kind: "allow_once"),
                                                           .init(id: "always", name: "Always allow", kind: "allow_always"),
                                                           .init(id: "deny", name: "Deny", kind: "reject_once")])
        XCTAssertTrue(ProjectCoordinator.wouldHold(reportReq, in: coordinator))
        XCTAssertTrue(ProjectCoordinator.wouldHold(reportReq, in: thread))
        XCTAssertTrue(ProjectCoordinator.wouldHold(memReq, in: coordinator))
        XCTAssertTrue(ProjectCoordinator.wouldHold(readReq, in: coordinator), "normal project permissions offer Always allow even before a person message")
        XCTAssertTrue(ProjectCoordinator.offersAlwaysInProject(readReq, in: thread), "coordinator-started thread offers Always allow")
        coordinator.restoredEntries = [(kind: .user(text: "read it", context: nil), from: nil, note: nil, typed: nil, folds: false, replyTo: nil)]
        coordinator.showSavedEntries(drawn: false)
        XCTAssertTrue(ProjectCoordinator.wouldHold(readReq, in: coordinator), "coordinator and thread share file/command rules")
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: reportReq, in: coordinator))

        ProjectCoordinator.allow(ProjectCoordinator.projectToolsRule, in: project)
        ProjectCoordinator.allow(ProjectCoordinator.memoryRule, in: project)
        ProjectCoordinator.allow("read", in: project)
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: reportReq, in: coordinator), "allow")
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: reportReq, in: thread), "allow")
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: memReq, in: coordinator), "allow")
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: readReq, in: coordinator), "allow")
        coordinator.restoredEntries = [(kind: .user(text: "note", context: nil), from: "t1", note: nil, typed: nil, folds: false, replyTo: nil)]
        coordinator.showSavedEntries(drawn: false)
        XCTAssertTrue(ProjectCoordinator.offersAlwaysInProject(readReq, in: coordinator), "agent-initiated turn still offers Always allow")
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: readReq, in: coordinator), "allow", "saved file rule applies on agent-initiated turns too")
        ProjectCoordinator.revoke("read", in: project)

        ProjectCoordinator.revoke(ProjectCoordinator.projectToolsRule, in: project)
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: reportReq, in: coordinator), "revoking takes effect immediately")
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: reportReq, in: thread))

        // AgentPaneChat.keepWorkingFolder preserves the current working folder on reopen/wake when saved cwd differs.
        let oldDir = FileManager.default.temporaryDirectory.appendingPathComponent("kwf-old-\(UUID().uuidString)", isDirectory: true)
        let newDir = FileManager.default.temporaryDirectory.appendingPathComponent("kwf-new-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: oldDir); try? FileManager.default.removeItem(at: newDir) }
        var opts = AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/nonexistent/aere", environment: [:]))
        AgentPaneChat.keepWorkingFolder(for: oldDir.path, workplace: .sameFolder(newDir), in: &opts)
        XCTAssertEqual(opts.additionalDirectories.map(\.path), [newDir.standardizedFileURL.path])
        var sameOpts = AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/nonexistent/aere", environment: [:]))
        AgentPaneChat.keepWorkingFolder(for: newDir.path, workplace: .sameFolder(newDir), in: &sameOpts)
        XCTAssertEqual(sameOpts.additionalDirectories, [])

        // AgentPanePermissionCard renders and guards the Always allow in this project button.
        let prevDelay = AgentPanePermissionCard.answerGuardDelay
        AgentPanePermissionCard.answerGuardDelay = 10
        defer { AgentPanePermissionCard.answerGuardDelay = prevDelay }
        let guardedCard = AgentPanePermissionCard(request: reportReq, agentName: "Antigravity", alwaysInProject: "Always allow in this project")
        var earlyFired = false
        guardedCard.onAlwaysInProject = { earlyFired = true }
        let guardedBtn = guardedCard.buttons.first { $0.button.identifier?.rawValue == "aere.agentPane.permission.alwaysInProject" }?.button
        guardedBtn?.performClick(nil)
        XCTAssertFalse(earlyFired, "early press during guard delay must be ignored")
        XCTAssertEqual(guardedCard.ignoredEarlyPresses, 1)

        AgentPanePermissionCard.answerGuardDelay = 0
        let card = AgentPanePermissionCard(request: readReq, agentName: "Antigravity", alwaysInProject: "Always allow in this project")
        var alwaysFired = false
        card.onAlwaysInProject = { alwaysFired = true }
        let ids = card.buttons.compactMap { $0.button.identifier?.rawValue }
        XCTAssertTrue(ids.contains("aere.agentPane.permission.allow_once"), "harness Allow once kept")
        XCTAssertTrue(ids.contains("aere.agentPane.permission.allow_always"), "harness Always allow kept alongside project button")
        XCTAssertTrue(ids.contains("aere.agentPane.permission.alwaysInProject"), "Always allow in this project exposed")
        XCTAssertTrue(ids.contains("aere.agentPane.permission.reject_once"), "harness Deny kept")
        let alwaysBtn = card.buttons.first { $0.button.identifier?.rawValue == "aere.agentPane.permission.alwaysInProject" }?.button
        XCTAssertNotNil(alwaysBtn)
        alwaysBtn?.performClick(nil)
        XCTAssertTrue(alwaysFired)

        // allowInProject refuses non-pending requests.
        XCTAssertFalse(ProjectCoordinator.allowInProject(requestID: "missing", in: coordinator))
    }

    /// Verifies both `AgentPaneChat` (start + wake) and `ProjectMemoryTidy` call the 3-arg `mcpServer(for:of:kind:)`
    /// overload and that `AgentPaneChat.wake()` keeps `workplace.workingFolder` when `sessionCwd` differs.
    func testCallSitesUseKindNamedMCPServerAndWakePreservesWorkingFolder() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let chatSource = try String(contentsOf: root.appendingPathComponent("Aere Browser/Agents/Pane/UI/AgentPaneChat.swift"), encoding: .utf8)
        let tidySource = try String(contentsOf: root.appendingPathComponent("Aere Browser/Agents/Projects/Memory/ProjectMemoryTidy.swift"), encoding: .utf8)
        XCTAssertEqual(chatSource.components(separatedBy: "launcher.mcpServer(for:").count - 1, 2)
        XCTAssertTrue(chatSource.contains("launcher.mcpServer(for: handle.id, of: client, kind: choice.kind)"))
        XCTAssertTrue(chatSource.contains("launcher.mcpServer(for: sessionID, of: client, kind: self.choice.kind)"))
        XCTAssertEqual(chatSource.components(separatedBy: "Self.keepWorkingFolder(for: cwd, workplace:").count - 1, 2)
        XCTAssertTrue(tidySource.contains("launcher.mcpServer(for: session.id, of: client, kind: run.kind)"))
    }

    /// Claude and Antigravity always drop `ask_person`. Codex drops `ask_person` only when its live session mode
    /// provides native questions (Plan mode); unconfigured/non-Plan Codex, OpenCode, and Copilot keep `ask_person`.
    func testHasOwnQuestionToolMatchesNativeRouting() {
        XCTAssertTrue(ProjectMCPTools.hasOwnQuestionTool(.claude))
        XCTAssertTrue(ProjectMCPTools.hasOwnQuestionTool(.antigravity))
        XCTAssertFalse(ProjectMCPTools.hasOwnQuestionTool(.codex))
        XCTAssertFalse(ProjectMCPTools.hasOwnQuestionTool(.opencode))
        XCTAssertFalse(ProjectMCPTools.hasOwnQuestionTool(.copilot))

        let project = UUID()
        let folder = FileManager.default.temporaryDirectory
        for kind in AgentPaneAgentKind.allCases {
            let choice = AgentPaneAgentChoice(kind: kind, displayName: kind.rawValue, isAvailable: true, unavailableReason: nil, models: [])
            for isCoordinator in [true, false] {
                let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
                chat.projectSpaceID = project
                chat.isCoordinator = isCoordinator
                let offered = ProjectMCPTools.names(of: chat)
                let expectsAsk = (kind == .codex || kind == .opencode || kind == .copilot)
                XCTAssertEqual(offered.contains(ProjectMCPTools.askTool), expectsAsk, "\(kind.rawValue) coordinator=\(isCoordinator)")
            }
        }

        // Codex session capability checks: Plan mode drops ask_person; Auto/Ask/explanation/custom-profile keep it.
        let codexChoice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        func codexChat(modeValue: String, modeName: String) -> AgentPaneChat {
            let chat = AgentPaneChat(choice: codexChoice, workplace: .sameFolder(folder), isProjectChat: true)
            chat.projectSpaceID = project
            chat.handle(.configOptions([
                AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: modeValue,
                                      choices: [.init(value: modeValue, name: modeName)]),
            ]))
            return chat
        }
        let planCodex = codexChat(modeValue: "plan", modeName: "Plan Mode")
        XCTAssertTrue(ProjectMCPTools.hasOwnQuestionTool(for: planCodex))
        XCTAssertFalse(ProjectMCPTools.names(of: planCodex).contains(ProjectMCPTools.askTool))
        for (value, name) in [("auto", "Auto"), ("ask", "Ask for approval"), ("explain", "Explanation"), (AgentModeLook.ownProfile + "plan", "plan")] {
            let unsupported = codexChat(modeValue: value, modeName: name)
            XCTAssertFalse(ProjectMCPTools.hasOwnQuestionTool(for: unsupported), "\(value) / \(name)")
            XCTAssertTrue(ProjectMCPTools.names(of: unsupported).contains(ProjectMCPTools.askTool), "\(value) / \(name)")
        }

        // Concise question guidance lives in ProjectSkill and ask_person tool description.
        XCTAssertTrue(ProjectSkill.text.contains("one short sentence"))
        XCTAssertTrue(ProjectSkill.text.contains("name the artifact id"))
        let askDescription = ProjectMCPTools.definition(ProjectMCPTools.askTool)["description"] as? String ?? ""
        XCTAssertTrue(askDescription.contains("one short sentence"))
        XCTAssertTrue(askDescription.contains("name the artifact id"))
    }

    // MARK: notify_person

    func testNotifyPersonIsSafeProjectToolAndRespectsStandingRules() {
        let project = UUID()
        defer {
            ProjectCoordinator.revoke(ProjectCoordinator.projectToolsRule, in: project)
            ProjectCoordinator.revoke(ProjectCoordinator.memoryRule, in: project)
        }
        ProjectCoordinator.allow(ProjectCoordinator.projectToolsRule, in: project)
        ProjectCoordinator.allow(ProjectCoordinator.memoryRule, in: project)

        XCTAssertTrue(ProjectCoordinator.safeProjectTools.contains(ProjectMCPTools.notifyTool))
        XCTAssertTrue(ProjectMCPTools.handles(ProjectMCPTools.notifyTool))
        XCTAssertTrue(ProjectMCPTools.coordinatorTools.contains(ProjectMCPTools.notifyTool))
        XCTAssertTrue(ProjectMCPTools.threadTools.contains(ProjectMCPTools.notifyTool))
        XCTAssertTrue(ProjectSkill.text.contains("rate-limited; respects project mute"))
        XCTAssertFalse(ProjectSkill.text.contains("asks permission; rate-limited"))

        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let folder = FileManager.default.temporaryDirectory
        let coord = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        coord.projectSpaceID = project
        coord.isCoordinator = true
        let thread = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        thread.projectSpaceID = project
        let standalone = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: false)

        // Offered in ALL chats (standalone + coordinator + thread), never in memory tidy.
        XCTAssertTrue(ProjectMCPTools.names(of: coord).contains(ProjectMCPTools.notifyTool))
        XCTAssertTrue(ProjectMCPTools.names(of: thread).contains(ProjectMCPTools.notifyTool))
        XCTAssertTrue(ProjectMCPTools.names(of: standalone).contains(ProjectMCPTools.notifyTool))
        XCTAssertTrue(ProjectMCPTools.definitions(of: standalone).contains { ($0["name"] as? String) == ProjectMCPTools.notifyTool })
        XCTAssertTrue(ProjectMCPTools.names(for: nil).isEmpty)
        XCTAssertFalse(ProjectMemoryTidy.toolNames.contains(ProjectMCPTools.notifyTool))

        let req = AgentChatPermissionRequest(
            id: "np-1",
            toolCall: AgentChatToolCall(id: "c-np", title: "MCP Tool notify_person", kind: "execute", status: .pending,
                                        detail: #"{"Arguments":{"message":"Build finished","title":"CI"},"ServerName":"aere_chat","ToolName":"notify_person"}"#),
            options: [.init(id: "allow", name: "Allow", kind: "allow_once"), .init(id: "deny", name: "Deny", kind: "reject_once")]
        )
        XCTAssertEqual(ProjectCoordinator.rule(for: req, in: coord), ProjectCoordinator.projectToolsRule)
        XCTAssertTrue(ProjectCoordinator.offersAlwaysInProject(req, in: coord))
        XCTAssertTrue(ProjectCoordinator.offersAlwaysInProject(req, in: thread))
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: req, in: coord), "allow")
        XCTAssertEqual(ProjectCoordinator.standingAnswer(for: req, in: thread), "allow")
    }

    func testNotifyPersonSanitizesCapsRateLimitsAndRespectsMute() async {
        let prevSystem = AgentAttentionSignals.system
        let recording = RecordingAgentAttentionSystem()
        AgentAttentionSignals.system = recording
        ProjectMCPTools.NotifyGuard.resetForTests()
        defer {
            AgentAttentionSignals.system = prevSystem
            ProjectMCPTools.NotifyGuard.resetForTests()
        }

        // Sanitization: strips bidi/format/control/private-use, collapses whitespace, enforces grapheme & UTF-8/combining caps.
        XCTAssertEqual(ProjectMCPTools.sanitizeNotificationText("he\u{202E}llo\u{200B}\n\tworld\u{0007}\u{E000}!", limit: 100), "hello world!")
        XCTAssertEqual(ProjectMCPTools.sanitizeNotificationText("\u{202E}\u{200B}\u{0007}\n  ", limit: 100), "")
        let longTitle = ProjectMCPTools.sanitizeNotificationText(String(repeating: "t", count: 140), limit: ProjectMCPTools.maxNotifyTitleCharacters)
        let longMsg = ProjectMCPTools.sanitizeNotificationText(String(repeating: "m", count: 650), limit: ProjectMCPTools.maxNotifyMessageCharacters)
        XCTAssertEqual(longTitle.count, ProjectMCPTools.maxNotifyTitleCharacters)
        XCTAssertTrue(longTitle.hasSuffix("…"))
        XCTAssertEqual(longMsg.count, ProjectMCPTools.maxNotifyMessageCharacters)
        XCTAssertTrue(longMsg.hasSuffix("…"))
        // Finding 6 (P2): combining-character floods and multi-byte UTF-8 payloads are strictly bounded.
        let zalgo = "a" + String(repeating: "\u{0301}", count: 500)
        let cleanZalgo = ProjectMCPTools.sanitizeNotificationText(zalgo, limit: 100, maxUTF8Bytes: 400)
        XCTAssertEqual(cleanZalgo.unicodeScalars.count, 1 + ProjectMCPTools.maxNotifyCombiningScalarsPerCharacter)
        XCTAssertLessThanOrEqual(cleanZalgo.utf8.count, 400)
        let emojiFlood = String(repeating: "👨‍👩‍👧‍👦", count: 80)
        let cleanEmoji = ProjectMCPTools.sanitizeNotificationText(emojiFlood, limit: 100, maxUTF8Bytes: 200)
        XCTAssertLessThanOrEqual(cleanEmoji.utf8.count, 200)
        XCTAssertLessThanOrEqual(cleanEmoji.count, 100)

        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let folder = FileManager.default.temporaryDirectory
        let projectID = UUID()
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        chat.projectSpaceID = projectID
        defer { ProjectSpaces.setMuted(projectID, false) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Empty-after-sanitization message is refused and does NOT consume rate limit.
        let emptyResult = await ProjectMCPTools.notifyPerson(from: chat, arguments: ["message": "\u{202E}\u{200B}\u{0007}"], now: t0)
        XCTAssertEqual(emptyResult["isError"] as? Bool, true)
        XCTAssertTrue(recording.notes.isEmpty)

        // Valid notification posts directly without enqueuing an approval card, using deep-link prefix `aere.notify.<projectKey>|...`.
        let ok = await ProjectMCPTools.notifyPerson(from: chat, arguments: ["title": "Done\u{202E}!", "message": "PR\nready\u{200B}."], now: t0)
        XCTAssertNil(ok["isError"])
        XCTAssertNil(chat.pendingPermission, "notify_person must send directly without popping an approval card")
        XCTAssertEqual(recording.notes.count, 1)
        XCTAssertTrue(recording.notes[0].identifier.hasPrefix("aere.notify.\(chat.projectKey.uuidString)|"))
        XCTAssertEqual(recording.notes[0].title, "Done!")
        XCTAssertEqual(recording.notes[0].body, "PR ready.")

        // Cooldown blocks rapid repeat from same chat.
        let tooSoon = await ProjectMCPTools.notifyPerson(from: chat, arguments: ["message": "Again"], now: t0.addingTimeInterval(5))
        XCTAssertEqual(tooSoon["isError"] as? Bool, true)
        XCTAssertEqual(recording.notes.count, 1)

        // After cooldown, succeeds again; different chat has independent bucket.
        let other = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: false)
        let otherOk = await ProjectMCPTools.notifyPerson(from: other, arguments: ["message": "Other chat"], now: t0.addingTimeInterval(1))
        XCTAssertNil(otherOk["isError"])
        XCTAssertEqual(recording.notes.count, 2)

        // Hourly burst limit enforced per chat.
        var when = t0
        for i in 1..<ProjectMCPTools.NotifyGuard.maxPerHour {
            when = when.addingTimeInterval(ProjectMCPTools.NotifyGuard.cooldown + 1)
            let res = await ProjectMCPTools.notifyPerson(from: chat, arguments: ["message": "Ping \(i)"], now: when)
            XCTAssertNil(res["isError"], "ping \(i) should succeed")
        }
        when = when.addingTimeInterval(ProjectMCPTools.NotifyGuard.cooldown + 1)
        let burstBlocked = await ProjectMCPTools.notifyPerson(from: chat, arguments: ["message": "Too many"], now: when)
        XCTAssertEqual(burstBlocked["isError"] as? Bool, true)

        // Muted project skips notification delivery.
        let mutedChat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        mutedChat.projectSpaceID = projectID
        ProjectSpaces.setMuted(projectID, true)
        let countBeforeMute = recording.notes.count
        let mutedRes = await ProjectMCPTools.notifyPerson(from: mutedChat, arguments: ["message": "Quiet please"], now: when)
        XCTAssertNil(mutedRes["isError"])
        XCTAssertEqual(recording.notes.count, countBeforeMute)
    }

    func testNotifyPersonSendsDirectlyToMacAndPhoneWithoutApprovalCard() async throws {
        @MainActor final class RecordingCarrier: RemoteAlertCarrier {
            var sent: [(id: String, post: RemoteAlertPost)] = []
            func account() async -> Result<String, RemoteAlertProblem> { .success("acct") }
            func send(_ post: RemoteAlertPost, id: String) async -> Bool { sent.append((id, post)); return true }
            func withdraw(_ ids: [String]) async -> Bool { true }
            func withdrawAll(startingWith prefix: String) async {}
        }

        let prevSystem = AgentAttentionSignals.system
        let prevCarrier = RemoteHostAlerts.shared.carrier
        let prevSharing = RemoteHost.shared.isSharing
        let prevDevices = RemoteHost.shared.devices
        let prevAgents = AereSettings.shared.agentsEnabled
        let recording = RecordingAgentAttentionSystem()
        let carrier = RecordingCarrier()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-notify-direct-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let opened = try await AereStore.open(at: tempDir.appendingPathComponent("aere.sqlite"))
        let workspace = Workspace(store: opened.0, snapshot: opened.1, engine: FakeTabEngine(),
                                  hibernationThreshold: 1800, archiveThreshold: 43200)
        let windowController = BrowserWindowController(workspace: workspace, options: .current, wakesSelection: false)
        let pane = windowController.agentPaneController
        let project = AereProjects.create(name: "Notify Direct Test",
                                          icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]),
                                          folders: [AereProject.Folder(path: tempDir.path, mode: .inPlace, isGit: false)],
                                          coordinator: .claude,
                                          profileID: workspace.defaultSpace.profileID)
        AgentAttentionSignals.system = recording
        RemoteHostAlerts.shared.carrier = carrier
        RemoteHostAlerts.shared.setIdentityForTests(RemoteIdentity())
        AereSettings.shared.setAgentsEnabled(true)
        RemoteHost.shared.setSharing(true)
        RemoteHost.shared.setDevices([RemoteAllowedDevice(id: "phone-1", name: "iPhone", allowedAt: Date(),
                                                          kind: RemoteDeviceKind.phone.rawValue, alerts: true)])
        ProjectMCPTools.NotifyGuard.resetForTests()
        defer {
            for existing in pane.chats { pane.closeChat(existing, ask: false, reselect: false) }
            windowController.close()
            workspace.shutdown()
            opened.0.close()
            ProjectCoordinator.forget(project.id)
            AereProjects.delete(project.id)
            try? FileManager.default.removeItem(at: tempDir)
            AgentAttentionSignals.system = prevSystem
            RemoteHostAlerts.shared.carrier = prevCarrier
            RemoteHostAlerts.shared.setIdentityForTests(nil)
            RemoteHost.shared.setSharing(prevSharing)
            RemoteHost.shared.setDevices(prevDevices)
            AereSettings.shared.setAgentsEnabled(prevAgents)
            RemoteHostAlerts.shared.resetForTests()
            ProjectMCPTools.NotifyGuard.resetForTests()
        }

        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false, unavailableReason: nil, models: [])
        let chat = try XCTUnwrap(pane.startChat(
            choice,
            workplace: .sameFolder(tempDir),
            project: AgentProjectStart(spaceID: project.id, isCoordinator: false),
            shows: false,
            startsWhenWritten: true
        ))
        guard case .live(let found) = RemoteHostChats.find(chat.projectKey), found === chat else {
            return XCTFail("expected live project chat to be visible to RemoteHostChats.find")
        }

        let result = await ProjectMCPTools.notifyPerson(from: chat, arguments: ["title": "CI\u{202E}!", "message": "Deploy\ndone"])
        XCTAssertNil(result["isError"])
        XCTAssertNil(chat.pendingPermission, "notify_person must not enqueue an approval card")
        XCTAssertEqual(recording.notes.count, 1)
        XCTAssertEqual(recording.notes[0].title, "CI!")
        XCTAssertEqual(recording.notes[0].body, "Deploy done")
        XCTAssertEqual(carrier.sent.count, 1, "ProjectMCPTools.notifyPerson itself must forward directly to opted-in iPhone(s)")
        let responseText = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertEqual(responseText, "Notification sent to this Mac and connected iPhone(s).")

        // Closed chat still refuses delivery on both Mac and iPhone.
        pane.closeChat(chat, ask: false, reselect: false)
        let closedResult = await ProjectMCPTools.notifyPerson(from: chat, arguments: ["message": "After close"])
        XCTAssertEqual(closedResult["isError"] as? Bool, true)
        XCTAssertEqual(recording.notes.count, 1)
        XCTAssertEqual(carrier.sent.count, 1)
    }

    // Finding 5 (P2): Eligibility revoked while queued prevents iPhone alert send.
    func testQueuedPhoneNotificationRechecksEligibilityAfterQueueWait() async {
        @MainActor final class RecordingCarrier: RemoteAlertCarrier {
            var sent: [(id: String, post: RemoteAlertPost)] = []
            func account() async -> Result<String, RemoteAlertProblem> { .success("acct") }
            func send(_ post: RemoteAlertPost, id: String) async -> Bool { sent.append((id, post)); return true }
            func withdraw(_ ids: [String]) async -> Bool { true }
            func withdrawAll(startingWith prefix: String) async {}
        }

        let prevCarrier = RemoteHostAlerts.shared.carrier
        let prevSharing = RemoteHost.shared.isSharing
        let prevDevices = RemoteHost.shared.devices
        let prevAgents = AereSettings.shared.agentsEnabled
        let carrier = RecordingCarrier()
        let projectID = UUID()
        RemoteHostAlerts.shared.carrier = carrier
        RemoteHostAlerts.shared.setIdentityForTests(RemoteIdentity())
        AereSettings.shared.setAgentsEnabled(true)
        RemoteHost.shared.setSharing(true)
        RemoteHost.shared.setDevices([RemoteAllowedDevice(id: "phone-1", name: "iPhone", allowedAt: Date(),
                                                          kind: RemoteDeviceKind.phone.rawValue, alerts: true)])
        defer {
            RemoteHostAlerts.shared.carrier = prevCarrier
            RemoteHostAlerts.shared.setIdentityForTests(nil)
            RemoteHost.shared.setSharing(prevSharing)
            RemoteHost.shared.setDevices(prevDevices)
            AereSettings.shared.setAgentsEnabled(prevAgents)
            ProjectSpaces.setMuted(projectID, false)
        }

        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory), isProjectChat: true)
        chat.projectSpaceID = projectID

        // Hold the alert queue while muting the project and removing phone alert opt-in.
        var release: CheckedContinuation<Void, Never>?
        let gate = Task { @MainActor in
            await withCheckedContinuation { cont in release = cont }
        }
        RemoteHostAlerts.shared.enqueueWorkForTests(gate)
        let sendTask = Task { @MainActor in
            await RemoteHostAlerts.shared.sendPersonNotification(for: chat, title: "Update", message: "Done", isChatVisible: { true })
        }
        _ = await waitUntil(timeout: 2) { release != nil }
        ProjectSpaces.setMuted(projectID, true)
        RemoteHost.shared.setAlerts(false, for: "phone-1")
        release?.resume()

        let delivered = await sendTask.value
        XCTAssertFalse(delivered)
        XCTAssertTrue(carrier.sent.isEmpty, "alert must not send when eligibility was revoked while queued")
    }

    // MARK: list_threads(models:) & start_thread(model:, effort:)

    func testListThreadsModelsFlagAndDefaultOmission() {
        let prevKinds = ProjectSpaces.availableKinds
        defer {
            ProjectSpaces.availableKinds = prevKinds
            AgentPaneOptionsMemory.clear()
            ProjectModels.resetForTests()
            RemoteHostOptions.resetForTests()
            AgentPaneSignInMemory.clear()
        }
        let project = UUID()
        let defaultOut = ProjectMCPTools.listThreads(in: project)
        XCTAssertFalse(defaultOut.contains("Live models"))
        let falseOut = ProjectMCPTools.listThreads(in: project, includeModels: false)
        XCTAssertEqual(defaultOut, falseOut)

        // Seed strictly synthetic live harness options (no hardcoded model/effort assumptions).
        let alphaModel = AgentChatConfigOption(
            id: "model", name: "Model", category: "model", currentValue: "alpha-1",
            choices: [
                .init(value: "alpha-1", name: "Alpha One",
                      supportedEfforts: [.init(value: "low", name: "Low"), .init(value: "max", name: "Max")],
                      defaultEffort: "low"),
                .init(value: "alpha-lite", name: "Alpha Lite", supportedEfforts: []),
            ]
        )
        AgentPaneOptionsMemory.remember([alphaModel], for: .codex)
        ProjectSpaces.availableKinds = [.codex, .opencode]

        let withModels = ProjectMCPTools.listThreads(in: project, includeModels: true)
        XCTAssertTrue(withModels.contains("Live models"))
        XCTAssertTrue(withModels.contains("alpha-1 (Alpha One)"))
        XCTAssertTrue(withModels.contains("efforts: low, max (default: low)"))
        XCTAssertTrue(withModels.contains("alpha-lite (Alpha Lite) · no efforts"))
        XCTAssertTrue(withModels.contains("opencode (OpenCode): no fresh live models"))

        // Finding 2 (P1): signed-out and stale harnesses are excluded from fresh live models.
        RemoteHostOptions.markExplicitSignOut(.codex, true)
        let signedOutList = ProjectMCPTools.listThreads(in: project, includeModels: true)
        XCTAssertTrue(signedOutList.contains("codex (Codex): signed out"))
        XCTAssertFalse(signedOutList.contains("alpha-1"))
        RemoteHostOptions.markExplicitSignOut(.codex, false)
        AgentPaneOptionsMemory.setFetchedAtForTests(.distantPast, for: .codex)
        let staleList = ProjectMCPTools.listThreads(in: project, includeModels: true)
        XCTAssertTrue(staleList.contains("codex (Codex): no fresh live models"))
        XCTAssertFalse(staleList.contains("alpha-1"))
    }

    func testStartThreadModelAndEffortFailClosedValidation() {
        let prevKinds = ProjectSpaces.availableKinds
        defer {
            ProjectSpaces.availableKinds = prevKinds
            AgentPaneOptionsMemory.clear()
            ProjectModels.resetForTests()
            RemoteHostOptions.resetForTests()
            AgentPaneSignInMemory.clear()
        }
        let project = UUID()
        ProjectSpaces.availableKinds = [.codex]

        // Default fallback: omitting both model and effort succeeds even with no cached live options.
        switch ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: nil, effort: nil, in: project) {
        case .success(let validated):
            XCTAssertNil(validated.model)
            XCTAssertNil(validated.effort)
        case .failure(let why):
            XCTFail("Expected default fallback to succeed, got: \(why.text)")
        }

        // Unobserved harness rejects explicit model fail-closed.
        if case .failure(let why) = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: "alpha-1", effort: nil, in: project) {
            XCTAssertTrue(why.text.contains("no fresh live model list"))
        } else {
            XCTFail("Expected missing live model list to fail closed")
        }

        // Finding 4 (P2): absent key succeeds as nil; explicit null, blank, or non-string are rejected; whitespace preserved.
        if case .success(let omitted) = ProjectMCPTools.parseOptionalString([:], name: "model") {
            XCTAssertNil(omitted)
        } else {
            XCTFail("Expected absent model key to be treated as omission")
        }
        for badArgs: [String: Any] in [["model": NSNull()], ["model": ""], ["model": "   "], ["model": 123]] {
            if case .success = ProjectMCPTools.parseOptionalString(badArgs, name: "model") {
                XCTFail("Expected explicit bad model \(badArgs) to fail closed")
            }
        }
        if case .success(let padded) = ProjectMCPTools.parseOptionalString(["model": " m-one "], name: "model") {
            XCTAssertEqual(padded, " m-one ", "exact-ID validation must not trim away mismatching whitespace")
        } else {
            XCTFail("Expected non-blank string to be returned verbatim for exact matching")
        }

        // Seed synthetic per-model options with disjoint effort sets and a no-effort model.
        let modelOpt = AgentChatConfigOption(
            id: "model", name: "Model", category: "model", currentValue: "m-one",
            choices: [
                .init(value: "m-one", name: "Model One",
                      supportedEfforts: [.init(value: "e-a", name: "A"), .init(value: "e-b", name: "B")],
                      defaultEffort: "e-a"),
                .init(value: "m-two", name: "Model Two",
                      supportedEfforts: [.init(value: "e-c", name: "C")],
                      defaultEffort: "e-c"),
                .init(value: "m-none", name: "Model None", supportedEfforts: []),
            ]
        )
        AgentPaneOptionsMemory.remember([modelOpt], for: .codex)

        // Exact valid match succeeds and binds effortTargetModel + expectedGeneration.
        switch ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: "m-two", effort: "e-c", in: project) {
        case .success(let validated):
            XCTAssertEqual(validated.model, "m-two")
            XCTAssertEqual(validated.effort, "e-c")
            XCTAssertEqual(validated.effortTargetModel, "m-two")
            XCTAssertEqual(validated.expectedGeneration, AgentPaneOptionsMemory.generation(for: .codex))
        case .failure(let why):
            XCTFail("Expected exact live match to succeed, got: \(why.text)")
        }

        // Hallucinated / display-name / wrong-case / whitespace-padded model fails closed with live choices.
        for bad in ["hallucinated", "Model One", "M-ONE", " m-one "] {
            if case .failure(let why) = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: bad, effort: nil, in: project) {
                XCTAssertTrue(why.text.contains("m-one"), bad)
                XCTAssertTrue(why.text.contains("m-two"), bad)
                XCTAssertTrue(why.text.contains("list_threads(models: true)"), bad)
            } else {
                XCTFail("Expected invalid model \(bad) to fail closed")
            }
        }

        // Disjoint effort (valid on m-one, invalid on m-two) fails closed listing m-two's live efforts.
        if case .failure(let why) = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: "m-two", effort: "e-a", in: project) {
            XCTAssertTrue(why.text.contains("e-c"))
            XCTAssertFalse(why.text.contains("Valid live efforts: e-a"))
        } else {
            XCTFail("Expected disjoint effort to fail closed")
        }

        // Effort requested on a model advertising no live efforts fails closed.
        if case .failure(let why) = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: "m-none", effort: "e-a", in: project) {
            XCTAssertTrue(why.text.contains("no effort options"))
        } else {
            XCTFail("Expected effort on no-effort model to fail closed")
        }

        // Default model with omitted `model` validates `effort` against effective project/default model (`m-one`).
        ProjectModels.pick("m-one", for: .thread, .codex, in: project)
        if case .success(let validated) = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: nil, effort: "e-b", in: project) {
            XCTAssertNil(validated.model)
            XCTAssertEqual(validated.effort, "e-b")
            XCTAssertEqual(validated.effortTargetModel, "m-one")
        } else {
            XCTFail("Expected effort valid on project's effective model to succeed")
        }
        if case .failure = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: nil, effort: "e-c", in: project) {
            // Expected: e-c belongs to m-two, not m-one.
        } else {
            XCTFail("Expected disjoint effort for effective default model to fail closed")
        }

        // Finding 2 (P1): explicit sign-out and stale cache fail closed on validation.
        RemoteHostOptions.markExplicitSignOut(.codex, true)
        if case .failure(let why) = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: "m-one", effort: nil, in: project) {
            XCTAssertTrue(why.text.contains("signed out"))
        } else {
            XCTFail("Expected signed-out harness to fail closed")
        }
        RemoteHostOptions.markExplicitSignOut(.codex, false)
        AgentPaneOptionsMemory.setFetchedAtForTests(.distantPast, for: .codex)
        if case .failure(let why) = ProjectMCPTools.validateThreadModelAndEffort(kind: .codex, model: "m-one", effort: nil, in: project) {
            XCTAssertTrue(why.text.contains("no fresh live model list"))
        } else {
            XCTFail("Expected stale model list to fail closed")
        }

        // ProjectSkill concisely documents both capabilities within size cap.
        XCTAssertTrue(ProjectSkill.text.contains("notify_person"))
        XCTAssertTrue(ProjectSkill.text.contains("list_threads(models: true)"))
        XCTAssertLessThanOrEqual(ProjectSkill.text.count, ProjectSkill.maxCharacters)
    }

    // Finding 3 (P1) & Finding 7 (P2): startup confirmation refuses model/effort refusals and overlapping-ID mismatches,
    // and ordinary project threads preserve `keeps: true` on user effort-chip changes.
    func testStartupOverrideConfirmationAndEffortChipIsolation() async {
        final class StubConfigClient: AgentChatClient, @unchecked Sendable {
            let (events, continuation) = AsyncStream<AgentChatEvent>.makeStream()
            let sendsTurnEnded = false
            var handler: (String, String) -> [AgentChatConfigOption]
            init(handler: @escaping (String, String) -> [AgentChatConfigOption]) { self.handler = handler }
            func start() async throws -> AgentChatAgentInfo { .init(name: "stub", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
            func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
            func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
            func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
            func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] { handler(id, value) }
            func cancel() async {}
            func close() async { continuation.finish() }
        }

        let modelOpt = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-one", choices: [
            .init(value: "m-one", name: "One"), .init(value: "m-two", name: "Two"),
        ])
        let effortOpt = AgentChatConfigOption(id: "effort", name: "Effort", category: "thought_level", currentValue: "e-shared", choices: [
            .init(value: "e-shared", name: "Shared"), .init(value: "e-alt", name: "Alt"),
        ])
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let folder = FileManager.default.temporaryDirectory
        let rememberedEffortKey = AgentPaneChat.rememberedKey(.codex, "effort")
        let prevRemembered = AereSettings.shared.defaults.string(forKey: rememberedEffortKey)
        defer {
            if let prevRemembered { AereSettings.shared.defaults.set(prevRemembered, forKey: rememberedEffortKey) }
            else { AereSettings.shared.defaults.removeObject(forKey: rememberedEffortKey) }
            AgentPaneOptionsMemory.clear()
        }

        // 1. Model refusal -> `.refused` (no silent fallback).
        let refuseModel = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        refuseModel.projectSpaceID = UUID()
        refuseModel.startupOverrides = ExplicitStartupOverrides(model: "m-two", effort: nil, effortTargetModel: nil)
        let modelRefusalClient = StubConfigClient { _, _ in [modelOpt, effortOpt] }
        refuseModel.becomeReadyForTests(modelRefusalClient)
        refuseModel.handle(.configOptions([modelOpt, effortOpt]))
        if case .refused(let why) = await refuseModel.waitForStartupOverrides(timeout: .seconds(2)) {
            XCTAssertTrue(why.contains("refused"))
        } else {
            XCTFail("Expected model refusal to fail startup override confirmation")
        }

        // 2. Overlapping effort ID across models: effort bound to `m-one` refused when session is on `m-two`.
        let overlapChat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        overlapChat.projectSpaceID = UUID()
        overlapChat.startupOverrides = ExplicitStartupOverrides(model: nil, effort: "e-shared", effortTargetModel: "m-one")
        let onlyTwo = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-two", choices: [.init(value: "m-two", name: "Two")])
        overlapChat.becomeReadyForTests(StubConfigClient { _, _ in [onlyTwo, effortOpt] })
        overlapChat.handle(.configOptions([onlyTwo, effortOpt]))
        if case .refused = await overlapChat.waitForStartupOverrides(timeout: .seconds(2)) {
            // Expected: target model m-one was not advertised.
        } else {
            XCTFail("Expected overlapping effort ID for wrong model to fail closed")
        }

        // 3. Effort refusal after model switch -> `.refused`.
        let refuseEffort = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        refuseEffort.projectSpaceID = UUID()
        refuseEffort.startupOverrides = ExplicitStartupOverrides(model: "m-two", effort: "e-alt", effortTargetModel: "m-two")
        let switchedModel = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-two", choices: modelOpt.choices)
        refuseEffort.becomeReadyForTests(StubConfigClient { id, _ in
            id == "model" ? [switchedModel, effortOpt] : [switchedModel, effortOpt]
        })
        refuseEffort.handle(.configOptions([modelOpt, effortOpt]))
        if case .refused(let why) = await refuseEffort.waitForStartupOverrides(timeout: .seconds(2)) {
            XCTAssertTrue(why.contains("refused"))
        } else {
            XCTFail("Expected effort refusal to fail startup override confirmation")
        }

        // 4. Finding 7 (P2): ordinary project thread effort chip preserves `keeps: true`.
        let ordinary = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        ordinary.projectSpaceID = UUID()
        let updatedEffort = AgentChatConfigOption(id: "effort", name: "Effort", category: "thought_level", currentValue: "e-alt", choices: effortOpt.choices)
        ordinary.becomeReadyForTests(StubConfigClient { id, _ in
            id == "effort" ? [modelOpt, updatedEffort] : [modelOpt, effortOpt]
        })
        ordinary.handle(.configOptions([modelOpt, effortOpt]))
        ordinary.setOption("effort", value: "e-alt")
        let saved = await waitUntil(timeout: 2) { AereSettings.shared.defaults.string(forKey: rememberedEffortKey) == "e-alt" }
        XCTAssertTrue(saved, "ordinary project thread effort chip should keep existing keeps: true behavior")
        XCTAssertNil(ordinary.pickedEffort)
    }

    // Re-review P1 #1 & P2 #3: real `start_thread` MCP dispatch entry point confirms overrides before thread-ID
    // lookup, delivers task once, returns a real `tN` id, and cleans up on refusal; also covers calling
    // `waitForStartupOverrides` AFTER a fast refusal/confirmation and late-config after timeout.
    func testFinalizeStartedThreadConfirmsDeliversOnceThenNumbers() async {
        final class StubConfigClient: AgentChatClient, @unchecked Sendable {
            let (events, continuation) = AsyncStream<AgentChatEvent>.makeStream()
            let sendsTurnEnded = false
            var calls: [(String, String)] = []
            var handler: (String, String) async -> [AgentChatConfigOption]
            init(handler: @escaping (String, String) async -> [AgentChatConfigOption]) { self.handler = handler }
            func start() async throws -> AgentChatAgentInfo { .init(name: "stub", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
            func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
            func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
            func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
            func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
                calls.append((id, value))
                return await handler(id, value)
            }
            func cancel() async {}
            func close() async { continuation.finish() }
        }

        let prevKinds = ProjectSpaces.availableKinds
        let prevChoices = AgentPaneServices.testChoicesOverride
        let prevHooks = ProjectMCPTools.threadStartHooksForTests
        let project = AereProjects.create(name: "Override Test",
                                          icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]),
                                          folders: [], coordinator: nil, profileID: UUID())
        let projectID = project.id
        let modelOpt = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-one", choices: [
            .init(value: "m-one", name: "One"), .init(value: "m-two", name: "Two"),
        ])
        let switchedModel = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-two", choices: modelOpt.choices)
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let folder = FileManager.default.temporaryDirectory
        AgentPaneServices.testChoicesOverride = [choice]
        ProjectSpaces.availableKinds = [.codex]
        AgentPaneOptionsMemory.remember([modelOpt], for: .codex)
        defer {
            ProjectMCPTools.threadStartHooksForTests = prevHooks
            AgentPaneServices.testChoicesOverride = prevChoices
            ProjectSpaces.availableKinds = prevKinds
            AgentPaneOptionsMemory.clear()
            if AereProjects.project(projectID) != nil { AereProjects.delete(projectID) }
        }

        // 1. Real `start_thread` MCP handler success path: unnumbered started chat confirms override, delivers task ONCE, returns `tN`.
        let coordinator = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        coordinator.projectSpaceID = projectID
        coordinator.isCoordinator = true
        var createdThread: AgentPaneChat?
        var closedThreads: [AgentPaneChat] = []
        ProjectMCPTools.threadStartHooksForTests = (
            start: { ch, place, start in
                let thread = AgentPaneChat(choice: ch, workplace: place, isProjectChat: true)
                thread.projectSpaceID = start.spaceID
                thread.startupOverrides = start.startupOverrides
                createdThread = thread
                thread.becomeReadyForTests(StubConfigClient { id, _ in id == "model" ? [switchedModel] : [modelOpt] })
                thread.handle(.configOptions([modelOpt]))
                return thread
            },
            close: { closedThreads.append($0) }
        )
        let mcpOK = await ProjectMCPTools.startThreadTool(
            from: coordinator, in: projectID,
            ["agent": "codex", "model": "m-two", "task": "Run the audit", "pass_on": "none"]
        )
        XCTAssertNil(mcpOK["isError"], "expected start_thread success, got: \(mcpOK)")
        let okText = ((mcpOK["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(okText.contains("Started thread t"), "expected real tN id, got: \(okText)")
        XCTAssertTrue(okText.contains("model: m-two"), okText)
        XCTAssertTrue(closedThreads.isEmpty)
        let started = try? XCTUnwrap(createdThread)
        XCTAssertNil(started?.startupOverrides)
        XCTAssertEqual(started?.pickedModel, "m-two")
        let deliveredCount = (started?.entries.filter { if case .user(let text, _) = $0.kind { text == "Run the audit" } else { false } }.count ?? 0)
            + (started?.queuedMessages.filter { $0.text == "Run the audit" }.count ?? 0)
        XCTAssertEqual(deliveredCount, 1, "deferred task must be delivered exactly once")

        // 2. Real `start_thread` MCP handler refusal path: cleans up chat and never delivers the task.
        createdThread = nil
        closedThreads = []
        ProjectMCPTools.threadStartHooksForTests = (
            start: { ch, place, start in
                let thread = AgentPaneChat(choice: ch, workplace: place, isProjectChat: true)
                thread.projectSpaceID = start.spaceID
                thread.startupOverrides = start.startupOverrides
                createdThread = thread
                thread.becomeReadyForTests(StubConfigClient { _, _ in [modelOpt] })
                thread.handle(.configOptions([modelOpt]))
                return thread
            },
            close: { closedThreads.append($0) }
        )
        let mcpFail = await ProjectMCPTools.startThreadTool(
            from: coordinator, in: projectID,
            ["agent": "codex", "model": "m-two", "task": "Never send this", "pass_on": "none"]
        )
        XCTAssertEqual(mcpFail["isError"] as? Bool, true)
        XCTAssertEqual(closedThreads.count, 1)
        XCTAssertTrue(createdThread?.entries.isEmpty ?? false)
        XCTAssertTrue(createdThread?.queuedMessages.isEmpty ?? false)
        XCTAssertNil(createdThread?.projectThreadNumber)

        // 3. Fast refusal / fast confirmation settled BEFORE `waitForStartupOverrides` is called.
        let fastRefused = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        fastRefused.projectSpaceID = projectID
        fastRefused.startupOverrides = ExplicitStartupOverrides(model: "m-two", effort: nil, effortTargetModel: nil)
        fastRefused.becomeReadyForTests(StubConfigClient { _, _ in [modelOpt] })
        fastRefused.handle(.configOptions([modelOpt]))
        let settledRefusal = await waitUntil(timeout: 2) { fastRefused.startupOverrideOutcome != nil }
        XCTAssertTrue(settledRefusal)
        XCTAssertNil(fastRefused.startupOverrides)
        if case .refused = await fastRefused.waitForStartupOverrides(timeout: .seconds(2)) {
            // Expected: returns recorded refusal instead of `.confirmed(nil, nil)`!
        } else {
            XCTFail("Expected waitForStartupOverrides called after fast refusal to return .refused")
        }

        let fastConfirmed = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        fastConfirmed.projectSpaceID = projectID
        fastConfirmed.startupOverrides = ExplicitStartupOverrides(model: "m-two", effort: nil, effortTargetModel: nil)
        fastConfirmed.becomeReadyForTests(StubConfigClient { id, _ in id == "model" ? [switchedModel] : [modelOpt] })
        fastConfirmed.handle(.configOptions([modelOpt]))
        let settledConfirm = await waitUntil(timeout: 2) { fastConfirmed.startupOverrideOutcome != nil }
        XCTAssertTrue(settledConfirm)
        XCTAssertNil(fastConfirmed.startupOverrides)
        let fastConfirmedOutcome = await fastConfirmed.waitForStartupOverrides(timeout: .seconds(2))
        XCTAssertEqual(fastConfirmedOutcome, .confirmed(model: "m-two", effort: nil))

        // 4. Timeout settles `.refused` while configuration is still in flight; late response persists nothing.
        var releaseConfig: CheckedContinuation<Void, Never>?
        let timedOut = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        timedOut.projectSpaceID = projectID
        timedOut.startupOverrides = ExplicitStartupOverrides(model: "m-two", effort: nil, effortTargetModel: nil)
        timedOut.becomeReadyForTests(StubConfigClient { _, _ in
            await withCheckedContinuation { cont in releaseConfig = cont }
            return [switchedModel]
        })
        timedOut.handle(.configOptions([modelOpt]))
        if case .refused(let why) = await timedOut.waitForStartupOverrides(timeout: .milliseconds(50)) {
            XCTAssertTrue(why.contains("Timed out"))
        } else {
            XCTFail("Expected short timeout to settle as .refused")
        }
        releaseConfig?.resume()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(timedOut.pickedModel, "late config response after timeout must not persist picks")
    }

    // Re-review P1 #2: prior-run persisted snapshots, unknown availability, and stale per-model efforts fail closed.
    func testLiveCapabilityFreshnessRejectsPersistedAndStaleEffortObservations() {
        let prevKinds = ProjectSpaces.availableKinds
        defer {
            ProjectSpaces.availableKinds = prevKinds
            AgentPaneOptionsMemory.clear()
            ProjectModels.resetForTests()
            RemoteHostOptions.resetForTests()
            AgentPaneSignInMemory.clear()
        }
        let project = UUID()
        let acpModels = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "acp-a", choices: [
            .init(value: "acp-a", name: "ACP A"),
            .init(value: "acp-b", name: "ACP B"),
        ])
        let acpEffortA = AgentChatConfigOption(id: "thought", name: "Thinking", category: "thought_level", currentValue: "low", choices: [
            .init(value: "low", name: "Low"), .init(value: "high", name: "High"),
        ])
        let acpModelsB = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "acp-b", choices: acpModels.choices)
        let acpEffortB = AgentChatConfigOption(id: "thought", name: "Thinking", category: "thought_level", currentValue: "mid", choices: [
            .init(value: "mid", name: "Mid"),
        ])

        // Populate in-process observations for both acp-a and acp-b.
        AgentPaneOptionsMemory.remember([acpModels, acpEffortA], for: .claude)
        AgentPaneOptionsMemory.remember([acpModelsB, acpEffortB], for: .claude, asDefaults: false)

        // Unknown availability (`availableKinds == nil`) fails closed even with fresh live snapshots.
        ProjectSpaces.availableKinds = nil
        XCTAssertTrue(ProjectMCPTools.liveModelsSection().contains("availability has not been checked"))
        if case .success = ProjectMCPTools.validateThreadModelAndEffort(kind: .claude, model: "acp-a", effort: nil, in: project) {
            XCTFail("Expected unknown harness availability to fail closed")
        }

        // Availability known, stale per-model effort observation for the ACTUAL active model (`acp-a`) fails closed
        // even while the model list snapshot itself is fresh (no fallback to snapshot base effort).
        ProjectSpaces.availableKinds = [.claude]
        AgentPaneOptionsMemory.setLiveTimestampForTests(.distantPast, for: .claude, model: "acp-a")
        let listing = ProjectMCPTools.listThreads(in: project, includeModels: true)
        XCTAssertTrue(listing.contains("acp-a (ACP A) · efforts unknown"), "got: \(listing)")
        XCTAssertTrue(listing.contains("acp-b (ACP B) · efforts: mid"), "got: \(listing)")
        if case .success = ProjectMCPTools.validateThreadModelAndEffort(kind: .claude, model: "acp-a", effort: "low", in: project) {
            XCTFail("Expected stale active-model effort observation to fail closed")
        }
        if case .failure(let why) = ProjectMCPTools.validateThreadModelAndEffort(kind: .claude, model: "acp-b", effort: "mid", in: project) {
            XCTFail("Expected fresh non-active model effort observation to succeed, got: \(why.text)")
        }

        // Simulated restart (persisted defaults still fresh within TTL, in-process live snapshots empty) fails closed.
        AgentPaneOptionsMemory.dropLiveSnapshotsForTests()
        XCTAssertFalse(AgentPaneOptionsMemory.isStale(for: .claude), "persisted defaults are still within TTL")
        XCTAssertTrue(ProjectMCPTools.liveModelsSection().contains("no fresh live models"))
        if case .success = ProjectMCPTools.validateThreadModelAndEffort(kind: .claude, model: "acp-a", effort: nil, in: project) {
            XCTFail("Expected persisted prior-run snapshot to fail closed without in-process live observation")
        }
    }

    // Re-review P2 #3 & P2 #4: startupOverrides clears after confirmation so later user model picks stick,
    // model-only override preserves project effort default, and final snapshot drift fails closed.
    func testStartupOverridesClearAfterConfirmApplyProjectEffortAndVerifyFinalSnapshot() async {
        final class StubConfigClient: AgentChatClient, @unchecked Sendable {
            let (events, continuation) = AsyncStream<AgentChatEvent>.makeStream()
            let sendsTurnEnded = false
            var calls: [(String, String)] = []
            var handler: (String, String) -> [AgentChatConfigOption]
            init(handler: @escaping (String, String) -> [AgentChatConfigOption]) { self.handler = handler }
            func start() async throws -> AgentChatAgentInfo { .init(name: "stub", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
            func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
            func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
            func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
            func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
                calls.append((id, value))
                return handler(id, value)
            }
            func cancel() async {}
            func close() async { continuation.finish() }
        }

        let project = UUID()
        defer {
            ProjectModels.resetForTests()
            AgentPaneOptionsMemory.clear()
        }
        let modelOpt = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-one", choices: [
            .init(value: "m-one", name: "One"), .init(value: "m-two", name: "Two"),
        ])
        let modelTwo = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-two", choices: modelOpt.choices)
        let effortOpt = AgentChatConfigOption(id: "effort", name: "Effort", category: "thought_level", currentValue: "e-a", choices: [
            .init(value: "e-a", name: "A"), .init(value: "e-b", name: "B"),
        ])
        let effortB = AgentChatConfigOption(id: "effort", name: "Effort", category: "thought_level", currentValue: "e-b", choices: effortOpt.choices)
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let folder = FileManager.default.temporaryDirectory

        // 1. Model-only override preserves configured project effort default (`e-b` on `m-two`),
        //    clears `startupOverrides`, and allows a subsequent user model pick to stick.
        ProjectModels.pickEffort("e-b", for: .thread, .codex, model: "m-two", in: project)
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        chat.projectSpaceID = project
        chat.startupOverrides = ExplicitStartupOverrides(model: "m-two", effort: nil, effortTargetModel: nil)
        let client = StubConfigClient { id, value in
            switch (id, value) {
            case ("model", "m-two"): [modelTwo, effortOpt]
            case ("effort", "e-b"): [modelTwo, effortB]
            case ("model", "m-one"): [modelOpt, effortOpt]
            default: [modelTwo, effortB]
            }
        }
        chat.becomeReadyForTests(client)
        chat.handle(.configOptions([modelOpt, effortOpt]))
        let outcome = await chat.waitForStartupOverrides(timeout: .seconds(2))
        XCTAssertEqual(outcome, .confirmed(model: "m-two", effort: nil))
        XCTAssertNil(chat.startupOverrides, "startupOverrides must be cleared once confirmed")
        XCTAssertEqual(chat.pickedModel, "m-two")
        XCTAssertTrue(client.calls.contains { $0.0 == "effort" && $0.1 == "e-b" }, "model-only override must apply project effort default")

        // User changes model chip to `m-one`; persist via ProjectCoordinator -> ProjectChatStore disk round-trip,
        // restore through `AgentPaneController.restoreProjectState`, and verify `m-one` reaches the harness on reopen.
        let tempStore = FileManager.default.temporaryDirectory.appendingPathComponent("reopen-test-\(UUID().uuidString)", isDirectory: true)
        let prevStoreFolder = ProjectChatStore.folderOverride
        ProjectChatStore.folderOverride = tempStore
        defer {
            ProjectChatStore.flushNow()
            ProjectChatStore.folderOverride = prevStoreFolder
            try? FileManager.default.removeItem(at: tempStore)
        }
        chat.setOption("model", value: "m-one")
        XCTAssertEqual(chat.pickedModel, "m-one")
        _ = chat.deliver("Hello", from: nil)
        ProjectCoordinator.saveNow(chat)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        guard let record = ProjectChatStore.record(chat.projectKey) else {
            return XCTFail("expected saved ProjectChatRecord on disk")
        }
        XCTAssertEqual(record.pickedModel, "m-one")

        let reopened = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        reopened.projectSpaceID = project
        AgentPaneController.restoreProjectState(from: record, onto: reopened)
        let reopenedClient = StubConfigClient { id, value in
            (id == "model" && value == "m-one") ? [modelOpt, effortOpt] : [modelTwo, effortB]
        }
        reopened.becomeReadyForTests(reopenedClient)
        reopened.handle(.configOptions([modelTwo, effortB]))
        let appliedPersisted = await waitUntil(timeout: 2) {
            reopenedClient.calls.contains { $0.0 == "model" && $0.1 == "m-one" }
        }
        XCTAssertTrue(appliedPersisted, "reopened chat must apply the persisted user model pick (`m-one`) to the harness")
        XCTAssertNil(reopened.startupOverrides)

        // 2. Final snapshot drift: mode switch silently resets model back to `m-one` -> `.refused`, nothing persisted.
        let prevMode = AereSettings.shared.defaults.string(forKey: AgentPanePermissionDefault.usualKey(.codex))
        AereSettings.shared.defaults.set("auto", forKey: AgentPanePermissionDefault.usualKey(.codex))
        defer {
            if let prevMode { AereSettings.shared.defaults.set(prevMode, forKey: AgentPanePermissionDefault.usualKey(.codex)) }
            else { AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.usualKey(.codex)) }
        }
        let modeOpt = AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "ask", choices: [
            .init(value: "ask", name: "Ask"), .init(value: "auto", name: "Auto"),
        ])
        let modeAuto = AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "auto", choices: modeOpt.choices)
        let driftChat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
        driftChat.projectSpaceID = project
        driftChat.startupOverrides = ExplicitStartupOverrides(model: "m-two", effort: "e-b", effortTargetModel: "m-two")
        driftChat.becomeReadyForTests(StubConfigClient { id, value in
            switch (id, value) {
            case ("model", "m-two"): [modelTwo, effortOpt, modeOpt]
            case ("effort", "e-b"): [modelTwo, effortB, modeOpt]
            default: [modelOpt, effortB, modeAuto] // model drifted back to m-one!
            }
        })
        driftChat.handle(.configOptions([modelOpt, effortOpt, modeOpt]))
        if case .refused(let why) = await driftChat.waitForStartupOverrides(timeout: .seconds(2)) {
            XCTAssertTrue(why.contains("did not stay on target model"))
        } else {
            XCTFail("Expected final snapshot drift to fail closed")
        }
        XCTAssertNil(driftChat.startupOverrides)
        XCTAssertNil(driftChat.pickedModel)
        XCTAssertNil(driftChat.pickedEffort)
    }

    func testEffortPresentationHoldsAcrossDisjointMissingAndMatchingInitialModelSwitch() async {
        final class HeldSwitchClient: AgentChatClient, @unchecked Sendable {
            let (events, continuation) = AsyncStream<AgentChatEvent>.makeStream()
            let sendsTurnEnded = false
            var calls: [(String, String)] = []
            var onCall: ((String, String) async -> [AgentChatConfigOption])?
            func start() async throws -> AgentChatAgentInfo { .init(name: "stub", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
            func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
            func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
            func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
            func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
                calls.append((id, value))
                return await onCall?(id, value) ?? []
            }
            func cancel() async {}
            func close() async { continuation.finish() }
        }

        let rememberedModelKey = AgentPaneChat.rememberedKey(.claude, "model")
        let rememberedEffortKey = AgentPaneChat.rememberedKey(.claude, "thought")
        let prevModel = AereSettings.shared.defaults.string(forKey: rememberedModelKey)
        let prevEffort = AereSettings.shared.defaults.string(forKey: rememberedEffortKey)
        defer {
            if let prevModel { AereSettings.shared.defaults.set(prevModel, forKey: rememberedModelKey) }
            else { AereSettings.shared.defaults.removeObject(forKey: rememberedModelKey) }
            if let prevEffort { AereSettings.shared.defaults.set(prevEffort, forKey: rememberedEffortKey) }
            else { AereSettings.shared.defaults.removeObject(forKey: rememberedEffortKey) }
            AgentPaneOptionsMemory.clear()
        }

        let targetModel = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-target", choices: [
            .init(value: "m-init", name: "Init"), .init(value: "m-target", name: "Target"),
        ])
        let targetEffortDefault = AgentChatConfigOption(id: "thought", name: "Think", category: "thought_level", currentValue: "medium", choices: [
            .init(value: "medium", name: "Medium"), .init(value: "high", name: "High"),
        ])
        let targetEffortHigh = AgentChatConfigOption(id: "thought", name: "Think", category: "thought_level", currentValue: "high", choices: [
            .init(value: "medium", name: "Medium"), .init(value: "high", name: "High"),
        ])
        let initialModel = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-init", choices: [
            .init(value: "m-init", name: "Init"), .init(value: "m-target", name: "Target"),
        ])
        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let folder = FileManager.default.temporaryDirectory

        let scenarios: [(name: String, initial: [AgentChatConfigOption])] = [
            ("matching", [initialModel, targetEffortHigh]),
            ("disjoint", [initialModel, AgentChatConfigOption(id: "thought", name: "Think", category: "thought_level", currentValue: "low", choices: [.init(value: "low", name: "Low")])]),
            ("missing", [initialModel]),
        ]

        for scenario in scenarios {
            AgentPaneOptionsMemory.clear()
            AgentPaneOptionsMemory.remember([targetModel, targetEffortHigh], for: .claude, asDefaults: true)
            AereSettings.shared.defaults.set("m-target", forKey: rememberedModelKey)
            AereSettings.shared.defaults.set("high", forKey: rememberedEffortKey)

            var modelGate: CheckedContinuation<Void, Never>?
            var effortGate: CheckedContinuation<Void, Never>?
            var seenEffortValues: [String?] = []
            let client = HeldSwitchClient()
            let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: false)
            chat.onChange = { kind in
                if case .options = kind {
                    seenEffortValues.append(chat.otherOptions.first(where: \.isEffort)?.currentValue)
                }
            }
            client.onCall = { id, value in
                if id == "model", value == "m-target" {
                    await withCheckedContinuation { modelGate = $0 }
                    return [targetModel, targetEffortDefault]
                }
                if id == "thought", value == "high" {
                    await withCheckedContinuation { effortGate = $0 }
                    return [targetModel, targetEffortHigh]
                }
                return []
            }
            chat.becomeReadyForTests(client)
            chat.handle(.configOptions(scenario.initial))
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): initial hold")

            let modelStarted = await waitUntil(timeout: 2) { modelGate != nil }
            XCTAssertTrue(modelStarted, "\(scenario.name): model switch started")
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): held during model call")
            modelGate?.resume()

            let effortStarted = await waitUntil(timeout: 2) { effortGate != nil }
            XCTAssertTrue(effortStarted, "\(scenario.name): effort switch started")
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): held after model response")
            effortGate?.resume()

            let settled = await waitUntil(timeout: 2) { client.calls.count == 2 && !chat.showsRememberedOptions }
            XCTAssertTrue(settled, "\(scenario.name): settled")
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): final effort")
            XCTAssertEqual(Set(seenEffortValues), ["high"], "\(scenario.name): never flickered (\(seenEffortValues))")
        }
    }

    func testProjectEffortPresentationHoldsAcrossDisjointAndMissingInitialModelSwitch() async {
        final class HeldSwitchClient: AgentChatClient, @unchecked Sendable {
            let (events, continuation) = AsyncStream<AgentChatEvent>.makeStream()
            let sendsTurnEnded = false
            var calls: [(String, String)] = []
            var onCall: ((String, String) async -> [AgentChatConfigOption])?
            func start() async throws -> AgentChatAgentInfo { .init(name: "stub", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
            func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
            func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
            func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
            func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
                calls.append((id, value))
                return await onCall?(id, value) ?? []
            }
            func cancel() async {}
            func close() async { continuation.finish() }
        }

        let project = UUID()
        defer {
            ProjectModels.pick(nil, for: .thread, .claude, in: project)
            ProjectModels.pickEffort(nil, for: .thread, .claude, model: "m-target", in: project)
            AgentPaneOptionsMemory.clear()
        }

        let initialModel = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-init", choices: [
            .init(value: "m-init", name: "Init"), .init(value: "m-target", name: "Target"),
        ])
        let targetModel = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-target", choices: [
            .init(value: "m-init", name: "Init"), .init(value: "m-target", name: "Target"),
        ])
        let targetEffortDefault = AgentChatConfigOption(id: "thought", name: "Think", category: "thought_level", currentValue: "medium", choices: [
            .init(value: "medium", name: "Medium"), .init(value: "high", name: "High"),
        ])
        let targetEffortHigh = AgentChatConfigOption(id: "thought", name: "Think", category: "thought_level", currentValue: "high", choices: [
            .init(value: "medium", name: "Medium"), .init(value: "high", name: "High"),
        ])
        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let folder = FileManager.default.temporaryDirectory

        let scenarios: [(name: String, initial: [AgentChatConfigOption])] = [
            ("project-disjoint", [initialModel, AgentChatConfigOption(id: "thought", name: "Think", category: "thought_level", currentValue: "low", choices: [.init(value: "low", name: "Low")])]),
            ("project-missing", [initialModel]),
        ]

        for scenario in scenarios {
            AgentPaneOptionsMemory.clear()
            AgentPaneOptionsMemory.remember([targetModel, targetEffortHigh], for: .claude, asDefaults: true)
            ProjectModels.pick("m-target", for: .thread, .claude, in: project)
            ProjectModels.pickEffort("high", for: .thread, .claude, model: "m-target", in: project)

            var modelGate: CheckedContinuation<Void, Never>?
            var effortGate: CheckedContinuation<Void, Never>?
            var seenEffortValues: [String?] = []
            let client = HeldSwitchClient()
            let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(folder), isProjectChat: true)
            chat.projectSpaceID = project
            chat.onChange = { kind in
                if case .options = kind {
                    seenEffortValues.append(chat.otherOptions.first(where: \.isEffort)?.currentValue)
                }
            }
            client.onCall = { id, value in
                if id == "model", value == "m-target" {
                    await withCheckedContinuation { modelGate = $0 }
                    return [targetModel, targetEffortDefault]
                }
                if id == "thought", value == "high" {
                    await withCheckedContinuation { effortGate = $0 }
                    return [targetModel, targetEffortHigh]
                }
                return []
            }
            chat.becomeReadyForTests(client)
            chat.handle(.configOptions(scenario.initial))
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): initial hold")

            let modelStarted = await waitUntil(timeout: 2) { modelGate != nil }
            XCTAssertTrue(modelStarted, "\(scenario.name): model switch started")
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): held during model call")
            modelGate?.resume()

            let effortStarted = await waitUntil(timeout: 2) { effortGate != nil }
            XCTAssertTrue(effortStarted, "\(scenario.name): effort switch started")
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): held after model response")
            effortGate?.resume()

            let settled = await waitUntil(timeout: 2) { client.calls.count == 2 && !chat.showsRememberedOptions }
            XCTAssertTrue(settled, "\(scenario.name): settled")
            XCTAssertEqual(chat.otherOptions.first(where: \.isEffort)?.currentValue, "high", "\(scenario.name): final effort")
            XCTAssertEqual(Set(seenEffortValues), ["high"], "\(scenario.name): never flickered (\(seenEffortValues))")
        }
    }
}
