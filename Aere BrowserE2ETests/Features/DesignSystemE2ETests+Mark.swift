@testable import Aere_Browser
import AppKit
import Foundation
import QuartzCore
import XCTest

/// M2: custom logo, app icon, Scribble theme, Space tinting and motion rules — verified in the real app
/// window, off-screen, without stealing focus. Snapshots of each state are written to
/// /tmp/aere-e2e-snapshots/ for visual review.
@MainActor
extension DesignSystemE2ETests {
    private static var snapshotDir: URL { E2EPaths.snapshotDirectory }

    func appIconIsBundledAtFullResolutionWithInkAndCursorRed() throws {
        // Assets.car is the place to check: AppIcon.icns stops at 256 px.
        // The test host is the Dev app, whose icon is AppIconDev (the Release AppIcon + a "DEV" sash) (#184).
        let iconName = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleIconName"] as? String)
        XCTAssertEqual(iconName, AereBuildIdentity.current.isDev ? "AppIconDev" : "AppIcon")
        let icon = try XCTUnwrap(NSImage(named: iconName), "\(iconName) should be compiled into Assets.car")
        let widths = Set(icon.representations.map(\.pixelsWide))
        XCTAssertTrue(widths.contains(1024), "No full-size icon: \(widths.sorted())")

        let light = try drawnIcon(icon)
        let stats = colorStats(light)
        XCTAssertGreaterThan(stats.inkFraction, 0.04, "Icon should carry heavy ink strokes")
        XCTAssertGreaterThan(stats.redFraction, 0.003, "Icon should carry the red cursor")
        XCTAssertGreaterThan(stats.paperFraction, 0.25, "Icon should sit on warm paper")
        save(light, "app-icon-1024")

        // The dark look. NSImage always draws the light icon, so this checks the layer that AppIcon.icon names for dark:
        // actool compiles it as "<icon>_Assets/<file>". `paperFraction` finds the chalk line here, its paper is clear.
        let darkMark = try XCTUnwrap(NSImage(named: "\(iconName)_Assets/mark-dark"), "\(iconName) has no dark look")
        let dark = try drawnIcon(darkMark)
        let darkStats = colorStats(dark)
        XCTAssertGreaterThan(darkStats.paperFraction, 0.04, "The dark icon should carry heavy chalk strokes")
        XCTAssertGreaterThan(darkStats.lightRedFraction, 0.003, "The dark icon should carry the lighter red cursor")
        save(dark, "app-icon-dark-mark-1024")
    }

