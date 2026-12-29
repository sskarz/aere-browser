@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (2026-12-29) Which folder a command runs in when the agent doesn't say (`ProjectShellPlace`).
final class ProjectShellPlaceUnitTests: XCTestCase {
    private let folder = "/p/my-app"

    func testCommandsThatStayInTheFolder() {
        for command in ["npm test", "git status && npm run build", "cd /p/my-app", "cd /p/my-app/", "cd /p/my-app && npm test",
                        "cd \"/p/my-app\" && npm test 2>&1 | tail -5", "cd '/p/my-app' && ls", "FOO=1 npm test > out.txt 2>&1", "echo hi 2> err",
                        "git commit -m \"enable the source function()\"", #"curl -d '{"a":1,"b":[2]}' http://x"#, "[ -f a ] && echo b", "rm *.{a,b}",
                        "echo $HOME", "git -C sub status", "for a in *.txt; do wc $a; done", "ls ../x", "./cd-tool",
                        "git commit -m \"$(cat <<'EOF'\nFix it, don't move\n- the source\n\nEOF\n)\"", "# don't rebuild\nnpm test\n# it's ready", "npm test # source it",
                        "make \\\n  all", "if [[ -f a ]]; then npm test; fi", "npm test >&2 | tee x"] {
            XCTAssertFalse(ProjectShellPlace.leaves(command, folder: folder), command)
        }
    }

    func testCommandsThatMayLeaveIt() {
        for command in ["cd sub", "cd sub && npm test", "cd ..", "cd", "cd /p/my-app/sub", "cd \"/p/my-app && rm\"", "cd /p/my-app; cd x", "cd /p/my-app && cd sub && ls",
                        "ls; pushd /tmp", "popd", "ls\ncd sub", "ls\r\ncd sub", #"c\d sub"#, #"c"d" sub"#, "c\\\nd sub", "eval \"cd sub\"", "$X /tmp", "c$@d /tmp",
                        "A='b c' $X /tmp", "`echo cd` /tmp", "\"$X\" /tmp", #"$'\x63d' /tmp"#, ". ./env.sh", "source env.sh", "alias npm='x'", "npm() { x; }",
                        "function npm { x; }", "trap 'x' EXIT", "ls && z sub", "...", "if true; then $X; fi", "command -p $X", "> out $X", "2>/dev/null $X", "c{d,} /tmp",
                        "{ cd x; }", "# don't rebuild\nsource ./env.sh\n# it's ready", "echo # x\\\n. ./env.sh", "echo # x\\\ncd sub", ">&2 . ./env.sh", ">|out $GO",
                        "if [[ -f a ]] { . ./env.sh }", "repeat 1 $GO", "cat <<E\n'\nE\nc$@d /tmp '", #"x "$(echo '"')"; cd /tmp #'"#] {
            XCTAssertTrue(ProjectShellPlace.leaves(command, folder: folder), command)
        }
        XCTAssertTrue(ProjectShellPlace.leaves("cd /p/my-app && ls", folder: nil), "no folder known")
    }

    func testCommandsThatNameTheirFolder() {
        for command in ["cd /p/my-app/sub && npm test", "cd /x && a && b | c 2>&1", "cd \"/x y\" && ls"] { XCTAssertTrue(ProjectShellPlace.namesItsFolder(command), command) }
        for command in ["npm test", "cd sub && ls", "cd /x", "cd /x; a", "cd /x && a; b", "cd /x && a || b", "cd /x && a\nb", "cd /x && a\r\nb", "cd /x && a & b",
                        "cd /x && cd y && a", "cd \"$X\" && a", "cd /x* && a", "cd ~/x && a", #"cd /x && echo \>&rm"#] {
            XCTAssertFalse(ProjectShellPlace.namesItsFolder(command), command)
        }
    }

    func testAStepCountsUntilItIsRead() {
        func step(_ id: String, _ command: String?, _ status: AgentChatToolStatus = .pending) -> AgentChatToolCall {
            AgentChatToolCall(id: id, title: "t", kind: "execute", status: status, detail: command.map { #"{"command":"\#($0)"}"# })
        }
        var place = ProjectShellPlace()
        place.note(step("1", nil), folder: folder)
        XCTAssertTrue(place.mayHaveLeft(besides: "2"), "it doesn't say yet what it runs")
        XCTAssertFalse(place.mayHaveLeft(besides: "1"), "the one that is asked about")
        place.note(step("1", "ls"), folder: folder)
        XCTAssertFalse(place.mayHaveLeft(besides: "2"))
        place.note(step("1", "ls", .completed), folder: folder)
        XCTAssertFalse(place.hasLeft)
        place.note(step("2", "cd x"), folder: folder)
        XCTAssertTrue(place.mayHaveLeft(besides: "3"))
        place.note(step("2", "cd x", .completed), folder: folder)
        place.note(step("3", "cd /p/my-app", .completed), folder: folder)
        XCTAssertTrue(place.mayHaveLeft(besides: "2"), "for the rest of the chat, also for a step with the same number")

        var cut = ProjectShellPlace()
        cut.note(AgentChatToolCall(id: "1", title: "t", kind: "execute", status: .completed, detail: #"{"command":"ls"#), folder: folder)
        XCTAssertTrue(cut.hasLeft, "not all of it is there")
        var tree = ProjectShellPlace()
        tree.note(AgentChatToolCall(id: "1", title: "EnterWorktree", kind: "other", status: .completed), folder: folder)
        XCTAssertTrue(tree.hasLeft)
        var forgotten = ProjectShellPlace()
        forgotten.note(step("1", "cd x"), folder: folder)
        forgotten.note(AgentChatToolCall(id: "1", title: "", kind: "other", status: .completed), folder: folder)
        XCTAssertTrue(forgotten.hasLeft, "its end no longer says what it was")
        var helper = AgentChatToolCall(id: "1", title: "Look around", kind: "think", status: .pending, detail: #"{"prompt":"x","isolation":"worktree"}"#)
        helper.isHelper = true
        var apart = ProjectShellPlace()
        apart.note(helper, folder: folder)
        XCTAssertTrue(apart.mayHaveLeft(besides: "2"), "its steps may not say whose they are")
        var other = ProjectShellPlace()
        other.note(AgentChatToolCall(id: "1", title: "worktree.swift", kind: "read", status: .completed), folder: folder)
        XCTAssertFalse(other.hasLeft)
    }
}
