//
//  TerminalPanelUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Screen and terminal, 2026-12-29) The tabs of terminals and what shows in their place, with a stand-in for the machine they are on.
//

@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

@MainActor
final class TerminalPanelUnitTests: XCTestCase {
    /// A machine that says yes or no.
    private final class FakeTerminals: TerminalSource {
        var obstacle: TerminalObstacle?
        var terminals: [RemoteTerminal] = []
        var opened: [RemoteTerminalOpening] = []
        /// What the machine was told, in order.
        var said: [String] = []
        var asked = 0, locks = 0, isRight = true
        /// The machine at the other end, which holds what it is asked to open.
        var ends: [UUID: RemoteBytesEnd] = [:]
        private lazy var host: RemoteBytesDesk = {
            let host = RemoteBytesDesk { [weak self] stream, message in self?.desk.hear(message, on: stream) }
            host.mayUse = { $0 == .terminal }
            host.onOpen = { [weak self] end, what in
                guard let opening = RemoteWire.read(RemoteTerminalOpening.self, from: Data(what.utf8)) else { return .refused }
                self?.ends[opening.terminal] = end
                return nil
            }
            return host
        }()
        private lazy var desk: RemoteBytesDesk = RemoteBytesDesk { [weak self] stream, message in
            self?.said.append("\(message)")
            self?.host.hearOpener(message, on: stream)
        }
        func breakLine() { desk.lineEnded(); host.lineEnded(); ends = [:] }

        func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd? {
            guard obstacle == nil else { return nil }
            opened.append(opening)
            return desk.open(.terminal, opening)
        }
        func ask(done: @escaping (String?) -> Void) { asked += 1; done(nil) }
        func unlock() async -> Bool { if isRight { obstacle = nil }; return isRight }
        func lock() { locks += 1 }
    }

    private let chat = UUID(), other = UUID()
    private var source: FakeTerminals!
    private var window: NSWindow!

