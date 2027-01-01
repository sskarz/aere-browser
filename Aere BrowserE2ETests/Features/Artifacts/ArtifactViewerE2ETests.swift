@testable import Aere_Browser
import AereAgentKit
import AppKit
import WebKit
import XCTest

/// (Agent experience PR C) An artifact's own tab: `aere://artifact/…` opened from code and typed, its title and icon, live
/// updates with Undo, rename, versions, Share, deleting with Undo, and the tab after a relaunch. Beside the chat:
/// AgentPaneE2ETests+ArtifactViewer.swift. design.md "The viewer", mockup 15.
final class ArtifactViewerE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        addTeardownBlock {
            MainActor.assumeIsolated {
                ArtifactDeletion.resetForTests()
            }
        }
    }

    private func makeArtifact(_ browser: BrowserWindowController, content: String = "<h1>One</h1>", title: String = "Pricing page") async throws -> AereArtifact {
        let loaded = await waitUntil { AereArtifacts.isLoaded }
        XCTAssertTrue(loaded, "the store's artifacts are read at launch")
        return try await AereArtifacts.create(title: title, kind: .page, summary: "", payload: ArtifactFiles.payload(content: content, kind: .page),
                                              by: maker(browser))
    }

    private func maker(_ browser: BrowserWindowController) -> ArtifactMaker {
        ArtifactMaker(profileID: browser.currentSpace.profileID, projectID: nil, chatKey: UUID(), label: "t1", agent: "codex")
    }

    private func update(_ artifact: AereArtifact, _ content: String, note: String, _ browser: BrowserWindowController) async throws {
        _ = try await AereArtifacts.update(artifact.id, payload: ArtifactFiles.payload(content: content, kind: .page), note: note,
                                           title: nil, summary: nil, by: maker(browser))
    }

    func testTheTabOpensFollowsUpdatesAndUndoes() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let artifact = try await makeArtifact(browser)
        browser.openArtifact(artifact.id)  // no chat fills the window: its own tab
        let tab = try XCTUnwrap(browser.selectedTab as? ArtifactTab)
        let viewer = try XCTUnwrap(tab.viewer)
        window.layoutIfNeeded()
        XCTAssertEqual(tab.state.url, artifact.tabURL)
        XCTAssertEqual(tab.state.title, "Pricing page")
        XCTAssertNotNil(tab.state.favicon)
        XCTAssertEqual(viewer.version, 1)
        XCTAssertTrue(viewer.window === window, "the card shows the viewer")
        XCTAssertEqual(viewer.titleLabel.stringValue, "aere://artifact/chats/a1")
        XCTAssertNotNil(driver.findView(identifier: "aere.artifact.versions", in: window))
        XCTAssertTrue(viewer.closeButton.isHidden, "the tab has its own close")

        // Again, and by its short address: the same tab.
        let count = browser.workspace.visibleTabItems(in: browser.currentSpace).count
        browser.openArtifactTab(artifact.id)
        browser.openAereAddress(try XCTUnwrap(URL(string: "aere://artifact/chats/a1")))
        XCTAssertEqual(browser.workspace.visibleTabItems(in: browser.currentSpace).count, count)

        try await update(artifact, "<h1>Two</h1>", note: "Yearly price line", browser)
        XCTAssertEqual(viewer.version, 2)
        XCTAssertEqual(viewer.toast?.message, "Updated to v2 by t1 · “Yearly price line”")
        XCTAssertNotNil(driver.findView(identifier: "aere.artifactUpdatedToast.undo", in: window))
        viewer.toast?.onUndo?()
        XCTAssertEqual(viewer.version, 1)
        XCTAssertFalse(viewer.followsLatest)

        // "Make v1 the Latest" copies it forward and follows it.
        let make = try XCTUnwrap(viewer.versionMenu()?.item(withIdentifier: "aere.menu.artifact.makeLatest"))
        XCTAssertEqual(make.title, "Make v1 the Latest")
        viewer.makeShownLatest()
        let made = await waitUntil { viewer.version == 3 }
        XCTAssertTrue(made)
        XCTAssertEqual(AereArtifacts.version(3, of: artifact.id)?.note, "Back to v1")

        // A rename reaches the tab's title.
        viewer.beginRename()
        viewer.renameField.stringValue = "Plans"
        viewer.endRename(commit: true)
        XCTAssertEqual(tab.state.title, "Plans")
        XCTAssertEqual(browser.workspace.items[tab.id]?.displayTitle, "Plans")
    }

    /// ⌘+ on a non-canvas artifact's tab (a doc) is its page's own zoom, there again when it is opened again.
    /// Unified canvas artifacts (a page or a design) zoom their own canvas instead.
    func testTheZoomKeysZoomAnArtifactAndADesign() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        func press(_ key: String) { XCTAssertTrue(driver.sendKeyEquivalent(characters: key, modifierFlags: .command, in: window)) }
        let loaded = await waitUntil { AereArtifacts.isLoaded }
        XCTAssertTrue(loaded, "the store's artifacts are read at launch")
        let doc = try await AereArtifacts.create(title: "Notes", kind: .doc, summary: "", payload: ArtifactFiles.payload(content: "# One", kind: .doc),
                                                 by: maker(browser))
        browser.openArtifactTab(doc.id)
        var tab = try XCTUnwrap(browser.selectedTab as? ArtifactTab)
        press("=")
        press("=")
        window.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(tab.viewer?.surface.webView).pageZoom, 1.25, accuracy: 0.001)
        browser.closeTab(id: tab.id)
        browser.openArtifactTab(doc.id)
        tab = try XCTUnwrap(browser.selectedTab as? ArtifactTab)
        let isKept = await waitUntil { abs((tab.viewer?.surface.zoom ?? 1) - 1.25) < 0.001 }
        XCTAssertTrue(isKept)
        press("0")

        let page = try await makeArtifact(browser)
        let files = ["cart.html": Data("<!doctype html><h1>Cart</h1>".utf8)]
        let design = try await AereArtifacts.create(title: "Shop", kind: .design, summary: "", payload: ArtifactFiles.settled(design: files), by: maker(browser))
        for artifact in [page, design] {
            browser.openArtifactTab(artifact.id)
            let surface = try XCTUnwrap((browser.selectedTab as? ArtifactTab)?.viewer?.surface)
            let isReady = await waitUntil(timeout: 10) { surface.canvas?.isReady == true }
            XCTAssertTrue(isReady, artifact.kind.rawValue)
            let canvas = try XCTUnwrap(surface.canvas)
            func zoom() async throws -> Double {
                let view = try await canvas.view.callAsyncJavaScript("return aereCanvas.view().zoom", contentWorld: .page)
                return try XCTUnwrap(view as? Double)
            }
            let whole = try await zoom()
            press("=")
            let larger = try await zoom()
            XCTAssertEqual(larger, whole * 1.25, accuracy: 0.001, artifact.kind.rawValue)
            XCTAssertEqual(canvas.view.pageZoom, 1, accuracy: 0.001, artifact.kind.rawValue)
            press("0")
            let again = try await zoom()
            XCTAssertEqual(again, whole, accuracy: 0.001, artifact.kind.rawValue)
        }
    }

    /// (2026-12-29) What was changed in a design a moment before ⌘Q is stored before Aere quits; a page that hangs doesn't hold it up.
    func testQuittingWaitsForTheLastChangeOfADesign() async throws {
        let browser = try browser
        let files = ["cart.html": Data("<!doctype html><h1>Cart</h1>".utf8)]
        let design = try await AereArtifacts.create(title: "Shop", kind: .design, summary: "", payload: ArtifactFiles.settled(design: files), by: maker(browser))
        browser.openArtifactTab(design.id)
        let surface = try XCTUnwrap((browser.selectedTab as? ArtifactTab)?.viewer?.surface)
        let isReady = await waitUntil(timeout: 10) { surface.canvas?.isReady == true }
        XCTAssertTrue(isReady)
        let canvas = try XCTUnwrap(surface.canvas)
        func words() async throws -> String {
            let latest = try XCTUnwrap(AereArtifacts.artifact(design.id)?.latestVersion)
            let row = try XCTUnwrap(AereArtifacts.version(latest, of: design.id))
            let payload = try ArtifactFiles.payload(of: design.id, version: latest, entry: row.entry, storage: AereArtifacts.storage)
            return String(decoding: payload.files[ArtifactDesign.file] ?? Data(), as: UTF8.self)
        }
        func quit() async -> Bool {
            var isDone = false
            XCTAssertTrue(ArtifactCanvas.saveAllForQuit { isDone = true })
            XCTAssertFalse(isDone, "it answers later")
            return await waitUntil(timeout: 4) { isDone }
        }
        // As the person's own hand adds a note, a moment ago.
        _ = try await canvas.view.callAsyncJavaScript("""
            canvas.addNote(10, 10);
            const area = document.querySelector('.note textarea');
            area.value = 'Bigger, please';
            area.dispatchEvent(new Event('input'));
            """, contentWorld: .page)
        let isStored = await quit()
        XCTAssertTrue(isStored)
        let kept = try await words()
        XCTAssertTrue(kept.contains("Bigger, please"), kept)

        canvas.view.evaluateJavaScript("{ const end = Date.now() + 5000; while (Date.now() < end); }", completionHandler: nil)
        let isLetGo = await quit()
        XCTAssertTrue(isLetGo)
    }

    /// (Managing things) At once, with Undo and no question. Its menus are in the standard order, with Rename.
    func testDeletingHidesAndUndoes() async throws {
        let browser = try browser
        let artifact = try await makeArtifact(browser)
        browser.openArtifactTab(artifact.id)
        let tab = try XCTUnwrap(browser.selectedTab as? ArtifactTab)
        let viewer = try XCTUnwrap(tab.viewer)

        let more = try XCTUnwrap(viewer.moreMenu())
        XCTAssertEqual(more.items.map(\.title).filter { !$0.isEmpty }, ["Pin", "Duplicate", "Rename…", "Delete Artifact"])
        XCTAssertEqual(ItemMenuRule.problems(in: more, needs: [.rename, .delete]), [])
        try press("aere.menu.artifact.delete", in: more)
        XCTAssertNil(AereArtifacts.artifact(artifact.id))
        XCTAssertEqual(viewer.message, "This artifact was deleted")
        XCTAssertFalse(viewer.messageCloseButton.isHidden)
        let toast = try XCTUnwrap(browser.undoToasts.last)
        XCTAssertEqual(toast.message, "Deleted Pricing page")
        toast.onUndo?()
        XCTAssertNil(viewer.message)
        XCTAssertEqual(viewer.version, 1)

        ItemUndo.seconds = 0.1
        browser.deleteArtifact(artifact.id)
        let gone = await waitUntil { AereArtifacts.all[artifact.id] == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(viewer.message, "This artifact was deleted")
        viewer.messageCloseButton.performClick(nil)
        let closed = await waitUntil { browser.workspace.items[tab.id] == nil }
        XCTAssertTrue(closed, "Close closes the tab")
    }

    func testTheTabComesBackAfterARelaunch() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID)
        var browser = try browser
        let artifact = try await makeArtifact(browser)
        browser.openArtifactTab(artifact.id)
        let id = try XCTUnwrap(browser.selectedTab?.id)
        let named = await waitUntil { browser.workspace.items[id]?.title == "Pricing page" }
        XCTAssertTrue(named)
        browser.workspace.saveSession()

        _ = relaunchSession(storageID: storageID)
        browser = try self.browser
        let item = try XCTUnwrap(browser.workspace.items[id], "the tab is restored")
        XCTAssertEqual(item.url, artifact.tabURL)
        XCTAssertEqual(item.displayTitle, "Pricing page")
        browser.selectTab(id: id)
        let tab = try XCTUnwrap(browser.selectedTab as? ArtifactTab)
        let shown = await waitUntil { tab.viewer?.version == 1 }
        XCTAssertTrue(shown, "it shows once the artifacts are read; message: \(tab.viewer?.message ?? "none")")
        XCTAssertNotNil(tab.state.favicon)
    }

    func testTypedAddressesAndWebTabs() async throws {
        let browser = try browser
        let artifact = try await makeArtifact(browser)
        let web = browser.openTab(url: fixtureServer.primaryBaseURL)
        // Typed over a web page: a tab of its own, the page stays.
        browser.commit(.init(kind: .address, title: "", subtitle: "", action: .open(artifact.tabURL)), mode: .currentTab)
        XCTAssertEqual((browser.selectedTab as? ArtifactTab)?.artifactID, artifact.id)
        XCTAssertFalse(web.state.url.map(ArtifactAddress.isAere) ?? false)
        // And a web address typed over an artifact.
        let artifactTab = try XCTUnwrap(browser.selectedTab as? ArtifactTab)
        browser.commit(.init(kind: .address, title: "", subtitle: "", action: .open(fixtureServer.primaryBaseURL)), mode: .currentTab)
        XCTAssertTrue(browser.selectedTab is WebKitTab)
        XCTAssertEqual(artifactTab.state.url, artifact.tabURL)
        // An address that names nothing.
        browser.openAereAddress(try XCTUnwrap(URL(string: "aere://settings")))
        XCTAssertEqual((browser.selectedTab as? ArtifactTab)?.viewer?.message, "There’s no artifact at this address.")
    }

    func testAWebPageCantOpenAnArtifact() async throws {
        let browser = try browser
        let artifact = try await makeArtifact(browser)
        let address = artifact.tabURL.absoluteString
        fixtureServer.registerRoute("/artifact-link") { _ in
            .html("<a id='plain' href='\(address)'>a</a><a id='blank' target='_blank' href='\(address)'>b</a><iframe id='f'></iframe>")
        }
        let tab = try XCTUnwrap(browser.openTab(url: fixtureServer.primaryBaseURL.appendingPathComponent("artifact-link")) as? WebKitTab)
        let loaded = await waitUntil { !tab.state.isLoading && tab.webView?.url?.path == "/artifact-link" }
        XCTAssertTrue(loaded)
        let before = browser.workspace.visibleTabItems(in: browser.currentSpace).count
        let blocked = tab.blockedNavigationCount
        for script in ["document.getElementById('plain').click()", "location.href = '\(address)'", "window.open('\(address)')",
                       "document.getElementById('blank').click()", "document.getElementById('f').src = '\(address)'"] {
            _ = try? await tab.webView?.evaluateJavaScript(script + "; 1")
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertGreaterThan(tab.blockedNavigationCount, blocked)
        XCTAssertEqual(browser.workspace.visibleTabItems(in: browser.currentSpace).count, before)
        XCTAssertEqual(tab.webView?.url?.path, "/artifact-link")
        XCTAssertNil(tab.state.pendingPrompt, "nor is it offered to another app")
        tab.load(artifact.tabURL)
        XCTAssertEqual(tab.webView?.url?.path, "/artifact-link")
    }

    func testShareSavesThroughTheSeamAndCopies() async throws {
        let browser = try browser
        let artifact = try await makeArtifact(browser)
        browser.openArtifactTab(artifact.id)
        let viewer = try XCTUnwrap((browser.selectedTab as? ArtifactTab)?.viewer)
        let engine = AereAppController.shared.engine
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-save-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock {
            MainActor.assumeIsolated { engine.savePanelResponder = nil }
            try? FileManager.default.removeItem(at: folder)
        }
        engine.savePanelResponder = { folder.appendingPathComponent($0.suggestedFilename) }
        let menu = try XCTUnwrap(viewer.shareMenu(fileCount: 1))
        let save = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.artifact.save.html"))
        _ = save.target?.perform(save.action, with: save)
        let file = folder.appendingPathComponent("Pricing page.html")
        let saved = await waitUntil { FileManager.default.fileExists(atPath: file.path) }
        XCTAssertTrue(saved)
        XCTAssertEqual(engine.savePanelRequests.last?.purpose, .artifact)
        let copy = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.artifact.copy"))
        _ = copy.target?.perform(copy.action, with: copy)
        let copied = await waitUntil { URLCopier.pasteboard.string(forType: .string) == "<h1>One</h1>" }
        XCTAssertTrue(copied)
        let reveal = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.artifact.reveal"))
        _ = reveal.target?.perform(reveal.action, with: reveal)
        XCTAssertEqual(ArtifactExport.lastRevealed?.lastPathComponent, "index.html")
    }

    func testAnotherProfileAndPrivateWindowsRefuse() async throws {
        let browser = try browser
        _ = await waitUntil { AereArtifacts.isLoaded }
        let other = ArtifactMaker(profileID: UUID(), projectID: nil, chatKey: UUID(), label: "chat", agent: "codex")
        let artifact = try await AereArtifacts.create(title: "Theirs", kind: .page, summary: "", payload: ArtifactFiles.payload(content: "<p>x</p>", kind: .page), by: other)
        let count = browser.workspace.visibleTabItems(in: browser.currentSpace).count
        browser.openArtifact(artifact.id)
        XCTAssertEqual(browser.workspace.visibleTabItems(in: browser.currentSpace).count, count)
        XCTAssertEqual(browser.rootView.pageNotice.message, "That artifact is in another profile.")
        // Typed all the same: the tab says so and names nothing.
        browser.openAereAddress(artifact.tabURL)
        let tab = try XCTUnwrap(browser.selectedTab as? ArtifactTab)
        XCTAssertEqual(tab.viewer?.message, "This artifact is in another profile")
        XCTAssertNotEqual(tab.state.title, "Theirs")
    }
}
