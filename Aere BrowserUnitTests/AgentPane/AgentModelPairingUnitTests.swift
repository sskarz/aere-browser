import AereAgentKit
import Foundation
import XCTest

/// (Project models) Which models "Automatic" picks from the lists the real agents send (as probed 2026-12-22: Claude Code's
/// adapter, Codex 0.179.0, Antigravity 1.6.2 with an API key), and what happens when an agent lists newer ones.
final class AgentModelPairingUnitTests: XCTestCase {
    private typealias Row = (value: String, name: String, line: String?)

    private func pair(_ rows: [Row]) -> [String]? {
        let option = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: rows[0].value,
                                           choices: rows.map { .init(value: $0.value, name: $0.name, description: $0.line) })
        return AgentModelPairing.automatic(from: option).map { [$0.coordinator, $0.thread] }
    }

    private let claude: [Row] = [
        ("default", "Default (recommended)", "Opus 5.6"),
        ("opus", "Opus 5.6", "Opus 5.6 · For complex work and everyday tasks · $4/$20 per Mtok"),
        ("fable", "Fable 5.2", "Fable 5.2 · For your toughest challenges · $8/$40 per Mtok"),
        ("sonnet", "Sonnet 5.6", "Sonnet 5.6 · Most efficient for simpler tasks · $2/$10 per Mtok"),
        ("haiku", "Haiku 5.5", "Haiku 5.5 · Fastest for quick answers"),
    ]

    private let codex: [Row] = [
        ("gpt-6.3-astra", "GPT-6.3-Astra", "Our most capable and intuitive model."),
        ("gpt-6.2-sol", "GPT-6.2-Sol", "Fast, go-to model for coding and everyday work."),
        ("gpt-6.2-astra", "GPT-6.2-Astra", "Previous generation model for complex coding and professional work."),
        ("gpt-6.1-terra", "GPT-6.1 Terra", "Efficient model that excels at visual understanding and computer use."),
        ("gpt-6.1-sol", "GPT-6.1-Sol", "Previous generation model for coding and everyday work."),
        ("gpt-6-sol", "GPT-6-Sol", "Legacy model for coding and everyday work."),
        ("gpt-6-luna", "GPT-6-Luna", "Fast and affordable model for easier tasks."),
        ("gpt-5.5", "GPT-5.5", "Legacy coding model."),
    ]

    private let antigravity: [Row] = [
        ("gemini-4-neon", "Gemini 4 Neon", nil), ("gemini-4-carbon", "Gemini 4 Carbon", nil),
        ("gemini-4-helium", "Gemini 4 Helium", nil), ("gemini-4-hydrogen", "Gemini 4 Hydrogen", nil),
        ("gemini-4-argon", "Gemini 4 Argon", nil), ("gemini-3.8-flash", "Gemini 3.8 Flash", nil),
        ("gemini-3.1-pro", "Gemini 3.1 Pro", nil),
    ]

    func testEachAgentsBiggestCoordinatesAndASmallerOneRunsThreads() {
        XCTAssertEqual(pair(claude), ["opus", "sonnet"])
        XCTAssertEqual(pair(codex), ["gpt-6.2-sol", "gpt-6.1-terra"])
        XCTAssertEqual(pair(antigravity), ["gemini-4-neon", "gemini-4-helium"])
        // With an API key Antigravity doesn't list Helium.
        XCTAssertEqual(pair(antigravity.filter { !$0.value.contains("helium") }), ["gemini-4-neon", "gemini-4-hydrogen"])
    }

    func testNewModelsArePickedUpFromTheList() {
        XCTAssertEqual(pair([("gpt-6.10-sol", "GPT-6.10-Sol", "Go-to model for coding.")] + codex)?.first, "gpt-6.10-sol", "6.10 is newer than 6.2")
        XCTAssertEqual(pair(codex + [("gpt-7-terra", "GPT-7 Terra", "Efficient model.")])?.last, "gpt-7-terra", "wherever it is listed")
        // Families nobody has heard of: the one at the top coordinates, the one that says it is the lighter one runs threads.
        XCTAssertEqual(pair([("nova-1", "Nova 1", "Our most capable model."), ("spark-1", "Spark 1", "A lighter model for simpler tasks.")] + codex),
                       ["nova-1", "spark-1"])
        // Nothing says which is small: the next one down.
        XCTAssertEqual(pair([("a-1", "Alpha 1", nil), ("b-1", "Beta 1", nil), ("c-1", "Gamma 1", nil)]), ["a-1", "b-1"])
    }

    func testAstraAndFableAreNeverPicked() {
        XCTAssertNil(pair([("gpt-6.3-astra", "GPT-6.3-Astra", nil), ("fable", "Fable 5.2", nil)]))
        XCTAssertEqual(pair([codex[0], codex[6]]), ["gpt-6-luna", "gpt-6-luna"], "one model left: it does both")
    }

    func testRowsThatAreNotOneModelDontCount() {
        XCTAssertEqual(pair([("orchestrator", "Orchestrator (Neon + Helium)", nil), ("auto", "Auto", nil),
                             ("neon-high", "Gemini 4 Neon (High)", nil), ("neon-low", "Gemini 4 Neon (Low)", nil),
                             ("helium-high", "Gemini 4 Helium (High)", nil)]), ["neon-high", "helium-high"])
        XCTAssertNil(pair([("default", "Default (recommended)", "Opus 5.6")]))
    }
}
