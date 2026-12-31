//
//  ProjectModelCardsTests.swift
//  AerePhoneKitTests
//
//  (`a16` Option A) Tests for grouping flat wire `RemoteProjectSettings.models` + `modelEfforts` into Coordinator +
//  per-harness Thread role cards, long model-name parsing, default vs custom detection, and `PhoneLink.hasProjectDefaults`
//  backwards-compatible fallback on older Macs.
//

import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class ProjectModelCardsTests: XCTestCase {
    private func makeAgents() -> [RemoteAgent] {
        [
            RemoteAgent(kind: "antigravity", name: "Antigravity"),
            RemoteAgent(kind: "claude", name: "Claude Code"),
            RemoteAgent(kind: "codex", name: "Codex"),
            RemoteAgent(kind: "opencode", name: "OpenCode"),
        ]
    }

    private func makeProjectSettings(usesCustomModels: Bool? = true) -> RemoteProjectSettings {
        RemoteProjectSettings(
            instructions: "",
            most: 4_000,
            models: [
                RemoteOption(id: "coordinator.antigravity", name: "Coordinator", kind: "model", value: "",
                             choices: [
                                .init(value: "", name: "Automatic (Gemini Neon)"),
                                .init(value: "gemini-neon", name: "Gemini Neon"),
                             ]),
                RemoteOption(id: "thread.antigravity", name: "Threads", kind: "model", value: "",
                             choices: [
                                .init(value: "", name: "Automatic (Gemini Helium)"),
                                .init(value: "gemini-helium", name: "Gemini Helium"),
                             ]),
                RemoteOption(id: "thread.claude", name: "Claude Code threads", kind: "model", value: "",
                             choices: [
                                .init(value: "", name: "Automatic (Sonnet 5.6)"),
                                .init(value: "sonnet-5.6", name: "Sonnet 5.6"),
                             ]),
                RemoteOption(id: "thread.codex", name: "Codex threads", kind: "model", value: "gpt-6.2-sol",
                             choices: [
                                .init(value: "", name: "Automatic"),
                                .init(value: "gpt-6.2-sol", name: "GPT-6.2-Sol"),
                             ]),
                RemoteOption(id: "thread.opencode", name: "OpenCode threads", kind: "model",
                             value: "opencode-go/deepseek-v4.1-flash-1214",
                             choices: [
                                .init(value: "", name: "Same as other OpenCode chats"),
                                .init(value: "opencode-go/deepseek-v4.1-flash-1214",
                                      name: "OpenCode Go / DeepSeek V4.1 Flash 1214"),
                             ]),
            ],
            usesCustomModels: usesCustomModels,
            modelEfforts: [
                "coordinator.antigravity": RemoteOption(id: "coordinator.antigravity", name: "Thinking Level",
                                                        kind: "thought_level", value: "",
                                                        choices: [
                                                            .init(value: "", name: "Default"),
                                                            .init(value: "low", name: "Low"),
                                                            .init(value: "medium", name: "Med"),
                                                            .init(value: "high", name: "High"),
                                                        ],
                                                        line: "gemini-neon"),
                "thread.antigravity": RemoteOption(id: "thread.antigravity", name: "Thinking Level",
                                                   kind: "thought_level", value: "medium",
                                                   choices: [
                                                       .init(value: "", name: "Default"),
                                                       .init(value: "low", name: "Low"),
                                                       .init(value: "medium", name: "Med"),
                                                       .init(value: "high", name: "High"),
                                                   ],
                                                   line: "gemini-helium"),
                "thread.codex": RemoteOption(id: "thread.codex", name: "Reasoning",
                                             kind: "thought_level", value: "high",
                                             choices: [
                                                 .init(value: "", name: "Default"),
                                                 .init(value: "low", name: "Low"),
                                                 .init(value: "medium", name: "Med"),
                                                 .init(value: "high", name: "High"),
                                             ],
                                             line: "gpt-6.2-sol"),
                "thread.opencode": RemoteOption(id: "thread.opencode", name: "Effort",
                                                kind: "thought_level", value: "",
                                                choices: [.init(value: "", name: "Default")],
                                                line: "opencode-go/deepseek-v4.1-flash-1214"),
            ]
        )
    }

    func testGroupsFlatWireModelsIntoCoordinatorAndThreadRoleCardsWithPairedEffort() {
        let cards = ProjectModelCards.from(settings: makeProjectSettings(), agents: makeAgents(), threadAgent: "antigravity")
        XCTAssertTrue(cards.isCustomized)

        let coord = cards.coordinator
        XCTAssertEqual(coord?.agentKind, "antigravity")
        XCTAssertEqual(coord?.agentName, "Antigravity")
        XCTAssertEqual(coord?.display, .init(badge: "Auto", primary: "Gemini Neon", isGo: false))
        XCTAssertEqual(coord?.effort?.title, "Thinking Level")
        XCTAssertNil(coord?.effort?.selected)
        XCTAssertEqual(coord?.effort?.choices.map(\.value), ["low", "medium", "high"])
        XCTAssertTrue(coord?.effort?.usesInlineBar == true)

        XCTAssertEqual(cards.threads.count, 4)
        XCTAssertEqual(cards.threads.map(\.agentKind), ["antigravity", "claude", "codex", "opencode"])
        XCTAssertEqual(cards.threads.map(\.isPrimary), [true, false, false, false])

        // Antigravity threads: Automatic + inline Thinking Level paired directly inside card
        XCTAssertEqual(cards.threads[0].display, .init(badge: "Auto", primary: "Gemini Helium", isGo: false))
        XCTAssertEqual(cards.threads[0].effort?.selected, "medium")
        XCTAssertEqual(cards.threads[0].effort?.selectedName, "Med")

        // Claude threads: no effort option -> omitted cleanly
        XCTAssertEqual(cards.threads[1].display, .init(badge: "Auto", primary: "Sonnet 5.6", isGo: false))
        XCTAssertNil(cards.threads[1].effort)

        // Codex threads: explicit pick + Reasoning paired inside card
        XCTAssertEqual(cards.threads[2].display, .init(badge: nil, primary: "GPT-6.2-Sol", isGo: false))
        XCTAssertEqual(cards.threads[2].effort?.title, "Reasoning")
        XCTAssertEqual(cards.threads[2].effort?.selected, "high")

        // OpenCode threads: Go badge extracted, long name shortened, empty effort list hidden
        XCTAssertEqual(cards.threads[3].display, .init(badge: "OpenCode Go", primary: "DeepSeek V4.1 Flash 1214", isGo: true))
        XCTAssertNil(cards.threads[3].effort)
    }

    func testLongModelAndAutomaticDisplayParsing() {
        let sameChats = ProjectModelCards.DisplayModel.parse(
            value: "",
            choice: .init(value: "", name: "Same as other OpenCode chats")
        )
        XCTAssertEqual(sameChats, .init(badge: nil, primary: "Same as other chats", isGo: false))

        let autoPlain = ProjectModelCards.DisplayModel.parse(
            value: "",
            choice: .init(value: "", name: "Automatic")
        )
        XCTAssertEqual(autoPlain, .init(badge: "Auto", primary: "Automatic", isGo: false))

        let otherProvider = ProjectModelCards.DisplayModel.parse(
            value: "openrouter/kimi-k2",
            choice: .init(value: "openrouter/kimi-k2", name: "OpenCode Zen / Kimi K2 Thinking (beta)")
        )
        XCTAssertEqual(otherProvider, .init(badge: "OpenCode Zen", primary: "Kimi K2 Thinking", isGo: false))
    }

    func testDefaultsStateDetectionAndLegacyHostFallback() {
        let defaultSettings = makeProjectSettings(usesCustomModels: false)
        let defaultCards = ProjectModelCards.from(settings: defaultSettings, agents: makeAgents())
        XCTAssertFalse(defaultCards.isCustomized)
        XCTAssertEqual(defaultCards.summaryAgents, ["antigravity"])
        XCTAssertEqual(defaultCards.summaryText, "Antigravity \u{00B7} Gemini Helium")

        let legacyDefault = RemoteProjectSettings(
            instructions: "",
            most: 4_000,
            models: [
                RemoteOption(id: "coordinator.claude", name: "Coordinator", kind: "model", value: "",
                             choices: [.init(value: "", name: "Automatic")]),
                RemoteOption(id: "thread.codex", name: "Threads", kind: "model", value: "",
                             choices: [.init(value: "", name: "Automatic")]),
            ],
            usesCustomModels: nil,
            modelEfforts: nil
        )
        let legacyCards = ProjectModelCards.from(settings: legacyDefault, agents: makeAgents())
        XCTAssertFalse(legacyCards.isCustomized)
        XCTAssertEqual(legacyCards.summaryAgents, ["claude", "codex"])
        XCTAssertEqual(legacyCards.summaryText, "Claude Code \u{00B7} Codex")

        var legacyCustomByEffort = legacyDefault
        legacyCustomByEffort.modelEfforts = [
            "coordinator.claude": RemoteOption(id: "coordinator.claude", name: "Effort", kind: "thought_level",
                                               value: "high",
                                               choices: [.init(value: "", name: "Default"), .init(value: "high", name: "High")],
                                               line: "opus"),
        ]
        XCTAssertTrue(ProjectModelCards.from(settings: legacyCustomByEffort, agents: makeAgents()).isCustomized)
    }

    func testGlobalRoleResolutionAndInlineBarLimit() {
        let modelOption = RemoteOption(id: "model", name: "Model", kind: "model", value: "opencode-go/deepseek-v4.1-flash-1214", choices: [
            .init(value: "opencode-go/deepseek-v4.1-flash-1214", name: "OpenCode Go / DeepSeek V4.1 Flash 1214",
                  supportedEfforts: [
                      .init(value: "low", name: "Low"),
                      .init(value: "medium", name: "Med"),
                      .init(value: "high", name: "High"),
                      .init(value: "xhigh", name: "Max"),
                  ]),
            .init(value: "opencode-go/plain", name: "OpenCode Go / Plain", supportedEfforts: []),
        ])
        let agent = RemoteAgentSettings.Agent(kind: "opencode", name: "OpenCode", options: [modelOption])
        let defaults = RemoteAgentSettings.ProjectDefaults(
            coordinatorAgent: "opencode",
            threadAgent: "opencode",
            models: ["coordinator.opencode": "opencode-go/deepseek-v4.1-flash-1214", "thread.opencode": "opencode-go/plain"],
            efforts: ["coordinator.opencode": ["opencode-go/deepseek-v4.1-flash-1214": "high"]]
        )

        let coordInfo = ProjectModelCards.globalRole(role: "coordinator", agent: agent, defaults: defaults)
        XCTAssertTrue(coordInfo.display.isGo)
        XCTAssertEqual(coordInfo.display.primary, "DeepSeek V4.1 Flash 1214")
        XCTAssertTrue(coordInfo.hasEffort)
        XCTAssertEqual(coordInfo.selectedEffortName, "High")

        let threadInfo = ProjectModelCards.globalRole(role: "thread", agent: agent, defaults: defaults)
        XCTAssertTrue(threadInfo.display.isGo)
        XCTAssertFalse(threadInfo.hasEffort)

        // > 3 live choices switches from inline segmented bar to compact effort sheet pill
        let manyEffort = ProjectModelCards.Effort(
            optionID: "coordinator.codex",
            model: "gpt",
            title: "Reasoning",
            selected: nil,
            choices: [
                .init(value: "low", name: "Low"),
                .init(value: "medium", name: "Med"),
                .init(value: "high", name: "High"),
                .init(value: "xhigh", name: "Max"),
            ]
        )
        XCTAssertFalse(manyEffort.usesInlineBar)
    }

    @MainActor func testHasProjectDefaultsDegradesGracefullyForOlderHosts() async throws {
        let mac = FakeMac()
        let keys = InMemoryPhoneKeys()
        let me = RemoteIdentity(), key = RemoteSSHKey(), kept = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: kept.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.projects] = []
        mac[\.chats] = [:]
        // Older host omits projectDefaults.
        mac[\.agentSettings] = RemoteAgentSettings(
            agents: [.init(kind: "claude", name: "Claude Code", options: [])],
            answersProjects: false,
            projectDefaults: nil
        )
        let link = PhoneLink(kept, world: mac.world(keys))
        link.wake()
        let follow = Task { await link.followSettings() }
        for _ in 0..<50 {
            if link.shownSettings != nil { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(link.shownSettings)
        XCTAssertFalse(link.hasProjectDefaults)
        XCTAssertNil(link.projectDefaults)

        // Newer host sends projectDefaults -> round-trips cleanly.
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let upgraded = RemoteAgentSettings(
            agents: [.init(kind: "claude", name: "Claude Code", options: [])],
            answersProjects: false,
            projectDefaults: .init(coordinatorAgent: "claude", threadAgent: "codex",
                                   models: ["coordinator.claude": "opus"],
                                   efforts: ["coordinator.claude": ["opus": "high"]])
        )
        let decoded = try decoder.decode(RemoteAgentSettings.self, from: encoder.encode(upgraded))
        XCTAssertEqual(decoded.projectDefaults?.model(for: "coordinator", agent: "claude"), "opus")
        XCTAssertEqual(decoded.projectDefaults?.effort(for: "coordinator", agent: "claude", model: "opus"), "high")
        follow.cancel()
    }
}
