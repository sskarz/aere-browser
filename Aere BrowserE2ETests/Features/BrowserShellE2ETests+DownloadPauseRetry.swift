//
//  BrowserShellE2ETests+DownloadPauseRetry.swift
//  Aere BrowserE2ETests
//
//  (Decisions 2026-12-13) Pause / Resume for running downloads and Try Again for failed ones, in the download tag, the
//  Downloads card and the Library: real downloads from the fixture server (DownloadResumeFixtures), buttons pressed with
//  real mouse events.
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

@MainActor
extension BrowserShellE2ETests {
    /// Presses a button the way the suite presses controls (`performClick`: the real target / action path).
    func pressWithMouse(_ view: NSView, file: StaticString = #filePath, line: UInt = #line) {
        guard let control = view as? NSControl, view.window != nil else {
            return XCTFail("\(view) is not a control in a window", file: file, line: line)
        }
        control.performClick(nil)
    }

    func pressDownloadControl(_ identifier: String, in window: NSWindow, file: StaticString = #filePath,
                              line: UInt = #line) async throws {
        _ = await waitUntil(timeout: 3) { self.driver.findView(identifier: identifier, in: window) != nil }
        let known = driver.dumpAccessibilityIdentifiers(in: window).filter { $0.contains("ownload") }
        let view = try XCTUnwrap(driver.findView(identifier: identifier, in: window), "no \(identifier) in \(known)",
                                 file: file, line: line)
        XCTAssertFalse(view.isHidden, "\(identifier) is shown", file: file, line: line)
        pressWithMouse(view, file: file, line: line)
    }

    /// The kept bytes and the rest of a download carried on (`.rest.partial`), which is added to them when it stops.
    func hiddenPartials(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { DownloadCenter.isPartialFileName($0, orRest: true) }
    }

    /// Pause from the tag and from the recent downloads, Resume from there: the bytes so far wait under a hidden name
    /// (never the real one), the row says "Paused — N %", Resume asks for the rest only (a Range request) and the file
    /// is complete and correct. Cancel while paused removes the kept bytes.
    func testPauseAndResumeCarryOnFromTheBytesSoFar() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let log = registerResumableDownloadRoutes()
        let browser = try browser
        let downloads = browser.engine.downloads
        let folder = AereAppController.shared.launchOptions.downloadsDirectory
        let tag = try XCTUnwrap(driver.findView(identifier: "aere.downloadTag", in: window) as? DownloadTagView)
        DownloadTagView.runningHold = 60
        defer { DownloadTagView.runningHold = 3.5 }

        browser.openTab(url: fixtureURL("/dl/slow.bin"))
        let started = await waitUntil(timeout: 10) { (downloads.items.last?.progress ?? 0) > 0.08 }
        XCTAssertTrue(started, "The slow download is under way")
        let item = try XCTUnwrap(downloads.items.last)
        let destination = try XCTUnwrap(item.destination)
        XCTAssertTrue(item.canPause)

        // The tag offers Pause for the one running download; the button is hit where it is drawn.
        let offersPause = await waitUntil { tag.content?.action == .pause && !tag.actionButton.isHidden }
        XCTAssertTrue(offersPause, "The tag offers Pause: \(String(describing: tag.content))")
        XCTAssertEqual(tag.actionButton.accessibilityLabel(), "Pause slow.bin")
        let center = tag.actionButton.convert(NSPoint(x: tag.actionButton.bounds.midX, y: tag.actionButton.bounds.midY), to: nil)
        let hit = window.contentView?.hitTest(center)
        XCTAssertTrue(hit === tag.actionButton, "A click on the tag's button reaches the button, not \(String(describing: hit))")
        pressWithMouse(tag.actionButton)

