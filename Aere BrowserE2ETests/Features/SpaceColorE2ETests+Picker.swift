@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Space colour (Arc's / Zen's theme picker): the dot pad driven by real clicks and drags, harmonies (+, −,
/// the harmony switch, promoting a dot), auto / light / dark, the wave slider and the grain dial, preset
/// pages, live preview, outside click keeps / Esc reverts, the Space editor's "Custom…" chip, the Command
/// Bar command, persistence across a relaunch, and the legibility guarantee of every tint.
@MainActor
extension SpaceColorE2ETests {

    /// A window point on the pad for `stop`.
    private func padPoint(_ stop: SpaceColor.Stop, on pad: SpaceColorPadView) -> NSPoint {
        pad.layoutSubtreeIfNeeded()
        return pad.convert(pad.point(for: stop), to: nil)
    }

    private func dotCenter(_ index: Int, on pad: SpaceColorPadView) -> NSPoint {
        pad.layoutSubtreeIfNeeded()
        let dot = pad.dots[index]
        return pad.convert(NSPoint(x: dot.frame.midX, y: dot.frame.midY), to: nil)
    }

    private func assertStop(_ stop: SpaceColor.Stop, hue: Double, saturation: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
        var dh = (stop.hue - hue).truncatingRemainder(dividingBy: 1)
        if dh < 0 { dh += 1 }
        dh = min(dh, 1 - dh)
        XCTAssertLessThan(dh, 0.02, "hue \(stop.hue) ≠ \(hue)", file: file, line: line)
        XCTAssertEqual(stop.saturation, saturation, accuracy: 0.03, file: file, line: line)
    }

    /// Every other stop sits at `angles` (degrees) from the main one, at its saturation.
    private func assertHarmony(_ stops: [SpaceColor.Stop], _ angles: [Double],
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(stops.count, angles.count + 1, file: file, line: line)
        for (stop, angle) in zip(stops.dropFirst(), angles) {
            assertStop(stop, hue: stops[0].hue + angle / 360, saturation: stops[0].saturation, file: file, line: line)
        }
    }

    private func clickOutside(_ window: NSWindow) throws {
        let root = try XCTUnwrap(window.contentView)
        driver.clickInWindow(at: root.convert(NSPoint(x: root.bounds.maxX - 40, y: root.bounds.midY), to: nil), in: window)
    }

    func dotPadHarmoniesPreviewLiveAndPersist() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        let home = browser.currentSpace
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let bezel = try XCTUnwrap(driver.findView(identifier: "aere.spaceBezel", in: window))
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)
        let paperFrame = try frameColor(in: window)

        browser.showSpaceColorPicker(for: home.id)
        let card = try picker(in: window)
        XCTAssertEqual(card.accessibilityLabel(), "Home Colour")
        let pad = try XCTUnwrap(card.pad)
        XCTAssertTrue(pad.dots.isEmpty, "A Space on its preset theme starts with an empty pad")
        XCTAssertEqual(pad.accessibilityValue() as? String, "empty")
        XCTAssertFalse(pad.emptyLabel.isHidden, "\"Click to add a colour\"")
        XCTAssertFalse(pad.addButton.isEnabled)
        XCTAssertFalse(pad.removeButton.isEnabled)
        saveSnapshot(of: card, "space-colour-picker-empty")

        // A real click on the empty pad places the main colour (green).
        driver.clickInWindow(at: padPoint(.init(hue: 1.0 / 3, saturation: 0.8), on: pad), in: window)
        XCTAssertEqual(pad.dots.count, 1)
        XCTAssertTrue(pad.emptyLabel.isHidden)
        assertStop(card.stops[0], hue: 1.0 / 3, saturation: 0.8)
        XCTAssertEqual(bezel.accessibilityValue() as? String, "custom", "The window previews the colour at once")
        XCTAssertNil(try workspace.space(home.id)?.color, "Nothing is saved while the picker is open")
        let greenFrame = try frameColor(in: window)
        XCTAssertGreaterThan(greenFrame.greenComponent, greenFrame.redComponent + 0.03, "The frame turned green: \(greenFrame)")
        XCTAssertNotEqual(greenFrame, paperFrame)

        // Drag the main dot to blue.
        driver.dragPath(from: dotCenter(0, on: pad), to: padPoint(.init(hue: 0.6, saturation: 0.7), on: pad), steps: 10,
                        in: window)
        assertStop(card.stops[0], hue: 0.6, saturation: 0.7)

        // + → complementary; + → split complementary (the limit); the switch cycles the three-colour harmonies.
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorAdd", in: window))
        XCTAssertEqual(card.harmony, .complementary)
        assertHarmony(card.stops, [180])
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorAdd", in: window))
        XCTAssertEqual(card.harmony, .splitComplementary)
        assertHarmony(card.stops, [150, 210])
        XCTAssertEqual(pad.dots.count, 3)
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceColorDot.2", in: window))
        XCTAssertFalse(pad.addButton.isEnabled)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorHarmony", in: window))
        XCTAssertEqual(card.harmony, .analogous)
        assertHarmony(card.stops, [50, 310])
        XCTAssertEqual(pad.harmonyButton.accessibilityValue() as? String, "analogous")

        // Dragging the main dot carries the others by the harmony.
        driver.dragPath(from: dotCenter(0, on: pad), to: padPoint(.init(hue: 0.05, saturation: 0.9), on: pad), steps: 10,
                        in: window)
        assertStop(card.stops[0], hue: 0.05, saturation: 0.9)
        assertHarmony(card.stops, [50, 310])

        // A click on another dot makes it the main colour.
        let second = card.stops[1]
        driver.clickInWindow(at: dotCenter(1, on: pad), in: window)
        assertStop(card.stops[0], hue: second.hue, saturation: second.saturation)
        assertHarmony(card.stops, [50, 310])

        // − → two colours (analogous → its two-colour form).
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorRemove", in: window))
        XCTAssertEqual(card.harmony, .singleAnalogous)
        assertHarmony(card.stops, [310])

        // Dark: the sidebar and frame go dark; the page card keeps the window's (light) appearance.
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorMode.dark", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.spaceColorMode.dark", in: window)?.accessibilityValue() as? String,
                       "selected")
        XCTAssertTrue(AereTheme.Swatch.isDark(browser.rootView.sidebar.effectiveAppearance))
        XCTAssertFalse(AereTheme.Swatch.isDark(browser.rootView.container.effectiveAppearance))
        let darkFrame = try frameColor(in: window)
        XCTAssertLessThan(darkFrame.brightnessComponent, 0.45, "The dark blend is dark: \(darkFrame)")

        // Wave slider: a real click at 90 % of its track.
        let wave = card.waveSlider
        let track = wave.trackRect
        driver.clickInWindow(at: wave.convert(NSPoint(x: track.minX + track.width * 0.9, y: track.midY), to: nil), in: window)
        XCTAssertEqual(card.intensity, 0.9, accuracy: 0.02)
        XCTAssertEqual((wave.accessibilityValue() as? NSNumber)?.intValue, 90)

        // Grain dial: a real drag round to the bottom = 8/16; a click steps one notch; accessibility steps back.
        let dial = card.grainDial
        driver.dragPath(from: dial.convert(dial.point(for: 0.1), to: nil), to: dial.convert(dial.point(for: 0.5), to: nil),
                        steps: 12, in: window)
        XCTAssertEqual(card.grain, 0.5, accuracy: 0.001)
        driver.clickInWindow(at: dial.convert(dial.center, to: nil), in: window)
        XCTAssertEqual(card.grain, 9.0 / 16, accuracy: 0.001)
        XCTAssertTrue(dial.accessibilityPerformDecrement())
        XCTAssertEqual(card.grain, 0.5, accuracy: 0.001)

        saveSnapshot(of: card, "space-colour-picker")
        saveSnapshot(window: window, "space-colour-window-dark")

        // A click outside keeps it (there is no Done button, like Zen and Arc).
        let chosen = try XCTUnwrap(card.color)
        try clickOutside(window)
        XCTAssertNil(driver.findView(identifier: "aere.spaceColorPicker", in: window))
        XCTAssertNil(browser.spaceColorPreview)
        XCTAssertEqual(try workspace.space(home.id)?.color, chosen)
        XCTAssertEqual(bezel.accessibilityValue() as? String, "custom")
        XCTAssertEqual(driver.findView(identifier: "aere.spaceButton.Home", in: window)?.accessibilityHelp(), "custom")

        // It survives a relaunch (in Dark Mode this time), and the picker reopens on it.
        try await Task.sleep(for: .milliseconds(300))
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Dark"])
        browser = try self.browser
        let restored = try XCTUnwrap(try workspace.space(home.id)?.color)
        XCTAssertEqual(restored, chosen)
        XCTAssertEqual(restored.harmony, .singleAnalogous)
        XCTAssertEqual(driver.findView(identifier: "aere.spaceBezel", in: window)?.accessibilityValue() as? String, "custom")
        XCTAssertTrue(AereTheme.Swatch.isDark(browser.rootView.sidebar.effectiveAppearance))
        browser.showSpaceColorPicker(for: home.id)
        let reopened = try picker(in: window)
        XCTAssertEqual(reopened.pad.dots.count, 2)
        XCTAssertEqual(reopened.color, chosen)
        saveSnapshot(of: reopened, "space-colour-picker-dark")
        saveSnapshot(window: window, "space-colour-after-relaunch")
    }

    func presetPagesEscapeRemoveAllEditorAndCommand() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let home = browser.currentSpace
        let bezel = try XCTUnwrap(driver.findView(identifier: "aere.spaceBezel", in: window))

        // The Command Bar "color wheel" opens the unified Space Editor (Option A) with the Scribble picker inside.
        try runCommand("color wheel", in: browser)
        let editor = try XCTUnwrap(driver.findView(identifier: "aere.spaceEditorPopover", in: window) as? SpaceEditorCard)
        XCTAssertEqual(editor.colorControls.page, 0)
        XCTAssertFalse(editor.colorControls.previousPageButton.isEnabled)
        XCTAssertEqual(editor.colorControls.swatches.count, 9)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPageNext", in: window))
        XCTAssertEqual(editor.colorControls.page, 1)
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceColorPreset.softBlend-1", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.spaceColorPreset.soft-1", in: window), "One page at a time")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPreset.softBlend-1", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.spaceColorPreset.softBlend-1", in: window)?.accessibilityValue() as? String,
                       "selected")
        XCTAssertEqual(editor.colorControls.stops.count, 3)
        XCTAssertEqual(editor.colorControls.harmony, .analogous)
        XCTAssertEqual(bezel.accessibilityValue() as? String, "custom")
        saveSnapshot(of: editor, "space-colour-picker-preset")
        // Verify first responder is inside the unified editor and real Escape reverts preview & closes the card.
        let focusedInside = await waitUntil(timeout: 2) {
            guard let responder = window.firstResponder as? NSView else { return false }
            return responder === editor || responder.isDescendant(of: editor)
        }
        XCTAssertTrue(focusedInside, "Focus lives inside the unified Space Editor so Escape reaches it")
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window))
        XCTAssertNil(try workspace.space(home.id)?.color)
        XCTAssertNil(browser.spaceColorPreview)
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue, "Esc restores the old colour")

        // Unified Edit Space flow: hex validation & apply, Escape reverts; reopening & Save persists.
        try chooseMenuItem("aere.menu.editSpace", for: .space(home.id), in: browser)
        let unified = try XCTUnwrap(driver.findView(identifier: "aere.spaceEditorPopover", in: window) as? SpaceEditorCard)
        let hexField = unified.colorControls.hexBox.field
        let hexError = unified.colorControls.hexError
        driver.typeText("nothex", into: hexField)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: hexField))
        XCTAssertFalse(hexError.isHidden, "Invalid hex is rejected inline inside the unified editor")
        driver.typeText("#3A7BD5", into: hexField)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: hexField))
        XCTAssertTrue(hexError.isHidden)
        XCTAssertNotNil(browser.spaceColorPreview, "Applied hex previews live in the unified editor")
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.cancelOperation(_:)), in: hexField))
        XCTAssertNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window))
        XCTAssertNil(browser.spaceColorPreview)
        XCTAssertNil(try workspace.space(home.id)?.color, "Esc in unified hex field discards preview")

        // Inline `+ New` profile creation & Escape closes only the inline bar on first press.
        try chooseMenuItem("aere.menu.editSpace", for: .space(home.id), in: browser)
        let withProfile = try XCTUnwrap(driver.findView(identifier: "aere.spaceEditorPopover", in: window) as? SpaceEditorCard)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceProfileNewButton", in: window))
        XCTAssertTrue(withProfile.profileBar.isCreating)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertFalse(withProfile.profileBar.isCreating, "First Esc closes the inline profile bar")
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window), "Editor stays open")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceProfileNewButton", in: window))
        driver.typeText("Focus", into: withProfile.profileBar.newNameField.field)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceProfileNewAddButton", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.spaceProfileOption.Focus", in: window)?.accessibilityValue() as? String, "selected")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPreset.soft-3", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        XCTAssertEqual(try workspace.space(home.id)?.profileID, try workspace.profile(named: "Focus")?.id)
        XCTAssertEqual(try workspace.space(home.id)?.color, SpaceColor.presetPages[0][3].color)
        // Reset back to Personal & paper for the standalone picker assertions below.
        if let personal = try workspace.profile(named: "Personal") {
            try workspace.updateSpace(home.id, name: home.name, theme: .paper, profileID: personal.id, clearsColor: true)
        }

        // A deep preset + a click outside keeps it; the picker reopens on that preset's page.
        browser.showSpaceColorPicker(for: home.id)
        var card = try picker(in: window)
        while card.page < 4 { XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPageNext", in: window)) }
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPreset.deep-8", in: window))
        let deep = try XCTUnwrap(SpaceColor.presets.first { $0.key == "deep-8" }).color
        XCTAssertEqual(deep.mode, .dark)
        try clickOutside(window)
        XCTAssertEqual(try workspace.space(home.id)?.color, deep)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        saveSnapshot(window: window, "space-colour-window-deep")
        browser.showSpaceColorPicker(for: home.id)
        card = try picker(in: window)
        XCTAssertEqual(card.page, 4, "Reopens on the chosen preset's page")
        XCTAssertEqual(driver.findView(identifier: "aere.spaceColorPreset.deep-8", in: window)?.accessibilityValue() as? String,
                       "selected")

        // − until the pad is empty → the Space goes back to its preset theme.
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorRemove", in: window))
        XCTAssertTrue(card.pad.dots.isEmpty)
        XCTAssertNil(card.color)
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)
        try clickOutside(window)
        XCTAssertNil(try workspace.space(home.id)?.color)

        // The unified Space Editor shows the saved Scribble colour and lets you remove it back to plain paper.
        browser.showSpaceColorPicker(for: home.id)
        _ = try picker(in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPreset.soft-3", in: window))
        try clickOutside(window)
        XCTAssertNotNil(try workspace.space(home.id)?.color)
        try chooseMenuItem("aere.menu.editSpace", for: .space(home.id), in: browser)
        XCTAssertEqual(driver.findView(identifier: "aere.spaceColorPreset.soft-3", in: window)?.accessibilityValue() as? String,
                       "selected")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorRemove", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        XCTAssertNil(try workspace.space(home.id)?.color)
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)

        // New Space sets a custom Scribble colour right inside the unified editor.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.newSpace", in: window), "+ offers New Space")
        driver.typeText("Studio", into: try textField("aere.spaceNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPreset.soft-7", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        let studio = try XCTUnwrap(try workspace.space(named: "Studio"))
        XCTAssertEqual(browser.currentSpaceID, studio.id)
        XCTAssertNotNil(try workspace.space(studio.id)?.color)
        XCTAssertNil(try workspace.space(home.id)?.color, "Other Spaces keep their colours")

        // Back on Home: Paper again, light sidebar.
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Home", in: window))
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)
        XCTAssertFalse(AereTheme.Swatch.isDark(browser.rootView.sidebar.effectiveAppearance))
    }

    /// Every tint keeps sidebar text at ≥ 7 : 1; harmonies place their stops; presets; stored JSON is clamped.
    func tintsHarmoniesPresetsAndStorage() throws {
        var worst = Double.infinity
        for h in stride(from: 0.0, to: 1.0, by: 0.025) {
            for s in [0.0, 0.35, 0.7, 1.0] {
                for i in [0.0, 0.25, 0.5, 0.75, 1.0] {
                    let color = SpaceColor(stops: [.init(hue: h, saturation: s)], intensity: i)
                    let light = color.tint(color.stops[0], dark: false).contrast(with: SpaceColor.lightInk)
                    let dark = color.tint(color.stops[0], dark: true).contrast(with: SpaceColor.darkInk)
                    worst = min(worst, light, dark)
                }
            }
        }
        XCTAssertGreaterThanOrEqual(worst, SpaceColor.minimumContrast - 0.01)
        print("M11-METRIC space-colour worst text contrast \(String(format: "%.2f", worst))")

        // Vivid is really more colourful than pale.
        let pale = SpaceColor(stops: [.init(hue: 0.6, saturation: 1)], intensity: 0)
        let vivid = SpaceColor(stops: [.init(hue: 0.6, saturation: 1)], intensity: 1)
        XCTAssertGreaterThan(vivid.tint(vivid.stops[0], dark: false).hsb.s, pale.tint(pale.stops[0], dark: false).hsb.s + 0.15)

        // Harmonies: the options per count, and placement at the main colour's saturation.
        XCTAssertEqual(SpaceColor.Harmony.options(forCount: 2), [.complementary, .singleAnalogous])
        XCTAssertEqual(SpaceColor.Harmony.options(forCount: 3), [.splitComplementary, .analogous, .triadic])
        let triad = SpaceColor(stops: [.init(hue: 0.1, saturation: 0.6), .init(hue: 0.9, saturation: 0.1),
                                       .init(hue: 0, saturation: 0)], harmony: .triadic)
        assertHarmony(triad.stops, [120, 240])
        XCTAssertNil(SpaceColor(stops: [.init(hue: 0.1, saturation: 0.6)], harmony: .triadic).harmony,
                     "A harmony must fit the number of colours")

        // Presets: 7 pages of 9 with unique keys.
        XCTAssertEqual(SpaceColor.presetPages.count, 7)
        XCTAssertTrue(SpaceColor.presetPages.allSatisfy { $0.count == 9 })
        XCTAssertEqual(Set(SpaceColor.presets.map(\.key)).count, 63)

        // Round trip; JSON saved before harmonies; garbage; out-of-range values.
        let blend = try XCTUnwrap(SpaceColor.presets.first { $0.key == "softBlend-4" }).color
        XCTAssertEqual(SpaceColor.decode(blend.encoded), blend)
        let legacy = try XCTUnwrap(SpaceColor.decode(
            #"{"stops":[{"hue":0.2,"saturation":0.5},{"hue":0.4,"saturation":0.3}],"intensity":0.5,"grain":0.1,"mode":"auto"}"#))
        XCTAssertNil(legacy.harmony)
        XCTAssertEqual(legacy.stops[1].hue, 0.4, accuracy: 1e-9, "Colours without a harmony stay where they were")
        XCTAssertNil(SpaceColor.decode("not json"))
        XCTAssertNil(SpaceColor.decode(nil))
        let wild = #"{"stops":[{"hue":7.25,"saturation":4},{"hue":-0.25,"saturation":-1},{"hue":0,"saturation":0},{"hue":0.5,"saturation":0.5}],"intensity":9,"grain":-3,"mode":"dark","harmony":"triadic"}"#
        let clamped = try XCTUnwrap(SpaceColor.decode(wild))
        XCTAssertEqual(clamped.stops.count, SpaceColor.maxStops)
        XCTAssertEqual(clamped.stops[0].hue, 0.25, accuracy: 1e-9)
        XCTAssertEqual(clamped.stops[0].saturation, 1)
        XCTAssertEqual(clamped.harmony, .triadic)
        XCTAssertEqual(clamped.intensity, 1)
        XCTAssertEqual(clamped.grain, 0)
        XCTAssertNil(SpaceColor.decode(#"{"stops":[],"intensity":0.5,"grain":0,"mode":"neon"}"#), "Unknown mode")
        XCTAssertGreaterThanOrEqual(AereStore.schemaVersion, 10)
    }
}
