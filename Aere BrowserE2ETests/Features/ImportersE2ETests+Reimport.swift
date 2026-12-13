@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13, K4: the owner's call) Importing the same browser again adds only what is missing: bookmarks dedupe by
/// address inside the same folder, folders of the same name are reused, history never doubles its visit counts, and
/// Spaces made from another browser's Spaces are reused (pinned tabs dedupe by address). The summary says what was new
/// and what was already here.
@MainActor
extension ImportersE2ETests {
    private func importOnce(_ controller: OnboardingWindowController, browser: BrowserKind? = nil,
                            in window: NSWindow) async -> String {
        if let browser { press("aere.onboarding.browser.\(browser.rawValue)", in: window) }
        press("aere.onboarding.importButton", in: window)
        return await waitForImport(controller)
    }

    private func links(under parent: UUID, in workspace: Workspace) -> [SidebarItem] {
        workspace.items.values.filter { $0.parentID == parent }.flatMap { item in
            item.kind == .folder ? links(under: item.id, in: workspace) : [item]
        }
    }

    /// (K4 play-test) The status rows never overlap or clip: a wrapped summary pushes the earlier rows down, every row is
    /// as tall as its text and the view is tall enough for all of them, in Light and Dark.
    private func assertStatusRowsFit(_ controller: OnboardingWindowController, window: NSWindow, expectWrapped: Bool,
                                     snapshot: String) {
        let panel = controller.importPanel
        panel.layoutSubtreeIfNeeded()
        let status = panel.status
        let layout = status.textLayout(width: status.bounds.width)
        if expectWrapped {
            XCTAssertGreaterThan(layout.current.height, 30, "The long summary wraps to two lines")
        }
        var previous = layout.current
        for row in layout.earlier {
            XCTAssertGreaterThanOrEqual(row.minY, previous.maxY, "rows overlap: \(previous) / \(row)")
            previous = row
        }
        XCTAssertGreaterThanOrEqual(status.bounds.height + 0.5, layout.height, "the last row is clipped")
        if let note = driver.findView(identifier: "aere.onboarding.privacyNote", in: window) {
            XCTAssertFalse(status.frame.intersects(note.frame), "status runs into the privacy line")
        } else {
            XCTFail("privacy line missing")
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            saveSnapshot(window: window, "\(snapshot)-\(appearance == .aqua ? "light" : "dark")")
        }
        window.appearance = NSAppearance(named: .aqua)
    }

    func partChromeTwiceAddsNothingAndKeepsTheSameFolder() async throws {
        let home = try makeHome { try $0.addChrome() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument],
                                              environment: ["AERE_SEARCH_URL_TEMPLATE": ""])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let space = controller.targetSpace
        // Already in Aere before the import: the notes page in "From Chrome" (written differently: upper-case host,
        // no trailing "/"), and the quokka page at the top of the pinned section (a different folder).
        workspace.importBookmarks([ImportedBookmark(title: "Notes", url: URL(string: "https://NOTES.aere.example"))],
                                  folderName: "From Chrome", into: space)
        workspace.importPinned([ImportedBookmark(title: "Quokka", url: URL(string: "https://quokka.example/facts"))],
                               into: space)

        let first = await importOnce(controller, in: window)
        XCTAssertEqual(first, "Imported 3 bookmarks and 4 history entries from Chrome. Already here: 1 bookmark.")
        let folder = try XCTUnwrap(pinnedFolder("From Chrome", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: folder.id), ["Notes", "Marsupials", "Other Bookmarks"])
        let marsupials = try XCTUnwrap(pinnedFolder("Marsupials", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: marsupials.id), ["Quokka facts", "Wombat burrows"],
                       "The same address in another folder is still imported")
        let linkCount = links(under: folder.id, in: workspace).count
        XCTAssertEqual(linkCount, 4)
        let store = try XCTUnwrap(AereAppController.shared.store)
        let quokkaVisits = await store.searchHistory(profileID: space.profileID, text: "quokka", limit: 5).first?.visitCount
        XCTAssertEqual(quokkaVisits, 9)

