@testable import Aere_Browser
import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import XCTest

/// Moved from AdversarialSpaceSwipeE2ETests (Suite/AdversarialSpaceSwipeE2ETests.swift); its tests are scenarios of SpaceSwipeE2ETests.
/// (original class comment)
/// (QA of #470-#479) Trying to break the interactive Space swipe: a preview with many rows, a preview that repeats
/// the real sidebar's ids, every kind of Space looking right when it lands, everything a slide must not leave behind
/// (preview, overlays, clip, offset, display link, layout hook), a page that never reloads, rapid / reversed /
/// momentum-only / lost / cancelled gestures, gestures that must not start, Spaces added or removed mid-drag, dots
/// clicked during a slide, ⌘S during a slide and a slide during ⌘S, Reduce Motion, Light and Dark, colours at
/// 0 / 0.5 / 1 and right after landing, and a second window.
///
/// Fixture server only; real scroll-wheel events through `window.sendEvent`; the slide's clock is held
/// (`SpaceSlideController.holdsClock`) so a test looks at chosen points of the movement.
@MainActor
extension SpaceSwipeE2ETests {
    private enum Phase: Int64 { case none = 0, began = 1, changed = 2, ended = 4, cancelled = 8 }
    private enum Momentum: Int64 { case none = 0, begin = 1, `continue` = 2, end = 3 }



    // MARK: Helpers

