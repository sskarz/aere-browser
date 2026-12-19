@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Unit tier, Cue 2026-12-18) What spoken sentences mean (`CueIntentParser`) and how a turn runs
/// (`CueController` with the scripted listener and a recording window). The real microphone and recognizer are
/// play-tested on the Mac mini; the window wiring is in `CueE2ETests`.
@MainActor
final class CueUnitTests: AereUnitTestCase {
    private let work = UUID()
    private let home = UUID()
    private var spaces: [(id: UUID, name: String)] { [(id: work, name: "Work"), (id: home, name: "Home Stuff")] }

    // MARK: Parser

    func testAereCommandsAreMatchedAsWholeSentences() {
        let cases: [(String, BrowserShortcut)] = [
            ("new tab", .newTab),
            ("Open a new tab", .newTab),
            ("Could you open a new tab for me, please?", .newTab),
            ("hey cue close this tab", .closeTab),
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
            XCTAssertEqual(CueIntentParser.parse(words, spaces: spaces), .command(shortcut), words)
        }
    }

    func testACommandInsideALongerSentenceIsNotThatCommand() {
        XCTAssertNotEqual(CueIntentParser.parse("close the tab with my bank in it"), .command(.closeTab))
        XCTAssertNotEqual(CueIntentParser.parse("print the second page only"), .command(.print))
        XCTAssertEqual(CueIntentParser.parse("tab 12"), .unknown("tab 12"))
    }

    func testSpacesSitesAndSearches() {
        XCTAssertEqual(CueIntentParser.parse("switch to work", spaces: spaces), .switchSpace(work, name: "Work"))
        XCTAssertEqual(CueIntentParser.parse("go to the Work space", spaces: spaces), .switchSpace(work, name: "Work"))
        XCTAssertEqual(CueIntentParser.parse("open home stuff", spaces: spaces), .switchSpace(home, name: "Home Stuff"))
        XCTAssertEqual(CueIntentParser.parse("open github dot com"), .open(URL(string: "https://github.com")!))
        XCTAssertEqual(CueIntentParser.parse("go to gmail"), .open(URL(string: "https://mail.google.com")!))
        XCTAssertEqual(CueIntentParser.parse("open hacker news"), .open(URL(string: "https://news.ycombinator.com")!))
        XCTAssertEqual(CueIntentParser.parse("go to sleep"), .search("sleep"), "one unknown word is searched, never guessed")
        XCTAssertEqual(CueIntentParser.parse("switch to work"), .search("work"), "no Work Space: searched, not work.com")
        XCTAssertEqual(CueIntentParser.parse("take me to news.ycombinator.com"),
                       .open(URL(string: "https://news.ycombinator.com")!))
        XCTAssertEqual(CueIntentParser.parse("search for kind of blue vinyl"), .search("kind of blue vinyl"))
        XCTAssertEqual(CueIntentParser.parse("google weather tomorrow"), .search("weather tomorrow"))
        XCTAssertEqual(CueIntentParser.parse("open the best pizza near me"), .search("best pizza near me"))
    }

    func testNothingToDoIsUnknownNeverAGuess() {
        XCTAssertEqual(CueIntentParser.parse(""), .unknown(""))
        XCTAssertEqual(CueIntentParser.parse("please"), .unknown("please"))
        XCTAssertEqual(CueIntentParser.parse("what a lovely day"), .unknown("what a lovely day"))
    }

    // MARK: Controller

    private final class Window: CueActing {
        var cueSpaces: [(id: UUID, name: String)] = []
        var cueIsPrivate = false
        var performed: [BrowserShortcut] = []
        var switched: [UUID] = []
        var opened: [URL] = []
        var shown: [CueState] = []
        var performs = true
        func cuePerform(_ shortcut: BrowserShortcut) -> Bool {
            performed.append(shortcut)
            return performs
        }
        func cueSwitchSpace(_ id: UUID) { switched.append(id) }
        func cueOpen(_ url: URL) { opened.append(url) }
        func cueShow(_ state: CueState) { shown.append(state) }

