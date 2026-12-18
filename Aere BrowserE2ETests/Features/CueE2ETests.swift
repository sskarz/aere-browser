@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Cue, 2026-12-18) Voice control in a real browser window: the mascot follows the Settings switch, ⌃⌥ and Esc come
/// through the window's `sendEvent`, and a spoken command runs through the same path as its key. The words come from
/// `CueScriptedListener` (the microphone is never touched under tests); the parser and the turn's states are in
/// `CueUnitTests`. The real recognizer is play-tested on the Mac mini (docs/features/cue-voice.md).
@MainActor
final class CueE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AereSettings.shared.defaults.removeObject(forKey: AIFeature.voiceControl.defaultsKey)
        try super.tearDownWithError()
    }

    private func flags(_ flags: NSEvent.ModifierFlags, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: false, keyCode: 59)!
    }

    private func escape(in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                         charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    }

    func testCueFollowsTheSwitchAndRunsASpokenCommandThroughTheWindow() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        let cue = browser.cue
        let listener = try XCTUnwrap(cue.listener as? CueScriptedListener, "never the microphone under tests")
        cue.minimumHold = 0
        cue.voiceOverIsOn = { false }
        cue.resultLinger = 60
        let view = try XCTUnwrap(driver.findView(identifier: "aere.cue", in: window))
        XCTAssertTrue(browser.rootView.cue.isHidden, "off by default")
        XCTAssertEqual(cue.state, .off)

        AereSettings.shared.setAIEnabled(true)
        AereSettings.shared.setAIFeature(.voiceControl, true)
        XCTAssertFalse(browser.rootView.cue.isHidden, "the switch shows Cue at once")
        XCTAssertEqual(view.accessibilityValue() as? String, "resting")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(browser.rootView.cue.frame.width, 0, "laid out on the page card")

        // Hold ⌃⌥, talk, let go: a new tab (the tab itself, not the Command Bar ⌘T opens).
        let before = browser.workspace.visibleTabItems(in: browser.currentSpace).count
        window.sendEvent(flags([.control, .option], in: window))
        let started = await waitUntil { listener.isListening }
        XCTAssertTrue(started)
        listener.hear("open a new")
        XCTAssertEqual(browser.rootView.cue.lineLabel.stringValue, "open a new", "words show as they come")
        listener.hear("open a new tab")
        window.sendEvent(flags([], in: window))
        XCTAssertEqual(cue.lastIntent, .command(.newTab))
        let opened = await waitUntil { browser.workspace.visibleTabItems(in: browser.currentSpace).count == before + 1 }
        XCTAssertTrue(opened, "the spoken command opened a tab")
        XCTAssertEqual(view.accessibilityValue() as? String, "done")
        XCTAssertEqual(browser.rootView.cue.lineLabel.stringValue, "New Tab")

        // Esc while listening stops everything; nothing runs.
        let tabs = browser.workspace.visibleTabItems(in: browser.currentSpace).count
        window.sendEvent(flags([.control, .option], in: window))
        _ = await waitUntil { listener.isListening }
        listener.hear("close this tab")
        window.sendEvent(escape(in: window))
        XCTAssertEqual(cue.state, .done("Stopped"))
        window.sendEvent(flags([], in: window))
        XCTAssertEqual(browser.workspace.visibleTabItems(in: browser.currentSpace).count, tabs, "nothing was closed")

        // Turning the switch off hides it again.
        AereSettings.shared.setAIFeature(.voiceControl, false)
        XCTAssertTrue(browser.rootView.cue.isHidden)
        XCTAssertEqual(cue.state, .off)
    }

    /// (Steps 2 and 3) "click sign in" really clicks the page's button (a real click: the page's handler sees a trusted
    /// event), a final item ("Buy now") asks first and Return presses it, and "scroll down" scrolls.
    func testCuePressesAButtonAndScrollsTheShownPage() async throws {
        fixtureServer.registerRoute("/cue/page") { _ in
            .html("""
            <!doctype html><html><head><title>Cue page</title></head>
            <body style="height: 4000px; margin: 40px">
            <button id="signin" onclick="document.title = event.isTrusted ? 'signed in (real click)' : 'signed in (script)'">Sign in</button>
            <button id="buy" onclick="document.title = 'bought'">Buy now</button>
            <a href="#pricing">Pricing</a>
            </body></html>
            """)
        }
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/cue/page"))
        let webView = try webView(of: tab)
        let cue = browser.cue
        let listener = try XCTUnwrap(cue.listener as? CueScriptedListener)
        cue.voiceOverIsOn = { false }
        cue.resultLinger = 60
        cue.picker = { _, _ in .noAnswer }  // never the model under tests
        AereSettings.shared.setAIEnabled(true)
        AereSettings.shared.setAIFeature(.voiceControl, true)

        func say(_ words: String) async {
            cue.begin()
            _ = await waitUntil { listener.isListening }
            listener.hear(words)
            cue.end()
            _ = await waitUntil(timeout: 5) { !cue.state.isBusy }
        }

        await say("click the sign in button")
        XCTAssertEqual(cue.state, .done("Pressed “Sign in”"))
        let pressed = await waitUntil { tab.state.title == "signed in (real click)" }
        XCTAssertTrue(pressed, "a real click reached the page's button, got title \(tab.state.title)")

        await say("press buy now")
        XCTAssertEqual(cue.state.code, "asking", "a final item asks first")
        XCTAssertNotEqual(tab.state.title, "bought")
        let window = try XCTUnwrap(browser.window)
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                          isARepeat: false, keyCode: 36)!)
        let bought = await waitUntil { tab.state.title == "bought" }
        XCTAssertTrue(bought, "Return said yes: pressed for real")

        await say("scroll down")
        XCTAssertEqual(cue.state, .done("Scrolled down"))
        let scrolled = await waitUntilAsync {
            ((try? await self.evaluateJavaScript("window.scrollY", in: webView)) as? NSNumber)?.doubleValue ?? 0 > 100
        }
        XCTAssertTrue(scrolled, "the page scrolled")
    }
}
