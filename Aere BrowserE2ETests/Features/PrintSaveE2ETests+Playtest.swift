@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Play-test sweep 2026-12-13) Downloads that fail or land somewhere other than the Downloads folder.
extension PrintSaveE2ETests {
    /// A download that fails mid-stream (the server announced 4 MB and hung up after 64 KB) leaves no cut-off file
    /// under its real name in the Downloads folder, and the download tag says it failed instead of folding away.
    func testAFailedDownloadLeavesNoPartialFileAndSaysSo() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let downloads = browser.engine.downloads
        let folder = AereAppController.shared.launchOptions.downloadsDirectory
        let tag = try XCTUnwrap(driver.findView(identifier: "aere.downloadTag", in: window) as? DownloadTagView)
        XCTAssertFalse(AereSettings.shared.askWhereToSaveDownloads)

        browser.openTab(url: fixtureURL("/qa/fail.bin"))
        let failed = await waitUntil(timeout: 15) {
            if case .failed = downloads.items.last?.status { return true } else { return false }
        }
        XCTAssertTrue(failed, "The truncated download fails (got \(String(describing: downloads.items.last?.status)))")
        let item = try XCTUnwrap(downloads.items.last)
        let destination = try XCTUnwrap(item.destination)
        XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL.path, folder.standardizedFileURL.path)
        let gone = await waitUntil(timeout: 3) { !FileManager.default.fileExists(atPath: destination.path) }
        XCTAssertTrue(gone, "No cut-off \(destination.lastPathComponent) is left in Downloads looking complete")

        let said = await waitUntil(timeout: 3) { tag.stateDescription != "hidden" && tag.content?.title == "Download failed" }
        XCTAssertTrue(said, "The tag says the download failed: \(tag.stateDescription) \(String(describing: tag.content))")
        XCTAssertEqual(tag.content?.detail, "fail.bin")
        saveSnapshot(window: window, "playtest-download-failed")

        // A second failure gets its own row and still leaves nothing behind.
        browser.openTab(url: fixtureURL("/qa/fail.bin"))
        let again = await waitUntil(timeout: 15) {
            downloads.items.count >= 2 && { if case .failed = downloads.items.last?.status { return true } else { return false } }()
        }
        XCTAssertTrue(again)
        let second = try XCTUnwrap(downloads.items.last?.destination)
        let secondGone = await waitUntil(timeout: 3) { !FileManager.default.fileExists(atPath: second.path) }
        XCTAssertTrue(secondGone)

        // A failure while another download keeps running stays up: the other one's progress doesn't wipe it.
        browser.openTab(url: fixtureURL("/qa/good.bin?slow=1"))
        let slowRunning = await waitUntil(timeout: 10) { downloads.items.last?.status == .inProgress }
        XCTAssertTrue(slowRunning)
        let slow = try XCTUnwrap(downloads.items.last)
        let failuresBefore = downloads.items.filter { $0.status.isFailure }.count
        browser.openTab(url: fixtureURL("/qa/fail.bin"))
        let thirdFailed = await waitUntil(timeout: 15) { downloads.items.filter { $0.status.isFailure }.count == failuresBefore + 1 }
        XCTAssertTrue(thirdFailed)
        let shown = await waitUntil(timeout: 3) { tag.content?.title == "Download failed" }
        XCTAssertTrue(shown, "\(String(describing: tag.content))")
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(slow.status, .inProgress, "The slow one is still running")
        XCTAssertEqual(tag.content?.title, "Download failed", "Still says so while the other one runs")
        downloads.cancel(slow)
    }

    /// "Ask where to save" into another folder: the tag names that folder, not "Downloads".
    func testTheDownloadTagNamesTheFolderTheFileWentTo() async throws {
        try freshOutputFolder()
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let browser = try browser
        let engine = try engine
        let downloads = engine.downloads
        let tag = try XCTUnwrap(driver.findView(identifier: "aere.downloadTag", in: window) as? DownloadTagView)
        AereSettings.shared.setAskWhereToSaveDownloads(true)
        defer { AereSettings.shared.setAskWhereToSaveDownloads(false) }
        answerPanels(engine) { _ in "chosen.bin" }

        browser.openTab(url: fixtureURL("/qa/good.bin"))
        let finished = await waitUntil(timeout: 10) { downloads.items.last?.status == .finished }
        XCTAssertTrue(finished)
        let done = await waitUntil { tag.stateDescription == "done" }
        XCTAssertTrue(done)
        let folderName = FileManager.default.displayName(atPath: outputFolder.path)
        XCTAssertEqual(tag.content?.title, "Saved to \(folderName)", "Not \"Saved to Downloads\" for a file saved elsewhere")
        XCTAssertEqual(files(), ["chosen.bin"])
    }

    /// (Decisions 2026-12-13) Try Again on a download saved through "Ask where to save" goes back to the folder and name
    /// chosen in the panel, without asking again.
    func testTryAgainKeepsTheChosenFolderAndName() async throws {
        try freshOutputFolder()
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerResumableDownloadRoutes()
        let browser = try browser
        let engine = try engine
        let downloads = engine.downloads
        AereSettings.shared.setAskWhereToSaveDownloads(true)
        defer { AereSettings.shared.setAskWhereToSaveDownloads(false) }
        answerPanels(engine) { _ in "picked.bin" }

        browser.openTab(url: fixtureURL("/dl/drop.bin?name=offered.bin"))
        let failed = await waitUntil(timeout: 15) { downloads.items.last?.status.isFailure == true }
        XCTAssertTrue(failed)
        let item = try XCTUnwrap(downloads.items.last)
        XCTAssertEqual(item.destination?.deletingLastPathComponent().standardizedFileURL.path, outputFolder.standardizedFileURL.path)
        let moved = await waitUntil(timeout: 4) { !self.files().contains("picked.bin") }
        XCTAssertTrue(moved, "No cut-off file under the chosen name")
        let panels = engine.savePanelRequests.count
        downloads.retry(item)
        let finished = await waitUntil(timeout: 20) { item.status == .finished }
        XCTAssertTrue(finished, "\(item.status)")
        XCTAssertEqual(engine.savePanelRequests.count, panels, "Try Again doesn't ask again")
        XCTAssertEqual(files().filter { !$0.hasPrefix(".") }, ["picked.bin"], "Same folder, same name")
        XCTAssertEqual(try Data(contentsOf: outputFolder.appendingPathComponent("picked.bin")), Self.resumableBody)
    }
}
