@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Project instructions, 2026-12-22) What the person wrote for a project is kept as they wrote it, only for that project, and
/// goes with it. How each agent is given it: `AgentPaneUnitTests+ACP`, `+Codex` and `+Launcher`.
@MainActor
final class ProjectInstructionsUnitTests: AereUnitTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("instructions-unit-\(UUID().uuidString)", isDirectory: true)
        root = folder
        ProjectKit.folderOverride = folder
        addTeardownBlock {
            MainActor.assumeIsolated { ProjectKit.resetForTests() }
            ProjectSkillCopies.erase(folder)
        }
    }

    private func makeProject() -> UUID {
        let made = AereProjects.create(name: "Community", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                       coordinator: nil, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { if AereProjects.project(made.id) != nil { AereProjects.delete(made.id) } } }
        return made.id
    }

    func testTheyAreKeptWordForWordForTheirProjectOnly() throws {
        let project = makeProject(), other = makeProject()
        XCTAssertEqual(ProjectInstructions.text(in: project), "")
        let words = "  Answer in  English.\r\n\n- No emoji 🙂\n"
        XCTAssertTrue(ProjectInstructions.save(words, in: project))
        XCTAssertEqual(ProjectInstructions.text(in: project), words)
        XCTAssertEqual(ProjectInstructions.text(in: other), "")
        let file = ProjectKit.folder(for: project).appendingPathComponent("instructions.md")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber, 0o600)

        // Nothing but empty lines is none, and leaves no file.
        XCTAssertTrue(ProjectInstructions.save(" \n\n", in: project))
        XCTAssertEqual(ProjectInstructions.text(in: project), "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(ProjectInstructions.save("", in: project), "none again is fine")
    }

    func testTooLongIsSaidAndNothingChanges() {
        let project = makeProject()
        XCTAssertTrue(ProjectInstructions.save("Be brief.", in: project))
        XCTAssertNil(ProjectInstructions.problem(String(repeating: "é", count: ProjectInstructions.maxLength)))
        let long = String(repeating: "é", count: ProjectInstructions.maxLength + 3)
        XCTAssertEqual(ProjectInstructions.problem(long)?.hasPrefix("That’s 3 characters too many."), true)
        XCTAssertNotNil(ProjectInstructions.problem("a\0b"))
        XCTAssertFalse(ProjectInstructions.save(long, in: project))
        XCTAssertEqual(ProjectInstructions.text(in: project), "Be brief.")
    }

    /// OpenCode reads them from a file: a copy it can't change, a new one for new words (a running chat keeps its own).
    func testTheCopyForAnAgentThatReadsAFile() async throws {
        let project = makeProject()
        let none = try await ProjectInstructions.copy(in: project)
        XCTAssertNil(none)
        XCTAssertTrue(ProjectInstructions.save("Be brief.\n", in: project))
        let made = try await ProjectInstructions.copy(in: project)
        let copy = try XCTUnwrap(made)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "Be brief.\n")
        XCTAssertFalse(copy.path.hasPrefix(ProjectKit.folder(for: project).path + "/"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? NSNumber, 0o400)
        let again = try await ProjectInstructions.copy(in: project)
        XCTAssertEqual(again, copy)
        XCTAssertTrue(ProjectInstructions.save("Be kind.\n", in: project))
        let changed = try await ProjectInstructions.copy(in: project)
        XCTAssertNotEqual(changed, copy)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "Be brief.\n")

        // Everything goes with the project.
        AereProjects.delete(project)
        XCTAssertEqual(ProjectInstructions.text(in: project), "")
        let gone = await waitUntil { !FileManager.default.fileExists(atPath: copy.path) }
        XCTAssertTrue(gone)
    }
}