    override func setUp() async throws {
        source = FakeTerminals()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() async throws {
        window.close()
        (window, source) = (nil, nil)
    }

    private func panel(chats: Set<UUID>? = nil, chat: UUID?? = nil, project: UUID? = nil) -> TerminalPanel {
        let panel = TerminalPanel(source, scope: .init(page: .init(id: self.chat), chats: chats, chat: chat ?? self.chat, project: project))
        panel.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
        window.contentView?.addSubview(panel)
        panel.layoutSubtreeIfNeeded()
        return panel
    }

    private func terminal(_ name: String = "zsh", chat: UUID?, isBusy: Bool = false) -> RemoteTerminal {
        var terminal = RemoteTerminal(id: UUID(), name: name, folder: "~/Code/site", chat: chat)
        terminal.isBusy = isBusy
        return terminal
    }

    func testTheFirstOneOpensInTheChatsFolder() {
        let panel = panel(chats: [chat])
        XCTAssertTrue(panel.tabs.isEmpty)
        panel.comeUp()
        XCTAssertEqual(source.opened.map(\.chat), [chat])
        XCTAssertEqual(source.opened.map(\.isKnown), [false])
        XCTAssertEqual(panel.tabs.count, 1)
        XCTAssertEqual(panel.selected, panel.tabs.first?.id)
        // Its machine lists it: still one.
        source.terminals = [RemoteTerminal(id: panel.tabs[0].id, name: "zsh", folder: "~/Code/site", chat: chat)]
        panel.refresh()
        XCTAssertEqual(panel.tabs.count, 1)
        // Shown again it isn't made anew.
        panel.comeUp()
        XCTAssertEqual(source.opened.count, 1)
    }

    func testOnlyThoseOfItsChats() {
        source.terminals = [terminal(chat: chat), terminal(chat: other), terminal(chat: nil)]
        XCTAssertEqual(panel(chats: [chat]).tabs.map(\.id), [source.terminals[0].id])
        XCTAssertEqual(panel().tabs.count, 3)
    }

    func testClosingWhatRunsIsAskedAbout() {
        source.terminals = [terminal(chat: chat), terminal("npm", chat: chat, isBusy: true)]
        let panel = panel(), busy = source.terminals[1].id
        var isEmpty = false
        panel.onEmpty = { isEmpty = true }
        panel.close(busy)
        XCTAssertEqual(panel.tabs.count, 2)
        ItemDeleteConfirm.last?.confirm()
        XCTAssertEqual(panel.tabs.map(\.id), [source.terminals[0].id])
        // Its list, from before it heard: the tab stays away.
        panel.refresh()
        XCTAssertEqual(panel.tabs.count, 1)
        panel.close(source.terminals[0].id)
        XCTAssertTrue(isEmpty)
        XCTAssertTrue(source.said.contains { $0.contains("close") }, "\(source.said)")
    }

    func testTheOtherMacIsAskedOnce() {
        source.obstacle = .asks(name: "Mac mini", isAsked: false, saidNo: false)
        let panel = panel()
        // Only looking at the page asks nothing.
        XCTAssertEqual(source.asked, 0)
        XCTAssertEqual(panel.button.title, "Ask Mac mini")
        panel.comeUp()
        XCTAssertEqual(source.asked, 1)
        source.obstacle = .asks(name: "Mac mini", isAsked: true, saidNo: false)
        panel.refresh()
        XCTAssertTrue(panel.button.isHidden)
        // No there: this one doesn't ask again by itself.
        source.obstacle = .asks(name: "Mac mini", isAsked: false, saidNo: true)
        panel.refresh()
        panel.refresh()
        XCTAssertEqual(source.asked, 1)
        XCTAssertEqual(panel.button.title, "Ask Again")
        XCTAssertTrue(source.opened.isEmpty)
        // Yes: what was wanted opens.
        source.obstacle = nil
        panel.refresh()
        XCTAssertEqual(source.opened.count, 1)
    }

    func testAwayItTakesNothingUp() {
        source.terminals = [terminal(chat: chat)]
        let panel = panel()
        XCTAssertEqual(source.opened.count, 1)
        panel.leave()
        XCTAssertEqual(source.locks, 1)
        XCTAssertTrue(panel.screens.isEmpty)
        NotificationCenter.default.post(name: MacTerminals.didChange, object: nil)
        XCTAssertEqual(source.opened.count, 1)
    }

    func testAProjectNobodyHasWrittenIn() {
        let project = UUID(), panel = panel(chats: [], chat: .some(nil), project: project)
        panel.comeUp()
        XCTAssertEqual(source.opened.map(\.project), [project])
        XCTAssertNil(source.opened.first?.chat)
        XCTAssertEqual(panel.tabs.count, 1)
        source.terminals = [RemoteTerminal(id: panel.tabs[0].id, name: "zsh", folder: "~", chat: nil, project: project), terminal(chat: other)]
        panel.refresh()
        XCTAssertEqual(panel.tabs.map(\.id), [source.terminals[0].id])
    }

    /// The list says it is gone before the terminal itself says that it ended.
    func testOneThatEndsByItself() throws {
        source.terminals = [terminal(chat: chat), terminal(chat: chat)]
        let panel = panel(), first = source.terminals[0].id, last = source.terminals[1].id
        var isEmpty = false
        panel.onEmpty = { isEmpty = true }
        XCTAssertEqual(panel.selected, last)
        source.terminals.removeLast()
        panel.refresh()
        XCTAssertNotNil(panel.screens[last], "its last words are still to come")
        try XCTUnwrap(source.ends[last]).say(RemoteTerminalWord.ended(code: 0))
        XCTAssertEqual(panel.tabs.map(\.id), [first])
        XCTAssertNil(panel.screens[last])
        source.terminals = []
        panel.refresh()
        try XCTUnwrap(source.ends[first]).say(RemoteTerminalWord.ended(code: 0))
        XCTAssertTrue(panel.tabs.isEmpty)
        XCTAssertTrue(isEmpty)
    }

    /// `clear` takes the lines above away as well: the view has to follow, or it shows the place where they were.
    func testClearLeavesNothingToScroll() throws {
        source.terminals = [terminal(chat: chat)]
        let panel = panel(), id = source.terminals[0].id, end = try XCTUnwrap(source.ends[id])
        func scroller(in view: NSView) -> NSScroller? { view as? NSScroller ?? view.subviews.lazy.compactMap(scroller).first }
        let bar = try XCTUnwrap(scroller(in: XCTUnwrap(panel.screens[id])))
        end.say(RemoteTerminalWord.from(0, modes: "", live: 0))
        end.send(Data((1...200).map { "\($0)\r\n" }.joined().utf8))
        XCTAssertTrue(bar.isEnabled)
        end.send(Data("\u{1B}[3J\u{1B}[H\u{1B}[2J".utf8))
        XCTAssertFalse(bar.isEnabled)
    }

    func testClosedOverADeadLine() {
        source.terminals = [terminal(chat: chat)]
        let panel = panel(), id = source.terminals[0].id
        panel.close(id)
        source.breakLine()
        source.obstacle = .connecting("Mac mini")
        panel.refresh()
        source.said = []
        source.obstacle = nil
        panel.refresh()
        XCTAssertTrue(source.said.contains { $0.contains("close") }, "\(source.said)")
        XCTAssertTrue(panel.tabs.isEmpty)
        // Once, while that word is under way.
        source.said = []
        panel.refresh()
        XCTAssertEqual(source.said, [])
    }

    /// Whoever just connected a device has Settings open, over the browser.
    func testADevicesQuestionIsInTheWindowInFront() throws {
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        settings.isReleasedWhenClosed = false
        defer { settings.close() }
        let page = try XCTUnwrap(settings.contentView), browser = try XCTUnwrap(window.contentView)
        XCTAssertIdentical(RemoteHostGrants.place(browser: browser, settings: page, order: [settings, window]), page)
        XCTAssertIdentical(RemoteHostGrants.place(browser: browser, settings: page, order: [window, settings]), browser)
        XCTAssertIdentical(RemoteHostGrants.place(browser: browser, settings: page, order: [window]), browser, "Settings is closed")
        XCTAssertIdentical(RemoteHostGrants.place(browser: nil, settings: page, order: [settings]), page)
        XCTAssertIdentical(RemoteHostGrants.place(browser: browser, settings: nil, order: [window]), browser)
        XCTAssertNil(RemoteHostGrants.place(browser: nil, settings: nil, order: []))
    }

    func testEachPageRemembersItsDrawer() {
        let drawer = TerminalDrawer(frame: NSRect(x: 0, y: 0, width: 700, height: 300)), first = TerminalPanel.Page(id: chat), second = TerminalPanel.Page(id: other)
        window.contentView?.addSubview(drawer)
        func show(_ page: TerminalPanel.Page?) { drawer.show(page, scope: { .init(page: page!, chats: [page!.id!], chat: page!.id) }, source: { self.source }) }
        show(first)
        XCTAssertFalse(drawer.isOpen)
        XCTAssertEqual(drawer.height(in: 600), 0)
        drawer.toggle(scope: .init(page: first, chats: [chat], chat: chat), source: { self.source })
        XCTAssertTrue(drawer.isOpen)
        XCTAssertGreaterThanOrEqual(drawer.height(in: 600), TerminalDrawer.least)
        XCTAssertLessThanOrEqual(drawer.height(in: 600), 450)
        show(second)
        XCTAssertFalse(drawer.isOpen)
        XCTAssertEqual(drawer.height(in: 600), 0)
        show(first)
        XCTAssertTrue(drawer.isOpen)
        show(nil)
        XCTAssertEqual(drawer.height(in: 600), 0)
    }
}
