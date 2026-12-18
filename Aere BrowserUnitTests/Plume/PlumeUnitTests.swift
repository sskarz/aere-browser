@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Unit tier, Plume 2026-12-18) What spoken sentences mean (`PlumeIntentParser`) and how a turn runs
/// (`PlumeController` with the scripted listener and a recording window). The real microphone and recognizer are
/// play-tested on the Mac mini; the window wiring is in `PlumeE2ETests`.
@MainActor
final class PlumeUnitTests: AereUnitTestCase {
    private let work = UUID()
    private let home = UUID()
    private var spaces: [(id: UUID, name: String)] { [(id: work, name: "Work"), (id: home, name: "Home Stuff")] }

    // MARK: Parser

    func testAereCommandsAreMatchedAsWholeSentences() {
        let cases: [(String, BrowserShortcut)] = [
            ("new tab", .newTab),
            ("Open a new tab", .newTab),
            ("Could you open a new tab for me, please?", .newTab),
            ("hey plume close this tab", .closeTab),
            ("go back", .back),
            ("Refresh the page.", .reload),
            ("zoom in", .zoomIn),
            ("reopen the closed tab", .reopenClosedTab),
            ("show my downloads", .showLibrary),
            ("open history", .showHistory),
            ("summarize this page", .summarisePage),
            ("group tabs", .tidyTabs),
            ("tab 3", .selectTab(3)),
            ("go to tab three", .selectTab(3)),
            ("second tab", .selectTab(2)),
            ("last tab", .selectTab(9)),
            ("copy the link", .copyURL),
        ]
        for (words, shortcut) in cases {
            XCTAssertEqual(PlumeIntentParser.parse(words, spaces: spaces), .command(shortcut), words)
        }
    }

    func testACommandInsideALongerSentenceIsNotThatCommand() {
        XCTAssertNotEqual(PlumeIntentParser.parse("close the tab with my bank in it"), .command(.closeTab))
        XCTAssertNotEqual(PlumeIntentParser.parse("print the second page only"), .command(.print))
        XCTAssertEqual(PlumeIntentParser.parse("tab 12"), .unknown("tab 12"))
    }

    func testSpacesSitesAndSearches() {
        XCTAssertEqual(PlumeIntentParser.parse("switch to work", spaces: spaces), .switchSpace(work, name: "Work"))
        XCTAssertEqual(PlumeIntentParser.parse("go to the Work space", spaces: spaces), .switchSpace(work, name: "Work"))
        XCTAssertEqual(PlumeIntentParser.parse("open home stuff", spaces: spaces), .switchSpace(home, name: "Home Stuff"))
        XCTAssertEqual(PlumeIntentParser.parse("open github dot com"), .open(URL(string: "https://github.com")!))
        XCTAssertEqual(PlumeIntentParser.parse("go to gmail"), .open(URL(string: "https://mail.google.com")!))
        XCTAssertEqual(PlumeIntentParser.parse("open hacker news"), .open(URL(string: "https://news.ycombinator.com")!))
        XCTAssertEqual(PlumeIntentParser.parse("go to sleep"), .search("sleep"), "one unknown word is searched, never guessed")
        XCTAssertEqual(PlumeIntentParser.parse("switch to work"), .search("work"), "no Work Space: searched, not work.com")
        XCTAssertEqual(PlumeIntentParser.parse("take me to news.ycombinator.com"),
                       .open(URL(string: "https://news.ycombinator.com")!))
        XCTAssertEqual(PlumeIntentParser.parse("search for kind of blue vinyl"), .search("kind of blue vinyl"))
        XCTAssertEqual(PlumeIntentParser.parse("google weather tomorrow"), .search("weather tomorrow"))
        XCTAssertEqual(PlumeIntentParser.parse("open the best pizza near me"), .search("best pizza near me"))
    }

    func testNothingToDoIsUnknownNeverAGuess() {
        XCTAssertEqual(PlumeIntentParser.parse(""), .unknown(""))
        XCTAssertEqual(PlumeIntentParser.parse("please"), .unknown("please"))
        XCTAssertEqual(PlumeIntentParser.parse("what a lovely day"), .unknown("what a lovely day"))
    }

    // MARK: Controller

    private final class Window: PlumeActing {
        var plumeSpaces: [(id: UUID, name: String)] = []
        var plumeIsPrivate = false
        var performed: [BrowserShortcut] = []
        var switched: [UUID] = []
        var opened: [URL] = []
        var shown: [PlumeState] = []
        var performs = true
        func plumePerform(_ shortcut: BrowserShortcut) -> Bool {
            performed.append(shortcut)
            return performs
        }
        func plumeSwitchSpace(_ id: UUID) { switched.append(id) }
        func plumeOpen(_ url: URL) { opened.append(url) }
        func plumeShow(_ state: PlumeState) { shown.append(state) }
    }

    private func makePlume(_ window: Window) -> (PlumeController, PlumeScriptedListener) {
        AereSettings.shared.setAIEnabled(true)
        AereSettings.shared.setAIFeature(.voiceControl, true)
        let listener = PlumeScriptedListener()
        let plume = PlumeController(listener: listener)
        plume.owner = window
        plume.voiceOverIsOn = { false }
        plume.resultLinger = 60
        plume.refresh()
        return (plume, listener)
    }

    private func listen(_ plume: PlumeController, _ listener: PlumeScriptedListener) async {
        plume.begin()
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        XCTAssertTrue(listener.isListening)
    }

    override func tearDown() async throws {
        AereSettings.shared.defaults.removeObject(forKey: AIFeature.voiceControl.defaultsKey)
        AereSettings.shared.defaults.removeObject(forKey: AereSettings.aiEnabledKey)
        try await super.tearDown()
    }

