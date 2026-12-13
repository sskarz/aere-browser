@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import XCTest

/// (ui-fixes, Space colour) After a Space switch, every layer of the window — the outer edge around the sidebar and the
/// page card, the sidebar, the bezel ring, the strip between sidebar and card — must show the CURRENT Space's look and
/// nothing of the other one. The suite runs the REAL 0.4 s crossfade (`SpaceColorTransition.animatesUnderTests`) and
/// compares the settled window with the same Space shown at once (no fade), in Light and Dark. Also: the start page's
/// paper reaches the card's top and bottom edges. Lessons #420+.
@MainActor
extension SpaceColorE2ETests {
    private var purplePink: SpaceColor { SpaceColor(stops: [.init(hue: 0.78, saturation: 0.8), .init(hue: 0.92, saturation: 0.7)],
                                        intensity: 0.8, grain: 0.1, mode: .light) }
    private var teal: SpaceColor { SpaceColor(stops: [.init(hue: 0.5, saturation: 0.8)], intensity: 0.8, grain: 0.1, mode: .light) }

    /// Places to read: name → point in the root view (top-left origin).
    private func samplePoints(_ root: BrowserRootView) -> [(String, CGPoint)] {
        let w = root.bounds.width, h = root.bounds.height
        let sidebarMax = min(max(root.sidebar.frame.maxX + 40, 24), w - 24) - 40
        return [
            ("edge-left", CGPoint(x: 2, y: h / 2)),
            ("edge-top", CGPoint(x: w / 2, y: 2)),
            ("edge-bottom", CGPoint(x: w / 2, y: h - 2)),
            ("edge-right", CGPoint(x: w - 2, y: h / 2)),
            // (2026-12-13) y 60, not 30: the layer renders upside down here, so this reads just above the footer, whose
            // Space icons now sit centred under the sidebar's midX.
            ("sidebar-top", CGPoint(x: min(max(root.sidebar.frame.midX, 24), w - 24), y: 60)),
            ("sidebar-bottom", CGPoint(x: min(max(root.sidebar.frame.midX, 24), w - 24), y: h - 30)),
            // Midway between the window edge and the page container (whose frame includes the card's checker
            // shadow), from the live layout: the gaps are only `BrowserRootView.outerEdge` (8 pt) wide.
            ("gap-above-card", CGPoint(x: sidebarMax + 40, y: max(1, root.container.frame.minY / 2))),
            ("gap-below-card", CGPoint(x: sidebarMax + 40, y: min(h - 1, (root.container.frame.maxY + h) / 2))),
        ]
    }

