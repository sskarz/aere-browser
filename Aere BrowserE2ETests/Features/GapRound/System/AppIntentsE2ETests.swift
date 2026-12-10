//
//  AppIntentsE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10) App Intents / Shortcuts: each intent's real `perform()` against the live window, the
//  entities' queries, private windows, hostile and stale input (docs/features/system-2026-12-10.md, section 1).
//

@testable import Aere_Browser
import AppIntents
import AppKit
import Foundation
import XCTest

@MainActor
final class AppIntentsE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        AereSettings.shared.setAIEnabled(false)
        try super.tearDownWithError()
    }

    private func spaceEntity(_ space: Space) async throws -> SpaceEntity {
        let found = try await SpaceEntityQuery().entities(for: [space.id])
        return try XCTUnwrap(found.first, "The query resolves \(space.name)")
    }

    // MARK: Shortcuts story

    func testShortcutsDriveTheFrontWindow() async throws {
        let browser = try browser
        let home = browser.currentSpace
        let work = try addSpace("Work", in: browser)

        try await scenario("Open Space switches the front window and lists only this profile's Spaces") {
            let names = try await SpaceEntityQuery().suggestedEntities().map(\.name)
            XCTAssertEqual(Set(names), ["Work", home.name])
            _ = try await OpenSpaceIntent(space: spaceEntity(work)).perform()
            XCTAssertEqual(browser.currentSpaceID, work.id)
            _ = try await OpenSpaceIntent(space: spaceEntity(home)).perform()
            XCTAssertEqual(browser.currentSpaceID, home.id)
        }

        try await scenario("Open URL in Space opens a selected tab in that Space; unsafe addresses are refused") {
            let address = fixtureURL("/shortcut-page")
            _ = try await OpenURLInSpaceIntent(url: address, space: spaceEntity(work)).perform()
            XCTAssertEqual(browser.currentSpaceID, work.id)
            XCTAssertEqual(todayURLs(in: work, workspace: browser.workspace), [address])
            XCTAssertEqual(browser.selectedTab?.state.url ?? address, address)
            let before = browser.workspace.items.count
            for bad in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "about:blank", "aere://x"] {
                do {
                    _ = try await OpenURLInSpaceIntent(url: URL(string: bad)!, space: nil).perform()
                    XCTFail("\(bad) should be refused")
                } catch let error as AereIntentError {
                    XCTAssertEqual(error, .unsupportedURL)
                }
            }
            XCTAssertEqual(browser.workspace.items.count, before, "Refused addresses make no tab")
        }

        try await scenario("Rapid repeats: 25 Open URL runs make 25 tabs and the window stays consistent") {
            let before = browser.workspace.todayItems(in: work).count
            for index in 0..<25 {
                _ = try await OpenURLInSpaceIntent(url: fixtureURL("/rapid/\(index)"), space: spaceEntity(work)).perform()
            }
            XCTAssertEqual(browser.workspace.todayItems(in: work).count, before + 25)
            XCTAssertEqual(browser.currentSpaceID, work.id)
        }

        try await scenario("New Tab shows the new-tab bar") {
            _ = try await NewTabIntent(space: spaceEntity(home)).perform()
            XCTAssertEqual(browser.currentSpaceID, home.id)
            XCTAssertTrue(browser.commandBar.isVisible)
            browser.commandBar.dismiss()
        }

        try await scenario("Create Note with text titles the note by its first line and typing carries on in it") {
            _ = try await CreateNoteIntent(text: "Buy milk\nand eggs").perform()
            let id = try XCTUnwrap(browser.selectedNoteID)
            XCTAssertEqual(browser.workspace.items[id]?.title, "Buy milk")
            let editor = browser.noteEditor(for: id)
            XCTAssertEqual(editor.textView.string, "Buy milk\nand eggs")
            driver.typeKeys("!", in: try mainWindow(of: browser))
            XCTAssertTrue(editor.textView.string.hasSuffix("!"), "The editor has the keyboard")
            _ = try await CreateNoteIntent(text: "   ").perform()
            let empty = try XCTUnwrap(browser.selectedNoteID)
            XCTAssertNotEqual(empty, id)
            XCTAssertEqual(browser.workspace.items[empty]?.title, NoteDocument.untitled)
        }

        try await scenario("Search Tabs returns matching open tabs as entities, newest first, by title or address") {
            let alpha = browser.workspace.openTab(url: fixtureURL("/alpha-docs"), in: home)
            _ = browser.workspace.openTab(url: fixtureURL("/beta-docs"), in: home)
            let found = try await SearchTabsIntent(query: "ALPHA").perform().value ?? []
            XCTAssertEqual(found.map(\.id), [alpha.id])
            XCTAssertEqual(found.first?.address, fixtureURL("/alpha-docs").absoluteString)
            let none = try await SearchTabsIntent(query: "zzz-no-such").perform().value ?? []
            XCTAssertTrue(none.isEmpty)
            let viaQuery = try await TabEntityQuery().entities(for: [alpha.id, UUID()])
            XCTAssertEqual(viaQuery.map(\.id), [alpha.id], "A stale id is dropped, not an error")
            let all = try await TabEntityQuery().suggestedEntities()
            XCTAssertLessThanOrEqual(all.count, EntityLookup.tabLimit)
        }

        try await scenario("Stale Spaces and tabs give readable errors") {
            let doomed = try addSpace("Doomed", in: browser)
            let entity = try await spaceEntity(doomed)
            try browser.workspace.deleteSpace(doomed.id)
            do {
                _ = try await OpenSpaceIntent(space: entity).perform()
                XCTFail("A deleted Space is refused")
            } catch let error as AereIntentError { XCTAssertEqual(error, .spaceNotFound) }
            let resolved = try await SpaceEntityQuery().entities(for: [doomed.id])
            XCTAssertTrue(resolved.isEmpty)
            do {
                _ = try IntentActions.showTab(UUID())
                XCTFail("An unknown tab is refused")
            } catch let error as AereIntentError { XCTAssertEqual(error, .tabNotFound) }
        }
    }

    // MARK: Private windows

    func testPrivateWindowsAreNeverTargetsOrListed() async throws {
        let normal = try browser
        let incognito = AereAppController.shared.openIncognitoWindow()
        let secret = incognito.openTab(url: fixtureURL("/secret-incognito-page"))
        XCTAssertTrue(incognito.isIncognito)

        try await scenario("Create Note and Summarise are refused while a private window is in front") {
            SystemIntegration.frontWindowProvider = { incognito }  // the private window is the one in front
            let notesBefore = normal.workspace.items.values.filter { $0.kind == .note }.count
            do {
                _ = try await CreateNoteIntent(text: "x").perform()
                XCTFail("Notes are refused in private windows")
            } catch let error as AereIntentError { XCTAssertEqual(error, .privateWindow) }
            do {
                _ = try await SummariseCurrentPageIntent().perform()
                XCTFail("Summarise is refused in private windows")
            } catch let error as AereIntentError { XCTAssertEqual(error, .privateWindow) }
            XCTAssertEqual(normal.workspace.items.values.filter { $0.kind == .note }.count, notesBefore)
        }

        try await scenario("Open URL goes to the normal window, never the private one") {
            let before = incognito.workspace.items.count
            _ = try await OpenURLInSpaceIntent(url: fixtureURL("/for-normal"), space: nil).perform()
            XCTAssertEqual(incognito.workspace.items.count, before)
            XCTAssertTrue(todayURLs(in: normal.currentSpace, workspace: normal.workspace).contains(fixtureURL("/for-normal")))
        }

        try await scenario("The private window's tabs and Space are not in any entity query") {
            let found = try await SearchTabsIntent(query: "secret").perform().value ?? []
            XCTAssertTrue(found.isEmpty)
            let all = try await TabEntityQuery().suggestedEntities()
            XCTAssertFalse(all.contains { $0.id == secret.id })
            let spaces = try await SpaceEntityQuery().allEntities()
            XCTAssertFalse(spaces.contains { $0.id == incognito.currentSpaceID })
            let direct = try await TabEntityQuery().entities(for: [secret.id])
            XCTAssertTrue(direct.isEmpty)
        }
    }

    // MARK: Summarise

    func testSummariseNeedsAIAndAPage() async throws {
        try await scenario("AI off: a readable error, no run") {
            do {
                _ = try await SummariseCurrentPageIntent().perform()
                XCTFail("Needs AI")
            } catch let error as AereIntentError { XCTAssertEqual(error, .aiOff) }
        }
        let window = startPageAI()
        let controller = try XCTUnwrap(AereAppController.shared.browserControllers.first)
        try await scenario("AI on but no page in front: refused") {
            do {
                _ = try await SummariseCurrentPageIntent().perform()
                XCTFail("Needs a page")
            } catch let error as AereIntentError { XCTAssertEqual(error, .noPage) }
        }
        try await scenario("AI on with a page: the summary card runs on the fake model") {
            _ = try await openAIPage("/ai/article", in: controller)
            _ = try await SummariseCurrentPageIntent().perform()
            XCTAssertEqual(controller.pageAI.summaryRuns, 1)
            XCTAssertNotNil(summaryCard(in: window))
        }
        try await scenario("The Summarise switch alone turns the intent off") {
            AereSettings.shared.setAIFeature(.summarise, false)
            do {
                _ = try await SummariseCurrentPageIntent().perform()
                XCTFail("Summarise is off")
            } catch let error as AereIntentError { XCTAssertEqual(error, .aiOff) }
        }
    }
}
