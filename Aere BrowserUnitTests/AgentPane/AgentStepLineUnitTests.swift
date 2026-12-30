@testable import AereAgentKit
import Foundation
import XCTest

/// The one line for an agent's steps (docs/features/agent-step-line.md): what it says at each moment, by a clock of the test's own.
/// Here and in phone/Kit, by a link.
final class AgentStepLineUnitTests: XCTestCase {
    private struct Step: AgentStepSaid {
        var id = "1", title = "", kind = "other"
        var detail: String?, summary: String?, words: String?, said: String?
        var stepPaths: [String] = []
        var tense = AgentStepWords.Tense.runs
        var isHelper = false
        var helper: String?
        var began: Date?, ended: Date?
    }

    /// Plays a turn, a tenth of a second at a time.
    private struct Play {
        var line = AgentStepLine(), steps: [Step] = [], now = 0.0
        var waiting: String?, instead: String?
        /// Each sentence as it came, and when.
        var said: [(at: Double, words: String)] = []
        var clock: String?, shown: AgentStepLine.Shown?
        private var phrases = 0

        static func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_000 + seconds) }

        mutating func look() {
            var count = phrases
            let work = AgentStepLine.Work(steps: AgentLineStep.of(steps), waiting: waiting, began: Self.date(0), instead: instead)
            let (shown, again) = line.look(at: Self.date(now), work, holding: 4) { count += 1; return "Doodling \(count)" }
            phrases = count
            XCTAssertGreaterThan(again, Self.date(now), "it never asks to be looked at again at once")
            if said.last?.words != shown.sentence { said.append((now, shown.sentence)) }
            clock = shown.clock(at: Self.date(now))
            self.shown = shown
        }

        mutating func wait(_ seconds: Double) {
            for _ in 0..<Int((seconds * 10).rounded()) {
                now = (now * 10 + 1).rounded() / 10
                look()
            }
        }

        mutating func start(_ step: Step) {
            var step = step
            step.began = Self.date(now)
            steps.append(step)
            look()
        }

        mutating func end(_ id: String, _ tense: AgentStepWords.Tense = .done) {
            let index = steps.firstIndex { $0.id == id }!
            steps[index].tense = tense
            steps[index].ended = Self.date(now)
            look()
        }

        var sentence: String { said.last?.words ?? "" }
    }

    private func read(_ id: String, _ file: String) -> Step { Step(id: id, kind: "read", stepPaths: ["/a/\(file)"]) }
    private func search(_ id: String, _ query: String) -> Step { Step(id: id, title: "websearch", detail: #"{"query":"\#(query)"}"#) }
    private func run(_ id: String, _ command: String) -> Step { Step(id: id, title: command, kind: "execute") }

    // MARK: When

    func testAStepIsNamedAtOnceAndItsWordsStayAMomentAfterIt() {
        var play = Play()
        play.look()
        XCTAssertEqual(play.sentence, "Doodling 1")
        play.wait(1)
        play.start(search("1", "ink"))
        XCTAssertEqual(play.sentence, "Searching the web for “ink”")
        play.wait(1)
        play.end("1")
        play.wait(1.2)
        XCTAssertEqual(play.sentence, "Searching the web for “ink”", "no jump to “Searched” between two steps")
        play.wait(0.2)
        XCTAssertEqual(play.sentence, "Doodling 2")
        XCTAssertEqual(play.said.count, 3)
    }

    /// (Real agents, 2026-12-29) Claude Code's and Antigravity's next step often comes a blink after the last one's sentence went.
    func testPlayfulWordsDontFlickerEither() {
        var play = Play()
        play.look()
        play.wait(0.2)
        for index in 0..<6 {
            play.start(read("\(index)", "\(index).swift"))
            play.wait(0.3)
            play.end("\(index)")
            play.wait(1.4)
        }
        play.wait(3)
        XCTAssertGreaterThan(play.said.count, 11)
        for (one, next) in zip(play.said, play.said.dropFirst()) { XCTAssertGreaterThanOrEqual(next.at - one.at, 0.79, "\(one.words) → \(next.words)") }
    }

    func testQuickStepsDontFlicker() {
        var play = Play()
        for index in 0..<20 {
            play.start(read("\(index)", "\(index).swift"))
            play.wait(0.2)
            play.end("\(index)")
            play.wait(0.1)
        }
        play.wait(3)
        for (one, next) in zip(play.said, play.said.dropFirst()) { XCTAssertGreaterThanOrEqual(next.at - one.at, 0.79, "\(one.words) → \(next.words)") }
        XCTAssertLessThan(play.said.count, 11)
    }

    func testPlayfulWordsChangeEveryFewSeconds() {
        var play = Play()
        play.look()
        play.wait(9)
        XCTAssertEqual(play.said.map(\.words), ["Doodling 1", "Doodling 2", "Doodling 3"])
        XCTAssertEqual(play.clock, "9 s", "the whole turn's time")
    }

    func testAStepsOwnSecondsShowOnceItTakesAWhile() {
        var play = Play()
        play.wait(5)
        play.start(run("1", "npm test"))
        play.wait(2.9)
        XCTAssertEqual(play.sentence, "Running the tests")
        XCTAssertNil(play.clock)
        play.wait(0.2)
        XCTAssertEqual(play.clock, "3 s")
        play.wait(71)
        XCTAssertEqual(play.clock, "1:14")
        play.end("1")
        play.wait(1)
        XCTAssertEqual(play.clock, "1:14", "it stands still with its step")
    }

    func testAChatOpenedAgainShowsTheStepsTrueTime() {
        var play = Play()
        play.steps = [run("1", "swift build")]
        play.steps[0].began = Play.date(0)
        play.now = 82
        play.look()
        XCTAssertEqual(play.sentence, "Building the project")
        XCTAssertEqual(play.clock, "1:22")
    }

    // MARK: Several at once

    func testSeveralOfAKindAreCountedAndTheCountDoesntFall() {
        var play = Play()
        for index in 1...4 { play.start(search("\(index)", "q\(index)")) }
        play.wait(1)
        XCTAssertEqual(play.sentence, "Searching the web for 4 things")
        play.end("2")
        play.wait(1)
        XCTAssertEqual(play.sentence, "Searching the web for 4 things")
        play.end("1")
        play.end("4")
        play.wait(1)
        XCTAssertEqual(play.sentence, "Searching the web for “q3”", "the last one has its name again")
    }

    func testSeveralThatEndTogetherKeepTheirWords() {
        var play = Play()
        for index in 1...3 { play.start(read("\(index)", "\(index).swift")) }
        play.wait(1)
        for index in 1...3 { play.end("\(index)") }
        play.wait(1)
        XCTAssertEqual(play.sentence, "Reading 3 files")
        play.wait(0.5)
        XCTAssertTrue(play.shown?.isByHand == true)
    }

    func testOnlyThoseOfAKindAreCounted() {
        var play = Play()
        play.start(read("1", "a.swift"))
        play.start(read("2", "b.swift"))
        play.start(run("3", "npm test"))
        play.wait(1)
        play.end("3")
        play.wait(1)
        XCTAssertEqual(play.sentence, "Reading 2 files", "the command was none of them")
        play.end("1")
        play.end("2")
        play.start(run("4", "npm test"))
        play.start(run("5", "swift build"))
        play.start(run("6", "ls"))
        play.wait(1)
        XCTAssertEqual(play.sentence, "Running 3 commands")
    }

    func testTheSecondsOfSeveralEndWithThem() {
        var play = Play()
        for index in 1...2 { play.start(read("\(index)", "\(index).swift")) }
        play.wait(5)
        for index in 1...2 { play.end("\(index)") }
        play.wait(0.1)
        XCTAssertEqual(play.clock, "5 s")
        play.wait(1.1)
        XCTAssertEqual(play.clock, "5 s")
    }

    func testOfDifferentOnesTheLongestRunningIsNamedUntilItEnds() {
        var play = Play()
        play.start(run("1", "npm test"))
        play.wait(1)
        play.start(read("2", "Footer.swift"))
        play.wait(1)
        play.start(search("3", "baseline"))
        play.wait(1)
        XCTAssertEqual(play.sentence, "Running the tests and 2 more steps")
        XCTAssertEqual(play.shown?.others(isShort: true), "and 2 more", "where there is little room; the name before it is cut")
        XCTAssertEqual(play.shown?.rest.contains("more"), false)
        play.end("2")
        play.wait(1)
        XCTAssertEqual(play.sentence, "Running the tests and 1 more step")
        play.end("1")
        play.wait(1)
        XCTAssertEqual(play.sentence, "Searching the web for “baseline”")
        XCTAssertEqual(play.said.map(\.words).filter { $0.contains("Footer") }, [])
    }

    func testAHelperIsNamedNotItsOwnSteps() {
        var play = Play()
        play.start(Step(id: "h", title: "Task", kind: "think", summary: "Read the notes", isHelper: true))
        var inner = read("1", "beta-51.md")
        inner.helper = "h"
        play.start(inner)
        play.wait(1)
        XCTAssertEqual(play.sentence, "A helper is reading the notes")
        play.end("1")
        play.wait(1)
        XCTAssertEqual(play.sentence, "A helper is reading the notes")
        play.end("h")
        play.wait(0.1)
        XCTAssertTrue(play.shown?.isByHand == true, "after minutes of work it doesn't stay on")
    }

    // MARK: The person

    func testItWaitsForThePersonAtOnceAndStill() {
        var play = Play()
        play.start(run("1", "git push"))
        play.steps[0].tense = .waits
        play.waiting = "Waiting for you"
        play.wait(0.1)
        XCTAssertEqual(play.sentence, "Waiting for you")
        XCTAssertTrue(play.shown?.isStill == true)
        play.wait(60)
        XCTAssertNil(play.clock, "nobody is timed")
        play.waiting = nil
        play.steps[0].tense = .runs
        play.steps[0].began = Play.date(play.now)
        play.wait(0.1)
        XCTAssertEqual(play.sentence, "Pushing changes")
        XCTAssertNil(play.clock)
    }

    func testARefusedStepSaysSoForAMoment() {
        var play = Play()
        play.start(run("1", "rm -rf old-build"))
        play.wait(1)
        play.end("1", .refused)
        play.wait(0.1)
        XCTAssertEqual(play.sentence, "Didn't delete old-build")
        play.wait(2)
        XCTAssertTrue(play.shown?.isByHand == true)
    }

    // MARK: No name yet

    func testAStepWithoutANameKeepsTheLastWordsForAMoment() {
        var play = Play()
        play.start(search("1", "Linear"))
        play.wait(1)
        play.end("1")
        play.start(Step(id: "2", title: "execute"))
        play.wait(0.5)
        XCTAssertEqual(play.sentence, "Searching the web for “Linear”")
        play.steps[1].detail = #"{"code":"await tools.linear.list_issues({})"}"#
        play.wait(0.8)
        XCTAssertEqual(play.sentence, "Using Linear: list issues")
        play.end("2")
        play.wait(3)
        play.start(Step(id: "3"))
        XCTAssertTrue(play.shown?.isByHand == true)
        play.wait(1.4)
        XCTAssertEqual(play.sentence, "Using a tool", "it runs and says no more: that is said")
    }

    func testAStepOfAnOlderAereHasNoClock() {
        var play = Play()
        play.steps = [run("1", "npm test")]
        play.wait(20)
        XCTAssertEqual(play.sentence, "Running the tests")
        XCTAssertNil(play.clock)
        play.steps[0].tense = .done
        play.wait(1.2)
        XCTAssertEqual(play.sentence, "Running the tests")
        play.wait(0.5)
        XCTAssertTrue(play.shown?.isByHand == true)
    }

    func testWhatACoordinatorReadsStandsInsteadOfPlayfulWords() {
        var play = Play()
        play.instead = "Reading what t2 found"
        play.wait(5)
        XCTAssertEqual(play.said.map(\.words), ["Reading what t2 found"])
        XCTAssertEqual(play.clock, "5 s")
    }

    // MARK: Words

    private func says(_ step: Step, _ tense: AgentStepWords.Tense = .runs) -> String {
        var step = step
        step.tense = tense
        return AgentStepWords.sentence(step)
    }

    func testWhatOpenCodeDoesHasWords() {
        XCTAssertEqual(says(search("1", "agent chat")), "Searching the web for “agent chat”")
        XCTAssertEqual(says(Step(title: "webfetch", detail: #"{"url":"https://learn.chatgpt.com/docs/agents?key=1#x"}"#)), "Reading learn.chatgpt.com/docs/agents")
        XCTAssertEqual(says(Step(title: "execute", detail: #"{"code":"return 1"}"#), .done), "Ran a script")
        XCTAssertEqual(says(Step(title: "execute", detail: #"{"code":"await tools.linear.list_issues(); await tools.github.search()"}"#)), "Running a script")
    }

    func testAnAddressNeverShowsWhatMayBeAKey() {
        XCTAssertEqual(AgentStepWords.page("https://me:secret@www.apple.com/mac/?token=1"), "apple.com/mac")
        XCTAssertEqual(AgentStepWords.page("https://hooks.example.com/services/T0/a8Fh29sKq01LmZx77Pq0Z"), "hooks.example.com/services/T0/…")
        XCTAssertEqual(AgentStepWords.page("git+https://aere.app/a?key=1"), "aere.app/a")
        XCTAssertEqual(AgentStepWords.page("https://aere.app/a;session=x/b"), "aere.app/a")
        XCTAssertEqual(AgentStepWords.page("https://aere.app/docs#token=x"), "aere.app/docs")
        XCTAssertNil(AgentStepWords.page("not an address"))
        // Cut: a password may have lost its "@", a key its end.
        XCTAssertNil(AgentStepWords.page("https://aB1aB1aB1aB1…"))
        XCTAssertNil(AgentStepWords.page("https://" + String(repeating: "aB1", count: 100)))
        XCTAssertEqual(AgentStepWords.page("https://aere.app/docs/aB1aB1aB…"), "aere.app/docs/…")
        XCTAssertEqual(AgentStepWords.page("https://aere.app/docs/?key=aB1…"), "aere.app/docs")
    }

    func testTheLineNeverHasAnAddressWithItsQuery() {
        for step in [run("1", #"open "https://me:pw@site.com/cb?token=SECRET""#), run("2", "cat https://site.com/cb?token=SECRET"),
                     Step(id: "3", title: "Read https://site.com/cb?token=SECRET", kind: "read"), Step(id: "4", title: "Open https://site.com/cb?token=SECRET now", kind: "other")] {
            let line = AgentLineStep(step)
            XCTAssertTrue(line.rest.contains("site.com/cb"), line.rest)
            XCTAssertFalse(line.rest.contains("SECRET") || line.rest.contains("pw"), line.rest)
        }
    }

    func testWhereACommandsOutputGoesIsNoPartOfIt() {
        for (command, words) in [
            ("cat heron.txt swift.txt wren.txt", "Reading 3 files"), ("tail +5 log.txt", "Reading log.txt"), ("bat -l rust a.rs", "Reading a.rs"),
            ("touch a.txt b.txt", "Creating 2 files"), ("touch -t 2026 a.txt", "Creating a.txt"), ("head --lines 5 a.rs", "Reading a.rs"),
            ("cat -n a.rs b.rs", "Reading 2 files"),
            ("cat src/a.rs 2>/dev/null", "Reading a.rs"), ("tail -n 50 log.txt 2>&1", "Reading log.txt"), ("cat a.rs > /dev/null", "Reading a.rs"),
            ("cat a.rs 2>errors.txt", "Reading a.rs"), ("cat a.rs 1> b.rs", "Writing b.rs"), ("rm -f a.txt &>/dev/null", "Deleting a.txt"),
            ("touch a.txt >&2", "Creating a.txt"), ("cat < a.txt", "Reading a file"), ("echo a 2>/dev/null >>c\\ d.txt", "Writing c d.txt"),
            ("cat > notes.md << 'EOF'\nrm b\nEOF", "Writing notes.md"), ("cd a <<EOF\nrm b\nEOF", "Running a command"), ("grep '2>1' a.txt", "Searching for “2>1”"),
            ("bash -lc 'cat a.rs 2>/dev/null'", "Reading a.rs"), ("cd a 2>/dev/null; ls", "Listing files"), ("cd a &>/dev/null && ls", "Listing files"),
            ("sed 's/a/b/'", "Reading text"), ("python3 -c 'print(1.5)'", "Running a script"),
        ] {
            XCTAssertEqual(says(run("1", command)), words, command)
        }
        // Not the same command as without the arrow.
        XCTAssertEqual(AgentStepWords.shellCommand("bash -c 'ls' > a"), "'ls' > a")
        XCTAssertEqual(AgentStepWords.shellCommand("bash -c ls; >a"), "ls; >a")
        XCTAssertEqual(AgentStepWords.shellCommand("bash -c 'ls' )"), "'ls' )")
        XCTAssertEqual(AgentStepWords.shellCommand("bash -c 'ls -la'"), "ls -la")
    }

    func testACommandThatDeletesSaysSoWhereverThatStands() {
        for (command, words) in [
            ("ls; rm -rf /a/build", "Listing files and deleting build"), ("rg x && sudo rm a b", "Searching for “x” and deleting files"),
            ("rm a; ls; rm b", "Deleting files"), ("rm a && ls", "Deleting a"), ("rm a b", "Deleting files"),
            ("bash -lc 'ls | xargs rm'", "Listing files and deleting files"), ("find . -name '*.o' -delete", "Deleting files"),
            ("git add -A && git commit -m 'Fix: rm the old one'", "Saving a commit"), ("cd a && git add b.txt && git -C . commit -qm x && git push -u origin c", "Saving a commit and pushing changes"),
            ("npm test && git add . && git commit -am x", "Running the tests and saving a commit"), ("npm test && git commit -am x; git push", "Running the tests and pushing changes"),
            ("git push && git commit -m x", "Pushing changes"), ("git add -A", "Staging changes"), ("git add a; git commit --dry-run", "Staging changes"), ("ls && git push --dry-run", "Listing files"),
            ("rm a && git commit -am x", "Deleting a and saving a commit"), ("ls; rm a; git push", "Listing files, deleting a and pushing changes"), ("git log commit push", "Reading the history"),
            ("bash -lc 'git add a && git commit -m \"a; b\"'", "Saving a commit"), ("git status; git clean -fd", "Checking the changes and deleting files"), ("for f in *; do rm $f; done", "Running a command and deleting files"),
            ("ls; (rm a)", "Listing files and deleting a"), ("echo $(rm a)", "Printing a message and deleting a"), ("cat rm; grep rm a", "Reading rm"),
            ("find . -name rm", "Finding files"), ("find . -exec rm {} +", "Finding files and deleting files"), ("git commit -m clean", "Saving a commit"),
        ] {
            XCTAssertEqual(says(run("1", command)), words, command)
            let line = AgentLineStep(run("1", command))
            XCTAssertEqual([line.verb, line.link, line.rest].filter { !$0.isEmpty }.joined(separator: " "), words)
        }
        let step = run("1", "ls; rm a")
        XCTAssertEqual(says(step, .done), "Listed files and deleted a")
        XCTAssertEqual(says(step, .failed), "Couldn't list files and delete a")
        XCTAssertEqual(says(step, .waits), "Waiting to list files and delete a")
        XCTAssertEqual(says(step, .stopped), "Stopped listing files and deleting a")
        let pushes = run("1", "git add -A && git commit -m x && git push")
        XCTAssertEqual(says(pushes, .done), "Saved a commit and pushed changes")
        XCTAssertEqual(says(pushes, .failed), "Couldn't save a commit and push changes")
        // What its own words leave out.
        var own = Step(title: "Terminal", kind: "execute", detail: #"{"command":"ls; rm -rf build"}"#)
        for (summary, words) in [("List files", "Listing files and deleting build"), ("Tidy", "Tidy and deleting build"), ("Remove the old build", "Removing the old build")] {
            own.summary = summary
            XCTAssertEqual(says(own), words)
        }
        own.summary = String(repeating: "Look at files ", count: 30)
        XCTAssertTrue(says(own).hasSuffix("… and deleting build"), says(own))
    }

    /// Bug class (review, 2026-12-27): a command whose first line, quotes, comment or wrapper hid that it deletes, and others that
    /// only looked as if they did. The Rust app has the same rows (crates/aere-steps).
    func testACommandIsReadAsAShellReadsIt() {
        let long = String(repeating: "a", count: 300)
        for (command, words) in [
            ("ls\nrm -rf build", "Listing files and deleting build"),
            ("echo \(long); rm -rf build", "Printing a message and deleting build"),
            ("ls && \\\n  rm -rf build", "Listing files and deleting build"),
            ("cd x && \\\n  npm test", "Running the tests"),
            ("ls\r\nrm a", "Listing files and deleting a"),
            ("cat > a.sh <<'EOF'\nrm x\nEOF\nrm c", "Writing a.sh and deleting c"),
            ("cat > a.sh <<'EOF'\nrm x\nEOF", "Writing a.sh"),
            ("x=$((1<<3))\nrm a", "Deleting a"),
            ("((a << 2)); rm a", "Deleting a"),
            ("git log clean -5", "Reading the history"),
            ("git checkout -b clean --track o/x", "Switching branches"),
            ("git commit -m clean -a", "Saving a commit"),
            ("git clean -n", "Running git clean"),
            ("git clean -fd", "Deleting files"),
            ("git rm --cached old.txt", "Running git rm"),
            ("git -C repo rm old.txt", "Deleting old.txt"),
            ("ls | xargs grep rm", "Listing files"),
            ("ls | xargs -n 1 rm", "Listing files and deleting files"),
            ("find . -name '-delete'", "Finding files"),
            ("find . -name '*.o' -delete", "Deleting files"),
            ("# don't keep it\nrm -rf build", "Deleting build"),
            ("ls # and then; rm b", "Listing files"),
            ("rm a.txt # the old one", "Deleting a.txt"),
            ("sudo -u me rm a", "Deleting a"),
            ("env -i rm a", "Deleting a"),
            ("timeout 10 rm a", "Deleting a"),
            ("if rm a; then ls; fi", "Deleting a"),
            ("command -v rm", "Looking up a program"),
            ("cd a && bash -c 'rm -rf b'", "Deleting b"),
            ("bash -e -c 'rm b'", "Deleting b"),
            ("sh -c \"rm a\" && ls", "Deleting a"),
            ("echo \"$(rm a)\"", "Printing a message and deleting a"),
            ("echo `rm a`", "Printing a message and deleting a"),
            ("echo '$(rm a)'", "Printing a message"),
            ("find . -exec sh -c 'rm \"$1\"' _ {} \\;", "Finding files and deleting files"),
            ("tar -C x -xf a", "Unpacking files"),
            ("tar czf x.tgz a", "Packing files"),
            ("python tool.py -c conf.yaml", "Running tool.py"),
            ("rm {a,b}.txt", "Deleting files"),
            ("rm a?.txt", "Deleting files"),
            ("open 'example.com/cb?token=abc123'", "Opening cb"),
            ("git commit -m \"$(cat <<'EOF'\nFix: don't crash (really\n1) drop `rm -rf x`\nEOF\n)\" && rm -rf build", "Saving a commit and deleting build"),
            ("git commit -m \"$(cat <<'EOF'\n1) drop `rm -rf build`\nEOF\n)\"", "Saving a commit"),
            ("find . -type f -exec grep -q x {} \\; -exec rm {} +", "Finding files and deleting files"),
            ("bash -euo pipefail -c 'rm -rf build'", "Deleting build"),
            ("bash -o pipefail -c 'ls'", "Listing files"),
            ("bash <<'EOF'\ncd a\nrm -rf build\nEOF", "Deleting build"),
            ("bash tools/a.sh <<'EOF'\nrm b\nEOF", "Running a.sh"),
            ("echo $'it\\'s'; rm -rf build", "Printing a message and deleting build"),
            ("eval \"rm a\"", "Deleting a"),
            ("doas rm a", "Deleting a"),
            ("npx -y rimraf dist", "Deleting dist"),
            ("[[ $a =~ ^(rm|x)$ ]] && ls", "Listing files"),
            ("[[ -f a && -f b ]]; rm a", "Deleting a"),
            ("names=(rm x); ls", "Listing files"),
            ("perl -0777 -i -pe 's/KEY=.*/KEY=a.secret/' .env", "Running a script"),
            ("python3 -uc 'k=\"a/secret\"'", "Running a script"),
            ("node -p \"require('./package.json').version\"", "Running a script"),
            ("node --eval 'a.b'", "Running a script"),
            ("bash -e build.sh", "Running build.sh"),
            ("python3 'print(a.secret)'", "Running a script"),
            ("sed -e 's/A/x/' -e 's/B/secret/' < a.txt > b.txt", "Reading text"),
            ("ls | xargs sed -i '' 's/OLD/secret/'", "Listing files"),
            ("xargs sed -i '' 's/OLD/secret/'", "Editing a file"),
            ("sed -i '' -e 's/a/b/' a.txt", "Editing a.txt"),
            ("sed -i.bak 's/a/b/' a.txt", "Editing a.txt"),
            ("sed -n 1,20p a.txt", "Reading a.txt"),
            ("sed -ne 1,20p a.txt", "Reading a.txt"),
            ("awk -F: '{print $1}' a.txt", "Reading a.txt"),
            ("open -a Foo --args --password secret", "Opening Foo"),
            ("git 'https://a.com/x?key=SECRET'", "Running git"),
            ("names=($(rm -v a)); ls", "Listing files and deleting a"),
            ("names=(\n a # don't\n rm\n)\nrm c", "Deleting c"),
            ("y=$((1<<3\n)); rm b", "Deleting b"),
            ("echo $(ls # don't\n); rm b", "Printing a message and deleting b"),
            ("sed -i.bak -Ee 's/A/secret/' -e 's/B/x/'", "Editing a file"),
            ("sed --expression 's/A/secret/' a.txt", "Reading a.txt"),
            ("find . -exec grep -x rm {} \\;", "Finding files"),
            ("if [[ $a =~ ^(rm|ls)$ ]]; then ls; fi", "Listing files"),
            ("bash -euo pipefail <<'EOF'\nrm -rf build\nEOF", "Deleting build"),
            ("bash -s a <<EOF\nrm b\nEOF", "Deleting b"),
        ] {
            XCTAssertEqual(says(run("1", command)), words, command)
        }
    }

    func testACommandIsTakenFromTheInputNotItsTitle() {
        func step(_ title: String, _ command: String, _ key: String = "command") throws -> Step {
            let detail = try String(decoding: JSONSerialization.data(withJSONObject: [key: command]), as: UTF8.self)
            return Step(title: title, kind: "execute", detail: detail)
        }
        XCTAssertEqual(try says(step("ls", "ls\nrm -rf build")), "Listing files and deleting build")
        XCTAssertEqual(try says(step("Terminal", "npm test", "CommandLine")), "Running the tests")
        XCTAssertEqual(try says(step("Terminal", "aere read; rm -rf build")), "Using the browser and deleting build")
        XCTAssertEqual(try AgentStepWords.group(of: step("Terminal", "aere read")), .aere)
        for title in ["aere_chat.tabs", "aere_chat/tabs", "aere_chat: tabs", "mcp__aere_chat__tabs", "mcp_aere_chat_navigate"] {
            XCTAssertEqual(AgentStepWords.group(of: Step(title: title, kind: "other")), .aere, title)
        }
        XCTAssertEqual(says(Step(title: "mcp_aere_chat_navigate", kind: "other")), "Using navigate")
        XCTAssertEqual(says(Step(title: "aere_chat/navigate", kind: "other")), "Using navigate")
        XCTAssertEqual(says(Step(title: "aere_chat: navigate", kind: "other")), "Using navigate")
        XCTAssertEqual(says(run("1", "")), "Running a command")
        // The agent's own words say it only with a verb.
        for (own, words) in [("Check that the working tree is clean", "Checking that the working tree is clean and deleting build"), ("Clean the build folder", "Cleaning the build folder")] {
            var step = try! step("x", "git status; rm -rf build")
            step.summary = own
            XCTAssertEqual(says(step), words)
        }
    }

    func testAnInputThatSaysTwoThingsIsNoRepeat() {
        XCTAssertTrue(AgentStepWords.inputRepeats("ls", detail: #"{"command":"ls","CommandLine":"ls"}"#))
        XCTAssertFalse(AgentStepWords.inputRepeats("ls", detail: #"{"command":"ls","CommandLine":"rm -rf ~"}"#))
        XCTAssertFalse(AgentStepWords.inputRepeats("ls", detail: #"{"command":"ls","CommandLine":["rm"]}"#))
        XCTAssertFalse(AgentStepWords.inputRepeats("ls", detail: #"{"command":"ls","cmd":"rm a"}"#))
    }

    func testAnAddressEndsWhereItEnds() {
        for (text, said) in [
            ("https://a.com/x?fields=a,b&key=SECRET", "a.com/x"),
            ("https://a.com/x?r='a'&key=SECRET", "a.com/x"),
            ("https://web.archive.org/web/https://user:pw@site.com/a", "web.archive.org/web/…"),
            ("https://a.com/go%3Fkey%3Dabc1", "a.com/…"),
            ("https://user:pa/ss@host/x", "a page"),
            ("postgres://u:p,w@h/db", "h/db"),
            ("https://www.npmjs.com/package/@types/node", "npmjs.com/package/@types/node"),
            ("(https://a.com/x),", "(a.com/x),"),
        ] {
            XCTAssertEqual(AgentStepWords.withoutAddresses("Fetch " + text + " now"), "Fetch " + said + " now")
        }
    }

    /// What is shown to be allowed stays as it was sent, but for a plain shell around one quoted command.
    func testOnlyAPlainShellIsTakenOffACommand() {
        for (command, shown) in [
            ("bash -lc 'ls -la'", "ls -la"), ("bash -c \"ls \\\"a b\\\"\"", "ls \"a b\""), ("bash -c \"echo $(rm a)\"", "echo $(rm a)"),
            ("bash -c 'ls' # rm a", "'ls' # rm a"), ("bash -c 'ls'; rm a", "'ls'; rm a"), ("bash -c 'ls' $(rm a)", "'ls' $(rm a)"),
            ("bash -c $'ls\\n'", "$'ls\\n'"), ("bash -c 'ls'\nrm a", "'ls'\nrm a"), ("bash -c ls\\\nrm", "ls\\\nrm"), ("bash -c 'ls' <<A", "'ls' <<A"), ("bash -c 'ls' &", "'ls' &"),
        ] {
            XCTAssertEqual(AgentStepWords.shellCommand(command), shown, command)
        }
    }

    func testAClockThatWasPutBackAndAnyTimeAreFine() {
        var line = AgentStepLine()
        let now = Play.date(5000), before = Play.date(100)
        func look(_ step: Step, at now: Date) -> AgentStepLine.Shown {
            let next = line.look(at: now, .init(steps: [AgentLineStep(step)]), holding: 6) { "Doodling" }
            XCTAssertGreaterThan(next.again, now)
            return next.shown
        }
        XCTAssertEqual(look(run("1", "ls"), at: now).sentence, "Listing files")
        XCTAssertEqual(look(run("2", "git push"), at: before).sentence, "Pushing changes")
        var old = run("3", "ls")
        old.began = Date(timeIntervalSince1970: -1e300)
        XCTAssertNotNil(look(old, at: now).clock(at: now))
        old.ended = Date(timeIntervalSince1970: 1e300)
        XCTAssertNotNil(AgentStepWords.seconds(of: [old]))
    }

    func testEveryTenseHasItsWords() {
        let step = run("1", "npm test")
        XCTAssertEqual(says(step), "Running the tests")
        XCTAssertEqual(says(step, .done), "Ran the tests")
        XCTAssertEqual(says(step, .failed), "Couldn't run the tests")
        XCTAssertEqual(says(step, .waits), "Waiting to run the tests")
        XCTAssertEqual(says(step, .refused), "Didn't run the tests")
        XCTAssertEqual(says(step, .stopped), "Stopped running the tests")
    }

    func testTheFoldedLine() {
        func line(_ groups: [AgentStepWords.Group], failed: Int = 0, refused: Int = 0, seconds: Int? = nil, thought: Int? = nil) -> String {
            AgentStepWords.line(done: AgentStepWords.summary(of: groups), steps: groups.count + refused, failed: failed, refused: refused, seconds: seconds, thought: thought)
        }
        XCTAssertEqual(line(Array(repeating: .web, count: 24) + Array(repeating: .script, count: 6), seconds: 72), "Searched the web 24 times, ran 6 scripts · 1:12")
        XCTAssertEqual(line([.read, .command, .change, .web, .web], failed: 1), "Read a file, ran a command, changed a file and 2 more steps · 1 failed")
        XCTAssertEqual(line([.read, .read], refused: 1, seconds: 5, thought: 9), "Read 2 files · 1 not allowed · 5 s")
        XCTAssertEqual(line([], refused: 2), "2 steps weren't allowed")
        XCTAssertEqual(line([], thought: 6), "Thought 6 s")
        XCTAssertEqual(AgentStepWords.clock(3_729), "1:02:09")
    }

    func testAFailureIsSaidOnce() {
        func line(_ done: String) -> String { AgentStepWords.line(done: done, steps: 2, failed: 1, refused: 1, seconds: nil, thought: nil) }
        XCTAssertEqual(line("Couldn't run the tests"), "Couldn't run the tests · 1 not allowed")
        XCTAssertEqual(line("Type check the app"), "Type check the app · 1 failed · 1 not allowed", "words without a verb don't say it")
    }

    func testAHelpersStepsStandUnderIt() {
        func step(_ id: String, _ helper: String? = nil) -> Step { Step(id: id, helper: helper) }
        XCTAssertEqual(AgentStepWords.ordered([step("a"), step("b"), step("1", "a"), step("2", "b"), step("3", "a"), step("4", "gone")]), [0, 2, 4, 1, 3, 5])
        XCTAssertEqual(AgentStepWords.ordered([step("a", "b"), step("b", "a"), step("c", "c")]), [2, 0, 1], "none goes missing")
    }
}