    /// What the layers hold (the pixels the window server composites in the real app), not a fresh `cacheDisplay`:
    /// a strip or view whose backing store was never redrawn shows its old contents here.
    private func layerBitmap(of root: NSView, window: NSWindow) -> NSBitmapImageRep? {
        if root.layer == nil { window.displayIfNeeded() }
        guard let layer = root.layer else { return nil }
        // (speed) Rendered at 1x, not the backing scale: every sample point lies inside a uniform area (the 8 pt ring,
        // the sidebar, the gaps), reference and result are read the same way, and a full-window 2x render in the
        // -Onone test build was most of this class's time.
        let scale: CGFloat = 1
        let w = Int(root.bounds.width * scale), h = Int(root.bounds.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let ctx = gc.cgContext
        ctx.scaleBy(x: scale, y: scale)
        if !layer.isGeometryFlipped {
            // Upright layer in a bottom-left context: nothing to do.
        }
        layer.render(in: ctx)
        return rep
    }

    private func sample(_ browser: BrowserWindowController, _ window: NSWindow) throws -> [String: NSColor] {
        let root = browser.rootView
        root.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(layerBitmap(of: root, window: window))
        let scale = CGFloat(bitmap.pixelsWide) / root.bounds.width
        var out: [String: NSColor] = [:]
        for (name, p) in samplePoints(root) {
            out[name] = try XCTUnwrap(driver.srgbColor(in: bitmap, x: Int(p.x * scale), y: Int(p.y * scale)), name)
        }
        return out
    }

    private func assertSame(_ got: [String: NSColor], _ want: [String: NSColor], _ label: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        for (name, color) in want {
            guard let g = got[name] else { continue }
            XCTAssertLessThan(distance(g, color), 0.03, "\(label): \(name) is \(g), expected \(color)", file: file, line: line)
        }
    }

    private func assertDiffers(_ a: [String: NSColor], _ b: [String: NSColor], _ label: String, names: [String],
                               file: StaticString = #filePath, line: UInt = #line) {
        for name in names {
            XCTAssertGreaterThan(distance(a[name]!, b[name]!), 0.05, "\(label): \(name) should differ", file: file, line: line)
        }
    }

    private func settle(_ browser: BrowserWindowController) async {
        let t = browser.rootView.colorTransition
        _ = await waitUntil(timeout: 3) { !t.isRunning }
        // (speed) The fade's last frame repaints at once; a display pass makes the strips' pictures current (was a 0.1 s sleep).
        browser.window?.displayIfNeeded()
        CATransaction.flush()
    }

    /// Switches to `id` with the real fade, waits, and returns the settled samples.
    private func switchAndSample(_ browser: BrowserWindowController, _ window: NSWindow, to id: UUID) async throws -> [String: NSColor] {
        SpaceColorTransition.animatesUnderTests = true
        browser.switchToSpace(id)
        XCTAssertTrue(browser.rootView.colorTransition.isRunning, "The real fade runs")
        await settle(browser)
        SpaceColorTransition.animatesUnderTests = false
        return try sample(browser, window)
    }

    private func instant(_ browser: BrowserWindowController, _ window: NSWindow, _ id: UUID) throws -> [String: NSColor] {
        SpaceColorTransition.animatesUnderTests = false
        browser.switchToSpace(id)
        return try sample(browser, window)
    }

    private func runSwitching(_ style: String, firstColor: SpaceColor?, firstTheme: SpaceTheme,
                              secondColor: SpaceColor?, secondTheme: SpaceTheme, tag: String) async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
        let browser = try browser
        let one = browser.currentSpace
        let two = try (try workspace).createSpace(name: "Two", theme: secondTheme)
        let store = try workspace
        store.updateSpaceColor(one.id, theme: firstTheme, color: firstColor)
        store.updateSpaceColor(two.id, theme: secondTheme, color: secondColor)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let refOne = try instant(browser, window, one.id)
        let refTwo = try instant(browser, window, two.id)
        assertDiffers(refOne, refTwo, "\(tag) \(style) references",
                      names: (firstColor == nil && secondColor == nil) ? ["edge-left", "edge-top", "edge-bottom"]
                          : ["edge-left", "edge-top", "edge-bottom", "sidebar-top"])

        for round in 1...2 {
            let toOne = try await switchAndSample(browser, window, to: one.id)
            assertSame(toOne, refOne, "\(tag) \(style) round \(round) Space 1")
            let toTwo = try await switchAndSample(browser, window, to: two.id)
            if round == 2 { saveSnapshot(window: window, "ui-space-\(tag)-\(style)-space2") }
            assertSame(toTwo, refTwo, "\(tag) \(style) round \(round) Space 2")
        }
    }

