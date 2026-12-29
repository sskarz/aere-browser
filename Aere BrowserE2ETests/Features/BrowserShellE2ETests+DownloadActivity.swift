//
//  BrowserShellE2ETests+DownloadActivity.swift
//  Aere BrowserE2ETests
//
//  (2026-12-10, owner's report) The sidebar's Downloads button shows running downloads, a landing and finished files
//  not yet seen; a finished download's folder button says "Show in Finder" on hover (it said "Cancel Download"); and
//  every icon button / toggle keeps its tooltip in step with a later relabel. Real downloads from fixture routes.
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

@MainActor
extension BrowserShellE2ETests {
    func testDownloadsButtonShowsActivityAndFinishedRowSaysShowInFinder() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let downloads = browser.engine.downloads
        let button = try XCTUnwrap(driver.findView(identifier: "aere.sidebar.libraryButton", in: window) as? DownloadsActivityButton)
        XCTAssertEqual(button.accessibilityValue() as? String, "idle")
        XCTAssertEqual(button.toolTip, "Downloads and Library")
        XCTAssertFalse(button.isHidden, "(2026-12-14) The Library button is always in the footer")

        // Running: the button says so (value, tooltip, VoiceOver label); under the test host it never ticks.
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let running = await waitUntil(timeout: 8) { button.accessibilityValue() as? String == "downloading" }
        XCTAssertTrue(running, "A running download shows on the Library button")
        browser.rootView.layoutSubtreeIfNeeded()
        XCTAssertLessThan(button.frame.maxX, browser.rootView.sidebar.newSpaceButton.frame.minX + 0.5, "just left of the +")
        XCTAssertTrue(button.toolTip?.hasPrefix("Downloading") == true, "tooltip: \(button.toolTip ?? "nil")")
        XCTAssertEqual(button.accessibilityLabel(), "Downloads and Library")
        XCTAssertEqual(button.accessibilityHelp(), button.toolTip)
        XCTAssertFalse(button.isClockRunning, "No animation clock under the XCTest host")
        let slow = try XCTUnwrap(downloads.items.first { $0.filename == "slow-large.bin" })
        let progressing = await waitUntil(timeout: 8) { slow.progress > 0.02 }
        XCTAssertTrue(progressing)
        let showsPercent = await waitUntil { button.toolTip?.hasSuffix("%") == true }
        XCTAssertTrue(showsPercent, "The overall progress is in the tooltip: \(button.toolTip ?? "nil")")
        saveSnapshot(window: window, "download-activity-running")

        // A second, small download finishes; once the slow one stops, the button lands and shows the new file.
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let small = await waitUntil { downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
        XCTAssertTrue(small)
        XCTAssertEqual(button.accessibilityValue() as? String, "downloading", "Still running while the slow one runs")
        let landingsBefore = button.landingRequests
        downloads.cancel(slow)
        let unseen = await waitUntil { button.accessibilityValue() as? String == "unseen" }
        XCTAssertTrue(unseen, "A finished file not yet seen leaves the red dot")
        XCTAssertEqual(button.landingRequests, landingsBefore + 1)
        XCTAssertEqual(button.toolTip, "1 new download")
        saveSnapshot(window: window, "download-activity-unseen")

        // Opening the menu marks it seen; the finished row's folder button says what it does.
        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebar.libraryButton", in: window))
        let seen = await waitUntil { button.accessibilityValue() as? String == "idle" }
        XCTAssertTrue(seen, "Seeing it in the menu clears the dot")
        XCTAssertFalse(button.isHidden, "The Library button stays")
        let reveal = try XCTUnwrap(driver.findView(identifier: self.downloadID(.reveal, "aere-sample.txt"), in: window))
        XCTAssertEqual(reveal.toolTip, "Show in Finder", "A finished download never offers to cancel on hover")
        XCTAssertEqual(reveal.accessibilityLabel(), "Show in Finder")
        browser.dismissOverlay()
        downloads.clearInactive()

        // A run that only ends in a cancel is not a landing (review of the PR: the burst played for cancels).
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let again = await waitUntil(timeout: 8) { button.accessibilityValue() as? String == "downloading" }
        XCTAssertTrue(again)
        let cancelledItem = try XCTUnwrap(downloads.items.first { $0.status == .inProgress })
        let landingsBeforeCancel = button.landingRequests
        downloads.cancel(cancelledItem)
        let stopped = await waitUntil { button.accessibilityValue() as? String == "idle" }
        XCTAssertTrue(stopped, "A cancelled run leaves nothing new to show")
        XCTAssertEqual(button.landingRequests, landingsBeforeCancel, "A cancel alone never plays the landing")
        downloads.clearInactive()
    }

