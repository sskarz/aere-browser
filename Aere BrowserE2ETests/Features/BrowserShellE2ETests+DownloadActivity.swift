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
        let button = try XCTUnwrap(driver.findView(identifier: "aere.downloadsButton", in: window) as? DownloadsActivityButton)
        XCTAssertEqual(button.accessibilityValue() as? String, "idle")
        XCTAssertEqual(button.toolTip, "Downloads")

        // Running: the button says so (value, tooltip, VoiceOver label); under the test host it never ticks.
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let running = await waitUntil(timeout: 8) { button.accessibilityValue() as? String == "downloading" }
        XCTAssertTrue(running, "A running download shows on the Downloads button")
        XCTAssertTrue(button.toolTip?.hasPrefix("Downloading") == true, "tooltip: \(button.toolTip ?? "nil")")
        XCTAssertEqual(button.accessibilityLabel(), button.toolTip)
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
        XCTAssertEqual(button.toolTip, "Downloads — 1 new file")
        saveSnapshot(window: window, "download-activity-unseen")

        // Opening the card marks it seen; the finished row's folder button says what it does.
        XCTAssertTrue(driver.pressElement(identifier: "aere.downloadsButton", in: window))
        let seen = await waitUntil { button.accessibilityValue() as? String == "idle" }
        XCTAssertTrue(seen, "Opening the Downloads card clears the dot")
        let reveal = try XCTUnwrap(driver.findView(identifier: "aere.downloadRevealButton.aere-sample.txt", in: window))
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
