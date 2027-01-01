@testable import Aere_Browser
import AppKit
import XCTest

/// (Agent experience PR C) The artifact viewer without a window: its address, following and picking versions, the update
/// toast's Undo, deleted and other-profile states, deleting with Undo, the widths beside the chat and the exports.
@MainActor
final class ArtifactViewerUnitTests: AereUnitTestCase {
    private var scratch: URL!
    private let profileID = UUID()
    private let chatKey = UUID()

    override func setUp() async throws {
        try await super.setUp()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-viewer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = scratch
    }

    override func tearDown() async throws {
        ArtifactDesignComments.resetForTests()
        ArtifactComments.resetForTests()
        ArtifactDeletion.resetForTests()
        AereArtifacts.resetForTests()
        AereArtifacts.storageOverride = nil
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    private func maker(_ label: String = "t1") -> ArtifactMaker {
        ArtifactMaker(profileID: profileID, projectID: nil, chatKey: chatKey, label: label, agent: "codex")
    }

    private func make(_ content: String = "<h1>One</h1>", kind: ArtifactKind = .page, title: String = "Pricing page") async throws -> AereArtifact {
        try await AereArtifacts.create(title: title, kind: kind, summary: "", payload: ArtifactFiles.payload(content: content, kind: kind), by: maker())
    }

    private func update(_ id: UUID, _ content: String, note: String = "") async throws {
        _ = try await AereArtifacts.update(id, payload: ArtifactFiles.payload(content: content, kind: .page), note: note, title: nil, summary: nil, by: maker())
    }

    private func viewer(_ place: ArtifactViewerView.Place = .besideChat) -> ArtifactViewerView {
        let viewer = ArtifactViewerView(place: place)
        viewer.profileID = profileID
        viewer.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        return viewer
    }

    func testAddress() throws {
        let project = UUID(), id = UUID()
        let address = try XCTUnwrap(ArtifactAddress(URL(string: "aere://artifact/\(project.uuidString.lowercased())/\(id.uuidString)")))
        XCTAssertEqual(address.place, .project(project))
        XCTAssertEqual(address.item, .id(id))
        XCTAssertEqual(ArtifactAddress(URL(string: "AERE://artifact/chats/a4")), ArtifactAddress(URL(string: "aere://artifact/chats/a4")))
        XCTAssertEqual(ArtifactAddress(URL(string: "aere://artifact/aere-site/a4"))?.place, .named("aere-site"))
        XCTAssertEqual(ArtifactAddress(URL(string: "aere://artifact/aere-site/a4"))?.item, .number(4))
        for bad in ["aere://artifact/chats", "aere://artifact/chats/x", "aere://artifact/a/b/c", "aere://settings/chats/a1", "https://artifact/chats/a1",
                    "aere://artifact/chats/a0", "aere://user@artifact/chats/a1"] {
            XCTAssertNil(ArtifactAddress(URL(string: bad)), bad)
        }
        XCTAssertTrue(ArtifactAddress.isAere(URL(string: "Aere://anything")))
        XCTAssertFalse(ArtifactAddress.isAere(URL(string: "aere-artifact://x")))
        XCTAssertFalse(ExtensionManager.isOpenableByExtension(URL(string: "aere://artifact/chats/a1")))
        XCTAssertEqual(ArtifactAddress.slug("Aere Site: 2"), "aere-site-2")
    }

    func testAddressResolvesByIDAndNumber() async throws {
        let artifact = try await make()
        XCTAssertEqual(ArtifactAddress(artifact.tabURL)?.resolve(profileID: profileID)?.id, artifact.id)
        XCTAssertEqual(ArtifactAddress(URL(string: "aere://artifact/chats/a1"))?.resolve(profileID: profileID)?.id, artifact.id)
        XCTAssertNil(ArtifactAddress(URL(string: "aere://artifact/chats/a1"))?.resolve(profileID: UUID()), "numbers are per profile")
        XCTAssertNil(ArtifactAddress(URL(string: "aere://artifact/no-such/a1"))?.resolve(profileID: profileID))
    }

    func testFollowsTheLatestAndUndoShowsTheVersionBefore() async throws {
        let artifact = try await make()
        let view = viewer()
        view.show(artifact.id)
        XCTAssertEqual(view.version, 1)
        XCTAssertNil(view.toast)
        try await update(artifact.id, "<h1>Two</h1>", note: "Tighter hero")
        XCTAssertEqual(view.version, 2)
        XCTAssertEqual(view.toast?.message, "Updated to v2 by t1 · “Tighter hero”")
        XCTAssertEqual(view.versionButton.title, "v2")
        view.toast?.onUndo?()
        XCTAssertEqual(view.version, 1)
        XCTAssertFalse(view.followsLatest)
        XCTAssertEqual(AereArtifacts.artifact(artifact.id)?.latestVersion, 2, "Undo changes this view only")
        try await update(artifact.id, "<h1>Three</h1>")
        XCTAssertEqual(view.version, 1, "a picked version stays")
        view.pick(3)
        XCTAssertTrue(view.followsLatest)
        view.close()
    }

    func testVersionMenuAndMakeLatest() async throws {
        let artifact = try await make()
        try await update(artifact.id, "<h1>Two</h1>", note: "Tighter hero")
        let view = viewer()
        view.show(artifact.id, version: 1)
        XCTAssertFalse(view.followsLatest)
        let menu = try XCTUnwrap(view.versionMenu())
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.artifact.version.2")?.title, "v2 · t1 · Tighter hero · now")
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.artifact.version.1")?.state, .on)
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.artifact.makeLatest")?.isEnabled, true)
        view.makeShownLatest()
        _ = await waitUntil { view.version == 3 }
        XCTAssertEqual(view.version, 3)
        XCTAssertTrue(view.followsLatest)
        let made = try XCTUnwrap(AereArtifacts.version(3, of: artifact.id))
        XCTAssertEqual(made.note, "Back to v1")
        XCTAssertEqual(made.madeBy, "you")
        XCTAssertEqual(view.versionMenu()?.item(withIdentifier: "aere.menu.artifact.makeLatest")?.isEnabled, false)
        view.close()
    }

    func testDeleteHidesThenUndoOrGone() async throws {
        let artifact = try await make()
        try await update(artifact.id, "<h1>Two</h1>")
        let view = viewer()
        view.show(artifact.id)
        ArtifactDeletion.begin(artifact.id, in: nil)
        XCTAssertNil(AereArtifacts.artifact(artifact.id))
        XCTAssertNil(view.version)
        XCTAssertNotNil(AereArtifacts.all[artifact.id], "only hidden until the 8 s pass")
        XCTAssertTrue(ArtifactDeletion.undo(artifact.id))
        XCTAssertEqual(view.version, 2, "Undo shows it again")

        ItemUndo.seconds = 0.05
        ArtifactDeletion.begin(artifact.id, in: nil)
        _ = await waitUntil { AereArtifacts.all[artifact.id] == nil }
        XCTAssertNil(AereArtifacts.all[artifact.id])
        XCTAssertFalse(ArtifactDeletion.undo(artifact.id))
        view.close()
    }

    func testQuitRemovesTheFilesOfAPendingDelete() async throws {
        let artifact = try await make()
        let folder = ArtifactFiles.folder(artifact.id, version: 1, storage: AereArtifacts.storage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        ArtifactDeletion.begin(artifact.id, in: nil)
        ArtifactDeletion.finishAllForQuit()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(ArtifactDeletion.pending.isEmpty)
    }

    func testAnotherProfilesArtifactNeverShows() async throws {
        let artifact = try await make()
        let view = viewer()
        view.profileID = UUID()
        view.show(artifact.id)
        XCTAssertNil(view.version)
        XCTAssertNil(view.artifact)
        XCTAssertEqual(view.message, "This artifact is in another profile")
        view.close()
    }

    func testNothingIsCalledDeletedBeforeTheArtifactsAreRead() {
        XCTAssertFalse(AereArtifacts.isLoaded)
        let view = viewer(.tab)
        view.show(UUID())
        XCTAssertNil(view.version)
        XCTAssertNil(view.message, "a restored tab waits for the store")
        view.close()
    }

    func testRenameAndDuplicate() async throws {
        let artifact = try await make()
        let view = viewer()
        view.show(artifact.id)
        view.titleLabel.onDoubleClick?()
        XCTAssertTrue(view.isRenaming)
        view.renameField.stringValue = "Plans"
        XCTAssertTrue(view.control(view.renameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(AereArtifacts.artifact(artifact.id)?.title, "Plans")
        XCTAssertEqual(AereArtifacts.artifact(artifact.id)?.latestVersion, 1, "a rename makes no version")
        view.beginRename()
        view.renameField.stringValue = "Other"
        XCTAssertTrue(view.control(view.renameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(AereArtifacts.artifact(artifact.id)?.title, "Plans")
        view.duplicate()
        _ = await waitUntil { AereArtifacts.all.count >= 2 && view.artifactID != artifact.id }
        XCTAssertEqual(view.artifact?.title, "Plans copy")
        XCTAssertEqual(view.artifact?.number, 2)
        view.close()
    }

    func testWidthsBesideTheChat() {
        XCTAssertEqual(ProjectDeskView.viewerWidth(desk: 1_400, window: 1_700), 770)
        XCTAssertEqual(ProjectDeskView.viewerWidth(desk: 920, window: 1_200), 500, "the chat keeps 420")
        XCTAssertEqual(ProjectDeskView.viewerWidth(desk: 880, window: 1_150), 880, "both don't fit: the viewer covers the chat")
        XCTAssertEqual(ProjectDeskView.viewerWidth(desk: 1_000, window: 700), 1_000)
    }

    func testPageWidthSwitchShowsOnlyWhilePlaying() async throws {
        let artifact = try await make()
        let view = viewer()
        view.show(artifact.id)
        XCTAssertTrue(view.isCanvas, "legacy pages open on the unified canvas")
        XCTAssertFalse(view.offersWidths, "Edit mode uses the canvas zoom/fit")
        view.playing = "index.html"
        view.refreshBar()
        XCTAssertTrue(view.offersWidths, "Play mode offers viewport widths")
        view.setPageWidth(.desktop)
        XCTAssertEqual(view.surface.layoutWidth, 1_280)
        view.endPlay()
        XCTAssertFalse(view.offersWidths)
        let doc = try await make("# Hi", kind: .doc)
        view.setFrameSize(NSSize(width: 700, height: 600))
        view.show(doc.id)
        XCTAssertFalse(view.offersWidths)
        view.close()
    }

    func testUnifiedPageCanvasModeToggle() async throws {
        let page = try await make("<meta name=\"viewport\" content=\"width=390\"><h1>Hi</h1>", kind: .page)
        let view = viewer()
        view.show(page.id)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.isCanvas)
        XCTAssertFalse(view.modeToggle.isHidden)
        XCTAssertTrue(view.playButton.isHidden, "slides use playButton; pages and designs use Interact/Edit/Comment toggle")
        XCTAssertEqual(view.canvasMode, .interact, "boards open interactive by default")
        XCTAssertEqual(view.modeToggle.mode, .interact)
        XCTAssertEqual(view.modeToggle.activeLabelText, "Interact")
        XCTAssertGreaterThan(view.modeToggle.frame.minY, view.topBarHeight, "Option C palette floats at bottom, keeping top bar clear")
        XCTAssertEqual(view.modeToggle.frame.midY, view.surface.frame.maxY - 16 - ArtifactCanvasModeToggle.capsuleHeight / 2 + ArtifactCanvasModeToggle.shadowOffset / 2, accuracy: 2)
        XCTAssertEqual(view.modeToggle.accessibilityIdentifier(), "aere.artifact.mode")
        XCTAssertEqual(view.modeToggle.button(for: .interact)?.accessibilityIdentifier(), "aere.artifact.mode.interact")
        XCTAssertEqual(view.modeToggle.button(for: .edit)?.accessibilityIdentifier(), "aere.artifact.mode.edit")
        XCTAssertEqual(view.modeToggle.button(for: .comment)?.accessibilityIdentifier(), "aere.artifact.mode.comment")
        XCTAssertEqual(view.modeToggle.button(for: .interact)?.accessibilityValue() as? String, "1")
        XCTAssertEqual(view.modeToggle.button(for: .edit)?.accessibilityValue() as? String, "0")
        XCTAssertEqual(ArtifactCanvasModeToggle.tooltip(for: .interact), "Interact (1)")
        XCTAssertEqual(ArtifactCanvasModeToggle.tooltip(for: .edit), "Edit (2)")
        XCTAssertEqual(ArtifactCanvasModeToggle.tooltip(for: .comment), "Comment (3)")
        XCTAssertEqual(view.modeToggle.zoomButton.accessibilityIdentifier(), "aere.artifact.zoom")
        XCTAssertEqual(view.modeToggle.zoomButton.title, "100%")
        XCTAssertEqual(view.modeToggle.zoomButton.accessibilityLabel(), "Zoom 100%")

        view.modeToggle.zoomPercent = 88
        XCTAssertEqual(view.modeToggle.zoomButton.title, "88%")
        XCTAssertEqual(view.modeToggle.zoomButton.accessibilityLabel(), "Zoom 88%")
        view.modeToggle.zoomPercent = 999
        XCTAssertEqual(view.modeToggle.zoomPercent, 400)
        view.modeToggle.zoomPercent = 1
        XCTAssertEqual(view.modeToggle.zoomPercent, 3)

        var didResetZoom = false
        view.modeToggle.onResetZoom = { didResetZoom = true }
        view.modeToggle.zoomButton.performClick(nil)
        XCTAssertTrue(didResetZoom, "clicking the zoom readout resets/fits the canvas")

        XCTAssertNil(view.modeToggle.badgeText, "badge stays hidden with zero comments")
        view.modeToggle.commentCount = 3
        XCTAssertEqual(view.modeToggle.badgeText, "3")
        XCTAssertTrue(view.modeToggle.button(for: .comment)?.accessibilityHelp()?.contains("3 open comments") == true)
        view.modeToggle.commentCount = 120
        XCTAssertEqual(view.modeToggle.badgeText, "99+")
        view.modeToggle.commentCount = 0
        XCTAssertNil(view.modeToggle.badgeText)

        view.setCanvasMode(.edit)
        XCTAssertEqual(view.canvasMode, .edit)
        XCTAssertEqual(view.modeToggle.mode, .edit)
        XCTAssertEqual(view.modeToggle.activeLabelText, "Edit")
        XCTAssertEqual(view.modeToggle.button(for: .edit)?.accessibilityValue() as? String, "1")
        XCTAssertEqual(view.modeToggle.button(for: .interact)?.accessibilityValue() as? String, "0")
        view.setCanvasMode(.comment)
        XCTAssertEqual(view.canvasMode, .comment)
        XCTAssertEqual(view.modeToggle.mode, .comment)
        XCTAssertEqual(view.modeToggle.activeLabelText, "Comment")
        XCTAssertEqual(view.modeToggle.button(for: .comment)?.accessibilityValue() as? String, "1")
        XCTAssertTrue(view.pageTabsView.isHidden, "single-page designs hide page tabs")

        if let key1 = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "1", charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18) {
            view.keyDown(with: key1)
            XCTAssertEqual(view.canvasMode, .interact)
        }
        if let cmd2 = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil, characters: "2", charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19) {
            view.keyDown(with: cmd2)
            XCTAssertEqual(view.canvasMode, .interact, "modified number keys must not switch canvas mode")
        }
        if let key2 = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "2", charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19) {
            view.keyDown(with: key2)
            XCTAssertEqual(view.canvasMode, .edit)
        }
        if let key3 = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "3", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: 20) {
            view.keyDown(with: key3)
            XCTAssertEqual(view.canvasMode, .comment)
        }

        // Open ArtifactComments update the Option C badge count automatically.
        let artifact = try XCTUnwrap(AereArtifacts.artifact(page.id))
        let place = try XCTUnwrap(ArtifactDesignPlace(["frame": "page", "name": "Page", "at": [0.5, 0.5], "on": [0.5, 0.5]]))
        _ = ArtifactDesignComments.add(place, "Tighter spacing", to: artifact, version: 1)
        view.refreshBar()
        XCTAssertEqual(view.openCommentCount, 1)
        XCTAssertEqual(view.modeToggle.badgeText, "1")

        view.designPages = ["Mac", "iPhone", "Rust"]
        view.activeDesignPage = "Mac"
        view.refreshBar()
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.pageTabsView.isHidden, "designs with >= 2 pages show page tabs")
        view.selectDesignPage("iPhone")
        XCTAssertEqual(view.activeDesignPage, "iPhone")

        let slides = try await make("<h1>Slide 1</h1>", kind: .slides, title: "Deck")
        view.show(slides.id)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.modeToggle.isHidden)
        XCTAssertFalse(view.playButton.isHidden)

