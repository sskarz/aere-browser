//
//  FocusFilterE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10) The Focus filter, driven through the intent's real `perform()` (no real Focus): every normal
//  window of the profile shows the chosen Space while the Focus is on and goes back when it ends
//  (docs/features/system-2026-12-10.md, section 1).
//

@testable import Aere_Browser
import AppIntents
import AppKit
import Foundation
import XCTest

@MainActor
final class FocusFilterE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
    }

    override func tearDownWithError() throws {
        try super.tearDownWithError()
    }

    private func entity(_ space: Space, in workspace: Workspace) -> SpaceEntity {
        EntityLookup.entity(for: space, in: workspace)
    }

    private func turnOn(_ space: Space, mute: Bool = false, in workspace: Workspace) async throws {
        _ = try await AereFocusFilter(space: entity(space, in: workspace), muteOtherSpaces: mute).perform()
    }

    private func turnOff() async throws { _ = try await AereFocusFilter(space: nil).perform() }

    func testFocusSwitchesEveryWindowAndRestoresThem() async throws {
        let first = try browser
        let workspace = first.workspace
        let home = first.currentSpace
        let work = try addSpace("Work", in: first)
        let play = try addSpace("Play", in: first)
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        second.switchToSpace(play.id)
        let incognito = AereAppController.shared.openIncognitoWindow()
        let incognitoSpace = incognito.currentSpaceID
        let other = try makeWorkSpace(in: first, profileName: "Other", spaceName: "Elsewhere")
        let third = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        third.switchToSpace(other.1.id)

        try await scenario("Turning the Focus on shows the Space in every normal window of that profile only") {
            try await turnOn(work, in: workspace)
            XCTAssertEqual(first.currentSpaceID, work.id)
            XCTAssertEqual(second.currentSpaceID, work.id)
            XCTAssertEqual(third.currentSpaceID, other.1.id, "Another profile's window stays")
            XCTAssertEqual(incognito.currentSpaceID, incognitoSpace, "A private window is never switched")
            XCTAssertEqual(systemHub.focus.active, FocusFilterController.Applied(spaceID: work.id, muteOthers: false))
        }

        try await scenario("Ending the Focus returns each window to where it was") {
            try await turnOff()
            XCTAssertEqual(first.currentSpaceID, home.id)
            XCTAssertEqual(second.currentSpaceID, play.id)
            XCTAssertEqual(third.currentSpaceID, other.1.id)
            XCTAssertNil(systemHub.focus.active)
        }

        try await scenario("A window the user moved during the Focus stays where they put it") {
            try await turnOn(work, in: workspace)
            second.switchToSpace(play.id)
            try await turnOff()
            XCTAssertEqual(first.currentSpaceID, home.id)
            XCTAssertEqual(second.currentSpaceID, play.id, "The user chose Play meanwhile")
        }

        try await scenario("Changing the filter twice still returns to the original Spaces, not the first filter's") {
            try await turnOn(work, in: workspace)
            try await turnOn(play, in: workspace)
            XCTAssertEqual(first.currentSpaceID, play.id)
            try await turnOff()
            XCTAssertEqual(first.currentSpaceID, home.id)
            XCTAssertEqual(second.currentSpaceID, play.id)
            try await turnOff()   // a second "off" is harmless
            XCTAssertEqual(first.currentSpaceID, home.id)
        }

        try await scenario("The Space is deleted while the Focus is on: the windows return, nothing crashes") {
            let doomed = try addSpace("Doomed", in: first)
            let before = systemHub.focus.endedCount
            try await turnOn(doomed, in: workspace)
            XCTAssertEqual(first.currentSpaceID, doomed.id)
            try workspace.deleteSpace(doomed.id)
            _ = try await AereFocusFilter(space: entity(doomed, in: workspace)).perform()
            XCTAssertNil(systemHub.focus.active)
            XCTAssertTrue(workspace.space(first.currentSpaceID) != nil)
            XCTAssertGreaterThan(systemHub.focus.endedCount, before)
        }
    }

    func testMuteOtherSpacesMutesAndRestores() async throws {
        let browser = try browser
        let workspace = browser.workspace
        let home = browser.currentSpace
        let work = try addSpace("Work", in: browser)
        let workTab = try XCTUnwrap(workspace.tab(for: workspace.openTab(url: fixtureURL("/w"), in: work)))
        let homeTab = try XCTUnwrap(workspace.tab(for: workspace.openTab(url: fixtureURL("/h"), in: home)))
        let userMuted = try XCTUnwrap(workspace.tab(for: workspace.openTab(url: fixtureURL("/m"), in: home)))
        userMuted.setAudioMuted(true)

        try await turnOn(work, mute: true, in: workspace)
        XCTAssertFalse(workTab.state.isAudioMuted, "The shown Space keeps its sound")
        XCTAssertTrue(homeTab.state.isAudioMuted, "Other Spaces' tabs are muted")

        try await turnOn(work, mute: false, in: workspace)
        XCTAssertFalse(homeTab.state.isAudioMuted, "Dropping the option unmutes what the filter muted")
        XCTAssertTrue(userMuted.state.isAudioMuted, "A tab the user muted stays muted")

        try await turnOn(work, mute: true, in: workspace)
        XCTAssertTrue(homeTab.state.isAudioMuted)
        try await turnOff()
        XCTAssertFalse(homeTab.state.isAudioMuted)
        XCTAssertTrue(userMuted.state.isAudioMuted)
        XCTAssertEqual(browser.currentSpaceID, home.id)
    }

    func testSessionEndForgetsTheFilter() async throws {
        let browser = try browser
        let work = try addSpace("Work", in: browser)
        try await turnOn(work, in: browser.workspace)
        XCTAssertNotNil(systemHub.focus.active)
        teardownSession(removeStorage: false)   // the app ends the session (its `willClose`)
        XCTAssertNil(systemHub.focus.active)
        // A new session starts with no filter and no remembered windows.
        _ = relaunchSession(storageID: nil)
        await Task.yield()
        XCTAssertNil(systemHub.focus.active)
        try await turnOff()
    }
}
