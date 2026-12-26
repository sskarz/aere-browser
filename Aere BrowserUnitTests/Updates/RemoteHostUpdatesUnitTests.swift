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
        AereSettings.shared.agentsEnabled = true
        addTeardownBlock { @MainActor in AereSettings.shared.agentsEnabled = wasOn }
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

    /// The update center knows what the version it became was called; a build itself doesn't.
    func testTheRunningVersionHasANameOnlyIfItCameAsAnUpdate() {
        let center = AereUpdateCenter.shared, defaults = AereSettings.shared.defaults
        center.resetForTests()
        defer {
            center.resetForTests()
            defaults.removeObject(forKey: AereUpdateCenter.lastOfferKey)
        }
        defaults.removeObject(forKey: AereUpdateCenter.lastOfferKey)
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
    }
}
