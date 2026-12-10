//
//  SpotlightE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10) Spotlight indexing through a recording sink (nothing reaches the system index): what is
//  indexed, the switches, debouncing, deletions, private windows, and continuing from a result
//  (docs/features/system-2026-12-10.md, section 1).
//

@testable import Aere_Browser
import AppKit
import CoreSpotlight
import Foundation
import XCTest

@MainActor
final class SpotlightE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        // Inline index work (no timer) unless a test asks for a debounce.
        SpotlightIndexer.defaultDebounce = 0
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        SpotlightIndexer.defaultDebounce = 0.6
        try super.tearDownWithError()
    }

    private func recordingSink() throws -> RecordingSpotlightSink { try XCTUnwrap(spotlightSink, "A recording sink under tests") }

    /// Settings notifications arrive on the main queue; let them run.
    private func settle(_ condition: @escaping () -> Bool) async -> Bool { await waitUntil(timeout: 3, condition: condition) }

    private func activity(for identifier: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: identifier]
        return activity
    }

    @discardableResult
    private func pinnedTab(_ path: String, in space: Space, _ workspace: Workspace) -> SidebarItem {
        let item = workspace.openTab(url: fixtureURL(path), in: space)
        workspace.pin(item.id)
        return item
    }

    func testIndexingFollowsTheSwitchesAndTheSidebar() async throws {
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let sink = try recordingSink()
        let pinned = pinnedTab("/pinned-doc", in: space, workspace)
        let favorite = workspace.openTab(url: fixtureURL("/favorite-doc"), in: space)
        workspace.addToFavorites(favorite.id)
        let today = workspace.openTab(url: fixtureURL("/today-doc"), in: space)
        let noteID = try XCTUnwrap(browser.newNote())
        workspace.updateNote(noteID, document: NoteDocument.fromPlainText("Secret recipe\nthe body must never be indexed"))

        try await scenario("Off by default: nothing is indexed, nothing sent") {
            XCTAssertFalse(AereSettings.shared.spotlightEnabled)
            XCTAssertFalse(AereSettings.shared.spotlightIncludesOpenTabs)
            XCTAssertTrue(sink.items.isEmpty)
            XCTAssertEqual(sink.indexCalls, 0)
        }

        try await scenario("On: pinned tab, Favorite and Note title are indexed; open tabs and note text are not") {
            AereSettings.shared.setSpotlightEnabled(true)
            let on = await settle { sink.items.count == 3 }
            XCTAssertTrue(on, "Indexed: \(sink.items.values.map(\.title))")
            let pinnedID = SpotlightItem.identifier(profile: pinned.profileID, kind: .pinned, item: pinned.id)
            XCTAssertEqual(sink.items[pinnedID]?.url, fixtureURL("/pinned-doc"))
            XCTAssertEqual(sink.items.values.filter { $0.kind == .favorite }.count, 1)
            XCTAssertEqual(sink.titles(of: .note), ["Secret recipe"])
            XCTAssertFalse(sink.items.values.contains { $0.detail.contains("body must") || $0.title.contains("body must") })
            XCTAssertNil(sink.items[SpotlightItem.identifier(profile: today.profileID, kind: .tab, item: today.id)])
            XCTAssertTrue(sink.items.values.allSatisfy { $0.domain == SpotlightItem.domain(profile: pinned.profileID) })
        }

        try await scenario("Include open tabs adds Today tabs; unchecking removes only them") {
            AereSettings.shared.setSpotlightIncludesOpenTabs(true)
            let todayID = SpotlightItem.identifier(profile: today.profileID, kind: .tab, item: today.id)
            let added = await settle { sink.items[todayID] != nil }
            XCTAssertTrue(added)
            AereSettings.shared.setSpotlightIncludesOpenTabs(false)
            let removed = await settle { sink.items[todayID] == nil }
            XCTAssertTrue(removed)
            XCTAssertEqual(sink.items.count, 3)
        }

        try await scenario("Unpinning, un-favoriting and deleting a note remove their items") {
            let id = SpotlightItem.identifier(profile: pinned.profileID, kind: .pinned, item: pinned.id)
            workspace.unpin(pinned.id, to: space)
            XCTAssertNil(sink.items[id])
            XCTAssertTrue(sink.deletedIdentifiers.contains(id))
            workspace.removeFromFavorites(favorite.id, to: space)
            XCTAssertEqual(sink.items.values.filter { $0.kind == .favorite }.count, 0)
            workspace.deleteNote(noteID)
            XCTAssertTrue(sink.titles(of: .note).isEmpty)
        }

        try await scenario("Switching it off deletes everything; back on re-indexes") {
            workspace.pin(pinned.id)
            XCTAssertEqual(sink.items.count, 1)
            AereSettings.shared.setSpotlightEnabled(false)
            let gone = await settle { sink.items.isEmpty && sink.deleteAllCount >= 1 }
            XCTAssertTrue(gone)
            AereSettings.shared.setSpotlightEnabled(true)
            let back = await settle { sink.items.count == 1 }
            XCTAssertTrue(back)
        }
    }

    func testTypingInANoteIsDebouncedAndUpdatesTheTitle() async throws {
        let browser = try browser
        let sink = try recordingSink()
        let indexer = try XCTUnwrap(systemHub.spotlight)
        indexer.debounce = 0.3
        AereSettings.shared.setSpotlightEnabled(true)
        indexer.flush()
        let id = try XCTUnwrap(browser.newNote())
        indexer.flush()
        let editor = browser.noteEditor(for: id)
        XCTAssertNotNil(editor)
        let flushesBefore = indexer.flushCount
        let callsBefore = sink.indexCalls
        let window = try mainWindow(of: browser)
        driver.typeKeys("Meeting notes for Monday", in: window)
        XCTAssertEqual(indexer.flushCount, flushesBefore, "No index work while typing")
        let titled = await waitUntil(timeout: 4) { sink.titles(of: .note) == ["Meeting notes for Monday"] }
        XCTAssertTrue(titled, "Indexed titles: \(sink.titles(of: .note))")
        XCTAssertLessThanOrEqual(indexer.flushCount - flushesBefore, 2, "24 key presses cost at most two index passes")
        XCTAssertLessThanOrEqual(sink.indexCalls - callsBefore, 2)
    }

    func testDeletedProfilesPrivateWindowsAndRelaunch() async throws {
        let initial = try browser
        let workspace = initial.workspace
        let sink = try recordingSink()
        AereSettings.shared.setSpotlightEnabled(true)
        AereSettings.shared.setSpotlightIncludesOpenTabs(true)

        try await scenario("Each profile has its own domain; deleting a profile deletes the domain and its items") {
            let (profile, space) = try makeWorkSpace(in: initial, profileName: "Client", spaceName: "Client")
            let mine = pinnedTab("/work-pin", in: space, workspace)
            let work = SpotlightItem.identifier(profile: profile.id, kind: .pinned, item: mine.id)
            let appeared = await settle { sink.items[work] != nil }
            XCTAssertTrue(appeared)
            XCTAssertEqual(sink.items[work]?.domain, SpotlightItem.domain(profile: profile.id))
            let others = sink.items.values.filter { $0.domain != SpotlightItem.domain(profile: profile.id) }.count
            try workspace.deleteProfile(profile.id)
            XCTAssertNil(sink.items[work])
            XCTAssertTrue(sink.deletedDomains.contains(SpotlightItem.domain(profile: profile.id)))
            XCTAssertEqual(sink.items.values.filter { $0.domain != SpotlightItem.domain(profile: profile.id) }.count, others,
                           "Other profiles' items stay")
        }

        try await scenario("A private window's tabs are never indexed") {
            let incognito = AereAppController.shared.openIncognitoWindow()
            let secret = incognito.openTab(url: fixtureURL("/incognito-only"))
            incognito.workspace.pin(secret.id)
            try await Task.sleep(for: .milliseconds(300))  // time for any wrongly wired observer to react
            XCTAssertFalse(sink.items.values.contains { $0.url == fixtureURL("/incognito-only") })
            XCTAssertFalse(sink.indexedItemCount > 0 && sink.items.values.contains { $0.title.contains("incognito") })
        }

        try await scenario("A relaunch re-indexes from the saved sidebar without toggling anything (new session, new sink)") {
            let storage = UUID()
            _ = relaunchSession(storageID: storage)
            let fresh = try browser
            let item = pinnedTab("/survives", in: fresh.currentSpace, fresh.workspace)
            AereSettings.shared.setSpotlightEnabled(true)
            _ = relaunchSession(storageID: storage)
            let reopened = try browser
            XCTAssertNotNil(reopened.workspace.items[item.id], "Pinned tab restored from the store")
            XCTAssertTrue(AereSettings.shared.spotlightEnabled, "The switch stuck")
            let newSink = try recordingSink()
            let id = SpotlightItem.identifier(profile: item.profileID, kind: .pinned, item: item.id)
            let back = await settle { newSink.items[id] != nil }
            XCTAssertTrue(back, "Indexed at launch: \(newSink.items.keys)")
        }
    }

    /// (#1211) Aere launched by a click on a Spotlight result: the activity arrives before the workspace exists; it waits
    /// and opens once the app's own `workspaceDidOpen` ran and the first window is there.
    func testAResultArrivingBeforeTheWorkspaceOpensWaitsForIt() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        let first = try browser
        let work = try addSpace("Work", in: first)
        let hidden = pinnedTab("/launch-target", in: work, first.workspace)
        let id = SpotlightItem.identifier(profile: hidden.profileID, kind: .pinned, item: hidden.id)
        teardownSession(removeStorage: false)
        XCTAssertFalse(SystemServices.continueUserActivity(activity(for: "aere/x/y/z")), "Junk is refused even now")
        XCTAssertTrue(SystemServices.continueUserActivity(activity(for: id)), "Kept until the workspace opens")
        _ = relaunchSession(storageID: storage)
        let reopened = try browser
        let opened = await settle { reopened.selectedItemID == hidden.id }
        XCTAssertTrue(opened, "The result opens in the launch's first window")
        XCTAssertEqual(reopened.currentSpaceID, work.id)
        XCTAssertNil(systemHub.pendingSpotlightIdentifier)
    }

    func testContinuingFromASpotlightResult() async throws {
        let browser = try browser
        let workspace = browser.workspace
        let home = browser.currentSpace
        let work = try addSpace("Work", in: browser)
        let hidden = pinnedTab("/in-work", in: work, workspace)
        let favorite = workspace.openTab(url: fixtureURL("/fav"), in: home)
        workspace.addToFavorites(favorite.id)
        AereSettings.shared.setSpotlightEnabled(true)
        let sink = try recordingSink()
        _ = await settle { sink.items.count == 2 }
        let favoriteID = try XCTUnwrap(sink.items.keys.first { $0.contains("/favorite/") })
        let pinnedID = SpotlightItem.identifier(profile: hidden.profileID, kind: .pinned, item: hidden.id)

        try await scenario("A pinned tab's result opens its Space and selects the tab") {
            XCTAssertEqual(browser.currentSpaceID, home.id)
            XCTAssertTrue(SystemServices.continueUserActivity(activity(for: pinnedID)))
            XCTAssertEqual(browser.currentSpaceID, work.id)
            XCTAssertEqual(browser.selectedItemID, hidden.id)
        }

        try await scenario("A Favorite's result selects it in the window's own Space") {
            XCTAssertTrue(SystemServices.continueUserActivity(activity(for: favoriteID)))
            XCTAssertEqual(browser.currentSpaceID, work.id, "Favorites are profile-wide: no switch needed")
            XCTAssertEqual(browser.selectedItemID, favorite.id)
        }

        try await scenario("A note's result opens the note in its Space") {
            browser.switchToSpace(home.id)
            let note = try XCTUnwrap(browser.newNote())
            workspace.updateNote(note, document: NoteDocument.fromPlainText("Find me"))
            browser.switchToSpace(work.id)
            let id = SpotlightItem.identifier(profile: home.profileID, kind: .note, item: note)
            _ = await settle { sink.items[id] != nil }
            XCTAssertTrue(SystemServices.continueUserActivity(activity(for: id)))
            XCTAssertEqual(browser.currentSpaceID, home.id)
            XCTAssertEqual(browser.selectedNoteID, note)
        }

        try await scenario("A tab closed a moment ago still opens its address; garbage and foreign activities do nothing") {
            workspace.unpin(hidden.id, to: work)
            workspace.closeItem(hidden.id)
            let gone = await settle { sink.items[pinnedID] == nil }
            XCTAssertTrue(gone)
            let tabsBefore = workspace.items.count
            XCTAssertTrue(SystemServices.continueUserActivity(activity(for: pinnedID)))
            XCTAssertEqual(workspace.items.count, tabsBefore + 1, "The address opened in a new tab")
            for junk in ["", "not-an-id", "aere/x/y/z", "aere/\(UUID())/pinned/\(UUID())/extra", "../../etc/passwd"] {
                let before = workspace.items.count
                XCTAssertFalse(SystemServices.continueUserActivity(activity(for: junk)), "'\(junk)' is not ours")
                XCTAssertEqual(workspace.items.count, before)
            }
            let stranger = NSUserActivity(activityType: "com.example.other")
            stranger.userInfo = [CSSearchableItemActivityIdentifier: pinnedID]
            XCTAssertFalse(SystemServices.continueUserActivity(stranger))
            // Well-formed but unknown (never indexed): brings Aere forward, opens nothing.
            let unknown = SpotlightItem.identifier(profile: home.profileID, kind: .pinned, item: UUID())
            let count = workspace.items.count
            XCTAssertTrue(SystemServices.continueUserActivity(activity(for: unknown)))
            XCTAssertEqual(workspace.items.count, count)
        }

        try await scenario("Another profile's result switches the window to that profile's Space") {
            let (profile, other) = try makeWorkSpace(in: browser, profileName: "Other", spaceName: "Other")
            let theirs = pinnedTab("/theirs", in: other, workspace)
            let id = SpotlightItem.identifier(profile: profile.id, kind: .pinned, item: theirs.id)
            _ = await settle { sink.items[id] != nil }
            XCTAssertTrue(SystemServices.continueUserActivity(activity(for: id)))
            XCTAssertEqual(browser.currentSpaceID, other.id)
            XCTAssertEqual(browser.selectedItemID, theirs.id)
        }
    }
}
