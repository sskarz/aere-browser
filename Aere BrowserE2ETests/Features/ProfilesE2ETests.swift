@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Profiles: cookie / storage isolation, the manager, incognito, the + menu and New Profile card, profile-scoped
/// features, and profile deletion, moves and relaunch.
@MainActor
final class ProfilesE2ETests: AereE2ETestCase {
    /// Profiles isolate cookies and localStorage; the manager creates, renames and deletes with the website data; incognito uses a throwaway store.
    ///
    /// Merged from: ProfilesSmokeE2ETests.testProfilesIsolateCookiesAndLocalStorage, ProfilesSmokeE2ETests.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData, ProfilesSmokeE2ETests.testIncognitoWindowUsesThrowawayStoreAndRecordsNothing.
    func testProfilesIsolateManageAndIncognito() async throws {
        try await freshScenario("ProfilesSmoke.testProfilesIsolateCookiesAndLocalStorage", first: true) { try await self.profilesSmoke_profilesIsolateCookiesAndLocalStorage() }
        try await freshScenario("ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData") { try await self.profilesSmoke_profilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData() }
        try await freshScenario("ProfilesSmoke.testIncognitoWindowUsesThrowawayStoreAndRecordsNothing") { try await self.profilesSmoke_incognitoWindowUsesThrowawayStoreAndRecordsNothing() }
    }

    /// The + button offers New Space / New Profile (a profile gets its own Space); menu and card close without changes.
    ///
    /// Merged from: SeparateProfilesSmokeE2ETests.testPlusOffersNewSpaceAndNewProfileAndTheProfileGetsItsOwnSpace, SeparateProfilesSmokeE2ETests.testPlusMenuAndNewProfileCardCloseWithoutChangingAnything.
    /// Guards lessons: #645.
    func testPlusMenuAndNewProfileCard() async throws {
        try await freshScenario("SeparateProfilesSmoke.testPlusOffersNewSpaceAndNewProfileAndTheProfileGetsItsOwnSpace", first: true) { try await self.separateProfilesSmoke_plusOffersNewSpaceAndNewProfileAndTheProfileGetsItsOwnSpace() }
        try await freshScenario("SeparateProfilesSmoke.testPlusMenuAndNewProfileCardCloseWithoutChangingAnything") { try await self.separateProfilesSmoke_plusMenuAndNewProfileCardCloseWithoutChangingAnything() }
    }

    /// The pill card offers New Profile / Manage; the Command Bar offers it (not in incognito); choosing another profile's Space switches profile.
    ///
    /// Merged from: SeparateProfilesSmokeE2ETests.testProfilePillOffersNewProfileAndManageProfiles, SeparateProfilesSmokeE2ETests.testCommandBarNewProfileOpensTheCardAndIncognitoDoesNotOfferIt, SeparateProfilesSmokeE2ETests.testChoosingASpaceOfAnotherProfileSwitchesTheProfile.
    func testProfilePillCommandBarAndSpaceChoice() async throws {
        try await freshScenario("SeparateProfilesSmoke.testProfilePillOffersNewProfileAndManageProfiles", first: true) { try await self.separateProfilesSmoke_profilePillOffersNewProfileAndManageProfiles() }
        try await freshScenario("SeparateProfilesSmoke.testCommandBarNewProfileOpensTheCardAndIncognitoDoesNotOfferIt") { try await self.separateProfilesSmoke_commandBarNewProfileOpensTheCardAndIncognitoDoesNotOfferIt() }
        try await freshScenario("SeparateProfilesSmoke.testChoosingASpaceOfAnotherProfileSwitchesTheProfile") { try await self.separateProfilesSmoke_choosingASpaceOfAnotherProfileSwitchesTheProfile() }
    }

    /// Names cleaned / limited / unique, the + card takes Return and closes on Esc / outside click, the naming card refuses long and spoofed names, incognito offers no profile.
    ///
    /// Merged from: AdversarialProfilesQAE2ETests.testNamesAreCleanedLimitedAndUniqueAcrossCaseAndNormalization, AdversarialProfilesQAE2ETests.testPlusCardTakesReturnForNewSpaceAndEscapeOrAnOutsideClickClosesIt, AdversarialProfilesQAE2ETests.testTheNamingCardRefusesLongAndSpoofedNamesAndCreatingTwiceMakesOneProfile, AdversarialProfilesQAE2ETests.testIncognitoOffersNoWayToMakeAProfile.
    /// Guards lessons: #655 #656.
    func testNamesPlusCardAndNamingCardLimits() async throws {
        try await freshScenario("AdversarialProfilesQA.testNamesAreCleanedLimitedAndUniqueAcrossCaseAndNormalization (#655)", first: true) { try self.adversarialProfilesQA_namesAreCleanedLimitedAndUniqueAcrossCaseAndNormalization() }
        try await freshScenario("AdversarialProfilesQA.testPlusCardTakesReturnForNewSpaceAndEscapeOrAnOutsideClickClosesIt (#656)") { try await self.adversarialProfilesQA_plusCardTakesReturnForNewSpaceAndEscapeOrAnOutsideClickClosesIt() }
        try await freshScenario("AdversarialProfilesQA.testTheNamingCardRefusesLongAndSpoofedNamesAndCreatingTwiceMakesOneProfile (#655)") { try await self.adversarialProfilesQA_theNamingCardRefusesLongAndSpoofedNamesAndCreatingTwiceMakesOneProfile() }
        try await freshScenario("AdversarialProfilesQA.testIncognitoOffersNoWayToMakeAProfile") { try await self.adversarialProfilesQA_incognitoOffersNoWayToMakeAProfile() }
    }

    /// Recreating a deleted profile resurrects nothing, the last / front-only profile can't be deleted, deleting with a Peek and a download open is clean.
    ///
    /// Merged from: AdversarialProfilesQAE2ETests.testRecreatingADeletedProfileWithTheSameNameResurrectsNothing, AdversarialProfilesQAE2ETests.testDeletingTheLastProfileAndTheOnlyOneInFrontIsRefused, AdversarialProfilesQAE2ETests.testDeletingAProfileWithAPeekAndADownloadOpenIsClean.
    func testDeletingProfilesRecreatingAndTheLastOne() async throws {
        try await freshScenario("AdversarialProfilesQA.testRecreatingADeletedProfileWithTheSameNameResurrectsNothing", first: true) { try await self.adversarialProfilesQA_recreatingADeletedProfileWithTheSameNameResurrectsNothing() }
        try await freshScenario("AdversarialProfilesQA.testDeletingTheLastProfileAndTheOnlyOneInFrontIsRefused") { try self.adversarialProfilesQA_deletingTheLastProfileAndTheOnlyOneInFrontIsRefused() }
        try await freshScenario("AdversarialProfilesQA.testDeletingAProfileWithAPeekAndADownloadOpenIsClean") { try await self.adversarialProfilesQA_deletingAProfileWithAPeekAndADownloadOpenIsClean() }
    }

    /// A moved tab leaves its cookies, a moved Space takes its Easel pictures, a moved split pane leaves the split.
    ///
    /// Merged from: AdversarialProfilesQAE2ETests.testATabMovedToAnotherProfilesSpaceLeavesItsCookiesBehind, AdversarialProfilesQAE2ETests.testMovingASpaceToAnotherProfileTakesItsEaselPicturesAlong, AdversarialProfilesQAE2ETests.testMovingASplitPaneToAnotherProfileLeavesTheSplit.
    /// Guards lessons: #657 #658.
    func testMovingTabsSpacesAndSplitPanesBetweenProfiles() async throws {
        try await freshScenario("AdversarialProfilesQA.testATabMovedToAnotherProfilesSpaceLeavesItsCookiesBehind (#658)", first: true) { try await self.adversarialProfilesQA_aTabMovedToAnotherProfilesSpaceLeavesItsCookiesBehind() }
        try await freshScenario("AdversarialProfilesQA.testMovingASpaceToAnotherProfileTakesItsEaselPicturesAlong (#657)") { try await self.adversarialProfilesQA_movingASpaceToAnotherProfileTakesItsEaselPicturesAlong() }
        try await freshScenario("AdversarialProfilesQA.testMovingASplitPaneToAnotherProfileLeavesTheSplit") { try await self.adversarialProfilesQA_movingASplitPaneToAnotherProfileLeavesTheSplit() }
    }