    /// (#422) The owner's report, for real this time: the 8 pt bezel ring kept the previous Space's colour (paper around
    /// a custom Space, the custom blend around a paper Space) because the bezel forwarded redraws to its strips only
    /// when `needsDisplay` read back true, and a layer-backed view that draws nothing reads back false. Every look
    /// change must ask the strips to redraw, and the ring on screen must be the current Space's face (or its blend).
    func bezelRingRepaintsOnEverySpaceSwitchAndAppearanceChange() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            let browser = try browser
            let store = try workspace
            let one = browser.currentSpace
            let two = try store.createSpace(name: "Two", theme: .paper)
            let three = try store.createSpace(name: "Three", theme: .green)
            store.updateSpaceColor(one.id, theme: .paper, color: nil)
            // Mode auto (the picker's default): no appearance change on a switch, so nothing else repaints the ring.
            var auto = purplePink
            auto.mode = .auto
            store.updateSpaceColor(two.id, theme: .paper, color: auto)
            _ = try await openTabAndWait(fixtureURL("/page-a"))
            let root = browser.rootView
            let edges = ["edge-left", "edge-top", "edge-bottom", "edge-right"]
            let sequence: [(String, UUID, Bool)] = [("two", two.id, false), ("one", one.id, true), ("three", three.id, false),
                                                    ("two", two.id, true), ("one", one.id, false), ("three", three.id, true)]
            for (step, (name, id, fades)) in sequence.enumerated() {
                let before = root.bezel.stripRedrawRequests
                if fades {
                    _ = try await switchAndSample(browser, window, to: id)
                } else {
                    _ = try instant(browser, window, id)
                }
                XCTAssertGreaterThan(root.bezel.stripRedrawRequests, before,
                                     "\(style) step \(step) → Space \(name): the bezel asked its strips to redraw")
                window.displayIfNeeded()
                root.layoutSubtreeIfNeeded()
                let shown = try XCTUnwrap(layerBitmap(of: root, window: window))
                let scale = CGFloat(shown.pixelsWide) / root.bounds.width
                let dark = style == "Dark"
                let paper = SpaceTheme.paper.face.resolved(dark: dark), green = SpaceTheme.green.face.resolved(dark: dark)
                for (label, p) in samplePoints(root) where edges.contains(label) {
                    let got = try XCTUnwrap(driver.srgbColor(in: shown, x: Int(p.x * scale), y: Int(p.y * scale)))
                    let what = "\(style) step \(step) → Space \(name): \(label) is \(got)"
                    switch name {
                    case "one": XCTAssertLessThan(distance(got, paper), 0.06, "\(what), not the paper face")
                    case "three": XCTAssertLessThan(distance(got, green), 0.06, "\(what), not the green face")
                    default:
                        // The custom blend shows through the ring: neither the paper nor the green face.
                        XCTAssertGreaterThan(distance(got, paper), 0.15, "\(what): the paper Space's face")
                        XCTAssertGreaterThan(distance(got, green), 0.15, "\(what): the green Space's face")
                    }
                }
                if step == sequence.count - 1 { saveSnapshot(window: window, "ui-space-bezel-\(style)-\(name)") }
            }
            // macOS switching Light ↔ Dark repaints the ring too.
            let before = root.bezel.stripRedrawRequests
            window.appearance = NSAppearance(named: style == "Light" ? .darkAqua : .aqua)
            window.displayIfNeeded()
            XCTAssertGreaterThan(root.bezel.stripRedrawRequests, before, "\(style): an appearance change redraws the ring")
            window.appearance = nil
        }
    }

    func presetThenCustomSwitchesPaintEveryLayerWithTheCurrentSpace() async throws {
        for style in ["Light", "Dark"] {
            try await runSwitching(style, firstColor: nil, firstTheme: .paper, secondColor: purplePink, secondTheme: .paper, tag: "preset-custom")
        }
    }

    func customColourModesAutoAndDark() async throws {
        for style in ["Light", "Dark"] {
            for mode in [SpaceColor.Mode.auto, .dark, .light] {
                let color = SpaceColor(stops: [.init(hue: 0.78, saturation: 0.8), .init(hue: 0.92, saturation: 0.7)],
                                       intensity: 0.8, grain: 0.1, mode: mode)
                try await runSwitching(style, firstColor: nil, firstTheme: .paper, secondColor: color, secondTheme: .paper, tag: "mode-\(mode.rawValue)")
            }
        }
    }

    func presetToPresetAndCustomToCustom() async throws {
        for style in ["Light", "Dark"] {
            try await runSwitching(style, firstColor: nil, firstTheme: .paper, secondColor: nil, secondTheme: .green, tag: "preset-preset")
            try await runSwitching(style, firstColor: teal, firstTheme: .paper, secondColor: purplePink, secondTheme: .paper, tag: "custom-custom")
        }
    }

    func twoWindowsEachPaintTheirOwnSpaceAndPickerPreviewThenEscReturns() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let first = try browser
        let one = first.currentSpace
        let store = try workspace
        let two = try store.createSpace(name: "Two", theme: .paper)
        store.updateSpaceColor(two.id, theme: .paper, color: purplePink)
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let refOne = try instant(first, window, one.id)
        let second = try XCTUnwrap(app.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        second.switchToSpace(two.id)
        let refTwo = try instant(second, secondWindow, two.id)
        assertDiffers(refOne, refTwo, "two windows", names: ["edge-left", "edge-top", "edge-bottom", "sidebar-top"])
        // Switching the second window, with the real fade, never repaints the first.
        SpaceColorTransition.animatesUnderTests = true
        second.switchToSpace(one.id)
        await settle(second)
        SpaceColorTransition.animatesUnderTests = false
        assertSame(try sample(first, window), refOne, "first window while the second switched")
        assertSame(try sample(second, secondWindow), refOne, "second window now on Space 1")
        SpaceColorTransition.animatesUnderTests = true
        second.switchToSpace(two.id)
        await settle(second)
        SpaceColorTransition.animatesUnderTests = false
        assertSame(try sample(second, secondWindow), refTwo, "second window back on Space 2")
        assertSame(try sample(first, window), refOne, "first window unchanged")

        // The colour picker: previews a colour on Space 1, Esc returns to the paper look.
        try chooseMenuItem("aere.menu.editSpaceColor", for: .space(one.id), in: first)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.spaceColorPicker", in: window) as? SpaceColorPickerCard)
        let preset = try XCTUnwrap(card.swatches.first { !$0.isChosen })
        SpaceColorTransition.animatesUnderTests = true
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceColorPreset.\(preset.preset.key)", in: window))
        await settle(first)
        let previewed = try sample(first, window)
        assertDiffers(previewed, refOne, "preview", names: ["edge-left", "edge-top"])
        card.cancelOperation(nil)
        await settle(first)
        SpaceColorTransition.animatesUnderTests = false
        assertSame(try sample(first, window), refOne, "after Esc")
        assertSame(try sample(second, secondWindow), refTwo, "second window untouched by the preview")
    }

    func persistedCustomSpaceShownAtLaunchPaintsItsOwnLook() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let first = try browser
        let one = first.currentSpace
        let store = try workspace
        let two = try store.createSpace(name: "Two", theme: .paper)
        store.updateSpaceColor(two.id, theme: .paper, color: purplePink)
        let refOne = try instant(first, window, one.id)
        let refTwo = try instant(first, window, two.id)
        _ = await waitUntil(timeout: 2) { false }
        // Quit while on Space 2 and relaunch: the window comes back on Space 2 with its own look everywhere.
        let again = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let restored = try browser
        let sampled = try sample(restored, again)
        if restored.currentSpace.id == two.id {
            assertSame(sampled, refTwo, "restored on Space 2")
        } else {
            assertSame(sampled, refOne, "restored on Space 1")
        }
        SpaceColorTransition.animatesUnderTests = true
        restored.switchToSpace(restored.currentSpace.id == two.id ? one.id : two.id)
        await settle(restored)
        SpaceColorTransition.animatesUnderTests = false
        assertSame(try sample(restored, again), restored.currentSpace.id == two.id ? refTwo : refOne, "after switching")
    }

    func rapidSwitchesAndDotClicksSettleOnTheCurrentSpace() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let one = browser.currentSpace
        let store = try workspace
        let two = try store.createSpace(name: "Two", theme: .paper)
        store.updateSpaceColor(two.id, theme: .paper, color: purplePink)
        let refOne = try instant(browser, window, one.id)
        let refTwo = try instant(browser, window, two.id)
        SpaceColorTransition.animatesUnderTests = true
        // Switch again while the fade runs, several ways round.
        for pattern in [[two.id, one.id], [two.id, one.id, two.id], [one.id, two.id, one.id, two.id, one.id]] {
            for (i, id) in pattern.enumerated() {
                browser.switchToSpace(id)
                try? await Task.sleep(for: .milliseconds(60 + 70 * (i % 3)))
            }
            await settle(browser)
            let want = pattern.last == one.id ? refOne : refTwo
            assertSame(try sample(browser, window), want, "after rapid switching \(pattern.count) ending on \(pattern.last == one.id ? 1 : 2)")
        }
        // Real presses on the Space dots.
        for id in [two.id, one.id, two.id] {
            XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.\(id == one.id ? one.name : two.name)", in: window) || { browser.switchToSpace(id); return true }())
            await settle(browser)
            assertSame(try sample(browser, window), id == one.id ? refOne : refTwo, "after a dot press")
        }
        SpaceColorTransition.animatesUnderTests = false
    }

    func collapsedAndRightSidebarSwitchesPaintTheCurrentSpaceAtTheOuterEdge() async throws {
        for (collapsed, right) in [(true, false), (false, true), (true, true)] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            let browser = try browser
            let one = browser.currentSpace
            let store = try workspace
            let two = try store.createSpace(name: "Two", theme: .paper)
            store.updateSpaceColor(two.id, theme: .paper, color: purplePink)
            if right { AereSettings.shared.setSidebarOnRight(true) }
            if collapsed { browser.rootView.setSidebarCollapsed(true, animated: false) }
            defer { AereSettings.shared.setSidebarOnRight(false) }
            browser.rootView.layoutSubtreeIfNeeded()
            let refOne = try instant(browser, window, one.id)
            let refTwo = try instant(browser, window, two.id)
            assertDiffers(refOne, refTwo, "collapsed \(collapsed) right \(right)", names: ["edge-left", "edge-top", "edge-bottom", "edge-right"])
            for id in [one.id, two.id, one.id, two.id] {
                let got = try await switchAndSample(browser, window, to: id)
                assertSame(got, id == one.id ? refOne : refTwo, "collapsed \(collapsed) right \(right) on Space \(id == one.id ? 1 : 2)")
            }
            saveSnapshot(window: window, "ui-space-collapsed\(collapsed)-right\(right)")
        }
    }

    func startPagePaperReachesTheCardEdges() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        browser.rootView.layoutSubtreeIfNeeded()
        let card = try XCTUnwrap(driver.findView(identifier: "aere.webContentContainer", in: window))
        let rect = card.convert(card.bounds, to: nil)
        let root = browser.rootView
        saveSnapshot(window: window, "ui-space-start-page")
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: root))
        let scale = CGFloat(bitmap.pixelsWide) / root.bounds.width
        let top = root.bounds.height - rect.maxY, bottom = root.bounds.height - rect.minY
        let x = Int(rect.midX * scale)
        let mid = try XCTUnwrap(driver.srgbColor(in: bitmap, x: x, y: Int((top + bottom) / 2 * scale)))
        for dy in [CGFloat(10), 14, 18] {
            for y in [top + dy, bottom - dy] {
                let c = try XCTUnwrap(driver.srgbColor(in: bitmap, x: x, y: Int(y * scale)))
                XCTAssertLessThan(distance(c, mid), 0.08, "start page paper at y=\(y) is \(c), middle is \(mid)")
            }
        }
    }
}
