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
                        "make \\\n  all", "if [[ -f a ]]; then npm test; fi", "npm test >&2 | tee x",
                        "grep -v '^$' a", "rg 'x$' | head", "ls functions.md", "npm run enable", "git commit -m \"$(cat <<'EOF'\nMove the source function, cd too\nEOF\n)\" && git push",
                        "V=\"$(cat v)\" npm test", "echo ${X:-a} | wc -l",
                        "(cd sub && npm test)", "for f in $(find . -name '*.ts'); do wc -l \"$f\"; done", "docker run -v \"$(pwd)\":/w node ls .", "diff <(sort a) <(sort b)",
                        "cat > a.py <<'EOF'\nimport os\nprint(os.getcwd(), 'it''s')\nEOF", "git add . && git commit -m \"$(cat <<EOF\nFix it\nEOF\n)\"", "\"$HOME/bin/tool\" --x",
                        "set -euo pipefail; echo \"${PIPESTATUS[0]}\"", "command -v node && node -v", "echo $((1 + 2))"] {
            XCTAssertFalse(ProjectShellPlace.leaves(command, folder: folder), command)
        }
    }

    func testCommandsThatMayLeaveIt() {
        for command in ["cd sub", "cd sub && npm test", "cd ..", "cd", "cd /p/my-app/sub", "cd \"/p/my-app && rm\"", "cd /p/my-app; cd x", "cd /p/my-app && cd sub && ls",
                        "ls; pushd /tmp", "popd", "ls\ncd sub", "ls\r\ncd sub", #"c\d sub"#, #"c"d" sub"#, "c\\\nd sub", "eval \"cd sub\"", "$X /tmp", "c$@d /tmp",
                        "A='b c' $X /tmp", "`echo cd` /tmp", "\"$X\" /tmp", #"$'\x63d' /tmp"#, ". ./env.sh", "source env.sh", "alias npm='x'", "npm() { x; }",
                        "function npm { x; }", "trap 'x' EXIT", "ls && z sub", "...", "if true; then $X; fi", "command -p $X", "> out $X", "2>/dev/null $X", "c{d,} /tmp",
                        "{ cd x; }", "# don't rebuild\nsource ./env.sh\n# it's ready", "echo # x\\\n. ./env.sh", "echo # x\\\ncd sub", ">&2 . ./env.sh", ">|out $GO",
                        "if [[ -f a ]] { . ./env.sh }", "repeat 1 $GO", "V=`git describe --tags` . ./e", "A=${X:-a b} . ./e", "A=$[1 + 2] $GO",
                        "A='a b' . ./e <<< x", "echo $(date)#; . ./e", "[[ x =~ (#) ]]; . ./e", "echo ${X:- #}; . ./e", "echo x\u{A0}#; . ./e", "mapfile -C x a",
                        #"V="$(cat v | tr -d '"')"; source ./e; W="$(cat v | tr -d '"')"; echo ok"#, #"x="$(echo '"')"; . ./e #'"#, #""source" e"#, #"s""ource e"#, #">"" $GO"#,
                        "git commit -m \"$(cat <<'EOF'\na\nEOF\n)\"; cd sub", "\"$(cat <<'EOF'\na\nEOF\n. ./e\nEOF\n)\"", "cat <<E\n'\nE\nc$@d /tmp '", #"x "$(echo '"')"; cd /tmp #'"#,
                        "source</dev/null ./e", "if>x . ./e; then :; fi", ">a> b . ./e", "2>&-. ./e", ">! x . ./e", "1&>x . ./e", "(echo a)# don't\nsource e\n# it's", "(( 1 # 2 )); . ./e",
                        "[[ a == @( # ) ]]; . ./e", "echo '\"$(cat <<'E'\n'; . ./e; echo '\nE\n)\"'", "for x do . ./e; done", "cat <\\\n<E\n'\nE\n. ./e #'", "a=c b=d; >\u{A0} $a$b sub",
                        "jobs -x . ./e", "printf -v 'BASH_ALIASES[go]' '. ./e'\ngo", "print ${galiases[ls]::=foo}", "typeset -fu e; e", "B=(1)x . ./e", "echo *(e:'. ./e':)",
                        "NULLCMD=cd; >x", "command cd sub", "echo \"$(ls\"", "ls )", "$HOME/bin/tool",
                        "\"command\" cd sub", "'command' eval x", "read -ra a <<< \"cd sub\"; \"${a[@]}/\"", "\"$@/\"", "printf \"$@\"", "printf {-v,BASH_ALIASES[go]} '. ./e'\ngo",
                        "printf ?v a b", "read NULLCM{D,x} <<< chdir; > x", "read -A al?ases <<< 'go chdir'", "'export' A=\"${a[@]}\"", "export {A,B}=1", "caf\u{E9}"] {
            XCTAssertTrue(ProjectShellPlace.leaves(command, folder: folder), command)
        }
        XCTAssertTrue(ProjectShellPlace.leaves("cd /p/my-app && ls", folder: nil), "no folder known")
    }

    func testNumbersInACommand() {
        for command in ["echo $((1 + 2 * 3))", "[[ $? -eq 0 ]]", "[[ $# -gt 1 ]] || exit 1", "[[ -n $X ]]", "[[ $X == a* ]]", "[[ 1 -lt 2 ]]", #"[ "$X" -gt 0 ] && echo b"#,
                        #"[ -n "$X" ]"#, #"[ ! -f "$X" ] && ls"#, #"[ "$X" = y ]"#, #"test "$X""#, "[ $? -eq 0 ]", "[ -f a -a -f b ]", "[ -t 1 ]", "[ -v HOME ]", "make; exit $?",
                        "COLUMNS=200 ls", #"printf '%s\n' "a""#, "printf '%d%%' 5", "for i in 1 2; do continue 1; done",
                        "npm test; rc=$?; exit $rc", "lines=$(wc -l < f)", "read -r uid gid", #"printf "100%% done: %s\n" "$X""#, "echo {a,b}>f"] {
            XCTAssertFalse(ProjectShellPlace.leaves(command, folder: folder), command)
        }
        for command in ["echo $((X))", "echo $((1 + X))", "[[ X -eq 0 ]]", "[[ $X -eq 0 ]]", #"[[ 0 -lt "$X" ]]"#, "[[ -t X ]]", "[[ -v $X ]]", #"[[ -v "a[0]" ]]"#, #"test -v "$X""#,
                        "test -v 'a[0]'", #"[ "$X" "$Y" ]"#, #"[ "$X" "$Y" "$Z" ]"#, #"[ "$@" ]"#, "[ $X = y ]", "[ $X ]", #"[ -f a -a "$X" "$Y" ]"#, "[ -t X ]", "return X", "shift $X",
                        "RANDOM=X", "OPTIND=$X ls", "export SECONDS=X", "read SECONDS", "for RANDOM in X; do ls; done", "printf '%d' X", #"printf '%s %5.2f' a "$X""#,
                        "FPATH=/x ls", "fpath=/x", "export FPATH=/x", "cat <<$?\nls\n0\ncd x", "echo {a[X]}>f", "echo {a[$X]}>&2", "echo {a[X]}<<<x", "FUNCNEST=X", "TRY_BLOCK_ERROR=X", #"printf "%${Q}d" "$X""#,
                        #"printf '%\144' X"#, #"printf "%\144" X"#, #"printf '\u0025d' X"#] {
            XCTAssertTrue(ProjectShellPlace.leaves(command, folder: folder), command)
        }
    }

    /// The bash that comes with macOS reads quotes in such a message another way.
    func testAMessageOnlyWhereItIsReadAlike() {
        let message = "git commit -m \"$(cat <<'EOF'\nDon't move\nEOF\n)\""
        XCTAssertFalse(ProjectShellPlace.moves(message, readsNotes: true))
        XCTAssertTrue(ProjectShellPlace.moves(message, readsNotes: false))
        XCTAssertFalse(ProjectShellPlace.moves("echo $(true;# )\nls\n)", readsNotes: true))
        XCTAssertTrue(ProjectShellPlace.moves("echo $(true;# )\nls\n)", readsNotes: false))
        XCTAssertFalse(ProjectShellPlace.moves(message.replacingOccurrences(of: "Don't", with: "Never"), readsNotes: false))
    }

    func testCommandsThatNameTheirFolder() {
        for command in ["cd /p/my-app/sub && npm test", "cd /x && a && b | c 2>&1", "cd \"/x y\" && ls"] { XCTAssertTrue(ProjectShellPlace.namesItsFolder(command), command) }
        for command in ["npm test", "cd sub && ls", "cd /x", "cd /x; a", "cd /x && a; b", "cd /x && a || b", "cd /x && a\nb", "cd /x && a\r\nb", "cd /x && a & b",
                        "cd /x && cd y && a", "cd \"$X\" && a", "cd /x* && a", "cd ~/x && a", #"cd /x && echo \>&rm"#, "cd /x && true ||\u{345}/run",
                        "cd /x && source</dev/null ./e && pwd"] {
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
        var beside = ProjectShellPlace(), plain = helper
        plain.detail = #"{"prompt":"x","subagent_type":"Explore"}"#
        beside.note(plain, folder: folder)
        XCTAssertFalse(beside.mayHaveLeft(besides: "2"))
        var apart = ProjectShellPlace()
        apart.note(helper, folder: folder)
        XCTAssertTrue(apart.mayHaveLeft(besides: "2"), "its steps may not say whose they are")
        var other = ProjectShellPlace()
        other.note(AgentChatToolCall(id: "1", title: "worktree.swift", kind: "read", status: .completed), folder: folder)
        XCTAssertFalse(other.hasLeft)
    }
}