    private func drawnIcon(_ image: NSImage) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = NSSize(width: 1024, height: 1024)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
        return rep
    }

    func logoMarkAndChromeIdentifiersRenderInTheMainWindow() async throws {
        // Pin Light: under the user's dark mode the ink is chalk-white.
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        // (2026-12-13) The sidebar's logo is gone (it did nothing): the start page's hero mark carries the logo.
        for identifier in ["aere.loadingIndicator", "aere.sidebar", "aere.spaceSwitcher",
                           "aere.spaceBezel", "aere.heroMark", "aere.spaceButton.Home", "aere.newSpaceButton"] {
            let found = await waitUntil { self.driver.findView(identifier: identifier, in: window) != nil }
            XCTAssertTrue(found, "Expected \(identifier) in the main window's view tree")
        }

        XCTAssertNil(driver.findView(identifier: "aere.logoMark", in: window), "No logo in the sidebar footer")
        let mark = try XCTUnwrap(driver.findView(identifier: "aere.heroMark", in: window))
        XCTAssertGreaterThan(mark.bounds.width, 20)
        XCTAssertEqual(mark.accessibilityRole(), .image)
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: mark))
        save(bitmap, "logo-mark-light")
        let stats = colorStats(bitmap)
        XCTAssertGreaterThan(stats.inkFraction, 0.05, "Logo should render its ink line")
        XCTAssertGreaterThan(stats.redFraction, 0.01, "Logo should render the red cursor")

        // The logo must not overlap the window's traffic lights (title bar area).
        let markInWindow = mark.convert(mark.bounds, to: nil)
        if let close = window.standardWindowButton(.closeButton) {
            XCTAssertFalse(markInWindow.intersects(close.convert(close.bounds, to: nil)))
        }

        try saveWindow(window, "main-window-light")
        XCTAssertFalse(NSApp.isActive)
    }

    func lightAndDarkAppearanceSwitchPaperColors() async throws {
        let light = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light", "--reduce-motion"])
        _ = await waitUntil { self.driver.findView(identifier: "aere.sidebar", in: light) != nil }
        let lightBitmap = try XCTUnwrap(driver.captureBitmap(forViewWithIdentifier: "aere.mainWindow", in: light))
        let lightLuma = driver.averageRelativeLuminance(of: lightBitmap)
        save(lightBitmap, "main-window-light-static")

        let dark = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark", "--reduce-motion"])
        _ = await waitUntil { self.driver.findView(identifier: "aere.sidebar", in: dark) != nil }
        let darkBitmap = try XCTUnwrap(driver.captureBitmap(forViewWithIdentifier: "aere.mainWindow", in: dark))
        let darkLuma = driver.averageRelativeLuminance(of: darkBitmap)
        save(darkBitmap, "main-window-dark-static")

        XCTAssertGreaterThan(lightLuma, 0.75, "Light paper (#F7F5EF) should dominate")
        XCTAssertLessThan(darkLuma, 0.25, "Dark paper (#141413) should dominate")

        // The mark's red cursor switches to the lighter dark-mode red (#FF6B6B).
        let markShown = await waitUntil { self.driver.findView(identifier: "aere.heroMark", in: dark) != nil }
        XCTAssertTrue(markShown)
        let mark = try XCTUnwrap(driver.findView(identifier: "aere.heroMark", in: dark))
        let markBitmap = try XCTUnwrap(driver.captureBitmap(for: mark))
        XCTAssertGreaterThan(colorStats(markBitmap).lightRedFraction, 0.01)
        NSApp.appearance = nil
    }

    func choosingASpaceRetintsTheBezel() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let bezelReady = await waitUntil { self.driver.findView(identifier: "aere.spaceBezel", in: window) != nil }
        XCTAssertTrue(bezelReady)
        let bezel = try XCTUnwrap(driver.findView(identifier: "aere.spaceBezel", in: window))
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)
        let before = try XCTUnwrap(driver.captureBitmap(for: bezel))

        // A second Space in the fountain-pen blue theme; its footer dot switches to it.
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        _ = try workspace.createSpace(name: "Blue", theme: .blue)
        let dotReady = await waitUntil { self.driver.findView(identifier: "aere.spaceButton.Blue", in: window) != nil }
        XCTAssertTrue(dotReady)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Blue", in: window))
        let switched = await waitUntil { (bezel.accessibilityValue() as? String) == SpaceTheme.blue.rawValue }
        XCTAssertTrue(switched, "Bezel should follow the chosen Space")

        let after = try XCTUnwrap(driver.captureBitmap(for: bezel))
        // Sample the bezel ring itself (2 pt in from the left edge, mid-height).
        let x = Int(2 * after.size.width > 0 ? CGFloat(after.pixelsWide) / after.size.width * 2 : 2)
        let y = after.pixelsHigh / 2
        let ring = try XCTUnwrap(driver.srgbColor(in: after, x: x, y: y))
        XCTAssertGreaterThan(ring.blueComponent, ring.redComponent + 0.2, "Ring should be fountain-pen blue, got \(ring)")
        XCTAssertGreaterThan(driver.pixelDiffRatio(between: before, and: after), 0.01)
        try saveWindow(window, "main-window-blue-space")
        XCTAssertFalse(NSApp.isActive)
    }

    func loadingIndicatorAnimatesWhileLoadingAndFreezesUnderReduceMotion() async throws {
        // The address pill's mark is still when idle and untangles while the selected tab loads (/hang
        // stalls for 60 s, so it stays loading for the whole check).
        let window = try await locateMainWindow()
        let indicator = try XCTUnwrap(driver.findView(identifier: "aere.loadingIndicator", in: window) as? AereBrowserMarkView)
        XCTAssertFalse(indicator.isAnimating, "Idle indicator should be still")
        XCTAssertEqual(indicator.accessibilityValue() as? String, "idle")

        try browser.openTab(url: fixtureURL("/hang"))
        let loading = await waitUntil { indicator.isAnimating }
        XCTAssertTrue(loading, "Indicator should animate while the page loads")
        XCTAssertEqual(indicator.accessibilityLabel(), "Loading")
        XCTAssertEqual(indicator.accessibilityValue() as? String, "loading")

        let first = try XCTUnwrap(driver.captureBitmap(for: indicator))
        try await Task.sleep(for: .milliseconds(450))
        let second = try XCTUnwrap(driver.captureBitmap(for: indicator))
        XCTAssertGreaterThan(driver.pixelDiffRatio(between: first, and: second), 0.005, "Coil should move between frames")

        let reduced = relaunchSession(storageID: nil, arguments: ["--reduce-motion"])
        try browser.openTab(url: fixtureURL("/hang"))
        let still = try XCTUnwrap(driver.findView(identifier: "aere.loadingIndicator", in: reduced) as? AereBrowserMarkView)
        let reducedLoading = await waitUntil { (still.accessibilityValue() as? String) == "loading" }
        XCTAssertTrue(reducedLoading)
        XCTAssertFalse(still.isAnimating, "--reduce-motion must stop the indicator")
        let a = try XCTUnwrap(driver.captureBitmap(for: still))
        try await Task.sleep(for: .milliseconds(450))
        let b = try XCTUnwrap(driver.captureBitmap(for: still))
        XCTAssertEqual(driver.pixelDiffRatio(between: a, and: b), 0, "Reduce Motion should draw one static frame")
    }

    /// Behind another app the start page's mark finishes its drawing and stands still, with nothing ticking; in front it goes
    /// on, for two rounds in all.
    func heroRests() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let mark = try XCTUnwrap(driver.findView(identifier: "aere.heroMark", in: window) as? AereBrowserMarkView)
        let drawing = await waitUntil { mark.hasDisplayLink }
        XCTAssertTrue(drawing, "The start page's mark is alive")

        let isAppActive = AereBrowserMarkView.isAppActive
        defer { AereBrowserMarkView.isAppActive = isAppActive }
        AereBrowserMarkView.isAppActive = { false }
        // The cursor is on its way home, 0.6 s before the drawing stands finished.
        mark.startTime = CACurrentMediaTime() - 7.8
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertFalse(mark.isResting)
        XCTAssertTrue(mark.hasDisplayLink, "It finishes the drawing first")
        let rests = await waitUntil { mark.isResting && !mark.hasDisplayLink }
        XCTAssertTrue(rests, "It rests")
        let first = try XCTUnwrap(driver.captureBitmap(for: mark))
        try await quietPeriod(0.7)  // longer than a blink (0.53 s)
        let second = try XCTUnwrap(driver.captureBitmap(for: mark))
        XCTAssertEqual(driver.pixelDiffRatio(between: first, and: second), 0, "Nothing moves, the cursor doesn't blink")

        AereBrowserMarkView.isAppActive = { true }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        XCTAssertFalse(mark.isResting)
        XCTAssertTrue(mark.hasDisplayLink, "It goes on at once")
        let resumed = try XCTUnwrap(driver.captureBitmap(for: mark))
        XCTAssertEqual(driver.pixelDiffRatio(between: second, and: resumed), 0, "From the finished drawing, without a jump")
        let moves = await waitUntil { self.driver.captureBitmap(for: mark).map { self.driver.pixelDiffRatio(between: second, and: $0) > 0.005 } ?? false }
        XCTAssertTrue(moves)

        // Its rounds done, it rests in front too, also when another app comes and goes.
        mark.startTime = CACurrentMediaTime() - AereBrowserMarkView.heroEnd + 0.3
        XCTAssertFalse(mark.isResting)
        let done = await waitUntil { mark.isResting && !mark.hasDisplayLink }
        XCTAssertTrue(done, "It rests after its rounds")
        let end = try XCTUnwrap(driver.captureBitmap(for: mark))
        XCTAssertEqual(driver.pixelDiffRatio(between: second, and: end), 0, "On the finished drawing")
        for active in [false, true] {
            AereBrowserMarkView.isAppActive = { active }
            NotificationCenter.default.post(name: active ? NSApplication.didBecomeActiveNotification : NSApplication.didResignActiveNotification, object: NSApp)
            XCTAssertTrue(mark.isResting)
            XCTAssertFalse(mark.hasDisplayLink)
        }

        // The next empty start page draws it again.
        let tab = browser.openTab(url: fixtureURL("/page-a"))
        let away = await waitUntil { mark.window == nil }
        XCTAssertTrue(away)
        // Left halfway through a round, faded out by now: it still comes back on the finished drawing, with both rounds to go.
        mark.startTime = CACurrentMediaTime() - 10
        try await quietPeriod()  // longer than a slide's moment out of the window (0.25 s)
        browser.closeTab(id: tab.id)
        let again = await waitUntil { mark.window != nil && mark.hasDisplayLink }
        XCTAssertTrue(again, "It draws again")
        XCTAssertLessThan(CACurrentMediaTime() - mark.startTime, 6)
    }

    func markGeometryKeepsBrandRules() {
        typealias Geo = AereBrowserMarkGeometry
        let points = Geo.linePoints()
        let half = Geo.stroke / 2
        // One continuous line: starts on the left edge at the title bar, ends back on the right edge.
        XCTAssertEqual(points.first!.x, Geo.frame.minX, accuracy: 0.5)
        XCTAssertEqual(points.first!.y, Geo.titleBarY, accuracy: 0.5)
        XCTAssertEqual(points.last!.x, Geo.frame.maxX, accuracy: 0.5)
        for (a, b) in zip(points, points.dropFirst()) {
            XCTAssertLessThan(hypot(b.x - a.x, b.y - a.y), 12, "No jumps: the mark is one pen stroke")
        }
        // Traffic-light loops: shrink left to right, stand inside the title bar, never touch each other,
        // the frame or the top edge.
        XCTAssertEqual(Geo.loopRadii, Geo.loopRadii.sorted(by: >))
        for (i, foot) in Geo.loopFeet.enumerated() {
            let r = Geo.loopRadii[i]
            XCTAssertGreaterThan(Geo.titleBarY - 2 * r - half, Geo.frame.minY + half + 8, "Loop \(i) clears the top edge")
            if i == 0 { XCTAssertGreaterThan(foot - r - half, Geo.frame.minX + half + 8, "First loop clears the left edge") }
            if i > 0 {
                let gap = (foot - r - half) - (Geo.loopFeet[i - 1] + Geo.loopRadii[i - 1] + half)
                XCTAssertGreaterThan(gap, 8, "Loops \(i - 1) and \(i) stay apart")
            }
        }
        // The cursor stays on the blank page wherever it travels, clear of the frame and title bar.
        for travel in [0.0, 0.5, 1.0] {
            let c = Geo.cursorRect(atX: travel)
            let page = Geo.pageRect.insetBy(dx: half + 8, dy: half + 8)
            XCTAssertTrue(page.contains(c), "Cursor at \(travel) must sit inside the page: \(c) vs \(page)")
        }
        // Everything fits on the 1024 canvas, shadow included.
        let bounds = Geo.drawingBounds(small: false)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 1024, height: 1024).contains(bounds), "\(bounds)")
        // Seeds are stable (FNV-1a), unlike hashValue.
        XCTAssertEqual(AereTheme.seed(for: "sidebar"), AereTheme.seed(for: "sidebar"))
        XCTAssertNotEqual(AereTheme.seed(for: "sidebar"), AereTheme.seed(for: "canvas"))
    }

    // MARK: Helpers

    private struct ColorStats {
        var inkFraction = 0.0
        var redFraction = 0.0
        var lightRedFraction = 0.0
        var paperFraction = 0.0
    }

    private func colorStats(_ bitmap: NSBitmapImageRep) -> ColorStats {
        var stats = ColorStats()
        var total = 0.0
        let stepX = max(1, bitmap.pixelsWide / 96), stepY = max(1, bitmap.pixelsHigh / 96)
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: stepX) {
                guard let c = driver.srgbColor(in: bitmap, x: x, y: y), c.alphaComponent > 0.5 else {
                    total += 1
                    continue
                }
                let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                if r < 0.2 && g < 0.2 && b < 0.2 { stats.inkFraction += 1 }
                if r > 0.65 && g < 0.3 && b < 0.3 { stats.redFraction += 1 }
                if r > 0.9 && g > 0.3 && g < 0.55 && b > 0.3 && b < 0.55 { stats.lightRedFraction += 1 }
                if r > 0.93 && g > 0.93 && b > 0.9 { stats.paperFraction += 1 }
                total += 1
            }
        }
        guard total > 0 else { return stats }
        stats.inkFraction /= total
        stats.redFraction /= total
        stats.lightRedFraction /= total
        stats.paperFraction /= total
        return stats
    }

    private func saveWindow(_ window: NSWindow, _ name: String) throws {
        let bitmap = try XCTUnwrap(driver.captureBitmap(forViewWithIdentifier: "aere.mainWindow", in: window))
        save(bitmap, name)
    }

    private func save(_ bitmap: NSBitmapImageRep, _ name: String) {
        try? FileManager.default.createDirectory(at: Self.snapshotDir, withIntermediateDirectories: true)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try? data.write(to: Self.snapshotDir.appendingPathComponent("\(name).png"))
        }
    }
}
