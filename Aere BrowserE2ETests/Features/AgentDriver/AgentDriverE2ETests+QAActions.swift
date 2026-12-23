@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 1, QA) Adversarial action tests: odd elements and values, malformed keys, scroll / wait / batch limits,
/// races, frames and shadow roots, uploads, dialogs, screenshots, and keys that must never reach Aere's shortcuts.
extension AgentDriverE2ETests {
    func expectPage(_ js: String, _ expected: String, in tab: WebKitTab, note: String = "", file: StaticString = #filePath, line: UInt = #line) async throws {
        let value = try await pageString(js, in: tab)
        XCTAssertEqual(value, expected, note, file: file, line: line)
    }

    func expectPageContains(_ js: String, _ needle: String, in tab: WebKitTab, note: String = "", file: StaticString = #filePath, line: UInt = #line) async throws {
        let value = try await pageString(js, in: tab)
        XCTAssertTrue(value.contains(needle), "\(note) [\(value)]", file: file, line: line)
    }

    private func actionsPage() -> String {
        page("QA Actions", """
            <div id="hdr" style="position:fixed;top:0;left:0;right:0;height:60px;background:#ddd;z-index:10">Fixed header <button>Header close</button></div>
            <button style="position:absolute;top:8px;left:420px;z-index:1" onclick="window.__uh=1">Under header</button>
            <div style="height:90px"></div>
            <div id="host"></div>
            <button onclick="window.__ov=1">Under overlay</button>
            <div style="position:fixed;inset:0;pointer-events:none;background:transparent;z-index:5"></div>
            <fieldset disabled><button onclick="window.__fs=1">FS disabled</button></fieldset>
            <button style="width:0;height:0;padding:0;border:0;overflow:hidden" onclick="window.__zero=1">Zero size</button>
            <button id="late" onclick="window.__late=1">Late hide</button>
            <div id="inertbox"><button onclick="window.__inert=1">Inert btn</button></div>
            <div contenteditable="true" aria-label="Ed" id="ed"></div>
            <textarea aria-label="Area"></textarea>
            <input aria-label="Short" maxlength="5">
            <input aria-label="Num" type="number">
            <input aria-label="Plain">
            <select aria-label="Dis"><option>A</option><option disabled>B dis</option></select>
            <select multiple aria-label="Multi"><option>Red</option><option>Green</option><option>Blue</option></select>
            <input type="date" aria-label="Dated" min="2026-01-01" max="2026-12-31">
            <input type="checkbox" aria-label="Opt in"> <input type="checkbox" aria-label="Hidden check" style="opacity:0;position:absolute">
            <div style="height:3000px"></div>
            <script>
            const r = document.getElementById('host').attachShadow({ mode: 'open' });
            r.innerHTML = '<button id="sb">Shadow btn</button>';
            r.getElementById('sb').onclick = () => { window.__sh = 1; };
            </script>
            """)
    }

    private func openActions() async throws -> (WebKitTab, String) {
        serve("/qa/actions", actionsPage())
        let tab = try await openQA("/qa/actions", "QA Actions")
        return (tab, try await overview(tab))
    }

    // MARK: Odd elements

