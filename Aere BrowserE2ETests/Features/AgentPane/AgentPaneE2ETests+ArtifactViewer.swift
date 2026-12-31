@testable import Aere_Browser
import AppKit
import WebKit
import XCTest

/// (Agent experience PR C) The artifact viewer beside a project's chat (mockup 13): its place and widths, the panel folding
/// behind it and coming back over it, Esc, Open in tab and a narrow window. Its own tab: ArtifactViewerE2ETests.
extension AgentPaneE2ETests {
    func testArtifactOpensBesideTheChatAndThePanelFoldsBehind() async throws {
        _ = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        let project = paneMakeProject(controller, space.id, folders: [], name: "Aere Site")
        ProjectSides.set(.agents, for: space.id)
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        let loaded = await waitUntil { AereArtifacts.isLoaded }
        XCTAssertTrue(loaded)
        let maker = ArtifactMaker(profileID: space.profileID, projectID: project.id, chatKey: UUID(), label: "t1", agent: "codex")
        let artifact = try await AereArtifacts.create(title: "Pricing page", kind: .page, summary: "",
                                                      payload: ArtifactFiles.payload(content: "<h1>One</h1>", kind: .page), by: maker)
        let desk = controller.projectDesk
        desk.panelShown = true
        controller.refreshProjectDesk()
        XCTAssertTrue(desk.panelVisible)

        controller.openArtifact(artifact.id)
        window.layoutIfNeeded()
        let viewer = try XCTUnwrap(controller.artifactViewer)
        XCTAssertEqual(viewer.frame.width, (desk.bounds.width * 0.55).rounded(), accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(desk.chatView).frame.width, desk.bounds.width - viewer.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(desk.chatView).frame.width, 420)
        XCTAssertEqual(viewer.topBarHeight, desk.header.frame.height, "one band across the chat and the viewer")
        XCTAssertFalse(desk.panelVisible, "the panel folds behind")
        XCTAssertTrue(desk.panelShown, "the window's own setting stays")
        for id in ["aere.artifact.title", "aere.artifact.versions", "aere.artifact.openInTab", "aere.artifact.share",
                   "aere.artifact.more", "aere.artifact.close"] {
            XCTAssertEqual(driver.findView(identifier: id, in: window)?.isHiddenOrHasHiddenAncestor, false, id)
        }

        // The panel button brings it back over the viewer.
        XCTAssertTrue(controller.perform(.toggleProjectPanel))
        window.layoutIfNeeded()
        XCTAssertTrue(desk.panelVisible)
        XCTAssertTrue(desk.threadsPanel.isOverlay)
        XCTAssertTrue(controller.perform(.toggleProjectPanel))
        XCTAssertFalse(desk.panelVisible)

        // Esc: the rename field, then the viewer; the panel is back.
        viewer.beginRename()
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertFalse(viewer.isRenaming)
        XCTAssertNotNil(controller.artifactViewer)
        XCTAssertTrue(controller.projectPageEscape())
        XCTAssertNil(controller.artifactViewer)
        XCTAssertTrue(desk.panelVisible)

        // Under 760 pt it covers the chat, with "← Chat".
        controller.openArtifact(artifact.id)
        desk.windowWidthOverride = 740
        desk.needsLayout = true
        window.layoutIfNeeded()
        let narrow = try XCTUnwrap(controller.artifactViewer)
        narrow.layoutSubtreeIfNeeded()
        XCTAssertEqual(narrow.frame.width, desk.bounds.width)
        XCTAssertFalse(narrow.backButton.isHidden)
        XCTAssertTrue(narrow.closeButton.isHidden)
        narrow.backButton.onPress?()
        XCTAssertNil(controller.artifactViewer)
        desk.windowWidthOverride = nil

        // Open in tab: the Tabs side, and the viewer closes.
        controller.openArtifact(artifact.id)
        controller.artifactViewer?.openInTabButton.performClick(nil)
        let tab = try XCTUnwrap(controller.selectedTab as? ArtifactTab)
        XCTAssertEqual(tab.state.title, "Pricing page · Aere Site")
        XCTAssertEqual(tab.viewer?.titleLabel.stringValue, "aere://artifact/aere-site/a1")
        XCTAssertNil(desk.viewer)
    }

    func testInteractiveDesignShowsPageTabsAndSwitchesPages() async throws {
        _ = paneRig()
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectSpaces.resetForTests()
                for id in Array(AereArtifacts.all.keys) { AereArtifacts.delete(id) }
            }
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-design-home-\(UUID().uuidString)", isDirectory: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        let project = paneMakeProject(controller, space.id, folders: [], name: "Aere Site")
        ProjectSides.set(.agents, for: space.id)
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        _ = try await paneCoordinator(controller, space.id)
        let loaded = await waitUntil { AereArtifacts.isLoaded }
        XCTAssertTrue(loaded)

