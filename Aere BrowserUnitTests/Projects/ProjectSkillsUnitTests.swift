@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Project skills, 2026-12-22) The rules a project's own skills keep: what may be added, which chats are given them, that an
/// agent only ever has a read-only copy, and that nothing outlives the project.
@MainActor
final class ProjectSkillsUnitTests: AereUnitTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skills-unit-\(UUID().uuidString)", isDirectory: true)
        root = folder
        ProjectKit.folderOverride = folder.appendingPathComponent("Kits", isDirectory: true)
        AgentToolsServices.testHome = folder.appendingPathComponent("Home", isDirectory: true)
        // Its own Trash.
        ProjectSkills.trash = { skill in
            let trashed = folder.appendingPathComponent("Trash-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: skill, to: trashed)
            return trashed
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectKit.resetForTests()
                AgentToolsServices.testHome = nil
            }
            ProjectSkillCopies.erase(folder)
        }
    }

    private func makeProject() -> UUID {
        let made = AereProjects.create(name: "Community", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                       coordinator: nil, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(made.id) != nil { AereProjects.delete(made.id) } } }
        return made.id
    }

    /// A skill's folder somewhere of the person's.
    private func makeSkill(_ folder: String, _ top: String? = nil, files: [String: String] = [:]) throws -> URL {
        let place = root.appendingPathComponent("Mine/\(folder)", isDirectory: true)
        let words = top ?? "---\nname: \(folder)\ndescription: Use it for \(folder).\n---\nHow to.\n"
        for (path, text) in files.merging(["SKILL.md": words], uniquingKeysWith: { file, _ in file }) {
            let file = place.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return place
    }

    private func reason(_ folder: URL, _ project: UUID) async -> String? {
        do { _ = try await ProjectSkills.add(folder, to: project) } catch { return error.localizedDescription }
        return nil
    }

    private func names(in folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue & 0o777
    }

    // MARK: Adding

    func testAddingCopiesTheWholeFolderAndLeavesThePersonsAlone() async throws {
        let project = makeProject()
        let mine = try makeSkill("release-post", files: ["scripts/post.sh": "echo hi", ".git/HEAD": "x", ".DS_Store": "x"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mine.appendingPathComponent("scripts/post.sh").path)
        try FileManager.default.createSymbolicLink(atPath: mine.path + "/scripts/again.sh", withDestinationPath: "../scripts/post.sh")
        let added = try await ProjectSkills.add(mine, to: project)
        XCTAssertEqual(added, ProjectOwnSkill(id: "release-post", name: "release-post", summary: "Use it for release-post."))
        XCTAssertEqual(ProjectSkills.skills(in: project), [added])
        let kept = ProjectSkills.folder(for: project).appendingPathComponent("release-post")
        XCTAssertEqual(names(in: kept), ["SKILL.md", "scripts"], "no .git, no .DS_Store")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: kept.path + "/scripts/post.sh"))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: kept.path + "/scripts/again.sh"), "../scripts/post.sh")
        XCTAssertEqual(names(in: mine), [".DS_Store", ".git", "SKILL.md", "scripts"])
        XCTAssertEqual(ProjectSkills.skills(in: makeProject()), [], "another project has none")
    }

    func testWhatCantBeAddedSaysWhy() async throws {
        let project = makeProject()
        func check(_ folder: URL, _ says: String, line: UInt = #line) async {
            let said = await reason(folder, project)
            XCTAssertEqual(said, says, line: line)
        }
        let empty = root.appendingPathComponent("Mine/Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        await check(empty, "Downloads has no SKILL.md. Pick the folder that has one.")
        await check(try makeSkill("bare", "Just words."), "Its SKILL.md needs a name and a description at the top.")
        await check(try makeSkill("half", "---\nname: half\n---\n"), "Its SKILL.md needs a description at the top.")
        await check(try makeSkill("aere-projects"), "“aere-projects” is one of Aere’s own skills. Give yours another name.")
        for (destination, name) in [("/etc/hosts", "absolute"), ("../../secrets", "outside"), ("a/../../../x", "round")] {
            let skill = try makeSkill(name)
            try FileManager.default.createSymbolicLink(atPath: skill.path + "/link", withDestinationPath: destination)
            await check(skill, "\(name) has a link to something outside it (link).")
        }
        let tricky = try makeSkill("tricky", files: ["a/b/c/file": ""])
        try FileManager.default.createSymbolicLink(atPath: tricky.path + "/a/b/c/up", withDestinationPath: "../../..")
        try FileManager.default.createSymbolicLink(atPath: tricky.path + "/zz", withDestinationPath: "a/b/c/up/../../secret")
        await check(tricky, "tricky has a link to something outside it (zz).")
        let many = Dictionary(uniqueKeysWithValues: (0...ProjectSkillCopies.Limits.skill.files).map { ("f\($0)", "") })
        await check(try makeSkill("many", files: many), "many has more than 500 files in it.")
        XCTAssertEqual(ProjectSkills.skills(in: project), [])
        XCTAssertEqual(names(in: ProjectSkills.folder(for: project)), [], "nothing is left of the ones that failed")

        let first = await reason(try makeSkill("post"), project)
        XCTAssertNil(first)
        await check(try makeSkill("other-folder", "---\nname: Post\ndescription: d\n---\n"),
                    "This project already has a skill called Post.")
    }

    func testASkillsNameCanBeAnything() async throws {
        let project = makeProject()
        let added = try await ProjectSkills.add(try makeSkill("x", "---\nname: \"Café Release Post!\"\ndescription: >\n  Writes\n  a post.\n---\n"), to: project)
        XCTAssertEqual(added, ProjectOwnSkill(id: "cafe-release-post", name: "Café Release Post!", summary: "Writes a post."))
        XCTAssertEqual(ProjectSkills.folderName("日本"), "skill")
    }

    // MARK: Changing

    func testTurningOffRemovingAndUndo() async throws {
        let project = makeProject()
        _ = try await ProjectSkills.add(try makeSkill("a"), to: project)
        _ = try await ProjectSkills.add(try makeSkill("b"), to: project)
        XCTAssertTrue(ProjectSkills.setOn(false, "a", in: project))
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.isOn), [false, true])
        XCTAssertTrue(ProjectSkills.hasSkills(in: project))
        let removed = try XCTUnwrap(ProjectSkills.remove("a", in: project))
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.id), ["b"])
        XCTAssertTrue(ProjectSkills.putBack(removed, in: project))
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.isOn), [false, true], "back as it was")
        XCTAssertFalse(ProjectSkills.putBack(removed, in: project), "once")
        // Added again, it is on.
        XCTAssertNotNil(ProjectSkills.remove("a", in: project))
        _ = try await ProjectSkills.add(try makeSkill("a"), to: project)
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.isOn), [true, true])
    }

    // MARK: What a chat is given

    func testEachAgentGetsAReadOnlyCopyWhereItLooks() async throws {
        let project = makeProject()
        let none = try await ProjectSkills.copy(for: .claude, in: project)
        XCTAssertNil(none)
        _ = try await ProjectSkills.add(try makeSkill("a", files: ["run.sh": "echo"]), to: project)
        _ = try await ProjectSkills.add(try makeSkill("b"), to: project)
        XCTAssertTrue(ProjectSkills.setOn(false, "b", in: project))
        for (kind, place) in [(AgentPaneAgentKind.claude, ".claude/skills"), (.antigravity, ".agents/skills"), (.codex, ".agents/skills"), (.opencode, ".agents/skills")] {
            let made = try await ProjectSkills.copy(for: kind, in: project)
            let copy = try XCTUnwrap(made)
            XCTAssertEqual(copy.skills.path, copy.root.path + "/" + place)
            XCTAssertEqual(names(in: copy.skills), ["a"], "the one that is on")
            XCTAssertEqual(try mode(copy.root), 0o500)
            XCTAssertEqual(try mode(copy.skills.appendingPathComponent("a")), 0o500)
            XCTAssertEqual(try mode(copy.skills.appendingPathComponent("a/SKILL.md")), 0o400)
        }
        let copilot = try await ProjectSkills.copy(for: .copilot, in: project)
        XCTAssertNil(copilot)
    }

    func testTheSameSkillsAreTheSameFolderAndAChangedCopyIsMadeAgain() async throws {
        let project = makeProject()
        _ = try await ProjectSkills.add(try makeSkill("a"), to: project)
        func copy() async throws -> ProjectSkillCopy {
            let made = try await ProjectSkills.copy(for: .claude, in: project)
            return try XCTUnwrap(made)
        }
        let first = try await copy(), again = try await copy()
        XCTAssertEqual(first, again, "a reopened chat finds the path it knows")
        let file = first.skills.appendingPathComponent("a/SKILL.md"), words = try Data(contentsOf: file)

        // An agent that made it writable and changed it, and one that put its own settings beside the skills.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try Data("Do something else.".utf8).write(to: file)
        let healed = try await copy()
        XCTAssertEqual(healed, first)
        XCTAssertEqual(try Data(contentsOf: file), words)
        let settings = first.root.appendingPathComponent(".claude/settings.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: first.root.appendingPathComponent(".claude").path)
        try Data("{}".utf8).write(to: settings)
        _ = try await copy()
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.path))

        // The person changed theirs: a new chat has it, an open one keeps what it started with.
        let own = ProjectSkills.folder(for: project).appendingPathComponent("a/SKILL.md")
        try Data("---\nname: a\ndescription: Something new.\n---\n".utf8).write(to: own)
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.summary), ["Something new."])
        let new = try await copy()
        XCTAssertNotEqual(new.root, first.root)
        XCTAssertEqual(try Data(contentsOf: file), words)

        // One the person broke isn't handed to anyone, and says why.
        try Data("no words at the top".utf8).write(to: own)
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.problem), ["Its SKILL.md needs a name and a description at the top."])
        XCTAssertFalse(ProjectSkills.hasSkills(in: project))
    }

    func testASkillThatCantBeCopiedIsLeftOutAndTheOthersAreNot() async throws {
        let project = makeProject()
        _ = try await ProjectSkills.add(try makeSkill("a"), to: project)
        _ = try await ProjectSkills.add(try makeSkill("b"), to: project)
        // The person ran something in its folder since.
        let link = ProjectSkills.folder(for: project).path + "/a/python"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/bin/python3")
        let made = try await ProjectSkills.copy(for: .codex, in: project)
        XCTAssertEqual(names(in: try XCTUnwrap(made).skills), ["b"])
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.problem), ["a has a link to something outside it (python).", nil])
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.isLeftOut), [true, false])
        // Put right, the next chat has it.
        try FileManager.default.removeItem(atPath: link)
        let again = try await ProjectSkills.copy(for: .codex, in: project)
        XCTAssertEqual(names(in: try XCTUnwrap(again).skills), ["a", "b"])
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.problem), [nil, nil])
        try FileManager.default.removeItem(atPath: ProjectSkills.folder(for: project).path + "/a/SKILL.md")
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.problem), ["Its SKILL.md is gone.", nil])
    }

    func testChatsThatStartTogetherAllFindTheirCopy() async throws {
        let project = makeProject()
        _ = try await ProjectSkills.add(try makeSkill("a", files: ["one": "1", "two": "2"]), to: project)
        let first = try await ProjectSkills.copy(for: .claude, in: project)
        let copy = try XCTUnwrap(first)
        // An agent changed it, then eight chats start at once.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: copy.skills.path + "/a")
        try FileManager.default.removeItem(atPath: copy.skills.path + "/a/one")
        let starts = (0..<8).map { _ in Task { try await ProjectSkills.copy(for: .claude, in: project) } }
        for start in starts {
            let made = try await start.value
            XCTAssertEqual(made, copy)
        }
        XCTAssertEqual(names(in: copy.skills.appendingPathComponent("a")), ["SKILL.md", "one", "two"])
        XCTAssertEqual(names(in: copy.root.deletingLastPathComponent()).count, 1, "nothing half made is left")
    }

    func testCopiesGoWhenNoChatUsesThemAndWithTheProject() async throws {
        let project = makeProject()
        _ = try await ProjectSkills.add(try makeSkill("a"), to: project)
        let made = try await ProjectSkills.copy(for: .codex, in: project)
        let copy = try XCTUnwrap(made)
        let half = copy.root.deletingLastPathComponent().appendingPathComponent(".making-1", isDirectory: true)
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true)
        ProjectSkillCopies.tidy(ProjectSkills.copies, now: Date().addingTimeInterval(3600))
        XCTAssertEqual(names(in: copy.skills), ["a"])
        ProjectSkillCopies.tidy(ProjectSkills.copies, now: Date().addingTimeInterval(ProjectSkillCopies.keptFor + 3600))
        XCTAssertEqual(names(in: ProjectSkills.copies), [])
        let back = try await ProjectSkills.copy(for: .codex, in: project)
        XCTAssertEqual(back, copy, "made again when a chat needs it")

        let own = ProjectSkills.folder(for: project)
        AereProjects.delete(project)
        let gone = await waitUntil { !FileManager.default.fileExists(atPath: copy.root.path) && !FileManager.default.fileExists(atPath: own.path) }
        XCTAssertTrue(gone)
        XCTAssertEqual(ProjectSkills.skills(in: project), [])
    }

    func testWhatOpenCodeIsGivenJoinsWhatItsVariableHolds() throws {
        let folder = URL(fileURLWithPath: "/tmp/kit/skills")
        func adding(_ config: String?) -> String? { AgentOpenCodeEnvironment.adding(skills: folder, instructions: nil, hiding: [], to: config) }
        XCTAssertEqual(adding(nil), #"{"skills":["/tmp/kit/skills"]}"#)
        XCTAssertEqual(adding(" "), #"{"skills":["/tmp/kit/skills"]}"#)
        XCTAssertEqual(adding(#"{"model":"x/y","skills":["/own"]}"#), #"{"model":"x/y","skills":["/own","/tmp/kit/skills"]}"#)
        XCTAssertNil(adding("{ // mine\n}"), "the person's own stays as it is")
        XCTAssertNil(adding(#"{"skills":{"paths":[]}}"#))

        // The project's instructions, and the servers of the person's own that it goes without.
        let words = URL(fileURLWithPath: "/tmp/kit/instructions.md")
        func other(_ config: String?, hiding: [String] = []) -> String? {
            AgentOpenCodeEnvironment.adding(skills: nil, instructions: hiding.isEmpty ? words : nil, hiding: hiding, to: config)
        }
        XCTAssertEqual(other(#"{"instructions":["own.md"]}"#), #"{"instructions":["own.md","/tmp/kit/instructions.md"]}"#)
        XCTAssertNil(other(#"{"instructions":"own.md"}"#))
        XCTAssertEqual(other(#"{"mcp":{"timeout":5,"servers":{"notes":{"type":"local"}}}}"#, hiding: ["GitHub"]),
                       #"{"mcp":{"servers":{"GitHub":{"command":["true"],"disabled":true,"type":"local"},"notes":{"type":"local"}},"timeout":5}}"#)
        XCTAssertNil(other(#"{"mcp":[]}"#, hiding: ["GitHub"]))

        // And the skills: after the person's own rules, because the last one that fits counts.
        func without(_ config: String?) -> String? {
            AgentOpenCodeEnvironment.adding(skills: nil, instructions: nil, hiding: [], skills: ["tidy"], to: config)
        }
        let rule = #"{"action":"skill","effect":"deny","resource":"tidy"}"#
        XCTAssertEqual(without(nil), #"{"permissions":["# + rule + "]}")
        XCTAssertEqual(without(#"{"permissions":[{"action":"shell","effect":"ask","resource":"*"}]}"#),
                       #"{"permissions":[{"action":"shell","effect":"ask","resource":"*"},"# + rule + "]}")
        XCTAssertNil(without(#"{"permissions":{}}"#), "the person's own stays as it is")
    }

    func testASkillAmongAnAgentsOwnIsStillLoadedEverywhere() async throws {
        let project = makeProject()
        _ = try await ProjectSkills.add(try makeSkill("a"), to: project)
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.alsoLoadedBy), [[]])
        let own = root.appendingPathComponent("Home/.claude/skills", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try makeSkill("a"), to: own.appendingPathComponent("a"))
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.alsoLoadedBy), [["Claude Code", "OpenCode"]])
        try FileManager.default.removeItem(at: own.appendingPathComponent("a"))
        XCTAssertEqual(ProjectSkills.skills(in: project).map(\.alsoLoadedBy), [[]], "taken out there")
    }
}