    func testQAOddElementsAreRefusedOrWorkWithNamedReasons() async throws {
        let (tab, text) = try await openActions()
        let webView = try XCTUnwrap(tab.webView)

        // Shadow DOM: a real click lands inside the open shadow root.
        let shadow = try actRef("Shadow btn", in: text)
        _ = try await agentDriver.click(id(tab), ref: shadow)
        let sh = try await pageString("String(window.__sh)", in: tab)
        XCTAssertEqual(sh, "1")

        // A transparent pointer-events:none overlay does NOT count as covering.
        let under = try actRef("button \"Under overlay\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: under)
        let ov = try await pageString("String(window.__ov)", in: tab)
        XCTAssertEqual(ov, "1", "a pointer-events:none overlay doesn't cover")

        // A fixed header covers a button that can't be scrolled out from under it.
        let underHeader = try actRef("Under header", in: text)
        let covered = await agentErrorOf("under header") { try await self.agentDriver.click(self.id(tab), ref: underHeader) }
        XCTAssertEqual(covered?.code, .covered, "\(String(describing: covered))")
        XCTAssertTrue(covered?.message.contains("Fixed header") == true || covered?.message.contains("Header") == true, "\(String(describing: covered))")
        let uh = try await pageString("String(window.__uh)", in: tab)
        XCTAssertEqual(uh, "undefined", "nothing was clicked")

        // fieldset disabled
        let fs = try actRef("FS disabled", in: text)
        let disabled = await agentErrorOf("disabled fieldset") { try await self.agentDriver.click(self.id(tab), ref: fs) }
        XCTAssertEqual(disabled?.code, .notInteractable)

        // zero-size
        if let zero = ref(of: "Zero size", in: text) {
            let hidden = await agentErrorOf("zero size") { try await self.agentDriver.click(self.id(tab), ref: zero) }
            XCTAssertEqual(hidden?.code, .notInteractable, "\(String(describing: hidden))")
        }

        // visibility:hidden after the read
        let late = try actRef("Late hide", in: text)
        _ = try await evaluateJavaScript("document.getElementById('late').style.visibility = 'hidden'; 0", in: webView)
        let invisible = await agentErrorOf("visibility hidden") { try await self.agentDriver.click(self.id(tab), ref: late) }
        XCTAssertEqual(invisible?.code, .notInteractable)

        // inert ancestor after the read
        let inertRef = try actRef("Inert btn", in: text)
        _ = try await evaluateJavaScript("document.getElementById('inertbox').setAttribute('inert', ''); 0", in: webView)
        let inert = await agentErrorOf("inert") { try await self.agentDriver.click(self.id(tab), ref: inertRef) }
        XCTAssertEqual(inert?.code, .notInteractable)
        let flags = try await pageString("String(window.__late) + String(window.__inert) + String(window.__fs) + String(window.__zero)", in: tab)
        XCTAssertEqual(flags, "undefinedundefinedundefinedundefined")

        // A visually hidden checkbox is toggled (label-less, script click).
        if let check = ref(of: "Hidden check", in: text) {
            let reply = try await agentDriver.click(id(tab), ref: check)
            XCTAssertTrue(reply.effect.hasPrefix("ok click"), reply.effect)
            let checked = try await pageString("String(document.querySelector('input[aria-label=\"Hidden check\"]').checked)", in: tab)
            XCTAssertEqual(checked, "true")
        }
    }

    func testQATypingOddTextAndFields() async throws {
        let (tab, text) = try await openActions()
        // contenteditable: unicode, emoji, a newline
        let editor = try actRef("Ed", in: text)
        let typed = try await agentDriver.type(id(tab), ref: editor, text: "héllo 👍\nsecond 日本語", submit: false)
        XCTAssertTrue(typed.effect.hasPrefix("ok type"), typed.effect)
        let edited = try await pageString("document.getElementById('ed').innerText", in: tab)
        XCTAssertTrue(edited.contains("héllo 👍") && edited.contains("second 日本語"), edited)

        // textarea with newlines
        let area = try actRef("textbox \"Area\"", in: text)
        _ = try await agentDriver.type(id(tab), ref: area, text: "a\nb\nc", submit: false)
        let areaValue = try await pageString("document.querySelector('textarea').value", in: tab)
        XCTAssertEqual(areaValue, "a\nb\nc")

        // maxlength: the effect says what the field now reads
        let short = try actRef("textbox \"Short\"", in: text)
        let cut = try await agentDriver.type(id(tab), ref: short, text: "abcdefgh", submit: false)
        XCTAssertTrue(cut.effect.contains("⚠ field now reads \"abcde\""), cut.effect)

        // a newline typed into an <input> neither submits nor throws
        let plain = try actRef("textbox \"Plain\"", in: text)
        let withNewline = await agentErrorOf("newline into input") {
            _ = try await self.agentDriver.type(self.id(tab), ref: plain, text: "one\ntwo", submit: false)
        }
        XCTAssertNil(withNewline)
        // emoji + empty (clears) + single char
        _ = try await agentDriver.type(id(tab), ref: plain, text: "👍🎉", submit: false)
        try await expectPage("document.querySelector('input[aria-label=Plain]').value", "👍🎉", in: tab)
        _ = try await agentDriver.type(id(tab), ref: plain, text: "x", submit: false)
        try await expectPage("document.querySelector('input[aria-label=Plain]').value", "x", in: tab)
        _ = try await agentDriver.type(id(tab), ref: plain, text: "", submit: false)
        try await expectPage("document.querySelector('input[aria-label=Plain]').value", "", in: tab, note: "typing nothing clears the field")

        // number input
        let num = try actRef("Num", in: text)
        let number = await agentErrorOf("number field") { _ = try await self.agentDriver.type(self.id(tab), ref: num, text: "12e", submit: false) }
        XCTAssertNil(number)

        // typing into a button / checkbox is a clean error
        let box = try actRef("Opt in", in: text)
        let wrong = await agentErrorOf("type into checkbox") { _ = try await self.agentDriver.type(self.id(tab), ref: box, text: "x", submit: false) }
        XCTAssertEqual(wrong?.code, .invalidArguments)

        // fill limits and toggles
        let many = (0..<101).map { AgentFillField(ref: AgentRef(rawValue: "b\($0)"), value: "v") }
        let tooMany = await agentErrorOf("fill 101") { _ = try await self.agentDriver.fill(self.id(tab), fields: many) }
        XCTAssertEqual(tooMany?.code, .invalidArguments)
        let none = await agentErrorOf("fill 0") { _ = try await self.agentDriver.fill(self.id(tab), fields: []) }
        XCTAssertEqual(none?.code, .invalidArguments)
        _ = try await agentDriver.fill(id(tab), fields: [AgentFillField(ref: box, value: "yes")])
        try await expectPage("String(document.querySelector('input[aria-label=\"Opt in\"]').checked)", "true", in: tab)
    }

    func testQASelectAndDateEdges() async throws {
        let (tab, text) = try await openActions()
        let dis = try actRef("combobox \"Dis\"", in: text)
        let disabledOption = await agentErrorOf("disabled option") { _ = try await self.agentDriver.select(self.id(tab), ref: dis, values: ["B dis"]) }
        XCTAssertEqual(disabledOption?.code, .notInteractable)
        let missing = await agentErrorOf("missing option") { _ = try await self.agentDriver.select(self.id(tab), ref: dis, values: ["Zzz"]) }
        XCTAssertEqual(missing?.code, .invalidArguments)
        XCTAssertTrue(missing?.nextStep?.contains("Options, closest first: ") == true, "\(String(describing: missing))")
        let twoOnSingle = await agentErrorOf("two on single") { _ = try await self.agentDriver.select(self.id(tab), ref: dis, values: ["A", "A"]) }
        XCTAssertEqual(twoOnSingle?.code, .invalidArguments)

        let multi = try actRef("Multi", in: text)
        let reply = try await agentDriver.select(id(tab), ref: multi, values: ["Red", "blue"])
        XCTAssertTrue(reply.effect.contains("Red") && reply.effect.contains("Blue"), reply.effect)
        let selected = try await pageString("Array.from(document.querySelector('select[multiple]').selectedOptions).map(o => o.value).join()", in: tab)
        XCTAssertEqual(selected, "Red,Blue")
        _ = try await agentDriver.select(id(tab), ref: multi, values: ["Green"])
        try await expectPage("Array.from(document.querySelector('select[multiple]').selectedOptions).map(o => o.value).join()", "Green", in: tab)
        let fifty1 = Array(repeating: "Red", count: 51)
        let tooMany = await agentErrorOf("51 values") { _ = try await self.agentDriver.select(self.id(tab), ref: multi, values: fifty1) }
        XCTAssertEqual(tooMany?.code, .invalidArguments)

        let dated = try actRef("Dated", in: text)
        let outOfRange = await agentErrorOf("date out of range") {
            _ = try await self.agentDriver.select(self.id(tab), ref: dated, values: ["2030-01-01"])
        }
        if let outOfRange { XCTAssertEqual(outOfRange.code, .invalidArguments, "\(outOfRange)") }
        for bad in ["tomorrow", "2026-13-45", "", "🙂"] {
            let error = await agentErrorOf("date \(bad)") { _ = try await self.agentDriver.select(self.id(tab), ref: dated, values: [bad]) }
            if bad.isEmpty { XCTAssertNil(error, "an empty value clears the date") } else { XCTAssertEqual(error?.code, .invalidArguments, bad) }
        }
        let good = try await agentDriver.select(id(tab), ref: dated, values: ["2026-06-15"])
        XCTAssertTrue(good.effect.contains("2026-06-15"), good.effect)
    }

    // MARK: Keys

    /// Malformed key strings are errors; real ones reach the page only. ⌘W / ⌘Q / ⌘N / ⌘T / ⌘R never reach Aere's
    /// shortcuts or menus, and nothing counts as the user's input.
    func testQAKeysNeverReachAereShortcuts() async throws {
        serve("/qa/keys", page("QA Keys", """
            <input aria-label="K"><script>
            window.__keys = []; window.__reloads = 0;
            addEventListener('keydown', e => __keys.push((e.metaKey ? 'M+' : '') + (e.ctrlKey ? 'C+' : '') + e.key));
            </script>
            """))
        var presses = 0
        AgentInputHooks.userInput = { _, _ in presses += 1 }
        defer { AgentInputHooks.userInput = nil }
        let tab = try await openQA("/qa/keys", "QA Keys")
        let field = try actRef("textbox \"K\"", in: try await overview(tab))
        _ = try await agentDriver.click(id(tab), ref: field)
        let windowsBefore = NSApp.windows.count
        let tabsBefore = try browser.tabs.count
        let urlBefore = tab.state.url
        let token = try await pageString("String(performance.timeOrigin)", in: tab)

        for malformed in ["Meta+", "Foo", "", "   ", "Shift+", "Meta+Shift+", "Meta+Meta+", "Meta+Foo", "Control+Alt+Delete+x", "F5", "Hyper+A",
                          String(repeating: "A", count: 100), "\u{0}", "Meta+\n", "Enter+Enter"] {
            let error = await agentErrorOf("key \"\(malformed.prefix(12))\"") { _ = try await self.agentDriver.key(self.id(tab), malformed) }
            if let error {
                XCTAssertEqual(error.code, .invalidArguments, "\(malformed.prefix(20)): \(error)")
                XCTAssertNotNil(error.nextStep)
            } else if !["Enter+Enter"].contains(malformed) {
                XCTFail("key \"\(malformed.prefix(12))\" was accepted")
            }
        }
        for dangerous in ["Meta+W", "Meta+Q", "Meta+N", "Meta+T", "Meta+R", "Meta+Shift+T", "Meta+L", "Meta+,", "Meta+H", "Meta+M", "Control+Tab",
                          "Meta+Option+I", "Meta+Shift+W", "Meta+1", "Meta+S", "Meta+P", "Meta+Y", "Meta+Shift+N"] {
            let result = await agentErrorOf("key \(dangerous)") { _ = try await self.agentDriver.key(self.id(tab), dangerous) }
            if dangerous.hasPrefix("Meta+") && dangerous.last != "\u{0}" {
                XCTAssertEqual(result?.code, .invalidArguments, "\(dangerous) is a browser shortcut and is refused: \(String(describing: result))")
            } else {
                XCTAssertNil(result, "\(dangerous): \(String(describing: result))")
            }
            XCTAssertFalse(tab.isClosed, "\(dangerous) closed the tab")
        }
        XCTAssertEqual(NSApp.windows.count, windowsBefore, "no window opened or closed")
        let tabsAfter = try browser.tabs.count
        XCTAssertEqual(tabsAfter, tabsBefore, "no tab opened or closed")
        XCTAssertEqual(tab.state.url, urlBefore)
        let sameDocument = try await pageString("String(performance.timeOrigin)", in: tab)
        XCTAssertEqual(sameDocument, token, "no reload")
        XCTAssertEqual(presses, 0, "the driver's keys aren't the user's")
        for clipboard in ["Meta+C", "Meta+X", "Meta+V", "Meta+Shift+V"] {
            let error = await agentErrorOf(clipboard) { _ = try await self.agentDriver.key(self.id(tab), clipboard) }
            XCTAssertEqual(error?.code, .invalidArguments, clipboard)
        }
    }

    // MARK: Scroll, wait, batch limits

    func testQAScrollAndWaitLimits() async throws {
        let (tab, _) = try await openActions()
        for amount in [-500.0, 0, 1e12, Double.infinity, -Double.infinity, Double.nan, 0.0001, -0.0] {
            for direction in [AgentScrollDirection.down, .up, .left, .right] {
                let error = await agentErrorOf("scroll \(direction) \(amount)") {
                    _ = try await self.agentDriver.scroll(self.id(tab), ref: nil, direction: direction, amount: amount)
                }
                XCTAssertNil(error, "scroll \(direction) \(amount): \(String(describing: error))")
            }
        }
        // timeouts
        let started = Date()
        for timeout in [0.0, -5, Double.nan, 0.001] {
            let error = await agentErrorOf("wait text timeout \(timeout)", seconds: 5) {
                _ = try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .text, value: "never-there-xyz"), timeout: timeout)
            }
            XCTAssertEqual(error?.code, .timeout, "timeout \(timeout): \(String(describing: error))")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "tiny timeouts end fast")
        // a huge timeout is clamped but a text that is there returns at once
        let present = await agentErrorOf("wait for present text with a huge timeout", seconds: 5) {
            _ = try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .text, value: "Fixed header"), timeout: 1e12)
        }
        XCTAssertNil(present)
        for odd in ["nan", "-3", "abc", "", "0"] {
            let error = await agentErrorOf("wait time \(odd)", seconds: 5) {
                _ = try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .time, value: odd), timeout: 1)
            }
            XCTAssertNil(error, "wait time \(odd)")
        }
        let longText = await agentErrorOf("wait for a 600 char text") {
            _ = try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .text, value: String(repeating: "a", count: 600)), timeout: 1)
        }
        XCTAssertEqual(longText?.code, .invalidArguments)
        let noValue = await agentErrorOf("wait ref without value") {
            _ = try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .ref, value: nil), timeout: 1)
        }
        XCTAssertEqual(noValue?.code, .invalidArguments)
    }

    func testQABatchLimits() async throws {
        let (tab, text) = try await openActions()
        let empty = await agentErrorOf("empty batch") { _ = try await self.agentDriver.batch(self.id(tab), steps: []) }
        XCTAssertEqual(empty?.code, .invalidArguments)
        var nested = AgentStep(tool: .batch)
        nested.steps = [AgentStep(tool: .key)]
        let nestedReply = try await agentDriver.batch(id(tab), steps: [nested])
        XCTAssertTrue(nestedReply.effect.hasPrefix("error batch step 1 of 1"), nestedReply.effect)
        XCTAssertTrue(nestedReply.effect.contains("can't run inside a batch"), nestedReply.effect)
        let thousand = Array(repeating: AgentStep(tool: .scroll), count: 1000)
        let tooMany = await agentErrorOf("1000 steps") { _ = try await self.agentDriver.batch(self.id(tab), steps: thousand) }
        XCTAssertEqual(tooMany?.code, .invalidArguments)
        var noRef = AgentStep(tool: .click)
        noRef.ref = nil
        let missing = try await agentDriver.batch(id(tab), steps: [noRef])
        XCTAssertTrue(missing.effect.hasPrefix("error batch step 1 of 1"), missing.effect)
        var click = AgentStep(tool: .click)
        click.ref = try actRef("button \"Under overlay\"", in: text)
        let fifty = try await agentDriver.batch(id(tab), steps: Array(repeating: click, count: 50))
        XCTAssertTrue(fifty.effect.hasPrefix("ok batch 50"), fifty.effect)
        for tool in [AgentTool.navigate, .read, .tabs, .screenshot, .console, .run, .handoff] {
            let reply = try await agentDriver.batch(id(tab), steps: [AgentStep(tool: tool)])
            XCTAssertTrue(reply.effect.hasPrefix("error batch step 1"), "\(tool): \(reply.effect)")
        }
    }

    // MARK: Races

    func testQARapidAndConcurrentActionsOnOneTab() async throws {
        serve("/qa/count", page("QA Count", "<button onclick=\"window.__n=(window.__n||0)+1\">Tick</button><input aria-label=\"F\">"))
        let tab = try await openQA("/qa/count", "QA Count")
        let tick = try actRef("button \"Tick\"", in: try await overview(tab))
        for _ in 0..<50 { _ = try await agentDriver.click(id(tab), ref: tick) }
        try await expectPage("String(window.__n)", "50", in: tab, note: "50 clicks, 50 handler runs")

        // Two at once on the same tab: both finish (one may fail cleanly), nothing hangs, no crash.
        async let first: Result<AgentActionReply, Error> = within(20) { try await self.agentDriver.click(self.id(tab), ref: tick) } ?? .failure(CancellationError())
        async let second: Result<AgentActionReply, Error> = within(20) { try await self.agentDriver.click(self.id(tab), ref: tick) } ?? .failure(CancellationError())
        let (a, b) = await (first, second)
        for result in [a, b] {
            if case .failure(let error) = result { XCTAssertTrue(error is AgentError, "\(error)") }
        }
        let n = Int(try await pageString("String(window.__n)", in: tab)) ?? 0
        XCTAssertGreaterThanOrEqual(n, 51)
        XCTAssertLessThanOrEqual(n, 52)

        // A read while a click is in flight.
        async let clicked: Result<AgentActionReply, Error> = within(20) { try await self.agentDriver.click(self.id(tab), ref: tick) } ?? .failure(CancellationError())
        async let read: Result<AgentSnapshot, Error> = within(20) { try await self.agentDriver.read(self.id(tab), mode: .overview, ref: nil) } ?? .failure(CancellationError())
        let (c, r) = await (clicked, read)
        if case .failure(let error) = c { XCTFail("click during read: \(error)") }
        if case .failure(let error) = r { XCTFail("read during click: \(error)") }
        // The revision never goes backwards.
        let one = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let two = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertGreaterThanOrEqual(two.revision, one.revision)
    }

    func testQATabClosedOrDetachedMidWaitEndsCleanly() async throws {
        serve("/qa/wait", page("QA Wait", "<p>waiting</p>"))
        let tab = try await openQA("/qa/wait", "QA Wait")
        let started = Date()
        async let waiting: AgentError? = agentErrorOf("wait while the tab closes", seconds: 15) {
            _ = try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .text, value: "never-appears"), timeout: 30)
        }
        try await Task.sleep(for: .milliseconds(400))
        tab.close()
        let error = await waiting
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "a closed tab ends the wait promptly")
        XCTAssertNotNil(error, "a wait on a closed tab can't succeed")

        let second = try await openQA("/qa/wait", "QA Wait")
        async let secondWait: AgentError? = agentErrorOf("wait while detached", seconds: 15) {
            _ = try await self.agentDriver.wait(self.id(second), for: AgentWaitCondition(kind: .text, value: "never-appears"), timeout: 3)
        }
        try await Task.sleep(for: .milliseconds(300))
        await agentDriver.detach(id(second))
        let detachedError = await secondWait
        if let detachedError { XCTAssertTrue([.timeout, .internalError, .pageError, .staleRef, .notAllowed, .noSuchTab].contains(detachedError.code)) }
        // After detach everything still works (re-attach).
        let read = try await agentDriver.read(id(second), mode: .overview, ref: nil)
        XCTAssertTrue(read.text.contains("waiting"))
    }

    func testQAActionsDuringNavigationAndHangingLoads() async throws {
        serve("/qa/nav", page("QA Nav", "<a href=\"/hang\">Go hang</a> <a href=\"/qa/nav2\">Go two</a> <button>Other</button>"))
        serve("/qa/nav2", page("QA Nav 2", "<p>two</p>"))
        let tab = try await openQA("/qa/nav", "QA Nav")
        let text = try await overview(tab)
        let hang = try actRef("link \"Go hang\"", in: text)
        let other = try actRef("button \"Other\"", in: text)
        let reply = await within(20) { try await self.agentDriver.click(self.id(tab), ref: hang) }
        guard case .success(let r)? = reply else { return XCTFail("click into a hanging load hung or failed: \(String(describing: reply))") }
        XCTAssertLessThan(r.elapsedMilliseconds, 6_000, "the wait for a navigation is capped (3 s): \(r.effect)")
        // The old page is still the one being read until the hanging page commits.
        let during = await within(20) { try await self.agentDriver.read(self.id(tab), mode: .overview, ref: nil) }
        if case .failure(let error)? = during { XCTAssertTrue(error is AgentError, "\(error)") }
        if during == nil { XCTFail("read during a pending load hung") }
        let click = await within(20) { try await self.agentDriver.click(self.id(tab), ref: other) }
        if case .failure(let error)? = click { XCTAssertTrue(error is AgentError, "\(error)") }
        if click == nil { XCTFail("click during a pending load hung") }
        tab.stopLoading()
        tab.load(fixtureURL("/qa/nav2"))
        _ = await waitForLoad(of: tab, title: "QA Nav 2")
        let after = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertTrue(after.text.contains("two"))
        // A stale ref from the old document after a navigation is stale, not a crash.
        let stale = await agentErrorOf("old ref") { _ = try await self.agentDriver.click(self.id(tab), ref: other) }
        XCTAssertEqual(stale?.code, .staleRef)
    }

    // MARK: Frames

    func testQAClickInCrossOriginAndNestedFramesWithOffsets() async throws {
        let secondary = fixtureURL("/", secondary: true).absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        serve("/qa/xinner", page("QA X Inner", """
            <div style="height:60px">inner top</div><button style="margin-left:40px" onclick="window.__ic=1;parent.postMessage('inner-clicked','*')">Inner click</button>
            <div style="height:900px"></div><button onclick="parent.postMessage('far-clicked','*')">Far inner</button>
            <iframe src="/qa/xdeep" width="300" height="120" style="margin-left:20px"></iframe>
            """))
        serve("/qa/xdeep", page("QA X Deep", "<button onclick=\"top.postMessage('deep-clicked','*')\">Deep click</button>"))
        serve("/qa/xouter", page("QA X Outer", """
            <div style="height:700px">spacer</div>
            <iframe src="\(secondary)/qa/xinner" width="420" height="240" style="margin-left:70px;border:6px solid #999;padding:0" id="fr"></iframe>
            <script>window.__msgs = []; addEventListener('message', e => __msgs.push(e.data));</script>
            """))
        let tab = try await openQA("/qa/xouter", "QA X Outer", frames: 2)
        let text = try await overview(tab)
        let inner = try actRef("Inner click", in: text)
        XCTAssertTrue(inner.rawValue.hasPrefix("f"), text)
        _ = try await agentDriver.click(id(tab), ref: inner)
        try await expectPageContains("__msgs.join()", "inner-clicked", in: tab, note: "the click in the cross-origin frame landed")
        if let far = ref(of: "Far inner", in: text) {
            _ = try await agentDriver.click(id(tab), ref: far)
            try await expectPageContains("__msgs.join()", "far-clicked", in: tab, note: "scrolled inside the frame, then clicked")
        }
        if let deep = ref(of: "Deep click", in: text) {
            _ = try await agentDriver.click(id(tab), ref: deep)
            try await expectPageContains("__msgs.join()", "deep-clicked", in: tab, note: "a frame inside a frame")
        } else {
            XCTFail("the nested frame's button is in the snapshot:\n\(text)")
        }
        // Typing and scroll-into-view inside the frame
        let shot = try await agentDriver.screenshot(id(tab), ref: inner, boxes: false)
        XCTAssertGreaterThan(shot.pixelWidth, 0)
    }

    // MARK: Uploads

    func testQAUploadPathEdgeCases() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-qa-up-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let real = root.appendingPathComponent("real"), granted = root.appendingPathComponent("granted-link")
        let evil = root.appendingPathComponent("real-evil"), outside = root.appendingPathComponent("outside")
        for dir in [real, evil, outside] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try fm.createSymbolicLink(at: granted, withDestinationURL: real)  // the granted folder is itself a symlink
        try Data("ok".utf8).write(to: real.appendingPathComponent("résumé 📎.txt"))
        try Data("ok".utf8).write(to: real.appendingPathComponent("plain.txt"))
        try Data("no".utf8).write(to: evil.appendingPathComponent("plain.txt"))
        try Data("no".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        try fm.createDirectory(at: real.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: real.appendingPathComponent("hop1"), withDestinationURL: real.appendingPathComponent("hop2"))
        try fm.createSymbolicLink(at: real.appendingPathComponent("hop2"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(at: real.appendingPathComponent("dirlink"), withDestinationURL: outside)

        let engine = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
        var panelAsks = 0
        engine.openPanelResponder = { _ in panelAsks += 1; return nil }
        defer { engine.openPanelResponder = nil }
        let tab = try await openActTab("/agent/act-upload", title: "Act Upload")
        let input = try actRef("Resume", in: try await overview(tab))
        func upload(_ paths: [String]) async -> AgentError? {
            await agentErrorOf("upload \(paths.first ?? "")") { _ = try await self.agentDriver.select(self.id(tab), ref: input, values: paths) }
        }
        func shown() async throws -> String { try await pageString("document.getElementById('files').textContent", in: tab) }

        agentDriver.uploadFolders = { _ in [granted] }
        defer { agentDriver.uploadFolders = nil }
        let g = granted.path
        let refused: [(String, [String])] = [
            ("folder", [g + "/sub"]), ("missing", [g + "/nope.txt"]), ("traversal", [g + "/../outside/secret.txt"]),
            ("chain", [g + "/hop1"]), ("dirlink", [g + "/dirlink/secret.txt"]), ("prefix sibling", [evil.path + "/plain.txt"]),
            ("relative", ["plain.txt"]), ("empty path", [""]), ("root", ["/"]), ("empty list", []),
            ("21 files", Array(repeating: g + "/plain.txt", count: 21)), ("tilde", ["~/Documents/x"]), ("null byte", [g + "/plain.txt\u{0}.png"]),
            ("granted dir itself", [g]), ("mixed", [g + "/plain.txt", outside.path + "/secret.txt"]),
        ]
        for (label, paths) in refused {
            let error = await upload(paths)
            XCTAssertNotNil(error, "\(label) must be refused")
            XCTAssertNotEqual(error?.code, .pageError, "\(label): \(String(describing: error))")
        }
        let nothing = try await shown()
        XCTAssertEqual(nothing, "none", "nothing reached the page")
        XCTAssertEqual(panelAsks, 0)

        let ok = await upload([g + "/résumé 📎.txt"])
        XCTAssertNil(ok, "unicode names work through a symlinked grant: \(String(describing: ok))")
        let named = try await shown()
        XCTAssertEqual(named, "résumé 📎.txt:2")
        // The real path of the same folder works too.
        let real2 = await upload([real.path + "/plain.txt"])
        XCTAssertNil(real2, "\(String(describing: real2))")

        // A relative granted URL grants nothing.
        agentDriver.uploadFolders = { _ in [URL(fileURLWithPath: "granted-link")] }
        let rel = await upload([g + "/plain.txt"])
        XCTAssertEqual(rel?.code, .notGranted)
        agentDriver.uploadFolders = { _ in [] }
        let emptyGrant = await upload([g + "/plain.txt"])
        XCTAssertEqual(emptyGrant?.code, .notGranted)
        XCTAssertEqual(panelAsks, 0, "the real open panel never appears for an agent tab")
    }

    // MARK: Dialogs

    func testQADialogsFromTimersAndNesting() async throws {
        serve("/qa/dialogs", page("QA Dialogs", """
            <button onclick="setTimeout(() => { alert('later one'); }, 250)">Later alert</button>
            <button onclick="alert('first'); alert('second'); window.__done = 'done'">Two alerts</button>
            <button onclick="window.__c = confirm('sure?')">Confirm it</button>
            <a href="/qa/dialogs-next" id="leave">Leave</a>
            <script>window.onbeforeunload = e => { e.preventDefault(); return 'unsaved'; };</script>
            """))
        serve("/qa/dialogs-next", page("QA Dialogs Next", "<p>next</p>"))
        let tab = try await openQA("/qa/dialogs", "QA Dialogs")
        let text = try await overview(tab)
        let later = try actRef("button \"Later alert\"", in: text)
        let reply = try await agentDriver.click(id(tab), ref: later)
        XCTAssertFalse(reply.effect.contains("dialog"), "the alert hasn't fired yet: \(reply.effect)")
        _ = await waitUntil(timeout: 3) { tab.state.pendingPrompt != nil }
        let blocked = await agentErrorOf("read with a timer's alert open") { _ = try await self.agentDriver.read(self.id(tab), mode: .overview, ref: nil) }
        XCTAssertNotNil(blocked)
        XCTAssertTrue(blocked?.message.contains("dialog") == true || blocked?.message.contains("alert") == true, "\(String(describing: blocked))")
        let clickBlocked = await agentErrorOf("click with an alert open") { _ = try await self.agentDriver.click(self.id(tab), ref: later) }
        XCTAssertNotNil(clickBlocked)
        let accepted = try await agentDriver.key(id(tab), "Enter")
        XCTAssertTrue(accepted.effect.contains("accepted alert"), accepted.effect)

        let two = try actRef("button \"Two alerts\"", in: text)
        let first = try await agentDriver.click(id(tab), ref: two)
        XCTAssertTrue(first.effect.contains("alert \"first\""), first.effect)
        let afterFirst = try await agentDriver.key(id(tab), "Enter")
        XCTAssertTrue(afterFirst.effect.contains("accepted alert \"first\""), afterFirst.effect)
        _ = await waitUntil(timeout: 3) { tab.state.pendingPrompt != nil }
        let secondDialog = try await agentDriver.key(id(tab), "Escape")
        XCTAssertTrue(secondDialog.effect.contains("second"), secondDialog.effect)
        let done = try await pageString("String(window.__done)", in: tab)
        XCTAssertEqual(done, "done")

        // beforeunload: the navigation either happens or waits, but never hangs the driver.
        let leave = try actRef("link \"Leave\"", in: try await overview(tab))
        let nav = await within(20) { try await self.agentDriver.click(self.id(tab), ref: leave) }
        if nav == nil { XCTFail("click with beforeunload hung") }
        if tab.state.pendingPrompt != nil {
            let answered = await within(10) { try await self.agentDriver.key(self.id(tab), "Enter") }
            if answered == nil { XCTFail("answering the beforeunload prompt hung") }
        }
        let still = await within(15) { try await self.agentDriver.read(self.id(tab), mode: .overview, ref: nil) }
        if still == nil { XCTFail("read after beforeunload hung") }
        // Leave nothing pending: a page that still asks "leave?" keeps its data store alive past teardown.
        _ = try? await evaluateJavaScript("window.onbeforeunload = null; for (let i = 0; i < 2000; i++) { clearTimeout(i); clearInterval(i); } 0", in: try XCTUnwrap(tab.webView))
        for _ in 0..<5 where tab.state.pendingPrompt != nil { _ = try? await agentDriver.key(id(tab), "Escape") }
    }

    // MARK: Screenshots

    func testQAScreenshotEdges() async throws {
        serve("/qa/shots", page("QA Shots", """
            <div style="width:3000px;height:20px;background:#abc">wide</div>
            <button>First</button>
            <div style="height:2500px"></div><button id="far">Far away</button>
            <button style="width:0;height:0;padding:0;border:0;overflow:hidden">Nothing</button>
            \((0..<500).map { "<button>B\($0)</button>" }.joined())
            <iframe src="/agent/frame-same" width="200" height="100"></iframe>
            """))
        let tab = try await openQA("/qa/shots", "QA Shots", frames: 1)
        let text = try await overview(tab)
        let wide = try await agentDriver.screenshot(id(tab), ref: nil, boxes: false)
        XCTAssertLessThanOrEqual(wide.pixelWidth, 1280)
        let far = try actRef("Far away", in: text)
        let cropped = try await agentDriver.screenshot(id(tab), ref: far, boxes: false)
        XCTAssertGreaterThan(cropped.pixelWidth, 0)
        XCTAssertLessThan(cropped.pixelWidth, 400, "the crop is the button, not the page")
        if let inFrame = ref(of: "Same inner", in: text) {
            let frameShot = try await agentDriver.screenshot(id(tab), ref: inFrame, boxes: false)
            XCTAssertGreaterThan(frameShot.pixelWidth, 0)
            XCTAssertLessThan(frameShot.pixelWidth, 400)
        }
        if let zero = ref(of: "Nothing", in: text) {
            let error = await agentErrorOf("screenshot of a zero-size ref") { _ = try await self.agentDriver.screenshot(self.id(tab), ref: zero, boxes: false) }
            if let error { XCTAssertNotEqual(error.code, .pageError, "\(error)") }
        }
        let boxes = try await agentDriver.screenshot(id(tab), ref: nil, boxes: true)
        XCTAssertLessThanOrEqual(boxes.boxes?.count ?? 0, 200, "the boxes cap")
        for box in boxes.boxes ?? [] {
            XCTAssertGreaterThanOrEqual(box.x, 0); XCTAssertGreaterThanOrEqual(box.y, 0)
            XCTAssertLessThanOrEqual(box.x + box.width, Double(boxes.pixelWidth) + 1)
            XCTAssertLessThanOrEqual(box.y + box.height, Double(boxes.pixelHeight) + 1)
        }
    }
}