    /// Deleting a profile closes its Little Arc, routed links use the target profile, two windows on two profiles with an animated slide, profiles survive a relaunch without orphans.
    ///
    /// Merged from: AdversarialProfilesQAE2ETests.testDeletingAProfileClosesItsLittleArc, AdversarialProfilesQAE2ETests.testALinkRoutedIntoAnotherProfilesSpaceUsesThatProfileAndOtherWindowsStay, AdversarialProfilesQAE2ETests.testTwoWindowsOnTwoProfilesAndAnAnimatedSlideBetweenThem, AdversarialProfilesQAE2ETests.testAProfileCreatedAndOneDeletedSurviveARelaunchWithoutOrphans.
    func testLittleArcRoutedLinksTwoWindowsAndRelaunch() async throws {
        try await freshScenario("AdversarialProfilesQA.testDeletingAProfileClosesItsLittleArc", first: true) { try await self.adversarialProfilesQA_deletingAProfileClosesItsLittleArc() }
        try await freshScenario("AdversarialProfilesQA.testALinkRoutedIntoAnotherProfilesSpaceUsesThatProfileAndOtherWindowsStay") { try await self.adversarialProfilesQA_aLinkRoutedIntoAnotherProfilesSpaceUsesThatProfileAndOtherWindowsStay() }
        try await freshScenario("AdversarialProfilesQA.testTwoWindowsOnTwoProfilesAndAnAnimatedSlideBetweenThem") { try await self.adversarialProfilesQA_twoWindowsOnTwoProfilesAndAnAnimatedSlideBetweenThem() }
        try await freshScenario("AdversarialProfilesQA.testAProfileCreatedAndOneDeletedSurviveARelaunchWithoutOrphans") { try await self.adversarialProfilesQA_aProfileCreatedAndOneDeletedSurviveARelaunchWithoutOrphans() }
    }

    /// Content-blocking site switch, extensions, Boosts and ATC-routed links stay on their profile.
    ///
    /// Merged from: CrossFeatureProfilesE2ETests.testContentBlockingSiteSwitchStaysOnItsProfile, CrossFeatureProfilesE2ETests.testExtensionInstalledInWorkRunsOnlyThere, CrossFeatureProfilesE2ETests.testBoostsAreScopedToTheirProfile, CrossFeatureProfilesE2ETests.testATCRoutedLinkGetsTheTargetProfilesExtension.
    func testBlockingExtensionsBoostsAndATCStayOnTheirProfile() async throws {
        try await freshScenario("CrossFeatureProfiles.testContentBlockingSiteSwitchStaysOnItsProfile", first: true) { try await self.crossFeatureProfiles_contentBlockingSiteSwitchStaysOnItsProfile() }
        try await freshScenario("CrossFeatureProfiles.testExtensionInstalledInWorkRunsOnlyThere") { try await self.crossFeatureProfiles_extensionInstalledInWorkRunsOnlyThere() }
        try await freshScenario("CrossFeatureProfiles.testBoostsAreScopedToTheirProfile") { try await self.crossFeatureProfiles_boostsAreScopedToTheirProfile() }
        try await freshScenario("CrossFeatureProfiles.testATCRoutedLinkGetsTheTargetProfilesExtension") { try await self.crossFeatureProfiles_aTCRoutedLinkGetsTheTargetProfilesExtension() }
    }

    /// Peek carries the Space's cookies, an incognito download is listed only there and purged on close, an OAuth popup stays on its profile.
    ///
    /// Merged from: CrossFeatureProfilesE2ETests.testPeekCarriesTheSpaceProfileCookies, CrossFeatureProfilesE2ETests.testIncognitoDownloadIsListedOnlyThereAndPurgedOnClose, CrossFeatureProfilesE2ETests.testOAuthPopupStaysOnItsProfile.
    func testPeekIncognitoDownloadsAndOAuthPopupsFollowTheirProfile() async throws {
        try await freshScenario("CrossFeatureProfiles.testPeekCarriesTheSpaceProfileCookies", first: true) { try await self.crossFeatureProfiles_peekCarriesTheSpaceProfileCookies() }
        try await freshScenario("CrossFeatureProfiles.testIncognitoDownloadIsListedOnlyThereAndPurgedOnClose") { try await self.crossFeatureProfiles_incognitoDownloadIsListedOnlyThereAndPurgedOnClose() }
        try await freshScenario("CrossFeatureProfiles.testOAuthPopupStaysOnItsProfile") { try await self.crossFeatureProfiles_oAuthPopupStaysOnItsProfile() }
    }

    // MARK: - From ProfilesSmokeE2ETests
    // M4 / F2.2: isolated profiles. Each persistent profile has its own WKWebsiteDataStore(forIdentifier:);
    // incognito windows use a non-persistent store and record nothing. Cookies and localStorage are checked
    // against the loopback fixture server's `/storage-test` route.

    func storage(in tab: BrowserTabHandle) async throws -> (server: String, document: String, local: String) {
        let server = try await text("#server-cookie", in: tab) ?? ""
        let document = try await text("#doc-cookie", in: tab) ?? ""
        let local = try await text("#local-storage", in: tab) ?? ""
        return (server, document, local)
    }

    /// The tab's data store (identifier, persistent?) read inside an autorelease pool, so the test never keeps
    /// the WKWebsiteDataStore alive (WebKit refuses to remove a store that is still referenced).
    func dataStore(of tab: BrowserTabHandle) throws -> (identifier: UUID?, isPersistent: Bool) {
        let webView = try webView(of: tab)
        return autoreleasepool {
            let store = webView.configuration.websiteDataStore
            return (store.identifier, store.isPersistent)
        }
    }

    func profilesSmoke_profilesIsolateCookiesAndLocalStorage() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let personal = try XCTUnwrap(workspace.profile(home.profileID))
        let work = try workspace.createProfile(name: "Work")
        let office = try workspace.createSpace(name: "Office", theme: .blue, profileID: work.id)
        XCTAssertNotEqual(personal.dataStoreID, work.dataStoreID)

        // Personal: set alice, then a fresh visit sees it on the wire and in the page.
        _ = try await openTabAndWait(fixtureURL("/storage-test?set=alice"))
        let personalTab = try await openTabAndWait(fixtureURL("/storage-test"))
        let personalSeen = try await storage(in: personalTab)
        XCTAssertTrue(personalSeen.server.contains("aere_profile=alice"), "Cookie sent: \(personalSeen.server)")
        XCTAssertTrue(personalSeen.document.contains("aere_profile=alice"))
        XCTAssertEqual(personalSeen.local, "alice")
        let personalStore = try dataStore(of: personalTab)
        XCTAssertTrue(personalStore.isPersistent)
        XCTAssertEqual(personalStore.identifier, personal.dataStoreID)

        // Work (switch through the footer dot): nothing from Personal leaks in.
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Office", in: window))
        XCTAssertEqual(browser.currentSpaceID, office.id)
        XCTAssertEqual(pill(in: window), "Work")
        let workTab = try await openTabAndWait(fixtureURL("/storage-test"))
        let workSeen = try await storage(in: workTab)
        XCTAssertEqual(workSeen.server, "", "Work must not send Personal's cookie")
        XCTAssertEqual(workSeen.document, "")
        XCTAssertEqual(workSeen.local, "")
        XCTAssertEqual(try dataStore(of: workTab).identifier, work.dataStoreID)

        // Work writes its own value; Personal still reads alice.
        _ = try await openTabAndWait(fixtureURL("/storage-test?set=bob"))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Home", in: window))
        let personalAgain = try await openTabAndWait(fixtureURL("/storage-test"))
        let personalAfter = try await storage(in: personalAgain)
        XCTAssertTrue(personalAfter.server.contains("aere_profile=alice"))
        XCTAssertFalse(personalAfter.server.contains("bob"))
        XCTAssertEqual(personalAfter.local, "alice")
        saveSnapshot(window: window, "m4-profiles-home")
        XCTAssertFalse(NSApp.isActive)
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    func profilesSmoke_profilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let workspace = try workspace

