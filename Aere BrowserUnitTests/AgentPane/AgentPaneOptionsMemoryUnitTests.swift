@testable import Aere_Browser
@testable import AereAgentKit
import Foundation
import XCTest

/// (Instant agent switch) The settings list each agent sent last time, kept so a new chat with it shows its model,
/// permission and thinking chips at once, as they will be once the agent answers.
@MainActor
final class AgentPaneOptionsMemoryUnitTests: XCTestCase {
    private let options: [AgentChatConfigOption] = [
        AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "sonnet", choices: [
            .init(value: "opus", name: "Opus", description: "Most capable", group: "Claude"),
            .init(value: "sonnet", name: "Sonnet", group: "Claude"),
        ]),
        AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "default", choices: [
            .init(value: "default", name: "Ask first"), .init(value: "auto", name: "Auto"),
        ]),
        AgentChatConfigOption(id: "thought", name: "Thinking", category: "thought_level", currentValue: "medium", choices: [
            .init(value: "medium", name: "Medium"), .init(value: "high", name: "High"),
        ]),
        AgentChatConfigOption(id: "fast", name: "Fast", currentValue: "false", choices: [], isBoolean: true),
    ]

    override func setUp() {
        super.setUp()
        clean()
    }

    override func tearDown() {
        clean()
        super.tearDown()
    }

    private func clean() {
        AgentPaneOptionsMemory.clear()
        AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.key)
        for kind in AgentPaneAgentKind.allCases { AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.usualKey(kind)) }
        for option in options { AereSettings.shared.defaults.removeObject(forKey: AgentPaneChat.rememberedKey(.codex, option.id)) }
    }

    func testAListComesBackAsTheAgentSentIt() {
        XCTAssertTrue(AgentPaneOptionsMemory.last(for: .codex).isEmpty, "an agent never seen: nothing to show")
        AgentPaneOptionsMemory.remember(options, for: .codex)
        XCTAssertEqual(AgentPaneOptionsMemory.last(for: .codex), options)
        XCTAssertTrue(AgentPaneOptionsMemory.last(for: .claude).isEmpty, "per agent")
        AgentPaneOptionsMemory.remember([], for: .codex)
        XCTAssertEqual(AgentPaneOptionsMemory.last(for: .codex), options, "an empty list doesn't wipe the last one")
    }

    func testTheNewChatShowsRememberedPicksAndTheSettingsPermission() {
        AgentPaneOptionsMemory.remember(options, for: .codex)
        AgentPanePermissionDefault.current = .auto
        let defaults = AereSettings.shared.defaults
        defaults.set("opus", forKey: AgentPaneChat.rememberedKey(.codex, "model"))
        defaults.set("gone", forKey: AgentPaneChat.rememberedKey(.codex, "thought"))  // no longer offered
        defaults.set("true", forKey: AgentPaneChat.rememberedKey(.codex, "fast"))
        let shown = AgentPaneOptionsMemory.predicted(for: .codex)
        XCTAssertEqual(shown.map(\.currentValue), ["opus", "auto", "medium", "true"])
        let picked = AgentPaneOptionsMemory.predicted(for: .codex, picks: ["thought": "high", "mode": "default"])
        XCTAssertEqual(picked.map(\.currentValue), ["opus", "default", "high", "true"], "picks in the box win")
        XCTAssertEqual(AgentPaneOptionsMemory.startingPicks(for: .codex, in: options),
                       ["model": "opus", "mode": "auto", "fast": "true"])
    }

    /// (2026-12-27) Each agent has its own usual mode. The one choice for all of them holds until then.
    func testEachAgentHasItsOwnUsualMode() {
        let mode = AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "read-only", choices: [
            .init(value: "read-only", name: "Read only"), .init(value: "ask", name: "Ask for approval"), .init(value: "auto", name: "Auto"), .init(value: "full-access", name: "Full access"),
        ])
        func usual(_ kind: AgentPaneAgentKind, mustAsk: Bool = false) -> String? { AgentPanePermissionDefault.usual(for: kind, in: mode, mustAsk: mustAsk) }
        XCTAssertEqual(usual(.codex), "auto", "nothing picked: Auto")
        AgentPanePermissionDefault.setUsual("ask", for: .codex)
        XCTAssertEqual(usual(.codex), "ask")
        XCTAssertEqual(usual(.claude), "auto", "only this agent")
        XCTAssertEqual(AgentPaneOptionsMemory.startingPicks(for: .codex, in: [mode]), ["mode": "ask"])
        XCTAssertEqual(usual(.codex, mustAsk: true), "ask")

        AgentPanePermissionDefault.setUsual("full-access", for: .codex)
        XCTAssertEqual(usual(.codex), "full-access", "the person's own pick")
        XCTAssertEqual(usual(.codex, mustAsk: true), "auto", "a phone, a coordinator or a plan starts no chat that never asks")
        XCTAssertEqual(AgentPaneOptionsMemory.startingPicks(for: .codex, in: [mode], mustAsk: true), ["mode": "auto"])

        AgentPanePermissionDefault.setUsual("gone", for: .codex)
        XCTAssertEqual(usual(.codex), "auto", "no longer offered")
        AgentPanePermissionDefault.setUsual(nil, for: .codex)
        XCTAssertNil(usual(.codex), "its own settings")
        XCTAssertTrue(AgentPaneOptionsMemory.startingPicks(for: .codex, in: [mode]).isEmpty)
        AgentPanePermissionDefault.current = .plan
        XCTAssertNil(usual(.codex))
    }

    func testAChatsOwnPicksNeverStandForTheAgentsDefaults() {
        AgentPaneOptionsMemory.remember(options, for: .codex)
        var picked = options
        picked[1].currentValue = "auto"  // this chat's mode
        picked[0].choices.append(.init(value: "haiku", name: "Haiku"))  // a model the agent added since
        AgentPaneOptionsMemory.remember(picked, for: .codex, asDefaults: false)
        let kept = AgentPaneOptionsMemory.last(for: .codex)
        XCTAssertEqual(kept[1].currentValue, "default", "the agent's own default mode stays")
        XCTAssertEqual(kept[0].choices.map(\.value), ["opus", "sonnet", "haiku"], "what it offers is refreshed")
    }

    /// A reopened chat's first list can come without the modes, and the next one in a mode that never asks.
    func testAReopenedChatsModeNeverBecomesTheAgentsDefault() {
        var reopened = options
        reopened[1].choices.append(.init(value: "bypassPermissions", name: "Bypass permissions"))
        reopened[1].currentValue = "bypassPermissions"
        for isFirstInAere in [false, true] {
            clean()
            if !isFirstInAere { AgentPaneOptionsMemory.remember(options, for: .codex) }
            AgentPaneOptionsMemory.remember(options.filter { $0.id != "mode" }, for: .codex, asDefaults: false)
            XCTAssertEqual(AgentPaneOptionsMemory.last(for: .codex).contains { $0.id == "mode" }, !isFirstInAere)
            AgentPaneOptionsMemory.remember(reopened, for: .codex, asDefaults: false)
            XCTAssertEqual(AgentPaneOptionsMemory.last(for: .codex).first { $0.id == "mode" }?.currentValue, "default")
        }
    }

    func testAHugeListIsntKept() {
        let many = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m0",
                                         choices: (0..<3000).map { .init(value: "m\($0)", name: "Model number \($0) with a long name") })
        AgentPaneOptionsMemory.remember([many], for: .codex)
        XCTAssertTrue(AgentPaneOptionsMemory.last(for: .codex).isEmpty)
    }

    func testForgetClearsCachedOptionsAndPayTagsOnlyForThatAgent() {
        let paid = options[0].paid { _ in AgentPay(.plan, "Go plan") }
        AgentPaneOptionsMemory.remember([paid], for: .opencode)
        AgentPaneOptionsMemory.remember([paid], for: .codex)
        AgentPaneOptionsMemory.forget(of: .opencode)
        XCTAssertTrue(AgentPaneOptionsMemory.last(for: .opencode).isEmpty)
        XCTAssertTrue(AgentPaneOptionsMemory.predicted(for: .opencode).isEmpty)
        XCTAssertEqual(AgentPaneOptionsMemory.last(for: .codex).map(\.id), ["model"])
    }

    func testOpenCodeSignInChangeClearsStaleModelsAndResetsRetries() {
        defer { RemoteHostOptions.resetForTests() }
        let stale = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "opencode/free-1", choices: [
            .init(value: "opencode/free-1", name: "Big Pickle", pay: AgentPay(.free, "Free")),
        ])
        AgentPaneOptionsMemory.remember([stale], for: .opencode)
        RemoteHostOptions.recordRetryForTests(.opencode, times: 3, last: Date())
        XCTAssertEqual(AgentPaneOptionsMemory.last(for: .opencode).first?.choices.count, 1)
        XCTAssertEqual(RemoteHostOptions.retryCount(for: .opencode), 3)

        var notified = false
        let token = NotificationCenter.default.addObserver(forName: AgentPaneOptionsMemory.didChange, object: nil, queue: .main) { note in
            if note.object as? String == AgentPaneAgentKind.opencode.rawValue { notified = true }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        NotificationCenter.default.post(name: OpenCodePayLook.signInsDidChange, object: nil)
        XCTAssertTrue(notified, "Settings UI is notified when cached models are invalidated")
        XCTAssertTrue(AgentPaneOptionsMemory.last(for: .opencode).isEmpty, "stale free-only model list is cleared")
        XCTAssertEqual(RemoteHostOptions.retryCount(for: .opencode), 0, "retry state resets for immediate re-probe")
    }

    func testAllHarnessesInvalidateModelsEffortsPayAndRetriesOnSignInAndSignOut() {
        defer {
            AgentPaneSignInMemory.clear()
            RemoteHostOptions.resetForTests()
        }
        AgentPaneSignInMemory.clear()
        AgentPaneOptionsMemory.startFollowingSignIns()

        let harnesses: [AgentPaneAgentKind] = [.claude, .codex, .antigravity, .opencode]
        let modelWithEffort = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m1", choices: [
            .init(value: "m1", name: "Model One", pay: AgentPay(.plan, "Pro"),
                  supportedEfforts: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")], defaultEffort: "high"),
        ])
        for kind in harnesses {
            AgentPaneOptionsMemory.remember([modelWithEffort], for: kind)
            RemoteHostOptions.recordRetryForTests(kind, times: 3, last: Date())
            XCTAssertFalse(AgentPaneOptionsMemory.last(for: kind).isEmpty)
            XCTAssertNotNil(AgentPaneOptionsMemory.effortOption(for: kind, model: "m1"))
            XCTAssertNotNil(AgentPaneOptionsMemory.fetchedAt(for: kind))

            // Sign out invalidates cache + efforts + pay + fetchedAt, while keeping retry backoff so phones don't loop on signed-out agents.
            AgentPaneSignInMemory.set(kind, needsSignIn: true)
            XCTAssertTrue(AgentPaneOptionsMemory.last(for: kind).isEmpty, "\(kind) cleared on sign-out")
            XCTAssertNil(AgentPaneOptionsMemory.effortOption(for: kind, model: "m1"), "\(kind) efforts cleared on sign-out")
            XCTAssertNil(AgentPaneOptionsMemory.fetchedAt(for: kind), "\(kind) fetchedAt cleared on sign-out")
            XCTAssertEqual(RemoteHostOptions.retryCount(for: kind), 3, "\(kind) retries kept on sign-out to avoid retry loops")

            // Re-seed stale data and sign back in: invalidates again for immediate re-probe.
            AgentPaneOptionsMemory.remember([modelWithEffort], for: kind)
            RemoteHostOptions.recordRetryForTests(kind, times: 2, last: Date(), isSignedOut: true)
            AgentPaneSignInMemory.set(kind, needsSignIn: false)
            XCTAssertTrue(AgentPaneOptionsMemory.last(for: kind).isEmpty, "\(kind) cleared on sign-in")
            XCTAssertNil(AgentPaneOptionsMemory.effortOption(for: kind, model: "m1"), "\(kind) efforts cleared on sign-in")
            XCTAssertNil(AgentPaneOptionsMemory.fetchedAt(for: kind), "\(kind) fetchedAt cleared on sign-in")
            XCTAssertEqual(RemoteHostOptions.retryCount(for: kind), 0, "\(kind) retries reset on sign-in")
        }
    }

    func testFetchedAtTTLDetectsStalenessAndSkipsFreshOrSignedOutHarnesses() {
        defer {
            AgentPaneSignInMemory.clear()
            RemoteHostOptions.resetForTests()
        }
        AgentPaneSignInMemory.clear()
        let now = Date()
        let harnesses: [AgentPaneAgentKind] = [.claude, .codex, .antigravity, .opencode]
        for kind in harnesses {
            AgentPaneOptionsMemory.remember(options, for: kind)
            AgentPaneOptionsMemory.setFetchedAtForTests(now.addingTimeInterval(-60), for: kind)
        }
        XCTAssertTrue(RemoteHostOptions.staleKinds(from: harnesses, now: now).isEmpty, "all caches are fresh (< 5 min)")

        // Pre-TTL cache (no fetchedAt) is treated as stale.
        AgentPaneOptionsMemory.setFetchedAtForTests(nil, for: .claude)
        // Older than TTL is stale.
        AgentPaneOptionsMemory.setFetchedAtForTests(now.addingTimeInterval(-(AgentPaneOptionsMemory.defaultStaleAfter + 10)), for: .codex)
        AgentPaneOptionsMemory.setFetchedAtForTests(now.addingTimeInterval(-(AgentPaneOptionsMemory.defaultStaleAfter + 10)), for: .opencode)
        // Explicitly signed-out harness is skipped even when stale.
        AgentPaneOptionsMemory.setFetchedAtForTests(now.addingTimeInterval(-(AgentPaneOptionsMemory.defaultStaleAfter + 10)), for: .antigravity)
        RemoteHostOptions.markExplicitSignOut(.antigravity, true)
        AgentPaneSignInMemory.set(.antigravity, needsSignIn: true)

        XCTAssertEqual(Set(RemoteHostOptions.staleKinds(from: harnesses, now: now)), [.claude, .codex, .opencode])

        // Re-remembering the identical model list still refreshes fetchedAt so TTL stops re-probing.
        AgentPaneOptionsMemory.remember(options, for: .codex)
        XCTAssertFalse(AgentPaneOptionsMemory.isStale(for: .codex, now: now))

        // In XCTest (asksInTests == false), silent refresh never spawns background probes.
        RemoteHostOptions.asksInTests = false
        RemoteHostOptions.refreshStaleAgents(now: now)
        XCTAssertTrue(RemoteHostOptions.asking.isEmpty)
    }

    func testStaleProbeWriteWithOldGenerationIsDroppedAfterInvalidation() {
        AgentPaneOptionsMemory.remember(options, for: .opencode)
        let oldGen = AgentPaneOptionsMemory.generation(for: .opencode)
        AgentPaneOptionsMemory.forget(of: .opencode)
        XCTAssertGreaterThan(AgentPaneOptionsMemory.generation(for: .opencode), oldGen)

        // Late response from pre-invalidation probe cannot repopulate options or fetchedAt.
        AgentPaneOptionsMemory.remember(options, for: .opencode, expectedGeneration: oldGen)
        XCTAssertTrue(AgentPaneOptionsMemory.last(for: .opencode).isEmpty)
        XCTAssertNil(AgentPaneOptionsMemory.fetchedAt(for: .opencode))

        // Response from current generation writes normally.
        let newGen = AgentPaneOptionsMemory.generation(for: .opencode)
        AgentPaneOptionsMemory.remember(options, for: .opencode, expectedGeneration: newGen)
        XCTAssertEqual(AgentPaneOptionsMemory.last(for: .opencode), options)
        XCTAssertNotNil(AgentPaneOptionsMemory.fetchedAt(for: .opencode))
    }

    func testObservedAuthFailureAndExplicitSignOutObeySharedRetrySchedule() {
        defer {
            AgentPaneSignInMemory.clear()
            RemoteHostOptions.resetForTests()
        }
        AgentPaneSignInMemory.clear()
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        // Observed auth failure (NOT explicit sign-out) stays eligible for external CLI sign-in detection.
        AgentPaneSignInMemory.foundSignedOut(.codex)
        XCTAssertEqual(RemoteHostOptions.staleKinds(from: [.codex], now: base), [.codex])

        // Explicit sign-out stays skipped even when stale and retry window is open.
        RemoteHostOptions.markExplicitSignOut(.claude, true)
        AgentPaneOptionsMemory.remember(options, for: .claude)
        AgentPaneOptionsMemory.setFetchedAtForTests(base.addingTimeInterval(-600), for: .claude)
        XCTAssertTrue(RemoteHostOptions.staleKinds(from: [.claude], now: base).isEmpty)

        // After 3 failed probes, shared backoff holds off for 3600 s (not just 60 s).
        RemoteHostOptions.recordRetryForTests(.codex, times: 3, last: base)
        XCTAssertTrue(RemoteHostOptions.staleKinds(from: [.codex], now: base.addingTimeInterval(65)).isEmpty,
                      "TTL refresh respects 3600 s backoff after 3 failures")
        XCTAssertFalse(RemoteHostOptions.shouldAsk(.codex, now: base.addingTimeInterval(65)))
        XCTAssertEqual(RemoteHostOptions.staleKinds(from: [.codex], now: base.addingTimeInterval(3601)), [.codex],
                       "TTL refresh resumes once shared 3600 s backoff expires")

        // Before 3 failures, backoff is 60 s.
        RemoteHostOptions.recordRetryForTests(.opencode, times: 2, last: base)
        AgentPaneOptionsMemory.remember(options, for: .opencode)
        AgentPaneOptionsMemory.setFetchedAtForTests(base.addingTimeInterval(-600), for: .opencode)
        XCTAssertTrue(RemoteHostOptions.staleKinds(from: [.opencode], now: base.addingTimeInterval(30)).isEmpty)
        XCTAssertEqual(RemoteHostOptions.staleKinds(from: [.opencode], now: base.addingTimeInterval(65)), [.opencode])
    }

    func testExplicitRequestRequiresPositiveActiveModelMatchAndDefaultsAreModelScoped() {
        // Empty cached active model ID must NOT satisfy an explicit model request via fallback.
        let emptyActive = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "", choices: [
                .init(value: "m-a", name: "Model A"),
            ]),
            AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "high", choices: [
                .init(value: "low", name: "Low"),
                .init(value: "high", name: "High"),
            ]),
        ]
        AgentPaneOptionsMemory.remember(emptyActive, for: .antigravity)
        XCTAssertNil(AgentPaneOptionsMemory.effortOption(for: .antigravity, model: "m-a"),
                     "explicit model request requires positive non-empty active model match")

        // Fresh observations (`asDefaults: true`) record confirmed defaults per model ID;
        // user picks (`asDefaults: false`) never replace confirmed defaults or pair the wrong model.
        let freshA = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-a", choices: [
                .init(value: "m-a", name: "Model A"),
                .init(value: "m-b", name: "Model B"),
            ]),
            AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "low", choices: [
                .init(value: "low", name: "Low"),
                .init(value: "high", name: "High"),
            ]),
        ]
        let pickedB = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "m-b", choices: [
                .init(value: "m-a", name: "Model A"),
                .init(value: "m-b", name: "Model B"),
            ]),
            AgentChatConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "max", choices: [
                .init(value: "medium", name: "Medium"),
                .init(value: "max", name: "Max"),
            ]),
        ]
        AgentPaneOptionsMemory.remember(freshA, for: .claude, asDefaults: true)
        AgentPaneOptionsMemory.remember(pickedB, for: .claude, asDefaults: false)
        XCTAssertEqual(AgentPaneOptionsMemory.confirmedDefaultEffort(for: .claude, model: "m-a"), "low")
        XCTAssertNil(AgentPaneOptionsMemory.confirmedDefaultEffort(for: .claude, model: "m-b"),
                     "custom non-default observation must not become confirmed default")
    }

    func testExplicitSignOutGatesShouldAskAndPersistsAcrossReload() {
        defer { RemoteHostOptions.resetForTests() }
        AgentPaneOptionsMemory.clear()
        RemoteHostOptions.markExplicitSignOut(.codex, true)
        XCTAssertFalse(RemoteHostOptions.shouldAsk(.codex))

        // Simulate app restart by clearing in-memory cache and reloading from defaults.
        RemoteHostOptions.reloadExplicitSignOutsForTests()
        XCTAssertTrue(RemoteHostOptions.explicitlySignedOut.contains(.codex))
        XCTAssertFalse(RemoteHostOptions.shouldAsk(.codex))

        RemoteHostOptions.markExplicitSignOut(.codex, false)
        RemoteHostOptions.reloadExplicitSignOutsForTests()
        XCTAssertFalse(RemoteHostOptions.explicitlySignedOut.contains(.codex))
        XCTAssertTrue(RemoteHostOptions.shouldAsk(.codex))
    }
}
