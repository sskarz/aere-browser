@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `ArchiveRetentionSmokeE2ETests` (see the test list in `EaselsE2ETests.swift`).
@MainActor
extension EaselsE2ETests {
    func partExpiredArchiveRowsGoWithEaselDocumentsAndPictureFoldersAndNothingElseDoes() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let images = try XCTUnwrap(workspace.easelImages)
        XCTAssertEqual(workspace.archiveRetention, ArchivePolicy.retention)
        XCTAssertEqual(ArchivePolicy.retention, 30 * 24 * 60 * 60)

        _ = try await openTabAndWait(fixtureURL("/page-base"))
        let tabA = try await openTabAndWait(fixtureURL("/page-a"))
        let oldEasel = try makeDrawnEasel(in: window, browser: browser, workspace: workspace)
        workspace.archive(tabA.id)
        browser.closeTab(id: oldEasel.id)

        // Easels that stay in the sidebar: one in Today, one Pinned.
        let todayEasel = try makeDrawnEasel(in: window, browser: browser, workspace: workspace)
        let pinnedEasel = try makeDrawnEasel(in: window, browser: browser, workspace: workspace)
        workspace.pin(pinnedEasel.id)
        let sawOld = await waitUntilAsync { await self.archivedIDs(workspace, browser).isSuperset(of: [tabA.id, oldEasel.id]) }
        XCTAssertTrue(sawOld)

        // The fresher pair is archived 0.7 s later (archived_at is a REAL, no rounding); the sweep below cuts at
        // boundary + 0.5 s, between the two pairs. Margins (Workspace.expireArchive deletes `archived_at < now - retention`,
        // archived_at = Date() at the archive call): the older pair was archived before `boundary`, so it is > 0.5 s
        // past the cut; the fresher pair is archived >= 0.7 s after `boundary` (this sleep, then a page load), so it
        // is >= 0.2 s before the cut.
        let boundary = Date()
        try await Task.sleep(nanoseconds: 700_000_000)
        let tabB = try await openTabAndWait(fixtureURL("/page-b"))
        let freshEasel = try makeDrawnEasel(in: window, browser: browser, workspace: workspace)
        let drawn = try shownCanvas(in: window).document
        workspace.archive(tabB.id)
        browser.closeTab(id: freshEasel.id)
        let sawAll = await waitUntilAsync {
            await self.archivedIDs(workspace, browser) == [tabA.id, oldEasel.id, tabB.id, freshEasel.id]
        }
        XCTAssertTrue(sawAll)

        // (Easel canvas round) ⇧⌘T would bring the Easels closed with × / ⌘W back (the stack holds them, newest last);
        // a tab archived behind the window's back (an idle sweep) is not on it, and no website address is.
        XCTAssertEqual(browser.closedItems.items, [.archivedEasel(id: oldEasel.id), .archivedEasel(id: freshEasel.id)])
        XCTAssertTrue(browser.recentlyClosedURLs.isEmpty)
        XCTAssertNil(workspace.items[oldEasel.id])
        XCTAssertNil(workspace.items[freshEasel.id])