    /// The tooltip used to be set once at creation; a relabelled icon button / toggle kept its first label on hover.
    func testIconButtonTooltipFollowsRelabelButKeepsACustomTooltip() {
        let button = ScribbleIconButton(glyph: .pause, identifier: "aere.test.playPause", label: "Pause")
        XCTAssertEqual(button.toolTip, "Pause")
        button.setAccessibilityLabel("Play")
        XCTAssertEqual(button.toolTip, "Play")
        ScribbleLabels.identify(button, "aere.test.playPause", label: "Pause")
        XCTAssertEqual(button.toolTip, "Pause", "identify(…) relabels go through the same path")

        let custom = ScribbleIconButton(glyph: .reader, identifier: "aere.test.reader", label: "Reader")
        custom.toolTip = "Reader (⇧⌘R)"
        custom.setAccessibilityLabel("Reader View")
        XCTAssertEqual(custom.toolTip, "Reader (⇧⌘R)", "A tooltip chosen on purpose stays")

        let toggle = ScribbleToggle(identifier: "aere.test.toggle", label: "Always translate French")
        toggle.setAccessibilityLabel("Always translate German")
        XCTAssertEqual(toggle.toolTip, "Always translate German")
    }
}

// MARK: - (2026-12-11) The download notice: flight, gulp and the tag

@MainActor
extension BrowserShellE2ETests {
    /// A download that starts flies into the Downloads button (landing at once under the host), which gulps it, and
    /// the tag springs out above the button with the file; when it lands the tag says "Saved to Downloads"; clicking
    /// the tag opens the recent downloads, which take its place.
    func testDownloadStartFliesIntoButtonAndTagFollowsItToDone() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let downloads = browser.engine.downloads
        let root = browser.rootView
        let button = root.sidebar.libraryButton
        let tag = try XCTUnwrap(driver.findView(identifier: "aere.downloadTag", in: window) as? DownloadTagView)
        XCTAssertEqual(tag.stateDescription, "hidden")
        XCTAssertTrue(tag.isHidden)
        let flightsBefore = root.flightsStarted, gulpsBefore = button.gulpRequests

        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let running = await waitUntil(timeout: 8) { tag.stateDescription == "running" }
        XCTAssertTrue(running, "The tag springs out when a download starts")
        XCTAssertEqual(root.flightsStarted, flightsBefore + 1, "One flight per started download")
        XCTAssertEqual(button.gulpRequests, gulpsBefore + 1, "The button gulps the slip")
        XCTAssertNil(root.downloadFlight, "Without motion the flight lands at once and goes")
        XCTAssertEqual(tag.content?.detail, "slow-large.bin")
        XCTAssertEqual(tag.content?.badge, "BIN")
        // Docked sidebar: the tag hangs over the button, its tail touching it.
        let buttonRect = root.convert(button.bounds, from: button)
        let tip = root.convert(tag.tip, from: tag)
        XCTAssertEqual(tip.x, buttonRect.midX, accuracy: 1)
        XCTAssertEqual(tip.y, buttonRect.minY - 2, accuracy: 1)
        XCTAssertLessThan(root.convert(tag.cardRect, from: tag).maxY, buttonRect.minY)
        XCTAssertFalse(tag.isClockRunning, "No animation clock under the XCTest host")
        let slow = try XCTUnwrap(downloads.items.first { $0.filename == "slow-large.bin" })
        let percent = await waitUntil(timeout: 8) { tag.content?.percentText != nil && slow.progress > 0.02 }
        XCTAssertTrue(percent, "The out tag follows the progress: \(String(describing: tag.content))")
        saveSnapshot(window: window, "download-notice-running")

