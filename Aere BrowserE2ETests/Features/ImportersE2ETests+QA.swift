@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Scenarios merged out of `AdversarialImportersQAE2ETests` (see the test list in `ImportersE2ETests.swift`).
@MainActor
extension ImportersE2ETests {
    func partHostileMozLz4StreamsOnlyThrow() async throws {
        let valid = FakeBrowserHome.mozLz4(Data(String(repeating: "pinned tab ", count: 300).utf8))
        // Every truncation of a valid file fails (never crashes, never returns partial data).
        for count in 0..<valid.count {
            XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(valid.prefix(count)), "truncated to \(count)")
        }
        // Declared size >= 2 GB, exactly 4 GB - 1, one over the cap.
        for declared: UInt32 in [0x8000_0000, 0xFFFF_FFFF, UInt32(BrowserImportFormats.maxZenSessionSize) + 1] {
            XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: declared, block: [0x10, 0x41])), "\(declared)")
        }
        // Declared larger than the real output / smaller than it.
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 9, block: [0x10, 0x41])))
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 1, block: [0x20, 0x41, 0x42])))
        // A match offset pointing before the start of the output (1 byte written, offset 5), and offset 0.
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 9, block: [0x14, 0x41, 0x05, 0x00])))
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 9, block: [0x14, 0x41, 0x00, 0x00])))
        // A match whose length runs past the declared size, and a length extension that never ends.
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 8, block: [0x1F, 0x41, 0x01, 0x00, 0x20])))
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 8, block: [0xF0] + [UInt8](repeating: 255, count: 40))))
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 8, block: [0x1F, 0x41, 0x01, 0x00] + [UInt8](repeating: 255, count: 40))))
        // Zero length declared, empty block.
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(raw(declared: 0, block: [])))
        // Random corruption of a valid stream: any outcome but a crash or a hang is fine.
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var bytes = [UInt8](valid)
            for _ in 0..<Int.random(in: 1...6, using: &generator) {
                bytes[Int.random(in: 8..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            _ = try? BrowserImportFormats.mozLz4Decompress(Data(bytes))
        }
    }

    /// A valid stream that unpacks to exactly the cap is accepted in bounded time; one byte more is refused.
    func partStreamAtTheCapDecodesInBoundedTimeAndOneOverIsRefused() async throws {
        let cap = BrowserImportFormats.maxZenSessionSize
        func block(total: Int) -> [UInt8] {
            // One literal, then one overlapping match covering the rest.
            let extra = total - 1 - 19
            return [0x1F, 0x61, 0x01, 0x00] + [UInt8](repeating: 255, count: extra / 255) + [UInt8(extra % 255)]
        }
        let atCap = raw(declared: UInt32(cap), block: block(total: cap))
        let started = Date()
        let size = await Task.detached { try? BrowserImportFormats.mozLz4Decompress(atCap).count }.value
        let seconds = Date().timeIntervalSince(started)
        XCTAssertEqual(size, cap)
        print("IMPORTERS-QA-METRIC mozLz4 \(cap) bytes decoded in \(String(format: "%.2f", seconds)) s")
        XCTAssertLessThan(seconds, 15, "Unpacking a cap-sized stream must stay bounded")
        let over = raw(declared: UInt32(cap + 1), block: block(total: cap + 1))
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(over))
        // 70 MB that really is valid is refused by the cap, not unpacked.
        let seventy = raw(declared: 70 * 1024 * 1024, block: block(total: 70 * 1024 * 1024))
        XCTAssertThrowsError(try BrowserImportFormats.mozLz4Decompress(seventy))
    }

    func partSessionJSONWithWrongTypesNeverCrashes() async throws {
        let bad: [Any] = [
            ["spaces": "no"], ["spaces": [1, 2, NSNull()]], ["spaces": [["uuid": 5, "name": 6]]],
            ["spaces": [["uuid": "{a}"]], "tabs": "x"], ["spaces": [["uuid": "{a}"]], "tabs": [1, "x", ["pinned": "yes"]]],
            ["spaces": [["uuid": "{a}"]], "groups": 7, "tabs": [["pinned": true, "zenWorkspace": "{a}", "entries": "x"]]],
            ["spaces": [["uuid": "{a}"]], "tabs": [["pinned": true, "zenWorkspace": "{a}", "entries": [], "index": -4]]],
            ["spaces": [["uuid": "{a}"]], "tabs": [["pinned": true, "zenWorkspace": "{a}", "entries": [["url": 4]], "index": 99]]],
            ["spaces": [["uuid": "{a}"]], "tabs": [["pinned": true, "zenWorkspace": "{a}", "entries": [["url": "https://e.example/"]], "index": Int.min]]],
        ]
        for object in bad {
            _ = try? BrowserImportFormats.zenSpaces(try session(object))
        }
        // Deeply nested JSON is refused by the parser (depth limit), not a stack overflow.
        let deep = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
        XCTAssertThrowsError(try BrowserImportFormats.zenSpaces(FakeBrowserHome.mozLz4(Data(deep.utf8))))
        let deepObject = String(repeating: "{\"a\":", count: 5000) + "1" + String(repeating: "}", count: 5000)
        XCTAssertThrowsError(try BrowserImportFormats.zenSpaces(FakeBrowserHome.mozLz4(Data(deepObject.utf8))))
    }

    func partManyWorkspacesAndHostileNamesAreCappedAndSanitized() async throws {
        var spaces: [[String: Any]] = (0..<10_000).map { ["uuid": "{w\($0)}", "name": "Space \($0)"] }
        let data = try session(["spaces": spaces, "tabs": []])
        let result = try BrowserImportFormats.zenSpaces(data)
        XCTAssertEqual(result.count, BrowserImportFormats.maxZenSpaces)

        let names = ["", "   ", String(repeating: "x", count: 5000), "line\none\u{7}\tbell\u{0}nul", "\u{202E}evil\u{202C}",
                     "a\u{2028}b\u{2029}c", "\u{1F600}\u{1F600}"]
        spaces = names.enumerated().map { ["uuid": "{n\($0.offset)}", "name": $0.element] }
        let named = try BrowserImportFormats.zenSpaces(try session(["spaces": spaces]))
        XCTAssertEqual(named.count, names.count)
        for space in named {
            XCTAssertFalse(space.name.isEmpty)
            XCTAssertLessThanOrEqual(space.name.count, 60)
            XCTAssertFalse(space.name.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.value == 0x202E || $0.value == 0x2028 },
                           "\(space.name.debugDescription)")
        }
        XCTAssertEqual(named[0].name, "Zen Space 1")
        XCTAssertEqual(named[1].name, "Zen Space 2")
    }

    func partDuplicateWorkspaceIDsDoNotDuplicatePinnedTabs() async throws {
        let tab: [String: Any] = ["pinned": true, "zenWorkspace": "{dup}", "entries": [["url": "https://once.example/", "title": "Once"]], "index": 1]
        let spaces = try BrowserImportFormats.zenSpaces(try session(
            ["spaces": [["uuid": "{dup}", "name": "First"], ["uuid": "{dup}", "name": "Second"]], "tabs": [tab]]))
        XCTAssertEqual(spaces.map(\.name), ["First"])
        XCTAssertEqual(spaces.flatMap(\.pinned).count, 1, "One pinned tab must not appear in two Spaces")
    }

    func partOnlyWebAddressesSurviveAndFoldersStayBounded() async throws {
        let urls = ["javascript:alert(1)", "data:text/html,<b>x</b>", "file:///etc/passwd", "ftp://f.example/", "about:config",
                    "view-source:https://v.example/", "HTTPS://UPPER.EXAMPLE/", "http://ok.example/", "https://ok.example/\u{202E}x",
                    "https://user:pw@cred.example/"]
        var tabs: [[String: Any]] = urls.enumerated().map {
            ["pinned": true, "zenWorkspace": "{w}", "entries": [["url": $0.element, "title": "T\($0.offset)\n\u{202E}x"]], "index": 1]
        }
        // A group per tab, a group id that doesn't exist, and a group with an empty / hostile name.
        tabs.append(["pinned": true, "zenWorkspace": "{w}", "groupId": "g-empty", "entries": [["url": "https://g.example/"]], "index": 1])
        tabs.append(["pinned": true, "zenWorkspace": "{w}", "groupId": "g-missing", "entries": [["url": "https://m.example/"]], "index": 1])
        tabs.append(["pinned": true, "zenWorkspace": "{w}", "groupId": "g-evil", "entries": [["url": "https://e.example/"]], "index": 1])
        let groups: [[String: Any]] = [["id": "g-empty", "name": ""], ["id": "g-evil", "name": "\u{202E}x\n" + String(repeating: "y", count: 900)]]
        let result = try BrowserImportFormats.zenSpaces(try session(
            ["spaces": [["uuid": "{w}", "name": "W"]], "groups": groups, "tabs": tabs]))
        let kept = BrowserImporter.capped(result[0].pinned)
        func flatten(_ nodes: [ImportedBookmark]) -> [ImportedBookmark] { nodes.flatMap { [$0] + flatten($0.children) } }
        let all = flatten(kept)
        for link in all where link.url != nil {
            XCTAssertTrue(["http", "https"].contains(link.url?.scheme?.lowercased() ?? ""), "\(link.url!)")
        }
        let titles = all.map(\.title)
        for hostile in ["T0", "T1", "T2", "T3", "T4", "T5"] {
            XCTAssertFalse(titles.contains { $0.hasPrefix(hostile + " ") || $0 == hostile }, "\(hostile) is not a web address")
        }
        XCTAssertTrue(all.contains { $0.url?.host() == "ok.example" })
        for node in all {
            XCTAssertFalse(node.title.unicodeScalars.contains { $0.value == 0x202E || $0.properties.generalCategory == .control })
            XCTAssertLessThanOrEqual(node.title.count, 300)
        }
        XCTAssertTrue(all.filter(\.isFolder).allSatisfy { !$0.title.isEmpty && $0.title.count <= 120 })
    }

    func partPinnedTabsReferencingMissingWorkspacesAreDropped() async throws {
        let tab = { (ws: String) -> [String: Any] in
            ["pinned": true, "zenWorkspace": ws, "entries": [["url": "https://x.example/\(ws)", "title": ws]], "index": 1]
        }
        let result = try BrowserImportFormats.zenSpaces(try session(
            ["spaces": [["uuid": "{real}", "name": "Real"]], "tabs": [tab("{ghost}"), tab("{real}"), tab("")]]))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].pinned.map(\.title), ["{real}"])
    }

    func partTwentyThousandTabsInTenThousandWorkspacesStayBounded() async throws {
        var tabs: [[String: Any]] = []
        for index in 0..<(BrowserImportFormats.maxZenTabs + 2000) {
            tabs.append(["pinned": true, "zenWorkspace": "{w\(index % 40)}", "groupId": "g\(index % 7)",
                         "entries": [["url": "https://many.example/\(index)", "title": "t\(index)"]], "index": 1])
        }
        let spaces = (0..<10_000).map { ["uuid": "{w\($0)}", "name": "S\($0)"] }
        let groups = (0..<7).map { ["id": "g\($0)", "name": "G\($0)"] }
        let data = try session(["spaces": spaces, "groups": groups, "tabs": tabs])
        let started = Date()
        let parsed = try await Task.detached {
            try BrowserImportFormats.zenSpaces(data).map { BrowserImporter.capped($0.pinned) }
        }.value
        let seconds = Date().timeIntervalSince(started)
        print("IMPORTERS-QA-METRIC 22000 tabs / 10000 workspaces parsed in \(String(format: "%.2f", seconds)) s")
        XCTAssertEqual(parsed.count, BrowserImportFormats.maxZenSpaces)
        XCTAssertLessThan(seconds, 20)
        func links(_ nodes: [ImportedBookmark]) -> Int { nodes.reduce(0) { $0 + ($1.url != nil ? 1 : links($1.children)) } }
        XCTAssertLessThanOrEqual(parsed.reduce(0) { $0 + links($1) }, BrowserImportFormats.maxZenTabs)
    }

    func partProfilesIniEdgeCases() async throws {
        let home = try makeHome { _ in }
        // Missing profiles.ini: no profiles, no crash.
        try makeFolder("Library/Application Support/zen", in: home)
        XCTAssertEqual(BrowserImporter.firefoxProfiles(at: support(home, "zen")).count, 0)

        let hostile = """
            [Profile0]
            Name=Traversal
            IsRelative=1
            Path=../../etc

            [Profile1]
            Name=Absolute
            IsRelative=0
            Path=/etc

            [Profile2]
            Name=Absolute but marked relative
            IsRelative=1
            Path=/etc/passwd

            [Profile3]
            Name=Nested traversal
            IsRelative=1
            Path=Profiles/../../x

            [Profile4]
            Name=Good\u{202E}\u{7}
            IsRelative=1
            Path=Profiles/good.default
            Default=1

            [Profile5]
            Name=Duplicate of the good one
            IsRelative=1
            Path=Profiles/good.default

            [Profile6]
            Name=\(String(repeating: "N", count: 3000))
            IsRelative=1
            Path=Profiles/long

            [Profile7]
            Name=No path
            [Profile8]
            Path=
            """
        let folder = try writeProfilesIni(hostile, into: home)
        let profiles = BrowserImporter.firefoxProfiles(at: folder)
        XCTAssertEqual(Set(profiles.map(\.id)), ["Profiles/good.default", "Profiles/long"])
        XCTAssertEqual(profiles.count, 2, "Duplicate Path lines make one profile (ids must be unique)")
        XCTAssertEqual(profiles.first?.id, "Profiles/good.default")
        for profile in profiles {
            XCTAssertLessThanOrEqual(profile.name.count, 80)
            XCTAssertFalse(profile.name.unicodeScalars.contains { $0.value == 0x202E || $0.value == 7 })
        }
        // CRLF line endings parse like LF.
        let crlf = try writeProfilesIni("[Profile0]\r\nName=Win\r\nIsRelative=1\r\nPath=Profiles/win\r\nDefault=1\r\n", into: home)
        XCTAssertEqual(BrowserImporter.firefoxProfiles(at: crlf).map(\.id), ["Profiles/win"])
        // Binary garbage and a huge file.
        _ = try writeProfilesIni(String(repeating: "[Profile0\n", count: 50_000), into: home)
        XCTAssertEqual(BrowserImporter.firefoxProfiles(at: crlf).count, 0)
    }

    func partSeveralZenProfilesAndAProfileSymlinkedOutsideTheDataFolder() async throws {
        // A profile folder that is a symlink to a folder outside the Zen data folder is followed: the link is
        // the user's own, `Path` itself can never leave the data folder (traversal is refused above), and the
        // importer only reads files with fixed names from it, as copies.
        let home = try makeHome { try $0.addZen() }
        let outside = home.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let zen = support(home, "zen")
        try FileManager.default.copyItem(at: zen.appendingPathComponent("Profiles/abcd1234.default-release"),
                                         to: outside.appendingPathComponent("real"))
        try FileManager.default.createSymbolicLink(at: zen.appendingPathComponent("Profiles/linked"),
                                                   withDestinationURL: outside.appendingPathComponent("real"))
        var ini = try String(contentsOf: zen.appendingPathComponent("profiles.ini"), encoding: .utf8)
        ini += "\n[Profile9]\nName=Linked\nIsRelative=1\nPath=Profiles/linked\n"
        try Data(ini.utf8).write(to: zen.appendingPathComponent("profiles.ini"))
        let zenBrowser = try XCTUnwrap(detect(home).first { $0.kind == .zen })
        XCTAssertEqual(zenBrowser.profiles.count, 2)
        let payload = try await Task.detached { try BrowserImporter.load(zenBrowser, profileID: "Profiles/linked") }.value
        XCTAssertEqual(payload.spaces.count, 2)
        XCTAssertGreaterThan(payload.history.count, 0)
    }

    func partSessionFileThatIsAFolderALinkToADeviceOrHuge() async throws {
        // Directory named like the session file: a problem note, bookmarks and history still import.
        let home = try makeHome { try $0.addZen() }
        let profile = support(home, "zen/Profiles/abcd1234.default-release")
        let sessionURL = profile.appendingPathComponent("zen-sessions.jsonlz4")
        try FileManager.default.removeItem(at: sessionURL)
        try FileManager.default.createDirectory(at: sessionURL, withIntermediateDirectories: true)
        let zen = try XCTUnwrap(detect(home).first { $0.kind == .zen })
        var payload = try await Task.detached { try BrowserImporter.load(zen) }.value
        XCTAssertTrue(payload.spaces.isEmpty)
        XCTAssertEqual(payload.problems, ["Zen's workspaces"])
        XCTAssertFalse(payload.bookmarks.isEmpty)

        // A link to /dev/zero would never end: refused as unreadable, in bounded time.
        try FileManager.default.removeItem(at: sessionURL)
        try FileManager.default.createSymbolicLink(at: sessionURL, withDestinationURL: URL(fileURLWithPath: "/dev/zero"))
        let outcome = await withTaskGroup(of: String.self) { group -> String in
            group.addTask {
                do { _ = try BrowserImporter.readFile(sessionURL); return "read" } catch { return "threw" }
            }
            group.addTask { try? await Task.sleep(for: .seconds(8)); return "hang" }
            let first = await group.next() ?? "none"
            group.cancelAll()
            return first
        }
        XCTAssertEqual(outcome, "threw")
        payload = try await Task.detached { try BrowserImporter.load(zen) }.value
        XCTAssertTrue(payload.spaces.isEmpty)

        // A session file over the file cap is refused before it is read.
        try FileManager.default.removeItem(at: sessionURL)
        FileManager.default.createFile(atPath: sessionURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: sessionURL)
        try handle.truncate(atOffset: UInt64(BrowserImporter.maxFileSize) + 1)
        try handle.close()
        XCTAssertThrowsError(try BrowserImporter.readFile(sessionURL))
    }

    func partLockedAndWALPlacesDatabaseIsReadFromACopyWithoutHanging() async throws {
        let home = try makeHome { try $0.addZen() }
        let places = support(home, "zen/Profiles/abcd1234.default-release/places.sqlite")
        let zen = try XCTUnwrap(detect(home).first { $0.kind == .zen })
        let baseline = try await Task.detached { try BrowserImporter.load(zen) }.value

        // Another connection holds an exclusive lock on the original while we import.
        let holder = try SQLiteConnection(url: places)
        try holder.execute("BEGIN EXCLUSIVE")
        let started = Date()
        let locked = try await Task.detached { try BrowserImporter.load(zen) }.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "A locked database must be read from a copy, not waited for")
        XCTAssertEqual(locked.bookmarkCount, baseline.bookmarkCount)
        XCTAssertEqual(locked.history.count, baseline.history.count)
        try holder.execute("ROLLBACK")
        holder.close()

        // WAL mode with a committed and an uncommitted change: only the committed one is imported.
        let wal = try SQLiteConnection(url: places)
        try wal.execute("PRAGMA journal_mode=WAL")
        try wal.execute("PRAGMA wal_autocheckpoint=0")
        let micro = Int64(Date().timeIntervalSince1970 * 1_000_000)
        try wal.execute("""
            INSERT INTO moz_places(url, title, visit_count, last_visit_date) VALUES('https://committed.example/', 'Committed', 1, \(micro));
            """)
        try wal.execute("BEGIN")
        try wal.execute("""
            INSERT INTO moz_places(url, title, visit_count, last_visit_date) VALUES('https://uncommitted.example/', 'Uncommitted', 1, \(micro));
            """)
        let withWAL = try await Task.detached { try BrowserImporter.load(zen) }.value
        let urls = Set(withWAL.history.map(\.url.absoluteString))
        XCTAssertFalse(urls.contains("https://uncommitted.example/"))
        XCTAssertTrue(urls.contains("https://committed.example/"), "A committed row that only lives in the -wal file must be imported")
        try wal.execute("ROLLBACK")
        wal.close()
    }

    func partUnreadableFilesInsideAListableFolderNameTheRightBrowser() async throws {
        let home = try makeHome { home in
            try home.addChrome()
            try home.addZen()
            try home.addSafari()
        }
        try lock(support(home, "Google/Chrome/Default/History"))
        try lock(support(home, "zen/Profiles/abcd1234.default-release/places.sqlite"))
        try lock(home.root.appendingPathComponent("Library/Safari/Bookmarks.plist"))
        for kind in [BrowserKind.chrome, .zen, .safari] {
            let browser = try XCTUnwrap(detect(home).first { $0.kind == kind })
            do {
                _ = try await Task.detached { try BrowserImporter.load(browser) }.value
                XCTFail("\(kind) should have been refused")
            } catch BrowserImportError.permissionDenied(let named) {
                XCTAssertEqual(named, kind, "The permission answer must name the browser being imported")
            }
        }
    }

    func partFullDiskAccessCardForAnUnreadableChromeFileAndRecordedPrivacyPress() async throws {
        let home = try makeHome { try $0.addChrome() }
        try lock(support(home, "Google/Chrome/Default/Bookmarks"))
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        press("aere.onboarding.importButton", in: window)
        _ = await waitForImport(controller)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.onboarding.fullDiskAccessCard", in: window))
        XCTAssertFalse(card.isHidden)
        XCTAssertEqual(controller.lastImportFailure, "macOS keeps Chrome's data private until Aere has Full Disk Access.")
        press("aere.onboarding.openPrivacySettingsButton", in: window)
        XCTAssertEqual(controller.openedSystemURLs, [OnboardingWindowController.privacySettingsURL])
        // Choosing another browser or a retry hides the card again.
        try FileManager.default.setAttributes([.posixPermissions: 0o644],
                                              ofItemAtPath: support(home, "Google/Chrome/Default/Bookmarks").path)
        press("aere.onboarding.retryImportButton", in: window)
        let status = await waitForImport(controller)
        XCTAssertTrue(status.hasPrefix("Imported"), status)
        XCTAssertTrue(card.isHidden)
    }

    func partTilesAreUniqueFitTheirCardAndWorkUnderReduceMotion() async throws {
        let home = try everyBrowserHome_QA()
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument, "--reduce-motion"])
        let window = try onboardingWindow(controller)
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.count, BrowserKind.allCases.count)
        settle(controller)
        let tiles = controller.importPanel.tiles
        XCTAssertEqual(Set(tiles.map { $0.accessibilityIdentifier() }).count, tiles.count, "tile ids are unique")
        XCTAssertEqual(Set(tiles.map { $0.accessibilityLabel() ?? "" }).count, tiles.count, "tile labels are unique")
        let font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
        for tile in tiles {
            let width = (tile.browser.kind.displayName as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThan(width, tile.bounds.width - 12 - AereTheme.shadowOffset - 6,
                              "\(tile.browser.kind.rawValue)'s name must fit its card")
            XCTAssertNotNil(driver.findView(identifier: "aere.onboarding.browser.\(tile.browser.kind.rawValue)", in: window))
            XCTAssertEqual(tile.iconSource, .fallback)
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            for tile in tiles {
                tile.displayIfNeeded()
                let bitmap = try XCTUnwrap(driver.captureBitmap(for: tile))
                XCTAssertGreaterThan(bitmap.pixelsWide, 0)
            }
        }
    }

    func partReplayedImportListFromTheRunningBrowserShowsEveryIcon() async throws {
        // The Command Bar's "Import from Another Browser" and Settings open the same panel over a browser window.
        let home = try everyBrowserHome_QA()
        relaunchSession(storageID: nil, arguments: ["--skip-onboarding", home.launchArgument,
                                                    "--onboarding-manual-clock"])
        let controller = try XCTUnwrap(AereAppController.shared.presentOnboarding(replay: true, startAt: .importData))
        defer { controller.shutDown() }
        let found = await waitForDetection(controller)
        XCTAssertEqual(found.count, BrowserKind.allCases.count)
        settle(controller)
        XCTAssertEqual(controller.importPanel.tiles.count, BrowserKind.allCases.count)
        for tile in controller.importPanel.tiles {
            tile.displayIfNeeded()
            XCTAssertNotNil(driver.captureBitmap(for: tile), tile.browser.kind.rawValue)
            XCTAssertEqual(tile.iconSource, .fallback)
        }
    }

    func partImportingZenTwiceAndRelaunchKeepsEverythingOnce() async throws {
        let home = try makeHome { try $0.addZen() }
        let storage = UUID()
        let controller = try launchOnboarding(storageID: storage, scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        press("aere.onboarding.importButton", in: window)
        let first = await waitForImport(controller)
        XCTAssertEqual(first, "Imported 2 Spaces with 5 pinned tabs, 3 bookmarks and 2 history entries from Zen.")
        // (K4) A second press while idle adds nothing: the Spaces, their pinned tabs, the "From Zen" folder and the
        // history are all already here.
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let spacesBefore = workspace.spaces.count
        let pinnedBefore = workspace.items.values.filter { $0.section == .pinned }.count
        press("aere.onboarding.importButton", in: window)
        let second = await waitForImport(controller)
        XCTAssertEqual(second, "Nothing new to import from Zen. Already here: 2 Spaces, 5 pinned tabs, 3 bookmarks and 2 history entries.")
        let names = workspace.spaces.map(\.name)
        XCTAssertEqual(names.filter { $0.hasPrefix("Research") }.count, 1, "\(names)")
        XCTAssertEqual(workspace.spaces.count, spacesBefore)
        XCTAssertEqual(workspace.items.values.filter { $0.section == .pinned }.count, pinnedBefore)
        let store = try XCTUnwrap(AereAppController.shared.store)
        let hits = await store.searchHistory(profileID: controller.targetSpace.profileID, text: "echidna", limit: 10)
        XCTAssertEqual(hits.count, 1, "History is merged by address, never doubled")
        let spaceCount = workspace.spaces.count
        let pinnedCount = workspace.items.values.filter { $0.section == .pinned }.count
        controller.shutDown()

        relaunchSession(storageID: storage, arguments: ["--skip-onboarding"])
        let reloaded = await waitUntilAsync(timeout: 8) {
            AereAppController.shared.workspace?.spaces.count == spaceCount
        }
        XCTAssertTrue(reloaded, "Imported Spaces persisted")
        let after = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertEqual(after.items.values.filter { $0.section == .pinned }.count, pinnedCount, "no duplicates after relaunch")

        // (K4) Where the Spaces came from survives the relaunch: a third import still finds them.
        let again = try launchOnboarding(storageID: storage, scene: "import", extraArguments: [home.launchArgument])
        _ = await waitForDetection(again)
        settle(again)
        press("aere.onboarding.importButton", in: try onboardingWindow(again))
        let third = await waitForImport(again)
        XCTAssertTrue(third.hasPrefix("Nothing new to import from Zen."), third)
        let final = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertEqual(final.spaces.count, spaceCount)
        XCTAssertEqual(final.items.values.filter { $0.section == .pinned }.count, pinnedCount)
    }

    func partClosingOnboardingMidImportAppliesNothingAndDoesNotCrash() async throws {
        let home = try makeHome { try $0.addZen() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let before = workspace.spaces.count
        press("aere.onboarding.importButton", in: window)
        // Same turn: the window goes away before the background read answers.
        controller.shutDown()
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(workspace.spaces.count, before, "A cancelled import creates no Spaces")
        // A second import while one is running is ignored, never run twice.
    }

    func partSecondPressWhileAnImportRunsIsIgnored() async throws {
        let home = try makeHome { try $0.addZen() }
        let controller = try launchOnboarding(scene: "import", extraArguments: [home.launchArgument])
        let window = try onboardingWindow(controller)
        _ = await waitForDetection(controller)
        settle(controller)
        let zen = try XCTUnwrap(controller.detectedBrowsers?.first { $0.kind == .zen })
        controller.importBrowser(zen, profileID: nil)
        controller.importBrowser(zen, profileID: nil)
        press("aere.onboarding.importButton", in: window)
        _ = await waitForImport(controller)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertEqual(workspace.spaces.filter { $0.name.hasPrefix("Research") }.count, 1, "one import ran")
    }

}
