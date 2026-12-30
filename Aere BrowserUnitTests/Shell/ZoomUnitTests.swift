@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (docs/features/zoom.md) ⌘+, ⌘− and ⌘0. Bug classes: the key arrives and names another key on some keyboard, a step is skipped or
/// repeated, a chat is drawn at another size than its rows were measured for.
@MainActor
final class ZoomUnitTests: AereUnitTestCase {
    override func tearDownWithError() throws {
        AereSettings.shared.defaults.removeObject(forKey: AgentChatZoom.key)
        try super.tearDownWithError()
    }

    // MARK: Keys

    /// Every way the keys arrive: `characters` are what AppKit gives without the modifiers but ⇧.
    func testZoomKeysOnEveryKeyboard() {
        let bindings = ShortcutBindings(defaults: UserDefaults(suiteName: "aere.unit.zoom.\(UUID().uuidString)")!)
        func zoom(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = .command, shifted: String? = nil) -> BrowserShortcut? {
            KeyCombo(keyCode: keyCode, characters: characters, flags: flags, shiftedCharacters: shifted).flatMap { bindings.shortcut(for: $0) }
        }
        let shift: NSEvent.ModifierFlags = [.command, .shift], pad: NSEvent.ModifierFlags = [.command, .numericPad]
        // American and British.
        XCTAssertEqual(zoom(24, "=", shifted: "+"), .zoomIn)
        XCTAssertEqual(zoom(24, "+", shift, shifted: "+"), .zoomIn)
        XCTAssertEqual(zoom(27, "-", shifted: "_"), .zoomOut)
        XCTAssertEqual(zoom(27, "_", shift, shifted: "_"), .zoomOut)
        XCTAssertEqual(zoom(29, "0", shifted: ")"), .zoomReset)
        // The number pad.
        XCTAssertEqual(zoom(69, "+", pad), .zoomIn)
        XCTAssertEqual(zoom(78, "-", pad), .zoomOut)
        XCTAssertEqual(zoom(82, "0", pad), .zoomReset)
        // German, Spanish and Italian: + left of Return, − right of the period.
        XCTAssertEqual(zoom(30, "+", shifted: "*"), .zoomIn)
        XCTAssertEqual(zoom(44, "-", shifted: "_"), .zoomOut)
        // Swedish, Norwegian and Danish: + right of the 0.
        XCTAssertEqual(zoom(27, "+", shifted: "?"), .zoomIn)
        // Swiss: + is ⇧1.
        XCTAssertEqual(zoom(18, "+", shift, shifted: "+"), .zoomIn)
        // French: digits with ⇧, "-" on the 6 key's place is its own.
        XCTAssertEqual(zoom(24, "-", shifted: "_"), .zoomOut)
        XCTAssertEqual(zoom(29, "à", shifted: "0"), .zoomReset)
        // Nothing of it took another shortcut's key.
        XCTAssertEqual(zoom(30, "]", shifted: "}"), .forward)
    }

    func testTheZoomKeysAreNamedInTheMenu() {
        XCTAssertEqual([BrowserShortcut.zoomIn, .zoomOut, .zoomReset].map(\.menuTitle), ["Zoom In", "Zoom Out", "Actual Size"])
    }

    // MARK: Steps

    func testStepsGoUpAndDownAndStopAtTheEnds() {
        var zoom = 1.0, seen = [zoom]
        for _ in 0..<20 { zoom = Workspace.zoomStep(1, from: zoom); seen.append(zoom) }
        XCTAssertEqual(seen.prefix(8), [1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3])
        XCTAssertEqual(zoom, 3)
        for _ in 0..<30 { zoom = Workspace.zoomStep(-1, from: zoom) }
        XCTAssertEqual(zoom, 0.5)
        XCTAssertEqual(Workspace.zoomStep(0, from: zoom), 1)
        // From a size between two steps (set elsewhere) to the next one, not past it.
        XCTAssertEqual(Workspace.zoomStep(1, from: 1.2), 1.25)
        XCTAssertEqual(Workspace.zoomStep(-1, from: 1.2), 1.1)
    }

