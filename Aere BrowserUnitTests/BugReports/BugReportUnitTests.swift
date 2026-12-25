@testable import Aere_Browser
import Foundation
import XCTest

/// Report Bug: what leaves the Mac. Bug class: a report that carries personal data (an address, a name, a token, a path),
/// one that loses where Aere failed, one crash offered as several issues, or a report the relay refuses.
final class BugReportUnitTests: AereUnitTestCase {
    private typealias F = BugReportFixtures
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("bug-reports-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    // MARK: Cleaning

    /// The same cases as the relay's own test (tools/bug-relay/test/report.test.mjs): the two must agree.
    func testScrubberTakesOutPersonalData() {
        let cases = [
            ("mail me at jane.doe@example.com", "mail me at <email>"),
            ("opened https://bank.example/account?id=42 then", "opened <link> then"),
            ("at /Users/jane/Library/Caches/x", "at <path>"),
            ("/Volumes/Jane Disk/Tax Return 2026.pdf", "<path>"),
            ("file /Users/jane/Desktop/notes.txt, then it closed", "file <path>, then it closed"),
            ("see /Users/jane/a b.txt, then more", "see <path>, then more"),
            ("open '/var/folders/ab/cd/T/x.txt' failed", "open '<path>' failed"),
            ("loading www.mybank.com failed", "loading <host> failed"),
            ("mail.my-clinic.org.uk was slow", "<host> was slow"),
            ("key sk-ant-api03-abcdefghijklmnop", "key <secret>"),
            ("token ghp_abcdefghijklmnopqrstuvwxyz0123", "token <secret>"),
            ("id 6F9619FF-8B86-D011-B42D-00CF4FC964FF here", "id <id> here"),
            ("server 192.168.1.20 down", "server <ip> down"),
            ("on Janes-MacBook-Pro.local now", "on <host> now"),
            ("call +1 415 555 0100 now", "call <phone> now"),
            ("hash 0123456789abcdef0123456789abcdef01", "hash <secret>"),
        ]
        let plain = BugReportScrubber(ownNames: [])
        for (input, expected) in cases { XCTAssertEqual(plain.scrub(input), expected, input) }
    }

    /// File names in quotes, paths with apostrophes, brackets and spaces, other path shapes, more secret shapes and odd
    /// addresses. The same table as the relay's (report.test.mjs, "scrub takes out file names…"): keep the two in step.
    func testScrubberTakesOutHarderPersonalData() {
        let cases = [
            ("Error Domain=NSCocoaErrorDomain Code=260 \"The file “Jane Doe Tax 2025.pdf” couldn’t be opened.\" UserInfo={NSFilePath=/Users/jdoe/Documents/Jane's Taxes/2025.pdf, NSUnderlyingError=0x600}",
             "Error Domain=NSCocoaErrorDomain Code=260 \"The file “<file>” couldn’t be opened.\" UserInfo={NSFilePath=<path>, NSUnderlyingError=0x600}"),
            ("The folder “Jane Stuff” is gone",
             "The folder “<file>” is gone"),
            ("saved “Acme Plan.key” here",
             "saved “<file>” here"),
            ("copy /Users/jdoe/Clients (Acme Corp)/contract.pdf failed",
             "copy <path>"),
            ("at /Users/jdoe/Desktop/Report. Final.pdf now",
             "at <path>"),
            ("open /Users/jdoe/Jane's Taxes/x.pdf",
             "open <path>"),
            ("typed /users/jdoe/notes.txt",
             "typed <path>"),
            ("in ~/Documents/Jane Taxes/x.pdf",
             "in <path>"),
            ("disk /Volumes/Jane Backup/x.dmg",
             "disk <path>"),
            ("tmp /private/tmp/jdoe-x/y",
             "tmp <path>"),
            ("tmp /private/var/db/jdoe/y",
             "tmp <path>"),
            ("load file:%2FUsers%2Fjdoe%2FDocuments%2Fx.pdf failed",
             "load file:<path> failed"),
            ("(see /Users/jdoe/x.txt) then",
             "(see <path>) then"),
            ("end /Users/jdoe/x.txt.",
             "end <path>."),
            ("Authorization: Bearer abcdef0123456789xyz",
             "Authorization: <secret>"),
            ("stripe sk_live_abcdefghijklmnop1234",
             "stripe <secret>"),
            ("stripe sk_test_abcdefghijklmnop1234",
             "stripe <secret>"),
            ("google AIzaSyA1234567890abcdefghijklmnopqrstuv",
             "google <secret>"),
            ("gitlab glpat-abcdefghij0123456789",
             "gitlab <secret>"),
            ("npm npm_abcdefghijklmnopqrstuvwxyz0123456789",
             "npm <secret>"),
            ("github gho_abcdefghijklmnopqrstuvwxyz0123",
             "github <secret>"),
            ("github github_pat_11ABCDEFG0123456789_abcdefghij",
             "github <secret>"),
            ("slack xoxb-1234-5678-abcdefgh and xoxp-1234-5678-abcdefgh",
             "slack <secret> and <secret>"),
            ("q password=hunter2&x=1 token=abc123 secret=zzz",
             "q password=<secret>&x=1 token=<secret> secret=<secret>"),
            ("contact mailto:jdoe@x",
             "contact <email>"),
            ("jdoe＠example.com wrote",
             "<email> wrote"),
            ("jürgen@beispiel.at",
             "<email>"),
            ("from jürgen@<host> today",
             "from <email> today"),
            ("mail first_last@example.com now",
             "mail <email> now"),
            ("NSLocalizedDescriptionKey=Something stays",
             "NSLocalizedDescriptionKey=Something stays"),
        ]
        let plain = BugReportScrubber(ownNames: [])
        for (input, expected) in cases { XCTAssertEqual(plain.scrub(input), expected, input) }
    }

    /// Hostile text can't make cleaning slow: it is cut to the field's size first, and no rule backtracks for long.
    func testScrubberStaysQuickOnHostileText() {
        let plain = BugReportScrubber(ownNames: [])
        for unit in ["a-", "a.", "a@", "A1a-", "/Users/", "“a", ", /", "a'", "%2FUsers%2F"] {
            let text = String(repeating: unit, count: 62 * 1024 / unit.count)
            let start = Date()
            let cleaned = plain.scrub(text, limit: BugReport.mostDescription)
            XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, unit)
            XCTAssertLessThanOrEqual(cleaned.count, BugReport.mostDescription + 1, unit)
            XCTAssertTrue(cleaned.hasSuffix("…"), "The cut is marked: \(unit)")
        }
    }

