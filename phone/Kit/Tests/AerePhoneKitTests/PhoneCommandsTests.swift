import AereAgentKit
@testable import AerePhoneKit
import XCTest

final class PhoneCommandsTests: XCTestCase {
    private let all = [
        RemoteAgentCommand(name: "compact"), RemoteAgentCommand(name: "Review"), RemoteAgentCommand(name: "engineering:debug"), RemoteAgentCommand(name: "de-slop"),
        RemoteAgentCommand(name: "new", act: .newChat, aliases: ["clear"]), RemoteAgentCommand(name: "model", act: .model),
    ]

    func testWhatIsLookedFor() {
        XCTAssertEqual(PhoneCommands.query("/"), "")
        XCTAssertEqual(PhoneCommands.query("/Comp"), "comp")
        for text in ["", "compact", " /compact", "/compact ", "/compact now", "/usr/bin", "/a\nb"] { XCTAssertNil(PhoneCommands.query(text), text) }
        XCTAssertEqual(PhoneCommands.found("", in: all), all)
        XCTAssertEqual(PhoneCommands.found("de", in: all).map(\.name), ["de-slop", "engineering:debug", "model"], "what begins with it first")
        XCTAssertEqual(PhoneCommands.found("nothing", in: all), [])
        XCTAssertEqual(PhoneCommands.found("cle", in: all).map(\.name), ["new"], "by its other name")
    }

    func testTheArrowKeysStayInWhatWasFound() {
        let found = Array(all.prefix(3))
        XCTAssertEqual(PhoneCommands.next(after: nil, by: 1, in: found), "compact")
        XCTAssertEqual(PhoneCommands.next(after: nil, by: -1, in: found), "engineering:debug")
        XCTAssertEqual(PhoneCommands.next(after: "compact", by: 1, in: found), "Review")
        XCTAssertEqual(PhoneCommands.next(after: "compact", by: -1, in: found), "compact")
        XCTAssertEqual(PhoneCommands.next(after: "engineering:debug", by: 1, in: found), "engineering:debug")
        XCTAssertEqual(PhoneCommands.next(after: "model", by: 1, in: found), "compact", "it isn't among them any more")
        XCTAssertNil(PhoneCommands.next(after: "compact", by: 1, in: []))
    }

    func testWhatAMessageIs() {
        XCTAssertEqual(PhoneCommands.command(" /Clear  fix the login\nand the footer ", in: all)?.command.does, .newChat)
        XCTAssertEqual(PhoneCommands.command(" /Clear  fix the login\nand the footer ", in: all)?.words, "fix the login\nand the footer")
        for text in ["/usr/bin is empty", "/", "new", "/newer", "a /new"] { XCTAssertNil(PhoneCommands.command(text, in: all), text) }
        // The agent's own name wins over an alias of the app's.
        XCTAssertNil(PhoneCommands.command("/clear", in: [RemoteAgentCommand(name: "clear")] + all)?.command.act)
        XCTAssertEqual(PhoneCommands.spelled("/review the footer", in: all), "/Review the footer")
        XCTAssertEqual(PhoneCommands.spelled("/Compact", in: all), "/compact")
        XCTAssertEqual(PhoneCommands.spelled("/review\n- a\n- b ", in: all), "/Review\n- a\n- b ", "the rest stays as it was written")
        for text in ["/New", "/usr/bin  is empty", "Hello  there"] { XCTAssertEqual(PhoneCommands.spelled(text, in: all), text) }
    }

    func testAChoiceByItsName() {
        let option = RemoteOption(id: "m", name: "Model", kind: "model", value: "a", choices: [
            .init(value: "a", name: "Opus 5 (recommended)"), .init(value: "b", name: "Small Opus"), .init(value: "haiku", name: "Haiku"), .init(value: "never", name: "Never asks", onlyThere: true),
        ])
        XCTAssertEqual(PhoneCommands.choice("HAIKU", of: option)?.value, "haiku")
        XCTAssertEqual(PhoneCommands.choice("opus", of: option)?.value, "a")
        XCTAssertEqual(PhoneCommands.choice("small", of: option)?.value, "b")
        XCTAssertNil(PhoneCommands.choice("never", of: option), "only its Mac can pick that")
        XCTAssertNil(PhoneCommands.choice("", of: option))
        XCTAssertNil(PhoneCommands.choice("gpt", of: option))
    }

    /// One that a newer Aere made up still comes, and isn't taken for the agent's.
    func testAnUnknownAct() throws {
        let command = try JSONDecoder().decode(RemoteAgentCommand.self, from: Data(#"{"name":"fly","line":"","act":"fly"}"#.utf8))
        XCTAssertTrue(command.isUnknown)
        XCTAssertNil(command.does)
        XCTAssertFalse(all[0].isUnknown)
    }
}
