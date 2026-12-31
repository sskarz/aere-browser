@testable import Aere_Browser
import AereAgentKit
import Foundation
import os
import XCTest

/// (Agents set up their project, 2026-12-29) What an agent may change about its project and when the person is asked, that a yes comes only
/// from the card that shows all of it, that keys go nowhere but the Keychain, and that Undo takes back what the agent did and nothing else.
@MainActor
final class ProjectChangesUnitTests: AereUnitTestCase {
    private var root: URL!
    private var keys: InMemoryProjectToolKeyStore!
    private let model = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "default", choices: [
        .init(value: "default", name: "Default (recommended)", description: "Opus 5.6"),
        .init(value: "opus", name: "Opus 5.6", description: "For complex work"),
        .init(value: "sonnet", name: "Sonnet 5.6", description: "Most efficient for simpler tasks"),
        .init(value: "haiku", name: "Haiku 5.5", description: "Fastest for quick answers"),
    ])

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("changes-unit-\(UUID().uuidString)", isDirectory: true)
        root = folder
        keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = folder.appendingPathComponent("Kits", isDirectory: true)
        ProjectKit.keys = keys
        AgentToolsServices.testHome = folder.appendingPathComponent("Home", isDirectory: true)
        ProjectSkills.trash = { skill in
            let trashed = folder.appendingPathComponent("Trash-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: skill, to: trashed)
            return trashed
        }
        ProjectToolStarter.testCheck = { _, _ in .init(tools: ["track"]) }
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectKit.resetForTests()
                ProjectModels.resetForTests()
                AgentPaneOptionsMemory.clear()
                AgentToolsServices.testHome = nil
            }
            ProjectSkillCopies.erase(folder)
        }
    }

    // MARK: Helpers

    private func makeProject() -> UUID {
        let made = AereProjects.create(name: "Shop", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                       coordinator: .claude, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(made.id) != nil { AereProjects.delete(made.id) } } }
        return made.id
    }

    private func makeChat(in project: UUID) -> AgentPaneChat {
        let chat = AgentPaneChat(choice: AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
                                 workplace: .sameFolder(FileManager.default.temporaryDirectory))
        chat.projectSpaceID = project
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    private func parcels(_ names: [String] = [], run: String = "https://parcels.example.com/mcp") -> AgentProjectChange {
        AgentProjectChange(project: "Shop", tool: .init(name: "Parcels", target: run, isProgram: !run.hasPrefix("https"), keys: names))
    }

    private var notes: AgentProjectChange {
        AgentProjectChange(project: "Shop", skill: .init(name: "release-notes", summary: "Use it to write \"what's new\".", text: "Short lines.\n"))
    }

    private func make(_ change: AgentProjectChange, _ typed: [String: String] = [:], in project: UUID) async throws -> ProjectChanges.Record {
        try await ProjectChanges.make(change, keys: typed, by: "Claude Code", in: project).get().record
    }

    private func why(_ change: AgentProjectChange, in project: UUID) async -> String? {
        if case .failure(let failure) = await ProjectChanges.make(change, by: "Claude Code", in: project) { failure.why } else { nil }
    }

    private func setup(_ chat: AgentPaneChat, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        let answer = await ProjectMCPTools.setup(from: chat, in: try XCTUnwrap(chat.projectSpaceID), arguments)
        let text = ((answer["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        return (text, answer["isError"] as? Bool ?? false)
    }

    private func lines(_ chat: AgentPaneChat) -> [String] {
        chat.entries.compactMap { if case .card(let card) = $0.kind, case .projectChange(_, _, let words, _) = card.kind { words } else { nil } }
    }

    // MARK: Who is asked

    func testToolsAlwaysAsk() {
        let project = makeProject()
        XCTAssertEqual(ProjectChanges.rule(in: project), .ask, "from the start")
        XCTAssertTrue(ProjectChanges.asks(notes, in: project))
        XCTAssertTrue(ProjectChanges.setRule(.alone, in: project))
        XCTAssertFalse(ProjectChanges.asks(notes, in: project))
        XCTAssertTrue(ProjectChanges.asks(parcels(), in: project), "Aere itself would talk to that address")
        XCTAssertTrue(ProjectChanges.asks(parcels(run: "npx -y parcels-mcp"), in: project), "it would run outside the agent's own sandbox")
        for text in ["!`git status`", "```!\ngit status\n```", "!$9`git status`", "```$9!\ngit status\n```", "```${CLAUDE_SKILL_DIR}!\ngit status\n```", "!$ARGUMENTS", "!`\u{301};git status`"] {
            let skill = AgentProjectChange(project: "Shop", skill: .init(name: "x", summary: "y", text: text))
            XCTAssertTrue(ProjectChanges.asks(skill, in: project), "Claude Code runs that as it reads the skill")
        }
        for summary in ["y --- !`git status`", "y --- ```! git status ```"] {
            let skill = AgentProjectChange(project: "Shop", skill: .init(name: "x", summary: summary, text: "Do it."))
            XCTAssertTrue(ProjectChanges.asks(skill, in: project), "its summary can hold a command too")
        }
        XCTAssertEqual(ProjectChanges.file(of: .init(name: "x", summary: "y ----- z", text: "Do it.")), "---\nname: x\ndescription: \"y -- z\"\n---\n\nDo it.\n", "only the last line of the head ends it")
        for text in ["Track them!", "Run `git status` first.", "```sh\necho $HOME\n```", "Never run `rm`! It costs $5.", "#!/bin/sh\n[ ! -f \"$HOME/x\" ]"] {
            let skill = AgentProjectChange(project: "Shop", skill: .init(name: "x", summary: "y", text: text))
            XCTAssertFalse(ProjectChanges.asks(skill, in: project), text)
        }
        XCTAssertEqual(ProjectChanges.rule(in: makeProject()), .ask, "another project keeps its own")
    }

    func testAfterAFewInARowItAsksAgain() {
        let project = makeProject()
        ProjectChanges.setRule(.alone, in: project)
        for _ in 0..<ProjectChanges.maxAlone {
            XCTAssertFalse(ProjectChanges.asks(notes, in: project))
            ProjectChanges.madeAlone(in: project)
        }
        XCTAssertTrue(ProjectChanges.asks(notes, in: project), "an agent could go on for ever")
        ProjectMessageGuard.personWrote(in: project)
        XCTAssertFalse(ProjectChanges.asks(notes, in: project))
    }

    /// "Never" must not turn into "Ask me" because one change can't be read.
    func testAChangeFromANewerAereTakesNothingWithIt() async throws {
        let project = makeProject(), file = ProjectKit.folder(for: project).appendingPathComponent("changes.json")
        _ = try await make(notes, in: project)
        ProjectChanges.setRule(.never, in: project)
        var all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        all["records"] = [["id": 7]] + (try XCTUnwrap(all["records"] as? [[String: Any]]))
        try JSONSerialization.data(withJSONObject: all).write(to: file)
        XCTAssertEqual(ProjectChanges.rule(in: project), .never)
        XCTAssertEqual(ProjectChanges.listed(in: project).map(\.title), ["release-notes, a skill"])
        try Data(#"{"rule":"never"}"#.utf8).write(to: file)
        XCTAssertEqual(ProjectChanges.rule(in: project), .never)
    }

    // MARK: Make, Undo, Put back

    func testAToolComesGoesAndComesBackWithItsKey() async throws {
        let project = makeProject()
        let record = try await make(parcels(["X-Parcels-Key"]), ["X-Parcels-Key": "s3cret-value"], in: project)
        let tool = try XCTUnwrap(ProjectKit.tools(in: project).first)
        XCTAssertEqual([tool.name, tool.target], ["Parcels", "https://parcels.example.com/mcp"])
        XCTAssertEqual(tool.toolCount, 1)
        var saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"])
        let file = ProjectKit.folder(for: project).appendingPathComponent("changes.json")
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("s3cret"), "a key is only in the Keychain")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)

        var problem = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, [:], "its key goes with it")
        XCTAssertEqual(ProjectChanges.listed(in: project).map(\.isUndone), [true])

        problem = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id])
        saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"])
    }

    func testPutBackAfterAereWasStartedAgainAsksForTheKeyAnew() async throws {
        let project = makeProject()
        let record = try await make(parcels(["X-Parcels-Key"]), ["X-Parcels-Key": "s3cret-value"], in: project)
        _ = await ProjectChanges.setUndone(true, record.id, in: project)
        ProjectChanges.resetForTests()
        let left = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertEqual(left, "Parcels is back, but off: type its key again in the project’s settings on your Mac.")
        XCTAssertEqual(ProjectChanges.listed(in: project).map(\.isUndone), [false], "it is back all the same")
        let tool = try XCTUnwrap(ProjectKit.tools(in: project).first)
        XCTAssertFalse(tool.isOn, "without its key it can't work")
        let row = ProjectContextView.ToolItem(tool)
        XCTAssertEqual(row.line, "Type its key again: X-Parcels-Key")
        XCTAssertTrue(row.hasProblem)
        let card = ProjectToolCard(editing: tool)
        XCTAssertEqual(card.keyRows.map(\.draft), [.init(name: "X-Parcels-Key", value: "")], "only the key is left to type")
        var mine = tool
        mine.keyNames = ["X-Mine"]
        _ = await ProjectKit.save(mine, keys: ["X-Mine": "x"], in: project)
        let refused = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertEqual(refused?.contains("changed since"), true, "a key of the person's own is their change")
        _ = await ProjectKit.save(tool, keys: [:], in: project)
        let again = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(again, "Undo finds the one that Put back made")
        XCTAssertEqual(ProjectKit.tools(in: project), [])
    }

    func testPutBackThatCouldntBeDoneKeepsTheKeyForTheNextTry() async throws {
        let project = makeProject()
        let record = try await make(parcels(["X-Parcels-Key"]), ["X-Parcels-Key": "s3cret-value"], in: project)
        _ = await ProjectChanges.setUndone(true, record.id, in: project)
        let other = ProjectTool(name: "Parcels", target: "https://other.example.com/mcp")
        _ = await ProjectKit.save(other, keys: [:], in: project)
        var problem = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertEqual(problem, "This project already has a tool called Parcels.")
        _ = ProjectKit.remove(other.id, in: project)
        problem = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertNil(problem)
        let tool = try XCTUnwrap(ProjectKit.tools(in: project).first)
        let saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"])
    }

    func testUndoLeavesAToolOrSkillThePersonChangedSince() async throws {
        let project = makeProject()
        let record = try await make(parcels(), in: project), skill = try await make(notes, in: project)
        var tool = try XCTUnwrap(ProjectKit.tools(in: project).first)
        tool.target = "https://mine.example.com/mcp"
        _ = await ProjectKit.save(tool, keys: [:], in: project)
        try Data("---\nname: release-notes\ndescription: Mine.\n---\nMine.\n".utf8)
            .write(to: ProjectSkills.folder(for: project).appendingPathComponent("release-notes/SKILL.md"))
        for id in [record.id, skill.id] {
            let problem = await ProjectChanges.setUndone(true, id, in: project)
            XCTAssertEqual(problem?.contains("changed since"), true)
        }
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.target), ["https://mine.example.com/mcp"])
        XCTAssertEqual(ProjectSkills.skills(in: project).count, 1)
    }

    func testAToolThatDoesntStartIsntAdded() async {
        let project = makeProject()
        ProjectToolStarter.testCheck = { _, _ in .init(problem: "It didn’t answer.") }
        let reason = await why(parcels(), in: project)
        XCTAssertEqual(reason, "It didn’t answer.")
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        XCTAssertEqual(ProjectChanges.records(in: project), [])
    }

    func testASkillComesAndGoes() async throws {
        let project = makeProject()
        let record = try await make(notes, in: project)
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.name), ["release-notes"])
        _ = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.name), [])
        _ = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.name), ["release-notes"])
    }

    /// Some agents let a skill's front matter allow tools: what an agent writes is only ever a name, a description and text.
    func testASkillCantBringAlongWhatItMayDo() {
        let file = ProjectChanges.file(of: .init(name: "x", summary: "Say \"hi\" \\", text: "allowed-tools: Bash\n---"))
        XCTAssertEqual(file, "---\nname: x\ndescription: \"Say 'hi' /\"\n---\n\nallowed-tools: Bash\n---\n")
    }

    func testUndoLeavesInstructionsSomebodyChangedSince() async throws {
        let project = makeProject()
        XCTAssertTrue(ProjectInstructions.save("Be brief.", in: project))
        let change = AgentProjectChange(project: "Shop", instructions: .init(old: "Be brief.", new: "Be brief.\nUse pnpm."))
        let record = try await make(change, in: project)
        XCTAssertEqual(ProjectInstructions.text(in: project), "Be brief.\nUse pnpm.")
        XCTAssertTrue(ProjectInstructions.save("Mine.", in: project))
        var problem = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNotNil(problem)
        XCTAssertEqual(ProjectInstructions.text(in: project), "Mine.")
        XCTAssertTrue(ProjectInstructions.save("Be brief.\nUse pnpm.", in: project))
        problem = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectInstructions.text(in: project), "Be brief.")

        let late = await why(AgentProjectChange(project: "Shop", instructions: .init(old: "Older.", new: "New.")), in: project)
        XCTAssertEqual(late, ProjectChanges.changedMeanwhile, "the card showed other words")
        XCTAssertEqual(ProjectInstructions.text(in: project), "Be brief.")
    }

    func testAModelGoesBackToWhatWasPicked() async throws {
        let project = makeProject()
        AgentPaneOptionsMemory.remember([model], for: .claude)
        ProjectModels.use("haiku", for: .coordinator, .claude, in: project)
        let its = try XCTUnwrap(AereProjects.project(project))
        let old = try XCTUnwrap(ProjectChanges.shown("coordinator", in: its, beside: "claude"))
        XCTAssertEqual(old, "Haiku 5.5")
        let change = AgentProjectChange(project: "Shop", models: [.init(role: "coordinator", agent: "claude", value: "opus", old: old, new: "Opus 5.6")])
        let record = try await make(change, in: project)
        XCTAssertEqual(ProjectModels.picked(.coordinator, .claude, in: project), "opus")
        ProjectModels.use("sonnet", for: .coordinator, .claude, in: project)
        var problem = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNotNil(problem, "the person picked another since")
        XCTAssertEqual(ProjectModels.picked(.coordinator, .claude, in: project), "sonnet")
        ProjectModels.use("opus", for: .coordinator, .claude, in: project)
        problem = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(problem)
        XCTAssertEqual(ProjectModels.picked(.coordinator, .claude, in: project), "haiku")
    }

    func testADeletedProjectsFolderDoesntComeBack() async throws {
        let project = makeProject()
        AereProjects.delete(project)
        XCTAssertFalse(ProjectChanges.setRule(.alone, in: project))
        let reason = await why(notes, in: project)
        XCTAssertEqual(reason, ProjectChanges.gone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProjectKit.folder(for: project).appendingPathComponent("changes.json").path))
    }

    // MARK: The tool and the card

    func testOnlyTheCardThatShowsItAllCanSayYes() async throws {
        let project = makeProject(), chat = makeChat(in: project)
        let answer = try await setup(chat, ["kind": "tool", "with": ["name": "Parcels", "run": "https://parcels.example.com/mcp", "keys": ["X-Parcels-Key"]]])
        XCTAssertFalse(answer.isError, answer.text)
        let request = try XCTUnwrap(chat.pendingPermission)
        XCTAssertEqual(request.question?.text, "Add Parcels to Shop?")
        XCTAssertEqual(request.question?.change?.keys, ["X-Parcels-Key"])
        chat.answerPermission(requestID: request.id, optionID: "choice.0")
        XCTAssertEqual(chat.pendingPermission?.id, request.id, "a row, a key or another device's plain answer is no yes")
        XCTAssertEqual(chat.approveChange(requestID: request.id, keys: [:]), "Paste the key for X-Parcels-Key.")
        XCTAssertEqual(chat.approveChange(requestID: request.id, keys: ["X-Parcels-Key": ""]), "Paste the key for X-Parcels-Key.")
        XCTAssertNotNil(chat.pendingPermission, "the card stays")

        XCTAssertNil(chat.approveChange(requestID: request.id, keys: ["X-Parcels-Key": "s3cret-value"]))
        XCTAssertNil(chat.pendingPermission)
        XCTAssertEqual(lines(chat), ["Adding Parcels to Shop…"])
        XCTAssertNotNil(chat.approveChange(requestID: request.id, keys: ["X-Parcels-Key": "s3cret-value"]), "once")
        let isDone = await waitUntil { self.lines(chat) == ["Parcels added to Shop"] }
        XCTAssertTrue(isDone, "\(lines(chat))")
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.name), ["Parcels"])
        XCTAssertFalse("\(chat.entries) \(chat.queuedMessages)".contains("s3cret"), "what is typed there never enters the chat")

        let record = try XCTUnwrap(ProjectChanges.records(in: project).first)
        let problem = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(problem)
        // (A unit test's chat is in no window, so it is told here.)
        ProjectChanges.show(try XCTUnwrap(ProjectChanges.record(record.id, in: project)), in: project, chats: [chat])
        XCTAssertEqual(lines(chat), ["Parcels removed"])
    }

    func testANoChangesNothing() async throws {
        let project = makeProject(), chat = makeChat(in: project)
        _ = try await setup(chat, ["kind": "instructions", "with": ["text": "Use pnpm."]])
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        XCTAssertNil(chat.pendingPermission)
        XCTAssertEqual(ProjectInstructions.text(in: project), "")
        XCTAssertEqual(lines(chat), [])
    }

    func testByThemselvesIsMadeAtOnceAndNeverIsRefused() async throws {
        let project = makeProject(), chat = makeChat(in: project)
        ProjectChanges.setRule(.alone, in: project)
        let made = try await setup(chat, ["kind": "instructions", "with": ["text": "Use pnpm."]])
        XCTAssertFalse(made.isError, made.text)
        XCTAssertNil(chat.pendingPermission)
        let isDone = await waitUntil { self.lines(chat) == ["Shop changed"] }
        XCTAssertTrue(isDone, "\(lines(chat))")
        XCTAssertEqual(ProjectInstructions.text(in: project), "Use pnpm.")
        XCTAssertEqual(ProjectChanges.listed(in: project).map(\.title), ["Instructions"])
        _ = try await setup(chat, ["kind": "tool", "with": ["name": "Local", "run": "npx -y local-mcp"]])
        XCTAssertNotNil(chat.pendingPermission, "a program asks all the same")

        XCTAssertTrue(ProjectMCPTools.names(of: chat).contains(ProjectMCPTools.setupTool))
        ProjectChanges.setRule(.never, in: project)
        XCTAssertFalse(ProjectMCPTools.names(of: chat).contains(ProjectMCPTools.setupTool), "a chat that starts now doesn't carry it")
        let refused = try await setup(chat, ["kind": "instructions", "with": ["text": "Other."]])
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(ProjectInstructions.text(in: project), "Use pnpm.")
        let seen = try await setup(chat, [:])
        XCTAssertFalse(seen.isError, "it may still see what is there")
    }

    /// The definition doesn't say them, so the answers do.
    func testItsAnswersSayWhatEachKindTakes() async throws {
        let project = makeProject(), chat = makeChat(in: project)
        let all = try await setup(chat, [:])
        for kind in ProjectMCPTools.setupKinds { XCTAssertTrue(all.text.contains("for \(kind): "), all.text) }
        let one = try await setup(chat, ["kind": "skill", "with": ["title": "Notes"]])
        XCTAssertTrue(one.isError)
        XCTAssertEqual(one.text, "`with` takes, for skill: name, description, text.")
        let asText = try await setup(chat, ["kind": "instructions", "with": #"{"text": "Use pnpm."}"#])
        XCTAssertFalse(asText.isError, asText.text)
        XCTAssertEqual(asText.text, "Asked. Their answer comes as your next message.")
    }

    func testTheToolRefusesWhatTheCardCantShowOrAereCantDo() async throws {
        let project = makeProject(), chat = makeChat(in: project)
        for arguments: [String: Any] in [
            ["kind": "tool", "with": ["name": "A", "run": "https://a.example.com", "text": "Both."]],
            ["kind": "plugin", "with": ["name": "A"]],
            ["kind": "tool"],
            ["with": ["name": "A", "run": "https://a.example.com"]],
            ["kind": "tool", "with": ["name": "A", "run": "http://a.example.com"]],
            ["kind": "tool", "with": ["name": "A", "run": "npx a", "keys": ["PATH"]]],
            ["kind": "tool", "with": "npx a"],
            ["kind": "skill", "with": ["name": "Release Notes", "description": "x", "text": "y"]],
            ["kind": "skill", "with": ["name": "aere-projects", "description": "x", "text": "y"]],
            ["kind": "skill", "with": ["name": "notes", "description": "two\nlines", "text": "y"]],
            ["kind": "skill", "with": ["name": "notes", "description": "x", "text": String(repeating: "y", count: AgentProjectChange.maxSkillCharacters + 1)]],
            ["kind": "skill", "with": ["name": "notes", "description": "x", "text": "shown\u{202E}hidden"]],
            ["kind": "instructions", "with": ["text": "tag\u{E0041}"]],
            ["kind": "instructions", "with": ["text": String(repeating: "y", count: ProjectInstructions.maxLength + 1)]],
            ["kind": "models", "with": ["threads_agent": "nobody"]],
        ] {
            let answer = try await setup(chat, arguments)
            XCTAssertTrue(answer.isError, "\(arguments)")
        }
        XCTAssertNil(chat.pendingPermission)
        let same = try await setup(chat, ["kind": "instructions", "with": ["text": " "]])
        XCTAssertEqual(same.text, "That is how it is already. Nothing was changed.")

        _ = try await setup(chat, ["kind": "instructions", "with": ["text": "Use pnpm."]])
        let twice = try await setup(chat, ["kind": "instructions", "with": ["text": "Use pnpm."]])
        XCTAssertTrue(twice.isError, "it waits already")
    }

    func testModelsArePickedByNameAndOnlyFromWhatTheAgentOffers() async throws {
        let project = makeProject(), chat = makeChat(in: project)
        AgentPaneOptionsMemory.remember([model], for: .claude)
        let unknown = try await setup(chat, ["kind": "models", "with": ["coordinator": "GPT-6"]])
        XCTAssertTrue(unknown.isError)
        XCTAssertTrue(unknown.text.contains("Haiku 5.5"), unknown.text)
        _ = try await setup(chat, ["kind": "models", "with": ["coordinator": "haiku 5.5"]])
        let change = try XCTUnwrap(chat.pendingPermission?.question?.change)
        XCTAssertEqual(change.models?.map(\.value), ["haiku"])
        XCTAssertEqual(change.models?.first?.new, "Haiku 5.5")
        _ = try await setup(chat, ["kind": "instructions", "with": ["text": "Use pnpm.", "coordinator": "haiku 5.5"]])
        let both = try XCTUnwrap(chat.permissionQueue.last?.question?.change)
        XCTAssertEqual(both.instructions?.new, "Use pnpm.")
        XCTAssertEqual(both.models?.map(\.value), ["haiku"], "both on one card")
    }

    /// A command may hold a key the person put there.
    func testWhatIsThereIsToldWithoutCommands() async throws {
        let project = makeProject(), chat = makeChat(in: project)
        let tool = ProjectTool(name: "Discord", target: "npx -y mcp-discord --token abc123")
        let problem = await ProjectKit.save(tool, keys: [:], in: project)
        XCTAssertNil(problem)
        var broken = tool
        broken.problem = "invalid token abc123"
        _ = await ProjectKit.save(broken, keys: [:], in: project)
        let answer = try await setup(chat, [:])
        XCTAssertTrue(answer.text.contains("Tools: Discord (doesn't work)"), answer.text)
        XCTAssertFalse(answer.text.contains("abc123"))
    }

    func testUndoAndPutBackCompensateOnHistorySaveFailure() async throws {
        let project = makeProject()
        let record = try await make(parcels(["X-Parcels-Key"]), ["X-Parcels-Key": "s3cret-value"], in: project)
        let tool = try XCTUnwrap(ProjectKit.tools(in: project).first)

        // Inject a failure confined to saving changes.json after tool removal runs.
        ProjectChanges.failHistoryWriteForTests = true
        let undoFailure = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertEqual(undoFailure, ProjectKit.saveFailure)
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, false, "history record stays active")
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id], "tool is compensated back into ProjectKit")
        var saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"], "tool key is compensated back into Keychain")

        // Simulate relaunch before retry: both stores remain coherent.
        ProjectChanges.resetForTests()
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id])
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, false)

        // Retry Undo once history writes work again.
        let undoOK = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(undoOK)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, [:])
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, true)

        // Also verify Put Back compensates cleanly when history save fails, keeping keys for retry.
        ProjectChanges.failHistoryWriteForTests = true
        let putBackFailure = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertEqual(putBackFailure, ProjectKit.saveFailure)
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, true)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, [:])

        ProjectChanges.failHistoryWriteForTests = false
        let putBackOK = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertNil(putBackOK)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id])
        saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"])
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, false)
    }

    func testUndoHistoryFailurePlusKeyRestoreFailureRetainsKeysForRetry() async throws {
        let project = makeProject()
        let record = try await make(parcels(["X-Parcels-Key"]), ["X-Parcels-Key": "s3cret-value"], in: project)
        let tool = try XCTUnwrap(ProjectKit.tools(in: project).first)

        // Inject a failure confined to saving changes.json after takeKeys removes the key, and fail the Keychain
        // write during compensation so giveBackKeys returns unrestored keys.
        ProjectChanges.failHistoryWriteForTests = true
        ProjectChanges.onHistoryWriteFailureForTests = { [keys] in
            keys?.fails.withLock { $0 = true }
        }
        let bothFailed = await ProjectChanges.setUndone(true, record.id, in: project)
        ProjectChanges.onHistoryWriteFailureForTests = nil
        XCTAssertEqual(bothFailed, "\(ProjectKit.saveFailure) Undo couldn’t restore everything either.")
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, false, "record remains active")
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id], "tool was put back")

        // Confirm the Keychain genuinely lacks the key after the failed compensation.
        keys.fails.withLock { $0 = false }
        var saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, [:], "key was removed by takeKeys and failed to save back during compensation")

        // Once the Keychain recovers (even if history write still fails), retrying Undo restores the retained key.
        let historyStillFailed = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertEqual(historyStillFailed, ProjectKit.saveFailure)
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, false)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id])
        saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"], "retained key must survive failed restoration and be written back on retry")

        // Now history writes succeed: Undo and Put Back both preserve the full key state.
        ProjectChanges.failHistoryWriteForTests = false
        let finalUndo = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(finalUndo)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        let finalPutBack = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertNil(finalPutBack)
        saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"])
    }

    func testPutBackWithFailingKeyWriteRetainsKeysAndRecoversOnRetry() async throws {
        let project = makeProject()
        let record = try await make(parcels(["X-Parcels-Key"]), ["X-Parcels-Key": "s3cret-value"], in: project)
        let tool = try XCTUnwrap(ProjectKit.tools(in: project).first)

        // Failed Undo compensation leaves retained key in memory and tool restored without its key.
        ProjectChanges.failHistoryWriteForTests = true
        ProjectChanges.onHistoryWriteFailureForTests = { [keys] in
            keys?.fails.withLock { $0 = true }
        }
        let bothFailed = await ProjectChanges.setUndone(true, record.id, in: project)
        ProjectChanges.onHistoryWriteFailureForTests = nil
        XCTAssertEqual(bothFailed, "\(ProjectKit.saveFailure) Undo couldn’t restore everything either.")

        // History writes recover while Keychain writes STAY failing across Undo retry -> Put Back.
        ProjectChanges.failHistoryWriteForTests = false
        let undoOK = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(undoOK)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, true)

        let putBackFailed = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertEqual(putBackFailed, ProjectKit.keyFailure)
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, true, "history record stays undone on key restore failure")
        XCTAssertEqual(ProjectKit.tools(in: project), [], "tool is rolled back instead of left active without keys")

        // Once the Keychain recovers, retrying Put Back restores both the tool and its retained key.
        keys.fails.withLock { $0 = false }
        let putBackOK = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertNil(putBackOK)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id])
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, false)
        let saved = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(saved, ["X-Parcels-Key": "s3cret-value"])
    }

    func testPutBackRollbackWriteFailureAllowsRetryAndRestoresKeys() async throws {
        let project = makeProject()
        let record = try await make(parcels(["X-Parcels-Key"]), ["X-Parcels-Key": "s3cret-value"], in: project)
        let tool = try XCTUnwrap(ProjectKit.tools(in: project).first)

        // Complete Undo cleanly so the tool is gone and its key is held in memory.
        let undoOK = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(undoOK)
        XCTAssertEqual(ProjectKit.tools(in: project), [])

        // Inject BOTH a Keychain write failure AND a failure on the compensating tool removal write.
        var toolWrites = 0
        keys.fails.withLock { $0 = true }
        ProjectKit.shouldFailWriteForTests = {
            toolWrites += 1
            // Call 1: ProjectKit.putBack succeeds. Call 2: compensating ProjectKit.remove fails.
            return toolWrites >= 2
        }
        let putBackFailed = await ProjectChanges.setUndone(false, record.id, in: project)
        ProjectKit.shouldFailWriteForTests = nil
        XCTAssertEqual(putBackFailed, ProjectKit.keyFailure)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id], "tool stayed in store after failed rollback write")
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, true, "history record stays undone")

        // Confirm the key is genuinely missing from the Keychain before retry.
        keys.fails.withLock { $0 = false }
        let beforeRetry = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(beforeRetry, [:])

        // Retrying Put Back must recognize the partially restored tool (no duplicate-name error),
        // restore its retained keys, and commit the active history record.
        let retryOK = await ProjectChanges.setUndone(false, record.id, in: project)
        XCTAssertNil(retryOK)
        XCTAssertEqual(ProjectKit.tools(in: project).map(\.id), [tool.id])
        XCTAssertEqual(ProjectChanges.record(record.id, in: project)?.isUndone, false)
        let afterRetry = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(afterRetry, ["X-Parcels-Key": "s3cret-value"])

        // A subsequent Undo still removes the tool and its restored key cleanly.
        let undoAgain = await ProjectChanges.setUndone(true, record.id, in: project)
        XCTAssertNil(undoAgain)
        XCTAssertEqual(ProjectKit.tools(in: project), [])
        let afterUndo = await keys.keys(of: tool.id, project: project, part: .keys)
        XCTAssertEqual(afterUndo, [:])
    }
}
