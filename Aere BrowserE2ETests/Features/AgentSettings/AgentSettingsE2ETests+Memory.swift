@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-25) Settings ▸ AI Agents ▸ "Remember across chats": the switch, and the notes the person writes, opens, renames,
/// removes and puts back.
extension AgentSettingsE2ETests {
    func testThePersonManagesWhatAgentsRememberAcrossChats() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AereSettings.shared.setAgentsEnabled(true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memory-settings-\(UUID().uuidString)", isDirectory: true)
        ProjectMemoryTool.folderOverride = folder
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectMemoryTool.folderOverride = nil
                ProjectMemoryTool.resetForTests()
            }
            try? FileManager.default.removeItem(at: folder)
        }
        let (window, tabs) = openAgentsSettings(advanced: false, sites: false)
        let page = try page(in: window)
        func press(_ id: String) { XCTAssertTrue(driver.pressElement(identifier: id, in: window), id) }

        try scenario("on by default, and one press turns it off") {
            let remember = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.remember", in: window) as? ScribbleToggle)
            XCTAssertTrue(remember.isOn)
            remember.performClick(nil)
            XCTAssertFalse(AereSettings.shared.agentsRemember)
            remember.performClick(nil)
            XCTAssertTrue(AereSettings.shared.agentsRemember)
        }

        let memory = page.memory
        let owner = try XCTUnwrap(memory.profileID)
        let root = ProjectMemoryTool.folder(for: owner)

        try scenario("the notes unfold, empty at first") {
            XCTAssertEqual(agentValue("aere.settings.agents.notesToggle", in: window), "hidden")
            XCTAssertFalse(isShown("aere.settings.agents.notes", in: window))
            press("aere.settings.agents.notesToggle")
            XCTAssertEqual(agentValue("aere.settings.agents.notesToggle", in: window), "shown")
            XCTAssertTrue(isShown("aere.settings.agents.notesEmpty", in: window))
            XCTAssertFalse(isShown("aere.settings.agents.notesForget", in: window))
        }

        try scenario("a note of the person's") {
            press("aere.settings.agents.noteAdd")
            let card = try XCTUnwrap(memory.cardLayer?.card as? ProjectMemoryEditorCard)
            card.nameBox.field.stringValue = "Units"
            card.descriptionBox.field.stringValue = "Which units the person uses"
            card.bodyBox.text = "Metric."
            card.saveClicked()
            XCTAssertNil(memory.cardLayer, "saved and closed")
            XCTAssertEqual(ProjectMemoryStore.note("units.md", in: root)?.note.by, .person)
            XCTAssertEqual(memory.rows.map(\.item.name), ["Index", "Units"])
            XCTAssertFalse(isShown("aere.settings.agents.notesEmpty", in: window))
        }

        try scenario("what is written isn't lost") {
            let row = try XCTUnwrap(memory.rows.first { $0.item.file == "units.md" })
            row.onOpen?()
            let card = try XCTUnwrap(memory.cardLayer?.card as? ProjectMemoryEditorCard)
            XCTAssertFalse(card.leaveForm(), "nothing was written")
            card.bodyBox.text = "Metric, never inches."
            // (Esc in the text itself went past it.)
            XCTAssertTrue(card.bodyBox.control(card.bodyBox.field, textView: NSTextView(frame: .zero), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
            // Tab goes round in the card.
            for _ in 0...card.tabStops.count {
                XCTAssertTrue(card.movesFocus(by: #selector(NSResponder.insertTab(_:))))
                let editor = window.firstResponder as? NSTextView
                XCTAssertTrue((editor?.delegate as? NSView ?? window.firstResponder as? NSView)?.isDescendant(of: card) ?? false)
            }
            XCTAssertNotNil(memory.cardLayer, "Esc says that it isn't saved")
            XCTAssertFalse(card.leaveForm(), "the second one closes it")
            // An agent changes it meanwhile.
            let claude = ProjectMemoryAuthor(label: ProjectMemoryAuthor.chatLabel, agent: "Claude Code")
            _ = try ProjectMemoryStore.replace("units.md", old: "Metric.", new: "Metric, and Celsius.", by: claude, in: root, personTexts: []).get()
            card.saveClicked()
            XCTAssertNotNil(memory.cardLayer, "asked first")
            XCTAssertTrue(ProjectMemoryStore.read("units.md", in: root)?.contains("Celsius") ?? false)
            card.saveClicked()
            XCTAssertNil(memory.cardLayer)
            XCTAssertTrue(ProjectMemoryStore.read("units.md", in: root)?.contains("never inches") ?? false)
        }

        try scenario("a note without a line says what it starts with") {
            press("aere.settings.agents.noteAdd")
            let card = try XCTUnwrap(memory.cardLayer?.card as? ProjectMemoryEditorCard)
            card.nameBox.field.stringValue = "Paper"
            card.bodyBox.text = "# A4\nNot Letter."
            card.saveClicked()
            XCTAssertNil(memory.cardLayer)
            XCTAssertEqual(ProjectMemoryStore.note("paper.md", in: root)?.note.description, "A4")
            _ = ProjectMemoryStore.delete("paper.md", by: .person, in: root)
            ProjectMemoryTool.changed(owner)
        }

        try await scenario("an agent's note shows who saved it; deleting has Undo") {
            let claude = ProjectMemoryAuthor(label: ProjectMemoryAuthor.chatLabel, agent: "Claude Code")
            _ = try ProjectMemoryStore.create("tone.md", text: "---\nname: Tone\ndescription: How the person writes\n---\nPlain.\n",
                                              by: claude, in: root).get()
            ProjectMemoryTool.changed(owner)
            let row = try XCTUnwrap(memory.rows.first { $0.item.file == "tone.md" })
            XCTAssertTrue(row.item.line.hasPrefix("Saved by Claude Code"), row.item.line)
            tabs.layoutSubtreeIfNeeded()
            await pause(0.3)
            saveSnapshot(window: window, "agents-memory-notes-light")
            row.onDelete?()
            XCTAssertNil(ProjectMemoryStore.read("tone.md", in: root))
            XCTAssertEqual(memory.noteCount, 1)
        }

        scenario("folded again, the button says how many") {
            press("aere.settings.agents.notesToggle")
            XCTAssertFalse(isShown("aere.settings.agents.notes", in: window))
            XCTAssertEqual((driver.findView(identifier: "aere.settings.agents.notesToggle", in: window) as? NSButton)?.title, "1 note ›")
        }
        closeUIWindows()
    }
}
