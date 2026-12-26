@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import WebKit
import XCTest

/// End-to-end scenarios: multi-profile research, OAuth and Peek triage, ad-heavy sites, external links, lectures, extensions,
/// keyboard-only and incognito sessions, tab overload, theming and multi-day persistence.
@MainActor
final class ScenariosE2ETests: AereE2ETestCase {
    /// A multi-profile research day; OAuth sign-in popup, Peek triage and promote to split.
    ///
    /// Merged from: ScenarioWorkflowsE2ETests.testMultiProfileResearchDay, ScenarioWorkflowsE2ETests.testOAuthSignInPeekTriageAndPromoteToSplit.
    /// Guards lessons: #649.
    func testResearchDayAndOAuthPeekTriage() async throws {
        try await freshScenario("ScenarioWorkflows.testMultiProfileResearchDay (#649)", first: true) { try await self.scenarioWorkflows_multiProfileResearchDay() }
        try await freshScenario("ScenarioWorkflows.testOAuthSignInPeekTriageAndPromoteToSplit") { try await self.scenarioWorkflows_oAuthSignInPeekTriageAndPromoteToSplit() }
    }

    /// The ad-heavy-site taming pipeline; an external link through ATC, Little Arc promotion and a download.
    ///
    /// Merged from: ScenarioWorkflowsE2ETests.testAdHeavySiteTamingPipeline, ScenarioWorkflowsE2ETests.testExternalLinkThroughATCLittleArcPromotionAndDownload.
    func testAdHeavySitesAndExternalLinks() async throws {
        try await freshScenario("ScenarioWorkflows.testAdHeavySiteTamingPipeline", first: true) { try await self.scenarioWorkflows_adHeavySiteTamingPipeline() }
        try await freshScenario("ScenarioWorkflows.testExternalLinkThroughATCLittleArcPromotionAndDownload") { try await self.scenarioWorkflows_externalLinkThroughATCLittleArcPromotionAndDownload() }
    }

    /// Lecture video with notes, split, mini-player and hibernation; a zip extension across profiles.
    ///
    /// Merged from: ScenarioWorkflowsE2ETests.testLectureVideoNotesSplitMiniPlayerAndHibernation, ScenarioWorkflowsE2ETests.testZipExtensionWorkflowAcrossProfiles.
    /// Guards lessons: #131.
    func testLectureVideoAndZipExtensionAcrossProfiles() async throws {
        try await freshScenario("ScenarioWorkflows.testLectureVideoNotesSplitMiniPlayerAndHibernation (#131)", first: true) { try await self.scenarioWorkflows_lectureVideoNotesSplitMiniPlayerAndHibernation() }
        try await freshScenario("ScenarioWorkflows.testZipExtensionWorkflowAcrossProfiles") { try await self.scenarioWorkflows_zipExtensionWorkflowAcrossProfiles() }
    }

    /// A keyboard-only power-user session; an incognito session and profile cleanup; a three-pane workspace with live Boost, inspector and find.
    ///
    /// Merged from: ScenarioPowerUserE2ETests.testKeyboardOnlyPowerUserSession, ScenarioPowerUserE2ETests.testIncognitoSessionAndProfileCleanup, ScenarioPowerUserE2ETests.testThreePaneWorkspaceWithLiveBoostInspectorAndFind.
    func testKeyboardOnlyIncognitoAndThreePaneSessions() async throws {
        try await freshScenario("ScenarioPowerUser.testKeyboardOnlyPowerUserSession", first: true) { try await self.scenarioPowerUser_keyboardOnlyPowerUserSession() }
        try await freshScenario("ScenarioPowerUser.testIncognitoSessionAndProfileCleanup") { try await self.scenarioPowerUser_incognitoSessionAndProfileCleanup() }
        try await freshScenario("ScenarioPowerUser.testThreePaneWorkspaceWithLiveBoostInspectorAndFind") { try await self.scenarioPowerUser_threePaneWorkspaceWithLiveBoostInspectorAndFind() }
    }

    /// Tab overload recovery.
    ///
    /// Merged from: ScenarioPowerUserE2ETests.testTabOverloadRecovery.
    func testTabOverloadRecovery() async throws {
        try await freshScenario("ScenarioPowerUser.testTabOverloadRecovery", first: true) { try await self.scenarioPowerUser_tabOverloadRecovery() }
    }

    /// Design theme and accessibility journey (sets NSApp.appearance, so it runs alone).
    ///
    /// Merged from: ScenarioPowerUserE2ETests.testDesignThemeAndAccessibilityJourney.
    func testDesignThemeAndAccessibilityJourney() async throws {
        try await freshScenario("ScenarioPowerUser.testDesignThemeAndAccessibilityJourney", first: true) { try await self.scenarioPowerUser_designThemeAndAccessibilityJourney() }
    }

    /// Multi-day persistence and crash recovery.
    ///
    /// Merged from: ScenarioPowerUserE2ETests.testMultiDayPersistenceAndCrashRecovery.
    func testMultiDayPersistenceAndCrashRecovery() async throws {
        try await freshScenario("ScenarioPowerUser.testMultiDayPersistenceAndCrashRecovery", first: true) { try await self.scenarioPowerUser_multiDayPersistenceAndCrashRecovery() }
    }

    // MARK: - From ScenarioWorkflowsE2ETests
    // M7 Tier 4, part 1: real-world journeys that chain several features (TEST_INFRA T4-01 … T4-06). Each one is
    // a short story told through the real chrome; each runs in a few seconds.

    func count(_ path: String, _ origin: LocalHTTPFixtureServer.Origin = .primary) -> Int {
        fixtureServer.requestCount(matchingPath: path, origin: origin)
    }

    func commandBarRows() -> [CommandBarSuggestion] {
        guard let panel = commandBarPanel() else { return [] }
        return (0..<CommandBarSuggestion.maxRows).compactMap { index in
            (driver.findView(identifier: "aere.commandBarResult.\(index)", in: panel) as? CommandBarRowView)?.suggestion
        }
    }