    func testOffUntilBothSwitchesAreOnAndNeverInPrivateWindows() {
        let window = Window()
        AereSettings.shared.setAIEnabled(true)
        XCTAssertFalse(AIFeature.voiceControl.defaultOn, "experimental: off even when AI is on")
        let plume = PlumeController(listener: PlumeScriptedListener())
        plume.owner = window
        plume.refresh()
        XCTAssertEqual(plume.state, .off)
        AereSettings.shared.setAIFeature(.voiceControl, true)
        XCTAssertEqual(plume.state, .resting, "the Settings switch shows Plume at once")
        AereSettings.shared.setAIEnabled(false)
        XCTAssertEqual(plume.state, .off, "AI off hides it")
        AereSettings.shared.setAIEnabled(true)
        window.plumeIsPrivate = true
        plume.refresh()
        XCTAssertEqual(plume.state, .off, "never in a private window")
    }

    func testATurnShowsTheWordsThenActs() async {
        let window = Window()
        let (plume, listener) = makePlume(window)
        await listen(plume, listener)
        listener.hear("open a")
        XCTAssertEqual(plume.state, .listening("open a"))
        listener.hear("open a new tab")
        plume.end()
        XCTAssertEqual(window.performed, [.newTab])
        XCTAssertEqual(plume.state, .done("New Tab"))
        XCTAssertEqual(plume.lastIntent, .command(.newTab))
        XCTAssertEqual(window.shown.map(\.code), ["resting", "listening", "listening", "listening", "thinking", "done"])
    }

    func testSpacesSitesSearchesAndNotUnderstood() async {
        let window = Window()
        let work = UUID()
        window.plumeSpaces = [(id: work, name: "Work")]
        let (plume, listener) = makePlume(window)
        await listen(plume, listener)
        listener.hear("switch to work")
        plume.end()
        XCTAssertEqual(window.switched, [work])
        await listen(plume, listener)
        listener.hear("search for kind of blue")
        plume.end()
        XCTAssertEqual(window.opened.first?.absoluteString.contains("kind+of+blue"), true)
        await listen(plume, listener)
        listener.hear("what a lovely day")
        plume.end()
        guard case .confused = plume.state else { return XCTFail("expected confused, got \(plume.state)") }
        await listen(plume, listener)
        plume.end()
        XCTAssertEqual(plume.state, .confused("I didn't hear anything"))
        window.performs = false
        await listen(plume, listener)
        listener.hear("go back")
        plume.end()
        guard case .confused = plume.state else { return XCTFail("a command the window refused says so") }
    }

    func testEscStopsAndNothingRuns() async {
        let window = Window()
        let (plume, listener) = makePlume(window)
        await listen(plume, listener)
        listener.hear("close this tab")
        let esc = try? XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "\u{1b}",
                                                  charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertEqual(esc.map { plume.handle($0) }, true, "Esc is Plume's while it listens")
        XCTAssertEqual(plume.state, .done("Stopped"))
        XCTAssertFalse(listener.isListening)
        XCTAssertTrue(window.performed.isEmpty, "nothing ran")
    }

    func testHoldingControlOptionTalksAndOtherKeysCancelQuietly() async {
        let window = Window()
        let (plume, listener) = makePlume(window)
        plume.minimumHold = 0
        func flags(_ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)!
        }
        XCTAssertFalse(plume.handle(flags([.control, .option])), "flags always go on to the window")
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        listener.hear("new tab")
        XCTAssertFalse(plume.handle(flags([])))
        XCTAssertEqual(window.performed, [.newTab], "letting go acts")

        _ = plume.handle(flags([.control, .option]))
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0,
                                   windowNumber: 0, context: nil, characters: "t", charactersIgnoringModifiers: "t",
                                   isARepeat: false, keyCode: 17)!
        XCTAssertFalse(plume.handle(key), "a ⌃⌥ shortcut goes through")
        XCTAssertEqual(plume.state, .resting, "and ends listening quietly")
        _ = plume.handle(flags([]))
        XCTAssertEqual(window.performed, [.newTab], "nothing more ran")
    }

    func testAddedModifiersResigningKeyAndVoiceOverNeverTalk() async {
        let window = Window()
        let (plume, listener) = makePlume(window)
        plume.minimumHold = 0
        func flags(_ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)!
        }
        _ = plume.handle(flags([.control, .option]))
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        listener.hear("close tab")
        _ = plume.handle(flags([.control, .option, .command]))
        XCTAssertEqual(plume.state, .resting, "⌃⌥⌘ is a shortcut, not the end of a sentence")
        _ = plume.handle(flags([.control, .option]))
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        listener.hear("close tab")
        plume.windowResignedKey()
        XCTAssertEqual(plume.state, .resting, "the release would never arrive")
        _ = plume.handle(flags([]))
        plume.voiceOverIsOn = { true }
        _ = plume.handle(flags([.control, .option]))
        XCTAssertEqual(plume.state, .resting, "⌃⌥ is VoiceOver's key")
        _ = plume.handle(flags([]))
        XCTAssertTrue(window.performed.isEmpty, "nothing ran")
    }

    func testAMicrophoneFailureIsSaidPlainly() async {
        let window = Window()
        let (plume, listener) = makePlume(window)
        listener.nextStartFailure = .microphoneDenied
        plume.begin()
        for _ in 0..<200 where plume.state.isBusy { await Task.yield() }
        XCTAssertEqual(plume.state, .failed(PlumeListenFailure.microphoneDenied.line))
    }
}
