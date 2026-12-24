@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Scenarios merged out of `ImportersSmokeE2ETests` (see the test list in `ImportersE2ETests.swift`).
@MainActor
extension ImportersE2ETests {
    func partZenSpacesFromSession() async throws {
        let data = FakeBrowserHome.mozLz4(try JSONSerialization.data(withJSONObject: FakeBrowserHome.zenSession))
        let spaces = try BrowserImportFormats.zenSpaces(data)
        XCTAssertEqual(spaces.map(\.name), ["Research", "Errands"])
        let research = spaces[0].pinned
        // The essential first (in the first Space), then the pinned link, then the pinned folder; the unpinned
        // tab, the hidden one and the tab of an unknown workspace are left out.
        XCTAssertEqual(research.map(\.title), ["Essentials", "Quoll Quarterly", "Papers", "Blank"])
        XCTAssertEqual(research[0].children.map(\.title), ["Dugong Daily"])
        XCTAssertEqual(research[2].children.map(\.title), ["Thylacine A", "Thylacine B"])
        // `about:blank` is kept by the parser and dropped later by `capped`.
        XCTAssertEqual(BrowserImporter.capped(research).map(\.title), ["Essentials", "Quoll Quarterly", "Papers"])
        // A pinned tab's home beats the page it shows.
        XCTAssertEqual(spaces[1].pinned.map(\.title), ["Home Moved"])
        XCTAssertEqual(spaces[1].pinned.first?.url?.absoluteString, "https://moved.example/")
    }