        // Compact collapse on narrow viewers and rounded-capsule hit isolation.
        view.show(page.id)
        view.setFrameSize(NSSize(width: 210, height: 600))
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.modeToggle.isCompact, "mode label collapses when viewer pane cannot fit full capsule")
        XCTAssertLessThanOrEqual(view.modeToggle.frame.width, view.surface.frame.width)
        let outsideCorner = NSPoint(x: view.modeToggle.frame.minX + 1, y: view.modeToggle.frame.minY + 1)
        XCTAssertNil(view.modeToggle.hitTest(outsideCorner), "rounded corner outside capsule passes through to canvas")
        let insideCenter = NSPoint(x: view.modeToggle.frame.midX, y: view.modeToggle.frame.midY - ArtifactCanvasModeToggle.shadowOffset / 2)
        XCTAssertNotNil(view.modeToggle.hitTest(insideCenter), "capsule interior captures events")
        view.close()
    }

    func testExportFormatsAndFiles() async throws {
        let page = try await make()
        let version = try XCTUnwrap(AereArtifacts.version(1, of: page.id))
        XCTAssertEqual(ArtifactExport.formats(page, version: version, fileCount: 1), [.html, .pdf, .png])
        XCTAssertEqual(ArtifactExport.formats(page, version: version, fileCount: 3), [.folder, .pdf, .png])
        let file = scratch.appendingPathComponent("out.html")
        try await ArtifactExport.write(page, version: version, as: .html, webView: nil, to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "<h1>One</h1>")
        do {
            try await ArtifactExport.write(page, version: version, as: .pdf, webView: nil, to: file)
            XCTFail("a PDF needs the view")
        } catch {}

        let copied = await ArtifactExport.copy(page, version: version)
        XCTAssertTrue(copied)
        XCTAssertEqual(URLCopier.pasteboard.string(forType: .string), "<h1>One</h1>")

        let folder = scratch.appendingPathComponent("Site", isDirectory: true)
        let payload = ArtifactPayload(files: ["index.html": Data("a".utf8), "img/a.txt": Data("b".utf8)], entry: "index.html")
        try ArtifactExport.writeFolder(payload, to: folder)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("img/a.txt"), encoding: .utf8), "b")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path).filter { $0.hasPrefix(".") }, [], "no leftover")

        // (SEC-R3) A folder already there (the name is the artifact's title, an agent's choice) is never replaced.
        let mine = scratch.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: mine.appendingPathComponent("letter.txt"))
        do {
            try ArtifactExport.writeFolder(payload, to: mine)
            XCTFail("an existing folder is refused")
        } catch let refusal as ArtifactRefusal {
            XCTAssertTrue(refusal.text.contains("“Documents”"), refusal.text)
        }
        XCTAssertEqual(try String(contentsOf: mine.appendingPathComponent("letter.txt"), encoding: .utf8), "keep", "what was there stays")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mine.appendingPathComponent("index.html").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path).filter { $0.hasPrefix(".") }, [], "no leftover")
    }

    func testPictureOfAPDF() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 50)
        let ctx = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(box)
        ctx.endPDFPage()
        ctx.closePDF()
        let png = try ArtifactExport.picture(ofPDF: data as Data)
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(image.pixelsWide, 200)
        XCTAssertEqual(image.pixelsHigh, 100)
        XCTAssertEqual(Double(try XCTUnwrap(image.colorAt(x: 100, y: 50)).redComponent), 1, accuracy: 0.05)
    }
}