        var page: CuePageList? = CuePageList(generation: 1, items: [])
        var pressed: [String] = []
        var scrolled: [CueScroll] = []
        var scrollResult = CueScrollResult.moved
        var handedOff: [String] = []
        var agentReady = true
        func cueHandOff(_ request: String) -> Bool {
            guard agentReady else { return false }
            handedOff.append(request)
            return true
        }
        /// Run while Cue reads the page / while the page answers a press (to stop the turn in the middle).
        var whileReading: (() -> Void)?
        var whilePressing: (() -> Void)?
        func cueScroll(_ scroll: CueScroll) async -> CueScrollResult {
            scrolled.append(scroll)
            return scrollResult
        }
        func cuePageItems() async -> CuePageList? {
            whileReading?()
            return page
        }
        func cuePress(_ item: CuePageItem, in list: CuePageList, stillWanted: @escaping () -> Bool) async -> CuePressResult {
            guard stillWanted() else { return .stopped }
            whilePressing?()
            guard stillWanted() else { return .stopped }  // the window checks again right before the click
            pressed.append(item.name)
            return list.generation == page?.generation ? .pressed : .gone
        }
    }

    private func makeCue(_ window: Window) -> (CueController, CueScriptedListener) {
        AereSettings.shared.setAIEnabled(true)
        AereSettings.shared.setAIFeature(.voiceControl, true)
        let listener = CueScriptedListener()
        let cue = CueController(listener: listener)
        cue.owner = window
        cue.voiceOverIsOn = { false }
        cue.resultLinger = 60
        cue.refresh()
        return (cue, listener)
    }

    private func listen(_ cue: CueController, _ listener: CueScriptedListener) async {
        cue.begin()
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
        let cue = CueController(listener: CueScriptedListener())
        cue.owner = window
        cue.refresh()
        XCTAssertEqual(cue.state, .off)
        AereSettings.shared.setAIFeature(.voiceControl, true)
        XCTAssertEqual(cue.state, .resting, "the Settings switch shows Cue at once")
        AereSettings.shared.setAIEnabled(false)
        XCTAssertEqual(cue.state, .off, "AI off hides it")
        AereSettings.shared.setAIEnabled(true)
        window.cueIsPrivate = true
        cue.refresh()
        XCTAssertEqual(cue.state, .off, "never in a private window")
    }

    func testATurnShowsTheWordsThenActs() async {
        let window = Window()
        let (cue, listener) = makeCue(window)
        await listen(cue, listener)
        listener.hear("open a")
        XCTAssertEqual(cue.state, .listening("open a"))
        listener.hear("open a new tab")
        cue.end()
        XCTAssertEqual(window.performed, [.newTab])
        XCTAssertEqual(cue.state, .done("New Tab"))
        XCTAssertEqual(cue.lastIntent, .command(.newTab))
        XCTAssertEqual(window.shown.map(\.code), ["resting", "listening", "listening", "listening", "thinking", "done"])
    }

    func testSpacesSitesSearchesAndNotUnderstood() async {
        let window = Window()
        let work = UUID()
        window.cueSpaces = [(id: work, name: "Work")]
        let (cue, listener) = makeCue(window)
        await listen(cue, listener)
        listener.hear("switch to work")
        cue.end()
        XCTAssertEqual(window.switched, [work])
        await listen(cue, listener)
        listener.hear("search for kind of blue")
        cue.end()
        XCTAssertEqual(window.opened.first?.absoluteString.contains("kind+of+blue"), true)
        await listen(cue, listener)
        listener.hear("what a lovely day")
        cue.end()
        guard case .confused = cue.state else { return XCTFail("expected confused, got \(cue.state)") }
        await listen(cue, listener)
        cue.end()
        XCTAssertEqual(cue.state, .confused("I didn't hear anything"))
        window.performs = false
        await listen(cue, listener)
        listener.hear("go back")
        cue.end()
        guard case .confused = cue.state else { return XCTFail("a command the window refused says so") }
    }

