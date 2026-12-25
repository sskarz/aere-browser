@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-10, #1411) Aere's update card (`aere.updateCard`) in place of Sparkle's standard windows: phases, buttons,
/// the answers that reach Sparkle, the collapsed sidebar, the hover celebration, the Dev preview command.
extension AppIdentityE2ETests {
    func testUpdateCardShowsEveryPhaseAndAnswersSparkle() async throws {
        let center = AereUpdateCenter.shared
        center.resetForTests()
        defer { center.resetForTests() }
        scenario("UpdateCard.offerText (#1411)") { self.uc_OfferText() }
        try await scenario("UpdateCard.availableToReadyInTheSidebar (#1411)") {
            try self.resetScenarioState()
            try await self.uc_AvailableToReady()
        }
        try scenario("UpdateCard.answersReachSparkle (#1411)") {
            try self.resetScenarioState()
            try self.uc_AnswersReachSparkle()
        }
        try await scenario("UpdateCard.resultsAndCollapsedSidebar (#1411)") {
            try self.resetScenarioState()
            try await self.uc_ResultsAndCollapsedSidebar()
        }
        try await scenario("UpdateCard.celebration (#1411)") {
            try self.resetScenarioState()
            try await self.uc_Celebration()
        }
    }

    private func card(in window: NSWindow) throws -> UpdateCardView {
        try XCTUnwrap(driver.findView(identifier: UpdateCardView.identifier, in: window) as? UpdateCardView)
    }

