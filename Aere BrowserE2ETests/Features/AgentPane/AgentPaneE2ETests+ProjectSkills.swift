@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project skills, 2026-12-22) A project's own skills: its chats are given a read-only copy and no other chat is, and the
/// person adds, opens, turns off and removes them in the Context tab.
extension AgentPaneE2ETests {
    private func skillsProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)", isDirectory: true)
        ProjectKit.folderOverride = base.appendingPathComponent("Kits", isDirectory: true)
        ProjectSkills.trash = { skill in
            let trashed = base.appendingPathComponent("Trash-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: skill, to: trashed)
            return trashed
        }
        AgentToolsServices.testHome = base.appendingPathComponent("Home", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectSpaces.resetForTests()
                AgentToolsServices.testHome = nil
                BrowserWindowController.testPickedSkills = nil
                BrowserWindowController.testOpenedSkill = nil
            }
            ProjectSkillCopies.erase(base)
        }
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: nil, name: name)
        ProjectSides.set(.agents, for: space.id)
        return (controller, window, space, base)
    }

    private func makeSkill(_ name: String, in folder: URL, description: String? = "Writes a beta announcement in our usual format") throws -> URL {
        let place = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let top = description.map { "---\nname: \(name)\ndescription: \($0)\n---\n" } ?? ""
        try Data((top + "Keep it short.\n").utf8).write(to: place.appendingPathComponent("SKILL.md"))
        return place
    }

    func testAProjectsSkillsReachItsOwnChatsOnly() async throws {
        let rig = paneRig()
        let (controller, _, space, base) = try skillsProject("Community")
        _ = try await ProjectSkills.add(try makeSkill("release-post", in: base), to: space.id)

        let coordinator = try await paneCoordinator(controller, space.id)
        let options = try XCTUnwrap(rig.launcher.clients.last?.sessionOptions)
        let skills = try XCTUnwrap(options.skillsFolder)
        XCTAssertEqual(rig.launcher.kits.last?.skills?.skills, skills, "the launcher is told before the agent starts (OpenCode)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: skills.appendingPathComponent("release-post/SKILL.md").path))
        XCTAssertFalse(skills.path.hasPrefix(ProjectSkills.folder(for: space.id).path), "a copy, never the project's own files")
        XCTAssertEqual(coordinator.choice.kind, .claude)
        XCTAssertEqual(options.additionalDirectories.last.map { skills.path.hasPrefix($0.path + "/") }, true)
        XCTAssertFalse(coordinator.entries.contains { if case .notice = $0.kind { true } else { false } })
    }

    /// A chat that wakes has the skills as they are then; an agent too old for them says so once.
    func testAChatThatWakesHasTheProjectsSkillsAsTheyAreThen() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.takesExtraRoots = false
        let (controller, _, space, base) = try skillsProject("Community")
        _ = try await ProjectSkills.add(try makeSkill("release-post", in: base), to: space.id)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Hello")
        let tooOld = "This version of \(coordinator.choice.displayName) can't load the project's skills. Update it to use them here."
        func said() -> Int { coordinator.entries.filter { if case .notice(tooOld, _) = $0.kind { true } else { false } }.count }
        XCTAssertEqual(said(), 1)

        _ = try await ProjectSkills.add(try makeSkill("welcome", in: base), to: space.id)
        let before = rig.launcher.clients.count
        XCTAssertTrue(coordinator.rest())
        coordinator.wake()
        let awake = await waitUntil(timeout: 5) { rig.launcher.clients.count == before + 1 && coordinator.phase == .ready }
        XCTAssertTrue(awake, "\(coordinator.phase)")
        let skills = try XCTUnwrap(rig.launcher.clients.last?.sessionOptions?.skillsFolder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: skills.path).sorted(), ["release-post", "welcome"])
        XCTAssertEqual(said(), 1, "once in a chat")
    }

    func testAChatOutsideTheProjectNeverHearsOfItsSkills() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)", isDirectory: true)
        ProjectKit.folderOverride = base.appendingPathComponent("Kits", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated { ProjectKit.resetForTests() }
            ProjectSkillCopies.erase(base)
        }
        let elsewhere = AereProjects.create(name: "Community", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: controller.currentSpace.profileID)
        addTeardownBlock { MainActor.assumeIsolated { AereProjects.delete(elsewhere.id) } }
        _ = try await ProjectSkills.add(try makeSkill("release-post", in: base), to: elsewhere.id)
        let client = try await paneOpenChat(rig, in: controller, window: window)
        XCTAssertNil(client.sessionOptions?.skillsFolder)
        XCTAssertEqual(client.sessionOptions?.additionalDirectories, [])
        XCTAssertEqual(rig.launcher.kits.allSatisfy { $0 == ProjectChatKit() }, true)
    }

    func testThePersonAddsOpensTurnsOffAndRemovesASkillInTheContextTab() async throws {
        _ = paneRig()
        let (controller, window, space, base) = try skillsProject("Community skills")
        ItemUndo.seconds = 60
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let context = controller.projectDesk.threadsPanel.context
        XCTAssertEqual(context.noSkillsLine?.hasPrefix("Nothing yet. A skill is a folder"), true)

        // + Add: a folder that isn't a skill says so; one that is gets a row.
        let bare = try makeSkill("bare", in: base, description: nil), good = try makeSkill("release-post", in: base)
        BrowserWindowController.testPickedSkills = { [bare] }
        press("aere.context.skills.add", in: window)
        press("aere.market.ownSkill", in: window)
        let refused = await waitUntil { controller.rootView.pageNotice.message?.hasPrefix("Its SKILL.md needs a name and a description") == true }
        XCTAssertTrue(refused, controller.rootView.pageNotice.message ?? "no notice")
        XCTAssertTrue(context.skillRows.isEmpty)
        BrowserWindowController.testPickedSkills = { [good] }
        press("aere.context.skills.add", in: window)
        press("aere.market.ownSkill", in: window)
        let added = await waitUntil { context.skillRows.count == 1 }
        XCTAssertTrue(added)
        XCTAssertNil(context.noSkillsLine)
        XCTAssertEqual(context.skillRows[0].line, "Writes a beta announcement in our usual format")
        XCTAssertEqual(context.skillRows[0].detail, "This project only")
        window.layoutIfNeeded()
        await paneSnapshot(window, "project-skills-row-light")
        await paneSnapshot(window, "project-skills-row-dark")

        // Open: the project's own SKILL.md, not the one it was added from.
        var opened: [URL] = []
        BrowserWindowController.testOpenedSkill = { opened.append($0) }
        var menu = try rightClickMenu(on: context.skillRows[0])
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [], "\(menu.items.map(\.title))")
        try press("aere.context.skills.0.open", in: menu)
        XCTAssertEqual(opened.map(\.path), [ProjectSkills.folder(for: space.id).path + "/release-post/SKILL.md"])

        // Off and on.
        menu = try rightClickMenu(on: context.skillRows[0])
        try press("aere.context.skills.0.switch", in: menu)
        XCTAssertEqual(ProjectSkills.skills(in: space.id).map(\.isOn), [false])
        XCTAssertEqual(context.skillRows[0].detail, "Off · chats don’t load it")
        menu = try rightClickMenu(on: context.skillRows[0])
        XCTAssertNotNil(menu.items.first { $0.title == "Turn On" })
        try press("aere.context.skills.0.switch", in: menu)
        XCTAssertEqual(ProjectSkills.skills(in: space.id).map(\.isOn), [true])

        // ⌫ moves it to the Trash; Undo brings it back.
        window.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(context.skillRows[0]))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertTrue(ProjectSkills.skills(in: space.id).isEmpty)
        XCTAssertEqual(controller.undoToasts.last?.message, "Moved release-post to the Trash")
        controller.undoToasts.last?.onUndo?()
        XCTAssertEqual(ProjectSkills.skills(in: space.id).map(\.id), ["release-post"])

        // One that an agent also has among its own: adding it here doesn't take it out there, and the row says so.
        let own = try makeSkill("everywhere", in: AgentToolsServices.home.appendingPathComponent(".claude/skills", isDirectory: true))
        BrowserWindowController.testPickedSkills = { [own] }
        press("aere.context.skills.add", in: window)
        press("aere.market.ownSkill", in: window)
        let both = await waitUntil { context.skillRows.count == 2 }
        XCTAssertTrue(both)
        XCTAssertEqual(context.skillRows.map(\.detail), ["Claude Code and OpenCode have it in every chat anyway", "This project only"])
    }
}
