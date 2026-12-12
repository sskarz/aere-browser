@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// Moved from AdversarialInstantSwitchQAE2ETests (Suite/AdversarialInstantSwitchQAE2ETests.swift); its tests are scenarios of SpaceSwitchE2ETests.
/// (original class comment)
/// (QA of #660-#666, lessons #667-#674) Trying to break the instant Space switch with warming and the live page
/// preview turned ON (they are off under the XCTest host by default): two windows showing neighbouring Spaces, the
/// warm set while tabs are closed / archived / moved / pinned and Spaces deleted, other profiles, incognito, memory
/// pressure in the middle of a slide, targets that are not a plain tab, Peek and Little Arc open, targets with a
/// dialog / crash / download / about:blank, auto picture-in-picture, every interruption of a live preview, and
/// the preview not taking clicks or accessibility. Fixture server only, never the network.
@MainActor
extension SpaceSwitchE2ETests {


    // MARK: Fixtures and helpers

    private func registerFixtures() {
        fixtureServer.registerRoute("/qa/page") { request in
            let items = URLComponents(string: "http://x/?\(request.query)")?.queryItems ?? []
            let raw = items.first { $0.name == "c" }?.value ?? "ffffff"
            let color = raw.count == 6 && raw.allSatisfy(\.isHexDigit) ? raw : "ffffff"
            let title = (items.first { $0.name == "t" }?.value ?? "QA").filter { $0.isLetter || $0.isNumber }
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
            <style>html, body { margin: 0; background: #\(color); height: 100%; }</style></head>
            <body><div id="load-token">\(UUID().uuidString)</div></body></html>
            """)
        }
        fixtureServer.registerRoute("/qa/alert") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>QAAlert</title>
            <style>html, body { margin: 0; background: #e0a020; height: 100%; }</style></head>
            <body><script>setTimeout(function () { alert('hello from a warm tab'); }, 60);</script></body></html>
            """)
        }
        fixtureServer.registerRoute("/qa/busy") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>QABusy</title></head>
            <body><script>var n = 0; setInterval(function () { for (var i = 0; i < 3000000; i++) { n += Math.sqrt(i); } }, 4);</script></body></html>
            """)
        }
    }

    private func url(_ color: String, _ title: String) -> URL { fixtureURL("/qa/page?c=\(color)&t=\(title)") }

    /// `count` Spaces, the first current, one tab each (of its own colour), selected in its Space.
    private func spaces(_ count: Int, loaded: Bool, tabsPerSpace: Int = 1) async throws -> (BrowserWindowController, [Space], [[WebKitTab]]) {
        registerFixtures()
        let browser = try browser
        let workspace = try workspace
        let names = ["Work", "Play", "Read", "Mail", "Misc"]
        for i in 1..<count { _ = try workspace.createSpace(name: names[i - 1], theme: [.blue, .green, .paper, .blue, .green][i - 1]) }
        let all = Array(workspace.spaces.prefix(count))
        let colors = ["e02020", "20a020", "2040e0", "e0a020", "a020e0"]
        var tabs: [[WebKitTab]] = []
        for (index, space) in all.enumerated() {
            var row: [WebKitTab] = []
            for k in 0..<tabsPerSpace {
                let item = workspace.openTab(url: url(colors[index], "S\(index)T\(k)"), in: space, load: loaded)
                row.append(try XCTUnwrap(item.tab as? WebKitTab))
                if k == 0 { workspace.setSelectedItem(item.id, in: space) }
            }
            tabs.append(row)
        }
        if loaded {
            let ok = await waitUntil(timeout: 20) { tabs.joined().allSatisfy { !$0.state.isLoading && !$0.state.title.isEmpty } }
            XCTAssertTrue(ok, "background tabs loaded")
        }
        browser.switchToSpace(all[0].id)
        return (browser, all, tabs)
    }

    private func settled(_ tab: WebKitTab) async -> Bool {
        await waitUntil(timeout: 10) { !tab.state.isLoading && !tab.state.title.isEmpty }
    }

    private func isInPreview(_ tab: WebKitTab, _ browser: BrowserWindowController) -> Bool {
        tab.webView.map { $0.isDescendant(of: browser.rootView.container.previewPane) } ?? false
    }

    /// Nothing of a live preview is left: no tab, no web view in the pane, balanced begin / end, backdrop given back.
    private func assertNoPreviewLeft(_ browser: BrowserWindowController, _ what: String, tabs: [WebKitTab] = [],
                                     file: StaticString = #filePath, line: UInt = #line) async {
        let c = browser.rootView.container
        XCTAssertFalse(c.hasSpacePreview, "\(what): preview tab", file: file, line: line)
        XCTAssertTrue(c.previewPane.isHidden, "\(what): pane hidden", file: file, line: line)
        XCTAssertEqual(c.previewPane.subviews.compactMap { $0 as? WKWebView }.count, 0, "\(what): no web view in the pane", file: file, line: line)
        XCTAssertEqual(c.spacePreviewsBegun, c.spacePreviewsEnded, "\(what): begin / end balanced", file: file, line: line)
        XCTAssertEqual(browser.spaceSlide.mode, .idle, "\(what): slide idle", file: file, line: line)
        XCTAssertFalse(browser.spaceSlide.hasClock, "\(what): no display link", file: file, line: line)
        XCTAssertTrue(browser.previewedItemIDs.isEmpty, "\(what): nothing protected as previewed", file: file, line: line)
        for tab in tabs {
            let cleared = await waitUntil(timeout: 2) { tab.webView?.hasBackdrop != true }
            XCTAssertTrue(cleared, "\(what): backdrop given back", file: file, line: line)
        }
    }

    /// Every id in the warm set is a plain, loaded-or-loadable selected tab of a Space beside the current one.
    private func assertWarmSetValid(_ browser: BrowserWindowController, _ what: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let workspace = browser.workspace
        let neighbours = Set([-1, 1].compactMap { browser.swipeTarget($0) }.map(\.id))
        for id in browser.neighbourWarmIDs {
            guard let item = workspace.items[id] else { XCTFail("\(what): warm id \(id) is gone", file: file, line: line); continue }
            XCTAssertEqual(item.kind, .tab, what, file: file, line: line)
            let sid = item.spaceID ?? UUID()
            XCTAssertTrue(neighbours.contains(sid), "\(what): warm tab is in a neighbouring Space", file: file, line: line)
            XCTAssertEqual(workspace.space(sid)?.selectedItemID, id, "\(what): it is its Space's selected tab", file: file, line: line)
            XCTAssertNil(workspace.splitGroup(containing: id), what, file: file, line: line)
        }
        XCTAssertLessThanOrEqual(browser.neighbourWarmIDs.count, 2, what, file: file, line: line)
    }

    // MARK: 1. Two windows

    /// Window 2 shows the Space window 1 slides to: the preview never takes the web view away from window 2.
    func scenarioPreviewNeverTakesAWebViewAnotherWindowIsShowing() async throws {
        let (browser, all, tabs) = try await spaces(3, loaded: true)
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        secondWindow.contentView?.layoutSubtreeIfNeeded()
        second.switchToSpace(all[1].id)
        let shared = tabs[1][0]
        let web = try XCTUnwrap(shared.webView)
        XCTAssertTrue(web.window === secondWindow, "window 2 shows the Space-1 page")

        browser.switchToSpace(all[1].id, animated: true)
        XCTAssertTrue(browser.spaceSlide.isActive)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview, "the preview does not take a web view that has a window")
        for fraction in [0.3, 0.7] as [CGFloat] {
            browser.spaceSlide.advance(toFraction: fraction)
            XCTAssertTrue(web.window === secondWindow, "still window 2's at \(fraction)")
        }
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        await assertNoPreviewLeft(browser, "after landing next to a window showing the same page")
        // Both windows now show the Space (the selected tab is the one page; only one window can hold its view).
        XCTAssertNotNil(web.window)
        XCTAssertEqual(second.currentSpaceID, all[1].id)
        // And the other way: window 2 slides to a Space whose tab window 1 holds in its preview.
        browser.switchToSpace(all[0].id)
        second.switchToSpace(all[0].id)
        browser.switchToSpace(all[2].id, animated: true)
        XCTAssertTrue(browser.rootView.container.hasSpacePreview)
        second.switchToSpace(all[2].id, animated: true)
        XCTAssertFalse(second.rootView.container.hasSpacePreview, "window 1 already holds that page")
        second.spaceSlide.advance(toFraction: 1)
        browser.spaceSlide.advance(toFraction: 1)
        await assertNoPreviewLeft(browser, "window 1 after both landed")
        await assertNoPreviewLeft(second, "window 2 after both landed")
        secondWindow.close()
    }

    // MARK: 2. The warm set while things change

    func scenarioWarmSetFollowsClosingMovingPinningArchivingAndSpaceDeletion() async throws {
        let (browser, all, tabs) = try await spaces(4, loaded: false, tabsPerSpace: 2)
        let workspace = browser.workspace
        browser.switchToSpace(all[1].id)
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.neighbourWarmIDs, [tabs[0][0].id, tabs[2][0].id])
        assertWarmSetValid(browser, "start")

        // The neighbour's selected tab is closed: its Space selects another tab, which becomes the warm one.
        workspace.closeItem(tabs[2][0].id)
        assertWarmSetValid(browser, "after closing a warm tab")
        XCTAssertFalse(browser.neighbourWarmIDs.contains(tabs[2][0].id))
        // Selecting another tab in the neighbour moves the warm role.
        workspace.setSelectedItem(tabs[0][1].id, in: all[0])
        XCTAssertEqual(browser.neighbourWarmIDs.contains(tabs[0][1].id), true)
        XCTAssertFalse(browser.neighbourWarmIDs.contains(tabs[0][0].id), "the old selection is no longer warm")
        assertWarmSetValid(browser, "after reselecting")
        // The old warm tab is idle and unselected: the sweep may free it now (it has no exemption left).
        browser.warmNeighboursNow()
        for item in workspace.items.values { item.lastActiveAt = Date(timeIntervalSinceNow: -86_400) }
        workspace.hibernationSweep(now: Date())
        let freed = await waitUntil(timeout: 5) { !tabs[0][0].isLoaded }
        XCTAssertTrue(freed, "a tab that stopped being warm hibernates by the idle rule")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(tabs[0][1].isLoaded, "the new warm tab stayed")

        // Moved to another Space (it lands in Today there; the old Space has no selection of that tab any more).
        workspace.moveToSpace(tabs[0][1].id, spaceID: all[3].id)
        assertWarmSetValid(browser, "after moving the warm tab away")
        // Pinned / unpinned: still its Space's selected tab, still warm, never a stale id.
        let item = try XCTUnwrap(workspace.items[tabs[0][0].id])
        workspace.setSelectedItem(item.id, in: all[0])
        workspace.pin(item.id)
        assertWarmSetValid(browser, "after pinning")
        workspace.unpin(item.id, to: nil)
        assertWarmSetValid(browser, "after unpinning")
        // Archived: gone from the set.
        workspace.archive(item.id)
        assertWarmSetValid(browser, "after archiving")
        XCTAssertFalse(browser.neighbourWarmIDs.contains(item.id))
        // Deleting the Space beside the current one: the set shrinks to what is still beside it.
        browser.warmNeighboursNow()
        try workspace.deleteSpace(all[2].id)
        assertWarmSetValid(browser, "after deleting a neighbouring Space")
        // The current Space is deleted from another window's point of view: the window moves on, set is valid.
        browser.warmNeighboursNow()
        XCTAssertLessThanOrEqual(browser.neighbourWarmIDs.count, 2)
        // A hibernation sweep at the end finds nothing stale to trip over.
        workspace.hibernationSweep(now: Date())
    }

    // MARK: 3. Profiles and incognito

    func scenarioANeighbourOfAnotherProfileWarmsInItsOwnDataStoreAndSurvivesItsDeletion() async throws {
        try await otherProfileFlow(warming: true)
    }

    /// The same flow with warming and the live preview off: what deleting a profile whose tab was loaded does today.
    func scenarioControlOtherProfileDeletionWithWarmingOff() async throws {
        try await otherProfileFlow(warming: false)
    }

    private func otherProfileFlow(warming: Bool) async throws {
        SpaceWarming.enabledUnderTests = warming
        registerFixtures()
        let browser = try browser
        let workspace = try workspace
        let other = try workspace.createProfile(name: "Other")
        let second = try workspace.createSpace(name: "Elsewhere", theme: .green, profileID: other.id)
        let first = try XCTUnwrap(workspace.spaces.first)
        let a = workspace.openTab(url: url("e02020", "A"), in: first, load: true)
        let b = workspace.openTab(url: url("20a020", "B"), in: second, load: false)
        workspace.setSelectedItem(a.id, in: first)
        workspace.setSelectedItem(b.id, in: second)
        browser.switchToSpace(first.id)
        browser.warmNeighboursNow()
        let tabA = try XCTUnwrap(a.tab as? WebKitTab), tabB = try XCTUnwrap(b.tab as? WebKitTab)
        if !warming { tabB.wake() }  // the control: the same loaded, hidden tab, not woken by warming
        _ = await settled(tabA)
        _ = await settled(tabB)
        // Identifiers only: holding a WKWebsiteDataStore here would keep the store "in use" for the deletion below.
        let storeA = try XCTUnwrap(tabA.webView).configuration.websiteDataStore.identifier
        let storeB = try XCTUnwrap(tabB.webView).configuration.websiteDataStore.identifier
        XCTAssertNotEqual(storeA, storeB, "the tab of another profile lives in its own data store")
        if warming { XCTAssertEqual(browser.neighbourWarmIDs, [b.id]) }
        // Deleting the profile while its tab is loaded and hidden.
        browser.warmNeighboursNow()
        var deleted = false
        var deleteError: Error?
        try workspace.deleteProfile(other.id) { error in
            deleteError = error
            deleted = true
        }
        let done = await waitUntil(timeout: 15) { deleted }
        XCTAssertTrue(done, "profile deleted")
        XCTAssertNil(deleteError, "the data store went")
        XCTAssertTrue(browser.neighbourWarmIDs.isEmpty)
        await assertNoPreviewLeft(browser, "after the profile went")
    }

    func scenarioIncognitoWindowsNeverWarmAndTheMainWindowNeverWarmsTheirTabs() async throws {
        let (browser, _, _) = try await spaces(3, loaded: false)
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        XCTAssertTrue(incognito.neighbourWarmIDs.isEmpty)
        incognito.warmNeighboursNow()
        XCTAssertEqual(incognito.warmWakeCount, 0)
        XCTAssertEqual(incognito.pagePreviewCount, 0)
        XCTAssertTrue(incognito.workspace.warmItemIDs.isEmpty)
        // A second private Space (if the window allows one) would warm only inside the private workspace.
        browser.warmNeighboursNow()
        XCTAssertFalse(browser.neighbourWarmIDs.contains { incognito.workspace.items[$0] != nil })
        privateWindow.close()
    }

    // MARK: 4. Memory pressure in the middle of a slide

    func scenarioMemoryPressureDuringASlideNeverUnloadsThePageThatIsSlidingIn() async throws {
        // (Round 3) Four Spaces: with wrap-around, in three the Space "two away" is the previous one.
        let (browser, all, tabs) = try await spaces(4, loaded: true)
        browser.selectTab(id: tabs[0][0].id)
        // Not a neighbour: two Spaces away, reached by a dot click (a slide to a tab nothing keeps warm).
        let target = tabs[2][0]
        XCTAssertFalse(browser.neighbourWarmIDs.contains(target.id))
        let source = try XCTUnwrap(AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)
        browser.switchToSpace(all[2].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertTrue(isInPreview(target, browser))
        XCTAssertEqual(browser.previewedItemIDs, [target.id])
        XCTAssertFalse(browser.workspace.memoryPressureCandidates().contains { $0.id == target.id }, "the sliding page is not a candidate")
        source.simulate(.critical)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(target.isLoaded, "pressure left the page that is sliding in alone")
        XCTAssertTrue(isInPreview(target, browser))
        // An idle sweep does the same.
        for item in browser.workspace.items.values { item.lastActiveAt = Date(timeIntervalSinceNow: -86_400) }
        browser.workspace.hibernationSweep(now: Date())
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(target.isLoaded, "the idle sweep too")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[2].id)
        XCTAssertTrue(isInCard(target, browser))
        await assertNoPreviewLeft(browser, "after landing under pressure")
        // No re-warming while pressure lasts.
        browser.switchToSpace(all[1].id)
        let woken = browser.warmWakeCount
        browser.warmNeighboursNow()
        XCTAssertEqual(browser.warmWakeCount, woken, "nothing warms under pressure")
        source.simulate(.normal)
    }

    // MARK: 5. Targets that are not a plain tab

    func scenarioSlidesOntoSplitEaselNoteAndEmptySpaceShowNoPagePreviewAndWakeNothing() async throws {
        let (browser, all, tabs) = try await spaces(4, loaded: false, tabsPerSpace: 2)
        let workspace = browser.workspace
        browser.selectTab(id: tabs[0][0].id)
        let wakes = browser.warmWakeCount

        // Space 1: its selected tab is a pane of a Split View.
        _ = try workspace.addToSplit(tabs[1][1].id, joining: tabs[1][0].id, in: all[1])
        workspace.setSelectedItem(tabs[1][0].id, in: all[1])
        XCTAssertNil(browser.previewableItem(in: all[1]))
        browser.switchToSpace(all[1].id, animated: true)
        XCTAssertTrue(browser.spaceSlide.isActive)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview, "split")
        browser.spaceSlide.advance(toFraction: 1)
        await assertNoPreviewLeft(browser, "split target")

        // Space 2: an Easel; Space 3: a Note and then nothing selected.
        let easel = workspace.newEasel(in: all[2])
        workspace.setSelectedItem(easel.id, in: all[2])
        browser.switchToSpace(all[2].id, animated: true)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview, "easel")
        browser.spaceSlide.advance(toFraction: 1)
        await assertNoPreviewLeft(browser, "easel target")
        let note = try XCTUnwrap(workspace.newNote(in: all[3]))
        workspace.setSelectedItem(note.id, in: all[3])
        browser.switchToSpace(all[3].id, animated: true)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview, "note")
        browser.spaceSlide.advance(toFraction: 1)
        await assertNoPreviewLeft(browser, "note target")
        browser.switchToSpace(all[0].id)
        workspace.setSelectedItem(nil, in: all[1])
        for item in workspace.items.values where item.spaceID == all[1].id { workspace.closeItem(item.id) }
        browser.switchToSpace(all[1].id, animated: true)
        XCTAssertFalse(browser.rootView.container.hasSpacePreview, "empty Space")
        browser.spaceSlide.advance(toFraction: 1)
        await assertNoPreviewLeft(browser, "empty target")
        XCTAssertEqual(browser.warmWakeCount, wakes, "no page was woken for any of them")
    }

    // MARK: 6. Peek and Little Arc

    func scenarioPeekAndLittleArcOpenDuringASlide() async throws {
        let (browser, all, tabs) = try await spaces(3, loaded: true)
        browser.selectTab(id: tabs[0][0].id)
        // A Peek is an overlay: a switch by click closes it first, then slides (the Peek's page is released).
        browser.showPeek(fixtureURL("/qa/page?c=ffffff&t=Peeked"))
        XCTAssertNotNil(browser.peek)
        browser.switchToSpace(all[1].id, animated: true)
        XCTAssertNil(browser.rootView.overlay, "the Fold card went")
        XCTAssertTrue(browser.spaceSlide.isActive)
        XCTAssertTrue(isInPreview(tabs[1][0], browser))
        browser.spaceSlide.advance(toFraction: 0.6)
        browser.showPeek(fixtureURL("/qa/page?c=ffffff&t=Peeked2"))  // a Peek opened mid-slide
        browser.spaceSlide.advance(toFraction: 1)
        browser.dismissOverlay()
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        await assertNoPreviewLeft(browser, "Fold round a slide")

        // Little Arc is its own window: a slide in the main window is not touched by it.
        let little = AereAppController.shared.openLittleArc(url: fixtureURL("/qa/page?c=ffffff&t=Little"))
        browser.switchToSpace(all[2].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertTrue(isInPreview(tabs[2][0], browser))
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[2].id)
        await assertNoPreviewLeft(browser, "Paper Plane open")
        little?.close()
    }

    // MARK: 7. Targets with a dialog, a crash, a download, about:blank

    func scenarioATargetWithADialogACrashADownloadOrABlankPage() async throws {
        registerFixtures()
        let (browser, all, tabs) = try await spaces(5, loaded: false)
        let workspace = browser.workspace
        browser.selectTab(id: tabs[0][0].id)

        // A JS dialog waiting in a warm tab: slid in, landed, the card shows the notice once.
        let alertItem = workspace.openTab(url: fixtureURL("/qa/alert"), in: all[1], load: true)
        workspace.setSelectedItem(alertItem.id, in: all[1])
        let alertTab = try XCTUnwrap(alertItem.tab as? WebKitTab)
        let prompted = await waitUntil(timeout: 10) { alertTab.state.pendingPrompt != nil }
        XCTAssertTrue(prompted, "the hidden tab is waiting on its alert")
        browser.switchToSpace(all[1].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertTrue(isInPreview(alertTab, browser))
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        XCTAssertTrue(isInCard(alertTab, browser))
        XCTAssertNotNil(alertTab.state.pendingPrompt, "the dialog is still waiting, not answered by the slide")
        XCTAssertNotNil(driver.findView(identifier: "aere.jsDialogSheet", in: browser.window!), "the card shows the page's dialog")
        await assertNoPreviewLeft(browser, "dialog target")
        alertTab.state.pendingPrompt?.resolve(accepted: true, answered: true)
        browser.switchToSpace(all[0].id)

        // A crashed warm tab.
        let crashItem = workspace.openTab(url: url("20a020", "Crash"), in: all[2], load: true)
        workspace.setSelectedItem(crashItem.id, in: all[2])
        let crashTab = try XCTUnwrap(crashItem.tab as? WebKitTab)
        _ = await settled(crashTab)
        let pid = try XCTUnwrap((crashTab.webView?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        let crashed = await waitUntil(timeout: 10) { crashTab.state.isCrashed }
        XCTAssertTrue(crashed)
        browser.switchToSpace(all[2].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[2].id)
        XCTAssertTrue(crashTab.state.isCrashed || crashTab.isLoaded)
        await assertNoPreviewLeft(browser, "crashed target")
        browser.switchToSpace(all[0].id)

        // A tab whose address is a download, and a blank tab.
        let downloadItem = workspace.openTab(url: fixtureURL("/download/sample.txt"), in: all[3], load: false)
        workspace.setSelectedItem(downloadItem.id, in: all[3])
        browser.switchToSpace(all[3].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[3].id)
        await assertNoPreviewLeft(browser, "download target")
        browser.switchToSpace(all[0].id)
        let blankItem = workspace.openTab(url: URL(string: "about:blank"), in: all[4], load: false)
        workspace.setSelectedItem(blankItem.id, in: all[4])
        browser.switchToSpace(all[4].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[4].id)
        await assertNoPreviewLeft(browser, "about:blank target")
    }

    // MARK: 8. Auto picture-in-picture still fires once

    func scenarioAutoPictureInPictureFiresOnceForASlideThatLeavesAPlayingVideo() async throws {
        registerFixtures()
        let browser = try browser
        let workspace = try workspace
        let auto = browser.autoPictureInPicture
        AereSettings.shared.setAutoPictureInPicture(true)
        defer { AereSettings.shared.setAutoPictureInPicture(false) }
        let second = try workspace.createSpace(name: "Second", theme: .blue)
        let target = workspace.openTab(url: url("20a020", "Target"), in: second, load: false)
        workspace.setSelectedItem(target.id, in: second)
        let video = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: video, button: "#play-video")
        let ready = await waitUntil { video.state.media?.allowsPictureInPicture == true && video.state.media?.hasVideo == true }
        XCTAssertTrue(ready)
        let before = auto.events.filter { $0.kind == .enter }.count
        browser.switchToSpace(second.id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertEqual(auto.events.filter { $0.kind == .enter }.count, before, "not before the slide lands")
        browser.spaceSlide.advance(toFraction: 1)
        let popped = await waitUntil(timeout: 8) { auto.poppedOut.contains(video.id) }
        XCTAssertTrue(popped, "the outgoing video popped out")
        XCTAssertEqual(auto.events.filter { $0.kind == .enter }.count, before + 1, "exactly once")
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(auto.events.filter { $0.kind == .enter }.count, before + 1, "and not again after the neighbour warming")
    }

    // MARK: 9. Interruptions of a live preview

    private func scroll(_ window: NSWindow, at point: NSPoint, dx: Int32, phase: Int64) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)
        else { return XCTFail("event") }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: 1) }
        if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
    }

    private func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }

    func scenarioEveryInterruptionOfALivePreviewLeavesNothingInThePane() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, all, tabs) = try await spaces(3, loaded: true)
        browser.selectTab(id: tabs[0][0].id)
        let allTabs = tabs.flatMap { $0 }
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        let c = browser.rootView.container
        let point = sidebarPoint(browser)

        func begin(_ index: Int = 1) {
            browser.switchToSpace(all[index].id, animated: true)
            browser.spaceSlide.advance(toFraction: 0.4)
        }

        // a) A second request in the other direction while the first settles: the first lands, the second runs back.
        begin()
        XCTAssertTrue(isInPreview(tabs[1][0], browser))
        browser.switchToSpace(all[0].id, animated: true)
        XCTAssertEqual(browser.currentSpaceID, all[1].id, "the first slide landed")
        XCTAssertTrue(isInPreview(tabs[0][0], browser), "the second one shows the page it goes back to")
        XCTAssertEqual(c.previewPane.subviews.compactMap { $0 as? WKWebView }.count, 1, "one page in the pane, never two")
        XCTAssertTrue(isInCard(tabs[1][0], browser))
        browser.spaceSlide.advance(toFraction: 1)
        await assertNoPreviewLeft(browser, "reversed request", tabs: allTabs)

        // b) A key lands the slide.
        begin()
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, keyCode: 17, in: window))
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        browser.commandBar.dismiss()
        await assertNoPreviewLeft(browser, "key press", tabs: allTabs)
        browser.switchToSpace(all[0].id)

        // c) ⌘S (collapse) while sliding.
        begin()
        browser.rootView.setSidebarCollapsed(true, animated: false)
        browser.spaceSlide.finishNow()
        await assertNoPreviewLeft(browser, "collapse", tabs: allTabs)
        browser.rootView.setSidebarCollapsed(false, animated: false)
        browser.switchToSpace(all[0].id)

        // d) An overlay opens.
        begin()
        browser.showSpaceEditor(editing: nil)
        browser.spaceSlide.finishNow()
        browser.dismissOverlay()
        await assertNoPreviewLeft(browser, "overlay", tabs: allTabs)
        browser.switchToSpace(all[0].id)

        // e) A swipe reversed through zero: the preview changes sides, never two pages at once.
        browser.switchToSpace(all[1].id)
        scroll(window, at: point, dx: -4, phase: 1)
        for _ in 0..<6 { scroll(window, at: point, dx: -10, phase: 2) }
        XCTAssertTrue(isInPreview(tabs[2][0], browser), "fingers left = the next Space's page")
        for _ in 0..<14 { scroll(window, at: point, dx: 10, phase: 2) }
        XCTAssertTrue(isInPreview(tabs[0][0], browser), "past zero = the previous Space's page")
        XCTAssertNil(tabs[2][0].webView?.window, "the next page left the window")
        XCTAssertEqual(c.previewPane.subviews.compactMap { $0 as? WKWebView }.count, 1)
        scroll(window, at: point, dx: 0, phase: 8)  // cancelled
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, all[1].id)
        await assertNoPreviewLeft(browser, "cancelled gesture", tabs: allTabs)

        // f) The window closes mid-slide: nothing crashes, the preview is ended.
        let extra = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let extraWindow = try XCTUnwrap(extra.window)
        extraWindow.contentView?.layoutSubtreeIfNeeded()
        extra.switchToSpace(all[0].id)
        extra.switchToSpace(all[2].id, animated: true)
        extra.spaceSlide.advance(toFraction: 0.5)
        extraWindow.close()
        XCTAssertFalse(extra.rootView.container.hasSpacePreview, "window close ended the preview")
        XCTAssertNil(tabs[2][0].webView?.window ?? nil, "the page isn't left in a closed window")
    }

    // MARK: 10. The preview takes no clicks and is not read twice

    func scenarioThePreviewTakesNoClicksAndIsHiddenFromAccessibility() async throws {
        let (browser, all, tabs) = try await spaces(2, loaded: true)
        browser.selectTab(id: tabs[0][0].id)
        let c = browser.rootView.container
        browser.switchToSpace(all[1].id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.7)
        XCTAssertTrue(isInPreview(tabs[1][0], browser))
        XCTAssertTrue(c.previewPane.isAccessibilityHidden(), "VoiceOver reads one page")
        let centre = c.convert(NSPoint(x: c.bounds.midX, y: c.bounds.midY), to: nil)
        let hit = browser.window?.contentView?.hitTest(browser.window!.contentView!.superview?.convert(centre, from: nil) ?? centre)
        XCTAssertFalse(hit?.isDescendant(of: c.previewPane) ?? false, "a click in the middle does not reach the incoming page")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertFalse(c.previewPane.isAccessibilityHidden() && isInPreview(tabs[1][0], browser))
        XCTAssertTrue(isInCard(tabs[1][0], browser))
        let afterHit = browser.window?.contentView?.hitTest(browser.window!.contentView!.superview?.convert(centre, from: nil) ?? centre)
        XCTAssertTrue(afterHit?.isDescendant(of: tabs[1][0].webView!) ?? false, "after landing the page takes clicks")
    }

    // MARK: 11. Hibernation and archive otherwise as before

    func scenarioIdleSweepAndAutoArchiveBehaveAsBeforeOutsideTheWarmSet() async throws {
        let (browser, all, tabs) = try await spaces(4, loaded: true)
        let workspace = browser.workspace
        browser.switchToSpace(all[1].id)
        browser.warmNeighboursNow()
        for item in workspace.items.values { item.lastActiveAt = Date(timeIntervalSinceNow: -86_400) }
        workspace.hibernationSweep(now: Date())
        let freed = await waitUntil(timeout: 5) { !tabs[3][0].isLoaded }
        XCTAssertTrue(freed, "two Spaces away: freed")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(tabs[0][0].isLoaded && tabs[2][0].isLoaded && tabs[1][0].isLoaded)
        // Auto-archive does not know about warming: an idle Today tab of a neighbour is archived like before.
        workspace.archiveSweep(now: Date())
        let archived = await waitUntil(timeout: 5) { workspace.items[tabs[2][0].id] == nil }
        XCTAssertTrue(archived, "an idle Today tab of the warm neighbour is still archived by the 12 h rule")
        assertWarmSetValid(browser, "after the archive sweep")
    }

    // MARK: 12. Warm hidden pages keep their timer back-off, and what they cost

    func scenarioWarmHiddenPagesKeepTheTimerBackOffAndTheirIdleCostIsPrinted() async throws {
        registerFixtures()
        let (browser, all, tabs) = try await spaces(3, loaded: false)
        let workspace = browser.workspace
        let busy = workspace.openTab(url: fixtureURL("/qa/busy"), in: all[1], load: false)
        workspace.setSelectedItem(busy.id, in: all[1])
        browser.warmNeighboursNow()
        let busyTab = try XCTUnwrap(busy.tab as? WebKitTab)
        _ = await settled(busyTab)
        let web = try XCTUnwrap(busyTab.webView)
        XCTAssertNil(web.window, "a warm neighbour is not in a window")
        let preferences = web.configuration.preferences
        let selector = NSSelectorFromString("_hiddenPageDOMTimerThrottlingAutoIncreases")
        if preferences.responds(to: selector) {
            XCTAssertEqual(preferences.value(forKey: "_hiddenPageDOMTimerThrottlingAutoIncreases") as? Bool, true,
                           "the back-off (#261) is on for warm pages")
        }
        func cpuSeconds(_ pid: Int32) -> Double {
            var info = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
            guard result == 0 else { return 0 }
            var base = mach_timebase_info_data_t()
            mach_timebase_info(&base)
            return Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1_000_000_000
        }
        func processID(_ tab: WebKitTab) -> Int32? { (tab.webView?.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value }
        // The two neighbours' static pages plus the busy one: CPU over 4 s, per page process.
        let pids = Set([tabs[0][0], tabs[2][0], busyTab].compactMap(processID))
        let start = pids.map(cpuSeconds)
        try await Task.sleep(for: .seconds(4))
        let used = zip(pids, start).map { cpuSeconds($0) - $1 }
        print(String(format: "INSTANT-SWITCH-QA-METRIC warm hidden pages: %d processes, cpu_seconds_over_4s=%@",
                     pids.count, used.map { String(format: "%.3f", $0) }.joined(separator: " / ")))
        // A page with a 4 ms timer that does work each tick must be throttled while hidden (a visible one would use
        // about a core): generous bound for a loaded test Mac.
        XCTAssertLessThan(used.max() ?? 0, 3.5, "a hidden warm page is not running at full speed")
    }

    // MARK: 13. Cost of putting the live page in the card

    /// What attaching the target's live web view to the card costs on the main thread (reparent, layout, the notice
    /// binding, the backdrop), measured on a warm page, three times, plus taking it away.
    func scenarioMetricAttachingTheLivePageToTheCard() async throws {
        let (browser, all, tabs) = try await spaces(2, loaded: true)
        browser.selectTab(id: tabs[0][0].id)
        _ = all
        let container = browser.rootView.container
        func ms(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        var begin: [Double] = [], end: [Double] = []
        for _ in 0..<3 {
            begin.append(ms { _ = container.beginSpacePush(tab: tabs[1][0], direction: 1) })
            container.setSpacePush(progress: 0.5)
            end.append(ms { container.endSpacePreview() })
            try await Task.sleep(for: .milliseconds(100))
        }
        print(String(format: "INSTANT-SWITCH-QA-METRIC attach live page: begin_ms=%@ end_ms=%@",
                     begin.map { String(format: "%.1f", $0) }.joined(separator: "/"), end.map { String(format: "%.1f", $0) }.joined(separator: "/")))
    }
}
