@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Profile isolation audit: every kind of data is keyed by profile (docs/features/separate-profiles.md).
extension ProfilesE2ETests {
    /// Cookies / localStorage / data stores, history and its search index, Command Bar suggestions never cross profiles.
    ///
    /// Merged from: AdversarialProfileIsolationE2ETests.testCookiesLocalStorageAndDataStoresAreSeparateOnBothLoopbackOrigins, AdversarialProfileIsolationE2ETests.testHistoryAndItsSearchIndexAreSeparate, AdversarialProfileIsolationE2ETests.testCommandBarNeverSuggestsAnotherProfilesTabsPinnedFavoritesOrHistory.
    func testStoresHistoryAndCommandBarAreSeparate() async throws {
        try await freshScenario("AdversarialProfileIsolation.testCookiesLocalStorageAndDataStoresAreSeparateOnBothLoopbackOrigins", first: true) { try await self.adversarialProfileIsolation_cookiesLocalStorageAndDataStoresAreSeparateOnBothLoopbackOrigins() }
        try await freshScenario("AdversarialProfileIsolation.testHistoryAndItsSearchIndexAreSeparate") { try await self.adversarialProfileIsolation_historyAndItsSearchIndexAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testCommandBarNeverSuggestsAnotherProfilesTabsPinnedFavoritesOrHistory") { try await self.adversarialProfileIsolation_commandBarNeverSuggestsAnotherProfilesTabsPinnedFavoritesOrHistory() }
    }

    /// Passwords + never-save exceptions, addresses, zoom / permissions and notification permissions are per profile.
    ///
    /// Merged from: AdversarialProfileIsolationE2ETests.testPasswordsAndNeverSaveExceptionsAreSeparate, AdversarialProfileIsolationE2ETests.testAddressesAreSeparate, AdversarialProfileIsolationE2ETests.testSiteSettingsZoomAndPermissionsAreSeparate, AdversarialProfileIsolationE2ETests.testNotificationPermissionsAreSeparate.
    func testPasswordsAddressesSiteSettingsAndNotificationsAreSeparate() async throws {
        try await freshScenario("AdversarialProfileIsolation.testPasswordsAndNeverSaveExceptionsAreSeparate", first: true) { try await self.adversarialProfileIsolation_passwordsAndNeverSaveExceptionsAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testAddressesAreSeparate") { try await self.adversarialProfileIsolation_addressesAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testSiteSettingsZoomAndPermissionsAreSeparate") { try await self.adversarialProfileIsolation_siteSettingsZoomAndPermissionsAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testNotificationPermissionsAreSeparate") { try await self.adversarialProfileIsolation_notificationPermissionsAreSeparate() }
    }

    /// Favicons, Downloads lists and the Library show only the profile in front.
    ///
    /// Merged from: AdversarialProfileIsolationE2ETests.testFaviconsAreSeparate, AdversarialProfileIsolationE2ETests.testDownloadsListsAreSeparate, AdversarialProfileIsolationE2ETests.testLibraryShowsOnlyTheProfileInFront.
    /// Guards lessons: #647.
    func testFaviconsDownloadsAndLibraryAreSeparate() async throws {
        try await freshScenario("AdversarialProfileIsolation.testFaviconsAreSeparate", first: true) { try await self.adversarialProfileIsolation_faviconsAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testDownloadsListsAreSeparate (#647)") { try await self.adversarialProfileIsolation_downloadsListsAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testLibraryShowsOnlyTheProfileInFront") { try await self.adversarialProfileIsolation_libraryShowsOnlyTheProfileInFront() }
    }

    /// Easels and their pictures, Notes and their search, Live Folders and Captures are per profile.
    ///
    /// Merged from: AdversarialProfileIsolationE2ETests.testEaselsAndTheirPicturesAreSeparate, AdversarialProfileIsolationE2ETests.testNotesAndTheirSearchAreSeparate, AdversarialProfileIsolationE2ETests.testLiveFoldersAreSeparate, AdversarialProfileIsolationE2ETests.testCapturesAreSeparate.
    func testEaselsNotesLiveFoldersAndCapturesAreSeparate() async throws {
        try await freshScenario("AdversarialProfileIsolation.testEaselsAndTheirPicturesAreSeparate", first: true) { try await self.adversarialProfileIsolation_easelsAndTheirPicturesAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testNotesAndTheirSearchAreSeparate") { try await self.adversarialProfileIsolation_notesAndTheirSearchAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testLiveFoldersAreSeparate") { try await self.adversarialProfileIsolation_liveFoldersAreSeparate() }
        try await freshScenario("AdversarialProfileIsolation.testCapturesAreSeparate") { try await self.adversarialProfileIsolation_capturesAreSeparate() }
    }

    /// The archive, reopen-closed-item, Boosts / extensions and imports respect the profile.
    ///
    /// Merged from: AdversarialProfileIsolationE2ETests.testArchiveIsSeparateAndAnArchivedItemOnlyComesBackToItsOwnProfile, AdversarialProfileIsolationE2ETests.testReopenClosedItemOnlyReopensWhatTheProfileInFrontClosed, AdversarialProfileIsolationE2ETests.testBoostsAreSeparateAndExtensionsInstallIntoTheProfileInFront, AdversarialProfileIsolationE2ETests.testAnImportGoesIntoTheProfileOfItsTargetSpace.
    /// Guards lessons: #648.
    func testArchiveReopenBoostsExtensionsAndImportsFollowTheirProfile() async throws {
        try await freshScenario("AdversarialProfileIsolation.testArchiveIsSeparateAndAnArchivedItemOnlyComesBackToItsOwnProfile", first: true) { try await self.adversarialProfileIsolation_archiveIsSeparateAndAnArchivedItemOnlyComesBackToItsOwnProfile() }
        try await freshScenario("AdversarialProfileIsolation.testReopenClosedItemOnlyReopensWhatTheProfileInFrontClosed (#648)") { try await self.adversarialProfileIsolation_reopenClosedItemOnlyReopensWhatTheProfileInFrontClosed() }
        try await freshScenario("AdversarialProfileIsolation.testBoostsAreSeparateAndExtensionsInstallIntoTheProfileInFront") { try await self.adversarialProfileIsolation_boostsAreSeparateAndExtensionsInstallIntoTheProfileInFront() }
        try await freshScenario("AdversarialProfileIsolation.testAnImportGoesIntoTheProfileOfItsTargetSpace") { try await self.adversarialProfileIsolation_anImportGoesIntoTheProfileOfItsTargetSpace() }
    }

    /// Deleting a profile removes every kind of its data and leaves the other alone.
    ///
    /// Merged from: AdversarialProfileIsolationE2ETests.testDeletingAProfileRemovesEveryKindOfItsDataAndLeavesTheOtherAlone.
    func testDeletingAProfileRemovesEveryKindOfItsData() async throws {
        try await freshScenario("AdversarialProfileIsolation.testDeletingAProfileRemovesEveryKindOfItsDataAndLeavesTheOtherAlone", first: true) { try await self.adversarialProfileIsolation_deletingAProfileRemovesEveryKindOfItsDataAndLeavesTheOtherAlone() }
    }

    // MARK: - From AdversarialProfileIsolationE2ETests
    // (Separate profiles) A profile shares nothing with the others: one test per kind of data proves profile B never sees
    // profile A's, created through the real code paths where practical, plus the proof that deleting a profile removes
    // every kind of its data and leaves the other profile's alone. "Personal" is the window's own profile; "Work" is
    // the second. Each test creates its data in Personal, switches to Work, and asks the same questions there.

    struct Pair {
        let personal: Space
        let work: Space
        var personalID: UUID { personal.profileID }
        var workID: UUID { work.profileID }
    }

    /// A second profile with its own Space beside the window's own ("Personal"); the window stays on Personal.
    func makePair() throws -> Pair {
        let browser = try browser
        let personal = browser.currentSpace
        let made = try workspace.createProfileWithSpace(name: "Work")
        return Pair(personal: personal, work: made.space)
    }

    /// One SQL scalar over a second connection to the live database (after the store's queue drained).
    func sql_AdversarialProfileIsolation(_ query: String, _ arguments: [SQLiteValue] = []) throws -> Int {
        let store = try XCTUnwrap(app.store)
        store.flush()
        let connection = try SQLiteConnection(url: store.url)
        defer { connection.close() }
        return try connection.scalarInt(query, arguments)
    }

    func storage_AdversarialProfileIsolation(in tab: BrowserTabHandle) async throws -> (server: String, document: String, local: String) {
        (try await text("#server-cookie", in: tab) ?? "", try await text("#doc-cookie", in: tab) ?? "",
         try await text("#local-storage", in: tab) ?? "")
    }

    func cookieStoreIdentifier(of tab: BrowserTabHandle) async throws -> UUID? {
        let webView = try webView(of: tab)
        return autoreleasepool { webView.configuration.websiteDataStore.identifier }
    }

    /// Cookies and localStorage of both fixture origins (127.0.0.1 and localhost) stay in Personal's data store.
    func adversarialProfileIsolation_cookiesLocalStorageAndDataStoresAreSeparateOnBothLoopbackOrigins() async throws {
        let browser = try browser
        let pair = try makePair()
        let personalStore = try XCTUnwrap(workspace.profile(pair.personalID)?.dataStoreID)
        let workStore = try XCTUnwrap(workspace.profile(pair.workID)?.dataStoreID)
        XCTAssertNotEqual(personalStore, workStore, "Each profile has its own WKWebsiteDataStore")

        for secondary in [false, true] {
            _ = try await openTabAndWait(fixtureURL("/storage-test?set=alice", secondary: secondary))
        }
        let personalSeen = try await storage_AdversarialProfileIsolation(in: try await openTabAndWait(fixtureURL("/storage-test")))
        XCTAssertTrue(personalSeen.server.contains("aere_profile=alice"), "Positive control: Personal sees its own cookie")

        browser.switchToSpace(pair.work.id)
        for secondary in [false, true] {
            let tab = try await openTabAndWait(fixtureURL("/storage-test", secondary: secondary))
            let seen = try await storage_AdversarialProfileIsolation(in: tab)
            XCTAssertEqual(seen.server, "", "Work sends no cookie to \(secondary ? "localhost" : "127.0.0.1")")
            XCTAssertEqual(seen.document, "")
            XCTAssertEqual(seen.local, "", "…and has no localStorage")
            let identifier = try await cookieStoreIdentifier(of: tab)
            XCTAssertEqual(identifier, workStore)
        }
        // The other direction: Work's value never reaches Personal.
        _ = try await openTabAndWait(fixtureURL("/storage-test?set=bob"))
        browser.switchToSpace(pair.personal.id)
        let again = try await storage_AdversarialProfileIsolation(in: try await openTabAndWait(fixtureURL("/storage-test")))
        XCTAssertFalse(again.server.contains("bob"))
        XCTAssertEqual(again.local, "alice")
    }

    /// History rows, their full-text index and the History card are per profile.
    func adversarialProfileIsolation_historyAndItsSearchIndexAreSeparate() async throws {
        let browser = try browser
        let store = try XCTUnwrap(app.store)
        let pair = try makePair()
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        store.recordVisit(profileID: pair.personalID, url: URL(string: "https://alpha.example/zebra-crossing")!, title: "Zebra Crossing")
        let recorded = await waitUntilAsync { await store.searchHistory(profileID: pair.personalID, text: "zebra").count == 1 }
        XCTAssertTrue(recorded, "Positive control: Personal finds its visit")
        let personalCount = await store.historyCount(profileID: pair.personalID)
        XCTAssertGreaterThanOrEqual(personalCount, 2, "The real page visit was recorded too")

        let workHits = await store.searchHistory(profileID: pair.workID, text: "zebra")
        XCTAssertTrue(workHits.isEmpty, "Work's search finds nothing of Personal's")
        let workPageHits = await store.searchHistory(profileID: pair.workID, text: "Page")
        XCTAssertTrue(workPageHits.isEmpty)
        let workCount = await store.historyCount(profileID: pair.workID)
        XCTAssertEqual(workCount, 0)
        // The index itself: one entry for the word, owned by a Personal row.
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM history_fts WHERE history_fts MATCH 'zebra'"), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("""
            SELECT COUNT(*) FROM history h JOIN history_fts f ON f.rowid = h.id
            WHERE f.history_fts MATCH 'zebra' AND h.profile_id = ?
            """, [.uuid(pair.workID)]), 0)

        // The Command Bar of a Work window searches Work's history.
        browser.switchToSpace(pair.work.id)
        let provider = try XCTUnwrap(browser.commandBar.historyProvider)
        let viaBar = await provider("zebra")
        XCTAssertTrue(viaBar.isEmpty)
        browser.switchToSpace(pair.personal.id)
        let viaPersonalBar = await provider("zebra")
        XCTAssertEqual(viaPersonalBar.count, 1, "The same bar, back in Personal, finds it")
    }

    /// Tabs, pinned tabs, favorites and history of one profile are never suggested in another's Command Bar; Spaces
    /// of every profile stay reachable by name ("Switch to Space").
    func adversarialProfileIsolation_commandBarNeverSuggestsAnotherProfilesTabsPinnedFavoritesOrHistory() async throws {
        let browser = try browser
        let workspace = try workspace
        let pair = try makePair()
        let store = try XCTUnwrap(app.store)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let pinnedTab = try await openTabAndWait(fixtureURL("/page-b"))
        workspace.pin(pinnedTab.id)
        store.recordVisit(profileID: pair.personalID, url: URL(string: "https://alpha.example/quokka-history")!, title: "Quokka History")
        // Work's own history row for the same query: a positive control that the async history answer HAS arrived in
        // Work's bar before the "no Personal rows" check reads (an early read of an empty list would pass vacuously).
        store.recordVisit(profileID: pair.workID, url: URL(string: "https://beta.example/quokka-work")!, title: "Quokka Work Row")

        func titles(_ query: String, waitingFor row: String? = nil) async throws -> [String] {
            browser.showCommandBar(.newTab)
            try typeInCommandBar(query)
            // Wait for the (async history) answer: until the expected own row shows (when one is named), then at
            // least 0.25 s and until two reads 0.1 s apart agree.
            if let row {
                let arrived = await waitUntil(timeout: 5) { browser.commandBar.suggestions.contains { $0.title == row } }
                XCTAssertTrue(arrived, "Positive control: the own row '\(row)' arrives for '\(query)'")
            }
            try await Task.sleep(for: .milliseconds(250))
            var last = browser.commandBar.suggestions.map { "\($0.kind.rawValue):\($0.title)" }
            for _ in 0..<15 {
                try await Task.sleep(for: .milliseconds(100))
                let now = browser.commandBar.suggestions.map { "\($0.kind.rawValue):\($0.title)" }
                if now == last { break }
                last = now
            }
            let result = browser.commandBar.suggestions.map { "\($0.kind.rawValue):\($0.title)" }
            browser.commandBar.dismiss()
            return result
        }
        let inPersonal = try await titles("quokka")
        XCTAssertTrue(inPersonal.contains { $0.hasPrefix("history:") }, "Positive control (history): \(inPersonal)")
        let pinnedInPersonal = try await titles("Page B")
        XCTAssertTrue(pinnedInPersonal.contains { $0.hasPrefix("pinned:") }, "Positive control (pinned): \(pinnedInPersonal)")
        let pageInPersonal = try await titles("Page A")
        XCTAssertTrue(pageInPersonal.contains { $0.hasPrefix("tab:") }, "Positive control (tab): \(pageInPersonal)")

        browser.switchToSpace(pair.work.id)
        let quokka = try await titles("quokka", waitingFor: "Quokka Work Row")
        XCTAssertFalse(quokka.contains { $0.hasPrefix("pinned:") || $0.hasPrefix("tab:") || $0.hasPrefix("favorite:") || $0 == "history:Quokka History" },
                       "Work's bar shows nothing of Personal's: \(quokka)")
        let page = try await titles("Page A")
        XCTAssertFalse(page.contains { $0.hasPrefix("tab:") || $0.hasPrefix("pinned:") }, "…or its open tab: \(page)")
        let pinned = try await titles("Page B")
        XCTAssertFalse(pinned.contains { $0.hasPrefix("tab:") || $0.hasPrefix("pinned:") }, "…or its pinned tab: \(pinned)")
        let spaces = try await titles(pair.personal.name)
        XCTAssertTrue(spaces.contains { $0.hasPrefix("space:") }, "A Space of another profile is still reachable by name: \(spaces)")
    }

    func adversarialProfileIsolation_passwordsAndNeverSaveExceptionsAreSeparate() async throws {
        let manager = try XCTUnwrap(app.passwords)
        let pair = try makePair()
        let origin = fixtureServer.primaryBaseURL.absoluteString
        await manager.backend.save(profileID: pair.personalID, origin: origin, username: "alice", password: "Fake-iso-1")
        manager.addException(profileID: pair.personalID, origin: "http://never.example")
        let personal = await manager.logins(profileID: pair.personalID)
        XCTAssertEqual(personal.map(\.username), ["alice"], "Positive control")

        let work = await manager.logins(profileID: pair.workID)
        XCTAssertTrue(work.isEmpty, "Work lists no logins of Personal's")
        let leaked = await manager.backend.password(profileID: pair.workID, origin: origin, username: "alice")
        XCTAssertNil(leaked, "…and cannot read one by asking for it")
        XCTAssertTrue(manager.isException(profileID: pair.personalID, origin: "http://never.example"))
        XCTAssertFalse(manager.isException(profileID: pair.workID, origin: "http://never.example"), "A \"never for this site\" answer is Personal's")
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM password_exceptions WHERE profile_id = ?", [.uuid(pair.workID)]), 0)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM password_exceptions WHERE profile_id = ?", [.uuid(pair.personalID)]), 1)
        // The keychain namespace is one service per profile.
        XCTAssertNotEqual(KeychainPasswordStore.service(for: pair.personalID), KeychainPasswordStore.service(for: pair.workID))
    }

    func adversarialProfileIsolation_addressesAreSeparate() async throws {
        let manager = try XCTUnwrap(app.addresses)
        let pair = try makePair()
        let saved = manager.save(SavedAddress(profileID: pair.personalID, name: "Ada Lovelace", street: "1 Analytical Way",
                                              city: "London", postalCode: "N1 9GU"))
        XCTAssertNotNil(saved, "Positive control")
        XCTAssertEqual(manager.addresses(profileID: pair.personalID).count, 1)
        XCTAssertTrue(manager.addresses(profileID: pair.workID).isEmpty)
        XCTAssertNil(manager.address(id: try XCTUnwrap(saved).id, profileID: pair.workID), "Work can't fetch Personal's by id")
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM addresses WHERE profile_id = ?", [.uuid(pair.workID)]), 0)
    }

    func adversarialProfileIsolation_siteSettingsZoomAndPermissionsAreSeparate() async throws {
        let workspace = try workspace
        let pair = try makePair()
        let url = fixtureURL("/page-a")
        let origin = try XCTUnwrap(Workspace.origin(of: url))
        workspace.setPageZoom(1.5, for: url, profileID: pair.personalID)
        workspace.setPermissionDecision(true, for: .camera, origin: origin, profileID: pair.personalID)
        workspace.setContentBlocking(false, origin: origin, profileID: pair.personalID)
        XCTAssertEqual(workspace.pageZoom(for: url, profileID: pair.personalID), 1.5, "Positive control")

        XCTAssertEqual(workspace.pageZoom(for: url, profileID: pair.workID), 1.0)
        XCTAssertNil(workspace.permissionDecision(.camera, origin: origin, profileID: pair.workID))
        XCTAssertTrue(workspace.isContentBlockingEnabled(origin: origin, profileID: pair.workID))
        XCTAssertTrue(workspace.contentBlockingDisabledOrigins(profileID: pair.workID).isEmpty)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM site_settings WHERE profile_id = ?", [.uuid(pair.workID)]), 0)
    }

    func adversarialProfileIsolation_notificationPermissionsAreSeparate() async throws {
        let workspace = try workspace
        let pair = try makePair()
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/page-a")))
        workspace.setPermissionDecision(true, for: .notifications, origin: origin, profileID: pair.personalID)
        XCTAssertEqual(workspace.notificationDecisions(profileID: pair.personalID).map(\.origin), [origin], "Positive control")
        XCTAssertTrue(workspace.notificationDecisions(profileID: pair.workID).isEmpty)
        XCTAssertNil(workspace.permissionDecision(.notifications, origin: origin, profileID: pair.workID),
                     "Work's page reads \"ask\", not Personal's \"allowed\"")
        // Clearing Work's data can't touch Personal's answer.
        XCTAssertTrue(workspace.clearNotificationDecisions(profileID: pair.workID, since: nil).isEmpty)
        XCTAssertEqual(workspace.notificationDecisions(profileID: pair.personalID).count, 1)
    }

    func adversarialProfileIsolation_faviconsAreSeparate() async throws {
        let browser = try browser
        let png = IconBytes.png(side: 128, color: .red)
        fixtureServer.registerRoute("/icons/iso.png") { _ in .init(contentType: "image/png", body: png) }
        fixtureServer.registerRoute("/fav/iso") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Iso Icon</title>
            <link rel="icon" sizes="128x128" href="/icons/iso.png"></head><body>Iso</body></html>
            """)
        }
        let pair = try makePair()
        let tab = try await openTabAndWait(fixtureURL("/fav/iso"))
        let got = await waitUntil(timeout: 10) { tab.state.favicon != nil }
        XCTAssertTrue(got, "Positive control: Personal fetched its icon")
        let favicons = app.engine.favicons
        let personalProfile = try XCTUnwrap(workspace.profile(pair.personalID)).tabProfile
        let workProfile = try XCTUnwrap(workspace.profile(pair.workID)).tabProfile
        XCTAssertNotNil(favicons.image(for: fixtureURL("/fav/iso"), profile: personalProfile))
        XCTAssertNil(favicons.image(for: fixtureURL("/fav/iso"), profile: workProfile), "Work has no icon cached for that site")
        let folder = try XCTUnwrap(favicons.folder(for: pair.personalID))
        let written = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: folder.path) }
        XCTAssertTrue(written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(favicons.folder(for: pair.workID)).path))
        browser.switchToSpace(pair.work.id)
        XCTAssertNil(browser.workspace.engine.favicon(for: fixtureURL("/fav/iso"), profile: workProfile), "The Command Bar asks the window's profile")
    }

    func adversarialProfileIsolation_downloadsListsAreSeparate() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let downloads = app.engine.downloads
        let pair = try makePair()
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        tab.load(fixtureURL("/download/sample.txt"))
        let done = await waitUntil(timeout: 10) { downloads.items.first?.status == .finished }
        XCTAssertTrue(done)
        XCTAssertEqual(downloads.items.first?.profile?.id, pair.personalID)

        browser.showDownloads()
        let personalCard = try XCTUnwrap(driver.findView(identifier: "aere.downloadsPopover", in: window) as? DownloadsCard)
        XCTAssertEqual(personalCard.rows.count, 1, "Positive control")
        browser.dismissOverlay()

        browser.switchToSpace(pair.work.id)
        browser.showDownloads()
        let workCard = try XCTUnwrap(driver.findView(identifier: "aere.downloadsPopover", in: window) as? DownloadsCard)
        XCTAssertTrue(workCard.rows.isEmpty, "Work's Downloads card doesn't list Personal's file")
        browser.dismissOverlay()
        browser.showLibrary()
        let library = try XCTUnwrap(browser.libraryCard)
        let loaded = await waitUntil { library.content.total(.spaces) > 0 }
        XCTAssertTrue(loaded)
        XCTAssertEqual(library.content.total(.downloads), 0, "…nor does the Library")
        browser.dismissOverlay()
    }

    func adversarialProfileIsolation_libraryShowsOnlyTheProfileInFront() async throws {
        let browser = try browser
        let workspace = try workspace
        let pair = try makePair()
        let easel = workspace.newEasel(in: pair.personal)
        let note = try XCTUnwrap(workspace.newNote(in: pair.personal))
        let captures = try XCTUnwrap(workspace.captures)
        captures.save(png: IconBytes.png(side: 8, color: .green), profileID: pair.personalID, sourceURL: nil,
                      title: "Personal capture", pixelWidth: 8, pixelHeight: 8, kind: .region)
        captures.drain()
        XCTAssertNotNil(easel)
        XCTAssertNotNil(note)

        browser.showLibrary()
        var card = try XCTUnwrap(browser.libraryCard)
        let personalLoaded = await waitUntil { card.content.total(.captures) == 1 }
        XCTAssertTrue(personalLoaded, "Positive control: \(card.content.total(.captures)) captures")
        XCTAssertEqual(card.content.total(.easels), 1)
        XCTAssertEqual(card.content.total(.notes), 1)
        XCTAssertEqual(card.content.spaces.map(\.id), [pair.personal.id], "Only Personal's Spaces")
        browser.dismissOverlay()

        browser.switchToSpace(pair.work.id)
        browser.showLibrary()
        card = try XCTUnwrap(browser.libraryCard)
        let workLoaded = await waitUntil { card.content.total(.spaces) == 1 }
        XCTAssertTrue(workLoaded)
        try await Task.sleep(for: .milliseconds(400))
        for section in LibrarySection.allCases where section != .spaces {
            XCTAssertEqual(card.content.total(section), 0, "Work's Library has no \(section)")
        }
        XCTAssertEqual(card.content.spaces.map(\.id), [pair.work.id])
        browser.dismissOverlay()
    }

    func adversarialProfileIsolation_easelsAndTheirPicturesAreSeparate() async throws {
        let workspace = try workspace
        let pair = try makePair()
        let easel = workspace.newEasel(in: pair.personal)
        var document = EaselDocument()
        document.texts.append(.init(x: 10, y: 10, text: "secret drawing"))
        workspace.updateEasel(easel.id, document: document)
        let clipID = UUID()
        let file = try XCTUnwrap(workspace.storeEaselImage(IconBytes.png(side: 16, color: .blue), easelID: easel.id, clipID: clipID))
        let images = try XCTUnwrap(workspace.easelImages)
        images.drain()

        let personalEasels = workspace.items.values.filter { $0.kind == .easel && $0.profileID == pair.personalID }
        XCTAssertEqual(personalEasels.count, 1, "Positive control")
        XCTAssertTrue(workspace.items.values.filter { $0.kind == .easel && $0.profileID == pair.workID }.isEmpty)
        XCTAssertTrue(workspace.todayItems(in: pair.work).isEmpty, "Work's Space lists no Sketchbook")
        XCTAssertTrue(images.fileNames(profileID: pair.workID, easelID: easel.id).isEmpty, "Pictures are filed per profile")
        XCTAssertEqual(images.fileNames(profileID: pair.personalID, easelID: easel.id), [file])
        XCTAssertNil(images.url(profileID: pair.workID, easelID: easel.id, fileName: file).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
                     "A picture isn't reachable through Work's folder")
    }

    func adversarialProfileIsolation_notesAndTheirSearchAreSeparate() async throws {
        let workspace = try workspace
        let browser = try browser
        let store = try XCTUnwrap(app.store)
        let pair = try makePair()
        let note = try XCTUnwrap(workspace.newNote(in: pair.personal))
        var document = NoteDocument()
        document.blocks = [.init(kind: .body, checked: false, runs: [.init(text: "platypus plans")])]
        workspace.updateNote(note.id, document: document)
        let found = await waitUntilAsync { await store.searchNotes(profileID: pair.personalID, text: "platypus").count == 1 }
        XCTAssertTrue(found, "Positive control")
        let workHits = await store.searchNotes(profileID: pair.workID, text: "platypus")
        XCTAssertTrue(workHits.isEmpty)
        browser.switchToSpace(pair.work.id)
        let viaWorkBar = await browser.searchNotes("platypus")
        XCTAssertTrue(viaWorkBar.isEmpty, "The Command Bar's note search is Work's")
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM notes WHERE profile_id = ?", [.uuid(pair.workID)]), 0)
    }

    func adversarialProfileIsolation_liveFoldersAreSeparate() async throws {
        let workspace = try workspace
        let pair = try makePair()
        let feed = serve(FixtureFeed(), at: "/feed-iso.xml")
        feed.set(stories(3), title: "Personal Feed")
        let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed-iso.xml").absoluteString, in: pair.personal))
        let filled = await waitForRefresh(after: 0)
        XCTAssertTrue(filled)
        XCTAssertEqual(folder.profileID, pair.personalID)
        XCTAssertEqual(try liveRows(folder.id).count, 3, "Positive control")
        XCTAssertTrue(workspace.pinnedTree(in: pair.work, visibleOnly: false).isEmpty, "Work shows no folder")
        XCTAssertTrue(workspace.todayItems(in: pair.work).isEmpty)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM sidebar_items WHERE profile_id = ? AND space_id = ?",
                               [.uuid(pair.workID), .uuid(pair.work.id)]), 0)
    }

    func adversarialProfileIsolation_capturesAreSeparate() async throws {
        let workspace = try workspace
        let captures = try XCTUnwrap(workspace.captures)
        let pair = try makePair()
        let png = IconBytes.png(side: 8, color: .green)
        captures.save(png: png, profileID: pair.personalID, sourceURL: "http://127.0.0.1/", title: "Personal capture",
                      pixelWidth: 8, pixelHeight: 8, kind: .region)
        captures.drain()
        XCTAssertEqual(captures.list(profileID: pair.personalID).count, 1, "Positive control")
        XCTAssertTrue(captures.list(profileID: pair.workID).isEmpty)
        XCTAssertNotEqual(captures.folder(profileID: pair.personalID), captures.folder(profileID: pair.workID))
    }

    func adversarialProfileIsolation_archiveIsSeparateAndAnArchivedItemOnlyComesBackToItsOwnProfile() async throws {
        let workspace = try workspace
        let pair = try makePair()
        let easel = workspace.newEasel(in: pair.personal)
        let note = try XCTUnwrap(workspace.newNote(in: pair.personal))
        workspace.closeItem(easel.id)  // Today items are archived
        workspace.closeItem(note.id)
        let personalArchive = await waitUntilAsync { await workspace.archivedTabs(for: pair.personalID).count == 2 }
        XCTAssertTrue(personalArchive, "Positive control: Personal archived both")
        let workArchive = await workspace.archivedTabs(for: pair.workID)
        XCTAssertTrue(workArchive.isEmpty, "Work's archive drawer is empty")

        // Even asked directly, an archived Easel or Note doesn't come back into another profile's Space.
        let intoWork = await workspace.restoreArchived(easel.id, into: pair.work)
        XCTAssertNil(intoWork)
        let noteIntoWork = await workspace.restoreArchivedNote(note.id, into: pair.work)
        XCTAssertNil(noteIntoWork, "A note keeps to the profile it was archived in")
        let stillThere = await workspace.archivedTabs(for: pair.personalID)
        XCTAssertEqual(stillThere.count, 2, "A refused restore leaves both in Personal's archive")
        let restored = await workspace.restoreArchived(easel.id, into: pair.personal)
        XCTAssertNotNil(restored)
    }

    func adversarialProfileIsolation_reopenClosedItemOnlyReopensWhatTheProfileInFrontClosed() async throws {
        let browser = try browser
        let workspace = try workspace
        let pair = try makePair()
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        browser.closeTab(id: tab.id)
        XCTAssertEqual(browser.closedItems.count, 1)

        browser.switchToSpace(pair.work.id)
        let before = workspace.todayItems(in: pair.work).count
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertEqual(workspace.todayItems(in: pair.work).count, before, "⇧⌘T in Work doesn't open Personal's page")
        XCTAssertEqual(browser.closedItems.count, 1, "…and leaves it for Personal")

        let workTab = try await openTabAndWait(fixtureURL("/page-b"))
        browser.closeTab(id: workTab.id)
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertTrue(workspace.todayItems(in: pair.work).contains { $0.url?.path == "/page-b" || $0.tab?.state.url?.path == "/page-b" },
                      "Work reopens its own")

        browser.switchToSpace(pair.personal.id)
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertTrue(workspace.todayItems(in: pair.personal).contains { ($0.tab?.state.url ?? $0.url)?.path == "/page-a" },
                      "Back in Personal, its page comes back")
        XCTAssertEqual(browser.closedItems.count, 0)
    }

    func adversarialProfileIsolation_boostsAreSeparateAndExtensionsInstallIntoTheProfileInFront() async throws {
        let browser = try browser
        let workspace = try workspace
        let pair = try makePair()
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/page-a")))
        workspace.boosts.save(origin: origin, profileID: pair.personalID, css: "body{}", js: "")
        XCTAssertNotNil(workspace.boosts.boost(origin: origin, profileID: pair.personalID), "Positive control")
        XCTAssertNil(workspace.boosts.boost(origin: origin, profileID: pair.workID))
        XCTAssertTrue(workspace.boosts.boosts(for: pair.workID).isEmpty)

        let scratch = try makeScratchDirectory("iso-ext")
        defer { try? FileManager.default.removeItem(at: scratch) }
        browser.switchToSpace(pair.work.id)
        let folder = try writeTestExtension(in: scratch, name: "Iso Marker", key: "isoMarker")
        let record = try await installAndAllow(folder, named: "Iso Marker", in: browser)
        XCTAssertEqual(record.profileID, pair.workID)
        XCTAssertTrue(workspace.extensions.records(for: pair.personalID).isEmpty, "Personal has none of Work's extensions")
    }

    func adversarialProfileIsolation_anImportGoesIntoTheProfileOfItsTargetSpace() async throws {
        let workspace = try workspace
        let pair = try makePair()
        let made = workspace.importSpaces([ImportedSpace(name: "Imported", pinned: [])], profileID: pair.workID)
        XCTAssertEqual(made.map(\.profileID), [pair.workID], "Spaces imported for a Work window belong to Work")
        let defaulted = workspace.importSpaces([ImportedSpace(name: "Imported 2", pinned: [])])
        XCTAssertEqual(defaulted.map(\.profileID), [pair.personalID], "Without a target the first profile is used, as before")
    }

    /// Everything Work has — tabs, history, passwords, addresses, site settings, notifications, Easels with a
    /// picture, a note, a Live Folder, a capture, an archived item, a Boost, an extension, a favicon, a download — is
    /// gone with it, and the same kinds in Personal are untouched.
    func adversarialProfileIsolation_deletingAProfileRemovesEveryKindOfItsDataAndLeavesTheOtherAlone() async throws {
        let browser = try browser
        let workspace = try workspace
        let store = try XCTUnwrap(app.store)
        let passwords = try XCTUnwrap(app.passwords)
        let addresses = try XCTUnwrap(app.addresses)
        let captures = try XCTUnwrap(workspace.captures)
        let images = try XCTUnwrap(workspace.easelImages)
        let favicons = app.engine.favicons
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/page-a")))
        let pair = try makePair()
        let png = IconBytes.png(side: 16, color: .blue)
        let icon = IconBytes.png(side: 128, color: .red)
        fixtureServer.registerRoute("/icons/del.png") { _ in .init(contentType: "image/png", body: icon) }
        fixtureServer.registerRoute("/fav/del") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Del Icon</title>
            <link rel="icon" sizes="128x128" href="/icons/del.png"></head><body>Del</body></html>
            """)
        }
        let feed = serve(FixtureFeed(), at: "/feed-del.xml")
        feed.set(stories(2, prefix: "Delstory"), title: "Del Feed")

        /// Fills a profile with one of everything and returns the Easel id.
        func fill(_ space: Space, tag: String) async throws -> (easel: SidebarItem, note: SidebarItem) {
            let profileID = space.profileID
            browser.switchToSpace(space.id)
            let page = try await openTabAndWait(fixtureURL("/storage-test?set=\(tag)"))
            XCTAssertNotNil(page)
            let iconTab = try await openTabAndWait(fixtureURL("/fav/del", secondary: true))  // a fresh origin: a failed /favicon.ico of the first page is not retried right away
            let gotIcon = await waitUntil(timeout: 10) { iconTab.state.favicon != nil }
            XCTAssertTrue(gotIcon, "\(tag) tab got its icon")
            let iconFolder = try XCTUnwrap(favicons.folder(for: profileID))
            let iconWritten = await waitUntil(timeout: 5) { FileManager.default.fileExists(atPath: iconFolder.path) }
            XCTAssertTrue(iconWritten, "\(tag) icon folder written")
            store.recordVisit(profileID: profileID, url: URL(string: "https://\(tag).example/kangaroo-\(tag)")!, title: "Kangaroo \(tag)")
            await passwords.backend.save(profileID: profileID, origin: origin, username: tag, password: "Fake-del-\(tag)")
            passwords.addException(profileID: profileID, origin: "http://never-\(tag).example")
            addresses.save(SavedAddress(profileID: profileID, name: tag, street: "1 \(tag) Street", city: "Paris"))
            workspace.setPageZoom(1.25, for: fixtureURL("/page-a"), profileID: profileID)
            workspace.setPermissionDecision(true, for: .notifications, origin: origin, profileID: profileID)
            workspace.boosts.save(origin: origin, profileID: profileID, css: "body{}", js: "")
            let easel = workspace.newEasel(in: space)
            var document = EaselDocument()
            document.texts.append(.init(x: 1, y: 1, text: "drawing \(tag)"))
            workspace.updateEasel(easel.id, document: document)
            _ = workspace.storeEaselImage(png, easelID: easel.id, clipID: UUID())
            let note = try XCTUnwrap(workspace.newNote(in: space))
            var noteDocument = NoteDocument()
            noteDocument.blocks = [.init(kind: .body, checked: false, runs: [.init(text: "wombat \(tag)")])]
            workspace.updateNote(note.id, document: noteDocument)
            let folder = workspace.liveFolders.create(feedURL: fixtureURL("/feed-del.xml").absoluteString, in: space)
            XCTAssertNotNil(folder)
            captures.save(png: png, profileID: profileID, sourceURL: nil, title: "capture \(tag)", pixelWidth: 16, pixelHeight: 16, kind: .region)
            let archivedEasel = workspace.newEasel(in: space)
            workspace.closeItem(archivedEasel.id)
            return (easel, note)
        }
        let personalData = try await fill(pair.personal, tag: "pers")
        let workData = try await fill(pair.work, tag: "work")
        let refreshed = await waitUntil(timeout: 15) { !workspace.liveFolders.folders.values.contains { $0.isRefreshing } && workspace.liveFolders.completedRefreshes >= 2 }
        XCTAssertTrue(refreshed)
        let download = try await openTabAndWait(fixtureURL("/page-a"))
        download.load(fixtureURL("/download/sample.txt"))
        let downloaded = await waitUntil(timeout: 10) { self.app.engine.downloads.items.contains { $0.profile?.id == pair.workID && $0.status == .finished } }
        XCTAssertTrue(downloaded)
        let scratch = try makeScratchDirectory("del-ext")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let extensionFolder = try writeTestExtension(in: scratch, name: "Del Marker", key: "delMarker")
        let extensionRecord = try await installAndAllow(extensionFolder, named: "Del Marker", in: browser)
        XCTAssertEqual(extensionRecord.profileID, pair.workID)
        let extensionRoot = try webContentServices.extensions.root.appendingPathComponent(extensionRecord.directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extensionRoot.path))
        captures.drain()
        images.drain()
        let archivedBefore = await waitUntilAsync { await workspace.archivedTabs(for: pair.workID).count == 1 }
        XCTAssertTrue(archivedBefore)
        let workDataStore = try XCTUnwrap(workspace.profile(pair.workID)?.dataStoreID)
        let onDisk = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertTrue(onDisk.contains(workDataStore), "Positive control: Work's website data exists on disk")
        let workFolder = try XCTUnwrap(favicons.folder(for: pair.workID))
        let workIcons = await waitUntil(timeout: 10) { FileManager.default.fileExists(atPath: workFolder.path) }
        XCTAssertTrue(workIcons, "Positive control: Work cached its icon on disk")
        XCTAssertFalse(captures.list(profileID: pair.workID).isEmpty)
        XCTAssertFalse(images.fileNames(profileID: pair.workID, easelID: workData.easel.id).isEmpty)

        // ---- Delete Work.
        browser.switchToSpace(pair.personal.id)
        let deleted = expectation(description: "Work deleted")
        try workspace.deleteProfile(pair.workID) { _ in deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 20)
        captures.drain()
        images.drain()

        // Work's memory models.
        XCTAssertNil(workspace.profile(pair.workID))
        XCTAssertTrue(workspace.spaces.allSatisfy { $0.profileID != pair.workID })
        XCTAssertTrue(workspace.items.values.allSatisfy { $0.profileID != pair.workID })
        XCTAssertNil(workspace.easels[workData.easel.id])
        XCTAssertTrue(workspace.boosts.boosts(for: pair.workID).isEmpty)
        XCTAssertTrue(workspace.extensions.records(for: pair.workID).isEmpty)
        XCTAssertTrue(workspace.notificationDecisions(profileID: pair.workID).isEmpty)
        XCTAssertEqual(workspace.pageZoom(for: fixtureURL("/page-a"), profileID: pair.workID), 1.0)
        let workLogins = await passwords.logins(profileID: pair.workID)
        XCTAssertTrue(workLogins.isEmpty)
        let removedLogin = await waitUntilAsync { await passwords.backend.logins(profileID: pair.workID).isEmpty }
        XCTAssertTrue(removedLogin, "Its logins are gone from the password store")
        XCTAssertFalse(passwords.isException(profileID: pair.workID, origin: "http://never-work.example"))
        XCTAssertTrue(addresses.addresses(profileID: pair.workID).isEmpty)
        XCTAssertFalse(app.engine.downloads.items.contains { $0.profile?.id == pair.workID }, "Its download entries left the list")

        // Work's files.
        XCTAssertTrue(captures.list(profileID: pair.workID).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: captures.folder(profileID: pair.workID).path), "Captures/<profile>/")
        XCTAssertTrue(images.fileNames(profileID: pair.workID, easelID: workData.easel.id).isEmpty, "EaselImages/<profile>/")
        let faviconsGone = await waitUntil(timeout: 5) { !FileManager.default.fileExists(atPath: favicons.folder(for: pair.workID)!.path) }
        XCTAssertTrue(faviconsGone, "Favicons/<profile>/")
        let extensionGone = await waitUntil(timeout: 5) { !FileManager.default.fileExists(atPath: extensionRoot.path) }
        XCTAssertTrue(extensionGone, "The extension's installed copy")
        let removed = await waitUntil(timeout: 10) { workspace.removedDataStores.contains { $0.id == workDataStore } }
        XCTAssertTrue(removed)
        let afterDisk = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(afterDisk.contains(workDataStore), "Cookies and website data are gone from disk")

        // Work's SQLite rows, every table (and both full-text indexes).
        let id: [SQLiteValue] = [.uuid(pair.workID)]
        for table in ["spaces", "sidebar_items", "history", "archived_tabs", "site_settings", "password_exceptions", "addresses",
                      "notes", "boosts", "extensions"] {
            XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM \(table) WHERE profile_id = ?", id), 0, "\(table) rows of Work")
        }
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM profiles WHERE id = ?", id), 0)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM easels WHERE id = ?", [.uuid(workData.easel.id)]), 0)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM live_folders WHERE folder_id NOT IN (SELECT id FROM sidebar_items)"), 0, "No orphan Feed Folder")
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM live_folder_items WHERE item_id NOT IN (SELECT id FROM sidebar_items)"), 0)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM history_fts WHERE history_fts MATCH 'kangaroo AND work'"), 0, "history_fts follows the rows")
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM notes_fts WHERE notes_fts MATCH 'wombat AND work'"), 0, "notes_fts follows the rows")

        // Personal is untouched.
        XCTAssertNotNil(workspace.profile(pair.personalID))
        XCTAssertNotNil(workspace.items[personalData.easel.id])
        XCTAssertNotNil(workspace.items[personalData.note.id])
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM history WHERE profile_id = ? AND url LIKE '%kangaroo-pers%'", [.uuid(pair.personalID)]), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM history_fts WHERE history_fts MATCH 'kangaroo AND pers'"), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM notes_fts WHERE notes_fts MATCH 'wombat AND pers'"), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM addresses WHERE profile_id = ?", [.uuid(pair.personalID)]), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM password_exceptions WHERE profile_id = ?", [.uuid(pair.personalID)]), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM site_settings WHERE profile_id = ?", [.uuid(pair.personalID)]), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM boosts WHERE profile_id = ?", [.uuid(pair.personalID)]), 1)
        XCTAssertEqual(try sql_AdversarialProfileIsolation("SELECT COUNT(*) FROM archived_tabs WHERE profile_id = ?", [.uuid(pair.personalID)]), 1)
        let personalLogins = await passwords.logins(profileID: pair.personalID)
        XCTAssertEqual(personalLogins.map(\.username), ["pers"])
        XCTAssertEqual(captures.list(profileID: pair.personalID).count, 1)
        XCTAssertFalse(images.fileNames(profileID: pair.personalID, easelID: personalData.easel.id).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(favicons.folder(for: pair.personalID)).path))
        XCTAssertEqual(workspace.notificationDecisions(profileID: pair.personalID).count, 1)
        let stillOnDisk = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertTrue(stillOnDisk.contains(try XCTUnwrap(workspace.profile(pair.personalID)?.dataStoreID)), "Personal's website data stays")
    }
}
