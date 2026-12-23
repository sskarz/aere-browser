@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 1, actions stream) Click, type, fill, select, key, scroll, wait, batch, uploads, dialogs, downloads and
/// developer data on real fixture pages with real `NSEvent`s. Fixtures: `AgentDriverFixtures.registerActions`.
extension AgentDriverE2ETests {
    // MARK: Helpers

    func pageValue(_ js: String, in tab: WebKitTab) async throws -> Any? {
        try await evaluateJavaScript(js, in: try XCTUnwrap(tab.webView))
    }

    func pageString(_ js: String, in tab: WebKitTab) async throws -> String {
        (try await pageValue(js, in: tab)).map { "\($0)" } ?? ""
    }

    /// The overview read; its refs are what an agent would act on.
    func overview(_ tab: WebKitTab) async throws -> String {
        try await agentDriver.read(id(tab), mode: .overview, ref: nil).text
    }

    func actRef(_ needle: String, in text: String, file: StaticString = #filePath, line: UInt = #line) throws -> AgentRef {
        try XCTUnwrap(ref(of: needle, in: text), "no ref for \(needle) in\n\(text)", file: file, line: line)
    }

    func expectFailure(_ operation: () async throws -> AgentActionReply) async throws -> AgentError {
        let failure = await agentFailure(operation)
        return try XCTUnwrap(failure)
    }

    func agentFailure(_ operation: () async throws -> AgentActionReply) async -> AgentError? {
        do {
            let reply = try await operation()
            XCTFail("expected an error, got: \(reply.effect)")
            return nil
        } catch let error as AgentError {
            return error
        } catch {
            XCTFail("unexpected error \(error)")
            return nil
        }
    }

    func openActTab(_ path: String = "/agent/act", title: String = "Agent Act") async throws -> WebKitTab {
        try await openAgentTab(path: path, title: title)
    }

    // MARK: Click

    /// A click runs the page's handler with a trusted event, the reply carries the effect line and a diff.
    func testClickRunsPageHandlerWithRealEvent() async throws {
        let tab = try await openActTab()
        let first = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        let count = try actRef("button \"Count\"", in: first.text)
        let reply = try await agentDriver.click(id(tab), ref: count)
        XCTAssertTrue(reply.effect.hasPrefix("ok click \(count)"), reply.effect)
        XCTAssertFalse(reply.navigated)
        XCTAssertGreaterThan(reply.revision ?? 0, first.revision)
        XCTAssertNotNil(reply.diff, "the page changed, the reply says how")
        let v1 = try await pageString("document.getElementById('n').textContent", in: tab)
        XCTAssertEqual(v1, "1")
        let v2 = try await pageString("window.__log.join()", in: tab)
        XCTAssertEqual(v2, "click:true", "a real event, trusted")
        XCTAssertTrue(reply.effect.hasSuffix(" ms)"), reply.effect)
    }

    func testClickNavigates() async throws {
        let tab = try await openActTab()
        let text = try await overview(tab)
        let link = try actRef("link \"Go next\"", in: text)
        let reply = try await agentDriver.click(id(tab), ref: link)
        XCTAssertTrue(reply.navigated, reply.effect)
        XCTAssertTrue(reply.effect.contains("→ nav 127.0.0.1"), reply.effect)
        XCTAssertTrue(reply.effect.contains("/agent/act-next"), reply.effect)
        XCTAssertEqual(tab.state.title, "Act Next")

        tab.load(fixtureURL("/agent/act"))
        _ = await waitForLoad(of: tab, title: "Agent Act")
        let again = try await overview(tab)
        let button = try actRef("button \"Navigate now\"", in: again)
        let scripted = try await agentDriver.click(id(tab), ref: button)
        XCTAssertTrue(scripted.navigated, scripted.effect)
        XCTAssertEqual(tab.state.title, "Act Next")
    }

    /// The cookie banner covers "Subscribe": the click is refused, naming the cover and the control that closes it;
    /// nothing reached the page. After accepting, the click works.
    func testCoveredElementIsNamedAndNothingIsClicked() async throws {
        let tab = try await openActTab("/agent/act-banner", title: "Act Banner")
        let text = try await overview(tab)
        let subscribe = try actRef("button \"Subscribe\"", in: text)
        let failure = await agentFailure { try await self.agentDriver.click(self.id(tab), ref: subscribe) }
        let error = try XCTUnwrap(failure)
        XCTAssertEqual(error.code, .covered)
        XCTAssertTrue(error.message.contains("\(subscribe) is covered by"), error.message)
        XCTAssertTrue(error.message.contains("Cookie notice") || error.message.contains("dialog"), error.message)
        let accept = try actRef("button \"Accept cookies\"", in: text)
        XCTAssertTrue(error.nextStep?.contains("Click \(accept)") == true, "\(error)")
        XCTAssertTrue(error.nextStep?.contains("Accept cookies") == true, "\(error)")
        let v3 = try await pageString("window.__log.length", in: tab)
        XCTAssertEqual(v3, "0", "nothing was clicked")

        _ = try await agentDriver.click(id(tab), ref: accept)
        let reply = try await agentDriver.click(id(tab), ref: subscribe)
        XCTAssertTrue(reply.effect.hasPrefix("ok click"), reply.effect)
        let v4 = try await pageString("window.__log.join()", in: tab)
        XCTAssertEqual(v4, "under")
    }

