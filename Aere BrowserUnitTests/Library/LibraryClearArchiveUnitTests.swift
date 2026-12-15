@testable import Aere_Browser
import Foundation
import XCTest

/// (LIB-1) Library ▸ History's "Clear put-away tabs" clears only tabs: put-away Notes and Sketchbooks stay.
@MainActor
final class LibraryClearArchiveUnitTests: AereUnitTestCase {
    func testClearingTabsKeepsPutAwayNotesAndSketchbooks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clear-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (store, snapshot) = try await AereStore.open(at: folder.appendingPathComponent("a.sqlite"))
        defer { store.close() }
        let profile = try XCTUnwrap(snapshot.profiles.first?.id)
        func putAway(_ kind: String, _ title: String) -> UUID {
            let id = UUID()
            store.archive(ArchivedTabRecord(id: id, profileID: profile, spaceID: nil, url: kind == "tab" ? "https://example.com/" : nil,
                                            title: title, interactionState: nil, archivedAt: Date(), lastActiveAt: Date(), kind: kind))
            return id
        }
        _ = putAway("tab", "A tab")
        let note = putAway("note", "A note")
        let easel = putAway("easel", "A Sketchbook")

        store.clearArchive(profileID: profile, kinds: ["tab"])
        let left = await store.archivedTabs(profileID: profile)
        XCTAssertEqual(Set(left.map(\.id)), [note, easel], "only the tab went")

        store.clearArchive(profileID: profile)
        let none = await store.archivedTabs(profileID: profile)
        XCTAssertEqual(none, [], "with no kinds, everything goes (as before)")
    }
}
