//
//  AIExtrasE2ETests+Downloads.swift
//  Aere BrowserE2ETests
//
//  (AI extras, Tidy Downloads — docs/features/m16-ai-extras.md) Real downloads through WebKit and `DownloadCenter` from
//  fixture routes, started by clicking a link on a page with a chosen title. The model is the fake with a realistic delay.
//

@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
extension AIExtrasE2ETests {
    // MARK: Helpers

    private var tidier: DownloadTidier { get throws { try engine.downloads.tidier } }

    private func outcome(_ item: DownloadItem) throws -> DownloadTidier.Outcome? { try tidier.outcomes[item.id] }

    private func escapedHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    private func registerDownload(_ path: String, name: String, size: Int = 2048, slow: Bool = false) {
        fixtureServer.registerRoute(path) { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                                                headers: ["Content-Disposition": "attachment; filename=\"\(name)\""],
                                                body: Data(repeating: 7, count: size),
                                                trickle: slow ? 2.0 : 0, chunks: slow ? 20 : 1)
        }
    }

    /// Opens a page titled `title` with a link to `path` in `browser`, clicks it, and returns the new download item.
    @discardableResult
    private func startDownload(_ path: String, title: String, in browser: BrowserWindowController? = nil) async throws -> DownloadItem {
        let browser = try browser ?? self.browser
        let downloads = try engine.downloads
        let page = "/tidy/page-\(UUID().uuidString.prefix(8))"
        let heading = escapedHTML(title)
        fixtureServer.registerRoute(page) { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>\(heading)</title></head><body><a id=\"dl\" href=\"\(path)\">get</a></body></html>")
        }
        let tab = browser.openTab(url: fixtureURL(page))
        let loaded = await waitUntil(timeout: 10) { !tab.state.isLoading && tab.state.url != nil && !tab.state.title.isEmpty }
        XCTAssertTrue(loaded, "page loaded")
        let before = downloads.items.count
        try await evaluateJavaScript("setTimeout(() => document.getElementById('dl').click(), 0); 0", in: webView(of: tab))
        let started = await waitUntil(timeout: 10) { downloads.items.count == before + 1 }
        XCTAssertTrue(started, "download started")
        return try XCTUnwrap(downloads.items.last)
    }

    private func expectFinished(_ item: DownloadItem) async {
        let done = await waitUntil(timeout: 15) { item.status == .finished }
        XCTAssertTrue(done, "download finished")
    }

    private func expectSettled(_ item: DownloadItem, timeout: TimeInterval = 10) async {
        let tidier = try? self.tidier
        let done = await waitUntil(timeout: timeout) { tidier?.outcomes[item.id] != nil }
        XCTAssertTrue(done, "tidy pass ended")
    }

    private var engine: WebKitTabEngine {
        get throws { try XCTUnwrap(try browser.engine as? WebKitTabEngine) }
    }

    private func startTidySession(arguments: [String] = [], tidyOn: Bool = true) {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"] + arguments)
        enableAI(features: [.tidyDownloads: tidyOn])
    }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private var downloadsFolder: URL { AereAppController.shared.launchOptions.downloadsDirectory }

    private var longTitle: String { "Kyoto temple photos and the best autumn walking routes around Fushimi Inari shrine" }

    // MARK: Rules

    func testTidyDownloadsRulesRenameUglyNamesAndLeaveReadableOnesAlone() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_8841.jpg", name: "IMG_20261207_8841.jpg")
        registerDownload("/tidy/IMG_0042.JPG", name: "IMG_0042.JPG")
        registerDownload("/bank/statements/2026-11/f8a1c3e9.pdf", name: "f8a1c3e9.pdf")
        registerDownload("/tidy/report.pdf", name: "report.pdf")
        registerDownload("/tidy/archive.tar.gz", name: "9f8e7d6c5b4a.tar.gz")
        registerDownload("/tidy/noext", name: "d41d8cd98f00")
        let downloads = try engine.downloads
        fakeAI.setDelay(.milliseconds(300), for: .downloadNameGuided)

        let photo = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos")
        await expectSettled(photo)
        XCTAssertEqual(photo.filename, "Kyoto temple photos.jpg")
        XCTAssertEqual(photo.originalFilename, "IMG_20261207_8841.jpg")
        XCTAssertEqual(try outcome(photo), .renamedByRules)

        // The original extension is kept exactly (case included), and a second file of the same title gets a number.
        let upper = try await startDownload("/tidy/IMG_0042.JPG", title: "Kyoto temple photos")
        await expectSettled(upper)
        XCTAssertEqual(upper.filename, "Kyoto temple photos (2).JPG")

        // No usable title: the address words name it.
        let statement = try await startDownload("/bank/statements/2026-11/f8a1c3e9.pdf", title: "Untitled")
        await expectSettled(statement)
        XCTAssertEqual(statement.filename, "Statements 2026-11.pdf")

        // Double extensions stay whole; an extension-less file stays extension-less.
        let archive = try await startDownload("/tidy/archive.tar.gz", title: "Release notes | Example")
        await expectSettled(archive)
        XCTAssertEqual(archive.filename, "Release notes.tar.gz")
        let bare = try await startDownload("/tidy/noext", title: "Meeting minutes")
        await expectSettled(bare)
        XCTAssertEqual(bare.filename, "Meeting minutes")

        // Already readable: untouched, no original remembered.
        let report = try await startDownload("/tidy/report.pdf", title: "Quarterly figures")
        await expectSettled(report)
        XCTAssertEqual(report.filename, "report.pdf")
        XCTAssertNil(report.originalFilename)
        XCTAssertEqual(try outcome(report), .alreadyReadable)

        XCTAssertTrue(fakeAI.requests.isEmpty, "Rules made every name: no model request")
        XCTAssertEqual(names(in: downloadsFolder), ["Kyoto temple photos (2).JPG", "Kyoto temple photos.jpg", "Meeting minutes",
                                                    "Release notes.tar.gz", "Statements 2026-11.pdf", "report.pdf"])
        XCTAssertEqual(downloads.items.filter { $0.status == .finished }.count, 6)
    }

    func testTidyDownloadsNeverRenamesWhileTheFileIsStillBeingWritten() async throws {
        startTidySession()
        registerDownload("/tidy/slow.bin", name: "f8a1c3e9.bin", size: 60_000, slow: true)
        let item = try await startDownload("/tidy/slow.bin", title: "Quarterly report")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(item.status, .inProgress)
        XCTAssertEqual(item.filename, "f8a1c3e9.bin")
        XCTAssertNil(try outcome(item))
        await expectFinished(item)
        await expectSettled(item)
        XCTAssertEqual(item.filename, "Quarterly report.bin")
        XCTAssertEqual(names(in: downloadsFolder), ["Quarterly report.bin"])
    }

    // MARK: Model

    func testTidyDownloadsModelNamesLongTitlesAndItsAnswerIsValidated() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_8841.jpg", name: "IMG_20261207_8841.jpg")
        fakeAI.setDelay(.milliseconds(500), for: .downloadNameGuided)
        fakeAI.respond(to: .downloadNameGuided, with: .json(#"{"name":"Kyoto temple photos.jpg"}"#))

        let item = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: longTitle)
        await expectFinished(item)
        let asked = await waitUntil(timeout: 5) { !self.fakeAI.requests.isEmpty }
        XCTAssertTrue(asked)
        XCTAssertEqual(item.filename, "IMG_20261207_8841.jpg", "Not renamed while the model works")
        await expectSettled(item)
        XCTAssertEqual(item.filename, "Kyoto temple photos.jpg", "The extension the model added is dropped, the original one kept")
        XCTAssertEqual(try outcome(item), .renamedByModel)
        let request = try XCTUnwrap(fakeAI.requests.first)
        XCTAssertEqual(request.feature, .tidyDownloads)
        XCTAssertEqual(request.kind, .automatic)
        XCTAssertEqual(request.priority, .automatic)
        XCTAssertTrue(request.isGuided)
        XCTAssertEqual(request.untrusted.map(\.label), ["file name", "address words", "page title"])
        XCTAssertFalse(request.trusted.contains("Kyoto"), "Page text never sits in the trusted task")
        XCTAssertFalse(request.rendered.contains("?"), "No query text")

        // A name with an invented word, a path, or an id is refused; the file keeps its name.
        for answer in ["Kyoto garden secrets", "../../etc/passwd", "f8a1c3e9", "a", ""] {
            fakeAI.respond(to: .downloadNameGuided, with: .json(#"{"name":"\#(answer)"}"#))
            registerDownload("/tidy/IMG_20261207_9999.jpg", name: "IMG_20261207_9999.jpg")
            let other = try await startDownload("/tidy/IMG_20261207_9999.jpg", title: longTitle)
            await expectSettled(other, timeout: 15)
            XCTAssertEqual(try outcome(other), .invalidName, "answer \(answer)")
            XCTAssertEqual(other.filename.hasPrefix("IMG_20261207_9999"), true)
            XCTAssertNil(other.originalFilename)
        }
        // A malformed answer is a failure, not a rename.
        fakeAI.respond(to: .downloadNameGuided, with: .json("{}"))
        let broken = try await startDownload("/tidy/IMG_20261207_9999.jpg", title: longTitle)
        await expectSettled(broken, timeout: 15)
        XCTAssertEqual(try outcome(broken), .modelFailed)
    }

    func testTidyDownloadsRulesOnlyWhenPowerIsRestrictedAndNothingWhenOff() async throws {
        startTidySession(arguments: ["--ai-on-battery", "--ai-battery-percent=20"])
        registerDownload("/tidy/IMG_20261207_8841.jpg", name: "IMG_20261207_8841.jpg")
        // Short title: the rules rename it with no model, even on a low battery.
        let quick = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos")
        await expectSettled(quick)
        XCTAssertEqual(quick.filename, "Kyoto temple photos.jpg")
        // A long title would need the model: refused by the battery rule, nothing renamed, no request.
        let slow = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: longTitle)
        await expectSettled(slow)
        XCTAssertEqual(try outcome(slow), .modelRefused)
        XCTAssertEqual(slow.filename, "IMG_20261207_8841.jpg")
        XCTAssertTrue(fakeAI.requests.isEmpty)

        // The feature switch off, then the master switch off: nothing is considered at all.
        enableAI(features: [.tidyDownloads: false])
        let off = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos")
        await expectFinished(off)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(try outcome(off))
        XCTAssertEqual(off.filename.hasPrefix("IMG_20261207_8841"), true)
        enableAI(features: [.tidyDownloads: true])
        enableAI(false)
        let masterOff = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos")
        await expectFinished(masterOff)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(try outcome(masterOff))
        XCTAssertEqual(masterOff.filename.hasPrefix("IMG_20261207_8841"), true)
        XCTAssertTrue(fakeAI.requests.isEmpty)
    }

    // MARK: Skips

    func testTidyDownloadsSkipsAFileThatMovedChangedOrWasOpenedBeforeTheRenameLands() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_8841.jpg", name: "IMG_20261207_8841.jpg")
        fakeAI.setDelay(.milliseconds(900), for: .downloadNameGuided)
        fakeAI.respond(to: .downloadNameGuided, with: .json(#"{"name":"Kyoto temple photos"}"#))
        let downloads = try engine.downloads

        func pending() async throws -> DownloadItem {
            let item = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: longTitle)
            await expectFinished(item)
            XCTAssertNil(try outcome(item), "The model is still working")
            return item
        }
        // Moved by the user.
        let moved = try await pending()
        let movedTo = downloadsFolder.appendingPathComponent("moved.jpg")
        try FileManager.default.moveItem(at: try XCTUnwrap(moved.destination), to: movedTo)
        await expectSettled(moved, timeout: 15)
        XCTAssertEqual(try outcome(moved), .fileChanged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedTo.path))
        // Deleted.
        let deleted = try await pending()
        try FileManager.default.removeItem(at: try XCTUnwrap(deleted.destination))
        await expectSettled(deleted, timeout: 15)
        XCTAssertEqual(try outcome(deleted), .fileChanged)
        // Changed (appended to).
        let changed = try await pending()
        let handle = try FileHandle(forWritingTo: try XCTUnwrap(changed.destination))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        await expectSettled(changed, timeout: 15)
        XCTAssertEqual(try outcome(changed), .fileChanged)
        XCTAssertTrue(changed.filename.hasPrefix("IMG_20261207_8841"))
        // Opened, and Shown in Finder.
        let opened = try await pending()
        downloads.open(opened)
        await expectSettled(opened, timeout: 15)
        XCTAssertEqual(try outcome(opened), .openedMeanwhile)
        let revealed = try await pending()
        downloads.reveal(revealed)
        await expectSettled(revealed, timeout: 15)
        XCTAssertEqual(try outcome(revealed), .openedMeanwhile)
        // Taken off the list.
        let removed = try await pending()
        let removedPath = try XCTUnwrap(removed.destination)
        downloads.remove(removed)
        await expectSettled(removed, timeout: 15)
        XCTAssertEqual(try outcome(removed), .removedMeanwhile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: removedPath.path))
        XCTAssertFalse(names(in: downloadsFolder).contains { $0.hasPrefix("Kyoto") })
    }

    func testTidyDownloadsLeavesChosenLocationsAndIncognitoDownloadsAlone() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_8841.jpg", name: "IMG_20261207_8841.jpg")
        let chosenFolder = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-chosen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: chosenFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: chosenFolder) }
        let engine = try self.engine
        AereSettings.shared.setAskWhereToSaveDownloads(true)
        engine.savePanelResponder = { request in chosenFolder.appendingPathComponent(request.suggestedFilename) }
        let asked = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos")
        await expectSettled(asked)
        XCTAssertEqual(try outcome(asked), .askedWhereToSave)
        XCTAssertEqual(names(in: chosenFolder), ["IMG_20261207_8841.jpg"])
        AereSettings.shared.setAskWhereToSaveDownloads(false)

        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateItem = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos", in: incognito)
        XCTAssertTrue(privateItem.isPrivate)
        await expectSettled(privateItem)
        XCTAssertEqual(try outcome(privateItem), .privateDownload)
        XCTAssertEqual(names(in: downloadsFolder), ["IMG_20261207_8841.jpg"])
        XCTAssertTrue(fakeAI.requests.isEmpty)
    }

    // MARK: Hostile text

    func testTidyDownloadsHostileTitlesAndAddressesGiveSafeNames() async throws {
        startTidySession()
        let titles = ["../../x", "/", "\u{202E}fdp.exe invoice", String(repeating: "Long title ", count: 100), "🔥🔥🔥 Holiday 🏖️ photos",
                      ".hidden", "..", "con:aux\\nul", "Photos\u{0}\u{7}\nfrom Rome"]
        for (index, title) in titles.enumerated() {
            let path = "/tidy/IMG_2026120\(index)_8841.jpg"
            registerDownload(path, name: "IMG_2026120\(index)_8841.jpg")
            let item = try await startDownload(path, title: title)
            await expectSettled(item)
            let destination = try XCTUnwrap(item.destination)
            XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL, downloadsFolder.standardizedFileURL, "title \(index)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
            let name = item.filename
            XCTAssertFalse(name.contains("/") || name.contains("\\") || name.contains(":"), name)
            XCTAssertFalse(name.hasPrefix("."), name)
            XCTAssertFalse(name.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }, name)
            XCTAssertTrue(name.hasSuffix(".jpg"), name)
            XCTAssertLessThanOrEqual((name as NSString).deletingPathExtension.count, DownloadNaming.maxBaseCharacters + 5, "room for \" (2)\"")
            XCTAssertFalse(name.contains("🔥"))
        }
        // Unit level: the naming rules on their own.
        let inputs = DownloadNaming.inputs(originalName: "f8a1c3e9.pdf", sourceURL: URL(string: "https://bank.example/statements/2026-11?token=9f8e7d6c5b4a3210aabbccddeeff0011"),
                                           pageTitle: nil)
        XCTAssertEqual(inputs.hostLabel, "bank")
        XCTAssertEqual(inputs.pathPhrase, "statements 2026-11")
        XCTAssertEqual(DownloadNaming.plan(inputs), .rules("Bank statements 2026-11"))
        XCTAssertEqual(DownloadNaming.filename(base: "Bank statements 2026-11", originalName: "f8a1c3e9.pdf"), "Bank statements 2026-11.pdf")
        let longPath = DownloadNaming.inputs(originalName: "a1b2c3d4e5f6.zip", sourceURL: URL(string: "https://x.example/a1b2c3d4e5f6a1b2c3d4e5f6/files"), pageTitle: nil)
        XCTAssertEqual(longPath.pathPhrase, "files", "id-like segments never reach the rules or the model")
        for readable in ["report", "invoice_83747382", "Screenshot 2026-12-07 at 10.22.33", "Holiday photos 2026"] {
            XCTAssertTrue(DownloadNaming.isReadable(base: readable), readable)
        }
        for ugly in ["f8a1c3e9", "IMG_20261207_8841", "download (3)", "20261207", "a1b2c3d4e5f6a1b2c3d4e5f6", "deadbeefcafe"] {
            XCTAssertFalse(DownloadNaming.isReadable(base: ugly), ugly)
        }
        XCTAssertNil(DownloadNaming.validate("Invented words here", inputs: inputs))
        XCTAssertNil(DownloadNaming.validate(String(repeating: "statements ", count: 3) + "\u{202E}", inputs: DownloadNaming.inputs(originalName: "f8a1c3e9.pdf", sourceURL: nil, pageTitle: "unrelated")))
    }

    // MARK: Keep original name

    func testKeepOriginalNameFromTheDownloadsCard() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_8841.jpg", name: "IMG_20261207_8841.jpg")
        let browser = try self.browser
        let window = try XCTUnwrap(browser.window)
        let item = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos")
        await expectSettled(item)
        XCTAssertEqual(item.filename, "Kyoto temple photos.jpg")

        browser.showDownloads()
        let buttonID = "aere.downloadKeepOriginal.Kyoto temple photos.jpg"
        let shown = await waitUntil { self.driver.findView(identifier: buttonID, in: window).map { !$0.isHidden } ?? false }
        XCTAssertTrue(shown, "A renamed finished download offers its original name in the Downloads card")
        XCTAssertNotNil(driver.findView(identifier: "aere.downloadRevealButton.Kyoto temple photos.jpg", in: window),
                        "Show in Finder stays")
        XCTAssertTrue(driver.pressElement(identifier: buttonID, in: window))
        XCTAssertEqual(item.filename, "IMG_20261207_8841.jpg")
        XCTAssertNil(item.originalFilename)
        XCTAssertEqual(names(in: downloadsFolder), ["IMG_20261207_8841.jpg"])
        let hidden = await waitUntil {
            self.driver.findView(identifier: "aere.downloadKeepOriginal.IMG_20261207_8841.jpg", in: window).map(\.isHidden) ?? true
        }
        XCTAssertTrue(hidden, "The action is gone once the name is back")
        browser.dismissOverlay()
    }

    func testKeepOriginalNameFromTheLibraryRestoresItSafely() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_8841.jpg", name: "IMG_20261207_8841.jpg")
        let browser = try self.browser
        let window = try XCTUnwrap(browser.window)
        let downloads = try engine.downloads
        let item = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Kyoto temple photos")
        await expectSettled(item)
        XCTAssertEqual(item.filename, "Kyoto temple photos.jpg")

        browser.showLibrary()
        let rowID = "aere.libraryRow.downloads.\(item.id.uuidString)"
        let buttonID = "aere.library.download.keepOriginal.\(item.id.uuidString)"
        let shown = await waitUntil { self.driver.findView(identifier: rowID, in: window) != nil }
        XCTAssertTrue(shown)
        let row = try XCTUnwrap(driver.findView(identifier: rowID, in: window) as? LibraryRowView)
        XCTAssertEqual(row.titleLabel.stringValue, "Kyoto temple photos.jpg", "The Library shows the new name")
        XCTAssertNotNil(driver.findView(identifier: buttonID, in: window))

        // The original name is taken meanwhile: the restored one gets a number, nothing is overwritten.
        try Data("mine".utf8).write(to: downloadsFolder.appendingPathComponent("IMG_20261207_8841.jpg"))
        XCTAssertTrue(driver.pressElement(identifier: buttonID, in: window))
        XCTAssertEqual(item.filename, "IMG_20261207_8841 (2).jpg")
        XCTAssertNil(item.originalFilename)
        XCTAssertEqual(names(in: downloadsFolder), ["IMG_20261207_8841 (2).jpg", "IMG_20261207_8841.jpg"])
        XCTAssertEqual(try String(contentsOf: downloadsFolder.appendingPathComponent("IMG_20261207_8841.jpg"), encoding: .utf8), "mine")
        let updated = await waitUntil { (self.driver.findView(identifier: rowID, in: window) as? LibraryRowView)?.titleLabel.stringValue == "IMG_20261207_8841 (2).jpg" }
        XCTAssertTrue(updated, "The Library row follows the restore")
        let gone = await waitUntil { self.driver.findView(identifier: buttonID, in: window) == nil }
        XCTAssertTrue(gone, "The action is gone once the name is back")
        XCTAssertEqual(try outcome(item), .renamedByRules)
        XCTAssertFalse(downloads.restoreOriginalName(item), "Nothing left to restore")

        // A file moved away meanwhile is not touched by the restore.
        let second = try await startDownload("/tidy/IMG_20261207_8841.jpg", title: "Nara deer park")
        await expectSettled(second)
        XCTAssertEqual(second.filename, "Nara deer park.jpg")
        let away = downloadsFolder.appendingPathComponent("elsewhere.jpg")
        try FileManager.default.moveItem(at: try XCTUnwrap(second.destination), to: away)
        XCTAssertFalse(downloads.restoreOriginalName(second))
        XCTAssertEqual(second.filename, "Nara deer park.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: away.path))
        browser.dismissOverlay()
        AereMotion.finishAll()
    }

    // MARK: QA round: races, swaps, bursts

    func testTidyDownloadsTwoFinishingTogetherAndARunningNamesakeGetDistinctNames() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_1111.jpg", name: "IMG_20261207_1111.jpg", size: 30_000, slow: true)
        registerDownload("/tidy/IMG_20261207_2222.jpg", name: "IMG_20261207_2222.jpg", size: 30_000, slow: true)
        registerDownload("/tidy/holder.jpg", name: "Kyoto temple photos.jpg", size: 60_000, slow: true)
        // A running download that already holds the name the tidy files would take.
        let holder = try await startDownload("/tidy/holder.jpg", title: "Holder")
        let first = try await startDownload("/tidy/IMG_20261207_1111.jpg", title: "Kyoto temple photos")
        let second = try await startDownload("/tidy/IMG_20261207_2222.jpg", title: "Kyoto temple photos")
        await expectFinished(first)
        await expectFinished(second)
        await expectSettled(first, timeout: 15)
        await expectSettled(second, timeout: 15)
        await expectFinished(holder)
        let all = [holder.filename, first.filename, second.filename]
        XCTAssertEqual(Set(all).count, 3, "three distinct names: \(all)")
        XCTAssertEqual(holder.filename, "Kyoto temple photos.jpg", "The download that held the name keeps it")
        XCTAssertEqual(names(in: downloadsFolder).count, 3, "nothing overwritten")
        for item in [holder, first, second] {
            XCTAssertEqual(FileSignature(of: try XCTUnwrap(item.destination)) != nil, true)
        }
    }

    func testTidyDownloadsCancelledDownloadIsNeverRenamed() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_3333.jpg", name: "IMG_20261207_3333.jpg", size: 60_000, slow: true)
        let item = try await startDownload("/tidy/IMG_20261207_3333.jpg", title: "Kyoto temple photos")
        try await Task.sleep(for: .milliseconds(500))
        try engine.downloads.cancel(item)
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(item.status, .cancelled)
        XCTAssertNil(try outcome(item), "No tidy pass for a download that never finished")
        XCTAssertNil(item.originalFilename)
        XCTAssertEqual(names(in: downloadsFolder), [])
    }

    func testTidyDownloadsNeverFollowsASymlinkOrDirectorySwappedInBeforeTheRename() async throws {
        startTidySession()
        fakeAI.setDelay(.milliseconds(700), for: .downloadNameGuided)
        fakeAI.respond(to: .downloadNameGuided, with: .json(#"{"name":"Kyoto temple photos"}"#))
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("aere-outside-\(UUID().uuidString)")
        try Data("precious".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        for (index, variant) in ["symlink", "directory", "hardlink-replaced"].enumerated() {
            let name = "IMG_20261207_44\(index)4.jpg"
            registerDownload("/tidy/\(name)", name: name)
            let item = try await startDownload("/tidy/\(name)", title: longTitle)
            await expectFinished(item)
            let path = try XCTUnwrap(item.destination)
            try FileManager.default.removeItem(at: path)
            switch variant {
            case "symlink": try FileManager.default.createSymbolicLink(at: path, withDestinationURL: outside)
            case "directory": try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            default: try FileManager.default.linkItem(at: outside, to: path)
            }
            await expectSettled(item, timeout: 15)
            XCTAssertEqual(try outcome(item), .fileChanged, variant)
            XCTAssertEqual(item.filename, name, variant)
            XCTAssertNil(item.originalFilename, variant)
            XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "precious", variant)
            XCTAssertFalse(names(in: downloadsFolder).contains { $0.hasPrefix("Kyoto") }, variant)
            try? FileManager.default.removeItem(at: path)
        }
    }

    func testKeepOriginalNameDoesNotClobberAFileRenamedOrEditedInFinderAndOpenUsesTheNewPath() async throws {
        startTidySession()
        registerDownload("/tidy/IMG_20261207_5555.jpg", name: "IMG_20261207_5555.jpg")
        let downloads = try engine.downloads
        let item = try await startDownload("/tidy/IMG_20261207_5555.jpg", title: "Kyoto temple photos")
        await expectSettled(item)
        XCTAssertEqual(item.filename, "Kyoto temple photos.jpg")
        downloads.open(item)
        XCTAssertEqual(downloads.openedURLs.last?.lastPathComponent, "Kyoto temple photos.jpg", "Open uses the new path")
        // Renamed in Finder: the tidy path is gone, nothing is restored over anything.
        let mine = downloadsFolder.appendingPathComponent("my own name.jpg")
        try FileManager.default.moveItem(at: downloadsFolder.appendingPathComponent("Kyoto temple photos.jpg"), to: mine)
        try Data("another".utf8).write(to: downloadsFolder.appendingPathComponent("Kyoto temple photos.jpg"))
        XCTAssertFalse(downloads.restoreOriginalName(item))
        XCTAssertEqual(names(in: downloadsFolder), ["Kyoto temple photos.jpg", "my own name.jpg"])
        XCTAssertEqual(try String(contentsOf: downloadsFolder.appendingPathComponent("Kyoto temple photos.jpg"), encoding: .utf8), "another")
        XCTAssertEqual(item.originalFilename, "IMG_20261207_5555.jpg", "Still remembered; nothing was done")
    }

    func testTidyDownloadsBurstKeepsModelJobsBoundedAndDoesNotRetroTidyOlderDownloads() async throws {
        startTidySession()
        let downloads = try engine.downloads
        fakeAI.setDelay(.milliseconds(800), for: .downloadNameGuided)
        fakeAI.respond(to: .downloadNameGuided, with: .json(#"{"name":"Kyoto temple photos"}"#))
        let tidier = try self.tidier
        var items: [DownloadItem] = []
        for index in 0..<40 {
            let url = downloadsFolder.appendingPathComponent("IMG_20261207_\(7000 + index).jpg")
            try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
            let item = DownloadItem(sourceURL: URL(string: "http://127.0.0.1/tidy/photos/kyoto"), pageTitle: longTitle)
            item.destination = url
            item.filename = url.lastPathComponent
            item.status = .finished
            item.finishedSignature = FileSignature(of: url)
            items.append(item)
            tidier.consider(item)
        }
        let busy = items.filter { tidier.outcomes[$0.id] == .modelBusy }.count
        XCTAssertEqual(busy, 40 - DownloadTidier.maxPendingModelJobs, "only the cap's worth of jobs wait; the rest end at once")
        let settled = await waitUntil(timeout: 30) { items.allSatisfy { tidier.outcomes[$0.id] != nil } }
        XCTAssertTrue(settled)
        XCTAssertLessThanOrEqual(fakeAI.requests.count, DownloadTidier.maxPendingModelJobs)
        // Not on the list, so a late answer ends removedMeanwhile and renames nothing.
        XCTAssertEqual(items.filter { tidier.outcomes[$0.id] == .removedMeanwhile }.count, DownloadTidier.maxPendingModelJobs)
        XCTAssertEqual(names(in: downloadsFolder).filter { $0.hasPrefix("Kyoto") }.count, 0)
        XCTAssertTrue(downloads.items.isEmpty)

        // Switch on AFTER a download finished: nothing is retroactive (documented).
        enableAI(features: [.tidyDownloads: false])
        registerDownload("/tidy/IMG_20261207_8888.jpg", name: "IMG_20261207_8888.jpg")
        let later = try await startDownload("/tidy/IMG_20261207_8888.jpg", title: "Kyoto temple photos")
        await expectFinished(later)
        enableAI(features: [.tidyDownloads: true])
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(later.filename, "IMG_20261207_8888.jpg")
        XCTAssertNil(tidier.outcomes[later.id])
    }

    func testTidyNamesKeepTheTrueExtensionAndFitTheFilesystem() async throws {
        // Hostile and very long names, unit level.
        XCTAssertEqual(DownloadNaming.filename(base: "Invoice PDF", originalName: "f8a1c3e9b2d4.exe"), "Invoice PDF.exe")
        XCTAssertEqual(DownloadNaming.filename(base: "Invoice", originalName: "f8a1c3e9b2d4.pdf.exe"), "Invoice.exe")
        let wide = String(repeating: "\u{20000}", count: 80)  // 4 bytes each
        let ext = "abcdefghijklmnopqrstuvwxyz"
        let long = DownloadNaming.filename(base: wide, originalName: "a1b2c3d4e5f6.\(ext)")
        XCTAssertLessThanOrEqual(long.utf8.count, DownloadNaming.maxFilenameBytes)
        XCTAssertTrue(long.hasSuffix(".\(ext)"), "the extension is never cut")
        let sanitized = DownloadCenter.sanitizedFilename(long)
        XCTAssertTrue(sanitized.hasSuffix(".\(ext)"))
        // An extension that leaves no room: refused by the tidier's own length check, never truncated.
        let hugeExt = String(repeating: "e", count: 250)
        XCTAssertGreaterThan(DownloadNaming.filename(base: "Invoice", originalName: "a1b2c3d4e5f6.\(hugeExt)").utf8.count, DownloadNaming.maxFilenameBytes)
        // Bidi and path characters never survive the cleaning.
        XCTAssertEqual(DownloadNaming.cleaned("invoice\u{202E}fdp/..\\x\u{0}"), "invoicefdpx")
        XCTAssertNil(DownloadNaming.validate(".pdf", inputs: DownloadNaming.inputs(originalName: "f8a1c3e9.exe", sourceURL: nil, pageTitle: nil)))
    }

    func testTidyDownloadsNFDTitleCollidesWithNFCFileAndGetsANumber() async throws {
        startTidySession()
        try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: downloadsFolder.appendingPathComponent("Caf\u{E9} menu.jpg"))
        registerDownload("/tidy/IMG_20261207_6666.jpg", name: "IMG_20261207_6666.jpg")
        let item = try await startDownload("/tidy/IMG_20261207_6666.jpg", title: "Cafe\u{301} menu")
        await expectSettled(item)
        XCTAssertEqual(try String(contentsOf: downloadsFolder.appendingPathComponent("Caf\u{E9} menu.jpg"), encoding: .utf8), "existing")
        XCTAssertTrue(item.filename.hasSuffix("(2).jpg"), item.filename)
        XCTAssertEqual(names(in: downloadsFolder).count, 2)
    }
}
