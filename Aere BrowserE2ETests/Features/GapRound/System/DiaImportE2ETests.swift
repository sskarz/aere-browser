@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-10 system round, Dia import) Dia is Chromium-based: bookmarks / history / search engine come from the
/// Chromium readers (`~/Library/Application Support/Dia/User Data/<profile>`), its open tabs from its own
/// `StorableProfileContainers.json`. Fixture homes only (under /tmp); the real Dia data is read by the opt-in
/// `RealBrowserImportE2ETests.testRealDiaImportsFromReadOnlyCopy`.
@MainActor
final class DiaImportE2ETests: AereE2ETestCase {
    private var homes: [FakeBrowserHome] = []

    override func tearDownWithError() throws {
        homes.forEach { $0.remove() }
        homes = []
        try super.tearDownWithError()
    }

    private func makeHome(_ build: (FakeBrowserHome) throws -> Void) throws -> FakeBrowserHome {
        let home = try FakeBrowserHome.make()
        homes.append(home)
        try build(home)
        return home
    }

    private func detect(_ home: FakeBrowserHome) -> DetectedBrowser? {
        BrowserImporter.detect(ImportSources(home: home.root, appLocator: { _ in nil })).first { $0.kind == .dia }
    }

    // MARK: Pure format

    /// Dia's tab file: web tabs only, each address once, wrong shapes skipped, caps held.
    func testDiaTabFileKeepsWebTabsOnceAndSurvivesHostileShapes() throws {
        func tab(_ url: Any, title: Any = "T") -> [String: Any] {
            ["id": "x", "contents": [["id": "c", "variant": ["webContent": ["_0": ["title": title, "url": url]]]]]]
        }
        let json: [String: Any] = ["version": "3", "containers": [
            ["id": [:], "tabs": [
                tab("https://one.example/"), tab("https://one.example/", title: "again"), tab("javascript:alert(1)"),
                tab("file:///etc/passwd"), tab(42), tab("https://two.example/", title: ["not", "a string"]),
                tab(String(repeating: "https://x.example/", count: 1_000)),
                ["id": "no-contents"], ["contents": "wrong"], ["contents": [["variant": ["other": [:]]]]],
                ["contents": [["variant": ["webContent": ["_0": "string"]]]]],
            ]],
            "not a container", ["tabs": "wrong"],
        ]]
        let tabs = try BrowserImportFormats.diaOpenTabs(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(tabs.map(\.url?.absoluteString), ["https://one.example/", "https://two.example/"])
        XCTAssertEqual(tabs[0].title, "T")
        XCTAssertEqual(tabs[1].title, "two.example", "A title that isn't text falls back to the host")

        XCTAssertThrowsError(try BrowserImportFormats.diaOpenTabs(Data("not json".utf8)))
        XCTAssertThrowsError(try BrowserImportFormats.diaOpenTabs(Data("[1, 2]".utf8)))
        // 70 containers of 2,500 tabs: only the first 64 containers and 2,000 tabs of each are read.
        let many = (0..<2_500).map { tab("https://many.example/\($0)") }
        let big: [String: Any] = ["containers": Array(repeating: ["tabs": many], count: 70)]
        let capped = try BrowserImportFormats.diaOpenTabs(JSONSerialization.data(withJSONObject: big))
        XCTAssertEqual(capped.count, 2_000, "One container's 2,000 tabs (the rest repeat and are deduplicated)")
        XCTAssertTrue(capped.allSatisfy { $0.title.count <= 200 })
    }

    // MARK: The importer on a fixture home

    /// A user with Dia: detected with its profile, bookmarks + history + search engine from the Chromium files, the
    /// open tabs as one Space; a damaged tab file keeps everything else; no tab file at all is normal.
    func testDiaIsDetectedAndImportsChromiumDataPlusOpenTabs() throws {
        let home = try makeHome { try $0.addDia() }
        let dia = try XCTUnwrap(detect(home))
        XCTAssertEqual(dia.profiles.map(\.id), ["Default"])
        XCTAssertEqual(dia.kind.displayName, "Dia")
        XCTAssertEqual(dia.kind.bundleIdentifiers.first, "company.thebrowser.dia")

        let payload = try BrowserImporter.load(dia)
        XCTAssertEqual(payload.source, "Dia")
        XCTAssertEqual(payload.bookmarkCount, 4, "Chrome fixture: a bar link, two in a folder (a javascript: one dropped), one in Other")
        XCTAssertEqual(payload.history.map(\.url.absoluteString).sorted(),
                       ["https://ancient.example/", "https://bandicoot.example/guide", "https://numbat.example/",
                        "https://quokka.example/facts", "https://wombat.example/burrows"],
                       "History: hidden and non-web entries stay behind; old pages come over (no age limit)")
        XCTAssertEqual(payload.historyLeftOut, 0)
        XCTAssertEqual(payload.nonWebBookmarksLeftOut, 1, "the javascript: bookmark is counted, so the summary can say so")
        XCTAssertEqual(payload.spaces.map(\.name), ["Dia tabs"])
        XCTAssertEqual(payload.spaces.first?.pinned.compactMap(\.url?.absoluteString),
                       ["https://dia-one.example/", "https://dia-two.example/"])
        XCTAssertEqual(payload.searchEngine, .duckDuckGo)
        XCTAssertTrue(payload.problems.isEmpty)

        // Damaged tab file: the Chromium data still comes over, with a problem note.
        try Data("{ torn".utf8).write(to: home.root.appendingPathComponent("Library/Application Support/Dia/StorableProfileContainers.json"))
        let damaged = try BrowserImporter.load(dia)
        XCTAssertEqual(damaged.bookmarkCount, 4)
        XCTAssertTrue(damaged.spaces.isEmpty)
        XCTAssertEqual(damaged.problems, ["Dia's open tabs"])

        // No tab file: nothing to complain about.
        try FileManager.default.removeItem(at: home.root.appendingPathComponent("Library/Application Support/Dia/StorableProfileContainers.json"))
        let plain = try BrowserImporter.load(dia)
        XCTAssertEqual(plain.bookmarkCount, 4)
        XCTAssertTrue(plain.problems.isEmpty && plain.spaces.isEmpty)
    }

    /// Only Dia's own file present (no profile data): the open tabs alone are enough; an empty Dia is "nothing found".
    func testDiaWithOnlyItsTabFileAndAnEmptyDia() throws {
        let tabsOnly = try makeHome { try $0.addDia(chromiumProfile: false) }
        let payload = try BrowserImporter.load(try XCTUnwrap(detect(tabsOnly)))
        XCTAssertEqual(payload.pinnedCount, 2)
        XCTAssertEqual(payload.bookmarkCount, 0)

        let empty = try makeHome { try $0.addDia(chromiumProfile: false, tabs: false) }
        XCTAssertThrowsError(try BrowserImporter.load(try XCTUnwrap(detect(empty)))) { error in
            XCTAssertEqual(error as? BrowserImportError, .nothingFound("Dia"))
        }
    }

    // MARK: The onboarding path, as a user does it

    /// User story: a new user whose old browser was Dia. Onboarding's import step lists Dia (its icon from the app when
    /// it is installed, else a drawn one), they pick it, press Import, and find their bookmarks in "From Dia", their
    /// open tabs pinned in a Space named "Dia tabs", their history searchable. Pressing Import again merges history by address and keeps Space names unique.
    func testUserPicksDiaInOnboardingAndImports() async throws {
        let home = try makeHome { try $0.addDia() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument,
                                                                              "--import-installed-apps=company.thebrowser.dia"])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.map(\.kind), [.dia])
        settle(controller)
        let tile = try XCTUnwrap(controller.importPanel.tiles.first { $0.browser.kind == .dia })
        XCTAssertEqual(tile.iconSource, .app, "Dia's app icon is found under its bundle identifier")
        XCTAssertNotNil(driver.findView(identifier: "aere.onboarding.browser.dia", in: window))