        let designJSON = """
        {"pages":["Mac","iPhone","Rust"],"frames":[
          {"id":"mac","name":"Mac Viewer","file":"mac.html","width":920,"height":560,"x":0,"y":0,"page":"Mac"},
          {"id":"iphone","name":"iPhone Canvas","file":"iphone.html","width":390,"height":760,"x":0,"y":0,"page":"iPhone"},
          {"id":"rust","name":"Rust App","file":"rust.html","width":920,"height":560,"x":0,"y":0,"page":"Rust"}
        ]}
        """
        func board(_ title: String, _ accent: String) -> Data {
            Data("""
            <!doctype html><html><head><meta charset="utf-8"><style>
            :root{--accent:\(accent)}
            body{margin:0;padding:32px;font:16px/1.4 -apple-system,sans-serif;background:#faf8f4;color:#171717}
            .pill{display:inline-block;padding:8px 14px;border-radius:999px;border:1.5px solid #171717;background:var(--accent);color:#fff;font-weight:600;cursor:pointer}
            .state{margin-top:18px;padding:18px;border-radius:12px;border:1.5px solid #171717;background:#fff}
            </style></head><body>
            <h1>\(title)</h1>
            <button class="pill" id="btn" onclick="this.textContent='Live JS clicked ✓'">Try live control</button>
            <div class="state">Interactive board · opaque sandbox</div>
            </body></html>
            """.utf8)
        }
        let files: [String: Data] = [
            "design.json": Data(designJSON.utf8),
            "mac.html": board("Mac Viewer", "#2563eb"),
            "iphone.html": board("iPhone Canvas", "#16a34a"),
            "rust.html": board("Rust App", "#ea580c"),
        ]
        let maker = ArtifactMaker(profileID: space.profileID, projectID: project.id, chatKey: UUID(), label: "t1", agent: "codex")
        let artifact = try await AereArtifacts.create(title: "Unified Canvas", kind: .design, summary: "",
                                                      payload: ArtifactPayload(files: files, entry: "mac.html"), by: maker)
        controller.openArtifact(artifact.id)
        window.layoutIfNeeded()
        let viewer = try XCTUnwrap(controller.artifactViewer)
        let ready = await waitUntil(timeout: 10) { viewer.surface.canvas?.isReady == true }
        XCTAssertTrue(ready)

        XCTAssertEqual(viewer.canvasMode, .interact)
        XCTAssertEqual(viewer.designPages, ["Mac", "iPhone", "Rust"])
        XCTAssertEqual(viewer.activeDesignPage, "Mac")
        XCTAssertFalse(viewer.pageTabsView.isHidden)
        XCTAssertEqual(viewer.modeToggle.frame.width, 204, accuracy: 0.5)

        var macReady = false
        for _ in 0..<80 {
            let mode = try? await viewer.surface.webView?.evaluateJavaScript("document.querySelector('.cv')?.dataset.mode") as? String
            let sandbox = try? await viewer.surface.webView?.evaluateJavaScript("document.querySelector('.fr[data-frame=\"mac\"] iframe')?.getAttribute('sandbox')") as? String
            let macHidden = try? await viewer.surface.webView?.evaluateJavaScript("document.querySelector('.fr[data-frame=\"mac\"]')?.classList.contains('away') ?? false") as? Bool
            if mode == "interact" && sandbox == "allow-scripts" && macHidden == false { macReady = true; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(macReady)
        await paneSnapshot(window, "artifact-design-pages-mac")

        viewer.selectDesignPage("iPhone")
        XCTAssertEqual(viewer.activeDesignPage, "iPhone")
        var phoneReady = false
        for _ in 0..<80 {
            let info = try? await viewer.surface.webView?.evaluateJavaScript("(() => { const m = document.querySelector('.fr[data-frame=\"mac\"]'), p = document.querySelector('.fr[data-frame=\"iphone\"]'), f = p?.querySelector('iframe'); return { macAway: !!m?.classList.contains('away'), phoneShown: !!p && !p.classList.contains('away'), sandbox: f?.getAttribute('sandbox') || '', srcdocLen: (f?.srcdoc || '').length, loaded: f?.dataset.aereLoaded || '', w: f?.style.width || '', h: f?.style.height || '' }; })()") as? [String: Any]
            if (info?["macAway"] as? Bool) == true && (info?["phoneShown"] as? Bool) == true && (info?["sandbox"] as? String) == "allow-scripts" && (info?["srcdocLen"] as? Int ?? 0) > 50 {
                phoneReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(phoneReady)
        try? await Task.sleep(for: .milliseconds(1200))
        await paneSnapshot(window, "artifact-design-pages-iphone")
    }
}