    func testDisabledAndHiddenAreNotInteractable() async throws {
        let tab = try await openActTab()
        let text = try await overview(tab)
        let disabled = try actRef("button \"Disabled one\"", in: text)
        let one = try await expectFailure { try await self.agentDriver.click(self.id(tab), ref: disabled) }
        XCTAssertEqual(one.code, .notInteractable)
        XCTAssertTrue(one.message.contains("disabled"), one.message)

        let vanishing = try actRef("button \"Vanishing\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: vanishing)  // hides itself
        let two = try await expectFailure { try await self.agentDriver.click(self.id(tab), ref: vanishing) }
        XCTAssertEqual(two.code, .notInteractable)
        XCTAssertTrue(two.message.contains("hidden"), two.message)
    }

    func testStaleRefAfterRerenderNamesTheNearestMatch() async throws {
        let tab = try await openActTab()
        let text = try await overview(tab)
        let target = try actRef("button \"Target\"", in: text)
        let rerender = try actRef("button \"Rerender\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: rerender)
        let failure = try await expectFailure { try await self.agentDriver.click(self.id(tab), ref: target) }
        XCTAssertEqual(failure.code, .staleRef)
        XCTAssertTrue(failure.nextStep?.contains("button \"Target\"") == true, "\(failure)")
    }

    // MARK: Type, fill, select

    /// Text goes in as input events, the last character as a real key press; a submit presses Enter and the page
    /// navigates with the value.
    func testTypeAndSubmitIntoAForm() async throws {
        let tab = try await openActTab("/agent/act-form", title: "Act Form")
        let text = try await overview(tab)
        let name = try actRef("textbox \"Name\"", in: text)
        let reply = try await agentDriver.type(id(tab), ref: name, text: "Ada Lovelace", submit: false)
        XCTAssertTrue(reply.effect.hasPrefix("ok type \(name) \"Ada Lovelace\""), reply.effect)
        XCTAssertFalse(reply.effect.contains("⚠"), reply.effect)
        let v5 = try await pageString("document.getElementById('name').value", in: tab)
        XCTAssertEqual(v5, "Ada Lovelace")
        let events = try await pageString("window.__ev.filter(e => !e.startsWith('doc-')).join(' ')", in: tab)
        XCTAssertTrue(events.contains("keydown:e"), "the last character is a real key press: \(events)")
        XCTAssertTrue(events.contains("input:"), events)
        XCTAssertFalse(events.contains(":synthetic"), "every event the page saw is trusted: \(events)")

        // Typing again replaces the text.
        _ = try await agentDriver.type(id(tab), ref: name, text: "Grace", submit: false)
        let v6 = try await pageString("document.getElementById('name').value", in: tab)
        XCTAssertEqual(v6, "Grace")

        let submitted = try await agentDriver.type(id(tab), ref: name, text: "Ada Lovelace", submit: true)
        XCTAssertTrue(submitted.navigated, submitted.effect)
        XCTAssertTrue(submitted.effect.contains("/agent/act-submitted?name=Ada+Lovelace"), submitted.effect)
        XCTAssertEqual(tab.state.title, "Act Submitted")
    }

    /// (Review, pen nib) Typing writes with the nib, then it rests just past the end of the typed text: inside the
    /// field, right of where the text starts.
    func testTheNibRestsAtTheEndOfTypedText() async throws {
        let drawClick = AgentMarkingHooks.drawCursor
        let drawAction = AgentMarkingHooks.drawCursorAction
        var drawn: [(CGPoint, AgentCursorAction)] = []
        AgentMarkingHooks.drawCursor = { _, point in drawn.append((point, .click)) }
        AgentMarkingHooks.drawCursorAction = { _, point, action in drawn.append((point, action)) }
        defer {
            AgentMarkingHooks.drawCursor = drawClick
            AgentMarkingHooks.drawCursorAction = drawAction
        }
        let tab = try await openActTab("/agent/act-form", title: "Act Form")
        let name = try actRef("textbox \"Name\"", in: try await overview(tab))
        // The nib draws into the page card's slot: wait for it so a slow slot can't drop the cursor.
        let slotted = await waitUntil(timeout: 3) { AgentMarkingHooks.cardSlot(for: tab.id) != nil }
        XCTAssertTrue(slotted, "the page card has its agent slot")
        _ = try await agentDriver.type(id(tab), ref: name, text: "Ada Lovelace", submit: false)
        let rect = try await pageString(
            "(r => [r.left, r.top, r.right, r.bottom].join(','))(document.getElementById('name').getBoundingClientRect())",
            in: tab).split(separator: ",").compactMap { Double($0) }
        XCTAssertEqual(rect.count, 4)
        let zoom = try XCTUnwrap(tab.webView).pageZoom
        let field = CGRect(x: rect[0] * zoom, y: rect[1] * zoom, width: (rect[2] - rect[0]) * zoom,
                           height: (rect[3] - rect[1]) * zoom)
        XCTAssertTrue(drawn.contains { $0.1 == .type }, "the nib writes while the text goes in: \(drawn)")
        let rest = try XCTUnwrap(drawn.last, "\(drawn)")
        XCTAssertEqual(rest.1, .rest, "\(drawn)")
        XCTAssertTrue(field.insetBy(dx: -AgentDriver.nibRestGap - 1, dy: 0).contains(rest.0), "\(rest.0) in \(field)")
        XCTAssertGreaterThan(rest.0.x, field.minX + 20, "past the start of the text")
    }

    func testFillSeveralFieldsOneDiff() async throws {
        let tab = try await openActTab("/agent/act-form", title: "Act Form")
        let text = try await overview(tab)
        let fields = [
            AgentFillField(ref: try actRef("textbox \"Name\"", in: text), value: "Linus"),
            AgentFillField(ref: try actRef("textbox \"Notes\"", in: text), value: "line one"),
            AgentFillField(ref: try actRef("combobox \"Color\"", in: text), value: "Blue"),
            AgentFillField(ref: try actRef("textbox \"Day\"", in: text), value: "2026-12-24"),
            AgentFillField(ref: try actRef("checkbox \"I agree\"", in: text), value: "true"),
        ]
        let reply = try await agentDriver.fill(id(tab), fields: fields)
        XCTAssertTrue(reply.effect.hasPrefix("ok fill "), reply.effect)
        let values = try await pageString("""
            [document.getElementById('name').value, document.getElementById('notes').value, document.getElementById('color').value,
             document.getElementById('day').value, document.getElementById('agree').checked].join('|')
            """, in: tab)
        XCTAssertEqual(values, "Linus|line one|b|2026-12-24|true")
        // Un-ticking works too.
        _ = try await agentDriver.fill(id(tab), fields: [AgentFillField(ref: fields[4].ref, value: "false")])
        let v7 = try await pageString("document.getElementById('agree').checked", in: tab)
        XCTAssertEqual(v7, "0")
    }

    func testSelectByLabelAndValueAndDateEvents() async throws {
        let tab = try await openActTab("/agent/act-form", title: "Act Form")
        let text = try await overview(tab)
        let color = try actRef("combobox \"Color\"", in: text)
        let byLabel = try await agentDriver.select(id(tab), ref: color, values: ["Green"])
        XCTAssertTrue(byLabel.effect.hasPrefix("ok select \(color) \"Green\""), byLabel.effect)
        let v8 = try await pageString("document.getElementById('color').value", in: tab)
        XCTAssertEqual(v8, "g")
        _ = try await agentDriver.select(id(tab), ref: color, values: ["b"])
        let v9 = try await pageString("document.getElementById('color').value", in: tab)
        XCTAssertEqual(v9, "b")
        let bad = try await expectFailure { try await self.agentDriver.select(self.id(tab), ref: color, values: ["Purple"]) }
        XCTAssertEqual(bad.code, .invalidArguments)
        XCTAssertTrue(bad.nextStep?.contains("Red | Green | Blue") == true, "\(bad)")

        let day = try actRef("textbox \"Day\"", in: text)
        let date = try await agentDriver.select(id(tab), ref: day, values: ["2026-12-24"])
        XCTAssertTrue(date.effect.contains("2026-12-24"), date.effect)
        let events = try await pageString("window.__ev.join(' ')", in: tab)
        XCTAssertTrue(events.contains("day:input:2026-12-24") && events.contains("day:change:2026-12-24"), events)
        XCTAssertTrue(events.contains("color:change:g") && events.contains("color:change:b"), events)
        let invalid = try await expectFailure { try await self.agentDriver.select(self.id(tab), ref: day, values: ["tomorrow"]) }
        XCTAssertEqual(invalid.code, .invalidArguments)
        XCTAssertTrue(invalid.nextStep?.contains("yyyy-mm-dd") == true, "\(invalid)")
        let v10 = try await pageString("document.getElementById('day').value", in: tab)
        XCTAssertEqual(v10, "2026-12-24", "a refused value changes nothing")
    }

    // MARK: Uploads

    private func uploadFolders() throws -> (granted: URL, outside: URL, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-agent-upload-\(UUID().uuidString)")
        let granted = root.appendingPathComponent("granted"), outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: granted, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        return (granted, outside, root)
    }

    func testUploadFromGrantedFolderAndRefusals() async throws {
        let (granted, outside, root) = try uploadFolders()
        defer { try? FileManager.default.removeItem(at: root) }
        let allowed = granted.appendingPathComponent("resume.txt")
        let secret = outside.appendingPathComponent("secret.txt")
        try Data("hello".utf8).write(to: allowed)
        try Data("top secret".utf8).write(to: secret)
        let link = granted.appendingPathComponent("innocent.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)

        let engine = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
        var panelAsks = 0
        engine.openPanelResponder = { _ in panelAsks += 1; return nil }
        defer { engine.openPanelResponder = nil }

        let tab = try await openActTab("/agent/act-upload", title: "Act Upload")
        let text = try await overview(tab)
        let input = try actRef("Resume", in: text)

        // (2026-12-23) Typing and filling say how a file gets in.
        let filled = try await expectFailure {
            try await self.agentDriver.fill(self.id(tab), fields: [AgentFillField(ref: input, value: allowed.path)])
        }
        XCTAssertTrue(filled.nextStep?.contains("select \(input)") == true, "\(filled)")
        let typed = try await expectFailure { try await self.agentDriver.type(self.id(tab), ref: input, text: allowed.path, submit: false) }
        XCTAssertTrue(typed.nextStep?.contains("select \(input)") == true, "\(typed)")

        // No folder shared: refused with a next step, no panel.
        let none = try await expectFailure { try await self.agentDriver.select(self.id(tab), ref: input, values: [allowed.path]) }
        XCTAssertEqual(none.code, .notGranted)
        XCTAssertTrue(none.nextStep?.contains("Settings") == true, "\(none)")

        agentDriver.uploadFolders = { _ in [granted] }
        defer { agentDriver.uploadFolders = nil }
        let outsider = try await expectFailure { try await self.agentDriver.select(self.id(tab), ref: input, values: [secret.path]) }
        XCTAssertEqual(outsider.code, .notGranted)
        let escape = try await expectFailure { try await self.agentDriver.select(self.id(tab), ref: input, values: [link.path]) }
        XCTAssertEqual(escape.code, .notGranted, "a symlink out of the folder is refused: \(escape)")
        let dotdot = try await expectFailure {
            try await self.agentDriver.select(self.id(tab), ref: input, values: [granted.path + "/../outside/secret.txt"])
        }
        XCTAssertEqual(dotdot.code, .notGranted)
        let v11 = try await pageString("document.getElementById('files').textContent", in: tab)
        XCTAssertEqual(v11, "none")
        XCTAssertEqual(panelAsks, 0, "the real panel is never shown for an agent tab")

        let ok = try await agentDriver.select(id(tab), ref: input, values: [allowed.path])
        XCTAssertTrue(ok.effect.contains("uploaded resume.txt"), ok.effect)
        let v12 = try await pageString("document.getElementById('files').textContent", in: tab)
        XCTAssertEqual(v12, "resume.txt:5")

        // A page opening the chooser by itself gets nothing and no panel.
        _ = try await pageValue("document.getElementById('files').textContent = 'none'; 0", in: tab)
        let byItself = try actRef("button \"Open chooser\"", in: try await overview(tab))
        _ = try await agentDriver.click(id(tab), ref: byItself)
        try await Task.sleep(for: .milliseconds(200))
        let v13 = try await pageString("document.getElementById('files').textContent", in: tab)
        XCTAssertEqual(v13, "none")
        XCTAssertEqual(panelAsks, 0)
    }

    // MARK: Dialogs

    func testAlertConfirmAndPromptDialogs() async throws {
        let tab = try await openActTab("/agent/act-dialogs", title: "Act Dialogs")
        let text = try await overview(tab)

        let alertButton = try actRef("button \"Show alert\"", in: text)
        let alert = try await agentDriver.click(id(tab), ref: alertButton)
        XCTAssertTrue(alert.effect.contains("dialog alert \"Saved!\""), alert.effect)
        XCTAssertTrue(alert.effect.contains("key Enter"), alert.effect)
        XCTAssertNil(alert.diff, "a dialog stops the page: no diff")
        XCTAssertNotNil(tab.state.pendingPrompt)
        // Everything but answering fails with the dialog named.
        let read = try? await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertNil(read, "a read would hang behind the dialog")
        let blocked = try await expectFailure { try await self.agentDriver.click(self.id(tab), ref: alertButton) }
        XCTAssertTrue(blocked.message.contains("dialog"), blocked.message)
        let accepted = try await agentDriver.key(id(tab), "Enter")
        XCTAssertTrue(accepted.effect.contains("accepted alert"), accepted.effect)
        XCTAssertNil(tab.state.pendingPrompt)
        let v14 = try await pageString("window.__r", in: tab)
        XCTAssertEqual(v14, "after-alert")

        let confirmButton = try actRef("button \"Ask confirm\"", in: text)
        let confirm = try await agentDriver.click(id(tab), ref: confirmButton)
        XCTAssertTrue(confirm.effect.contains("dialog confirm \"Delete it?\""), confirm.effect)
        let dismissed = try await agentDriver.key(id(tab), "Escape")
        XCTAssertTrue(dismissed.effect.contains("dismissed confirm"), dismissed.effect)
        let v15 = try await pageString("window.__r", in: tab)
        XCTAssertEqual(v15, "confirm:false")
        _ = try await agentDriver.click(id(tab), ref: confirmButton)
        _ = try await agentDriver.key(id(tab), "Enter")
        let v16 = try await pageString("window.__r", in: tab)
        XCTAssertEqual(v16, "confirm:true")

        let promptButton = try actRef("button \"Ask name\"", in: text)
        let prompt = try await agentDriver.click(id(tab), ref: promptButton)
        XCTAssertTrue(prompt.effect.contains("dialog prompt \"Your name?\""), prompt.effect)
        let typed = try await agentDriver.type(id(tab), ref: promptButton, text: "Ada", submit: false)
        XCTAssertTrue(typed.effect.contains("type dialog"), typed.effect)
        _ = try await agentDriver.key(id(tab), "Enter")
        let v17 = try await pageString("window.__r", in: tab)
        XCTAssertEqual(v17, "prompt:Ada")
        _ = try await agentDriver.click(id(tab), ref: promptButton)
        _ = try await agentDriver.key(id(tab), "Enter")
        let v18 = try await pageString("window.__r", in: tab)
        XCTAssertEqual(v18, "prompt:anon", "the default text when nothing was typed")
        _ = try await agentDriver.click(id(tab), ref: promptButton)
        _ = try await agentDriver.key(id(tab), "Escape")
        let v19 = try await pageString("window.__r", in: tab)
        XCTAssertEqual(v19, "prompt:null")
    }

    // MARK: Downloads

    /// A download from an agent tab asks (the gate decides); the driver reports it and nothing is saved.
    func testDownloadPromptIsReportedAndNothingIsSaved() async throws {
        let engine = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
        var asked: [String] = []
        AgentNavigationHooks.gate = { _, request in request.kind == .download ? .askUser(reason: "download") : .allow }
        AgentNavigationHooks.askUser = { _, request, _, answer in
            asked.append(request.url?.lastPathComponent ?? "?")
            answer(false)
        }
        let tab = try await openActTab("/agent/act-download", title: "Act Download")
        let before = engine.downloads.items.count
        let link = try actRef("link \"Get report\"", in: try await overview(tab))
        let reply = try await agentDriver.click(id(tab), ref: link)
        XCTAssertTrue(reply.effect.contains("download of act-file.zip needs the user's OK"), reply.effect)
        XCTAssertEqual(asked, ["act-file.zip"])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(engine.downloads.items.count, before, "nothing was saved")
        XCTAssertNotNil(AgentNavigationHooks.askUser, "the observer put the hooks back")
    }

    // MARK: Keys

    func testKeyPresses() async throws {
        let tab = try await openActTab("/agent/act-form", title: "Act Form")
        let text = try await overview(tab)
        let name = try actRef("textbox \"Name\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: name)
        _ = try await agentDriver.key(id(tab), "Tab")
        let v20 = try await pageString("document.activeElement.id", in: tab)
        XCTAssertEqual(v20, "notes")
        _ = try await agentDriver.key(id(tab), "Shift+Tab")
        let v21 = try await pageString("document.activeElement.id", in: tab)
        XCTAssertEqual(v21, "name")
        let events = try await pageString("window.__ev.join(' ')", in: tab)
        XCTAssertTrue(events.contains("doc-keydown:Tab:shift"), events)

        // Typing a key into the focused field, Backspace, Meta+A.
        _ = try await agentDriver.key(id(tab), "x")
        _ = try await agentDriver.key(id(tab), "y")
        let v22 = try await pageString("document.getElementById('name').value", in: tab)
        XCTAssertEqual(v22, "xy")
        _ = try await agentDriver.key(id(tab), "Backspace")
        let v23 = try await pageString("document.getElementById('name').value", in: tab)
        XCTAssertEqual(v23, "x")
        _ = try await agentDriver.key(id(tab), "Meta+A")
        let v24 = try await pageString("document.getSelection().toString() || (document.activeElement.selectionEnd - document.activeElement.selectionStart)", in: tab)
        XCTAssertEqual(v24, "x")
        let escape = try await agentDriver.key(id(tab), "Escape")
        XCTAssertTrue(escape.effect.hasPrefix("ok key Escape"), escape.effect)

        // Clipboard keys and nonsense are refused with a next step.
        let paste = try await expectFailure { try await self.agentDriver.key(self.id(tab), "Meta+V") }
        XCTAssertEqual(paste.code, .invalidArguments)
        let nonsense = try await expectFailure { try await self.agentDriver.key(self.id(tab), "Hyper+Banana") }
        XCTAssertNotNil(nonsense.nextStep)
    }

    // MARK: Scroll

    func testScrollPageRefAndContainer() async throws {
        let tab = try await openActTab("/agent/act-scroll", title: "Act Scroll")
        let text = try await overview(tab)
        let down = try await agentDriver.scroll(id(tab), ref: nil, direction: .down, amount: 500)
        XCTAssertTrue(down.effect.contains("scroll down 500px"), down.effect)
        let v25 = try await pageString("Math.round(window.scrollY)", in: tab)
        XCTAssertEqual(v25, "500")
        let up = try await agentDriver.scroll(id(tab), ref: nil, direction: .up, amount: 200)
        let v26 = try await pageString("Math.round(window.scrollY)", in: tab)
        XCTAssertEqual(v26, "300")
        XCTAssertTrue(up.effect.contains("up 200px"), up.effect)

        let far = try actRef("button \"Far button\"", in: text)
        let into = try await agentDriver.scroll(id(tab), ref: far, direction: .down, amount: nil)
        XCTAssertTrue(into.effect.contains("scroll \(far) into view"), into.effect)
        let v27 = try await pageString("Math.round(window.scrollY)", in: tab)
        XCTAssertGreaterThan(Int(v27) ?? 0, 2500)
        let click = try await agentDriver.click(id(tab), ref: far)
        XCTAssertTrue(click.effect.hasPrefix("ok click"), click.effect)
        let v28 = try await pageString("window.__log.join()", in: tab)
        XCTAssertEqual(v28, "far")

        _ = try await agentDriver.scroll(id(tab), ref: nil, direction: .up, amount: 100_000)
        let inbox = try actRef("button \"Inside button\"", in: text)
        let box = try await agentDriver.scroll(id(tab), ref: inbox, direction: .down, amount: 200)
        XCTAssertTrue(box.effect.contains("scroll \(inbox) down 200px"), box.effect)
        let v29 = try await pageString("document.getElementById('box').scrollTop", in: tab)
        XCTAssertEqual(v29, "200")
    }

    // MARK: Waits

    func testWaitTextRefNavigationQuietTimeAndTimeout() async throws {
        let tab = try await openActTab()
        let text = try await overview(tab)
        let later = try actRef("button \"Load later\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: later)
        let v30 = try await pageString("document.getElementById('lateP') ? 'yes' : 'no'", in: tab)
        XCTAssertEqual(v30, "no", "the page adds it 300 ms later")
        let waited = try await agentDriver.wait(id(tab), for: AgentWaitCondition(kind: .text, value: "loaded LATER"), timeout: 3)
        XCTAssertTrue(waited.effect.hasPrefix("ok wait text"), waited.effect)
        let v31 = try await pageString("document.getElementById('lateP') ? 'yes' : 'no'", in: tab)
        XCTAssertEqual(v31, "yes")

        let flash = try actRef("button \"Flash\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: flash)
        let visible = try await agentDriver.wait(id(tab), for: AgentWaitCondition(kind: .ref, value: flash.rawValue), timeout: 3)
        XCTAssertTrue(visible.effect.hasPrefix("ok wait ref \(flash)"), visible.effect)

        let timeTaken = try await agentDriver.wait(id(tab), for: AgentWaitCondition(kind: .time, value: "0.1"), timeout: 3)
        XCTAssertTrue(timeTaken.effect.hasPrefix("ok wait 0.1 s"), timeTaken.effect)
        let quiet = try await agentDriver.wait(id(tab), for: AgentWaitCondition(kind: .quiet, value: nil), timeout: 3)
        XCTAssertTrue(quiet.effect.hasPrefix("ok wait quiet"), quiet.effect)

        let missing = try await expectFailure {
            try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .text, value: "never appears"), timeout: 0.3)
        }
        XCTAssertEqual(missing.code, .timeout)
        XCTAssertNotNil(missing.nextStep)

        let navLater = try actRef("button \"Navigate later\"", in: text)
        let click = try await agentDriver.click(id(tab), ref: navLater)
        XCTAssertFalse(click.navigated, "the page navigates 400 ms later")
        let nav = try await agentDriver.wait(id(tab), for: AgentWaitCondition(kind: .navigation, value: nil), timeout: 3)
        XCTAssertTrue(nav.navigated, nav.effect)
        XCTAssertEqual(tab.state.title, "Act Next")
    }

    // MARK: Batch

    func testBatchRunsInOrderAndStopsAtTheFirstFailure() async throws {
        let tab = try await openActTab("/agent/act-form", title: "Act Form")
        let text = try await overview(tab)
        let name = try actRef("textbox \"Name\"", in: text)
        let color = try actRef("combobox \"Color\"", in: text)
        var typeStep = AgentStep(tool: .type); typeStep.ref = name; typeStep.text = "Batch"
        var selectStep = AgentStep(tool: .select); selectStep.ref = color; selectStep.values = ["Green"]
        let ok = try await agentDriver.batch(id(tab), steps: [typeStep, selectStep])
        XCTAssertTrue(ok.effect.hasPrefix("ok batch 2:"), ok.effect)
        let v32 = try await pageString("document.getElementById('name').value + document.getElementById('color').value", in: tab)
        XCTAssertEqual(v32, "Batchg")
        XCTAssertNotNil(ok.diff)

        var badSelect = AgentStep(tool: .select); badSelect.ref = color; badSelect.values = ["Purple"]
        var lateType = AgentStep(tool: .type); lateType.ref = name; lateType.text = "never typed"
        let failed = try await agentDriver.batch(id(tab), steps: [typeStep, badSelect, lateType])
        XCTAssertTrue(failed.effect.hasPrefix("error batch step 2 of 3 (select \(color))"), failed.effect)
        XCTAssertTrue(failed.effect.contains("Purple"), failed.effect)
        let v33 = try await pageString("document.getElementById('name').value", in: tab)
        XCTAssertEqual(v33, "Batch", "step 3 never ran")
        var read = AgentStep(tool: .read)
        read.mode = .overview
        let unsupported = try await agentDriver.batch(id(tab), steps: [read])
        XCTAssertTrue(unsupported.effect.contains("can't run inside a batch"), unsupported.effect)
    }

    // MARK: Developer data

    func testConsoleRingCapsErrorsAndNetwork() async throws {
        let tab = try await openActTab("/agent/act-dev", title: "Act Dev")
        let text = try await overview(tab)
        let log250 = try actRef("button \"Log 250\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: log250)
        let all = try await waitForConsole(tab) { $0.entries.contains { $0.text == "entry 249" } }
        XCTAssertEqual(all.entries.count, 200, "the ring keeps 200 entries")
        XCTAssertEqual(all.entries.first?.text, "entry 50")
        XCTAssertEqual(all.entries.last?.text, "entry 249")
        XCTAssertEqual(all.dropped, 50, "50 entries fell out before the agent looked")
        XCTAssertEqual(all.entries.last?.kind, "log")
        let after = try await agentDriver.console(id(tab), since: all.next)
        XCTAssertTrue(after.entries.isEmpty)
        XCTAssertEqual(after.next, all.next)
        XCTAssertEqual(after.dropped, 0)

        let warn = try actRef("button \"Warn and error\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: warn)
        let page = try await waitForConsole(tab, since: all.next) { $0.entries.count >= 2 }
        XCTAssertEqual(page.entries.map(\.kind), ["warn", "error"])
        XCTAssertEqual(page.entries.first?.text, "careful 42")
        XCTAssertEqual(page.entries.last?.text, "bad {a: 1, b: [1, 2]}")

        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Throw\"", in: text))
        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Reject\"", in: text))
        let errors = try await waitForConsole(tab, since: page.next) { $0.entries.filter { $0.kind == "exception" }.count >= 2 }
        let exceptions = errors.entries.filter { $0.kind == "exception" }.map(\.text)
        XCTAssertTrue(exceptions.contains { $0.contains("boom") }, "\(exceptions)")
        XCTAssertTrue(exceptions.contains { $0.contains("nope") }, "\(exceptions)")

        try await Task.sleep(for: .milliseconds(1_300))  // the page-side limit is 300 entries a second
        // 100 entries of ~1 KB: the 64 KB cap keeps fewer than 100 and fewer than the 200-entry cap would.
        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Log big\"", in: text))
        let big = try await waitForConsole(tab, since: errors.next) { $0.entries.contains { $0.text.hasPrefix("big 149 ") } }
        let all2 = try await agentDriver.console(id(tab), since: nil)
        let bytes = all2.entries.reduce(0) { $0 + $1.text.utf8.count }
        XCTAssertLessThanOrEqual(bytes, 64 * 1024)
        XCTAssertLessThan(all2.entries.count, 200, "the byte cap drops the oldest entries")
        XCTAssertGreaterThan(all2.dropped, 0)
        XCTAssertFalse(big.entries.isEmpty)
        XCTAssertTrue(all2.entries.allSatisfy { $0.text.count <= 1_000 }, "entries are capped in length")

        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Fetch\"", in: text))
        var network = try await agentDriver.network(id(tab), since: nil)
        let seen = await waitUntilAsync(timeout: 4) {
            network = (try? await self.agentDriver.network(self.id(tab), since: nil)) ?? network
            return network.entries.contains { $0.text.contains("/agent/act-data.json") }
        }
        XCTAssertTrue(seen, "resource timing shows the fetch: \(network.entries.map(\.text))")
        let fetch = try XCTUnwrap(network.entries.first { $0.text.contains("act-data.json") })
        XCTAssertEqual(fetch.kind, "fetch")
        XCTAssertTrue(fetch.text.contains("ms"), fetch.text)
    }

    private func waitForConsole(_ tab: WebKitTab, since: Int? = nil, timeout: TimeInterval = 4,
                                until condition: (AgentLogPage) -> Bool) async throws -> AgentLogPage {
        var page = try await agentDriver.console(id(tab), since: since)
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(page), Date() < deadline {
            try await Task.sleep(for: .milliseconds(30))
            page = try await agentDriver.console(id(tab), since: since)
        }
        XCTAssertTrue(condition(page), "console never showed it: \(page.entries.map(\.text).suffix(5))")
        return page
    }

    /// Nothing is captured in a tab that isn't under agent control, and the capture is gone after detach: the console
    /// functions are the browser's own again, a new document gets no script, and the data is dropped.
    func testNothingCapturedInPlainTabsAndCaptureEndsOnDetach() async throws {
        // A plain tab: no wrapper, no driver state.
        let plainOpened = try await openTabAndWait(fixtureURL("/agent/act-dev"))
        let plain = try XCTUnwrap(plainOpened as? WebKitTab)
        let v34 = try await pageString("String(console.log).includes('native code') ? 'native' : 'wrapped'", in: plain)
        XCTAssertEqual(v34, "native")
        do {
            _ = try await agentDriver.console(id(plain), since: nil)
            XCTFail("a tab the agent doesn't control has no developer data")
        } catch let error as AgentError {
            XCTAssertEqual(error.code, .notAllowed)
        }
        XCTAssertNil(agentDriver.state(of: plain))

        let tab = try await openActTab("/agent/act-dev", title: "Act Dev")
        let v35 = try await pageString("String(console.log).includes('native code') ? 'native' : 'wrapped'", in: tab)
        XCTAssertEqual(v35, "wrapped")
        _ = try await pageValue("console.log('before detach'); 0", in: tab)
        _ = try await waitForConsole(tab) { $0.entries.contains { $0.text == "before detach" } }

        await agentDriver.detach(id(tab))
        XCTAssertNil(agentDriver.state(of: tab), "the data went with the attachment")
        let v36 = try await pageString("String(console.log).includes('native code') ? 'native' : 'wrapped'", in: tab)
        XCTAssertEqual(v36, "native",
                       "the current document's capture is disarmed")
        tab.load(fixtureURL("/agent/act-dev"))
        _ = await waitForLoad(of: tab, title: "Act Dev")
        let v37 = try await pageString("String(console.log).includes('native code') ? 'native' : 'wrapped'", in: tab)
        XCTAssertEqual(v37, "native",
                       "a new document gets no capture script")
        let afterwards = try await agentDriver.console(id(tab), since: nil)  // attaches again: an empty ring
        XCTAssertTrue(afterwards.entries.isEmpty)
    }

    // MARK: Input is the driver's, not the user's

    func testDriverEventsAreNotUserInput() async throws {
        var presses = 0
        AgentInputHooks.userInput = { _, _ in presses += 1 }
        defer { AgentInputHooks.userInput = nil }
        let tab = try await openActTab("/agent/act-form", title: "Act Form")
        let text = try await overview(tab)
        let name = try actRef("textbox \"Name\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: name)
        _ = try await agentDriver.type(id(tab), ref: name, text: "hands off", submit: false)
        _ = try await agentDriver.key(id(tab), "Escape")
        _ = try await agentDriver.key(id(tab), "Tab")
        XCTAssertEqual(presses, 0, "the driver's own events don't pause the agent")
        // Control: the same kind of event from outside the driver is the user's.
        let webView = try XCTUnwrap(tab.webView)
        clickDirectly(webView)
        XCTAssertEqual(presses, 1)
    }

    private func clickDirectly(_ webView: WKWebView) {
        driver.clickDirectly(webView, at: webView.convert(NSPoint(x: 5, y: 5), to: nil))
    }

    // MARK: Metrics

    func testActionMetrics() async throws {
        let tab = try await openActTab()
        let text = try await overview(tab)
        let count = try actRef("button \"Count\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: count)  // warm up
        var handler: [Double] = [], total: [Double] = []
        for _ in 0..<25 {
            let started = Date().timeIntervalSince1970 * 1000
            let reply = try await agentDriver.click(id(tab), ref: count)
            let at = Double(try await pageString("window.__lastClickAt", in: tab)) ?? 0
            handler.append(at - started)
            total.append(Double(reply.elapsedMilliseconds))
        }
        func percentile(_ values: [Double], _ p: Double) -> Double {
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
        }
        print("AGENT-METRIC click-to-handler p50=\(Int(percentile(handler, 0.5))) ms p95=\(Int(percentile(handler, 0.95))) ms (25 clicks, includes the probe)")
        print("AGENT-METRIC action+settle+diff p50=\(Int(percentile(total, 0.5))) ms p95=\(Int(percentile(total, 0.95))) ms")
        XCTAssertLessThan(percentile(total, 0.5), 400, "a click, its settle and its diff")

        // Speculative snapshot: the next overview read answers from the one the last reply computed.
        _ = try await agentDriver.click(id(tab), ref: count)
        _ = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertTrue(agentDriver.lastReadWasSpeculative, "the page hasn't changed since the reply")
        let speculative = agentDriver.lastReadMilliseconds
        _ = try await pageValue("document.body.appendChild(document.createElement('p')).textContent = 'changed'; 0", in: tab)
        _ = try await agentDriver.read(id(tab), mode: .overview, ref: nil)
        XCTAssertFalse(agentDriver.lastReadWasSpeculative, "a change invalidates it")
        let cold = agentDriver.lastReadMilliseconds
        print("AGENT-METRIC speculative read=\(String(format: "%.1f", speculative)) ms cold read=\(String(format: "%.1f", cold)) ms")
    }
}