        press("aere.onboarding.browser.dia", in: window)
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertTrue(status.hasPrefix("Imported 1 Space with 2 pinned tabs, 4 bookmarks and 5 history entries from Dia"), status)

        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let space = try XCTUnwrap(workspace.spaces.first { $0.name == "Dia tabs" })
        XCTAssertEqual(pinnedTitles(in: space), ["Dia One", "dia-two.example"])
        XCTAssertNotNil(pinnedFolder("From Dia", in: controller.targetSpace))
        XCTAssertTrue(workspace.items.values.filter { $0.spaceID == space.id }.allSatisfy { $0.tab == nil || $0.tab?.isLoaded == false },
                      "Imported tabs are not loaded")

        // Pressing Import again behaves like every other browser (K4): nothing is added, the Space is reused and history
        // merges by address.
        press("aere.onboarding.browser.dia", in: window)
        press("aere.onboarding.importButton", in: window)
        let second = await waitForImport(controller)
        XCTAssertEqual(second, "Nothing new to import from Dia. Already here: 1 Space, 2 pinned tabs, 4 bookmarks and 5 history entries. Left in Dia: 1 bookmark that isn't a web page.")
        let names = workspace.spaces.map(\.name)
        XCTAssertEqual(names.filter { $0 == "Dia tabs" }.count, 1, "The first Space keeps its name: \(names)")
        XCTAssertEqual(Set(names).count, names.count, "Space names stay unique after a second import: \(names)")
        let store = try XCTUnwrap(AereAppController.shared.store)
        let hits = await store.searchHistory(profileID: controller.targetSpace.profileID, text: "quokka", limit: 10)
        XCTAssertEqual(hits.count, 1, "History is merged by address, never doubled")
    }

    // MARK: QA: an adversarial home

    /// (#1236) A Dia whose Local State lists a second profile and hostile folder names (only safe single path components are
    /// profiles), whose tab file is a link to a file outside Dia's own folder (never followed), and whose second profile has no
    /// data of its own (loads without error, tabs still offered once).
    func testDiaWithOddProfilesAndALinkedTabFileNeverLeavesItsFolder() throws {
        let home = try makeHome { try $0.addDia() }
        let support = home.root.appendingPathComponent("Library/Application Support/Dia", isDirectory: true)
        let userData = support.appendingPathComponent("User Data", isDirectory: true)
        try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": [
            "Default": ["name": "Person 1"], "Profile 1": ["name": "Work\u{202E}\n\u{0}"], "../../escape": ["name": "x"],
            "a/b": ["name": "y"], "": ["name": "z"], "..": ["name": "dots"],
        ]]]).write(to: userData.appendingPathComponent("Local State"))
        try FileManager.default.createDirectory(at: userData.appendingPathComponent("Profile 1"), withIntermediateDirectories: true)
        let dia = try XCTUnwrap(detect(home))
        XCTAssertEqual(Set(dia.profiles.map(\.id)), ["Default", "Profile 1"], "Only safe folder names are profiles")
        XCTAssertTrue(dia.profiles.allSatisfy { !$0.name.contains("\n") && !$0.name.contains("\u{202E}") && !$0.name.contains("\u{0}") })
        let work = try XCTUnwrap(dia.profiles.first { $0.id == "Profile 1" })
        let workPayload = try BrowserImporter.load(dia, profileID: work.id)
        XCTAssertEqual(workPayload.bookmarkCount, 0, "An empty profile folder brings no bookmarks and no error")
        XCTAssertEqual(workPayload.spaces.first?.pinned.count, 2, "Dia's open tabs belong to the app, not to a profile")

        // The tab file replaced by a link to a valid tab file elsewhere in the home: not read.
        let outside = home.root.appendingPathComponent("elsewhere.json")
        let tabFile = support.appendingPathComponent("StorableProfileContainers.json")
        try FileManager.default.moveItem(at: tabFile, to: outside)
        try FileManager.default.createSymbolicLink(at: tabFile, withDestinationURL: outside)
        let linked = try BrowserImporter.load(dia)
        XCTAssertTrue(linked.spaces.isEmpty, "A linked tab file outside Dia's folder is ignored")
        XCTAssertTrue(linked.problems.isEmpty)
        XCTAssertEqual(linked.bookmarkCount, 4, "Everything else still imports")
        // A link that stays inside Dia's folder is fine.
        try FileManager.default.removeItem(at: tabFile)
        let inside = support.appendingPathComponent("User Data/tabs-copy.json")
        try FileManager.default.moveItem(at: outside, to: inside)
        try FileManager.default.createSymbolicLink(at: tabFile, withDestinationURL: inside)
        XCTAssertEqual(try BrowserImporter.load(dia).spaces.first?.pinned.count, 2)

        // A tab file over the size cap is refused with a note, not read into memory.
        try FileManager.default.removeItem(at: tabFile)
        try Data(repeating: 0x20, count: BrowserImporter.maxFileSize + 1).write(to: tabFile)
        let huge = try BrowserImporter.load(dia)
        XCTAssertTrue(huge.spaces.isEmpty)
        XCTAssertEqual(huge.problems, ["Dia's open tabs"], "A note, not a failed import")
        XCTAssertEqual(huge.bookmarkCount, 4)
    }

    /// A user with both Dia and Chrome (the import step picks one browser at a time): import one, then the other. Each lands
    /// under its own name, the 'Dia tabs' Space exists once, and the same page from two browsers is one history entry.
    func testImportingDiaThenChromeKeepsBothAndMergesHistory() async throws {
        let home = try makeHome { try $0.addDia(); _ = try $0.addChrome() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument,
                                                                              "--import-installed-apps=company.thebrowser.dia,com.google.Chrome"])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(Set(found.map(\.kind)), [.dia, .chrome])
        settle(controller)
        press("aere.onboarding.browser.dia", in: window)
        press("aere.onboarding.importButton", in: window)
        let first = await waitForImport(controller)
        XCTAssertTrue(first.contains("from Dia"), first)
        press("aere.onboarding.browser.chrome", in: window)
        press("aere.onboarding.importButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertTrue(status.contains("from Chrome"), status)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertEqual(workspace.spaces.map(\.name).filter { $0 == "Dia tabs" }.count, 1)
        XCTAssertNotNil(pinnedFolder("From Dia", in: controller.targetSpace))
        XCTAssertNotNil(pinnedFolder("From Chrome", in: controller.targetSpace))
        let store = try XCTUnwrap(AereAppController.shared.store)
        let hits = await store.searchHistory(profileID: controller.targetSpace.profileID, text: "quokka", limit: 10)
        XCTAssertEqual(hits.count, 1, "The same page from two browsers is one history entry")
    }
}