        // A small download finishes while the slow one runs; the run lands when the slow one is cancelled.
        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let small = await waitUntil { downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
        XCTAssertTrue(small)
        XCTAssertEqual(root.flightsStarted, flightsBefore + 2)
        downloads.cancel(slow)
        let done = await waitUntil { tag.stateDescription == "done" }
        XCTAssertTrue(done, "Landing stamps the tag done")
        XCTAssertEqual(tag.content?.title, "Saved to Downloads")
        XCTAssertEqual(tag.content?.detail, "aere-sample.txt")
        XCTAssertGreaterThanOrEqual(tag.stampCount, 1)
        saveSnapshot(window: window, "download-notice-done")

        // The tag opens the recent downloads and is gone.
        XCTAssertTrue(tag.accessibilityPerformPress())
        XCTAssertNotNil(browser.downloadsMenu)
        XCTAssertNil(browser.libraryCard, "Not the whole Library")
        XCTAssertNotNil(driver.findView(identifier: self.downloadID(.reveal, "aere-sample.txt"), in: window))
        XCTAssertEqual(tag.stateDescription, "hidden")
        browser.dismissOverlay()
        downloads.clearInactive()
    }

    /// With the sidebar collapsed the tag waits at the page card's bottom corner on the sidebar's side, pointing at
    /// the edge; it folds by itself after its hold.
    func testDownloadTagSitsAtCardCornerWithSidebarCollapsedAndFoldsAfterHold() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        let hold = DownloadTagView.runningHold
        DownloadTagView.runningHold = 0.6
        defer { DownloadTagView.runningHold = hold }
        root.setSidebarCollapsed(true, animated: false)
        root.layoutSubtreeIfNeeded()
        let tag = root.downloadTag
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let shown = await waitUntil(timeout: 8) { tag.stateDescription == "running" }
        XCTAssertTrue(shown)
        XCTAssertEqual(tag.tail, .leading)
        let card = root.container.convert(root.container.cardRect, to: root)
        let face = root.convert(tag.cardRect, from: tag)
        XCTAssertGreaterThan(face.minX, card.minX)
        XCTAssertLessThan(face.maxY, card.maxY)
        XCTAssertGreaterThan(face.midY, card.midY, "Bottom corner")
        saveSnapshot(window: window, "download-notice-collapsed")
        let folded = await waitUntil(timeout: 4) { tag.stateDescription == "hidden" && tag.isHidden }
        XCTAssertTrue(folded, "The tag folds into the button after its hold")
        if let item = browser.engine.downloads.items.first(where: { $0.status == .inProgress }) {
            browser.engine.downloads.cancel(item)
        }
        root.setSidebarCollapsed(false, animated: false)
        browser.engine.downloads.clearInactive()
        _ = window
    }

    /// The motion curves start and end where they should (pure).
    func testDownloadNoticeMotionCurves() {
        let start = DownloadFlightView.pose(at: 0), end = DownloadFlightView.pose(at: DownloadFlightView.duration - 0.001)
        XCTAssertEqual(start.along, 0)
        XCTAssertEqual(start.scale, 0, accuracy: 0.01)
        XCTAssertEqual(end.along, 1)
        XCTAssertLessThan(end.scale, 0.02)
        XCTAssertTrue(end.landed)
        let mid = DownloadFlightView.pose(at: (DownloadFlightView.popEnd + DownloadFlightView.flyEnd) / 2)
        XCTAssertGreaterThan(mid.along, 0.3)
        XCTAssertLessThan(mid.along, 0.7)
        XCTAssertGreaterThan(mid.trailTo, mid.trailFrom)
        XCTAssertEqual(DownloadTagView.springPose(at: DownloadTagView.springDuration).scale, 1, accuracy: 0.001)
        XCTAssertGreaterThan(DownloadTagView.springPose(at: DownloadTagView.springDuration * 0.55).scale, 1.05,
                             "The spring overshoots")
        XCTAssertEqual(DownloadTagView.foldPose(at: DownloadTagView.foldDuration).alpha, 0, accuracy: 0.001)
        let rest = DownloadsActivityButton.gulpScale(at: 0), after = DownloadsActivityButton.gulpScale(at: 1)
        XCTAssertEqual(rest.x, 1)
        XCTAssertEqual(after.y, 1)
        XCTAssertNotEqual(DownloadsActivityButton.gulpScale(at: 0.08).x, 1)
        XCTAssertEqual(DownloadSlipPainter.badge(for: "report.pdf"), "PDF")
        XCTAssertEqual(DownloadSlipPainter.badge(for: "README"), "")
        XCTAssertEqual(DownloadSlipPainter.badge(for: "a.verylongext"), "")
    }
}