        let second = await importOnce(controller, in: window)
        XCTAssertEqual(second, "Nothing new to import from Chrome. Already here: 4 bookmarks and 4 history entries.")
        assertStatusRowsFit(controller, window: window, expectWrapped: true, snapshot: "importers-reimport-nothing-new")
        let folders = workspace.items.values.filter { $0.spaceID == space.id && $0.kind == .folder }
        XCTAssertEqual(folders.filter { $0.title.hasPrefix("From Chrome") }.count, 1)
        XCTAssertEqual(folders.filter { $0.title == "Marsupials" }.count, 1, "A folder of the same name is reused")
        XCTAssertEqual(links(under: folder.id, in: workspace).count, linkCount)
        let historyCount = await store.historyCount(profileID: space.profileID)
        XCTAssertEqual(historyCount, 4)
        let quokkaAgain = await store.searchHistory(profileID: space.profileID, text: "quokka", limit: 5).first?.visitCount
        XCTAssertEqual(quokkaAgain, 9, "Visit counts are never added up by a second import")

        // A bookmark removed in Aere comes back on the next import.
        let wombat = try XCTUnwrap(workspace.items.values.first { $0.parentID == marsupials.id && $0.title == "Wombat burrows" })
        workspace.remove([wombat])
        let third = await importOnce(controller, in: window)
        XCTAssertEqual(third, "Imported 1 bookmark from Chrome. Already here: 3 bookmarks and 4 history entries.")
        XCTAssertEqual(controller.importPanel.status.earlier.count, 2)
        assertStatusRowsFit(controller, window: window, expectWrapped: true, snapshot: "importers-reimport-three-rows")
        XCTAssertEqual(pinnedTitles(in: space, parent: marsupials.id), ["Quokka facts", "Wombat burrows"])
    }

    func partArcTwiceReusesItsSpacesEvenRenamed() async throws {
        let home = try makeHome { try $0.addArc() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        // A Space of the person's own with an imported Space's name is never taken over.
        let own = try workspace.createSpace(name: "Errands", theme: .paper, profileID: controller.targetSpace.profileID)

        let first = await importOnce(controller, in: window)
        XCTAssertEqual(first, "Imported 2 Spaces with 4 pinned tabs and 2 history entries from Arc.")
        let research = try XCTUnwrap(workspace.space(named: "Research"))
        let errands = try XCTUnwrap(workspace.space(named: "Errands 2"))
        XCTAssertTrue(pinnedTitles(in: own).isEmpty)
        let spaceCount = workspace.spaces.count

        // Renamed in Aere, a pinned tab removed: the next import reuses both Spaces and puts back only that tab.
        try workspace.updateSpace(research.id, name: "Study", theme: research.theme, profileID: research.profileID)
        let groceries = try XCTUnwrap(workspace.items.values.first { $0.spaceID == errands.id && $0.title == "Groceries" })
        workspace.remove([groceries])
        let second = await importOnce(controller, in: window)
        XCTAssertEqual(second, "Imported 1 pinned tab from Arc. Already here: 2 Spaces, 3 pinned tabs and 2 history entries.")
        XCTAssertEqual(workspace.spaces.count, spaceCount)
        XCTAssertEqual(research.name, "Study")
        XCTAssertEqual(pinnedTitles(in: research), ["Kangaroo Daily", "Papers"])
        let papers = try XCTUnwrap(pinnedFolder("Papers", in: research))
        XCTAssertEqual(pinnedTitles(in: research, parent: papers.id), ["Koala Paper", "Emu Paper"])
        XCTAssertEqual(pinnedTitles(in: errands), ["Groceries"])
        XCTAssertTrue(pinnedTitles(in: own).isEmpty)

        // A deleted imported Space is made again (and forgotten, so nothing points at a Space that is gone).
        try workspace.deleteSpace(errands.id)
        XCTAssertNil(workspace.importedSpaceOrigins[errands.id])
        let third = await importOnce(controller, in: window)
        XCTAssertEqual(third, "Imported 1 Space with 1 pinned tab from Arc. Already here: 1 Space, 3 pinned tabs and 2 history entries.")
        XCTAssertEqual(workspace.spaces.count, spaceCount)

        // Two same-named Spaces in one import stay two; the same address twice in one folder is added once and is
        // not "already here".
        let link = ImportedBookmark(title: "Twice", url: URL(string: "https://twice.example/"))
        let twins = workspace.mergeImportedSpaces([ImportedSpace(name: "Twin", pinned: [link, link]),
                                                   ImportedSpace(name: "Twin", pinned: [link])],
                                                  profileID: controller.targetSpace.profileID, source: "test/Default")
        XCTAssertEqual(twins.made.map(\.name), ["Twin", "Twin 2"])
        XCTAssertEqual(twins.pinned, Workspace.ImportCounts(added: 2, existing: 0))
        XCTAssertEqual(twins.pinnedInNew, 2)
    }
}