        // The sweep, as it would run 30 days (and half a second) after `boundary`.
        workspace.expireArchive(now: boundary.addingTimeInterval(ArchivePolicy.retention + 0.5))
        let expired = await waitUntilAsync { await self.archivedIDs(workspace, browser) == [tabB.id, freshEasel.id] }
        XCTAssertTrue(expired, "Only the two older rows expire")
        let stored = await storedEaselIDs(workspace)
        XCTAssertFalse(stored.contains(oldEasel.id), "The expired Sketchbook's document is gone")
        XCTAssertTrue(stored.isSuperset(of: [freshEasel.id, todayEasel.id, pinnedEasel.id]),
                      "Fresher archived, Today and Pinned Sketchbooks keep their documents")
        images.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldEasel.folder.path), "The expired Sketchbook's picture folder is gone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshEasel.folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: todayEasel.folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pinnedEasel.folder.path))
        XCTAssertNotNil(workspace.items[todayEasel.id])
        XCTAssertEqual(workspace.items[pinnedEasel.id]?.section, .pinned)

        // The fresher Easel still restores with its drawing.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window) && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        let listed = await waitUntil { self.driver.findView(identifier: "aere.archivedRow.0", in: window) != nil }
        XCTAssertTrue(listed)
        let rows = (0..<2).compactMap { driver.findView(identifier: "aere.archivedRow.\($0)", in: window)?.accessibilityLabel() }
        XCTAssertEqual(rows.count, 2)
        let easelRow = try XCTUnwrap(rows.firstIndex { $0.hasPrefix("Sketchbook") })
        XCTAssertTrue(driver.pressElement(identifier: "aere.archivedRestoreButton.\(easelRow)", in: window))
        let back = await waitUntil { workspace.items[freshEasel.id] != nil && browser.selectedEaselID == freshEasel.id }
        XCTAssertTrue(back)
        XCTAssertEqual(try shownCanvas(in: window).document, drawn, "Restoring before expiry brings the drawing back")
        XCTAssertFalse(NSApp.isActive)
    }

    func partExpiryRunsAtLaunchAndWhileTheAppRunsWithAShortRetention() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try XCTUnwrap(app.workspace)
        let profileID = browser.currentSpace.profileID
        _ = try await openTabAndWait(fixtureURL("/page-base"))
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let easel = try makeDrawnEasel(in: window, browser: browser, workspace: workspace)
        workspace.archive(tab.id)
        browser.closeTab(id: easel.id)
        let archived = await waitUntilAsync { await self.archivedIDs(workspace, browser) == [tab.id, easel.id] }
        XCTAssertTrue(archived)

        // Relaunch with the default retention: everything is still there.
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        workspace = try XCTUnwrap(app.workspace)
        let kept = await archivedIDs(workspace, browser)
        XCTAssertEqual(kept, [tab.id, easel.id], "A fresh archive survives a relaunch")
        XCTAssertTrue(FileManager.default.fileExists(atPath: easel.folder.path))

        // Two seconds of retention (`--archive-retention-seconds=2`; the periodic sweep runs every max(0.25, 2 / 4) s):
        // the items were archived before the relaunch above, so after this sleep they are >= 2.3 s old (margin 0.3 s);
        // the launch sweep deletes them.
        try await Task.sleep(nanoseconds: 2_300_000_000)
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light",
                                                                 "--archive-retention-seconds=2"])
        browser = try self.browser
        workspace = try XCTUnwrap(app.workspace)
        XCTAssertEqual(workspace.archiveRetention, 2)
        let gone = await waitUntilAsync { await self.archivedIDs(workspace, browser).isEmpty }
        XCTAssertTrue(gone, "Expired at launch")
        let stored = await storedEaselIDs(workspace)
        XCTAssertFalse(stored.contains(easel.id))
        try XCTUnwrap(workspace.easelImages).drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: easel.folder.path))
        XCTAssertEqual(profileID, browser.currentSpace.profileID)

        // While running: an item archived now expires by itself a few seconds later (timer every retention / 4).
        let live = try makeDrawnEasel(in: window, browser: browser, workspace: workspace)
        browser.closeTab(id: live.id)
        let seen = await waitUntilAsync { await self.archivedIDs(workspace, browser).contains(live.id) }
        XCTAssertTrue(seen)
        let swept = await waitUntilAsync(timeout: 10) { await self.archivedIDs(workspace, browser).isEmpty }
        XCTAssertTrue(swept, "The periodic sweep expires it")
        let storedLive = await storedEaselIDs(workspace)
        XCTAssertFalse(storedLive.contains(live.id))
        try XCTUnwrap(workspace.easelImages).drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.folder.path))
    }

    func partDrawerSaysHowLongIsLeftOnlyInTheLastDays() async throws {
        // 2.5 days of retention: an item archived now is inside the last 3 days.
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light",
                                                                   "--archive-retention-seconds=216000"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        _ = try await openTabAndWait(fixtureURL("/page-base"))
        let easel = try makeDrawnEasel(in: window, browser: browser, workspace: workspace)
        browser.closeTab(id: easel.id)
        let archived = await waitUntilAsync { await self.archivedIDs(workspace, browser).contains(easel.id) }
        XCTAssertTrue(archived)
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window) && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        let listed = await waitUntil { self.driver.findView(identifier: "aere.archivedRow.0", in: window) != nil }
        XCTAssertTrue(listed)
        let detail = try XCTUnwrap(driver.findView(identifier: "aere.archivedDetail.0", in: window)).accessibilityLabel() ?? ""
        XCTAssertTrue(detail.contains("expires in 2 days"), detail)
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.archiveDrawer", in: window)), "G-archive-ttl-drawer")

        let now = Date()
        XCTAssertNil(ArchiveDrawerCard.expiryNote(archivedAt: now, retention: ArchivePolicy.retention, now: now))
        XCTAssertNil(ArchiveDrawerCard.expiryNote(archivedAt: now.addingTimeInterval(-26 * 86_400),
                                                  retention: ArchivePolicy.retention, now: now))
        XCTAssertEqual(ArchiveDrawerCard.expiryNote(archivedAt: now.addingTimeInterval(-27.5 * 86_400),
                                                    retention: ArchivePolicy.retention, now: now), "expires in 2 days")
        XCTAssertEqual(ArchiveDrawerCard.expiryNote(archivedAt: now.addingTimeInterval(-28 * 86_400 - 60),
                                                    retention: ArchivePolicy.retention, now: now), "expires in 1 day")
        XCTAssertEqual(ArchiveDrawerCard.expiryNote(archivedAt: now.addingTimeInterval(-29.9 * 86_400),
                                                    retention: ArchivePolicy.retention, now: now), "expires today")
    }

    func partIncognitoHasNoArchiveToExpire() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let incognito = Workspace.incognito(engine: app.engine, hibernationThreshold: 0)
        XCTAssertNil(incognito.store)
        incognito.expireArchive()
        let records = await incognito.archivedTabs(for: incognito.profiles[0].id)
        XCTAssertTrue(records.isEmpty)
        incognito.shutdown()
    }

}
