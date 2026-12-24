@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import WebKit
import XCTest

/// Makes the README's two stills (`testHeroStills`) in `dist/readme-media/` (gitignored); `tools/make-readme-media.sh` then
/// puts them into `docs/media/`. The other tests record clips of the app; the README has shown none since 2026-12-23. Opt-in:
///
///     TEST_RUNNER_AERE_RECORD_README=1 tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/ReadmeMediaE2ETests/testHeroStills"
///
/// Every page is an invented site served by the fixture server; nothing is loaded from the internet. Transitions run
/// on their held clocks, stepped one 30 fps frame at a time, and each frame is composed from the window's own layers
/// (`ReadmeClipRecorder`), so nothing appears on the desktop.
@MainActor
final class ReadmeMediaE2ETests: AereE2ETestCase {
    // (Test speed) Fixed sleeps kept: opt-in recording, the pauses are the clips' pacing.
    private var window: NSWindow!
    private var bwc: BrowserWindowController!
    private var rec: ReadmeClipRecorder!
    private var spaces: [Space] = []
    private var tabsByName: [String: BrowserTabHandle] = [:]

    override func tearDownWithError() throws {
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        BrowserRootView.holdsFloatingSlideClock = false
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.holdsClock = false
        SpaceWarming.enabledUnderTests = false
        AereMotion.finishAll()
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        rec = nil
        try super.tearDownWithError()
    }