    func testScrubberTakesOutThisMacsNamesAsWholeWords() {
        XCTAssertEqual(F.scrubber.scrub("Jane Appleseed's tabs, jane said"), "<name>'s tabs, <name> said")
        XCTAssertEqual(F.scrubber.scrub("janet and janeway stay"), "janet and janeway stay")
        XCTAssertEqual(F.scrubber.scrub("/Users/jane/Desktop/Jane Appleseed CV.pdf"), "<path>")
        XCTAssertEqual(F.scrubber.scrub("on Jane Appleseed's MacBook Pro"), "on <name>'s MacBook Pro")
        XCTAssertEqual(BugReportScrubber(ownNames: ["al", " "]).ownNames, [], "Too short a name would eat words")
    }

    func testScrubberKeepsWhatAStackNeeds() {
        let frames = [
            "0  Aere Browser  BrowserWindowController.performSwitch(to:) + 120",
            "1  libswiftCore.dylib  _assertionFailure(_:_:file:line:flags:) + 172",
            "2  Aere Browser  $s12Aere_Browser24BrowserWindowControllerC13performSwitch2toy10Foundation4UUIDV_tF + 88",
            "3  AppKit  -[NSApplication run] + 480",
            "4  libc++  std::__1::basic_string<char>::append(char const*) + 12",
            "5  Aere Browser  +0x1a2b3c",
            "6  WebCore  __ZN7WebCore12ChromeClient23runJavaScriptAlertEPNS_10FrameERKN3WTF6StringE + 40",
            "7  Foundation  thread com.apple.main-thread on NSRunLoop.run",
            "0x0000000104a8c120",
        ]
        let plain = BugReportScrubber(ownNames: [])
        for frame in frames { XCTAssertEqual(plain.scrub(frame), frame) }
        XCTAssertEqual(F.scrubber.scrub(String(repeating: "word ", count: 100), limit: 20).count, 21)
        // A long link that goes brings no half address into the report.
        let link = "https://example.com/" + String(repeating: "a", count: 1000) + " "
        let cut = F.scrubber.scrub(link + String(repeating: "w ", count: 113) + "jane.doe@gmail.com" + String(repeating: " x", count: 300), limit: 1000)
        XCTAssertFalse(cut.contains("jane"), String(cut.suffix(40)))
    }