    /// T4-01 — a research day split between a Personal and a Work profile: separate sign-ins, an extension
    /// only at work, trackers blocked on both sides, and ⌘T hopping between the two Spaces.
    func scenarioWorkflows_multiProfileResearchDay() async throws {
        try await waitForContentBlocker()
        let browser = try browser
        let window = try mainWindow(of: browser)
        let personal = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)
        let scratch = try makeScratchDirectory("t4-research")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Morning, Personal: sign in and read a tracker-heavy page.
        _ = try await openTabAndWait(fixtureURL("/cookie-set?name=acct&val=personal1"))
        let news = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        var (report, _) = try await adReport(news)
        XCTAssertEqual(report, "first,custom")

        // Work: its own sign-in, its own extension, the same blocking.
        browser.switchToSpace(work.id)
        _ = try await openTabAndWait(fixtureURL("/cookie-set?name=acct&val=work1"))
        let folder = try writeTestExtension(in: scratch, name: "Work Helper", key: "workHelper")
        let record = try await installAndAllow(folder, named: "Work Helper", in: browser)
        let notes = try await openTabAndWait(fixtureURL("/page-a?title=Work%20Notes"))
        let workCookies = try await jsString("document.cookie", in: notes) ?? ""
        XCTAssertTrue(workCookies.contains("acct=work1") && !workCookies.contains("personal1"), workCookies)
        let workAds = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        (report, _) = try await adReport(workAds)
        XCTAssertEqual(report, "first,custom", "Work blocks trackers too")
        let target = try await openExtensionTarget(in: browser)
        let injected = await extensionMarker("workHelper", in: target, expectInjected: true)
        XCTAssertTrue(injected)
        XCTAssertEqual(target.profile, workProfile.tabProfile)

        // Back to Personal through ⌘T: no Work cookie, no Work extension.
        browser.switchToSpace(personal.id)
        let personalTarget = try await openExtensionTarget(in: browser)
        let leaked = await extensionMarker("workHelper", in: personalTarget, expectInjected: false)
        XCTAssertFalse(leaked)
        XCTAssertNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
        let personalCookies = try await jsString("document.cookie", in: personalTarget) ?? ""
        XCTAssertTrue(personalCookies.contains("acct=personal1") && !personalCookies.contains("work1"), personalCookies)

        // (Separate profiles) Personal's ⌘T doesn't suggest Work's tabs; Work's Space is reached through its dot.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        try typeInCommandBar("work notes")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(commandBarRows().firstIndex { $0.kind == .tab && $0.title == "Work Notes" }, "Another profile's tab isn't suggested")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        browser.switchToSpace(work.id)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        try typeInCommandBar("work notes")
        let tabRow = try XCTUnwrap(commandBarRows().firstIndex { $0.kind == .tab && $0.title == "Work Notes" })
        for _ in 0..<tabRow { try commandBarCommand(#selector(NSResponder.moveDown(_:))) }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(browser.currentSpaceID, work.id, "Work's ⌘T finds its own tab")
        XCTAssertEqual(browser.selectedTabID, notes.id)
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))

