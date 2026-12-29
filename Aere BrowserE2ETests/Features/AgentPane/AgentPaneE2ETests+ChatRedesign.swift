@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Chat redesign, "Notebook") The redesigned chat in a real browser window with real clicks: answers drawn as
/// Markdown, the tool trail, the working mark, the empty state, the composer's + menu (files, a page screenshot, page
/// context), pasted pictures, and the model and options menus for EVERY agent kind.
extension AgentPaneE2ETests {
    // MARK: Helpers

    /// Every agent kind, available, with `options` (and pictures where asked).
    private func paneEveryAgent(_ rig: PaneRig, options: [AgentChatConfigOption] = FakePaneChatClient.sampleOptions,
                                images: Set<AgentPaneAgentKind> = []) {
        rig.launcher.choiceList = AgentPaneAgentKind.allCases.map { kind in
            AgentPaneAgentChoice(kind: kind, displayName: "Agent \(kind.rawValue)", isAvailable: true, unavailableReason: nil, models: [])
        }
        for kind in AgentPaneAgentKind.allCases { rig.launcher.optionsByKind[kind] = options }
        rig.launcher.imagesByKind = images
        // These tests pick modes themselves; the Settings default (Auto) has its own test.
        AgentPanePermissionDefault.current = .agentDefault
        for kind in AgentPaneAgentKind.allCases {
            AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.usualKey(kind))
            for option in options { AereSettings.shared.defaults.removeObject(forKey: AgentPaneChat.rememberedKey(kind, option.id)) }
        }
        addTeardownBlock {
            MainActor.assumeIsolated {
                for kind in AgentPaneAgentKind.allCases {
                    AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.usualKey(kind))
                    for option in options { AereSettings.shared.defaults.removeObject(forKey: AgentPaneChat.rememberedKey(kind, option.id)) }
                }
                AgentPaneController.testFilePanelResult = nil
                AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.key)
            }
        }
    }

    /// Opens the pane and starts a chat with `kind` by real clicks.
    private func paneStart(_ kind: AgentPaneAgentKind, rig: PaneRig, controller: BrowserWindowController,
                           window: NSWindow) async throws -> FakePaneChatClient {
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        let pane = try paneView(controller)
        if controller.agentPaneController.chat != nil {
            paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        }
        try await panePickAgent(kind, window: window)
        let ready = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, "\(kind.rawValue) started")
        return try XCTUnwrap(rig.launcher.clients.last)
    }

    private func paneLastAgentRow(_ pane: AgentPaneView) -> AgentPaneAgentRow? {
        pane.transcript.rows.last { $0 is AgentPaneAgentRow } as? AgentPaneAgentRow
    }

    // MARK: Markdown

    func testPaneAnswersAreDrawnAsMarkdown() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        try await paneSend("[markdown]", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        window.layoutIfNeeded()
        // The transcript takes streamed text in batches: wait for the last one to land (a lost tail still fails).
        _ = await waitUntil(timeout: 3) { self.paneLastAgentRow(pane)?.text == FakePaneChatClient.sampleMarkdown }
        window.layoutIfNeeded()
        let row = try XCTUnwrap(paneLastAgentRow(pane))
        XCTAssertEqual(row.text, FakePaneChatClient.sampleMarkdown, "the row keeps the answer as sent")
        let views = row.markdown.blockViews
        XCTAssertTrue(views.contains { $0 is AgentPaneCodeBlockView }, "a code block")
        XCTAssertTrue(views.contains { $0 is AgentPaneTableBlockView }, "a table")
        XCTAssertTrue(views.contains { $0 is AgentPaneRuleView }, "a rule")
        let drawn = row.markdown.renderedText
        for shown in ["Release notes", "bold", "italic", "inline code", "link", "first item", "nested item", "A quoted line.",
                      "let answer = 42"] {
            XCTAssertTrue(drawn.contains(shown), "\(shown) is drawn: \(drawn)")
        }
        for raw in ["**bold**", "# Release", "*italic*", "`inline code`", "](https://", "```"] {
            XCTAssertFalse(drawn.contains(raw), "\(raw) is not drawn literally")
        }
        XCTAssertGreaterThan(row.frame.height, 200, "the blocks take their room")

        // Copy puts the code on the pasteboard.
        let code = try XCTUnwrap(views.first { $0 is AgentPaneCodeBlockView } as? AgentPaneCodeBlockView)
        // A private pasteboard: tests running alongside (the password list's) watch the real clipboard.
        let board = NSPasteboard(name: NSPasteboard.Name("aere.test.copy.\(UUID().uuidString)"))
        let earlier = AgentPaneCodeBlockView.pasteboard
        AgentPaneCodeBlockView.pasteboard = board
        defer {
            AgentPaneCodeBlockView.pasteboard = earlier
            board.releaseGlobally()
        }
        paneClick(code.copyButton, in: window)
        XCTAssertEqual(board.string(forType: .string), "let answer = 42 // the answer\nprint(\"hi\")")

        // A link opens in a new tab.
        let text = try XCTUnwrap(views.first { $0 is AgentPaneTextBlockView } as? AgentPaneTextBlockView)
        let tabsBefore = controller.tabs.count
        _ = text.delegate?.textView?(text, clickedOnLink: URL(string: "https://example.com/docs")!, at: 0)
        XCTAssertEqual(controller.agentPaneController.openedLinks, 1)
        _ = await waitUntil(timeout: 2) { controller.tabs.count == tabsBefore + 1 }
        XCTAssertEqual(controller.tabs.count, tabsBefore + 1, "the link opened a tab")
        // Only web and mail links open.
        controller.agentPaneController.openLink(URL(string: "file:///etc/passwd")!)
        controller.agentPaneController.openLink(URL(string: "javascript:alert(1)")!)
        XCTAssertEqual(controller.agentPaneController.openedLinks, 1)
        await paneSnapshot(window, "agent-pane-markdown-light")
        window.appearance = NSAppearance(named: .darkAqua)
        window.layoutIfNeeded()
        await paneSnapshot(window, "agent-pane-markdown-dark")
        window.appearance = nil
    }

    func testPaneStreamingMarkdownKeepsEarlierBlocks() async throws {
        let rig = paneRig()
        rig.launcher.chunkDelay = 0.02
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        try await paneSend("[markdown]", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let row = try XCTUnwrap(paneLastAgentRow(pane))
        // Each kind of block was made a few times at most while 40 chunks streamed in (not once per chunk).
        XCTAssertLessThan(row.markdown.viewsMade, 20, "streaming updates blocks in place: \(row.markdown.viewsMade) views made")
    }

    /// (Perf) Code streaming into a code block is coloured again from the old text's last line only; the result is the
    /// same as colouring the whole block, character by character (colour under the Aqua look, font).
    func testPaneStreamedCodeColoursEqualAFreshColouring() {
        let code = """
        import Foundation // a comment with "quotes"
        let name = "a \\"quoted\\" string" + 'x' + `tick`
        let path = "continues \\
        on the next line" // after a backslash
        func answer() -> Int { return 42 } # not a comment in swift
        var s = "unterminated
        for i in 0..<10 { print(i, "\\\\") }\\
        -- sql comment? no
        """
        func keys(_ text: NSAttributedString) -> [String] {
            var out: [String] = []
            let aqua = NSAppearance(named: .aqua)
            for index in 0..<text.length {
                var color = "-"
                if let value = text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor {
                    aqua?.performAsCurrentDrawingAppearance {
                        if let rgb = value.usingColorSpace(.sRGB) {
                            color = "\(rgb.redComponent) \(rgb.greenComponent) \(rgb.blueComponent) \(rgb.alphaComponent)"
                        }
                    }
                }
                let font = (text.attribute(.font, at: index, effectiveRange: nil) as? NSFont).map { "\($0.fontName) \($0.pointSize)" } ?? "-"
                out.append(color + " | " + font)
            }
            return out
        }
        for language in ["swift", "python", "sql"] {
            var old = ""
            var index = code.startIndex
            while index < code.endIndex {
                index = code.index(index, offsetBy: 5, limitedBy: code.endIndex) ?? code.endIndex
                let new = String(code[..<index])
                guard let restart = AgentPaneSyntax.restartOffset(old: old, new: new) else {
                    return XCTFail("a streamed block restarts colouring (\(language), \(new.count) characters)")
                }
                let composed = NSMutableAttributedString(attributedString: AgentPaneSyntax.highlight(old, language: language))
                composed.replaceCharacters(in: NSRange(location: restart, length: composed.length - restart),
                                           with: AgentPaneSyntax.highlight((new as NSString).substring(from: restart), language: language))
                let fresh = AgentPaneSyntax.highlight(new, language: language)
                XCTAssertEqual(composed.string, fresh.string)
                XCTAssertEqual(keys(composed), keys(fresh), "same colours (\(language), \(new.count) characters)")
                old = new
            }
        }
        XCTAssertNil(AgentPaneSyntax.restartOffset(old: "let a = 1", new: "let b = 1"), "another text is coloured whole")
        XCTAssertNil(AgentPaneSyntax.restartOffset(old: "", new: String(repeating: "x", count: AgentPaneSyntax.maxColouredLength + 1)),
                     "a block past the colouring limit is drawn whole")
    }

    /// (Perf) A streamed answer's text views are edited from the first changed block on, never rebuilt whole; after every
    /// chunk each text view holds exactly what a fresh render of the same text holds (characters, fonts, paragraph
    /// styles, links, strikethrough).
    func testPaneStreamedMarkdownTextEqualsAFreshRender() {
        let text = FakePaneChatClient.sampleMarkdown + "\n\nA closing paragraph with **more** text.\n\n## Then a heading\n\nAnd the end."
        let streamed = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 320, height: 10))
        let keys: [NSAttributedString.Key] = [.font, .paragraphStyle, .link, .strikethroughStyle]
        func sameRuns(_ left: NSAttributedString, _ right: NSAttributedString) -> Bool {
            for key in keys {
                var one: [(NSRange, NSObject?)] = []
                var other: [(NSRange, NSObject?)] = []
                left.enumerateAttribute(key, in: NSRange(location: 0, length: left.length)) { value, range, _ in
                    one.append((range, value as? NSObject))
                }
                right.enumerateAttribute(key, in: NSRange(location: 0, length: right.length)) { value, range, _ in
                    other.append((range, value as? NSObject))
                }
                guard one.count == other.count else { return false }
                for (a, b) in zip(one, other) {
                    guard NSEqualRanges(a.0, b.0) else { return false }
                    if let x = a.1, let y = b.1 { if !x.isEqual(y) { return false } } else if (a.1 == nil) != (b.1 == nil) { return false }
                }
            }
            return true
        }
        var index = text.startIndex
        while index < text.endIndex {
            index = text.index(index, offsetBy: 7, limitedBy: text.endIndex) ?? text.endIndex
            let prefix = String(text[..<index])
            streamed.show(prefix)
            _ = streamed.height(forWidth: 320)
            let fresh = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 320, height: 10))
            fresh.show(prefix)
            let a = streamed.blockViews.compactMap { $0 as? AgentPaneTextBlockView }
            let b = fresh.blockViews.compactMap { $0 as? AgentPaneTextBlockView }
            XCTAssertEqual(a.count, b.count, "same text blocks after \(prefix.count) characters")
            for (one, other) in zip(a, b) {
                XCTAssertEqual(one.string, other.string, "same characters after \(prefix.count) characters")
                guard let left = one.textStorage, let right = other.textStorage else { return XCTFail("no text storage") }
                XCTAssertTrue(sameRuns(left, right), "same attributes after \(prefix.count) characters")
                XCTAssertEqual(one.height(forWidth: 320), other.height(forWidth: 320), "same height after \(prefix.count) characters")
            }
        }
    }

    // MARK: Empty state, working mark, tool trail

    func testPaneNewChatBoxAndWorkingMarkFollowsTheTurn() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        // A web page in this tab, so "with this tab" has a page to send (a blank tab is skipped as "not a web page").
        let page = try await openTabAndWait(fixtureURL("/pane/page"))
        controller.selectTab(id: page.id)
        _ = await waitUntil(timeout: 3) { controller.selectedTabID == page.id }
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        window.layoutIfNeeded()
        XCTAssertFalse(pane.empty.isHidden, "a new chat shows its empty state")
        XCTAssertTrue(pane.transcript.isHidden)
        XCTAssertEqual(pane.empty.title.stringValue, "What should we work on?")
        await paneSnapshot(window, "agent-pane-empty-light")

        client.chunkDelay = 0.05
        try await paneSend("Summarize this page", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { client.prompts.count == 1 }
        guard case .text(let first)? = client.prompts.first?.first else { return XCTFail("no prompt") }
        XCTAssertEqual(first, "Summarize this page")
        XCTAssertEqual(client.prompts.first?.count, 1, "just the message: the agent looks at the page itself")
        window.layoutIfNeeded()
        XCTAssertTrue(pane.empty.isHidden)
        XCTAssertFalse(pane.transcript.isHidden)
        _ = await paneWaitTurn(controller)

        // [slow] streams until stopped: the working mark shows what it does, then goes.
        try await paneSend("[slow]", controller: controller, window: window)
        let working = await waitUntil(timeout: 3) { self.paneWorkingPhrase(pane) == "writing" }
        XCTAssertTrue(working, "the working mark says what the agent does: \(String(describing: paneWorkingPhrase(pane)))")
        XCTAssertFalse(pane.stopButton.isHidden)
        XCTAssertTrue(pane.sendButton.isHidden)
        if !AereTheme.reduceMotion { XCTAssertTrue(pane.transcript.working.isAnimating, "the mark moves") }
        await paneSnapshot(window, "agent-pane-working-light")
        paneClick(pane.stopButton, in: window)
        _ = await paneWaitTurn(controller)
        window.layoutIfNeeded()
        XCTAssertNil(paneWorkingPhrase(pane), "gone after the turn")
        XCTAssertFalse(pane.transcript.working.isAnimating, "and nothing animates")
        XCTAssertTrue(pane.stopButton.isHidden)
    }

    /// (2026-12-27, docs/features/agent-step-line.md) What Sanskar asked for: "a one liner that updates showing what tools are happening
    /// instead of listing".
    func testPaneSaysTheStepsInOneLineAndOpensThemOnAPress() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller), working = pane.transcript.working
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("[step]", controller: controller, window: window)
        let named = await waitUntil(timeout: 5) { working.words.hasSuffix("“ink trails”") }
        XCTAssertTrue(named, working.words)
        window.layoutIfNeeded()
        let entry = try XCTUnwrap(chat.entries.last { if case .activity = $0.kind { true } else { false } })
        let row = try XCTUnwrap(pane.transcript.activityRow(entry.id))
        XCTAssertIdentical(pane.transcript.liveRow, row)
        XCTAssertEqual(row.frame.height, 0, "no list and no second line above it")
        await paneSnapshot(window, "agent-pane-step-line-light")

        paneClick(try paneFind("aere.agentPane.working.steps", in: window), in: window)
        window.layoutIfNeeded()
        XCTAssertTrue(row.isExpanded)
        XCTAssertEqual(row.steps.count, 2)
        XCTAssertGreaterThan(row.frame.height, 40)
        XCTAssertGreaterThanOrEqual(working.frame.minY, row.frame.maxY, "the steps open above the line")
        await paneSnapshot(window, "agent-pane-step-line-open-light")

        paneClick(pane.stopButton, in: window)
        _ = await paneWaitTurn(controller)
        chat.flush()
        window.layoutIfNeeded()
        XCTAssertTrue(working.isHidden)
        XCTAssertNil(pane.transcript.liveRow)
        let over = try XCTUnwrap(pane.transcript.activityRow(entry.id))
        XCTAssertTrue(over.isExpanded, "what the person opened stays open")
        XCTAssertEqual(over.toggle.accessibilityValue() as? String, "expanded")
        guard case .activity(let activity)? = chat.entries.first(where: { $0.id == entry.id })?.kind else { return XCTFail("no steps") }
        XCTAssertEqual(activity.tools.last.map { AgentPaneToolText.line(for: $0) }, "Stopped searching the web for “ink trails”")
        XCTAssertFalse(activity.summary.contains("failed"), activity.summary)
    }

    func testPaneToolTrailStepsOpenToTheirDiffs() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("[diff]", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        chat.flush()  // the rows follow the chat a moment later: without this, about 1 run in 10 read the step half done
        window.layoutIfNeeded()
        let entry = try XCTUnwrap(chat.entries.first { if case .activity = $0.kind { true } else { false } })
        guard case .activity(let activity) = entry.kind else { return XCTFail() }
        XCTAssertEqual(activity.tools.first?.diffs.count, 1, "the diff merged into its call")
        XCTAssertEqual(activity.tools.first?.paths, ["/tmp/project/main.swift"])
        let row = try XCTUnwrap(pane.transcript.activityRow(entry.id))
        if row.toggle.accessibilityValue() as? String == "collapsed" {
            paneClick(try paneFind("aere.agentPane.activity.\(entry.id)", in: window), in: window)
        }
        XCTAssertEqual(row.toggle.accessibilityValue() as? String, "expanded")
        window.layoutIfNeeded()
        let header = try paneFind("aere.agentPane.tool.\(entry.id).0", in: window)
        paneClick(header, in: window)
        let step = try XCTUnwrap(header.superview as? AgentPaneToolStepView)
        XCTAssertTrue(step.isExpanded)
        XCTAssertTrue(step.bodyText.contains("- let a = 1"), step.bodyText)
        XCTAssertTrue(step.bodyText.contains("+ let a = 2"), step.bodyText)
        let failed = try paneFind("aere.agentPane.tool.\(entry.id).1", in: window)
        paneClick(failed, in: window)
        let failedStep = try XCTUnwrap(failed.superview as? AgentPaneToolStepView)
        XCTAssertTrue(failedStep.bodyText.contains("error: boom"), failedStep.bodyText)
        // Rows made again for the same chat (a trim, the pane shown afresh) keep what the person opened.
        pane.transcript.reload(chat.entries, chat: ObjectIdentifier(chat))
        window.layoutIfNeeded()
        let remade = try XCTUnwrap(pane.transcript.activityRow(entry.id))
        XCTAssertFalse(remade === row, "a new row")
        XCTAssertEqual(remade.toggle.accessibilityValue() as? String, "expanded", "the trail stays open")
        let reopened = try XCTUnwrap(try paneFind("aere.agentPane.tool.\(entry.id).0", in: window).superview as? AgentPaneToolStepView)
        XCTAssertTrue(reopened.isExpanded, "and so does the step")
        await paneSnapshot(window, "agent-pane-tool-trail-light")
        XCTAssertEqual(pane.transcript.activityRow(entry.id)?.toggle.accessibilityValue() as? String, "expanded",
                       "still open after the snapshot")
    }

    // MARK: Composer: files, paste, selection

    func testPaneComposerAttachesFilesAndPastedPictures() async throws {
        let rig = paneRig()
        paneEveryAgent(rig, images: [.claude])
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let client = try await paneStart(.claude, rig: rig, controller: controller, window: window)
        let pane = try paneView(controller)
        let scratch = try makeScratch()
        let png = scratch.folder.appendingPathComponent("photo.png")
        try Self.tinyPNG(side: 32).write(to: png)
        let pdf = scratch.folder.appendingPathComponent("report.pdf")
        try Data("%PDF-1.4 fake".utf8).write(to: pdf)

        // + ▸ Photos and files…
        let menu = try paneOpenMenu("add", in: window)
        XCTAssertNotNil(menu.row("aere.agentPane.add.files"))
        XCTAssertNil(menu.row("aere.agentPane.add.screenshot"), "no screenshot: the agent looks at the page itself")
        XCTAssertNil(menu.row("aere.agentPane.chip.page"), "no This page toggle")
        await paneSnapshot(window, "agent-pane-add-menu-light")
        AgentPaneController.testFilePanelResult = [png, pdf]
        paneClick(try XCTUnwrap(menu.row("aere.agentPane.add.files")), in: window)
        window.layoutIfNeeded()
        XCTAssertNil(pane.popUpMenu, "an action closes the menu")
        XCTAssertEqual(pane.composerCard.fileChips.map(\.attachment.name), ["photo.png", "report.pdf"])
        XCTAssertNotNil(pane.composerCard.fileChips.first?.attachment.thumbnail, "a picture shows as a thumbnail")
        let copied = try XCTUnwrap(pane.composerCard.fileChips.first?.attachment.fileURL)
        XCTAssertNotEqual(copied, png, "Aere sends its own copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))
        let mode = try FileManager.default.attributesOfItem(atPath: copied.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600, "only the person can read the copy")

        // × on a chip removes it.
        paneClick(try paneFind("aere.agentPane.file.1.remove", in: window), in: window)
        window.layoutIfNeeded()
        XCTAssertEqual(pane.composerCard.fileChips.map(\.attachment.name), ["photo.png"])

        // ⌘V of a picture attaches it; ⌘V of text still pastes text.
        // A private pasteboard: tests running alongside (the password list's) watch the real clipboard.
        let board = NSPasteboard(name: NSPasteboard.Name("aere.test.paste.\(UUID().uuidString)"))
        pane.composer.pasteboardOverride = board
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Self.tinyPNG(side: 16), forType: .png)
        window.makeFirstResponder(pane.composer)
        pane.composer.paste(nil)
        XCTAssertEqual(pane.composerCard.fileChips.count, 2, "the pasted picture attached")
        XCTAssertEqual(pane.composerCard.fileChips.last?.attachment.name, "Pasted image.png")
        board.clearContents()
        board.setString("plain words", forType: .string)
        pane.composer.paste(nil)
        XCTAssertEqual(pane.composer.string, "plain words")
        XCTAssertEqual(pane.composerCard.fileChips.count, 2)
        pane.composer.string = ""

        // (2026-12-17, Sanskar's bug) ⌘V through the real Edit menu: a screenshot alone on the clipboard used to leave
        // Paste off, so nothing happened. Now it attaches. (The remove × takes it off again.)
        board.clearContents()
        board.setData(Self.tinyPNG(side: 12), forType: .png)
        let commandV = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                      context: nil, characters: "v", charactersIgnoringModifiers: "v",
                                                      isARepeat: false, keyCode: 9))
        window.makeFirstResponder(pane.composer)
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        XCTAssertTrue(pane.composer.validateMenuItem(pasteItem), "Edit ▸ Paste is on for a picture alone")
        if let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty, window.isKeyWindow {
            XCTAssertTrue(mainMenu.performKeyEquivalent(with: commandV), "⌘V goes through the real Edit menu")
        } else {
            pane.composer.paste(nil)  // (a test host with no main menu or key window: the same paste, called directly)
        }
        XCTAssertEqual(pane.composerCard.fileChips.count, 3, "⌘V of a screenshot attached it")
        window.layoutIfNeeded()
        paneClick(try paneFind("aere.agentPane.file.2.remove", in: window), in: window)
        window.layoutIfNeeded()
        XCTAssertEqual(pane.composerCard.fileChips.count, 2)

        // (2026-12-17) Long pasted text (a terminal's output) folds into a "Pasted text · 30 lines" chip, like Claude Code.
        let output = (1...30).map { "FAIL: test_number_\($0) (tests.PortalTest)" }.joined(separator: "\n")
        board.clearContents()
        board.setString(output, forType: .string)
        pane.composer.paste(nil)
        XCTAssertEqual(pane.composer.string, "", "the box doesn't fill with it")
        XCTAssertEqual(pane.composerCard.fileChips.count, 3)
        let pastedChip = try XCTUnwrap(pane.composerCard.fileChips.last)
        XCTAssertTrue(pastedChip.attachment.isPastedText)
        XCTAssertEqual(pastedChip.attachment.chipTitle, "Pasted text")
        XCTAssertTrue(pastedChip.attachment.chipDetail.hasPrefix("30 lines"))
        pane.composer.pasteboardOverride = nil
        window.layoutIfNeeded()
        await paneSnapshot(window, "agent-pane-composer-files-light")

        // Sent: pictures as pictures, the copies stay until the chat ends; the pasted words join the message's text.
        try await paneSend("look at these", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let sent = try XCTUnwrap(client.prompts.last)
        let files = sent.compactMap { if case .attachment(let file) = $0 { file } else { nil } }
        XCTAssertEqual(files.count, 2)
        XCTAssertTrue(files.allSatisfy { $0.imageData != nil }, "pictures go with their bytes to an agent that takes them")
        guard case .text(let sentText)? = sent.first else { return XCTFail("the message's text goes first") }
        XCTAssertEqual(sentText, "look at these\n\n" + output, "every pasted word reaches the agent")
        XCTAssertTrue(pane.composerCard.fileChips.isEmpty, "the composer is empty again")
        let userRow = try XCTUnwrap(pane.transcript.rows.last { $0 is AgentPaneUserRow } as? AgentPaneUserRow)
        XCTAssertNotNil(driver.findView(identifier: "aere.agentPane.sentFile.\(userRow.entry.id).0", in: window), "the message shows its files")
        // The long message shows folded in the chat; Show all opens it.
        XCTAssertTrue(userRow.isFolded)
        let foldedHeight = userRow.frame.height
        // A long row sits above the 720 pt test window once the chat scrolls to the answer: bring it on screen first.
        let more = try paneFind("aere.agentPane.message.\(userRow.entry.id).more", in: window)
        more.scrollToVisible(more.bounds)
        window.layoutIfNeeded()
        paneClick(more, in: window)
        window.layoutIfNeeded()
        XCTAssertFalse(userRow.isFolded)
        XCTAssertGreaterThan(userRow.frame.height, foldedHeight + 100)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))
        // New Chat keeps a chat that was talked in (Project Spaces, step 1); closing the chat itself ends it.
        paneCloseChat(controller)
        _ = await waitUntil(timeout: 2) { !FileManager.default.fileExists(atPath: copied.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copied.path), "the chat's copies go with it")
    }

    func testPaneDroppedFilesAttachAndLimitsHold() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let scratch = try makeScratch()
        var urls: [URL] = []
        for i in 0..<(AgentPaneAttachmentStore.maxFiles + 2) {
            let url = scratch.folder.appendingPathComponent("note \(i).txt")
            try Data("note \(i)".utf8).write(to: url)
            urls.append(url)
        }
        // A drop hands the pane a pasteboard of file URLs (the same path as a real drag).
        let board = NSPasteboard(name: NSPasteboard.Name("aere.test.drop.\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects(Array(urls.prefix(2)) as [NSURL])
        XCTAssertTrue(pane.onDropFiles?(board) ?? false)
        XCTAssertEqual(pane.composerCard.fileChips.count, 2)
        // Folders and too many files are refused with a notice, never silently.
        controller.agentPaneController.attach(urls: [scratch.folder])
        XCTAssertEqual(pane.composerCard.fileChips.count, 2, "a folder isn't a file")
        controller.agentPaneController.attach(urls: Array(urls.dropFirst(2)))
        XCTAssertEqual(pane.composerCard.fileChips.count, AgentPaneAttachmentStore.maxFiles)
        board.releaseGlobally()
    }

    func testPaneSendsNoContextUnlessASelectionIsPicked() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let client = try await paneStart(.claude, rig: rig, controller: controller, window: window)
        let pane = try paneView(controller)
        XCTAssertTrue(pane.composerCard.tokens.isEmpty, "nothing rides along by default: the agent asks for what it needs")
        try paneOpenMenu("add", in: window)
        // The add menu is only Files · Photos; the selection comes from the page's selection popup.
        for tile in ["files", "photos"] { XCTAssertNotNil(driver.findView(identifier: "aere.agentPane.add.\(tile)", in: window)) }
        for gone in ["add.screenshot", "chip.page", "chip.tabs", "chip.history", "chip.selection"] {
            XCTAssertNil(driver.findView(identifier: "aere.agentPane.\(gone)", in: window), gone)
        }
        // Esc closes the menu (and doesn't stop anything).
        XCTAssertTrue(controller.agentPaneController.handleEscape())
        XCTAssertNil(pane.popUpMenu)

        // A plain message goes as the person typed it.
        try await paneSend("hello there", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let plain = try XCTUnwrap(client.prompts.last)
        let plainText = String(describing: plain)
        XCTAssertFalse(plainText.contains("<page"), "no page text is spoonfed")
        XCTAssertFalse(plainText.contains("Open tabs"), "no tab list is spoonfed")

        // A picked selection shows as a token, goes once, and × drops it.
        controller.agentPaneController.attachSelection("picked words", url: "https://example.com/a", title: "A")
        window.layoutIfNeeded()
        XCTAssertEqual(pane.composerCard.tokens.map(\.kind), [.selection])
        paneClick(try paneFind("aere.agentPane.token.selection.remove", in: window), in: window)
        XCTAssertTrue(pane.composerCard.tokens.isEmpty)
        controller.agentPaneController.attachSelection("picked words", url: "https://example.com/a", title: "A")
        try await paneSend("what about this", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let withSelection = try XCTUnwrap(client.prompts.last)
        let selText = String(describing: withSelection)
        XCTAssertTrue(selText.contains("picked words"), "the picked selection went with the message")
        XCTAssertTrue(pane.composerCard.tokens.isEmpty, "a selection goes once")

        // A click outside closes an open menu.
        try paneOpenMenu("add", in: window)
        paneClick(pane.transcript, in: window)
        XCTAssertNil(pane.popUpMenu)
    }

    // MARK: Model and options, every agent

    func testPaneModelAndOptionsMenusWorkForEveryAgent() async throws {
        let rig = paneRig()
        paneEveryAgent(rig)
        let (controller, window) = try paneWindow()
        for kind in AgentPaneAgentKind.allCases {
            let client = try await paneStart(kind, rig: rig, controller: controller, window: window)
            let pane = try paneView(controller)
            let card = pane.composerCard
            _ = await waitUntil(timeout: 2) { !card.modelButton.isHidden }
            XCTAssertFalse(card.modelButton.isHidden, "\(kind.rawValue): the model pill shows")
            XCTAssertEqual(card.modelButton.title, "Sonnet 4.5", "\(kind.rawValue): the name without its note")
            XCTAssertEqual(card.permissionButton.title, "Ask first", "\(kind.rawValue): the permission pill")
            XCTAssertEqual(card.optionsButton.title, "Think: medium")

            let models = try paneOpenMenu("model", in: window)
            XCTAssertEqual(models.rows.filter { $0.item.kind == .choice }.map(\.item.title),
                           ["Opus 4.5", "Sonnet 4.5 (recommended)", "Haiku 4.5"])
            XCTAssertEqual(models.rows.filter { $0.item.kind == .heading }.map(\.item.title), ["Model", "Claude", "Other"])
            XCTAssertEqual(models.row("aere.agentPane.option.model.1")?.accessibilityValue() as? String, "on")
            if kind == .claude { await paneSnapshot(window, "agent-pane-model-menu-light") }
            paneClick(try paneFind("aere.agentPane.option.model.0", in: window), in: window)
            _ = await waitUntil(timeout: 2) { card.modelButton.title == "Opus 4.5" }
            XCTAssertEqual(client.optionChanges.last?.id, "model")
            XCTAssertEqual(client.optionChanges.last?.value, "opus")
            XCTAssertEqual(card.modelButton.title, "Opus 4.5", "\(kind.rawValue): the pill follows")
            XCTAssertNil(pane.popUpMenu, "a choice closes the menu")

            try paneOpenMenu("options", in: window)
            paneClick(try paneFind("aere.agentPane.option.thought.2", in: window), in: window)
            _ = await waitUntil(timeout: 2) { card.optionsButton.title == "Think: high" }
            XCTAssertEqual(card.optionsButton.title, "Think: high")
            XCTAssertEqual(AereSettings.shared.defaults.string(forKey: AgentPaneChat.rememberedKey(kind, "model")), "opus",
                           "remembered for this agent")

            // The next chat with the same agent starts with the person's picks.
            let next = try await paneStart(kind, rig: rig, controller: controller, window: window)
            _ = await waitUntil(timeout: 3) { next.optionChanges.count == 2 }
            XCTAssertEqual(Set(next.optionChanges.map { "\($0.id)=\($0.value)" }), ["model=opus", "thought=high"])
            _ = await waitUntil(timeout: 2) { card.modelButton.title == "Opus 4.5" }
            XCTAssertEqual(card.modelButton.title, "Opus 4.5")
        }
    }

    func testPaneAgentsWithoutSettingsShowNoPillsAndFailuresSayWhy() async throws {
        let rig = paneRig()
        paneEveryAgent(rig, options: [])
        let (controller, window) = try paneWindow()
        for kind in AgentPaneAgentKind.allCases {
            _ = try await paneStart(kind, rig: rig, controller: controller, window: window)
            let card = try paneView(controller).composerCard
            XCTAssertTrue(card.modelButton.isHidden, "\(kind.rawValue): no picker when the agent offers no models")
            XCTAssertTrue(card.optionsButton.isHidden)
            XCTAssertTrue(card.permissionButton.isHidden, "no permission pill without modes")
            XCTAssertFalse(card.addButton.isHidden, "+ is always there")
            XCTAssertFalse(card.agentButton.isHidden, "so is the agent")
        }
        // A change the agent refuses leaves a notice and the old value.
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions
        let client = try await paneStart(.claude, rig: rig, controller: controller, window: window)
        client.optionError = .protocolError("nope")
        let card = try paneView(controller).composerCard
        _ = await waitUntil(timeout: 2) { !card.modelButton.isHidden }
        try paneOpenMenu("model", in: window)
        paneClick(try paneFind("aere.agentPane.option.model.2", in: window), in: window)
        _ = await waitUntil(timeout: 2) { self.paneTranscriptText(controller).contains("Couldn't change Model") }
        XCTAssertTrue(paneTranscriptText(controller).contains("Couldn't change Model"), paneTranscriptText(controller))
        XCTAssertEqual(card.modelButton.title, "Sonnet 4.5")
        XCTAssertNil(AereSettings.shared.defaults.string(forKey: AgentPaneChat.rememberedKey(.claude, "model")), "a failed pick isn't kept")
    }

    func testPanePicturesDegradeToFileLinksForAgentsThatCantSeeThem() async throws {
        let rig = paneRig()
        paneEveryAgent(rig, options: [], images: [])
        let (controller, window) = try paneWindow()
        let scratch = try makeScratch()
        let png = scratch.folder.appendingPathComponent("photo.png")
        try Self.tinyPNG().write(to: png)
        _ = try await paneStart(.copilot, rig: rig, controller: controller, window: window)
        let menu = try paneOpenMenu("add", in: window)
        XCTAssertNotNil(menu.row("aere.agentPane.add.files")?.item.detail, "the menu says this agent gets a path")
        AgentPaneController.testFilePanelResult = [png]
        paneClick(try XCTUnwrap(menu.row("aere.agentPane.add.files")), in: window)
        try await paneSend("what is this", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        // The chat still sends the file; the client turns it into a link for an agent that can't take pictures
        // (ACPClient against the real process: testACPImagesFallBackToLinksWhenTheAgentCantSeeThem).
        XCTAssertTrue(paneTranscriptText(controller).contains("[attachment photo.png image/png"), paneTranscriptText(controller))
    }

    // MARK: Permission mode

    func testPanePermissionModeStartsInSettingsDefaultAndChangesPerChat() async throws {
        let rig = paneRig()
        paneEveryAgent(rig)
        AgentPanePermissionDefault.current = .auto
        let (controller, window) = try paneWindow()
        for kind in AgentPaneAgentKind.allCases {
            let client = try await paneStart(kind, rig: rig, controller: controller, window: window)
            let card = try paneView(controller).composerCard
            // The sample agent lists Ask first / Plan / Auto edit and no "auto": Auto falls to the closest, Auto edit.
            // The chip shows it at once; the agent takes it a moment later.
            _ = await waitUntil(timeout: 3) { card.permissionButton.title == "Auto edit" && !client.optionChanges.isEmpty }
            XCTAssertEqual(card.permissionButton.title, "Auto edit", "\(kind.rawValue): new chats start in Settings' default")
            XCTAssertEqual(client.optionChanges.map { "\($0.id)=\($0.value)" }, ["mode=acceptEdits"])
            let menu = try paneOpenMenu("permissions", in: window)
            XCTAssertEqual(menu.rows.filter { $0.item.kind == .choice }.map(\.item.title), ["Ask first", "Plan", "Auto edit"],
                           "the agent's own modes, nothing Aere made up")
            if kind == .claude { await paneSnapshot(window, "agent-pane-permissions-menu-light") }
            paneClick(try paneFind("aere.agentPane.option.mode.1", in: window), in: window)
            _ = await waitUntil(timeout: 2) { card.permissionButton.title == "Plan" }
            XCTAssertEqual(card.permissionButton.title, "Plan", "changed for this chat")
            XCTAssertNil(AereSettings.shared.defaults.string(forKey: AgentPaneChat.rememberedKey(kind, "mode")),
                         "a per-chat pick doesn't change what new chats start in")
            XCTAssertNil(AereSettings.shared.defaults.string(forKey: AgentPanePermissionDefault.usualKey(kind)))
            // The menu stays for the button beside the picked mode.
            let isThere = await waitUntil(timeout: 2) { self.driver.findView(identifier: "aere.agentPane.option.mode.1.use", in: window) != nil }
            XCTAssertTrue(isThere)
            try paneView(controller).closeMenu()
        }
        // The button makes it the usual mode of this agent alone.
        _ = try await paneStart(.codex, rig: rig, controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { controller.agentPaneController.chat?.permissionOption?.currentValue == "acceptEdits" }
        _ = try paneOpenMenu("permissions", in: window)
        paneClick(try paneFind("aere.agentPane.option.mode.1", in: window), in: window)
        _ = await waitUntil(timeout: 2) { self.driver.findView(identifier: "aere.agentPane.option.mode.1.use", in: window) != nil }
        paneClick(try paneFind("aere.agentPane.option.mode.1.use", in: window), in: window)
        let isUsual = await waitUntil(timeout: 2) { AereSettings.shared.defaults.string(forKey: AgentPanePermissionDefault.usualKey(.codex)) == "plan" }
        XCTAssertTrue(isUsual)
        XCTAssertNil(AereSettings.shared.defaults.string(forKey: AgentPanePermissionDefault.usualKey(.claude)))
        try paneView(controller).closeMenu()
        let planned = try await paneStart(.codex, rig: rig, controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { !planned.optionChanges.isEmpty }
        XCTAssertEqual(planned.optionChanges.map { "\($0.id)=\($0.value)" }, ["mode=plan"], "its next chat starts in it")
        // An agent with a real Auto mode gets it; the agent's own default leaves it alone.
        var withAuto = FakePaneChatClient.sampleOptions
        withAuto[1].choices.append(.init(value: "auto", name: "Auto"))
        rig.launcher.optionsByKind[.claude] = withAuto
        let auto = try await paneStart(.claude, rig: rig, controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { auto.optionChanges.count == 1 }
        XCTAssertEqual(auto.optionChanges.map { "\($0.id)=\($0.value)" }, ["mode=auto"])
        AgentPanePermissionDefault.current = .agentDefault
        let untouched = try await paneStart(.claude, rig: rig, controller: controller, window: window)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(untouched.optionChanges.isEmpty, "the agent's own default: Aere changes nothing")
        XCTAssertEqual(try paneView(controller).composerCard.permissionButton.title, "Ask first")
    }

    // MARK: Slash commands

    func testPaneSlashListsTheAgentsOwnCommands() async throws {
        let rig = paneRig()
        // The commands come from the agent; Aere has no list of its own.
        rig.launcher.commandsByKind[.claude] = [AgentChatCommand(name: "review", description: "Review the changes"),
                                                AgentChatCommand(name: "compact", description: "Shorten the conversation"),
                                                AgentChatCommand(name: "web", description: "Search the web", hint: "what to search")]
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.commands.count == 3 }
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("/", in: window)
        let menu = try XCTUnwrap(pane.popUpMenu, "typing / lists the commands")
        XCTAssertEqual(menu.name, "commands")
        // (PR 2) Then the commands of Claude Code's terminal that are Aere's controls here.
        let aere = AgentPaneAereCommand.menuCommands(for: .claude, besides: []).map { "/" + $0.name }
        XCTAssertEqual(menu.rows.filter { $0.item.kind == .action }.map(\.item.title), ["/review", "/compact", "/web"] + aere)
        await paneSnapshot(window, "agent-pane-commands-light")
        driver.typeKeys("re", in: window)
        XCTAssertEqual(pane.popUpMenu?.rows.filter { $0.item.kind == .action }.map(\.item.title), ["/review", "/resume", "/rename"])
        paneClick(try paneFind("aere.agentPane.command.review", in: window), in: window)
        XCTAssertEqual(pane.composer.string, "/review ")
        XCTAssertNil(pane.popUpMenu)
        driver.typeKeys("x", in: window)
        XCTAssertNil(pane.popUpMenu, "no list once the command has its argument")
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 3) { client.prompts.count == 1 }
        guard case .text(let sent)? = client.prompts.last?.first else { return XCTFail("nothing sent") }
        XCTAssertEqual(sent, "/review x", "sent as typed, like in the terminal")
    }
}

// MARK: Instant agent switch (2026-12-16)

extension AgentPaneE2ETests {
    /// Switching agents in the chat box shows the agent's model, permission and thinking at once (its list from last
    /// time, with the person's picks), never "Default model" while it starts; the live list takes over without a flip,
    /// and a pick made while it starts goes to the agent once it is ready.
    func testPaneSwitchingAgentsShowsTheirSettingsAtOnce() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneAgentKind.claude, .codex].map { kind in
            AgentPaneAgentChoice(kind: kind, displayName: "Agent \(kind.rawValue)", isAvailable: true, unavailableReason: nil, models: [])
        }
        for kind in [AgentPaneAgentKind.claude, .codex] {
            rig.launcher.optionsByKind[kind] = FakePaneChatClient.sampleOptions
            for option in FakePaneChatClient.sampleOptions {
                AereSettings.shared.defaults.removeObject(forKey: AgentPaneChat.rememberedKey(kind, option.id))
            }
        }
        AgentPanePermissionDefault.current = .agentDefault
        addTeardownBlock {
            MainActor.assumeIsolated {
                for kind in [AgentPaneAgentKind.claude, .codex] {
                    for option in FakePaneChatClient.sampleOptions {
                        AereSettings.shared.defaults.removeObject(forKey: AgentPaneChat.rememberedKey(kind, option.id))
                    }
                }
                AereSettings.shared.defaults.removeObject(forKey: AgentPanePermissionDefault.key)
            }
        }
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let card = try paneView(controller).composerCard
        _ = await waitUntil(timeout: 2) { card.modelButton.title == "Sonnet 4.5" }
        try paneOpenMenu("model", in: window)
        paneClick(try paneFind("aere.agentPane.option.model.0", in: window), in: window)
        _ = await waitUntil(timeout: 2) { card.modelButton.title == "Opus 4.5" }
        try paneOpenMenu("options", in: window)
        paneClick(try paneFind("aere.agentPane.option.thought.2", in: window), in: window)
        _ = await waitUntil(timeout: 2) { card.optionsButton.title == "Think: high" }

        // Codex once, so both agents have listed their settings.
        try await panePickAgent(.codex, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready && card.modelButton.title == "Sonnet 4.5" }
        XCTAssertEqual(card.modelButton.title, "Sonnet 4.5", "Codex has its own picks")

        // From now on an agent is still starting until the test lets it go on (real ones take a second or two).
        rig.launcher.holdsStart = true
        try paneOpenMenu("agent", in: window)
        paneClick(try paneFind("aere.agentPane.agent.claude", in: window), in: window)
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(chat.choice.kind, .claude)
        XCTAssertTrue(chat.phase == .idle || chat.phase == .starting, "still starting: \(chat.phase)")
        XCTAssertTrue(chat.showsRememberedOptions)
        XCTAssertFalse(card.modelButton.isHidden)
        XCTAssertEqual(card.modelButton.title, "Opus 4.5", "the model shows at once, not \"Default model\"")
        XCTAssertEqual(card.permissionButton.title, "Ask first", "the permission chip shows at once")
        XCTAssertEqual(card.optionsButton.title, "Think: high", "thinking shows at once")

        // A pick while it starts shows at once and goes to the agent when it is ready.
        let models = try paneOpenMenu("model", in: window)
        XCTAssertEqual(models.rows.filter { $0.item.kind == .choice }.map(\.item.title),
                       ["Opus 4.5", "Sonnet 4.5 (recommended)", "Haiku 4.5"], "last time's list")
        paneClick(try paneFind("aere.agentPane.option.model.2", in: window), in: window)
        XCTAssertEqual(card.modelButton.title, "Haiku 4.5")
        let spawned = await waitUntil(timeout: 5) { rig.launcher.clients.last?.kind == .claude }
        XCTAssertTrue(spawned, "Claude Code's agent was launched")
        let client = try XCTUnwrap(rig.launcher.clients.last)
        client.releaseStart()
        var titles = Set<String>()
        let settled = await waitUntil(timeout: 5, pollIntervalMilliseconds: 1) {
            titles.insert("\(card.modelButton.title)|\(card.optionsButton.title)|\(card.permissionButton.title)")
            return chat.phase == .ready && client.optionChanges.count == 2 && !chat.showsRememberedOptions
        }
        XCTAssertTrue(settled, "ready: \(chat.phase), changes \(client.optionChanges)")
        XCTAssertEqual(Set(client.optionChanges.map { "\($0.id)=\($0.value)" }), ["model=haiku", "thought=high"])
        XCTAssertEqual(titles, ["Haiku 4.5|Think: high|Ask first"], "the chips never flipped while the agent started")
        XCTAssertEqual(AereSettings.shared.defaults.string(forKey: AgentPaneChat.rememberedKey(.claude, "model")), "haiku")
    }
}
