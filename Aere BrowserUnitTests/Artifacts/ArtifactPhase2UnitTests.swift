@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Artifact standards Phase 2) Pinned foundation artifacts, optional Project Artifact Specs
/// (`artifact-spec.json` + `.aere/artifacts.json` repo fallback), static coverage matching,
/// factual vs opt-in `require_override` mode, wire round-tripping, and context budget verification.
@MainActor
final class ArtifactPhase2UnitTests: AereUnitTestCase {
    private var scratch: URL!
    private var kits: URL!
    private var profile = UUID()

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = true
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-phase2-\(UUID().uuidString)", isDirectory: true)
        let kitsFolder = folder.appendingPathComponent("Project Kits", isDirectory: true)
        try FileManager.default.createDirectory(at: kitsFolder, withIntermediateDirectories: true)
        scratch = folder
        kits = kitsFolder
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = folder
        ProjectKit.folderOverride = kitsFolder
        ProjectInbox.resetForTests()
        ProjectInbox.folderOverride = folder.appendingPathComponent("inbox", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectInbox.flushNow()
                AereArtifacts.resetForTests()
                AereArtifacts.storageOverride = nil
                ProjectKit.resetForTests()
                ProjectInbox.resetForTests()
                ProjectInbox.folderOverride = nil
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    private func makeProject(folder: URL? = nil) -> UUID {
        let folders = folder.map { [AereProject.Folder(path: $0.path, mode: .inPlace, isGit: false)] } ?? []
        let project = AereProjects.create(name: "Spec Test", icon: .stamp(.star, .ink), folders: folders, coordinator: nil, profileID: profile)
        addTeardownBlock {
            MainActor.assumeIsolated {
                if AereProjects.project(project.id) != nil { AereProjects.delete(project.id) }
            }
        }
        return project.id
    }

    private func makeChat(project: UUID?) -> AgentPaneChat {
        let chat = AgentPaneChat(
            choice: AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
            workplace: .sameFolder(scratch)
        )
        chat.projectSpaceID = project
        chat.isCoordinator = false
        chat.profileID = profile
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    private func run(_ name: String, _ chat: AgentPaneChat, _ arguments: [String: Any]) async -> (text: String, isError: Bool) {
        let maker = ArtifactMaker(profileID: profile, projectID: chat.projectSpaceID, chatKey: chat.projectKey, label: "t1", agent: "codex")
        let answer = await ArtifactMCPTools.run(name, for: chat, maker: maker, arguments: arguments)
        let text = ((answer["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        return (text, answer["isError"] as? Bool ?? false)
    }

    // MARK: Pinned artifacts, sorting & wire round-trip

    func testPinnedArtifactPersistsAcrossStoreReopenAndSortsFirst() async throws {
        let dbURL = scratch.appendingPathComponent("pinned.sqlite")
        let (store, snapshot) = try await AereStore.open(at: dbURL)
        profile = try XCTUnwrap(snapshot.profiles.first?.id)
        AereArtifacts.load(from: store)
        await AereArtifacts.waitUntilLoaded()

        let project = makeProject()
        let chat = makeChat(project: project)

        let first = await run("create_artifact", chat, ["title": "Foundation", "kind": "doc", "content": "# Base"])
        XCTAssertFalse(first.isError, first.text)
        try await Task.sleep(for: .milliseconds(15))
        let second = await run("create_artifact", chat, ["title": "Newer draft", "kind": "doc", "content": "# Draft"])
        XCTAssertFalse(second.isError, second.text)

        let foundation = try XCTUnwrap(AereArtifacts.artifact(named: "a1", projectID: project, profileID: profile))
        let draft = try XCTUnwrap(AereArtifacts.artifact(named: "a2", projectID: project, profileID: profile))
        XCTAssertEqual(AereArtifacts.list(projectID: project, profileID: profile).map(\.handle), ["a2", "a1"])

        AereArtifacts.setPinned(foundation.id, true)
        store.flush()
        XCTAssertEqual(AereArtifacts.list(projectID: project, profileID: profile).map(\.handle), ["a1", "a2"])

        let listed = await run("list_artifacts", chat, [:])
        XCTAssertTrue(listed.text.contains("Pinned base: a1"), listed.text)
        XCTAssertTrue(listed.text.contains("pinned first, then newest first"), listed.text)
        XCTAssertTrue(listed.text.contains("a1 · Foundation · [pinned]"), listed.text)
        XCTAssertFalse(listed.text.contains("a2 · Newer draft · [pinned]"), listed.text)

        let shelf = ArtifactShelfModel(projectID: project, items: [
            ArtifactListItem(id: draft.id, number: 2, title: "Newer draft", kind: .doc, version: 1,
                             updatedAt: draft.updatedAt, chatKey: chat.projectKey, madeBy: "t1", isPinned: false),
            ArtifactListItem(id: foundation.id, number: 1, title: "Foundation", kind: .doc, version: 1,
                             updatedAt: foundation.updatedAt, chatKey: chat.projectKey, madeBy: "t1", isPinned: true),
        ])
        XCTAssertEqual(shelf.items.map(\.handle), ["a1", "a2"])
        XCTAssertTrue(shelf.items[0].spoken.contains("pinned"))

        // Reopen store and verify v36 `pinned` column persisted cleanly.
        store.close()
        AereArtifacts.resetForTests()
        let fresh = try await AereStore.open(at: dbURL).0
        defer { fresh.close() }
        AereArtifacts.load(from: fresh)
        await AereArtifacts.waitUntilLoaded()
        let reloaded = try XCTUnwrap(AereArtifacts.artifact(named: "a1", projectID: project, profileID: profile))
        XCTAssertTrue(reloaded.pinned)
        let reloadedDraft = try XCTUnwrap(AereArtifacts.artifact(named: "a2", projectID: project, profileID: profile))
        XCTAssertFalse(reloadedDraft.pinned)
    }

    func testRemoteWireRoundTripAndBackwardsCompatibility() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let item = RemoteArtifactItem(id: UUID(), number: 4, title: "System", kind: "design", version: 2,
                                      by: "t1", chat: UUID(), changed: Date(timeIntervalSince1970: 1_700_000_000),
                                      picture: 3, pinned: true)
        let decodedItem = try decoder.decode(RemoteArtifactItem.self, from: encoder.encode(item))
        XCTAssertEqual(decodedItem, item)
        XCTAssertTrue(decodedItem.isPinned)

        // Older host payload without `pinned`.
        let legacyItemJSON = Data("""
        {"id":"\(UUID().uuidString)","number":1,"title":"Old","kind":"page","version":1,"by":"t1","chat":"\(UUID().uuidString)","changed":0,"picture":0}
        """.utf8)
        let legacyItem = try decoder.decode(RemoteArtifactItem.self, from: legacyItemJSON)
        XCTAssertNil(legacyItem.pinned)
        XCTAssertFalse(legacyItem.isPinned)

        // `RemoteArtifact` with `pinned` + `coverage`.
        var remote = RemoteArtifact(.here)
        remote.pinned = true
        remote.coverage = RemoteArtifactCoverage(kind: "design", matched: 1, total: 2, items: [
            .init(group: "surfaces", name: "Desktop", matched: true),
            .init(group: "surfaces", name: "Mobile", matched: false),
        ])
        let decodedRemote = try decoder.decode(RemoteArtifact.self, from: encoder.encode(remote))
        XCTAssertEqual(decodedRemote, remote)
        XCTAssertEqual(decodedRemote.coverage?.pillText, "1/2")
        XCTAssertEqual(decodedRemote.coverage?.missing.map(\.name), ["Mobile"])

        // Older host `RemoteArtifact` without `pinned` or `coverage`.
        let legacyRemote = try decoder.decode(RemoteArtifact.self, from: Data(#"{"state":"here","title":"Legacy"}"#.utf8))
        XCTAssertFalse(legacyRemote.isPinned)
        XCTAssertNil(legacyRemote.coverage)

        // `RemoteArtifactEdit.pin` round-trip.
        let pinEdit = RemoteArtifactEdit.pin(true)
        XCTAssertEqual(try decoder.decode(RemoteArtifactEdit.self, from: encoder.encode(pinEdit)), pinEdit)
        let unpinEdit = RemoteArtifactEdit.pin(false)
        XCTAssertEqual(try decoder.decode(RemoteArtifactEdit.self, from: encoder.encode(unpinEdit)), unpinEdit)
    }

    // MARK: Spec loading & safety

    func testSpecLoadingPrefersProjectKitOverRepoFallbackAndHandlesBadFiles() throws {
        let repo = scratch.appendingPathComponent("repo", isDirectory: true)
        let aereDir = repo.appendingPathComponent(".aere", isDirectory: true)
        try FileManager.default.createDirectory(at: aereDir, withIntermediateDirectories: true)
        let project = makeProject(folder: repo)

        // Unconfigured: `.none`.
        XCTAssertEqual(ArtifactSpecStore.load(for: project).source, .none)
        XCTAssertNil(ArtifactSpecStore.summaryLine(for: project, profileID: profile))

        // Repo fallback `.aere/artifacts.json`.
        let repoSpec = """
        {"design":{"base":"a2","surfaces":["Desktop","Mobile"],"modes":["light","dark"]}}
        """
        try Data(repoSpec.utf8).write(to: aereDir.appendingPathComponent("artifacts.json"))
        let fromRepo = ArtifactSpecStore.load(for: project)
        XCTAssertEqual(fromRepo.source, .repoFallback)
        XCTAssertEqual(fromRepo.spec[.design]?.base, "a2")
        XCTAssertEqual(fromRepo.spec[.design]?.surfaces, ["Desktop", "Mobile"])

        // Malformed repo file never crashes or fails.
        try Data("{not valid json".utf8).write(to: aereDir.appendingPathComponent("artifacts.json"))
        XCTAssertEqual(ArtifactSpecStore.load(for: project).source, .none)

        // Oversized repo file (>64 KB) is safely ignored.
        let oversized = Data(repeating: 0x20, count: ArtifactSpecStore.maxFileBytes + 100)
        try oversized.write(to: aereDir.appendingPathComponent("artifacts.json"))
        XCTAssertEqual(ArtifactSpecStore.load(for: project).source, .none)

        // Restore valid repo fallback, then save a Project Kit spec — Project Kit wins.
        try Data(repoSpec.utf8).write(to: aereDir.appendingPathComponent("artifacts.json"))
        let kitSpec = ArtifactProjectSpec(specs: [
            "design": ArtifactKindSpec(base: "a7", mode: .requireOverride, surfaces: ["Cluster"]),
        ])
        XCTAssertTrue(ArtifactSpecStore.save(kitSpec, for: project))
        let fromKit = ArtifactSpecStore.load(for: project)
        XCTAssertEqual(fromKit.source, .projectKit)
        XCTAssertEqual(fromKit.spec[.design]?.base, "a7")
        XCTAssertEqual(fromKit.spec[.design]?.surfaces, ["Cluster"])
        XCTAssertEqual(fromKit.spec[.design]?.mode, .requireOverride)

        // Clearing Project Kit spec falls back to repo file again.
        XCTAssertTrue(ArtifactSpecStore.save(ArtifactProjectSpec(), for: project))
        XCTAssertEqual(ArtifactSpecStore.load(for: project).source, .repoFallback)
    }

    // MARK: Coverage evaluation

    func testCoverageMatchesCoversDialsFrameNamesHTMLMarkersAndMarkdownHeadings() {
        let designJSON = """
        {
          "pages": ["Tablet"],
          "frames": [
            {"name": "Main Screen", "file": "desktop-view.html", "width": 1280, "x": 0, "y": 0, "covers": ["Desktop 1440", "Empty state"]},
            {"name": "Compact", "file": "mobile.html", "width": 390, "x": 1400, "y": 0, "page": "Tablet"}
          ],
          "dials": [
            {"id": "theme", "name": "Theme", "kind": "choice", "value": "light", "options": ["light", "dark"]}
          ]
        }
        """
        let desktopHTML = """
        <html><head><style>@media (prefers-color-scheme: dark) { body { color: #fff; } }</style></head>
        <body><div data-surface="Kiosk" data-state="loading" data-mode="high-contrast"></div>
        <button>Error</button><div role="tab">Settings</div></body></html>
        """
        let designSpec = ArtifactKindSpec(
            surfaces: ["Desktop 1440", "Tablet", "Kiosk", "Missing Watch"],
            modes: ["light", "dark", "high-contrast"],
            states: ["empty", "loading", "error", "offline"]
        )
        let designCoverage = ArtifactSpecEvaluator.evaluate(designSpec, kind: .design, files: [
            ArtifactDesign.file: Data(designJSON.utf8),
            "desktop-view.html": Data(desktopHTML.utf8),
            "mobile.html": Data("<html></html>".utf8),
        ])
        XCTAssertEqual(designCoverage.items(in: "surfaces").filter(\.matched).map(\.name), ["Desktop 1440", "Tablet", "Kiosk"])
        XCTAssertEqual(designCoverage.items(in: "surfaces").filter { !$0.matched }.map(\.name), ["Missing Watch"])
        XCTAssertEqual(designCoverage.items(in: "modes").filter(\.matched).map(\.name), ["light", "dark", "high-contrast"])
        XCTAssertEqual(designCoverage.items(in: "states").filter(\.matched).map(\.name), ["empty", "loading", "error"])
        XCTAssertEqual(designCoverage.items(in: "states").filter { !$0.matched }.map(\.name), ["offline"])

        // Markdown headings for `doc`, ignoring fenced code blocks.
        let markdown = """
        ## Summary
        Some overview text.

        ```markdown
        ## Fake Heading Inside Code
        ```

        ### Trade-offs
        Option A vs B.
        """
        let docSpec = ArtifactKindSpec(sections: ["Summary", "Trade-offs", "Fake Heading Inside Code", "Open Questions"])
        let docCoverage = ArtifactSpecEvaluator.evaluate(docSpec, kind: .doc, files: ["doc.md": Data(markdown.utf8)])
        XCTAssertEqual(docCoverage.items.filter(\.matched).map(\.name), ["Summary", "Trade-offs"])
        XCTAssertEqual(docCoverage.items.filter { !$0.matched }.map(\.name), ["Fake Heading Inside Code", "Open Questions"])
    }

    // MARK: Factual vs require_override mode

    func testFactualModeSavesAndAppendsCoverageWhileRequireOverrideNeedsReason() async throws {
        let project = makeProject()
        let chat = makeChat(project: project)

        // Default factual mode: save succeeds and reports factual coverage.
        let factualSpec = ArtifactProjectSpec(specs: [
            "doc": ArtifactKindSpec(mode: .factual, sections: ["Summary", "Risks"]),
        ])
        ArtifactSpecStore.save(factualSpec, for: project)

        let factualSave = await run("create_artifact", chat, ["title": "RFC", "kind": "doc", "content": "## Summary\nHello."])
        XCTAssertFalse(factualSave.isError, factualSave.text)
        XCTAssertTrue(factualSave.text.contains("Spec coverage (doc): 1/2 sections matched (Summary); not detected: Risks."), factualSave.text)

        // Opt-in require_override mode: blocks save without skip_spec_reason.
        let strictSpec = ArtifactProjectSpec(specs: [
            "doc": ArtifactKindSpec(mode: .requireOverride, sections: ["Summary", "Risks"]),
        ])
        ArtifactSpecStore.save(strictSpec, for: project)

        let blocked = await run("create_artifact", chat, ["title": "Strict RFC", "kind": "doc", "content": "## Summary\nOnly summary."])
        XCTAssertTrue(blocked.isError, blocked.text)
        XCTAssertTrue(blocked.text.contains("require_override"), blocked.text)
        XCTAssertTrue(blocked.text.contains("Risks"), blocked.text)
        XCTAssertTrue(blocked.text.contains("skip_spec_reason"), blocked.text)
        XCTAssertNil(AereArtifacts.artifact(named: "a2", projectID: project, profileID: profile))

        // Passing skip_spec_reason saves intentionally and records reason on the version note.
        let overridden = await run("create_artifact", chat, [
            "title": "Quick sketch",
            "kind": "doc",
            "content": "## Summary\nSketch.",
            "skip_spec_reason": "quick draft",
        ])
        XCTAssertFalse(overridden.isError, overridden.text)
        XCTAssertTrue(overridden.text.contains("Override recorded: quick draft."), overridden.text)
        let saved = try XCTUnwrap(AereArtifacts.artifact(named: "a2", projectID: project, profileID: profile))
        XCTAssertEqual(AereArtifacts.version(1, of: saved.id)?.note, "Skipped spec: quick draft")

        // update_artifact & edit_artifact also honor require_override.
        let blockedEdit = await run("edit_artifact", chat, [
            "artifact": "a2",
            "note": "tweak",
            "edits": [["old_text": "Sketch.", "new_text": "Updated."]],
        ])
        XCTAssertTrue(blockedEdit.isError, blockedEdit.text)
        XCTAssertEqual(AereArtifacts.artifact(named: "a2", projectID: project, profileID: profile)?.latestVersion, 1)

        let allowedEdit = await run("edit_artifact", chat, [
            "artifact": "a2",
            "note": "tweak",
            "skip_spec_reason": "still drafting",
            "edits": [["old_text": "Sketch.", "new_text": "Updated."]],
        ])
        XCTAssertFalse(allowedEdit.isError, allowedEdit.text)
        let v2 = try XCTUnwrap(AereArtifacts.version(2, of: saved.id))
        XCTAssertTrue(v2.note.contains("skipped spec: still drafting"), v2.note)

        // Unconfigured project adds zero header in list_artifacts.
        let plainProject = makeProject()
        let plainChat = makeChat(project: plainProject)
        let emptyList = await run("list_artifacts", plainChat, [:])
        XCTAssertEqual(emptyList.text, "No artifacts yet. Make one with create_artifact.")
    }

    // MARK: Context budget verification

    func testToolDefinitionsAndSkillStayWithinBudget() throws {
        let names = ArtifactMCPTools.artifactTools + [ArtifactMCPTools.statusTool]
        let data = try JSONSerialization.data(withJSONObject: names.map(ArtifactMCPTools.definition), options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertLessThanOrEqual(data.count, 3_850, "the six definitions are \(data.count) bytes of JSON")
        XCTAssertLessThanOrEqual(ArtifactSkill.text.count, ProjectSkill.maxCharacters)
    }
}
