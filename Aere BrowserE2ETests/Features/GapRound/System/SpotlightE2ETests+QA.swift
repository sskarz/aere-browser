//
//  SpotlightE2ETests+QA.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10, QA) The index while the user keeps working: a page's own title arriving late, items moving
//  between Spaces and profiles, Spaces deleted, notes archived, the switch flipped quickly (#1210, #1211).
//

@testable import Aere_Browser
import AppKit
import CoreSpotlight
import Foundation
import XCTest

@MainActor
extension SpotlightE2ETests {
    func testIndexKeepsUpWithTitlesMovesDeletesAndQuickToggles() async throws {
        let browser = try browser
        let workspace = browser.workspace
        let home = browser.currentSpace
        let work = try addSpace("Work", in: browser)
        let sink = try XCTUnwrap(spotlightSink)
        AereSettings.shared.setSpotlightEnabled(true)

        let titled = URL(string: fixtureURL("/page-a").absoluteString + "?title=Late%20Title")!
        let pinned = workspace.openTab(url: fixtureURL("/page-a"), in: home)
        workspace.pin(pinned.id)
        let tab = try XCTUnwrap(workspace.tab(for: pinned))
        tab.load(titled)
        let pinnedID = SpotlightItem.identifier(profile: pinned.profileID, kind: .pinned, item: pinned.id)

        try await scenario("(#1210) A pinned tab's page title arriving after it was indexed reaches the index") {
            let arrived = await waitUntil(timeout: 8) { sink.items[pinnedID]?.title == "Late Title" }
            XCTAssertTrue(arrived, "Index title: \(sink.items[pinnedID]?.title ?? "none")")
            XCTAssertEqual(sink.items.values.filter { $0.kind == .pinned }.count, 1, "Updated in place, never duplicated")
        }

        try await scenario("An item moved to another Space keeps its identifier and its detail follows") {
            XCTAssertTrue(sink.items[pinnedID]?.detail.hasSuffix(home.name) == true)
            workspace.unpin(pinned.id, to: home)
            workspace.move(pinned.id, to: .pinned, parentID: nil, index: nil, in: work)
            let moved = await waitUntil(timeout: 3) { sink.items[pinnedID]?.detail.hasSuffix("Work") == true }
            XCTAssertTrue(moved, "Detail: \(sink.items[pinnedID]?.detail ?? "gone")")
        }

        try await scenario("A Space moved to another profile: identifiers and domain follow, nothing is left behind") {
            let (profile, _) = try makeWorkSpace(in: browser, profileName: "Elsewhere", spaceName: "Elsewhere")
            try workspace.updateSpace(work.id, name: work.name, theme: work.theme, profileID: profile.id)
            let newID = SpotlightItem.identifier(profile: profile.id, kind: .pinned, item: pinned.id)
            let followed = await waitUntil(timeout: 3) { sink.items[newID] != nil && sink.items[pinnedID] == nil }
            XCTAssertTrue(followed, "Items: \(sink.items.keys)")
            XCTAssertEqual(sink.items[newID]?.domain, SpotlightItem.domain(profile: profile.id))
            XCTAssertEqual(sink.items.values.filter { $0.kind == .pinned }.count, 1)
        }

        try await scenario("A Space deleted with pinned tabs and a note in it removes them; a result for one only brings Aere forward") {
            let doomed = try addSpace("Doomed", in: browser)
            let doomedPin = workspace.openTab(url: fixtureURL("/doomed-pin"), in: doomed)
            workspace.pin(doomedPin.id)
            let doomedID = SpotlightItem.identifier(profile: doomed.profileID, kind: .pinned, item: doomedPin.id)
            XCTAssertNotNil(sink.items[doomedID])
            try workspace.deleteSpace(doomed.id)
            XCTAssertNil(sink.items[doomedID])
            let count = workspace.items.count
            let activity = NSUserActivity(activityType: CSSearchableItemActionType)
            activity.userInfo = [CSSearchableItemActivityIdentifier: doomedID]
            XCTAssertTrue(SystemServices.continueUserActivity(activity))
            XCTAssertGreaterThanOrEqual(workspace.items.count, count, "Nothing crashed or closed")
            XCTAssertTrue(workspace.space(browser.currentSpaceID) != nil)
        }

        try await scenario("Switching it on and off five times quickly ends in the state of the last switch, with no stale items") {
            let indexer = try XCTUnwrap(systemHub.spotlight)
            indexer.debounce = 0.2
            for round in 0..<5 {
                AereSettings.shared.setSpotlightEnabled(round % 2 == 1)
            }
            // Last call: round 4 → false.
            let off = await waitUntil(timeout: 3) { sink.items.isEmpty }
            XCTAssertTrue(off, "Left: \(sink.items.keys)")
            AereSettings.shared.setSpotlightEnabled(true)
            AereSettings.shared.setSpotlightEnabled(false)
            AereSettings.shared.setSpotlightEnabled(true)
            let on = await waitUntil(timeout: 3) { sink.items[SpotlightItem.identifier(profile: home.profileID, kind: .pinned, item: pinned.id)] != nil
                || sink.items.values.contains { $0.kind == .pinned } }
            XCTAssertTrue(on)
            indexer.debounce = 0
        }

        try await scenario("A note: archived / closed leaves the index, restored comes back, rename churn leaves one item") {
            let note = try XCTUnwrap(browser.newNote())
            for title in ["One", "Two", "Three"] {
                workspace.updateNote(note, document: NoteDocument.fromPlainText(title))
            }
            let named = await waitUntil(timeout: 3) { sink.titles(of: .note) == ["Three"] }
            XCTAssertTrue(named, "Notes: \(sink.titles(of: .note))")
            workspace.closeItem(note)   // a Today note archives
            let gone = await waitUntil(timeout: 3) { sink.titles(of: .note).isEmpty }
            XCTAssertTrue(gone)
            let restored = await workspace.restoreArchivedNote(note, into: browser.currentSpace)
            XCTAssertNotNil(restored)
            let back = await waitUntil(timeout: 3) { sink.titles(of: .note) == ["Three"] }
            XCTAssertTrue(back, "Notes: \(sink.titles(of: .note))")
        }
    }
}