    // MARK: Crash reports

    func testReadsASwiftCrashAndLeavesTheRestOnTheMac() throws {
        let file = folder.appendingPathComponent("Aere Browser-2026-12-18-104108.ips")
        let crash = try XCTUnwrap(CrashReportReader.parse(F.ips(), file: file, bundleID: F.bundleID))
        XCTAssertEqual(crash.exceptionType, "EXC_BREAKPOINT")
        XCTAssertEqual(crash.signal, "SIGTRAP")
        XCTAssertEqual(crash.thread, "main")
        XCTAssertEqual(crash.appBuild, "991")
        XCTAssertEqual(crash.incident, "8F1C2A3B-0000-4000-8000-00000000AAAA")
        XCTAssertEqual(crash.frames, [
            "0  libswiftCore.dylib  _assertionFailure(_:_:file:line:flags:) + 172",
            "1  Aere Browser  BrowserWindowController.performSwitch(to:) + 120",
            "2  Aere Browser  BrowserWindowController.switchToSpace(_:animated:) + 88",
            "3  AppKit  -[NSApplication run] + 480",
        ])
        XCTAssertEqual(crash.ownFrames.count, 2)
        XCTAssertTrue(crash.messages.contains { $0.contains("Fatal error: Unexpectedly found nil") })

        let report = BugReportBuilder.crash(crash, app: F.app, system: F.system, state: F.state, scrubber: F.scrubber)
        XCTAssertEqual(report.kind, .crash)
        XCTAssertEqual(report.summary, "EXC_BREAKPOINT in BrowserWindowController.performSwitch(to:)")
        XCTAssertEqual(report.app.build, "991", "The build that crashed, not the one running now")
        let json = String(decoding: try report.encodedForSending(scrubber: F.scrubber), as: UTF8.self)
        for secret in ["jane", "C0FFEE00", "11111111-2222", "4242", "5b1e3d0c", "Users", "x\":[", "crashReporterKey", "8F1C2A3B"] {
            XCTAssertFalse(json.contains(secret), "\(secret) stays on the Mac: \(json)")
        }
    }

    func testReadsAnUncaughtExceptionFromAStrippedBuildAndCleansItsReason() throws {
        let crash = try XCTUnwrap(CrashReportReader.parse(F.ips(body: F.exceptionCrashBody), file: folder, bundleID: F.bundleID))
        XCTAssertEqual(crash.exceptionType, "EXC_CRASH")
        XCTAssertEqual(crash.exceptionFrames, ["0  CoreFoundation  __exceptionPreprocess + 176", "1  Aere Browser  +0x1a2b3c",
                                               "2  Aere Browser  +0x1a2ebc"])
        XCTAssertEqual(crash.ownFrames, ["1  Aere Browser  +0x1a2b3c", "2  Aere Browser  +0x1a2ebc"], "Where it was thrown wins")
        let report = BugReportBuilder.crash(crash, app: F.app, system: F.system, state: F.state, scrubber: F.scrubber)
        XCTAssertTrue(report.summary.hasPrefix("EXC_CRASH: *** Terminating app due to uncaught exception 'NSRangeException'"), report.summary)
        let reason = try XCTUnwrap(report.problem?.messages.first)
        XCTAssertTrue(reason.contains("<email> at <link>"), reason)
        XCTAssertFalse(reason.contains("bank.example"))
    }

