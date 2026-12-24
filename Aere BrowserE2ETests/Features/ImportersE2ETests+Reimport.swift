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
        // (Beta 26 review) "From Chrome" is reused because an earlier import of the same Chrome profile made it.
        workspace.importBookmarks([ImportedBookmark(title: "Notes", url: URL(string: "https://NOTES.aere.example"))],
                                  folderName: "From Chrome", source: "chrome/Default", into: space)
        workspace.importPinned([ImportedBookmark(title: "Quokka", url: URL(string: "https://quokka.example/facts"))],
                               into: space)

        let first = await importOnce(controller, in: window)
        XCTAssertEqual(first, "Imported 3 bookmarks and 5 history entries from Chrome. Already here: 1 bookmark. Left in Chrome: 1 bookmark that isn't a web page.")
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
        XCTAssertEqual(second, "Nothing new to import from Chrome. Already here: 4 bookmarks and 5 history entries. Left in Chrome: 1 bookmark that isn't a web page.")
        assertStatusRowsFit(controller, window: window, expectWrapped: true, snapshot: "importers-reimport-nothing-new")
        let folders = workspace.items.values.filter { $0.spaceID == space.id && $0.kind == .folder }
        XCTAssertEqual(folders.filter { $0.title.hasPrefix("From Chrome") }.count, 1)
        XCTAssertEqual(folders.filter { $0.title == "Marsupials" }.count, 1, "A folder of the same name is reused")
        XCTAssertEqual(links(under: folder.id, in: workspace).count, linkCount)
        let historyCount = await store.historyCount(profileID: space.profileID)
        XCTAssertEqual(historyCount, 5)
        let quokkaAgain = await store.searchHistory(profileID: space.profileID, text: "quokka", limit: 5).first?.visitCount
        XCTAssertEqual(quokkaAgain, 9, "Visit counts are never added up by a second import")

        // A bookmark removed in Aere comes back on the next import.
        let wombat = try XCTUnwrap(workspace.items.values.first { $0.parentID == marsupials.id && $0.title == "Wombat burrows" })
        workspace.remove([wombat])
        let third = await importOnce(controller, in: window)
        XCTAssertEqual(third, "Imported 1 bookmark from Chrome. Already here: 3 bookmarks and 5 history entries. Left in Chrome: 1 bookmark that isn't a web page.")
        XCTAssertEqual(controller.importPanel.status.earlier.count, 2)
        assertStatusRowsFit(controller, window: window, expectWrapped: true, snapshot: "importers-reimport-three-rows")
        XCTAssertEqual(pinnedTitles(in: space, parent: marsupials.id), ["Quokka facts", "Wombat burrows"])
    }

    /// (Arc import 2026-12-24) Only Chrome is installed: Arc is offered from what it left behind. Its Favorites go after
    /// the person's own, an address once, a folder's links one by one; importing again adds only a removed one.
    func partDeletedArcBringsItsFavoritesOnce() async throws {
        let home = try makeHome {
            try $0.addChrome()
            try $0.addArc(favorites: true)
            try self.makeFolder("Applications/com.google.Chrome.app", in: $0)
        }
        let controller = try launchOnboarding(scene: "import", extraArguments: [
            home.launchArgument, "--import-installed-apps=com.google.Chrome"])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.map(\.kind), [.chrome, .arc])
        XCTAssertNil(found.last?.appURL)
        settle(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let profileID = controller.targetSpace.profileID
        func favorites() -> [String] { workspace.favorites(for: profileID).map(\.title) }
        let own = ImportedBookmark(title: "Mine", url: URL(string: "https://BILBY.example/week/"))
        XCTAssertEqual(workspace.importFavorites([own], profileID: profileID).added, 1)

        let first = await importOnce(controller, browser: .arc, in: window)
        XCTAssertEqual(first, "Imported 2 Spaces with 4 pinned tabs, 3 favorites and 2 history entries from Arc. Already here: 1 favorite.")
        XCTAssertEqual(favorites(), ["Mine", "Wallaby Mail", "Lyrebird", "Numbat"])
        XCTAssertTrue(workspace.favorites(for: profileID).allSatisfy { $0.tab?.isLoaded != true }, "nothing loads")
        // A tab renamed in Arc keeps that name when its page says something else; the others show their page's title.
        let pins = workspace.items.values.filter { $0.section == .pinned && $0.kind == .tab }
        let koala = try XCTUnwrap(pins.first { $0.title == "Koala Paper" }), emu = try XCTUnwrap(pins.first { $0.title == "Emu Paper" })
        for item in [koala, emu] { try XCTUnwrap(workspace.tab(for: item)).state.title = "The page's title" }
        XCTAssertEqual([koala, emu].map(\.displayTitle), ["Koala Paper", "The page's title"])
        let root = try XCTUnwrap(TabTitleCenter.center(for: workspace).storageRoot)
        XCTAssertEqual(TabTitleFile.read(root: root, profile: profileID).mapValues(\.title), [koala.id: "Koala Paper"], "saved before any window opens")

        workspace.remove(workspace.favorites(for: profileID).filter { $0.title == "Lyrebird" })
        let second = await importOnce(controller, browser: .arc, in: window)
        XCTAssertEqual(second, "Imported 1 favorite from Arc. Already here: 2 Spaces, 4 pinned tabs, 3 favorites and 2 history entries.")
        XCTAssertEqual(favorites(), ["Mine", "Wallaby Mail", "Numbat", "Lyrebird"])
        assertStatusRowsFit(controller, window: window, expectWrapped: true, snapshot: "importers-arc-favorites")

        // They are tiles above every Space once the browser opens.
        controller.skip()
        let browser = try await completeExit(controller)
        let browserWindow = try XCTUnwrap(browser.window)
        browserWindow.layoutIfNeeded()
        XCTAssertEqual(browser.rootView.sidebar.favoritesGrid.tiles.count, 4)
        saveSnapshot(window: browserWindow, "importers-arc-favorites-sidebar")
    }

    /// (Arc import 2026-12-24) `newContainerIDs` names a Space's pins too, and wins; `containerIDs` counts when what it
    /// names isn't there. Favorites past the limit are in a folder of the first Space.
    func partArcNewerPinsAndManyFavorites() async throws {
        func tab(_ name: String) -> [Any] {
            [name, ["id": name, "data": ["tab": ["savedURL": "https://\(name).example/", "savedTitle": name]]]]
        }
        func container(_ id: String, _ children: [String]) -> [Any] { [id, ["id": id, "childrenIds": children]] }
        let many = (0..<30).map { "fav\($0)" }
        let unpinned: [String: Any] = ["unpinned": ["_0": ["shared": [String: Any]()]]], pinned = ["pinned": [String: Any]()]
        let spaces: [Any] = [
            "s1", ["id": "s1", "title": "Only new", "newContainerIDs": [unpinned, "today", pinned, "new"]],
            "s2", ["id": "s2", "title": "Both", "containerIDs": ["pinned", "old", "unpinned", "today"],
                   "newContainerIDs": [pinned, "new", unpinned, "today"]],
            "s3", ["id": "s3", "title": "New one gone", "containerIDs": ["unpinned", "today", "pinned", "old"],
                   "newContainerIDs": [pinned, "missing"]],
        ]
        var items: [Any] = container("new", ["emu"]) + container("old", ["koala"])
        items += container("today", ["dingo"]) + container("top", many)
        for name in ["emu", "koala", "dingo"] + many { items += tab(name) }
        let content: [String: Any] = ["spaces": spaces, "items": items, "topAppsContainerIDs": [["default": true], "top"] as [Any]]
        let home = try makeHome { home in
            try self.makeFolder("Library/Application Support/Arc", in: home)
            let file = home.root.appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")
            try JSONSerialization.data(withJSONObject: ["sidebar": ["containers": [content]]]).write(to: file)
        }
        let arc = try XCTUnwrap(BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil })).first)
        let payload = try BrowserImporter.load(arc)
        XCTAssertEqual(payload.spaces.map { $0.pinned.map(\.title) }, [["emu", "More Favorites"], ["emu"], ["koala"]])
        XCTAssertEqual(payload.favorites.map(\.title), Array(many.prefix(24)))
        XCTAssertEqual(payload.spaces[0].pinned.last?.children.map(\.title), Array(many.suffix(6)))

        // A damaged file: folders that are inside themselves and each other end, and what they hold is there once.
        let loopSpaces: [Any] = ["s", ["id": "s", "title": "Loop", "newContainerIDs": [pinned, "pins"]]]
        var loopItems: [Any] = container("pins", ["f"]) + tab("emu") + tab("koala")
        loopItems += ["f", ["id": "f", "title": "F", "childrenIds": ["g", "g", "f", "emu"]]] as [Any]
        loopItems += ["g", ["id": "g", "title": "G", "childrenIds": ["f", "g", "f", "koala"]]] as [Any]
        let loops: [String: Any] = ["spaces": loopSpaces, "items": loopItems]
        func read(_ content: [String: Any]) throws -> (spaces: [ImportedSpace], favorites: [ImportedBookmark]) {
            try BrowserImportFormats.arcSidebar(JSONSerialization.data(withJSONObject: ["sidebar": ["containers": [content]]]))
        }
        let folder = try XCTUnwrap(try read(loops).spaces.first?.pinned.first)
        XCTAssertEqual(folder.children.map(\.title), ["G", "emu"])
        XCTAssertEqual(folder.children.first?.children.map(\.title), ["koala"])

        // Favorites come without any Space too.
        let alone: [String: Any] = ["items": container("top", ["emu"]) + tab("emu"), "topAppsContainerIDs": [["default": true], "top"] as [Any]]
        XCTAssertEqual(try read(alone).favorites.map(\.title), ["emu"])
        let nothing: [String: Any] = ["items": [Any](), "topAppsContainerIDs": [["default": true], "gone"] as [Any]]
        XCTAssertThrowsError(try read(nothing), "a file nothing could be made of is said to be unreadable")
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

        // Two same-named Spaces in one import stay two. (Beta 26 review) An import only dedupes against what was here
        // before it started: the same address twice in one source folder is two pinned tabs, none "already here".
        let link = ImportedBookmark(title: "Twice", url: URL(string: "https://twice.example/"))
        let twins = workspace.mergeImportedSpaces([ImportedSpace(name: "Twin", pinned: [link, link]),
                                                   ImportedSpace(name: "Twin", pinned: [link])],
                                                  profileID: controller.targetSpace.profileID, source: "test/Default")
        XCTAssertEqual(twins.made.map(\.name), ["Twin", "Twin 2"])
        XCTAssertEqual(twins.pinned, Workspace.ImportCounts(added: 3, existing: 0))
        XCTAssertEqual(twins.pinnedInNew, 3)
        // Importing them again adds nothing, and each "Twin" goes back into its own Space (never both into the first).
        let twinsAgain = workspace.mergeImportedSpaces([ImportedSpace(name: "Twin", pinned: [link, link]),
                                                        ImportedSpace(name: "Twin", pinned: [link])],
                                                       profileID: controller.targetSpace.profileID, source: "test/Default")
        XCTAssertTrue(twinsAgain.made.isEmpty)
        XCTAssertEqual(twinsAgain.reused.map(\.name), ["Twin", "Twin 2"])
        XCTAssertEqual(twinsAgain.pinned, Workspace.ImportCounts(added: 0, existing: 3))
        let twin = try XCTUnwrap(workspace.space(named: "Twin"))
        let twin2 = try XCTUnwrap(workspace.space(named: "Twin 2"))
        XCTAssertEqual(pinnedTitles(in: twin), ["Twice", "Twice"])
        XCTAssertEqual(pinnedTitles(in: twin2), ["Twice"])
    }

    // MARK: Beta 26 review: an import never drops a real bookmark or merges folders it didn't make

    /// A real click (mouse down + up through the window) in the middle of the control `identifier`.
    private func clickControl(_ identifier: String, in window: NSWindow) throws {
        window.layoutIfNeeded()
        let view = try XCTUnwrap(driver.findView(identifier: identifier, in: window), "no \(identifier)")
        driver.clickInWindow(at: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), in: window)
    }

    private func importFile(_ file: URL, _ controller: OnboardingWindowController, in window: NSWindow) async throws -> String {
        controller.importFileResponder = { answer in answer(file) }
        try clickControl("aere.onboarding.importFileButton", in: window)
        return await waitForImport(controller)
    }

    private func writeBookmarks(_ name: String, in home: FakeBrowserHome, body: String) throws -> URL {
        let url = home.root.appendingPathComponent(name)
        try Data("""
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
            <TITLE>Bookmarks</TITLE>
            <H1>Bookmarks</H1>
            <DL><p>
            \(body)
            </DL><p>
            """.utf8).write(to: url)
        return url
    }

    /// Folders directly under `parent` (nil: the top of the pinned section) in sidebar order.
    private func folders(in space: Space, parent: UUID?, in workspace: Workspace) -> [SidebarItem] {
        workspace.items.values.filter { $0.spaceID == space.id && $0.section == .pinned && $0.parentID == parent && $0.kind == .folder }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private func urls(in folder: SidebarItem, of space: Space, in workspace: Workspace) -> [String] {
        workspace.items.values.filter { $0.spaceID == space.id && $0.parentID == folder.id && $0.kind == .tab }
            .sorted { $0.sortOrder < $1.sortOrder }.compactMap { $0.url?.absoluteString }
    }

    /// Fragments are part of the address (mail tabs, app routes), sibling folders of the same name stay two, the same
    /// link twice in one folder is kept twice; importing the same file again adds nothing (also after a relaunch), and
    /// a different file never merges into the first file's folder.
    func partFragmentsSiblingFoldersAndTwoFiles() async throws {
        let home = try makeHome { _ in }
        let first = try writeBookmarks("work-bookmarks.html", in: home, body: """
            <DT><H3>Work</H3>
            <DL><p>
                <DT><A HREF="https://mail.example/mail/u/0/#inbox">Inbox</A>
                <DT><A HREF="https://mail.example/mail/u/0/#sent">Sent</A>
            </DL><p>
            <DT><H3>Work</H3>
            <DL><p>
                <DT><A HREF="https://mail.example/mail/u/0/#inbox">Inbox</A>
                <DT><A HREF="https://app.example/#/a">Board A</A>
                <DT><A HREF="https://app.example/#/b">Board B</A>
            </DL><p>
            <DT><A HREF="https://twice.example/">Twice</A>
            <DT><A HREF="https://twice.example/">Twice</A>
            """)
        let storage = UUID()
        let controller = try launchOnboarding(storageID: storage, scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let space = controller.targetSpace

        let status = try await importFile(first, controller, in: window)
        XCTAssertEqual(status, "Imported 7 bookmarks from work-bookmarks.html.", "nothing is dropped on a first import")
        let top = try XCTUnwrap(pinnedFolder("Imported Bookmarks", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: top.id), ["Work", "Work", "Twice", "Twice"])
        let works = folders(in: space, parent: top.id, in: workspace)
        XCTAssertEqual(works.count, 2, "two source folders called Work stay two")
        XCTAssertEqual(urls(in: works[0], of: space, in: workspace),
                       ["https://mail.example/mail/u/0/#inbox", "https://mail.example/mail/u/0/#sent"])
        XCTAssertEqual(urls(in: works[1], of: space, in: workspace),
                       ["https://mail.example/mail/u/0/#inbox", "https://app.example/#/a", "https://app.example/#/b"])
        let pinnedCount = workspace.items.values.filter { $0.spaceID == space.id && $0.section == .pinned }.count

        // The same file again: nothing new, and the same folders.
        let again = try await importFile(first, controller, in: window)
        XCTAssertEqual(again, "Nothing new to import from work-bookmarks.html. Already here: 7 bookmarks.")
        XCTAssertEqual(workspace.items.values.filter { $0.spaceID == space.id && $0.section == .pinned }.count, pinnedCount)

        // One of the two identical links removed: the next import puts back exactly one.
        let twice = try XCTUnwrap(workspace.items.values.first { $0.parentID == top.id && $0.title == "Twice" })
        workspace.remove([twice])
        let restored = try await importFile(first, controller, in: window)
        XCTAssertEqual(restored, "Imported 1 bookmark from work-bookmarks.html. Already here: 6 bookmarks.")
        XCTAssertEqual(pinnedTitles(in: space, parent: top.id), ["Work", "Work", "Twice", "Twice"])
        controller.shutDown()

        // Which folders the file made survives a relaunch.
        relaunchSession(storageID: storage, arguments: ["--skip-onboarding"])
        let reopened = try launchOnboarding(storageID: storage, scene: "import", extraArguments: [home.launchArgument])
        let reopenedWindow = try onboardingWindow(reopened)
        _ = await waitForDetection(reopened)
        settle(reopened)
        let after = try XCTUnwrap(AereAppController.shared.workspace)
        let afterSpace = reopened.targetSpace
        let afterRelaunch = try await importFile(first, reopened, in: reopenedWindow)
        XCTAssertEqual(afterRelaunch, "Nothing new to import from work-bookmarks.html. Already here: 7 bookmarks.")
        XCTAssertEqual(folders(in: afterSpace, parent: nil, in: after).map(\.title), ["Imported Bookmarks"])

        // Another file with a "Work" folder and the same inbox link: its own folder, everything in it new.
        let second = try writeBookmarks("other-bookmarks.html", in: home, body: """
            <DT><H3>Work</H3>
            <DL><p>
                <DT><A HREF="https://mail.example/mail/u/0/#inbox">Inbox</A>
            </DL><p>
            """)
        let other = try await importFile(second, reopened, in: reopenedWindow)
        XCTAssertEqual(other, "Imported 1 bookmark from other-bookmarks.html.")
        XCTAssertEqual(folders(in: afterSpace, parent: nil, in: after).map(\.title), ["Imported Bookmarks", "Imported Bookmarks 2"])
        let otherTop = try XCTUnwrap(pinnedFolder("Imported Bookmarks 2", in: afterSpace))
        XCTAssertEqual(pinnedTitles(in: afterSpace, parent: otherTop.id), ["Work"])
        let firstTop = try XCTUnwrap(pinnedFolder("Imported Bookmarks", in: afterSpace))
        XCTAssertEqual(pinnedTitles(in: afterSpace, parent: firstTop.id), ["Work", "Work", "Twice", "Twice"])
        reopened.shutDown()
    }

    /// A folder the person made called "From Chrome" (and the link in it) is never imported into: the import makes
    /// "From Chrome 2", imports everything, and importing again reuses "From Chrome 2" even after it is renamed.
    func partPersonsOwnFromChromeFolderIsLeftAlone() async throws {
        let home = try makeHome { try $0.addChrome() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument],
                                              environment: ["AERE_SEARCH_URL_TEMPLATE": ""])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let space = controller.targetSpace
        let own = workspace.newFolder(in: space, name: "From Chrome")
        workspace.importPinned([ImportedBookmark(title: "My notes", url: URL(string: "https://notes.aere.example/"))],
                               into: space)
        let notes = try XCTUnwrap(workspace.items.values.first { $0.spaceID == space.id && $0.title == "My notes" })
        workspace.move(notes.id, to: .pinned, parentID: own.id, index: nil, in: space)
        XCTAssertEqual(pinnedTitles(in: space, parent: own.id), ["My notes"])

        try clickControl("aere.onboarding.importButton", in: window)
        let first = await waitForImport(controller)
        XCTAssertEqual(first, "Imported 4 bookmarks and 5 history entries from Chrome. Left in Chrome: 1 bookmark that isn't a web page.")
        XCTAssertEqual(pinnedTitles(in: space, parent: own.id), ["My notes"], "the person's folder is left alone")
        let imported = try XCTUnwrap(pinnedFolder("From Chrome 2", in: space))
        XCTAssertEqual(pinnedTitles(in: space, parent: imported.id), ["Aere Field Notes", "Marsupials", "Other Bookmarks"])

        // Renamed by the person, still Chrome's: importing again finds it.
        try workspace.renameFolder(imported.id, to: "Old Chrome")
        try clickControl("aere.onboarding.importButton", in: window)
        let second = await waitForImport(controller)
        XCTAssertEqual(second, "Nothing new to import from Chrome. Already here: 4 bookmarks and 5 history entries. Left in Chrome: 1 bookmark that isn't a web page.")
        XCTAssertEqual(folders(in: space, parent: nil, in: workspace).map(\.title), ["From Chrome", "Old Chrome"])
        XCTAssertEqual(pinnedTitles(in: space, parent: own.id), ["My notes"])
    }
}