    private func scroll(at point: NSPoint, in window: NSWindow, dx: Int32 = 0, phase: Phase,
                        momentum: Momentum = .none, natural: Bool = true) {
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: dx, wheel3: 0)
        else { return XCTFail("No scroll event") }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        cg.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        if let inverted = CGEventField(rawValue: 137) { cg.setIntegerValueField(inverted, value: natural ? 1 : 0) }
        guard let event = NSEvent(cgEvent: cg) else { return XCTFail("No NSEvent") }
        window.sendEvent(event)
    }

    /// Fingers over the sidebar: a began event, then `steps` changes of `step` (negative = fingers left = next Space).
    private func drag(_ window: NSWindow, at point: NSPoint, step: Int32, steps: Int, natural: Bool = true) {
        scroll(at: point, in: window, dx: step / 2, phase: .began, natural: natural)
        for _ in 0..<steps { scroll(at: point, in: window, dx: step, phase: .changed, natural: natural) }
    }

    private func end(_ window: NSWindow, at point: NSPoint) { scroll(at: point, in: window, phase: .ended) }

    private func sidebarPoint(_ browser: BrowserWindowController) -> NSPoint {
        let sidebar = browser.rootView.sidebar
        return sidebar.convert(NSPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
    }

    private func threeSpaces(colors: Bool = false, tabs: Bool = true) throws -> (BrowserWindowController, [Space]) {
        let browser = try browser
        let workspace = try workspace
        _ = try workspace.createSpace(name: "Work", theme: .blue)
        _ = try workspace.createSpace(name: "Play", theme: .green)
        let spaces = workspace.spaces
        XCTAssertGreaterThanOrEqual(spaces.count, 3)
        if tabs {
            for (index, space) in spaces.prefix(3).enumerated() {
                workspace.openTab(url: URL(string: "https://example.com/\(space.name.lowercased())-\(index)"), in: space, load: false)
            }
        }
        if colors {
            workspace.updateSpaceColor(spaces[0].id, theme: .paper,
                                       color: SpaceColor(stops: [.init(hue: 0.02, saturation: 0.9)], intensity: 0.9))
            workspace.updateSpaceColor(spaces[1].id, theme: .blue,
                                       color: SpaceColor(stops: [.init(hue: 0.6, saturation: 0.9)], intensity: 0.9))
        }
        browser.switchToSpace(spaces[0].id)
        return (browser, workspace.spaces)
    }

    private func assertClear(_ browser: BrowserWindowController, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let root = browser.rootView
        let slide = browser.spaceSlide
        XCTAssertEqual(root.sidebar.swipeOffset, 0, "\(message): offset", file: file, line: line)
        XCTAssertNil(slide.preview, "\(message): preview", file: file, line: line)
        XCTAssertNil(root.sidebar.lookOverlay, "\(message): sidebar overlay", file: file, line: line)
        XCTAssertNil(root.bezel.lookOverlay, "\(message): bezel overlay", file: file, line: line)
        XCTAssertFalse(slide.hasClock, "\(message): display link", file: file, line: line)
        XCTAssertFalse(slide.isActive, "\(message): mode", file: file, line: line)
        XCTAssertEqual(slide.mode, .idle, "\(message): mode", file: file, line: line)
        XCTAssertFalse(root.sidebar.clipsToBounds, "\(message): clip", file: file, line: line)
        XCTAssertNil(root.onLayoutPass, "\(message): layout hook", file: file, line: line)
        XCTAssertNil(slide.targetSpaceID, "\(message): target", file: file, line: line)
        XCTAssertEqual(slide.progress, 0, "\(message): progress", file: file, line: line)
        XCTAssertFalse(browser.spaceSwipe.isTracking, "\(message): tracker", file: file, line: line)
        XCTAssertNil(driver.findView(identifier: "aere.spaceSwipePreview", in: browser.window!), "\(message): view", file: file, line: line)
    }

    /// The sidebar's real pixel at (x, y) as its layer renders (opacity and masks honoured).
    private func layerPixel(_ view: NSView, x: Int, y: Int) -> [CGFloat] {
        view.window?.displayIfNeeded()
        view.displayIfNeeded()
        guard let layer = view.layer else { return [] }
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return [] }
        layer.render(in: ctx)
        let p = data.assumingMemoryBound(to: UInt8.self)
        let offset = (y * w + x) * 4
        return (0..<3).map { CGFloat(p[offset + $0]) / 255 }
    }

    private func distance(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        guard a.count == 3, b.count == 3 else { return 99 }
        return abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2])
    }

    private func allViews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allViews) }

    // MARK: 1. Cost of the preview

    /// A Space with 100 tabs, folders, favorites: what the first event of a gesture costs (the preview is built then),
    /// and what a frame costs once it exists.
    func scenarioPreviewCostWithAHundredTabsFoldersAndFavorites() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let workspace = try workspace
        let target = spaces[1]
        var opened: [SidebarItem] = []
        for i in 0..<100 {
            opened.append(workspace.openTab(url: URL(string: "https://example.com/many\(i)"), in: target, load: false))
        }
        // 5 folders (expanded) with 4 pinned tabs each, 10 favorites.
        for f in 0..<5 {
            let folder = workspace.newFolder(in: target, name: "Folder \(f)")
            for k in 0..<4 {
                let item = opened[f * 4 + k]
                workspace.pin(item.id)
                workspace.move(item.id, to: .pinned, parentID: folder.id, index: nil, in: target)
            }
            workspace.setFolderExpanded(folder.id, true)
        }
        for k in 20..<30 { workspace.move(opened[k].id, to: .favorite, parentID: nil, index: nil, in: target) }
        browser.switchToSpace(spaces[0].id)
        let point = sidebarPoint(browser)
        let slide = browser.spaceSlide

        func measure(_ label: String) -> (build: [Double], rows: Int) {
            var builds: [Double] = []
            for _ in 0..<6 {
                let t = CACurrentMediaTime()
                scroll(at: point, in: window, dx: -5, phase: .began)
                scroll(at: point, in: window, dx: -12, phase: .changed)
                builds.append((CACurrentMediaTime() - t) * 1000)
                XCTAssertNotNil(slide.preview)
                scroll(at: point, in: window, phase: .cancelled)
                slide.advance(toFraction: 1)
                assertClear(browser, "after a measured gesture (\(label))")
            }
            builds.sort()
            return (builds, slide.previewRowCount)
        }

        // The usual case: the selected tab is within the first screenful (25 pinned rows come first here).
        target.selectedItemID = opened[0].id
        let shallow = measure("selected near the top")
        XCTAssertLessThan(shallow.rows, 40, "Only the rows the viewport can show are built")

        var frames: [Double] = []
        scroll(at: point, in: window, dx: -5, phase: .began)
        scroll(at: point, in: window, dx: -12, phase: .changed)
        for _ in 0..<40 {
            let t = CACurrentMediaTime()
            scroll(at: point, in: window, dx: -2, phase: .changed)
            frames.append((CACurrentMediaTime() - t) * 1000)
        }
        frames.sort()
        scroll(at: point, in: window, phase: .cancelled)
        slide.advance(toFraction: 1)

        // A selected tab far down makes the real sidebar scroll to it: the whole list is built then.
        target.selectedItemID = opened[opened.count - 1].id
        let deep = measure("selected far down")
        print(String(format: "M17-METRIC space-swipe-preview: items=%d builtShallow=%d firstEventMedianMs=%.2f firstEventMaxMs=%.2f builtDeep=%d deepMedianMs=%.2f frameMedianMs=%.3f frameMaxMs=%.3f",
                     workspace.todayItems(in: target).count + 20 + 10, shallow.rows, shallow.build[shallow.build.count / 2],
                     shallow.build.last ?? 0, deep.rows, deep.build[deep.build.count / 2],
                     frames[frames.count / 2], frames.last ?? 0))
        XCTAssertLessThan(shallow.build[shallow.build.count / 2], 20, "The first event of a gesture costs about a frame or two")
        XCTAssertLessThan(deep.build[deep.build.count / 2], 120)
        XCTAssertLessThan(frames[frames.count / 2], 4)
    }

    // MARK: 2. Accessibility and hit testing

    /// While a slide runs the preview doesn't repeat any id of the real sidebar, isn't in the accessibility tree
    /// below itself, and a click over it reaches nothing of it.
    func scenarioThePreviewRepeatsNoIdAndCannotBePressed() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let sidebar = browser.rootView.sidebar
        let point = sidebarPoint(browser)
        let realIDs = Set(allViews(sidebar).compactMap { v -> String? in
            let id = v.accessibilityIdentifier()
            return id.isEmpty ? nil : id
        })
        XCTAssertGreaterThan(realIDs.count, 10)

        drag(window, at: point, step: -12, steps: 10)
        let preview = try XCTUnwrap(browser.spaceSlide.preview)
        XCTAssertEqual(preview.accessibilityIdentifier(), "aere.spaceSwipePreview")
        let previewViews = allViews(preview).filter { $0 !== preview }
        XCTAssertGreaterThan(previewViews.count, 5)
        for view in previewViews {
            let id = view.accessibilityIdentifier()
            XCTAssertFalse(!id.isEmpty && realIDs.contains(id), "The preview repeats \(id)")
            let raw = view.identifier?.rawValue ?? ""
            XCTAssertFalse(!raw.isEmpty && realIDs.contains(raw), "The preview repeats identifier \(raw)")
        }
        XCTAssertEqual(preview.accessibilityChildren()?.count ?? 0, 0, "Nothing below the preview is in the accessibility tree")
        // A window-wide lookup finds the real one, whatever the order.
        for id in ["aere.newTabButton", "aere.sidebar.spaceDots", "aere.addressPill"] where realIDs.contains(id) {
            let found = try XCTUnwrap(driver.findView(identifier: id, in: window))
            XCTAssertTrue(found.isDescendant(of: sidebar) && !found.isDescendant(of: preview), "\(id) is the real one")
        }
        // The Space's tab row of the preview (its own tab id) isn't findable by the id the tests use.
        let item = try XCTUnwrap(browser.workspace.todayItems(in: spaces[1]).first)
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(item.id.uuidString)", in: window),
                     "The next Space's row isn't found through its normal id")

        // Hit testing: nothing in the preview's rectangle belongs to the preview.
        let root = browser.rootView
        let frame = preview.convert(preview.bounds, to: root)
        var probed = 0
        for fx in stride(from: 0.05, through: 0.95, by: 0.15) {
            for fy in stride(from: 0.05, through: 0.95, by: 0.1) {
                let p = NSPoint(x: frame.minX + frame.width * fx, y: frame.minY + frame.height * fy)
                guard root.bounds.contains(p), let hit = root.hitTest(root.convert(p, to: root.superview)) else { continue }
                XCTAssertFalse(hit.isDescendant(of: preview), "A click would reach the preview at \(p)")
                probed += 1
            }
        }
        XCTAssertGreaterThan(probed, 20)
        scroll(at: point, in: window, phase: .cancelled)
        browser.spaceSlide.advance(toFraction: 1)
        assertClear(browser, "after the check")
    }

    // MARK: 3. The preview looks like the Space's real sidebar

    /// Each kind of Space: what the preview shows at rest matches what the real sidebar shows once it landed
    /// (same rows, same frames, same selection, same dots); snapshots of both are written for review.
    func scenarioPreviewMatchesTheRealSidebarAfterLandingForEveryKindOfSpace() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces()
        let workspace = try workspace
        let slide = browser.spaceSlide
        let sidebar = browser.rootView.sidebar

        // Space 1: pinned tabs in an expanded and a collapsed folder, favorites, a dark colour mode, a selected Easel.
        let work = spaces[1]
        let tabs = (0..<6).map { workspace.openTab(url: URL(string: "https://example.com/w\($0)"), in: work, load: false) }
        let open = workspace.newFolder(in: work, name: "Open")
        let shut = workspace.newFolder(in: work, name: "Shut")
        for item in tabs[0..<2] { workspace.pin(item.id); workspace.move(item.id, to: .pinned, parentID: open.id, index: nil, in: work) }
        for item in tabs[2..<4] { workspace.pin(item.id); workspace.move(item.id, to: .pinned, parentID: shut.id, index: nil, in: work) }
        workspace.setFolderExpanded(open.id, true)
        workspace.setFolderExpanded(shut.id, false)
        workspace.move(tabs[4].id, to: .favorite, parentID: nil, index: nil, in: work)
        let easel = workspace.newEasel(in: work)
        work.selectedItemID = easel.id
        workspace.updateSpaceColor(work.id, theme: .blue,
                                   color: SpaceColor(stops: [.init(hue: 0.6, saturation: 0.8)], intensity: 0.8, mode: .dark))

        // Space 2: empty (nothing in Today) with a split group in the other direction is covered below.
        let play = spaces[2]
        for item in workspace.todayItems(in: play) { workspace.closeItem(item.id) }

        struct Shape: Equatable {
            var today: [String]; var pinned: [String]; var favorites: Int; var dots: Int; var current: UUID?
            var selected: UUID?
        }
        func shape(of view: SidebarView) -> Shape {
            Shape(today: view.rows.map { $0.tab.state.displayTitle }, pinned: view.pinnedRows.map { "\(type(of: $0))" },
                  favorites: view.favoritesGrid.subviews.count, dots: view.spaceDots.count,
                  current: view.spaceDots.first(where: { $0.isCurrent })?.entry.id, selected: view.content.selectedID)
        }

        for (index, space) in [work, play].enumerated() {
            browser.switchToSpace(spaces[0].id)
            drag(window, at: sidebarPoint(browser), step: -14, steps: 3)
            if index == 1 { // two Spaces away: slide to the third from the second
                scroll(at: sidebarPoint(browser), in: window, phase: .cancelled)
                slide.advance(toFraction: 1)
                browser.switchToSpace(spaces[1].id)
                drag(window, at: sidebarPoint(browser), step: -14, steps: 3)
            }
            let preview = try XCTUnwrap(slide.preview)
            XCTAssertEqual(slide.targetSpaceID, space.id)
            preview.layoutSubtreeIfNeeded()
            let before = shape(of: preview)
            let previewRows = preview.rows.map { $0.frame }
            let previewDots = preview.spaceDots.map { $0.frame }
            let previewFavorites = preview.favoritesGrid.frame
            let previewLook = preview.appearance?.name
            await saveComposedSnapshot(window: window, "adv-swipe-preview-\(index)-mid")
            // Land it.
            scroll(at: sidebarPoint(browser), in: window, dx: -80, phase: .changed)
            end(window, at: sidebarPoint(browser))
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, space.id)
            sidebar.layoutSubtreeIfNeeded()
            let after = shape(of: sidebar)
            XCTAssertEqual(before.today, after.today, "Space \(index): the same Today rows")
            XCTAssertEqual(before.pinned, after.pinned, "Space \(index): the same pinned tree (folders open / shut)")
            XCTAssertEqual(before.favorites, after.favorites, "Space \(index): the same favorites")
            XCTAssertEqual(before.dots, after.dots)
            XCTAssertEqual(before.current, after.current, "The target's own dot is the current one")
            XCTAssertEqual(before.selected, after.selected, "Space \(index): the same selection")
            XCTAssertEqual(previewRows, sidebar.rows.map { $0.frame }, "Space \(index): rows sit where the real ones do")
            XCTAssertEqual(previewDots, sidebar.spaceDots.map { $0.frame }, "Space \(index): dots sit where the real ones do")
            XCTAssertEqual(previewFavorites, sidebar.favoritesGrid.frame)
            if let color = space.color, let name = color.appearanceName {
                XCTAssertEqual(previewLook, NSAppearance.Name(rawValue: name.rawValue), "The preview takes the colour mode's appearance")
            }
            await saveComposedSnapshot(window: window, "adv-swipe-preview-\(index)-landed")
            assertClear(browser, "after landing \(index)")
        }
    }

    // MARK: 4. Nothing left behind

    /// A Space deleted under a slide, one added, the current one deleted: the slide ends cleanly and never switches to
    /// something that no longer exists.
    func scenarioSpacesAddedAndRemovedMidDragLeaveNothingBehind() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let workspace = try workspace
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)

        // The target (next) Space goes while the fingers are down.
        drag(window, at: point, step: -14, steps: 6)
        XCTAssertEqual(slide.targetSpaceID, spaces[1].id)
        try workspace.deleteSpace(spaces[1].id)
        XCTAssertNotEqual(slide.targetSpaceID, spaces[1].id, "The preview isn't of a deleted Space")
        if slide.preview != nil { XCTAssertEqual(slide.targetSpaceID, browser.swipeTarget(1)?.id) }
        for _ in 0..<4 { scroll(at: point, in: window, dx: -14, phase: .changed) }
        end(window, at: point)
        slide.advance(toFraction: 1)
        XCTAssertNotNil(workspace.space(browser.currentSpaceID))
        XCTAssertNil(workspace.space(spaces[1].id))
        assertClear(browser, "deleted target, released")

        // A Space added while the fingers are down: the target is still the right one.
        browser.switchToSpace(spaces[0].id)
        drag(window, at: point, step: -14, steps: 5)
        let wanted = browser.swipeTarget(1)?.id
        _ = try workspace.createSpace(name: "Late", theme: .red)
        scroll(at: point, in: window, dx: -14, phase: .changed)
        XCTAssertTrue(slide.targetSpaceID == nil || slide.targetSpaceID == browser.swipeTarget(1)?.id || slide.targetSpaceID == wanted)
        end(window, at: point)
        slide.advance(toFraction: 1)
        XCTAssertNotNil(workspace.space(browser.currentSpaceID))
        assertClear(browser, "added Space, released")

        // The current Space deleted under the fingers.
        let current = browser.currentSpaceID
        browser.switchToSpace(workspace.spaces[1].id)
        drag(window, at: point, step: -14, steps: 5)
        let victim = browser.currentSpaceID
        _ = current
        try workspace.deleteSpace(victim)
        XCTAssertNotNil(workspace.space(browser.currentSpaceID), "The window moved to a Space that exists")
        for _ in 0..<3 { scroll(at: point, in: window, dx: -14, phase: .changed) }
        end(window, at: point)
        slide.advance(toFraction: 1)
        XCTAssertNotNil(workspace.space(browser.currentSpaceID))
        assertClear(browser, "current Space deleted")

        // A slide started by a dot, its target deleted at 40 %.
        let fresh = try workspace.createSpace(name: "Doomed", theme: .ink)
        browser.switchToSpace(fresh.id, animated: true)
        slide.advance(toFraction: 0.4)
        try workspace.deleteSpace(fresh.id)
        slide.advance(toFraction: 1)
        XCTAssertNotNil(workspace.space(browser.currentSpaceID))
        assertClear(browser, "clicked Space deleted mid-slide")
    }

    /// Every way a slide in flight can be cut short: overlay, Command Bar mid-drag, resize, ⌘S, window close.
    func scenarioEveryInterruptionLeavesNothingBehind() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let root = browser.rootView
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)

        // Overlay opened by code while the fingers are down: the swipe lands where it was heading or ends clean.
        drag(window, at: point, step: -14, steps: 6)
        browser.showSpaceEditor(editing: nil)
        XCTAssertNotNil(root.overlay)
        assertClear(browser, "overlay mid-drag")
        for _ in 0..<5 { scroll(at: point, in: window, dx: -14, phase: .changed) }
        end(window, at: point)
        assertClear(browser, "gesture continuing under an overlay")
        browser.dismissOverlay()
        browser.switchToSpace(spaces[0].id)

        // Command Bar opened mid-drag.
        drag(window, at: point, step: -14, steps: 6)
        browser.showCommandBar(.newTab)
        XCTAssertTrue(browser.commandBar.isVisible)
        assertClear(browser, "Command Bar mid-drag")
        for _ in 0..<5 { scroll(at: point, in: window, dx: -14, phase: .changed) }
        end(window, at: point)
        assertClear(browser, "gesture continuing under the Command Bar")
        XCTAssertTrue(browser.commandBar.isVisible, "The bar stays open")
        browser.commandBar.dismiss()
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // Resize while sliding.
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.4)
        var frame = window.frame
        frame.size.width += 120
        window.setFrame(frame, display: true)
        window.layoutIfNeeded()
        XCTAssertFalse(slide.isActive, "A resize lands the slide")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear(browser, "resized mid-slide")
        // ...and mid-drag.
        let point2 = sidebarPoint(browser)
        drag(window, at: point2, step: -14, steps: 6)
        frame.size.width -= 120
        window.setFrame(frame, display: true)
        window.layoutIfNeeded()
        send(window, at: point2)
        assertClear(browser, "resized mid-drag")

        // ⌘S while sliding (the slide must not fight the collapse).
        browser.switchToSpace(spaces[0].id)
        browser.switchToSpace(spaces[1].id, animated: true)
        slide.advance(toFraction: 0.5)
        browser.toggleSidebar()
        root.advanceTransition(toFraction: 1)
        root.finishTransition()
        slide.advance(toFraction: 1)
        window.layoutIfNeeded()
        XCTAssertTrue(root.isSidebarCollapsed)
        assertClear(browser, "⌘S mid-slide")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertFalse(root.isTransitioning)
        XCTAssertFalse(root.hasTransitionClock)
        browser.toggleSidebar()
        root.finishTransition()
        XCTAssertFalse(root.isSidebarCollapsed)
        assertClear(browser, "expanded again")

        // The window closing mid-drag.
        drag(window, at: sidebarPoint(browser), step: -14, steps: 6)
        XCTAssertNotNil(slide.preview)
        window.close()
        XCTAssertEqual(slide.mode, .idle)
        XCTAssertFalse(slide.hasClock)
        XCTAssertNil(slide.preview)
    }

    private func send(_ window: NSWindow, at point: NSPoint) { end(window, at: point) }

    // MARK: 5. Selection and page state

    /// Landing shows the target Space's own selected tab with no reload, leaves the old Space's tab and its history
    /// alone, and survives a Peek and Split View in either Space.
    func scenarioLandingShowsTheTargetsSelectionWithoutReloadingAnything() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(tabs: false)
        let workspace = try workspace
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)

        // Space 0: page A then B in one tab (a back list). Space 1: page C, selected; plus a Split View of C and D.
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        a.load(fixtureURL("/page-b"))
        let loadedB = await waitUntil(timeout: 10) { a.state.url?.path() == "/page-b" && !a.state.isLoading }
        XCTAssertTrue(loadedB)
        let canGoBack = a.state.canGoBack
        let aToken = try await loadToken(of: a)
        browser.switchToSpace(spaces[1].id)
        let c = try await openTabAndWait(fixtureURL("/page-c"))
        let cItem = try XCTUnwrap(workspace.items[c.id])
        let d = workspace.openTab(url: fixtureURL("/page-a"), in: spaces[1], load: true)
        try workspace.addToSplit(d.id, joining: c.id, in: spaces[1])
        browser.selectTab(id: c.id)
        _ = cItem
        let cToken = try await loadToken(of: c)
        let requested = await waitUntil(timeout: 10) { self.fixtureServer.requestCount(matchingPath: "/page-a") >= 2 }
        XCTAssertTrue(requested, "The split pane's page was requested")
        let requests = ["/page-a", "/page-b", "/page-c"].map { fixtureServer.requestCount(matchingPath: $0) }
        browser.switchToSpace(spaces[0].id)
        XCTAssertEqual(browser.selectedItemID, a.id)

        for round in 0..<2 {
            // With a Peek open in Space 0 for the first round: the swipe isn't offered while a card is open.
            if round == 0 {
                browser.showPeek(fixtureURL("/page-b"))
                let claimed = browser.spaceSwipe.claimedEvents
                drag(window, at: point, step: -14, steps: 10)
                end(window, at: point)
                XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "Not with a Peek open")
                XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
                browser.dismissOverlay()
                // A Peek opened while the fingers are down ends the swipe.
                drag(window, at: point, step: -14, steps: 6)
                XCTAssertNotNil(slide.preview)
                browser.showPeek(fixtureURL("/page-b"))
                assertClear(browser, "Peek opened mid-drag")
                browser.dismissOverlay()
            }
            drag(window, at: point, step: -14, steps: 10)
            end(window, at: point)
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
            XCTAssertEqual(browser.selectedItemID, c.id, "The target's own selected tab (c=\(c.id) d=\(d.id) a=\(a.id))")
            XCTAssertTrue(browser.rootView.container.isShowingSplit, "Space 1's Split View shows")
            let now = try await loadToken(of: c)
            XCTAssertEqual(now, cToken, "Space 1's page wasn't reloaded")
            assertClear(browser, "round \(round)")

            drag(window, at: point, step: 14, steps: 10)
            end(window, at: point)
            slide.advance(toFraction: 1)
            XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
            XCTAssertEqual(browser.selectedItemID, a.id)
            XCTAssertFalse(browser.rootView.container.isShowingSplit)
            let back = try await loadToken(of: a)
            XCTAssertEqual(back, aToken, "Space 0's page wasn't reloaded")
            XCTAssertEqual(a.state.canGoBack, canGoBack, "Its back list is untouched")
            XCTAssertEqual(a.state.url?.path(), "/page-b")
            assertClear(browser, "round \(round) back")
        }
        XCTAssertEqual(["/page-a", "/page-b", "/page-c"].map { fixtureServer.requestCount(matchingPath: $0) }, requests,
                       "No request was made by any swipe")
    }

    // MARK: 6. Gestures

    /// Ten quick swipes with the previous one still settling, a reversal through zero, momentum without a gesture,
    /// a gesture whose end never comes, a cancelled gesture.
    func scenarioRapidReversedMomentumLostAndCancelledGestures() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)

        // 10 swipes, each starting while the last one is still settling (its clock is held at 30 %).
        var expected = 0
        for i in 0..<10 {
            let forward = i % 3 != 2
            let wantedIndex = (expected + (forward ? 1 : -1) + 3) % 3 // (round 3) the ends wrap
            drag(window, at: point, step: forward ? -16 : 16, steps: 8)
            end(window, at: point)
            if wantedIndex != expected { XCTAssertEqual(slide.mode, .settling, "Swipe \(i)") }
            slide.advance(toFraction: 0.3)
            expected = wantedIndex
        }
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[expected].id, "Ten swipes end where the arithmetic says")
        assertClear(browser, "ten rapid swipes")
    }

    func scenarioReversalThroughZeroRebuildsThePreviewForTheOtherSide() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        browser.switchToSpace(spaces[1].id)
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)
        let sidebar = browser.rootView.sidebar
        let width = sidebar.bounds.width

        drag(window, at: point, step: -14, steps: 6)
        XCTAssertEqual(slide.targetSpaceID, spaces[2].id)
        let firstShift = SpaceSwipeModel.dampedPreviewProgress(travel: CGFloat(7 + 84), width: width) * width
        XCTAssertEqual(slide.preview?.frame.minX ?? 0, width - firstShift, accuracy: 1)
        let built = slide.previewsBuilt
        // Fingers go back past the start and on to the other side.
        for _ in 0..<14 { scroll(at: point, in: window, dx: 14, phase: .changed) }
        XCTAssertGreaterThan(slide.progress * -1, 0, "Now toward the previous Space")
        XCTAssertEqual(slide.targetSpaceID, spaces[0].id)
        XCTAssertGreaterThan(slide.previewsBuilt, built)
        let overlay = try XCTUnwrap(sidebar.lookOverlay)
        XCTAssertEqual(overlay.look.color, spaces[0].color, "The blend is toward Space 0's colour now")
        XCTAssertEqual(slide.blendAlpha, abs(slide.progress), accuracy: 0.001)
        XCTAssertLessThan(slide.preview?.frame.minX ?? 1, 0, "Comes in from the leading side")
        XCTAssertEqual(sidebar.swipeOffset, -slide.progress * width, accuracy: 0.5)
        // Back to exactly zero and let go: nothing switches.
        scroll(at: point, in: window, dx: Int32(browser.spaceSwipe.travel.rounded()), phase: .changed)
        end(window, at: point)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "Released near the start: no switch")
        assertClear(browser, "reversed")
    }

    func scenarioMomentumOnlyLostEndAndCancelledGesturesLeaveNothing() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)

        // Momentum with no gesture before it (a gesture that began elsewhere): not ours.
        let claimed = browser.spaceSwipe.claimedEvents
        scroll(at: point, in: window, dx: -30, phase: .none, momentum: .begin)
        scroll(at: point, in: window, dx: -30, phase: .none, momentum: .continue)
        scroll(at: point, in: window, phase: .none, momentum: .end)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed)
        assertClear(browser, "momentum only")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)

        // A gesture whose end never came, then a new began over it.
        drag(window, at: point, step: -14, steps: 5)
        XCTAssertNotNil(slide.preview)
        scroll(at: point, in: window, dx: -4, phase: .began)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "The lost gesture ended without switching")
        scroll(at: point, in: window, phase: .cancelled)
        slide.advance(toFraction: 1)
        assertClear(browser, "lost end then cancelled")

        // A cancelled phase mid-drag.
        drag(window, at: point, step: -14, steps: 12)
        scroll(at: point, in: window, phase: .cancelled)
        XCTAssertEqual(browser.spaceSwipe.lastOutcome, .cancelled)
        XCTAssertEqual(slide.mode, .settling)
        slide.advance(toFraction: 0.5)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear(browser, "cancelled")

        // Momentum after a claimed gesture is swallowed; a stale momentum 'end' later doesn't break the next gesture.
        drag(window, at: point, step: -16, steps: 8)
        end(window, at: point)
        scroll(at: point, in: window, dx: -10, phase: .none, momentum: .begin)
        scroll(at: point, in: window, dx: -5, phase: .none, momentum: .continue)
        scroll(at: point, in: window, phase: .none, momentum: .end)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        drag(window, at: point, step: 16, steps: 8)
        end(window, at: point)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear(browser, "momentum then back")

        // An `ended` with no claimed gesture does nothing; a lone `changed` over the page also does nothing.
        end(window, at: point)
        let pagePoint = browser.rootView.container.convert(NSPoint(x: browser.rootView.container.bounds.midX,
                                                                 y: browser.rootView.container.bounds.midY), to: nil)
        scroll(at: pagePoint, in: window, dx: -30, phase: .changed)
        assertClear(browser, "stray events")
    }

    // MARK: 7. Swipes that must not start

    func scenarioSwipesThatMustNotStart() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let root = browser.rootView
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)
        func refused(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
            let claimed = browser.spaceSwipe.claimedEvents
            drag(window, at: sidebarPoint(browser), step: -16, steps: 8)
            end(window, at: sidebarPoint(browser))
            XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "\(what): not claimed", file: file, line: line)
            XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "\(what): no switch", file: file, line: line)
            XCTAssertNil(slide.preview, "\(what): no preview", file: file, line: line)
            XCTAssertEqual(root.sidebar.swipeOffset, 0, "\(what): no offset", file: file, line: line)
        }

        // An overlay card open.
        browser.showSpaceEditor(editing: nil)
        XCTAssertNotNil(root.overlay)
        refused("overlay")
        browser.dismissOverlay()

        // Command Bar.
        browser.showCommandBar(.newTab)
        refused("Command Bar")
        browser.commandBar.dismiss()

        // Find bar showing: swiping the sidebar is still allowed (it is not a modal thing); only check no breakage.
        browser.showFind()
        XCTAssertTrue(browser.isFindBarVisible)
        drag(window, at: point, step: -16, steps: 8)
        end(window, at: point)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "A find bar doesn't stop the swipe")
        assertClear(browser, "find bar open")
        XCTAssertTrue(browser.isFindBarVisible, "The find bar stays")
        browser.closeFind()
        browser.switchToSpace(spaces[0].id)

        // A sidebar row pressed (a drag in progress).
        let rowView = try XCTUnwrap(root.sidebar.rows.first)
        let start = rowView.convert(NSPoint(x: rowView.bounds.midX, y: rowView.bounds.midY), to: nil)
        driver.pressAndDrag(from: start, through: [NSPoint(x: start.x, y: start.y - 30)], in: window)
        XCTAssertNotNil(root.sidebar.press)
        refused("row drag")
        driver.release(at: start, in: window)

        // Collapsed: hidden sidebar (nothing to swipe) and revealed (floating sidebar over the page).
        root.setSidebarCollapsed(true, animated: false)
        window.layoutIfNeeded()
        let hiddenPoint = NSPoint(x: 40, y: window.frame.height / 2)
        let claimed = browser.spaceSwipe.claimedEvents
        scroll(at: hiddenPoint, in: window, dx: -5, phase: .began)
        for _ in 0..<8 { scroll(at: hiddenPoint, in: window, dx: -16, phase: .changed) }
        end(window, at: hiddenPoint)
        XCTAssertEqual(browser.spaceSwipe.claimedEvents, claimed, "A hidden floating sidebar can't be swiped")
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        root.setSidebarRevealed(true)
        window.layoutIfNeeded()
        let revealedPoint = sidebarPoint(browser)
        drag(window, at: revealedPoint, step: -16, steps: 8)
        XCTAssertNotNil(slide.preview, "The revealed floating sidebar swipes")
        XCTAssertEqual(slide.preview?.frame.width ?? 0, root.sidebar.bounds.width, accuracy: 0.5)
        end(window, at: revealedPoint)
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear(browser, "floating sidebar")
        root.setSidebarRevealed(false)
        root.setSidebarCollapsed(false, animated: false)
        browser.switchToSpace(spaces[0].id)

        // One Space only (incognito): never.
        let incognito = AereAppController.shared.openIncognitoWindow()
        let privateWindow = try XCTUnwrap(incognito.window)
        XCTAssertLessThan(incognito.workspace.spaces.count, 2)
        let ip = sidebarPoint(incognito)
        let c2 = incognito.spaceSwipe.claimedEvents
        drag(privateWindow, at: ip, step: -16, steps: 8)
        end(privateWindow, at: ip)
        XCTAssertEqual(incognito.spaceSwipe.claimedEvents, c2)
        assertClear(incognito, "incognito single Space")
        privateWindow.close()
    }

    func scenarioOnlyOneSpaceAndTheSidebarOnTheRight() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try self.browser
        let slide = browser.spaceSlide
        let point = sidebarPoint(browser)
        // One Space: a rubber band both ways, never a preview or an overlay; nothing is left.
        XCTAssertEqual(try workspace.spaces.count, 1)
        for step: Int32 in [-14, 14] {
            drag(window, at: point, step: step, steps: 8)
            XCTAssertNil(slide.preview)
            XCTAssertNil(browser.rootView.sidebar.lookOverlay)
            XCTAssertNotEqual(browser.rootView.sidebar.swipeOffset, 0)
            end(window, at: point)
            slide.advance(toFraction: 1)
            assertClear(browser, "one Space")
        }
        // Sidebar on the right with three Spaces: the preview comes in from the correct side and lands.
        let (b2, spaces) = try threeSpaces(colors: true)
        AereSettings.shared.setSidebarOnRight(true)
        window.layoutIfNeeded()
        let width = b2.rootView.sidebar.bounds.width
        let p2 = sidebarPoint(b2)
        drag(window, at: p2, step: -14, steps: 8)
        let preview = try XCTUnwrap(slide.preview)
        let expectedProgress = SpaceSwipeModel.dampedPreviewProgress(travel: CGFloat(7 + 112), width: width)
        XCTAssertEqual(preview.frame.minX, width - expectedProgress * width, accuracy: 1)
        XCTAssertEqual(preview.superview?.frame, b2.rootView.sidebar.frame, "The clip follows the right-hand sidebar")
        let alpha = slide.blendAlpha
        XCTAssertEqual(alpha, expectedProgress, accuracy: 0.01)
        end(window, at: p2)
        slide.advance(toFraction: 1)
        XCTAssertEqual(b2.currentSpaceID, spaces[1].id)
        assertClear(b2, "right sidebar")
        AereSettings.shared.setSidebarOnRight(false)
    }

    // MARK: 8. Dots clicked during a slide, collapse during a slide, slide during a collapse

    func scenarioDotsClickedDuringASlideAndCollapseInteractions() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let root = browser.rootView
        let sidebar = root.sidebar
        let slide = browser.spaceSlide

        // Click the same dot repeatedly mid-slide: one slide, one landing.
        sidebar.onSelectSpace?(spaces[1].id)
        slide.advance(toFraction: 0.3)
        for _ in 0..<5 { sidebar.onSelectSpace?(spaces[1].id) }
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertEqual(slide.completedCount, 1)
        assertClear(browser, "same dot ×6")

        // A far Space, then a near one mid-slide: the first lands, the second slides on from there.
        browser.switchToSpace(spaces[0].id)
        sidebar.onSelectSpace?(spaces[2].id)
        slide.advance(toFraction: 0.5)
        sidebar.onSelectSpace?(spaces[1].id)
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id, "The far one landed first")
        XCTAssertEqual(slide.targetSpaceID, spaces[1].id)
        XCTAssertEqual(slide.preview.map { $0.frame.minX } ?? 1, -sidebar.bounds.width, accuracy: 0.5, "Comes in from the leading side")
        slide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        assertClear(browser, "far then near")

        // ⌘S while the slide runs, with the held clocks of both: the collapse starts (its own transition),
        // the slide lands first; no stuck anything either way.
        browser.switchToSpace(spaces[0].id)
        sidebar.onSelectSpace?(spaces[1].id)
        slide.advance(toFraction: 0.6)
        browser.toggleSidebar()
        window.layoutIfNeeded()
        XCTAssertFalse(slide.isActive, "A collapse lands the slide first")
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        root.advanceTransition(toFraction: 0.5)
        root.advanceTransition(toFraction: 1)
        root.finishTransition()
        XCTAssertTrue(root.isSidebarCollapsed)
        assertClear(browser, "collapse after slide")

        // A slide while the expand transition runs (swipe over the incoming sidebar).
        browser.toggleSidebar()
        window.layoutIfNeeded()
        root.advanceTransition(toFraction: 0.4)
        let p = sidebarPoint(browser)
        drag(window, at: p, step: -14, steps: 6)
        XCTAssertFalse(root.isTransitioning, "A swipe lands the change in flight first")
        XCTAssertFalse(root.isSidebarCollapsed)
        end(window, at: p)
        slide.advance(toFraction: 1)
        assertClear(browser, "swipe during an expand")
        XCTAssertEqual(browser.currentSpaceID, spaces[2].id)
        XCTAssertFalse(root.hasTransitionClock)

        // The dot while the collapse runs.
        browser.toggleSidebar()
        window.layoutIfNeeded()
        root.advanceTransition(toFraction: 0.4)
        sidebar.onSelectSpace?(spaces[0].id)
        slide.advance(toFraction: 1)
        root.finishTransition()
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id)
        assertClear(browser, "dot during a collapse")
        XCTAssertFalse(root.isTransitioning)
        root.setSidebarCollapsed(false, animated: false)
    }

    /// A swipe over a collapse / expand still moving: the change lands first, so the window's subviews aren't
    /// re-ordered under the preview when it would have ended (the preview stays above the sidebar, visible).
    func scenarioSwipeOverAMovingCollapseKeepsThePreviewOnTopOfTheSidebar() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let root = browser.rootView
        let slide = browser.spaceSlide
        for collapsing in [true, false] {
            if collapsing { browser.toggleSidebar() } else {
                root.finishTransition()
                browser.toggleSidebar()
            }
            window.layoutIfNeeded()
            XCTAssertTrue(root.isTransitioning)
            root.advanceTransition(toFraction: 0.3)
            if collapsing { root.setSidebarRevealed(false) }
            let point = sidebarPoint(browser)
            drag(window, at: point, step: -14, steps: 6)
            // Whatever the change would do at its end, the preview is still above the sidebar and moving with it.
            if root.isTransitioning { root.advanceTransition(toFraction: 1) }
            root.finishTransition()
            guard let preview = slide.preview, let clip = preview.superview else {
                XCTFail("The preview must survive the change ending")
                return
            }
            let order = root.subviews
            XCTAssertGreaterThan(try XCTUnwrap(order.firstIndex(of: clip)), try XCTUnwrap(order.firstIndex(of: root.sidebar)),
                                 "The preview sits above the sidebar (collapsing: \(collapsing))")
            XCTAssertEqual(clip.frame, root.sidebar.frame)
            end(window, at: point)
            slide.advance(toFraction: 1)
            assertClear(browser, "swipe over a moving change \(collapsing)")
            browser.switchToSpace(spaces[0].id)
        }
    }

    // MARK: 9. Reduce Motion, appearance, colours

    func scenarioReduceMotionStillFollowsTheFingersAndLandsAtOnceInLightAndDark() throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style, "--reduce-motion"])
            let (browser, spaces) = try threeSpaces(colors: true)
            let slide = browser.spaceSlide
            let point = sidebarPoint(browser)
            let width = browser.rootView.sidebar.bounds.width
            drag(window, at: point, step: -14, steps: 9)
            let expectedShift = SpaceSwipeModel.dampedPreviewProgress(travel: CGFloat(7 + 14 * 9), width: width) * width
            XCTAssertEqual(browser.rootView.sidebar.swipeOffset, -expectedShift, accuracy: 1, "\(style): follows damped curve")
            XCTAssertLessThan(browser.rootView.sidebar.swipeOffset, -25, "\(style): follows")
            XCTAssertNotNil(slide.preview)
            end(window, at: point)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id, "\(style): lands at once")
            assertClear(browser, "\(style) reduce motion")
            XCTAssertFalse(browser.rootView.colorTransition.isRunning)
            // A short slow/sub-threshold drag and let go: back at once, nothing left (10 pt in sync = 10 + 0.5*250 = 135 < 137.5).
            drag(window, at: point, step: -4, steps: 2)
            end(window, at: point)
            XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
            assertClear(browser, "\(style) short")
        }
    }

    /// Colours at 0, 0.5 and 1 on the sidebar's background and the bezel ring, and right after landing: the target's
    /// normal look with no flash back, for presets, custom colours and dark / light colour modes, in Light and Dark.
    func scenarioColourAtZeroHalfAndOneEqualsTheNormalLookAfterLanding() throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            let (browser, spaces) = try threeSpaces(colors: true)
            let workspace = try workspace
            workspace.updateSpaceColor(spaces[2].id, theme: .green,
                                       color: SpaceColor(stops: [.init(hue: 0.35, saturation: 0.8)], intensity: 0.9, mode: .dark))
            let root = browser.rootView
            let sidebar = root.sidebar
            let slide = browser.spaceSlide
            let probes = [(x: 5, y: Int(sidebar.bounds.height * 0.55)), (x: Int(sidebar.bounds.width) - 6, y: Int(sidebar.bounds.height * 0.3))]
            // Swipe from Space 0 to 1, then from 1 to 2 (colour mode dark), and one preset-look pair (2 -> 1 back).
            let hops: [(from: Int, to: Int, step: Int32)] = [(0, 1, -14), (1, 2, -14), (2, 1, 14)]
            for hop in hops {
                browser.switchToSpace(spaces[hop.from].id)
                window.layoutIfNeeded()
                let start = probes.map { layerPixel(sidebar, x: $0.x, y: $0.y) }
                let ringProbe = (x: 3, y: Int(root.bounds.height / 2))
                let ringStart = layerPixel(root, x: ringProbe.x, y: ringProbe.y)
                let point = sidebarPoint(browser)
                // Drag along the damped preview curve so colour blending is clearly visible.
                drag(window, at: point, step: hop.step, steps: 20)
                let alpha = slide.blendAlpha
                let expectedAlpha = SpaceSwipeModel.dampedPreviewProgress(travel: abs(browser.spaceSwipe.travel), width: sidebar.bounds.width)
                XCTAssertEqual(alpha, expectedAlpha, accuracy: 0.02, "\(style) \(hop): damped blend alpha")
                let mid = probes.map { layerPixel(sidebar, x: $0.x, y: $0.y) }
                let ringMid = layerPixel(root, x: ringProbe.x, y: ringProbe.y)
                // p = 1 by the held clock; the blend is all the way over.
                scroll(at: point, in: window, dx: hop.step * 12, phase: .changed)
                end(window, at: point)
                slide.advance(toFraction: 1)
                // (landed) The target's normal look.
                XCTAssertEqual(browser.currentSpaceID, spaces[hop.to].id)
                window.layoutIfNeeded()
                XCTAssertFalse(root.colorTransition.isRunning, "\(style) \(hop): no fade back from the old look")
                let landed = probes.map { layerPixel(sidebar, x: $0.x, y: $0.y) }
                let ringLanded = layerPixel(root, x: ringProbe.x, y: ringProbe.y)
                for (index, probe) in probes.enumerated() {
                    XCTAssertEqual(mid.count, probes.count)
                    // The mid pixel is the average of the start and the landed ones.
                    for channel in 0..<3 where !start[index].isEmpty && !landed[index].isEmpty && !mid[index].isEmpty {
                        let expected = start[index][channel] * (1 - alpha) + landed[index][channel] * alpha
                        XCTAssertEqual(mid[index][channel], expected, accuracy: 0.07,
                                       "\(style) \(hop) probe \(probe) channel \(channel): halfway is between the two looks")
                    }
                }
                XCTAssertFalse(ringStart.isEmpty || ringLanded.isEmpty || ringMid.isEmpty, "the window's layer renders")
                if !ringStart.isEmpty, !ringLanded.isEmpty, !ringMid.isEmpty {
                    for channel in 0..<3 {
                        let expected = ringStart[channel] * (1 - alpha) + ringLanded[channel] * alpha
                        XCTAssertEqual(ringMid[channel], expected, accuracy: 0.07, "\(style) \(hop): the ring blends too")
                    }
                }
                assertClear(browser, "\(style) \(hop) landed")
            }
        }
    }

    /// The landed look equals what a plain (instant) switch to the same Space gives, pixel for pixel on probes.
    func scenarioLandedLookEqualsAnInstantSwitch() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let sidebar = browser.rootView.sidebar
        let slide = browser.spaceSlide
        let probe = (x: 5, y: Int(sidebar.bounds.height * 0.55))
        let ring = (x: 3, y: Int(browser.rootView.bounds.height / 2))

        browser.switchToSpace(spaces[1].id)
        browser.rootView.colorTransition.finish()
        window.layoutIfNeeded()
        let instant = layerPixel(sidebar, x: probe.x, y: probe.y)
        let instantRing = layerPixel(browser.rootView, x: ring.x, y: ring.y)

        browser.switchToSpace(spaces[0].id)
        browser.rootView.colorTransition.finish()
        let point = sidebarPoint(browser)
        drag(window, at: point, step: -14, steps: 10)
        end(window, at: point)
        slide.advance(toFraction: 1)
        window.layoutIfNeeded()
        let slid = layerPixel(sidebar, x: probe.x, y: probe.y)
        let slidRing = layerPixel(browser.rootView, x: ring.x, y: ring.y)
        XCTAssertLessThan(distance(instant, slid), 0.03, "The sidebar background is the same")
        XCTAssertLessThan(distance(instantRing, slidRing), 0.03, "The ring is the same")
    }

    // MARK: 10. Two windows

    func scenarioSwipingOneWindowDoesNotTouchTheOther() throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let (browser, spaces) = try threeSpaces(colors: true)
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondWindow = try XCTUnwrap(second.window)
        secondWindow.contentView?.layoutSubtreeIfNeeded()
        second.switchToSpace(spaces[2].id)
        secondWindow.contentView?.layoutSubtreeIfNeeded()
        let secondBefore = (second.currentSpaceID, second.rootView.sidebar.swipeOffset)
        let point = sidebarPoint(browser)

        drag(window, at: point, step: -14, steps: 7)
        XCTAssertNotNil(browser.spaceSlide.preview)
        XCTAssertNil(second.spaceSlide.preview)
        XCTAssertNil(second.rootView.sidebar.lookOverlay)
        XCTAssertNil(second.rootView.bezel.lookOverlay)
        XCTAssertEqual(second.rootView.sidebar.swipeOffset, secondBefore.1)
        XCTAssertFalse(second.spaceSlide.isActive)
        // A swipe in the second one while the first is held.
        let p2 = sidebarPoint(second)
        drag(secondWindow, at: p2, step: 14, steps: 10)
        XCTAssertNotNil(second.spaceSlide.preview)
        XCTAssertEqual(second.spaceSlide.targetSpaceID, spaces[1].id)
        XCTAssertNotNil(browser.spaceSlide.preview, "The first is still held")
        end(secondWindow, at: p2)
        second.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(second.currentSpaceID, spaces[1].id)
        XCTAssertEqual(browser.currentSpaceID, spaces[0].id, "The first window didn't move")
        end(window, at: point)
        browser.spaceSlide.advance(toFraction: 1)
        XCTAssertEqual(browser.currentSpaceID, spaces[1].id)
        XCTAssertEqual(second.currentSpaceID, spaces[1].id)
        assertClear(browser, "first window")
        assertClear(second, "second window")
        secondWindow.close()
    }
}
