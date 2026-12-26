@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import WebKit
import XCTest

/// (2026-12-17, "no pop-in when switching Spaces") The owner saw things pop in after a Space switch lands: the Group Tabs
/// button, the mini-player and more. A slide shows the target's sidebar as a preview (`aere.spaceSwipePreview`) and its page
/// in the card's push; whatever the preview lacks appears in the landing frame. These scenarios hold the slide's clock just
/// before it lands, list every identified view the preview shows (and where), land, and list what the real sidebar shows:
/// any difference is a pop-in (or a pop-out, or a jump). The card is compared by pixels over the same frame boundary, and
/// again after a short settle (pop-ins that arrive a run-loop turn later). `SPACE-POPIN-METRIC` lines carry the counts and
/// the claim / landing cost.
@MainActor
extension SpaceSwitchE2ETests {

    // MARK: Fixtures

    private func registerPopInFixtures() {
        fixtureServer.registerRoute("/popin/page") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let raw = items.first { $0.name == "c" }?.value ?? "ffffff"
            let color = raw.count == 6 && raw.allSatisfy(\.isHexDigit) ? raw : "ffffff"
            let title = (items.first { $0.name == "t" }?.value ?? "PopIn").filter { $0.isLetter || $0.isNumber }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
            <style>html, body { margin: 0; background: #\(color); height: 100%; }</style></head>
            <body><p style="font: 14px sans-serif; padding: 20px">\(title)</p></body></html>
            """)
        }
    }

    private func popInURL(_ color: String, _ title: String) -> URL { fixtureURL("/popin/page?c=\(color)&t=\(title)") }

    /// Two Spaces (the first current), a loaded page in each.
    private func popInSpaces(extraTabs: Int = 0) async throws -> (BrowserWindowController, [Space], [WebKitTab]) {
        registerPopInFixtures()
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        let all = Array(workspace.spaces.prefix(2))
        var tabs: [WebKitTab] = []
        for (index, space) in all.enumerated() {
            for extra in 0..<extraTabs {
                _ = workspace.openTab(url: popInURL("f0f0f0", "Extra\(index)x\(extra)"), in: space, load: false)
            }
            let item = workspace.openTab(url: popInURL(["e02020", "20a020"][index], "Space\(index)"), in: space, load: true)
            tabs.append(try XCTUnwrap(item.tab as? WebKitTab))
            workspace.setSelectedItem(item.id, in: space)
        }
        let ok = await waitUntil(timeout: 20) { tabs.allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
        XCTAssertTrue(ok, "tabs loaded")
        browser.switchToSpace(all[0].id)
        return (browser, all, tabs)
    }

    // MARK: What a sidebar shows

    /// Every identified view of `root` that is on screen (not hidden, not transparent, not clipped away), by its id (a
    /// preview's "preview." prefix dropped; repeated ids numbered in order), with its frame in `root`'s coordinates.
    func shownMarks(of root: NSView) -> [String: NSRect] {
        var marks: [String: NSRect] = [:]
        var seen: [String: Int] = [:]
        func walk(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            var id = view.accessibilityIdentifier()
            if id.hasPrefix("preview.") { id.removeFirst("preview.".count) }
            // The keyboard's focus holder is a 1 pt invisible view (not drawn).
            if !id.isEmpty, id != "aere.sidebarKeyboard", !view.visibleRect.isEmpty {
                let n = seen[id, default: 0]
                seen[id] = n + 1
                let r = view.convert(view.bounds, to: root)
                let rounded = NSRect(x: (r.minX * 2).rounded() / 2, y: (r.minY * 2).rounded() / 2,
                                     width: (r.width * 2).rounded() / 2, height: (r.height * 2).rounded() / 2)
                marks[n == 0 ? id : "\(id)#\(n)"] = rounded
            }
            view.subviews.forEach(walk)
        }
        root.subviews.forEach(walk)
        return marks
    }

    /// What appears, goes or moves (more than 1 pt) between two lists.
    func markDifferences(preview: [String: NSRect], landed: [String: NSRect]) -> [String] {
        var out: [String] = []
        for (id, rect) in landed.sorted(by: { $0.key < $1.key }) {
            guard let before = preview[id] else { out.append("+\(id)"); continue }
            if abs(before.minX - rect.minX) > 1 || abs(before.minY - rect.minY) > 1
                || abs(before.width - rect.width) > 1 || abs(before.height - rect.height) > 1 {
                out.append("~\(id) \(Int(before.minX)),\(Int(before.minY)) \(Int(before.width))x\(Int(before.height)) -> \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))")
            }
        }
        for id in preview.keys.sorted() where landed[id] == nil { out.append("-\(id)") }
        return out
    }

    struct PopInResult {
        var landingFrame: [String] = []
        var settled: [String] = []
        var sidebarPixels = 0
        var cardPixels = 0
        var settledCardPixels = 0
        /// Where the card changed after landing (empty: nowhere), for the failure's own text.
        var settledCardWhere = ""
        var claimMs = 0.0
        var landMs = 0.0
    }

    /// The start pages' marks (also the one a preview borrowed). Their loop (blinking, fading, drawing) runs on its own
    /// clock: what it does between two pictures looks like something popping in.
    private func heroMarks(in view: NSView) -> [AereBrowserMarkView] {
        if let mark = view as? AereBrowserMarkView { return mark.mode == .hero ? [mark] : [] }
        return view.subviews.flatMap { heroMarks(in: $0) }
    }

    /// A click slide to `target`, held just before it lands: what the preview shows against what the window shows in the
    /// landing frame and after a short settle.
    func popInCheck(_ browser: BrowserWindowController, _ window: NSWindow, to target: Space, _ label: String,
                    duringSlide: (() async -> Void)? = nil,
                    file: StaticString = #filePath, line: UInt = #line) async throws -> PopInResult {
        var result = PopInResult()
        let content = try XCTUnwrap(window.contentView)
        let root = browser.rootView
        var t = CACurrentMediaTime()
        browser.switchToSpace(target.id, animated: true)
        result.claimMs = (CACurrentMediaTime() - t) * 1000
        XCTAssertTrue(browser.spaceSlide.isActive, "\(label): a slide", file: file, line: line)
        browser.spaceSlide.advance(toFraction: 0.5)
        await duringSlide?()
        browser.spaceSlide.advance(toFraction: 0.99995)
        let ghost = try XCTUnwrap(browser.spaceSlide.preview, "\(label): the preview", file: file, line: line)
        ghost.layoutSubtreeIfNeeded()
        let previewMarks = shownMarks(of: ghost)
        let sidebarRect = root.sidebar.convert(root.sidebar.bounds, to: content)
        let cardRect = root.container.convert(root.container.cardRect.insetBy(dx: 10, dy: 10), to: content)
        // They hold their finished pose while the pictures are compared.
        let marks = heroMarks(in: content)
        marks.forEach { $0.reduceMotionOverride = true }
        defer { marks.forEach { $0.reduceMotionOverride = nil } }
        let before = try await composedWindow(window)
        t = CACurrentMediaTime()
        browser.spaceSlide.advance(toFraction: 1)
        result.landMs = (CACurrentMediaTime() - t) * 1000
        XCTAssertEqual(browser.currentSpaceID, target.id, "\(label): landed", file: file, line: line)
        root.sidebar.layoutSubtreeIfNeeded()
        result.landingFrame = markDifferences(preview: previewMarks, landed: shownMarks(of: root.sidebar))
        let landed = try await composedWindow(window)
        let sidebarPoints = changedPoints(before, landed, in: sidebarRect, of: content)
        result.sidebarPixels = sidebarPoints.count
        if !sidebarPoints.isEmpty {
            print("SPACE-POPIN-WHERE case=\(label) sidebar=\(describeViews(at: sidebarPoints, in: content)) "
                  + "points=\(sidebarPoints.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " "))")
        }
        result.cardPixels = changedSamples(before, landed, in: cardRect, of: content)
        try await Task.sleep(for: .milliseconds(400))
        root.sidebar.layoutSubtreeIfNeeded()
        result.settled = markDifferences(preview: previewMarks, landed: shownMarks(of: root.sidebar))
        let settled = try await composedWindow(window)
        let settledCardPoints = changedPoints(before, settled, in: cardRect, of: content)
        result.settledCardPixels = settledCardPoints.count
        if !settledCardPoints.isEmpty {
            result.settledCardWhere = "\(describeViews(at: settledCardPoints, in: content)) "
                + "points=\(settledCardPoints.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " "))"
            print("SPACE-POPIN-WHERE case=\(label) settledCard=\(result.settledCardWhere)")
        }
        print("SPACE-POPIN-METRIC case=\(label) claimMs=\(String(format: "%.2f", result.claimMs)) landMs=\(String(format: "%.2f", result.landMs)) "
              + "landingDiffs=\(result.landingFrame.count) settledDiffs=\(result.settled.count) sidebarPixels=\(result.sidebarPixels) "
              + "cardPixels=\(result.cardPixels) settledCardPixels=\(result.settledCardPixels) "
              + "landing=[\(result.landingFrame.joined(separator: "; "))] settled=[\(result.settled.joined(separator: "; "))]")
        return result
    }

    func assertNoPopIn(_ r: PopInResult, _ label: String, cardToo: Bool = true,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.landingFrame, [], "\(label): the landing frame shows what the preview showed", file: file, line: line)
        XCTAssertEqual(r.settled, [], "\(label): nothing arrives after landing", file: file, line: line)
        XCTAssertEqual(r.sidebarPixels, 0, "\(label): the sidebar's pixels don't change at landing", file: file, line: line)
        if cardToo {
            XCTAssertEqual(r.cardPixels, 0, "\(label): the card's pixels don't change at landing", file: file, line: line)
            XCTAssertEqual(r.settledCardPixels, 0, "\(label): nor after \(r.settledCardWhere)", file: file, line: line)
        }
    }

    // MARK: Scenarios

    /// Plain pages both ways with on-device AI and Group Tabs on (the Group Tabs mark and the Summarise glyph), then off.
    func scenarioNoPopInWithAIAndGroupTabs() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await popInSpaces(extraTabs: 3)
        let settings = AereSettings.shared
        settings.setAIEnabled(true)
        settings.setAIFeature(.tidyTabs, true)
        settings.setAIFeature(.summarise, true)
        defer {
            settings.setAIEnabled(false)
        }
        assertNoPopIn(try await popInCheck(browser, window, to: all[1], "ai-on-forward"), "AI on, forward")
        assertNoPopIn(try await popInCheck(browser, window, to: all[0], "ai-on-back"), "AI on, back")
        settings.setAIEnabled(false)
        assertNoPopIn(try await popInCheck(browser, window, to: all[1], "ai-off"), "AI off")
    }

    /// A playing video in the tab that leaves: the mini-player shows in the target Space (and goes when coming back).
    func scenarioNoPopInWithTheMiniPlayer() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await popInSpaces()
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: video, button: "#play-video")
        let ready = await waitUntil { video.state.media?.isPlaying == true }
        XCTAssertTrue(ready, "video playing")
        assertNoPopIn(try await popInCheck(browser, window, to: all[1], "media-leaves"), "video left behind")
        // (2026-12-17) Where the miniplayer took the video, it comes back into its page at the claim and stays there for
        // the whole slide (the page lands with its video, not WebKit's "playing in picture in picture" placeholder).
        let popped = await waitUntil(timeout: 5) { browser.autoPictureInPicture.miniplayer.activeOrPendingItemID == video.id }
        print("SPACE-POPIN-NOTE case=media-returns miniplayerTookIt=\(popped)")
        let returns = try await popInCheck(browser, window, to: all[0], "media-returns") {
            guard popped else { return }
            let back = await self.waitUntil(timeout: 1) { browser.autoPictureInPicture.miniplayer.activeOrPendingItemID == nil }
            XCTAssertTrue(back, "the video is back in its page mid-slide")
            XCTAssertFalse(video.state.media?.isInPictureInPicture ?? false, "not in picture in picture mid-slide")
        }
        assertNoPopIn(returns, "back to the video", cardToo: false)
        // The video in a third Space: the card shows in both.
        let workspace = try workspace
        let third = try workspace.createSpace(name: "Music", theme: .green)
        workspace.moveToSpace(video.id, spaceID: third.id)
        browser.switchToSpace(all[0].id)
        let shown = await waitUntil { !browser.rootView.sidebar.mediaControls.isHidden }
        XCTAssertTrue(shown, "card shown for a video in another Space")
        assertNoPopIn(try await popInCheck(browser, window, to: all[1], "media-elsewhere"), "video elsewhere")
    }

    /// Targets that aren't one page: an empty Space (the start page), a Sketchbook, a note and a Split View.
    func scenarioNoPopInOnNonPageTargets() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, _) = try await popInSpaces()
        let workspace = try workspace
        let empty = try workspace.createSpace(name: "Empty", theme: .paper)
        // As a second after any switch: the neighbours are made ready (pages woken, views made).
        browser.warmNeighboursNow()
        assertNoPopIn(try await popInCheck(browser, window, to: empty, "empty-space"), "empty Space")
        browser.switchToSpace(all[0].id)
        let easel = workspace.newEasel(in: all[1])
        workspace.setSelectedItem(easel.id, in: all[1])
        browser.warmNeighboursNow()
        assertNoPopIn(try await popInCheck(browser, window, to: all[1], "easel") {
            // (2026-12-24) Halfway, the page that leaves is still there beside it: the Sketchbook's paper lay over all of it.
            // (Half of the time is most of the way: the page has a strip at the card's left edge.)
            guard let content = window.contentView, let picture = try? await self.composedWindow(window) else { return XCTFail("no picture") }
            let c = browser.rootView.container
            let card = c.convert(c.cardRect, to: content)
            let scale = CGFloat(picture.pixelsWide) / content.bounds.width
            let strip = c.previewPane.frame.minX
            XCTAssertGreaterThan(strip, 20, "the page that leaves still has room")
            for x in [0.3, 0.5, 0.8] {
                let point = NSPoint(x: card.minX + strip * x, y: card.minY + card.height * 0.6)
                let y = content.isFlipped ? point.y : content.bounds.height - point.y
                let color = self.driver.srgbColor(in: picture, x: Int(point.x * scale), y: Int(y * scale))
                XCTAssertGreaterThan(color?.redComponent ?? 0, 0.7, "the red page at \(x)")
                XCTAssertLessThan(color?.greenComponent ?? 1, 0.4, "the red page at \(x)")
            }
        }, "Sketchbook")
        // (2026-12-17) From a Sketchbook to the empty Space: the start page sits unseen under the canvas, and comes in
        // with the slide (it used to be left there, and showed only after landing).
        assertNoPopIn(try await popInCheck(browser, window, to: empty, "easel-to-empty") {
            // A refresh while the slide runs (any change in the workspace does one) leaves the lent start page coming in.
            browser.refreshSelection()
            let c = browser.rootView.container
            XCTAssertTrue(c.spacePreviewBorrowed?.superview === c.previewPane, "the start page stays in the push")
        }, "Sketchbook to empty Space")
        XCTAssertGreaterThan(browser.rootView.container.spacePreviewsBorrowed, 0)
        browser.switchToSpace(all[0].id)
        let note = try XCTUnwrap(workspace.newNote(in: all[1]))
        workspace.setSelectedItem(note.id, in: all[1])
        browser.warmNeighboursNow()
        assertNoPopIn(try await popInCheck(browser, window, to: all[1], "note"), "Note")
        // (2026-12-17) A Split View: both panes' pages come in live.
        // Its panes start unloaded (as after a relaunch): warming the Space beside it loads them.
        let splitSpace = try workspace.createSpace(name: "Split", theme: .blue)
        let left = workspace.openTab(url: popInURL("2050e0", "Left"), in: splitSpace, load: false)
        let right = workspace.openTab(url: popInURL("e0a020", "Right"), in: splitSpace, load: false)
        _ = try workspace.addToSplit(right.id, joining: left.id, in: splitSpace)
        workspace.setSelectedItem(left.id, in: splitSpace)
        browser.switchToSpace(empty.id)  // the Split View's Space is beside it
        XCTAssertEqual(browser.swipeTarget(1)?.id, splitSpace.id)
        browser.warmNeighboursNow()
        XCTAssertTrue(browser.neighbourWarmIDs.isSuperset(of: [left.id, right.id]), "a Split View beside is warm")
        let panes = [left, right].compactMap { $0.tab as? WebKitTab }
        let loaded = await waitUntil(timeout: 20) { panes.count == 2 && panes.allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
        XCTAssertTrue(loaded, "split panes loaded by warming, before any slide")
        assertNoPopIn(try await popInCheck(browser, window, to: splitSpace, "split"), "Split View")
    }

    /// From one empty Space to another, there and back: the start page that leaves and the one that comes in are both whole.
    func scenarioNoPopInBetweenEmptySpaces() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser, workspace = try workspace
        let first = try XCTUnwrap(workspace.spaces.first)
        let second = try workspace.createSpace(name: "Empty", theme: .paper)
        browser.switchToSpace(first.id)
        XCTAssertTrue(workspace.todayItems(in: first).isEmpty)
        // Nothing is warmed first: right after a launch the slide builds the second start page itself.
        let card = browser.rootView.container
        for (target, label) in [(second, "empty-to-empty"), (first, "empty-and-back")] {
            let left = try XCTUnwrap(heroMarks(in: card).first)
            assertNoPopIn(try await popInCheck(browser, window, to: target, label) {
                browser.spaceSlide.advance(toFraction: 0.12)  // about half of the way: the slide starts fast
                XCTAssertEqual(self.heroMarks(in: card).filter { !$0.visibleRect.isEmpty }.count, 2, "\(label): both start pages in the slide")
                // Held there, the one that comes in waits on its finished drawing.
                try? await self.quietPeriod(0.7)
                let incoming = self.heroMarks(in: card).first { $0 !== left }
                XCTAssertLessThan(incoming?.elapsed ?? 9, 0.5, "\(label): the drawing waits for the landing")
            }, label)
            let marks = heroMarks(in: card)
            XCTAssertEqual(marks.count, 1, "\(label): one start page after it")
            XCTAssertFalse(marks.first === left, "\(label): the one that came in stays")
            XCTAssertTrue(marks.first?.hasDisplayLink == true, "\(label): and draws itself")
        }
        // A slide that is taken back leaves the card's own start page where it was.
        let own = try XCTUnwrap(heroMarks(in: card).first)
        browser.switchToSpace(second.id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.4)
        browser.spaceSlide.abort()
        XCTAssertEqual(heroMarks(in: card).count, 1)
        XCTAssertTrue(heroMarks(in: card).first === own)
    }

    /// A relaunched window warms the Space beside it with no switch first: a Split View there has both panes loaded
    /// before the first slide (2026-12-17: they came in blank, loading only once the slide began).
    func scenarioRestoredWindowWarmsASplitViewBeside() async throws {
        let storage = UUID()  // removed by the test's teardown (the session's own storage)
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPopInFixtures()
        var browser = try browser
        var workspace = try workspace
        let home = try XCTUnwrap(workspace.spaces.first)
        let splitSpace = try workspace.createSpace(name: "Split", theme: .blue)
        let left = workspace.openTab(url: popInURL("2050e0", "Left"), in: splitSpace, load: false)
        let right = workspace.openTab(url: popInURL("e0a020", "Right"), in: splitSpace, load: false)
        _ = try workspace.addToSplit(right.id, joining: left.id, in: splitSpace)
        workspace.setSelectedItem(left.id, in: splitSpace)
        browser.switchToSpace(home.id)
        XCTAssertEqual(browser.swipeTarget(1)?.id, splitSpace.id, "the Split View's Space is beside it")

        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPopInFixtures()
        browser = try self.browser
        workspace = try self.workspace
        XCTAssertEqual(browser.currentSpaceID, home.id, "restored on the Space it was on")
        let restoredSplit = try XCTUnwrap(workspace.spaces.first { $0.id == splitSpace.id })
        XCTAssertEqual(browser.swipeTarget(1)?.id, restoredSplit.id)
        let paneIDs = [left.id, right.id]
        let loaded = await waitUntil(timeout: 20) {
            paneIDs.allSatisfy { id in
                guard let tab = workspace.items[id]?.tab as? WebKitTab else { return false }
                return tab.isLoaded && !tab.state.isLoading && !tab.state.title.isEmpty
            }
        }
        XCTAssertTrue(loaded, "a restored window loads the Split View beside it, before any switch")
        XCTAssertGreaterThanOrEqual(browser.warmWakeCount, 2, "woken by warming (the restored window's own)")
        XCTAssertTrue(browser.neighbourWarmIDs.isSuperset(of: paneIDs), "and keeps it warm")
        assertNoPopIn(try await popInCheck(browser, window, to: restoredSplit, "restored-split"), "Split View after a relaunch")
    }

    /// The probe (2026-12-17): every case above in one test, so one run lists every pop-in.
    func testSpaceSwitchShowsNothingPoppingIn() async throws {
        // Every case reports, so one run lists every pop-in (the harness stops at the first failure otherwise).
        continueAfterFailure = true
        try await scenario("NoPopIn.aiAndGroupTabs", .slideWarming, startsSession: true) { try await scenarioNoPopInWithAIAndGroupTabs() }
        try await scenario("NoPopIn.miniPlayer", .slideWarming, startsSession: true) { try await scenarioNoPopInWithTheMiniPlayer() }
        try await scenario("NoPopIn.nonPageTargets", .slideWarming, startsSession: true) { try await scenarioNoPopInOnNonPageTargets() }
        try await scenario("NoPopIn.emptySpaces", .slideWarming, startsSession: true) { try await scenarioNoPopInBetweenEmptySpaces() }
        try await scenario("NoPopIn.restoredSplit", .slideWarming, startsSession: true) { try await scenarioRestoredWindowWarmsASplitViewBeside() }
    }
}