    func testAChatKeepsItsSizeAndSaysWhenItChanges() {
        let defaults = AereSettings.shared.defaults
        defaults.removeObject(forKey: AgentChatZoom.key)
        XCTAssertEqual(AgentChatZoom.value, 1)
        var told = 0
        let observer = NotificationCenter.default.addObserver(forName: AgentChatZoom.didChange, object: nil, queue: nil) { _ in told += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        XCTAssertEqual(AgentChatZoom.step(1), 1.1)
        XCTAssertEqual(AgentChatZoom.value, 1.1, accuracy: 0.0001)
        XCTAssertEqual(told, 1)
        for _ in 0..<20 { AgentChatZoom.step(1) }
        XCTAssertEqual(AgentChatZoom.value, 2)
        let atTheTop = told
        AgentChatZoom.step(1)
        XCTAssertEqual(told, atTheTop, "at the end nothing is drawn again")
        XCTAssertEqual(AgentChatZoom.step(0), 1)
        XCTAssertNil(defaults.object(forKey: AgentChatZoom.key), "the usual size is no setting")
        for _ in 0..<20 { AgentChatZoom.step(-1) }
        XCTAssertEqual(AgentChatZoom.value, 0.75)
        for odd in [Double.nan, .infinity, -3, 0] {
            defaults.set(odd, forKey: AgentChatZoom.key)
            XCTAssertEqual(AgentChatZoom.value, 1, "\(odd)")
        }
        defaults.set(40.0, forKey: AgentChatZoom.key)
        XCTAssertEqual(AgentChatZoom.value, 2)
    }

    // MARK: The chat

    private var id = 0
    private func entry(_ kind: AgentPaneEntry.Kind) -> AgentPaneEntry {
        id += 1
        return AgentPaneEntry(id: id, kind: kind, from: nil)
    }

    private func transcript(_ kind: AgentPaneStyle.Kind = .page) -> AgentPaneTranscriptView {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 800, height: 900))
        transcript.scrollerStyle = .overlay
        transcript.style = AgentPaneStyle(kind: kind, tint: .blue)
        let step = AgentChatToolCall(id: "a", title: "Read file", kind: "read", status: .completed)
        transcript.reload([
            entry(.user(text: String(repeating: "A question of some length? ", count: 8), context: nil)),
            entry(.activity(AgentPaneActivity(tools: [step], isRunning: false))),
            entry(.agent(text: String(repeating: "Some words of an answer. ", count: 20) + "\n\n- one\n- two\n\n```swift\nlet a = 1\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |")),
        ], chat: ObjectIdentifier(self))
        transcript.layoutSubtreeIfNeeded()
        return transcript
    }

    private func resize(_ transcript: AgentPaneTranscriptView, to scale: CGFloat) {
        transcript.style.scale = scale
        transcript.layoutSubtreeIfNeeded()
    }

    func testEveryRowGrowsShrinksAndComesBack() {
        for kind in [AgentPaneStyle.Kind.page, .side, .panel] {
            let transcript = transcript(kind)
            let usual = transcript.rows.map(\.frame.height)
            XCTAssertFalse(usual.contains(0))
            for scale in [CGFloat(1.5), 2] {
                resize(transcript, to: scale)
                for (row, before) in zip(transcript.rows, usual) {
                    XCTAssertGreaterThan(row.frame.height, before * 1.15, "\(kind) \(scale) \(type(of: row))")
                    XCTAssertEqual(row.frame.height, row.height(forWidth: row.frame.width), accuracy: 0.5, "\(kind) \(scale) \(type(of: row))")
                }
                for (above, below) in zip(transcript.rows, transcript.rows.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(below.frame.minY, above.frame.maxY, "\(kind) \(scale): nothing lies on another row")
                }
            }
            resize(transcript, to: 0.75)
            XCTAssertLessThan(transcript.rows.last!.frame.height, usual.last!)
            resize(transcript, to: 1)
            XCTAssertEqual(transcript.rows.map(\.frame.height), usual, "\(kind): as it was")
        }
    }

    /// The new chat's page and the line under the box grow with the chat, and come back.
    func testTheNewChatsPageGrows() {
        let empty = AgentPaneEmptyView(frame: .zero), hero = ProjectEmptyHeroView(frame: .zero), line = AgentPaneFolderLine(frame: .zero)
        let recent = AgentPaneRecentList(frame: .zero)
        recent.show([AgentPaneRecentItem(kind: .codex, title: "Old", state: "Today", target: .open(ObjectIdentifier(self)))], projectName: nil)
        line.content = .init(folder: "docs", detail: "", mode: nil)
        func measures() -> [CGFloat] {
            [empty.preferredHeight(width: 700), hero.preferredHeight, line.height, line.folderButton.textWidth, recent.height(forRows: 1)]
        }
        func scale(_ scale: CGFloat) { (empty.scale, hero.scale, line.scale, recent.scale) = (scale, scale, scale, scale) }
        let usual = measures()
        scale(2)
        for (large, before) in zip(measures(), usual) { XCTAssertGreaterThan(large, before * 1.7) }
        scale(1)
        XCTAssertEqual(measures(), usual)
    }

    /// What plays or was loaded in an answer isn't made again for another size.
    func testPicturesInAnAnswerStayTheSameViews() throws {
        let markdown = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        markdown.show("Here it is:\n\n![A sound](https://sounds.example/one.mp3)\n\nAnd that was it.")
        func media() -> AgentPaneMediaView? { markdown.subviews.compactMap { $0 as? AgentPaneMediaView }.first }
        let before = try XCTUnwrap(media()), usual = markdown.height(forWidth: 500)
        markdown.style.scale = 1.5
        XCTAssertTrue(media() === before)
        XCTAssertEqual(before.scale, 1.5)
        XCTAssertGreaterThan(markdown.height(forWidth: 500), usual * 1.2)
        markdown.style.scale = 1
        XCTAssertEqual(markdown.height(forWidth: 500), usual, accuracy: 0.5)
    }

    /// At 100 % every measure is the one there was before chats had a size.
    func testAtItsUsualSizeNothingIsRounded() {
        let style = AgentPaneStyle(kind: .page)
        XCTAssertEqual(style.sized(12.5), 12.5)
        XCTAssertEqual(style.room(12.5), 12.5)
        let words = NSAttributedString(string: "a", attributes: [.font: NSFont.systemFont(ofSize: 11)])
        XCTAssertTrue(style.sized(words) === words)
        var large = style
        large.scale = 1.5
        XCTAssertEqual((large.sized(words).attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0, 16.5, accuracy: 0.01)
        XCTAssertFalse(large.isSameSize(as: style))
    }

    /// The card that waits for a yes: its words grow, and its answers stay inside it.
    func testAPermissionCardGrowsWithItsAnswersInside() {
        var call = AgentChatToolCall(id: "e1", title: "Run a command", kind: "execute", status: .pending, detail: #"{"command":"swift build --product Aere"}"#)
        call.plan = nil
        let card = AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p1", toolCall: call, options: [
            .init(id: "yes", name: "Yes", kind: "allow_once"), .init(id: "always", name: "Yes, and don't ask again", kind: "allow_always"),
            .init(id: "no", name: "No", kind: "reject_once")]), agentName: "Claude Code")
        let room = NSRect(x: 0, y: 0, width: 420, height: 900)
        func place() -> CGFloat {
            card.frame = card.frame(over: room)
            card.layoutSubtreeIfNeeded()
            return card.frame.height
        }
        let usual = place()
        card.style.scale = 2
        XCTAssertGreaterThan(place(), usual)
        for (option, button) in card.buttons { XCTAssertTrue(card.sheetRect.contains(button.frame), option.name) }
        card.style.scale = 1
        XCTAssertEqual(place(), usual, accuracy: 0.5)
    }

    /// An agent asks to change its project: the words of what a yes does grow, and Yes and No stay inside.
    func testAProjectChangeCardGrowsToo() throws {
        let change = AgentProjectChange(project: "Kettle shop", tool: .init(name: "Parcels", target: "npx -y parcels-mcp", isProgram: true, keys: ["PARCELS_KEY"]))
        let call = AgentChatToolCall(id: "c1", title: "Set up the project", kind: "other", status: .pending, detail: nil)
        let request = AgentChatPermissionRequest(id: "p1", toolCall: call, options: [.init(id: "no", name: "No", kind: "reject_once")])
        let card = AgentProjectChangeCard(request: request, change: change, agentName: "Claude Code")
        let words = try XCTUnwrap(card.scroll.documentView?.subviews.first as? NSTextField)
        func size() throws -> CGFloat { try XCTUnwrap(words.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont).pointSize }
        func place() -> CGFloat {
            card.frame = NSRect(x: 0, y: 0, width: 420, height: card.height(forWidth: 420))
            card.layoutSubtreeIfNeeded()
            return card.frame.height
        }
        let usual = place()
        card.style.scale = 2
        XCTAssertGreaterThan(place(), usual)
        XCTAssertEqual(try size(), 24, accuracy: 0.01)
        XCTAssertFalse(card.scroll.hasVerticalScroller, "all of it has room")
        for button in [card.yesButton, card.noButton] { XCTAssertTrue(card.sheetRect.contains(button.frame)) }
        card.style.scale = 1
        XCTAssertEqual(place(), usual, accuracy: 0.5)
        XCTAssertEqual(try size(), 12, accuracy: 0.01)
    }
}
