@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Agent experience PR C) Where artifacts are listed, in a real window: the shelf and the grid of a project's panel,
/// the search over both, a thread's chip, the About line in the project's settings, Library ▸ Artifacts and the Command Bar. Every
/// artifact is made through `AereArtifacts.create`, into a temporary folder. design.md mockups 01, 05 and 14.
extension AgentPaneE2ETests {
    private func artifactProject(_ name: String) async throws -> (BrowserWindowController, NSWindow, Space) {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        let storage = files.temporaryDirectory.appendingPathComponent("aere-artifacts-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        try files.createDirectory(at: storage, withIntermediateDirectories: true)
        ProjectSkill.homeOverride = home
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = storage
        let folds = AereSettings.shared.defaults.object(forKey: ArtifactShelfModel.foldedKey)
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            MainActor.assumeIsolated {
                AereArtifacts.resetForTests()
                AereArtifacts.storageOverride = nil
                let defaults = AereSettings.shared.defaults
                if let folds { defaults.set(folds, forKey: ArtifactShelfModel.foldedKey) } else { defaults.removeObject(forKey: ArtifactShelfModel.foldedKey) }
            }
            for folder in [home, storage] { try? FileManager.default.removeItem(at: folder) }
        }
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folders: [], name: name)
        ProjectSides.set(.agents, for: space.id)
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        return (controller, window, space)
    }

    @discardableResult
    private func makeArtifact(_ title: String, kind: ArtifactKind = .page, project: UUID?, profile: UUID, chat: UUID = UUID(),
                              by label: String = "coordinator") async throws -> AereArtifact {
        let content = kind == .diagram ? "flowchart LR\n A --> B" : kind == .doc ? "# \(title)" : "<!DOCTYPE html><title>\(title)</title><h1>\(title)</h1>"
        let maker = ArtifactMaker(profileID: profile, projectID: project, chatKey: chat, label: label, agent: "codex")
        return try await AereArtifacts.create(title: title, kind: kind, summary: "", payload: ArtifactFiles.payload(content: content, kind: kind), by: maker)
    }

    func testTheShelfSearchTheChipAndTheGrid() async throws {
        _ = paneRig()
        let (controller, window, space) = try await artifactProject("Artifact site")
        let panel = controller.projectDesk.threadsPanel
        XCTAssertNil(driver.findView(identifier: "aere.artifacts.shelf", in: window), "no artifacts: no shelf")

        let thread = UUID()
        try await makeArtifact("Launch plan", kind: .doc, project: space.id, profile: space.profileID)
        try await makeArtifact("Site map", kind: .diagram, project: space.id, profile: space.profileID)
        let pricing = try await makeArtifact("Pricing page", project: space.id, profile: space.profileID, chat: thread, by: "t1")
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        XCTAssertNotNil(driver.findView(identifier: "aere.artifacts.shelf", in: window))
        XCTAssertEqual(panel.shelf.titles, ["Pricing page", "Site map", "Launch plan"])
        XCTAssertEqual(panel.shelf.heading.text, "Artifacts · 3")
        let card = try XCTUnwrap(driver.findView(identifier: "aere.artifacts.card.a3", in: window) as? ArtifactCardView)
        XCTAssertEqual(card.frame.size, ArtifactCardView.shelfSize)
        XCTAssertTrue(card.accessibilityLabel()?.hasPrefix("Artifact a3, Pricing page, page, version 1, by t1") ?? false, card.accessibilityLabel() ?? "")
        XCTAssertNotNil(panel.emptyView, "no threads yet: the line sits under the shelf")
        XCTAssertEqual(controller.artifactCardMenu(pricing.id)?.items.filter { !$0.isSeparatorItem }.map(\.title), ["Open", "Open in Tab", "Pin", "Rename…", "Delete Artifact"])
        await paneSnapshot(window, "agent-experience-c-shelf-light")
        await paneSnapshot(window, "agent-experience-c-shelf-dark")

        // An update moves it to the front with its tick.
        let first = try XCTUnwrap(panel.shelf.state.items.last)
        let maker = ArtifactMaker(profileID: space.profileID, projectID: space.id, chatKey: UUID(), label: "coordinator", agent: "codex")
        _ = try await AereArtifacts.update(first.id, payload: ArtifactFiles.payload(content: "# Launch plan 2", kind: .doc), note: "", title: nil,
                                           summary: nil, by: maker)
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        XCTAssertEqual(panel.shelf.titles.first, "Launch plan")
        XCTAssertEqual(panel.shelf.ticks[first.id], "v2")

        // Search: only matches; both miss: "Nothing matches".
        panel.setQuery("pricing")
        XCTAssertEqual(panel.shelf.titles, ["Pricing page"])
        XCTAssertNil(panel.noMatchView)
        panel.setQuery("zebra")
        window.layoutIfNeeded()
        XCTAssertEqual(panel.noMatchView?.line, "Nothing matches “zebra”.")
        XCTAssertNil(driver.findView(identifier: "aere.artifacts.shelf", in: window))
        panel.setQuery("")

        // A thread's chip, and the way back.
        var row = ProjectThreadsModel.Row(id: .saved(thread), kind: .codex, threadID: "t1", name: "Build pricing", agentName: "Codex", line: "Done",
                                          since: Date(), group: .idle, question: nil, isSelected: false)
        row.artifacts = 1
        panel.apply(ProjectThreadsModel(rows: [row], artifacts: panel.model.artifacts))
        window.layoutIfNeeded()
        let chip = try XCTUnwrap(panel.rows.first?.chipButtons.first)
        XCTAssertEqual(chip.accessibilityIdentifier(), "aere.threads.chip.artifacts")
        chip.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertEqual(panel.shelf.titles, ["Pricing page"])
        XCTAssertNotNil(driver.findView(identifier: "aere.artifacts.shelf.showAll", in: window))
        panel.shelf.allButton.performClick(nil)
        XCTAssertEqual(panel.shelf.titles.count, 3)

        // All ›: the grid, its filters, and back.
        panel.shelf.allButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertTrue(panel.showsGrid)
        XCTAssertEqual(panel.gridCards.compactMap { $0.item?.title }, ["Launch plan", "Pricing page", "Site map"])
        XCTAssertTrue(panel.gridHeader.text.hasPrefix("3 artifacts · "), panel.gridHeader.text)
        XCTAssertNotNil(driver.findView(identifier: "aere.artifacts.grid.card.a3", in: window))
        XCTAssertFalse(panel.searchBox.isHidden, "the same search")
        await paneSnapshot(window, "agent-experience-c-grid-light")
        await paneSnapshot(window, "agent-experience-c-grid-dark")
        panel.setGridFilters(.init(madeBy: "t1"))
        XCTAssertEqual(panel.gridCards.compactMap { $0.item?.title }, ["Pricing page"])
        panel.gridHeader.backButton.performClick(nil)
        window.layoutIfNeeded()
        XCTAssertFalse(panel.showsGrid)
        XCTAssertNotNil(driver.findView(identifier: "aere.artifacts.shelf", in: window))

        let about = try XCTUnwrap(showProjectSettings(controller, window, at: .general).card).aboutText
        XCTAssertTrue(about.contains("3 artifacts"), about)
    }

    func testLibraryListsTheProfilesArtifactsByProject() async throws {
        _ = paneRig()
        let (controller, window, space) = try await artifactProject("Library site")
        let page = try await makeArtifact("Pricing page", project: space.id, profile: space.profileID)
        let trip = try await makeArtifact("Trip to Osaka", kind: .doc, project: nil, profile: space.profileID, by: "chat")
        try await makeArtifact("Another profile’s", project: nil, profile: UUID(), by: "chat")
        controller.showLibrary(section: .artifacts)
        addTeardownBlock {
            MainActor.assumeIsolated {
                if controller.libraryCard != nil { controller.dismissOverlay() }
                AereSettings.shared.setLibrarySection(LibrarySection.downloads.rawValue)
            }
        }
        let card = try XCTUnwrap(controller.libraryCard)
        window.layoutIfNeeded()
        XCTAssertEqual(card.content.total(.artifacts), 2, "this profile's only")
        XCTAssertNotNil(driver.findView(identifier: "aere.library.header.artifacts.\(space.id.uuidString)", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.library.header.artifacts.chats", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.libraryRow.artifacts.\(trip.id.uuidString)", in: window))
        card.setSearch("a1 pricing")
        XCTAssertEqual(card.shown.artifacts.map(\.id), [page.id])
        card.setSearch("")
        // Made while the drawer is open.
        try await makeArtifact("Site map", kind: .diagram, project: space.id, profile: space.profileID)
        _ = await waitUntil(timeout: 3) { card.content.artifacts.count == 3 }
        XCTAssertEqual(card.content.artifacts.count, 3)
        await paneSnapshot(window, "agent-experience-c-library-light")
        await paneSnapshot(window, "agent-experience-c-library-dark")
    }

    func testCommandBarListsArtifactsWithTheirProject() async throws {
        _ = paneRig()
        let (controller, _, space) = try await artifactProject("Command site")
        let page = try await makeArtifact("Zanzibar pricing", project: space.id, profile: space.profileID)
        func rows(_ text: String) -> [CommandBarSuggestion] { controller.commandBar.artifactRowsProvider(text) }
        XCTAssertEqual(rows("zanzibar").map(\.action), [.openArtifact(page.id, beside: false)])
        XCTAssertEqual(rows("a1").first?.subtitle, "Open artifact · a1 · Command site")
        XCTAssertNotNil(rows("a1").first?.projectIcon)

        var chosen: [CommandBarSuggestion.Action] = []
        let commit = controller.commandBar.onCommit
        controller.commandBar.onCommit = { suggestion, _ in chosen.append(suggestion.action) }
        addTeardownBlock { MainActor.assumeIsolated { controller.commandBar.onCommit = commit } }
        for (selector, beside) in [(#selector(NSResponder.insertNewline(_:)), false), (#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), true)] {
            controller.showCommandBar(.newTab)
            let bar = controller.commandBar
            bar.input.stringValue = "zanzibar"
            bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.input))
            let index = try XCTUnwrap(bar.suggestions.firstIndex { $0.kind == .artifact }, "\(bar.suggestions.map(\.title))")
            XCTAssertGreaterThan(index, 0, "Return still searches")
            bar.moveSelection(index)
            XCTAssertTrue(bar.control(bar.input, textView: NSTextView(), doCommandBy: selector))
            XCTAssertEqual(chosen.last, .openArtifact(page.id, beside: beside))
        }
    }
}
