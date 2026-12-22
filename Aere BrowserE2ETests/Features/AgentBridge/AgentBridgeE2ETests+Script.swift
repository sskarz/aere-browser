@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-17, lean agent tools PR 1) `aere script`: a JavaScript file run by the REAL helper whose `aere.*` calls go
/// over one connection into the caller's command-line session; only what it prints or returns comes back, fenced.
extension AgentBridgeE2ETests {
    func testCommandLineScript() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Aere Browser Dev (aere command line)", always: true, via: "cli")

        // Several steps in one script; the text in between stays in the script.
        let script = """
        aere.navigate(\(String(reflecting: fixtureURL("/bridge/page").absoluteString)));
        const clicked = await aere.click("b7");
        print("clicked:", clicked.split("\\n")[0]);
        const page = aere.read({mode: "interactive"});
        return page.includes("Bridge Page") ? "found the page" : "missing";
        """
        try script.write(to: tempHome.appendingPathComponent("steps.js"), atomically: true, encoding: .utf8)
        let ran = try await runCLI(["script", "steps.js"])
        XCTAssertEqual(ran.code, 0, ran.stderr)
        XCTAssertTrue(ran.stdout.hasPrefix("script output"), ran.stdout)
        XCTAssertTrue(ran.stdout.contains("<untrusted nonce=\""), ran.stdout)
        XCTAssertTrue(ran.stdout.contains("clicked: ok click b7"), ran.stdout)
        XCTAssertTrue(ran.stdout.contains("found the page"), ran.stdout)
        XCTAssertFalse(ran.stdout.contains(BridgeFakeDriver.injection), "the page text read stayed in the script")
        XCTAssertTrue(fake.completed.contains("click b7"), "\(fake.completed)")
        XCTAssertTrue(fake.completed.contains("read"), "\(fake.completed)")
        XCTAssertEqual(consent.shownCount, 0, "the key's Always covers the script")
        let sessionID = try XCTUnwrap(AgentBridgeCLI.shared.sessionIDs[cliClientID], "the key's command-line session")

        // The same session as `aere <command>`: the next plain command reuses it.
        let tabs = try await runCLI(["tabs"])
        XCTAssertEqual(tabs.code, 0, tabs.stderr)
        XCTAssertEqual(AgentBridgeCLI.shared.sessionIDs[cliClientID], sessionID)

