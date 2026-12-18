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

        var page: PlumePageList? = PlumePageList(generation: 1, items: [])
        var pressed: [String] = []
        var scrolled: [PlumeScroll] = []
        var scrollResult = PlumeScrollResult.moved
        var handedOff: [String] = []
        var agentReady = true
        func plumeHandOff(_ request: String) -> Bool {
            guard agentReady else { return false }
            handedOff.append(request)
            return true
        }
        /// Run while Plume reads the page / while the page answers a press (to stop the turn in the middle).
        var whileReading: (() -> Void)?
        var whilePressing: (() -> Void)?
        func plumeScroll(_ scroll: PlumeScroll) async -> PlumeScrollResult {
            scrolled.append(scroll)
            return scrollResult
        }
        func plumePageItems() async -> PlumePageList? {
            whileReading?()
            return page
        }
        func plumePress(_ item: PlumePageItem, in list: PlumePageList, stillWanted: @escaping () -> Bool) async -> PlumePressResult {
            guard stillWanted() else { return .stopped }
            whilePressing?()
            guard stillWanted() else { return .stopped }  // the window checks again right before the click
            pressed.append(item.name)
            return list.generation == page?.generation ? .pressed : .gone
        }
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

    // MARK: Step 2: the page

    private func item(_ index: Int, _ name: String, kind: String = "button", inView: Bool = true,
                      submits: Bool = false, password: Bool = false) -> PlumePageItem {
        PlumePageItem(index: index, name: name, kind: kind, inView: inView, submitsForm: submits, inPasswordForm: password)
    }

    func testScrollAndPressSentences() {
        XCTAssertEqual(PlumeIntentParser.parse("scroll down"), .scroll(.down))
        XCTAssertEqual(PlumeIntentParser.parse("Page up please"), .scroll(.up))
        XCTAssertEqual(PlumeIntentParser.parse("go to the top"), .scroll(.top))
        XCTAssertEqual(PlumeIntentParser.parse("scroll to the bottom of the page"), .scroll(.bottom))
        XCTAssertEqual(PlumeIntentParser.parse("click sign in"), .press("sign in"))
        XCTAssertEqual(PlumeIntentParser.parse("Click on the Sign In button"), .press("sign in"))
        XCTAssertEqual(PlumeIntentParser.parse("tap next"), .press("next"))
        XCTAssertEqual(PlumeIntentParser.parse("open the pricing link"), .press("pricing"))
        XCTAssertEqual(PlumeIntentParser.parse("hit refresh"), .command(.reload), "an Aere command by its name")
        XCTAssertEqual(PlumeIntentParser.parse("select the second tab"), .command(.selectTab(2)))
        XCTAssertEqual(PlumeIntentParser.parse("open pricing"), .search("pricing"), "no 'link': a site or a search, as before")
    }

    func testMatchingNamesWithoutAModel() {
        let items = [item(0, "Sign in"), item(1, "Sign in to GitHub with a passkey"), item(2, "Pricing", kind: "link"),
                     item(3, "Next", kind: "link"), item(4, "Next", kind: "link", inView: false)]
        XCTAssertEqual(PlumePageMatcher.decide("sign in", in: items), .sure(items[0]))
        XCTAssertEqual(PlumePageMatcher.decide("the pricing", in: items), .sure(items[2]))
        XCTAssertEqual(PlumePageMatcher.decide("next", in: items), .sure(items[3]), "the one on screen")
        guard case .unsure(let close) = PlumePageMatcher.decide("github", in: items) else { return XCTFail("not sure") }
        XCTAssertEqual(close.first, items[1], "a word inside a long name is a candidate, not a sure match")
        guard case .none(let onScreen) = PlumePageMatcher.decide("log in", in: items) else { return XCTFail("no words match") }
        XCTAssertEqual(onScreen.count, 4, "the model sees the on-screen items only")
    }

    func testFinalItemsAreKnown() {
        XCTAssertTrue(item(0, "Buy now").isFinal)
        XCTAssertTrue(item(0, "Place your order").isFinal)
        XCTAssertTrue(item(0, "Send").isFinal)
        XCTAssertTrue(item(0, "Delete repository").isFinal)
        XCTAssertTrue(item(0, "Sign out").isFinal)
        XCTAssertTrue(item(0, "Cancel subscription").isFinal)
        XCTAssertTrue(item(0, "Save", submits: true, password: true).isFinal, "a password form's other buttons")
        XCTAssertTrue(item(0, "Sign up", submits: true).isFinal)
        XCTAssertFalse(item(0, "Sign in", submits: true, password: true).isFinal, "signing in is fine")
        XCTAssertFalse(item(0, "Sign up", kind: "link").isFinal, "a link only opens the sign-up page")
        XCTAssertFalse(item(0, "Cancel").isFinal)
        XCTAssertFalse(item(0, "Next page").isFinal)
        XCTAssertFalse(item(0, "Pricing").isFinal)
        XCTAssertTrue(item(0, "Check out").isFinal)
        XCTAssertTrue(item(0, "Close account").isFinal)
        XCTAssertTrue(item(0, "Reply").isFinal)
        XCTAssertTrue(item(0, "Continue", submits: true, password: true).isFinal, "a password form's Continue isn't signing in")
        var yes = item(0, "Yes")
        yes.inAlert = true
        XCTAssertTrue(yes.isFinal, "answering an alert dialog")
        var no = item(0, "Cancel")
        no.inAlert = true
        XCTAssertFalse(no.isFinal)
        XCTAssertFalse(item(0, "Close").isFinal, "closing a panel is fine")
    }

    private func settle(_ plume: PlumeController) async {
        for _ in 0..<400 where plume.state.isBusy { await Task.yield() }
    }

    func testPressingAndScrollingThePage() async {
        let window = Window()
        window.page = PlumePageList(generation: 7, items: [item(0, "Sign in"), item(1, "Buy now"), item(2, "Pricing")])
        let (plume, listener) = makePlume(window)
        var asked: [String] = []
        plume.picker = { target, _ in asked.append(target); return .noAnswer }

        await listen(plume, listener)
        listener.hear("click sign in")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed, ["Sign in"])
        XCTAssertEqual(plume.state, .done("Pressed “Sign in”"))
        XCTAssertTrue(asked.isEmpty, "a clear match needs no model")

        await listen(plume, listener)
        listener.hear("press buy now")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed, ["Sign in"], "a final item is not pressed without a yes")
        XCTAssertEqual(plume.state.code, "asking")
        XCTAssertEqual(plume.pendingPress?.item.name, "Buy now")
        plume.answerAsk(false)
        XCTAssertEqual(plume.state, .done("Left “Buy now” alone"))
        XCTAssertNil(plume.pendingPress)

        await listen(plume, listener)
        listener.hear("click the frobnicate button")
        plume.end()
        await settle(plume)
        XCTAssertEqual(asked, ["frobnicate"], "no word match: the model is asked")
        XCTAssertEqual(plume.state, .confused("I couldn't find “frobnicate” on this page"))

        await listen(plume, listener)
        listener.hear("scroll down")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.scrolled, [.down])
        XCTAssertEqual(plume.state, .done("Scrolled down"))
        window.scrollResult = .alreadyThere
        await listen(plume, listener)
        listener.hear("go to the bottom")
        plume.end()
        await settle(plume)
        XCTAssertEqual(plume.state, .done("Already at the bottom"))
        window.scrollResult = .cannotScroll
        await listen(plume, listener)
        listener.hear("scroll down")
        plume.end()
        await settle(plume)
        XCTAssertEqual(plume.state, .confused("This page doesn't scroll"))
        window.page = nil
        await listen(plume, listener)
        listener.hear("click pricing")
        plume.end()
        await settle(plume)
        XCTAssertEqual(plume.state, .confused("I can't read this page"))
    }

    func testTheModelPicksOnlyWhenWordsDontSettleIt() async {
        let window = Window()
        let signIn = item(0, "Sign in")
        window.page = PlumePageList(generation: 1, items: [signIn, item(1, "Create account")])
        let (plume, listener) = makePlume(window)
        var shown: [[String]] = []
        plume.picker = { _, items in shown.append(items.map(\.name)); return .item(signIn) }
        await listen(plume, listener)
        listener.hear("click log in")
        plume.end()
        await settle(plume)
        XCTAssertEqual(shown, [["Sign in", "Create account"]], "the model saw the on-screen items")
        XCTAssertEqual(window.pressed, ["Sign in"])

        // Two close matches and no model: the best one only when it is a fair match.
        window.page = PlumePageList(generation: 2, items: [item(0, "Open settings"), item(1, "Settings and privacy")])
        plume.picker = { _, _ in .noAnswer }
        await listen(plume, listener)
        listener.hear("click settings")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed.last, "Open settings")
        plume.picker = { _, _ in .noneFits }
        await listen(plume, listener)
        listener.hear("click settings")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed.count, 2, "the model said none fits: nothing pressed")

        // Two on-screen items with the same name and no model: pressing either would be a guess.
        window.page = PlumePageList(generation: 3, items: [item(0, "Next", kind: "link"), item(1, "Next", kind: "link")])
        plume.picker = { _, _ in .noAnswer }
        await listen(plume, listener)
        listener.hear("click next")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed.count, 2, "twins: nothing pressed")
        XCTAssertEqual(plume.state, .confused("There's more than one “next” here"))
    }

    func testEscWhileLookingPressesNothing() async {
        let window = Window()
        window.page = PlumePageList(generation: 1, items: [item(0, "Sign in")])
        let (plume, listener) = makePlume(window)
        window.whileReading = { plume.cancel(quietly: false) }
        await listen(plume, listener)
        listener.hear("click sign in")
        plume.end()
        await settle(plume)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(window.pressed.isEmpty, "stopped while reading: nothing pressed")
        XCTAssertEqual(plume.state, .done("Stopped"))

        // Esc while the page answers the press: the window's last check stops the click.
        window.whileReading = nil
        window.whilePressing = { plume.cancel(quietly: false) }
        await listen(plume, listener)
        listener.hear("click sign in")
        plume.end()
        await settle(plume)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(window.pressed.isEmpty, "stopped while pressing: nothing pressed")
        XCTAssertEqual(plume.state, .done("Stopped"))
    }

    // MARK: Step 3: asking first, handing over

    private func key(_ code: UInt16, _ characters: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func askBuyNow(_ plume: PlumeController, _ listener: PlumeScriptedListener) async {
        await listen(plume, listener)
        listener.hear("press buy now")
        plume.end()
        await settle(plume)
        XCTAssertEqual(plume.state.code, "asking")
    }

    func testFinalItemsAskFirst() async {
        let window = Window()
        window.page = PlumePageList(generation: 1, items: [item(0, "Buy now"), item(1, "Pricing")])
        let (plume, listener) = makePlume(window)
        plume.picker = { _, _ in .noAnswer }

        // Return presses.
        await askBuyNow(plume, listener)
        XCTAssertTrue(plume.handle(key(36, "\r")), "Return is Plume's while it asks")
        await settle(plume)
        XCTAssertEqual(window.pressed, ["Buy now"])
        XCTAssertEqual(plume.state, .done("Pressed “Buy now”"))
        XCTAssertFalse(plume.handle(key(36, "\r")), "and only then")

        // Esc leaves it.
        await askBuyNow(plume, listener)
        XCTAssertTrue(plume.handle(key(53, "\u{1b}")))
        XCTAssertEqual(plume.state, .done("Left “Buy now” alone"))
        XCTAssertEqual(window.pressed, ["Buy now"])

        // A spoken yes presses; a spoken no leaves it.
        await askBuyNow(plume, listener)
        await listen(plume, listener)
        listener.hear("yes please")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed, ["Buy now", "Buy now"])
        await askBuyNow(plume, listener)
        await listen(plume, listener)
        listener.hear("no")
        plume.end()
        await settle(plume)
        XCTAssertEqual(plume.state, .done("Left “Buy now” alone"))

        // Other words are a new command, and the question is gone.
        await askBuyNow(plume, listener)
        await listen(plume, listener)
        listener.hear("click pricing")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed, ["Buy now", "Buy now", "Pricing"])
        XCTAssertNil(plume.pendingPress)

        // Typing or clicking elsewhere ends the question; the key or click goes on as usual.
        await askBuyNow(plume, listener)
        XCTAssertFalse(plume.handle(key(0, "a")), "the key goes on")
        XCTAssertEqual(plume.state, .done("Left “Buy now” alone"))
        XCTAssertFalse(plume.handle(key(36, "\r")), "a later Return is the page's")
        await askBuyNow(plume, listener)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        XCTAssertFalse(plume.handle(click))
        XCTAssertNil(plume.pendingPress)

        // The microphone fails while answering: the question ends with it.
        await askBuyNow(plume, listener)
        listener.nextStartFailure = .microphoneDenied
        plume.begin()
        for _ in 0..<200 where plume.state.isBusy { await Task.yield() }
        XCTAssertNil(plume.pendingPress, "no stale question left to answer")
        XCTAssertEqual(window.pressed.count, 3)

        // Nobody answers: left alone, and a later "yes" presses nothing.
        plume.askTimeout = 0.05
        await askBuyNow(plume, listener)
        let leftAlone = await waitUntil { plume.state == .done("Left “Buy now” alone") }
        XCTAssertTrue(leftAlone, "no answer in time leaves it alone, got \(plume.state)")
        await listen(plume, listener)
        listener.hear("yes")
        plume.end()
        await settle(plume)
        XCTAssertEqual(window.pressed.count, 3, "an old question can't be answered")
    }

    func testAskingMyAgentHandsTheWordsOver() async {
        XCTAssertEqual(PlumeIntentParser.parse("Ask my agent to find a cheap flight to Tokyo."),
                       .handOff("Find a cheap flight to Tokyo"))
        XCTAssertEqual(PlumeIntentParser.parse("hey plume, tell the agent compare these two laptops"),
                       .handOff("Compare these two laptops"))
        XCTAssertEqual(PlumeIntentParser.parse("agent, summarise my open tabs about React"),
                       .handOff("Summarise my open tabs about React"))
        XCTAssertEqual(PlumeIntentParser.parse("open the agent pane"), .command(.toggleAgentPane), "a command stays one")
        XCTAssertEqual(PlumeIntentParser.answer("Yes, do it"), nil, "only a plain yes")
        XCTAssertEqual(PlumeIntentParser.answer("go ahead"), true)
        XCTAssertEqual(PlumeIntentParser.answer("never mind"), false)

        let window = Window()
        let (plume, listener) = makePlume(window)
        await listen(plume, listener)
        listener.hear("ask my agent to plan a weekend in Lisbon")
        plume.end()
        XCTAssertEqual(window.handedOff, ["Plan a weekend in Lisbon"])
        XCTAssertEqual(plume.state.code, "done")
        window.agentReady = false
        await listen(plume, listener)
        listener.hear("ask my agent to plan a weekend in Lisbon")
        plume.end()
        XCTAssertEqual(plume.state, .confused("Set up an agent first, then ask again"))
    }
}
