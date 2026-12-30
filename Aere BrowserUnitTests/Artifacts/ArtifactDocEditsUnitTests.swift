//
//  ArtifactDocEditsUnitTests.swift
//  Aere BrowserUnitTests
//

import AereAgentKit
@testable import Aere_Browser
import AppKit
import WebKit
import XCTest

/// (docs/features/designs.md, "Docs") A doc the person types in: what they type is one version per sitting beside an agent's, on the Mac and
/// from a phone. What the page itself does is tested in tools/canvas/doc.test.mjs.
@MainActor
final class ArtifactDocEditsUnitTests: AereUnitTestCase {
    private var scratch: URL!
    private let profileID = UUID(), project = UUID()

    override func setUp() async throws {
        try await super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-doc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = scratch
    }

    override func tearDown() async throws {
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = nil
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    private static let plan = "# Plan\n\nOpen at eight.\n\nClose at six.\n"
    private var maker: ArtifactMaker { ArtifactMaker(profileID: profileID, projectID: project, chatKey: project, label: "chat", agent: "codex") }

    private func make() async throws -> AereArtifact {
        try await AereArtifacts.create(title: "Plan", kind: .doc, summary: "", payload: ArtifactPayload(files: ["doc.md": Data(Self.plan.utf8)], entry: "doc.md"), by: maker)
    }

    private func text(_ artifact: AereArtifact, _ version: Int) -> String {
        String(decoding: ArtifactFiles.data(artifact.id, version: version, file: "doc.md", storage: AereArtifacts.storage) ?? Data(), as: UTF8.self)
    }

    private func sha(_ artifact: AereArtifact, _ version: Int) -> String { AereArtifacts.version(version, of: artifact.id)?.sha256 ?? "" }

    private func agentSaves(_ artifact: AereArtifact, _ old: String, _ new: String) async throws {
        _ = try await AereArtifacts.edit(artifact.id, note: "Later", by: maker) { payload, _ in
            var payload = payload
            payload.files["doc.md"] = Data(String(decoding: payload.files["doc.md"] ?? Data(), as: UTF8.self).replacingOccurrences(of: old, with: new).utf8)
            return payload
        }
    }

    private func typed(_ old: String, _ new: String, in text: String) -> ArtifactDesign.Change { .init(design: Data(text.replacingOccurrences(of: old, with: new).utf8), files: [:]) }

    func testASittingIsOneVersionAndAnAgentsChangeStays() async throws {
        let artifact = try await make(), base = Data(Self.plan.utf8)
        let first = try await ArtifactDesignEdits.save(artifact.id, typed("eight", "nine", in: Self.plan), steps: 1, base: base, known: sha(artifact, 1), from: self)
        XCTAssertEqual(first.version.version, 2)
        XCTAssertTrue(first.isAlone)
        let mine = text(artifact, 2)
        let second = try await ArtifactDesignEdits.save(artifact.id, typed("Open", "We open", in: mine), steps: 2, base: Data(mine.utf8), known: first.version.sha256, from: self)
        XCTAssertEqual(second.version.version, 2, "the same sitting")
        XCTAssertEqual(second.version.note, ArtifactDesignEdits.note(3))
        XCTAssertEqual(second.version.entry, "doc.md")
        XCTAssertEqual(text(artifact, 2), "# Plan\n\nWe open at nine.\n\nClose at six.\n")

        // An agent saves while the person types on what was there before.
        let before = text(artifact, 2)
        try await agentSaves(artifact, "six", "seven")
        let third = try await ArtifactDesignEdits.save(artifact.id, typed("nine", "ten", in: before), steps: 1, base: Data(before.utf8), known: second.version.sha256, from: self)
        XCTAssertEqual(third.version.version, 4)
        XCTAssertFalse(third.isAlone)
        XCTAssertEqual(text(artifact, 4), "# Plan\n\nWe open at ten.\n\nClose at seven.\n")
    }

    func testAnAgentReadsWhatThePersonTypedBeforeItWritesOverIt() async throws {
        let artifact = try await make(), chat = UUID()
        await ArtifactDesignEdits.read(artifact, version: 1, file: "doc.md", by: chat)
        let isFree = await ArtifactDesignEdits.unseen(artifact, by: chat)
        XCTAssertNil(isFree)
        _ = try await ArtifactDesignEdits.save(artifact.id, typed("eight", "nine", in: Self.plan), steps: 1, base: Data(Self.plan.utf8), known: sha(artifact, 1), from: self)
        let now = try XCTUnwrap(AereArtifacts.artifact(artifact.id))
        let why = await ArtifactDesignEdits.unseen(now, by: chat)
        XCTAssertTrue(why?.contains("read_artifact") == true, why ?? "nil")
        await ArtifactDesignEdits.read(now, version: 2, file: "doc.md", by: chat)
        let isSeen = await ArtifactDesignEdits.unseen(now, by: chat)
        XCTAssertNil(isSeen)
    }

    func testAReadThatWasCutIsntTheWholeDoc() async throws {
        let artifact = try await make(), chat = UUID()
        let long = Self.plan + "\n" + String(repeating: "word ", count: ArtifactLimits.readCharacters / 5) + "\n"
        _ = try await ArtifactDesignEdits.save(artifact.id, typed(Self.plan, long, in: Self.plan), steps: 1, base: Data(Self.plan.utf8), known: sha(artifact, 1), from: self)
        let now = try XCTUnwrap(AereArtifacts.artifact(artifact.id))
        await ArtifactDesignEdits.read(now, version: 2, file: "doc.md", by: chat)
        let why = await ArtifactDesignEdits.unseen(now, by: chat)
        XCTAssertEqual(why, "The person changed a1. It is too long to be read whole, but edit_artifact can change it.")
    }

    func testAPhoneTypesInIt() async throws {
        let artifact = try await make(), first = await RemoteHostArtifacts.look(artifact.id)
        XCTAssertEqual(first.isTypedIn, true)
        let served = try XCTUnwrap(ArtifactSchemeHandler.served(ArtifactRules.designFile, of: artifact.id, version: 1, kind: .doc, entry: "doc.md", storage: AereArtifacts.storage))
        let state = try JSONDecoder().decode(RemoteDesignState.self, from: served.data)
        XCTAssertEqual(state.design, Self.plan)
        XCTAssertTrue(state.html?.contains("data-at=\"0-1\"") == true, state.html ?? "nil")

        let change = RemoteDesignEdit.Change(design: Self.plan.replacingOccurrences(of: "eight", with: "nine"), base: Self.plan, on: first.stamp ?? "")
        let problem = await RemoteHostArtifacts.save(change, to: artifact.id)
        XCTAssertNil(problem)
        let second = await RemoteHostArtifacts.look(artifact.id)
        XCTAssertEqual(second.version, 2)
        XCTAssertEqual(second.change, change.id)
        XCTAssertEqual(text(artifact, 2), change.design)
    }

    /// The real page: a key makes a version, nothing is loaded again, and an agent's change comes to it.
    func testTypingInTheViewer() async throws {
        let artifact = try await make()
        let view = ArtifactViewerView(place: .tab)
        view.profileID = profileID
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        view.layoutSubtreeIfNeeded()
        view.show(artifact.id)
        let ready = await waitUntil(timeout: 15) { view.surface.canvas?.isReady == true }
        XCTAssertTrue(ready)
        let canvas = try XCTUnwrap(view.surface.canvas)
        var isEditable = false
        let isOpen = await waitUntil {
            canvas.view.evaluateJavaScript("document.querySelector('main.doc').isContentEditable", in: nil, in: .page) { isEditable = (try? $0.get()) as? Bool ?? false }
            return isEditable
        }
        XCTAssertTrue(isOpen)
        canvas.call("""
        const words = document.querySelector('main.doc p').firstChild;
        getSelection().setBaseAndExtent(words, words.length, words, words.length);
        document.execCommand('insertText', false, ' Sharp.');
        aereCanvas.flush();
        """)
        let saved = await waitUntil(timeout: 10) { view.version == 2 }
        XCTAssertTrue(saved)
        XCTAssertEqual(text(artifact, 2), "# Plan\n\nOpen at eight. Sharp.\n\nClose at six.\n")
        XCTAssertTrue(view.surface.canvas === canvas, "it shows that already")
        XCTAssertNil(view.toast)

        try await agentSaves(artifact, "six", "seven")
        let changed = await waitUntil(timeout: 15) { view.version == 3 && view.surface.canvas !== canvas && view.surface.canvas?.isReady == true && !view.surface.isReplacing }
        XCTAssertTrue(changed)
        XCTAssertNotNil(view.toast)
        view.close()
    }
}