    func testOnlyCrashesOfThisAppAreRead() {
        XCTAssertNil(CrashReportReader.parse(F.ips(header: F.header(bugType: "288")), file: folder, bundleID: F.bundleID), "A hang")
        XCTAssertNil(CrashReportReader.parse(F.ips(header: F.header(bundleID: "com.other.app")), file: folder, bundleID: F.bundleID))
        XCTAssertNil(CrashReportReader.parse(Data("not json\n{".utf8), file: folder, bundleID: F.bundleID))
        XCTAssertNil(CrashReportReader.parse(Data(), file: folder, bundleID: F.bundleID))
    }

    func testADebugBuildsDylibCountsAsAeresOwnCode() {
        XCTAssertTrue(CrashReportReader.isOwn("3  Aere Browser Dev.debug.dylib  Foo.bar() + 12", processName: "Aere Browser Dev"))
        XCTAssertTrue(CrashReportReader.isOwn("3  Aere Browser  Foo.bar() + 12", processName: "Aere Browser"))
        XCTAssertFalse(CrashReportReader.isOwn("3  AppKit  -[NSApplication run] + 12", processName: "Aere Browser"))
    }

    func testNewestCrashIsTheLatestOfThisProcessSinceTheSessionStarted() throws {
        let now = Date()
        func write(_ name: String, incident: String, age: TimeInterval, appName: String = "Aere Browser") throws {
            let url = folder.appendingPathComponent(name)
            try F.ips(header: F.header(name: appName, incident: incident)).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try write("Aere Browser-old.ips", incident: "old", age: 3600)
        try write("Aere Browser-new.ips", incident: "new", age: 10)
        try write("Aere Browser-newer.ips", incident: "newer", age: 5)
        try write("Aere Browser Dev-x.ips", incident: "dev", age: 1, appName: "Aere Browser Dev")
        try Data("junk".utf8).write(to: folder.appendingPathComponent("Aere Browser-junk.ips"))
        try F.ips().write(to: folder.appendingPathComponent("Aere Browser-x.crash"))
        let found = CrashReportReader.newestCrash(in: folder, processName: "Aere Browser", bundleID: F.bundleID, since: now.addingTimeInterval(-60))
        XCTAssertEqual(found?.incident, "newer")
        XCTAssertNil(CrashReportReader.newestCrash(in: folder, processName: "Aere Browser", bundleID: F.bundleID, since: now.addingTimeInterval(60)))
        XCTAssertNil(CrashReportReader.newestCrash(in: folder.appendingPathComponent("none"), processName: "Aere Browser",
                                                   bundleID: F.bundleID, since: .distantPast))
    }

    // MARK: Reports

    func testTheSameFailureHasTheSameFingerprintAndAnotherPlaceAnother() {
        let a = BugReportBuilder.fingerprint(type: "EXC_BAD_ACCESS", frames: ["1  Aere Browser  Foo.bar() + 12", "2  Aere Browser  Foo.baz() + 4"])
        let b = BugReportBuilder.fingerprint(type: "EXC_BAD_ACCESS", frames: ["4  Aere Browser  Foo.bar() + 99", "5  Aere Browser  Foo.baz() + 8"])
        let c = BugReportBuilder.fingerprint(type: "EXC_BAD_ACCESS", frames: ["1  Aere Browser  Foo.qux() + 12", "2  Aere Browser  Foo.baz() + 4"])
        let d = BugReportBuilder.fingerprint(type: "EXC_BREAKPOINT", frames: ["1  Aere Browser  Foo.bar() + 12", "2  Aere Browser  Foo.baz() + 4"])
        XCTAssertEqual(a, b, "Indexes and offsets inside a symbol don't count")
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a, d)
        XCTAssertNotNil(a.range(of: "^[0-9a-f]{16}$", options: .regularExpression))
    }

