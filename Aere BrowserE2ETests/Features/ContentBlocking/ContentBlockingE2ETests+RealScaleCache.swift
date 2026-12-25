@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

extension ContentBlockingE2ETests {
    /// A cache whose shards WebKit no longer has (its rule store was cleaned, or the format changed under it) falls back
    /// to the full conversion, and the lists end up active and blocking.
    func testRealScaleStalePlanCacheFallsBackToFullConversion() async throws {
        let storageID = UUID()
        let urls = [fixtureURL("/abp/easylist.txt"), fixtureURL("/abp/easyprivacy.txt")].map(\.absoluteString)
        let args = ["-AppleInterfaceStyle", "Light", "--blocklist-urls=" + urls.joined(separator: ",")]
        _ = relaunchSession(storageID: storageID, arguments: args)
        registerLists()
        registerRealPathFixture()
        serve(list1, Self.realPathList, etag: "\"stale1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p3\"", lastModified: nil)
        try workspace.contentBlocking.setFilterListsEnabled(true)
        let firstActive = await waitForActiveLists(try services())
        XCTAssertTrue(firstActive)
        let cacheFile = FilterListManager.planCacheURL(in: try services().filterLists.directory)
        let written = await waitUntil(timeout: 20) { FileManager.default.fileExists(atPath: cacheFile.path) }
        XCTAssertTrue(written)

        // Point the cache at shards that were never compiled.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cacheFile)) as? [String: Any])
        let stale = "deadbeef0000cafe00000000"
        json["hashes"] = ((json["hashes"] as? [String]) ?? []).map { _ in stale }
        try JSONSerialization.data(withJSONObject: json).write(to: cacheFile)

        _ = relaunchSession(storageID: storageID, arguments: args)
        registerLists()
        registerRealPathFixture()
        serve(list1, Self.realPathList, etag: "\"stale1\"", lastModified: nil)
        serve(list2, Self.easyPrivacy, etag: "\"p3\"", lastModified: nil)
        let services = try services()
        let browser = try browser
        let active = await waitForActiveLists(services)
        XCTAssertTrue(active, "The full conversion replaces the bad cache (phase \(services.filterLists.phase))")
        XCTAssertEqual(services.filterLists.cachedPlansInstalled, 1)
        // Not `cachedPlansRejected`: on a busy Mac the conversion can be done before WebKit has answered for the cached
        // shards. That compile is then superseded, so nobody rejects the cache; it is replaced all the same.
        let hashes = try XCTUnwrap(services.filterLists.plan?.hashes)
        XCTAssertFalse(hashes.isEmpty)
        XCTAssertFalse(hashes.contains(stale), "The plan in force is the converted one (cache rejected \(services.filterLists.cachedPlansRejected) times)")
        XCTAssertFalse(services.filterLists.planIsCachePlaceholder)
        let (_, report) = try await rpLoad(fixtureURL("/rp/page?rp_utm=1&keep=1"), in: browser, thirdParty: .secondary)
        assertRPBlocked(report, "after the stale cache fell back")
    }
}
