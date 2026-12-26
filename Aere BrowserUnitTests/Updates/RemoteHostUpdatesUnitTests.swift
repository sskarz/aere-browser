import AereAgentKit
@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: an agent that is offered an update it hasn't got, one that is offered forever, and a phone that starts anything else.
final class RemoteHostUpdatesUnitTests: AereUnitTestCase {
    private final class World {
        var installed: [AgentPaneAgentKind: String] = [.codex: "0.180.0", .opencode: "2.6.4"]
        var newest: [AgentPaneAgentKind: String] = [.codex: "0.181.2", .opencode: "2.6.4"]
        /// What its updater leads to.
        var after: String? = "0.181.2"
        var error: Error?
        var runs: [AgentPaneAgentKind] = []
        var asked = 0
        var changes = 0
    }

    private func updates(_ world: World) -> RemoteHostAgentUpdates {
        let wasOn = AereSettings.shared.agentsEnabled
        AereSettings.shared.setAgentsEnabled(true)
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsEnabled(wasOn) }
        let updates = RemoteHostAgentUpdates { world.changes += 1 }
        updates.installed = { world.installed[$0] }
        updates.newest = { world.asked += 1; return world.newest[$0] }
        updates.run = { kind, _ in
            world.runs.append(kind)
            if let error = world.error { throw error }
            if let after = world.after { world.installed[kind] = after }
        }
        return updates
    }

    func testOnlyAnAgentWithANewerVersionIsOfferedAndOnlyThatOneIsUpdated() async {
        let world = World(), updates = updates(world)
        updates.look()
        _ = await waitUntil(timeout: 5) { world.asked == 2 && !updates.all.isEmpty }
        XCTAssertEqual(updates.all, [RemoteUpdate.Agent(id: "codex", name: "Codex", version: "0.180.0", newer: "0.181.2")])
        updates.look()
        XCTAssertEqual(world.asked, 2, "once an hour")
        for other in ["opencode", "claude", "../codex", ""] { XCTAssertEqual(updates.update(other), RemoteHostAgentUpdates.notThatOne) }
        XCTAssertNil(updates.update("codex"))
        XCTAssertEqual(updates.all.first?.isUpdating, true)
        XCTAssertNil(updates.update("codex"), "pressed twice, and done once")
        _ = await waitUntil(timeout: 5) { updates.all.first?.isUpdating == nil }
        XCTAssertEqual(world.runs, [.codex])
        XCTAssertEqual(updates.all, [RemoteUpdate.Agent(id: "codex", name: "Codex", version: "0.181.2")])
        updates.look()
        XCTAssertEqual(updates.all, [], "the person saw it")
    }

    func testAnUpdaterThatFailsCanBeTriedAgainAndOneThatStaysIsNotOfferedAgain() async {
        let world = World(), updates = updates(world)
        world.error = AgentUpdater.Failure.stopped(name: "Codex", why: "no network")
        updates.look()
        _ = await waitUntil(timeout: 5) { !updates.all.isEmpty }
        XCTAssertNil(updates.update("codex"))
        _ = await waitUntil(timeout: 5) { updates.all.first?.isUpdating == nil }
        XCTAssertEqual(updates.all.first?.problem, "Codex's updater stopped: no network")
        XCTAssertEqual(updates.all.first?.newer, "0.181.2")
        (world.error, world.after) = (nil, nil)
        XCTAssertNil(updates.update("codex"))
        _ = await waitUntil(timeout: 5) { updates.all.first?.isUpdating == nil }
        XCTAssertNil(updates.all.first?.newer)
        XCTAssertNotNil(updates.all.first?.problem)
    }

    func testVersionsAreReadFromWhatProgramsAndServersSay() {
        for (text, version) in [("codex-cli 0.180.0\n", "0.180.0"), ("v2.6.4", "2.6.4"), ("2.6.4", "2.6.4"), ("0.181.0-alpha.2", nil), ("rust-v0.180.0", nil), ("1.2", nil), ("", nil)] as [(String, String?)] {
            XCTAssertEqual(RemoteHostAgentUpdates.version(in: text), version, text)
        }
        XCTAssertEqual(RemoteHostAgentUpdates.newest(in: Data(#"{"name":"@openai/codex","version":"0.180.0"}"#.utf8)), "0.180.0")
        XCTAssertEqual(RemoteHostAgentUpdates.newest(in: Data(#"{"tag_name":"v2.6.4","draft":false}"#.utf8)), "2.6.4")
        XCTAssertNil(RemoteHostAgentUpdates.newest(in: Data(#"{"message":"rate limit"}"#.utf8)))
        XCTAssertNil(RemoteHostAgentUpdates.newest(in: Data("<html>".utf8)))
    }

    private func rig() -> (AereUpdateCenter, RemoteHostUpdates, AereUpdateCenter.Offer) {
        let center = AereUpdateCenter.shared, updates = RemoteHostUpdates.shared
        center.resetForTests()
        updates.resetForTests()
        updates.speaksInTests = true
        addTeardownBlock { @MainActor in
            QuietUpdate.shared.wasRefused()
            center.resetForTests()
            updates.resetForTests()
            [AereUpdateCenter.namesKey, QuietUpdate.lastKey].forEach { AereSettings.shared.defaults.removeObject(forKey: $0) }
        }
        return (center, updates, .preview)
    }

    /// Bug class: messages from every phone held for good, because a restart that never came was never called off.
    func testARestartThatComesToNothingLetsGoOfWhatWasHeld() async {
        let (center, updates, offer) = rig()
        // One that Sparkle has to open first: somebody has to type a password at the Mac, and closes that.
        var choices: [AereUpdateCenter.Choice] = []
        center.showFound(offer, downloaded: true, userInitiated: false, informationOnly: false) { choices.append($0) }
        let answer = await updates.take(.now(build: offer.build, stopping: [], others: []))
        XCTAssertNil(answer)
        _ = await waitUntil(timeout: 5) { !choices.isEmpty }
        XCTAssertEqual(choices, [.install])
        XCTAssertFalse(updates.isLeaving, "Aere works on until it is opened")
        XCTAssertNotNil(updates.now()?.progress)
        center.dismissInstallation()
        _ = await waitUntil(timeout: 5) { updates.now()?.problem != nil }
        XCTAssertEqual(updates.now()?.problem, RemoteHostUpdates.calledOff)
        XCTAssertNil(updates.now()?.progress)

        // Pressed at the Mac, and it fails: the card with the reason stays there, unread.
        center.resetForTests()
        center.showReadyOnQuit(offer) {}
        center.primary()
        XCTAssertTrue(updates.isLeaving)
        center.showFailure(NSError(domain: "SUSparkleErrorDomain", code: 4005)) {}
        XCTAssertFalse(updates.isLeaving)

        // From a phone, and it fails: the phone hears why.
        center.resetForTests()
        var restarts = 0
        center.showReadyOnQuit(offer) { restarts += 1 }
        _ = await updates.take(.now(build: offer.build, stopping: [], others: []))
        _ = await waitUntil(timeout: 5) { restarts == 1 }
        XCTAssertTrue(updates.isLeaving)
        center.showFailure(NSError(domain: "SUSparkleErrorDomain", code: 4005, userInfo: [NSLocalizedDescriptionKey: "No room"])) {}
        XCTAssertFalse(updates.isLeaving)
        XCTAssertEqual(updates.now()?.problem, "No room")
    }

    /// Bug class: the phone's next look forgot the page, and its person was never asked about it.
    func testAPageThatKeptAereOpenIsStillNamedWhenThePhoneLooksAgain() async {
        let (center, updates, offer) = rig()
        var restarts = 0
        center.showReadyOnQuit(offer) { restarts += 1 }
        _ = await updates.take(.now(build: offer.build, stopping: [], others: []))
        _ = await waitUntil(timeout: 5) { restarts == 1 }
        XCTAssertEqual(LeavePageGate.answersForPerson?(), .stay)
        center.quitWasRefused()
        XCTAssertNil(LeavePageGate.answersForPerson?())
        XCTAssertEqual(updates.now()?.others?.contains("page"), true)
        _ = await updates.take(.look)
        XCTAssertEqual(updates.now()?.others?.contains("page"), true)
        XCTAssertEqual(updates.now()?.problem, RemoteHostUpdates.aPageHolds)

        // Told of it, it goes.
        _ = await updates.take(.now(build: offer.build, stopping: [], others: updates.now()?.others ?? []))
        _ = await waitUntil(timeout: 5) { restarts == 2 }
        XCTAssertEqual(LeavePageGate.answersForPerson?(), .leave)

        // What was wrong with this one isn't said about the next.
        center.quitWasRefused()
        XCTAssertNotNil(updates.now()?.problem)
        center.showReadyOnQuit(.init(name: "Beta 99", build: "another", note: "")) {}
        XCTAssertNil(updates.now()?.problem)
    }

    func testOneThatHasToBeOpenedFirstIsLookedAtOnceMoreBeforeTheRestart() async {
        let (center, updates, offer) = rig()
        var choices: [AereUpdateCenter.Choice] = [], restarts: [AereUpdateCenter.Choice] = []
        center.showFound(offer, downloaded: true, userInitiated: false, informationOnly: false) { choices.append($0) }
        _ = await updates.take(.now(build: offer.build, stopping: [], others: []))
        _ = await waitUntil(timeout: 5) { !choices.isEmpty }
        XCTAssertNil(LeavePageGate.answersForPerson?(), "somebody who quits Aere meanwhile is asked")
        center.showReadyToRelaunch { restarts.append($0) }
        XCTAssertEqual(restarts, [], "not before that")
        _ = await waitUntil(timeout: 5) { !restarts.isEmpty }
        XCTAssertEqual(restarts, [.install])
        XCTAssertTrue(updates.isLeaving)
    }

    func testNowDownloadsItFirstAndThenRestartsOnce() async {
        let (center, updates, offer) = rig()
        var choices: [AereUpdateCenter.Choice] = [], restarts = 0
        center.showFound(offer, downloaded: false, userInitiated: false, informationOnly: false) { choices.append($0) }
        _ = await updates.take(.now(build: offer.build, stopping: [], others: []))
        _ = await waitUntil(timeout: 5) { !choices.isEmpty }
        XCTAssertEqual(choices, [.install])
        XCTAssertFalse(updates.isLeaving, "it only downloads")
        center.showReadyOnQuit(offer) { restarts += 1 }
        _ = await waitUntil(timeout: 5) { restarts > 0 }
        XCTAssertEqual(restarts, 1)
        XCTAssertTrue(updates.isLeaving)
    }

    /// The update center knows what the version it became was called; a build itself doesn't.
    func testTheRunningVersionHasANameOnlyIfItCameAsAnUpdate() {
        let center = AereUpdateCenter.shared, defaults = AereSettings.shared.defaults
        center.resetForTests()
        defer {
            center.resetForTests()
            defaults.removeObject(forKey: AereUpdateCenter.namesKey)
        }
        defaults.removeObject(forKey: AereUpdateCenter.namesKey)
        let offer = AereUpdateCenter.Offer.preview
        XCTAssertNil(AereUpdateCenter.runningName(build: offer.build))
        XCTAssertNil(center.newer)
        center.showFound(offer, downloaded: false, userInitiated: false, informationOnly: false) { _ in }
        XCTAssertEqual(center.newer, offer, "offered, though it isn't here yet")
        center.resetForTests()
        center.showReadyOnQuit(offer) {}
        center.later()
        XCTAssertEqual(center.newer, offer, "and after Later")
        XCTAssertEqual(AereUpdateCenter.runningName(build: offer.build), offer.name)
        XCTAssertNil(AereUpdateCenter.runningName(build: "1"))
        // The next one is offered: the running one is still called what it was.
        let next = AereUpdateCenter.Offer(name: "Beta 99", build: "99", note: "")
        AereUpdateCenter.remember(next, running: offer.build)
        XCTAssertEqual(AereUpdateCenter.runningName(build: offer.build), offer.name)
        XCTAssertEqual(AereUpdateCenter.runningName(build: "99"), "Beta 99")
        AereUpdateCenter.remember(offer, running: "99")
        AereUpdateCenter.remember(next, running: "1")
        XCTAssertNil(AereUpdateCenter.runningName(build: offer.build), "older ones are forgotten")
    }
}