    func testCallStackSymbolLinesReadLikeCrashFrames() {
        XCTAssertEqual(BugReportBuilder.normalizedSymbolLine("3   Aere Browser                      0x0000000104a8c120 $s12Aere_Browser3FooC3baryyF + 120"),
                       "3  Aere Browser  $s12Aere_Browser3FooC3baryyF + 120")
        XCTAssertEqual(BugReportBuilder.normalizedSymbolLine("4   Aere Browser                      0x0000000104a8c120 Aere Browser + 1234"),
                       "4  Aere Browser  +0x4d2")
        XCTAssertEqual(BugReportBuilder.normalizedSymbolLine("0   CoreFoundation                      0x000000018f2b8a40 __exceptionPreprocess + 176"),
                       "0  CoreFoundation  __exceptionPreprocess + 176")
        XCTAssertEqual(BugReportBuilder.normalizedSymbolLine("odd"), "odd")
    }

    func testAnExceptionReportNamesWhereItFailed() {
        let stack = ["0   CoreFoundation                      0x000000018f2b8a40 __exceptionPreprocess + 176",
                     "1   Aere Browser                        0x0000000104a8c120 $s12Aere_Browser3FooC3baryyF + 120",
                     "2   AppKit                              0x0000000190000000 -[NSApplication sendEvent:] + 40"]
        let report = BugReportBuilder.exception(name: "NSRangeException", reason: "index 5 for /Users/jane/x", stack: stack,
                                                processName: "Aere Browser", app: F.app, system: F.system, state: F.state, scrubber: F.scrubber)
        XCTAssertEqual(report.kind, .problem)
        XCTAssertEqual(report.summary, "NSRangeException in $s12Aere_Browser3FooC3baryyF")
        XCTAssertEqual(report.problem?.reason, "index 5 for <path>")
        XCTAssertEqual(report.problem?.frames.count, 3)
    }

    /// The card's "What's sent" shows every line that goes, and the JSON has exactly the relay's keys.
    func testWhatIsShownIsWhatIsSent() throws {
        let crash = try XCTUnwrap(CrashReportReader.parse(F.ips(), file: folder, bundleID: F.bundleID))
        var report = BugReportBuilder.crash(crash, app: F.app, system: F.system, state: F.state, scrubber: F.scrubber)
        report.description = "  I was switching Spaces, mail jane@example.com  "
        let shown = report.shownLines.joined(separator: "\n")
        for frame in report.problem?.frames ?? [] { XCTAssertTrue(shown.contains(frame), frame) }
        for message in report.problem?.messages ?? [] { XCTAssertTrue(shown.contains(message), message) }
        for (key, value) in report.state { XCTAssertTrue(shown.contains("\(key) \(value.shown)"), key) }
        XCTAssertTrue(shown.contains("Mac14,3") && shown.contains("27.2 (27C55)") && shown.contains("1.0.0 (991)"))

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: report.encodedForSending(scrubber: F.scrubber)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["schema", "kind", "fingerprint", "summary", "description", "app", "system", "state", "problem"])
        XCTAssertEqual(object["schema"] as? Int, 1)
        XCTAssertEqual(object["kind"] as? String, "crash")
        XCTAssertEqual(object["description"] as? String, "  I was switching Spaces, mail <email>  ")
        let state = try XCTUnwrap(object["state"] as? [String: Any])
        XCTAssertEqual(state["tabs"] as? Int, 12)
        XCTAssertEqual(state["reduceMotion"] as? Bool, false)
        XCTAssertEqual(state["tabSleep"] as? String, "normally")

