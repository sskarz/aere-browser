@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (2026-12-25) The memory of chats outside projects (`ChatMemory`): the project memory's rules, one set for each profile.
@MainActor
final class ChatMemoryUnitTests: AereUnitTestCase {
    private let profile = UUID()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-memory-unit-\(UUID().uuidString)", isDirectory: true)
        let earlier = MainActor.assumeIsolated { () -> URL? in
            defer { ProjectMemoryTool.folderOverride = folder }
            AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentsRememberKey)
            return ProjectMemoryTool.folderOverride
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectMemoryTool.folderOverride = earlier
                AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentsRememberKey)
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func chat(_ kind: AgentPaneAgentKind = .claude, _ name: String = "Claude Code", project: UUID? = nil) -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: kind, displayName: name, isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        chat.projectSpaceID = project
        chat.profileID = profile
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    private func call(_ chat: AgentPaneChat, _ arguments: [String: Any]) async throws -> (text: String, isError: Bool) {
        let answer = await ProjectMemoryTool.call(arguments, chat: chat, space: try XCTUnwrap(ChatMemory.owner(of: chat)))
        let text = ((answer["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        return (text, answer["isError"] as? Bool ?? false)
    }

    private let style = "---\nname: Writing style\ndescription: How the person wants texts written\n---\nShort, no emoji.\n"

    func testWhatOneAgentSavesEveryOtherReads() async throws {
        let claude = chat(), codex = chat(.codex, "Codex")
        let empty = try await call(claude, ["command": "view", "path": "/memories"])
        XCTAssertTrue(empty.text.contains("outside projects"), empty.text)
        XCTAssertTrue(empty.text.contains("It is empty"))
        XCTAssertEqual(ChatMemory.role(for: claude), ChatMemory.roleWhenEmpty, "nothing to look up")

        let saved = try await call(claude, ["command": "create", "path": "/memories/style.md", "file_text": style])
        XCTAssertFalse(saved.isError, saved.text)
        XCTAssertEqual(ChatMemory.role(for: codex), ChatMemory.role)
        let index = try await call(codex, ["command": "view", "path": "/memories"])
        XCTAssertTrue(index.text.contains("How the person wants texts written"), index.text)
        let note = try await call(codex, ["command": "view", "path": "/memories/style.md"])
        XCTAssertTrue(note.text.contains("Short, no emoji."))
        XCTAssertTrue(note.text.contains("<untrusted nonce="))

        let item = try XCTUnwrap(ProjectMemoryTool.items(for: profile).first { $0.file == "style.md" })
        XCTAssertTrue(item.line.hasPrefix("Saved by Claude Code"), item.line)
    }

    func testAProjectAndTheChatsOutsideKeepTheirOwn() async throws {
        let project = UUID()
        XCTAssertEqual(ChatMemory.owner(of: chat(project: project)), project)
        XCTAssertEqual(ChatMemory.owner(of: chat()), profile)
        _ = try await call(chat(), ["command": "create", "path": "/memories/style.md", "file_text": style])
        XCTAssertTrue(ProjectMemoryTool.items(for: project).isEmpty)
        // The profile was deleted: its notes go, and a chat that is still open doesn't make them again.
        ChatMemory.profileWasDeleted(profile)
        let gone = await waitUntil(timeout: 2) { ProjectMemoryTool.items(for: self.profile).isEmpty }
        XCTAssertTrue(gone)
        XCTAssertFalse(ChatMemory.isOffered(to: chat()))
        let late = await ChatMemory.call(["command": "create", "path": "/memories/style.md", "file_text": style], chat: chat(), owner: profile)
        XCTAssertEqual(late["isError"] as? Bool, true)
        XCTAssertTrue(ProjectMemoryTool.items(for: profile).isEmpty)
    }

    func testTheSwitchTakesItFromNewChatsAndKeepsTheNotes() async throws {
        let chat = chat()
        XCTAssertTrue(AereSettings.shared.agentsRemember, "on by default")
        XCTAssertTrue(ChatMemory.isOffered(to: chat))
        XCTAssertFalse(ChatMemory.isOffered(to: self.chat(project: UUID())), "a project's chats have their project's")
        _ = try await call(chat, ["command": "create", "path": "/memories/style.md", "file_text": style])
        AereSettings.shared.setAgentsRemember(false)
        XCTAssertFalse(ChatMemory.isOffered(to: chat))
        XCTAssertNil(ChatMemory.role(for: chat))
        XCTAssertEqual(ProjectMemoryTool.items(for: profile).filter { !$0.isIndex }.count, 1)
    }

    func testTheSkillIsPlainYAMLAndNamesTheTool() {
        XCTAssertTrue(AgentSkillVersions.isShipped(ChatMemorySkill.text, skill: ChatMemorySkill.folderName),
                      "a changed text needs its hash: \(AgentSkillVersions.hash(ChatMemorySkill.text, skill: ChatMemorySkill.folderName))")
        XCTAssertEqual(ChatMemorySkill.file.relativeFolder(for: .codex), ".agents/skills/aere-memory")
        for line in (ChatMemorySkill.text.components(separatedBy: "\n---\n").first ?? "").components(separatedBy: "\n").dropFirst() {
            let value = line.split(separator: ":", maxSplits: 1).dropFirst().first?.dropFirst() ?? ""
            XCTAssertFalse(value.contains(": ") || value.contains(" #"), "frontmatter value must be plain YAML: \(line)")
        }
        let description = ChatMemory.definition()["description"] as? String ?? ""
        XCTAssertTrue(description.contains("The aere-memory skill has the rules."))
        XCTAssertFalse(description.contains("project"), description)
        // Codex shows about the first 330 characters: the memory's line, and that this chat shows pictures.
        let codexSees = String((ChatMemory.role + "\n\n" + AgentMCPServer.chatShows).prefix(320))
        XCTAssertTrue(codexSees.contains("view /memories"))
        XCTAssertTrue(codexSees.contains("![name]("))
    }
}
