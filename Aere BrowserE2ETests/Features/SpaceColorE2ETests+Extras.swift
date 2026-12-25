@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// M15a / Space colour extras: the hex field (validation, short and long forms, Return applies, a bad value changes
/// nothing), the eyedropper (a test hook answers instead of NSColorSampler; without one the test host shows
/// nothing), and the crossfade between Space looks (≤ 30 fps, finished at once under the test host and under
/// Reduce Motion, only for Space switches and applied colours).
@MainActor
extension SpaceColorE2ETests {
    func picker(in window: NSWindow) throws -> SpaceColorPickerCard {
        try XCTUnwrap(driver.findView(identifier: "aere.spaceColorPicker", in: window) as? SpaceColorPickerCard,
                      "Expected the colour picker")
    }

    private func assertStop(_ stop: SpaceColor.Stop?, rgb: UInt32, file: StaticString = #filePath, line: UInt = #line) {
        guard let stop else { return XCTFail("No main colour", file: file, line: line) }
        let hsb = SpaceRGB(hex: rgb).hsb
        var dh = abs(stop.hue - hsb.h).truncatingRemainder(dividingBy: 1)
        dh = min(dh, 1 - dh)
        XCTAssertLessThan(dh, 0.005, "hue \(stop.hue) ≠ \(hsb.h)", file: file, line: line)
        XCTAssertEqual(stop.saturation, hsb.s, accuracy: 0.005, file: file, line: line)
    }