    func testEscStopsAndNothingRuns() async {
        let window = Window()
        let (cue, listener) = makeCue(window)
        await listen(cue, listener)
        listener.hear("close this tab")
        let esc = try? XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "\u{1b}",
                                                  charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertEqual(esc.map { cue.handle($0) }, true, "Esc is Cue's while it listens")
        XCTAssertEqual(cue.state, .done("Stopped"))
        XCTAssertFalse(listener.isListening)
        XCTAssertTrue(window.performed.isEmpty, "nothing ran")
    }

    func testHoldingControlOptionTalksAndOtherKeysCancelQuietly() async {
        let window = Window()
        let (cue, listener) = makeCue(window)
        cue.minimumHold = 0
        func flags(_ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)!
        }
        XCTAssertFalse(cue.handle(flags([.control, .option])), "flags always go on to the window")
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        listener.hear("new tab")
        XCTAssertFalse(cue.handle(flags([])))
        XCTAssertEqual(window.performed, [.newTab], "letting go acts")

        _ = cue.handle(flags([.control, .option]))
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0,
                                   windowNumber: 0, context: nil, characters: "t", charactersIgnoringModifiers: "t",
                                   isARepeat: false, keyCode: 17)!
        XCTAssertFalse(cue.handle(key), "a ⌃⌥ shortcut goes through")
        XCTAssertEqual(cue.state, .resting, "and ends listening quietly")
        _ = cue.handle(flags([]))
        XCTAssertEqual(window.performed, [.newTab], "nothing more ran")
    }

    func testAddedModifiersResigningKeyAndVoiceOverNeverTalk() async {
        let window = Window()
        let (cue, listener) = makeCue(window)
        cue.minimumHold = 0
        func flags(_ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)!
        }
        _ = cue.handle(flags([.control, .option]))
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        listener.hear("close tab")
        _ = cue.handle(flags([.control, .option, .command]))
        XCTAssertEqual(cue.state, .resting, "⌃⌥⌘ is a shortcut, not the end of a sentence")
        _ = cue.handle(flags([.control, .option]))
        for _ in 0..<200 where !listener.isListening { await Task.yield() }
        listener.hear("close tab")
        cue.windowResignedKey()
        XCTAssertEqual(cue.state, .resting, "the release would never arrive")
        _ = cue.handle(flags([]))
        cue.voiceOverIsOn = { true }
        _ = cue.handle(flags([.control, .option]))
        XCTAssertEqual(cue.state, .resting, "⌃⌥ is VoiceOver's key")
        _ = cue.handle(flags([]))
        XCTAssertTrue(window.performed.isEmpty, "nothing ran")
    }

    func testAMicrophoneFailureIsSaidPlainly() async {
        let window = Window()
        let (cue, listener) = makeCue(window)
        listener.nextStartFailure = .microphoneDenied
        cue.begin()
        for _ in 0..<200 where cue.state.isBusy { await Task.yield() }
        XCTAssertEqual(cue.state, .failed(CueListenFailure.microphoneDenied.line))
    }

    // MARK: Step 2: the page

    private func item(_ index: Int, _ name: String, kind: String = "button", inView: Bool = true,
                      submits: Bool = false, password: Bool = false) -> CuePageItem {
        CuePageItem(index: index, name: name, kind: kind, inView: inView, submitsForm: submits, inPasswordForm: password)
    }

    func testScrollAndPressSentences() {
        XCTAssertEqual(CueIntentParser.parse("scroll down"), .scroll(.down))
        XCTAssertEqual(CueIntentParser.parse("Page up please"), .scroll(.up))
        XCTAssertEqual(CueIntentParser.parse("go to the top"), .scroll(.top))
        XCTAssertEqual(CueIntentParser.parse("scroll to the bottom of the page"), .scroll(.bottom))
        XCTAssertEqual(CueIntentParser.parse("click sign in"), .press("sign in"))
        XCTAssertEqual(CueIntentParser.parse("Click on the Sign In button"), .press("sign in"))
        XCTAssertEqual(CueIntentParser.parse("tap next"), .press("next"))
        XCTAssertEqual(CueIntentParser.parse("open the pricing link"), .press("pricing"))
        XCTAssertEqual(CueIntentParser.parse("hit refresh"), .command(.reload), "an Aere command by its name")
        XCTAssertEqual(CueIntentParser.parse("select the second tab"), .command(.selectTab(2)))
        XCTAssertEqual(CueIntentParser.parse("open pricing"), .search("pricing"), "no 'link': a site or a search, as before")
    }

    func testMatchingNamesWithoutAModel() {
        let items = [item(0, "Sign in"), item(1, "Sign in to GitHub with a passkey"), item(2, "Pricing", kind: "link"),
                     item(3, "Next", kind: "link"), item(4, "Next", kind: "link", inView: false)]
        XCTAssertEqual(CuePageMatcher.decide("sign in", in: items), .sure(items[0]))
        XCTAssertEqual(CuePageMatcher.decide("the pricing", in: items), .sure(items[2]))
        XCTAssertEqual(CuePageMatcher.decide("next", in: items), .sure(items[3]), "the one on screen")
        guard case .unsure(let close) = CuePageMatcher.decide("github", in: items) else { return XCTFail("not sure") }
        XCTAssertEqual(close.first, items[1], "a word inside a long name is a candidate, not a sure match")
        guard case .none(let onScreen) = CuePageMatcher.decide("log in", in: items) else { return XCTFail("no words match") }
        XCTAssertEqual(onScreen.count, 4, "the model sees the on-screen items only")
    }

    /// What the real recognizer heard on the Mac mini: "sign and" for "sign in", "by now" for "buy now".
    func testMisheardButtonWordsStillMatch() {
        let items = [item(0, "Sign in"), item(1, "Buy now"), item(2, "Checkout"), item(3, "Terms and conditions", kind: "link")]
        XCTAssertEqual(CuePageMatcher.decide("the sign and button", in: items), .sure(items[0]))
        XCTAssertEqual(CuePageMatcher.decide("by now", in: items), .sure(items[1]))
        XCTAssertEqual(CuePageMatcher.decide("check out", in: items), .sure(items[2]))
        XCTAssertEqual(CuePageMatcher.decide("terms and conditions", in: items), .sure(items[3]), "words as heard win")
        XCTAssertEqual(CuePageMatcher.score(target: "sign in", name: "Sign in"), 1)
        XCTAssertLessThan(CuePageMatcher.score(target: "sign and", name: "Sign in"), 1, "a sound-alike scores a little lower")
        // A real word match ranks above a sound-alike: "sign and" with "Sign and send" on the page is never a silent
        // press of "Sign in". Both are close, so the model picks; without one it's "Sign and send" (final, so it asks).
        let docs = [item(0, "Sign in"), item(1, "Sign and send")]
        XCTAssertEqual(CuePageMatcher.decide("sign and", in: docs), .unsure([docs[1], docs[0]]))
        XCTAssertEqual(CuePageMatcher.fallback("sign and", shortlist: [docs[1], docs[0]]), docs[1])
        XCTAssertTrue(docs[1].isFinal)
        // Nor is a weak word match a silent press: on a shop page with "Sort by", a bare "by" is "Sort by" as heard and
        // "Buy now" respelled, so the model picks. A press keeps its closing "now", so the recognizer's "Press by now."
        // reaches the matcher as "by now", which only "Buy now" matches (respelled; final, so it asks first).
        let shop = [item(0, "Sort by"), item(1, "Buy now")]
        XCTAssertEqual(CueIntentParser.parse("Press by now."), .press("by now"))
        XCTAssertEqual(CueIntentParser.parse("press buy now please"), .press("buy now"))
        XCTAssertEqual(CueIntentParser.parse("open a new tab now"), CueIntentParser.parse("open a new tab"), "other commands still drop it")
        XCTAssertEqual(CueIntentParser.parse("hit refresh now"), CueIntentParser.parse("hit refresh"), "still Aere's own command")
        XCTAssertEqual(CueIntentParser.parse("click the back button now"), CueIntentParser.parse("click back"))
        XCTAssertEqual(CueIntentParser.parse("press the buy now button"), .press("buy now"))
        XCTAssertEqual(CueIntentParser.parse("press buy please now"), .press("buy now"))
        XCTAssertEqual(CueIntentParser.parse("click now"), .unknown("click"), "a lone now names nothing")
        let plain = [item(0, "Sign in"), item(1, "Next", kind: "link")]
        XCTAssertEqual(CuePageMatcher.decide("sign in now", in: plain), .sure(plain[0]), "now no name has is dropped")
        // No model: "by" is a guess between "Sort by" (as heard) and "Buy now" (respelled), so nothing is pressed.
        XCTAssertNil(CuePageMatcher.fallback("by", shortlist: [shop[0], shop[1]]))
        XCTAssertEqual(CuePageMatcher.decide("by", in: shop), .unsure([shop[0], shop[1]]))
        XCTAssertEqual(CuePageMatcher.decide("by now", in: shop), .sure(shop[1]))
        XCTAssertEqual(CuePageMatcher.decide("sort by", in: shop), .sure(shop[0]))
    }

    /// The bubble is as wide as its words: the play-test (2026-12-18) showed every line cut 2 pt short ("New…").
    func testTheBubbleFitsItsWords() {
        let cue = CueView()
        for state in [CueState.listening(""), .listening("Click the sign and button."), .done("Pressed “Sign in”"),
                      .asking("Press “Buy now”? Return: yes · Esc: no"), .done("New Tab")] {
            cue.show(state)
            cue.frame = NSRect(x: 0, y: 0, width: cue.preferredWidth(maxWidth: 900), height: CueView.height)
            cue.layoutSubtreeIfNeeded()
            let needed = ceil(cue.lineLabel.intrinsicContentSize.width)
            XCTAssertGreaterThanOrEqual(cue.lineLabel.frame.width, needed, state.line)
        }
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

    /// (SEC-H4) Final is judged on everything the item says (its name, the text on it, its tooltip, uncut), and a name
    /// that disagrees with the text on screen asks, showing the text on screen.
    func testFinalLooksAtTheWholeTextAndDisagreeingNamesAsk() {
        var spoof = item(0, "Next")
        spoof.visibleText = "Buy now"
        XCTAssertTrue(spoof.namesDisagree)
        XCTAssertTrue(spoof.isFinal, "aria \"Next\" on a \"Buy now\" button asks")
        XCTAssertEqual(spoof.askName, "Buy now", "the question names what the person sees")

        var harmless = item(0, "Next")
        harmless.visibleText = "Lorem ipsum"
        XCTAssertTrue(harmless.isFinal, "any disagreement asks")

        let long = String(repeating: "Archive this item for later ", count: 3) + "and then Delete"
        XCTAssertGreaterThan(long.count, 80)
        XCTAssertTrue(long.hasSuffix("Delete"))
        var cut = item(0, String(long.prefix(80)))
        cut.visibleText = long
        XCTAssertFalse(cut.namesDisagree, "the name is the text cut short")
        XCTAssertTrue(cut.isFinal, "a 100-character label ending in Delete is final")
        XCTAssertEqual(cut.askName, long, "the question names the whole text on screen, not the cut name")

        var signIn = item(0, "Sign in", submits: true, password: true)
        signIn.visibleText = "→"
        XCTAssertFalse(signIn.isFinal, "an icon-only sign-in button isn't judged by its arrow")
        var close = item(0, "Close")
        close.inAlert = true
        close.visibleText = "×"
        XCTAssertFalse(close.isFinal, "an alert's × close button isn't judged by its ×")

        var tooltip = item(0, "Go")
        tooltip.title = "Transfer the money"
        XCTAssertTrue(tooltip.isFinal, "its tooltip says what it does")

        var agree = item(0, "Next page")
        agree.visibleText = "Next"
        XCTAssertFalse(agree.namesDisagree, "one's words are in the other's")
        XCTAssertFalse(agree.isFinal)
        var plain = item(0, "Pricing")
        plain.visibleText = "Pricing"
        XCTAssertFalse(plain.isFinal)
        var iconOnly = item(0, "Close dialog")
        iconOnly.visibleText = "×"
        XCTAssertFalse(iconOnly.namesDisagree, "an icon's mark has no words")
        XCTAssertFalse(iconOnly.isFinal)

        // (Nightly review) A short name that only starts the text on screen: the question names what the person sees.
        var more = item(0, "Next")
        more.visibleText = "Next: pay now"
        XCTAssertTrue(more.isFinal)
        XCTAssertEqual(more.askName, "Next: pay now")
        XCTAssertEqual(agree.askName, "Next page", "the name says more than the screen: the name")
    }

    func testADisagreeingNameAsksWithTheTextOnScreen() async {
        let window = Window()
        var spoof = item(0, "Next")
        spoof.visibleText = "Buy now"
        window.page = CuePageList(generation: 9, items: [spoof, item(1, "Pricing")])
        let (cue, listener) = makeCue(window)
        cue.picker = { _, _ in .noAnswer }

        await listen(cue, listener)
        listener.hear("click next")
        cue.end()
        await settle(cue)
        XCTAssertTrue(window.pressed.isEmpty, "not pressed without a yes")
        XCTAssertEqual(cue.state, .asking("Press “Buy now”? Return: yes · Esc: no"))
        cue.answerAsk(false)
        XCTAssertTrue(window.pressed.isEmpty)
        window.page = nil
    }

    private func settle(_ cue: CueController) async {
        for _ in 0..<400 where cue.state.isBusy { await Task.yield() }
    }

    func testPressingAndScrollingThePage() async {
        let window = Window()
        window.page = CuePageList(generation: 7, items: [item(0, "Sign in"), item(1, "Buy now"), item(2, "Pricing")])
        let (cue, listener) = makeCue(window)
        var asked: [String] = []
        cue.picker = { target, _ in asked.append(target); return .noAnswer }

        await listen(cue, listener)
        listener.hear("click sign in")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed, ["Sign in"])
        XCTAssertEqual(cue.state, .done("Pressed “Sign in”"))
        XCTAssertTrue(asked.isEmpty, "a clear match needs no model")

        await listen(cue, listener)
        listener.hear("press buy now")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed, ["Sign in"], "a final item is not pressed without a yes")
        XCTAssertEqual(cue.state.code, "asking")
        XCTAssertEqual(cue.pendingPress?.item.name, "Buy now")
        cue.answerAsk(false)
        XCTAssertEqual(cue.state, .done("Left “Buy now” alone"))
        XCTAssertNil(cue.pendingPress)

        await listen(cue, listener)
        listener.hear("click the frobnicate button")
        cue.end()
        await settle(cue)
        XCTAssertEqual(asked, ["frobnicate"], "no word match: the model is asked")
        XCTAssertEqual(cue.state, .confused("I couldn't find “frobnicate” on this page"))

        await listen(cue, listener)
        listener.hear("scroll down")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.scrolled, [.down])
        XCTAssertEqual(cue.state, .done("Scrolled down"))
        window.scrollResult = .alreadyThere
        await listen(cue, listener)
        listener.hear("go to the bottom")
        cue.end()
        await settle(cue)
        XCTAssertEqual(cue.state, .done("Already at the bottom"))
        window.scrollResult = .cannotScroll
        await listen(cue, listener)
        listener.hear("scroll down")
        cue.end()
        await settle(cue)
        XCTAssertEqual(cue.state, .confused("This page doesn't scroll"))
        window.page = nil
        await listen(cue, listener)
        listener.hear("click pricing")
        cue.end()
        await settle(cue)
        XCTAssertEqual(cue.state, .confused("I can't read this page"))
    }

    func testTheModelPicksOnlyWhenWordsDontSettleIt() async {
        let window = Window()
        let signIn = item(0, "Sign in")
        window.page = CuePageList(generation: 1, items: [signIn, item(1, "Create account")])
        let (cue, listener) = makeCue(window)
        var shown: [[String]] = []
        cue.picker = { _, items in shown.append(items.map(\.name)); return .item(signIn) }
        await listen(cue, listener)
        listener.hear("click log in")
        cue.end()
        await settle(cue)
        XCTAssertEqual(shown, [["Sign in", "Create account"]], "the model saw the on-screen items")
        XCTAssertEqual(window.pressed, ["Sign in"])

        // Two close matches and no model: the best one only when it is a fair match.
        window.page = CuePageList(generation: 2, items: [item(0, "Open settings"), item(1, "Settings and privacy")])
        cue.picker = { _, _ in .noAnswer }
        await listen(cue, listener)
        listener.hear("click settings")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed.last, "Open settings")
        cue.picker = { _, _ in .noneFits }
        await listen(cue, listener)
        listener.hear("click settings")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed.count, 2, "the model said none fits: nothing pressed")

        // Two on-screen items with the same name and no model: pressing either would be a guess.
        window.page = CuePageList(generation: 3, items: [item(0, "Next", kind: "link"), item(1, "Next", kind: "link")])
        cue.picker = { _, _ in .noAnswer }
        await listen(cue, listener)
        listener.hear("click next")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed.count, 2, "twins: nothing pressed")
        XCTAssertEqual(cue.state, .confused("There's more than one “next” here"))
    }

    func testEscWhileLookingPressesNothing() async {
        let window = Window()
        window.page = CuePageList(generation: 1, items: [item(0, "Sign in")])
        let (cue, listener) = makeCue(window)
        window.whileReading = { cue.cancel(quietly: false) }
        await listen(cue, listener)
        listener.hear("click sign in")
        cue.end()
        await settle(cue)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(window.pressed.isEmpty, "stopped while reading: nothing pressed")
        XCTAssertEqual(cue.state, .done("Stopped"))

        // Esc while the page answers the press: the window's last check stops the click.
        window.whileReading = nil
        window.whilePressing = { cue.cancel(quietly: false) }
        await listen(cue, listener)
        listener.hear("click sign in")
        cue.end()
        await settle(cue)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(window.pressed.isEmpty, "stopped while pressing: nothing pressed")
        XCTAssertEqual(cue.state, .done("Stopped"))
    }

    // MARK: Step 3: asking first, handing over

    private func key(_ code: UInt16, _ characters: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func askBuyNow(_ cue: CueController, _ listener: CueScriptedListener) async {
        await listen(cue, listener)
        listener.hear("press buy now")
        cue.end()
        await settle(cue)
        XCTAssertEqual(cue.state.code, "asking")
    }

    func testFinalItemsAskFirst() async {
        let window = Window()
        window.page = CuePageList(generation: 1, items: [item(0, "Buy now"), item(1, "Pricing")])
        let (cue, listener) = makeCue(window)
        cue.picker = { _, _ in .noAnswer }

        // Return presses.
        await askBuyNow(cue, listener)
        XCTAssertTrue(cue.handle(key(36, "\r")), "Return is Cue's while it asks")
        await settle(cue)
        XCTAssertEqual(window.pressed, ["Buy now"])
        XCTAssertEqual(cue.state, .done("Pressed “Buy now”"))
        XCTAssertFalse(cue.handle(key(36, "\r")), "and only then")

        // Esc leaves it.
        await askBuyNow(cue, listener)
        XCTAssertTrue(cue.handle(key(53, "\u{1b}")))
        XCTAssertEqual(cue.state, .done("Left “Buy now” alone"))
        XCTAssertEqual(window.pressed, ["Buy now"])

        // A spoken yes presses; a spoken no leaves it.
        await askBuyNow(cue, listener)
        await listen(cue, listener)
        listener.hear("yes please")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed, ["Buy now", "Buy now"])
        await askBuyNow(cue, listener)
        await listen(cue, listener)
        listener.hear("no")
        cue.end()
        await settle(cue)
        XCTAssertEqual(cue.state, .done("Left “Buy now” alone"))

        // Other words are a new command, and the question is gone.
        await askBuyNow(cue, listener)
        await listen(cue, listener)
        listener.hear("click pricing")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed, ["Buy now", "Buy now", "Pricing"])
        XCTAssertNil(cue.pendingPress)

        // Typing or clicking elsewhere ends the question; the key or click goes on as usual.
        await askBuyNow(cue, listener)
        XCTAssertFalse(cue.handle(key(0, "a")), "the key goes on")
        XCTAssertEqual(cue.state, .done("Left “Buy now” alone"))
        XCTAssertFalse(cue.handle(key(36, "\r")), "a later Return is the page's")
        await askBuyNow(cue, listener)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        XCTAssertFalse(cue.handle(click))
        XCTAssertNil(cue.pendingPress)

        // The microphone fails while answering: the question ends with it.
        await askBuyNow(cue, listener)
        listener.nextStartFailure = .microphoneDenied
        cue.begin()
        for _ in 0..<200 where cue.state.isBusy { await Task.yield() }
        XCTAssertNil(cue.pendingPress, "no stale question left to answer")
        XCTAssertEqual(window.pressed.count, 3)

        // Nobody answers: left alone, and a later "yes" presses nothing.
        cue.askTimeout = 0.05
        await askBuyNow(cue, listener)
        let leftAlone = await waitUntil { cue.state == .done("Left “Buy now” alone") }
        XCTAssertTrue(leftAlone, "no answer in time leaves it alone, got \(cue.state)")
        await listen(cue, listener)
        listener.hear("yes")
        cue.end()
        await settle(cue)
        XCTAssertEqual(window.pressed.count, 3, "an old question can't be answered")
    }

    func testAskingMyAgentHandsTheWordsOver() async {
        XCTAssertEqual(CueIntentParser.parse("Ask my agent to find a cheap flight to Tokyo."),
                       .handOff("Find a cheap flight to Tokyo"))
        XCTAssertEqual(CueIntentParser.parse("hey cue, tell the agent compare these two laptops"),
                       .handOff("Compare these two laptops"))
        XCTAssertEqual(CueIntentParser.parse("agent, summarise my open tabs about React"),
                       .handOff("Summarise my open tabs about React"))
        XCTAssertEqual(CueIntentParser.parse("open the agent pane"), .command(.toggleAgentPane), "a command stays one")
        XCTAssertEqual(CueIntentParser.answer("Yes, do it"), nil, "only a plain yes")
        XCTAssertEqual(CueIntentParser.answer("go ahead"), true)
        XCTAssertEqual(CueIntentParser.answer("never mind"), false)

        let window = Window()
        let (cue, listener) = makeCue(window)
        await listen(cue, listener)
        listener.hear("ask my agent to plan a weekend in Lisbon")
        cue.end()
        XCTAssertEqual(window.handedOff, ["Plan a weekend in Lisbon"])
        XCTAssertEqual(cue.state.code, "done")
        window.agentReady = false
        await listen(cue, listener)
        listener.hear("ask my agent to plan a weekend in Lisbon")
        cue.end()
        XCTAssertEqual(cue.state, .confused("Set up an agent first, then ask again"))
    }
}