// MARK: - Recording (opt-in)

@MainActor
extension BrowserShellE2ETests {
    /// Opt-in (`touch /tmp/aere-record-download-notice`): saves the notice's motion as frames at 30 fps with pinned
    /// clocks (`download-notice-frame-NNN.png`): the flight, the tag springing out, a few progress frames, the done
    /// stamp. `ffmpeg -framerate 30 -i download-notice-frame-%03d.png` makes the clip.
    func testRecordDownloadNoticeFrames() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: "/tmp/aere-record-download-notice"), "Opt-in recording")
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        browser.openTab(url: fixtureURL("/"))
        _ = await waitUntil(timeout: 3) { false }
        root.layoutSubtreeIfNeeded()
        var frame = 0
        func shot() {
            saveSnapshot(window: window, String(format: "download-notice-frame-%03d", frame))
            frame += 1
        }
        for _ in 0..<4 { shot() }
        let button = root.sidebar.libraryButton
        // The flight.
        let card = root.container.convert(root.container.cardRect, to: root)
        let from = CGPoint(x: card.midX, y: card.minY + card.height * 0.42)
        let flight = DownloadFlightView(from: from, to: root.downloadFlightTarget, in: root.bounds, badge: "PDF")
        root.addSubview(flight, positioned: .above, relativeTo: root.downloadTag)
        var t = 0.0
        while t < DownloadFlightView.duration {
            flight.timeOverride = t
            shot()
            t += 1.0 / 30
        }
        flight.removeFromSuperview()
        button.show(.downloading(count: 1, progress: 0.08), landed: false)
        // The tag springs out, then the line fills.
        let tag = root.downloadTag
        var content = DownloadTagView.Content(phase: .running, title: "Downloading", detail: "field-notes-2026.pdf",
                                              progress: 0.08, badge: "PDF")
        tag.present(content)
        tag.pinMotionForFrames(spring: true, stamp: false)
        t = 0
        while t < DownloadTagView.springDuration {
            tag.timeOverride = t
            shot()
            t += 1.0 / 30
        }
        tag.pinMotionForFrames(spring: false, stamp: false)
        tag.timeOverride = nil
        for step in 0..<24 {
            content.progress = 0.08 + 0.92 * Double(step) / 23
            tag.update(content)
            button.show(.downloading(count: 1, progress: content.progress), landed: false)
            shot()
        }
        // Done: the tick is drawn and the ink bursts; the button keeps its red "new file" dot.
        button.show(.unseen(count: 1), landed: false)
        tag.present(.init(phase: .done, title: "Saved to Downloads", detail: "field-notes-2026.pdf", progress: 1,
                          badge: "PDF"))
        tag.pinMotionForFrames(spring: false, stamp: true)
        t = 0
        while t < DownloadTagView.stampDuration {
            tag.timeOverride = t
            shot()
            t += 1.0 / 30
        }
        tag.timeOverride = nil
        tag.pinMotionForFrames(spring: false, stamp: false)
        for _ in 0..<24 { shot() }
        // It folds back into the button.
        tag.pinMotionForFrames(spring: false, stamp: false, fold: true)
        t = 0
        while t < DownloadTagView.foldDuration {
            tag.timeOverride = t
            shot()
            t += 1.0 / 30
        }
        tag.timeOverride = nil
        tag.fold()
        for _ in 0..<12 { shot() }
    }
}