    func partMozLz4RoundTripAndHostileInput() async throws {
        // A long repetitive text forces overlapping matches and multi-byte lengths.
        let text = String(repeating: "aere zen pinned tab, ", count: 4000) + "tail"
        let packed = FakeBrowserHome.mozLz4(Data(text.utf8))
        XCTAssertLessThan(packed.count, text.utf8.count / 4)
        XCTAssertEqual(String(decoding: try BrowserImportFormats.mozLz4Decompress(packed), as: UTF8.self), text)

        func fails(_ data: Data, _ message: String) {
            XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(data), message)
        }
        fails(Data(), "empty")
        fails(Data("mozLz40".utf8), "magic only")
        fails(Data("notmozlz4data".utf8), "wrong magic")
        var truncated = packed
        truncated.removeLast(packed.count / 2)
        fails(truncated, "truncated")
        // Declared size far above the cap: refused before anything is allocated.
        var huge = Data("mozLz40".utf8) + [0, 0xFF, 0xFF, 0xFF, 0x7F] + [0x10, 0x41]
        fails(huge, "huge declared size")
        // Declared size smaller than the data: the block must not write past it.
        var small = packed
        small.replaceSubrange(8..<12, with: [4, 0, 0, 0])
        fails(small, "declared size too small")
        // A match offset of 0 / beyond the output.
        let zeroOffset = Data("mozLz40".utf8) + [0, 8, 0, 0, 0] + [0x14, 0x41, 0x00, 0x00]
        fails(zeroOffset, "zero offset")
        huge.append(0)
        // Not JSON, or JSON without spaces: the session reader throws instead of crashing.
        XCTAssertThrowsError(try BrowserImportFormats.zenSpaces(FakeBrowserHome.mozLz4(Data("[1,2]".utf8))))
        XCTAssertThrowsError(try BrowserImportFormats.zenSpaces(FakeBrowserHome.mozLz4(Data("{\"spaces\":[]}".utf8))))
        XCTAssertThrowsError(try BrowserImportFormats.zenSpaces(Data("garbage".utf8)))
    }

    func partZenSessionWithHugeTabListIsCapped() async throws {
        var tabs: [[String: Any]] = []
        for index in 0..<(BrowserImportFormats.maxZenTabs + 500) {
            tabs.append(["entries": [["url": "https://many.example/\(index)", "title": "t"]], "index": 1, "pinned": true,
                         "zenWorkspace": "{w}"])
        }
        let json = try JSONSerialization.data(withJSONObject: ["spaces": [["uuid": "{w}", "name": "Many"]], "tabs": tabs])
        let spaces = try BrowserImportFormats.zenSpaces(FakeBrowserHome.mozLz4(json))
        XCTAssertEqual(spaces.count, 1)
        XCTAssertEqual(spaces[0].pinned.count, BrowserImportFormats.maxZenTabs)
        XCTAssertEqual(BrowserImporter.capped(spaces[0].pinned).count, BrowserImporter.bookmarkLimit)
    }

    func partZenIsDetectedAndImported() async throws {
        let home = try makeHome { try $0.addZen() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.map(\.kind), [.zen])
        XCTAssertEqual(found.first?.profiles.map(\.id), ["Profiles/abcd1234.default-release"])
        settle(controller)
        XCTAssertNotNil(driver.findView(identifier: "aere.onboarding.browser.zen", in: window))
        press("aere.onboarding.browser.zen", in: window)
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 2 Spaces with 5 pinned tabs, 3 bookmarks and 2 history entries from Zen.")

        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let research = try XCTUnwrap(workspace.spaces.first { $0.name == "Research" })
        let errands = try XCTUnwrap(workspace.spaces.first { $0.name == "Errands" })
        // "From Zen" bookmarks go to the target space, Zen's own Spaces carry their pinned tabs.
        XCTAssertEqual(pinnedTitles(in: research), ["Essentials", "Quoll Quarterly", "Papers"])
        XCTAssertEqual(pinnedTitles(in: errands), ["Home Moved"])
        let papers = try XCTUnwrap(pinnedFolder("Papers", in: research))
        XCTAssertEqual(pinnedTitles(in: research, parent: papers.id), ["Thylacine A", "Thylacine B"])
        XCTAssertNotNil(pinnedFolder("From Zen", in: controller.targetSpace))
        // Imported pinned tabs are not loaded.
        XCTAssertTrue(workspace.items.values.filter { $0.spaceID == errands.id }.allSatisfy { $0.tab == nil || $0.tab?.isLoaded == false })
    }

    func partZenWithoutSessionFileImportsPlacesOnly() async throws {
        let home = try makeHome { try $0.addFirefox(support: "zen") }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        _ = await waitForDetection(controller)
        settle(controller)
        press("aere.onboarding.importButton", in: try onboardingWindow(controller))
        let status = await waitForImport(controller)
        XCTAssertEqual(status, "Imported 3 bookmarks and 2 history entries from Zen.")
    }

    func partZenWithDamagedSessionKeepsBookmarksAndHistory() async throws {
        let home = try makeHome { try $0.addZen(session: Data("mozLz40\0garbage-garbage".utf8)) }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        _ = await waitForDetection(controller)
        settle(controller)
        press("aere.onboarding.importButton", in: try onboardingWindow(controller))
        let status = await waitForImport(controller)
        // (2026-12-24) What couldn't be read is said.
        XCTAssertEqual(status, "Imported 3 bookmarks and 2 history entries from Zen. Aere couldn\u{2019}t read Zen's workspaces.")
    }

    func partEveryBrowserTileHasAnIconInLightAndDark() async throws {
        // Every browser has data in this home, but only three are installed (simulated, under channel ids only:
        // Chrome Beta, Firefox Developer Edition, Zen). Like a real Mac with leftover data folders (Sanskar's
        // 2026-12-14 report), only the installed ones are offered, each with its app's icon. Arc is the exception
        // (2026-12-24): it shut down, so it is offered from its sidebar file, with the drawn icon.
        let installed = ["com.google.Chrome.beta", "org.mozilla.firefoxdeveloperedition", "app.zen-browser.zen"]
        let home = try everyBrowserHome(installed: installed)
        let controller = try launchOnboarding(scene: "import", extraArguments: [
            home.launchArgument, "--import-installed-apps=\(installed.joined(separator: ","))"])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.map(\.kind), [.chrome, .arc, .firefox, .zen], "Only installed browsers and Arc are offered")
        settle(controller)

        XCTAssertTrue(found.allSatisfy { ($0.appURL != nil) == ($0.kind != .arc) }, "app lookup tries every bundle id")
        XCTAssertEqual(controller.importPanel.tiles.map(\.browser.kind), [.chrome, .arc, .firefox, .zen])
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            for tile in controller.importPanel.tiles {
                let kind = tile.browser.kind
                XCTAssertEqual(tile.iconSource, kind == .arc ? .fallback : .app, kind.rawValue)
                XCTAssertGreaterThan(try iconPixels(of: tile), 60, "\(kind.rawValue) tile icon is empty (\(appearance.rawValue))")
            }
            saveSnapshot(window: window, "importers-tiles-\(appearance == .aqua ? "light" : "dark")")
        }
        XCTAssertEqual(controller.artState.importSubtitle, "Bookmarks, history and open tabs from the browsers on this Mac, plus Spaces from Arc and Zen.",
                       "The subtitle only names Space browsers that are offered")
    }

    /// The rule itself, without the UI: data folders alone don't count once installed apps are required, and a
    /// browser installed but never used (no data) isn't offered either. Arc needs its sidebar file, not its app.
    func partOnlyInstalledBrowsersWithDataAreDetected() async throws {
        let home = try everyBrowserHome(installed: [])
        let appsRoot = home.root.appendingPathComponent("Applications", isDirectory: true)
        let sources = ImportSources(home: home.root, appLocator: { id in
            ["com.apple.Safari", "company.thebrowser.dia", "com.example.NotABrowser"].contains(id)
                ? appsRoot.appendingPathComponent("\(id).app") : nil
        }, requiresInstalledApp: true)
        XCTAssertEqual(BrowserImporter.detect(sources).map(\.kind), [.safari, .arc, .dia])
        var nothingInstalled = sources
        nothingInstalled.appLocator = { _ in nil }
        XCTAssertEqual(BrowserImporter.detect(nothingInstalled).map(\.kind), [.arc], "Leftover data folders alone are not offered")
        var noRequirement = nothingInstalled
        noRequirement.requiresInstalledApp = false
        XCTAssertEqual(BrowserImporter.detect(noRequirement).count, BrowserKind.allCases.count)
        // A folder another app made for Arc (a password manager's helper) has no sidebar file.
        let arcSidebar = home.root.appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")
        try FileManager.default.removeItem(at: arcSidebar)
        XCTAssertTrue(BrowserImporter.detect(nothingInstalled).isEmpty)
        try FileManager.default.createDirectory(at: arcSidebar, withIntermediateDirectories: true)
        XCTAssertTrue(BrowserImporter.detect(nothingInstalled).isEmpty, "a folder of that name")
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("aere-empty-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: empty) }
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let installedNoData = ImportSources(home: empty, appLocator: { _ in URL(fileURLWithPath: "/Applications/X.app") },
                                            requiresInstalledApp: true)
        XCTAssertTrue(BrowserImporter.detect(installedNoData).isEmpty, "Installed but never used: nothing to import")
    }

    func partInstalledAppsScanFindsAppsByBundleIdentifier() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-apps-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func makeApp(_ path: String, id: String) throws {
            let contents = root.appendingPathComponent(path).appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try (["CFBundleIdentifier": id] as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
        }
        try makeApp("Arc.app", id: "company.thebrowser.Browser")
        try makeApp("Vendor/Brave Browser.app", id: "com.brave.Browser")
        try makeApp("A/B/Too Deep.app", id: "com.example.deep")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Broken.app"), withIntermediateDirectories: true)
        let found = InstalledApps.scan([root, root.appendingPathComponent("missing")])
        XCTAssertEqual(found["company.thebrowser.Browser"]?.lastPathComponent, "Arc.app")
        XCTAssertEqual(found["com.brave.Browser"]?.lastPathComponent, "Brave Browser.app")
        XCTAssertNil(found["com.example.deep"], "Only one folder level below Applications")
        XCTAssertEqual(found.count, 2)
        XCTAssertNil(InstalledApps.usable(nil))
        XCTAssertNil(InstalledApps.usable(root.appendingPathComponent("Gone.app")), "a stale Launch Services entry")
        XCTAssertNotNil(InstalledApps.usable(root.appendingPathComponent("Arc.app")))
        let trash = root.appendingPathComponent(".Trash/Old.app", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        XCTAssertNil(InstalledApps.usable(trash), "an app in the Trash is not installed")
        // (IMP-1) Only a read-only volume (a mounted disk image) is an installer; an app drive is installed.
        let arc = root.appendingPathComponent("Arc.app")
        XCTAssertNotNil(InstalledApps.usable(arc, isReadOnlyVolume: { _ in false }), "on a read-write drive")
        XCTAssertNil(InstalledApps.usable(arc, isReadOnlyVolume: { _ in true }), "on a mounted disk image")
        XCTAssertEqual(AgentConnectPlacement.volumeRoot("/Volumes/Apps/Applications/Google Chrome.app"), "/Volumes/Apps")
        XCTAssertFalse(InstalledApps.isOnReadOnlyVolume(arc.path), "not under /Volumes")
    }

    func partNoAppInstalledEveryTileUsesTheDrawnFallback() async throws {
        let home = try everyBrowserHome(installed: [])
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.count, BrowserKind.allCases.count)
        settle(controller)
        XCTAssertTrue(found.allSatisfy { $0.appURL == nil })
        XCTAssertEqual(controller.importPanel.tiles.count, BrowserKind.allCases.count)
        for tile in controller.importPanel.tiles {
            XCTAssertEqual(tile.iconSource, .fallback, tile.browser.kind.rawValue)
            XCTAssertGreaterThan(try iconPixels(of: tile), 60, "\(tile.browser.kind.rawValue) fallback icon is empty")
        }
        // Tiles don't overlap and all stay inside the panel.
        let frames = controller.importPanel.tiles.map(\.frame)
        for (index, frame) in frames.enumerated() {
            XCTAssertTrue(controller.importPanel.bounds.contains(frame), "tile \(index) outside the panel")
            for other in frames[(index + 1)...] { XCTAssertFalse(frame.insetBy(dx: 2, dy: 2).intersects(other)) }
        }
        saveSnapshot(window: window, "importers-tiles-fallback-light")
        window.appearance = NSAppearance(named: .darkAqua)
        window.layoutIfNeeded()
        saveSnapshot(window: window, "importers-tiles-fallback-dark")
    }

    /// A data folder macOS refuses to list (Chrome / Brave / Edge without Full Disk Access) is a permission
    /// answer, not "nothing found" (#522). A folder with its permissions removed stands in for TCC.
    func partUnreadableBrowserFolderReportsPermissionNotEmpty() async throws {
        let home = try makeHome { try $0.addMalformedBrave() }
        let folder = home.root.appendingPathComponent(BrowserKind.brave.dataPath, isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let detected = BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil }))
        let brave = try XCTUnwrap(detected.first { $0.kind == .brave })
        XCTAssertThrowsError(try BrowserImporter.load(brave)) { error in
            guard case BrowserImportError.permissionDenied(let kind) = error else { return XCTFail("wrong error: \(error)") }
            XCTAssertEqual(kind, .brave)
        }
    }

    func partBundleIdentifiersAreComplete() async throws {
        for kind in BrowserKind.allCases {
            XCTAssertFalse(kind.bundleIdentifiers.isEmpty, kind.rawValue)
            XCTAssertEqual(kind.bundleIdentifier, kind.bundleIdentifiers[0])
            XCTAssertEqual(Set(kind.bundleIdentifiers).count, kind.bundleIdentifiers.count, kind.rawValue)
        }
        XCTAssertEqual(BrowserKind.zen.bundleIdentifier, "app.zen-browser.zen")
        XCTAssertEqual(BrowserKind.arc.bundleIdentifier, "company.thebrowser.Browser")
        // The locator is asked in order; the first hit wins.
        var asked: [String] = []
        let url = BrowserImporter.locateApp(.chrome) { id in
            asked.append(id)
            return id == "com.google.Chrome.canary" ? URL(fileURLWithPath: "/tmp/x.app") : nil
        }
        XCTAssertEqual(url?.path, "/tmp/x.app")
        XCTAssertEqual(asked, ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"])
        XCTAssertNil(BrowserImporter.locateApp(.edge) { _ in nil })
    }

}