extension FakeBrowserHome {
    /// Dia: `Application Support/Dia/User Data/{Local State, Default/{Bookmarks, History, Preferences}}` plus Dia's own
    /// `StorableProfileContainers.json` (two web tabs, one repeated, one javascript: tab).
    func addDia(chromiumProfile: Bool = true, tabs: Bool = true) throws {
        let fm = FileManager.default
        let support = root.appendingPathComponent("Library/Application Support/Dia", isDirectory: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        if chromiumProfile {
            let userData = support.appendingPathComponent("User Data", isDirectory: true)
            let profile = userData.appendingPathComponent("Default", isDirectory: true)
            try fm.createDirectory(at: profile, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Default": ["name": "Person 1"]]]])
                .write(to: userData.appendingPathComponent("Local State"))
            try JSONSerialization.data(withJSONObject: Self.chromeBookmarks).write(to: profile.appendingPathComponent("Bookmarks"))
            try chromiumHistory(at: profile.appendingPathComponent("History"), visits: Self.chromeVisits)
            try JSONSerialization.data(withJSONObject: ["default_search_provider_data": ["template_url_data": [
                "keyword": "duckduckgo.com", "url": "https://duckduckgo.com/?q={searchTerms}"]]])
                .write(to: profile.appendingPathComponent("Preferences"))
        }
        if tabs {
            func tab(_ url: String, _ title: String?) -> [String: Any] {
                var web: [String: Any] = ["url": url]
                if let title { web["title"] = title }
                return ["id": UUID().uuidString, "creationDate": 786_122_417.4,
                        "contents": [["id": UUID().uuidString, "creationDate": 786_122_417.4,
                                      "variant": ["webContent": ["_0": web]]]]]
            }
            let json: [String: Any] = ["version": 3, "containers": [
                ["id": ["profileID": "p", "container": ["window": ["_0": "w"]]], "tabs": []],
                ["id": ["profileID": "p"], "tabs": [tab("https://dia-one.example/", "Dia One"), tab("https://dia-one.example/", "Dup"),
                                                    tab("javascript:alert(1)", "Bad"), tab("https://dia-two.example/", nil)]],
            ]]
            try JSONSerialization.data(withJSONObject: json).write(to: support.appendingPathComponent("StorableProfileContainers.json"))
        }
    }
}