        // + menu → Switch Profile… → switcher card → Manage Profiles… (2026-12-13: the footer's profile pill is gone).
        XCTAssertEqual(pill(in: window), "Personal")
        XCTAssertTrue(openProfileSwitcher(in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.profileSwitcher", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.profileOption.Personal", in: window)?.accessibilityValue() as? String,
                       "selected")
        saveSnapshot(window: window, "m4-profile-switcher")
        XCTAssertTrue(driver.pressElement(identifier: "aere.manageProfilesButton", in: window))
        let sheet = try XCTUnwrap(driver.findView(identifier: "aere.profilesManagerSheet", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.profileSwitcher", in: window), "The manager replaces the switcher")
        XCTAssertNotNil(driver.findView(identifier: "aere.profileRow.Personal", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.deleteProfileButton.Personal", in: window),
                     "The only profile can't be deleted")

        // Create, with duplicate-name validation.
        driver.typeText("personal", into: try textField("aere.profileNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileButton", in: window))
        let error = try XCTUnwrap(driver.findView(identifier: "aere.profileManagerError", in: window) as? NSTextField)
        XCTAssertFalse(error.isHidden, "Names are unique (case-insensitive)")
        driver.typeText("Work", into: try textField("aere.profileNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.profileRow.Work", in: window))
        XCTAssertEqual(workspace.persistentProfiles.map(\.name), ["Personal", "Work"])

        // Rename.
        XCTAssertTrue(driver.pressElement(identifier: "aere.renameProfileButton.Work", in: window))
        XCTAssertEqual(try textField("aere.profileNameInput", in: window).stringValue, "Work")
        driver.typeText("Studio", into: try textField("aere.profileNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.profileSaveButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.profileRow.Studio", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.profileRow.Work", in: window))

        // (Managing things) The same two on right-click, anywhere on the row.
        var menu = try rightClickMenu(on: try XCTUnwrap(driver.findView(identifier: "aere.profileRow.Studio", in: window)))
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.rename, .delete]), [])
        try press("aere.menu.renameProfile", in: menu)
        XCTAssertEqual(try textField("aere.profileNameInput", in: window).stringValue, "Studio")
        XCTAssertTrue(driver.pressElement(identifier: "aere.profileSaveButton", in: window))
        menu = try rightClickMenu(on: try XCTUnwrap(driver.findView(identifier: "aere.profileRow.Studio", in: window)))
        try press("aere.menu.deleteProfile", in: menu)
        XCTAssertTrue(ItemDeleteConfirm.last?.questionLabel.stringValue.hasPrefix("Delete the profile “Studio”?") ?? false)
        ItemDeleteConfirm.last?.cancel()
        XCTAssertNotNil(workspace.profile(named: "Studio"))
        saveSnapshot(of: sheet, "m4-profiles-manager")
        XCTAssertTrue(driver.pressElement(identifier: "aere.profilesDoneButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.profilesManagerSheet", in: window))

        // Use the profile so WebKit writes its store to disk.
        let studio = try XCTUnwrap(workspace.profile(named: "Studio"))
        let studioStoreID = try XCTUnwrap(studio.dataStoreID)
        browser.switchToProfile(studio.id)
        XCTAssertEqual(browser.currentSpace.profileID, studio.id, "Switching profile jumps to (or creates) its Space")
        let studioTab = try await openTabAndWait(fixtureURL("/storage-test?set=carol"))
        XCTAssertEqual(try dataStore(of: studioTab).identifier, studioStoreID)
        let onDisk = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertTrue(onDisk.contains(studioStoreID))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Home", in: window))

        // Delete (asks first), which releases its tabs and removes its data store.
        XCTAssertTrue(openProfileSwitcher(in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.manageProfilesButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.deleteProfileButton.Studio", in: window))
        let ask = try XCTUnwrap(ItemDeleteConfirm.last)
        XCTAssertTrue(ask.questionLabel.stringValue.hasPrefix("Delete the profile “Studio”? Everything in it goes for good, including its Space with its tabs, "), ask.questionLabel.stringValue)
        let needed = ask.questionLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: ask.questionLabel.frame.width, height: 1000)).height ?? 0
        XCTAssertGreaterThanOrEqual(ask.questionLabel.frame.height, needed, "The whole question is shown")
        XCTAssertLessThan(ask.questionLabel.frame.maxY, ask.deleteButton.frame.minY)
        // (In its popover, Esc is the question's own: passed on, it would close the card under it.)
        ask.view.cancelOperation(nil)
        ask.confirm()
        XCTAssertNotNil(workspace.profile(named: "Studio"), "Cancel deletes nothing")
        XCTAssertTrue(driver.pressElement(identifier: "aere.deleteProfileButton.Studio", in: window))
        ItemDeleteConfirm.last?.confirm()
        XCTAssertNil(workspace.profile(named: "Studio"))
        XCTAssertNil(driver.findView(identifier: "aere.profileRow.Studio", in: window))
        XCTAssertFalse(workspace.spaces.contains { $0.profileID == studio.id }, "Its Spaces go with it")
        XCTAssertFalse(studioTab.isLoaded)

        let removed = await waitUntil(timeout: 8) { workspace.removedDataStores.contains { $0.id == studioStoreID } }
        XCTAssertTrue(removed, "WKWebsiteDataStore.remove(forIdentifier:) should complete")
        XCTAssertNil(workspace.removedDataStores.first { $0.id == studioStoreID }?.error)
        let afterDelete = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(afterDelete.contains(studioStoreID), "The profile's website data is gone from disk")
        XCTAssertFalse(NSApp.isActive)
    }

    func profilesSmoke_incognitoWindowUsesThrowawayStoreAndRecordsNothing() async throws {
        let window = try await locateMainWindow()
        let store = try XCTUnwrap(AereAppController.shared.store)
        _ = try await openTabAndWait(fixtureURL("/storage-test?set=alice"))

        // ⇧⌘N opens an incognito window behind everything (non-intrusive), not the main window.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "N", modifierFlags: [.command, .shift], in: window))
        let opened = await waitUntil { self.driver.window(identifier: "aere.incognitoWindow") != nil }
        XCTAssertTrue(opened)
        let incognitoWindow = try XCTUnwrap(driver.window(identifier: "aere.incognitoWindow"))
        let incognito = try XCTUnwrap(incognitoWindow.windowController as? BrowserWindowController)
        XCTAssertTrue(incognito.isIncognito)
        XCTAssertEqual(driver.mainWindow()?.windowNumber, window.windowNumber, "aere.mainWindow stays the normal window")
        XCTAssertFalse(NSApp.isActive)
        // (2026-12-13) The footer says "Private" where the profile pill used to (decisions 2026-12-13: was "Incognito").
        XCTAssertEqual(driver.findView(identifier: "aere.incognitoTag", in: incognitoWindow)?.isHidden, false)
        XCTAssertEqual((driver.findView(identifier: "aere.incognitoTag", in: incognitoWindow) as? NSTextField)?.stringValue, "Private")
        XCTAssertEqual(driver.findView(identifier: "aere.incognitoTag", in: incognitoWindow)?.accessibilityLabel(), "Private window")
        XCTAssertFalse(incognitoWindow.title.localizedCaseInsensitiveContains("incognito"), incognitoWindow.title)
        XCTAssertEqual(driver.findView(identifier: "aere.spaceBezel", in: incognitoWindow)?.accessibilityValue() as? String,
                       SpaceTheme.ink.rawValue)

        let historyBefore = await store.historyCount()
        let tab = incognito.openTab(url: fixtureURL("/storage-test?set=ghost"))
        let loaded = await waitForLoad(of: tab, title: "Storage")
        XCTAssertTrue(loaded)
        XCTAssertFalse(try dataStore(of: tab).isPersistent)
        let seen = try await storage(in: tab)
        XCTAssertFalse(seen.server.contains("alice"), "Incognito doesn't see the profile's cookies")
        XCTAssertEqual(seen.local, "ghost")
        saveSnapshot(window: incognitoWindow, "m4-incognito-window")

        // Nothing it does reaches the database, and the normal profile never sees its cookie.
        try await Task.sleep(for: .milliseconds(300))
        let historyAfter = await store.historyCount()
        XCTAssertEqual(historyAfter, historyBefore, "Incognito records no history")
        let normal = try await openTabAndWait(fixtureURL("/storage-test"))
        let normalSeen = try await storage(in: normal)
        XCTAssertFalse(normalSeen.server.contains("ghost"))
        XCTAssertEqual(normalSeen.local, "alice")

        // Closing it throws everything away.
        incognitoWindow.performClose(nil)
        let closed = await waitUntil { !incognitoWindow.isVisible }
        XCTAssertTrue(closed)
        XCTAssertFalse(tab.isLoaded)
        XCTAssertFalse(AereAppController.shared.browserControllers.contains { $0 === incognito })
        let ghostItems = try workspace.items.values.filter { $0.url?.absoluteString.contains("ghost") ?? false }
        XCTAssertTrue(ghostItems.isEmpty, "Incognito tabs never enter the persistent sidebar")
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From SeparateProfilesSmokeE2ETests
    // (Separate profiles) Making a profile is obvious: the sidebar's + offers "New Space" and "New Profile…", the
    // profile pill offers "New Profile…", the Command Bar has "New Profile", and a new profile starts with its own
    // first Space that the window switches to. The owner could only ever find "Personal": the one way to a second
    // profile was pill → Manage Profiles… → type a name → Add Profile (and it had no Space until you chose it).

    /// The window's profile. (2026-12-13) The footer's profile pill that named it is gone (the Space carries the profile;
    /// the + menu's Switch Profile… opens the switcher), so this reads the window's current profile.
    func pill(in window: NSWindow) -> String? {
        (window.windowController as? BrowserWindowController)?.currentProfile?.name
    }

    /// + → Switch Profile…: the profile switcher card (it was the footer's profile pill).
    func openProfileSwitcher(in window: NSWindow) -> Bool {
        guard driver.pressElement(identifier: "aere.newSpaceButton", in: window),
              driver.pressElement(identifier: "aere.menu.switchProfile", in: window) else { return false }
        return driver.findView(identifier: "aere.profileSwitcher", in: window) != nil
    }

    func separateProfilesSmoke_plusOffersNewSpaceAndNewProfileAndTheProfileGetsItsOwnSpace() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let workspace = try workspace
        XCTAssertEqual(pill(in: window), "Personal")

        // + → a small card with both choices.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.newMenuCard", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.menu.newSpace", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.menu.newProfile", in: window))
        // (2026-12-13) What left the footer: Archived Tabs, Downloads and the profile switcher.
        for id in ["aere.menu.archivedTabs", "aere.menu.downloads", "aere.menu.switchProfile"] {
            XCTAssertNotNil(driver.findView(identifier: id, in: window), id)
        }
        saveSnapshot(window: window, "separate-profiles-plus-menu")

        // New Profile… → the naming card (the menu is replaced).
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.newProfile", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.newMenuCard", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.newProfileCard", in: window))
        saveSnapshot(window: window, "separate-profiles-new-profile-card")

        // Empty and duplicate names are refused on the card, which stays open.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileCreateButton", in: window))
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.newProfileError", in: window) as? NSTextField).isHidden)
        driver.typeText("personal", into: try textField("aere.newProfileNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileCreateButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.newProfileCard", in: window), "Names are unique")
        XCTAssertEqual(workspace.persistentProfiles.count, 1)

        // Create "Work": a profile with its own Space, selected; the pill and the data store follow.
        let personalSpace = browser.currentSpace
        driver.typeText("Work", into: try textField("aere.newProfileNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileCreateButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.newProfileCard", in: window), "The card closes")
        let work = try XCTUnwrap(workspace.profile(named: "Work"))
        let workSpaces = workspace.spaces.filter { $0.profileID == work.id }
        XCTAssertEqual(workSpaces.count, 1, "A new profile starts with one Space")
        XCTAssertEqual(workSpaces.first?.name, "Work")
        XCTAssertEqual(browser.currentSpaceID, workSpaces.first?.id, "The window switches to it")
        XCTAssertEqual(pill(in: window), "Work")
        XCTAssertNotEqual(work.dataStoreID, workspace.profile(personalSpace.profileID)?.dataStoreID)
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceButton.Work", in: window), "Its Space dot is in the footer")

        // The same + still makes an ordinary Space (in the profile on screen).
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.newSpace", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceProfileOption.Work", in: window), "The editor lists both profiles")
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceProfileOption.Personal", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceCancelButton", in: window))
    }

    func separateProfilesSmoke_plusMenuAndNewProfileCardCloseWithoutChangingAnything() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let workspace = try workspace
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        browser.dismissOverlay()
        XCTAssertNil(driver.findView(identifier: "aere.newMenuCard", in: window), "A click outside closes the menu")

        browser.showNewProfile()
        driver.typeText("Draft", into: try textField("aere.newProfileNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileCancelButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.newProfileCard", in: window))
        XCTAssertNil(workspace.profile(named: "Draft"), "Cancel makes nothing")
        XCTAssertEqual(workspace.persistentProfiles.count, 1)
    }

    func separateProfilesSmoke_profilePillOffersNewProfileAndManageProfiles() async throws {
        let window = try await locateMainWindow()
        let workspace = try workspace
        XCTAssertTrue(openProfileSwitcher(in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.profileSwitcher", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.manageProfilesButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.switcherNewProfileButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.profileSwitcher", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.newProfileCard", in: window))
        let field = try textField("aere.newProfileNameInput", in: window)
        driver.typeText("Studio", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field), "Return in the field creates it")
        let made = await waitUntil { workspace.profile(named: "Studio") != nil }
        XCTAssertTrue(made, "Return creates the profile")
        XCTAssertEqual(pill(in: window), "Studio")
        // The manager lists it with its Space; creating there also starts a Space.
        XCTAssertTrue(openProfileSwitcher(in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.manageProfilesButton", in: window))
        driver.typeText("Family", into: try textField("aere.profileNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileButton", in: window))
        let family = try XCTUnwrap(workspace.profile(named: "Family"))
        XCTAssertEqual(workspace.spaces.filter { $0.profileID == family.id }.count, 1, "The manager's Add Profile makes a Space too")
    }

    func separateProfilesSmoke_commandBarNewProfileOpensTheCardAndIncognitoDoesNotOfferIt() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        XCTAssertTrue(browser.availableCommands.contains(.newProfile))
        try runCommand("new profile", in: browser)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.newProfileCard", in: window) != nil }
        XCTAssertTrue(shown, "The Command Bar's New Profile opens the card")
        browser.dismissOverlay()
        XCTAssertTrue(AppCommand.toolsMenuCommands.contains(.newProfile), "Tools ▸ New Profile…")
        XCTAssertEqual(AppCommand.newProfile.menuTitle, "New Profile…")

        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        XCTAssertFalse(incognito.availableCommands.contains(.newProfile))
        incognito.run(.newProfile)
        XCTAssertEqual(incognito.refusedProfileRequests, 1)
        XCTAssertNil(driver.findView(identifier: "aere.newProfileCard", in: try XCTUnwrap(incognito.window)))
    }

    func separateProfilesSmoke_choosingASpaceOfAnotherProfileSwitchesTheProfile() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let made = try workspace.createProfileWithSpace(name: "Work")
        XCTAssertEqual(pill(in: window), "Personal")

        // (2026-12-13) With two profiles, the Space outside the first one wears its profile's initial; Home doesn't.
        let workDot = try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.Work", in: window) as? SpaceDotButton)
        XCTAssertEqual(workDot.entry.profileInitial, "W")
        XCTAssertEqual(workDot.accessibilityLabel(), "Work, profile W")
        let homeDot = try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.\(home.name)", in: window) as? SpaceDotButton)
        XCTAssertNil(homeDot.entry.profileInitial)

        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Work", in: window))
        XCTAssertEqual(browser.currentSpaceID, made.space.id)
        XCTAssertEqual(pill(in: window), "Work", "The Space's profile becomes the window's")
        XCTAssertEqual(browser.currentProfile?.id, made.profile.id)

        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.\(home.name)", in: window))
        XCTAssertEqual(pill(in: window), "Personal")
        // The pill's switcher jumps to a profile's first Space.
        browser.switchToProfile(made.profile.id)
        XCTAssertEqual(browser.currentSpaceID, made.space.id)
    }

    // MARK: - From AdversarialProfilesQAE2ETests
    // (Separate profiles, QA) Adversarial tests of the profile UI and of the paths that move things between profiles:
    // names, the + menu, incognito, deleting a profile that is in front / has a Peek or a running download, recreating a
    // profile with the same name, moving a tab or a Space across profiles, links routed into another profile, and a
    // relaunch after creating / deleting.

    func sql(_ query: String, _ arguments: [SQLiteValue] = []) throws -> Int {
        let store = try XCTUnwrap(app.store)
        store.flush()
        let connection = try SQLiteConnection(url: store.url)
        defer { connection.close() }
        return try connection.scalarInt(query, arguments)
    }

    func storage_AdversarialProfilesQA(in tab: BrowserTabHandle) async throws -> (server: String, local: String) {
        (try await text("#server-cookie", in: tab) ?? "", try await text("#local-storage", in: tab) ?? "")
    }

    func adversarialProfilesQA_namesAreCleanedLimitedAndUniqueAcrossCaseAndNormalization() throws {
        let workspace = try workspace
        // Nothing visible to name.
        for blank in ["", "   ", "\n\t ", "\u{200B}\u{202E}\u{2066}", "\u{0007}"] {
            XCTAssertThrowsError(try workspace.createProfile(name: blank), "\(blank.unicodeScalars.map(\.value))") {
                XCTAssertEqual($0 as? WorkspaceError, .emptyName)
            }
        }
        // 60 characters fit, 61 don't (a name that long overflowed the pill and the switcher).
        XCTAssertNoThrow(try workspace.createProfile(name: String(repeating: "x", count: 60)))
        XCTAssertThrowsError(try workspace.createProfile(name: String(repeating: "y", count: 61))) {
            XCTAssertEqual($0 as? WorkspaceError, .nameTooLong)
        }
        XCTAssertThrowsError(try workspace.createProfile(name: String(repeating: "🏠", count: 61)))
        // Case and Unicode normalization duplicates.
        try workspace.createProfile(name: "Caf\u{E9}")
        for twin in ["CAF\u{C9}", "cafe\u{301}", "Cafe\u{301}", "  Caf\u{E9}  ", "Caf\u{E9}\u{200B}", "INCOGNITO", "private", "personal"] {
            XCTAssertThrowsError(try workspace.createProfile(name: twin), "\(twin) is taken") {
                guard case .duplicateName = $0 as? WorkspaceError else { return XCTFail("\($0)") }
            }
        }
        // Direction overrides and control characters are dropped; the text around stays in order.
        let spoofed = try workspace.createProfile(name: "Re\u{202E}al\u{0000}")
        XCTAssertEqual(spoofed.name, "Real")
        XCTAssertEqual(try workspace.createProfile(name: "A\nB\tC").name, "A B C")
        XCTAssertEqual(try workspace.createProfile(name: "a    b").name, "a b")
        // Emoji (also joined sequences) and right-to-left names are kept.
        XCTAssertEqual(try workspace.createProfile(name: "🏠 Home").name, "🏠 Home")
        let family = "👨\u{200D}👩\u{200D}👧"
        XCTAssertEqual(try workspace.createProfile(name: family).name, family)
        XCTAssertEqual(try workspace.createProfile(name: "عمل").name, "عمل")
        // The same rules for a Space, and renaming a profile to another's name.
        XCTAssertThrowsError(try workspace.createSpace(name: String(repeating: "s", count: 61), theme: .paper))
        XCTAssertThrowsError(try workspace.renameProfile(spoofed.id, to: "cafe\u{301}"))
        // A suggested Space name (a profile's, an imported Space's) is cut to fit with " 2".
        let suggested = workspace.uniqueSpaceName(String(repeating: "z", count: 200))
        XCTAssertLessThanOrEqual(suggested.count, 60)
        _ = try workspace.createSpace(name: suggested, theme: .paper)
        let next = workspace.uniqueSpaceName(String(repeating: "z", count: 200))
        XCTAssertNotEqual(next, suggested)
        XCTAssertNoThrow(try workspace.createSpace(name: next, theme: .paper))
        // An imported Space with a huge name is still imported.
        let imported = workspace.importSpaces([ImportedSpace(name: String(repeating: "q", count: 300), pinned: [])])
        XCTAssertEqual(imported.count, 1)
    }

    func adversarialProfilesQA_plusCardTakesReturnForNewSpaceAndEscapeOrAnOutsideClickClosesIt() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let spaces = browser.workspace.spaces.count

        // Return picks New Space (the old one-click behaviour costs one key).
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        let card = try XCTUnwrap(driver.findView(identifier: "aere.newMenuCard", in: window))
        let focused = await waitUntil(timeout: 2) { window.firstResponder === card }
        XCTAssertTrue(focused, "The card takes the keyboard")
        driver.pressReturn(in: window)
        XCTAssertNil(driver.findView(identifier: "aere.newMenuCard", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window), "Return = New Space")
        browser.dismissOverlay()
        XCTAssertEqual(browser.workspace.spaces.count, spaces, "The editor opened; nothing was created yet")

        // Esc closes the card and creates nothing.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.newMenuCard", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window))

        // An outside click closes it too; so does Esc on the naming card, which creates no profile.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.newMenuCard", in: window))
        let far = NSPoint(x: window.contentView!.bounds.maxX - 20, y: window.contentView!.bounds.midY)
        driver.clickInWindow(at: far, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.newMenuCard", in: window), "An outside click closes the card")
        browser.showNewProfile()
        XCTAssertNotNil(driver.findView(identifier: "aere.newProfileCard", in: window))
        driver.typeText("Draft", into: try textField("aere.newProfileNameInput", in: window))
        driver.clickInWindow(at: far, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.newProfileCard", in: window))
        browser.showNewProfile()
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.newProfileCard", in: window))
        XCTAssertEqual(browser.workspace.persistentProfiles.count, 1, "Dismissing never creates")
    }

    func adversarialProfilesQA_theNamingCardRefusesLongAndSpoofedNamesAndCreatingTwiceMakesOneProfile() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let workspace = try workspace
        browser.showNewProfile()
        let field = try textField("aere.newProfileNameInput", in: window)

        // Too long: the card stays and says why.
        driver.typeText(String(repeating: "w", count: 61), into: field)
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileCreateButton", in: window))
        let error = try XCTUnwrap(driver.findView(identifier: "aere.newProfileError", in: window) as? NSTextField)
        XCTAssertFalse(error.isHidden)
        XCTAssertTrue(error.stringValue.contains("60"), error.stringValue)
        XCTAssertEqual(workspace.persistentProfiles.count, 1)

        // Whitespace and invisible characters only.
        driver.typeText("  \u{200B}  ", into: field)
        XCTAssertTrue(driver.pressElement(identifier: "aere.newProfileCreateButton", in: window))
        XCTAssertEqual(error.stringValue, WorkspaceError.emptyName.errorDescription)

        // Return and the button pressed back to back (a fast double press): one profile, one Space.
        driver.typeText("Twice", into: field)
        let create = try XCTUnwrap(driver.findView(identifier: "aere.newProfileCreateButton", in: window) as? NSControl)
        create.performClick(nil)
        create.performClick(nil)
        driver.pressReturn(in: window)
        XCTAssertEqual(workspace.persistentProfiles.filter { $0.name == "Twice" }.count, 1)
        XCTAssertEqual(workspace.persistentProfiles.count, 2)
        XCTAssertEqual(workspace.spaces.filter { workspace.profile($0.profileID)?.name == "Twice" }.count, 1)
        XCTAssertEqual(pill(in: window), "Twice")
        XCTAssertNil(driver.findView(identifier: "aere.newProfileCard", in: window))
    }

    func adversarialProfilesQA_incognitoOffersNoWayToMakeAProfile() async throws {
        let incognito = app.openIncognitoWindow()
        let window = try XCTUnwrap(incognito.window)
        defer { window.close() }
        let before = incognito.refusedProfileRequests
        incognito.showNewMenu()
        XCTAssertNil(driver.findView(identifier: "aere.newMenuCard", in: window))
        incognito.showNewProfile()
        incognito.run(.newProfile)
        XCTAssertEqual(incognito.refusedProfileRequests, before + 2)
        XCTAssertNil(driver.findView(identifier: "aere.newProfileCard", in: window))
        XCTAssertFalse(incognito.availableCommands.contains(.newProfile), "Not in the Command Bar")
        XCTAssertFalse(AppCommand.toolsMenuCommands.isEmpty)
        incognito.showProfileSwitcher()
        XCTAssertNil(driver.findView(identifier: "aere.switcherNewProfileButton", in: window))
        XCTAssertEqual(try workspace.persistentProfiles.count, 1)
    }

    /// A profile created, filled, deleted and created again with the same name starts empty: new data store id,
    /// no cookies, history, passwords or addresses.
    func adversarialProfilesQA_recreatingADeletedProfileWithTheSameNameResurrectsNothing() async throws {
        let browser = try browser
        let workspace = try workspace
        let store = try XCTUnwrap(app.store)
        let passwords = try XCTUnwrap(app.passwords)
        let addresses = try XCTUnwrap(app.addresses)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/page-a")))
        let personal = browser.currentSpace

        let first = try workspace.createProfileWithSpace(name: "Work")
        browser.switchToSpace(first.space.id)
        _ = try await openTabAndWait(fixtureURL("/storage-test?set=old"))
        store.recordVisit(profileID: first.profile.id, url: URL(string: "https://old.example/okapi")!, title: "Okapi")
        await passwords.backend.save(profileID: first.profile.id, origin: origin, username: "old", password: "Fake-old")
        addresses.save(SavedAddress(profileID: first.profile.id, name: "old", street: "1 Old Road", city: "Paris"))
        let oldStore = try XCTUnwrap(first.profile.dataStoreID)

        // Delete it while it is the profile in front (the window moves off it by itself).
        let deleted = expectation(description: "deleted")
        try workspace.deleteProfile(first.profile.id) { _ in deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 20)
        XCTAssertEqual(browser.currentSpaceID, personal.id, "The window moved to a Space that still exists")
        XCTAssertNotNil(workspace.space(browser.currentSpaceID))

        let second = try workspace.createProfileWithSpace(name: "Work")
        XCTAssertNotEqual(second.profile.id, first.profile.id)
        XCTAssertNotEqual(second.profile.dataStoreID, oldStore, "A new data store, never the old identifier")
        browser.switchToSpace(second.space.id)
        let seen = try await storage_AdversarialProfilesQA(in: try await openTabAndWait(fixtureURL("/storage-test")))
        XCTAssertEqual(seen.server, "")
        XCTAssertEqual(seen.local, "")
        let hits = await store.searchHistory(profileID: second.profile.id, text: "okapi")
        XCTAssertTrue(hits.isEmpty)
        let logins = await passwords.logins(profileID: second.profile.id)
        XCTAssertTrue(logins.isEmpty)
        XCTAssertTrue(addresses.addresses(profileID: second.profile.id).isEmpty)
        XCTAssertEqual(try sql("SELECT COUNT(*) FROM history WHERE profile_id = ?", [.uuid(first.profile.id)]), 0)
        XCTAssertEqual(try sql("SELECT COUNT(*) FROM history_fts WHERE history_fts MATCH 'okapi'"), 0)
        let onDisk = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(onDisk.contains(oldStore))
    }

    func adversarialProfilesQA_deletingTheLastProfileAndTheOnlyOneInFrontIsRefused() throws {
        let workspace = try workspace
        let only = try XCTUnwrap(workspace.persistentProfiles.first)
        XCTAssertThrowsError(try workspace.deleteProfile(only.id)) { XCTAssertEqual($0 as? WorkspaceError, .lastProfile) }
        XCTAssertNotNil(workspace.profile(only.id))
        XCTAssertFalse(workspace.spaces.isEmpty)
    }

    /// Deleting a profile closes its Peek (and its tabs), its running download entry leaves the list, and the
    /// window that was on it lands on a surviving Space.
    func adversarialProfilesQA_deletingAProfileWithAPeekAndADownloadOpenIsClean() async throws {
        let browser = try browser
        let workspace = try workspace
        let personal = browser.currentSpace
        let made = try workspace.createProfileWithSpace(name: "Work")
        browser.switchToSpace(made.space.id)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        browser.showPeek(fixtureURL("/page-b"))
        XCTAssertNotNil(browser.peek)
        tab.load(fixtureURL("/download/sample.txt"))
        let started = await waitUntil(timeout: 10) { self.app.engine.downloads.items.contains { $0.profile?.id == made.profile.id } }
        XCTAssertTrue(started)

        let deleted = expectation(description: "deleted")
        try workspace.deleteProfile(made.profile.id) { _ in deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 20)
        XCTAssertNil(browser.peek, "The Fold went with its profile")
        XCTAssertEqual(browser.currentSpaceID, personal.id)
        XCTAssertFalse(app.engine.downloads.items.contains { $0.profile?.id == made.profile.id })
        XCTAssertTrue(app.engine.openTabs.allSatisfy { $0.profile.id != made.profile.id },
                      "No web view still holds the deleted data store")
    }

    /// A tab moved to another profile's Space reopens there: the cookie of the old profile doesn't travel.
    func adversarialProfilesQA_aTabMovedToAnotherProfilesSpaceLeavesItsCookiesBehind() async throws {
        let browser = try browser
        let workspace = try workspace
        let personal = browser.currentSpace
        let made = try workspace.createProfileWithSpace(name: "Work")
        _ = try await openTabAndWait(fixtureURL("/storage-test?set=alice"))
        let tab = try await openTabAndWait(fixtureURL("/storage-test"))  // the address a person would leave open
        let first = try await storage_AdversarialProfilesQA(in: tab)
        XCTAssertTrue(first.server.contains("aere_profile=alice") && first.local == "alice", "Positive control")
        let itemID = tab.id

        workspace.moveToSpace(itemID, spaceID: made.space.id)
        XCTAssertEqual(try item(itemID).profileID, made.profile.id)
        let moved = try XCTUnwrap(workspace.tab(for: try item(itemID)))
        XCTAssertEqual(moved.profile.id, made.profile.id)
        browser.switchToSpace(made.space.id)
        browser.selectTab(id: itemID)
        moved.wake()
        let loaded = await waitForLoad(of: moved)
        XCTAssertTrue(loaded)
        let seen = try await storage_AdversarialProfilesQA(in: moved)
        XCTAssertFalse(seen.server.contains("alice"), "The old profile's cookie doesn't reach the new one")
        XCTAssertEqual(seen.local, "")
        // And back: Personal still has its cookie for a new tab.
        browser.switchToSpace(personal.id)
        let back = try await storage_AdversarialProfilesQA(in: try await openTabAndWait(fixtureURL("/storage-test")))
        XCTAssertTrue(back.server.contains("alice"))
    }

    /// Changing a Space's profile in the editor moves its Easels' pictures with them.
    func adversarialProfilesQA_movingASpaceToAnotherProfileTakesItsEaselPicturesAlong() async throws {
        let workspace = try workspace
        let images = try XCTUnwrap(workspace.easelImages)
        let made = try workspace.createProfileWithSpace(name: "Work")
        let space = try workspace.createSpace(name: "Drawings", theme: .blue)
        let oldProfile = space.profileID
        let easel = workspace.newEasel(in: space)
        var document = EaselDocument()
        document.texts.append(.init(x: 1, y: 1, text: "hello"))
        workspace.updateEasel(easel.id, document: document)
        let png = IconBytes.png(side: 16, color: .blue)
        let name = try XCTUnwrap(workspace.storeEaselImage(png, easelID: easel.id, clipID: UUID()))
        images.drain()
        XCTAssertEqual(images.fileNames(profileID: oldProfile, easelID: easel.id), [name])

        try workspace.updateSpace(space.id, name: "Drawings", theme: .blue, profileID: made.profile.id)
        images.drain()
        XCTAssertEqual(try item(easel.id).profileID, made.profile.id)
        XCTAssertEqual(images.fileNames(profileID: made.profile.id, easelID: easel.id), [name], "The picture follows its Sketchbook")
        XCTAssertTrue(images.fileNames(profileID: oldProfile, easelID: easel.id).isEmpty)
        XCTAssertNotNil(images.url(profileID: made.profile.id, easelID: easel.id, fileName: name))
    }

    /// A tab in a Split View moved to another profile's Space leaves the split (a pane can't use two data stores),
    /// and the split of the Space it left keeps working.
    func adversarialProfilesQA_movingASplitPaneToAnotherProfileLeavesTheSplit() async throws {
        let workspace = try workspace
        let browser = try browser
        let made = try workspace.createProfileWithSpace(name: "Work")
        let a = try await openTabAndWait(fixtureURL("/split/pane-x"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-y"))
        let c = try await openTabAndWait(fixtureURL("/split/pane-z"))
        let group = try workspace.addToSplit(b.id, joining: a.id, in: browser.currentSpace)
        try workspace.addToSplit(c.id, joining: a.id, in: browser.currentSpace)
        XCTAssertEqual(group.itemIDs.count, 3)

        workspace.moveToSpace(b.id, spaceID: made.space.id)
        XCTAssertEqual(try item(b.id).profileID, made.profile.id)
        XCTAssertNil(workspace.splitGroup(containing: b.id), "A moved pane leaves the split")
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [a.id, c.id])
        // Adding it back into a Personal split is refused (it isn't shown in that Space).
        XCTAssertThrowsError(try workspace.addToSplit(b.id, joining: a.id, in: browser.currentSpace))
    }

    /// Deleting a profile closes its Little Arc window.
    func adversarialProfilesQA_deletingAProfileClosesItsLittleArc() async throws {
        let workspace = try workspace
        let made = try workspace.createProfileWithSpace(name: "Work")
        let little = try XCTUnwrap(app.openLittleArc(url: fixtureURL("/page-a"), spaceID: made.space.id))
        XCTAssertEqual(little.tab.profile.id, made.profile.id)
        let count = app.littleArcControllers.count
        let deleted = expectation(description: "deleted")
        try workspace.deleteProfile(made.profile.id) { _ in deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 20)
        XCTAssertEqual(app.littleArcControllers.count, count - 1)
    }

    /// A link routed by Air Traffic Control into a Space of another profile opens with that profile's data store,
    /// and a second window stays on its own profile.
    func adversarialProfilesQA_aLinkRoutedIntoAnotherProfilesSpaceUsesThatProfileAndOtherWindowsStay() async throws {
        let browser = try browser
        let workspace = try workspace
        let personal = browser.currentSpace
        let made = try workspace.createProfileWithSpace(name: "Work")
        _ = try await openTabAndWait(fixtureURL("/storage-test?set=personalcookie"))
        _ = try workspace.airTraffic.addRule(kind: .host, pattern: "localhost", targetSpaceID: made.space.id)
        let other = try XCTUnwrap(app.openBrowserWindow())
        XCTAssertEqual(other.currentSpace.profileID, personal.profileID)
        other.window?.makeKeyAndOrderFront(nil)

        driver.openExternalURL(fixtureURL("/storage-test", secondary: true))
        let routed = await waitUntil(timeout: 5) { self.app.currentBrowser?.currentSpaceID == made.space.id }
        XCTAssertTrue(routed)
        let routedBrowser = try XCTUnwrap(app.currentBrowser)
        let tab = try XCTUnwrap(routedBrowser.selectedTab)
        XCTAssertEqual(tab.profile.id, made.profile.id)
        let loaded = await waitForLoad(of: tab)
        XCTAssertTrue(loaded)
        let seen = try await storage_AdversarialProfilesQA(in: tab)
        XCTAssertFalse(seen.server.contains("personalcookie"))
        // The window that wasn't used did not change profile.
        let unused: BrowserWindowController? = [browser, other].first { $0 !== routedBrowser }
        XCTAssertEqual(unused?.currentSpace.profileID, personal.profileID)
        XCTAssertEqual(unused?.currentSpace.profileID == made.profile.id, false)
    }

    /// Two windows on two profiles at once; the animated slide from one profile's Space to the other's switches the
    /// profile of the window (pill, sidebar, Command Bar) and nothing else changes.
    func adversarialProfilesQA_twoWindowsOnTwoProfilesAndAnAnimatedSlideBetweenThem() async throws {
        SpaceSlideController.animationOverride = 0.4
        SpaceSlideController.holdsClock = true
        defer {
            SpaceSlideController.animationOverride = nil
            SpaceSlideController.holdsClock = false
        }
        let browser = try browser
        let workspace = try workspace
        let window = try XCTUnwrap(browser.window)
        let personal = browser.currentSpace
        let made = try workspace.createProfileWithSpace(name: "Work")
        let personalTab = try await openTabAndWait(fixtureURL("/page-a"))
        let second = try XCTUnwrap(app.openBrowserWindow())
        second.switchToSpace(made.space.id)
        let workTab = second.openTab(url: fixtureURL("/page-b"))
        _ = await waitForLoad(of: workTab)
        XCTAssertEqual(workTab.profile.id, made.profile.id)
        XCTAssertEqual(pill(in: try XCTUnwrap(second.window)), "Work")
        XCTAssertEqual(pill(in: window), "Personal")

        browser.switchToSpace(made.space.id, animated: true)
        browser.spaceSlide.advance(toFraction: 0.5)
        browser.spaceSlide.advance(toFraction: 1)
        browser.spaceSlide.finishNow()
        XCTAssertEqual(browser.currentSpaceID, made.space.id)
        XCTAssertEqual(pill(in: window), "Work", "The pill follows the profile")
        XCTAssertEqual(browser.currentProfile?.id, made.profile.id)
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(personalTab.id.uuidString)", in: window),
                     "Personal's tab isn't in Work's sidebar")
        // The Command Bar of that window offers none of Personal's tabs.
        browser.showCommandBar(.newTab)
        try typeInCommandBar("Page A")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(browser.commandBar.suggestions.contains { ($0.kind == .tab || $0.kind == .pinned) && $0.title == "Page A" },
                       "\(browser.commandBar.suggestions.map { "\($0.kind.rawValue):\($0.title)" })")
        browser.commandBar.dismiss()
        // The second window did not move.
        XCTAssertEqual(second.currentSpaceID, made.space.id)
        browser.switchToSpace(personal.id)
        XCTAssertEqual(pill(in: window), "Personal")
    }

    func adversarialProfilesQA_aProfileCreatedAndOneDeletedSurviveARelaunchWithoutOrphans() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace
        let keep = try workspace.createProfileWithSpace(name: "Keep")
        let drop = try workspace.createProfileWithSpace(name: "Drop")
        browser.switchToSpace(keep.space.id)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let doomed = drop.profile.id
        let deleted = expectation(description: "deleted")
        try workspace.deleteProfile(doomed) { _ in deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 20)
        let keepID = keep.profile.id, keepSpace = keep.space.id
        XCTAssertEqual(try sql("SELECT COUNT(*) FROM spaces WHERE profile_id = ?", [.uuid(doomed)]), 0)
        XCTAssertEqual(browser.currentSpaceID, keepSpace)
        app.store?.flush()

        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        _ = window
        browser = try self.browser
        workspace = try self.workspace
        XCTAssertNil(workspace.profile(doomed))
        XCTAssertNotNil(workspace.profile(keepID))
        XCTAssertEqual(workspace.persistentProfiles.map(\.name).sorted(), ["Keep", "Personal"])
        XCTAssertEqual(workspace.spaces.filter { $0.profileID == keepID }.map(\.name), ["Keep"])
        XCTAssertEqual(browser.currentSpaceID, keepSpace, "The window comes back on the new profile's Space")
        XCTAssertEqual(pill(in: try XCTUnwrap(browser.window)), "Keep")
        XCTAssertEqual(try sql("SELECT COUNT(*) FROM spaces WHERE profile_id NOT IN (SELECT id FROM profiles)"), 0)
        XCTAssertEqual(try sql("SELECT COUNT(*) FROM sidebar_items WHERE profile_id NOT IN (SELECT id FROM profiles)"), 0)
        XCTAssertEqual(try sql("SELECT COUNT(*) FROM windows WHERE space_id NOT IN (SELECT id FROM spaces)"), 0)
        teardownSession(removeStorage: true)
    }

    // MARK: - From CrossFeatureProfilesE2ETests
    // M7 Tier 3: features crossed with profiles (TEST_INFRA T3-01, 02, 03, 05, 13, 16, 22). Each test sets up a
    // "Work" profile + Space beside the default "Personal" one and proves the feature stays on its own profile.

    func count(_ path: String, _ origin: LocalHTTPFixtureServer.Origin = .primary) -> Int {
        fixtureServer.requestCount(matchingPath: path, origin: origin)
    }

    func cookies(in tab: BrowserTabHandle) async throws -> String {
        try await jsString("document.cookie", in: tab) ?? ""
    }

    /// T3-01: switching content blocking off for a site in "Work" lets its ads load there, while "Personal"
    /// keeps blocking the same site (no new ad/tracker requests).
    func crossFeatureProfiles_contentBlockingSiteSwitchStaysOnItsProfile() async throws {
        try await waitForContentBlocker()
        let browser = try browser
        let workspace = try workspace
        let personal = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))

        workspace.setContentBlocking(false, origin: origin, profileID: workProfile.id)
        XCTAssertFalse(workspace.isContentBlockingEnabled(origin: origin, profileID: workProfile.id))
        XCTAssertTrue(workspace.isContentBlockingEnabled(origin: origin, profileID: personal.profileID))

        browser.switchToSpace(work.id)
        let workTab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        var (report, display) = try await adReport(workTab)
        XCTAssertEqual(report, "first,ad,custom", "Work lets the site's ads run")
        XCTAssertEqual(display, "block")
        XCTAssertEqual(count("/ads/banner.js"), 1)
        XCTAssertEqual(count("/trackers/pixel.gif"), 1)

        browser.switchToSpace(personal.id)
        let personalTab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        (report, display) = try await adReport(personalTab)
        XCTAssertEqual(report, "first,custom", "Personal still blocks the same site")
        XCTAssertEqual(display, "none")
        XCTAssertEqual(count("/ads/banner.js"), 1, "No ad request from Personal")
        XCTAssertEqual(count("/trackers/pixel.gif"), 1, "No tracker request from Personal")
    }

    /// T3-02: an extension installed in "Work" injects into Work tabs only — not Personal, not incognito — and
    /// its toolbar button only shows on Work's Spaces.
    func crossFeatureProfiles_extensionInstalledInWorkRunsOnlyThere() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let personal = browser.currentSpace
        let (_, work) = try makeWorkSpace(in: browser)
        let scratch = try makeScratchDirectory("t3-ext")
        defer { try? FileManager.default.removeItem(at: scratch) }

        browser.switchToSpace(work.id)
        let folder = try writeTestExtension(in: scratch, name: "Work Marker", key: "workMarker")
        let record = try await installAndAllow(folder, named: "Work Marker", in: browser)
        XCTAssertEqual(record.profileID, work.profileID)
        let workTab = try await openExtensionTarget(in: browser)
        let injectedInWork = await extensionMarker("workMarker", in: workTab, expectInjected: true)
        XCTAssertTrue(injectedInWork, "The content script runs in Work")
        XCTAssertNotNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window))

        browser.switchToSpace(personal.id)
        XCTAssertNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: window),
                     "No toolbar button on Personal's Space")
        let personalTab = try await openExtensionTarget(in: browser)
        let injectedInPersonal = await extensionMarker("workMarker", in: personalTab, expectInjected: false)
        XCTAssertFalse(injectedInPersonal, "Nothing injected in Personal")

        let incognito = app.openIncognitoWindow()
        defer { incognito.window?.close() }
        let privateTab = try await openExtensionTarget(in: incognito)
        let injectedInIncognito = await extensionMarker("workMarker", in: privateTab, expectInjected: false)
        XCTAssertFalse(injectedInIncognito, "Nothing injected in incognito")
        let privateWindow = try XCTUnwrap(incognito.window)
        XCTAssertNil(driver.findView(identifier: "aere.extensionAction.\(record.id.uuidString)", in: privateWindow))
    }

    /// T3-03: Boosts belong to (profile, origin): Personal's and Work's Boosts for the same origin each apply
    /// only in their own profile, and neither world sees the other's globals.
    func crossFeatureProfiles_boostsAreScopedToTheirProfile() async throws {
        let browser = try browser
        let workspace = try workspace
        let personal = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let background = "getComputedStyle(document.getElementById('computed-bg')).backgroundColor"
        let marker = "document.getElementById('boost-marker').textContent"

        workspace.boosts.save(origin: origin, profileID: personal.profileID,
                              css: "#computed-bg { background-color: rgb(1, 2, 3); }",
                              js: "document.getElementById('boost-marker').textContent = 'Personal Touch-up'; window.personalBoost = 1;")
        let personalTab = browser.openTab(url: fixtureURL("/boost-target"))
        let personalLoaded = await waitForLoad(of: personalTab, title: "Touch-up Target")
        XCTAssertTrue(personalLoaded)
        let personalBoosted = await waitUntilAsync {
            ((try? await self.jsString(marker, in: personalTab)) ?? nil) == "Personal Touch-up"
        }
        XCTAssertTrue(personalBoosted, "Personal's Touch-up runs in Personal")
        let personalBackground = try await jsString(background, in: personalTab)
        XCTAssertEqual(personalBackground, "rgb(1, 2, 3)")

        browser.switchToSpace(work.id)
        let workTab = browser.openTab(url: fixtureURL("/boost-target"))
        let workLoaded = await waitForLoad(of: workTab, title: "Touch-up Target")
        XCTAssertTrue(workLoaded)
        try await Task.sleep(for: .milliseconds(300))
        let workMarker = try await jsString(marker, in: workTab)
        XCTAssertEqual(workMarker, "Original Text", "Personal's Touch-up doesn't leak into Work")
        let workBackground = try await jsString(background, in: workTab)
        XCTAssertNotEqual(workBackground, "rgb(1, 2, 3)")

        // Work's own Boost for the same origin applies live to Work's open page and nowhere else.
        workspace.boosts.save(origin: origin, profileID: workProfile.id,
                              css: "#computed-bg { background-color: rgb(4, 5, 6); }",
                              js: "document.getElementById('boost-marker').textContent = 'Work Touch-up';")
        try await reloadPageAndWait(workTab)
        let workBoosted = await waitUntilAsync { ((try? await self.jsString(marker, in: workTab)) ?? nil) == "Work Touch-up" }
        XCTAssertTrue(workBoosted)
        let workBackgroundAfter = try await jsString(background, in: workTab)
        XCTAssertEqual(workBackgroundAfter, "rgb(4, 5, 6)")
        let leaked = try await webView(of: workTab).evaluateJavaScript("typeof window.personalBoost", in: nil,
                                                                       contentWorld: BoostScripts.world) as? String
        XCTAssertEqual(leaked, "undefined", "Work's Touch-up world never ran Personal's script")

        try await reloadPageAndWait(personalTab)
        let personalStill = await waitUntilAsync {
            ((try? await self.jsString(marker, in: personalTab)) ?? nil) == "Personal Touch-up"
        }
        XCTAssertTrue(personalStill, "Personal keeps its own Touch-up")
        XCTAssertEqual(workspace.boosts.boosts(for: workProfile.id).count, 1)
        XCTAssertEqual(workspace.boosts.boosts(for: personal.profileID).count, 1)
    }

    /// T3-22: a link from another app routed by Air Traffic Control into Work gets Work's extension; one routed
    /// to Personal doesn't.
    func crossFeatureProfiles_aTCRoutedLinkGetsTheTargetProfilesExtension() async throws {
        let browser = try browser
        let workspace = try workspace
        let personal = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)
        let scratch = try makeScratchDirectory("t3-atc-ext")
        defer { try? FileManager.default.removeItem(at: scratch) }

        browser.switchToSpace(work.id)
        let folder = try writeTestExtension(in: scratch, name: "ATC Marker", key: "atcMarker")
        _ = try await installAndAllow(folder, named: "ATC Marker", in: browser)
        browser.switchToSpace(personal.id)
        _ = try workspace.airTraffic.addRule(kind: .host, pattern: "localhost", targetSpaceID: work.id)
        _ = try workspace.airTraffic.addRule(kind: .host, pattern: "127.0.0.1", targetSpaceID: personal.id)

        driver.openExternalURL(fixtureURL("/extension-target", secondary: true))
        XCTAssertTrue(app.littleArcControllers.isEmpty)
        XCTAssertEqual(browser.currentSpaceID, work.id, "The localhost link lands in Work")
        let workTab = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(workTab.profile, workProfile.tabProfile)
        let workLoaded = await waitForLoad(of: workTab, title: "Extension Target")
        XCTAssertTrue(workLoaded)
        let injected = await extensionMarker("atcMarker", in: workTab, expectInjected: true)
        XCTAssertTrue(injected, "Work's extension runs on the routed page")

        driver.openExternalURL(fixtureURL("/extension-target"))
        XCTAssertEqual(browser.currentSpaceID, personal.id, "The 127.0.0.1 link lands in Personal")
        let personalTab = try XCTUnwrap(browser.selectedTab)
        let personalLoaded = await waitForLoad(of: personalTab, title: "Extension Target")
        XCTAssertTrue(personalLoaded)
        let leaked = await extensionMarker("atcMarker", in: personalTab, expectInjected: false)
        XCTAssertFalse(leaked, "Personal doesn't get Work's extension")
    }

    /// T3-05: Peek uses the current Space's profile: Work's SSO cookie is visible in a Peek opened on Work, and
    /// absent in one opened on Personal.
    func crossFeatureProfiles_peekCarriesTheSpaceProfileCookies() async throws {
        let browser = try browser
        let personal = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)

        browser.switchToSpace(work.id)
        _ = try await openTabAndWait(fixtureURL("/cookie-set?name=sso&val=work99"))
        browser.showPeek(fixtureURL("/peek-target"))
        let workPeek = try XCTUnwrap(browser.peek)
        let workLoaded = await waitForLoad(of: workPeek.tab, title: "Fold Target")
        XCTAssertTrue(workLoaded)
        XCTAssertEqual(workPeek.tab.profile, workProfile.tabProfile)
        let workCookie = try await text("#peek-cookie", in: workPeek.tab)
        XCTAssertTrue(workCookie?.contains("sso=work99") == true, "Work Fold cookie: \(workCookie ?? "nil")")
        browser.dismissOverlay()

        browser.switchToSpace(personal.id)
        browser.showPeek(fixtureURL("/peek-target"))
        let personalPeek = try XCTUnwrap(browser.peek)
        let personalLoaded = await waitForLoad(of: personalPeek.tab, title: "Fold Target")
        XCTAssertTrue(personalLoaded)
        XCTAssertNotEqual(personalPeek.tab.profile.id, workProfile.id)
        let personalCookie = try await text("#peek-cookie", in: personalPeek.tab)
        XCTAssertFalse(personalCookie?.contains("sso=") == true, "Personal Fold cookie: \(personalCookie ?? "nil")")
        browser.dismissOverlay()
    }

    /// T3-13: an incognito download lands in the downloads folder but is listed only in its incognito window,
    /// and its entry is gone once that window closes (the file stays).
    func crossFeatureProfiles_incognitoDownloadIsListedOnlyThereAndPurgedOnClose() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let downloads = try XCTUnwrap(browser.engine as? WebKitTabEngine).downloads
        let directory = app.launchOptions.downloadsDirectory

        let normal = try await openTabAndWait(fixtureURL("/page-a"))
        normal.load(fixtureURL("/download/sample.txt"))
        let normalDone = await waitUntil(timeout: 10) { downloads.items.first?.status == .finished }
        XCTAssertTrue(normalDone)

        let incognito = app.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        let privateTab = incognito.openTab(url: fixtureURL("/page-a"))
        let privateLoaded = await waitForLoad(of: privateTab, title: "Page A")
        XCTAssertTrue(privateLoaded)
        privateTab.load(fixtureURL("/download/sample.txt"))
        let privateDone = await waitUntil(timeout: 10) { downloads.items.count == 2 && downloads.items[1].status == .finished }
        XCTAssertTrue(privateDone, "The incognito download finishes")
        let privateItem = downloads.items[1]
        XCTAssertTrue(privateItem.isPrivate)
        let privateFile = try XCTUnwrap(privateItem.destination)
        XCTAssertEqual(privateFile.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: privateFile).count, 1024, "The file is written cleanly")

        // The normal window lists only its own download; the incognito window only its own.
        browser.showDownloads()
        let normalCard = try XCTUnwrap(driver.findView(identifier: "aere.libraryCard", in: window) as? LibraryCard)
        XCTAssertEqual(normalCard.shown.downloads.map(\.item.id), [downloads.items[0].id])
        browser.dismissOverlay()
        incognito.showDownloads()
        let privateCard = try XCTUnwrap(driver.findView(identifier: "aere.libraryCard", in: privateWindow) as? LibraryCard)
        XCTAssertEqual(privateCard.shown.downloads.map(\.item.id), [privateItem.id])
        incognito.dismissOverlay()

        privateWindow.performClose(nil)
        let closed = await waitUntil { !privateWindow.isVisible }
        XCTAssertTrue(closed)
        XCTAssertEqual(downloads.items.count, 1, "Closing incognito drops its download entry")
        XCTAssertFalse(downloads.items.contains { $0.isPrivate })
        XCTAssertTrue(FileManager.default.fileExists(atPath: privateFile.path), "…but not the saved file")
        browser.showDownloads()
        let after = try XCTUnwrap(driver.findView(identifier: "aere.libraryCard", in: window) as? LibraryCard)
        XCTAssertEqual(after.shown.downloads.count, 1)
        browser.dismissOverlay()
    }

    /// T3-16: an OAuth popup (window.open → createWebViewWith) on Work keeps window.opener and Work's session
    /// cookie, sets its own cookie in Work only, and Personal sees neither.
    func crossFeatureProfiles_oAuthPopupStaysOnItsProfile() async throws {
        let browser = try browser
        let personal = browser.currentSpace
        let (workProfile, work) = try makeWorkSpace(in: browser)

        browser.switchToSpace(work.id)
        let opener = try await openTabAndWait(fixtureURL("/oauth-start"))
        _ = try await js("document.getElementById('open-popup').click(); 0", in: opener)
        let opened = await waitUntil { browser.selectedTab?.openerID == opener.id }
        XCTAssertTrue(opened, "The popup opens as a related tab")
        let popup = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(popup.profile, workProfile.tabProfile, "The popup uses Work's profile")
        let popupLoaded = await waitForLoad(of: popup, title: "OAuth Popup")
        XCTAssertTrue(popupLoaded)
        let status = try await text("#opener-status", in: popup)
        XCTAssertEqual(status, "OPENER_OK;COOKIE_OK")
        _ = try await js("document.getElementById('approve-oauth').click(); 0", in: popup)
        let authed = await waitUntilAsync { (try? await self.text("#oauth-status", in: opener)) == "authed:tok_123" }
        XCTAssertTrue(authed, "postMessage reaches the opener")
        let workCookies = try await cookies(in: opener)
        XCTAssertTrue(workCookies.contains("aere_oauth=verified_user"), workCookies)

        browser.switchToSpace(personal.id)
        let personalTab = try await openTabAndWait(fixtureURL("/page-a"))
        let personalCookies = try await cookies(in: personalTab)
        XCTAssertFalse(personalCookies.contains("aere_oauth"), "Personal: \(personalCookies)")
        XCTAssertFalse(personalCookies.contains("aere_session"), "Personal: \(personalCookies)")
    }
}
