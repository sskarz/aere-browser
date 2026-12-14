@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier, Needs-you QA) The attention note and caption rules against hostile hosts and names. From
/// `AgentMonitorE2ETests+AttentionQA`, whose card and window tests stay in the E2E tier.
@MainActor
final class AgentMonitorUnitTests: AereUnitTestCase {
    /// Hostile hosts and names: one line, no control or bidi characters, ≤ 60 characters in notes and notification
    /// title / body, ports and very long names included.
    func testHostileHostsAndNamesAreSanitised() throws {
        let hosts = ["https://xn--e1afmkfd.xn--p1ai", "https://пример.рф:8443", "https://\(String(repeating: "a", count: 300)).example.com",
                     "https://evil\u{202E}moc.example\u{200B}.com", "https://a\nb.example.com", "https://tab\there\u{0007}.com",
                     "https://[::1]:8080"]
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200B}\u{200E}\u{200F}\u{2028}\u{2029}"))
        for host in hosts {
            for question in [AgentGrantQuestion.open(origin: host), .act(origin: host), .download(origin: host, fileName: "x\u{202E}.exe")] {
                let note = AgentAttentionModel.note(for: question).note
                XCTAssertLessThanOrEqual(note.count, 60, note)
                XCTAssertNil(note.rangeOfCharacter(from: forbidden), "\(host) → \(note.debugDescription)")
                XCTAssertFalse(note.contains("\n"))
            }
        }
        let name = AgentAttentionCaption.singleLine("Claude\u{202E} Code\nNeeds\u{0000}You " + String(repeating: "x", count: 200), limit: 40)
        XCTAssertLessThanOrEqual(name.count, 40)
        XCTAssertNil(name.rangeOfCharacter(from: forbidden), name)
        XCTAssertEqual(AgentAttentionCaption.text(for: { var s = AgentStep(tool: .navigate); s.url = "https://evil%0Aname.example/"; return s }()),
                       "Opening evil name.example")
    }

    /// (Perf) A long text with a limit is folded from its head only; the line is the same as folding the whole text.
    func testSingleLineOfALongTextEqualsFoldingTheWholeText() {
        func whole(_ text: String, limit: Int) -> String {
            var out = ""
            for scalar in text.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator: out += " "
                default: out.unicodeScalars.append(scalar)
                }
            }
            let flat = out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
            guard flat.count > limit else { return flat }
            return String(flat.prefix(limit - 1)) + "…"
        }
        let pieces = ["word", " ", "   ", "\n", "\t", "\u{202E}", "\u{200D}", "e\u{301}", "👩‍👩‍👧", "🇫🇷", "\u{0000}", "日本語",
                      "\u{2028}", "a\u{301}\u{302}\u{303}", " \u{301}", "x"]
        var generator = SystemRandomNumberGenerator()
        for limit in [1, 2, 40, 160, 600] {
            for round in 0..<60 {
                var text = ""
                let count = round % 3 == 0 ? 4 * limit + 200 : Int.random(in: 0...(3 * limit + 100), using: &generator)
                for _ in 0..<count { text += pieces.randomElement(using: &generator)! }
                if round % 5 == 0 { text = String(repeating: " ", count: 3 * limit + 80) + text }
                XCTAssertEqual(AgentAttentionCaption.singleLine(text, limit: limit), whole(text, limit: limit),
                               "limit \(limit), round \(round)")
            }
        }
        let long = String(repeating: "out put\n", count: 2_000)
        XCTAssertEqual(AgentAttentionCaption.singleLine(long, limit: 600), whole(long, limit: 600))
        XCTAssertEqual(AgentAttentionCaption.singleLine(long), whole(long, limit: Int.max))
    }
}