    private func skipUnlessRecording() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_RECORD_README"] == "1",
                          "Set TEST_RUNNER_AERE_RECORD_README=1 to record the README media into dist/readme-media/")
    }

    private var outputFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("dist/readme-media")
    }

    // MARK: Invented sites

    struct Site { let slug, name, tagline, kicker, headline: String; let hue: Int; let body: [String] }

    static let sites: [Site] = [
        Site(slug: "field-notes", name: "Field Notes", tagline: "A journal about making things", kicker: "Essay",
             headline: "Why the best tools feel like paper", hue: 14,
             body: ["Paper never asks you to log in. It forgives a crooked line, keeps a margin for second thoughts and folds into a pocket.",
                    "Software can borrow those manners: fewer buttons, quiet surfaces, and the work in front of everything else.",
                    "This week: sketchbooks, sticky notes, and the tidy desk that never stays tidy."]),
        Site(slug: "tidewater", name: "Tidewater", tagline: "Slow travel along the coast", kicker: "Guide",
             headline: "Three days of ferries, lighthouses and chowder", hue: 200,
             body: ["Catch the first boat at 7:10 and the harbour is still yours. By noon the island café has fresh bread.",
                    "Day two follows the cliff path to the old light. Day three is for the tide pools.",
                    "Bring a jumper. The wind always wins."]),
        Site(slug: "kettle-and-crumb", name: "Kettle & Crumb", tagline: "Recipes for slow weekends", kicker: "Recipe",
             headline: "Brown butter shortbread with sea salt", hue: 32,
             body: ["Brown the butter until it smells like toffee, then let it cool until it sets again.",
                    "Rub it into flour and sugar, press into a tin and bake low until pale gold.",
                    "Salt the top while it's warm. Hide a few pieces for later."]),
        Site(slug: "orbit-weekly", name: "Orbit Weekly", tagline: "Space, science and small wonders", kicker: "This week",
             headline: "A comet will pass close enough to see without a telescope", hue: 255,
             body: ["Look west just after sunset from Thursday. The tail points away from the Sun.",
                    "Binoculars help, a dark field helps more, and patience helps most.",
                    "Also: a new map of the Moon's south pole."]),
        Site(slug: "paperworks", name: "Paperworks", tagline: "A gallery of printed things", kicker: "Gallery",
             headline: "Posters from a riso studio", hue: 340,
             body: ["Two inks, slightly out of register, on cream stock.",
                    "Every print is a little different; the studio keeps the misprints too.",
                    "Opening Friday at six."]),
        Site(slug: "trailhead", name: "Trailhead", tagline: "Walks worth the early start", kicker: "Route",
             headline: "The ridge loop: 11 km, one big view", hue: 135,
             body: ["Park by the old mill and follow the stream until the trees open.",
                    "The ridge is short but steep; the view of both valleys is worth every step.",
                    "Back down through the beech wood."]),
    ]

    /// Each invented site has its own name under `.localhost` (which resolves to this Mac), so the address pill and
    /// the favicons differ per site; the fixture server's `localhost` listener answers them all.
    nonisolated static func siteURL(_ slug: String, port: Int) -> String {
        "http://\(slug.replacingOccurrences(of: "-and-", with: "and").replacingOccurrences(of: "-", with: "")).localhost:\(port)/readme/site/\(slug)"
    }

    nonisolated static func page(_ site: Site, links: [Site], port: Int) -> String {
        let h = site.hue
        let paragraphs = site.body.map { "<p>\($0)</p>" }.joined()
        let linkList = links.map { "<a href=\"\(siteURL($0.slug, port: port))\" id=\"to-\($0.slug)\">\($0.name) →</a>" }.joined()
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>\(site.name) · \(site.tagline)</title>
        <link rel="icon" href="/readme/icon/\(site.slug).png"><style>
        *{box-sizing:border-box} body{margin:0;font:18px/1.6 -apple-system,system-ui,sans-serif;background:hsl(\(h),40%,97%);color:#1c1a17}
        header{display:flex;align-items:center;justify-content:space-between;padding:22px 56px;border-bottom:2px solid hsl(\(h),30%,85%)}
        .brand{display:flex;align-items:center;gap:12px;font:700 24px Georgia,serif} .dot{width:30px;height:30px;border-radius:9px;background:hsl(\(h),65%,50%)}
        nav a{margin-left:26px;color:#1c1a17;text-decoration:none;font-weight:600;opacity:.75}
        main{display:grid;grid-template-columns:1.1fr .9fr;gap:52px;padding:52px 56px 24px;align-items:center}
        .kicker{display:inline-block;padding:4px 14px;border-radius:99px;background:hsl(\(h),65%,50%);color:#fff;font-weight:700;font-size:14px;letter-spacing:.04em;text-transform:uppercase}
        h1{font:700 52px/1.06 Georgia,serif;margin:18px 0 18px;letter-spacing:-.01em} p{margin:0 0 14px;max-width:560px;color:#3b3731}
        .art{height:340px;border-radius:26px;background:radial-gradient(circle at 30% 30%,hsl(\((h + 40) % 360),80%,78%) 0 20%,transparent 21%),
        linear-gradient(160deg,hsl(\(h),70%,62%),hsl(\((h + 30) % 360),75%,45%));box-shadow:0 24px 60px hsla(\(h),60%,30%,.25)}
        .more{display:flex;gap:14px;padding:6px 56px 40px;flex-wrap:wrap} .more a{padding:12px 18px;border-radius:14px;background:#fff;border:1.5px solid hsl(\(h),30%,82%);color:#1c1a17;text-decoration:none;font-weight:600}
        .cards{display:grid;grid-template-columns:repeat(3,1fr);gap:22px;padding:0 56px 48px}
        .card{background:#fff;border-radius:18px;padding:18px;border:1.5px solid hsl(\(h),30%,88%)}
        .card i{display:block;height:110px;border-radius:12px;margin-bottom:12px;background:hsl(\((h + 25) % 360),60%,80%)}
        .card:nth-child(2) i{background:hsl(\((h + 180) % 360),45%,80%)} .card:nth-child(3) i{background:hsl(\((h + 300) % 360),50%,82%)}
        .card b{display:block;font:700 19px Georgia,serif;margin-bottom:4px} .card span{color:#5a554c;font-size:15px}
        </style></head><body>
        <header><div class="brand"><span class="dot"></span>\(site.name)</div><nav><a href="#">Latest</a><a href="#">Archive</a><a href="#">About</a></nav></header>
        <main><div><span class="kicker">\(site.kicker)</span><h1>\(site.headline)</h1>\(paragraphs)</div><div class="art"></div></main>
        <div class="more">\(linkList)</div>
        <section class="cards"><div class="card"><i></i><b>Notes from the week</b><span>Small things worth keeping.</span></div>
        <div class="card"><i></i><b>From the archive</b><span>An old favourite, revisited.</span></div>
        <div class="card"><i></i><b>Letters</b><span>Readers write back.</span></div></section>
        </body></html>
        """
    }

    nonisolated static func iconPNG(hue: Int, letter: String) -> Data {
        let size = 64
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(calibratedHue: CGFloat(hue) / 360, saturation: 0.65, brightness: 0.78, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 60, height: 60), xRadius: 16, yRadius: 16).fill()
        let text = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: 36, weight: .bold),
                                                                   .foregroundColor: NSColor.white])
        let bounds = text.size()
        text.draw(at: NSPoint(x: (64 - bounds.width) / 2, y: (64 - bounds.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private var port: Int { fixtureServer.secondaryBaseURL.port ?? 0 }

    private func registerSites() {
        let sites = Self.sites
        let port = self.port
        for (index, site) in sites.enumerated() {
            let links = [sites[(index + 1) % sites.count], sites[(index + 2) % sites.count], sites[(index + 3) % sites.count]]
            let html = Self.page(site, links: links, port: port)
            fixtureServer.registerRoute("/readme/site/\(site.slug)") { _ in .html(html) }
            let icon = Self.iconPNG(hue: site.hue, letter: String(site.name.prefix(1)))
            fixtureServer.registerRoute("/readme/icon/\(site.slug).png") { _ in .init(contentType: "image/png", body: icon) }
        }
    }

    private func url(_ slug: String) -> URL { URL(string: Self.siteURL(slug, port: port))! }

    // MARK: The showcase workspace

    /// Three Spaces with their own colours; Favorites, a pinned folder, Today tabs and an Easel in "Studio".
    private func buildShowcase(dark: Bool = false) async throws {
        registerSites()
        // "none" isn't a template, so the Command Bar names the app's own default engine, not the fixture server.
        window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"],
                                 environment: ["AERE_SEARCH_URL_TEMPLATE": "none"])
        window.setContentSize(SmoothnessDemoRecorder.windowPoints)
        bwc = try self.browser
        let workspace = try self.workspace
        _ = try workspace.createSpace(name: "Travel", theme: .blue)
        _ = try workspace.createSpace(name: "Kitchen", theme: .green)
        spaces = workspace.spaces
        try workspace.updateSpace(spaces[0].id, name: "Studio", theme: .paper, profileID: spaces[0].profileID)
        workspace.updateSpaceColor(spaces[0].id, theme: .paper,
                                   color: SpaceColor(stops: [.init(hue: 0.04, saturation: 0.75)], intensity: 0.75))
        workspace.updateSpaceColor(spaces[1].id, theme: .blue,
                                   color: SpaceColor(stops: [.init(hue: 0.57, saturation: 0.8)], intensity: 0.8))
        workspace.updateSpaceColor(spaces[2].id, theme: .green,
                                   color: SpaceColor(stops: [.init(hue: 0.33, saturation: 0.7)], intensity: 0.75))
        spaces = workspace.spaces

        // Kitchen and Travel first, so Studio is the Space on screen at the end.
        bwc.switchToSpace(spaces[2].id)
        tabsByName["kettle-and-crumb"] = try await openTabAndWait(url("kettle-and-crumb"))
        bwc.switchToSpace(spaces[1].id)
        for slug in ["tidewater", "trailhead"] { tabsByName[slug] = try await openTabAndWait(url(slug)) }
        if let tide = tabsByName["tidewater"] { workspace.pin(tide.id) }

        bwc.switchToSpace(spaces[0].id)
        let studio = spaces[0]
        for slug in ["orbit-weekly", "paperworks", "field-notes"] { tabsByName[slug] = try await openTabAndWait(url(slug)) }
        // Favorites: two sites as tiles at the top (shared by the profile's Spaces).
        for slug in ["orbit-weekly"] {
            if let tab = tabsByName[slug] { workspace.move(tab.id, to: .favorite, parentID: nil, index: nil, in: studio) }
        }
        // A pinned folder holding Paperworks.
        if let paper = tabsByName["paperworks"] {
            workspace.pin(paper.id)
            _ = workspace.newFolder(in: studio, containing: paper.id, name: "Inspiration")
        }
        let easel = workspace.newEasel(in: studio)
        try? workspace.renameEasel(easel.id, to: "Moodboard")
        if let notes = tabsByName["field-notes"] { bwc.selectTab(id: notes.id) }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(window.contentView?.bounds.size, SmoothnessDemoRecorder.windowPoints)
    }

    // MARK: Helpers

    private func start(_ name: String, dark: Bool = false) throws {
        rec = try ReadmeClipRecorder(output: outputFolder.appendingPathComponent("\(name)\(dark ? "-dark" : "").mp4"), dark: dark)
    }

    private func finish() async throws {
        try await rec.finish()
        print("README-MEDIA wrote \(rec.output.lastPathComponent): \(rec.frames) frames")
    }

    /// `seconds` of fresh frames (the page or the camera may move).
    private func live(_ seconds: TimeInterval, panels: [NSWindow] = []) async throws {
        for _ in 0..<max(1, Int((seconds * Double(ReadmeClipRecorder.fps)).rounded())) { try await rec.frame(window, panels: panels) }
    }

    /// Steps `step(t)` over `seconds` of frames; the last frame is t = 1.
    private func steps(_ seconds: TimeInterval, panels: [NSWindow] = [], _ step: (CGFloat) -> Void) async throws {
        let count = max(2, Int((seconds * Double(ReadmeClipRecorder.fps)).rounded()))
        for index in 1...count {
            step(CGFloat(index) / CGFloat(count))
            try await rec.frame(window, panels: panels)
        }
    }

    private func motion(_ kind: AereMotion.Kind, seconds: TimeInterval? = nil, panels: [NSWindow] = []) async throws {
        try await steps(seconds ?? kind.duration * 2, panels: panels) { AereMotion.advanceAll(toFraction: $0) }
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            window.sendEvent(event)
        }
    }

    /// A real drag along `path` (window coordinates), one or more mouse events per frame, over `seconds`.
    private func drag(_ path: [NSPoint], seconds: TimeInterval) async throws {
        guard let first = path.first else { return }
        window.layoutIfNeeded()
        mouse(.leftMouseDown, at: first)
        let count = max(2, Int((seconds * Double(ReadmeClipRecorder.fps)).rounded()))
        var sent = 0
        for frame in 1...count {
            let upTo = Int((Double(frame) / Double(count) * Double(path.count - 1)).rounded())
            while sent < upTo { sent += 1; mouse(.leftMouseDragged, at: path[sent]) }
            rec.forgetSnapshots()
            try await rec.frame(window)
        }
        mouse(.leftMouseUp, at: path[path.count - 1])
    }

    private func centre(of view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

    // MARK: Stills

    func testHeroStills() async throws {
        try skipUnlessRecording()
        for dark in [false, true] {
            try await buildShowcase(dark: dark)
            rec = try ReadmeClipRecorder(output: outputFolder.appendingPathComponent("scratch-\(dark).mp4"), dark: dark)
            try await rec.writeStill(to: outputFolder.appendingPathComponent("hero-\(dark ? "dark" : "light").png"),
                                     window: window, size: CGSize(width: 2400, height: 1500))
            try await rec.finish()
            try? FileManager.default.removeItem(at: rec.output)
        }
    }

    // MARK: Clips

    /// Spaces: click through three Spaces; each has its own sidebar, colour and pages, and the next one pushes in.
    func testClipSpaces() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        SpaceWarming.enabledUnderTests = true
        // Visit each Space once so its neighbours are warm and the push shows live pages, not a blank face.
        for index in [1, 2, 0] {
            bwc.switchToSpace(spaces[index].id)
            try await Task.sleep(for: .milliseconds(1600))
        }
        SpaceSlideController.animationOverride = 0.42
        SpaceSlideController.holdsClock = true
        try start("spaces")
        try await live(0.8)
        for (index, target) in [1, 2, 0].enumerated() {
            if index == 1 { rec.camera(focus: NSPoint(x: 330, y: 470), zoom: 1.7, seconds: 0.9) }
            if index == 2 { rec.camera(focus: nil, zoom: 1, seconds: 0.8) }
            try await live(0.5)
            bwc.switchToSpace(spaces[target].id, animated: true)
            // The incoming page moves in from outside the card: take its picture fresh every frame (a picture taken
            // while it was fully outside is blank).
            try await steps(0.42) { t in
                bwc.spaceSlide.advance(toFraction: t)
                rec.forgetSnapshots()
            }
            rec.forgetSnapshots()
            try await live(0.9)
        }
        try await rec.settleCamera()
        try await live(0.6)
        try await finish()
    }

    /// The sidebar folds away (⌘S), the page fills the window, the sidebar floats back in from the edge.
    func testClipSidebar() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        let root = bwc.rootView
        try start("sidebar")
        try await live(0.7)
        BrowserRootView.sidebarAnimationOverride = 0.38
        BrowserRootView.holdsTransitionClock = true
        root.setSidebarCollapsed(true, animated: true)
        try await steps(0.45) { root.advanceTransition(toFraction: $0) }
        rec.forgetSnapshots()
        try await live(0.8)
        // The pointer reaches the window edge: the sidebar floats in over the page.
        rec.camera(focus: NSPoint(x: 360, y: 430), zoom: 1.45, seconds: 0.7)
        try await live(0.6)
        BrowserRootView.holdsFloatingSlideClock = true
        root.setSidebarRevealed(true)
        try await steps(0.35) { root.advanceFloatingSlide(toFraction: $0) }
        root.advanceFloatingSlide(toFraction: 1)
        try await live(1.1)
        root.setSidebarRevealed(false)
        try await steps(0.35) { root.advanceFloatingSlide(toFraction: $0) }
        root.advanceFloatingSlide(toFraction: 1)
        BrowserRootView.holdsFloatingSlideClock = false
        rec.camera(focus: nil, zoom: 1, seconds: 0.7)
        try await live(0.8)
        root.setSidebarCollapsed(false, animated: true)
        try await steps(0.45) { root.advanceTransition(toFraction: $0) }
        rec.forgetSnapshots()
        try await live(0.8)
        try await finish()
    }

    /// Split View: a second tab joins side by side, the divider is dragged, then stacked and a 2x2 grid.
    func testClipSplitView() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        let extraA = try await openTabAndWait(url("kettle-and-crumb"))
        let extraB = try await openTabAndWait(url("trailhead"))
        let notes = try XCTUnwrap(tabsByName["field-notes"])
        bwc.selectTab(id: notes.id)
        try await Task.sleep(for: .milliseconds(500))
        try start("split-view")
        try await live(0.8)
        XCTAssertTrue(bwc.addToSplit(extraA.id))
        try await Task.sleep(for: .milliseconds(400))
        rec.forgetSnapshots()
        try await live(0.9)
        // Drag the divider left and back.
        if let divider = driver.findView(identifier: "aere.splitDivider.column", in: window) {
            let c = centre(of: divider)
            rec.camera(focus: NSPoint(x: c.x, y: c.y), zoom: 1.35, seconds: 0.6)
            try await live(0.5)
            let path = (0...40).map { i -> NSPoint in
                let t = CGFloat(i) / 40
                return NSPoint(x: c.x - 220 * sin(t * .pi) , y: c.y)
            }
            try await drag(path, seconds: 1.6)
            rec.camera(focus: nil, zoom: 1, seconds: 0.6)
        }
        try await live(0.5)
        bwc.setSplitLayout(.vertical)
        try await Task.sleep(for: .milliseconds(300))
        rec.forgetSnapshots()
        try await live(1.1)
        bwc.selectTab(id: extraA.id)
        XCTAssertTrue(bwc.addToSplit(extraB.id))
        bwc.setSplitLayout(.grid)
        try await Task.sleep(for: .milliseconds(500))
        rec.forgetSnapshots()
        try await live(1.4)
        try await finish()
    }

    /// The Command Bar: type a few letters, it finds open tabs and pages, Return goes there.
    func testClipCommandBar() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        AereMotion.holdsClock = true
        let panel = try XCTUnwrap(bwc.commandBar.panel)
        try start("command-bar")
        try await live(0.6)
        AereMotion.durationOverride = AereMotion.Kind.commandBarIn.duration
        bwc.showCommandBar(.newTab)
        try await Task.sleep(for: .milliseconds(300))
        let content = window.contentRect(forFrameRect: window.frame).origin
        let focus = NSPoint(x: panel.frame.midX - content.x, y: panel.frame.maxY - content.y - 150)
        rec.camera(focus: focus, zoom: 1.6, seconds: 0.7)
        try await motion(.commandBarIn, panels: [panel])
        try await live(0.4, panels: [panel])
        var typed = ""
        for letter in "tide" {
            typed.append(letter)
            try typeInCommandBar(typed)
            try await live(0.22, panels: [panel])
        }
        try await live(1.0, panels: [panel])
        rec.camera(focus: nil, zoom: 1, seconds: 0.6)
        try await live(0.3, panels: [panel])
        try commandBarCommand(#selector(NSResponder.moveDown(_:)))
        try await live(0.5, panels: [panel])
        AereMotion.durationOverride = AereMotion.Kind.commandBarOut.duration
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        try await motion(.commandBarOut, panels: [panel])
        AereMotion.finishAll()
        try await Task.sleep(for: .milliseconds(600))
        rec.forgetSnapshots()
        try await live(1.0)
        try await finish()
    }

    /// Peek: a link opens in a card over the page; the page underneath stays where it was.
    func testClipPeek() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        AereMotion.holdsClock = true
        let notes = try XCTUnwrap(tabsByName["field-notes"])
        try start("peek")
        try await live(0.8)
        AereMotion.durationOverride = AereMotion.Kind.peekIn.duration
        bwc.showPeek(url("tidewater"), from: notes.id)
        try await Task.sleep(for: .milliseconds(1200))
        rec.forgetSnapshots()
        rec.camera(focus: NSPoint(x: 900, y: 430), zoom: 1.25, seconds: 0.8)
        try await motion(.peekIn, seconds: 0.4)
        try await live(1.6)
        AereMotion.durationOverride = AereMotion.Kind.peekOut.duration
        rec.camera(focus: nil, zoom: 1, seconds: 0.6)
        bwc.dismissOverlay()
        try await motion(.peekOut, seconds: 0.3)
        AereMotion.finishAll()
        try await live(0.9)
        try await finish()
    }

    /// Easels: a page clipped onto a board, then drawn on with ink and a text note added.
    func testClipEasel() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        let tide = try XCTUnwrap(tabsByName["tidewater"])
        bwc.switchToSpace(spaces[1].id)
        bwc.selectTab(id: tide.id)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(try clipSelectedPageToEasel("new", in: bwc))
        try await Task.sleep(for: .milliseconds(900))
        let board = try XCTUnwrap(try self.workspace.todayItems(in: spaces[1]).first { $0.kind == .easel })
        try? self.workspace.renameEasel(board.id, to: "Ferry trip")
        bwc.selectTab(id: board.id)
        try await Task.sleep(for: .milliseconds(700))
        let canvas = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        try start("easel")
        try await live(0.8)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        window.layoutIfNeeded()
        let area = canvas.board.bounds
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { canvas.board.convert(NSPoint(x: area.width * x, y: area.height * y), to: nil) }
        // Ink around the clipped page, then a line from it to where the note will go.
        let clip = try XCTUnwrap(driver.findViews(identifier: "aere.easelClipCard.", in: window).first
            ?? canvas.board.subviews.first { $0.accessibilityIdentifier().hasPrefix("aere.easelClipCard.") })
        let box = clip.convert(clip.bounds, to: nil)
        let centre = NSPoint(x: box.midX, y: box.midY)
        rec.camera(focus: NSPoint(x: centre.x + 160, y: centre.y - 60), zoom: 1.6, seconds: 0.8)
        try await live(0.6)
        let rx = box.width / 2 + 34, ry = box.height / 2 + 28
        let loop = (0...80).map { i -> NSPoint in
            let t = CGFloat(i) / 80 * 2.15 * .pi + .pi * 0.9
            return NSPoint(x: centre.x + rx * cos(t) + 3 * sin(t * 6), y: centre.y + ry * sin(t) + 2 * cos(t * 5))
        }
        try await drag(loop, seconds: 1.5)
        let start = NSPoint(x: centre.x + rx + 6, y: centre.y - 10)
        let line = (0...30).map { i -> NSPoint in
            let t = CGFloat(i) / 30
            return NSPoint(x: start.x + 230 * t, y: start.y - 120 * t + 24 * sin(t * .pi))
        }
        try await drag(line, seconds: 0.7)
        let tip = line[line.count - 1]
        try await drag([NSPoint(x: tip.x - 22, y: tip.y + 4), tip, NSPoint(x: tip.x - 8, y: tip.y + 22)], seconds: 0.25)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelDrawToolButton", in: window))
        canvas.addText("Book the 7:10 ferry!")
        try await Task.sleep(for: .milliseconds(200))
        window.makeFirstResponder(nil)
        rec.forgetSnapshots()
        try await live(1.2)
        rec.camera(focus: nil, zoom: 1, seconds: 0.7)
        try await live(1.0)
        try await finish()
    }

    /// The Space colour picker: drag the colour around the pad and the whole window follows live.
    func testClipSpaceColour() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        try start("space-colour")
        try await live(0.6)
        bwc.showSpaceColorPicker(for: spaces[0].id)
        try await Task.sleep(for: .milliseconds(400))
        let card = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorPicker", in: window) as? SpaceColorPickerCard)
        let pad = try XCTUnwrap(card.pad)
        pad.layoutSubtreeIfNeeded()
        rec.camera(focus: centre(of: card), zoom: 1.5, seconds: 0.8)
        try await live(0.9)
        let startStop = card.stops.first ?? SpaceColor.Stop(hue: 0.04, saturation: 0.75)
        let path = (0...90).map { i -> NSPoint in
            let t = Double(i) / 90
            let stop = SpaceColor.Stop(hue: (startStop.hue + t * 0.75).truncatingRemainder(dividingBy: 1),
                                       saturation: 0.55 + 0.3 * sin(t * .pi))
            return pad.convert(pad.point(for: stop), to: nil)
        }
        try await drag(path, seconds: 2.6)
        rec.camera(focus: nil, zoom: 1, seconds: 0.8)
        try await live(1.6)
        try await finish()
    }

    // MARK: History swipe (Ink Nudge)

    /// Back / forward swipe: the page nudges, the ink badge rides in and is circled once the swipe will go, the next
    /// page swaps in under a 90 ms fade; then a short swipe that is let go, and the back swipe again at quarter speed.
    /// Real trackpad-shaped scroll events go through the window; Aere's runs are held and stepped per frame.
    func testClipHistorySwipe() async throws {
        try skipUnlessRecording()
        try await buildShowcase()
        let tab = try XCTUnwrap(tabsByName["field-notes"])
        func title(_ slug: String) -> String? { Self.sites.first { $0.slug == slug }.map { "\($0.name) · \($0.tagline)" } }
        let web = try webView(of: tab)
        _ = try await evaluateJavaScript("location.href = '\(url("tidewater").absoluteString)'; 0", in: web)
        let loaded = await waitForLoad(of: tab, title: title("tidewater"))
        XCTAssertTrue(loaded)
        try await Task.sleep(for: .milliseconds(900))
        HistorySwipeController.trackingEnabledOverride = true
        defer { HistorySwipeController.trackingEnabledOverride = nil }
        AereMotion.holdsClock = true
        let swipe = bwc.historySwipe
        let card = bwc.rootView.settledCardRect
        let point = bwc.rootView.convert(NSPoint(x: card.midX, y: card.midY), to: nil)
        let leftEdge = bwc.rootView.convert(NSPoint(x: card.minX + 160, y: card.midY), to: nil)
        let rightEdge = bwc.rootView.convert(NSPoint(x: card.maxX - 160, y: card.midY), to: nil)
        let frameTime = 1 / Double(ReadmeClipRecorder.fps)
        var elapsed: [ObjectIdentifier: Double] = [:]

        /// One frame: held runs move on by `frameTime / slow`, the page is pictured fresh.
        func tick(slow: Double = 1) async throws {
            for run in AereMotion.active {
                let id = ObjectIdentifier(run)
                elapsed[id, default: 0] += frameTime / slow
                run.advance(toFraction: CGFloat(elapsed[id]! / run.duration))
            }
            rec.forgetSnapshots()
            try await rec.frame(window)
        }

        /// A swipe of `moves` steps of `step` points (positive = fingers right = back), one event every 1/30 s, each
        /// shown for `slow` frames; then the lift and what follows it.
        func gesture(step: Double, moves: Int, slow: Int = 1) async throws {
            var fingers = TrackpadGesture(window: window)
            fingers.send(at: point, phase: 128)
            _ = await waitUntil(timeout: 2) { swipe.hasPageAnswer }
            fingers.send(at: point, phase: 1, dt: frameTime)
            AereMotion.durationOverride = AereMotion.Timing.historySwipeArm
            for _ in 0..<moves {
                fingers.send(at: point, fingers: step, phase: 2, dt: frameTime)
                for _ in 0..<slow { try await tick(slow: Double(slow)) }
            }
            for _ in 0..<(2 * slow) { try await tick(slow: Double(slow)) }
            let committing = swipe.isArmed
            AereMotion.durationOverride = committing ? AereMotion.Timing.historySwipeBadgeOut : AereMotion.Timing.historySwipeCancel
            fingers.send(at: point, phase: 4, dt: frameTime * 2)
            if committing {
                // The badge pop has started; the cover fade starts when the new page has committed.
                AereMotion.durationOverride = AereMotion.Timing.historySwipeCommitFade
            }
            for _ in 0..<(8 * slow) { try await tick(slow: Double(slow)) }
            AereMotion.finishAll()
            elapsed.removeAll()
        }

        try start("history-swipe")
        try await live(0.6)
        rec.camera(focus: leftEdge, zoom: 1.35, seconds: 0.6)
        try await rec.settleCamera()
        // Back: Tidewater → Field Notes.
        try await gesture(step: 34, moves: 13)
        _ = await waitForLoad(of: tab, title: title("field-notes"))
        rec.forgetSnapshots()
        try await live(0.7)
        // Forward: fingers left, the badge comes from the right.
        rec.camera(focus: rightEdge, zoom: 1.35, seconds: 0.6)
        try await rec.settleCamera()
        try await gesture(step: -34, moves: 13)
        _ = await waitForLoad(of: tab, title: title("tidewater"))
        rec.forgetSnapshots()
        try await live(0.7)
        // A short swipe let go: everything returns.
        rec.camera(focus: leftEdge, zoom: 1.35, seconds: 0.6)
        try await rec.settleCamera()
        try await gesture(step: 18, moves: 8)
        try await live(0.6)
        // The back swipe again at quarter speed.
        try await gesture(step: 34, moves: 13, slow: 4)
        _ = await waitForLoad(of: tab, title: title("field-notes"))
        rec.forgetSnapshots()
        rec.camera(focus: nil, zoom: 1, seconds: 0.6)
        try await live(1.0)
        AereMotion.durationOverride = nil
        try await finish()
    }
}