        let paused = await waitUntil(timeout: 8) { item.status == .paused && item.partialFile != nil }
        XCTAssertTrue(paused, "Paused with its bytes kept (status \(item.status), partial \(String(describing: item.partialFile)))")
        let kept = item.progress
        XCTAssertGreaterThan(kept, 0.05)
        XCTAssertLessThan(kept, 0.95)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "Nothing incomplete under the real name")
        XCTAssertEqual(hiddenPartials(in: folder).count, 1, "The bytes so far wait under a hidden name")
        let saysPaused = await waitUntil { tag.content?.phase == .paused && tag.content?.action == .resume }
        XCTAssertTrue(saysPaused, "The tag says Paused and offers Resume: \(String(describing: tag.content))")
        XCTAssertEqual(tag.content?.title, "Paused")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(item.progress, kept, "Progress stays put while paused")

        // The footer keeps Downloads while something is paused (it hides when idle), so Resume stays a click away.
        let footerButton = try XCTUnwrap(driver.findView(identifier: "aere.sidebar.libraryButton", in: window))
        let footerKept = await waitUntil { footerButton.accessibilityValue() as? String == "paused" }
        XCTAssertTrue(footerKept, "Downloads stays in the footer while paused: \(String(describing: footerButton.accessibilityValue()))")
        XCTAssertFalse(footerButton.isHidden)
        let firstKeptSize = try XCTUnwrap(DownloadCenter.fileSize(try XCTUnwrap(item.partialFile)))
        // The recent downloads: "Paused — N %", Resume and Cancel.
        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: window))
        let row = try XCTUnwrap(driver.findView(identifier: self.downloadID(.row, "slow.bin"), in: window))
        XCTAssertEqual(row.accessibilityValue() as? String, "Paused — \(Int((kept * 100).rounded())) %")
        XCTAssertNotNil(driver.findView(identifier: self.downloadID(.cancel, "slow.bin"), in: window))
        saveSnapshot(window: window, "download-paused-card")
        try await pressDownloadControl(self.downloadID(.resume, "slow.bin"), in: window)
        let resumed = await waitUntil(timeout: 5) { item.status == .inProgress }
        XCTAssertTrue(resumed)
        let rangeAsked = await waitUntil(timeout: 5) { !log.ranges(for: "/dl/slow.bin").isEmpty }
        XCTAssertTrue(rangeAsked, "Resume asks only for the rest")
        XCTAssertEqual(log.ranges(for: "/dl/slow.bin").first, "bytes=\(firstKeptSize)-", "The rest after the bytes on disk")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "Nothing incomplete under the real name while it runs")

        // Pause again from there, then Resume, to the end.
        let further = await waitUntil(timeout: 8) { item.progress > kept + 0.05 }
        XCTAssertTrue(further, "It carries on from where it stopped (\(item.progress) vs \(kept))")
        XCTAssertGreaterThanOrEqual(item.progress, kept - 0.001, "Never back to 0 on a server that honours ranges")
        try await pressDownloadControl(self.downloadID(.pause, "slow.bin"), in: window)
        let pausedAgain = await waitUntil(timeout: 8) { item.status == .paused && item.partialFile != nil }
        XCTAssertTrue(pausedAgain)
        // What arrived since the Resume is added to the kept bytes first (the hidden `.rest.partial` goes when it's done).
        let joined = await waitUntil(timeout: 5) {
            self.hiddenPartials(in: folder).count == 1 && item.restFile == nil
        }
        XCTAssertTrue(joined, "The rest is added to the kept bytes: \(self.hiddenPartials(in: folder))")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        // (#1802) A resumed download's own resume data counts the first part twice: the second Resume asks for exactly
        // the bytes after those kept on disk instead.
        let keptSize = try XCTUnwrap(DownloadCenter.fileSize(try XCTUnwrap(item.partialFile)))
        try await pressDownloadControl(self.downloadID(.resume, "slow.bin"), in: window)
        let askedRest = await waitUntil(timeout: 5) { log.ranges(for: "/dl/slow.bin").count >= 2 }
        XCTAssertTrue(askedRest)
        XCTAssertEqual(log.ranges(for: "/dl/slow.bin").last, "bytes=\(keptSize)-", "The rest after the bytes on disk")
        let finished = await waitUntil(timeout: 30) { item.status == .finished }
        XCTAssertTrue(finished, "The resumed download finishes (\(item.status))")
        XCTAssertEqual(try Data(contentsOf: destination), Self.resumableBody, "Every byte, in order")
        XCTAssertTrue(hiddenPartials(in: folder).isEmpty)
        browser.dismissOverlay()

        // Cancel while paused: the kept bytes go, nothing is left.
        browser.openTab(url: fixtureURL("/dl/slow.bin?name=second.bin"))
        let secondRunning = await waitUntil(timeout: 10) {
            downloads.items.last?.filename == "second.bin" && (downloads.items.last?.progress ?? 0) > 0.05
        }
        XCTAssertTrue(secondRunning)
        let second = try XCTUnwrap(downloads.items.last)
        downloads.pause(second)
        let secondPaused = await waitUntil(timeout: 8) { second.partialFile != nil }
        XCTAssertTrue(secondPaused)
        downloads.cancel(second)
        XCTAssertEqual(second.status, .cancelled)
        XCTAssertTrue(hiddenPartials(in: folder).isEmpty, "Cancel while paused removes the kept bytes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(second.destination).path))
        downloads.clearInactive()
    }

    /// A server that ignores byte ranges: Resume quietly starts again from the beginning (no failure, nothing scary) and
    /// the finished file is whole.
    func testResumeOnAServerWithoutRangesStartsAgainQuietly() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let log = registerResumableDownloadRoutes()
        let browser = try browser
        let downloads = browser.engine.downloads
        let folder = AereAppController.shared.launchOptions.downloadsDirectory

        browser.openTab(url: fixtureURL("/dl/norange.bin"))
        let started = await waitUntil(timeout: 10) { (downloads.items.last?.progress ?? 0) > 0.1 }
        XCTAssertTrue(started)
        let item = try XCTUnwrap(downloads.items.last)
        downloads.pause(item)
        let paused = await waitUntil(timeout: 8) { item.status == .paused }
        XCTAssertTrue(paused)
        let settled = await waitUntil(timeout: 5) { !FileManager.default.fileExists(atPath: item.destination?.path ?? "/") }
        XCTAssertTrue(settled, "Nothing under the real name while paused")
        downloads.resume(item)
        var sawFailure = false
        let finished = await waitUntil(timeout: 30) {
            if item.status.isFailure { sawFailure = true }
            return item.status == .finished
        }
        XCTAssertTrue(finished, "It finishes (\(item.status))")
        XCTAssertFalse(sawFailure, "Starting again is not a failure")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(item.destination)), Self.resumableBody)
        XCTAssertEqual(item.filename, "norange.bin", "Same name, no \"(2)\"")
        XCTAssertGreaterThanOrEqual(log.count(for: "/dl/norange.bin"), 2)
        XCTAssertTrue(hiddenPartials(in: folder).isEmpty)
    }

    /// Quit while paused: the paused download comes back after a relaunch, still paused with its progress, and Resume
    /// finishes it from its kept bytes. A paused download cancelled after a relaunch leaves nothing behind.
    func testAPausedDownloadSurvivesARelaunch() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var log = registerResumableDownloadRoutes()
        var browser = try browser
        var downloads = browser.engine.downloads
        let folder = AereAppController.shared.launchOptions.downloadsDirectory
        let pausedFile = AereAppController.shared.launchOptions.isolatedStorageRoot.appendingPathComponent("Paused Downloads.json")

        browser.openTab(url: fixtureURL("/dl/slow.bin?name=keep.bin"))
        browser.openTab(url: fixtureURL("/dl/slow.bin?name=drop-me.bin"))
        let running = await waitUntil(timeout: 10) {
            downloads.items.count == 2 && downloads.items.allSatisfy { $0.progress > 0.05 }
        }
        XCTAssertTrue(running)
        for item in downloads.items { downloads.pause(item) }
        let paused = await waitUntil(timeout: 8) { downloads.items.allSatisfy { $0.partialFile != nil } }
        XCTAssertTrue(paused)
        let keepBefore = try XCTUnwrap(downloads.items.first { $0.filename == "keep.bin" })
        let keepProgress = keepBefore.progress
        let keptData = try XCTUnwrap(keepBefore.resumeData)
        XCTAssertTrue(DownloadCenter.resumeData(keptData, names: try XCTUnwrap(keepBefore.destination)),
                      "Resume data names the file: \(String(describing: DownloadCenter.resumeLocalPath(keptData))) vs \(String(describing: keepBefore.destination?.path))")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pausedFile.path), "Paused downloads are saved")
        let mode = try FileManager.default.attributesOfItem(atPath: pausedFile.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600, "Only the user can read the saved list")

        let savedBefore = (try? String(contentsOf: pausedFile, encoding: .utf8)) ?? ""
        XCTAssertTrue(savedBefore.contains(".partial"), "The kept bytes are listed: \(savedBefore.prefix(400))")
        // "Quit" and launch again.
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        log = registerResumableDownloadRoutes()
        browser = try self.browser
        downloads = browser.engine.downloads
        XCTAssertEqual(downloads.items.map(\.status), [.paused, .paused], "Both come back paused")
        let keep = try XCTUnwrap(downloads.items.first { $0.filename == "keep.bin" })
        let dropMe = try XCTUnwrap(downloads.items.first { $0.filename == "drop-me.bin" })
        XCTAssertEqual(keep.progress, keepProgress, accuracy: 0.0001,
                       "With their progress (partials on disk: \(hiddenPartials(in: folder)), saved: \(String(describing: try? String(contentsOf: pausedFile, encoding: .utf8).prefix(600))))")
        XCTAssertNotNil(keep.partialFile)

        // The Library lists it as paused with Resume and Cancel.
        browser.showLibrary()
        let resumeID = "aere.libraryResumeButton.downloads.\(keep.id.uuidString)"
        let listed = await waitUntil { self.driver.findView(identifier: resumeID, in: window) != nil }
        XCTAssertTrue(listed, "The Library offers Resume")
        XCTAssertNotNil(driver.findView(identifier: "aere.libraryCancelButton.downloads.\(keep.id.uuidString)", in: window))
        saveSnapshot(window: window, "download-paused-library")
        try await pressDownloadControl("aere.libraryCancelButton.downloads.\(dropMe.id.uuidString)", in: window)
        XCTAssertEqual(dropMe.status, .cancelled)
        try await pressDownloadControl(resumeID, in: window)
        let finished = await waitUntil(timeout: 30) { keep.status == .finished }
        XCTAssertTrue(finished, "Resumed after the relaunch and finished (\(keep.status))")
        XCTAssertFalse(log.ranges(for: "/dl/slow.bin").isEmpty, "From the kept bytes, not from 0")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(keep.destination)), Self.resumableBody)
        XCTAssertTrue(hiddenPartials(in: folder).isEmpty, "Nothing kept is left over")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(dropMe.destination).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pausedFile.path), "Nothing paused: nothing saved")
        browser.dismissOverlay()
    }

    /// (Basics) ⌘Q in the middle of a download: nothing cut off stays under the file's name, and it waits as paused for the
    /// next launch. The quit goes on by itself.
    func testQuittingPausesWhatIsDownloading() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        _ = registerResumableDownloadRoutes()
        let downloads = try browser.engine.downloads
        let folder = AereAppController.shared.launchOptions.downloadsDirectory
        try browser.openTab(url: fixtureURL("/dl/slow.bin?name=quit.bin"))
        let running = await waitUntil(timeout: 10) { downloads.items.first.map { $0.progress > 0.05 } == true }
        XCTAssertTrue(running)
        let item = try XCTUnwrap(downloads.items.first), file = try XCTUnwrap(item.destination)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        var answers: [Bool] = []
        AereAppDelegate.quitAnswersForTests = { answers.append($0) }
        defer { AereAppDelegate.quitAnswersForTests = nil }
        let app = try XCTUnwrap(NSApp.delegate)
        XCTAssertEqual(app.applicationShouldTerminate?(NSApp), .terminateCancel, "The test host never quits")
        XCTAssertEqual(answers, [], "The quit waits for the file")
        _ = app.applicationShouldTerminate?(NSApp)
        let answered = await waitUntil(timeout: 5) { !answers.isEmpty }
        XCTAssertTrue(answered)
        XCTAssertEqual(answers, [true], "Once, whoever asked again meanwhile")
        XCTAssertEqual(item.status, .paused)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Nothing cut off under the real name")
        XCTAssertEqual(hiddenPartials(in: folder).count, 1)

        relaunchSession(storageID: storage)
        _ = registerResumableDownloadRoutes()
        let next = try browser.engine.downloads
        XCTAssertEqual(next.items.map(\.status), [.paused])
        // Resume and ⌘Q in one breath, before WebKit has begun: the bytes stay.
        let again = try XCTUnwrap(next.items.first), kept = try XCTUnwrap(DownloadCenter.fileSize(try XCTUnwrap(again.partialFile)))
        next.resume(again)
        XCTAssertEqual(again.status, .inProgress)
        XCTAssertFalse(next.stopForQuit {}, "Nothing to wait for")
        XCTAssertEqual(again.status, .paused)
        XCTAssertEqual(DownloadCenter.fileSize(try XCTUnwrap(again.partialFile)), kept)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        next.cancel(again)
    }

    /// Try Again on a download the server cut off: from the tag (the failure notice) and from the Library. It carries on
    /// from the bytes the failure kept (hidden meanwhile, never under the real name) and the file is whole.
    /// (Review 2026-12-13) Try Again on a link that has since expired: the 404 page is not saved as the file, the bytes
    /// already received stay for another Try Again, and the row says why.
    func testTryAgainOnAnExpiredLinkKeepsTheBytesAndSaysWhy() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let log = registerResumableDownloadRoutes()
        let browser = try browser
        let downloads = browser.engine.downloads
        let folder = AereAppController.shared.launchOptions.downloadsDirectory
        let tag = try XCTUnwrap(driver.findView(identifier: "aere.downloadTag", in: window) as? DownloadTagView)
        DownloadTagView.doneHold = 60
        defer { DownloadTagView.doneHold = 4.5 }

        browser.openTab(url: fixtureURL("/dl/gone.bin"))
        let failed = await waitUntil(timeout: 15) { downloads.items.last?.status.isFailure == true }
        XCTAssertTrue(failed, "The cut-off download fails")
        let item = try XCTUnwrap(downloads.items.last)
        let destination = try XCTUnwrap(item.destination)
        let kept = await waitUntil(timeout: 4) { item.partialFile != nil && !FileManager.default.fileExists(atPath: destination.path) }
        XCTAssertTrue(kept, "The bytes so far wait under a hidden name")
        let offers = await waitUntil { tag.content?.action == .retry && !tag.actionButton.isHidden }
        XCTAssertTrue(offers, "The failure notice offers Try Again: \(String(describing: tag.content))")
        pressWithMouse(tag.actionButton)

        let asked = await waitUntil(timeout: 8) { log.count(for: "/dl/gone.bin") >= 2 }
        XCTAssertTrue(asked, "Try Again asked the site again")
        let failedAgain = await waitUntil(timeout: 8) {
            if case .failed(let reason) = item.status { return reason.contains("404") }
            return false
        }
        XCTAssertTrue(failedAgain, "Fails again and says why (\(item.status))")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "The error page is not saved as the file")
        XCTAssertEqual(hiddenPartials(in: folder).count, 1, "The bytes received before stay for another Try Again")
        XCTAssertTrue(item.canRetry)
        let row = await waitUntil { tag.content?.action == .retry }
        XCTAssertTrue(row, "The notice offers Try Again again: \(String(describing: tag.content))")
    }

    func testTryAgainAfterADroppedConnection() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerResumableDownloadRoutes()
        let browser = try browser
        let downloads = browser.engine.downloads
        let folder = AereAppController.shared.launchOptions.downloadsDirectory
        let tag = try XCTUnwrap(driver.findView(identifier: "aere.downloadTag", in: window) as? DownloadTagView)
        DownloadTagView.doneHold = 60
        defer { DownloadTagView.doneHold = 4.5 }

        // (A tab that was only opened for a download goes; this page stays.)
        let page = browser.openTab(url: fixtureURL("/basics/page?n=1"))
        let opened = await waitForLoad(of: page)
        XCTAssertTrue(opened)
        browser.openTab(url: fixtureURL("/dl/drop.bin?name=cut.bin"))
        let failed = await waitUntil(timeout: 15) { downloads.items.last?.status.isFailure == true }
        XCTAssertTrue(failed, "The cut-off download fails")
        let item = try XCTUnwrap(downloads.items.last)
        let destination = try XCTUnwrap(item.destination)
        let moved = await waitUntil(timeout: 4) { !FileManager.default.fileExists(atPath: destination.path) }
        XCTAssertTrue(moved, "No cut-off file under the real name")
        XCTAssertTrue(item.canRetry)
        let offers = await waitUntil { tag.content?.phase == .failed && tag.content?.action == .retry && !tag.actionButton.isHidden }
        XCTAssertTrue(offers, "The failure notice offers Try Again: \(String(describing: tag.content))")
        XCTAssertEqual(tag.actionButton.accessibilityLabel(), "Try Again cut.bin")
        saveSnapshot(window: window, "download-failed-try-again")
        pressWithMouse(tag.actionButton)
        let saysRunning = await waitUntil { tag.content?.phase == .running }
        XCTAssertTrue(saysRunning, "The tag follows the new attempt (\(item.status), \(String(describing: tag.content)))")
        let finished = await waitUntil(timeout: 20) { item.status == .finished }
        XCTAssertTrue(finished, "Try Again finishes it (\(item.status))")
        XCTAssertEqual(item.destination, destination, "Same folder, same name")
        XCTAssertEqual(try Data(contentsOf: destination), Self.resumableBody)
        XCTAssertTrue(hiddenPartials(in: folder).isEmpty)

        // The Library's Try Again.
        browser.openTab(url: fixtureURL("/dl/drop.bin?name=again.bin"))
        let secondFailed = await waitUntil(timeout: 15) {
            downloads.items.last?.filename == "again.bin" && downloads.items.last?.status.isFailure == true
        }
        XCTAssertTrue(secondFailed)
        let second = try XCTUnwrap(downloads.items.last)
        // The Downloads card (what the + menu and the Command Bar open) offers Try Again too.
        browser.showDownloads()
        let inCard = await waitUntil { self.driver.findView(identifier: self.downloadID(.retry, "again.bin"), in: window) != nil }
        XCTAssertTrue(inCard, "The Downloads card offers Try Again for the failed download")
        browser.dismissOverlay()
        browser.showLibrary()
        let retryID = "aere.libraryRetryButton.downloads.\(second.id.uuidString)"
        let listed = await waitUntil { self.driver.findView(identifier: retryID, in: window) != nil }
        XCTAssertTrue(listed, "The Library offers Try Again for the failed download")
        try await pressDownloadControl(retryID, in: window)
        let secondFinished = await waitUntil(timeout: 20) { second.status == .finished }
        XCTAssertTrue(secondFinished)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(second.destination)), Self.resumableBody)
        XCTAssertEqual(second.filename, "again.bin")
        browser.dismissOverlay()
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }
}
