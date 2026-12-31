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

        // Malformed Project Kit JSON shapes must NOT suppress a valid repo fallback.
        let kitURL = ArtifactSpecStore.fileURL(for: project)
        try FileManager.default.createDirectory(at: kitURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        for badKit in [
            #"{"bogus":{"surfaces":["X"]}}"#,
            #"{"design":{"base":"not-a-handle"}}"#,
            #"{"design":{"mode":"invalid_mode"}}"#,
            #"{"design":{"surfaces":"Desktop"}}"#,
        ] {
            try Data(badKit.utf8).write(to: kitURL)
            let loaded = ArtifactSpecStore.load(for: project)
            XCTAssertEqual(loaded.source, .repoFallback, badKit)
            XCTAssertEqual(loaded.spec[.design]?.base, "a2", badKit)
        }

        // Valid empty `{}` Project Kit object IS recognized as an explicit Project Kit spec.
        try Data("{}".utf8).write(to: kitURL)
        let explicitEmpty = ArtifactSpecStore.load(for: project)
        XCTAssertEqual(explicitEmpty.source, .projectKit)
        XCTAssertTrue(explicitEmpty.spec.isEmpty)
    }

    func testRepoConfigRejectsIntermediateDirectorySymlink() throws {
        let outside = scratch.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(#"{"design":{"surfaces":["Escaped"]}}"#.utf8).write(to: outside.appendingPathComponent("artifacts.json"))

        let repo = scratch.appendingPathComponent("repo-symlink", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent(".aere"), withDestinationURL: outside)
        let project = makeProject(folder: repo)

        XCTAssertEqual(ArtifactSpecStore.load(for: project).source, .none)
    }

    func testRepoConfigRejectsSymlinkedProjectRoot() throws {
        let outside = scratch.appendingPathComponent("outside-root", isDirectory: true)
        let outsideAere = outside.appendingPathComponent(".aere", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideAere, withIntermediateDirectories: true)
        try Data(#"{"design":{"surfaces":["Escaped"]}}"#.utf8).write(to: outsideAere.appendingPathComponent("artifacts.json"))

        let symlinkRoot = scratch.appendingPathComponent("repo-root-link")
        try FileManager.default.createSymbolicLink(at: symlinkRoot, withDestinationURL: outside)
        let project = makeProject(folder: symlinkRoot)

        XCTAssertEqual(ArtifactSpecStore.load(for: project).source, .none)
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

        // Markdown headings for `doc`, ignoring fenced code blocks and 4-space indented code.
        let markdown = """
        ## Summary
        Some overview text.

        ```markdown
        ## Fake Heading Inside Code
        ```

            ## Indented Code Heading

        ### Trade-offs
        Option A vs B.
        """
        let docSpec = ArtifactKindSpec(sections: ["Summary", "Trade-offs", "Fake Heading Inside Code", "Indented Code Heading", "Open Questions"])
        let docCoverage = ArtifactSpecEvaluator.evaluate(docSpec, kind: .doc, files: ["doc.md": Data(markdown.utf8)])
        XCTAssertEqual(docCoverage.items.filter(\.matched).map(\.name), ["Summary", "Trade-offs"])
        XCTAssertEqual(docCoverage.items.filter { !$0.matched }.map(\.name), ["Fake Heading Inside Code", "Indented Code Heading", "Open Questions"])

        // Comments and <script>/<style> bodies must not cause false-positive HTML surface/state matches.
        let misleadingHTML = """
        <html>
        <head><style>/* data-surface="Ghost" */ button { color: red; }</style></head>
        <body>
        <!-- <div data-surface="Commented" data-state="fake-state"></div> -->
        <script>const html = '<div data-surface="Scripted"></div><button>FakeBtn</button>';</script>
        <div data-surface="Real"></div>
        </body>
        </html>
        """
        let strictHTMLSpec = ArtifactKindSpec(surfaces: ["Real", "Ghost", "Commented", "Scripted", "FakeBtn"], states: ["fake-state"])
        let strictHTMLCoverage = ArtifactSpecEvaluator.evaluate(strictHTMLSpec, kind: .design, files: ["page.html": Data(misleadingHTML.utf8)])
        XCTAssertEqual(strictHTMLCoverage.items.filter(\.matched).map(\.name), ["Real"])

        // Punctuation-only items are rejected at input and never auto-match.
        let punctuationSpec = ArtifactKindSpec(surfaces: ["!!!", "---", "Desktop"])
        XCTAssertEqual(punctuationSpec.surfaces, ["Desktop"])

        // Malformed HTML with many role="tab" markers and no closing '>' finishes quickly (forward-only O(n)).
        let malformed = String(repeating: "<div role=\"tab\" ", count: 2_000)
        let malformedCoverage = ArtifactSpecEvaluator.evaluate(ArtifactKindSpec(surfaces: ["Settings"]), kind: .design, files: ["bad.html": Data(malformed.utf8)])
        XCTAssertEqual(malformedCoverage.matched, 0)

        // Truncated opening tag without '>' must not satisfy requirements.
        let truncated = #"<div data-surface="Truncated""#
        let truncatedCoverage = ArtifactSpecEvaluator.evaluate(ArtifactKindSpec(surfaces: ["Truncated"]), kind: .design, files: ["trunc.html": Data(truncated.utf8)])
        XCTAssertEqual(truncatedCoverage.matched, 0)

        // Commented or scripted prefers-color-scheme must not satisfy dark mode; CSS comments must not either.
        let fakeScheme = """
        <html><head><style>/* @media (prefers-color-scheme: dark) {} */</style></head>
        <body><!-- prefers-color-scheme: dark --><script>const m = "prefers-color-scheme: dark";</script></body></html>
        """
        let schemeCoverage = ArtifactSpecEvaluator.evaluate(ArtifactKindSpec(modes: ["dark"]), kind: .design, files: ["scheme.html": Data(fakeScheme.utf8)])
        XCTAssertEqual(schemeCoverage.matched, 0)

        // Deeply nested distinct custom elements with role="tab" stay strictly O(n) via bounded capture stack.
        let nestedOpen = (0..<500).map { "<x-\($0) role=\"tab\">" }.joined()
        let nestedClose = (0..<500).reversed().map { "</x-\($0)>" }.joined()
        let nestedCoverage = ArtifactSpecEvaluator.evaluate(ArtifactKindSpec(surfaces: ["NestedLabel"]), kind: .design, files: ["nested.html": Data((nestedOpen + "NestedLabel" + nestedClose).utf8)])
        XCTAssertLessThanOrEqual(nestedCoverage.matched, 1)

        // Inline style declarations past byte 160 must still be scanned for color-scheme.
        let longPrefix = String(repeating: "--x: 1px; ", count: 25)
        let longInlineStyle = "<html><body><div style=\"\(longPrefix)color-scheme: dark;\"></div></body></html>"
        let inlineCoverage = ArtifactSpecEvaluator.evaluate(ArtifactKindSpec(modes: ["dark"]), kind: .design, files: ["inline.html": Data(longInlineStyle.utf8)])
        XCTAssertEqual(inlineCoverage.matched, 1)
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
        XCTAssertTrue(blocked.text.contains("skip_spec_reason"), blocked.text)
        let fencedSplit = blocked.text.components(separatedBy: "<untrusted")
        XCTAssertEqual(fencedSplit.count, 2, "missing spec names must be wrapped inside an untrusted fence")
        XCTAssertFalse(fencedSplit[0].contains("Risks"), "checklist names must not appear outside the untrusted fence")
        XCTAssertTrue(fencedSplit[1].contains("Risks"), "missing item must still appear inside the untrusted fence")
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
            "note": String(repeating: "very long ordinary note ", count: 8) + " (skipped spec: still drafting)",
            "skip_spec_reason": "still drafting",
            "edits": [["old_text": "Sketch.", "new_text": "Updated."]],
        ])
        XCTAssertFalse(allowedEdit.isError, allowedEdit.text)
        let v2 = try XCTUnwrap(AereArtifacts.version(2, of: saved.id))
        XCTAssertTrue(v2.note.hasSuffix("(skipped spec: still drafting)"), v2.note)

        // Unchanged save must NOT claim Override recorded.
        let unchangedEdit = await run("update_artifact", chat, [
            "artifact": "a2",
            "note": "same",
            "skip_spec_reason": "unused reason",
            "content": "## Summary\nUpdated.",
        ])
        XCTAssertFalse(unchangedEdit.isError, unchangedEdit.text)
        XCTAssertFalse(unchangedEdit.text.contains("Override recorded"), unchangedEdit.text)

        // Complete save must NOT record or claim an override note.
        let completeUpdate = await run("update_artifact", chat, [
            "artifact": "a2",
            "note": "finished",
            "skip_spec_reason": "unused reason",
            "content": "## Summary\nDone.\n## Risks\nNone.",
        ])
        XCTAssertFalse(completeUpdate.isError, completeUpdate.text)
        XCTAssertFalse(completeUpdate.text.contains("Override recorded"), completeUpdate.text)
        XCTAssertEqual(AereArtifacts.version(3, of: saved.id)?.note, "finished")

        // Factual mode must NOT claim Override recorded on update.
        ArtifactSpecStore.save(factualSpec, for: project)
        let factualUpdate = await run("update_artifact", chat, [
            "artifact": "a2",
            "note": "factual pass",
            "skip_spec_reason": "ignored in factual mode",
            "content": "## Summary\nOnly summary again.",
        ])
        XCTAssertFalse(factualUpdate.isError, factualUpdate.text)
        XCTAssertFalse(factualUpdate.text.contains("Override recorded"), factualUpdate.text)
        XCTAssertEqual(AereArtifacts.version(4, of: saved.id)?.note, "factual pass")

        // Unconfigured project adds zero header in list_artifacts.
        let plainProject = makeProject()
        let plainChat = makeChat(project: plainProject)
        let emptyList = await run("list_artifacts", plainChat, [:])
        XCTAssertEqual(emptyList.text, "No artifacts yet. Make one with create_artifact.")
    }

    func testCoverageVersionMatchingAndRemotePinCapabilityGuard() async throws {
        let cov = RemoteArtifactCoverage(kind: "design", matched: 1, total: 2, items: [
            .init(group: "surfaces", name: "Desktop", matched: true),
            .init(group: "surfaces", name: "Mobile", matched: false),
        ], version: 3, stamp: "sha-v3")
        XCTAssertTrue(cov.matches(version: 3, stamp: "sha-v3", latestVersion: 3))
        XCTAssertFalse(cov.matches(version: 2, stamp: "sha-v2", latestVersion: 3))
        XCTAssertFalse(cov.matches(version: 3, stamp: "sha-other", latestVersion: 3))

        // Older host payload without version/stamp matches only latestVersion.
        let legacyCov = RemoteArtifactCoverage(kind: "design", matched: 1, total: 2, items: [])
        XCTAssertTrue(legacyCov.matches(version: 3, stamp: nil, latestVersion: 3))
        XCTAssertFalse(legacyCov.matches(version: 2, stamp: nil, latestVersion: 3))

        // RemoteArtifactStore guards absent pin capability at the transport boundary.
        let offline = RemoteArtifactStore(machine: UUID(), machineName: "Mini")
        let refusal = await offline.setPinned(UUID(), true, in: UUID())
        XCTAssertEqual(refusal, "Update Aere on Mini to pin artifacts.")

        // Remote unpin reconciles against authoritative list even when metadata still holds stale pinned: true.
        let store = RemoteArtifactStore(machine: UUID(), machineName: "Mini")
        let project = UUID(), artID = UUID()
        var currentPinned = false
        store.itemsOverride = { _ in
            [RemoteArtifactItem(id: artID, number: 1, title: "Deck", kind: "slides", version: 2,
                                by: "t1", chat: UUID(), changed: Date(), picture: 0, pinned: currentPinned ? true : nil)]
        }
        store.editOverride = { edit, _, _ in
            if case .pin(let value) = edit { currentPinned = value }
            return nil
        }
        store.fetchOverride = { _, _ in
            var reply = RemoteArtifact(.here)
            reply.title = "Deck"
            reply.kind = "slides"
            reply.version = 2
            reply.pinned = true
            return reply
        }
        _ = await store.fetchInfo(artID, in: project, force: true)
        currentPinned = true
        XCTAssertTrue(store.artifactModel(artID)?.pinned == true)
        let unpinErr = await store.setPinned(artID, false, in: project)
        XCTAssertNil(unpinErr)
        XCTAssertFalse(store.artifactModel(artID)?.pinned == true)

        // Failed pin edit clears pending state back to authoritative list rather than resurrecting an older pending value.
        currentPinned = false
        store.editOverride = { _, _, _ in "network error" }
        let failErr = await store.setPinned(artID, true, in: project)
        XCTAssertEqual(failErr, "network error")
        XCTAssertFalse(store.artifactModel(artID)?.pinned == true)
    }

    func testViewerCacheHitCancelsSupersededCoverageEvaluation() async throws {
        let project = makeProject()
        let chat = makeChat(project: project)
        let created = await run("create_artifact", chat, ["title": "Spec Race", "kind": "doc", "content": "## Summary\nBody."])
        XCTAssertFalse(created.isError, created.text)
        let artifact = try XCTUnwrap(AereArtifacts.artifact(named: "a1", projectID: project, profileID: profile))

        let specA = ArtifactProjectSpec(specs: ["doc": ArtifactKindSpec(sections: ["Summary", "MissingA"])])
        let specB = ArtifactProjectSpec(specs: ["doc": ArtifactKindSpec(sections: ["Summary", "MissingB"])])
        let viewer = ArtifactViewerView(place: .tab)
        defer { viewer.close() }

        // Populate cache for spec A.
        XCTAssertTrue(ArtifactSpecStore.save(specA, for: project))
        viewer.show(artifact.id)
        let loadedA = await waitUntil(timeout: 2) { viewer.coveragePill.coverage?.missing.map(\.name) == ["MissingA"] }
        XCTAssertTrue(loadedA)

        // Switch to spec B (starts async evaluation), then immediately restore spec A (cache hit) before B finishes.
        XCTAssertTrue(ArtifactSpecStore.save(specB, for: project))
        viewer.refreshBar()
        XCTAssertTrue(ArtifactSpecStore.save(specA, for: project))
        viewer.refreshBar()
        let neverB = await waitUntil(timeout: 0.2) { viewer.coveragePill.coverage?.missing.map(\.name) == ["MissingB"] }
        XCTAssertFalse(neverB)

        XCTAssertEqual(viewer.coveragePill.coverage?.missing.map(\.name), ["MissingA"])
    }

    // MARK: Context budget verification

    func testToolDefinitionsAndSkillStayWithinBudget() throws {
        let names = ArtifactMCPTools.artifactTools + [ArtifactMCPTools.statusTool]
        let plainData = try JSONSerialization.data(withJSONObject: names.map { ArtifactMCPTools.definition($0) }, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertLessThanOrEqual(plainData.count, 3_533, "plain/default artifact defs gained unexpected bytes: \(plainData.count)")
        let overrideData = try JSONSerialization.data(withJSONObject: names.map { ArtifactMCPTools.definition($0, includeSpecOverride: true) }, options: [.sortedKeys, .withoutEscapingSlashes])
        XCTAssertLessThanOrEqual(overrideData.count, 3_850, "the six definitions with override are \(overrideData.count) bytes of JSON")
        XCTAssertLessThanOrEqual(ArtifactSkill.text.count, ProjectSkill.maxCharacters)
    }
}
