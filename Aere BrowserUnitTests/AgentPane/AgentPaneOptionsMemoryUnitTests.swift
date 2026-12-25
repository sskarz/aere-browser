@testable import Aere_Browser
import AereAgentKit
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
}