        // A failed call throws an Error the script can catch (code and exit code), and the script goes on.
        fake.failNext["click"] = AgentError(code: .staleRef, message: "b7 is from an older page.", nextStep: "Read again.")
        let caught = try await runCLI(["script", "-e", #"try { aere.click("b7") } catch (e) { print("caught", e.code, e.exitCode) }"#])
        XCTAssertEqual(caught.code, 0, caught.stderr)
        XCTAssertTrue(caught.stdout.contains("caught staleRef 1"), caught.stdout)

        // Uncaught: what was printed still comes back, the failure (with the script's line) goes to stderr, exit 1.
        fake.failNext["click"] = AgentError(code: .staleRef, message: "b7 is from an older page.", nextStep: "Read again.")
        let uncaught = try await runCLI(["script", "-e", "print(\"before\");\naere.click(\"b7\");\nprint(\"after\")"])
        XCTAssertEqual(uncaught.code, 1)
        XCTAssertTrue(uncaught.stdout.contains("before"), uncaught.stdout)
        XCTAssertFalse(uncaught.stdout.contains("after"), uncaught.stdout)
        XCTAssertTrue(uncaught.stderr.hasPrefix("Script failed at line 2: staleRef: b7 is from an older page."), uncaught.stderr)

        // An error the script throws itself can carry page text: fenced on stderr too. With {json: true} a failed call
        // still has its code.
        let thrown = try await runCLI(["script", "-e", #"throw new Error("page said: " + aere.read())"#])
        XCTAssertEqual(thrown.code, 1)
        XCTAssertTrue(thrown.stderr.hasPrefix("Script failed at line 1:\n<untrusted nonce=\""), thrown.stderr)
        XCTAssertTrue(thrown.stderr.contains(BridgeFakeDriver.injection), thrown.stderr)
        fake.failNext["click"] = AgentError(code: .staleRef, message: "b7 is from an older page.", nextStep: "Read again.")
        let jsonError = try await runCLI(["script", "-e", #"try { aere.click("b7", {json: true}) } catch (e) { print(e.code, e.message) }"#])
        XCTAssertEqual(jsonError.code, 0, jsonError.stderr)
        XCTAssertTrue(jsonError.stdout.contains("staleRef staleRef: b7 is from an older page. Next: Read again."), jsonError.stdout)

        // A usage error in a call throws with exit code 64 and its first line only; nothing reaches the driver.
        let callsBefore = fake.calls.count
        let usage = try await runCLI(["script", "-e", "aere.click()"])
        XCTAssertEqual(usage.code, 64)
        XCTAssertEqual(usage.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "Script failed at line 1: click needs a ref.")
        XCTAssertEqual(fake.calls.count, callsBefore)

        // Syntax errors name the line; a script that loops is stopped by --timeout with what it printed.
        let syntax = try await runCLI(["script", "-e", "print(1);\nlet x = ;"])
        XCTAssertEqual(syntax.code, 1)
        XCTAssertTrue(syntax.stderr.hasPrefix("Script failed at line 2: SyntaxError"), syntax.stderr)
        let looping = try await runCLI(["script", "--timeout", "1", "-e", #"print("looping"); while (true) {}"#], timeout: 15)
        XCTAssertEqual(looping.code, 1)
        XCTAssertTrue(looping.stdout.contains("looping"), looping.stdout)
        XCTAssertTrue(looping.stderr.hasPrefix("Script stopped after 1 s"), looping.stderr)

        // --json parses; a screenshot is saved where the script says; stdin works.
        let json = try await runCLI(["script", "-"], stdin: #"return typeof aere.read({json: true})"#)
        XCTAssertEqual(json.code, 0, json.stderr)
        XCTAssertTrue(json.stdout.contains("\nobject\n"), json.stdout)
        let shot = try await runCLI(["script", "-e", #"return aere.screenshot({out: "s.png"})"#])
        XCTAssertEqual(shot.code, 0, shot.stderr)
        XCTAssertTrue(shot.stdout.contains("Saved the screenshot to s.png."), shot.stdout)
        XCTAssertEqual(try Data(contentsOf: tempHome.appendingPathComponent("s.png")), fake.png)

        // Usage errors of the script itself exit 64 before anything runs.
        let empty = try await runCLI(["script"])
        XCTAssertEqual(empty.code, 64)
        XCTAssertTrue(empty.stderr.contains("aere script"), empty.stderr)

        // A script that never calls Aere needs no Aere.
        let offline = try await runCLI(["script", "-e", "return 1 + 1"],
                                       env: environment(socket: tempHome.appendingPathComponent("none.sock").path,
                                                        ["AERE_HELPER_NO_LAUNCH": "1"]))
        XCTAssertEqual(offline.code, 0, offline.stderr)
        XCTAssertTrue(offline.stdout.contains("\n2\n"), offline.stdout)
        let unreachable = try await runCLI(["script", "-e", "aere.tabs()"],
                                           env: environment(socket: tempHome.appendingPathComponent("none.sock").path,
                                                            ["AERE_HELPER_NO_LAUNCH": "1"]))
        XCTAssertEqual(unreachable.code, 3)
    }

    /// Without a Connect key the script is asked about once (not per call), and its session ends with it.
    func testCommandLineScriptWithoutKeyAsksOnce() async throws {
        try await startAgents()
        let helper = try launchHelper(["script", "-e", #"aere.tabs(); aere.tabs(); return "done twice""#], env: environmentWithoutKey())
        helper.closeInput()
        let card = try await waitForConsentCard()
        XCTAssertFalse(card.isVerified)
        try await pressConsent("aere.agentConsent.once")
        let code = await waitForExit(helper, timeout: 30)
        XCTAssertEqual(code, 0, helper.stderrText)
        XCTAssertTrue(helper.stdoutText.contains("done twice"), helper.stdoutText)
        XCTAssertEqual(consent.shownCount, 1, "one card for the whole script")
        let closed = await waitUntil(timeout: 5) { self.openSessionIDs.isEmpty }
        XCTAssertTrue(closed, "the script's own session ended with it")
        XCTAssertTrue(AgentBridgeCLI.shared.sessionIDs.keys.allSatisfy { !$0.hasPrefix("cli-script:") })

        // Deny: the first call throws notAllowed and the script exits 2.
        let denied = try launchHelper(["script", "-e", "aere.tabs()"], env: environmentWithoutKey())
        denied.closeInput()
        _ = try await waitForConsentCard()
        try await pressConsent("aere.agentConsent.deny")
        let deniedCode = await waitForExit(denied, timeout: 30)
        XCTAssertEqual(deniedCode, 2)
        XCTAssertTrue(denied.stderrText.contains("notAllowed"), denied.stderrText)
    }

    /// (2026-12-22) The ways agents write a script that used to fail: options as on the command line, browser_act's shape,
    /// a wait, `.catch` on an answer; `fetch` says what to use instead.
    func testScriptsTakeTheShapesAgentsWrite() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Aere Browser Dev (aere command line)", always: true, via: "cli")
        let script = """
        aere.navigate(\(String(reflecting: fixtureURL("/bridge/page").absoluteString)));
        print("mode", aere.read("--mode", "interactive").includes("Bridge Page"));
        aere.act("click", ["b7"]);
        aere.act("type", ["t2", "hello", "--submit"]);
        await new Promise((done) => setTimeout(done, 20));
        sleep(10);
        const page = await aere.read().catch(() => "none");
        print("caught", page.includes("Bridge Page"));
        try { fetch("https://example.com") } catch (e) { print(e.message) }
        """
        let ran = try await runCLI(["script", "-e", script])
        XCTAssertEqual(ran.code, 0, ran.stderr)
        XCTAssertTrue(ran.stdout.contains("mode true") && ran.stdout.contains("caught true"), ran.stdout)
        XCTAssertTrue(ran.stdout.contains("only through aere.* calls"), ran.stdout)
        XCTAssertTrue(fake.completed.contains("click b7") && fake.completed.contains("type t2"), "\(fake.completed)")
    }
}
