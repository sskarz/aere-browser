//
//  AppIntentsE2ETests+QA.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10, QA) Intents run in the awkward states a real Shortcut meets: another profile, an Easel or a
//  Note selected, a huge text, 500 tabs with hostile titles, no window at all (#1209).
//

@testable import Aere_Browser
import AppIntents
import AppKit
import Foundation
import XCTest

@MainActor
extension AppIntentsE2ETests {
    func testIntentsInAwkwardStates() async throws {
        let browser = try browser
        let workspace = browser.workspace
        let home = browser.currentSpace
        let (profile, other) = try makeWorkSpace(in: browser, profileName: "Client", spaceName: "Client")

        try await scenario("Open Space / Open URL into another profile's Space moves the window there; suggestions follow the window") {
            let entity = EntityLookup.entity(for: other, in: workspace)
            _ = try await OpenURLInSpaceIntent(url: fixtureURL("/client-doc"), space: entity).perform()
            XCTAssertEqual(browser.currentSpaceID, other.id)
            XCTAssertEqual(todayURLs(in: other, workspace: workspace), [fixtureURL("/client-doc")])
            let names = try await SpaceEntityQuery().suggestedEntities().map(\.name)
            XCTAssertEqual(Set(names), ["Client"], "The window is in the Client profile now")
            let resolved = try await SpaceEntityQuery().entities(for: [home.id])
            XCTAssertEqual(resolved.map(\.name), [home.name], "A stored id still resolves in any profile")
            _ = try await OpenSpaceIntent(space: EntityLookup.entity(for: home, in: workspace)).perform()
            XCTAssertEqual(browser.currentSpace.profileID, home.profileID)
            XCTAssertNotEqual(profile.id, home.profileID)
        }

        try await scenario("Create Note with a Sketchbook selected, then with a Note selected: always a new note, selected") {
            let easel = try XCTUnwrap(browser.newEasel())
            XCTAssertEqual(browser.selectedEaselID, easel)
            _ = try await CreateNoteIntent(text: "from an easel").perform()
            let first = try XCTUnwrap(browser.selectedNoteID)
            XCTAssertNil(browser.selectedEaselID)
            XCTAssertEqual(workspace.items[first]?.title, "from an easel")
            _ = try await CreateNoteIntent(text: "second").perform()
            let second = try XCTUnwrap(browser.selectedNoteID)
            XCTAssertNotEqual(first, second)
            XCTAssertEqual(workspace.items[first]?.title, "from an easel", "The note on screen was not overwritten")
            _ = try await CreateNoteIntent(text: nil).perform()
            XCTAssertNotEqual(browser.selectedNoteID, second)
        }

        try await scenario("A huge text is cut at the limit and control characters are dropped") {
            let line = String(repeating: "x", count: 99)
            let huge = (0..<10_000).map { _ in line }.joined(separator: "\n") + "\u{07}\u{1B}[31m"
            let started = Date()
            _ = try await CreateNoteIntent(text: huge).perform()
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, "Not a stall")
            let id = try XCTUnwrap(browser.selectedNoteID)
            let text = browser.noteEditor(for: id).textView.string
            XCTAssertLessThanOrEqual(text.count, IntentActions.noteTextLimit)
            XCTAssertFalse(text.contains("\u{07}") || text.contains("\u{1B}"))
        }

        try await scenario("500 tabs with hostile titles: Search Tabs answers at most 50, in order, and never crashes") {
            let nasty = ["\u{202E}evil", "a\nb", "<script>alert(1)</script>", String(repeating: "é", count: 5_000), "%s%@%d", ""]
            for index in 0..<500 {
                let item = workspace.openTab(url: fixtureURL("/bulk/\(index)"), in: home)
                item.title = "\(nasty[index % nasty.count]) bulk \(index)"
            }
            let all = try await SearchTabsIntent(query: "bulk").perform().value ?? []
            XCTAssertEqual(all.count, EntityLookup.tabLimit)
            let hostile = try await SearchTabsIntent(query: "<script>").perform().value ?? []
            XCTAssertLessThanOrEqual(hostile.count, EntityLookup.tabLimit)
            let weird = try await TabEntityQuery().entities(matching: "%s%@%d")
            XCTAssertLessThanOrEqual(weird.count, EntityLookup.tabLimit)
            let blank = try await TabEntityQuery().entities(matching: "")
            XCTAssertLessThanOrEqual(blank.count, EntityLookup.tabLimit)
        }
    }

    func testIntentsWithNoWindowOpenAWindow() async throws {
        let first = try browser
        let work = try addSpace("Work", in: first)
        let entity = EntityLookup.entity(for: work, in: first.workspace)
        for controller in AereAppController.shared.browserControllers { controller.window?.close() }
        try await scenario("A Shortcut run while Aere has no window opens one and acts in it") {
            XCTAssertTrue(AereAppController.shared.browserControllers.filter { !$0.isIncognito }.isEmpty)
            _ = try await OpenURLInSpaceIntent(url: fixtureURL("/no-window"), space: entity).perform()
            let window = try XCTUnwrap(AereAppController.shared.browserControllers.last { !$0.isIncognito })
            XCTAssertEqual(window.currentSpaceID, work.id)
            XCTAssertEqual(todayURLs(in: work, workspace: window.workspace), [fixtureURL("/no-window")])
        }
    }
}
