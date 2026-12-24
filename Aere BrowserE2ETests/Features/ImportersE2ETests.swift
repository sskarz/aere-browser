@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-05 importers, consolidated) The Zen importer (mozLz4 session file -> Spaces / pinned tabs / Essentials), the
/// hostile-input rounds (mozLz4 streams, session JSON with wrong types, huge lists, profiles.ini, symlinks, devices,
/// locked databases), the permission answers (Full Disk Access card naming the right browser), the icon tiles for
/// every browser in Light and Dark, and the import runs (twice, closed mid-import, second press). Fake browser homes
/// under /tmp only; never reads the owner's real browser data (the opt-in `RealBrowserImportE2ETests` does that).
@MainActor
final class ImportersE2ETests: AereE2ETestCase {

    var fakeHomes: [FakeBrowserHome] = []
    var lockedPaths: [String] = []

    override func tearDownWithError() throws {
        for path in lockedPaths { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        lockedPaths = []
        fakeHomes.forEach { $0.remove() }
        fakeHomes = []
        try super.tearDownWithError()
    }

    // MARK: Helpers (shared by the merged classes)

    func makeHome(_ build: (FakeBrowserHome) throws -> Void) throws -> FakeBrowserHome {
        let home = try FakeBrowserHome.make()
        fakeHomes.append(home)
        try build(home)
        return home
    }

    func makeFolder(_ path: String, in home: FakeBrowserHome) throws {
        try FileManager.default.createDirectory(at: home.root.appendingPathComponent(path, isDirectory: true),
                                                withIntermediateDirectories: true)
    }

    /// Distinct pixels inside the tile's icon square (anything but its own background): an empty icon would
    /// leave the card face untouched.
    func iconPixels(of tile: NSView) throws -> Int {
        tile.layoutSubtreeIfNeeded()
        tile.displayIfNeeded()
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: tile))
        let scale = CGFloat(bitmap.pixelsWide) / tile.bounds.width
        let face = CGRect(x: 6, y: 6, width: tile.bounds.width - 12 - AereTheme.shadowOffset,
                          height: tile.bounds.height - 12 - AereTheme.shadowOffset)
        let area = CGRect(x: face.midX - 20, y: face.minY + 11, width: 40, height: 40)
        let background = try XCTUnwrap(driver.srgbColor(in: bitmap, x: Int((face.minX + 3) * scale), y: Int((face.minY + 3) * scale)))
        var different = 0
        for y in stride(from: Int(area.minY * scale), to: Int(area.maxY * scale), by: 1) {
            for x in stride(from: Int(area.minX * scale), to: Int(area.maxX * scale), by: 1) {
                guard let c = driver.srgbColor(in: bitmap, x: x, y: y) else { continue }
                if abs(c.redComponent - background.redComponent) + abs(c.greenComponent - background.greenComponent)
                    + abs(c.blueComponent - background.blueComponent) > 0.15 { different += 1 }
            }
        }
        return different
    }

    func everyBrowserHome(installed: [String]) throws -> FakeBrowserHome {
        try makeHome { home in
            try home.addChrome()
            try home.addFirefox()
            try home.addSafari()
            try home.addArc()
            try home.addDia()
            try home.addZen()
            try home.addMalformedBrave()
            try home.addEmptyEdge()
            try self.makeFolder("Library/Application Support/Vivaldi/Default", in: home)
            try self.makeFolder("Library/Application Support/com.operasoftware.Opera", in: home)
            try self.makeFolder("Library/Application Support/Chromium/Default", in: home)
            for id in installed { try self.makeFolder("Applications/\(id).app", in: home) }
        }
    }

    /// Removes read permission from `url` (stands in for macOS privacy protection); undone at teardown.
    func lock(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        lockedPaths.append(url.path)
    }

    func support(_ home: FakeBrowserHome, _ path: String) -> URL {
        home.root.appendingPathComponent("Library/Application Support/\(path)", isDirectory: true)
    }

    func raw(declared: UInt32, block: [UInt8]) -> Data {
        var bytes = [UInt8]("mozLz40".utf8) + [0]
        bytes += [UInt8(declared & 255), UInt8(declared >> 8 & 255), UInt8(declared >> 16 & 255), UInt8(declared >> 24 & 255)]
        return Data(bytes + block)
    }

    func session(_ object: Any) throws -> Data {
        FakeBrowserHome.mozLz4(try JSONSerialization.data(withJSONObject: object))
    }

    func detect(_ home: FakeBrowserHome) -> [DetectedBrowser] {
        BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil }))
    }

    func writeProfilesIni(_ text: String, into home: FakeBrowserHome) throws -> URL {
        let folder = support(home, "zen")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent("profiles.ini"))
        return folder
    }

    func everyBrowserHome_QA() throws -> FakeBrowserHome {
        try makeHome { home in
            try home.addChrome()
            try home.addFirefox()
            try home.addSafari()
            try home.addArc()
            try home.addDia()
            try home.addZen()
            try home.addMalformedBrave()
            try home.addEmptyEdge()
            try self.makeFolder("Library/Application Support/Vivaldi/Default", in: home)
            try self.makeFolder("Library/Application Support/com.operasoftware.Opera", in: home)
            try self.makeFolder("Library/Application Support/Chromium/Default", in: home)
        }
    }

    // MARK: Tests

    /// mozLz4: round trip + hostile input, hostile streams only throw, a stream at the cap decodes in bounded time and one over is refused.
    ///
    /// Merged from: ImportersSmokeE2ETests.testMozLz4RoundTripAndHostileInput, AdversarialImportersQAE2ETests.testHostileMozLz4StreamsOnlyThrow, AdversarialImportersQAE2ETests.testStreamAtTheCapDecodesInBoundedTimeAndOneOverIsRefused.
    func testMozLz4RoundTripsHostileStreamsOnlyThrowAndTheCapIsBounded() async throws {
        try await scenario("ImportersSmokeE2ETests.testMozLz4RoundTripAndHostileInput") { try await self.partMozLz4RoundTripAndHostileInput() }
        try await scenario("AdversarialImportersQAE2ETests.testHostileMozLz4StreamsOnlyThrow") { try await self.partHostileMozLz4StreamsOnlyThrow() }
        try await scenario("AdversarialImportersQAE2ETests.testStreamAtTheCapDecodesInBoundedTimeAndOneOverIsRefused") { try await self.partStreamAtTheCapDecodesInBoundedTimeAndOneOverIsRefused() }
    }

    /// Zen: detected and imported, Spaces from the session file, no session file imports places only, a damaged session keeps bookmarks and history.
    ///
    /// Merged from: ImportersSmokeE2ETests.testZenIsDetectedAndImported, ImportersSmokeE2ETests.testZenSpacesFromSession, ImportersSmokeE2ETests.testZenWithoutSessionFileImportsPlacesOnly, ImportersSmokeE2ETests.testZenWithDamagedSessionKeepsBookmarksAndHistory.
    func testZenIsDetectedAndImportedWithSpacesOrPlacesOnly() async throws {
        try await scenario("ImportersSmokeE2ETests.testZenIsDetectedAndImported") { try await self.partZenIsDetectedAndImported() }
        try await scenario("ImportersSmokeE2ETests.testZenSpacesFromSession") { try await self.partZenSpacesFromSession() }
        try await scenario("ImportersSmokeE2ETests.testZenWithoutSessionFileImportsPlacesOnly") { try await self.partZenWithoutSessionFileImportsPlacesOnly() }
        try await scenario("ImportersSmokeE2ETests.testZenWithDamagedSessionKeepsBookmarksAndHistory") { try await self.partZenWithDamagedSessionKeepsBookmarksAndHistory() }
    }

    /// Session JSON: a huge tab list is capped, wrong types never crash, many workspaces and hostile names are capped and sanitized, twenty thousand tabs in ten thousand workspaces stay bounded.
    ///
    /// Merged from: ImportersSmokeE2ETests.testZenSessionWithHugeTabListIsCapped, AdversarialImportersQAE2ETests.testSessionJSONWithWrongTypesNeverCrashes, AdversarialImportersQAE2ETests.testManyWorkspacesAndHostileNamesAreCappedAndSanitized, AdversarialImportersQAE2ETests.testTwentyThousandTabsInTenThousandWorkspacesStayBounded.
    func testHostileAndHugeSessionJSONIsCappedSanitizedAndNeverCrashes() async throws {
        try await scenario("ImportersSmokeE2ETests.testZenSessionWithHugeTabListIsCapped") { try await self.partZenSessionWithHugeTabListIsCapped() }
        try await scenario("AdversarialImportersQAE2ETests.testSessionJSONWithWrongTypesNeverCrashes") { try await self.partSessionJSONWithWrongTypesNeverCrashes() }
        try await scenario("AdversarialImportersQAE2ETests.testManyWorkspacesAndHostileNamesAreCappedAndSanitized") { try await self.partManyWorkspacesAndHostileNamesAreCappedAndSanitized() }
        try await scenario("AdversarialImportersQAE2ETests.testTwentyThousandTabsInTenThousandWorkspacesStayBounded") { try await self.partTwentyThousandTabsInTenThousandWorkspacesStayBounded() }
    }

    /// Session shapes: duplicate workspace ids do not duplicate pinned tabs, only web addresses survive and folders stay bounded, pinned tabs referencing missing workspaces are dropped.
    ///
    /// Merged from: AdversarialImportersQAE2ETests.testDuplicateWorkspaceIDsDoNotDuplicatePinnedTabs, AdversarialImportersQAE2ETests.testOnlyWebAddressesSurviveAndFoldersStayBounded, AdversarialImportersQAE2ETests.testPinnedTabsReferencingMissingWorkspacesAreDropped.
    /// Guards lessons: #525.
    func testSessionShapesDuplicatesNonWebAddressesAndMissingWorkspaces() async throws {
        try await scenario("AdversarialImportersQAE2ETests.testDuplicateWorkspaceIDsDoNotDuplicatePinnedTabs (#525)") { try await self.partDuplicateWorkspaceIDsDoNotDuplicatePinnedTabs() }
        try await scenario("AdversarialImportersQAE2ETests.testOnlyWebAddressesSurviveAndFoldersStayBounded") { try await self.partOnlyWebAddressesSurviveAndFoldersStayBounded() }
        try await scenario("AdversarialImportersQAE2ETests.testPinnedTabsReferencingMissingWorkspacesAreDropped") { try await self.partPinnedTabsReferencingMissingWorkspacesAreDropped() }
    }

    /// Files: profiles.ini edge cases, several Zen profiles and a profile symlinked outside the data folder, a session file that is a folder / link to a device / huge, a locked WAL places database is read from a copy.
    ///
    /// Merged from: AdversarialImportersQAE2ETests.testProfilesIniEdgeCases, AdversarialImportersQAE2ETests.testSeveralZenProfilesAndAProfileSymlinkedOutsideTheDataFolder, AdversarialImportersQAE2ETests.testSessionFileThatIsAFolderALinkToADeviceOrHuge, AdversarialImportersQAE2ETests.testLockedAndWALPlacesDatabaseIsReadFromACopyWithoutHanging.
    /// Guards lessons: #526, #527.
    func testProfilesIniSymlinksDevicesAndLockedDatabasesAreHandled() async throws {
        try await scenario("AdversarialImportersQAE2ETests.testProfilesIniEdgeCases (#526)") { try await self.partProfilesIniEdgeCases() }
        try await scenario("AdversarialImportersQAE2ETests.testSeveralZenProfilesAndAProfileSymlinkedOutsideTheDataFolder") { try await self.partSeveralZenProfilesAndAProfileSymlinkedOutsideTheDataFolder() }
        try await scenario("AdversarialImportersQAE2ETests.testSessionFileThatIsAFolderALinkToADeviceOrHuge (#527)") { try await self.partSessionFileThatIsAFolderALinkToADeviceOrHuge() }
        try await scenario("AdversarialImportersQAE2ETests.testLockedAndWALPlacesDatabaseIsReadFromACopyWithoutHanging") { try await self.partLockedAndWALPlacesDatabaseIsReadFromACopyWithoutHanging() }
    }

    /// Permissions: an unreadable browser folder reports permission, not empty; unreadable files inside a listable folder name the right browser; the Full Disk Access card for an unreadable Chrome file and the recorded privacy press.
    ///
    /// Merged from: ImportersSmokeE2ETests.testUnreadableBrowserFolderReportsPermissionNotEmpty, AdversarialImportersQAE2ETests.testUnreadableFilesInsideAListableFolderNameTheRightBrowser, AdversarialImportersQAE2ETests.testFullDiskAccessCardForAnUnreadableChromeFileAndRecordedPrivacyPress.
    /// Guards lessons: #522, #524.
    func testUnreadableFoldersAndFilesNameTheRightBrowserAndTheFullDiskAccessCardAppears() async throws {
        try await scenario("ImportersSmokeE2ETests.testUnreadableBrowserFolderReportsPermissionNotEmpty (#522)") { try await self.partUnreadableBrowserFolderReportsPermissionNotEmpty() }
        try await scenario("AdversarialImportersQAE2ETests.testUnreadableFilesInsideAListableFolderNameTheRightBrowser (#524)") { try await self.partUnreadableFilesInsideAListableFolderNameTheRightBrowser() }
        try await scenario("AdversarialImportersQAE2ETests.testFullDiskAccessCardForAnUnreadableChromeFileAndRecordedPrivacyPress") { try await self.partFullDiskAccessCardForAnUnreadableChromeFileAndRecordedPrivacyPress() }
    }

    /// Tiles: only installed browsers (and a deleted Arc) are offered, each with its app icon in Light and Dark, with no app installed every tile uses the drawn fallback, tiles are unique, fit their card and work under Reduce Motion, a replayed import list shows every icon, bundle identifiers are complete.
    ///
    /// Merged from: ImportersSmokeE2ETests.testEveryBrowserTileHasAnIconInLightAndDark, ImportersSmokeE2ETests.testNoAppInstalledEveryTileUsesTheDrawnFallback, ImportersSmokeE2ETests.testBundleIdentifiersAreComplete, AdversarialImportersQAE2ETests.testTilesAreUniqueFitTheirCardAndWorkUnderReduceMotion, AdversarialImportersQAE2ETests.testReplayedImportListFromTheRunningBrowserShowsEveryIcon.
    func testEveryBrowserTileHasAnIconAndFallbackAndTheBundleIdentifiersAreComplete() async throws {
        try await scenario("ImportersSmokeE2ETests.testEveryBrowserTileHasAnIconInLightAndDark") { try await self.partEveryBrowserTileHasAnIconInLightAndDark() }
        try await scenario("ImportersSmokeE2ETests.testNoAppInstalledEveryTileUsesTheDrawnFallback") { try await self.partNoAppInstalledEveryTileUsesTheDrawnFallback() }
        try await scenario("ImportersSmokeE2ETests.testBundleIdentifiersAreComplete") { try await self.partBundleIdentifiersAreComplete() }
        try await scenario("Only installed browsers with data are detected") { try await self.partOnlyInstalledBrowsersWithDataAreDetected() }
        try await scenario("Installed apps are found in the Applications folders") { try await self.partInstalledAppsScanFindsAppsByBundleIdentifier() }
        try await scenario("AdversarialImportersQAE2ETests.testTilesAreUniqueFitTheirCardAndWorkUnderReduceMotion") { try await self.partTilesAreUniqueFitTheirCardAndWorkUnderReduceMotion() }
        try await scenario("AdversarialImportersQAE2ETests.testReplayedImportListFromTheRunningBrowserShowsEveryIcon") { try await self.partReplayedImportListFromTheRunningBrowserShowsEveryIcon() }
    }

    /// Import runs: importing Zen twice (and again after a relaunch) adds nothing the second time, closing onboarding mid-import applies nothing and does not crash, a second press while an import runs is ignored.
    ///
    /// Merged from: AdversarialImportersQAE2ETests.testImportingZenTwiceAndRelaunchKeepsEverythingOnce, AdversarialImportersQAE2ETests.testClosingOnboardingMidImportAppliesNothingAndDoesNotCrash, AdversarialImportersQAE2ETests.testSecondPressWhileAnImportRunsIsIgnored.
    func testImportRunsAreIdempotentSurviveClosingOnboardingAndIgnoreASecondPress() async throws {
        try await scenario("AdversarialImportersQAE2ETests.testImportingZenTwiceAndRelaunchKeepsEverythingOnce") { try await self.partImportingZenTwiceAndRelaunchKeepsEverythingOnce() }
        try await scenario("AdversarialImportersQAE2ETests.testClosingOnboardingMidImportAppliesNothingAndDoesNotCrash") { try await self.partClosingOnboardingMidImportAppliesNothingAndDoesNotCrash() }
        try await scenario("AdversarialImportersQAE2ETests.testSecondPressWhileAnImportRunsIsIgnored") { try await self.partSecondPressWhileAnImportRunsIsIgnored() }
    }

    /// Importing again (K4, the owner's call: dedupe): Chrome twice adds nothing, reuses "From Chrome" and its folders,
    /// never doubles visit counts and puts back only a removed bookmark; Arc twice reuses its Spaces (even renamed),
    /// leaves a same-named Space of the person's own alone, restores a removed pinned tab and remakes a deleted Space. Arc's
    /// Favorites become Aere's, once each, also when Arc itself was deleted.
    func testImportingAgainSkipsWhatIsAlreadyHere() async throws {
        try await scenario("Chrome twice") { try await self.partChromeTwiceAddsNothingAndKeepsTheSameFolder() }
        try await scenario("Arc twice") { try await self.partArcTwiceReusesItsSpacesEvenRenamed() }
        try await scenario("Arc's Favorites, with Arc deleted") { try await self.partDeletedArcBringsItsFavoritesOnce() }
        try await scenario("Arc's newer pins, and Favorites past the limit") { try await self.partArcNewerPinsAndManyFavorites() }
    }

    /// (Beta 26 review) Imports never drop a real bookmark or merge folders they didn't make: fragments count
    /// (`#inbox` / `#sent`), two sibling "Work" folders stay two, identical links in one folder are both kept, a
    /// second bookmarks file gets its own folder, a person's own "From Chrome" folder is left alone, and importing
    /// the same source again (also after a relaunch, or with its folder renamed) still adds nothing.
    func testImportKeepsFragmentsSiblingFoldersAndOtherPeoplesFolders() async throws {
        try await scenario("Fragments, sibling folders, two files") { try await self.partFragmentsSiblingFoldersAndTwoFiles() }
        try await scenario("A person's own From Chrome") { try await self.partPersonsOwnFromChromeFolderIsLeftAlone() }
    }

}
