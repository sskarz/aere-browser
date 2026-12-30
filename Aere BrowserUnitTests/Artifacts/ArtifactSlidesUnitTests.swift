//
//  ArtifactSlidesUnitTests.swift
//  Aere BrowserUnitTests
//
//  Slides (docs/features/designs.md): how they are kept, the PowerPoint file, and presenting them.
//

import AereAgentKit
import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class ArtifactSlidesUnitTests: XCTestCase {
    private var scratch: URL!

    override func setUp() async throws {
        try await super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-slides-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = scratch
    }

    override func tearDown() async throws {
        ArtifactPresenter.current?.end()
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = nil
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    private static func page(_ title: String) -> Data {
        Data("<!doctype html><html><body style=\"margin: 0; height: 100vh; background: #12443f; color: #fff\"><h1 style=\"position: absolute; left: 80px; top: 60px; margin: 0\">\(title)</h1><a id=\"next\" style=\"position: absolute; left: 0; top: 600px; width: 200px; height: 100px\" href=\"3.html\">On</a></body></html>".utf8)
    }

    private func make() async throws -> AereArtifact {
        let maker = ArtifactMaker(profileID: UUID(), projectID: nil, chatKey: UUID(), label: "chat", agent: "codex")
        let pages = ["1.html": Self.page("Winter"), "2.html": Self.page("Prices"), "3.html": Self.page("End")]
        return try await AereArtifacts.create(title: "Shop", kind: .slides, summary: "", payload: ArtifactFiles.settled(design: pages, isSlides: true), by: maker)
    }

    func testSlidesStandInTheOrderOfTheirNamesAndAreAlwaysSlides() throws {
        func design(_ files: [String: Data]) throws -> ArtifactDesign {
            ArtifactDesign(reading: try ArtifactFiles.settled(design: files, isSlides: true).files[ArtifactDesign.file])
        }
        let page = Self.page("One")
        let plain = try design(["slide-10.html": page, "slide-2.html": page, "slide-1.html": page])
        XCTAssertEqual(plain.frames.map(\.file), ["slide-1.html", "slide-2.html", "slide-10.html"])
        // An agent that wrote it like a design, with places and sizes, still made slides.
        let given = try design(["a.html": page, "b.html": page, ArtifactDesign.file: Data(#"{"frames":[{"file":"b.html","width":390,"x":900},{"file":"a.html"}],"notes":[{"x":1,"y":1,"text":"Hi"}]}"#.utf8)])
        XCTAssertTrue(given.isSlides)
        XCTAssertEqual(given.frames.map(\.file), ["b.html", "a.html"])
        XCTAssertEqual(given.frames.map(\.width), [1_280, 1_280])
        XCTAssertEqual(given.frames.map(\.height), [720, 720])
        XCTAssertTrue(given.notes.isEmpty)
        // And a design isn't slides, whatever its file says.
        let not = try ArtifactFiles.settled(design: ["a.html": page, ArtifactDesign.file: Data(#"{"slides":true,"frames":[{"file":"a.html"}]}"#.utf8)])
        XCTAssertFalse(ArtifactDesign(reading: not.files[ArtifactDesign.file]).isSlides)
        XCTAssertEqual(try ArtifactFiles.payload(content: "<h1>One</h1>", kind: .slides).files.keys.sorted(), [ArtifactDesign.file, "slide-1.html"])
    }

    func testPowerPointHasTheWordsAndAPictureWithoutThem() async throws {
        let artifact = try await make(), version = try XCTUnwrap(AereArtifacts.version(1, of: artifact.id))
        XCTAssertEqual(ArtifactExport.formats(artifact, version: version, fileCount: 4).first, .powerPoint)
        XCTAssertEqual(ArtifactExport.fileExtension(.powerPoint, entry: version.entry), "pptx")

        let drawing = ArtifactDrawing(artifact, version, file: "1.html", design: ArtifactDesign(reading: ArtifactFiles.data(artifact.id, version: 1, file: ArtifactDesign.file, storage: scratch)))
        defer { drawing.end() }
        try await drawing.stand()
        let before = try await drawing.png(), words = try await drawing.takeWords(), after = try await drawing.png()
        XCTAssertEqual(words.map { $0.runs.map(\.text).joined() }, ["Winter", "On"])
        XCTAssertEqual(words.first?.x, 80)
        XCTAssertNotEqual(before, after)

        let url = scratch.appendingPathComponent("Shop.pptx")
        try await ArtifactExport.write(artifact, version: version, as: .powerPoint, webView: nil, to: url)
        let file = try Data(contentsOf: url)
        XCTAssertEqual(file.prefix(4), Data([0x50, 0x4B, 3, 4]))
        for part in ["ppt/slides/slide3.xml", "<a:t>Prices</a:t>"] { XCTAssertNotNil(file.range(of: Data(part.utf8)), part) }
    }

    // MARK: Presenting

    private func press(_ character: String, _ code: UInt16) throws {
        let window = try XCTUnwrap(ArtifactPresenter.current?.window)
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)))
    }

    func testKeysTurnTheSlidesAndEscapeEnds() async throws {
        let artifact = try await make()
        var ended: String?
        ArtifactPresenter.start(artifact.id, version: 1, files: ["1.html", "2.html", "3.html"], at: "2.html", over: nil) { ended = $0 }
        let presenter = try XCTUnwrap(ArtifactPresenter.current)
        XCTAssertEqual(presenter.surface.webView != nil, true)
        try press("\u{F703}", 124)
        XCTAssertEqual(presenter.file, "3.html")
        try press(" ", 49)
        XCTAssertEqual(presenter.file, "3.html", "it stays on the last one")
        try press("\u{F72C}", 116)
        try press("\u{F702}", 123)
        XCTAssertEqual(presenter.file, "1.html")
        XCTAssertNil(ended)
        try press("\u{1B}", 53)
        XCTAssertEqual(ended, "1.html")
        XCTAssertNil(ArtifactPresenter.current)
        XCTAssertNil(presenter.surface.webView)
    }

    func testASlideFillsTheScreenInItsOwnShape() {
        let stage = ArtifactPresenterStage(surface: ArtifactSurfaceView(frame: .zero))
        stage.frame = NSRect(x: 0, y: 0, width: 2_560, height: 1_664)
        stage.layoutSubtreeIfNeeded()
        XCTAssertEqual(stage.subviews.first?.frame, NSRect(x: 0, y: 112, width: 2_560, height: 1_440))
    }
}