    /// The colour of the left bezel (the frame around the page).
    func frameColor(in window: NSWindow) throws -> NSColor {
        let root = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: root))
        let scale = CGFloat(bitmap.pixelsWide) / root.bounds.width
        return try XCTUnwrap(driver.srgbColor(in: bitmap, x: Int(3 * scale), y: Int(root.bounds.height / 2 * scale)))
    }

    func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
    }

    func hexFieldAndEyedropperSetTheMainColour() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let home = browser.currentSpace
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let bezel = try XCTUnwrap(driver.findView(identifier: "aere.spaceBezel", in: window))
        try chooseMenuItem("aere.menu.editSpaceColor", for: .space(home.id), in: browser)
        let card = try picker(in: window)
        let field = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorHex", in: window) as? NSTextField)
        let error = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorHexError", in: window) as? NSTextField)
        XCTAssertTrue(field === card.hexBox.field)
        XCTAssertEqual(field.stringValue, "", "An empty pad has no hex")
        XCTAssertTrue(error.isHidden)
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceColorEyedropper", in: window))

        // Typing: characters that can never be a colour complain at once; a partial value doesn't.
        driver.typeText("#3G", into: field)
        XCTAssertFalse(error.isHidden)
        XCTAssertEqual(error.stringValue, "Use #RRGGBB or #RGB")
        driver.typeText("#3A7B", into: field)
        XCTAssertTrue(error.isHidden, "A colour being typed is fine")
        driver.typeText("#3A7BD5FF", into: field)
        XCTAssertFalse(error.isHidden, "More than six digits")

        // Return with an incomplete value: refused, nothing changes.
        driver.typeText("#3A7B", into: field)
        let beeps = AereSound.silencedBeeps
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        XCTAssertFalse(error.isHidden)
        XCTAssertEqual(card.refusedHexCount, 1)
        XCTAssertEqual(AereSound.silencedBeeps, beeps + 1)
        XCTAssertTrue(card.stops.isEmpty)
        XCTAssertNotNil(try picker(in: window), "Return in the hex field doesn't close the card")
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)

        // A full value: the main colour takes its hue and saturation; the window previews it.
        driver.typeText("#3A7BD5", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        XCTAssertTrue(error.isHidden)
        XCTAssertEqual(card.stops.count, 1)
        assertStop(card.stops.first, rgb: 0x3A7BD5)
        XCTAssertEqual(field.stringValue, "#3A7BD5")
        XCTAssertEqual(bezel.accessibilityValue() as? String, "custom")
        XCTAssertTrue(card.lastChangeFades, "An applied colour crossfades")
        saveSnapshot(of: card, "m15a-space-colour-hex")

        // Short and lower-case forms, with spaces around; a second colour keeps its harmony with the new main one.
        try XCTUnwrap(card.pad).addButton.performClick(nil)
        XCTAssertEqual(card.stops.count, 2)
        driver.typeText("  f60 ", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        assertStop(card.stops.first, rgb: 0xFF6600)
        XCTAssertEqual(card.stops.count, 2)
        XCTAssertEqual(field.stringValue, "#FF6600")
        driver.typeText("00a86b", into: field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field))
        assertStop(card.stops.first, rgb: 0x00A86B)
        XCTAssertNil(SpaceColorPickerCard.parseHex("#12345"))
        XCTAssertNil(SpaceColorPickerCard.parseHex("##123"))
        XCTAssertNil(SpaceColorPickerCard.parseHex(""))
        XCTAssertEqual(SpaceColorPickerCard.parseHex("#abc")?.hexString, "#AABBCC")

        // Eyedropper: under the test host with no hook nothing is shown and nothing changes.
        let before = card.stops
        let refused = SpaceColorPickerCard.refusedSamplerRuns
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorEyedropper", in: window))
        XCTAssertEqual(SpaceColorPickerCard.refusedSamplerRuns, refused + 1)
        XCTAssertEqual(card.stops, before)
        // A hook answers like NSColorSampler: a picked colour becomes the main one; a cancel (nil) changes nothing.
        var asked = 0
        SpaceColorPickerCard.colorSamplerHook = { answer in
            asked += 1
            answer(NSColor(srgbRed: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        }
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorEyedropper", in: window))
        XCTAssertEqual(asked, 1)
        assertStop(card.stops.first, rgb: 0x33994D)
        XCTAssertEqual(field.stringValue, "#33994D")
        // A colour in another colour space (Display P3) is converted to sRGB first.
        SpaceColorPickerCard.colorSamplerHook = { answer in answer(NSColor(displayP3Red: 0.9, green: 0.2, blue: 0.2, alpha: 1)) }
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorEyedropper", in: window))
        let p3 = try XCTUnwrap(NSColor(displayP3Red: 0.9, green: 0.2, blue: 0.2, alpha: 1).usingColorSpace(.sRGB))
        XCTAssertEqual(card.stops.first?.hue ?? -1, SpaceRGB(r: p3.redComponent, g: p3.greenComponent, b: p3.blueComponent).hsb.h,
                       accuracy: 0.005)
        let picked = card.stops
        SpaceColorPickerCard.colorSamplerHook = { answer in answer(nil) }
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorEyedropper", in: window))
        XCTAssertEqual(card.stops, picked, "Cancelling the eyedropper changes nothing")
        XCTAssertEqual(SpaceColorPickerCard.refusedSamplerRuns, refused + 1)

        // Esc in the hex field puts the old look back (nothing saved); a reopened picker keeps a hex value on an
        // outside click, saved with the Space.
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.cancelOperation(_:)), in: field))
        XCTAssertNil(driver.findView(identifier: "aere.spaceColorPicker", in: window))
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)
        XCTAssertNil(try workspace.space(home.id)?.color)

        try chooseMenuItem("aere.menu.editSpaceColor", for: .space(home.id), in: browser)
        let again = try picker(in: window)
        driver.typeText("#C0392B", into: again.hexBox.field)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: again.hexBox.field))
        let root = try XCTUnwrap(window.contentView)
        driver.clickInWindow(at: root.convert(NSPoint(x: root.bounds.maxX - 40, y: root.bounds.midY), to: nil), in: window)
        XCTAssertNil(driver.findView(identifier: "aere.spaceColorPicker", in: window))
        assertStop(try workspace.space(home.id)?.color?.stops.first, rgb: 0xC0392B)

        // Reopened, the field shows the saved main colour (its full-strength dot colour).
        try chooseMenuItem("aere.menu.editSpaceColor", for: .space(home.id), in: browser)
        let third = try picker(in: window)
        XCTAssertEqual(third.hexBox.field.stringValue, SpaceColor.dotColor(try XCTUnwrap(third.stops.first), dark: false).hexString)
        XCTAssertFalse(NSApp.isActive)
    }

    func spaceSwitchesAndAppliedColoursCrossfadeAtMostThirtyFramesASecond() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let root = browser.rootView
        let home = browser.currentSpace
        let work = try workspace.createSpace(name: "Work", theme: .green)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let transition = root.colorTransition
        let paper = try frameColor(in: window)

        // Under the test host a switch finishes at once: no timer, no frames.
        browser.switchToSpace(work.id)
        XCTAssertEqual(transition.startedCount, 1)
        XCTAssertEqual(transition.instantCount, 1)
        XCTAssertFalse(transition.isRunning)
        XCTAssertNil(transition.from)
        XCTAssertEqual(transition.frameCount, 0)
        let green = try frameColor(in: window)
        XCTAssertGreaterThan(distance(green, paper), 0.05, "The frame took Work's green: \(green)")

        // With fades on (as in the app): the old look starts fully painted over the new one and fades out.
        SpaceColorTransition.animatesUnderTests = true
        // Every frame's alpha is recorded (the fade has only ~6 frames at 30 fps; polling could miss the middle). Its clock goes on by
        // one frame at a time: on a busy Mac the first tick can come when the time is already up.
        var frames = 0.0
        transition.now = {
            defer { frames += 1 }
            return Date(timeIntervalSinceReferenceDate: frames / SpaceColorTransition.framesPerSecond)
        }
        var seenAlphas: [CGFloat] = []
        let previousOnFrame = transition.onFrame
        var midColor: NSColor?
        transition.onFrame = {
            previousOnFrame?()
            seenAlphas.append(transition.alpha)
            if midColor == nil, transition.alpha < 0.8, transition.alpha > 0.2 { midColor = try? self.frameColor(in: window) }
        }
        defer { transition.onFrame = previousOnFrame }
        let started = Date()
        browser.switchToSpace(home.id)
        XCTAssertTrue(transition.isRunning)
        XCTAssertEqual(transition.from, SpaceLook(theme: .green, color: nil))
        XCTAssertEqual(transition.alpha, 1)
        XCTAssertNotNil(root.sidebar.colorFade)
        XCTAssertNotNil(root.bezel.colorFade)
        XCTAssertLessThan(distance(try frameColor(in: window), green), 0.04, "The first frame still shows the old look")
        saveSnapshot(of: root, "m15a-space-colour-fade-start")

        let midway = await waitUntil(timeout: 2) { seenAlphas.contains { $0 < 0.8 && $0 > 0.2 } }
        XCTAssertTrue(midway, "The fade passes through the middle")
        if midway, let mid = midColor {
            XCTAssertGreaterThan(distance(mid, paper), 0.005, "Midway is neither look: \(mid)")
            XCTAssertGreaterThan(distance(mid, green), 0.005, "Midway is neither look: \(mid)")
        }
        let ended = await waitUntil(timeout: 3) { !transition.isRunning }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertTrue(ended)
        XCTAssertNil(transition.from)
        XCTAssertNil(root.sidebar.colorFade)
        XCTAssertGreaterThanOrEqual(elapsed, SpaceColorTransition.duration - 0.05)
        XCTAssertGreaterThanOrEqual(transition.frameCount, 3)
        XCTAssertLessThanOrEqual(Double(transition.frameCount), elapsed * SpaceColorTransition.framesPerSecond + 1,
                                 "At most 30 frames a second (\(transition.frameCount) in \(elapsed) s)")
        XCTAssertLessThan(distance(try frameColor(in: window), paper), 0.02, "It ends on the new look")
        print("M15A-METRIC space colour fade: \(transition.frameCount) frames in \(String(format: "%.3f", elapsed)) s")

        // Applying a preset fades (by the real clock again); placing a dot on the pad previews without one.
        transition.now = { Date() }
        try chooseMenuItem("aere.menu.editSpaceColor", for: .space(home.id), in: browser)
        let card = try picker(in: window)
        let pad = try XCTUnwrap(card.pad)
        pad.layoutSubtreeIfNeeded()
        let count = transition.startedCount
        driver.clickInWindow(at: pad.convert(pad.point(for: .init(hue: 0.6, saturation: 0.7)), to: nil), in: window)
        XCTAssertEqual(card.stops.count, 1)
        XCTAssertFalse(card.lastChangeFades)
        XCTAssertEqual(transition.startedCount, count, "Dragging or placing a dot doesn't fade")
        let preset = try XCTUnwrap(card.swatches.first { !$0.isChosen })
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPreset.\(preset.preset.key)", in: window))
        XCTAssertTrue(card.lastChangeFades)
        XCTAssertEqual(transition.startedCount, count + 1)
        XCTAssertTrue(transition.isRunning)
        let presetEnded = await waitUntil(timeout: 3) { !transition.isRunning }
        XCTAssertTrue(presetEnded)
        // Esc back to paper fades too.
        card.cancelOperation(nil)
        XCTAssertEqual(transition.startedCount, count + 2)
        XCTAssertTrue(transition.isRunning)
        // A switch that changes nothing on screen (two paper Spaces) doesn't start a fade.
        let plain = try workspace.createSpace(name: "Plain", theme: .paper)
        _ = await waitUntil(timeout: 3) { !transition.isRunning }
        let beforePlain = transition.startedCount
        browser.switchToSpace(plain.id)
        XCTAssertEqual(transition.startedCount, beforePlain)

        // Reduce Motion: no fade even when fades are on.
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        let reduced = try self.browser
        let other = try workspace.createSpace(name: "Other", theme: .blue)
        reduced.switchToSpace(other.id)
        XCTAssertEqual(reduced.rootView.colorTransition.startedCount, 1)
        XCTAssertEqual(reduced.rootView.colorTransition.instantCount, 1)
        XCTAssertFalse(reduced.rootView.colorTransition.isRunning)
        XCTAssertFalse(NSApp.isActive)
    }
}
