@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Importers) The importers against THIS Mac's real browser data. **Opt-in, read-only, Dev build only.**
///
///     tools/e2e.sh --slot 1 --real-import -only-testing:"Aere BrowserE2ETests/RealBrowserImportE2ETests"
///
/// Without `AERE_REAL_IMPORT=1` (set by `--real-import`) every test skips. Rules this class enforces in code:
///  - It runs only in a Dev bundle id (`com.sanskarthapa.Aere-Browser.dev…`, flavor dev), never in Release.
///  - The browsers' folders are only ever READ: the needed files (and `-wal` / `-shm` / `-journal` siblings) are
///    copied into `/tmp/aere-real-import-<uuid>/home/…` with plain file reads. Nothing under a browser's folder
///    is opened with SQLite, written, moved, deleted, locked or chmod-ed, and no browser is launched.
///  - Both the importers' own `load` and the whole onboarding path (tile, Import button, Workspace, store)
///    run against the COPY, into the test session's throwaway storage (deleted at teardown).
///  - Safari needs Full Disk Access: a permission refusal skips Safari. No prompt is triggered, no System
///    Settings is opened.
///  - PRIVACY: only counts and timings are printed, as
///    `REAL-IMPORT <browser> found=<bool> bookmarks=<n> folders=<n> history=<n> spaces=<n> pinned=<n> ms=<n> problems=<text>`.
///    No title, URL, profile or folder name is ever put in a log, an assertion message or a file; no snapshots.
@MainActor
final class RealBrowserImportE2ETests: AereE2ETestCase {
    private var scratchRoot: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AERE_REAL_IMPORT"] == "1",
                          "Real-data import check is opt-in: run tools/e2e.sh --real-import")
        let identity = AereBuildIdentity.current
        guard identity.bundleIdentifier.hasPrefix(AereBuildIdentity.devBundleIdentifier), identity.isDev,
              identity.bundleIdentifier != AereBuildIdentity.releaseBundleIdentifier else {
            XCTFail("Refusing to read real browser data outside a Dev build")
            throw XCTSkip("Not a Dev build")
        }
    }

    override func tearDownWithError() throws {
        if let scratchRoot, scratchRoot.path.hasPrefix("/tmp/aere-real-import-") {
            try? FileManager.default.removeItem(at: scratchRoot)
        }
        scratchRoot = nil
        try super.tearDownWithError()
    }

    // MARK: Read-only copy

    /// The home the browsers are read from: this Mac's own, or a test home (`tools/e2e.sh --real-import=<folder>`, e.g.
    /// one filled by tools/import-fill), so the check can run without touching anyone's real browser data.
    private var sourceHome: URL {
        if let path = ProcessInfo.processInfo.environment["AERE_REAL_IMPORT_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private enum CopyError: Error { case permission, other }

    /// Copies one file with plain reads (never SQLite, never a write to the source). Returns false when the
    /// file doesn't exist; throws `.permission` for macOS privacy refusals.
    @discardableResult
    private func copyFile(_ source: URL, to destination: URL) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return false }
        do {
            let size = (try source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= 1_000_000_000 else { return false }
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination)
            return true
        } catch {
            if BrowserImporter.isPermissionError(error) { throw CopyError.permission }
            throw CopyError.other
        }
    }

    /// A copy that keeps the file's modification date.
    private func copyDated(_ source: URL, to destination: URL) throws {
        guard try copyFile(source, to: destination) else { return }
        if let date = try? source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: destination.path)
        }
    }

    /// The database plus its companions.
    private func copyDatabase(_ source: URL, to destination: URL) throws {
        try copyFile(source, to: destination)
        for suffix in ["-wal", "-shm", "-journal"] {
            try copyFile(URL(fileURLWithPath: source.path + suffix), to: URL(fileURLWithPath: destination.path + suffix))
        }
    }

    /// Builds the copy of `kind`'s importable files under `copyHome`, in the same relative layout. Returns false
    /// when the browser has no data folder on this Mac.
    private func copyBrowser(_ kind: BrowserKind, realHome: URL, copyHome: URL) throws -> Bool {
        let fm = FileManager.default
        let source = realHome.appendingPathComponent(kind.dataPath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        // macOS keeps some browsers' folders private (listing them fails): that is a permission skip, not "empty".
        do { _ = try fm.contentsOfDirectory(atPath: source.path) } catch {
            if BrowserImporter.isPermissionError(error) { throw CopyError.permission }
        }
        let target = copyHome.appendingPathComponent(kind.dataPath, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)

        func chromiumProfiles(sourceRoot: URL, targetRoot: URL, flat: Bool) throws {
            try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)
            try copyFile(sourceRoot.appendingPathComponent("Local State"), to: targetRoot.appendingPathComponent("Local State"))
            // Asked of the real folder (metadata and Local State only): Opera 142 tells its `Default` profile from the
            // old flat layout by the files in it, which the copy doesn't have yet.
            var ids = BrowserImporter.chromiumProfiles(at: sourceRoot, flat: flat).map(\.id)
            if ids.isEmpty, !flat { ids = ["Default"] }
            for id in ids.prefix(8) {
                let from = id.isEmpty ? sourceRoot : sourceRoot.appendingPathComponent(id, isDirectory: true)
                let to = id.isEmpty ? targetRoot : targetRoot.appendingPathComponent(id, isDirectory: true)
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
                // The bookmarks, plain and encrypted (Chromium 162 writes only the latter), with their dates: Aere
                // compares them to say when the bookmarks were left behind.
                for name in ["Bookmarks", "EncryptedBookmarks2", "EncryptedBookmarks"] {
                    try copyDated(from.appendingPathComponent(name), to: to.appendingPathComponent(name))
                }
                try copyFile(from.appendingPathComponent("Preferences"), to: to.appendingPathComponent("Preferences"))
                try copyDatabase(from.appendingPathComponent("History"), to: to.appendingPathComponent("History"))
                // (Tab import 2026-12-19) The newest session file, plain and encrypted (the open tabs), with its date.
                for folder in ["Sessions", "Sessions_Encrypted"] {
                    let sessions = from.appendingPathComponent(folder, isDirectory: true)
                    let names = ((try? fm.contentsOfDirectory(atPath: sessions.path)) ?? []).filter { $0.hasPrefix("Session_") }
                    guard let newest = BrowserImporter.newestRegularFile(names.map { sessions.appendingPathComponent($0) })
                    else { continue }
                    try copyDated(newest, to: to.appendingPathComponent("\(folder)/\(newest.lastPathComponent)"))
                }
            }
        }

        switch kind.family {
        case .chromium:
            try chromiumProfiles(sourceRoot: source, targetRoot: target, flat: kind == .opera)
        case .arc, .dia:
            // Arc's sidebar file / Dia's tab file sit beside the Chromium `User Data` folder.
            let own = kind == .arc ? "StorableSidebar.json" : "StorableProfileContainers.json"
            try copyFile(source.appendingPathComponent(own), to: target.appendingPathComponent(own))
            try chromiumProfiles(sourceRoot: source.appendingPathComponent("User Data", isDirectory: true),
                                 targetRoot: target.appendingPathComponent("User Data", isDirectory: true), flat: false)
        case .firefox, .zen:
            try copyFile(source.appendingPathComponent("profiles.ini"), to: target.appendingPathComponent("profiles.ini"))
            for profile in BrowserImporter.firefoxProfiles(at: target).prefix(8) {
                let from = source.appendingPathComponent(profile.id, isDirectory: true)
                let to = target.appendingPathComponent(profile.id, isDirectory: true)
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
                try copyDatabase(from.appendingPathComponent("places.sqlite"), to: to.appendingPathComponent("places.sqlite"))
                if kind == .zen {
                    try copyFile(from.appendingPathComponent("zen-sessions.jsonlz4"),
                                 to: to.appendingPathComponent("zen-sessions.jsonlz4"))
                }
                // (Import test 2026-12-19) Firefox's session files (open and pinned tabs) and its search engine file.
                // With their dates: Aere reads the newer of the two session files.
                for file in ["sessionstore.jsonlz4", "sessionstore-backups/recovery.jsonlz4", "search.json.mozlz4"] {
                    try copyDated(from.appendingPathComponent(file), to: to.appendingPathComponent(file))
                }
            }
        case .safari:
            // Listing the folder is how the app itself notices a missing Full Disk Access.
            if (try? fm.contentsOfDirectory(atPath: source.path)) == nil { throw CopyError.permission }
            try copyFile(source.appendingPathComponent("Bookmarks.plist"), to: target.appendingPathComponent("Bookmarks.plist"))
            try copyDatabase(source.appendingPathComponent("History.db"), to: target.appendingPathComponent("History.db"))
        }
        return true
    }

    // MARK: Measures (counts only)

    private struct Shape {
        var folders = 0
        var maxDepth = 0
        var untitledFolders = 0
    }

    private func shape(of nodes: [ImportedBookmark], depth: Int = 1) -> Shape {
        var result = Shape()
        for node in nodes where node.isFolder {
            result.folders += 1
            result.maxDepth = max(result.maxDepth, depth)
            if node.title == "Folder" { result.untitledFolders += 1 }
            let inner = shape(of: node.children, depth: depth + 1)
            result.folders += inner.folders
            result.maxDepth = max(result.maxDepth, inner.maxDepth)
            result.untitledFolders += inner.untitledFolders
        }
        return result
    }

    // MARK: Test

    /// Opt-in (TEST_RUNNER_AERE_REAL_IMPORT=1), read-only copies of the real browser data. Guards lessons: #523.
    func testRealBrowsersImportFromReadOnlyCopies() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("aere-real-import-\(UUID().uuidString)", isDirectory: true)
        let copyHome = root.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: copyHome, withIntermediateDirectories: true)
        scratchRoot = root
        let realHome = sourceHome

        var copied: [BrowserKind] = []
        var skipped: [BrowserKind: String] = [:]
        for kind in BrowserKind.allCases {
            do {
                if try copyBrowser(kind, realHome: realHome, copyHome: copyHome) { copied.append(kind) }
                else { print("REAL-IMPORT \(kind.rawValue) found=false") }
            } catch CopyError.permission {
                skipped[kind] = "needs Full Disk Access"
                print("REAL-IMPORT \(kind.rawValue) found=true skipped=permission (Full Disk Access)")
            } catch {
                skipped[kind] = "copy failed"
                print("REAL-IMPORT \(kind.rawValue) found=true skipped=copy-failed")
                XCTFail("\(kind.rawValue): a file could not be copied")
            }
        }

        // 1. The importers themselves, timed, against the copy.
        let sources = ImportSources(home: copyHome, appLocator: { _ in nil })
        let detected = BrowserImporter.detect(sources)
        let now = Date()
        let earliest = Date(timeIntervalSince1970: 788_918_400)    // 1995-01-01
        let latest = now.addingTimeInterval(86_400)
        var importable: [BrowserKind] = []
        var expectedHistory = 0
        for browser in detected where copied.contains(browser.kind) {
            let kind = browser.kind
            let start = Date()
            do {
                let payload = try BrowserImporter.load(browser)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let tree = shape(of: payload.bookmarks)
                var spaceFolders = Shape()
                for space in payload.spaces {
                    let inner = shape(of: space.pinned)
                    spaceFolders.folders += inner.folders
                    spaceFolders.maxDepth = max(spaceFolders.maxDepth, inner.maxDepth)
                    spaceFolders.untitledFolders += inner.untitledFolders
                }
                let problems = payload.problems.isEmpty ? "none" : "\(payload.problems.count) part(s) unreadable"
                print("REAL-IMPORT \(kind.rawValue) found=true bookmarks=\(payload.bookmarkCount) folders=\(tree.folders) "
                      + "history=\(payload.history.count) spaces=\(payload.spaces.count) pinned=\(payload.pinnedCount) favorites=\(payload.favorites.count) "
                      + "ms=\(ms) problems=\(problems) left-out-history=\(payload.historyLeftOut) "
                      + "left-out-non-web=\(payload.nonWebBookmarksLeftOut) left-out-past-limit=\(payload.bookmarksPastLimit) "
                      + "tab-folders=\(payload.bookmarks.filter { ["Pinned Tabs", "Open Tabs", "Saved Tab Groups"].contains($0.title) }.map { $0.linkCount }) "
                      + "tabs-locked=\(payload.tabsLocked) bookmarks-locked=\(payload.bookmarksLocked)")
                importable.append(kind)
                expectedHistory += payload.history.count

                XCTAssertFalse(payload.isEmpty, "\(kind.rawValue): an empty payload must throw nothingFound")
                XCTAssertLessThanOrEqual(payload.bookmarkCount, BrowserImporter.bookmarkLimit, "\(kind.rawValue): bookmark cap")
                XCTAssertLessThanOrEqual(payload.history.count, BrowserImporter.historyLimit, "\(kind.rawValue): history cap")
                XCTAssertLessThanOrEqual(tree.maxDepth, BrowserImporter.maxFolderDepth + 1, "\(kind.rawValue): folder depth")
                XCTAssertLessThanOrEqual(spaceFolders.maxDepth, BrowserImporter.maxFolderDepth + 1, "\(kind.rawValue): pinned folder depth")
                // A deep chain of folders with one link at the bottom is real (the filled test profiles have one), so a
                // folder chain's worth of slack on top of one folder per link.
                XCTAssertLessThanOrEqual(tree.folders, max(1, payload.bookmarkCount) + BrowserImporter.maxFolderDepth + 1,
                                         "\(kind.rawValue): far more folders than links")
                XCTAssertLessThanOrEqual(tree.untitledFolders * 2, max(2, tree.folders), "\(kind.rawValue): most folders are untitled")
                XCTAssertLessThanOrEqual(payload.spaces.count, 64, "\(kind.rawValue): Space count")
                let badDates = payload.history.filter { $0.lastVisit < earliest || $0.lastVisit > latest }.count
                XCTAssertEqual(badDates, 0, "\(kind.rawValue): \(badDates) history dates outside 1995…tomorrow")
                let nonWeb = payload.history.filter { !["http", "https"].contains($0.url.scheme?.lowercased() ?? "") }.count
                XCTAssertEqual(nonWeb, 0, "\(kind.rawValue): non-web history entries")
                XCTAssertLessThan(ms, 60_000, "\(kind.rawValue): import took over a minute")
            } catch let error as BrowserImportError {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                switch error {
                case .permissionDenied:
                    skipped[kind] = "permission"
                    print("REAL-IMPORT \(kind.rawValue) found=true skipped=permission (Full Disk Access) ms=\(ms)")
                case .nothingFound:
                    print("REAL-IMPORT \(kind.rawValue) found=true bookmarks=0 folders=0 history=0 spaces=0 pinned=0 ms=\(ms) problems=none (nothing to import)")
                case .unreadable:
                    print("REAL-IMPORT \(kind.rawValue) found=true bookmarks=0 folders=0 history=0 spaces=0 pinned=0 ms=\(ms) problems=unreadable")
                    XCTFail("\(kind.rawValue): reported unreadable")
                }
            } catch {
                print("REAL-IMPORT \(kind.rawValue) found=true problems=threw")
                XCTFail("\(kind.rawValue): load threw an unexpected error")
            }
        }
        XCTAssertFalse(detected.isEmpty && !copied.isEmpty, "Browsers were copied but none was detected")

        // 2. The whole onboarding path (tile, Import, Workspace, store) against the same copy, into this
        // session's throwaway storage.
        guard !importable.isEmpty else { return }
        let controller = try launchOnboarding(scene: "import", extraArguments: ["--import-home=\(copyHome.path)"])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        let store = try XCTUnwrap(AereAppController.shared.store)
        for kind in importable {
            press("aere.onboarding.browser.\(kind.rawValue)", in: window)
            press("aere.onboarding.importButton", in: window)
            let status = await waitForImport(controller, timeout: 120)
            XCTAssertTrue(status.hasPrefix("Imported") || status.hasPrefix("Nothing new"), "\(kind.rawValue): import did not finish cleanly")
            print("REAL-IMPORT \(kind.rawValue) ui-import=\(status.hasPrefix("Imported") ? "ok" : "empty")")
        }
        let space = controller.targetSpace
        let historyCount = await store.historyCount(profileID: space.profileID)
        if expectedHistory > 0 { XCTAssertGreaterThan(historyCount, 0, "History from the real browsers reached the store") }
        XCTAssertLessThanOrEqual(historyCount, BrowserImporter.historyLimit * BrowserKind.allCases.count)
        print("REAL-IMPORT total imported-browsers=\(importable.count) skipped=\(skipped.count) store-history=\(historyCount)")
    }

    /// (2026-12-10) Dia only: the importer against a read-only copy of this Mac's Dia data (same rules as above; counts
    /// only). Opt-in: `tools/e2e.sh --real-import -only-testing:"Aere BrowserE2ETests/RealBrowserImportE2ETests/testRealDiaImportsFromReadOnlyCopy"`.
    func testRealDiaImportsFromReadOnlyCopy() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("aere-real-import-\(UUID().uuidString)", isDirectory: true)
        let copyHome = root.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: copyHome, withIntermediateDirectories: true)
        scratchRoot = root
        guard try copyBrowser(.dia, realHome: sourceHome, copyHome: copyHome) else {
            print("REAL-IMPORT dia found=false")
            throw XCTSkip("Dia has no data on this Mac")
        }
        let detected = BrowserImporter.detect(ImportSources(home: copyHome, appLocator: { _ in nil }))
        let dia = try XCTUnwrap(detected.first { $0.kind == .dia }, "The copied Dia folder is detected")
        let start = Date()
        let payload = try BrowserImporter.load(dia)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let tree = shape(of: payload.bookmarks)
        print("REAL-IMPORT dia found=true profiles=\(dia.profiles.count) bookmarks=\(payload.bookmarkCount) folders=\(tree.folders) "
              + "history=\(payload.history.count) spaces=\(payload.spaces.count) pinned=\(payload.pinnedCount) ms=\(ms) "
              + "problems=\(payload.problems.isEmpty ? "none" : "\(payload.problems.count) part(s) unreadable")")
        XCTAssertFalse(payload.isEmpty)
        XCTAssertLessThanOrEqual(payload.bookmarkCount, BrowserImporter.bookmarkLimit)
        XCTAssertLessThanOrEqual(payload.history.count, BrowserImporter.historyLimit)
        XCTAssertTrue(payload.history.allSatisfy { ["http", "https"].contains($0.url.scheme?.lowercased() ?? "") })
        XCTAssertLessThanOrEqual(payload.spaces.count, 1)
        XCTAssertTrue(payload.problems.isEmpty, "Dia's files were all readable")
    }
}
