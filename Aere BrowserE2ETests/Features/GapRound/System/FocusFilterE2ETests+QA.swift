//
//  FocusFilterE2ETests+QA.swift
//  Aere BrowserE2ETests
//
//  (Gap round 2026-12-10, QA) What a user does around a Focus: it is already on when Aere launches, a window opens
//  while it is on, a tab in another Space starts making sound later (#1206–#1208).
//

@testable import Aere_Browser
import AppIntents
import AppKit
import Foundation
import XCTest

@MainActor
extension FocusFilterE2ETests {
    func testFocusArrivingEarlyWindowsOpenedLaterAndLateTabs() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        let firstSession = try browser
        let home = firstSession.currentSpace
        let work = try addSpace("Work", in: firstSession)
        let workEntity = EntityLookup.entity(for: work, in: firstSession.workspace)
        let sound = firstSession.workspace.openTab(url: fixtureURL("/sound"), in: home)
        _ = sound

        try await scenario("(#1206) A Focus that was on before Aere's workspace existed is applied when it opens, not dropped") {
            teardownSession(removeStorage: false)   // Aere is between sessions: no workspace to apply to
            _ = try await AereFocusFilter(space: workEntity, muteOtherSpaces: true).perform()
            XCTAssertNil(systemHub.focus.active, "Nothing to apply to yet")
            XCTAssertEqual(systemHub.focus.pending, FocusFilterController.Applied(spaceID: work.id, muteOthers: true))
            // The app opens the store, calls `workspaceDidOpen`, then makes the first window in the same turn: the
            // waiting filter is applied on the next turn, so that window is the one it moves (#1211).
            _ = relaunchSession(storageID: storage)
            let applied = await driver.waitForCondition(timeout: 3) { self.systemHub.focus.active != nil }
            XCTAssertTrue(applied, "The waiting filter is applied once the workspace and its window exist")
            let reopened = try browser
            XCTAssertEqual(reopened.currentSpaceID, work.id)
            XCTAssertEqual(systemHub.focus.active?.spaceID, work.id)
            XCTAssertNil(systemHub.focus.pending)
            _ = try await AereFocusFilter(space: nil).perform()
            XCTAssertEqual(reopened.currentSpaceID, home.id)
        }

        try await scenario("(#1206) The Focus ending before the workspace opened cancels the waiting filter") {
            teardownSession(removeStorage: false)
            _ = try await AereFocusFilter(space: workEntity).perform()
            _ = try await AereFocusFilter(space: nil).perform()
            _ = relaunchSession(storageID: storage)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertNil(systemHub.focus.active)
            XCTAssertNil(systemHub.focus.pending)
            XCTAssertEqual(try browser.currentSpaceID, home.id)
        }

        let current = try browser
        let workspace = current.workspace
        try await scenario("(#1207) A window opened while the Focus is on shows the Focus Space and goes back with the others") {
            _ = try await AereFocusFilter(space: EntityLookup.entity(for: work, in: workspace)).perform()
            let late = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
            late.switchToSpace(home.id)   // a new window opens wherever it would have: here, Home
            systemHub.focus.adoptNewWindows()   // what the window becoming main does in the app
            XCTAssertEqual(late.currentSpaceID, work.id)
            let incognito = AereAppController.shared.openIncognitoWindow()
            let incognitoSpace = incognito.currentSpaceID
            systemHub.focus.adoptNewWindows()
            XCTAssertEqual(incognito.currentSpaceID, incognitoSpace, "A private window is never adopted")
            late.switchToSpace(home.id)
            systemHub.focus.adoptNewWindows()
            XCTAssertEqual(late.currentSpaceID, home.id, "A window the user moved is not pulled back")
            late.switchToSpace(work.id)
            _ = try await AereFocusFilter(space: nil).perform()
            XCTAssertEqual(late.currentSpaceID, home.id)
            XCTAssertEqual(current.currentSpaceID, home.id)
            systemHub.focus.adoptNewWindows()
            XCTAssertEqual(late.currentSpaceID, home.id, "Once the Focus ended nothing adopts windows")
        }

        try await scenario("(#1208) With mute on, a tab that appears in another Space later is muted; moving it into the shown Space unmutes it") {
            _ = try await AereFocusFilter(space: EntityLookup.entity(for: work, in: workspace), muteOtherSpaces: true).perform()
            let later = workspace.openTab(url: fixtureURL("/later"), in: home)
            let tab = try XCTUnwrap(workspace.tab(for: later))
            _ = workspace.openTab(url: fixtureURL("/nudge"), in: home)   // any change tells the watcher
            XCTAssertTrue(tab.state.isAudioMuted)
            workspace.move(later.id, to: .today, parentID: nil, index: nil, in: work)
            XCTAssertFalse(tab.state.isAudioMuted, "Now in the shown Space")
            _ = try await AereFocusFilter(space: nil).perform()
            // Everything the filter muted sounds again and the watcher is gone: later changes mute nothing.
            let after = try XCTUnwrap(workspace.tab(for: workspace.openTab(url: fixtureURL("/after"), in: home)))
            _ = workspace.openTab(url: fixtureURL("/nudge2"), in: home)
            XCTAssertFalse(after.state.isAudioMuted)
        }
    }
}