        for path in ["/ads/banner.js", "/trackers/pixel.gif", "/analytics/collect"] {
            XCTAssertEqual(count(path), 0, "\(path) never reached the server")
        }
    }

    /// T4-02 — sign in through an OAuth popup, triage two links with Peek (dismiss one, expand the other), and
    /// work on the expanded page beside its source in a resized split.
    func scenarioWorkflows_oAuthSignInPeekTriageAndPromoteToSplit() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)

        let opener = try await openTabAndWait(fixtureURL("/oauth-start"))
        _ = try await js("document.getElementById('open-popup').click(); 0", in: opener)
        let opened = await waitUntil { browser.selectedTab?.openerID == opener.id }
        XCTAssertTrue(opened)
        let popup = try XCTUnwrap(browser.selectedTab)
        let popupLoaded = await waitForLoad(of: popup, title: "OAuth Popup")
        XCTAssertTrue(popupLoaded)
        _ = try await js("document.getElementById('approve-oauth').click(); 0", in: popup)
        let authed = await waitUntilAsync { (try? await self.text("#oauth-status", in: opener)) == "authed:tok_123" }
        XCTAssertTrue(authed, "Signed in through the popup")
        XCTAssertEqual(browser.selectedTabID, opener.id, "The popup closed itself")

        let source = try await openTabAndWait(fixtureURL("/peek-source"))
        browser.showPeek(fixtureURL("/peek-target"), from: source.id)
        let first = try XCTUnwrap(browser.peek)
        let firstLoaded = await waitForLoad(of: first.tab, title: "Fold Target")
        XCTAssertTrue(firstLoaded)
        let peekCookie = try await text("#peek-cookie", in: first.tab) ?? ""
        XCTAssertTrue(peekCookie.contains("aere_oauth=verified_user"), "Fold sees the sign-in: \(peekCookie)")
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        XCTAssertNil(browser.peek, "The first link is dismissed")
        XCTAssertTrue((first.tab as? WebKitTab)?.isClosed ?? false)

        browser.showPeek(fixtureURL("/peek-step2"), from: source.id)
        let second = try XCTUnwrap(browser.peek)
        let secondLoaded = await waitForLoad(of: second.tab, title: "Fold Step 2")
        XCTAssertTrue(secondLoaded)
        let token = try await loadToken(of: second.tab)
        browser.expandPeek()
        let expanded = second.tab
        XCTAssertEqual(browser.selectedTabID, expanded.id)

        browser.selectTab(id: source.id)
        XCTAssertTrue(browser.addToSplit(expanded.id))
        let split = try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window) as? SplitContainerView)
        window.layoutIfNeeded()
        let before = split.paneWidths()
        let divider = try XCTUnwrap(driver.findView(identifier: "aere.splitDivider.0", in: window))
        drag(from: windowCenter(of: divider), by: 80, in: window)
        window.layoutIfNeeded()
        XCTAssertEqual(split.paneWidths()[0], before[0] + 80, accuracy: 2, "The divider moved")
        let fractions = try XCTUnwrap(workspace.splitGroup(containing: source.id)?.fractions)
        XCTAssertGreaterThan(fractions[0], 0.5)
        let tokenAfter = try await loadToken(of: expanded)
        XCTAssertEqual(tokenAfter, token, "Expanded and split without reloading")
        XCTAssertEqual(count("/peek-step2"), 1)
    }

    /// T4-03 — taming an ad-heavy site: trackers blocked, a nag banner zapped for good, house-style CSS that
    /// survives Reader, and the article clipped and annotated in an Easel.
    func scenarioWorkflows_adHeavySiteTamingPipeline() async throws {
        try await waitForContentBlocker()
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let profileID = browser.currentSpace.profileID

        let news = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        let (report, display) = try await adReport(news)
        XCTAssertEqual(report, "first,custom")
        XCTAssertEqual(display, "none")

        // Zap the banner, then add house style: one Boost for the origin carries both.
        let banner = try await openTabAndWait(fixtureURL("/boost-target"))
        _ = workspace.boosts.addZapRule("#zap-me", origin: origin, profileID: profileID)
        let existing = try XCTUnwrap(workspace.boosts.boost(origin: origin, profileID: profileID))
        workspace.boosts.save(origin: origin, profileID: profileID, css: existing.css + "\narticle h1 { color: rgb(200, 0, 0); }",
                              js: existing.js)
        try await reloadPageAndWait(banner)
        let zapped = try await jsString("getComputedStyle(document.getElementById('zap-me')).display", in: banner)
        XCTAssertEqual(zapped, "none", "The zapped banner stays gone after a reload")

        let article = try await openTabAndWait(fixtureURL("/article"))
        let styled = await waitUntilAsync {
            ((try? await self.jsString("getComputedStyle(document.querySelector('article h1')).color", in: article)) ?? nil)
                == "rgb(200, 0, 0)"
        }
        XCTAssertTrue(styled)
        let readable = await waitUntil { article.state.isReaderAvailable }
        XCTAssertTrue(readable)
        browser.showReader()
        let reader = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(reader)
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.readerOverlay", in: window))
        let stillStyled = try await jsString("getComputedStyle(document.querySelector('article h1')).color", in: article)
        XCTAssertEqual(stillStyled, "rgb(200, 0, 0)", "The Touch-up survives Reader")

        XCTAssertTrue(try clipSelectedPageToEasel(in: browser))
        var easelID: UUID?
        let clipped = await waitUntil(timeout: 5) {
            easelID = workspace.items.values.first { $0.kind == .easel }?.id
            return easelID.map { workspace.easelDocument($0).clips.count == 1 } ?? false
        }
        XCTAssertTrue(clipped)
        let id = try XCTUnwrap(easelID)
        XCTAssertEqual(workspace.easelDocument(id).clips.first?.title, "Aere Architecture Deep Dive")
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelAddTextButton", in: window))
        driver.typeText("Read the reparenting part again", into: try textField("aere.easelTextField.0", in: window))
        let annotated = await waitUntil { workspace.easelDocument(id).texts.first?.text == "Read the reparenting part again" }
        XCTAssertTrue(annotated, "The note is on the Sketchbook with the clip")
        XCTAssertEqual(count("/trackers/pixel.gif"), 0)
        XCTAssertEqual(count("/ads/banner.js"), 0)
    }

    /// T4-04 — a link from another app is routed by ATC into Little Arc, promoted into the Space, and a file
    /// is downloaded from it and shows in the downloads popover.
    func scenarioWorkflows_externalLinkThroughATCLittleArcPromotionAndDownload() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let downloads = try XCTUnwrap(browser.engine as? WebKitTabEngine).downloads
        let (_, work) = try makeWorkSpace(in: browser)
        _ = try workspace.airTraffic.addRule(kind: .regex, pattern: "^https?://.*/atc/little/.*$", targetSpaceID: nil)
        workspace.airTraffic.setFallback(spaceID: work.id)

        driver.openExternalURL(fixtureURL("/atc/unmatched"))
        XCTAssertTrue(app.littleArcControllers.isEmpty, "Unmatched links go to the fallback Space")
        XCTAssertEqual(browser.currentSpaceID, work.id)

        driver.openExternalURL(fixtureURL("/atc/little/quick"))
        let littleArc = try XCTUnwrap(app.littleArcControllers.first, "The regex rule sends it to Paper Plane")
        let loaded = await waitForLoad(of: littleArc.tab, title: "ATC Little")
        XCTAssertTrue(loaded)
        let panel = try XCTUnwrap(littleArc.window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcPromoteButton", in: panel))
        XCTAssertEqual(browser.selectedTabID, littleArc.tab.id, "Promoted into the window's Space")
        XCTAssertEqual(workspace.items[littleArc.tab.id]?.spaceID, work.id)

        littleArc.tab.load(fixtureURL("/download/sample.txt"))
        let finished = await waitUntil(timeout: 10) { downloads.items.last?.status == .finished }
        let downloadState = downloads.items.map { "\($0.displayName) \($0.status) \($0.progress) \($0.destination?.path ?? "-")" }
        XCTAssertTrue(finished, "downloads: \(downloadState); tab url \(littleArc.tab.state.url?.absoluteString ?? "-"), "
                      + "loading \(littleArc.tab.state.isLoading), dir \(downloads.directory.path), "
                      + "asks \(downloads.asksWhereToSave()), dir exists \(FileManager.default.fileExists(atPath: downloads.directory.path)), "
                      + "contents \((try? FileManager.default.contentsOfDirectory(atPath: downloads.directory.path)) ?? [])")
        let item = try XCTUnwrap(downloads.items.last)
        XCTAssertEqual(item.filename, "aere-sample.txt")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(item.destination)).count, 1024)
        browser.showDownloads()
        let card = try XCTUnwrap(driver.findView(identifier: "aere.libraryCard", in: window) as? LibraryCard)
        XCTAssertEqual(card.section, .downloads)
        XCTAssertEqual(card.shown.downloads.first?.item.filename, "aere-sample.txt")
        browser.dismissOverlay()
    }

    /// T4-05 — a lecture video beside notes in a split, the sidebar collapsed and back, a detour to another tab
    /// while the video keeps playing (mini-player, hibernation sweep) and an Easel of notes that stays put.
    func scenarioWorkflows_lectureVideoNotesSplitMiniPlayerAndHibernation() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let lecture = try await openTabAndWait(fixtureURL("/media/video"))
        try await startMediaPlayback(of: lecture, button: "#play-video")
        let notes = try await openTabAndWait(fixtureURL("/form"))
        try await setInputValue("#name-input", "lecture notes", in: notes)
        browser.selectTab(id: lecture.id)
        XCTAssertTrue(browser.addToSplit(notes.id))

        browser.toggleSidebar()
        XCTAssertTrue(browser.isSidebarCollapsed)
        browser.toggleSidebar()
        XCTAssertEqual(lecture.state.media?.isPlaying, true, "Layout changes don't stop the video")

        let easelID = try XCTUnwrap(browser.newEasel())
        let canvas = browser.easelCanvas(for: easelID)
        canvas.addText("Lecture 3: reparenting")
        canvas.addStroke([CGPoint(x: 40, y: 40), CGPoint(x: 120, y: 90), CGPoint(x: 200, y: 60)])

        let detour = try await openTabAndWait(fixtureURL("/page-c"))
        XCTAssertEqual(browser.selectedTabID, detour.id)
        let bar = try XCTUnwrap(driver.findView(identifier: "aere.mediaControlsBar", in: window))
        let shown = await waitUntil { !bar.isHidden }
        XCTAssertTrue(shown, "The mini-player shows the lecture")
        XCTAssertEqual(browser.mediaItemID, lecture.id)
        workspace.hibernationSweep(now: Date().addingTimeInterval(2 * workspace.hibernationThreshold))
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(notes.isLoaded, "Typed notes keep the pane loaded (#814/#815)")
        try await setInputValue("#name-input", "", in: notes)   // the form's default: nothing typed any more
        workspace.hibernationSweep(now: Date().addingTimeInterval(2 * workspace.hibernationThreshold))
        let notesSlept = await waitUntil { !notes.isLoaded }
        XCTAssertTrue(notesSlept, "The idle notes pane hibernates once nothing typed is left")
        XCTAssertTrue(lecture.isLoaded, "The playing lecture doesn't")

        browser.selectTab(id: lecture.id)
        XCTAssertEqual(browser.displayedItemIDs, [lecture.id, notes.id], "Back to the split")
        let notesBack = await waitForLoad(of: notes, title: "Fixture Form")
        XCTAssertTrue(notesBack)
        let status = try await text("#media-status", in: lecture)
        XCTAssertEqual(status, "MEDIA-PLAYING")
        let document = workspace.easelDocument(easelID)
        XCTAssertEqual(document.texts.map(\.text), ["Lecture 3: reparenting"])
        XCTAssertEqual(document.strokes.count, 1)
    }

    /// T4-06 — a zipped extension installed for Work: its popup reads the Work tab, its content script marks
    /// Work pages, and the Personal profile never sees it.
    func scenarioWorkflows_zipExtensionWorkflowAcrossProfiles() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let personal = browser.currentSpace
        let (_, work) = try makeWorkSpace(in: browser)
        let scratch = try makeScratchDirectory("t4-zip")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let archive = try dittoZip(try writeTestExtension(in: scratch, name: "Zip Helper", key: "zipHelper"))

        browser.switchToSpace(work.id)
        let record = try await installAndAllow(archive, named: "Zip Helper", in: browser)
        let target = try await openExtensionTarget(in: browser)
        let injected = await extensionMarker("zipHelper", in: target, expectInjected: true)
        XCTAssertTrue(injected)
        let card = try await openExtensionPopup(record.id, in: window)
        let popup = try XCTUnwrap(card.popupWebView)
        var title: String?
        let answered = await waitUntilAsync(timeout: 10) {
            title = try? await popup.evaluateJavaScript("document.getElementById('tab-title')?.textContent") as? String
            return title != nil && title != "pending"
        }
        XCTAssertTrue(answered)
        XCTAssertEqual(title, "Extension Target", "The popup reads the active Work tab")
        browser.dismissOverlay()

        browser.switchToSpace(personal.id)
        XCTAssertNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))
        let personalTarget = try await openExtensionTarget(in: browser)
        let leaked = await extensionMarker("zipHelper", in: personalTarget, expectInjected: false)
        XCTAssertFalse(leaked, "Personal stays clean")
    }

    // MARK: - From ScenarioPowerUserE2ETests
    // M7 Tier 4, part 2: keyboard-only use, an incognito session, a multi-pane workspace, recovering from tab
    // overload, a design and accessibility pass, and several "days" of persistence with a crash in between
    // (TEST_INFRA T4-07 … T4-12).

    func key(_ characters: String, _ flags: NSEvent.ModifierFlags = .command, keyCode: UInt16 = 0,
                     in window: NSWindow) {
        driver.sendKeyEquivalent(characters: characters, modifierFlags: flags, keyCode: keyCode, in: window)
    }

    /// Types `text` into the open Command Bar and presses ↓ until the first row matching `where` is selected,
    /// then Return.
    func commandBarChoose(_ text: String, where predicate: @escaping (CommandBarSuggestion) -> Bool) async throws {
        try typeInCommandBar(text)
        var index: Int?
        let found = await waitUntil { index = self.commandBarRows().firstIndex(where: predicate); return index != nil }
        XCTAssertTrue(found, "No Command Bar row for \(text): \(commandBarRows().map(\.title))")
        for _ in 0..<(index ?? 0) { try commandBarCommand(#selector(NSResponder.moveDown(_:))) }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
    }

    func findLabel(in window: NSWindow) -> String? {
        (driver.findView(identifier: "aere.findMatchLabel", in: window) as? NSTextField)?.stringValue
    }

    /// How many controls `auditControls` has looked at (so an audit that found nothing to check fails).
    var auditedControls = 0

    /// Visible controls under `root` that lack an `aere.*` identifier or an accessibility label.
    func auditControls(in root: NSView) -> [String] {
        var problems: [String] = []
        func walk(_ view: NSView) {
            guard !view.isHiddenOrHasHiddenAncestor else { return }
            if view is WKWebView || view is NSScroller { return }
            let isControl: Bool
            if let field = view as? NSTextField {
                isControl = field.isEditable
            } else {
                isControl = view is NSControl
            }
            if isControl, view.frame.width > 1, view.frame.height > 1 {
                auditedControls += 1
                let identifier = view.accessibilityIdentifier()
                let label = view.accessibilityLabel() ?? (view as? NSButton)?.title ?? ""
                let placeholder = (view as? NSTextField)?.placeholderString ?? ""
                let name = "\(type(of: view)) \(identifier.isEmpty ? "(no id)" : identifier)"
                if !identifier.hasPrefix("aere.") { problems.append("\(name): no aere.* identifier") }
                if label.isEmpty && placeholder.isEmpty { problems.append("\(name): no label") }
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return problems
    }

    /// T4-07 — a session driven only by shortcuts, starting with focus inside a web form: open, navigate,
    /// find, zoom, switch tabs and Spaces, collapse the sidebar, open Little Arc, close and reopen a tab.
    func scenarioPowerUser_keyboardOnlyPowerUserSession() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let home = browser.currentSpace
        let other = try workspace.createSpace(name: "Reading", theme: .green)

        let form = try await openTabAndWait(fixtureURL("/form"))
        _ = try await js("document.getElementById('name-input').focus(); 0", in: form)

        // ⌘T + address + Return, even with a web field focused.
        key("t", in: window)
        XCTAssertNotNil(commandBarPanel(), "⌘T beats the focused field")
        try typeInCommandBar(fixtureURL("/find-target").absoluteString)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let findTab = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: findTab, title: "Find Target")
        XCTAssertTrue(loaded)

        // ⌘F, type, ⌘G, Esc.
        key("f", in: window)
        XCTAssertTrue(browser.isFindBarVisible)
        driver.typeText("needle", into: try textField("aere.findInput", in: window))
        let counted = await waitUntil { self.findLabel(in: window) == "1 of 3" }
        XCTAssertTrue(counted)
        key("g", in: window)
        let stepped = await waitUntil { self.findLabel(in: window) == "2 of 3" }
        XCTAssertTrue(stepped)
        key("\u{1b}", [], keyCode: 53, in: window)
        XCTAssertFalse(browser.isFindBarVisible)

        // ⌘= / ⌘0.
        key("=", in: window)
        XCTAssertEqual(findTab.pageZoom, 1.1, accuracy: 0.001)
        key("0", in: window)
        XCTAssertEqual(findTab.pageZoom, 1, accuracy: 0.001)

        // ⌘L to navigate in place, ⌘[ back.
        key("l", in: window)
        try typeInCommandBar(fixtureURL("/page-a").absoluteString)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let navigated = await waitForLoad(of: findTab, title: "Page A")
        XCTAssertTrue(navigated)
        key("[", in: window)
        let back = await waitForLoad(of: findTab, title: "Find Target")
        XCTAssertTrue(back)

        // ⌘1 and ⌘⌥↓ move between tabs.
        key("1", in: window)
        XCTAssertEqual(browser.selectedTabID, browser.visibleTabs.first?.id)
        key("", [.command, .option], keyCode: 125, in: window)
        XCTAssertEqual(browser.selectedTabID, browser.visibleTabs.dropFirst().first?.id)

        // A Space through ⌘T, then back.
        key("t", in: window)
        try await commandBarChoose("reading") { $0.kind == .space }
        XCTAssertEqual(browser.currentSpaceID, other.id)
        key("t", in: window)
        try await commandBarChoose(home.name) { $0.kind == .space }
        XCTAssertEqual(browser.currentSpaceID, home.id)

        // ⌘S twice, ⌥⌘N, ⌘W and ⇧⌘T.
        key("s", in: window)
        XCTAssertTrue(browser.isSidebarCollapsed)
        key("s", in: window)
        XCTAssertFalse(browser.isSidebarCollapsed)
        key("n", [.command, .option], keyCode: 45, in: window)
        XCTAssertEqual(app.littleArcControllers.count, 1, "⌥⌘N opens Paper Plane")
        app.littleArcControllers.first?.window?.close()
        browser.selectTab(id: findTab.id)
        key("w", in: window)
        XCTAssertNil(workspace.items[findTab.id], "⌘W closes the tab")
        key("T", [.command, .shift], in: window)
        await browser.waitForReopens()
        let reopened = try XCTUnwrap(browser.selectedTab)
        let reopenedLoaded = await waitForLoad(of: reopened, title: "Find Target")
        XCTAssertTrue(reopenedLoaded, "⇧⌘T brings it back")
        XCTAssertTrue(window.firstResponder != nil, "Focus is never lost")
        XCTAssertFalse(NSApp.isActive)
    }

    /// T4-08 — an incognito session (sign-in cookie, a download, a denied microphone prompt) leaves nothing
    /// behind when closed; then the active named profile is deleted while its tabs are showing.
    func scenarioPowerUser_incognitoSessionAndProfileCleanup() async throws {
        let browser = try browser
        let workspace = try workspace
        let downloads = try XCTUnwrap(browser.engine as? WebKitTabEngine).downloads

        let incognito = app.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let signIn = incognito.openTab(url: fixtureURL("/cookie-set?name=secret&val=private1"))
        let signedIn = await waitForLoad(of: signIn, title: "Cookie Set")
        XCTAssertTrue(signedIn)
        signIn.load(fixtureURL("/download/sample.txt"))
        let downloaded = await waitUntil(timeout: 10) { downloads.items.contains { $0.isPrivate && $0.status == .finished } }
        XCTAssertTrue(downloaded)
        let privateFile = try XCTUnwrap(downloads.items.first { $0.isPrivate }?.destination)

        let mic = incognito.openTab(url: fixtureURL("/permissions-cam-mic"))
        let micLoaded = await waitForLoad(of: mic, title: "Permissions")
        XCTAssertTrue(micLoaded)
        let micTab = try XCTUnwrap(mic as? WebKitTab)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        var answers: [Bool] = []
        micTab.handlePermissionRequest([.microphone], origin: origin, displayHost: "127.0.0.1") { answers.append($0) }
        let prompted = await waitUntil { self.driver.findView(identifier: "aere.permissionPrompt", in: privateWindow) != nil }
        XCTAssertTrue(prompted)
        // (EN-2) A permission card ignores presses in its first moment.
        await waitUntilTakesAnswers("aere.permissionDenyButton", in: privateWindow)
        XCTAssertTrue(driver.pressElement(identifier: "aere.permissionDenyButton", in: privateWindow))
        XCTAssertEqual(answers, [false], "Denied")
        let stored = await app.store?.storedSiteSettings() ?? []
        XCTAssertFalse(stored.contains { $0.permissions[.microphone] != nil }, "Incognito decisions never reach the store")

        privateWindow.performClose(nil)
        let closed = await waitUntil { !privateWindow.isVisible }
        XCTAssertTrue(closed)
        XCTAssertTrue((signIn as? WebKitTab)?.isClosed ?? false)
        XCTAssertFalse(downloads.items.contains { $0.isPrivate }, "The download entry is gone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: privateFile.path), "…the saved file is the user's")

        // A fresh incognito window starts clean; the normal profile never saw the cookie.
        let fresh = app.openIncognitoWindow()
        let probe = fresh.openTab(url: fixtureURL("/page-a"))
        let probeLoaded = await waitForLoad(of: probe, title: "Page A")
        XCTAssertTrue(probeLoaded)
        let freshCookies = try await jsString("document.cookie", in: probe) ?? ""
        XCTAssertFalse(freshCookies.contains("secret"), freshCookies)
        fresh.window?.close()
        let normal = try await openTabAndWait(fixtureURL("/page-a"))
        let normalCookies = try await jsString("document.cookie", in: normal) ?? ""
        XCTAssertFalse(normalCookies.contains("secret"), normalCookies)

        // Delete the active named profile with its tabs on screen.
        let home = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)
        browser.switchToSpace(work.id)
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let doomed = [a, b].compactMap { $0 as? WebKitTab }
        var deleteError: Error?
        var deleted = false
        try workspace.deleteProfile(workProfile.id) { error in
            deleteError = error
            deleted = true
        }
        XCTAssertEqual(browser.currentSpaceID, home.id, "The window falls back to a remaining Space")
        XCTAssertTrue(doomed.allSatisfy(\.isClosed), "Its web views are released")
        XCTAssertTrue(doomed.allSatisfy { $0.webView == nil })
        let finished = await waitUntil(timeout: 10) { deleted }
        XCTAssertTrue(finished)
        XCTAssertNil(deleteError)
        XCTAssertNil(workspace.profile(workProfile.id))
        XCTAssertNotNil(try webView(of: normal), "The remaining profile keeps working")
    }

    /// T4-09 — three panes (docs, a boosted preview, notes): a live Boost edit reaches only its pane, ⌥⌘I
    /// inspects that pane, and ⌘F searches only the focused one.
    func scenarioPowerUser_threePaneWorkspaceWithLiveBoostInspectorAndFind() async throws {
        let browser = try browser
        let workspace = try workspace
        let window = try mainWindow(of: browser)
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let docs = try await openTabAndWait(fixtureURL("/find/pane0"))
        let preview = browser.openTab(url: fixtureURL("/boost-target", secondary: true))
        let previewLoaded = await waitForLoad(of: preview, title: "Touch-up Target")
        XCTAssertTrue(previewLoaded)
        let notes = try await openTabAndWait(fixtureURL("/find/pane1"))
        browser.selectTab(id: docs.id)
        XCTAssertTrue(browser.addToSplit(preview.id))
        XCTAssertTrue(browser.addToSplit(notes.id))
        XCTAssertEqual(browser.displayedItemIDs, [docs.id, preview.id, notes.id])
        let tokens = [try await loadToken(of: docs), try await loadToken(of: preview), try await loadToken(of: notes)]

        // A Boost saved for the preview's origin applies live, without a reload, and only there.
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/", secondary: true)))
        workspace.boosts.save(origin: origin, profileID: browser.currentSpace.profileID, css: "",
                              js: "document.getElementById('boost-marker').textContent = 'Live Preview Touch-up';")
        let live = await waitUntilAsync {
            ((try? await self.text("#boost-marker", in: preview)) ?? nil) == "Live Preview Touch-up"
        }
        XCTAssertTrue(live, "The Touch-up reaches the open preview")
        let previewToken = try await loadToken(of: preview)
        XCTAssertEqual(previewToken, tokens[1], "…without reloading it")

        browser.focusPane(1)
        key("i", [.command, .option], keyCode: 34, in: window)
        XCTAssertEqual(engine.inspectorRequests.last, preview.id)

        browser.focusPane(2)
        key("f", in: window)
        driver.typeText("match", into: try textField("aere.findInput", in: window))
        let onlyNotes = await waitUntil { self.findLabel(in: window) == "1 of 1" }
        XCTAssertTrue(onlyNotes, "Find searches pane 2 only (got \(findLabel(in: window) ?? "nil"))")
        let selection = try await jsString("window.getSelection().toString()", in: docs)
        XCTAssertEqual(selection, "", "Pane 0 isn't searched")
        key("\u{1b}", [], keyCode: 53, in: window)

        let after = [try await loadToken(of: docs), try await loadToken(of: preview), try await loadToken(of: notes)]
        XCTAssertEqual(after, tokens, "All three panes stayed live")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/find/pane0"), 1)
    }

    /// T4-10 — too many tabs: idle ones hibernate and come back with their scroll position and history, stale
    /// Today tabs are archived while pinned ones stay, and ⌘T brings an archived page back.
    func scenarioPowerUser_tabOverloadRecovery() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["--archive-threshold-seconds=2"])
        let browser = try browser
        let workspace = try workspace
        let reading = try await openTabAndWait(fixtureURL("/page-a?title=Overload%20Start"))
        reading.load(fixtureURL("/long-scroll"))
        let scrolled = await waitForLoad(of: reading, title: "Long Scroll")
        XCTAssertTrue(scrolled)
        _ = try await js("window.scrollTo(0, 1800); 0", in: reading)
        let atPosition = await waitUntilAsync { ((try? await self.js("Math.round(window.scrollY)", in: reading)) as? Int) == 1800 }
        XCTAssertTrue(atPosition)

        let pinned = try await openTabAndWait(fixtureURL("/page-a?title=Pinned%20Reference"))
        try chooseMenuItem("aere.menu.pin", for: .item(pinned.id), in: browser)
        var extras: [BrowserTabHandle] = []
        for i in 0..<6 {
            extras.append(browser.openTab(url: fixtureURL("/page-a?title=Overload%20\(i)"), inBackground: true))
        }
        let current = try await openTabAndWait(fixtureURL("/page-c"))
        let allLoaded = await waitUntil(timeout: 10) { extras.allSatisfy { !$0.state.isLoading && $0.state.title.hasPrefix("Overload") } }
        XCTAssertTrue(allLoaded)

        workspace.hibernationSweep(now: Date().addingTimeInterval(2 * workspace.hibernationThreshold))
        let slept = await waitUntil { !reading.isLoaded && extras.allSatisfy { !$0.isLoaded } }
        XCTAssertTrue(slept, "Idle tabs hibernate")
        XCTAssertTrue(current.isLoaded)

        browser.selectTab(id: reading.id)
        let woke = await waitForLoad(of: reading, title: "Long Scroll")
        XCTAssertTrue(woke)
        let restoredScroll = await waitUntilAsync(timeout: 5) {
            (((try? await self.js("Math.round(window.scrollY)", in: reading)) as? Int) ?? 0) >= 1700
        }
        XCTAssertTrue(restoredScroll, "The page comes back where it was scrolled to")
        XCTAssertTrue(reading.state.canGoBack, "…with its history")
        reading.goBack()
        let wentBack = await waitForLoad(of: reading, title: "Overload Start")
        XCTAssertTrue(wentBack)

        // Archive: stale Today tabs go, the pinned one stays.
        browser.selectTab(id: current.id)
        workspace.archiveSweep(now: Date().addingTimeInterval(10))
        let archived = await waitUntil { extras.allSatisfy { workspace.items[$0.id] == nil } }
        XCTAssertTrue(archived, "Stale Today tabs are archived")
        XCTAssertNotNil(workspace.items[pinned.id], "Pinned tabs are never archived")
        XCTAssertNotNil(workspace.items[current.id])

        key("t", in: window)
        try await commandBarChoose("overload 3") { $0.kind == .history && $0.title == "Overload 3" }
        let resurrected = try XCTUnwrap(browser.selectedTab)
        let back = await waitForLoad(of: resurrected, title: "Overload 3")
        XCTAssertTrue(back, "⌘T resurrects the archived page")
    }

    /// T4-11 — the design and accessibility pass: logo and chrome present, Space colours on the bezel, dark
    /// mode and Reduce Motion, readable contrast for every text colour, and every visible control in the
    /// window and its main cards has an `aere.*` identifier and a label.
    func scenarioPowerUser_designThemeAndAccessibilityJourney() async throws {
        addTeardownBlock { @MainActor in NSApp.appearance = nil }
        var window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        // (2026-12-13) The sidebar's logo is gone (it did nothing); the start page's mark is the logo now.
        for identifier in ["aere.heroMark", "aere.sidebar", "aere.spaceBezel", "aere.addressDisplay"] {
            XCTAssertNotNil(driver.findView(identifier: identifier, in: window), identifier)
        }
        let workspace = try workspace
        let violet = try workspace.createSpace(name: "Palette", theme: .blue)
        browser.switchToSpace(violet.id)
        XCTAssertEqual(driver.findView(identifier: "aere.spaceBezel", in: window)?.accessibilityValue() as? String,
                       SpaceTheme.blue.rawValue)
        _ = try await openTabAndWait(fixtureURL("/form"))
        saveSnapshot(window: window, "m7-theme-light")

        // Contrast (WCAG relative luminance) for every text colour on paper and on cards, both appearances.
        typealias Swatch = AereTheme.Swatch
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ value: UInt32) -> Double {
                let c = Double(value & 0xFF) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
        }
        func contrast(_ a: UInt32, _ b: UInt32) -> Double {
            let (la, lb) = (luminance(a), luminance(b))
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        for dark in [false, true] {
            for background in [Swatch.paper, Swatch.card] {
                for (name, text) in [("ink", Swatch.ink), ("inkSecondary", Swatch.inkSecondary),
                                     ("accent", Swatch.accent), ("warningText", Swatch.warningText)] {
                    let ratio = contrast(text.hex(dark: dark), background.hex(dark: dark))
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) on \(background == Swatch.paper ? "paper" : "card") "
                                                + "(\(dark ? "dark" : "light")): \(String(format: "%.2f", ratio))")
                }
            }
            XCTAssertGreaterThanOrEqual(contrast(Swatch.onInk.hex(dark: dark), Swatch.ink.hex(dark: dark)), 4.5)
        }

        // Accessibility audit of the window and the cards people open most.
        var problems: [String] = auditControls(in: try XCTUnwrap(window.contentView))
        let cards: [(String, () -> Void)] = [
            ("aere.libraryCard", { browser.showDownloads() }),
            ("aere.sitePermissionsCard", { browser.showSiteSettings() }),
            ("aere.boostsEditor", { browser.showBoosts() }),
            ("aere.atcRulesCard", { browser.showAirTrafficControl() }),
            ("aere.contentBlockingCard", { browser.showContentBlocking() }),
            ("aere.extensionsManager", { browser.showExtensions() }),
            ("aere.spaceEditorPopover", { browser.showSpaceEditor(editing: nil) }),
        ]
        for (identifier, open) in cards {
            open()
            let card = driver.findView(identifier: identifier, in: window)
            XCTAssertNotNil(card, "\(identifier) opens")
            if let card { problems += auditControls(in: card).map { "\(identifier): \($0)" } }
            browser.dismissOverlay()
        }
        browser.showFind()
        problems += auditControls(in: try XCTUnwrap(driver.findView(identifier: "aere.findBar", in: window)))
        browser.closeFind()
        XCTAssertEqual(problems, [], "Every visible control has an aere.* identifier and a label")
        XCTAssertGreaterThan(auditedControls, 40, "The audit looked at the window's and the cards' controls")
        print("M7-METRIC accessibility audit: \(auditedControls) controls checked, \(problems.count) problems")

        // Dark mode + Reduce Motion: dark paper, a still loading mark.
        window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark", "--reduce-motion"])
        browser = try self.browser
        browser.openTab(url: fixtureURL("/hang"))
        let requested = await fixtureServer.waitForRequest(matchingPath: "/hang")
        XCTAssertTrue(requested)
        let mark = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window) as? AddressPillView).indicator
        let loading = await waitUntil { (mark.accessibilityValue() as? String) == "loading" }
        XCTAssertTrue(loading)
        XCTAssertFalse(mark.hasDisplayLink, "Reduce Motion: nothing animates")
        let sidebar = try XCTUnwrap(driver.captureBitmap(for: browser.rootView.sidebar))
        XCTAssertLessThan(driver.averageRelativeLuminance(of: sidebar), 0.25, "Dark paper")
        saveSnapshot(window: window, "m7-theme-dark")
        browser.selectedTab?.stopLoading()
    }

    /// T4-12 — several "days": Spaces, a pinned folder, a Boost, an ATC rule and an Easel built up across
    /// relaunches, with a crashed page recovered in between.
    func scenarioPowerUser_multiDayPersistenceAndCrashRecovery() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID)
        var browser = try browser
        var workspace = try workspace
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))

        // Day 1: a Work Space with a pinned folder, a Boost and an ATC rule.
        let work = try workspace.createSpace(name: "Projects", theme: .blue)
        browser.switchToSpace(work.id)
        let spec = try await openTabAndWait(fixtureURL("/page-a?title=Project%20Spec"))
        try chooseMenuItem("aere.menu.pin", for: .item(spec.id), in: browser)
        let folder = browser.newFolder(containing: spec.id)
        workspace.boosts.save(origin: origin, profileID: work.profileID, css: "",
                              js: "document.getElementById('boost-marker').textContent = 'Day Two Touch-up';")
        _ = try workspace.airTraffic.addRule(kind: .host, pattern: "localhost", targetSpaceID: work.id)

        window = relaunchSession(storageID: storageID)
        browser = try self.browser
        workspace = try self.workspace

        // Day 2: everything is there; an Easel is added; a page crashes and is recovered from its banner.
        let projects = try XCTUnwrap(workspace.space(named: "Projects"))
        XCTAssertEqual(workspace.items[folder.id]?.kind, .folder)
        XCTAssertEqual(workspace.items[spec.id]?.parentID, folder.id, "The pinned tab is still in its folder")
        XCTAssertEqual(workspace.airTraffic.rules.count, 1)
        browser.switchToSpace(projects.id)
        let easelID = try XCTUnwrap(browser.newEasel())
        browser.easelCanvas(for: easelID).addText("Day two plan")
        let crashing = try await openTabAndWait(fixtureURL("/crash-oom"))
        let pid = try XCTUnwrap(try webView(of: crashing).value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        let banner = await waitUntil(timeout: 10) { self.driver.findView(identifier: "aere.crashBanner", in: window) != nil }
        XCTAssertTrue(banner)
        XCTAssertTrue(driver.pressElement(identifier: "aere.crashReloadButton", in: window))
        let recovered = await waitUntil(timeout: 10) { !crashing.state.isCrashed && !crashing.state.isLoading }
        XCTAssertTrue(recovered)
        let heading = try await text("h1", in: crashing)
        XCTAssertEqual(heading, "CRASH-TARGET")
        let easelSaved = await waitUntilAsync {
            await workspace.store?.storedEasels().first { $0.id == easelID }?.document.texts.first?.text == "Day two plan"
        }
        XCTAssertTrue(easelSaved)

        window = relaunchSession(storageID: storageID)
        browser = try self.browser
        workspace = try self.workspace

        // Day 3: all of it survived, and it still works.
        XCTAssertNotNil(workspace.space(named: "Projects"))
        XCTAssertEqual(workspace.items[spec.id]?.parentID, folder.id)
        XCTAssertEqual(workspace.easelDocument(easelID).texts.map(\.text), ["Day two plan"])
        driver.openExternalURL(fixtureURL("/boost-target", secondary: true))
        XCTAssertEqual(browser.currentSpaceID, projects.id, "The ATC rule still routes")
        let routed = try XCTUnwrap(browser.selectedTab)
        let routedLoaded = await waitForLoad(of: routed, title: "Touch-up Target")
        XCTAssertTrue(routedLoaded)
        let boosted = browser.openTab(url: fixtureURL("/boost-target"))
        let marker = await waitUntilAsync { ((try? await self.text("#boost-marker", in: boosted)) ?? nil) == "Day Two Touch-up" }
        XCTAssertTrue(marker, "The Touch-up still applies")
        let crashItem = workspace.items[crashing.id]
        XCTAssertNotNil(crashItem, "The recovered tab was kept")
    }
}