    private func settle(_ window: NSWindow) async {
        try? await Task.sleep(nanoseconds: 60_000_000)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// The card's text comes from the appcast item: "Beta N" from the title, the notes' first line in plain text.
    private func uc_OfferText() {
        typealias Offer = AereUpdateCenter.Offer
        XCTAssertEqual(Offer.name(title: "Aere Browser 1.0.0 (v1.0.0-beta.6)", shortVersion: "1.0.0"), "Beta 6")
        XCTAssertEqual(Offer.name(title: "Aere Browser 1.1.0", shortVersion: "1.1.0"), "1.1.0")
        XCTAssertEqual(Offer.name(title: nil, shortVersion: "2.0"), "2.0")
        XCTAssertEqual(Offer.firstLine(of: "\n\n## Beta 7: **livelier** update card\n- more"), "Livelier update card")
        XCTAssertEqual(Offer.firstLine(of: "<p>Fixes <b>tabs</b></p>"), "Fixes tabs")
        XCTAssertEqual(Offer.firstLine(of: ""), "")
        XCTAssertLessThanOrEqual(Offer.firstLine(of: String(repeating: "word ", count: 60)).count, 110)
    }

    /// An offer shows the card above the footer with Update / Later; Update downloads (an inked line + a
    /// percentage), then Restart; Later hides it. Presses are recorded, never sent to Sparkle, while simulated.
    private func uc_AvailableToReady() async throws {
        let b = try browser
        let window = try mainWindow(of: b)
        let center = AereUpdateCenter.shared
        let sidebar = b.rootView.sidebar
        let card = try card(in: window)
        XCTAssertTrue(card.isHidden, "No card without an update")

        center.present(.available)
        await settle(window)
        XCTAssertFalse(card.isHidden)
        XCTAssertEqual(card.accessibilityValue() as? String, "available")
        XCTAssertEqual(card.titleLabel.stringValue, "A fresh Aere is here")
        XCTAssertTrue(card.noteLabel.stringValue.hasPrefix("Beta 7 · "), card.noteLabel.stringValue)
        XCTAssertEqual(card.primaryButton.title, "Update")
        XCTAssertFalse(card.primaryButton.isHidden)
        XCTAssertFalse(card.laterButton.isHidden)
        XCTAssertTrue(card.closeButton.isHidden)
        let footerY = sidebar.bounds.height - SidebarView.footerHeight - 4
        XCTAssertLessThanOrEqual(card.frame.maxY, footerY, "The card sits above the footer")
        XCTAssertGreaterThan(card.frame.height, 70)
        XCTAssertLessThanOrEqual(sidebar.scrollView.frame.maxY, card.frame.minY, "The list stops above the card")
        for view in [card.titleLabel, card.noteLabel, card.primaryButton!, card.laterButton!] {
            XCTAssertTrue(card.bounds.contains(view.frame), "\(view) inside the card")
        }
        saveSnapshot(window: window, "update-card-available-window")

        XCTAssertTrue(driver.pressElement(identifier: "aere.updateCard.primary", in: window))
        XCTAssertEqual(center.actions, ["primary:available"])
        XCTAssertEqual(center.phase.id, "downloading")
        await settle(window)
        XCTAssertEqual(card.titleLabel.stringValue, "Fetching fresh ink…")
        XCTAssertFalse(card.percentLabel.isHidden)
        XCTAssertFalse(card.closeButton.isHidden, "× stops a download")
        let deadline = Date().addingTimeInterval(8)
        while center.phase != .ready, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(center.phase, .ready)
        await settle(window)
        XCTAssertEqual(card.primaryButton.title, "Restart")
        XCTAssertEqual(card.titleLabel.stringValue, "Ready when you are")
        saveSnapshot(of: card, "update-card-ready")

        XCTAssertTrue(driver.pressElement(identifier: "aere.updateCard.later", in: window))
        XCTAssertEqual(center.phase, .hidden)
        await settle(window)
        XCTAssertTrue(card.isHidden)
        XCTAssertGreaterThan(sidebar.scrollView.frame.maxY, footerY - 30, "The list takes the room back")

        // The Dev build's preview command is offered here (the test host is Dev) and plays the same card.
        XCTAssertTrue(b.availableCommands.contains(.previewUpdateCard))
        try runCommand("Preview Update Card", in: b)
        XCTAssertEqual(center.phase, .available)
        center.resetForTests()
    }

    /// Outside the simulation the buttons answer the question Sparkle is waiting on, once.
    private func uc_AnswersReachSparkle() throws {
        let center = AereUpdateCenter.shared
        let offer = AereUpdateCenter.Offer.preview
        var choices: [AereUpdateCenter.Choice] = []

        center.showFound(offer, downloaded: false, userInitiated: true, informationOnly: false) { choices.append($0) }
        XCTAssertEqual(center.phase, .available)
        center.primary()
        XCTAssertEqual(choices, [.install])
        XCTAssertTrue(center.actions.isEmpty, "Real presses aren't recorded")
        center.primary()
        XCTAssertEqual(choices, [.install], "A reply is used once")
        center.showDownloadStarted {}
        center.showExpectedLength(1000)
        center.showReceived(500)
        XCTAssertEqual(center.phase, .downloading(0.5))
        center.showPreparing(0.5)
        var relaunch: [AereUpdateCenter.Choice] = []
        center.showReadyToRelaunch { relaunch.append($0) }
        XCTAssertEqual(center.phase, .ready)
        center.primary()
        XCTAssertEqual(relaunch, [.install])
        XCTAssertEqual(center.phase, .installing)
        center.dismissInstallation()
        XCTAssertEqual(center.phase, .hidden)

        // Later dismisses.
        choices = []
        center.showFound(offer, downloaded: false, userInitiated: false, informationOnly: false) { choices.append($0) }
        center.later()
        XCTAssertEqual(choices, [.dismiss])

        // Downloaded in the background (automatic install): Restart runs Sparkle's immediate install.
        var installed = 0
        center.showReadyOnQuit(offer) { installed += 1 }
        XCTAssertEqual(center.phase, .ready)
        center.primary()
        XCTAssertEqual(installed, 1)
        XCTAssertEqual(center.phase, .installing)
        center.dismissInstallation()

        // A downloaded update found by a scheduled check: Restart installs it and relaunches without asking again.
        choices = []
        center.showFound(offer, downloaded: true, userInitiated: false, informationOnly: false) { choices.append($0) }
        XCTAssertEqual(center.phase, .ready)
        center.primary()
        XCTAssertEqual(choices, [.install])
        relaunch = []
        center.showReadyToRelaunch { relaunch.append($0) }
        XCTAssertEqual(relaunch, [.install])
        XCTAssertEqual(center.phase, .installing)
        center.dismissInstallation()

        // An information-only item is dismissed at once; a quiet failure stays quiet but is acknowledged.
        choices = []
        center.showFound(offer, downloaded: false, userInitiated: false, informationOnly: true) { choices.append($0) }
        XCTAssertEqual(choices, [.dismiss])
        XCTAssertEqual(center.phase, .hidden)
        var acks = 0
        center.showFailure(URLError(.notConnectedToInternet)) { acks += 1 }
        XCTAssertEqual(acks, 1)
        XCTAssertEqual(center.phase, .hidden)

        // A check you asked for: checking (× cancels), then a failure you can read and close.
        var cancels = 0
        center.showChecking { cancels += 1 }
        XCTAssertEqual(center.phase, .checking)
        center.cancel()
        XCTAssertEqual(cancels, 1)
        center.showChecking {}
        center.showFailure(URLError(.notConnectedToInternet)) { acks += 1 }
        XCTAssertEqual(center.phase, .failed(AereUpdateCenter.message(for: URLError(.notConnectedToInternet))))
        center.dismissInstallation()
        XCTAssertNotEqual(center.phase, .hidden, "A result stays after Sparkle ends the cycle")
        center.close()
        XCTAssertEqual(acks, 2)
        XCTAssertEqual(center.phase, .hidden)
    }

    /// Up to date and failures show with × ; a check you asked for brings a collapsed sidebar out and lets it go.
    private func uc_ResultsAndCollapsedSidebar() async throws {
        let b = try browser
        let window = try mainWindow(of: b)
        let center = AereUpdateCenter.shared
        let card = try card(in: window)

        center.present(.upToDate, offer: nil, userInitiated: true)
        await settle(window)
        XCTAssertEqual(card.titleLabel.stringValue, "You're up to date")
        XCTAssertEqual(card.noteLabel.stringValue, center.currentName)
        XCTAssertTrue(card.primaryButton.isHidden)
        XCTAssertFalse(card.closeButton.isHidden)
        saveSnapshot(of: card, "update-card-uptodate")
        XCTAssertTrue(driver.pressElement(identifier: "aere.updateCard.close", in: window))
        XCTAssertEqual(center.actions.last, "close:upToDate")
        await settle(window)
        XCTAssertTrue(card.isHidden)

        /// Bug class: the end of a line was cut off at the sidebar's usual width.
        func fits(_ label: NSTextField) -> Bool {
            guard let font = label.font else { return false }
            let room = NSSize(width: label.frame.width - 4, height: .greatestFiniteMagnitude)
            let needed = (label.stringValue as NSString).boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
            return needed.height <= label.frame.height + 1
        }
        center.present(.checking, offer: nil, userInitiated: true)
        await settle(window)
        XCTAssertTrue(fits(card.titleLabel), card.titleLabel.stringValue)
        saveSnapshot(of: card, "update-card-checking")

        for code in [URLError.notConnectedToInternet, .timedOut] {
            center.present(.failed(AereUpdateCenter.message(for: URLError(code))), offer: nil)
            await settle(window)
            XCTAssertEqual(card.titleLabel.stringValue, "Couldn't update")
            XCTAssertTrue(fits(card.noteLabel), "\(card.noteLabel.stringValue) in \(card.noteLabel.frame)")
        }
        saveSnapshot(of: card, "update-card-failed")
        center.resetForTests()

        AereAppController.shared.frontBrowserForTests = b
        defer { AereAppController.shared.frontBrowserForTests = nil }
        b.rootView.setSidebarCollapsed(true, animated: false)
        await settle(window)
        XCTAssertFalse(b.rootView.isSidebarRevealed)
        center.present(.available, userInitiated: false)
        await settle(window)
        XCTAssertFalse(b.rootView.isSidebarRevealed, "A scheduled offer waits in the sidebar")
        center.present(.checking, offer: nil, userInitiated: true)
        await settle(window)
        XCTAssertTrue(b.rootView.isSidebarRevealed, "A check you asked for is seen")
        center.resetForTests()
        await settle(window)
        XCTAssertTrue(b.rootView.floating.isHidePending, "The sidebar goes once the card does")
        b.rootView.setSidebarCollapsed(false, animated: false)
    }

    /// The hover celebration: a one-shot that hops the mark, bursts ink and re-scribbles the underline; never at
    /// rest, never under Reduce Motion, not restarted while it plays. Also writes the frames the README GIF uses.
    private func uc_Celebration() async throws {
        let b = try browser
        let window = try mainWindow(of: b)
        let center = AereUpdateCenter.shared
        let card = try card(in: window)

        // Curves: at rest nothing moves; mid-hop the mark is up; bursts run and finish; the button wiggles then stops.
        XCTAssertEqual(UpdateCardView.pose(at: nil), UpdateCardView.Pose())
        XCTAssertLessThan(UpdateCardView.pose(at: 0.21).lift, -6)
        XCTAssertGreaterThan(UpdateCardView.pose(at: 0.43).squash, 0.1)
        XCTAssertGreaterThan(UpdateCardView.pose(at: 0.4).markBurst, 0)
        XCTAssertEqual(UpdateCardView.pose(at: 1.49).buttonBurst, 1)
        XCTAssertEqual(UpdateCardView.pose(at: 1.49).underline, 1)
        XCTAssertNotEqual(UpdateCardView.buttonJiggle(at: 0.65), 0)
        XCTAssertEqual(UpdateCardView.buttonJiggle(at: 1.3), 0)
        XCTAssertNotNil(UpdateCardView.sparkle(0, at: 0.3, in: CGRect(x: 0, y: 0, width: 230, height: 100)))

        card.reduceMotionOverride = false
        center.present(.available)
        await settle(window)
        let afterOffer = card.celebrationCount
        XCTAssertEqual(afterOffer, 1, "A new offer celebrates once")
        card.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                                     timestamp: 0, windowNumber: window.windowNumber,
                                                                     context: nil, eventNumber: 0, trackingNumber: 0,
                                                                     userData: nil)))
        XCTAssertEqual(card.celebrationCount, afterOffer, "Not restarted while it plays")
        XCTAssertNotNil(card.celebrationTime)

        // Frames for review and the GIF (light, then dark), with the clock pinned.
        let fps = 30.0
        for (suffix, appearance) in [("light", NSAppearance(named: .aqua)), ("dark", NSAppearance(named: .darkAqua))] {
            card.appearance = appearance
            for frame in 0..<Int(UpdateCardView.celebrationSeconds * fps + 12) {
                card.timeOverride = Double(frame) / fps
                if card.timeOverride! >= UpdateCardView.celebrationSeconds { card.timeOverride = UpdateCardView.celebrationSeconds - 0.001 }
                card.layoutSubtreeIfNeeded()
                saveSnapshot(of: card, String(format: "update-card-hover-%@-%03d", suffix, frame))
            }
        }
        card.timeOverride = nil
        card.appearance = nil

        // Reduce Motion: no celebration, no ticking.
        center.resetForTests()
        card.reduceMotionOverride = true
        center.present(.available)
        await settle(window)
        let count = card.celebrationCount
        card.celebrate()
        XCTAssertEqual(card.celebrationCount, count)
        XCTAssertNil(card.celebrationTime)
        XCTAssertFalse(card.isTicking, "Nothing ticks at rest")
        card.reduceMotionOverride = nil
        center.resetForTests()
    }
}
