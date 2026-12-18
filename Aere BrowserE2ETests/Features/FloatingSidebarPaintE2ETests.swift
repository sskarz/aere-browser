@testable import Aere_Browser
import AppKit
import QuartzCore
import XCTest

/// (2026-12-18) The collapsed (floating) sidebar's paint. Sanskar's screenshot: after the sidebar slid in, a band down its
/// side showed the page and the checker shadow through it. The backdrop had been painted mid-slide (a Space colour fade, an
/// appearance change) against the window where the sidebar was then, leaving the part past the window's edge unpainted, and
/// moving a view doesn't repaint it, so the band stayed once it landed. Now the backdrop is painted as at rest wherever the
/// sidebar is. Also the Space slide over a floating sidebar: the next Space's look and the sliding rows stay inside the card's
/// outline (they filled its rounded corners and covered its line), and the outline is drawn above them.
@MainActor
final class FloatingSidebarPaintE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        BrowserRootView.holdsFloatingSlideClock = false
        SwipeHooks.resetAll()
        try super.tearDownWithError()
    }

    private func launch() -> NSWindow { relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"]) }

    /// The sidebar's own paint (its subviews hidden), as a bitmap of its bounds.
    private func backdrop(of sidebar: SidebarView) throws -> NSBitmapImageRep {
        let shown = sidebar.subviews.filter { !$0.isHidden }
        shown.forEach { $0.isHidden = true }
        defer { shown.forEach { $0.isHidden = false } }
        let rep = try XCTUnwrap(sidebar.bitmapImageRepForCachingDisplay(in: sidebar.bounds))
        sidebar.cacheDisplay(in: sidebar.bounds, to: rep)
        return rep
    }

    /// Samples down a column `x` points in from the sidebar's leading edge (the side that slides past the window's edge).
    private func column(_ rep: NSBitmapImageRep, x: CGFloat, in sidebar: SidebarView) -> [NSColor] {
        let scale = CGFloat(rep.pixelsWide) / max(1, sidebar.bounds.width)
        let height = sidebar.bounds.height
        return stride(from: height * 0.1, to: height * 0.9, by: height / 20).compactMap { y in
            rep.colorAt(x: Int((x * scale).rounded()), y: Int((y * scale).rounded()))?.usingColorSpace(.sRGB)
        }
    }

    /// What the layers hold (what the window server shows), not a fresh draw: a layer painted mid-slide keeps that paint.
    private func layerBitmap(of root: NSView) -> NSBitmapImageRep? {
        guard let layer = root.layer else { return nil }
        let w = Int(root.bounds.width), h = Int(root.bounds.height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        layer.render(in: gc.cgContext)
        return rep
    }

    private func close(_ a: NSColor, _ b: NSColor, tolerance: CGFloat = 3.0 / 255) -> Bool {
        abs(a.redComponent - b.redComponent) <= tolerance && abs(a.greenComponent - b.greenComponent) <= tolerance
            && abs(a.blueComponent - b.blueComponent) <= tolerance && abs(a.alphaComponent - b.alphaComponent) <= tolerance
    }

    /// Painted mid-slide (with a Space colour, and during a colour fade), the floating sidebar's backdrop is whole and the
    /// same as at rest, on both sides of the window.
    func testFloatingSidebarPaintsItsWholeBackdropWhereverItsSlideIs() async throws {
        _ = launch()
        let browser = try browser
        let workspace = try workspace
        let root = browser.rootView
        let home = try XCTUnwrap(workspace.spaces.first)
        workspace.updateSpaceColor(home.id, theme: home.theme,
                                   color: SpaceColor(stops: [.init(hue: 0.6, saturation: 0.6), .init(hue: 0.95, saturation: 0.7)],
                                                     intensity: 0.8))
        _ = await waitUntil(timeout: 3) { root.sidebar.spaceColor != nil && !root.colorTransition.isRunning }
        XCTAssertNotNil(root.sidebar.spaceColor, "the Space has a colour")
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsFloatingSlideClock = true

        for onRight in [false, true] {
            let side = onRight ? "right" : "left"
            AereSettings.shared.setSidebarOnRight(onRight)
            root.setSidebarCollapsed(true, animated: false)
            root.layoutSubtreeIfNeeded()
            let edge: (SidebarView) -> CGFloat = { onRight ? $0.bounds.width - 5 : 5 }

            // At rest, revealed.
            root.setSidebarRevealed(true)
            root.advanceFloatingSlide(toFraction: 1)
            XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "\(side): at rest")
            XCTAssertEqual(root.sidebar.backdropShift, .zero, "\(side): no shift at rest")
            let rest = try backdrop(of: root.sidebar)
            let restColumn = column(rest, x: edge(root.sidebar), in: root.sidebar)
            XCTAssertTrue(restColumn.allSatisfy { $0.alphaComponent > 0.99 }, "\(side): opaque at rest")
            root.sidebar.needsDisplay = true
            root.window?.displayIfNeeded()
            let restLayer = layerBitmap(of: root)
            let edgeX = onRight ? root.sidebar.frame.maxX - 5 : root.sidebar.frame.minX + 5
            let edgeYs = Array(stride(from: root.sidebar.frame.minY + root.sidebar.frame.height * 0.3,
                                      to: root.sidebar.frame.maxY - 60, by: 40))
            root.setSidebarRevealed(false)
            root.advanceFloatingSlide(toFraction: 1)

            // Mid-slide: part of it is past the window's edge.
            root.setSidebarRevealed(true)
            XCTAssertTrue(root.isFloatingSlideActive, "\(side): the reveal is held")
            root.advanceFloatingSlide(toFraction: 0.08)
            let outside = root.sidebar.frame.intersection(root.bounds).width < root.sidebar.frame.width - 20
            XCTAssertTrue(outside, "\(side): mid-slide the sidebar is partly past the window's edge (\(root.sidebar.frame))")
            XCTAssertNotEqual(root.sidebar.backdropShift.width, 0, "\(side): mid-slide it knows its shift")
            let mid = try backdrop(of: root.sidebar)
            let midColumn = column(mid, x: edge(root.sidebar), in: root.sidebar)
            XCTAssertTrue(midColumn.allSatisfy { $0.alphaComponent > 0.99 },
                          "\(side): the part past the window's edge is painted too (alphas \(midColumn.map { $0.alphaComponent }))")
            XCTAssertTrue(zip(midColumn, restColumn).allSatisfy { close($0, $1) },
                          "\(side): painted mid-slide it is what it is at rest (what shows once it lands)")

            // What the user saw: a real paint now (layer contents), then the slide lands without repainting.
            root.sidebar.needsDisplay = true
            root.window?.displayIfNeeded()
            root.advanceFloatingSlide(toFraction: 1)
            let landedLayer = try XCTUnwrap(layerBitmap(of: root), "\(side): the layers render")
            let reference = try XCTUnwrap(restLayer)
            XCTAssertFalse(edgeYs.isEmpty)
            for y in edgeYs {
                let got = try XCTUnwrap(landedLayer.colorAt(x: Int(edgeX), y: Int(y))?.usingColorSpace(.sRGB))
                let want = try XCTUnwrap(reference.colorAt(x: Int(edgeX), y: Int(y))?.usingColorSpace(.sRGB))
                XCTAssertTrue(close(got, want, tolerance: 6.0 / 255),
                              "\(side): painted mid-slide, once landed its edge at y \(Int(y)) is what it is at rest (\(got) vs \(want))")
            }
            root.setSidebarRevealed(false)
            root.advanceFloatingSlide(toFraction: 1)
            root.setSidebarRevealed(true)
            root.advanceFloatingSlide(toFraction: 0.08)

            // During a colour fade (the Space colour changing back to paper fades over the sidebar).
            root.sidebar.colorFade = (look: SpaceLook(theme: home.theme, color: nil), alpha: 0.5)
            let fading = try backdrop(of: root.sidebar)
            XCTAssertTrue(column(fading, x: edge(root.sidebar), in: root.sidebar).allSatisfy { $0.alphaComponent > 0.99 },
                          "\(side): a fade painted mid-slide is whole too")
            root.sidebar.colorFade = nil
            root.advanceFloatingSlide(toFraction: 1)
            XCTAssertEqual(root.sidebar.backdropShift, .zero, "\(side): landed")
            root.setSidebarRevealed(false)
            root.advanceFloatingSlide(toFraction: 1)
            root.setSidebarCollapsed(false, animated: false)
        }
        AereSettings.shared.setSidebarOnRight(false)
    }

    /// The outline: drawn by its own view above the sidebar, shown with the floating card only (revealed, sliding, and
    /// through a collapse / expand), never while docked or hidden.
    func testTheFloatingOutlineGoesWithTheCard() async throws {
        _ = launch()
        let browser = try browser
        let root = browser.rootView
        let outline = root.floatingOutline
        XCTAssertTrue(outline.isHidden, "docked: no outline")
        BrowserRootView.sidebarAnimationOverride = 0.4
        BrowserRootView.holdsTransitionClock = true
        BrowserRootView.holdsFloatingSlideClock = true

        browser.toggleSidebar()
        _ = await waitUntil(timeout: 3) { root.transitionIsRunning }
        root.advanceTransition(toFraction: 0.5)
        XCTAssertFalse(outline.isHidden, "collapsing: the card keeps its outline")
        XCTAssertEqual(outline.frame, root.sidebar.frame)
        root.advanceTransition(toFraction: 1)
        XCTAssertTrue(outline.isHidden, "collapsed, not revealed")

        root.setSidebarRevealed(true)
        root.advanceFloatingSlide(toFraction: 0.5)
        XCTAssertFalse(outline.isHidden, "sliding in")
        XCTAssertEqual(outline.frame, root.sidebar.frame, "it follows the sidebar")
        root.advanceFloatingSlide(toFraction: 1)
        XCTAssertFalse(outline.isHidden, "revealed")
        let order = root.subviews
        let sidebarIndex = try XCTUnwrap(order.firstIndex(of: root.sidebar))
        let outlineIndex = try XCTUnwrap(order.firstIndex(of: outline))
        let headerIndex = try XCTUnwrap(order.firstIndex(of: root.header))
        XCTAssertTrue(sidebarIndex < outlineIndex && outlineIndex < headerIndex, "above the sidebar, below the header")

        root.setSidebarRevealed(false)
        root.advanceFloatingSlide(toFraction: 1)
        XCTAssertTrue(outline.isHidden, "slid away")
        browser.toggleSidebar()
        _ = await waitUntil(timeout: 3) { root.transitionIsRunning }
        root.advanceTransition(toFraction: 1)
        XCTAssertTrue(outline.isHidden, "docked again")
    }

    /// A Space slide over the floating sidebar: the sidebar and the next Space's preview are clipped to the card inside its
    /// outline, the outline is above both, and nothing is left behind once it lands. Docked, nothing changes.
    func testASpaceSlideStaysInsideTheFloatingCard() async throws {
        _ = launch()
        SwipeHooks.apply(.slide)
        let browser = try browser
        let workspace = try workspace
        let root = browser.rootView
        let home = try XCTUnwrap(workspace.spaces.first)
        let other = try workspace.createSpace(name: "Harbor", theme: .blue)
        workspace.updateSpaceColor(other.id, theme: .blue, color: SpaceColor(stops: [.init(hue: 0.6, saturation: 0.85)], intensity: 0.8))

        // Docked: rectangle clipping only, as before.
        browser.switchToSpace(other.id, animated: true)
        XCTAssertTrue(browser.spaceSlide.isActive, "docked: a slide")
        browser.spaceSlide.advance(toFraction: 0.5)
        XCTAssertTrue(root.sidebar.clipsToBounds)
        XCTAssertNil(root.sidebar.layer?.mask, "docked: no card mask")
        XCTAssertEqual((browser.spaceSlide.preview?.superview as? SlideClipView)?.hasFloatingMask, false)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, other.id)

        // Floating, revealed.
        BrowserRootView.sidebarAnimationOverride = nil
        root.setSidebarCollapsed(true, animated: false)
        root.setSidebarRevealed(true)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.sidebar.frame, root.floatingSidebarFrame, "revealed at once")
        browser.switchToSpace(home.id, animated: true)
        XCTAssertTrue(browser.spaceSlide.isActive, "floating: a slide")
        browser.spaceSlide.advance(toFraction: 0.5)
        let mask = try XCTUnwrap(root.sidebar.layer?.mask as? CAShapeLayer, "the sidebar is clipped to its card")
        let maskPath = try XCTUnwrap(mask.path)
        let b = root.sidebar.bounds
        XCTAssertTrue(maskPath.contains(CGPoint(x: b.midX, y: b.midY)), "the card's inside shows")
        for corner in [CGPoint(x: b.minX + 2, y: b.minY + 2), CGPoint(x: b.maxX - 2, y: b.minY + 2),
                       CGPoint(x: b.minX + 2, y: b.maxY - 2), CGPoint(x: b.maxX - 2, y: b.maxY - 2)] {
            XCTAssertFalse(maskPath.contains(corner), "nothing shows in the rounded corner at \(corner)")
        }
        XCTAssertFalse(maskPath.contains(CGPoint(x: b.minX + 0.2, y: b.midY)), "nor outside the outline's line")
        let clip = try XCTUnwrap(browser.spaceSlide.preview?.superview as? SlideClipView)
        XCTAssertTrue(clip.hasFloatingMask, "the preview is clipped to the card")
        XCTAssertNotNil(clip.layer?.mask)
        XCTAssertFalse(root.floatingOutline.isHidden)
        let order = root.subviews
        let sidebarIndex = try XCTUnwrap(order.firstIndex(of: root.sidebar))
        let clipIndex = try XCTUnwrap(order.firstIndex(of: clip))
        let outlineIndex = try XCTUnwrap(order.firstIndex(of: root.floatingOutline))
        XCTAssertTrue(sidebarIndex < clipIndex && clipIndex < outlineIndex,
                      "the outline is above the sidebar and the preview (\(sidebarIndex), \(clipIndex), \(outlineIndex))")
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, home.id, "landed")
        XCTAssertNil(root.sidebar.layer?.mask, "nothing left behind")
        XCTAssertFalse(root.sidebar.clipsToBounds)
        XCTAssertFalse(root.floatingOutline.isHidden, "still revealed with its outline")
    }
}