        report.description = "   "
        let blank = try XCTUnwrap(JSONSerialization.jsonObject(with: report.encodedForSending(scrubber: F.scrubber)) as? [String: Any])
        XCTAssertNil(blank["description"], "Nothing written: no description")
        XCTAssertEqual(try JSONDecoder().decode(BugReport.self, from: report.encodedForSending(scrubber: F.scrubber)).state, report.state)
    }

    func testOpenOnGitHubFillsInTheNewIssuePage() throws {
        var report = BugReportBuilder.manual(app: F.app, system: F.system, state: F.state)
        report.setDescription("Tabs vanish + come back\nwhen I switch Spaces", scrubber: F.scrubber)
        let url = try XCTUnwrap(BugReportSender.newIssueURL(title: report.issueTitle, body: report.issueMarkdown(scrubber: F.scrubber)))
        XCTAssertEqual(url.host(), "github.com")
        XCTAssertEqual(url.path(), "/sskarz/aere-browser/issues/new")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "[Report] Tabs vanish + come back")
        XCTAssertTrue(items.first { $0.name == "body" }?.value?.contains("Tabs vanish + come back") == true)
        XCTAssertFalse(url.absoluteString.contains("+come"), "A + stays a plus, not a space")
        let blank = BugReportBuilder.manual(app: F.app, system: F.system, state: F.state).issueMarkdown(scrubber: F.scrubber)
        XCTAssertFalse(blank.contains("Title:") || blank.contains("first line of what you write"), "The card's title line stays on the card")
        let long = BugReportSender.newIssueURL(title: "t", body: String(repeating: "x", count: 50_000))
        XCTAssertLessThan(long?.absoluteString.count ?? .max, 8_000, "Under GitHub's address limit")
        let encoded = BugReportSender.newIssueURL(title: "t", body: String(repeating: "<é> ", count: 5_000))
        XCTAssertLessThan(encoded?.absoluteString.count ?? .max, 8_000, "Still under it when every character is percent-encoded")
    }

    /// The relay's answer: a new issue, a repeat added to an open one, or a repeat only counted because that issue had
    /// many reports today, and the card says which, honestly. An older relay that doesn't say "added" counts as added.
    func testTheRelaysAnswerSaysWhetherTheReportWasAdded() throws {
        func filed(_ json: String, status: Int = 200) throws -> BugReportSender.Filed {
            try XCTUnwrap(try? BugReportSender.result(of: Data(json.utf8), status: status).get(), json)
        }
        let issue = "https://github.com/sskarz/aere-browser/issues"
        let new = try filed(#"{"ok":true,"number":300,"url":"\#(issue)/300","repeat":false,"added":true}"#, status: 201)
        XCTAssertEqual(BugReportCard.sentMessage(new, kind: .crash), "Thanks! Your report is issue #300 on GitHub.")

        let added = try filed(#"{"ok":true,"number":12,"url":"\#(issue)/12","repeat":true,"added":true}"#)
        XCTAssertTrue(added.repeat && added.added)
        XCTAssertEqual(BugReportCard.sentMessage(added, kind: .crash),
                       "Thanks! Someone already reported this, so your report was added to issue #12.")

        let counted = try filed(#"{"ok":true,"number":12,"url":"\#(issue)/12","repeat":true,"added":false}"#)
        XCTAssertTrue(counted.repeat)
        XCTAssertFalse(counted.added)
        XCTAssertEqual(BugReportCard.sentMessage(counted, kind: .crash),
                       "This crash was already reported as issue #12. Your note wasn't added because that issue got many reports today.")
        XCTAssertEqual(BugReportCard.sentMessage(counted, kind: .problem),
                       "This problem was already reported as issue #12. Your note wasn't added because that issue got many reports today.")

        let older = try filed(#"{"ok":true,"number":12,"url":"\#(issue)/12","repeat":true}"#)
        XCTAssertTrue(older.added, "A relay that doesn't say counts as added")

        XCTAssertEqual(BugReportSender.result(of: Data(#"{"ok":false,"error":"busy"}"#.utf8), status: 429), .failure(.busy))
        XCTAssertEqual(BugReportSender.result(of: Data(#"{"ok":false,"error":"busy"}"#.utf8), status: 429, retryAfter: 60),
                       .failure(.busy))
        // A cap that lasts past the minute (the relay's hour or day cap) says "later", not "in a minute".
        let later = BugReportSender.result(of: Data(#"{"ok":false,"error":"later"}"#.utf8), status: 429, retryAfter: 3600)
        XCTAssertEqual(later, .failure(.busyForLonger))
        XCTAssertEqual(BugReportSender.Failure.busyForLonger.message, "Too many reports were sent today. Please try again later.")
        XCTAssertEqual(BugReportSender.Failure.busy.message, "The bug reporter is busy. Try again in a minute.")
        XCTAssertEqual(BugReportSender.result(of: Data(#"{"ok":true,"number":1,"url":"http://x.example/1"}"#.utf8), status: 201),
                       .failure(.refused("status 201")), "Only an https issue address is opened")
    }

    /// Bug class: "What's sent" kept saying "the first line of what you write" and never showed the words themselves.
    func testWhatIsSentFollowsWhatIsTyped() {
        let report = BugReportBuilder.manual(app: F.app, system: F.system, state: F.state)
        XCTAssertEqual(report.shownLines(writing: " \n", scrubber: F.scrubber), report.shownLines)
        let lines = report.shownLines(writing: "Jane Appleseed's tabs vanish\nWrite to jane@example.com", scrubber: F.scrubber)
        XCTAssertEqual(Array(lines.prefix(4)), ["Title: [Report] <name>'s tabs vanish", "What you wrote:", "  <name>'s tabs vanish", "  Write to <email>"])
        XCTAssertEqual(Array(lines.dropFirst(4)), Array(report.shownLines.dropFirst()))
    }

    func testAReportOfTheirOwnIsTitledByWhatTheyWrite() throws {
        var report = BugReportBuilder.manual(app: F.app, system: F.system, state: F.state)
        XCTAssertEqual(report.shownLines.first, "Title: [Report] the first line of what you write")
        report.setDescription("  Jane Appleseed's tabs vanish at jane@example.com\nmore  ", scrubber: F.scrubber)
        XCTAssertEqual(report.summary, "<name>'s tabs vanish at <email>")
        XCTAssertEqual(report.shownLines.first, "Title: [Report] <name>'s tabs vanish at <email>")
        report.setDescription("   ", scrubber: F.scrubber)
        XCTAssertEqual(report.summary, BugReport.manualSummary)
        XCTAssertNil(report.description)

        // A crash keeps its own title; what is written is cut to the relay's length.
        let crash = try XCTUnwrap(CrashReportReader.parse(F.ips(), file: folder, bundleID: F.bundleID))
        var crashReport = BugReportBuilder.crash(crash, app: F.app, system: F.system, state: F.state, scrubber: F.scrubber)
        let summary = crashReport.summary
        crashReport.setDescription(String(repeating: "word ", count: 2_000), scrubber: F.scrubber)
        XCTAssertEqual(crashReport.summary, summary)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: crashReport.encodedForSending(scrubber: F.scrubber)) as? [String: Any])
        XCTAssertEqual((object["description"] as? String)?.count, BugReport.mostDescription + 1)
    }

    // MARK: The running note

    func testTheRunningNoteTellsTheNextLaunchThatAereDidNotQuitCleanly() throws {
        let note = folder.appendingPathComponent("Bug Reports/running.json")
        let first = BugReportCenter()
        first.sessionDidOpen(storageRoot: folder, lookForCrash: false)
        XCTAssertNil(first.uncleanSessionStart, "A first launch")
        let started = try XCTUnwrap(BugReportCenter.readNote(note))
        XCTAssertLessThan(abs(started.timeIntervalSinceNow), 5)

        // The app "crashed": the note stayed.
        let second = BugReportCenter()
        second.sessionDidOpen(storageRoot: folder, lookForCrash: false)
        XCTAssertEqual(second.uncleanSessionStart.map { Int($0.timeIntervalSince1970) }, Int(started.timeIntervalSince1970))
        second.sessionWillClose()
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))

        let third = BugReportCenter()
        third.sessionDidOpen(storageRoot: folder, lookForCrash: false)
        XCTAssertNil(third.uncleanSessionStart, "The last one quit cleanly")
        third.sessionWillClose()
        XCTAssertTrue(ExceptionReporting.isInstalled)
    }
}
