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
        for id in ["aere.artifact.versions", "aere.artifact.openInTab", "aere.artifact.share",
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
        XCTAssertEqual(tab.viewer?.versionButton.title, "1  Pricing page")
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
          {"id":"mac","name":"Mac Viewer","file":"screens/mac.html","width":920,"height":560,"x":0,"y":0,"page":"Mac"},
          {"id":"iphone","name":"iPhone Canvas","file":"screens/iphone.html","width":390,"height":760,"x":0,"y":0,"page":"iPhone"},
          {"id":"rust","name":"Rust App","file":"screens/rust.html","width":920,"height":560,"x":0,"y":0,"page":"Rust"}
        ]}
        """
        func board(_ title: String, _ cssFile: String, _ jsFile: String) -> Data {
            Data("""
            <!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="\(cssFile)"></head><body>
            <h1>\(title)</h1>
            <button class="pill" id="btn">Try live control</button>
            <div class="state" id="status">Waiting for local script…</div>
            <script src="\(jsFile)"></script>
            </body></html>
            """.utf8)
        }
        func style(_ accent: String) -> Data {
            Data(":root{--accent:\(accent)}body{margin:0;padding:32px;font:16px/1.4 -apple-system,sans-serif;background:#faf8f4;color:#171717}.pill{display:inline-block;padding:8px 14px;border-radius:999px;border:1.5px solid #171717;background:var(--accent);color:#fff;font-weight:600;cursor:pointer}.state{margin-top:18px;padding:18px;border-radius:12px;border:1.5px solid #171717;background:#fff}".utf8)
        }
        func script(_ label: String) -> Data {
            Data("""
            document.getElementById('status').textContent='\(label) · nested asset loaded';
            document.getElementById('btn').onclick=function(){this.textContent='Live JS clicked ✓';};
            try{window.parent.postMessage({type:'aere-test-nested',label:'\(label)',status:document.getElementById('status').textContent,color:getComputedStyle(document.getElementById('btn')).backgroundColor},'*');}catch(e){}
            """.utf8)
        }
        let files: [String: Data] = [
            "design.json": Data(designJSON.utf8),
            "screens/mac.html": board("Mac Viewer", "mac.css", "mac.js"),
            "screens/mac.css": style("#2563eb"),
            "screens/mac.js": script("Mac"),
            "screens/iphone.html": board("iPhone Canvas", "iphone.css", "iphone.js"),
            "screens/iphone.css": style("#16a34a"),
            "screens/iphone.js": script("iPhone"),
            "screens/rust.html": board("Rust App", "rust.css", "rust.js"),
            "screens/rust.css": style("#ea580c"),
            "screens/rust.js": script("Rust"),
        ]
        let maker = ArtifactMaker(profileID: space.profileID, projectID: project.id, chatKey: UUID(), label: "t1", agent: "codex")
        let artifact = try await AereArtifacts.create(title: "Unified Canvas", kind: .design, summary: "",
                                                      payload: ArtifactPayload(files: files, entry: "screens/mac.html"), by: maker)
        controller.openArtifact(artifact.id)
        window.layoutIfNeeded()
        let viewer = try XCTUnwrap(controller.artifactViewer)
        let ready = await waitUntil(timeout: 10) { viewer.surface.canvas?.isReady == true }
        XCTAssertTrue(ready)

        XCTAssertEqual(viewer.canvasMode, .interact)
        XCTAssertEqual(viewer.designPages, ["Mac", "iPhone", "Rust"])
        XCTAssertEqual(viewer.activeDesignPage, "Mac")
        XCTAssertFalse(viewer.pageTabsView.isHidden)
        let dock = try? await viewer.surface.webView?.evaluateJavaScript("(() => { const d = document.querySelector('.bottom-dock'), z = document.querySelector('.zoom-pill'), r = d?.getBoundingClientRect(), p = z?.getBoundingClientRect(); return { buttons: d?.querySelectorAll('.tool-btn').length || 0, dockTop: r?.top || 0, pillRight: p?.right || 0, width: innerWidth }; })()") as? [String: Any]
        XCTAssertEqual(dock?["buttons"] as? Int, 7, "a26 floating tool dock")
        XCTAssertEqual(dock?["pillRight"] as? Double ?? 0, dock?["width"] as? Double ?? -1, accuracy: 24, "zoom pill sits at the bottom right")

        var macReady = false
        var macSrcdoc = ""
        for _ in 0..<80 {
            let info = try? await viewer.surface.webView?.evaluateJavaScript("(() => { const f = document.querySelector('.fr[data-frame=\"mac\"] iframe'), p = document.querySelector('.fr[data-frame=\"mac\"]'); return { mode: document.querySelector('.cv')?.dataset.mode || '', sandbox: f?.getAttribute('sandbox') || '', loaded: f?.dataset.aereLoaded || '', away: !!p?.classList.contains('away'), srcdoc: f?.srcdoc || '' }; })()") as? [String: Any]
            if (info?["mode"] as? String) == "interact"
                && (info?["sandbox"] as? String) == "allow-scripts"
                && (info?["loaded"] as? String) == "1"
                && (info?["away"] as? Bool) == false {
                macSrcdoc = info?["srcdoc"] as? String ?? ""
                macReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(macReady, "Mac nested frame must commit and fire load in Interact mode")
        XCTAssertTrue(macSrcdoc.contains("/screens/mac.html"), "nested board must keep its own base URL")
        XCTAssertFalse(macSrcdoc.contains("cdn.jsdelivr.net"), "interactive CSP must block external CDNs")
        XCTAssertTrue(macSrcdoc.contains("connect-src 'none'"), "interactive CSP must block fetch/XHR/WebSocket")
        await paneSnapshot(window, "artifact-design-pages-mac")

        // Install a test-only message listener before switching tabs so we observe real nested JS + CSS execution.
        _ = try? await viewer.surface.webView?.evaluateJavaScript("window.__nestedMsgs = []; addEventListener('message', (e) => { if (e.data && e.data.type === 'aere-test-nested') window.__nestedMsgs.push(e.data); }); 1")

        viewer.selectDesignPage("iPhone")
        XCTAssertEqual(viewer.activeDesignPage, "iPhone")
        var phoneReady = false
        var phoneSrcdoc = ""
        var phoneNestedMsg: [String: Any]?
        for _ in 0..<80 {
            let info = try? await viewer.surface.webView?.evaluateJavaScript("(() => { const m = document.querySelector('.fr[data-frame=\"mac\"]'), p = document.querySelector('.fr[data-frame=\"iphone\"]'), f = p?.querySelector('iframe'); return { macAway: !!m?.classList.contains('away'), phoneShown: !!p && !p.classList.contains('away'), sandbox: f?.getAttribute('sandbox') || '', loaded: f?.dataset.aereLoaded || '', srcdoc: f?.srcdoc || '', msgs: window.__nestedMsgs || [] }; })()") as? [String: Any]
            let msgs = info?["msgs"] as? [[String: Any]] ?? []
            if (info?["macAway"] as? Bool) == true
                && (info?["phoneShown"] as? Bool) == true
                && (info?["sandbox"] as? String) == "allow-scripts"
                && (info?["loaded"] as? String) == "1",
               let match = msgs.first(where: { ($0["label"] as? String) == "iPhone" }) {
                phoneSrcdoc = info?["srcdoc"] as? String ?? ""
                phoneNestedMsg = match
                phoneReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(phoneReady, "iPhone nested frame must execute nested JS and report computed CSS without fixed sleep")
        XCTAssertTrue(phoneSrcdoc.contains("/screens/iphone.html"), "iPhone nested board must keep its own base URL")
        XCTAssertEqual(phoneNestedMsg?["status"] as? String, "iPhone · nested asset loaded")
        XCTAssertEqual(phoneNestedMsg?["color"] as? String, "rgb(22, 163, 74)", "nested screens/iphone.css must apply inside srcdoc")
        await paneSnapshot(window, "artifact-design-pages-iphone")

        // In Edit mode, also confirm Mac's nested stylesheet applied directly via contentDocument.
        viewer.selectDesignPage("Mac")
        viewer.setCanvasMode(.edit)
        var macCSSColor = ""
        _ = await waitUntilAsync(timeout: 8) {
            let color = try? await viewer.surface.webView?.evaluateJavaScript("(() => { const f = document.querySelector('.fr[data-frame=\"mac\"] iframe'), btn = f?.contentDocument?.getElementById('btn'); return btn ? getComputedStyle(btn).backgroundColor : ''; })()") as? String
            macCSSColor = color ?? ""
            return macCSSColor == "rgb(37, 99, 235)"
        }
        XCTAssertEqual(macCSSColor, "rgb(37, 99, 235)", "nested screens/mac.css must apply in Edit mode")
    }
}
