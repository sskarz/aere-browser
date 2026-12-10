@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M15a QA) The Space colour picker against hostile values: hex text (whitespace, other scripts' digits, fullwidth
/// forms, 5–9 digits, a 200,000-character paste), eyedropper answers (nil, NaN, black, white, Display P3) with the
/// 7 : 1 guard, and crossfades interrupted by a Space switch or a closed window (no timer left). From the former
/// AdversarialM15aE2ETests; each body runs as a part of a merged test in SpaceColorE2ETests.swift.
@MainActor
extension SpaceColorE2ETests {
    /// The hex field against whitespace, other scripts' digits, fullwidth forms, `#GGGGGG`, 5–9 digits, empty and a
    /// 200,000-character paste; the eyedropper answering nil, NaN, black, white and out-of-gamut Display P3. Every
    /// resulting tint keeps sidebar text at 7 : 1.
    /// Guards lessons: #314 #315.
    /// Was AdversarialM15aE2ETests.testHexFieldAndEyedropperAgainstHostileValues (#314 #315).
    func hexFieldAndEyedropperAgainstHostileValues() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let home = browser.currentSpace
        _ = try await openTabAndWait(fixtureURL("/page-a"))

        let good: [(String, UInt32)] = [(" #3a7bd5 ", 0x3A7BD5), ("\t3A7BD5\n", 0x3A7BD5), ("#fff", 0xFFFFFF),
                                        ("000", 0x000000), ("#000000", 0)]
        for (text, value) in good { XCTAssertEqual(SpaceColorPickerCard.parseHex(text)?.hex, value, text.debugDescription) }
        let bad = ["", "#", "##3A7BD5", "#GGGGGG", "#3A7BD", "#3A7BD5F", "#3A7BD5FF", "#3A7BD5FFF", "#3A 7BD5",
                   "0x3A7BD5", "+3A7BD5", "-3A7BD", "＃３Ａ７ＢＤ５", "３Ａ７", "٣٣٣٣٣٣", "३३३", "#3A7BD5\u{0}",
                   "#\u{202E}3A7BD5", "#3A7BD５", "rgb(1,2,3)", String(repeating: "A", count: 200_000)]
        for text in bad {
            XCTAssertNil(SpaceColorPickerCard.parseHex(text), "\(text.prefix(20).debugDescription) is no colour")
        }

        try chooseMenuItem("aere.menu.editSpaceColor", for: .space(home.id), in: browser)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorPicker", in: window) as? SpaceColorPickerCard)
        let field = card.hexBox.field
        let error = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorHexError", in: window) as? NSTextField)

        // Typing fullwidth or other scripts' digits complains at once, as Return would.
        for text in ["３Ａ７", "٣٣", "#3A7BD5F"] {
            field.stringValue = ""
            driver.typeText(text, into: field)
            XCTAssertFalse(error.isHidden, "\(text) shows the error while typing")
        }

        // Return refuses every bad value (counted beep, nothing changes), including a huge paste, quickly.
        let refused = card.refusedHexCount
        let before = card.color
        for text in bad {
            field.stringValue = text
            let started = Date()
            XCTAssertFalse(card.applyHexField())
            XCTAssertLessThan(Date().timeIntervalSince(started), 1, "Refusing \(text.count) characters is quick")
        }
        XCTAssertEqual(card.refusedHexCount, refused + bad.count)
        XCTAssertEqual(card.color, before)
        XCTAssertFalse(error.isHidden)

        // The eyedropper: nil changes nothing; a NaN colour is ignored or clamped, never a crash.
        var answer: NSColor? = nil
        SpaceColorPickerCard.colorSamplerHook = { reply in reply(answer) }
        let eyedropper = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorEyedropper", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorEyedropper", in: window))
        XCTAssertEqual(card.color, before)
        answer = NSColor(srgbRed: .nan, green: .nan, blue: .nan, alpha: 1)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorEyedropper", in: window))
        XCTAssertTrue((card.stops.first.map { $0.hue.isFinite && $0.saturation.isFinite }) ?? true, "\(card.stops)")
        XCTAssertFalse(field.stringValue.lowercased().contains("nan"))
        _ = eyedropper

        // Black, white, P3 red / green beyond sRGB and an extended-range colour: the 7 : 1 guard holds for each,
        // in light and dark, at every intensity.
        let extremes: [(String, NSColor)] = [
            ("black", NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)),
            ("white", NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)),
            ("p3 red", NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)),
            ("p3 green", NSColor(displayP3Red: 0, green: 1, blue: 0, alpha: 1)),
            ("extended", NSColor(colorSpace: .extendedSRGB, components: [1.6, -0.4, 2.2, 1], count: 4)),
        ]
        for (label, color) in extremes {
            answer = color
            XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorEyedropper", in: window))
            let main = try XCTUnwrap(card.stops.first, label)
            XCTAssertTrue(main.hue.isFinite && (0...1).contains(main.saturation), "\(label): \(main)")
            XCTAssertNotNil(SpaceColorPickerCard.parseHex(field.stringValue), "\(label): the field shows a hex (\(field.stringValue))")
            for intensity in [0.0, 0.5, 1.0] {
                let probe = SpaceColor(stops: [main], intensity: intensity)
                XCTAssertGreaterThanOrEqual(probe.tint(probe.stops[0], dark: false).contrast(with: SpaceColor.lightInk),
                                            SpaceColor.minimumContrast - 0.01, "\(label) light \(intensity)")
                XCTAssertGreaterThanOrEqual(probe.tint(probe.stops[0], dark: true).contrast(with: SpaceColor.darkInk),
                                            SpaceColor.minimumContrast - 0.01, "\(label) dark \(intensity)")
            }
        }
        XCTAssertFalse(NSApp.isActive)
    }

    /// A fade interrupted by another Space switch hands over to one timer; a window closed mid-fade leaves no timer;
    /// after any fade nothing keeps ticking.
    /// Guards lessons: #309.
    /// Was AdversarialM15aE2ETests.testFadesInterruptedByASwitchOrAClosedWindowLeaveNoTimer (#309).
    func fadesInterruptedByASwitchOrAClosedWindowLeaveNoTimer() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let green = try workspace.createSpace(name: "Green", theme: .green)
        let blue = try workspace.createSpace(name: "Blue", theme: .blue)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let transition = browser.rootView.colorTransition
        SpaceColorTransition.animatesUnderTests = true

        browser.switchToSpace(green.id)
        XCTAssertTrue(transition.isRunning)
        try await Task.sleep(for: .milliseconds(120))
        browser.switchToSpace(blue.id)
        XCTAssertTrue(transition.isRunning)
        XCTAssertEqual(transition.from, SpaceLook(theme: .green, color: nil), "The look it was fading to fades out")
        XCTAssertEqual(transition.alpha, 1)
        let ended = await waitUntil(timeout: 3) { !transition.isRunning }
        XCTAssertTrue(ended)
        let frames = transition.frameCount
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(transition.frameCount, frames, "No frames after the fade")
        XCTAssertNil(browser.rootView.sidebar.colorFade)
        XCTAssertNil(browser.rootView.bezel.colorFade)
        browser.switchToSpace(home.id)
        _ = await waitUntil(timeout: 3) { !transition.isRunning }

        // A second window closed in the middle of its fade: the fade ends with the window.
        let other = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let otherTransition = other.rootView.colorTransition
        other.switchToSpace(green.id)
        XCTAssertTrue(otherTransition.isRunning)
        other.window?.close()
        XCTAssertFalse(otherTransition.isRunning, "Closing the window ends its fade (no timer left running)")
        let otherFrames = otherTransition.frameCount
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(otherTransition.frameCount, otherFrames)
        _ = window
        XCTAssertFalse(NSApp.isActive)
    }
}
