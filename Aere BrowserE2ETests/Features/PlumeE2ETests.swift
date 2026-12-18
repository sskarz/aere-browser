@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Plume, 2026-12-18) Voice control in a real browser window: the mascot follows the Settings switch, ⌃⌥ and Esc come
/// through the window's `sendEvent`, and a spoken command runs through the same path as its key. The words come from
/// `PlumeScriptedListener` (the microphone is never touched under tests); the parser and the turn's states are in
/// `PlumeUnitTests`. The real recognizer is play-tested on the Mac mini (docs/features/plume-voice.md).
@MainActor
final class PlumeE2ETests: AereE2ETestCase {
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

    func testPlumeFollowsTheSwitchAndRunsASpokenCommandThroughTheWindow() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        let plume = browser.plume
        let listener = try XCTUnwrap(plume.listener as? PlumeScriptedListener, "never the microphone under tests")
        plume.minimumHold = 0
        plume.voiceOverIsOn = { false }
        plume.resultLinger = 60
        let view = try XCTUnwrap(driver.findView(identifier: "aere.plume", in: window))
        XCTAssertTrue(browser.rootView.plume.isHidden, "off by default")
        XCTAssertEqual(plume.state, .off)

        AereSettings.shared.setAIEnabled(true)
        AereSettings.shared.setAIFeature(.voiceControl, true)
        XCTAssertFalse(browser.rootView.plume.isHidden, "the switch shows Plume at once")
        XCTAssertEqual(view.accessibilityValue() as? String, "resting")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(browser.rootView.plume.frame.width, 0, "laid out on the page card")

        // Hold ⌃⌥, talk, let go: a new tab (the tab itself, not the Command Bar ⌘T opens).
        let before = browser.workspace.visibleTabItems(in: browser.currentSpace).count
        window.sendEvent(flags([.control, .option], in: window))
        let started = await waitUntil { listener.isListening }
        XCTAssertTrue(started)
        listener.hear("open a new")
        XCTAssertEqual(browser.rootView.plume.lineLabel.stringValue, "open a new", "words show as they come")
        listener.hear("open a new tab")
        window.sendEvent(flags([], in: window))
        XCTAssertEqual(plume.lastIntent, .command(.newTab))
        let opened = await waitUntil { browser.workspace.visibleTabItems(in: browser.currentSpace).count == before + 1 }
        XCTAssertTrue(opened, "the spoken command opened a tab")
        XCTAssertEqual(view.accessibilityValue() as? String, "done")
        XCTAssertEqual(browser.rootView.plume.lineLabel.stringValue, "New Tab")

        // Esc while listening stops everything; nothing runs.
        let tabs = browser.workspace.visibleTabItems(in: browser.currentSpace).count
        window.sendEvent(flags([.control, .option], in: window))
        _ = await waitUntil { listener.isListening }
        listener.hear("close this tab")
        window.sendEvent(escape(in: window))
        XCTAssertEqual(plume.state, .done("Stopped"))
        window.sendEvent(flags([], in: window))
        XCTAssertEqual(browser.workspace.visibleTabItems(in: browser.currentSpace).count, tabs, "nothing was closed")

        // Turning the switch off hides it again.
        AereSettings.shared.setAIFeature(.voiceControl, false)
        XCTAssertTrue(browser.rootView.plume.isHidden)
        XCTAssertEqual(plume.state, .off)
    }
}
